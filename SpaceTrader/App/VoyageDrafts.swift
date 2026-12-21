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

    /// A plan with no stops is no plan: the edit clears it.
    @discardableResult
    func saveVoyage(_ draft: VoyageDraft) -> CommandResult {
        send(.editVoyagePlan(draft.itinerary.stops.isEmpty ? nil : draft.itinerary, ship: draft.ship,
                             revision: draft.revision))
    }

    /// Edit the saved plan in place. The closure works on a copy read now.
    @discardableResult
    func editVoyage(_ change: (inout VoyageDraft) throws -> Void) -> CommandResult {
        guard var draft = voyageDraft else {
            return .rejected(CommandRejection(reason: .invalidState, message: "There is no plan to edit."))
        }
        do {
            try change(&draft)
        } catch let rejection as CommandRejection {
            return .rejected(rejection)
        } catch {
            return .rejected(CommandRejection(reason: .invalidState, message: "This edit can’t be made."))
        }
        guard draft != voyageDraft else { return .accepted(.voyagePlanSaved(ship: draft.ship, revision: draft.revision)) }
        return saveVoyage(draft)
    }

    /// Explicit removal of the whole plan. Signed freight, cargo aboard and
    /// approved orders are untouched; the save refuses while orders fly it.
    @discardableResult
    func clearVoyage() -> CommandResult {
        guard let draft = voyageDraft else { return .accepted(.voyagePlanSaved(ship: state.player.activeShip ?? ShipID(rawValue: ""), revision: 0)) }
        return send(.editVoyagePlan(nil, ship: draft.ship, revision: draft.revision))
    }

    /// Merge a request from any desk. Compatible work joins the plan now.
    /// Anything that would move, replace or drop work returns a choice and
    /// changes nothing until the captain answers it.
    @discardableResult
    func proposeVoyage(_ request: PlannerIntent) -> VoyageChoice? {
        guard let proposer = VoyageProposer(state: state, catalog: catalog) else { return nil }
        switch proposer.propose(request, onto: voyageDraft) {
        case .unchanged: return nil
        case .choose(let choice): return choice
        case .applied(let itinerary):
            guard let ship = state.player.activeShip else { return nil }
            let revision = state.voyagePlan(for: ship)?.revision ?? 0
            send(.editVoyagePlan(itinerary, ship: ship, revision: revision))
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
    /// the same ship, port and cargo, no active orders, the plan at the
    /// same revision and the job's posted terms unchanged.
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
        let held = state.player.ownedShips[choice.ship]?.cargo ?? [:]
        guard (state.voyagePlan(for: choice.ship)?.revision ?? 0) == choice.current.revision, held == choice.held else {
            return proposeVoyage(choice.request).map(Resolution.ask) ?? .done
        }
        guard case .plan(let itinerary, _)? = choice.outcome(option) else {
            return .refused("That option isn’t available for this plan.")
        }
        let result = send(.editVoyagePlan(itinerary.flatMap { $0.stops.isEmpty ? nil : $0 }, ship: choice.ship,
                                          revision: choice.current.revision))
        if case .rejected(let rejection) = result { return .refused(rejection.message) }
        return .done
    }
}

