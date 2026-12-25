import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

// Weighing the next leg with beta 25's other terms: combined loads, service,
// circuits, the conservative second board and the line's last flights.

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")

private func weighed(_ line: StandingOrders) -> StandingOrders {
    var line = line
    line.weighsNextLeg = true
    return line
}

/// The beta 22 Pipit at Ceres with the opening water sold: the Vesta water
/// job on the board and a carry-on traveler for Vesta.
private func emptied() throws -> OrderTestRun {
    var game = try OrderTestRun(origin: .ownName, seed: 31)
    let port = try #require(game.state.player.currentStation)
    for (item, count) in (game.state.player.boardedShip?.cargo ?? [:]).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
        try game.send(.sell(commodity: item, quantity: count, station: port, ship: game.ship))
    }
    try game.send(.setPaused(false))
    return game
}

/// A signed captain at Ceres with an empty hold, `days` after the license.
private func docked(seed: UInt64, days: Int) throws -> OrderTestRun {
    var game = try OrderTestRun(origin: .dockworker, seed: seed)
    let port = try #require(game.state.player.currentStation)
    for (item, quantity) in (game.state.player.boardedShip?.cargo ?? [:]).sorted(by: { $0.key.rawValue < $1.key.rawValue }) where quantity > 0 {
        try game.send(.sell(commodity: item, quantity: quantity, station: port, ship: game.ship))
    }
    try game.send(.advanceTime(to: game.now.addingDays(days)))
    return game
}

/// Docked at Mars with an empty hold after the opening delivery.
private func atMars() throws -> OrderTestRun {
    var game = try OrderTestRun()
    let leg = try game.first()
    try game.send(.schedule(.route([leg]), ship: game.ship))
    try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
    try game.send(.setPaused(false))
    #expect(game.state.player.currentStation == mars && game.state.player.boardedShip?.lots.isEmpty == true)
    return game
}

/// The roadmap's Ceres → Mars → Vesta → Ceres circuit, weighed.
private func circuit(trips: Int) -> StandingOrders {
    weighed(StandingOrders(home: ceres, circuitStops: [mars, vesta], work: .mixed, trips: trips, maximumSpend: 6_000,
                           cashReserve: 200, fuelReserve: 2, minimumNet: 1, waitDays: 60, service: true))
}

/// Step the scheduler until the orders end, recording every departure.
private func fly(_ game: inout OrderTestRun) throws -> [ActiveJourney] {
    var flights = game.state.activeJourney.map { [$0] } ?? []
    while game.state.orders.active != nil {
        try game.send(.advanceTime(to: #require(game.state.schedule.nextBoundary)))
        if let flight = game.state.activeJourney, flights.last?.id != flight.id { flights.append(flight) }
    }
    return flights
}

private func openLine(_ state: GameState, trips: Int = 12) throws -> StandingOrders {
    let credits = state.player.credits
    return weighed(StandingOrders(home: try #require(state.player.currentStation), work: .mixed, priority: .perTrip,
                                  trips: trips, maximumSpend: min(999_999, max(500, credits - credits / 4)),
                                  cashReserve: min(5_000, credits / 5), fuelReserve: 2, minimumNet: 50))
}

private func reloaded(_ state: GameState, _ catalog: GameCatalog) throws -> GameState {
    let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
    return try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved)).state.restored(in: catalog)
}

