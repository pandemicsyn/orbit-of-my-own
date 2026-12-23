import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics
import Testing
@testable import OrbitReplay

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let water = CommodityID(rawValue: "commodity.water")

/// Every scenario is recorded once per test process.
private let recorded: [String: Data] = {
    var traces: [String: Data] = [:]
    for scenario in ReplayScenarios.all {
        traces[scenario.name] = try! scenario.record().trace(label: "test").encoded()
    }
    return traces
}()

private func trace(_ name: String = "opening-voyage") throws -> ReplayTrace {
    try ReplayTrace.decode(#require(recorded[name]))
}

private func node(_ data: Data) throws -> JSONNode { try JSONDecoder().decode(JSONNode.self, from: data) }

/// Rewrite one value in a trace file, as a corrupt or edited file would.
private func edit(_ data: Data, _ change: (inout [String: Any]) -> Void) throws -> Data {
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    change(&object)
    return try JSONSerialization.data(withJSONObject: object)
}

private func expectError(_ expected: (ReplayError) -> Bool, _ body: () throws -> Void,
                         sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        try body()
        Issue.record("Expected a ReplayError", sourceLocation: sourceLocation)
    } catch let error as ReplayError {
        #expect(expected(error), "\(error)", sourceLocation: sourceLocation)
    } catch {
        Issue.record("Unexpected \(type(of: error))", sourceLocation: sourceLocation)
    }
}

/// Stands in for a candidate engine whose buy prices rose by 7 credits.
private struct PricierBuys: GameCommandHandling {
    let engine = ReplaySession.productionHandler()

    func transition(for command: GameCommand, from state: GameState, catalog: GameCatalog) -> CommandTransition {
        var transition = engine.transition(for: command, from: state, catalog: catalog)
        if case .accepted(.bought(let item, let quantity, let total)) = transition.result {
            transition.state.player.credits -= 7
            transition.result = .accepted(.bought(commodity: item, quantity: quantity, totalCredits: total + 7))
        }
        return transition
    }
}

struct ReplayTraceTests {
    @Test func everyScenarioRoundTripsAndReplaysIdentically() throws {
        for scenario in ReplayScenarios.all {
            let data = try #require(recorded[scenario.name])
            let trace = try ReplayTrace.decode(data)
            #expect(try trace.encoded() == data, "\(scenario.name) re-encodes to the same bytes")
            let run = try Replayer.run(trace, label: "again")
            #expect(run.failure == nil)
            #expect(run.outcomes == (try trace.recordedRun())?.outcomes, "\(scenario.name)")
            let comparison = try ReplayComparison(baseline: RunDocument.load(data), candidate: RunDocument.load(run.encoded()))
            #expect(comparison.identical, "\(comparison.report())")
        }
    }

    @Test func recordingTheSameScenarioTwiceWritesTheSameBytes() throws {
        let again = try ReplayScenarios.named("scheduled-route").record().trace(label: "test").encoded()
        #expect(again == recorded["scheduled-route"])
    }

    @Test func scenariosCoverFailuresReloadsPausesAndTheOfflineCap() throws {
        let opening = try trace()
        #expect(try opening.recordedRun()!.outcomes.contains { if case .rejected = $0.result { true } else { false } })
        let sleep = try trace("pause-and-long-sleep")
        let outcomes = try sleep.recordedRun()!.outcomes
        let results = outcomes.map(\.result)
        guard case .reloaded(let paused) = results[3], case .reloaded(let capped) = results[6] else {
            Issue.record("Expected reloads at steps 3 and 6"); return
        }
        #expect(paused.advancedGameSeconds == 0 && !paused.wasCapped)
        #expect(capped.wasCapped && capped.advancedGameSeconds == 365 * 86_400)
        // A paused reload leaves the state exactly as it was saved.
        #expect(outcomes[2].state == outcomes[3].state)
    }

