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
        // Public parties alone, hold kept, fly the passenger path. A job or
        // a sale with parties is one selection: job, parties and sale go
        // together. A hand launch re-checks the cabin board of its own
        // shift, so parties booked for a later shift leave as approved
        // one-stop orders.
        if plan.cabin != nil, plan.offer == nil, plan.spareCargo == .keep {
            try carry(plan)
            return
        }
        // Named units the quote itself never cleared are a forecast error,
        // before any launch and whatever news follows.
        if let chose = plan.spareCargo.units, chose != plan.plannedSale { throw ProbeError.inconsistentForecast }
        if plan.cabin != nil, plan.waitSeconds > 0 {
            try approveAhead(plan)
            return
        }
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
        func shocked(_ item: CommodityID, before arrival: GameTime) -> Bool {
            wireShock(item, at: plan.destination, after: quotedAt, before: arrival, in: state.world?.history ?? [])
        }
        // Launch exactly the reviewed plan: its job, parties, burn and spare-cargo
        // choice, so goods an earlier short sale left aboard stay unsold
        // unless the plan names them. A story published during a dock wait
        // can shrink what the buyer takes; the launch then refuses the old
        // units, and the captain reviews the sale to what the buyer now
        // takes, keeping the rest aboard. Any other change still fails.
        var selection = VoyageSelection(plan: plan)
        var review: (chose: CargoDisposal, sells: CargoDisposal)?
        if let chose = plan.spareCargo.units {
            let sells = try launchForecast(plan).plannedSale
            if sells != chose {
                let landing = GameTime(elapsedSeconds: flight.arrivalElapsedSeconds)
                guard let reviewed = reviewedSale(for: plan, buyerTakes: sells, shocked: { shocked($0, before: landing) })
                else { throw ProbeError.inconsistentForecast }
                selection.spareCargo = .selling(reviewed)
                review = (chose, reviewed)
            }
        }
        try send(.departVoyage(selection, ship: ship))
        guard let journey = state.activeJourney, journey.arrivesAt.elapsedSeconds == flight.arrivalElapsedSeconds,
              journey.fuelCommitted == flight.fuelRequired else { throw ProbeError.inconsistentForecast }
        let expected = plan.forecast.manifest
        let loaded = journey.manifest
        try send(.advanceTime(to: journey.arrivesAt))
        // Sell exactly what the plan forecast. Kept goods stay aboard.
        let planned = try state.arrivalBids(selecting: loaded.plannedSale, catalog: catalog)
        if !planned.isEmpty {
            try send(.sellArrivalCargo(journey: journey.id, bids: planned, after: state.dockedReceipt?.settledUnits))
        }
        guard let receipt = state.ledger.latest else { throw ProbeError.missingContent }
        if loaded == expected && receipt.realizedNet == plan.forecast.net { return }

        // Only newly announced shocks to this cargo at this destination may
        // change spot proceeds. Signed fees, freight and fuel must still match.
        let news = state.world?.history.filter { $0.announcedAt > quotedAt } ?? []
        func exposed(_ sale: CargoSale) -> Bool {
            sale.kind == .spot && shocked(sale.basis.commodity, before: journey.arrivesAt)
        }
        let protected = expected.forecastSales.filter { !exposed($0) }
        let repriced = repricedManifest(expected, loaded: loaded, reviewed: review != nil)
        func spotNet(_ sales: [CargoSale]) -> Int {
            sales.filter(exposed).reduce(0) { $0 + $1.proceeds - $1.basis.cost }
        }
        let difference = spotNet(receipt.sales) - spotNet(expected.forecastSales)
        guard !news.isEmpty, loaded == repriced,
              loaded.forecastSales.filter({ !exposed($0) }) == protected,
              receipt.sales.filter({ !exposed($0) }) == protected,
              receipt.realizedNet == plan.forecast.net + difference else { throw ProbeError.inconsistentForecast }
        if let review {
            print("  Wire update before launch · sale reviewed from \(review.chose.quantity) to \(review.sells.quantity) units, rest kept aboard")
        }
        print("  Wire update · \(plan.forecast.net) cr forecast · \(receipt.realizedNet) cr realized")
    }
}

extension Playthrough {
    /// The launch's own quote and forecast for `plan` here and now: the
    /// plan's job, parties and their bags aboard, and its sale choice, as
    /// `.departVoyage` charts and prices the flight.
    func launchForecast(_ plan: LoadPlan) throws -> FlightManifest {
        let quote = try planner.quote(destination: plan.destination, burnProfile: plan.forecast.quote.burnProfile,
                                      ship: ship, state: state, catalog: catalog, cabin: plan.cabin)
        return try state.forecast(quote, catalog: catalog, offer: plan.offer, cabin: plan.cabin,
                                  spareCargo: plan.spareCargo).manifest
    }
}

