#if os(macOS)
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

@MainActor
struct MenuBarTests {
    private let ceres = StationID(rawValue: "station.ceres-mining-one")
    private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
    private let wall = WallClock()
    private let saves = Saves()

    private func makeStore() -> GameStore {
        GameStore(scenario: GameContent.newCareer, repository: saves, clock: wall, uptime: { wall.uptime })
    }

    @Test func outerLineKeepsTheSameFlightClockThroughPauseAndResume() throws {
        let neptune = StationID(rawValue: "station.neptune-far-sound")
        let titan = StationID(rawValue: "station.titan-stillwater")
        var scenario = GameContent.coreLoop
        let model = try #require(scenario.catalog.hulls[.init(rawValue: "hull.leviathan")])
        let id = try #require(scenario.initialState.player.activeShip)
        scenario.initialState.player.currentStation = neptune
        scenario.initialState.player.ownedShips[id] = model.stockShip(id: id, serial: 1)
        scenario.initialState.player.credits = 40_000
        scenario.initialState.board = .posted(for: scenario.initialState, catalog: scenario.catalog)
        let store = GameStore(scenario: scenario, repository: nil, clock: wall, uptime: { wall.uptime })
        let line = StandingOrders(home: neptune, otherPort: titan, priority: .perTrip, pace: .longRun,
                                  trips: 4, maximumSpend: 28_000, cashReserve: 4_000,
                                  fuelReserve: 4, minimumNet: 1_000, waitDays: 45, service: true)
        store.startClock()
        defer { store.stopClock() }
        try #require(store.send(.schedule(.standing(line), ship: id)).wasAccepted)
        let trip = try #require(store.state.activeJourney)
        let dashboard = MenuBarReadout(state: store.state, catalog: store.catalog)
        #expect(dashboard.countdown?.end == trip.arrivesAt)
        #expect(trip.destination == titan)
        #expect(store.mapClock.rate == 288)
        let start = store.state.currentTime
        wall.uptime += 300
        try #require(store.send(.setPaused(true)).wasAccepted)
        #expect(store.state.currentTime == start.addingDays(1))
        #expect(store.mapClock.rate == 0)
        wall.uptime += 900
        try #require(store.send(.setPaused(false)).wasAccepted)
        #expect(store.mapClock.rate == 288)
        #expect(store.state.currentTime == start.addingDays(1))
        #expect(MenuBarReadout(state: store.state, catalog: store.catalog).countdown?.end == trip.arrivesAt)
    }

    @Test func unsignedVisitsNeverStartTimeOrCreateASave() {
        let store = makeStore()
        let companion = GameCompanion(store: store)
        let draft = store.state
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        companion.suspend()
        wall.now += 90_000
        companion.wake()
        companion.updateClock(gameVisible: true, dashboardVisible: false)
        #expect(store.needsLicense && !store.isClockRunning)
        #expect(store.state == draft && saves.last == nil)
        #expect(GameCompanion.insignia.isTemplate && GameCompanion.insignia.size.height <= 20)
    }

    @Test func lastWindowAndSleepShareOneCheckpointAndOneOfflineLimit() throws {
        let store = makeStore()
        let companion = GameCompanion(store: store)
        let license = try #require(store.catalog.registry?.draft())
        try #require(store.send(.signLicense(license)).wasAccepted)
        let start = store.state.currentTime
        wall.uptime += 2
        companion.updateClock(gameVisible: true, dashboardVisible: true)
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        #expect(store.isClockRunning)
        wall.uptime += 1
        companion.updateClock(gameVisible: false, dashboardVisible: false)
        let checkpoint = try #require(saves.last)
        #expect(checkpoint.state.currentTime.elapsedSeconds == start.elapsedSeconds + 3)
        #expect(!store.isClockRunning && store.mapClock.rate == 0)
        let writes = saves.writes
        wall.now += 400
        companion.suspend()
        companion.updateClock(gameVisible: true, dashboardVisible: false)
        wall.now += 366 * 86_400
        companion.wake()
        #expect(saves.writes == writes && saves.last == checkpoint)
        #expect(!store.isClockRunning && store.sound == nil)
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        #expect(store.state.currentTime == checkpoint.state.currentTime.addingDays(365))
        #expect(store.persistenceNotice?.message.contains("offline limit") == true)
        let resumed = try #require(saves.last)
        #expect(resumed.savedAtUnixSeconds == wall.now)
        companion.updateClock(gameVisible: true, dashboardVisible: true)
        companion.updateClock(gameVisible: true, dashboardVisible: false)
        #expect(store.state == resumed.state)
        #expect(store.isClockRunning)
        store.stopClock()
    }

    @Test func oneDayAcrossWindowMenuAndClosedAppIsOneDockedDay() throws {
        let store = makeStore()
        let companion = GameCompanion(store: store)
        let license = try #require(store.catalog.registry?.draft())
        try #require(store.send(.signLicense(license)).wasAccepted)
        let start = store.state.currentTime
        companion.updateClock(gameVisible: true, dashboardVisible: false)
        wall.uptime += 1_800
        wall.now += 1_800
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        #expect(store.mapClock.rate == 1 && store.paceLabel == "Real time")
        wall.uptime += 1_800
        wall.now += 1_800
        companion.updateClock(gameVisible: false, dashboardVisible: false)
        wall.now += 11 * 3_600
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        #expect(store.state.currentTime.elapsedSeconds == start.elapsedSeconds + 43_200)
        #expect(store.persistenceNotice == nil)
        companion.updateClock(gameVisible: false, dashboardVisible: false)
        wall.now += 12 * 3_600
        let restored = makeStore()
        #expect(restored.state.currentTime == start.addingDays(1))
        restored.stopClock()
    }

