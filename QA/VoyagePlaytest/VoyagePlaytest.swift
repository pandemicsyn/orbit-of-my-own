// Opt-in native playtest harness. Not part of any build target in the repository:
// QA/VoyagePlaytest/run.sh copies a source tree to a temporary folder, adds this
// file to SpaceTraderTests there and runs only this suite with SILENT_PREVIEW.
//
// It hosts the real ContentView in an NSHostingView inside an off-screen window,
// against a disposable career in a temporary CaptainFiles folder and defaults suite:
// seed 31, ownName Pipit licensed at Ceres (or a harness-exported fixture), a fixed
// wall clock and no running game clock. Actions are read from a plaintext script
// (see README.md) and drive the UI with in-process accessibility presses and
// synthesized AppKit events. No OS automation permission is required.
//
// Build conditions set by run.sh from the source tree it copies:
//   ORBIT_QA_VOYAGE_DRAFTS  GameStore takes a VoyageDraftArchive (shared voyage plan)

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
    /// The only captain the harness signs, exports or imports.
    static func license() -> CaptainLicense? {
        guard var license = GameContent.newCareer.catalog.registry?.draft() else { return nil }
        license.origin = .ownName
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
    // Set by start(); every action runs after a successful start.
    private var store: GameStore!
    private var window: NSWindow!
    private var host: NSHostingView<AnyView>!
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
        // For run.sh only: where the evidence is, and which process to report if it hangs.
        FileHandle.standardError.write(Data("ORBIT_PLAYTEST_PID \(ProcessInfo.processInfo.processIdentifier)\n".utf8))
    }

    func finish() {
        try? log?.close()
        log = nil
        window?.orderOut(nil)
        window?.contentView = nil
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
    private func makeStore(rate: Int64?) -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = Fixture.seed
        #if ORBIT_QA_VOYAGE_DRAFTS
        let game = GameStore(scenario: scenario, repository: nil, clock: clock,
                             guide: PortGuide(defaults: defaults, captain: slot.id), captainSlot: slot,
                             drafts: defaults.map { VoyageDraftArchive(defaults: $0, captain: slot.id) },
                             gameSecondsPerRealSecond: rate)
        #else
        let game = GameStore(scenario: scenario, repository: nil, clock: clock,
                             guide: PortGuide(defaults: defaults, captain: slot.id), captainSlot: slot,
                             gameSecondsPerRealSecond: rate)
        #endif
        let files = files, slot = slot
        game.registerCaptain = { try files.create($0, in: slot) }
        return game
    }

    /// The game's launch path: the selected captain's save from CaptainFiles,
    /// reconciled against the wall clock and checkpointed. Never signs.
    private func launch(rate: Int64?) throws -> GameStore {
        let (selected, saved) = try files.startup()
        guard selected == slot, let saved else { throw PlaytestError("the run's captain is not the selected save") }
        let game = makeStore(rate: rate)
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

    private func start(_ env: [String: String]) throws {
        guard let defaults else { throw PlaytestError("could not open the run's defaults suite") }
        if let fixture = env["ORBIT_PLAYTEST_FIXTURE"] {
            try importFixture(fixture, env: env, defaults: defaults)
        } else {
            let fresh = makeStore(rate: 0)
            guard let license = Fixture.license() else { fresh.retire(); throw PlaytestError("no captain registry") }
            guard fresh.send(.signLicense(license)).wasAccepted, !fresh.needsLicense, fresh.canSave else {
                fresh.retire()
                throw PlaytestError("the license was refused or not saved")
            }
            store = fresh
            try onlyThisCaptain()
            guard try files.selected() == slot, try files.load(slot)?.state == fresh.state else {
                throw PlaytestError("signing did not save the run's captain")
            }
            note("signed a new ownName captain · seed 31 · \(conditionsLabel)")
        }
        note(stateSummary())

        // Keep the test host out of the Dock, the app switcher and the user's way.
        NSApp.setActivationPolicy(.accessory)
        // SwiftUI only builds its accessibility tree for an assistive client. Ask
        // for it in-process before the first render; no system permission is involved.
        NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        host = NSHostingView(rootView: view(for: store))
        window = PlaytestWindow(contentRect: NSRect(x: 0, y: 0, width: 1_140, height: 780),
                                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "Orbit voyage playtest"
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        // Off every screen: never visible, never under the pointer.
        let right = NSScreen.screens.map(\.frame.maxX).max() ?? 0
        window.setFrameOrigin(NSPoint(x: right + 4_000, y: 0))
        // The host app's own launch window (an empty license office in the
        // isolated container) is hidden, not closed.
        for other in NSApp.windows where other !== window && other.isVisible { other.orderOut(nil) }
        window.orderBack(nil)
        window.makeKey()
        NSApp.deactivate()
    }

    private var conditionsLabel: String { conditions.isEmpty ? "baseline build" : conditions.joined(separator: " ") }

    private func view(for game: GameStore) -> AnyView {
        AnyView(ContentView(store: game).id(ObjectIdentifier(game)))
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
    private func reload(awayHours: Int?) async throws {
        try checkpoint()
        let before = store.state
        let guide = store.guide.enabled
        #if ORBIT_QA_VOYAGE_DRAFTS
        let drafts = store.voyage.drafts
        #endif
        store.retire()
        var expected = before
        if let hours = awayHours {
            clock.set(clock.nowUnixSeconds() + Int64(hours) * 3_600)
            // The catch-up store is never shown, so its clock never starts.
            let away = try launch(rate: nil)
            expected = away.state
            let days = Double(away.state.currentTime.elapsedSeconds - before.currentTime.elapsedSeconds) / 86_400
            note(String(format: "  %dh away: +%.2f game days · ", hours, days) + (away.persistenceNotice?.message ?? "no notice"))
            away.retire()
        }
        let next = try launch(rate: 0)
        guard next.state == expected else {
            next.retire()
            throw PlaytestError("the reloaded game differs from the checkpoint · was \(summary(expected)) · now \(summary(next.state))")
        }
        guard let was = before.captain, let now = next.state.captain, now.license == was.license,
              now.issued == was.issued, next.state.worldSeed == before.worldSeed else {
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
        store = next
        next.startClock() // As CaptainLibrary.replace does; at rate 0 game time stays put.
        host.rootView = view(for: next)
        #if ORBIT_QA_VOYAGE_DRAFTS
        note(awayHours == nil ? "  reloaded from the save; state, guide and drafts unchanged" : "  reopened from the save")
        #else
        note(awayHours == nil ? "  reloaded from the save; state and guide unchanged" : "  reopened from the save")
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

    private func summary(_ state: GameState) -> String {
        String(format: "day %.2f cr %d", Double(state.currentTime.elapsedSeconds) / 86_400, state.player.credits)
    }

    // MARK: Script

    func run(_ script: String, env: [String: String]) async {
        do {
            try start(env)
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
            do { ok = try await perform(line) } catch { fail("\(line): \(error)"); ok = false }
            if !ok {
                await snapshot("failure-step\(step)")
                note("stopped at step \(step)")
                return
            }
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
            // Opening a menu runs AppKit's modal tracking loop, which would block the run.
            if let refusal = menuRefusal(found, query: rest) { return fail(refusal) }
            var pressed = found.node.accessibilityPerformPress?() ?? false
            if !pressed, found.frame.width > 0 { try refuseMenu(at: found.center); click(at: found.center); pressed = true; note("  press fell back to a click") }
            note("  pressed \(found.describe)")
            await pause(settle)
            return pressed || fail("could not press \(rest)")
        case "tap":
            let found = try find(rest, controlsFirst: true)
            guard found.enabled else { return fail("\(found.describe) is disabled or covered") }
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
            let (count, query) = leadingCount(rest)
            let found = try find(query)
            for _ in 0..<count {
                let done = verb.lowercased() == "increment" ? found.node.accessibilityPerformIncrement?()
                    : found.node.accessibilityPerformDecrement?()
                guard done == true else { return fail("\(found.describe) did not \(verb.lowercased())") }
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
            if rest.contains(" "), menuHasFocus() {
                return fail("a menu control has keyboard focus and a space would open it; use `menu QUERY`")
            }
            for character in rest { send(keyCode: 0, characters: String(character), modifiers: []) }
            await pause(settle)
        case "snap", "snapshot":
            await snapshot(rest.isEmpty ? "snap" : rest)
        case "controls", "dump":
            note(controlList(filter: rest.isEmpty ? nil : rest))
        case "menu":
            try await chooseFromMenu(rest)
        case "state":
            note(stateSummary())
        case "reload":
            guard rest.isEmpty else { return fail("reload takes no arguments") }
            try await reload(awayHours: nil)
        case "reopen":
            guard let hours = Int(rest), (1...8_760).contains(hours) else { return fail("reopen needs whole HOURS, 1-8760") }
            try await reload(awayHours: hours)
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
        let area = parts.count > 1 ? try find(parts.dropFirst().joined(separator: " in ")).frame
            : CGRect(origin: .zero, size: host.bounds.size)
        func axis(_ v: Double, _ origin: CGFloat, _ length: CGFloat) -> CGFloat {
            v <= 1 ? origin + CGFloat(v) * length : origin + CGFloat(v)
        }
        let point = CGPoint(x: axis(numbers[0], area.minX, area.width), y: axis(numbers[1], area.minY, area.height))
        try refuseMenu(at: point)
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
        throw PlaytestError("no scrollable view at that point (\(scrollViews.count) scroll views in the window)")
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
