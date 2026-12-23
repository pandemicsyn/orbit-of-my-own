import Foundation
import GameContent
import GameCore
import OrbitalMechanics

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

do {
    let arguments = try SurveyDemand.arguments.get()
    if let demand = arguments.demand, arguments.survey != "--routes", arguments.survey != "--earnings",
       arguments.survey != "--lookahead" {
        print(RouteSurveyOptions.describe(demand: demand) + "; applies to the licensed careers this survey signs")
    }
    switch arguments.survey {
    case "--supply": try surveySupply()
    case "--collection": try surveyCollection()
    case "--outer": try surveyOuter()
    case "--routes": try surveyRoutes(RouteSurveyOptions(arguments))
    case "--lookahead": try surveyLookahead(LookaheadOptions(arguments))
    case "--standing": try surveyStanding()
    case "--recommendations": try surveyRecommendations(arguments)
    case "--settlements": try surveySettlements()
    case "--builders": try surveyBuilders()
    case "--shipyards": try surveyShipyards()
    case "--family-business": try surveyFamilyBusiness()
    case "--passengers": try surveyPassengers()
    case "--earnings":
        if arguments.has("--licensed") { try surveyLicensedHulls(arguments) } else { try surveyEarnings() }
    case "--progression": try surveyProgression()
    default:
        try report()
        try sequentialRun()
        if arguments.has("--events") { try surveyEvents() }
        if arguments.has("--network") { try surveyNetwork() }
        if arguments.has("--ships") {
            try surveyStartingShips()
            try surveyShips()
            try surveyProgression()
        }
    }
} catch {
    print("Economy check failed", error)
    exit(1)
}
