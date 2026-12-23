import Foundation
import GameCore
import Observation
import OrbitalMechanics

/// Window-side memory for the shared plan. The plan itself is in the save;
/// this only remembers which loaded jobs a desk couldn't add to it, so Jobs
/// can say so. Nothing here is persisted or changes the simulation.
@MainActor @Observable
final class VoyageDrafts {
    /// Jobs loaded at a desk whose plan already held other work.
    private(set) var leftOut: Set<String> = []

    func markLeftOut(_ id: String, _ left: Bool) {
        if left { leftOut.insert(id) } else { leftOut.remove(id) }
    }
}

extension GameStore {
    /// The boarded hull's saved plan, read fresh from the save.
    var voyageDraft: VoyageDraft? { state.player.activeShip.flatMap { VoyageDraft(state.voyagePlan(for: $0)) } }

    /// The saved plan with live statuses and the engine's quote.
    func voyageReview() -> VoyageReview? { voyageDraft.map { forecasts.review($0) } }

    /// A plan with no stops is no plan: the edit clears it. The save
    /// refuses a draft read at another revision, so another window's change
    /// is never overwritten; a draft for a hull the captain no longer
    /// commands is refused here.
    @discardableResult
    func saveVoyage(_ draft: VoyageDraft) -> CommandResult {
        guard state.player.activeShip == draft.ship else {
            return .rejected(CommandRejection(reason: .staleQuote, message: "The boarded ship changed since this plan was shown. Nothing changed."))
        }
        return send(.editVoyagePlan(draft.itinerary.stops.isEmpty ? nil : draft.itinerary, ship: draft.ship,
                                    revision: draft.revision))
    }

    /// Edit exactly the plan a control showed. If the plan, its revision or
    /// the boarded ship changed since, nothing changes and the refusal says
    /// so: an old control never edits a newer or another hull's plan.
    @discardableResult
    func editVoyage(from shown: VoyageDraft, _ change: (inout VoyageDraft) throws -> Void) -> CommandResult {
        guard state.player.activeShip == shown.ship, var draft = voyageDraft, draft == shown else {
            return .rejected(CommandRejection(reason: .staleQuote, message: "The plan changed since this was shown. Nothing changed. Check it again."))
        }
        do {
            try change(&draft)
        } catch let rejection as CommandRejection {
            return .rejected(rejection)
        } catch {
            return .rejected(CommandRejection(reason: .invalidState, message: "This edit can’t be made."))
        }
        guard draft != shown else { return .accepted(.voyagePlanSaved(ship: draft.ship, revision: draft.revision)) }
        return saveVoyage(draft)
    }

    /// Edit the saved plan as it is now. For a desk that shows no plan of
    /// its own; a control that showed one uses ``editVoyage(from:_:)``.
    @discardableResult
    func editVoyage(_ change: (inout VoyageDraft) throws -> Void) -> CommandResult {
        guard let draft = voyageDraft else {
            return .rejected(CommandRejection(reason: .invalidState, message: "There is no plan to edit."))
        }
        return editVoyage(from: draft, change)
    }

    /// Explicit removal of the whole plan. Signed freight, cargo aboard and
    /// approved orders are untouched; the save refuses while orders fly it.
    @discardableResult
    func clearVoyage() -> CommandResult {
        guard let draft = voyageDraft else { return .accepted(.voyagePlanSaved(ship: state.player.activeShip ?? ShipID(rawValue: ""), revision: 0)) }
        return send(.editVoyagePlan(nil, ship: draft.ship, revision: draft.revision))
    }

