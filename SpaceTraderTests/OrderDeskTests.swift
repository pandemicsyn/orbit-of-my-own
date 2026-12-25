import AppKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private struct StillClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

private final class SavedCareer: GameSaveRepository, @unchecked Sendable {
    var saved: SaveEnvelope?
    init(_ saved: SaveEnvelope? = nil) { self.saved = saved }
    func load() throws -> SaveLoadResult { saved.map { .loaded($0) } ?? .missing }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws { saved = envelope }
}

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let water = CommodityID(rawValue: "commodity.water")
private let machine = CommodityID(rawValue: "commodity.machinery")
/// The order log's length, `CaptainOrders.historyLimit`.
private let orderLog = 48

/// What a test plate recorded.
@MainActor @Observable
private final class Answers {
    var events: [String] = []
    var request: CancelOrdersRequest?
}

/// A real cancel plate over a dimmed desk, asked the way Orders asks it.
private struct CancelAsking: View {
    let store: GameStore
    let answers: Answers

    var body: some View {
        Color.clear
            .frame(width: 1_140, height: 780)
            .gameDialog(item: Binding(get: { answers.request }, set: { answers.request = $0 })) { request in
                OrderDecisions.cancel(request, state: store.state, catalog: store.catalog) {
                    answers.events.append("cancel")
                }
            }
            .gameDialogHost()
    }
}

/// `CancelAsking`, or any view, in a key window, with real key presses.
@MainActor
private struct AskingWindow {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(store: GameStore, answers: Answers) {
        self.init(CancelAsking(store: store, answers: answers), size: CGSize(width: 1_140, height: 780))
    }

    /// Any view, here the desk itself, at `size`.
    init(_ view: some View, size: CGSize) {
        host = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark)))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // No open or close animation: while the screen is locked each one stalls and strands a thread.
        window.animationBehavior = .none
        window.orderFrontRegardless()
        window.makeKey()
    }

    func settle() {
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
    }

    func press(_ characters: String, _ code: UInt16) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { continue }
            if type == .keyUp || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
        settle()
    }

    /// Every accessibility identifier on screen, depth first, read as an
    /// assistive client would: SwiftUI builds the tree only for one.
    func identifiers() -> [String] {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        func read(_ object: NSObject, _ getter: String) -> Any? {
            object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
        }
        func walk(_ node: Any) -> [String] {
            guard let object = node as? NSObject else { return [] }
            let own = (read(object, "accessibilityIdentifier") as? String).map { [$0] } ?? []
            return own + ((read(object, "accessibilityChildren") as? [Any]) ?? []).flatMap(walk)
        }
        var found: [String] = []
        for _ in 0..<20 where found.isEmpty {
            found = walk(host)
            if found.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        }
        return found
    }
}

