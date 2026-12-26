import AppKit
import Foundation
import GameContent
import GameCore
import SwiftUI
import Testing
@testable import SpaceTrader

/// The flight instrument controls keep the bounds, keyboard steps and
/// layout of the system controls they replace.
@MainActor
struct ConsoleControlTests {
    private enum Long: String, CaseIterable { case first = "Next efficient window", second = "Latest for job", third = "In 30 days" }

    /// The size a view takes when offered `width`. A child that cannot
    /// shrink reports more than it was offered.
    private func measure(_ view: some View, width: CGFloat, height: CGFloat = 10_000) -> CGSize {
        NSHostingController(rootView: view.environment(\.colorScheme, .dark)).sizeThatFits(in: CGSize(width: width, height: height))
    }

    @Test func stepsClampToBoundsLikeTheSystemStepper() {
        #expect(ConsoleStepper.stepped(0, by: 25, in: 0...10_000_000) == 25)
        #expect(ConsoleStepper.stepped(10, by: -25, in: 0...10_000_000) == 0)
        #expect(ConsoleStepper.stepped(9_999_990, by: 25, in: 0...10_000_000) == 10_000_000)
        #expect(ConsoleStepper.stepped(-10_000_000, by: -10, in: -10_000_000...10_000_000) == -10_000_000)
        #expect(ConsoleStepper.stepped(5, by: 1, in: 1...5) == 5)
        // A value pushed outside the range by the model returns inside it.
        #expect(ConsoleStepper.stepped(12, by: -1, in: 1...5) == 5)
        #expect(ConsoleStepper.stepped(.max - 1, by: 10, in: 0...Int.max) == .max)
        #expect(ConsoleStepper.stepped(.min + 1, by: -10, in: Int.min...0) == .min)
    }

    @Test func arrowKeysMoveOneSegmentAndHoldAtTheEnds() {
        let speeds = GameClockSpeed.allCases
        #expect(Selector<GameClockSpeed>.neighbour(of: .x1, in: speeds, offset: 1) == .x4)
        #expect(Selector<GameClockSpeed>.neighbour(of: .x4, in: speeds, offset: -1) == .x1)
        #expect(Selector<GameClockSpeed>.neighbour(of: .x1, in: speeds, offset: -1) == nil)
        #expect(Selector<GameClockSpeed>.neighbour(of: .x100, in: speeds, offset: 1) == nil)
        #expect(Selector<GameClockSpeed>.neighbour(of: .x10, in: [.x1, .x4], offset: 1) == .x1)
    }

    /// Given a tall panel, each control keeps its own compact height.
    @Test func controlsDoNotStretchIntoTallSpace() {
        func height(_ view: some View) -> CGFloat { measure(view, width: 400, height: 1_000).height }
        #expect(height(Selector("Chapter", choices: Long.allCases, selection: .constant(Long.second)) { $0.rawValue }) < 100)
        #expect(height(Toggle("Hints", isOn: .constant(true)).toggleStyle(.console)) < 60)
        #expect(height(ConsoleStepper("Fuel reserve", value: .constant(3), in: 0...10)) < 60)
        #expect(height(ConsoleMenu("Within", selection: .constant(10), choices: [10, 25]) { "\($0) game years" }) < 60)
    }

