import Foundation
import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let water = CommodityID(rawValue: "commodity.water")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let day = CoreLoopCommandHandler.gameDaySeconds

/// Beta 22 playtest: a Pipit carries Rafi to Vesta on Express with six
/// water and one machinery still aboard, landing on day 30 with a full hold.
private func fullPipitAtVesta() throws -> (OrderTestRun, CabinReservation) {
    var game = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
    try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
    #expect(game.state.player.boardedShip?.cargo == [water: 6, machinery: 1])
    let cabin = PassengerDesk(state: game.state, catalog: game.catalog, planner: planner)
    let offer = try #require(cabin.offers.first { $0.id == vesta })
    let rafi = try #require(offer.parties.first { $0.lead.name == "Rafi Haddad" })
    let booking = try #require(offer.reserving([rafi.id]))
    try game.send(.carryPassengers(booking, burn: .express, maximumFuelCost: 10_000, ship: game.ship))
    let flight = try #require(game.state.activeJourney)
    try game.send(.advanceTime(to: flight.arrivesAt))
    #expect(game.now.elapsedSeconds / day == 30)
    #expect(game.state.player.currentStation == vesta)
    #expect(game.state.player.boardedShip?.cargo == [water: 6, machinery: 1])
    #expect(game.state.maximumOrder(.buy, for: water, catalog: game.catalog) == 0)
    return (game, booking)
}

struct OnwardAdviceTests {
    @Test func aFullPipitIsOfferedTheCarryOnPassengerInsteadOfOnlyLosses() throws {
        var (game, _) = try fullPipitAtVesta()
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        // Automated callers keep their old candidate set. A single private
        // berth is never filled with a public party on the captain's behalf.
        let automatic = desk.advice(using: desk.jobs)
        #expect(automatic.candidates.allSatisfy { $0.cabin == nil })
        #expect(automatic.shortlist().allSatisfy { $0.forecast.net < 0 })

        let onward = desk.onward(using: desk.jobs)
        let list = onward.shortlist()
        let best = try #require(list.first)
        #expect(best.work == .cabin && best.reviewOnly && best.sale == nil)
        #expect(best.plan.destination == ceres)
        #expect(best.plan.cabin?.parties.map(\.lead.name) == ["Mira Sen"])
        #expect(best.net == 521 && best.net == best.plan.forecast.net)
        #expect(best.kept == [water: 6, machinery: 1] && best.plan.purchases.isEmpty)
        #expect(list.allSatisfy { $0.net > 0 })
        // Leaving now and the full list agree on the same departure.
        #expect(onward.shortlist(immediate: true).first?.plan == best.plan)
        for priority in TradePriority.allCases where priority != .spot {
            #expect(onward.shortlist(priority).allSatisfy { $0.net > 0 })
        }

        // The captain chooses it. The quote is what the flight earns, the
        // fare settles once and the hold rides along unsold.
        let cash = game.state.player.credits
        try game.send(.schedule(.route([ScheduledLeg(plan: best.plan)]), ship: game.ship))
        let arrived = try game.sleep().state
        let receipt = try #require(arrived.ledger.latest)
        #expect(arrived.player.currentStation == ceres)
        #expect(receipt.realizedNet == best.net)
        #expect(receipt.passengerFare == best.plan.cabin?.payout(at: receipt.journey.arrivesAt))
        #expect(arrived.player.boardedShip?.cargo == [water: 6, machinery: 1])
        #expect(arrived.player.credits == cash + receipt.passengerFare - best.plan.forecast.topUpCost)
        #expect(arrived.ledger.passengerFlights == game.state.ledger.passengerFlights + 1)
    }

