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
        // No open or close animation: while the screen is locked each one stalls and strands a thread.
        window.animationBehavior = .none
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

    /// The footer is one row on a wide plate and stacks the primary key
    /// above Cancel on a narrow one. Whichever arrangement took the last
    /// key, Escape and Return answer the next plate in the other: Escape
    /// on a wide plate after a narrow one, Return on a narrow plate after a
    /// wide one, and the reverse.
    @Test func escapeAndReturnAnswerAfterTheFooterRearranges() throws {
        let log = Log()
        let scene = Color.black
            .gameDialog(item: log.binding, onDismiss: { log.events.append("dismissed") }) { value in
                GameDialog("Board the party?", department: "Passenger gate", identifier: "test.footer", actions: [
                    GameDialogAction("Review without them", id: "test.footer.skip") { log.events.append("skip \(value)") },
                    GameDialogAction("Add and review", id: "test.footer.add", role: .primary) { log.events.append("add \(value)") },
                ], cancel: GameDialogCancel(id: "test.footer.cancel") { log.events.append("cancel \(value)") })
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .gameDialogHost()
        let wide = CGSize(width: 900, height: 640), narrow = CGSize(width: 380, height: 640)
        let (window, host) = window(scene, size: wide)
        defer { window.close() }
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        func read(_ object: NSObject, _ getter: String) -> Any? {
            object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
        }
        func frame(_ id: String, in node: Any) -> CGRect? {
            guard let object = node as? NSObject else { return nil }
            if read(object, "accessibilityIdentifier") as? String == id { return read(object, "accessibilityFrame") as? CGRect }
            return ((read(object, "accessibilityChildren") as? [Any]) ?? []).lazy.compactMap { frame(id, in: $0) }.first
        }
        /// Asks at `size` and checks the footer is laid out as expected there.
        func ask(_ value: Int, at size: CGSize, stacked: Bool) throws {
            window.setContentSize(size)
            log.item = value
            settle(host)
            let add = try #require(frame("test.footer.add", in: host)), cancel = try #require(frame("test.footer.cancel", in: host))
            // Screen coordinates: a key above another has the greater y.
            #expect((add.minY > cancel.maxY) == stacked, "Return's key is \(stacked ? "above" : "beside") Cancel at \(size)")
        }

        try ask(1, at: narrow, stacked: true)
        press(.escape, in: window)
        try ask(2, at: wide, stacked: false)
        press(.escape, in: window)
        #expect(log.events == ["cancel 1", "dismissed", "cancel 2", "dismissed"], "Escape after a narrow Escape: \(log.events)")
        try ask(3, at: narrow, stacked: true)
        press(.escape, in: window)
        #expect(log.events.suffix(2) == ["cancel 3", "dismissed"], "Escape after a wide Escape: \(log.events)")
        try ask(4, at: wide, stacked: false)
        press(.enter, in: window)
        try ask(5, at: narrow, stacked: true)
        press(.escape, in: window)
        try ask(6, at: wide, stacked: false)
        press(.enter, in: window)
        try ask(7, at: narrow, stacked: true)
        press(.enter, in: window)
        #expect(log.events.suffix(8) == ["add 4", "dismissed", "cancel 5", "dismissed", "add 6", "dismissed",
                                         "add 7", "dismissed"],
                "Each key answered only its own plate, once: \(log.events)")
        #expect(log.item == nil)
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
        #expect(terms == "Boards when you depart. Leave by \(GameTimeText.stamp(cabin.closesAt)). Paid on landing by \(GameTimeText.stamp(cabin.dueAt)). Land later and they ride free.")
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

// MARK: - Trade and project decisions

/// A question the tests can ask again: reassigning it redraws the window.
@MainActor @Observable
private final class Asked<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
    var binding: Binding<Value> { Binding(get: { self.value }, set: { self.value = $0 }) }
}

/// Surrender, the two waits in port, the sponsored flight and the supply
/// chain: each asks with the game's own plate, sends only the terms the
/// captain reviewed, and leaves the career untouched when cancelled.
extension GameDialogTests {
    /// The same career with `edit` applied, as a fresh in-memory store.
    private func career(_ edit: (inout GameState, GameCatalog) throws -> Void) throws -> GameStore {
        let signed = try career()
        var state = signed.state
        try edit(&state, signed.catalog)
        return GameStore(scenario: GameScenario(catalog: signed.catalog, initialState: state), repository: nil,
                         clock: StillClock(), gameSecondsPerRealSecond: 0, uptime: { 1_000 })
    }

    private func recordingDock(_ store: GameStore, results: @escaping (GameFeedback) -> Void) throws -> Dock {
        let station = try #require(store.state.player.currentStation.flatMap { store.catalog.stations[$0] })
        let layout = StationLayout(size: CGSize(width: 1_140, height: 704), sizeClass: .regular, folded: false, largeText: false)
        return Dock(store: store, station: station, ship: try #require(store.state.player.boardedShip),
                    layout: layout, assistance: nil, show: { _ in }, service: { _ in }, reviewJob: { _ in },
                    trade: { _ in }, plan: { _ in }, feedback: results)
    }

