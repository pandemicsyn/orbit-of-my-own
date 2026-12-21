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

/// The saved plan is the one itinerary every desk edits. Seed 31, the
/// young captain's Pipit at Ceres on day 12.
private extension OrderTestRun {
    static func pipit(seed: UInt64 = 31) throws -> OrderTestRun {
        try OrderTestRun(sellSpare: false, origin: .ownName, seed: seed)
    }

    var boarded: ShipState { state.player.ownedShips[ship]! }
    var saved: VoyagePlan? { state.voyagePlan(for: ship) }
    var revision: Int { saved?.revision ?? 0 }

    func coolantJob() throws -> FreightOffer {
        try #require(state.board.offers.first { $0.lane.id == coolant && $0.commission == nil && $0.eventID == nil })
    }

    func party(to port: StationID) throws -> CabinReservation {
        let desk = PassengerDesk(state: state, catalog: catalog, planner: planner)
        return try #require(desk.departures.first { $0.offer.id == port }?.now?.cabin)
    }

    func quote(_ plan: VoyageItinerary) -> ItineraryQuote { state.itineraryQuote(plan, catalog: catalog, planner: planner) }

    /// Ceres → Mars → Vesta: buy four water, sign the Vesta job at Ceres.
    func gatePlan() throws -> VoyageItinerary {
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        let ask = try #require(state.pricing(at: ceres, for: water, catalog: catalog).ask)
        let job = try coolantJob()
        try plan.update(at: 0) {
            $0.through = [job]
            $0.purchases = [PurchaseLimit(item: water, quantity: 4, unitCeiling: ask * 2)]
        }
        return plan
    }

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

    /// Edit the first saved plan in the save's JSON, then decode and restore.
    func restoreEdited(_ change: (inout [String: Any]) -> Void) throws -> GameState {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        var root = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        var game = try #require(root["state"] as? [String: Any])
        var plans = try #require(game["savedVoyagePlans"] as? [[String: Any]])
        change(&plans[0])
        game["savedVoyagePlans"] = plans
        root["state"] = game
        let data = try JSONSerialization.data(withJSONObject: root)
        return try JSONDecoder().decode(SaveEnvelope.self, from: data).state.restored(in: catalog)
    }
}

@Suite struct VoyagePlanStateTests {
    @Test func editingThePlanNeverSpendsSignsOrMovesAnything() throws {
        var game = try OrderTestRun.pipit()
        let plan = try game.gatePlan()
        let before = game.state
        try game.save(plan)
        #expect(game.saved?.itinerary == plan && game.revision > 0)
        #expect(game.boarded == before.player.ownedShips[game.ship] && game.state.player.credits == before.player.credits)
        #expect(game.state.board == before.board && game.state.orders == before.orders)
        #expect(try game.reloaded() == game.state)
        // Clearing is an explicit edit too.
        try game.save(nil)
        #expect(game.saved == nil && game.boarded == before.player.ownedShips[game.ship])
    }

