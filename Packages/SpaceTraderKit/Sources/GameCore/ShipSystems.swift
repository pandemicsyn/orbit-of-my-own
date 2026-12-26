import Foundation

/// A part number supplies everything needed by the workshop, the resolver
/// and the flight planner. Factory hulls default to standard parts.
/// Specialist parts require an explicit list of compatible systems.
public enum ShipSystem: String, CaseIterable, Codable, Sendable {
    case dart, longwing, stacker, relay, forge, saddle, rime, hadal
    case horizon, sunfoil, salon, coldDeck, highBay

    public struct Specification: Sendable {
        public let builder: Shipbuilder
        public let name: String
        public let category: String
        public let price: Int
        public let hold: Int
        public let tank: Int
        public let saving: Int
        public let coast: Double
        public let protection: Int
        public let minimumSeats: Int
        public let certification: ShipCapability?
        fileprivate let specialist: Bool

        fileprivate init(
            _ builder: Shipbuilder, _ name: String, _ category: String, _ price: Int,
            hold: Int = 0, tank: Int = 0, saving: Int = 0, coast: Double = 0, protection: Int = 0,
            minimumSeats: Int = 0, certification: ShipCapability? = nil, specialist: Bool = false
        ) {
            self.builder = builder
            self.name = name
            self.category = category
            self.price = price
            self.hold = hold
            self.tank = tank
            self.saving = saving
            self.coast = coast
            self.protection = protection
            self.minimumSeats = minimumSeats
            self.certification = certification
            self.specialist = specialist
        }

        public var effects: String {
            var parts: [String] = []
            if hold > 0 { parts.append("+\(hold) general hold") }
            if hold < 0 { parts.append("−\(-hold) general hold") }
            if tank > 0 { parts.append("+\(tank) tank capacity") }
            if saving > 0 { parts.append("−\(saving)% fuel rate") }
            if saving < 0 { parts.append("+\(-saving)% fuel rate") }
            if coast > 0 { parts.append("longer flight") }
            if minimumSeats > 0 { parts.append("\(minimumSeats) passenger seats") }
            if let certification { parts.append(certification.title) }
            if coast < 0 { parts.append("shorter flight") }
            if protection > 0 { parts.append("−\(protection) wear (min 1)") }
            return parts.joined(separator: " · ")
        }
    }

    public var spec: Specification {
        switch self {
        case .dart: .init(.kite, "Dart", "Sprint drive", 1_850, saving: 10, coast: -0.32)
        case .longwing: .init(.kite, "Longwing", "Range tanks", 1_250, tank: 16)
        case .stacker: .init(.meridian, "Stacker", "Pallet frame", 2_750, hold: 12)
        case .relay: .init(.meridian, "Relay", "Hybrid drive", 2_450, saving: 18)
        case .forge: .init(.caldera, "Forge", "Heat recovery", 4_400, saving: 14, protection: 1)
        case .saddle: .init(.caldera, "Saddle", "Cargo pods", 4_800, hold: 20)
        case .rime: .init(.pelagic, "Rime", "Cryo loop", 3_500, saving: 16, protection: 1)
        case .hadal: .init(.pelagic, "Hadal", "Deep range cells", 3_100, tank: 32)
        case .horizon: .init(.kite, "Horizon", "Range drive", 16_000, hold: -4, tank: 40, coast: -0.24, specialist: true)
        case .salon: .init(.kite, "Salon", "Luxury suite", 18_000, hold: -6, minimumSeats: 2,
                           certification: .luxuryCabin, specialist: true)
        case .sunfoil: .init(.kite, "Sunfoil", "Solar sail", 95_000, hold: -5, saving: 38, coast: 0.55, specialist: true)
        case .coldDeck: .init(.meridian, "Cold Deck", "Refrigeration", 36_000, hold: -12,
                              certification: .refrigeration, specialist: true)
        case .highBay: .init(.meridian, "High Bay", "Dense pallet frame", 50_000, hold: 48, saving: -16, specialist: true)
        }
    }

