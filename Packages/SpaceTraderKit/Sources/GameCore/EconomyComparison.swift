import Foundation
import OrbitalMechanics

/// No captain, balance, destination, manifest, limit or private headline
/// crosses the agent boundary. The order engine runs on two isolated copies.
public struct OrderImpact: Encodable, Sendable {
    public struct Result: Encodable, Sendable {
        public let stopped, waited, diverted: Bool
        public let completedLegs: Int
    }

    public let baseline, proposed: Result
    public let interrupted: Bool
    /// Standing work has a much longer authorization than an itinerary.
    /// Limit the rehearsal, and tell the author where observations end.
    public let windowDays: Int?

    init(baseline: Result, proposed: Result, windowDays: Int? = nil) {
        self.windowDays = windowDays
        self.baseline = baseline
        self.proposed = proposed
        interrupted = proposed.stopped && !baseline.stopped
    }
}

extension GameState {
    func replayOrders(startInDays: Int, catalog: GameCatalog, proposedCatalog: GameCatalog? = nil,
                      inject: (inout GameState) throws -> Void) throws -> OrderImpact? {
        guard let run = orders.active else { return nil }
        if case .purchase = run.instruction { return nil }
        let window = run.standing == nil ? nil : 365
        if let window, startInDays > window { return nil }
        let horizon = min(run.issued.addingDays(TradeInstruction.maximumRouteDays),
                          currentTime.addingDays(window ?? TradeInstruction.maximumRouteDays))
        let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
        var start = self
        start.commissions = nil
        start.master = nil
        start.orders.paused = false
        let old = orders.latest?.id ?? 0
        if startInDays > 0 {
            _ = try engine.advanceSimulation(to: currentTime.addingDays(startInDays), in: &start, catalog: catalog)
        }
        func follow(_ sample: GameState, using catalog: GameCatalog) throws -> OrderImpact.Result {
            var test = sample
            if test.orders.active != nil {
                _ = try engine.advanceSimulation(to: horizon,
                                                 in: &test, catalog: catalog)
            }
            if let previous = orders.standing, previous.end == nil, let current = test.orders.standing {
                return .init(stopped: current.end?.kind == .stopped, waited: current.waits > previous.waits,
                             diverted: false, completedLegs: current.arrived - previous.arrived)
            }
            let entries = test.orders.entries.filter { $0.id > old }
            return .init(stopped: entries.contains { $0.kind == .stopped },
                         waited: entries.contains { $0.kind == .waiting },
                         diverted: entries.contains { $0.usedAlternate == true },
                         completedLegs: entries.filter { $0.realizedNet != nil }.count)
        }
        let baseline = try follow(start, using: catalog)
        if start.orders.active != nil { try inject(&start) }
        return .init(baseline: baseline, proposed: try follow(start, using: proposedCatalog ?? catalog), windowDays: window)
    }
}

struct TestMarket: Hashable {
    let port: StationID
    let item: CommodityID
}

public struct EconomyComparison: Encodable, Sendable {
    public struct Market: Encodable, Sendable {
        public let station, commodity: String
        public let baselineStock, finalStock: Int
        public let baselineBid, finalBid, highestBid, lowestBid: Int?
        public let baselineEmptyDays, emptyDays: Int
        /// First day after the bulletin ends with stocks within five percent
        /// of the ordinary warehouse target of the control trajectory.
        public let daysToRecover: Int?
    }

    public struct Opportunity: Encodable, Sendable {
        public let station: String
        public let lane: String?
        public let flight: ScenarioReport.Run?
    }

    public struct FreightTest: Encodable, Sendable {
        public let hull, role: String
        public let budget, units: Int
        public let baseline, proposed: ScenarioReport.Run?
    }

    public struct SpotCheck: Encodable, Sendable {
        public let day: Int
        public let origin, destination, commodity: String
        public let hulls: [FreightTest]
    }

