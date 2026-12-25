import AppKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")
private let mercury = StationID(rawValue: "station.mercury-helios-forge")
private let titan = StationID(rawValue: "station.titan-stillwater")

private struct StillClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

/// What the editor handed back.
@MainActor @Observable
private final class Outcome {
    var applied: [StandingOrders] = []
    var cancelled = 0
}

/// Sizes a probe layout read from its child.
@MainActor
private final class Measured {
    var sizes: [CGSize] = []
}

/// Asks its one child for its size under each proposal, as a parent may.
private struct MeasureEach: Layout {
    let proposals: [ProposedViewSize]
    let measured: Measured

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        for each in proposals {
            let size = subviews.first?.sizeThatFits(each) ?? .zero
            MainActor.assumeIsolated { measured.sizes.append(size) }
        }
        return proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The route editor's draft rules, its hand-back and the editor on screen
/// at the Orders desk's widest and narrowest sizes.
@MainActor @Suite(.serialized)
struct StandingRouteEditorTests {
    private let catalog = GameContent.newCareer.catalog

    /// A line with every limit set away from its default, so a dropped
    /// field shows.
    private func line(otherPort: StationID? = nil, circuit: [StationID]? = nil) -> StandingOrders {
        var line = StandingOrders(home: ceres, otherPort: otherPort, circuitStops: circuit, work: .passengers,
                                  priority: .perTrip, pace: .longRun, trips: 7, maximumSpend: 4_321, cashReserve: 987,
                                  fuelReserve: 3, minimumNet: 77, waitDays: 13, service: true)
        line.stopAtCash = 54_321
        return line
    }

    /// The encoded line without its route: every other field, including
    /// any added later, must come back unchanged.
    private func terms(_ line: StandingOrders) throws -> [String: String] {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(line)) as? [String: Any] ?? [:]
        return object.filter { $0.key != "otherPort" && $0.key != "circuitStops" }.mapValues { "\($0)" }
    }

    // MARK: Opening

    @Test func eachKindOfLineOpensAsItIs() {
        let open = StandingRouteDraft(line: line(), catalog: catalog)
        #expect(open.routing == .open && open.stops.isEmpty && open.kind == .open && open.repairs.isEmpty)
        #expect(open.ports == [ceres] && !open.changed(in: catalog))

        let pair = StandingRouteDraft(line: line(otherPort: mars), catalog: catalog)
        #expect(pair.routing == .fixed && pair.stops == [mars] && pair.kind == .pair && pair.repairs.isEmpty)
        #expect(!pair.changed(in: catalog))

        let loop = StandingRouteDraft(line: line(circuit: [mars, vesta]), catalog: catalog)
        #expect(loop.kind == .circuit && loop.ports == [ceres, mars, vesta] && !loop.changed(in: catalog))
        #expect(loop.applied(in: catalog) == line(circuit: [mars, vesta]))
    }

    /// A line the engine would refuse opens with every repair named and
    /// counts as changed, so nothing is dropped silently.
    @Test func aMalformedLineIsRepairedOutLoud() throws {
        var broken = line(circuit: [mars, ceres, mars, StationID(rawValue: "station.nowhere"), vesta])
        broken.otherPort = earth
        let draft = StandingRouteDraft(line: broken, catalog: catalog)
        #expect(draft.stops == [mars, vesta])
        #expect(draft.repairs.count == 4, "\(draft.repairs)")
        #expect(draft.repairs.contains { $0.contains("Earth-Luna") } && draft.repairs.contains { $0.contains("twice") })
        #expect(draft.changed(in: catalog))
        let fixed = try #require(draft.applied(in: catalog))
        #expect(fixed.otherPort == nil && fixed.circuitStops == [mars, vesta])

        let homeOnly = StandingRouteDraft(line: line(otherPort: ceres), catalog: catalog)
        #expect(homeOnly.routing == .fixed && homeOnly.stops.isEmpty && homeOnly.repairs.count == 1)
        #expect(homeOnly.applied(in: catalog) == nil && homeOnly.issue(in: catalog) != nil)

        let long = StandingRouteDraft(line: line(circuit: [mars, vesta, earth, venus, mercury, titan]), catalog: catalog)
        #expect(long.stops == [mars, vesta, earth, venus, mercury] && long.repairs.count == 2, "\(long.repairs)")

        // A one-port circuit opens as the two-port line it can only be, and says so.
        let single = StandingRouteDraft(line: line(circuit: [mars]), catalog: catalog)
        #expect(single.kind == .pair && single.repairs.count == 1 && single.changed(in: catalog))
        let none = StandingRouteDraft(line: line(circuit: []), catalog: catalog)
        #expect(none.kind == .empty && none.repairs.count == 1 && none.applied(in: catalog) == nil)
    }

