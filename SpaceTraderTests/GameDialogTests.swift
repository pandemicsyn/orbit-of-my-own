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

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")

/// What the test views record of each answer.
@MainActor @Observable
private final class Log {
    var events: [String] = []
    var item: Int?
    var second: Int?
    var binding: Binding<Int?> { Binding(get: { self.item }, set: { self.item = $0 }) }
    var secondBinding: Binding<Int?> { Binding(get: { self.second }, set: { self.second = $0 }) }
}

/// A control that asks, beside one that must go inert while it asks. Both
/// sit at the top left, outside the centered plate.
private struct Asking: View {
    let log: Log
    var covered = false
    var followUp = false
    var askAgain = false
    var removed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Button { log.events.append("beneath") } label: { Color.gray.frame(width: 120, height: 40) }
                .buttonStyle(.plain)
                .keyboardShortcut("b", modifiers: .command)
            if !removed {
            Button { log.item = 7 } label: { Color.gray.frame(width: 120, height: 40) }
                .buttonStyle(.plain)
                .gameDialog(item: log.binding, onDismiss: { log.events.append("dismissed") }) { value in
                    GameDialog("Sell \(value)?", department: "Test desk", identifier: "test.plate", actions: [
                        GameDialogAction("Spend", id: "test.spend", role: .destructive) { log.events.append("spend \(value)") },
                        GameDialogAction("Act", id: "test.act", role: .primary) {
                            log.events.append("act \(value)")
                            if followUp && value < 9 { log.item = value + 1 }
                            if askAgain && log.events.count < 2 { log.item = value }
                        },
                    ], cancel: GameDialogCancel(id: "test.cancel") { log.events.append("cancel \(value)") })
                }
            }
            Color.clear.frame(width: 10, height: 10)
                .gameDialog(item: log.secondBinding) { value in
                    GameDialog("Second \(value)?", department: "Other desk", actions: [
                        GameDialogAction("Go", id: "test.second", role: .primary) { log.events.append("second \(value)") },
                    ], cancel: GameDialogCancel { log.events.append("second cancel") })
                }
            Spacer()
        }
        .padding(20)
        .frame(width: 900, height: 640, alignment: .topLeading)
        .gameSurface(active: !covered)
        .gameDialogHost()
    }
}

/// A workspace whose contents ask their own decision.
private struct Nested: View {
    let log: Log
    var claimsEscape = false
    @State private var open = true
    @State private var inner = false

    var body: some View {
        Color.clear
            .gameWorkspace(isPresented: $open, onDismiss: { log.events.append("workspace closed") }) {
                GameWorkspace("Ship plans", department: "Hangar", identifier: "test.workspace") {
                    Button { log.events.append("open inner"); inner = true } label: {
                        Color.gray.opacity(0.3).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .buttonStyle(.plain)
                    .gameWorkspaceClaimsEscape(claimsEscape)
                    .gameDialog(isPresented: $inner) {
                        GameDialog("Review refit?", department: "Hangar", identifier: "test.inner", actions: [
                            GameDialogAction("Review", id: "test.inner.go", role: .primary) { log.events.append("inner") },
                        ], cancel: GameDialogCancel { log.events.append("inner cancel") })
                    }
                }
            }
            .frame(width: 1_140, height: 780)
            .gameDialogHost()
    }
}

/// One window at a time: the tests send real clicks and keys by position.
@MainActor @Suite(.serialized)
struct GameDialogTests {
    // MARK: A real window and real events

    private func window(_ view: some View, size: CGSize) -> (NSWindow, NSHostingView<AnyView>) {
        let host = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        settle(host)
        #expect(window.contentView === host)
        return (window, host)
    }

    /// Long enough to draw, and for a plate to take its keys with time to
    /// spare over `GameKeyTiming.reading`.
    private func settle(_ host: NSView) {
        for _ in 0..<8 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
    }

    /// A click at a point measured from the window's top left.
    private func click(_ x: CGFloat, _ y: CGFloat, in window: NSWindow, settling: Bool = true) {
        let point = CGPoint(x: x, y: window.contentLayoutRect.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: 1, pressure: 1)
            if let event { window.sendEvent(current(event)) }
        }
        if settling, let view = window.contentView { settle(view) }
    }

