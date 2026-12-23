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

/// Flags kept on an observable model outside the view, as the game's
/// stores keep them, and handed down as hand-built bindings.
@MainActor @Observable
private final class ObservedDeskFlags {
    var asking = false
    var workspaceOpen = false
    var innerAsking = false
    var events: [String] = []
    /// Ask once more as soon as the dialog or workspace closes.
    var askAgainOnDismiss = false
    var reopenOnClose = false
}

/// A desk that asks through bindings to an outside model, never `@State`.
private struct ObservedDesk: View {
    let flags: ObservedDeskFlags

    var body: some View {
        let asking = Binding(get: { flags.asking }, set: { flags.asking = $0 })
        let open = Binding(get: { flags.workspaceOpen }, set: { flags.workspaceOpen = $0 })
        let inner = Binding(get: { flags.innerAsking }, set: { flags.innerAsking = $0 })
        Color.clear
            .gameDialog(isPresented: asking, onDismiss: {
                flags.events.append("dialog dismissed")
                if flags.askAgainOnDismiss { flags.askAgainOnDismiss = false; flags.asking = true }
            }) {
                GameDialog("Sell the ore?", department: "Market", identifier: "test.observed", actions: [
                    GameDialogAction("Sell", id: "test.observed.sell", role: .primary) { flags.events.append("sold") },
                ], cancel: GameDialogCancel { flags.events.append("dialog cancel") })
            }
            .gameWorkspace(isPresented: open, onDismiss: {
                flags.events.append("workspace closed")
                if flags.reopenOnClose { flags.reopenOnClose = false; flags.workspaceOpen = true }
            }) {
                GameWorkspace("Ledger", department: "Market", identifier: "test.observed.workspace") {
                    Color.gray.opacity(0.2)
                        .gameDialog(isPresented: inner) {
                            GameDialog("Post the entry?", department: "Ledger", identifier: "test.observed.inner", actions: [
                                GameDialogAction("Post", id: "test.observed.post", role: .primary) { flags.events.append("posted") },
                            ], cancel: GameDialogCancel { flags.events.append("inner cancel") })
                        }
                }
            }
            .frame(width: 1_140, height: 780)
            .gameDialogHost()
    }
}

/// A career that can save, so the Wire desk can commit.
private final class WireLedger: GameSaveRepository, @unchecked Sendable {
    var checkpoint: SaveEnvelope?
    func load() throws -> SaveLoadResult { checkpoint.map { .loaded($0) } ?? .missing }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws { checkpoint = envelope }
}

/// What the Wire test scenes record.
@MainActor @Observable
private final class WireDesk {
    var events: [String] = []
    var question: WireDeskQuestion?
    var decline: CampaignDeclineRequest?
    var pass: String?
}

/// The Wire library as the game opens it: a workspace with its own
/// masthead, and a desk decision that may stack above it.
private struct WireLibraryScene: View {
    let store: GameStore
    let desk: WireDesk
    var page = WireLibrary.Page.commissions
    @State private var open = true

