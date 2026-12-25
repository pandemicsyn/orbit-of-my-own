import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

// Mac playtest, reproducible: Under My Own Name, world seed 31, the Pipit
// docked at Ceres on day 12. Sell the starter Machinery and both Water.
// Approve freight-only standing orders on the circuit Ceres → Vesta → Mars
// → Ceres, 6 flights, spend ≤ 3,000 cr per stop, keep 100 cr, no fuel
// reserve, minimum net 1 cr, wait 10 days, service on, and an empty-leg
// allowance of 2,000 cr. Mars has no qualifying freight back to Ceres on
// day 61, so flight 3 flies empty (286 cr of tank fuel, no cash out) on
// the evidence of 624 cr of water to Vesta, which flight 4 then flies.
// Flight 6 finds nothing at Mars again and, with no paying flight left to
// follow an empty hop, waits and stops as before.

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let callisto = StationID(rawValue: "station.callisto-freeport")

private typealias JSON = [String: Any]

private struct RepositionClock: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

/// Under My Own Name on world 31, docked at Ceres on day 12 in the Pipit
/// with the starter Machinery and Water sold: 2,415 cr.
private func atCeres() throws -> OrderTestRun {
    var game = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
    let cargo = game.state.player.boardedShip?.cargo.sorted { $0.key.rawValue < $1.key.rawValue } ?? []
    for (item, quantity) in cargo {
        try game.send(.sell(commodity: item, quantity: quantity, station: ceres, ship: game.ship))
    }
    #expect(game.now == .zero.addingDays(12) && game.state.player.credits == 2_415)
    return game
}

/// The playtest circuit: Ceres → Vesta → Mars → Ceres.
private func roadmap(budget: Int? = 2_000, trips: Int = 6) -> StandingOrders {
    StandingOrders(home: ceres, circuitStops: [vesta, mars], work: .freight, trips: trips, maximumSpend: 3_000,
                   cashReserve: 100, fuelReserve: 0, minimumNet: 1, waitDays: 10, service: true, repositionBudget: budget)
}

/// Ceres → Mars → Vesta → Ceres: nothing to Mars on day 12, so it opens empty.
private func opensEmpty(budget: Int? = 2_000, trips: Int = 6, minimumNet: Int = 1, spend: Int = 3_000,
                        reserve: Int = 100, fuel: Int = 0, waitDays: Int = 10) -> StandingOrders {
    StandingOrders(home: ceres, circuitStops: [mars, vesta], work: .freight, trips: trips, maximumSpend: spend,
                   cashReserve: reserve, fuelReserve: fuel, minimumNet: minimumNet, waitDays: waitDays, service: true,
                   repositionBudget: budget)
}

/// The two-port line Ceres ↔ Callisto for market goods.
private func callistoLine(budget: Int? = 3_000) -> StandingOrders {
    StandingOrders(home: ceres, otherPort: callisto, work: .market, trips: 8, maximumSpend: 3_000, cashReserve: 100,
                   fuelReserve: 0, minimumNet: 1, waitDays: 10, service: true, repositionBudget: budget)
}

private extension OrderTestRun {
    /// Step the scheduler until the orders end.
    mutating func flyAll(limit: Int = 400) throws {
        for _ in 0..<limit {
            guard state.orders.active != nil, let step = state.schedule.nextBoundary else { return }
            try send(.advanceTime(to: step))
        }
        Issue.record("The orders did not end.")
    }

    /// Step until the running line is flying its recorded empty hop.
    mutating func flyUntilEmptyHop(limit: Int = 200) throws -> ActiveJourney {
        for _ in 0..<limit {
            if let flight = state.activeJourney, state.orders.standing?.fliesEmpty(flight, run: state.orders.active?.index ?? -1) == true {
                return flight
            }
            guard state.orders.active != nil, let step = state.schedule.nextBoundary else { break }
            try send(.advanceTime(to: step))
        }
        throw CommandRejection(.invalidState, "No empty hop flew.")
    }
}

private func orderEntries(_ state: GameState) -> [OrderEntry] {
    state.orders.entries.reversed().filter { $0.kind != .price }
}

/// No two departures in a row are empty hops.
private func expectNoConsecutiveEmpties(_ state: GameState, sourceLocation: SourceLocation = #_sourceLocation) {
    let departures = orderEntries(state).filter { $0.kind == .departed }
    for (a, b) in zip(departures, departures.dropFirst()) {
        #expect(a.emptyLeg == nil || b.emptyLeg == nil, "Consecutive empty hops", sourceLocation: sourceLocation)
    }
}

/// Whether the next order entry is what the preview chose.
private func expect(_ entry: OrderEntry?, follows preview: StandingFirstFlight, sourceLocation: SourceLocation = #_sourceLocation) {
    guard let entry else { Issue.record("No entry", sourceLocation: sourceLocation); return }
    switch preview {
    case .load(let choice):
        let quote = choice.quote
        #expect(entry.kind == .departed && entry.emptyLeg == nil, sourceLocation: sourceLocation)
        if case .departed(_, let destination, let net)? = entry.flight {
            #expect(destination == quote.plan.destination && net == quote.net, sourceLocation: sourceLocation)
        } else { Issue.record("Not a departure", sourceLocation: sourceLocation) }
    case .empty(let quote):
        #expect(entry.kind == .departed, sourceLocation: sourceLocation)
        #expect(entry.emptyLeg?.cost == quote.cost && entry.emptyLeg?.charged == quote.charge
                    && entry.emptyLeg?.outlay == quote.outlay && entry.emptyLeg?.allowanceLeft == quote.allowanceLeft,
                sourceLocation: sourceLocation)
        if case .departed(_, let destination, let net)? = entry.flight {
            #expect(destination == quote.destination && net == -quote.cost, sourceLocation: sourceLocation)
        } else { Issue.record("Not a departure", sourceLocation: sourceLocation) }
        #expect(entry.credits == -quote.outlay, sourceLocation: sourceLocation)
    case .none:
        #expect(entry.kind == .waiting || entry.kind == .stopped, sourceLocation: sourceLocation)
        #expect(entry.emptyLeg == nil, sourceLocation: sourceLocation)
    }
}

