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

    private func settle(_ host: NSView) {
        for _ in 0..<4 {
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
            if let event { window.sendEvent(event) }
        }
        if settling, let view = window.contentView { settle(view) }
    }

    private enum Key {
        case escape, enter, command(String)
    }

    private func press(_ key: Key, in window: NSWindow, settling: Bool = true) {
        let (characters, code, flags): (String, UInt16, NSEvent.ModifierFlags) = switch key {
        case .escape: ("\u{1b}", 53, [])
        case .enter: ("\r", 36, [])
        case .command(let letter): (letter, 11, .command)
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { continue }
            if type == .keyUp || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
        if settling, let view = window.contentView { settle(view) }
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
        let dialog = BoardingDecision.dialog(dock: dock, intent: intent)
        #expect(cabin.fare == 595, "Seed 31 posts Nell at 595 cr")
        #expect(BoardingDecision.fare(cabin).base == "595 cr")
        #expect(BoardingDecision.fare(cabin).bonus == "+\(cabin.bonus.credits) if you land by \(GameTimeText.stamp(cabin.priorityBy))")
        #expect(dialog.title == "Add Nell Ward for Mars?")
        #expect(dialog.department == "Passenger gate · Ceres")
        #expect(dialog.identifier == "cabin.prompt" && dialog.cancel.id == "cabin.prompt.cancel")
        #expect(dialog.actions.map(\.id) == ["cabin.prompt.add", "cabin.prompt.skip"])
        #expect(dialog.actions.map(\.role) == [.primary, .standard], "Nothing destructive answers Return")
        #expect(dialog.actions[0].title == "Add 1 passenger and review")
        let clock = ContinuousClock()
        var impact = ""
        let elapsed = clock.measure { impact = BoardingDecision.impact(dock: dock, intent: intent, conflict: nil) }
        #expect(impact == "Starts a plan: Ceres → Mars.")
        #expect(elapsed < .milliseconds(250), "The pure proposal is cheap enough to draw")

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
        var impact = ""
        let elapsed = ContinuousClock().measure { impact = BoardingDecision.impact(dock: planned, intent: asked, conflict: nil) }
        #expect(elapsed < .milliseconds(250), "The choice path is cheap enough to draw")
        #expect(impact.contains("Flight asks"), "\(impact)")
        #expect(impact.contains("Vesta"), "\(impact)")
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
        let dialog = BoardingDecision.dialog(dock: dock, intent: conflicted)
        #expect(dialog.actions.first?.id == "cabin.prompt.add")
        #expect(dialog.actions.first?.title == "Review the conflict in Flight")
        #expect(dialog.actions.map(\.role) == [.primary, .standard])
    }

    /// A route with no work is replaced, and the plate says so.
    @Test func anEmptyRouteIsReplacedNotJoined() throws {
        let store = try career()
        let vesta = StationID(rawValue: "station.vesta-quiet-works")
        #expect(store.proposeVoyage(PlannerIntent(destination: vesta)) == nil)
        #expect(store.voyageDraft?.ports == [vesta] && store.voyageDraft?.hasWork == false)
        let impact = BoardingDecision.impact(dock: try dock(store), intent: try nell(store), conflict: nil)
        #expect(impact == "Replaces your route to Vesta: Ceres → Mars.", "\(impact)")
    }

    // MARK: Rendering

    /// The real plate over the Ceres dock art at the smallest supported
    /// window and a large desktop, with the interface scale the game uses.
    /// Set GAME_DIALOG_SNAPSHOTS to keep the images in that folder of the
    /// test host's temporary directory.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440), CGSize(width: 820, height: 600)])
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
    @Test func aDangerousChoiceNeverAnswersReturn() throws {
        let log = Log()
        log.item = 3
        let scene = Color(red: 0.1, green: 0.12, blue: 0.14)
            .gameDialog(item: log.binding) { count in
                GameDialog("Surrender \(count) Machinery?", department: "Cargo hold · Ceres", reading: "Hold 18/24",
                           message: "Remove \(count) × Machinery from the hold for 0 cr. The dock takes it away and nothing comes back. This cannot be undone, and no buyer at this port will pay for it later.",
                           identifier: "test.surrender", actions: [
                               GameDialogAction("Surrender \(count) Machinery for nothing", id: "test.surrender.go", role: .destructive) {
                                   log.events.append("surrendered")
                               },
                           ], cancel: GameDialogCancel("Keep the cargo aboard") { log.events.append("kept") })
            }
            .frame(width: 1_140, height: 780)
            .gameDialogHost()
        let (window, host) = window(scene, size: CGSize(width: 1_140, height: 780))
        defer { window.close() }
        if let folder = ProcessInfo.processInfo.environment["GAME_DIALOG_SNAPSHOTS"],
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("surrender-1140x780.png"))
        }
        press(.enter, in: window)
        #expect(log.events.isEmpty && log.item == 3, "Return never spends")
        press(.escape, in: window)
        #expect(log.events == ["kept"] && log.item == nil)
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
        let asking = Asked<SurrenderRequest?>(try #require(SurrenderRequest(item: item, count: 1, state: store.state)))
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

        asking.value = try #require(SurrenderRequest(item: item, count: 1, state: store.state))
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
        let request = try #require(SurrenderRequest(item: water, count: 2, port: ceres, ship: try #require(store.state.player.activeShip),
                                                    state: store.state))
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

        // The plan's unpaid buy counts once, toward the work that signs first.
        try plan(store, [ItineraryStop(port: mars, offer: marsJob, through: [vestaJob],
                                       purchases: [PurchaseLimit(item: water, quantity: 1, unitCeiling: 999)]),
                         ItineraryStop(port: vesta)])
        (stop, fly, review) = try messages()
        let bought = try #require(review.shortfall)
        #expect(bought.jobs.map(\.id) == [marsJob.id] && bought.buying == 1 && bought.free == vestaJob.quantity - 1)
        #expect(stop?.contains("Covered \(vestaJob.quantity) of \(vestaJob.quantity + marsJob.quantity): \(vestaJob.quantity - 1) free aboard and 1 to buy here.") == true)
        #expect(fly == stop)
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
