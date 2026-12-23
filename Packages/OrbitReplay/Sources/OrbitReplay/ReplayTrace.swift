import Foundation
import GameCore
import GamePersistence

public enum ReplayError: Error, Equatable, Sendable, LocalizedError {
    /// The file is not a replay document this tool can read.
    case malformed(String)
    case unsupportedFormat(found: String, expected: String)
    case unsupportedVersion(found: Int, supported: Int)
    /// The trace needs content this build does not have.
    case missingContent(String)
    /// `--strict-content` refused a replay whose content changed.
    case contentChanged(recorded: String, current: String)
    /// The start save could not be restored by this engine.
    case restoreFailed(String)
    /// A command cannot be stored without changing what it means.
    case unrecordable(String)
    case tooLarge(bytes: Int, limit: Int)
    case io(String)
    /// An earlier step ended the career; see `ReplaySession.halted`.
    case stopped(String)

    /// A short reason for any error: a coding path, never a dump of values.
    static func describe(_ error: Error) -> String {
        switch error {
        case let error as ReplayError: return error.localizedDescription
        case EncodingError.invalidValue(_, let context):
            return "Could not encode the state at \(ReplayDocument.render(context.codingPath)): \(context.debugDescription)"
        case let error as DecodingError: return ReplayDocument.describe(error, prefix: "", schema: nil)
        case let rejection as CommandRejection: return "\(rejection.reason.rawValue): \(rejection.message)"
        default: return "\(type(of: error))"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .malformed(let detail): "Malformed replay file. \(detail)"
        case .unsupportedFormat(let found, let expected): "Not a replay file: format is “\(found)”, expected “\(expected)”."
        case .unsupportedVersion(let found, let supported):
            "Replay file version \(found) is not supported; this build reads version \(supported)."
        case .missingContent(let detail): "Missing content. \(detail)"
        case .contentChanged(let recorded, let current):
            "The base content changed since recording (\(recorded.prefix(12)) → \(current.prefix(12))) and --strict-content is set."
        case .restoreFailed(let detail): "This engine could not restore the start save. \(detail)"
        case .unrecordable(let detail): "Cannot record this command exactly. \(detail)"
        case .tooLarge(let bytes, let limit): "Replay file is \(bytes) bytes; the limit is \(limit)."
        case .io(let detail): detail
        case .stopped(let detail): "Replay stopped. \(detail)"
        }
    }
}

/// Real seconds away from the game, then a relaunch: the checkpoint goes
/// through `JSONSaveRepository` and `OfflineReconciler` exactly as the app
/// restores it. Zero is a save and immediate reload.
public struct ReloadInput: Codable, Equatable, Sendable {
    public var awaySeconds: Int64
    /// Nil uses the production rate for the saved state.
    public var gameSecondsPerRealSecond: Int64?
    /// Nil uses the production offline cap.
    public var maxOfflineGameSeconds: Int64?

    public init(awaySeconds: Int64, gameSecondsPerRealSecond: Int64? = nil, maxOfflineGameSeconds: Int64? = nil) {
        self.awaySeconds = awaySeconds
        self.gameSecondsPerRealSecond = gameSecondsPerRealSecond
        self.maxOfflineGameSeconds = maxOfflineGameSeconds
    }
}

public enum ReplayAction: Equatable, Sendable {
    case command(ReplayCommand)
    case reload(ReloadInput)
}

/// One input. Written as `{"command": {...}}` or `{"reload": {...}}`, with
/// an optional `note`.
public struct ReplayStep: Codable, Equatable, Sendable {
    public var action: ReplayAction
    public var note: String?

    public init(_ action: ReplayAction, note: String? = nil) {
        self.action = action
        self.note = note
    }

    private enum CodingKeys: String, CodingKey { case command, reload, note }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        switch (container.contains(.command), container.contains(.reload)) {
        case (true, false): action = .command(try container.decode(ReplayCommand.self, forKey: .command))
        case (false, true): action = .reload(try container.decode(ReloadInput.self, forKey: .reload))
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "A step has exactly one of `command` or `reload`."))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(note, forKey: .note)
        switch action {
        case .command(let command): try container.encode(command, forKey: .command)
        case .reload(let input): try container.encode(input, forKey: .reload)
        }
    }

    public var name: String {
        switch action {
        case .command(let command): command.name
        case .reload(let input): input.awaySeconds == 0 ? "reload" : "reload after \(Self.duration(input.awaySeconds))"
        }
    }

    static func duration(_ seconds: Int64) -> String {
        if seconds % 86_400 == 0 { return "\(seconds / 86_400)d" }
        if seconds % 3_600 == 0 { return "\(seconds / 3_600)h" }
        return "\(seconds)s"
    }
}

