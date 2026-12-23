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

/// The rules at the edges of the itinerary files: editing and validation of
/// the value, the saved shape, the limits and approval checks a quote
/// reports, and a saved, approved plan reloaded in flight.
private extension OrderTestRun {
    static func gate() throws -> OrderTestRun {
        try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
    }

    var revision: Int { state.voyagePlan(for: ship)?.revision ?? 0 }

    func quote(_ plan: VoyageItinerary) -> ItineraryQuote { state.itineraryQuote(plan, catalog: catalog, planner: planner) }

    /// Ceres → Mars → Vesta: buy four water and sign the Vesta coolant job at Ceres.
    func gatePlan() throws -> VoyageItinerary {
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        let ask = try #require(state.pricing(at: ceres, for: water, catalog: catalog).ask)
        let job = try #require(state.board.offers.first { $0.lane.id == coolant && $0.commission == nil && $0.eventID == nil })
        try plan.update(at: 0) {
            $0.through = [job]
            $0.purchases = [PurchaseLimit(item: water, quantity: 4, unitCeiling: ask * 2)]
        }
        return plan
    }

    func reloaded() throws -> GameState {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        return try copy.state.restored(in: catalog)
    }
}

private func json(_ value: some Encodable) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
}

private func stop(at index: Int, port: StationID, issue: CommandRejection? = nil, leg: ScheduledLeg?) -> ItineraryQuote.Stop {
    ItineraryQuote.Stop(index: index, port: port, leg: leg, projection: nil, issue: issue, limits: nil, waitsOnLimits: false,
                        departsNow: false, freeCargo: [:], signedCargo: [:], cash: nil, postedOnArrival: [],
                        plannedArrival: nil)
}

private func commitment(_ offer: FreightOffer, signedAt: Int?, _ status: ItineraryQuote.Commitment.Status)
    -> ItineraryQuote.Commitment {
    ItineraryQuote.Commitment(offer: offer, signedAtStop: signedAt, status: status, eta: nil, payment: 0, lostAtStop: nil,
                              dueMargin: nil, earlyMargin: nil, priorityMargin: nil)
}

@Suite struct ItineraryBoundaryTests {
    @Test func aRefusedEditChangesNothingAndKeysAreNeverReused() throws {
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        #expect(plan.stops.map(\.key) == [1, 2] && plan.nextKey == 3)

        // Each refusal leaves the whole value as it was.
        func refuses(_ reason: CommandRejectionReason, _ edit: (inout VoyageItinerary) throws -> Void,
                     location: SourceLocation = #_sourceLocation) {
            var copy = plan
            let error = #expect(throws: CommandRejection.self, sourceLocation: location) { try edit(&copy) }
            #expect(error?.reason == reason, sourceLocation: location)
            #expect(copy == plan, sourceLocation: location)
        }
        refuses(.sameDestination) { try $0.append(vesta) }
        refuses(.sameDestination) { try $0.insert(ceres, at: 0) }
        refuses(.invalidState) { try $0.insert(mars, at: 3) }
        refuses(.invalidState) { try $0.move(from: 0, to: 2) }
        refuses(.invalidState) { _ = try $0.remove(at: 2) }
        refuses(.invalidState) { try $0.update(at: -1) { $0.waitSeconds = 1 } }
        refuses(.invalidQuantity) { try $0.update(at: 1) { $0.waitSeconds = -1 } }
        refuses(.invalidQuantity) {
            try $0.update(at: 0) { $0.waitSeconds = Int64(TradeInstruction.maximumRouteDays) * CoreLoopCommandHandler.gameDaySeconds + 1 }
        }
        refuses(.invalidState) { try $0.reorigin(mars, dropping: 3) }
        // Starting from the first stop's own port would repeat it.
        refuses(.sameDestination) { try $0.reorigin(mars, dropping: 0) }

        // An update keeps the stop's key, whatever the change writes.
        try plan.update(at: 0) { $0.key = 99; $0.waitSeconds = 3_600 }
        #expect(plan.stops.map(\.key) == [1, 2] && plan.stops[0].waitSeconds == 3_600)
        // A removed key is never handed out again.
        let removed = try plan.remove(at: 0)
        #expect(removed.key == 1 && removed.waitSeconds == 3_600)
        try plan.insert(mars, at: 0)
        #expect(plan.stops.map(\.key) == [3, 2] && plan.nextKey == 4 && plan.stops[0].waitSeconds == 0)
        #expect(plan.index(of: 1) == nil && plan.index(of: 2) == 1)
        // Moving carries the stop and its key.
        try plan.move(from: 1, to: 0)
        #expect(plan.ports == [ceres, vesta, mars] && plan.stops.map(\.key) == [2, 3])

        // A route holds up to its bound, and the refused extra changes nothing.
        var full = VoyageItinerary(origin: ceres)
        for index in 0..<VoyageItinerary.maximumStops { try full.append(index.isMultiple(of: 2) ? mars : vesta) }
        let bounded = full
        let overfull = #expect(throws: CommandRejection.self) { try full.append(ceres) }
        #expect(overfull?.reason == .invalidState)
        #expect(full == bounded && full.stops.count == TradeInstruction.maximumLegs)

        // Starting again from a later port keeps the remaining stops and
        // their keys, and counts the wait from the new arrival.
        var moved = VoyageItinerary(origin: ceres, stops: [ItineraryStop(port: mars), ItineraryStop(port: vesta)],
                                    readyAt: .zero.addingDays(20))
        let tail = moved.stops[1]
        try moved.reorigin(mars, dropping: 1)
        #expect(moved.origin == mars && moved.stops == [tail] && moved.readyAt == nil && moved.nextKey == 3)
        try moved.validate()

        // A plan made from stops always numbers them from one.
        var keyed = ItineraryStop(port: vesta)
        keyed.key = 42
        let fresh = VoyageItinerary(origin: ceres, stops: [ItineraryStop(port: mars), keyed])
        #expect(fresh.stops.map(\.key) == [1, 2] && fresh.nextKey == 3)
    }