/// Orders' plates, the cancel guard and the money each order reports, on
/// real order records. Seed 31: a Pipit at Ceres on day 12 with 2 water
/// and 1 machinery, Quiet Works' six-water job to Vesta on the board.
@MainActor @Suite(.serialized)
struct OrderDeskTests {
    private func career(repository: SavedCareer? = nil) throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: repository, clock: StillClock(),
                              gameSecondsPerRealSecond: 1, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        return store
    }

    private func ship(_ store: GameStore) throws -> ShipID { try #require(store.state.player.activeShip) }

    /// The coolant job to Vesta, approved for `legs` legs of the plan.
    private func approveCoolant(_ store: GameStore, returning: Bool = false, held: Bool = false) throws {
        let preview = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(preview.best))) == nil)
        if returning { try #require(store.editVoyage { try $0.extend(ceres) }.wasAccepted) }
        if held {
            try #require(store.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = 250; $0.response = .flexible(days: 1) } }.wasAccepted)
        }
        let legs = store.voyageDraft?.stops.count ?? 1
        try #require(store.approvePlan(try store.planAuthorization(.approve(legs: legs)).get()).wasAccepted)
    }

    private func resume(_ store: GameStore) throws {
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
    }

    private func land(_ store: GameStore) throws {
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
    }

    private func cancelled(_ store: GameStore) -> Int {
        store.state.orders.entries.filter { $0.kind == .cancelled }.count
    }

    // MARK: Cancelling acts only on the orders reviewed

    /// The captain asks with a two-leg route in flight. A landing since
    /// moves the run on: the old request cancels nothing. A fresh one
    /// cancels once; a repeated press finds the orders already ended.
    @Test func aCancelRequestActsOnlyOnTheOrdersItShowed() throws {
        let store = try career()
        try approveCoolant(store, returning: true)
        try resume(store)
        let asked = try #require(CancelOrdersRequest(store.state, store.catalog))
        #expect(asked.isCurrent(in: store.state))
        #expect(asked.reading == "Leg 1 of 2")
        #expect(asked.outcome.message == OrderDesk.cancelMessage(store.state, store.catalog))

        try land(store)
        let moved = store.state.orders.active
        #expect(moved != nil && moved != asked.run, "Landing moved the run to its next leg")
        let changed = OrderDecisions.cancel(asked, state: store.state, catalog: store.catalog) { Issue.record("No key acts") }
        expectStale(changed, "orders.cancel.stale", title: "The orders changed")
        let refusal = OrderDecisions.cancel(asked, in: store)
        #expect(refusal?.contains("changed since you asked") == true, "\(refusal ?? "nil")")
        #expect(store.state.orders.active == moved && cancelled(store) == 0, "Nothing was cancelled")

        let again = try #require(CancelOrdersRequest(store.state, store.catalog))
        #expect(OrderDecisions.cancel(again, state: store.state, catalog: store.catalog) {}.identifier == "orders.cancel.dialog")
        #expect(OrderDecisions.cancel(again, in: store) == nil)
        #expect(store.state.orders.active == nil && cancelled(store) == 1)
        let ended = OrderDecisions.cancel(again, state: store.state, catalog: store.catalog) { Issue.record("No key acts") }
        expectStale(ended, "orders.cancel.stale", title: "These orders already ended")
        let repeated = OrderDecisions.cancel(again, in: store)
        #expect(repeated?.contains("already ended") == true)
        #expect(cancelled(store) == 1, "A repeated press cancels nothing more")
    }

    /// A plate for a request that no longer stands: no consequences, no
    /// reading and no key but the way back, which Return also takes.
    private func expectStale(_ dialog: GameDialog, _ id: String, title: String,
                             sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(dialog.identifier == id && dialog.title == title, sourceLocation: sourceLocation)
        #expect(dialog.tone == .refusal && dialog.actions.isEmpty && dialog.reading == nil, sourceLocation: sourceLocation)
        #expect(dialog.details == nil && dialog.emblem == nil && dialog.hero == nil, sourceLocation: sourceLocation)
        #expect(dialog.cancel.title == "Back to Orders" && dialog.cancel.id == id + ".ok", sourceLocation: sourceLocation)
        let message = dialog.message ?? ""
        #expect(!message.contains("lands") && !message.contains("berth"), "Nothing about a flight or berth: \(message)",
                sourceLocation: sourceLocation)
    }

    /// Paused, the captain asks to cancel an unfilled limit buy. Another
    /// window cancels it and approves the very same buy in the same second:
    /// the new run compares equal to the old one, but its approval is new,
    /// so the old prompt cancels nothing.
    @Test func anOldPromptNeverCancelsTheSameOrdersApprovedAgain() throws {
        let store = try career()
        let ship = try ship(store)
        if !store.state.isPaused { try #require(store.send(.setPaused(true)).wasAccepted) }
        let issued = store.state.currentTime
        let port = try #require(store.state.player.currentStation)
        let buy = LimitOrder(station: port, buy: PurchaseLimit(item: water, quantity: 1, unitCeiling: 1),
                             maximumSpend: 10, through: store.state.currentTime.addingDays(5))
        try #require(store.send(.schedule(.purchase(buy), ship: ship)).wasAccepted)
        let asked = try #require(CancelOrdersRequest(store.state, store.catalog))
        #expect(asked.reading == "Limit buy" && asked.approval != nil)

        try #require(store.send(.cancelOrders).wasAccepted)
        try #require(store.send(.schedule(.purchase(buy), ship: ship)).wasAccepted)
        let again = try #require(store.state.orders.active)
        #expect(store.state.isPaused && store.state.currentTime == issued)
        #expect(again == asked.run, "The same buy in the same paused second is an equal run")
        #expect(CancelOrdersRequest.approval(store.state.orders) != asked.approval)
        #expect(!asked.isCurrent(in: store.state))
        expectStale(OrderDecisions.cancel(asked, state: store.state, catalog: store.catalog) {},
                    "orders.cancel.stale", title: "The orders changed")
        let refusal = OrderDecisions.cancel(asked, in: store)
        #expect(refusal?.contains("changed since you asked") == true, "\(refusal ?? "nil")")
        #expect(store.state.orders.active == again && cancelled(store) == 1, "The new approval keeps running")

        // Time passing on an unfilled buy does not make a fresh prompt stale.
        let fresh = try #require(CancelOrdersRequest(store.state, store.catalog))
        try resume(store)
        try #require(store.send(.advanceTime(to: GameTime(elapsedSeconds: issued.elapsedSeconds + 6 * 3_600))).wasAccepted)
        try #require(store.state.orders.active == again && store.state.currentTime > issued)
        #expect(fresh.isCurrent(in: store.state))
        let live = OrderDecisions.cancel(fresh, state: store.state, catalog: store.catalog) {}
        #expect(live.identifier == "orders.cancel.dialog" && live.actions.map(\.id) == ["orders.cancel.confirm"],
                "Clock ticks alone leave the question live")
        #expect(OrderDecisions.cancel(fresh, in: store) == nil && cancelled(store) == 2)
    }

    /// The plate names the consequence and keeps Return off the
    /// destructive key: Return does nothing, Escape keeps the orders.
    @Test func theCancelPlateHasNoDefaultAndEscapeKeepsTheOrders() throws {
        let store = try career()
        try approveCoolant(store)
        let request = try #require(CancelOrdersRequest(store.state, store.catalog))
        let dialog = OrderDecisions.cancel(request, state: store.state, catalog: store.catalog) {}
        #expect(dialog.actions.map(\.id) == ["orders.cancel.confirm"])
        #expect(dialog.actions.allSatisfy { $0.role == .destructive && $0.help != nil })
        #expect(dialog.cancel.title == "Keep orders" && dialog.cancel.id == "orders.cancel.keep")
        #expect(dialog.identifier == "orders.cancel.dialog" && dialog.emblem != nil && dialog.details != nil)

        let answers = Answers()
        let desk = AskingWindow(store: store, answers: answers)
        defer { desk.window.close() }
        desk.settle()
        answers.request = request
        desk.settle()
        desk.press("\r", 36)
        desk.press("\r", 36)
        #expect(answers.events.isEmpty && answers.request == request, "Return never cancels orders")
        desk.press("\u{1b}", 53)
        #expect(answers.events.isEmpty && answers.request == nil, "Escape keeps the orders")
        #expect(store.state.orders.active == request.run)
    }

    /// The beta 24 report: window 1 asks to cancel a long standing line in
    /// flight; plain ticks leave its plate live. Window 2 asks too and
    /// cancels. Window 1's plate stays up, now saying the orders ended,
    /// with no flight, consequences or cancel key, only the way back.
    @Test func aCancelPlateLapsedElsewhereSaysSoAndOffersOnlyTheWayBack() throws {
        let store = try career()
        try clearHold(store)
        try #require(store.send(.schedule(.standing(line(trips: 36)), ship: try ship(store))).wasAccepted)
        try resume(store)
        let flight = try #require(store.state.activeJourney, "The line's first flight is underway")
        let asked = try #require(CancelOrdersRequest(store.state, store.catalog))
        #expect(asked.outcome.inFlight && asked.reading == "0 of 36 flights")

        let answers = Answers()
        let desk = AskingWindow(store: store, answers: answers)
        defer { desk.window.close() }
        desk.settle()
        answers.request = asked
        desk.settle()
        #expect(desk.identifiers().contains("orders.cancel.confirm"))

        // Plain ticks mid-flight: the same orders, the same live question.
        let start = store.state.currentTime
        let tick = GameTime(elapsedSeconds: min(start.elapsedSeconds + 3_600, flight.arrivesAt.elapsedSeconds - 60))
        try #require(tick > start, "A real tick, short of landing")
        try #require(store.send(.advanceTime(to: tick)).wasAccepted)
        try #require(store.state.activeJourney != nil && store.state.currentTime == tick)
        desk.settle()
        #expect(asked.isCurrent(in: store.state))
        let live = desk.identifiers()
        #expect(live.contains("orders.cancel.dialog") && live.contains("orders.cancel.confirm") && !live.contains("orders.cancel.stale"),
                "Ticks alone never make the question stale: \(live)")
        #expect(answers.request == asked)

        // Window 2 asks and confirms: cancelled exactly once.
        let second = try #require(CancelOrdersRequest(store.state, store.catalog))
        #expect(OrderDecisions.cancel(second, in: store) == nil)
        #expect(store.state.orders.active == nil && cancelled(store) == 1)
        desk.settle()
        let stale = desk.identifiers()
        #expect(stale.contains("orders.cancel.stale") && stale.contains("orders.cancel.stale.ok"), "\(stale)")
        #expect(!stale.contains("orders.cancel.confirm") && !stale.contains("orders.cancel.keep")
                && !stale.contains("orders.cancel.ends") && !stale.contains("orders.cancel.dialog"), "\(stale)")
        #expect(answers.request == asked, "The plate stays up over the desk, so no click falls through")
        expectStale(OrderDecisions.cancel(asked, state: store.state, catalog: store.catalog) {}, "orders.cancel.stale",
                    title: "These orders already ended")

        // An old press still refuses at dispatch; Return only goes back.
        #expect(OrderDecisions.cancel(asked, in: store)?.contains("already ended") == true)
        desk.press("\r", 36)
        #expect(answers.events.isEmpty && answers.request == nil, "Return closes the notice and cancels nothing")
        #expect(cancelled(store) == 1 && store.state.orders.active == nil)
        desk.settle()
        #expect(answers.request == nil && answers.events.isEmpty, "It doesn't come back")
    }

    // MARK: Setting a held route aside

    /// A held route is set aside once, as reviewed; a repeated press finds
    /// it no longer held and records nothing.
    @Test func aHeldRouteIsSetAsideOnceAsReviewed() throws {
        let store = try career()
        try approveCoolant(store, held: true)
        try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(3))).wasAccepted)
        let held = try #require(store.stoppedPlan())
        let request = SetAsideRequest(held.run, store.state.orders)
        let stopEntry = try #require(store.state.orders.entries.first { $0.kind == .stopped })
        #expect(request.stop == stopEntry.id && request.isCurrent(in: store.state))
        let dialog = OrderDecisions.setAside(request, state: store.state, catalog: store.catalog) {}
        #expect(dialog.actions.map(\.id) == ["orders.setAside.confirm"])
        #expect(dialog.actions.allSatisfy { $0.role == .destructive })
        #expect(dialog.cancel.id == "orders.setAside.keep" && dialog.cancel.title == "Keep it for review")
        #expect(dialog.reading == "0 of 1 leg flown")

        // The captain reviews it for two days before setting it aside.
        let stoppedAt = try #require(store.state.orders.entries.first { $0.kind == .stopped }).date
        try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(2))).wasAccepted)
        #expect(OrderDecisions.setAside(request, state: store.state, catalog: store.catalog) {}.actions.map(\.id)
                == ["orders.setAside.confirm"], "Days of review alone leave the question live")
        #expect(OrderDecisions.setAside(request, in: store) == nil)
        expectStale(OrderDecisions.setAside(request, state: store.state, catalog: store.catalog) { Issue.record("No key acts") },
                    "orders.setAside.stale", title: "That route is no longer held")
        let repeated = OrderDecisions.setAside(request, in: store)
        #expect(repeated?.contains("no longer held") == true, "\(repeated ?? "nil")")
        let asides = store.state.orders.entries.filter { $0.reason == .setAside }
        #expect(asides.count == 1)
        #expect(OrderHeadline.title(try #require(store.state.orders.latest)) == "Held route set aside")

        // Setting it aside moves no money: the route's own totals still stand.
        let figures = try #require(OrderFigures.last(store.state.orders), "The set-aside route keeps its totals")
        #expect(figures.fromApproval && figures.totals.departures == 0)
        #expect(LastOrderFigures.resolve(store.state.orders) == .totals(figures))
        let approvedAt = try #require(store.state.orders.entries.first { $0.kind == .approved }).date
        #expect(OrderFigures.lastSpan(store.state.orders) == stoppedAt.elapsedSeconds - approvedAt.elapsedSeconds,
                "The run ends when it stopped, not when it was set aside")
        let logged = try #require(store.state.orders.lastReport).duration
        let asideAt = try #require(store.state.orders.latest).date
        #expect(logged == asideAt.elapsedSeconds - approvedAt.elapsedSeconds && logged != OrderFigures.lastSpan(store.state.orders),
                "The log's report runs on through the review")

        // The same route approved and held again later. Its run differs by
        // approval time, so this checks the new hold survives and that its
        // stop is a new entry; an identical run re-held in the same second
        // is not reachable here.
        try approveCoolant(store, held: true)
        try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(3))).wasAccepted)
        let heldAgain = try #require(store.stoppedPlan())
        let again = SetAsideRequest(heldAgain.run, store.state.orders)
        #expect(heldAgain.run != request.run, "A later approval, so the run itself differs")
        #expect(again.stop != nil && again.stop != request.stop && !request.isCurrent(in: store.state))
        expectStale(OrderDecisions.setAside(request, state: store.state, catalog: store.catalog) {},
                    "orders.setAside.stale", title: "The held route changed")
        #expect(OrderDecisions.setAside(again, state: store.state, catalog: store.catalog) {}.identifier == "orders.setAside.dialog")
        let stale = OrderDecisions.setAside(request, in: store)
        #expect(stale?.contains("changed since you reviewed it") == true, "\(stale ?? "nil")")
        #expect(store.state.orders.revision == heldAgain.run && setAsides(store) == 1, "The new hold stays for review")
        #expect(OrderDecisions.setAside(again, in: store) == nil && setAsides(store) == 2)
    }

    private func setAsides(_ store: GameStore) -> Int {
        store.state.orders.entries.filter { $0.reason == .setAside }.count
    }

    /// Price alerts rotate a held route's stop out before the captain
    /// decides. Its totals stand under the plain heading, the held card
    /// stays, and setting it aside still acts on exactly that stop.
    @Test func aHeldRouteRotatedOutBeforeReviewKeepsItsTotalsAndItsStop() throws {
        let store = try career()
        try approveCoolant(store, held: true)
        try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(3))).wasAccepted)
        let stop = try #require(store.state.orders.latest)
        let figures = try #require(OrderFigures.last(store.state.orders))
        #expect(stop.kind == .stopped && store.state.orders.account?.closed == stop.id)

        try rotate(store)
        let held = try #require(store.stoppedPlan(), "Still held for review")
        let orders = store.state.orders
        #expect(orders.revision == held.run && orders.lastRun?.closed == stop.id)
        #expect(OrderFigures.last(orders) == figures && LastOrderFigures.resolve(orders) == .totals(figures))
        #expect(OrderFigures.lastSpan(orders) == nil, "Its approval and stop rotated out")
        let shown = deskIdentifiers(store)
        #expect(shown.contains("orders.last.rotated") && shown.contains("orders.totals") && shown.contains("orders.stopped"), "\(shown)")
        #expect(!shown.contains("orders.last.title") && !shown.contains("orders.cancel"), "\(shown)")

        let request = SetAsideRequest(held.run, orders)
        #expect(request.stop == stop.id && request.isCurrent(in: store.state))
        #expect(OrderDecisions.setAside(request, in: store) == nil && setAsides(store) == 1)
        #expect(store.state.orders.revision == nil && store.state.orders.account == orders.account)
        #expect(OrderFigures.last(store.state.orders) == figures)
        #expect(OrderHeadline.title(try #require(store.state.orders.latest)) == "Held route set aside")
    }

    /// Price alerts rotate the stop, then the set-aside, out of the log.
    /// The set-aside route's totals stand unchanged; once its dates are
    /// gone, so is its duration.
    @Test func aSetAsideRouteKeepsItsTotalsOnceAlertsRotateTheLog() throws {
        let store = try career()
        try approveCoolant(store, held: true)
        try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(3))).wasAccepted)
        let held = try #require(store.stoppedPlan())
        #expect(OrderDecisions.setAside(SetAsideRequest(held.run, store.state.orders), in: store) == nil)
        let figures = try #require(OrderFigures.last(store.state.orders))
        #expect(OrderFigures.lastSpan(store.state.orders) != nil)

        try rotate(store, count: orderLog - 1)
        let aside = store.state.orders
        #expect(aside.entries.last?.reason == .setAside && aside.entries.dropLast().allSatisfy { $0.kind == .price })
        #expect(OrderFigures.last(aside) == figures && LastOrderFigures.resolve(aside) == .totals(figures))
        #expect(OrderFigures.lastSpan(aside) == nil, "Its approval and stop rotated out")
        #expect(deskIdentifiers(store).contains("orders.last.title"), "The set-aside is still the latest news")

        try rotate(store, count: 1)
        let gone = store.state.orders
        #expect(gone.entries.allSatisfy { $0.kind == .price } && gone.revision == nil)
        #expect(OrderFigures.last(gone) == figures && LastOrderFigures.resolve(gone) == .totals(figures))
        #expect(OrderFigures.lastSpan(gone) == nil)
        let shown = deskIdentifiers(store)
        #expect(shown.contains("orders.last.rotated") && shown.contains("orders.totals") && !shown.contains("orders.setAside"), "\(shown)")
    }

    // MARK: What each order reports

    /// Standing orders never sell cargo the captain loaded: sell the
    /// opening water and machinery first.
    private func clearHold(_ store: GameStore) throws {
        let ship = try ship(store)
        let port = try #require(store.state.player.currentStation)
        for (good, quantity) in try #require(store.state.player.boardedShip).cargo where quantity > 0 {
            try #require(store.send(.sell(commodity: good, quantity: quantity, station: port, ship: ship)).wasAccepted)
        }
    }

    private func line(trips: Int) -> StandingOrders {
        StandingOrders(home: ceres, otherPort: vesta, work: .mixed, priority: .balanced, pace: .flight, trips: trips,
                       maximumSpend: 1_800, cashReserve: 250, fuelReserve: 2, minimumNet: 35, waitDays: 180, service: true)
    }

    /// The same career with the boarded hull worn below the service mark,
    /// so a standing line pays for service before it departs.
    private func worn(_ store: GameStore) throws -> GameStore {
        var state = store.state
        let ship = try ship(store)
        state.player.ownedShips[ship]?.condition = ShipWear.reserve - 6
        return try career(repository: SavedCareer(SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: store.catalog)))
    }

    /// A standing flight on a worn hull and then a limit buy. The standing
    /// totals count service once; the later buy's totals never mix in the
    /// earlier line, whose summary outlives it.
    @Test func eachOrderReportsItsOwnMoneyAndServiceOnce() throws {
        let fresh = try career()
        try clearHold(fresh)
        let store = try worn(fresh)
        let ship = try ship(store)
        try #require((store.state.player.boardedShip?.condition ?? 100) < ShipWear.reserve)
        _ = try store.transferPlanner.standingPreview(line(trips: 1), from: store.state, catalog: store.catalog)
        try #require(store.send(.schedule(.standing(line(trips: 1)), ship: ship)).wasAccepted)
        try resume(store)
        let live = try #require(OrderFigures.liveSummary(store.state.orders), "The running line's own summary")
        #expect(live.terms == line(trips: 1) && live.end == nil)
        let running = try #require(OrderFigures.current(store.state.orders))
        #expect(running.fromApproval && running.totals.departures == 1 && running.totals.settled == 0)
        #expect(running.totals.service > 0, "The worn hull was serviced before departure")
        #expect(OrderTotalsText.note(running.totals).contains("One departure isn’t settled yet"))
        try land(store)

        let orders = store.state.orders
        let figures = try #require(OrderFigures.last(orders))
        let totals = figures.totals
        let summary = try #require(orders.standing)
        #expect(figures.fromApproval && totals.landings == 1 && totals.settled == 1)
        #expect(totals.service > 0)
        #expect(totals.net == summary.net && totals.service == summary.serviceCost, "Service is deducted once")
        #expect(OrderTotalsText.brief(totals).contains("after service"))
        #expect(totals.net == totals.realizedNet - totals.service)
        #expect(totals.cashChange == totals.received - totals.spent - totals.service)
        #expect(OrderHeadline.title(try #require(orders.latest)) == "Standing orders complete")
        #expect(LastOrderFigures.resolve(orders) == .totals(figures))
        #expect(OrderFigures.standingUsesTotals(figures))
        #expect(OrderFigures.lastSpan(orders) == (try #require(orders.lastReport)).duration, "Otherwise the engine's report times the run")
        #expect(orders.lastRun?.totals == totals, "The normal last run is the engine's own")
        #expect(OrderFigures.liveSummary(orders) == nil, "An ended line is no live summary")
        for entry in orders.entries {
            guard let money = entry.money, let text = OrderTotalsText.money(money) else { continue }
            #expect(money.cash == entry.credits)
            #expect(!text.isEmpty)
        }

        // A limit buy after the line: its own account, no service, no net.
        let now = store.state.currentTime
        let buy = LimitOrder(station: try #require(store.state.player.currentStation),
                             buy: PurchaseLimit(item: water, quantity: 1, unitCeiling: 999_999),
                             maximumSpend: 999_999, through: now.addingDays(5))
        try #require(store.send(.schedule(.purchase(buy), ship: ship)).wasAccepted)
        try resume(store)
        if store.state.orders.active != nil {
            try #require(store.send(.advanceTime(to: now.addingDays(1))).wasAccepted)
        }
        let after = store.state.orders
        #expect(OrderFigures.liveSummary(after) == nil, "The old line's summary never stands for the buy")
        let filled = try #require(OrderFigures.last(after))
        #expect(filled.totals.spent > 0 && filled.totals.service == 0 && filled.totals.settled == 0 && filled.totals.landings == 0)
        #expect(after.standing?.end?.id != after.entries.first { $0.kind != .price }?.id, "The old line's summary is not the last order")
        #expect(OrderHeadline.title(try #require(after.latest)) == "Limit buy filled")
    }

    /// A line approved before the engine kept totals: nothing is counted
    /// until the update writes an entry, then only what followed, labelled.
    @Test func aBeta23LineShowsOnlyWhatWasCountedSinceTheUpdate() throws {
        let repository = SavedCareer()
        let store = try career(repository: repository)
        let ship = try ship(store)
        try clearHold(store)
        try #require(store.send(.schedule(.standing(line(trips: 3)), ship: ship)).wasAccepted)
        try resume(store)
        try land(store)
        try #require(store.state.orders.active != nil)

        // The same save as beta 23 wrote it.
        let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: store.state, catalog: store.catalog)
        typealias JSON = [String: Any]
        var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as? JSON)
        var saved = try #require(root["state"] as? JSON)
        var orders = try #require(saved["savedOrders"] as? JSON)
        orders["account"] = nil
        orders["entries"] = try #require(orders["entries"] as? [JSON]).map { entry in
            var old = entry
            for key in ["money", "reason", "flight"] { old[key] = nil }
            return old
        }
        saved["savedOrders"] = orders
        root["state"] = saved
        let old = try JSONDecoder().decode(SaveEnvelope.self, from: JSONSerialization.data(withJSONObject: root))
        let legacy = try career(repository: SavedCareer(old))
        try #require(legacy.state.orders.active != nil && legacy.state.orders.account == nil)
        #expect(OrderFigures.current(legacy.state.orders) == nil, "Nothing counted yet, nothing shown as totals")
        let asked = try #require(CancelOrdersRequest(legacy.state, legacy.catalog))
        #expect(asked.soFar == nil && asked.approval == nil && asked.isCurrent(in: legacy.state))
        #expect(OrderFigures.liveSummary(legacy.state.orders)?.terms == line(trips: 3), "Its own summary, terms intact")

        try resume(legacy)
        if legacy.state.activeJourney == nil {
            try #require(legacy.send(.advanceTime(to: try #require(legacy.state.schedule.nextBoundary))).wasAccepted)
        }
        if legacy.state.activeJourney != nil { try land(legacy) }
        let partial = try #require(OrderFigures.current(legacy.state.orders))
        #expect(!partial.fromApproval, "Labelled as counted since the update")
        #expect(legacy.state.orders.lastRun == nil)
        // Counting started mid-line; the authority did not change.
        try #require(legacy.state.orders.active != nil)
        #expect(CancelOrdersRequest.approval(legacy.state.orders) == nil)
        #expect(CancelOrdersRequest(legacy.state, legacy.catalog)?.soFar == nil)
        // Running: the line's whole summary, never the partial count.
        #expect(!OrderFigures.standingUsesTotals(partial))

        // Fly the line out. Its last-order figures are the whole summary,
        // net already after service, not the count since the update.
        var steps = 0
        while legacy.state.orders.active != nil {
            if legacy.state.activeJourney != nil { try land(legacy) }
            else { try #require(legacy.send(.advanceTime(to: try #require(legacy.state.schedule.nextBoundary))).wasAccepted) }
            try resume(legacy)
            steps += 1
            try #require(steps < 50)
        }
        let summary = try #require(legacy.state.orders.standing)
        let counted = try #require(OrderFigures.last(legacy.state.orders))
        #expect(!counted.fromApproval && summary.arrived == 3)
        guard case .report(let report, let standing) = LastOrderFigures.resolve(legacy.state.orders) else {
            Issue.record("Expected the line's whole summary, got \(LastOrderFigures.resolve(legacy.state.orders))")
            return
        }
        #expect(standing == summary)
        #expect(report.net == summary.net && report.cashChange == summary.cashChange && report.legs == summary.arrived)
        #expect(counted.totals.landings < summary.arrived, "The partial count covers fewer flights than the whole line")
        #expect(counted.totals.cashChange != summary.cashChange || counted.totals.landings != summary.arrived)

        // Price alerts rotate every order entry out: the whole summary,
        // which keeps its own end, still stands, not the partial count.
        try rotate(legacy)
        let rotated = legacy.state.orders
        #expect(rotated.lastReport == nil && rotated.standing == summary)
        #expect(OrderFigures.last(rotated) == counted, "Still the partial count, labelled so")
        #expect(LastOrderFigures.resolve(rotated) == .report(report, standing: summary))
        #expect(OrderFigures.lastSpan(rotated) == nil, "A partial count is never timed as the run")
        let shown = deskIdentifiers(legacy)
        #expect(shown.contains("orders.last.rotated") && !shown.contains("orders.totals"), "The whole summary, not the partial panel: \(shown)")
    }

    /// Price alerts that fire at once, enough to fill the 48-entry log.
    /// Each clears its watch, so the captain sets it again.
    private func rotate(_ store: GameStore, count: Int = orderLog) throws {
        let alert = PriceWatch(station: ceres, item: water, side: .buy, target: 1_000_000)
        for _ in 0..<count { try #require(store.send(.watch(alert)).wasAccepted) }
        try #require(count < orderLog || store.state.orders.entries.allSatisfy { $0.kind == .price })
    }

    /// The desk's identifiers, read as an assistive client would. It opens
    /// on the log only while order news is unread.
    private func deskIdentifiers(_ store: GameStore) -> [String] {
        let desk = AskingWindow(OrderDesk(store: store, request: .desk, close: {}), size: CGSize(width: 1_440, height: 1_800))
        defer { desk.window.close() }
        desk.settle()
        return desk.identifiers()
    }

    /// The reported loss: price alerts rotated every order entry out of the
    /// log, and the last line's totals vanished from Orders. They stay,
    /// with the line's known duration, under a plain heading that claims no
    /// date, outcome or running orders, and survive a save. A later buy
    /// shows only its own figures: the old line's summary, still kept,
    /// never times it.
    @Test func theLastTotalsStayOnceAlertsRotateTheLog() throws {
        let store = try career()
        let ship = try ship(store)
        try clearHold(store)
        try #require(store.send(.schedule(.standing(line(trips: 1)), ship: ship)).wasAccepted)
        try resume(store)
        try land(store)
        let figures = try #require(OrderFigures.last(store.state.orders))
        let span = try #require(OrderFigures.lastSpan(store.state.orders))
        #expect(figures.fromApproval && figures.totals.landings == 1)
        let before = deskIdentifiers(store)
        #expect(before.contains("orders.last.title") && before.contains("standing.again"), "\(before)")

        try rotate(store)
        let orders = store.state.orders
        #expect(orders.lastReport == nil && orders.lastRun?.totals == figures.totals)
        #expect(OrderFigures.last(orders) == figures && LastOrderFigures.resolve(orders) == .totals(figures))
        #expect(OrderFigures.lastSpan(orders) == span, "The line's own summary still times it")
        // Saved before the desk reads the news, so it opens on the log again.
        let saved = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(
            SaveEnvelope(savedAtUnixSeconds: 0, state: store.state, catalog: store.catalog)))
        let shown = deskIdentifiers(store)
        #expect(shown.contains("orders.last.rotated") && shown.contains("orders.totals") && shown.contains("orders.totals.net"), "\(shown)")
        #expect(!shown.contains("orders.last.title") && !shown.contains("standing.again") && !shown.contains("orders.cancel"), "\(shown)")

        let reloaded = try career(repository: SavedCareer(saved))
        #expect(reloaded.state.orders == orders)
        #expect(OrderFigures.last(reloaded.state.orders) == figures && OrderFigures.lastSpan(reloaded.state.orders) == span)
        let restored = deskIdentifiers(reloaded)
        #expect(restored.contains("orders.last.rotated") && restored.contains("orders.totals"), "\(restored)")

        // A limit buy at Vesta: its own approval, asked and cancelled by
        // that identity, and only its own figures once it fills.
        try #require(reloaded.send(.setPaused(true)).wasAccepted)
        let now = reloaded.state.currentTime
        let buy = LimitOrder(station: try #require(reloaded.state.player.currentStation),
                             buy: PurchaseLimit(item: water, quantity: 1, unitCeiling: 999_999),
                             maximumSpend: 999_999, through: now.addingDays(5))
        try #require(reloaded.send(.schedule(.purchase(buy), ship: ship)).wasAccepted)
        let approval = try #require(reloaded.state.orders.latest)
        let asked = try #require(CancelOrdersRequest(reloaded.state, reloaded.catalog))
        #expect(approval.kind == .approved && asked.approval == approval.id && asked.soFar?.isZero == true)
        #expect(OrderFigures.last(reloaded.state.orders) == nil, "Running orders show no last figures")
        try resume(reloaded)
        if reloaded.state.orders.active != nil {
            try #require(reloaded.send(.advanceTime(to: now.addingDays(1))).wasAccepted)
        }
        #expect(!asked.isCurrent(in: reloaded.state) && OrderDecisions.cancel(asked, in: reloaded) != nil, "The filled buy is not cancelled")
        let filled = try #require(OrderFigures.last(reloaded.state.orders))
        #expect(filled.totals.spent > 0 && filled.totals.landings == 0 && filled != figures)

        try rotate(reloaded)
        let after = reloaded.state.orders
        #expect(after.standing?.end != nil && after.standing?.end?.id != after.account?.closed, "The old line's summary is kept, not the last orders")
        #expect(OrderFigures.last(after) == filled && LastOrderFigures.resolve(after) == .totals(filled))
        #expect(OrderFigures.lastSpan(after) == nil, "No date is left for the buy, and the old line's never stands in")
        #expect(deskIdentifiers(reloaded).contains("orders.last.rotated"))
    }

    // MARK: A sale held at the berth

    private func reload(_ state: GameState, _ catalog: GameCatalog) throws -> GameStore {
        try career(repository: SavedCareer(SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)))
    }

    /// The coolant job's final and only leg, approved to sell the spare
    /// machinery: Vesta's machinery warehouse fills just before landing, so
    /// the job settles and the sale falls short. Nothing is held for review.
    private func missedBerthSale() throws -> GameStore {
        let store = try career()
        let preview = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(preview.best))) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.sell(CargoDisposal(selling: [machine: 1]), floor: 1) } }.wasAccepted)
        try #require(store.approvePlan(try store.planAuthorization(.approve(legs: 1)).get()).wasAccepted)
        try resume(store)
        try #require(store.send(.advanceTime(to: store.state.currentTime)).wasAccepted)
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: GameTime(elapsedSeconds: flight.arrivesAt.elapsedSeconds - 1))).wasAccepted)
        var state = store.state
        let room = try #require(store.catalog.stations[vesta]?.marketRules[machine]?.storageCapacity)
        state.markets[vesta]?.listings[machine]?.stockMilli = room * 1_000
        let landed = try reload(state, store.catalog)
        try land(landed)
        return landed
    }

    /// The berth's one action to the Ledger arrival stays once price
    /// alerts rotate every order entry out, through a reload, because the
    /// kept account proves that stop is still the last order news. It
    /// never shows for running orders, nor once a later order at this
    /// berth has ended, though the arrival and its spares are unchanged.
    @Test func aBerthSaleStaysReachableOnceAlertsRotateTheLogButNeverAfterALaterOrder() throws {
        let store = try missedBerthSale()
        let stop = try #require(store.state.orders.latest)
        let arrival = try #require(store.forecasts.arrival)
        #expect(stop.kind == .stopped && store.state.orders.revision == nil && store.state.orders.active == nil)
        #expect(store.state.saleHeldAtBerth?.id == arrival.id && arrival.aboard > 0)
        let before = deskIdentifiers(store)
        #expect(before.contains("orders.last.title") && before.contains("orders.berth.sale"), "\(before)")

        try rotate(store)
        #expect(store.state.saleHeldAtBerth?.id == arrival.id)
        // Saved before the desk reads the news, so it opens on the log again.
        let saved = store.state
        let shown = deskIdentifiers(store)
        #expect(shown.contains("orders.last.rotated") && shown.contains("orders.berth.sale"), "\(shown)")
        #expect(shown.filter { $0 == "orders.berth.sale" }.count == 1, "One action, never two: \(shown)")
        #expect(!shown.contains("orders.last.title") && !shown.contains("orders.cancel") && !shown.contains("orders.stopped"), "\(shown)")

        let reloaded = try reload(saved, store.catalog)
        #expect(reloaded.state.orders == saved.orders && reloaded.state.saleHeldAtBerth?.id == arrival.id)
        let restored = deskIdentifiers(reloaded)
        #expect(restored.contains("orders.last.rotated") && restored.contains("orders.berth.sale"), "\(restored)")

        // A later limit buy here that never fills: running, then rotated
        // out, then cancelled and rotated out again. Never the old stop.
        let ship = try ship(reloaded)
        let buy = LimitOrder(station: vesta, buy: PurchaseLimit(item: water, quantity: 1, unitCeiling: 1),
                             maximumSpend: 1, through: reloaded.state.currentTime.addingDays(30))
        try #require(reloaded.send(.schedule(.purchase(buy), ship: ship)).wasAccepted)
        try rotate(reloaded)
        #expect(reloaded.state.orders.active != nil && reloaded.state.saleHeldAtBerth == nil)
        let running = deskIdentifiers(reloaded)
        #expect(running.contains("orders.cancel") && !running.contains("orders.berth.sale"), "\(running)")
        try #require(reloaded.send(.cancelOrders).wasAccepted)
        try rotate(reloaded)
        let orders = reloaded.state.orders
        #expect(orders.unsoldArrival?.entry == stop.id && reloaded.forecasts.arrival?.id == arrival.id)
        #expect(reloaded.forecasts.arrival.map { $0.aboard > 0 } == true, "The spares are still aboard")
        #expect(orders.account?.closed != stop.id && reloaded.state.saleHeldAtBerth == nil)
        let later = deskIdentifiers(reloaded)
        #expect(later.contains("orders.last.rotated") && !later.contains("orders.berth.sale"), "\(later)")
    }

    /// Counts read in the singular for one flight or leg.
    @Test func oneFlightReadsInTheSingular() throws {
        #expect(OrderTotalsText.count(1, "flight") == "1 flight" && OrderTotalsText.count(36, "flight") == "36 flights")
        let store = try career()
        try clearHold(store)
        try #require(store.send(.schedule(.standing(line(trips: 1)), ship: try ship(store))).wasAccepted)
        #expect(CancelOrdersRequest(store.state, store.catalog)?.reading == "0 of 1 flight")
    }

    // MARK: Layout

    private func host(_ view: some View, size: CGSize) -> NSHostingView<some View> {
        let content = view.frame(width: size.width, height: size.height).foregroundStyle(PortPalette.ink)
            .background(PortPalette.instrument).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        return host
    }

    /// Running standing orders and their plates at the smallest supported
    /// window and a 4K desk, with large type.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 3_840, height: 2_160)])
    func ordersAndTheirPlatesFitSmallAndLargeWindows(_ size: CGSize) throws {
        let store = try career()
        try clearHold(store)
        try #require(store.send(.schedule(.standing(line(trips: 2)), ship: try ship(store))).wasAccepted)
        let orders = host(OrderDesk(store: store, request: .desk, close: {}), size: size)
        #expect(orders.fittingSize.width <= size.width + 1)
        let request = try #require(CancelOrdersRequest(store.state, store.catalog))
        for type in [DynamicTypeSize.large, .accessibility2] {
            let plate = NSHostingView(rootView: GameDialogPlate(dialog: OrderDecisions.cancel(request, state: store.state, catalog: store.catalog) {},
                                                                answer: { _ in })
                .frame(width: min(620, size.width - 28)).environment(\.dynamicTypeSize, type).environment(\.colorScheme, .dark))
            #expect(plate.fittingSize.width <= min(620, size.width - 28) + 1)
        }
    }
}