    /// The event as the app's current one, as when it comes off the queue.
    private func current(_ event: NSEvent) -> NSEvent {
        NSApp.postEvent(event, atStart: true)
        return NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: event.type), until: Date(),
                               inMode: .default, dequeue: true) ?? event
    }

    /// Lets a few frames draw without giving a new plate time to read.
    private func glance(_ window: NSWindow) {
        for _ in 0..<3 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private enum Key {
        case escape, enter, command(String)
    }

    /// `at` stamps the press at a given moment instead of now.
    @discardableResult
    private func press(_ key: Key, in window: NSWindow, settling: Bool = true, held: Bool = false,
                       at stamp: TimeInterval? = nil) -> TimeInterval {
        let time = stamp ?? ProcessInfo.processInfo.systemUptime
        let (characters, code, flags): (String, UInt16, NSEvent.ModifierFlags) = switch key {
        case .escape: ("\u{1b}", 53, [])
        case .enter: ("\r", 36, [])
        case .command(let letter): (letter, 11, .command)
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                               timestamp: time,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: held && type == .keyDown,
                                               keyCode: code)
            else { continue }
            let now = current(event)
            if type == .keyUp || !window.performKeyEquivalent(with: now) { window.sendEvent(now) }
        }
        if settling, let view = window.contentView { settle(view) }
        return time
    }

    // MARK: Mechanics

    /// The ask key, the inert key beneath and the scrim, by position.
    private let beneath = (x: CGFloat(80), y: CGFloat(40))
    private let ask = (x: CGFloat(80), y: CGFloat(100))

    @Test func theGameIsLiveWithoutAPlate() throws {
        let log = Log()
        let (window, _) = window(Asking(log: log), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(beneath.x, beneath.y, in: window)
        press(.command("b"), in: window)
        #expect(log.events == ["beneath", "beneath"], "Clicks and shortcuts reach the test controls")
    }

    @Test func clicksAndShortcutsNeverReachTheGameBeneathAPlate() throws {
        let log = Log()
        let (window, _) = window(Asking(log: log), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        #expect(log.item == 7)
        click(beneath.x, beneath.y, in: window)
        click(ask.x, ask.y, in: window)
        press(.command("b"), in: window)
        #expect(log.events.isEmpty, "The dimmed dock absorbed every click and shortcut")
        #expect(log.item == 7)
        press(.enter, in: window)
        #expect(log.events == ["act 7", "dismissed"])
        click(beneath.x, beneath.y, in: window)
        #expect(log.events.last == "beneath", "The game is live again")
    }

    @Test func aRepeatedKeyActsOnceOnTheItemShown() throws {
        let log = Log()
        let (window, _) = window(Asking(log: log), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        // Two Returns before the window redraws.
        press(.enter, in: window, settling: false)
        press(.enter, in: window)
        #expect(log.events == ["act 7", "dismissed"])
        #expect(log.item == nil)
    }

    /// Two quick Returns: the first answers the question shown, the second
    /// lands on the follow-up before it could be read and answers nothing.
    /// The follow-up takes the next considered Return.
    @Test func aQuickSecondReturnNeverAnswersTheFollowUp() throws {
        let log = Log()
        let (window, _) = window(Asking(log: log, followUp: true), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        let first = press(.enter, in: window, settling: false)
        glance(window)
        #expect(log.item == 8, "The follow-up is up")
        // Pressed a tenth of a second after the first, handled once the
        // follow-up is up, however long the redraw took.
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        press(.enter, in: window, settling: false, at: first + 0.1)
        glance(window)
        #expect(log.events == ["act 7"], "The second Return didn't answer the follow-up")
        settle(window.contentView!)
        press(.enter, in: window)
        #expect(log.events == ["act 7", "act 8"])
        #expect(log.item == 9)
    }

    /// A held Return repeats; no repeat answers a plate, however long it
    /// has been up. Escape is never held off.
    @Test func aHeldReturnNeverAnswersAPlate() throws {
        let log = Log()
        let (window, _) = window(Asking(log: log, followUp: true), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        press(.enter, in: window, held: true)
        press(.enter, in: window, held: true)
        #expect(log.events.isEmpty && log.item == 7)
        press(.enter, in: window)
        #expect(log.events == ["act 7"] && log.item == 8)
        press(.enter, in: window, held: true)
        #expect(log.events == ["act 7"], "Holding Return after answering doesn't answer the follow-up")
        press(.escape, in: window, settling: false)
        #expect(log.events == ["act 7", "cancel 8", "dismissed"], "Escape answers at once")
    }

    /// The last plate fading out answers nothing, and an older plate that
    /// comes back into view takes a moment before its keys answer.
    @Test func aFadingOrUncoveredPlateTakesNoHastyReturn() throws {
        let log = Log()
        let (window, _) = window(Asking(log: log), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        log.second = 4
        settle(window.contentView!)
        let first = press(.enter, in: window, settling: false)
        glance(window)
        #expect(log.events == ["second 4"])
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        press(.enter, in: window, settling: false, at: first + 0.1)
        glance(window)
        #expect(log.events == ["second 4"] && log.item == 7, "The uncovered plate held off the quick Return")
        settle(window.contentView!)
        press(.enter, in: window, settling: false)
        glance(window)
        #expect(log.events == ["second 4", "act 7", "dismissed"])
        press(.enter, in: window)
        #expect(log.events == ["second 4", "act 7", "dismissed"], "The fading plate answered nothing")
    }

    /// Return never answers a plate whose only choice is destructive.
    @Test func returnNeverAnswersADestructiveOnlyPlate() throws {
        let log = Log()
        log.item = 2
        let scene = Color.black
            .gameDialog(item: log.binding) { count in
                GameDialog("Drop \(count) stops?", department: "Flight", identifier: "test.drop", actions: [
                    GameDialogAction("Drop \(count) stops", id: "test.drop.go", role: .destructive) { log.events.append("dropped") },
                ], cancel: GameDialogCancel("Keep them") { log.events.append("kept") })
            }
            .frame(width: 900, height: 640)
            .gameDialogHost()
        let (window, _) = window(scene, size: CGSize(width: 900, height: 640))
        defer { window.close() }
        press(.enter, in: window)
        press(.enter, in: window)
        #expect(log.events.isEmpty && log.item == 2, "Return never answers a destructive key")
        press(.escape, in: window)
        #expect(log.events == ["kept"] && log.item == nil)
    }

    @Test func aHastyPressIsOnlyARepeatOrOneBeforeThePlateCouldBeRead() throws {
        func key(at time: TimeInterval, repeating: Bool = false) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: time, windowNumber: 0,
                             context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeating,
                             keyCode: 36)
        }
        func click(at time: TimeInterval, count: Int) -> NSEvent? {
            NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: time, windowNumber: 0,
                               context: nil, eventNumber: 0, clickCount: count, pressure: 1)
        }
        func release(at time: TimeInterval, code: UInt16 = 36) -> NSEvent? {
            NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: time, windowNumber: 0,
                             context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false,
                             keyCode: code)
        }
        // The plate came up at 10 on the Return pressed at 9.9.
        let up = try #require(key(at: 9.9).map(GameKeyTiming.Moment.init))
        #expect(!GameKeyTiming.hasty(nil, upSince: 10, whenUp: up))
        #expect(GameKeyTiming.hasty(key(at: 10.1), upSince: 10, whenUp: up), "Too soon to read")
        #expect(GameKeyTiming.hasty(key(at: 9.95), upSince: 10, whenUp: up),
                "Typed before the plate was up and handled after it, however late")
        #expect(!GameKeyTiming.hasty(key(at: 10.3), upSince: 10, whenUp: up))
        #expect(GameKeyTiming.hasty(key(at: 30, repeating: true), upSince: 10, whenUp: up), "A held key")
        #expect(!GameKeyTiming.hasty(key(at: 9.9), upSince: 10, whenUp: up),
                "Nothing typed since: an accessibility action acts at once")
        #expect(!GameKeyTiming.hasty(release(at: 10.05), upSince: 10, whenUp: up),
                "Only the release of the Return that brought the plate: an accessibility action acts at once")
        #expect(GameKeyTiming.hasty(release(at: 10.05, code: 49), upSince: 10, whenUp: up), "A quick Space")
        #expect(!GameKeyTiming.hasty(click(at: 10.3, count: 2), upSince: 10, whenUp: up),
                "A plate the keyboard brought: a run of clicks began on it")
        // A plate a click brought at 9.9.
        let clicked = try #require(click(at: 9.9, count: 1).map(GameKeyTiming.Moment.init))
        let interval = NSEvent.doubleClickInterval
        #expect(GameKeyTiming.hasty(click(at: 9.9 + interval + 0.1, count: 2), upSince: 10, whenUp: clicked),
                "The second click of a double-click begun on the plate before, held briefly")
        let doubled = try #require(click(at: 9.9, count: 2).map(GameKeyTiming.Moment.init))
        #expect(GameKeyTiming.hasty(click(at: 9.9 + interval, count: 3), upSince: 10, whenUp: doubled),
                "The next click after a double-click that brought the plate")
        let released = try #require(release(at: 9.9, code: 49).map(GameKeyTiming.Moment.init))
        #expect(GameKeyTiming.hasty(click(at: 10.3, count: 2), upSince: 10, whenUp: released),
                "Brought by a release: a second click that could have begun before is held off")
        #expect(!GameKeyTiming.hasty(click(at: 9.9 + interval + 0.4, count: 3), upSince: 10, whenUp: clicked),
                "Clicking on and on is meant for this plate")
        #expect(!GameKeyTiming.hasty(click(at: 9.9 + interval * 2 + 0.5, count: 2), upSince: 10, whenUp: clicked),
                "A new run of clicks after the plate came up")
        #expect(GameKeyTiming.hasty(click(at: 10.3, count: 2), upSince: 10, whenUp: nil),
                "Brought by neither: a second click that could have begun before is held off")
        #expect(!GameKeyTiming.hasty(click(at: 10 + interval + 0.3, count: 2), upSince: 10, whenUp: nil))
    }

    @Test func escapeRunsOnlyTheCancel() throws {
        let log = Log()
        let (window, _) = window(Asking(log: log), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        press(.escape, in: window)
        press(.escape, in: window)
        #expect(log.events == ["cancel 7", "dismissed"])
        #expect(log.item == nil)
    }

    @Test func aFollowUpIsANewPlateForTheNewItem() throws {
        let log = Log()
        let (window, _) = window(Asking(log: log, followUp: true), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        press(.enter, in: window)
        #expect(log.item == 8)
        press(.enter, in: window)
        press(.enter, in: window)
        press(.enter, in: window)
        #expect(log.events == ["act 7", "act 8", "act 9", "dismissed"])
    }

    @Test func askingAgainForAnEqualItemIsAFreshPlate() throws {
        let log = Log()
        let (window, _) = window(Asking(log: log, askAgain: true), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        press(.enter, in: window)
        #expect(log.item == 7, "The action asked the same question again")
        press(.enter, in: window)
        #expect(log.events == ["act 7", "act 7", "dismissed"])
        #expect(log.item == nil)
    }

    @Test func anAcknowledgmentAnswersReturnAndEscape() throws {
        let log = Log()
        log.item = 1
        let scene = Color.black
            .gameDialog(item: log.binding, onDismiss: { log.events.append("dismissed") }) { _ in
                .notice("Plan unchanged", department: "Flight", message: "The ship or port changed since this question.",
                        refusal: true)
            }
            .frame(width: 900, height: 640)
            .gameDialogHost()
        let (window, _) = window(scene, size: CGSize(width: 900, height: 640))
        defer { window.close() }
        press(.enter, in: window)
        #expect(log.item == nil && log.events == ["dismissed"])
        log.item = 2
        settle(window.contentView!)
        press(.escape, in: window)
        #expect(log.item == nil && log.events == ["dismissed", "dismissed"])
    }

    @Test func removingTheAskingViewTakesItsQuestionAway() throws {
        let log = Log()
        let (window, host) = window(Asking(log: log), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        #expect(log.item == 7)
        host.rootView = AnyView(Asking(log: log, removed: true).environment(\.colorScheme, .dark))
        settle(host)
        #expect(log.item == nil && log.events == ["dismissed"])
        host.rootView = AnyView(Asking(log: log).environment(\.colorScheme, .dark))
        settle(host)
        press(.enter, in: window)
        #expect(log.events == ["dismissed"], "The question doesn't come back with the view")
    }

    @Test func aNewerQuestionSitsAboveAnOlderOneAndHandsBack() throws {
        let log = Log()
        let (window, _) = window(Asking(log: log), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        log.second = 4
        settle(window.contentView!)
        press(.enter, in: window)
        #expect(log.events == ["second 4"], "Return answered only the newest plate")
        #expect(log.item == 7, "The older plate is still open")
        press(.escape, in: window)
        #expect(log.events == ["second 4", "cancel 7", "dismissed"])
    }

    @Test func aWorkspaceThatClaimsEscapeKeepsIt() throws {
        let log = Log()
        let (window, _) = window(Nested(log: log, claimsEscape: true), size: CGSize(width: 1_140, height: 780))
        defer { window.close() }
        press(.escape, in: window)
        #expect(log.events.isEmpty, "The contents kept Escape")
        click(570, 420, in: window)
        press(.escape, in: window)
        #expect(log.events == ["open inner", "inner cancel"], "A decision above still answers Escape")
    }

    @Test func coveringTheAskingSurfaceWithdrawsTheRequestWithoutActing() throws {
        let log = Log()
        let (window, host) = window(Asking(log: log), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        click(ask.x, ask.y, in: window)
        #expect(log.item == 7)
        host.rootView = AnyView(Asking(log: log, covered: true).environment(\.colorScheme, .dark))
        settle(host)
        #expect(log.item == nil && log.events == ["dismissed"])
        press(.enter, in: window)
        press(.escape, in: window)
        #expect(log.events == ["dismissed"], "Nothing answers a withdrawn plate")
    }

    @Test func aWorkspaceHostsItsOwnDecisionAboveIt() throws {
        let log = Log()
        let (window, _) = window(Nested(log: log), size: CGSize(width: 1_140, height: 780))
        defer { window.close() }
        click(570, 420, in: window)
        #expect(log.events == ["open inner"])
        click(570, 160, in: window)
        #expect(log.events == ["open inner"], "The workspace is inactive beneath its decision")
        press(.escape, in: window)
        #expect(log.events == ["open inner", "inner cancel"], "Escape answers only the top plate")
        click(570, 420, in: window)
        press(.enter, in: window)
        #expect(log.events.suffix(2) == ["open inner", "inner"])
        press(.escape, in: window)
        #expect(log.events.last == "workspace closed")
        press(.escape, in: window)
        press(.enter, in: window)
        #expect(log.events.filter { $0 == "workspace closed" }.count == 1, "A closed workspace answers nothing")
    }

    // MARK: The boarding decision

    private func career() throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: nil, clock: StillClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        return store
    }

    private func dock(_ store: GameStore, size: CGSize = CGSize(width: 1_140, height: 704),
                      plan: @escaping (PlannerIntent) -> Void = { _ in }) throws -> Dock {
        let station = try #require(store.state.player.currentStation.flatMap { store.catalog.stations[$0] })
        let layout = StationLayout(size: size, sizeClass: .regular, folded: false, largeText: false)
        return Dock(store: store, station: station, ship: try #require(store.state.player.boardedShip),
                    layout: layout, assistance: nil, show: { _ in }, service: { _ in }, reviewJob: { _ in },
                    trade: { _ in }, plan: plan, feedback: { _ in })
    }

    /// The outlook the live prompt resolves.
    private func outlook(dock: Dock, intent: CabinIntent) -> BoardingOutlook {
        BoardingOutlook.resolve(BoardingOutlook.Inputs(dock: dock, intent: intent), dock: dock)
    }

    private func nell(_ store: GameStore) throws -> CabinIntent {
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { $0.id == mars })
        let party = try #require(gate.parties.first { $0.lead.name == "Nell Ward" })
        return CabinIntent(route: mars, cabin: try #require(gate.reserving([party.id])), boardingTime: nil,
                           burn: .economy, picked: false)
    }

    @Test func nellsBoardingDecisionKeepsTheGatesSemantics() throws {
        let store = try career()
        #expect(store.state.player.currentStation == ceres)
        var planned: [PlannerIntent] = []
        let dock = try dock(store) { planned.append($0) }
        let intent = try nell(store)
        let cabin = try #require(intent.cabin)
        let clock = ContinuousClock()
        var outlook = BoardingOutlook.unchanged
        let elapsed = clock.measure { outlook = self.outlook(dock: dock, intent: intent) }
        #expect(elapsed < .milliseconds(250), "The pure proposal is cheap enough to resolve on a change")
        #expect(outlook == .starts(route: [ceres, mars]))
        #expect(outlook.summary(to: mars, catalog: store.catalog) == "Starts a plan: Ceres → Mars.")
        let dialog = BoardingDecision.dialog(dock: dock, intent: intent, outlook: outlook)
        #expect(cabin.fare == 595, "Seed 31 posts Nell at 595 cr")
        #expect(BoardingDecision.fare(cabin).base == "595 cr")
        #expect(BoardingDecision.fare(cabin).bonus == "+\(cabin.bonus.credits) if you land by \(GameTimeText.stamp(cabin.priorityBy))")
        #expect(dialog.title == "Add Nell Ward for Mars?")
        #expect(dialog.department == "Passenger gate · Ceres")
        #expect(dialog.identifier == "cabin.prompt" && dialog.cancel.id == "cabin.prompt.cancel")
        #expect(dialog.actions.map(\.id) == ["cabin.prompt.add", "cabin.prompt.skip"])
        #expect(dialog.actions.map(\.role) == [.primary, .standard], "Nothing destructive answers Return")
        #expect(dialog.actions[0].title == "Add 1 passenger and review", "Add is promised only when adding is next")
        #expect(BoardingDecision.parties(cabin) == "Postmistress · alone · carry-on", "The title already names her")
        let terms = BoardingDecision.terms(cabin, boarding: nil)
        #expect(terms == "Boards when you depart. Leave by \(GameTimeText.stamp(cabin.closesAt)). Paid on landing by \(GameTimeText.stamp(cabin.dueAt)); later, they ride free.")
        // Before the outlook is resolved the key promises nothing.
        #expect(BoardingDecision.dialog(dock: dock, intent: intent, outlook: nil).actions[0].title == "Review in Flight")

        dialog.actions[0].perform()
        dialog.actions[1].perform()
        dialog.cancel.perform()
        #expect(planned.count == 2)
        #expect(planned.first?.destination == mars && planned.first?.cabin == cabin && planned.first?.boardingTime == nil)
        #expect(planned.last?.destination == nil && planned.last?.cabin == nil)
        #expect(store.voyageDraft == nil, "Building and answering the plate edits nothing by itself")
    }

    /// Every party reads its own fare, and the plan line follows the same
    /// proposal Flight will make.
    @Test func otherPartiesAndPlansReadTheirOwnTerms() throws {
        let store = try career()
        let dock = try dock(store)
        let gates = store.state.passengerOffers(catalog: store.catalog)
        let fares = Set(gates.flatMap(\.parties).map(\.fare))
        #expect(fares.count > 1, "The fixture posts more than one fare")
        for gate in gates {
            for party in gate.parties {
                let cabin = try #require(gate.reserving([party.id]))
                #expect(BoardingDecision.fare(cabin).base == party.fare.credits)
            }
        }
        // A plan with signed-at-departure work to Vesta: adding Nell for
        // Mars is a choice Flight asks about, never a silent rewrite.
        let ship = try #require(store.state.player.activeShip)
        let water = CommodityID(rawValue: "commodity.water")
        let job = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(job.best))) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let planned = try self.dock(store)
        let asked = try nell(store)
        var outlook = BoardingOutlook.unchanged
        let elapsed = ContinuousClock().measure { outlook = self.outlook(dock: planned, intent: asked) }
        #expect(elapsed < .milliseconds(250), "The choice path is cheap enough to resolve on a change")
        guard case .options(.destination, _, _) = outlook else { Issue.record("Flight offers choices: \(outlook)"); return }
        let impact = outlook.summary(to: mars, catalog: store.catalog)
        #expect(impact == "Plan flies Ceres → Vesta. Flight offers ways to add Mars.", "\(impact)")
        // The real Ceres water to Vesta + Nell for Mars case: Add doesn't
        // add yet, it opens Flight's choices, and the key says so.
        let dialog = BoardingDecision.dialog(dock: planned, intent: asked, outlook: outlook)
        #expect(dialog.actions.first?.id == "cabin.prompt.add")
        #expect(dialog.actions.first?.title == "Review route options")
        #expect(dialog.actions.first?.help?.contains("stays as it is") == true)
        // The live prompt resolves the same outlook for its plate.
        if let folder = ProcessInfo.processInfo.environment["GAME_DIALOG_SNAPSHOTS"] {
            var asking: CabinIntent? = asked
            let scene = Color.black.modifier(CabinSuggestionPrompt(dock: planned, asking: Binding(get: { asking }, set: { asking = $0 })))
                .frame(width: 1_140, height: 780).gameDialogHost()
            let (window, host) = window(scene, size: CGSize(width: 1_140, height: 780))
            defer { window.close() }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("boarding-options-1140x780.png"))
        }
    }

    @Test func aConflictingPartyOffersFlightInsteadOfAdding() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let water = CommodityID(rawValue: "commodity.water")
        let job = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(job.best))) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let dock = try dock(store)
        let gates = store.state.passengerOffers(catalog: store.catalog)
        let candidates = gates.flatMap { gate in
            gate.parties.compactMap { gate.reserving([$0.id]) }.flatMap { cabin in
                [nil, gate.nextShift].map { CabinIntent(route: gate.id, cabin: cabin, boardingTime: $0, burn: .economy, picked: false) }
            }
        }
        let conflicted = try #require(candidates.first { intent in
            intent.cabin.flatMap { dock.cabinConflict($0, boarding: intent.boardingTime) } != nil
        }, "Some party at the gate can't share the planned job's leg")
        let outlook = self.outlook(dock: dock, intent: conflicted)
        switch outlook {
        case .conflict, .refused: break
        default: Issue.record("A conflict or a missed shift: \(outlook)")
        }
        let dialog = BoardingDecision.dialog(dock: dock, intent: conflicted, outlook: outlook)
        #expect(dialog.actions.first?.id == "cabin.prompt.add")
        #expect(dialog.actions.first?.title == "Review conflict")
        #expect(dialog.actions.map(\.role) == [.primary, .standard])
    }

    /// A route with no work is replaced, and the plate says so.
    @Test func anEmptyRouteIsReplacedNotJoined() throws {
        let store = try career()
        let vesta = StationID(rawValue: "station.vesta-quiet-works")
        #expect(store.proposeVoyage(PlannerIntent(destination: vesta)) == nil)
        #expect(store.voyageDraft?.ports == [vesta] && store.voyageDraft?.hasWork == false)
        let outlook = self.outlook(dock: try dock(store), intent: try nell(store))
        #expect(outlook == .adds(route: [ceres, mars], replacing: .stops([vesta])))
        #expect(outlook.summary(to: mars, catalog: store.catalog) == "Replaces the route to Vesta: Ceres → Mars.")
    }

    // MARK: Rendering

    /// The real plate over the Ceres dock art at the smallest supported
    /// window and a large desktop, with the interface scale the game uses.
    /// Set GAME_DIALOG_SNAPSHOTS to keep the images in that folder of the
    /// test host's temporary directory.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440), CGSize(width: 820, height: 600),
                      CGSize(width: 600, height: 540)])
    func theBoardingPlateRendersAndEscapeChangesNothing(_ size: CGSize) throws {
        let store = try career()
        var planned: [PlannerIntent] = []
        let dock = try dock(store) { planned.append($0) }
        let intent = try nell(store)
        var asking: CabinIntent? = intent
        let binding = Binding(get: { asking }, set: { asking = $0 })
        let factor = InterfaceScale.automatic.factor(in: size)
        let scene = ZStack {
            Image("port.ceres.mining.background").resizable().aspectRatio(contentMode: .fill)
            Color.clear.modifier(CabinSuggestionPrompt(dock: dock, asking: binding))
        }
        .frame(width: size.width / factor, height: size.height / factor)
        .clipped()
        .gameDialogHost()
        .scaleEffect(factor)
        .frame(width: size.width, height: size.height)
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let folder = ProcessInfo.processInfo.environment["GAME_DIALOG_SNAPSHOTS"] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("boarding-\(Int(size.width))x\(Int(size.height)).png")
            try rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        press(.escape, in: window)
        #expect(asking == nil, "Escape closed the plate")
        #expect(planned.isEmpty && store.voyageDraft == nil, "Escape sent no plan request")
    }

    /// Return answers the gate's primary key: the same request the old
    /// prompt's first button sent, exactly once.
    @Test func returnAddsNellThroughTheSharedPlanRequest() throws {
        let store = try career()
        var planned: [PlannerIntent] = []
        let dock = try dock(store) { planned.append($0) }
        let intent = try nell(store)
        var asking: CabinIntent? = intent
        let binding = Binding(get: { asking }, set: { asking = $0 })
        let scene = Color.black.modifier(CabinSuggestionPrompt(dock: dock, asking: binding))
            .frame(width: 1_140, height: 780).gameDialogHost()
        let (window, _) = window(scene, size: CGSize(width: 1_140, height: 780))
        defer { window.close() }
        press(.enter, in: window, settling: false)
        press(.enter, in: window)
        #expect(asking == nil)
        #expect(planned.count == 1)
        #expect(planned.first?.destination == mars && planned.first?.cabin == intent.cabin)
    }

    /// A dangerous choice with long copy: the red-orange key carries a mark
    /// and Return never answers it.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 600, height: 540)])
    func aDangerousChoiceNeverAnswersReturn(_ size: CGSize) throws {
        let log = Log()
        log.item = 3
        let scene = Color(red: 0.1, green: 0.12, blue: 0.14)
            .gameDialog(item: log.binding) { count in
                GameDialog("Surrender \(count) Machinery?", department: "Cargo hold · Ceres", reading: "Hold 18/24",
                           message: "Remove \(count) × Machinery from the hold for 0 cr. The dock takes it away and nothing comes back, and no buyer at this port will pay for it later.",
                           identifier: "test.surrender", actions: [
                               GameDialogAction("Surrender \(count) Machinery to the dock for nothing", id: "test.surrender.go",
                                                role: .destructive, help: "The dock keeps it. You can’t buy it back.") {
                                   log.events.append("surrendered")
                               },
                               GameDialogAction("Sell what the exchange will take and surrender the rest", id: "test.surrender.sell",
                                                role: .primary) {
                                   log.events.append("sold")
                               },
                           ], cancel: GameDialogCancel("Keep the cargo aboard for now") { log.events.append("kept") })
            }
            .frame(width: size.width, height: size.height)
            .gameDialogHost()
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        if let folder = ProcessInfo.processInfo.environment["GAME_DIALOG_SNAPSHOTS"],
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])?
                .write(to: directory.appendingPathComponent("surrender-\(Int(size.width))x\(Int(size.height)).png"))
        }
        press(.enter, in: window, held: true)
        #expect(log.events.isEmpty && log.item == 3, "A held Return answers nothing")
        press(.escape, in: window)
        #expect(log.events == ["kept"] && log.item == nil)
        log.item = 4
        settle(host)
        press(.enter, in: window)
        #expect(log.events == ["kept", "sold"], "Return answers the primary key, never the destructive one")
    }
}