    /// Merge a request from any desk. Compatible work joins the plan now.
    /// Anything that would move, replace or drop work, or that can't share
    /// a leg with it, returns a choice and changes nothing until the
    /// captain answers it. If the save refuses the merge, the choice says
    /// why: a refused edit never looks like a success.
    @discardableResult
    func proposeVoyage(_ request: PlannerIntent) -> VoyageChoice? {
        guard let proposer = VoyageProposer(state: state, catalog: catalog, planner: transferPlanner) else { return nil }
        let plan = voyageDraft
        switch proposer.propose(request, onto: plan) {
        case .unchanged: return nil
        case .choose(let choice): return choice
        case .applied(let itinerary):
            // The same plan again is not an edit: an open control stays bound.
            if let plan, plan.ship == proposer.ship, plan.itinerary == itinerary { return nil }
            let revision = state.voyagePlan(for: proposer.ship)?.revision ?? 0
            if case .rejected(let rejection) = send(.editVoyagePlan(itinerary, ship: proposer.ship, revision: revision)) {
                let current = plan ?? VoyageDraft(ship: proposer.ship, itinerary: VoyageItinerary(origin: proposer.port), revision: revision)
                return proposer.refusal(request, onto: current, reason: rejection.message)
            }
            return nil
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
    /// the same ship, port and free cargo, no active orders, the same plan
    /// at the same revision and the job's posted terms unchanged.
    ///
    /// An answer to a question about another plan or hold is never applied
    /// and never saves anything: the request is read again, without side
    /// effects, against what is live now. If that needs a choice, the
    /// captain is asked again; otherwise nothing changes and the refusal
    /// says so, even when the request would now merge on its own.
    @discardableResult
    func resolveVoyage(_ choice: VoyageChoice, _ option: VoyageChoice.Option) -> Resolution {
        guard option != .keep else { return .done }
        guard state.player.activeShip == choice.ship, state.player.currentStation == choice.port, !state.isTravelling else {
            return .refused("The ship or port changed since this question. Nothing changed.")
        }
        guard state.orders.active == nil else {
            return .refused("Orders are active for this ship. Cancel or finish them before changing the plan.")
        }
        if let job = choice.request.job, !state.board.offers.contains(job) {
            return .refused("\(job.lane.name) changed or closed on the board. Nothing changed. Review the job again.")
        }
        let held = state.player.ownedShips[choice.ship]?.freeCargo ?? [:]
        let live = state.voyagePlan(for: choice.ship)
        // The plan itself, not only its revision: loading an earlier save of
        // the same career can bring back a revision with another plan.
        let samePlan = (live?.revision ?? 0) == choice.current.revision
            && (live?.itinerary ?? VoyageItinerary(origin: choice.current.origin)) == choice.current.itinerary
        guard samePlan, held == choice.held else {
            return askedAgain(choice)
        }
        guard case .plan(let itinerary, _)? = choice.outcome(option) else {
            return .refused("That option isn’t available for this plan.")
        }
        let result = send(.editVoyagePlan(itinerary.flatMap { $0.stops.isEmpty ? nil : $0 }, ship: choice.ship,
                                          revision: choice.current.revision))
        if case .rejected(let rejection) = result { return .refused(rejection.message) }
        return .done
    }

    /// The request read again against the live plan, saving nothing: a
    /// fresh question when it still needs one, otherwise a refusal.
    private func askedAgain(_ choice: VoyageChoice) -> Resolution {
        let changed = "The plan or the hold changed since this question, here or in another window. Nothing changed."
        guard let proposer = VoyageProposer(state: state, catalog: catalog, planner: transferPlanner) else {
            return .refused(changed)
        }
        let live = voyageDraft
        switch proposer.propose(choice.request, onto: live) {
        case .choose(let fresh): return .ask(fresh)
        case .applied(let itinerary) where itinerary != live?.itinerary:
            return .refused(changed + " Make the request again to plan it on the plan as it is now.")
        case .applied:
            return .refused(changed + " The plan as it is now already has this request.")
        case .unchanged:
            // Already planned, or no longer plannable: say neither.
            return .refused(changed + " Check the request against the plan as it is now.")
        }
    }
}

/// The result of taking a job off the plan: the save's refusal, or a
/// plain account of what happened to its buy and its cargo.
struct JobRemoval: Equatable {
    var refusal: String?
    var account: String?
}

extension GameStore {
    /// Take a job off exactly the plan `review` showed. Jobs and Flight
    /// both call this, so the rule and the words are the same.
    func removeJob(_ offer: FreightOffer, from review: VoyageReview) -> JobRemoval {
        let free = state.player.ownedShips[review.draft.ship]?.freeCargo ?? [:]
        var account: String?
        let result = editVoyage(from: review.draft) { draft in
            account = try draft.removeJob(offer, quote: review.quote, free: free, catalog: catalog)
        }
        if let refusal = result.refusal { return JobRemoval(refusal: refusal) }
        return JobRemoval(account: account)
    }
}

extension GameStore {
    /// The route held at this berth after orders stopped, read against the
    /// shared plan. Nil when nothing is held here.
    func stoppedPlan() -> StoppedPlan? {
        forecasts.stoppedPlan
    }

    /// Put the held route in the shared editor, every unflown leg and any
    /// continuation, in order, with the same work and limits. A plan that
    /// already carries those legs is opened as it is. A plan the captain
    /// edited here after the stop is kept unless `restore` explicitly asks
    /// for the held route in its place. Saving authorizes nothing.
    ///
    /// `shown` is the held route as the captain reviewed it. The save names
    /// the plan revision read then, so an edit made since in another window
    /// is never overwritten, and a route that stopped again since is never
    /// restored from an older review.
    @discardableResult
    func reviewStoppedRoute(_ shown: StoppedPlan, restore: Bool = false) -> CommandResult? {
        guard !shown.planMatches, restore || !shown.planEdited else { return nil }
        guard state.orders.revision == shown.run, state.orders.active == nil else {
            return .rejected(CommandRejection(reason: .staleQuote, message: "The held route changed since you reviewed it. Review it again."))
        }
        return send(.editVoyagePlan(shown.rebuilt, ship: shown.ship, revision: shown.planRevision ?? 0))
    }

    /// Take a job's re-posted terms onto the stop where the held route
    /// carries it, on the plan as reviewed. The captain's explicit choice:
    /// nothing is signed, and the stop's other work, party, limits and
    /// sale stay as they are. A route the plan doesn't carry yet is put on
    /// the plan with the new terms in the same save.
    @discardableResult
    func takeRequote(_ requote: StoppedPlan.Requote, in shown: StoppedPlan) -> CommandResult {
        guard state.orders.revision == shown.run, state.orders.active == nil else {
            return .rejected(CommandRejection(reason: .staleQuote, message: "The held route changed since you reviewed it. Review it again."))
        }
        do {
            // Only that job's posting changes; a newer plan revision refuses
            // the save, so another window's edit is never overwritten.
            let plan = try shown.takingNewTerms(requote)
            return send(.editVoyagePlan(plan, ship: shown.ship, revision: shown.planRevision ?? 0))
        } catch {
            return .rejected((error as? CommandRejection) ?? CommandRejection(reason: .invalidState, message: "This stop can’t take the new terms."))
        }
    }
}

extension Dock {
    /// Loading cargo for a job records it in the shared plan when that
    /// adds to the plan. If it would move or replace planned work, the
    /// plan is left alone and Jobs shows the job as not yet planned.
    func addToPlan(_ offer: FreightOffer, burn: BurnProfile?) {
        let choice = store.proposeVoyage(PlannerIntent(destination: offer.destination, burn: burn ?? .economy, job: offer))
        store.voyage.markLeftOut(offer.id, choice != nil)
    }
}

/// The party beside the plan's first leg, as the passenger board can
/// show it: quoted together, or a leg whose mix one crossing can't price.
enum CombinedEstimate {
    case together(job: FreightOffer, plan: LoadPlan)
    /// The plan's first leg to this port carries more than a direct job
    /// and the party (work riding through, goods with no job, a wait, a
    /// departure rule or a set time): only the plan's own quote prices it.
    case planLeg
    /// The party can't share the plan's leg with its job: why, from the
    /// engine's own check.
    case conflict(String)
}

extension GameStore {
    /// The plan's direct job to this party's port with the party on the
    /// same crossing, quoted by the engine. Nil when the plan's first leg
    /// doesn't go there or carries no work; `.planLeg` when its mix or
    /// timing can't be priced as one crossing with the party, so no figure
    /// stands in; `.conflict` when the two can't fly together.
    func combinedEstimate(with cabin: CabinReservation, departing: GameTime?) -> CombinedEstimate? {
        guard let draft = voyageDraft, draft.origin == state.player.currentStation, cabin.origin == draft.origin,
              let first = draft.first, first.port == cabin.destination else { return nil }
        // A wait, a departure rule or a set time moves when the party
        // would fly; work riding through or goods with no job change the
        // load. One crossing quoted now prices none of that.
        if !first.through.isEmpty || first.waitSeconds > 0 || first.departure != nil || draft.itinerary.readyAt != nil
            || (first.offer == nil && !first.purchases.isEmpty) { return .planLeg }
        guard let job = first.offer else { return nil }
        let buying = Dictionary(draft.goods.map { ($0.item, $0.quantity) }) { first, _ in first }
        let selection = VoyageSelection(destination: cabin.destination, burn: draft.burn, offer: job, cabin: cabin,
                                        spareCargo: draft.spareCargo)
        do {
            let plan = try state.voyagePlan(selection, departing: departing, buying: buying, catalog: catalog, planner: transferPlanner)
            return .together(job: job, plan: plan)
        } catch {
            return .conflict((error as? CommandRejection)?.message ?? "This party can’t share the leg with \(job.lane.name).")
        }
    }
}

// MARK: - Authorization

/// Exactly what a fly or approve button showed: the hull, the plan's
/// revision, how many stops it authorizes and each leg's terms, money,
/// cargo and deadlines. A departure "now" and its ticking arrival are not
/// part of it, so seconds passing at the dock never block a press; any
/// material change to the terms does.
struct PlanAuthorization: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Fly the first leg now, by hand.
        case fly
        /// Approve the first `legs` stops as orders.
        case approve(legs: Int)
        var legs: Int { if case .approve(let legs) = self { legs } else { 1 } }
    }

