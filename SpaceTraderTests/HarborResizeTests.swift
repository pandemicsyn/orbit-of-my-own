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

private let wide = CGSize(width: 1_620, height: 1_000)
private let smallest = CGSize(width: 600, height: 540)
private let desktop = CGSize(width: 1_920, height: 1_080)

/// A detail that counts its own lifetimes and asks one question, and the
/// list it sits beside.
@MainActor @Observable
private final class SplitProbe {
    var opened = false
    var question: Int?
    var appeared = 0
    var disappeared = 0
    var backs = 0
    var paid = 0
    var binding: Binding<Int?> { Binding(get: { self.question }, set: { self.question = $0 }) }
}

private struct ProbeDesk: View {
    let store: GameStore
    let station: StationDefinition
    let navigation: GameNavigation
    let probe: SplitProbe

    var body: some View {
        GeometryReader { proxy in
            let harbor = Harbor(store: store, navigation: navigation, station: station, narrow: proxy.size.width < 758,
                                width: proxy.size.width, height: proxy.size.height, options: [:],
                                show: { _ in }, passage: { _ in }, leave: { _ in }, plan: { _ in }, send: { _ in false },
                                landscape: false)
            HarborSplit(harbor: harbor, detailOpen: probe.opened, back: {
                probe.opened = false
                probe.backs += 1
            }) {
                Color.gray.frame(height: 400)
            } detail: {
                ProbeDetail(probe: probe)
            }
        }
    }
}

private struct ProbeDetail: View {
    let probe: SplitProbe

    var body: some View {
        Color.blue
            .onAppear { probe.appeared += 1 }
            .onDisappear { probe.disappeared += 1 }
            .gameDialog(item: probe.binding) { value in
                GameDialog("Pay \(value)?", department: "Probe", identifier: "probe.plate",
                           actions: [GameDialogAction("Pay", id: "probe.pay", role: .destructive) { probe.paid += 1 }],
                           cancel: GameDialogCancel(id: "probe.cancel"))
            }
    }
}

/// Resizing during a harbor decision, in a real window with real keys.
/// Crossing the narrow width must move the panes, not rebuild them: the
/// plate, its terms and the choices behind it survive, and Escape goes
/// back exactly one level.
@MainActor @Suite(.serialized)
struct HarborResizeTests {
    // MARK: Window

    private func window(_ view: some View, size: CGSize) -> (NSWindow, NSHostingView<AnyView>) {
        let root = view.frame(maxWidth: .infinity, maxHeight: .infinity).gameDialogHost()
        let host = NSHostingView(rootView: AnyView(root.environment(\.colorScheme, .dark)))
        let window = ViewportWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                                    backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // No open or close animation: while the screen is locked each one stalls and strands a thread.
        window.animationBehavior = .none
        window.setContentSize(size)
        window.orderFrontRegardless()
        window.makeKey()
        settle(host)
        #expect(host.bounds.size == size, "The window opens at exactly \(size)")
        return (window, host)
    }

    /// Long enough to draw, and for a plate to take its keys.
    private func settle(_ host: NSView) {
        for _ in 0..<8 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
    }

    private func resize(_ window: NSWindow, to size: CGSize) {
        window.setContentSize(size)
        if let view = window.contentView { settle(view) }
        #expect(window.contentView?.bounds.size == size)
    }

