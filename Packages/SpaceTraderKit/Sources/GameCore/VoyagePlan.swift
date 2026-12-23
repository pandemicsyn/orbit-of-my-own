import Foundation
import OrbitalMechanics

// The saved plan for one hull: one revisioned draft that every desk edits.
// Saving never buys, signs or books. An itinerary saved by an edit passes
// `checkPlan`, the itinerary check a restore runs, and `checkWork` against
// work already signed. Moving the plan on after a flight or a purchase
// (VoyagePlanProgress.swift) runs only the itinerary's own edit checks.
// Stops in flight or approved as orders stay locked, and a command made
// from another revision is refused as stale.

/// The captain's working itinerary for one hull: the single plan every
/// desk shows and edits. It authorizes nothing. A hand flight or approved
/// orders act on it only by an explicit command naming its revision.
/// After each leg it flew, the plan starts from the new port.
public struct VoyagePlan: Codable, Equatable, Sendable {
    public let ship: ShipID
    /// The stops ahead, from the port the hull is at or departed from.
    public internal(set) var itinerary: VoyageItinerary
    /// Changes with every edit and every flown leg. A command carries the
    /// revision it was made from; any other is refused as stale.
    public internal(set) var revision: Int
    /// When the plan last changed.
    public internal(set) var drafted: GameTime
    /// The flight this plan's first stop launched as, by hand from the
    /// plan or as its approved orders. Only that flight, or one carrying
    /// the stop's own direct job or parties, flies the stop; any other
    /// launch to the same port leaves the plan as it was.
    public internal(set) var launched: JourneyID?

    /// Whether `journey` flies this plan's first stop. A standing run or
    /// another hand flight to the same port, on the same burn, does not.
    /// The ports a launch of the first stop may reach: its own, or the
    /// approved backup's when it is the final stop.
    func launches(to port: StationID) -> Bool {
        guard let first = itinerary.stops.first else { return false }
        if first.port == port { return true }
        if case .adaptive(let load)? = first.response, itinerary.stops.count == 1 { return load.destination == port }
        return false
    }

    func fliesFirstStop(_ journey: ActiveJourney) -> Bool {
        guard journey.ship == ship, let first = itinerary.stops.first, itinerary.origin == journey.origin else { return false }
        // The plan's own launch: its leg as authored, or the backup the
        // captain approved on the final stop, which may divert elsewhere.
        if launched == journey.id { return launches(to: journey.destination) }
        guard first.port == journey.destination else { return false }
        // Named work is unique to one launch: the flight that carried it
        // carried this stop. A stop with only goods or through freight
        // ahead of it is never matched by its port and burn alone.
        guard first.offer != nil || first.cabin != nil else { return false }
        return journey.burnProfile == first.burn && journey.manifest.contract?.id == first.offer?.id
            && journey.manifest.passengers?.booking.partyIDs == first.cabin?.partyIDs
    }
}

extension GameState {
    public func voyagePlan(for ship: ShipID) -> VoyagePlan? { voyagePlans.first { $0.ship == ship } }

    /// Stops at the front of the plan that cannot be edited: the leg in
    /// flight and legs approved as orders. Cancel orders to change them.
    public func lockedStops(for ship: ShipID) -> Int {
        guard let plan = voyagePlan(for: ship) else { return 0 }
        let stops = plan.itinerary.stops
        var count = 0
        if let flight = activeJourney, plan.fliesFirstStop(flight) { count = 1 }
        if let run = orders.active, run.ship == ship, run.followsPlan == true, case .route(let legs) = run.instruction,
           legs.indices.contains(run.index) {
            let ahead = Array(legs[run.index...])
            if ahead.first?.origin == plan.itinerary.origin, stops.count >= ahead.count,
               zip(stops, ahead).allSatisfy({ $0.authored($1) }) { count = max(count, ahead.count) }
        }
        return count
    }

