import Foundation

/// A run read generically, so a build can compare runs from any engine
/// version without decoding that version's receipts or state.
public struct RunDocument: Sendable {
    public var engine: JSONNode
    /// Digest of the trace's start and steps.
    public var trace: String
    public var start: JSONNode
    public var outcomes: [JSONNode]
    public var failure: String?
    public var states: [JSONNode]?
    /// The readable restored start state, with `--states`.
    public var startState: JSONNode?
    /// The trace's steps, when the document is a trace.
    public var steps: [JSONNode]?
    public var title: String?

    public var label: String { engine["label"]?.stringValue ?? "unlabeled" }

    /// Read a trace (its recording) or a run report.
    public static func load(_ data: Data) throws -> RunDocument {
        let format: String? = (try? JSONDecoder().decode(FormatProbe.self, from: data))?.format
        if format == ReplayTrace.format {
            let node = try ReplayDocument.header(data, format: ReplayTrace.format, version: ReplayTrace.version)
            guard let start = node["start"], let steps = node["steps"], let stepList = steps.arrayValue else {
                throw ReplayError.malformed("Missing start or steps.")
            }
            guard let recording = node["recording"] else {
                throw ReplayError.malformed("This trace has no recording to compare. Record it, or compare run reports.")
            }
            var run = try parse(recording)
            guard run.trace == ReplayTrace.digest(start: start, steps: steps) else {
                throw ReplayError.malformed("The start or steps changed after recording (digest mismatch). Record the trace again.")
            }
            try run.check(steps: stepList.count)
            run.steps = stepList
            run.title = node["title"]?.stringValue
            return run
        }
        return try parse(ReplayDocument.header(data, format: ReplayRun.format, version: ReplayRun.version))
    }

    private struct FormatProbe: Decodable { var format: String }

    /// A trace's inputs, read generically from any build's trace, with or
    /// without a recording.
    public struct TraceInputs: Sendable {
        public var digest: String
        public var steps: [JSONNode]
        public var title: String?
    }

    public static func inputs(ofTrace data: Data) throws -> TraceInputs {
        let node = try ReplayDocument.header(data, format: ReplayTrace.format, version: ReplayTrace.version)
        guard let start = node["start"], let steps = node["steps"], let list = steps.arrayValue else {
            throw ReplayError.malformed("Missing start or steps.")
        }
        return TraceInputs(digest: ReplayTrace.digest(start: start, steps: steps), steps: list, title: node["title"]?.stringValue)
    }

    /// Outcomes must cover every step unless the run stopped early.
    func check(steps: Int) throws {
        guard outcomes.count == steps || (failure != nil && outcomes.count < steps) else {
            throw ReplayError.malformed("The recording has \(outcomes.count) outcomes for \(steps) steps.")
        }
    }

    static func parse(_ node: JSONNode) throws -> RunDocument {
        guard let format = node["format"]?.stringValue, let version = node["version"]?.intValue else {
            throw ReplayError.malformed("A run needs `format` and `version`.")
        }
        try ReplayDocument.checkRun(format: format, version: version)
        guard let engine = node["engine"], case .object = engine,
              let trace = node["trace"]?.stringValue,
              let start = node["start"], start["digest"]?.stringValue != nil,
              let outcomes = node["outcomes"]?.arrayValue else {
            throw ReplayError.malformed("A run needs `engine`, `trace`, `start` and `outcomes`.")
        }
        for (index, outcome) in outcomes.enumerated() {
            guard outcome["result"] != nil, outcome["state"]?["digest"]?.stringValue != nil else {
                throw ReplayError.malformed("Outcome \(index) has no result or state digest.")
            }
        }
        let states = node["states"]?.arrayValue
        if let states, states.count != outcomes.count {
            throw ReplayError.malformed("The run has \(states.count) states for \(outcomes.count) outcomes.")
        }
        return RunDocument(engine: engine, trace: trace, start: start, outcomes: outcomes,
                           failure: node["failure"]?.stringValue, states: states, startState: node["startState"])
    }
}

