import Foundation
import GameContent
import GameCore
import OrbitalMechanics

/// Developer-only two-leg comparison. See LOOKAHEAD.md.
///
///     EconomyReport --lookahead [--seeds 1,104] [--origins dockworker,...] [--priorities balanced]
///                   [--line ceres,vesta] [--stops 3] [--candidates 3] [--board conservative|none]
///                   [--demand off]
///
/// Each run signs the same opening as `--routes` and approves the same
/// standard line for 12 trips. At each of the first `--stops` docks it asks
/// `standingLookahead` to compare the line's first `--candidates`
/// departures by the work each leaves at the next port. The measured line
/// keeps flying its own pick through ordinary clock commands; a docked copy
/// without the order book, its hold sold, stands in for each later stop.
struct LookaheadOptions {
    var seeds: [UInt64] = [1, 104]
    var priorities: [TradePriority] = [.balanced]
    var origins = CaptainOrigin.allCases
    var line: (StationID, StationID)?
    var stops = 3
    var candidates = 3
    var board = LookaheadBoard.conservative
    var demand: FreightDemandRules?? = nil
    let trips = 12

    init(_ arguments: ReportArguments) throws {
        let shared = try RouteSurveyOptions(arguments)
        if arguments.values["--seeds"] != nil { seeds = shared.seeds }
        if arguments.values["--priorities"] != nil { priorities = shared.priorities }
        if arguments.values["--origins"] != nil { origins = shared.origins }
        line = shared.line
        demand = shared.demand
        stops = try arguments.count("--stops", default: stops, in: 1...12)
        candidates = try arguments.count("--candidates", default: candidates, in: 1...LookaheadLimits.maximumCandidates)
        if let text = arguments.values["--board"] {
            guard let parsed = LookaheadBoard(rawValue: text) else {
                throw RouteSurveyError(description: "--board: unknown \(text). Boards: conservative, none")
            }
            board = parsed
        }
    }

    func describe() -> String {
        let route = line.map { "\($0.0.rawValue)↔\($0.1.rawValue)" } ?? "open"
        return """
        # Lookahead: \(route); stops \(stops); candidates \(candidates) (cap \(LookaheadLimits.maximumCandidates)); \
        next board \(board.rawValue); seeds \(seeds.map(String.init).joined(separator: ",")); \
        priorities \(priorities.map(\.rawValue).joined(separator: ",")); origins \(origins.map(\.rawValue).joined(separator: ","))
        # Line terms: mixed work, 12 trips, spend max(500, 3/4 cash), reserve min(5000, cash/5), fuel 2, net floor 50, wait 30 d
        \(RouteSurveyOptions.describe(demand: demand))
        # Leg 1: the line's own ranked departures, projected. Leg 2: the line's own pick at the projected landing, forecast only.
        # Public estimate: published news only; next board \(board == .conservative ? "posted from projected markets, worst published carrier season" : "empty"); \
        passenger parties only within the shift published now. A missing leg 2 counts the line's whole wait.
        """
    }
}

private let lookaheadPlanner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private func port(_ id: StationID) -> String {
    id.rawValue.replacingOccurrences(of: "station.", with: "").split(separator: "-").first.map(String.init) ?? id.rawValue
}

private func kind(_ plan: LoadPlan, catalog: GameCatalog) -> String {
    let manifest = plan.forecast.manifest
    if let offer = manifest.contract { return "job " + (catalog.commodities[offer.commodity]?.displayName ?? offer.commodity.rawValue) }
    if let party = manifest.passengers { return "cabin \(party.booking.seats)" }
    let goods = Set(manifest.cargo.map { catalog.commodities[$0.commodity]?.displayName ?? $0.commodity.rawValue })
    return "spot " + goods.sorted().joined(separator: "+")
}

private func days(_ seconds: Int64) -> String { String(format: "%.0f d", Double(seconds) / Double(day)) }

private func describe(_ then: StandingLookahead.Continuation, catalog: GameCatalog) -> String {
    switch then {
    case .next(let leg):
        return "then → \(port(leg.destination)) \(kind(leg.plan, catalog: catalog)) \(leg.net) cr \(days(leg.elapsedSeconds)) (\(leg.eligible) eligible)"
    case .tripLimit: return "then line complete (trips)"
    case .cashGoal(let credits, let goal): return "then cash target \(goal) reached (\(credits))"
    case .missing(let shortfall, let wait):
        switch shortfall {
        case .belowFloor(let best, let floor): return "then MISSING: best \(best) cr below \(floor) floor; waits \(wait) d"
        case .noEligibleLoad(_, let budget, _): return "then MISSING: nothing eligible with \(budget) cr; waits \(wait) d"
        }
    case .stops(let reason): return "then STOPS: \(reason)"
    }
}

private struct LookaheadTally {
    var samples = 0, empty = 0, picked = 0, pickBestByNet = 0, pickBestByRate = 0, missing = 0, unpublished = 0
    var searches = 0, projections = 0, compared = 0
    var seconds: [Double] = []
}