    // MARK: Editing

    @Test func addingAppendsOnlyNewPortsUpToSix() {
        var draft = StandingRouteDraft(line: line(), catalog: catalog)
        var added = draft.add(mars, in: catalog)
        #expect(!added, "Open routing takes no ports")
        draft.choose(.fixed)
        #expect(draft.kind == .empty && draft.issue(in: catalog) != nil && draft.applied(in: catalog) == nil, "A fixed line needs a port")
        #expect(draft.finalPort(trips: 7) == nil && draft.landings(at: ceres, trips: 7) == nil)
        let empty = StandingRouteText.ending(draft, line: line(), catalog: catalog)
        #expect(empty.contains("Add a port") && !empty.contains("lap"), "\(empty)")
        added = draft.add(ceres, in: catalog)
        #expect(!added, "Home is never a stop")
        added = draft.add(mars, in: catalog)
        #expect(added && draft.kind == .pair)
        added = draft.add(mars, in: catalog)
        #expect(!added, "No duplicate stops")
        added = draft.add(StationID(rawValue: "station.nowhere"), in: catalog)
        #expect(!added)
        for port in [vesta, earth, venus, mercury] {
            added = draft.add(port, in: catalog)
            #expect(added)
        }
        #expect(draft.ports == [ceres, mars, vesta, earth, venus, mercury] && draft.isFull)
        added = draft.add(titan, in: catalog)
        #expect(!added && !draft.canAdd(titan, in: catalog), "Six ports at most")
        #expect(draft.kind == .circuit && draft.issue(in: catalog) == nil)
    }

    @Test func stopsMoveWithinTheLineAndHomeStaysFirst() {
        var draft = StandingRouteDraft(line: line(circuit: [mars, vesta, earth]), catalog: catalog)
        var done = draft.move(mars, by: -1)
        #expect(!draft.canMove(mars, by: -1) && !done, "The first stop cannot pass home")
        done = draft.move(earth, by: 1)
        #expect(!done, "The last stop stays before the return")
        done = draft.move(ceres, by: 1) || draft.remove(ceres)
        #expect(!done, "Home is locked")
        done = draft.move(vesta, by: 2)
        #expect(!done && !draft.canMove(mars, by: 2), "One place at a time")
        for offset in [Int.min, Int.max, 0] {
            done = draft.move(vesta, by: offset)
            #expect(!done && !draft.canMove(vesta, by: offset), "Offset \(offset) is refused without trapping")
        }
        #expect(draft.stops == [mars, vesta, earth], "Refused edits change nothing")
        done = draft.move(earth, by: -1)
        #expect(done && draft.stops == [mars, earth, vesta])
        done = draft.move(mars, by: 1)
        #expect(done && draft.stops == [earth, mars, vesta])
        draft.reverse()
        #expect(draft.ports == [ceres, vesta, mars, earth])
        done = draft.remove(mars)
        #expect(done && draft.stops == [vesta, earth])
        done = draft.remove(mars)
        #expect(!done)
        done = draft.remove(vesta)
        #expect(done && draft.kind == .pair)
        done = draft.remove(earth)
        #expect(done && draft.applied(in: catalog) == nil)
    }

    /// Open routing keeps the ports aside; choosing a fixed line again
    /// restores them in the same order.
    @Test func openRoutingSetsThePortsAsideUntilChosenAgain() throws {
        var draft = StandingRouteDraft(line: line(circuit: [mars, vesta]), catalog: catalog)
        draft.choose(.open)
        let open = try #require(draft.applied(in: catalog))
        #expect(open.otherPort == nil && open.circuitStops == nil && draft.ports == [ceres])
        let edited = draft.move(vesta, by: -1) || draft.remove(vesta)
        #expect(!edited, "No edits to set-aside ports")
        draft.choose(.fixed)
        #expect(draft.stops == [mars, vesta] && !draft.changed(in: catalog))
    }

