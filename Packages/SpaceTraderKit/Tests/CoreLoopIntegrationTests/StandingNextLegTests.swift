import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

// A line that weighs the next leg (beta 25 #4): the preview, the planner and
// the departure choose the same flight; an unset line is exactly beta 24;
// the comparison stops where the line would, reads no hidden draw and books
// only the departure it flies.

private let calculator = DeterministicTransferCalculator()
private let planner = GameTransferPlanner(transferQuoting: calculator)
private let engine = CoreLoopCommandHandler(transferQuoting: calculator)
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")

/// A signed captain at Ceres with an empty hold, `days` after the license.
private func docked(seed: UInt64, days: Int = 0) throws -> OrderTestRun {
    var game = try OrderTestRun(origin: .dockworker, seed: seed)
    let port = try #require(game.state.player.currentStation)
    for (item, quantity) in game.state.player.boardedShip?.cargo.sorted(by: { $0.key.rawValue < $1.key.rawValue }) ?? [] where quantity > 0 {
        try game.send(.sell(commodity: item, quantity: quantity, station: port, ship: game.ship))
    }
    if days > 0 { try game.send(.advanceTime(to: game.now.addingDays(days))) }
    return game
}

/// The route survey's standard terms, weighing the next leg.
private func line(_ state: GameState, priority: TradePriority = .perTrip, work: StandingOrders.Work = .mixed,
                  trips: Int = 12, otherPort: StationID? = nil, weighs: Bool = true) throws -> StandingOrders {
    let credits = state.player.credits
    var terms = StandingOrders(home: try #require(state.player.currentStation), otherPort: otherPort, work: work,
                               priority: priority, trips: trips, maximumSpend: min(999_999, max(500, credits - credits / 4)),
                               cashReserve: min(5_000, credits / 5), fuelReserve: 2, minimumNet: 50)
    terms.weighsNextLeg = weighs
    return terms
}

/// Everything a weighed candidate reports, as text, for equality checks.
private func digest(_ item: StandingLookahead.Candidate?) -> String {
    guard let item else { return "none" }
    let first = item.first
    var row = "#\(first.rank) \(first.destination.rawValue) \(first.plan.offer?.id ?? "-") \(first.spent) " +
        "\(first.projectedNet) \(first.elapsedSeconds) \(first.creditsAtArrival) \(item.passengersPublished)"
    switch item.then {
    case .next(let leg): row += " next \(leg.destination.rawValue) \(leg.plan.offer?.id ?? "-") \(leg.net) \(leg.elapsedSeconds)"
    case .tripLimit: row += " trips"
    case .cashGoal(let credits, let goal): row += " goal \(credits) \(goal)"
    case .missing(let shortfall, let wait): row += " missing \(shortfall) \(wait)"
    case .stops(let reason): row += " stops \(reason)"
    }
    return row + " = \(item.totalNet) \(item.totalSeconds)"
}

private func digest(_ choice: StandingChoice) -> [String] {
    var rows = ["\(choice.quote.plan.destination.rawValue) \(choice.quote.plan.offer?.id ?? "-") \(choice.quote.spent) \(choice.quote.net)"]
    if let weighing = choice.weighing {
        rows += ["\(weighing.decision) \(weighing.compared) \(weighing.flightsLeft)", digest(weighing.flown), digest(weighing.alternative)]
    }
    return rows
}

private func reloaded(_ game: OrderTestRun) throws -> GameState {
    let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
    let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
    return try copy.state.restored(in: game.catalog)
}

/// Seeds and priorities where the two-leg comparison beats the line's own
/// pick at Ceres with open routing.
private let changes: [(seed: UInt64, days: Int, priority: TradePriority)] = [(17, 100, .perTrip), (17, 100, .balanced), (1, 0, .perTrip)]

