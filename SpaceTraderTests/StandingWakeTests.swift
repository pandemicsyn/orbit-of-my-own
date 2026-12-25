import AppKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private final class Wall: UnixWallClock, @unchecked Sendable {
    var now: Int64 = 10_000
    func nowUnixSeconds() -> Int64 { now }
}

private final class Career: GameSaveRepository, @unchecked Sendable {
    var saved: SaveEnvelope?
    var failing = false
    init(_ saved: SaveEnvelope? = nil) { self.saved = saved }
    func load() throws -> SaveLoadResult { saved.map { .loaded($0) } ?? .missing }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws {
        if failing { throw CocoaError(.fileWriteOutOfSpace) }
        saved = envelope
    }
}

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")

/// The report on return and the menu bar's standing row, on real standing
/// orders and real reconciliations. Seed 31: a Pipit at Ceres with Quiet
/// Works' freight to Vesta on the board. One wall second is one game day.
@MainActor @Suite(.serialized)
struct StandingWakeTests {
    private static let rate: Int64 = 86_400

    private func store(_ career: Career, _ wall: Wall) throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: career, clock: wall,
                              gameSecondsPerRealSecond: Self.rate, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        return store
    }

    private func line(trips: Int) -> StandingOrders {
        StandingOrders(home: ceres, otherPort: vesta, work: .mixed, priority: .balanced, pace: .flight, trips: trips,
                       maximumSpend: 1_800, cashReserve: 250, fuelReserve: 2, minimumNet: 35, waitDays: 180, service: true)
    }

    /// A signed captain with an empty hold flying a standing line.
    private func approved(_ career: Career, _ wall: Wall, trips: Int = 12) throws -> GameStore {
        let store = try store(career, wall)
        let ship = try #require(store.state.player.activeShip)
        for (good, quantity) in try #require(store.state.player.boardedShip).cargo where quantity > 0 {
            try #require(store.send(.sell(commodity: good, quantity: quantity, station: ceres, ship: ship)).wasAccepted)
        }
        try #require(store.send(.schedule(.standing(line(trips: trips)), ship: ship)).wasAccepted)
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
        return store
    }

    private func land(_ store: GameStore) throws {
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
    }

    /// Leave for `days` game days, the way a closed window or a sleeping Mac
    /// does, and come back.
    private func away(_ store: GameStore, _ wall: Wall, days: Int64) {
        store.enterBackground()
        wall.now += days
        store.startClock()
    }

    // MARK: The report counts only the absence

    /// A line that already flew before the captain left: the report counts
    /// only what landed while away, from the orders' own totals, and every
    /// landing in exactly one kind. The note keeps no second copy.
    @Test func aReturnCountsOnlyWhatTheLineDidWhileAway() throws {
        let wall = Wall()
        let store = try approved(Career(), wall)
        try land(store)
        let before = try #require(store.state.orders.standing)
        let left = store.state.currentTime
        try #require(before.arrived == 1, "One flight landed before the absence")
        away(store, wall, days: 90)
        let after = try #require(store.state.orders.standing)
        let wake = try #require(store.standingWake)
        try #require(after.arrived > before.arrived)

        #expect(wake.awayFrom == left && wake.absences == 1 && wake.seconds == 90 * 86_400)
        #expect(wake.figures.landings == after.arrived - before.arrived)
        #expect(wake.figures.net == after.net - before.net, "Net after service, the line's own")
        #expect(wake.figures.service == after.serviceCost - before.serviceCost)
        #expect(wake.figures.cash == after.cashChange - before.cashChange)
        let f = wake.figures
        #expect(f.cash == f.freight + f.fares + f.spot - f.spent - f.service)
        #expect(wake.kinds?.values.reduce(0, +) == f.landings, "Every landing in exactly one kind")
        #expect(wake.arrived == after.arrived && wake.terms == line(trips: 12))

        let flown = try #require(StandingWakeText.landings(wake, detailed: false))
        #expect(flown == (f.landings == 1 ? "1 landing" : "\(f.landings) landings"))
        let money = StandingWakeText.money(f)
        #expect(money.first?.label == (f.service > 0 ? "Net after service" : "Net") && money.first?.value == f.net)
        #expect(money.last?.label == "Cash" && money.last?.value == f.cash)
        if let note = store.persistenceNotice?.message {
            #expect(!note.contains("landing") && !note.contains("Orders still active"), "\(note)")
        }
        store.stopClock()
    }

    /// Two silent returns before a game window add up to the one long
    /// absence over the same span, counting no flight twice; a return with
    /// no time away changes nothing.
    @Test func severalSilentReturnsAddUpOnce() throws {
        let wall = Wall()
        let career = Career()
        let first = try approved(career, wall)
        first.enterBackground()
        let save = try #require(career.saved)
        first.retire()

        let once = Wall(); once.now = wall.now + 120
        let long = GameStore(scenario: GameContent.newCareer, repository: Career(save), clock: once,
                             gameSecondsPerRealSecond: Self.rate, uptime: { 1_000 })
        let whole = try #require(long.standingWake)

        let twice = Wall(); twice.now = wall.now + 50
        let split = GameStore(scenario: GameContent.newCareer, repository: Career(save), clock: twice,
                              gameSecondsPerRealSecond: Self.rate, uptime: { 1_000 })
        let part = try #require(split.standingWake)
        split.enterBackground()
        twice.now += 70
        split.startClock()
        let both = try #require(split.standingWake)

        #expect(split.state.orders.standing == long.state.orders.standing)
        #expect(both.id == part.id && both.absences == 2 && both.seconds == whole.seconds)
        #expect(both.figures == whole.figures && both.kinds == whole.kinds && both.arrived == whole.arrived)
        #expect(both.awayFrom == save.state.currentTime)
        let start = try #require(save.state.orders.standing)
        #expect(both.figures.landings == (long.state.orders.standing?.arrived ?? 0) - start.arrived)

        // Back at once: no time away, nothing added.
        split.enterBackground()
        split.startClock()
        #expect(split.standingWake == both)
        long.stopClock()
        split.stopClock()
    }

    /// A line that flew on in play is past the report: the next absence
    /// starts a fresh one from where play left it, never adding the flights
    /// the captain watched.
    @Test func aLineTouchedInPlayStartsAFreshReport() throws {
        let wall = Wall()
        let store = try approved(Career(), wall)
        away(store, wall, days: 40)
        let first = try #require(store.standingWake)
        if store.state.activeJourney == nil {
            try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(30))).wasAccepted)
        }
        try land(store)
        let watched = try #require(store.state.orders.standing)
        let left = store.state.currentTime
        try #require(watched != first.summary, "The line moved on in play")
        away(store, wall, days: 40)
        let second = try #require(store.standingWake)
        let after = try #require(store.state.orders.standing)
        #expect(second.id != first.id && second.absences == 1 && second.awayFrom == left)
        #expect(second.figures.landings == after.arrived - watched.arrived)
        #expect(second.figures.net == after.net - watched.net)
        store.stopClock()
    }

    // MARK: Warnings, news and Orders

    /// A failed save takes the note's place, as before, but never the
    /// report's; dismissing the report leaves the warning up.
    @Test func aFailedSaveNeverHidesTheReportOrTheWarning() throws {
        let wall = Wall()
        let career = Career()
        let store = try approved(career, wall)
        store.enterBackground()
        career.failing = true
        wall.now += 60
        store.startClock()
        let wake = try #require(store.standingWake)
        guard case .saveFailed? = store.persistenceNotice else {
            Issue.record("The save warning is still the notice")
            return
        }
        #expect(store.showsReturnNotice && wake.figures.departures + wake.figures.landings > 0)
        store.dismissStandingWake()
        #expect(store.standingWake == nil)
        guard case .saveFailed? = store.persistenceNotice else {
            Issue.record("Dismissing the report kept the warning")
            return
        }
        career.failing = false
        store.stopClock()
    }

    /// The report's Orders key asks for the line's log, read or not, and
    /// sets the report aside. Its Dismiss key clears only the report: the
    /// absence's other news and any warning keep their own plates.
    @Test func theOrdersKeyOpensTheLogAndDismissClearsOnlyTheReport() throws {
        let wall = Wall()
        let store = try approved(Career(), wall)
        defer { store.stopClock() }
        away(store, wall, days: 90)
        try #require(store.standingWake != nil)
        var requests: [String] = []
        let opener = OrdersOpener { request in
            if case .report = request { requests.append("report") } else { requests.append("other") }
        }
        let window = PlateWindow(ReturnNotices(store: store).frame(width: 580).environment(\.openOrders, opener))
        defer { window.window.close() }
        #expect(window.press("wake.orders"))
        #expect(requests == ["report"] && store.standingWake == nil)

        away(store, wall, days: 30)
        try #require(store.standingWake != nil, "The line flew on while away again")
        let news = store.persistenceNotice
        let again = PlateWindow(ReturnNotices(store: store).frame(width: 580))
        defer { again.window.close() }
        #expect(again.press("wake.dismiss"))
        #expect(store.standingWake == nil && store.persistenceNotice == news)
    }

    /// An undismissed report whose line the captain cancelled in play is
    /// past: the next return drops it and its own note stands alone.
    @Test func aReportIsDroppedOnceItsLineMovedOnInPlay() throws {
        let wall = Wall()
        let store = try approved(Career(), wall)
        defer { store.stopClock() }
        away(store, wall, days: 40)
        try #require(store.standingWake != nil)
        try #require(store.send(.cancelOrders).wasAccepted)
        away(store, wall, days: 40)
        #expect(store.standingWake == nil)
    }

    /// A line that ends during one silent return is still reported after
    /// the next, with both spans of time and its own ending port.
    @Test func aLineThatEndedWhileAwayStaysReportedAcrossSilentReturns() throws {
        let wall = Wall()
        let store = try approved(Career(), wall, trips: 2)
        defer { store.stopClock() }
        away(store, wall, days: 120)
        let ended = try #require(store.standingWake)
        let summary = try #require(store.state.orders.standing)
        let end = try #require(summary.end)
        guard case .ended(let entry, let port)? = ended.stance else {
            Issue.record("The line ended while away: \(String(describing: ended.stance))")
            return
        }
        #expect(entry == end && port == summary.activity?.lastLanding?.port)
        #expect(ended.figures.landings == 2 && ended.arrived == 2)
        // The finished line paused the clock: a return without time away
        // leaves the report as it was.
        #expect(store.state.isPaused)
        away(store, wall, days: 10)
        #expect(store.standingWake == ended)
        // Resuming is no order news: the next span is the same report's.
        try #require(store.send(.setPaused(false)).wasAccepted)
        away(store, wall, days: 10)
        let carried = try #require(store.standingWake)
        #expect(carried.id == ended.id && carried.absences == 2 && carried.seconds == ended.seconds + 10 * 86_400)
        #expect(carried.figures == ended.figures && carried.stance == ended.stance)
    }

    // MARK: Fit

    /// A return in the middle of a flight, with landings already counted.
    private func midFlight(_ store: GameStore, _ wall: Wall) throws -> StandingWake {
        for _ in 0..<90 {
            away(store, wall, days: 2)
            if let wake = store.standingWake, wake.figures.landings > 0, case .flying? = wake.stance { return wake }
        }
        Issue.record("No return found the line mid-flight")
        throw CancellationError()
    }

    /// The plate takes the width it is given and never more, at the flight
    /// telemetry's narrowest column and up: its keys stay inside it at full
    /// size, it keeps its height, and VoiceOver hears both figures.
    @Test(arguments: [CGFloat(200), 278, 310, 364, 410, 449, 470, 580, 900])
    func thePlateFitsTheWidthItIsGiven(_ width: CGFloat) throws {
        let wall = Wall()
        let store = try approved(Career(), wall)
        defer { store.stopClock() }
        let wake = try midFlight(store, wall)
        try #require(wake.figures.hasNet && wake.figures.cash != 0)
        for condensed in [false, true] {
            let form = StandingWakePlate.form(width: width, condensed: condensed)
            let window = PlateWindow(StandingWakePlate(store: store, wake: wake, condensed: condensed).frame(width: width),
                                     size: CGSize(width: width + 40, height: 260))
            defer { window.window.close() }
            let plate = try #require(window.frame("wake.report"))
            let note = "\(width) \(form): \(plate)"
            // Its stroke reaches half a point past each edge.
            #expect(plate.width <= width + 1.5 && plate.minX >= -1 && plate.maxX <= window.host.bounds.width + 1, "\(note)")
            #expect(window.host.bounds.width <= width + 40, "The plate widened its window: \(window.host.bounds) \(note)")
            #expect(plate.height <= (form == .condensed ? 54 : form == .row ? 104 : 120), "\(note)")
            for key in ["wake.orders", "wake.dismiss"] {
                let frame = try #require(window.frame(key), "\(key) at \(note)")
                #expect(frame.minX >= plate.minX - 0.5 && frame.maxX <= plate.maxX + 0.5, "\(key) \(frame) \(note)")
                #expect(frame.minY >= plate.minY - 0.5 && frame.maxY <= plate.maxY + 0.5, "\(key) \(frame) \(note)")
                #expect(frame.height >= 43.5 && frame.width >= 43.5, "\(key) \(frame) \(note)")
            }
            let spoken = try #require(window.label("wake.summary"))
            let net = try #require(StandingWakeText.money(wake.figures).first)
            #expect(spoken.contains("\(net.label) \(wake.figures.net.netText)"), "\(spoken)")
            #expect(spoken.contains("Cash \(wake.figures.cash.netText)"), "\(spoken)")
            #expect(spoken.contains("game day"), "\(spoken)")
        }
    }

    /// The tallest report: in flight after a wait that ended while away,
    /// with service and figures too long to sit side by side on a narrow
    /// column. It still fits the width and stays short.
    @Test(arguments: [CGFloat(240), 278, 364, 470, 520])
    func aLongReportStaysInsideItsPlate(_ width: CGFloat) throws {
        let wall = Wall()
        let store = try approved(Career(), wall)
        defer { store.stopClock() }
        let summary = try #require(store.state.orders.standing)
        let flight = try #require(store.state.activeJourney)
        var figures = StandingWake.Figures()
        figures.departures = 9; figures.landings = 8; figures.settled = 8
        figures.service = 4_120; figures.realizedNet = 123_456_789; figures.cash = -98_765_432
        let latest = store.state.orders.entries.first { $0.kind != .price }?.id
        let wait = StandingWake.Miss(port: vesta, since: summary.started, reason: .noDeparture(.belowFloor(bestNet: 40, floor: 120)),
                                     left: flight.departedAt)
        let wake = StandingWake(ship: summary.ship, terms: summary.terms, started: summary.started,
                                awayFrom: summary.started, seconds: 400 * 86_400, capped: true, figures: figures,
                                kinds: [.freight: 5, .passengers: 2, .freightAndPassengers: 1], arrived: 8,
                                stance: .flying(from: flight.origin, to: flight.destination, arrives: flight.arrivesAt),
                                missed: wait, entry: latest, summary: summary, account: nil)
        let form = StandingWakePlate.form(width: width, condensed: false)
        let window = PlateWindow(StandingWakePlate(store: store, wake: wake).frame(width: width),
                                 size: CGSize(width: width + 40, height: 300))
        defer { window.window.close() }
        let plate = try #require(window.frame("wake.report"))
        let note = "\(width) \(form): \(plate)"
        #expect(plate.width <= width + 1.5 && window.host.bounds.width <= width + 40, "\(note)")
        // 120pt, and the stroke's half point past each edge.
        #expect(plate.height <= 121.5, "\(note)")
        for key in ["wake.orders", "wake.dismiss"] {
            let frame = try #require(window.frame(key))
            #expect(frame.maxX <= plate.maxX + 0.5 && frame.maxY <= plate.maxY + 0.5, "\(key) \(frame) \(note)")
        }
        let spoken = try #require(window.label("wake.summary"))
        #expect(spoken.contains("Net after service \(figures.net.netText)") && spoken.contains("Cash \(figures.cash.netText)"))
        #expect(spoken.contains("Waited at"), "The wait is spoken even where the plate leaves it out: \(spoken)")
    }

    /// The form follows the measured width; a caller can always ask for one row.
    @Test func theFormFollowsTheWidth() {
        #expect(StandingWakePlate.form(width: 0, condensed: false) == .condensed)
        #expect(StandingWakePlate.form(width: 239, condensed: false) == .condensed)
        #expect(StandingWakePlate.form(width: 278, condensed: false) == .stacked)
        #expect(StandingWakePlate.form(width: 469, condensed: false) == .stacked)
        #expect(StandingWakePlate.form(width: 470, condensed: false) == .row)
        #expect(StandingWakePlate.form(width: 900, condensed: true) == .condensed)
    }

    /// A departure that has not landed moved cash only: the plate calls it
    /// cash under every label, long or short, and never net.
    @Test func cashIsNeverCalledNet() {
        var figures = StandingWake.Figures()
        figures.departures = 1
        figures.spent = 900
        figures.cash = -900
        #expect(!figures.hasNet)
        for money in [StandingWakeText.money(figures), StandingWakeText.shortMoney(figures)] {
            #expect(money.count == 1 && money.first?.label == "Cash" && money.first?.value == -900)
        }
        figures.landings = 1
        figures.settled = 1
        figures.service = 40
        figures.realizedNet = 300
        let long = StandingWakeText.money(figures)
        #expect(long.map(\.label) == ["Net after service", "Cash"])
        #expect(StandingWakeText.shortMoney(figures).map(\.label) == ["Net", "Cash"])
        #expect(long.map(\.value) == StandingWakeText.shortMoney(figures).map(\.value))
    }

    /// The flight console at the sizes a captain plays it: a report on a
    /// return mid-flight stays inside the telemetry column and the window,
    /// keeps its height, and its keys work.
    @Test(arguments: [CGSize(width: 1_240, height: 850), CGSize(width: 1_075, height: 710),
                      CGSize(width: 840, height: 610), CGSize(width: 600, height: 430)])
    func anInFlightReportFitsTheFlightConsole(_ size: CGSize) throws {
        let wall = Wall()
        let store = try approved(Career(), wall)
        defer { store.stopClock() }
        _ = try midFlight(store, wall)
        let window = PlateWindow(ContentView(store: store), size: size)
        defer { window.window.close() }
        try #require(window.find("flight.deck") != nil, "The flight console is on screen")
        let plate = try #require(window.frame("wake.report"))
        let note = "\(size): \(plate)"
        #expect(plate.minX >= 0 && plate.maxX <= size.width - 15.5, "\(note)")
        if size.width >= 1_200 { #expect(plate.width <= 410 - 32, "Inside the telemetry column's padding: \(note)") }
        #expect(plate.height <= 120, "\(note)")
        for key in ["wake.orders", "wake.dismiss"] {
            let frame = try #require(window.frame(key))
            #expect(frame.minX >= plate.minX - 0.5 && frame.maxX <= plate.maxX + 0.5 && frame.maxX <= size.width, "\(key) \(frame) \(note)")
        }
        #expect(window.press("wake.dismiss"))
        #expect(store.standingWake == nil)
    }

    // MARK: Words from typed causes

    @Test func reasonsComeFromTheEnginesTypedCauses() {
        let catalog = GameContent.newCareer.catalog
        #expect(StandingWakeText.reason(.noDeparture(.belowFloor(bestNet: 40, floor: 120)), catalog: catalog)
                == "best load nets +40 cr, under your 120 cr floor")
        let none = StandingWakeText.reason(.noDeparture(.noEligibleLoad(destination: vesta, budget: 1_800, fuelReserve: 2)),
                                           catalog: catalog)
        #expect(none == "no load to \(catalog.portName(vesta)) fits 1,800 cr with 2 fuel in reserve")
        #expect(StandingWakeText.reason(.saleRefused(.insufficientStock), catalog: catalog)?.contains("cargo kept aboard") == true)
        #expect(StandingWakeText.reason(.cashTarget(cash: 42_000, goal: 40_000), catalog: catalog)
                == "42,000 cr reached your 40,000 cr target")
        #expect(StandingWakeText.reason(.cancelled(inFlight: false), catalog: catalog) == nil)
        #expect(StandingWakeText.elapsed(3 * 86_400) == "3 game days" && StandingWakeText.elapsed(7_200) == "2 game hours")
        #expect(StandingWakeText.shortReason(.noDeparture(.belowFloor(bestNet: 40, floor: 120))) == "best load under your floor")
    }

    /// A mixed landing is one landing of freight and cabin together.
    @Test func aMixedLoadIsOneLanding() throws {
        let wall = Wall()
        let store = try approved(Career(), wall)
        defer { store.stopClock() }
        let summary = try #require(store.state.orders.standing)
        var figures = StandingWake.Figures()
        figures.landings = 3
        let wake = StandingWake(ship: summary.ship, terms: summary.terms, started: summary.started,
                                awayFrom: summary.started, seconds: 86_400, capped: false, figures: figures,
                                kinds: [.freight: 2, .freightAndPassengers: 1], arrived: 3, stance: nil, missed: nil,
                                entry: nil, summary: summary, account: nil)
        #expect(StandingWakeText.landings(wake, detailed: true) == "3 landings · 2 freight, 1 freight + cabin")
        #expect(StandingWakeText.landings(wake, detailed: false) == "3 landings")
    }

    // MARK: Menu bar

    /// Progress, net and the next port at a glance, from the line's summary
    /// and phase; an ending reads as the line's own until a price alert
    /// follows it.
    @Test func theMenuBarRowReadsTheLinesOwnRecords() throws {
        let wall = Wall()
        let store = try approved(Career(), wall, trips: 1)
        let flying = try #require(MenuBarStanding(state: store.state, catalog: store.catalog))
        let flight = try #require(store.state.activeJourney)
        #expect(flying.landed == 0 && flying.trips == 1 && flying.tone == .running)
        #expect(flying.status.hasPrefix("→ \(store.catalog.portName(flight.destination)) · ETA"))
        #expect(!flying.status.contains("then"), "A single flight names no next port")
        let summary = try #require(store.state.orders.standing)
        #expect(flying.net == (summary.serviceCost > 0 ? summary.net : nil))
        try land(store)
        let done = try #require(MenuBarStanding(state: store.state, catalog: store.catalog))
        let ended = try #require(store.state.orders.standing)
        #expect(done.landed == 1 && done.net == ended.net && done.tone == .finished)
        #expect(done.status.hasPrefix("Line complete"), "\(done.status)")
        #expect(done.spoken.contains("1 of 1 flights landed"))
        let water = CommodityID(rawValue: "commodity.water")
        try #require(store.send(.watch(PriceWatch(station: ceres, item: water, side: .buy, target: 1_000_000))).wasAccepted)
        try #require(store.state.orders.latest?.kind == .price, "An alert that fires at once")
        #expect(MenuBarStanding(state: store.state, catalog: store.catalog) == nil, "The alert reads in its own words")
        store.stopClock()
    }

    /// Both Orders rows of the menu bar press as a pointer or VoiceOver
    /// presses them: the standing row opens its report's log, or asks for
    /// Orders where no report opener is given; the ordinary row asks for
    /// Orders.
    @Test func theMenuBarOrdersRowsPress() throws {
        let wall = Wall()
        let store = try approved(Career(), wall, trips: 4)
        defer { store.stopClock() }
        try #require(MenuBarStanding(state: store.state, catalog: store.catalog) != nil)
        let suite = "dev.orb.wake25.menu.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var reports = 0
        var games: [Bool] = []
        let updates = MacUpdates(currentStore: { store }, version: nil, defaults: defaults)
        let full = PlateWindow(MenuBarDashboard(currentStore: { store }, updates: updates, reviewUpdate: {},
                                                showReport: { reports += 1 }, showGame: { games.append($0) }),
                               size: CGSize(width: 420, height: 640))
        #expect(full.press("menu.orders"))
        #expect(reports == 1 && games.isEmpty)
        #expect(full.label("menu.orders")?.hasPrefix("Standing orders, 0 of 4 flights landed") == true)
        full.window.close()

        let plain = PlateWindow(MenuBarDashboard(currentStore: { store }, updates: updates, reviewUpdate: {},
                                                 showGame: { games.append($0) }),
                                size: CGSize(width: 420, height: 640))
        #expect(plain.press("menu.orders"))
        #expect(games == [true] && reports == 1)
        plain.window.close()

        let idle = try self.store(Career(), Wall())
        defer { idle.stopClock() }
        #expect(MenuBarStanding(state: idle.state, catalog: idle.catalog) == nil)
        let ordinary = PlateWindow(MenuBarDashboard(currentStore: { idle }, updates: updates, reviewUpdate: {},
                                                    showReport: { reports += 1 }, showGame: { games.append($0) }),
                                   size: CGSize(width: 420, height: 640))
        defer { ordinary.window.close() }
        #expect(ordinary.press("menu.orders"))
        #expect(games == [true, true] && reports == 1, "The ordinary row asks for Orders as before")
    }

    /// A finished line whose news is read: the desk's own key still opens
    /// on a new route, the report's opens on the line's log.
    @Test func theReportOpensTheLogOnceItsNewsIsRead() throws {
        let wall = Wall()
        let store = try approved(Career(), wall, trips: 1)
        defer { store.stopClock() }
        try land(store)
        try #require(store.state.orders.standing?.end != nil, "The line finished")
        try #require(store.send(.readOrders).wasAccepted)
        try #require(store.state.orders.unread == 0 && store.state.orders.active == nil && store.state.orders.revision == nil)
        // The log page leads with the last orders' headline.
        let entry = "orders.last.title"
        let report = PlateWindow(OrderDesk(store: store, request: .report, close: {}), size: CGSize(width: 1_100, height: 900))
        #expect(report.find(entry) != nil, "The report opens on the log")
        report.window.close()
        let desk = PlateWindow(OrderDesk(store: store, request: .desk, close: {}), size: CGSize(width: 1_100, height: 900))
        #expect(desk.find(entry) == nil, "The desk keeps its usual page")
        desk.window.close()
    }

    /// The console's status for the landing that ended the line reads for
    /// the whole line, with the menu bar's total net, not the last leg's.
    @Test func theStatusForALinesEndingCountsTheWholeLine() throws {
        let wall = Wall()
        let store = try approved(Career(), wall, trips: 2)
        defer { store.stopClock() }
        away(store, wall, days: 120)
        let summary = try #require(store.state.orders.standing)
        let end = try #require(summary.end)
        try #require(store.state.orders.latest?.id == end.id && store.state.orders.unread > 0)
        let window = PlateWindow(OrderControls(store: store, openGuide: {}), size: CGSize(width: 1_100, height: 60))
        defer { window.window.close() }
        let status = try #require(window.label("orders.status"))
        let port = try #require(summary.activity?.lastLanding?.port)
        let expected = "2/2 · \(StandingWakeText.ending(end)) · Total net \(summary.net.netText) · \(store.catalog.portName(port))"
        #expect(status.contains(expected) && !status.contains(end.message), "\(status)")
    }

    /// A fixed line names the port after the one it is bound for.
    @Test func aRunningLineNamesItsNextPort() throws {
        let wall = Wall()
        let store = try approved(Career(), wall, trips: 4)
        let row = try #require(MenuBarStanding(state: store.state, catalog: store.catalog))
        let flight = try #require(store.state.activeJourney)
        let next = try #require(line(trips: 4).nextPort(from: flight.destination))
        #expect(row.status.hasSuffix("then \(store.catalog.portName(next))"), "\(row.status)")
        store.stopClock()
    }
}

