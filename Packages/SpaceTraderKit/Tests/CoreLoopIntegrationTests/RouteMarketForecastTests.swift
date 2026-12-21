import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let water = CommodityID(rawValue: "commodity.water")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let coolant = FreightLaneID(rawValue: "quiet.coolant")

/// Seed 31, the young captain's Pipit at Ceres on day 12, one machinery
/// and two water aboard. The QA route: Ceres → Mars with the Quiet coolant
/// water signed through to Vesta, Vesta → Ceres with a return job and a
/// party. Delivering that water at Vesta makes the Ceres–Vesta route
/// busier, so the return job posts below its catalog pay. The plan's own
/// projection is the one place that sees this, from Ceres, before approval.
private extension OrderTestRun {
    var revision: Int { state.voyagePlan(for: ship)?.revision ?? 0 }
    var boarded: ShipState { state.player.ownedShips[ship]! }

    func job(_ lane: FreightLaneID) throws -> FreightOffer {
        try #require(state.board.offers.first { $0.lane.id == lane && $0.commission == nil && $0.eventID == nil })
    }

    func quote(_ plan: VoyageItinerary) -> ItineraryQuote { state.itineraryQuote(plan, catalog: catalog, planner: planner) }

    mutating func save(_ plan: VoyageItinerary?) throws {
        try send(.editVoyagePlan(plan, ship: ship, revision: revision))
    }

    mutating func land() throws {
        let flight = try #require(state.activeJourney)
        try send(.advanceTime(to: flight.arrivesAt))
    }

    /// Ceres → Mars → Vesta → Ceres: four water bought here for the
    /// coolant job signed through to Vesta.
    func route() throws -> VoyageItinerary {
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        try plan.append(ceres)
        let port = try #require(state.player.currentStation)
        let ask = try #require(state.pricing(at: port, for: water, catalog: catalog).ask)
        let job = try job(coolant)
        try plan.update(at: 0) {
            $0.through = [job]
            $0.purchases = [PurchaseLimit(item: water, quantity: 4, unitCeiling: ask * 2)]
        }
        return plan
    }

    /// The return job and a party for Ceres on the projected Vesta board,
    /// added to the last stop with the goods bought at Vesta.
    func withReturn(_ plan: VoyageItinerary) throws -> (plan: VoyageItinerary, job: FreightOffer, party: CabinReservation) {
        let quote = quote(plan)
        let landing = try #require(quote.stops[1].projection?.arrival)
        let room = boarded.cargoCapacity - 1
        let job = try #require(quote.stops[1].postedOnArrival.first { job in
            job.destination == ceres && job.eventID == nil && job.commission == nil && job.lane.passenger == nil
                && job.lane.requiredHull == nil && catalog.construction(for: job.lane) == nil && job.quantity <= room
                && catalog.stations[vesta]?.marketRules[job.commodity] != nil
        }, "A return job on the projected Vesta board")
        let desk = PassengerDesk(state: landing, catalog: catalog, planner: planner)
        let party = try #require(desk.departures.first { $0.offer.id == ceres }?.now?.cabin, "A party at Vesta for Ceres")
        var plan = plan
        try plan.update(at: 2) {
            $0.through = [job]
            $0.cabin = party
            $0.purchases = [PurchaseLimit(item: job.commodity, quantity: job.quantity, unitCeiling: 100_000)]
        }
        return (plan, job, party)
    }

    /// Fly every approved leg and return the receipts they added.
    mutating func flyApproved() throws -> [VoyageReceipt] {
        var flown: [VoyageReceipt] = []
        while state.orders.active != nil {
            if let flight = state.activeJourney {
                try send(.advanceTime(to: flight.arrivesAt))
                let receipt = try #require(state.ledger.latest)
                #expect(receipt.id == flight.id)
                flown.append(receipt)
            } else {
                try send(.advanceTime(to: now.addingDays(1)))
            }
        }
        return flown
    }
}

