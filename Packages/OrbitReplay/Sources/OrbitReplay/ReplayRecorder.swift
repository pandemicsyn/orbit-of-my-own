import Foundation
import GameContent
import GameCore
import GamePersistence

/// Records a disposable career while it plays: wrap a sequence of real
/// `GameCommand`s, relaunches and absences, then write the trace.
///
/// ```swift
/// let recorder = try ReplayRecorder(title: "Ceres water run", scenario: "newCareer")
/// try recorder.send(.signLicense(license))
/// try recorder.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship))
/// try recorder.reload(away: 8 * 3_600)
/// try recorder.trace(label: "beta 23").encoded().write(to: url)
/// ```
///
/// Each command is applied through the production handler exactly once.
/// A command is refused, without being applied, when its stored form would
/// not decode to the identical `GameCommand` against the same state.
public final class ReplayRecorder {
    public let title: String
    public let session: ReplaySession
    public private(set) var steps: [ReplayStep] = []
    public private(set) var outcomes: [StepOutcome] = []
    private let startFingerprint: StateFingerprint

    public var state: GameState { session.state }
    public var catalog: GameCatalog { session.catalog }

    /// Clock input for new traces: 2026-12-23 00:00:00 UTC.
    public static let defaultWallClock: Int64 = 1_798_243_200

    /// Start from a bundled scenario. `prepare` may set up the disposable
    /// starting state, e.g. its world seed, before it is pinned.
    public convenience init(
        title: String, scenario: String, wallClock: Int64 = ReplayRecorder.defaultWallClock,
        prepare: (inout GameState) -> Void = { _ in }
    ) throws {
        let content = try ReplayContent.scenario(named: scenario)
        var state = content.initialState
        prepare(&state)
        let envelope = SaveEnvelope(savedAtUnixSeconds: wallClock, state: state, catalog: content.catalog)
        try self.init(title: title, start: ReplayStart(
            scenario: scenario, launch: .newCareer, envelope: envelope,
            content: ContentStamp(baseCatalog: try ReplayContent.digest(of: content.catalog), pins: content.catalog.contentPacks)
        ))
    }

    /// Start from a disposable save envelope, for example a copy of a career
    /// made for testing. The envelope is pinned in the trace as given.
    public init(title: String, start: ReplayStart) throws {
        guard title.count <= 200 else { throw ReplayError.malformed("Use a title of at most 200 characters.") }
        self.title = title
        session = try ReplaySession(start: start)
        startFingerprint = try session.fingerprint()
    }

    /// Apply `command` and record it with its outcome. Rejected commands are
    /// recorded too: a failure is an outcome worth comparing.
    @discardableResult
    public func send(_ command: GameCommand, note: String? = nil) throws -> StepOutcome {
        let stored = try ReplayCommand(command, state: state, catalog: catalog)
        let decoded = try JSONDecoder().decode(ReplayCommand.self, from: CanonicalJSON.data(stored, pretty: false))
        guard decoded == stored else {
            throw ReplayError.unrecordable("`\(stored.name)` does not read back identically.")
        }
        let replayed: GameCommand
        do {
            replayed = try session.command(for: decoded)
        } catch let rejection as CommandRejection {
            throw ReplayError.unrecordable("`\(stored.name)` cannot be quoted again: \(rejection.message)")
        }
        guard replayed == command else {
            throw ReplayError.unrecordable("`\(stored.name)` carries terms that differ from a live quote. Quote it again before sending.")
        }
        return try record(ReplayStep(.command(decoded), note: note))
    }

    /// Save, quit and relaunch after `seconds` of real time away.
    @discardableResult
    public func reload(away seconds: Int64 = 0, gameSecondsPerRealSecond: Int64? = nil,
                       maxOfflineGameSeconds: Int64? = nil, note: String? = nil) throws -> StepOutcome {
        try record(ReplayStep(.reload(ReloadInput(awaySeconds: seconds, gameSecondsPerRealSecond: gameSecondsPerRealSecond,
                                                  maxOfflineGameSeconds: maxOfflineGameSeconds)), note: note))
    }

    /// Record an already stored step, e.g. from a hand-written steps file.
    @discardableResult
    public func record(_ step: ReplayStep) throws -> StepOutcome {
        let outcome = try session.perform(step)
        steps.append(step)
        outcomes.append(outcome)
        return outcome
    }

    public func trace(label: String?) throws -> ReplayTrace {
        var trace = try ReplayTrace(title: title, start: session.start, steps: steps)
        let run = ReplayRun(engine: session.engineStamp(label: label), trace: try trace.digest(),
                            start: startFingerprint, outcomes: outcomes)
        trace.recording = try CanonicalJSON.node(run, mode: .decodable)
        return trace
    }

    /// The recording as a run report, e.g. to compare without a file.
    public func run(label: String?) throws -> ReplayRun {
        ReplayRun(engine: session.engineStamp(label: label), trace: try trace(label: label).digest(),
                  start: startFingerprint, outcomes: outcomes)
    }
}
