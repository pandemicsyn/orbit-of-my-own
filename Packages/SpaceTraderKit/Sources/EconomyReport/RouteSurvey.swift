import Foundation
import GameContent
import GameCore
import OrbitalMechanics

/// Route diversity benchmark for open-routing standing orders.
///
/// Each run signs a fresh license, sells the opening cargo at Ceres and
/// approves the mixed standing order the desk drafts for that balance. The
/// line then flies through ordinary `advanceTime` commands. Nothing edits the
/// state after the license is signed, and no step reads a wall clock.
///
///     EconomyReport --routes [--seeds 1,17,31,104] [--trips 12] [--origins beltRat,...]
///                   [--priorities balanced,daily,perTrip] [--rows] [--menu] [--no-alternatives]
///                   [--line ceres,vesta] [--demand off | --demand supplyPercent=8,routeLimit=4]
///
/// `--line` flies an explicit two-port line instead of open routing.
/// `--demand` replaces the freight demand rules for a tuning comparison.
///
/// At each departure the survey also asks the same planner for the best
/// eligible load to every other port. `Alt` counts other ports whose best
/// load scores within 80% of the one the line chose, using its priority.
struct RouteSurveyOptions {
    var seeds: [UInt64] = [1, 17, 31, 104]
    var trips = 12
    var priorities: [TradePriority] = [.balanced, .perTrip, .daily]
    var origins = CaptainOrigin.allCases
    var rows = false
    var alternatives = true
    var menu = false
    var line: (StationID, StationID)?
    var demand: FreightDemandRules?? = nil

    init(arguments: [String]) {
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        if let list = value("--seeds") { seeds = list.split(separator: ",").compactMap { UInt64($0) } }
        if let count = value("--trips").flatMap(Int.init) { trips = count }
        if let list = value("--priorities") {
            priorities = list.split(separator: ",").compactMap { TradePriority(rawValue: String($0)) }
        }
        if let list = value("--origins") {
            origins = list.split(separator: ",").compactMap { CaptainOrigin(rawValue: String($0)) }
        }
        rows = arguments.contains("--rows")
        menu = arguments.contains("--menu")
        alternatives = !arguments.contains("--no-alternatives")
        if let pair = value("--line")?.split(separator: ","), pair.count == 2 {
            func port(_ name: Substring) -> StationID {
                GameContent.newCareer.catalog.stations.keys.sorted { $0.rawValue < $1.rawValue }.first { $0.rawValue.contains(name) } ?? StationID(rawValue: String(name))
            }
            line = (port(pair[0]), port(pair[1]))
        }
        if let text = value("--demand") {
            demand = .some(text == "off" ? nil : Self.rules(text))
        }
    }

    /// Start from the shipped rules and replace the named values.
    static func rules(_ text: String) -> FreightDemandRules? {
        guard var rules = GameContent.newCareer.catalog.freightDemand else { return nil }
        for pair in text.split(separator: ",") {
            let parts = pair.split(separator: "=")
            guard parts.count == 2, let number = Int(parts[1]) else { continue }
            switch parts[0] {
            case "supplyPercent": rules.supplyPercent = number
            case "supplyLimit": rules.supplyLimit = number
            case "supplyRecoveryDays": rules.supplyRecoveryDays = number
            case "routePercent": rules.routePercent = number
            case "routeLimit": rules.routeLimit = number
            case "routeRecoveryDays": rules.routeRecoveryDays = number
            case "specialistShare": rules.specialistShare = number
            case "seasonDays": rules.seasonDays = number
            case "rivalPermille": rules.rivalPermille = number
            case "rivalPercent": rules.rivalPercent = number
            case "shortagePermille": rules.shortagePermille = number
            case "shortagePercent": rules.shortagePercent = number
            case "lowestPercent": rules.lowestPercent = number
            case "highestPercent": rules.highestPercent = number
            default: print("Unknown demand rule \(parts[0])")
            }
        }
        return rules
    }
}

struct RouteRun {
    let origin: CaptainOrigin
    let seed: UInt64
    let priority: TradePriority
    var legs: [(from: StationID, to: StationID, kind: String, net: Int, days: Double)] = []
    var alternatives: [Int] = []
    var outcome = "active"
    var startCredits = 0
    var endCredits = 0
    var days = 0.0
    var net = 0