private func sample(_ game: Playthrough, line: StandingOrders, label: String, options: LookaheadOptions,
                    tally: inout LookaheadTally) throws {
    let before = game.state
    let clock = ContinuousClock()
    let began = clock.now
    let result = try lookaheadPlanner.standingLookahead(line, from: game.state, catalog: game.catalog,
                                                        candidates: options.candidates, board: options.board)
    let elapsed = clock.now - began
    guard game.state == before else { throw ProbeError.inconsistentForecast }
    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    tally.samples += 1
    tally.searches += result.searches
    tally.projections += result.projections
    tally.compared += result.candidates.count
    tally.seconds.append(seconds)
    let here = game.state.player.currentStation.map(port) ?? "?"
    let date = Double(game.state.currentTime.elapsedSeconds) / Double(day)
    print("\(label) · \(here) day \(String(format: "%.0f", date)) · cash \(game.state.player.credits) · \(result.considered) eligible · " +
          "\(result.candidates.count) compared · \(result.searches) searches · \(result.projections) projections · \(String(format: "%.2f s", seconds))")
    for skip in result.skipped { print("  #\(skip.rank) skipped: \(skip.reason)") }
    guard !result.candidates.isEmpty else {
        tally.empty += 1
        print("  nothing compared: \(result.shortfall.map { "\($0)" } ?? "every candidate skipped")")
        return
    }
    for item in result.candidates {
        let first = item.first
        if case .missing = item.then { tally.missing += 1 }
        if !item.passengersPublished { tally.unpublished += 1 }
        let tag = first.rank == 1 ? "line pick" : "#\(first.rank)"
        print("  \(tag)\t→ \(port(first.destination)) \(kind(first.plan, catalog: game.catalog)) \(first.projectedNet) cr " +
              "(forecast \(first.forecastNet)) \(days(first.elapsedSeconds)), spend \(first.spent)" +
              (first.serviceCost > 0 ? " incl. service \(first.serviceCost)" : "") +
              "\t\(describe(item.then, catalog: game.catalog))" +
              "\t= \(item.totalNet) cr \(days(item.totalSeconds)) \(String(format: "%.1f", item.ratePerDay)) cr/d")
    }
    if let pick = result.linePick, let net = result.bestByNet, let rate = result.bestByRate {
        tally.picked += 1
        if net.first.rank == pick.first.rank { tally.pickBestByNet += 1 }
        if rate.first.rank == pick.first.rank { tally.pickBestByRate += 1 }
        func verdict(_ best: StandingLookahead.Candidate, _ name: String, _ gap: String) -> String {
            best.first.rank == 1 ? "line pick is best by \(name)" : "#\(best.first.rank) beats the line pick by \(gap) \(name)"
        }
        print("  verdict: " + verdict(net, "two-leg net", "\(net.totalNet - pick.totalNet) cr") + "; " +
              verdict(rate, "cr/day", String(format: "%.1f", rate.ratePerDay - pick.ratePerDay)))
    }
}

func surveyLookahead(_ options: LookaheadOptions) throws {
    print(options.describe())
    var tally = LookaheadTally()
    let clock = ContinuousClock()
    let began = clock.now
    for origin in options.origins {
        for seed in options.seeds {
            let start = try startAtCeres(origin: origin, seed: seed)
            for priority in options.priorities {
                var game = start
                guard let home = game.state.player.currentStation else { throw ProbeError.missingContent }
                let other = options.line.flatMap { pair in pair.0 == home ? pair.1 : pair.1 == home ? pair.0 : nil }
                let line = standardLine(at: home, credits: game.state.player.credits, priority: priority,
                                        trips: options.trips, otherPort: other)
                let label = "\(origin.rawValue) seed \(seed) \(priority.rawValue)"
                do {
                    try sample(game, line: line, label: "\(label) stop 1", options: options, tally: &tally)
                } catch let issue as CommandRejection {
                    print("\(label) stop 1 · \(issue.message)")
                }
                guard options.stops > 1 else { continue }
                try game.send(.schedule(.standing(line), ship: game.ship))
                var stop = 1
                while stop < options.stops, game.state.orders.active != nil {
                    if let flight = game.state.activeJourney {
                        // A docked copy of the same landing, without the order
                        // book, its hold sold. The measured line is untouched.
                        var probe = game
                        try probe.send(.cancelOrders)
                        try probe.send(.advanceTime(to: flight.arrivesAt))
                        if let station = probe.state.player.currentStation, let ship = probe.state.player.boardedShip {
                            for (item, quantity) in ship.cargo.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where quantity > 0 {
                                _ = try? probe.send(.sell(commodity: item, quantity: quantity, station: station, ship: probe.ship))
                            }
                        }
                        stop += 1
                        var remaining = line
                        remaining.trips = max(1, options.trips - stop + 1)
                        do {
                            try sample(probe, line: remaining, label: "\(label) stop \(stop)", options: options, tally: &tally)
                        } catch let issue as CommandRejection {
                            print("\(label) stop \(stop) · \(issue.message)")
                        }
                        try game.send(.advanceTime(to: flight.arrivesAt))
                    } else if let retry = game.state.orders.active?.retryDeparture, retry > game.state.currentTime {
                        try game.send(.advanceTime(to: retry))
                    } else {
                        throw ProbeError.inconsistentForecast
                    }
                }
            }
        }
    }
    let total = clock.now - began
    let times = tally.seconds.sorted()
    let mean = times.isEmpty ? 0 : times.reduce(0, +) / Double(times.count)
    print("")
    print("Samples\tNothing compared\tCompared\tLine pick best by net\tby cr/day\tMissing leg 2\tNo published parties\tSearches\tProjections\tMean s\tMax s\tTotal s")
    print([String(tally.samples), String(tally.empty), String(tally.compared), "\(tally.pickBestByNet)/\(tally.picked)",
           "\(tally.pickBestByRate)/\(tally.picked)", String(tally.missing), String(tally.unpublished),
           String(tally.searches), String(tally.projections), String(format: "%.2f", mean),
           String(format: "%.2f", times.last ?? 0),
           String(format: "%.1f", Double(total.components.seconds) + Double(total.components.attoseconds) / 1e18)
    ].joined(separator: "\t"))
}