@Test(arguments: changes.indices)
func aWeighedLineFliesTheDepartureWithTheBetterNextLeg(_ index: Int) throws {
    let (seed, days, priority) = changes[index]
    var game = try docked(seed: seed, days: days)
    let terms = try line(game.state, priority: priority)
    let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
    let choice = try planner.standingChoice(terms, from: game.state, catalog: game.catalog)
    let weighing = try #require(choice.weighing)
    guard case .changed(let rank) = weighing.decision else {
        Issue.record("Expected a changed pick, got \(weighing.decision)")
        return
    }
    #expect(rank > 1 && weighing.changed && weighing.flightsLeft == terms.trips)
    #expect(weighing.compared == LookaheadLimits.maximumCandidates)
    // The flown departure is an eligible one of the line's own, quoted the
    // line's way, and not the one-leg pick.
    #expect(choice.quote.plan == search.departures[rank - 1])
    #expect(choice.quote.plan != search.departures[0])
    let quoted = try search.quote(search.departures[rank - 1])
    #expect(choice.quote.spent == quoted.spent && choice.quote.leg == quoted.leg)
    // The explanation is the developer comparison's own rows.
    let comparison = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog, candidates: 4)
    #expect(digest(weighing.flown) == digest(comparison.candidates.first { $0.first.rank == rank }))
    #expect(digest(weighing.alternative) == digest(comparison.linePick))
    let flown = try #require(weighing.flown), pick = try #require(weighing.alternative)
    switch priority {
    case .perTrip: #expect(flown.totalNet > pick.totalNet)
    case .daily: #expect(flown.ratePerDay > pick.ratePerDay)
    case .balanced, .spot: #expect(flown.totalNet > pick.totalNet || flown.ratePerDay > pick.ratePerDay)
    }
    #expect(weighing.possibleNext != nil)
    #expect(weighing.uncertainties.starts(with: [.projectedLanding, .forecastSecondLoad]))
    #expect(weighing.uncertainties.contains(.unpublishedParties) == !flown.passengersPublished)
    // The planner and the preview agree with the departure.
    #expect(try planner.nextStandingLoad(terms, from: game.state, catalog: game.catalog).plan == choice.quote.plan)
    let preview = try planner.standingPreview(terms, from: game.state, catalog: game.catalog)
    #expect(preview.first.plan == choice.quote.plan && preview.first.spent == choice.quote.spent)
    #expect(preview.weighing?.decision == weighing.decision)
    #expect(digest(preview.weighing?.flown) == digest(flown))
    // Approving books exactly that flight and nothing after it.
    let credits = game.state.player.credits
    try game.send(.schedule(.standing(terms), ship: game.ship))
    let journey = try #require(game.state.activeJourney)
    #expect(journey.destination == choice.quote.plan.destination)
    #expect(journey.manifest == choice.quote.plan.forecast.manifest)
    #expect(credits - game.state.player.credits == choice.quote.spent)
    #expect(game.state.orders.latest?.flight == .departed(journey.id, destination: journey.destination, forecastNet: choice.quote.net))
    #expect(game.state.voyagePlans.isEmpty)
}

@Test func anUnsetLineIsExactlyTheOneLegLine() throws {
    for (seed, days) in [(UInt64(17), 100), (31, 0)] {
        var game = try docked(seed: seed, days: days)
        var terms = try line(game.state, weighs: false)
        let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
        let best = try search.best()
        let choice = try planner.standingChoice(terms, from: game.state, catalog: game.catalog)
        #expect(choice.weighing == nil)
        #expect(choice.quote.plan == best.plan && choice.quote.spent == best.spent && choice.quote.leg == best.leg)
        let preview = try planner.standingPreview(terms, from: game.state, catalog: game.catalog)
        #expect(preview.weighing == nil && preview.first.plan == best.plan)
        // Terms saved before the setting existed read as unset.
        let json = try JSONEncoder().encode(terms)
        let keys = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any]).keys.sorted()
        #expect(keys == ["cashReserve", "fuelReserve", "home", "maximumSpend", "minimumNet", "pace", "priority",
                         "service", "trips", "waitDays", "work"])
        #expect(try JSONDecoder().decode(StandingOrders.self, from: json) == terms)
        // Approving flies the one-leg pick, and the save carries no new key.
        let credits = game.state.player.credits
        try game.send(.schedule(.standing(terms), ship: game.ship))
        #expect(game.state.activeJourney?.manifest == best.plan.forecast.manifest)
        #expect(credits - game.state.player.credits == best.spent)
        let save = try JSONEncoder().encode(SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog))
        #expect(String(decoding: save, as: UTF8.self).contains("weighsNextLeg") == false)
        // Set, it is saved and restored; an explicit false is unset.
        terms.weighsNextLeg = true
        let set = try JSONEncoder().encode(terms)
        #expect(String(decoding: set, as: UTF8.self).contains("\"weighsNextLeg\":true"))
        #expect(try JSONDecoder().decode(StandingOrders.self, from: set) == terms)
        var object = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
        object["weighsNextLeg"] = false
        let off = try JSONDecoder().decode(StandingOrders.self, from: JSONSerialization.data(withJSONObject: object))
        let unset = try JSONDecoder().decode(StandingOrders.self, from: json)
        #expect(!off.weighsNextLeg && off == unset)
        let sorted = JSONEncoder()
        sorted.outputFormatting = [.sortedKeys]
        #expect(try sorted.encode(off) == sorted.encode(unset))
    }
}

