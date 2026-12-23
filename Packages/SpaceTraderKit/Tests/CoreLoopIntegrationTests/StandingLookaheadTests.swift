import Foundation
import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

// The developer-only two-leg comparison: it must agree with the live line,
// stay within its caps, leave the game untouched and never rank with the
// world seed's later draws (carrier seasons, passenger rotations).

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")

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

/// The route survey's standard terms for this balance.
private func line(_ state: GameState, work: StandingOrders.Work = .mixed, trips: Int = 12,
                  otherPort: StationID? = nil) throws -> StandingOrders {
    let credits = state.player.credits
    return StandingOrders(home: try #require(state.player.currentStation), otherPort: otherPort, work: work,
                          priority: .balanced, trips: trips, maximumSpend: min(999_999, max(500, credits - credits / 4)),
                          cashReserve: min(5_000, credits / 5), fuelReserve: 2, minimumNet: 50)
}

/// Everything a comparison reports, as text, for equality checks.
private func digest(_ result: StandingLookahead) -> [String] {
    var rows = ["considered \(result.considered) searches \(result.searches) projections \(result.projections)"]
    rows += result.skipped.map { "skip \($0.rank) \($0.reason)" }
    for item in result.candidates {
        let first = item.first
        var row = "#\(first.rank) \(first.destination.rawValue) \(first.plan.offer?.id ?? "-") \(first.spent) \(first.serviceCost) " +
            "\(first.forecastNet) \(first.projectedNet) \(first.elapsedSeconds) \(first.creditsAtArrival) \(item.passengersPublished) \(item.searched)"
        switch item.then {
        case .next(let leg):
            row += " next \(leg.destination.rawValue) \(leg.plan.offer?.id ?? "-") \(leg.plan.offer?.lane.payment ?? 0) " +
                "\(leg.spent) \(leg.serviceCost) \(leg.net) \(leg.elapsedSeconds) \(leg.eligible)"
        case .tripLimit: row += " trips"
        case .cashGoal(let credits, let goal): row += " goal \(credits) \(goal)"
        case .missing(let shortfall, let wait): row += " missing \(shortfall) \(wait)"
        case .stops(let reason): row += " stops \(reason)"
        }
        rows.append(row + " = \(item.totalNet) \(item.totalSeconds)")
    }
    return rows
}

@Test func theLinePickIsTheLiveLinesOwnDeparture() throws {
    let game = try docked(seed: 31)
    let terms = try line(game.state)
    let live = try planner.nextStandingLoad(terms, from: game.state, catalog: game.catalog)
    let result = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog, candidates: 4)
    let pick = try #require(result.linePick)
    #expect(pick.first.plan == live.plan)
    #expect(pick.first.spent == live.spent)
    #expect(pick.first.forecastNet == live.net)
    #expect(result.considered == (try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)).departures.count)
    // In the line's own order, one per destination and load.
    let ranks = result.candidates.map(\.first.rank)
    #expect(ranks == ranks.sorted() && Set(ranks).count == ranks.count && ranks.first == 1)
    let loads = result.candidates.map { "\($0.first.destination.rawValue)|\($0.first.plan.offer?.id ?? "")|\($0.first.plan.purchases.map(\.commodity.rawValue))" }
    #expect(Set(loads).count == loads.count)
    #expect(result.candidates.count == 4)
}

@Test func theComparisonIsDeterministicAndReadOnly() throws {
    let game = try docked(seed: 17, days: 100)
    let before = game.state
    let terms = try line(game.state)
    let first = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog)
    let second = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog)
    #expect(game.state == before)
    #expect(digest(first) == digest(second))
    #expect(!first.candidates.isEmpty)
    // The live line still flies the same departure afterwards.
    let live = try planner.nextStandingLoad(terms, from: game.state, catalog: game.catalog)
    #expect(first.linePick?.first.plan == live.plan)
}