struct RouteMarketForecastTests {
    /// The plan's projection prices each later leg from the board as it
    /// will be when the ship docks, the plan's own deliveries included,
    /// and the flown route pays exactly that: no level, bonus, fare, sale
    /// or re-price counted twice.
    @Test func aReturnJobPricedByThePlansOwnDeliveryIsShownFromCeresAndPaidAtLanding() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
        let base = try game.route()
        let (plan, job, party) = try game.withReturn(base)
        // From Ceres, before approval: the plan's own water at Vesta puts
        // this buyer's route 8% under its catalog pay.
        let demand = try #require(job.demand)
        #expect(demand.routePercent == -8 && demand.percent == -8 && demand.supplyPercent == 0)
        let catalogPay = try #require(game.catalog.freightLanes.first { $0.id == job.lane.id }).payment
        let posted = PostedPay(job, base: catalogPay)
        let amounts: [Int] = [posted.base, posted.total]
        #expect(amounts == [1_430, 1_316], "\(posted)")
        #expect(job.lane.payment == posted.total && job.basePayment == catalogPay)
        // Without the through water the same buyer posts at catalog pay.
        var dry = base
        try dry.update(at: 0) { $0.through = []; $0.purchases = [] }
        let unloaded = try #require(game.quote(dry).stops[1].postedOnArrival.first { $0.lane.id == job.lane.id })
        #expect(unloaded.lane.payment == catalogPay && unloaded.demand == nil)

