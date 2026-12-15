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
        public let isDrive: Bool

        fileprivate init(
            _ builder: Shipbuilder, _ name: String, _ category: String, _ price: Int,
            hold: Int = 0, tank: Int = 0, saving: Int = 0, coast: Double = 0, protection: Int = 0, isDrive: Bool = false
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
            self.isDrive = isDrive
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
        case .dart: .init(.kite, "Dart", "Sprint drive", 1_850, saving: 10, coast: -0.32, isDrive: true)
        case .longwing: .init(.kite, "Longwing", "Range tanks", 1_250, tank: 16)
        case .stacker: .init(.meridian, "Stacker", "Pallet frame", 2_750, hold: 12)
        case .relay: .init(.meridian, "Relay", "Hybrid drive", 2_450, saving: 18, isDrive: true)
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

public struct ShipSystemQuote: Equatable, Sendable {
    public let station: StationID
    public let ship: ShipState
    public let part: ShipSystem?
    public let cost: Int
    public let balance: Int
    public var refitted: ShipState { ship.configured(system: part) }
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
        Set(hulls.values.filter { $0.systems.contains(part) }.flatMap(\.dealers))
    }
}

extension GameState {
    public func systemPrice(_ part: ShipSystem) -> Int {
        captain?.license.origin == .dockworker ? part.spec.price * 4 / 5 : part.spec.price
    }

    public func systemQuote(_ part: ShipSystem?, for id: ShipID, catalog: GameCatalog) throws -> ShipSystemQuote {
        let (ship, port) = try localShip(id)
        guard let model = catalog.hulls[ship.hull], ship.validEquipment(in: catalog),
              player.credits >= 0, ship.fuel >= 0, ship.fuel <= ship.fuelCapacity else {
            throw CommandRejection(.invalidState, "Check the ship’s equipment.")
        }
        guard ship.system != part else { throw CommandRejection(.capacityConflict, "Already fitted.") }
        var price = 0
        if let part {
            guard model.systems.contains(part) else {
                throw CommandRejection(.incompatibleHull, "This part does not fit the \(model.displayName).")
            }
            let charge = installation(part, on: ship, at: port, model: model)
            if charge.parts > 0, !catalog.suppliers(of: part).contains(port) {
                throw CommandRejection(.dealerUnavailable, "Visit a \(model.builder.rawValue) dealer to purchase.")
            }
            price = charge.total
        }
        let preview = ship.configured(system: part)
        guard ship.fuel <= preview.fuelCapacity else {
            throw CommandRejection(.capacityConflict, "Burn \(ship.fuel - preview.fuelCapacity) more fuel before fitting.")
        }
        guard (try? catalog.checkedVolume(of: preview)) != nil else {
            throw CommandRejection(.capacityConflict, "Unload general cargo to make room for this change.")
        }
        return ShipSystemQuote(station: port, ship: ship, part: part, cost: price, balance: player.credits - price)
    }

    mutating func install(_ quote: ShipSystemQuote, catalog: GameCatalog) throws -> CommandReceipt {
        guard try systemQuote(quote.part, for: quote.ship.id, catalog: catalog) == quote else {
            throw CommandRejection(.staleQuote, "The workshop terms have changed. Review the quote again.")
        }
        guard quote.balance >= 0 else {
            throw CommandRejection(.insufficientCredits, "Earn \(-quote.balance) more credits for this system.")
        }
        if let old = quote.ship.system { try player.storeSystem(old, at: quote.station) }
        if let part = quote.part, player.storedSystem(part, at: quote.station) > 0 {
            player.takeSystem(part, at: quote.station)
        }
        var ship = quote.refitted
        ship.record.prepare(.system)
        let label = quote.part.map { "\($0.spec.name) fitted" } ?? "Builder system removed"
        ship.record.log("\(label) · \(quote.cost) cr", at: currentTime, station: quote.station)
        ledger.cash.fittings = try checkedCredits(Int128(ledger.cash.fittings) + Int128(quote.cost))
        player.credits = quote.balance
        player.ownedShips[ship.id] = ship
        return .installed(quote.part, ship: ship.id, totalCredits: quote.cost)
    }
}
