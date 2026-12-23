import Foundation
import GameContent
import GameCore
import GamePersistence
import Testing
@testable import SpaceTrader

/// A new directory, preference domain and pair of clocks for every test.
@MainActor
struct CaptainLibraryTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "CaptainLibraryTests." + UUID().uuidString
    private let wall = CaptainClock()
    private var defaults: UserDefaults? { UserDefaults(suiteName: suite) }

    private func open() -> CaptainLibrary {
        CaptainLibrary(directory: directory, defaults: defaults, clock: wall, uptime: { wall.uptime })
    }

    private func cleanup() {
        try? FileManager.default.removeItem(at: directory)
        defaults?.removePersistentDomain(forName: suite)
    }

    @discardableResult
    private func sign(_ library: CaptainLibrary, _ callsign: String = "FINCH", origin: CaptainOrigin = .ownName) throws -> CaptainSlot {
        var draft = try #require(library.store.catalog.registry?.draft())
        draft.name = "Rita Flynn"
        draft.callsign = callsign
        draft.origin = origin
        try #require(library.store.send(.signLicense(draft)).wasAccepted)
        return try #require(library.current)
    }

    @Test func originalFileNeedsNoSelectorOrMigration() throws {
        defer { cleanup() }
        let scenario = GameContent.newCareer
        let old = GameStore(scenario: scenario, repository: nil, clock: wall, uptime: { 0 })
        let license = try #require(old.catalog.registry?.draft())
        try #require(old.send(.signLicense(license)).wasAccepted)
        let file = directory.appendingPathComponent("captain-v5.json")
        try JSONSaveRepository(fileURL: file).save(SaveEnvelope(savedAtUnixSeconds: wall.now, state: old.state))
        let recovery = directory.appendingPathComponent("captain-v5.recovery-\(UUID()).json")
        try FileManager.default.copyItem(at: file, to: recovery)
        let bytes = try Data(contentsOf: recovery)
        try bytes.write(to: directory.appendingPathComponent("captain-v4.json"))
        let guide = PortGuide(defaults: defaults)
        guide.restart()
        guide.offer(.plan, from: UUID())
        wall.now += 43
        let library = open()
        #expect(library.current == .original)
        #expect(library.store.state.captain == old.state.captain)
        #expect(library.store.state.currentTime.elapsedSeconds == old.state.currentTime.elapsedSeconds + 43)
        #expect(library.store.guide.enabled)
        library.store.guide.offer(.plan, from: UUID())
        #expect(library.store.guide.current == nil)
        let listing = try library.files.list(excluding: nil)
        #expect(listing.captains.map(\.id) == [.original])
        #expect(listing.unavailable == 0)
        #expect(try Data(contentsOf: recovery) == bytes)
        #expect(try library.files.load(.original)?.contentPacks == library.store.catalog.contentPacks)
    }

    @Test func draftCanBeAbandonedOrCancelledWithoutCreatingASave() throws {
        defer { cleanup() }
        let library = open()
        #expect(library.store.persistenceNotice == nil)
        #expect(try library.files.list(excluding: nil).captains.isEmpty)
        let first = try sign(library)
        #expect(first == .original)
        let game = library.store
        let start = game.state.currentTime
        let forecasts = game.forecasts
        wall.uptime += 3.75
        wall.now += 3
        try library.newCaptain()
        #expect(library.returnTo?.callsign == "FINCH")
        #expect(library.current == nil && library.store.needsLicense)
        #expect(!library.store.isClockRunning && !library.store.saveNow())
        #expect(library.store.state.worldSeed != game.state.worldSeed)
        #expect(library.store.forecasts !== forecasts)
        #expect(!game.canSave && !game.isClockRunning)
        #expect(!game.send(.setPaused(true)).wasAccepted)
        #expect(try library.files.selected() == first)
        #expect(try library.files.load(first)?.state.currentTime.elapsedSeconds == start.elapsedSeconds + 3)
        #expect(try library.files.list(excluding: nil).captains.count == 1)
        wall.now += 50
        let draft = library.store
        try library.resume(try #require(library.returnTo?.slot))
        #expect(library.store.state.currentTime.elapsedSeconds == start.elapsedSeconds + 53)
        #expect(library.store.isClockRunning && library.store !== game)
        #expect(library.returnTo == nil)
        // A disappearing window still references the first instance. Its
        // late callbacks must not save over the newly resumed instance.
        game.enterBackground()
        #expect(!game.saveNow())
        #expect(try library.files.load(first)?.state == library.store.state)
        let license = try #require(draft.catalog.registry?.draft())
        #expect(!draft.send(.signLicense(license)).wasAccepted)
        try library.newCaptain()
        wall.now += 8
        let relaunched = open()
        #expect(relaunched.current == first)
        #expect(relaunched.store.state.currentTime.elapsedSeconds == start.elapsedSeconds + 61)
        #expect(try relaunched.files.list(excluding: nil).captains.count == 1)
    }

    @Test func matchingCallsignsKeepSeparateWorldsPacksPromptsAndPauses() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        let one = library.store
        try one.installContent(GameContent.familyBusiness())
        try #require(one.send(.setPaused(true)).wasAccepted)
        one.guide.offer(.load, from: UUID())
        #expect(one.guide.current == .load)
        let paused = one.state
        let firstURL = library.files.repository(for: first).fileURL
        try library.newCaptain()
        #expect(one.guide.current == nil)
        #expect(library.store.catalog == GameContent.newCareer.catalog)
        #expect(library.store.lastResult == nil && library.store.lastEvents.isEmpty)
        #expect(!library.store.state.isPaused && library.store.arrivalSummary == nil)
        let second = try sign(library, origin: .dockworker)
        #expect(first != second)
        library.store.guide.offer(.load, from: UUID())
        #expect(library.store.guide.current == .load)
        library.store.guide.setEnabled(false)
        let another = library.store.state
        #expect(another.player.credits != paused.player.credits)
        #expect(another.worldSeed != paused.worldSeed)
        #expect(!library.store.catalog.currentPacks.contains { $0.id == "arcadia.family" })
        let original = try Data(contentsOf: firstURL)
        wall.now += 28_800
        wall.uptime += 11
        let listing = try library.files.list(excluding: library.current)
        let row = try #require(listing.captains.first)
        #expect(row.license.callsign == "FINCH" && row.id == first && row.paused)
        #expect(row.credits == paused.player.credits && row.ship == paused.player.boardedShip?.displayName)
        #expect(try Data(contentsOf: firstURL) == original)
        try library.resume(first)
        #expect(library.store.state == paused)
        #expect(library.store.catalog == one.catalog)
        #expect(library.store.guide.enabled && library.store.guide.current == nil)
        library.store.guide.offer(.load, from: UUID())
        #expect(library.store.guide.current == nil)
        #expect(!library.store.isClockRunning)
        #expect(try library.files.load(second)?.state.currentTime.elapsedSeconds == another.currentTime.elapsedSeconds + 11)
        wall.now += 88
        try library.resume(second)
        #expect(library.store.state.currentTime.elapsedSeconds == another.currentTime.elapsedSeconds + 99)
        #expect(library.store.state.worldSeed == another.worldSeed)
        #expect(!library.store.guide.enabled)
        library.store.enterBackground()
        let relaunch = open()
        #expect(relaunch.current == second)
        #expect(relaunch.store.state == library.store.state)
        #expect(relaunch.store.catalog == GameContent.newCareer.catalog)
        #expect(try relaunch.files.list(excluding: nil).captains.count == 2)
    }

    @Test func sealedBookingsAndNewShipyardsBelongToTheSigningCaptain() throws {
        defer { cleanup() }
        let original = try SpaceTraderTests().firstWire(in: GameContent.newCareer)
        let saved = SaveEnvelope(savedAtUnixSeconds: wall.now, state: original.state, catalog: original.catalog)
        try CaptainFiles(directory: directory).repository(for: .original).save(saved)

        let library = open()
        let first = library.store
        let plan = try first.state.prepareSurprise(requestID: "original", withinGameYears: 100, catalog: first.catalog)
        let receipt = try first.commitCommission { try $0.acceptSurprise(plan, catalog: $1) }
        try first.installContent(GameContent.northlight())
        try #require(first.send(.setPaused(true)).wasAccepted)
        let design = try #require(first.catalog.shipIntroductions.first)
        try library.newCaptain()
        let second = try sign(library, "MOTH")
        try library.store.installContent(GameContent.meridianClosure())
        let otherCatalog = library.store.catalog
        #expect(library.store.catalog.hulls[design.hull] == nil)
        #expect(library.store.state.commissionReceipts.isEmpty)
        try library.resume(.original)
        #expect(library.store.catalog == first.catalog)
        #expect(library.store.state.commissionReceipts == [receipt])
        library.store.enterBackground()

        let reopened = open()
        #expect(reopened.store.catalog == first.catalog)
        #expect(reopened.store.state.commissionReceipts == [receipt])
        try reopened.resume(second)
        #expect(reopened.store.catalog == otherCatalog)
        #expect(reopened.store.state.commissionReceipts.isEmpty)
    }

    @Test func orderReviewHoldsDoNotTravelAndApprovedRouteCatchesUpOnlyOnce() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        let one = library.store
        let registry = try #require(one.catalog.registry)
        let ship = try #require(one.state.player.activeShip)
        let date = one.state.currentTime.addingDays(15)
        let leg = ScheduledLeg(origin: registry.ceres, destination: StationID(rawValue: "station.mars-arcadia-exchange"),
                               burn: .economy, departure: date, latestDeparture: date, maximumSpend: 1_100)
        try #require(one.send(.schedule(.route([leg]), ship: ship)).wasAccepted)
        one.setClockSpeed(.x10)
        wall.uptime += 0.5
        one.beginOrderReview(UUID())
        #expect(one.isReviewingOrders)
        wall.uptime += 20
        wall.now += 20
        try library.newCaptain()
        let second = try sign(library, "WREN")
        #expect(!library.store.isReviewingOrders && library.store.isClockRunning)
        #expect(library.store.state.orders.active == nil && library.store.clockSpeed == .x1)
        wall.now += 20
        let rows = try library.files.list(excluding: second)
        #expect(rows.captains.first?.hasOrders == true)
        #expect(rows.captains.first?.time == date.addingDays(-10))
        try library.resume(first)
        let inFlight = library.store
        #expect(inFlight.clockSpeed == .x1 && !inFlight.isReviewingOrders)
        #expect(inFlight.state.currentTime == date.addingDays(10))
        let arrival = try #require(inFlight.state.bookedArrival)
        try library.resume(second)
        #expect(library.store.persistenceNotice == nil && !library.store.pendingSoundSummary)
        wall.now += 28_800
        try library.resume(first)
        let landed = library.store
        #expect(landed.state.isPaused && landed.state.currentTime == arrival)
        #expect(landed.state.ledger.voyages.count == 1 && landed.state.orders.latest?.kind == .arrived)
        #expect(landed.pendingSoundSummary && landed.persistenceNotice != nil)
        try library.resume(second)
        #expect(!library.store.pendingSoundSummary && library.store.arrivalSummary == nil)
        try library.resume(first)
        #expect(library.store.state == landed.state)
        #expect(library.store.persistenceNotice == nil && !library.store.pendingSoundSummary)
        #expect(open().store.state == landed.state)
    }
}