/// `state` saved and reloaded `seconds` of real time later.
private func reconcile(_ state: GameState, catalog: GameCatalog, after seconds: Int64) throws -> OfflineReconciliationSummary {
    let save = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
    let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(save))
    #expect(copy == save)
    return try OfflineReconciler(clock: RepositionClock(seconds: seconds)).reconcile(copy, catalog: catalog, commandHandler: engine)
}

/// `state` saved, its orders edited as JSON, and loaded with every check.
private func restoredEditing(_ state: GameState, catalog: GameCatalog, _ edit: (inout JSON) throws -> Void) throws -> GameState {
    let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
    var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as? JSON)
    var saved = try #require(root["state"] as? JSON)
    var orders = try #require(saved["savedOrders"] as? JSON)
    try edit(&orders)
    saved["savedOrders"] = orders
    root["state"] = saved
    let data = try JSONSerialization.data(withJSONObject: root)
    return try JSONDecoder().decode(SaveEnvelope.self, from: data).state.restored(in: catalog)
}

/// Every value under `key`, anywhere below `json`, replaced (nil removes).
private func replacing(_ key: String, with value: Any?, in json: Any) -> Any {
    if var object = json as? JSON {
        for (name, child) in object { object[name] = replacing(key, with: value, in: child) }
        if object[key] != nil { object[key] = value }
        return object
    }
    if let array = json as? [Any] { return array.map { replacing(key, with: value, in: $0) } }
    return json
}

private func refusesRestore(_ state: GameState, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(throws: (any Error).self, sourceLocation: sourceLocation) { try state.checkOrders(catalog: GameContent.newCareer.catalog) }
}