    /// Free cargo aboard, with the dock's warehouse for it filled so it has
    /// no bid: the only state in which the exchange offers a surrender.
    private func fullWarehouse() throws -> (GameStore, CommodityID) {
        let probe = try career()
        let ship = try #require(probe.state.player.boardedShip)
        let item = try #require(ship.freeCargo.filter { $0.value > 1 }.keys.sorted { $0.rawValue < $1.rawValue }.first,
                                "The starting hold carries more than one free unit of something")
        let store = try career { state, catalog in
            let book = try state.pricing(at: ceres, for: item, catalog: catalog)
            state.markets[ceres]?.listings[item]?.stockMilli = book.rule.storageCapacity * 1_000
        }
        #expect(try store.state.pricing(at: ceres, for: item, catalog: store.catalog).warehouseRoom == 0)
        return (store, item)
    }

    private func marketSnapshot(_ host: NSView, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["GAME_DIALOG_SNAPSHOTS"],
              let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
    }

    /// The scaled game viewport over the Ceres dock, as the window draws it.
    private func viewport(_ size: CGSize, @ViewBuilder _ content: () -> some View) -> some View {
        let factor = InterfaceScale.automatic.factor(in: size)
        return ZStack {
            Image("port.ceres.mining.background").resizable().aspectRatio(contentMode: .fill)
            content()
        }
        .frame(width: size.width / factor, height: size.height / factor)
        .clipped()
        .gameDialogHost()
        .scaleEffect(factor)
        .frame(width: size.width, height: size.height)
    }

    // MARK: Surrender

    @Test func surrenderNamesWhatLeavesWhatItCostAndWhatStays() throws {
        let (store, item) = try fullWarehouse()
        let ship = try #require(store.state.player.boardedShip)
        let free = ship.freeCargo[item, default: 0]
        let dock = try recordingDock(store) { _ in }
        let request = try #require(SurrenderRequest(item: item, count: 1, state: store.state))
        var done = 0
        let dialog = SurrenderDecision.dialog(dock: dock, request: request) { done += 1 }
        let good = store.catalog.good(item)
        #expect(dialog.title == "Surrender cargo?")
        #expect(dialog.message == "Remove 1 × \(good) from the hold for 0 cr. This cannot be undone.")
        #expect(dialog.department == "Cargo hold · Ceres")
        #expect(dialog.identifier == "exchange.surrender.prompt")
        #expect(dialog.actions.map(\.id) == ["exchange.surrender.confirm"])
        #expect(dialog.actions.map(\.role) == [.destructive], "Nothing answers Return")
        #expect(dialog.actions[0].isEnabled)
        #expect(dialog.cancel.id == "exchange.surrender.cancel" && dialog.cancel.title == "Cancel")
        let rows = SurrenderDecision.terms(dock: dock, request: request)
        #expect(rows.first?.key == "paid" && rows.first { $0.key == "hold" }?.detail?.hasPrefix("Frees ") == true)
        #expect(rows.contains { $0.key == "hold" } && rows.contains { $0.key == "kept" && $0.value.hasPrefix("\(free - 1) ×") })
        #expect(rows.first { $0.key == "paid" }?.value == "0 cr")

        dialog.cancel.perform()
        #expect(store.state.player.boardedShip?.freeCargo[item] == free && done == 0, "Cancel leaves the hold alone")

        // More than is free, or a warehouse with room again: refused, even if called.
        let greedy = try #require(SurrenderRequest(item: item, count: free + 1, state: store.state))
        let over = SurrenderDecision.dialog(dock: dock, request: greedy) { done += 1 }
        #expect(!over.actions[0].isEnabled && over.actions[0].help == "Only \(free) free aboard now.")
        over.actions[0].perform()
        let roomy = try career()
        let open = SurrenderDecision.dialog(dock: try recordingDock(roomy) { _ in },
                                            request: try #require(SurrenderRequest(item: item, count: 1, state: store.state))) { done += 1 }
        #expect(!open.actions[0].isEnabled && open.actions[0].help == "The warehouse has room again. Sell it instead.")
        open.actions[0].perform()
        #expect(store.state.player.boardedShip?.freeCargo[item] == free && done == 0)
        #expect(roomy.state.player.boardedShip?.freeCargo[item] == free)

        dialog.actions[0].perform()
        #expect(store.state.player.boardedShip?.freeCargo[item] == free - 1 && done == 1, "Exactly the reviewed unit")
    }

    /// Over the dock at the smallest and a large window: Return never
    /// surrenders, Escape keeps the cargo, and two presses of the key give
    /// up the reviewed cargo once.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440)])
    func surrenderPlateActsOnceAndOnlyOnPurpose(_ size: CGSize) throws {
        let (store, item) = try fullWarehouse()
        let ship = try #require(store.state.player.boardedShip)
        let free = ship.freeCargo[item, default: 0]
        let credits = store.state.player.credits
        var done = 0
        let dock = try recordingDock(store) { _ in }
        let request = try #require(SurrenderRequest(item: item, count: 1, state: store.state))
        let asking = Asked<SurrenderRequest?>(request)
        let scene = viewport(size) {
            Color.clear.gameDialog(item: asking.binding) { SurrenderDecision.dialog(dock: dock, request: $0) { done += 1 } }
        }
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        try marketSnapshot(host, "surrender-\(Int(size.width))x\(Int(size.height))")
        press(.enter, in: window)
        #expect(asking.value != nil && done == 0, "Return never surrenders")
        press(.escape, in: window)
        #expect(asking.value == nil && done == 0)
        #expect(store.state.player.boardedShip?.freeCargo[item] == free && store.state.player.credits == credits)

        let again = try #require(SurrenderRequest(item: item, count: 1, state: store.state))
        asking.value = again
        settle(host)
        try pressTwice("exchange.surrender.confirm", in: host)
        #expect(asking.value == nil && done == 1)
        #expect(store.state.player.boardedShip?.freeCargo[item] == free - 1, "Two presses surrender the reviewed unit once")
        #expect(store.state.player.credits == credits)
    }

    /// Presses a plate key twice as an assistive client would, without
    /// letting the first press settle.
    private func pressTwice(_ id: String, in host: NSView) throws {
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
            for child in (read(object, "accessibilityChildren") as? [Any]) ?? [] {
                if let found = find(child) { return found }
            }
            return nil
        }
        var key: NSObject?
        for _ in 0..<20 where key == nil {
            key = find(host)
            if key == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        }
        let element = try #require(key, "\(id) is on the plate")
        let selector = NSSelectorFromString("accessibilityPerformPress")
        typealias Press = @convention(c) (AnyObject, ObjectiveC.Selector) -> Bool
        let call = unsafeBitCast(element.method(for: selector), to: Press.self)
        _ = call(element, selector)
        _ = call(element, selector)
        settle(host)
    }

    // MARK: Waiting in port

    @Test func theBeltWaitRunsOnlyTheReviewedDate() throws {
        let store = try career()
        let region = try #require(store.catalog.belt)
        let claim = try #require(store.state.beltClaim(in: store.catalog))
        #expect(region.hub == ceres)
        let until = store.state.currentTime.addingDays(5)
        let wait = ApprovedWait(until: until, port: ceres, ship: store.state.player.activeShip)
        var sent: [GameCommand] = []
        let dialog = BeltWaitDecision.dialog(store: store, region: region, claim: claim, current: until, wait: wait) { sent.append($0) }
        #expect(dialog.title == "Advance to \(GameTimeText.stamp(until))?")
        #expect(dialog.message == "Markets, events and unsigned freight deadlines will advance.")
        #expect(dialog.identifier == "belt.wait.prompt" && dialog.cancel.id == "belt.wait.cancel")
        #expect(dialog.actions.map(\.id) == ["belt.wait.confirm"] && dialog.actions[0].role == .primary)
        #expect(dialog.actions[0].title == "Wait until \(GameTimeText.day(until))")
        let rows = BeltWaitDecision.terms(store: store, claim: claim, wait: wait)
        #expect(rows.first?.key == "call" && rows.contains { $0.key == "wait" } && rows.last?.key == "unchanged")

        // The desk now offers another date: the reviewed one is refused.
        let moved = BeltWaitDecision.dialog(store: store, region: region, claim: claim,
                                            current: until.addingDays(1), wait: wait) { sent.append($0) }
        #expect(!moved.actions[0].isEnabled)
        moved.actions[0].perform()
        dialog.cancel.perform()
        #expect(sent.isEmpty)
        dialog.actions[0].perform()
        #expect(sent == [.advanceTime(to: until)])
    }

    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440), CGSize(width: 820, height: 600)])
    func theBeltWaitPlateKeepsTheClockUntilConfirmed(_ size: CGSize) throws {
        let store = try career()
        let region = try #require(store.catalog.belt)
        let claim = try #require(store.state.beltClaim(in: store.catalog))
        let start = store.state.currentTime
        let until = start.addingDays(3)
        var sends = 0
        let asking = Asked<ApprovedWait?>(ApprovedWait(until: until, port: ceres, ship: store.state.player.activeShip))
        let scene = viewport(size) {
            Color.clear.gameDialog(item: asking.binding) { wait in
                BeltWaitDecision.dialog(store: store, region: region, claim: claim, current: until, wait: wait) {
                    sends += 1
                    store.send($0)
                }
            }
        }
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        try marketSnapshot(host, "belt-wait-\(Int(size.width))x\(Int(size.height))")
        press(.escape, in: window)
        #expect(asking.value == nil && sends == 0 && store.state.currentTime == start, "Escape leaves the clock")
        asking.value = ApprovedWait(until: until, port: ceres, ship: store.state.player.activeShip)
        settle(host)
        press(.enter, in: window, settling: false)
        press(.enter, in: window)
        #expect(asking.value == nil && sends == 1 && store.state.currentTime == until, "Return waits once, to the reviewed time")
    }

    @Test func theProjectWaitWarnsThatThePostingCloses() throws {
        let store = try career()
        let loadable = store.state.board.offers.filter { $0.origin == ceres && $0.isOpen(at: store.state.currentTime) }
            .compactMap { offer in
                (try? store.transferPlanner.freightWindow(for: offer, state: store.state, catalog: store.catalog)).map { (offer, $0) }
            }
        let (offer, range) = try #require(loadable.first, "Some posting at Ceres fits the starting hold")
        let window = range.efficient ?? range.now
        let until = GameTime(elapsedSeconds: max(window.departureElapsedSeconds, offer.acceptUntil.elapsedSeconds + 3_600))
        let wait = ApprovedWait(until: until, port: ceres, ship: store.state.player.activeShip)
        var results: [GameFeedback] = []
        let dock = try recordingDock(store) { results.append($0) }
        let dialog = ProjectWaitDecision.dialog(dock: dock, offer: offer, window: window, current: until, wait: wait)
        #expect(dialog.title == "Wait for the loaded window?")
        #expect(dialog.message == "Prices and jobs can change. You’ll stay docked. No cargo or fuel will be bought.")
        #expect(dialog.actions.map(\.id) == ["project.wait.confirm"] && dialog.cancel.id == "project.wait.cancel")
        #expect(dialog.actions[0].title == "Wait until " + GameTimeText.stamp(until))
        let rows = ProjectWaitDecision.terms(dock: dock, offer: offer, window: window, wait: wait)
        let posting = try #require(rows.first { $0.key == "posting" })
        #expect(posting.tone == .warning && posting.value == "Closes " + GameTimeText.stamp(offer.acceptUntil))
        #expect(rows.contains { $0.key == "board" }, "The posting itself closes before the window")
        let start = store.state.currentTime
        let stale = ProjectWaitDecision.dialog(dock: dock, offer: offer, window: window, current: nil, wait: wait)
        #expect(!stale.actions[0].isEnabled)
        stale.actions[0].perform()
        dialog.cancel.perform()
        #expect(results.isEmpty && store.state.currentTime == start)
        dialog.actions[0].perform()
        #expect(results.count == 1 && store.state.currentTime == until)
    }

    // MARK: Sponsored delivery

    @Test func theSponsoredFlightSendsOnlyTheReviewedTerms() throws {
        let store = try career { state, _ in
            state.player.credits = 0
            if let id = state.player.activeShip {
                state.player.ownedShips[id]?.fuel = 0
                state.player.ownedShips[id]?.lots = []
            }
        }
        let route = try #require(store.transferPlanner.sponsorship(for: store.state, catalog: store.catalog))
        let ship = try #require(store.state.player.activeShip)
        var results: [GameFeedback] = []
        let dock = try recordingDock(store) { results.append($0) }
        let ask = SponsoredAsk(route: route, port: ceres, ship: ship)
        let dialog = SponsoredDecision.dialog(dock: dock, current: route, ask: ask)
        let port = store.catalog.portName(route.destination)
        #expect(dialog.title == "Accept sponsored delivery?")
        #expect(dialog.identifier == "sponsored.prompt" && dialog.cancel.id == "sponsored.cancel")
        #expect(dialog.actions.map(\.id) == ["sponsored.depart"] && dialog.actions[0].role == .primary)
        #expect(dialog.actions[0].title == (route.waitUntil == nil ? "Depart for \(port)" : "Wait and depart for \(port)"))
        #expect(dialog.message == "We’ll use your tank fuel first. The sealed crate leaves the hold at \(port) on \(GameTimeText.stamp(route.arrival)).")
        #expect(dialog.cancel.title == "Cancel")
        let rows = SponsoredDecision.terms(dock: dock, ask: ask, current: route)
        #expect(rows.map(\.key).starts(with: ["departs", "arrives", "pay", "fuel"]))
        #expect(rows.first { $0.key == "arrives" }?.value == GameTimeText.stamp(route.arrival))

        // Terms the authority no longer offers are never swapped for new ones.
        let withdrawn = SponsoredDecision.dialog(dock: dock, current: nil, ask: ask)
        #expect(!withdrawn.actions[0].isEnabled)
        withdrawn.actions[0].perform()
        dialog.cancel.perform()
        #expect(results.isEmpty && !store.state.isTravelling)
        dialog.actions[0].perform()
        #expect(results.count == 1 && results.first?.accepted == true)
        #expect(store.state.isTravelling)
    }

    /// A flight that leaves now lands later with each tick of the dock
    /// clock. The reviewed destination and wait still fly; the plate reads
    /// the dates the authority shows now.
    @Test func theSponsoredFlightSurvivesTheDockClock() throws {
        let store = try career { state, _ in
            state.player.credits = 0
            if let id = state.player.activeShip {
                state.player.ownedShips[id]?.fuel = 0
                state.player.ownedShips[id]?.lots = []
            }
        }
        let reviewed = try #require(store.transferPlanner.sponsorship(for: store.state, catalog: store.catalog))
        let ship = try #require(store.state.player.activeShip)
        var results: [GameFeedback] = []
        let dock = try recordingDock(store) { results.append($0) }
        let ticked = GameTime(elapsedSeconds: store.state.currentTime.elapsedSeconds + 60)
        dock.send(.advanceTime(to: ticked))
        #expect(results.count == 1 && results.first?.accepted == true && store.state.currentTime == ticked)
        results.removeAll()
        let now = try #require(store.transferPlanner.sponsorship(for: store.state, catalog: store.catalog))
        #expect(now.destination == reviewed.destination && now.waitUntil == reviewed.waitUntil)
        #expect(now.waitUntil == nil && now != reviewed, "An immediate flight: its landing moved with the clock")
        let ask = SponsoredAsk(route: reviewed, port: ceres, ship: ship)
        let dialog = SponsoredDecision.dialog(dock: dock, current: now, ask: ask)
        #expect(dialog.actions[0].isEnabled, "A minute of dock time doesn't void the review")
        let rows = SponsoredDecision.terms(dock: dock, ask: ask, current: now)
        #expect(rows.first { $0.key == "arrives" }?.value == GameTimeText.stamp(now.arrival))
        dialog.actions[0].perform()
        #expect(results.count == 1 && results.first?.accepted == true && store.state.isTravelling)
    }

    /// The sponsored and project plates over the dock: Escape answers
    /// neither, and the clock, wallet and hold stay where they were.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440)])
    func departurePlatesRenderAndEscapeChangesNothing(_ size: CGSize) throws {
        let store = try career { state, _ in
            state.player.credits = 0
            if let id = state.player.activeShip {
                state.player.ownedShips[id]?.fuel = 0
                state.player.ownedShips[id]?.lots = []
            }
        }
        let route = try #require(store.transferPlanner.sponsorship(for: store.state, catalog: store.catalog))
        let before = store.state
        var results: [GameFeedback] = []
        let dock = try recordingDock(store) { results.append($0) }
        let asking = Asked<SponsoredAsk?>(SponsoredAsk(route: route, port: ceres, ship: try #require(store.state.player.activeShip)))
        let scene = viewport(size) {
            Color.clear.gameDialog(item: asking.binding) { SponsoredDecision.dialog(dock: dock, current: route, ask: $0) }
        }
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        try marketSnapshot(host, "sponsored-\(Int(size.width))x\(Int(size.height))")
        press(.escape, in: window)
        #expect(asking.value == nil && results.isEmpty && store.state == before, "Escape changes nothing")

        let docked = try career()
        let (offer, range) = try #require(docked.state.board.offers.filter { $0.origin == ceres && $0.isOpen(at: docked.state.currentTime) }
            .compactMap { offer in
                (try? docked.transferPlanner.freightWindow(for: offer, state: docked.state, catalog: docked.catalog)).map { (offer, $0) }
            }.first)
        let quote = range.efficient ?? range.now
        let until = GameTime(elapsedSeconds: max(quote.departureElapsedSeconds, offer.acceptUntil.elapsedSeconds + 3_600))
        let projectDock = try recordingDock(docked) { results.append($0) }
        let waiting = Asked<ApprovedWait?>(ApprovedWait(until: until, port: ceres, ship: docked.state.player.activeShip))
        let start = docked.state
        let projectScene = viewport(size) {
            Color.clear.gameDialog(item: waiting.binding) {
                ProjectWaitDecision.dialog(dock: projectDock, offer: offer, window: quote, current: until, wait: $0)
            }
        }
        let (projectWindow, projectHost) = self.window(projectScene, size: size)
        defer { projectWindow.close() }
        try marketSnapshot(projectHost, "project-wait-\(Int(size.width))x\(Int(size.height))")
        press(.escape, in: projectWindow)
        #expect(waiting.value == nil && results.isEmpty && docked.state == start, "Escape leaves the clock")
    }

    // MARK: Supply chain

    /// The workspace over the dock, opened from the asking view's own state
    /// as the exchange opens it: Escape hands nothing off; the ticket key
    /// hands off the good shown, once, and closes the workspace.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440), CGSize(width: 820, height: 600)])
    func theSupplyChainHandsOffTheItemShownOnce(_ size: CGSize) throws {
        let store = try career()
        let dock = try recordingDock(store) { _ in }
        let water = CommodityID(rawValue: "commodity.water")
        let log = Log()
        let factor = InterfaceScale.automatic.factor(in: size)
        let scene = SupplyOpener(dock: dock, item: water, log: log)
            .frame(width: size.width / factor, height: size.height / factor)
            .gameDialogHost()
            .scaleEffect(factor)
            .frame(width: size.width, height: size.height)
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        try marketSnapshot(host, "supply-\(Int(size.width))x\(Int(size.height))")
        press(.escape, in: window)
        #expect(log.events == ["closed"], "Escape closes without a ticket")
        press(.command("o"), in: window)
        press(.enter, in: window, settling: false)
        press(.enter, in: window)
        #expect(log.events == ["closed", "trade commodity.water", "closed"], "One ticket, for the good shown")
    }
}

