import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let titan = StationID(rawValue: "station.titan-stillwater")

private let mismatch = "The captain’s standing orders do not match this ship or port."

/// Fails unless `body` throws the rejection with `message`.
private func expectRejection(_ message: String, sourceLocation: SourceLocation = #_sourceLocation,
                             _ body: () throws -> Void) {
    do {
        try body()
        Issue.record("Expected: \(message)", sourceLocation: sourceLocation)
    } catch let issue as CommandRejection {
        #expect(issue.message == message, sourceLocation: sourceLocation)
    } catch {
        Issue.record(error, sourceLocation: sourceLocation)
    }
}

private extension OrderTestRun {
    /// Docked at Mars with an empty hold after the opening delivery.
    static func atMars() throws -> OrderTestRun {
        var game = try OrderTestRun()
        let leg = try game.first()
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
        try game.send(.setPaused(false))
        #expect(game.state.player.currentStation == mars)
        #expect(game.state.player.boardedShip?.lots.isEmpty == true)
        return game
    }

    /// The roadmap's Ceres → Mars → Vesta → Ceres circuit.
    static func circuit(trips: Int = 5, work: StandingOrders.Work = .mixed, waitDays: Int = 60) -> StandingOrders {
        StandingOrders(home: ceres, circuitStops: [mars, vesta], work: work, trips: trips, maximumSpend: 6_000,
                       cashReserve: 200, fuelReserve: 2, minimumNet: 1, waitDays: waitDays, service: true)
    }

    /// Step the scheduler until the orders end, recording every departure.
    mutating func fly(limit: Int = 400, each: (inout OrderTestRun) throws -> Void = { _ in }) throws -> [ActiveJourney] {
        var flights: [ActiveJourney] = []
        for _ in 0..<limit {
            guard state.orders.active != nil, let step = state.schedule.nextBoundary else { break }
            try send(.advanceTime(to: step))
            if let flight = state.activeJourney, flights.last?.id != flight.id { flights.append(flight) }
            try each(&self)
        }
        return flights
    }

    /// `state` with its running order's run index replaced, as a tampered
    /// save would restore it.
    func withRunIndex(_ index: Int) throws -> GameState {
        let data = try JSONEncoder().encode(try #require(state.orders.active))
        var run = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(run["index"] != nil)
        run["index"] = index
        var copy = state
        copy.orders.active = try JSONDecoder().decode(OrderRun.self, from: JSONSerialization.data(withJSONObject: run))
        #expect(copy.orders.active?.index == index)
        return copy
    }
}

struct StandingCircuitTests {
    @Test func routeTermsRotateWholeAndOldLinesKeepTheirShape() throws {
        var circuit = OrderTestRun.circuit()
        circuit.stopAtCash = 9_999
        circuit.priority = .perTrip
        #expect(circuit.routePorts == [ceres, mars, vesta])
        #expect(circuit.nextPort(from: ceres) == mars && circuit.nextPort(from: mars) == vesta)
        #expect(circuit.nextPort(from: vesta) == ceres && circuit.nextPort(from: earth) == nil)
        let rotated = try #require(circuit.starting(at: vesta))
        #expect(rotated.home == vesta && rotated.circuitStops == [ceres, mars] && rotated.otherPort == nil)
        // Every other term, the cash goal included, is the original's.
        #expect(try #require(rotated.starting(at: ceres)) == circuit)
        #expect(circuit.starting(at: ceres) == circuit)
        #expect(circuit.starting(at: earth) == nil)

        let pair = StandingOrders(home: ceres, otherPort: mars, maximumSpend: 500, cashReserve: 10)
        #expect(pair.routePorts == [ceres, mars] && pair.circuitStops == nil)
        #expect(pair.nextPort(from: mars) == ceres && pair.nextPort(from: vesta) == nil)
        let back = try #require(pair.starting(at: mars))
        #expect(back.home == mars && back.otherPort == ceres)
        #expect(pair.starting(at: vesta) == nil)
        #expect(pair.destinations(from: ceres) == [mars] && pair.destinations(from: mars) == [ceres])

        var open = StandingOrders(home: ceres, maximumSpend: 500, cashReserve: 10)
        open.stopAtCash = 4_000
        #expect(open.routePorts == nil && open.nextPort(from: ceres) == nil && open.destinations(from: ceres) == nil)
        let rebased = try #require(open.starting(at: titan))
        #expect(rebased.home == titan && rebased.stopAtCash == 4_000)
        #expect(try #require(rebased.starting(at: ceres)) == open)
        // Off the route a circuit names no destination: it never opens up.
        #expect(circuit.destinations(from: earth) == [])
        #expect(circuit.destinations(from: vesta) == [ceres])

        // Older lines save exactly the keys they always did and still load.
        for line in [pair, open] {
            let data = try JSONEncoder().encode(line)
            let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
            #expect(!keys.contains("circuitStops"))
            #expect(try JSONDecoder().decode(StandingOrders.self, from: data) == line)
        }
        let saved = try JSONEncoder().encode(circuit)
        #expect(try JSONDecoder().decode(StandingOrders.self, from: saved) == circuit)
    }