private final class CaptainClock: UnixWallClock, @unchecked Sendable {
    var now: Int64 = 1_700_000_000
    var uptime = 10.0
    func nowUnixSeconds() -> Int64 { now }
}

extension CaptainLibraryTests {
    @Test func failureToCheckpointKeepsTheCurrentCareerAndAllHolds() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        try library.newCaptain()
        let second = try sign(library, "EMBER")
        let game = library.store
        let window = UUID()
        game.beginOrderReview(window)
        let file = library.files.repository(for: second).fileURL
        let backup = directory.appendingPathComponent("parked")
        let manager = FileManager.default
        try manager.moveItem(at: file, to: backup)
        try manager.createDirectory(at: file, withIntermediateDirectories: false)
        try Data([1]).write(to: file.appendingPathComponent("blocked"))
        let firstURL = library.files.repository(for: first).fileURL
        let original = try Data(contentsOf: firstURL)
        wall.now += 500
        #expect(throws: ContentError.self) { try library.newCaptain() }
        #expect(throws: ContentError.self) { try library.resume(first) }
        #expect(library.current == second && library.store === game)
        #expect(game.isReviewingOrders && game.canSave)
        #expect(try library.files.selected() == second)
        #expect(try Data(contentsOf: firstURL) == original)
        try manager.removeItem(at: file)
        try manager.moveItem(at: backup, to: file)
        game.endOrderReview(window)
        #expect(game.isClockRunning && game.saveNow())
        try library.resume(first)
        #expect(library.current == first && !library.store.isReviewingOrders)
    }

    @Test func failedSignatureLeavesAnEditableDraftAndNeverOverwritesAnExistingFile() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        try library.newCaptain()
        let game = library.store
        let draft = try #require(game.catalog.registry?.draft())
        let old = try #require(try library.files.load(first))
        let marker = directory.appendingPathComponent("selected-captain")
        let manager = FileManager.default
        let selection = try Data(contentsOf: marker)
        try manager.removeItem(at: marker)
        try manager.createDirectory(at: marker, withIntermediateDirectories: false)
        try Data([1]).write(to: marker.appendingPathComponent("blocked"))
        #expect(!game.send(.signLicense(draft)).wasAccepted)
        #expect(game.needsLicense && !game.isClockRunning && !game.canSave)
        #expect(library.returnTo?.slot == first)
        #expect(try library.files.load(library.slot) == nil)
        #expect(try library.files.load(first) == old)
        try manager.removeItem(at: marker)
        try selection.write(to: marker)

        // A new file that appeared during editing must not be replaced.
        let target = library.files.repository(for: library.slot).fileURL
        let protected = Data("unrecognized save".utf8)
        try protected.write(to: target)
        #expect(!game.send(.signLicense(draft)).wasAccepted)
        #expect(try Data(contentsOf: target) == protected)
        #expect(try library.files.selected() == first)
        try manager.removeItem(at: target)
        try #require(game.send(.signLicense(draft)).wasAccepted)
        #expect(try library.files.selected() == library.current)
        #expect(library.returnTo == nil && game.isClockRunning)
    }

    @Test func unreadableInvalidOrMissingTargetNeverDisplacesAHealthyCaptain() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        try library.newCaptain()
        let second = try sign(library, "MOTH")
        let game = library.store
        let target = library.files.repository(for: first)
        var invalid = try #require(try library.files.load(first))
        invalid.state.player.credits += 1
        try target.save(invalid)
        let rejected = try Data(contentsOf: target.fileURL)
        #expect(throws: OfflineReconciliationError.self) { try library.resume(first) }
        #expect(try Data(contentsOf: target.fileURL) == rejected)
        try Data([0xff]).write(to: target.fileURL)
        #expect(throws: SaveRepositoryError.corruptData) { try library.resume(first) }
        #expect(try library.files.list(excluding: second).unavailable == 1)
        try FileManager.default.removeItem(at: target.fileURL)
        #expect(throws: SaveRepositoryError.readFailed) { try library.resume(first) }
        try FileManager.default.createSymbolicLink(at: target.fileURL, withDestinationURL: library.files.repository(for: second).fileURL)
        #expect(throws: SaveRepositoryError.readFailed) { try library.resume(first) }
        #expect(library.store === game && library.current == second)
        #expect(game.isClockRunning && game.persistenceNotice == nil)
        #expect(try library.files.selected() == second)
    }

    @Test func failedSelectionPreservesOfflineTimeForRetry() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        try library.newCaptain()
        let second = try sign(library, "JUNO")
        let saved = try #require(try library.files.load(first))
        wall.now += 86_400
        let marker = directory.appendingPathComponent("selected-captain")
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        try Data([1]).write(to: marker.appendingPathComponent("blocked"))
        #expect(throws: ContentError.self) { try library.resume(first) }
        #expect(library.current == second && library.store.isClockRunning)
        #expect(try library.files.load(first) == saved)
        try FileManager.default.removeItem(at: marker)
        try library.resume(first)
        #expect(library.store.state.currentTime == saved.state.currentTime.addingDays(1))
        #expect(library.store.persistenceNotice != nil)
        #expect(open().store.state == library.store.state)
    }

    @Test func brokenStartupSelectionOffersOtherCareersWithoutReusingTheDamagedSlot() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        try library.newCaptain()
        let second = try sign(library, "EMBER")
        library.store.enterBackground()
        let file = library.files.repository(for: second).fileURL
        let damaged = Data(#"{"schemaVersion":990}"#.utf8)
        try damaged.write(to: file)
        let fresh = open()
        #expect(fresh.store.needsLicense && !fresh.store.canSave)
        #expect(fresh.store.persistenceNotice != nil)
        #expect(try fresh.files.list(excluding: nil).captains.map(\.id) == [first])
        let third = try sign(fresh, "ASTRA")
        #expect(third != first && third != second)
        #expect(try Data(contentsOf: file) == damaged)
        fresh.store.enterBackground()
        let marker = directory.appendingPathComponent("selected-captain")
        try Data("../captain-v5.json".utf8).write(to: marker)
        let recovery = open()
        #expect(recovery.store.needsLicense && recovery.store.persistenceNotice != nil)
        try recovery.resume(first)
        #expect(open().current == first)
        #expect(try Data(contentsOf: file) == damaged)
    }

    @Test func damagedOriginalWithoutASelectorIsPreservedWhenSigning() throws {
        defer { cleanup() }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = directory.appendingPathComponent("captain-v5.json")
        let bytes = Data("truncated legacy save".utf8)
        try bytes.write(to: original)
        let library = open()
        #expect(library.store.persistenceNotice != nil && library.store.needsLicense)
        #expect(try library.files.selected() == nil)
        let signed = try sign(library)
        #expect(signed != .original)
        #expect(try Data(contentsOf: original) == bytes)
        #expect(try library.files.list(excluding: signed).unavailable == 1)
        #expect(open().current == signed)
    }

    @Test func dashboardFollowsTheSelectionAndAgentWorkExpiresEvenWithTheSameCatalog() async throws {
        defer { cleanup() }
        let library = open()
        let companion = GameCompanion(currentStore: { library.store })
        let first = try sign(library)
        let game = companion.store
        let link = game.agentLink
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent(String(UUID().uuidString.prefix(8))).path
        let pack = try #require(JSONSerialization.jsonObject(with: GameContent.familyBusiness()) as? OrbitMCP.Object)
        func call(_ tool: WireTool, _ arguments: OrbitMCP.Object, in game: GameStore) async throws -> OrbitMCP.Object {
            let data = OrbitMCP.encode(["name": tool.rawValue, "arguments": arguments])
            let result = await game.agentLink.handle(data, store: game)
            return try #require(JSONSerialization.jsonObject(with: result) as? OrbitMCP.Object)
        }
        try link.change(to: .builder, store: game, path: socket)
        let sample = try await call(.simulate, ["pack": pack], in: game)
        let result = try #require(sample["structuredContent"] as? OrbitMCP.Object)
        let baseline = try #require(result["baselineId"] as? String)
        _ = try await call(.propose, ["pack": pack], in: game)
        try #require(link.proposal != nil)

        let data = OrbitMCP.encode(["name": WireTool.simulate.rawValue, "arguments": ["pack": pack]])
        let pending = Task { await link.handle(data, store: game) }
        for _ in 0..<1_000 where !link.checking { await Task.yield() }
        try #require(link.checking)
        try library.newCaptain()
        let cancelled = try JSONSerialization.jsonObject(with: await pending.value) as? OrbitMCP.Object
        #expect(cancelled?["isError"] as? Bool == true)
        #expect(!link.checking && link.access == .off && link.proposal == nil)
        #expect(!FileManager.default.fileExists(atPath: socket))
        #expect(companion.store.needsLicense && companion.store !== game)
        #expect(throws: ContentError.self) { try link.change(to: .builder, store: game, path: socket) }
        try sign(library, "WREN")
        let next = companion.store
        #expect(next.state.captain?.license.callsign == "WREN")
        #expect(next.agentLink.access == .off && next.catalog == game.catalog)
        try next.agentLink.change(to: .builder, store: next, path: socket)
        let expired = try await call(.simulate, ["pack": pack, "baselineId": baseline], in: next)
        #expect(expired["isError"] as? Bool == true)
        try library.resume(first)
        #expect(next.agentLink.access == .off && companion.store.agentLink.access == .off)
        #expect(companion.store.state.captain?.license.callsign == "FINCH")
        companion.updateClock(gameVisible: false, dashboardVisible: false)
        #expect(!library.store.isClockRunning)
        wall.now += 37
        companion.updateClock(gameVisible: false, dashboardVisible: true)
        #expect(library.store.state.currentTime.elapsedSeconds == game.state.currentTime.elapsedSeconds + 37)
    }
}

