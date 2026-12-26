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
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let titan = StationID(rawValue: "station.titan-stillwater")
private let water = CommodityID(rawValue: "commodity.water")

/// What Orders asked of the desk around it.
@MainActor @Observable
private final class Closes {
    var count = 0
}

/// The real Orders desk with this window's plate host, in a key window,
/// driven with real clicks and keys through the application's event path.
@MainActor
private struct OrdersWindow {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(store: GameStore, size: CGSize, closes: Closes) {
        let desk = OrderDesk(store: store, request: .desk, close: { closes.count += 1 })
            .frame(width: size.width, height: size.height)
            .gameDialogHost()
            .environment(\.colorScheme, .dark)
        host = NSHostingView(rootView: AnyView(desk))
        window = NSWindow(contentRect: CGRect(x: -8_000, y: -8_000, width: size.width, height: size.height),
                          styleMask: [.titled], backing: .buffered, defer: false)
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

    func settle(_ rounds: Int = 4) {
        for _ in 0..<rounds { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// Yields the main actor until `done`, so the desk's forecast, priced
    /// off the main actor, can come back to it.
    @discardableResult
    func wait(_ seconds: Double = 8, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end {
            try? await Task.sleep(for: .milliseconds(40))
            settle(1)
        }
        return done()
    }

    // MARK: Reading as an assistive client

    private func withAccessibility<T>(_ body: () -> T) -> T {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        return body()
    }

    private static func read(_ object: NSObject, _ getter: String) -> Any? {
        object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
    }

    private func nodes() -> [NSObject] {
        func walk(_ node: Any) -> [NSObject] {
            guard let object = node as? NSObject else { return [] }
            return [object] + ((Self.read(object, "accessibilityChildren") as? [Any]) ?? []).flatMap(walk)
        }
        return walk(host)
    }

    func identifiers() -> [String] {
        withAccessibility { nodes().compactMap { Self.read($0, "accessibilityIdentifier") as? String } }
    }

    func has(_ id: String) -> Bool { identifiers().contains(id) }

    private func element(_ id: String) -> NSObject? {
        nodes().first { Self.read($0, "accessibilityIdentifier") as? String == id }
    }

    /// The element's screen frame.
    func frame(_ id: String) -> CGRect? {
        withAccessibility { element(id).flatMap { (Self.read($0, "accessibilityFrame") as? NSValue)?.rectValue } }
    }

    func label(_ id: String) -> String? {
        withAccessibility { element(id).flatMap { Self.read($0, "accessibilityLabel") as? String } }
    }

    func enabled(_ id: String) -> Bool? {
        withAccessibility { element(id).flatMap { Self.read($0, "isAccessibilityEnabled") as? Bool } }
    }

    /// A real click in the middle of the element with this identifier.
    func click(_ id: String) throws {
        let frame = try #require(frame(id), "No \(id) in \(identifiers())")
        clickAt(window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY)))
    }

    /// A real click on the element read aloud as `text`, such as a tab.
    func click(labelled text: String) throws {
        let frame = try #require(withAccessibility {
            nodes().first { Self.read($0, "accessibilityLabel") as? String == text }
                .flatMap { (Self.read($0, "accessibilityFrame") as? NSValue)?.rectValue }
        })
        clickAt(window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY)))
    }

    func clickAt(_ point: CGPoint, settling: Bool = true) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            window.sendEvent(event)
        }
        if settling { settle() }
    }

    /// A key through the application, as the keyboard delivers it: event
    /// monitors first, then key equivalents, then the first responder.
    func key(_ characters: String, _ code: UInt16) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { continue }
            NSApp.sendEvent(event)
        }
        settle()
    }

    func escape() { key("\u{1b}", 53) }

    /// The field's text as an assistive client reads it.
    func text(_ id: String) -> String? {
        withAccessibility { element(id).flatMap { Self.read($0, "accessibilityValue") as? String } }
    }

    /// Keys typed into whatever has focus, without a commit.
    func type(_ digits: [(String, UInt16)]) {
        for (digit, code) in digits {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: digit,
                                                   charactersIgnoringModifiers: digit, isARepeat: false, keyCode: code)
                else { continue }
                window.sendEvent(event)
            }
            settle()
        }
    }

    /// Opens the Standing tab and waits for its first forecast.
    func openStanding() async throws {
        try click(labelled: "Standing")
        #expect(await wait { has("standing.start") }, "\(identifiers())")
        // The first route search can be slow while other suites run.
        #expect(await wait(20) { forecastShown }, "\(identifiers())")
    }

    var forecastShown: Bool {
        let ids = identifiers()
        return ids.contains("standing.bar.quote") || ids.contains("standing.bar.wait") || ids.contains("standing.bar.blocked")
    }
}

/// What an assistive client reads of a work key beyond its label.
extension OrdersWindow {
    func selected(_ id: String) -> Bool? {
        withAccessibility { element(id).flatMap { Self.read($0, "isAccessibilitySelected") as? Bool } }
    }

    func help(_ id: String) -> String? {
        withAccessibility { element(id).flatMap { Self.read($0, "accessibilityHelp") as? String } }
    }
}

/// The Standing desk's draft, permissions, forecast wording and approval,
/// on a real seed-31 career: a Pipit at Ceres with Quiet Works' water job
/// and a carry-on traveler for Vesta on the boards.
@MainActor @Suite(.serialized)
struct StandingDraftCockpitTests {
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