    private func current(_ event: NSEvent) -> NSEvent {
        NSApp.postEvent(event, atStart: true)
        return NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: event.type), until: Date(),
                               inMode: .default, dequeue: true) ?? event
    }

    /// A click at a point measured from the window's top left.
    private func click(_ point: CGPoint, in window: NSWindow) {
        let location = CGPoint(x: point.x, y: window.contentLayoutRect.height - point.y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                              clickCount: 1, pressure: 1) {
                window.sendEvent(current(event))
            }
        }
        if let view = window.contentView { settle(view) }
    }

    private enum Key { case escape, enter }

    private func press(_ key: Key, in window: NSWindow) {
        let (characters, code): (String, UInt16) = key == .escape ? ("\u{1b}", 53) : ("\r", 36)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { continue }
            let now = current(event)
            if type == .keyUp || !window.performKeyEquivalent(with: now) { window.sendEvent(now) }
        }
        if let view = window.contentView { settle(view) }
    }

    // MARK: The fixture

    /// The viewports above need not fit the attached screen: a window
    /// larger than every display opens, resizes and lays out at exactly
    /// the size asked for.
    @Test func aViewportLargerThanTheScreenKeepsItsExactSize() throws {
        // Past the largest display, or past the desktop viewport when none is attached.
        let screens = NSScreen.screens.map(\.frame)
        let oversize = CGSize(width: (screens.map(\.width).max() ?? desktop.width) + 240,
                              height: (screens.map(\.height).max() ?? desktop.height) + 240)
        let laid = LaidOut()
        let measured = GeometryReader { proxy in
            Color.gray.onAppear { laid.size = proxy.size }.onChange(of: proxy.size) { _, size in laid.size = size }
        }
        let (window, host) = window(measured, size: oversize)
        defer { window.close() }
        #expect(host.bounds.size == oversize && laid.size == oversize, "Opened larger than the screen")
        resize(window, to: smallest)
        #expect(laid.size == smallest)
        resize(window, to: oversize)
        #expect(laid.size == oversize, "Grew past the screen again")
    }

    // MARK: Careers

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

    /// The reported case: a Pipit with an empty hold at Ceres, 28,882 cr
    /// and 36 paid flights behind it.
    private func buyer() throws -> GameStore {
        let signed = try career()
        var state = signed.state
        let ship = try #require(state.player.activeShip)
        state.player.ownedShips[ship]?.lots = []
        state.player.credits = 28_882
        var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        var ledger = try #require(root["ledger"] as? [String: Any])
        ledger["otherPaidTrips"] = 36
        root["ledger"] = ledger
        state = try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: root))
        let store = GameStore(scenario: GameScenario(catalog: signed.catalog, initialState: state), repository: nil,
                              clock: StillClock(), gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        try #require(store.state.ledger.paidTrips == 36 && store.state.player.boardedShip?.lots.isEmpty == true)
        return store
    }

    // MARK: The split itself

    /// An opened detail keeps its identity, and the plate it asked, from
    /// a desktop to the smallest window and back. Return never pays.
    @Test func aPlateFromAnOpenedDetailSurvivesEveryResize() throws {
        let store = try career()
        let station = try #require(store.state.player.currentStation.flatMap { store.catalog.stations[$0] })
        let probe = SplitProbe()
        probe.opened = true
        let (window, _) = window(ProbeDesk(store: store, station: station, navigation: GameNavigation(), probe: probe), size: wide)
        defer { window.close() }
        try #require(probe.appeared == 1)
        probe.question = 7
        if let view = window.contentView { settle(view) }

        for size in [smallest, desktop, smallest, wide] {
            resize(window, to: size)
            #expect(probe.question == 7, "The plate stays open at \(size)")
            #expect(probe.appeared == 1 && probe.disappeared == 0, "The detail is never rebuilt at \(size)")
        }
        press(.enter, in: window)
        #expect(probe.question == 7 && probe.paid == 0, "Return never pays")

        resize(window, to: smallest)
        press(.escape, in: window)
        #expect(probe.question == nil && probe.paid == 0, "Escape closed only the plate")
        #expect(probe.opened && probe.backs == 0 && probe.disappeared == 0, "The detail is still open")
        press(.escape, in: window)
        #expect(probe.backs == 1 && !probe.opened && probe.disappeared == 1, "The next Escape returns to the list")
    }

    /// A wide desk shows a default detail nobody opened. A plate asked from
    /// it keeps that detail on the narrow desk, and after the plate closes,
    /// until Back. With nothing asked, the narrow desk shows the list.
    @Test func theNarrowDeskKeepsADefaultDetailThatAsked() throws {
        let store = try career()
        let station = try #require(store.state.player.currentStation.flatMap { store.catalog.stations[$0] })
        let probe = SplitProbe()
        let (window, _) = window(ProbeDesk(store: store, station: station, navigation: GameNavigation(), probe: probe), size: wide)
        defer { window.close() }
        try #require(probe.appeared == 1, "The wide desk shows the default detail")

        resize(window, to: smallest)
        #expect(probe.disappeared == 1, "Nothing under review: the narrow desk shows the list")
        resize(window, to: wide)
        #expect(probe.appeared == 2)

        probe.question = 3
        if let view = window.contentView { settle(view) }
        resize(window, to: smallest)
        #expect(probe.question == 3 && probe.disappeared == 1, "The asking detail stays on the narrow desk")
        resize(window, to: desktop)
        resize(window, to: smallest)
        #expect(probe.question == 3 && probe.appeared == 2 && probe.disappeared == 1)
        press(.enter, in: window)
        #expect(probe.question == 3 && probe.paid == 0, "Return never pays")

        press(.escape, in: window)
        #expect(probe.question == nil && probe.backs == 0 && probe.disappeared == 1,
                "Escape closed the plate and left its detail on screen")
        press(.escape, in: window)
        #expect(probe.backs == 1 && probe.disappeared == 2, "Back returns to the list")

        // A wide desk forgets the hold: with nothing asked, narrow is the list again.
        resize(window, to: wide)
        probe.question = 4
        if let view = window.contentView { settle(view) }
        resize(window, to: smallest)
        resize(window, to: wide)
        press(.escape, in: window)
        #expect(probe.question == nil && probe.backs == 1)
        resize(window, to: smallest)
        #expect(probe.appeared == 3 && probe.disappeared == 3, "The list, as before the question")
    }

    // MARK: The shipyard

    /// The reported case at the shipyard, for an opened and a default hull,
    /// keeping the Pipit or trading it in. The plate and the chosen trade
    /// survive 1,620 × 1,000 → 600 × 540 → 1,920 × 1,080. Return never pays;
    /// Escape closes the plate onto the same sheet, then goes to the list.
    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func aShipPurchaseUnderReviewSurvivesResizing(opened: Bool, trade: Bool) throws {
        let store = try buyer()
        let port = try #require(store.state.player.currentStation)
        let station = try #require(store.catalog.stations[port])
        let navigation = GameNavigation()
        navigation.harborDesk = .dealers
        let stock = store.catalog.hullsByPrice.filter { $0.factoryPorts(on: store.state.currentTime).contains(station.id) }
        // The reported Cicada when opened; otherwise the hull the desk shows first.
        let model = try #require(opened ? stock.first { $0.id.rawValue == "hull.cicada" } ?? stock.first : stock.first)
        try #require(try store.state.purchaseQuote(for: model.id, catalog: store.catalog).canPurchase,
                     "The captain can buy the \(model.displayName)")
        if opened { navigation.dealerFocus = .init(model: model.id, listing: nil) }
        let credits = store.state.player.credits
        let fleet = store.state.player.ownedShips
        func untouched() -> Bool { store.state.player.credits == credits && store.state.player.ownedShips == fleet }

        let (window, host) = window(HarborView(store: store, station: station, navigation: navigation, plan: { _ in }), size: wide)
        defer { window.close() }
        // The lit header at each size, to tell when the plate dims it.
        var lit: [CGFloat: CGFloat] = [:]
        for size in [smallest, desktop, wide] {
            resize(window, to: size)
            lit[size.width] = try Shot(host).brightness(rows: 2...28)
        }
        func dimmed(_ size: CGSize) throws -> Bool {
            try Shot(host).brightness(rows: 2...28) < (lit[size.width] ?? 0) * 0.8
        }

        let review = try #require(Shot(host).review(below: wide.height * 0.3), "The amber review key")
        #expect(try Shot(host).tradeChosen(above: review) == false, "Keep is the default")
        if trade {
            let keep = try #require(Shot(host).segment(above: review))
            click(CGPoint(x: 2 * review.x - keep.x, y: keep.y - 14), in: window)
            let moved = try #require(Shot(host).review(below: wide.height * 0.3))
            #expect(try Shot(host).tradeChosen(above: moved) == true, "Trade is chosen")
        }
        let key = try #require(Shot(host).review(below: wide.height * 0.3))
        click(key, in: window)
        #expect(try dimmed(wide), "The purchase plate is open")
        press(.enter, in: window)
        #expect(try dimmed(wide) && untouched(), "Return never pays")

        for size in [smallest, desktop, smallest] {
            resize(window, to: size)
            #expect(try dimmed(size), "The plate stays open at \(Int(size.width)) × \(Int(size.height))")
            #expect(untouched())
        }

        press(.escape, in: window)
        #expect(try !dimmed(smallest) && untouched(), "Escape closed the plate and spent nothing")
        let sheet = try #require(Shot(host).review(below: smallest.height * 0.3), "The same dealer sheet, not the list")
        #expect(try Shot(host).tradeChosen(above: sheet) == trade, "The trade choice survived")
        press(.escape, in: window)
        #expect(try Shot(host).review(below: smallest.height * 0.3) == nil, "The next Escape shows the list")
        #expect(navigation.harborDesk == .dealers && untouched())
    }
}