// MARK: Order numbers

/// An order number's draft, which the test can change from outside the field
/// as a quote button or a stepper elsewhere would.
@MainActor @Observable
private final class NumberDraft {
    var value: Int
    var bounds: ClosedRange<Int>
    /// Every value the field asked the draft to take, in order.
    var signed: [Int] = []
    init(_ value: Int, _ bounds: ClosedRange<Int>) { self.value = value; self.bounds = bounds }
}

private struct NumberProbe: View {
    let draft: NumberDraft
    var body: some View {
        VStack {
            OrderNumber(title: "Minimum net", detail: "Per flight · cr", value: draft.value, bounds: draft.bounds,
                        step: 25, key: "probe.number") { draft.signed.append($0); draft.value = $0 }
            // Somewhere for focus to go on Tab.
            TextField("Other", text: .constant("")).accessibilityIdentifier("probe.other")
        }
        .padding(12)
    }
}

/// A real order number in a key window off screen, driven with real key
/// presses: the focus lifecycle the Orders screen goes through.
@MainActor
private struct NumberWindow {
    let window: NSWindow
    let host: NSHostingView<AnyView>
    let draft: NumberDraft

    init(_ value: Int, _ bounds: ClosedRange<Int>) {
        draft = NumberDraft(value, bounds)
        host = NSHostingView(rootView: AnyView(NumberProbe(draft: draft).environment(\.colorScheme, .dark)))
        window = NSWindow(contentRect: CGRect(x: -6_000, y: -6_000, width: 460, height: 160), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        settle()
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    func settle() {
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// The order number's own text field, the first in the window.
    var field: NSTextField? {
        func first(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(first).first
        }
        return first(host)
    }

    /// The field's text as the captain sees it, mid-edit included.
    var text: String? {
        guard let field else { return nil }
        return (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
    }

    /// Clicks into the field, as a tap would: focus and nothing else.
    func focus() throws {
        let field = try #require(field)
        #expect(window.makeFirstResponder(field))
        settle()
    }

    func selectAll() {
        field?.currentEditor()?.selectAll(nil)
        settle()
    }

    /// Whether the order number's field has the keyboard.
    var editing: Bool {
        guard let editor = field?.currentEditor() else { return false }
        return window.firstResponder === editor
    }

    /// The element with this accessibility identifier, as an assistive
    /// client reads it: SwiftUI builds the tree only for one.
    private func element<Result>(_ id: String, _ use: (NSObject?, (NSObject, String) -> Any?) -> Result) -> Result {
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
            if read(object, "accessibilityIdentifier") as? String == id { return object }
            return ((read(object, "accessibilityChildren") as? [Any]) ?? []).lazy.compactMap(find).first
        }
        var found = find(host)
        for _ in 0..<5 where found == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            found = find(host)
        }
        return use(found, read)
    }

    /// The cue under the title after a malformed entry, nil when none shows.
    var cue: String? {
        element("probe.number.cue") { found, read in
            found.flatMap { object in
                [read(object, "accessibilityValue"), read(object, "accessibilityLabel")]
                    .compactMap { $0 as? String }.first { !$0.isEmpty }
            }
        }
    }

    /// A real mouse click in the middle of the element with this
    /// accessibility identifier, as on the stepper keys.
    func click(_ id: String) throws {
        let frame = try #require(element(id) { found, read in
            (found.flatMap { read($0, "accessibilityFrame") } as? NSValue)?.rectValue
        })
        let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil,
                                                        eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
        settle()
    }