    /// Standing orders never sell cargo the captain loaded.
    private func clearHold(_ store: GameStore) throws {
        let ship = try ship(store)
        let port = try #require(store.state.player.currentStation)
        for (good, quantity) in try #require(store.state.player.boardedShip).cargo where quantity > 0 {
            try #require(store.send(.sell(commodity: good, quantity: quantity, station: port, ship: ship)).wasAccepted)
        }
    }

    private func emptied() throws -> GameStore {
        let store = try career()
        try clearHold(store)
        return store
    }

    /// A mixed line from Ceres that may pair a job with public parties.
    private func mixed(trips: Int = 1, otherPort: StationID? = nil, circuit: [StationID]? = nil,
                       combines: Bool = true) -> StandingOrders {
        StandingOrders(home: ceres, otherPort: otherPort, circuitStops: circuit, work: .mixed, trips: trips,
                       maximumSpend: 6_000, cashReserve: 200, fuelReserve: 2, minimumNet: 20, waitDays: 30,
                       combinesLoads: combines)
    }

    private func reload(_ state: GameState, _ catalog: GameCatalog) throws -> GameStore {
        try career(repository: SavedCareer(SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)))
    }

    // MARK: The opening draft

    /// A fresh draft starts with every permission off, no stop and no
    /// service, whatever the hull can do.
    @Test func aFreshDraftGrantsNoNewAuthority() throws {
        let store = try emptied()
        let opening = StandingDraftOrigin.opening(store.state, catalog: store.catalog, port: ceres)
        #expect(opening.origin == .fresh && opening.terms.home == ceres)
        #expect(!opening.terms.combinesLoads && !opening.terms.service && opening.terms.stopAtCash == nil)
        #expect(opening.terms.otherPort == nil && opening.terms.circuitStops == nil)
        #expect(StandingPermission.labels(opening.terms).isEmpty)
        #expect(StandingDraftOrigin.fresh.note(ship: "Pipit", port: ceres, catalog: store.catalog) == nil)
        #expect(StandingDraftOrigin.fresh.badge(edited: true) == StandingDraftOrigin.fresh.badge)
        // Reopened or loaded terms stop vouching for themselves once edited.
        #expect(StandingDraftOrigin.previous.badge(edited: true).hasSuffix("· edited"))
        #expect(StandingDraftOrigin.loaded(name: "Run").badge(edited: true).hasSuffix("· edited"))
        #expect(!StandingDraftOrigin.previous.badge(edited: false).contains("edited"))
    }

    /// Escape held through a plate's cancel never repeats into leaving the
    /// page: a repeat only finishes a press this view already took.
    @Test func aHeldEscapeActsOnceAndNeverFromARepeat() {
        let window = NSWindow(contentRect: CGRect(x: -8000, y: -8000, width: 200, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = StandingEscapeView()
        window.contentView = view
        var left = 0
        view.action = { left += 1 }
        view.active = true
        func press(up: Bool = false, repeated: Bool = false, code: UInt16 = 53) -> Bool {
            view.claims(.init(code: code, up: up, repeated: repeated, modifiers: [], window: window.windowNumber))
        }
        // A press that started under a plate arrives here only as repeats:
        // they neither act nor reach the enclosing close.
        #expect(press(repeated: true) && left == 0, "A repeat never acts, and stops on the page")
        #expect(!press(up: true) && left == 0)
        // A fresh press acts once; its repeats and release are swallowed.
        #expect(press() && left == 1)
        #expect(press(repeated: true) && press(repeated: true) && left == 1)
        #expect(press(up: true) && left == 1)
        #expect(!press(code: 36), "Only Escape")
        view.active = false
        #expect(!press() && left == 1, "Inactive, Escape goes to whoever else wants it")
        #expect(!press(repeated: true) && left == 1)
    }

    /// The ship's last line reopens with exactly its terms, rotated to leave
    /// this berth, permissions and stop included. Off its route, the draft
    /// is fresh and says which line can't start here: a circuit is never
    /// reopened as open routing.
    @Test func theLastLineReopensWithItsExactTermsOrNamesWhyItCannot() throws {
        let store = try emptied()
        var circuit = mixed(trips: 6, circuit: [mars, vesta])
        circuit.stopAtCash = store.state.player.credits + 50_000
        circuit.service = true
        try #require(store.send(.schedule(.standing(circuit), ship: try ship(store))).wasAccepted)
        if store.state.orders.active != nil { try #require(store.send(.cancelOrders).wasAccepted) }
        #expect(store.state.orders.standing?.terms == circuit)

        let here = StandingDraftOrigin.opening(store.state, catalog: store.catalog, port: ceres)
        #expect(here.origin == .previous && here.terms == circuit)
        let atMars = StandingDraftOrigin.opening(store.state, catalog: store.catalog, port: mars)
        #expect(atMars.origin == .previous && atMars.terms == circuit.starting(at: mars))
        #expect(atMars.terms.home == mars && atMars.terms.circuitStops == [vesta, ceres])
        #expect(atMars.terms.combinesLoads && atMars.terms.stopAtCash == circuit.stopAtCash && atMars.terms.service)
        #expect(StandingPermission.labels(atMars.terms) == [StandingPermission.combinesLoads.label])

        let away = StandingDraftOrigin.opening(store.state, catalog: store.catalog, port: titan)
        #expect(away.origin == .unreachable(route: [ceres, mars, vesta]))
        #expect(away.terms == StandingDraftOrigin.freshTerms(store.state, catalog: store.catalog, port: titan))
        #expect(!away.terms.combinesLoads && away.terms.circuitStops == nil && away.terms.otherPort == nil)
        let note = try #require(away.origin.note(ship: "Pipit", port: titan, catalog: store.catalog))
        let names = [ceres, mars, vesta, ceres].map(store.catalog.portName).joined(separator: " → ")
        #expect(note.contains(names) && note.contains("fresh draft"), "\(note)")
    }

    // MARK: Permissions

    /// Leaving All public work switches combining off and says why; going
    /// back never switches it on again.
    @Test func aWorkChangeClearsOnlyWhatNoLongerAppliesAndSaysSo() {
        var terms = mixed()
        terms.service = true
        #expect(StandingPermission.clearIncompatible(&terms).isEmpty && terms.combinesLoads)
        terms.work = .freight
        let notes = StandingPermission.clearIncompatible(&terms)
        #expect(notes.count == 1 && notes[0].contains("Combine freight and passengers") && notes[0].contains("All public work"))
        #expect(!terms.combinesLoads && terms.service && terms.work == .freight)
        terms.work = .mixed
        #expect(StandingPermission.clearIncompatible(&terms).isEmpty && !terms.combinesLoads)
        #expect(StandingPermission.labels(mixed()) == ["Freight and public passengers on one departure"])
        #expect(StandingPermission.labels(mixed(combines: false)).isEmpty)
    }

    /// A hull without seats can't pair. Terms that already combine keep it
    /// and say why it can do nothing; the switch never starts on.
    @Test func aSeatlessHullCannotPairAndSaysWhyWithoutChangingTerms() throws {
        let store = try emptied()
        let mule = try #require(store.catalog.hulls[ShipHullID(rawValue: "hull.mule")])
        #expect(mule.passengerSeats == 0)
        let muleShip = mule.stockShip(id: try ship(store), serial: 1)
        let seatless = StandingCombineFit(ship: muleShip, catalog: store.catalog)
        #expect(!seatless.possible)
        #expect(seatless.note(on: false).contains("no passenger seats"))
        // Informational: approval is allowed as is, and the option is kept.
        let kept = seatless.note(on: true)
        #expect(kept == "Pairing can stay on. \(muleShip.displayName) has no passenger seats, so it will take only freight and market cargo.", "\(kept)")
        #expect(!kept.contains("Switch it off") && !kept.contains("must"), "\(kept)")
        // No ship boarded: no seat count to claim.
        let none = StandingCombineFit(ship: nil, catalog: store.catalog)
        #expect(!none.possible && !none.note(on: true).contains("seats") && none.note(on: true).contains("Board a ship"))
        let pipit = StandingCombineFit(ship: store.state.player.boardedShip, catalog: store.catalog)
        let seats = try #require(store.state.player.boardedShip.flatMap { store.catalog.hulls[$0.hull]?.passengerSeats })
        #expect(pipit.possible && pipit.note(on: false).hasPrefix(seatCount(seats)))
        #expect(pipit.note(on: false).contains("same port") && pipit.note(on: false).contains("one landing"))
    }

    @Test func theWorkshopAndOrdersFollowTheFittedPassengerDeck() throws {
        let store = try emptied()
        let hull = try #require(store.catalog.hulls[ShipHullID(rawValue: "hull.shrike")])
        let stock = hull.stockShip(id: try ship(store), serial: 1)
        let fitted = stock.configured(system: .salon)
        let orders = StandingCombineFit(ship: fitted, catalog: store.catalog)
        #expect(hull.equipmentLabel(on: stock) == hull.equipmentLabel)
        #expect(hull.equipmentLabel(on: fitted).hasPrefix("2 passengers"))
        #expect(hull.equipmentLabel(on: fitted).contains(ShipCapability.luxuryCabin.title))
        #expect(orders.seats == 2 && orders.hold == fitted.cargoCapacity)
        #expect(orders.note(on: true).contains(seatCount(2)))
        let other = stock.configured(system: .horizon)
        #expect(StandingCombineFit(ship: other, catalog: store.catalog).seats == 1)
        #expect(!hull.equipmentLabel(on: other).contains(ShipCapability.luxuryCabin.title))
    }

    // MARK: Forecast in words

    /// The pair's preview names the job's freight payment and the party's
    /// fares as the engine forecasts them, with spend, net after service,
    /// time and destination.
    @Test func aPairedPreviewShowsEachPaymentExactly() throws {
        let store = try emptied()
        let terms = mixed()
        let preview = try store.transferPlanner.standingPreview(terms, from: store.state, catalog: store.catalog)
        let first = preview.first
        let offer = try #require(first.plan.offer)
        let cabin = try #require(first.plan.cabin)
        #expect(StandingForecastText.combined(first.plan) && first.leg.destination == vesta && cabin.destination == vesta)
        let arrival = GameTime(elapsedSeconds: first.plan.forecast.quote.arrivalElapsedSeconds)
        let rows = Dictionary(uniqueKeysWithValues: StandingForecastText.rows(first, pace: terms.pace, catalog: store.catalog)
            .map { ($0.id, $0) })
        #expect(rows["freight"]?.value == "+" + offer.payout(at: arrival).credits)
        #expect(rows["freight"]?.label.contains("\(offer.quantity) × \(store.catalog.good(offer.commodity))") == true)
        #expect(rows["fares"]?.value == "+" + cabin.payout(at: arrival).credits)
        #expect(rows["fares"]?.label.contains(cabin.partyLabel) == true)
        #expect(rows["spend"]?.value == first.spent.credits && rows["net"]?.value == first.net.netText)
        #expect(rows["time"]?.value == StandingForecastText.duration(first.plan.forecast.elapsedSeconds, pace: terms.pace))
        #expect(StandingForecastText.load(first.plan, catalog: store.catalog)
            == "\(offer.quantity) × \(store.catalog.good(offer.commodity)) and \(cabin.seatLabel)")
        #expect(StandingForecastText.after(preview.next, line: terms, destination: vesta, catalog: store.catalog)?.id
            == "standing.after.single")

        // Without the permission the same berth never pairs.
        let alone = try store.transferPlanner.standingPreview(mixed(combines: false), from: store.state, catalog: store.catalog)
        #expect(!StandingForecastText.combined(alone.first.plan))
    }

    /// After the first landing a two-port line may return; a circuit may
    /// only go on to its next stop. Neither is promised.
    @Test func whatFollowsTheFirstLandingIsNamedHonestly() throws {
        let store = try emptied()
        for terms in [mixed(trips: 4, otherPort: vesta), mixed(trips: 6, circuit: [vesta, mars])] {
            let preview = try store.transferPlanner.standingPreview(terms, from: store.state, catalog: store.catalog)
            let destination = preview.first.leg.destination
            #expect(destination == terms.nextPort(from: ceres))
            let after = try #require(StandingForecastText.after(preview.next, line: terms, destination: destination,
                                                                catalog: store.catalog))
            switch preview.next {
            case .returning(let quote):
                let name = store.catalog.portName(quote.leg.destination)
                #expect(quote.leg.destination == terms.nextPort(from: destination))
                #expect(after.title.hasPrefix(terms.circuitStops == nil ? "Possible return" : "Possible onward"))
                #expect(after.title.hasSuffix(name) && after.detail.contains("not guaranteed"), "\(after)")
            case .noReturn, .returnRefused:
                #expect(after.tone == .warning && !after.title.contains("return"), "\(after)")
            case .cashTarget, .singleFlight, .openRouting:
                Issue.record("A fixed line of several flights forecasts what follows: \(after)")
            }
        }
        let single = StandingForecastText.after(.singleFlight, line: mixed(), destination: vesta, catalog: store.catalog)
        #expect(single?.detail.contains(store.catalog.portName(vesta)) == true)
        let cash = StandingForecastText.after(.cashTarget(cash: 9_000, goal: 8_000), line: mixed(), destination: vesta,
                                              catalog: store.catalog)
        #expect(cash?.title == "Pauses at \(store.catalog.portName(vesta))" && cash?.detail.contains(8_000.credits) == true)
    }

    // MARK: The desk in a window

    /// The approval key and the first flight's price are on screen without
    /// scrolling: the 1,075 × 710 desk, a 600 × 430 window in one column, and 4K.
    @Test(arguments: [CGSize(width: 1_075, height: 710), CGSize(width: 600, height: 430), CGSize(width: 3_840, height: 2_160)])
    func theApprovalBarStaysInViewAtEverySize(_ size: CGSize) async throws {
        let store = try emptied()
        let closes = Closes()
        let desk = OrdersWindow(store: store, size: size, closes: closes)
        defer { desk.close() }
        try await desk.openStanding()
        let ids = desk.identifiers()
        for id in ["standing.ship", "standing.route.current", "standing.route", "standing.strategies", "standing.work",
                   "standing.trips", "standing.spend", "standing.cash", "standing.fuel", "standing.profit", "standing.wait",
                   "standing.service", "standing.start"] {
            #expect(ids.contains(id), "\(id) missing at \(size): \(ids)")
        }
        let visible = desk.window.convertToScreen(desk.window.contentLayoutRect)
        let start = try #require(desk.frame("standing.start"))
        #expect(visible.insetBy(dx: -1, dy: -1).contains(start), "Start at \(start) outside \(visible) at \(size)")
        let reading = try #require(["standing.bar.quote", "standing.bar.wait", "standing.bar.blocked"]
            .lazy.compactMap { desk.frame($0) }.first)
        #expect(visible.insetBy(dx: -1, dy: -1).contains(reading), "The price at \(reading) is outside \(visible)")
        #expect(desk.window.contentLayoutRect.size == size, "The window kept the size under test")
        #expect(closes.count == 0)
    }

    /// The four kinds of work are each a key on the desk, read in full and
    /// marked selected without colour, in one unclipped row in the desk's
    /// column, its narrowest two-column width and a small window.
    @Test(arguments: [CGSize(width: 1_075, height: 710), CGSize(width: 720, height: 560), CGSize(width: 600, height: 430)])
    func everyKindOfWorkIsItsOwnKeyInOneRow(_ size: CGSize) async throws {
        let store = try emptied()
        let desk = OrdersWindow(store: store, size: size, closes: Closes())
        defer { desk.close() }
        try await desk.openStanding()
        let fresh = StandingDraftOrigin.freshTerms(store.state, catalog: store.catalog, port: ceres)
        let keys: [(StandingOrders.Work, String)] = [(.mixed, "standing.choose.mixed"), (.freight, "standing.choose.freight"),
                                                     (.market, "standing.choose.market"), (.passengers, "standing.choose.passengers")]
        #expect(desk.has("standing.work"), "\(desk.identifiers())")
        var frames: [CGRect] = []
        for (work, id) in keys {
            #expect(!id.hasPrefix("standing.work."), "Work keys never share the debrief's chip identifiers")
            frames.append(try #require(desk.frame(id), "No \(id) at \(size): \(desk.identifiers())"))
            #expect(desk.label(id) == work.title)
            #expect(desk.selected(id) == (work == fresh.work), "\(id) selected: \(String(describing: desk.selected(id)))")
            let help = desk.help(id) ?? ""
            #expect(help.contains(work.title) && help.contains(work.detail), "\(id) help: \(help)")
        }
        let visible = desk.window.convertToScreen(desk.window.contentLayoutRect)
        let group = try #require(desk.frame("standing.work"))
        for (index, frame) in frames.enumerated() {
            #expect(abs(frame.midY - frames[0].midY) < 1, "One row at \(size): \(frames)")
            #expect(frame.width >= 60 && frame.height >= 36, "A full key at \(size): \(frame)")
            #expect(frame.minX >= visible.minX - 1 && frame.maxX <= visible.maxX + 1, "Inside the window at \(size): \(frame)")
            #expect(group.insetBy(dx: -1, dy: -1).contains(frame), "Inside the work group at \(size): \(frame) \(group)")
            if index > 0 { #expect(frame.minX >= frames[index - 1].maxX - 0.5, "No overlap at \(size): \(frames)") }
        }
    }

    /// Each work key goes through the desk's own change of work: leaving All
    /// public work switches combining off and says so, going back never
    /// switches it on again, and a freight draft signs with exactly the
    /// fresh terms and the work chosen.
    @Test func aWorkKeyChangesWorkTheSameWayAndSignsOnlyWhatWasChosen() async throws {
        let store = try emptied()
        // Tall enough that the options below the work keys need no scrolling.
        let desk = OrdersWindow(store: store, size: CGSize(width: 1_075, height: 1_100), closes: Closes())
        defer { desk.close() }
        try await desk.openStanding()
        let fresh = StandingDraftOrigin.freshTerms(store.state, catalog: store.catalog, port: ceres)
        #expect(!desk.has("standing.authorizes"), "A fresh draft grants nothing")

        try desk.click("standing.choose.mixed")
        #expect(desk.selected("standing.choose.mixed") == true && desk.selected("standing.choose.freight") == false)
        #expect(!desk.has("standing.authorizes") && !desk.has("standing.notes"), "Choosing work switches nothing on")
        let visible = desk.window.convertToScreen(desk.window.contentLayoutRect)
        let toggle = try #require(desk.frame("standing.combine"))
        #expect(visible.contains(toggle), "The switch at \(toggle) is on screen in \(visible)")
        try desk.click("standing.combine")
        #expect(await desk.wait { desk.has("standing.authorizes") }, "\(desk.identifiers())")

        try desk.click("standing.choose.freight")
        #expect(desk.selected("standing.choose.freight") == true && desk.selected("standing.choose.mixed") == false)
        #expect(!desk.has("standing.authorizes") && !desk.has("standing.combine"), "\(desk.identifiers())")
        let note = desk.label("standing.notes") ?? ""
        #expect(note.contains("Combine freight and passengers") && note.contains("All public work"), "\(note)")

        try desk.click("standing.choose.mixed")
        #expect(desk.selected("standing.choose.mixed") == true)
        #expect(desk.has("standing.combine") && !desk.has("standing.authorizes"), "Going back never switches combining on")
        #expect(desk.has("standing.notes"), "The note stays until dismissed")

        try desk.click("standing.choose.freight")
        try desk.click("standing.choose.freight")
        #expect(desk.selected("standing.choose.freight") == true && !desk.has("standing.authorizes"))
        #expect(store.state.orders.active == nil, "Choosing work approves nothing")
        #expect(await desk.wait { !desk.has("standing.checking") && desk.enabled("standing.start") == true },
                "\(desk.identifiers())")
        try desk.click("standing.start")
        var chosen = fresh
        chosen.work = .freight
        #expect(store.state.orders.active?.standing == chosen,
                "Exactly the fresh terms with freight: \(String(describing: store.state.orders.active?.standing)) \(String(describing: store.lastResult))")
        #expect(store.state.orders.active?.standing?.combinesLoads == false)
    }

    /// Escape on the route editor or the library goes back to the draft;
    /// only then does it close Orders. A plate the library asks takes
    /// Escape first and leaves the library open.
    @Test func escapeLeavesAPageBeforeClosingOrdersAndAPlateBeforeThePage() async throws {
        let store = try emptied()
        try #require(store.send(.saveStandingPreset(mixed(trips: 3, otherPort: vesta), name: "Vesta water", replacing: nil)).wasAccepted)
        let closes = Closes()
        let desk = OrdersWindow(store: store, size: CGSize(width: 1_075, height: 710), closes: closes)
        defer { desk.close() }
        try await desk.openStanding()

        try desk.click("standing.route")
        #expect(desk.has(StandingRouteEditor.ID.editor) && !desk.has("standing.start"))
        desk.escape()
        #expect(desk.has("standing.start") && !desk.has(StandingRouteEditor.ID.editor), "\(desk.identifiers())")
        #expect(closes.count == 0, "Escape left the route editor, not Orders")

        try desk.click("standing.strategies")
        #expect(desk.has("strategies.library") && !desk.has("standing.start"))
        try desk.click("strategies.delete")
        #expect(await desk.wait { desk.has("strategies.delete.keep") }, "\(desk.identifiers())")
        desk.escape()
        #expect(await desk.wait { !desk.has("strategies.delete.keep") })
        #expect(desk.has("strategies.library") && closes.count == 0, "Escape closed the plate only")
        #expect(store.state.standingPresets.count == 1, "Nothing was deleted")
        desk.escape()
        #expect(desk.has("standing.start") && !desk.has("strategies.library") && closes.count == 0)

        desk.escape()
        #expect(closes.count == 1, "On the draft, Escape closes Orders as before")
        #expect(store.state.orders.active == nil)
    }

    /// A number typed and left open before a page opens is the draft's on
    /// the way back, and nothing on either page approves anything.
    @Test func numbersTypedBeforeOpeningAPageAreKept() async throws {
        let store = try emptied()
        let desk = OrdersWindow(store: store, size: CGSize(width: 1_075, height: 710), closes: Closes())
        defer { desk.close() }
        try await desk.openStanding()
        try desk.click("standing.trips")
        (desk.window.firstResponder as? NSTextView)?.selectAll(nil)
        desk.type([("2", 19), ("7", 26)])
        #expect(desk.text("standing.trips") == "27")
        try desk.click("standing.route")
        #expect(desk.has(StandingRouteEditor.ID.editor))
        try desk.click(StandingRouteEditor.ID.cancel)
        #expect(desk.has("standing.start"))
        #expect(desk.text("standing.trips") == "27")
        try desk.click("standing.strategies")
        let terms = desk.label("strategies.draft.terms") ?? desk.text("strategies.draft.terms") ?? ""
        #expect(terms.contains("27 flights"), "The library saves the typed number: \(terms)")
        desk.escape()
        #expect(desk.text("standing.trips") == "27" && store.state.orders.active == nil)
    }

    /// A caution and the engine's refusal for the same cause are said once,
    /// as the caution, and the engine's refusal still keeps the key shut.
    @Test func aCautionSpeaksForItsRefusalAndTheEngineStillGuardsSigning() async throws {
        let store = try emptied()
        let desk = OrdersWindow(store: store, size: CGSize(width: 1_075, height: 710), closes: Closes())
        defer { desk.close() }
        try await desk.openStanding()
        try desk.click("standing.cash")
        (desk.window.firstResponder as? NSTextView)?.selectAll(nil)
        desk.type([("9", 25), ("9", 25), ("9", 25), ("9", 25), ("9", 25), ("9", 25)])
        let reserve = try #require(Int(desk.text("standing.cash") ?? ""))
        #expect(reserve > store.state.player.credits)
        #expect(await desk.wait { desk.has("standing.caution.0") && desk.has("standing.bar.blocked") },
                "\(desk.identifiers())")
        #expect(await desk.wait { !desk.has("standing.checking") })
        let caution = desk.label("standing.caution.0") ?? desk.text("standing.caution.0") ?? ""
        #expect(caution.contains("Keep cash"), "\(caution)")
        // The engine refuses these terms, but only for the reason the
        // caution already gives: no second warning in its words.
        let ship = try #require(store.state.player.activeShip)
        var terms = StandingDraftOrigin.opening(store.state, catalog: store.catalog, port: ceres).terms
        terms.cashReserve = reserve
        #expect(store.state.standingApprovalIssue(terms, ship: ship, catalog: store.catalog) != nil)
        #expect(StrategyFit(terms, port: ceres, state: store.state, catalog: store.catalog).approval == nil)
        #expect(!desk.has("standing.approval"), "\(desk.identifiers())")
        #expect(desk.enabled("standing.start") == false)
        try? desk.click("standing.start")
        desk.settle()
        #expect(store.state.orders.active == nil)
    }

    /// A route applied in the editor changes only the route; a circuit is
    /// shown with every stop in order and the way home.
    @Test func anAppliedCircuitNamesEveryStopInOrder() async throws {
        let store = try emptied()
        let desk = OrdersWindow(store: store, size: CGSize(width: 1_075, height: 710), closes: Closes())
        defer { desk.close() }
        try await desk.openStanding()
        let before = try #require(desk.label("standing.route.current"))
        #expect(before.contains("Open routing"), "\(before)")
        try desk.click("standing.route")
        try desk.click(StandingRouteEditor.ID.routing(.fixed))
        try desk.click(StandingRouteEditor.ID.add(mars))
        try desk.click(StandingRouteEditor.ID.add(vesta))
        try desk.click(StandingRouteEditor.ID.apply)
        #expect(desk.has("standing.start"))
        let route = try #require(desk.label("standing.route.current"))
        let names = [ceres, mars, vesta, ceres].map(store.catalog.portName).joined(separator: " → ")
        #expect(route.contains("Circuit · 3 ports") && route.contains(names), "\(route)")
        #expect(store.state.orders.active == nil, "Applying a route approves nothing")
    }

    /// Two strategies with the same terms each load under their own name,
    /// on the badge and in the note, and approve nothing.
    @Test func aLoadedStrategyKeepsItsOwnNameBesideATwin() async throws {
        let store = try emptied()
        let paired = mixed(trips: 2, otherPort: vesta)
        try #require(store.send(.saveStandingPreset(paired, name: "Alpha run", replacing: nil)).wasAccepted)
        try #require(store.send(.saveStandingPreset(paired, name: "Beta run", replacing: nil)).wasAccepted)
        let alpha = try #require(store.state.standingPresets.first { $0.name == "Alpha run" })
        let beta = try #require(store.state.standingPresets.first { $0.name == "Beta run" })
        #expect(alpha.orders == beta.orders && alpha.id != beta.id)
        // Tall enough that both rows are in view: this is about names, not sizes.
        let desk = OrdersWindow(store: store, size: CGSize(width: 1_280, height: 1_000), closes: Closes())
        defer { desk.close() }
        try await desk.openStanding()
        for (visit, preset) in [beta, alpha, beta].enumerated() {
            try desk.click("standing.strategies")
            _ = await desk.wait(1) { desk.frame("strategies.list") != nil }
            if visit > 0 {
                // The draft's twins are all named, not just the first.
                let match = desk.label("strategies.draft.match") ?? desk.text("strategies.draft.match") ?? ""
                #expect(match.contains("“Alpha run”") && match.contains("“Beta run”"), "\(match)")
            }
            try desk.click("strategies.row.\(preset.id)")
            let reviewing = { desk.text("strategies.inspector.name") == preset.name }
            #expect(await desk.wait(until: reviewing) && desk.enabled("strategies.load") == true,
                    "\(String(describing: desk.text("strategies.inspector.name")))")
            try desk.click("strategies.load")
            #expect(desk.has("standing.start") && store.state.orders.active == nil, "Loading approves nothing")
            let note = desk.label("standing.origin") ?? ""
            #expect(note.contains("“\(preset.name)” is loaded"), "\(note)")
            let badge = (desk.label("standing.origin.badge") ?? desk.text("standing.origin.badge") ?? "").lowercased()
            #expect(badge.contains(preset.name.lowercased()) && !badge.contains("edited"), "\(badge)")
        }
    }

    /// Pairing saved with a seated hull, read on a hull with no seats: the
    /// library says it flies freight and market cargo alone, as information.
    /// The terms stay legal and unchanged; Public cabins only stays blocked.
    @Test func aSeatlessHullReadsSavedPairingAsALimitNotABlock() async throws {
        let seated = try emptied()
        let mule = try #require(seated.catalog.hulls[ShipHullID(rawValue: "hull.mule")])
        let id = try ship(seated)
        var state = seated.state
        let pipit = try #require(state.player.ownedShips[id])
        var stock = mule.stockShip(id: id, serial: 1)
        stock.displayName = "Cicada 2"
        state.player.ownedShips[id] = stock
        #expect(state.player.boardedShip?.displayName == "Cicada 2" && pipit.displayName != "Cicada 2")
        let paired = mixed(otherPort: vesta)

        let fit = StrategyFit(paired, port: ceres, state: state, catalog: seated.catalog)
        #expect(fit.limitation == "No seats · freight and market cargo only on Cicada 2")
        #expect(fit.loadable && fit.orders == paired && fit.cautions.isEmpty, "Information only: legal, unchanged, no caution")
        // Read aloud, the note is the whole status, said once.
        #expect(fit.standing == .limited)
        #expect(fit.spokenStanding == "No seats · freight and market cargo only on Cicada 2")
        // With a caution too, both are said, each once.
        var short = paired
        short.cashReserve = state.player.credits + 1
        let both = StrategyFit(short, port: ceres, state: state, catalog: seated.catalog)
        #expect(both.standing == .check)
        #expect(both.spokenStanding == "Check, No seats · freight and market cargo only on Cicada 2")
        #expect(StrategyFit(mixed(otherPort: vesta, combines: false), port: ceres, state: state,
                            catalog: seated.catalog).limitation == nil, "Nothing saved that it can't use")
        #expect(StrategyFit(paired, port: ceres, state: seated.state, catalog: seated.catalog).limitation == nil,
                "The seated hull can pair")
        var cabins = paired
        cabins.work = .passengers
        cabins.combinesLoads = false
        let blocked = StrategyFit(cabins, port: ceres, state: state, catalog: seated.catalog)
        #expect(blocked.limitation == nil && !blocked.clear)
        #expect(blocked.cautions.contains { $0.contains("no passenger seats") }, "Public cabins only stays blocked")
        var aground = state
        aground.player.activeShip = nil
        let unboarded = StrategyFit(paired, port: ceres, state: aground, catalog: seated.catalog)
        #expect(unboarded.limitation == nil && unboarded.cautions.contains { $0.contains("Board a ship") },
                "No hull, no seat limit to name")

        // The library row and review say it where the strategy is chosen.
        let store = try reload(state, seated.catalog)
        try #require(store.state.player.boardedShip?.displayName == "Cicada 2")
        try #require(store.send(.saveStandingPreset(paired, name: "Berth shuttle", replacing: nil)).wasAccepted)
        let preset = try #require(store.state.standingPresets.first)
        let desk = OrdersWindow(store: store, size: CGSize(width: 1_075, height: 710), closes: Closes())
        defer { desk.close() }
        try await desk.openStanding()
        try desk.click("standing.strategies")
        #expect(await desk.wait { desk.has("strategies.limitation") }, "\(desk.identifiers())")
        let note = desk.label("strategies.limitation") ?? desk.text("strategies.limitation") ?? ""
        #expect(note.contains("No seats · freight and market cargo only on Cicada 2"), "\(note)")
        let row = desk.text("strategies.row.\(preset.id)") ?? ""
        #expect(row.hasSuffix(", No seats · freight and market cargo only on Cicada 2"), "\(row)")
        #expect(row.components(separatedBy: "No seats").count == 2 && !row.contains("Fits"), "Said once: \(row)")
        let verdict = desk.label("strategies.verdict") ?? desk.text("strategies.verdict") ?? ""
        #expect(verdict.contains("without pairing") && !verdict.contains("Fits this berth and hull"), "\(verdict)")
        #expect(desk.enabled("strategies.load") == true)
        #expect(store.state.standingPresets.first?.orders == paired, "Reading changes nothing")
    }

    /// Public cabins only on a seatless hull is said once, by its caution:
    /// the forecast's own refusal for the same cause isn't repeated, and the
    /// start key stays shut.
    @Test func aSeatlessCabinsOnlyLineSaysWhyOnce() async throws {
        let seated = try emptied()
        let mule = try #require(seated.catalog.hulls[ShipHullID(rawValue: "hull.mule")])
        let id = try ship(seated)
        var state = seated.state
        var stock = mule.stockShip(id: id, serial: 1)
        stock.displayName = "Cicada 2"
        state.player.ownedShips[id] = stock
        let store = try reload(state, seated.catalog)
        try #require(store.state.player.boardedShip?.displayName == "Cicada 2")
        var cabins = mixed(otherPort: vesta, combines: false)
        cabins.work = .passengers
        // The forecast refuses these terms on its own, too.
        #expect(throws: (any Error).self) {
            try store.transferPlanner.standingPreview(cabins, from: store.state, catalog: store.catalog)
        }
        try #require(store.send(.saveStandingPreset(cabins, name: "Cabins only", replacing: nil)).wasAccepted)
        let desk = OrdersWindow(store: store, size: CGSize(width: 1_075, height: 710), closes: Closes())
        defer { desk.close() }
        try await desk.openStanding()
        try desk.click("standing.strategies")
        #expect(await desk.wait { desk.enabled("strategies.load") == true })
        try desk.click("strategies.load")
        #expect(await desk.wait { desk.has("standing.bar.blocked") && !desk.has("standing.checking") },
                "\(desk.identifiers())")
        let caution = desk.label("standing.caution.0") ?? desk.text("standing.caution.0") ?? ""
        #expect(caution == "Public cabins only, but Cicada 2 has no passenger seats. Choose other work, or board a hull with cabins.",
                "\(caution)")
        #expect(!desk.has("standing.caution.1"))
        #expect(!desk.has("standing.issue") && !desk.has("standing.approval"), "Said once: \(desk.identifiers())")
        #expect(desk.enabled("standing.start") == false)
        try? desk.click("standing.start")
        desk.settle()
        #expect(store.state.orders.active == nil)
    }

    /// On the desk a caution speaks of the draft itself; in the library, of
    /// terms not yet loaded.
    @Test func aCautionOnTheDeskNeverSaysAfterLoading() {
        var terms = mixed()
        terms.work = .passengers
        terms.fuelReserve = 20
        terms.cashReserve = 5_000
        terms.stopAtCash = 900
        let draft = StrategyFit.cautions(terms, ship: "Tug", seats: 0, tank: 20, credits: 1_000, running: true,
                                         context: .draft)
        let saved = StrategyFit.cautions(terms, ship: "Tug", seats: 0, tank: 20, credits: 1_000, running: true)
        #expect(draft.count == 5 && saved.count == 5)
        #expect(draft.allSatisfy { !$0.lowercased().contains("load") }, "\(draft)")
        #expect(saved.contains { $0.contains("after loading") })
        let none = StrategyFit.cautions(terms, ship: nil, seats: 0, tank: nil, credits: 1_000, running: false, context: .draft)
        #expect(none.allSatisfy { !$0.lowercased().contains("load") }, "\(none)")
    }

    /// A loaded strategy only fills the draft: it says so, names what it
    /// authorizes and prices again. A forecast for older decisions or an
    /// earlier hour never signs; a current one starts in one step with
    /// exactly the terms shown.
    @Test func olderForecastsNeverSignAndALoadedStrategyOnlyFillsTheDraft() async throws {
        let store = try emptied()
        let paired = mixed(trips: 2, otherPort: vesta)
        try #require(store.send(.saveStandingPreset(paired, name: "Coolant and a guest", replacing: nil)).wasAccepted)
        let desk = OrdersWindow(store: store, size: CGSize(width: 1_075, height: 710), closes: Closes())
        defer { desk.close() }
        try await desk.openStanding()
        #expect(!desk.has("standing.authorizes"), "A fresh draft grants nothing")

        try desk.click("standing.strategies")
        try desk.click("strategies.load")
        #expect(desk.has("standing.start") && store.state.orders.active == nil, "Loading approves nothing")
        #expect(desk.label("standing.origin")?.contains("“Coolant and a guest” is loaded") == true, "\(desk.identifiers())")
        #expect(desk.has("standing.authorizes") && desk.has("standing.combine"))
        #expect(await desk.wait { desk.has("standing.bar.quote") }, "\(desk.identifiers())")
        #expect(desk.has("standing.first.freight") && desk.has("standing.first.fares"), "\(desk.identifiers())")
        #expect(desk.enabled("standing.start") == true)

        // Another window's decision: the key is pressed before the desk redraws.
        let start = try #require(desk.frame("standing.start"))
        let point = desk.window.convertPoint(fromScreen: CGPoint(x: start.midX, y: start.midY))
        let alert = PriceWatch(station: ceres, item: water, side: .buy, target: 1_000_000)
        try #require(store.send(.watch(alert)).wasAccepted)
        desk.clickAt(point, settling: false)
        #expect(store.state.orders.active == nil, "A forecast for older decisions never signs")
        #expect(await desk.wait { !desk.has("standing.checking") && desk.has("standing.bar.quote") })
        #expect(desk.enabled("standing.start") == true)

        // The board's next hour, with the same decisions: rechecked first.
        try #require(store.send(.setPaused(false)).wasAccepted)
        #expect(await desk.wait { !desk.has("standing.checking") && desk.has("standing.bar.quote") })
        _ = store.tick(realSeconds: 3_600)
        desk.settle(1)
        #expect(desk.has("standing.checking") && desk.enabled("standing.start") == false,
                "A forecast from the last hour is rechecked before it can sign: \(desk.identifiers())")
        #expect(await desk.wait(12) { !desk.has("standing.checking") && desk.has("standing.bar.quote") },
                "\(desk.identifiers())")
        #expect(desk.enabled("standing.start") == true)

        // The same unsettled click as above, now on a current forecast, signs.
        desk.clickAt(point, settling: false)
        desk.settle()
        #expect(store.state.orders.active?.standing == paired, "Exactly the loaded terms, approved in one step: \(String(describing: store.lastResult)) \(desk.identifiers())")
        #expect(!desk.has("game.dialog"), "No plate for a routine approval")
    }
}
