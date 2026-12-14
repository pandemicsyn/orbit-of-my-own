import Foundation
import OrbitalMechanics
import Testing
@testable import GameCore

struct CoreLoopCommandHandlerTests {
    @Test
    func plannerMapsGameStationBodiesTimeShipAndBurnIntoRequest() throws {
        let fixture = CoreLoopFixture()
        let request = try GameTransferPlanner(transferQuoting: TestQuoter()).request(
            destination: fixture.destination,
            burnProfile: .economy,
            ship: fixture.ship,
            state: fixture.state,
            catalog: fixture.catalog
        )

        #expect(request.origin.id.rawValue == fixture.origin.rawValue)
        #expect(request.destination.id.rawValue == fixture.destination.rawValue)
        #expect(request.origin.orbit == fixture.catalog.bodies[fixture.originBody]?.orbit)
        #expect(request.destination.orbit == fixture.catalog.bodies[fixture.destinationBody]?.orbit)
        #expect(request.departureElapsedSeconds == fixture.state.currentTime.elapsedSeconds)
        #expect(request.currentFuel == 10)
        #expect(request.fuelCapacity == 20)
        #expect(request.burnProfile == .economy)
    }

    @Test
    func plannerRejectsInvalidIdentityAndTravelStates() {
        let fixture = CoreLoopFixture()
        let planner = GameTransferPlanner(transferQuoting: TestQuoter())

        #expect(throws: TransferPlanningError.sameDestination) {
            try planner.request(
                destination: fixture.origin,
                burnProfile: .standard,
                ship: fixture.ship,
                state: fixture.state,
                catalog: fixture.catalog
            )
        }
        #expect(throws: TransferPlanningError.unknownDestination) {
            try planner.request(
                destination: StationID(rawValue: "station.unknown"),
                burnProfile: .standard,
                ship: fixture.ship,
                state: fixture.state,
                catalog: fixture.catalog
            )
        }

        var transit = fixture.state
        transit.player.currentStation = nil
        transit.activeJourney = fixture.journey
        #expect(throws: TransferPlanningError.shipInTransit) {
            try planner.request(
                destination: fixture.destination,
                burnProfile: .standard,
                ship: fixture.ship,
                state: transit,
                catalog: fixture.catalog
            )
        }

        var badCatalog = fixture.catalog
        badCatalog.bodies[fixture.originBody]?.orbit.phaseAtEpochRadians = .nan
        #expect(throws: TransferPlanningError.invalidCatalog) {
            try planner.request(
                destination: fixture.destination,
                burnProfile: .standard,
                ship: fixture.ship,
                state: fixture.state,
                catalog: badCatalog
            )
        }
    }

    @Test
    func buyAndSellRecomputeScarcityPriceImmediately() throws {
        let fixture = CoreLoopFixture()
        let handler = fixture.handler()

        let bought = handler.transition(
            for: .buy(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.origin,
                ship: fixture.ship
            ),
            from: fixture.state,
            catalog: fixture.catalog
        )
        #expect(bought.result == .accepted(.bought(
            commodity: fixture.water,
            quantity: 1,
            totalCredits: 160
        )))
        #expect(bought.state.markets[fixture.origin]?.listings[fixture.water]?.stock == 4)
        let boughtBook = try bought.state.pricing(at: fixture.origin, for: fixture.water, catalog: fixture.catalog)
        #expect(boughtBook.ask == 170)

        let sold = handler.transition(
            for: .sell(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.origin,
                ship: fixture.ship
            ),
            from: fixture.state,
            catalog: fixture.catalog
        )
        #expect(sold.result == .accepted(.sold(
            commodity: fixture.water,
            quantity: 1,
            totalCredits: 140
        )))
        #expect(sold.state.markets[fixture.origin]?.listings[fixture.water]?.stock == 6)
        let soldBook = try sold.state.pricing(at: fixture.origin, for: fixture.water, catalog: fixture.catalog)
        #expect(soldBook.bid == 130)
    }

    @Test
    func malformedTradeRuleAndMarketCapacityRejectWithoutMutation() {
        let fixture = CoreLoopFixture()
        var badCatalog = fixture.catalog
        badCatalog.stations[fixture.origin]?.marketRules[fixture.water]?.sensitivityPermille = -1
        fixture.expectRejection(
            .buy(commodity: fixture.water, quantity: 1, station: fixture.origin, ship: fixture.ship),
            state: fixture.state,
            catalog: badCatalog,
            reason: .invalidState
        )

        var full = fixture.state
        full.markets[fixture.origin]?.listings[fixture.water]?.stockMilli = 20_000
        fixture.expectRejection(
            .sell(commodity: fixture.water, quantity: 1, station: fixture.origin, ship: fixture.ship),
            state: full,
            reason: .warehouseFull
        )
    }

    @Test
    func refuelAcceptsExactTankBoundaryAndRejectsEveryFailureAtomically() {
        let fixture = CoreLoopFixture()
        let handler = fixture.handler()
        let exact = handler.transition(
            for: .refuel(units: 10, station: fixture.origin, ship: fixture.ship),
            from: fixture.state,
            catalog: fixture.catalog
        )
        #expect(exact.result == .accepted(.refueled(
            ship: fixture.ship,
            units: 10,
            totalCredits: 50
        )))
        #expect(exact.state.player.credits == 950)
        #expect(exact.state.player.ownedShips[fixture.ship]?.fuel == 20)

        fixture.expectRejection(
            .refuel(units: 0, station: fixture.origin, ship: fixture.ship),
            state: fixture.state,
            reason: .invalidQuantity
        )
        fixture.expectRejection(
            .refuel(units: 11, station: fixture.origin, ship: fixture.ship),
            state: fixture.state,
            reason: .tankFull
        )
        var poor = fixture.state
        poor.player.credits = 49
        fixture.expectRejection(
            .refuel(units: 10, station: fixture.origin, ship: fixture.ship),
            state: poor,
            reason: .insufficientCredits
        )
        var malformed = fixture.state
        malformed.player.ownedShips[fixture.ship]?.fuel = 21
        fixture.expectRejection(
            .refuel(units: 1, station: fixture.origin, ship: fixture.ship),
            state: malformed,
            reason: .invalidState
        )
    }

    @Test
    func fractionalMarketProductionIsInvariantAcrossChunking() {
        let fixture = CoreLoopFixture()
        let handler = fixture.handler()
        let day = CoreLoopCommandHandler.gameDaySeconds
        var chunked = fixture.state
        for dayNumber in 1...4 {
            chunked = handler.transition(
                for: .advanceTime(to: GameTime(
                    elapsedSeconds: fixture.state.currentTime.elapsedSeconds + Int64(dayNumber) * day
                )),
                from: chunked,
                catalog: fixture.catalog
            ).state
        }

        let oneShot = handler.transition(
            for: .advanceTime(to: GameTime(
                elapsedSeconds: fixture.state.currentTime.elapsedSeconds + 4 * day
            )),
            from: fixture.state,
            catalog: fixture.catalog
        ).state

        #expect(chunked == oneShot)
        #expect(oneShot.markets[fixture.origin]?.listings[fixture.water]?.stock == 6)
        #expect(oneShot.markets[fixture.origin]?.listings[fixture.water]?.stockMilli == 6_048)
    }

    @Test
    func timeAdvanceClampsStockAndPriceAtAuthoredBounds() throws {
        let fixture = CoreLoopFixture()
        var catalog = fixture.catalog
        catalog.stations[fixture.origin]?.marketRules[fixture.water] = fixture.rule(
            production: 100_000,
            consumption: 0
        )
        var state = fixture.state
        state.markets[fixture.origin]?.listings[fixture.water]?.stockMilli = 19_750

        let saturated = fixture.handler().transition(
            for: .advanceTime(to: fixture.time(daysAfterStart: 1)),
            from: state,
            catalog: catalog
        )
        #expect(saturated.result.wasAccepted)
        #expect(saturated.state.markets[fixture.origin]?.listings[fixture.water]?.stock == 20)
        #expect(saturated.state.markets[fixture.origin]?.listings[fixture.water]?.stockMilli == 20_000)
        let saturatedBook = try saturated.state.pricing(at: fixture.origin, for: fixture.water, catalog: catalog)
        #expect(saturatedBook.ask == 52)

        catalog.stations[fixture.origin]?.marketRules[fixture.water] = fixture.rule(
            production: 0,
            consumption: 100_000
        )
        let depleted = fixture.handler().transition(
            for: .advanceTime(to: fixture.time(daysAfterStart: 1)),
            from: state,
            catalog: catalog
        )
        #expect(depleted.state.markets[fixture.origin]?.listings[fixture.water]?.stock == 0)
        let depletedBook = try depleted.state.pricing(at: fixture.origin, for: fixture.water, catalog: catalog)
        #expect(depletedBook.bid == 189)
    }

    @Test
    func portCannotSponsorAFundedRouteOrAnIneligibleShip() {
        let fixture = CoreLoopFixture()
        fixture.expectRejection(
            .sponsoredDeparture(destination: fixture.destination, waitUntil: nil, ship: fixture.ship),
            state: fixture.state, reason: .recoveryUnavailable
        )
        var broke = fixture.state
        broke.player.credits = 0
        broke.player.ownedShips[fixture.ship]?.fuel = 0
        broke.player.ownedShips[fixture.ship]?.cargoCapacity = 2
        fixture.expectRejection(
            .sponsoredDeparture(destination: fixture.destination, waitUntil: nil, ship: fixture.ship),
            state: broke, reason: .cargoFull, handler: fixture.handler(feasibility: .insufficientCurrentFuel)
        )
    }

    @Test
    func departureDeductsFuelAndCreatesDeterministicQuoteSnapshot() {
        let fixture = CoreLoopFixture()
        let handler = fixture.handler(fuel: 7, durationDays: 3)
        let command = GameCommand.depart(
            destination: fixture.destination,
            burnProfile: .express,
            ship: fixture.ship
        )

        let first = handler.transition(for: command, from: fixture.state, catalog: fixture.catalog)
        let repeated = handler.transition(for: command, from: fixture.state, catalog: fixture.catalog)

        #expect(first == repeated)
        #expect(first.result.wasAccepted)
        #expect(first.state.player.currentStation == nil)
        #expect(first.state.player.ownedShips[fixture.ship]?.fuel == 3)
        #expect(first.state.activeJourney?.fuelCommitted == 7)
        #expect(first.state.activeJourney?.projectedArrivalFuel == 3)
        #expect(first.state.activeJourney?.burnProfile == .express)
        #expect(first.state.activeJourney?.alignment == .good)
        #expect(first.state.activeJourney?.arrivesAt == fixture.time(daysAfterStart: 3))
        #expect(first.state.activeJourney?.id.rawValue.contains(fixture.destination.rawValue) == true)
    }

    @Test
    func departureDistinguishesInsufficientFuelTankLimitAndMalformedQuote() {
        let fixture = CoreLoopFixture()
        let command = GameCommand.depart(
            destination: fixture.destination,
            burnProfile: .standard,
            ship: fixture.ship
        )
        fixture.expectRejection(
            command,
            state: fixture.state,
            reason: .insufficientFuel,
            handler: fixture.handler(fuel: 11, feasibility: .insufficientCurrentFuel)
        )
        fixture.expectRejection(
            command,
            state: fixture.state,
            reason: .unavailableRoute,
            handler: fixture.handler(fuel: 21, feasibility: .exceedsTankCapacity)
        )
        fixture.expectRejection(
            command,
            state: fixture.state,
            reason: .invalidState,
            handler: fixture.handler(malformed: true)
        )
        fixture.expectRejection(
            command,
            state: fixture.state,
            reason: .invalidState,
            handler: fixture.handler(fuel: 4, feasibility: .insufficientCurrentFuel)
        )
    }

    @Test
    func dockAndDepartureRejectionsPreserveTheExactInputState() {
        let fixture = CoreLoopFixture()
        fixture.expectRejection(
            .depart(destination: fixture.origin, burnProfile: .standard, ship: fixture.ship),
            state: fixture.state,
            reason: .sameDestination
        )
        fixture.expectRejection(
            .depart(
                destination: StationID(rawValue: "station.unknown"),
                burnProfile: .standard,
                ship: fixture.ship
            ),
            state: fixture.state,
            reason: .unknownDestination
        )
        fixture.expectRejection(
            .depart(
                destination: fixture.destination,
                burnProfile: .standard,
                ship: ShipID(rawValue: "ship.unknown")
            ),
            state: fixture.state,
            reason: .unknownShip
        )

        var undocked = fixture.state
        undocked.player.currentStation = nil
        fixture.expectRejection(
            .depart(
                destination: fixture.destination,
                burnProfile: .standard,
                ship: fixture.ship
            ),
            state: undocked,
            reason: .wrongStation
        )
        fixture.expectRejection(
            .refuel(units: 1, station: fixture.destination, ship: fixture.ship),
            state: fixture.state,
            reason: .wrongStation
        )

        var creditOverflow = fixture.state
        creditOverflow.player.credits = .max
        fixture.expectRejection(
            .sell(commodity: fixture.water, quantity: 1, station: fixture.origin, ship: fixture.ship),
            state: creditOverflow,
            reason: .invalidState
        )
    }

    @Test
    func travelAdvancesEveryMarketAndArrivalEmitsExactlyOnce() {
        let fixture = CoreLoopFixture()
        let handler = fixture.handler(fuel: 4, durationDays: 2)
        let departure = handler.transition(
            for: .depart(
                destination: fixture.destination,
                burnProfile: .standard,
                ship: fixture.ship
            ),
            from: fixture.state,
            catalog: fixture.catalog
        )
        let arrived = handler.transition(
            for: .advanceTime(to: fixture.time(daysAfterStart: 2)),
            from: departure.state,
            catalog: fixture.catalog
        )

        #expect(arrived.result.wasAccepted)
        #expect(arrived.state.activeJourney == nil)
        #expect(arrived.state.player.currentStation == fixture.destination)
        #expect(arrived.events == [.arrived(
            journey: departure.state.activeJourney!.id,
            ship: fixture.ship,
            origin: fixture.origin,
            destination: fixture.destination,
            arrivedAt: fixture.time(daysAfterStart: 2)
        )])
        #expect(arrived.state.markets.values.allSatisfy {
            $0.lastUpdatedAt == fixture.time(daysAfterStart: 2)
        })

        let later = handler.transition(
            for: .advanceTime(to: fixture.time(daysAfterStart: 3)),
            from: arrived.state,
            catalog: fixture.catalog
        )
        #expect(later.result.wasAccepted)
        #expect(later.events.isEmpty)
        #expect(later.state.player.currentStation == fixture.destination)
    }

    @Test
    func backwardTimeAndNegativeStockRejectWithoutMutation() {
        let fixture = CoreLoopFixture()
        fixture.expectRejection(
            .advanceTime(to: GameTime(
                elapsedSeconds: fixture.state.currentTime.elapsedSeconds - 1
            )),
            state: fixture.state,
            reason: .timeCannotMoveBackward
        )

        var malformed = fixture.state
        malformed.markets[fixture.origin]?.listings[fixture.water]?.stockMilli = -1
        fixture.expectRejection(
            .advanceTime(to: fixture.time(daysAfterStart: 1)),
            state: malformed,
            reason: .invalidState
        )
    }
}