/// What the preview says the line will fly first, and what approving it flies.
private func expectPreviewIsFlown(_ line: StandingOrders, _ game: inout OrderTestRun,
                                  sourceLocation: SourceLocation = #_sourceLocation) throws -> StandingPreview {
    let preview = try planner.standingPreview(line, from: game.state, catalog: game.catalog)
    let choice = try planner.standingChoice(line, from: game.state, catalog: game.catalog)
    let load = try planner.nextStandingLoad(line, from: game.state, catalog: game.catalog)
    #expect(preview.first.plan == choice.quote.plan && load.plan == choice.quote.plan, sourceLocation: sourceLocation)
    #expect(preview.first.spent == load.spent && preview.first.leg == load.leg, sourceLocation: sourceLocation)
    #expect(preview.weighing?.decision == choice.weighing?.decision, sourceLocation: sourceLocation)
    let credits = game.state.player.credits
    try game.send(.schedule(.standing(line), ship: game.ship))
    let journey = try #require(game.state.activeJourney, sourceLocation: sourceLocation)
    #expect(journey.destination == preview.first.plan.destination, sourceLocation: sourceLocation)
    #expect(journey.manifest == preview.first.plan.forecast.manifest, sourceLocation: sourceLocation)
    #expect(credits - game.state.player.credits == preview.first.spent, sourceLocation: sourceLocation)
    return preview
}

struct StandingNextLegTermsTests {
    @Test func combinedLoadsAreWeighedAsTheirOwnLoadsAndFlyAsPreviewed() throws {
        var game = try emptied()
        let line = weighed(StandingOrders(home: ceres, work: .mixed, trips: 3, maximumSpend: 6_000, cashReserve: 200,
                                          fuelReserve: 2, minimumNet: 20, waitDays: 30, combinesLoads: true))
        let search = try planner.standingDepartures(line, from: game.state, catalog: game.catalog)
        // The board offers the Vesta water job alone and with the traveler.
        let paired = try #require(search.departures.first { $0.offer != nil && $0.cabin != nil })
        let alone = try #require(search.departures.first { $0.offer?.id == paired.offer?.id && $0.cabin == nil })
        #expect(GameTransferPlanner.lookaheadKey(paired) != GameTransferPlanner.lookaheadKey(alone))
        // The comparison takes the first four distinct loads: each burn of
        // the same load is one load, and the pairing is a load of its own.
        let comparison = try planner.standingLookahead(line, from: game.state, catalog: game.catalog, candidates: 4)
        let keys = comparison.candidates.map { GameTransferPlanner.lookaheadKey($0.first.plan) }
        #expect(Set(keys).count == keys.count && keys.count <= LookaheadLimits.maximumCandidates)
        var seen: Set<String> = []
        let distinct = search.departures.filter { seen.insert(GameTransferPlanner.lookaheadKey($0)).inserted }
        #expect(keys == distinct.prefix(4).map(GameTransferPlanner.lookaheadKey))
        #expect(search.departures.count > distinct.count, "The board should offer one load at several burns.")
        // Both settings together: the preview's first flight is the flight.
        let choice = try planner.standingChoice(line, from: game.state, catalog: game.catalog)
        #expect(choice.weighing?.compared == keys.count)
        _ = try expectPreviewIsFlown(line, &game)
        // And the run flies the same with or without an absence.
        let away = try game.sleep(60 * 60 * 24 * 30)
        _ = try fly(&game)
        #expect(away.state.ledger == game.state.ledger && away.state.player == game.state.player)
    }

    @Test func serviceIsPaidOnceForTheFlightAndNotAgainInItsComparison() throws {
        var game = try docked(seed: 17, days: 100)
        game.state.player.ownedShips[game.ship]?.condition = ShipWear.reserve - 20
        var line = try openLine(game.state, trips: 3)
        line.service = true
        let choice = try planner.standingChoice(line, from: game.state, catalog: game.catalog)
        let flown = try #require(choice.weighing?.flown)
        #expect(choice.quote.serviceCost > 0)
        #expect(flown.first.serviceCost == choice.quote.serviceCost && flown.first.spent == choice.quote.spent)
        // The second leg leaves a freshly serviced hull and pays no repair.
        let next = try #require(choice.weighing?.possibleNext)
        #expect(next.serviceCost == 0 && flown.totalNet == flown.first.projectedNet + next.net)
        // Every departure it was weighed against pays the same repair once.
        let other = try #require(choice.weighing?.alternative)
        #expect(other.first.serviceCost == choice.quote.serviceCost && other.first.rank != flown.first.rank)
        let credits = game.state.player.credits
        let preview = try expectPreviewIsFlown(line, &game)
        #expect(preview.first.serviceCost == choice.quote.serviceCost)
        #expect(game.state.orders.latest?.money?.service == choice.quote.serviceCost)
        #expect(credits - game.state.player.credits == choice.quote.spent)
        #expect(game.state.orders.standing?.currentService == choice.quote.serviceCost)
    }