    struct Leg: Equatable, Sendable {
        let destination: StationID
        let burn: BurnProfile
        let jobs: [String]
        /// Each job's full posted terms: payment, deadlines, load.
        let offers: [FreightOffer]
        let parties: Set<Int>
        /// The booking's full terms: fares, bonus, boarding and connection.
        let cabin: CabinReservation?
        /// What the parties pay at the quoted arrival, bonus included.
        let payout: Int?
        let purchases: [ItineraryQuote.Price]
        let fuelCost: Int
        /// Propellant the leg burns, and what it buys first to do so.
        let fuelUnits: Int?
        let fuelBought: Int?
        /// The quoted spend on goods and propellant.
        let spend: Int
        /// The most the leg may spend: the captain's cap, or the quote.
        let maximumSpend: Int
        let followsQuote: Bool
        let fuelReserve: Int
        let floor: Int?
        /// The exact units the authorized sale offers, as approval records
        /// them. Nil with a floor offers the whole free hold (an older plan).
        let sale: [CommodityID: Int]?
        /// Spot proceeds orders would take for the authorized sale.
        let spotProceeds: Int
        /// Free and signed cargo aboard when the leg departs.
        let freeBefore: [CommodityID: Int]
        let signedBefore: [CommodityID: Int]
        let response: RouteResponse?
        let departsNow: Bool
        /// A departure pinned to a moment is part of the terms. "Now", and
        /// a later leg that leaves as soon as the one before lands and
        /// waits, move with the clock; their deadlines and payments are
        /// still compared through the commitments and payouts.
        let scheduled: GameTime?
        /// A pinned leg's landing. One that moves with the clock lands as it flies.
        let arrival: GameTime?
        /// Today's prices miss this leg's limits and its explicit retry
        /// holds it: why, from the quote. Orders wait within the retry and
        /// then stop for repair; nothing is bought, signed or sold early.
        var holds: String? = nil
        /// Only the sale on arrival falls short. Flown by hand nothing is
        /// sold, so the leg flies and the spare cargo stays aboard.
        var floorShort = false

