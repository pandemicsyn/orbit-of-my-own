import GameContent
import GameCore
import Testing
@testable import EconomyReport

// The --lookahead report's own options and the measured line it samples.

private func parse(_ line: String) throws -> ReportArguments {
    try ReportArguments(line.split(separator: " ").map(String.init))
}

@Test func lookaheadRefusesAPriorityNoStandingLineAccepts() throws {
    for line in ["--lookahead --priorities spot", "--lookahead --priorities balanced,spot",
                 "--lookahead --priorities spot --stops 1"] {
        do {
            _ = try LookaheadOptions(parse(line))
            Issue.record("\(line) was accepted")
        } catch let error as RouteSurveyError {
            #expect(error.description.contains("balanced, daily, perTrip"), "\(line)")
        }
    }
    let legal = try LookaheadOptions(parse("--lookahead --priorities balanced,daily,perTrip"))
    #expect(legal.priorities == [.balanced, .daily, .perTrip])
    // The recommendations report keeps its own spot priority.
    let recommendations = try parse("--recommendations --priority spot")
    #expect(recommendations.survey == "--recommendations")
    #expect(recommendations.values["--priority"].flatMap(TradePriority.init(rawValue:)) == .spot)
}

@Test func lookaheadHeaderStatesTheStandardTermsExactly() throws {
    let header = try LookaheadOptions(parse("--lookahead")).describe()
    #expect(header.contains("spend min(999999, max(500, cash − ⌊cash/4⌋)), reserve min(5000, ⌊cash/5⌋)"))
    let port = StationID(rawValue: "station.ceres-mining-one")
    for cash in [0, 1, 3, 7, 2_015, 2_017, 24_999, 25_003, 1_333_335, 9_999_999] {
        let line = standardLine(at: port, credits: cash, priority: .balanced, trips: 12)
        #expect(line.maximumSpend == min(999_999, max(500, cash - cash / 4)), "\(cash)")
        #expect(line.cashReserve == min(5_000, cash / 5), "\(cash)")
    }
}

/// The order log's entries, past any price-watch signal.
private func actions(_ game: Playthrough) -> [OrderEntry] { game.state.orders.entries.filter { $0.kind != .price } }

@Test func measuredStopsAreTheLinesOwnLandingsAndEndWithIt() throws {
    // Belt rat, world 1: three landings that leave again at once, then a
    // spot load to Mars.
    let mars = StationID(rawValue: "station.mars-arcadia-exchange")
    var game = try startAtCeres(origin: .beltRat, seed: 1)
    let port = try #require(game.state.player.currentStation)
    let line = standardLine(at: port, credits: game.state.player.credits, priority: .balanced, trips: 12)
    try game.send(.schedule(.standing(line), ship: game.ship))
    for docks in 1...3 {
        let flight = try #require(game.state.activeJourney)
        let wallet = game.state.player.credits
        let reached = try #require(try flyToNextStop(&game, trips: 12))
        guard case .docked(let dock, let trips) = reached else {
            Issue.record("expected a dock, got \(reached)")
            return
        }
        try #require(game.state.activeJourney != nil, "the line waited at landing \(docks)")
        // The line's own landing: this flight's receipt, credited exactly as
        // the line's arrival entry says, no orders and nothing left aboard.
        let log = actions(game)
        try #require(log.count >= 2 && log[0].kind == .departed && log[1].kind == .arrived)
        #expect(dock.state.ledger.latest?.id == flight.id)
        #expect(dock.state.currentTime == flight.arrivesAt)
        #expect(dock.state.player.credits == wallet + log[1].credits)
        #expect(dock.state.player.credits + log[0].credits == game.state.player.credits)
        #expect(dock.state.orders.active == nil)
        #expect(dock.state.player.boardedShip?.lots.isEmpty == true)
        #expect(trips == 12 - docks)
    }
    // A shock at the buyer after the line bought: the real landing keeps
    // the cargo and stops, so the measurement ends there.
    let flight = try #require(game.state.activeJourney)
    try #require(flight.destination == mars && flight.manifest.contract == nil && flight.manifest.passengers == nil)
    try #require(!flight.manifest.cargo.isEmpty)
    for item in flight.manifest.cargo.map(\.commodity) {
        game.catalog.stations[flight.destination]?.marketRules[item]?.basePrice = 1
    }
    let reached = try #require(try flyToNextStop(&game, trips: 12))
    guard case .ended(let reason) = reached else {
        Issue.record("expected the line to end, got \(reached)")
        return
    }
    #expect(reason.contains("Cargo kept aboard"))
    #expect(game.state.orders.active == nil)
    #expect(game.state.player.boardedShip?.lots.isEmpty == false)
}

@Test func aWaitingLineIsSampledAtItsRealDockAndEndsWhenTheWaitDoes() throws {
    // Belt rat, world 1, Ceres–Mars: stop 8 (the seventh landing) finds nothing above
    // the floor, waits its 30 days and stops.
    let mars = StationID(rawValue: "station.mars-arcadia-exchange")
    var game = try startAtCeres(origin: .beltRat, seed: 1)
    let port = try #require(game.state.player.currentStation)
    let line = standardLine(at: port, credits: game.state.player.credits, priority: .balanced, trips: 12, otherPort: mars)
    try game.send(.schedule(.standing(line), ship: game.ship))
    var waiting: Playthrough?
    for landings in 1...11 {
        let flight = try #require(game.state.activeJourney)
        let reached = try #require(try flyToNextStop(&game, trips: 12))
        guard case .docked(let dock, let trips) = reached else {
            Issue.record("expected a dock, got \(reached)")
            return
        }
        #expect(dock.state.orders.active == nil)
        #expect(dock.state.player.boardedShip?.lots.isEmpty == true)
        if game.state.activeJourney == nil {
            // Still at the berth: the sample is the real dock itself.
            #expect(game.state.orders.active?.retryDeparture != nil)
            #expect(dock.state.player == game.state.player)
            #expect(dock.state.currentTime == flight.arrivesAt && dock.state.ledger.latest?.id == flight.id)
            #expect(landings == 7 && trips == 12 - landings)
            waiting = dock
            break
        }
    }
    try #require(waiting != nil, "the line never waited")
    // Advancing through the wait: no landing, so no sample, until it stops.
    var ended: String?
    for _ in 1...10 {
        if let reached = try flyToNextStop(&game, trips: 12) {
            guard case .ended(let reason) = reached else {
                Issue.record("expected the wait to end the line, got \(reached)")
                return
            }
            ended = reason
            break
        }
        #expect(game.state.activeJourney == nil && game.state.orders.active != nil)
    }
    #expect(ended?.contains("below your 50 cr floor") == true)
    #expect(game.state.orders.active == nil)
}