private struct TestQuoter: TransferQuoting {
    var fuel: Int = 4
    var durationDays: Int64 = 2
    var feasibility: TransferFeasibility = .feasible
    var malformed = false

    func quote(for request: TransferRequest) -> TransferQuote {
        let duration = durationDays * CoreLoopCommandHandler.gameDaySeconds
        return TransferQuote(
            origin: request.origin.id,
            destination: request.destination.id,
            departureElapsedSeconds: request.departureElapsedSeconds,
            arrivalElapsedSeconds: request.departureElapsedSeconds + duration,
            flightDurationSeconds: duration,
            fuelRequired: fuel,
            projectedArrivalFuel: max(0, request.currentFuel - fuel),
            phaseErrorRadians: malformed ? .nan : 0.2,
            alignment: .good,
            burnProfile: request.burnProfile,
            warnings: [],
            feasibility: feasibility,
            nextEfficientDepartureElapsedSeconds: request.departureElapsedSeconds + 86_400
        )
    }
}

private struct CoreLoopFixture {
    let origin = StationID(rawValue: "station.origin")
    let destination = StationID(rawValue: "station.destination")
    let originBody = CelestialBodyID(rawValue: "body.origin")
    let destinationBody = CelestialBodyID(rawValue: "body.destination")
    let ship = ShipID(rawValue: "ship.cicada")
    let hull = ShipHullID(rawValue: "hull.cicada")
    let water = CommodityID(rawValue: "commodity.water")
    let start = GameTime(elapsedSeconds: 10 * 86_400)