struct StandingRepositioningTests {
    @Test func theRoadmapCircuitFliesOneEmptyHopOnEvidenceAndPreviewsEveryBerth() throws {
        var game = try atCeres()
        let line = roadmap()
        let wallet = game.state.player.credits
        // Each fresh berth: the preview and the dispatch choose the same flight.
        var previews = [try planner.standingFirstFlight(line, from: game.state, catalog: game.catalog)]
        try game.send(.schedule(.standing(line), ship: game.ship))
        var checked = 0
        for _ in 0..<100 {
            guard let run = game.state.orders.active else { break }
            if let flight = game.state.activeJourney, case .flying = run.phase {
                var docked = game.state
                _ = try docked.advanceTravel(to: flight.arrivesAt, catalog: game.catalog)
                try engine.processOrder(run, after: flight, in: &docked, catalog: game.catalog)
                let landed = docked.orders.latest?.id ?? 0
                try game.send(.advanceTime(to: flight.arrivesAt))
                guard docked.orders.active != nil else { break }
                let preview = try planner.standingFirstFlight(line, from: docked, catalog: game.catalog)
                expect(game.state.orders.entries.first { $0.id == landed + 1 }, follows: preview)
                previews.append(preview)
                checked += 1
            } else {
                try game.send(.advanceTime(to: #require(game.state.schedule.nextBoundary)))
            }
        }
        expect(orderEntries(game.state).first { $0.kind == .departed }, follows: previews[0])
        #expect(checked == 5)
        guard case .empty(let hop) = previews[2] else { Issue.record("Flight 3 should fly empty"); return }
        #expect(hop.origin == mars && hop.destination == ceres && hop.burn == .economy)
        #expect(hop.fuelBurned == 286 && hop.fuelBought == 0 && hop.serviceCost == 0 && hop.fees == 0)
        #expect(hop.cost == 286 && hop.outlay == 0 && hop.charge == 286 && hop.allowance == 2_000 && hop.allowanceLeft == 1_714)
        #expect(hop.onward.destination == vesta && hop.onward.net == 624 && hop.onward.netAfterEmpty == 338)
        #expect(hop.uncertainty.contains(.forecastOnly))
        // Recheck at the landing: the real board pays what the evidence saw.
        guard case .load(let onward) = previews[3] else { Issue.record("Flight 4 should pay"); return }
        #expect(onward.quote.plan.destination == vesta && onward.quote.net == 624 && onward.weighing == nil)
        guard case .none(let shortfall, let why) = previews[5] else { Issue.record("Flight 6 has nothing"); return }
        #expect(why == .lastFlight(remaining: 1))
        #expect(shortfall == .noEligibleLoad(destination: ceres, budget: 3_000, fuelReserve: 0))

        let summary = try #require(game.state.orders.standing)
        let record = try #require(summary.repositioning)
        #expect(record.departures == 1 && record.landings == 1 && record.charged == 286 && record.cost == 286)
        #expect(record.outlay == 0 && record.service == 0 && record.last?.flight == 3 && record.last?.landed == true)
        #expect(summary.repositionAllowanceLeft == 1_714 && record.remaining(of: line) == 1_714)
        // The hop is one of the line's flights, landed once and empty once.
        #expect(summary.arrived == 5 && summary.activity?.landings.empty == 1 && summary.activity?.landings.total == 5)
        #expect(summary.end?.kind == .stopped)
        let entries = orderEntries(game.state)
        let arrivals = entries.filter { $0.kind == .arrived }
        #expect(arrivals.compactMap(\.realizedNet) == [827, 791, -286, 624 + 190, 1_036])
        #expect(summary.net == 827 + 791 - 286 + 624 + 1_036)
        #expect(entries.filter { $0.emptyLeg != nil }.map(\.kind) == [.departed, .arrived])
        // Profit and cash reconcile with the wallet and the order account.
        let totals = try #require(game.state.orders.account?.totals)
        #expect(totals.net == summary.net && totals.service == summary.serviceCost && summary.serviceCost == 190)
        #expect(totals.cashChange == summary.cashChange && game.state.player.credits - wallet == summary.cashChange)
        #expect(totals.departures == 5 && totals.landings == 5)
        expectNoConsecutiveEmpties(game.state)
    }

    @Test func anOpeningHopFliesAsPreviewedAndTheGoalAndFlightCountStillEnd() throws {
        let start = try atCeres()
        guard case .empty(let hop) = try planner.standingFirstFlight(opensEmpty(), from: start.state, catalog: start.catalog) else {
            Issue.record("Ceres → Mars should open empty"); return
        }
        #expect(hop.cost == 378 && hop.charge == 378 && hop.outlay == 0 && hop.onward.net == 740 && hop.onward.destination == vesta)
        #expect(try planner.standingReposition(opensEmpty(), from: start.state, catalog: start.catalog).isEmpty)
        // Without an allowance the same terms wait, as they always have.
        guard case .none(_, nil) = try planner.standingFirstFlight(opensEmpty(budget: nil), from: start.state, catalog: start.catalog) else {
            Issue.record("No allowance, no hop"); return
        }

        // Two flights: one empty, one paying, then complete.
        var two = start
        try two.send(.schedule(.standing(opensEmpty(trips: 2)), ship: two.ship))
        try two.flyAll()
        let pair = orderEntries(two.state)
        #expect(pair.map(\.kind) == [.approved, .departed, .arrived, .departed, .arrived])
        #expect(pair[1].emptyLeg != nil && pair[3].emptyLeg == nil && pair[1].date == start.now)
        #expect(pair[2].date == pair[3].date, "The landing and the paying departure share one instant")
        #expect(two.state.orders.standing?.end?.reason == .flightsComplete(2) && two.state.orders.standing?.arrived == 2)
        #expect(two.state.player.currentStation == vesta)

        // A savings stop reached on the paying flight after the hop ends there.
        var goal = start
        var terms = opensEmpty()
        terms.stopAtCash = start.state.player.credits + 300
        try goal.send(.schedule(.standing(terms), ship: goal.ship))
        try goal.flyAll()
        let summary = try #require(goal.state.orders.standing)
        #expect(summary.arrived == 2 && summary.repositioning?.departures == 1)
        if case .cashTarget(_, let target)? = summary.end?.reason { #expect(target == terms.stopAtCash) } else {
            Issue.record("The line should stop at its cash target")
        }
    }

    @Test func allowanceFloorCapAndReservesRefuseBeforeAnythingMoves() throws {
        let start = try atCeres()
        func declined(_ line: StandingOrders, from game: OrderTestRun) throws -> RepositionDecline? {
            if case .none(_, let why) = try planner.standingFirstFlight(line, from: game.state, catalog: game.catalog) { return why }
            return nil
        }
        // One credit short of the charge.
        #expect(try declined(opensEmpty(budget: 377), from: start) == .overAllowance(charge: 378, remaining: 377))
        var exact = start
        try exact.send(.schedule(.standing(opensEmpty(budget: 378)), ship: exact.ship))
        #expect(exact.state.orders.latest?.emptyLeg?.allowanceLeft == 0)
        // The onward load must clear the floor after paying for the hop.
        #expect(try declined(opensEmpty(minimumNet: 363), from: start)
            == .onwardBelowFloor(onwardNet: 740, emptyCost: 378, floor: 363))
        var floor = start
        try floor.send(.schedule(.standing(opensEmpty(minimumNet: 362)), ship: floor.ship))
        #expect(floor.state.orders.latest?.emptyLeg != nil)

        // Refused: waits, then stops, naming why; nothing is spent or flown.
        var short = start
        let before = short.state.player
        try short.send(.schedule(.standing(opensEmpty(budget: 377)), ship: short.ship))
        let wait = try #require(short.state.orders.latest)
        #expect(wait.kind == .waiting && wait.emptyLeg == nil && wait.credits == 0)
        #expect(wait.message.contains("No empty hop: An empty hop would use 378 cr of the 377 cr allowance left."))
        #expect(short.state.player == before && !short.state.isTravelling)
        try short.flyAll()
        #expect(short.state.orders.standing?.end?.kind == .stopped && short.state.orders.standing?.repositioning == nil)

        // An empty tank: the hop must buy its fuel, so the cap and protected
        // cash bind, and the charge is the larger outlay.
        var dry = start
        dry.state.player.ownedShips[dry.ship]?.fuel = 0
        guard case .empty(let pumped) = try planner.standingFirstFlight(opensEmpty(fuel: 3), from: dry.state, catalog: dry.catalog) else {
            Issue.record("A dry tank can still fly empty"); return
        }
        #expect(pumped.fuelBought > 0 && pumped.outlay == pumped.fuelBought && pumped.outlay > pumped.cost)
        #expect(pumped.charge == pumped.outlay && pumped.fuelBurned == pumped.cost)
        #expect(try declined(opensEmpty(spend: pumped.outlay - 1, fuel: 3), from: dry)
            == .overCap(outlay: pumped.outlay, cap: pumped.outlay - 1))
        let protected = dry.state.player.credits - pumped.outlay + 1
        #expect(try declined(opensEmpty(reserve: protected, fuel: 3), from: dry)
            == .cashReserve(outlay: pumped.outlay, available: pumped.outlay - 1))
        #expect(try declined(opensEmpty(budget: pumped.outlay - 1, fuel: 3), from: dry)
            == .overAllowance(charge: pumped.outlay, remaining: pumped.outlay - 1))
        var flown = dry
        try flown.send(.schedule(.standing(opensEmpty(fuel: 3)), ship: flown.ship))
        let flight = try #require(flown.state.activeJourney)
        #expect(flight.projectedArrivalFuel >= 3 && flown.state.player.credits == dry.state.player.credits - pumped.outlay)
        let record = try #require(flown.state.orders.standing?.repositioning)
        #expect(record.charged == pumped.outlay && record.cost == pumped.cost && record.outlay == pumped.outlay)
    }

    @Test func serviceBeforeAHopIsPaidOnceAndCountedInItsCost() throws {
        var game = try atCeres()
        game.state.player.ownedShips[game.ship]?.condition = 88
        let repair = try game.state.serviceQuote(for: game.ship, catalog: game.catalog).cost
        #expect(repair > 0)
        let first = try planner.standingFirstFlight(opensEmpty(), from: game.state, catalog: game.catalog)
        guard case .empty(let hop) = first else { Issue.record("Should fly empty after service: \(first)"); return }
        #expect(hop.serviceCost == repair && hop.cost == hop.fuelBurned + repair && hop.outlay == hop.fuelBought + repair)
        let wallet = game.state.player.credits
        try game.send(.schedule(.standing(opensEmpty()), ship: game.ship))
        let departure = try #require(game.state.orders.latest)
        #expect(departure.money?.service == repair && departure.credits == -hop.outlay)
        #expect(game.state.player.credits == wallet - hop.outlay)
        #expect(game.state.player.ownedShips[game.ship]?.condition == 100)
        let summary = try #require(game.state.orders.standing)
        #expect(summary.serviceCost == repair && summary.currentService == repair && summary.net == -repair)
        #expect(summary.repositioning?.service == repair && summary.repositioning?.cost == hop.cost)
        try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
        let landed = try #require(orderEntries(game.state).first { $0.kind == .arrived })
        #expect(landed.emptyLeg != nil && landed.realizedNet == -hop.fuelBurned)
        #expect(landed.message.contains("Net \(-hop.cost) cr."))
        let after = try #require(game.state.orders.standing)
        // Service once: in the summary's service, and in net once.
        #expect(after.serviceCost == repair && after.repositioning?.service == repair)
        let totals = try #require(game.state.orders.account?.totals)
        #expect(totals.service == repair)
        let paid = orderEntries(game.state).filter { $0.kind == .departed }.dropFirst().compactMap(\.money?.service)
        #expect(paid.allSatisfy { $0 == 0 })
        #expect(after.net == -hop.cost + (orderEntries(game.state).filter { $0.kind == .arrived }.dropFirst().compactMap(\.realizedNet).reduce(0, +))
            - paid.reduce(0, +))
    }

    @Test func twoEmptyHopsNeverFollowEachOther() throws {
        // A real two-port line flies two hops, never in a row.
        var line = try atCeres()
        try line.send(.schedule(.standing(callistoLine()), ship: line.ship))
        try line.flyAll()
        let record = try #require(line.state.orders.standing?.repositioning)
        #expect(record.departures == 2 && record.landings == 2 && record.charged == 560)
        #expect(record.outlay == 14 && record.cost == 560)
        expectNoConsecutiveEmpties(line.state)

        // Right after a hop lands, with the real board bare, the line waits
        // rather than flying empty again, across reloads and time away.
        var game = try atCeres()
        try game.send(.schedule(.standing(opensEmpty(waitDays: 0)), ship: game.ship))
        let hop = try #require(game.state.activeJourney)
        var docked = game.state
        _ = try docked.advanceTravel(to: hop.arrivesAt, catalog: game.catalog)
        try engine.processOrder(try #require(docked.orders.active), after: hop, in: &docked, catalog: game.catalog)
        docked.board = FreightBoard()
        let run = try #require(docked.orders.active)
        #expect(run.index == 1 && docked.orders.standing?.repositioning?.last?.flight == 1)
        guard case .none(_, let why) = try planner.standingFirstFlight(opensEmpty(waitDays: 0), from: docked, catalog: game.catalog) else {
            Issue.record("A bare board after a hop should find nothing"); return
        }
        #expect(why == .afterEmptyLeg)
        let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: docked, catalog: game.catalog)
        let reloaded = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(envelope)).state.restored(in: game.catalog)
        guard case .none(_, .afterEmptyLeg?) = try planner.standingFirstFlight(opensEmpty(waitDays: 0), from: reloaded, catalog: game.catalog) else {
            Issue.record("A reload keeps the last hop"); return
        }
        try engine.processOrder(run, after: nil, in: &docked, catalog: game.catalog)
        let stop = try #require(docked.orders.latest)
        #expect(stop.kind == .stopped && stop.message.contains("No empty hop: The last flight was already empty."))
        #expect(docked.orders.standing?.repositioning?.departures == 1)
        try docked.checkOrders(catalog: game.catalog)

        // The rule in its own terms.
        let context = RepositionContext(run: 1, remaining: 2_000, previousEmpty: true, end: game.now.addingDays(18_250))
        let search = try planner.standingDepartures(opensEmpty(), from: docked, catalog: game.catalog)
        if case .declined(let reason) = planner.emptyLeg(opensEmpty(), context: context, search: search, from: docked, catalog: game.catalog) {
            #expect(reason == .afterEmptyLeg)
        } else { Issue.record("Consecutive hop allowed") }
    }

    @Test func termsValidateAndOldLinesKeepTheirShape() throws {
        let game = try atCeres()
        let catalog = game.catalog
        var open = StandingOrders(home: ceres, maximumSpend: 500, cashReserve: 10)
        open.repositionBudget = 100
        var single = roadmap(trips: 1)
        single.repositionBudget = 100
        let bad = [open, single, roadmap(budget: 0), roadmap(budget: -5)]
        for line in bad {
            #expect(throws: CommandRejection.self) { try line.validate(in: catalog) }
            game.reject(.schedule(.standing(line), ship: game.ship))
            #expect(game.state.standingApprovalIssue(line, ship: game.ship, catalog: catalog) != nil)
            game.reject(.saveStandingPreset(line, name: "Empty", replacing: nil))
        }
        try roadmap(trips: 2).validate(in: catalog)
        // Old lines save exactly what they always did.
        for line in [roadmap(budget: nil), StandingOrders(home: ceres, otherPort: vesta, maximumSpend: 500, cashReserve: 10)] {
            let data = try JSONEncoder().encode(line)
            let keys = try #require(JSONSerialization.jsonObject(with: data) as? JSON).keys
            #expect(!keys.contains("repositionBudget"))
            #expect(try JSONDecoder().decode(StandingOrders.self, from: data) == line)
        }
        let saved = try JSONEncoder().encode(roadmap())
        #expect(try JSONDecoder().decode(StandingOrders.self, from: saved) == roadmap())
        // A strategy keeps the allowance; loading it approves nothing.
        var keep = game
        try keep.send(.saveStandingPreset(roadmap(), name: "Empty Mars", replacing: nil))
        #expect(keep.state.standingPresets.first?.orders.repositionBudget == 2_000 && keep.state.orders.active == nil)

        // A line without an allowance runs, logs and saves as before.
        var plain = game
        try plain.send(.schedule(.standing(roadmap(budget: nil)), ship: plain.ship))
        try plain.flyAll()
        var budgeted = game
        try budgeted.send(.schedule(.standing(roadmap()), ship: budgeted.ship))
        try budgeted.flyAll()
        let before = orderEntries(plain.state), after = orderEntries(budgeted.state)
        #expect(!before[0].message.contains("empty") && after[0].message.hasSuffix(" Fly empty for up to 2000 cr in all."))
        // Identical until the moment the plain line finds nothing at Mars.
        #expect(Array(before.dropFirst().prefix(4)).map(\.message) == Array(after.dropFirst().prefix(4)).map(\.message))
        #expect(before[5].kind == .waiting && !before[5].message.contains("empty hop") && after[5].emptyLeg != nil)
        #expect(before.allSatisfy { $0.emptyLeg == nil } && plain.state.orders.standing?.repositioning == nil)
        let data = try JSONEncoder().encode(plain.state.orders)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains("repositionBudget") && !text.contains("repositioning") && !text.contains("emptyLeg"))
    }

    @Test func theHorizonAndTheLastFlightBoundAHop() throws {
        let game = try atCeres()
        let line = opensEmpty()
        let search = try planner.standingDepartures(line, from: game.state, catalog: game.catalog)
        guard case .empty(let hop) = try planner.standingFirstFlight(line, from: game.state, catalog: game.catalog) else {
            Issue.record("Should open empty"); return
        }
        func check(_ context: RepositionContext) -> RepositionDecline? {
            if case .declined(let why) = planner.emptyLeg(line, context: context, search: search, from: game.state, catalog: game.catalog) {
                return why
            }
            return nil
        }
        // The hop itself, then the onward load, must land inside the 50-year authorization.
        let early = check(RepositionContext(run: 0, remaining: 2_000, previousEmpty: false, end: game.now))
        if case .noFlight? = early {} else { Issue.record("A hop past the horizon flew: \(String(describing: early))") }
        #expect(check(RepositionContext(run: 0, remaining: 2_000, previousEmpty: false, end: hop.arrives)) == .onwardBeyondHorizon)
        // Short of that, only a burn whose onward load still lands in time may fly.
        let tight = hop.onward.arrives.addingDays(-1)
        switch planner.emptyLeg(line, context: RepositionContext(run: 0, remaining: 2_000, previousEmpty: false, end: tight),
                                search: search, from: game.state, catalog: game.catalog) {
        case .empty(let other): #expect(other.burn != hop.burn && other.onward.arrives <= tight && other.arrives <= tight)
        case .declined(let why): #expect(why == .onwardBeyondHorizon)
        }
        #expect(check(RepositionContext(run: 0, remaining: 2_000, previousEmpty: false, end: hop.onward.arrives)) == nil)
        // At least two flights must remain: the hop and the paying flight.
        #expect(check(RepositionContext(run: 5, remaining: 2_000, previousEmpty: false, end: hop.onward.arrives)) == .lastFlight(remaining: 1))
        #expect(check(RepositionContext(run: 4, remaining: 2_000, previousEmpty: false, end: hop.onward.arrives)) == nil)
        // Signed work aboard keeps the line from flying empty.
        var loaded = game.state
        loaded.player.ownedShips[game.ship]?.lots = [CargoLot(commodity: CommodityID(rawValue: "commodity.water"), quantity: 1, unitCost: 1)]
        let ready = RepositionContext(run: 0, remaining: 2_000, previousEmpty: false, end: hop.onward.arrives)
        if case .declined(let why) = planner.emptyLeg(line, context: ready, search: search, from: loaded, catalog: game.catalog) {
            #expect(why == .holdNotEmpty)
        } else { Issue.record("A loaded ship flew empty") }
        // A load that qualifies always wins.
        let paying = try planner.standingDepartures(roadmap(), from: game.state, catalog: game.catalog)
        if case .declined(let why) = planner.emptyLeg(roadmap(), context: ready, search: paying, from: game.state, catalog: game.catalog) {
            #expect(why == .loadQualifies)
        } else { Issue.record("Flew empty past a paying load") }
    }

    @Test func cancellingInFlightKeepsTheChargeAndTimeAwayMatchesTheForeground() throws {
        let start = try atCeres()
        // Cancelled during the hop: the allowance stays charged.
        var cancel = start
        try cancel.send(.schedule(.standing(roadmap()), ship: cancel.ship))
        let hop = try cancel.flyUntilEmptyHop()
        try cancel.send(.advanceTime(to: GameTime(elapsedSeconds: hop.departedAt.elapsedSeconds + 3_600)))
        try cancel.send(.cancelOrders)
        let ended = try #require(cancel.state.orders.standing)
        #expect(ended.end?.reason == .cancelled(inFlight: true) && ended.repositioning?.charged == 286)
        #expect(ended.repositioning?.last?.landed == false && ended.arrived == 2)
        if cancel.state.isPaused { try cancel.send(.setPaused(false)) }
        try cancel.send(.advanceTime(to: hop.arrivesAt))
        #expect(cancel.state.orders.standing == ended && !cancel.state.isTravelling)
        _ = try reconcile(cancel.state, catalog: cancel.catalog, after: 0)

        // A reload during the hop, overnight in short pieces, and in the
        // foreground all reach the same summary, log and wallet.
        var foreground = start
        try foreground.send(.schedule(.standing(roadmap()), ship: foreground.ship))
        _ = try foreground.flyUntilEmptyHop()
        let midHop = try reconcile(foreground.state, catalog: foreground.catalog, after: 0).state
        #expect(midHop.orders == foreground.state.orders && midHop.activeJourney == foreground.state.activeJourney)
        var split = midHop
        try foreground.flyAll()
        var reloads = 0
        while split.orders.active != nil {
            split = try reconcile(split, catalog: foreground.catalog, after: 7 * 60).state
            reloads += 1
            try #require(reloads < 500)
        }
        #expect(reloads > 2)
        #expect(split.orders.standing == foreground.state.orders.standing)
        #expect(split.orders.entries == foreground.state.orders.entries && split.player.credits == foreground.state.player.credits)
        #expect(split.orders.standing?.repositioning?.departures == 1)
        expectNoConsecutiveEmpties(split)

        var away = start
        try away.send(.schedule(.standing(roadmap()), ship: away.ship))
        let overnight = try reconcile(away.state, catalog: away.catalog, after: 30 * 24 * 3_600).state
        #expect(overnight.orders.standing == foreground.state.orders.standing)
        #expect(overnight.orders.entries == foreground.state.orders.entries)
    }

    @Test func tamperedSavesAreRefused() throws {
        var game = try atCeres()
        try game.send(.schedule(.standing(roadmap()), ship: game.ship))
        _ = try game.flyUntilEmptyHop()
        let flying = game.state
        try flying.checkOrders(catalog: game.catalog)
        #expect(try restoredEditing(flying, catalog: game.catalog) { _ in }.orders == flying.orders)

        func edited(_ state: GameState, _ change: (inout StandingRepositioning) -> Void) -> GameState {
            var copy = state
            if var record = copy.orders.standing?.repositioning {
                change(&record)
                copy.orders.standing?.repositioning = record
            }
            return copy
        }
        // The record is the authority for the hop in flight.
        var lost = flying
        lost.orders.standing?.repositioning = nil
        refusesRestore(lost)
        refusesRestore(edited(flying) { $0.charged = 2_001 })
        refusesRestore(edited(flying) { $0.charged = 285 })
        refusesRestore(edited(flying) { $0.departures = 2 })
        refusesRestore(edited(flying) { $0.landings = 1; $0.last?.landed = true })
        refusesRestore(edited(flying) { $0.cost = 0; $0.charged = 0 })
        refusesRestore(edited(flying) { $0.service = 5 })
        for leg in [
            StandingRepositioning.Leg(journey: flying.activeJourney!.id, flight: 2, origin: mars, destination: ceres,
                                      departed: flying.activeJourney!.departedAt, arrives: flying.activeJourney!.arrivesAt,
                                      fuelBurned: 286, fees: 0, service: 0, outlay: 0, charged: 286,
                                      onwardDestination: vesta, onwardNet: 624, landed: false),
            StandingRepositioning.Leg(journey: flying.activeJourney!.id, flight: 3, origin: vesta, destination: ceres,
                                      departed: flying.activeJourney!.departedAt, arrives: flying.activeJourney!.arrivesAt,
                                      fuelBurned: 286, fees: 0, service: 0, outlay: 0, charged: 286,
                                      onwardDestination: vesta, onwardNet: 624, landed: false),
            StandingRepositioning.Leg(journey: flying.activeJourney!.id, flight: 3, origin: mars, destination: ceres,
                                      departed: flying.activeJourney!.departedAt, arrives: flying.activeJourney!.arrivesAt,
                                      fuelBurned: 200, fees: 0, service: 0, outlay: 0, charged: 286,
                                      onwardDestination: vesta, onwardNet: 624, landed: false),
            StandingRepositioning.Leg(journey: flying.activeJourney!.id, flight: 3, origin: mars, destination: ceres,
                                      departed: flying.activeJourney!.departedAt, arrives: flying.activeJourney!.arrivesAt,
                                      fuelBurned: 286, fees: 0, service: 0, outlay: 0, charged: 286,
                                      onwardDestination: vesta, onwardNet: 200, landed: false),
        ] {
            refusesRestore(edited(flying) { $0.last = leg })
        }
        // Old orders: the allowance stripped from the terms, or the
        // permission kept while the hop's record is gone.
        #expect(throws: (any Error).self) {
            _ = try restoredEditing(flying, catalog: game.catalog) { orders in
                orders = try #require(replacing("repositionBudget", with: nil, in: orders) as? JSON)
            }
        }
        #expect(throws: (any Error).self) {
            _ = try restoredEditing(flying, catalog: game.catalog) { orders in
                orders = try #require(replacing("repositioning", with: nil, in: orders) as? JSON)
            }
        }
        #expect(throws: (any Error).self) {
            _ = try restoredEditing(flying, catalog: game.catalog) { orders in
                orders = try #require(replacing("repositionBudget", with: 100, in: orders) as? JSON)
            }
        }

        // Docked after the hop: the record still binds the next look.
        try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
        let docked = game.state
        try docked.checkOrders(catalog: game.catalog)
        refusesRestore(edited(docked) { $0.last?.landed = false; $0.landings = 0 })
        refusesRestore(edited(docked) { $0.landings = 0 })
        var forgot = docked
        forgot.orders.standing?.repositioning = nil
        refusesRestore(forgot)
        // A landed hop cannot be moved to an earlier flight that left the
        // same port, which would let the next berth fly empty again.
        var pair = try atCeres()
        try pair.send(.schedule(.standing(callistoLine()), ship: pair.ship))
        try pair.send(.advanceTime(to: pair.flyUntilEmptyHop().arrivesAt))
        try pair.send(.advanceTime(to: pair.state.schedule.nextBoundary ?? pair.now))
        try pair.send(.advanceTime(to: pair.flyUntilEmptyHop().arrivesAt))
        let paired = pair.state
        #expect(paired.orders.standing?.activity?.lastLanding?.journey == paired.orders.standing?.repositioning?.last?.journey)
        try paired.checkOrders(catalog: pair.catalog)
        let second = try #require(paired.orders.standing?.repositioning?.last)
        #expect(second.flight > 2 && second.landed)
        refusesRestore(edited(paired) { $0.last = $0.last.map { leg in
            .init(journey: leg.journey, flight: leg.flight - 2, origin: leg.origin, destination: leg.destination,
                  departed: leg.departed, arrives: leg.arrives, fuelBurned: leg.fuelBurned, fees: leg.fees,
                  service: leg.service, outlay: leg.outlay, charged: leg.charged,
                  onwardDestination: leg.onwardDestination, onwardNet: leg.onwardNet, landed: leg.landed)
        } })
        // Nor can a hop's cash be rewritten to charge the allowance less
        // than the log recorded, or past the per-departure cap.
        var dry = try atCeres()
        dry.state.player.ownedShips[dry.ship]?.fuel = 0
        try dry.send(.schedule(.standing(opensEmpty(budget: 5_000, fuel: 3)), ship: dry.ship))
        let pumped = dry.state
        let leg = try #require(pumped.orders.standing?.repositioning?.last)
        #expect(leg.outlay > leg.cost)
        try pumped.checkOrders(catalog: dry.catalog)
        func cheaper(outlay: Int) -> GameState {
            edited(pumped) { record in
                record.outlay = outlay
                record.charged = max(leg.cost, outlay)
                record.last = .init(journey: leg.journey, flight: leg.flight, origin: leg.origin, destination: leg.destination,
                                    departed: leg.departed, arrives: leg.arrives, fuelBurned: leg.fuelBurned, fees: leg.fees,
                                    service: leg.service, outlay: outlay, charged: max(leg.cost, outlay),
                                    onwardDestination: leg.onwardDestination, onwardNet: leg.onwardNet, landed: false)
            }
        }
        refusesRestore(cheaper(outlay: leg.service))
        refusesRestore(cheaper(outlay: 3_001))

        // A log entry can only mark an empty hop's departure or landing.
        #expect(throws: (any Error).self) {
            _ = try restoredEditing(docked, catalog: game.catalog) { orders in
                var entries = try #require(orders["entries"] as? [JSON])
                let index = try #require(entries.firstIndex { $0["kind"] as? String == "approved" })
                entries[index]["emptyLeg"] = ["journey": "x", "cost": 1, "outlay": 0, "charged": 1, "allowanceLeft": 0]
                orders["entries"] = entries
            }
        }
        #expect(throws: (any Error).self) {
            _ = try restoredEditing(docked, catalog: game.catalog) { orders in
                var entries = try #require(orders["entries"] as? [JSON])
                let index = try #require(entries.firstIndex { $0["emptyLeg"] != nil })
                var mark = try #require(entries[index]["emptyLeg"] as? JSON)
                mark["charged"] = 1
                entries[index]["emptyLeg"] = mark
                orders["entries"] = entries
            }
        }
    }
}