/// A view in a key window, pressed through accessibility as VoiceOver or
/// Full Keyboard Access would press it.
@MainActor
private struct PlateWindow {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(_ view: some View, size: CGSize = CGSize(width: 640, height: 240)) {
        host = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark)))
        window = Viewport(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.setContentSize(size)
        window.orderFrontRegardless()
        for _ in 0..<6 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func read(_ object: NSObject, _ getter: String) -> Any? {
        object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
    }

    /// SwiftUI builds its accessibility tree once an assistive client asks.
    private func assisted<T>(_ body: () -> T) -> T {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        return body()
    }

    func find(_ identifier: String) -> NSObject? { assisted { search(identifier) } }

    private func search(_ identifier: String) -> NSObject? {
        func walk(_ node: Any) -> NSObject? {
            guard let object = node as? NSObject else { return nil }
            if read(object, "accessibilityIdentifier") as? String == identifier { return object }
            return ((read(object, "accessibilityChildren") as? [Any]) ?? []).lazy.compactMap(walk).first
        }
        for _ in 0..<20 {
            if let found = walk(host) { return found }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        return nil
    }

    /// An element's frame from the window content's top left.
    func frame(_ identifier: String) -> CGRect? {
        assisted { rect(identifier) }
    }

    private func rect(_ identifier: String) -> CGRect? {
        guard let object = search(identifier), let value = read(object, "accessibilityFrame") as? NSValue else { return nil }
        let screen = value.rectValue
        let content = window.convertToScreen(host.convert(host.bounds, to: nil))
        return CGRect(x: screen.minX - content.minX, y: content.maxY - screen.maxY, width: screen.width, height: screen.height)
    }

    func label(_ identifier: String) -> String? {
        assisted {
            search(identifier).flatMap { object in
                // Text answers with its value, a labelled group with its label.
                [read(object, "accessibilityLabel"), read(object, "accessibilityValue")]
                    .compactMap { $0 as? String }.first { !$0.isEmpty }
            }
        }
    }

    func press(_ identifier: String) -> Bool {
        assisted {
            guard let target = search(identifier) else { return false }
            // SwiftUI's nodes answer the AppKit accessibility press.
            let press = NSSelectorFromString("accessibilityPerformPress")
            guard target.responds(to: press) else { return false }
            typealias Press = @convention(c) (AnyObject, ObjectiveC.Selector) -> Bool
            let pressed = unsafeBitCast(target.method(for: press), to: Press.self)(target, press)
            for _ in 0..<3 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            return pressed
        }
    }
}

/// A window that keeps the size it is given, off any screen's limits.
private final class Viewport: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
