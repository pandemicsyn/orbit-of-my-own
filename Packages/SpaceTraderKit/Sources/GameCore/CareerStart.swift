/// The draft, signed license and first dispatch all resolve the same
/// equipment. A change of portrait or home never rerolls the starting ship.
public struct CareerStart: Codable, Equatable, Sendable {
    public let hull: ShipHullID
    public let fuel: Int
    public let dispatch: FreightLaneID

    package init(_ hull: ShipHullID, fuel: Int, dispatch: FreightLaneID) {
        self.hull = hull
        self.fuel = fuel
        self.dispatch = dispatch
    }
}

extension GameCatalog {
    /// Validate new careers when assembling content. Withdrawing an opening
    /// lane later cannot invalidate a ship that is already under way.
    package func validateStarts() throws {
        guard let registry else { return }
        for origin in CaptainOrigin.allCases {
            guard let start = starts[origin], let model = hulls[start.hull],
                  (1...model.tank).contains(start.fuel),
                  let job = freightLanes.first(where: { $0.id == start.dispatch }),
                  job.origin == registry.ceres, job.accepts(model),
                  let size = commodities[job.commodity]?.cargoUnitsPerItem, size > 0,
                  job.quantity <= model.hold / size else {
                throw CommandRejection(.invalidState, "Check the starter ship and dispatch for \(origin.rawValue).")
            }
        }
    }
}

public extension GameState {
    /// Reuse the registration, opening cargo, original lot costs and wear.
    /// Only the unsigned draft can make this substitution.
    func startingShip(for origin: CaptainOrigin, in catalog: GameCatalog) -> ShipState? {
        guard needsLicense(in: catalog), let initial = player.boardedShip,
              let start = catalog.starts[origin], let model = catalog.hulls[start.hull],
              (1...model.tank).contains(start.fuel) else { return nil }
        var ship = ShipState(id: initial.id, model: model, displayName: model.displayName,
                             cargo: [:], fuel: start.fuel, condition: initial.condition)
        ship.lots = initial.lots
        guard (try? catalog.checkedVolume(of: ship)) != nil else { return nil }
        return ship
    }

    /// Re-evaluate after selling, parking or boarding another ship at Ceres.
    /// A return visit must never resurrect the tutorial.
    func firstDispatch(in catalog: GameCatalog) -> FreightOffer? {
        guard ledger.voyages.isEmpty, ledger.tickets.isEmpty,
              let ship = player.boardedShip,
              let start = captain.flatMap({ catalog.starts[$0.license.origin] }),
              ship.hull == start.hull, ship.id == catalog.firstRegistration else { return nil }
        return board.offers.first { $0.lane.id == start.dispatch && $0.isOpen(at: currentTime) }
    }
}