    @Test func aFlightLandedOfflineMatchesTheSameFlightLandedInTheForeground() throws {
        let foreground = try trace("opening-voyage").recordedRun()!.outcomes
        let away = try trace("away-voyage").recordedRun()!.outcomes
        // opening-voyage: step 5 lands by advancing time; away-voyage: step 4 lands while away.
        #expect(foreground[5].state.digest == away[4].state.digest)
        #expect(foreground[5].events == away[4].events)
    }

    @Test func aChangedEconomicOutcomeIsLocatedAtItsFirstStep() throws {
        let data = try #require(recorded["opening-voyage"])
        let trace = try ReplayTrace.decode(data)
        let candidate = try Replayer.run(trace, label: "pricier", handler: PricierBuys())
        let comparison = try ReplayComparison(baseline: RunDocument.load(data), candidate: RunDocument.load(candidate.encoded()))
        let first = try #require(comparison.first)
        // Step 2 is a refused buy, so the first accepted buy is step 3.
        #expect(first.step == 3)
        #expect(first.aspects.contains("result") && first.aspects.contains("summary") && first.aspects.contains("state"))
        #expect(first.sections == ["player"])
        let paths = first.differences.map(\.path)
        #expect(paths.contains("result.accepted.receipt.bought.totalCredits"))
        #expect(first.differences.contains {
            $0.path == "summary[\"player.credits\"]" && $0.baseline == .number("1861") && $0.candidate == .number("1854")
        })
        // Every later step differs, and the final wallet shows the total.
        #expect(comparison.divergentSteps == Array(3..<trace.steps.count))
        #expect(comparison.final.contains { $0.path == "summary[\"player.credits\"]" && $0.candidate == .number("2287") })
        let report = comparison.report()
        #expect(report.contains("DIVERGED at step 3"))
        #expect(report.contains("Step 3 · buy — Load the job's cargo"))
    }

    @Test func fullStatesExplainDifferencesBeyondTheSummary() throws {
        let data = try #require(recorded["limit-buy"])
        let trace = try ReplayTrace.decode(data)
        let baseline = try Replayer.run(trace, label: "a", keepStates: true)
        let candidate = try Replayer.run(trace, label: "b", keepStates: true, handler: PricierBuys())
        let comparison = try ReplayComparison(baseline: RunDocument.load(baseline.encoded()), candidate: RunDocument.load(candidate.encoded()))
        let first = try #require(comparison.first)
        #expect(first.step == 5)
        #expect(first.differences.contains { $0.path == "state.player.credits" })
    }

    @Test func aRunThatStopsEarlyIsADivergence() throws {
        let data = try #require(recorded["opening-voyage"])
        var run = try Replayer.run(ReplayTrace.decode(data), label: "short")
        run.outcomes.removeLast(2)
        run.failure = "Step 10 (sell): simulated harness failure"
        let comparison = try ReplayComparison(baseline: RunDocument.load(data), candidate: RunDocument.load(run.encoded()))
        #expect(comparison.first?.step == 10)
        #expect(comparison.first?.aspects == ["stopped"])
    }

    @Test func runsOfDifferentTracesAreNotCompared() throws {
        let a = try RunDocument.load(#require(recorded["opening-voyage"]))
        let b = try RunDocument.load(#require(recorded["limit-buy"]))
        expectError({ if case .malformed = $0 { true } else { false } }) { _ = try ReplayComparison(baseline: a, candidate: b) }
    }

    // MARK: Rejection and corruption

    @Test func malformedAndUnsupportedFilesAreRefused() throws {
        let data = try #require(recorded["opening-voyage"])
        expectError({ if case .malformed = $0 { true } else { false } }) { _ = try ReplayTrace.decode(Data("not json".utf8)) }
        expectError({ if case .malformed = $0 { true } else { false } }) { _ = try ReplayTrace.decode(data.prefix(data.count / 2)) }
        expectError({ if case .malformed = $0 { true } else { false } }) { _ = try ReplayTrace.decode(Data("[1, 2]".utf8)) }
        expectError({ $0 == .unsupportedFormat(found: "orbit-replay-run", expected: "orbit-replay-trace") }) {
            _ = try ReplayTrace.decode(edit(data) { $0["format"] = "orbit-replay-run" })
        }
        expectError({ $0 == .unsupportedVersion(found: 2, supported: 1) }) {
            _ = try ReplayTrace.decode(edit(data) { $0["version"] = 2 })
        }
        expectError({ if case .tooLarge = $0 { true } else { false } }) {
            _ = try ReplayTrace.decode(Data(count: ReplayTrace.byteLimit + 1))
        }
        let run = try Replayer.run(ReplayTrace.decode(data), label: "x").encoded()
        expectError({ $0 == .unsupportedVersion(found: 9, supported: 1) }) {
            _ = try RunDocument.load(edit(run) { $0["version"] = 9 })
        }
        expectError({ if case .malformed = $0 { true } else { false } }) {
            _ = try RunDocument.load(edit(run) { $0["outcomes"] = [["result": [:]]] })
        }
    }

    @Test func anUnknownCommandNamesItsStep() throws {
        let data = try edit(#require(recorded["opening-voyage"])) { object in
            var steps = object["steps"] as! [[String: Any]]
            steps[4] = ["command": ["teleport": ["ship": "ship.player.1"]]]
            object["steps"] = steps
        }
        expectError({ if case .malformed(let detail) = $0 { detail.contains("steps[4]") } else { false } }) {
            _ = try ReplayTrace.decode(data)
        }
    }

    @Test func editingAStepAfterRecordingIsDetected() throws {
        let data = try edit(#require(recorded["opening-voyage"])) { object in
            var steps = object["steps"] as! [[String: Any]]
            var command = steps[3]["command"] as! [String: Any]
            var buy = command["buy"] as! [String: Any]
            buy["quantity"] = 3
            command["buy"] = buy
            steps[3]["command"] = command
            object["steps"] = steps
        }
        expectError({ if case .malformed(let detail) = $0 { detail.contains("digest mismatch") } else { false } }) {
            _ = try ReplayTrace.decode(data)
        }
        expectError({ if case .malformed(let detail) = $0 { detail.contains("digest mismatch") } else { false } }) {
            _ = try RunDocument.load(data)
        }
    }

    @Test func aStepThisBuildCannotReadStopsTheReplayThereAndIsLocated() throws {
        // Stand-in for a trace from an engine with a command this build lacks:
        // keep the recording's digest consistent, as that engine would.
        let original = try #require(recorded["opening-voyage"])
        var object = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var steps = object["steps"] as! [[String: Any]]
        steps[7] = ["command": ["chartNebula": ["ship": "ship.player.1"]]]
        object["steps"] = steps
        let stepsNode = try node(JSONSerialization.data(withJSONObject: steps))
        let startNode = try #require(node(original)["start"])
        var recording = object["recording"] as! [String: Any]
        recording["trace"] = ReplayTrace.digest(start: startNode, steps: stepsNode)
        object["recording"] = recording
        let data = try JSONSerialization.data(withJSONObject: object)

        expectError({ if case .malformed(let detail) = $0 { detail.contains("steps[7]") } else { false } }) {
            _ = try ReplayTrace.decode(data)
        }
        let loaded = try ReplayTrace.load(data, lenient: true)
        #expect(loaded.trace.steps.count == 7 && loaded.stepCount == 12 && loaded.unreadable?.index == 7)
        let run = try Replayer.run(loaded, label: "older build")
        #expect(run.outcomes.count == 7 && run.failure?.contains("Step 7 cannot be read") == true)
        let comparison = try ReplayComparison(baseline: RunDocument.load(data), candidate: RunDocument.load(run.encoded()))
        #expect(comparison.first?.step == 7 && comparison.first?.aspects == ["stopped"])
        #expect(comparison.divergentSteps == [7])
    }

    @Test func aTamperedRecordingFailsVerification() throws {
        let data = try edit(#require(recorded["opening-voyage"])) { object in
            var recording = object["recording"] as! [String: Any]
            var outcomes = recording["outcomes"] as! [[String: Any]]
            var state = outcomes[6]["state"] as! [String: Any]
            state["digest"] = String(repeating: "0", count: 64)
            outcomes[6]["state"] = state
            recording["outcomes"] = outcomes
            object["recording"] = recording
        }
        let trace = try ReplayTrace.decode(data)
        let run = try Replayer.run(trace, label: "x")
        let comparison = try ReplayComparison(baseline: RunDocument.load(data), candidate: RunDocument.load(run.encoded()))
        #expect(comparison.first?.step == 6)
        #expect(comparison.first?.aspects == ["state"])
        #expect(comparison.divergentSteps == [6])
    }

    @Test func missingOrChangedContentIsRefusedSafely() throws {
        let data = try #require(recorded["opening-voyage"])
        let unknown = try ReplayTrace.decode(edit(data) { object in
            var start = object["start"] as! [String: Any]
            start["scenario"] = "mainBelt2"
            object["start"] = start
            object["recording"] = nil
        })
        expectError({ if case .missingContent = $0 { true } else { false } }) { _ = try Replayer.run(unknown, label: nil) }

        var changed = try ReplayTrace.decode(data)
        changed.start.content.baseCatalog = String(repeating: "f", count: 64)
        changed.recording = nil
        #expect(try Replayer.run(changed, label: nil).failure == nil, "content changes are reported, not fatal, by default")
        expectError({ if case .contentChanged = $0 { true } else { false } }) {
            _ = try Replayer.run(changed, label: nil, strictContent: true)
        }
    }

    @Test func aStartSaveFromAnotherSchemaIsRefusedSafely() throws {
        var trace = try trace()
        trace.start.envelope.schemaVersion = SaveEnvelope.currentSchemaVersion + 1
        trace.recording = nil
        expectError({ if case .restoreFailed(let detail) = $0 { detail.contains("save schema") } else { false } }) {
            _ = try Replayer.run(trace, label: nil)
        }
    }

    @Test func aRestoreStartOpensThroughTheOfflineReconciler() throws {
        let opening = try trace()
        let session = try ReplaySession(start: opening.start)
        for step in opening.steps.prefix(4) { _ = try session.perform(step) }
        let saved = SaveEnvelope(savedAtUnixSeconds: 1_800_000_000, state: session.state, catalog: session.catalog)
        let start = ReplayStart(scenario: "newCareer", launch: .restore, envelope: saved, content: opening.start.content)
        let recorder = try ReplayRecorder(title: "from a save", start: start)
        #expect(recorder.state == session.state)
        try recorder.send(.advanceTime(to: GameTime(elapsedSeconds: session.state.currentTime.elapsedSeconds + 3_600)))
        try recorder.reload(away: 600)
        let data = try recorder.trace(label: nil).encoded()
        let run = try Replayer.run(ReplayTrace.decode(data), label: nil)
        #expect(run.outcomes == recorder.outcomes)

        // A new career opens as GameStore opens one: the pinned state with
        // this build's bundled catalog. Different pins are reported through
        // the base catalog digest, not refused.
        var repinned = opening.start
        repinned.envelope.contentPacks = []
        #expect(try ReplaySession(start: repinned).catalog == GameContent.newCareer.catalog)
    }

    @Test func aFailedRelaunchEndsTheRunAndAnUnquotableCommandIsAnOutcome() throws {
        let json = """
        {"format": "orbit-replay-steps", "version": 1, "title": "unsigned", "scenario": "newCareer",
         "steps": [
          {"command": {"purchase": {"request": {"hull": "hull.nonexistent", "includingEquipment": false}}}},
          {"reload": {"awaySeconds": 60}, "note": "the app never saves an unsigned career"},
          {"command": {"readOrders": {}}}
         ]}
        """
        let script = try ReplayScript.decode(Data(json.utf8))
        let recorder = try ReplayRecorder(title: script.title, scenario: script.scenario)
        let quoted = try recorder.record(script.steps[0])
        guard case .unquotable = quoted.result else { Issue.record("Expected unquotable, got \(quoted.result)"); return }
        let relaunch = try recorder.record(script.steps[1])
        guard case .reloadRejected = relaunch.result else { Issue.record("Expected reloadRejected"); return }
        #expect(recorder.session.halted != nil)
        expectError({ if case .stopped = $0 { true } else { false } }) { try recorder.record(script.steps[2]) }

        let trace = try ReplayTrace(title: "unsigned", start: recorder.session.start, steps: script.steps)
        let run = try Replayer.run(trace, label: nil)
        #expect(run.outcomes.count == 2)
        #expect(run.failure?.hasPrefix("Stopped before step 2") == true)
    }

    @Test func anEngineFailureInsideAStepIsLocatedNotThrown() throws {
        struct BrokenFlight: GameCommandHandling {
            let engine = ReplaySession.productionHandler()
            func transition(for command: GameCommand, from state: GameState, catalog: GameCatalog) -> CommandTransition {
                var transition = engine.transition(for: command, from: state, catalog: catalog)
                if case .accepted(.departed) = transition.result { transition.state.activeJourney?.phaseErrorRadians = .nan }
                return transition
            }
        }
        let data = try #require(recorded["opening-voyage"])
        let run = try Replayer.run(ReplayTrace.decode(data), label: "broken", handler: BrokenFlight())
        #expect(run.outcomes.count == 4)
        #expect(run.failure?.contains("Step 4 (departVoyage): Could not encode the state at activeJourney") == true)
        let comparison = try ReplayComparison(baseline: RunDocument.load(data), candidate: RunDocument.load(run.encoded()))
        #expect(comparison.first?.step == 4 && comparison.first?.aspects == ["stopped"])
    }

    @Test func aChangedStartDoesNotHideTheFirstChangedOutcome() throws {
        let data = try #require(recorded["opening-voyage"])
        var candidate = try Replayer.run(ReplayTrace.decode(data), label: "new layout", handler: PricierBuys())
        candidate.start.digest = String(repeating: "a", count: 64)
        candidate.start.sections["player"] = String(repeating: "b", count: 64)
        let comparison = try ReplayComparison(baseline: RunDocument.load(data), candidate: RunDocument.load(candidate.encoded()))
        #expect(comparison.start?.sections == ["player"])
        #expect(comparison.first?.step == 3)
        #expect(comparison.firstByAspect.first { $0.aspect == "result" }?.step == 3)
        let report = comparison.report()
        #expect(report.contains("DIVERGED at step 3") && report.contains("Start save (before any step)"))
        #expect(report.contains("First      result at step 3"))
    }

    @Test func runsThatBothStoppedAreNeverIdentical() throws {
        let data = try #require(recorded["limit-buy"])
        var run = try Replayer.run(ReplayTrace.decode(data), label: "short")
        run.outcomes.removeLast()
        run.failure = "Step 5 (buy): simulated"
        let report = try run.encoded()
        let comparison = try ReplayComparison(baseline: RunDocument.load(report), candidate: RunDocument.load(report))
        #expect(comparison.first == nil && comparison.start == nil)
        #expect(!comparison.complete && !comparison.identical)
        #expect(comparison.report().contains("INCOMPLETE"))
    }

    @Test func aFieldThisBuildDoesNotReadIsNeverDropped() throws {
        let data = try edit(#require(recorded["opening-voyage"])) { object in
            var steps = object["steps"] as! [[String: Any]]
            var command = steps[3]["command"] as! [String: Any]
            var buy = command["buy"] as! [String: Any]
            buy["limitPrice"] = 12
            command["buy"] = buy
            steps[3]["command"] = command
            object["steps"] = steps
            object["recording"] = nil
        }
        expectError({ if case .malformed(let detail) = $0 { detail.contains("steps[3].command.buy.limitPrice") } else { false } }) {
            _ = try ReplayTrace.decode(data)
        }
        #expect(try ReplayTrace.load(data, lenient: true).unreadable?.index == 3)
        #expect(try RunDocument.inputs(ofTrace: data).steps.count == 12)
    }

    // MARK: Recording hook

    @Test func theRecorderRefusesAStaleQuoteWithoutApplyingIt() throws {
        let recorder = try ReplayRecorder(title: "stale", scenario: "newCareer") { $0.worldSeed = 31 }
        try recorder.send(.signLicense(ReplayScenarios.license))
        let ship = try #require(recorder.state.player.activeShip)
        let quote = try recorder.state.serviceQuote(for: ship, catalog: recorder.catalog)
        try recorder.send(.sell(commodity: CommodityID(rawValue: "commodity.machinery"), quantity: 1, station: ceres, ship: ship))
        let before = recorder.state
        expectError({ if case .unrecordable = $0 { true } else { false } }) { try recorder.send(.service(quote)) }
        #expect(recorder.state == before)
        #expect(recorder.steps.count == 2)
        // A fresh quote records and replays as the request that made it.
        try recorder.send(.service(recorder.state.serviceQuote(for: ship, catalog: recorder.catalog)))
        #expect(recorder.steps.last?.action == .command(.service(ship: ship)))
    }

    @Test func aHandWrittenStepsFileRecordsAndRejectsUnknownCommands() throws {
        let json = """
        {"format": "orbit-replay-steps", "version": 1, "title": "manual", "scenario": "newCareer", "worldSeed": 31,
         "steps": [
          {"command": {"signLicense": {"license": {"name": "Rey Okafor", "callsign": "REPLAY-1", "portrait": "f3",
                                                    "home": "station.ceres-mining-one", "origin": "dockworker"}}}},
          {"command": {"buy": {"commodity": "commodity.water", "quantity": 2,
                               "station": "station.ceres-mining-one", "ship": "ship.player.1"}}, "note": "two water"},
          {"command": {"setPaused": {"paused": true}}},
          {"reload": {"awaySeconds": 86400}},
          {"command": {"setPaused": {"paused": false}}},
          {"reload": {"awaySeconds": 7200, "maxOfflineGameSeconds": 3600}}
         ]}
        """
        let script = try ReplayScript.decode(Data(json.utf8))
        let recorder = try script.record()
        #expect(recorder.outcomes.allSatisfy {
            switch $0.result { case .accepted, .reloaded: true; default: false }
        })
        guard case .reloaded(let last) = recorder.outcomes.last?.result else { Issue.record("Expected a reload"); return }
        #expect(last.advancedGameSeconds == 3_600 && last.wasCapped)
        let replayed = try Replayer.run(ReplayTrace.decode(recorder.trace(label: nil).encoded()), label: nil)
        #expect(replayed.outcomes == recorder.outcomes)

        let unknown = json.replacingOccurrences(of: "\"setPaused\": {\"paused\": true}", with: "\"warp\": {}")
        expectError({ if case .malformed(let detail) = $0 { detail.contains("steps[2]") } else { false } }) {
            _ = try ReplayScript.decode(Data(unknown.utf8))
        }
        let misspelled = json.replacingOccurrences(of: "\"maxOfflineGameSeconds\"", with: "\"maxOfflineSeconds\"")
        expectError({ if case .malformed(let detail) = $0 { detail.contains("steps[5].reload.maxOfflineSeconds") } else { false } }) {
            _ = try ReplayScript.decode(Data(misspelled.utf8))
        }
        let negative = json.replacingOccurrences(of: "\"awaySeconds\": 86400", with: "\"awaySeconds\": -1")
        expectError({ if case .malformed = $0 { true } else { false } }) {
            _ = try ReplayScript.decode(Data(negative.utf8))
        }
        let nullNote = json.replacingOccurrences(of: "\"note\": \"two water\"", with: "\"notee\": null")
        expectError({ if case .malformed(let detail) = $0 { detail.contains("steps[1].notee") } else { false } }) {
            _ = try ReplayScript.decode(Data(nullNote.utf8))
        }
        let topLevel = json.replacingOccurrences(of: "\"worldSeed\": 31", with: "\"worldseed\": 31")
        expectError({ if case .malformed(let detail) = $0 { detail.contains("`worldseed`") } else { false } }) {
            _ = try ReplayScript.decode(Data(topLevel.utf8))
        }
    }

    /// A newer build may add a defaulted field an older trace lacks; that is
    /// not an unread field. A field the file has must read back exactly.
    @Test func aStepIsReadableWhenOnlyTheReadingBuildAddsFields() {
        let file: JSONNode = .object(["buy": .object(["quantity": .number("2"), "lots": .array([.object(["id": .string("a")])])])])
        var paths: [String] = []
        let added: JSONNode = .object(["buy": .object([
            "quantity": .number("2"), "limitPrice": .number("0"),
            "lots": .array([.object(["id": .string("a"), "grade": .string("standard")])]),
        ])])
        ReplayDocument.uncovered(file, by: added, path: "steps[1].command", into: &paths)
        #expect(paths.isEmpty)
        let dropped: JSONNode = .object(["buy": .object(["lots": .array([.object([:])])])])
        ReplayDocument.uncovered(file, by: dropped, path: "steps[1].command", into: &paths)
        #expect(paths == ["steps[1].command.buy.lots[0].id", "steps[1].command.buy.quantity"])
        paths = []
        let changed: JSONNode = .object(["buy": .object(["quantity": .number("3"), "lots": .array([])])])
        ReplayDocument.uncovered(file, by: changed, path: "s", into: &paths)
        #expect(paths == ["s.buy.lots", "s.buy.quantity"])
        // A null the build does not write back may be a misspelled field.
        paths = []
        ReplayDocument.uncovered(.object(["notee": .null]), by: .object([:]), path: "s", into: &paths)
        #expect(paths == ["s.notee"])
        paths = []
        ReplayDocument.uncovered(.object(["note": .null]), by: .object(["note": .null]), path: "s", into: &paths)
        #expect(paths.isEmpty)
        // Keys match byte for byte, not by Unicode equivalence.
        paths = []
        ReplayDocument.uncovered(.object(["Caf\u{E9}": .number("1")]), by: .object(["Cafe\u{301}": .number("1")]), path: "s", into: &paths)
        #expect(paths.count == 1)
    }

    @Test func aKeyChangedOnlyInNormalizationIsListedAsADifference() {
        var list: [ReplayComparison.Difference] = []
        var total = 0
        ReplayComparison.diff(.object(["Caf\u{E9}": .number("1")]), .object(["Cafe\u{301}": .number("1")]),
                              path: "summary", into: &list, total: &total)
        #expect(total == 2)
        #expect(list.map(\.baseline) == [nil, .number("1")] || list.map(\.baseline) == [.number("1"), nil])
    }

    @Test func storedCommandsUseReadableLabelsAndRoundTrip() throws {
        let ship = ShipID(rawValue: "ship.player.1")
        let commands: [ReplayCommand] = [
            .buy(commodity: water, quantity: 2, station: ceres, ship: ship), .readCaptainLog, .saveFor(hull: nil),
            .setPaused(paused: true), .advanceTime(to: GameTime(elapsedSeconds: 86_400)),
            .purchase(request: .init(hull: ShipHullID(rawValue: "hull.mule"), tradeIn: ship)), .install(ship: ship, fit: .stock),
            .declineCampaign(id: "a", step: "b"), .sellArrivalCargo(journey: JourneyID(rawValue: "j"), bids: nil, after: 3),
        ]
        for command in commands {
            let data = try CanonicalJSON.data(command, pretty: false)
            #expect(try JSONDecoder().decode(ReplayCommand.self, from: data) == command)
        }
        let buy = try CanonicalJSON.data(commands[0], pretty: false)
        #expect(String(decoding: buy, as: UTF8.self) ==
            #"{"buy":{"commodity":"commodity.water","quantity":2,"ship":"ship.player.1","station":"station.ceres-mining-one"}}"#)
    }
}
