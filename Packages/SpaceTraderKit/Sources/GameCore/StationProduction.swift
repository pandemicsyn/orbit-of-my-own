/// A conversion rate in thousandths of a traded unit per absolute midnight.
/// Recipes use integer batches to preserve fractional inventories exactly.
public struct ProductionLine: Codable, Equatable, Sendable {
    public let input, output: CommodityID
    public let inputMilliPerDay: Int
    public let outputPerInput: Int
    public let inputPerBatch: Int

    package init(input: CommodityID, output: CommodityID, inputMilliPerDay: Int, outputPerInput: Int, inputPerBatch: Int = 1) {
        self.inputPerBatch = inputPerBatch
        self.input = input
        self.output = output
        self.inputMilliPerDay = inputMilliPerDay
        self.outputPerInput = outputPerInput
    }

    public struct Flow: Equatable, Sendable {
        public let inputMilli, outputMilli: Int
        public let status: Status
        public enum Status: Sendable { case running, needsInput, storageLimited }
    }

    /// Do not spend a delivery that has yet to dock. The same check at the
    /// end of the shift protects stock needed by local consumers and space
    /// already committed to other production or a signed shipment.
    fileprivate func run(
        input source: inout MarketListing, output product: inout MarketListing,
        supply: MarketPricing.DailyFlow, demand: MarketPricing.DailyFlow
    ) -> Flow {
        let afterSupply = supply.next(source.stockMilli)
        let afterDemand = demand.next(product.stockMilli)
        let available = min(source.stockMilli, afterSupply)
        let space = (demand.limit - max(product.stockMilli, afterDemand)) / outputPerInput
        let batches = min(inputMilliPerDay / inputPerBatch, available / inputPerBatch, space)
        let consumed = batches * inputPerBatch
        let made = batches * outputPerInput
        source.stockMilli = afterSupply - consumed
        product.stockMilli = afterDemand + made
        let status: Flow.Status = consumed == inputMilliPerDay ? .running : available / inputPerBatch < space ? .needsInput : .storageLimited
        return Flow(inputMilli: consumed, outputMilli: made, status: status)
    }
}

/// Only the two interdependent listings share a clock. Every other listing
/// retains its independent fast path, including those at the same station.
private struct ProductionPeriod {
    let line: ProductionLine
    let input, output: MarketTimeline
    let reservedInput, reservedOutput: Int
    var source, product: MarketListing

    init(_ line: ProductionLine, market: MarketState, catalog: GameCatalog, events: [WorldEvent],
         reservation: FreightOffer?) throws {
        let port = market.station
        guard let rules = catalog.stations[port]?.marketRules, let sourceRule = rules[line.input],
              let productRule = rules[line.output], let source = market.listings[line.input],
              let product = market.listings[line.output] else { throw CommandRejection.arithmetic }
        self.line = line
        self.source = source
        self.product = product
        input = MarketTimeline(at: port, item: line.input, rule: market.baseRule(sourceRule, for: line.input, in: catalog), events: events)
        output = MarketTimeline(at: port, item: line.output, rule: market.baseRule(productRule, for: line.output, in: catalog), events: events)
        reservedInput = market.reservedSpace(for: line.input, reservation: reservation, catalog: catalog)
        reservedOutput = market.reservedSpace(for: line.output, reservation: reservation, catalog: catalog)
    }

    func rates(at date: GameTime) throws -> (MarketPricing.DailyFlow, MarketPricing.DailyFlow) {
        let supply = input.conditions(at: date)
        let demand = output.conditions(at: date)
        return try (
            .init(MarketPricing(rule: supply.rule, listing: source), reserved: reservedInput, carriers: supply.carriers),
            .init(MarketPricing(rule: demand.rule, listing: product), reserved: reservedOutput, carriers: demand.carriers)
        )
    }

