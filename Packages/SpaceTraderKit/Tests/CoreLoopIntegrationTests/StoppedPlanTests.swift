import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let water = CommodityID(rawValue: "commodity.water")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let coolant = FreightLaneID(rawValue: "quiet.coolant")

/// Seed 31, the young captain's Pipit at Ceres on day 12 with one
/// machinery and two water aboard.
private extension OrderTestRun {
    static func world31() throws -> OrderTestRun {
        let game = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
        #expect(game.state.player.currentStation == ceres && game.boarded.cargo[machinery] == 1)
        return game
    }

    var boarded: ShipState { state.player.ownedShips[ship]! }
    var revision: Int { state.voyagePlan(for: ship)?.revision ?? 0 }

    func job(_ lane: FreightLaneID) throws -> FreightOffer {
        try #require(state.board.offers.first { $0.lane.id == lane && $0.commission == nil && $0.eventID == nil })
    }

    func party(to port: StationID) throws -> CabinReservation {
        let desk = PassengerDesk(state: state, catalog: catalog, planner: planner)
        return try #require(desk.departures.first { $0.offer.id == port }?.now?.cabin)
    }

    func waterLimit(_ quantity: Int) throws -> PurchaseLimit {
        let port = try #require(state.player.currentStation)
        let ask = try #require(state.pricing(at: port, for: water, catalog: catalog).ask)
        return PurchaseLimit(item: water, quantity: quantity, unitCeiling: ask * 2)
    }

    func quote(_ plan: VoyageItinerary) -> ItineraryQuote { state.itineraryQuote(plan, catalog: catalog, planner: planner) }
    func stopped() -> StoppedPlan? { state.stoppedPlan(catalog: catalog, planner: planner) }

    mutating func save(_ plan: VoyageItinerary?) throws {
        try send(.editVoyagePlan(plan, ship: ship, revision: revision))
    }

    mutating func land() throws {
        let flight = try #require(state.activeJourney)
        try send(.advanceTime(to: flight.arrivesAt))
    }

    func reloaded() throws -> GameState {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        return try copy.state.restored(in: catalog)
    }

    /// Ceres → Vesta on Express: the Quiet coolant water job and a Vesta
    /// party, four water bought for it, the machinery spare, and an
    /// authorized sale of the spare at Vesta for at least `floor`.
    func vestaPlan(floor: Int?, response: RouteResponse?) throws -> VoyageItinerary {
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta, burn: .express)
        let job = try job(coolant), party = try party(to: vesta), buy = try waterLimit(4)
        try plan.update(at: 0) {
            $0.offer = job
            $0.cabin = party
            $0.purchases = [buy]
            $0.minimumSpotProceeds = floor
            $0.response = response
        }
        return plan
    }
}

