import OrbitalMechanics

/// A remote relief order takes two actual flights. The first carries the
/// existing hold intact. The second is priced at the predicted loading port.
/// Neither the cargo nor the contract is reserved by this calculation.
public struct ResponseRoute: Sendable {
    public let pickup: TransferQuote
    public let delivery: LoadPlan
    public let combinedNet: Int
}

public extension GameTransferPlanner {
    func responseRoute(for order: FreightOffer, in state: GameState, catalog: GameCatalog) -> ResponseRoute? {
        guard let origin = state.player.currentStation, origin != order.origin,
              let ship = state.player.boardedShip,
              let price = catalog.stations[origin]?.services.propellantUnitPrice, price > 0,
              order.isOpen(at: state.currentTime), order.eventID != nil,
              state.liveEvents.contains(where: { $0.openOrders.contains(order) }) else { return nil }

        var announced = catalog
        announced.stories = []
        var best: ResponseRoute?
        for leg in routes(from: state, to: order.origin, catalog: catalog) {
            guard leg.arrivalElapsedSeconds < order.dueAt.elapsedSeconds,
                  let cost = Int(exactly: Int128(max(0, leg.fuelRequired - ship.fuel)) * Int128(price)),
                  cost <= state.player.credits else { continue }
            var visit = state
            do {
                try visit.advanceMarkets(to: GameTime(elapsedSeconds: leg.arrivalElapsedSeconds), catalog: announced)
            } catch { continue }
            visit.player.credits -= cost
            visit.player.currentStation = order.origin
            visit.player.ownedShips[ship.id]?.fuel = leg.projectedArrivalFuel
            visit.player.ownedShips[ship.id]?.fuelPurchasesAtPort = 0
            visit.board = .posted(for: visit, catalog: catalog)
            let desk = FreightDesk(state: visit, catalog: catalog, planner: self, destinations: [order.destination])
            guard let delivery = desk.jobs.first(where: { $0.id == order.id })?.best, delivery.affordable,
                  let net = Int(exactly: Int128(delivery.forecast.net) - Int128(leg.fuelRequired) * Int128(price)) else { continue }
            if let best, best.combinedNet >= net { continue }
            best = ResponseRoute(pickup: leg, delivery: delivery, combinedNet: net)
        }
        return best
    }
}