// MARK: - Planned work and changed terms

/// Selling or surrendering free cargo the boarded hull's plan needs for
/// its first leg: the ticket and plate say how many units it leaves short
/// and for which work, and a surrender reviewed on other terms is refused.
extension GameDialogTests {
    private var water: CommodityID { CommodityID(rawValue: "commodity.water") }
    private var vesta: StationID { StationID(rawValue: "station.vesta-quiet-works") }

    /// A career docked at Ceres with its water warehouse full, the Vesta
    /// coolant job (and optionally a twin posting of it) open, and the
    /// water for one job aboard.
    private func plannedWater(twin: Bool = false) throws -> (GameStore, FreightOffer, FreightOffer?) {
        let probe = try career()
        let job = try #require(probe.state.board.offers.first {
            $0.origin == ceres && $0.destination == vesta && $0.commodity == water && $0.isOpen(at: probe.state.currentTime)
        }, "Ceres posts water for Vesta")
        var copy: FreightOffer?
        if twin {
            var posting = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
            // The same terms posted a second earlier: every date moves with it.
            for (key, time) in [("postedAt", job.postedAt), ("acceptUntil", job.acceptUntil), ("dueAt", job.dueAt),
                                ("earlyBy", job.earlyBy), ("priorityBy", job.priorityBy)] {
                posting[key] = ["elapsedSeconds": time.elapsedSeconds - 1]
            }
            copy = try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: posting))
        }
        // Buy the water first: filling the warehouse after leaves it no room.
        let ship = try #require(probe.state.player.activeShip)
        let aboard = probe.state.player.boardedShip?.freeCargo[water] ?? 0
        if aboard < job.quantity {
            try #require(probe.send(.buy(commodity: water, quantity: job.quantity - aboard, station: ceres, ship: ship)).wasAccepted)
        }
        let store = try career { state, catalog in
            state = probe.state
            if let copy {
                var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
                var board = try #require(json["board"] as? [String: Any])
                var offers = try #require(board["offers"] as? [Any])
                offers.append(try JSONSerialization.jsonObject(with: JSONEncoder().encode(copy)))
                board["offers"] = offers
                json["board"] = board
                state = try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: json))
            }
            let book = try state.pricing(at: ceres, for: water, catalog: catalog)
            state.markets[ceres]?.listings[water]?.stockMilli = book.rule.storageCapacity * 1_000
        }
        try #require(store.state.player.boardedShip?.freeCargo[water] == job.quantity)
        #expect(try store.state.pricing(at: ceres, for: water, catalog: store.catalog).warehouseRoom == 0)
        return (store, job, copy)
    }

    /// Save `stops` as the boarded hull's plan from Ceres.
    private func plan(_ store: GameStore, _ stops: [ItineraryStop]) throws {
        let ship = try #require(store.state.player.activeShip)
        let revision = store.state.voyagePlan(for: ship)?.revision ?? 0
        let result = store.send(.editVoyagePlan(VoyageItinerary(origin: ceres, stops: stops), ship: ship, revision: revision))
        try #require(result.wasAccepted, "\(result)")
    }

    /// The reported case: the water for the Vesta job aboard, riding
    /// through Mars first. One unit surrendered or sold leaves it one short,
    /// named on the plate and the ticket; the plan's own buy covers it.
    @Test func givingUpPlannedWaterNamesTheShortLeg() throws {
        let (store, job, _) = try plannedWater()
        try plan(store, [ItineraryStop(port: mars, through: [job]), ItineraryStop(port: vesta)])
        let request = try #require(SurrenderRequest(item: water, count: 1, state: store.state))
        let short = try #require(request.reviewed.plan, "One unit short for the planned job")
        #expect(short.leg == mars && short.units == 1 && short.added == 1 && short.buying == 0)
        #expect(short.jobs.map(\.id) == [job.id] && short.jobs.first?.covered == job.quantity - 1)
        #expect(short.jobs.first?.destination == vesta)
        let dock = try recordingDock(store) { _ in }
        let rows = SurrenderDecision.terms(dock: dock, request: request)
        let row = try #require(rows.first { $0.key == "plan" })
        #expect(row.tone == .warning && row.value == "1 × Water short")
        #expect(row.detail?.contains("\(job.lane.name) for Vesta") == true && row.detail?.contains("Mars") == true)
        #expect(!(row.value + (row.detail ?? "")).contains("signed"), "Never says the work is signed")
        #expect(row.detail?.contains("more than now") == false, "All of the shortage is this surrender’s")
        #expect(rows.first { $0.key == "kept" }?.detail == "Not signed · still for the planned work")
        #expect(SurrenderDecision.dialog(dock: dock, request: request) {}.actions[0].role == .destructive)

        // Selling the same water normally says so too; giving up nothing doesn't.
        #expect(PlannedLoadShortfall(giving: 2, of: water, state: store.state)?.units == 2)
        #expect(PlannedLoadShortfall(giving: 0, of: water, state: store.state) == nil)

        // The plan's own unpaid buy here covers a unit: no shortage is
        // claimed until the sale outruns it, and then it says it counted it.
        try plan(store, [ItineraryStop(port: mars, through: [job], purchases: [PurchaseLimit(item: water, quantity: 1, unitCeiling: 999)]),
                         ItineraryStop(port: vesta)])
        #expect(PlannedLoadShortfall(giving: 1, of: water, state: store.state) == nil)
        let covered = try #require(PlannedLoadShortfall(giving: 3, of: water, state: store.state))
        #expect(covered.units == 2 && covered.added == 2 && covered.buying == 1 && covered.jobs.first?.covered == job.quantity - 2)
        #expect(covered.detail(store.catalog).contains("Counts \(job.quantity - 3) free aboard and 1 to buy here."))
        #expect(try #require(SurrenderRequest(item: water, count: 1, state: store.state)).reviewed.plan == nil)
    }

    /// Two postings of one good on the first leg: the free units and the
    /// plan's buy cover them once, in signing order, and only the work a
    /// sale actually uncovers is named.
    @Test func twoJobsSharingWaterAreCountedOnce() throws {
        let (store, job, twin) = try plannedWater(twin: true)
        let other = try #require(twin)
        #expect(other.id != job.id && other.isOpen(at: store.state.currentTime))
        // Six aboard, six to buy: both covered until one unit goes.
        try plan(store, [ItineraryStop(port: mars, through: [job, other],
                                       purchases: [PurchaseLimit(item: water, quantity: job.quantity, unitCeiling: 999)]),
                         ItineraryStop(port: vesta)])
        let one = try #require(PlannedLoadShortfall(giving: 1, of: water, state: store.state))
        #expect(one.jobs.map(\.id) == [other.id], "The first to sign keeps its six")
        #expect(one.units == 1 && one.jobs.first?.covered == other.quantity - 1)
        // With no buy the second job is short already: the leg's whole
        // shortage is named, and the part the sale adds.
        try plan(store, [ItineraryStop(port: mars, through: [job, other]), ItineraryStop(port: vesta)])
        let none = try #require(PlannedLoadShortfall(giving: 2, of: water, state: store.state))
        #expect(none.jobs.map(\.id) == [job.id, other.id] && none.units == other.quantity + 2 && none.added == 2)
        #expect(none.headline(store.catalog) == "\(other.quantity + 2) × Water short for the planned leg to Mars, 2 more than now")
        // The surrender plate says the same: the whole shortage, and the part it adds.
        let hull = try #require(store.state.player.activeShip)
        let request = try #require(SurrenderRequest(item: water, count: 2, port: ceres, ship: hull, state: store.state))
        let row = try #require(SurrenderDecision.terms(dock: try recordingDock(store) { _ in }, request: request).first { $0.key == "plan" })
        #expect(row.value == "\(other.quantity + 2) × Water short" && row.detail?.hasPrefix("2 more than now · Leg to Mars") == true)
        #expect(SurrenderRequest(item: water, count: 2, port: mars, state: store.state) == nil, "Not the dock that asked")
    }

    /// A surrender reviewed on one set of terms is refused once they
    /// change, even with enough still free and the same key pressed. A
    /// quiet clock or an unrelated plan edit leaves it open.
    @Test func aSurrenderReviewedOnOtherTermsIsRefused() throws {
        let (store, job, _) = try plannedWater()
        try plan(store, [ItineraryStop(port: mars, through: [job]), ItineraryStop(port: vesta)])
        let ship = try #require(store.state.player.activeShip)
        var results: [GameFeedback] = []
        let dock = try recordingDock(store) { results.append($0) }
        let request = try #require(SurrenderRequest(item: water, count: 1, state: store.state))
        var done = 0

        // The clock runs and the plan gains a burn change: the same decision.
        try #require(store.send(.advanceTime(to: GameTime(elapsedSeconds: store.state.currentTime.elapsedSeconds + 60))).wasAccepted)
        try plan(store, [ItineraryStop(port: mars, burn: .express, through: [job]), ItineraryStop(port: vesta)])
        let quiet = SurrenderDecision.dialog(dock: dock, request: request) { done += 1 }
        #expect(quiet.actions[0].isEnabled, "\(String(describing: quiet.actions[0].help))")

        // Another window gives up a unit of the same lot: five still free,
        // but the hold and the shortfall differ from what was reviewed.
        let free = try #require(store.state.player.boardedShip?.freeCargo[water])
        try #require(store.send(.surrender(commodity: water, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        results.removeAll()
        let stale = SurrenderDecision.dialog(dock: dock, request: request) { done += 1 }
        #expect(!stale.actions[0].isEnabled)
        #expect(stale.actions[0].help == "The hold, the plan or its postings changed since you opened this. Close it and review again.")
        stale.actions[0].perform()
        quiet.actions[0].perform()
        #expect(results.isEmpty && done == 0 && store.state.player.boardedShip?.freeCargo[water] == free - 1,
                "The old approval gives up nothing more")

        // Taking the job off the plan changes what a surrender leaves short.
        let fresh = try #require(SurrenderRequest(item: water, count: 1, state: store.state))
        try plan(store, [ItineraryStop(port: mars), ItineraryStop(port: vesta)])
        let replanned = SurrenderDecision.dialog(dock: dock, request: fresh) { done += 1 }
        #expect(!replanned.actions[0].isEnabled)
        replanned.actions[0].perform()
        #expect(results.isEmpty && done == 0)

        // Reviewed again, it goes ahead once.
        let again = try #require(SurrenderRequest(item: water, count: 1, state: store.state))
        let final = SurrenderDecision.dialog(dock: dock, request: again) { done += 1 }
        final.actions[0].perform()
        final.actions[0].perform()
        #expect(done == 1 && store.state.player.boardedShip?.freeCargo[water] == free - 2)
    }

    /// World 31, two jobs for six water each from Ceres: through work for
    /// Vesta signs first, the Mars charter after. The quote's projected
    /// signing makes the second job read "6 aboard are already signed",
    /// though nothing is. The stop and the flight key instead name the
    /// units short, the work and where it goes, counting free water and
    /// the plan's unpaid buy once.
    @Test func twoJobsForOneGoodNameTheShortNotASigning() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let now = store.state.currentTime
        let open = store.state.board.offers.filter { $0.origin == ceres && $0.commodity == water && $0.isOpen(at: now) }
        let vestaJob = try #require(open.first { $0.destination == vesta })
        let marsJob = try #require(open.first { $0.destination == mars })
        let aboard = store.state.player.boardedShip?.freeCargo[water] ?? 0
        if aboard < vestaJob.quantity {
            try #require(store.send(.buy(commodity: water, quantity: vestaJob.quantity - aboard, station: ceres, ship: ship)).wasAccepted)
        }
        try plan(store, [ItineraryStop(port: mars, offer: marsJob, through: [vestaJob]), ItineraryStop(port: vesta)])
        func messages() throws -> (stop: String?, fly: String?, review: VoyageReview) {
            let review = try #require(store.voyageReview())
            let fly: String? = switch store.planAuthorization(.fly) {
            case .failure(let rejection): rejection.message
            case .success: nil
            }
            return (review.stopIssue(0, store.catalog), fly, review)
        }

        // Six aboard, nothing to buy: the Mars job is six short.
        var (stop, fly, review) = try messages()
        #expect(review.quote.stops.first?.issue?.reason == .insufficientCargo)
        let six = try #require(review.shortfall)
        #expect(six.units == marsJob.quantity && six.free == vestaJob.quantity && six.buying == 0 && six.signed == 0)
        #expect(six.jobs.map(\.id) == [marsJob.id], "Through work signs first and is covered")
        let expected = "Stop 1, Mars: " + six.issue(store.catalog)
        #expect(stop == expected && fly == expected, "\(String(describing: stop)) | \(String(describing: fly))")
        #expect(stop?.contains("signed") == false, "Nothing is signed yet")
        #expect(stop?.contains("\(marsJob.quantity) × Water short for \(marsJob.lane.name) for Mars") == true)
        #expect(stop?.contains("Covered \(vestaJob.quantity) of \(vestaJob.quantity + marsJob.quantity): \(vestaJob.quantity) free aboard.") == true)
        #expect(six.added == 0)
        try expectHeldAtVesta(review, vestaJob, store.catalog)
        // Only this hull's plan from this berth: another origin or hull reads nothing.
        let away = VoyageDraft(ship: ship, itinerary: VoyageItinerary(origin: mars, stops: [ItineraryStop(port: vesta, offer: vestaJob)]),
                               revision: 0)
        #expect(PlannedLoadShortfall(draft: away, state: store.state) == nil)
        let other = VoyageDraft(ship: ShipID(rawValue: "ship.elsewhere"), itinerary: review.draft.itinerary, revision: 0)
        #expect(PlannedLoadShortfall(draft: other, state: store.state) == nil)

        // Sell one: the Vesta job is short one as well, and both are named.
        try #require(store.send(.sell(commodity: water, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        (stop, fly, review) = try messages()
        let both = try #require(review.shortfall)
        #expect(both.jobs.map(\.id) == [vestaJob.id, marsJob.id] && both.units == marsJob.quantity + 1)
        #expect(stop == "Stop 1, Mars: " + both.issue(store.catalog) && fly == stop)
        #expect(stop?.contains("for \(vestaJob.lane.name) for Vesta and \(marsJob.lane.name) for Mars") == true)
        try expectHeldAtVesta(review, vestaJob, store.catalog)

        // The plan's unpaid buy counts once, toward the work that signs first.
        try plan(store, [ItineraryStop(port: mars, offer: marsJob, through: [vestaJob],
                                       purchases: [PurchaseLimit(item: water, quantity: 1, unitCeiling: 999)]),
                         ItineraryStop(port: vesta)])
        (stop, fly, review) = try messages()
        let bought = try #require(review.shortfall)
        #expect(bought.jobs.map(\.id) == [marsJob.id] && bought.buying == 1 && bought.free == vestaJob.quantity - 1)
        #expect(stop?.contains("Covered \(vestaJob.quantity) of \(vestaJob.quantity + marsJob.quantity): \(vestaJob.quantity - 1) free aboard and 1 to buy here.") == true)
        #expect(fly == stop)
        try expectHeldAtVesta(review, vestaJob, store.catalog)
    }

    /// The reported case's Vesta job: signed on the Mars leg, its buyer is
    /// stop 2, which waits on stop 1. The engine still leaves it unpaid,
    /// but the plan never asks for a stop at Vesta the route already has:
    /// stop 2 says what it waits on, and nothing route-wide repeats it.
    private func expectHeldAtVesta(_ review: VoyageReview, _ job: FreightOffer, _ catalog: GameCatalog) throws {
        let item = try #require(review.quote.commitments.first { $0.offer.id == job.id })
        #expect(item.status == .undelivered && item.signedAtStop == 0)
        #expect(item.issue?.reason == .offerUnavailable, "The engine's verdict stands")
        let held = try #require(review.quote.heldDelivery(of: item))
        #expect(held.buyer == 1 && held.buyerPort == vesta && held.blocking == 0 && held.blockingPort == mars)
        #expect(review.stopIssue(1, catalog) == "Stop 2, Vesta, waits on stop 1, Mars.")
        #expect(review.routeIssues.isEmpty, "\(review.routeIssues)")
    }

    /// Approving the first stop, or flying it by hand, is still refused
    /// when the work it signs is paid at a later stop that can't fly. The
    /// refusal names that stop, never a missing buyer. Without the stop,
    /// or past the deadline, the engine's own warning stands.
    @Test func aLaterBuyerStopThatCantFlyIsNamedNotDuplicated() throws {
        let (store, job, _) = try plannedWater()
        func refusal(_ kind: PlanAuthorization.Kind) -> CommandRejection? {
            if case .failure(let rejection) = store.planAuthorization(kind) { return rejection }
            return nil
        }
        let missing = "\(job.lane.name) is not delivered on this itinerary. Add a stop at its buyer before the deadline."

        // Stop 2 waits past the planning horizon: its own issue.
        let ages = Int64(TradeInstruction.maximumRouteDays) * CoreLoopCommandHandler.gameDaySeconds
        try plan(store, [ItineraryStop(port: mars, through: [job]), ItineraryStop(port: vesta, waitSeconds: ages)])
        var review = try #require(store.voyageReview())
        try #require(review.quote.stops.count == 2)
        #expect(review.quote.stops[0].issue == nil && review.quote.stops[1].issue != nil)
        let item = try #require(review.quote.commitments.first { $0.offer.id == job.id })
        #expect(item.status == .undelivered && item.issue?.message == missing, "The engine's verdict is unchanged")
        let held = try #require(review.quote.heldDelivery(of: item))
        #expect(held.buyer == 1 && held.blocking == 1)
        let named = "\(job.lane.name) delivers at stop 2, Vesta. Fix that stop first."
        #expect(held.message(lane: job.lane.name, store.catalog) == named)
        #expect(review.routeIssues.isEmpty, "\(review.routeIssues)")
        #expect(review.stopIssue(1, store.catalog) == "Stop 2, Vesta: This wait passes the planning horizon.")
        for kind in [PlanAuthorization.Kind.approve(legs: 1), .fly] {
            let refused = refusal(kind)
            #expect(refused?.reason == .offerUnavailable && refused?.message == named, "\(kind): \(String(describing: refused))")
        }
        #expect(refusal(.approve(legs: 2))?.message == "Stop 2, Vesta: This wait passes the planning horizon.")

        // Room in the hold for the planned buy: the free cargo besides water is sold.
        let ship = try #require(store.state.player.activeShip)
        for (goods, units) in store.state.player.boardedShip?.freeCargo ?? [:] where goods != water && units > 0 {
            try #require(store.send(.sell(commodity: goods, quantity: units, station: ceres, ship: ship)).wasAccepted)
        }

        // Stop 1 waits for prices within a flexible limit: flagged by its
        // limit alone, it is the stop stop 2 waits on.
        let retry = ItineraryStop(port: mars, through: [job], purchases: [PurchaseLimit(item: water, quantity: 1, unitCeiling: 1)],
                                  response: .flexible(days: 1))
        try plan(store, [retry, ItineraryStop(port: vesta)])
        review = try #require(store.voyageReview())
        try #require(review.quote.stops.count == 2)
        #expect(review.quote.stops[0].issue == nil && review.quote.stops[0].limits?.issue != nil)
        let waiting = try #require(review.quote.commitments.first { $0.offer.id == job.id })
        #expect(waiting.status == .undelivered && waiting.issue?.message == missing)
        let limited = try #require(review.quote.heldDelivery(of: waiting))
        #expect(limited.buyer == 1 && limited.blocking == 0 && limited.blockingPort == mars)
        let fixFirst = "\(job.lane.name) delivers at stop 2, Vesta, which waits on stop 1, Mars. Fix stop 1 first."
        #expect(review.routeIssues.isEmpty, "\(review.routeIssues)")
        for kind in [PlanAuthorization.Kind.approve(legs: 1), .fly] {
            #expect(refusal(kind)?.message == fixFirst, "\(kind): \(String(describing: refusal(kind)))")
        }

        // No stop at the buyer: a missing buyer, in the engine's words on
        // the route, and the plan's own break on the keys.
        try plan(store, [ItineraryStop(port: mars, through: [job])])
        review = try #require(store.voyageReview())
        let alone = try #require(review.quote.commitments.first { $0.offer.id == job.id })
        #expect(alone.status == .undelivered && review.quote.heldDelivery(of: alone) == nil)
        #expect(review.routeIssues == [missing])
        #expect(review.quote.authorizationIssue(forFirst: 1, store.catalog)?.message == missing)
        let noStop = try #require(review.breaks.first?.message)
        #expect(noStop == "\(job.lane.name) has no stop at Vesta after Ceres.")
        for kind in [PlanAuthorization.Kind.approve(legs: 1), .fly] {
            #expect(refusal(kind)?.message == noStop, "\(kind): \(String(describing: refusal(kind)))")
        }

        // The buyer reached after the deadline: missed, in the engine's words.
        try plan(store, [ItineraryStop(port: mars, through: [job]), ItineraryStop(port: vesta)])
        review = try #require(store.voyageReview())
        #expect(refusal(.approve(legs: 2)) == nil, "On time, the plan approves")
        let landed = try #require(review.quote.stops.first?.arrival)
        let late = job.dueAt.elapsedSeconds - landed.elapsedSeconds + CoreLoopCommandHandler.gameDaySeconds
        try plan(store, [ItineraryStop(port: mars, through: [job]), ItineraryStop(port: vesta, waitSeconds: late)])
        review = try #require(store.voyageReview())
        let lost = try #require(review.quote.commitments.first { $0.offer.id == job.id })
        #expect(lost.status == .missed && review.quote.heldDelivery(of: lost) == nil)
        let deadline = "\(job.lane.name) would miss its deadline on this itinerary."
        #expect(review.routeIssues == [deadline])
        for kind in [PlanAuthorization.Kind.approve(legs: 1), .fly] {
            #expect(refusal(kind)?.message == deadline, "\(kind): \(String(describing: refusal(kind)))")
        }
    }

    /// Beside a held job, other work the prefix signs with no buyer stop is
    /// named first: a held job never hides a missing buyer. A stock Mule
    /// has the general hold for both jobs.
    @Test func aHeldJobNeverHidesAMissingBuyer() throws {
        let store = try career { state, catalog in
            let ship = try #require(state.player.activeShip)
            let model = try #require(catalog.hulls[ShipHullID(rawValue: "hull.mule")])
            state.player.ownedShips[ship] = model.stockShip(id: ship, serial: 1)
            state.player.credits = 200_000
        }
        let ship = try #require(store.state.player.activeShip)
        let now = store.state.currentTime
        let open = store.state.board.offers.filter { $0.origin == ceres && $0.isOpen(at: now) }
        let job = try #require(open.first { $0.destination == vesta && $0.commodity == water })
        // Plain freight that can ride through, as the plan's own check reads it.
        let stray = try #require(open.filter {
            $0.destination != mars && $0.destination != vesta && !$0.lane.isSpecialist
                && store.state.throughFreightIssue($0, catalog: store.catalog) == nil
        }.min { ($0.quantity, $0.id) < ($1.quantity, $1.id) }, "Ceres posts freight beyond Mars and Vesta")
        for goods in [job, stray] {
            try #require(store.send(.buy(commodity: goods.commodity, quantity: goods.quantity, station: ceres, ship: ship)).wasAccepted)
        }
        let ages = Int64(TradeInstruction.maximumRouteDays) * CoreLoopCommandHandler.gameDaySeconds
        try plan(store, [ItineraryStop(port: mars, through: [job, stray]), ItineraryStop(port: vesta, waitSeconds: ages)])
        let review = try #require(store.voyageReview())
        #expect(review.quote.stops.first?.issue == nil && review.quote.stops.dropFirst().first?.issue != nil)
        let pending = review.quote.commitments.filter { !$0.isDelivered }
        #expect(pending.map(\.offer.id) == [job.id, stray.id] && pending.allSatisfy { $0.status == .undelivered })
        try #require(pending.count == 2)
        #expect(review.quote.heldDelivery(of: pending[0]) != nil && review.quote.heldDelivery(of: pending[1]) == nil)
        let missing = { (offer: FreightOffer) in
            "\(offer.lane.name) is not delivered on this itinerary. Add a stop at its buyer before the deadline."
        }
        #expect(review.quote.authorizationIssue(forFirst: 1)?.message == missing(job), "The engine names the first open job")
        #expect(review.quote.authorizationIssue(forFirst: 1, store.catalog)?.message == missing(stray))
        #expect(review.routeIssues == [missing(stray)])
    }

    /// Only a later call at the buyer, at or after the signing leg's own
    /// landing, holds work, and only while a stop up to it is flagged. A
    /// buyer only earlier on the route, or only the port the work signs
    /// at, or nowhere, is a missing buyer.
    @Test func onlyALaterBuyerStopHoldsWork() throws {
        let catalog = try career().catalog
        let far = try #require(catalog.stations.keys.sorted { $0.rawValue < $1.rawValue }.first { ![ceres, mars, vesta].contains($0) })
        let route: [(index: Int, port: StationID, flagged: Bool)] = [(0, mars, false), (1, vesta, false), (2, ceres, true), (3, far, true)]
        let waits = try #require(HeldDelivery(signedAt: 0, buyer: far, stops: route))
        #expect(waits.buyer == 3 && waits.blocking == 2 && waits.blockingPort == ceres)
        #expect(waits.message(lane: "Cooling loop", catalog) == "Cooling loop delivers at stop 4, \(catalog.portName(far)), which waits on stop 3, Ceres. Fix stop 3 first.")
        let own = try #require(HeldDelivery(signedAt: 0, buyer: ceres, stops: route))
        #expect(own.buyer == 2 && own.blocking == 2)
        #expect(HeldDelivery(signedAt: 0, buyer: vesta, stops: route) == nil, "Nothing flagged up to its buyer")
        #expect(HeldDelivery(signedAt: 2, buyer: vesta, stops: route) == nil, "Its buyer is only earlier, and where it signs")
        #expect(HeldDelivery(signedAt: 1, buyer: mars, stops: route) == nil, "Its buyer is only the port it signs at")
        #expect(HeldDelivery(signedAt: 0, buyer: StationID(rawValue: "station.nowhere"), stops: route) == nil, "No buyer stop")
        // A repeat call: the first at or after signing is the buyer.
        let loop: [(index: Int, port: StationID, flagged: Bool)] = [(0, vesta, false), (1, mars, true), (2, vesta, false)]
        let again = try #require(HeldDelivery(signedAt: 1, buyer: vesta, stops: loop))
        #expect(again.buyer == 2 && again.blocking == 1)
        #expect(HeldDelivery(signedAt: 0, buyer: vesta, stops: loop) == nil, "Delivered at stop 1 before the flag")
    }

    /// With orders running the ship is reserved: the sponsored key is off
    /// and pressing it anyway sends nothing.
    @Test func theSponsoredFlightWaitsForActiveOrders() throws {
        let probe = try career()
        let ship = try #require(probe.state.player.activeShip)
        let limit = LimitOrder(station: ceres, buy: .init(item: water, quantity: 1, unitCeiling: 1),
                               maximumSpend: 1, through: probe.state.currentTime.addingDays(5))
        try #require(probe.send(.schedule(.purchase(limit), ship: ship)).wasAccepted)
        let store = try career { state, _ in
            state = probe.state
            state.player.credits = 0
            state.player.ownedShips[ship]?.fuel = 0
            state.player.ownedShips[ship]?.lots = []
        }
        #expect(store.state.orders.active != nil)
        let route = try #require(store.transferPlanner.sponsorship(for: store.state, catalog: store.catalog))
        var results: [GameFeedback] = []
        let dock = try recordingDock(store) { results.append($0) }
        let dialog = SponsoredDecision.dialog(dock: dock, current: route, ask: SponsoredAsk(route: route, port: ceres, ship: ship))
        #expect(!dialog.actions[0].isEnabled && dialog.actions[0].help == "Your current orders have the ship reserved.")
        dialog.actions[0].perform()
        #expect(results.isEmpty && !store.state.isTravelling)
    }
}