    @Test func aStopsSaleReadsAsOneDispositionAndOnlyAuthoredSalesValidate() throws {
        var sale = ItineraryStop(port: mars)
        #expect(sale.disposition == .keep && sale.saleUnits == nil && !sale.hasWork)
        sale.sell(nil, floor: 25)
        #expect(sale.spareCargo == .sell && sale.minimumSpotProceeds == 25 && sale.disposition == .sell && sale.saleUnits == nil)
        let units = CargoDisposal(selling: [machinery: 1])
        sale.sell(units, floor: -5)
        #expect(sale.minimumSpotProceeds == 0 && sale.disposition == .sellUnits(units) && sale.saleUnits == units)
        // An empty selection is Keep all, with no floor.
        sale.sell(.keepAll, floor: 40)
        #expect(sale.spareCargo == .keep && sale.minimumSpotProceeds == nil && sale.disposition == .keep)
        sale.sell(units, floor: 10)
        sale.keepCargo()
        #expect(sale.spareCargo == .keep && sale.minimumSpotProceeds == nil)
        // A plan saved before per-stop selections: a floor alone sells the whole free hold.
        let legacy = ItineraryStop(port: mars, minimumSpotProceeds: 12)
        #expect(legacy.spareCargo == nil && legacy.disposition == .sell)
        try VoyageItinerary(origin: ceres, stops: [legacy]).validate()

        func refused(_ stops: [ItineraryStop], _ reason: CommandRejectionReason, location: SourceLocation = #_sourceLocation) {
            let error = #expect(throws: CommandRejection.self, sourceLocation: location) {
                try VoyageItinerary(origin: ceres, stops: stops).validate()
            }
            #expect(error?.reason == reason, sourceLocation: location)
        }
        func accepted(_ stops: [ItineraryStop], location: SourceLocation = #_sourceLocation) {
            #expect(throws: Never.self, sourceLocation: location) { try VoyageItinerary(origin: ceres, stops: stops).validate() }
        }
        // Each saved sale states its floor exactly as editing writes it.
        refused([ItineraryStop(port: mars, spareCargo: .sell)], .invalidQuantity)
        refused([ItineraryStop(port: mars, minimumSpotProceeds: 5, spareCargo: .keep)], .invalidQuantity)
        refused([ItineraryStop(port: mars, minimumSpotProceeds: 5, spareCargo: .sellUnits(.keepAll))], .invalidQuantity)
        refused([ItineraryStop(port: mars, spareCargo: .sellUnits(units))], .invalidQuantity)
        refused([ItineraryStop(port: mars, minimumSpotProceeds: VoyageItinerary.maximumQuantity + 1)], .invalidQuantity)
        // Purchases: positive, bounded and one line per good.
        let buy = PurchaseLimit(item: water, quantity: 2, unitCeiling: 30)
        refused([ItineraryStop(port: mars, purchases: [buy, buy])], .invalidQuantity)
        refused([ItineraryStop(port: mars, purchases: [PurchaseLimit(item: water, quantity: 0, unitCeiling: 30)])], .invalidQuantity)
        accepted([ItineraryStop(port: mars, purchases: [buy])])

