/// An explanation of the next midnight at the current rates. A forecast may
/// cross new published events and therefore uses the whole timeline below.
public struct FactoryReport: Equatable, Sendable, Identifiable {
    public let recipe: EconomyModule.Recipe
    public let batchesMilli: Int
    public let missing: [CommodityID]
    public let storageLimited: Bool
    public var id: String { recipe.id }
    public var outputMilli: Int { batchesMilli * recipe.output.units }
    public var runningAtCapacity: Bool { batchesMilli == recipe.batchesMilliPerDay }
    public func consumed(_ item: CommodityID) -> Int {
        batchesMilli * (recipe.inputs.first { $0.item == item }?.units ?? 0)
    }
}

public extension GameState {
    func factories(at station: StationID, catalog: GameCatalog) throws -> [FactoryReport] {
        guard let market = markets[station] else { throw CommandRejection(.wrongStation, "No such exchange.") }
        return try market.factories(at: currentTime, catalog: catalog, events: liveEvents,
                                    reservation: activeJourney?.manifest.contract)
    }
}

/// Compile the connected inventory once per interval. Dense slots avoid
/// dictionary lookups in the midnight loop, including long offline runs.
private struct ProductionShift {
    struct Bin {
        let item: CommodityID
        let timeline: MarketTimeline
        let reserved: Int
        var listing: MarketListing
        var previous = 0
        var available = 0
        var room = 0
    }

    struct Job {
        struct Input { let slot: Int, units: Int }
        let inputs: [Input]
        let output, units, requested: Int
        let recipe: EconomyModule.Recipe?
    }

    var bins: [Bin] = []
    var jobs: [Job] = []
    var handled: Set<CommodityID> = []

    init(_ recipes: [EconomyModule.Recipe], legacy: [ProductionLine], market: MarketState,
         catalog: GameCatalog, events: [WorldEvent], reservation: FreightOffer?) throws {
        let station = market.station
        var slots: [CommodityID: Int] = [:]
        var inventory: [Bin] = []
        func slot(_ item: CommodityID) throws -> Int {
            if let index = slots[item] { return index }
            guard let listing = market.listings[item], let rule = catalog.stations[station]?.marketRules[item] else {
                throw CommandRejection(.invalidState, "Missing recipe inventory at " + station.rawValue)
            }
            let base = market.baseRule(rule, for: item, in: catalog)
            let index = inventory.count
            slots[item] = index
            inventory.append(.init(item: item, timeline: .init(at: station, item: item, rule: base, events: events),
                                   reserved: market.reservedSpace(for: item, reservation: reservation, catalog: catalog),
                                   listing: listing))
            return index
        }
        // Existing concession and settlement lines retain their priority
        // when a new module requests material from the same warehouse.
        for line in legacy where recipes.contains(where: { $0.uses(line.input) || $0.uses(line.output) }) {
            let input = Job.Input(slot: try slot(line.input), units: line.inputPerBatch)
            jobs.append(Job(inputs: [input], output: try slot(line.output), units: line.outputPerInput,
                            requested: line.inputMilliPerDay / line.inputPerBatch, recipe: nil))
        }
        for recipe in recipes {
            let inputs = try recipe.inputs.map { Job.Input(slot: try slot($0.item), units: $0.units) }
            jobs.append(Job(inputs: inputs, output: try slot(recipe.output.item), units: recipe.output.units,
                            requested: recipe.batchesMilliPerDay, recipe: recipe))
        }
        bins = inventory
        handled = Set(slots.keys)
    }

    func rates(_ time: GameTime) throws -> [MarketPricing.DailyFlow] {
        try bins.map { bin in
            let terms = bin.timeline.conditions(at: time)
            let book = try MarketPricing(rule: terms.rule, listing: bin.listing)
            return try .init(book, reserved: bin.reserved, carriers: terms.carriers)
        }
    }

