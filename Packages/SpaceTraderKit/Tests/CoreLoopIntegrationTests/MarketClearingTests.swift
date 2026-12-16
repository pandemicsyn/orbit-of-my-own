import GameContent
import GameCore
import OrbitalMechanics
import Testing

struct MarketClearingTests {
    private let scenario = GameContent.coreLoop
    private let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())

    @Test
    func everyQuantityInBothDirectionsMatchesSinglesAndLosesOnReversal() throws {
        let state = scenario.initialState
        var listings = 0
        for (port, market) in state.markets {
            for item in market.listings.keys {
                listings += 1
                let initial = try state.pricing(at: port, for: item, catalog: scenario.catalog)
                for side in [OrderSide.buy, .sell] {
                    let reverse: OrderSide = side == .buy ? .sell : .buy
                    let limit = side == .buy ? initial.listing.stock : initial.warehouseRoom
                    var book = initial
                    var singles = 0
                    for count in 1...limit {
                        singles += try book.order(side, commodity: item, quantity: 1).total
                        let batch = try initial.order(side, commodity: item, quantity: count)
                        #expect(batch.total == singles)
                        book = try MarketPricing(rule: initial.rule, listing: MarketListing(stock: batch.stockAfter))
                        let undo = try book.order(reverse, commodity: item, quantity: count)
                        #expect(undo.stockAfter == initial.listing.stock)
                        #expect(side == .buy ? undo.total < batch.total : undo.total > batch.total)
                    }
                    #expect(throws: CommandRejection.self) {
                        try initial.order(side, commodity: item, quantity: limit + 1)
                    }
                }
            }
        }
        #expect(listings == scenario.catalog.stations.count * scenario.catalog.commodities.count)
    }

    @Test
    func previewsRejectTheSameCombinedCostOverflowAsCommands() throws {
        var state = scenario.initialState
        let ship = try #require(state.player.activeShip)
        let port = try #require(state.player.currentStation)
        let water = CommodityID(rawValue: "commodity.water")
        state.player.ownedShips[ship]?.lots = [CargoLot(commodity: water, quantity: 1, unitCost: .max)]
        #expect(throws: CommandRejection.self) {
            try state.orderQuote(.buy, commodity: water, quantity: 1, station: port, ship: ship, catalog: scenario.catalog)
        }
        #expect(state.maximumOrder(.buy, for: water, catalog: scenario.catalog) == 0)
        let order = GameCommand.buy(commodity: water, quantity: 1, station: port, ship: ship)
        let result = handler.transition(for: order, from: state, catalog: scenario.catalog)
        #expect(!result.result.wasAccepted)
        #expect(result.state == state)
        #expect(result.events.isEmpty)
    }

    @Test
    func fractionalRoomAndOverflowCannotPartiallyClear() throws {
        var state = scenario.initialState
        var catalog = scenario.catalog
        let port = try #require(state.player.currentStation)
        let water = CommodityID(rawValue: "commodity.water")
        let ship = try #require(state.player.activeShip)
        let limit = try #require(catalog.stations[port]?.marketRules[water]?.storageCapacity)
        state.markets[port]?.listings[water]?.stockMilli = limit * 1_000 - 999
        let tooFull = handler.transition(for: .sell(commodity: water, quantity: 1, station: port, ship: ship), from: state, catalog: catalog)
        #expect(tooFull.state == state)
        guard case .rejected(let reason) = tooFull.result else {
            Issue.record("Sold into a fraction of a slot")
            return
        }
        #expect(reason.reason == .warehouseFull)
        state.player.credits = .max
        catalog.stations[port]?.marketRules[water]?.basePrice = .max
        let huge = handler.transition(for: .buy(commodity: water, quantity: 2, station: port, ship: ship), from: state, catalog: catalog)
        #expect(huge.state == state)
        #expect(!huge.result.wasAccepted)
        let invalid = handler.transition(for: .buy(commodity: water, quantity: .max, station: port, ship: ship), from: state, catalog: catalog)
        #expect(invalid.state == state)
        #expect(!invalid.result.wasAccepted)
    }

    @Test
    func absoluteMidnightsAndBoardRefreshAreIndependentOfTickSize() throws {
        let initial = scenario.initialState
        var pieces = initial
        let start = initial.currentTime.elapsedSeconds
        let day = CoreLoopCommandHandler.gameDaySeconds
        for delta in [1, day - 1, day, day * 89, day * 90 + 30, day * 397, day * 3_611 + 11, day * 5_000] {
            let target = GameTime(elapsedSeconds: start + delta)
            let partial = handler.transition(for: .advanceTime(to: target), from: pieces, catalog: scenario.catalog)
            let whole = handler.transition(for: .advanceTime(to: target), from: initial, catalog: scenario.catalog)
            #expect(partial.result.wasAccepted)
            #expect(partial.state == whole.state)
            pieces = partial.state
            if delta < day {
                for (port, market) in pieces.markets { #expect(market.listings == initial.markets[port]?.listings) }
            }
        }
        var exhausted: [String] = []
        for (port, market) in pieces.markets {
            for (good, listing) in market.listings {
                let rule = try #require(scenario.catalog.stations[port]?.marketRules[good])
                #expect(listing.stock < rule.storageCapacity)
                if listing.stock == 0 { exhausted.append(port.rawValue + "/" + good.rawValue) }
            }
        }
        // These four factories use an input faster than outside freight
        // replaces it. All other listings should retain a whole unit.
        #expect(exhausted.sorted() == [
            "station.callisto-freeport/commodity.methane", "station.mars-arcadia-exchange/commodity.silicon",
            "station.neptune-far-sound/commodity.film", "station.titan-stillwater/commodity.helium"
        ])
        let distant = handler.transition(for: .advanceTime(to: GameTime(elapsedSeconds: .max)), from: pieces, catalog: scenario.catalog)
        #expect(distant.result.wasAccepted)
        #expect(distant.state.currentTime.elapsedSeconds == Int64.max)
    }
}
