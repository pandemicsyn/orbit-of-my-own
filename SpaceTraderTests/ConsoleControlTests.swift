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
