import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
private let base = GameContent.newCareer.catalog
private let ore = CommodityID(rawValue: "commodity.ore")
private let example = """
{
  "schemaVersion": 1, "namespace": "arcadia.works", "revision": 1,
  "title": "Arcadia workshops",
  "stories": [{
    "id": "late-shift", "headline": "Arcadia adds a night shift",
    "slot": "heat", "scope": "Station",
    "leadDays": 60, "durationDays": 180, "recoveryDays": 40,
    "report": "The foundry has advertised for a third crew.",
    "update": "The electric furnaces are running around the clock.",
    "resolution": "The foundry has filled its order book.",
    "impacts": [{"station":"station.mars-arcadia-exchange", "commodity":"commodity.ore", "demandMilliPerDay": 140}]
  }]
}
"""

private struct Clock: UnixWallClock {
    let time: Int64
    func nowUnixSeconds() -> Int64 { time }
}

extension OrderTestRun {
    mutating func openWire() throws {
        let mars = StationID(rawValue: "station.mars-arcadia-exchange")
        let water = CommodityID(rawValue: "commodity.water")
        let first = try #require(state.board.offers.first { $0.destination == mars && $0.commodity == water })
        try send(.buy(commodity: water, quantity: 8, station: #require(state.player.currentStation), ship: ship))
        try send(.signAndDepart(offer: first.id, burnProfile: .economy, ship: ship))
        try send(.advanceTime(to: #require(state.activeJourney?.arrivesAt)))
    }
}

struct OrbitContentTests {
    @Test(arguments: [1, 31, 812, 998])
    func salvageReplaysThePublishedTimetableIncludingVesta(seed: UInt64) throws {
        var run = try OrderTestRun(seed: seed)
        try run.openWire()
        let index = try #require(run.catalog.stories.firstIndex { $0.kind == .scrap })
        let story = run.catalog.stories[index]
        #expect(story.source?.namespace == "orbit.salvage")
        let ports = ["callisto-freeport", "ceres-mining-one", "vesta-quiet-works", "mars-arcadia-exchange", "earth-luna-gateway",
                     "venus-aerostat-exchange", "mercury-helios-forge"].map { StationID(rawValue: "station." + $0) }
        var control = run
        var original = WorldStory(
            .scrap, .system, "Salvage dividend",
            "All seven exchanges have agreed to grade retired hulls as iron ore. Breakers will sell their first cut in the outer ports. Expect cheaper ore as the scrap reaches the inner yards.",
            update: "The salvage crews have opened the first hulls. Iron is reaching the outer exchanges first and moving inward. Check the local release date before loading ore.",
            resolution: "The last retired hull has cleared the breakers. Ore buyers are looking to the mines again.",
            lead: 300, duration: 710, recovery: 180,
            impacts: ports.enumerated().map { .init($1, ore, supply: 260, batch: 140, delay: [0, 74, 111, 148, 222, 296, 370][$0]) }
        )
        original.source = story.source
        #expect(original == story)
        control.catalog.stories[index] = original
        for _ in 0..<20 where !run.state.liveEvents.contains(where: { $0.kind == .scrap }) {
            let time = try #require(run.state.world?.nextAnnouncement)
            try run.send(.advanceTime(to: time))
            try control.send(.advanceTime(to: time))
        }
        let news = try #require(run.state.liveEvents.first { $0.kind == .scrap })
        let dates = news.impacts.flatMap { [news.begins($0), news.begins($0).addingDays(45)] }
            + [news.recoversAt, news.endsAt, news.endsAt.addingDays(90)]
        for date in dates.sorted() {
            try run.send(.advanceTime(to: date))
            try control.send(.advanceTime(to: date))
            #expect(run.state == control.state)
            for port in ports {
                let price = try run.state.pricing(at: port, for: ore, catalog: run.catalog)
                let old = try control.state.pricing(at: port, for: ore, catalog: control.catalog)
                #expect(price.bid == old.bid)
            }
        }
    }

    @Test func badDocumentsFailBeforeAnyChange() throws {
        for (find, replace) in [
            ("\"schemaVersion\": 1", "\"schemaVersion\": 2"),
            ("arcadia.works", "orbit.salvage"), ("arcadia.works", "../elsewhere"),
            ("\"id\": \"late-shift\"", "\"id\": \"late-shift\", \"script\": \"pay(10)\""),
            ("demandMilliPerDay", "demand"), ("140", "9223372036854775807"),
            ("140", "-1"), ("140", "140, \"delayDays\": 180"),
            ("station.mars-arcadia-exchange", "station.nowhere"), ("commodity.ore", "commodity.bogus"),
            ("\"heat\"", "\"strike\""), ("\"Station\"", "\"System\""),
            ("\"heat\"", "\"heat\", \"artwork\": \"missing\""),
            ("\"leadDays\": 60", "\"leadDays\": -10"),
            ("\"durationDays\": 180", "\"durationDays\": 9223372036854775807")
        ] {
            let data = Data(example.replacingOccurrences(of: find, with: replace).utf8)
            #expect(throws: ContentError.self) { try base.installingContent(data) }
        }
        #expect(throws: ContentError.self) { try base.installingContent(Data(count: ContentPin.maximumBytes + 1)) }
        let doc = try JSONDecoder().decode(OrbitDocument.self, from: Data(example.utf8))
        let duplicates = OrbitDocument(schemaVersion: 1, namespace: doc.namespace, revision: 1, title: doc.title,
                                       requires: nil, assets: nil, stories: doc.stories + doc.stories)
        #expect(throws: ContentError.self) { try base.installingContent(JSONEncoder().encode(duplicates)) }
        #expect(base.contentPacks.count == 1)
    }

    @Test func dependenciesRejectCyclesAndMissingOrDisabledParents() throws {
        func file(_ name: String, revision: Int, requires: String? = nil) throws -> Data {
            let doc = try JSONDecoder().decode(OrbitDocument.self, from: Data(example.utf8))
            return try JSONEncoder().encode(OrbitDocument(
                schemaVersion: 1, namespace: name, revision: revision, title: name,
                requires: requires.map { [.init(namespace: $0, minimumRevision: 1)] }, assets: nil, stories: doc.stories
            ))
        }
        let child = try file("child", revision: 1, requires: "parent")
        #expect(throws: ContentError.self) { try base.installingContent(child) }
        let first = try base.installingContent(file("parent", revision: 1))
        let both = try first.installingContent(child)
        #expect(throws: ContentError.self) { try both.installingContent(child) }
        #expect(throws: ContentError.self) { try both.settingContent("parent", enabled: false) }
        #expect(throws: ContentError.self) { try both.installingContent(file("parent", revision: 2, requires: "child")) }
        let dormant = try both.settingContent("child", enabled: false).settingContent("parent", enabled: false)
        #expect(dormant.stories == base.stories)
        #expect(throws: ContentError.self) { try dormant.settingContent("child", enabled: true) }
        #expect(try dormant.settingContent("parent", enabled: true).settingContent("child", enabled: true) == both)
    }

    @Test func packArtworkIsCheckedAndPinnedWithItsOwnEdition() throws {
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAC0lEQVR4nGNgQAYAAA4AAamRc7EAAAAASUVORK5CYII="))
        func pack(_ bytes: Data, checksum: String) -> Data {
            let asset = #""assets":[{"id":"line","sha256":"\#(checksum)","png":"\#(bytes.base64EncodedString())"}],"stories""#
            return Data(example.replacingOccurrences(of: "\"stories\"", with: asset)
                .replacingOccurrences(of: "\"late-shift\"", with: "\"late-shift\", \"artwork\":\"line\"").utf8)
        }
        let data = pack(png, checksum: ContentPin.digest(png))
        let catalog = try base.installingContent(data)
        let story = try #require(catalog.stories.first { $0.source?.namespace == "arcadia.works" })
        let loaded = try base.resolving(JSONDecoder().decode([ContentPin].self, from: JSONEncoder().encode(catalog.contentPacks)))
        #expect(loaded.illustration(for: story.source) == png)
        #expect(throws: ContentError.self) { try base.installingContent(pack(png, checksum: "bad")) }
        for bytes in [Data("text".utf8), Data(count: 513 * 1024)] {
            #expect(throws: ContentError.self) { try base.installingContent(pack(bytes, checksum: ContentPin.digest(bytes))) }
        }
    }

    @Test func legacyEnvelopeAcquiresBundledPacksAndCorruptPinsFailBeforeCatchUp() throws {
        let old = SaveEnvelope(savedAtUnixSeconds: 0, state: GameContent.coreLoop.initialState)
        let archive = try JSONEncoder().encode(old)
        #expect(!String(decoding: archive, as: UTF8.self).contains("contentPacks"))
        let loader = OfflineReconciler(clock: Clock(time: 0))
        let loaded = try loader.reconcile(JSONDecoder().decode(SaveEnvelope.self, from: archive),
                                          catalog: GameContent.coreLoop.catalog, commandHandler: handler)
        #expect(old.state == loaded.state)
        #expect(loaded.envelope.contentPacks?.count == 1)
        let data = try JSONEncoder().encode(loaded.envelope)
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "Salvage dividend", with: "New headline")
        let damaged = try JSONDecoder().decode(SaveEnvelope.self, from: Data(text.utf8))
        #expect(throws: OfflineReconciliationError.self) {
            try loader.reconcile(damaged, catalog: GameContent.coreLoop.catalog, commandHandler: handler)
        }
    }

    @Test func aPublishedStorySurvivesUpgradeDisableAndColdLoadWithoutTheSource() throws {
        var run = try OrderTestRun()
        run.catalog = try base.installingContent(Data(example.utf8))
        try run.openWire()
        for _ in 0..<160 where !run.state.liveEvents.contains(where: { $0.source?.namespace == "arcadia.works" }) {
            try run.send(.advanceTime(to: #require(run.state.world?.nextAnnouncement)))
        }
        let event = try #require(run.state.liveEvents.first { $0.source?.namespace == "arcadia.works" })
        let revised = example.replacingOccurrences(of: "\"revision\": 1", with: "\"revision\": 2")
            .replacingOccurrences(of: "140", with: "75")
        run.catalog = try run.catalog.installingContent(Data(revised.utf8)).settingContent("arcadia.works", enabled: false)
        #expect(run.catalog.stories == base.stories)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repo = JSONSaveRepository(fileURL: folder.appendingPathComponent("career.json"))
        try repo.save(.init(savedAtUnixSeconds: 0, state: run.state, catalog: run.catalog))
        guard case .loaded(let disk) = try repo.load() else { Issue.record("No save"); return }
        let away = event.endsAt.elapsedSeconds - run.now.elapsedSeconds
        let result = try OfflineReconciler(clock: Clock(time: away)).reconcile(disk, catalog: base, commandHandler: handler)
        try run.send(.advanceTime(to: event.endsAt))
        #expect(result.state == run.state)
        #expect(result.catalog == run.catalog)
        #expect(result.envelope.contentPacks == run.catalog.contentPacks)
        #expect(result.state.world?.history.first { $0.id == event.id }?.source?.revision == 1)
        let active = try result.catalog.settingContent("arcadia.works", enabled: true)
        #expect(active.stories.first { $0.source?.namespace == "arcadia.works" }?.impacts.first?.demand == 75)
        var broken = disk
        broken.contentPacks?.removeAll { $0.id == "arcadia.works" }
        #expect(throws: OfflineReconciliationError.self) {
            try OfflineReconciler(clock: Clock(time: away)).reconcile(broken, catalog: base, commandHandler: handler)
        }
    }
}