/// Recovery works on the one saved plan: the held legs are its stops, with
/// their own numbers and limits, and only a fresh approval of the reviewed
/// terms runs them again.
struct StoppedPlanTests {
    /// The beta 22 report: the Vesta job and a party on Express with the
    /// machinery kept as spare, "sell spare on arrival for at least 250 cr,
    /// retry for 1 day", against a 178 cr warehouse bid. Only the sale falls
    /// short. Flown by hand nothing is sold, so the leg flies and the
    /// machinery stays aboard; as orders the retry is bounded and stops at
    /// Ceres with nothing bought, signed or sold.
    @Test func aSaleFloorAloneNeverStopsAHandFlightAndARetryStopsCleanlyForRepair() throws {
        var game = try OrderTestRun.world31()
        let open = game.quote(try game.vestaPlan(floor: 0, response: .flexible(days: 1)))
        let bid = try #require(open.stops.first?.limits?.spotProceeds)
        #expect(open.issue == nil && bid > 0 && bid < 250, "Warehouse bid \(bid) cr")
        let plan = try game.vestaPlan(floor: 250, response: .flexible(days: 1))
        let quote = game.quote(plan)
        let stop = try #require(quote.stops.first)
        let limits = try #require(stop.limits)
        #expect(limits.onlyFloorFails && limits.floorShortfall == 250 - bid && limits.overspend == 0)
        #expect(stop.waitsOnLimits && stop.issue == nil && stop.onlySaleFloorFails)
        try game.save(plan)

        // By hand: no automatic sale, so the floor never holds the flight.
        let manual = game.state.handFlightQuote(plan, catalog: game.catalog, planner: planner)
        #expect(manual.stops.first?.limits?.issue == nil && manual.authorizationIssue(forFirst: 1) == nil)
        var hand = game
        let cash = hand.state.player.credits
        try hand.send(.flyVoyagePlan(ship: hand.ship, revision: hand.revision))
        try hand.land()
        let receipt = try #require(hand.state.ledger.latest)
        #expect(receipt.contractPayment > 0 && receipt.passengerFare > 0, "Freight and fares are paid on landing")
        #expect(!receipt.sales.contains { $0.kind == .spot }, "Nothing is sold on a hand flight")
        #expect(hand.boarded.cargo[machinery] == 1, "The machinery stays aboard for the captain")
        #expect(hand.state.ledger.completedJobs == game.state.ledger.completedJobs + 1)
        #expect(hand.state.player.credits > cash - (manual.stops.first?.limits?.spend ?? 0), "Paid once, nothing sold")

        // As orders: the explicit, bounded retry is authorized.
        let before = game.state
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        let run = try #require(game.state.orders.active)
        #expect(run.retryDeparture != nil && game.state.activeJourney == nil, "The departure waits for bids")
        #expect(game.state.orders.entries.contains { $0.kind == .waiting && $0.message.contains("250") })
        let leg = try #require(quote.stops.first?.leg)
        let end = min(leg.latestDeparture, leg.departure.addingDays(1))
        try game.send(.advanceTime(to: end.addingDays(1)))
        #expect(game.state.orders.active == nil && game.state.orders.latest?.kind == .stopped)
        // Nothing was bought, signed, boarded or sold, and nothing charged.
        #expect(game.state.player.credits == before.player.credits)
        #expect(game.boarded.cargo == before.player.ownedShips[game.ship]?.cargo)
        #expect(game.state.consignments.isEmpty && game.state.activeJourney == nil)
        #expect(game.state.ledger.completedJobs == before.ledger.completedJobs)

        // The stop is shown on the plan's own first stop, with the reason.
        let held = try #require(game.stopped())
        #expect(held.stoppedStop == 0 && held.completed == 0 && held.total == 1 && held.planMatches)
        #expect(held.approved.count == 1 && held.approved[0].offer?.id == plan.stops[0].offer?.id)
        #expect(held.itinerary.stops.map(\.key) == game.state.voyagePlan(for: game.ship)?.itinerary.stops.map(\.key))
        #expect(held.reason.contains("250") && held.landed == nil && !held.heldAtBerth)
        #expect(held.walkAway == nil, "Work is still on the plan")
        #expect(held.changes.contains { if case .departureMoved = $0.kind { $0.leg == 0 } else { false } })
        // The held route has no authority: time passing runs nothing.
        try game.send(.advanceTime(to: game.now.addingDays(1)))
        #expect(game.state.orders.active == nil && game.state.activeJourney == nil)
        #expect(game.state.player.credits == before.player.credits)
        // Offline relaunch: the same held route, reason and plan.
        let restored = try game.reloaded()
        #expect(restored == game.state)
        let again = try #require(restored.stoppedPlan(catalog: game.catalog, planner: planner))
        #expect(again.reason == held.reason && again.approved == held.approved && again.planMatches)

        // A stale window's edit is refused and changes nothing.
        let stale = game.revision
        var repaired = try #require(game.state.voyagePlan(for: game.ship)?.itinerary)
        try repaired.update(at: 0) { $0.minimumSpotProceeds = nil }
        try game.save(repaired)
        game.reject(.editVoyagePlan(plan, ship: game.ship, revision: stale))
        #expect(game.state.voyagePlan(for: game.ship)?.itinerary == repaired)
        // Repair keeps the machinery; any lapsed booking is the captain's to
        // remove explicitly, never dropped by the review.
        if let issue = game.quote(repaired).stops.first?.issue {
            #expect(issue.reason == .offerUnavailable || issue.reason == .deadlineMissed, "\(issue.message)")
            try repaired.update(at: 0) { $0.cabin = nil }
            if game.quote(repaired).stops.first?.issue != nil { try repaired.update(at: 0) { $0.offer = nil; $0.purchases = [] } }
            try game.save(repaired)
        }
        #expect(game.quote(repaired).issue == nil)
        // Fresh authorization of the reviewed terms, which clears the hold.
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        #expect(game.state.orders.revision == nil)
        try game.send(.advanceTime(to: game.now.addingDays(400)))
        #expect(game.state.player.currentStation == vesta && game.boarded.cargo[machinery] == 1)
        #expect(!(game.state.ledger.latest?.sales.contains { $0.kind == .spot } ?? true))
    }

