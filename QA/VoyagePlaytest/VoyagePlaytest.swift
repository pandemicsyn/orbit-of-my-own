// Opt-in native playtest harness. Not part of any build target in the repository:
// QA/VoyagePlaytest/run.sh copies a source tree to a temporary folder, adds this
// file to SpaceTraderTests there and runs only this suite with SILENT_PREVIEW.
//
// It hosts the real ContentView in an NSHostingView inside an off-screen window,
// against a disposable career in a temporary CaptainFiles folder and defaults suite:
// seed 31, ownName Pipit licensed at Ceres (or a harness-exported fixture; or, with a
// first action `start origin ownName|offWatch|beltRat`, the same fixed license with that
// origin), a fixed wall clock and no running game clock. Actions are read from a plaintext script
// (see README.md) and drive the UI with in-process accessibility presses and
// synthesized AppKit events. No OS automation permission is required.
//
// Build conditions set by run.sh from the source tree it copies:
//   ORBIT_QA_VOYAGE_DRAFTS     GameStore takes a VoyageDraftArchive (shared voyage plan)
//   ORBIT_QA_INTERFACE_SCALE   ContentView has InterfaceScale (reported by `viewport`)
//   ORBIT_QA_CONSOLE_CONTROLS  ConsoleStepper and ConsoleToggleStyle exist (`probe console`)

#if SILENT_PREVIEW
import AppKit
import CryptoKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

/// The run's wall clock. Fixed, except that `reopen` moves it forward.
private final class PlaytestClock: UnixWallClock, @unchecked Sendable {
    static let start: Int64 = 1_800_000_000 // 2027-01-15T00:00:00Z
    private let lock = NSLock()
    private var now = PlaytestClock.start
    func nowUnixSeconds() -> Int64 { lock.withLock { now } }
    func set(_ value: Int64) { lock.withLock { now = value } }
}

/// Exported and imported fixtures: one save written by the game in a harness run,
/// plus the run's voyage draft record when the revision has one.
private enum Fixture {
    static let marker = "orbit-voyage-qa-fixture 1"
    static let maxSave = 256 * 1_024
    static let maxDrafts = 64 * 1_024
    static let seed: UInt64 = 31
    /// The only captain the harness exports or imports, and the one it signs by default.
    static func license() -> CaptainLicense? { license(origin: .ownName) }
    /// The origins `start origin NAME` may sign (the three Beta 26 lives). The earlier careers
    /// (courier, dockworker, corporate) are not offered.
    static let startOrigins: [CaptainOrigin] = [.ownName, .offWatch, .beltRat]
    /// The fixed test license for one of `startOrigins`: the registry's default draft (Mika Reyes,
    /// KESTREL, portrait f1, home Ceres) with that origin. Off Watch must begin on Earth (the
    /// license office refuses any other homeworld), so it takes the registry's Earth, as the
    /// game's EconomyReport surveys do. `license(origin: .ownName)` is exactly `license()`.
    static func license(origin: CaptainOrigin) -> CaptainLicense? {
        guard startOrigins.contains(origin), let registry = GameContent.newCareer.catalog.registry else { return nil }
        var license = registry.draft()
        license.origin = origin
        if origin == .offWatch { license.home = registry.earth }
        return license
    }
    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// `key value` lines after the marker. Unknown keys are refused.
    static func parse(_ text: String) throws -> [String: String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        guard lines.first == marker else { throw PlaytestError("fixture manifest has no \(marker) marker") }
        lines.removeFirst()
        let known: Set<String> = ["sha256", "bytes", "schema", "seed", "name", "callsign", "drafts-sha256",
                                  "drafts-bytes", "source", "day", "step", "conditions"]
        var fields: [String: String] = [:]
        for line in lines {
            guard let space = line.firstIndex(of: " ") else { throw PlaytestError("bad fixture line '\(line)'") }
            let key = String(line[..<space]), value = String(line[line.index(after: space)...])
            guard known.contains(key), fields[key] == nil, value.count <= 128 else {
                throw PlaytestError("unexpected fixture field '\(key)'")
            }
            fields[key] = value
        }
        return fields
    }
}

/// The test host is started by Xcode's test runner, not by run.sh, so run.sh never
/// signals it. Instead the host leaves on its own once run.sh's deadline passes, even
/// if the main thread is stuck.
private enum Watchdog {
    static func arm(_ raw: String?) {
        guard let raw, let deadline = TimeInterval(raw) else { return }
        let thread = Thread {
            while Date().timeIntervalSince1970 < deadline { Thread.sleep(forTimeInterval: 1) }
            FileHandle.standardError.write(Data("[playtest] watchdog: run.sh deadline passed, the test host exits\n".utf8))
            // log.txt is written line by line, so it already holds every step so far.
            _exit(124)
        }
        thread.name = "VoyagePlaytest watchdog"
        thread.start()
    }
}

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ORBIT_PLAYTEST_SCRIPT"] != nil))
struct VoyagePlaytest {
    @Test(.timeLimit(.minutes(10))) func runScript() async throws {
        let env = ProcessInfo.processInfo.environment
        let bundle = Bundle.main.bundleIdentifier ?? ""
        // Never run inside the player's app identity or sandbox.
        try #require(bundle.hasPrefix("dev.orb.vq."), "Run through QA/VoyagePlaytest/run.sh (isolated bundle id), got \(bundle)")
        // run.sh checks the built app's sandbox entitlement before testing; check again here.
        try #require(env["APP_SANDBOX_CONTAINER_ID"] != nil, "the test host is not sandboxed")
        Watchdog.arm(env["ORBIT_PLAYTEST_DEADLINE"])
        let encoded = try #require(env["ORBIT_PLAYTEST_SCRIPT"])
        let data = try #require(Data(base64Encoded: encoded), "ORBIT_PLAYTEST_SCRIPT must be base64")
        let script = try #require(String(data: data, encoding: .utf8))
        let runID = (env["ORBIT_PLAYTEST_RUN"] ?? "").filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        let session = try PlaytestSession(runID: runID.isEmpty ? UUID().uuidString : runID)
        defer { session.finish() }
        await session.run(script, env: env)
        for failure in session.failures { Issue.record(Comment(rawValue: failure)) }
        #expect(session.completed, "the script did not complete")
    }
}

@MainActor
private final class PlaytestSession {
    let output: URL
    private let workspace: URL
    private let files: CaptainFiles
    private let slot = CaptainSlot()
    private let clock = PlaytestClock()
    private let defaultsSuite: String
    private let defaults: UserDefaults?
    private var conditions: [String] = []
    private var features: [String] = []
    // Set by start(); every action runs after a successful start. In library mode
    // `store` follows `library.store` (synced around every step).
    private var store: GameStore!
    /// `start library`: a real CaptainLibrary over this run's own folder and defaults suite.
    private var library: CaptainLibrary?
    /// The licenses the library mode seeds; nothing else may appear in its folder.
    private var libraryLicenses: [CaptainLicense] = []
    /// Set only by `start origin NAME` (first action): the origin this run signed.
    private var startOrigin: CaptainOrigin?
    /// The game time at signing; `startline` refuses once the career has moved on.
    private var signedAt: GameTime?
    /// The window the driver acts on and snapshots (`window N` switches it).
    private var window: PlaytestWindow!
    private var host: NSHostingView<AnyView>!
    /// The content size pinned by `viewport` for the current window, checked at every snapshot and at the end.
    private var viewport: NSSize?
    /// Every open driver window; `active` indexes the current one.
    private var windows: [DriverWindow] = []
    private var active = 0
    /// SwiftUI environment overrides from `variant`; the system settings are never touched.
    private let variants = PlaytestVariants()
    #if ORBIT_QA_CONSOLE_CONTROLS
    /// Set while `probe console` shows the harness's own control probe instead of the game.
    private var probe: ConsoleProbeModel?
    #endif
    private var log: FileHandle?
    private(set) var failures: [String] = []
    private(set) var completed = false
    private var step = 0
    private var snapCount = 0
    private var settle: Double = 0.4
    private var timeout: Double = 10

    init(runID: String) throws {
        let fm = FileManager.default
        // run.sh allows one run at a time, so earlier runs' leftovers (a host that hit
        // the watchdog) can go. Only folders named like run.sh's run ids are touched.
        for parent in ["OrbitVoyagePlaytest", "OrbitVoyagePlaytest-data"] {
            let folder = fm.temporaryDirectory.appendingPathComponent(parent, isDirectory: true)
            for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
            where name != runID && name.wholeMatch(of: /[0-9]{8}-[0-9]{6}-[0-9]+/) != nil {
                try? fm.removeItem(at: folder.appendingPathComponent(name))
                UserDefaults.standard.removePersistentDomain(forName: "dev.orb.vq.playtest.\(name)")
            }
        }
        output = fm.temporaryDirectory.appendingPathComponent("OrbitVoyagePlaytest/\(runID)", isDirectory: true)
        workspace = fm.temporaryDirectory.appendingPathComponent("OrbitVoyagePlaytest-data/\(runID)", isDirectory: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        let logURL = output.appendingPathComponent("log.txt")
        guard fm.createFile(atPath: logURL.path, contents: nil) else { throw PlaytestError("could not create log.txt") }
        log = try FileHandle(forWritingTo: logURL)
        files = CaptainFiles(directory: workspace)
        // Guide hints and voyage drafts for this run only. Removed in finish().
        defaultsSuite = "dev.orb.vq.playtest.\(runID)"
        defaults = UserDefaults(suiteName: defaultsSuite)
        #if ORBIT_QA_VOYAGE_DRAFTS
        conditions.append("ORBIT_QA_VOYAGE_DRAFTS")
        #endif
        // Harness-only features; not part of `conditions`, which fixtures record.
        #if ORBIT_QA_INTERFACE_SCALE
        features.append("ORBIT_QA_INTERFACE_SCALE")
        #endif
        #if ORBIT_QA_CONSOLE_CONTROLS
        features.append("ORBIT_QA_CONSOLE_CONTROLS")
        #endif
        // For run.sh only: where the evidence is, and which process to report if it hangs.
        FileHandle.standardError.write(Data("ORBIT_PLAYTEST_PID \(ProcessInfo.processInfo.processIdentifier)\n".utf8))
    }

    func finish() {
        try? log?.close()
        log = nil
        for open in windows {
            open.window.orderOut(nil)
            open.window.contentView = nil
        }
        if windows.isEmpty {
            window?.orderOut(nil)
            window?.contentView = nil
        }
        syncLibraryStore()
        store?.retire()
        store = nil
        UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
        try? FileManager.default.removeItem(at: workspace)
        attachEvidence()
    }

    /// Hand every evidence file to the test result as an attachment, named by its
    /// percent-encoded path, so run.sh reads them from the result bundle and never
    /// from this app's container. The staging folder is then removed.
    private func attachEvidence() {
        let fm = FileManager.default
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        let files = fm.enumerator(at: output, includingPropertiesForKeys: [.isRegularFileKey])?
            .compactMap { $0 as? URL } ?? []
        let root = output.standardizedFileURL.path + "/"
        for file in files.sorted(by: { $0.path < $1.path }) {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  file.standardizedFileURL.path.hasPrefix(root),
                  let data = try? Data(contentsOf: file) else { continue }
            let relative = String(file.standardizedFileURL.path.dropFirst(root.count))
            guard let name = relative.addingPercentEncoding(withAllowedCharacters: allowed) else { continue }
            Attachment.record(data, named: "orbitqa_" + name)
        }
        try? fm.removeItem(at: output)
    }

    // MARK: Career

    /// The same construction as CaptainLibrary's, with the seed fixed at 31 and a
    /// game clock that never runs on its own unless `rate` is nil (offline catch-up).
    /// `uptime` (set only by `wake`) replaces the system uptime, as library mode freezes it.
    private func makeStore(rate: Int64?, uptime: (() -> TimeInterval)? = nil) -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = Fixture.seed
        #if ORBIT_QA_VOYAGE_DRAFTS
        let game = GameStore(scenario: scenario, repository: nil, clock: clock,
                             guide: PortGuide(defaults: defaults, captain: slot.id), captainSlot: slot,
                             drafts: defaults.map { VoyageDraftArchive(defaults: $0, captain: slot.id) },
                             gameSecondsPerRealSecond: rate, uptime: uptime ?? { ProcessInfo.processInfo.systemUptime })
        #else
        let game = GameStore(scenario: scenario, repository: nil, clock: clock,
                             guide: PortGuide(defaults: defaults, captain: slot.id), captainSlot: slot,
                             gameSecondsPerRealSecond: rate, uptime: uptime ?? { ProcessInfo.processInfo.systemUptime })
        #endif
        let files = files, slot = slot
        game.registerCaptain = { try files.create($0, in: slot) }
        return game
    }

