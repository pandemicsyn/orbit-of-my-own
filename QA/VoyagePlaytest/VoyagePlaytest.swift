// Opt-in native playtest harness. Not part of any build target in the repository:
// QA/VoyagePlaytest/run.sh copies a source tree to a temporary folder, adds this
// file to SpaceTraderTests there and runs only this suite with SILENT_PREVIEW.
//
// It hosts the real ContentView in an NSHostingView inside a window ordered behind
// other windows, against an isolated temporary GameStore (seed 31, ownName Pipit,
// licensed at Ceres, fixed wall clock, no running game clock). Actions are read from
// a plaintext script (see README.md) and drive the UI with in-process accessibility
// presses and synthesized AppKit events. No OS automation permission is required.

#if SILENT_PREVIEW
import AppKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private struct PlaytestClock: UnixWallClock {
    // 2027-01-15T00:00:00Z. Fixed so quotes and checkpoints are repeatable.
    func nowUnixSeconds() -> Int64 { 1_800_000_000 }
}

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ORBIT_PLAYTEST_SCRIPT"] != nil))
struct VoyagePlaytest {
    @Test(.timeLimit(.minutes(10))) func runScript() async throws {
        let env = ProcessInfo.processInfo.environment
        let bundle = Bundle.main.bundleIdentifier ?? ""
        // Never run inside the player's app identity or sandbox.
        try #require(bundle.hasPrefix("dev.orb."), "Run through QA/VoyagePlaytest/run.sh (isolated bundle id), got \(bundle)")
        let encoded = try #require(env["ORBIT_PLAYTEST_SCRIPT"])
        let data = try #require(Data(base64Encoded: encoded), "ORBIT_PLAYTEST_SCRIPT must be base64")
        let script = try #require(String(data: data, encoding: .utf8))
        let runID = env["ORBIT_PLAYTEST_RUN"].map { $0.filter { $0.isLetter || $0.isNumber || $0 == "-" } }
        let session = try PlaytestSession(runID: runID?.isEmpty == false ? runID! : UUID().uuidString)
        defer { session.finish() }
        await session.run(script)
        for failure in session.failures { Issue.record(Comment(rawValue: failure)) }
    }
}

@MainActor
private final class PlaytestSession {
    let output: URL
    let store: GameStore
    let window: NSWindow
    let host: NSHostingView<AnyView>
    private let defaultsSuite: String
    private let workspace: URL
    private var log = ""
    private(set) var failures: [String] = []
    private var step = 0
    private var snapCount = 0
    private var settle: Double = 0.4
    private var timeout: Double = 10

