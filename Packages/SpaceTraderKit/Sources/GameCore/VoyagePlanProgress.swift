import Foundation
import OrbitalMechanics

// How play moves the saved plan on. A launch records the flight that flies
// the first stop. When a flight lands, the stop is dropped only if that
// flight flew it (`fliesFirstStop`) and signed every through job the stop
// authored; any other arrival leaves the plan for review. Goods bought at
// the berth fill the first stop's purchase, so a departure never buys them
// twice. Each change to the stops takes a new revision, so a command made
// from the old one is stale.

extension GameState {
    /// Remember that `flight` launched the plan's first stop: to its port,
    /// or, for an approved backup on the final stop, to the backup's port.
    mutating func markLaunched(_ flight: ActiveJourney, ship: ShipID) {
        guard let index = voyagePlans.firstIndex(where: { $0.ship == ship }),
              voyagePlans[index].itinerary.origin == flight.origin,
              voyagePlans[index].launches(to: flight.destination) else { return }
        voyagePlans[index].launched = flight.id
    }

    /// The flight carried the plan's first leg as authored: its direct job,
    /// its parties and every job it signs. Then the plan moves on from the
    /// new port. Any other arrival leaves the plan for the captain, who
    /// sees that it was made at another port.
    mutating func advanceVoyagePlan(after journey: ActiveJourney) {
        guard let index = voyagePlans.firstIndex(where: { $0.ship == journey.ship }) else { return }
        let plan = voyagePlans[index]
        if plan.launched == journey.id { voyagePlans[index].launched = nil }
        // Only the plan's own launch, or a flight carrying the stop's named
        // work. Another flight to the same port leaves the plan as it was.
        guard plan.fliesFirstStop(journey), let first = plan.itinerary.stops.first,
              let revision = try? nextPlanRevision() else { return }
        let signed = Set((player.ownedShips[journey.ship]?.consignments ?? []).map(\.id))
            .union(consignmentOutcomes.filter { $0.ship == journey.ship && $0.at >= journey.departedAt }.map(\.id))
            .union((ledger.lastVoyage(of: journey.ship).map { $0.journey.id == journey.id ? $0.throughDeliveries : [] } ?? []).map(\.id))
        guard first.through.allSatisfy({ signed.contains(Consignment.id(for: $0)) }) else { return }
        var next = plan.itinerary
        guard (try? next.reorigin(journey.destination, dropping: 1)) != nil else { return }
        planCounter = revision
        if next.stops.isEmpty {
            voyagePlans.remove(at: index)
        } else {
            voyagePlans[index] = VoyagePlan(ship: plan.ship, itinerary: next, revision: revision, drafted: currentTime)
        }
    }

    /// Goods bought at the berth fill the plan's first purchase of that
    /// item, so a departure never buys them a second time. The plan's other
    /// work, limits and stops stay as the captain set them.
    mutating func absorbPurchase(_ item: CommodityID, _ quantity: Int, at station: StationID, ship: ShipID) {
        guard quantity > 0, let index = voyagePlans.firstIndex(where: { $0.ship == ship }), lockedStops(for: ship) == 0,
              let revision = try? nextPlanRevision() else { return }
        var itinerary = voyagePlans[index].itinerary
        guard itinerary.origin == station, let first = itinerary.stops.first,
              let slot = first.purchases.firstIndex(where: { $0.item == item }) else { return }
        guard (try? itinerary.update(at: 0, { stop in
            let left = stop.purchases[slot].quantity - min(quantity, stop.purchases[slot].quantity)
            if left > 0 { stop.purchases[slot].quantity = left } else { stop.purchases.remove(at: slot) }
        })) != nil else { return }
        planCounter = revision
        voyagePlans[index] = VoyagePlan(ship: ship, itinerary: itinerary, revision: revision, drafted: currentTime)
    }
}