/// A test window that keeps exactly the frame it is given. AppKit would
/// fit a titled window onto the attached screen, so an 891-point laptop
/// could not host a 1,000- or 1,080-point viewport.
private final class ViewportWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The size SwiftUI laid a view out at.
@MainActor @Observable
private final class LaidOut {
    var size: CGSize = .zero
}

/// The window's pixels. Keys are found by their face: the amber primary
/// key and the brass bar under a lit selector segment.
@MainActor
private struct Shot {
    typealias Pixel = (r: CGFloat, g: CGFloat, b: CGFloat)
    let rep: NSBitmapImageRep
    let scale: CGFloat
    // The bitmap's layout and the amber band, worked out once per shot
    // rather than for every pixel scanned.
    private let data: UnsafeMutablePointer<UInt8>
    private let row: Int
    private let step: Int
    private let first: Int
    private let low: Pixel
    private let high: Pixel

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
        // The palette in the bitmap's own color space, give or take the slack.
        let device = { (color: Color) -> Pixel in
            let native = NSColor(color).usingColorSpace(rep.colorSpace) ?? NSColor(color)
            return (native.redComponent, native.greenComponent, native.blueComponent)
        }
        let a = device(PortPalette.keyLight), b = device(PortPalette.brass)
        let slack: CGFloat = 0.04
        low = (min(a.r, b.r) - slack, min(a.g, b.g) - slack, min(a.b, b.b) - slack)
        high = (max(a.r, b.r) + slack, max(a.g, b.g) + slack, max(a.b, b.b) + slack)
    }

    private func rgb(_ x: Int, _ y: Int) -> Pixel {
        let p = data + y * row + x * step + first
        return (CGFloat(p[0]) / 255, CGFloat(p[1]) / 255, CGFloat(p[2]) / 255)
    }

    private func amber(_ c: Pixel) -> Bool {
        low.r <= c.r && c.r <= high.r && low.g <= c.g && c.g <= high.g && low.b <= c.b && c.b <= high.b
    }

    func brightness(rows: ClosedRange<CGFloat>) -> CGFloat {
        var total: CGFloat = 0, count: CGFloat = 0
        for y in stride(from: Int(rows.lowerBound * scale), through: Int(rows.upperBound * scale), by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 5) {
                let c = rgb(x, y)
                total += (c.r + c.g + c.b) / 3
                count += 1
            }
        }
        return total / max(1, count)
    }

    /// Blocks of rows that each hold a long amber run, top to bottom, in
    /// window points: (center, top, bottom).
    private func blocks(from top: CGFloat, to bottom: CGFloat, run points: CGFloat) -> [(CGPoint, CGFloat, CGFloat)] {
        let minimum = Int(points * scale)
        var found: [(CGPoint, CGFloat, CGFloat)] = []
        var block: [(y: Int, start: Int, end: Int)] = []
        func close() {
            if let first = block.first, let last = block.last,
               let left = block.map(\.start).min(), let right = block.map(\.end).max() {
                found.append((CGPoint(x: CGFloat(left + right) / 2 / scale, y: CGFloat(first.y + last.y) / 2 / scale),
                              CGFloat(first.y) / scale, CGFloat(last.y) / scale))
            }
            block = []
        }
        for y in stride(from: max(0, Int(top * scale)), to: min(rep.pixelsHigh, Int(bottom * scale)), by: 2) {
            var run = 0
            var best: (start: Int, end: Int)?
            for x in 0..<rep.pixelsWide {
                if amber(rgb(x, y)) {
                    run += 1
                    if run >= minimum, (best.map { $0.end - $0.start + 1 } ?? 0) < run { best = (x - run + 1, x) }
                } else {
                    run = 0
                }
            }
            if let best { block.append((y, best.start, best.end)) } else { close() }
        }
        close()
        return found
    }

    /// The center of the lowest amber primary key, a face at least 30
    /// points tall: the purchase key in the footer, below a license's
    /// savings key.
    func review(below: CGFloat) -> CGPoint? {
        blocks(from: below, to: CGFloat(rep.pixelsHigh) / scale, run: 110).last { $0.2 - $0.1 >= 30 }?.0
    }

    /// The brass bar under the lit segment of the selector above the key.
    func segment(above key: CGPoint) -> CGPoint? {
        blocks(from: key.y - 130, to: key.y - 30, run: 40).last { $0.2 - $0.1 < 8 }?.0
    }

    /// Whether the right-hand (Trade) segment is lit, if there is a selector.
    func tradeChosen(above key: CGPoint) -> Bool? {
        segment(above: key).map { $0.x > key.x }
    }
}