    init(runID: String) throws {
        let fm = FileManager.default
        output = fm.temporaryDirectory.appendingPathComponent("OrbitVoyagePlaytest/\(runID)", isDirectory: true)
        workspace = fm.temporaryDirectory.appendingPathComponent("OrbitVoyagePlaytest-data/\(runID)", isDirectory: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)

        // Isolated hint storage. Removed in finish().
        defaultsSuite = "OrbitVoyagePlaytest.\(runID)"
        let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let repository = JSONSaveRepository(fileURL: workspace.appendingPathComponent("captain.json"))
        store = GameStore(scenario: scenario, repository: repository, clock: PlaytestClock(),
                          guide: PortGuide(defaults: defaults), gameSecondsPerRealSecond: 0)
        guard var draft = store.catalog.registry?.draft() else { throw PlaytestError("No captain registry") }
        draft.origin = .ownName
        guard store.send(.signLicense(draft)).wasAccepted else { throw PlaytestError("License was refused") }

        // SwiftUI only builds its accessibility tree for an assistive client. Ask
        // for it in-process before the first render; no system permission is involved.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        host = NSHostingView(rootView: AnyView(ContentView(store: store)))
        window = PlaytestWindow(contentRect: NSRect(x: 0, y: 0, width: 1_140, height: 780),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "Orbit voyage playtest"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        if let screen = NSScreen.main?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: screen.minX + 20, y: screen.maxY - 20))
        }
        // Stay behind everything and leave the user's active app alone. The host
        // app's own launch window is also sent to the back.
        for other in NSApp.windows where other !== window && other.isVisible { other.orderBack(nil) }
        window.orderBack(nil)
        window.makeKey()
        NSApp.deactivate()
        note("output \(output.path)")
        note("licensed ownName captain · seed 31 · \(stateSummary())")
        print("ORBIT_PLAYTEST_OUTPUT \(output.path)")
    }

    func finish() {
        try? log.write(to: output.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
        window.orderOut(nil)
        window.contentView = nil
        UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
        try? FileManager.default.removeItem(at: workspace)
    }

    // MARK: Script

    func run(_ script: String) async {
        await pause(1.0)
        for raw in script.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            step += 1
            let ok: Bool
            do { ok = try await perform(line) } catch { fail("\(line): \(error)"); ok = false }
            if !ok {
                await snapshot("failure-step\(step)")
                note("stopped at step \(step)")
                return
            }
        }
        note("script complete, \(step) steps")
    }

    private func perform(_ line: String) async throws -> Bool {
        let (verb, rest) = split(line)
        note("[\(step)] \(line)")
        switch verb.lowercased() {
        case "size":
            let parts = rest.lowercased().split(separator: "x").compactMap { Double($0) }
            guard parts.count == 2, parts.allSatisfy({ (400...4_000).contains($0) }) else {
                return fail("size needs WIDTHxHEIGHT between 400 and 4000")
            }
            window.setContentSize(NSSize(width: parts[0], height: parts[1]))
            await pause(settle + 0.4)
        case "wait":
            await pause(try seconds(rest))
        case "settle":
            settle = try seconds(rest)
        case "timeout":
            timeout = try seconds(rest)
        case "press":
            let found = try find(rest, controlsFirst: true)
            guard found.enabled else { return fail("\(found.describe) is disabled or covered") }
            var pressed = found.node.accessibilityPerformPress?() ?? false
            if !pressed, found.frame.width > 0 { click(at: found.center); pressed = true; note("  press fell back to a click") }
            note("  pressed \(found.describe)")
            await pause(settle)
            return pressed || fail("could not press \(rest)")
        case "tap":
            let found = try find(rest, controlsFirst: true)
            guard found.enabled else { return fail("\(found.describe) is disabled or covered") }
            click(at: found.center)
            note("  clicked centre of \(found.describe)")
            await pause(settle)
        case "click":
            try clickRelative(rest)
            await pause(settle)
        case "waitfor":
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if (try? find(rest)) != nil { note("  found"); return true }
                await pause(0.15)
            }
            return fail("timed out after \(timeout)s waiting for \(rest)")
        case "expect":
            if (try? find(rest)) == nil { _ = fail("expected \(rest)") }
        case "absent":
            if let found = try? find(rest) { _ = fail("expected no \(rest), found \(found.describe)") }
        case "scroll":
            try scroll(rest)
            await pause(settle)
        case "increment", "decrement":
            let (count, query) = leadingCount(rest)
            let found = try find(query)
            for _ in 0..<count {
                _ = verb.lowercased() == "increment" ? found.node.accessibilityPerformIncrement?()
                    : found.node.accessibilityPerformDecrement?()
                await pause(0.05)
            }
            note("  \(verb) x\(count) \(found.describe)")
            await pause(settle)
        case "key":
            try key(rest)
            await pause(settle)
        case "escape":
            try key("escape")
            await pause(settle)
        case "back":
            let keys = elements().filter { $0.enabled && $0.role.hasSuffix("Button") }
            guard let found = keys.first(where: { $0.label.hasPrefix("Back to ") })
                    ?? keys.first(where: { $0.label.hasPrefix("Close ") })
            else { return fail("no enabled Back or Close key visible") }
            let pressed = found.node.accessibilityPerformPress?() ?? false
            note("  pressed \(found.describe)")
            await pause(settle)
            return pressed || fail("could not press \(found.describe)")
        case "type":
            for character in rest { send(keyCode: 0, characters: String(character), modifiers: []) }
            await pause(settle)
        case "snap", "snapshot":
            await snapshot(rest.isEmpty ? "snap" : rest)
        case "controls", "dump":
            note(controlList(filter: rest.isEmpty ? nil : rest))
        case "state":
            note(stateSummary())
        case "guide":
            store.guide.setEnabled(rest.lowercased() != "off")
            await pause(settle)
        case "advance":
            // Not a UI action: moves the simulation clock as a long wait would.
            let target: GameTime
            if rest == "arrival" {
                guard let arrival = store.state.bookedArrival else { return fail("no booked arrival") }
                target = arrival
            } else {
                guard let days = Int(rest), (1...3_650).contains(days) else { return fail("advance needs whole DAYS or 'arrival'") }
                target = store.state.currentTime.addingDays(days)
            }
            let result = store.send(.advanceTime(to: target))
            note("  advance to day \(target.elapsedSeconds / 86_400) accepted=\(result.wasAccepted)")
            await pause(settle)
            return result.wasAccepted || fail("advance refused")
        default:
            return fail("unknown action '\(verb)'")
        }
        return true
    }

    // MARK: Accessibility

    struct Element {
        let node: AXNode
        let role: String
        let identifier: String
        let label: String
        let value: String
        let frame: CGRect // window content coordinates, top-left origin
        let enabled: Bool
        let selected: Bool
        let range: String
        var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
        var text: String { [label, value].filter { !$0.isEmpty }.joined(separator: " | ") }
        var describe: String {
            let id = identifier.isEmpty ? "" : " #\(identifier)"
            let r = "[\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))]"
            return "\(role)\(id) \"\(text)\" \(r)\(enabled ? "" : " disabled")\(selected ? " selected" : "")\(range)"
        }
    }

    func elements() -> [Element] {
        var result: [Element] = []
        var seen = Set<ObjectIdentifier>()
        let bounds = CGRect(origin: .zero, size: host.bounds.size)
        func visit(_ any: Any, depth: Int) {
            guard depth < 80, let object = any as? NSObject,
                  object.responds(to: Selector(("accessibilityFrame"))) else { return }
            guard seen.insert(ObjectIdentifier(object)).inserted else { return }
            let node = axNode(object)
            if node.isAccessibilityHidden?() == true { return }
            let frame = toWindow(node.accessibilityFrame?() ?? .zero)
            let role = text(node.accessibilityRole?()).replacingOccurrences(of: "AX", with: "")
            let label = [text(node.accessibilityLabel?()), text(node.accessibilityTitle?())]
                .first { !$0.isEmpty } ?? ""
            let value = text(node.accessibilityValue?())
            let identifier = text(node.accessibilityIdentifier?())
            let visible = frame.width > 0 && frame.height > 0 && frame.intersects(bounds)
            let decorative = (role == "Image" || role == "Unknown") && identifier.isEmpty
            if visible && !decorative && !(label.isEmpty && value.isEmpty && identifier.isEmpty) {
                var range = ""
                if let low = node.accessibilityMinValue?(), let high = node.accessibilityMaxValue?() {
                    range = " range \(low)...\(high)"
                }
                result.append(Element(node: node, role: role, identifier: identifier, label: label,
                                      value: value == label ? "" : value, frame: frame,
                                      enabled: node.isAccessibilityEnabled?() ?? true,
                                      selected: node.isAccessibilitySelected?() ?? false, range: range))
            }
            for child in node.accessibilityChildren?() ?? [] { visit(child, depth: depth + 1) }
        }
        visit(host, depth: 0)
        // SwiftUI sheets, alerts and confirmation dialogs live in an attached sheet window.
        if let sheet = window.attachedSheet?.contentView { visit(sheet, depth: 0) }
        return result
    }

    /// Query forms: `#identifier`, `#identifier-prefix*`, `label=Exact`, `label^=Prefix`, `role=Button Text`,
    /// or plain text (identifier, then exact label, then case-insensitive contains).
    /// A trailing ` @N` picks the Nth match in reading order.
    func find(_ raw: String, controlsFirst: Bool = false) throws -> Element {
        var query = raw.trimmingCharacters(in: .whitespaces)
        var index = 1
        if let at = query.range(of: " @", options: .backwards), let n = Int(query[at.upperBound...]) {
            index = n
            query = String(query[..<at.lowerBound])
        }
        var all = elements()
        var role: String?
        if query.hasPrefix("role=") {
            let body = query.dropFirst(5)
            let words = body.split(separator: " ", maxSplits: 1)
            role = words.first.map(String.init)
            query = words.count > 1 ? String(words[1]) : ""
            all = all.filter { $0.role.caseInsensitiveCompare(role!) == .orderedSame }
        }
        var matches: [Element]
        if query.hasPrefix("#") {
            let id = String(query.dropFirst())
            matches = id.hasSuffix("*") ? all.filter { $0.identifier.hasPrefix(String(id.dropLast())) }
                : all.filter { $0.identifier == id }
        } else if query.hasPrefix("label=") {
            let text = String(query.dropFirst(6))
            matches = all.filter { $0.label.caseInsensitiveCompare(text) == .orderedSame }
        } else if query.hasPrefix("label^=") {
            let text = String(query.dropFirst(7)).lowercased()
            matches = all.filter { $0.label.lowercased().hasPrefix(text) }
        } else if query.isEmpty {
            matches = all
        } else {
            let lower = query.lowercased()
            let byID = all.filter { $0.identifier == query }
            let exact = all.filter { $0.label.lowercased() == lower }
            let contains = all.filter { $0.text.lowercased().contains(lower) }
            matches = !byID.isEmpty ? byID : !exact.isEmpty ? exact : contains
        }
        if controlsFirst {
            let controls = matches.filter { $0.role.hasSuffix("Button") || $0.role == "CheckBox" || $0.role == "Cell" }
            if !controls.isEmpty { matches = controls }
        }
        // Covered screens stay in the tree as disabled elements. Prefer live ones.
        let live = matches.filter(\.enabled)
        let ordered = (live.isEmpty ? matches : live)
            .sorted { ($0.frame.minY.rounded(), $0.frame.minX) < ($1.frame.minY.rounded(), $1.frame.minX) }
        guard index >= 1, index <= ordered.count else {
            throw PlaytestError("no visible element for '\(raw)' (\(ordered.count) matches)")
        }
        return ordered[index - 1]
    }

    private func toWindow(_ screen: CGRect) -> CGRect {
        let inWindow = window.convertFromScreen(screen)
        let inHost = host.convert(inWindow, from: nil)
        return host.isFlipped ? inHost : CGRect(x: inHost.minX, y: host.bounds.height - inHost.maxY,
                                                width: inHost.width, height: inHost.height)
    }

    // MARK: Events

    private func windowPoint(_ topLeft: CGPoint) -> NSPoint {
        let local = host.isFlipped ? topLeft : CGPoint(x: topLeft.x, y: host.bounds.height - topLeft.y)
        return host.convert(local, to: nil)
    }

    func click(at topLeft: CGPoint) {
        let point = windowPoint(topLeft)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { continue }
            window.sendEvent(event)
        }
    }

    /// `click X Y` with fractions of the window (0...1) or points when > 1,
    /// optionally `in QUERY` for fractions of an element's frame.
    private func clickRelative(_ rest: String) throws {
        let parts = rest.components(separatedBy: " in ")
        let numbers = parts[0].split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 2 else { throw PlaytestError("click needs X Y") }
        let area = parts.count > 1 ? try find(parts.dropFirst().joined(separator: " in ")).frame
            : CGRect(origin: .zero, size: host.bounds.size)
        func axis(_ v: Double, _ origin: CGFloat, _ length: CGFloat) -> CGFloat {
            v <= 1 ? origin + CGFloat(v) * length : origin + CGFloat(v)
        }
        let point = CGPoint(x: axis(numbers[0], area.minX, area.width), y: axis(numbers[1], area.minY, area.height))
        click(at: point)
        note("  clicked \(Int(point.x)),\(Int(point.y))")
    }

    /// `scroll DY [at X Y | in QUERY]`. Positive DY moves content up (reveals lower rows).
    private func scroll(_ rest: String) throws {
        let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
        guard let dy = parts.first.flatMap(Double.init), dy.isFinite, abs(dy) <= 100_000 else {
            throw PlaytestError("scroll needs DY")
        }
        var target = CGPoint(x: host.bounds.width / 2, y: host.bounds.height / 2)
        if parts.count > 1 {
            let tail = parts[1]
            if tail.hasPrefix("in ") { target = try find(String(tail.dropFirst(3))).center }
            else if tail.hasPrefix("at ") {
                let n = tail.dropFirst(3).split(separator: " ").compactMap { Double($0) }
                guard n.count == 2, n.allSatisfy(\.isFinite) else { throw PlaytestError("scroll at needs X Y") }
                target = CGPoint(x: n[0] <= 1 ? n[0] * host.bounds.width : n[0],
                                 y: n[1] <= 1 ? n[1] * host.bounds.height : n[1])
            } else { throw PlaytestError("scroll takes 'at X Y' or 'in QUERY'") }
        }
        let point = windowPoint(target)
        var scrollViews: [NSScrollView] = []
        func collect(_ view: NSView) {
            if let s = view as? NSScrollView { scrollViews.append(s) }
            view.subviews.forEach(collect)
        }
        collect(host)
        let containing = scrollViews.filter { sv in
            !sv.isHiddenOrHasHiddenAncestor && sv.convert(sv.bounds, to: nil).contains(point)
                && (sv.documentView?.frame.height ?? 0) > sv.contentView.bounds.height + 1
        }.sorted { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
        if let sv = containing.first, let document = sv.documentView {
            let clip = sv.contentView
            var origin = clip.bounds.origin
            let maxY = max(0, document.frame.height - clip.bounds.height)
            origin.y = document.isFlipped ? min(maxY, max(0, origin.y + dy)) : min(maxY, max(0, origin.y - dy))
            let before = clip.bounds.origin.y
            clip.scroll(to: origin)
            sv.reflectScrolledClipView(clip)
            note("  scrolled \(type(of: sv)) to y=\(Int(origin.y)) of \(Int(maxY))")
            if dy != 0, clip.bounds.origin.y == before { throw PlaytestError("scroll view is already at its limit") }
            return
        }
        // Fallback: a synthesized wheel event at the point.
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                               wheel1: Int32(-dy), wheel2: 0, wheel3: 0) else { throw PlaytestError("no scroll event") }
        let screen = window.convertPoint(toScreen: point)
        let height = NSScreen.screens.first?.frame.height ?? 0
        cg.location = CGPoint(x: screen.x, y: height - screen.y)
        guard let event = NSEvent(cgEvent: cg) else { throw PlaytestError("no scroll event") }
        window.sendEvent(event)
        note("  no scroll view at point; sent wheel event (\(scrollViews.count) scroll views in tree)")
    }

    private func key(_ spec: String) throws {
        let parts = spec.lowercased().split(separator: "+").map(String.init)
        guard let name = parts.last else { throw PlaytestError("key needs a name") }
        var flags: NSEvent.ModifierFlags = []
        for modifier in parts.dropLast() {
            switch modifier {
            case "cmd", "command": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "opt", "option", "alt": flags.insert(.option)
            case "ctrl", "control": flags.insert(.control)
            default: throw PlaytestError("unknown modifier \(modifier)")
            }
        }
        let named: [String: (UInt16, String)] = [
            "escape": (53, "\u{1b}"), "esc": (53, "\u{1b}"), "return": (36, "\r"), "enter": (36, "\r"),
            "tab": (48, "\t"), "space": (49, " "), "delete": (51, "\u{7f}"),
            "left": (123, "\u{f702}"), "right": (124, "\u{f703}"), "down": (125, "\u{f701}"), "up": (126, "\u{f700}"),
        ]
        guard let entry = named[name] ?? (name.count == 1 ? (UInt16(0), name) : nil) else {
            throw PlaytestError("unknown key '\(name)'")
        }
        let (code, characters) = entry
        send(keyCode: code, characters: characters, modifiers: flags)
    }

    private func send(keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) {
        let shifted = modifiers.contains(.shift) ? characters.uppercased() : characters
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               characters: shifted, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: keyCode) else { continue }
            let target = window.attachedSheet ?? window
            if type == .keyDown, target.performKeyEquivalent(with: event) {
                note("  key equivalent handled")
                return
            }
            target.sendEvent(event)
        }
    }

    // MARK: Evidence

    func snapshot(_ name: String) async {
        snapCount += 1
        let base = String(format: "%02d-", snapCount) + name.replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: output.appendingPathComponent(base + ".png"))
        }
        if let sheet = window.attachedSheet?.contentView,
           let rep = sheet.bitmapImageRepForCachingDisplay(in: sheet.bounds) {
            sheet.cacheDisplay(in: sheet.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: output.appendingPathComponent(base + ".sheet.png"))
        }
        let size = "window \(Int(host.bounds.width))x\(Int(host.bounds.height))"
        try? (size + "\n" + controlList(filter: nil))
            .write(to: output.appendingPathComponent(base + ".controls.txt"), atomically: true, encoding: .utf8)
        try? stateJSON().write(to: output.appendingPathComponent(base + ".state.json"))
        note("  snapshot \(base) · \(stateSummary())")
    }

    func controlList(filter: String?) -> String {
        elements()
            .sorted { ($0.frame.minY.rounded(), $0.frame.minX) < ($1.frame.minY.rounded(), $1.frame.minX) }
            .map(\.describe)
            .filter { filter == nil || $0.lowercased().contains(filter!.lowercased()) }
            .joined(separator: "\n")
    }

    func stateSummary() -> String {
        let state = store.state
        let day = Double(state.currentTime.elapsedSeconds) / 86_400
        let ship = state.player.activeShip.flatMap { state.player.ownedShips[$0] }
        let cargo = (ship?.cargo ?? [:]).sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.key.rawValue.replacingOccurrences(of: "commodity.", with: ""))=\($0.value)" }
            .joined(separator: ",")
        var parts = [String(format: "day %.2f", day), "cr \(state.player.credits)",
                     "at \(state.player.currentStation?.rawValue ?? "-")",
                     "ship \(ship?.hull.rawValue ?? "-") fuel \(ship?.fuel ?? 0)", "cargo [\(cargo)]"]
        if let journey = state.activeJourney {
            parts.append("flight \(journey.origin.rawValue)->\(journey.destination.rawValue) arrives day "
                         + String(format: "%.2f", Double(journey.arrivesAt.elapsedSeconds) / 86_400)
                         + (journey.manifest.contract.map { " job \($0.lane.name)" } ?? "")
                         + " pax \(journey.manifest.passengerCount)")
        }
        if state.passage != nil { parts.append("passage booked") }
        if state.orders.active != nil { parts.append("orders active") }
        if state.isPaused { parts.append("paused") }
        return parts.joined(separator: " · ")
    }

    /// The parts of the save that describe the voyage. Raw keys, so this keeps
    /// compiling as fields change; markets are left out for size.
    func stateJSON() -> Data {
        let keep: Set<String> = ["currentTime", "player", "activeJourney", "passage", "savedOrders", "board", "tender", "captain"]
        guard let full = try? JSONEncoder().encode(store.state),
              let object = try? JSONSerialization.jsonObject(with: full) as? [String: Any] else { return Data() }
        let trimmed = object.filter { keep.contains($0.key) }
        return (try? JSONSerialization.data(withJSONObject: trimmed, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    // MARK: Helpers

    private func split(_ line: String) -> (String, String) {
        guard let space = line.firstIndex(of: " ") else { return (line, "") }
        return (String(line[..<space]), line[space...].trimmingCharacters(in: .whitespaces))
    }

    private func leadingCount(_ rest: String) -> (Int, String) {
        let (head, tail) = split(rest)
        if let n = Int(head), !tail.isEmpty { return (n, tail) }
        return (1, rest)
    }

    private func seconds(_ text: String) throws -> Double {
        guard let value = Double(text), value.isFinite, (0...600).contains(value) else {
            throw PlaytestError("expected seconds between 0 and 600, got '\(text)'")
        }
        return value
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(for: .milliseconds(Int(seconds * 1_000)))
    }

    private func note(_ text: String) {
        log += text + "\n"
        print("[playtest] " + text.replacingOccurrences(of: "\n", with: "\n[playtest] "))
    }

    @discardableResult
    private func fail(_ text: String) -> Bool {
        failures.append("step \(step): \(text)")
        note("  FAIL " + text)
        return false
    }
}

/// SwiftUI's accessibility nodes answer the NSAccessibility selectors without
/// declaring NSAccessibilityProtocol, so a Swift cast misses them. Message the
/// same selectors through an @objc view of the object instead.
@objc private protocol AXNodeMethods {
    @objc optional func accessibilityRole() -> Any?
    @objc optional func accessibilityLabel() -> Any?
    @objc optional func accessibilityTitle() -> Any?
    @objc optional func accessibilityValue() -> Any?
    @objc optional func accessibilityIdentifier() -> Any?
    @objc optional func accessibilityFrame() -> NSRect
    @objc optional func accessibilityChildren() -> [Any]?
    @objc optional func accessibilityMinValue() -> Any?
    @objc optional func accessibilityMaxValue() -> Any?
    @objc optional func isAccessibilityEnabled() -> Bool
    @objc optional func isAccessibilitySelected() -> Bool
    @objc optional func isAccessibilityHidden() -> Bool
    @objc optional func accessibilityPerformPress() -> Bool
    @objc optional func accessibilityPerformIncrement() -> Bool
    @objc optional func accessibilityPerformDecrement() -> Bool
}

private typealias AXNode = AXNodeMethods

/// Labels and values arrive as String, NSAttributedString, NSNumber or nil.
private func text(_ value: Any?) -> String {
    switch value {
    case nil: ""
    case let string as String: string
    case let attributed as NSAttributedString: attributed.string
    case let some?: "\(some)"
    }
}

private func axNode(_ object: NSObject) -> AXNode { unsafeBitCast(object, to: AXNode.self) }

/// The host app stays inactive, so the window can never really become key and
/// AppKit would treat each synthesized click as a first, activating click. Report
/// key status in-process only; the system's keyboard focus is unaffected.
private final class PlaytestWindow: NSWindow {
    override var isKeyWindow: Bool { true }
}

private struct PlaytestError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
#endif
