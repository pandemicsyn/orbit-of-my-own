import Foundation
import GameCore
import GameContent
import OrbitalMechanics

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

extension Playthrough {
    /// Forecasts include every published event. Replay that information set
    /// exactly, then allow the actual career to receive new Wire stories.
    mutating func execute(_ plan: LoadPlan) throws {
        let quotedAt = state.currentTime
        if let next = state.world?.nextAnnouncement, next.elapsedSeconds < plan.forecast.quote.arrivalElapsedSeconds {
            var known = self
            known.catalog.stories = []
            try known.replay(plan, quotedAt: quotedAt)
        }
        try replay(plan, quotedAt: quotedAt)
    }

    private mutating func replay(_ plan: LoadPlan, quotedAt: GameTime) throws {
        guard let origin = state.player.currentStation else { throw ProbeError.missingContent }
        for order in plan.purchases {
            try send(.buy(commodity: order.commodity, quantity: order.quantity, station: origin, ship: ship))
        }
        let flight = plan.forecast.quote
        if plan.forecast.fuelToBuy > 0 {
            try send(.refuel(units: plan.forecast.fuelToBuy, station: origin, ship: ship))
        }
        if plan.waitSeconds > 0 {
            try send(.advanceTime(to: GameTime(elapsedSeconds: flight.departureElapsedSeconds)))
        }
        if let offer = plan.offer {
            try send(.signAndDepart(offer: offer.id, burnProfile: flight.burnProfile, ship: ship))
        } else {
            try send(.depart(destination: plan.destination, burnProfile: flight.burnProfile, ship: ship))
        }
        guard let journey = state.activeJourney, journey.arrivesAt.elapsedSeconds == flight.arrivalElapsedSeconds,
              journey.fuelCommitted == flight.fuelRequired else { throw ProbeError.inconsistentForecast }
        let expected = plan.forecast.manifest
        let loaded = journey.manifest
        try send(.advanceTime(to: journey.arrivesAt))
        if !(try state.arrivalBids(catalog: catalog)).isEmpty { try send(.sellArrivalCargo(journey: journey.id)) }
        guard let receipt = state.ledger.latest else { throw ProbeError.missingContent }
        if loaded == expected && receipt.realizedNet == plan.forecast.net { return }

        // Only newly announced shocks to this cargo at this destination may
        // change spot proceeds. Signed fees, freight and fuel must still match.
        let news = state.world?.history.filter { $0.announcedAt > quotedAt } ?? []
        func exposed(_ sale: CargoSale) -> Bool {
            sale.kind == .spot && news.contains { event in
                event.impacts.contains {
                    $0.station == plan.destination && $0.commodity == sale.basis.commodity &&
                        event.begins($0) < journey.arrivesAt
                }
            }
        }
        let protected = expected.forecastSales.filter { !exposed($0) }
        let repriced = FlightManifest(cargo: expected.cargo, contract: expected.contract,
                                      sponsoredFuel: expected.sponsoredFuel, fuelValue: expected.fuelValue,
                                      fuelPurchases: expected.fuelPurchases, fees: expected.fees,
                                      forecastSales: loaded.forecastSales, keepExtras: expected.keepExtras)
        func spotNet(_ sales: [CargoSale]) -> Int {
            sales.filter(exposed).reduce(0) { $0 + $1.proceeds - $1.basis.cost }
        }
        let difference = spotNet(receipt.sales) - spotNet(expected.forecastSales)
        guard !news.isEmpty, loaded == repriced,
              loaded.forecastSales.filter({ !exposed($0) }) == protected,
              receipt.sales.filter({ !exposed($0) }) == protected,
              receipt.realizedNet == plan.forecast.net + difference else { throw ProbeError.inconsistentForecast }
        print("  Wire update · \(plan.forecast.net) cr forecast · \(receipt.realizedNet) cr realized")
    }