// MARK: - Hangar, shipyard, starliner and ship plans

private let vesta = StationID(rawValue: "station.vesta-quiet-works")

/// A question the test asks from outside the view, observed like state.
@MainActor @Observable
private final class Asked<Item> {
    var item: Item?
    var binding: Binding<Item?> { Binding(get: { self.item }, set: { self.item = $0 }) }
    init(_ item: Item? = nil) { self.item = item }
}

@MainActor
private final class Handoff {
    var fits: [(ShipID, ShipPlanFit)] = []
}

/// What the window shows, read back from its pixels. In-process unit tests
/// have no accessibility tree, so keys are found by their face: the amber
/// primary key, the red-orange destructive key, and the dimming under a
/// plate. Colors are compared in the bitmap's own color space.
@MainActor
private struct Picture {
    typealias Pixel = (r: CGFloat, g: CGFloat, b: CGFloat)
    let rep: NSBitmapImageRep
    let scale: CGFloat
    private let data: UnsafeMutablePointer<UInt8>
    private let row: Int
    private let step: Int
    private let first: Int

    init(_ host: NSView) throws {
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.bitsPerSample == 8 && rep.samplesPerPixel >= 3)
        self.rep = rep
        scale = CGFloat(rep.pixelsWide) / max(1, host.bounds.width)
        data = try #require(rep.bitmapData)
        row = rep.bytesPerRow
        step = rep.bitsPerPixel / 8
        first = rep.bitmapFormat.contains(.alphaFirst) && rep.hasAlpha ? 1 : 0
    }

    func rgb(_ x: Int, _ y: Int) -> Pixel {
        let p = data + y * row + x * step + first
        return (CGFloat(p[0]) / 255, CGFloat(p[1]) / 255, CGFloat(p[2]) / 255)
    }

    /// A game color as this bitmap stores it.
    func device(_ color: Color) -> Pixel {
        let native = NSColor(color).usingColorSpace(rep.colorSpace) ?? NSColor(color)
        return (native.redComponent, native.greenComponent, native.blueComponent)
    }

    /// Between two colors of a gradient, give or take `slack`.
    func between(_ a: Color, _ b: Color, slack: CGFloat) -> (Pixel) -> Bool {
        let a = device(a), b = device(b)
        return { c in
            min(a.r, b.r) - slack <= c.r && c.r <= max(a.r, b.r) + slack
                && min(a.g, b.g) - slack <= c.g && c.g <= max(a.g, b.g) + slack
                && min(a.b, b.b) - slack <= c.b && c.b <= max(a.b, b.b) + slack
        }
    }

    var amber: (Pixel) -> Bool { between(PortPalette.keyLight, PortPalette.brass, slack: 0.04) }
    var danger: (Pixel) -> Bool {
        between(Color(red: 0.24, green: 0.105, blue: 0.075), Color(red: 0.15, green: 0.065, blue: 0.05), slack: 0.03)
    }

    /// Mean brightness of a band of rows, in window points from the top.
    func brightness(rows: ClosedRange<CGFloat>) -> CGFloat {
        var total: CGFloat = 0
        var count: CGFloat = 0
        let top = Int(rows.lowerBound * scale), bottom = min(rep.pixelsHigh - 1, Int(rows.upperBound * scale))
        for y in stride(from: top, through: bottom, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 5) {
                let c = rgb(x, y)
                total += (c.r + c.g + c.b) / 3
                count += 1
            }
        }
        return total / max(1, count)
    }

    /// The center, in window points from the top left, of the first key
    /// face found below `below`: a block of rows that each hold a long run
    /// of matching pixels. Text and icons never make such runs.
    func key(minimumRun points: CGFloat, below: CGFloat = 0, tall: CGFloat = 0, _ matches: (Pixel) -> Bool) -> CGPoint? {
        let minimum = Int(points * scale)
        let height = Int(tall * scale)
        var block: [(y: Int, start: Int, end: Int)] = []
        for y in stride(from: Int(below * scale), to: rep.pixelsHigh, by: 2) {
            var run = 0
            var best: (start: Int, end: Int)?
            for x in 0..<rep.pixelsWide {
                if matches(rgb(x, y)) {
                    run += 1
                    if run >= minimum, (best.map { $0.end - $0.start + 1 } ?? 0) < run { best = (x - run + 1, x) }
                } else {
                    run = 0
                }
            }
            if let best {
                block.append((y, best.start, best.end))
            } else if let top = block.first?.y, let bottom = block.last?.y {
                // Underlines and rules are thinner than a key face.
                if bottom - top >= height { break }
                block = []
            }
        }
        guard let top = block.first?.y, let bottom = block.last?.y, bottom - top >= height,
              let left = block.map(\.start).min(), let right = block.map(\.end).max() else { return nil }
        return CGPoint(x: CGFloat(left + right) / 2 / scale, y: CGFloat(top + bottom) / 2 / scale)
    }
}