    @Test func theAfterSalePreviewKeepsJobGoodsInsteadOfBuyingThemBack() throws {
        let (game, _) = try fullPipitAtVesta()
        let journey = try #require(game.state.ledger.latest?.id)
        var sold = game
        try sold.send(.sellArrivalCargo(journey: journey))
        #expect(sold.state.player.boardedShip?.cargo.isEmpty == true)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let selling = FreightDesk(state: sold.state, catalog: game.catalog, planner: planner)
        let advice = desk.onward(using: desk.jobs, selling: selling)
        let sale = try #require(advice.sale)
        #expect(sale.sold == [water: 6, machinery: 1])
        #expect(sale.proceeds == sold.state.player.credits - game.state.player.credits)

        // The Ceres machinery job would buy back the crate sold here.
        let job = try #require(advice.selling?.candidates.first { $0.offer?.commodity == machinery && $0.destination == ceres })
        let full = OnwardOption(job, sale: sale, seats: 1)
        #expect(full.rebuys == [machinery: 1])
        let kept = try #require(advice.option(job, afterSale: true) as OnwardOption?)
        #expect(kept.rebuys.isEmpty && kept.partialSale && kept.retained == [machinery: 1])
        #expect(kept.sale?.sold == [water: 6])
        #expect(!full.partialSale && full.retained.isEmpty)
        #expect(kept.net > full.net)
        #expect(advice.shortlist(.perTrip, sell: true).allSatisfy { $0.rebuys.isEmpty || $0.work != .freight })

        // Doing exactly that by hand matches the preview to the credit.
        var partial = game
        try partial.send(.sell(commodity: water, quantity: 6, station: vesta, ship: partial.ship))
        let gain = try #require(kept.sale)
        #expect(partial.state.player.credits - game.state.player.credits == gain.proceeds)
        let manual = FreightDesk(state: partial.state, catalog: game.catalog, planner: planner)
        let same = manual.singleLoads().first {
            $0.offer?.id == job.offer?.id && $0.forecast.quote.burnProfile == kept.plan.forecast.quote.burnProfile &&
                $0.forecast.quote.departureElapsedSeconds == kept.plan.forecast.quote.departureElapsedSeconds
        }
        #expect(same?.forecast.net == kept.plan.forecast.net)
        #expect(same?.purchases.first?.quantity == (job.offer?.quantity ?? 0) - 1)
        // Keeping or selling is a visible comparison, never a hidden switch.
        #expect(advice.keepAdvantage() != nil)
        #expect(advice.shortlist(sell: false).first?.sale == nil)

        // Standing orders that only allow freight never pick up a public
        // party, even where advice to the captain lists one.
        let line = StandingOrders(home: vesta, work: .freight, priority: .balanced, pace: .longRun, trips: 2,
                                  maximumSpend: 2_000, cashReserve: 0, fuelReserve: 1, minimumNet: 1,
                                  waitDays: 1, service: false)
        #expect(selling.onwardCandidates(using: selling.jobs).contains { $0.cabin != nil })
        let freight = try planner.nextStandingLoad(line, from: sold.state, catalog: game.catalog)
        #expect(freight.plan.cabin == nil && freight.leg.cabin == nil && freight.plan.offer != nil)
        var cabins = line
        cabins.work = .passengers
        let fares = try planner.nextStandingLoad(cabins, from: sold.state, catalog: game.catalog)
        #expect(fares.plan.cabin != nil && fares.plan.offer == nil)
    }
}