    /// Long labels wrap or stack rather than widening a narrow column.
    @Test(arguments: [CGFloat(180), 320, 720])
    func controlsFitNarrowAndWideColumns(_ width: CGFloat) {
        let controls: [(String, AnyView)] = [
            ("long switch", AnyView(Toggle("Pause when the savings target and working cash are both covered", isOn: .constant(true))
                .toggleStyle(.console))),
            ("disabled switch", AnyView(Toggle("Hints", isOn: .constant(false)).toggleStyle(.console).disabled(true))),
            ("long segments", AnyView(Selector("Leave", choices: Long.allCases, selection: .constant(Long.second)) { $0.rawValue })),
            ("speed", AnyView(Selector("Speed", choices: GameClockSpeed.allCases, selection: .constant(.x10)) { $0.label })),
            ("long stepper", AnyView(ConsoleStepper("Only sell for at least this much at the next port", detail: "Quoted 1,250 cr now",
                                                    value: .constant(1_250), in: 0...10_000_000, step: 50) { $0.credits })),
            ("stepper", AnyView(ConsoleStepper("Fuel reserve", value: .constant(0), in: 0...10_000))),
            ("menu picker", AnyView(ConsoleMenu("Within", selection: .constant(25), choices: [10, 25, 50, 100], showsTitle: true) {
                "\($0) game years" })),
            ("menu", AnyView(ConsoleMenu("Insert a stop", value: "Insert a stop before Mars Arcadia Exchange", icon: "plus") {
                Button("Vesta") {} })),
        ]
        // The probe reports a row that cannot shrink.
        #expect(measure(Text(String(repeating: "W", count: 60)).fixedSize(), width: width).width > width)
        for (name, control) in controls {
            let size = measure(control, width: width)
            #expect(size.width <= width + 1, "\(name) at \(width): \(size)")
            #expect(size.height < 200, "\(name) at \(width): \(size)")
        }
    }