extension GameDialogTests {
    private func snapshot(_ host: NSView, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["GAME_DIALOG_SNAPSHOTS"] else { return }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
    }

    /// The game's own viewport: laid out at the interface scale, then drawn.
    private func viewport(_ view: some View, size: CGSize) -> some View {
        let factor = InterfaceScale.automatic.factor(in: size)
        return view
            .frame(width: size.width / factor, height: size.height / factor)
            .gameDialogHost()
            .scaleEffect(factor)
            .frame(width: size.width, height: size.height)
    }

    private func harbor(_ store: GameStore, send: @escaping (GameCommand) -> Bool) throws -> Harbor {
        let station = try #require(store.state.player.currentStation.flatMap { store.catalog.stations[$0] })
        return Harbor(store: store, navigation: GameNavigation(), station: station, narrow: false, width: 1_140, height: 704,
                      options: store.transferPlanner.starlinerOptions(for: store.state, catalog: store.catalog),
                      show: { _ in }, passage: { _ in }, leave: { _ in }, plan: { _ in }, send: send, landscape: false)
    }

    private func press(_ point: CGPoint, in window: NSWindow, settling: Bool = true) {
        click(point.x, point.y, in: window, settling: settling)
    }

    // MARK: Starliner

    /// The real ticket desk: its amber Book key opens the plate over the
    /// dimmed harbor. Return never pays and Escape changes nothing.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440), CGSize(width: 600, height: 540)])
    func bookingPassageAsksOnAPlateOverTheTicketDesk(_ size: CGSize) throws {
        let store = try career()
        let station = try #require(store.catalog.stations[ceres])
        let navigation = GameNavigation()
        navigation.harborDesk = .liners
        if size.width < 800 { navigation.linerDestination = vesta }
        let credits = store.state.player.credits
        let scene = viewport(HarborView(store: store, station: station, navigation: navigation, plan: { _ in }), size: size)
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        let before = try Picture(host)
        let book = try #require(before.key(minimumRun: 110, below: size.height * 0.3, before.amber), "The amber Book key")
        press(book, in: window)
        let asking = try Picture(host)
        #expect(asking.brightness(rows: 0...30) < before.brightness(rows: 0...30) * 0.8, "The harbor dims under the plate")
        try snapshot(host, "starliner-\(Int(size.width))x\(Int(size.height))")
        press(.enter, in: window)
        #expect(store.state.passage == nil && store.state.player.credits == credits, "Return never books")
        press(.escape, in: window)
        #expect(try Picture(host).brightness(rows: 0...30) > before.brightness(rows: 0...30) * 0.9, "Escape closed the plate")
        #expect(store.state.passage == nil && store.state.player.credits == credits, "Escape costs nothing")
        // With the plate closed, Return and the old key position do nothing.
        press(.enter, in: window)
        #expect(store.state.passage == nil)
    }