    /// The game's launch path: the selected captain's save from CaptainFiles,
    /// reconciled against the wall clock and checkpointed. Never signs.
    private func launch(rate: Int64?, uptime: (() -> TimeInterval)? = nil) throws -> GameStore {
        let (selected, saved) = try files.startup()
        guard selected == slot, let saved else { throw PlaytestError("the run's captain is not the selected save") }
        let game = makeStore(rate: rate, uptime: uptime)
        do {
            _ = try game.restoreCaptain(saved, repository: files.repository(for: slot), atLaunch: true)
        } catch {
            game.retire()
            throw PlaytestError("the game could not restore the save: \(error.localizedDescription)")
        }
        let notice = game.persistenceNotice
        let acceptable: Bool
        if case .offlineProgress = notice { acceptable = true } else { acceptable = notice == nil }
        guard acceptable, !game.needsLicense, game.canSave, game.state.captain != nil else {
            game.retire()
            throw PlaytestError("restore left no signed captain: \(notice?.message ?? "no notice")")
        }
        do { try onlyThisCaptain() } catch { game.retire(); throw error }
        return game
    }

    /// Exactly one save exists, the run's own: nothing signed a second career.
    private func onlyThisCaptain() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: workspace.path)
        let saves = names.filter { CaptainSlot(filename: $0) != nil }
        guard saves == [slot.filename] else { throw PlaytestError("expected one save, found \(saves.count)") }
    }

    /// `origin` is set only by a first action `start origin NAME`; without it the run signs the
    /// default ownName license exactly as before.
    private func start(_ env: [String: String], libraryMode: Bool, origin: CaptainOrigin? = nil) throws {
        guard let defaults else { throw PlaytestError("could not open the run's defaults suite") }
        if libraryMode {
            guard env["ORBIT_PLAYTEST_FIXTURE"] == nil else {
                throw PlaytestError("`start library` signs its own captains and cannot start from --fixture")
            }
            try startLibrary(defaults: defaults)
        } else if let fixture = env["ORBIT_PLAYTEST_FIXTURE"] {
            // A fixture carries its own (ownName) captain; signing another would be a second career.
            guard origin == nil else {
                throw PlaytestError("`start origin` signs its own captain and cannot start from --fixture")
            }
            try importFixture(fixture, env: env, defaults: defaults)
        } else {
            let fresh = makeStore(rate: 0)
            guard let license = Fixture.license(origin: origin ?? .ownName) else {
                fresh.retire()
                throw PlaytestError("no captain registry")
            }
            guard fresh.send(.signLicense(license)).wasAccepted, !fresh.needsLicense, fresh.canSave else {
                fresh.retire()
                throw PlaytestError("the license was refused or not saved")
            }
            store = fresh
            try onlyThisCaptain()
            guard try files.selected() == slot, try files.load(slot)?.state == fresh.state else {
                throw PlaytestError("signing did not save the run's captain")
            }
            if let origin {
                // The game normalises the draft when it signs; the fixed license must come back as is.
                guard fresh.state.captain?.license == license, fresh.state.worldSeed == Fixture.seed else {
                    throw PlaytestError("the signed captain is not the fixed \(origin.rawValue) test license")
                }
                startOrigin = origin
                let hull = fresh.state.player.boardedShip?.hull.rawValue ?? "-"
                note("signed a new \(origin.rawValue) captain (`start origin`) · \(license.name) (\(license.callsign)), home \(license.home.rawValue) · \(hull) · seed 31 · \(conditionsLabel)")
            } else {
                note("signed a new ownName captain · seed 31 · \(conditionsLabel)")
            }
            signedAt = fresh.state.currentTime
        }
        if !features.isEmpty { note("harness features: " + features.joined(separator: " ")) }
        note(stateSummary())

        // Keep the test host out of the Dock, the app switcher and the user's way.
        NSApp.setActivationPolicy(.accessory)
        // SwiftUI only builds its accessibility tree for an assistive client. Ask
        // for it in-process before the first render; no system permission is involved.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let first = makeWindow(number: 1)
        windows = [first]
        window = first.window
        host = first.host
        // The host app's own launch window (an empty license office in the
        // isolated container) is hidden, not closed.
        for other in NSApp.windows where other !== window && other.isVisible { other.orderOut(nil) }
        window.orderBack(nil)
        window.makeKey()
        NSApp.deactivate()
    }

    /// An off-screen game window: its own NSHostingView and ContentView (so its own navigation,
    /// panels and dialogs), observing the run's one GameStore (or the library's).
    private func makeWindow(number: Int) -> DriverWindow {
        let host = NSHostingView(rootView: gameView())
        let window = PlaytestWindow(contentRect: NSRect(x: 0, y: 0, width: 1_140, height: 780),
                                    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = number == 1 ? "Orbit voyage playtest" : "Orbit voyage playtest \(number)"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        window.number = number
        // Off every screen: never visible, never under the pointer. Each window has its own spot.
        window.setFrameOrigin(offscreenOrigin(number: number))
        return DriverWindow(window: window, host: host)
    }

    // MARK: Captain library

    /// `start library`: the game's own CaptainLibrary, as SpaceTraderApp makes it, but over this
    /// run's temporary CaptainFiles folder and defaults suite, with the run's fixed wall clock
    /// and a frozen uptime (no game time passes on its own). Two disposable captains are signed
    /// through the game (`.signLicense`, `newCaptain`), then the first is resumed, so the gear's
    /// Captains panel has one to switch to and delete. Their world seeds are random, as in the game.
    private func startLibrary(defaults: UserDefaults) throws {
        guard let registry = GameContent.newCareer.catalog.registry else { throw PlaytestError("no captain registry") }
        var first = registry.draft(), second = registry.draft()
        first.origin = .ownName
        first.name = "Library Test One"
        first.callsign = "QA-ONE"
        second.origin = .ownName
        second.name = "Library Test Two"
        second.callsign = "QA-TWO"
        libraryLicenses = [first, second]
        // The run's own fresh folder: nothing in it before the library reads it.
        guard try FileManager.default.contentsOfDirectory(atPath: workspace.path).isEmpty else {
            throw PlaytestError("the library's folder was not empty")
        }
        let frozen = ProcessInfo.processInfo.systemUptime
        let library = CaptainLibrary(directory: workspace, defaults: defaults, clock: clock, uptime: { frozen })
        self.library = library
        guard library.store.needsLicense, library.current == nil else {
            throw PlaytestError("the library's folder was not empty")
        }
        guard library.store.send(.signLicense(first)).wasAccepted, !library.store.needsLicense else {
            throw PlaytestError("the first library license was refused")
        }
        let firstSlot = library.slot
        try library.newCaptain()
        guard library.store.send(.signLicense(second)).wasAccepted, !library.store.needsLicense else {
            throw PlaytestError("the second library license was refused")
        }
        try library.resume(firstSlot)
        store = library.store
        try onlyLibraryCaptains()
        guard try library.files.selected() == firstSlot, library.current == firstSlot,
              store.state.captain?.license.name == first.name else {
            throw PlaytestError("the library did not resume the first captain")
        }
        note("library mode: signed \(first.name) (\(first.callsign)) and \(second.name) (\(second.callsign)) through CaptainLibrary; \(first.name) is active · \(conditionsLabel)")
    }

    /// The library folder holds only the run's own saves: at most the two seeded licenses.
    private func onlyLibraryCaptains() throws {
        guard let library else { return }
        let names = try FileManager.default.contentsOfDirectory(atPath: workspace.path)
        let slots = names.compactMap(CaptainSlot.init(filename:))
        guard slots.count <= 2 else { throw PlaytestError("the library folder holds \(slots.count) saves") }
        for slot in slots {
            guard let license = try library.files.load(slot)?.state.captain?.license,
                  libraryLicenses.contains(license) else {
                throw PlaytestError("the library folder holds a save that is not one of the run's captains")
            }
        }
    }

    private func syncLibraryStore() {
        if let library { store = library.store }
    }

    private var conditionsLabel: String { conditions.isEmpty ? "baseline build" : conditions.joined(separator: " ") }

    /// To the right of every display, so the window is never visible or under the pointer.
    /// Window 2 sits further right than window 1, so they never overlap.
    private func offscreenOrigin(number: Int? = nil) -> NSPoint {
        let right = NSScreen.screens.map(\.frame.maxX).max() ?? 0
        return NSPoint(x: right + 4_000 + CGFloat((number ?? window?.number ?? 1) - 1) * 8_000, y: 0)
    }

    /// The game, inside a wrapper that only applies `variant` overrides when one is set.
    /// The wrapper is always present, so changing a variant keeps the game's view state.
    private func view(for game: GameStore) -> AnyView {
        AnyView(PlaytestRoot(variants: variants, content: ContentView(store: game).id(ObjectIdentifier(game))))
    }

    /// What a game window shows: in library mode SpaceTraderApp's own window content, which
    /// follows `library.store` and resets its identity when the captain changes.
    private func gameView() -> AnyView {
        if let library { return AnyView(PlaytestRoot(variants: variants, content: LibraryWindowContent(library: library))) }
        return view(for: store)
    }

    /// Save now through the game, then read the file back through CaptainFiles.
    @discardableResult
    private func checkpoint() throws -> SaveEnvelope {
        guard store.saveNow() else {
            throw PlaytestError("Save now failed: \(store.persistenceNotice?.message ?? "no save file")")
        }
        guard let saved = try files.load(slot), saved.state == store.state else {
            throw PlaytestError("the save on disk does not match the game after Save now")
        }
        return saved
    }

    /// `reload`: checkpoint, retire this store, and launch a new one from the save
    /// at the same wall time; nothing may change. `reopen HOURS`: the same, after
    /// HOURS of wall time away, caught up with the game's own offline rates.
    /// `wake HOURS`: `reopen`, but the catch-up store itself (its uptime frozen, so its
    /// own-speed clock never runs) stays on screen with its real return notice, once
    /// a second load of its save at the held clock has matched it.
    private func reload(awayHours: Int?, wake: Bool = false) async throws {
        try checkpoint()
        let before = store.state
        let guide = store.guide.enabled
        #if ORBIT_QA_VOYAGE_DRAFTS
        let drafts = store.voyage.drafts
        #endif
        store.retire()
        var expected = before
        var woken: GameStore?
        if let hours = awayHours {
            clock.set(clock.nowUnixSeconds() + Int64(hours) * 3_600)
            // `reopen`: the catch-up store is never shown, so its clock never starts.
            let frozen: (() -> TimeInterval)? = wake ? { [frozen = ProcessInfo.processInfo.systemUptime] in frozen } : nil
            let away = try launch(rate: nil, uptime: frozen)
            expected = away.state
            let days = Double(away.state.currentTime.elapsedSeconds - before.currentTime.elapsedSeconds) / 86_400
            note(String(format: "  %dh away: +%.2f game days · ", hours, days) + (away.persistenceNotice?.message ?? "no notice"))
            if wake { woken = away } else { away.retire() }
        }
        let next: GameStore
        do { next = try launch(rate: 0) } catch { woken?.retire(); throw error }
        guard next.state == expected else {
            woken?.retire()
            next.retire()
            throw PlaytestError("the reloaded game differs from the checkpoint · was \(summary(expected)) · now \(summary(next.state))")
        }
        guard let was = before.captain, let now = next.state.captain, now.license == was.license,
              now.issued == was.issued, next.state.worldSeed == before.worldSeed else {
            woken?.retire()
            next.retire()
            throw PlaytestError("the reloaded captain is not the same career")
        }
        if awayHours == nil, let notice = next.persistenceNotice {
            next.retire()
            throw PlaytestError("the reload raised a notice: \(notice.message)")
        }
        if awayHours == nil, next.guide.enabled != guide {
            next.retire()
            throw PlaytestError("the guide setting changed across the reload")
        }
        #if ORBIT_QA_VOYAGE_DRAFTS
        if awayHours == nil, next.voyage.drafts != drafts {
            next.retire()
            throw PlaytestError("voyage drafts changed across the reload (\(drafts.count) before, \(next.voyage.drafts.count) after)")
        }
        note("  voyage drafts after reload: \(next.voyage.drafts.count)")
        #endif
        if let woken {
            // The parity load has matched; the woken store, attached to the same save, is shown.
            next.retire()
            store = woken
            note("  woke: the catch-up store is shown (frozen uptime) · " + (woken.persistenceNotice?.message ?? "no notice"))
        } else {
            store = next
        }
        store.startClock() // As CaptainLibrary.replace does; at rate 0 (or frozen uptime) game time stays put.
        #if ORBIT_QA_CONSOLE_CONTROLS
        if probe != nil { probe = nil; note("  the control probe closed: the reloaded game is shown") }
        #endif
        for open in windows { open.host.rootView = view(for: store) }
        #if ORBIT_QA_VOYAGE_DRAFTS
        note(awayHours == nil ? "  reloaded from the save; state, guide and drafts unchanged"
             : wake ? "  woken from the save; a second load matched" : "  reopened from the save")
        #else
        note(awayHours == nil ? "  reloaded from the save; state and guide unchanged"
             : wake ? "  woken from the save; a second load matched" : "  reopened from the save")
        #endif
        await pause(settle + 0.6)
    }

    // MARK: Fixtures

    /// `fixture NAME`: checkpoint, then copy the game's save file unmodified with a
    /// manifest. Only this run's synthetic seed-31 captain can be exported.
    private func exportFixture(_ name: String) throws {
        guard (1...40).contains(name.count), name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            throw PlaytestError("fixture names use 1-40 letters, digits or '-'")
        }
        guard let license = Fixture.license(), let captain = store.state.captain else {
            throw PlaytestError("no captain to export")
        }
        // Fixtures stay ownName only (Mika Reyes, KESTREL, Ceres): `--fixture` imports exactly that
        // license. Careers from `start origin offWatch` or `beltRat` can `reload`, `reopen` and
        // `wake`, but not be exported.
        if captain.license.origin != .ownName {
            throw PlaytestError("fixture export is ownName only; this captain is \(captain.license.origin.rawValue) (reload, reopen and wake work)")
        }
        guard captain.license == license, store.state.worldSeed == Fixture.seed else {
            throw PlaytestError("only the harness's synthetic captain can be exported")
        }
        let saved = try checkpoint()
        let save = try Data(contentsOf: files.repository(for: slot).fileURL)
        guard save.count <= Fixture.maxSave else { throw PlaytestError("save is \(save.count) bytes, over the fixture limit") }
        let folder = output.appendingPathComponent("fixture-" + name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try save.write(to: folder.appendingPathComponent("save.json"), options: .withoutOverwriting)
        var manifest = [Fixture.marker,
                        "sha256 \(Fixture.sha256(save))", "bytes \(save.count)",
                        "schema \(saved.schemaVersion)", "seed \(Fixture.seed)",
                        "name \(license.name)", "callsign \(license.callsign)",
                        String(format: "day %.2f", Double(saved.state.currentTime.elapsedSeconds) / 86_400),
                        "step \(step)", "conditions \(conditionsLabel)"]
        if let source = ProcessInfo.processInfo.environment["ORBIT_PLAYTEST_SOURCE"]?.prefix(64), !source.isEmpty {
            manifest.append("source \(source)")
        }
        #if ORBIT_QA_VOYAGE_DRAFTS
        if let record = defaults?.data(forKey: VoyageDraftArchive.key(for: slot.id)) {
            guard record.count <= Fixture.maxDrafts else { throw PlaytestError("draft record over the fixture limit") }
            try record.write(to: folder.appendingPathComponent("drafts.json"), options: .withoutOverwriting)
            manifest += ["drafts-sha256 \(Fixture.sha256(record))", "drafts-bytes \(record.count)"]
        }
        #endif
        try (manifest.joined(separator: "\n") + "\n")
            .write(to: folder.appendingPathComponent("FIXTURE"), atomically: true, encoding: .utf8)
        note("  exported fixture-\(name): \(save.count) bytes, day \(saved.state.currentTime.elapsedSeconds / 86_400)")
    }

    /// Start from a fixture: write its save unmodified into this run's CaptainFiles
    /// folder, select it as the game does, check it is the harness's synthetic
    /// captain, and launch it. Any mismatch stops the run before a store exists.
    private func importFixture(_ encoded: String, env: [String: String], defaults: UserDefaults) throws {
        guard let manifestText = env["ORBIT_PLAYTEST_FIXTURE_MANIFEST"].flatMap({ Data(base64Encoded: $0) })
                .flatMap({ String(data: $0, encoding: .utf8) }) else { throw PlaytestError("fixture manifest missing") }
        let fields = try Fixture.parse(manifestText)
        guard let save = Data(base64Encoded: encoded), save.count <= Fixture.maxSave,
              fields["bytes"] == String(save.count), fields["sha256"] == Fixture.sha256(save),
              fields["seed"] == String(Fixture.seed), let name = fields["name"], let callsign = fields["callsign"] else {
            throw PlaytestError("fixture save does not match its manifest")
        }
        let repository = files.repository(for: slot)
        try save.write(to: repository.fileURL, options: .withoutOverwriting)
        // The same marker CaptainFiles writes when a captain is selected.
        try Data(slot.filename.utf8).write(to: workspace.appendingPathComponent("selected-captain"), options: .withoutOverwriting)
        guard let saved = try files.load(slot), saved.state.worldSeed == Fixture.seed,
              let captain = saved.state.captain?.license, captain == Fixture.license(),
              captain.name == name, captain.callsign == callsign else {
            throw PlaytestError("fixture is not the harness's synthetic seed-31 captain")
        }
        var draftNote = "no drafts in fixture"
        if let draftsEncoded = env["ORBIT_PLAYTEST_FIXTURE_DRAFTS"] {
            guard let record = Data(base64Encoded: draftsEncoded), record.count <= Fixture.maxDrafts,
                  fields["drafts-bytes"] == String(record.count), fields["drafts-sha256"] == Fixture.sha256(record) else {
                throw PlaytestError("fixture drafts do not match the manifest")
            }
            #if ORBIT_QA_VOYAGE_DRAFTS
            defaults.set(record, forKey: VoyageDraftArchive.key(for: slot.id))
            draftNote = "draft record imported"
            #else
            draftNote = "fixture drafts ignored: this revision has no voyage draft archive"
            #endif
        } else if fields["drafts-sha256"] != nil {
            throw PlaytestError("fixture manifest lists drafts that were not supplied")
        }
        // Never earlier than the save's own wall time.
        clock.set(max(PlaytestClock.start, saved.savedAtUnixSeconds))
        store = try launch(rate: 0)
        store.startClock() // As CaptainLibrary does; at rate 0 game time stays put.
        #if ORBIT_QA_VOYAGE_DRAFTS
        draftNote += " · \(store.voyage.drafts.count) draft(s) restored"
        #endif
        note("started from fixture (schema \(saved.schemaVersion), \(fields["source"].map { "source " + $0 } ?? "source unknown")) · \(draftNote) · \(conditionsLabel)")
    }

    // MARK: A standing line at the first berth

    /// The flights `startline N` may schedule.
    private static let startLineFlights = 1...36

    /// `startline N`, only as the second action, right after `start origin NAME`: what a new captain
    /// does at the first berth to get a career moving, without dozens of UI steps. It sends only the
    /// game's public commands, through `GameStore.send` as the Market and the Orders desk do; it
    /// never writes state, the save or the clock, and grants no permission. Afterwards drive the
    /// real UI as usual (`snap`, `press`, `advance`, `reopen`, `wake`, `dashboard`, …).
    ///   1. Sell the starter stock at this berth, one `.sell` per good, as the Market's Sell key
    ///      does (a standing line leaves with an empty hold).
    ///   2. Draft the Orders desk's fresh defaults for the new balance (the desk's `freshTerms`,
    ///      mirrored here so older `--repo` trees still compile): open routing from this berth,
    ///      spend up to 75% of cash per flight (500–999,999), keep 20% (at most 5,000) and 2 fuel,
    ///      minimum net 50, 30-day wait, balanced priority, and every permission off (no pairing,
    ///      look-ahead, empty hops or savings stop). Then set only what the desk lets a captain set
    ///      by hand: mixed public work (ordinary jobs, public parties, market cargo; never a
    ///      commission, story event or sponsored run), Flight pace, N flights, service on.
    ///   3. Approve them as the desk's start key does: one `.schedule(.standing(terms))` for the
    ///      boarded ship. The engine validates the terms and dispatches the first flight from
    ///      today's board (it does not re-run the desk's forecast).
    private func startLine(_ argument: String) async -> Bool {
        guard library == nil, let startOrigin, step == 2 else {
            return fail("startline must be the second action, right after `start origin ownName|offWatch|beltRat` (put size, viewport and the rest after it)")
        }
        guard let flights = Int(argument), Self.startLineFlights.contains(flights) else {
            return fail("startline needs whole FLIGHTS, \(Self.startLineFlights.lowerBound)-\(Self.startLineFlights.upperBound)")
        }
        // Only the career this run just signed, untouched since: same license, seed, game time, no
        // flight, passage or orders yet. Anything else is refused before a command is sent.
        let state = store.state
        guard let signedAt, state.currentTime == signedAt,
              state.captain?.license == Fixture.license(origin: startOrigin), state.worldSeed == Fixture.seed,
              state.activeJourney == nil, state.passage == nil,
              state.orders.active == nil, state.orders.standing == nil,
              let port = state.player.currentStation, let ship = state.player.activeShip,
              let boarded = state.player.boardedShip else {
            return fail("startline needs the freshly signed `start origin` career: docked, no flight, passage or orders, no time passed")
        }
        func refusal(_ result: CommandResult) -> String {
            if case .rejected(let rejection) = result { return rejection.message }
            return "accepted"
        }

        // 1. The starter stock, sold at the posted price.
        let stock = boarded.cargo.filter { $0.value > 0 }.sorted { $0.key.rawValue < $1.key.rawValue }
        for (item, quantity) in stock {
            let result = store.send(.sell(commodity: item, quantity: quantity, station: port, ship: ship))
            guard result.wasAccepted else {
                return fail("selling \(quantity) × \(item.rawValue) was refused: \(refusal(result))")
            }
        }
        guard store.state.player.boardedShip?.cargo.values.allSatisfy({ $0 == 0 }) == true else {
            return fail("the hold is not empty after selling the starter stock")
        }
        let sold = stock.map { "\($0.value) × \($0.key.rawValue.replacingOccurrences(of: "commodity.", with: ""))" }
        note("  sold the starter stock (\(sold.isEmpty ? "nothing aboard" : sold.joined(separator: ", "))) · cr \(store.state.player.credits)")

        // 2. The desk's fresh defaults for this balance, then mixed work, Flight pace, N flights, service.
        let credits = store.state.player.credits
        let terms = StandingOrders(home: port, work: .mixed, priority: .balanced, pace: .flight, trips: flights,
                                   maximumSpend: min(999_999, max(500, credits - credits / 4)),
                                   cashReserve: min(5_000, credits / 5), fuelReserve: 2, minimumNet: 50,
                                   waitDays: 30, service: true)

        // 3. Approved once, as the start key does.
        let result = store.send(.schedule(.standing(terms), ship: ship))
        guard result.wasAccepted else { return fail("the standing line was refused: \(refusal(result))") }
        // Approval dispatches at once; a line can be accepted and still stop at that first dispatch.
        guard store.state.orders.active != nil else {
            return fail("the standing line was approved but stopped at its first dispatch: \(store.state.orders.latest?.message ?? "-")")
        }
        note("  standing line approved: \(flights) mixed flight(s) from \(port.rawValue), open routing, Flight pace, service on · spend ≤\(terms.maximumSpend) keep \(terms.cashReserve) cr and \(terms.fuelReserve) fuel · min net \(terms.minimumNet)")
        note(stateSummary())
        await pause(settle + 0.6)
        return true
    }

    private func summary(_ state: GameState) -> String {
        String(format: "day %.2f cr %d", Double(state.currentTime.elapsedSeconds) / 86_400, state.player.credits)
    }

    // MARK: Script

    /// The origin a first action `start origin NAME` asks for (NAME is matched without regard to
    /// case: ownName, offWatch, beltRat), nil for any other first action. A malformed
    /// `start origin …` stops the run before anything is signed.
    private static func requestedOrigin(_ words: [String]) throws -> CaptainOrigin? {
        guard words.count >= 2, words[0] == "start", words[1] == "origin" else { return nil }
        guard words.count == 3, let origin = Fixture.startOrigins.first(where: { $0.rawValue.lowercased() == words[2] }) else {
            throw PlaytestError("start origin needs one of " + Fixture.startOrigins.map(\.rawValue).joined(separator: ", "))
        }
        return origin
    }

    func run(_ script: String, env: [String: String]) async {
        // `start library` and `start origin NAME` are only understood as the first action.
        let firstAction = script.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
        let words = firstAction?.lowercased().split(separator: " ").map(String.init) ?? []
        do {
            try start(env, libraryMode: words == ["start", "library"], origin: try Self.requestedOrigin(words))
        } catch {
            fail("start: \(error)")
            return
        }
        await pause(1.0)
        for raw in script.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            step += 1
            if Task.isCancelled {
                fail("cancelled: the test's 10-minute time limit was reached")
                note("stopped at step \(step)")
                return
            }
            let ok: Bool
            syncLibraryStore()
            do { ok = try await perform(line) } catch { fail("\(line): \(error)"); ok = false }
            syncLibraryStore()
            if !ok {
                await snapshot("failure-step\(step)")
                note("stopped at step \(step)")
                return
            }
        }
        // Every pinned size must still hold after everything the script did.
        let current = active
        for index in windows.indices {
            select(index)
            guard viewport != nil else { continue }
            let report = viewportReport()
            note("final viewport" + (windows.count > 1 ? " (window \(index + 1))" : "") + ": " + report.text)
            if !report.ok { fail("the viewport changed during the run: " + report.text) }
        }
        select(current)
        if library != nil {
            do { try onlyLibraryCaptains() } catch { fail("library: \(error)") }
        }
        completed = failures.isEmpty
        note(completed ? "script complete, \(step) steps" : "script finished with \(failures.count) failed check(s)")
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
            // The original resize: AppKit may still fit the window to a display.
            viewport = nil
            window.exactContentSize = nil
            window.setContentSize(NSSize(width: parts[0], height: parts[1]))
            await pause(settle + 0.4)
            let actual = host.bounds.size
            if actual != NSSize(width: parts[0], height: parts[1]) {
                note("  size: the content is \(Int(actual.width))x\(Int(actual.height)); the system limited the request (`viewport WxH` gives an exact size)")
            }
        case "viewport":
            let parts = rest.lowercased().split(separator: "x", omittingEmptySubsequences: false)
                .map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2, let width = parts[0], let height = parts[1],
                  (400...5_120).contains(width), (400...2_880).contains(height) else {
                return fail("viewport needs WIDTHxHEIGHT in whole points, 400-5120 by 400-2880")
            }
            try await setViewport(NSSize(width: width, height: height))
        case "variant":
            try setVariant(rest)
            await pause(settle)
        case "start":
            let request = rest.lowercased().split(separator: " ").joined(separator: " ")
            if step == 1, request == "library", library != nil {
                note("  library mode (set up before the first step)")
            } else if step == 1, let startOrigin, request == "origin " + startOrigin.rawValue.lowercased() {
                note("  \(startOrigin.rawValue) career (signed before the first step)")
            } else {
                return fail("`start library` or `start origin ownName|offWatch|beltRat` must be the first action of the script")
            }
        case "startline":
            return await startLine(rest)
        case "window":
            return try await windowAction(rest)
        case "captains":
            return try captainsAction(rest)
        case "captain":
            let (_, expected) = try expectation("captain " + rest)
            guard let expected, rest.hasPrefix("==") else { return fail("captain needs `== NAME` (or `== none` at the license office)") }
            let name = store.state.captain?.license.name ?? "none"
            guard name == expected else { return fail("the active captain is \(name), expected \(expected)") }
            note("  active captain \(name)" + (store.state.captain.map { " (\($0.license.callsign))" } ?? ""))

        case "probe":
            return try await probeAction(rest)
        case "wait":
            await pause(try seconds(rest))
        case "settle":
            settle = try seconds(rest)
        case "timeout":
            timeout = try seconds(rest)
        case "press":
            let found = try find(rest, controlsFirst: true)
            guard found.enabled else { return fail("\(found.describe) is disabled or covered") }
            // Opening a menu runs AppKit's modal tracking loop, which would block the run.
            if let refusal = menuRefusal(found, query: rest) { return fail(refusal) }
            let toggle = isToggle(found)
            var pressed = found.node.accessibilityPerformPress?() ?? false
            if !pressed, toggle {
                // AppKit's switch flips and still reports false. If it flipped, a click now would flip it back.
                let now = await waitForValue(of: found, query: rest, controlsFirst: true, within: 1.5) { $0 != found.rawValue }
                if let now, now != found.rawValue {
                    pressed = true
                    note("  accessibility press returned false, but the toggle changed \(found.rawValue) -> \(now); no click")
                }
            }
            if !pressed, found.role == "RadioButton", found.rawValue == "0" {
                // Segmented-picker segments select and still report false, like switches.
                let now = await waitForValue(of: found, query: rest, controlsFirst: true, within: 1.5) { $0 == "1" }
                if now == "1" {
                    pressed = true
                    note("  accessibility press returned false, but the segment is now selected (0 -> 1); no click")
                }
            }
            if !pressed, !toggle {
                // A press can act and still report false (alert and sheet buttons do). If the control
                // went away (its sheet or panel closed), it acted: a click now would land on whatever
                // is underneath.
                if await vanished(found, within: 1.0) {
                    pressed = true
                    note("  accessibility press returned false, but \(found.describe) is gone (it acted); no click")
                }
            }
            if !pressed, isDestructive(found) {
                return fail("\(found.describe) is destructive and its accessibility press returned false; it is never clicked as a fallback")
            }
            if !pressed, found.inSheet {
                return fail("\(found.describe) is in a sheet and its accessibility press returned false; clicks only reach the main window, so none is sent")
            }
            if !pressed, found.frame.width > 0 {
                try refuseMenu(at: found.center); click(at: found.center); pressed = true; note("  press fell back to a click")
                if toggle {
                    // The click must have flipped it exactly once.
                    let now = await waitForValue(of: found, query: rest, controlsFirst: true, within: 1.5) { $0 != found.rawValue }
                    guard let now, now != found.rawValue else {
                        return fail("\(found.describe) still reads \(found.rawValue) after the accessibility press and one click")
                    }
                }
            }
            note("  pressed \(found.describe)")
            if toggle, let now = currentValue(of: found, query: rest, controlsFirst: true) {
                note("  toggle value \(found.rawValue) -> \(now)")
            }
            await pause(settle)
            return pressed || fail("could not press \(rest)")
        case "axpress":
            // Exactly one accessibility press, never a click.
            let (query, expected) = try expectation(rest)
            let found = try find(query, controlsFirst: true)
            guard found.enabled else { return fail("\(found.describe) is disabled or covered") }
            if let refusal = menuRefusal(found, query: query) { return fail(refusal) }
            if let expected, expected == found.rawValue {
                return fail("\(found.describe) already reads '\(expected)'; the press could not be told apart from no press")
            }
            guard let returned = found.node.accessibilityPerformPress?() else {
                return fail("\(found.describe) has no accessibility press action")
            }
            note("  one accessibility press on \(found.describe) returned \(returned); no click fallback")
            if let expected {
                let now = await waitForValue(of: found, query: query, controlsFirst: true, within: timeout) { $0 == expected }
                guard now == expected else {
                    return fail("after the press \(query) reads \(now.map { "'\($0)'" } ?? "nothing (not found again)"), expected '\(expected)'")
                }
                note("  value '\(found.rawValue)' -> '\(expected)'")
            } else if !returned {
                let now = await waitForValue(of: found, query: query, controlsFirst: true, within: 1.5) { $0 != found.rawValue }
                guard let now, now != found.rawValue else {
                    return fail("the accessibility press returned false and \(query) shows no change; nothing else was tried")
                }
                note("  the press returned false, but the value changed '\(found.rawValue)' -> '\(now)'")
            }
            await pause(settle)
        case "value":
            let (query, expected) = try expectation(rest)
            let found = try find(query)
            guard let expected else {
                note("  \(found.describe) value '\(found.rawValue)'")
                return true
            }
            let now = await waitForValue(of: found, query: query, controlsFirst: false, within: timeout) { $0 == expected }
            guard now == expected else {
                return fail("\(query) reads \(now.map { "'\($0)'" } ?? "nothing (not found again)") after \(timeout)s, expected '\(expected)'")
            }
            note("  \(query) reads '\(expected)'")
        case "tap":
            let found = try find(rest, controlsFirst: true)
            guard found.enabled else { return fail("\(found.describe) is disabled or covered") }
            guard !found.inSheet else {
                return fail("\(found.describe) is in a sheet; clicks only reach the main window (under the sheet), so use `press`")
            }
            if let refusal = menuRefusal(found, query: rest) { return fail(refusal) }
            try refuseMenu(at: found.center)
            click(at: found.center)
            note("  clicked centre of \(found.describe)")
            await pause(settle)
        case "click":
            try clickRelative(rest)
            await pause(settle)
        case "waitfor":
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline, !Task.isCancelled {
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
            let action = verb.lowercased()
            let (body, expected) = try expectation(rest)
            let (count, query) = leadingCount(body)
            guard (1...200).contains(count) else { return fail("\(action) takes a count of 1-200") }
            var found = try find(query)
            for index in 1...count {
                // SwiftUI may rebuild the node after a change: act on the control as it is now.
                if index > 1 { found = try find(query) }
                guard found.enabled else { return fail("\(found.describe) is disabled or covered") }
                let before = found.rawValue
                let result = action == "increment" ? found.node.accessibilityPerformIncrement?()
                    : found.node.accessibilityPerformDecrement?()
                // One action per step, never repeated. A false report fails, as it always did.
                guard result == true else { return fail("\(found.describe) did not \(action)") }
                // Let the change land before the next step reads the control again.
                if index < count || expected != nil {
                    _ = await waitForValue(of: found, query: query, controlsFirst: false, within: 0.5) { $0 != before }
                }
                await pause(0.05)
            }
            note("  \(verb) x\(count) \(found.describe)")
            if let expected {
                let now = await waitForValue(of: found, query: query, controlsFirst: false, within: timeout) { $0 == expected }
                guard now == expected else {
                    return fail("after \(action) x\(count) \(query) reads \(now.map { "'\($0)'" } ?? "nothing (not found again)"), expected '\(expected)'")
                }
                note("  \(query) reads '\(expected)'")
            }
            await pause(settle)
        case "key":
            try key(rest)
            await pause(settle)
        case "escape":
            try key("escape")
            await pause(settle)
        case "appescape":
            guard rest.isEmpty else { return fail("appescape takes no arguments") }
            try appEscape()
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
            if rest.contains(" "), menuHasFocus() {
                return fail("a menu control has keyboard focus and a space would open it; use `menu QUERY`")
            }
            for character in rest { send(keyCode: 0, characters: String(character), modifiers: []) }
            await pause(settle)
        case "snap", "snapshot":
            await snapshot(rest.isEmpty ? "snap" : rest)
        case "dashboard":
            return try await dashboardAction(rest)
        case "controls", "dump":
            note(controlList(filter: rest.isEmpty ? nil : rest))
        case "menu":
            try await chooseFromMenu(rest)
        case "state":
            note(stateSummary())
        case "reload" where library != nil, "reopen" where library != nil, "wake" where library != nil,
             "fixture" where library != nil:
            return fail("\(verb) is not available in library mode (it restores the run's own seed-31 save; switch captains through the Captains panel instead)")
        case "reload":
            guard rest.isEmpty else { return fail("reload takes no arguments") }
            try await reload(awayHours: nil)
        case "reopen":
            guard let hours = Int(rest), (1...8_760).contains(hours) else { return fail("reopen needs whole HOURS, 1-8760") }
            try await reload(awayHours: hours)
        case "wake":
            guard let hours = Int(rest), (1...8_760).contains(hours) else { return fail("wake needs whole HOURS, 1-8760") }
            try await reload(awayHours: hours, wake: true)
        case "fixture":
            try exportFixture(rest)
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

    // MARK: Viewport, variants and probe

    /// `viewport WxH`: an exact content size in points. `size` lets AppKit fit a titled window
    /// to a display (a 2160-point request can come back 891 tall on a laptop). Here the
    /// harness window skips that one constraint, so the real hosting view, SwiftUI layout,
    /// hit testing, accessibility and snapshots all run at the requested size, off screen.
    /// No display mode or system setting changes.
    private func setViewport(_ size: NSSize) async throws {
        window.exactContentSize = size
        viewport = size
        let frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        window.setFrame(NSRect(origin: offscreenOrigin(), size: frame.size), display: true)
        host.needsLayout = true
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        await pause(settle + 0.4)
        let report = viewportReport()
        note("  viewport: " + report.text)
        guard report.ok else {
            throw PlaytestError("viewport \(Int(size.width))x\(Int(size.height)) was not applied exactly: " + report.text)
        }
    }

    /// The content as it really is: hosting view bounds, the window's content rect, pixels at
    /// the window's backing scale, the game's interface scale and where its controls reach.
    private func viewportReport() -> (ok: Bool, text: String) {
        let content = host.bounds.size
        let windowContent = window.contentRect(forFrameRect: window.frame).size
        let scale = window.backingScaleFactor
        var text = "content \(Int(content.width))x\(Int(content.height)) pt"
            + " (window content \(Int(windowContent.width))x\(Int(windowContent.height)))"
            + String(format: ", backing ×%.1f", scale)
            + " = \(Int((content.width * scale).rounded()))x\(Int((content.height * scale).rounded())) px"
        #if ORBIT_QA_INTERFACE_SCALE
        // The game's own setting (@AppStorage in the isolated container), read only; unset is Automatic.
        let setting = InterfaceScale(rawValue: UserDefaults.standard.integer(forKey: InterfaceScale.key)) ?? .automatic
        let factor = setting.factor(in: content)
        text += String(format: " · interface scale %@ ×%.2f, so the game lays out at %.0fx%.0f pt", setting.label, factor,
                       content.width / factor, content.height / factor)
        #endif
        let span = elements().reduce(CGRect.null) { $0.union($1.frame) }
            .intersection(CGRect(origin: .zero, size: content))
        if !span.isNull { text += " · controls reach \(Int(span.maxX))x\(Int(span.maxY))" }
        guard let viewport else { return (true, text) }
        let ok = content == viewport && windowContent == viewport && window.contentView === host
            && host.frame.size == viewport
        return (ok, ok ? text : text + " · expected \(Int(viewport.width))x\(Int(viewport.height))")
    }

    /// `variant contrast increased|standard|system`, `variant motion reduced|full|system`.
    /// Sets the SwiftUI environment for the game's views only (the values the game reads
    /// for Increase Contrast and Reduce Motion). System settings and AppKit-drawn controls
    /// are untouched; `system` removes the override.
    private func setVariant(_ rest: String) throws {
        let words = rest.lowercased().split(separator: " ").map(String.init)
        guard words.count == 2 else { throw PlaytestError("variant needs `contrast increased|standard|system` or `motion reduced|full|system`") }
        switch (words[0], words[1]) {
        case ("contrast", "increased"): variants.contrast = .increased
        case ("contrast", "standard"): variants.contrast = .standard
        case ("contrast", "system"): variants.contrast = nil
        case ("motion", "reduced"): variants.reduceMotion = true
        case ("motion", "full"): variants.reduceMotion = false
        case ("motion", "system"): variants.reduceMotion = nil
        default: throw PlaytestError("variant needs `contrast increased|standard|system` or `motion reduced|full|system`")
        }
        note("  SwiftUI environment: " + variants.label + " (system settings untouched)")
    }

    /// `probe console` shows the harness's own probe of the game's ConsoleStepper and console
    /// switch (they are not on every game screen), `probe counts FLIPS STEPS` checks how often
    /// their bindings changed, and `probe game` shows the game again (its navigation restarts).
    private func probeAction(_ rest: String) async throws -> Bool {
        #if ORBIT_QA_CONSOLE_CONTROLS
        let words = rest.lowercased().split(separator: " ").map(String.init)
        switch words.first {
        case "console" where words.count == 1:
            let model = ConsoleProbeModel()
            probe = model
            host.rootView = AnyView(PlaytestRoot(variants: variants, content: ConsoleProbe(model: model)))
            note("  showing the console control probe (#probe.switch, #probe.stepper, #probe.locked, #probe.environment)")
        case "game" where words.count == 1:
            guard probe != nil else { return fail("the probe is not showing") }
            probe = nil
            host.rootView = gameView()
            note("  showing the game again")
        case "counts" where words.count == 3:
            guard let model = probe else { return fail("probe counts needs `probe console` first") }
            guard let flips = Int(words[1]), let steps = Int(words[2]) else { return fail("probe counts needs FLIPS STEPS") }
            note("  probe: switch flipped \(model.flips)x (on \(model.on)), stepper changed \(model.steps)x (value \(model.value)), locked stepper changed \(model.lockedSteps)x")
            guard model.flips == flips, model.steps == steps, model.lockedSteps == 0 else {
                return fail("probe counts are \(model.flips) \(model.steps) (locked \(model.lockedSteps)), expected \(flips) \(steps) (locked 0)")
            }
        default:
            return fail("probe takes `console`, `game` or `counts FLIPS STEPS`")
        }
        await pause(settle + 0.4)
        return true
        #else
        return fail("this revision has no ConsoleStepper/ConsoleToggleStyle to probe")
        #endif
    }

    // MARK: Menu bar dashboard

    /// `dashboard NAME [orders]`: the game's real MenuBarDashboard on the run's store, in a
    /// borderless off-screen window of its own at the view's fitting size (GameCompanion sizes
    /// its popover the same way). No status item, popover or GameCompanion; its MacUpdates has
    /// no version and is never started, so there is no updater. Snapshotted as `dashboard-NAME`
    /// like `snap`, then closed. The driver's windows, their key state and the current window
    /// are not changed. With `orders`: exactly one accessibility press on `#menu.orders` (no
    /// other dashboard control is ever pressed); the request it makes is delivered as `press
    /// #orders.open` in the current driver window, and that window's Orders desk must open.
    private func dashboardAction(_ rest: String) async throws -> Bool {
        let words = rest.split(separator: " ").map(String.init)
        guard (1...2).contains(words.count), words.count == 1 || words[1].lowercased() == "orders" else {
            return fail("dashboard takes NAME, optionally followed by `orders`")
        }
        #if ORBIT_QA_CONSOLE_CONTROLS
        guard probe == nil else { return fail("close the probe (`probe game`) before showing the dashboard") }
        #endif
        guard let defaults else { return fail("the run's defaults suite is not open") }
        let game: GameStore = store
        var requests: [Bool] = []
        var reviews = 0
        let dashboard = MenuBarDashboard(currentStore: { game },
                                         updates: MacUpdates(currentStore: { game }, version: nil, defaults: defaults),
                                         reviewUpdate: { reviews += 1 }, showGame: { requests.append($0) })
        let panelHost = NSHostingView(rootView: AnyView(PlaytestRoot(variants: variants, content: dashboard)))
        var size = panelHost.fittingSize
        let panel = PlaytestWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
                                   backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        // Key, as the companion makes its popover key; the driver windows' own key state is not touched.
        panel.isDriverTarget = true
        panel.number = 3
        panel.exactContentSize = size
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = panelHost
        panel.setFrameOrigin(offscreenOrigin(number: 3))
        panel.orderBack(nil)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: panel)
        await pause(settle + 0.4)
        // Follow the view if it grew once its images and fonts loaded, as the popover's
        // preferred content size would.
        if panelHost.fittingSize != size {
            note("  dashboard refitted from \(Int(size.width))x\(Int(size.height))")
            size = panelHost.fittingSize
            panel.exactContentSize = size
            panel.setContentSize(size)
            await pause(settle)
        }
        let driver = (window: window, host: host, viewport: viewport)
        window = panel
        host = panelHost
        viewport = nil
        var ok = true
        do {
            let scale = panel.backingScaleFactor
            let rep = panelHost.bitmapImageRepForCachingDisplay(in: panelHost.bounds)
            let pixels = (Int((size.width * scale).rounded()), Int((size.height * scale).rounded()))
            note("  dashboard \(Int(size.width))x\(Int(size.height)) pt (fitting size)" + String(format: ", backing ×%.1f", scale)
                 + " = \(rep?.pixelsWide ?? 0)x\(rep?.pixelsHigh ?? 0) px")
            if panelHost.bounds.size != size || rep?.pixelsWide != pixels.0 || rep?.pixelsHigh != pixels.1 {
                ok = fail("the dashboard is \(Int(panelHost.bounds.width))x\(Int(panelHost.bounds.height)) pt, "
                          + "\(rep?.pixelsWide ?? 0)x\(rep?.pixelsHigh ?? 0) px; expected \(Int(size.width))x\(Int(size.height)) pt, \(pixels.0)x\(pixels.1) px")
            }
            await snapshot("dashboard-" + words[0])
            if words.count == 2 {
                let key = try find("#menu.orders", controlsFirst: true)
                guard key.identifier == "menu.orders", key.role.hasSuffix("Button"), key.enabled else {
                    throw PlaytestError("\(key.describe) is not an enabled #menu.orders key")
                }
                let returned = key.node.accessibilityPerformPress?() ?? false
                note("  one accessibility press on \(key.describe) returned \(returned); no click fallback")
                let deadline = Date().addingTimeInterval(timeout)
                while returned, requests.isEmpty, Date() < deadline, !Task.isCancelled { await pause(0.1) }
                if requests.isEmpty { throw PlaytestError("the Orders key press made no request (the press returned \(returned))") }
            }
        } catch {
            ok = fail("dashboard: \(error)")
        }
        // As the companion closes its popover before it acts on a request.
        window = driver.window
        host = driver.host
        viewport = driver.viewport
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        panel.orderOut(nil)
        panel.contentView = nil
        guard ok else { return false }
        guard reviews == 0 else { return fail("the dashboard asked to review an update") }
        guard requests == (words.count == 2 ? [true] : []) else {
            return fail("the dashboard asked to show the game \(requests.map { $0 ? "with Orders" : "without Orders" })")
        }
        guard words.count == 2 else { return true }
        note("  the dashboard asked for Orders; delivering it to window \(window.number)")
        if let close = try? find("#orders.close"), close.enabled {
            note("  this window's Orders desk is already open")
            return true
        }
        guard try await perform("press #orders.open"), try await perform("waitfor #orders.close") else { return false }
        note("  Orders desk open in window \(window.number) · reviewing orders \(store.isReviewingOrders)")
        return true
    }

    // MARK: Windows and captains

    /// Make window `index` the one the driver acts on and snapshots. Only that window reports
    /// itself key, in-process; AppKit's own key-window notifications are posted in this process
    /// so SwiftUI's `appearsActive` follows. No real window is focused and no app activates.
    private func select(_ index: Int) {
        guard windows.indices.contains(index) else { return }
        if windows.indices.contains(active) { windows[active].viewport = viewport }
        let previous = window
        active = index
        window = windows[index].window
        host = windows[index].host
        viewport = windows[index].viewport
        guard windows.count > 1, previous !== window else { return }
        for open in windows { open.window.isDriverTarget = open.window === window }
        if let previous, windows.contains(where: { $0.window === previous }) {
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: previous)
        }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }

    /// `window N` (1 or 2) acts on and snapshots window N from now on, opening window 2 (a
    /// second ContentView on the same store, 1140x780) the first time. `window 2 close` closes
    /// it as a window close would (its views disappear); window 1 never closes.
    private func windowAction(_ rest: String) async throws -> Bool {
        let words = rest.lowercased().split(separator: " ").map(String.init)
        guard let number = words.first.flatMap(Int.init), (1...2).contains(number),
              words.count == 1 || (words.count == 2 && words[1] == "close" && number == 2) else {
            return fail("window takes 1, 2 or `2 close`")
        }
        #if ORBIT_QA_CONSOLE_CONTROLS
        // The probe replaces the active window's content; `probe game` restores the active one.
        guard probe == nil else { return fail("close the probe (`probe game`) before switching or closing windows") }
        #endif
        if words.count == 2 {
            guard let index = windows.firstIndex(where: { $0.window.number == 2 }) else { return fail("window 2 is not open") }
            // Ending a SwiftUI alert or dialog from outside could run one of its actions.
            if windows[index].window.attachedSheet != nil {
                return fail("window 2 has a sheet up (an alert or dialog); answer it in window 2 before closing")
            }
            if active == index { select(0) }
            let closing = windows.remove(at: index)
            if active > index { active -= 1 }
            for open in windows { open.window.isDriverTarget = open.window === window }
            closing.window.orderOut(nil)
            closing.window.contentView = nil
            note("  closed window 2; acting on window 1")
            await pause(settle)
            return true
        }
        if let index = windows.firstIndex(where: { $0.window.number == number }) {
            select(index)
            note("  acting on window \(number)")
        } else {
            let opened = makeWindow(number: number)
            windows.append(opened)
            opened.window.orderBack(nil)
            select(windows.count - 1)
            note("  opened window \(number) on the same store; acting on it")
            await pause(settle + 0.6)
        }
        await pause(settle)
        return true
    }

    /// `captains` lists the library's active captain and saved roster; `captains == N` also
    /// requires N saved captains in all (active included). Library mode only.
    private func captainsAction(_ rest: String) throws -> Bool {
        guard let library else { return fail("captains needs `start library` as the first action") }
        let listing = try library.files.list(excluding: library.current)
        var lines = ["  active: " + (library.current.map { _ in
            store.state.captain.map { "\($0.license.name) (\($0.license.callsign))" } ?? "?" } ?? "none (license office)")]
        for captain in listing.captains {
            lines.append("  saved: \(captain.license.name) (\(captain.license.callsign)) · \(captain.location) · #captains.switch.\(captain.id.filename)")
        }
        if listing.unavailable > 0 { lines.append("  unavailable: \(listing.unavailable)") }
        let total = listing.captains.count + (library.current == nil ? 0 : 1)
        note(lines.joined(separator: "\n"))
        if !rest.isEmpty {
            guard rest.hasPrefix("=="), let expected = Int(rest.dropFirst(2).trimmingCharacters(in: .whitespaces)) else {
                return fail("captains takes nothing or `== N`")
            }
            guard total == expected else { return fail("\(total) captain(s), expected \(expected)") }
        }
        try onlyLibraryCaptains()
        return true
    }

    // MARK: Accessibility

    /// Two-state toggles: AX role CheckBox (SwiftUI switches, the console switch, checkboxes)
    /// reading 0 or 1. `press` treats them specially so one press never flips them twice.
    private func isToggle(_ element: Element) -> Bool {
        element.role == "CheckBox" && (element.rawValue == "0" || element.rawValue == "1")
    }

    /// Never clicked as a fallback: in-game dialog keys that announce "…, can’t be undone",
    /// and AppKit buttons marked destructive (alerts and confirmation dialogs in sheets).
    private func isDestructive(_ element: Element) -> Bool {
        let label = element.label.lowercased()
        if label.contains("can’t be undone") || label.contains("can't be undone") { return true }
        let object = unsafeBitCast(element.node, to: NSObject.self)
        if let button = object as? NSButton, button.hasDestructiveAction { return true }
        if let cell = object as? NSButtonCell, let button = cell.controlView as? NSButton, button.hasDestructiveAction { return true }
        return false
    }

    /// True once no visible element is this control any more (same role, identifier and label;
    /// anywhere in the window or its sheet, not just the query's first match), within `seconds`.
    private func vanished(_ original: Element, within seconds: Double) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            let same = elements().contains {
                $0.role == original.role && $0.identifier == original.identifier && $0.label == original.label
            }
            if !same { return true }
            await pause(0.05)
        } while Date() < deadline && !Task.isCancelled
        return false
    }

    /// `QUERY == VALUE` → (QUERY, VALUE); without ` == ` the value is nil.
    private func expectation(_ rest: String) throws -> (String, String?) {
        guard let range = rest.range(of: " == ", options: .backwards) else { return (rest, nil) }
        let query = rest[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let value = rest[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !value.isEmpty else { throw PlaytestError("expected QUERY == VALUE") }
        return (query, value)
    }

    /// The accessibility value of the same control now. The query is resolved again, since
    /// SwiftUI can replace the node; a match with another role or identifier counts as gone.
    private func currentValue(of original: Element, query: String, controlsFirst: Bool) -> String? {
        guard let now = try? find(query, controlsFirst: controlsFirst), now.role == original.role,
              now.identifier == original.identifier,
              !original.identifier.isEmpty || now.label == original.label else { return nil }
        return now.rawValue
    }

    /// Polls `currentValue` until `done` holds for a readable value or `seconds` pass. Returns
    /// the last value read (nil when the control was not found again).
    private func waitForValue(of original: Element, query: String, controlsFirst: Bool, within seconds: Double,
                              until done: (String) -> Bool) async -> String? {
        let deadline = Date().addingTimeInterval(seconds)
        var value = currentValue(of: original, query: query, controlsFirst: controlsFirst)
        while !(value.map(done) ?? false), Date() < deadline, !Task.isCancelled {
            await pause(0.05)
            value = currentValue(of: original, query: query, controlsFirst: controlsFirst)
        }
        return value
    }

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
        /// The accessibility value as read, even when it equals the label (`value` drops it then).
        let rawValue: String
        /// Found in the window's attached sheet (alerts, confirmation dialogs).
        let inSheet: Bool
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
        var inSheet = false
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
                                      selected: node.isAccessibilitySelected?() ?? false, range: range,
                                      rawValue: value, inSheet: inSheet))
            }
            for child in node.accessibilityChildren?() ?? [] { visit(child, depth: depth + 1) }
        }
        visit(host, depth: 0)
        // SwiftUI sheets, alerts and confirmation dialogs live in an attached sheet window.
        if let sheet = window.attachedSheet?.contentView {
            inSheet = true
            visit(sheet, depth: 0)
        }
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

    // MARK: Menus

    /// The AppKit pop-up button behind a SwiftUI `Menu` (or menu-style picker) element,
    /// found by hit-testing this window's own view tree at the element's centre.
    private func menuButton(for element: Element) -> NSPopUpButton? {
        guard element.frame.width > 0, element.frame.height > 0,
              let button = popUpButton(at: element.center) else { return nil }
        // The control under the point must be this element itself, not a neighbour.
        let node = unsafeBitCast(element.node, to: NSObject.self)
        return node === button || node === button.cell ? button : nil
    }

    private func popUpButton(at topLeft: CGPoint) -> NSPopUpButton? {
        guard let hit = window.contentView?.hitTest(windowPoint(topLeft)) else { return nil }
        var view: NSView? = hit
        for _ in 0..<5 {
            guard let current = view, current !== host else { return nil }
            if let button = current as? NSPopUpButton { return button }
            view = current.superview
        }
        return nil
    }

    /// Pressing or clicking a menu control starts AppKit's modal menu loop (for SwiftUI pickers
    /// a moment later), which would block the run until the watchdog: refuse, and say why.
    private func menuRefusal(_ element: Element, query: String) -> String? {
        if menuButton(for: element) != nil {
            return "\(element.describe) opens a menu; use `menu \(query)` to list or choose its items"
        }
        if ["MenuButton", "PopUpButton"].contains(element.role) {
            return "\(element.describe) opens a menu that has no AppKit menu before it is shown (e.g. a SwiftUI picker); the harness cannot choose from it"
        }
        return nil
    }

    /// Clicks never land on a menu control: AppKit would start its modal menu loop. That covers
    /// AppKit pop-up buttons and SwiftUI menus and pickers drawn without one (by their role).
    private func refuseMenu(at topLeft: CGPoint) throws {
        if popUpButton(at: topLeft) != nil { throw PlaytestError("that point is a menu control; use `menu QUERY` to list or choose its items") }
        if let control = elements().first(where: { $0.enabled && ["MenuButton", "PopUpButton"].contains($0.role) && $0.frame.contains(topLeft) }) {
            throw PlaytestError("that point is on \(control.describe), which opens a menu; use `menu QUERY` for AppKit menus")
        }
    }

    /// True when an AppKit pop-up button has keyboard focus, so space, return or arrows would open its menu.
    private func menuHasFocus() -> Bool {
        var responder = (window.attachedSheet ?? window).firstResponder as? NSView
        for _ in 0..<5 {
            guard let view = responder else { return false }
            if view is NSPopUpButton { return true }
            responder = view.superview
        }
        return false
    }

    /// `menu QUERY` lists the items of a menu control; `menu QUERY -> ITEM` chooses one,
    /// where ITEM is `#identifier` or an exact item title. The menu is never shown and no
    /// tracking loop runs: the harness tells the menu's own delegate that it will open
    /// (`menuWillOpen`, as AppKit does before showing it) so SwiftUI builds the real items,
    /// closes it again (`menuDidClose`), and then asks the menu to perform the chosen
    /// item's own action (`NSMenu.performActionForItem(at:)`), all inside this process.
    private func chooseFromMenu(_ rest: String) async throws {
        let parts = (" " + rest + " ").components(separatedBy: " -> ").map { $0.trimmingCharacters(in: .whitespaces) }
        guard (1...2).contains(parts.count), !parts[0].isEmpty else {
            throw PlaytestError("menu needs QUERY or QUERY -> ITEM")
        }
        let query = parts[0]
        let wanted = parts.count == 2 ? parts[1] : nil
        if let wanted, wanted.isEmpty { throw PlaytestError("menu QUERY -> ITEM needs an item") }
        let found = try find(query, controlsFirst: true)
        guard found.enabled else { throw PlaytestError("\(found.describe) is disabled or covered") }
        guard let button = menuButton(for: found), let menu = button.menu,
              button.window === window, button.isDescendant(of: host) else {
            if ["MenuButton", "PopUpButton"].contains(found.role), popUpButton(at: found.center) == nil {
                throw PlaytestError("\(found.describe) has no AppKit menu control at its centre (a SwiftUI picker or button-style menu has none, and `menu` cannot reach sheets; or it is covered or scrolled out of view: scroll first)")
            }
            throw PlaytestError("no menu control at the centre of \(found.describe) (not a menu, or covered or scrolled out of view: scroll first)")
        }
        guard !button.isHiddenOrHasHiddenAncestor, button.isEnabled else {
            throw PlaytestError("\(found.describe) is hidden or disabled")
        }
        let delegate = menu.delegate
        // The public NSMenuDelegate call AppKit makes before showing a menu: SwiftUI fills the menu on its
        // next view update. A layout pass of our own hosting view lets that update run while the window is
        // off screen. Wait, bounded by `timeout`; no menu is shown and nothing tracks the mouse.
        // A pull-down button's first item is its title and is never shown in the menu.
        let first = button.pullsDown ? 1 : 0
        func visible() -> [(offset: Int, element: NSMenuItem)] {
            Array(menu.items.enumerated().filter { $0.offset >= first && !$0.element.isHidden && !$0.element.isSeparatorItem }.prefix(200))
        }
        // Items left from an earlier open must not be used before SwiftUI refreshes them:
        // then keep updating for a short while (or until the items change) before reading.
        let earlier = visible().map { ObjectIdentifier($0.element) }
        delegate?.menuNeedsUpdate?(menu)
        delegate?.menuWillOpen?(menu)
        let deadline = Date().addingTimeInterval(timeout)
        let refreshed = Date().addingTimeInterval(earlier.isEmpty ? 0 : 0.3)
        repeat {
            host.needsLayout = true
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            await pause(0.05)
        } while (visible().isEmpty || (Date() < refreshed && visible().map { ObjectIdentifier($0.element) } == earlier))
            && Date() < deadline && !Task.isCancelled
        let items = visible()
        func describe(_ item: NSMenuItem) -> String {
            let id = item.accessibilityIdentifier()
            return "\"\(item.title)\"" + (id.isEmpty ? "" : " #\(id)") + (item.isEnabled ? "" : " disabled")
                + (item.hasSubmenu ? " (submenu)" : "")
        }
        guard !items.isEmpty else {
            delegate?.menuDidClose?(menu)
            throw PlaytestError("\(found.describe) has no items after \(timeout)s (\(menu.items.count) hidden, separators or title)")
        }
        guard let wanted else {
            delegate?.menuDidClose?(menu)
            note("  menu \(found.describe): \(items.count) item(s)")
            for (_, item) in items { note("    " + describe(item)) }
            await pause(settle)
            return
        }
        let matches = items.filter { _, item in
            wanted.hasPrefix("#") ? item.accessibilityIdentifier() == String(wanted.dropFirst()) : item.title == wanted
        }
        guard matches.count == 1, let (index, item) = matches.first else {
            delegate?.menuDidClose?(menu)
            let list = items.map { describe($0.element) }.joined(separator: ", ")
            throw PlaytestError("\(matches.isEmpty ? "no" : "\(matches.count)") items match '\(wanted)' in \(found.describe); items: \(list)")
        }
        guard item.isEnabled, !item.hasSubmenu, item.action != nil else {
            delegate?.menuDidClose?(menu)
            throw PlaytestError("\(describe(item)) cannot be chosen (disabled, a submenu, or no action)")
        }
        delegate?.menuDidClose?(menu)
        // Closing may let SwiftUI rebuild the menu: act only on the same item, wherever it is now.
        let current = menu.index(of: item)
        guard current >= 0, current < menu.numberOfItems, menu.items[current] === item, item.isEnabled else {
            throw PlaytestError("\(describe(item)) changed when the menu closed (index \(index)); nothing was chosen")
        }
        menu.performActionForItem(at: current)
        note("  chose \(describe(item)) from \(found.describe)")
        await pause(settle)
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
        var area = CGRect(origin: .zero, size: host.bounds.size)
        if parts.count > 1 {
            let found = try find(parts.dropFirst().joined(separator: " in "))
            guard !found.inSheet else {
                throw PlaytestError("\(found.describe) is in a sheet; clicks only reach the main window (under the sheet), so use `press`")
            }
            area = found.frame
        }
        func axis(_ v: Double, _ origin: CGFloat, _ length: CGFloat) -> CGFloat {
            v <= 1 ? origin + CGFloat(v) * length : origin + CGFloat(v)
        }
        let point = CGPoint(x: axis(numbers[0], area.minX, area.width), y: axis(numbers[1], area.minY, area.height))
        try refuseMenu(at: point)
        click(at: point)
        note("  clicked \(Int(point.x)),\(Int(point.y))")
    }

    /// `scroll DY [at X Y | in QUERY] [frontmost]`. Positive DY moves content up (reveals lower rows).
    /// The point is hit-tested in the frontmost layer there (the innermost attached sheet that
    /// contains it, else the window) and the innermost scrollable scroll view on that hit chain
    /// moves. Only when the chain has none does it fall back to the smallest scrollable view by
    /// area in that same layer; `frontmost` refuses that fallback.
    private func scroll(_ rest: String) throws {
        var rest = rest.trimmingCharacters(in: .whitespaces)
        var frontmost = false
        if rest.lowercased().hasSuffix(" frontmost") {
            frontmost = true
            rest = String(rest.dropLast(" frontmost".count)).trimmingCharacters(in: .whitespaces)
        }
        let parts = rest.split(separator: " ", maxSplits: 1).map(String.init)
        guard let dy = parts.first.flatMap(Double.init), dy.isFinite, abs(dy) <= 100_000 else {
            throw PlaytestError("scroll needs DY")
        }
        var target = CGPoint(x: host.bounds.width / 2, y: host.bounds.height / 2)
        if parts.count > 1 {
            let tail = parts[1]
            if tail.hasPrefix("in ") { target = try find(String(tail.dropFirst(3))).center }
            else if tail.hasPrefix("at ") {
                let words = tail.dropFirst(3).split(separator: " ")
                let n = words.compactMap { Double($0) }
                guard words.count == 2, n.count == 2, n.allSatisfy(\.isFinite) else {
                    throw PlaytestError("scroll at needs exactly X Y (then optionally 'frontmost')")
                }
                target = CGPoint(x: n[0] <= 1 ? n[0] * host.bounds.width : n[0],
                                 y: n[1] <= 1 ? n[1] * host.bounds.height : n[1])
            } else { throw PlaytestError("scroll takes 'at X Y' or 'in QUERY', then optionally 'frontmost'") }
        }
        func scrollable(_ sv: NSScrollView) -> Bool {
            !sv.isHiddenOrHasHiddenAncestor && (sv.documentView?.frame.height ?? 0) > sv.contentView.bounds.height + 1
        }
        // Sheets cover the window: the innermost one that contains the point is the frontmost layer.
        let main: NSWindow = window
        let screen = main.convertPoint(toScreen: windowPoint(target))
        var layers: [NSWindow] = [main]
        while let sheet = layers.last?.attachedSheet, layers.count < 8 { layers.append(sheet) }
        let layer: NSWindow = layers.reversed().first { $0.frame.contains(screen) } ?? main
        let place = layer === main ? "" : " in the sheet"
        guard let content: NSView = layer === main ? host : layer.contentView else {
            throw PlaytestError("the sheet at that point has no content view")
        }
        let local = layer.convertPoint(fromScreen: screen)
        let hitPoint: NSPoint = content.superview?.convert(local, from: nil) ?? local
        let hit: NSView? = content.hitTest(hitPoint)
        var chosen: NSScrollView?
        var method = "hit-tested"
        var view = hit
        while let current = view {
            if let sv = current as? NSScrollView, scrollable(sv) { chosen = sv; break }
            view = current.superview
        }
        var scrollViews: [NSScrollView] = []
        if chosen == nil {
            func collect(_ view: NSView) {
                if let s = view as? NSScrollView { scrollViews.append(s) }
                view.subviews.forEach(collect)
            }
            collect(content)
            let what = hit.map { "\(type(of: $0))" } ?? "nothing"
            if frontmost {
                throw PlaytestError("nothing scrollable on the hit-tested chain\(place) at that point (hit \(what)); without `frontmost` the smallest scrollable view by area there would move")
            }
            let containing: [NSScrollView] = scrollViews.filter { (sv: NSScrollView) -> Bool in
                scrollable(sv) && sv.convert(sv.bounds, to: nil).contains(local)
            }
            chosen = containing.min { (a: NSScrollView, b: NSScrollView) -> Bool in
                a.bounds.width * a.bounds.height < b.bounds.width * b.bounds.height
            }
            method = "smallest by area; nothing scrollable on the hit chain (hit \(what))"
        }
        if let sv = chosen, let document = sv.documentView {
            // Hit-testing sees AppKit views only. The game disables or hides covered content in
            // its accessibility tree, so the smallest enabled element at the point (containers
            // of the whole scroll view aside) must be inside the view that moves: its
            // accessibility parents must reach it. Otherwise that view is probably covered.
            if layer === main || layer === main.attachedSheet {
                let frame = toWindow(layer.convertToScreen(sv.convert(sv.bounds, to: nil)))
                let atPoint = elements().filter {
                    $0.enabled && $0.inSheet == (layer !== main) && $0.frame.contains(target)
                        && !$0.frame.insetBy(dx: -1, dy: -1).contains(frame)
                }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
                if let control = atPoint, !isInside(control, sv) {
                    let message = "\(control.describe) at that point is not inside the \(type(of: sv)) that would move "
                        + "[\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))]; it may be covered"
                    if frontmost { throw PlaytestError(message) }
                    note("  warning: " + message)
                }
            }
            let clip = sv.contentView
            var origin = clip.bounds.origin
            let maxY = max(0, document.frame.height - clip.bounds.height)
            origin.y = document.isFlipped ? min(maxY, max(0, origin.y + dy)) : min(maxY, max(0, origin.y - dy))
            let before = clip.bounds.origin.y
            clip.scroll(to: origin)
            sv.reflectScrolledClipView(clip)
            let box = sv.convert(sv.bounds, to: nil)
            note("  scrolled \(type(of: sv))\(place) \(Int(box.width))x\(Int(box.height)) to y=\(Int(origin.y)) of \(Int(maxY)) (\(method))")
            if dy != 0, clip.bounds.origin.y == before { throw PlaytestError("scroll view is already at its limit") }
            return
        }
        throw PlaytestError("no scrollable view at that point\(place) (\(scrollViews.count) scroll views there)")
    }

    /// True if `scrollView` is among the element's accessibility parents.
    private func isInside(_ element: Element, _ scrollView: NSScrollView) -> Bool {
        var object: NSObject? = unsafeBitCast(element.node, to: NSObject.self)
        for _ in 0..<80 {
            guard let current = object else { return false }
            if current === scrollView { return true }
            guard current.responds(to: Selector(("accessibilityParent"))) else { return false }
            object = axNode(current).accessibilityParent?() as? NSObject
        }
        return false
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
        // A focused menu control opens its modal menu on space, return or arrows.
        if ["space", "return", "enter", "up", "down", "left", "right", " "].contains(name),
           flags.isDisjoint(with: [.command, .control]), menuHasFocus() {
            throw PlaytestError("a menu control has keyboard focus and `key \(spec)` would open it; use `menu QUERY` to list or choose its items")
        }
        send(keyCode: code, characters: characters, modifiers: flags)
    }

    /// `appescape`: Escape down and up through `NSApp.sendEvent`, the way the keyboard reaches
    /// the app, so local event monitors (`NSEvent.addLocalMonitorForEvents`) see it before any
    /// key equivalent. Both events name the harness window (or its sheet) and are dispatched in
    /// this process only: nothing is posted to the system, no other app is reached and the app
    /// stays inactive. Refused when AppKit's key window is another window, which would get it,
    /// and while a second driver window is open: an Escape no monitor takes goes through
    /// AppKit's app-wide key-equivalent pass, which could then answer in the other window.
    private func appEscape() throws {
        let target: NSWindow = window.attachedSheet ?? window
        guard windows.count == 1 else {
            throw PlaytestError("appescape needs a single driver window; close window 2 first (`window 2 close`)")
        }
        if let key = NSApp.keyWindow, key !== target {
            throw PlaytestError("appescape: the app's key window is \(type(of: key)) #\(key.windowNumber), not the harness \(target === window ? "window" : "sheet"); NSApp would deliver Escape there")
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: target.windowNumber, context: nil,
                                               characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                               isARepeat: false, keyCode: 53) else {
                throw PlaytestError("appescape: could not make the Escape event")
            }
            NSApp.sendEvent(event)
        }
        note("  Escape down and up through NSApp.sendEvent to the harness \(target === window ? "window \(window.number)" : "sheet") (app key window: \(NSApp.keyWindow.map { $0 === target ? "this one" : "#\($0.windowNumber)" } ?? "none"))")
    }

    private func send(keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) {
        let shifted = modifiers.contains(.shift) ? characters.uppercased() : characters
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil,
                                               characters: shifted, charactersIgnoringModifiers: characters,
                                               isARepeat: false, keyCode: keyCode) else { continue }
            let target: NSWindow = window.attachedSheet ?? window
            if type == .keyDown, target.performKeyEquivalent(with: event) {
                note("  key equivalent handled")
                return
            }
            target.sendEvent(event)
        }
    }

    // MARK: Evidence

    func snapshot(_ name: String) async {
        guard host != nil, store != nil else { return }
        snapCount += 1
        let base = String(format: "%02d-", snapCount) + name.replacingOccurrences(of: " ", with: "-")
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            let png = rep.representation(using: .png, properties: [:])
            do {
                try png?.write(to: output.appendingPathComponent(base + ".png"))
            } catch {
                // Before viewports this was ignored; a pinned viewport must leave its image.
                if viewport != nil { fail("snapshot \(base) could not be written: \(error)") }
            }
            if viewport != nil, png == nil { fail("snapshot \(base) could not be encoded as PNG") }
            if let viewport {
                // With a pinned viewport, the image must be exactly that size at the backing scale.
                let report = viewportReport()
                let scale = window.backingScaleFactor
                let pixels = (Int((viewport.width * scale).rounded()), Int((viewport.height * scale).rounded()))
                note("  image \(rep.pixelsWide)x\(rep.pixelsHigh) px · " + report.text)
                if !report.ok || rep.pixelsWide != pixels.0 || rep.pixelsHigh != pixels.1 {
                    fail("snapshot \(base) is \(rep.pixelsWide)x\(rep.pixelsHigh) px, expected \(pixels.0)x\(pixels.1): " + report.text)
                }
            }
        } else if viewport != nil {
            fail("snapshot \(base) could not render the viewport")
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
        log?.write(Data((text + "\n").utf8))
        FileHandle.standardError.write(Data(("[playtest] " + text.replacingOccurrences(of: "\n", with: "\n[playtest] ") + "\n").utf8))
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
    @objc optional func accessibilityParent() -> Any?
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
    /// Set only by `viewport`: AppKit then keeps the requested frame instead of fitting
    /// it to a display. `nil` (the default, and after `size`) keeps AppKit's behaviour.
    var exactContentSize: NSSize?
    /// The driver's window number (1 or 2; 3 for the `dashboard` panel, which is never a driver window).
    var number = 1
    /// With two windows, only the one the driver acts on reports itself key.
    var isDriverTarget = true

    override var isKeyWindow: Bool { isDriverTarget }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        exactContentSize == nil ? super.constrainFrameRect(frameRect, to: screen) : frameRect
    }
}