/// Step-by-step comparison of two runs of the same trace. Equality is exact:
/// results, receipts, events, order notices, settlements, every section
/// digest and the whole-state digest must match.
public struct ReplayComparison: Sendable {
    public struct Difference: Equatable, Sendable {
        public var path: String
        public var baseline: JSONNode?
        public var candidate: JSONNode?
    }

    public struct Divergence: Sendable {
        /// Nil for the restored start save.
        public var step: Int?
        /// Which parts differ: result, events, notices, settlements, summary, state, stopped.
        public var aspects: [String]
        /// State sections whose digests differ.
        public var sections: [String]
        public var differences: [Difference]
        /// Differences beyond those listed.
        public var omitted: Int
    }

    public static let listedDifferences = 40

    public var baseline: RunDocument
    public var candidate: RunDocument
    /// The restored start, when it differs. Reported apart from the steps,
    /// so a changed state layout cannot hide the first changed outcome.
    public var start: Divergence?
    /// The first step whose outcome differs, or where one run stopped.
    public var first: Divergence?
    /// Every step whose outcome differs, after the start.
    public var divergentSteps: [Int]
    /// The first step at which each part differs: result, events, notices,
    /// settlements, summary or state.
    public var firstByAspect: [(aspect: String, step: Int)]
    /// Differences in the summary after the last step both runs finished.
    public var final: [Difference]

    /// Both runs finished every step.
    public var complete: Bool { baseline.failure == nil && candidate.failure == nil }
    /// Complete, with the same start and every outcome equal.
    public var identical: Bool { start == nil && first == nil && complete }

    public init(baseline: RunDocument, candidate: RunDocument) throws {
        guard baseline.trace == candidate.trace else {
            throw ReplayError.malformed("These runs replay different traces (\(baseline.trace.prefix(12)) vs \(candidate.trace.prefix(12))).")
        }
        self.baseline = baseline
        self.candidate = candidate
        divergentSteps = []
        firstByAspect = []
        final = []
        if baseline.start != candidate.start {
            let states = baseline.startState.flatMap { b in candidate.startState.map { (b, $0) } }
            start = Self.divergence(step: nil, baseline.start, candidate.start, states: states)
        }
        let shared = min(baseline.outcomes.count, candidate.outcomes.count)
        var seen: Set<String> = []
        for index in 0..<shared where baseline.outcomes[index] != candidate.outcomes[index] {
            divergentSteps.append(index)
            let divergence = Self.divergence(step: index, baseline.outcomes[index], candidate.outcomes[index],
                                             states: Self.states(baseline, candidate, at: index))
            if first == nil { first = divergence }
            for aspect in divergence.aspects where !seen.contains(aspect) {
                seen.insert(aspect)
                firstByAspect.append((aspect, index))
            }
        }
        if baseline.outcomes.count != candidate.outcomes.count || baseline.failure != candidate.failure {
            if !divergentSteps.contains(shared) { divergentSteps.append(shared) }
            firstByAspect.append(("stopped", shared))
            if first == nil {
                first = Divergence(step: shared, aspects: ["stopped"], sections: [], differences: [
                    Difference(path: "failure", baseline: baseline.failure.map(JSONNode.string) ?? .null,
                               candidate: candidate.failure.map(JSONNode.string) ?? .null),
                ], omitted: 0)
            }
        }
        if shared > 0 {
            var listed: [Difference] = []
            var total = 0
            Self.diff(baseline.outcomes[shared - 1]["state"]?["summary"], candidate.outcomes[shared - 1]["state"]?["summary"],
                      path: "summary", into: &listed, total: &total)
            final = listed
        }
    }

    private static func states(_ a: RunDocument, _ b: RunDocument, at index: Int) -> (JSONNode, JSONNode)? {
        guard let left = a.states, let right = b.states, index < left.count, index < right.count else { return nil }
        return (left[index], right[index])
    }