    /// Sample mixed loads using half-hold pairs and by filling spare space on
    /// signed jobs. This is a reproducible strategy, not an optimality claim.
    func mixedLoads(basedOn plans: [LoadPlan]) throws -> [LoadPlan] {
        guard let origin = state.player.currentStation, let hull = state.player.ownedShips[ship] else {
            throw ProbeError.missingContent
        }
        let goods = catalog.commodities.keys.sorted { $0.rawValue < $1.rawValue }
        var mixed: [LoadPlan] = []
        for plan in plans {
            guard let primary = plan.purchases.first else { continue }
            let quantity = plan.offer == nil ? primary.quantity / 2 : primary.quantity
            guard quantity > 0 else { continue }
            var working = self
            let units = plan.forecast.fuelToBuy
            if units > 0 { try working.send(.refuel(units: units, station: origin, ship: ship)) }
            try working.send(.buy(commodity: primary.commodity, quantity: quantity, station: origin, ship: ship))
            guard let loaded = working.state.player.ownedShips[ship],
                  catalog.cargoUnitsUsed(by: loaded) < hull.cargoCapacity else { continue }
            for second in goods where second != primary.commodity {
                let amount = working.state.maximumOrder(.buy, for: second, catalog: catalog)
                guard amount > 0 else { continue }
                do {
                    let load = try state.loadPlan(
                        for: plan.forecast.quote, buying: [primary.commodity: quantity, second: amount],
                        offer: plan.offer, catalog: catalog, planner: planner
                    )
                    if load.affordable, load.forecast.unsold == 0 { mixed.append(load) }
                } catch let error as CommandRejection where [.unavailableRoute, .deadlineMissed].contains(error.reason) {
                    // The additional payload can put a departure out of range or make it late.
                    continue
                }
            }
        }
        return mixed
    }
}

private func best(_ loads: [LoadPlan]) -> LoadPlan? {
    loads.max { $0.forecast.ratePerDay < $1.forecast.ratePerDay }
}

/// Independent visits every 30 days. The full-tank counterfactual isolates
/// trade economics from a previous player's wallet and fuel decisions.
func surveyNetwork() throws {
    let start = Playthrough()
    let stations = start.catalog.stations.values.sorted { $0.displayName < $1.displayName }
    print("Ten years · independent visits · full tank · opening wallet")
    print("Origin\tVisits\tNow\tSpot+\tJobs or spot+\t2+ buyers\tE/S/X\tWindow or now\tMixed or single+\tMixed wins\tWaits")
    for port in stations {
        var visits = 0, departures = 0, spot = 0, profitable = 0, choices = 0
        var funded = 0, expanded = 0, mixedWins = 0, waits = 0
        var winners: [BurnProfile: Int] = [:]
        for days in stride(from: 0, to: 3_650, by: 30) {
            var dock = start
            let ship = dock.ship
            dock.state.player.currentStation = port.id
            dock.state.player.ownedShips[ship]?.lots = []
            dock.state.player.ownedShips[ship]?.fuel = 80
            dock.state.board = .posted(for: dock.state, catalog: dock.catalog)
            let time = GameTime(elapsedSeconds: start.state.currentTime.elapsedSeconds + Int64(days) * day)
            try dock.send(.advanceTime(to: time))

            let desk = FreightDesk(state: dock.state, catalog: dock.catalog, planner: planner)
            let loads = desk.singleLoads()
            let now = loads.filter { $0.waitSeconds == 0 && $0.forecast.net > 0 }
            visits += 1
            if desk.flights.contains(where: { $0.departureElapsedSeconds == time.elapsedSeconds }) { departures += 1 }
            if now.contains(where: { $0.offer == nil }) { spot += 1 }
            if let winner = best(now) {
                profitable += 1
                winners[winner.forecast.quote.burnProfile, default: 0] += 1
            }
            if Set(now.map(\.destination)).count > 1 { choices += 1 }
            if !desk.flights.isEmpty { funded += 1 }
            let mixed = try dock.mixedLoads(basedOn: loads)
            if let winner = best(loads + mixed), winner.forecast.net > 0 {
                expanded += 1
                if winner.purchases.count > 1 { mixedWins += 1 }
                if winner.waitSeconds > 0 { waits += 1 }
                try dock.execute(winner)
            }
        }
        let byBurn = BurnProfile.allCases.map { String(winners[$0, default: 0]) }.joined(separator: "/")
        print("\(port.displayName)\t\(visits)\t\(departures)\t\(spot)\t\(profitable)\t\(choices)\t\(byBurn)\t\(funded)\t\(expanded)\t\(mixedWins)\t\(waits)")
        if profitable * 5 < departures * 4 || funded != visits { throw ProbeError.networkThreshold(port.id) }
    }
}