extension GameStore {
    /// A stopped order leg returns to the shared plan with its own limits,
    /// so the captain reviews today's quote and terms and approves again.
    /// A plan already saved for this hull is the captain's and is kept.
    @discardableResult
    func reviewStoppedLeg(_ leg: ScheduledLeg) -> Bool {
        guard voyageDraft == nil, let ship = state.player.activeShip, let port = state.player.currentStation,
              leg.origin == port, state.orders.active == nil else { return false }
        let stop = ItineraryStop(port: leg.destination, burn: leg.burn, offer: leg.offer, cabin: leg.cabin,
                                 through: leg.through, purchases: leg.purchases, maximumSpend: leg.maximumSpend,
                                 fuelReserve: leg.fuelReserve, minimumSpotProceeds: leg.minimumSpotProceeds,
                                 response: leg.response)
        return saveVoyage(VoyageDraft(ship: ship, itinerary: VoyageItinerary(origin: port, stops: [stop]), revision: 0)).wasAccepted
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

extension GameStore {
    /// The plan's direct job to this party's port with the party on the
    /// same crossing, quoted by the engine. Nil when no job goes there or
    /// the two can't fly together.
    func combinedEstimate(with cabin: CabinReservation, departing: GameTime?) -> (job: FreightOffer, plan: LoadPlan)? {
        guard let draft = voyageDraft, draft.origin == state.player.currentStation, cabin.origin == draft.origin,
              let job = draft.first?.offer, job.destination == cabin.destination else { return nil }
        let buying = Dictionary(draft.goods.map { ($0.item, $0.quantity) }) { first, _ in first }
        let selection = VoyageSelection(destination: cabin.destination, burn: draft.burn, offer: job, cabin: cabin,
                                        spareCargo: draft.spareCargo)
        guard let plan = try? state.voyagePlan(selection, departing: departing, buying: buying, catalog: catalog,
                                               planner: transferPlanner) else { return nil }
        return (job, plan)
    }
}

// MARK: - Authorization

/// Exactly what a fly or approve button showed: the hull, the plan's
/// revision, how many stops it authorizes and each leg's terms, money
/// and deadlines. Clock seconds are not part of it, so time passing at
/// the dock never blocks a press; any change to the terms does.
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
        let parties: Set<Int>
        let purchases: [ItineraryQuote.Price]
        let fuelCost: Int
        let spend: Int
        let maximumSpend: Int
        let fuelReserve: Int
        let floor: Int?
        let departsNow: Bool
        /// A scheduled departure is part of the terms; "now" is not.
        let scheduled: GameTime?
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

    /// Cash this authorization may spend on goods and propellant.
    var spend: Int { legs.reduce(0) { Int(clamping: Int128($0) + Int128($1.spend)) } }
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
        if let issue = quote.authorizationIssue(forFirst: kind.legs) { return .failure(issue) }
        let stops = Array(quote.stops.prefix(kind.legs))
        if let refused = stops.lazy.compactMap({ $0.limits?.issue }).first { return .failure(refused) }
        if kind == .fly, stops.first?.departsNow != true {
            let when = stops.first?.departure.map { GameTimeText.stamp($0) } ?? "later"
            return .failure(CommandRejection(reason: .invalidState, message: "This leg is set to leave \(when). Approve it as orders, or fly it when it is due."))
        }
        let legs: [PlanAuthorization.Leg] = stops.compactMap { stop in
            guard let leg = stop.leg, let limits = stop.limits else { return nil }
            return PlanAuthorization.Leg(
                destination: leg.destination, burn: leg.burn, jobs: ([leg.offer].compactMap { $0 } + leg.through).map(\.id),
                parties: leg.cabin?.partyIDs ?? [], purchases: limits.purchases, fuelCost: limits.fuelCost,
                spend: limits.spend, maximumSpend: limits.maximumSpend, fuelReserve: leg.fuelReserve,
                floor: limits.floor, departsNow: stop.departsNow, scheduled: stop.departsNow ? nil : leg.departure)
        }
        guard legs.count == kind.legs else {
            return .failure(CommandRejection(reason: .invalidState, message: "This plan can’t be quoted right now."))
        }
        let promises = quote.commitments.map { PlanAuthorization.Promise(job: $0.offer.id, status: $0.status, payment: $0.payment) }
        return .success(PlanAuthorization(kind: kind, ship: draft.ship, hull: ship.hull, revision: draft.revision,
                                          legs: legs, promises: promises))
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
                return .failure(CommandRejection(reason: .staleQuote, message: "The plan or its prices changed since this button was shown. Nothing was paid or signed. Check the new terms."))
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
