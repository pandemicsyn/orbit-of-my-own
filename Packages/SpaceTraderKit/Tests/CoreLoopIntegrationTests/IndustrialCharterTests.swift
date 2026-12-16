import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import Testing
import OrbitalMechanics

private let commodity = CommodityID(rawValue: "commodity.gauges.sterile-ice")
private let gateway = StationID(rawValue: "station.earth-luna-gateway")
private let mercury = StationID(rawValue: "station.mercury-helios-forge")

struct IndustrialCharterTests {
    @Test func anAgentCanReviseABidAgainstTheSameUntouchedCareer() throws {
        var game = try OrderTestRun()
        try game.openWire()
        let previous = game.state
        let data = try GameContent.coldChain()
        let result = try #require(game.state.simulateContent(data, catalog: game.catalog).first)
        let trial = try #require(result.industryCharter)
        #expect(result.viable, "\(result.warnings ?? [])")
        #expect(trial.commodity == commodity.rawValue)
        #expect(trial.conditionalOnFunding && trial.bids.count == 2)
        for bid in trial.bids {
            let report = try #require(bid.economy)
            #expect(report.portsWithoutRescue.isEmpty)
            // Four workshop listings and three trading partners.
            #expect(report.markets.count == 7)
            #expect((bid.operatingSeats ?? 0) > (bid.baselineSeats ?? 0))
            #expect((bid.openingDay ?? 0) > SettlementPlan.installationDays)
            for run in [bid.delivery, bid.feed, bid.export] {
                let flight = try #require(run)
                #expect(flight.net > 0 && flight.canReturn)
            }
        }
        let revision = Data(String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\"batchesMilliPerDay\": 62", with: "\"batchesMilliPerDay\": 40").utf8)
        let changed = try #require(game.state.simulateContent(revision, catalog: game.catalog).first?.industryCharter)
        func ice(_ test: CharterTrial) -> EconomyComparison.Market? {
            test.bids.first?.economy?.markets.first { $0.station == gateway.rawValue && $0.commodity == commodity.rawValue }
        }
        #expect(ice(trial)?.baselineStock == ice(changed)?.baselineStock)
        #expect(try #require(ice(trial)?.finalStock) > #require(ice(changed)?.finalStock))
        #expect(game.state == previous)
        #expect(game.catalog.commodities[commodity] == nil)
    }

    @Test func aSignedFlightSurvivesRegistrationAndItsStockReopensExactlyOnce() throws {
        var game = try OrderTestRun()
        let first = try game.first()
        try game.send(.schedule(.route([first]), ship: game.ship))
        let previous = game.catalog
        let flight = game.state.activeJourney
        let updated = try previous.installingContent(GameContent.coldChain(), at: game.now)
        try game.state.openCharters(from: previous, in: updated)
        game.catalog = updated
        #expect(game.state.activeJourney == flight)
        #expect(game.state.markets.values.allSatisfy { $0.listings[commodity] != nil })
        #expect(game.catalog.commodities[commodity]?.cargoUnitsPerItem == 2)
        #expect(game.catalog.settlements[gateway]?.recipe.output == commodity)
        #expect(game.catalog.settlements[mercury]?.rival == gateway)
        let accepted = game.state
        try game.state.openCharters(from: updated, in: updated)
        #expect(game.state == accepted)
        #expect(try updated.resolving(updated.contentPacks) == updated)
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: updated)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        let restored = try OfflineReconciler(clock: CharterClock()).reconcile(
            copy, catalog: previous, commandHandler: CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
        )
        #expect(restored.catalog == updated)
        #expect(restored.state == accepted)
        try game.send(.advanceTime(to: #require(flight?.arrivesAt)))
        #expect(game.state.ledger.voyages.count == 1)
        #expect(game.state.ledger.latest?.manifest == flight?.manifest)
        #expect(game.state.markets[gateway]?.listings[commodity]?.stockMilli != accepted.markets[gateway]?.listings[commodity]?.stockMilli)
        #expect(throws: ContentError.self) { try updated.settingContent("gauges.sterile-ice", enabled: false) }
        var damaged = accepted
        damaged.markets[gateway]?.listings[commodity] = nil
        #expect(throws: CommandRejection.self) { try damaged.restored(in: updated) }
    }

    @Test func badIngredientsConflictsExcessiveDemandAndRevisionsAreRejected() throws {
        let source = try GameContent.coldChain()
        let raw = String(decoding: source, as: UTF8.self)
        let catalog = GameContent.newCareer.catalog
        for (from, to) in [
            ("commodity.water", "commodity.ore"),
            ("commodity.water", "commodity.missing"),
            ("\"unitsIn\": 2", "\"unitsIn\": 4"),
            ("\"annualUnits\": 4", "\"annualUnits\": 300"),
            ("\"basePrice\": 104", "\"basePrice\": 99999999"),
            ("\"unitsOut\": 1", "\"unitsOut\": 9223372036854775807"),
            ("station.earth-luna-gateway", "station.mercury-helios-forge"),
            ("station.mercury-helios-forge", "station.mars-arcadia-exchange"),
            ("\"installer\": \"station.earth-luna-gateway\",", ""),
            ("Sterile Ice", "Iron Ore"),
            ("\"cargoUnits\": 2", "\"credits\": 5, \"cargoUnits\": 2")
        ] {
            let bad = Data(raw.replacingOccurrences(of: from, with: to).utf8)
            #expect(throws: ContentError.self) { try catalog.installingContent(bad) }
        }
        let approved = try catalog.installingContent(source)
        let update = Data(raw.replacingOccurrences(of: "\"revision\": 1", with: "\"revision\": 2").utf8)
        #expect(throws: ContentError.self) { try approved.installingContent(update) }
        #expect(catalog.settlements.count == 2 && approved.settlements.count == 4)
    }
}

private struct CharterClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}
