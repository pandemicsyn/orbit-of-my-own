import GameCore

extension ShippingNetwork {
    /// Public buyers' response to recent supply, rival haulers and the
    /// carrier season. See ECONOMY_PLAN.md#competing-for-public-freight
    /// before changing a value. Saved agreements keep their posted terms.
    var freightDemand: FreightDemandRules {
        FreightDemandRules(
            supplyPercent: 10, supplyLimit: 4, supplyRecoveryDays: 75,
            routePercent: 8, routeLimit: 5, routeRecoveryDays: 60, specialistShare: 50,
            seasonDays: 120, rivalPermille: 250, rivalPercent: -20, shortagePermille: 250, shortagePercent: 25,
            lowestPercent: -55, highestPercent: 40
        )
    }
}

public extension FreightOffer {
    /// A short label for a board row, or nil at the catalog rate.
    var demandTitle: String? {
        guard let demand else { return nil }
        if demand.season == .carrierShortage && demand.percent > 0 { return "Short of carriers \(Self.signed(demand.percent))" }
        return "Market rate \(Self.signed(demand.percent))"
    }

    /// Why the buyer moved base pay, one sentence per cause, in the order
    /// the captain can act on them. A settled receipt keeps the causes but
    /// drops dates that its own delivery has since overtaken.
    func demandNotes(in catalog: GameCatalog, settled: Bool = false) -> [String] {
        guard let demand else { return [] }
        func port(_ id: StationID) -> String { catalog.stations[id]?.displayName ?? id.rawValue }
        func day(_ time: GameTime) -> String { "day \(time.elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds)" }
        let good = catalog.commodities[commodity]?.displayName ?? commodity.rawValue
        var notes: [String] = []
        if demand.supplyPercent != 0 {
            let loads = demand.recentShipments == 1 ? "1 recent load" : "\(demand.recentShipments) recent loads"
            notes.append("\(port(destination)) is still using \(loads) of \(good) from you \(Self.signed(demand.supplyPercent))")
        }
        if demand.routePercent != 0 {
            let runs = demand.recentRuns == 1 ? "your last run" : "your \(demand.recentRuns) recent runs"
            notes.append("Rival haulers joined the \(port(origin))–\(port(destination)) route after \(runs) \(Self.signed(demand.routePercent))")
        }
        switch (demand.season, demand.seasonEnds) {
        case (.rivalCarriers?, _) where settled:
            notes.append("A rival convoy held this buyer’s contract \(Self.signed(demand.seasonPercent))")
        case (.carrierShortage?, _) where settled:
            notes.append("The buyer’s regular carrier was laid up \(Self.signed(demand.seasonPercent))")
        case (.rivalCarriers?, let end?):
            notes.append("A rival convoy holds this buyer’s contract until \(day(end)) \(Self.signed(demand.seasonPercent))")
        case (.carrierShortage?, let end?):
            notes.append("The buyer’s regular carrier is laid up until \(day(end)) \(Self.signed(demand.seasonPercent))")
        default: break
        }
        let total = demand.supplyPercent + demand.routePercent + demand.seasonPercent
        if total != demand.percent { notes.append("Limited to \(Self.signed(demand.percent)) of base pay") }
        if !settled, let recovered = demand.recoveredBy {
            notes.append("Back to the full rate by \(day(recovered)) if you deliver elsewhere")
        }
        return notes
    }

    private static func signed(_ percent: Int) -> String {
        percent > 0 ? "+\(percent)%" : "−\(-percent)%"
    }
}
