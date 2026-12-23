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
private let arcadia = FreightLaneID(rawValue: "arcadia-coolant")
private let mule = ShipHullID(rawValue: "hull.mule")

/// The beta 22 playtest gate: seed 31, the young captain's Pipit at Ceres
/// on day 12 with machinery and two water aboard. Buy four water, sign six
/// for Quiet Works at Vesta (due day 190), carry a public party to Mars and
/// connect to Vesta.
private extension OrderTestRun {
    static func playtest() throws -> OrderTestRun {
        let game = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
        #expect(game.now == .zero.addingDays(12) && game.state.player.currentStation == ceres)
        #expect(game.boarded.cargo[machinery] == 1 && game.boarded.cargo[water] == 2)
        return game
    }

    var boarded: ShipState { state.player.ownedShips[ship]! }

    func job(_ lane: FreightLaneID) throws -> FreightOffer {
        try #require(state.board.offers.first { $0.lane.id == lane && $0.commission == nil && $0.eventID == nil })
    }

    var marsParty: CabinReservation {
        get throws {
            let desk = PassengerDesk(state: state, catalog: catalog, planner: planner)
            return try #require(desk.departures.first { $0.offer.id == mars }?.now?.cabin)
        }
    }

    func waterLimit(_ quantity: Int) throws -> PurchaseLimit {
        let port = try #require(state.player.currentStation)
        let ask = try #require(state.pricing(at: port, for: water, catalog: catalog).ask)
        return PurchaseLimit(item: water, quantity: quantity, unitCeiling: ask * 2)
    }