struct RouteRepairTests {
    /// Leg 1 delivers the opening job to Mars. Leg 2 brings a spot load
    /// back to Ceres with a cap ten credits short of its cargo and fuel.
    private func shortCapRoute(_ game: OrderTestRun) throws -> [ScheduledLeg] {
        let first = try game.first()
        let landing = try game.projected(first).arrival
        let desk = FreightDesk(state: landing, catalog: game.catalog, planner: planner, windows: false,
                               profiles: [.economy], destinations: [ceres])
        let back = try #require(desk.singleLoads(using: [], cabins: false).first {
            $0.purchases.count == 1 && $0.forecast.unsold == 0 && $0.affordable && $0.waitSeconds == 0
        })
        var second = ScheduledLeg(plan: back)
        second.departure = landing.currentTime.addingDays(1)
        second.latestDeparture = second.departure
        let quote = try planner.project(second, from: landing, catalog: game.catalog)
        second.maximumSpend = quote.spend - 10
        second.purchases[0].unitCeiling = quote.purchases[0].lastUnitPrice
        second.minimumSpotProceeds = quote.spotProceeds
        return [first, second]
    }

    @Test func aShortCapOnALaterLegIsNamedBeforeApprovalAndFixedInPlace() throws {
        var game = try OrderTestRun()
        let legs = try shortCapRoute(game)
        let review = planner.review(legs, from: game.state, catalog: game.catalog)
        #expect(!review.approvable)
        let conflict = try #require(review.blocking.first)
        #expect(review.blocking.count == 1)
        #expect(conflict.leg == 1 && conflict.port == mars && conflict.outcome == .stops)
        guard case .spendCap(let required, let approved) = conflict.limit else {
            Issue.record("Expected a spending cap conflict, got \(conflict.limit)")
            return
        }
        #expect(required == approved + 10 && approved == legs[1].maximumSpend)
        #expect(review.conflicts(on: 0).isEmpty)

        // An authorized wait is the captain's call, not an error.
        var patient = legs
        patient[1].response = .flexible(days: 5)
        let instant = planner.review(patient, from: game.state, catalog: game.catalog)
        #expect(instant.blocking.count == 1)
        patient[1].latestDeparture = patient[1].departure.addingDays(5)
        let waiting = planner.review(patient, from: game.state, catalog: game.catalog)
        #expect(waiting.approvable && waiting.conflicts.first?.outcome == .waits(days: 5))

        // One edit to that leg only. Its load, timing and floors stay put.
        let fixed = review.fixing(conflict)
        #expect(fixed[0] == legs[0])
        #expect(fixed[1].maximumSpend == required)
        var unchanged = fixed[1]
        unchanged.maximumSpend = legs[1].maximumSpend
        #expect(unchanged == legs[1])
        let again = planner.review(fixed, from: game.state, catalog: game.catalog)
        #expect(again.approvable && again.net == review.net)

        // Approved anyway, the route stops at Mars exactly where review said.
        var stubborn = game
        try stubborn.send(.schedule(.route(legs), ship: stubborn.ship))
        stubborn.state = try stubborn.sleep().state
        #expect(stubborn.state.orders.latest?.kind == .stopped)
        #expect(stubborn.state.orders.latest?.message.contains("over your \(approved) cr cap") == true)
        #expect(stubborn.state.player.currentStation == mars && stubborn.state.ledger.completedJobs == 1)
        let recovery = try #require(planner.recovery(from: stubborn.state, catalog: stubborn.catalog))
        #expect(recovery.completed == 1 && recovery.legs.count == 1)
        let repeatCap = try #require(recovery.review.blocking.first)
        #expect(repeatCap.leg == 0 && repeatCap.port == mars)
        if case .spendCap(_, let cap) = repeatCap.limit { #expect(cap == approved) } else { Issue.record("\(repeatCap.limit)") }
        let repaired = recovery.review.fixing(repeatCap)
        #expect(planner.review(repaired, from: stubborn.state, catalog: stubborn.catalog).approvable)
        try stubborn.send(.schedule(.route(repaired), ship: stubborn.ship))
        let finished = try stubborn.sleep().state
        #expect(finished.player.currentStation == ceres && finished.ledger.completedJobs == 1)
        #expect(finished.orders.latest?.kind == .arrived)

        try game.send(.schedule(.route(fixed), ship: game.ship))
        let done = try game.sleep().state
        #expect(done.orders.latest?.kind == .arrived)
        #expect(done.player.currentStation == ceres)
        #expect(done.ledger.completedJobs == 1)
    }

    @Test func approvingADepartureThatWouldStopAtOnceIsRefusedButAnAuthorizedWaitIsNot() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        leg.purchases[0].unitCeiling = 1
        let before = game.state
        #expect(throws: CommandRejection.self) { try game.send(.schedule(.route([leg]), ship: game.ship)) }
        do {
            try game.send(.schedule(.route([leg]), ship: game.ship))
        } catch let issue as CommandRejection {
            #expect(issue.message.hasPrefix("Leg 1 would stop at departure."))
        }
        #expect(game.state == before)
        let review = planner.review([leg], from: game.state, catalog: game.catalog)
        #expect(review.blocking.map(\.limit) == [.unitCeiling(water, quoted: try #require(
            try game.projected(leg).purchases.first?.lastUnitPrice), approved: 1)])
        leg.response = .flexible(days: 3)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(game.state.orders.active != nil && game.state.activeJourney == nil)
        #expect(game.state.player == before.player)
    }

    @Test func aStopAfterLandingKeepsLaterLegsForAFreshReviewAndNeverRepeatsTheFirst() throws {
        var game = try OrderTestRun(sellSpare: false)
        var first = try game.first()
        first.minimumSpotProceeds = 0
        let quote = try game.projected(first)
        first.minimumSpotProceeds = quote.spotProceeds
        let landing = quote.arrival
        var home = ScheduledLeg(origin: mars, destination: ceres, burn: .economy,
                                departure: landing.currentTime.addingDays(2),
                                latestDeparture: landing.currentTime.addingDays(2), maximumSpend: 2_000, fuelReserve: 1)
        home.response = nil
        let catalog = game.catalog
        try game.send(.schedule(.route([first, home]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        // The Mars bid collapses in flight. The job is still paid once.
        game.catalog.stations[mars]?.marketRules[machinery]?.basePrice = 1
        try game.send(.advanceTime(to: flight.arrivesAt))
        #expect(game.state.orders.active == nil && game.state.orders.latest?.kind == .stopped)
        #expect(game.state.orders.latest?.message.contains("Later legs held for review.") == true)
        #expect(game.state.ledger.completedJobs == 1)
        let aboard = try #require(game.state.player.boardedShip?.cargo)
        #expect(aboard[machinery] == 1)
        let stopped = try #require(game.state.orders.revision)
        #expect(stopped.index == 1 && stopped.leg == home && stopped.journey == nil)
        game.catalog = catalog
        try game.coldLoad()
        #expect(game.state.orders.revision == stopped)

        // Dock time passes the approved departure while the captain is away.
        try game.send(.advanceTime(to: home.departure.addingDays(3)))
        let wallet = game.state.player
        let recovery = try #require(planner.recovery(from: game.state, catalog: game.catalog))
        #expect(recovery.completed == 1 && recovery.total == 2 && recovery.legs.count == 1)
        #expect(recovery.changes.contains(.init(leg: 0, kind: .cargoAboard(aboard))))
        #expect(recovery.changes.contains(.init(leg: 0, kind: .departureMoved(from: home.departure, to: game.now))))
        let resumed = recovery.legs[0]
        #expect(resumed.departure == game.now && resumed.maximumSpend == home.maximumSpend)
        #expect(resumed.fuelReserve == home.fuelReserve && resumed.minimumSpotProceeds == nil && resumed.response == nil)
        #expect(recovery.review.approvable)
        // Reviewing spends nothing and grants no authority.
        #expect(game.state.player == wallet && game.state.orders.active == nil)

        try game.send(.schedule(recovery.instruction, ship: game.ship))
        #expect(game.state.orders.revision == nil)
        let done = try game.sleep().state
        #expect(done.player.currentStation == ceres)
        #expect(done.ledger.completedJobs == 1)
        #expect(done.player.boardedShip?.cargo[machinery] == 1)
        let spent = wallet.credits - done.player.credits
        #expect(spent >= 0 && spent <= home.maximumSpend)
    }

    @Test func aRevisedOrWithdrawnJobIsFlaggedAndOnlyReleasedOnRequest() throws {
        let game = try OrderTestRun()
        let leg = try game.first()
        let posted = try #require(leg.offer)
        var lane = posted.lane
        lane.payment += 50
        let older = try #require(FreightOffer(lane: lane, time: posted.postedAt))
        #expect(older.id == posted.id && !older.matches(posted))
        var stale = leg
        stale.offer = older
        let revised = planner.recovery(of: [stale], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        #expect(revised.changes.contains(.init(leg: 0, kind: .termsChanged(from: older.payout(at: older.dueAt),
                                                                         to: posted.payout(at: posted.dueAt)))))
        #expect(revised.legs[0].offer == posted)

        let gone = try #require(FreightOffer(lane: posted.lane, time: posted.postedAt.addingDays(-400)))
        var withdrawn = leg
        withdrawn.offer = gone
        let blocked = planner.recovery(of: [withdrawn], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        let change = try #require(blocked.changes.first { if case .jobWithdrawn = $0.kind { true } else { false } })
        #expect(!blocked.review.approvable)
        var repaired = blocked.legs[0]
        #expect(change.repair(&repaired))
        #expect(repaired.offer == nil && repaired.purchases.isEmpty && repaired.destination == leg.destination)
        #expect(planner.review([repaired], from: game.state, catalog: game.catalog).approvable)
    }

    @Test func aWaitOnlyCountsWhenTheLegHasRoomToWait() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        let offer = try #require(leg.offer)
        leg.purchases[0].unitCeiling = 1
        leg.response = .flexible(days: 3)
        leg.latestDeparture = leg.departure
        #expect(leg.departureWait == 0)
        let none = planner.review([leg], from: game.state, catalog: game.catalog)
        #expect(none.blocking.first?.limit == .unitCeiling(water, quoted: try game.projected(leg).purchases[0].lastUnitPrice,
                                                            approved: 1))
        #expect(throws: CommandRejection.self) { try game.send(.schedule(.route([leg]), ship: game.ship)) }
        leg.latestDeparture = offer.acceptUntil
        #expect(leg.departureWait == min(3 * day, offer.acceptUntil.elapsedSeconds - leg.departure.elapsedSeconds))
        let room = planner.review([leg], from: game.state, catalog: game.catalog)
        #expect(room.approvable && room.conflicts.allSatisfy { $0.outcome == .waits(days: 3) })
        let cash = game.state.player.credits
        try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(game.state.orders.active?.retryDeparture != nil && game.state.player.credits == cash)
    }

    @Test func aShortSaleFloorHoldsTheShipAtItsOrigin() throws {
        var game = try OrderTestRun(sellSpare: false)
        var leg = try game.first()
        leg.minimumSpotProceeds = 0
        let expected = try game.projected(leg).spotProceeds
        #expect(expected > 0)
        leg.minimumSpotProceeds = expected + 100
        let review = planner.review([leg], from: game.state, catalog: game.catalog)
        let floor = try #require(review.blocking.first)
        #expect(floor.port == ceres && floor.limit == .saleFloor(expected: expected, approved: expected + 100))
        #expect(throws: CommandRejection.self) { try game.send(.schedule(.route([leg]), ship: game.ship)) }
        #expect(planner.review(review.fixing(floor), from: game.state, catalog: game.catalog).approvable)
        // A cap edit keeps the cached projections. A new load does not.
        var capped = review.fixing(floor)
        capped[0].maximumSpend += 1
        let cheap = planner.review(capped, from: game.state, catalog: game.catalog, reusing: review)
        #expect(cheap.projections.map { $0?.receipt } == review.projections.map { $0?.receipt } && cheap.approvable)
        var other = capped
        other[0].burn = .express
        let fresh = planner.review(other, from: game.state, catalog: game.catalog, reusing: cheap)
        #expect(fresh.projections[0]?.flight.burnProfile != leg.burn)
    }

    @Test func anAdaptiveLegNamesItsBackupProblemBeforeApproval() throws {
        var game = try OrderTestRun()
        #expect(game.state.player.boardedShip?.cargo.isEmpty == false)
        var leg = try game.first(wait: 2)
        leg.response = .adaptive(AlternateLoad(destination: mars, purchase: .init(item: CommodityID(rawValue: "commodity.ore"),
                                                                                    quantity: 20, unitCeiling: 50),
                                               minimumProceeds: 50, minimumNet: 50))
        let review = planner.review([leg], from: game.state, catalog: game.catalog)
        #expect(!review.approvable)
        guard case .backup(let message) = review.blocking.first?.limit else {
            Issue.record("Expected a backup conflict")
            return
        }
        #expect(message.contains("empty hold"))
        #expect(throws: CommandRejection.self) { try game.send(.schedule(.route([leg]), ship: game.ship)) }
    }

    @Test func aJobPastItsApprovedCutoffCanBeReleasedWithoutLosingTheLeg() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        leg.latestDeparture = leg.departure
        try game.send(.advanceTime(to: game.now.addingDays(1)))
        let offer = try #require(leg.offer)
        #expect(game.state.board.uniqueOffer(offer.id)?.matches(offer) == true)
        let recovery = planner.recovery(of: [leg], completed: 1, total: 2, from: game.state, catalog: game.catalog)
        #expect(recovery.changes.contains(.init(leg: 0, kind: .departureMoved(from: leg.departure, to: game.now))))
        let lapsed = try #require(recovery.changes.first { $0.kind == .jobLapsed(offer.lane.name) })
        #expect(lapsed.releasesJob && !recovery.review.approvable)
        var released = recovery.legs[0]
        #expect(lapsed.repair(&released))
        #expect(released.offer == nil && released.purchases.isEmpty && released.departure == game.now)
        #expect(planner.review([released], from: game.state, catalog: game.catalog).approvable)
    }
}

