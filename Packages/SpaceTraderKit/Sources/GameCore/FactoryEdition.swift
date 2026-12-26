import Foundation

/// One proof plate per factory on this license. The ship keeps the plate
/// and the license keeps the issue even after a dealer clears its lot.
public enum FactoryEdition: String, Codable, Sendable {
    case slipstream, loadstar, anvil, thermocline

    public var title: String { rawValue.capitalized + " № 01" }
    public var commission: CaptainCommission { .init(rawValue: "evaluation." + rawValue) }
    public var invitation: CaptainMoment { .init(rawValue: "trial." + rawValue) }

    public var builder: Shipbuilder {
        switch self {
        case .slipstream: .kite
        case .loadstar: .meridian
        case .anvil: .caldera
        case .thermocline: .pelagic
        }
    }
}

public struct FactoryPlate: Codable, Equatable, Sendable {
    public let edition: FactoryEdition
    public let ship: ShipID
    public let hull: ShipHullID
    public var registration: String { ShipState.registration(for: ship) }
}

public extension GameCatalog {
    /// Only unsigned trials lapse. A signed contract still settles at its
    /// posted rate even if the last factory closes during the crossing.
    func evaluationClosed(_ job: CaptainCommission, on date: GameTime) -> Bool {
        guard let edition = registry?.builders.first(where: { $0.edition?.commission == job })?.edition else {
            return false
        }
        return !hulls.values.contains { $0.builder == edition.builder && !$0.factoryPorts(on: date).isEmpty }
    }
}

public extension GameState {
    func issuedPlate(_ edition: FactoryEdition) -> FactoryPlate? {
        captain?.plates?.first { $0.edition == edition }
    }

    /// Any operating factory counter of this make can stamp a sister
    /// ship, even after its own production run ends.
    func editionYards(_ edition: FactoryEdition, catalog: GameCatalog) -> [StationID] {
        let dealers = catalog.hulls.values.filter { $0.builder == edition.builder }
            .flatMap { $0.factoryPorts(on: currentTime) }
        return Set(dealers).sorted { $0.rawValue < $1.rawValue }
    }

    internal mutating func issue(_ edition: FactoryEdition, to id: ShipID, catalog: GameCatalog) throws -> CommandReceipt {
        let (original, port) = try localShip(id)
        var ship = original
        guard let relation = catalog.registry?.relationship(edition.builder), relation.edition == edition,
              let captain, captain.received(edition.invitation), captain.completed(edition.commission) == 1,
              issuedPlate(edition) == nil, ship.record.edition == nil,
              catalog.hulls[ship.hull]?.builder == edition.builder,
              editionYards(edition, catalog: catalog).contains(port) else {
            throw CommandRejection(.dealerUnavailable, "Check the evaluation record, ship and factory yard before converting.")
        }
        let plate = FactoryPlate(edition: edition, ship: id, hull: ship.hull)
        self.captain?.plates = (captain.plates ?? []) + [plate]
        ship.record.edition = edition
        ship.record.prepare(.system)
        ship.record.log("Factory conversion · \(edition.title) · system mount prepared", at: currentTime, station: port)
        player.ownedShips[id] = ship
        return .customized(ship: id)
    }

    internal func validPlates(in catalog: GameCatalog) -> Bool {
        let plates = captain?.plates ?? []
        guard Set(plates.map(\.edition)).count == plates.count, Set(plates.map(\.ship)).count == plates.count,
              plates.allSatisfy({ plate in
                  // A later shipyard filing can transfer a model to another builder.
                  catalog.hulls[plate.hull] != nil && captain?.completed(plate.edition.commission) == 1 &&
                      captain?.received(plate.edition.invitation) == true
              }) else { return false }
        func valid(_ ship: ShipState) -> Bool {
            let plate = plates.first { $0.ship == ship.id }
            guard let edition = ship.record.edition else { return plate == nil }
            return plate?.edition == edition && plate?.hull == ship.hull && ship.record.isPrepared(.system)
        }
        return player.ownedShips.values.allSatisfy(valid) &&
            (shipExchange?.tradeIns.values.allSatisfy { $0.allSatisfy(valid) } ?? true)
    }
}
