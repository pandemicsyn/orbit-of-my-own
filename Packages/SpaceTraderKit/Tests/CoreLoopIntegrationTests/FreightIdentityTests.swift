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
                                cargo: first.commodity, quantity: 8, payment: 980, days: first.lane.days,
                                earlyDays: first.lane.earlyDays, earlyBonus: 130,
                                priorityDays: first.lane.priorityDays, priorityBonus: 310)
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

    @Test func aWithdrawnStandingLaneHonorsTheFlightAndItsHistory() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        let offer = try #require(leg.offer)
        var docked = game
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        game.catalog.freightLanes.removeAll { $0.id == offer.lane.id }
        docked.catalog = game.catalog
        #expect(try !docked.sleep(0).state.board.offers.contains { $0.id == offer.id })
        game.state = try game.sleep().state
        #expect(game.state.ledger.latest?.deliveryPayment == offer.payout(at: flight.arrivesAt))
        #expect(game.state.captain?.jobs(at: offer.destination) == 1)
        #expect(try game.sleep().state == game.state)
    }

    @Test func changedSecondLegStopsAtTheFirstBerthAfterOneSettlement() throws {
        var game = try OrderTestRun()
        let first = try game.first()
        let arrival = try game.projected(first).arrival
        let desk = FreightDesk(state: arrival, catalog: game.catalog,
                               planner: .init(transferQuoting: DeterministicTransferCalculator()),
                               windows: false, profiles: [.economy])
        let load = try #require(desk.jobs.first { $0.offer.lane.id == .lunarTugReserve }?.best)
        let second = ScheduledLeg(plan: load)
        try game.send(.schedule(.route([first, second]), ship: game.ship))
        let index = try #require(game.catalog.freightLanes.firstIndex { $0.id == .lunarTugReserve })
        game.catalog.freightLanes[index].payment += 1
        game.state = try game.sleep().state
        #expect(!game.state.isPaused && game.state.orders.active == nil)
        #expect(game.state.orders.latest?.kind == .stopped)
        #expect(game.state.orders.revision?.leg == second)
        #expect(game.state.ledger.completedJobs == 1)
        #expect(game.state.player == arrival.player)
        #expect(game.state.orders.latest?.date == arrival.currentTime)
        #expect(game.state.currentTime > arrival.currentTime)
        #expect(try game.sleep().state.player == game.state.player)
    }

    @Test func pausedManifestAndWarehouseAreCheckedBeforeResume() throws {
        var game = try OrderTestRun()
        let offer = try #require(game.first().offer)
        try game.send(.buy(commodity: offer.commodity, quantity: 8, station: offer.origin, ship: game.ship))
        try game.send(.signAndDepart(offer: offer.id, burnProfile: .economy, ship: game.ship))
        try game.send(.setPaused(true))
        let paused = game.state
        #expect(try game.sleep().state == paused)
        game.state.activeJourney?.projectedArrivalFuel += 1
        #expect(throws: OfflineReconciliationError.self) { try game.sleep() }
        game.state = paused
        game.state.activeJourney?.manifest = FlightManifest()
        #expect(throws: OfflineReconciliationError.self) { try game.sleep() }
        game.state = paused
        let rule = try #require(game.catalog.stations[offer.destination]?.marketRules[offer.commodity])
        game.state.markets[offer.destination]?.listings[offer.commodity] = .init(stock: rule.storageCapacity)
        #expect(throws: OfflineReconciliationError.self) { try game.sleep() }
    }

    @Test func aSignedLaneCannotBorrowAnotherCustomersIdentity() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let bytes = try JSONEncoder().encode(game.state)
        let json = try #require(String(data: bytes, encoding: .utf8))
        for other in [FreightLaneID.lunarTugReserve, .beltThreeSpares, "finch-express", "invalid:separator"] {
            let changed = json.replacingOccurrences(of: FreightLaneID.arcadiaCoolant.rawValue, with: other.rawValue)
            #expect(changed != json)
            game.state = try JSONDecoder().decode(GameState.self, from: Data(changed.utf8))
            #expect(throws: OfflineReconciliationError.self) { try game.sleep(0) }
        }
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
        #expect(!stopped.isPaused && stopped.orders.active == nil)
        #expect(stopped.currentTime.elapsedSeconds == game.now.elapsedSeconds + 28_800)
        #expect(stopped.orders.latest?.kind == .stopped)
        #expect(stopped.orders.revision?.leg == leg)
        #expect(stopped.player == game.state.player)
        game.state = stopped
        #expect(try game.sleep().state.orders == stopped.orders)
    }
}
