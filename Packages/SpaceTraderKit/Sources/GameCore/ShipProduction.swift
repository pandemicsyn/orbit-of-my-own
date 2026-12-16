import Foundation

/// An internal revision of a certified design. There are deliberately no
/// art paths, additional berths, new hardpoints or arbitrary flight curves.
public struct ShipLaunch: Codable, Equatable, Sendable {
    public let baseHull, series, summary: String
    public let price, tank, driveRating: Int
    public let paint: ShipLivery
    public let launchInDays, overlapDays, serviceDays: Int
    public let serviceName, servicePort: String
}

/// One filing controls both model years. Nothing ticks or queues up while
/// away. A day on the campaign clock always identifies the same phase.
public struct ShipProduction: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let original, successor: ShipHullID
    public let announcedAt, launch: GameTime
    public internal(set) var retirement, handover: GameTime
    public let serviceName: String
    public let servicePort: StationID
    public let paint: ShipLivery

    public enum Phase: String, Encodable, CaseIterable, Sendable {
        case announced, launched, retired, independent
    }

    public func phase(at time: GameTime) -> Phase {
        if time < launch { return .announced }
        if time < retirement { return .launched }
        return time < handover ? .retired : .independent
    }

    public func date(of phase: Phase) -> GameTime {
        switch phase {
        case .announced: announcedAt
        case .launched: launch
        case .retired: retirement
        case .independent: handover
        }
    }
}

public enum ShipAvailability: String, Sendable {
    case standard, announced, newSeries, finalRun, retired, independent

    public var orderable: Bool {
        self != .announced && self != .retired && self != .independent
    }
}

public extension ShipHullDefinition {
    var isSuccessor: Bool { production?.successor == id }
    var parentHull: ShipHullID? { isSuccessor ? production?.original : nil }
    var factoryPaint: ShipLivery { isSuccessor ? production?.paint ?? .factory : .factory }
    var supportsVariant: Bool {
        tier != .starter && production == nil && design.plan != nil && !dealers.isEmpty &&
            price > 0 && tank > 0 && dryMass > 0 && driveRating > 0 && burns.contains(.economy)
    }

    func availability(at date: GameTime) -> ShipAvailability {
        if let firstSale, date < firstSale { return .announced }
        if !dealers.isEmpty && remainingDealers(on: date).isEmpty { return .independent }
        guard let production else { return .standard }
        if isSuccessor { return date < production.launch ? .announced : .newSeries }
        switch production.phase(at: date) {
        case .announced: return .standard
        case .launched: return .finalRun
        case .retired: return .retired
        case .independent: return .independent
        }
    }

    /// The same appraisal drives the accounts, dealer spread and buyback.
    /// Retain the condition deduction, including after the independent handoff.
    func tradeValue(at condition: Int, on date: GameTime) -> Int {
        let markdown: Int = switch availability(at: date) {
        case .finalRun: 5
        case .retired, .independent: 12
        default: 0
        }
        return max(1, tradeValue(at: condition) - Int(Int128(price) * Int128(markdown) / 100))
    }

    func serviceProvider(on date: GameTime) -> String {
        // An existing model-specific contract takes precedence and starts
        // early if the factory loses its last dealer before the handover.
        guard availability(at: date) == .independent else { return builder.rawValue }
        if !isSuccessor, let production { return production.serviceName }
        return lastFactoryExit(on: date)?.serviceName ?? builder.rawValue
    }

    func serviceCost(at condition: Int, on date: GameTime) -> Int {
        let standard = serviceCost(at: condition)
        guard availability(at: date) == .independent else { return standard }
        // Specialist parts travel to every dock. A worn legacy ship can
        // always be restored without a repositioning flight.
        return Int(clamping: (Int128(standard) * 115 + 99) / 100)
    }
}

public extension GameCatalog {
    var shipProductions: [ShipProduction] {
        hulls.values.compactMap { $0.isSuccessor ? $0.production : nil }.sorted { $0.id < $1.id }
    }
}

