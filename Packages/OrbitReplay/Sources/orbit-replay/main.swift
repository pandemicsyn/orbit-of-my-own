import Foundation
import OrbitReplay

// Developer replay tool. See REPLAY.md. Exit codes: 0 success or identical,
// 1 divergence, 2 invalid usage or input, 3 the engine could not start the
// replay (missing content, unsupported start save).

let usage = """
Usage:
  orbit-replay scenarios
  orbit-replay record <scenario> -o <trace.json> [--label <text>]
  orbit-replay record --steps <steps.json> -o <trace.json> [--label <text>]
  orbit-replay replay <trace.json> [-o <run.json>] [--label <text>] [--states] [--strict-content]
  orbit-replay compare <baseline.json> <candidate.json> [--trace <trace.json>]
  orbit-replay inspect <trace.json>

A baseline or candidate is a trace (its recording) or a run report.
--label defaults to $ORBIT_REPLAY_LABEL. Exit codes: 0 identical, 1 diverged,
2 invalid usage or input, 3 the engine could not start the replay.
"""

struct UsageError: Error { let message: String }

struct Arguments {
    var positional: [String] = []
    var options: [String: String] = [:]
    var flags: Set<String> = []

    init(_ raw: ArraySlice<String>, valued: Set<String>, flags known: Set<String>) throws {
        var iterator = raw.makeIterator()
        while let argument = iterator.next() {
            if valued.contains(argument) {
                guard let value = iterator.next() else { throw UsageError(message: "\(argument) needs a value.") }
                options[argument] = value
            } else if known.contains(argument) {
                flags.insert(argument)
            } else if argument.hasPrefix("-") {
                throw UsageError(message: "Unknown option \(argument).")
            } else {
                positional.append(argument)
            }
        }
    }

    var label: String? { options["--label"] ?? ProcessInfo.processInfo.environment["ORBIT_REPLAY_LABEL"] }
}

func read(_ path: String) throws -> Data {
    let url = URL(fileURLWithPath: path)
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    guard size <= ReplayTrace.byteLimit else { throw ReplayError.tooLarge(bytes: size, limit: ReplayTrace.byteLimit) }
    do { return try Data(contentsOf: url) } catch { throw ReplayError.io("Cannot read \(path).") }
}

func write(_ data: Data, to path: String) throws {
    do { try data.write(to: URL(fileURLWithPath: path), options: .atomic) } catch { throw ReplayError.io("Cannot write \(path).") }
}

func say(_ text: String) { print(text) }

func describe(result node: JSONNode?) -> String {
    guard case .object(let result)? = node, let (kind, payload) = result.first else { return "?" }
    switch kind {
    case "accepted":
        if case .object(let receipt)? = payload["receipt"], let name = receipt.keys.first { return "accepted \(name)" }
        return "accepted"
    case "rejected", "unquotable", "reloadRejected":
        return "\(kind) \(payload["rejection"]?["reason"]?.stringValue ?? "")"
    case "reloaded":
        let seconds = payload["summary"]?["advancedGameSeconds"]?.intValue ?? 0
        let capped = payload["summary"]?["wasCapped"] == .bool(true) ? " (capped)" : ""
        return "reloaded +" + String(format: "%.2f", Double(seconds) / 86_400) + "d\(capped)"
    default:
        return kind
    }
}

/// One line per outcome, read generically so any engine's run prints.
func table(steps: [String], outcomes: [JSONNode], failure: String?) -> String {
    var lines = ["   #  step                    result                          credits      day  state"]
    for (index, node) in outcomes.enumerated() {
        let credits = node["state"]?["summary"]?["player.credits"]?.intValue.map(String.init) ?? "-"
        let seconds = node["state"]?["summary"]?["currentTime"]?["elapsedSeconds"]?.intValue ?? 0
        let name = index < steps.count ? steps[index] : "?"
        lines.append([
            String(index).leftPad(4), " ", name.rightPad(24), describe(result: node["result"]).rightPad(30),
            credits.leftPad(9), String(format: "%.2f", Double(seconds) / 86_400).leftPad(9), "  ",
            String((node["state"]?["digest"]?.stringValue ?? "").prefix(12)),
        ].joined())
    }
    if let failure { lines.append("Stopped: \(failure)") }
    return lines.joined(separator: "\n")
}

func table(_ trace: ReplayTrace, _ run: JSONNode?) -> String {
    table(steps: trace.steps.map(\.name), outcomes: run?["outcomes"]?.arrayValue ?? [], failure: run?["failure"]?.stringValue)
}

extension String {
    func leftPad(_ width: Int) -> String { count >= width ? self : String(repeating: " ", count: width - count) + self }
    func rightPad(_ width: Int) -> String { count >= width ? self + " " : self + String(repeating: " ", count: width - count) }
}