/// One driver window: its own hosting view (own ContentView, navigation and dialogs) and viewport.
@MainActor
private struct DriverWindow {
    let window: PlaytestWindow
    let host: NSHostingView<AnyView>
    var viewport: NSSize?
}

/// SpaceTraderApp's window content: every window follows the library's store, and a new
/// store (another captain) gives the window a new identity, so per-window state starts over.
private struct LibraryWindowContent: View {
    let library: CaptainLibrary

    var body: some View {
        ContentView(store: library.store, captains: library)
            .id(ObjectIdentifier(library.store))
            .frame(minWidth: 600, minHeight: 540)
    }
}

/// `variant` overrides for the SwiftUI environment. `nil` leaves the system's value.
@MainActor
private final class PlaytestVariants: ObservableObject {
    @Published var contrast: ColorSchemeContrast?
    @Published var reduceMotion: Bool?

    var label: String {
        let contrast = self.contrast.map { $0 == .increased ? "increased" : "standard" } ?? "system"
        let motion = reduceMotion.map { $0 ? "reduced" : "full" } ?? "system"
        return "contrast \(contrast), motion \(motion)"
    }
}

/// Wraps the shown content. Each override is applied only when set; the underscored keys are
/// SwiftUI's writable forms of `colorSchemeContrast` and `accessibilityReduceMotion`.
private struct PlaytestRoot<Content: View>: View {
    @ObservedObject var variants: PlaytestVariants
    let content: Content