@Test func theComparisonStopsWhereTheLineWould() throws {
    let game = try docked(seed: 17, days: 100)
    let terms = try line(game.state)
    let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
    let until = game.now.addingDays(TradeInstruction.maximumRouteDays)
    let best = try search.best()
    // The last flight, whether approved alone or reached at a later stop,
    // has nothing after it to weigh.
    let single = try planner.standingChoice(try line(game.state, trips: 1), from: game.state, catalog: game.catalog)
    #expect(single.weighing?.decision == .fallback(.lastFlight) && single.weighing?.compared == 0)
    #expect(single.weighing?.flown == nil && single.quote.plan == best.plan)
    let last = try planner.standingChoice(search, from: game.state, catalog: game.catalog, flightsLeft: 1, until: until)
    #expect(last.weighing?.decision == .fallback(.lastFlight) && last.quote.plan == best.plan)
    // With two flights left, the endings are the comparison's for two trips.
    let two = try planner.standingChoice(search, from: game.state, catalog: game.catalog, flightsLeft: 2, until: until)
    var short = terms
    short.trips = 2
    let comparison = try planner.standingLookahead(short, from: game.state, catalog: game.catalog, candidates: 4)
    let rank = two.weighing?.flown?.first.rank
    #expect(two.weighing?.flightsLeft == 2)
    #expect(digest(two.weighing?.flown) == digest(comparison.candidates.first { $0.first.rank == rank }))
    // A pick whose landing reaches the cash target ends the line there.
    let pick = try #require(comparison.linePick)
    var funded = terms
    funded.stopAtCash = pick.first.creditsAtArrival
    let target = try planner.standingChoice(funded, from: game.state, catalog: game.catalog)
    #expect(target.weighing?.decision == .fallback(.reachesTarget))
    #expect(target.quote.plan == best.plan)
    if case .cashGoal(let credits, let goal)? = target.weighing?.flown?.then {
        #expect(credits >= goal && goal == funded.stopAtCash)
    } else { Issue.record("The pick should end at the target.") }
    #expect(try planner.standingPreview(funded, from: game.state, catalog: game.catalog).weighing?.decision == .fallback(.reachesTarget))
    // A floor only the best load clears leaves one destination and load,
    // whatever burns fly it: nothing to weigh, nothing projected.
    var narrow = try line(game.state, otherPort: vesta)
    let fixed = try planner.standingDepartures(narrow, from: game.state, catalog: game.catalog)
    narrow.minimumNet = try #require(fixed.departures.map(\.forecast.net).max())
    let alone = try planner.standingChoice(narrow, from: game.state, catalog: game.catalog)
    #expect(alone.quote.plan == (try planner.standingDepartures(narrow, from: game.state, catalog: game.catalog).best()).plan)
    #expect(alone.weighing?.decision == .fallback(.onlyChoice) && alone.weighing?.compared == 0)
}