    /// The saved plan's stops after a route's remaining legs, when the plan
    /// still matches those legs. Orders never fly them.
    func continuation(after legs: [ScheduledLeg], ship: ShipID) -> [ItineraryStop] {
        guard let plan = voyagePlan(for: ship), let first = legs.first else { return [] }
        let rest = plan.itinerary
        guard rest.origin == first.origin, rest.stops.count >= legs.count,
              zip(rest.stops, legs).allSatisfy({ $0.port == $1.destination }) else { return [] }
        return Array(rest.stops.dropFirst(legs.count))
    }

    /// The saved itinerary at exactly the revision a command was made from.
    func currentPlan(for ship: ShipID, revision: Int) throws -> VoyageItinerary {
        guard let plan = voyagePlan(for: ship) else {
            throw CommandRejection(.invalidState, "This ship has no saved plan. Plan a stop first.")
        }
        guard plan.revision == revision else {
            throw CommandRejection(.staleQuote, "This plan changed in another window or after a flight. Nothing happened. Review it again.")
        }
        return plan.itinerary
    }

    /// The captain's edit of a hull's plan, made from `revision` (zero when
    /// there was none). Nil clears it. Never buys, signs, books or moves
    /// anything. Legs in flight or approved as orders stay as they are.
    mutating func editVoyagePlan(_ itinerary: VoyageItinerary?, ship: ShipID, revision: Int,
                                 catalog: GameCatalog) throws -> CommandReceipt {
        guard player.ownedShips[ship] != nil else { throw CommandRejection(.unknownShip, "This ship is unavailable.") }
        let current = voyagePlan(for: ship)
        guard (current?.revision ?? 0) == revision else {
            throw CommandRejection(.staleQuote, "This plan changed in another window or after a flight. Nothing was saved. Review it again.")
        }
        let locked = lockedStops(for: ship)
        let itinerary = itinerary.flatMap { $0.stops.isEmpty ? nil : $0 }
        if let itinerary {
            if locked > 0 {
                guard let current, current.itinerary.origin == itinerary.origin, itinerary.stops.count >= locked,
                      Array(itinerary.stops.prefix(locked)) == Array(current.itinerary.stops.prefix(locked)) else {
                    throw CommandRejection(.invalidState, "Legs in flight or approved as orders can’t change here. Cancel the orders first, or edit the stops after them.")
                }
            } else {
                let here = position(of: ship)?.station
                guard itinerary.origin == here || (here == nil && itinerary.origin == current?.itinerary.origin) else {
                    throw CommandRejection(.wrongStation, "Plan from the port where this ship is docked.")
                }
            }
            try storeVoyagePlan(itinerary, ship: ship, catalog: catalog)
        } else {
            guard locked == 0 else {
                throw CommandRejection(.invalidState, "A leg of this plan is approved or in flight. Cancel the orders, or wait until it lands, before clearing it.")
            }
            if current != nil {
                planCounter = try nextPlanRevision()
                voyagePlans.removeAll { $0.ship == ship }
            }
        }
        return .voyagePlanSaved(ship: ship, revision: voyagePlan(for: ship)?.revision ?? 0)
    }

    /// Store a plan with a new revision after the same checks a restore runs.
    mutating func storeVoyagePlan(_ itinerary: VoyageItinerary, ship: ShipID, catalog: GameCatalog) throws {
        try checkPlan(itinerary, catalog: catalog)
        let locked = lockedStops(for: ship)
        try checkWork(itinerary, ship: ship, locked: locked)
        planCounter = try nextPlanRevision()
        var plan = VoyagePlan(ship: ship, itinerary: itinerary, revision: planCounter, drafted: currentTime)
        // An edit after a stop in flight keeps that stop, and the flight
        // that flies it.
        if locked > 0, let old = voyagePlan(for: ship), old.itinerary.origin == itinerary.origin,
           Array(old.itinerary.stops.prefix(locked)) == Array(itinerary.stops.prefix(locked)) {
            plan.launched = old.launched
        }
        voyagePlans = voyagePlans.filter { $0.ship != ship } + [plan]
    }