        /// Free cargo the authorized sale would offer on arrival: the hold
        /// at departure, the goods bought, less the freight signed here.
        var spare: [CommodityID: Int] {
            var hold = freeBefore
            for price in purchases { hold[price.item, default: 0] += price.quantity }
            for offer in offers { hold[offer.commodity, default: 0] -= offer.quantity }
            return hold.filter { $0.value > 0 }
        }

        /// What a backup load may spend if this departure fails. It flies
        /// instead of the leg, under the same cap, so it never adds to it.
        var backupCeiling: Int {
            guard case .adaptive(let load)? = response else { return 0 }
            return min(maximumSpend, Int(clamping: Int128(load.purchase.quantity) * Int128(load.purchase.unitCeiling)))
        }
    }

    struct Promise: Equatable, Sendable {
        let job: String
        let status: ItineraryQuote.Commitment.Status
        let payment: Int
    }

    let kind: Kind
    let ship: ShipID
    let hull: ShipHullID
    let revision: Int
    let legs: [Leg]
    let promises: [Promise]
    /// Signed freight aboard before the first leg, by consignment.
    let signed: [String]

    /// The quoted spend on goods and propellant across these legs.
    var spend: Int { legs.reduce(0) { Int(clamping: Int128($0) + Int128($1.spend)) } }
    /// The most these legs are authorized to spend: each cap, or the quote.
    var ceiling: Int { legs.reduce(0) { Int(clamping: Int128($0) + Int128($1.maximumSpend)) } }
    /// Whether any leg may fly a backup load instead, within its own cap.
    var hasBackup: Bool { legs.contains { $0.backupCeiling > 0 } }
}

