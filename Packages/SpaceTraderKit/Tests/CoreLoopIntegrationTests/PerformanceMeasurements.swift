import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

/// Opt-in developer measurements for the previews and simulation paths a
/// captain waits on. See PERFORMANCE.md. Each case runs a fixed, seeded
/// career, checks every repetition returns the same result and prints the
/// fastest and median wall time. Nothing here gates on time: a slower Mac
/// never fails a test, a changed answer does.
///
///     SPACE_TRADER_PERFORMANCE=1 swift test -c release -j 3 \
///       --package-path Packages/SpaceTraderKit --filter PerformanceMeasurements
private let enabled = ProcessInfo.processInfo.environment["SPACE_TRADER_PERFORMANCE"] == "1"
private let repetitions = Int(ProcessInfo.processInfo.environment["SPACE_TRADER_PERFORMANCE_RUNS"] ?? "") ?? 7

private let day = CoreLoopCommandHandler.gameDaySeconds
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let calculator = DeterministicTransferCalculator()
private let engine = CoreLoopCommandHandler(transferQuoting: calculator)
private let planner = GameTransferPlanner(transferQuoting: calculator)

private struct FixedClock: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

/// Time `work` `repetitions` times. Every repetition must produce the same
/// `fingerprint`, so a measurement can never hide a nondeterministic answer.
@discardableResult
private func measure<Fingerprint: Equatable>(
    _ name: String, runs: Int = repetitions, location: SourceLocation = #_sourceLocation,
    _ work: () throws -> Fingerprint
) rethrows -> Fingerprint {
    let clock = ContinuousClock()
    var times: [Duration] = []
    var first: Fingerprint?
    for _ in 0..<max(1, runs) {
        var result: Fingerprint?
        let elapsed = try clock.measure { result = try work() }
        times.append(elapsed)
        if let first { #expect(result == first, "\(name) changed between repetitions", sourceLocation: location) }
        first = first ?? result
    }
    times.sort()
    func ms(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return String(format: "%9.2f", Double(seconds) * 1_000 + Double(attoseconds) / 1e15)
    }
    print("PERF \(name.padding(toLength: 44, withPad: " ", startingAt: 0)) min \(ms(times[0])) ms  median \(ms(times[times.count / 2])) ms  runs \(times.count)")
    return first!
}

/// The Ledger's arrival card, the Jobs board and the flight planner all read
/// these. Each scenario is a real signed career at a fixed seed.
private struct Scenario {
    var run: OrderTestRun
    let label: String

    static func dockworker() throws -> Scenario {
        Scenario(run: try OrderTestRun(origin: .dockworker, seed: 31), label: "dockworker@ceres")
    }

    /// A passenger hull at Ceres: cabins, single-seat parties and mixed
    /// job-and-party quotes all apply.
    static func pipit() throws -> Scenario {
        Scenario(run: try OrderTestRun(origin: .ownName, seed: 31), label: "pipit@ceres")
    }

    /// A Dockworker who kept the spare machine and flew the opening job:
    /// the Ledger now prices both the kept hold and the whole sale.
    static func arrival() throws -> Scenario {
        var run = try OrderTestRun(sellSpare: false, origin: .dockworker, seed: 31)
        var leg = try run.first()
        leg.spareCargo = .keep
        try run.send(.schedule(.route([leg]), ship: run.ship))
        try run.send(.advanceTime(to: #require(run.state.activeJourney).arrivesAt))
        return Scenario(run: run, label: "dockworker arrival")
    }
}

private struct AdviceFingerprint: Equatable {
    let keeping: [String]
    let selling: [String]?

    init(_ advice: OnwardAdvice) {
        func key(_ option: OnwardOption) -> String {
            let plan = option.plan
            return "\(plan.destination.rawValue)/\(plan.forecast.quote.burnProfile)/\(plan.forecast.quote.departureElapsedSeconds)/\(plan.offer?.id ?? "-")/\(plan.cabin?.seats ?? 0)/\(option.net)"
        }
        keeping = advice.shortlist(sell: false).map(key)
        selling = advice.selling == nil ? nil : advice.shortlist(sell: true).map(key)
    }
}

@Suite(.enabled(if: enabled, "Set SPACE_TRADER_PERFORMANCE=1 to run developer measurements"), .serialized)
struct PerformanceMeasurements {
    /// The Ledger's next-load card: every desk the captain could take from
    /// this berth, ranked, exactly as `TradingForecasts.advice` builds it.
    @Test func ledgerAdvice() throws {
        for scenario in [try Scenario.dockworker(), try Scenario.pipit(), try Scenario.arrival()] {
            let state = scenario.run.state, catalog = scenario.run.catalog
            let advice = measure("ledger.advice \(scenario.label)") {
                let desk = FreightDesk(state: state, catalog: catalog, planner: planner)
                return AdviceFingerprint(desk.onward(using: desk.jobs, mixed: true))
            }
            #expect(!advice.keeping.isEmpty)
            measure("desk.flights \(scenario.label)") {
                FreightDesk(state: state, catalog: catalog, planner: planner).flights.count
            }
            let desk = FreightDesk(state: state, catalog: catalog, planner: planner)
            measure("desk.jobs \(scenario.label)") { desk.jobs.map(\.id) }
            let jobs = desk.jobs
            measure("desk.singleLoads \(scenario.label)") {
                desk.singleLoads(using: jobs, includeSingleSeat: true).count
            }
            measure("desk.mixedLoads \(scenario.label)") { desk.mixedLoads(using: jobs).count }
            measure("passengers \(scenario.label)") {
                PassengerDesk(state: state, catalog: catalog, planner: planner).departures.count
            }
            measure("assistance \(scenario.label)") {
                planner.departureAssistance(for: state, catalog: catalog) != nil
            }
            measure("suggestion loads \(scenario.label)") {
                FreightDesk(state: state, catalog: catalog, planner: planner, windows: false).singleLoads().count
            }
        }
    }

    /// After an arrival the Ledger previews the whole sale and prices the
    /// next loads from the hold and wallet it leaves, beside the kept hold.
    @Test func ledgerAfterSelling() throws {
        let scenario = try Scenario.arrival()
        let state = scenario.run.state, catalog = scenario.run.catalog
        let report = try #require(ArrivalReport(state: state, catalog: catalog))
        let desk = FreightDesk(state: state, catalog: catalog, planner: planner)
        let jobs = desk.jobs
        let kept = desk.onward(using: jobs, mixed: true)
        let advice = measure("ledger.afterSelling arrival") {
            let sale = engine.transition(for: report.sale, from: state, catalog: catalog)
            let sold = FreightDesk(state: sale.state, catalog: catalog, planner: planner)
            return AdviceFingerprint(desk.onward(using: jobs, selling: sold, keeping: kept.keeping.candidates, mixed: true))
        }
        #expect(advice.selling != nil)
    }

    /// The quotes Flight and the voyage planner redraw from.
    @Test func quotes() throws {
        let run = try Scenario.dockworker().run
        let itinerary = VoyageItinerary(origin: ceres, stops: [ItineraryStop(port: vesta), ItineraryStop(port: mars),
                                                               ItineraryStop(port: ceres)])
        let quote = measure("itineraryQuote 3 stops") {
            run.state.itineraryQuote(itinerary, catalog: run.catalog, planner: planner).stops.map(\.arrival)
        }
        #expect(quote.count == 3)
        let line = StandingOrders(home: ceres, trips: 30, maximumSpend: 6_000, cashReserve: 200, fuelReserve: 2,
                                  minimumNet: 20, waitDays: 30, service: true)
        // A standing line starts from an emptied hold after the opening job.
        var cleared = run
        try cleared.send(.schedule(.route([cleared.first()]), ship: cleared.ship))
        try cleared.send(.advanceTime(to: #require(cleared.state.activeJourney).arrivesAt))
        try cleared.send(.setPaused(false))
        let next = measure("nextStandingLoad open routing") {
            try? planner.nextStandingLoad(line, from: cleared.state, catalog: cleared.catalog).plan.destination
        }
        #expect(next != nil)
        var weighed = line
        weighed.weighsNextLeg = true
        let choice = measure("standingChoice weighing the next leg") {
            (try? planner.standingChoice(weighed, from: cleared.state, catalog: cleared.catalog)).map {
                "\($0.quote.plan.destination.rawValue) \(String(describing: $0.weighing?.decision))"
            }
        }
        #expect(choice != nil)
        // Without a held route this is the cheap early exit Orders takes.
        measure("stoppedPlan (none held)") { run.state.stoppedPlan(catalog: run.catalog, planner: planner) == nil }
        measure("routes ceres→mars all burns") {
            planner.routes(from: run.state, to: mars, catalog: run.catalog).count
        }
    }

    /// Foreground play: one tick per real second at the dock (one game
    /// second) and in an approved flight (the accelerated rate).
    @Test func foregroundTicks() throws {
        let docked = try Scenario.dockworker().run
        measure("dock 600 ticks", runs: 3) {
            var state = docked.state
            for _ in 0..<600 {
                state = engine.transition(for: .advanceTime(to: GameTime(elapsedSeconds: state.currentTime.elapsedSeconds + 1)), from: state,
                                          catalog: docked.catalog).state
            }
            return state.currentTime
        }
        // The state comparisons the app makes on each tick to tell an
        // uneventful clock tick from a decision (`GameStore.onlyClockMoved`,
        // in the app target, so copied here without its report and
        // passenger-shift checks).
        // This is the only new main-actor work per tick.
        let ticked = engine.transition(for: .advanceTime(to: GameTime(elapsedSeconds: docked.now.elapsedSeconds + 1)),
                                       from: docked.state, catalog: docked.catalog)
        let classified = measure("tick classification x600", runs: 3) {
            let old = docked.state, new = ticked.state
            var quiet = 0
            for _ in 0..<600 {
                func phases(_ state: GameState) -> [EventPhase] {
                    state.liveEvents.flatMap { event in
                        [event.phase(at: state.currentTime)] + event.impacts.map { event.phase(at: state.currentTime, port: $0.station) }
                    }
                }
                if new.player == old.player, new.board == old.board, new.orders == old.orders,
                   new.activeJourney == old.activeJourney, new.passage == old.passage, new.beltFlight == old.beltFlight,
                   new.voyagePlans == old.voyagePlans, new.world == old.world,
                   old.board.offers.filter({ $0.isOpen(at: old.currentTime) }).map(\.id)
                    == new.board.offers.filter({ $0.isOpen(at: new.currentTime) }).map(\.id),
                   phases(old) == phases(new) { quiet += 1 }
            }
            return quiet
        }
        // Every comparison ran in full: the fixture tick is uneventful.
        #expect(classified == 600)
        var flying = docked
        let leg = try flying.first()
        try flying.send(.schedule(.route([leg]), ship: flying.ship))
        let rate = flying.state.schedule.baseRate
        let arrives = try #require(flying.state.activeJourney).arrivesAt
        let steps = measure("flight ticks to arrival", runs: 3) {
            var state = flying.state
            var count = 0
            while state.currentTime < arrives, count < 100_000 {
                let next = min(arrives, GameTime(elapsedSeconds: state.currentTime.elapsedSeconds + rate))
                state = engine.transition(for: .advanceTime(to: next), from: state, catalog: flying.catalog).state
                count += 1
            }
            return count
        }
        print("PERF   (\(steps) flight ticks at \(rate) game s per tick)")
    }

    /// The catch-up a captain waits on at launch, wake or switch.
    @Test func offlineCatchUp() throws {
        // Idle at the dock for a year, the default offline limit.
        let idle = try Scenario.dockworker().run
        try catchUp("offline idle dock 365 d", idle, seconds: 365 * day)
        // One approved leg finishing while away.
        var single = try Scenario.dockworker().run
        try single.send(.schedule(.route([single.first()]), ship: single.ship))
        try catchUp("offline single leg", single, seconds: 28_800)
        // A thirty-trip standing line flying its whole mandate offline.
        var line = try Scenario.dockworker().run
        try line.send(.schedule(.route([line.first()]), ship: line.ship))
        try line.send(.advanceTime(to: #require(line.state.activeJourney).arrivesAt))
        try line.send(.setPaused(false))
        var orders = StandingOrders(home: line.state.player.currentStation!, trips: 30, maximumSpend: 6_000,
                                    cashReserve: 200, fuelReserve: 2, minimumNet: 20, waitDays: 30, service: true)
        orders.pace = .longRun
        try line.send(.schedule(.standing(orders), ship: line.ship))
        let legs = try catchUp("offline standing 30 trips", line, seconds: 14 * day, runs: 3)
        print("PERF   (\(legs) arrivals settled offline)")
        // The same mandate weighing each next leg.
        var weighing = try Scenario.dockworker().run
        try weighing.send(.schedule(.route([weighing.first()]), ship: weighing.ship))
        try weighing.send(.advanceTime(to: #require(weighing.state.activeJourney).arrivesAt))
        try weighing.send(.setPaused(false))
        orders.weighsNextLeg = true
        try weighing.send(.schedule(.standing(orders), ship: weighing.ship))
        let weighed = try catchUp("offline standing 30 trips weighed", weighing, seconds: 14 * day, runs: 3)
        print("PERF   (\(weighed) weighed arrivals settled offline)")
    }

    @discardableResult
    private func catchUp(_ name: String, _ run: OrderTestRun, seconds: Int64, runs: Int = repetitions) throws -> Int {
        let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: run.state, catalog: run.catalog)
        let reconciler = OfflineReconciler(clock: FixedClock(seconds: seconds))
        return try measure(name, runs: runs) {
            let summary = try reconciler.reconcile(envelope, catalog: run.catalog, commandHandler: engine)
            return summary.events.count
        }
    }
}