/// Carry the same hull, lots, wallet, depleted markets and fuel between calls.
func sequentialRun() throws {
    print("Sequential play · highest forecast net per elapsed day")
    var game = Playthrough()
    try game.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: game.ship))
    try game.send(.buy(commodity: water, quantity: 8, station: ceres, ship: game.ship))
    var firstUpgrade: Int?
    var wait: Int64 = 0, recoveries = 0, emptyLegs = 0, net = 0, volume = 0
    let start = game.state.currentTime.elapsedSeconds
    for leg in 1...12 {
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let plans = desk.singleLoads()
        let mix = try game.mixedLoads(basedOn: plans)
        if let plan = leg == 1 ? plans.first(where: {
            $0.offer?.commodity == water && $0.destination == mars && $0.forecast.quote.burnProfile == .economy && $0.waitSeconds == 0
        }) : best(plans + mix) {
            wait += plan.waitSeconds
            try game.execute(plan)
        } else if let aid = planner.sponsorship(for: game.state, catalog: game.catalog) {
            wait += (aid.waitUntil ?? game.state.currentTime).elapsedSeconds - game.state.currentTime.elapsedSeconds
            try game.send(.sponsoredDeparture(destination: aid.destination, waitUntil: aid.waitUntil, ship: game.ship))
            try game.send(.advanceTime(to: aid.arrival))
            recoveries += 1
        } else { throw ProbeError.missingContent }
        guard let receipt = game.state.ledger.latest, let port = game.catalog.stations[receipt.journey.destination] else {
            throw ProbeError.missingContent
        }
        if receipt.manifest.quantity == 0 { emptyLegs += 1 }
        volume += receipt.manifest.cargo.reduce(0) {
            $0 + $1.quantity * (game.catalog.commodities[$1.commodity]?.cargoUnitsPerItem ?? 0)
        }
        net += receipt.realizedNet
        if firstUpgrade == nil, (try? game.state.refitCost(.freightRack, ship: game.ship, catalog: game.catalog)) != nil {
            try game.send(.refit(.freightRack, ship: game.ship))
            firstUpgrade = leg
        }
        let source = receipt.manifest.contract?.lane.name ?? (receipt.manifest.sponsored ? "Sponsored" : "Spot")
        print("\(leg)\t\(port.displayName)\t\(source)\t\(receipt.journey.burnProfile.rawValue)\t\(receipt.realizedNet) cr net\t\(game.state.player.credits) cr cash")
    }
    let elapsed = Double(game.state.currentTime.elapsedSeconds - start) / Double(day)
    print(String(format: "Net %.2f cr/day · %.2f cr/hold unit · %.1f days waiting · %d empty · %d sponsored · first rack leg %d",
                 Double(net) / elapsed, Double(net) / Double(volume), Double(wait) / Double(day), emptyLegs, recoveries, firstUpgrade ?? 0))
    guard let firstUpgrade, (2...4).contains(firstUpgrade) else { throw ProbeError.missingContent }
}