    /// Pastes over the selection, as Edit > Paste would.
    func paste(_ text: String) {
        (field?.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        settle()
    }

    func press(_ characters: String, _ code: UInt16) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { continue }
            if type == .keyUp || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
        settle()
    }

    /// Types each character as its own key press.
    func type(_ keys: String) {
        let codes: [Character: UInt16] = ["0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26,
                                          "8": 28, "9": 25, ".": 47, "-": 27, "O": 31, ",": 43, " ": 49, "e": 14]
        for key in keys { press(String(key), codes[key] ?? 0) }
    }

    func returnKey() { press("\r", 36) }
    func tab() { press("\t", 48) }
    func backspace() { press("\u{7f}", 51) }
}

/// Typing into an order's numbers: a focus, Tab or Return never changes an
/// order, a cleared field keeps its value until a replacement arrives, and
/// the draft holds exactly what the field will sign.
@MainActor @Suite(.serialized)
struct OrderNumberEntryTests {
    private let money = 1...999_999

    // MARK: The entry, deterministically

    @Test func focusAndCommitWithoutTypingChangeNothing() {
        for (value, bounds) in [(50, 1...999_999), (483, 0...999_999), (2, 0...3), (30, 0...StandingOrders.waitLimit),
                                (12, 1...StandingOrders.tripLimit), (0, 0...999_999)] {
            var entry = OrderNumberEntry()
            // The field reporting what it shows, as it may on focus or end editing.
            #expect(entry.edit(String(value), value: value, bounds: bounds) == nil)
            #expect(!entry.editing && entry.display(value) == String(value))
            #expect(entry.commit(value: value, bounds: bounds) == nil)
            #expect(entry.pending(value: value, bounds: bounds) == nil)
        }
    }