@Test func searchesAndProjectionsStayWithinTheCaps() throws {
    let game = try docked(seed: 1)
    let terms = try line(game.state)
    for wrong in [0, LookaheadLimits.maximumCandidates + 1] {
        #expect(throws: CommandRejection.self) {
            try planner.standingLookahead(terms, from: game.state, catalog: game.catalog, candidates: wrong)
        }
    }
    for count in 1...LookaheadLimits.maximumCandidates {
        let result = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog, candidates: count)
        #expect(result.candidates.count + result.skipped.count <= count)
        #expect(result.projections <= min(count, LookaheadLimits.maximumProjections))
        #expect(result.searches <= 1 + result.projections && result.searches <= LookaheadLimits.maximumSearches)
        #expect(result.searches == 1 + result.candidates.filter(\.searched).count)
        for item in result.candidates {
            switch item.then {
            case .next, .missing: #expect(item.searched)
            case .tripLimit, .cashGoal: #expect(!item.searched)
            case .stops: break
            }
        }
    }
}

@Test func eachLegSpendsOnceAndTheLandingReconciles() throws {
    let game = try docked(seed: 31, days: 100)
    let terms = try line(game.state)
    let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
    let result = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog, candidates: 4)
    #expect(search.serviceCost == 0)
    var nexts = 0
    for item in result.candidates {
        let first = item.first
        // An independent projection of the same quote lands with the same
        // wallet and an empty hold: no phantom sale, nothing paid twice.
        let quote = try search.quote(first.plan)
        let trip = try planner.project(quote.leg, from: game.state, catalog: game.catalog)
        #expect(trip.arrival.player.credits == first.creditsAtArrival)
        #expect(trip.arrival.player.credits == game.state.player.credits - first.spent + trip.receipt.proceeds)
        #expect(trip.arrival.player.boardedShip?.lots.isEmpty == true)
        #expect(first.spent == quote.spent && first.spent <= terms.maximumSpend)
        #expect(game.state.player.credits - first.spent >= terms.cashReserve)
        #expect(first.projectedNet == trip.net)
        guard case .next(let leg) = item.then else { continue }
        nexts += 1
        // Leg two's budget is the landing's own wallet, after leg one.
        let budget = min(terms.maximumSpend - leg.serviceCost, first.creditsAtArrival - leg.serviceCost - terms.cashReserve)
        #expect(leg.spent - leg.serviceCost <= budget)
        #expect(item.totalNet == first.projectedNet + leg.net)
        #expect(item.totalSeconds == first.elapsedSeconds + leg.elapsedSeconds)
        #expect(leg.plan.forecast.unsold == 0)
    }
    #expect(nexts > 0)
}

/// The same public snapshot with a different world seed: the board and
/// gates already posted are kept, so only later draws differ.
private func sameSnapshot(_ state: GameState, seed: UInt64) -> GameState {
    var copy = state
    copy.worldSeed = seed
    return copy
}

@Test func aDifferentLaterCarrierSeasonDoesNotMoveTheEstimate() throws {
    // Past the calm opening season, so the next board's season is a real draw.
    let game = try docked(seed: 31, days: 100)
    // Board work only: passenger gates now are also drawn from the seed.
    let terms = try line(game.state, work: .freight)
    let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
    let pick = try #require(search.departures.first)
    let leg = try search.quote(pick).leg
    // What the line would rank at the raw projected landing, which posts
    // its board with the seed's season for that date.
    func rawNext(_ state: GameState) throws -> [Int] {
        let arrival = try planner.project(leg, from: state, catalog: game.catalog).arrival
        return try planner.standingDepartures(terms, from: arrival, catalog: game.catalog).departures.map(\.forecast.net)
    }
    let base = try rawNext(game.state)
    // Find a seed whose raw landing ranks different work: the hidden
    // future really changed, and reading it would change the answer.
    var other: UInt64?
    for seed: UInt64 in 1...64 where seed != 31 {
        if try rawNext(sameSnapshot(game.state, seed: seed)).first != base.first { other = seed; break }
    }
    let seed = try #require(other)
    let changed = sameSnapshot(game.state, seed: seed)
    #expect(try planner.standingDepartures(terms, from: changed, catalog: game.catalog).departures == search.departures)
    for board in LookaheadBoard.allCases {
        let a = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog, candidates: 4, board: board)
        let b = try planner.standingLookahead(terms, from: changed, catalog: game.catalog, candidates: 4, board: board)
        #expect(digest(a) == digest(b))
        #expect(!a.candidates.isEmpty)
        if board == .conservative {
            #expect(a.candidates.contains { if case .next(let leg) = $0.then { leg.plan.offer != nil } else { false } })
        }
    }
}