extension Playthrough {
    /// A departure with parties booked for a later shift, flown as the
    /// one-stop orders `ScheduledLeg(plan:)` builds: cargo bought within the
    /// plan's unit limits and spend cap at the departure, the job signed
    /// then, the parties boarded and the plan's own sale made on arrival.
    /// Only the cargo price may move from the quote, and it is checked
    /// independently, good by good: the quote's purchases are bought on a
    /// copy now and again at the departure, and the wallet must move by
    /// exactly the receipt's payments less that purchase, the top-up and
    /// fees. The spend cap is the quoted purchase and top-up, so only a
    /// total outlay at or under the quote can fly. A story that changes
    /// the sale, or a price over the plan's limits, stops the orders at
    /// the berth; the probe reports that as a failed forecast rather than
    /// reviewing it.
    mutating func approveAhead(_ plan: LoadPlan) throws {
        guard let origin = state.player.currentStation else { throw ProbeError.missingContent }
        let flight = plan.forecast.quote
        let departure = GameTime(elapsedSeconds: flight.departureElapsedSeconds)
        func spend(_ game: Playthrough) throws -> [CommodityID: Int] {
            var copy = game, paid: [CommodityID: Int] = [:]
            for order in plan.purchases {
                paid[order.commodity, default: 0] -= try copy.send(
                    .buy(commodity: order.commodity, quantity: order.quantity, station: origin, ship: copy.ship))
            }
            return paid
        }
        let quotedCost = plan.purchases.reduce(into: [CommodityID: Int]()) { $0[$1.commodity, default: 0] += $1.total }
        guard try spend(self) == quotedCost else { throw ProbeError.inconsistentForecast }
        var later = self
        try later.send(.advanceTime(to: departure))
        let paid = try spend(later)
        let drift = paid.reduce(into: [CommodityID: Int]()) { $0[$1.key] = $1.value - quotedCost[$1.key, default: 0] }
            .filter { $0.value != 0 }
        let total = drift.values.reduce(0, +)

        let old = state.ledger.paidTrips, wallet = state.player.credits
        try send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship))
        try send(.advanceTime(to: GameTime(elapsedSeconds: flight.arrivalElapsedSeconds)))
        let quoted = plan.forecast.manifest
        func cost(_ sales: [CargoSale], of item: CommodityID? = nil) -> Int {
            sales.filter { item == nil || $0.basis.commodity == item }.reduce(0) { $0 + $1.basis.cost }
        }
        guard let receipt = state.ledger.latest, state.ledger.paidTrips == old + 1,
              receipt.journey.departedAt == departure, state.player.currentStation == plan.destination,
              state.orders.active == nil,
              purchaseDrifts(receipt.manifest, from: quoted)?.filter({ $0.value != 0 }) == drift,
              receipt.sales.map(saleTerms) == quoted.forecastSales.map(saleTerms),
              receipt.realizedNet == plan.forecast.net - (cost(receipt.sales) - cost(quoted.forecastSales)),
              state.player.credits - wallet
                == receipt.proceeds - paid.values.reduce(0, +) - plan.forecast.topUpCost - quoted.fees
        else { throw ProbeError.inconsistentForecast }
        // Each good's sold cost moves with its independent price change:
        // not at all when the price held, all of it when every unit sold,
        // and part of it, the same way, when some stayed aboard.
        for item in Set(quoted.cargo.map(\.commodity)) {
            let change = drift[item, default: 0]
            let units = quoted.cargo.filter { $0.commodity == item }.reduce(0) { $0 + $1.quantity }
            let sold = quoted.forecastSales.filter { $0.basis.commodity == item }.reduce(0) { $0 + $1.basis.quantity }
            let moved = cost(receipt.sales, of: item) - cost(quoted.forecastSales, of: item)
            let fits = change == 0 ? moved == 0
                : sold >= units ? moved == change
                : (change > 0 ? (0...change).contains(moved) : (change...0).contains(moved))
            guard fits else { throw ProbeError.inconsistentForecast }
        }
        if total != 0 {
            print("  Orders bought at departure · cargo \(total > 0 ? "+" : "")\(total) cr against the quote · " +
                  "\(plan.forecast.net) cr forecast · \(receipt.realizedNet) cr realized")
        }
        if state.isPaused { try send(.setPaused(false)) }
    }
}

/// What each good's lots cost in `actual` less in `quoted`, nil if anything
/// else differs: goods, units, job, parties, fuel, fees, sale proceeds or
/// what was kept. Orders buy when they depart, so only the purchase price
/// may move between a quote and a later departure.
func purchaseDrifts(_ actual: FlightManifest, from quoted: FlightManifest) -> [CommodityID: Int]? {
    guard actual.contract == quoted.contract, actual.passengers == quoted.passengers,
          actual.sponsoredFuel == quoted.sponsoredFuel, actual.fuelValue == quoted.fuelValue,
          actual.fuelPurchases == quoted.fuelPurchases, actual.fees == quoted.fees,
          actual.keepExtras == quoted.keepExtras,
          actual.cargo.map(lotTerms) == quoted.cargo.map(lotTerms),
          actual.forecastSales.map(saleTerms) == quoted.forecastSales.map(saleTerms) else { return nil }
    var drift: [CommodityID: Int] = [:]
    for (now, then) in zip(actual.cargo, quoted.cargo) { drift[now.commodity, default: 0] += now.cost - then.cost }
    return drift
}

