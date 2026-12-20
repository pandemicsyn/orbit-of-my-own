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
    private(set) var drafts: [ShipID: VoyageDraft] = [:] {
        didSet { revision &+= 1 }
    }
    /// Counts every change to any plan, even while the clock is paused.
    @ObservationIgnored private(set) var revision = 0
    /// Jobs loaded at a desk whose plan already held other work. Jobs
    /// marks them until the captain plans them. Not saved.
    private(set) var leftOut: Set<String> = []
    @ObservationIgnored private var archive: VoyageDraftArchive?
    @ObservationIgnored private var career: String?
    /// Set while the plan's own desk buys its load, so the purchase counts
    /// against the cap instead of being disclosed as an outside buy.
    @ObservationIgnored var buyingForPlan = false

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
        draft.replacedTiming = nil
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
                next.outside = nil
                next.saleAt = nil
                next.origin = flown.destination
                next.timing = .now
                next.replacedTiming = nil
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

extension GameStore {
    /// The planned job to this party's port with the party on the same
    /// crossing, on the plan's own burn, quoted by the engine. Nil when no
    /// job goes there or the two can't fly together.
    func combinedEstimate(with cabin: CabinReservation, departing: GameTime?) -> (job: FreightOffer, plan: LoadPlan)? {
        guard let draft = voyageDraft, draft.origin == state.player.currentStation, cabin.origin == draft.origin,
              let job = draft.jobs.first(where: { $0.destination == cabin.destination }),
              let ship = state.player.ownedShips[draft.ship] else { return nil }
        var buying: [CommodityID: Int] = [:]
        for goods in draft.goods {
            let remaining = goods.remaining(aboard: ship.cargo[goods.item, default: 0])
            if remaining > 0 { buying[goods.item] = remaining }
        }
        let selection = VoyageSelection(destination: cabin.destination, burn: draft.burn, offer: job, cabin: cabin, spareCargo: draft.spareCargo)
        guard let plan = try? state.voyagePlan(selection, departing: departing, buying: buying, catalog: catalog, planner: transferPlanner)
        else { return nil }
        return (job, plan)
    }
}

/// Everything the plan's first leg still has to pay before it can depart
/// now: the missing goods and fuel for the loaded burn plus the reserve.
/// Every button re-derives this from the live state when pressed.
struct PlanCharge: Equatable {
    var goods: GameCommand?
    var goodsCost = 0
    var fuelUnits = 0
    var fuelCost = 0
    /// The reserve fits in the tank on this burn.
    var reserveFits = true
    /// The most the tank can land with on this burn.
    var bestReserve = 0
    /// Why nothing more may be bought or launched, if anything.
    var issue: String?

    var total: Int { Int(clamping: Int128(goodsCost) + Int128(fuelCost)) }
}

extension GameStore {
    /// The leg's remaining charge, checked against cash, the cap that is
    /// left, the unit limit and the reserve. Departing later is Orders' job.
    func planCharge(_ draft: VoyageDraft) -> PlanCharge? {
        guard draft.origin == state.player.currentStation, !state.isTravelling,
              let ship = state.player.ownedShips[draft.ship], draft.destination != nil else { return nil }
        var charge = PlanCharge()
        if let buy = proposedPurchase(draft), case .buy(let item, let quantity, let station, let vessel) = buy {
            charge.goods = buy
            do {
                let quote = try state.orderQuote(.buy, commodity: item, quantity: quantity, station: station, ship: vessel, catalog: catalog)
                charge.goodsCost = quote.total
                if let ceiling = draft.limits.unitCeiling, draft.limits.unitItem.map({ $0 == item }) ?? true,
                   quote.lastUnitPrice > ceiling {
                    charge.issue = "Last \(catalog.good(item).lowercased()) unit quoted at \(quote.lastUnitPrice.credits), over your \(ceiling.credits) limit."
                }
            } catch let rejection as CommandRejection {
                charge.issue = rejection.message
            } catch {
                charge.issue = "The market can’t quote this load."
            }
        }
        switch voyageLaunch(draft) {
        case .success(let plan):
            let required = plan.forecast.quote.fuelRequired
            let reserve = max(0, draft.fuelReserve)
            let (want, overflow) = required.addingReportingOverflow(reserve)
            let room = max(0, ship.fuelCapacity - ship.fuel)
            let needed = overflow ? Int.max : max(0, want - ship.fuel)
            charge.fuelUnits = min(needed, room)
            charge.reserveFits = needed <= room
            charge.bestReserve = max(0, ship.fuelCapacity - required)
            let price = catalog.stations[draft.origin]?.services.propellantUnitPrice ?? 0
            let (cost, costOverflow) = charge.fuelUnits.multipliedReportingOverflow(by: price)
            charge.fuelCost = costOverflow ? Int.max : cost
            if !charge.reserveFits {
                charge.issue = charge.issue ?? "A full tank lands with \(charge.bestReserve) fuel, under your \(reserve)-fuel reserve."
            }
        case .failure(let rejection):
            charge.issue = charge.issue ?? rejection.message
        case nil:
            break
        }
        if charge.issue == nil, charge.total > state.player.credits {
            charge.issue = "Short \((charge.total - state.player.credits).credits) for the load and fuel with your reserve."
        }
        if charge.issue == nil, let left = draft.capLeft, charge.total > left {
            charge.issue = "The load and fuel cost \(charge.total.credits), over the \(left.credits) left of your \(draft.limits.maximumSpend?.credits ?? "") cap."
        }
        return charge
    }

