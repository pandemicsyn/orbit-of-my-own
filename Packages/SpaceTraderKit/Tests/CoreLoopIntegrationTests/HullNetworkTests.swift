import Foundation
import GameContent
import GameCore
import OrbitalMechanics
import Testing

struct HullNetworkTests {
    static let days = ProcessInfo.processInfo.environment["SPACE_TRADER_ORBIT_SWEEP"] == "1"
        ? TransferNetworkTests.departureDays : [12, 917, 5_000]

    /// A drive may select a different part of the prograde arc. Check both
    /// limits of every payload envelope, including the fastest courier and
    /// the heaviest hauler, before allowing a model into the dealer catalog.
    @Test(arguments: days)
    func everyHullKeepsAnOrderedSafeIntercept(day: Int) throws {
        let scenario = GameContent.coreLoop
        let catalog = scenario.catalog
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        var state = scenario.initialState
        state.currentTime = GameTime(elapsedSeconds: Int64(day) * CoreLoopCommandHandler.gameDaySeconds)
        let id = try #require(state.player.activeShip)
        let configurations = catalog.hulls.values.flatMap { model -> [ShipState] in
            let factory = model.stockShip(id: id, serial: 1)
            return [factory] + model.systems.map { factory.configured(system: $0) }
        }
        for configuration in configurations {
            let model = try #require(catalog.hulls[configuration.hull])
            let commodity = model.bay?.commodity ?? CommodityID(rawValue: "commodity.ore")
            let item = try #require(catalog.commodities[commodity])
            let count = catalog.availableVolume(on: configuration, for: commodity) / item.cargoUnitsPerItem
            for origin in catalog.stations.keys {
                state.player.currentStation = origin
                for target in catalog.stations.keys where origin != target {
                    var empty: [BurnProfile: TransferQuote] = [:]
                    for loaded in [false, true] {
                        var ship = configuration
                        ship.fuel = ship.fuelCapacity
                        if loaded { ship.lots = [CargoLot(commodity: commodity, quantity: count, unitCost: 1)] }
                        state.player.ownedShips[id] = ship
                        var previous: TransferQuote?
                        for profile in model.burns {
                            let quote = try planner.quote(
                                destination: target, burnProfile: profile, ship: id, state: state,
                                catalog: catalog, searchForWindow: false
                            )
                            let path = try #require(catalog.trajectory(
                                from: origin, to: target, departure: quote.departureElapsedSeconds,
                                arrival: quote.arrivalElapsedSeconds
                            ))
                            let nearEnd = path.position(atProgress: 1 - 1e-10)
                            let difference = hypot(nearEnd.xAstronomicalUnits - path.end.xAstronomicalUnits,
                                                   nearEnd.yAstronomicalUnits - path.end.yAstronomicalUnits)
                            let context = "\(model.displayName) \(ship.system?.spec.name ?? "stock") \(origin.rawValue) → \(target.rawValue) \(profile) on day \(day)"
                            #expect(quote.feasibility != .invalidRequest && quote.fuelRequired > 0, "\(context)")
                            #expect(path.minimumRadiusAU > 0.1, "\(context)")
                            #expect(difference < 1e-7, "\(context)")
                            if let previous {
                                #expect(quote.flightDurationSeconds < previous.flightDurationSeconds, "\(context)")
                                #expect(quote.fuelRequired > previous.fuelRequired, "\(context)")
                            }
                            previous = quote
                            if let light = empty[profile] {
                                #expect(quote.fuelRequired > light.fuelRequired, "\(context)")
                                #expect(quote.flightDurationSeconds >= light.flightDurationSeconds, "\(context)")
                            } else {
                                empty[profile] = quote
                            }
                        }
                    }
                }
            }
        }
    }
}