    var catalog: GameCatalog {
        let originStation = StationDefinition(
            id: origin,
            displayName: "Origin",
            body: originBody,
            marketRules: [water: rule()],
            services: StationServiceDefinition(propellantUnitPrice: 5)
        )
        let destinationStation = StationDefinition(
            id: destination,
            displayName: "Destination",
            body: destinationBody,
            marketRules: [water: rule()],
            services: StationServiceDefinition(propellantUnitPrice: 4)
        )
        return GameCatalog(
            commodities: [
                water: CommodityDefinition(id: water, displayName: "Water", cargoUnitsPerItem: 1),
            ],
            hulls: [hull: ShipHullDefinition(id: hull, displayName: "Cicada")],
            bodies: [
                originBody: CelestialBodyDefinition(
                    id: originBody,
                    displayName: "Origin",
                    orbitalRadiusAstronomicalUnits: 1,
                    orbitalPeriodSeconds: 100 * 86_400,
                    phaseAtEpochRadians: 0
                ),
                destinationBody: CelestialBodyDefinition(
                    id: destinationBody,
                    displayName: "Destination",
                    orbitalRadiusAstronomicalUnits: 2,
                    orbitalPeriodSeconds: 200 * 86_400,
                    phaseAtEpochRadians: 1
                ),
            ],
            stations: [origin: originStation, destination: destinationStation],
            characters: [:]
        )
    }

