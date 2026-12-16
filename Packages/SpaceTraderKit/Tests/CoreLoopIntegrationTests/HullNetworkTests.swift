import Foundation
import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

struct HullNetworkTests {
    @Test(arguments: ["station.callisto-freeport", "station.neptune-far-sound"])
    func fullyLoadedOuterRunsKeepClassTimetables(_ port: String) throws {
        let s = GameContent.coreLoop
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        var state = s.initialState
        let id = try #require(state.player.activeShip)
        let to = StationID(rawValue: port)
        let ore = CommodityID(rawValue: "commodity.ore")
        let day = CoreLoopCommandHandler.gameDaySeconds
        let bounds = port == "station.callisto-freeport"
            ? [("swift", 36...46), ("pipit", 53...61), ("massif", 335...370)]
            : [("swift", 40...50), ("pipit", 57...66), ("massif", 355...390),
               ("narwhal", 200...240), ("leviathan", 320...365)]
        for (name, target) in bounds {
            let hull = try #require(s.catalog.hulls[ShipHullID(rawValue: "hull." + name)])
            var ship = hull.stockShip(id: id, serial: 1)
            ship.fuel = ship.fuelCapacity
            if let bay = hull.bay {
                let item = try #require(s.catalog.commodities[bay.commodity])
                ship.lots = [.init(commodity: item.id, quantity: bay.capacity / item.cargoUnitsPerItem, unitCost: 1)]
            }
            let rest = s.catalog.availableVolume(on: ship)
            if rest > 0 { ship.lots.append(.init(commodity: ore, quantity: rest, unitCost: 1)) }
            #expect(try s.catalog.stowage(of: ship).units == ship.cargoCapacity)
            state.player.ownedShips[id] = ship
            var longest: Int64 = 0
            for d in stride(from: 12, through: 5_250, by: 37) {
                state.currentTime = .init(elapsedSeconds: Int64(d) * day)
                let q = try planner.quote(destination: to, burnProfile: .economy, ship: id,
                                          state: state, catalog: s.catalog, searchForWindow: false)
                #expect(q.feasibility != .invalidRequest)
                if q.feasibility == .feasible {
                    longest = max(longest, q.flightDurationSeconds)
                    #expect(q.warnings.contains(.longFlight) == (q.flightDurationSeconds > 180 * day))
                }
            }
            #expect(target.contains(Int((longest + day - 1) / day)), "\(name)")
        }
    }

    static let days = ProcessInfo.processInfo.environment["SPACE_TRADER_ORBIT_SWEEP"] == "1"
        ? TransferNetworkTests.departureDays : [12, 917, 5_000]

    /// The drive changes where we meet a moving destination. Check both
    /// limits of every payload envelope, including the fastest courier and
    /// the heaviest hauler, before allowing a model into the dealer catalog.
    @Test(arguments: days)
    func everyHullKeepsAnOrderedSafeIntercept(day: Int) throws {
        let scenario = try ReviewedShipyards.sample.get()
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
                                // The short Vesta crossing can round a few seats and an
                                // empty cabin to the same whole tank unit. Fixed-timetable
                                // drives must still pay strictly more before rounding.
                                let units = count * item.cargoUnitsPerItem
                                let dry = ship.configuration.performance(for: model, payload: 0, burn: profile, fuelPenalty: 0)
                                let full = ship.configuration.performance(for: model, payload: units, burn: profile, fuelPenalty: 0)
                                #expect(full.fuelScale > dry.fuelScale, "\(context)")
                                if dry.coastBias == full.coastBias {
                                    let ratio = full.fuelScale / dry.fuelScale
                                    let lower = Double(light.fuelRequired - 1) * ratio
                                    let upper = ceil(Double(light.fuelRequired) * ratio)
                                    #expect(Double(quote.fuelRequired) > lower && Double(quote.fuelRequired) <= upper, "\(context)")
                                } else {
                                    #expect(quote.fuelRequired > light.fuelRequired, "\(context)")
                                }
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
