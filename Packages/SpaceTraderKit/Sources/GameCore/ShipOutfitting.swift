import Foundation

/// A proposal has no inventory or pricing side effects. Both mounts form
/// one physical configuration, so only its final hold and tank must fit.
public struct ShipPlanFit: Codable, Hashable, Sendable {
    public var system: ShipSystem?
    public var utility: UtilityFitting?

    public init(system: ShipSystem? = nil, utility: UtilityFitting? = nil) {
        self.system = system
        self.utility = utility
    }

    public init(_ ship: ShipState) { self.init(system: ship.system, utility: ship.fitting) }
    public static let stock = Self()

    public func applying(to ship: ShipState) -> ShipState {
        ship.configured(system: system).configured(with: utility)
    }
}

public struct OutfitQuote: Equatable, Sendable {
    public let station: StationID
    public let ship: ShipState
    public let fit: ShipPlanFit
    public let builder: InstallationCost
    public let utility: InstallationCost
    public let balance: Int
    public var cost: Int { builder.total + utility.total }
    public var rigging: Int { builder.rigging + utility.rigging }
    public var refitted: ShipState { fit.applying(to: ship) }
    public var changesSystem: Bool { fit.system != ship.system }
    public var changesUtility: Bool { fit.utility != ship.fitting }
}

extension GameState {
    public func outfitQuote(_ fit: ShipPlanFit, for id: ShipID, catalog: GameCatalog) throws -> OutfitQuote {
        let (ship, port) = try localShip(id)
        guard let model = catalog.hulls[ship.hull], ship.validEquipment(in: catalog),
              player.credits >= 0, ship.fuel >= 0, ship.fuel <= ship.fuelCapacity else {
            throw CommandRejection(.invalidState, "Check the ship’s equipment.")
        }
        guard ShipPlanFit(ship) != fit else { throw CommandRejection(.capacityConflict, "Already fitted.") }
        var builder = InstallationCost(parts: 0, rigging: 0)
        var utility = InstallationCost(parts: 0, rigging: 0)
        if ship.system != fit.system, let part = fit.system {
            guard model.systems.contains(part) else {
                throw CommandRejection(.incompatibleHull, "This part does not fit the \(model.displayName).")
            }
            builder = installation(part, on: ship, at: port, model: model)
            if builder.parts > 0, !systemSuppliers(of: part, for: model, catalog: catalog).contains(port) {
                throw CommandRejection(.dealerUnavailable, "Check the workshop for ports stocking \(part.spec.name).")
            }
        }
        if ship.fitting != fit.utility {
            guard player.activeShip == id else {
                throw CommandRejection(.unknownShip, "Board this ship to change its utility fitting.")
            }
            guard ledger.serviceTrips >= UtilityFitting.requiredJobs else {
                throw CommandRejection(.fittingLocked, "Complete two deliveries or passenger flights to unlock this slot.")
            }
            if let item = fit.utility { utility = installation(item, on: ship, at: port, model: model) }
        }
        let preview = fit.applying(to: ship)
        if let item = ship.consignments.first(where: { !$0.offer.lane.accepts(model, on: preview) }) {
            throw CommandRejection(.incompatibleHull, "Deliver or release \(item.offer.lane.name) before removing its equipment.")
        }
        let used = try catalog.checkedVolume(of: ship)
        guard used <= preview.cargoCapacity else {
            throw CommandRejection(.capacityConflict, "Unload \(holdUnits(used - preview.cargoCapacity)) first.")
        }
        guard ship.fuel <= preview.fuelCapacity else {
            throw CommandRejection(.capacityConflict, "Burn \(ship.fuel - preview.fuelCapacity) more fuel before fitting.")
        }
        guard preview.validEquipment(in: catalog), (try? catalog.checkedVolume(of: preview)) != nil else {
            throw CommandRejection(.capacityConflict, "Unload general cargo to make room for this change.")
        }
        let charge = try checkedCredits(Int128(builder.total) + Int128(utility.total))
        return OutfitQuote(station: port, ship: ship, fit: fit, builder: builder,
                           utility: utility, balance: player.credits - charge)
    }

    public func systemQuote(_ part: ShipSystem?, for id: ShipID, catalog: GameCatalog) throws -> OutfitQuote {
        try outfitQuote(ShipPlanFit(system: part, utility: player.ownedShips[id]?.fitting), for: id, catalog: catalog)
    }

    private func utilityQuote(_ fitting: UtilityFitting?, ship id: ShipID, catalog: GameCatalog) throws -> OutfitQuote {
        let ship = try dockedShip(id, at: player.currentStation)
        return try outfitQuote(ShipPlanFit(system: ship.system, utility: fitting), for: id, catalog: catalog)
    }

    public func refitCost(_ fitting: UtilityFitting?, ship id: ShipID, catalog: GameCatalog) throws -> Int {
        let quote = try utilityQuote(fitting, ship: id, catalog: catalog)
        try quote.checkFunds()
        return quote.cost
    }

    mutating func refit(_ fitting: UtilityFitting?, ship id: ShipID, catalog: GameCatalog) throws -> CommandReceipt {
        try applyOutfit(utilityQuote(fitting, ship: id, catalog: catalog))
    }

    mutating func install(_ quote: OutfitQuote, catalog: GameCatalog) throws -> CommandReceipt {
        guard try outfitQuote(quote.fit, for: quote.ship.id, catalog: catalog) == quote else {
            throw CommandRejection(.staleQuote, "The workshop terms have changed. Review the quote again.")
        }
        return try applyOutfit(quote)
    }

    /// The command transaction owns the rollback boundary, including locker
    /// counts, permanent mount preparation, cash and the ship's work log.
    private mutating func applyOutfit(_ quote: OutfitQuote) throws -> CommandReceipt {
        try quote.checkFunds()
        let port = quote.station
        var ship = quote.refitted
        var changes: [String] = []
        if quote.changesSystem {
            if let old = quote.ship.system { try player.storeSystem(old, at: port) }
            if let part = ship.system, player.storedSystem(part, at: port) > 0 {
                player.takeSystem(part, at: port)
            }
            ship.record.prepare(.system)
            changes.append(ship.system.map { "\($0.spec.name) fitted" } ?? "Builder system removed")
        }
        if quote.changesUtility {
            if let old = quote.ship.fitting { try player.store(old, at: port) }
            if let item = ship.fitting {
                ledger.fittings.insert(item)
                if player.stored(item, at: port) > 0 { player.take(item, at: port) }
            }
            ship.record.prepare(.utility)
            changes.append(ship.fitting.map { $0 == .freightRack ? "Freight rack" : "Auxiliary tank" } ?? "Utility removed")
        }
        ship.record.log("\(changes.joined(separator: " · ")) · \(quote.cost) cr", at: currentTime, station: port)
        ledger.cash.fittings = try checkedCredits(Int128(ledger.cash.fittings) + Int128(quote.cost))
        player.credits = quote.balance
        player.ownedShips[ship.id] = ship
        return .outfitted(ship: ship.id, fit: quote.fit, totalCredits: quote.cost)
    }
}

private extension OutfitQuote {
    func checkFunds() throws {
        guard balance >= 0 else {
            throw CommandRejection(.insufficientCredits, "Earn \(-balance) more credits to purchase.")
        }
    }
}
