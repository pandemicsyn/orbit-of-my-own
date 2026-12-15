/// A public view of a port at one instant. It contains no captain identity,
/// personal account, unpublished order or future event.
public struct SettlementReport: Identifiable, Sendable {
    public var id: String { plan.id }
    public let plan: SettlementPlan
    public let progress: SettlementProgress
    public var phase: SettlementProgress.Phase { progress.phase }
    public let periods: [SettlementProgress.Period]
    public let unitsThisYear: Int
    public let nextPeriod: GameTime?
    public let shortfall: Int
    public let residents: Int
    public let shift: ProductionLine.Flow?
    public var qualifyingYears: Int { periods.filter { $0.units >= plan.annualUnits }.count }
    public var commission: FreightLane? { phase == .funded ? plan.construction : nil }
    public var currentRequests: [FreightLane] {
        if let commission { return [commission] }
        return phase.shifts > 0 ? [plan.feed, plan.export] : []
    }
}

extension MarketListing {
    func shortfall(to target: Int) -> Int {
        max(0, target - stock - (stockMilli % 1_000 > 0 ? 1 : 0))
    }
}

public extension GameState {
    func settlementReports(catalog: GameCatalog) -> [SettlementReport] {
        catalog.settlements.values.sorted { $0.id < $1.id }.compactMap { plan in
            guard let market = markets[plan.station], let stock = market.listings[plan.evidence],
                  let rule = catalog.stations[plan.station]?.marketRules[plan.evidence] else { return nil }
            let progress = market.settlement ?? SettlementProgress(id: plan.id)
            let periods = progress.evidence(at: currentTime)
            let year = progress.year(at: currentTime)
            let units = periods.first { $0.year == year }?.units ?? 0
            let next = progress.phase.collecting ? progress.since?.addingDays((year + 1) * SettlementPlan.yearDays) : nil
            let flow = market.shift(in: catalog).flatMap { shift in
                allocation(shift, at: plan.station, first: false, catalog: catalog)
            }
            return SettlementReport(plan: plan, progress: progress, periods: periods,
                                    unitsThisYear: units, nextPeriod: next, shortfall: stock.shortfall(to: rule.targetStock),
                                    residents: market.residents(in: catalog), shift: flow)
        }
    }

    /// On shared tooling the original works has first call on the feedstock.
    /// The two public reports always add to the one measured warehouse flow.
    func production(for site: IndustrySite, catalog: GameCatalog) -> ProductionLine.Flow? {
        guard let market = markets[site.station], market.host(in: catalog)?.id == site.id,
              let line = market.operatingLine(in: catalog) else { return nil }
        return allocation(line, at: site.station, first: true, catalog: catalog)
    }

    func production(for site: StationProject, catalog: GameCatalog) -> ProductionLine.Flow? {
        guard markets[site.station]?.project?.isComplete(site) == true else { return nil }
        return allocation(site.production, at: site.station, first: true, catalog: catalog)
    }

    func production(for site: Workshop, catalog: GameCatalog) -> ProductionLine.Flow? {
        allocation(site.recipe, at: site.station, first: true, catalog: catalog)
    }

    private func allocation(_ line: ProductionLine, at port: StationID, first: Bool,
                            catalog: GameCatalog) -> ProductionLine.Flow? {
        guard let market = markets[port],
              let full = market.productionLines(in: catalog).first(where: { $0.input == line.input && $0.output == line.output }),
              let flow = try? market.production(at: currentTime, catalog: catalog, events: liveEvents,
                                                reservation: activeJourney?.manifest.contract, line: full) else { return nil }
        let offset = first ? 0 : full.inputMilliPerDay - line.inputMilliPerDay
        let amount = max(0, min(line.inputMilliPerDay, flow.inputMilli - offset))
        return .init(inputMilli: amount, outputMilli: amount / line.inputPerBatch * line.outputPerInput,
                     status: amount == line.inputMilliPerDay ? .running : flow.status)
    }
}