/// Counts what Orders asked of the game beneath it.
@MainActor @Observable
private final class OrdersDesk {
    var closes = 0
    var arrivals = 0
}

/// Orders over the game, resized during a decision, as reported: seed 31,
/// a Pipit at Ceres planning Mars then Vesta with the clock paused. A plate
/// asked from inside a column survives the switch between side-by-side
/// columns and one scrolling column, both ways, with the route or the held
/// terms still behind it, and an open stop editor stays open. Return never
/// confirms; Escape closes only the plate and changes nothing; one
/// confirmation acts once.
@MainActor @Suite(.serialized)
struct OrdersResizeTests {
    private static let reported = CGSize(width: 1_470, height: 940)
    private static let smallest = CGSize(width: 600, height: 540)
    private static let large = CGSize(width: 1_950, height: 1_100)
    private static let laptop = CGSize(width: 1_140, height: 780)
    private let ceres = StationID(rawValue: "station.ceres-mining-one")
    private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
    private let vesta = StationID(rawValue: "station.vesta-quiet-works")
    private let water = CommodityID(rawValue: "commodity.water")

    /// Orders as the game window draws it: the automatic interface scale
    /// with the dialog host inside it.
    private struct Viewport: View {
        let store: GameStore
        let request: OrdersRequest
        let desk: OrdersDesk