    /// Apply replaces only the route, as one of the two route fields.
    @Test(arguments: [[StationID](), [mars], [mars, vesta], [vesta, mars, earth, venus, mercury]])
    func applyingReplacesOnlyTheRoute(_ stops: [StationID]) throws {
        for start in [line(), line(otherPort: titan), line(circuit: [earth, venus, titan])] {
            var draft = StandingRouteDraft(line: start, catalog: catalog)
            draft.choose(.fixed)
            for port in draft.stops { draft.remove(port) }
            for port in stops {
                let added = draft.add(port, in: catalog)
                #expect(added)
            }
            if stops.isEmpty { draft.choose(.open) }
            let result = try #require(draft.applied(in: catalog))
            #expect(try terms(result) == terms(start))
            #expect(result.home == ceres)
            switch stops.count {
            case 0: #expect(result.otherPort == nil && result.circuitStops == nil)
            case 1: #expect(result.otherPort == stops[0] && result.circuitStops == nil)
            default: #expect(result.otherPort == nil && result.circuitStops == stops)
            }
            #expect(result.routePorts.map { $0 == [ceres] + stops } ?? stops.isEmpty)
        }
    }

    /// Every route the editor can apply passes the engine's route check;
    /// the hand-made route it would never produce does not.
    @Test func theEngineAcceptsEveryAppliedRoute() throws {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: nil, clock: StillClock(),
                              gameSecondsPerRealSecond: 1, uptime: { 1_000 })
        let port = try #require(store.state.player.currentStation)
        func routeRefusal(_ terms: StandingOrders) -> CommandRejection? {
            do { _ = try store.transferPlanner.standingPreview(terms, from: store.state, catalog: store.catalog) }
            catch let refusal as CommandRejection { return refusal.reason == .unavailableRoute ? refusal : nil }
            catch { return nil }
            return nil
        }
        var start = line()
        start = try #require(start.starting(at: port))
        for stops in [[], [mars], [mars, vesta], [vesta, mars, earth, venus, mercury]] as [[StationID]] {
            var draft = StandingRouteDraft(line: start, catalog: store.catalog)
            draft.choose(.fixed)
            for stop in stops where stop != port { draft.add(stop, in: store.catalog) }
            if draft.stops.isEmpty { draft.choose(.open) }
            let applied = try #require(draft.applied(in: store.catalog))
            #expect(routeRefusal(applied) == nil, "\(stops)")
        }
        var refused = start
        refused.circuitStops = [mars]
        #expect(routeRefusal(refused) != nil, "The check this test relies on still runs")
    }

    // MARK: Counting flights

    @Test func eachLandingCountsAndTheLastFlightMayEndAway() {
        var draft = StandingRouteDraft(line: line(circuit: [mars, vesta]), catalog: catalog)
        #expect(draft.landings(at: mars, trips: 7) == [1, 4, 7])
        #expect(draft.landings(at: vesta, trips: 7) == [2, 5])
        #expect(draft.landings(at: ceres, trips: 7) == [3, 6])
        #expect(draft.landings(at: titan, trips: 7) == nil)
        #expect(draft.finalPort(trips: 7) == mars && draft.finalPort(trips: 6) == ceres)
        let away = StandingRouteText.ending(draft, line: line(), catalog: catalog)
        #expect(away.contains("Each landing counts as one of 7 flights") && away.contains("Flight 7 ends at Mars, away from home"), "\(away)")
        #expect(draft.landings(at: vesta, trips: 1) == [], "Not reached in one flight")
        var single = line()
        single.trips = 1
        #expect(StandingRouteText.ending(draft, line: single, catalog: catalog).hasPrefix("The line flies 1 flight;"))

        draft.remove(vesta)
        #expect(draft.landings(at: mars, trips: 4) == [1, 3] && draft.finalPort(trips: 4) == ceres)
        var home = line()
        home.trips = 4
        #expect(StandingRouteText.ending(draft, line: home, catalog: catalog).contains("Flight 4 lands back at Ceres"))

        draft.choose(.open)
        #expect(draft.finalPort(trips: 7) == nil && draft.landings(at: ceres, trips: 7) == nil)
        #expect(StandingRouteText.ending(draft, line: line(), catalog: catalog).contains("can end at any port"))
        #expect(StandingRouteText.landings([2, 5, 8, 11]) == "Flights 2 · 5 · 8 …" && StandingRouteText.landings([3]) == "Flight 3")
        #expect(StandingRouteText.landsHere([2]) == "Flight 2 lands here" && StandingRouteText.landsHere([1, 3]) == "Flights 1 · 3 land here")

        // An out-of-range count is never enumerated past the engine's limit.
        draft.choose(.fixed)
        let many = draft.landings(at: mars, trips: Int.max) ?? []
        #expect(many.count == (StandingOrders.tripLimit + 1) / 2 && many.last ?? 0 <= StandingOrders.tripLimit)
        #expect(draft.landings(at: mars, trips: Int.min) == [] && draft.finalPort(trips: Int.min) == nil)

        var once = line()
        once.waitDays = 1
        #expect(StandingRouteText.sooner(once) == "It ends sooner if a port has no qualifying work for 1 day or cash reaches the target.")
        once.waitDays = 0
        once.stopAtCash = nil
        #expect(StandingRouteText.sooner(once) == "It ends sooner if a port has no qualifying work.")
    }

    // MARK: Port grid layout

    /// Columns stay between one and the number of tiles for any width,
    /// converted to an integer only once bounded.
    @Test func theGridCountsColumnsForAnyWidth() {
        let grid = TileGrid(minimum: 104, spacing: 8)
        #expect(grid.columns(600, tiles: 9).count == 5 && grid.columns(0, tiles: 9).count == 1)
        #expect(grid.columns(.greatestFiniteMagnitude, tiles: 9).count == 9)
        #expect(grid.columns(.infinity, tiles: 9).count == 9 && grid.columns(.nan, tiles: 9).count == 1)
        #expect(grid.columns(600, tiles: 0).count == 1)
        for proposed in [nil, CGFloat.infinity, -.infinity, .nan] as [CGFloat?] {
            #expect(grid.width(for: proposed) == grid.idealWidth)
        }
        #expect(grid.width(for: -5) == 0 && grid.width(for: 1e300) == 1e300)
    }

    /// The port grid's layout, holding nine badge tiles, measured by SwiftUI
    /// with every kind of proposal, including an infinite one: always a
    /// finite size.
    @Test func theGridMeasuresEveryProposal() {
        let measured = Measured()
        let proposals: [ProposedViewSize] = [.unspecified, .zero, .infinity, ProposedViewSize(width: .infinity, height: nil),
                                             ProposedViewSize(width: 1e300, height: nil), ProposedViewSize(width: 600, height: 430)]
        let layout = MeasureEach(proposals: proposals, measured: measured)
        let probe = layout {
            TileGrid(minimum: 104, spacing: 8) {
                ForEach(catalog.orderPorts, id: \.self) { port in
                    WorldBadge(port: port, catalog: catalog, size: 44).frame(maxWidth: .infinity, minHeight: 104)
                }
            }
        }
        let host = NSHostingView(rootView: probe.frame(width: 600, height: 430))
        host.frame = CGRect(x: 0, y: 0, width: 600, height: 430)
        host.layoutSubtreeIfNeeded()
        #expect(measured.sizes.count >= proposals.count, "\(measured.sizes)")
        for size in measured.sizes {
            #expect(size.width.isFinite && size.height.isFinite && size.width >= 0 && size.height >= 0, "\(size)")
        }
        // Nine 104-point tiles: 5 across at 600, 9 across at a huge width.
        #expect(measured.sizes.contains { $0.width == 600 && $0.height == 104 * 2 + 8 })
        #expect(measured.sizes.contains { $0.width == 1e300 && $0.height == 104 })
    }

    // MARK: On screen

    private func window(_ view: some View, size: CGSize) -> (NSWindow, NSHostingView<AnyView>) {
        let content = view.frame(width: size.width, height: size.height).foregroundStyle(PortPalette.ink)
            .tint(PortPalette.keyLight).background(PortPalette.instrument)
        let host = NSHostingView(rootView: AnyView(content.environment(\.colorScheme, .dark)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // No open or close animation: while the screen is locked each one stalls and strands a thread.
        window.animationBehavior = .none
        window.orderFrontRegardless()
        settle(host)
        return (window, host)
    }

    private func settle(_ host: NSView) {
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
    }

    /// The accessibility tree as an assistive client reads it.
    private func elements(_ host: NSView) -> [(String, NSObject)] {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        func read(_ object: NSObject, _ getter: String) -> Any? {
            object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
        }
        func walk(_ node: Any) -> [(String, NSObject)] {
            guard let object = node as? NSObject else { return [] }
            let own = (read(object, "accessibilityIdentifier") as? String).map { [($0, object)] } ?? []
            return own + ((read(object, "accessibilityChildren") as? [Any]) ?? []).flatMap(walk)
        }
        var found: [(String, NSObject)] = []
        for _ in 0..<20 where found.isEmpty {
            found = walk(host)
            if found.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        }
        return found
    }

    /// Each named element's screen frame, as an assistive client reads it.
    private func frames(_ host: NSView) -> [(String, CGRect)] {
        elements(host).compactMap { id, element in
            guard element.responds(to: NSSelectorFromString("accessibilityFrame")),
                  let frame = (element.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else { return nil }
            return (id, frame)
        }
    }

    /// Every route control lies within the window's width, and the two
    /// action keys within its height: nothing is clipped at either side.
    private func expectInside(_ host: NSView, _ window: NSWindow, _ label: String) {
        let content = window.convertToScreen(host.convert(host.bounds, to: nil))
        let named = frames(host).filter { $0.0.hasPrefix("standing.route.") && $0.0 != StandingRouteEditor.ID.editor }
        #expect(named.count > 20, "\(label): \(named.count) frames")
        for (id, frame) in named {
            #expect(frame.width > 0 && frame.minX >= content.minX - 1 && frame.maxX <= content.maxX + 1,
                    "\(id) at \(frame) leaves \(content) at \(label)")
        }
        for id in [StandingRouteEditor.ID.apply, StandingRouteEditor.ID.cancel] {
            let frame = named.first { $0.0 == id }?.1 ?? .zero
            #expect(content.insetBy(dx: -1, dy: -1).contains(frame) && frame.height >= 40, "\(id) at \(frame), \(label)")
        }
    }

    private func press(_ id: String, in host: NSView) throws {
        let element = try #require(elements(host).first { $0.0 == id }?.1, "No \(id)")
        let action = NSSelectorFromString("accessibilityPerformPress")
        try #require(element.responds(to: action), "\(id) cannot be pressed")
        _ = element.perform(action)
        settle(host)
    }

    private func editor(_ start: StandingOrders, narrow: Bool, outcome: Outcome) -> some View {
        StandingRouteEditor(line: start, catalog: catalog, narrow: narrow,
                            apply: { outcome.applied.append($0) }, cancel: { outcome.cancelled += 1 })
    }

    /// Every port and action has its own identifier at the desk's largest
    /// and smallest sizes, and the narrowest wide desk, inside the window.
    @Test(arguments: [(CGSize(width: 1_075, height: 710), false), (CGSize(width: 710, height: 560), false),
                      (CGSize(width: 600, height: 430), true)])
    func everyPortAndActionIsNamedOnce(_ size: CGSize, _ narrow: Bool) throws {
        let (window, host) = window(editor(line(circuit: [mars, vesta]), narrow: narrow, outcome: Outcome()), size: size)
        defer { window.close() }
        let ids = elements(host).map(\.0)
        let expected = [StandingRouteEditor.ID.cancel, StandingRouteEditor.ID.apply, StandingRouteEditor.ID.home,
                        StandingRouteEditor.ID.wrap, StandingRouteEditor.ID.reverse, StandingRouteEditor.ID.summary,
                        StandingRouteEditor.ID.routing(.open), StandingRouteEditor.ID.routing(.fixed)]
            + [mars, vesta].flatMap { [StandingRouteEditor.ID.stop($0), StandingRouteEditor.ID.up($0),
                                       StandingRouteEditor.ID.down($0), StandingRouteEditor.ID.remove($0)] }
            + catalog.orderPorts.map(StandingRouteEditor.ID.add)
        for id in expected { #expect(ids.contains(id), "Missing \(id) at \(size)") }
        let named = ids.filter { $0.hasPrefix("standing.route.") }
        #expect(Set(named).count == named.count, "Duplicate identifiers: \(named)")
        expectInside(host, window, "\(size)")
    }

    /// Orders takes the narrow desk at accessibility text sizes. The
    /// longest circuit, its stacked title and every key stay inside it.
    @Test(arguments: [DynamicTypeSize.large, .accessibility2])
    func theLongestCircuitFitsTheNarrowDesk(_ type: DynamicTypeSize) {
        let full = line(circuit: [mars, vesta, earth, venus, mercury])
        let view = editor(full, narrow: true, outcome: Outcome()).environment(\.dynamicTypeSize, type)
        let (window, host) = window(view, size: CGSize(width: 600, height: 430))
        defer { window.close() }
        #expect(elements(host).contains { $0.0 == StandingRouteEditor.ID.remove(mercury) })
        expectInside(host, window, "\(type)")
    }

    /// Edits stay inside the editor until Apply hands back one complete line.
    @Test func applyHandsBackTheEditedLineOnce() throws {
        let outcome = Outcome()
        let start = line(otherPort: mars)
        let (window, host) = window(editor(start, narrow: false, outcome: outcome), size: CGSize(width: 1_075, height: 710))
        defer { window.close() }
        try press(StandingRouteEditor.ID.add(vesta), in: host)
        try press(StandingRouteEditor.ID.add(earth), in: host)
        try press(StandingRouteEditor.ID.up(earth), in: host)
        try press(StandingRouteEditor.ID.add(ceres), in: host)
        #expect(outcome.applied.isEmpty && outcome.cancelled == 0, "Nothing leaves before Apply")
        try press(StandingRouteEditor.ID.apply, in: host)
        let result = try #require(outcome.applied.last)
        #expect(outcome.applied.count == 1 && outcome.cancelled == 0)
        #expect(result.circuitStops == [mars, earth, vesta] && result.otherPort == nil)
        #expect(try terms(result) == terms(start))
    }

    /// Back discards every edit and hands nothing back.
    @Test func cancelDiscardsTheEdits() throws {
        let outcome = Outcome()
        let (window, host) = window(editor(line(circuit: [mars, vesta]), narrow: true, outcome: outcome),
                                    size: CGSize(width: 600, height: 430))
        defer { window.close() }
        try press(StandingRouteEditor.ID.remove(vesta), in: host)
        try press(StandingRouteEditor.ID.routing(.open), in: host)
        try press(StandingRouteEditor.ID.cancel, in: host)
        #expect(outcome.cancelled == 1 && outcome.applied.isEmpty)
    }

    /// A fixed line with no ports cannot be applied from the screen.
    @Test func anEmptyFixedLineCannotBeApplied() throws {
        let outcome = Outcome()
        let (window, host) = window(editor(line(otherPort: mars), narrow: false, outcome: outcome),
                                    size: CGSize(width: 1_075, height: 710))
        defer { window.close() }
        try press(StandingRouteEditor.ID.remove(mars), in: host)
        #expect(elements(host).contains { $0.0 == StandingRouteEditor.ID.issue })
        try press(StandingRouteEditor.ID.apply, in: host)
        #expect(outcome.applied.isEmpty)
        try press(StandingRouteEditor.ID.routing(.open), in: host)
        try press(StandingRouteEditor.ID.apply, in: host)
        let open = try #require(outcome.applied.last)
        #expect(open.otherPort == nil && open.circuitStops == nil)
    }

    /// Writes the editor at both desk sizes to the test's temporary folder
    /// for a person to inspect, only when `ORBIT_ROUTE_SNAPSHOTS` is set.
    @Test func snapshotsForInspection() throws {
        guard ProcessInfo.processInfo.environment["ORBIT_ROUTE_SNAPSHOTS"] != nil else { return }
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
        let cases: [(String, StandingOrders, CGSize, Bool)] = [
            ("wide-circuit", line(circuit: [mars, vesta]), CGSize(width: 1_075, height: 710), false),
            ("wide-full", line(circuit: [mars, vesta, earth, venus, mercury]), CGSize(width: 1_075, height: 710), false),
            ("wide-open", line(), CGSize(width: 1_075, height: 710), false),
            ("narrow-pair", line(otherPort: titan), CGSize(width: 600, height: 430), true),
            ("narrow-full", line(circuit: [mars, vesta, earth, venus, mercury]), CGSize(width: 600, height: 430), true),
            ("wide-710-full", line(circuit: [mars, vesta, earth, venus, mercury]), CGSize(width: 710, height: 560), false),
        ]
        for (name, start, size, narrow) in cases {
            let (window, host) = window(editor(start, narrow: narrow, outcome: Outcome()), size: size)
            defer { window.close() }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let url = base.appendingPathComponent("route-\(name).png")
            try #require(rep.representation(using: .png, properties: [:])).write(to: url)
            print("ROUTE SNAPSHOT \(url.path)")
        }
        let large = editor(line(circuit: [mars, vesta, earth, venus, mercury]), narrow: true, outcome: Outcome())
            .environment(\.dynamicTypeSize, .accessibility2)
        let (window, host) = window(large, size: CGSize(width: 600, height: 430))
        defer { window.close() }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: base.appendingPathComponent("route-narrow-large.png"))
    }
}
