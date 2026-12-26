import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private typealias Object = OrbitMCP.Object

private final class TestWall: UnixWallClock, @unchecked Sendable {
    var now: Int64 = 0
    func nowUnixSeconds() -> Int64 { now }
}

private final class CaptainsLog: GameSaveRepository, @unchecked Sendable {
    var checkpoint: SaveEnvelope?
    var failing = false
    func load() throws -> SaveLoadResult {
        if let checkpoint { return .loaded(checkpoint) }
        return .missing
    }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws {
        if failing { throw CocoaError(.fileWriteUnknown) }
        checkpoint = envelope
    }
}

@MainActor
struct AgentLinkTests {
    private let wall = TestWall()
    private let log = CaptainsLog()
    private var path: String { NSHomeDirectory() + "/." + UUID().uuidString.prefix(8) }
    private var booking: Object {
        ["requestId": "commission-042", "scope": "system", "withinGameYears": 100,
         "count": 1, "lastingOutcomes": "approved-only"]
    }
    private var pack: Object {
        ["schemaVersion": 1, "namespace": "aurora.docks", "revision": 1, "title": "New foundry",
         "stories": [["id": "new-shift", "slot": "heat", "scope": "Station", "headline": "Shift change",
                      "report": "Arrivals line up.", "update": "The line is in service.", "resolution": "Shift ends.",
                      "leadDays": 30, "durationDays": 160, "recoveryDays": 30,
                      "impacts": [["station": "station.mars-arcadia-exchange",
                                   "commodity": "commodity.ore", "demandMilliPerDay": 260]]]]]
    }

    private func open() throws -> GameStore {
        var scenario = GameContent.coreLoop
        scenario.initialState = try SpaceTraderTests().firstWire().state
        return GameStore(scenario: scenario, repository: log, clock: wall)
    }