    @Test func goodsBoughtAtTheBerthFillThePlannedPurchaseOnce() throws {
        var game = try OrderTestRun.pipit()
        let plan = try game.gatePlan()
        try game.save(plan)
        let seen = game.revision
        try game.send(.buy(commodity: water, quantity: 3, station: ceres, ship: game.ship))
        #expect(game.saved?.itinerary.stops[0].purchases.map(\.quantity) == [1])
        #expect(game.revision > seen, "A shown button for the old purchase is stale")
        game.reject(.flyVoyagePlan(ship: game.ship, revision: seen))
        // The rest of the plan is untouched.
        #expect(game.saved?.itinerary.stops[0].through == plan.stops[0].through)
        #expect(game.saved?.itinerary.ports == plan.ports)
        try game.send(.buy(commodity: water, quantity: 1, station: ceres, ship: game.ship))
        #expect(game.saved?.itinerary.stops[0].purchases.isEmpty == true)
        let quote = game.quote(try #require(game.saved?.itinerary))
        #expect(quote.stops[0].limits?.purchases.isEmpty == true, "Nothing is bought twice at departure")
        // Once the first leg is approved, the berth refuses buys for the
        // hull and the approved plan is untouched.
        var again = try OrderTestRun.pipit()
        try again.save(try again.gatePlan())
        again.state.orders.paused = true
        try again.send(.approveVoyagePlan(ship: again.ship, legs: 1, revision: again.revision))
        let locked = again.saved
        again.reject(.buy(commodity: water, quantity: 1, station: ceres, ship: again.ship))
        #expect(again.saved == locked)
    }

    @Test func everyAcceptedEditIsOneARestoreAccepts() throws {
        var game = try OrderTestRun.pipit()
        // An empty itinerary is never stored: with no plan it changes nothing,
        // over a plan it clears it.
        let counter = game.state.planCounter
        try game.send(.editVoyagePlan(VoyageItinerary(origin: ceres), ship: game.ship, revision: 0))
        #expect(game.saved == nil && game.state.planCounter == counter)
        game.reject(.departItinerary(VoyageItinerary(origin: ceres), ship: game.ship))
        let plan = try game.gatePlan()
        try game.save(plan)
        try game.save(VoyageItinerary(origin: ceres))
        #expect(game.saved == nil && game.state.planCounter == counter + 2)
        #expect(try game.reloaded() == game.state)

        // Backup payloads are bounded before any arithmetic.
        var final = VoyageItinerary(origin: ceres)
        try final.append(mars)
        let buy = PurchaseLimit(item: water, quantity: 2, unitCeiling: 40)
        let good = AlternateLoad(destination: vesta, purchase: buy, minimumProceeds: 10, minimumNet: 1)
        for bad in [
            AlternateLoad(destination: vesta, purchase: PurchaseLimit(item: water, quantity: 0, unitCeiling: 40), minimumProceeds: 10, minimumNet: 1),
            AlternateLoad(destination: vesta, purchase: buy, minimumProceeds: -1, minimumNet: 1),
            AlternateLoad(destination: vesta, purchase: buy, minimumProceeds: 10, minimumNet: Int.min),
            AlternateLoad(destination: ceres, purchase: buy, minimumProceeds: 10, minimumNet: 1),
        ] {
            #expect(throws: CommandRejection.self) { try final.update(at: 0) { $0.response = .adaptive(bad) } }
        }
        // A floor below zero is in range but never flies: refused on save.
        var losing = final
        try losing.update(at: 0) { $0.response = .adaptive(AlternateLoad(destination: vesta, purchase: buy, minimumProceeds: 10, minimumNet: -5)) }
        game.reject(.editVoyagePlan(losing, ship: game.ship, revision: game.revision))
        try final.update(at: 0) { $0.response = .adaptive(good) }
        try game.save(final)
        #expect(try game.reloaded() == game.state)

        // A party boards once on the whole itinerary.
        let party = try game.party(to: mars)
        var twice = VoyageItinerary(origin: ceres)
        try twice.append(mars)
        try twice.update(at: 0) { $0.cabin = party }
        try twice.append(vesta)
        #expect(throws: CommandRejection.self) { try twice.update(at: 1) { $0.cabin = party } }

        // The revision counter never passes the bound a restore checks.
        game.state.planCounter = Int.max - 2
        let before = game.state
        game.reject(.editVoyagePlan(plan, ship: game.ship, revision: game.revision))
        #expect(game.state == before)
    }

    @Test func workSignedOutsideThePlanCantBeAuthoredAgain() throws {
        var game = try OrderTestRun.pipit()
        let job = try game.coolantJob()
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta)
        try plan.update(at: 0) { $0.offer = job }
        try game.save(plan)
        // The captain signs the same job directly from the board.
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        let quote = try planner.quote(destination: vesta, burnProfile: .economy, ship: game.ship, state: game.state, catalog: game.catalog)
        if quote.fuelRequired > game.boarded.fuel {
            try game.send(.refuel(units: quote.fuelRequired - game.boarded.fuel, station: ceres, ship: game.ship))
        }
        try game.send(.departVoyage(VoyageSelection(destination: vesta, burn: .express, offer: job), ship: game.ship))
        // A different burn is not the authored leg: the plan is not consumed
        // or locked, and it reloads for the captain to repair.
        #expect(game.state.lockedStops(for: game.ship) == 0 && game.saved?.itinerary == plan)
        try game.land()
        #expect(game.saved?.itinerary == plan)
        #expect(try game.reloaded() == game.state)
        // Any edit that still authors the delivered job is refused.
        var waited = plan
        try waited.update(at: 0) { $0.waitSeconds = 86_400 }
        game.reject(.editVoyagePlan(waited, ship: game.ship, revision: game.revision))
        try game.save(nil)
        #expect(game.saved == nil)
    }

