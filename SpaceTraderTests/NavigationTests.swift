import GameContent
import GameCore
import SwiftUI
import Testing
@testable import SpaceTrader

@MainActor
struct NavigationTests {
    private let ceres = StationID(rawValue: "station.ceres-mining-one")
    private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
    private let water = CommodityID(rawValue: "commodity.water")
    private let game = GameStore(scenario: GameContent.coreLoop, repository: nil,
                                 clock: SystemUnixWallClock(), gameSecondsPerRealSecond: 1)

    @Test func plannerPreservesTheCallingDeskAndSeparatesWindows() throws {
        let ship = try #require(game.state.player.activeShip)
        let first = GameNavigation(), second = GameNavigation()
        first.reconcile(NavigationContext(game))
        first.prepare(port: ceres, ship: ship, featured: water)
        first.tab = .jobs
        first.selectedJob = "current"
        let ticket = MarketTicket(item: water, side: .sell, count: 2, editing: true)
        first.ticket = ticket
        first.plan(.init(destination: mars))
        #expect(first.surface == .planner)
        #expect(second.surface == .port && second.tab == .market)
        #expect(game.tick()?.wasAccepted == true)
        #expect(!first.reconcile(NavigationContext(game)))
        first.back()
        first.prepare(port: ceres, ship: ship, featured: .init(rawValue: "commodity.ore"))
        #expect(first.ticket == ticket)
        #expect(first.tab == .jobs && first.selectedJob == "current")
        first.openBelt()
        first.plan(.init(destination: mars))
        first.back()
        #expect(first.surface == .belt)
        first.back()
        #expect(first.surface == .port)
    }

    @Test func plansHandOffBothMountsWithoutChargingAndDiscardWhenLeaving() throws {
        let navigation = GameNavigation()
        navigation.reconcile(NavigationContext(game))
        let ship = try #require(game.state.player.boardedShip)
        let original = game.state
        let fit = ShipPlanFit(system: .stacker, utility: .auxiliaryTank)
        navigation.tab = .ship
        navigation.outfit(ship.id, fit: fit, in: original)
        #expect(navigation.tab == .hangar && navigation.workshop == .refit)
        #expect(navigation.refitReturn == .ship)
        #expect(navigation.selectedShip == ship.id)
        #expect(navigation.proposal(for: ship) == fit)
        #expect(game.state == original)
        #expect(navigation.proposal(for: ship.configured(system: .relay)).system == .relay)
        navigation.leaveHarbor(.ship)
        #expect(navigation.proposal(for: ship) == ShipPlanFit(ship))
        #expect(navigation.selectedShip == nil && navigation.refitReturn == nil)
        navigation.outfit(.init(rawValue: "not-owned"), fit: fit, in: original)
        #expect(navigation.tab == .ship)
    }

    @Test func departureClearsTheOldDraftAndArrivalRoutesOnlyOnce() throws {
        let navigation = GameNavigation()
        navigation.reconcile(NavigationContext(game))
        let ship = try #require(game.state.player.boardedShip)
        navigation.outfit(ship.id, fit: .init(system: .stacker), in: game.state)
        #expect(game.send(.depart(destination: mars, burnProfile: .standard, ship: ship.id)).wasAccepted)
        #expect(navigation.reconcile(NavigationContext(game)))
        #expect(navigation.proposal(for: ship) == ShipPlanFit(ship))
        let flight = try #require(game.state.activeJourney)
        #expect(game.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        #expect(navigation.reconcile(NavigationContext(game)))
        #expect(navigation.tab == .ledger && navigation.surface == .port)
        navigation.tab = .market
        game.dismissArrivalSummary()
        #expect(!navigation.reconcile(NavigationContext(game)))
        #expect(navigation.tab == .market)
    }

    @Test func nestedChartsPreserveTheTicketAndNeverTrapTheCaptain() {
        let nav = GameNavigation()
        let order = MarketTicket(item: water, side: .buy, count: 4, editing: true, showBuyers: true)
        nav.ticket = order
        nav.plan(.init(destination: mars))
        let first = nav.planID
        #expect(nav.backDestination == "Buyers")
        nav.openBelt()
        #expect(nav.backDestination == "flight plan")
        nav.back()
        #expect(nav.planID == first && nav.surface == .planner)
        nav.openBelt()
        nav.plan(.init(destination: mars))
        #expect(nav.backDestination == "Main Belt" && nav.planID != first)
        nav.back()
        #expect(nav.surface == .belt && nav.backDestination == "Buyers")
        nav.back()
        #expect(nav.surface == .port && nav.ticket == order)
        nav.tab = .ledger
        nav.enterHarbor()
        #expect(nav.stationTab == .ledger)
        nav.harborDesk = .dealers
        nav.plan(.init(destination: mars))
        #expect(nav.backDestination == "Shipyard")
        nav.back()
        nav.leaveHarbor(nav.stationTab)
        #expect(nav.tab == .ledger && nav.path.isEmpty)
    }
}