func main() throws -> Int32 {
    let arguments = CommandLine.arguments.dropFirst()
    guard let command = arguments.first else { say(usage); return 2 }
    let rest = arguments.dropFirst()
    switch command {
    case "scenarios":
        for scenario in ReplayScenarios.all { say("\(scenario.name.rightPad(22)) \(scenario.summary)") }
        return 0

    case "record":
        let args = try Arguments(rest, valued: ["-o", "--steps", "--label"], flags: [])
        guard let output = args.options["-o"] else { throw UsageError(message: "record needs -o <trace.json>.") }
        let recorder: ReplayRecorder
        if let steps = args.options["--steps"] {
            guard args.positional.isEmpty else { throw UsageError(message: "Give a scenario or --steps, not both.") }
            recorder = try ReplayScript.decode(read(steps)).record()
        } else {
            guard args.positional.count == 1 else { throw UsageError(message: "record needs one scenario name.") }
            recorder = try ReplayScenarios.named(args.positional[0]).record()
        }
        let trace = try recorder.trace(label: args.label)
        let data = try trace.encoded()
        try write(data, to: output)
        say(table(trace, trace.recording))
        say("Recorded \(trace.steps.count) steps, \(data.count) bytes → \(output)")
        return 0

    case "replay":
        let args = try Arguments(rest, valued: ["-o", "--label"], flags: ["--states", "--strict-content"])
        guard args.positional.count == 1 else { throw UsageError(message: "replay needs one trace.") }
        let data = try read(args.positional[0])
        let loaded = try ReplayTrace.load(data, lenient: true)
        let run: ReplayRun
        do {
            run = try Replayer.run(loaded, label: args.label, keepStates: args.flags.contains("--states"),
                                   strictContent: args.flags.contains("--strict-content"))
        } catch let error as ReplayError {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            return 3
        }
        let report = try run.encoded()
        if let output = args.options["-o"] { try write(report, to: output) }
        let runNode = try CanonicalJSON.node(run, mode: .decodable)
        say(table(loaded.trace, runNode))
        guard loaded.trace.recording != nil else {
            say("This trace has no recording to compare.")
            return run.failure == nil ? 0 : 1
        }
        let comparison = try ReplayComparison(baseline: RunDocument.load(data), candidate: RunDocument.load(report))
        say("")
        say(comparison.report())
        return comparison.identical ? 0 : 1

    case "compare":
        let args = try Arguments(rest, valued: ["--trace"], flags: [])
        guard args.positional.count == 2 else { throw UsageError(message: "compare needs a baseline and a candidate.") }
        let baseline = try RunDocument.load(read(args.positional[0]))
        let candidate = try RunDocument.load(read(args.positional[1]))
        var steps: [JSONNode]?
        var title: String?
        if let path = args.options["--trace"] {
            let inputs = try RunDocument.inputs(ofTrace: read(path))
            guard inputs.digest == baseline.trace else {
                throw ReplayError.malformed("\(path) is not the trace these runs replayed.")
            }
            steps = inputs.steps
            title = inputs.title
        }
        let comparison = try ReplayComparison(baseline: baseline, candidate: candidate)
        say(comparison.report(steps: steps, title: title))
        return comparison.identical ? 0 : 1

    case "inspect":
        guard rest.count == 1, let path = rest.first else { throw UsageError(message: "inspect needs one trace.") }
        let trace = try ReplayTrace.decode(read(path))
        let start = trace.start
        say("Title      \(trace.title)")
        say("Start      scenario \(start.scenario) · launch \(start.launch.rawValue) · wall clock \(start.wallClock) · save schema \(start.envelope.schemaVersion)")
        say("Content    base \(start.content.baseCatalog.prefix(12)) · \(start.content.packs.count) pinned pack(s)")
        for pack in start.content.packs { say("           \(pack.id) r\(pack.revision) \(pack.enabled ? "enabled" : "disabled") \(pack.checksum.prefix(12))") }
        if let recording = trace.recording {
            say("Recorded   \(recording["engine"]?["label"]?.stringValue ?? "unlabeled") · " +
                "\(recording["outcomes"]?.arrayValue?.count ?? 0) outcomes")
            say(table(trace, recording))
        } else {
            for (index, step) in trace.steps.enumerated() { say("\(String(index).leftPad(4))  \(step.name)  \(step.note ?? "")") }
        }
        return 0

    case "help", "--help", "-h":
        say(usage)
        return 0

    default:
        throw UsageError(message: "Unknown command \(command).")
    }
}

do {
    exit(try main())
} catch let error as UsageError {
    FileHandle.standardError.write(Data("\(error.message)\n\n\(usage)\n".utf8))
    exit(2)
} catch let error as ReplayError {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    switch error {
    case .missingContent, .restoreFailed, .contentChanged: exit(3)
    default: exit(2)
    }
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(2)
}