    public let sampleDays: Int
    public let spotCheck: SpotCheck?
    public let portsWithoutRescue: [String]
    public let markets: [Market]
    public let lostPostings, newPostings: [String]
    public let starterWork: [Opportunity]
    public let warnings: [String]
}

private struct StockTrace {
    let market: TestMarket
    let rule: MarketRule
    var daily: [Int] = []

    func bid(_ value: Int) -> Int? {
        var listing = MarketListing(stock: 0)
        listing.stockMilli = value
        return try? MarketPricing(rule: rule, listing: listing).bid
    }

    func compared(to control: StockTrace, recovery: Int?) throws -> EconomyComparison.Market {
        guard let stock = daily.last, let normal = control.daily.last, control.daily.count == daily.count,
              let minimum = daily.min() else { throw CommandRejection.arithmetic }
        let tradable = daily.filter { $0 <= (rule.storageCapacity - 1) * 1_000 }
        let days = recovery.flatMap { start in
            daily.indices.dropFirst(start).first { index in
                abs(daily[index] - control.daily[index]) <= rule.targetStock * 50
            }.map { $0 - start + 1 }
        }
        return .init(station: market.port.rawValue, commodity: market.item.rawValue,
                     baselineStock: normal / 1_000, finalStock: stock / 1_000,
                     baselineBid: control.bid(normal), finalBid: bid(stock), highestBid: bid(minimum),
                     lowestBid: tradable.max().flatMap(bid),
                     baselineEmptyDays: control.daily.filter { $0 < 1_000 }.count,
                     emptyDays: daily.filter { $0 < 1_000 }.count, daysToRecover: days)
    }
}

extension GameState {
    /// Observe each midnight from the exchange's own stock sampler. A quiet
    /// listing emits no callback after reaching equilibrium. Fill those
    /// spans directly instead of running a whole career tick for every day.
    private mutating func traces(_ keys: [TestMarket], days: Int, catalog: GameCatalog) throws -> [TestMarket: StockTrace] {
        var result: [TestMarket: StockTrace] = [:]
        let groups = Dictionary(grouping: keys, by: \.port)
        let day = CoreLoopCommandHandler.gameDaySeconds
        let end = currentTime.addingDays(days)
        for key in keys {
            guard let rule = catalog.stations[key.port]?.marketRules[key.item] else { throw CommandRejection.arithmetic }
            result[key] = StockTrace(market: key, rule: rule)
        }
        while currentTime < end {
            try Task.checkCancellation()
            let until = min(end, nextCampaignBoundary(catalog: catalog) ?? end)
            let first = currentTime.elapsedSeconds / day
            let count = Int(until.elapsedSeconds / day - first)
            for (port, probes) in groups {
                guard let stock = markets[port] else { throw CommandRejection.arithmetic }
                var daily = [CommodityID: [Int]]()
                for probe in probes {
                    guard let listing = stock.listings[probe.item] else { throw CommandRejection.arithmetic }
                    daily[probe.item] = [listing.stockMilli]
                }
                _ = try stock.advanced(to: until, catalog: catalog, events: liveEvents) { at, item, value in
                    guard let previous = daily[item]?.last, let length = daily[item]?.count else { return }
                    let index = Int(at.elapsedSeconds / day - first)
                    if index > length { daily[item]?.append(contentsOf: repeatElement(previous, count: index - length)) }
                    daily[item]?.append(value.stockMilli)
                }
                for key in probes {
                    guard var samples = daily[key.item], let last = samples.last else { throw CommandRejection.arithmetic }
                    samples += repeatElement(last, count: max(0, count + 1 - samples.count))
                    result[key]?.daily.append(contentsOf: samples.dropFirst())
                }
            }
            _ = try advanceTravel(to: until, catalog: catalog)
        }
        try checkWarehouses(catalog: catalog)
        return result
    }