    @Test func malformedCircuitsAreRefusedBeforeAnythingIsBought() throws {
        let game = try OrderTestRun.atMars()
        let start = try #require(OrderTestRun.circuit().starting(at: mars))
        let catalog = game.catalog
        var bad: [StandingOrders] = []
        for stops in [[], [vesta], [vesta, vesta], [vesta, mars], [vesta, ceres, earth, titan, .init(rawValue: "station.venus-aerostat-exchange"),
                                                                    .init(rawValue: "station.mercury-helios-forge")],
                      [vesta, .init(rawValue: "station.nowhere")]] as [[StationID]] {
            var line = start
            line.circuitStops = stops
            bad.append(line)
        }
        var both = start
        both.otherPort = vesta
        bad.append(both)
        both.otherPort = mars
        bad.append(both)
        for line in bad {
            expectRejection("Choose a circuit of three to six different ports.") { try line.validate(in: catalog) }
            #expect(throws: CommandRejection.self) { try planner.standingPreview(line, from: game.state, catalog: catalog) }
            game.reject(.schedule(.standing(line), ship: game.ship))
        }
        // Six distinct ports is the longest circuit allowed.
        var longest = start
        longest.circuitStops = [vesta, ceres, earth, titan, .init(rawValue: "station.venus-aerostat-exchange")]
        try longest.validate(in: catalog)
    }

    @Test func aThreePortCircuitFliesInOrderWrapsHomeAndEndsPartWayRound() throws {
        var game = try OrderTestRun.atMars()
        let line = try #require(OrderTestRun.circuit(trips: 5).starting(at: mars))
        #expect(line.routePorts == [mars, vesta, ceres])
        let preview = try planner.standingPreview(line, from: game.state, catalog: game.catalog)
        #expect(preview.first.plan.destination == vesta)
        #expect(try #require(preview.returning).plan.destination == ceres)
        let compared = try planner.standingLookahead(line, from: game.state, catalog: game.catalog)
        #expect(!compared.candidates.isEmpty)
        for candidate in compared.candidates {
            #expect(candidate.first.destination == vesta)
            if case .next(let leg) = candidate.then { #expect(leg.destination == ceres) }
        }
        let credits = game.state.player.credits
        try game.send(.schedule(.standing(line), ship: game.ship))
        #expect(game.state.orders.entries.contains {
            $0.kind == .approved && $0.message.contains("Circuit Mars Arcadia Exchange → Vesta Quiet Works → Ceres Mining Station One → Mars Arcadia Exchange.")
        })
        #expect(credits - game.state.player.credits == preview.first.spent)
        let offline = try game.sleep(60 * 60 * 24 * 14)
        var flights = try #require(game.state.activeJourney.map { [$0] })
        flights += try game.fly()
        // One complete circuit and the first two legs of the next, in order.
        #expect(flights.map(\.origin) == [mars, vesta, ceres, mars, vesta])
        #expect(flights.map(\.destination) == [vesta, ceres, mars, vesta, ceres])
        let summary = try #require(game.state.orders.standing)
        #expect(summary.arrived == 5 && summary.end?.reason == .flightsComplete(5))
        #expect(game.state.orders.active == nil && game.state.player.currentStation == ceres)
        #expect(!game.state.orders.entries.contains { $0.kind == .waiting || $0.kind == .stopped })
        // A long absence flies the same circuit as the foreground.
        #expect(offline.state == game.state)
    }