    var body: some View {
        Color(red: 0.03, green: 0.05, blue: 0.07)
            .gameWorkspace(isPresented: $open, onDismiss: { desk.events.append("library closed") }) {
                GameWorkspace("Wire library", department: "System Wire", showsHeader: false,
                              identifier: "wire.library.workspace") {
                    WireLibrary(store: store, page: page)
                        .gameDialog(item: Binding(get: { desk.question }, set: { desk.question = $0 })) { question in
                            WireDeskDecision.dialog(question, store: store) { desk.events.append("answer \($0 ?? "saved")") }
                        }
                }
            }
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

    /// A plate whose one key, at the trailing end of the footer, has `role`.
    private func singleKeyDesk(_ role: GameDialogAction.Role, log: Log) -> some View {
        Color.black
            .gameDialog(item: log.binding) { _ in
                GameDialog("Take the detour only?", department: "Flight", identifier: "test.single", actions: [
                    GameDialogAction("Detour only", id: "test.single.key", role: role) { log.events.append("pressed") },
                ], cancel: GameDialogCancel(showsKey: false) { log.events.append("cancel") })
            }
            .frame(width: 900, height: 640)
            .gameDialogHost()
    }

    /// Clicks up the plate's trailing footer, one deliberate click at a
    /// time, until a key answers, and gives the height that answered. The
    /// scrim and the plate's face take clicks without acting.
    private func clickTrailingKey(in window: NSWindow, log: Log) -> CGFloat? {
        for y in stride(from: CGFloat(630), through: 300, by: -6) {
            click(700, y, in: window, settling: false)
            glance(window)
            if !log.events.isEmpty { return y }
        }
        return nil
    }

    /// One deliberate click, after the plate could be read and delivered as
    /// the app's current event, answers a standard key. A destructive key
    /// gets the same click at the same point. In an inactive app, AppKit
    /// was observed to hold off that click on a SwiftUI destructive button,
    /// and the plate keeps the role; in an active app the click is expected
    /// to act. The test host usually runs inactive.
    @Test func aDeliberateClickAnswersItsKeyAsThePlatformAllows() throws {
        let standard = Log()
        standard.item = 1
        let (first, _) = window(singleKeyDesk(.standard, log: standard), size: CGSize(width: 900, height: 640))
        let found = clickTrailingKey(in: first, log: standard)
        first.close()
        let y = try #require(found, "The column crosses the footer key")
        #expect(standard.events == ["pressed"] && standard.item == nil)
        // One click into a fresh window, as the destructive key gets below.
        let control = Log()
        control.item = 1
        let (fresh, _) = window(singleKeyDesk(.standard, log: control), size: CGSize(width: 900, height: 640))
        click(700, y, in: fresh)
        fresh.close()
        #expect(control.events == ["pressed"], "A first click into a fresh window answers a standard key")

        let destructive = Log()
        destructive.item = 1
        let (window, _) = window(singleKeyDesk(.destructive, log: destructive), size: CGSize(width: 900, height: 640))
        defer { window.close() }
        let active = NSApp.isActive
        click(700, y, in: window)
        if active {
            #expect(destructive.events == ["pressed"] && destructive.item == nil, "Active: the click answered")
        } else {
            #expect(destructive.events.isEmpty && destructive.item == 1, "Inactive: AppKit held off the destructive click")
            press(.escape, in: window)
            #expect(destructive.events == ["cancel"], "Escape still answers")
        }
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

    /// Asked, dismissed and asked again through an outside model's binding.
    @Test func anObservedBindingAsksAgainAfterEachAnswer() throws {
        let flags = ObservedDeskFlags()
        let (window, host) = window(ObservedDesk(flags: flags), size: CGSize(width: 1_140, height: 780))
        defer { window.close() }
        for round in 1...3 {
            flags.asking = true
            settle(host)
            press(.escape, in: window)
            #expect(!flags.asking, "Round \(round): Escape answered the plate")
            flags.asking = true
            settle(host)
            press(.enter, in: window)
            #expect(!flags.asking, "Round \(round): Return answered the plate")
        }
        #expect(flags.events == Array(repeating: ["dialog cancel", "dialog dismissed", "sold", "dialog dismissed"], count: 3)
            .flatMap { $0 }, "\(flags.events)")
    }

    /// Asked again before the window redraws, from `onDismiss` or by the
    /// model itself: the binding reads the same as before, and the
    /// question still comes back as a new plate.
    @Test func anObservedQuestionAskedAgainAsItClosesComesBack() throws {
        let flags = ObservedDeskFlags()
        let (window, host) = window(ObservedDesk(flags: flags), size: CGSize(width: 1_140, height: 780))
        defer { window.close() }
        flags.asking = true
        flags.askAgainOnDismiss = true
        settle(host)
        press(.escape, in: window)
        #expect(flags.asking && flags.events == ["dialog cancel", "dialog dismissed"])
        press(.enter, in: window)
        #expect(!flags.asking && flags.events.suffix(2) == ["sold", "dialog dismissed"], "The plate came back and answered")
        flags.asking = true
        settle(host)
        press(.escape, in: window, settling: false)
        flags.asking = true
        settle(host)
        press(.enter, in: window)
        #expect(flags.events.suffix(4) == ["dialog cancel", "dialog dismissed", "sold", "dialog dismissed"], "\(flags.events)")
        flags.events = []
        flags.workspaceOpen = true
        flags.reopenOnClose = true
        settle(host)
        press(.escape, in: window)
        #expect(flags.workspaceOpen, "The workspace opened again")
        press(.escape, in: window)
        #expect(!flags.workspaceOpen && flags.events == ["workspace closed", "workspace closed"])
    }

    /// A workspace from an outside model opens again after closing, and
    /// Escape over its decision answers just that question, once.
    @Test func anObservedWorkspaceReopensAndEscapeClosesOnlyItsQuestion() throws {
        let flags = ObservedDeskFlags()
        let (window, host) = window(ObservedDesk(flags: flags), size: CGSize(width: 1_140, height: 780))
        defer { window.close() }
        for round in 1...2 {
            flags.workspaceOpen = true
            settle(host)
            flags.innerAsking = true
            settle(host)
            press(.escape, in: window)
            #expect(flags.workspaceOpen && !flags.innerAsking, "Round \(round): Escape answered only the question")
            #expect(flags.events.last == "inner cancel", "Round \(round): \(flags.events)")
            flags.innerAsking = true
            settle(host)
            press(.enter, in: window)
            #expect(flags.workspaceOpen && !flags.innerAsking && flags.events.last == "posted")
            press(.escape, in: window)
            #expect(!flags.workspaceOpen, "Round \(round): a second Escape closed the workspace")
            press(.escape, in: window)
        }
        #expect(flags.events == Array(repeating: ["inner cancel", "posted", "workspace closed"], count: 2).flatMap { $0 },
                "\(flags.events)")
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
        let cabin: CabinReservation = try #require(gate.reserving([party.id]))
        return CabinIntent(route: mars, cabin: cabin, boardingTime: nil, burn: .economy, picked: false)
    }