private extension StandingRepositionCheck {
    var isEmpty: Bool {
        if case .empty = self { return true }
        return false
    }
}

/// `line` with the next leg weighed or not.
private func weighing(_ line: StandingOrders, _ weighs: Bool) -> StandingOrders {
    var terms = line
    terms.weighsNextLeg = weighs
    return terms
}

private extension OrderTestRun {
    /// Approve `line` and fly it to the end, checking at every fresh berth
    /// that the preview chooses what the departure then does. Returns each
    /// berth's preview, the approval's first.
    mutating func flyPreviewing(_ line: StandingOrders, sourceLocation: SourceLocation = #_sourceLocation) throws -> [StandingFirstFlight] {
        var previews = [try planner.standingFirstFlight(line, from: state, catalog: catalog)]
        try send(.schedule(.standing(line), ship: ship))
        expect(orderEntries(state).first { $0.kind == .departed || $0.kind == .waiting || $0.kind == .stopped },
               follows: previews[0], sourceLocation: sourceLocation)
        for _ in 0..<400 {
            guard let run = state.orders.active else { return previews }
            if let flight = state.activeJourney, case .flying = run.phase {
                var docked = state
                _ = try docked.advanceTravel(to: flight.arrivesAt, catalog: catalog)
                try engine.processOrder(run, after: flight, in: &docked, catalog: catalog)
                let landed = docked.orders.latest?.id ?? 0
                try send(.advanceTime(to: flight.arrivesAt))
                guard docked.orders.active != nil else { continue }
                let preview = try planner.standingFirstFlight(line, from: docked, catalog: catalog)
                expect(state.orders.entries.first { $0.id == landed + 1 }, follows: preview, sourceLocation: sourceLocation)
                previews.append(preview)
            } else {
                try send(.advanceTime(to: #require(state.schedule.nextBoundary)))
            }
        }
        Issue.record("The orders did not end.", sourceLocation: sourceLocation)
        return previews
    }
}

/// The run's money adds up once: service in the summary, the account and
/// the departures alike; cash with the wallet.
private func expectBalanced(_ state: GameState, since wallet: Int, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let summary = try #require(state.orders.standing, sourceLocation: sourceLocation)
    let totals = try #require(state.orders.account?.totals, sourceLocation: sourceLocation)
    let departures = orderEntries(state).filter { $0.kind == .departed }
    let paid = departures.compactMap(\.money?.service).reduce(0, +)
    #expect(summary.serviceCost == paid && totals.service == paid, sourceLocation: sourceLocation)
    #expect(totals.net == summary.net && totals.cashChange == summary.cashChange, sourceLocation: sourceLocation)
    #expect(state.player.credits - wallet == summary.cashChange, sourceLocation: sourceLocation)
    let landed = orderEntries(state).filter { $0.kind == .arrived }
    #expect(summary.arrived == landed.count && totals.landings == landed.count, sourceLocation: sourceLocation)
    let hops = summary.repositioning
    #expect((hops?.departures ?? 0) == departures.filter { $0.emptyLeg != nil }.count, sourceLocation: sourceLocation)
    #expect((hops?.landings ?? 0) == landed.filter { $0.emptyLeg != nil }.count, sourceLocation: sourceLocation)
    #expect((hops?.landings ?? 0) == (summary.activity?.landings.empty ?? 0) || hops == nil, sourceLocation: sourceLocation)
    #expect(try state.checkOrders(catalog: GameContent.newCareer.catalog) == (), sourceLocation: sourceLocation)
    expectNoConsecutiveEmpties(state, sourceLocation: sourceLocation)
}

struct StandingRepositioningLookaheadTests {
    /// Weighing the next leg and flying empty are separate permissions:
    /// each on, off or both, on a circuit and a two-port line, opening
    /// with and without an affordable paying load.
    @Test(arguments: [false, true])
    func weighingAndTheAllowanceAreIndependent(weighs: Bool) throws {
        let start = try atCeres()
        let wallet = start.state.player.credits
        for (name, base) in [("circuit", roadmap()), ("opens empty", opensEmpty()), ("pair", callistoLine())] {
            let budgeted = weighing(base, weighs)
            var plain = weighing(base, weighs)
            plain.repositionBudget = nil
            var withHop = start, without = start
            let hopped = try withHop.flyPreviewing(budgeted)
            let waited = try without.flyPreviewing(plain)
            try expectBalanced(withHop.state, since: wallet)
            try expectBalanced(without.state, since: wallet)
            // Weighing reads only paying loads: a weighed line weighs each
            // load it flies with a flight after it, an unweighed one none.
            for preview in hopped + waited {
                guard case .load(let choice) = preview else { continue }
                #expect((choice.weighing != nil) == weighs, "\(name)")
            }
            // Without the allowance nothing flies empty and nothing is kept.
            #expect(without.state.orders.standing?.repositioning == nil, "\(name)")
            #expect(orderEntries(without.state).allSatisfy { $0.emptyLeg == nil && !$0.message.contains("mpty") }, "\(name)")
            #expect(!waited.contains { if case .empty = $0 { return true } else { return false } }, "\(name)")
            #expect(!waited.contains { if case .none(_, .some) = $0 { return true } else { return false } }, "\(name)")
            // With it, the runs agree until the first berth without a paying load.
            let a = orderEntries(withHop.state).dropFirst(), b = orderEntries(without.state).dropFirst()
            let split = try #require(a.firstIndex { $0.emptyLeg != nil }, "\(name) should fly empty")
            #expect(a[..<split].map(\.message) == b[..<split].map(\.message), "\(name)")
            #expect(b[split].kind == .waiting || b[split].kind == .stopped, "\(name)")
            // The circuit opens on a paying load, the others with none
            // affordable; every line meets both kinds of berth.
            switch (name, hopped[0]) {
            case ("circuit", .load), ("pair", .empty): break
            case ("opens empty", .empty(let hop)): #expect(hop.cost == 378 && hop.onward.net == 740)
            default: Issue.record("\(name) opened on \(hopped[0])")
            }
            #expect(hopped.contains { if case .load = $0 { return true } else { return false } }, "\(name)")
            #expect(hopped.contains { if case .empty = $0 { return true } else { return false } }, "\(name)")
        }
    }

    /// Weighing changes nothing about an empty hop: the same evidence,
    /// cost and charge, and the hop itself is never weighed.
    @Test func aWeighedLineQuotesTheSameEmptyHop() throws {
        let game = try atCeres()
        for base in [opensEmpty(), opensEmpty(trips: 2), opensEmpty(spend: 600)] {
            let one = try planner.standingFirstFlight(weighing(base, false), from: game.state, catalog: game.catalog)
            let two = try planner.standingFirstFlight(weighing(base, true), from: game.state, catalog: game.catalog)
            guard case .empty(let a) = one, case .empty(let b) = two else {
                #expect("\(one)" == "\(two)"); continue
            }
            #expect(a.leg == b.leg && a.cost == b.cost && a.charge == b.charge && a.outlay == b.outlay)
            #expect(a.onward.destination == b.onward.destination && a.onward.net == b.onward.net)
            #expect(a.onward.plan.offer?.id == b.onward.plan.offer?.id)
        }
        // And dispatch flies it on approval, serviced once.
        var flown = game
        flown.state.player.ownedShips[flown.ship]?.condition = 88
        let repair = try flown.state.serviceQuote(for: flown.ship, catalog: flown.catalog).cost
        guard case .empty(let hop) = try planner.standingFirstFlight(weighing(opensEmpty(), true), from: flown.state, catalog: flown.catalog) else {
            Issue.record("A serviced weighed line should open empty"); return
        }
        #expect(hop.serviceCost == repair)
        let wallet = flown.state.player.credits
        try flown.send(.schedule(.standing(weighing(opensEmpty(), true)), ship: flown.ship))
        #expect(flown.state.player.credits == wallet - hop.outlay && flown.state.orders.standing?.serviceCost == repair)
        try flown.flyAll()
        try expectBalanced(flown.state, since: wallet)
        #expect(flown.state.orders.standing?.repositioning?.service == repair)
    }

    /// After an empty hop, a weighed line reloaded at the landing or in
    /// flight finishes as it would have, never flying empty again first;
    /// an allowance already spent, or too small, keeps it waiting.
    @Test(arguments: [false, true])
    func afterAHopReloadsAndASpentAllowanceAgree(weighs: Bool) throws {
        let start = try atCeres()
        let line = weighing(roadmap(), weighs)
        var foreground = start
        try foreground.send(.schedule(.standing(line), ship: foreground.ship))
        let hop = try foreground.flyUntilEmptyHop()
        let inFlight = foreground.state
        // Docked at the landing, before the next look.
        var landed = inFlight
        _ = try landed.advanceTravel(to: hop.arrivesAt, catalog: start.catalog)
        try engine.processOrder(try #require(landed.orders.active), after: hop, in: &landed, catalog: start.catalog)
        try landed.checkOrders(catalog: start.catalog)
        try foreground.send(.advanceTime(to: hop.arrivesAt))
        try foreground.flyAll()
        try expectBalanced(foreground.state, since: start.state.player.credits)
        for saved in [inFlight, landed] {
            var copy = try reconcile(saved, catalog: start.catalog, after: 0).state
            var steps = 0
            while copy.orders.active != nil {
                copy = try reconcile(copy, catalog: start.catalog, after: 11 * 60).state
                steps += 1
                try #require(steps < 800)
            }
            #expect(copy.orders.standing == foreground.state.orders.standing)
            #expect(copy.orders.entries == foreground.state.orders.entries && copy.player.credits == foreground.state.player.credits)
        }
        // The berth after the hop never offers a second one, reloaded or not.
        let reloaded = try reconcile(landed, catalog: start.catalog, after: 0).state
        for state in [landed, reloaded] {
            switch try planner.standingFirstFlight(line, from: state, catalog: start.catalog) {
            case .empty: Issue.record("A second hop in a row")
            case .load(let choice): #expect((choice.weighing != nil) == weighs)
            case .none(_, let why): #expect(why == .afterEmptyLeg)
            }
        }

        // An allowance one credit short waits at Mars, as a plain line does.
        let charge = try #require(foreground.state.orders.standing?.repositioning?.charged)
        var short = start
        let shortLine = weighing(roadmap(budget: charge - 1), weighs)
        let previews = try short.flyPreviewing(shortLine)
        #expect(short.state.orders.standing?.repositioning == nil)
        #expect(previews.contains { $0.declined == .overAllowance(charge: charge, remaining: charge - 1) })
        // Exactly enough: the hop flies and leaves nothing for another.
        var exact = start
        _ = try exact.flyPreviewing(weighing(roadmap(budget: charge), weighs))
        #expect(exact.state.orders.standing?.repositionAllowanceLeft == 0)
        #expect(exact.state.orders.standing?.repositioning?.departures == 1)
        try expectBalanced(exact.state, since: start.state.player.credits)
    }
}

private extension StandingFirstFlight {
    var declined: RepositionDecline? {
        if case .none(_, let why) = self { return why }
        return nil
    }
}
