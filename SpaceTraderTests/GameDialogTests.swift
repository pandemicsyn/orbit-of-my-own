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
