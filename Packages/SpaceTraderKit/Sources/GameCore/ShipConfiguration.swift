import Foundation
import OrbitalMechanics

/// One typed slot of each kind. A preview can replace either slot without
/// applying or undoing deltas against an already modified capacity. Only the
/// compact dimensions are cached for standalone ShipState views and Codable
/// round trips. The catalog supplies those dimensions again on every restore.
public struct ShipConfiguration: Codable, Equatable, Sendable {
    var stockHold: Int
    let stockTank: Int
    public let bay: CargoBay?
    public internal(set) var system: ShipSystem?
    public internal(set) var fitting: UtilityFitting?

    init(_ model: ShipHullDefinition, system: ShipSystem? = nil, fitting: UtilityFitting? = nil) {
        stockHold = model.hold
        stockTank = model.tank
        bay = model.bay
        self.system = system
        self.fitting = fitting
    }

    public var hold: Int {
        Int(clamping: Int128(stockHold) + Int128(system?.spec.hold ?? 0) + Int128(fitting?.holdChange ?? 0))
    }

    public var tank: Int {
        Int(clamping: Int128(stockTank) + Int128(system?.spec.tank ?? 0) + Int128(fitting?.tankChange ?? 0))
    }

    var protection: Int { system?.spec.protection ?? 0 }

    func performance(for model: ShipHullDefinition, payload: Int, burn: BurnProfile,
                     fuelPenalty: Int) -> (fuelScale: Double, coastBias: Double) {
        let stock = model.performance(payload: payload, burn: burn)
        let efficiency = Double(100 - (system?.spec.saving ?? 0)) / 100
        let wear = Double(100 + fuelPenalty) / 100
        return (stock.fuelScale * efficiency * wear, max(-1, min(1, stock.coastBias + (system?.spec.coast ?? 0))))
    }
}

public extension ShipState {
    var cargoCapacity: Int { configuration.hold }
    var fuelCapacity: Int { configuration.tank }
    var system: ShipSystem? { configuration.system }
    var fitting: UtilityFitting? { configuration.fitting }
    var installedModules: [ModuleID] { [system?.module, fitting?.module].compactMap { $0 } }

    func configured(system part: ShipSystem?) -> ShipState {
        var copy = self
        copy.configuration.system = part
        return copy
    }

    func configured(with fitting: UtilityFitting?) -> ShipState {
        var copy = self
        copy.configuration.fitting = fitting
        return copy
    }

    internal func validEquipment(in catalog: GameCatalog) -> Bool {
        guard let model = catalog.hulls[hull], model.id == hull, (0...100).contains(condition),
              configuration == ShipConfiguration(model, system: system, fitting: fitting),
              system.map({ model.systems.contains($0) || model.retainedSystems.contains($0) }) ?? true,
              cargoCapacity > 0, fuelCapacity > 0 else { return false }
        if let bay = configuration.bay {
            guard catalog.commodities[bay.commodity] != nil, (1...cargoCapacity).contains(bay.capacity) else { return false }
        }
        guard (catalog.storage(of: configuration.bay) == .cryogenic) == model.capabilities.contains(.cryogenic)
        else { return false }
        return true
    }

    fileprivate mutating func restoreConfiguration(catalog: GameCatalog) throws {
        guard let model = catalog.hulls[hull] else {
            throw CommandRejection(.invalidState, "Unknown ship model for \(displayName).")
        }
        configuration = ShipConfiguration(model, system: system, fitting: fitting)
        guard validEquipment(in: catalog) else {
            throw CommandRejection(.invalidState, "Check the hull and equipment on \(displayName).")
        }
        // A smaller design must never silently discard goods or fuel.
        // The journey check also accounts for the launch burn and sealed crate.
        guard (0...fuelCapacity).contains(fuel), (try? catalog.checkedVolume(of: self)) != nil else {
            throw CommandRejection(.capacityConflict, "The current \(model.displayName) cannot hold \(displayName)’s saved cargo or fuel.")
        }
    }
}

extension GameState {
    mutating func restoreShips(catalog: GameCatalog) throws {
        for id in player.ownedShips.keys {
            try player.ownedShips[id]?.restoreConfiguration(catalog: catalog)
        }
        if var exchange = shipExchange {
            for (port, ships) in exchange.tradeIns {
                for index in ships.indices {
                    try exchange.tradeIns[port]?[index].restoreConfiguration(catalog: catalog)
                }
            }
            shipExchange = exchange
        }
    }
}
