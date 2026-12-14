import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

struct CoreLoopIntegrationTests {
    private let scenario = GameContent.coreLoop
    private let calculator = DeterministicTransferCalculator()

    @Test
    func authoredCeresMarsTradeTravelsArrivesAndNetsProfitAfterFuel() throws {
        let ids = CoreLoopIDs()
        let handler = CoreLoopCommandHandler(transferQuoting: calculator)
        let planner = GameTransferPlanner(transferQuoting: calculator)
        var state = scenario.initialState

        let soldMachinery = handler.transition(
            for: .sell(
                commodity: ids.machinery,
                quantity: 1,
                station: ids.ceres,
                ship: ids.ship
            ),
            from: state,
            catalog: scenario.catalog
        )
        #expect(soldMachinery.result.wasAccepted)
        state = soldMachinery.state

        let waterPurchase = handler.transition(
            for: .buy(
                commodity: ids.water,
                quantity: 10,
                station: ids.ceres,
                ship: ids.ship
            ),
            from: state,
            catalog: scenario.catalog
        )
        guard case .accepted(.bought(_, _, let purchaseCost)) = waterPurchase.result else {
            Issue.record("The authored starter cargo purchase must clear")
            return
        }
        state = waterPurchase.state

        let quote = try planner.quote(
            destination: ids.mars,
            burnProfile: .economy,
            ship: ids.ship,
            state: state,
            catalog: scenario.catalog
        )
        #expect(quote.feasibility == .feasible)
        #expect(quote.alignment == .good)

        let departure = handler.transition(
            for: .depart(
                destination: ids.mars,
                burnProfile: .economy,
                ship: ids.ship
            ),
            from: state,
            catalog: scenario.catalog
        )
        #expect(departure.result.wasAccepted)
        let journey = try #require(departure.state.activeJourney)

        let arrival = handler.transition(
            for: .advanceTime(to: journey.arrivesAt),
            from: departure.state,
            catalog: scenario.catalog
        )
        #expect(arrival.result.wasAccepted)
        #expect(arrival.state.player.currentStation == ids.mars)
        #expect(arrival.state.activeJourney == nil)
        #expect(arrival.events.count == 1)

        let waterSale = handler.transition(
            for: .sell(
                commodity: ids.water,
                quantity: 10,
                station: ids.mars,
                ship: ids.ship
            ),
            from: arrival.state,
            catalog: scenario.catalog
        )
        guard case .accepted(.sold(_, _, let saleRevenue)) = waterSale.result else {
            Issue.record("Water bought at Ceres must be saleable after Mars arrival")
            return
        }

        let ceresFuelPrice = try #require(
            scenario.catalog.stations[ids.ceres]?.services.propellantUnitPrice
        )
        let fuelCost = quote.fuelRequired * ceresFuelPrice
        #expect(purchaseCost == 162)
        #expect(saleRevenue == 815)
        #expect(saleRevenue - purchaseCost - fuelCost == 149)
        #expect(waterSale.state.ledger.latest?.realizedNet == 149)
        #expect(waterSale.state.player.credits > scenario.initialState.player.credits)
    }

    @Test
    func actualJourneyCanFinishOnceThroughOfflineReconciliation() throws {
        let ids = CoreLoopIDs()
        let handler = CoreLoopCommandHandler(transferQuoting: calculator)
        let departed = handler.transition(
            for: .depart(
                destination: ids.mars,
                burnProfile: .economy,
                ship: ids.ship
            ),
            from: scenario.initialState,
            catalog: scenario.catalog
        )
        let journey = try #require(departed.state.activeJourney)
        let remainingSeconds = 100 * CoreLoopCommandHandler.gameDaySeconds
        let preOfflineTime = GameTime(
            elapsedSeconds: journey.arrivesAt.elapsedSeconds - remainingSeconds
        )
        let progressed = handler.transition(
            for: .advanceTime(to: preOfflineTime),
            from: departed.state,
            catalog: scenario.catalog
        )
        #expect(progressed.state.activeJourney != nil)

        let envelope = SaveEnvelope(savedAtUnixSeconds: 1_000, state: progressed.state)
        let reconciler = OfflineReconciler(
            clock: FixedIntegrationClock(now: 1_100),
            gameSecondsPerRealSecond: CoreLoopCommandHandler.gameDaySeconds
        )
        let first = try reconciler.reconcile(
            envelope,
            catalog: scenario.catalog,
            commandHandler: handler
        )

        #expect(first.state.player.currentStation == ids.mars)
        #expect(first.state.activeJourney == nil)
        #expect(first.events.count == 1)

        let second = try reconciler.reconcile(
            first.envelope,
            catalog: scenario.catalog,
            commandHandler: handler
        )
        #expect(second.events.isEmpty)
        #expect(second.state == first.state)
    }

    @Test
    func zeroCashAndFuelCanRecoverAtEveryAuthoredPort() throws {
        let ids = CoreLoopIDs()
        let handler = CoreLoopCommandHandler(transferQuoting: calculator)
        let planner = GameTransferPlanner(transferQuoting: calculator)

        let authoredStations = scenario.catalog.stations.keys.sorted { $0.rawValue < $1.rawValue }
        for station in authoredStations {
            var state = scenario.initialState
            state.player.currentStation = station
            state.player.credits = 0
            state.player.ownedShips[ids.ship]?.fuel = 0
            state.player.ownedShips[ids.ship]?.lots = []
            state.board = .posted(for: state, catalog: scenario.catalog)
            let route = try #require(planner.sponsorship(for: state, catalog: scenario.catalog))
            let launched = handler.transition(
                for: .sponsoredDeparture(destination: route.destination, waitUntil: route.waitUntil, ship: ids.ship),
                from: state, catalog: scenario.catalog
            )
            let flight = try #require(launched.state.activeJourney)
            #expect(flight.origin == station)
            #expect(flight.manifest.sealedUnits == 1)
            #expect(flight.manifest.sponsoredFuel == flight.fuelCommitted)
            #expect(launched.state.player.credits == 0)
            #expect(launched.state.player.ownedShips[ids.ship]?.fuel == 0)
            let docked = handler.transition(
                for: .advanceTime(to: flight.arrivesAt), from: launched.state, catalog: scenario.catalog
            )
            #expect(docked.state.player.credits == 120)
            #expect(docked.state.player.currentStation == route.destination)
            #expect(docked.state.player.ownedShips[ids.ship]?.cargo.isEmpty == true)
            #expect(docked.state.ledger.completedJobs == 0)
            #expect(docked.state.ledger.latest?.realizedNet == 120)
        }
    }

    @Test
    func starterTankConnectsTheSixPortNetworkFromCeres() throws {
        let ids = CoreLoopIDs()
        let planner = GameTransferPlanner(transferQuoting: calculator)
        let allStations = Set(scenario.catalog.stations.keys)
        var visited: Set<StationID> = [ids.ceres]
        var frontier: [StationID] = [ids.ceres]

        while let origin = frontier.first {
            frontier.removeFirst()
            var state = scenario.initialState
            state.player.currentStation = origin
            state.player.ownedShips[ids.ship]?.fuel = 80
            state.activeJourney = nil

            for destination in allStations.subtracting(visited) {
                let canFly = BurnProfile.allCases.contains { profile in
                    guard let quote = try? planner.quote(
                        destination: destination,
                        burnProfile: profile,
                        ship: ids.ship,
                        state: state,
                        catalog: scenario.catalog
                    ) else { return false }
                    return quote.feasibility == .feasible
                }
                if canFly {
                    visited.insert(destination)
                    frontier.append(destination)
                }
            }
        }

        #expect(visited == allStations)
    }

    @Test
    func authoredMarketsDoNotSaturateDuringFirstThirtyDays() throws {
        let handler = CoreLoopCommandHandler(transferQuoting: calculator)
        let start = scenario.initialState
        let target = GameTime(
            elapsedSeconds: start.currentTime.elapsedSeconds
                + 30 * CoreLoopCommandHandler.gameDaySeconds
        )
        let advanced = handler.transition(
            for: .advanceTime(to: target),
            from: start,
            catalog: scenario.catalog
        )
        #expect(advanced.result.wasAccepted)

        for (stationID, market) in advanced.state.markets {
            let station = try #require(scenario.catalog.stations[stationID])
            for (commodityID, listing) in market.listings {
                let rule = try #require(station.marketRules[commodityID])
                #expect(listing.stock > 0)
                #expect(listing.stock < rule.storageCapacity)
            }
        }
    }
}

private struct CoreLoopIDs {
    let ceres = StationID(rawValue: "station.ceres-mining-one")
    let mars = StationID(rawValue: "station.mars-arcadia-exchange")
    let earth = StationID(rawValue: "station.earth-luna-gateway")
    let ship = ShipID(rawValue: "ship.player.cicada")
    let water = CommodityID(rawValue: "commodity.water")
    let machinery = CommodityID(rawValue: "commodity.machinery")
}

private struct FixedIntegrationClock: UnixWallClock {
    let now: Int64

    func nowUnixSeconds() -> Int64 { now }
}
