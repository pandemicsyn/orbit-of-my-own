import Foundation
import GameContent
import GameCore
import Testing
@testable import GamePersistence

struct GamePersistenceTests {
    @Test
    func repositoryRoundTripsCurrentFoundationEnvelope() throws {
        let location = temporarySaveURL()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }

        let envelope = SaveEnvelope(
            savedAtUnixSeconds: 8_836_128_000,
            state: GameContent.coreLoop.initialState
        )
        let repository = JSONSaveRepository(fileURL: location)

        try repository.save(envelope)

        #expect(try repository.load() == .loaded(envelope))
        #expect(envelope.schemaVersion == SaveEnvelope.currentSchemaVersion)
    }

    @Test
    func missingSaveIsANormalLoadResult() throws {
        let location = temporarySaveURL()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }

        #expect(try JSONSaveRepository(fileURL: location).load() == .missing)
    }

    @Test
    func corruptSaveIsRecoverableAndDistinctFromMissing() throws {
        let location = temporarySaveURL()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: location.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not-json".utf8).write(to: location)

        #expect(throws: SaveRepositoryError.corruptData) {
            try JSONSaveRepository(fileURL: location).load()
        }
    }

    @Test
    func multipleRecoveriesPreserveEvenUndecodableBytes() throws {
        let url = temporarySaveURL()
        let folder = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let repo = JSONSaveRepository(fileURL: url)
        let malformed = [Data([0xff, 0x00]), Data("partial".utf8)]
        for data in malformed {
            try data.write(to: url)
            try repo.archiveRejectedSave()
            #expect(try Data(contentsOf: url) == data)
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let copies = try files.filter { $0.lastPathComponent != url.lastPathComponent }.map { try Data(contentsOf: $0) }
        #expect(copies.count == 2)
        #expect(Set(copies) == Set(malformed))
    }

    @Test
    func unsupportedSchemaIsReportedBeforePayloadDecode() throws {
        let location = temporarySaveURL()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(
            at: location.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(#"{"schemaVersion":999,"state":"not-a-current-state"}"#.utf8).write(to: location)

        #expect(throws: SaveRepositoryError.unsupportedSchemaVersion(
            found: 999,
            supported: SaveEnvelope.currentSchemaVersion
        )) {
            try JSONSaveRepository(fileURL: location).load()
        }
    }

    @Test
    func saveAtomicallyOverwritesAnExistingEnvelope() throws {
        let location = temporarySaveURL()
        defer { try? FileManager.default.removeItem(at: location.deletingLastPathComponent()) }
        let repository = JSONSaveRepository(fileURL: location)
        let original = SaveEnvelope(savedAtUnixSeconds: 100, state: scenario.initialState)
        var replacementState = scenario.initialState
        replacementState.player.credits = 77
        let replacement = SaveEnvelope(savedAtUnixSeconds: 200, state: replacementState)

        try repository.save(original)
        try repository.save(replacement)

        #expect(try repository.load() == .loaded(replacement))
        #expect(FileManager.default.fileExists(atPath: location.path))
    }

    @Test
    func aChangedStationNetworkOrCorruptMarketFailsBeforeTheClockStarts() throws {
        let source = scenario.initialState
        let port = try #require(source.player.currentStation)
        let commodity = try #require(source.markets[port]?.listings.keys.first)
        let clock = OfflineReconciler(clock: FixedClock(now: 500))
        func rejects(_ state: GameState, _ catalog: GameCatalog, at line: SourceLocation = #_sourceLocation) {
            let file = SaveEnvelope(savedAtUnixSeconds: 500, state: state)
            #expect(throws: OfflineReconciliationError.self, sourceLocation: line) {
                try clock.reconcile(file, catalog: catalog, commandHandler: RejectEveryCommandHandler())
            }
        }

        var expanded = scenario.catalog
        var annex = try #require(expanded.stations[port])
        annex.id = StationID(rawValue: "station.ceres-annex")
        expanded.stations[annex.id] = annex
        rejects(source, expanded)
        var damaged = source
        damaged.markets[port]?.listings.removeValue(forKey: commodity)
        rejects(damaged, scenario.catalog)
        damaged = source
        damaged.markets[port]?.listings[commodity]?.stockMilli = -1
        rejects(damaged, scenario.catalog)
        damaged = source
        damaged.markets[port]?.lastUpdatedAt = source.currentTime.addingDays(1)
        rejects(damaged, scenario.catalog)
    }

    @Test
    func noElapsedWallTimeCheckpointsWithoutCallingTheHandler() throws {
        let envelope = SaveEnvelope(savedAtUnixSeconds: 500, state: scenario.initialState)
        let reconciler = OfflineReconciler(
            clock: FixedClock(now: 500),
            gameSecondsPerRealSecond: 10
        )

        let summary = try reconciler.reconcile(
            envelope,
            catalog: scenario.catalog,
            commandHandler: RejectEveryCommandHandler()
        )

        #expect(summary.elapsedRealSeconds == 0)
        #expect(summary.advancedGameSeconds == 0)
        #expect(summary.state == envelope.state)
        #expect(summary.envelope.savedAtUnixSeconds == 500)
    }

    @Test
    func backwardWallClockCountsAsZeroAndPreservesMonotonicCheckpoint() throws {
        let envelope = SaveEnvelope(savedAtUnixSeconds: 500, state: scenario.initialState)
        let reconciler = OfflineReconciler(
            clock: FixedClock(now: 400),
            gameSecondsPerRealSecond: 10
        )

        let summary = try reconciler.reconcile(
            envelope,
            catalog: scenario.catalog,
            commandHandler: RejectEveryCommandHandler()
        )

        #expect(summary.elapsedRealSeconds == 0)
        #expect(summary.advancedGameSeconds == 0)
        #expect(summary.envelope.savedAtUnixSeconds == 500)
    }

    @Test
    func authoredRateBecomesOneExplicitAdvanceTimeCommand() throws {
        let envelope = SaveEnvelope(savedAtUnixSeconds: 100, state: scenario.initialState)
        let reconciler = OfflineReconciler(
            clock: FixedClock(now: 105),
            gameSecondsPerRealSecond: 20,
            maxOfflineGameSeconds: 1_000
        )

        let summary = try reconciler.reconcile(
            envelope,
            catalog: scenario.catalog,
            commandHandler: AdvancingHandler()
        )

        #expect(summary.elapsedRealSeconds == 5)
        #expect(summary.advancedGameSeconds == 100)
        #expect(summary.state.currentTime.elapsedSeconds == envelope.state.currentTime.elapsedSeconds + 100)
        #expect(summary.envelope.savedAtUnixSeconds == 105)
        #expect(!summary.wasCapped)
    }

    @Test
    func offlineProgressCapsAt365GameDays() throws {
        let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: scenario.initialState)
        let reconciler = OfflineReconciler(clock: FixedClock(now: 366 * 86_400))

        let summary = try reconciler.reconcile(
            envelope,
            catalog: scenario.catalog,
            commandHandler: AdvancingHandler()
        )

        #expect(summary.advancedGameSeconds == 365 * 86_400)
        #expect(summary.wasCapped)
        #expect(summary.envelope.savedAtUnixSeconds == 366 * 86_400)
    }

    @Test
    func extremeWallValuesAndRatesSaturateWithoutTrapping() throws {
        var state = scenario.initialState
        state.currentTime = GameTime(elapsedSeconds: Int64.max - 25)
        let envelope = SaveEnvelope(savedAtUnixSeconds: Int64.min, state: state)
        let reconciler = OfflineReconciler(
            clock: FixedClock(now: Int64.max),
            gameSecondsPerRealSecond: Int64.max,
            maxOfflineGameSeconds: Int64.max
        )

        let summary = try reconciler.reconcile(
            envelope,
            catalog: scenario.catalog,
            commandHandler: AdvancingHandler()
        )

        #expect(summary.elapsedRealSeconds == Int64.max)
        #expect(summary.advancedGameSeconds == 25)
        #expect(summary.state.currentTime.elapsedSeconds == Int64.max)
        #expect(!summary.wasCapped)
    }

    @Test
    func rejectedAdvanceThrowsAndLeavesLoadedEnvelopeAsRecoveryPoint() {
        let envelope = SaveEnvelope(savedAtUnixSeconds: 100, state: scenario.initialState)
        let reconciler = OfflineReconciler(
            clock: FixedClock(now: 101),
            gameSecondsPerRealSecond: 10
        )
        let rejection = CommandRejection(reason: .invalidState, message: "test rejection")

        #expect(throws: OfflineReconciliationError.commandRejected(rejection)) {
            try reconciler.reconcile(
                envelope,
                catalog: scenario.catalog,
                commandHandler: RejectEveryCommandHandler(rejection: rejection)
            )
        }
        #expect(envelope.savedAtUnixSeconds == 100)
        #expect(envelope.state == scenario.initialState)
    }

    @Test
    func transitionEventsArePropagatedAndArrivalDoesNotReplayAfterCheckpoint() throws {
        let ship = try #require(scenario.initialState.player.activeShip)
        let origin = StationID(rawValue: "station.ceres-mining-one")
        let destination = StationID(rawValue: "station.mars-arcadia-exchange")
        let journey = JourneyID(rawValue: "journey.persistence-test")
        var travelingState = scenario.initialState
        let vessel = try #require(travelingState.player.boardedShip)
        travelingState.player.ownedShips[ship]?.fuel -= 1
        travelingState.player.currentStation = nil
        travelingState.activeJourney = ActiveJourney(
            ship: ship,
            origin: origin,
            destination: destination,
            departedAt: travelingState.currentTime,
            arrivesAt: GameTime(elapsedSeconds: travelingState.currentTime.elapsedSeconds + 10),
            id: journey, fuelCommitted: 1, projectedArrivalFuel: vessel.fuel - 1,
            manifest: FlightManifest(cargo: try vessel.manifest())
        )
        let loaded = SaveEnvelope(savedAtUnixSeconds: 100, state: travelingState)
        let firstReconciler = OfflineReconciler(
            clock: FixedClock(now: 101),
            gameSecondsPerRealSecond: 10
        )

        let first = try firstReconciler.reconcile(
            loaded,
            catalog: scenario.catalog,
            commandHandler: ArrivalAwareHandler()
        )
        let event = GameEvent.arrived(
            journey: journey,
            ship: ship,
            origin: origin,
            destination: destination,
            arrivedAt: travelingState.activeJourney!.arrivesAt
        )

        #expect(first.events == [event])
        #expect(first.state.activeJourney == nil)
        #expect(first.state.player.currentStation == destination)

        let second = try firstReconciler.reconcile(
            first.envelope,
            catalog: scenario.catalog,
            commandHandler: ArrivalAwareHandler()
        )

        #expect(second.events.isEmpty)
        #expect(second.advancedGameSeconds == 0)
        #expect(second.state == first.state)
    }

    private var scenario: GameScenario { GameContent.coreLoop }

    private func temporarySaveURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("GamePersistenceTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("save.json", isDirectory: false)
    }
}