        let quote = game.quote(plan)
        try #require(quote.issue == nil, "\(String(describing: quote.issue))")
        let projected = try quote.stops.map { try #require($0.projection?.receipt) }
        try game.save(plan)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 3, revision: game.revision))
        let flown = try game.flyApproved()
        #expect(game.state.player.currentStation == ceres)
        #expect(flown.count == 3)
        // Every leg settles as projected from Ceres.
        for (actual, preview) in zip(flown, projected) {
            #expect(actual.manifest == preview.manifest, "\(actual.journey.destination)")
            #expect(actual.realizedNet == preview.realizedNet, "\(actual.journey.destination)")
        }
        #expect(flown.map(\.realizedNet).reduce(0, +) == projected.map(\.realizedNet).reduce(0, +))
        let home = try #require(flown.last)
        #expect(home.throughDeliveries.map(\.payment) == [job.payout(at: home.journey.arrivesAt)])
        #expect(home.manifest.passengers?.booking == party)
        #expect(home.throughDeliveries.first.map { $0.payment <= job.lane.payment + job.lane.priorityBonus } == true)
    }

    /// A route approved on a save from before market rates: the return job
    /// was chosen at catalog pay. After the update its projected posting is
    /// 8% lower, so landing at Mars holds the route for review. Signed
    /// water and every stop are kept; nothing is re-priced or launched until
    /// the captain takes the new terms, and then the route pays exactly them.
    @Test func aCatalogRateRouteFromAnEarlierSaveIsHeldAtMarsAndPaysOnlyTheReviewedTerms() throws {
        var legacy = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
        legacy.catalog.freightDemand = nil
        legacy.catalog.earlierFreightDemand = []
        legacy.state.board = .posted(for: legacy.state, catalog: legacy.catalog)
        let (plan, job, party) = try legacy.withReturn(try legacy.route())
        #expect(job.demand == nil && job.lane.payment == 1_430)
        try #require(legacy.quote(plan).issue == nil)
        try legacy.save(plan)
        try legacy.send(.approveVoyagePlan(ship: legacy.ship, legs: 3, revision: legacy.revision))
        let signed = legacy.state.consignments
        try #require(signed.count == 1 && signed.first?.offer.demand == nil)

        // The update lands in flight to Mars.
        var game = legacy
        game.catalog = GameContent.newCareer.catalog
        game.state = try game.sleep(0).state
        try game.land()
        #expect(game.state.player.currentStation == mars && game.state.activeJourney == nil)
        #expect(game.state.orders.active == nil && game.state.orders.latest?.kind == .stopped)
        #expect(game.state.consignments == signed, "Signed water keeps its catalog terms")
        let held = try #require(game.state.stoppedPlan(catalog: game.catalog, planner: planner))
        #expect(held.planMatches && held.blockedStop == 1)
        let requote = try #require(held.requotes.first)
        let live = try #require(requote.new, "Re-posted, never withdrawn")
        #expect(held.requotes.count == 1 && requote.old == job)
        #expect(live.id == job.id && live.lane.id == job.lane.id && live.basePayment == job.basePayment)
        let pay = PostedPay(live, base: job.lane.payment)
        let amounts: [Int] = [pay.base, pay.total]
        #expect(amounts == [1_430, 1_316], "\(pay)")
        #expect(held.changes.contains(RouteChange(leg: 1, kind: .termsChanged(from: job, to: live))))
        #expect(held.itinerary.stops[1].cabin == party && held.itinerary.stops[1].through == [job])

        // Approving the old terms is refused; taking the new ones is one edit.
        try game.save(held.itinerary)
        do {
            try game.send(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
            Issue.record("Approved on terms that changed")
        } catch let rejection as CommandRejection {
            // The changed-terms gate itself, naming the job: not a quote,
            // revision or limit issue.
            #expect(rejection.reason == .offerUnavailable && rejection.message.contains(job.lane.name)
                        && rejection.message.contains("no longer posted on the approved terms"), "\(rejection)")
        }
        var repaired = held.itinerary
        try repaired.update(at: 1) { $0.through = [live] }
        try game.save(repaired)
        let quote = game.quote(repaired)
        try #require(quote.issue == nil, "\(String(describing: quote.issue))")
        let projected = try quote.stops.map { try #require($0.projection?.receipt) }
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
        var offline = game
        let flown = try game.flyApproved()
        #expect(flown.count == 2 && game.state.player.currentStation == ceres)
        // Away from the game, the same reviewed legs settle identically.
        let away = try offline.sleep(60 * 60 * 24 * 60).state
        #expect(away.orders.active == nil && away.player.currentStation == ceres)
        #expect(Array(away.ledger.voyages.prefix(2).reversed()) == flown)
        #expect(away.player.credits == game.state.player.credits && away.freightHistory == game.state.freightHistory)
        for (actual, preview) in zip(flown, projected) {
            #expect(actual.manifest == preview.manifest && actual.realizedNet == preview.realizedNet)
        }
        let water = try #require(flown.first)
        #expect(water.throughDeliveries.map(\.payment) == [signed[0].offer.payout(at: water.journey.arrivesAt)])
        let home = try #require(flown.last)
        #expect(home.throughDeliveries.map(\.payment) == [live.payout(at: home.journey.arrivesAt)])
        #expect(home.manifest.passengers?.booking == party)
    }

    /// The same update with only Ceres → Mars approved and the rest an
    /// unapproved continuation: the leg flies and completes, and the
    /// continuation cannot be approved on the old terms.
    @Test func anUnapprovedContinuationIsNotApprovedOnTermsThatChanged() throws {
        var legacy = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
        legacy.catalog.freightDemand = nil
        legacy.catalog.earlierFreightDemand = []
        legacy.state.board = .posted(for: legacy.state, catalog: legacy.catalog)
        let (plan, job, _) = try legacy.withReturn(try legacy.route())
        try legacy.save(plan)
        try legacy.send(.approveVoyagePlan(ship: legacy.ship, legs: 1, revision: legacy.revision))
        let signed = legacy.state.consignments

        var game = legacy
        game.catalog = GameContent.newCareer.catalog
        game.state = try game.sleep(0).state
        try game.land()
        #expect(game.state.player.currentStation == mars && game.state.activeJourney == nil)
        #expect(game.state.orders.active == nil && game.state.consignments == signed)
        let saved = try #require(game.state.voyagePlan(for: game.ship))
        #expect(saved.itinerary.stops.count == 2 && saved.itinerary.stops[1].through == [job])
        do {
            try game.send(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
            Issue.record("Approved on terms that changed")
        } catch let rejection as CommandRejection {
            // The changed-terms gate itself, naming the job: not a quote,
            // revision or limit issue.
            #expect(rejection.reason == .offerUnavailable && rejection.message.contains(job.lane.name)
                        && rejection.message.contains("no longer posted on the approved terms"), "\(rejection)")
        }
        #expect(game.state.activeJourney == nil && game.state.consignments == signed)
    }
}