/// Use the signed career here. The longer anonymous runs below deliberately
/// keep the original Cicada baseline for comparisons with earlier reports.
func surveyStartingShips() throws {
    print("First dispatch · sell spare machinery · order the missing cargo · Economy now")
    print("Background\tShip\tJob\tPassenger\tFare included\tFuel\tNet\tCash on arrival")
    for origin in CaptainOrigin.allCases {
        var game = Playthrough(GameContent.newCareer)
        game.state.worldSeed = 31
        guard let registry = game.catalog.registry else { throw ProbeError.missingContent }
        var license = registry.draft()
        license.origin = origin
        if origin == .offWatch { license.home = registry.earth }
        try game.send(.signLicense(license))
        let balance = game.state.player.credits
        try game.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: game.ship))
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false, profiles: [.economy])
        guard let ship = game.state.player.boardedShip, let offer = game.state.firstDispatch(in: game.catalog),
              let plan = desk.jobs.first(where: { $0.id == offer.id })?.best, plan.affordable, plan.forecast.net > 0
        else { throw ProbeError.unservedOrders([origin.title]) }
        try game.execute(plan)
        guard let receipt = game.state.ledger.latest, receipt.manifest.contract == offer,
              receipt.passengerFare == (offer.lane.passenger?.fare ?? 0), game.state.player.credits > balance else {
            throw ProbeError.inconsistentForecast
        }
        print([origin.title, ship.displayName, offer.lane.name, offer.lane.passenger?.name ?? "—",
               "\(receipt.passengerFare)", "\(receipt.journey.fuelCommitted)", "\(receipt.realizedNet)",
               "\(game.state.player.credits)"].joined(separator: "\t"))
    }
}

/// Buy each stock model at its actual yard. Sample independent arrivals so
/// the comparison reflects the local goods, timetable and operating budget.
/// Replay winning voyages and every distinct lane at least once.
func surveyShips() throws {
    let fixture = Playthrough()
    var delivered: Set<FreightLaneID> = []
    let dates = Array(stride(from: 0, to: 3_650, by: 90))
    print("Shipyards · ten years · independent visits · 10,000 cr after purchase")
    print("Ship\tDealer\tProfit+\tSigned+\tMedian best net/day\tPeak net/trip")
    for model in fixture.catalog.hullsByPrice {
        for port in model.dealers {
            var rates: [Double] = []
            var signed = 0, bestNet = 0
            for offset in dates {
                var game = fixture
                game.state.player.currentStation = port
                game.state.player.credits = model.price + 10_000
                game.state.board = .posted(for: game.state, catalog: game.catalog)
                let date = GameTime(elapsedSeconds: game.state.currentTime.elapsedSeconds + Int64(offset) * day)
                try game.send(.advanceTime(to: date))
                try game.send(.purchase(game.state.purchaseQuote(for: model.id, catalog: game.catalog)))
                let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
                let plans = desk.singleLoads().filter { $0.forecast.net > 0 }
                guard !desk.flights.isEmpty else { throw ProbeError.networkThreshold(port) }
                if plans.contains(where: { $0.offer != nil }) { signed += 1 }
                if let winner = best(plans) {
                    rates.append(winner.forecast.ratePerDay)
                    bestNet = max(bestNet, plans.map(\.forecast.net).max() ?? 0)
                    try game.execute(winner)
                }
            }
            rates.sort()
            let rate = rates.isEmpty ? 0 : rates[rates.count / 2]
            let station = fixture.catalog.stations[port]?.displayName ?? port.rawValue
            print("\(model.displayName)\t\(station)\t\(rates.count)/\(dates.count)\t\(signed)/\(dates.count)\t\(String(format: "%.2f", rate))\t\(bestNet)")
            if rates.isEmpty { throw ProbeError.networkThreshold(port) }
        }
    }

    // Check specialist work away from dealers too. A lane must be posted,
    // profitable, and actually settle for its quoted amount.
    for offset in dates {
        var visit = fixture
        let date = GameTime(elapsedSeconds: visit.state.currentTime.elapsedSeconds + Int64(offset) * day)
        try visit.send(.advanceTime(to: date))
        for lane in fixture.catalog.freightLanes where !delivered.contains(lane.id) {
            for model in fixture.catalog.hullsByPrice
                where lane.accepts(model) {
                var game = visit
                game.state.player.currentStation = lane.origin
                game.state.player.credits = 10_000
                let ship = game.ship
                game.state.player.ownedShips[ship] = model.stockShip(id: ship, serial: 1)
                game.state.board = .posted(for: game.state, catalog: game.catalog)
                let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, destinations: [lane.destination])
                if let plan = desk.jobs.first(where: { $0.offer.lane.id == lane.id })?.best, plan.affordable, plan.forecast.net > 0 {
                    try game.execute(plan)
                    delivered.insert(lane.id)
                    break
                }
            }
        }
    }
    print("Profitable contracts flown\t\(delivered.count)/\(fixture.catalog.freightLanes.count)")
    let missing = fixture.catalog.freightLanes.filter { !delivered.contains($0.id) }.map(\.name)
    if !missing.isEmpty { throw ProbeError.unservedOrders(missing) }
}