@Test func aDepartureThatStrandsTheLineNeverReplacesOneThatDoesNot() throws {
    let game = try docked(seed: 17, days: 100)
    let terms = try line(game.state)
    let comparison = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog, candidates: 4)
    let mine = try #require(comparison.linePick)
    let others = comparison.candidates.filter { $0.first.rank != 1 }
    let now = game.now, until = now.addingDays(TradeInstruction.maximumRouteDays)
    func weigh(_ mine: StandingLookahead.Candidate, _ others: [StandingLookahead.Candidate], until: GameTime = until) -> StandingWeighing {
        StandingWeighing.weigh(mine, against: others, priority: terms.priority, ledger: game.state.ledger,
                               now: now, until: until, flightsLeft: terms.trips)
    }
    func ending(_ item: StandingLookahead.Candidate, _ then: StandingLookahead.Continuation) -> StandingLookahead.Candidate {
        .init(first: item.first, then: then, searched: item.searched, passengersPublished: item.passengersPublished,
              totalNet: item.totalNet, totalSeconds: item.totalSeconds)
    }
    let real = weigh(mine, others)
    guard case .changed(let rank) = real.decision, let winner = real.flown else {
        Issue.record("Expected a changed pick, got \(real.decision)")
        return
    }
    let stranded = others.map { ending($0, .stops("Bids below the line's floor; cargo kept aboard.")) }
    let missing = others.map { ending($0, .missing(.belowFloor(bestNet: 10, floor: 50), waitDays: terms.waitDays)) }
    for set in [stranded, missing] {
        let held = weigh(mine, set)
        #expect(held.decision == .fallback(.noComparableAlternative))
        #expect(held.flown?.first.rank == 1 && held.alternative?.first.rank == others.first?.first.rank)
    }
    // A stranded pick can still lose to a departure that keeps working.
    let stuck = weigh(ending(mine, .stops("Settlement below the authorized floor.")), others)
    #expect(stuck.decision == .changed(rank: rank))
    // So can one stranded pick to another.
    #expect(weigh(ending(mine, .stops("x")), stranded).decision == .changed(rank: rank))
    // An alternative landing after the authorization is never chosen.
    let landing = now.elapsedSeconds + winner.first.elapsedSeconds
    let late = weigh(mine, others, until: GameTime(elapsedSeconds: landing - 1))
    #expect(late.flown.map { now.elapsedSeconds + $0.first.elapsedSeconds < landing || $0.first.rank == 1 } == true)
    #expect(late.decision != .changed(rank: rank))
    #expect(weigh(mine, others, until: GameTime(elapsedSeconds: landing)).decision == .changed(rank: rank))
    // With nothing to compare against, the pick stands.
    #expect(weigh(mine, []).decision == .fallback(.noComparableAlternative))
}

@Test func aJobWithAPartyIsADifferentLoadFromTheJobAlone() throws {
    let game = try docked(seed: 31)
    let job = try #require(game.state.board.offers.first)
    let alone = GameTransferPlanner.lookaheadKey(to: vesta, job: job.id, cabin: false, goods: [])
    let together = GameTransferPlanner.lookaheadKey(to: vesta, job: job.id, cabin: true, goods: [])
    #expect(alone != together)
    // The developer report's slots are otherwise unchanged.
    #expect(alone == vesta.rawValue + "|" + job.id)
    #expect(GameTransferPlanner.lookaheadKey(to: vesta, job: nil, cabin: true, goods: []) == vesta.rawValue + "|cabin")
    let water = CommodityID(rawValue: "commodity.water"), ore = CommodityID(rawValue: "commodity.ore")
    #expect(GameTransferPlanner.lookaheadKey(to: vesta, job: nil, cabin: false, goods: [water, ore])
        == vesta.rawValue + "|commodity.ore+commodity.water")
}

