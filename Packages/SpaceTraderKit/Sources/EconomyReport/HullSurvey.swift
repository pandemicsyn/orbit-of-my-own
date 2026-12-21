import Foundation
import GameContent
import GameCore

/// Licensed hull survey: the same start and the same desk choices as the
/// `--earnings` laboratory, but with a signed captain in the playable
/// catalog, so public freight posts at live market rates.
///
///     EconomyReport --earnings --licensed [--worlds 5] [--legs 30] [--hull hull.massif]
///                   [--demand routePercent=6,...]
///
/// Each world signs the default license, places the captain at one of the
/// model's dealers with 20,000 cr and the stock or fitted hull, then takes
/// the desk's best positive recommendation at every stop, or its best
/// single load when nothing pays. Each hull and fit flies twice from the
/// same start, once at catalog rates and once at live rates. A run whose
/// desk has nothing to quote ends early and is counted as stalled.
///
/// The start is synthetic, like the laboratory's: the captain's record
/// still describes the starter ship at Ceres, so milestones and visit
/// history can differ from a played career. Both arms get the same start,
/// so the comparison stays paired.
///
/// The survey refuses to report if a catalog-rate run carries market terms
/// or if no live run ever signs market-adjusted work.
struct HullRun {
    var legs = 0
    var net = 0
    var days = 0.0
    var nonpositive = 0
    var contracts = 0
    var adjusted = 0
    /// Credits the market added to or took from signed base pay.
    var adjustment = 0
    /// Catalog base pay of the contracts the market priced.
    var adjustedBase = 0
    var stalled = false

    var netPerLeg: Double { Double(net) / Double(max(1, legs)) }
    var netPerDay: Double { Double(net) / max(1, days) }
}

/// One start: a licensed captain at a dealer with this hull. `rules` nil
/// posts catalog rates.
func licensedHullRun(_ model: ShipHullDefinition, fitted: Bool, seed: UInt64, legs: Int,
                     rules: FreightDemandRules?) throws -> HullRun {
    var game = Playthrough(GameContent.newCareer, demand: .some(rules))
    guard game.catalog.freightDemand == rules else { throw ProbeError.missingContent }
    game.state.worldSeed = seed
    guard let registry = game.catalog.registry, !model.dealers.isEmpty else { throw ProbeError.missingContent }
    try game.send(.signLicense(registry.draft()))
    game.state.player.currentStation = model.dealers[Int((seed - 1) % UInt64(model.dealers.count))]
    game.state.player.credits = 20_000
    var hull = model.stockShip(id: game.ship, serial: 1)
    if fitted {
        hull = hull.configured(system: model.surveySystem).configured(with: .freightRack)
        hull.fuel = hull.fuelCapacity
    }
    game.state.player.ownedShips[hull.id] = hull
    game.state.board = .posted(for: game.state, catalog: game.catalog)
    let start = game.state.currentTime
    var run = HullRun()
    for _ in 0..<legs {
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: navigation)
        guard let plan = desk.recommendations.first(where: { $0.forecast.net > 0 }) ??
            desk.singleLoads().max(by: { $0.forecast.ratePerDay < $1.forecast.ratePerDay }) else {
            run.stalled = true
            break
        }
        try game.execute(plan)
        guard let receipt = game.state.ledger.latest else { throw ProbeError.missingContent }
        run.legs += 1
        run.net += receipt.realizedNet
        if receipt.realizedNet <= 0 { run.nonpositive += 1 }
        if let contract = receipt.manifest.contract {
            run.contracts += 1
            if contract.demand != nil {
                guard rules != nil else {
                    throw RouteSurveyError(description: "a catalog-rate run signed market terms: \(contract.lane.id.rawValue)")
                }
                run.adjusted += 1
                run.adjustment += contract.demandAdjustment
                run.adjustedBase += contract.marketBasePay
            }
        }
    }
    run.days = Double(game.state.currentTime.elapsedSeconds - start.elapsedSeconds) / Double(day)
    return run
}

/// The middle value, or the mean of the two middle values of an even
/// sample. Nil for no values.
func surveyMedian(_ values: [Double]) -> Double? {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return nil }
    let upper = sorted.count / 2
    return sorted.count.isMultiple(of: 2) ? (sorted[upper - 1] + sorted[upper]) / 2 : sorted[upper]
}