/// The disposable career a trace starts from, with every content pin it
/// uses inside the envelope. `scenario` names the bundled base content.
public struct ReplayStart: Codable, Equatable, Sendable {
    /// How the app first opens the career.
    public enum Launch: String, Codable, Sendable {
        /// A new career, played from the scenario state as `GameStore`
        /// starts one. The envelope pins exactly the base catalog's packs.
        case newCareer
        /// A saved career, restored through `OfflineReconciler` at the
        /// envelope's own wall clock, as the app opens a save at launch.
        case restore
    }

    public var scenario: String
    public var launch: Launch
    public var envelope: SaveEnvelope
    public var content: ContentStamp

    public init(scenario: String, launch: Launch, envelope: SaveEnvelope, content: ContentStamp) {
        self.scenario = scenario
        self.launch = launch
        self.envelope = envelope
        self.content = content
    }

    /// The pinned wall clock at the start, in Unix seconds.
    public var wallClock: Int64 { envelope.savedAtUnixSeconds }
}

/// Identifies content without storing it twice.
public struct ContentStamp: Codable, Equatable, Sendable {
    public struct Pack: Codable, Equatable, Sendable {
        public var id: String
        public var revision: Int
        public var checksum: String
        public var enabled: Bool
    }

    /// Digest of the bundled base catalog this build ships for `scenario`.
    public var baseCatalog: String
    public var packs: [Pack]

    public init(baseCatalog: String, pins: [ContentPin]) {
        self.baseCatalog = baseCatalog
        packs = pins.map { Pack(id: $0.id, revision: $0.revision, checksum: $0.checksum, enabled: $0.enabled) }
            .sorted { ($0.id, $0.revision) < ($1.id, $1.revision) }
    }
}

public struct EngineStamp: Codable, Equatable, Sendable {
    /// Free text from `--label` or `ORBIT_REPLAY_LABEL`, e.g. a commit.
    public var label: String?
    public var saveSchemaVersion: Int
    /// Digest of the base catalog this build ships for the trace's scenario.
    public var baseCatalog: String
}

/// A digest of the whole state, one per top-level section, and a readable
/// projection of the values most comparisons are about.
public struct StateFingerprint: Codable, Equatable, Sendable {
    public var digest: String
    public var sections: [String: String]
    public var summary: [String: JSONNode]
}

public struct ReloadSummary: Codable, Equatable, Sendable {
    public var elapsedRealSeconds: Int64
    public var advancedGameSeconds: Int64
    public var wasCapped: Bool
    /// Present when restoring changed the catalog, e.g. a resolved pin.
    public var catalog: String?
}

public enum StepResult: Codable, Equatable, Sendable {
    case accepted(receipt: CommandReceipt)
    case rejected(rejection: CommandRejection)
    /// A quote command could not be quoted, so the UI could not send it.
    case unquotable(rejection: CommandRejection)
    case reloaded(summary: ReloadSummary)
    /// The relaunch could not reopen the career. The run ends here.
    case reloadRejected(rejection: CommandRejection)
    /// The checkpoint could not be written or read. The run ends here.
    case reloadFailed(reason: String)
}

public struct StepOutcome: Codable, Equatable, Sendable {
    public var result: StepResult
    public var events: [GameEvent]
    public var notices: [OrderEntry]
    public var settlements: [StationID]
    public var state: StateFingerprint
}

/// The outcomes of one replay by one engine build.
public struct ReplayRun: Codable, Equatable, Sendable {
    public static let format = "orbit-replay-run"
    public static let version = 1

    public var format = ReplayRun.format
    public var version = ReplayRun.version
    public var engine: EngineStamp
    /// Digest of the trace's `start` and `steps` as written.
    public var trace: String
    public var start: StateFingerprint
    public var outcomes: [StepOutcome]
    /// Set when the replay could not finish every step.
    public var failure: String?
    /// The readable state after each step, with `--states`.
    public var states: [JSONNode]?
    /// The readable restored start state, with `--states`.
    public var startState: JSONNode?
}