    /// The next plan revision, kept inside the bound a restore accepts.
    func nextPlanRevision() throws -> Int {
        guard planCounter >= 0, planCounter < Int.max - 2 else { throw CommandRejection.arithmetic }
        return planCounter + 1
    }

    /// Editable stops never author work already signed, delivered or
    /// closed: a plan can't authorize a second signature. Stops in flight
    /// or approved as orders carry their own, signed at departure.
    func checkWork(_ itinerary: VoyageItinerary, ship: ShipID, locked: Int) throws {
        let taken = Set(consignments.map(\.id)).union(consignmentOutcomes.map(\.id))
        for stop in itinerary.stops.dropFirst(locked) {
            for job in [stop.offer].compactMap({ $0 }) + stop.through where taken.contains(Consignment.id(for: job)) {
                throw CommandRejection(.offerUnavailable, "\(job.lane.name) is already signed or closed. Remove it from the plan.")
            }
            // A backup must clear its own costs, as the leg that flies it
            // checks. Older saves with a negative floor still load.
            if case .adaptive(let load)? = stop.response, load.minimumNet < 0 {
                throw CommandRejection(.invalidQuantity, "A backup load’s minimum net can’t be below zero.")
            }
        }
    }

    /// Bounds and structure only: today's catalog lists are checked when
    /// work is signed, so retired content never strands a saved plan.
    func checkPlan(_ itinerary: VoyageItinerary, catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "A saved itinerary is malformed.")
        try itinerary.validate()
        // An empty plan is no plan: it is cleared, never stored, so every
        // accepted edit is one a restore accepts too.
        guard !itinerary.stops.isEmpty else { throw CommandRejection(.invalidState, "Add a stop, or clear the plan.") }
        guard itinerary.ports.allSatisfy({ catalog.stations[$0] != nil }),
              (itinerary.readyAt ?? .zero) <= currentTime.addingDays(TradeInstruction.maximumRouteDays) else { throw invalid }
        for stop in itinerary.stops {
            if let offer = stop.offer, !offer.hasConsistentTerms { throw invalid }
            if let cabin = stop.cabin, !(cabin.parties.count <= 64 && cabin.parties.allSatisfy(\.valid)) { throw invalid }
            // Direct-only work can never be authored as through freight.
            guard stop.through.allSatisfy({ job in
                job.hasConsistentTerms && job.eventID == nil && job.commission == nil && job.lane.passenger == nil
                    && job.lane.requiredHull == nil && catalog.construction(for: job.lane) == nil
            }) else { throw invalid }
        }
    }

    /// Validate every saved plan before any of it is used. A plan may be
    /// stale, made at a port the hull has left; the captain repairs it.
    func checkVoyagePlans(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "A saved itinerary does not match its ship.")
        let plans = voyagePlans
        guard plans.count <= max(1, player.ownedShips.count), Set(plans.map(\.ship)).count == plans.count,
              planCounter >= 0, planCounter < Int.max - 1 else { throw invalid }
        for plan in plans {
            guard player.ownedShips[plan.ship] != nil, plan.revision > 0, plan.revision <= planCounter,
                  plan.drafted >= .zero, plan.drafted <= currentTime, !plan.itinerary.stops.isEmpty else { throw invalid }
            // A launch mark names the flight in the air that flies the stop.
            if let launched = plan.launched {
                guard let flight = activeJourney, flight.id == launched, flight.ship == plan.ship,
                      flight.origin == plan.itinerary.origin, plan.launches(to: flight.destination) else { throw invalid }
            }
            // Work signed elsewhere since the plan was saved stays on it for
            // the captain to remove: the next edit or departure refuses it.
            try checkPlan(plan.itinerary, catalog: catalog)
        }
    }
}