    var ports: Set<StationID> { Set(legs.flatMap { [$0.from, $0.to] }) }
    var destinations: Set<StationID> { Set(legs.map(\.to)) }
    var corridors: [String: Int] {
        legs.reduce(into: [:]) { result, leg in
            let pair = [leg.from.rawValue, leg.to.rawValue].sorted().joined(separator: "↔")
            result[pair, default: 0] += 1
        }
    }
}

private let routePlanner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

/// The opening the desk offers a new captain: license signed, opening
/// cargo sold at Ceres and no dispatch taken.
func startAtCeres(origin: CaptainOrigin, seed: UInt64, demand: FreightDemandRules?? = nil) throws -> Playthrough {
    var game = Playthrough(GameContent.newCareer)
    if let demand {
        try demand?.validate()
        game.catalog.freightDemand = demand
    }
    game.state.worldSeed = seed
    guard let registry = game.catalog.registry else { throw ProbeError.missingContent }
    var license = registry.draft()
    license.origin = origin
    if origin == .offWatch { license.home = registry.earth }
    try game.send(.signLicense(license))
    guard let port = game.state.player.currentStation, let ship = game.state.player.boardedShip else {
        throw ProbeError.missingContent
    }
    for (item, quantity) in ship.cargo.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where quantity > 0 {
        try game.send(.sell(commodity: item, quantity: quantity, station: port, ship: game.ship))
    }
    return game
}

/// The standing desk's default limits for the current balance.
func standardLine(at port: StationID, credits: Int, priority: TradePriority, trips: Int,
                  otherPort: StationID? = nil) -> StandingOrders {
    StandingOrders(home: port, otherPort: otherPort, work: .mixed, priority: priority, trips: trips,
                   maximumSpend: min(999_999, max(500, credits - credits / 4)),
                   cashReserve: min(5_000, credits / 5), fuelReserve: 2, minimumNet: 50)
}

private func loadKind(_ manifest: FlightManifest, catalog: GameCatalog) -> String {
    if let offer = manifest.contract { return "job:" + offer.lane.id.rawValue }
    if let party = manifest.passengers { return "cabin:\(party.booking.seats)" }
    let goods = manifest.cargo.map { catalog.commodities[$0.commodity]?.displayName ?? $0.commodity.rawValue }
    return "spot:" + Set(goods).sorted().joined(separator: "+")
}

/// The best eligible load to each port from this berth, for calibration.
func printMenu(_ game: Playthrough, line: StandingOrders) {
    guard let port = game.state.player.currentStation else { return }
    for destination in game.catalog.stations.keys.sorted(by: { $0.rawValue < $1.rawValue }) where destination != port {
        let pair = StandingOrders(home: port, otherPort: destination, work: line.work, priority: line.priority,
                                  trips: line.trips, maximumSpend: line.maximumSpend, cashReserve: line.cashReserve,
                                  fuelReserve: line.fuelReserve, minimumNet: line.minimumNet)
        do {
            let quote = try routePlanner.nextStandingLoad(pair, from: game.state, catalog: game.catalog)
            let days = Double(quote.plan.forecast.elapsedSeconds) / Double(day)
            print("    \(short(port.rawValue)) → \(short(destination.rawValue))\t\(loadKind(quote.plan.forecast.manifest, catalog: game.catalog))\t\(quote.net) cr\t\(String(format: "%.0f", days)) d\t\(String(format: "%.1f", quote.plan.forecast.ratePerDay)) cr/d")
        } catch {
            print("    \(short(port.rawValue)) → \(short(destination.rawValue))\t\((error as? CommandRejection)?.message ?? "-")")
        }
    }
}