    var state: GameState {
        let shipState = ShipState(
            id: ship,
            hull: hull,
            displayName: "Cicada",
            cargo: [water: 2],
            cargoCapacity: 20,
            fuel: 10,
            fuelCapacity: 20,
            condition: 100,
            installedModules: []
        )
        let market = { (station: StationID) in
            MarketState(
                station: station,
                listings: [water: MarketListing(stock: 5)],
                lastUpdatedAt: start
            )
        }
        return GameState(
            currentTime: start,
            player: PlayerState(
                credits: 1_000,
                ownedShips: [ship: shipState],
                activeShip: ship,
                currentStation: origin
            ),
            markets: [origin: market(origin), destination: market(destination)],
            activeJourney: nil
        )
    }

    var journey: ActiveJourney {
        ActiveJourney(
            ship: ship,
            origin: origin,
            destination: destination,
            departedAt: start,
            arrivesAt: time(daysAfterStart: 2),
            id: JourneyID(rawValue: "journey.test"),
            burnProfile: .standard,
            fuelCommitted: 4,
            projectedArrivalFuel: 10,
            phaseErrorRadians: 0.2,
            alignment: .good
        )
    }

    func rule(production: Int = 1_500, consumption: Int = 1_250) -> MarketRule {
        MarketRule(
            basePrice: 100,
            targetStock: 10,
            storageCapacity: 20,
            productionMilliPerDay: production,
            consumptionMilliPerDay: consumption,
            minimumPermille: 500,
            maximumPermille: 2_000,
            sensitivityPermille: 1_000
        )
    }