/// A recorded disposable career: where it starts, what the captain did and
/// what the recording engine reported after each step.
///
/// The recording stays generic JSON. Replaying never decodes another
/// engine's receipts, events or orders, so a candidate whose result types
/// changed can still replay a baseline trace and be compared with it.
public struct ReplayTrace: Encodable, Equatable, Sendable {
    public static let format = "orbit-replay-trace"
    public static let version = 1
    public static let byteLimit = 64 * 1_048_576

    public var format = ReplayTrace.format
    public var version = ReplayTrace.version
    public var title: String
    public var start: ReplayStart
    public var steps: [ReplayStep]
    /// A `ReplayRun` written by the recording engine.
    public var recording: JSONNode?

    public init(title: String, start: ReplayStart, steps: [ReplayStep], recording: ReplayRun? = nil) throws {
        self.title = title
        self.start = start
        self.steps = steps
        self.recording = try recording.map { try CanonicalJSON.node($0, mode: .decodable) }
    }

    /// Digest of `start` and `steps` exactly as a file stores them.
    public static func digest(start: JSONNode, steps: JSONNode) -> String {
        CanonicalJSON.digest(.object(["start": start, "steps": steps]))
    }

    /// The digest this build would write. A loaded trace keeps the digest
    /// of its file instead; see `LoadedTrace`.
    public func digest() throws -> String {
        Self.digest(start: try CanonicalJSON.node(start, mode: .decodable),
                    steps: try CanonicalJSON.node(steps, mode: .decodable))
    }

    /// The recording as this build's types. Only for traces recorded by an
    /// engine with the same result types, e.g. in tests.
    public func recordedRun() throws -> ReplayRun? {
        guard let recording else { return nil }
        return try JSONDecoder().decode(ReplayRun.self, from: JSONEncoder().encode(recording))
    }

    /// Canonical bytes. Writing checks that this build reads back exactly
    /// the same start save, steps and recording.
    public func encoded() throws -> Data {
        let data = try CanonicalJSON.data(self)
        let reread = try Self.decode(data)
        guard reread.start.envelope == start.envelope else {
            throw ReplayError.unrecordable("The start save does not read back identically.")
        }
        guard reread == self else {
            throw ReplayError.unrecordable("The trace does not read back identically.")
        }
        return data
    }

    /// Read and validate a whole trace. Every failure is a `ReplayError`.
    public static func decode(_ data: Data) throws -> ReplayTrace {
        try load(data).trace
    }

    /// Read a trace. With `lenient`, a step this build cannot read ends the
    /// steps there and is reported in `unreadable`, so a replay can still
    /// run and locate it; otherwise it is an error.
    public static func load(_ data: Data, lenient: Bool = false) throws -> LoadedTrace {
        let node = try ReplayDocument.header(data, format: format, version: version)
        guard let title = node["title"]?.stringValue else { throw ReplayError.malformed("Missing `title`.") }
        guard title.count <= 200 else { throw ReplayError.malformed("The title is longer than 200 characters.") }
        guard let startNode = node["start"], let stepsNode = node["steps"], let stepNodes = stepsNode.arrayValue else {
            throw ReplayError.malformed("Missing start or steps.")
        }
        let start: ReplayStart
        do {
            start = try ReplayDocument.decode(ReplayStart.self, from: startNode)
        } catch let error as DecodingError {
            let detail = ReplayDocument.describe(error, prefix: "start", schema: node.value(at: "start.envelope.schemaVersion")?.intValue)
            throw lenient ? ReplayError.restoreFailed("This build cannot read the start save. \(detail)") : ReplayError.malformed(detail)
        }
        var steps: [ReplayStep] = []
        var unreadable: LoadedTrace.UnreadableStep?
        for (index, stepNode) in stepNodes.enumerated() {
            do {
                let step = try ReplayDocument.step(stepNode, index: index)
                try step.validate(index: index)
                steps.append(step)
            } catch let error as ReplayDocument.UnreadableStep {
                guard lenient else { throw ReplayError.malformed(error.reason) }
                unreadable = LoadedTrace.UnreadableStep(index: index, reason: error.reason)
                break
            }
        }
        let digest = digest(start: startNode, steps: stepsNode)
        if let recording = node["recording"] {
            let run = try RunDocument.parse(recording)
            guard run.trace == digest else {
                throw ReplayError.malformed("The start or steps changed after recording (digest mismatch). Record the trace again.")
            }
            try run.check(steps: stepNodes.count)
        }
        var trace = try ReplayTrace(title: title, start: start, steps: steps)
        trace.recording = node["recording"]
        return LoadedTrace(trace: trace, digest: digest, stepCount: stepNodes.count, unreadable: unreadable)
    }
}

