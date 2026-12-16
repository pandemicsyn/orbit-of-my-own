import Foundation
import GameContent
@testable import GameCore
import Testing

struct LicenseTests {
    @Test func aWindfallStillRequiresExperienceAndSpecialistTraining() throws {
        let career = try OrderTestRun()
        var state = career.state
        let catalog = career.catalog
        let station = try #require(state.player.currentStation)
        let ore = ShipHullID(rawValue: "hull.massif")
        let heavy = ShipHullID(rawValue: "hull.gantry")
        let jumper = try #require(catalog.hulls[ShipHullID(rawValue: "hull.manta")])
        let medium = try #require(catalog.hulls[ShipHullID(rawValue: "hull.caravel")])
        let mass = try #require(catalog.hulls[ore])
        state.player.credits = mass.price
        for _ in 0..<40 { try state.ledger.recordOtherPaidTrip() }
        #expect(state.rating(for: medium, in: catalog).qualified)
        let cabins = state.rating(for: jumper, in: catalog)
        #expect(cabins.tripsRemaining == 0 && cabins.trainingRemaining == 3 && !cabins.qualified)
        let unlicensed = try state.purchaseQuote(for: heavy, catalog: catalog)
        #expect(unlicensed.affordable && unlicensed.paidTripsRemaining == 60)
        #expect(throws: CommandRejection.self) { try state.purchase(unlicensed, catalog: catalog) }
        for _ in 40..<200 { try state.ledger.recordOtherPaidTrip() }
        let available = try state.purchaseQuote(for: heavy, catalog: catalog)
        #expect(available.canPurchase && available.rating.qualified)
        let factory = try state.purchaseQuote(for: ore, catalog: catalog)
        let used = try #require(state.usedShips(at: station, catalog: catalog).first { $0.ship.hull == ore })
        let resale = try state.purchaseQuote(listing: used.id, catalog: catalog)
        for quote in [factory, resale] {
            #expect(quote.affordable && quote.paidTripsRemaining == 0 && !quote.canPurchase)
            #expect(quote.rating.specialty == .bulkOre && quote.rating.trainingRemaining == 3)
            let before = state
            #expect(throws: CommandRejection.self) { try state.purchase(quote, catalog: catalog) }
            #expect(before == state)
        }
        #expect(mass.endorsement == .bulkOre)
    }

    @Test func aLegacyTradeInCanLeaveTheLotWithoutLosingItsEndorsement() throws {
        var game = try OrderTestRun()
        let massif = try #require(game.catalog.hulls[.init(rawValue: "hull.massif")])
        let legacy = massif.stockShip(id: .init(rawValue: "ship.player.88"), serial: 88)
        let port = try #require(game.state.player.currentStation)
        var exchange = ShipExchange()
        exchange.accept(legacy, at: port, time: game.now, owner: "Retired", allowance: 300_000, fitted: false)
        game.state.shipExchange = exchange
        game.state.captain?.models = nil
        let wallet = game.state.player.credits
        game.state.ledger.cash.shipsBought = 1_000
        game.state.player.credits = wallet - 1_000
        #expect(game.state.collectedModels(in: game.catalog).contains(massif.id))
        try game.send(.saveFor(massif.id))
        game.state.shipExchange = nil
        #expect(game.state.rating(for: massif, in: game.catalog).qualified)
        #expect(game.state.collectedModels(in: game.catalog).contains(massif.id))
        #expect(try game.sleep(0).state == game.state)
    }

    @Test func anUnknownTargetAndInvalidModelHistoryAreBlocked() throws {
        let game = try OrderTestRun()
        let model = ShipHullID(rawValue: "hull.unknown-design")
        game.reject(.saveFor(model))
        var damaged = game.state
        damaged.captain?.models = .value(ModelBook(collected: [model]))
        #expect(throws: CommandRejection.self) { try damaged.checkCaptain(catalog: game.catalog) }
        damaged = game.state
        damaged.captain?.models?.wrappedValue.target = game.shipHull
        #expect(throws: CommandRejection.self) { try damaged.checkCaptain(catalog: game.catalog) }
    }
}

private extension OrderTestRun {
    var shipHull: ShipHullID { state.player.boardedShip!.hull }
}