extension GameStore {
    /// The authorization a button would carry right now, or why none.
    func planAuthorization(_ kind: PlanAuthorization.Kind) -> Result<PlanAuthorization, CommandRejection> {
        guard let draft = voyageDraft, let ship = state.player.ownedShips[draft.ship] else {
            return .failure(CommandRejection(reason: .invalidState, message: "Plan a stop first."))
        }
        let review = forecasts.review(draft)
        if review.elsewhere {
            return .failure(CommandRejection(reason: .wrongStation, message: "This plan was made at \(catalog.portName(draft.origin)). Review it here first."))
        }
        if state.orders.active != nil {
            return .failure(CommandRejection(reason: .invalidState, message: "Orders are running for this ship."))
        }
        if let broken = review.breaks.first(where: { draft.itinerary.index(of: $0.key).map { $0 < kind.legs } ?? false }) {
            return .failure(CommandRejection(reason: .invalidState, message: broken.message))
        }
        if let job = review.jobs.first(where: { $0.key == draft.first?.key && $0.status.blocksDeparture }) {
            if case .expired(let why) = job.status {
                return .failure(CommandRejection(reason: .offerUnavailable, message: "\(job.planned.lane.name): \(why)"))
            }
            return .failure(CommandRejection(reason: .staleQuote, message: "\(job.planned.lane.name) changed on the board. Review its terms."))
        }
        if let party = review.parties.first(where: { $0.key == draft.first?.key && $0.status.blocksDeparture }) {
            let why = if case .expired(let text) = party.status { text } else { "The gate changed this group’s terms." }
            return .failure(CommandRejection(reason: .offerUnavailable, message: "\(party.planned.partyLabel): \(why)"))
        }
        let quote = review.quote
        // A hand flight is checked as the engine flies it: no automatic
        // sale on arrival, so a sale floor there never holds it. Its spend
        // and buy limits, and every signed commitment, are checked as for
        // orders. Orders are checked against the plan exactly as quoted.
        let gate = kind == .fly ? state.handFlightQuote(draft.itinerary, catalog: catalog, planner: transferPlanner) : quote
        // A stop's own problem is named with its stop and port.
        if let flagged = gate.stops.prefix(kind.legs).first(where: { $0.issue != nil }), let issue = flagged.issue {
            return .failure(CommandRejection(reason: issue.reason, message: review.stopIssue(flagged.index, catalog) ?? issue.message))
        }
        // Lost work, or work with no buyer stop on the route, refuses the
        // prefix. Work whose buyer is a flagged stop names the stop to fix.
        if let issue = gate.authorizationIssue(forFirst: kind.legs, catalog) { return .failure(issue) }
        let stops = Array(quote.stops.prefix(kind.legs))
        // A strict limit refuses. An explicit, bounded retry on the stop is
        // the captain's authorization to wait for prices within it: orders
        // hold that departure, then stop for repair. A hand flight enforces
        // its cap and ceilings at once, so it never flies on a held limit.
        let held = kind == .fly ? Array(gate.stops.prefix(1)) : stops.filter { !$0.waitsOnLimits }
        if let refused = held.first(where: { $0.limits?.issue != nil }), let issue = refused.limits?.issue {
            return .failure(CommandRejection(reason: issue.reason, message: review.stopIssue(refused.index, catalog) ?? issue.message))
        }
        if kind == .fly, stops.first?.departsNow != true {
            let when = stops.first?.departure.map { GameTimeText.stamp($0) } ?? "later"
            return .failure(CommandRejection(reason: .invalidState, message: "This leg is set to leave \(when). Approve it as orders, or fly it when it is due."))
        }
        var free = ship.freeCargo
        var signed: [CommodityID: Int] = [:]
        for item in ship.consignments { signed[item.offer.commodity, default: 0] += ship.signedQuantity(item.id) }
        var legs: [PlanAuthorization.Leg] = []
        // Whether the leg before moves with the clock, and where it lands.
        var moving = false
        var landed: GameTime?
        var tank: Int? = ship.fuel
        for stop in stops {
            guard let leg = stop.leg, let limits = stop.limits else { break }
            let arrival = stop.arrival
            let wait = draft.stops[safe: stop.index]?.waitSeconds ?? 0
            let follows = stop.departsNow || (moving && landed.map {
                leg.departure.elapsedSeconds <= $0.elapsedSeconds + wait + 60
            } ?? false)
            moving = follows
            landed = arrival
            var authorized = PlanAuthorization.Leg(
                destination: leg.destination, burn: leg.burn,
                jobs: ([leg.offer].compactMap { $0 } + leg.through).map(\.id),
                offers: [leg.offer].compactMap { $0 } + leg.through,
                parties: leg.cabin?.partyIDs ?? [], cabin: leg.cabin,
                payout: leg.cabin.flatMap { cabin in arrival.map { cabin.payout(at: $0) } },
                purchases: limits.purchases, fuelCost: limits.fuelCost,
                fuelUnits: stop.projection?.flight.fuelCommitted,
                fuelBought: Self.fuelBought(before: tank, stop: stop, ship: draft.ship),
                spend: limits.spend, maximumSpend: limits.maximumSpend, followsQuote: limits.followsQuote,
                fuelReserve: leg.fuelReserve, floor: limits.floor,
                sale: leg.saleUnits.map { units in Dictionary(units.lines.map { ($0.item, $0.quantity) }) { first, _ in first } },
                spotProceeds: limits.spotProceeds,
                freeBefore: free, signedBefore: signed, response: leg.response,
                departsNow: stop.departsNow, scheduled: follows ? nil : leg.departure,
                arrival: follows ? nil : arrival)
            if kind != .fly, stop.waitsOnLimits { authorized.holds = limits.issue?.message }
            authorized.floorShort = limits.onlyFloorFails
            legs.append(authorized)
            free = stop.freeCargo
            signed = stop.signedCargo
            tank = stop.projection?.arrival.player.ownedShips[draft.ship]?.fuel
        }
        guard legs.count == kind.legs else {
            return .failure(CommandRejection(reason: .invalidState, message: "This plan can’t be quoted right now."))
        }
        let promises = quote.commitments.map { PlanAuthorization.Promise(job: $0.offer.id, status: $0.status, payment: $0.payment) }
        return .success(PlanAuthorization(kind: kind, ship: draft.ship, hull: ship.hull, revision: draft.revision,
                                          legs: legs, promises: promises,
                                          signed: ship.consignments.map(\.id.rawValue).sorted()))
    }

