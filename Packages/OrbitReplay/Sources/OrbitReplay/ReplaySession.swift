import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics

/// Bundled base content a trace can name. A trace never carries a catalog,
/// only pins for authored packs; the base comes from the build replaying it.
public enum ReplayContent {
    public static let scenarios = ["coreLoop", "newCareer"]

    public static func scenario(named name: String) throws -> GameScenario {
        switch name {
        case "coreLoop": GameContent.coreLoop
        case "newCareer": GameContent.newCareer
        default:
            throw ReplayError.missingContent("This build has no base scenario “\(name)”. Known: \(scenarios.joined(separator: ", ")).")
        }
    }

    public static func digest(of catalog: GameCatalog) throws -> String {
        try CanonicalJSON.digest(catalog)
    }
}

/// A fixed wall clock: the trace's clock input.
struct PinnedClock: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

/// Replays steps through the production command handler, save repository
/// and offline reconciler. Nothing here edits a `GameState` directly.
///
/// Checkpoints are written to a private temporary directory that is removed
/// with the session. A session never reads or writes a player's saves.
public final class ReplaySession {
    /// Paths projected into every `StateFingerprint.summary`. A path the
    /// engine does not write is recorded as `null`.
    public static let summaryPaths = [
        "currentTime", "player.credits", "player.currentStation", "player.activeShip", "player.ownedShips",
        "activeJourney", "passage", "tender", "savedOrders", "ledger.cash", "ledger.completedJobs",
    ]

    public let start: ReplayStart
    public private(set) var state: GameState
    public private(set) var catalog: GameCatalog
    public private(set) var wallClock: Int64
    public let base: GameCatalog
    public let baseDigest: String
    let handler: any GameCommandHandling
    private let directory: URL

    /// The production handler, as `GameStore` builds it.
    public static func productionHandler() -> any GameCommandHandling {
        CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
    }