    /// Ceres → Mars with the party and the signed water, then Vesta.
    func playtestPlan() throws -> VoyageItinerary {
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta)
        // Insert before the destination, not after it.
        try plan.insert(mars, at: 0)
        #expect(plan.ports == [ceres, mars, vesta])
        let job = try job(coolant), party = try marsParty, buy = try waterLimit(4)
        try plan.update(at: 0) {
            $0.cabin = party
            $0.through = [job]
            $0.purchases = [buy]
            $0.maximumSpend = 1_000
        }
        try plan.update(at: 1) { $0.maximumSpend = 1_000 }
        return plan
    }

    func quote(_ plan: VoyageItinerary) -> ItineraryQuote { state.itineraryQuote(plan, catalog: catalog, planner: planner) }

    mutating func topUp(for destination: StationID) throws {
        let quote = try planner.quote(destination: destination, burnProfile: .economy, ship: ship, state: state, catalog: catalog)
        let missing = quote.fuelRequired - boarded.fuel
        if missing > 0 {
            try send(.refuel(units: missing, station: try #require(state.player.currentStation), ship: ship))
        }
    }

    mutating func land() throws {
        let flight = try #require(state.activeJourney)
        try send(.advanceTime(to: flight.arrivesAt))
        #expect(state.activeJourney == nil && state.player.currentStation == flight.destination)
    }

    func reloaded() throws -> GameState {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        #expect(copy == saved)
        return try copy.state.restored(in: catalog)
    }
}

struct VoyageItineraryTests {
    @Test func theCeresMarsVestaPlaytestFliesByHandAndPaysOnceAtVesta() throws {
        var game = try OrderTestRun.playtest()
        let job = try game.job(coolant)
        let plan = try game.playtestPlan()
        let before = game.state
        let quote = game.quote(plan)
        // Quoting spends, signs and moves nothing.
        #expect(game.state == before)
        #expect(quote.issue == nil && quote.stops.count == 2 && quote.legs.count == 2)
        let toMars = try #require(quote.stops[0].projection), toVesta = try #require(quote.stops[1].projection)
        #expect(toMars.flight.destination == mars && toMars.flight.departedAt == game.now)
        #expect(toVesta.flight.departedAt == toMars.flight.arrivesAt && toVesta.flight.arrivesAt <= job.dueAt)
        #expect(toMars.receipt.passengerFare > 0 && toMars.receipt.throughPayment == 0)
        #expect(quote.stops[0].signedCargo[water] == 6 && quote.stops[0].freeCargo[machinery] == 1)
        #expect(toVesta.receipt.throughPayment > 0 && quote.stops[1].signedCargo.isEmpty)
        let promise = try #require(quote.commitments.first)
        #expect(quote.commitments.count == 1 && promise.status == .delivered(stop: 1) && promise.signedAtStop == 0)
        #expect(promise.eta == toVesta.flight.arrivesAt && (promise.dueMargin ?? -1) > 0)
        #expect(promise.payment == job.terms(at: toVesta.flight.arrivesAt)?.payout)
        #expect(promise.earlyMargin != nil && promise.priorityMargin != nil)

        // Fly the first stop: buy, sign at the real departure, board the party.
        try game.send(.departItinerary(plan, ship: game.ship))
        let outbound = try #require(game.state.activeJourney)
        #expect(outbound.destination == mars && outbound.manifest.passengers?.booking == plan.stops[0].cabin)
        #expect(outbound.manifest.contract == nil && game.boarded.consignments.map(\.offer) == [job])
        #expect(game.boarded.signedQuantity(Consignment.id(for: job)) == 6)
        #expect(!game.state.board.offers.contains(job))
        #expect(game.state.player.credits == toMars.arrival.player.credits - toMars.receipt.deliveryPayment)
        #expect(try game.reloaded() == game.state)
        try game.land()
        let leg = try #require(game.state.ledger.latest)
        // The party disembarks at Mars. The water stays signed and unpaid.
        #expect(leg.passengerFare == toMars.receipt.passengerFare && leg.throughPayment == 0)
        #expect(leg == toMars.receipt)
        #expect(game.boarded.signedQuantity(Consignment.id(for: job)) == 6 && game.boarded.freeCargo[water] == nil)
        #expect(try game.state.arrivalBids(catalog: game.catalog).allSatisfy { $0.basis.commodity != water })
        let report = try #require(ArrivalReport(state: game.state, catalog: game.catalog))
        #expect(report.signedAboard == 6 && report.aboard == 1)
        #expect(try game.reloaded() == game.state)

        // Continue by hand from Mars with the rest of the plan.
        let rest = VoyageItinerary(origin: mars, stops: [plan.stops[1]])
        let onward = game.quote(rest)
        #expect(onward.issue == nil && onward.commitments.first?.status == .delivered(stop: 0))
        try game.send(.departItinerary(rest, ship: game.ship))
        try game.land()
        let receipt = try #require(game.state.ledger.latest)
        #expect(receipt == toVesta.receipt)
        #expect(receipt.throughPayment == promise.payment && receipt.deliveryPayment == promise.payment)
        #expect(game.state.player.credits == toVesta.arrival.player.credits && game.boarded == toVesta.arrival.player.ownedShips[game.ship])
        #expect(game.state.ledger.completedJobs == before.ledger.completedJobs + 1)
        #expect(game.state.ledger.paidTrips == before.ledger.paidTrips + 2)
        #expect(game.boarded.consignments.isEmpty && game.boarded.cargo[water, default: 0] == 0)
        #expect(try game.reloaded() == game.state)
    }

    @Test func theSamePlanFliesOnApprovedOrdersInTheForegroundAndOffline() throws {
        var game = try OrderTestRun.playtest()
        let plan = try game.playtestPlan()
        let quote = game.quote(plan)
        let legs = quote.legs
        #expect(legs.count == 2 && legs[0].through.count == 1 && legs[1].departure == quote.stops[0].arrival)
        // A prefix that signs work it does not deliver is refused, whole.
        let before = game.state
        let prefix = #expect(throws: CommandRejection.self) { try game.send(.schedule(.route([legs[0]]), ship: game.ship)) }
        #expect(prefix?.message.contains("not delivered") == true && game.state == before)
        game.state.orders.paused = true
        try game.send(.schedule(.route(legs), ship: game.ship))
        #expect(game.boarded.consignments.isEmpty)
        var foreground = game, offline = game
        try foreground.send(.setPaused(false))
        let end = try #require(quote.stops.last?.arrival)
        try foreground.send(.advanceTime(to: end))
        #expect(foreground.state.activeJourney == nil && foreground.state.player.currentStation == vesta)
        let receipts = foreground.state.ledger.voyages.prefix(2).reversed().map { $0 }
        #expect(receipts == quote.stops.compactMap(\.projection?.receipt))
        #expect(foreground.state.orders.active == nil && foreground.state.outcome(of: Consignment.id(for: legs[0].through[0]))?.kind == .delivered)
        #expect(foreground.state.ledger.completedJobs == before.ledger.completedJobs + 1)
        #expect(foreground.state.ledger.paidTrips == before.ledger.paidTrips + 2)
        // The same approval reconciled offline reaches the same result.
        try offline.send(.setPaused(false))
        offline.state = try offline.sleep(Int64(end.elapsedSeconds - offline.now.elapsedSeconds)).state
        #expect(offline.state.ledger.voyages.prefix(2).map(\.self) == foreground.state.ledger.voyages.prefix(2).map(\.self))
        #expect(offline.state.player.credits == foreground.state.player.credits)
        #expect(offline.boarded == foreground.boarded)
        // Both count the same landings, the fare at Mars and the signed
        // freight at Vesta, each once.
        let totals = try #require(foreground.state.orders.lastRun?.totals)
        #expect(offline.state.orders.lastRun?.totals == totals)
        #expect(totals.landings == 2 && totals.departures == 2 && totals.settled == 2)
        #expect(totals.freight == receipts.reduce(0) { $0 + $1.freightPayment })
        #expect(totals.fares == receipts.reduce(0) { $0 + $1.passengerFare })
        #expect(totals.cashChange == foreground.state.player.credits - before.player.credits)
        #expect(foreground.state.orders.latest?.reason == .routeComplete(legs: 2, remainingStops: 0, signedAboard: 0))
        #expect(try foreground.reloaded() == foreground.state)
        // Flying the same plan by hand books the same receipts and balance.
        var manual = try OrderTestRun.playtest()
        try manual.send(.departItinerary(plan, ship: manual.ship))
        try manual.land()
        try manual.send(.departItinerary(VoyageItinerary(origin: mars, stops: [plan.stops[1]]), ship: manual.ship))
        try manual.land()
        #expect(manual.state.ledger.voyages.prefix(2).map(\.self) == foreground.state.ledger.voyages.prefix(2).map(\.self))
        #expect(manual.state.player.credits == foreground.state.player.credits && manual.boarded == foreground.boarded)
        #expect(manual.state.ledger.paidTrips == foreground.state.ledger.paidTrips)
    }

    @Test func anInterruptedRouteKeepsTheSignatureAndResumesByHand() throws {
        var game = try OrderTestRun.playtest()
        var plan = try game.playtestPlan()
        // Wait two days at Mars before the final leg.
        try plan.update(at: 1) { $0.waitSeconds = 2 * 86_400 }
        let quote = game.quote(plan)
        #expect(quote.issue == nil)
        try game.send(.scheduleItinerary(plan, legs: 2, ship: game.ship))
        let job = try #require(quote.legs.first?.through.first)
        let id = Consignment.id(for: job)
        try game.send(.advanceTime(to: try #require(quote.stops[0].arrival)))
        #expect(game.state.voyagePlan(for: game.ship)?.itinerary.origin == mars)
        #expect(game.state.player.currentStation == mars && game.state.orders.active != nil)
        // An offline absence across the arrival agrees with the foreground.
        let save = try game.reloaded()
        #expect(save == game.state)
        // Interrupt: cancelling orders never revokes the signature.
        try game.send(.cancelOrders)
        #expect(game.boarded.signedQuantity(id) == 6 && game.state.orders.active == nil)
        #expect(game.state.warehouseHolds.reserved(for: water, at: vesta, catalog: game.catalog) == 6)
        let cash = game.state.player.credits
        // The rest of the reviewed plan survives the cancellation and a reload.
        let rest = try #require(game.state.voyagePlan(for: game.ship)?.itinerary)
        #expect(rest.origin == mars && rest.stops == [plan.stops[1]] && rest.readyAt == nil)
        #expect(try game.reloaded().voyagePlan(for: game.ship)?.itinerary == rest)
        // Flying by hand never skips the wait: the leg is due in two days.
        let early = game.quote(rest)
        #expect(early.stops.first?.departsNow == false && early.stops.first?.departure == quote.stops[1].departure)
        game.reject(.departItinerary(rest, ship: game.ship))
        try game.send(.advanceTime(to: try #require(quote.stops[1].departure)))
        // Manual flight after interrupted orders, on the rest of the plan.
        try game.send(.departItinerary(rest, ship: game.ship))
        try game.land()
        #expect(game.state.ledger.latest == quote.stops[1].projection?.receipt)
        #expect(game.state.voyagePlan(for: game.ship) == nil)
        let receipt = try #require(game.state.ledger.latest)
        #expect(receipt.throughPayment == job.terms(at: receipt.journey.arrivesAt)?.payout)
        #expect(game.state.player.credits > cash && game.boarded.consignments.isEmpty)
        #expect(game.state.outcome(of: id)?.kind == .delivered)
        #expect(try game.reloaded() == game.state)
    }

    @Test func aRouteStopsAndReportsBeforeSignedWorkCanNoLongerArrive() throws {
        var game = try OrderTestRun.playtest()
        _ = try game.job(coolant)
        // A tight Vesta job: due five days after a prompt Mars → Vesta crossing.
        let base = try #require(game.quote(try game.playtestPlan()).stops.last?.arrival)
        let days = Int((base.elapsedSeconds - game.now.elapsedSeconds) / 86_400) + 5
        let lane = FreightLane("Quiet rush water", id: FreightLaneID(rawValue: "test.quiet-rush"), from: ceres, to: vesta,
                               cargo: water, quantity: 6, payment: 700, days: days, earlyDays: days - 2, earlyBonus: 0,
                               priorityDays: days - 4, priorityBonus: 0)
        game.catalog.freightLanes.append(lane)
        let rush = try #require(FreightOffer(lane: lane, time: game.now))
        game.state.board.offers.append(rush)
        // Make room at Mars for one machinery bought on the next leg.
        try game.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: game.ship))
        var plan = try game.playtestPlan()
        let ask = try #require(game.state.pricing(at: mars, for: machinery, catalog: game.catalog).ask)
        try plan.update(at: 0) { $0.through = [rush] }
        // At Mars the next leg buys one machinery below today's ask, so the
        // live departure would wait under a flexible response.
        try plan.update(at: 1) {
            $0.purchases = [PurchaseLimit(item: machinery, quantity: 1, unitCeiling: max(1, ask / 4))]
            $0.response = .flexible(days: 30)
        }
        let waiting = game.quote(plan)
        #expect(waiting.stops[1].waitsOnLimits && waiting.stops[1].limits?.overCeiling.count == 1)
        #expect(waiting.stops[1].leg?.latestDeparture == waiting.stops[1].leg?.departure.addingDays(30))
        // Signing new work whose delivery needs that over-limit purchase is refused.
        let rushWork = try #require(waiting.commitments.first { $0.offer == rush })
        #expect(rushWork.status == .undelivered)
        let before = game.state
        game.reject(.scheduleItinerary(plan, legs: 2, ship: game.ship))
        game.reject(.schedule(.route(waiting.legs), ship: game.ship))
        #expect(game.state == before)
        // Signed by hand beforehand, the job is the captain's to risk: the
        // flexible orders may wait for prices, and must report if it lapses.
        try plan.update(at: 0) { $0.through = []; $0.purchases = [] }
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        _ = try game.state.consign(rush.id, ship: game.ship, catalog: game.catalog)
        let quote = game.quote(plan)
        #expect(quote.issue == nil, "\(String(describing: quote.issue))")
        #expect(quote.commitments.first?.status == .aboard)
        try game.send(.scheduleItinerary(plan, legs: 2, ship: game.ship))
        try game.send(.advanceTime(to: rush.dueAt.addingDays(2)))
        // The route stops at the berth, before the job can be lost, and says why.
        let stop = try #require(game.state.orders.latest)
        #expect(stop.kind == .stopped && stop.message.contains("Quiet rush water is due before this flight lands"))
        #expect(game.state.orders.active == nil && game.now < rush.dueAt && game.state.player.currentStation == mars)
        #expect(game.boarded.signedQuantity(Consignment.id(for: rush)) == 6)
        #expect(try game.reloaded() == game.state)
        // Left alone, the job expires at its deadline. Nothing is sold.
        let cash = game.state.player.credits
        try game.send(.advanceTime(to: rush.dueAt.addingDays(2)))
        #expect(game.state.outcome(of: Consignment.id(for: rush)) == ConsignmentOutcome(
            id: Consignment.id(for: rush), ship: game.ship, kind: .lapsed, at: rush.dueAt, payment: 0))
        #expect(game.boarded.freeCargo[water] == 6 && game.state.player.credits == cash)
        #expect(try game.reloaded() == game.state)
    }

    @Test func threeJobsAtOnePortPayEachOnceAndCountOneTrip() throws {
        var game = try OrderTestRun.playtest()
        let model = try #require(game.catalog.hulls[mule])
        game.state.player.ownedShips[game.ship] = model.stockShip(id: game.ship, serial: 1)
        // Two more standing water jobs from Ceres to Quiet Works.
        func lane(_ id: String, _ quantity: Int, pay: Int) -> FreightLane {
            FreightLane("Quiet \(id)", id: FreightLaneID(rawValue: "test.quiet-\(id)"), from: ceres, to: vesta, cargo: water,
                        quantity: quantity, payment: pay, days: 170, earlyDays: 120, earlyBonus: 30, priorityDays: 90, priorityBonus: 40)
        }
        let extra = [lane("tanks", 4, pay: 500), lane("drums", 3, pay: 400)]
        game.catalog.freightLanes += extra
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        for item in extra where !game.state.board.offers.contains(where: { $0.lane.id == item.id }) {
            game.state.board.offers.append(try #require(FreightOffer(lane: item, time: game.now)))
        }
        let signed = try game.job(coolant), direct = try game.job(extra[0].id), shared = try game.job(extra[1].id)
        let units = signed.quantity + direct.quantity + shared.quantity
        try game.send(.buy(commodity: water, quantity: units - game.boarded.cargo[water, default: 0], station: ceres, ship: game.ship))
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta)
        try plan.update(at: 0) { $0.offer = direct; $0.through = [signed, shared]; $0.maximumSpend = 2_000 }
        let before = game.state
        let quote = game.quote(plan)
        #expect(quote.issue == nil, "\(String(describing: quote.issue))")
        #expect(quote.commitments.map(\.status) == [.delivered(stop: 0), .delivered(stop: 0)])
        let projected = try #require(quote.stops.first?.projection?.receipt)
        try game.send(.departItinerary(plan, ship: game.ship))
        // The direct job flies as the contract; the others are signed through.
        #expect(game.state.activeJourney?.manifest.contract == direct && game.boarded.consignments.count == 2)
        try game.land()
        let receipt = try #require(game.state.ledger.latest)
        #expect(receipt == projected)
        #expect(receipt.deliveredJobs == 3 && receipt.deliveredContract)
        #expect(receipt.deliveryPayment == receipt.contractPayment + receipt.throughPayment)
        #expect(receipt.contractPayment == direct.terms(at: receipt.journey.arrivesAt)?.payout)
        #expect(receipt.throughPayment == [signed, shared].compactMap { $0.terms(at: receipt.journey.arrivesAt)?.payout }.reduce(0, +))
        #expect(game.state.player.credits == quote.stops.first?.projection?.arrival.player.credits)
        // Three jobs in the history, one paid crossing.
        #expect(game.state.ledger.completedJobs == before.ledger.completedJobs + 3)
        #expect(game.state.ledger.additionalJobs == before.ledger.additionalJobs + 2)
        #expect(game.state.ledger.paidTrips == before.ledger.paidTrips + 1)
        let work = try #require(game.state.captain?.work)
        #expect(work[coolant]?.count == 1 && work[direct.lane.id]?.count == 1 && work[shared.lane.id]?.count == 1)
        #expect(game.boarded.cargo[water, default: 0] == 0 && game.boarded.consignments.isEmpty)
        #expect(try game.reloaded() == game.state)
        // Each signed job keeps its own frozen terms on the one receipt.
        let paid = receipt.throughDeliveries
        #expect(paid.count == 2 && Set(paid.map(\.id)) == Set([signed, shared].map(Consignment.id(for:))))
        #expect(paid.allSatisfy { $0.offer.lane.commodity == water } && paid[0].offer != paid[1].offer)
        #expect(paid.map(\.payment).reduce(0, +) == receipt.throughPayment)
        for job in paid {
            #expect(job.payment == job.offer.terms(at: receipt.journey.arrivesAt)?.payout && job.signedAt == before.currentTime)
        }
        #expect(try game.reloaded().ledger.latest?.throughDeliveries == paid)
        // A save whose per-job pay no longer matches its terms is refused.
        let save = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
        // Raise the first through job's own payment by one credit.
        func raise(_ value: Any) -> (Any, Bool) {
            if var object = value as? [String: Any] {
                if var jobs = object["throughJobs"] as? [[String: Any]], let pay = jobs.first?["payment"] as? Int {
                    jobs[0]["payment"] = pay + 1
                    object["throughJobs"] = jobs
                    return (object, true)
                }
                for (key, child) in object {
                    let (next, done) = raise(child)
                    if done { object[key] = next; return (object, true) }
                }
            } else if var list = value as? [Any] {
                for index in list.indices {
                    let (next, done) = raise(list[index])
                    if done { list[index] = next; return (list, true) }
                }
            }
            return (value, false)
        }
        let (edited, found) = raise(try JSONSerialization.jsonObject(with: JSONEncoder().encode(save)))
        #expect(found)
        let text = try JSONSerialization.data(withJSONObject: edited)
        // The same round trip without the edit still restores.
        let plain = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: JSONEncoder().encode(save)))
        #expect(try JSONDecoder().decode(SaveEnvelope.self, from: plain).state.restored(in: game.catalog) == game.state)
        let tampered = try JSONDecoder().decode(SaveEnvelope.self, from: text)
        #expect(tampered.state.ledger.latest?.throughDeliveries.map(\.payment) != paid.map(\.payment))
        #expect(throws: (any Error).self) { try tampered.state.restored(in: game.catalog) }
    }

    @Test func releaseNeedsTheCaptainAtThatHullsBerthWithNoOrdersRunning() throws {
        var game = try OrderTestRun.playtest()
        let job = try game.job(coolant)
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        let signed = try game.state.consign(job.id, ship: game.ship, catalog: game.catalog)
        let pipit = game.ship
        // A second hull at Ceres. The Pipit stays parked with its signed water.
        let model = try #require(game.catalog.hulls[mule])
        let second = ShipID(rawValue: "ship.player.2")
        var spare = model.stockShip(id: second, serial: 2)
        spare.berth = ceres
        game.state.player.ownedShips[second] = spare
        try game.send(.board(ship: second))
        #expect(game.state.player.ownedShips[pipit]?.consignments == [signed])
        // The parked hull still holds the buyer's space against new signings.
        #expect(game.state.warehouseHolds.reserved(for: water, at: vesta, catalog: game.catalog) == 6)
        // The named hull must be the one carrying the job.
        game.reject(.releaseFreight(signed.id, ship: second))
        try game.topUp(for: mars)
        try game.send(.depart(destination: mars, burnProfile: .economy, ship: second))
        try game.land()
        // Away from the Pipit's berth the captain cannot release its job.
        game.reject(.releaseFreight(signed.id, ship: pipit))
        #expect(try game.reloaded() == game.state)
        _ = signed
    }

    @Test func aParkedSignedHullKeepsItsWorkAndRoomWhileAnotherHullRunsOrders() throws {
        var game = try OrderTestRun.playtest()
        let job = try game.job(coolant)
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        let signed = try game.state.consign(job.id, ship: game.ship, catalog: game.catalog)
        let pipit = game.ship
        let model = try #require(game.catalog.hulls[mule])
        let second = ShipID(rawValue: "ship.player.2")
        var spare = model.stockShip(id: second, serial: 2)
        spare.berth = ceres
        game.state.player.ownedShips[second] = spare
        try game.send(.board(ship: second))
        // The second hull carries its own water to the same buyer.
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta)
        let buy = try game.waterLimit(8)
        try plan.update(at: 0) { $0.purchases = [buy]; $0.maximumSpend = 2_000; $0.minimumSpotProceeds = 1 }
        let quote = game.quote(plan)
        #expect(quote.issue == nil, "\(String(describing: quote.issue))")
        // The parked job is not the second hull's: the quote lists no commitment for it.
        #expect(quote.commitments.isEmpty)
        game.state.orders.paused = true
        try game.send(.schedule(.route(quote.legs), ship: second))
        // While orders hold a hull, no signed work moves, even on the parked one.
        game.reject(.releaseFreight(signed.id, ship: pipit))
        try game.send(.setPaused(false))
        let end = try #require(quote.stops.last?.arrival)
        try game.send(.advanceTime(to: end))
        let receipt = try #require(game.state.ledger.latest)
        #expect(receipt == quote.stops.last?.projection?.receipt)
        #expect(receipt.throughPayment == 0 && receipt.contractPayment == 0)
        // The parked Pipit kept its signed water and the buyer's room.
        #expect(game.state.player.ownedShips[pipit]?.consignments == [signed])
        #expect(game.state.player.ownedShips[pipit]?.cargo[water] == 6)
        #expect(game.state.warehouseHolds.reserved(for: water, at: vesta, catalog: game.catalog) == 6)
        #expect(game.state.outcome(of: signed.id) == nil)
        #expect(try game.reloaded() == game.state)
    }

    @Test func aSaleOfExtrasNeverTouchesSignedLotsOrCountsThemTowardItsFloor() throws {
        var game = try OrderTestRun.playtest()
        let job = try game.job(coolant)
        // Seven water aboard: six will be signed, one is spare.
        try game.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: game.ship))
        try game.send(.buy(commodity: water, quantity: 5, station: ceres, ship: game.ship))
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta)
        try plan.insert(mars, at: 0)
        try plan.update(at: 0) { $0.through = [job]; $0.minimumSpotProceeds = 1 }
        let quote = game.quote(plan)
        #expect(quote.issue == nil, "\(String(describing: quote.issue))")
        let atMars = try #require(quote.stops.first?.projection?.receipt)
        let spare = atMars.sales.filter { $0.basis.commodity == water }.map(\.basis.quantity).reduce(0, +)
        #expect(spare == 1 && quote.stops.first?.signedCargo[water] == 6 && quote.stops.first?.freeCargo[water, default: 0] == 0)
        // A floor only the signed water could reach is flagged, not met by selling it.
        let proceeds = atMars.sales.map(\.proceeds).reduce(0, +)
        var greedy = plan
        try greedy.update(at: 0) { $0.minimumSpotProceeds = proceeds + 1 }
        let short = game.quote(greedy)
        #expect(short.stops.first?.issue?.message.contains("floor") == true)
        let before = game.state
        // Flown by hand nothing is sold on arrival, so the floor never holds
        // the flight: the captain decides at Mars, with every unit aboard.
        var hand = game
        try hand.send(.departItinerary(greedy, ship: hand.ship))
        try hand.land()
        #expect(!(hand.state.ledger.latest?.sales.contains { $0.kind == .spot } ?? true))
        #expect(hand.boarded.signedQuantity(Consignment.id(for: job)) == 6 && hand.boarded.freeCargo[water, default: 0] == 1)
        // Hand-written legs with that floor cannot sign the job either: its
        // delivery would depend on a limit today's prices break.
        let raised = quote.legs.map { var leg = $0; leg.minimumSpotProceeds = proceeds + 1; return leg }
        game.reject(.schedule(.route(raised), ship: game.ship))
        game.reject(.scheduleItinerary(greedy, legs: 2, ship: game.ship))
        #expect(game.state == before)
        // The authorized plan sells only the spare at Mars and carries the job on.
        try game.send(.schedule(.route(quote.legs), ship: game.ship))
        try game.send(.advanceTime(to: try #require(quote.stops.first?.arrival)))
        #expect(game.state.ledger.latest == atMars)
        #expect(game.boarded.signedQuantity(Consignment.id(for: job)) == 6 && game.boarded.freeCargo[water, default: 0] == 0)
        try game.send(.advanceTime(to: try #require(quote.stops.last?.arrival)))
        #expect(game.state.outcome(of: Consignment.id(for: job))?.kind == .delivered)
        #expect(game.state.ledger.latest == quote.stops.last?.projection?.receipt)
    }

    @Test func aSponsoredCrossingStillPaysTheSignedFreightItDelivers() throws {
        var game = try OrderTestRun.playtest()
        let job = try game.job(coolant)
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        let signed = try game.state.consign(job.id, ship: game.ship, catalog: game.catalog)
        // Broke and dry, with only the signed water aboard.
        try game.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: game.ship))
        // Spend the balance on the books so the license still agrees with it.
        game.state.ledger.cash.service += game.state.player.credits
        game.state.player.credits = 0
        game.state.player.ownedShips[game.ship]?.fuel = 0
        let route = try #require(planner.sponsorship(for: game.state, catalog: game.catalog))
        try #require(route.destination == vesta, "The nearest sponsor flies to \(route.destination.rawValue)")
        try game.send(.sponsoredDeparture(destination: route.destination, waitUntil: route.waitUntil, ship: game.ship))
        try game.send(.advanceTime(to: route.arrival))
        let receipt = try #require(game.state.ledger.latest)
        let paid = try #require(job.terms(at: receipt.journey.arrivesAt)?.payout)
        #expect(receipt.manifest.sponsored && receipt.throughPayment == paid)
        #expect(receipt.deliveryPayment == FlightManifest.sponsorshipPay + paid)
        #expect(game.state.player.credits == receipt.deliveryPayment && game.state.ledger.paidTrips >= 1)
        #expect(game.state.outcome(of: signed.id) == ConsignmentOutcome(
            id: signed.id, ship: game.ship, kind: .delivered, at: receipt.journey.arrivesAt, payment: paid))
        #expect(try game.reloaded() == game.state)
    }

    @Test func ordersApprovedInTheSecondAJobClosedAreNotStoppedByIt() throws {
        var game = try OrderTestRun.playtest()
        let job = try game.job(coolant)
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        let signed = try game.state.consign(job.id, ship: game.ship, catalog: game.catalog)
        // The captain releases the job, then approves a route in the same second.
        try game.send(.releaseFreight(signed.id, ship: game.ship))
        // Make the closing look like a buyer refusal, the case orders stop for.
        let index = try #require(game.state.consignmentOutcomes.lastIndex { $0.id == signed.id })
        let closed = game.state.consignmentOutcomes[index]
        game.state.consignmentOutcomes[index] = ConsignmentOutcome(id: closed.id, ship: closed.ship, kind: .refused, at: closed.at, payment: 0)
        let unrelated = Consignment.id(for: try game.job(arcadia))
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta)
        try plan.update(at: 0) { $0.minimumSpotProceeds = 1 }
        let quote = game.quote(plan)
        #expect(quote.issue == nil, "\(String(describing: quote.issue))")
        try game.send(.schedule(.route(quote.legs), ship: game.ship))
        #expect(game.state.orders.active?.closedAtIssue == [signed.id])
        #expect(try game.reloaded() == game.state)
        // An edited save cannot silence a stop for work these orders carry.
        var edited = game
        edited.state.orders.active?.closedAtIssue = [signed.id, unrelated]
        #expect(throws: (any Error).self) { try edited.reloaded() }
        try game.send(.advanceTime(to: try #require(quote.stops.last?.arrival)))
        #expect(game.state.orders.latest?.kind != .stopped, "\(String(describing: game.state.orders.latest?.message))")
        #expect(game.state.player.currentStation == vesta && game.state.ledger.latest == quote.stops.last?.projection?.receipt)
    }

    @Test func aPostingIsSignedOnceAcrossRevisits() throws {
        var game = try OrderTestRun.playtest()
        let job = try game.job(coolant)
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta)
        try plan.update(at: 0) { $0.through = [job]; $0.maximumSpend = 1_000 }
        let signed = try game.state.consign(job.id, ship: game.ship, catalog: game.catalog)
        // A stale plan cannot sign the same posting again.
        game.reject(.departItinerary(plan, ship: game.ship))
        try game.send(.releaseFreight(signed.id, ship: game.ship))
        game.state.board.offers.append(job)
        let again = #expect(throws: CommandRejection.self) { try game.state.consign(job.id, ship: game.ship, catalog: game.catalog) }
        #expect(again?.message.contains("already been signed") == true)
        game.state.board.offers.removeAll { $0 == job }
        // A fresh posting on a later visit is new work with a new identity.
        try game.topUp(for: mars)
        try game.send(.depart(destination: mars, burnProfile: .economy, ship: game.ship))
        try game.land()
        try game.topUp(for: ceres)
        try game.send(.depart(destination: ceres, burnProfile: .economy, ship: game.ship))
        try game.land()
        #expect(game.state.player.currentStation == ceres && game.state.board.offers.allSatisfy { $0.id != job.id })
        let fresh = try game.job(coolant)
        #expect(fresh.id != job.id && game.state.outcome(of: Consignment.id(for: fresh)) == nil)
        let short = fresh.quantity - game.boarded.freeCargo[water, default: 0]
        if short > 0 { try game.send(.buy(commodity: water, quantity: short, station: ceres, ship: game.ship)) }
        let renewed = try game.state.consign(fresh.id, ship: game.ship, catalog: game.catalog)
        #expect(renewed.id != signed.id && game.state.outcome(of: signed.id)?.kind == .released)
    }

    @Test func theBuyerTakesSignedFreightAtTheDeadlineSecondAndNotAfter() throws {
        var game = try OrderTestRun.playtest()
        let job = try game.job(coolant)
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        let signed = try game.state.consign(job.id, ship: game.ship, catalog: game.catalog)
        let market = try #require(game.state.markets[vesta])
        let exact = try market.advanced(to: job.dueAt, catalog: game.catalog, reservation: game.state.warehouseHolds)
        let after = try market.advanced(to: GameTime(elapsedSeconds: job.dueAt.elapsedSeconds + 1),
                                        catalog: game.catalog, reservation: game.state.warehouseHolds)
        var ship = game.boarded, other = game.boarded
        var atDeadline = exact, late = after
        let paid = try #require(try atDeadline.receive(signed, from: &ship, catalog: game.catalog))
        #expect(paid.kind == .through && paid.proceeds == job.terms(at: job.dueAt)?.payout && paid.basis == signed.basis)
        #expect(try late.receive(signed, from: &other, catalog: game.catalog) == nil)
        #expect(other.signedQuantity(signed.id) == 6)
        // The hold covers the deadline second and ends one second later.
        #expect(game.state.warehouseHolds(from: job.dueAt).reserved(for: water, at: vesta, catalog: game.catalog) == 6)
        let next = GameTime(elapsedSeconds: job.dueAt.elapsedSeconds + 1)
        #expect(game.state.warehouseHolds(from: next).reserved(for: water, at: vesta, catalog: game.catalog) == 0)
    }

    @Test func tamperedOrUnaffordablePlansChangeNothing() throws {
        var game = try OrderTestRun.playtest()
        var plan = try game.playtestPlan()
        let before = game.state
        // Terms that differ from the posting are refused at launch.
        let job = try #require(plan.stops[0].through.first)
        var lane = job.lane
        lane = FreightLane(lane.name, id: lane.id, from: lane.origin, to: lane.destination, cargo: lane.commodity,
                           quantity: lane.quantity, payment: lane.payment * 3, days: lane.days, earlyDays: lane.earlyDays,
                           earlyBonus: lane.earlyBonus, priorityDays: lane.priorityDays, priorityBonus: lane.priorityBonus)
        let forged = try #require(FreightOffer(lane: lane, time: job.postedAt))
        var tampered = plan
        try tampered.update(at: 0) { $0.through = [forged] }
        game.reject(.departItinerary(tampered, ship: game.ship))
        // A spend cap below the purchases refuses the whole departure.
        try plan.update(at: 0) { $0.maximumSpend = 1 }
        game.reject(.departItinerary(plan, ship: game.ship))
        #expect(game.state == before)
        // Retrying with the reviewed terms and an adequate cap succeeds.
        try plan.update(at: 0) { $0.maximumSpend = 1_000 }
        try game.send(.departItinerary(plan, ship: game.ship))
        #expect(game.boarded.consignments.map(\.offer) == [job])
    }

    @Test func aLateOrOutOfRangeDetourIsFlaggedWithoutLosingThePlan() throws {
        let game = try OrderTestRun.playtest()
        var plan = try game.playtestPlan()
        let far = StationID(rawValue: "station.neptune-far-sound")
        try plan.insert(far, at: 1)
        #expect(plan.ports == [ceres, mars, far, vesta])
        let quote = game.quote(plan)
        // The detour is flagged, the stops after it wait on it, and the plan keeps every stop and job.
        #expect(quote.stops.count == 3 && quote.stops[1].issue != nil && quote.stops[2].issue != nil)
        #expect(quote.issue != nil && plan.stops[0].through.count == 1)
        game.reject(.departItinerary(plan, ship: game.ship))
        // A reachable detour that lands after the deadline is refused too.
        var late = try game.playtestPlan()
        let earth = StationID(rawValue: "station.earth-luna-gateway")
        try late.insert(earth, at: 1)
        try late.update(at: 1) { $0.waitSeconds = 120 * 86_400; $0.maximumSpend = 2_000 }
        let slow = game.quote(late)
        #expect(slow.issue != nil)
        #expect(slow.commitments.contains { $0.status == .missed } || slow.stops.contains { $0.issue != nil })
        game.reject(.departItinerary(late, ship: game.ship))
        // Removing the detour restores the original plan's quote.
        try late.remove(at: 1)
        #expect(game.quote(late).issue == nil)
    }

    @Test func editingKeepsWorkInPlaceAndNewStopsStartEmpty() throws {
        let game = try OrderTestRun.playtest()
        var plan = try game.playtestPlan()
        let earth = StationID(rawValue: "station.earth-luna-gateway")
        try plan.append(earth)
        // A blank stop with its own key: a port may be revisited later.
        var blank = ItineraryStop(port: earth)
        blank.key = 3
        #expect(plan.stops.last == blank && Set(plan.stops.map(\.key)).count == 3)
        // Reordering moves each leg's work with it and flags what no longer fits.
        try plan.move(from: 0, to: 1)
        #expect(plan.ports == [ceres, vesta, mars, earth] && plan.stops[1].through.count == 1)
        let quote = game.quote(plan)
        #expect(quote.issue != nil && plan.stops[1].cabin != nil)
        // Consecutive duplicates are refused; the plan is unchanged.
        let copy = plan
        #expect(throws: CommandRejection.self) { try plan.insert(vesta, at: 1) }
        #expect(plan == copy)
        // Editing the first stop in place.
        try plan.update(at: 0) { $0.burn = .economy; $0.waitSeconds = 86_400 }
        #expect(plan.stops[0].waitSeconds == 86_400)
        try plan.remove(at: 2)
        #expect(plan.ports == [ceres, vesta, mars])
    }
}