    @Test func standingAuthorityIsRevocableSealedAndDurable() async throws {
        var scenario = GameContent.newCareer
        scenario.initialState = try SpaceTraderTests().firstWire(in: scenario).state
        let store = GameStore(scenario: scenario, repository: log, clock: wall)
        let link = store.agentLink, address = path
        let query: Object = ["requestId": "guest-001", "theme": "energy"]
        var terms = WireMandate()
        terms.editor = .shared
        terms.themes = [.energy]
        try link.change(to: .observer, store: store, path: address)
        for tool in [WireTool.agreement, .episode] {
            let result = try await send(tool, tool == .episode ? query : [:], to: store)
            #expect(result["isError"] as? Bool == true)
        }
        try link.change(to: .director, store: store, path: address)
        let before = store.state.player.credits
        log.failing = true
        #expect(throws: ContentError.self) {
            try store.commitCommission { try $0.authorizeMaster(terms, catalog: $1) }
        }
        #expect(store.state.player.credits == before)
        #expect(store.state.ongoingMaster == nil)
        log.failing = false
        try store.commitCommission { try $0.authorizeMaster(terms, catalog: $1) }
        let read = try await send(.agreement, to: store)
        let status = try #require(read["structuredContent"] as? Object)
        #expect(status["guestOpen"] as? Bool == true)
        let denied = try await send(.episode, ["requestId": "blocked", "theme": "industry"], to: store)
        #expect(denied["isError"] as? Bool == true)
        log.failing = true
        let failed = try await send(.episode, query, to: store)
        #expect(failed["isError"] as? Bool == true)
        #expect(store.state.wireEpisodes.isEmpty)
        log.failing = false
        let booked = try await send(.episode, query, to: store)
        let result = try #require(booked["structuredContent"] as? Object)
        #expect(Set(result.keys) == ["agreement", "status", "id"])
        let retry = try await send(.episode, query, to: store)
        #expect((retry["structuredContent"] as? Object)?["id"] as? String == result["id"] as? String)
        #expect(store.state.ongoingMaster?.remaining == terms.count - 1)
        try store.commitCommission { state, _ in try state.stopMaster() }
        link.revoke()
        let reopened = GameStore(scenario: scenario, repository: log, clock: wall)
        #expect(reopened.agentLink.access == .off)
        #expect(reopened.state.player.credits == before - terms.intensity.fee)
        #expect(reopened.state.queuedEpisode != nil)
        #expect(reopened.send(.advanceTime(to: reopened.state.currentTime.addingDays(365 * 200))).wasAccepted)
        #expect(reopened.state.wireEpisodes.count == 1)
        #expect(reopened.state.wireEpisodes.first?.published != nil)
    }

    /// A guest-open series on a career that can save, with Game Master
    /// access on a temporary private socket the caller must revoke.
    private func wireSeries(_ level: AgentAccess = .director) throws -> (GameStore, WireMandate) {
        var scenario = GameContent.newCareer
        scenario.initialState = try SpaceTraderTests().firstWire(in: scenario).state
        let store = GameStore(scenario: scenario, repository: log, clock: wall)
        var terms = WireMandate()
        terms.editor = .shared
        terms.themes = [.energy]
        try store.commitCommission { try $0.authorizeMaster(terms, catalog: $1) }
        try store.agentLink.change(to: level, store: store, path: path)
        return (store, terms)
    }

    /// A guest booked a prepaid issue while the stop plate was open: the
    /// plate showed a larger refund and no sealed issue, so the answer stops
    /// nothing, refunds nothing and keeps the agents' access.
    @Test func stoppingRefusesWhenAGuestBooksWhileThePlateIsOpen() async throws {
        let (store, terms) = try wireSeries()
        let link = store.agentLink
        defer { link.revoke() }
        let shown = WireDeskQuestion.stop(try #require(store.state.ongoingMaster), store: store)
        let booked = try await send(.episode, ["requestId": "guest-late", "theme": "energy"], to: store)
        #expect(booked["isError"] as? Bool != true)
        let before = store.state
        #expect(WireDeskDecision.answer(shown, store: store)
                == "This agreement changed since you opened it. Nothing changed. Ask again to review the current terms.")
        #expect(store.state == before && link.access == .director, "Funds, agreement and access stay as they were")
        #expect(WireDeskDecision.dialog(shown, store: store) { _ in }.identifier == "wire.desk.stale")
        // Asked again, the plate shows the smaller refund and the sealed issue.
        let again = WireDeskQuestion.stop(try #require(store.state.ongoingMaster), store: store)
        #expect(WireDeskDecision.answer(again, store: store) == nil)
        #expect(store.state.player.credits == before.player.credits + (terms.count - 1) * terms.intensity.fee)
        #expect(store.state.queuedEpisode != nil, "The sealed issue keeps its place")
        #expect(link.access == .off, "A successful stop closes the access it showed")
    }

    /// Withdrawing refunds exactly the fee the plate showed, once. A plate
    /// for an issue already withdrawn or published refunds nothing.
    @Test func withdrawingRefundsOnlyTheIssueThatWasShown() async throws {
        let (store, terms) = try wireSeries()
        let link = store.agentLink
        defer { link.revoke() }
        _ = try await send(.episode, ["requestId": "guest-withdraw", "theme": "energy"], to: store)
        let issue = try #require(store.state.queuedEpisode)
        let first = WireDeskQuestion.withdraw(issue, in: store.state)
        let second = WireDeskQuestion.withdraw(issue, in: store.state)
        let plate = WireDeskDecision.dialog(first, store: store) { _ in }
        #expect(plate.identifier == "master.withdraw.plate" && plate.actions.map(\.role) == [.destructive])
        let credits = store.state.player.credits
        #expect(WireDeskDecision.answer(first, store: store) == nil)
        #expect(store.state.player.credits == credits + terms.intensity.fee && store.state.queuedEpisode == nil)
        let after = store.state
        #expect(WireDeskDecision.answer(second, store: store) == "This issue was already published or withdrawn. Nothing changed.")
        #expect(store.state == after, "No second refund")
        #expect(WireDeskDecision.dialog(second, store: store) { _ in }.identifier == "wire.desk.stale")
        #expect(link.access == .director, "Withdrawing never touches agent access")
    }

    /// A pack proposed after the plate opened isn't discarded by it, and
    /// access raised after it isn't closed by it.
    @Test func stoppingNeverDiscardsAProposalOrAccessItDidNotShow() async throws {
        let (store, _) = try wireSeries(.builder)
        let link = store.agentLink
        defer { link.revoke() }
        let shown = WireDeskQuestion.stop(try #require(store.state.ongoingMaster), store: store)
        _ = try await send(.propose, ["pack": pack], to: store)
        let proposal = try #require(link.proposal)
        let before = store.state
        #expect(WireDeskDecision.answer(shown, store: store)
                == "A pack arrived for your review since you opened this. Nothing changed. Ask again to review the current terms.")
        #expect(store.state == before && link.access == .builder && link.proposal == proposal)
        let narrowed = WireDeskQuestion.stop(try #require(store.state.ongoingMaster), store: store)
        try link.change(to: .director, store: store, path: path)
        #expect(WireDeskDecision.answer(narrowed, store: store)
                == "Agent access changed since you opened this. Nothing changed. Ask again to review the current terms.")
        #expect(store.state == before && link.access == .director, "A changed grant is never closed on old terms")
        // What the captain saw is what closes.
        let current = WireDeskQuestion.stop(try #require(store.state.ongoingMaster), store: store)
        #expect(WireDeskDecision.answer(current, store: store) == nil)
        #expect(link.access == .off && link.proposal == nil && store.state.ongoingMaster == nil)
    }

    /// The same level granted again in another window is a new grant: the
    /// old plate can't close it. Nothing changes, and a fresh plate can.
    @Test func stoppingNeverClosesAGrantOpenedAfterThePlate() async throws {
        let (store, _) = try wireSeries(.observer)
        let link = store.agentLink
        defer { link.revoke() }
        let shown = WireDeskQuestion.stop(try #require(store.state.ongoingMaster), store: store)
        let address = path
        try link.change(to: .off, store: store, path: address)
        try link.change(to: .observer, store: store, path: address)
        let fresh = link.session
        let before = store.state
        #expect(WireDeskDecision.answer(shown, store: store)
                == "Agent access was granted again since you opened this. Nothing changed. Ask again to review the current terms.")
        #expect(store.state == before && link.access == .observer && link.session == fresh && link.proposal == nil,
                "Credits, agreement and the new grant stay as they were")
        #expect(WireDeskDecision.dialog(shown, store: store) { _ in }.identifier == "wire.desk.stale")
        let current = WireDeskQuestion.stop(try #require(store.state.ongoingMaster), store: store)
        #expect(WireDeskDecision.answer(current, store: store) == nil)
        #expect(link.access == .off && store.state.ongoingMaster == nil)
    }

    /// With access off the plate closes no grant, so a quiet reset or a
    /// session that opened and closed again doesn't stale it.
    @Test func aStopShownWithAccessOffSurvivesAQuietReset() throws {
        var scenario = GameContent.newCareer
        scenario.initialState = try SpaceTraderTests().firstWire(in: scenario).state
        let store = GameStore(scenario: scenario, repository: log, clock: wall)
        let link = store.agentLink
        defer { link.revoke() }
        try store.commitCommission { try $0.authorizeMaster(WireMandate(), catalog: $1) }
        let shown = WireDeskQuestion.stop(try #require(store.state.ongoingMaster), store: store)
        link.revoke()
        try link.change(to: .observer, store: store, path: path)
        try link.change(to: .off, store: store, path: path)
        #expect(shown.change(in: link) == nil)
        #expect(WireDeskDecision.answer(shown, store: store) == nil)
        #expect(store.state.ongoingMaster == nil && link.access == .off)
    }

    /// A stop that can't be saved leaves the agreement, funds and the
    /// agents' access and proposal exactly as they were.
    @Test func anUnsavedStopLeavesAccessAlone() async throws {
        let (store, _) = try wireSeries(.builder)
        let link = store.agentLink
        defer { link.revoke() }
        _ = try await send(.propose, ["pack": pack], to: store)
        let proposal = try #require(link.proposal)
        let shown = WireDeskQuestion.stop(try #require(store.state.ongoingMaster), store: store)
        let before = store.state
        log.failing = true
        #expect(WireDeskDecision.answer(shown, store: store) != nil)
        log.failing = false
        #expect(store.state == before && link.access == .builder && link.proposal == proposal)
        #expect(WireDeskDecision.answer(shown, store: store) == nil, "Nothing material changed, so the same plate still answers")
        #expect(link.access == .off && link.proposal == nil)
    }

    /// The clock moving on without a booking changes nothing material, so
    /// an open plate still answers; an issue the Wire books does change it.
    @Test func onlyABookingInvalidatesAnOpenStopPlate() throws {
        var scenario = GameContent.newCareer
        scenario.initialState = try SpaceTraderTests().firstWire(in: scenario).state
        let store = GameStore(scenario: scenario, repository: log, clock: wall)
        var terms = WireMandate()
        terms.pace = .frequent
        try store.commitCommission { try $0.authorizeMaster(terms, catalog: $1) }
        let grant = try #require(store.state.ongoingMaster)
        let shown = WireDeskQuestion.stop(grant, store: store)
        #expect(store.send(.advanceTime(to: store.state.currentTime.addingDays(1))).wasAccepted)
        try #require(store.state.ongoingMaster == grant, "A quiet day books nothing")
        #expect(shown.change(in: store.state) == nil, "The plate still stands after a quiet day")
        // Run the calendar until the Wire books an issue on its own.
        for _ in 0..<40 where store.state.ongoingMaster?.accepted == 0 {
            #expect(store.send(.advanceTime(to: store.state.currentTime.addingDays(365))).wasAccepted)
        }
        try #require((store.state.ongoingMaster?.accepted ?? 0) > 0)
        let booked = store.state
        #expect(WireDeskDecision.answer(shown, store: store)?.hasPrefix("This agreement changed since you opened it.") == true)
        #expect(store.state == booked, "The refund owed changed, so nothing is refunded on the old figure")
        let fresh = WireDeskQuestion.stop(try #require(store.state.ongoingMaster), store: store)
        #expect(WireDeskDecision.answer(fresh, store: store) == nil)
        #expect(store.state.player.credits == booked.player.credits + (booked.ongoingMaster?.unusedCredits ?? -1))
    }

    /// The live desk still matches the plate, but catching up the clock
    /// inside the commit books an issue: the synchronized check refuses,
    /// so nothing is refunded on the figure the plate showed.
    @Test func aBookingFoundWhileCatchingUpStopsNothing() throws {
        var scenario = GameContent.newCareer
        scenario.initialState = try SpaceTraderTests().firstWire(in: scenario).state
        let store = GameStore(scenario: scenario, repository: log, clock: wall)
        var terms = WireMandate()
        terms.pace = .frequent
        try store.commitCommission { try $0.authorizeMaster(terms, catalog: $1) }
        // A throwaway copy finds the month the Wire books its first issue;
        // offline catch-up covers at most a game year.
        var copy = scenario
        copy.initialState = store.state
        let probe = GameStore(scenario: copy, repository: CaptainsLog(), clock: TestWall())
        var month = store.state.currentTime
        for _ in 0..<600 where probe.state.ongoingMaster?.accepted == 0 {
            month = month.addingDays(30)
            try #require(probe.send(.advanceTime(to: month)).wasAccepted)
        }
        try #require((probe.state.ongoingMaster?.accepted ?? 0) > 0)
        #expect(store.send(.advanceTime(to: month.addingDays(-90))).wasAccepted)
        let grant = try #require(store.state.ongoingMaster)
        try #require(grant.accepted == 0)
        let credits = store.state.player.credits
        let shown = WireDeskQuestion.stop(grant, store: store)
        store.enterBackground()
        wall.now += 86_400 * 300
        try #require(store.state.ongoingMaster == grant, "The desk on screen hasn't caught up yet")
        #expect(WireDeskDecision.answer(shown, store: store)?.hasPrefix("This agreement changed since you opened it.") == true)
        #expect((store.state.ongoingMaster?.accepted ?? 0) > 0, "Catching up booked an issue")
        #expect(store.state.player.credits == credits, "Nothing refunded on the old figure")
        #expect(log.checkpoint?.state.ongoingMaster?.ended == nil)
    }

    private func send(_ tool: WireTool, _ args: Object = [:], to store: GameStore) async throws -> Object {
        let input = OrbitMCP.encode(["name": tool.rawValue, "arguments": args])
        let response = await store.agentLink.handle(input, store: store)
        return try #require(JSONSerialization.jsonObject(with: response) as? Object)
    }

    @Test func designSchemaAdmitsTheFullRangeOfFactoryClasses() throws {
        let schema = try #require(WireTool.validate.schema["inputSchema"] as? Object)
        func fields(_ object: Object) throws -> Object {
            try #require(object["properties"] as? Object)
        }
        let pack = try #require(fields(schema)["pack"] as? Object)
        let design = try #require(fields(pack)["shipDesign"] as? Object)
        let limits = try fields(design)
        for hull in GameContent.coreLoop.catalog.designClasses {
            let upperBounds = [
                "hold": hull.hold * 120 / 100, "tank": hull.tank * 110 / 100,
                "dryMass": hull.dryMass * 110 / 100, "driveRating": hull.driveRating * 110 / 100,
                "price": hull.price * 125 / 100
            ]
            for (key, value) in upperBounds {
                let field = try #require(limits[key] as? Object)
                #expect(field["type"] as? String == "integer")
                #expect((field["maximum"] as? Int ?? .max) >= value)
            }
        }
    }

    @Test func roleMatrixAndSafeReads() async throws {
        let store = try open()
        let link = store.agentLink
        let original = store.state
        #expect(link.access == .off)
        // The unlicensed fixture has no merchant registry or personal stories.
        try #require(store.catalog.registry == nil && store.catalog.personalCampaigns.isEmpty)
        for level in AgentAccess.allCases {
            try link.change(to: level, store: store, path: path)
            let view = try await send(.observe, to: store)
            let visible = view["structuredContent"] as? Object
            #expect((visible != nil) == (level != .off))
            if let visible {
                #expect(Set(visible.keys) == ["access", "gameSeconds", "paused", "wireOpen", "ports", "routes",
                                              "hulls", "shipyards", "packs", "news", "supplyPrograms", "surpriseAuthor", "industries", "factories",
                                              "builders", "builderChanges", "shipDesigns", "settlements", "workshops", "passengerRoutes", "starliners",
                                              "commissions", "personalStories"])
                // No career references here. Signed careers in
                // careerReferencesListTheCatalogNeverProgress cover them.
                #expect((visible["commissions"] as? [Object])?.isEmpty == true)
                #expect((visible["personalStories"] as? [Object])?.isEmpty == true)
                let models = try #require(visible["hulls"] as? [Object])
                #expect(!models.isEmpty)
                let publicFields = Set(["id", "model", "role", "hold", "tank", "seats", "price", "driveRating", "dryMass",
                                        "builder", "tier", "dealers", "territories", "usedPorts", "serviceProvider",
                                        "systems", "supportsVariant", "designClass", "availability", "parts",
                                        "requiredPaidTrips", "bridge",
                                        "capabilities", "burns", "localServiceOnly", "plating", "cabin", "metres"])
                for entry in models {
                    let key = ShipHullID(rawValue: try #require(entry["id"] as? String))
                    let model = try #require(store.catalog.hulls[key])
                    #expect(entry["bridge"] as? String == BridgeSize(model.tier).rawValue)
                    #expect(entry["requiredPaidTrips"] as? Int == model.tier.qualifyingTrips)
                    #expect(entry["endorsement"] as? String == model.endorsement?.rawValue)
                    #expect(entry["training"] as? String == model.endorsement?.training)
                    let parts = try #require(entry["parts"] as? [Object])
                    #expect(parts.compactMap { $0["id"] as? String } == model.systems.map(\.rawValue))
                    for (part, row) in zip(model.systems, parts) {
                        let sample = model.stockShip(id: .init(rawValue: "ship.sample"), serial: 1).configured(system: part)
                        #expect(row["hold"] as? Int == sample.cargoCapacity)
                        #expect(row["tank"] as? Int == sample.fuelCapacity)
                        #expect(row["seats"] as? Int == model.passengerSeats(on: sample))
                        #expect(row["capabilities"] as? [String] == model.capabilities(on: sample).map(\.rawValue).sorted())
                        #expect(row["fuelSavingPercent"] as? Int == part.spec.saving)
                        #expect(row["firstRigging"] as? Int == model.rigging(for: nil).system)
                    }
                    let expected = model.endorsement == nil ? publicFields : publicFields.union(["training", "endorsement"])
                    if let bay = model.bay {
                        #expect(Set(entry.keys) == expected.union(["reservedBay"]))
                        let area = try #require(entry["reservedBay"] as? Object)
                        #expect(area["storage"] as? String == store.catalog.storage(of: bay)?.rawValue)
                        let eligible = store.catalog.commodities.keys.filter { store.catalog.accepts($0, in: bay) }
                        #expect(area["accepts"] as? [String] == eligible.map(\.rawValue).sorted())
                        #expect(area["commodity"] as? String == bay.commodity.rawValue && area["capacity"] as? Int == bay.capacity)
                    } else {
                        #expect(Set(entry.keys) == expected)
                    }
                }
                #expect((visible["builders"] as? [Object])?.count == 4)
                let gates = try #require(visible["passengerRoutes"] as? [Object])
                #expect(gates.count == store.catalog.passengerNetwork?.routes.count)
                #expect(gates.allSatisfy { ($0["seats"] as? Int ?? 0) > 0 && $0["lead"] == nil && $0["booking"] == nil })
                #expect((visible["starliners"] as? [Object])?.count == store.catalog.starliners.count)
                let plants = try #require(visible["factories"] as? [Object])
                let markets = try #require(visible["ports"] as? [Object])
                for port in markets {
                    let listings = try #require(port["market"] as? [Object])
                    let tanks = listings.filter { $0["storage"] as? String == "cryogenic" }
                    #expect(tanks.compactMap { $0["commodity"] as? String }.sorted() == ["commodity.helium", "commodity.methane"])
                }
                #expect(plants.contains { $0["id"] as? String == "outer.separation" })
                let chips = try #require(plants.first { $0["id"] as? String == "arcadia.fab" })
                #expect((chips["inputs"] as? [Object])?.count == 2)
                #expect(chips["currentOutputMilliPerDay"] as? Int == 100)
                #expect(chips["output"] as? String == "commodity.chips")
                let shifts = try #require(visible["workshops"] as? [Object])
                #expect(shifts.first?["output"] as? String == "commodity.bearings")
                let bids = try #require(visible["settlements"] as? [Object])
                #expect(bids.count == 2)
                #expect(bids.allSatisfy { $0["phase"] as? String == "prospect" && $0["yearsNeeded"] as? Int == 3 })
                #expect(!bids.contains { $0["captain"] != nil || $0["credits"] != nil || $0["orders"] != nil })
                let sites = try #require(visible["industries"] as? [Object])
                #expect(sites.count == store.catalog.industries.count)
                #expect(sites.first?["owner"] is String)
                #expect(sites.first?["reliefLane"] is String)
                for site in sites {
                    #expect(site["capacityPercent"] as? Int == 100)
                    #expect(site["currentInputMilliPerDay"] as? Int == site["inputMilliPerDay"] as? Int)
                    #expect(site["currentOutputMilliPerDay"] as? Int == site["outputMilliPerDay"] as? Int)
                    #expect(site["changedAt"] == nil)
                }
                #expect((visible["ports"] as? [Object])?.count == store.catalog.stations.count)
            }
            for tool in [WireTool.validate, .simulate, .propose] {
                let result = try await send(tool, ["pack": pack], to: store)
                let expected = level == .builder || (level == .director && tool != .propose)
                #expect((result["structuredContent"] != nil) == expected)
            }
            if level == .off || level == .observer {
                let denied = try await send(.commission, booking, to: store)
                #expect(denied["isError"] as? Bool == true)
            }
            #expect((link.proposal != nil) == (level == .builder))
        }
        #expect(store.state == original)
        #expect(!store.catalog.currentPacks.contains { $0.id == "aurora.docks" })
        let proposal = try #require(link.proposal)
        try store.installContent(proposal.data)
        link.dismissProposal()
        #expect(store.catalog.currentPacks.contains { $0.id == "aurora.docks" })
        #expect(link.proposal == nil)
        try link.change(to: .off, store: store)
    }

    @Test func careerReferencesListTheCatalogNeverProgress() async throws {
        var scenario = GameContent.newCareer
        scenario.initialState = try SpaceTraderTests().firstWire(in: scenario).state
        let quiet = GameStore(scenario: scenario, repository: log, clock: wall)
        // A signed dockworker with one paid delivery and no story of their own,
        // and an Own Name captain six paid trips in with the family letter open.
        try #require(quiet.state.captain != nil && quiet.state.ledger.paidTrips > 0 && quiet.state.personalRuns.isEmpty)
        let family = try CaptainLogTests().lives()
        for store in [quiet, family] { try await expectCatalogReferences(store) }
    }

    /// Every non-off role reads commissions and personal stories exactly as
    /// the factory catalog defines them, whatever this captain has done.
    /// Neither career has completed a commission yet, so a limit reduced by
    /// completions would still match here; any added key or value would not.
    private func expectCatalogReferences(_ store: GameStore) async throws {
        let link = store.agentLink, original = store.state
        // Expected entries come from the factory catalog alone, so any
        // captain-specific value or extra key would fail the comparison.
        let factory = GameContent.newCareer.catalog
        let registry = try #require(factory.registry)
        #expect(!registry.commissions.isEmpty && registry.commissions.contains { $0.id.rawValue == "vale" })
        let jobs = registry.commissions.map { NSDictionary(dictionary: ["id": $0.id.rawValue, "sender": $0.sender, "limit": $0.limit]) }
        #expect(factory.personalCampaigns.map(\.id) == ["family", "watch", "belt"])
        let lives = try factory.personalCampaigns.map { arc in
            NSDictionary(dictionary: ["story": arc.id, "origin": try #require(CaptainLives.origins[arc.id]).rawValue,
                                      "title": arc.title, "endings": arc.endings.sorted()])
        }
        #expect(lives.allSatisfy { ($0["endings"] as? [String])?.isEmpty == false })
        for level in AgentAccess.allCases where level != .off {
            try link.change(to: level, store: store, path: path)
            let view = try await send(.observe, to: store)
            let visible = try #require(view["structuredContent"] as? Object)
            let commissions = try #require(visible["commissions"] as? [Object])
            #expect(commissions.map { NSDictionary(dictionary: $0) } == jobs)
            let stories = try #require(visible["personalStories"] as? [Object])
            #expect(stories.map { NSDictionary(dictionary: $0) } == lives)
        }
        try link.change(to: .off, store: store)
        #expect(store.state == original)
    }

    @Test func shipProposalIsDatedOnlyOnApprovalAndSurvivesAClosedLink() async throws {
        let store = try open(), link = store.agentLink
        let draft = try #require(JSONSerialization.jsonObject(with: GameContent.lastCaravel()) as? Object)
        try link.change(to: .builder, store: store, path: path)
        defer { try? link.change(to: .off, store: store) }
        let initial = store.state.currentTime
        let result = try await send(.propose, ["pack": draft], to: store)
        let reply = try #require(result["structuredContent"] as? Object)
        #expect(reply["status"] as? String == "awaiting_captain_review")
        let pending = try #require(link.proposal)
        #expect(store.catalog.shipProductions.isEmpty)
        log.failing = true
        #expect(throws: ContentError.self) { try store.installContent(pending.data) }
        #expect(store.catalog.shipProductions.isEmpty)
        log.failing = false
        store.enterBackground()
        wall.now += 86_400
        try store.installContent(pending.data)
        link.dismissProposal()
        let line = try #require(store.catalog.shipProductions.first)
        #expect(line.announcedAt == store.state.currentTime)
        #expect(line.announcedAt > initial)
        let response = try await send(.observe, to: store)
        let bulletin = try #require(response["structuredContent"] as? Object)
        let yards = try #require(bulletin["shipyards"] as? [Object])
        #expect(yards.first?["phase"] as? String == "announced")
        #expect(yards.first?["launch"] as? Int64 == line.launch.elapsedSeconds)
        let restored = try open()
        #expect(restored.agentLink.access == .off && restored.catalog.shipProductions == [line])
        #expect(restored.state.currentTime == store.state.currentTime)
    }

    @Test func thePublicRegisterOnlyShowsApprovedFilingsAndNeverTheirArtOrPrivateOrders() async throws {
        let store = try open(), link = store.agentLink
        let address = path
        try link.change(to: .builder, store: store, path: address)
        defer { try? link.change(to: .off, store: store) }
        for data in try [GameContent.northlight(), GameContent.meridianClosure()] {
            let pack = try #require(JSONSerialization.jsonObject(with: data) as? Object)
            let before = store.catalog
            let result = try await send(.propose, ["pack": pack], to: store)
            #expect((result["structuredContent"] as? Object)?["status"] as? String == "awaiting_captain_review")
            let waiting = try #require(link.proposal)
            #expect(store.catalog == before)
            log.failing = true
            #expect(throws: ContentError.self) { try store.installContent(waiting.data) }
            #expect(store.catalog == before && link.proposal == waiting)
            log.failing = false
            try store.installContent(waiting.data)
            link.dismissProposal()
        }
        try link.change(to: .observer, store: store, path: address)
        let response = try await send(.observe, to: store)
        let view = try #require(response["structuredContent"] as? Object)
        let hulls = try #require(view["hulls"] as? [Object])
        let clipper = try #require(hulls.first { $0["model"] as? String == "Vesper" })
        #expect(clipper["availability"] as? String == "announced")
        #expect(clipper["metres"] as? Int == 42 && clipper["cabin"] as? String == "courier")
        #expect((clipper["capabilities"] as? [String])?.contains("secureMail") == true)
        #expect(clipper["dealers"] as? [String] == [] && clipper["supportsVariant"] as? Bool == false)
        let designs = try #require(view["shipDesigns"] as? [Object])
        #expect(designs.first?["classHull"] as? String == "hull.swift")
        let makers = try #require(view["builders"] as? [Object])
        #expect(makers.last?["licensedFrom"] as? String == "Kite Packet Works")
        let changes = try #require(view["builderChanges"] as? [Object])
        #expect(changes.first?["serviceName"] as? String == "Outer Rail Cooperative")
        let published = String(decoding: OrbitMCP.encode(view), as: UTF8.self)
        for forbidden in ["png", "checksum", "cargoCapacity", "credits", "activeShip", "worldSeed", "ownedShips"] {
            #expect(!published.contains("\"\(forbidden)\""))
        }
        let restored = try open()
        #expect(restored.agentLink.access == .off && restored.catalog == store.catalog)
    }

    @Test func charterApprovalPublishesTheProductAndBothBidsInOneCheckpoint() async throws {
        let store = try open(), link = store.agentLink
        let draft = try #require(JSONSerialization.jsonObject(with: GameContent.coldChain()) as? Object)
        let item = CommodityID(rawValue: "commodity.gauges.sterile-ice")
        try link.change(to: .builder, store: store, path: path)
        defer { try? link.change(to: .off, store: store) }
        let original = store.state
        let check = try await send(.validate, ["pack": draft], to: store)
        #expect(check["structuredContent"] != nil)
        let dryRun = try await send(.simulate, ["pack": draft, "observeDays": 60], to: store)
        let results = try #require(dryRun["structuredContent"] as? Object)
        let entries = try #require(results["stories"] as? [Object])
        let trial = try #require(entries.first?["industryCharter"] as? Object)
        #expect((trial["bids"] as? [Object])?.count == 2)
        #expect(trial["conditionalOnFunding"] as? Bool == true)
        let proposal = try await send(.propose, ["pack": draft], to: store)
        #expect(proposal["structuredContent"] != nil)
        let pending = try #require(link.proposal)
        #expect(store.catalog.commodities[item] == nil && store.state == original)
        log.failing = true
        #expect(throws: ContentError.self) { try store.installContent(pending.data) }
        #expect(store.catalog.commodities[item] == nil && store.state == original)
        log.failing = false
        try store.installContent(pending.data)
        link.dismissProposal()
        let view = try await send(.observe, to: store)
        let world = try #require(view["structuredContent"] as? Object)
        let plans = try #require(world["settlements"] as? [Object])
        let ice = plans.filter { $0["output"] as? String == item.rawValue }
        #expect(ice.count == 2)
        #expect(ice.allSatisfy { $0["phase"] as? String == "prospect" && $0["residents"] as? Int == 0 })
        let restored = try open()
        #expect(restored.state.markets == store.state.markets)
        #expect(restored.catalog.settlements == store.catalog.settlements)
        #expect(restored.state.markets.values.allSatisfy { $0.listings[item] != nil })
        #expect(restored.agentLink.access == .off)
    }

    @Test func campaignTrialsReuseOnlyTheCurrentGrantAndNeverInstall() async throws {
        let store = try open(), address = path
        let link = store.agentLink
        try link.change(to: .builder, store: store, path: address)
        defer { try? link.change(to: .off, store: store) }
        let original = store.state
        let family = try #require(JSONSerialization.jsonObject(with: GameContent.familyBusiness()) as? Object)
        var args: Object = ["pack": family, "observeDays": 90, "startInDays": 7]
        let first = try await send(.simulate, args, to: store)
        let data = try #require(first["structuredContent"] as? Object)
        let baseline = try #require(data["baselineId"] as? String)
        let stories = try #require(data["stories"] as? [Object])
        let branches = try #require(stories.first?["branches"] as? [Object])
        #expect(branches.count == 10)
        #expect(branches.contains { $0["ending"] as? String == "breakers" })
        #expect(store.state == original)
        #expect(link.proposal == nil)
        store.enterBackground()
        wall.now += 86_400
        args["baselineId"] = baseline
        let again = try await send(.simulate, args, to: store)
        let repeatData = try #require(again["structuredContent"] as? Object)
        #expect(OrbitMCP.encode(data) == OrbitMCP.encode(repeatData))
        #expect(store.state == original)
        let invalid = try await send(.simulate, ["pack": family, "observeDays": 731], to: store)
        #expect(invalid["isError"] as? Bool == true)
        try link.change(to: .director, store: store, path: address)
        let expired = try await send(.simulate, args, to: store)
        #expect(expired["isError"] as? Bool == true)
        #expect(!store.catalog.currentPacks.contains { $0.id == "arcadia.family" })
    }

    @Test func revokedWorkAndFailedWritesLeaveNoReceipt() async throws {
        let store = try open(), address = path
        let link = store.agentLink
        try link.change(to: .director, store: store, path: address)
        let data = OrbitMCP.encode(["name": WireTool.commission.rawValue, "arguments": booking])
        let pending = Task { await link.handle(data, store: store) }
        for _ in 0..<1_000 where !link.checking { await Task.yield() }
        try #require(link.checking)
        try link.change(to: .off, store: store)
        #expect(!FileManager.default.fileExists(atPath: address))
        let denied = try JSONSerialization.jsonObject(with: await pending.value) as? Object
        #expect(denied?["isError"] as? Bool == true)
        #expect(store.state.commissionReceipts.isEmpty)
        try link.change(to: .director, store: store, path: address)
        log.failing = true
        let failed = try await send(.commission, booking, to: store)
        #expect(failed["isError"] as? Bool == true)
        #expect(store.state.commissionReceipts.isEmpty)
        log.failing = false
        let result = try await send(.commission, booking, to: store)
        let receipt = try #require(result["structuredContent"] as? Object)
        let id = try #require(receipt["id"] as? String)
        #expect(Set(receipt.keys) == ["acceptedAt", "id", "status", "withinGameYears"])
        #expect(log.checkpoint?.state.commissionReceipts.first?.id == id)
        let restored = try open()
        #expect(restored.agentLink.access == .off)
        #expect(restored.state.commissionReceipts == store.state.commissionReceipts)
        log.failing = true
        #expect(throws: ContentError.self) {
            try restored.commitCommission { state, _ in try state.cancelSurprise(receipt: id) }
        }
        #expect(restored.state.commissionReceipts.first?.status == .queued)
        log.failing = false
        let cancelled = try restored.commitCommission { state, _ in try state.cancelSurprise(receipt: id) }
        #expect(cancelled.status == .cancelled)
        #expect(log.checkpoint?.state.commissionReceipts == [cancelled])
    }

    @Test func backgroundInspectionIsReadOnlyAndAcceptanceDoesNotDoubleCountElapsedTime() async throws {
        let store = try open(), link = store.agentLink
        try link.change(to: .director, store: store, path: path)
        store.enterBackground()
        let time = store.state.currentTime
        wall.now += 86_400
        let publicState = try await send(.observe, to: store)
        let result = try #require(publicState["structuredContent"] as? Object)
        #expect(result["gameSeconds"] as? Int64 == time.addingDays(1).elapsedSeconds)
        #expect(store.state.currentTime == time)
        #expect(log.checkpoint?.state.currentTime == time)
        _ = try await send(.commission, booking, to: store)
        #expect(store.state.commissionReceipts.first?.acceptedAt == time.addingDays(1))
        wall.now += 86_400
        store.startClock()
        #expect(store.state.currentTime == time.addingDays(2))
        store.stopClock()
    }

    @Test func malformedRequestsCannotReachPrivateDataOrTheCalendar() async throws {
        let store = try open()
        try store.agentLink.change(to: .builder, store: store, path: path)
        for (key, value) in (["scope": "station", "withinGameYears": true, "requestId": "../foo",
                              "count": 2, "lastingOutcomes": "any", "story": pack, "calendar": "private"] as Object) {
            var args = booking
            args[key] = value
            let reply = try await send(.commission, args, to: store)
            #expect(reply["isError"] as? Bool == true)
        }
        let invalid = try await send(.observe, ["save": true], to: store)
        #expect(invalid["isError"] as? Bool == true)
        #expect(store.state.commissionReceipts.isEmpty)
    }

    @Test func protocolDiscoveryAndLegacyRequestsAreSideEffectFree() throws {
        func value(_ method: String, params: Object = [:]) throws -> Object {
            let input = OrbitMCP.encode(["jsonrpc": "2.0", "id": "unit", "method": method, "params": params])
            let data = try #require(OrbitMCP.reply(input) { _ in Issue.record("Unexpected connection"); return Data() })
            let object = try #require(JSONSerialization.jsonObject(with: data) as? Object)
            #expect(object["id"] as? String == "unit")
            return object
        }
        let discovery = try #require(value("server/discover")["result"] as? Object)
        #expect(discovery["resultType"] as? String == "complete")
        let initResult = try #require(value("initialize", params: ["protocolVersion": "2025-11-25"])["result"] as? Object)
        #expect(initResult["protocolVersion"] as? String == "2025-11-25")
        let list = try #require(value("tools/list")["result"] as? Object)
        #expect((list["tools"] as? [Object])?.count == 7)
        let version = ["_meta": ["io.modelcontextprotocol/protocolVersion": "future"]]
        let unsupported = try #require(value("tools/list", params: version)["error"] as? Object)
        #expect(unsupported["code"] as? Int == -32022)
        let malicious = try #require(value("tools/call", params: ["name": "set_balance"])["error"] as? Object)
        #expect(malicious["code"] as? Int == -32602)
        let note = OrbitMCP.encode(["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(OrbitMCP.reply(note) == nil)
        #expect(OrbitMCP.reply(Data("{".utf8)) != nil)
    }

    @Test func signedConnectionOnlyServesTheActiveGrant() async throws {
        let store = try open(), address = path
        let link = store.agentLink
        let query = OrbitMCP.encode(["name": "get_universe", "arguments": Object()])
        try link.change(to: .observer, store: store, path: address)
        let answer = try await Task.detached { try WireSocket.call(query, at: address) }.value
        let result = try #require(JSONSerialization.jsonObject(with: answer) as? Object)
        #expect(result["structuredContent"] != nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: address)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let other = try open()
        #expect(throws: WireSocket.Failure.self) {
            try other.agentLink.change(to: .builder, store: other, path: address)
        }
        try link.change(to: .off, store: store)
        #expect(throws: WireSocket.Failure.self) { try WireSocket.call(query, at: address) }
        try other.agentLink.change(to: .observer, store: other, path: address)
    }

    @Test func libraryControlsFitTheLibraryColumn() async throws {
        let store = try open()
        func render(_ body: some View, maximum: CGFloat = 380) {
            let content = body.padding(20).frame(width: 500)
                .foregroundStyle(PortPalette.ink).background(PortPalette.deepSteel)
                .environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: content)
            let size = host.fittingSize
            #expect(size.width == 500)
            #expect(size.height > 120)
            #expect(size.height < maximum)
        }
        render(CommissionDesk(store: store))
        render(CommissionDesk(store: store, showingSeries: true), maximum: 600)
        try store.agentLink.change(to: .builder, store: store, path: path)
        _ = try await send(.propose, ["pack": pack], to: store)
        render(AgentControls(store: store, review: { _ in }))
        _ = try await send(.commission, booking, to: store)
        render(CommissionDesk(store: store))
    }

    #if SILENT_PREVIEW && ORBIT_WIRE_CHECK
    /// script/check_orbit_mcp.py launches the client outside the game sandbox,
    /// as a desktop MCP host would. The only career here lives in CaptainsLog.
    @Test func externalClient() async throws {
        try #require(Bundle.main.bundleIdentifier?.hasPrefix("com.pandemicsyn.WireQA.") == true)
        let store = try open(), link = store.agentLink
        try link.change(to: .builder, store: store)
        defer { try? link.change(to: .off, store: store) }
        let deadline = ContinuousClock.now + .seconds(90)
        while link.proposal == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let proposal = try #require(link.proposal)
        #expect(store.state.commissionReceipts.count == 1)
        #expect(store.state.commissionReceipts == log.checkpoint?.state.commissionReceipts)
        #expect(!store.catalog.currentPacks.contains { $0.id == "qa.arcadia" })
        #expect(store.state.campaigns.isEmpty)
        // Only the captain can accept. Use the same commit path as the review sheet.
        try store.installContent(proposal.data)
        link.dismissProposal()
        let job = try #require(store.state.campaignOffers.first)
        #expect(job.lane.payment == 1_100)
        let view = try await send(.observe, to: store)
        let data = try #require(view["structuredContent"] as? Object)
        let industries = try #require(data["industries"] as? [Object])
        let works = try #require(industries.first { $0["id"] as? String == "arcadia.works" })
        #expect(works["capacityPercent"] as? Int == 50)
        #expect(works["changedAt"] as? Int64 == store.state.currentTime.elapsedSeconds)
        #expect(works["currentInputMilliPerDay"] as? Int == 240)
        #expect(works["currentOutputMilliPerDay"] as? Int == 80)
        try link.change(to: .off, store: store)
        let reopened = try open()
        #expect(reopened.agentLink.access == .off)
        #expect(reopened.state.commissionReceipts == store.state.commissionReceipts)
        #expect(reopened.state.campaignOffers == [job])
        #expect(reopened.state.campaigns.first?.source.namespace == "qa.arcadia")
        let nextCentury = reopened.state.currentTime.addingDays(36_500)
        #expect(reopened.send(.advanceTime(to: nextCentury)).wasAccepted)
        #expect(reopened.state.commissionReceipts.first?.status == .announced)
        #expect(reopened.state.supplyDecisions.count == 1)
        #expect(reopened.state.needsSupplyReview)
        #expect(reopened.state.campaigns.first?.ending(in: reopened.catalog) == "breakers")
        #expect(reopened.state.markets[job.origin]?.industry?.change.status == .closed)
        #expect(reopened.state.campaignOffers.isEmpty)
        let final = try open()
        #expect(final.state.campaigns == reopened.state.campaigns)
        #expect(final.state.markets[job.origin]?.industry == reopened.state.markets[job.origin]?.industry)

        // Switch to a second, signed, disposable career. The host, never
        // the client, gives it a finite guest allowance.
        var scenario = GameContent.newCareer
        scenario.initialState = try SpaceTraderTests().firstWire(in: scenario).state
        let guestLog = CaptainsLog()
        let visit = GameStore(scenario: scenario, repository: guestLog, clock: wall)
        var terms = WireMandate()
        terms.editor = .guests
        terms.count = 2
        terms.themes = [.energy]
        try visit.commitCommission { try $0.authorizeMaster(terms, catalog: $1) }
        try visit.agentLink.change(to: .builder, store: visit)
        defer { visit.agentLink.revoke() }
        let until = ContinuousClock.now + .seconds(50)
        while visit.agentLink.proposal == nil, ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(visit.agentLink.proposal != nil)
        #expect(visit.state.wireEpisodes.count == 1)
        #expect(visit.state.ongoingMaster?.remaining == 1)
        try visit.commitCommission { state, _ in try state.stopMaster() }
        visit.agentLink.revoke()
        let restored = GameStore(scenario: scenario, repository: guestLog, clock: wall)
        let century = restored.state.currentTime.addingDays(36_500)
        try #require(restored.send(.advanceTime(to: century)).wasAccepted)
        #expect(restored.state.wireEpisodes.map(\.headline) == ["Night crews reopen the old battery vault"])
        #expect(restored.state.ledger.cash.wire == terms.intensity.fee)
    }
    #endif
}