    /// Open `start` exactly as the app opens a new or saved career. Tests
    /// may pass another `handler` to stand in for a changed engine.
    public init(start: ReplayStart, strictContent: Bool = false,
                handler: any GameCommandHandling = ReplaySession.productionHandler()) throws {
        self.start = start
        self.handler = handler
        base = try ReplayContent.scenario(named: start.scenario).catalog
        do { baseDigest = try ReplayContent.digest(of: base) } catch {
            throw ReplayError.missingContent("This build's base catalog cannot be digested: \(ReplayError.describe(error))")
        }
        if strictContent, baseDigest != start.content.baseCatalog {
            throw ReplayError.contentChanged(recorded: start.content.baseCatalog, current: baseDigest)
        }
        guard start.envelope.schemaVersion == SaveEnvelope.currentSchemaVersion else {
            throw ReplayError.restoreFailed("The start save uses save schema \(start.envelope.schemaVersion); this engine reads schema \(SaveEnvelope.currentSchemaVersion).")
        }
        switch start.launch {
        case .newCareer:
            // As `GameStore` starts a new career: the pinned scenario state
            // with this build's bundled catalog, packs included. If those
            // packs differ from the pins, the base digests differ too and
            // every comparison reports that the content changed.
            state = start.envelope.state
            catalog = base
        case .restore:
            let restored: OfflineReconciliationSummary
            do {
                restored = try OfflineReconciler(clock: PinnedClock(seconds: start.wallClock))
                    .reconcile(start.envelope, catalog: base, commandHandler: handler)
            } catch OfflineReconciliationError.commandRejected(let rejection) {
                throw ReplayError.restoreFailed(rejection.message)
            } catch {
                throw ReplayError.restoreFailed("The offline reconciler refused the start save.")
            }
            guard restored.advancedGameSeconds == 0 else {
                throw ReplayError.restoreFailed("Restoring the start save advanced the clock.")
            }
            state = restored.state
            catalog = restored.catalog
        }
        wallClock = start.wallClock
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbit-replay-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        } catch {
            throw ReplayError.io("Could not create a scratch directory for checkpoints.")
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Set when a relaunch could not reopen the career. The app would not
    /// continue that career, so no later step can run.
    public private(set) var halted: String?

    public func engineStamp(label: String?) -> EngineStamp {
        EngineStamp(label: label, saveSchemaVersion: SaveEnvelope.currentSchemaVersion, baseCatalog: baseDigest)
    }

    /// Apply one step. Game failures are outcomes; only a broken harness or
    /// trace, or a step after `halted`, throws.
    public func perform(_ step: ReplayStep) throws -> StepOutcome {
        if let halted { throw ReplayError.stopped(halted) }
        switch step.action {
        case .command(let recorded): return try run(recorded)
        case .reload(let input): return try reload(input)
        }
    }

    /// The engine command a step sends from the current state.
    public func command(for recorded: ReplayCommand) throws -> GameCommand {
        try recorded.command(in: state, catalog: catalog)
    }

    private func run(_ recorded: ReplayCommand) throws -> StepOutcome {
        let command: GameCommand
        do {
            command = try self.command(for: recorded)
        } catch let rejection as CommandRejection {
            return try outcome(.unquotable(rejection: rejection))
        } catch let error as ReplayError {
            throw error
        } catch {
            throw ReplayError.io("Quoting `\(recorded.name)` failed: \(ReplayError.describe(error))")
        }
        let transition = handler.transition(for: command, from: state, catalog: catalog)
        switch transition.result {
        case .accepted(let receipt):
            state = transition.state
            return try outcome(.accepted(receipt: receipt), report: transition.report)
        case .rejected(let rejection):
            return try outcome(.rejected(rejection: rejection), report: transition.report)
        }
    }

    private func reload(_ input: ReloadInput) throws -> StepOutcome {
        guard input.awaySeconds >= 0 else { throw ReplayError.malformed("Reload times cannot be negative.") }
        let (later, overflow) = wallClock.addingReportingOverflow(input.awaySeconds)
        guard !overflow else { throw ReplayError.malformed("The reload moves the wall clock past its range.") }
        let repository = JSONSaveRepository(fileURL: directory.appendingPathComponent("checkpoint.json"))
        let loaded: SaveEnvelope
        do {
            try repository.save(SaveEnvelope(savedAtUnixSeconds: wallClock, state: state, catalog: catalog))
            guard case .loaded(let envelope) = try repository.load() else {
                return try halt(.reloadFailed(reason: "missing checkpoint"))
            }
            loaded = envelope
        } catch let error as SaveRepositoryError {
            return try halt(.reloadFailed(reason: Self.name(of: error)))
        }
        wallClock = later
        do {
            let summary = try OfflineReconciler(
                clock: PinnedClock(seconds: later),
                gameSecondsPerRealSecond: input.gameSecondsPerRealSecond,
                maxOfflineGameSeconds: input.maxOfflineGameSeconds
            ).reconcile(loaded, catalog: base, commandHandler: handler)
            let catalogChanged = summary.catalog != catalog
            state = summary.state
            catalog = summary.catalog
            return try outcome(.reloaded(summary: ReloadSummary(
                elapsedRealSeconds: summary.elapsedRealSeconds, advancedGameSeconds: summary.advancedGameSeconds,
                wasCapped: summary.wasCapped, catalog: catalogChanged ? try ReplayContent.digest(of: catalog) : nil
            )), report: summary.report)
        } catch OfflineReconciliationError.commandRejected(let rejection) {
            return try halt(.reloadRejected(rejection: rejection))
        } catch OfflineReconciliationError.invalidConfiguration {
            return try halt(.reloadFailed(reason: "invalidConfiguration"))
        }
    }

    /// At launch the app offers a new career rather than continuing one it
    /// could not reopen (`CareerCheckpoints.restore`). Record the failure
    /// with the last state, then stop.
    private func halt(_ result: StepResult) throws -> StepOutcome {
        let recorded = try outcome(result)
        halted = "The relaunch could not reopen the career, so the app would not continue it."
        return recorded
    }

    private static func name(of error: SaveRepositoryError) -> String {
        switch error {
        case .corruptData: "corruptData"
        case .unsupportedSchemaVersion(let found, let supported): "unsupportedSchemaVersion(\(found), \(supported))"
        case .readFailed: "readFailed"
        case .encodingFailed: "encodingFailed"
        case .writeFailed: "writeFailed"
        case .recoveryFailed: "recoveryFailed"
        }
    }

    private func outcome(_ result: StepResult, report: SimulationReport = SimulationReport()) throws -> StepOutcome {
        StepOutcome(result: result, events: report.arrivals, notices: report.notices, settlements: report.settlements,
                    state: try fingerprint())
    }

    public func readableState() throws -> JSONNode {
        try CanonicalJSON.node(state, mode: .readable)
    }

    public func fingerprint() throws -> StateFingerprint {
        try Self.fingerprint(of: readableState())
    }

    static func fingerprint(of node: JSONNode) -> StateFingerprint {
        guard case .object(let members) = node else {
            return StateFingerprint(digest: CanonicalJSON.digest(node), sections: [:], summary: [:])
        }
        return StateFingerprint(
            digest: CanonicalJSON.digest(node),
            sections: members.mapValues(CanonicalJSON.digest),
            summary: Dictionary(uniqueKeysWithValues: summaryPaths.map { ($0, node.value(at: $0) ?? .null) })
        )
    }
}

/// Replay a whole trace with this build's engine.
public enum Replayer {
    public static func run(_ trace: ReplayTrace, label: String?, keepStates: Bool = false, strictContent: Bool = false,
                           handler: any GameCommandHandling = ReplaySession.productionHandler()) throws -> ReplayRun {
        try run(LoadedTrace(trace: trace, digest: trace.digest(), stepCount: trace.steps.count, unreadable: nil),
                label: label, keepStates: keepStates, strictContent: strictContent, handler: handler)
    }

    /// A step this build cannot read, or that breaks the harness, stops the
    /// run there with `failure` set; earlier outcomes are kept.
    public static func run(_ loaded: LoadedTrace, label: String?, keepStates: Bool = false, strictContent: Bool = false,
                           handler: any GameCommandHandling = ReplaySession.productionHandler()) throws -> ReplayRun {
        let trace = loaded.trace
        let session = try ReplaySession(start: trace.start, strictContent: strictContent, handler: handler)
        let start: StateFingerprint
        let startState: JSONNode?
        do {
            start = try session.fingerprint()
            startState = keepStates ? try session.readableState() : nil
        } catch let error as ReplayError {
            throw error
        } catch {
            throw ReplayError.restoreFailed("The start state cannot be read: \(ReplayError.describe(error))")
        }
        var run = ReplayRun(engine: session.engineStamp(label: label), trace: loaded.digest,
                            start: start, outcomes: [], states: keepStates ? [] : nil, startState: startState)
        for (index, step) in trace.steps.enumerated() {
            if let halted = session.halted {
                run.failure = "Stopped before step \(index) (\(step.name)): \(halted)"
                return run
            }
            do {
                let outcome = try session.perform(step)
                let state = keepStates ? try session.readableState() : nil
                run.outcomes.append(outcome)
                if let state { run.states?.append(state) }
            } catch {
                run.failure = "Step \(index) (\(step.name)): \(ReplayError.describe(error))"
                return run
            }
        }
        if let unreadable = loaded.unreadable {
            run.failure = "Step \(unreadable.index) cannot be read by this build. \(unreadable.reason)"
        }
        return run
    }
}
