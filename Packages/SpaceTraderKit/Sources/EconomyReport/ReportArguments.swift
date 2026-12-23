import Foundation
import GameContent
import GameCore

/// The command line, checked once before any survey runs. Every flag must
/// be known, given once and read by the chosen survey. A misspelt or
/// misplaced option stops the report instead of measuring something else.
struct ReportArguments: Sendable {
    /// Surveys that replace the default report. Choose at most one.
    static let surveys = [
        "--supply", "--collection", "--outer", "--routes", "--standing", "--recommendations", "--settlements",
        "--builders", "--shipyards", "--family-business", "--passengers", "--earnings", "--progression", "--lookahead",
    ]
    /// Additions to the default report.
    static let reportExtras = ["--events", "--network", "--ships"]
    static let report = "report"

    /// Each option, whether it takes a value, and the surveys that read it.
    static let options: [String: (value: Bool, surveys: Set<String>)] = [
        "--seeds": (true, ["--routes", "--lookahead"]), "--trips": (true, ["--routes"]),
        "--priorities": (true, ["--routes", "--lookahead"]), "--origins": (true, ["--routes", "--lookahead"]),
        "--line": (true, ["--routes", "--lookahead"]), "--rows": (false, ["--routes"]),
        "--stops": (true, ["--lookahead"]), "--candidates": (true, ["--lookahead"]), "--board": (true, ["--lookahead"]),
        "--menu": (false, ["--routes"]), "--no-alternatives": (false, ["--routes"]),
        "--track": (true, ["--progression", report]), "--first-seed": (true, ["--progression", report]),
        "--worlds": (true, ["--progression", report, "--earnings"]),
        "--hull": (true, ["--earnings"]), "--licensed": (false, ["--earnings"]), "--legs": (true, ["--earnings"]),
        "--sample": (true, ["--family-business"]),
        "--immediate": (false, ["--recommendations"]), "--priority": (true, ["--recommendations"]),
        // Only surveys that sign a licensed career have market rates.
        "--demand": (true, ["--routes", "--progression", "--standing", "--collection", "--recommendations",
                            "--family-business", "--shipyards", "--builders", "--passengers", "--earnings", "--lookahead", report]),
    ]

    let survey: String
    let flags: Set<String>
    let values: [String: String]
    /// `--demand`: nil keeps the shipped rules, `.some(nil)` is `off`.
    let demand: FreightDemandRules??

    init<C: Collection<String>>(_ arguments: C) throws {
        func fail(_ text: String) -> RouteSurveyError { RouteSurveyError(description: text) }
        let list = Array(arguments)
        var flags = Set<String>(), values: [String: String] = [:], index = 0
        while index < list.count {
            let flag = list[index]
            guard flag.hasPrefix("--") else { throw fail("unexpected \(flag.isEmpty ? "empty argument" : flag)") }
            guard !flags.contains(flag), values[flag] == nil else { throw fail("\(flag) can be given once") }
            if Self.surveys.contains(flag) || Self.reportExtras.contains(flag) {
                flags.insert(flag)
            } else if let option = Self.options[flag] {
                if option.value {
                    guard index + 1 < list.count, !list[index + 1].hasPrefix("--"), !list[index + 1].isEmpty else {
                        throw fail("\(flag) needs a value")
                    }
                    values[flag] = list[index + 1]
                    index += 1
                } else {
                    flags.insert(flag)
                }
            } else {
                throw fail("unknown option \(flag)")
            }
            index += 1
        }
        let chosen = Self.surveys.filter(flags.contains)
        guard chosen.count <= 1 else { throw fail("choose one survey, not \(chosen.joined(separator: " and "))") }
        let survey = chosen.first ?? Self.report
        if survey != Self.report, let extra = Self.reportExtras.first(where: flags.contains) {
            throw fail("\(extra) belongs to the default report, not \(survey)")
        }
        for flag in (flags.union(values.keys)).sorted() {
            guard let option = Self.options[flag] else { continue }
            guard option.surveys.contains(survey) else {
                throw fail("\(flag) does not apply to \(survey == Self.report ? "the default report" : survey)")
            }
        }
        if survey == Self.report, !flags.contains("--ships"),
           let flag = ["--track", "--first-seed", "--worlds", "--demand"].first(where: { values[$0] != nil }) {
            throw fail("\(flag) applies to the default report only with --ships")
        }
        // Values the surveys read later are checked now, before any run.
        if let track = values["--track"], CareerTrack(rawValue: track) == nil {
            throw fail("--track: unknown \(track). Tracks: \(CareerTrack.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        if let priority = values["--priority"], TradePriority(rawValue: priority) == nil {
            throw fail("--priority: unknown \(priority)")
        }
        for flag in ["--worlds", "--first-seed"] {
            if let text = values[flag], UInt64(text) == nil || (flag == "--worlds" && text == "0") {
                throw fail("\(flag) must be a whole number\(flag == "--worlds" ? " above zero" : "")")
            }
        }
        if let key = values["--hull"], !GameContent.newCareer.catalog.hulls.keys.contains(where: {
            $0.rawValue == key || $0.rawValue == "hull." + key
        }) {
            throw fail("--hull: unknown \(key)")
        }
        if values["--first-seed"] != nil, values["--worlds"] == nil {
            throw fail("--first-seed needs --worlds, such as --worlds 1 --first-seed 7")
        }
        if survey == "--earnings", !flags.contains("--licensed"),
           let flag = ["--worlds", "--legs", "--demand"].first(where: { values[$0] != nil }) {
            throw fail("\(flag) needs --licensed: the laboratory always flies 100 legs in 9 worlds at catalog rates")
        }
        demand = try values["--demand"].map { text in
            if text == "off" {
                guard !(survey == "--earnings" && flags.contains("--licensed")) else {
                    throw fail("--demand off: the licensed survey already compares catalog and live rates")
                }
                return .some(nil)
            }
            return .some(try RouteSurveyOptions.rules(text))
        } ?? nil
        self.survey = survey
        self.flags = flags
        self.values = values
    }

    func has(_ flag: String) -> Bool { flags.contains(flag) }

    /// A positive whole number option, or its default.
    func count(_ flag: String, default value: Int, in range: ClosedRange<Int>) throws -> Int {
        guard let text = values[flag] else { return value }
        guard let number = Int(text), range.contains(number) else {
            throw RouteSurveyError(description: "\(flag) must be \(range.lowerBound)-\(range.upperBound)")
        }
        return number
    }
}

/// The command line, parsed once. Careers read their market rules from it.
enum SurveyDemand {
    static let arguments: Result<ReportArguments, RouteSurveyError> = {
        do {
            return .success(try ReportArguments(CommandLine.arguments.dropFirst()))
        } catch let error as RouteSurveyError {
            return .failure(error)
        } catch {
            return .failure(RouteSurveyError(description: "\(error)"))
        }
    }()

    /// nil keeps the catalog's rules; `.some(nil)` posts catalog rates.
    static var override: FreightDemandRules?? {
        guard case .success(let arguments) = arguments else { return nil }
        return arguments.demand
    }
}