    /// The same floor with no retry is a strict order: approval is refused
    /// on its stop before anything runs. A hand flight still flies it.
    @Test func aStrictSaleFloorBlocksOrdersButNotAHandFlight() throws {
        var game = try OrderTestRun.world31()
        let plan = try game.vestaPlan(floor: 250, response: nil)
        let stop = try #require(game.quote(plan).stops.first)
        #expect(stop.issue?.message.contains("250 cr floor") == true && stop.onlySaleFloorFails && !stop.waitsOnLimits)
        try game.save(plan)
        let before = game.state
        game.reject(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        game.reject(.scheduleItinerary(plan, legs: 1, ship: game.ship))
        #expect(game.state == before)
        try game.send(.flyVoyagePlan(ship: game.ship, revision: game.revision))
        try game.land()
        #expect(game.boarded.cargo[machinery] == 1 && game.state.ledger.latest?.contractPayment ?? 0 > 0)
    }

    /// A cap the first leg breaks (664 cr against 639 in the report) blocks
    /// approval and a hand flight on that stop, and still does after a reload.
    @Test func aStrictCapOnTheFirstLegBlocksLaunchAndApprovalAfterReload() throws {
        var game = try OrderTestRun.world31()
        var plan = try game.vestaPlan(floor: nil, response: nil)
        let spend = try #require(game.quote(plan).stops.first?.limits?.spend)
        try plan.update(at: 0) { $0.maximumSpend = spend - 25 }
        let flagged = try #require(game.quote(plan).stops.first?.issue)
        #expect(flagged.message == "Cargo and fuel cost \(spend) cr, over your \(spend - 25) cr cap.")
        try game.save(plan)
        game.state = try game.reloaded()
        let before = game.state
        game.reject(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        game.reject(.flyVoyagePlan(ship: game.ship, revision: game.revision))
        game.reject(.schedule(.route(game.quote(plan).stops.compactMap(\.leg)), ship: game.ship))
        #expect(game.state == before)
        #expect(game.quote(plan).stops.first?.issue == flagged)
    }

    /// A cap on a later leg (773 cr against 763 in the report) is named on
    /// that stop before approval. The legs before it can still be approved.
    @Test func aCapOnALaterLegIsFlaggedOnItsOwnStopBeforeApproval() throws {
        var game = try OrderTestRun.world31()
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        try plan.update(at: 1) { $0.purchases = [PurchaseLimit(item: water, quantity: 3, unitCeiling: 10_000)] }
        let spend = try #require(game.quote(plan).stops.last?.limits?.spend)
        #expect(spend > 10)
        try plan.update(at: 1) { $0.maximumSpend = spend - 10 }
        let quote = game.quote(plan)
        #expect(quote.stops[0].issue == nil)
        #expect(quote.stops[1].issue?.message == "Cargo and fuel cost \(spend) cr, over your \(spend - 10) cr cap.")
        #expect(quote.authorizationIssue(forFirst: 1) == nil && quote.authorizationIssue(forFirst: 2) != nil)
        try game.save(plan)
        game.reject(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
    }

    /// The Mars party and the signed Vesta water, approved to Vesta; the
    /// captain cancels while the first leg flies. The party lands and pays
    /// once, the Vesta signature stays, the machinery stays spare, and the
    /// saved plan still carries the intended Vesta stop to approve again:
    /// nothing resold, re-signed or bought again.
    @Test func cancellingInFlightKeepsTheSignatureAndThePlannedVestaStop() throws {
        var game = try OrderTestRun.world31()
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        let job = try game.job(coolant), party = try game.party(to: mars), buy = try game.waterLimit(4)
        try plan.update(at: 0) { $0.cabin = party; $0.through = [job]; $0.purchases = [buy]; $0.maximumSpend = 1_000 }
        try plan.update(at: 1) { $0.maximumSpend = 1_000 }
        #expect(game.quote(plan).issue == nil)
        try game.save(plan)
        let vestaKey = try #require(game.state.voyagePlan(for: game.ship)?.itinerary.stops.last?.key)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
        let flight = try #require(game.state.activeJourney)
        let signed = try #require(game.state.consignments.first)
        try game.send(.cancelOrders)
        #expect(game.state.orders.active == nil && game.state.activeJourney == flight)
        try game.land()
        let landed = try #require(game.state.ledger.latest)
        #expect(landed.passengerFare > 0 && landed.journey.id == flight.id)
        #expect(game.state.consignments == [signed], "The Vesta signature is unchanged")
        #expect(game.boarded.freeCargo[machinery] == 1 && !landed.sales.contains { $0.kind == .spot })
        // A captain's cancel holds no route; the plan holds the intent.
        #expect(game.state.orders.revision == nil && game.stopped() == nil)
        let rest = try #require(game.state.voyagePlan(for: game.ship)?.itinerary)
        #expect(rest.origin == mars && rest.stops.map(\.key) == [vestaKey] && rest.stops[0].purchases.isEmpty)
        let quote = game.quote(rest)
        #expect(quote.issue == nil && quote.commitments.first?.status == .delivered(stop: 0))
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        try game.send(.advanceTime(to: game.now.addingDays(400)))
        #expect(game.state.outcome(of: signed.id)?.kind == .delivered)
        #expect(game.state.consignmentOutcomes.filter { $0.id == signed.id }.count == 1, "Paid once")
        #expect(game.boarded.cargo[machinery] == 1, "Never resold")
    }

    /// Nell to Mars with the Vesta water signed at Ceres: the active route
    /// shows the pickup at Ceres and the delivery at Vesta on their legs,
    /// queued until the departure signs it, then signed, then paid once.
    @Test func throughFreightIsListedAtItsPickupAndItsDueLeg() throws {
        var game = try OrderTestRun.world31()
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        let job = try game.job(coolant), party = try game.party(to: mars), buy = try game.waterLimit(4)
        try plan.update(at: 0) { $0.cabin = party; $0.through = [job]; $0.purchases = [buy]; $0.maximumSpend = 1_000 }
        try plan.update(at: 1) { $0.maximumSpend = 1_000 }
        let legs = game.quote(plan).legs
        let queued = OrderRun(ship: game.ship, issued: game.now, instruction: .route(legs))
        #expect(game.state.routeWork(queued) == [
            RouteWork(leg: 0, offer: job, pickup: true, state: .queued),
            RouteWork(leg: 1, offer: job, pickup: false, state: .queued),
        ])
        try game.save(plan)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
        let run = try #require(game.state.orders.active)
        #expect(game.state.routeWork(run).map(\.state) == [.signed, .signed])
        try game.send(.advanceTime(to: game.now.addingDays(400)))
        let paid = try #require(game.state.consignmentOutcomes.last { $0.id == Consignment.id(for: job) })
        #expect(paid.kind == .delivered && paid.payment > 0)
        #expect(game.state.routeWork(run).map(\.state) == [.delivered(payment: paid.payment), .delivered(payment: paid.payment)])
        // Once the outcome rolls off the kept record, flown legs read as
        // closed, never as queued work not yet signed.
        game.state.consignmentOutcomes = []
        var flown = run
        try flown.advance()
        #expect(game.state.routeWork(flown).map(\.state) == [.closed, .closed])
    }

    /// A sale that falls short after landing, retried for a day, holds the
    /// later leg at this berth. That stays true after the retry runs out,
    /// after the captain sells the spare by hand, and after a reload.
    @Test func aSaleHeldAfterLandingStaysAtTheBerthAfterItsRetryAndAHandSale() throws {
        var game = try OrderTestRun.world31()
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta)
        try plan.append(ceres)
        let job = try game.job(coolant), buy = try game.waterLimit(4)
        try plan.update(at: 0) { $0.offer = job; $0.purchases = [buy]; $0.minimumSpotProceeds = 0 }
        let bid = try #require(game.quote(plan).stops.first?.limits?.spotProceeds)
        try plan.update(at: 0) { $0.minimumSpotProceeds = bid; $0.response = .flexible(days: 1) }
        try #require(game.quote(plan).issue == nil)
        try game.save(plan)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
        let flight = try #require(game.state.activeJourney)
        let catalog = game.catalog
        game.catalog.stations[vesta]?.marketRules[machinery]?.basePrice = 1
        try game.land()
        #expect(game.state.orders.active?.retrySale != nil, "The sale retries for a day")
        try game.send(.advanceTime(to: game.now.addingDays(2)))
        game.catalog = catalog
        #expect(game.state.orders.active == nil && game.state.orders.revision?.heldAfterLanding == flight.id)
        let held = try #require(game.stopped())
        #expect(held.heldAtBerth && held.stoppedStop == nil && held.landed?.journey.id == flight.id && held.spare[machinery] == 1)
        #expect(game.state.ledger.completedJobs == 1, "The job was paid once, on landing")
        try game.send(.sell(commodity: machinery, quantity: 1, station: vesta, ship: game.ship))
        let after = try #require(game.stopped())
        #expect(after.heldAtBerth && after.spare.isEmpty && after.itinerary.ports == [vesta, ceres])
        #expect(try game.reloaded().orders.revision?.heldAfterLanding == flight.id)
    }