    func measure(against baseline: GameState, affected: [TestMarket], days: Int, recovery: Int? = nil,
                 catalog: GameCatalog) throws -> EconomyComparison {
        var control = baseline, changed = self
        guard !isTravelling, !baseline.isTravelling, days > 0, baseline.currentTime <= currentTime else {
            throw CommandRejection.arithmetic
        }
        if control.currentTime < currentTime { _ = try control.advanceTravel(to: currentTime, catalog: catalog) }
        let keys = Set(affected).sorted { ($0.port.rawValue, $0.item.rawValue) < ($1.port.rawValue, $1.item.rawValue) }
        let normalStart = control
        let before = try control.traces(keys, days: days, catalog: catalog)
        let after = try changed.traces(keys, days: days, catalog: catalog)
        let markets = try keys.map { key in
            guard let shift = after[key], let normal = before[key] else { throw CommandRejection.arithmetic }
            return try shift.compared(to: normal, recovery: recovery)
        }
        let spot = try sampleTrade(against: normalStart, keys: keys, before: before, after: after, catalog: catalog)
        let old = control.publicPostings(catalog: catalog)
        let new = changed.publicPostings(catalog: catalog)
        let lost = Set(old.map(\.id.rawValue)).subtracting(new.map(\.id.rawValue)).sorted()
        let gained = Set(new.map(\.id.rawValue)).subtracting(old.map(\.id.rawValue)).sorted()
        let ports = Set(keys.map(\.port)).sorted { $0.rawValue < $1.rawValue }
        let starters = catalog.hullsByPrice.filter { $0.tier == .starter }
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        var missingRescue: [String] = []
        var opportunities: [EconomyComparison.Opportunity] = []
        var warnings: [String] = []
        for port in ports {
            try Task.checkCancellation()
            var sample: EconomyComparison.Opportunity?
            for lane in new where lane.origin == port && sample == nil {
                for hull in starters {
                    if let (run, _) = changed.trial(hull, budget: 1_600, lane: lane, catalog: catalog),
                       run.net > 0, run.canReturn {
                        sample = .init(station: port.rawValue, lane: lane.id.rawValue, flight: run)
                        break
                    }
                }
            }
            if sample == nil { warnings.append("No profitable returnable starter freight sampled at \(port.rawValue).") }
            // Test an independent fallback even when today's board has
            // profitable work. There is no cargo or cash to help this pilot.
            let shipID = ShipID(rawValue: "wire.rescue")
            let rescued = starters.allSatisfy { hull in
                var empty = hull.stockShip(id: shipID, serial: 1)
                empty.fuel = 0
                var local = changed
                local.player = PlayerState(credits: 0, ownedShips: [shipID: empty], activeShip: shipID, currentStation: port)
                local.captain = nil
                return planner.sponsorship(for: local, catalog: catalog)?.needsSpace == false
            }
            if starters.isEmpty || !rescued {
                missingRescue.append(port.rawValue)
                warnings.append("An empty starter ship has no sponsored departure at \(port.rawValue).")
            }
            opportunities.append(sample ?? .init(station: port.rawValue, lane: nil, flight: nil))
        }
        for reading in markets where reading.emptyDays > reading.baselineEmptyDays {
            warnings.append("\(reading.station) · \(reading.commodity) unavailable for \(reading.emptyDays - reading.baselineEmptyDays) extra days.")
        }
        if !lost.isEmpty { warnings.append("\(lost.count) ordinary postings disappear at the sampled date.") }
        return .init(sampleDays: days, spotCheck: spot, portsWithoutRescue: missingRescue,
                     markets: markets, lostPostings: lost, newPostings: gained,
                     starterWork: opportunities, warnings: warnings)
    }

    /// Compare the same public board at every port. No private mail, bonus
    /// rates, prior cargo, passenger names or unannounced jobs are reported.
    /// Survey like-for-like public work without a career's private buyer
    /// allocation or that captain's already booked passenger parties.
    package func publicDock(at port: StationID, catalog: GameCatalog) -> Self {
        var state = self
        state.captain = nil
        state.ledger = VoyageLedger()
        state.player.currentStation = port
        state.board = .posted(for: state, catalog: catalog)
        return state
    }