    enum PlanStep: Equatable, Sendable { case load, fuel, depart }

    /// The exact payment or launch a plan button offers, from the live
    /// dock, or nil when the button must stay disabled. A press carries it
    /// back and is refused unless the dock still offers the same thing.
    func planAuthorization(_ step: PlanStep, for draft: VoyageDraft, charge: PlanCharge) -> PlanAuthorization? {
        // Nothing is paid or launched while the timing waits for a choice.
        guard charge.issue == nil, draft.timingConflict == nil, let selection = draft.selection,
              let ship = state.player.ownedShips[draft.ship], let port = state.player.currentStation else { return nil }
        let command: GameCommand?
        let cost: Int
        switch step {
        case .load:
            guard let goods = charge.goods else { return nil }
            command = goods
            cost = charge.goodsCost
        case .fuel:
            guard charge.goods == nil, charge.fuelUnits > 0 else { return nil }
            command = .refuel(units: charge.fuelUnits, station: port, ship: draft.ship)
            cost = charge.fuelCost
        case .depart:
            // A window with no better crossing on the chart leaves now too.
            guard charge.goods == nil, charge.fuelUnits == 0, draft.legTiming == .now || draft.legTiming == .window else { return nil }
            command = nil
            cost = 0
        }
        return PlanAuthorization(step: step, ship: draft.ship, hull: ship.hull, origin: draft.origin, selection: selection,
                                 timing: draft.legTiming, fuelReserve: draft.fuelReserve, limits: draft.limits,
                                 command: command, cost: cost)
    }

    /// What a button for this step would authorize right now.
    func planAuthorization(_ step: PlanStep) -> PlanAuthorization? {
        guard let draft = voyageDraft, let charge = planCharge(draft) else { return nil }
        return planAuthorization(step, for: draft, charge: charge)
    }

    /// Bring the dock up to date, then confirm it still offers exactly what
    /// the pressed button showed. Clock seconds alone never change that.
    private func confirm(_ shown: PlanAuthorization) -> Result<(VoyageDraft, PlanAuthorization), CommandRejection> {
        synchronizeClock()
        func refuse(_ message: String) -> Result<(VoyageDraft, PlanAuthorization), CommandRejection> {
            .failure(CommandRejection(reason: .staleQuote, message: message))
        }
        guard let draft = voyageDraft, draft.ship == shown.ship, let charge = planCharge(draft) else {
            return refuse("Open the plan from this dock first.")
        }
        if voyageReview()?.blocked == true { return refuse("Resolve the plan notes first.") }
        if let issue = charge.issue { return refuse(issue) }
        guard let live = planAuthorization(shown.step, for: draft, charge: charge), live == shown else {
            return refuse("The plan or its prices changed since this button was shown. Nothing was paid. Check the new terms.")
        }
        return .success((draft, live))
    }

    /// Buy the plan's load or its fuel exactly as the button showed it.
    @discardableResult
    func payForPlan(_ shown: PlanAuthorization) -> CommandResult {
        guard shown.step != .depart else { return departPlan(shown) }
        switch confirm(shown) {
        case .failure(let rejection): return .rejected(rejection)
        case .success(let (draft, live)):
            guard let command = live.command else { return .rejected(CommandRejection(reason: .invalidState, message: "Nothing to pay.")) }
            voyage.buyingForPlan = true
            let result = send(command, synchronizing: false)
            voyage.buyingForPlan = false
            voyage.update(draft.ship, at: state.currentTime) { $0.record(result) }
            return result
        }
    }

    /// Depart now exactly as the button showed it.
    @discardableResult
    func departPlan(_ shown: PlanAuthorization) -> CommandResult {
        guard shown.step == .depart else { return .rejected(CommandRejection(reason: .invalidState, message: "This button doesn’t depart.")) }
        switch confirm(shown) {
        case .failure(let rejection): return .rejected(rejection)
        case .success(let (draft, live)):
            guard case .success(let plan) = voyageLaunch(draft), plan.readiness(maximumFuelCost: 0) == .ready else {
                return .rejected(CommandRejection(reason: .invalidState, message: "The flight isn’t ready. Check fuel and the plan."))
            }
            return send(.departVoyage(live.selection, ship: draft.ship), synchronizing: false)
        }
    }
}

/// One plan button's exact terms: the step, the ship and hull, the leg's
/// work and burn, its timing and reserve, and the command and price. No
/// clock time is part of it, so seconds passing never block a press.
struct PlanAuthorization: Equatable, Sendable {
    let step: GameStore.PlanStep
    let ship: ShipID
    let hull: ShipHullID
    let origin: StationID
    let selection: VoyageSelection
    let timing: VoyageDraft.Timing
    let fuelReserve: Int
    let limits: VoyageDraft.Limits
    let command: GameCommand?
    let cost: Int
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
