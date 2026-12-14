import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

struct FreightIdentityTests {
    @Test func sameTitleAndRouteStillSignTheSelectedLot() throws {
        var game = try OrderTestRun()
        let first = try #require(game.first().offer)
        let small = FreightLane(first.lane.name, id: "coolant.small", from: first.origin, to: first.destination,
                                cargo: first.commodity, quantity: 8, payment: 980, days: 718,
                                earlyDays: 608, earlyBonus: 130, priorityDays: 528, priorityBonus: 310)
        game.catalog.freightLanes.append(small)
        try game.catalog.validateFreight()
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let second = try #require(game.state.board.offers.first { $0.lane.id == small.id })
        #expect(first.id != second.id)
        try game.send(.buy(commodity: first.commodity, quantity: 8, station: first.origin, ship: game.ship))
        let before = try #require(game.state.player.boardedShip)
        #expect(before.cargo[first.commodity] == 10)
        try game.send(.signAndDepart(offer: second.id, burnProfile: .economy, ship: game.ship))
        #expect(game.state.activeJourney?.manifest.contract == second)
        let restored = try game.sleep().state
        #expect(restored.player.boardedShip?.cargo[first.commodity] == 2)
        #expect(restored.ledger.latest?.deliveryPayment == 980)
    }

    @Test func duplicateLaneIDsAreRejectedDuringAssemblyAndSelection() throws {
        var game = try OrderTestRun()
        let first = try #require(game.first().offer)
        game.catalog.freightLanes.append(first.lane)
        #expect(throws: CommandRejection.self) { try game.catalog.validateFreight() }
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        try game.send(.buy(commodity: first.commodity, quantity: 8, station: first.origin, ship: game.ship))
        game.reject(.signAndDepart(offer: first.id, burnProfile: .economy, ship: game.ship))
        #expect(throws: OfflineReconciliationError.self) { try game.sleep(0) }
    }

    @Test func renamedTugDeliveryStillUnlocksFinchOnFirstVisit() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        try game.send(.schedule(.route([leg]), ship: game.ship))
        game.state = try game.sleep().state
        let index = try #require(game.catalog.freightLanes.firstIndex { $0.id == .lunarTugReserve })
        game.catalog.freightLanes[index].name += "s"
        game.state = try game.sleep(0).state
        let desk = FreightDesk(state: game.state, catalog: game.catalog,
                               planner: .init(transferQuoting: DeterministicTransferCalculator()),
                               windows: false, profiles: [.economy])
        let load = try #require(desk.jobs.first { $0.offer.lane.id == .lunarTugReserve }?.best)
        #expect(load.offer?.lane.name == "Lunar tug reserves")
        try game.send(.schedule(.route([ScheduledLeg(plan: load)]), ship: game.ship))
        try game.send(.setPaused(false))
        let result = try game.sleep().state
        #expect(result.ledger.latest?.deliveryPayment == 1_490)
        #expect(result.captain?.received(.finch) == true)
        #expect(result.captain?.jobs(at: game.catalog.registry!.earth) == 1)
    }

    @Test func dockedTermsRefreshWhileSignedTermsAndDeadlinesSurviveAnEdit() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        let offer = try #require(leg.offer)
        var docked = game
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        let i = try #require(game.catalog.freightLanes.firstIndex { $0.id == offer.lane.id })
        game.catalog.freightLanes[i].name = "Station coolant"
        game.catalog.freightLanes[i].payment += 1
        docked.catalog = game.catalog
        let current = try docked.sleep(0).state
        let refreshed = try #require(current.board.offers.first { $0.id == offer.id })
        #expect(refreshed.lane.name == "Station coolant")
        #expect(refreshed.lane.payment == offer.lane.payment + 1)
        #expect(refreshed.acceptUntil == offer.acceptUntil)
        #expect(try game.sleep(0).state.activeJourney == flight)
        let arrival = try game.sleep().state
        #expect(arrival.ledger.latest?.deliveryPayment == offer.payout(at: flight.arrivesAt))
        #expect(arrival.ledger.latest?.manifest.contract == offer)
        game.state = arrival
        #expect(try game.sleep().state == arrival)
    }

    @Test func pendingJobToleratesNewCopyButNeverAcceptsChangedPay() throws {
        var game = try OrderTestRun()
        let leg = try game.first(wait: 10)
        let i = try #require(game.catalog.freightLanes.firstIndex { $0.id == .arcadiaCoolant })
        try game.send(.schedule(.route([leg]), ship: game.ship))
        game.catalog.freightLanes[i].name = "Coolant run"
        #expect(try game.sleep().state.ledger.completedJobs == 1)
        game.catalog.freightLanes[i].payment += 1
        let stopped = try game.sleep().state
        #expect(stopped.isPaused && stopped.orders.active == nil)
        #expect(stopped.currentTime == game.now)
        #expect(stopped.orders.latest?.kind == .stopped)
        #expect(stopped.orders.revision?.leg == leg)
        #expect(stopped.player == game.state.player)
        game.state = stopped
        #expect(try game.sleep().state == stopped)
    }
}