/// A trace as read from a file, with the file's own digest.
public struct LoadedTrace: Sendable {
    public struct UnreadableStep: Sendable {
        public var index: Int
        public var reason: String
    }

    public var trace: ReplayTrace
    /// Digest of the file's start and steps, whatever this build reads.
    public var digest: String
    /// Steps in the file, including any this build cannot read.
    public var stepCount: Int
    public var unreadable: UnreadableStep?
}

extension ReplayStep {
    func validate(index: Int) throws {
        if case .reload(let input) = action {
            guard input.awaySeconds >= 0, (input.gameSecondsPerRealSecond ?? 0) >= 0, (input.maxOfflineGameSeconds ?? 0) >= 0 else {
                throw ReplayError.malformed("Step \(index): reload times cannot be negative.")
            }
        }
    }
}

extension ReplayRun {
    public func encoded() throws -> Data { try CanonicalJSON.data(self) }
}

/// Header and error handling shared by traces and run reports.
enum ReplayDocument {
    static func header(_ data: Data, format: String, version: Int) throws -> JSONNode {
        guard data.count <= ReplayTrace.byteLimit else {
            throw ReplayError.tooLarge(bytes: data.count, limit: ReplayTrace.byteLimit)
        }
        let node: JSONNode
        do {
            node = try JSONDecoder().decode(JSONNode.self, from: data)
        } catch {
            throw ReplayError.malformed("The file is not valid JSON.")
        }
        guard case .object = node else { throw ReplayError.malformed("Expected a JSON object.") }
        guard let found = node["format"]?.stringValue else { throw ReplayError.malformed("Missing `format`.") }
        guard found == format else { throw ReplayError.unsupportedFormat(found: found, expected: format) }
        guard let foundVersion = node["version"]?.intValue else { throw ReplayError.malformed("Missing `version`.") }
        guard foundVersion == version else { throw ReplayError.unsupportedVersion(found: foundVersion, supported: version) }
        return node
    }

    static func checkRun(format: String, version: Int) throws {
        guard format == ReplayRun.format else { throw ReplayError.unsupportedFormat(found: format, expected: ReplayRun.format) }
        guard version == ReplayRun.version else { throw ReplayError.unsupportedVersion(found: version, supported: ReplayRun.version) }
    }

    struct UnreadableStep: Error { let reason: String }

    /// Decode one step exactly. A field this build does not read is an
    /// error, not silently dropped: the step would mean something else.
    /// Fields this build writes but the file lacks are its own defaults for
    /// an older file, which a newer engine may add compatibly. A `null` this
    /// build does not write back is refused too: it may be a misspelling.
    static func step(_ node: JSONNode, index: Int) throws -> ReplayStep {
        let step: ReplayStep
        do {
            step = try decode(ReplayStep.self, from: node)
        } catch let error as DecodingError {
            throw UnreadableStep(reason: describe(error, prefix: "steps[\(index)]", schema: nil))
        }
        let reread: JSONNode
        do { reread = try CanonicalJSON.node(step, mode: .decodable) } catch {
            throw UnreadableStep(reason: "Step \(index) cannot be written back by this build.")
        }
        var unread: [String] = []
        uncovered(node, by: reread, path: "steps[\(index)]", into: &unread)
        guard unread.isEmpty else {
            let paths = unread.prefix(3).joined(separator: ", ")
            throw UnreadableStep(reason: "Unsupported or invalid step at steps[\(index)]: this build does not read \(paths). REPLAY.md lists the commands a build replays.")
        }
        return step
    }

    /// Paths in `file` that `reread` does not reproduce exactly. Members
    /// present only in `reread` are not listed.
    static func uncovered(_ file: JSONNode, by reread: JSONNode, path: String, into paths: inout [String]) {
        switch (file, reread) {
        case (.object(let members), .object(let read)):
            for pair in JSONNode.pairs(members, read) {
                guard let value = pair.a else { continue }
                let child = path + ReplayComparison.render(key: pair.key)
                if let other = pair.b { uncovered(value, by: other, path: child, into: &paths) } else { paths.append(child) }
            }
        case (.array(let items), .array(let read)) where items.count == read.count:
            for (offset, item) in items.enumerated() { uncovered(item, by: read[offset], path: path + "[\(offset)]", into: &paths) }
        default:
            if file != reread { paths.append(path) }
        }
    }