    @Test func nellsBoardingDecisionKeepsTheGatesSemantics() throws {
        let store = try career()
        #expect(store.state.player.currentStation == ceres)
        var planned: [PlannerIntent] = []
        let dock = try dock(store) { planned.append($0) }
        let intent = try nell(store)
        let cabin = try #require(intent.cabin)
        let outlook = self.outlook(dock: dock, intent: intent)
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
        let outlook = self.outlook(dock: planned, intent: asked)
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
        // Flight may only offer Keep, so neither outcome promises a replace.
        let cabin = try #require(conflicted.cabin)
        for outcome in [BoardingOutlook.conflict("Seats."), .refused("Missed shift.")] {
            let help = BoardingOutlook.key(outcome, cabin: cabin).help
            #expect(!help.localizedCaseInsensitiveContains("replace") && !help.contains(":"), "\(help)")
        }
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
    // MARK: System Wire

    private func wireCareer(_ source: GameScenario = GameContent.newCareer) throws -> GameStore {
        var scenario = source
        scenario.initialState = try SpaceTraderTests().firstWire(in: scenario).state
        let store = GameStore(scenario: scenario, repository: WireLedger(), clock: StillClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        try #require(store.canSave && store.state.world != nil)
        return store
    }

    /// A window over the game at the interface scale it would use.
    private func wireScaled(_ content: some View, size: CGSize) -> some View {
        let factor = InterfaceScale.automatic.factor(in: size)
        return content
            .frame(width: size.width / factor, height: size.height / factor)
            .gameDialogHost()
            .scaleEffect(factor)
            .frame(width: size.width, height: size.height)
    }

    private func wireSnapshot(_ host: NSView, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["GAME_DIALOG_SNAPSHOTS"],
              let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
    }

    nonisolated private static let wireSizes = [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440),
                                CGSize(width: 820, height: 600), CGSize(width: 1_440, height: 560),
                                CGSize(width: 600, height: 540)]

    /// The library is a workspace: its decisions stack above it, Escape
    /// leaves the decision for the same page first, and Return never
    /// prepays. Only the second Escape closes the library.
    @Test(arguments: wireSizes)
    func theLibraryKeepsItsPageUnderADeskDecision(_ size: CGSize) throws {
        let store = try wireCareer()
        let desk = WireDesk()
        let credits = store.state.player.credits
        let (window, host) = window(wireScaled(WireLibraryScene(store: store, desk: desk), size: size), size: size)
        defer { window.close() }
        try wireSnapshot(host, "library-\(Int(size.width))x\(Int(size.height))")
        desk.question = .start(WireMandate(), in: store.state)
        settle(host)
        try wireSnapshot(host, "library-start-\(Int(size.width))x\(Int(size.height))")
        press(.enter, in: window)
        #expect(desk.question != nil && desk.events.isEmpty, "Return never prepays")
        #expect(store.state.player.credits == credits && store.state.ongoingMaster == nil)
        press(.escape, in: window)
        #expect(desk.question == nil)
        #expect(desk.events.isEmpty, "Escape left the decision, not the library")
        #expect(store.state.player.credits == credits && store.state.ongoingMaster == nil)
        press(.escape, in: window)
        #expect(desk.events == ["library closed"])
        press(.escape, in: window)
        #expect(desk.events == ["library closed"], "A closed library answers nothing")
    }

    /// Every page renders from a saved career; before the first delivery
    /// the desk is locked and preview-only, and Escape still closes the
    /// library without committing anything.
    @Test func theLibraryRendersEachPageAndClosesFromTheLockedDesk() throws {
        let store = try wireCareer()
        let size = CGSize(width: 1_440, height: 900)
        for page in WireLibrary.Page.allCases {
            let (window, host) = window(wireScaled(WireLibraryScene(store: store, desk: WireDesk(), page: page), size: size), size: size)
            defer { window.close() }
            try wireSnapshot(host, "library-\(page.rawValue)")
            #expect(store.canSave, "A saved career isn't preview-only")
        }
        // Before the first delivery the desk is locked, in words.
        let fresh = try career()
        #expect(fresh.state.world == nil && !fresh.canSave)
        let locked = WireDesk()
        let before = fresh.state
        let (window, host) = window(wireScaled(WireLibraryScene(store: fresh, desk: locked), size: CGSize(width: 1_140, height: 780)),
                                    size: CGSize(width: 1_140, height: 780))
        defer { window.close() }
        try wireSnapshot(host, "library-locked")
        press(.enter, in: window)
        #expect(locked.events.isEmpty && fresh.state == before, "Return on the locked desk does nothing")
        press(.escape, in: window)
        #expect(locked.events == ["library closed"] && fresh.state == before)
    }

    /// The real keys: Ongoing Game Master, then Start series. The desk's own
    /// plate opens above the library; Return never prepays; Escape returns
    /// to the same page with the series still selected, so the same key
    /// asks again and the plate's own Prepay key charges exactly once.
    @Test func theDesksOwnKeyAsksAboveTheLibraryAndEscapeStepsBack() throws {
        let store = try wireCareer()
        let desk = WireDesk()
        let credits = store.state.player.credits
        let size = CGSize(width: 1_440, height: 900)
        let (window, host) = window(wireScaled(WireLibraryScene(store: store, desk: desk), size: size), size: size)
        defer { window.close() }
        // The real keys, by position in this 1,440 × 900 window, measured from
        // its GAME_DIALOG_SNAPSHOTS renders; remeasure if the desk layout moves.
        click(763, 262, in: window)               // Ongoing Game Master
        try wireSnapshot(host, "library-series")
        click(574, 603, in: window)               // Start series · 36 cr…
        try wireSnapshot(host, "library-desk-start")
        press(.enter, in: window)
        #expect(store.state.player.credits == credits && store.state.ongoingMaster == nil, "Return never prepays")
        press(.escape, in: window)
        #expect(desk.events.isEmpty, "The first Escape answered the desk's own plate, not the library")
        #expect(store.state.player.credits == credits && store.state.ongoingMaster == nil)
        try wireSnapshot(host, "library-series-after")
        // Same page, series still chosen: the same key asks again, and
        // the plate's Prepay key is what charges.
        click(574, 603, in: window)               // Start series · 36 cr…
        click(956, 604, in: window)               // Prepay 36 cr, on the plate
        #expect(store.state.player.credits == credits - 36, "Prepaid once, from the plate")
        #expect(store.state.ongoingMaster?.remaining == 6)
        #expect(desk.events.isEmpty, "The library stayed open")
        try wireSnapshot(host, "library-series-started")
        press(.escape, in: window)
        #expect(desk.events == ["library closed"])
        #expect(store.state.player.credits == credits - 36)
    }

    /// Prepaying uses the terms on the plate. A repeated key can't open a
    /// second agreement or charge twice; stopping refunds once.
    @Test func gameMasterDecisionsActOnlyOnWhatWasShown() throws {
        let store = try wireCareer()
        var terms = WireMandate()
        terms.count = 4
        terms.intensity = .light
        let credits = store.state.player.credits
        let ask = WireDeskQuestion.start(terms, in: store.state)
        let start = WireDeskDecision.dialog(ask, store: store) { _ in }
        #expect(start.identifier == "master.start.plate" && start.title == "Start a standing agreement?")
        #expect(start.actions.map(\.id) == ["master.start.confirm"] && start.actions.map(\.role) == [.standard],
                "Prepaying never answers Return")
        #expect(start.actions.first?.title == "Prepay 12 cr")
        #expect(start.cancel.id == "master.start.cancel")
        // A second plate asked before the first was answered.
        let later = WireDeskQuestion.start(terms, in: store.state)
        #expect(WireDeskDecision.answer(ask, store: store) == nil)
        #expect(store.state.player.credits == credits - 12)
        let grant = try #require(store.state.ongoingMaster)
        #expect(grant.terms == terms)
        #expect(WireDeskDecision.answer(ask, store: store) == "The Wire already has a booking. Nothing was charged.")
        #expect(store.state.player.credits == credits - 12 && store.state.wireAgreements.count == 1)

        let shown = WireDeskQuestion.stop(grant, store: store)
        let stop = WireDeskDecision.dialog(shown, store: store) { _ in }
        #expect(stop.actions.map(\.role) == [.destructive] && stop.cancel.title == "Keep running")
        #expect(WireDeskDecision.answer(shown, store: store) == nil)
        #expect(store.state.player.credits == credits && store.agentLink.access == .off)
        #expect(WireDeskDecision.answer(shown, store: store) == "This agreement has already ended. Nothing changed.")
        #expect(store.state.player.credits == credits, "No second refund")
        // The series came and went while the second plate was open: its
        // prepayment can't be reused, though the desk is free again.
        #expect(WireDeskDecision.answer(later, store: store)
                == "The Wire’s bookings changed since you asked. Nothing was charged. Ask again to review the current terms.")
        #expect(store.state.player.credits == credits && store.state.ongoingMaster == nil && store.state.wireAgreements.count == 1)
        #expect(WireDeskDecision.dialog(later, store: store) { _ in }.message
                == "Nothing was charged. Close this and ask again to review the current terms.")
        for gone in [WireDeskQuestion.cancelCommission("missing"), shown, later] {
            #expect(WireDeskDecision.answer(gone, store: store) != nil)
            let stale = WireDeskDecision.dialog(gone, store: store) { _ in }
            #expect(stale.identifier == "wire.desk.stale" && stale.tone == .refusal && stale.actions.isEmpty,
                    "A plate for something already gone or changed offers only the way back")
        }
        #expect(store.state.player.credits == credits && store.state.wireAgreements.count == 1)
    }

    private func wireSupplierCareer() throws -> GameStore {
        let store = try wireCareer(GameContent.coreLoop)
        try store.installContent(Data("""
            {"namespace":"pilot.hatches","schemaVersion":1,"revision":1,"title":"Inspection","stories":[{
              "id":"hatches","slot":"scrap","scope":"System","headline":"Ports adopt a shared airlock standard",
              "report":"Ports are buying test rigs.","update":"The inspections have begun.","resolution":"The locks passed.",
              "supplyProgram":"ceres.airlocks","leadDays":120,"durationDays":450,"recoveryDays":120,"impacts":[
                {"station":"station.ceres-mining-one","commodity":"commodity.machinery","demandMilliPerDay":95,"delayDays":25},
                {"station":"station.ceres-mining-one","commodity":"commodity.water","supplyMilliPerDay":50},
                {"station":"station.earth-luna-gateway","commodity":"commodity.machinery","demandMilliPerDay":80}
              ]}]}
            """.utf8))
        for _ in 0..<20 where !store.state.needsSupplyReview {
            let next = try #require(store.state.world?.nextAnnouncement)
            try #require(store.send(.advanceTime(to: next)).wasAccepted)
        }
        try #require(store.send(.reviewSupply).wasAccepted)
        return store
    }

    @Test(arguments: wireSizes)
    func passingOnASupplierShowsBothRoutesAndEscapeChangesNothing(_ size: CGSize) throws {
        let store = try wireSupplierCareer()
        let entry = try #require(store.state.supplyDecisions.first)
        let desk = WireDesk()
        desk.pass = entry.id
        let scene = wireScaled(Color.black.gameDialog(item: Binding(get: { desk.pass }, set: { desk.pass = $0 })) { id in
            SupplierPass.dialog(store: store, id: id) { desk.events.append("answer \($0 ?? "saved")") }
        }, size: size)
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        try wireSnapshot(host, "supplier-\(Int(size.width))x\(Int(size.height))")
        press(.enter, in: window)
        #expect(desk.pass == entry.id && desk.events.isEmpty, "Return never awards the license")
        press(.escape, in: window)
        #expect(desk.pass == nil && desk.events.isEmpty)
        #expect(store.state.supplyDecisions.first == entry, "Escape left the tender open")
    }

    @Test func passingAwardsOnceAndOnlyTheOpenTender() throws {
        let store = try wireSupplierCareer()
        let entry = try #require(store.state.supplyDecisions.first)
        var reports: [String?] = []
        let dialog = SupplierPass.dialog(store: store, id: entry.id) { reports.append($0) }
        let rival = store.catalog.portName(entry.program.alternate.origin)
        #expect(dialog.title == "Award the contract to \(rival)?")
        #expect(dialog.message == "This closes the qualification job. Only \(entry.program.alternate.name) will become a standing route.")
        #expect(dialog.identifier == "wire.supplier.pass.plate" && dialog.cancel.id == "wire.supplier.pass.keep")
        #expect(dialog.actions.map(\.id) == ["wire.supplier.pass.confirm"] && dialog.actions.map(\.role) == [.destructive])
        #expect(SupplierPass.answer(store: store, id: "ceres.other") != nil)
        #expect(store.state.supplyDecisions.first?.award == nil, "A different license awards nothing")
        dialog.actions[0].perform()
        #expect(reports == [nil])
        #expect(store.state.supplyDecisions.first?.award?.reason == .declined)
        let awarded = store.state
        dialog.actions[0].perform()
        #expect(reports.last == "This license was already awarded. Nothing changed.")
        #expect(store.state == awarded, "A repeated key changes nothing")
        let stale = SupplierPass.dialog(store: store, id: entry.id) { _ in }
        #expect(stale.identifier == "wire.supplier.pass.stale" && stale.tone == .refusal && stale.actions.isEmpty)
    }

    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440), CGSize(width: 820, height: 600)])
    func decliningADispatchClosesOnlyThatLetter(_ size: CGSize) throws {
        let store = try wireCareer(GameContent.coreLoop)
        try store.installContent(GameContent.familyBusiness())
        let run = try #require(store.state.correspondence.first)
        let visit = try #require(run.active)
        let ask = CampaignDeclineRequest(run: run.id, step: visit.id)
        let desk = WireDesk()
        desk.decline = ask
        let before = store.state
        let scene = wireScaled(Color.black.gameDialog(item: Binding(get: { desk.decline }, set: { desk.decline = $0 })) { ask in
            CampaignDecline.dialog(store: store, ask: ask) { desk.events.append("answer \($0 ?? "saved")") }
        }, size: size)
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        try wireSnapshot(host, "decline-\(Int(size.width))x\(Int(size.height))")
        press(.enter, in: window)
        #expect(desk.decline == ask && desk.events.isEmpty, "Return never declines")
        press(.escape, in: window)
        #expect(desk.decline == nil && store.state == before, "Escape kept the dispatch")

        var reports: [String?] = []
        let dialog = CampaignDecline.dialog(store: store, ask: ask) { reports.append($0) }
        #expect(dialog.title == "Decline this dispatch?" && dialog.identifier == "wire.campaign.decline.plate")
        #expect(dialog.actions.map(\.role) == [.destructive] && dialog.cancel.title == "Keep the dispatch")
        #expect(CampaignDecline.answer(store: store, ask: CampaignDeclineRequest(run: run.id, step: "elsewhere")) != nil)
        #expect(store.state == before, "Another letter's step declines nothing")
        dialog.actions[0].perform()
        #expect(reports == [nil])
        #expect(store.state.correspondence.first?.active == nil)
        let answered = store.state
        dialog.actions[0].perform()
        #expect(reports.last == "This dispatch is no longer open. Nothing was declined.")
        #expect(store.state == answered)
        #expect(CampaignDecline.dialog(store: store, ask: ask) { _ in }.identifier == "wire.campaign.decline.stale")
    }
}
