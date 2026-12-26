import OrbitalMechanics

/// A full hold tests earning potential. Only the matched pair can price
/// a conversion: same departure, goods, quantity, burn and local fuel rate.
public struct RefitRoute: Sendable {
    public let current: DealerTrial?
    public let proposed: DealerTrial?
    public let matched: MatchedLoad?

    public struct MatchedLoad: Sendable {
        public let current: DealerTrial
        public let proposed: DealerTrial
        public let unitPrice: Int
        public let currentFuelCost: Int
        public let proposedFuelCost: Int
        public let installation: Int?

        public var inRange: Bool { current.full.withinTank && proposed.full.withinTank }
        public var secondsChange: Int64? {
            guard inRange else { return nil }
            return proposed.full.flightDurationSeconds - current.full.flightDurationSeconds
        }
        public var savings: Int? { inRange ? currentFuelCost - proposedFuelCost : nil }
        public var flights: Int? {
            guard let installation, let savings else { return nil }
            return RefitRoute.breakEven(cost: installation, saving: savings)
        }
    }

    static func breakEven(cost: Int, saving: Int) -> Int? {
        guard cost > 0, saving > 0 else { return nil }
        return 1 + (cost - 1) / saving
    }
}

public extension GameState {
    private func installationQuote(before: ShipState, after: ShipState, at origin: StationID,
                                   catalog: GameCatalog) -> OutfitQuote? {
        guard before.id == after.id, before.hull == after.hull, orders.active == nil,
              let quote = try? outfitQuote(ShipPlanFit(after), for: before.id, catalog: catalog),
              quote.ship == before, quote.refitted == after, quote.station == origin else { return nil }
        return quote
    }

    func refitRoute(
        from origin: StationID, to destination: StationID, loading item: CommodityID, burn: BurnProfile,
        before: ShipState, after: ShipState, catalog: GameCatalog, planner: GameTransferPlanner
    ) -> RefitRoute {
        func trial(_ ship: ShipState, count: Int? = nil) -> DealerTrial? {
            loadTrial(ship, at: origin, to: destination, loading: item, burn: burn, catalog: catalog,
                      planner: planner, searchForWindow: false, quantity: count)
        }
        let a = trial(before), b = trial(after)
        func compare() -> RefitRoute.MatchedLoad? {
            guard let a, let b, let price = catalog.stations[origin]?.services.propellantUnitPrice, price > 0,
                  let book = try? pricing(at: origin, for: item, catalog: catalog) else { return nil }
            let count = min(a.quantity, b.quantity, book.listing.stock)
            guard count > 0,
                  let left = count == a.quantity ? a : trial(before, count: count),
                  let right = count == b.quantity ? b : trial(after, count: count),
                  left.cost != nil, left.cost == right.cost,
                  left.full.departureElapsedSeconds == currentTime.elapsedSeconds,
                  right.full.departureElapsedSeconds == currentTime.elapsedSeconds,
                  left.full.flightDurationSeconds > 0, right.full.flightDurationSeconds > 0,
                  left.full.fuelRequired > 0, right.full.fuelRequired > 0,
                  let first = Int(exactly: Int128(price) * Int128(left.full.fuelRequired)),
                  let second = Int(exactly: Int128(price) * Int128(right.full.fuelRequired)) else { return nil }
            // Dealer comparisons, overhauls and unavailable fits have no
            // installation payback. Never substitute a list price.
            let installation = installationQuote(before: before, after: after, at: origin, catalog: catalog)?.cost
            return .init(current: left, proposed: right, unitPrice: price, currentFuelCost: first,
                         proposedFuelCost: second, installation: installation)
        }
        return RefitRoute(current: a, proposed: b, matched: compare())
    }

    /// One real board example, on its own load and deadline. Its net
    /// belongs to this posting alone and never enters the fuel estimate.
    func newlyAvailableWork(
        before: ShipState, after: ShipState, burn: BurnProfile, catalog: GameCatalog, planner: GameTransferPlanner
    ) -> DealerTrial? {
        guard let origin = player.currentStation,
              let quote = installationQuote(before: before, after: after, at: origin, catalog: catalog),
              quote.balance >= 0 else { return nil }
        for offer in board.offers where offer.origin == origin && !catalog.canHaul(offer.lane, on: before)
            && catalog.canHaul(offer.lane, on: after) {
            if let trial = loadTrial(after, at: origin, to: offer.destination, loading: offer.commodity,
                                     burn: burn, catalog: catalog, planner: planner,
                                     searchForWindow: false, quantity: offer.quantity, contract: offer),
               let cost = trial.cost, cost <= quote.balance,
               let forecast = trial.forecast, forecast.manifest.contract?.id == offer.id,
               forecast.net > 0, forecast.unsold == 0 { return trial }
        }
        return nil
    }
}