    /// Decode one subtree of a document already read generically.
    static func decode<T: Decodable>(_ type: T.Type, from node: JSONNode) throws -> T {
        let data: Data
        do { data = try JSONEncoder().encode(node) } catch { throw ReplayError.malformed("Unencodable JSON value.") }
        return try JSONDecoder().decode(type, from: data)
    }

    /// A coding path and reason, never a dump of game values.
    static func describe(_ error: DecodingError, prefix: String, schema: Int?) -> String {
        let (path, reason): ([CodingKey], String) = switch error {
        case .keyNotFound(let key, let context): (context.codingPath + [key], "required field is missing")
        case .typeMismatch(_, let context): (context.codingPath, "unexpected type")
        case .valueNotFound(_, let context): (context.codingPath, "missing value")
        case .dataCorrupted(let context): (context.codingPath, context.debugDescription.isEmpty ? "invalid value" : context.debugDescription)
        @unknown default: ([], "unreadable")
        }
        let rendered = render(path)
        let location = prefix + (prefix.isEmpty || rendered.isEmpty || rendered.hasPrefix("[") ? "" : ".") + rendered
        if prefix.hasPrefix("steps[") {
            return "Unsupported or invalid step at \(location): \(reason). REPLAY.md lists the commands a build replays."
        }
        if location.hasPrefix("start.envelope"), let schema, schema != SaveEnvelope.currentSchemaVersion {
            return "The start save uses save schema \(schema); this engine reads schema \(SaveEnvelope.currentSchemaVersion)."
        }
        return "\(location): \(reason)."
    }

    static func render(_ path: [CodingKey]) -> String {
        var out = ""
        for key in path {
            if let index = key.intValue, key.stringValue.hasPrefix("Index ") || key.stringValue == String(index) {
                out += "[\(index)]"
            } else {
                out += (out.isEmpty ? "" : ".") + key.stringValue
            }
        }
        return out
    }
}

/// Hand-written input for `orbit-replay record --steps`: a bundled scenario
/// and the steps to play from it. Recording turns it into a trace.
public struct ReplayScript: Codable, Equatable, Sendable {
    public static let format = "orbit-replay-steps"
    public static let version = 1

    public var format = ReplayScript.format
    public var version = ReplayScript.version
    public var title: String
    /// A bundled base scenario: see `ReplayContent.scenarios`.
    public var scenario: String
    /// Nil keeps the scenario's own seed.
    public var worldSeed: UInt64?
    /// Nil uses `ReplayRecorder.defaultWallClock`.
    public var wallClock: Int64?
    public var steps: [ReplayStep]

    public static func decode(_ data: Data) throws -> ReplayScript {
        let node = try ReplayDocument.header(data, format: format, version: version)
        let known: Set<String> = ["format", "version", "title", "scenario", "worldSeed", "wallClock", "steps"]
        if case .object(let members) = node,
           let unknown = members.keys.filter({ !known.contains($0) }).sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }).first {
            throw ReplayError.malformed("Unknown field `\(unknown)`. A steps file has \(known.sorted().joined(separator: ", ")).")
        }
        var script: ReplayScript
        do {
            script = try JSONDecoder().decode(ReplayScript.self, from: data)
        } catch let error as DecodingError {
            throw ReplayError.malformed(ReplayDocument.describe(error, prefix: "", schema: nil))
        }
        // Read each step exactly, so a misspelled optional field is refused.
        script.steps = try (node["steps"]?.arrayValue ?? []).enumerated().map { index, step in
            do { return try ReplayDocument.step(step, index: index) } catch let error as ReplayDocument.UnreadableStep {
                throw ReplayError.malformed(error.reason)
            }
        }
        for (index, step) in script.steps.enumerated() { try step.validate(index: index) }
        return script
    }

    /// Play every step through a recorder. Each step must read back exactly.
    public func record() throws -> ReplayRecorder {
        let recorder = try ReplayRecorder(title: title, scenario: scenario, wallClock: wallClock ?? ReplayRecorder.defaultWallClock) {
            if let worldSeed { $0.worldSeed = worldSeed }
        }
        for step in steps { try recorder.record(step) }
        return recorder
    }
}