    @Test func pauseAndReloadKeepTheNextStopInFlightAndWhileSeeking() throws {
        var game = try OrderTestRun.atMars()
        let line = try #require(OrderTestRun.circuit(trips: 4).starting(at: mars))
        try game.send(.schedule(.standing(line), ship: game.ship))
        // Land at Vesta and depart for Ceres, then pause the second leg.
        let first = try #require(game.state.activeJourney)
        try game.send(.advanceTime(to: first.arrivesAt))
        let second = try #require(game.state.activeJourney)
        #expect(second.origin == vesta && second.destination == ceres)
        try game.send(.setPaused(true))
        let paused = try game.sleep()
        #expect(paused.state == game.state)
        try paused.state.checkOrders(catalog: game.catalog)
        // A flight diverted to a port off its leg, or a run index that names
        // another leg, cannot be restored.
        var diverted = game.state
        diverted.activeJourney?.destination = mars
        expectRejection(mismatch) { try diverted.checkOrders(catalog: game.catalog) }
        var skipped = try game.withRunIndex(2)
        skipped.orders.standing?.arrived = 2
        expectRejection(mismatch) { try skipped.checkOrders(catalog: game.catalog) }
        try game.send(.setPaused(false))
        let flights = try game.fly()
        #expect(flights.map(\.destination) == [mars, vesta])
        #expect(game.state.orders.standing?.arrived == 4 && game.state.player.currentStation == vesta)
    }