    /// The plate pays exactly the ticket it shows, once; a sailing the desk
    /// no longer sells is off, and the desk refuses it anyway.
    @Test func aChangedSailingCannotBeBookedFromAnOldPlate() throws {
        let store = try career()
        var sent: [GameCommand] = []
        let harbor = try harbor(store) { sent.append($0); return store.send($0).wasAccepted }
        let options = try #require(harbor.options[vesta] ?? harbor.options.values.first)
        let review = PassageDecision.review(options.cheapest, harbor: harbor)
        let fresh = PassageDecision.dialog(review, harbor: harbor, current: options) { _ = harbor.send(.book(review.quote)) }
        #expect(fresh.identifier == "starliner.confirmation" && fresh.cancel.id == "starliner.confirmation.cancel")
        #expect(fresh.actions.map(\.id) == ["starliner.confirm"])
        #expect(fresh.actions.allSatisfy { $0.role != .primary }, "Paying is never the Return key")
        #expect(fresh.actions[0].isEnabled)
        #expect(review.rows.contains { $0.id == "starliner.fare" && $0.value == options.cheapest.charge.credits })
        #expect(!PassageDecision.dialog(review, harbor: harbor, current: nil) {}.actions[0].isEnabled,
                "A ticket the desk no longer sells is off")