    private static func divergence(step: Int?, _ a: JSONNode, _ b: JSONNode, states: (JSONNode, JSONNode)?) -> Divergence {
        var aspects: [String] = []
        for key in ["result", "events", "notices", "settlements"] where a[key] != b[key] { aspects.append(key) }
        let stateA = step == nil ? a : a["state"]
        let stateB = step == nil ? b : b["state"]
        if stateA?["summary"] != stateB?["summary"] { aspects.append("summary") }
        if stateA?["digest"] != stateB?["digest"] { aspects.append("state") }

        var sections: [String] = []
        if case .object(let left)? = stateA?["sections"], case .object(let right)? = stateB?["sections"] {
            sections = JSONNode.pairs(left, right).filter { $0.a != $0.b }.map(\.key)
        }
        var differences: [Difference] = []
        var total = 0
        if step != nil {
            for key in ["result", "events", "notices", "settlements"] {
                diff(a[key], b[key], path: key, into: &differences, total: &total)
            }
        }
        diff(stateA?["summary"], stateB?["summary"], path: "summary", into: &differences, total: &total)
        if let (left, right) = states, case .object(let leftMembers) = left, case .object(let rightMembers) = right {
            for pair in JSONNode.pairs(leftMembers, rightMembers) where sections.contains(where: { $0.utf8.elementsEqual(pair.key.utf8) }) {
                diff(pair.a, pair.b, path: "state" + render(key: pair.key), into: &differences, total: &total)
            }
        }
        return Divergence(step: step, aspects: aspects, sections: sections, differences: differences,
                          omitted: max(0, total - differences.count))
    }

    /// Leaf-level differences in key order.
    static func diff(_ a: JSONNode?, _ b: JSONNode?, path: String, into list: inout [Difference], total: inout Int) {
        guard a != b else { return }
        switch (a, b) {
        case (.object(let left)?, .object(let right)?):
            for pair in JSONNode.pairs(left, right) {
                diff(pair.a, pair.b, path: path + render(key: pair.key), into: &list, total: &total)
            }
        case (.array(let left)?, .array(let right)?):
            for index in 0..<max(left.count, right.count) {
                diff(index < left.count ? left[index] : nil, index < right.count ? right[index] : nil,
                     path: path + "[\(index)]", into: &list, total: &total)
            }
        default:
            total += 1
            if list.count < listedDifferences { list.append(Difference(path: path, baseline: a, candidate: b)) }
        }
    }