func surveyLicensedHulls(_ arguments: ReportArguments) throws {
    // Every column has one value per world, and there is at least one world.
    func median(_ values: [Double]) -> Double { surveyMedian(values) ?? .nan }
    func number(_ value: Double) -> String { String(format: "%.1f", value) }
    let worlds = try arguments.count("--worlds", default: 5, in: 1...50)
    let legs = try arguments.count("--legs", default: 30, in: 1...200)
    guard let shipped = GameContent.newCareer.catalog.freightDemand, let registry = GameContent.newCareer.catalog.registry else {
        throw ProbeError.missingContent
    }
    let live: FreightDemandRules = (arguments.demand ?? nil) ?? shipped
    var models = GameContent.newCareer.catalog.hullsByPrice
    if let key = arguments.values["--hull"] {
        models = models.filter { $0.id.rawValue == key || $0.id.rawValue == "hull." + key }
        guard !models.isEmpty else { throw ProbeError.unknownHull(key) }
    }
    print("# Licensed hulls: a signed \(registry.draft().origin.rawValue) captain at a dealer with 20,000 cr; " +
          "\(legs) legs in each of worlds 1-\(worlds); the desk's best positive recommendation, else its best single load")
    print("# Static: catalog freight rates. Live: " + RouteSurveyOptions.describe(live) +
          (arguments.demand == nil ? "" : " (custom)"))
    print("Hull\tEquipment\tStatic net/leg\tLive net/leg\tStatic cr/day\tLive cr/day\tLive/static\tStatic days/leg\tLive days/leg\t" +
          "Legs static/live\tNonpositive static/live\tStalled static/live\tAdjusted contracts\tMarket change of base")
    var adjustedTotal = 0
    for model in models {
        for fitted in [false, true] {
            var paired: [(still: HullRun, live: HullRun)] = []
            for seed in 1...UInt64(worlds) {
                paired.append((try licensedHullRun(model, fitted: fitted, seed: seed, legs: legs, rules: nil),
                               try licensedHullRun(model, fitted: fitted, seed: seed, legs: legs, rules: live)))
            }
            let still = paired.map(\.still), moving = paired.map(\.live)
            let staticDaily = median(still.map(\.netPerDay)), liveDaily = median(moving.map(\.netPerDay))
            let adjusted = moving.reduce(0) { $0 + $1.adjusted }
            adjustedTotal += adjusted
            let base = moving.reduce(0) { $0 + $1.adjustedBase }
            let change = moving.reduce(0) { $0 + $1.adjustment }
            func sum(_ runs: [HullRun], _ value: (HullRun) -> Int) -> Int { runs.reduce(0) { $0 + value($1) } }
            let gear = fitted ? (model.surveySystem?.spec.name ?? "Factory") + " + rack" : "Stock"
            print([
                model.displayName, gear, number(median(still.map(\.netPerLeg))), number(median(moving.map(\.netPerLeg))),
                number(staticDaily), number(liveDaily),
                staticDaily > 0 ? String(format: "%.0f%%", 100 * liveDaily / staticDaily) : "-",
                number(median(still.map { $0.days / Double(max(1, $0.legs)) })),
                number(median(moving.map { $0.days / Double(max(1, $0.legs)) })),
                "\(sum(still, \.legs))/\(sum(moving, \.legs)) of \(worlds * legs)",
                "\(sum(still, \.nonpositive))/\(sum(moving, \.nonpositive))",
                "\(still.filter(\.stalled).count)/\(moving.filter(\.stalled).count)",
                "\(adjusted)/\(sum(moving, \.contracts))",
                base > 0 ? String(format: "%+.1f%%", 100 * Double(change) / Double(base)) : "-",
            ].joined(separator: "\t"))
        }
    }
    // A live survey that never met an adjusted posting measured nothing.
    guard adjustedTotal > 0 else {
        throw RouteSurveyError(description: "no live run signed market-adjusted work, so market pressure was not measured. A hull that carries no public freight cannot show it")
    }
}