    @Test func theOrdersLogNamesSignedWorkPaymentsAndWhatRemains() throws {
        var game = try OrderTestRun.pipit()
        let job = try game.coolantJob()
        try game.save(try game.gatePlan())
        // One approved leg: the departure names the job signed for Vesta,
        // and the Mars arrival says one planned stop and the water remain.
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        let departed = try #require(game.state.orders.entries.first { $0.kind == .departed }?.message)
        #expect(departed.contains("Signed \(job.lane.name) for "))
        try game.land()
        let docked = try #require(game.state.orders.entries.first { $0.kind == .arrived }?.message)
        #expect(docked.contains("Approved legs complete. 1 planned stop remains: "), "\(docked)")
        #expect(docked.contains("Still signed aboard: "), "\(docked)")
        #expect(!docked.contains("Route complete"))

        // The whole plan approved: the Vesta arrival names the delivery
        // with the payment the engine settled, and nothing remains.
        var full = try OrderTestRun.pipit()
        try full.save(try full.gatePlan())
        try full.send(.approveVoyagePlan(ship: full.ship, legs: 2, revision: full.revision))
        try full.land()
        let stop = try #require(full.state.orders.entries.first { $0.kind == .arrived }?.message)
        #expect(stop.contains("Docked. Leg 2/2 next."), "\(stop)")
        try full.land()
        let paid = try #require(full.state.ledger.lastVoyage(of: full.ship)?.throughDeliveries.first)
        #expect(paid.offer.id == job.id && paid.payment > 0)
        let done = try #require(full.state.orders.entries.first { $0.kind == .arrived }?.message)
        let bonus = paid.payment - job.lane.payment
        let split = bonus > 0 ? " (\(job.lane.payment) base + \(bonus) bonus)" : ""
        #expect(done.contains("Signed freight delivered · \(job.lane.name) · \(paid.payment) cr\(split)."), "\(done)")
        #expect(done.contains("Route complete. All 2 approved legs flown."), "\(done)")
    }

    @Test func aCharterConflictNamesTheGuest() throws {
        let game = try OrderTestRun.pipit()
        let charter = try #require(game.state.board.offers.first { $0.lane.exclusiveCabin })
        let guest = try #require(charter.lane.passenger?.name)
        let leg = ScheduledLeg(origin: ceres, destination: charter.destination, burn: .economy, departure: game.now,
                               latestDeparture: game.now, offer: charter, cabin: try game.party(to: mars), maximumSpend: 0)
        do {
            try leg.check(for: game.boarded, catalog: game.catalog)
            Issue.record("A charter shared its cabin.")
        } catch let error as CommandRejection {
            #expect(error.reason == .offerUnavailable)
            #expect(error.message.contains(guest) && error.message.contains("chartered the cabin"), "\(error.message)")
            #expect(!error.message.contains("boarding cutoff"))
        }
    }