/// The total of `purchaseDrifts`: how much more (or less) `actual` paid
/// for its cargo than `quoted`, nil if anything else differs.
func purchaseDrift(_ actual: FlightManifest, from quoted: FlightManifest) -> Int? {
    purchaseDrifts(actual, from: quoted)?.values.reduce(0, +)
}

/// A lot's good, units and opening stock: everything but what it cost.
func lotTerms(_ basis: CargoBasis) -> [String] {
    [basis.commodity.rawValue, String(basis.quantity), String(basis.openingQuantity), String(basis.openingCost)]
}

/// A sale's lot terms, proceeds and kind: everything but the lot's cost.
func saleTerms(_ sale: CargoSale) -> [String] { lotTerms(sale.basis) + [String(sale.proceeds), sale.kind.rawValue] }

/// The manifest a launch must carry when only news moved its spot sales:
/// the quoted cargo, job, parties, fuel and fees with the sales as loaded.
/// A reviewed sale keeps the rest of the hold aboard.
func repricedManifest(_ expected: FlightManifest, loaded: FlightManifest, reviewed: Bool) -> FlightManifest {
    FlightManifest(cargo: expected.cargo, contract: expected.contract, passengers: expected.passengers,
                   sponsoredFuel: expected.sponsoredFuel, fuelValue: expected.fuelValue,
                   fuelPurchases: expected.fuelPurchases, fees: expected.fees,
                   forecastSales: loaded.forecastSales, keepExtras: reviewed ? true : expected.keepExtras)
}

/// Whether a Wire story published after the quote moves `item` at `port`
/// by `arrival`. Only such news may change a replayed sale.
func wireShock(_ item: CommodityID, at port: StationID, after quotedAt: GameTime, before arrival: GameTime,
               in history: [WorldEvent]) -> Bool {
    history.contains { event in
        event.announcedAt > quotedAt && event.impacts.contains {
            $0.station == port && $0.commodity == item && event.begins($0) < arrival
        }
    }
}

/// The review of `plan`'s named sale. A plan that never cleared every
/// named unit at its own quote has nothing to review, whatever the news.
func reviewedSale(for plan: LoadPlan, buyerTakes sells: CargoDisposal,
                  shocked: (CommodityID) -> Bool) -> CargoDisposal? {
    guard let chose = plan.spareCargo.units, chose == plan.plannedSale else { return nil }
    return reviewedSale(chose: chose, buyerTakes: sells, shocked: shocked)
}

/// The sale a captain reviews to when news shrank what the buyer takes:
/// every named good sells as chosen or, if the news moved it, fewer units.
/// Nil for any other change, which the probe treats as a failed forecast.
func reviewedSale(chose: CargoDisposal, buyerTakes sells: CargoDisposal,
                  shocked: (CommodityID) -> Bool) -> CargoDisposal? {
    guard sells != chose, sells.goods.isSubset(of: chose.goods),
          chose.goods.allSatisfy({ sells[$0] == chose[$0] || (sells[$0] < chose[$0] && shocked($0)) })
    else { return nil }
    return sells
}

extension Playthrough {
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
                if plans.contains(where: { $0.offer != nil || $0.cabin != nil }) { signed += 1 }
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
            var game = visit
            game.state.player.currentStation = lane.origin
            game.state.player.credits = 12_000
            game.state.board = .posted(for: game.state, catalog: game.catalog)
            guard game.state.board.offers.contains(where: { $0.lane.id == lane.id }) else { continue }
            // A conversion can certify the ship even when the cargo fits stock.
            // Check each legal combination, starting with an unmodified hull.
            models: for model in fixture.catalog.hullsByPrice {
                let stock = model.stockShip(id: game.ship, serial: 1)
                for system in [nil] + model.systems.map(Optional.some) {
                    for fitting in [nil] + UtilityFitting.allCases.map(Optional.some) {
                        var ship = stock.configured(system: system).configured(with: fitting)
                        ship.fuel = ship.fuelCapacity
                        guard game.catalog.canHaul(lane, on: ship) else { continue }
                        game.state.player.ownedShips[ship.id] = ship
                        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner,
                                               destinations: [lane.destination])
                        guard let plan = desk.jobs.first(where: { $0.offer.lane.id == lane.id })?.best,
                              plan.affordable, plan.forecast.net > 0 else { continue }
                        try game.execute(plan)
                        delivered.insert(lane.id)
                        break models
                    }
                }
            }
        }
    }
    print("Profitable contracts flown\t\(delivered.count)/\(fixture.catalog.freightLanes.count)")
    let missing = fixture.catalog.freightLanes.filter { !delivered.contains($0.id) }.map(\.name)
    if !missing.isEmpty { throw ProbeError.unservedOrders(missing) }
}