    func time(daysAfterStart days: Int64) -> GameTime {
        GameTime(elapsedSeconds: start.elapsedSeconds + days * 86_400)
    }

    func handler(
        fuel: Int = 4,
        durationDays: Int64 = 2,
        feasibility: TransferFeasibility = .feasible,
        malformed: Bool = false
    ) -> CoreLoopCommandHandler {
        CoreLoopCommandHandler(transferQuoting: TestQuoter(
            fuel: fuel,
            durationDays: durationDays,
            feasibility: feasibility,
            malformed: malformed
        ))
    }

    func expectRejection(
        _ command: GameCommand,
        state: GameState,
        catalog: GameCatalog? = nil,
        reason: CommandRejectionReason,
        handler: CoreLoopCommandHandler? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let transition = (handler ?? self.handler()).transition(
            for: command,
            from: state,
            catalog: catalog ?? self.catalog
        )
        #expect(transition.state == state, sourceLocation: sourceLocation)
        #expect(transition.events.isEmpty, sourceLocation: sourceLocation)
        guard case .rejected(let rejection) = transition.result else {
            Issue.record("Expected rejection, got \(transition.result)", sourceLocation: sourceLocation)
            return
        }
        #expect(rejection.reason == reason, sourceLocation: sourceLocation)
    }
}