extension CaptainLibraryTests {
    private func active(_ library: CaptainLibrary) throws -> CaptainSummary {
        let id = try #require(library.current)
        return try #require(CaptainSummary(slot: id, state: library.store.state))
    }

    @Test func deletingAnInactiveNamesakeKeepsTheRunningCareerAndOtherFiles() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        try library.newCaptain()
        let second = try sign(library)
        let running = library.store
        let original = library.files.repository(for: first).fileURL
        let backup = directory.appendingPathComponent("captain-v5.recovery-\(UUID()).json")
        try FileManager.default.copyItem(at: original, to: backup)
        let preserved = try Data(contentsOf: backup)
        let before = try library.files.load(second)
        let inactive = try #require(try library.files.list(excluding: second).captains.first)
        #expect(inactive.license == running.state.captain?.license)
        #expect(running.captainSlot == second)
        defaults?.set(Data([1]), forKey: RadioHistory.storageKey(for: first))
        defaults?.set(Data([2]), forKey: RadioHistory.storageKey(for: second))
        wall.now += 80_000
        try library.delete(inactive)
        #expect(defaults?.data(forKey: RadioHistory.storageKey(for: first)) == nil)
        #expect(defaults?.data(forKey: RadioHistory.storageKey(for: second)) == Data([2]))
        #expect(library.store === running && running.isClockRunning)
        #expect(library.current == second && library.rosterRevision == 1)
        #expect(try library.files.selected() == second)
        #expect(try library.files.load(second) == before)
        #expect(try library.files.load(first) == nil)
        #expect(try Data(contentsOf: backup) == preserved)
        #expect(PortGuide(defaults: defaults).offerOnSigning && !PortGuide(defaults: defaults).enabled)
        #expect(PortGuide(defaults: defaults, captain: second.id).enabled)
        #expect(throws: ContentError.self) { try library.delete(inactive) }
        #expect(open().current == second)
    }

    @Test func deletingCurrentCaptainDoesNotResumeOrAdvanceAnotherOnRestart() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        try library.newCaptain()
        let second = try sign(library, "MOTH")
        let previous = try library.files.load(first)
        let outgoing = library.store
        outgoing.guide.setEnabled(false)
        outgoing.beginOrderReview(UUID())
        let companion = GameCompanion(currentStore: { library.store })
        let socket = NSHomeDirectory() + "/." + UUID().uuidString.prefix(8)
        try outgoing.agentLink.change(to: .builder, store: outgoing, path: socket)
        wall.now += 300
        try library.delete(try active(library))
        #expect(library.current == nil && library.returnTo == nil && library.store.needsLicense)
        #expect(!outgoing.canSave && !outgoing.isReviewingOrders && !outgoing.isClockRunning)
        #expect(!outgoing.send(.setPaused(true)).wasAccepted)
        outgoing.enterBackground()
        outgoing.guide.setEnabled(false)
        #expect(PortGuide(defaults: defaults, captain: second.id).offerOnSigning)
        #expect(companion.store.needsLicense && outgoing.agentLink.access == .off)
        #expect(!FileManager.default.fileExists(atPath: socket))
        #expect(try library.files.load(second) == nil)
        #expect(try library.files.selected() == nil)
        let relaunched = open()
        #expect(relaunched.current == nil && relaunched.store.persistenceNotice == nil)
        #expect(try relaunched.files.load(first) == previous)
        try relaunched.resume(first)
        let saved = try #require(previous)
        #expect(relaunched.store.state.currentTime.elapsedSeconds == saved.state.currentTime.elapsedSeconds + 300)
        #expect(open().current == first)
    }

    @Test func deletingTheOnlyLegacySaveReturnsToAFreshLicenseAndNeverResurrectsIt() throws {
        defer { cleanup() }
        let library = open()
        let old = try sign(library)
        library.store.enterBackground()
        try FileManager.default.removeItem(at: directory.appendingPathComponent("selected-captain"))
        let legacy = open()
        let summary = try active(legacy)
        try legacy.delete(summary)
        #expect(try legacy.files.list(excluding: nil).captains.isEmpty)
        #expect(!legacy.store.saveNow() && legacy.store.needsLicense)
        let reopened = open()
        #expect(reopened.store.needsLicense && reopened.store.persistenceNotice == nil)
        let next = try sign(reopened, "MOTH")
        #expect(try reopened.files.load(old) == nil)
        #expect(try reopened.files.list(excluding: nil).captains.map(\.id) == [next])
        #expect(open().store.state.captain?.license.callsign == "MOTH")
    }

    @Test func deletingTheReturnCaptainKeepsTheUnsignedDraftUsable() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        try library.newCaptain()
        let draft = library.store
        let target = try #require(try library.files.list(excluding: nil).captains.first)
        try library.delete(target)
        #expect(library.store === draft && library.returnTo == nil)
        #expect(try library.files.load(first) == nil)
        #expect(open().store.persistenceNotice == nil)
        let next = try sign(library, "WREN")
        #expect(open().current == next)
    }

    @Test func staleConfirmationAndReplacedOrUnreadableSavesCannotDeleteAnotherCaptain() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        let current = try active(library)
        try library.newCaptain()
        let second = try sign(library)
        #expect(throws: ContentError.self) { try library.delete(current) }
        let target = try #require(try library.files.list(excluding: second).captains.first)
        try library.resume(first)
        #expect(throws: ContentError.self) { try library.delete(target) }
        try library.resume(second)
        let a = library.files.repository(for: first).fileURL
        let b = library.files.repository(for: second).fileURL
        let other = try Data(contentsOf: b)
        try other.write(to: a)
        #expect(throws: ContentError.self) { try library.delete(target) }
        #expect(try Data(contentsOf: a) == other)
        try Data([0xff]).write(to: a)
        #expect(throws: SaveRepositoryError.corruptData) { try library.delete(target) }
        #expect(try Data(contentsOf: a) == Data([0xff]))
        try FileManager.default.removeItem(at: a)
        try FileManager.default.createSymbolicLink(at: a, withDestinationURL: b)
        #expect(throws: SaveRepositoryError.readFailed) { try library.delete(target) }
        #expect(try Data(contentsOf: b) == other)
        #expect(library.current == second && library.rosterRevision == 0)
    }

    @Test func protectedFileRestoresLaunchChoiceIfRemovalFails() throws {
        defer { cleanup() }
        let library = open()
        _ = try sign(library)
        try library.newCaptain()
        let second = try sign(library, "MOTH")
        let game = library.store
        let url = library.files.repository(for: second).fileURL
        let manager = FileManager.default
        let target = try active(library)
        try manager.setAttributes([.immutable: true], ofItemAtPath: url.path)
        defer { try? manager.setAttributes([.immutable: false], ofItemAtPath: url.path) }
        #expect(throws: ContentError.self) { try library.delete(target) }
        #expect(try library.files.selected() == second)
        #expect(try library.files.load(second)?.state.captain?.license == target.license)
        #expect(library.store === game && game.canSave && game.isClockRunning)
        #expect(library.rosterRevision == 0)
    }

    @Test func failedDeletionPreservesTheActiveCaptainAndGuide() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        let target = try active(library)
        let game = library.store
        let marker = directory.appendingPathComponent("selected-captain")
        let file = library.files.repository(for: first).fileURL
        let original = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        #expect(throws: SaveRepositoryError.readFailed) { try library.delete(target) }
        #expect(try Data(contentsOf: file) == original)
        #expect(PortGuide(defaults: defaults).enabled)
        #expect(library.store === game && game.canSave && game.isClockRunning)
        #expect(library.rosterRevision == 0)
    }

    /// The deletion plate keeps to the save it was asked about: a switch,
    /// a new run or another window's change turns its key off, and Cancel
    /// leaves every file and the running career alone.
    @Test func theDeletionPlateFollowsTheExactCaptainAcrossSwitches() throws {
        defer { cleanup() }
        let library = open()
        let first = try sign(library)
        try library.newCaptain()
        let second = try sign(library)
        let running = library.store
        let inactive = try #require(try library.files.list(excluding: second).captains.first)
        #expect(inactive.id == first)
        let current = CaptainDeletion(captain: try active(library))
        let saved = CaptainDeletion(captain: inactive)
        #expect(current != CaptainDeletion(captain: try active(library)), "Each request is its own question")

        var deleted = 0
        let plate = CaptainDeletion.dialog(saved, library: library, listed: true) { deleted += 1 }
        #expect(plate.title == "Delete Rita Flynn?" && plate.reading == "FINCH")
        #expect(plate.identifier == "captains.deletion" && plate.cancel.id == "captains.deletion.cancel")
        #expect(plate.actions.map(\.id) == ["captains.deletion.confirm"])
        #expect(plate.actions.map(\.role) == [.destructive], "Delete is never the Return key")
        #expect(plate.actions[0].isEnabled && plate.message?.contains("can’t be undone") == true)
        #expect(CaptainDeletion.dialog(current, library: library, listed: true) {}.message?.contains("license office") == true)
        plate.cancel.perform()
        #expect(try deleted == 0 && library.files.load(first) != nil && library.store === running)
        #expect(!CaptainDeletion.dialog(saved, library: library, listed: false) {}.actions[0].isEnabled,
                "A save that left the list can't be deleted from an old plate")

        // Switch to the first captain: the old plates now describe the
        // wrong careers, and the library refuses them as well.
        try library.resume(first)
        #expect(!saved.stands(in: library, listed: true), "The saved captain is now the running one")
        #expect(!current.stands(in: library, listed: true), "The former current captain is now a save")
        #expect(throws: ContentError.self) { try library.delete(saved.captain) }
        #expect(throws: ContentError.self) { try library.delete(current.captain) }
        #expect(try library.files.load(first) != nil && library.files.load(second) != nil)

        // A new, unsigned run has no current captain to delete.
        let now = CaptainDeletion(captain: try active(library))
        #expect(now.stands(in: library, listed: false))
        try library.newCaptain()
        #expect(!now.stands(in: library, listed: true))
        #expect(throws: ContentError.self) { try library.delete(now.captain) }
        #expect(library.rosterRevision == 0)
    }
}
