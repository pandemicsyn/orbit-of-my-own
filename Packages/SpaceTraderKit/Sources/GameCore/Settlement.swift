/// One possible expansion of an exchange. A shift can share its parent's
/// recipe (Arcadia) or use a separate pair of stocks (Ceres).
public struct SettlementPlan: Codable, Equatable, Identifiable, Sendable {
    public let id, name, trade: String
    public let station, rival: StationID
    public let parent: String?
    public let recipe: ProductionLine
    public let evidence, provisions: CommodityID
    public let annualUnits, residents: Int
    public let construction, feed, export: FreightLane
    public let canteen: FreightLane?
    /// The regular lots keep a line supplied at either staffing level.
    /// Only a full crew can unload and dispatch the large consignments.
    public let bulkLanes: [FreightLane]
    public let substitutes: [FreightLaneID]
    public var lanes: [FreightLane] { [construction] + requests(during: .operating) }

    public func requests(during phase: SettlementProgress.Phase) -> [FreightLane] {
        if phase == .funded { return [construction] }
        guard phase.shifts > 0 else { return [] }
        var calls = [feed, export]
        if let canteen { calls.append(canteen) }
        if phase.shifts == 100 { calls += bulkLanes }
        return calls
    }

    package init(_ id: String, _ name: String, trade: String, at station: StationID, rival: StationID,
                 parent: String? = nil, recipe: ProductionLine, evidence: CommodityID, annualUnits: Int,
                 residents: Int, provisions: CommodityID, construction: FreightLane,
                 feed: FreightLane, export: FreightLane, canteen: FreightLane? = nil,
                 bulkLanes: [FreightLane] = [], substitutes: [FreightLaneID] = []) {
        self.id = id
        self.name = name
        self.trade = trade
        self.station = station
        self.rival = rival
        self.parent = parent
        self.recipe = recipe
        self.evidence = evidence
        self.annualUnits = annualUnits
        self.provisions = provisions
        self.residents = residents
        self.construction = construction
        self.feed = feed
        self.export = export
        self.canteen = canteen
        self.bulkLanes = bulkLanes
        self.substitutes = substitutes
    }

    public static let installationDays = 180
    public static let yearDays = 365
    public static let windowYears = 4
    public static let exportMargin = 2
}

public struct SettlementProgress: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        case prospect, funded, fitting, operating, watch, reduced, closed

        public var label: String {
            switch self {
            case .prospect: "Seeking backing"
            case .funded: "Funded"
            case .fitting: "Fitting out"
            case .operating: "Full shifts"
            case .watch: "Under review"
            case .reduced: "Half shifts"
            case .closed: "Mothballed"
            }
        }

        public var shifts: Int {
            switch self {
            case .operating, .watch: 100
            case .reduced: 50
            default: 0
            }
        }

        public var collecting: Bool { self == .prospect || self == .closed }
    }

    public enum Cause: String, Codable, Sendable {
        case imports, installation, opening, shortage, surplus, competition, recovery
    }

    public struct Notice: Codable, Equatable, Sendable {
        public let at: GameTime
        public let phase: Phase
        public let cause: Cause
        public let localSales, rivalSales: Int
    }

    /// Periods start on the first qualifying arrival, not Jan 1. Splitting
    /// one manifest into several spot sales can earn at most one year's credit.
    public struct Period: Codable, Equatable, Sendable {
        public let year: Int
        public internal(set) var units: Int
    }

    public struct Receipt: Codable, Equatable, Sendable {
        public let at: GameTime
        public let quantity, credits: Int
    }

    public let id: String
    public internal(set) var phase: Phase = .prospect
    public internal(set) var since: GameTime?
    public internal(set) var periods: [Period] = []
    public internal(set) var nextReview: GameTime?
    public internal(set) var built: Receipt?
    public internal(set) var firstOpening: GameTime?
    public internal(set) var openings = 0
    public internal(set) var localSales = 0
    public internal(set) var rivalSales = 0
    public internal(set) var history: [Notice] = []
    static let historyLimit = 12
    static let salesLimit = 1_000_000
    public var yearsNeeded: Int {
        let completedBeforeRound = openings - (phase.shifts > 0 ? 1 : 0)
        return completedBeforeRound > 0 ? 2 : 3
    }

    func year(at date: GameTime) -> Int {
        guard let since, date >= since else { return 0 }
        return Int((date.elapsedSeconds - since.elapsedSeconds) / CoreLoopCommandHandler.gameDaySeconds) / SettlementPlan.yearDays
    }

    public func evidence(at date: GameTime) -> [Period] {
        guard phase.collecting else { return periods }
        let current = year(at: date)
        return periods.filter { $0.year > current - SettlementPlan.windowYears }
    }

    mutating func enter(_ phase: Phase, at date: GameTime, cause: Cause) {
        self.phase = phase
        history.append(.init(at: date, phase: phase, cause: cause, localSales: localSales, rivalSales: rivalSales))
        if history.count > Self.historyLimit { history.removeFirst() }
    }

    mutating func credit(_ units: Int, arrived: GameTime, at date: GameTime, plan: SettlementPlan) {
        guard phase.collecting, units > 0, arrived <= date,
              arrived.addingDays(SettlementPlan.yearDays) > date, arrived >= (since ?? history.last?.at ?? .zero)
        else { return }
        if since == nil { since = arrived }
        periods = evidence(at: date)
        let cycle = year(at: arrived)
        if let i = periods.firstIndex(where: { $0.year == cycle }) {
            periods[i].units = min(plan.annualUnits, periods[i].units + units)
        } else {
            periods.append(.init(year: cycle, units: min(plan.annualUnits, units)))
            periods.sort { $0.year < $1.year }
        }
        if periods.filter({ $0.units >= plan.annualUnits }).count >= yearsNeeded {
            enter(.funded, at: date, cause: .imports)
        }
    }

    mutating func fit(quantity: Int, credits: Int, at date: GameTime) {
        built = Receipt(at: date, quantity: quantity, credits: credits)
        enter(.fitting, at: date, cause: .installation)
        nextReview = date.addingDays(SettlementPlan.installationDays)
    }

    /// Stable shifts have no clock to tick. A stock withdrawal or an export
    /// restarts scrutiny. Two more bad reviews must follow a public warning.
    mutating func scheduleReview(at date: GameTime) {
        if phase.shifts > 0, nextReview == nil, date.elapsedSeconds < .max {
            nextReview = date.addingDays(SettlementPlan.yearDays)
        }
    }

    mutating func review(at date: GameTime, pressure: Cause?) {
        nextReview = nil
        if phase == .fitting {
            firstOpening = firstOpening ?? date
            openings += 1
            enter(.operating, at: date, cause: .opening)
            scheduleReview(at: date)
        } else if let cause = pressure {
            switch phase {
            case .operating: enter(.watch, at: date, cause: cause)
            case .watch: enter(.reduced, at: date, cause: cause)
            case .reduced:
                enter(.closed, at: date, cause: cause)
                since = nil
                periods.removeAll()
            default: break
            }
            scheduleReview(at: date)
        } else if phase == .watch || phase == .reduced {
            enter(.operating, at: date, cause: .recovery)
        }
        localSales = 0
        rivalSales = 0
    }
}
