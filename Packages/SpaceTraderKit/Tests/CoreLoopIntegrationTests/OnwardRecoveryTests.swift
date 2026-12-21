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

/// The plan editor's view of approved legs: rebuilt as stops on the one
/// shared plan and quoted by the same walk that approves and flies it.
private func editor(_ legs: [ScheduledLeg], _ game: OrderTestRun,
                    catalog: GameCatalog? = nil) -> (plan: VoyageItinerary, quote: ItineraryQuote) {
    let plan = GameState.rebuild(legs, continuation: [], now: game.now)
    return (plan, game.state.itineraryQuote(plan, catalog: catalog ?? game.catalog, planner: planner))
}

private extension OrderTestRun {
    var planRevision: Int { state.voyagePlan(for: ship)?.revision ?? 0 }

    func held(catalog other: GameCatalog? = nil) throws -> StoppedPlan {
        try #require(state.stoppedPlan(catalog: other ?? catalog, planner: planner))
    }

    /// Save `plan` as the hull's plan and approve its first `legs` stops,
    /// as the editor's Approve does: a fresh authorization.
    mutating func approvePlan(_ plan: VoyageItinerary, legs: Int? = nil) throws {
        try send(.editVoyagePlan(plan, ship: ship, revision: planRevision))
        try send(.approveVoyagePlan(ship: ship, legs: legs ?? plan.stops.count, revision: planRevision))
    }

    func approvalRefused(_ plan: VoyageItinerary, legs: Int? = nil) -> Bool {
        var copy = self
        guard (try? copy.send(.editVoyagePlan(plan, ship: ship, revision: planRevision))) != nil else { return true }
        return (try? copy.send(.approveVoyagePlan(ship: ship, legs: legs ?? plan.stops.count, revision: copy.planRevision))) == nil
    }
}