    private func publicPostings(catalog: GameCatalog) -> [FreightLane] {
        catalog.stations.keys.sorted { $0.rawValue < $1.rawValue }.flatMap { port in
            publicDock(at: port, catalog: catalog).board.offers.filter { $0.eventID == nil }.map(\.lane)
        }
    }
}

private extension GameState {
    /// A matched trade at the largest relative inventory difference in the
    /// observation window. Both crews fly the same cargo on the same date.
    /// A missing run means the load could not be bought, flown or sold whole.
    func sampleTrade(against baseline: GameState, keys: [TestMarket], before: [TestMarket: StockTrace],
                     after: [TestMarket: StockTrace], catalog: GameCatalog) throws -> EconomyComparison.SpotCheck? {
        var peak: (key: TestMarket, day: Int, fraction: Double)?
        for key in keys {
            guard let old = before[key], let new = after[key] else { continue }
            for index in old.daily.indices {
                let delta = Double(abs(old.daily[index] - new.daily[index])) / Double(max(1, old.rule.targetStock))
                if delta > (peak?.fraction ?? -1) { peak = (key, index + 1, delta) }
            }
        }
        guard let peak else { return nil }
        let target = peak.key.port, item = peak.key.item
        let date = currentTime.addingDays(peak.day)
        var ordinary = baseline, affected = self
        _ = try ordinary.advanceTravel(to: date, catalog: catalog)
        _ = try affected.advanceTravel(to: date, catalog: catalog)
        let sellers = catalog.stations.keys.filter { $0 != target }.sorted { $0.rawValue < $1.rawValue }
        let bids = sellers.compactMap { port -> (StationID, Int)? in
            guard let price = try? ordinary.pricing(at: port, for: item, catalog: catalog).ask else { return nil }
            return (port, price)
        }
        guard let seller = bids.min(by: { $0.1 < $1.1 }), let size = catalog.commodities[item]?.cargoUnitsPerItem,
              size > 0, seller.1 > 0 else { return nil }
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        let available = catalog.hullsByPrice.filter { $0.availability(at: date) != .announced }
        let hulls = try available.map { model -> EconomyComparison.FreightTest in
            try Task.checkCancellation()
            let budget = model.tier == .starter ? 1_600 : 10_000
            let id = ShipID(rawValue: "wire.spot")
            let ship = model.stockShip(id: id, serial: 1)
            let units = min(24, catalog.availableVolume(on: ship, for: item) / size, budget / seller.1)
            func fly(_ scenario: Self) -> ScenarioReport.Run? {
                guard units > 0 else { return nil }
                var copy = scenario
                copy.player = PlayerState(credits: budget, ownedShips: [id: ship], activeShip: id, currentStation: seller.0)
                copy.captain = nil
                copy.ledger = VoyageLedger()
                copy.board = .posted(for: copy, catalog: catalog)
                let leg = ScheduledLeg(origin: seller.0, destination: target, burn: .economy,
                                       departure: date, latestDeparture: date,
                                       purchases: [.init(item: item, quantity: units, unitCeiling: budget)],
                                       maximumSpend: budget, minimumSpotProceeds: 0,
                                       spareCargo: .selling(CargoDisposal(selling: [item: units])))
                guard let trip = try? planner.project(leg, from: copy, catalog: catalog) else { return nil }
                return trip.benchmark(model, planner: planner, catalog: catalog)
            }
            return .init(hull: model.id.rawValue, role: model.role, budget: budget, units: units,
                         baseline: fly(ordinary), proposed: fly(affected))
        }
        return .init(day: peak.day, origin: seller.0.rawValue, destination: target.rawValue,
                     commodity: item.rawValue, hulls: hulls)
    }
}
