import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import Testing

private let day = CoreLoopCommandHandler.gameDaySeconds
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let water = CommodityID(rawValue: "commodity.water")
private let ore = CommodityID(rawValue: "commodity.ore")
private let machine = CommodityID(rawValue: "commodity.machinery")

struct RouteResponseTests {
    @Test func retryDoesNotSpendUntilTheApprovedDateAndSurvivesReload() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 3)
        leg.response = .flexible(days: 5)
        leg.maximumSpend = 600
        leg.purchases[0].unitCeiling = 20
        let original = game.catalog
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let player = game.state.player
        game.catalog.stations[ceres]?.marketRules[water]?.basePrice = 50
        try game.send(.advanceTime(to: leg.departure.addingDays(2)))
        #expect(game.state.player == player)
        #expect(game.state.orders.active?.retryDeparture == leg.departure.addingDays(3))
        #expect(game.state.orders.entries.map(\.kind) == [.waiting, .approved])
        game.catalog = original
        try game.coldLoad()
        var live = game
        try live.send(.advanceTime(to: game.now.addingDays(500)))
        try game.coldLoad(seconds: 28_800)
        #expect(live.state == game.state)
        #expect(game.state.ledger.completedJobs == 1)
        #expect(game.state.ledger.latest?.journey.departedAt == leg.departure.addingDays(3))
        #expect(game.state.orders.entries.map(\.kind) == [.arrived, .departed, .waiting, .approved])
    }

    @Test func suspendedOrdersReturnToRealTimeAndNeverResumeByThemselves() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 1)
        leg.purchases[0].unitCeiling = 1
        leg.response = .flexible(days: 31)
        game.reject(.schedule(.route([leg]), ship: game.ship))
        leg.response = .flexible(days: 4)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let initial = game.state
        let elapsed = 25 * day
        try game.coldLoad(seconds: elapsed)
        #expect(game.state.orders.lastReport?.last.date == leg.departure.addingDays(4))
        #expect(!game.state.schedule.accelerated && !game.state.isPaused)
        #expect(game.now.elapsedSeconds == initial.currentTime.elapsedSeconds + 5 * day + elapsed - 5)
        #expect(game.state.player == initial.player)
        #expect(game.state.orders.revision?.leg?.departure == leg.departure.addingDays(4))
        let before = game.state
        try game.coldLoad(seconds: 1_234)
        #expect(game.now.elapsedSeconds == before.currentTime.elapsedSeconds + 1_234)
        #expect(game.state.orders.revision == before.orders.revision)
        try game.send(.setPaused(true))
        let paused = game.state
        try game.coldLoad(seconds: 7 * day)
        #expect(game.state == paused)
    }

    @Test func aWaitingSalePaysSignedFreightExactlyOnce() throws {
        var game = try OrderTestRun(sellSpare: false)
        var leg = try game.first()
        // A job plan keeps its spare goods; this order names the units it sells.
        leg.spareCargo = nil
        leg.minimumSpotProceeds = 0
        let quote = try game.projected(leg)
        leg.spareCargo = .selling(quote.receipt.manifest.plannedSale)
        leg.minimumSpotProceeds = quote.spotProceeds
        leg.response = .flexible(days: 5)
        let initial = game.state.player.credits
        let catalog = game.catalog
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        game.catalog.stations[mars]?.marketRules[machine]?.basePrice = 1
        try game.send(.advanceTime(to: flight.arrivesAt.addingDays(2)))
        let waiting = game.state
        #expect(waiting.orders.active?.retrySale == flight.arrivesAt.addingDays(3))
        #expect(waiting.ledger.completedJobs == 1)
        #expect(waiting.player.boardedShip?.cargo[machine] == 1)
        var expired = game
        try expired.send(.advanceTime(to: flight.arrivesAt.addingDays(10)))
        #expect(expired.now == flight.arrivesAt.addingDays(5))
        #expect(expired.state.player == waiting.player)
        #expect(expired.state.orders.lastReport?.legs == 1)
        #expect(expired.state.orders.revision == nil && !expired.state.isPaused)
        game.catalog = catalog
        try game.coldLoad(seconds: 600)
        #expect(game.state.orders.latest?.kind == .arrived)
        #expect(game.state.ledger.completedJobs == 1)
        #expect(game.state.orders.lastReport?.cashChange == game.state.player.credits - initial)
        #expect(game.state.player.boardedShip?.cargo.isEmpty == true)
    }

    @Test func onlyApprovedDiversionCanDepartAndItsOwnFloorIsEnforced() throws {
        var game = try OrderTestRun()
        try game.send(.sell(commodity: water, quantity: 2, station: ceres, ship: game.ship))
        var leg = try game.first(wait: 2)
        leg.maximumSpend = 800
        leg.purchases[0].unitCeiling = 1
        var load = AlternateLoad(destination: mars, purchase: .init(item: ore, quantity: 20, unitCeiling: 50),
                                 minimumProceeds: 50, minimumNet: 50)
        leg.response = .adaptive(load)
        let approved = try #require(leg.alternative)
        let quote = try game.projected(approved)
        #expect(quote.net > 50)
        var failed = game
        load.minimumNet = quote.net + 1
        var restrictive = leg
        restrictive.response = .adaptive(load)
        try failed.send(.schedule(.route([restrictive]), ship: failed.ship))
        try failed.send(.advanceTime(to: leg.departure))
        #expect(failed.state.player == game.state.player)
        #expect(failed.state.orders.latest?.kind == .stopped)
        #expect(failed.state.orders.latest?.message.contains("Alternate net") == true)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure))
        #expect(game.state.activeJourney == quote.flight)
        #expect(game.state.orders.active?.usedAlternate == true)
        #expect(game.state.orders.entries.first?.message.contains("approved alternate") == true)
        try game.coldLoad()
        var weak = game
        weak.catalog.stations[mars]?.marketRules[ore]?.basePrice = 4
        try weak.send(.advanceTime(to: quote.flight.arrivesAt))
        #expect(weak.state.player.boardedShip?.cargo == [ore: 20])
        #expect(weak.state.orders.lastReport?.last.kind == .stopped)
        try game.coldLoad(seconds: 3_600)
        #expect(game.state.ledger.latest?.realizedNet == quote.net)
        #expect(game.state.player == quote.arrival.player)
        #expect(game.state.ledger.completedJobs == 0)
    }

    @Test func extraCargoAndUnapprovedConnectionsPreventAdaptiveAuthority() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 1)
        let backup = AlternateLoad(destination: .init(rawValue: "station.earth-luna-gateway"),
                                   purchase: .init(item: ore, quantity: 8, unitCeiling: 40),
                                   minimumProceeds: 1, minimumNet: 1)
        leg.response = .adaptive(backup)
        game.reject(.schedule(.route([leg]), ship: game.ship))
        try game.send(.sell(commodity: water, quantity: 2, station: ceres, ship: game.ship))
        leg = try game.first(wait: 1)
        leg.response = .adaptive(backup)
        let departure = leg.departure.addingDays(300)
        let next = ScheduledLeg(origin: mars, destination: ceres, burn: .economy,
                                departure: departure, latestDeparture: departure, maximumSpend: 500)
        game.reject(.schedule(.route([leg, next]), ship: game.ship))
    }
}
