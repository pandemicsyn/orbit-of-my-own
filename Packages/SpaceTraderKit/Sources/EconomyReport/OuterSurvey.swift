import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics

private let titan = StationID(rawValue: "station.titan-stillwater")
private let neptune = StationID(rawValue: "station.neptune-far-sound")

/// Measure crew time independently of price, then let the actual dispatcher
/// trade with limited stocks, competing haulers, dock strikes and service.
func surveyOuter() throws {
    let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    print("Ceres to Neptune · stock, full fuel and all cargo space used · Economy · no launch wait")
    print("Ship\tHold\tDepartures possible\tDays min\tDays max\tPeak fuel\tTank")
    for hull in GameContent.coreLoop.catalog.hullsByPrice {
        var game = Playthrough()
        game.board(hull, at: ceres, seed: 31)
        guard var ship = game.state.player.boardedShip else { throw ProbeError.missingContent }
        ship.fuel = ship.fuelCapacity
        if let bay = hull.bay {
            guard let item = game.catalog.commodities[bay.commodity] else { throw ProbeError.missingContent }
            ship.lots.append(.init(commodity: item.id, quantity: bay.capacity / item.cargoUnitsPerItem, unitCost: 1))
        }
        let loose = game.catalog.availableVolume(on: ship)
        if loose > 0 {
            ship.lots.append(.init(commodity: .init(rawValue: "commodity.ore"), quantity: loose, unitCost: 1))
        }
        guard try game.catalog.stowage(of: ship).units == ship.cargoCapacity else { throw ProbeError.missingContent }
        game.state.player.ownedShips[game.ship] = ship
        var durations = [Int64]()
        var samples = 0, fuel = 0
        for offset in stride(from: 12, through: 5_250, by: 37) {
            game.state.currentTime = .init(elapsedSeconds: Int64(offset) * day)
            let quote = try planner.quote(destination: neptune, burnProfile: .economy, ship: game.ship,
                                          state: game.state, catalog: game.catalog, searchForWindow: false)
            guard quote.feasibility != .invalidRequest else { throw ProbeError.inconsistentForecast }
            samples += 1
            fuel = max(fuel, quote.fuelRequired)
            if quote.feasibility == .feasible { durations.append((quote.flightDurationSeconds + day - 1) / day) }
        }
        print([hull.displayName, String(ship.cargoCapacity), "\(durations.count)/\(samples)",
               durations.min().map(String.init) ?? "–", durations.max().map(String.init) ?? "–",
               String(fuel), String(ship.fuelCapacity)].joined(separator: "\t"))
    }

    struct Away: UnixWallClock { func nowUnixSeconds() -> Int64 { 14 * 86_400 } }
    print("Titan and Neptune · 20 freight flights at normal speed · 20,000 cr wallet · keep 4,000 cr")
    print("Ship\tStart\tSeed\tAge\tFlights\tNet\tService\tCash change\tWaits\tDays\tOutcome")
    for hull in GameContent.coreLoop.catalog.hullsByPrice where hull.capabilities.contains(.cryogenic) {
        for start in [titan, neptune] {
            let line = StandingOrders(home: start, otherPort: start == titan ? neptune : titan,
                                      priority: .perTrip, pace: .flight, trips: 20,
                                      maximumSpend: 28_000, cashReserve: 4_000,
                                      fuelReserve: 4, minimumNet: 1_000, waitDays: 45, service: true)
            let starts: [(UInt64, Int)] = [(1, 0), (2, 365), (3, 1_825), (31, 3_650), (79, 10_000), (113, 30_000)]
            for (seed, age) in starts {
                var opening = Playthrough()
                try opening.openWire(seed: seed)
                if age > 0 { try opening.send(.advanceTime(to: opening.state.currentTime.addingDays(age))) }
                var game = opening.docked(hull, at: start, cash: 20_000)
                let paid = game.state.ledger.paidTrips
                guard game.state.world?.seed == seed else { throw ProbeError.missingContent }
                let credits = game.state.player.credits
                try game.send(.schedule(.standing(line), ship: game.ship))
                let save = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
                let result = try OfflineReconciler(clock: Away()).reconcile(save, catalog: game.catalog,
                                                                            commandHandler: game.handler).state
                try result.checkOrders(catalog: game.catalog)
                guard let report = result.orders.standing, let end = report.end,
                      report.arrived == result.ledger.paidTrips - paid, report.arrived <= line.trips,
                      report.cashChange == result.player.credits - credits,
                      result.player.credits >= line.cashReserve, result.orders.active == nil else {
                    throw ProbeError.inconsistentForecast
                }
                let elapsed = (end.date.elapsedSeconds - report.started.elapsedSeconds) / day
                print([hull.displayName, start == titan ? "Titan" : "Neptune", String(seed), String(age),
                       String(report.arrived), String(report.net), String(report.serviceCost),
                       String(report.cashChange), String(report.waits), String(elapsed),
                       end.kind == .arrived ? end.kind.rawValue : end.message].joined(separator: "\t"))
            }
        }
    }
}
