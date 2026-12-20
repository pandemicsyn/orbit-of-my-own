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
    /// Jobs loaded at a desk whose plan already held other work. Jobs
    /// marks them until the captain plans them. Not saved.
    private(set) var leftOut: Set<String> = []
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

    enum Resolution: Equatable {
        case done
        /// The plan or the dock changed since the question. Ask again.
        case ask(VoyageChoice)
        /// Nothing changed. The reason is shown to the captain.
        case refused(String)
    }

    /// Apply the captain's answer, checked against the live dock first:
    /// the same ship, port and cargo, no active orders and the job's
    /// posted terms unchanged. If only the plan or hold changed, the
    /// request is proposed again and any new conflict comes back.
    @discardableResult
    func resolve(_ choice: VoyageChoice, _ option: VoyageChoice.Option, in state: GameState) -> Resolution {
        guard option != .keep else { return .done }
        guard state.player.activeShip == choice.ship, state.player.currentStation == choice.port,
              !state.isTravelling else {
            return .refused("The ship or port changed since this question. Nothing changed.")
        }
        guard state.orders.active == nil else {
            return .refused("Orders are active for this ship. Cancel or finish them before changing the plan.")
        }
        if let job = choice.request.job, !state.board.offers.contains(job) {
            return .refused("\(job.lane.name) changed or closed on the board. Nothing changed. Review the job again.")
        }
        let held = state.player.ownedShips[choice.ship]?.cargo ?? [:]
        guard drafts[choice.ship] == choice.current, held == choice.held else {
            return propose(choice.request, in: state).map(Resolution.ask) ?? .done
        }
        guard var next = try? choice.current.resolving(choice, option) else { return .refused("Choose one of the listed options.") }
        next.drafted = state.currentTime
        store(next)
        return .done
    }

    /// Explicitly give up the leg a ship left without flying, keeping the
    /// later stops and their work from the port it is at now.
    func dropMissedLeg(_ ship: ShipID, in state: GameState) {
        guard var draft = drafts[ship], let port = state.player.location(of: ship), port != draft.origin,
              !state.isTravelling, let missed = draft.destination else { return }
        // Jobs and parties sign only at the port that posted them, so work
        // from the old port goes with the missed leg. The panel says so.
        draft.stops.removeAll { $0 == missed || $0 == port }
        draft.jobs.removeAll { $0.origin != port }
        if draft.cabin?.origin != port { draft.cabin = nil }
        draft.goods.removeAll()
        draft.spent = nil
        draft.origin = port
        draft.timing = .now
        draft.touch(state.currentTime)
        store(draft.stops.isEmpty ? draft.settingsOnly(at: port, time: state.currentTime) : draft)
    }

    /// Edit the draft for a ship. The closure sees the current draft.
    func update(_ ship: ShipID, at time: GameTime, _ change: (inout VoyageDraft) -> Void) {
        guard var draft = drafts[ship] else { return }
        change(&draft)
        draft.touch(time)
        store(draft)
    }

    /// Record the captain's edits in Orders for the ship's next legs. A
    /// plan with work made at another port is never replaced from here:
    /// the captain clears it explicitly first.
    func absorb(_ route: OrderRoute, in state: GameState) {
        guard let ship = state.player.activeShip, let port = state.player.currentStation, !state.isTravelling else { return }
        if let stale = drafts[ship], stale.origin != port, stale.hasWork { return }
        var draft = drafts[ship].flatMap { $0.origin == port ? $0 : nil }
            ?? VoyageDraft(ship: ship, origin: port, request: PlannerIntent(), previous: drafts[ship], at: state.currentTime)
        draft.absorb(route, held: state.player.ownedShips[ship]?.cargo ?? [:], at: state.currentTime)
        store(draft)
    }

    func markLeftOut(_ id: String, _ left: Bool) {
        if left { leftOut.insert(id) } else { leftOut.remove(id) }
    }

    /// Explicit removal by the captain. The route and work go; the burn,
    /// fuel reserve, limits and market response stay for the next plan.
    func discard(_ ship: ShipID, in state: GameState) {
        guard let old = drafts[ship] else { return }
        store(old.settingsOnly(at: state.player.location(of: ship) ?? old.origin, time: state.currentTime))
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
            // A plan without work from a port the ship has left is only a
            // route. Move its settings to the ship's port so every desk
            // can plan from here.
            if !draft.hasWork, !state.isTravelling, let port = state.player.location(of: ship), port != draft.origin,
               Self.flight(of: draft, in: state) == nil {
                drafts[ship] = draft.settingsOnly(at: port, time: state.currentTime)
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
            // Consume each flown leg once, in order. Orders may fly several
            // legs while the app is closed. A flight that didn't carry the
            // planned work consumes nothing: the captain reviews the plan.
            var next = draft
            while let flown = Self.flight(of: next, in: state) {
                next.stops.removeFirst()
                next.jobs.removeAll { $0.destination == flown.destination }
                if next.cabin?.destination == flown.destination { next.cabin = nil }
                next.goods.removeAll()
                next.spent = nil
                next.origin = flown.destination
                next.timing = .now
                next.drafted = flown.departedAt
                // The last leg flew. Keep the captain's reserve and limits.
                if next.stops.isEmpty { next = next.settingsOnly(at: next.origin, time: next.drafted) }
            }
            if next != draft {
                drafts[ship] = next
                changed = true
            }
        }
        if changed { persist() }
    }

    /// Stop writing when this career is no longer active.
    func retire() { archive = nil }

    private func persist() {
        guard let career else { return }
        archive?.save(Array(drafts.values), career: career)
    }

    /// The earliest recorded departure that flew this plan's first leg.
    private static func flight(of draft: VoyageDraft, in state: GameState) -> ActiveJourney? {
        guard draft.destination != nil else { return nil }
        let journeys = [state.activeJourney].compactMap { $0 } + state.ledger.voyages.map(\.journey)
        return journeys.filter(draft.flewFirstLeg).min { $0.departedAt < $1.departedAt }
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
              record.version == Self.version, record.career == career,
              record.drafts.allSatisfy(\.isPlausible) else { return [:] }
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
        let here = draft.origin == state.player.currentStation
        return forecasts.flight(purchase: command, cabin: here ? draft.firstLegCabin : nil,
                                spareCargo: here ? draft.spareCargo : nil, preview: preview)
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

extension GameStore {
    /// The engine's authoritative preview of the plan's first leg, departing
    /// now with the proposed goods bought on a copy. It never buys, signs or
    /// authorizes fuel. Nil when the plan has no leg from this dock.
    func voyageLaunch(_ draft: VoyageDraft) -> Result<LoadPlan, CommandRejection>? {
        guard draft.origin == state.player.currentStation, !state.isTravelling, let selection = draft.selection,
              let ship = state.player.ownedShips[draft.ship] else { return nil }
        var buying: [CommodityID: Int] = [:]
        for goods in draft.goods {
            let remaining = goods.remaining(aboard: ship.cargo[goods.item, default: 0])
            if remaining > 0 { buying[goods.item] = remaining }
        }
        do {
            return .success(try state.voyagePlan(selection, buying: buying, catalog: catalog, planner: transferPlanner))
        } catch let rejection as CommandRejection {
            return .failure(rejection)
        } catch {
            return .failure(CommandRejection(reason: .invalidState, message: "This plan can’t be quoted right now."))
        }
    }
}

extension Dock {
    /// Loading cargo for a job records it in the shared plan when that
    /// adds to the plan. If it would move or replace planned work, the
    /// plan is left alone and Jobs shows the job as not yet planned.
    func addToPlan(_ offer: FreightOffer, burn: BurnProfile?) {
        let choice = store.voyage.propose(PlannerIntent(destination: offer.destination, burn: burn ?? .economy, job: offer),
                                          in: store.state)
        store.voyage.markLeftOut(offer.id, choice != nil)
    }
}