    static func render(key: String) -> String {
        let simple = key.first.map { $0.isLetter || $0 == "_" } == true
            && key.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "_" }
        return simple ? "." + key : "[" + CanonicalJSON.serialize(.string(key), pretty: false) + "]"
    }

    static func render(_ node: JSONNode?, limit: Int = 160) -> String {
        guard let node else { return "(absent)" }
        let text = CanonicalJSON.serialize(node, pretty: false)
        return text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    /// The report printed by `orbit-replay compare` and `replay`.
    public func report(steps: [JSONNode]? = nil, title: String? = nil) -> String {
        let steps = steps ?? baseline.steps ?? candidate.steps
        var lines: [String] = []
        let total = steps?.count ?? max(baseline.outcomes.count, candidate.outcomes.count)
        lines.append("Trace      \(title ?? baseline.title ?? candidate.title ?? "untitled") · \(total) steps · \(baseline.trace.prefix(12))")
        lines.append("Baseline   \(Self.describe(baseline))")
        lines.append("Candidate  \(Self.describe(candidate))")
        let contentA = baseline.engine["baseCatalog"]?.stringValue
        let contentB = candidate.engine["baseCatalog"]?.stringValue
        if contentA == contentB {
            lines.append("Content    same base catalog")
        } else {
            lines.append("Content    base catalogs differ: outcomes may change because content data changed, not only engine code")
        }
        if identical {
            lines.append("Result     IDENTICAL: \(baseline.outcomes.count) of \(total) steps match exactly")
            return lines.joined(separator: "\n")
        }
        if let first {
            let later = divergentSteps.filter { $0 != first.step }.count
            lines.append("Result     DIVERGED at step \(first.step ?? 0)" + (later > 0 ? "; \(later) later step\(later == 1 ? "" : "s") also differ" : ""))
            lines.append("First      " + firstByAspect.map { "\($0.aspect) at step \($0.step)" }.joined(separator: " · "))
            if !complete, baseline.failure == candidate.failure, baseline.outcomes.count == candidate.outcomes.count {
                lines.append("           INCOMPLETE: both runs stopped at step \(baseline.outcomes.count) with the same failure: \(baseline.failure ?? "")")
            }
        } else if start != nil {
            lines.append("Result     DIVERGED at the restored start save; every step outcome matches")
            if !complete {
                lines.append("           INCOMPLETE: both runs stopped at step \(baseline.outcomes.count) with the same failure: \(baseline.failure ?? "")")
            }
        } else {
            lines.append("Result     INCOMPLETE: both runs stopped at step \(baseline.outcomes.count) with the same failure: \(baseline.failure ?? "")")
        }
        if let start {
            lines.append("")
            lines.append("Start save (before any step)")
            append(start, to: &lines)
            if start.aspects.contains("state"), baseline.startState == nil || candidate.startState == nil {
                lines.append("  Replay both sides with --states to list the differing start values.")
            }
        }
        if let first {
            lines.append("")
            let index = first.step ?? 0
            let step = steps.flatMap { index < $0.count ? $0[index] : nil }
            let name = step.map(Self.stepName) ?? "step"
            let note = step?["note"]?.stringValue.map { " — \($0)" } ?? ""
            lines.append("Step \(index) · \(name)\(note)")
            if let step { lines.append("  input      \(Self.render(step.object(without: "note"), limit: 400))") }
            append(first, to: &lines)
            if first.aspects.contains("state"), Self.states(baseline, candidate, at: index) == nil {
                lines.append("  Replay both sides with --states to list the differing state values.")
            }
            if !final.isEmpty, let last = [baseline.outcomes.count, candidate.outcomes.count].min(), last > 0,
               first.step != last - 1 {
                lines.append("")
                lines.append("After step \(last - 1):")
                for difference in final {
                    lines.append("  \(difference.path): \(Self.render(difference.baseline)) → \(Self.render(difference.candidate))")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func append(_ divergence: Divergence, to lines: inout [String]) {
        lines.append("  differs    \(divergence.aspects.joined(separator: ", "))" +
                     (divergence.sections.isEmpty ? "" : " · sections: \(divergence.sections.joined(separator: ", "))"))
        for difference in divergence.differences {
            lines.append("  \(difference.path): \(Self.render(difference.baseline)) → \(Self.render(difference.candidate))")
        }
        if divergence.omitted > 0 { lines.append("  … \(divergence.omitted) more difference\(divergence.omitted == 1 ? "" : "s")") }
    }

    private static func describe(_ run: RunDocument) -> String {
        let schema = run.engine["saveSchemaVersion"].map { render($0) } ?? "?"
        let content = run.engine["baseCatalog"]?.stringValue.map { String($0.prefix(12)) } ?? "?"
        var text = "\(run.label) · save schema \(schema) · content \(content) · \(run.outcomes.count) outcomes"
        if let failure = run.failure { text += " · stopped: \(failure)" }
        return text
    }

    static func stepName(_ step: JSONNode) -> String {
        if case .object(let members)? = step["command"], let name = members.keys.first { return name }
        if let seconds = step["reload"]?["awaySeconds"]?.intValue {
            return seconds == 0 ? "reload" : "reload after \(ReplayStep.duration(Int64(seconds)))"
        }
        return "step"
    }
}

extension JSONNode {
    func object(without key: String) -> JSONNode {
        guard case .object(var members) = self else { return self }
        members[key] = nil
        return .object(members)
    }
}