    @Test func clearingKeepsTheValueUntilAReplacementArrives() {
        var entry = OrderNumberEntry()
        #expect(entry.edit("", value: 50, bounds: money) == nil, "An emptied minimum is not a minimum of 1")
        #expect(entry.editing && entry.display(50) == "")
        #expect(entry.target(value: 50, bounds: money) == 50)
        #expect(entry.commit(value: 50, bounds: money) == nil)
        #expect(entry.display(50) == "50")

        // Backspacing through valid numbers to nothing restores the value the edit opened with.
        var reserve = OrderNumberEntry()
        var value = 483
        for (input, expected) in [("48", 48), ("4", 4), ("", 483)] {
            let signed = reserve.edit(input, value: value, bounds: 0...999_999)
            #expect(signed == expected)
            value = signed ?? value
        }
        #expect(value == 483, "A reserve cleared for retyping is never 0")
        // A unit alone keeps the value too, and says so.
        #expect(reserve.edit("cr", value: value, bounds: 0...999_999) == nil)
        #expect(reserve.commit(value: value, bounds: 0...999_999) == nil)
        #expect(reserve.cue == "Whole numbers · kept 483")
        #expect(entry.cue == nil, "Clearing alone needs no cue")
    }

    @Test func aValidEditSignsExactlyWhatWasTyped() {
        var entry = OrderNumberEntry()
        var value = 1_812
        var signed: [Int] = []
        for input in ["", "9", "95", "952"] {
            if let new = entry.edit(input, value: value, bounds: money) { signed.append(new); value = new }
            entry.follow(value, bounds: money)
            #expect(entry.display(value) == input, "No phantom prefix or stale digits")
        }
        #expect(signed == [9, 95, 952] && value == 952)
        #expect(entry.commit(value: value, bounds: money) == nil)
        #expect(entry.display(value) == "952")

        // A minimum still being typed reads as the bound, then as typed.
        var floor = OrderNumberEntry()
        var minimum = 200
        for (input, expected) in [("1", 50), ("10", 50), ("100", 100)] {
            minimum = floor.edit(input, value: minimum, bounds: 50...999) ?? minimum
            #expect(minimum == expected && floor.display(minimum) == input)
        }
    }

