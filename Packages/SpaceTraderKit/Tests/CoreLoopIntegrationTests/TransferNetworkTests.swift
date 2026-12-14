import Foundation
import GameContent
import GameCore
import OrbitalMechanics
import Testing

struct TransferNetworkTests {
    static let departureDays = ProcessInfo.processInfo.environment["SPACE_TRADER_ORBIT_SWEEP"] == "1"
        ? Array(stride(from: 12, through: 5_250, by: 17))
        : [12, 88, 365, 917, 2_400, 5_000]

    @Test(arguments: departureDays)
    func allRoutesHaveOrderedBurnsContinuousInterceptsAndUsefulWindows(day: Int) throws {
        let scenario = GameContent.coreLoop
        let calculator = DeterministicTransferCalculator()
        let planner = GameTransferPlanner(transferQuoting: calculator)
        let stations = scenario.catalog.stations.keys.sorted { $0.rawValue < $1.rawValue }
        for origin in stations {
            var state = scenario.initialState
            state.currentTime = GameTime(elapsedSeconds: Int64(day) * 86_400)
            state.player.currentStation = origin
            let ship = try #require(state.player.activeShip)
            let capacity = try #require(state.player.ownedShips[ship]?.fuelCapacity)
            state.player.ownedShips[ship]?.fuel = capacity
            var reachable = false

            for destination in stations where destination != origin {
                var lastDuration = Int64.max
                var lastFuel = 0
                for profile in BurnProfile.allCases {
                    var request = try planner.request(
                        destination: destination, burnProfile: profile, ship: ship,
                        state: state, catalog: scenario.catalog
                    )
                    let quote = calculator.quote(for: request)
                    #expect(quote.flightDurationSeconds < lastDuration)
                    #expect(quote.fuelRequired > lastFuel)
                    lastDuration = quote.flightDurationSeconds
                    lastFuel = quote.fuelRequired
                    if quote.feasibility == .feasible { reachable = true }

                    let coast = try #require(TransferTrajectory(
                        from: request.origin.orbit, to: request.destination.orbit,
                        departureElapsedSeconds: quote.departureElapsedSeconds,
                        arrivalElapsedSeconds: quote.arrivalElapsedSeconds, propulsion: request.propulsion
                    ))
                    #expect(coast.minimumRadiusAU > 0.1)
                    #expect(coast.start == OrbitalPositionCalculator.position(
                        for: request.origin.orbit, atElapsedSeconds: quote.departureElapsedSeconds
                    ))
                    #expect(coast.end == OrbitalPositionCalculator.position(
                        for: request.destination.orbit, atElapsedSeconds: quote.arrivalElapsedSeconds
                    ))

                    // Test the integrated path just before the exact endpoint
                    // clamp, so a final jump to the target cannot mask errors.
                    let almostThere = coast.position(atProgress: 1 - 1e-10)
                    #expect(hypot(
                        almostThere.xAstronomicalUnits - coast.end.xAstronomicalUnits,
                        almostThere.yAstronomicalUnits - coast.end.yAstronomicalUnits
                    ) < 1e-7)
                    for fraction in [0.1, 0.5, 0.9] {
                        let a = coast.position(atProgress: fraction)
                        let b = coast.position(atProgress: fraction + 1e-6)
                        let km = hypot(a.xAstronomicalUnits - b.xAstronomicalUnits,
                                       a.yAstronomicalUnits - b.yAstronomicalUnits)
                            * DeterministicTransferCalculator.astronomicalUnitMetres / 1_000
                        let measured = km / (Double(quote.flightDurationSeconds) * 1e-6)
                        let speed = coast.telemetry(atProgress: fraction).speedKMPerSecond
                        #expect(speed > 0 && abs(measured - speed) < speed * 1e-4)
                        #expect(a.radiusAU >= coast.minimumRadiusAU - 1e-9)
                        #expect(a.radiusAU <= coast.maximumRadiusAU + 1e-9)
                    }

                    if let window = quote.nextEfficientDepartureElapsedSeconds {
                        #expect(window > quote.departureElapsedSeconds)
                        #expect(window - quote.departureElapsedSeconds <= 2_000 * 86_400)
                        request.departureElapsedSeconds = window
                        let later = calculator.quote(for: request)
                        #expect(later.feasibility != .invalidRequest)
                        #expect(later.fuelRequired < quote.fuelRequired)
                        #expect(abs(later.phaseErrorRadians) < abs(quote.phaseErrorRadians))
                        if later.feasibility == .feasible { reachable = true }
                        // A rounded fare often lasts weeks. There should be
                        // no reason to wait the final hour if leaving now
                        // would cost the same and arrive just as soon.
                        if window - quote.departureElapsedSeconds > 3_600 {
                            request.departureElapsedSeconds = window - 3_600
                            let prior = calculator.quote(for: request)
                            #expect(prior.fuelRequired > later.fuelRequired
                                    || prior.arrivalElapsedSeconds > later.arrivalElapsedSeconds
                                    || abs(prior.phaseErrorRadians) >= abs(quote.phaseErrorRadians))
                        }
                    }
                }
            }
            #expect(reachable, "A full Cicada needs a way out of \(origin.rawValue) now or at a suggested window")
        }
    }
}