/// Opens the supply chain from its own state, as the exchange does. ⌘O
/// opens it again.
private struct SupplyOpener: View {
    let dock: Dock
    let item: CommodityID
    let log: Log
    @State private var open = true

    var body: some View {
        ZStack {
            Image("port.ceres.mining.background").resizable().aspectRatio(contentMode: .fill)
            Button("Supply chain") { open = true }
                .keyboardShortcut("o", modifiers: .command)
                .opacity(0)
        }
        .clipped()
        .gameWorkspace(isPresented: $open, onDismiss: { log.events.append("closed") }) {
            GameWorkspace("Supply chain", department: "Exchange · Ceres", identifier: "supply.workspace") {
                SupplyChainView(dock: dock, item: item) { log.events.append("trade " + $0.rawValue) }
            }
        }
    }
}

// MARK: - Hangar, shipyard, starliner and ship plans

/// A question the test asks from outside the view, observed like state.
@MainActor @Observable
private final class HangarQuestion<Item> {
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
        let open = HangarQuestion(true)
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
        let refitting = HangarQuestion<ShipRefit.Review>()
        let buying = HangarQuestion(review)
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
        let asked = HangarQuestion<CaptainDeletion>()
        var deletions = 0
        // The plate as the panel builds it: it deletes the captain it was asked about.
        let plate = { @MainActor (request: CaptainDeletion) in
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

@MainActor
struct RefitPresentationTests {
    @Test func freeSwapsStillExplainFuelChanges() {
        #expect(LoadComparison.fuelResult(saving: -7, installation: 0) == "Free fit · Fuel costs 7 cr more per flight")
        #expect(LoadComparison.fuelResult(saving: 7, installation: 0) == "Free fit · Save 7 cr per flight")
        #expect(LoadComparison.fuelResult(saving: 0, installation: 100).contains("No fuel payback"))
        #expect(LoadComparison.fuelResult(saving: 0, installation: nil) == "Same fuel cost")
    }

    @Test func installedFactsFollowTheSelectedPlan() throws {
        let game = GameContent.coreLoop
        let id = try #require(game.initialState.player.activeShip)
        for model in game.catalog.hulls.values {
            let stock = model.stockShip(id: id, serial: 1)
            #expect(model.equipmentLabel(on: stock) == model.equipmentLabel)
            for system in model.systems {
                let ship = stock.configured(system: system)
                let label = model.equipmentLabel(on: ship)
                let count = model.passengerSeats(on: ship)
                if count > 0 { #expect(label.contains("\(count) passenger")) }
                for fact in model.capabilities(on: ship) where fact != .passengerBerth {
                    #expect(label.contains(fact.title))
                }
                #expect(ShipPlanFit(ship).newCost(on: model).parts == system.spec.price)
            }
        }
    }
}