/// Count other ports whose best eligible load scores within 80% of the
/// chosen one under this priority. Scores normalize across all ports.
private func competingPorts(from game: Playthrough, line: StandingOrders, chosen: StationID) -> Int {
    guard let port = game.state.player.currentStation else { return 0 }
    var best: [StationID: (net: Int, rate: Double)] = [:]
    for destination in game.catalog.stations.keys.sorted(by: { $0.rawValue < $1.rawValue }) where destination != port {
        let pair = StandingOrders(home: port, otherPort: destination, work: line.work, priority: line.priority,
                                  trips: line.trips, maximumSpend: line.maximumSpend, cashReserve: line.cashReserve,
                                  fuelReserve: line.fuelReserve, minimumNet: line.minimumNet)
        guard let quote = try? routePlanner.nextStandingLoad(pair, from: game.state, catalog: game.catalog) else { continue }
        best[destination] = (quote.net, quote.plan.forecast.ratePerDay)
    }
    guard let winner = best[chosen] else { return best.count }
    let topNet = Double(max(1, best.values.map(\.net).max() ?? 1))
    let topRate = max(0.001, best.values.map(\.rate).max() ?? 1)
    func score(_ value: (net: Int, rate: Double)) -> Double {
        switch line.priority {
        case .daily: value.rate
        case .perTrip: Double(value.net)
        case .balanced, .spot: 0.6 * Double(value.net) / topNet + 0.4 * value.rate / topRate
        }
    }
    let bar = 0.8 * score(winner)
    return best.filter { $0.key != chosen && score($0.value) >= bar }.count
}

/// Fly one approved line to completion through ordinary clock commands.
func flyStandingLine(_ start: Playthrough, origin: CaptainOrigin, seed: UInt64, priority: TradePriority,
                     options: RouteSurveyOptions) throws -> RouteRun {
    var game = start
    var run = RouteRun(origin: origin, seed: seed, priority: priority)
    guard let port = game.state.player.currentStation else { throw ProbeError.missingContent }
    run.startCredits = game.state.player.credits
    let other = options.line.flatMap { pair in pair.0 == port ? pair.1 : pair.1 == port ? pair.0 : nil }
    let line = standardLine(at: port, credits: run.startCredits, priority: priority, trips: options.trips, otherPort: other)
    var docked: Playthrough? = game
    try game.send(.schedule(.standing(line), ship: game.ship))
    let began = game.state.currentTime
    var steps = 0
    while game.state.orders.active != nil {
        steps += 1
        guard steps < 10 * options.trips + 50 else { throw ProbeError.inconsistentForecast }
        if let flight = game.state.activeJourney {
            if options.menu, let stop = docked { printMenu(stop, line: line) }
            if options.alternatives, let stop = docked {
                run.alternatives.append(competingPorts(from: stop, line: line, chosen: flight.destination))
            }
            docked = nil
            if options.alternatives {
                // A copy of the same landing without the order book, for
                // the next comparison. The measured line is untouched.
                var probe = game
                try probe.send(.cancelOrders)
                try probe.send(.advanceTime(to: flight.arrivesAt))
                if let station = probe.state.player.currentStation, let ship = probe.state.player.boardedShip {
                    for (item, quantity) in ship.cargo.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where quantity > 0 {
                        try? probe.send(.sell(commodity: item, quantity: quantity, station: station, ship: probe.ship))
                    }
                }
                docked = probe
            }
            try game.send(.advanceTime(to: flight.arrivesAt))
            let receipt = game.state.ledger.voyages.first { $0.id == flight.id }
            let days = Double(flight.arrivesAt.elapsedSeconds - flight.departedAt.elapsedSeconds) / Double(day)
            run.legs.append((flight.origin, flight.destination, loadKind(flight.manifest, catalog: game.catalog),
                             receipt?.realizedNet ?? 0, days))
        } else if let retry = game.state.orders.active?.retryDeparture, retry > game.state.currentTime {
            try game.send(.advanceTime(to: retry))
        } else {
            throw ProbeError.inconsistentForecast
        }
    }
    guard let report = game.state.orders.standing else { throw ProbeError.inconsistentForecast }
    try game.state.checkOrders(catalog: game.catalog)
    run.outcome = report.end?.kind.rawValue ?? "active"
    run.net = report.net
    run.endCredits = game.state.player.credits
    run.days = Double(game.state.currentTime.elapsedSeconds - began.elapsedSeconds) / Double(day)
    return run
}

