import Foundation
import Testing
@testable import GameCore

struct TradingCommandHandlerTests {
    private let handler = TradingCommandHandler()

    @Test
    func buyUpdatesCreditsCargoStockAndReceiptAtomically() {
        let fixture = Fixture()
        let original = fixture.state

        let transition = handler.transition(
            for: .buy(
                commodity: fixture.water,
                quantity: 3,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: original,
            catalog: fixture.catalog
        )

        #expect(transition.result == .accepted(.bought(
            commodity: fixture.water,
            quantity: 3,
            totalCredits: 78
        )))
        #expect(transition.state.player.credits == 922)
        #expect(transition.state.player.ownedShips[fixture.ship]?.cargo[fixture.water] == 5)
        #expect(transition.state.markets[fixture.station]?.listings[fixture.water]?.stock == 17)
        #expect(original.player.credits == 1_000)
        #expect(original.player.ownedShips[fixture.ship]?.cargo[fixture.water] == 2)
        #expect(original.markets[fixture.station]?.listings[fixture.water]?.stock == 20)
    }

    @Test
    func sellUpdatesCreditsCargoStockAndReceiptAtomically() {
        let fixture = Fixture()
        let original = fixture.state

        let transition = handler.transition(
            for: .sell(
                commodity: fixture.water,
                quantity: 2,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: original,
            catalog: fixture.catalog
        )

        #expect(transition.result == .accepted(.sold(
            commodity: fixture.water,
            quantity: 2,
            totalCredits: 48
        )))
        #expect(transition.state.player.credits == 1_048)
        #expect(transition.state.player.ownedShips[fixture.ship]?.cargo[fixture.water] == nil)
        #expect(transition.state.markets[fixture.station]?.listings[fixture.water]?.stock == 22)
        #expect(original.player.credits == 1_000)
        #expect(original.player.ownedShips[fixture.ship]?.cargo[fixture.water] == 2)
        #expect(original.markets[fixture.station]?.listings[fixture.water]?.stock == 20)
    }

    @Test(arguments: [0, -1, Int.min])
    func nonpositiveQuantityIsRejectedWithoutMutation(quantity: Int) {
        let fixture = Fixture()
        expectRejection(
            .buy(
                commodity: fixture.water,
                quantity: quantity,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: fixture.state,
            catalog: fixture.catalog,
            reason: .invalidQuantity
        )
    }

    @Test
    func unknownShipIsRejectedWithoutMutation() {
        let fixture = Fixture()
        expectRejection(
            .buy(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: ShipID(rawValue: "ship.unknown")
            ),
            from: fixture.state,
            catalog: fixture.catalog,
            reason: .unknownShip
        )
    }

    @Test
    func unknownCommodityIsRejectedWithoutMutation() {
        let fixture = Fixture()
        expectRejection(
            .buy(
                commodity: CommodityID(rawValue: "commodity.unknown"),
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: fixture.state,
            catalog: fixture.catalog,
            reason: .unknownCommodity
        )
    }

    @Test
    func commodityMissingFromMarketIsRejectedWithoutMutation() {
        let fixture = Fixture()
        var state = fixture.state
        state.markets[fixture.station]?.listings.removeValue(forKey: fixture.food)

        expectRejection(
            .sell(
                commodity: fixture.food,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: state,
            catalog: fixture.catalog,
            reason: .unknownCommodity
        )
    }

    @Test
    func shipInTransitIsRejectedWithoutMutation() {
        let fixture = Fixture()
        var state = fixture.state
        state.activeJourney = ActiveJourney(
            ship: fixture.ship,
            origin: fixture.station,
            destination: StationID(rawValue: "station.mars"),
            departedAt: .zero,
            arrivesAt: GameTime(elapsedSeconds: 10)
        )

        expectRejection(
            .buy(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: state,
            catalog: fixture.catalog,
            reason: .shipInTransit
        )
    }

    @Test
    func playerAtAnotherStationIsRejectedWithoutMutation() {
        let fixture = Fixture()
        var state = fixture.state
        state.player.currentStation = StationID(rawValue: "station.mars")

        expectRejection(
            .buy(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: state,
            catalog: fixture.catalog,
            reason: .wrongStation
        )
    }

    @Test
    func missingMarketIsRejectedWithoutMutation() {
        let fixture = Fixture()
        var state = fixture.state
        state.markets.removeValue(forKey: fixture.station)

        expectRejection(
            .sell(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: state,
            catalog: fixture.catalog,
            reason: .wrongStation
        )
    }

    @Test
    func inconsistentMarketStationIsRejectedAsInvalidState() {
        let fixture = Fixture()
        var state = fixture.state
        state.markets[fixture.station]?.station = StationID(rawValue: "station.wrong")

        expectRejection(
            .buy(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: state,
            catalog: fixture.catalog,
            reason: .invalidState
        )
    }

    @Test
    func inconsistentSelectedShipIdentifierRejectsBuyAndSellWithoutMutation() {
        let fixture = Fixture()
        var state = fixture.state
        state.player.ownedShips[fixture.ship]?.id = ShipID(rawValue: "ship.mismatched")

        expectRejection(
            fixture.buyWater,
            from: state,
            catalog: fixture.catalog,
            reason: .invalidState
        )
        expectRejection(
            .sell(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: state,
            catalog: fixture.catalog,
            reason: .invalidState
        )
    }

    @Test
    func inconsistentSelectedCommodityIdentifierRejectsBuyAndSellWithoutMutation() {
        let fixture = Fixture()
        var catalog = fixture.catalog
        catalog.commodities[fixture.water]?.id = CommodityID(rawValue: "commodity.mismatched")

        expectRejection(
            fixture.buyWater,
            from: fixture.state,
            catalog: catalog,
            reason: .invalidState
        )
        expectRejection(
            .sell(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: fixture.state,
            catalog: catalog,
            reason: .invalidState
        )
    }

    @Test
    func inconsistentExistingCargoDefinitionIdentifierIsRejectedWithoutMutation() {
        let fixture = Fixture()
        var catalog = fixture.catalog
        catalog.commodities[fixture.water]?.id = fixture.food

        expectRejection(
            .buy(
                commodity: fixture.food,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: fixture.state,
            catalog: catalog,
            reason: .invalidState
        )
    }

    @Test
    func insufficientMarketStockIsRejectedWithoutMutation() {
        let fixture = Fixture()
        expectRejection(
            .buy(
                commodity: fixture.water,
                quantity: 21,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: fixture.state,
            catalog: fixture.catalog,
            reason: .insufficientStock
        )
    }

    @Test
    func insufficientCreditsIsRejectedWithoutMutation() {
        let fixture = Fixture()
        var state = fixture.state
        state.player.credits = 24

        expectRejection(
            .buy(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: state,
            catalog: fixture.catalog,
            reason: .insufficientCredits
        )
    }

    @Test
    func insufficientCargoIsRejectedWithoutMutation() {
        let fixture = Fixture()
        expectRejection(
            .sell(
                commodity: fixture.water,
                quantity: 3,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: fixture.state,
            catalog: fixture.catalog,
            reason: .insufficientCargo
        )
    }

    @Test
    func cargoCapacityUsesPerItemSizeAndAcceptsExactBoundary() {
        let fixture = Fixture()
        var state = fixture.state
        state.player.credits = 126
        state.player.ownedShips[fixture.ship]?.lots = []
        state.player.ownedShips[fixture.ship]?.cargoCapacity = 9

        let exact = handler.transition(
            for: .buy(
                commodity: fixture.food,
                quantity: 3,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: state,
            catalog: fixture.catalog
        )

        #expect(exact.result == .accepted(.bought(
            commodity: fixture.food,
            quantity: 3,
            totalCredits: 126
        )))
        #expect(exact.state.player.credits == 0)
        #expect(exact.state.player.ownedShips[fixture.ship]?.cargo[fixture.food] == 3)

        var fullHoldState = exact.state
        fullHoldState.player.credits = 100
        expectRejection(
            .buy(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: fullHoldState,
            catalog: fixture.catalog,
            reason: .cargoFull
        )
    }

    @Test
    func exactCreditBoundaryIsAccepted() {
        let fixture = Fixture()
        var state = fixture.state
        state.player.credits = 52

        let transition = handler.transition(
            for: .buy(
                commodity: fixture.water,
                quantity: 2,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: state,
            catalog: fixture.catalog
        )

        #expect(transition.result.wasAccepted)
        #expect(transition.state.player.credits == 0)
    }

    @Test
    func repeatedTradesConserveCommodityAndChargeSpread() {
        let fixture = Fixture()
        let original = fixture.state
        var state = original

        for _ in 0..<20 {
            let beforeQuantity = totalQuantity(
                of: fixture.water,
                in: state,
                station: fixture.station,
                ship: fixture.ship
            )
            let bought = handler.transition(
                for: .buy(
                    commodity: fixture.water,
                    quantity: 1,
                    station: fixture.station,
                    ship: fixture.ship
                ),
                from: state,
                catalog: fixture.catalog
            )
            #expect(bought.result.wasAccepted)
            #expect(totalQuantity(
                of: fixture.water,
                in: bought.state,
                station: fixture.station,
                ship: fixture.ship
            ) == beforeQuantity)

            let sold = handler.transition(
                for: .sell(
                    commodity: fixture.water,
                    quantity: 1,
                    station: fixture.station,
                    ship: fixture.ship
                ),
                from: bought.state,
                catalog: fixture.catalog
            )
            #expect(sold.result.wasAccepted)
            #expect(totalQuantity(
                of: fixture.water,
                in: sold.state,
                station: fixture.station,
                ship: fixture.ship
            ) == beforeQuantity)
            state = sold.state
        }

        #expect(state.markets == original.markets)
        #expect(state.player.ownedShips[fixture.ship]?.cargo == original.player.ownedShips[fixture.ship]?.cargo)
        #expect(state.player.credits == original.player.credits - 40)
        #expect(state.ledger.cash.change == -40)
    }

    @Test
    func extremeCommandOverflowIsRejectedAsInvalidQuantity() {
        let fixture = Fixture()
        var state = fixture.state
        state.player.credits = .max
        state.player.ownedShips[fixture.ship]?.lots = []
        state.player.ownedShips[fixture.ship]?.cargoCapacity = .max
        state.markets[fixture.station]?.listings[fixture.water] = MarketListing(stock: .max)

        expectRejection(
            .buy(
                commodity: fixture.water,
                quantity: .max,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: state,
            catalog: fixture.catalog,
            reason: .invalidQuantity
        )
    }

    @Test
    func malformedNegativeValuesAreRejectedAsInvalidState() {
        let fixture = Fixture()

        var negativeCredits = fixture.state
        negativeCredits.player.credits = -1
        expectRejection(
            fixture.buyWater,
            from: negativeCredits,
            catalog: fixture.catalog,
            reason: .invalidState
        )

        var negativeStock = fixture.state
        negativeStock.markets[fixture.station]?.listings[fixture.water]?.stockMilli = -1
        expectRejection(
            fixture.buyWater,
            from: negativeStock,
            catalog: fixture.catalog,
            reason: .invalidState
        )

        var negativeCargo = fixture.state
        negativeCargo.player.ownedShips[fixture.ship]?.lots[0].quantity = -1
        expectRejection(
            fixture.buyWater,
            from: negativeCargo,
            catalog: fixture.catalog,
            reason: .invalidState
        )

        var negativeCapacity = fixture.state
        negativeCapacity.player.ownedShips[fixture.ship]?.cargoCapacity = -1
        expectRejection(
            fixture.buyWater,
            from: negativeCapacity,
            catalog: fixture.catalog,
            reason: .invalidState
        )
    }

    @Test
    func malformedCargoDefinitionAndImpossibleCapacityAreRejected() {
        let fixture = Fixture()

        var zeroSizeCatalog = fixture.catalog
        zeroSizeCatalog.commodities[fixture.water]?.cargoUnitsPerItem = 0
        expectRejection(
            fixture.buyWater,
            from: fixture.state,
            catalog: zeroSizeCatalog,
            reason: .invalidState
        )

        var overCapacityState = fixture.state
        overCapacityState.player.ownedShips[fixture.ship]?.cargoCapacity = 3
        expectRejection(
            fixture.buyWater,
            from: overCapacityState,
            catalog: fixture.catalog,
            reason: .invalidState
        )
    }

    @Test
    func malformedExistingCargoArithmeticCannotTrap() {
        let fixture = Fixture()
        var state = fixture.state
        state.player.ownedShips[fixture.ship]?.lots[0].quantity = .max
        state.player.ownedShips[fixture.ship]?.cargoCapacity = .max

        expectRejection(
            fixture.buyWater,
            from: state,
            catalog: fixture.catalog,
            reason: .invalidState
        )
    }

    @Test
    func sellResultOverflowCannotPartiallyMutateState() {
        let fixture = Fixture()

        var creditsOverflow = fixture.state
        creditsOverflow.player.credits = .max
        expectRejection(
            .sell(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: creditsOverflow,
            catalog: fixture.catalog,
            reason: .invalidState
        )

        var stockOverflow = fixture.state
        stockOverflow.player.credits = 0
        stockOverflow.markets[fixture.station]?.listings[fixture.water]?.stockMilli = .max
        expectRejection(
            .sell(
                commodity: fixture.water,
                quantity: 1,
                station: fixture.station,
                ship: fixture.ship
            ),
            from: stockOverflow,
            catalog: fixture.catalog,
            reason: .invalidState
        )
    }

    @Test
    func explicitTimeBehaviorMatchesFoundationHandler() {
        let fixture = Fixture()
        let requested = GameTime(elapsedSeconds: fixture.state.currentTime.elapsedSeconds + 100)

        let production = handler.transition(
            for: .advanceTime(to: requested),
            from: fixture.state,
            catalog: fixture.catalog
        )
        let foundation = FoundationCommandHandler().transition(
            for: .advanceTime(to: requested),
            from: fixture.state,
            catalog: fixture.catalog
        )

        #expect(production == foundation)
    }

    private func expectRejection(
        _ command: GameCommand,
        from state: GameState,
        catalog: GameCatalog,
        reason: CommandRejectionReason,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let transition = handler.transition(for: command, from: state, catalog: catalog)
        #expect(transition.state == state, sourceLocation: sourceLocation)

        guard case .rejected(let rejection) = transition.result else {
            Issue.record("Expected command rejection, got \(transition.result)", sourceLocation: sourceLocation)
            return
        }
        #expect(rejection.reason == reason, sourceLocation: sourceLocation)
    }

    private func totalQuantity(
        of commodity: CommodityID,
        in state: GameState,
        station: StationID,
        ship: ShipID
    ) -> Int {
        (state.player.ownedShips[ship]?.cargo[commodity, default: 0] ?? 0)
            + (state.markets[station]?.listings[commodity]?.stock ?? 0)
    }
}

private struct Fixture {
    let station = StationID(rawValue: "station.ceres")
    let ship = ShipID(rawValue: "ship.cicada")
    let water = CommodityID(rawValue: "commodity.water")
    let food = CommodityID(rawValue: "commodity.food")
    let hull = ShipHullID(rawValue: "hull.cicada")

    var catalog: GameCatalog {
        GameCatalog(
            commodities: [
                water: CommodityDefinition(id: water, displayName: "Water", cargoUnitsPerItem: 2),
                food: CommodityDefinition(id: food, displayName: "Food", cargoUnitsPerItem: 3),
            ],
            hulls: [hull: ShipHullDefinition(id: hull, displayName: "Cicada")],
            bodies: [:],
            stations: [station: StationDefinition(
                id: station, displayName: "Ceres", body: CelestialBodyID(rawValue: "body.ceres"),
                marketRules: [
                    water: MarketRule(basePrice: 25, targetStock: 20, storageCapacity: 40,
                                      productionMilliPerDay: 0, consumptionMilliPerDay: 0, sensitivityPermille: 0),
                    food: MarketRule(basePrice: 40, targetStock: 20, storageCapacity: 40,
                                     productionMilliPerDay: 0, consumptionMilliPerDay: 0, sensitivityPermille: 0),
                ],
                services: StationServiceDefinition(propellantUnitPrice: 10)
            )],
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
            fuelCapacity: 10,
            condition: 100,
            installedModules: []
        )
        let market = MarketState(
            station: station,
            listings: [
                water: MarketListing(stock: 20),
                food: MarketListing(stock: 10),
            ],
            lastUpdatedAt: .zero
        )

        return GameState(
            currentTime: GameTime(elapsedSeconds: 500),
            player: PlayerState(
                credits: 1_000,
                ownedShips: [ship: shipState],
                activeShip: ship,
                currentStation: station
            ),
            markets: [station: market],
            activeJourney: nil
        )
    }

    var buyWater: GameCommand {
        .buy(commodity: water, quantity: 1, station: station, ship: ship)
    }
}