        // Spending first moves the balance the ticket was quoted against.
        let ship = try #require(store.state.player.activeShip)
        let water = CommodityID(rawValue: "commodity.water")
        try #require(store.send(.buy(commodity: water, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        let credits = store.state.player.credits
        let moved = try self.harbor(store) { _ in false }
        let now = try #require(moved.options[options.cheapest.destination])
        #expect(!PassageDecision.dialog(review, harbor: moved, current: now) {}.actions[0].isEnabled,
                "The plate notices the ticket changed")
        fresh.actions[0].perform()
        #expect(store.state.passage == nil && store.state.player.credits == credits, "The desk refuses the old ticket")

        // A fresh ticket books once; repeating the key is refused.
        let again = PassageDecision.review(now.cheapest, harbor: moved)
        let plate = PassageDecision.dialog(again, harbor: moved, current: now) { _ = harbor.send(.book(again.quote)) }
        plate.actions[0].perform()
        plate.actions[0].perform()
        let passage = try #require(store.state.passage)
        #expect(passage.ticket == now.cheapest && store.state.player.credits == credits - now.cheapest.charge)
        #expect(sent.filter { $0 == .book(now.cheapest) }.count == 2 && sent.count == 3)
    }

    // MARK: Ship plans

    /// Plans open over the dimmed game at the window's size, from the real
    /// key. Escape closes them; Open in refit hands the fit to the workshop
    /// once, after the plans have closed.
    @Test(arguments: [CGSize(width: 1_440, height: 1_000), CGSize(width: 2_560, height: 1_440), CGSize(width: 600, height: 540)])
    func shipPlansOpenAsAWorkspaceSizedByTheWindow(_ size: CGSize) throws {
        let store = try career()
        let ship = try #require(store.state.player.boardedShip)
        let hull = try #require(store.catalog.hulls[ship.hull])
        try #require(hull.design.plan != nil, "The starter hull has ship plans")
        let station = try #require(store.catalog.stations[ceres])
        let handoff = Handoff()
        let factor = InterfaceScale.automatic.factor(in: size)
        let scene = viewport(
            VStack(alignment: .leading, spacing: 0) {
                ShipPlansButton(hull: hull, ship: ship, catalog: store.catalog, dock: .init(station: station, state: store.state))
                    .frame(width: 160, height: 60)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(white: 0.5))
            .environment(\.openRefit, RefitOpener { id, fit in handoff.fits.append((id, fit)) }),
            size: size)
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        let open = CGPoint(x: 80 * factor, y: 30 * factor)
        let corner = { try Picture(host).brightness(rows: 0...(6 * factor)) }
        let lit = try corner()

        press(open, in: window)
        #expect(try corner() < lit * 0.6, "The plans cover the dimmed game")
        try snapshot(host, "plans-\(Int(size.width))x\(Int(size.height))")
        press(.escape, in: window)
        #expect(try corner() > lit * 0.9, "Escape closed the plans")
        #expect(handoff.fits.isEmpty, "Closing hands nothing to the workshop")

        press(open, in: window)
        // A short window scrolls the refit key below the drawing.
        guard size.height >= 700 else {
            press(.escape, in: window)
            return
        }
        let plans = try Picture(host)
        let refit = try #require(plans.key(minimumRun: 120, below: 60 * factor, tall: 7, plans.amber), "The amber Open in refit key")
        press(refit, in: window, settling: false)
        press(refit, in: window)
        #expect(try corner() > lit * 0.9, "The plans closed")
        #expect(handoff.fits.count == 1, "One handoff for a repeated click")
        #expect(handoff.fits.first?.0 == ship.id && handoff.fits.first?.1 == ShipPlanFit(ship))
    }

    /// The cutaway inside the same workspace the key opens: the first
    /// Escape leaves the room, the next closes the plans.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 600, height: 540)])
    func theFirstEscapeLeavesARoomAndTheNextClosesThePlans(_ size: CGSize) throws {
        let store = try career()
        let ship = try #require(store.state.player.boardedShip)
        let hull = try #require(store.catalog.hulls[ship.hull])
        let plan = try #require(hull.design.plan)
        let room = try #require(plan.rooms.first)
        let open = Asked(true)
        var closed = 0
        let factor = InterfaceScale.automatic.factor(in: size)
        let scene = viewport(
            Color(white: 0.5)
                .gameWorkspace(isPresented: Binding(get: { open.item == true }, set: { open.item = $0 ? true : nil }),
                               onDismiss: { closed += 1 }) {
                    GameWorkspace("\(hull.displayName) ship plans", department: "Ship plans", showsHeader: false,
                                  identifier: "plans.workspace") {
                        ShipPlans(hull: hull, ship: ship, catalog: store.catalog, page: .deck, room: room)
                    }
                },
            size: size)
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        let corner = { try Picture(host).brightness(rows: 0...(6 * factor)) }
        let zoomed = try Picture(host)
        try snapshot(host, "plans-room-\(Int(size.width))x\(Int(size.height))")
        press(.escape, in: window)
        let deck = try Picture(host)
        #expect(open.item == true && closed == 0, "The first Escape kept the plans open")
        #expect(deck.brightness(rows: 0...(6 * factor)) == zoomed.brightness(rows: 0...(6 * factor)), "Still dimmed")
        #expect(abs(deck.brightness(rows: (60 * factor)...(size.height * 0.5)) - zoomed.brightness(rows: (60 * factor)...(size.height * 0.5))) > 0.002,
                "and left the room for the full deck")
        press(.escape, in: window)
        #expect(open.item == nil && closed == 1, "The next Escape closed the plans")
        #expect(try corner() > 0.45, "The game is lit again")
    }

    // MARK: Refit and purchase

    @Test func refitAndPurchasePlatesPayOnlyTheTermsTheyShow() throws {
        let store = try career()
        var sent: [GameCommand] = []
        let harbor = try harbor(store) { sent.append($0); return store.send($0).wasAccepted }
        let ship = try #require(store.state.player.boardedShip)
        let hull = try #require(store.catalog.hulls[ship.hull])

        // A dealer's new hull: the trip requirement keeps the key off, and
        // nothing about the plate is a Return key.
        let model = try #require(harbor.localStock.first)
        let terms = try store.state.purchaseQuote(for: model.id, catalog: store.catalog)
        let review = ShipPurchaseDecision.review(terms, harbor: harbor, active: ship)
        let purchase = ShipPurchaseDecision.dialog(review, harbor: harbor, model: model, current: terms) {
            sent.append(.purchase(review.terms))
        }
        #expect(purchase.title == "Take command of \(terms.ship.displayName)?")
        #expect(purchase.identifier == "dealer.confirmation" && purchase.cancel.id == "dealer.cancel")
        #expect(purchase.actions.map(\.id) == ["dealer.confirm"] && purchase.actions[0].role == .destructive)
        #expect(purchase.actions[0].isEnabled == terms.canPurchase)
        #expect(review.rows.contains { $0.label == "Keeps" && $0.value == ship.displayName })
        #expect(review.rows.contains { $0.id == "dealer.payment" })
        let moved = ShipPurchaseDecision.dialog(review, harbor: harbor, model: model, current: nil) {}
        #expect(!moved.actions[0].isEnabled, "Terms the dealer no longer offers are off")
        purchase.cancel.perform()
        #expect(sent.isEmpty)

        // The first builder part the workshop can fit here.
        let quote = try #require(hull.systems.lazy.compactMap {
            try? store.state.outfitQuote(ShipPlanFit(system: $0, utility: ship.fitting), for: ship.id, catalog: store.catalog)
        }.first, "The starter hull takes a builder part at Ceres")
        let offer = ShipRefit.Review(command: .install(quote), action: "Confirm refit", price: quote.cost, ship: ship,
                                     after: quote.refitted, message: nil, rows: [])
        let refit = ShipRefit.dialog(offer, harbor: harbor, hull: hull, current: offer) {
            _ = harbor.send(offer.command)
        }
        #expect(refit.title == "Confirm refit?" && refit.identifier == "refit.confirmation")
        #expect(refit.actions.map(\.id) == ["refit.confirm"])
        #expect(refit.actions[0].role == (quote.cost > 0 ? .destructive : .standard), "Never the Return key")
        try #require(refit.actions[0].isEnabled, "The starter captain can afford the first builder part")
        #expect(!ShipRefit.dialog(offer, harbor: harbor, hull: hull, current: nil) {}.actions[0].isEnabled)

        // The captured quote is exactly what reaches the workshop, once.
        let credits = store.state.player.credits
        refit.actions[0].perform()
        #expect(sent == [.install(quote)])
        #expect(store.state.player.boardedShip?.system == quote.fit.system)
        #expect(store.state.player.credits == credits - quote.cost)
        refit.actions[0].perform()
        #expect(store.state.player.credits == credits - quote.cost, "A repeated key never charges twice")
    }

    /// The workshop serves every ship berthed here, not only the boarded
    /// one: a parked hull's plate names it and pays for it.
    @Test func aParkedShipIsRefittedFromItsOwnPlate() throws {
        let starter = try career()
        let boarded = try #require(starter.state.player.boardedShip)
        let hull = try #require(starter.catalog.hulls[boarded.hull])
        let parkedID = ShipID(rawValue: "ship.player.parked")
        var spare = hull.stockShip(id: parkedID, serial: 2)
        spare.berth = ceres
        var scenario = GameContent.newCareer
        scenario.initialState = starter.state
        scenario.initialState.player.ownedShips[parkedID] = spare
        let store = GameStore(scenario: scenario, repository: nil, clock: StillClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        let parked = try #require(store.state.player.ownedShips[parkedID], "A second hull at Ceres")
        try #require(store.state.player.boardedShip?.id != parkedID)
        var sent: [GameCommand] = []
        let harbor = try harbor(store) { sent.append($0); return store.send($0).wasAccepted }
        let quote = try #require(hull.systems.lazy.compactMap {
            try? store.state.outfitQuote(ShipPlanFit(system: $0, utility: parked.fitting), for: parkedID, catalog: store.catalog)
        }.first, "The workshop quotes the parked hull")
        let offer = ShipRefit.Review(command: .install(quote), action: "Confirm refit", price: quote.cost, ship: parked,
                                     after: quote.refitted, message: nil, rows: [])
        let plate = ShipRefit.dialog(offer, harbor: harbor, hull: hull, current: offer) { _ = harbor.send(offer.command) }
        #expect(plate.actions[0].isEnabled, "A parked ship's refit is payable")
        #expect(plate.reading == parked.registration)

        // Spending first moves the balance the quote was given against: the
        // workshop's new terms switch the old plate off, and it refuses them.
        let water = CommodityID(rawValue: "commodity.water")
        let boardedID = try #require(store.state.player.activeShip)
        try #require(store.send(.buy(commodity: water, quantity: 1, station: ceres, ship: boardedID)).wasAccepted)
        let requote = try store.state.outfitQuote(quote.fit, for: parkedID, catalog: store.catalog)
        func fresh(_ quote: OutfitQuote) -> ShipRefit.Review {
            ShipRefit.Review(command: .install(quote), action: "Confirm refit", price: quote.cost, ship: parked,
                             after: quote.refitted, message: nil, rows: [])
        }
        try #require(requote != quote)
        #expect(!ShipRefit.dialog(offer, harbor: harbor, hull: hull, current: fresh(requote)) {}.actions[0].isEnabled,
                "The plate notices the quote moved")
        #expect(!harbor.send(offer.command), "The workshop refuses the old quote")
        #expect(store.state.player.ownedShips[parkedID] == parked)
        #expect(sent == [offer.command], "The refusal came from the workshop itself")
        sent.removeAll()
        #expect(!ShipRefit.dialog(fresh(requote), harbor: harbor, hull: hull, current: nil, committed: true) {}.actions[0].isEnabled,
                "A ship committed to orders can't be paid for")

        let payment = fresh(requote)
        let payable = ShipRefit.dialog(payment, harbor: harbor, hull: hull, current: payment) { _ = harbor.send(payment.command) }
        try #require(payable.actions[0].isEnabled)
        let credits = store.state.player.credits
        payable.actions[0].perform()
        #expect(sent == [.install(requote)])
        #expect(store.state.player.ownedShips[parkedID]?.system == requote.fit.system)
        #expect(store.state.player.boardedShip?.system == boarded.system, "The boarded ship is untouched")
        #expect(store.state.player.credits == credits - requote.cost)
    }

    /// The refit and dealer plates over the dock at laptop, 4K and the
    /// smallest window: the destructive key is on screen, Return is inert
    /// and Escape is free. A double click on Pay charges at most once.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440), CGSize(width: 600, height: 540)])
    func theRefitAndDealerPlatesFitTheWindow(_ size: CGSize) throws {
        let store = try career()
        let harbor = try harbor(store) { store.send($0).wasAccepted }
        let ship = try #require(store.state.player.boardedShip)
        let hull = try #require(store.catalog.hulls[ship.hull])
        let quote = try #require(hull.systems.lazy.compactMap {
            try? store.state.outfitQuote(ShipPlanFit(system: $0, utility: ship.fitting), for: ship.id, catalog: store.catalog)
        }.first)
        try #require(quote.cost > 0 && quote.cost <= store.state.player.credits, "A paid part the captain can afford")
        let offer = ShipRefit.Review(command: .install(quote), action: "Confirm refit", price: quote.cost, ship: ship,
                                     after: quote.refitted, message: nil,
                                     rows: [.init(label: "Builder", value: quote.fit.system?.spec.name ?? "", detail: "Parts"),
                                            .init(label: "Cost", value: quote.cost.credits, tone: .total, id: "refit.cost")])
        let model = try #require(harbor.localStock.first)
        let terms = try store.state.purchaseQuote(for: model.id, catalog: store.catalog)
        let review = ShipPurchaseDecision.review(terms, harbor: harbor, active: ship)
        let refitting = Asked<ShipRefit.Review>()
        let buying = Asked(review)
        let credits = store.state.player.credits
        var installs = 0
        let scene = viewport(
            Image("port.ceres.mining.background").resizable().aspectRatio(contentMode: .fill)
                .gameDialog(item: refitting.binding) { offer in
                    ShipRefit.dialog(offer, harbor: harbor, hull: hull, current: offer) {
                        installs += 1
                        _ = harbor.send(offer.command)
                    }
                }
                .gameDialog(item: buying.binding) { review in
                    ShipPurchaseDecision.dialog(review, harbor: harbor, model: model, current: terms) {}
                }
                .clipped(),
            size: size)
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        try snapshot(host, "dealer-\(Int(size.width))x\(Int(size.height))")
        press(.enter, in: window)
        press(.escape, in: window)
        #expect(buying.item == nil && store.state.player.credits == credits && store.state.player.ownedShips.count == 1)

        refitting.item = offer
        settle(host)
        try snapshot(host, "refit-\(Int(size.width))x\(Int(size.height))")
        let plate = try Picture(host)
        let pay = try #require(plate.key(minimumRun: 60, plate.danger), "The red-orange Pay key is on screen")
        press(.enter, in: window)
        #expect(refitting.item != nil && store.state.player.credits == credits, "Return never pays")
        press(.escape, in: window)
        #expect(refitting.item == nil && store.state.player.boardedShip == ship, "Escape changes nothing")

        // A double click on Pay never charges twice. SwiftUI holds back
        // clicks on a destructive-role key in an inactive test host, so
        // this can't require the one charge: the plate's own action test
        // and the workshop's refusal of a spent quote cover that.
        refitting.item = offer
        settle(host)
        press(pay, in: window, settling: false)
        press(pay, in: window)
        #expect(installs <= 1, "A double click acts at most once")
        #expect(store.state.player.credits == credits - installs * quote.cost)
        #expect(store.state.player.boardedShip?.system == (installs == 1 ? quote.fit.system : ship.system))
        #expect((installs == 1) == (refitting.item == nil), "The plate closes only by paying")
    }

    // MARK: Captains

    private struct SavedClock: UnixWallClock {
        func nowUnixSeconds() -> Int64 { 1_700_000_000 }
    }

    /// The deletion plate over the registry: Return never deletes, Escape
    /// costs nothing, a double click on Delete removes at most the captain
    /// shown, once, and the plate's action deletes exactly that captain.
    /// Destructive-role keys refuse clicks in an inactive test host, so
    /// the plate is asked the way the trash key asks it.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440)])
    func deletingACaptainIsAPlateOverTheRegistry(_ size: CGSize) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "GameDialogTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults?.removePersistentDomain(forName: suite)
        }
        let library = CaptainLibrary(directory: directory, defaults: defaults, clock: SavedClock(), uptime: { 1_000 })
        func sign(_ callsign: String) throws -> CaptainSlot {
            var draft = try #require(library.store.catalog.registry?.draft())
            draft.name = "Rita Flynn"
            draft.callsign = callsign
            draft.origin = .ownName
            try #require(library.store.send(.signLicense(draft)).wasAccepted)
            return try #require(library.current)
        }
        let first = try sign("FINCH")
        try library.newCaptain()
        let second = try sign("WREN")
        let running = library.store
        let saved = try #require(library.files.list(excluding: library.current).captains.first { $0.id == first })
        let asked = Asked<CaptainDeletion>()
        var deletions = 0
        // The plate as the panel builds it: it deletes the captain it was asked about.
        let plate = { (request: CaptainDeletion) in
            CaptainDeletion.dialog(request, library: library, listed: true) {
                deletions += 1
                do { try library.delete(request.captain) } catch { Issue.record(error) }
            }
        }
        let scene = viewport(
            CaptainsPanel(library: library) {}
                .gameDialog(item: asked.binding, plate),
            size: size)
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        // Let the roster list its saves; the result returns through the
        // main actor, so yield to it.
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(50))
            settle(host)
        }

        asked.item = CaptainDeletion(captain: saved)
        settle(host)
        let asking = try Picture(host)
        try snapshot(host, "captains-\(Int(size.width))x\(Int(size.height))")
        let delete = try #require(asking.key(minimumRun: 60, tall: 7, asking.danger), "The Delete Captain key")
        press(.enter, in: window)
        #expect(try library.files.load(first) != nil && asked.item != nil, "Return never deletes")
        press(.escape, in: window)
        #expect(asked.item == nil && deletions == 0, "Escape closed the plate")
        #expect(try library.files.load(first) != nil && library.rosterRevision == 0, "Cancel costs nothing")

        // A double click on Delete removes at most the captain shown, once.
        // SwiftUI holds back clicks on a destructive-role key in an
        // inactive test host; the plate's action is then run directly.
        asked.item = CaptainDeletion(captain: saved)
        settle(host)
        press(delete, in: window, settling: false)
        press(delete, in: window)
        #expect(deletions <= 1 && library.rosterRevision == deletions, "A double click acts at most once")
        #expect((deletions == 1) == (asked.item == nil), "The plate closes only by acting")
        if deletions == 0, let request = asked.item {
            let shown = plate(request)
            try #require(shown.actions.first?.isEnabled == true)
            shown.actions[0].perform()
            asked.item = nil
        }
        #expect(deletions == 1 && asked.item == nil)
        #expect(try library.files.load(first) == nil, "The captain shown was deleted")
        #expect(try library.files.load(second) != nil && library.current == second && library.store === running)
        #expect(library.rosterRevision == 1, "Deleted once")
        #expect(throws: ContentError.self, "Deleting the same save again is refused") { try library.delete(saved) }
        #expect(library.rosterRevision == 1)
    }
}
