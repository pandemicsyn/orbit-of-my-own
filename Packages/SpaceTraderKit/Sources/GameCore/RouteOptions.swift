import Foundation
import OrbitalMechanics

public struct SponsoredRoute: Equatable, Sendable {
    public let destination: StationID
    public let waitUntil: GameTime?
    public let arrival: GameTime
    public let fuelProvided: Int
    public let needsSpace: Bool
}

/// Help shown at the dock when a normal immediate departure is out of reach.
public enum DepartureAssistance: Equatable, Sendable {
    case window(TransferQuote, topUpCost: Int)
    case sponsored(SponsoredRoute)
}

public extension GameTransferPlanner {
    /// Immediate departures and the corresponding lower-fuel orbital windows.
    /// A route beyond the fitted tank is never a top-up suggestion.
    func routes(
        from state: GameState, to destination: StationID, catalog: GameCatalog,
        profiles: [BurnProfile] = BurnProfile.allCases, windows: Bool = true, sealedCrate: Bool = false
    ) -> [TransferQuote] {
        guard let active = state.player.activeShip else { return [] }
        var options: [TransferQuote] = []
        for profile in profiles {
            guard let now = try? quote(
                destination: destination, burnProfile: profile, ship: active, state: state, catalog: catalog,
                searchForWindow: windows, sealedCrate: sealedCrate
            ) else { continue }
            if now.withinTank { options.append(now) }
            if windows, let seconds = now.nextEfficientDepartureElapsedSeconds,
               seconds > now.departureElapsedSeconds,
               let later = try? quote(
                   destination: destination, burnProfile: profile, ship: active,
                   state: state, catalog: catalog, departure: GameTime(elapsedSeconds: seconds),
                   searchForWindow: false, sealedCrate: sealedCrate
               ), later.withinTank { options.append(later) }
        }
        return options
    }

    func sponsorship(for state: GameState, catalog: GameCatalog) -> SponsoredRoute? {
        if case .sponsored(let route) = departureAssistance(for: state, catalog: catalog) { return route }
        return nil
    }

    /// Check all ports before pointing to a future window. An affordable
    /// flight today takes precedence over a wait at a different destination.
    func departureAssistance(for state: GameState, catalog: GameCatalog) -> DepartureAssistance? {
        guard let origin = state.player.currentStation, let id = state.player.activeShip,
              let ship = try? state.dockedShip(id, at: origin),
              let fuelPrice = catalog.stations[origin]?.services.propellantUnitPrice, fuelPrice > 0,
              (try? catalog.checkedVolume(of: ship)) != nil else { return nil }
        let destitute = state.player.credits == 0 && !ship.freeCargo.keys.contains { id in
            guard let pricing = try? state.pricing(at: origin, for: id, catalog: catalog) else { return false }
            return (pricing.bid ?? 0) > 0
        }
        let ports = catalog.stations.keys.filter { $0 != origin }.sorted { $0.rawValue < $1.rawValue }
        if !destitute {
            var funded: (flight: TransferQuote, cost: Int)?
            for port in ports {
                for flight in routes(from: state, to: port, catalog: catalog) {
                    let units = max(0, flight.fuelRequired - ship.fuel)
                    guard let cost = Int(exactly: Int128(units) * Int128(fuelPrice)), cost <= state.player.credits else { continue }
                    if flight.departureElapsedSeconds == state.currentTime.elapsedSeconds { return nil }
                    if let funded, (funded.flight.departureElapsedSeconds, funded.cost)
                        <= (flight.departureElapsedSeconds, cost) { continue }
                    funded = (flight, cost)
                }
            }
            if let funded { return .window(funded.flight, topUpCost: funded.cost) }
        }

        // Sponsorship adds one unit of payload. Only quote the occupied
        // space once it fits. Unloading changes the offer before sign-off.
        let needsSpace = catalog.availableVolume(on: ship) == 0
        let flights = ports.flatMap {
            routes(from: state, to: $0, catalog: catalog, profiles: [.economy], sealedCrate: !needsSpace)
        }
        guard let best = flights.min(by: {
            ($0.departureElapsedSeconds, $0.arrivalElapsedSeconds) < ($1.departureElapsedSeconds, $1.arrivalElapsedSeconds)
        }) else { return nil }
        let departure = GameTime(elapsedSeconds: best.departureElapsedSeconds)
        return .sponsored(SponsoredRoute(
            destination: StationID(rawValue: best.destination.rawValue),
            waitUntil: departure > state.currentTime ? departure : nil,
            arrival: GameTime(elapsedSeconds: best.arrivalElapsedSeconds),
            fuelProvided: max(0, best.fuelRequired - ship.fuel), needsSpace: needsSpace
        ))
    }
}

public extension TransferQuote {
    var withinTank: Bool { feasibility == .feasible || feasibility == .insufficientCurrentFuel }
}

public extension GameTransferPlanner {
    /// Project the next burn with the cargo remaining after any specified
    /// deliveries and spot sales. Without those sales the hold stays loaded.
    func onwardEconomy(
        after flight: TransferQuote, to next: StationID, state: GameState, catalog: GameCatalog,
        unloading sales: [CargoSale] = []
    ) -> TransferQuote? {
        guard var ship = state.player.boardedShip, flight.withinTank,
              flight.arrivalElapsedSeconds > flight.departureElapsedSeconds else { return nil }
        for sale in sales {
            guard let basis = try? ship.consume(sale.basis.commodity, quantity: sale.basis.quantity),
                  basis == sale.basis else { return nil }
        }
        var arrived = state
        arrived.currentTime = GameTime(elapsedSeconds: flight.arrivalElapsedSeconds)
        arrived.player.currentStation = StationID(rawValue: flight.destination.rawValue)
        ship.fuel = flight.projectedArrivalFuel
        arrived.player.ownedShips[ship.id] = ship
        return routes(from: arrived, to: next, catalog: catalog, profiles: [.economy]).first
    }
}