    /// All producers see the same opening stock. Reserve local demand and
    /// signed berth space first. Allocate complete milli-batches in authored
    /// priority order. No output may feed the next machine until tomorrow.
    mutating func run(_ flows: [MarketPricing.DailyFlow], report: ((FactoryReport) -> Void)? = nil) {
        for i in bins.indices {
            let opening = bins[i].listing.stockMilli
            let ordinary = flows[i].next(opening)
            bins[i].previous = opening
            bins[i].available = min(opening, ordinary)
            bins[i].room = flows[i].limit - max(opening, ordinary)
            bins[i].listing.stockMilli = ordinary
        }
        for job in jobs {
            let space = bins[job.output].room / job.units
            var batches = min(job.requested, space)
            for part in job.inputs {
                batches = min(batches, bins[part.slot].available / part.units)
            }
            if let report, let recipe = job.recipe {
                let missing = job.inputs.compactMap { part -> CommodityID? in
                    let bin = bins[part.slot]
                    return bin.available / part.units < job.requested ? bin.item : nil
                }
                report(FactoryReport(recipe: recipe, batchesMilli: batches, missing: missing,
                                     storageLimited: space < job.requested))
            }
            guard batches > 0 else { continue }
            for part in job.inputs {
                let consumed = batches * part.units
                bins[part.slot].available -= consumed
                bins[part.slot].listing.stockMilli -= consumed
            }
            let made = batches * job.units
            bins[job.output].room -= made
            bins[job.output].listing.stockMilli += made
        }
    }

    mutating func advance(from start: GameTime, to end: GameTime, sample: StockSample?) throws {
        let day = CoreLoopCommandHandler.gameDaySeconds
        var cursor = start
        if start == end { _ = try rates(start); return }
        let boundaries = bins.flatMap { $0.timeline.boundaries } + [end]
        for boundary in boundaries.sorted() where boundary > cursor && boundary <= end {
            let flows = try rates(cursor)
            var midnight = cursor.elapsedSeconds / day
            let finish = boundary.elapsedSeconds / day
            let longInterval = finish - midnight > 2_000
            var seen: [[Int]: Int64] = [:]
            while midnight < finish {
                run(flows)
                midnight += 1
                var changed = false
                for bin in bins where bin.previous != bin.listing.stockMilli {
                    changed = true
                    sample?(GameTime(elapsedSeconds: midnight * day), bin.item, bin.listing)
                }
                if !changed { break }
                // At constant rates a repeated *whole* inventory repeats all
                // future readings too. The first cycle already sampled every
                // price threshold. Forget the cache at the next rate change.
                if longInterval {
                    let key = bins.map { $0.listing.stockMilli }
                    if let earlier = seen[key] {
                        let period = midnight - earlier
                        midnight += (finish - midnight) / period * period
                    } else if seen.count < 16_384 { seen[key] = midnight }
                }
            }
            cursor = boundary
        }
    }
}

extension MarketState {
    func factories(at date: GameTime, catalog: GameCatalog, events: [WorldEvent],
                   reservation: FreightOffer?) throws -> [FactoryReport] {
        guard let recipes = catalog.economyRecipes[station], !recipes.isEmpty else { return [] }
        var shift = try ProductionShift(recipes, legacy: productionLines(in: catalog), market: self,
                                        catalog: catalog, events: events, reservation: reservation)
        var results: [FactoryReport] = []
        let flows = try shift.rates(date)
        shift.run(flows) { results.append($0) }
        return results
    }

    /// Quotes, settlement inspections and actual warehouse movement share
    /// the exact same shifts. Keep isolated pairs on their small fast path.
    mutating func advanceIndustry(through date: GameTime, catalog: GameCatalog, reservation: FreightOffer?,
                                  events: [WorldEvent], sample: StockSample?) throws -> Set<CommodityID> {
        let legacy = productionLines(in: catalog)
        var handled: Set<CommodityID> = []
        if let recipes = catalog.economyRecipes[station], !recipes.isEmpty {
            var shift = try ProductionShift(recipes, legacy: legacy, market: self, catalog: catalog,
                                            events: events, reservation: reservation)
            try shift.advance(from: lastUpdatedAt, to: date, sample: sample)
            for bin in shift.bins { listings[bin.item] = bin.listing }
            handled = shift.handled
        }
        for line in legacy where !handled.contains(line.input) {
            try advanceProduction(line, through: date, catalog: catalog,
                                  reservation: reservation, events: events, sample: sample)
            handled.insert(line.input)
            handled.insert(line.output)
        }
        return handled
    }
}