/// Limits and bookings on approved legs, read by the plan editor before
/// approval, and repaired in place on the plan's own stops.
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
        // The editor names the short cap on stop 2, at Mars, and nowhere else.
        var (plan, quote) = editor(legs, game)
        let limits = try #require(quote.stops[1].limits)
        #expect(quote.stops[0].limits?.issue == nil && quote.stops[1].port == ceres)
        #expect(limits.issue != nil && limits.maximumSpend == legs[1].maximumSpend)
        #expect(limits.spend == legs[1].maximumSpend + 10)
        #expect(game.approvalRefused(plan))

        // An authorized wait is the captain's call, not an error.
        var patient = plan
        try patient.update(at: 1) { $0.response = .flexible(days: 5) }
        let waiting = game.state.itineraryQuote(patient, catalog: game.catalog, planner: planner)
        #expect(waiting.stops[1].waitsOnLimits && waiting.authorizationIssue(forFirst: 2) == nil)

        // One edit to that stop only. Its load, burn and floor stay put.
        try plan.update(at: 1) { $0.maximumSpend = limits.spend }
        let fixed = game.state.itineraryQuote(plan, catalog: game.catalog, planner: planner)
        #expect(fixed.authorizationIssue(forFirst: 2) == nil && fixed.stops[0].leg == quote.stops[0].leg)
        #expect(plan.stops[1].purchases == legs[1].purchases && plan.stops[1].minimumSpotProceeds == legs[1].minimumSpotProceeds)

        // Approved anyway as raw legs, the route stops at Mars where the editor said.
        var stubborn = game
        try stubborn.send(.schedule(.route(legs), ship: stubborn.ship))
        stubborn.state = try stubborn.sleep().state
        #expect(stubborn.state.orders.latest?.kind == .stopped)
        #expect(stubborn.state.orders.latest?.message.contains("over your \(legs[1].maximumSpend) cr cap") == true)
        #expect(stubborn.state.player.currentStation == mars && stubborn.state.ledger.completedJobs == 1)
        let held = try stubborn.held()
        #expect(held.completed == 1 && held.itinerary.stops.count == 1 && held.stoppedStop == 0)
        #expect(held.reason.contains("cap") && held.run == stubborn.state.orders.revision)
        let repeatCap = try #require(held.quote.stops[0].limits)
        #expect(repeatCap.issue != nil && repeatCap.maximumSpend == legs[1].maximumSpend)
        var repaired = held.itinerary
        try repaired.update(at: 0) { $0.maximumSpend = repeatCap.spend }
        // Nothing runs until the fresh approval.
        #expect(stubborn.state.orders.active == nil && stubborn.state.orders.revision != nil)
        try stubborn.approvePlan(repaired)
        #expect(stubborn.state.orders.revision == nil)
        let finished = try stubborn.sleep().state
        #expect(finished.player.currentStation == ceres && finished.ledger.completedJobs == 1)
        #expect(finished.orders.latest?.kind == .arrived)

        try game.approvePlan(plan)
        let done = try game.sleep().state
        #expect(done.orders.latest?.kind == .arrived)
        #expect(done.player.currentStation == ceres && done.ledger.completedJobs == 1)
    }

    @Test func approvingADepartureThatWouldStopAtOnceIsRefusedButAnAuthorizedWaitIsNot() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        leg.purchases[0].unitCeiling = 1
        let before = game.state
        do {
            try game.send(.schedule(.route([leg]), ship: game.ship))
            Issue.record("A departure that would stop at once was approved")
        } catch let issue as CommandRejection {
            #expect(issue.message.hasPrefix("Leg 1 would stop at departure."))
        }
        #expect(game.state == before)
        let (plan, quote) = editor([leg], game)
        let limits = try #require(quote.stops[0].limits)
        let price = try #require(try game.projected(leg).purchases.first?.lastUnitPrice)
        #expect(limits.issue != nil && limits.purchases.first?.lastUnitPrice == price && limits.purchases.first?.unitCeiling == 1)
        #expect(game.approvalRefused(plan))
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
        #expect(stopped.stopReason == game.state.orders.latest?.message)
        game.catalog = catalog
        try game.coldLoad()
        #expect(game.state.orders.revision == stopped)
        // On the shared plan: the landed leg settled here and is never
        // flown again; the sale held at this berth with the spare aboard,
        // and only the held leg is rebuilt as a stop for review.
        let held = try game.held()
        #expect(held.landed?.journey.id == flight.id && held.heldAtBerth && held.stoppedStop == nil)
        #expect(held.spare[machinery] == 1 && held.owed.isEmpty && held.completed == 1 && held.total == 2)
        #expect(held.approved == [home] && !held.planMatches && held.itinerary == held.rebuilt)
        #expect(held.rebuilt.origin == mars && held.rebuilt.ports == [mars, ceres] && held.rebuilt.stops[0].maximumSpend == 2_000)
        #expect(held.rebuilt.stops[0].disposition == .keep && held.reason == stopped.stopReason)

        // Dock time passes the approved departure while the captain is away.
        try game.send(.advanceTime(to: home.departure.addingDays(3)))
        let wallet = game.state.player
        let later = try game.held()
        #expect(later.changes.contains(.init(leg: 0, kind: .departureMoved(from: home.departure, to: game.now))))
        #expect(!later.changes.contains { if case .windowChanged = $0.kind { true } else { false } }, "Named once, as the departure")
        let resumed = try #require(later.quote.stops[0].leg)
        #expect(resumed.departure == game.now && resumed.maximumSpend == home.maximumSpend)
        #expect(resumed.fuelReserve == home.fuelReserve && resumed.minimumSpotProceeds == nil && resumed.response == nil)
        // Reviewing spends nothing and grants no authority: the old consent
        // never stretches to the new departure.
        #expect(game.state.player == wallet && game.state.orders.active == nil && game.state.activeJourney == nil)

        try game.approvePlan(later.itinerary)
        #expect(game.state.orders.revision == nil)
        let done = try game.sleep().state
        #expect(done.player.currentStation == ceres && done.ledger.completedJobs == 1)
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
        let (plan, quote) = editor([stale], game)
        // Flagged on its stop, with today's terms beside it. Never applied unasked.
        #expect(quote.stops[0].issue != nil)
        let revised = game.state.requotes(plan, quote: quote)
        #expect(revised == [StoppedPlan.Requote(stop: 0, key: plan.stops[0].key, old: older, new: posted)])
        #expect(plan.stops[0].offer == older)

        // The lane is no longer posted at all: withdrawn, not revised.
        var closed = game
        closed.state.board.offers.removeAll { $0.lane.id == posted.lane.id }
        let (bare, empty) = editor([leg], closed)
        let gone = closed.state.requotes(bare, quote: empty)
        #expect(gone.count == 1 && gone[0].new == nil && gone[0].old == posted && empty.stops[0].issue != nil)
        #expect(closed.approvalRefused(bare))
        // Releasing the job is the captain's edit. Its purchase stays until
        // they change it, and the change list names the goods still bought.
        var released = bare
        try released.update(at: 0) { $0.offer = nil }
        #expect(released.stops[0].purchases == leg.purchases && released.stops[0].port == leg.destination)
        let requote = closed.state.itineraryQuote(released, catalog: closed.catalog, planner: planner)
        #expect(requote.stops[0].issue == nil && requote.authorizationIssue(forFirst: 1) == nil)
        let changes = GameTransferPlanner.differences([leg], [try #require(requote.stops[0].leg)],
                                                      projections: [requote.stops[0].projection],
                                                      holds: [closed.state.player.boardedShip?.cargo])
        // Two units were aboard, so all eight bought were the job's shortfall.
        #expect(changes.contains(.init(leg: 0, kind: .jobReleased(posted.lane.name))))
        #expect(changes.contains(.init(leg: 0, kind: .purchaseKept(water, quantity: 8, jobUnits: 8))))
    }

    @Test func aWaitOnlyCountsWhenTheLegHasRoomToWait() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        let offer = try #require(leg.offer)
        leg.purchases[0].unitCeiling = 1
        leg.response = .flexible(days: 3)
        leg.latestDeparture = leg.departure
        #expect(leg.departureWait == 0)
        #expect(throws: CommandRejection.self) { try game.send(.schedule(.route([leg]), ship: game.ship)) }
        leg.latestDeparture = offer.acceptUntil
        #expect(leg.departureWait == min(3 * day, offer.acceptUntil.elapsedSeconds - leg.departure.elapsedSeconds))
        // On the plan, the same stop waits within its window.
        let (_, quote) = editor([leg], game)
        #expect(quote.stops[0].waitsOnLimits && quote.authorizationIssue(forFirst: 1) == nil)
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
        var (plan, quote) = editor([leg], game)
        let limits = try #require(quote.stops[0].limits)
        #expect(quote.stops[0].port == mars && limits.floor == expected + 100 && limits.spotProceeds == expected)
        #expect(quote.stops[0].onlySaleFloorFails && limits.issue != nil)
        #expect(throws: CommandRejection.self) { try game.send(.schedule(.route([leg]), ship: game.ship)) }
        #expect(game.approvalRefused(plan))
        try plan.update(at: 0) { $0.minimumSpotProceeds = expected }
        #expect(game.state.itineraryQuote(plan, catalog: game.catalog, planner: planner).authorizationIssue(forFirst: 1) == nil)
        // A hand flight sells nothing on arrival, so the floor never holds it.
        var (short, _) = editor([leg], game)
        try short.update(at: 0) { $0.minimumSpotProceeds = expected + 100 }
        #expect(game.state.handFlightQuote(short, catalog: game.catalog, planner: planner).authorizationIssue(forFirst: 1) == nil)
    }

    @Test func anAdaptiveLegNamesItsBackupProblemBeforeApproval() throws {
        var game = try OrderTestRun()
        #expect(game.state.player.boardedShip?.cargo.isEmpty == false)
        var leg = try game.first(wait: 2)
        leg.response = .adaptive(AlternateLoad(destination: mars, purchase: .init(item: CommodityID(rawValue: "commodity.ore"),
                                                                                    quantity: 20, unitCeiling: 50),
                                               minimumProceeds: 50, minimumNet: 50))
        let before = game.state
        do {
            try game.send(.schedule(.route([leg]), ship: game.ship))
            Issue.record("A backup that needs an empty hold was approved")
        } catch let issue as CommandRejection {
            #expect(issue.message.contains("empty hold"))
        }
        #expect(game.state == before)
    }

    @Test func aPassedWindowOnAnOpenJobIsOnlyReopenedOnPurpose() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 1)
        let offer = try #require(leg.offer)
        let ceiling = leg.purchases[0].unitCeiling
        leg.latestDeparture = leg.departure
        leg.purchases[0].unitCeiling = 1
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure))
        #expect(game.state.orders.revision != nil && game.state.activeJourney == nil)
        try game.send(.advanceTime(to: game.now.addingDays(1)))
        #expect(game.state.board.uniqueOffer(offer.id)?.matches(offer) == true)
        let held = try game.held()
        #expect(held.changes.contains(.init(leg: 0, kind: .departureMoved(from: leg.departure, to: game.now))))
        #expect(held.itinerary.stops[0].offer == offer && held.rebuilt.readyAt == nil)
        // The passed window is never reused: nothing flies until the
        // captain fixes the limit and approves the stop again.
        #expect(game.approvalRefused(held.itinerary))
        var reopened = held.itinerary
        try reopened.update(at: 0) { $0.purchases[0].unitCeiling = ceiling }
        try game.approvePlan(reopened)
        let flight = try #require(game.state.activeJourney)
        #expect(flight.manifest.contract == offer && flight.departedAt == game.now && game.now <= offer.acceptUntil)
    }

    /// Two legs out and back, the second departing a day after landing.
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

        let held = try game.held()
        #expect(held.approved == legs && held.completed == 0 && held.itinerary.stops.count == 2)
        #expect(held.requotes == [StoppedPlan.Requote(stop: 0, key: held.itinerary.stops[0].key, old: offer, new: revised)])
        #expect(held.changes.contains(.init(leg: 0, kind: .termsChanged(from: offer, to: revised))))
        // The old terms stay on the plan until the captain takes the new ones.
        #expect(held.itinerary.stops[0].offer == offer && held.itinerary.stops[1].purchases == legs[1].purchases)
        #expect(game.approvalRefused(held.itinerary))

        // Without a fresh approval nothing runs, even past the departure.
        var idle = game
        let wallet = idle.state.player.credits, hold = idle.state.player.boardedShip?.cargo
        try idle.send(.advanceTime(to: legs[0].departure.addingDays(1)))
        #expect(idle.state.player.credits == wallet && idle.state.player.boardedShip?.cargo == hold)
        #expect(idle.state.activeJourney == nil && idle.state.orders.active == nil)
        #expect(idle.state.orders.revision == stopped)

        // Taking the new terms, and ending the route after that job, are
        // the captain's explicit edits.
        var shorter = held.itinerary
        try shorter.update(at: 0) { $0.offer = revised }
        _ = try shorter.remove(at: 1)
        try game.approvePlan(shorter)
        let done = try game.sleep(4 * day).state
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
        let (_, quote) = editor([leg], game)
        #expect(quote.stops[0].waitsOnLimits && quote.authorizationIssue(forFirst: 1) == nil)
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
        let held = try game.held()
        #expect(held.quote.stops[0].issue != nil && held.blockedStop == 0)
        #expect(held.requotes.first?.old == offer && held.requotes.first?.new?.id != offer.id)
        #expect(game.approvalRefused(held.itinerary))
        // Releasing the job is explicit and listed; the stop is then quoted
        // again on today's terms. Nothing was spent meanwhile.
        var released = held.itinerary
        try released.update(at: 0) { $0.offer = nil }
        let again = game.state.itineraryQuote(released, catalog: game.catalog, planner: planner)
        #expect(again.stops[0].issue == nil && game.state.player.credits == wallet)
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
        let (last, onTime) = editor([leg], game)
        #expect(onTime.stops[0].leg?.departure == cutoff && onTime.stops[0].leg?.offer == offer)
        #expect(onTime.authorizationIssue(forFirst: 1) == nil && !game.approvalRefused(last))

        try game.send(.advanceTime(to: GameTime(elapsedSeconds: cutoff.elapsedSeconds + 1)))
        let (plan, late) = editor([leg], game)
        #expect(late.stops[0].issue != nil && game.approvalRefused(plan))
        var released = plan
        try released.update(at: 0) { $0.offer = nil }
        #expect(game.state.itineraryQuote(released, catalog: game.catalog, planner: planner).stops[0].issue == nil)
    }

    @Test func aPostingPastItsSigningCutoffIsNeverSignedFromAnOldApproval() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        let offer = try #require(leg.offer)
        try game.send(.advanceTime(to: GameTime(elapsedSeconds: offer.acceptUntil.elapsedSeconds + 1)))
        let (plan, late) = editor([leg], game)
        #expect(late.stops[0].issue != nil && game.approvalRefused(plan))
        // The old posting is never signed. A re-posting of the lane is a
        // separate job with its own terms, never swapped in unasked.
        let requote = try #require(game.state.requotes(plan, quote: late).first)
        #expect(requote.old == offer && requote.new?.id != offer.id && plan.stops[0].offer == offer)
    }

    @Test func aWaitTheEditorPromisesIsTheWaitTheSimulatorRuns() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        let cash = game.state.player.credits
        leg.purchases[0].unitCeiling = 16
        leg.response = .flexible(days: 2)
        let (_, quote) = editor([leg], game)
        #expect(quote.stops[0].waitsOnLimits && quote.authorizationIssue(forFirst: 1) == nil)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(game.state.orders.latest?.kind == .waiting && game.state.player.credits == cash)
        let note = try #require(game.state.orders.latest?.message)
        #expect(note.contains("up to 2 days") && !note.contains("1 days") && note.contains("Nothing is bought"), "\(note)")

        // Terms clear during the wait: the leg departs on the next check.
        var cheaper = game
        cheaper.catalog.stations[ceres]?.marketRules[water]?.basePrice = 1
        try cheaper.send(.advanceTime(to: leg.departure.addingDays(1)))
        let flight = try #require(cheaper.state.activeJourney)
        #expect(flight.departedAt == leg.departure.addingDays(1) && flight.manifest.contract == leg.offer)
        #expect(cash - cheaper.state.player.credits <= leg.maximumSpend)

        // They never clear: it stops exactly when the editor said, unspent.
        try game.send(.advanceTime(to: leg.departure.addingDays(3)))
        let stop = try #require(game.state.orders.entries.first { $0.kind == .stopped })
        #expect(stop.date == leg.departure.addingDays(2))
        #expect(game.state.orders.entries.contains { $0.kind == .waiting })
        #expect(game.state.player.credits == cash && game.state.activeJourney == nil)
    }

    @Test func goodsAlreadyAboardAreOnlyCutFromAPurchaseByTheCaptain() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        let offer = try #require(leg.offer)
        #expect(leg.purchases == [PurchaseLimit(item: water, quantity: 8, unitCeiling: 17)])
        // Water from an interrupted sale is still aboard.
        try game.send(.buy(commodity: water, quantity: 3, station: ceres, ship: game.ship))
        #expect(game.state.player.boardedShip?.cargo[water] == 5)
        var (plan, quote) = editor([leg], game)
        // The plan keeps the approved purchase as it was; it is never cut unasked.
        #expect(plan.stops[0].purchases == leg.purchases && quote.stops[0].leg?.purchases == leg.purchases)
        try plan.update(at: 0) { $0.purchases[0].quantity = offer.quantity - 5 }
        let cash = game.state.player.credits
        try game.approvePlan(plan)
        let flight = try #require(game.state.activeJourney)
        #expect(flight.manifest.contract == offer)
        #expect(game.state.player.boardedShip?.cargo[water] == offer.quantity)
        #expect(cash - game.state.player.credits <= leg.maximumSpend)
    }

    @Test func editsOnTheSavedPlanSurviveAStateChangeAndAreCheckedAgain() throws {
        var game = try OrderTestRun()
        let legs = try twoLegs(game, wait: 0)
        var short = legs
        let landing = try game.projected(legs[0]).arrival
        short[1].maximumSpend = try planner.project(legs[1], from: landing, catalog: game.catalog).spend - 10
        try game.send(.schedule(.route(short), ship: game.ship))
        game.state = try game.sleep().state
        #expect(game.state.player.currentStation == mars && game.state.orders.revision?.index == 1)
        let held = try game.held()
        #expect(!held.planMatches && held.itinerary == held.rebuilt && held.planRevision == nil, "Orders scheduled with no saved plan")
        // The captain puts the held route on the plan and raises the cap.
        var edited = held.rebuilt
        let needed = try #require(held.quote.stops[0].limits?.spend)
        try edited.update(at: 0) { $0.maximumSpend = needed }
        try game.send(.editVoyagePlan(edited, ship: game.ship, revision: held.planRevision ?? 0))

        // Time passes with the review open. The raised cap stays on the
        // saved plan, and it is listed against the approval.
        try game.send(.advanceTime(to: game.now.addingDays(1)))
        let again = try game.held()
        #expect(again.planMatches && again.itinerary.stops[0].maximumSpend == needed)
        #expect(again.approved == [short[1]] && again.changes.contains(.init(leg: 0, kind: .capChanged(from: short[1].maximumSpend, to: needed))))
        var final = again.itinerary
        if let spend = again.quote.stops[0].limits?.spend, spend > needed { try final.update(at: 0) { $0.maximumSpend = spend } }
        try game.approvePlan(final)
        let home = try game.sleep().state
        #expect(home.player.currentStation == ceres && home.orders.latest?.kind == .arrived)
        #expect(home.ledger.completedJobs == 1)
    }

    @Test func aPlanQuoteNeverReusesAnotherStateOrCatalog() throws {
        let game = try OrderTestRun()
        let leg = try game.first()
        let (plan, quote) = editor([leg], game)
        #expect(quote.authorizationIssue(forFirst: 1) == nil)
        // Same clock, wallet and hold, but the posting is gone.
        var withdrawn = game
        withdrawn.state.board.offers.removeAll { $0.id == leg.offer?.id }
        #expect(withdrawn.state.itineraryQuote(plan, catalog: game.catalog, planner: planner).stops[0].issue != nil)
        // A content update moves the price without touching the state.
        var dearer = game.catalog
        dearer.stations[ceres]?.marketRules[water]?.basePrice += 10
        let requoted = game.state.itineraryQuote(plan, catalog: dearer, planner: planner)
        #expect(requoted.stops[0].limits?.spend != quote.stops[0].limits?.spend)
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
        // Those goods may have been aboard when the captain approved the
        // purchase, so the plan keeps the volume as approved.
        let (plan, quote) = editor([leg], game)
        let quoted = try #require(quote.stops[0].leg)
        #expect(plan.stops[0].purchases == leg.purchases && quoted.purchases[0].quantity == volume)
        let changes = GameTransferPlanner.differences([leg], [quoted], projections: [quote.stops[0].projection],
                                                      holds: [game.state.player.boardedShip?.cargo])
        #expect(!changes.contains { if case .purchaseChanged = $0.kind { true } else { false } })
    }

    /// A job on a later stop is read against the board projected where and
    /// when that stop departs. Changed terms are shown as a re-quote, never
    /// as withdrawn while the job is still posted; only the captain's edit
    /// takes them, and a job that is really gone is released by hand.
    @Test func aLaterJobIsRequotedFromTheProjectedBoardAndCanBeReleasedWhenWithdrawn() throws {
        var game = try OrderTestRun()
        var first = try game.first(wait: 1)
        let landing = try game.projected(first).arrival
        let desk = FreightDesk(state: landing, catalog: game.catalog, planner: planner, windows: false, profiles: [.economy])
        let job = try #require(desk.jobs.first { job in
            job.best?.affordable == true && job.best?.waitSeconds == 0 &&
                game.catalog.freightLanes.contains { $0.id == job.offer.lane.id }
        })
        let later = ScheduledLeg(plan: try #require(job.best))
        let old = try #require(later.offer)
        let ceiling = first.purchases[0].unitCeiling
        first.purchases[0].unitCeiling = 1
        // Held at Ceres before the first leg leaves, the later job unflown.
        try game.send(.schedule(.route([first, later]), ship: game.ship))
        try game.send(.advanceTime(to: first.departure))
        #expect(game.state.orders.revision?.index == 0 && game.state.activeJourney == nil)
        #expect(try game.held().requotes.isEmpty, "Unchanged terms are not re-quoted")

        var patched = game.catalog
        let lane = try #require(patched.freightLanes.firstIndex { $0.id == old.lane.id })
        let was = patched.freightLanes[lane].payment
        patched.freightLanes[lane].payment += 30
        let revised = try game.held(catalog: patched)
        let terms = try #require(revised.requotes.first { $0.stop == 1 })
        let new = try #require(terms.new, "Still posted at Mars: revised, never withdrawn")
        #expect(terms.old == old && new.lane.id == old.lane.id)
        // The same posting and market on the new raw base: the 30 cr catalog
        // rise less the busy-route share of it, truncated (+28, not +30).
        let pay = expectRepost(old, new, catalogWas: was, catalogIs: was + 30)
        let amounts: [Int] = [pay.old.base, pay.old.total, pay.new.base, pay.new.total]
        #expect(amounts == [2_600, 2_392, 2_630, 2_420], "\(pay)")
        let projected = revised.quote.stops[0].postedOnArrival.first(where: { $0.id == old.id })
        #expect(projected == new, "Read from the projected Mars board")
        #expect(revised.changes.contains(.init(leg: 1, kind: .termsChanged(from: old, to: new))))
        #expect(!revised.changes.contains(.init(leg: 1, kind: .jobWithdrawn(old.lane.name))))
        // The plan still carries the approved terms until the captain takes the new ones.
        #expect(revised.itinerary.stops[1].offer == old && revised.itinerary.stops[0] == revised.rebuilt.stops[0])
        var taken = revised.itinerary
        try taken.update(at: 0) { $0.purchases[0].unitCeiling = ceiling }
        try taken.update(at: 1) { $0.offer = new }
        let accepted = game.state.itineraryQuote(taken, catalog: patched, planner: planner)
        #expect(accepted.stops[1].issue == nil && accepted.stops[1].leg?.offer == new)
        #expect(accepted.stops[1].leg.map { $0.latestDeparture <= new.acceptUntil } == true)

        var withdrawn = game.catalog
        withdrawn.freightLanes.removeAll { $0.id == old.lane.id }
        let gone = try game.held(catalog: withdrawn)
        let missing = try #require(gone.requotes.first { $0.stop == 1 })
        #expect(missing.new == nil && gone.changes.contains(.init(leg: 1, kind: .jobWithdrawn(old.lane.name))))
        var released = gone.itinerary
        try released.update(at: 1) { $0.offer = nil }
        #expect(released.stops[0] == gone.itinerary.stops[0] && released.stops[1].purchases == later.purchases)
        try released.update(at: 0) { $0.purchases[0].unitCeiling = ceiling }
        let bare = game.state.itineraryQuote(released, catalog: withdrawn, planner: planner)
        #expect(bare.stops[1].issue == nil, "\(bare.stops.map { $0.issue?.message ?? "-" })")
    }

    @Test func passengersWhoCanNoLongerBoardAreClearedOnlyOnRequest() throws {
        var (game, _) = try fullPipitAtVesta()
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let best = try #require(desk.onward(using: desk.jobs).shortlist().first)
        let cabin = try #require(best.plan.cabin)
        let leg = ScheduledLeg(plan: best.plan)
        try game.send(.advanceTime(to: GameTime(elapsedSeconds: cabin.closesAt.elapsedSeconds + 1)))
        let (plan, quote) = editor([leg], game)
        // Named on its stop; the party stays on the plan until cleared.
        #expect(quote.stops[0].issue != nil && plan.stops[0].cabin == cabin && game.approvalRefused(plan))
        var cleared = plan
        try cleared.update(at: 0) { $0.cabin = nil }
        let requote = game.state.itineraryQuote(cleared, catalog: game.catalog, planner: planner)
        let changes = GameTransferPlanner.differences([leg], [try #require(requote.stops[0].leg)],
                                                      projections: [requote.stops[0].projection], holds: [nil])
        #expect(changes.contains(.init(leg: 0, kind: .cabinChanged)))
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
/// ship and berth it stopped at. The lists are the ones `StoppedPlan` shows.
struct RecoveryDiffTests {
    private func kinds(_ approved: [ScheduledLeg], _ legs: [ScheduledLeg],
                       holds: [[CommodityID: Int]?]? = nil) -> [RouteChange.Kind] {
        GameTransferPlanner.differences(approved, legs, projections: legs.map { _ in nil },
                                        holds: holds ?? legs.map { _ in nil }).map(\.kind)
    }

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
        let listed = kinds([leg], [edited])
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
            #expect(kinds([leg], [other]).contains(.responseChanged(from: leg.response, to: response)))
        }

        // The plan is requoted for each edit: a cap below the spend is
        // named on its stop with the edited value, and undoing it clears it.
        let spend = try game.projected(leg).spend
        var (plan, _) = editor([leg], game)
        try plan.update(at: 0) { $0.maximumSpend = spend - 1 }
        let capped = game.state.itineraryQuote(plan, catalog: game.catalog, planner: planner)
        #expect(capped.stops[0].limits?.issue != nil && capped.stops[0].limits?.maximumSpend == spend - 1)
        try plan.update(at: 0) { $0.maximumSpend = leg.maximumSpend }
        let undone = game.state.itineraryQuote(plan, catalog: game.catalog, planner: planner)
        #expect(undone.authorizationIssue(forFirst: 1) == nil)
        #expect(kinds([leg], [try #require(undone.stops[0].leg)]).isEmpty)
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
        let hold = [game.state.player.boardedShip?.cargo]

        // The plan keeps the purchase as approved, goods aboard or not.
        let (plan, _) = editor([leg], game)
        #expect(plan.stops[0].purchases[0].quantity == total)

        var released = leg
        released.offer = nil
        let listed = kinds([leg], [released], holds: hold)
        #expect(listed.contains(.jobReleased(offer.lane.name)))
        // More than the job needs was approved, so part of it was extra
        // trade. Which part is unknown: it is shown, never cut for the captain.
        #expect(listed.contains(.purchaseKept(water, quantity: total, jobUnits: 0)))

        // The captain's own edit is listed, and the remaining purchase is
        // still named without offering another cut.
        var trimmed = released
        trimmed.purchases[0].quantity = 5
        let after = kinds([leg], [trimmed], holds: hold)
        #expect(after.contains(.purchaseChanged(water, from: total, to: 5)))
        #expect(after.contains(.purchaseKept(water, quantity: 5, jobUnits: 0)))
        #expect(trimmed.purchases[0].unitCeiling == leg.purchases[0].unitCeiling)
    }

    @Test func aRepairedJobPurchaseIsNotCutTwiceAfterTheJobIsReleased() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        try game.send(.buy(commodity: water, quantity: 3, station: ceres, ship: game.ship))
        // The captain carried the goods aboard and bought only the rest.
        var carried = leg
        carried.purchases[0].quantity = 5
        carried.offer = nil
        // Still named, but the already repaired quantity is left to the captain.
        let listed = kinds([leg], [carried], holds: [game.state.player.boardedShip?.cargo])
        #expect(listed.contains(.purchaseKept(water, quantity: 5, jobUnits: 0)))
        #expect(listed.contains(.purchaseChanged(water, from: 8, to: 5)))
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
        let (plan, quote) = editor([stale], game)
        let gone = game.state.requotes(plan, quote: quote)
        #expect(gone == [StoppedPlan.Requote(stop: 0, key: plan.stops[0].key, old: other, new: nil)])
        #expect(quote.stops[0].issue != nil && plan.stops[0].offer == other && game.approvalRefused(plan))
        // A payout change on the same cargo is re-quoted, never applied unasked.
        lane = posted.lane
        lane.payment -= 20
        let cheaper = try #require(FreightOffer(lane: lane, time: posted.postedAt))
        stale.offer = cheaper
        let (again, terms) = editor([stale], game)
        #expect(game.state.requotes(again, quote: terms).map(\.new) == [posted] && again.stops[0].offer == cheaper)
    }

    @Test func aHeldRouteOnlyResumesOnTheShipAndBerthWhereItStopped() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        leg.purchases[0].unitCeiling = 5
        leg.response = .flexible(days: 1)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure.addingDays(2)))
        #expect(game.state.orders.revision != nil && game.state.orders.latest?.kind == .stopped)
        #expect(game.state.stoppedPlan(catalog: game.catalog, planner: planner) != nil)

        var swapped = game.state
        let spare = ShipID(rawValue: "ship.spare")
        let model = try #require(swapped.player.boardedShip?.hull)
        let hull = try #require(game.catalog.hulls[model])
        swapped.player.ownedShips[spare] = hull.stockShip(id: spare, serial: 2)
        swapped.player.activeShip = spare
        #expect(swapped.player.boardedShip?.id == spare)
        #expect(swapped.stoppedPlan(catalog: game.catalog, planner: planner) == nil)

        var moved = game.state
        moved.player.currentStation = mars
        #expect(moved.stoppedPlan(catalog: game.catalog, planner: planner) == nil)
    }

    @Test func aBookingOnALaterLegIsCheckedAtThatLegsDeparture() throws {
        let (game, rafi) = try fullPipitAtVesta()
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let mira = try #require(desk.onward(using: desk.jobs).shortlist().first { $0.work == .cabin })
        let out = ScheduledLeg(plan: mira.plan)
        let landing = try planner.project(out, from: game.state, catalog: game.catalog).arrival
        // Rafi's Ceres reservation closed well before this route returns there.
        #expect(rafi.closesAt < landing.currentTime)
        var back = ScheduledLeg(origin: ceres, destination: vesta, burn: .economy, departure: landing.currentTime,
                                latestDeparture: landing.currentTime, maximumSpend: 2_000, fuelReserve: 1)
        back.cabin = rafi
        // The booking is named on the later stop, at that stop's departure.
        let (plan, quote) = editor([out, back], game)
        #expect(quote.stops[0].issue == nil && quote.stops[1].issue != nil && game.approvalRefused(plan))
        var cleared = plan
        try cleared.update(at: 1) { $0.cabin = nil }
        let requote = game.state.itineraryQuote(cleared, catalog: game.catalog, planner: planner)
        #expect(requote.stops[1].issue == nil && cleared.stops[0] == plan.stops[0])
        let legs = requote.stops.compactMap(\.leg)
        #expect(kinds([out, back], legs).contains(.cabinChanged))
    }
}
