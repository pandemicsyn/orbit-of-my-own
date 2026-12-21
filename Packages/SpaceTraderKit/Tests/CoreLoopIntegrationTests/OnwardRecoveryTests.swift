import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())

private struct StillClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

/// Save, then load against `catalog` with no time away, as a content update
/// would. The loader rebuilds unsigned listings and stops changed work.
private func reload(_ game: inout OrderTestRun, catalog: GameCatalog) throws {
    let save = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
    let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(save))
    let summary = try OfflineReconciler(clock: StillClock()).reconcile(copy, catalog: catalog, commandHandler: engine)
    game.state = summary.state
    game.catalog = summary.catalog
    try game.state.checkOrders(catalog: game.catalog)
}
private let water = CommodityID(rawValue: "commodity.water")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let day = CoreLoopCommandHandler.gameDaySeconds

/// A passed window that names the approved latest departure.
private func passed(_ change: RouteChange?, latest: GameTime) -> Bool {
    if case .windowPassed(let approved, _) = change?.kind { return approved == latest }
    return false
}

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
    /// back to Ceres with a cap `short` credits below its cargo and fuel.
    private func shortCapRoute(_ game: OrderTestRun, wait: Int = 0, short: Int = 10) throws -> [ScheduledLeg] {
        let first = try game.first(wait: wait)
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
        second.maximumSpend = quote.spend - short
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
        let held = try #require(planner.recovery(from: stubborn.state, catalog: stubborn.catalog))
        #expect(held.completed == 1 && held.legs.count == 1)
        // The night ran past the held departure. Its window is reopened on purpose.
        var recovery = held
        if let window = held.unresolved.first {
            #expect(passed(window, latest: legs[1].latestDeparture))
            recovery = try #require(planner.repairing(window, in: held, from: stubborn.state, catalog: stubborn.catalog))
        }
        #expect(recovery.unresolved.isEmpty)
        let repeatCap = try #require(recovery.review.blocking.first)
        #expect(repeatCap.leg == 0 && repeatCap.port == mars)
        if case .spendCap(_, let cap) = repeatCap.limit { #expect(cap == approved) } else { Issue.record("\(repeatCap.limit)") }
        let repaired = planner.revising(recovery, legs: recovery.review.fixing(repeatCap), from: stubborn.state,
                                        catalog: stubborn.catalog)
        #expect(repaired.approvable)
        try stubborn.send(.schedule(repaired.instruction, ship: stubborn.ship))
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
        // An older whole-hold sale: the floor offers every free unit.
        first.minimumSpotProceeds = 0
        first.spareCargo = nil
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
        // On the shared plan: the landed leg settled here and is never
        // flown again; the sale held at this berth with the spare aboard,
        // and only the held leg is rebuilt as a stop for review.
        let held = try #require(game.state.stoppedPlan(catalog: game.catalog, planner: planner))
        #expect(held.landed?.journey.id == flight.id && held.heldAtBerth && held.stoppedStop == nil)
        #expect(held.spare[machinery] == 1 && held.owed.isEmpty && held.completed == 1 && held.total == 2)
        #expect(held.approved == [home] && !held.planMatches && held.itinerary == held.rebuilt)
        #expect(held.rebuilt.origin == mars && held.rebuilt.ports == [mars, ceres] && held.rebuilt.stops[0].maximumSpend == 2_000)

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
        // The approved window closed. Recovery never stretches old consent.
        #expect(resumed.latestDeparture == home.latestDeparture)
        let window = try #require(recovery.unresolved.first)
        #expect(passed(window, latest: home.latestDeparture) && window.kind == .windowPassed(latest: home.latestDeparture, reopen: game.now))
        #expect(!recovery.approvable)
        #expect(throws: CommandRejection.self) { try game.send(.schedule(recovery.instruction, ship: game.ship)) }
        // Reviewing spends nothing and grants no authority.
        #expect(game.state.player == wallet && game.state.orders.active == nil)

        // The captain sets a new window on purpose. It is listed as a change.
        let rescheduled = try #require(planner.repairing(window, in: recovery, from: game.state, catalog: game.catalog))
        #expect(rescheduled.legs[0].latestDeparture == game.now && rescheduled.approvable)
        #expect(rescheduled.changes.contains(.init(leg: 0, kind: .windowChanged(from: home.latestDeparture, to: game.now))))
        try game.send(.schedule(rescheduled.instruction, ship: game.ship))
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
        #expect(revised.changes.contains(.init(leg: 0, kind: .termsChanged(from: older, to: posted))))
        #expect(revised.legs[0].offer == posted)

        let gone = try #require(FreightOffer(lane: posted.lane, time: posted.postedAt.addingDays(-400)))
        var withdrawn = leg
        withdrawn.offer = gone
        let blocked = planner.recovery(of: [withdrawn], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        let change = try #require(blocked.changes.first { if case .jobWithdrawn = $0.kind { true } else { false } })
        #expect(!blocked.review.approvable)
        var repaired = blocked.legs[0]
        #expect(change.repair(&repaired))
        // Releasing the job keeps its purchase until the captain changes it.
        #expect(repaired.offer == nil && repaired.purchases == leg.purchases && repaired.destination == leg.destination)
        let released = try #require(planner.repairing(change, in: blocked, from: game.state, catalog: game.catalog))
        let kept = try #require(released.changes.first { if case .purchaseKept = $0.kind { true } else { false } })
        // Two units were aboard, so all eight bought were the job's shortfall.
        #expect(kept.kind == .purchaseKept(water, quantity: 8, jobUnits: 8) && !kept.needsAction && kept.canRepair)
        let bare = try #require(planner.repairing(kept, in: released, from: game.state, catalog: game.catalog))
        #expect(bare.legs[0].purchases.isEmpty && bare.approvable)
        #expect(bare.changes.contains(.init(leg: 0, kind: .purchaseChanged(water, from: 8, to: 0))))
        #expect(!bare.changes.contains { if case .purchaseKept = $0.kind { true } else { false } })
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
        leg.spareCargo = nil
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

    @Test func aPassedWindowOnAnOpenJobIsOnlyReopenedOnPurpose() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        leg.latestDeparture = leg.departure
        try game.send(.advanceTime(to: game.now.addingDays(1)))
        let offer = try #require(leg.offer)
        #expect(game.state.board.uniqueOffer(offer.id)?.matches(offer) == true)
        let recovery = planner.recovery(of: [leg], completed: 1, total: 2, from: game.state, catalog: game.catalog)
        #expect(recovery.changes.contains(.init(leg: 0, kind: .departureMoved(from: leg.departure, to: game.now))))
        let passed = try #require(recovery.unresolved.first)
        #expect(passed.kind == .windowPassed(latest: leg.latestDeparture, reopen: game.now) && !recovery.approvable)
        #expect(recovery.legs[0].offer == offer && recovery.legs[0].latestDeparture == leg.latestDeparture)
        // Reopening keeps the job and never runs past its signing cutoff.
        let reopened = try #require(planner.repairing(passed, in: recovery, from: game.state, catalog: game.catalog))
        #expect(reopened.legs[0].offer == offer && reopened.legs[0].latestDeparture == game.now)
        #expect(reopened.legs[0].latestDeparture <= offer.acceptUntil && reopened.approvable)
        // Releasing the job instead is also explicit, and keeps the leg.
        var released = reopened.legs[0]
        #expect(RouteChange(leg: 0, kind: .jobWithdrawn(offer.lane.name)).repair(&released))
        #expect(released.offer == nil && released.purchases == leg.purchases && released.latestDeparture == game.now)
    }
}

/// Recovery after real interruptions: reloads, passed cutoffs, held cargo,
/// state that changes while the review is open, and waits the simulator
/// actually performs. A stopped route never spends without a new approval.
struct RouteRecoveryTests {
    private func twoLegs(_ game: OrderTestRun, wait: Int) throws -> [ScheduledLeg] {
        let first = try game.first(wait: wait)
        let landing = try game.projected(first).arrival
        let desk = FreightDesk(state: landing, catalog: game.catalog, planner: planner, windows: false,
                               profiles: [.economy], destinations: [ceres])
        let back = try #require(desk.singleLoads(using: [], cabins: false).first {
            $0.purchases.count == 1 && $0.forecast.unsold == 0 && $0.affordable && $0.waitSeconds == 0
        })
        var second = ScheduledLeg(plan: back)
        second.departure = landing.currentTime.addingDays(1)
        second.latestDeparture = second.departure
        second.maximumSpend += 200
        return [first, second]
    }

    @Test func aPostingRevisedByAReloadIsRequotedAndNeedsAFreshApproval() throws {
        var game = try OrderTestRun()
        let legs = try twoLegs(game, wait: 2)
        let offer = try #require(legs[0].offer)
        try game.send(.schedule(.route(legs), ship: game.ship))
        #expect(game.state.orders.active != nil)

        var patched = game.catalog
        let lane = try #require(patched.freightLanes.firstIndex { $0.id == offer.lane.id })
        patched.freightLanes[lane].payment += 40
        try reload(&game, catalog: patched)
        #expect(game.state.orders.active == nil && game.state.orders.latest?.kind == .stopped)
        let stopped = try #require(game.state.orders.revision)
        #expect(stopped.index == 0 && stopped.instruction == .route(legs))
        let revised = try #require(game.state.board.uniqueOffer(offer.id))
        #expect(revised.id == offer.id && !revised.matches(offer))

        let recovery = try #require(planner.recovery(from: game.state, catalog: game.catalog))
        #expect(recovery.approved == legs && recovery.completed == 0 && recovery.legs.count == 2)
        #expect(recovery.changes.contains(.init(leg: 0, kind: .termsChanged(from: offer, to: revised))))
        #expect(recovery.legs[0].offer == revised && recovery.legs[0].latestDeparture <= legs[0].latestDeparture)
        #expect(recovery.legs[0].departure == legs[0].departure && recovery.legs[1] == legs[1])
        #expect(recovery.approvable)

        // Without a fresh approval nothing runs, even past the departure.
        var idle = game
        let wallet = idle.state.player.credits, hold = idle.state.player.boardedShip?.cargo
        try idle.send(.advanceTime(to: legs[0].departure.addingDays(1)))
        #expect(idle.state.player.credits == wallet && idle.state.player.boardedShip?.cargo == hold)
        #expect(idle.state.activeJourney == nil && idle.state.orders.active == nil)
        #expect(idle.state.orders.revision == stopped)

        // Ending the route after the revised job is an explicit edit.
        let shorter = planner.revising(recovery, legs: Array(recovery.legs.prefix(1)), from: game.state, catalog: game.catalog)
        #expect(shorter.changes.contains(.init(leg: 1, kind: .legsDropped(1))) && shorter.approvable)
        try game.send(.schedule(shorter.instruction, ship: game.ship))
        let done = try game.sleep().state
        let receipt = try #require(done.ledger.latest)
        #expect(receipt.manifest.contract == revised && done.player.currentStation == mars)
        #expect(receipt.deliveryPayment == revised.payout(at: receipt.journey.arrivesAt))
        #expect(done.orders.latest?.message.contains("Route complete.") == true)
    }

    @Test func aFlexibleJobPastItsCutoffSpendsNothingWithoutAFreshApproval() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        let offer = try #require(leg.offer)
        leg.purchases[0].unitCeiling = 5
        leg.response = .flexible(days: 3)
        let review = planner.review([leg], from: game.state, catalog: game.catalog)
        #expect(review.approvable && review.conflicts.allSatisfy { $0.outcome == .waits(days: 3) })
        let wallet = game.state.player.credits
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure.addingDays(3)))
        let stop = try #require(game.state.orders.latest)
        #expect(stop.kind == .stopped && stop.date == leg.departure.addingDays(3))
        #expect(game.state.orders.revision != nil && game.state.player.credits == wallet)
        try game.coldLoad()

        // The signing cutoff passes while the route is held.
        try game.send(.advanceTime(to: offer.acceptUntil.addingDays(1)))
        #expect(game.state.player.credits == wallet && game.state.activeJourney == nil)
        let recovery = try #require(planner.recovery(from: game.state, catalog: game.catalog))
        let job = try #require(recovery.unresolved.first)
        #expect(job.releasesJob && !recovery.approvable)
        #expect(throws: CommandRejection.self) { try game.send(.schedule(recovery.instruction, ship: game.ship)) }

        // Releasing the job keeps the approved window. Only an explicit
        // reschedule opens a new one, and both are listed for approval.
        let released = try #require(planner.repairing(job, in: recovery, from: game.state, catalog: game.catalog))
        #expect(released.legs[0].latestDeparture == leg.latestDeparture && released.legs[0].offer == nil)
        #expect(released.changes.contains(.init(leg: 0, kind: .jobReleased(offer.lane.name))))
        let window = try #require(released.unresolved.first)
        #expect(window.kind == .windowPassed(latest: leg.latestDeparture, reopen: game.now.addingDays(3)) && !released.approvable)
        let reopened = try #require(planner.repairing(window, in: released, from: game.state, catalog: game.catalog))
        #expect(reopened.legs[0].latestDeparture == game.now.addingDays(3))
        #expect(reopened.changes.contains(.init(leg: 0, kind: .windowChanged(from: leg.latestDeparture, to: game.now.addingDays(3)))))
        #expect(reopened.approvable && game.state.player.credits == wallet)
    }

    @Test func aDeadlineOneSecondAwayStillFliesAndOneSecondLateDoesNot() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        let offer = try #require(leg.offer)
        // The last second this loaded coast still delivers on time.
        let cutoff = try #require(try planner.latestDeparture(for: leg, from: game.state, catalog: game.catalog))
        #expect(cutoff > game.now && cutoff < offer.acceptUntil)
        leg.latestDeparture = cutoff
        try game.send(.advanceTime(to: cutoff))
        let last = planner.recovery(of: [leg], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        #expect(last.legs[0].departure == cutoff && last.legs[0].offer == offer)
        #expect(last.unresolved.isEmpty && last.approvable)

        try game.send(.advanceTime(to: GameTime(elapsedSeconds: cutoff.elapsedSeconds + 1)))
        let late = planner.recovery(of: [leg], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        // No new window could deliver on time, so none is offered: the job lapsed.
        #expect(late.unresolved.map(\.kind) == [.jobLapsed(offer.lane.name)] && !late.approvable)
        #expect(throws: CommandRejection.self) { try game.send(.schedule(late.instruction, ship: game.ship)) }
        let released = try #require(planner.repairing(late.unresolved[0], in: late, from: game.state, catalog: game.catalog))
        #expect(released.legs[0].offer == nil && released.legs[0].latestDeparture == cutoff && !released.approvable)
        let window = try #require(released.unresolved.first)
        #expect(window.kind == .windowPassed(latest: cutoff, reopen: game.now))
        let reopened = try #require(planner.repairing(window, in: released, from: game.state, catalog: game.catalog))
        #expect(reopened.legs[0].latestDeparture == game.now && reopened.approvable)
    }

    @Test func aPostingPastItsSigningCutoffIsWithdrawnAndTheOldWindowIsNotReused() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        let offer = try #require(leg.offer)
        try game.send(.advanceTime(to: GameTime(elapsedSeconds: offer.acceptUntil.elapsedSeconds + 1)))
        let late = planner.recovery(of: [leg], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        let job = try #require(late.unresolved.first { $0.releasesJob })
        #expect(!late.approvable && !late.review.approvable)
        #expect(throws: CommandRejection.self) { try game.send(.schedule(late.instruction, ship: game.ship)) }
        let released = try #require(planner.repairing(job, in: late, from: game.state, catalog: game.catalog))
        // The approved window ended at the old cutoff. It is not reused.
        #expect(released.legs[0].latestDeparture == offer.acceptUntil && !released.approvable)
        #expect(released.unresolved.map(\.kind) == [.windowPassed(latest: offer.acceptUntil, reopen: game.now)])
    }

    @Test func aWaitTheReviewPromisesIsTheWaitTheSimulatorRuns() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        let cash = game.state.player.credits
        leg.purchases[0].unitCeiling = 16
        leg.response = .flexible(days: 2)
        let review = planner.review([leg], from: game.state, catalog: game.catalog)
        #expect(review.approvable && review.conflicts.map(\.outcome) == [.waits(days: 2)])
        try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(game.state.orders.latest?.kind == .waiting && game.state.player.credits == cash)

        // Terms clear during the wait: the leg departs on the next check.
        var cheaper = game
        cheaper.catalog.stations[ceres]?.marketRules[water]?.basePrice = 1
        try cheaper.send(.advanceTime(to: leg.departure.addingDays(1)))
        let flight = try #require(cheaper.state.activeJourney)
        #expect(flight.departedAt == leg.departure.addingDays(1) && flight.manifest.contract == leg.offer)
        #expect(cash - cheaper.state.player.credits <= leg.maximumSpend)

        // They never clear: it stops exactly when the review said, unspent.
        try game.send(.advanceTime(to: leg.departure.addingDays(3)))
        let stop = try #require(game.state.orders.entries.first { $0.kind == .stopped })
        #expect(stop.date == leg.departure.addingDays(2))
        #expect(game.state.orders.entries.contains { $0.kind == .waiting })
        #expect(game.state.player.credits == cash && game.state.activeJourney == nil)
    }

    @Test func goodsAlreadyAboardAreCarriedInsteadOfBoughtAgain() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        let offer = try #require(leg.offer)
        #expect(leg.purchases == [PurchaseLimit(item: water, quantity: 8, unitCeiling: 17)])
        // Water from an interrupted sale is still aboard.
        try game.send(.buy(commodity: water, quantity: 3, station: ceres, ship: game.ship))
        let aboard = try #require(game.state.player.boardedShip?.cargo)
        #expect(aboard[water] == 5)
        let recovery = planner.recovery(of: [leg], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        let held = try #require(recovery.changes.first { if case .cargoAboard = $0.kind { true } else { false } })
        #expect(held.kind == .cargoAboard(aboard) && !held.needsAction)
        let carried = try #require(planner.repairing(held, in: recovery, from: game.state, catalog: game.catalog))
        // The job still gets all ten units. Only the shortfall is bought.
        #expect(carried.legs[0].purchases.map(\.quantity) == [offer.quantity - 5])
        #expect(carried.changes.contains(.init(leg: 0, kind: .purchaseChanged(water, from: 8, to: 5))))
        #expect(carried.approvable)
        let cash = game.state.player.credits
        try game.send(.schedule(carried.instruction, ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(flight.manifest.contract == offer)
        #expect(game.state.player.boardedShip?.cargo[water] == offer.quantity)
        #expect(cash - game.state.player.credits <= leg.maximumSpend)
    }

    @Test func editsSurviveAStateChangeAndAreCheckedAgain() throws {
        var game = try OrderTestRun()
        let legs = try twoLegs(game, wait: 0)
        var short = legs
        let landing = try game.projected(legs[0]).arrival
        short[1].maximumSpend = try planner.project(legs[1], from: landing, catalog: game.catalog).spend - 10
        try game.send(.schedule(.route(short), ship: game.ship))
        game.state = try game.sleep().state
        #expect(game.state.player.currentStation == mars && game.state.orders.revision?.index == 1)
        let held = try #require(planner.recovery(from: game.state, catalog: game.catalog))
        var recovery = held
        for change in held.unresolved {
            recovery = try #require(planner.repairing(change, in: recovery, from: game.state, catalog: game.catalog))
        }
        let cap = try #require(recovery.review.blocking.first { if case .spendCap = $0.limit { true } else { false } })
        let edited = planner.revising(recovery, legs: recovery.review.fixing(cap), from: game.state, catalog: game.catalog)
        #expect(edited.approvable && edited.legs[0].maximumSpend > short[1].maximumSpend)

        // Time passes with the review open. The raised cap stays, and the
        // passed window is named again for the captain to settle.
        try game.send(.advanceTime(to: game.now.addingDays(1)))
        let again = try #require(planner.recovery(from: game.state, catalog: game.catalog, editing: edited.legs))
        #expect(again.legs[0].maximumSpend == edited.legs[0].maximumSpend)
        #expect(again.approved == [short[1]] && !again.approvable)
        let window = try #require(again.unresolved.first)
        let ready = try #require(planner.repairing(window, in: again, from: game.state, catalog: game.catalog))
        let final = ready.review.blocking.reduce(ready) { current, conflict in
            planner.revising(current, legs: current.review.fixing(conflict), from: game.state, catalog: game.catalog)
        }
        #expect(final.approvable && final.legs[0].maximumSpend >= edited.legs[0].maximumSpend)
        try game.send(.schedule(final.instruction, ship: game.ship))
        let home = try game.sleep().state
        #expect(home.player.currentStation == ceres && home.orders.latest?.kind == .arrived)
        #expect(home.ledger.completedJobs == 1)
    }

    @Test func aReviewIsReusedOnlyForTheIdenticalStateAndCatalog() throws {
        let game = try OrderTestRun()
        let leg = try game.first()
        let review = planner.review([leg], from: game.state, catalog: game.catalog)
        #expect(review.approvable)
        // Same clock, wallet and hold, but the posting is gone.
        var withdrawn = game.state
        withdrawn.board.offers.removeAll { $0.id == leg.offer?.id }
        let stale = planner.review([leg], from: withdrawn, catalog: game.catalog, reusing: review)
        #expect(!stale.approvable && stale.projections[0] == nil)
        // A content update moves the price without touching the state.
        var dearer = game.catalog
        dearer.stations[ceres]?.marketRules[water]?.basePrice += 10
        let requoted = planner.review([leg], from: game.state, catalog: dearer, reusing: review)
        #expect(requoted.projections[0]?.spend != review.projections[0]?.spend)
        #expect(!requoted.blocking.isEmpty)
        // An identical start reuses the quotes for a limit edit. A planted
        // express quote proves the cache was read rather than requoted.
        var express = leg
        express.burn = .express
        let planted = RouteReview(legs: [leg], projections: [try game.projected(express)], conflicts: [],
                                  start: game.state, catalog: game.catalog)
        var capped = [leg]
        capped[0].maximumSpend += 5
        let reused = planner.review(capped, from: game.state, catalog: game.catalog, reusing: planted)
        #expect(reused.projections[0]?.flight.burnProfile == .express)
        let fresh = planner.review(capped, from: withdrawn, catalog: game.catalog, reusing: planted)
        #expect(fresh.projections[0] == nil)
        var otherCatalog = game.catalog
        otherCatalog.stations[ceres]?.marketRules[water]?.basePrice += 1
        let refreshed = planner.review(capped, from: game.state, catalog: otherCatalog, reusing: planted)
        #expect(refreshed.projections[0]?.flight.burnProfile == .economy)
    }

    @Test func spotGoodsAboardNeverCutAnApprovedSpotPurchase() throws {
        var game = try OrderTestRun()
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false, profiles: [.economy])
        let spot = try #require(desk.singleLoads(using: [], cabins: false).first {
            $0.purchases.count == 1 && $0.purchases[0].quantity > 3 && $0.affordable && $0.waitSeconds == 0
        })
        let leg = ScheduledLeg(plan: spot)
        let item = leg.purchases[0].item, volume = leg.purchases[0].quantity
        try game.send(.buy(commodity: item, quantity: 3, station: ceres, ship: game.ship))
        let held = game.state.player.boardedShip?.cargo[item] ?? 0
        #expect(held >= 3 && held < volume)
        let recovery = planner.recovery(of: [leg], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        let aboard = try #require(recovery.changes.first { if case .cargoAboard = $0.kind { true } else { false } })
        // Those goods may have been aboard when the captain approved the
        // purchase, so the hold is shown and the volume is left alone.
        let hold = try #require(game.state.player.boardedShip?.cargo)
        #expect(!aboard.needsAction && aboard.kind == .cargoAboard(hold))
        #expect(planner.repairing(aboard, in: recovery, from: game.state, catalog: game.catalog) == nil)
        #expect(recovery.legs[0].purchases == leg.purchases && recovery.legs[0].purchases[0].quantity == volume)
        #expect(!recovery.changes.contains { if case .purchaseChanged = $0.kind { true } else { false } })
    }

    @Test func aLaterJobIsRequotedFromTheCatalogAndCanBeReleasedWhenWithdrawn() throws {
        let game = try OrderTestRun()
        let first = try game.first()
        let landing = try game.projected(first).arrival
        let desk = FreightDesk(state: landing, catalog: game.catalog, planner: planner, windows: false, profiles: [.economy])
        let job = try #require(desk.jobs.first { job in
            job.best?.affordable == true && job.best?.waitSeconds == 0 &&
                game.catalog.freightLanes.contains { $0.id == job.offer.lane.id }
        })
        let plan = try #require(job.best)
        let later = ScheduledLeg(plan: plan)
        let legs = [first, later]
        #expect(planner.review(legs, from: game.state, catalog: game.catalog).approvable)
        let old = try #require(later.offer)

        var patched = game.catalog
        let lane = try #require(patched.freightLanes.firstIndex { $0.id == old.lane.id })
        patched.freightLanes[lane].payment += 30
        let revised = planner.recovery(of: legs, completed: 0, total: 2, from: game.state, catalog: patched)
        let terms = try #require(revised.changes.first { $0.leg == 1 && $0.releasesJob })
        guard case .termsChanged(let from, let to) = terms.kind else {
            Issue.record("Expected revised terms on the later leg, got \(terms.kind)")
            return
        }
        #expect(from == old && to.id == old.id && to.lane.payment > old.lane.payment)
        #expect(revised.legs[1].offer == to && revised.legs[1].latestDeparture <= later.latestDeparture)

        var withdrawn = game.catalog
        withdrawn.freightLanes.removeAll { $0.id == old.lane.id }
        let gone = planner.recovery(of: legs, completed: 0, total: 2, from: game.state, catalog: withdrawn)
        let missing = try #require(gone.unresolved.first)
        #expect(missing.leg == 1 && missing.kind == .jobWithdrawn(old.lane.name) && !gone.approvable)
        let released = try #require(planner.repairing(missing, in: gone, from: game.state, catalog: withdrawn))
        #expect(released.legs[1].offer == nil && released.legs[0] == gone.legs[0])
        #expect(released.changes.contains(.init(leg: 1, kind: .jobReleased(old.lane.name))))
        #expect(released.legs[1].latestDeparture == later.latestDeparture)
    }

    @Test func passengersWhoCanNoLongerBoardAreClearedOnlyOnRequest() throws {
        var (game, _) = try fullPipitAtVesta()
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let best = try #require(desk.onward(using: desk.jobs).shortlist().first)
        let cabin = try #require(best.plan.cabin)
        let leg = ScheduledLeg(plan: best.plan)
        try game.send(.advanceTime(to: GameTime(elapsedSeconds: cabin.closesAt.elapsedSeconds + 1)))
        let recovery = planner.recovery(of: [leg], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        let gone = try #require(recovery.unresolved.first)
        #expect(gone.kind == .cabinUnavailable && recovery.unresolved.count == 1 && !recovery.approvable)
        let cleared = try #require(planner.repairing(gone, in: recovery, from: game.state, catalog: game.catalog))
        #expect(cleared.legs[0].cabin == nil && cleared.changes.contains(.init(leg: 0, kind: .cabinChanged)))
        // The boarding cutoff was the approved window. It is not stretched.
        #expect(cleared.legs[0].latestDeparture == leg.latestDeparture && !cleared.approvable)
        #expect(passed(cleared.unresolved.first, latest: leg.latestDeparture))
    }
}

