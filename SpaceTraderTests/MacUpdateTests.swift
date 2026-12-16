#if os(macOS)
import AppKit
import GameContent
import GameCore
import GamePersistence
import Testing
@testable import SpaceTrader

@MainActor
struct MacUpdateTests {
    private final class Saves: GameSaveRepository, @unchecked Sendable {
        var last: SaveEnvelope?
        var failing = false
        var writes = 0

        func load() throws -> SaveLoadResult { last.map(SaveLoadResult.loaded) ?? .missing }
        func archiveRejectedSave() throws {}
        func save(_ envelope: SaveEnvelope) throws {
            guard !failing else { throw CocoaError(.fileWriteOutOfSpace) }
            last = envelope
            writes += 1
        }
    }

    private final class Clock: UnixWallClock, @unchecked Sendable {
        var now: Int64 = 100
        func nowUnixSeconds() -> Int64 { now }
    }

    private func store(_ saves: Saves, clock: Clock = Clock()) -> GameStore {
        GameStore(scenario: GameContent.newCareer, repository: saves, clock: clock, uptime: { Double(clock.now) })
    }

    @Test func localBuildsStayOffline() {
        let updates = MacUpdates(currentStore: { self.store(Saves()) }, version: "")
        updates.start()
        updates.setChannel(.beta)
        updates.setAutomaticChecks(true)
        #expect(updates.version == nil && !updates.canCheck && !updates.automaticallyChecks)
        #expect(!updates.sessionActive && updates.availableVersion == nil)
    }

    @Test func channelFollowsInstalledBuildUntilThePlayerChooses() throws {
        let name = "OrbitUpdateTest." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func selection(_ version: String) -> MacUpdates {
            MacUpdates(currentStore: { self.store(Saves()) }, version: version, defaults: defaults)
        }
        #expect(selection("1.0.0").channel.allowed.isEmpty)
        let beta = selection("0.1.0-beta.15")
        #expect(beta.channel.allowed == ["beta"])
        #expect(selection("0.1.0-rc.1").channel == .beta)
        beta.setChannel(.stable)
        #expect(selection("0.1.0-beta.16").channel == .stable)
        beta.setChannel(.beta)
        #expect(selection("0.1.0").channel == .beta)
    }

    @Test func relaunchUsesTheLatestCaptainAndCanBeRetriedAfterASaveFailure() throws {
        let first = Saves(), second = Saves()
        let a = store(first), b = store(second)
        var active = a
        let updates = MacUpdates(currentStore: { active })
        #expect(updates.prepareForRelaunch())
        #expect(first.writes == 0)
        for game in [a, b] {
            let license = try #require(game.catalog.registry?.draft())
            try #require(game.send(.signLicense(license)).wasAccepted)
        }
        let aWrites = first.writes, bWrites = second.writes
        active = b
        second.failing = true
        #expect(!updates.prepareForRelaunch())
        #expect(first.writes == aWrites && second.writes == bWrites)
        second.failing = false
        #expect(updates.prepareForRelaunch())
        #expect(first.writes == aWrites && second.writes == bWrites + 1)
        #expect(second.last?.state == b.state)
    }

    @Test func aRelaunchFromTheMenuBarPreservesOfflineTime() throws {
        let saves = Saves(), clock = Clock()
        let game = store(saves, clock: clock)
        let draft = try #require(game.catalog.registry?.draft())
        try #require(game.send(.signLicense(draft)).wasAccepted)
        game.enterBackground()
        let original = try #require(saves.last)
        clock.now += 3600
        #expect(MacUpdates(currentStore: { game }).prepareForRelaunch())
        #expect(saves.last == original)
    }

    @Test func sparkleCanCallEveryOptionalHook() {
        let updates = MacUpdates(currentStore: { self.store(Saves()) })
        for selector in ["allowedChannelsForUpdater:", "updaterShouldRelaunchApplication:",
                         "standardUserDriverRequestsVersionDisplayer",
                         "supportsGentleScheduledUpdateReminders",
                         "standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:",
                         "standardUserDriverWillHandleShowingUpdate:forUpdate:state:",
                         "standardUserDriverDidReceiveUserAttentionForUpdate:", "standardUserDriverWillFinishUpdateSession"] {
            #expect(updates.responds(to: NSSelectorFromString(selector)), "Missing Sparkle callback \(selector)")
        }
        #expect(GameCompanion.updateInsignia.isTemplate)
        #expect(GameCompanion.updateInsignia.size.width > GameCompanion.insignia.size.width)
    }
}
#endif
