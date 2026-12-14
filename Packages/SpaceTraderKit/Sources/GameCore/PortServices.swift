import Foundation

public enum UtilityFitting: String, Codable, Sendable, CaseIterable {
    case freightRack = "fitting.freight-rack"
    case auxiliaryTank = "fitting.auxiliary-tank"

    public static let price = 2_400
    public static let requiredJobs = 2
    public var module: ModuleID { ModuleID(rawValue: rawValue) }
    public var holdChange: Int { self == .freightRack ? 8 : -4 }
    public var tankChange: Int { self == .freightRack ? -12 : 18 }
}

public extension ShipState {
    var fitting: UtilityFitting? {
        installedModules.lazy.compactMap { UtilityFitting(rawValue: $0.rawValue) }.first
    }

    /// For comparing route range in the yard, even before the slot unlocks.
    func configured(with fitting: UtilityFitting?) -> ShipState {
        var copy = self
        copy.installedModules.removeAll { UtilityFitting(rawValue: $0.rawValue) != nil }
        if let fitting { copy.installedModules.append(fitting.module) }
        let holdChange = (fitting?.holdChange ?? 0) - (self.fitting?.holdChange ?? 0)
        let tankChange = (fitting?.tankChange ?? 0) - (self.fitting?.tankChange ?? 0)
        copy.cargoCapacity = Int(clamping: Int128(cargoCapacity) + Int128(holdChange))
        copy.fuelCapacity = Int(clamping: Int128(fuelCapacity) + Int128(tankChange))
        return copy
    }
}

extension PlayerState {
    public func stored(_ fitting: UtilityFitting, at port: StationID) -> Int {
        lockers[port]?[fitting] ?? 0
    }

    mutating func store(_ fitting: UtilityFitting, at port: StationID) throws {
        let count = try checkedCredits(Int128(stored(fitting, at: port)) + 1)
        lockers[port, default: [:]][fitting] = count
    }

    mutating func take(_ fitting: UtilityFitting, at port: StationID) {
        let count = stored(fitting, at: port)
        lockers[port]?[fitting] = count > 1 ? count - 1 : nil
        if lockers[port]?.isEmpty == true { lockers[port] = nil }
    }
}

extension GameState {
    func dockedShip(_ id: ShipID, at station: StationID?) throws -> ShipState {
        guard !isTravelling else { throw CommandRejection(.shipInTransit, "Wait until the ship docks.") }
        guard station != nil, player.currentStation == station else {
            throw CommandRejection(.wrongStation, "Dock here to use port services.")
        }
        guard let ship = player.ownedShips[id], player.activeShip == id, ship.berth == nil else {
            throw CommandRejection(.unknownShip, "This ship is unavailable.")
        }
        guard ship.id == id, ship.fuel >= 0, ship.fuel <= ship.fuelCapacity, player.credits >= 0 else {
            throw CommandRejection(.invalidState, "Invalid tank or account data.")
        }
        return ship
    }

    @discardableResult
    mutating func refuel(_ units: Int, at port: StationID, ship id: ShipID, catalog: GameCatalog) throws -> CommandReceipt {
        guard units > 0 else { throw CommandRejection(.invalidQuantity, "Choose how much to refuel.") }
        var ship = try dockedShip(id, at: port)
        guard let station = catalog.stations[port], station.id == port, station.services.propellantUnitPrice > 0 else {
            throw CommandRejection(.invalidState, "The fuel pump is unavailable.")
        }
        guard units <= ship.fuelCapacity - ship.fuel else {
            throw CommandRejection(.tankFull, "There is not enough space in the tank.")
        }
        guard let total = Int(exactly: Int128(units) * Int128(station.services.propellantUnitPrice)) else {
            throw CommandRejection(.invalidQuantity, "This purchase is too large.")
        }
        guard total <= player.credits else { throw CommandRejection(.insufficientCredits, "Insufficient credits for fuel.") }
        ship.fuel += units
        ship.fuelPurchasesAtPort = try checkedCredits(Int128(ship.fuelPurchasesAtPort) + Int128(total))
        player.credits -= total
        player.ownedShips[id] = ship
        ledger.cash.propellant = try checkedCredits(Int128(ledger.cash.propellant) + Int128(total))
        return .refueled(ship: id, units: units, totalCredits: total)
    }

    mutating func surrender(
        _ commodity: CommodityID, quantity: Int, at port: StationID, ship id: ShipID, catalog: GameCatalog
    ) throws -> CommandReceipt {
        var ship = try dockedShip(id, at: port)
        guard catalog.commodities[commodity] != nil else { throw CommandRejection(.unknownCommodity, "Unknown cargo.") }
        _ = try catalog.checkedVolume(of: ship)
        try attributeToArrival(commodity, quantity: quantity, ship: &ship)
        _ = try ship.consume(commodity, quantity: quantity)
        player.ownedShips[id] = ship
        return .surrendered(commodity: commodity, quantity: quantity)
    }

    public func refitCost(_ fitting: UtilityFitting?, ship id: ShipID, catalog: GameCatalog) throws -> Int {
        let ship = try dockedShip(id, at: player.currentStation)
        guard ledger.completedJobs >= UtilityFitting.requiredJobs else {
            throw CommandRejection(.fittingLocked, "Complete two signed deliveries to unlock this slot.")
        }
        guard ship.fitting != fitting else { throw CommandRejection(.capacityConflict, "Already fitted.") }
        let preview = ship.configured(with: fitting)
        let used = try catalog.checkedVolume(of: ship)
        guard used <= preview.cargoCapacity else {
            throw CommandRejection(.capacityConflict, "Unload \(used - preview.cargoCapacity) hold units first.")
        }
        guard ship.fuel <= preview.fuelCapacity else {
            throw CommandRejection(.capacityConflict, "Burn \(ship.fuel - preview.fuelCapacity) more fuel before fitting.")
        }
        guard (try? catalog.checkedVolume(of: preview)) != nil else {
            throw CommandRejection(.capacityConflict, "Unload general cargo to free space for this fitting.")
        }
        guard let port = player.currentStation else { throw CommandRejection.arithmetic }
        let price = fitting.map { player.stored($0, at: port) > 0 ? 0 : fittingPrice } ?? 0
        guard price <= player.credits else {
            throw CommandRejection(.insufficientCredits, "Earn \(price - player.credits) more credits to purchase.")
        }
        return price
    }

    mutating func refit(_ fitting: UtilityFitting?, ship id: ShipID, catalog: GameCatalog) throws -> CommandReceipt {
        let cost = try refitCost(fitting, ship: id, catalog: catalog)
        player.credits -= cost
        ledger.cash.fittings = try checkedCredits(Int128(ledger.cash.fittings) + Int128(cost))
        guard let port = player.currentStation else { throw CommandRejection.arithmetic }
        if let old = player.ownedShips[id]?.fitting { try player.store(old, at: port) }
        if let fitting {
            ledger.fittings.insert(fitting)
            if cost == 0 { player.take(fitting, at: port) }
        }
        player.ownedShips[id] = player.ownedShips[id]?.configured(with: fitting)
        let label = fitting.map { $0 == .freightRack ? "Freight rack" : "Auxiliary tank" } ?? "Utility removed"
        player.ownedShips[id]?.record.log("\(label) · \(cost) cr", at: currentTime, station: port)
        return .refitted(fitting, totalCredits: cost)
    }
}