        // A retry window is one to thirty days.
        refused([ItineraryStop(port: mars, response: .flexible(days: 0))], .invalidState)
        refused([ItineraryStop(port: mars, response: .flexible(days: 31))], .invalidState)
        accepted([ItineraryStop(port: mars, response: .flexible(days: 1)), ItineraryStop(port: vesta, response: .flexible(days: 30))])
        // A backup load only on the final stop, elsewhere than the port it leaves.
        let backup = AlternateLoad(destination: vesta, purchase: buy, minimumProceeds: 0, minimumNet: 0)
        accepted([ItineraryStop(port: mars, response: .adaptive(backup))])
        refused([ItineraryStop(port: mars, response: .adaptive(backup)), ItineraryStop(port: vesta)], .invalidState)
        let home = AlternateLoad(destination: ceres, purchase: buy, minimumProceeds: 0, minimumNet: 0)
        refused([ItineraryStop(port: mars, response: .adaptive(home))], .invalidQuantity)
    }

    @Test func limitsReportTheirFirstBrokenRuleInOneOrder() {
        let dear = ItineraryQuote.Price(item: water, quantity: 4, total: 400, lastUnitPrice: 120, unitCeiling: 100)
        let fair = ItineraryQuote.Price(item: water, quantity: 4, total: 300, lastUnitPrice: 80, unitCeiling: 100)
        func limits(spend: Int, cap: Int, _ prices: [ItineraryQuote.Price], proceeds: Int, floor: Int?) -> ItineraryQuote.Limits {
            ItineraryQuote.Limits(spend: spend, maximumSpend: cap, followsQuote: false, fuelCost: 0, purchases: prices,
                                  spotProceeds: proceeds, floor: floor)
        }
        // A buy ceiling first, then the spending cap, then the sale floor.
        let all = limits(spend: 500, cap: 450, [fair, dear], proceeds: 10, floor: 50)
        #expect(all.overCeiling == [dear] && all.overspend == 50 && all.floorShortfall == 40 && !all.onlyFloorFails)
        #expect(all.issue?.reason == .staleQuote && all.issue?.message.contains("last unit") == true)
        let capAndFloor = limits(spend: 500, cap: 450, [fair], proceeds: 10, floor: 50)
        #expect(capAndFloor.issue?.reason == .insufficientCredits && !capAndFloor.onlyFloorFails)
        let floorOnly = limits(spend: 300, cap: 450, [fair], proceeds: 10, floor: 50)
        #expect(floorOnly.issue?.reason == .staleQuote && floorOnly.onlyFloorFails)
        #expect(floorOnly.issue?.message.contains("Signed freight never counts") == true)
        // Exactly at each limit passes; no floor never falls short.
        #expect(limits(spend: 450, cap: 450, [fair], proceeds: 50, floor: 50).issue == nil)
        let unfloored = limits(spend: 0, cap: 0, [], proceeds: 0, floor: nil)
        #expect(unfloored.issue == nil && unfloored.floorShortfall == 0 && !unfloored.onlyFloorFails)
    }

    @Test func approvingAPrefixChecksStopsThenLostWorkThenOpenWork() throws {
        let game = try OrderTestRun.gate()
        let offers = Array(game.state.board.offers.prefix(3))
        try #require(offers.count == 3 && Set(offers.map(\.id)).count == 3)
        func leg(_ from: StationID, _ to: StationID) -> ScheduledLeg {
            ScheduledLeg(origin: from, destination: to, burn: .economy, departure: game.now, latestDeparture: game.now,
                         maximumSpend: 0)
        }
        let blocked = CommandRejection(.unavailableRoute, "Out of range.")

        // A flagged stop ends the approvable legs; a prefix through it reports it.
        let flagged = ItineraryQuote(quotedAt: game.now, stops: [
            stop(at: 0, port: mars, leg: leg(ceres, mars)),
            stop(at: 1, port: vesta, issue: blocked, leg: leg(mars, vesta)),
            stop(at: 2, port: mars, leg: leg(vesta, mars)),
        ], commitments: [])
        #expect(flagged.legs.count == 1 && flagged.issue == blocked)
        #expect(flagged.authorizationIssue(forFirst: 1) == nil)
        #expect(flagged.authorizationIssue(forFirst: 2) == blocked)
        #expect(flagged.authorizationIssue(forFirst: 4) == blocked)
        let none = try #require(flagged.authorizationIssue(forFirst: 0))
        #expect(none.reason == .invalidState && none.message == "Approve between one and 3 stops.")

        // Lost work signed in the prefix is reported before open work, even
        // when the open job is listed first. A later stop's own job never
        // blocks an approval that stops before it.
        let clear = [stop(at: 0, port: mars, leg: leg(ceres, mars)), stop(at: 1, port: vesta, leg: leg(mars, vesta)),
                     stop(at: 2, port: mars, leg: leg(vesta, mars))]
        let work = ItineraryQuote(quotedAt: game.now, stops: clear, commitments: [
            commitment(offers[0], signedAt: 0, .undelivered),
            commitment(offers[1], signedAt: 1, .missed),
            commitment(offers[2], signedAt: 2, .undelivered),
        ])
        #expect(work.issue?.reason == .offerUnavailable)
        #expect(work.authorizationIssue(forFirst: 1)?.reason == .offerUnavailable)
        #expect(work.authorizationIssue(forFirst: 1)?.message.contains(offers[0].lane.name) == true)
        #expect(work.authorizationIssue(forFirst: 2)?.reason == .deadlineMissed)
        #expect(work.authorizationIssue(forFirst: 2)?.message.contains(offers[1].lane.name) == true)
        let later = ItineraryQuote(quotedAt: game.now, stops: clear, commitments: [
            commitment(offers[1], signedAt: 2, .missed),
            commitment(offers[2], signedAt: 2, .undelivered),
        ])
        #expect(later.authorizationIssue(forFirst: 2) == nil)
        #expect(later.authorizationIssue(forFirst: 3)?.reason == .deadlineMissed)

        // Work already aboard: lost blocks every prefix; carried on or
        // delivered never does.
        let aboard = ItineraryQuote(quotedAt: game.now, stops: clear, commitments: [
            commitment(offers[0], signedAt: nil, .aboard),
            commitment(offers[1], signedAt: 0, .delivered(stop: 1)),
        ])
        #expect(aboard.issue == nil && (1...3).allSatisfy { aboard.authorizationIssue(forFirst: $0) == nil })
        let late = ItineraryQuote(quotedAt: game.now, stops: clear, commitments: [commitment(offers[0], signedAt: nil, .missed)])
        #expect(late.issue?.reason == .deadlineMissed)
        #expect((1...3).allSatisfy { late.authorizationIssue(forFirst: $0)?.reason == .deadlineMissed })
    }

    @Test func theSavedPlanKeepsItsWireShape() throws {
        let units = CargoDisposal(selling: [machinery: 1])
        var stop = ItineraryStop(port: mars, burn: .express, waitSeconds: 3_600,
                                 purchases: [PurchaseLimit(item: water, quantity: 2, unitCeiling: 30)],
                                 maximumSpend: 500, fuelReserve: 3, response: .flexible(days: 2), departure: .window)
        stop.sell(units, floor: 20)
        let plan = VoyageItinerary(origin: ceres, stops: [stop, ItineraryStop(port: vesta)], readyAt: .zero.addingDays(13))
        try plan.validate()
        let encoded = try json(plan)
        #expect(Set(encoded.keys) == ["origin", "stops", "readyAt", "nextKey"])
        let stops = try #require(encoded["stops"] as? [[String: Any]])
        #expect(Set(stops[0].keys) == ["key", "port", "burn", "waitSeconds", "departure", "through", "purchases",
                                        "maximumSpend", "fuelReserve", "minimumSpotProceeds", "spareCargo", "response"])
        // Unset work, limits and choices are left out, not written as null.
        #expect(Set(stops[1].keys) == ["key", "port", "burn", "waitSeconds", "through", "purchases", "fuelReserve"])
        #expect(stops.map { $0["key"] as? Int } == [1, 2] && encoded["nextKey"] as? Int == 3)
        #expect(stops[0]["departure"] as? String == "window" && stops[0]["port"] as? String == mars.rawValue)
        let decoded = try JSONDecoder().decode(VoyageItinerary.self, from: JSONEncoder().encode(plan))
        #expect(decoded == plan && decoded.stops[0].disposition == .sellUnits(units))

        // A stop saved before departures, responses and per-stop sales.
        var old = stops[0]
        for key in ["departure", "response", "spareCargo"] { old.removeValue(forKey: key) }
        let legacy = try JSONDecoder().decode(ItineraryStop.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(legacy.key == 1 && legacy.departure == nil && legacy.response == nil && legacy.spareCargo == nil)
        #expect(legacy.disposition == .sell && legacy.minimumSpotProceeds == 20)
        try VoyageItinerary(origin: ceres, stops: [legacy]).validate()
    }

    @Test func anApprovedSavedPlanReloadedInFlightSettlesAsForecast() throws {
        var game = try OrderTestRun.gate()
        let plan = try game.gatePlan()
        try game.send(.editVoyagePlan(plan, ship: game.ship, revision: 0))
        let quote = game.quote(plan)
        #expect(quote.issue == nil && quote.legs.count == 2)
        let promise = try #require(quote.commitments.first)
        #expect(quote.commitments.count == 1 && promise.status == .delivered(stop: 1) && promise.payment > 0)
        let opening = game.state

        // Only the revision the captain reviewed can be approved.
        game.reject(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision + 1))
        game.reject(.approveVoyagePlan(ship: game.ship, legs: 3, revision: game.revision))
        #expect(quote.stops[0].departsNow)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 2, revision: game.revision))
        let flight = try #require(game.state.activeJourney)
        let saved = try #require(game.state.voyagePlan(for: game.ship))
        #expect(flight.destination == mars && saved.launched == flight.id && game.state.lockedStops(for: game.ship) == 2)
        let id = Consignment.id(for: try #require(plan.stops[0].through.first))
        #expect(game.state.player.ownedShips[game.ship]?.signedQuantity(id) == 6)
        // Approved stops stay locked; the plan is not edited around them.
        game.reject(.editVoyagePlan(nil, ship: game.ship, revision: game.revision))

        // A reload in flight keeps the launch mark, the lock and the orders.
        var reloaded = game
        reloaded.state = try game.reloaded()
        #expect(reloaded.state == game.state)
        #expect(reloaded.state.voyagePlan(for: game.ship)?.launched == flight.id)
        #expect(reloaded.state.lockedStops(for: game.ship) == 2)

        let end = try #require(quote.stops.last?.arrival)
        for run in [game, reloaded] {
            var run = run
            try run.send(.advanceTime(to: end))
            #expect(run.state.activeJourney == nil && run.state.player.currentStation == vesta)
            #expect(run.state.ledger.voyages.prefix(2).reversed() == quote.stops.compactMap(\.projection?.receipt))
            #expect(run.state.ledger.latest?.throughPayment == promise.payment)
            #expect(run.state.player.credits == quote.stops.last?.cash)
            #expect(run.state.outcome(of: id)?.kind == .delivered)
            #expect(run.state.voyagePlan(for: run.ship) == nil && run.state.orders.active == nil)
            // Only the Vesta crossing earns: the Mars leg carries no paying work.
            #expect(run.state.ledger.paidTrips == opening.ledger.paidTrips + 1)
            #expect(run.state.ledger.completedJobs == opening.ledger.completedJobs + 1)
        }
    }
}