    /// Propellant bought before a leg: what it lands with and burns, less
    /// what the tank held before it.
    private static func fuelBought(before: Int?, stop: ItineraryQuote.Stop, ship: ShipID) -> Int? {
        guard let before, let projection = stop.projection,
              let landed = projection.arrival.player.ownedShips[ship]?.fuel else { return nil }
        return max(0, landed + projection.flight.fuelCommitted - before)
    }

    /// Bring the dock up to date, then confirm it still offers exactly what
    /// the pressed button showed.
    private func confirm(_ shown: PlanAuthorization) -> Result<PlanAuthorization, CommandRejection> {
        synchronizeClock()
        switch planAuthorization(shown.kind) {
        case .failure(let rejection):
            return .failure(rejection)
        case .success(let live):
            guard live == shown else {
                return .failure(CommandRejection(reason: .staleQuote, message: "The plan or its terms changed since this button was shown. Nothing was paid or signed. Check the new terms."))
            }
            return .success(live)
        }
    }

    /// Fly the first leg now exactly as the button showed it. The leg buys
    /// its goods and propellant, signs its jobs and boards its parties in
    /// one step, or does nothing.
    @discardableResult
    func flyPlan(_ shown: PlanAuthorization) -> CommandResult {
        guard shown.kind == .fly else { return .rejected(CommandRejection(reason: .invalidState, message: "This button doesn’t fly.")) }
        switch confirm(shown) {
        case .failure(let rejection): return .rejected(rejection)
        case .success(let live): return send(.flyVoyagePlan(ship: live.ship, revision: live.revision), synchronizing: false)
        }
    }

