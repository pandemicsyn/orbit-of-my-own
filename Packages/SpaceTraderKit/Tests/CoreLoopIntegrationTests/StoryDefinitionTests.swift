import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

struct StoryDefinitionTests {
    private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
    private let introduction: CaptainMoment = "dispatch.intro"
    private let thanks: CaptainMoment = "dispatch.thanks"
    private let dispatch: CaptainCommission = "dispatch"

    private func withCustomer(_ original: MerchantRegistry, after trigger: StoryCondition) -> MerchantRegistry {
        let lane = FreightLane("Lunar tug reserve", id: "dispatch.reserve", from: mars, to: original.earth,
                               cargo: .init(rawValue: "commodity.fuel"), quantity: 8, payment: 1_320,
                               days: 700, earlyDays: 410, earlyBonus: 180, priorityDays: 240, priorityBonus: 300)
        return MerchantRegistry(
            homes: original.homes, earth: original.earth, ceres: original.ceres, venus: original.venus,
            mail: original.mail, postcardPrompt: original.postcardPrompt,
            milestones: original.milestones + [
                .init(introduction, when: trigger, authorityAt: mars,
                      message: .init("Dispatch", "First call", "Ready for another load, {callsign}?")),
                .init(thanks, when: .completed(dispatch),
                      message: .init("Dispatch", "Delivered", "The tug is back in service.")),
            ],
            commissions: original.commissions + [
                .init(dispatch, sender: "Dispatch", unlockedBy: introduction, lanes: [lane]),
            ], builders: original.builders)
    }

    @Test func fifthCustomerUsesOnlyCatalogDataAndSettlesOnce() throws {
        var game = try OrderTestRun()
        let original = try #require(game.catalog.registry)
        let registry = withCustomer(original, after: .all([
            .origin(.dockworker), .delivered(.arcadiaCoolant), .visited(mars)
        ]))
        game.catalog.registry = registry
        try game.catalog.validateFreight()
        #expect(game.state.captain?.available(dispatch, in: registry) == false)
        let first = try game.first()
        try game.send(.schedule(.route([first]), ship: game.ship))
        game.state = try game.sleep().state
        let record = try #require(game.state.captain)
        #expect(record.available(dispatch, in: registry))
        #expect(record.message(introduction, catalog: game.catalog).text.contains(record.license.callsign))
        let desk = FreightDesk(state: game.state, catalog: game.catalog,
                               planner: .init(transferQuoting: DeterministicTransferCalculator()),
                               windows: false, profiles: [.economy])
        let load = try #require(desk.jobs.first { $0.offer.commission == dispatch }?.best)
        try game.send(.schedule(.route([ScheduledLeg(plan: load)]), ship: game.ship))
        try game.send(.setPaused(false))
        game.state = try game.sleep().state
        let settled = try #require(game.state.captain)
        #expect(settled.completed(dispatch) == 1)
        #expect(!settled.available(dispatch, in: registry))
        #expect(settled.received(thanks))
        // Same title, destination and commodity as the regular lane, but
        // this private order is not a shortcut into Finch's introduction.
        #expect(!settled.received(.finch))
        #expect(try game.sleep().state.captain == settled)
    }

    @Test func newlyAuthoredIntroductionRecognizesPastWorkExactlyOnce() throws {
        var game = try OrderTestRun()
        let first = try game.first()
        try game.send(.schedule(.route([first]), ship: game.ship))
        game.state = try game.sleep().state
        let original = game.state
        let existing = try #require(game.catalog.registry)
        game.catalog.registry = withCustomer(existing, after: .delivered(.arcadiaCoolant))
        game.state = try game.sleep(0).state
        #expect(game.state.captain?.log.last?.id == introduction)
        #expect(game.state.captain?.log.last?.at == original.currentTime)
        #expect(game.state.ledger == original.ledger)
        #expect(game.state.player == original.player)
        #expect(try game.sleep(0).state == game.state)
    }

    @Test func invalidStoryReferencesAndSelfUnlocksAreCaughtWhenAssemblingContent() throws {
        var catalog = GameContent.newCareer.catalog
        let original = try #require(catalog.registry)
        for condition: StoryCondition in [.delivered("missing"), .delivered("dispatch.reserve"),
                                         .completed(dispatch), .received(thanks),
                                         .repaired(.arcadiaCoolant), .any([]), .deliveries(0, at: mars)] {
            catalog.registry = withCustomer(original, after: condition)
            #expect(throws: CommandRejection.self) { try catalog.validateFreight() }
        }
    }
}
