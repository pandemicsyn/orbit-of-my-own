import Foundation

/// A share of an existing port's consumption and production. Once the
/// company changes hands, that share is accounted for by a physical line.
public struct IndustrySite: Codable, Equatable, Identifiable, Sendable {
    public let id, name: String
    public let station: StationID
    public let input, output: CommodityID
    public let replacement: FreightLane
    public let unitsIn, unitsOut, batchesMilliPerDay: Int
    public var inputRate: Int { unitsIn * batchesMilliPerDay }
    public var outputRate: Int { unitsOut * batchesMilliPerDay }

    package init(_ id: String, _ name: String, at station: StationID, input: CommodityID, output: CommodityID,
                 unitsIn: Int, unitsOut: Int, batches: Int, backup: StationID,
                 units: Int, reserve: Int, pay: Int) {
        replacement = FreightLane(name + " relief", id: .init(rawValue: "relief." + id), from: backup, to: station,
                                  cargo: output, quantity: units, reserve: reserve, payment: pay, days: 365,
                                  earlyDays: 180, earlyBonus: pay / 10, priorityDays: 95, priorityBonus: pay / 5)
        self.id = id
        self.name = name
        self.station = station
        self.input = input
        self.output = output
        self.unitsIn = unitsIn
        self.unitsOut = unitsOut
        batchesMilliPerDay = batches
    }

    public func buysOrSells(_ lane: FreightLane) -> Bool {
        (lane.destination == station && lane.commodity == input) ||
        (lane.origin == station && lane.commodity == output)
    }
}

public struct IndustryChange: Codable, Equatable, Sendable {
    public enum Status: String, Codable, CaseIterable, Sendable {
        case operating, reduced, closed, acquired
        public var percent: Int {
            switch self { case .operating: 100; case .reduced: 50; case .closed: 0; case .acquired: 75 }
        }
        public var label: String {
            switch self {
            case .operating: "Full shifts"
            case .reduced: "Half shifts"
            case .closed: "Closed"
            case .acquired: "New ownership"
            }
        }
    }
    public let site: String
    public let status: Status
    public let owner: String?
}

/// The history is evidence of a particular campaign step, retained even
/// after the rolling news archive clears. The last notice replaces its
/// predecessor, so two closures can never double a supply shortfall.
public struct IndustryNotice: Codable, Equatable, Sendable, Identifiable {
    public let at: GameTime
    public let source: StoryReference
    public let step: String
    public let onOpening: Bool
    public let change: IndustryChange
    public var id: String { "\(source.campaignKey)/\(step)/\(onOpening)" }
}

extension GameCatalog {
    func validateIndustries() throws {
        guard Set(industries.map(\.station)).count == industries.count, Set(industries.map(\.id)).count == industries.count else {
            throw ContentError("industries", "A facility or its port appears twice.")
        }
        for site in industries {
            guard (1...10).contains(site.unitsIn), (1...10).contains(site.unitsOut),
                  (1...1_000).contains(site.batchesMilliPerDay), site.input != site.output,
                  let market = stations[site.station]?.marketRules,
                  let feed = market[site.input], let product = market[site.output],
                  feed.consumptionMilliPerDay >= site.inputRate, product.productionMilliPerDay >= site.outputRate,
                  site.replacement.destination == site.station, site.replacement.commodity == site.output,
                  projects[site.station] == nil else {
                throw ContentError(site.id, "Check the site's consumption, production and port.")
            }
        }
    }
}

public extension MarketState {
    var industryNotices: [IndustryNotice] { industrialHistory ?? [] }

    func industrySite(in catalog: GameCatalog) -> IndustrySite? {
        guard let industry else { return nil }
        return catalog.industries.first { $0.id == industry.change.site && $0.station == station }
    }
}

extension MarketState {
    /// Remove the original unconditional rates before adding real throughput.
    /// The balance of the port's business continues to run independently.
    func baseRule(_ rule: MarketRule, for item: CommodityID, in catalog: GameCatalog) -> MarketRule {
        var other = rule
        if let site = host(in: catalog) {
            if item == site.input { other.consumptionMilliPerDay = max(0, rule.consumptionMilliPerDay - site.inputRate) }
            if item == site.output { other.productionMilliPerDay = max(0, rule.productionMilliPerDay - site.outputRate) }
        }
        if let plan = catalog.settlements[station], settlement != nil {
            let people = residents(in: catalog)
            if item == plan.provisions { other.consumptionMilliPerDay += people }
            if item == plan.construction.commodity { other.consumptionMilliPerDay += people / 2 }
        }
        return other
    }
}

public extension GameState {
    func industryRelief(catalog: GameCatalog) -> [FreightLane] {
        catalog.industries.compactMap { site in
            markets[site.station]?.industry?.change.status == .closed ? site.replacement : nil
        }
    }

    func withdrawn(_ lane: FreightLane, catalog: GameCatalog) -> Bool {
        if let site = catalog.industries.first(where: { $0.replacement.id == lane.id }) {
            return markets[site.station]?.industry?.change.status != .closed
        }
        return settlementWithdrawal(lane, catalog: catalog) != nil || closedCustomer(for: lane, catalog: catalog) != nil
    }

    /// Only ordinary unsigned work is withdrawn. Personal commissions,
    /// funded relief and contracts already in flight keep their own terms.
    func closedCustomer(for lane: FreightLane, catalog: GameCatalog) -> IndustrySite? {
        guard catalog.freightLanes.contains(where: { $0.id == lane.id }) else { return nil }
        return catalog.industries.first {
            markets[$0.station]?.industry?.change.status == .closed && $0.buysOrSells(lane)
        }
    }
}

extension GameState {
    func displacedCrew(at port: StationID, catalog: GameCatalog) -> String? {
        guard let market = markets[port], let record = market.industry,
              record.change.status == .closed || record.change.status == .reduced,
              currentTime < record.at.addingDays(180), let site = market.industrySite(in: catalog) else { return nil }
        return "\(site.name) · crew transfers"
    }
}

extension GameState {
    /// Future letters are private. Only the missed outcome of an already
    /// published request can change a quote before the captain intervenes.
    func announcedChanges(through date: GameTime, excluding signed: FreightOffer?,
                          catalog: GameCatalog) -> [IndustryNotice] {
        campaigns.compactMap { run -> IndustryNotice? in
            guard let visit = run.active, visit.deadline <= date,
                  signed.map({ !visit.offers.contains($0) }) ?? true,
                  let change = catalog.campaign(run.source)?.step(visit.id)?.missed.industry else { return nil }
            return IndustryNotice(at: visit.deadline, source: run.source, step: visit.id,
                                  onOpening: false, change: change)
        }.sorted { $0.at < $1.at }
    }
}

extension MarketState {
    /// Walk a single quoted warehouse through the same midnight boundaries
    /// as the live economy, retaining space for the proposed signed load.
    func projected(to date: GameTime, changes: [IndustryNotice], catalog: GameCatalog,
                   reservation: WarehouseHolds = nil, events: [WorldEvent]) throws -> MarketState {
        var result = self
        for notice in changes where notice.at > lastUpdatedAt && notice.at <= date {
            guard catalog.industries.contains(where: { $0.station == station && $0.id == notice.change.site }) else { continue }
            result = try result.advanced(to: notice.at, catalog: catalog, reservation: reservation, events: events)
            result.industrialHistory = result.industryNotices + [notice]
        }
        return try result.advanced(to: date, catalog: catalog, reservation: reservation, events: events)
    }
}