    @Test func onlyWholeNonnegativeNumbersAreRead() {
        let us = Locale(identifier: "en_US")
        for (text, number) in [("1812", 1_812), ("1,812 cr", 1_812), ("1 812", 1_812), (" 0042 ", 42), ("12cr", 12),
                               ("12 CR", 12), ("1,234,567", 1_234_567), ("000", 0), ("1\u{202F}812", 1_812),
                               ("1812\n", 1_812)] {
            #expect(OrderNumberEntry.read(text, locale: us) == .number(number), "\(text)")
        }
        for text in ["", "  ", "\n"] { #expect(OrderNumberEntry.read(text, locale: us) == .empty) }
        for text in ["125.50", "125.", "1O0", "-12", "+12", "1e3", "12,5", "1,8120", "18,12", ",812", "1,812,",
                     "1, 812", "1  812", "1.812", "٣٤", "1\u{0301}2", "cr", "12 cr cr", "$12", "0x10", "½",
                     "0,500", "00,812", "1’812"] {
            #expect(OrderNumberEntry.read(text, locale: us) == .malformed, "\(text)")
        }
        #expect(OrderNumberEntry.number("0", bounds: money) == 1, "Below the bound reads as the bound")
        #expect(OrderNumberEntry.number("125.50", bounds: money) == nil)
        #expect(OrderNumberEntry.number("12345678", bounds: money) == 999_999)
        #expect(OrderNumberEntry.number("99999999999999999999999", bounds: 0...Int.max) == Int.max)
        #expect(OrderNumberEntry.number(String(repeating: "0", count: 40) + "7", bounds: money) == 7)
    }

    /// Where the comma is the decimal mark it never groups, and the
    /// locale's own grouping, as the app shows credits, reads.
    @Test func groupingFollowsTheLocale() {
        let german = Locale(identifier: "de_DE")
        #expect(OrderNumberEntry.read("2,500", locale: german) == .malformed, "2,5 in Germany")
        #expect(OrderNumberEntry.read("1.812", locale: german) == .number(1_812))
        #expect(OrderNumberEntry.read("1 812 cr", locale: german) == .number(1_812))
        #expect(OrderNumberEntry.read("12.5", locale: german) == .malformed)
        let french = Locale(identifier: "fr_FR")
        #expect(OrderNumberEntry.read("2,500", locale: french) == .malformed)
        #expect(OrderNumberEntry.read(1_812.formatted(.number.locale(french)), locale: french) == .number(1_812))
        let swiss = Locale(identifier: "de_CH")
        #expect(OrderNumberEntry.read(1_812.formatted(.number.locale(swiss)), locale: swiss) == .number(1_812))
        #expect(OrderNumberEntry.read("2,500", locale: Locale(identifier: "en_US")) == .number(2_500))
    }

    /// Each of the captain's mistakes keeps the value the edit opened with,
    /// however many digits follow, until corrected.
    @Test(arguments: [("125.50", 1_812, 1...999_999, [1, 12, 125, 1_812]), ("1O0", 483, 0...999_999, [1, 483]),
                      ("-12", 50, 1...999_999, [Int]())])
    func aMalformedEditKeepsTheValueItOpenedWith(_ typed: String, _ value: Int, _ bounds: ClosedRange<Int>,
                                                 _ expected: [Int]) {
        var entry = OrderNumberEntry()
        var draft = value
        var signed: [Int] = []
        #expect(entry.edit("", value: draft, bounds: bounds) == nil)
        for count in 1...typed.count {
            if let new = entry.edit(String(typed.prefix(count)), value: draft, bounds: bounds) { signed.append(new); draft = new }
            entry.follow(draft, bounds: bounds)
        }
        #expect(signed == expected && draft == value)
        #expect(entry.display(draft) == typed, "The mistake stays visible while editing")
        #expect(entry.cue == "Whole numbers · kept \(value)")
        #expect(entry.commit(value: draft, bounds: bounds) == nil)
        #expect(entry.display(draft) == String(value) && entry.cue == "Whole numbers · kept \(value)")
        #expect(entry.commit(value: draft, bounds: bounds) == nil, "Focus leaving after Return")
        #expect(entry.cue == "Whole numbers · kept \(value)")
        // Correcting it reads again, and drops the cue.
        #expect(entry.edit("75", value: draft, bounds: bounds) == 75)
        #expect(entry.cue == nil)
    }

    @Test func theCueLastsUntilTheNextChange() {
        var entry = OrderNumberEntry()
        _ = entry.edit("9.5", value: 40, bounds: money)
        _ = entry.commit(value: 40, bounds: money)
        #expect(entry.cue != nil)
        #expect(entry.edit("40", value: 40, bounds: money) == nil, "An echo of the value isn't a change")
        #expect(entry.cue != nil)
        entry.follow(65, bounds: money)
        #expect(entry.cue == nil, "A step or a quote clears it")
        _ = entry.edit("x", value: 65, bounds: money)
        entry.close()
        #expect(entry.cue == nil && !entry.editing)
    }

    /// Two keystrokes before a redraw: the second edit sees a stale value,
    /// and still reaches the draft.
    @Test func keystrokesAheadOfTheRedrawEachReachTheDraft() {
        var entry = OrderNumberEntry()
        #expect(entry.edit("5", value: 50, bounds: money) == 5)
        #expect(entry.edit("50", value: 50, bounds: money) == 50, "Not lost against the stale 50")
        entry.follow(50, bounds: money)
        #expect(entry.editing && entry.display(50) == "50")
        #expect(entry.commit(value: 50, bounds: money) == nil)
    }

    @Test func pastTheMaximumShowsTheMaximum() {
        var wait = OrderNumberEntry()
        #expect(wait.edit("500", value: 30, bounds: 0...180) == 180)
        #expect(wait.display(180) == "180")
        #expect(wait.edit("1805", value: 180, bounds: 0...180) == nil)
        #expect(wait.display(180) == "180")
    }

    @Test func outsideChangesReplaceTheTextAndBoundsMoveAnOpenEdit() {
        var entry = OrderNumberEntry()
        #expect(entry.edit("95", value: 1_812, bounds: money) == 95)
        entry.follow(95, bounds: money)
        #expect(entry.editing, "Our own edit keeps the text")
        entry.follow(1_200, bounds: money)
        #expect(!entry.editing && entry.display(1_200) == "1200", "A quote or stepper shows what will be signed")
        #expect(entry.commit(value: 1_200, bounds: money) == nil)

        // An emptied field follows an outside change too, rather than restoring.
        var cleared = OrderNumberEntry()
        #expect(cleared.edit("", value: 50, bounds: money) == nil)
        cleared.follow(75, bounds: money)
        #expect(!cleared.editing && cleared.commit(value: 75, bounds: money) == nil)

        var fuel = OrderNumberEntry()
        #expect(fuel.edit("9", value: 2, bounds: 0...20) == 9)
        #expect(fuel.pending(value: 9, bounds: 0...5) == 5, "A tank shrinking under the edit")
        #expect(fuel.pending(value: 9, bounds: 0...20) == nil)
        #expect(fuel.rebound(value: 9, bounds: 0...5) == 5)
        #expect(fuel.display(5) == "5", "Shown as the draft holds it")
        fuel.follow(5, bounds: 0...5)
        #expect(fuel.editing, "Rebounding is the edit's own change")
        #expect(fuel.commit(value: 5, bounds: 0...5) == nil)
        #expect(fuel.pending(value: 5, bounds: 0...5) == nil, "Closed edits never move the value")

        // Cleared, a field keeps the value it opened with, unclamped.
        var tank = OrderNumberEntry()
        #expect(tank.edit("", value: 2, bounds: 0...3) == nil)
        #expect(tank.rebound(value: 2, bounds: 0...1) == nil, "Unedited values are never clamped")
        #expect(tank.commit(value: 2, bounds: 0...1) == nil)
    }

    /// A new cargo resets the quantity and its capacity together: the reset
    /// wins over digits typed for the old cargo, whichever handler runs first.
    @Test func anOutsideChangeWithNewBoundsWins() {
        var entry = OrderNumberEntry()
        #expect(entry.edit("40", value: 10, bounds: 1...50) == 40)
        #expect(entry.rebound(value: 1, bounds: 1...20) == nil)
        #expect(!entry.editing && entry.display(1) == "1")
        var other = OrderNumberEntry()
        #expect(other.edit("40", value: 10, bounds: 1...50) == 40)
        other.follow(1, bounds: 1...50)
        #expect(other.rebound(value: 1, bounds: 1...20) == nil && !other.editing)
    }

    @Test func stepsAndStoredValuesAreSafeAtIntsExtremes() {
        #expect(OrderNumberEntry.stepped(Int.max, by: 100, bounds: money) == 999_999)
        #expect(OrderNumberEntry.stepped(Int.min, by: -25, bounds: money) == 1)
        #expect(OrderNumberEntry.stepped(Int.max, by: 1, bounds: 0...Int.max) == Int.max)
        #expect(OrderNumberEntry.stepped(Int.min, by: -1, bounds: Int.min...0) == Int.min)
        #expect(OrderNumberEntry.stepped(50, by: -25, bounds: money) == 25)
        #expect(OrderNumberEntry.stepped(10, by: -25, bounds: money) == 1)
        for value in [Int.max, Int.min] {
            var entry = OrderNumberEntry()
            #expect(entry.edit(String(value), value: value, bounds: money) == nil)
            #expect(entry.commit(value: value, bounds: money) == nil, "Stored values outside bounds stay until edited")
        }
    }

    // MARK: The real field

    /// Tap, then Return or Tab, on each of the standing order's numbers.
    @Test(arguments: [(50, 1...999_999), (483, 0...999_999), (2, 0...3), (30, 0...StandingOrders.waitLimit),
                      (12, 1...StandingOrders.tripLimit)])
    func tappingThenLeavingNeverChangesTheOrder(_ value: Int, _ bounds: ClosedRange<Int>) throws {
        let desk = NumberWindow(value, bounds)
        defer { desk.close() }
        try desk.focus()
        #expect(desk.text == String(value), "Focus shows the value, not an empty entry")
        #expect(desk.editing, "The tap took the keyboard")
        desk.returnKey()
        try desk.focus()
        desk.tab()
        #expect(!desk.editing, "Tab moved on")
        try desk.focus()
        desk.window.makeFirstResponder(nil)
        desk.settle()
        #expect(desk.draft.signed.isEmpty && desk.draft.value == value)
        #expect(desk.text == String(value))
    }

    @Test func typingAReplacementSignsWhatWasTyped() throws {
        let desk = NumberWindow(1_812, money)
        defer { desk.close() }
        try desk.focus()
        desk.selectAll()
        desk.type("952")
        #expect(desk.text == "952" && desk.draft.value == 952)
        #expect(desk.draft.signed == [9, 95, 952], "No phantom prefix, no lower bound on the way")
        desk.returnKey()
        #expect(desk.draft.value == 952 && desk.text == "952")
        #expect(desk.draft.signed == [9, 95, 952], "Return signs nothing new")
    }

    @Test func clearingAndLeavingKeepsTheValue() throws {
        let desk = NumberWindow(50, money)
        defer { desk.close() }
        try desk.focus()
        desk.selectAll()
        desk.backspace()
        #expect(desk.text == "" && desk.draft.value == 50)
        desk.returnKey()
        #expect(desk.draft.signed.isEmpty && desk.draft.value == 50 && desk.text == "50")
    }

    @Test func aMinimumStillBeingTypedCommitsAtTheBound() throws {
        let desk = NumberWindow(200, 50...999)
        defer { desk.close() }
        try desk.focus()
        desk.selectAll()
        desk.type("1")
        #expect(desk.text == "1" && desk.draft.value == 50)
        desk.type("00")
        #expect(desk.text == "100" && desk.draft.value == 100)
        desk.selectAll()
        desk.type("1")
        desk.returnKey()
        #expect(desk.draft.value == 50 && desk.text == "50")
        #expect(desk.draft.signed == [50, 100, 50])
    }

    /// A stepper key pressed mid-edit, cleared or typed, signs the step.
    @Test func aStepperPressMidEditSignsTheStep() throws {
        let desk = NumberWindow(50, money)
        defer { desk.close() }
        try desk.focus()
        desk.selectAll()
        desk.backspace()
        try desk.click("probe.number.plus")
        #expect(desk.draft.value == 75 && desk.draft.signed == [75])
        #expect(desk.text == "75")
        desk.returnKey()
        #expect(desk.draft.value == 75 && desk.draft.signed == [75])

        try desk.focus()
        desk.selectAll()
        desk.type("9")
        try desk.click("probe.number.plus")
        #expect(desk.draft.value == 34 && desk.text == "34")
        desk.tab()
        #expect(desk.draft.value == 34 && desk.draft.signed == [75, 9, 34])
    }

    /// The second black-box script: select all, type a mistake, Return.
    @Test(arguments: [("125.50", 1_812, 1...999_999, [1, 12, 125, 1_812]), ("1O0", 483, 0...999_999, [1, 483]),
                      ("-12", 50, 1...999_999, [Int]())])
    func aMalformedEntryRevertsOnReturn(_ typed: String, _ value: Int, _ bounds: ClosedRange<Int>,
                                        _ expected: [Int]) throws {
        let desk = NumberWindow(value, bounds)
        defer { desk.close() }
        try desk.focus()
        desk.selectAll()
        desk.type(typed)
        #expect(desk.text == typed && desk.draft.value == value)
        #expect(desk.cue == "Whole numbers · kept \(value)")
        desk.returnKey()
        #expect(desk.draft.value == value && desk.draft.signed == expected)
        #expect(desk.text == String(value) && desk.cue == "Whole numbers · kept \(value)")
        // Focus and leave again: the cue goes, the value holds and nothing is signed.
        try desk.focus()
        #expect(desk.cue == nil && desk.text == String(value))
        desk.tab()
        #expect(desk.draft.value == value && desk.draft.signed == expected)
    }

    @Test func aMalformedEntryRevertsWhenFocusMoves() throws {
        let desk = NumberWindow(1_812, money)
        defer { desk.close() }
        try desk.focus()
        desk.selectAll()
        desk.type("12.5")
        desk.tab()
        #expect(!desk.editing && desk.draft.value == 1_812 && desk.text == "1812")
        #expect(desk.cue == "Whole numbers · kept 1812")
        // Back in, a valid number signs and clears the cue.
        try desk.focus()
        desk.selectAll()
        desk.type("952")
        #expect(desk.draft.value == 952 && desk.cue == nil)
        desk.returnKey()
        #expect(desk.draft.value == 952 && desk.text == "952")
    }

    @Test func correctingAMistakeReadsAgain() throws {
        let desk = NumberWindow(1_812, money)
        defer { desk.close() }
        try desk.focus()
        desk.selectAll()
        desk.type("125.50")
        #expect(desk.draft.value == 1_812)
        for _ in 0..<3 { desk.backspace() }
        #expect(desk.text == "125" && desk.draft.value == 125 && desk.cue == nil)
        desk.returnKey()
        #expect(desk.draft.value == 125 && desk.draft.signed == [1, 12, 125, 1_812, 125])
    }

    @Test func aStepAfterAMistakeStepsFromTheKeptValue() throws {
        let desk = NumberWindow(50, money)
        defer { desk.close() }
        try desk.focus()
        desk.selectAll()
        desk.type("-12")
        try desk.click("probe.number.plus")
        #expect(desk.draft.value == 75 && desk.text == "75" && desk.cue == nil)
        desk.returnKey()
        #expect(desk.draft.signed == [75])
    }

    @Test func groupedPastesAreRead() throws {
        let desk = NumberWindow(483, money)
        defer { desk.close() }
        try desk.focus()
        desk.selectAll()
        desk.paste("1 812 cr")
        #expect(desk.draft.value == 1_812 && desk.cue == nil)
        desk.returnKey()
        #expect(desk.draft.value == 1_812 && desk.text == "1812")
        try desk.focus()
        desk.selectAll()
        desk.paste("1.812,50")
        #expect(desk.draft.value == 1_812)
        desk.returnKey()
        #expect(desk.draft.value == 1_812 && desk.cue == "Whole numbers · kept 1812")
        #expect(desk.draft.signed == [1_812])
    }

    @Test func anOutsideChangeWhileFocusedShowsAndKeepsTheNewValue() throws {
        let desk = NumberWindow(1_812, money)
        defer { desk.close() }
        try desk.focus()
        desk.selectAll()
        desk.type("9")
        #expect(desk.draft.value == 9)
        desk.draft.value = 1_200
        desk.settle()
        #expect(desk.text == "1200")
        desk.returnKey()
        #expect(desk.draft.value == 1_200 && desk.draft.signed == [9])

        // Bounds moving under an open edit clamp it at once.
        try desk.focus()
        desk.selectAll()
        desk.type("900")
        #expect(desk.draft.value == 900)
        desk.draft.bounds = 1...300
        desk.settle()
        #expect(desk.draft.value == 300 && desk.text == "300")
        desk.tab()
        #expect(desk.draft.value == 300 && desk.draft.signed.last == 300)
    }
}