@Test func theConservativeBoardKeepsEveryLaneAndNeverPaysMore() throws {
    let game = try docked(seed: 31, days: 100)
    let terms = try line(game.state, work: .freight)
    let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
    let leg = try search.quote(try #require(search.departures.first)).leg
    var neutral = game.catalog
    neutral.freightDemand = nil
    var priced = 0
    for seed: UInt64 in [1, 17, 31, 104] {
        let arrival = try planner.project(leg, from: sameSnapshot(game.state, seed: seed), catalog: game.catalog).arrival
        let dock = LookaheadScenario(arrival: arrival, now: game.state, catalog: game.catalog, board: .conservative)
        let posted = FreightBoard.posted(for: arrival, catalog: neutral)
        #expect(dock.state.board.offers.map(\.id) == posted.offers.map(\.id))
        #expect(dock.state.board.offers.map(\.id) == arrival.board.offers.map(\.id))
        for offer in dock.state.board.offers {
            let raw = try #require(arrival.board.offers.first { $0.id == offer.id })
            // The worst published season never pays more than the seed's draw.
            #expect(offer.lane.payment <= raw.lane.payment)
            if game.catalog.takesMarketRate(offer.originalLane), !offer.lane.isSpecialist {
                #expect(offer.demand?.season == .rivalCarriers)
                priced += 1
            }
        }
        let none = LookaheadScenario(arrival: arrival, now: game.state, catalog: game.catalog, board: .none)
        #expect(none.state.board.offers.isEmpty)
    }
    #expect(priced > 0)
}

@Test func theOpeningSeasonIsKnownToBeCalm() throws {
    let game = try docked(seed: 31)
    let terms = try line(game.state, work: .freight)
    let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
    let leg = try search.quote(try #require(search.departures.first)).leg
    let arrival = try planner.project(leg, from: game.state, catalog: game.catalog).arrival
    let issued = try #require(game.state.captain?.issued)
    let rules = try #require(game.catalog.freightDemand)
    #expect(arrival.currentTime < issued.addingDays(rules.seasonDays))
    let dock = LookaheadScenario(arrival: arrival, now: game.state, catalog: game.catalog, board: .conservative)
    #expect(dock.state.board.offers.allSatisfy { $0.demand?.season == nil })
    #expect(dock.state.board.offers.map(\.lane.payment) == arrival.board.offers.map(\.lane.payment))
}

@Test func passengerPartiesAreReadOnlyWithinThePublishedShift() throws {
    let game = try docked(seed: 31, days: 100)
    let terms = try line(game.state)
    let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
    let leg = try search.quote(try #require(search.departures.first)).leg
    let arrival = try planner.project(leg, from: game.state, catalog: game.catalog).arrival
    // A later shift: the raw landing would rank parties drawn from the seed.
    let reseeded = sameSnapshot(arrival, seed: 7)
    #expect(arrival.passengerOffers(catalog: game.catalog).map(\.parties) != reseeded.passengerOffers(catalog: game.catalog).map(\.parties))
    let a = LookaheadScenario(arrival: arrival, now: game.state, catalog: game.catalog, board: .conservative)
    let b = LookaheadScenario(arrival: reseeded, now: game.state, catalog: game.catalog, board: .conservative)
    #expect(!a.passengersPublished && !b.passengersPublished)
    #expect(a.state.passengerOffers(catalog: a.catalog).isEmpty && b.state.passengerOffers(catalog: b.catalog).isEmpty)
    #expect(a.state.board == b.state.board)
    // Within the shift published now, the gate is the one already shown.
    let now = LookaheadScenario(arrival: game.state, now: game.state, catalog: game.catalog, board: .conservative)
    #expect(now.passengersPublished)
    #expect(now.state.passengerOffers(catalog: now.catalog).map(\.parties) == game.state.passengerOffers(catalog: game.catalog).map(\.parties))
    let result = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog)
    #expect(result.candidates.allSatisfy { !$0.passengersPublished })
    for item in result.candidates {
        if case .next(let leg) = item.then { #expect(leg.plan.cabin == nil) }
    }
}

@Test func endingsAreDistinctFromAMissingSecondLeg() throws {
    let game = try docked(seed: 31)
    // Last trip: the line ends at the landing, with no search there.
    let last = try planner.standingLookahead(try line(game.state, trips: 1), from: game.state, catalog: game.catalog)
    #expect(last.searches == 1)
    #expect(!last.candidates.isEmpty)
    for item in last.candidates {
        guard case .tripLimit = item.then else { Issue.record("expected the trip limit"); continue }
        #expect(item.totalNet == item.first.projectedNet && item.totalSeconds == item.first.elapsedSeconds)
    }
    // A cash target the first landing reaches ends the line before trips.
    var goal = try line(game.state, trips: 1)
    goal.stopAtCash = game.state.player.credits + 1
    let funded = try planner.standingLookahead(goal, from: game.state, catalog: game.catalog)
    for item in funded.candidates {
        guard case .cashGoal(let credits, let target) = item.then else { Issue.record("expected the cash target"); continue }
        #expect(credits >= target && credits == item.first.creditsAtArrival)
    }
    // Freight only, and no next board: nothing to take, so the line waits
    // its whole permitted time, then stops. Counted, not hidden.
    var freight = try line(game.state, work: .freight)
    freight.waitDays = 18
    let empty = try planner.standingLookahead(freight, from: game.state, catalog: game.catalog, board: .none)
    #expect(!empty.candidates.isEmpty)
    for item in empty.candidates {
        guard case .missing(let shortfall, let wait) = item.then else { Issue.record("expected a missing second leg"); continue }
        #expect(wait == 18)
        guard case .noEligibleLoad = shortfall else { Issue.record("expected no eligible load"); continue }
        #expect(item.totalNet == item.first.projectedNet)
        #expect(item.totalSeconds == item.first.elapsedSeconds + 18 * CoreLoopCommandHandler.gameDaySeconds)
    }
    // Already at the target: nothing to compare.
    var reached = try line(game.state)
    reached.stopAtCash = game.state.player.credits
    #expect(throws: CommandRejection.self) {
        try planner.standingLookahead(reached, from: game.state, catalog: game.catalog)
    }
}

@Test func aFixedLineKeepsItsTwoPorts() throws {
    let game = try docked(seed: 31)
    let terms = try line(game.state, otherPort: vesta)
    let result = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog, candidates: 4)
    #expect(!result.candidates.isEmpty)
    var returns = 0
    for item in result.candidates {
        #expect(item.first.destination == vesta)
        if case .next(let leg) = item.then {
            #expect(leg.destination == ceres)
            returns += 1
        }
    }
    #expect(returns > 0)
}

@Test func serviceIsPaidBeforeTheFirstLegAndCountedOnce() throws {
    var game = try docked(seed: 31)
    game.state.player.ownedShips[game.ship]?.condition = ShipWear.reserve - 20
    var terms = try line(game.state)
    terms.service = true
    let live = try planner.nextStandingLoad(terms, from: game.state, catalog: game.catalog)
    #expect(live.serviceCost > 0)
    let before = game.state
    let result = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog)
    #expect(game.state == before)
    let pick = try #require(result.linePick)
    #expect(pick.first.serviceCost == live.serviceCost && pick.first.spent == live.spent)
    #expect(pick.first.forecastNet == live.net)
    // The serviced projection's own net, less the repair, once.
    var serviced = game.state
    let repair = try serviced.serviceQuote(for: game.ship, catalog: game.catalog)
    _ = try serviced.service(repair, catalog: game.catalog)
    let trip = try planner.project(live.leg, from: serviced, catalog: game.catalog)
    #expect(pick.first.projectedNet == trip.net - live.serviceCost)
    #expect(pick.first.creditsAtArrival == trip.arrival.player.credits)
}