    @Test func aWeighedCircuitLooksAheadInRotationFromEveryStop() throws {
        var game = try atMars()
        let circuit = circuit(trips: 5)
        let ports = try #require(circuit.routePorts)
        #expect(ports == [ceres, mars, vesta])
        // At each stop, the rotated line weighs only the next stop, then
        // the one after it, from a dock with the same public board.
        var weighedStops = 0
        for port in ports {
            var state = game.state
            state.player.currentStation = port
            state.board = FreightBoard.posted(for: state, catalog: game.catalog)
            let line = try #require(circuit.starting(at: port))
            let next = try #require(circuit.nextPort(from: port)), after = try #require(circuit.nextPort(from: next))
            let comparison = try planner.standingLookahead(line, from: state, catalog: game.catalog, candidates: 4)
            #expect(!comparison.candidates.isEmpty)
            for candidate in comparison.candidates {
                #expect(candidate.first.destination == next)
                if case .next(let leg) = candidate.then { #expect(leg.destination == after) }
            }
            let choice = try planner.standingChoice(line, from: state, catalog: game.catalog)
            #expect(choice.quote.plan.destination == next)
            let weighing = try #require(choice.weighing)
            if case .fallback = weighing.decision {} else {
                weighedStops += 1
                #expect(try #require(weighing.possibleNext).destination == after)
            }
            // The preview's forecast return is the weighed second leg.
            let preview = try planner.standingPreview(line, from: state, catalog: game.catalog)
            #expect(preview.first.plan == choice.quote.plan)
            if let possible = choice.weighing?.possibleNext {
                let back = try #require(preview.returning)
                #expect(back.plan.destination == possible.destination)
                #expect(back.spent == possible.spent)
                #expect(back.net == possible.net)
            }
            // A circuit not rotated to start here is refused, as before.
            if port != circuit.home {
                #expect(throws: CommandRejection.self) {
                    try planner.standingPreview(circuit, from: state, catalog: game.catalog)
                }
            }
        }
        #expect(weighedStops > 0, "Some stop should really weigh its next leg.")
        // Flown from Mars, every departure keeps to the rotation.
        let line = try #require(circuit.starting(at: mars))
        _ = try expectPreviewIsFlown(line, &game)
        let offline = try game.sleep(60 * 60 * 24 * 14)
        let flights: [ActiveJourney] = try fly(&game)
        #expect(flights.map { $0.destination } == [vesta, ceres, mars, vesta, ceres])
        #expect(game.state.orders.standing?.end?.reason == OrderReason.flightsComplete(5))
        #expect(offline.state == game.state)
    }