    /// The QA report: Ceres → Mars (sign the Vesta coolant) → Vesta →
    /// Ceres with a return job signed at Vesta, approved as three legs. The
    /// return job's posted terms change while the first leg flies. Landing
    /// at Mars, the recheck before leg 2 stops the orders and names leg 3,
    /// where the job is. The held review points at that stop and keeps the
    /// job, the signed coolant and every later stop; the captain replaces
    /// the stale terms in place and approves again.
    @Test func aLaterLegsChangedJobIsLocatedOnItsOwnStopAndRepairedInPlace() throws {
        var game = try OrderTestRun.world31()
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        try plan.append(ceres)
        let water4 = try game.waterLimit(4)
        try plan.update(at: 0) { $0.through = [try! game.job(coolant)]; $0.purchases = [water4]; $0.maximumSpend = 1_000 }
        let room = game.boarded.cargoCapacity - 1
        let board = game.quote(plan).stops[1].postedOnArrival
        let later = try #require(board.first { job in
            job.destination == ceres && job.eventID == nil && job.commission == nil && job.lane.passenger == nil
                && job.lane.requiredHull == nil && game.catalog.construction(for: job.lane) == nil && job.quantity <= room
                && game.catalog.stations[vesta]?.marketRules[job.commodity] != nil
        }, "A return job posted at Vesta: \(board.map(\.lane.name))")
        try plan.update(at: 2) {
            $0.through = [later]
            $0.purchases = [PurchaseLimit(item: later.commodity, quantity: later.quantity, unitCeiling: 100_000)]
        }
        try #require(game.quote(plan).issue == nil, "\(String(describing: game.quote(plan).issue))")
        try game.save(plan)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 3, revision: game.revision))
        let signed = try #require(game.state.consignments.first)
        // In flight, the return job's posted terms change.
        let lane = try #require(game.catalog.freightLanes.firstIndex { $0.id == later.lane.id })
        let was = game.catalog.freightLanes[lane].payment
        game.catalog.freightLanes[lane].payment += 7
        try game.land()
        #expect(game.state.orders.active == nil && game.state.orders.latest?.kind == .stopped)
        let message = try #require(game.state.orders.latest?.message)
        // Where the captain stopped, then the affected stop by its ports, as
        // the plan editor names it: never two leg numbers side by side.
        #expect(message.hasPrefix("Leg 2/3 held at ") && message.contains("Later stop ") && message.contains(" → ")
                    && message.contains(later.lane.name) && !message.contains("Leg 3/3"), "\(message)")
        #expect(game.state.orders.revision?.heldAfterLanding == nil, "A departure stop is not a sale at the berth")
        #expect(game.state.consignments == [signed], "The Vesta signature is kept")
        let held = try #require(game.stopped())
        #expect(held.planMatches && held.completed == 1 && held.blockedStop == 1 && held.stoppedStop == 1)
        #expect(held.itinerary.stops.count == 2 && held.itinerary.stops[1].through == [later], "Never dropped or rebound")
        #expect(held.quote.stops[1].issue?.reason == .offerUnavailable)
        // Repair in place: the live posting, shown as changed terms on its
        // own stop (never as withdrawn), and chosen explicitly.
        let live = try #require(held.quote.stops[0].postedOnArrival.first { $0.id == later.id })
        // The plan's own water delivery at Vesta leaves this buyer's route
        // 8% busier, so both postings carry the same market share of their
        // own base. Here truncation happens to keep the change at +7.
        let pay = expectRepost(later, live, catalogWas: was, catalogIs: was + 7)
        let amounts: [Int] = [pay.old.base, pay.old.total, pay.new.base, pay.new.total]
        #expect(amounts == [1_430, 1_316, 1_437, 1_323], "\(pay)")
        #expect(live.lane.payment == later.lane.payment + 7)
        #expect(held.requotes == [StoppedPlan.Requote(stop: 1, key: held.itinerary.stops[1].key, old: later, new: live)])
        #expect(held.changes.contains(RouteChange(leg: 1, kind: .termsChanged(from: later, to: live))))
        #expect(held.reason == game.state.orders.revision?.stopReason)
        // The reason and the time it stopped outlive the 48-entry log.
        let stoppedAt = try #require(game.state.orders.revision?.stoppedAt)
        var rolled = game
        rolled.state.orders.record(.price, at: rolled.state.currentTime.addingDays(1), "Later news.")
        for minute in 0..<CaptainOrders.historyLimit {
            rolled.state.orders.record(.price, at: rolled.state.currentTime.addingDays(1), "Price \(minute).")
        }
        #expect(!rolled.state.orders.entries.contains { $0.kind == .stopped })
        let late = try #require(rolled.stopped())
        #expect(late.reason == held.reason && late.stoppedAt == stoppedAt && held.stoppedAt == stoppedAt)
        // A taken requote can't be taken again from an older review.
        let taken = try held.takingNewTerms(held.requotes[0])
        #expect(throws: CommandRejection.self) { try StoppedPlan.taking(held.requotes[0], in: taken) }
        var repaired = held.itinerary
        try repaired.update(at: 1) { $0.through = [live] }
        try game.save(repaired)
        #expect(game.quote(repaired).issue == nil)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
        #expect(game.state.orders.revision == nil && game.state.orders.active != nil)
    }

    /// QA, Mars day 39: Quiet coolant signed through to Vesta, then a Vesta
    /// return job and a party to Ceres. The return job's posted pay changes
    /// in flight. The held card names it as re-posted terms on its own stop,
    /// keeps the party, the signed freight and the open caps (never shown
    /// as a wallet-sized "cap change"), and only the captain's edit takes
    /// the new terms before a fresh approval.
    @Test func aChangedLaterJobKeepsItsPartyAndSignedFreightAndNamesOnlyRealTerms() throws {
        var game = try OrderTestRun.world31()
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        try plan.append(ceres)
        let water4 = try game.waterLimit(4)
        try plan.update(at: 0) { $0.through = [try! game.job(coolant)]; $0.purchases = [water4] }
        let room = game.boarded.cargoCapacity - 1
        let landing = try #require(game.quote(plan).stops[1].projection?.arrival)
        let later = try #require(landing.board.offers.first { job in
            job.destination == ceres && job.eventID == nil && job.commission == nil && job.lane.passenger == nil
                && job.lane.requiredHull == nil && game.catalog.construction(for: job.lane) == nil && job.quantity <= room
                && game.catalog.stations[vesta]?.marketRules[job.commodity] != nil
        })
        let desk = PassengerDesk(state: landing, catalog: game.catalog, planner: planner)
        let party = try #require(desk.departures.first { $0.offer.id == ceres }?.now?.cabin, "A party at Vesta for Ceres")
        try plan.update(at: 2) {
            $0.through = [later]
            $0.cabin = party
            $0.purchases = [PurchaseLimit(item: later.commodity, quantity: later.quantity, unitCeiling: 100_000)]
        }
        #expect(plan.stops.allSatisfy { $0.maximumSpend == nil }, "Every cap follows the quote")
        try #require(game.quote(plan).issue == nil, "\(String(describing: game.quote(plan).issue))")
        try game.save(plan)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 3, revision: game.revision))
        let signed = try #require(game.state.consignments.first)
        let lane = try #require(game.catalog.freightLanes.firstIndex { $0.id == later.lane.id })
        let was = game.catalog.freightLanes[lane].payment
        game.catalog.freightLanes[lane].payment -= 114
        try game.land()
        #expect(game.state.orders.latest?.kind == .stopped && game.state.player.currentStation == mars)
        let held = try #require(game.stopped())
        #expect(held.planMatches && held.blockedStop == 1)
        let requote = try #require(held.requotes.first)
        let live = try #require(requote.new, "Still posted at Vesta: re-quoted, never withdrawn")
        #expect(held.requotes.count == 1 && requote.stop == 1 && requote.old == later && requote.id == "\(requote.key):\(later.id)")
        #expect(!held.requotes.contains { $0.old.id == signed.offer.id }, "Signed freight is never requoted")
        #expect(live.lane.id == later.lane.id)
        // Same lane, posting and market (8% off after the plan's own water
        // at Vesta). The raw base drops 114 and the market share of it
        // drops too, truncated: 1,316 → 1,211, not 1,202.
        let pay = expectRepost(later, live, catalogWas: was, catalogIs: was - 114)
        let amounts: [Int] = [pay.old.base, pay.old.total, pay.new.base, pay.new.total]
        #expect(amounts == [1_430, 1_316, 1_316, 1_211], "\(pay)")
        let projected = held.quote.stops[0].postedOnArrival.first(where: { $0.id == later.id })
        #expect(projected == live, "Read from the projected Vesta board")
        // No placeholder caps: an unpriced stop that follows the quote has
        // no cap to change; nothing paid is described for a departure stop.
        #expect(!held.changes.contains { if case .capChanged = $0.kind { true } else { false } }, "\(held.changes)")
        #expect(held.landed?.deliveryPayment ?? 0 == 0)
        #expect(held.itinerary.stops[1].cabin == party && held.itinerary.stops[1].through == [later])
        #expect(held.owed.map(\.id) == [signed.id])
        // Taking the new terms is one explicit edit; the party, the signed
        // water and every other stop stay as they were.
        let repaired = try held.takingNewTerms(requote)
        #expect(repaired.stops[1].through == [live])
        #expect(repaired.stops[0] == held.itinerary.stops[0] && repaired.stops[1].cabin == party)
        try game.save(repaired)
        #expect(game.quote(repaired).issue == nil)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
        #expect(game.state.orders.revision == nil && game.state.consignments == [signed])
    }

    /// A held stop carrying a direct charter and through freight, both
    /// re-posted: each is its own row and is taken on its own. The other
    /// job, the stop's party slot, purchases and sale stay, and a row
    /// whose posting is no longer on the stop is refused, unchanged.
    @Test func aDirectAndAThroughJobChangedOnOneStopAreEachTakenOnTheirOwn() throws {
        let game = try OrderTestRun.world31()
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        try plan.append(ceres)
        try plan.update(at: 0) { $0.through = [try! game.job(coolant)]; $0.purchases = [try! game.waterLimit(4)] }
        let landing = try #require(game.quote(plan).stops[1].projection?.arrival)
        let charter = try #require(landing.board.offers.first { $0.destination == ceres && $0.lane.passenger != nil })
        let freight = try #require(landing.board.offers.first { $0.destination == ceres && $0.lane.passenger == nil })
        try plan.update(at: 2) { $0.offer = charter; $0.through = [freight]; $0.sell(CargoDisposal(selling: [water: 1]), floor: 10) }
        let stop = plan.stops[2]
        func reposted(_ job: FreightOffer, by change: Int) throws -> FreightOffer {
            var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
            var lane = try #require(object["lane"] as? [String: Any])
            lane["payment"] = try #require(lane["payment"] as? Int) + change
            object["lane"] = lane
            if let base = object["basePayment"] as? Int { object["basePayment"] = base + change }
            for date in ["postedAt", "acceptUntil", "dueAt", "earlyBy", "priorityBy"] {
                var time = try #require(object[date] as? [String: Any])
                time["elapsedSeconds"] = try #require(time["elapsedSeconds"] as? Int) + 60
                object[date] = time
            }
            return try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let direct = StoppedPlan.Requote(stop: 2, key: stop.key, old: charter, new: try reposted(charter, by: -50))
        let through = StoppedPlan.Requote(stop: 2, key: stop.key, old: freight, new: try reposted(freight, by: -114))
        #expect(direct.id != through.id, "One row per job, never per stop")
        let first = try StoppedPlan.taking(through, in: plan)
        #expect(first.stops[2].through == [through.new!] && first.stops[2].offer == charter)
        #expect(first.stops[2].purchases == stop.purchases && first.stops[2].disposition == stop.disposition)
        #expect(first.stops[2].cabin == stop.cabin && Array(first.stops.prefix(2)) == Array(plan.stops.prefix(2)))
        let both = try StoppedPlan.taking(direct, in: first)
        #expect(both.stops[2].offer == direct.new && both.stops[2].through == [through.new!])
        #expect(both.stops[2].disposition == stop.disposition && both.stops[2].key == stop.key)
        // A review read before the first change: its row no longer matches.
        #expect(throws: CommandRejection.self) { try StoppedPlan.taking(through, in: both) }
        #expect(throws: CommandRejection.self) { try StoppedPlan.taking(CoreLoopTestsRequote.withdrawn(direct), in: plan) }
    }

    /// A route approved for its first stop only, with the rest of the plan
    /// as an unapproved continuation: held at the berth, every unflown
    /// stop comes back in order with its own work and sale choice, and the
    /// tail is never flown or approved by the stop.
    @Test func aHeldRouteKeepsItsUnapprovedTailAndItsExactSaleChoice() throws {
        var game = try OrderTestRun.world31()
        var plan = VoyageItinerary(origin: ceres, readyAt: game.now.addingDays(1))
        try plan.append(mars)
        try plan.append(vesta)
        let job = try game.job(coolant)
        let buy = try game.waterLimit(4)
        let one = CargoDisposal(selling: [machinery: 1])
        try plan.update(at: 0) { $0.through = [job]; $0.purchases = [buy] }
        try plan.update(at: 1) { $0.sell(one, floor: 1) }
        try game.save(plan)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        let saved = try #require(game.state.voyagePlan(for: game.ship)?.itinerary)
        // Water at Ceres jumps above the approved unit limit before departure.
        game.catalog.stations[ceres]?.marketRules[water]?.basePrice += 500
        try game.send(.advanceTime(to: game.now.addingDays(1)))
        #expect(game.state.orders.latest?.kind == .stopped && game.state.activeJourney == nil)
        let held = try #require(game.stopped())
        #expect(held.planMatches && held.itinerary == saved && held.total == 1 && held.approved.count == 1)
        #expect(held.itinerary.stops[1].disposition == .sellUnits(one), "The tail's sale stays exactly as chosen")
        // Rebuilt from the approved leg, the tail follows exactly as authored.
        #expect(held.rebuilt.stops.count == 2 && held.unrebuilt == 0)
        #expect(held.rebuilt.stops[1].port == vesta && held.rebuilt.stops[1].disposition == .sellUnits(one))
        #expect(held.rebuilt.stops[0].through == [job] && held.rebuilt.stops[0].purchases == [buy])
        // Nothing of the tail was approved or flown.
        #expect(game.state.orders.active == nil && game.state.consignments.isEmpty)
        #expect(game.state.voyagePlan(for: game.ship)?.itinerary == saved)

        // An approved leg's exact sale choice is restored as authored too.
        var leg = try #require(held.approved.first)
        leg.minimumSpotProceeds = 1
        leg.spareCargo = .sellUnits(one)
        let restored = GameState.rebuild([leg], continuation: [], now: game.now)
        #expect(restored.stops[0].disposition == .sellUnits(one) && restored.stops[0].minimumSpotProceeds == 1)
        leg.minimumSpotProceeds = nil
        leg.spareCargo = .keep
        #expect(GameState.rebuild([leg], continuation: [], now: game.now).stops[0].spareCargo == .keep)
    }

    /// Walking away sets the held route aside explicitly; the saved plan
    /// stays, and nothing is flown, bought or sold.
    @Test func settingAHeldRouteAsideChangesNothingElse() throws {
        var game = try OrderTestRun.world31()
        let plan = try game.vestaPlan(floor: 250, response: .flexible(days: 1))
        try game.save(plan)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        try game.send(.advanceTime(to: game.now.addingDays(3)))
        let held = try #require(game.stopped())
        #expect(held.walkAway == nil)
        let wallet = game.state.player, saved = game.state.voyagePlan(for: game.ship)
        // Another window's change (here a fresh retry record) makes the
        // reviewed route stale: setting aside what was not seen is refused.
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(held.run)) as? [String: Any])
        fields["stopReason"] = "Another stop"
        let other = try JSONDecoder().decode(OrderRun.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(other != held.run && other.stopReason == "Another stop")
        game.reject(.setAsideHeldRoute(other))
        game.reject(.cancelOrders)
        try game.send(.setAsideHeldRoute(held.run))
        #expect(game.state.orders.revision == nil && game.state.orders.latest?.kind == .cancelled)
        #expect(game.state.player == wallet && game.state.voyagePlan(for: game.ship) == saved)
        game.reject(.cancelOrders)
    }

    /// Price alerts rotate the stop and then the set-aside out of the log.
    /// The held route's totals stand as they were: setting it aside moved
    /// nothing, and no later orders replaced its account.
    @Test func aSetAsideRouteKeepsItsTotalsOnceAlertsRotateTheLog() throws {
        var game = try OrderTestRun.world31()
        let plan = try game.vestaPlan(floor: 250, response: .flexible(days: 1))
        try game.save(plan)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        try game.send(.advanceTime(to: game.now.addingDays(3)))
        let held = try #require(game.stopped())
        let account = try #require(game.state.orders.lastRun)
        try game.send(.setAsideHeldRoute(held.run))
        #expect(game.state.orders.lastRun == nil, "The set-aside is the latest news, not these orders")
        #expect(game.state.orders.account == account)
        let alert = PriceWatch(station: ceres, item: water, side: .buy, target: 1_000_000)
        for _ in 0..<(CaptainOrders.historyLimit - 1) { try game.send(.watch(alert)) }
        #expect(game.state.orders.entries.last?.reason == .setAside && game.state.orders.lastRun == nil)
        try game.send(.watch(alert))
        #expect(game.state.orders.entries.allSatisfy { $0.kind == .price })
        #expect(game.state.orders.lastRun == account && game.state.orders.revision == nil)
    }
}

private enum CoreLoopTestsRequote {
    /// The same row with its new posting gone.
    static func withdrawn(_ requote: StoppedPlan.Requote) -> StoppedPlan.Requote {
        StoppedPlan.Requote(stop: requote.stop, key: requote.key, old: requote.old, new: nil)
    }
}