/// A sale at this port is part of each onward option's outcome. Ranking,
/// the loss filter and the displayed net all use that same total.
struct OnwardRankingTests {
    private func advice(gain: Int) throws -> (OnwardAdvice, [LoadPlan]) {
        let (game, _) = try fullPipitAtVesta()
        let journey = try #require(game.state.ledger.latest?.id)
        var sold = game
        try sold.send(.sellArrivalCargo(journey: journey))
        let real = HoldSale(from: game.state, to: sold.state)
        var bids = sold.state
        bids.player.credits -= real.gain - gain
        let sale = HoldSale(from: game.state, to: bids)
        #expect(sale.gain == gain)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let selling = FreightDesk(state: sold.state, catalog: game.catalog, planner: planner)
        let plans = selling.onwardCandidates(using: selling.jobs)
        return (OnwardAdvice(keeping: desk.onwardCandidates(using: desk.jobs), state: game.state, catalog: game.catalog,
                             selling: plans, sale: sale), plans.filter(\.affordable))
    }

    @Test func aLosingSaleHereFiltersAndRanksOnTheWholeOutcome() throws {
        let (probe, plans) = try advice(gain: 0)
        let positive = plans.map(\.forecast.net).filter { $0 > 0 }.sorted()
        let small = try #require(positive.first), top = try #require(positive.last)
        #expect(top > small)
        #expect(probe.shortlist(.perTrip, sell: true).first?.net == top)

        // The sale here loses exactly the smallest flight profit.
        let (onward, _) = try advice(gain: -small)
        for priority in TradePriority.allCases {
            let list = onward.shortlist(priority, sell: true)
            #expect(!list.isEmpty || priority == .spot)
            if list.contains(where: { $0.net > 0 }) { #expect(list.allSatisfy { $0.net > 0 }) }
            for option in list { #expect(option.net == option.plan.forecast.net - small) }
        }
        // The plan-only filter would have shown a departure that now breaks even.
        let breakEven = onward.ranked(.perTrip, sell: true).filter { $0.plan.forecast.net > 0 && $0.net <= 0 }
        #expect(!breakEven.isEmpty)
        #expect(onward.shortlist(.perTrip, sell: true).allSatisfy { option in !breakEven.contains { $0.plan == option.plan } })

        // Per day ranks the same totals over each flight's time.
        let daily = onward.ranked(.daily, sell: true)
        let best = try #require(daily.filter { $0.net > 0 }.map(\.ratePerDay).max())
        #expect(daily.first?.ratePerDay == best)
        let trips = onward.ranked(.perTrip, sell: true).filter { $0.net > 0 }
        #expect(trips.count > 1)
        #expect(zip(trips, trips.dropFirst()).allSatisfy { $0.net >= $1.net })
    }

    @Test func whenEveryOutcomeLosesTheLeastLossLeads() throws {
        let (onward, plans) = try advice(gain: 0)
        let top = try #require(plans.map(\.forecast.net).max())
        let (losing, _) = try advice(gain: -(top + 1_000))
        let list = losing.shortlist(.perTrip, sell: true)
        #expect(!list.isEmpty && list.allSatisfy { $0.net < 0 })
        let ranked = losing.ranked(.perTrip, sell: true)
        let ready = ranked.prefix { $0.plan.readyToBook }
        #expect(ready.count > 1)
        #expect(zip(ready, ready.dropFirst()).allSatisfy { $0.net >= $1.net })
        // Keeping the hold is compared on the same basis.
        let advantage = try #require(losing.keepAdvantage(.perTrip))
        let kept = try #require(onward.shortlist(.perTrip, sell: false).first)
        #expect(advantage == kept.net - list[0].net && advantage > 0)
    }

    @Test func aRetainedVariantIsRankedOnItsOwnTotal() throws {
        let (game, _) = try fullPipitAtVesta()
        let journey = try #require(game.state.ledger.latest?.id)
        var sold = game
        try sold.send(.sellArrivalCargo(journey: journey))
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let selling = FreightDesk(state: sold.state, catalog: game.catalog, planner: planner)
        let advice = desk.onward(using: desk.jobs, selling: selling)
        let ranked = advice.ranked(.perTrip, sell: true)
        let variant = try #require(ranked.first { $0.partialSale })
        let full = try #require(variant.replaces)
        #expect(variant.net > OnwardOption(full, sale: advice.sale, seats: 1).net)
        // The full-sale twin is replaced, and the order uses the variant's total.
        #expect(!ranked.contains { $0.plan == full })
        let positive = ranked.filter { $0.net > 0 }
        #expect(positive.count > 1)
        #expect(zip(positive, positive.dropFirst()).allSatisfy { $0.net >= $1.net })
        let index = try #require(ranked.firstIndex { $0.partialSale })
        #expect(ranked[..<index].allSatisfy { $0.net >= variant.net })
    }

    @Test func eachSpareCargoChoiceKeepsItsOwnRetainedVariant() throws {
        var (game, _) = try fullPipitAtVesta()
        // The same hold and berth in a Petrel: one private berth, twenty units.
        let pipit = try #require(game.state.player.boardedShip)
        let model = try #require(game.catalog.hulls[ShipHullID(rawValue: "hull.petrel")])
        var petrel = model.stockShip(id: pipit.id, serial: 1)
        petrel.lots = pipit.lots
        petrel.fuel = min(pipit.fuel, petrel.fuelCapacity)
        game.state.player.ownedShips[pipit.id] = petrel
        #expect(model.passengerSeats == 1 && model.hold == 20)
        // The preview sells the crate and four drums. Two drums stay aboard
        // as spare goods, so every job is priced to keep them or sell them.
        var sold = game
        try sold.send(.sell(commodity: machinery, quantity: 1, station: vesta, ship: sold.ship))
        try sold.send(.sell(commodity: water, quantity: 4, station: vesta, ship: sold.ship))
        #expect(sold.state.player.boardedShip?.cargo == [water: 2])
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let selling = FreightDesk(state: sold.state, catalog: game.catalog, planner: planner)
        let advice = desk.onward(using: desk.jobs, selling: selling)
        let candidates = try #require(advice.selling?.candidates)
        // The Ceres machinery job with Mira, once per spare choice, same departure.
        let pairs = candidates.filter { $0.offer?.commodity == machinery && $0.cabin != nil && $0.spareCargo == .keep }
            .compactMap { keep -> (LoadPlan, LoadPlan)? in
                guard let sell = candidates.first(where: {
                    $0.offer == keep.offer && $0.cabin == keep.cabin && $0.spareCargo == .sell &&
                        $0.forecast.quote.burnProfile == keep.forecast.quote.burnProfile &&
                        $0.forecast.quote.departureElapsedSeconds == keep.forecast.quote.departureElapsedSeconds
                }) else { return nil }
                return (keep, sell)
            }
        #expect(!pairs.isEmpty)
        var both = 0
        for (keep, sell) in pairs {
            let keptOption = advice.option(keep, afterSale: true), soldOption = advice.option(sell, afterSale: true)
            // Each direction gets its own choice back, never the other's.
            #expect(keptOption.plan.spareCargo == .keep && soldOption.plan.spareCargo == .sell)
            #expect(keptOption.replaces == nil || keptOption.replaces == keep)
            #expect(soldOption.replaces == nil || soldOption.replaces == sell)
            if keptOption.partialSale && soldOption.partialSale {
                both += 1
                #expect(keptOption.plan != soldOption.plan && keptOption.net != soldOption.net)
                #expect(keptOption.retained == [machinery: 1] && soldOption.retained == [machinery: 1])
            }
        }
        #expect(both > 0)
        for variant in advice.retained {
            let source = try #require(variant.replaces)
            #expect(variant.sameDeparture(as: source) && variant.plan.spareCargo == source.spareCargo)
        }
        // No outcome is listed twice.
        let ranked = advice.ranked(.perTrip, sell: true)
        for (index, option) in ranked.enumerated() {
            #expect(!ranked[(index + 1)...].contains { $0.plan == option.plan && $0.sale == option.sale })
        }
    }

    @Test func aRetainedVariantKeepsItsPartiesDepartureAndBurnAndNeverSellsMore() throws {
        let (game, _) = try fullPipitAtVesta()
        let journey = try #require(game.state.ledger.latest?.id)
        var sold = game
        try sold.send(.sellArrivalCargo(journey: journey))
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let selling = FreightDesk(state: sold.state, catalog: game.catalog, planner: planner)
        let advice = desk.onward(using: desk.jobs, selling: selling)
        let sale = try #require(advice.sale)
        let variants = advice.ranked(.perTrip, sell: true).filter(\.partialSale)
        #expect(!variants.isEmpty)
        // The job and Mira together: keeping the crate must not drop her.
        #expect(variants.contains { $0.work == .mixed && $0.plan.cabin != nil })
        for variant in variants {
            let full = try #require(variant.replaces)
            #expect(variant.plan.cabin == full.cabin && variant.plan.offer == full.offer)
            #expect(variant.plan.forecast.quote.burnProfile == full.forecast.quote.burnProfile)
            #expect(variant.plan.forecast.quote.departureElapsedSeconds == full.forecast.quote.departureElapsedSeconds)
            let smaller = try #require(variant.sale)
            #expect(smaller.sold.allSatisfy { $0.value <= sale.sold[$0.key, default: 0] } && smaller.proceeds < sale.proceeds)
            #expect(variant.rebuys.isEmpty && variant.net == variant.plan.forecast.net + smaller.gain)
        }
    }
}

/// Fix 5, round 3: every authorized difference is listed, a released job
/// never takes extra trade with it, and the held route only resumes on the
/// ship and berth it stopped at.
struct RecoveryDiffTests {
    private func kinds(_ recovery: RouteRecovery) -> [RouteChange.Kind] { recovery.changes.map(\.kind) }

    @Test func everyLimitAndSettingTheCaptainEditsIsListedForReview() throws {
        let game = try OrderTestRun()
        let leg = try game.first()
        let ceiling = try #require(leg.purchases.first?.unitCeiling)
        var edited = leg
        edited.maximumSpend += 25
        edited.purchases[0].unitCeiling = ceiling + 2
        edited.minimumSpotProceeds = leg.minimumSpotProceeds == nil ? 40 : nil
        edited.fuelReserve += 1
        edited.burn = .express
        edited.response = .flexible(days: 2)
        let recovery = planner.recovery(of: [leg], editing: [edited], completed: 0, total: 1,
                                        from: game.state, catalog: game.catalog)
        let listed = kinds(recovery)
        #expect(recovery.approved == [leg] && recovery.legs[0].maximumSpend == edited.maximumSpend)
        #expect(listed.contains(.capChanged(from: leg.maximumSpend, to: edited.maximumSpend)))
        #expect(listed.contains(.ceilingChanged(water, from: ceiling, to: ceiling + 2)))
        // Keeping or selling spare goods is a choice even when no quantity moves.
        #expect(listed.contains(.floorChanged(from: leg.minimumSpotProceeds, to: edited.minimumSpotProceeds)))
        #expect(!listed.contains { if case .purchaseChanged = $0 { true } else { false } })
        #expect(listed.contains(.reserveChanged(from: leg.fuelReserve, to: edited.fuelReserve)))
        #expect(listed.contains(.burnChanged(from: leg.burn, to: .express)))
        #expect(listed.contains(.responseChanged(from: leg.response, to: .flexible(days: 2))))

        // Every response is compared, backups included.
        let backup = RouteResponse.adaptive(AlternateLoad(destination: mars, purchase: .init(item: water, quantity: 2, unitCeiling: 30),
                                                          minimumProceeds: 10, minimumNet: 5))
        for response in [nil, RouteResponse.flexible(days: 1), backup] where response != leg.response {
            var other = leg
            other.response = response
            let revised = planner.revising(recovery, legs: [other], from: game.state, catalog: game.catalog)
            #expect(kinds(revised).contains(.responseChanged(from: leg.response, to: response)))
            #expect(revised.approved == [leg])
        }

        // The review is requoted for each edit: a cap below the spend is
        // named with the edited value, and undoing it clears every change.
        let spend = try game.projected(leg).spend
        var short = leg
        short.maximumSpend = spend - 1
        let capped = planner.revising(recovery, legs: [short], from: game.state, catalog: game.catalog)
        #expect(!capped.approvable && capped.review.blocking.contains { $0.limit == .spendCap(required: spend, approved: spend - 1) })
        let undone = planner.revising(capped, legs: [leg], from: game.state, catalog: game.catalog)
        #expect(undone.approvable && undone.approved == [leg])
        #expect(!kinds(undone).contains { if case .capChanged = $0 { true } else { false } })
    }

    @Test func releasingAJobNeverCutsAPurchaseThatIncludesExtraTradeOfTheSameItem() throws {
        let game = try OrderTestRun()
        var leg = try game.first()
        let offer = try #require(leg.offer)
        let held = try #require(game.state.player.boardedShip?.cargo[water])
        // The job needs eight more. The captain approved five extra to trade.
        #expect(leg.purchases[0].quantity == offer.quantity - held)
        leg.purchases[0].quantity = offer.quantity - held + 5
        let total = leg.purchases[0].quantity

        // Goods aboard never cut a purchase that includes extra trade.
        let start = planner.recovery(of: [leg], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        let aboard = try #require(start.changes.first { if case .cargoAboard = $0.kind { true } else { false } })
        #expect(planner.repairing(aboard, in: start, from: game.state, catalog: game.catalog) == nil)
        #expect(start.legs[0].purchases[0].quantity == total)

        let gone = try #require(FreightOffer(lane: offer.lane, time: offer.postedAt.addingDays(-400)))
        var stale = leg
        stale.offer = gone
        let blocked = planner.recovery(of: [stale], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        let withdrawn = try #require(blocked.unresolved.first)
        #expect(withdrawn.kind == .jobWithdrawn(offer.lane.name))
        let released = try #require(planner.repairing(withdrawn, in: blocked, from: game.state, catalog: game.catalog))
        #expect(released.legs[0].offer == nil && released.legs[0].purchases == stale.purchases)
        #expect(kinds(released).contains(.jobReleased(offer.lane.name)))
        // More than the job needs was approved, so part of it was extra
        // trade. Which part is unknown: it is shown, never cut for the captain.
        let kept = try #require(released.changes.first { if case .purchaseKept = $0.kind { true } else { false } })
        #expect(kept.kind == .purchaseKept(water, quantity: total, jobUnits: 0) && !kept.canRepair && !kept.needsAction)
        #expect(planner.repairing(kept, in: released, from: game.state, catalog: game.catalog) == nil)
        var unknown = stale
        #expect(!kept.repair(&unknown) && unknown == stale)

        // The captain's own edit is listed, and the remaining purchase is
        // still named without offering another cut.
        var edited = released.legs
        edited[0].purchases[0].quantity = 5
        let trimmed = planner.revising(released, legs: edited, from: game.state, catalog: game.catalog)
        #expect(kinds(trimmed).contains(.purchaseChanged(water, from: total, to: 5)))
        #expect(kinds(trimmed).contains(.purchaseKept(water, quantity: 5, jobUnits: 0)))
        #expect(trimmed.legs[0].purchases[0].unitCeiling == leg.purchases[0].unitCeiling)
    }

    @Test func aRepairedJobPurchaseIsNotCutTwiceAfterTheJobIsReleased() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        let offer = try #require(leg.offer)
        try game.send(.buy(commodity: water, quantity: 3, station: ceres, ship: game.ship))
        let start = planner.recovery(of: [leg], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        let aboard = try #require(start.changes.first { if case .cargoAboard = $0.kind { true } else { false } })
        let carried = try #require(planner.repairing(aboard, in: start, from: game.state, catalog: game.catalog))
        #expect(carried.legs[0].purchases.map(\.quantity) == [5])
        // Asking again changes nothing.
        let again = try #require(carried.changes.first { if case .cargoAboard = $0.kind { true } else { false } })
        #expect(planner.repairing(again, in: carried, from: game.state, catalog: game.catalog) == nil)

        let release = RouteChange(leg: 0, kind: .jobWithdrawn(offer.lane.name))
        let released = try #require(planner.repairing(release, in: carried, from: game.state, catalog: game.catalog))
        // Still named, but the already repaired quantity is left to the captain.
        #expect(kinds(released).contains(.purchaseKept(water, quantity: 5, jobUnits: 0)))
        #expect(released.legs[0].purchases.map(\.quantity) == [5] && released.legs[0].offer == nil)
    }

    @Test func aRevisedPostingThatChangesTheCargoIsWithdrawnNotRequoted() throws {
        let game = try OrderTestRun()
        let leg = try game.first()
        let posted = try #require(leg.offer)
        let old = posted.lane
        var lane = FreightLane(old.name, id: old.id, from: old.origin, to: old.destination, cargo: old.commodity,
                               quantity: old.quantity + 1, reserve: old.reserve, payment: old.payment, days: old.days,
                               earlyDays: old.earlyDays, earlyBonus: old.earlyBonus, priorityDays: old.priorityDays,
                               priorityBonus: old.priorityBonus, requires: old.requiredCapabilities,
                               requiredHull: old.requiredHull)
        let other = try #require(FreightOffer(lane: lane, time: posted.postedAt))
        #expect(other.id == posted.id)
        var stale = leg
        stale.offer = other
        let recovery = planner.recovery(of: [stale], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        #expect(recovery.unresolved.map(\.kind) == [.jobWithdrawn(posted.lane.name)] && !recovery.approvable)
        #expect(!kinds(recovery).contains { if case .termsChanged = $0 { true } else { false } })
        #expect(recovery.legs[0].offer == other)
        // A payout change on the same cargo is requoted and listed.
        lane = posted.lane
        lane.payment -= 20
        let cheaper = try #require(FreightOffer(lane: lane, time: posted.postedAt))
        stale.offer = cheaper
        let terms = planner.recovery(of: [stale], completed: 0, total: 1, from: game.state, catalog: game.catalog)
        #expect(kinds(terms).contains(.termsChanged(from: cheaper, to: posted)) && terms.legs[0].offer == posted)
    }

    @Test func aHeldRouteOnlyResumesOnTheShipAndBerthWhereItStopped() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        leg.purchases[0].unitCeiling = 5
        leg.response = .flexible(days: 1)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure.addingDays(2)))
        #expect(game.state.orders.revision != nil && game.state.orders.latest?.kind == .stopped)
        #expect(planner.recovery(from: game.state, catalog: game.catalog) != nil)

        var swapped = game.state
        let spare = ShipID(rawValue: "ship.spare")
        let model = try #require(swapped.player.boardedShip?.hull)
        let hull = try #require(game.catalog.hulls[model])
        swapped.player.ownedShips[spare] = hull.stockShip(id: spare, serial: 2)
        swapped.player.activeShip = spare
        #expect(swapped.player.boardedShip?.id == spare)
        #expect(planner.recovery(from: swapped, catalog: game.catalog) == nil)

        var moved = game.state
        moved.player.currentStation = mars
        #expect(planner.recovery(from: moved, catalog: game.catalog) == nil)
    }

    @Test func aBookingOnALaterLegIsCheckedAtThatLegsDeparture() throws {
        let (game, rafi) = try fullPipitAtVesta()
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let mira = try #require(desk.onward(using: desk.jobs).shortlist().first { $0.work == .cabin })
        let out = ScheduledLeg(plan: mira.plan)
        let landing = try planner.project(out, from: game.state, catalog: game.catalog).arrival
        // Rafi's Ceres reservation closed well before this route returns there.
        #expect(rafi.closesAt < landing.currentTime)
        // The approved window has also passed. The booking is named, and no
        // new window is offered for passengers who can no longer board.
        var back = ScheduledLeg(origin: ceres, destination: vesta, burn: .economy, departure: landing.currentTime,
                                latestDeparture: GameTime(elapsedSeconds: landing.currentTime.elapsedSeconds - 1),
                                maximumSpend: 2_000, fuelReserve: 1)
        back.cabin = rafi
        let recovery = planner.recovery(of: [out, back], completed: 0, total: 2, from: game.state, catalog: game.catalog)
        let later = recovery.changes(on: 1).map(\.kind)
        #expect(later.contains(.cabinUnavailable) && !recovery.approvable)
        #expect(!later.contains { if case .windowPassed = $0 { true } else { false } })
        #expect(!recovery.changes(on: 0).contains { $0.kind == .cabinUnavailable })
        let cleared = try #require(planner.repairing(.init(leg: 1, kind: .cabinUnavailable), in: recovery,
                                                     from: game.state, catalog: game.catalog))
        #expect(cleared.legs[1].cabin == nil && cleared.legs[0] == recovery.legs[0])
        #expect(cleared.changes.contains(.init(leg: 1, kind: .cabinChanged)))
        #expect(!cleared.changes.contains { $0.kind == .cabinUnavailable })
        // Without the booking, the passed window is what remains to settle.
        #expect(passed(cleared.unresolved.first, latest: back.latestDeparture))
    }
}