@Test func theFlightsWearIsServicedBeforeTheSecondLeg() throws {
    var game = try docked(seed: 31)
    // At the threshold: no repair now, but the crossing wears it below.
    game.state.player.ownedShips[game.ship]?.condition = ShipWear.reserve
    var terms = try line(game.state)
    terms.service = true
    let result = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog)
    let pick = try #require(result.linePick)
    #expect(pick.first.serviceCost == 0)
    guard case .next(let leg) = pick.then else { Issue.record("expected a second leg"); return }
    #expect(leg.serviceCost > 0)
    // Paid once, from the landing's wallet, and counted against that leg.
    #expect(leg.net == leg.plan.forecast.net - leg.serviceCost)
    #expect(leg.spent > leg.serviceCost)
    #expect(pick.totalNet == pick.first.projectedNet + leg.plan.forecast.net - leg.serviceCost)
    // Without the line's service approval the same landing pays nothing.
    terms.service = false
    let plain = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog)
    guard case .next(let unserviced) = try #require(plain.linePick).then else { Issue.record("expected a second leg"); return }
    #expect(unserviced.serviceCost == 0)
}

@Test func anUnpublishedWireEditionDoesNotMoveTheEstimate() throws {
    var game = try docked(seed: 31)
    // Fly one approved trip so the Wire calendar starts.
    try game.send(.schedule(.standing(try line(game.state, trips: 1)), ship: game.ship))
    while game.state.orders.active != nil {
        let flight = try #require(game.state.activeJourney)
        try game.send(.advanceTime(to: flight.arrivesAt))
    }
    try game.send(.setPaused(false))
    func reseeded(_ state: GameState, _ seed: UInt64) throws -> GameState {
        let world = try #require(state.world)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(world)) as? [String: Any])
        json["seed"] = seed
        var copy = state
        copy.world = try JSONDecoder().decode(WorldCalendar.self, from: JSONSerialization.data(withJSONObject: json))
        return copy
    }
    func edition(_ state: GameState, at date: GameTime) -> String? {
        state.waitingAtDock(until: date, catalog: game.catalog)?.world?.history.first?.headline
    }
    // Wait at the dock, in public, until the next edition depends on the
    // calendar's seed; stop a few days before it is published.
    var changed: GameState?
    for _ in 0..<12 {
        let next = try #require(game.state.world?.nextAnnouncement)
        let base = edition(game.state, at: next)
        let seed = try (1...16 as ClosedRange<UInt64>).first { try edition(reseeded(game.state, $0), at: next) != base }
        if let seed, next.addingDays(-3) > game.now {
            try game.send(.advanceTime(to: next.addingDays(-3)))
            let copy = try reseeded(game.state, seed)
            // Still unpublished, and still different, three days before.
            #expect(edition(game.state, at: next) != edition(copy, at: next))
            #expect(game.state.world?.history == copy.world?.history)
            changed = copy
            break
        }
        try game.send(.advanceTime(to: next.addingDays(1)))
    }
    let other = try #require(changed)
    // Mixed work: spot bids react to news. The calendar's seed leaves the
    // board and passenger gates published now unchanged.
    let terms = try line(game.state)
    for board in LookaheadBoard.allCases {
        let a = try planner.standingLookahead(terms, from: game.state, catalog: game.catalog, candidates: 4, board: board)
        let b = try planner.standingLookahead(terms, from: other, catalog: game.catalog, candidates: 4, board: board)
        #expect(!a.candidates.isEmpty)
        #expect(digest(a) == digest(b))
    }
}

