import Foundation
import GameCore
import Observation
import OrbitalMechanics

/// One voyage draft per ship for the active captain. Every window on this
/// career reads the same instance, so a change in one window appears in
/// the others. Drafts live beside the save, never in it: a draft can't
/// change the simulation, a receipt or the career's checkpoint.
@MainActor @Observable
final class VoyageDrafts {
    private(set) var drafts: [ShipID: VoyageDraft] = [:]
    @ObservationIgnored private var archive: VoyageDraftArchive?
    @ObservationIgnored private var career: String?

    init(archive: VoyageDraftArchive? = nil) {
        self.archive = archive
    }

    func draft(for ship: ShipID) -> VoyageDraft? { drafts[ship] }

    /// Merge a request from any desk. Returns a choice when the request
    /// would move, replace or drop planned work. Nothing changes until then.
    @discardableResult
    func propose(_ request: PlannerIntent, in state: GameState) -> VoyageChoice? {
        guard let ship = state.player.activeShip, let port = state.player.currentStation, !state.isTravelling else { return nil }
        let held = state.player.ownedShips[ship]?.cargo ?? [:]
        switch VoyageDraft.propose(request, onto: drafts[ship], ship: ship, port: port, held: held, at: state.currentTime) {
        case .applied(let draft):
            store(draft)
            return nil
        case .choose(let choice):
            return choice
        }
    }

    /// Apply the captain's answer. A stale choice changes nothing.
    func resolve(_ choice: VoyageChoice, _ option: VoyageChoice.Option, in state: GameState) {
        guard drafts[choice.ship] == choice.current,
              var next = try? choice.current.resolving(choice, option) else { return }
        guard option != .keep else { return }
        next.drafted = state.currentTime
        store(next)
    }

    /// Edit the draft for a ship. The closure sees the current draft.
    func update(_ ship: ShipID, at time: GameTime, _ change: (inout VoyageDraft) -> Void) {
        guard var draft = drafts[ship] else { return }
        change(&draft)
        draft.touch(time)
        store(draft)
    }

    /// Record the captain's edits in Orders for the ship's next legs.
    func absorb(_ route: OrderRoute, in state: GameState) {
        guard let ship = state.player.activeShip, let port = state.player.currentStation, !state.isTravelling else { return }
        var draft = drafts[ship].flatMap { $0.origin == port ? $0 : nil }
            ?? VoyageDraft(ship: ship, origin: port, request: PlannerIntent(), previous: drafts[ship], at: state.currentTime)
        draft.absorb(route, held: state.player.ownedShips[ship]?.cargo ?? [:], at: state.currentTime)
        store(draft)
    }

    /// Explicit removal by the captain.
    func discard(_ ship: ShipID) {
        guard drafts.removeValue(forKey: ship) != nil else { return }
        persist()
    }

    private func store(_ draft: VoyageDraft) {
        guard drafts[draft.ship] != draft else { return }
        drafts[draft.ship] = draft
        persist()
    }

    /// Follow the simulation. A departure that flew a plan's first leg
    /// consumes that leg. Anything else leaves the draft for the captain.
    func observe(_ state: GameState) {
        let fingerprint = Self.fingerprint(state)
        if fingerprint != career {
            career = fingerprint
            drafts = fingerprint.flatMap { archive?.load(career: $0) } ?? [:]
        }
        var changed = false
        for (ship, draft) in drafts {
            guard let vessel = state.player.ownedShips[ship] else {
                drafts[ship] = nil
                changed = true
                continue
            }
            // A proposed load bought from any desk is complete. Keep the
            // proposal only while units remain to buy.
            if state.player.location(of: ship) == draft.origin, !state.isTravelling,
               draft.goods.contains(where: { $0.remaining(aboard: vessel.cargo[$0.item, default: 0]) == 0 }) {
                var next = draft
                next.goods.removeAll { $0.remaining(aboard: vessel.cargo[$0.item, default: 0]) == 0 }
                drafts[ship] = next
                changed = true
                continue
            }
            guard let flown = Self.flight(of: draft, in: state) else { continue }
            var next = draft
            next.stops.removeFirst()
            next.jobs.removeAll { $0.destination == flown.destination }
            if next.cabin?.destination == flown.destination { next.cabin = nil }
            next.goods.removeAll()
            next.origin = flown.destination
            next.timing = .now
            next.drafted = flown.departedAt
            drafts[ship] = next.stops.isEmpty ? nil : next
            changed = true
        }
        if changed { persist() }
    }