private struct FixedClock: UnixWallClock {
    let now: Int64

    func nowUnixSeconds() -> Int64 { now }
}

private struct AdvancingHandler: GameCommandHandling {
    func transition(
        for command: GameCommand,
        from state: GameState,
        catalog: GameCatalog
    ) -> CommandTransition {
        guard case .advanceTime(let target) = command else {
            return rejected(state, message: "Expected advanceTime")
        }

        var next = state
        next.currentTime = target
        return CommandTransition(
            state: next,
            result: .accepted(.timeAdvanced(from: state.currentTime, to: target))
        )
    }
}

private struct RejectEveryCommandHandler: GameCommandHandling {
    var rejection = CommandRejection(reason: .invalidState, message: "handler must not be called")

    func transition(
        for command: GameCommand,
        from state: GameState,
        catalog: GameCatalog
    ) -> CommandTransition {
        CommandTransition(state: state, result: .rejected(rejection))
    }
}

private struct ArrivalAwareHandler: GameCommandHandling {
    func transition(
        for command: GameCommand,
        from state: GameState,
        catalog: GameCatalog
    ) -> CommandTransition {
        guard case .advanceTime(let target) = command else {
            return rejected(state, message: "Expected advanceTime")
        }

        var next = state
        next.currentTime = target
        var events: [GameEvent] = []

        if let journey = state.activeJourney, target >= journey.arrivesAt {
            next.activeJourney = nil
            next.player.currentStation = journey.destination
            events.append(.arrived(
                journey: journey.id,
                ship: journey.ship,
                origin: journey.origin,
                destination: journey.destination,
                arrivedAt: journey.arrivesAt
            ))
        }

        return CommandTransition(
            state: next,
            result: .accepted(.timeAdvanced(from: state.currentTime, to: target)),
            events: events
        )
    }
}

private func rejected(_ state: GameState, message: String) -> CommandTransition {
    CommandTransition(
        state: state,
        result: .rejected(CommandRejection(reason: .invalidState, message: message))
    )
}
