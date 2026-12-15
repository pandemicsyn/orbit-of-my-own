import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private func booked(_ seed: UInt64 = 31, id: String = "commission-042") throws -> OrderTestRun {
    var run = try OrderTestRun(seed: seed)
    try run.openWire()
    let original = run.state
    let plan = try run.state.prepareSurprise(requestID: id, withinGameYears: 100, catalog: run.catalog)
    #expect(run.state == original)
    try run.state.acceptSurprise(plan, catalog: run.catalog)
    return run
}

struct WireCommissionTests {
    private func paidTrip(_ lane: FreightLane, at state: GameState, catalog: GameCatalog) throws -> LegProjection? {
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        let id = ShipID(rawValue: "test.supplier")
        for model in catalog.hullsByPrice {
            let ship = model.stockShip(id: id, serial: 0)
            guard catalog.canHaul(lane, on: ship) else { continue }
            var trader = state
            trader.captain = nil
            trader.player = PlayerState(credits: 10_000, ownedShips: [id: ship], activeShip: id,
                                        currentStation: lane.origin)
            trader.board = .posted(for: trader, catalog: catalog)
            trader.board.offers.removeAll { $0.lane.id != lane.id }
            guard !trader.board.offers.isEmpty else { return nil }
            let desk = FreightDesk(state: trader, catalog: catalog, planner: planner,
                                   windows: false, destinations: [lane.destination])
            guard let plan = desk.jobs.first?.best, plan.affordable, plan.forecast.net > 0 else { continue }
            return try planner.project(ScheduledLeg(plan: plan), from: trader, catalog: catalog)
        }
        return nil
    }

    @Test func everyDesignSupportsPaidFreightInBothFutures() throws {
        let designs = GameContent.newCareer.catalog.surpriseTemplates
        #expect(designs.count >= 6)
        #expect(Set(designs.compactMap(\.supplyProgram)).count >= 3)
        for design in designs {
            var run = try OrderTestRun()
            try run.openWire()
            run.catalog.surpriseTemplates = [design]
            let plan = try run.state.prepareSurprise(requestID: design.id, withinGameYears: 100, catalog: run.catalog)
            try run.state.acceptSurprise(plan, catalog: run.catalog)
            try run.send(.advanceTime(to: plan.entry.date))
            try run.send(.reviewSupply)
            let decision = try #require(run.state.supplyDecisions.first)
            let call = try #require(decision.offer)
            let trip = try #require(try paidTrip(call.lane, at: run.state, catalog: run.catalog))
            #expect(trip.receipt.deliveryPayment > 0)
            try run.send(.declineSupply(decision.id))
            for branch in [trip.arrival, run.state] {
                var later = branch
                let lane = try #require(later.supplyDecisions.first?.route)
                _ = try later.advanceTravel(to: plan.entry.date.addingDays(40_000), catalog: run.catalog)
                var paid: LegProjection?
                for _ in 0..<12 where paid == nil {
                    paid = try paidTrip(lane, at: later, catalog: run.catalog)
                    _ = try later.advanceTravel(to: later.currentTime.addingDays(120), catalog: run.catalog)
                }
                let delivery = try #require(paid, "No paying run for \(lane.id.rawValue)")
                #expect(delivery.net > 0)
                #expect(delivery.receipt.deliveryPayment >= lane.payment)
            }
        }
    }