    /// Approve the first stops as orders exactly as the button showed them.
    @discardableResult
    func approvePlan(_ shown: PlanAuthorization) -> CommandResult {
        guard case .approve(let count) = shown.kind else {
            return .rejected(CommandRejection(reason: .invalidState, message: "This button doesn’t approve."))
        }
        switch confirm(shown) {
        case .failure(let rejection): return .rejected(rejection)
        case .success(let live):
            return send(.approveVoyagePlan(ship: live.ship, legs: count, revision: live.revision), synchronizing: false)
        }
    }
}

// MARK: - Waiting for a scheduled departure

/// Waiting at the dock, by hand, for a first leg that isn't due yet.
enum DockWait: Equatable {
    /// Nothing planned lapses before the leg is due.
    case safe(GameTime)
    /// Waiting by hand would lose planned work before the leg is due. Only
    /// approving the leg as orders now holds it, at today's terms.
    case loses(GameTime, String)
}

extension VoyageReview {
    /// What on the first leg lapses before `departure` if the ship just
    /// waits at the dock: a booking at the gate's shift change or its
    /// boarding cutoff, or a job's signing deadline.
    func lapses(by departure: GameTime, _ catalog: GameCatalog) -> String? {
        guard let first = draft.first else { return nil }
        if let cabin = first.cabin {
            if departure >= cabin.nextShift {
                return "\(cabin.partyLabel)’s booking ends when the gate changes shift at \(GameTimeText.stamp(cabin.nextShift)), before this leg is due."
            }
            if departure > cabin.closesAt {
                return "\(cabin.partyLabel) must board by \(GameTimeText.stamp(cabin.closesAt)), before this leg is due."
            }
        }
        if let job = first.jobs.first(where: { departure > $0.acceptUntil }) {
            return "\(job.lane.name) can only be signed until \(GameTimeText.stamp(job.acceptUntil)), before this leg is due."
        }
        return nil
    }
}

extension GameStore {
    /// Whether waiting at the dock for the first leg's departure is safe.
    /// Nil when the leg is due, can't fly as planned, or orders run.
    func dockWait() -> DockWait? {
        guard let review = voyageReview(), !review.elsewhere, !review.blocked, state.orders.active == nil,
              let first = review.quote.stops.first, first.issue == nil, !first.departsNow,
              let departure = first.departure, departure > state.currentTime else { return nil }
        if let why = review.lapses(by: departure, catalog) { return .loses(departure, why) }
        return .safe(departure)
    }

    /// Wait at the dock until the first leg is due. Checked on the engine
    /// first: if anything planned would lapse on the way, time doesn't move.
    /// `shown` is the plan the button showed: another hull's plan, or a
    /// newer plan due at the same moment, refuses the press.
    @discardableResult
    func waitForDeparture(until time: GameTime, shown: VoyageDraft) -> CommandResult {
        synchronizeClock()
        guard case .safe(let due)? = dockWait(), due == time, let draft = voyageDraft,
              shown == draft, state.player.activeShip == shown.ship else {
            return .rejected(CommandRejection(reason: .staleQuote, message: "The plan or the dock changed. Nothing waited. Check the plan again."))
        }
        let after = preview(.advanceTime(to: time))
        let later = TradingForecasts(state: after.state, catalog: catalog, planner: transferPlanner).review(draft)
        if let lapsed = later.jobs.first(where: { $0.key == draft.first?.key && $0.status.blocksDeparture }) {
            return .rejected(CommandRejection(reason: .offerUnavailable, message: "Waiting would lose \(lapsed.planned.lane.name). Nothing waited."))
        }
        if let party = later.parties.first(where: { $0.key == draft.first?.key && $0.status.blocksDeparture }) {
            return .rejected(CommandRejection(reason: .offerUnavailable, message: "Waiting would lose \(party.planned.partyLabel). Nothing waited."))
        }
        return send(.advanceTime(to: time))
    }
}