    /// The adopted rows fit their narrowest panels: the guide's three
    /// switches, the license footer switch and time compression in flight.
    @Test func adoptedRowsFitTheirNarrowestPanels() {
        let guide = HStack(spacing: 10) {
            Toggle("Hints", isOn: .constant(true))
            Toggle("Narrator", isOn: .constant(true)).disabled(true)
            Toggle("Subtitles", isOn: .constant(false))
        }
        .toggleStyle(.console).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.76)
        #expect(measure(guide, width: 380).width <= 381, "\(measure(guide, width: 380))")
        let license = Toggle("Guided first voyage", isOn: .constant(true)).toggleStyle(.console)
            .font(.callout.weight(.semibold)).fixedSize()
        #expect(measure(license, width: 260).width <= 261)
        let store = GameStore(scenario: GameContent.newCareer, repository: nil, clock: SystemUnixWallClock(),
                              gameSecondsPerRealSecond: 0)
        for width in [CGFloat(240), 360] {
            #expect(measure(TravelSpeed(store: store), width: width).width <= width + 1)
        }
    }

    /// The guided start, flight guide and sound mix lay out at the smallest
    /// supported window, a laptop and a 4K desk without changing state.
    @Test(arguments: [CGSize(width: 600, height: 540), CGSize(width: 1_140, height: 780), CGSize(width: 3_840, height: 2_160)])
    func adoptedPanelsOpenAtSmallAndLargeWindows(_ size: CGSize) throws {
        let store = GameStore(scenario: GameContent.newCareer, repository: nil, clock: SystemUnixWallClock(),
                              gameSecondsPerRealSecond: 0)
        let registry = try #require(store.catalog.registry)
        let suite = "ConsoleControlTests.\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = try #require(UserDefaults(suiteName: suite))
        let sound = GameSound(output: SoundLog(), defaults: defaults)
        let guideOn = store.guide.enabled
        let state = store.state
        for panel in [AnyView(CaptainRegistry(store: store, registry: registry, captains: nil, openCaptains: {})),
                      AnyView(GuidePanel(store: store, close: {})),
                      AnyView(SoundPanel(sound: sound, window: UUID(), close: {}))] {
            // A window delivers onAppear and onDisappear.
            let host = NSHostingView(rootView: panel.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            host.display()
            window.contentView = nil
        }
        #expect(sound.settings == SoundSettings.load(defaults), "Opening the mix leaves the saved levels alone")
        #expect(store.guide.enabled == guideOn && store.state == state)
    }

    /// On a laptop the paperwork scrolls between a fixed header and footer,
    /// so the Sign key is in view without scrolling and the draft is untouched.
    /// Runs inside the assistive test, which turns on the accessibility tree.
    private func checkLicenseSignKeyStaysInView(_ size: CGSize, returning: Bool = false) throws {
        // A returning captain shows the Back key. Its library writes only
        // to a temporary folder and a throwaway preference domain.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("license-\(UUID().uuidString)")
        let suite = "ConsoleControlTests.license.\(UUID())"
        defer {
            try? FileManager.default.removeItem(at: folder)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        var library: CaptainLibrary?
        let store: GameStore
        if returning {
            let captains = CaptainLibrary(directory: folder, defaults: UserDefaults(suiteName: suite))
            let first = try #require(captains.store.catalog.registry?.draft())
            try #require(captains.store.send(.signLicense(first)).wasAccepted)
            try captains.newCaptain()
            try #require(captains.returnTo != nil)
            library = captains
            store = captains.store
        } else {
            store = GameStore(scenario: GameContent.newCareer, repository: nil, clock: SystemUnixWallClock(),
                              gameSecondsPerRealSecond: 0)
        }
        let registry = try #require(store.catalog.registry)
        let state = store.state
        let view = CaptainRegistry(store: store, registry: registry, captains: library, openCaptains: {})
            .frame(width: size.width, height: size.height).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        // Let the measured paperwork and chrome heights land, then lay out
        // again, so the frames below are the settled layout, not the first pass.
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            host.display()
            pause()
        }
        if ProcessInfo.processInfo.environment["CONSOLE_CONTROLS_SNAPSHOTS"] != nil,
           let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            let folder = FileManager.default.temporaryDirectory.appending(path: "ConsoleControlSnapshots", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = "license-settled-\(Int(size.width))x\(Int(size.height))\(returning ? "-returning" : "").png"
            try rep.representation(using: .png, properties: [:])?.write(to: folder.appending(path: name))
        }
        let bounds = window.frame
        let pinned = ["license.sign", "license.wallet", "license.randomize"] + (returning ? ["license.cancel"] : [])
        for id in pinned {
            let element = try #require(element(id, in: host), "\(id) is on the plate")
            let frame = try #require(read(element, "accessibilityFrame") as? NSRect)
            #expect(!frame.isEmpty && bounds.contains(frame), "\(id) is in view at \(size): \(frame) in \(bounds)")
        }
        let papers = try #require(element("license.paperwork", in: host))
        let scroll = try #require(read(papers, "accessibilityFrame") as? NSRect)
        #expect(scroll.height >= 160 && scroll.height < bounds.height && bounds.contains(scroll),
                "The paperwork scrolls inside the window at \(size): \(scroll)")
        // A tall desktop keeps the full-size featured portrait.
        if size.height >= 1_000 {
            let photo = try #require(element("license.photo", in: host))
            let frame = try #require(read(photo, "accessibilityFrame") as? NSRect)
            #expect(frame.width >= 300, "The featured portrait is full size at \(size): \(frame)")
        }
        for id in ["license.origin.ownName", "license.origin.offWatch", "license.origin.beltRat", "license.dispatch"] {
            #expect(element(id, in: host) != nil, "\(id) stays reachable in the paperwork")
        }
        // On a laptop every portrait key is fully visible on first view:
        // inside the paperwork and clear of the footer (AppKit's y runs up).
        if size.width >= 1_000 {
            let footer = try #require(element("license.footer", in: host))
            let top = try #require(read(footer, "accessibilityFrame") as? NSRect).maxY
            for portrait in CaptainPortrait.allCases {
                let key = try #require(element("license.portrait.\(portrait.rawValue)", in: host))
                let frame = try #require(read(key, "accessibilityFrame") as? NSRect)
                #expect(frame.width >= 40 && frame.height >= 40, "\(portrait.rawValue) keeps its size: \(frame)")
                #expect(frame.minY >= top && scroll.contains(frame),
                        "\(portrait.rawValue) is above the footer at \(size), returning \(returning): \(frame), footer top \(top)")
            }
        }
        // While the paperwork overflows, the lives header offers a jump to the
        // first dispatch. It sits above the cards and story, never over them,
        // and pressing it scrolls the dispatch into view in place.
        if size.width >= 1_000 && size.height <= 800 {
            #expect(element("license.viewDispatch", in: host) != nil, "The jump is offered at \(size)")
        }
        if let jump = find("license.viewDispatch", in: host) {
            let frame = try #require(read(jump, "accessibilityFrame") as? NSRect)
            #expect(read(jump, "accessibilityLabel") as? String == "View first dispatch")
            #expect(role(jump) == NSAccessibility.Role.button.rawValue)
            #expect(scroll.contains(frame), "The jump is in the paperwork at \(size): \(frame)")
            for id in ["license.origin.ownName", "license.origin.offWatch", "license.origin.beltRat", "license.story"] {
                let other = try #require(find(id, in: host).flatMap { read($0, "accessibilityFrame") as? NSRect })
                #expect(frame.minY >= other.maxY, "The jump sits above \(id) at \(size): \(frame) vs \(other)")
            }
            let before = try #require(find("license.dispatch", in: host).flatMap { read($0, "accessibilityFrame") as? NSRect })
            if size.width >= 1_000 && size.height <= 800 {
                #expect(!scroll.contains(before), "The dispatch starts below the fold at \(size): \(before) in \(scroll)")
            }
            perform(jump, "accessibilityPerformPress")
            settle {
                find("license.dispatch", in: host).flatMap { read($0, "accessibilityFrame") as? NSRect }
                    .map(scroll.contains) == true
            }
            let dispatch = try #require(find("license.dispatch", in: host).flatMap { read($0, "accessibilityFrame") as? NSRect })
            #expect(scroll.contains(dispatch) && dispatch.minY > before.minY,
                    "The jump scrolls the first dispatch into view at \(size): \(before) → \(dispatch) in \(scroll)")
            settle { find("license.viewDispatch", in: host) == nil }
            #expect(find("license.viewDispatch", in: host) == nil, "At the end, the jump is withdrawn")
        }
        #expect(store.state == state && store.needsLicense, "Previewing the opening jobs signs nothing")
    }

    // MARK: Accessibility

    @MainActor private final class Changes { var count = 0; var locked = 0 }

    private struct SwitchProbe: View {
        let changes: Changes
        @State private var on = false
        var body: some View {
            Toggle("Hints", isOn: $on).toggleStyle(.console).accessibilityIdentifier("probe.switch")
                .onChange(of: on) { changes.count += 1 }
        }
    }

    private struct StepperProbe: View {
        let changes: Changes
        @State private var value = 4
        @State private var locked = 3
        var body: some View {
            VStack {
                ConsoleStepper("Fuel reserve", value: $value, in: 0...7, step: 2) { "\($0) units" }
                    .accessibilityIdentifier("probe.stepper")
                ConsoleStepper("Locked", value: $locked, in: 0...6).disabled(true)
                    .accessibilityIdentifier("probe.locked")
            }
            .onChange(of: value) { changes.count += 1 }
            .onChange(of: locked) { changes.locked += 1 }
        }
    }

    /// Reads an element's NSAccessibility getter, as an assistive client would.
    private func read(_ element: NSObject, _ getter: String) -> Any? {
        element.responds(to: NSSelectorFromString(getter)) ? element.value(forKey: getter) : nil
    }

    private func perform(_ element: NSObject, _ action: String) {
        let selector = NSSelectorFromString(action)
        guard element.responds(to: selector) else { Issue.record("\(action) unsupported"); return }
        typealias Action = @convention(c) (AnyObject, ObjectiveC.Selector) -> Bool
        // The result is ignored: AppKit's switch reports false after toggling.
        _ = unsafeBitCast(element.method(for: selector), to: Action.self)(element, selector)
    }

    /// Polls the main run loop until `ready` holds or two seconds pass.
    private func settle(until ready: () -> Bool) {
        for _ in 0..<20 where !ready() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    }

    private func find(_ id: String, in node: Any) -> NSObject? {
        guard let object = node as? NSObject else { return nil }
        if read(object, "accessibilityIdentifier") as? String == id { return object }
        for child in (read(object, "accessibilityChildren") as? [Any]) ?? [] {
            if let found = find(id, in: child) { return found }
        }
        return nil
    }

    /// Waits for SwiftUI to build the element on first use.
    private func element(_ id: String, in host: NSView) -> NSObject? {
        var found: NSObject?
        settle { found = find(id, in: host); return found != nil }
        return found
    }

    private func value(_ id: String, in host: NSView) -> String? {
        find(id, in: host).flatMap { read($0, "accessibilityValue") }.map { "\($0)" }
    }

    /// Gives a refused action time to land if it were going to.
    private func pause() { RunLoop.main.run(until: Date().addingTimeInterval(0.5)) }

    private func role(_ object: NSObject, _ getter: String = "accessibilityRole") -> String? {
        read(object, getter).map { "\($0)" }
    }

    private func mount(_ view: some View, _ body: (NSView) throws -> Void) rethrows {
        let host = NSHostingView(rootView: view.frame(width: 320, height: 140))
        let window = NSWindow(contentRect: CGRect(x: -4_000, y: -4_000, width: 320, height: 140), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        try body(host)
    }

    /// As an assistive client sees them: one press flips the switch once,
    /// whatever AppKit returns, and the stepper is a named incrementor whose
    /// actions move one step, hold at the bounds and are refused when
    /// disabled. One test, so the process-wide accessibility flag that builds
    /// SwiftUI's tree is set and restored once.
    @Test func assistiveClientsPressTheSwitchAndStepTheStepper() throws {
        // The attribute an assistive client sets. Only the legacy
        // attribute calls reach it, so call them by selector.
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }

        let flips = Changes()
        try mount(SwitchProbe(changes: flips)) { host in
            let toggle = try #require(element("probe.switch", in: host))
            #expect(role(toggle) == NSAccessibility.Role.checkBox.rawValue)
            #expect(role(toggle, "accessibilitySubrole") == NSAccessibility.Subrole.switch.rawValue)
            #expect(value("probe.switch", in: host) == "0")
            perform(toggle, "accessibilityPerformPress")
            settle { value("probe.switch", in: host) == "1" }
            pause()
            #expect(flips.count == 1)
            #expect(value("probe.switch", in: host) == "1")
        }

        for size in [CGSize(width: 1_140, height: 780), CGSize(width: 1_280, height: 800), CGSize(width: 1_470, height: 920),
                     CGSize(width: 600, height: 540), CGSize(width: 1_800, height: 1_100)] {
            try checkLicenseSignKeyStaysInView(size)
        }
        for size in [CGSize(width: 1_140, height: 780), CGSize(width: 1_280, height: 800), CGSize(width: 1_470, height: 920)] {
            try checkLicenseSignKeyStaysInView(size, returning: true)
        }

        let steps = Changes()
        try mount(StepperProbe(changes: steps)) { host in
            let stepper = try #require(element("probe.stepper", in: host))
            #expect(role(stepper) == NSAccessibility.Role.incrementor.rawValue)
            #expect(read(stepper, "accessibilityLabel") as? String == "Fuel reserve")
            #expect(value("probe.stepper", in: host) == "4 units")
            // One step, not two: a doubled step would clamp to 7.
            perform(stepper, "accessibilityPerformIncrement")
            settle { value("probe.stepper", in: host) == "6 units" }
            pause()
            #expect(steps.count == 1 && value("probe.stepper", in: host) == "6 units")
            // A partial step clamps to the bound, then holds there.
            perform(try #require(element("probe.stepper", in: host)), "accessibilityPerformIncrement")
            settle { value("probe.stepper", in: host) == "7 units" }
            #expect(steps.count == 2 && value("probe.stepper", in: host) == "7 units")
            perform(try #require(element("probe.stepper", in: host)), "accessibilityPerformIncrement")
            pause()
            #expect(steps.count == 2, "Held at the upper bound")
            perform(try #require(element("probe.stepper", in: host)), "accessibilityPerformDecrement")
            settle { value("probe.stepper", in: host) == "5 units" }
            pause()
            #expect(steps.count == 3 && value("probe.stepper", in: host) == "5 units")
            perform(try #require(element("probe.locked", in: host)), "accessibilityPerformIncrement")
            pause()
            #expect(steps.locked == 0 && value("probe.locked", in: host) == "3", "A disabled stepper refuses")
        }
    }

    /// Set CONSOLE_CONTROLS_SNAPSHOTS=1 (TEST_RUNNER_ prefix under xcodebuild)
    /// to write PNGs of each control and adopted panel for visual review in
    /// the sandboxed test host's temporary folder.
    @Test func writeSnapshotsWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["CONSOLE_CONTROLS_SNAPSHOTS"] != nil else { return }
        let directory = FileManager.default.temporaryDirectory.appending(path: "ConsoleControlSnapshots", directoryHint: .isDirectory)
        print("Console control snapshots: \(directory.path)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = GameStore(scenario: GameContent.newCareer, repository: nil, clock: SystemUnixWallClock(),
                              gameSecondsPerRealSecond: 0)
        let registry = try #require(store.catalog.registry)
        let suite = "ConsoleControlTests.\(UUID())"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let sound = GameSound(output: SoundLog(), defaults: try #require(UserDefaults(suiteName: suite)))
        for width in [CGFloat(220), 460] {
            try snapshot(gallery(), size: CGSize(width: width, height: 720), to: directory.appending(path: "controls-\(Int(width)).png"))
        }
        for size in [CGSize(width: 600, height: 540), CGSize(width: 1_140, height: 780), CGSize(width: 1_800, height: 1_100)] {
            let tag = "\(Int(size.width))x\(Int(size.height))"
            try snapshot(CaptainRegistry(store: store, registry: registry, captains: nil, openCaptains: {}), size: size,
                         to: directory.appending(path: "license-\(tag).png"))
            try snapshot(GuidePanel(store: store, close: {}), size: size, to: directory.appending(path: "guide-\(tag).png"))
            try snapshot(SoundPanel(sound: sound, window: UUID(), close: {}), size: size,
                         to: directory.appending(path: "sound-\(tag).png"))
        }
        try snapshot(TravelSpeed(store: store).padding(13), size: CGSize(width: 340, height: 150),
                     to: directory.appending(path: "speed-340.png"))
    }

    private func gallery() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Guided first voyage", isOn: .constant(true)).toggleStyle(.console)
            Toggle("Narrator", isOn: .constant(false)).toggleStyle(.console)
            Toggle("Subtitles (disabled)", isOn: .constant(true)).toggleStyle(.console).disabled(true)
            Toggle("Pause when the savings target and working cash are both covered", isOn: .constant(false))
                .toggleStyle(.console)
            Selector("Speed", choices: GameClockSpeed.allCases, selection: .constant(.x10)) { $0.label }
            Selector("Leave", choices: Long.allCases, selection: .constant(Long.first)) { $0.rawValue }
            Selector("Captions", choices: RadioCaptions.allCases, selection: .constant(.calls)) { $0.rawValue }.disabled(true)
            ConsoleStepper("Fuel reserve", value: .constant(4), in: 0...10_000)
            ConsoleStepper("Only for at least", detail: "Quoted 1,250 cr now", value: .constant(1_250),
                           in: 0...10_000_000, step: 50) { $0.credits }
            ConsoleStepper("Unit ceiling", value: .constant(1), in: 1...999_999) { $0.credits + "/u" }
            ConsoleMenu("Within", selection: .constant(25), choices: [10, 25, 50, 100], showsTitle: true) { "\($0) game years" }
            ConsoleMenu("Route", selection: .constant(0), choices: [0, 1]) { $0 == 0 ? "Any profitable destination" : "Ceres ⇄ Vesta" }
        }
        .padding(12)
    }

    private func snapshot(_ view: some View, size: CGSize, to url: URL) throws {
        let content = view.frame(width: size.width, height: size.height).foregroundStyle(PortPalette.ink)
            .background(PortPalette.instrument).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        host.display()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        window.contentView = nil
    }
}
