import Foundation
import GameContent
import GameCore
import OrbitalMechanics

// Balance probes use the playable fixture and production commands. Nothing
// reads a player's save, consults a wall clock, or duplicates pricing rules.
let ceres = StationID(rawValue: "station.ceres-mining-one")
let mars = StationID(rawValue: "station.mars-arcadia-exchange")
let earth = StationID(rawValue: "station.earth-luna-gateway")
let water = CommodityID(rawValue: "commodity.water")
let machinery = CommodityID(rawValue: "commodity.machinery")
let cells = CommodityID(rawValue: "commodity.fuel")
let day = CoreLoopCommandHandler.gameDaySeconds

enum ProbeError: Error {
    case rejected(GameCommand, CommandRejection)
    case missingContent
    case unknownHull(String)
    case inconsistentForecast
    case networkThreshold(StationID)
    case unservedOrders([String])
}

struct Playthrough {
    var catalog: GameCatalog
    let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
    var state: GameState
    var ship: ShipID { state.player.activeShip! }

    init(_ scenario: GameScenario = GameContent.coreLoop) {
        catalog = scenario.catalog
        state = scenario.initialState
        // `--demand` replaces the market rules wherever a career uses them.
        if catalog.freightDemand != nil, let override = SurveyDemand.override { catalog.freightDemand = override }
    }

    @discardableResult
    mutating func send(_ command: GameCommand) throws -> Int {
        let before = state.player.credits
        let result = handler.transition(for: command, from: state, catalog: catalog)
        if case .rejected(let error) = result.result { throw ProbeError.rejected(command, error) }
        state = result.state
        return state.player.credits - before
    }

    mutating func fly(
        _ quantity: Int, _ commodity: CommodityID, to destination: StationID,
        burn: BurnProfile
    ) throws {
        guard let origin = state.player.currentStation,
              let port = catalog.stations[origin], let target = catalog.stations[destination],
              let name = catalog.commodities[commodity]?.displayName else { throw ProbeError.missingContent }
        let cost = try -send(.buy(commodity: commodity, quantity: quantity, station: origin, ship: ship))
        try send(.depart(destination: destination, burnProfile: burn, ship: ship))
        guard let flight = state.activeJourney else { throw ProbeError.missingContent }
        try send(.advanceTime(to: flight.arrivesAt))
        let revenue = try send(.sell(commodity: commodity, quantity: quantity, station: destination, ship: ship))
        guard let receipt = state.ledger.latest, receipt.proceeds == revenue else {
            throw ProbeError.inconsistentForecast
        }
        let days = Double(flight.arrivesAt.elapsedSeconds - flight.departedAt.elapsedSeconds) / Double(day)
        print([
            port.displayName, target.displayName, "\(quantity) \(name)", burn.rawValue,
            String(format: "%.1f", days), "\(flight.fuelCommitted)", "\(cost)", "\(receipt.realizedBasis)",
            "\(receipt.proceeds)", "\(receipt.manifest.fuelValue)", "\(receipt.realizedNet)",
        ].joined(separator: "\t"))
    }

    func countPinnedListings() throws -> Int {
        var count = 0
        for (id, market) in state.markets {
            for (item, listing) in market.listings {
                guard let rule = catalog.stations[id]?.marketRules[item] else { throw ProbeError.missingContent }
                if listing.stock == 0 || listing.stock == rule.storageCapacity { count += 1 }
            }
        }
        return count
    }
}