@Test func laterStopsFlyWhatThePlannerChoosesThere() throws {
    var game = try docked(seed: 17, days: 100)
    var terms = try line(game.state, trips: 3)
    terms.pace = .flight
    let approval = try planner.standingChoice(terms, from: game.state, catalog: game.catalog)
    try game.send(.schedule(.standing(terms), ship: game.ship))
    #expect(game.state.activeJourney?.manifest == approval.quote.plan.forecast.manifest)
    var foreground = game
    var decisions: [NextLegDecision?] = [approval.weighing?.decision]
    // Land, settle, then choose at the dock as the order step does.
    while let flight = game.state.activeJourney, game.state.orders.active != nil {
        var state = game.state
        _ = try state.advanceTravel(to: flight.arrivesAt, catalog: game.catalog)
        try engine.processOrder(try #require(state.orders.active), after: flight, in: &state, catalog: game.catalog)
        guard let run = state.orders.active else { game.state = state; break }
        let search = try planner.standingDepartures(terms, from: state, catalog: game.catalog)
        let expected = try planner.standingChoice(search, from: state, catalog: game.catalog, flightsLeft: terms.trips - run.index,
                                                  until: run.issued.addingDays(TradeInstruction.maximumRouteDays))
        decisions.append(expected.weighing?.decision)
        let credits = state.player.credits
        try engine.processOrder(run, after: nil, in: &state, catalog: game.catalog)
        let flown = try #require(state.activeJourney)
        let plan = expected.quote.plan
        #expect(flown.destination == plan.destination && flown.burnProfile == plan.forecast.quote.burnProfile)
        #expect(flown.manifest.contract?.id == plan.offer?.id && flown.manifest.quantity == plan.forecast.manifest.quantity)
        #expect(flown.manifest.forecastNet == plan.forecast.net)
        #expect(credits - state.player.credits == expected.quote.spent)
        game.state = state
    }
    #expect(decisions.count == terms.trips)
    if case .changed? = decisions.first {} else { Issue.record("The approval should change the pick: \(decisions)") }
    #expect(decisions.last == .fallback(.lastFlight))
    // The scheduler's own steps reach the same place.
    while foreground.state.orders.active != nil {
        try foreground.send(.advanceTime(to: #require(foreground.state.schedule.nextBoundary)))
    }
    #expect(foreground.state.ledger == game.state.ledger)
    #expect(foreground.state.player == game.state.player)
    #expect(foreground.state.orders.standing?.arrived == terms.trips)
}

/// Approval, a long absence, a reload partway and the foreground all fly
/// the same weighed line, on an ordinary task's stack as the app does.
@Test func foregroundAbsenceAndReloadAgree() async throws {
    let (foreground, offline, resumed) = try await Task {
        var game = try docked(seed: 17, days: 100)
        var terms = try line(game.state, trips: 3)
        terms.pace = .flight
        let preview = try planner.standingPreview(terms, from: game.state, catalog: game.catalog)
        try game.send(.schedule(.standing(terms), ship: game.ship))
        #expect(game.state.activeJourney?.manifest == preview.first.plan.forecast.manifest)
        #expect(game.state.orders.active?.standing?.weighsNextLeg == true)
        let approved = game
        let offline = try approved.sleep(60 * 60 * 24 * 14).state
        // Reload after the first landing, then finish away.
        var resumed = approved
        try resumed.send(.advanceTime(to: #require(resumed.state.activeJourney).arrivesAt))
        resumed.state = try reloaded(resumed)
        #expect(resumed.state.orders.active?.standing == terms)
        resumed.state = try resumed.sleep(60 * 60 * 24 * 14).state
        while game.state.orders.active != nil {
            try game.send(.advanceTime(to: #require(game.state.schedule.nextBoundary)))
        }
        return (game.state, offline, resumed.state)
    }.value
    #expect(foreground.orders.standing?.arrived == 3)
    #expect(foreground.ledger == offline.ledger && foreground.player == offline.player)
    #expect(foreground.orders.standing == offline.orders.standing)
    #expect(resumed.ledger == offline.ledger && resumed.player == offline.player)
    #expect(resumed.orders.standing == offline.orders.standing)
}

@Test func weighingReadsNoHiddenDrawAndChangesNothing() throws {
    let game = try docked(seed: 17, days: 100)
    let before = game.state
    let terms = try line(game.state)
    let choice = try planner.standingChoice(terms, from: game.state, catalog: game.catalog)
    _ = try planner.standingPreview(terms, from: game.state, catalog: game.catalog)
    #expect(game.state == before)
    #expect(digest(try planner.standingChoice(terms, from: game.state, catalog: game.catalog)) == digest(choice))
    // The flown leg's raw landing posts a board drawn from the world seed.
    // Find a seed whose landing really posts different work; the choice
    // and its explanation must not move.
    func rawBoard(_ state: GameState) throws -> [String] {
        try planner.project(choice.quote.leg, from: state, catalog: game.catalog).arrival.board.offers.map { "\($0.id) \($0.lane.payment)" }
    }
    let base = try rawBoard(game.state)
    var other: GameState?
    for seed: UInt64 in 1...64 where seed != 17 {
        var copy = game.state
        copy.worldSeed = seed
        if try rawBoard(copy) != base { other = copy; break }
    }
    let reseeded = try #require(other)
    #expect(digest(try planner.standingChoice(terms, from: reseeded, catalog: game.catalog)) == digest(choice))
}