    var body: some View {
        let contrast = variants.contrast, reduceMotion = variants.reduceMotion
        content
            .transformEnvironment(\._colorSchemeContrast) { if let contrast { $0 = contrast } }
            .transformEnvironment(\._accessibilityReduceMotion) { if let reduceMotion { $0 = reduceMotion } }
    }
}

#if ORBIT_QA_CONSOLE_CONTROLS
/// What the probe's controls did to their bindings: each real change counts once.
@MainActor
private final class ConsoleProbeModel: ObservableObject {
    @Published var on = false { didSet { if on != oldValue { flips += 1 } } }
    @Published var value = 4 { didSet { if value != oldValue { steps += 1 } } }
    @Published var locked = 3 { didSet { if locked != oldValue { lockedSteps += 1 } } }
    private(set) var flips = 0
    private(set) var steps = 0
    private(set) var lockedSteps = 0
}

/// The game's own console switch and ConsoleStepper on a harness-owned panel, as the game's
/// ConsoleControlTests mounts them, plus the environment values the variants set.
private struct ConsoleProbe: View {
    @ObservedObject var model: ConsoleProbeModel
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Harness probe · the game's console switch and stepper").font(.headline)
            Toggle("Probe switch", isOn: $model.on).toggleStyle(.console)
                .accessibilityIdentifier("probe.switch")
            ConsoleStepper("Probe stepper", value: $model.value, in: 0...7, step: 2) { "\($0) units" }
                .accessibilityIdentifier("probe.stepper")
            ConsoleStepper("Probe locked", value: $model.locked, in: 0...6).disabled(true)
                .accessibilityIdentifier("probe.locked")
            Text("contrast \(contrast == .increased ? "increased" : "standard") · motion \(reduceMotion ? "reduced" : "full")")
                .accessibilityIdentifier("probe.environment")
        }
        .frame(width: 420, alignment: .leading)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(PortPalette.ink)
        .background(PortPalette.deepSteel)
    }
}
#endif

private struct PlaytestError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
#endif