func surveyRoutes(_ options: RouteSurveyOptions) throws {
    let ceresVesta: Set<StationID> = [ceres, StationID(rawValue: "station.vesta-quiet-works")]
    print("Origin\tSeed\tPriority\tLegs\tOutcome\tPorts\tCeres/Vesta only\tTop corridor\tNet\tDays\tCredits\tGrowth\tAlt/stop")
    var runs: [RouteRun] = []
    for origin in options.origins {
        for seed in options.seeds {
            let start = try startAtCeres(origin: origin, seed: seed, demand: options.demand)
            for priority in options.priorities {
                let run = try flyStandingLine(start, origin: origin, seed: seed, priority: priority, options: options)
                runs.append(run)
                let top = run.corridors.max { ($0.value, $1.key) < ($1.value, $0.key) }
                let alt = run.alternatives.isEmpty ? "-"
                    : String(format: "%.1f", Double(run.alternatives.reduce(0, +)) / Double(run.alternatives.count))
                let growth = run.startCredits > 0 ? Double(run.endCredits) / Double(run.startCredits) : 0
                print([origin.rawValue, String(seed), priority.rawValue, String(run.legs.count), run.outcome,
                       String(run.ports.count), run.ports.isSubset(of: ceresVesta) ? "yes" : "no",
                       top.map { "\(short($0.key)) \($0.value)" } ?? "-", String(run.net), String(format: "%.0f", run.days),
                       String(run.endCredits), String(format: "%.2fx", growth), alt].joined(separator: "\t"))
                if options.rows {
                    for leg in run.legs {
                        print("  \(short(leg.from.rawValue)) → \(short(leg.to.rawValue))\t\(leg.kind)\t\(leg.net) cr\t\(String(format: "%.0f", leg.days)) d")
                    }
                }
            }
        }
    }
    print("")
    print("Priority\tRuns\tCeres/Vesta only\tMean ports\tMean dest.\tCompleted legs\tNet\tCr/day\tMean growth\tTop corridor share\tAlt/stop")
    for priority in options.priorities + [nil] as [TradePriority?] {
        let group = runs.filter { priority == nil || $0.priority == priority }
        guard !group.isEmpty else { continue }
        let exclusive = group.filter { $0.ports.isSubset(of: ceresVesta) }.count
        let legs = group.reduce(0) { $0 + $1.legs.count }
        let net = group.reduce(0) { $0 + $1.net }
        let days = group.reduce(0.0) { $0 + $1.days }
        let corridors = group.reduce(into: [String: Int]()) { total, run in
            for (key, count) in run.corridors { total[key, default: 0] += count }
        }
        let top = corridors.max { ($0.value, $1.key) < ($1.value, $0.key) }
        let alternatives = group.flatMap(\.alternatives)
        let growth = group.map { Double($0.endCredits) / Double(max(1, $0.startCredits)) }.reduce(0, +) / Double(group.count)
        print([priority?.rawValue ?? "all", String(group.count), "\(exclusive)/\(group.count)",
               String(format: "%.2f", Double(group.map(\.ports.count).reduce(0, +)) / Double(group.count)),
               String(format: "%.2f", Double(group.map(\.destinations.count).reduce(0, +)) / Double(group.count)),
               "\(legs)/\(group.count * options.trips)", String(net),
               String(format: "%.1f", Double(net) / max(1, days)), String(format: "%.2fx", growth),
               top.map { "\(short($0.key)) \(String(format: "%.0f%%", 100 * Double($0.value) / Double(max(1, legs))))" } ?? "-",
               alternatives.isEmpty ? "-" : String(format: "%.2f", Double(alternatives.reduce(0, +)) / Double(alternatives.count))
        ].joined(separator: "\t"))
    }
    let corridors = runs.reduce(into: [String: Int]()) { total, run in
        for (key, count) in run.corridors { total[key, default: 0] += count }
    }
    let legs = runs.reduce(0) { $0 + $1.legs.count }
    print("")
    print("Corridor\tLegs\tShare")
    for (key, count) in corridors.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }) {
        print("\(short(key))\t\(count)\t\(String(format: "%.1f%%", 100 * Double(count) / Double(max(1, legs))))")
    }
}

private func short(_ id: String) -> String {
    id.split(separator: "↔").map { part in
        part.replacingOccurrences(of: "station.", with: "").split(separator: "-").first.map(String.init) ?? String(part)
    }.joined(separator: "↔")
}