    /// Stop writing when this career is no longer active.
    func retire() { archive = nil }

    private func persist() {
        guard let career else { return }
        archive?.save(Array(drafts.values), career: career)
    }

    private static func flight(of draft: VoyageDraft, in state: GameState) -> ActiveJourney? {
        guard let first = draft.destination else { return nil }
        let journeys = [state.activeJourney].compactMap { $0 } + state.ledger.voyages.map(\.journey)
        return journeys.first {
            $0.ship == draft.ship && $0.origin == draft.origin && $0.destination == first && $0.departedAt >= draft.drafted
        }
    }

    /// The same slot can hold a new universe after a deletion. Tie drafts
    /// to the world and license so an old plan never reaches a new career.
    static func fingerprint(_ state: GameState) -> String? {
        guard let captain = state.captain else { return nil }
        return "\(state.worldSeed ?? 0).\(captain.issued.elapsedSeconds).\(captain.license.callsign)"
    }
}

/// Drafts for one captain slot in a defaults suite. Temporary captains and
/// tests without a suite keep drafts in memory only.
struct VoyageDraftArchive {
    static let version = 1
    let defaults: UserDefaults
    let key: String

    init(defaults: UserDefaults, captain: UUID?) {
        self.defaults = defaults
        key = Self.key(for: captain)
    }

    static func key(for captain: UUID?) -> String {
        "spaceTrader.voyageDrafts.v1" + (captain.map { "." + $0.uuidString } ?? "")
    }

    static func forget(captain: UUID?, in defaults: UserDefaults?) {
        defaults?.removeObject(forKey: key(for: captain))
    }

    private struct Record: Codable {
        let version: Int
        let career: String
        let drafts: [VoyageDraft]
    }

    /// An unreadable, older or foreign record yields no drafts. The record
    /// is left alone until this career writes a new one.
    func load(career: String) -> [ShipID: VoyageDraft] {
        guard let data = defaults.data(forKey: key),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.version == Self.version, record.career == career else { return [:] }
        return Dictionary(record.drafts.map { ($0.ship, $0) }, uniquingKeysWith: { _, last in last })
    }

    func save(_ drafts: [VoyageDraft], career: String) {
        let sorted = drafts.sorted { $0.ship.rawValue < $1.ship.rawValue }
        guard let data = try? JSONEncoder().encode(Record(version: Self.version, career: career, drafts: sorted)) else { return }
        defaults.set(data, forKey: key)
    }
}

extension GameStore {
    /// The boarded ship's voyage draft.
    var voyageDraft: VoyageDraft? { state.player.activeShip.flatMap { voyage.draft(for: $0) } }

    /// The boarded ship's draft with live statuses and conflicts.
    func voyageReview() -> VoyageReview? {
        guard let draft = voyageDraft else { return nil }
        return forecasts.review(draft, loaded: proposedLoad(draft)?.loaded)
    }

    /// The shared projection for buying the draft's proposed goods. Flight
    /// uses the same projection, so both show the same numbers.
    func proposedLoad(_ draft: VoyageDraft) -> FlightProjections? {
        guard let command = proposedPurchase(draft) else { return nil }
        return forecasts.flight(purchase: command, cabin: nil, preview: preview)
    }

    /// Only the units still missing from a proposed load.
    func proposedPurchase(_ draft: VoyageDraft) -> GameCommand? {
        guard let goods = draft.goods.first, draft.origin == state.player.currentStation,
              let ship = state.player.ownedShips[draft.ship] else { return nil }
        let remaining = goods.remaining(aboard: ship.cargo[goods.item, default: 0])
        guard remaining > 0 else { return nil }
        return .buy(commodity: goods.item, quantity: remaining, station: draft.origin, ship: draft.ship)
    }
}

extension Dock {
    /// Loading cargo for a job records it in the shared plan when that
    /// adds to the plan. If it would move or replace planned work, the
    /// plan is left alone and Jobs shows the job as not yet planned.
    func addToPlan(_ offer: FreightOffer, burn: BurnProfile?) {
        _ = store.voyage.propose(PlannerIntent(destination: offer.destination, burn: burn ?? .economy, job: offer),
                                 in: store.state)
    }
}