    public var isSpecialist: Bool { spec.specialist }
    public var asset: String { "system." + rawValue }
    var module: ModuleID { ModuleID(rawValue: asset) }
}

public extension Shipbuilder {
    /// Standard equipment licensed to new designs and chartered yards.
    var systems: [ShipSystem] { ShipSystem.allCases.filter { $0.spec.builder == self && !$0.isSpecialist } }
}

/// The parts discount and port locker only cover hardware. Mounting a
/// locker part on a new ship still requires that hull's first installation.
public struct InstallationCost: Equatable, Sendable {
    public let parts: Int
    public let rigging: Int
    public var total: Int { parts + rigging }
}

public extension ShipHullDefinition {
    private func installedSpec(on ship: ShipState) -> ShipSystem.Specification? {
        guard ship.hull == id, let part = ship.system, permitsInstalledSystem(part) else { return nil }
        return part.spec
    }

    func passengerSeats(on ship: ShipState) -> Int {
        max(passengerSeats, installedSpec(on: ship)?.minimumSeats ?? 0)
    }

    func capabilities(on ship: ShipState) -> Set<ShipCapability> {
        var result = capabilities
        guard let spec = installedSpec(on: ship) else { return result }
        if let certification = spec.certification { result.insert(certification) }
        if spec.minimumSeats > 0 { result.insert(.passengerBerth) }
        return result
    }

    /// A buyback can have either mount prepared even with no part installed.
    func rigging(for ship: ShipState?) -> (system: Int, utility: Int) {
        let systemReady = ship?.system != nil || ship?.record.isPrepared(.system) == true
        let utilityReady = ship?.fitting != nil || ship?.record.isPrepared(.utility) == true
        return (systemReady ? 0 : tier.systemRigging, utilityReady ? 0 : tier.utilityRigging)
    }
}

public extension GameState {
    func installation(_ part: ShipSystem, on ship: ShipState, at port: StationID, model: ShipHullDefinition) -> InstallationCost {
        InstallationCost(
            parts: player.storedSystem(part, at: port) > 0 ? 0 : systemPrice(part),
            rigging: model.rigging(for: ship).system
        )
    }

    func installation(_ item: UtilityFitting, on ship: ShipState, at port: StationID, model: ShipHullDefinition) -> InstallationCost {
        InstallationCost(
            parts: player.stored(item, at: port) > 0 ? 0 : fittingPrice,
            rigging: model.rigging(for: ship).utility
        )
    }
}

extension PlayerState {
    public func storedSystem(_ part: ShipSystem, at port: StationID) -> Int {
        systemLockers[port]?[part] ?? 0
    }

    mutating func storeSystem(_ part: ShipSystem, at port: StationID) throws {
        systemLockers[port, default: [:]][part] = try checkedCredits(Int128(storedSystem(part, at: port)) + 1)
    }

    mutating func takeSystem(_ part: ShipSystem, at port: StationID) {
        let count = storedSystem(part, at: port)
        systemLockers[port]?[part] = count > 1 ? count - 1 : nil
        if systemLockers[port]?.isEmpty == true { systemLockers[port] = nil }
    }
}

public extension GameCatalog {
    func suppliers(of part: ShipSystem) -> Set<StationID> {
        Set(hulls.values.filter { !$0.isSuccessor && $0.systems.contains(part) }.flatMap(\.dealers))
    }

    func suppliers(of part: ShipSystem, for model: ShipHullDefinition, on date: GameTime) -> Set<StationID> {
        guard model.systems.contains(part) else { return [] }
        // An independent service contract is specific to the affected
        // models. Licensed hardware remains available from its other makers.
        var ports = Set<StationID>()
        for line in hulls.values where !line.isSuccessor && line.systems.contains(part) {
            if let launch = line.firstSale, launch > date { continue }
            ports.formUnion(line.remainingDealers(on: date))
        }
        ports.formUnion(model.independentPorts(on: date))
        return ports
    }
}

extension GameState {
    public func systemPrice(_ part: ShipSystem) -> Int {
        captain?.holds(.partsRate) == true ? part.spec.price * 4 / 5 : part.spec.price
    }
}