    @Test func publicPackAndThreePrivateLicensesCannotOverwriteOneAnother() throws {
        var run = try OrderTestRun()
        try run.openWire()
        let designs = run.catalog.surpriseTemplates
        run.catalog.surpriseTemplates = designs.filter { $0.supplyProgram == "ceres.airlocks" }
        let first = try run.state.prepareSurprise(requestID: "first", withinGameYears: 100, catalog: run.catalog)
        try run.state.acceptSurprise(first, catalog: run.catalog)
        run.catalog.surpriseTemplates = designs
        run.catalog = try run.catalog.installingContent(exampleDocument("CeresInspection"))
        try run.coldLoad()
        try run.send(.advanceTime(to: first.entry.date))
        #expect(run.state.supplyDecisions.first?.source == first.entry.source)
        for id in ["second", "third"] {
            let next = try run.state.prepareSurprise(requestID: id, withinGameYears: 100, catalog: run.catalog)
            try run.state.acceptSurprise(next, catalog: run.catalog)
            try run.send(.advanceTime(to: next.entry.date))
        }
        try run.send(.advanceTime(to: run.now.addingDays(40_000)))
        try run.coldLoad()
        #expect(Set(run.state.supplyDecisions.map(\.id)).count == 3)
        #expect(run.state.commissionReceipts.allSatisfy { $0.status == .announced })
        #expect(throws: ContentError.self) {
            try run.state.prepareSurprise(requestID: "fourth", withinGameYears: 100, catalog: run.catalog)
        }
    }

    @Test(arguments: [1, 17, 31, 812, 999])
    func secretIsPinnedAndFiresOnlyOnceThroughReconciliation(seed: UInt64) throws {
        var run = try booked(seed)
        let booking = try #require(run.state.pendingCommission)
        let catalog = run.catalog
        let receipt = try #require(run.state.commissionReceipts.first)
        let keys = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(receipt)) as? [String: Any])
        #expect(Set(keys.keys) == ["acceptedAt", "id", "status", "withinGameYears"])
        #expect(booking.date.addingDays(booking.story.leadDays) <= run.now.addingDays(36_500))
        #expect(booking.edition >= 6 && booking.edition % 8 == 6)
        #expect(!catalog.stories.contains { $0.title == booking.story.headline })
        #expect(!catalog.currentPacks.contains { $0.headlines.contains(booking.story.headline) })
        let end = booking.date.addingDays(3)
        var jump = run
        try jump.send(.advanceTime(to: end))
        try run.coldLoad()
        #expect(run.state.pendingCommission == booking)
        try run.send(.advanceTime(to: booking.date.addingDays(-1)))
        #expect(run.state.commissionReceipts == [receipt])
        #expect(run.state.supplyDecisions.isEmpty)
        var offline = run
        try offline.coldLoad(seconds: 4 * 86_400)
        for _ in 0..<4 { try run.send(.advanceTime(to: run.now.addingDays(1))) }
        #expect(run.now == end)
        #expect(run.state == jump.state)
        #expect(run.state == offline.state)
        #expect(run.state.supplyDecisions.count == 1)
        #expect(run.state.world?.history.first?.source == booking.source)
        #expect(run.state.commissionReceipts.first?.status == .announced)
        #expect(throws: ContentError.self) { try run.state.cancelSurprise(receipt: receipt.id) }
        try run.send(.advanceTime(to: end.addingDays(40_000)))
        try run.coldLoad()
        #expect(run.state.supplyDecisions.count == 1)
        #expect(run.state.needsSupplyReview)
        #expect(run.state.supplyDecisions.first?.deadline == nil)
        #expect(!run.state.liveEvents.contains { $0.source == booking.source })
        try run.send(.reviewSupply)
        let decision = try #require(run.state.supplyDecisions.first)
        #expect(decision.openedAt == run.now)
        #expect(decision.offer != nil)
        try run.send(.declineSupply(decision.id))
        try run.coldLoad()
        #expect(run.state.supplyDecisions.first?.route == decision.program.alternate)
    }

    @Test func noDuplicateBookingsOrRequestsWithDifferentTerms() throws {
        var run = try booked()
        let entry = try #require(run.state.pendingCommission)
        let retry = try run.state.prepareSurprise(requestID: entry.requestID, withinGameYears: 100, catalog: run.catalog)
        #expect(try run.state.acceptSurprise(retry, catalog: run.catalog) == entry.receipt)
        #expect(throws: ContentError.self) { try run.state.commissionReceipt(requestID: entry.requestID, years: 1) }
        #expect(throws: ContentError.self) {
            try run.state.prepareSurprise(requestID: "other", withinGameYears: 100, catalog: run.catalog)
        }
        try run.send(.setPaused(true))
        let paused = run.now
        try run.coldLoad(seconds: 2_500_000)
        #expect(run.now == paused)
        try run.send(.setPaused(false))
        try run.state.cancelSurprise(receipt: retry.receipt.id)
        try run.coldLoad()
        #expect(try run.state.acceptSurprise(retry, catalog: run.catalog).status == .cancelled)
        #expect(run.state.commissionReceipts.count == 1)
        try run.send(.advanceTime(to: entry.date.addingDays(1)))
        #expect(run.state.supplyDecisions.isEmpty)
        #expect(run.state.world?.history.first?.source != entry.source)
        try run.coldLoad()
    }

    @Test func noSlotBeforeTheIntroductionOrAcrossAnotherCareer() throws {
        var run = try OrderTestRun()
        #expect(throws: ContentError.self) {
            try run.state.prepareSurprise(requestID: "r", withinGameYears: 100, catalog: run.catalog)
        }
        try run.openWire()
        for years in [0, 1, 101, Int.max] {
            #expect(throws: ContentError.self) {
                try run.state.prepareSurprise(requestID: "r", withinGameYears: years, catalog: run.catalog)
            }
        }
        let plan = try run.state.prepareSurprise(requestID: "r", withinGameYears: 100, catalog: run.catalog)
        var other = try OrderTestRun(seed: 2)
        try other.openWire()
        #expect(throws: ContentError.self) { try other.state.acceptSurprise(plan, catalog: other.catalog) }
        try run.send(.advanceTime(to: plan.entry.date))
        #expect(throws: (any Error).self) { try run.state.acceptSurprise(plan, catalog: run.catalog) }
        #expect(run.state.commissionReceipts.isEmpty)
    }

    @Test func damagedReservationsCannotAdvanceOrTriggerTwice() throws {
        let run = try booked()
        var copy = run
        copy.state.commissions = run.state.commissions! + run.state.commissions!
        #expect(throws: OfflineReconciliationError.self) { try copy.coldLoad(seconds: 300) }
        copy = run
        copy.state.commissions?[0].receipt.status = .announced
        #expect(throws: OfflineReconciliationError.self) { try copy.coldLoad(seconds: 300) }
        copy = run
        copy.state.world?.index = run.state.pendingCommission!.edition + 1
        #expect(throws: OfflineReconciliationError.self) { try copy.coldLoad(seconds: 300) }
    }

    @Test func publicTrialsUseCurrentMarketsWithoutSpendingOrPublishing() throws {
        var run = try OrderTestRun()
        try run.openWire()
        let data = try exampleDocument("CeresInspection")
        let before = run.state
        let result = try #require(run.state.simulateContent(data, catalog: run.catalog).first)
        #expect(result.viable)
        #expect(result.markets.count >= 2)
        #expect(result.qualifiedRoute != result.alternateRoute)
        #expect((result.qualifiedExample?.net ?? 0) > 0)
        #expect((result.alternateExample?.net ?? 0) > 0)
        #expect(Set(result.responses.filter { $0.net > 0 && $0.canReturn }.map(\.role)).count >= 2)
        #expect(result.responses.allSatisfy { $0.outlay <= result.responseBudget })
        #expect(run.state == before)
        let privateRun = try booked()
        let other = try #require(privateRun.state.simulateContent(data, catalog: privateRun.catalog).first)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(result) == encoder.encode(other))
    }

    @Test func anApprovedFlightHasIdenticalForecastsAndSettlesBeforeReview() throws {
        var run = try booked()
        let event = try #require(run.state.pendingCommission)
        try run.send(.advanceTime(to: event.date.addingDays(-2)))
        let origin = try #require(run.state.player.currentStation)
        let destination = StationID(rawValue: "station.ceres-mining-one")
        let leg = ScheduledLeg(origin: origin, destination: destination, burn: .economy, departure: run.now,
                               latestDeparture: run.now, maximumSpend: run.state.player.credits)
        var normal = run.state
        normal.commissions = nil
        let prediction = try run.projected(leg)
        let ordinary = try run.projected(leg, from: normal)
        #expect(prediction.receipt == ordinary.receipt)
        #expect(prediction.arrival.markets == ordinary.arrival.markets)
        #expect(prediction.arrival.supplyDecisions.isEmpty)
        try run.send(.schedule(.route([leg]), ship: run.ship))
        let arrival = try #require(run.state.activeJourney?.arrivesAt)
        #expect(arrival > event.date)
        var fast = run, away = run
        try run.send(.advanceTime(to: event.date))
        #expect(run.state.isTravelling && !run.state.needsSupplyReview)
        #expect(run.state.supplyDecisions.first?.openedAt == nil)
        try run.send(.advanceTime(to: arrival))
        try fast.send(.advanceTime(to: arrival))
        try away.coldLoad(seconds: 28_800)
        #expect(run.state == fast.state)
        #expect(run.state == away.state)
        #expect(run.state.needsSupplyReview)
        #expect(run.state.supplyDecisions.first?.deadline == nil)
        #expect(run.state.ledger.latest?.journey == prediction.flight)
    }
}
