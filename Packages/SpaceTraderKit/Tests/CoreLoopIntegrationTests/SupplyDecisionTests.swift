import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let machinery = CommodityID(rawValue: "commodity.machinery")

private struct Clock: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

func exampleDocument(_ file: String) throws -> Data {
    let project = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
    return try Data(contentsOf: project.appendingPathComponent("Examples/" + file + ".json"))
}

extension OrderTestRun {
    mutating func coldLoad(seconds: Int64 = 0) throws {
        let save = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(save))
        let summary = try OfflineReconciler(clock: Clock(seconds: seconds))
            .reconcile(copy, catalog: GameContent.newCareer.catalog, commandHandler: handler)
        state = summary.state
        catalog = summary.catalog
    }

    mutating func flyResponse(_ order: FreightOffer) throws {
        let desk = FreightDesk(state: state, catalog: catalog, planner: planner)
        let job = try #require(desk.jobs.first { $0.id == order.id })
        let plan = try #require(job.best)
        #expect(plan.affordable && plan.forecast.net > 0)
        try send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship))
    }
}

private func inspection(seed: UInt64 = 31) throws -> OrderTestRun {
    var run = try OrderTestRun(seed: seed)
    run.catalog = try run.catalog.installingContent(exampleDocument("CeresInspection"))
    try run.openWire()
    for _ in 0..<24 where run.state.supplyDecisions.isEmpty {
        try run.send(.advanceTime(to: #require(run.state.world?.nextAnnouncement)))
    }
    #expect(run.state.needsSupplyReview)
    return run
}

struct SupplyDecisionTests {
    @Test func bothSamplePacksInstallAndInvalidProgramsCannotChangeTheEconomy() throws {
        let base = GameContent.newCareer.catalog
        let combined = try base.installingContent(exampleDocument("ArcadiaNightShift")).installingContent(exampleDocument("CeresInspection"))
        #expect(combined.stories.count == base.stories.count + 2)
        let doc = String(decoding: try exampleDocument("CeresInspection"), as: UTF8.self)
        let unknown = doc.replacingOccurrences(of: "ceres.airlocks", with: "blind.grant")
        #expect(throws: ContentError.self) { try base.installingContent(Data(unknown.utf8)) }
        let wrong = doc.replacingOccurrences(of: "commodity.machinery", with: "commodity.mail")
        #expect(throws: ContentError.self) { try base.installingContent(Data(wrong.utf8)) }
    }

    @Test(arguments: [1, 31, 999])
    func twoCareersKeepDifferentRoutesAndEvidenceAfterArchiveRollsOver(seed: UInt64) throws {
        var baseline = try inspection(seed: seed)
        let filing = try #require(baseline.state.supplyDecisions.first)
        #expect(filing.openedAt == nil)
        #expect(filing.award == nil)
        baseline.catalog = try baseline.catalog.settingContent("ceres.inspections", enabled: false)
        try baseline.coldLoad()
        try baseline.send(.reviewSupply)
        let decision = try #require(baseline.state.supplyDecisions.first)
        let order = try #require(decision.offer)
        #expect(order.origin == mars)
        #expect(baseline.state.board.offers.contains(order))
        var successful = baseline
        var declined = baseline
        try declined.send(.declineSupply(decision.id))
        declined.reject(.declineSupply(decision.id))
        #expect(!declined.state.board.offers.contains(order))
        #expect(declined.state.player.credits == baseline.state.player.credits)
        try successful.flyResponse(order)
        successful.reject(.declineSupply(decision.id))
        let before = successful.state
        var live = successful
        try live.send(.advanceTime(to: #require(live.state.activeJourney?.arrivesAt)))
        try successful.coldLoad(seconds: 28_800)
        #expect(successful.state == live.state)
        let awarded = try #require(successful.state.supplyDecisions.first?.award)
        #expect(awarded.reason == .qualified)
        #expect(awarded.journey == successful.state.ledger.latest?.id)
        #expect(awarded.delivery?.amount == successful.state.ledger.latest?.deliveryPayment)
        #expect(successful.state.ledger.completedJobs == before.ledger.completedJobs + 1)
        let settled = successful.state
        try successful.coldLoad()
        #expect(successful.state == settled)
        try successful.send(.setPaused(false))
        let later = filing.announcedAt.addingDays(40_000)
        try successful.send(.advanceTime(to: later))
        try declined.send(.advanceTime(to: later))
        try successful.coldLoad()
        try declined.coldLoad()
        for run in [successful, declined] {
            #expect(run.state.world?.history.contains { $0.id == filing.announcement } == false)
            #expect(run.state.supplyDecisions.count == 1)
            #expect(run.state.supplyDecisions.first?.headline == filing.headline)
            #expect(run.state.supplyDecisions.first?.offer?.id == order.id)
        }
        #expect(successful.state.supplyDecisions.first?.award == awarded)
        #expect(declined.state.supplyDecisions.first?.award?.reason == .declined)
        for origin in [mars, earth] {
            for (run, wanted) in [(successful, decision.program.successful), (declined, decision.program.alternate)] {
                // Equalize the public market, presence and hold. Only the
                // supplier filing should account for a difference in access.
                var snapshot = run.state
                snapshot.player.currentStation = origin
                snapshot.markets = successful.state.markets
                snapshot.markets[ceres]?.listings[machinery] = MarketListing(stock: 20)
                snapshot.markets[origin]?.listings[machinery] = MarketListing(stock: 120)
                let board = FreightBoard.posted(for: snapshot, catalog: run.catalog)
                let routes = board.offers.filter { $0.lane.id.rawValue.hasPrefix("supply.") }.map(\.lane.id)
                #expect(routes == (origin == wanted.origin ? [wanted.id] : []))
            }
        }
    }

    @Test func timeAwayCannotSpendPersonalWindowAndAChosenDeadlineSettlesOnce() throws {
        var run = try inspection()
        try run.send(.advanceTime(to: run.now.addingDays(20_000)))
        try run.coldLoad(seconds: 30_000_000)
        #expect(run.state.needsSupplyReview)
        #expect(run.state.supplyDecisions.count == 1)
        try run.send(.reviewSupply)
        let filing = try #require(run.state.supplyDecisions.first)
        let cutoff = try #require(filing.deadline)
        #expect(cutoff == run.now.addingDays(730))
        let credits = run.state.player.credits
        var split = run
        try run.send(.advanceTime(to: cutoff.addingDays(300)))
        try split.send(.advanceTime(to: cutoff.addingDays(-1)))
        try split.coldLoad(seconds: 86_400)
        #expect(split.now == cutoff)
        try split.send(.advanceTime(to: cutoff.addingDays(300)))
        #expect(run.state == split.state)
        let award = try #require(run.state.supplyDecisions.first?.award)
        #expect(award.at == cutoff && award.reason == .expired)
        #expect(run.state.supplyDecisions.first?.route?.origin == earth)
        #expect(run.state.player.credits == credits)
        #expect(run.state.board.offers.allSatisfy { $0.eventID != filing.fundID })
        run.reject(.declineSupply(filing.id))
        try run.coldLoad()
        #expect(run.state.supplyDecisions.first?.award == award)
    }

    @Test func blockedRigUsesARealAlternateLoadAndForgedAwardsCannotRestore() throws {
        var run = try inspection()
        run.state.markets[mars]?.listings[machinery] = MarketListing(stock: 0)
        try run.send(.reviewSupply)
        let entry = try #require(run.state.supplyDecisions.first)
        let fallback = try #require(entry.offer)
        #expect(fallback.lane.id == "supply.airlocks.records")
        #expect(fallback.origin != mars)
        try run.coldLoad()
        var duplicate = run
        duplicate.state.supplierHistory = [entry, entry]
        #expect(throws: OfflineReconciliationError.self) { try duplicate.coldLoad() }
        var forged = run
        forged.state.supplierHistory?[0].award = .init(reason: .qualified, at: run.now, journey: nil, delivery: nil)
        #expect(throws: OfflineReconciliationError.self) { try forged.coldLoad() }
    }

    @Test func deliveryAtTheExactDeadlineWinsAndOneSecondLateDoesNot() throws {
        var run = try inspection()
        try run.send(.reviewSupply)
        let order = try #require(run.state.supplyDecisions.first?.offer)
        try run.send(.buy(commodity: order.commodity, quantity: order.quantity, station: order.origin, ship: run.ship))
        let timed = CoreLoopCommandHandler(transferQuoting: ArrivalQuoter(at: order.dueAt.elapsedSeconds))
        let launch = timed.transition(for: .signAndDepart(offer: order.id, burnProfile: .economy, ship: run.ship),
                                      from: run.state, catalog: run.catalog)
        if case .rejected(let reason) = launch.result { throw reason }
        run.state = launch.state
        try run.coldLoad()
        var late = run
        late.state.activeJourney?.arrivesAt.elapsedSeconds += 1
        let end = GameTime(elapsedSeconds: order.dueAt.elapsedSeconds + 1)
        try run.send(.advanceTime(to: end))
        try late.send(.advanceTime(to: end))
        #expect(run.state.supplyDecisions.first?.award?.reason == .qualified)
        #expect(run.state.supplyDecisions.first?.award?.at == order.dueAt)
        #expect(run.state.ledger.latest?.deliveryPayment == order.lane.payment)
        #expect(late.state.supplyDecisions.first?.award?.reason == .expired)
        #expect(late.state.ledger.latest?.deliveryPayment == 0)
        #expect(late.state.player.boardedShip?.cargo[order.commodity] == order.quantity)
        try run.coldLoad()
        try late.coldLoad()
    }

    @Test func winningStandingLaneCanBeSignedSavedAndPaidWithoutReopeningTheTender() throws {
        var run = try inspection()
        try run.send(.reviewSupply)
        let order = try #require(run.state.supplyDecisions.first?.offer)
        try run.flyResponse(order)
        try run.coldLoad(seconds: 28_800)
        try run.send(.setPaused(false))
        let entry = try #require(run.state.supplyDecisions.first)
        let lane = try #require(entry.route)
        // A normal flight back to Mars refreshes the live board there.
        let fuel = try #require(run.state.player.boardedShip)
        if fuel.fuel < fuel.fuelCapacity {
            try run.send(.refuel(units: fuel.fuelCapacity - fuel.fuel, station: ceres, ship: run.ship))
        }
        try run.send(.depart(destination: mars, burnProfile: .economy, ship: run.ship))
        try run.send(.advanceTime(to: #require(run.state.activeJourney?.arrivesAt)))
        let posting = try #require(run.state.board.offers.first { $0.lane.id == lane.id })
        #expect(posting.eventID == nil)
        try run.coldLoad()
        try run.flyResponse(posting)
        try run.coldLoad(seconds: 28_800)
        #expect(run.state.ledger.latest?.manifest.contract?.lane.id == lane.id)
        #expect((run.state.ledger.latest?.deliveryPayment ?? 0) >= posting.lane.payment)
        #expect(run.state.supplyDecisions == [entry])
        try run.coldLoad()
    }
}