    @Test func aSecondWindowsStaleEditOrLaunchIsRefused() throws {
        var game = try OrderTestRun.pipit()
        let plan = try game.gatePlan()
        try game.save(plan)
        let seen = game.revision
        // Window A changes the plan; window B still holds the old revision.
        var edited = plan
        try edited.update(at: 1) { $0.waitSeconds = 86_400 }
        try game.send(.editVoyagePlan(edited, ship: game.ship, revision: seen))
        game.reject(.editVoyagePlan(plan, ship: game.ship, revision: seen))
        game.reject(.flyVoyagePlan(ship: game.ship, revision: seen))
        game.reject(.approveVoyagePlan(ship: game.ship, legs: 1, revision: seen))
        // A window that never saw a plan cannot create one over it.
        game.reject(.editVoyagePlan(plan, ship: game.ship, revision: 0))
        // Approving twice never replaces the running authorization.
        game.state.orders.paused = true
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        let orders = game.state.orders
        game.reject(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
        game.reject(.scheduleItinerary(edited, legs: 2, ship: game.ship))
        game.reject(.flyVoyagePlan(ship: game.ship, revision: game.revision))
        #expect(game.state.orders == orders)
    }

    @Test func approvedAndInFlightStopsAreLockedButLaterStopsStayEditable() throws {
        var game = try OrderTestRun.pipit()
        let plan = try game.gatePlan()
        try game.save(plan)
        game.state.orders.paused = true
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: game.revision))
        #expect(game.state.lockedStops(for: game.ship) == 1)
        var changed = plan
        try changed.update(at: 0) { $0.burn = .express }
        game.reject(.editVoyagePlan(changed, ship: game.ship, revision: game.revision))
        game.reject(.editVoyagePlan(nil, ship: game.ship, revision: game.revision))
        // The tail is the captain's to edit while the approved leg waits.
        var tail = plan
        try tail.update(at: 1) { $0.waitSeconds = 2 * 86_400 }
        try game.save(tail)
        #expect(game.saved?.itinerary == tail)
        // Cancelling orders unlocks the plan and keeps it.
        try game.send(.cancelOrders)
        #expect(game.state.lockedStops(for: game.ship) == 0 && game.saved?.itinerary == tail)
        try game.save(changed)
    }

    @Test func aFlownLegMovesThePlanOnAndAnotherFlightLeavesItForReview() throws {
        var game = try OrderTestRun.pipit()
        let plan = try game.gatePlan()
        try game.save(plan)
        let job = try game.coolantJob()
        try game.send(.flyVoyagePlan(ship: game.ship, revision: game.revision))
        // In flight, the first stop is locked; the plan still starts at Ceres.
        #expect(game.saved?.itinerary.origin == ceres && game.state.lockedStops(for: game.ship) == 1)
        let inFlight = game.revision
        try game.land()
        let rest = try #require(game.saved)
        #expect(rest.itinerary.origin == mars && rest.itinerary.stops == [plan.stops[1]] && rest.revision != inFlight)
        #expect(rest.itinerary.readyAt == nil && game.boarded.signedQuantity(Consignment.id(for: job)) == 6)
        #expect(try game.reloaded() == game.state)

        // A flight that did not carry the first leg's work leaves the plan.
        var other = try OrderTestRun.pipit()
        try other.save(try other.gatePlan())
        let kept = try #require(other.saved)
        let quote = try planner.quote(destination: mars, burnProfile: .economy, ship: other.ship, state: other.state,
                                      catalog: other.catalog)
        if quote.fuelRequired > other.boarded.fuel {
            try other.send(.refuel(units: quote.fuelRequired - other.boarded.fuel, station: ceres, ship: other.ship))
        }
        try other.send(.depart(destination: mars, burnProfile: .economy, ship: other.ship))
        try other.land()
        #expect(other.saved == kept && other.state.player.currentStation == mars)
        // The stale plan reloads and the captain repairs it from Mars.
        #expect(try other.reloaded() == other.state)
        var repaired = kept.itinerary
        try repaired.reorigin(mars, dropping: 1)
        try other.save(repaired)
        #expect(other.saved?.itinerary.origin == mars && other.saved?.itinerary.stops.map(\.port) == [vesta])
        // An edit that pretends to start at Ceres is refused at Mars.
        other.reject(.editVoyagePlan(kept.itinerary, ship: other.ship, revision: other.revision))
    }

    /// A blank Ceres → Mars → Vesta plan on the economy burn. Orders the
    /// captain approved apart from the plan, or a hand departure, fly the
    /// same port and burn but never the plan's stop.
    @Test(arguments: [false, true])
    func anUnrelatedLaunchToThePlannedPortNeverFliesItsStop(byOrders: Bool) throws {
        var game = try OrderTestRun.pipit()
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        try game.save(plan)
        let kept = try #require(game.saved)
        let quote = try planner.quote(destination: mars, burnProfile: .economy, ship: game.ship, state: game.state,
                                      catalog: game.catalog)
        if quote.fuelRequired > game.boarded.fuel {
            try game.send(.refuel(units: quote.fuelRequired - game.boarded.fuel, station: ceres, ship: game.ship))
        }
        if byOrders {
            let now = game.state.currentTime
            let leg = ScheduledLeg(origin: ceres, destination: mars, burn: .economy, departure: now,
                                   latestDeparture: now, maximumSpend: 0)
            try game.send(.schedule(.route([leg]), ship: game.ship))
            let flight = try #require(game.state.activeJourney)
            #expect(game.state.orders.active?.journey == flight.id)
        } else {
            try game.send(.depart(destination: mars, burnProfile: .economy, ship: game.ship))
        }
        // Nothing of the plan is locked: it is the captain's to change.
        #expect(game.state.lockedStops(for: game.ship) == 0 && game.saved == kept)
        try game.land()
        #expect(game.state.player.currentStation == mars && game.saved == kept)
        #expect(try game.reloaded() == game.state)

        // The same blank stop flown from the plan is the plan's own launch.
        var flown = try OrderTestRun.pipit()
        try flown.save(plan)
        if quote.fuelRequired > flown.boarded.fuel {
            try flown.send(.refuel(units: quote.fuelRequired - flown.boarded.fuel, station: ceres, ship: flown.ship))
        }
        try flown.send(.flyVoyagePlan(ship: flown.ship, revision: flown.revision))
        let flight = try #require(flown.state.activeJourney)
        #expect(flown.saved?.launched == flight.id && flown.state.lockedStops(for: flown.ship) == 1)
        // The in-flight save keeps which flight flies the stop.
        #expect(try flown.reloaded() == flown.state)
        try flown.land()
        #expect(flown.saved?.itinerary.origin == mars && flown.saved?.itinerary.stops.map(\.port) == [vesta])
        #expect(flown.saved?.launched == nil)
        // A save that marks a flight no longer in the air is refused: a
        // stale mark never retires a stop on some later arrival.
        let mark = try JSONSerialization.jsonObject(with: JSONEncoder().encode(flight.id), options: .fragmentsAllowed)
        #expect(throws: (any Error).self) { try flown.restoreEdited { $0["launched"] = mark } }

        // Approved as the plan's own orders, the blank stop flies too.
        var ordered = try OrderTestRun.pipit()
        try ordered.save(plan)
        if quote.fuelRequired > ordered.boarded.fuel {
            try ordered.send(.refuel(units: quote.fuelRequired - ordered.boarded.fuel, station: ceres, ship: ordered.ship))
        }
        try ordered.send(.approveVoyagePlan(ship: ordered.ship, legs: 1, revision: ordered.revision))
        let launched = try #require(ordered.state.activeJourney)
        #expect(ordered.saved?.launched == launched.id && ordered.state.lockedStops(for: ordered.ship) == 1)
        try ordered.land()
        #expect(ordered.saved?.itinerary.origin == mars && ordered.saved?.itinerary.stops.map(\.port) == [vesta])
    }

    @Test func aPortCanBeRevisitedAndEachStopKeepsItsOwnKey() throws {
        let game = try OrderTestRun.pipit()
        var plan = VoyageItinerary(origin: ceres)
        for port in [mars, ceres, vesta] { try plan.append(port) }
        try plan.insert(mars, at: 2)
        #expect(plan.ports == [ceres, mars, ceres, mars, vesta])
        #expect(Set(plan.stops.map(\.key)).count == 4 && plan.index(of: plan.stops[3].key) == 3)
        let quote = game.quote(plan)
        #expect(quote.stops.count == 4 && quote.stops.allSatisfy { $0.issue == nil })
        // Dropping the Ceres revisit would put Mars after Mars: refused, the
        // plan unchanged. Dropping the second Mars visit keeps the first one
        // and every other stop's key.
        let copy = plan
        #expect(throws: CommandRejection.self) { try plan.remove(at: 1) }
        #expect(plan == copy)
        let keys = [plan.stops[0].key, plan.stops[1].key, plan.stops[3].key]
        try plan.remove(at: 2)
        #expect(plan.ports == [ceres, mars, ceres, vesta] && plan.stops.map(\.key) == keys)
    }

    @Test func anOpenCapAuthorizesExactlyTheQuotedSpend() throws {
        var game = try OrderTestRun.pipit()
        let plan = try game.gatePlan()
        let quote = game.quote(plan)
        let limits = try #require(quote.stops[0].limits)
        #expect(limits.followsQuote && limits.maximumSpend == limits.spend && limits.overspend == 0)
        #expect(quote.legs[0].maximumSpend == limits.spend)
        try game.save(plan)
        game.state.orders.paused = true
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
        guard case .route(let legs)? = game.state.orders.active?.instruction else { Issue.record("No route"); return }
        #expect(legs.map(\.maximumSpend) == quote.legs.map(\.maximumSpend))
    }

    @Test func aDelayFromNowIsKeptAndChecksThePassengersCanStillBoard() throws {
        var game = try OrderTestRun.pipit()
        let party = try game.party(to: mars)
        var plan = VoyageItinerary(origin: ceres, readyAt: game.now.addingDays(10))
        try plan.append(mars)
        // Ten days from now: day 22. Never quietly turned into "now".
        let quote = game.quote(plan)
        #expect(quote.stops[0].departure == game.now.addingDays(10) && !quote.stops[0].departsNow)
        try plan.update(at: 0) { $0.cabin = party }
        let boarding = game.quote(plan)
        let latest = party.parties.map(\.boardBy).min() ?? party.closesAt
        if latest < game.now.addingDays(10) {
            #expect(boarding.stops[0].issue != nil && boarding.legs.isEmpty)
        } else {
            #expect(boarding.stops[0].departure == game.now.addingDays(10))
        }
        try game.save(plan)
        game.reject(.flyVoyagePlan(ship: game.ship, revision: game.revision))
        // The delay survives elapsed dock time and a reload.
        try game.send(.advanceTime(to: game.now.addingDays(3)))
        #expect(game.saved?.itinerary.readyAt == game.now.addingDays(7))
        #expect(try game.reloaded().voyagePlan(for: game.ship)?.itinerary.readyAt == plan.readyAt)
    }

    @Test func theLatestDepartureFollowsTheDirectJob() throws {
        let game = try OrderTestRun.pipit()
        let job = try game.coolantJob()
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta)
        try plan.update(at: 0) { $0.departure = .latest }
        #expect(game.quote(plan).stops[0].issue != nil)
        try plan.update(at: 0) {
            $0.offer = job
            $0.purchases = [PurchaseLimit(item: water, quantity: 4, unitCeiling: 1_000)]
        }
        let latest = game.quote(plan)
        let leg = try #require(latest.stops[0].leg)
        #expect(leg.departure > game.now && leg.departure <= job.acceptUntil && !latest.stops[0].departsNow)
    }

    @Test func malformedOrLegacyPlansAreRefusedBeforeAnyUse() throws {
        var game = try OrderTestRun.pipit()
        try game.save(try game.gatePlan())
        #expect(try game.reloaded() == game.state)
        func refuses(_ label: String, _ change: (inout [String: Any]) -> Void) {
            #expect(throws: (any Error).self, "\(label)") { try game.restoreEdited(change) }
        }
        func editItinerary(_ change: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
            { plan in
                var itinerary = plan["itinerary"] as? [String: Any] ?? [:]
                change(&itinerary)
                plan["itinerary"] = itinerary
            }
        }
        func editStops(_ change: @escaping (inout [[String: Any]]) -> Void) -> (inout [String: Any]) -> Void {
            editItinerary { itinerary in
                var stops = itinerary["stops"] as? [[String: Any]] ?? []
                change(&stops)
                itinerary["stops"] = stops
            }
        }
        // The old cursor shape, an empty plan and out-of-range cursors.
        refuses("legacy cursor") { $0["reached"] = 7; $0["dockedAt"] = ["elapsedSeconds": 1]; $0.removeValue(forKey: "revision") }
        refuses("empty plan", editStops { $0.removeAll() })
        refuses("revision zero") { $0["revision"] = 0 }
        refuses("revision ahead") { $0["revision"] = Int.max }
        refuses("drafted ahead") { $0["drafted"] = ["elapsedSeconds": Int64.max] }
        refuses("seven stops", editStops { stops in
            for key in 3...7 { var extra = stops[stops.count - 1]; extra["key"] = key; stops.append(extra) }
        })
        refuses("duplicate key", editStops { $0[1]["key"] = $0[0]["key"] })
        refuses("key past next", editItinerary { $0["nextKey"] = 1 })
        refuses("next key overflow", editItinerary { $0["nextKey"] = Int.max })
        refuses("negative wait", editStops { $0[0]["waitSeconds"] = -1 })
        refuses("wait overflow", editStops { $0[1]["waitSeconds"] = Int64.max })
        refuses("negative reserve", editStops { $0[0]["fuelReserve"] = -5 })
        refuses("huge purchase", editStops { stops in
            var buys = stops[0]["purchases"] as? [[String: Any]] ?? []
            buys[0]["quantity"] = Int.max
            stops[0]["purchases"] = buys
        })
        refuses("repeated port", editStops { $0[1]["port"] = $0[0]["port"] })
        refuses("unknown port", editStops { $0[1]["port"] = "station.nowhere" })
        refuses("negative ready time", editItinerary { $0["readyAt"] = ["elapsedSeconds": -1] })
        refuses("through charter", editStops { stops in
            var jobs = stops[0]["through"] as? [[String: Any]] ?? []
            jobs[0]["eventID"] = "wire.fake"
            stops[0]["through"] = jobs
        })
        refuses("unowned ship") { $0["ship"] = "ship.player.99" }
        // Two plans for one hull.
        #expect(throws: (any Error).self) {
            let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
            var root = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
            var state = try #require(root["state"] as? [String: Any])
            let plans = try #require(state["savedVoyagePlans"] as? [[String: Any]])
            state["savedVoyagePlans"] = plans + plans
            root["state"] = state
            let data = try JSONSerialization.data(withJSONObject: root)
            _ = try JSONDecoder().decode(SaveEnvelope.self, from: data).state.restored(in: game.catalog)
        }
        // A retired lane never strands a valid saved plan.
        var retired = game.catalog
        retired.freightLanes.removeAll { $0.id == coolant }
        #expect(throws: Never.self) { try game.state.restored(in: retired) }
    }

    @Test func plansAreKeptPerHullAndPerWorld() throws {
        for seed: UInt64 in [31, 17] {
            var game = try OrderTestRun.pipit(seed: seed)
            var plan = VoyageItinerary(origin: ceres)
            try plan.append(mars)
            try game.save(plan)
            #expect(game.state.voyagePlans.count == 1 && game.saved?.ship == game.ship)
            #expect(try game.reloaded().voyagePlan(for: game.ship)?.itinerary == plan)
            // Another hull's plan is not this one's.
            game.reject(.editVoyagePlan(plan, ship: ShipID(rawValue: "ship.player.2"), revision: 0))
        }
    }
}
