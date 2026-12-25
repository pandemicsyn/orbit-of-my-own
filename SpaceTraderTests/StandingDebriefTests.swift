import AppKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private struct WallClock: UnixWallClock {
    var seconds: Int64 = 0
    func nowUnixSeconds() -> Int64 { seconds }
}

private final class SavedCareer: GameSaveRepository, @unchecked Sendable {
    var saved: SaveEnvelope?
    init(_ saved: SaveEnvelope? = nil) { self.saved = saved }
    func load() throws -> SaveLoadResult { saved.map { .loaded($0) } ?? .missing }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws { saved = envelope }
}

private typealias JSON = [String: Any]

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let water = CommodityID(rawValue: "commodity.water")
/// The order log's length, `CaptainOrders.historyLimit`.
private let orderLog = 48

/// The standing line on the Orders desk, running and debriefed, on real
/// order records. Seed 31 under the captain's own name: the Pipit at Ceres
/// with an empty hold once its starting cargo is sold.
@MainActor @Suite(.serialized)
struct StandingDebriefTests {
    private func career(_ saved: SaveEnvelope? = nil, offline seconds: Int64 = 0) throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: SavedCareer(saved), clock: WallClock(seconds: seconds),
                              gameSecondsPerRealSecond: 1, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        return store
    }

    private func ready() throws -> GameStore {
        let store = try career()
        let port = try #require(store.state.player.currentStation)
        for (good, quantity) in try #require(store.state.player.boardedShip).cargo where quantity > 0 {
            try #require(store.send(.sell(commodity: good, quantity: quantity, station: port, ship: try ship(store))).wasAccepted)
        }
        return store
    }

    private func ship(_ store: GameStore) throws -> ShipID { try #require(store.state.player.activeShip) }

    private func line(trips: Int, minimumNet: Int = 35, waitDays: Int = 180) -> StandingOrders {
        StandingOrders(home: ceres, otherPort: vesta, work: .mixed, priority: .balanced, pace: .flight, trips: trips,
                       maximumSpend: 1_800, cashReserve: 250, fuelReserve: 2, minimumNet: minimumNet, waitDays: waitDays)
    }

    private func start(_ store: GameStore, _ terms: StandingOrders) throws {
        try #require(store.send(.schedule(.standing(terms), ship: try ship(store))).wasAccepted)
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
    }

    private func land(_ store: GameStore) throws {
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
    }

    /// Fly or wait until the line ends.
    private func flyOut(_ store: GameStore) throws {
        var steps = 0
        while store.state.orders.active != nil {
            if store.state.activeJourney != nil { try land(store) }
            else { try #require(store.send(.advanceTime(to: try #require(store.state.schedule.nextBoundary))).wasAccepted) }
            if store.state.isPaused, store.state.orders.active != nil { try #require(store.send(.setPaused(false)).wasAccepted) }
            steps += 1
            try #require(steps < 400)
        }
    }

    /// Price alerts that fire at once, enough to fill the 48-entry log.
    private func rotate(_ store: GameStore) throws {
        let alert = PriceWatch(station: ceres, item: water, side: .buy, target: 1_000_000)
        for _ in 0..<orderLog { try #require(store.send(.watch(alert)).wasAccepted) }
        try #require(store.state.orders.entries.allSatisfy { $0.kind == .price })
    }

    private func saved(_ state: GameState, _ catalog: GameCatalog) -> SaveEnvelope {
        SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
    }

    private func reload(_ store: GameStore) throws -> GameStore {
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved(store.state, store.catalog)))
        return try career(copy)
    }

    /// `state` with its saved orders edited as JSON, decoded without the
    /// load checks: what the desk reads, not what the engine would accept.
    private func edited(_ state: GameState, _ edit: (inout JSON) throws -> Void) throws -> GameState {
        var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? JSON)
        var orders = try #require(root["savedOrders"] as? JSON)
        try edit(&orders)
        root["savedOrders"] = orders
        return try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: root))
    }

    private func standing(_ orders: inout JSON, _ edit: (inout JSON) throws -> Void) throws {
        var report = try #require(orders["standing"] as? JSON)
        try edit(&report)
        orders["standing"] = report
    }

    /// The desk's identifiers, read as an assistive client would.
    private func identifiers(_ store: GameStore) -> [String] { elements(store).map(\.id) }

    /// What each element with `id` says, from one reading of the desk: a
    /// reading marks the news read, so the next can show another page.
    private func spoken(_ seen: [(id: String, words: String)], _ id: String) -> [String] {
        seen.filter { $0.id == id }.map(\.words)
    }

    private func elements(_ store: GameStore) -> [(id: String, words: String)] {
        elements(of: OrderDesk(store: store, request: .desk, close: {}))
    }

    private func elements(of view: some View) -> [(id: String, words: String)] {
        let host = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1_440, height: 1_800), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        func read(_ object: NSObject, _ getter: String) -> Any? {
            object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
        }
        func walk(_ node: Any) -> [(id: String, words: String)] {
            guard let object = node as? NSObject else { return [] }
            // Static text speaks its value or title rather than a label.
            let words = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].map { read(object, $0) }
                .compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }.filter { !$0.isEmpty }
                .joined(separator: " ")
            let own = (read(object, "accessibilityIdentifier") as? String).flatMap { $0.isEmpty ? nil : [(id: $0, words: words)] } ?? []
            return own + ((read(object, "accessibilityChildren") as? [Any]) ?? []).flatMap(walk)
        }
        var found: [(id: String, words: String)] = []
        for _ in 0..<20 where found.isEmpty {
            found = walk(host)
            if found.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        }
        return found
    }

    // MARK: Running

    /// The running line names its flight, where it is on the route and the
    /// next leg, with its own whole net and cash. A summary for another
    /// approval, even with the same terms, is never read as this line's.
    @Test func theRunningLineShowsItsOwnFlightAndWhatComesNext() throws {
        let store = try ready()
        try start(store, line(trips: 2))
        let first = try #require(StandingDebrief.running(store.state))
        guard case .flying(let flight, let origin, let destination, let arrives) = first.phase else {
            Issue.record("Expected the first flight underway, got \(first.phase)")
            return
        }
        #expect(flight == 1 && origin == ceres && destination == vesta && arrives == store.state.activeJourney?.arrivesAt)
        #expect(first.report == store.state.orders.standing && first.totals == store.state.orders.account?.totals)
        #expect(first.report.net == first.totals?.net && first.report.cashChange == first.totals?.cashChange)
        let shownSeen = elements(store)
        let shown = shownSeen.map(\.id)
        for id in ["standing.status", "standing.routeStrip", "standing.status.now", "standing.status.next", "standing.status.landed",
                   "standing.money.net", "standing.money.cash", "orders.cancel"] {
            #expect(shown.contains(id), "\(id): \(shown)")
        }
        #expect(!shown.contains("standing.debrief") && !shown.contains("standing.again"), "\(shown)")
        // In flight the strip says the port left and the one ahead.
        let strip = spoken(shownSeen, "standing.routeStrip").joined()
        #expect(strip.contains("Departed: Ceres") && strip.contains("Flying to: Vesta") && !strip.contains("Ship here"), "\(strip)")
        // The approved limits, as approved, with whether pairs may fly.
        for id in ["standing.status.terms", "standing.status.terms.pairs", "standing.status.terms.spend", "standing.status.terms.cash"] {
            #expect(shown.contains(id), "\(id): \(shown)")
        }
        #expect(spoken(shownSeen, "standing.status.terms.spend").joined().contains(1_800.credits))
        #expect(spoken(shownSeen, "standing.status.terms.cash").joined().contains(250.credits))
        #expect(spoken(shownSeen, "standing.status.terms.pairs").joined().contains(first.line.combinesLoads ? "Allowed" : "Off"))
        // Cash once, on the tile; the breakdown lists only its parts.
        #expect(shown.filter { $0 == "orders.totals.cash" }.count == 1, "\(shown)")
        #expect(!shown.contains("standing.money.cash.value") && shown.contains("orders.totals"), "\(shown)")
        #expect(!shown.contains("orders.totals.net"), "No flight has settled yet: \(shown)")

        try land(store)
        try #require(store.state.orders.active != nil)
        let second = try #require(StandingDebrief.running(store.state))
        #expect(second.report.arrived == 1 && second.tally.total == 1 && second.tally.unknown == 0)
        #expect(StandingActivity.Load.allCases.reduce(0) { $0 + second.tally[$1] } == 1, "One landing, counted once")
        #expect(second.activity?.lastLanding?.port == vesta && second.activity?.lastLanding?.flight == 1)
        switch second.phase {
        case .flying(let flight, let origin, let destination, _):
            #expect(flight == 2 && origin == vesta && destination == ceres)
        case .seeking(let port, _, _, _), .ready(let port):
            #expect(port == vesta && second.nextPort(from: port) == ceres)
        case .ended:
            Issue.record("The line is still running")
        }
        let landedSeen = elements(store)
        let landed = landedSeen.map(\.id)
        #expect(landed.contains("standing.lastLanding"))
        if case .flying = second.phase {
            #expect(spoken(landedSeen, "standing.routeStrip").joined().contains("Departed: Vesta"))
        }
        // One chip per kind actually flown, none for kinds never carried.
        let chips = landed.filter { $0.hasPrefix("standing.work.") && $0 != "standing.work.unknown" }
        #expect(chips.count == 1 && chips.allSatisfy { id in StandingActivity.Load.allCases.contains { id == "standing.work.\($0.rawValue)" && second.tally[$0] > 0 } },
                "\(chips)")
        #expect(landed.filter { $0 == "orders.totals.net" }.count == 1 && landed.filter { $0 == "orders.totals.cash" }.count == 1,
                "Whole net and cash once each: \(landed)")

        // The same terms under another approval: the summary is not this run's.
        let other = try edited(store.state) { orders in
            try standing(&orders) { $0["started"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(GameTime.zero)) }
        }
        #expect(other.orders.standing?.terms == other.orders.active?.standing)
        #expect(StandingDebrief.running(other) == nil && OrderFigures.liveSummary(other.orders) == nil)
    }

    // MARK: Identity of the last orders

    /// The debrief stands for the last orders only: proven by the latest
    /// news, or by the kept account once alerts rotate the log. A later
    /// order, running or ended, rotated out or not, rules it out.
    @Test func theDebriefBelongsOnlyToTheLastOrders() throws {
        let store = try ready()
        try start(store, line(trips: 1))
        try flyOut(store)
        let debrief = try #require(StandingDebrief.ended(store.state.orders))
        let end = try #require(store.state.orders.standing?.end)
        #expect(debrief.phase == .ended(end) && !debrief.isRunning)
        #expect(debrief.totals == store.state.orders.account?.totals && debrief.tally.total == 1)
        #expect(StandingEnding.title(end, port: vesta, catalog: store.catalog) == "All 1 flight flown")
        let shownSeen = elements(store)
        let shown = shownSeen.map(\.id)
        for id in ["orders.last.title", "standing.debrief", "standing.debrief.flights", "standing.work", "standing.money.net",
                   "standing.money.cash", "standing.lastLanding", "standing.again", "orders.totals"] {
            #expect(shown.contains(id), "\(id): \(shown)")
        }
        #expect(shown.filter { $0 == "standing.debrief" }.count == 1)
        // One outcome in the column: the headline is the debrief's.
        #expect(!shown.contains("standing.debrief.outcome"), "\(shown)")
        #expect(spoken(shownSeen, "orders.last.title") == ["All 1 flight flown"], "\(spoken(shownSeen, "orders.last.title"))")
        // The tiles carry the whole net and cash; the breakdown only its parts.
        #expect(shown.filter { $0 == "orders.totals.net" }.count == 1 && shown.filter { $0 == "orders.totals.cash" }.count == 1, "\(shown)")
        #expect(!shown.contains("standing.money.net.value") && !shown.contains("standing.money.cash.value"), "\(shown)")
        let totals = try #require(debrief.totals)
        #expect(shown.contains("orders.totals.freight") == (totals.freight != 0) && shown.contains("orders.totals.fares") == (totals.fares != 0),
                "Freight pay and fares apart: \(shown)")
        #expect(spoken(shownSeen, "orders.totals.net").joined().contains(debrief.report.net.netText))

        // Alerts rotate every order entry out: the kept account still proves it.
        try rotate(store)
        #expect(StandingDebrief.ended(store.state.orders) == debrief)
        let rotatedSeen = elements(store)
        let rotated = rotatedSeen.map(\.id)
        #expect(rotated.contains("orders.last.rotated") && rotated.contains("standing.debrief") && rotated.contains("standing.work"), "\(rotated)")
        #expect(!rotated.contains("orders.last.title") && !rotated.contains("standing.again"), "\(rotated)")
        // Without the headline the debrief names the outcome itself.
        #expect(rotated.filter { $0 == "standing.debrief.outcome" }.count == 1, "\(rotated)")
        #expect(spoken(rotatedSeen, "standing.debrief.outcome").joined().contains("All 1 flight flown"))
        let reloaded = try reload(store)
        #expect(StandingDebrief.ended(reloaded.state.orders) == debrief, "The same debrief after a reload")

        // No account to prove it once the log is gone: nothing is claimed.
        let unproven = try edited(store.state) { $0["account"] = nil }
        #expect(StandingDebrief.ended(unproven.orders) == nil)

        // A later limit buy, running, filled, then rotated out.
        try #require(reloaded.send(.setPaused(true)).wasAccepted)
        let now = reloaded.state.currentTime
        let buy = LimitOrder(station: try #require(reloaded.state.player.currentStation),
                             buy: PurchaseLimit(item: water, quantity: 1, unitCeiling: 999_999),
                             maximumSpend: 999_999, through: now.addingDays(5))
        try #require(reloaded.send(.schedule(.purchase(buy), ship: try ship(reloaded))).wasAccepted)
        #expect(StandingDebrief.ended(reloaded.state.orders) == nil && StandingDebrief.running(reloaded.state) == nil)
        try #require(reloaded.send(.setPaused(false)).wasAccepted)
        if reloaded.state.orders.active != nil {
            try #require(reloaded.send(.advanceTime(to: now.addingDays(1))).wasAccepted)
        }
        try #require(reloaded.state.orders.active == nil && reloaded.state.orders.standing?.end != nil)
        #expect(StandingDebrief.ended(reloaded.state.orders) == nil, "The old line's summary is kept, not the last orders")
        #expect(!identifiers(reloaded).contains("standing.debrief"))
        try rotate(reloaded)
        #expect(StandingDebrief.ended(reloaded.state.orders) == nil)
        #expect(!identifiers(reloaded).contains("standing.debrief"))
    }

    // MARK: The last miss

    /// A floor no departure meets: the line waits, says why with the
    /// engine's best net and floor, and what would change it. The stop that
    /// ends the wait keeps the same miss after alerts fill the log and
    /// through a reload.
    @Test func aMissKeepsWhereWhenWhyAndWhatToChangeAfterTheLogFills() throws {
        let store = try ready()
        let idle = line(trips: 2, minimumNet: 1_000_000, waitDays: 30)
        try start(store, idle)
        let waiting = try #require(StandingDebrief.running(store.state))
        guard case .seeking(let port, let since, let next, let givesUp) = waiting.phase else {
            Issue.record("Expected a wait, got \(waiting.phase)")
            return
        }
        #expect(port == ceres && givesUp == since.addingDays(30) && next > since)
        let miss = try #require(waiting.waitingMiss)
        #expect(waiting.pastMiss == nil && !waiting.missUnknown)
        guard case .noDeparture(.belowFloor(let best, let floor)) = miss.reason else {
            Issue.record("Expected a shortfall below the floor, got \(miss.reason)")
            return
        }
        let brief = StandingMissBrief(miss, line: idle, end: nil, catalog: store.catalog)
        #expect(brief.port == ceres && brief.flight == 1 && brief.when == GameTimeText.stamp(since))
        #expect(brief.figures.map(\.value) == [best.netText, floor.credits])
        #expect(brief.cause == "No departure cleared your profit floor.")
        #expect(brief.response.contains("lower the minimum net to \(best.credits)"))
        #expect(brief.outcome == "Still looking · 1 check so far." && brief.specific)
        let shownSeen = elements(store)
        let shown = shownSeen.map(\.id)
        #expect(shown.contains("standing.status.now") && shown.contains("standing.miss") && shown.contains("standing.miss.response"), "\(shown)")

        try flyOut(store)
        let ended = try #require(StandingDebrief.ended(store.state.orders))
        let last = try #require(ended.pastMiss)
        #expect(last.since == since && last.outcome == .ended && last.reason == miss.reason)
        let end = try #require(store.state.orders.standing?.end)
        let stopped = StandingMissBrief(last, line: idle, end: end, catalog: store.catalog)
        #expect(stopped.outcome.hasSuffix("then stopped."), "\(stopped.outcome)")
        #expect(stopped.cause == brief.cause && stopped.response == brief.response && stopped.figures == brief.figures)
        let afterSeen = elements(store)
        let after = afterSeen.map(\.id)
        #expect(after.contains("standing.debrief") && after.contains("standing.miss") && after.contains("standing.again"), "\(after)")
        // Nothing flew or paid: one outcome with its port, and no money
        // panel, zero tiles or cargo note under it.
        #expect(ended.idle && ended.endPort == ceres)
        #expect(spoken(afterSeen, "orders.last.title") == ["Stopped at Ceres"] && !after.contains("standing.debrief.outcome"), "\(after)")
        #expect(!after.contains(where: { $0.hasPrefix("orders.totals") || $0.hasPrefix("standing.money") }), "\(after)")
        #expect(StandingEnding.title(end, port: ceres, catalog: store.catalog) == "Stopped at Ceres")
        #expect(ended.namesStop(store.catalog), "The figures say why, so the log's words are not repeated")

        try rotate(store)
        #expect(StandingDebrief.ended(store.state.orders)?.pastMiss == last, "Alerts never push the miss out")
        let rotatedSeen = elements(store)
        let rotated = rotatedSeen.map(\.id)
        #expect(rotated.contains("standing.miss") && !rotated.contains(where: { $0.hasPrefix("orders.totals") }), "\(rotated)")
        #expect(spoken(rotatedSeen, "standing.debrief.outcome").joined().contains("Stopped at Ceres"), "The notice outlives the log")
        let reloaded = try reload(store)
        #expect(StandingDebrief.ended(reloaded.state.orders)?.pastMiss == last)
    }

    /// Each typed cause reads with its own figures and a practical
    /// response; a departure says when it left and how long it waited.
    @Test func eachCauseNamesItsFiguresAndAResponse() throws {
        let store = try ready()
        let idle = line(trips: 2, minimumNet: 1_000_000, waitDays: 30)
        try start(store, idle)
        let real = try #require(store.state.orders.standing?.activity?.lastMiss)
        let catalog = store.catalog

        func variant(_ reason: OrderReason, outcome: StandingActivity.Miss.Outcome? = nil) throws -> StandingActivity.Miss {
            var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(real)) as? JSON)
            json["reason"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(reason))
            if let outcome { json["outcome"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(outcome)) }
            return try JSONDecoder().decode(StandingActivity.Miss.self, from: JSONSerialization.data(withJSONObject: json))
        }

        let starved = StandingMissBrief(try variant(.noDeparture(.noEligibleLoad(destination: vesta, budget: 400, fuelReserve: 2))),
                                        line: idle, end: nil, catalog: catalog)
        #expect(starved.cause == "Nothing the line may carry to Vesta fit its limits.")
        #expect(starved.figures.first == .init(label: "Budget for the load", value: 400.credits, warning: true))
        #expect(starved.response.contains("lower the reserve"), "The cash reserve set the budget: \(starved.response)")

        var serviced = idle
        serviced.service = true
        let due = StandingMissBrief(try variant(.noDeparture(.noEligibleLoad(destination: vesta, budget: 400, fuelReserve: 2))),
                                    line: serviced, end: nil, catalog: catalog)
        #expect(due.response.hasPrefix("Service due or cash above"), "Service can hold the budget below the cap: \(due.response)")
        #expect(starved.figures.last?.value == "2 fuel")

        let capped = StandingMissBrief(try variant(.noDeparture(.noEligibleLoad(destination: nil, budget: 1_800, fuelReserve: 2))),
                                       line: idle, end: nil, catalog: catalog)
        #expect(capped.cause == "Nothing the line may carry fit its limits." && capped.response.hasPrefix("Raise the spending cap"))

        let poor = StandingMissBrief(try variant(.departureRefused(.insufficientCredits)), line: idle, end: nil, catalog: catalog)
        #expect(poor.cause.contains("cash above your reserve") && poor.response == "Add cash or lower the cash reserve.")

        #expect(StandingMissBrief(try variant(.departureRefused(.insufficientCredits)), line: serviced, end: nil, catalog: catalog)
            .cause.contains("service due"))
        let odd = StandingMissBrief(try variant(.departureRefused(.invalidState)), line: idle, end: nil, catalog: catalog)
        #expect(!odd.specific, "Only the log's words explain it, so the desk keeps them")

        let unsold = StandingMissBrief(try variant(.saleRefused(.warehouseFull), outcome: .ended), line: idle, end: nil, catalog: catalog)
        #expect(unsold.cause.contains("sale did not go through") && !unsold.specific)
        #expect(unsold.response.contains("clear hold") && unsold.outcome == "The line stopped at this landing.")

        let thin = StandingMissBrief(try variant(.settledBelowFloor(net: 12, floor: 35), outcome: .ended), line: idle, end: nil, catalog: catalog)
        #expect(thin.figures.map(\.value) == [12.netText, 35.credits] && thin.figures.first?.warning == true)

        let full = StandingMissBrief(try variant(.holdNotCleared, outcome: .ended), line: idle, end: nil, catalog: catalog)
        #expect(full.cause == "Cargo stayed in the hold after landing.")

        let left = real.since.addingDays(2)
        let resolved = StandingMissBrief(try variant(real.reason, outcome: .departed(left)), line: idle, end: nil, catalog: catalog)
        #expect(resolved.outcome == "Found a qualifying load and left \(GameTimeText.stamp(left)), after 2d 0h and 1 check.")

        // Cancelled while it waited: the miss ends with the line, so said.
        try #require(store.send(.cancelOrders).wasAccepted)
        let cancelled = try #require(StandingDebrief.ended(store.state.orders))
        let end = try #require(store.state.orders.standing?.end)
        let brief = StandingMissBrief(try #require(cancelled.pastMiss), line: idle, end: end, catalog: catalog)
        #expect(brief.outcome == "You cancelled the line while it waited here.")
        #expect(StandingEnding.title(end, port: ceres, catalog: catalog) == "Cancelled by you" && StandingEnding.cancelled(end))
        #expect(identifiers(store).contains("standing.miss"), "The wait it cut short is still shown")
    }

    /// Cancelled in flight: the flight finishes outside the line, and the
    /// debrief says so rather than claiming it landed.
    @Test func aLineCancelledInFlightSaysTheFlightFinishesOutsideIt() throws {
        let store = try ready()
        try start(store, line(trips: 2))
        try #require(store.state.activeJourney != nil)
        try #require(store.send(.cancelOrders).wasAccepted)
        let debrief = try #require(StandingDebrief.ended(store.state.orders))
        guard case .ended(let end) = debrief.phase else { Issue.record("Expected an ended line"); return }
        #expect(end.reason == .cancelled(inFlight: true))
        #expect(StandingEnding.detail(end) == "The flight already underway finishes on its own terms, outside the line.")
        #expect(debrief.report.arrived == 0 && debrief.tally.total == 0)
        // It departed, so its cash shows once, and nothing claims it idle.
        let totals = try #require(debrief.totals)
        #expect(!debrief.idle && totals.departures == 1)
        let shown = identifiers(store)
        #expect(shown.filter { $0 == "orders.totals.cash" }.count == 1 && !shown.contains("standing.money.none"), "\(shown)")
        #expect(!shown.contains("orders.totals.net"), "Nothing settled: \(shown)")
    }

    // MARK: Older and partial records

    /// A line from before this record, a record begun mid-line and a miss
    /// this build cannot read: each is labelled as unknown, never shown as
    /// zero flights of a kind or as no miss.
    @Test func olderAndPartialRecordsAreLabelledNotZeroed() throws {
        let store = try ready()
        try start(store, line(trips: 1))
        try flyOut(store)
        let whole = try #require(StandingDebrief.ended(store.state.orders))
        #expect(whole.tally.unknown == 0 && !whole.missUnknown)

        // As beta 24 saved it: no activity at all.
        let beta24 = try edited(store.state) { try standing(&$0) { $0["activity"] = nil } }
        let old = try #require(StandingDebrief.ended(beta24.orders))
        #expect(old.tally.unknown == 1 && old.tally.total == 1 && StandingActivity.Load.allCases.allSatisfy { old.tally[$0] == 0 })
        #expect(old.missUnknown == (old.report.waits > 0))
        #expect(old.missGap == (old.report.waits > 0 ? .older(waits: old.report.waits) : nil))
        #expect(old.report.net == whole.report.net && old.report.cashChange == whole.report.cashChange, "The whole summary still counts")
        let loaded = try career(saved(beta24, store.catalog))
        try #require(loaded.state.orders.standing?.activity == nil, "The older save loads as it was")
        let shownSeen = elements(loaded)
        let shown = shownSeen.map(\.id)
        #expect(shown.contains("standing.work.unknown") && shown.contains("standing.money.net"), "\(shown)")
        #expect(!shown.contains(where: { $0.hasPrefix("standing.work.") && $0 != "standing.work.unknown" }),
                "No chip claims a zero when no landing was split by load: \(shown)")
        #expect(spoken(shownSeen, "standing.work.unknown").joined().contains("1 earlier landing · load details unavailable"))

        // Begun mid-line: the earlier landing has no kind.
        let partial = try edited(store.state) { orders in
            try standing(&orders) { report in
                var record = try #require(report["activity"] as? JSON)
                record["fromApproval"] = false
                record["earlierLandings"] = 1
                record["landings"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(StandingActivity.Landings()))
                report["activity"] = record
            }
        }
        let mid = try #require(StandingDebrief.ended(partial.orders))
        #expect(mid.tally.unknown == 1 && mid.tally.total == 1)

        // A miss a newer build wrote: unknown, not none.
        let newer = try edited(store.state) { orders in
            try standing(&orders) { report in
                var record = try #require(report["activity"] as? JSON)
                record["lastMiss"] = ["reason": ["fromTheFuture": [:]]]
                report["activity"] = record
            }
        }
        let unread = try #require(StandingDebrief.ended(newer.orders))
        #expect(unread.activity?.lastMiss == nil && unread.missUnknown && unread.pastMiss == nil)
        #expect(unread.missGap == .unreadable, "A miss it cannot read, not waits before the record")

        // Waits before the record: counted, briefly, and the log only as a place to look.
        #expect(StandingMissUnknown(gap: .older(waits: 1)).text
            == "1 earlier wait · details unavailable. Check the order log for any remaining entries.")
        #expect(StandingMissUnknown(gap: .older(waits: 3)).text.hasPrefix("3 earlier waits · details unavailable."))
        let waited = try edited(beta24) { try standing(&$0) { $0["waits"] = 2 } }
        let gap = try #require(StandingDebrief.ended(waited.orders))
        try #require(gap.missGap == .older(waits: 2))
        let gapSeen = elements(of: StandingDebriefPanel(debrief: gap, state: waited, catalog: store.catalog))
        #expect(spoken(gapSeen, "standing.miss.unknown").joined().contains("2 earlier waits · details unavailable"),
                "\(spoken(gapSeen, "standing.miss.unknown"))")
    }

    // MARK: A long absence

    /// A line left running while the Mac was away catches up on load. Its
    /// debrief counts every landing once, in the line's own totals, and
    /// reads the same after alerts fill the log and another reload.
    @Test func aLongAbsenceKeepsTheSameReportAcrossReloads() throws {
        let store = try ready()
        try start(store, line(trips: 3))
        try #require(store.state.orders.active != nil && !store.state.isPaused)
        let away = try career(saved(store.state, store.catalog), offline: 6 * 3_600)
        #expect(away.state.currentTime > store.state.currentTime, "Time passed while away")
        try flyOut(away)
        let debrief = try #require(StandingDebrief.ended(away.state.orders))
        let report = debrief.report
        #expect(report.arrived > 0 && debrief.tally.total == report.arrived && debrief.tally.unknown == 0)
        #expect(StandingActivity.Load.allCases.reduce(0) { $0 + debrief.tally[$1] } == report.arrived)
        let totals = try #require(debrief.totals)
        #expect(totals.landings == report.arrived && totals.net == report.net && totals.cashChange == report.cashChange)
        #expect(totals.service == report.serviceCost)

        try rotate(away)
        let again = try reload(away)
        #expect(StandingDebrief.ended(again.state.orders) == debrief)
    }

    // MARK: Words and layout

    @Test func theRouteNamesACircuitInFlyingOrder() throws {
        let catalog = try career().catalog
        let circuit = StandingOrders(home: ceres, circuitStops: [mars, vesta], maximumSpend: 500, cashReserve: 0)
        #expect(circuit.route(in: catalog) == "Ceres → Mars → Vesta → Ceres")
        #expect(circuit.spokenRoute(in: catalog) == "Circuit Ceres, Mars, Vesta, then back to Ceres")
        #expect(line(trips: 2).route(in: catalog) == "Ceres ⇄ Vesta")
        #expect(StandingActivity.Load.freightAndPassengers.short == "Freight + pax")
        #expect(StandingOrders(home: ceres, maximumSpend: 500, cashReserve: 0).route(in: catalog) == "Any profitable destination")

        // A running circuit flies its stops in order and wraps home.
        let store = try ready()
        try start(store, StandingOrders(home: ceres, circuitStops: [mars, vesta], work: .mixed, pace: .flight, trips: 6,
                                        maximumSpend: 1_800, cashReserve: 250, fuelReserve: 2, minimumNet: 35, waitDays: 30,
                                        combinesLoads: true))
        let running = try #require(StandingDebrief.running(store.state))
        guard case .flying(1, ceres, mars, _) = running.phase else { Issue.record("Expected Ceres → Mars, got \(running.phase)"); return }
        #expect(running.nextPort(from: mars) == vesta && running.nextPort(from: vesta) == ceres && running.nextPort(from: ceres) == mars)
        let seen = elements(store)
        #expect(seen.contains { $0.id == "standing.status.next" })
        #expect(spoken(seen, "standing.status.terms.pairs").joined().contains("Allowed · same port"), "Pairs approved, and said so")
    }

    /// An open line that ended says where it stopped, not a departure to
    /// come from there; one cancelled in flight says so, with or without
    /// the port it left.
    @Test func anEndedOpenLineSaysWhereItStopped() throws {
        let open = StandingOrders(home: ceres, work: .mixed, pace: .flight, trips: 1, maximumSpend: 1_800, cashReserve: 250,
                                  fuelReserve: 2, minimumNet: 35, waitDays: 30)
        let store = try ready()
        let catalog = store.catalog
        try start(store, open)
        try #require(StandingDebrief.running(store.state) != nil)
        #expect(StandingRouteStrip(line: open, catalog: catalog, at: ceres, next: nil).openRouting == "From Ceres to any profitable port")
        try flyOut(store)
        let ended = try #require(StandingDebrief.ended(store.state.orders))
        let port = try #require(ended.endPort)
        let strip = StandingRouteStrip.ended(ended, catalog: catalog)
        #expect(strip.ending == .docked && strip.at == port)
        #expect(strip.openRouting == "Ended at \(catalog.portName(port))", "\(strip.openRouting)")
        #expect(!strip.openRouting.contains("profitable port"))

        // Cancelled during its first flight: no port to name.
        let cancelled = try ready()
        try start(cancelled, open)
        try #require(cancelled.state.activeJourney != nil, "Expected the open line underway")
        try #require(cancelled.send(.cancelOrders).wasAccepted)
        let midair = try #require(StandingDebrief.ended(cancelled.state.orders))
        let unknown = StandingRouteStrip.ended(midair, catalog: catalog)
        #expect(unknown.ending == .inFlight && unknown.here == "departed")
        #expect(midair.endPort == nil && unknown.openRouting == "Cancelled in flight", "\(unknown.openRouting)")
        #expect(StandingRouteStrip(line: open, catalog: catalog, at: vesta, next: nil, ending: .inFlight).openRouting
            == "Cancelled in flight from Vesta")
        #expect(StandingRouteStrip(line: open, catalog: catalog, at: nil, next: nil, ending: .docked).openRouting == "Line ended")
        #expect(StandingRouteStrip(line: open, catalog: catalog, at: nil, next: nil).openRouting == "Any profitable destination")
        // Spoken as shown, on the debrief itself.
        let panel = elements(of: StandingDebriefPanel(debrief: ended, state: store.state, catalog: catalog))
        #expect(spoken(panel, "standing.routeStrip") == ["Open routing. Ended at \(catalog.portName(port))"], "\(spoken(panel, "standing.routeStrip"))")
    }

    /// Each load's chip shows its symbols, its whole name and its count,
    /// 1 to 365, in equal aligned columns: at the debrief's 395-point
    /// content width from the playtest, and in the columns of the smallest
    /// wide desk and of the one-column floor.
    @Test(arguments: [395, 376, 544] as [CGFloat])
    func everyLoadChipShowsItsWholeNameAndCount(_ width: CGFloat) throws {
        let loads = StandingActivity.Load.allCases
        /// The least a chip needs: its glyphs, name and count, no stretch.
        func ideal(_ view: some View) -> CGSize {
            NSHostingView(rootView: view.environment(\.colorScheme, .dark)).fittingSize
        }
        // The count's room is the same for 1 and 365: chips keep one width.
        for load in loads {
            #expect(ideal(StandingWorkChip(load: load, count: 1)) == ideal(StandingWorkChip(load: load, count: 365)), "\(load)")
        }
        #expect(StandingActivity.Load.freightAndPassengers.symbols.count == 2, "A mixed load shows both its symbols")
        let mixed = ideal(StandingWorkChip(load: .freightAndPassengers, count: 365)).width
        #expect(mixed > 120 && mixed < 200, "A real measure, not a stretch: \(mixed)")

        for counts in [[.freightAndPassengers: 2, .market: 1], Dictionary(uniqueKeysWithValues: loads.map { ($0, 365) })]
            as [[StandingActivity.Load: Int]] {
            let tally = StandingDebrief.Tally(counts: counts, unknown: 0, total: counts.values.reduce(0, +))
            // Measured unframed, at this width: it claims no more.
            let fit = NSHostingController(rootView: StandingWorkTally(tally: tally).environment(\.colorScheme, .dark))
                .sizeThatFits(in: CGSize(width: width, height: 10_000))
            #expect(fit.width <= width + 0.5, "\(counts.count) chips at \(width): \(fit)")
            let host = NSHostingView(rootView: StandingWorkTally(tally: tally).frame(width: width).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: CGSize(width: width, height: fit.height)),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            for _ in 0..<3 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            // Read as an assistive client would, as `elements` does.
            let enhanced = "AXEnhancedUserInterface" as NSString
            let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
                .takeUnretainedValue() ?? NSNumber(false)
            let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
            NSApp.perform(assign, with: NSNumber(true), with: enhanced)
            defer { NSApp.perform(assign, with: previous, with: enhanced) }
            func frames(_ node: Any) -> [(String, CGRect)] {
                guard let object = node as? NSObject else { return [] }
                let id = object.responds(to: NSSelectorFromString("accessibilityIdentifier"))
                    ? object.value(forKey: "accessibilityIdentifier") as? String : nil
                let own: [(String, CGRect)] = id.flatMap { $0.hasPrefix("standing.work.") ? [($0, (object.value(forKey: "accessibilityFrame") as? CGRect) ?? .zero)] : nil } ?? []
                let children = object.responds(to: NSSelectorFromString("accessibilityChildren"))
                    ? (object.value(forKey: "accessibilityChildren") as? [Any]) ?? [] : []
                return own + children.flatMap(frames)
            }
            let flown = loads.filter { counts[$0] != nil }
            var chips = frames(host)
            for _ in 0..<20 where chips.count < flown.count {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                chips = frames(host)
            }
            #expect(chips.map(\.0) == flown.map { "standing.work.\($0.rawValue)" }, "\(chips.map(\.0))")
            let widest = flown.map { ideal(StandingWorkChip(load: $0, count: counts[$0] ?? 0)).width }.max() ?? 0
            let left = window.frame.minX
            for (id, frame) in chips {
                #expect(frame.width >= widest - 0.5, "\(id) at \(width): \(frame.width) for \(widest)")
                #expect(frame.maxX <= left + width + 0.5 && frame.minX >= left - 0.5, "\(id) inside \(width): \(frame)")
                #expect(abs(frame.width - (chips.first?.1.width ?? 0)) <= 1, "Equal columns, to the pixel: \(id) \(frame)")
            }
            // Aligned: each chip starts on its own column's edge, in order.
            let columns = max(1, Int((width + 6) / (widest + 6)))
            let cell = (width - 6 * CGFloat(columns - 1)) / CGFloat(columns)
            for (index, chip) in chips.enumerated() {
                let edge = left + CGFloat(index % columns) * (cell + 6)
                #expect(abs(chip.1.minX - edge) <= 1, "\(chip.0) at column \(index % columns): \(chip.1.minX) for \(edge)")
            }
        }

        // Any proposal measures to a finite size, a huge one included.
        let all = StandingDebrief.Tally(counts: Dictionary(uniqueKeysWithValues: loads.map { ($0, 365) }), unknown: 0, total: 1_825)
        let probe = NSHostingController(rootView: StandingWorkTally(tally: all))
        for proposal in [CGSize(width: 1e300, height: 1e300), CGSize(width: CGFloat.greatestFiniteMagnitude, height: 10_000),
                         CGSize(width: CGFloat.infinity, height: .infinity), .zero, CGSize(width: 1, height: 1)] {
            let size = probe.sizeThatFits(in: proposal)
            #expect(size.width.isFinite && size.height.isFinite && size.width >= 0 && size.height >= 0, "\(proposal): \(size)")
        }
    }

    /// Running and debriefed, in the left column of the smallest wide desk
    /// and of the one-column floor, in large type: each panel's own width
    /// for that column, measured without forcing it, never runs over.
    @Test(arguments: [CGSize(width: 1_075, height: 710), CGSize(width: 600, height: 430)])
    func theStandingPanelsFitSmallWindows(_ size: CGSize) throws {
        // As `OrderDesk` and `OrderColumns` lay out at this size.
        let full = size.width < 760 || size.height < 555
        let desk = min(1_075, size.width - (full ? 0 : 42))
        let narrow = desk < 710
        let pad: CGFloat = narrow ? 16 : desk > 900 ? 20 : 14
        let column = (narrow ? desk : desk * 0.426) - 2 * pad
        let store = try ready()
        try start(store, line(trips: 1, minimumNet: 1_000_000, waitDays: 6))
        func measure(_ view: some View, _ name: String, tall: CGFloat = 100) {
            for type in [DynamicTypeSize.large, .accessibility2] {
                let host = NSHostingController(rootView: view.environment(\.dynamicTypeSize, type).environment(\.colorScheme, .dark))
                let fit = host.sizeThatFits(in: CGSize(width: column, height: 100_000))
                #expect(fit.width <= column + 1, "\(name) at \(type): \(fit.width) in \(column)")
                #expect(fit.height > tall, "\(name) at \(type) laid out: \(fit)")
            }
        }
        let running = try #require(StandingDebrief.running(store.state))
        measure(StandingStatus(debrief: running, figures: OrderFigures.current(store.state.orders), catalog: store.catalog), "running")
        try flyOut(store)
        let ended = try #require(StandingDebrief.ended(store.state.orders))
        measure(StandingDebriefPanel(debrief: ended, state: store.state, catalog: store.catalog), "ended")
        let circuit = StandingOrders(home: ceres, circuitStops: [mars, vesta, StationID(rawValue: "station.earth-luna-gateway"),
                                                                 StationID(rawValue: "station.venus-aerostat-exchange")],
                                     maximumSpend: 500, cashReserve: 0)
        measure(StandingRouteStrip(line: circuit, catalog: store.catalog, at: mars, next: vesta), "five-port circuit", tall: 40)
    }
}