/// Follow one captain from the opening inventory, with no balance resets,
/// free repositioning or parallel earnings. These are ordinary game commands
/// in a disposable test scenario. No orders are placed in a player's game.
func surveyProgression() throws {
    var game = Playthrough()
    let start = game.state.player.credits
    var legs = 0
    func milestone(_ name: String) {
        print("\(legs) deliveries and spot runs\t\(name)\t\(game.state.player.credits) cr\tDay \(game.state.currentTime.elapsedSeconds / day)")
    }
    func visit(_ station: StationID) throws {
        if game.state.player.currentStation == station { return }
        guard let ticket = planner.starlinerOptions(for: game.state, catalog: game.catalog)[station]?.cheapest,
              !ticket.standby else { throw ProbeError.missingContent }
        try game.send(.book(ticket))
        try game.send(.advanceTime(to: ticket.arrival))
    }
    func buy(_ name: String, at station: StationID, trade: Bool = false) throws -> ShipID {
        try visit(station)
        let id = ShipHullID(rawValue: "hull." + name)
        let quote = try game.state.purchaseQuote(for: id, trading: trade ? game.ship : nil, catalog: game.catalog)
        try game.send(.purchase(quote))
        milestone("Aboard \(quote.ship.displayName)")
        return quote.ship.id
    }
    func earn(_ target: Int) throws {
        while game.state.player.credits < target {
            let work = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
            guard legs < 100, let plan = best(work.singleLoads()) else { throw ProbeError.missingContent }
            try game.execute(plan)
            legs += 1
        }
    }
    print("Captain progression · single loads · ordinary fares · no cash injections")
    try game.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: game.ship))
    for id in [FreightLaneID.arcadiaCoolant, .lunarTugReserve] {
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false, profiles: [.economy])
        guard let load = desk.jobs.first(where: { $0.offer.lane.id == id })?.best else { throw ProbeError.missingContent }
        try game.execute(load)
        legs += 1
    }
    let mule = try buy("mule", at: earth, trade: true)
    try earn(9_500)
    _ = try buy("swift", at: earth)
    try earn(16_500)
    _ = try buy("caravel", at: earth)
    try earn(47_000)
    _ = try buy("massif", at: ceres)
    let yard = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
    guard let shipment = best(yard.singleLoads().filter { ($0.offer?.quantity ?? 0) >= 216 }),
          let berth = game.state.player.ownedShips[mule]?.berth else { throw ProbeError.missingContent }
    try game.execute(shipment)
    legs += 1
    milestone(shipment.offer?.lane.name ?? "Bulk delivery")
    try visit(berth)
    try game.send(.board(ship: mule))
    guard game.state.player.ownedShips.count == 4, game.state.ledger.cash.fares > 0,
          game.state.player.credits == start + game.state.ledger.cash.change else { throw ProbeError.inconsistentForecast }
    milestone("Back aboard the Mule · \(game.state.ledger.cash.fares) cr in fares")
}
