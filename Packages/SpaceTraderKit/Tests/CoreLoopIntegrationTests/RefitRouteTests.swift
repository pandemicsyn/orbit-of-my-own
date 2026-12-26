import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

struct RefitRouteTests {
    private func compare(_ game: Yard, _ proposed: ShipState) -> RefitRoute {
        game.state.refitRoute(from: mars, to: ceres, loading: machinery, burn: .economy,
                              before: game.ship, after: proposed, catalog: game.catalog, planner: planner)
    }

    @Test func workshopCashAndLoadedForecastAgree() throws {
        var game = Yard(at: mars)
        game.state.ledger.completedJobs = 2
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let quote = try game.state.outfitQuote(.init(system: .relay, utility: .freightRack),
                                               for: game.ship.id, catalog: game.catalog)
        let route = compare(game, quote.refitted)
        let pair = try #require(route.matched)
        #expect(route.current?.quantity != route.proposed?.quantity)
        #expect(pair.current.quantity == pair.proposed.quantity)
        #expect(pair.current.full.departureElapsedSeconds == pair.proposed.full.departureElapsedSeconds)
        #expect(pair.current.full.burnProfile == .economy)
        #expect(pair.proposed.full.burnProfile == .economy)
        #expect(pair.currentFuelCost == pair.current.forecast?.manifest.fuelValue)
        #expect(pair.proposedFuelCost == pair.proposed.forecast?.manifest.fuelValue)
        let saving = try #require(pair.savings)
        let flights = try #require(pair.flights)
        #expect(saving > 0 && (flights - 1) * saving < quote.cost && flights * saving >= quote.cost)
        let cash = game.state.player.credits
        try game.send(.install(quote))
        #expect(pair.installation == cash - game.state.player.credits)
    }

    @Test func thinMarketAndLockerDoNotInventReturns() throws {
        var game = Yard(at: mars)
        game.state.markets[mars]?.listings[machinery]?.stockMilli = 2_500
        let frame = try game.part(.stacker)
        let pair = try #require(compare(game, frame.refitted).matched)
        #expect(pair.current.quantity == 2 && pair.proposed.quantity == 2)
        #expect(pair.savings == 0 && pair.flights == nil)
        try game.state.player.storeSystem(.relay, at: mars)
        game.state.player.ownedShips[game.ship.id]?.record.prepare(.system)
        let free = try game.part(.relay)
        let locker = try #require(compare(game, free.refitted).matched)
        #expect(locker.installation == 0 && locker.flights == nil)
        game.state.markets[mars]?.listings[machinery]?.stockMilli = 0
        #expect(compare(game, free.refitted).matched == nil)
    }

    @Test func otherShipCannotBorrowTheQuote() throws {
        let game = Yard(at: mars)
        var other = try game.part(.relay).refitted
        other.id = .init(rawValue: "other")
        let pair = try #require(compare(game, other).matched)
        #expect(pair.installation == nil && pair.flights == nil)
    }

    @Test func ceilingWithoutOverflow() {
        #expect(RefitRoute.breakEven(cost: .max, saving: 1) == Int.max)
        #expect(RefitRoute.breakEven(cost: .max, saving: .max) == 1)
        #expect(RefitRoute.breakEven(cost: 10, saving: 3) == 4)
        #expect(RefitRoute.breakEven(cost: 10, saving: 0) == nil)
        #expect(RefitRoute.breakEven(cost: 10, saving: -1) == nil)
        #expect(RefitRoute.breakEven(cost: 0, saving: 3) == nil)
    }
}

private struct RangeLimit: TransferQuoting {
    func quote(for request: TransferRequest) -> TransferQuote {
        var quote = DeterministicTransferCalculator().quote(for: request)
        quote.feasibility = .exceedsTankCapacity
        return quote
    }
}

extension RefitRouteTests {
    @Test func crossingOutsideTankGetsNoPayback() throws {
        let game = Yard(at: mars)
        let route = game.state.refitRoute(from: mars, to: ceres, loading: machinery, burn: .economy,
                                          before: game.ship, after: try game.part(.relay).refitted,
                                          catalog: game.catalog, planner: .init(transferQuoting: RangeLimit()))
        let pair = try #require(route.matched)
        #expect(pair.savings == nil && pair.secondsChange == nil && pair.flights == nil)
    }
}

extension RefitRouteTests {
    @Test func licensedHardwareAndPreparedMountUseTodaysCash() throws {
        var game = Yard(at: mars, hull: ShipHullID(rawValue: "hull.mule"))
        game.state.captain = try OrderTestRun(origin: .dockworker).state.captain
        let initial = try game.part(.relay)
        #expect(initial.builder.parts == ShipSystem.relay.spec.price * 4 / 5)
        #expect(compare(game, initial.refitted).matched?.installation == initial.cost)
        game.state.player.ownedShips[game.ship.id]?.record.prepare(.system)
        let prepared = try game.part(.relay)
        #expect(prepared.rigging == 0)
        #expect(compare(game, prepared.refitted).matched?.installation == initial.builder.parts)
    }
}

extension RefitRouteTests {
    @Test func freeRemovalStillCostsFuel() throws {
        var game = Yard(at: mars)
        try game.send(.install(try game.part(.relay)))
        let pair = try #require(compare(game, try game.part(nil).refitted).matched)
        #expect(pair.installation == 0)
        #expect(try #require(pair.savings) < 0)
        #expect(pair.flights == nil)
    }

    @Test func onlyAnAvailableConversionCanShowAPayingLoad() throws {
        var game = Yard(at: mars, hull: ShipHullID(rawValue: "hull.mule"))
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let fit = ShipPlanFit(system: .stacker, utility: .freightRack)
        let after = fit.applying(to: game.ship)
        func example(_ yard: Yard) -> DealerTrial? {
            yard.state.newlyAvailableWork(before: yard.ship, after: after, burn: .economy,
                                          catalog: yard.catalog, planner: planner)
        }
        #expect(example(game) == nil)
        game.state.ledger.completedJobs = 2
        let trial = try #require(example(game))
        let forecast = try #require(trial.forecast)
        let offer = try #require(forecast.manifest.contract)
        #expect(game.state.board.offers.contains(offer))
        #expect(!game.catalog.canHaul(offer.lane, on: game.ship))
        #expect(game.catalog.canHaul(offer.lane, on: after))
        #expect(trial.quantity == offer.quantity && forecast.net > 0)
        game.state.player.credits = 0
        #expect(example(game) == nil)
    }
}
