import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let works = StationID(rawValue: "station.vesta-quiet-works")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let arcadia = StationID(rawValue: "station.mars-arcadia-exchange")
private let iron = CommodityID(rawValue: "commodity.ore")
private let water = CommodityID(rawValue: "commodity.water")
private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

struct VestaTests {
    @Test func aSixPortSaveOpensOnlyTheNewMarketsBeforeTheIntercept() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        let expected = try game.sleep()
        var legacy = game
        // Reconstruct the six-port inventory before any expansion shipped.
        for expansion in game.catalog.expansions.reversed() {
            for port in expansion.ports { legacy.state.markets[port] = nil }
            for port in legacy.state.markets.keys {
                for good in expansion.goods { legacy.state.markets[port]?.listings[good] = nil }
            }
        }
        #expect(legacy.state.markets.count == 6)
        #expect(legacy.state.markets.values.allSatisfy { $0.listings.count == 6 })
        #expect(throws: OfflineReconciliationError.self) { try legacy.sleep() }
        legacy.state.networkRevision = nil
        let loaded = try legacy.sleep(0)
        #expect(loaded.state == game.state)
        #expect(loaded.state.activeJourney == flight)
        let arrived = try legacy.sleep()
        #expect(arrived.state == expected.state)
        #expect(arrived.events == expected.events)
        #expect(arrived.state.ledger.voyages.count == 1)
        legacy.state.markets[ceres]?.listings[water] = nil
        #expect(throws: OfflineReconciliationError.self) { try legacy.sleep() }
    }

    @Test func theMillUsesRealIronAndRespectsFullStoresAndInboundReservations() throws {
        let game = try OrderTestRun()
        let catalog = game.catalog
        var mill = try #require(game.state.markets[works])
        let tomorrow = game.now.addingDays(1)
        let flow = try #require(game.state.production(at: works, catalog: catalog))
        #expect(flow.inputMilli == 500 && flow.outputMilli == 125)
        let ordinary = try mill.advanced(to: tomorrow, catalog: catalog)
        var idle = catalog
        idle.workshops = []
        let without = try mill.advanced(to: tomorrow, catalog: idle)
        #expect(ordinary.listings[iron]!.stockMilli == without.listings[iron]!.stockMilli - 500)
        #expect(ordinary.listings[.bearings]!.stockMilli == without.listings[.bearings]!.stockMilli + 125)
        let lane = FreightLane("Return load", id: "return-load", from: ceres, to: works, cargo: .bearings,
                               quantity: 5, payment: 800, days: 150, earlyDays: 85, earlyBonus: 50,
                               priorityDays: 50, priorityBonus: 100)
        let reserved = try #require(FreightOffer(lane: lane, time: game.now))
        mill.listings[.bearings] = .init(stock: 180)
        let limited = try mill.advanced(to: tomorrow, catalog: catalog, reservation: WarehouseHolds(reserved))
        #expect(limited.listings[iron] == without.listings[iron])
        mill.listings[.bearings] = .init(stock: 0)
        mill.listings[iron] = .init(stock: 0)
        // Independent carriers can bring ore, but never before that shift has finished.
        #expect(try mill.advanced(to: tomorrow, catalog: catalog) == mill.advanced(to: tomorrow, catalog: idle))
    }

    @Test func everyOpeningShipCanTradeAtVestaAndPayForTheFlightBack() throws {
        for origin in CaptainOrigin.allCases {
            var game = try OrderTestRun(origin: origin)
            let leg = try #require(FreightDesk(state: game.state, catalog: game.catalog, planner: planner,
                                               windows: false, destinations: [works])
                .jobs.first { $0.offer.lane.id == "quiet.coolant" }?.best)
            #expect(leg.forecast.net > 0 && leg.affordable)
            try game.send(.schedule(.route([ScheduledLeg(plan: leg)]), ship: game.ship))
            try game.send(.advanceTime(to: #require(game.state.activeJourney?.arrivesAt)))
            #expect(game.state.player.currentStation == works)
            let choices = FreightDesk(state: game.state, catalog: game.catalog, planner: planner,
                                      windows: false, destinations: [ceres])
            let home = try #require(choices.jobs.compactMap(\.best).first { $0.forecast.net > 0 && $0.affordable })
            try game.send(.schedule(.route([ScheduledLeg(plan: home)]), ship: game.ship))
            #expect(game.state.isPaused)
            try game.send(.setPaused(false))
            try #require(game.state.activeJourney != nil)
            let back = try game.sleep()
            #expect(back.state.player.currentStation == ceres)
            #expect(back.state.ledger.voyages.count == 2)
            #expect(back.state.ledger.voyages.allSatisfy { $0.realizedNet > 0 })
        }
    }

    @Test func noPassengerLeadsTwoPartiesAtTheSameGate() throws {
        var run = try OrderTestRun()
        for port in run.catalog.stations.keys {
            run.state.player.currentStation = port
            for day in 0..<24 {
                run.state.currentTime = GameTime(elapsedSeconds: Int64(day) * 86_400)
                let offers = run.state.passengerOffers(catalog: run.catalog)
                let leads = offers.flatMap(\.parties).map(\.lead.id)
                #expect(!leads.isEmpty && Set(leads).count == leads.count)
                if [ceres, arcadia].contains(port) { #expect(offers.contains { $0.id == works }) }
                if port == works { #expect(Set(offers.map(\.id)) == [ceres, arcadia]) }
            }
        }
    }
}
