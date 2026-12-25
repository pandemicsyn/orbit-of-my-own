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

    /// The report's Orders key asks for the desk as every other Orders key
    /// does, so it opens on the log while the line's news is unread, and
    /// sets the report aside. Its Dismiss key clears only the report: the
    /// absence's other news and any warning keep their own plates.
    @Test func theOrdersKeyOpensTheDeskAndDismissClearsOnlyTheReport() throws {
        let wall = Wall()
        let store = try approved(Career(), wall)
        defer { store.stopClock() }
        away(store, wall, days: 90)
        try #require(store.standingWake != nil)
        #expect(store.state.orders.unread > 0, "The desk opens on the log")
        var requests: [String] = []
        let opener = OrdersOpener { request in
            if case .desk = request { requests.append("desk") } else { requests.append("other") }
        }
        let window = PlateWindow(ReturnNotices(store: store).frame(width: 580).environment(\.openOrders, opener))
        defer { window.window.close() }
        #expect(window.press("wake.orders"))
        #expect(requests == ["desk"] && store.standingWake == nil)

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

    /// The berth gives the report one row when folded and a few lines
    /// otherwise, at its narrowest full width and above.
    @Test(arguments: [CGFloat(470), 580, 900])
    func thePlateKeepsItsHeight(_ width: CGFloat) throws {
        let wall = Wall()
        let store = try approved(Career(), wall)
        defer { store.stopClock() }
        away(store, wall, days: 120)
        let wake = try #require(store.standingWake)
        for condensed in [true, false] {
            let plate = NSHostingView(rootView: StandingWakePlate(store: store, wake: wake, condensed: condensed)
                .frame(width: width).environment(\.colorScheme, .dark))
            let height = plate.fittingSize.height
            #expect(height <= (condensed ? 54 : 100), "\(width) \(condensed): \(height)")
            #expect(plate.fittingSize.width <= width + 1)
        }
        let row = NSHostingView(rootView: StandingWakePlate(store: store, wake: wake, condensed: true)
            .frame(width: 200).environment(\.colorScheme, .dark))
        #expect(row.fittingSize.width <= 201 && row.fittingSize.height <= 54, "A folded berth's single row")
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
        #expect(StandingWakeText.elapsed(3 * 86_400) == "3 days" && StandingWakeText.elapsed(7_200) == "2 hours")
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

    init(_ view: some View) {
        host = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark)))
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 240), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderFrontRegardless()
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    func press(_ identifier: String) -> Bool {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        func read(_ object: NSObject, _ getter: String) -> Any? {
            object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
        }
        func find(_ node: Any) -> NSObject? {
            guard let object = node as? NSObject else { return nil }
            if read(object, "accessibilityIdentifier") as? String == identifier { return object }
            return ((read(object, "accessibilityChildren") as? [Any]) ?? []).lazy.compactMap(find).first
        }
        for _ in 0..<20 {
            if let target = find(host) {
                // SwiftUI's nodes answer the AppKit accessibility press.
                let press = NSSelectorFromString("accessibilityPerformPress")
                guard target.responds(to: press) else { return false }
                typealias Press = @convention(c) (AnyObject, ObjectiveC.Selector) -> Bool
                let pressed = unsafeBitCast(target.method(for: press), to: Press.self)(target, press)
                for _ in 0..<3 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                return pressed
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }
}
