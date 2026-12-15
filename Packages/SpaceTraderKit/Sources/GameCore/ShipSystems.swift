import Foundation

/// A part number supplies everything needed by the workshop, the resolver
/// and the flight planner. Hulls opt in by builder, with an optional subset
/// for models with restricted mounting points.
public enum ShipSystem: String, CaseIterable, Codable, Sendable {
    case dart, longwing, stacker, relay, forge, saddle, rime, hadal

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

        fileprivate init(
            _ builder: Shipbuilder, _ name: String, _ category: String, _ price: Int,
            hold: Int = 0, tank: Int = 0, saving: Int = 0, coast: Double = 0, protection: Int = 0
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
        }

        public var effects: String {
            var parts: [String] = []
            if hold > 0 { parts.append("+\(hold) general hold") }
            if tank > 0 { parts.append("+\(tank) tank capacity") }
            if saving > 0 { parts.append("−\(saving)% fuel rate") }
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
        }
    }

    public var asset: String { "system." + rawValue }
    var module: ModuleID { ModuleID(rawValue: asset) }
}

public extension Shipbuilder {
    var systems: [ShipSystem] { ShipSystem.allCases.filter { $0.spec.builder == self } }
}

/// The parts discount and port locker only cover hardware. Mounting a
/// locker part on a new ship still requires that hull's first installation.
public struct InstallationCost: Equatable, Sendable {
    public let parts: Int
    public let rigging: Int
    public var total: Int { parts + rigging }
}

public extension ShipHullDefinition {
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
        captain?.license.origin == .dockworker ? part.spec.price * 4 / 5 : part.spec.price
    }
}