    mutating func advance(from start: GameTime, to end: GameTime, sample: StockSample?) throws {
        let day = CoreLoopCommandHandler.gameDaySeconds
        var cursor = start
        // Validate the actual reservation even on a zero-day restore.
        if start == end { _ = try rates(at: start); return }
        for boundary in (input.boundaries + output.boundaries + [end]).sorted() where boundary > cursor && boundary <= end {
            let (supply, demand) = try rates(at: cursor)
            for midnight in (cursor.elapsedSeconds / day)..<(boundary.elapsedSeconds / day) {
                let oldInput = source, oldOutput = product
                _ = line.run(input: &source, output: &product, supply: supply, demand: demand)
                // With constant rates a repeated pair remains stable until the
                // next event boundary. Never stop on just one stable listing.
                if oldInput == source && oldOutput == product { break }
                if let sample {
                    let date = GameTime(elapsedSeconds: (midnight + 1) * day)
                    if source != oldInput { sample(date, line.input, source) }
                    if product != oldOutput { sample(date, line.output, product) }
                }
            }
            cursor = boundary
        }
    }
}

extension MarketState {
    mutating func advanceProduction(
        _ line: ProductionLine, through date: GameTime, catalog: GameCatalog,
        reservation: FreightOffer?, events: [WorldEvent], sample: StockSample?
    ) throws {
        var run = try ProductionPeriod(line, market: self, catalog: catalog, events: events, reservation: reservation)
        try run.advance(from: lastUpdatedAt, to: date, sample: sample)
        listings[line.input] = run.source
        listings[line.output] = run.product
    }

    func productionLines(in catalog: GameCatalog) -> [ProductionLine] {
        var lines = operatingLine(in: catalog).map { [$0] } ?? []
        for site in catalog.workshops where site.station == station { lines.append(site.recipe) }
        if let extra = shift(in: catalog) {
            if let index = lines.firstIndex(where: { $0.input == extra.input && $0.output == extra.output }) {
                let shared = lines[index]
                lines[index] = ProductionLine(input: shared.input, output: shared.output,
                                              inputMilliPerDay: shared.inputMilliPerDay + extra.inputMilliPerDay,
                                              outputPerInput: shared.outputPerInput, inputPerBatch: shared.inputPerBatch)
            } else {
                lines.append(extra)
            }
        }
        return lines
    }

    func production(at date: GameTime, catalog: GameCatalog, events: [WorldEvent],
                    reservation: FreightOffer?, line selected: ProductionLine? = nil) throws -> ProductionLine.Flow? {
        guard let line = selected ?? productionLines(in: catalog).first else { return nil }
        var run = try ProductionPeriod(line, market: self, catalog: catalog, events: events, reservation: reservation)
        let (supply, demand) = try run.rates(at: date)
        return line.run(input: &run.source, output: &run.product, supply: supply, demand: demand)
    }

    func pricing(for item: CommodityID, at date: GameTime, catalog: GameCatalog,
                 events: [WorldEvent], reservation: FreightOffer?) throws -> MarketPricing {
        guard let listing = listings[item], let rule = catalog.stations[station]?.marketRules[item] else {
            throw CommandRejection(.unknownCommodity, "This station does not trade this cargo.")
        }
        var effective = baseRule(rule, for: item, in: catalog).adjusted(at: station, for: item, on: date, events: events)
        if let line = productionLines(in: catalog).first(where: { item == $0.input || item == $0.output }),
           let flow = try production(at: date, catalog: catalog, events: events, reservation: reservation, line: line) {
            if item == line.input {
                effective.consumptionMilliPerDay = try checkedCredits(Int128(effective.consumptionMilliPerDay) + Int128(flow.inputMilli))
            } else {
                effective.productionMilliPerDay = try checkedCredits(Int128(effective.productionMilliPerDay) + Int128(flow.outputMilli))
            }
        }
        if catalog.economyRecipes[station]?.contains(where: { $0.uses(item) }) == true {
            for report in try factories(at: date, catalog: catalog, events: events, reservation: reservation) {
                if report.recipe.output.item == item {
                    effective.productionMilliPerDay = try checkedCredits(Int128(effective.productionMilliPerDay) + Int128(report.outputMilli))
                }
                effective.consumptionMilliPerDay = try checkedCredits(Int128(effective.consumptionMilliPerDay) + Int128(report.consumed(item)))
            }
        }
        return try MarketPricing(rule: effective, listing: listing)
    }
}

public extension GameState {
    func production(at station: StationID, catalog: GameCatalog) -> ProductionLine.Flow? {
        try? markets[station]?.production(at: currentTime, catalog: catalog, events: liveEvents,
                                         reservation: activeJourney?.manifest.contract)
    }
}