    @Test func theSecondLegIsSearchedOnTheConservativeBoard() throws {
        let game = try docked(seed: 17, days: 100)
        // A fixed two-port line: the second leg is the way back.
        let line = weighed(try openLine(game.state, trips: 4).with(otherPort: vesta))
        let choice = try planner.standingChoice(line, from: game.state, catalog: game.catalog)
        let flown = try #require(choice.weighing?.flown)
        let next = try #require(choice.weighing?.possibleNext)
        #expect(flown.first.destination == vesta && next.destination == ceres)
        // Projected landing, then the board as the captain can know it.
        var serviced = game.state
        if choice.quote.serviceCost > 0 {
            _ = try serviced.service(try serviced.serviceQuote(for: game.ship, catalog: game.catalog), catalog: game.catalog)
        }
        let arrival = try planner.project(choice.quote.leg, from: serviced, catalog: game.catalog).arrival
        let known = LookaheadScenario(arrival: arrival, now: game.state, catalog: game.catalog, board: .conservative)
        let back = try planner.standingDepartures(line, from: known.state, catalog: known.catalog).best()
        #expect(back.plan == next.plan && back.spent == next.spent && back.net == next.net)
        #expect(flown.passengersPublished == known.passengersPublished)
        // The raw landing is not what was searched; the preview uses the
        // same known board for its forecast return.
        let preview = try planner.standingPreview(line, from: game.state, catalog: game.catalog)
        let returning = try #require(preview.returning)
        #expect(returning.plan == next.plan && returning.net == next.net)
        // An unweighed line keeps its beta 24 return, searched on the raw landing.
        var plain = line
        plain.weighsNextLeg = false
        let raw = try planner.standingPreview(plain, from: game.state, catalog: game.catalog)
        let first = try planner.standingDepartures(plain, from: game.state, catalog: game.catalog).best()
        let landing = try planner.project(first.leg, from: game.state, catalog: game.catalog).arrival
        let rawBack = try planner.standingDepartures(plain, from: landing, catalog: game.catalog).best()
        #expect(try #require(raw.returning).plan == rawBack.plan)
    }

    @Test func theLastFlightsAreTheLinesOwnAfterAReload() throws {
        var game = try docked(seed: 17, days: 100)
        let line = try openLine(game.state, trips: 2)
        let preview = try expectPreviewIsFlown(line, &game)
        #expect(preview.weighing?.flightsLeft == 2)
        #expect(preview.weighing?.decision != .fallback(.lastFlight))
        // Land and settle, and stop at the dock before the order step
        // chooses the last departure.
        let flight = try #require(game.state.activeJourney)
        var dock = game.state
        _ = try dock.advanceTravel(to: flight.arrivesAt, catalog: game.catalog)
        try engine.processOrder(try #require(dock.orders.active), after: flight, in: &dock, catalog: game.catalog)
        let run = try #require(dock.orders.active)
        #expect(run.index == 1 && dock.activeJourney == nil)
        let restored = try reloaded(dock, game.catalog)
        #expect(restored.orders.active == run)
        // Here, and after a reload, the last flight weighs nothing and flies
        // the line's own one-leg pick.
        let until = run.issued.addingDays(TradeInstruction.maximumRouteDays)
        var departed: [GameState] = []
        for state in [dock, restored] {
            let search = try planner.standingDepartures(line, from: state, catalog: game.catalog)
            let last = try planner.standingChoice(search, from: state, catalog: game.catalog,
                                                  flightsLeft: line.trips - run.index, until: until)
            #expect(last.weighing?.decision == .fallback(.lastFlight))
            #expect(last.quote.plan == (try search.best()).plan)
            var next = state
            try engine.processOrder(run, after: nil, in: &next, catalog: game.catalog)
            let journey = try #require(next.activeJourney)
            #expect(journey.destination == last.quote.plan.destination)
            #expect(journey.manifest.forecastNet == last.quote.plan.forecast.net)
            #expect(state.player.credits - next.player.credits == last.quote.spent)
            departed.append(next)
        }
        #expect(departed[0].activeJourney == departed[1].activeJourney && departed[0].player == departed[1].player)
        // The scheduler and a resumed save end the line in the same place.
        var resumed = game
        resumed.state = departed[1]
        _ = try fly(&game)
        _ = try fly(&resumed)
        #expect(game.state.orders.standing?.arrived == 2)
        #expect(resumed.state.ledger == game.state.ledger && resumed.state.player == game.state.player)
        #expect(resumed.state.orders.standing == game.state.orders.standing)
    }
}

private extension StandingOrders {
    func with(otherPort: StationID) -> StandingOrders {
        var line = self
        line.otherPort = otherPort
        return line
    }
}