func report() throws {
    let start = Playthrough()
    print("Origin\tDestination\tBought & sold\tBurn\tDays\tFuel\tPurchase\tFIFO cost\tSale\tFuel value\tNet")
    for burn in BurnProfile.allCases {
        var voyage = start
        try voyage.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: voyage.ship))
        try voyage.fly(10, water, to: mars, burn: burn)
        if burn == .economy {
            // Clear the last two purchased units. Compare independent
            // return loads at exactly the same Martian market and timestamp.
            try voyage.send(.sell(commodity: water, quantity: 2, station: mars, ship: voyage.ship))
            guard let hull = voyage.state.player.ownedShips[voyage.ship] else { throw ProbeError.missingContent }
            try voyage.send(.refuel(units: hull.fuelCapacity - hull.fuel, station: mars, ship: voyage.ship))
            var alternative = voyage
            try voyage.fly(6, machinery, to: ceres, burn: .economy)
            try alternative.fly(24, cells, to: earth, burn: .economy)
        }
    }

    print("Arcadia coolant · signed · 10 water from 2 opening + 8 new")
    let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    for burn in BurnProfile.allCases {
        var run = start
        try run.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: run.ship))
        let desk = FreightDesk(state: run.state, catalog: run.catalog, planner: planner, windows: false, profiles: [burn])
        guard let plan = desk.singleLoads().first(where: { $0.offer?.lane.id == .arcadiaCoolant }) else {
            throw ProbeError.missingContent
        }
        let spot = try run.state.loadPlan(for: plan.forecast.quote, buying: [water: 8], catalog: run.catalog, planner: planner)
        print("  Same 10 on spot only\t\(spot.forecast.net) cr net")
        if burn == .economy {
            var full = run
            let extra = try run.state.loadPlan(
                for: plan.forecast.quote, buying: [water: 10], offer: plan.offer, catalog: run.catalog, planner: planner
            )
            try full.execute(extra)
            print("  Full hold · signed 10 + 2 spot\t\(extra.forecast.net) cr net\t\(extra.forecast.quote.fuelRequired) fuel")
        }
        try run.execute(plan)
        guard let receipt = run.state.ledger.latest else { throw ProbeError.missingContent }
        print("\(burn.rawValue)\t\(receipt.deliveryPayment) cr payout\t\(receipt.realizedNet) cr net\t\(receipt.journey.projectedArrivalFuel) reserve")
        if burn == .economy {
            let arrivals = FreightDesk(state: run.state, catalog: run.catalog, planner: planner)
            for option in arrivals.recommendations {
                let forecast = option.forecast
                print("  Next · \(option.offer?.lane.name ?? "Spot") · \(forecast.quote.burnProfile.rawValue) · \(forecast.net) cr net · \(String(format: "%.2f", forecast.ratePerDay)) cr/day")
            }
        }
    }

    var dock = start
    let purchase = try dock.send(.buy(commodity: water, quantity: 8, station: ceres, ship: dock.ship))
    let resale = try dock.send(.sell(commodity: water, quantity: 8, station: ceres, ship: dock.ship))
    print("Ceres immediate round trip, 8 water\t\(purchase + resale) cr")
    for days in [30, 365, 730, 1_000, 2_000, 5_000] {
        var idle = start
        let target = GameTime(elapsedSeconds: idle.state.currentTime.elapsedSeconds + Int64(days) * day)
        try idle.send(.advanceTime(to: target))
        let total = idle.state.markets.values.reduce(0) { $0 + $1.listings.count }
        print("Empty or full after \(days) days\t\(try idle.countPinnedListings())/\(total)")
    }
}

/// Market rules chosen with `--demand`, checked before any survey runs.
enum SurveyDemand {
    nonisolated(unsafe) static var override: FreightDemandRules??
}

do {
    SurveyDemand.override = try RouteSurveyOptions.demandArgument(CommandLine.arguments)
    if let override = SurveyDemand.override, !CommandLine.arguments.contains("--routes") {
        print(RouteSurveyOptions.describe(demand: override) + "; applies only to licensed careers")
    }
    if CommandLine.arguments.contains("--supply") {
        try surveySupply()
        exit(0)
    }
    if CommandLine.arguments.contains("--collection") {
        try surveyCollection()
        exit(0)
    }
    if CommandLine.arguments.contains("--outer") {
        try surveyOuter()
        exit(0)
    }
    if CommandLine.arguments.contains("--routes") {
        try surveyRoutes(RouteSurveyOptions(arguments: CommandLine.arguments))
        exit(0)
    }
    if CommandLine.arguments.contains("--standing") {
        try surveyStanding()
        exit(0)
    }
    if CommandLine.arguments.contains("--recommendations") {
        try surveyRecommendations()
        exit(0)
    }
    if CommandLine.arguments.contains("--settlements") {
        try surveySettlements()
        exit(0)
    }
    if CommandLine.arguments.contains("--builders") {
        try surveyBuilders()
        exit(0)
    }
    if CommandLine.arguments.contains("--shipyards") {
        try surveyShipyards()
        exit(0)
    }
    if CommandLine.arguments.contains("--family-business") {
        try surveyFamilyBusiness()
        exit(0)
    }
    if CommandLine.arguments.contains("--passengers") {
        try surveyPassengers()
        exit(0)
    }
    if CommandLine.arguments.contains("--earnings") {
        try surveyEarnings()
        exit(0)
    }
    if CommandLine.arguments.contains("--progression") {
        try surveyProgression()
        exit(0)
    }
    try report()
    try sequentialRun()
    if CommandLine.arguments.contains("--events") { try surveyEvents() }
    if CommandLine.arguments.contains("--network") { try surveyNetwork() }
    if CommandLine.arguments.contains("--ships") {
        try surveyStartingShips()
        try surveyShips()
        try surveyProgression()
    }
} catch {
    print("Economy check failed", error)
    exit(1)
}