    @Test func aBlockedStopWaitsThenStopsThereAndNeverSkipsAhead() throws {
        var game = try OrderTestRun.atMars()
        let line = try #require(OrderTestRun.circuit(trips: 6, work: .market, waitDays: 12).starting(at: mars))
        try game.send(.schedule(.standing(line), ship: game.ship))
        let first = try #require(game.state.activeJourney)
        #expect(first.destination == vesta)
        // While the ship is away, Ceres stops paying for anything.
        for item in game.catalog.stations[ceres]?.marketRules.keys.map({ $0 }) ?? [] {
            game.catalog.stations[ceres]?.marketRules[item]?.basePrice = 1
        }
        let open = StandingOrders(home: vesta, work: .market, trips: 1, maximumSpend: 6_000,
                                  cashReserve: 200, fuelReserve: 2, minimumNet: 1)
        try game.send(.advanceTime(to: first.arrivesAt))
        #expect(game.state.activeJourney == nil && game.state.player.currentStation == vesta)
        #expect(game.state.orders.latest?.kind == .waiting)
        let run = try #require(game.state.orders.active)
        #expect(run.index == 1 && run.waitingSince == first.arrivesAt)
        // Open routing would fly from here; the circuit does not skip Ceres.
        #expect(try planner.nextStandingLoad(open, from: game.state, catalog: game.catalog).plan.destination != ceres)
        let search = try planner.standingDepartures(line, from: game.state, catalog: game.catalog)
        #expect(search.departures.isEmpty)
        // Loads to Ceres still exist, but every one loses money there.
        if case .belowFloor(let best, let floor)? = search.shortfall { #expect(best < floor) } else {
            Issue.record("Expected only loss-making loads to Ceres, got \(String(describing: search.shortfall))")
        }
        // A reload while seeking keeps the stop; one moved off it is refused.
        let reloaded = try game.sleep(60)
        try reloaded.state.checkOrders(catalog: game.catalog)
        #expect(reloaded.state.orders.active?.index == 1 && reloaded.state.player.currentStation == vesta)
        var moved = game.state
        moved.player.currentStation = mars
        expectRejection(mismatch) { try moved.checkOrders(catalog: game.catalog) }
        var tampered = game
        tampered.state = moved
        tampered.reject(.advanceTime(to: try #require(moved.schedule.nextBoundary)))
        // Executed directly, the run refuses to search, wait or fly elsewhere.
        let seeking = try #require(moved.orders.active)
        var executed = moved
        executed.currentTime = try #require(seeking.nextCheck)
        expectRejection("The circuit is not docked at its next stop.") {
            try engine.processOrder(seeking, after: nil, in: &executed, catalog: game.catalog)
        }

        let flights = try game.fly()
        #expect(flights.isEmpty)
        #expect(game.state.orders.active == nil && game.state.orders.latest?.kind == .stopped)
        #expect(game.state.player.currentStation == vesta && game.state.orders.standing?.arrived == 1)
        #expect(game.state.currentTime == first.arrivesAt.addingDays(12))
    }

    @Test func aCircuitStartsOnlyAtItsFirstPortUnlessRotated() throws {
        var game = try OrderTestRun.atMars()
        let line = OrderTestRun.circuit()
        #expect(line.home == ceres)
        game.reject(.schedule(.standing(line), ship: game.ship))
        #expect(throws: CommandRejection.self) { try planner.standingPreview(line, from: game.state, catalog: game.catalog) }
        #expect(throws: CommandRejection.self) { try planner.standingLookahead(line, from: game.state, catalog: game.catalog) }
        // A port off the route has no next stop and nothing to search.
        let elsewhere = StandingOrders(home: vesta, circuitStops: [ceres, earth], work: .mixed, maximumSpend: 6_000, cashReserve: 200)
        #expect(elsewhere.starting(at: mars) == nil)
        #expect(throws: CommandRejection.self) { try planner.standingDepartures(elsewhere, from: game.state, catalog: game.catalog) }
        game.reject(.schedule(.standing(elsewhere), ship: game.ship))
        let rotated = try #require(line.starting(at: mars))
        try game.send(.schedule(.standing(rotated), ship: game.ship))
        #expect(game.state.activeJourney?.destination == vesta)
    }

    @Test func aCashTargetEndsTheCircuitAtTheStopThatReachesIt() throws {
        var game = try OrderTestRun.atMars()
        var line = try #require(OrderTestRun.circuit(trips: 30).starting(at: mars))
        let landing = try #require(planner.standingLookahead(line, from: game.state, catalog: game.catalog).linePick)
        // A goal the first landing reaches pauses the circuit at Vesta.
        line.stopAtCash = landing.first.creditsAtArrival
        let early = try planner.standingPreview(line, from: game.state, catalog: game.catalog)
        if case .cashTarget(let cash, _) = early.next { #expect(cash == landing.first.creditsAtArrival) } else {
            Issue.record("The first landing should reach the target")
        }
        // One just beyond it is reached later on the circuit, in order.
        line.stopAtCash = landing.first.creditsAtArrival + 1
        let target = try #require(line.stopAtCash)
        #expect(try #require(line.starting(at: vesta)).stopAtCash == target)
        let start = try planner.standingPreview(line, from: game.state, catalog: game.catalog)
        #expect(start.first.plan.destination == vesta && start.returning?.plan.destination == ceres)
        try game.send(.schedule(.standing(line), ship: game.ship))
        let flights = try #require(game.state.activeJourney.map { [$0] }) + game.fly()
        let summary = try #require(game.state.orders.standing)
        #expect(summary.terms.stopAtCash == target && summary.end?.kind == .arrived)
        #expect(flights.count >= 2 && summary.arrived == flights.count && summary.arrived < line.trips)
        #expect(game.state.player.credits >= target && game.state.player.currentStation == flights.last?.destination)
        #expect(flights.map(\.destination) == Array([vesta, ceres, mars, vesta, ceres, mars].prefix(flights.count)))
        if case .cashTarget(_, let goal)? = summary.end?.reason { #expect(goal == target) } else { Issue.record("No cash target") }
    }
}

/// What beta 24's `OrderRun` decoder requires before anything else: a
/// saved `instruction`, read with `c.decode(TradeInstruction.self,
/// forKey: .instruction)` in 4a9b7bb's OrderLifecycle.swift.
private struct Beta24RunShape: Decodable {
    let ship: ShipID
    let issued: GameTime
    let instruction: TradeInstruction
    let index: Int
}

private func object(_ value: some Encodable) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
}

private func decodeRun(_ object: [String: Any]) throws -> OrderRun {
    try JSONDecoder().decode(OrderRun.self, from: JSONSerialization.data(withJSONObject: object))
}

/// Every value saved under `key` anywhere in `tree`.
private func values(forKey key: String, in tree: Any) -> [Any] {
    if let dictionary = tree as? [String: Any] {
        return (dictionary[key].map { [$0] } ?? []) + dictionary.values.flatMap { values(forKey: key, in: $0) }
    }
    return (tree as? [Any])?.flatMap { values(forKey: key, in: $0) } ?? []
}

/// Drop each standing summary's `activity` from a saved tree, as beta 24
/// wrote it; returns how many were dropped.
private func removeActivity(from tree: inout Any) -> Int {
    if var dictionary = tree as? [String: Any] {
        var removed = 0
        if dictionary["terms"] != nil, dictionary["started"] != nil, dictionary.removeValue(forKey: "activity") != nil {
            removed = 1
        }
        for (key, value) in dictionary {
            var child = value
            let count = removeActivity(from: &child)
            if count > 0 { dictionary[key] = child; removed += count }
        }
        tree = dictionary
        return removed
    }
    if var array = tree as? [Any] {
        var removed = 0
        for index in array.indices { removed += removeActivity(from: &array[index]) }
        tree = array
        return removed
    }
    return 0
}

struct StandingCircuitSaveTests {
    @Test func aRunningCircuitSavesSoBeta24RefusesItAndThisBuildResumesIt() throws {
        var game = try OrderTestRun.atMars()
        let line = try #require(OrderTestRun.circuit(trips: 5).starting(at: mars))
        try game.send(.schedule(.standing(line), ship: game.ship))
        try game.send(.setPaused(true))
        let active = try #require(game.state.orders.active)
        let saved = try object(active)
        #expect(saved["instruction"] == nil && saved["extendedInstruction"] != nil)
        // Beta 24 requires `instruction`, so it refuses the run and the save.
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Beta24RunShape.self, from: JSONEncoder().encode(active))
        }
        // Nowhere in the save does an instruction an older reader sees name a circuit.
        let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
        let tree = try JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope))
        #expect(values(forKey: "extendedInstruction", in: tree).count == 1)
        #expect(!values(forKey: "instruction", in: tree).contains { !values(forKey: "circuitStops", in: $0).isEmpty })
        // This build restores, checks and resumes it in order.
        #expect(try decodeRun(saved) == active)
        #expect(try game.sleep().state == game.state)
        try game.send(.setPaused(false))
        let flights = try #require(game.state.activeJourney.map { [$0] }) + game.fly()
        #expect(flights.map(\.destination) == [vesta, ceres, mars, vesta, ceres])
        #expect(game.state.orders.standing?.end?.reason == .flightsComplete(5))
    }

    @Test func beta24OrdersReadAndSaveByteForByte() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for scenario in Beta24Scenario.allCases {
            let old = Data(scenario.beta24.utf8)
            let read = try JSONDecoder().decode(CaptainOrders.self, from: old)
            // Beta 24's own bytes read and save back unchanged, with no record.
            #expect(try encoder.encode(read) == old)
            #expect(read.standing?.activity == nil)
            let run = try #require(values(forKey: "active", in: JSONSerialization.jsonObject(with: old)).first as? [String: Any])
            #expect(run["instruction"] != nil && run["extendedInstruction"] == nil)
            _ = try JSONDecoder().decode(Beta24RunShape.self, from: JSONSerialization.data(withJSONObject: run))
            // Built afresh by this build, a standing approval also opens its
            // empty activity record. Everything else, the running order
            // included, is beta 24's to the byte.
            var built = try scenario.orders()
            let fresh = try #require(JSONSerialization.jsonObject(with: encoder.encode(built)) as? [String: Any])
            if read.standing == nil {
                #expect(built.standing == nil)
            } else {
                #expect(built.standing?.activity == StandingActivity(fromApproval: true))
                built.standing?.activity = nil
            }
            #expect(built == read)
            #expect(try encoder.encode(built) == old)
            let oldTree = try #require(JSONSerialization.jsonObject(with: old) as? [String: Any])
            var trimmed = fresh
            if var standing = trimmed["standing"] as? [String: Any] {
                #expect(standing.removeValue(forKey: "activity") != nil)
                trimmed["standing"] = standing
            }
            #expect(NSDictionary(dictionary: trimmed).isEqual(to: oldTree))
            #expect(NSDictionary(dictionary: try #require(fresh["active"] as? [String: Any])).isEqual(to: run))
        }
    }

    @Test(arguments: [0, 1])
    func aRunningBeta24LineWithoutActivityRestoresAndResumes(landedBeforeSave: Int) throws {
        let old = try JSONDecoder().decode(CaptainOrders.self, from: Data(Beta24Scenario.openInFlight.beta24.utf8))
        var game = try OrderTestRun.atMars()
        try game.send(.schedule(.standing(try #require(old.active?.standing)), ship: game.ship))
        for _ in 0..<landedBeforeSave {
            try game.send(.advanceTime(to: try #require(game.state.activeJourney).arrivesAt))
        }
        try game.send(.setPaused(true))
        #expect(game.state.orders.standing?.arrived == landedBeforeSave && game.state.activeJourney != nil)
        // Saved without the summary's record, as beta 24 shapes it; before a
        // landing these are exactly the beta 24 fixture's orders (below).
        let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
        var tree = try JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope))
        #expect(removeActivity(from: &tree) == 1)
        let restored = try JSONDecoder().decode(SaveEnvelope.self, from: JSONSerialization.data(withJSONObject: tree))
        var expected = game.state.orders
        expected.standing?.activity = nil
        #expect(restored.state.orders == expected && restored.state.orders.standing?.activity == nil)
        if landedBeforeSave == 0 { #expect(restored.state.orders == old) }
        try restored.state.checkOrders(catalog: game.catalog)
        game.state = restored.state
        #expect(try game.sleep().state == game.state)
        try game.send(.setPaused(false))
        let flights = try #require(game.state.activeJourney.map { [$0] }) + game.fly()
        let summary = try #require(game.state.orders.standing)
        #expect(summary.end?.reason == .flightsComplete(5) && summary.arrived == landedBeforeSave + flights.count)
        // Its record begins at the first landing after the restore and
        // counts the landings before it only as earlier ones.
        let record = try #require(summary.activity)
        #expect(!record.fromApproval && record.earlierLandings == landedBeforeSave && record.earlierWaits == 0)
        #expect(record.landings.total == flights.count && record.landingsComplete == (landedBeforeSave == 0))
    }

    /// Each beta 25 term alone moves a running line to the extended key:
    /// at approval, through a save and restore, and against a copy that
    /// drops or relabels it.
    @Test(arguments: ["circuitStops", "combinesLoads", "weighsNextLeg", "repositionBudget"])
    func eachBeta25TermAloneIsSavedSoBeta24RefusesIt(term: String) throws {
        var game = try OrderTestRun.atMars()
        var plain = StandingOrders(home: mars, work: .mixed, trips: 4, maximumSpend: 6_000, cashReserve: 200,
                                   fuelReserve: 2, minimumNet: 1, waitDays: 60, service: true)
        if term == "repositionBudget" { plain.otherPort = vesta }
        var line = plain
        switch term {
        case "circuitStops": line.circuitStops = [vesta, ceres]
        case "combinesLoads": line.combinesLoads = true
        case "weighsNextLeg": line.weighsNextLeg = true
        default: line.repositionBudget = 500
        }
        #expect(OrderRun.isExtended(.standing(line)) && !OrderRun.isExtended(.standing(plain)))
        // The same berth's ordinary approval keeps beta 24's key.
        let ordinary = try object(OrderRun(ship: game.ship, issued: game.now, instruction: .standing(plain)))
        #expect(ordinary["instruction"] != nil && ordinary["extendedInstruction"] == nil)

        try game.send(.setPaused(true))
        try game.send(.schedule(.standing(line), ship: game.ship))
        let active = try #require(game.state.orders.active)
        #expect(active.standing == line)
        let saved = try object(active)
        #expect(saved["instruction"] == nil && saved["extendedInstruction"] != nil)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Beta24RunShape.self, from: JSONEncoder().encode(active))
        }
        #expect(try decodeRun(saved) == active)
        let restored = try game.sleep()
        #expect(restored.state == game.state)
        try restored.state.checkOrders(catalog: game.catalog)

        // The extended terms under the old key, or the old terms under the
        // extended key, are refused as they are read.
        var relabelled = saved
        relabelled["instruction"] = relabelled.removeValue(forKey: "extendedInstruction")
        #expect(throws: DecodingError.self) { try decodeRun(relabelled) }
        var instruction = try #require(saved["extendedInstruction"] as? [String: Any])
        var standing = try #require(instruction["standing"] as? [String: Any])
        var terms = try #require(standing["_0"] as? [String: Any])
        #expect(terms.removeValue(forKey: term) != nil)
        standing["_0"] = terms
        instruction["standing"] = standing
        var dropped = saved
        dropped["extendedInstruction"] = instruction
        #expect(throws: DecodingError.self) { try decodeRun(dropped) }
        // A copy that drops the term and saves the old shape reads, but no
        // longer matches the approved line's summary, so it is not restored.
        dropped["instruction"] = dropped.removeValue(forKey: "extendedInstruction")
        let narrowed = try decodeRun(dropped)
        #expect(narrowed.standing == plain)
        var copy = game.state
        copy.orders.active = narrowed
        #expect(throws: CommandRejection.self) { try copy.checkOrders(catalog: game.catalog) }
    }

    @Test func malformedRunShapesAreRefusedAndOddCircuitsStillValidate() throws {
        var game = try OrderTestRun.atMars()
        let line = try #require(OrderTestRun.circuit(trips: 5).starting(at: mars))
        try game.send(.schedule(.standing(line), ship: game.ship))
        let saved = try object(try #require(game.state.orders.active))
        let old = try #require(values(forKey: "active", in: JSONSerialization.jsonObject(
            with: Data(Beta24Scenario.openInFlight.beta24.utf8))).first as? [String: Any])
        let circuit = try #require(saved["extendedInstruction"])
        func with(_ base: [String: Any], _ change: (inout [String: Any]) -> Void) -> [String: Any] {
            var copy = base
            change(&copy)
            return copy
        }
        func stops(_ value: Any) -> [String: Any] {
            with(saved) { run in
                var instruction = circuit as! [String: Any]
                var standing = instruction["standing"] as! [String: Any]
                var terms = standing["_0"] as! [String: Any]
                terms["circuitStops"] = value
                standing["_0"] = terms
                instruction["standing"] = standing
                run["extendedInstruction"] = instruction
            }
        }
        let malformed: [[String: Any]] = [
            with(saved) { $0["instruction"] = circuit },
            with(saved) { $0["instruction"] = NSNull() },
            with(saved) { $0["extendedInstruction"] = nil },
            with(saved) { $0["extendedInstruction"] = NSNull() },
            with(saved) { $0["instruction"] = $0.removeValue(forKey: "extendedInstruction") },
            with(old) { $0["extendedInstruction"] = $0.removeValue(forKey: "instruction") },
            with(old) { $0["instruction"] = NSNull() },
            with(old) { $0["extendedInstruction"] = $0["instruction"] },
            stops(NSNull()),
        ]
        for shape in malformed {
            #expect(throws: DecodingError.self) { try decodeRun(shape) }
        }
        _ = try decodeRun(old)
        // A circuit saved in its own shape decodes, then validates as usual.
        let short = try decodeRun(stops([vesta.rawValue]))
        expectRejection("Choose a circuit of three to six different ports.") {
            try short.standing?.validate(in: game.catalog)
        }
        var tampered = game.state
        tampered.orders.active = short
        #expect(throws: CommandRejection.self) { try tampered.checkOrders(catalog: game.catalog) }
    }
}