    @Test func pauseSurvivesDashboardSleepAndColdLaunch() throws {
        let store = makeStore()
        let companion = GameCompanion(store: store)
        let license = try #require(store.catalog.registry?.draft())
        try #require(store.send(.signLicense(license)).wasAccepted)
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        wall.uptime += 0.5
        try #require(store.send(.setPaused(true)).wasAccepted)
        let paused = store.state
        companion.suspend()
        wall.now += 86_400
        companion.wake()
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        #expect(!store.isClockRunning && store.state == paused)
        #expect(makeStore().state == paused)
        try #require(store.send(.setPaused(false)).wasAccepted)
        companion.updateClock(gameVisible: false, dashboardVisible: false)
        wall.now += 12
        companion.updateClock(gameVisible: true, dashboardVisible: false)
        #expect(store.state.currentTime.elapsedSeconds == paused.currentTime.elapsedSeconds + 12)
        store.stopClock()
    }

    @Test func routeWaitAndSleepReturnAtBaseSpeedWithOneReceipt() throws {
        let store = makeStore()
        let companion = GameCompanion(store: store)
        let draft = try #require(store.catalog.registry?.draft())
        try #require(store.send(.signLicense(draft)).wasAccepted)
        let ship = try #require(store.state.player.activeShip)
        let date = store.state.currentTime.addingDays(15)
        let leg = ScheduledLeg(origin: ceres, destination: mars, burn: .economy,
                               departure: date, latestDeparture: date, maximumSpend: 1_100)
        try #require(store.send(.schedule(.route([leg]), ship: ship)).wasAccepted)
        let wait = MenuBarReadout(state: store.state, catalog: store.catalog)
        #expect(wait.countdown?.end == date && !wait.inSpace)
        #expect(wait.countdown?.fraction(at: date.addingDays(-10)) == 1.0 / 3.0)
        store.setClockSpeed(.x100)
        companion.suspend()
        wall.now += 25
        companion.wake()
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        let arrival = try #require(store.state.bookedArrival)
        let flight = MenuBarReadout(state: store.state, catalog: store.catalog)
        #expect(flight.inSpace && flight.port?.id == mars)
        #expect(flight.countdown?.end == arrival && flight.countdown?.start == date)
        #expect(flight.countdown?.fraction(at: arrival) == 1)
        #expect(store.clockSpeed == .x1 && store.state.currentTime == date.addingDays(10))
        companion.updateClock(gameVisible: false, dashboardVisible: false)
        wall.now += 28_800
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        let docked = store.state
        #expect(docked.currentTime == arrival && docked.isPaused)
        #expect(docked.ledger.voyages.count == 1 && docked.orders.latest?.kind == .arrived)
        #expect(store.pendingSoundSummary && store.sound == nil)
        #expect(makeStore().state == docked)
        companion.updateClock(gameVisible: true, dashboardVisible: false)
        #expect(store.state == docked)
        try #require(store.send(.setPaused(false)).wasAccepted)
        companion.updateClock(gameVisible: false, dashboardVisible: false)
        wall.now += 1
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        #expect(store.pendingSoundSummary && store.state.ledger.voyages.count == 1)
        store.stopClock()
    }

    @Test func throughTicketTracksTheCurrentTerminalAndFinalETA() throws {
        let store = makeStore()
        let registry = try #require(store.catalog.registry)
        try #require(store.send(.signLicense(registry.draft())).wasAccepted)
        let options = store.transferPlanner.starlinerOptions(for: store.state, catalog: store.catalog)
        let ticket = try #require(options[registry.venus]?.cheapest)
        try #require(ticket.legs.count > 1)
        try #require(store.send(.book(ticket)).wasAccepted)
        for leg in ticket.legs {
            let gate = MenuBarReadout(state: store.state, catalog: store.catalog)
            #expect(!gate.inSpace && gate.port?.id == leg.origin)
            #expect(gate.countdown?.end == ticket.arrival)
            try #require(store.send(.advanceTime(to: leg.departure)).wasAccepted)
            let cabin = MenuBarReadout(state: store.state, catalog: store.catalog)
            #expect(cabin.inSpace && cabin.port?.id == ticket.destination)
            try #require(store.send(.advanceTime(to: leg.arrival)).wasAccepted)
        }
        let arrived = MenuBarReadout(state: store.state, catalog: store.catalog)
        #expect(arrived.countdown == nil && !arrived.inSpace)
        #expect(arrived.port?.id == ticket.destination && store.state.player.boardedShip == nil)
        store.stopClock()
    }
}

// Synchronous MainActor fixtures. No app sandbox, login item or audio access.
private final class WallClock: UnixWallClock, @unchecked Sendable {
    var now: Int64 = 100
    var uptime = 10.0
    func nowUnixSeconds() -> Int64 { now }
}

private final class Saves: GameSaveRepository, @unchecked Sendable {
    var last: SaveEnvelope?
    var writes = 0
    func load() throws -> SaveLoadResult { last.map(SaveLoadResult.loaded) ?? .missing }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws {
        writes += 1
        last = envelope
    }
}
#endif
