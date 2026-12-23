import Foundation
import OrbitalMechanics

// Execution: approving the first stops of the saved plan and flying its first
// stop by hand. Both read the plan at the revision the command names (or the
// one just stored) and pass `authorizationIssue(forFirst:)` on its quote; a
// hand flight's quote sells nothing automatically at the first stop. A hand
// flight launches through `dispatch`, as orders do. Approved legs start in
// OrderExecution, which accepts this quote as the approval check while it is
// current, and otherwise runs `checkPlan(_:continuation:from:catalog:)`
// here. Before launching an approved leg (not an alternate load) it repeats
// that `walk` when signed work is aboard or through jobs lie ahead.
// Releasing signed freight is the berth repair a lost job asks for.

extension CoreLoopCommandHandler {
    /// Recheck before approval and before each launch: the approved legs,
    /// then the reviewed continuation that only the captain may fly. Work
    /// aboard must not be lost; work these legs sign must be delivered.
    func checkPlan(_ legs: [ScheduledLeg], continuation tail: [ItineraryStop], from state: GameState,
                   catalog: GameCatalog) throws -> ItineraryQuote {
        let plan = walk(legs.map(PlanStep.leg) + tail.map(PlanStep.stop), from: state, readyAt: nil, blocked: nil,
                        lenientLimits: true, catalog: catalog)
        if let issue = plan.authorizationIssue(forFirst: legs.count) { throw issue }
        return plan
    }

    /// Fly the first stop now on the same path approved orders use. A stop
    /// that is not due yet is scheduled: the berth clock or approved orders
    /// reach it; flying by hand never skips time. The plan stays with the
    /// hull so the rest can be flown by hand.
    func departItinerary(
        _ itinerary: VoyageItinerary, ship id: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws -> CommandReceipt {
        try state.storeVoyagePlan(itinerary, ship: id, catalog: catalog)
        return try flyVoyagePlan(ship: id, revision: state.voyagePlan(for: id)?.revision ?? 0, in: &state, catalog: catalog)
    }

    /// Fly the hull's saved plan as the captain last saw it.
    func flyVoyagePlan(ship id: ShipID, revision: Int, in state: inout GameState, catalog: GameCatalog) throws -> CommandReceipt {
        let itinerary = try state.currentPlan(for: id, revision: revision)
        guard let port = state.player.currentStation, port == itinerary.origin, state.player.activeShip == id,
              !itinerary.stops.isEmpty else {
            throw CommandRejection(.wrongStation, "Board the ship at the itinerary's first port.")
        }
        guard state.orders.active == nil else {
            throw CommandRejection(.invalidState, "Orders are running for this ship. Cancel them to fly by hand.")
        }
        _ = try state.dockedShip(id, at: port)
        // Flown by hand, nothing is sold on arrival: a sale floor there is
        // the captain's at the berth, never a reason to stay. Spend and buy
        // limits hold exactly as for orders.
        let plan = handFlightQuote(itinerary, from: state, catalog: catalog)
        if let issue = plan.authorizationIssue(forFirst: 1) { throw issue }
        guard let first = plan.stops.first, var leg = first.leg, first.limits?.issue == nil else {
            throw plan.stops.first?.limits?.issue ?? CommandRejection(.invalidState, "Add a stop to fly.")
        }
        guard first.departsNow else {
            throw CommandRejection(.invalidState, "This stop is scheduled for \(leg.departure.dayStamp). Approve it as orders, or fly it when it is due.")
        }
        // The flight records the stop's own sale as its plan, so the berth
        // preselects the same goods (never more, never below cost). Nothing
        // sells until the captain confirms there; the floor and the buyer's
        // limit never hold a hand departure.
        if let authored = itinerary.stops.first, authored.disposition != .keep {
            leg.minimumSpotProceeds = authored.minimumSpotProceeds
            leg.spareCargo = authored.disposition == .sell ? nil : authored.disposition
        }
        try dispatch(leg, ship: id, in: &state, catalog: catalog, enforceLimits: true, enforceFloor: false)
        guard let flight = state.activeJourney else { throw CommandRejection.arithmetic }
        state.markLaunched(flight, ship: id)
        return .departed(journey: flight.id, ship: id, destination: flight.destination,
                         fuelCommitted: flight.fuelCommitted, arrivesAt: flight.arrivesAt)
    }

    /// Save the itinerary as the hull's plan, then authorize its first
    /// `count` stops. See `approvePlanLegs`.
    func itineraryLegs(
        _ itinerary: VoyageItinerary, count: Int, ship id: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws -> ItineraryQuote {
        try state.storeVoyagePlan(itinerary, ship: id, catalog: catalog)
        return try approvePlanLegs(count, ship: id, revision: state.voyagePlan(for: id)?.revision ?? 0, in: state, catalog: catalog)
    }

    /// Check the first `count` stops of the saved plan for approval,
    /// against the whole plan. Later stops are a continuation that orders
    /// never fly: they only show that signed work still reaches its buyer.
    /// One authorization per hull: running orders are never replaced here.
    func approvePlanLegs(_ count: Int, ship id: ShipID, revision: Int, in state: GameState,
                         catalog: GameCatalog) throws -> ItineraryQuote {
        let itinerary = try state.currentPlan(for: id, revision: revision)
        guard state.player.currentStation == itinerary.origin, state.player.activeShip == id, !state.isTravelling else {
            throw CommandRejection(.wrongStation, "Board the ship at the itinerary's first port.")
        }
        guard state.orders.active == nil else {
            throw CommandRejection(.invalidState, "Orders are already running for this ship. Cancel them before approving another route.")
        }
        let plan = quote(itinerary, from: state, catalog: catalog)
        if let issue = plan.authorizationIssue(forFirst: count) { throw issue }
        return plan
    }
}

extension GameTime {
    /// "day N" counted from the start of the calendar.
    var dayStamp: String { "day \(elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds)" }
}

extension GameState {
    /// Give up signed freight aboard the named hull, at its berth, with the
    /// licensed captain present. No payment, no sale: the lots become free
    /// cargo and the buyer's space is released. The posting cannot be
    /// signed again. Active orders must be cancelled first.
    mutating func releaseFreight(_ id: ConsignmentID, ship: ShipID) throws -> CommandReceipt {
        guard let held = consignments.first(where: { $0.id == id }), held.ship == ship else {
            throw CommandRejection(.offerUnavailable, "This freight is not signed aboard that ship.")
        }
        guard !isTravelling, passage == nil, let port = player.currentStation, position(of: ship)?.station == port else {
            throw CommandRejection(.wrongStation, "Release signed freight at the ship's berth.")
        }
        guard orders.active == nil else {
            throw CommandRejection(.invalidState, "Cancel the active orders before releasing signed freight.")
        }
        return .freightReleased(try releaseConsignment(id))
    }
}