extension GameCatalog {
    mutating func registerLaunch(_ pin: ContentPin) throws {
        guard let draft = pin.shipLaunch else {
            guard pin.announcedAt == nil else { throw ContentError(pin.id, "Unexpected ship announcement date.") }
            return
        }
        guard let announced = pin.announcedAt, announced >= .zero else {
            throw ContentError("shipLaunch", "Missing or invalid announcement date.")
        }
        let old = ShipHullID(rawValue: draft.baseHull)
        let id = ShipHullID(rawValue: "hull.series." + pin.id)
        let station = StationID(rawValue: draft.servicePort)
        guard hulls[id] == nil else { throw ContentError("shipLaunch", "This hull ID is already in use.") }
        guard var model = hulls[old], model.supportsVariant, (model.introduction?.launch ?? .zero) <= announced else {
            throw ContentError("shipLaunch.baseHull", "Choose an approved non-starter without a successor.")
        }
        try OrbitDocument.label(draft.series, field: "shipLaunch.series", limit: 10)
        try OrbitDocument.label(draft.summary, field: "shipLaunch.summary", limit: 220)
        try OrbitDocument.label(draft.serviceName, field: "shipLaunch.serviceName", limit: 42)
        let name = model.displayName + " " + draft.series
        guard (try? ShipState.registeredName(name)) == name, name.count <= 18,
              !hulls.values.contains(where: { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw ContentError("shipLaunch.series", "Choose a distinct short series name.")
        }
        guard stations[station] != nil else { throw ContentError("shipLaunch.servicePort", "Unknown service port.") }
        let list = try pin.listPrice(for: model)
        guard draft.price > list, Int128(draft.price) * 100 <= Int128(list) * 115 else {
            throw ContentError("shipLaunch.price", "Charge above list price and at most 15% more.")
        }
        guard draft.tank >= model.tank, Int128(draft.tank) * 10 <= Int128(model.tank) * 11 else {
            throw ContentError("shipLaunch.tank", "Keep the approved tank volume or add up to 10%.")
        }
        guard draft.driveRating > model.driveRating, Int128(draft.driveRating) * 10 <= Int128(model.driveRating) * 11 else {
            throw ContentError("shipLaunch.driveRating", "Increase the drive rating by at most 10%.")
        }
        guard (1...3_650).contains(draft.launchInDays), (90...7_300).contains(draft.overlapDays),
              (365...36_500).contains(draft.serviceDays),
              Int128(announced.elapsedSeconds) + Int128(draft.launchInDays + draft.overlapDays + draft.serviceDays)
                  * Int128(CoreLoopCommandHandler.gameDaySeconds) <= Int128(Int64.max) else {
            throw ContentError("shipLaunch", "Check the lead time, production overlap and service term.")
        }
        let launch = announced.addingDays(draft.launchInDays)
        let retirement = launch.addingDays(draft.overlapDays)
        let line = ShipProduction(id: pin.id, original: old, successor: id, announcedAt: announced,
                                  launch: launch, retirement: retirement, handover: retirement.addingDays(draft.serviceDays),
                                  serviceName: draft.serviceName, servicePort: station, paint: draft.paint)
        var next = ShipHullDefinition(
            id: id, displayName: name, builder: model.builder, tier: model.tier, role: model.role,
            description: draft.summary, hold: model.hold, tank: draft.tank, price: draft.price, dealers: model.dealers,
            bay: model.bay, capabilities: model.capabilities, passengerSeats: model.passengerSeats,
            localServiceOnly: model.localServiceOnly, burns: model.burns, dryMass: model.dryMass,
            driveRating: draft.driveRating, coastBias: model.coastBias, expressCost: model.expressCost,
            asset: model.asset, design: model.design, systems: model.systems
        )
        model.production = line
        next.production = line
        next.introduction = model.introduction
        hulls[old] = model
        hulls[id] = next
    }
}