// MARK: - Custom demand rules: only seasons the rules can draw

/// Default demand rules with `change` applied; legal as the content checks them.
private func demandRules(_ change: (inout FreightDemandRules) -> Void) throws -> FreightDemandRules {
    var rules = try #require(GameContent.newCareer.catalog.freightDemand)
    change(&rules)
    try rules.validate()
    return rules
}

/// `docked`, with the catalog posting under `rules` from the license on.
private func docked(seed: UInt64, days: Int, rules: FreightDemandRules) throws -> OrderTestRun {
    var game = try OrderTestRun(origin: .dockworker, seed: seed)
    game.catalog.freightDemand = rules
    let port = try #require(game.state.player.currentStation)
    for (item, quantity) in game.state.player.boardedShip?.cargo.sorted(by: { $0.key.rawValue < $1.key.rawValue }) ?? [] where quantity > 0 {
        try game.send(.sell(commodity: item, quantity: quantity, station: port, ship: game.ship))
    }
    try game.send(.advanceTime(to: game.now.addingDays(days)))
    return game
}

/// The conservative board at the freight line's first landing, beside the
/// board the hidden seed actually posts there, under several hidden seeds.
private func landingBoards(_ game: OrderTestRun, seeds: [UInt64] = [1, 17, 31, 104])
    throws -> [(estimate: [FreightOffer], drawn: [FreightOffer])] {
    let terms = try line(game.state, work: .freight)
    let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
    let leg = try search.quote(try #require(search.departures.first)).leg
    let issued = try #require(game.state.captain?.issued)
    let rules = try #require(game.catalog.freightDemand)
    return try seeds.map { seed in
        let arrival = try planner.project(leg, from: sameSnapshot(game.state, seed: seed), catalog: game.catalog).arrival
        // Past the opening season, so the drawn board really has a season.
        #expect(arrival.currentTime >= issued.addingDays(rules.seasonDays))
        let dock = LookaheadScenario(arrival: arrival, now: game.state, catalog: game.catalog, board: .conservative)
        #expect(dock.state.board.offers.map(\.id) == arrival.board.offers.map(\.id))
        return (dock.state.board.offers, arrival.board.offers)
    }
}

@Test func aSeasonTheRulesCannotDrawNeverPricesTheEstimate() throws {
    // EconomyReport --lookahead --seeds 31 --demand seasonDays=30,rivalPermille=0,shortagePermille=0,rivalPercent=…
    // Both seasons are disabled, so rivalPercent is unreachable and the
    // estimate must not move with it.
    var digests: [[String]] = []
    for percent in [0, -60] {
        let rules = try demandRules {
            $0.seasonDays = 30
            $0.rivalPermille = 0
            $0.shortagePermille = 0
            $0.rivalPercent = percent
        }
        let game = try docked(seed: 31, days: 100, rules: rules)
        var priced = 0
        for (estimate, drawn) in try landingBoards(game) {
            // Every seed posts calm terms; the estimate is exactly that board.
            #expect(estimate.map(\.lane.payment) == drawn.map(\.lane.payment))
            #expect(estimate.allSatisfy { $0.demand?.season == nil })
            // Work rivals could take if the rules let them draw.
            priced += estimate.filter { game.catalog.takesMarketRate($0.originalLane) && !$0.lane.isSpecialist }.count
        }
        #expect(priced > 0)
        let result = try planner.standingLookahead(try line(game.state), from: game.state, catalog: game.catalog, candidates: 4)
        #expect(result.candidates.contains { if case .next(let leg) = $0.then { leg.plan.offer != nil } else { false } })
        digests.append(digest(result))
    }
    #expect(digests[0] == digests[1])
}

@Test func aGuaranteedShortageIsTheOnlySeasonEvenForSpecialists() throws {
    let rules = try demandRules {
        $0.seasonDays = 30
        $0.rivalPermille = 0
        $0.shortagePermille = 1_000
    }
    let game = try docked(seed: 31, days: 100, rules: rules)
    var priced = 0
    for (estimate, drawn) in try landingBoards(game) {
        // The only season any seed can draw: the estimate equals it, even
        // where it pays more than the calm rate.
        #expect(estimate.map(\.lane.payment) == drawn.map(\.lane.payment))
        for offer in estimate where game.catalog.takesMarketRate(offer.originalLane) {
            #expect(offer.demand?.season == .carrierShortage)
            priced += 1
        }
    }
    #expect(priced > 0)
    // Specialist work too: only rivals need the posting's equipment.
    var specialists = 0
    for lane in game.catalog.freightLanes where game.catalog.takesMarketRate(lane) && lane.isSpecialist {
        #expect(game.state.freightDemand(for: lane, catalog: game.catalog, season: .worstPossible)?.season == .carrierShortage)
        specialists += 1
    }
    #expect(specialists > 0)
}

@Test func rivalsCannotTakeSpecialistWork() throws {
    // Everyone else is certain to draw rivals; a specialist lane never can.
    let certain = try demandRules {
        $0.seasonDays = 30
        $0.rivalPermille = 1_000
        $0.shortagePermille = 0
    }
    var game = try docked(seed: 31, days: 100, rules: certain)
    var ordinary = 0
    for (estimate, drawn) in try landingBoards(game) {
        #expect(estimate.map(\.lane.payment) == drawn.map(\.lane.payment))
        for offer in estimate where game.catalog.takesMarketRate(offer.originalLane) {
            #expect(offer.demand?.season == (offer.lane.isSpecialist ? nil : .rivalCarriers))
            if !offer.lane.isSpecialist { ordinary += 1 }
        }
    }
    #expect(ordinary > 0)
    // With rivals or a shortage possible, a specialist's worst is calm:
    // the shortage would pay more and rivals are ineligible.
    let split = try demandRules {
        $0.seasonDays = 30
        $0.rivalPermille = 500
        $0.shortagePermille = 500
    }
    game = try docked(seed: 31, days: 100, rules: split)
    var specialists = 0
    for lane in game.catalog.freightLanes where game.catalog.takesMarketRate(lane) {
        let worst = game.state.freightDemand(for: lane, catalog: game.catalog, season: .worstPossible)
        #expect(worst?.season == (lane.isSpecialist ? nil : .rivalCarriers))
        if lane.isSpecialist { specialists += 1 }
    }
    #expect(specialists > 0)
}

@Test func aZeroRivalCutLeavesTheEstimateCalm() throws {
    let rules = try demandRules {
        $0.seasonDays = 30
        $0.rivalPermille = 600
        $0.rivalPercent = 0
        $0.shortagePermille = 400
    }
    let game = try docked(seed: 31, days: 100, rules: rules)
    var raised = 0
    for (estimate, drawn) in try landingBoards(game) {
        #expect(estimate.allSatisfy { $0.demand?.season == nil })
        for (offer, raw) in zip(estimate, drawn) {
            #expect(offer.lane.payment <= raw.lane.payment)
            if raw.demand?.season == .carrierShortage { raised += 1 }
        }
    }
    // Some seed really drew the shortage the estimate leaves out.
    #expect(raised > 0)
}

@Test func theOpeningCalmFollowsTheRulesOwnCalendar() throws {
    // Rivals are certain after the opening season; a year-long opening
    // season keeps the landing calm, a 30-day one does not.
    for days in [365, 30] {
        let rules = try demandRules {
            $0.seasonDays = days
            $0.rivalPermille = 1_000
            $0.shortagePermille = 0
        }
        let game = try docked(seed: 31, days: 100, rules: rules)
        let terms = try line(game.state, work: .freight)
        let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
        let leg = try search.quote(try #require(search.departures.first)).leg
        let arrival = try planner.project(leg, from: game.state, catalog: game.catalog).arrival
        let dock = LookaheadScenario(arrival: arrival, now: game.state, catalog: game.catalog, board: .conservative)
        let market = dock.state.board.offers.filter { game.catalog.takesMarketRate($0.originalLane) && !$0.lane.isSpecialist }
        #expect(!market.isEmpty)
        #expect(market.allSatisfy { $0.demand?.season == (days == 365 ? nil : .rivalCarriers) })
        #expect(dock.state.board.offers.map(\.lane.payment) == arrival.board.offers.map(\.lane.payment))
    }
}

@Test func livePricingStillReadsTheDrawnSeason() throws {
    let rules = try #require(GameContent.newCareer.catalog.freightDemand)
    let length = Int64(rules.seasonDays) * CoreLoopCommandHandler.gameDaySeconds
    for seed: UInt64 in [1, 17, 31, 104] {
        let game = try docked(seed: seed, days: 100)
        let issued = try #require(game.state.captain?.issued)
        #expect(game.now.elapsedSeconds - issued.elapsedSeconds >= length)
        // The seed's own roll for this buyer and season, as the rules state it.
        func drawn(_ lane: FreightLane, at time: GameTime) -> FreightDemand.Season? {
            let index = (time.elapsedSeconds - issued.elapsedSeconds) / length
            guard time > issued, index > 0 else { return nil }
            let roll = Int(GameState.seasonRoll(seed: seed, key: FreightHistory.buyer(lane.destination, lane.commodity),
                                                season: UInt64(index)) % 1_000)
            let kind: FreightDemand.Season? = roll < rules.rivalPermille ? (lane.isSpecialist ? nil : .rivalCarriers)
                : roll < rules.rivalPermille + rules.shortagePermille ? .carrierShortage : nil
            return rules.change(for: kind) == 0 ? nil : kind
        }
        // No deliveries yet, so supply and route pressure are zero and each
        // posted percent is the season's own.
        #expect(game.state.freightHistory == nil)
        var differs = false
        var seasons = 0
        for offer in game.state.board.offers
        where offer.eventID == nil && offer.commission == nil && game.catalog.takesMarketRate(offer.originalLane) {
            let lane = offer.originalLane
            let live = game.state.freightDemand(for: lane, catalog: game.catalog)
            #expect(live == game.state.freightDemand(for: lane, catalog: game.catalog, season: .drawn))
            #expect(live?.season == drawn(lane, at: game.now))
            // The board the live game posted, in its own posting's season.
            #expect(offer.demand?.season == drawn(lane, at: offer.postedAt))
            if drawn(lane, at: game.now) != nil { seasons += 1 }
            let worst = game.state.freightDemand(for: lane, catalog: game.catalog, season: .worstPossible)
            #expect((worst?.percent ?? 0) <= (live?.percent ?? 0))
            if worst != live { differs = true }
        }
        // Some buyers really are in a drawn season, and the draw is not
        // always the worst one.
        #expect(seasons > 0)
        if seed == 31 { #expect(differs) }
    }
}

// MARK: - A spot sale below the line's floor

@Test func aRefusedSpotSaleKeepsTheCargoAndStopsLikeTheLiveLine() throws {
    var game = try docked(seed: 31)
    try game.send(.setPaused(false))
    var terms = try line(game.state, work: .market)
    terms.service = false
    let before = game.state
    let search = try planner.standingDepartures(terms, from: before, catalog: game.catalog)
    let quote = try search.quote(try #require(search.departures.first))
    #expect(search.serviceCost == 0)
    // The same quote landed as projected, and after a price shock at the buyer.
    let clean = try planner.project(quote.leg, from: before, catalog: game.catalog)
    let flown = LookaheadLanding(clean, line: terms, serviceCost: 0)
    #expect(flown.stop == nil && flown.net == clean.net && flown.credits == clean.arrival.player.credits)
    let cargo = try #require(quote.plan.purchases.first?.commodity)
    var shocked = game.catalog
    shocked.stations[quote.leg.destination]?.marketRules[cargo]?.basePrice = 1
    let trip = try planner.project(quote.leg, from: before, catalog: shocked)
    let refused = LookaheadLanding(trip, line: terms, serviceCost: 0)
    #expect(refused.stop?.contains("kept aboard") == true)
    // The projection sold anyway; the landing takes nothing from that sale.
    #expect(trip.spotProceeds > 0)
    #expect(refused.credits == trip.arrival.player.credits - trip.spotProceeds)
    #expect(refused.credits == before.player.credits - quote.spent)
    #expect(refused.net < flown.net)

    // The live line, shocked the same way after it bought.
    try game.send(.schedule(.standing(terms), ship: game.ship))
    let flight = try #require(game.state.activeJourney)
    #expect(flight.destination == quote.leg.destination)
    #expect(before.player.credits - game.state.player.credits == quote.spent)
    game.catalog = shocked
    try game.send(.advanceTime(to: flight.arrivesAt))
    let stopped = try #require(game.state.orders.entries.first { $0.kind != .price })
    #expect(stopped.kind == OrderEntry.Kind.stopped)
    #expect(stopped.message.contains("kept aboard"))
    #expect(game.state.orders.active == nil)
    #expect(game.state.player.boardedShip?.lots.isEmpty == false)
    #expect(stopped.realizedNet == refused.net)
    #expect(game.state.player.credits == refused.credits)
}
