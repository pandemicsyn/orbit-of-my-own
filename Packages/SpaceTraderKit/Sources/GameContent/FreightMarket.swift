import GameCore

extension ShippingNetwork {
    /// Public buyers' response to recent supply, rival haulers and the
    /// carrier season. See ECONOMY_PLAN.md#competing-for-public-freight
    /// before changing a value. Any change needs a new edition, with the
    /// replaced rules appended to `earlierFreightDemand`, so saved and
    /// signed postings are still checked against the rules that set them.
    var freightDemand: FreightDemandRules {
        FreightDemandRules(
            edition: 1,
            supplyPercent: 10, supplyLimit: 4, supplyRecoveryDays: 75,
            routePercent: 8, routeLimit: 5, routeRecoveryDays: 60, specialistShare: 25,
            seasonDays: 90, rivalPermille: 250, rivalPercent: -12, shortagePermille: 250, shortagePercent: 25,
            lowestPercent: -40, highestPercent: 40
        )
    }

    /// Editions released before `freightDemand`, oldest first. Never
    /// remove one: a career may hold a posting priced by it.
    var earlierFreightDemand: [FreightDemandRules] { [] }
}

public extension FreightOffer {
    /// A short label for a board row, or nil at the catalog rate.
    var demandTitle: String? {
        guard let demand, demand.isWellFormed else { return nil }
        if demand.season == .carrierShortage && demand.percent > 0 { return "Short of carriers \(Self.signed(demand.percent))" }
        return "Market rate \(Self.signed(demand.percent))"
    }

    /// Why the buyer moved base pay, one sentence per cause, in the order
    /// the captain can act on them. An open posting also says how fast
    /// later postings recover. A settled receipt keeps only the causes,
    /// since its own delivery has changed what comes next.
    func demandNotes(in catalog: GameCatalog, settled: Bool = false) -> [String] {
        guard let demand, demand.isWellFormed else { return [] }
        func port(_ id: StationID) -> String { catalog.stations[id]?.displayName ?? id.rawValue }
        func day(_ time: GameTime) -> String { "day \(time.elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds)" }
        func days(_ count: Int) -> String { count == 1 ? "day" : "\(count) days" }
        let good = catalog.commodities[commodity]?.displayName ?? commodity.rawValue
        // Later postings recover under the rules in force now, whatever
        // edition priced this one.
        let rules = settled ? nil : catalog.freightDemand
        var notes: [String] = []
        if demand.supplyPercent != 0 {
            let loads = demand.recentShipments == 1 ? "1 recent load" : "\(demand.recentShipments) recent loads"
            var note = "\(port(destination)) is still using \(loads) of \(good) from you \(Self.signed(demand.supplyPercent))"
            if let rules { note += ". Later postings recover as it uses one load every \(days(rules.supplyRecoveryDays))" }
            notes.append(note)
        }
        if demand.routePercent != 0 {
            let runs = demand.recentRuns == 1 ? "your last run" : "your \(demand.recentRuns) recent runs"
            var note = "Rival haulers joined the \(port(origin))–\(port(destination)) route after \(runs) \(Self.signed(demand.routePercent))"
            if let rules { note += ". One run wears off every \(days(rules.routeRecoveryDays))" }
            notes.append(note)
        }
        switch (demand.season, demand.seasonEnds) {
        case (.rivalCarriers?, _) where settled:
            notes.append("A rival convoy held this buyer’s contract \(Self.signed(demand.seasonPercent))")
        case (.carrierShortage?, _) where settled:
            notes.append("The buyer’s regular carrier was laid up \(Self.signed(demand.seasonPercent))")
        case (.rivalCarriers?, let end?):
            notes.append("Posted while a rival convoy held this buyer’s contract, for the season to \(day(end)) \(Self.signed(demand.seasonPercent))")
        case (.carrierShortage?, let end?):
            notes.append("Posted while the buyer’s regular carrier was laid up, for the season to \(day(end)) \(Self.signed(demand.seasonPercent))")
        default: break
        }
        let total = Int128(demand.supplyPercent) + Int128(demand.routePercent) + Int128(demand.seasonPercent)
        if total != Int128(demand.percent) { notes.append("Limited to \(Self.signed(demand.percent)) of base pay") }
        return notes
    }

    private static func signed(_ percent: Int) -> String {
        percent > 0 ? "+\(percent)%" : "−\(percent.magnitude)%"
    }
}
