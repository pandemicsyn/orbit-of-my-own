import Foundation
import GameCore
import Testing
@testable import OrbitReplay

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let machinery = CommodityID(rawValue: "commodity.machinery")

struct StandingPresetReplayTests {
    /// Saving, overwriting, a stale request, deleting and a reload replay
    /// to the same outcomes and states, and never move the captain's cash,
    /// ship or clock.
    @Test func presetCommandsRecordAndReplayIdentically() throws {
        let recorder = try ReplayRecorder(title: "standing-presets", scenario: "newCareer") { $0.worldSeed = 31 }
        let license = CaptainLicense(name: "Rey Okafor", callsign: "REPLAY-1", portrait: .f3, home: ceres, origin: .dockworker)
        try recorder.send(.signLicense(license))
        let ship = try #require(recorder.state.player.activeShip)
        try recorder.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship))
        // Standing orders start from an empty hold.
        let hold = try #require(recorder.state.player.boardedShip).cargo
        for item in hold.keys.sorted(by: { $0.rawValue < $1.rawValue }) where hold[item, default: 0] > 0 {
            try recorder.send(.sell(commodity: item, quantity: hold[item, default: 0], station: ceres, ship: ship))
        }
        #expect(recorder.state.player.boardedShip?.lots.isEmpty == true)
        let before = recorder.state
        var line = StandingOrders(home: ceres, work: .mixed, trips: 6, maximumSpend: 2_000, cashReserve: 100)
        line.stopAtCash = before.player.credits + 10_000
        try recorder.send(.saveStandingPreset(line, name: "Ceres  nights", replacing: nil))
        let first = try #require(recorder.state.standingPresets.first).version
        var shorter = line
        shorter.trips = 2
        try recorder.send(.saveStandingPreset(shorter, name: "Ceres short", replacing: first))
        let stale = try recorder.send(.saveStandingPreset(line, name: "Stale", replacing: first), note: "Stale: refused")
        guard case .rejected(let rejection) = stale.result else { Issue.record("Expected a stale refusal"); return }
        #expect(rejection.reason == .staleQuote)
        try recorder.send(.saveStandingPreset(line, name: "Second", replacing: nil))
        try recorder.reload(away: 3_600)
        let second = try #require(recorder.state.standingPresets.last).version
        try recorder.send(.deleteStandingPreset(second))
        try recorder.send(.deleteStandingPreset(second), note: "Already deleted: refused")
        #expect(recorder.state.standingPresets.map(\.name) == ["Ceres short"])
        #expect(recorder.state.standingPresets.first?.orders == shorter)
        #expect(recorder.state.player.credits == before.player.credits && recorder.state.player.ownedShips == before.player.ownedShips)
        // Approve the loaded preset, then edit presets while it runs.
        let loaded = try #require(recorder.state.standingPresets.first)
        let approval = try recorder.send(.schedule(.standing(loaded.orders), ship: ship), note: "Approve the loaded strategy")
        guard case .accepted = approval.result else { Issue.record("Expected approval: \(approval.result)"); return }
        let running = recorder.state.orders
        #expect(running.active?.standing == shorter && running.standing?.terms == shorter)
        try recorder.send(.saveStandingPreset(line, name: "Ceres long", replacing: loaded.version), note: "Overwrite while running")
        try recorder.send(.saveStandingPreset(line, name: "Ceres other", replacing: nil))
        #expect(recorder.state.orders == running)
        try recorder.reload(away: 8 * 3_600, note: "Overnight: the approved terms fly")
        #expect(recorder.state.orders.standing?.terms == shorter)

        let data = try recorder.trace(label: "test").encoded()
        let trace = try ReplayTrace.decode(data)
        #expect(try trace.encoded() == data)
        let run = try Replayer.run(trace, label: "again")
        #expect(run.failure == nil)
        #expect(run.outcomes == recorder.outcomes)
        let comparison = try ReplayComparison(baseline: RunDocument.load(data), candidate: RunDocument.load(run.encoded()))
        #expect(comparison.identical, "\(comparison.report())")
        let names = trace.steps.compactMap { step -> String? in
            if case .command(let command) = step.action { return command.name }
            return nil
        }
        #expect(names.filter { $0 == "saveStandingPreset" }.count == 6)
        #expect(names.contains("schedule"))
        #expect(names.filter { $0 == "deleteStandingPreset" }.count == 2)
    }

    @Test func presetCommandsUseReadableLabelsAndRoundTrip() throws {
        var line = StandingOrders(home: ceres, maximumSpend: 500, cashReserve: 0)
        line.stopAtCash = 9_000
        let version = StandingPreset.Version(id: 3, revision: 7)
        let commands: [ReplayCommand] = [
            .saveStandingPreset(orders: line, name: "Night run", replacing: nil),
            .saveStandingPreset(orders: line, name: "Night run", replacing: version),
            .deleteStandingPreset(version: version),
        ]
        for command in commands {
            let data = try CanonicalJSON.data(command, pretty: false)
            #expect(try JSONDecoder().decode(ReplayCommand.self, from: data) == command)
        }
        let delete = try CanonicalJSON.data(commands[2], pretty: false)
        #expect(String(decoding: delete, as: UTF8.self) == #"{"deleteStandingPreset":{"version":{"id":3,"revision":7}}}"#)
        let save = String(decoding: try CanonicalJSON.data(commands[1], pretty: false), as: UTF8.self)
        #expect(save.contains(#""name":"Night run""#) && save.contains(#""replacing":{"id":3,"revision":7}"#))
        #expect(save.contains(#""stopAtCash":9000"#))
    }
}
