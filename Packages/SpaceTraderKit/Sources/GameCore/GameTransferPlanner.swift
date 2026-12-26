import Foundation
import OrbitalMechanics

/// Game-facing failures that can occur before an orbital request is valid.
/// The orbital calculator itself reports route feasibility in `TransferQuote`.
public enum TransferPlanningError: Error, Equatable, Sendable {
    case notDocked
    case shipInTransit
    case unknownShip
    case inconsistentShip
    case unknownOrigin
    case unknownDestination
    case sameDestination
    case invalidCatalog
    case invalidState
    case unavailableBurn
}

public extension GameCatalog {
    /// Rebuild the accepted transfer from its endpoints and times. No new quote
    /// is requested here, so an accepted voyage keeps its promised schedule.
    func trajectory(
        from origin: StationID, to destination: StationID, departure: Int64, arrival: Int64
    ) -> TransferTrajectory? {
        guard let from = stations[origin], let to = stations[destination],
              let start = bodies[from.body], let end = bodies[to.body] else { return nil }
        return TransferTrajectory(
            from: start.orbit, to: end.orbit,
            departureElapsedSeconds: departure, arrivalElapsedSeconds: arrival, propulsion: .ion
        )
    }
}

/// Maps authoritative game state and authored catalog entries into the pure
/// orbital boundary. Presentation code asks this type for quotes and never has
/// to resolve station bodies or construct orbital inputs itself.
public struct GameTransferPlanner: Sendable {
    let transferQuoting: any TransferQuoting

    public init(transferQuoting: any TransferQuoting) {
        self.transferQuoting = transferQuoting
    }

    public func request(
        destination: StationID,
        burnProfile: BurnProfile,
        ship shipID: ShipID,
        state: GameState,
        catalog: GameCatalog,
        sealedCrate: Bool = false, cabin: CabinReservation? = nil
    ) throws -> TransferRequest {
        guard !state.isTravelling else {
            throw TransferPlanningError.shipInTransit
        }
        guard let originID = state.player.currentStation else {
            throw TransferPlanningError.notDocked
        }
        guard originID != destination else {
            throw TransferPlanningError.sameDestination
        }
        guard let ship = state.player.ownedShips[shipID] else {
            throw TransferPlanningError.unknownShip
        }
        guard state.player.activeShip == shipID,
              ship.id == shipID, ship.berth == nil else {
            throw TransferPlanningError.inconsistentShip
        }
        guard ship.fuel >= 0,
              ship.fuelCapacity >= 0,
              ship.fuel <= ship.fuelCapacity,
              state.currentTime.elapsedSeconds >= 0 else {
            throw TransferPlanningError.invalidState
        }

        guard let originStation = catalog.stations[originID] else {
            throw TransferPlanningError.unknownOrigin
        }
        guard let destinationStation = catalog.stations[destination] else {
            throw TransferPlanningError.unknownDestination
        }
        guard originStation.id == originID,
              destinationStation.id == destination else {
            throw TransferPlanningError.invalidCatalog
        }
        guard let originBody = catalog.bodies[originStation.body],
              let destinationBody = catalog.bodies[destinationStation.body],
              originBody.id == originStation.body,
              destinationBody.id == destinationStation.body,
              originBody.orbit.isValid,
              destinationBody.orbit.isValid else {
            throw TransferPlanningError.invalidCatalog
        }

        guard let hull = catalog.hulls[ship.hull], hull.id == ship.hull else {
            throw TransferPlanningError.invalidCatalog
        }
        guard ship.validEquipment(in: catalog) else { throw TransferPlanningError.invalidState }
        guard hull.burns.contains(burnProfile) else { throw TransferPlanningError.unavailableBurn }
        guard var payload = try? catalog.checkedVolume(of: ship) else { throw TransferPlanningError.invalidState }
        if sealedCrate {
            guard catalog.availableVolume(on: ship) > 0 else { throw TransferPlanningError.invalidState }
            payload += 1
        }
        if let cabin {
            try cabin.check(on: hull, ship: ship, from: originID, to: destination, at: cabin.readyAt)
            let room = catalog.availableVolume(on: ship)
            if sealedCrate {
                throw CommandRejection(.cargoFull, "Passengers can’t board while the sealed crate is aboard.")
            }
            guard room >= cabin.baggage else {
                let port = catalog.stations[originID]?.displayName ?? originID.rawValue
                throw CommandRejection(.cargoFull, "Free \(holdUnits(max(1, cabin.baggage - room))) at \(port) for passenger luggage.")
            }
            // People sit in the cabin. Only their cases consume hold space.
            payload = try checkedCredits(Int128(payload) + Int128(cabin.seats) + Int128(cabin.baggage))
        }
        let performance = ship.configuration.performance(for: hull, payload: payload, burn: burnProfile,
                                                         fuelPenalty: ship.fuelPenalty)

        return TransferRequest(
            origin: TransferEndpoint(
                id: TransferLocationID(rawValue: originID.rawValue),
                orbit: originBody.orbit
            ),
            destination: TransferEndpoint(
                id: TransferLocationID(rawValue: destination.rawValue),
                orbit: destinationBody.orbit
            ),
            departureElapsedSeconds: state.currentTime.elapsedSeconds,
            currentFuel: ship.fuel,
            fuelCapacity: ship.fuelCapacity,
            burnProfile: burnProfile,
            fuelScale: performance.fuelScale,
            coastBias: performance.coastBias, propulsion: .ion
        )
    }

    /// A planning date only affects this read-only projection. Departure
    /// commands always build a fresh request at the actual simulation time.
    public func quote(
        destination: StationID,
        burnProfile: BurnProfile,
        ship: ShipID,
        state: GameState,
        catalog: GameCatalog,
        departure: GameTime? = nil, searchForWindow: Bool = true, sealedCrate: Bool = false,
        cabin: CabinReservation? = nil
    ) throws -> TransferQuote {
        var request = try request(
            destination: destination,
            burnProfile: burnProfile,
            ship: ship,
            state: state,
            catalog: catalog,
            sealedCrate: sealedCrate, cabin: cabin
        )
        if let departure { request.departureElapsedSeconds = departure.elapsedSeconds }
        request.searchForWindow = searchForWindow
        return transferQuoting.quote(for: request)
    }
}