        var body: some View {
            GeometryReader { window in
                let factor = InterfaceScale.automatic.factor(in: window.size)
                OrderDesk(store: store, request: request, close: { desk.closes += 1 }, openArrival: { desk.arrivals += 1 })
                    .gameDialogHost()
                    .frame(width: window.size.width / factor, height: window.size.height / factor)
                    .scaleEffect(factor)
                    .frame(width: window.size.width, height: window.size.height)
            }
        }
    }

    // MARK: Careers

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

    private func pause(_ store: GameStore) throws {
        if !store.state.isPaused { try #require(store.send(.setPaused(true)).wasAccepted) }
    }

    private func coolant(_ store: GameStore) throws -> (offer: FreightOffer, plan: LoadPlan) {
        let preview = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        return (preview.offer, try #require(preview.best))
    }

    /// Ceres → Mars → Vesta: the coolant water for Vesta, four more aboard,
    /// and Nell Ward's party for Mars as the first stop.
    private func twoStops() throws -> GameStore {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        #expect(store.proposeVoyage(PlannerIntent(try coolant(store).plan)) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { $0.id == mars })
        let party = try #require(gate.parties.first { $0.lead.name == "Nell Ward" })
        var request = PlannerIntent(destination: mars)
        let cabin: CabinReservation = try #require(gate.reserving([party.id]))
        request.cabin = cabin
        let choice = try #require(store.proposeVoyage(request))
        #expect(store.resolveVoyage(choice, .stopFirst) == .done)
        try #require(store.voyageDraft?.ports == [mars, vesta])
        try pause(store)
        return store
    }

    /// The coolant route held for review at Ceres, its job re-posted for
    /// 114 cr less since approval: the held card offers the new terms.
    private func heldWithNewTerms() throws -> (GameStore, StoppedPlan.Requote) {
        let signed = try career()
        let job = try coolant(signed)
        #expect(signed.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(signed.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = 250; $0.response = .flexible(days: 1) } }.wasAccepted)
        try #require(signed.approvePlan(try signed.planAuthorization(.approve(legs: 1)).get()).wasAccepted)
        try #require(signed.send(.advanceTime(to: signed.state.currentTime.addingDays(3))).wasAccepted)
        try #require(signed.stoppedPlan() != nil)

        var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(signed.state)) as? [String: Any])
        var board = try #require(root["board"] as? [String: Any])
        var offers = try #require(board["offers"] as? [[String: Any]])
        var posting = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job.offer)) as? [String: Any])
        var lane = try #require(posting["lane"] as? [String: Any])
        lane["payment"] = (lane["payment"] as? Int ?? 0) - 114
        posting["lane"] = lane
        if let base = posting["basePayment"] as? Int { posting["basePayment"] = base - 114 }
        // The id is worked out from the posting, not stored with it.
        offers.removeAll { posted in
            (try? JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: posted)))?.id == job.offer.id
        }
        offers.append(posting)
        board["offers"] = offers
        root["board"] = board
        let state = try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: root))
        let store = GameStore(scenario: GameScenario(catalog: signed.catalog, initialState: state), repository: nil,
                              clock: StillClock(), gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        try pause(store)
        let held = try #require(store.stoppedPlan(), "Still held for review")
        let requote = try #require(held.requotes.first { $0.new != nil }, "The held card offers the re-posted terms")
        return (store, requote)
    }

    /// Everything a plate could spend, move or sign.
    private struct Snapshot: Equatable {
        let credits: Int
        let cargo: [CommodityID: Int]
        let plan: VoyageDraft?
        let orders: CaptainOrders
        let time: GameTime

        @MainActor init(_ store: GameStore) {
            credits = store.state.player.credits
            cargo = store.state.player.boardedShip?.cargo ?? [:]
            plan = store.voyageDraft
            orders = store.state.orders
            time = store.state.currentTime
        }
    }

    // MARK: Window and keys

    private func open(_ view: some View, size: CGSize) -> (NSWindow, NSHostingView<AnyView>) {
        let host = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark)))
        let window = ViewportWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                                    backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // No open or close animation: while the screen is locked each one stalls and strands a thread.
        window.animationBehavior = .none
        window.setContentSize(size)
        window.orderFrontRegardless()
        window.makeKey()
        settle(window)
        #expect(host.bounds.size == size, "The window opens at exactly \(size)")
        return (window, host)
    }

    private func settle(_ window: NSWindow) {
        for _ in 0..<8 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
    }

    private func resize(_ window: NSWindow, to size: CGSize) {
        window.setContentSize(size)
        settle(window)
        #expect(window.contentView?.bounds.size == size)
    }

    private func current(_ event: NSEvent) -> NSEvent {
        NSApp.postEvent(event, atStart: true)
        return NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: event.type), until: Date(),
                               inMode: .default, dequeue: true) ?? event
    }

    private enum Key { case escape, enter }

    private func press(_ key: Key, in window: NSWindow) {
        let (characters, code): (String, UInt16) = key == .escape ? ("\u{1b}", 53) : ("\r", 36)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { continue }
            let now = current(event)
            if type == .keyUp || !window.performKeyEquivalent(with: now) { window.sendEvent(now) }
        }
        settle(window)
    }

    // MARK: The accessibility tree

    /// Builds SwiftUI's accessibility tree, as an assistive client does,
    /// for the length of `body`.
    private func assisted<T>(_ body: () throws -> T) rethrows -> T {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        return try body()
    }

    private func read(_ element: NSObject, _ getter: String) -> Any? {
        element.responds(to: NSSelectorFromString(getter)) ? element.value(forKey: getter) : nil
    }

    private func all(in node: NSObject, where match: (NSObject) -> Bool) -> [NSObject] {
        let children = ((read(node, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }
        return (match(node) ? [node] : []) + children.flatMap { all(in: $0, where: match) }
    }

    /// Every element with `id`, waiting up to two seconds for the first.
    private func elements(_ id: String, in host: NSView, wait: Bool = true) -> [NSObject] {
        assisted {
            var found = all(in: host) { read($0, "accessibilityIdentifier") as? String == id }
            for _ in 0..<(wait ? 20 : 0) where found.isEmpty {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                found = all(in: host) { read($0, "accessibilityIdentifier") as? String == id }
            }
            return found
        }
    }

    private func count(_ id: String, in host: NSView) -> Int { elements(id, in: host, wait: false).count }

    /// Presses the key with `id` as an assistive client would.
    private func press(_ id: String, in window: NSWindow) throws {
        let host = try #require(window.contentView)
        try assisted {
            let target = try #require(elements(id, in: host).first, "No \(id) on screen")
            let selector = NSSelectorFromString("accessibilityPerformPress")
            try #require(target.responds(to: selector))
            typealias Action = @convention(c) (AnyObject, ObjectiveC.Selector) -> Bool
            _ = unsafeBitCast(target.method(for: selector), to: Action.self)(target, selector)
        }
        settle(window)
    }

    // MARK: Scrolling

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
    }

    /// Content the scroll view holds beyond what it shows.
    private func hidden(_ scroll: NSScrollView) -> CGFloat {
        max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
    }

    // MARK: Removing a stop

    /// The reported case. The removal plate for Mars, asked at 1,470 × 940,
    /// survives 600 × 540, 1,950 × 1,100 and 1,140 × 780 and back. Return
    /// never removes. Escape closes the plate onto the same plan; asked
    /// again on the narrow desk and confirmed once on the wide one, Mars
    /// alone is removed, once.
    @Test func aStopRemovalUnderReviewSurvivesResizingBothWays() throws {
        let store = try twoStops()
        let desk = OrdersDesk()
        let before = Snapshot(store)
        let (window, host) = open(Viewport(store: store, request: .desk, desk: desk), size: Self.reported)
        defer { window.close() }
        try #require(!elements("plan.stop.1.remove", in: host).isEmpty, "Orders opens on the route")
        #expect(Snapshot(store) == before, "Opening Orders changes nothing")

        // An open stop editor stays open across the width, both ways.
        try press("plan.stop.2.edit", in: window)
        try #require(count("plan.stop.2.settings", in: host) == 1, "Vesta's settings are open")
        for size in [Self.smallest, Self.reported] {
            resize(window, to: size)
            #expect(count("plan.stop.2.settings", in: host) == 1, "Still open at \(Int(size.width)) × \(Int(size.height))")
        }
        try press("plan.stop.2.edit", in: window)
        #expect(count("plan.stop.2.settings", in: host) == 0 && Snapshot(store) == before, "Closed again, nothing changed")

        try press("plan.stop.1.remove", in: window)
        try #require(count("plan.confirm.plate", in: host) == 1, "The removal plate is open")
        for size in [Self.smallest, Self.large, Self.laptop, Self.smallest, Self.reported] {
            resize(window, to: size)
            #expect(count("plan.confirm.plate", in: host) == 1, "One plate stays open at \(Int(size.width)) × \(Int(size.height))")
            #expect(Snapshot(store) == before && desk.closes == 0)
        }
        press(.enter, in: window)
        #expect(count("plan.confirm.plate", in: host) == 1 && Snapshot(store) == before, "Return never removes")

        resize(window, to: Self.smallest)
        press(.escape, in: window)
        #expect(count("plan.confirm.plate", in: host) == 0, "Escape closed the plate")
        #expect(Snapshot(store) == before && desk.closes == 0, "and only the plate: Orders and the plan are as they were")
        #expect(!elements("plan.stop.2.remove", in: host).isEmpty, "Both stops are still on the narrow desk")

        try press("plan.stop.1.remove", in: window)
        try #require(count("plan.confirm.plate", in: host) == 1, "Asked again on the narrow desk")
        resize(window, to: Self.large)
        #expect(count("plan.confirm.plate", in: host) == 1)
        try press("plan.confirm", in: window)
        #expect(count("plan.confirm.plate", in: host) == 0)
        #expect(store.voyageDraft?.ports == [vesta], "Confirmed once: Mars alone is removed")
        #expect(store.state.player.credits == before.credits && store.state.player.boardedShip?.cargo == before.cargo,
                "Cargo aboard stays aboard")
        #expect(store.state.orders == before.orders && desk.closes == 0)
    }

    // MARK: Held terms

    /// New terms on a held stop under review keep their plate across the
    /// same sizes. Escape takes nothing; a single confirmation puts the
    /// reviewed posting on the plan once, with nothing signed or spent.
    @Test func heldTermsUnderReviewSurviveResizingBothWays() throws {
        let (store, requote) = try heldWithNewTerms()
        let new = try #require(requote.new)
        let id = "orders.requote.\(requote.stop + 1).\(requote.old.id)"
        let desk = OrdersDesk()
        let (window, host) = open(Viewport(store: store, request: .desk, desk: desk), size: Self.reported)
        defer { window.close() }
        try #require(!elements("orders.stopped", in: host).isEmpty, "Orders opens on the held route")
        // Opening the log marks the stop read; nothing else moves.
        let before = Snapshot(store)

        try press(id, in: window)
        try #require(count(id + ".dialog", in: host) == 1, "The new terms are under review")
        for size in [Self.smallest, Self.large, Self.laptop, Self.smallest, Self.reported] {
            resize(window, to: size)
            #expect(count(id + ".dialog", in: host) == 1, "One plate stays open at \(Int(size.width)) × \(Int(size.height))")
            #expect(Snapshot(store) == before && desk.closes == 0)
        }
        press(.enter, in: window)
        #expect(count(id + ".dialog", in: host) == 1 && Snapshot(store) == before, "Return takes nothing")

        resize(window, to: Self.smallest)
        press(.escape, in: window)
        #expect(count(id + ".dialog", in: host) == 0, "Escape closed the plate")
        #expect(Snapshot(store) == before && desk.closes == 0, "and took nothing")
        #expect(!elements("orders.stopped", in: host).isEmpty && !elements("orders.setAside", in: host).isEmpty,
                "The held route is still under review")

        try press(id, in: window)
        resize(window, to: Self.laptop)
        try #require(count(id + ".dialog", in: host) == 1)
        try press(id + ".confirm", in: window)
        #expect(count(id + ".dialog", in: host) == 0)
        #expect(store.voyageDraft?.first?.offer == new, "The reviewed posting is on the plan")
        #expect(store.state.player.credits == before.credits && store.state.player.boardedShip?.cargo == before.cargo)
        #expect(store.state.orders.revision == before.orders.revision && desk.closes == 0, "Still held: approval is separate")
    }

    // MARK: Scrolling

    /// Side by side, each column has its own scroll view and the desk does
    /// not scroll. One above the other, a single scroll view holds both
    /// columns at full height, so everything is in reach. On the route,
    /// the plan and the approval sit in the columns with no scroll view of
    /// their own between; on the log, the held route and its history.
    @Test(arguments: [false, true])
    func eachLayoutKeepsEverythingInReach(held: Bool) throws {
        let store = held ? try heldWithNewTerms().0 : try twoStops()
        let marker = held ? "orders.stopped" : "plan.stop.2.remove"
        let (window, host) = open(Viewport(store: store, request: .desk, desk: OrdersDesk()), size: Self.laptop)
        defer { window.close() }
        try #require(!elements(marker, in: host).isEmpty)

        /// The desk's scroll view and its two columns, left to right.
        func desk() throws -> (NSScrollView, [NSScrollView]) {
            let all = scrollViews(in: host)
            let outermost = all.filter { view in !all.contains { $0 !== view && view.isDescendant(of: $0) } }
            #expect(outermost.count == 1, "One desk")
            let outer = try #require(outermost.first)
            let columns = all.filter { $0.enclosingScrollView === outer }
                .sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
            #expect(columns.count == 2, "Two columns, each directly inside the desk")
            return (outer, columns)
        }

        for size in [Self.laptop, Self.large] {
            resize(window, to: size)
            let (outer, columns) = try desk()
            #expect(hidden(outer) <= 1, "The wide desk is held to the window at \(Int(size.width))")
            let frames = columns.map { $0.convert($0.bounds, to: nil) }
            #expect(frames.allSatisfy { $0.height >= outer.frame.height * 0.9 }, "Each column fills the desk's height")
            if frames.count == 2 { #expect(frames[0].maxX <= frames[1].minX + 1, "Side by side") }
        }

        resize(window, to: Self.smallest)
        let (outer, columns) = try desk()
        #expect(hidden(outer) > 1, "The narrow desk scrolls")
        #expect(columns.allSatisfy { hidden($0) <= 1 }, "No column hides content inside the narrow desk")
        // Both columns stand at full height in the one scrolling document.
        let stacked = columns.map(\.frame.height).reduce(0, +)
        #expect(abs((outer.documentView?.frame.height ?? 0) - stacked - 35) <= 2,
                "The desk scrolls the whole of both columns, the rule and its spacing")
        resize(window, to: Self.laptop)
        let (wide, _) = try desk()
        #expect(hidden(wide) <= 1, "Wide again, the desk is held to the window")
        #expect(count(marker, in: host) == 1)
    }
}
