import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics

/// Comparable careers start with an issued ship and the same world seed.
/// All trips, workshop visits and local trades go through the command handler.
enum CareerTrack: String, CaseIterable {
    case freight, single, stock, used, courier, gas, passenger, express, heavy

    // Keep the historical --ships and unfiltered --progression matrix stable.
    static let defaults: [Self] = [.freight, .single, .stock, .used, .courier, .gas, .passenger]

    var specialist: Bool { self == .express || self == .heavy }

    func specializes(in lane: FreightLaneID) -> Bool {
        switch self {
        case .express: lane.rawValue.hasPrefix("express.")
        case .heavy: lane.rawValue.hasPrefix("line.")
        default: false
        }
    }

    var targets: [String] {
        switch self {
        case .express: ["swift", "shrike", "albatross"]
        case .heavy: ["mule", "caravel", "bastion", "massif"]
        case .courier: ["swift", "caravel"]
        case .gas: ["mule", "caravel", "narwhal", "leviathan"]
        case .passenger: ["tern", "manta", "leviathan"]
        case .freight, .single, .stock, .used: ["mule", "caravel", "gantry", "massif"]
        }
    }
}

let navigation = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

/// Measure the same itinerary under two play styles. This clock only observes
/// elapsed game time. It never advances the simulation or gates purchases.
private struct CareerClock {
    // Rotate each block so the same direction on a two-port line doesn't
    // always get the speedup. Each block has a 50/20/20/10 percent split.
    private static let speeds = [1, 4, 10, 1, 1, 100, 1, 10, 4, 1]
    private static let secondsPerStop = 15
    private var last: GameTime
    private var stops = 0
    private var normalSeconds = 0.0
    private var mixedSeconds = 0.0

    init(start: GameTime) { last = start }

    mutating func arrive(at time: GameTime) {
        let seconds = Double(time.elapsedSeconds - last.elapsedSeconds) / Double(day)
        let block = stops / Self.speeds.count
        let speed = Self.speeds[(stops + block) % Self.speeds.count]
        normalSeconds += seconds
        mixedSeconds += seconds / Double(speed)
        last = time
        stops += 1
    }

    var hours: [String] {
        [normalSeconds, mixedSeconds, mixedSeconds + Double(stops * Self.secondsPerStop)]
            .map { String(format: "%.3f", $0 / 3_600) }
    }
}

extension ShipHullDefinition {
    /// Prefer the largest frame for cargo builders, otherwise use the
    /// strongest available fuel saving. Respect the model's allowed parts.
    var surveySystem: ShipSystem? {
        systems.max { ($0.spec.hold, $0.spec.saving) < ($1.spec.hold, $1.spec.saving) }
    }
}

struct PurchaseGoal {
    let hull: ShipHullDefinition
    let reserve: Int
    let track: CareerTrack
    var leaseOnly = false

    // Keep both passenger ships. The captain can leave one at a terminal
    // and take a Starliner to the next dealer with no trade credit.
    var keepShip: Bool { track == .passenger && hull.tier != .small }

    func listing(in game: Playthrough, at port: StationID) -> UsedShip? {
        game.state.usedShips(at: port, catalog: game.catalog).first {
            $0.ship.hull == hull.id && $0.isLeaseReturn == leaseOnly
        }
    }

    func price(in game: Playthrough, at port: StationID) -> Int? {
        if track == .used {
            return listing(in: game, at: port)?.price
        }
        guard hull.factoryPorts(on: game.state.currentTime).contains(port) else { return nil }
        return game.state.purchasePrice(for: hull)
    }

    func canTrade(_ game: Playthrough, at port: StationID) -> Bool {
        if track.specialist && !game.state.rating(for: hull, in: game.catalog).qualified { return false }
        guard game.state.shipyardTripsRemaining == 0,
              let price = price(in: game, at: port), let ship = game.state.player.boardedShip,
              let old = game.catalog.hulls[ship.hull] else { return false }
        return game.state.player.credits + old.tradeValue(at: ship.condition, on: game.state.currentTime) >= price + reserve
    }

    func quote(_ game: Playthrough) throws -> ShipPurchase? {
        guard let port = game.state.player.currentStation else { return nil }
        if keepShip {
            guard let list = price(in: game, at: port), game.state.player.credits >= list + reserve else { return nil }
            return try game.state.purchaseQuote(for: hull.id, catalog: game.catalog)
        }
        guard canTrade(game, at: port), game.state.player.boardedShip?.lots.isEmpty == true else { return nil }
        if track == .used {
            guard let item = listing(in: game, at: port) else {
                throw ProbeError.missingContent
            }
            return try game.state.purchaseQuote(listing: item.id, trading: game.ship, catalog: game.catalog)
        }
        return try game.state.purchaseQuote(for: hull.id, trading: game.ship, catalog: game.catalog)
    }
}

extension Playthrough {
    /// Equip incrementally. A full factory tank can block a rack until
    /// after departure. The first dealer may also lack a builder's parts.
    mutating func maintain(track: CareerTrack, reserve: Int) throws {
        guard let active = state.player.boardedShip, let model = catalog.hulls[active.hull] else {
            throw ProbeError.missingContent
        }
        if active.condition <= 55, let quote = try? state.serviceQuote(for: ship, catalog: catalog), quote.balance >= reserve {
            try send(.service(quote))
        }
        guard track != .stock, state.ledger.serviceTrips >= UtilityFitting.requiredJobs else { return }
        // Keep the packet's tank for the trip to the outer dealer.
        let packet = track == .express && model.id.rawValue == "hull.shrike"
        if !packet, track != .single, active.fitting == nil, let cost = try? state.refitCost(.freightRack, ship: ship, catalog: catalog),
           state.player.credits >= cost + reserve {
            try send(.refit(.freightRack, ship: ship))
        }
        let system = packet ? model.systems.first { $0.rawValue == "horizon" } : model.surveySystem
        if packet && system == nil { throw SurveyFailure(description: "Shrike lacks the Horizon option") }
        if active.system == nil, let part = system,
           let terms = try? state.systemQuote(part, for: ship, catalog: catalog),
           terms.balance >= reserve {
            try send(.install(terms))
        }
    }

    /// Count a quiet gate as waiting on the next departure, not a flight.
    fileprivate mutating func flyNextFare() throws {
        for _ in 0..<20 {
            let desk = PassengerDesk(state: state, catalog: catalog, planner: navigation)
            if let plan = desk.departures.compactMap(\.best).first(where: { $0.affordable }) {
                return try carry(plan)
            }
            guard let shift = desk.offers.first?.nextShift, shift > state.currentTime else { break }
            try send(.advanceTime(to: shift))
        }
        throw ProbeError.missingContent
    }

    /// Choose among the live desk's funded departures, including public
    /// parties flying with express freight. A qualifying load takes priority
    /// over the usual circuit. Work toward a dealer only when ready to buy.
    private func specialistLoad(toward goal: PurchaseGoal) throws -> LoadPlan {
        let desk = FreightDesk(state: state, catalog: catalog, planner: navigation)
        let loads = desk.loads(.review(mixed: goal.track == .express))
        let ranked = TradeAdvice(loads, ledger: state.ledger).ranked(.balanced)
        guard let best = ranked.first, let port = state.player.currentStation else {
            throw ProbeError.inconsistentForecast
        }
        let shops = goal.hull.factoryPorts(on: state.currentTime)
        if shops.contains(where: { goal.canTrade(self, at: $0) }) {
            // A late change in demand can leave goods aboard. The trade-in
            // requires an empty hold, even when the ship is fully funded.
            let clear = ranked.filter { $0.forecast.unsold == 0 }
            let paying = clear.filter { $0.forecast.net > 0 }
            if let direct = paying.first(where: { shops.contains($0.destination) }) { return direct }
            if state.player.boardedShip?.lots.isEmpty == false, let unload = clear.first { return unload }
            // Fly paying connections when a loaded packet cannot reach
            // Neptune directly from the inner system.
            if goal.hull.id.rawValue == "hull.albatross" {
                let titan = StationID(rawValue: "station.titan-stillwater")
                let callisto = StationID(rawValue: "station.callisto-freeport")
                if port != titan, let leg = paying.first(where: { $0.destination == titan }) { return leg }
                if port != titan, let leg = paying.first(where: { $0.destination == callisto }) { return leg }
            }
        }
        let rating = state.rating(for: goal.hull, in: catalog)
        if rating.trainingRemaining > 0, let specialty = rating.specialty {
            if let training = ranked.first(where: { plan in
                if specialty == .passenger { return plan.cabin != nil }
                return plan.offer.map { specialty.credits($0.commodity, in: catalog) } ?? false
            }) { return training }
            if specialty == .bulkOre, let leg = ranked.first(where: { $0.destination == ceres }) { return leg }
        }
        return ranked.first { plan in
            plan.forecast.net > 0 && plan.offer.map { goal.track.specializes(in: $0.lane.id) } == true
        } ?? best
    }

    mutating func earn(toward goal: PurchaseGoal) throws {
        if goal.track.specialist {
            try execute(specialistLoad(toward: goal))
            if let port = state.player.currentStation, let active = state.player.boardedShip,
               !active.lots.isEmpty, goal.canTrade(self, at: port) {
                for item in active.freeCargo.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                    let units = state.maximumOrder(.sell, for: item, catalog: catalog)
                    if units > 0 { try send(.sell(commodity: item, quantity: units, station: port, ship: ship)) }
                }
            }
            return
        }
        // Take real cell deliveries for the final tank endorsement whenever
        // the hold allows, even on the passenger-led route.
        if goal.track == .passenger, state.qualifyingRuns(.tank, in: catalog) < 3,
           let job = FreightDesk(state: state, catalog: catalog, planner: navigation)
               .jobs.first(where: { $0.offer.commodity == cells && $0.best?.affordable == true })?.best {
            return try execute(job)
        }
        if goal.keepShip {
            let target = state.purchasePrice(for: goal.hull) + goal.reserve
            if state.player.credits >= target, let dealer = goal.hull.dealers.first,
               let ticket = navigation.starlinerOptions(for: state, catalog: catalog)[dealer]?.earliest,
               !ticket.standby, ticket.balance >= target {
                try send(.book(ticket))
                try send(.advanceTime(to: ticket.arrival))
                return
            }
            return try flyNextFare()
        }
        let desk = FreightDesk(state: state, catalog: catalog, planner: navigation)
        let shops = goal.track == .used ? goal.hull.usedPorts(on: state.currentTime) : goal.hull.factoryPorts(on: state.currentTime)
        if shops.contains(where: { goal.canTrade(self, at: $0) }) {
            let direct = desk.singleLoads().filter { shops.contains($0.destination) && $0.waitSeconds == 0 }
            if let plan = direct.max(by: { $0.forecast.ratePerDay < $1.forecast.ratePerDay }) {
                try execute(plan)
                return
            }
        }
        let options = desk.recommendations
        if let plan = options.first(where: { $0.forecast.net > 0 }) ?? options.first {
            try execute(plan)
        } else if let aid = navigation.sponsorship(for: state, catalog: catalog) {
            try send(.sponsoredDeparture(destination: aid.destination, waitUntil: aid.waitUntil, ship: ship))
            try send(.advanceTime(to: aid.arrival))
        } else {
            throw ProbeError.missingContent
        }
    }
}

func launchCareer(origin: CaptainOrigin, seed: UInt64,
                          demand: FreightDemandRules?? = SurveyDemand.override) throws -> (Playthrough, Int) {
    var game = Playthrough(GameContent.newCareer, demand: demand)
    game.state.worldSeed = seed
    guard let registry = game.catalog.registry else { throw ProbeError.missingContent }
    var license = registry.draft()
    license.origin = origin
    if origin == .offWatch { license.home = registry.earth }
    try game.send(.signLicense(license))
    let start = game.state.player.credits
    try game.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: game.ship))
    guard let dispatch = game.state.firstDispatch(in: game.catalog),
          let first = FreightDesk(state: game.state, catalog: game.catalog, planner: navigation, windows: false,
                                  profiles: [.economy]).jobs.first(where: { $0.id == dispatch.id })?.best else {
        throw ProbeError.missingContent
    }
    try game.execute(first)
    return (game, start)
}

@discardableResult
func surveyCareer(_ track: CareerTrack, origin: CaptainOrigin, seed: UInt64) throws -> Playthrough {
    let (career, start) = try launchCareer(origin: origin, seed: seed)
    var game = career
    var previous = 0, lastTime = GameContent.newCareer.initialState.currentTime
    var clock = CareerClock(start: lastTime)
    clock.arrive(at: game.state.currentTime) // Opening dispatch
    for name in track.targets {
        guard let target = game.catalog.hulls[ShipHullID(rawValue: "hull." + name)],
              let source = game.state.player.boardedShip.flatMap({ game.catalog.hulls[$0.hull] }) else {
            throw ProbeError.missingContent
        }
        let goal = PurchaseGoal(hull: target, reserve: target.tier.workingBalance, track: track)
        var attempts = 0, fitted = 0, specialistJobs = 0
        while try goal.quote(game) == nil {
            try game.maintain(track: track, reserve: source.tier.workingBalance)
            let previousReceipt = game.state.ledger.latest?.id
            try game.earn(toward: goal)
            if track.specialist {
                guard let receipt = game.state.ledger.latest, receipt.id != previousReceipt else {
                    throw ProbeError.inconsistentForecast
                }
                if receipt.deliveredContract, let job = receipt.manifest.contract,
                   track.specializes(in: job.lane.id) { specialistJobs += 1 }
            }
            if game.state.player.boardedShip?.installedModules.count == 2 { fitted += 1 }
            clock.arrive(at: game.state.currentTime)
            attempts += 1
            guard attempts < 4_000 else { throw ProbeError.inconsistentForecast }
        }
        if track.specialist && target.tier == .epic && specialistJobs == 0 {
            throw SurveyFailure(description: "No paid \(track.rawValue) contracts aboard \(source.displayName) in seed \(seed)")
        }
        guard let terms = try goal.quote(game), terms.canPurchase, terms.balance >= goal.reserve else {
            throw ProbeError.inconsistentForecast
        }
        try game.send(.purchase(terms))
        let trips = game.state.ledger.paidTrips
        let days = (game.state.currentTime.elapsedSeconds - lastTime.elapsedSeconds) / day
        try game.state.checkCaptain(catalog: game.catalog)
        guard trips >= GameState.firstPurchaseTrips, game.state.player.credits == start + game.state.ledger.cash.change,
              game.state.player.activeShip == terms.ship.id else { throw ProbeError.inconsistentForecast }
        let row = [track.rawValue, origin.rawValue, String(seed), source.displayName, target.displayName, String(trips - previous),
                   String(trips), String(fitted), String(days), String(terms.price), String(terms.allowance), String(terms.balance)]
        print((row + clock.hours + (track.specialist ? [String(specialistJobs)] : [])).joined(separator: "\t"))
        lastTime = game.state.currentTime
        previous = trips
    }
    return game
}

func surveyProgression() throws {
    var tracks = CareerTrack.defaults
    if let index = CommandLine.arguments.firstIndex(of: "--track") {
        guard CommandLine.arguments.indices.contains(index + 1),
              let selected = CareerTrack(rawValue: CommandLine.arguments[index + 1]) else { throw ProbeError.missingContent }
        tracks = [selected]
    }
    let extra = tracks.first?.specialist == true ? "\tSpecialist deliveries" : ""
    print("Career\tOrigin\tSeed\tFrom\tTo\tPaid trips\tTotal\tBoth slots\tDays\tPrice\tTrade-in\tCash left" +
          "\tTotal 1x hours\tTotal mixed flight hours\tTotal mixed hours with stops" + extra)
    if let index = CommandLine.arguments.firstIndex(of: "--worlds") {
        guard CommandLine.arguments.indices.contains(index + 1),
              let count = UInt64(CommandLine.arguments[index + 1]), count > 0 else {
            throw ProbeError.missingContent
        }
        // Run just one part of a large survey, or replay a single outlier.
        var start: UInt64 = 1
        if let offset = CommandLine.arguments.firstIndex(of: "--first-seed") {
            guard CommandLine.arguments.indices.contains(offset + 1),
                  let value = UInt64(CommandLine.arguments[offset + 1]) else { throw ProbeError.missingContent }
            start = value
        }
        guard start <= UInt64.max - (count - 1) else { throw ProbeError.missingContent }
        for seed in start...(start + (count - 1)) {
            for origin in CaptainOrigin.allCases {
                for track in tracks {
                    try surveyCareer(track, origin: origin, seed: seed)
                }
            }
        }
    } else {
        for track in tracks {
            try surveyCareer(track, origin: .dockworker, seed: 31)
        }
    }
}


/// Keep the ship and ports in play for 100 legs. A successful first load
/// alone says little about finding a paying return or exhausting a market.
func surveyEarnings() throws {
    func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    func number(_ value: Double) -> String { String(format: "%.1f", value) }
    var models = GameContent.coreLoop.catalog.hullsByPrice
    if let flag = CommandLine.arguments.firstIndex(of: "--hull") {
        let key = CommandLine.arguments.dropFirst(flag + 1).first ?? ""
        models = models.filter { $0.id.rawValue == key || $0.id.rawValue == "hull." + key }
        guard !models.isEmpty else { throw ProbeError.unknownHull(key) }
    }
    print("# Laboratory: unlicensed starter catalog at catalog freight rates, no market pressure. --licensed measures live rates.")
    print("100 legs per start · 9 seeds · 20,000 cr for operating expenses")
    print("Hull\tEquipment\tNet per trip\tDays per trip\tNet per day\tNonpositive legs / 900")
    for model in models {
        guard !model.dealers.isEmpty else { throw ProbeError.missingContent }
        for equip in [false, true] {
            var perTrip: [Double] = [], durations: [Double] = [], daily: [Double] = []
            var losses = 0
            for seed in 1...9 {
                var game = Playthrough()
                game.state.worldSeed = UInt64(seed)
                let origin = model.dealers[(seed - 1) % model.dealers.count]
                game.state.player.currentStation = origin
                game.state.player.credits = 20_000
                var hull = model.stockShip(id: game.ship, serial: 1)
                if equip {
                    hull = hull.configured(system: model.surveySystem).configured(with: .freightRack)
                    hull.fuel = hull.fuelCapacity
                }
                game.state.player.ownedShips[hull.id] = hull
                game.state.board = .posted(for: game.state, catalog: game.catalog)
                let start = game.state.currentTime
                var net = 0
                for _ in 0..<100 {
                    let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: navigation)
                    // In a thin market take the best available reposition.
                    guard let plan = desk.recommendations.first(where: { $0.forecast.net > 0 }) ??
                        desk.singleLoads().max(by: { $0.forecast.ratePerDay < $1.forecast.ratePerDay }) else {
                        throw ProbeError.networkThreshold(game.state.player.currentStation ?? origin)
                    }
                    try game.execute(plan)
                    guard let receipt = game.state.ledger.latest else { throw ProbeError.missingContent }
                    net += receipt.realizedNet
                    if receipt.realizedNet <= 0 { losses += 1 }
                }
                guard net > 0 else { throw ProbeError.networkThreshold(origin) }
                let days = Double(game.state.currentTime.elapsedSeconds - start.elapsedSeconds) / Double(day)
                perTrip.append(Double(net) / 100)
                durations.append(days / 100)
                daily.append(Double(net) / days)
            }
            let gear = equip ? (model.surveySystem?.spec.name ?? "Factory") + " + rack" : "Stock"
            print([model.displayName, gear, number(median(perTrip)), number(median(durations)),
                   number(median(daily)), String(losses)].joined(separator: "\t"))
        }
    }
}

/// Check the entire path without granting money, changing station, or
/// installing parts for free. The local shuttle stays at the liner terminal.
func surveyPassengerCareer() throws {
    print("Under My Own Name · first charter and trade into the Tern · public fares to fund the Manta")
    print("Seed\tPipit trips\tTern trips\tGuests on Tern\tLiner fare\tCash after buying Manta\tFirst Manta net\tTrade trips\tTrade days\tAllowance\tTern days incl. liner")
    for seed: UInt64 in 1...9 {
        let (career, openingCash) = try launchCareer(origin: .ownName, seed: seed)
        var game = career
        guard let shuttle = game.catalog.hulls[ShipHullID(rawValue: "hull.tern")],
              let jumper = game.catalog.hulls[ShipHullID(rawValue: "hull.manta")],
              let dealer = jumper.dealers.first else { throw ProbeError.missingContent }
        let goal = PurchaseGoal(hull: shuttle, reserve: 3_500, track: .courier)
        while try goal.quote(game) == nil {
            try game.maintain(track: .courier, reserve: 1_150)
            try game.earn(toward: goal)
            guard game.state.ledger.paidTrips < 300 else { throw ProbeError.inconsistentForecast }
        }
        guard let quote = try goal.quote(game), quote.canPurchase else { throw ProbeError.inconsistentForecast }
        try game.send(.purchase(quote))
        let initial = game.state.ledger.paidTrips, before = game.state.ledger.passengersCarried
        let parked = game.ship
        let started = game.state.currentTime.elapsedSeconds
        var trade: (trips: Int, days: Int64, allowance: Int)?
        let target = game.state.purchasePrice(for: jumper) + 8_000
        while game.state.player.credits < target + 1_000 {
            try game.maintain(track: .courier, reserve: 2_000)
            if trade == nil, game.state.player.credits + shuttle.tradeValue(at: 100) >= target,
               let result = try game.exchangeAfterRepositioning(at: dealer, for: jumper, reserve: 8_000) {
                trade = (game.state.ledger.paidTrips - initial, (result.arrival.elapsedSeconds - started) / day, result.allowance)
            }
            guard game.state.ledger.paidTrips - initial < 400 else { throw ProbeError.inconsistentForecast }
            try game.flyNextFare()
        }
        let trips = game.state.ledger.paidTrips - initial
        let carried = game.state.ledger.passengersCarried - before
        guard let ticket = navigation.starlinerOptions(for: game.state, catalog: game.catalog)[dealer]?.earliest,
              ticket.affordable, ticket.balance >= target else { throw ProbeError.inconsistentForecast }
        try game.send(.book(ticket))
        try game.send(.advanceTime(to: ticket.arrival))
        let purchase = try game.state.purchaseQuote(for: jumper.id, catalog: game.catalog)
        try game.send(.purchase(purchase))
        let desk = PassengerDesk(state: game.state, catalog: game.catalog, planner: navigation)
        guard let first = desk.departures.compactMap(\.best).first(where: { $0.affordable && $0.forecast.net > 0 }),
              initial >= GameState.firstPurchaseTrips, game.state.ledger.passengerFlights == trips,
              game.state.ledger.paidTrips == initial + trips, game.state.player.credits >= 8_000,
              game.state.player.ownedShips[parked]?.berth == ticket.origin else { throw ProbeError.inconsistentForecast }
        try game.carry(first)
        try game.state.checkCaptain(catalog: game.catalog)
        guard game.state.player.credits == openingCash + game.state.ledger.cash.change else {
            throw ProbeError.inconsistentForecast
        }
        guard let trade else { throw ProbeError.networkThreshold(dealer) }
        print("\(seed)\t\(initial)\t\(trips)\t\(carried)\t\(ticket.charge)\t\(purchase.balance)\t\(first.forecast.net)\t\(trade.trips)\t\(trade.days)\t\(trade.allowance)\t\((ticket.arrival.elapsedSeconds - started) / day)")
    }
}

private extension Playthrough {
    /// Compare buying outright with flying the actual shuttle to the yard.
    /// The empty transfer spends fuel and causes wear but earns no paid trip.
    func exchangeAfterRepositioning(
        at dealer: StationID, for model: ShipHullDefinition, reserve: Int
    ) throws -> (arrival: GameTime, allowance: Int)? {
        let flights = navigation.routes(from: state, to: dealer, catalog: catalog)
            .sorted { $0.arrivalElapsedSeconds < $1.arrivalElapsedSeconds }
        for flight in flights {
            guard let plan = try? state.loadPlan(for: flight, buying: [:], catalog: catalog, planner: navigation),
                  plan.affordable else { continue }
            var trade = self
            try trade.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship))
            try trade.send(.advanceTime(to: .init(elapsedSeconds: flight.arrivalElapsedSeconds)))
            let terms = try trade.state.purchaseQuote(for: model.id, trading: ship, catalog: catalog)
            guard terms.balance >= reserve, terms.canPurchase else { continue }
            try trade.send(.purchase(terms))
            guard trade.state.ledger.paidTrips == state.ledger.paidTrips,
                  trade.state.player.ownedShips[ship] == nil else { throw ProbeError.inconsistentForecast }
            return (trade.state.currentTime, terms.allowance)
        }
        return nil
    }
}

/// Start five copies at the same berth. Compare each outcome at the
/// original deadline, then play the normal freight strategy to a real sale.
func surveyFamilyBusiness() throws {
    let data = try GameContent.familyBusiness()
    let options = CommandLine.arguments
    let branches = ["control", "breakers", "bridge-loan", "sold", "cooperative"]
    print("seed\tending\tore\tmachinery\twork\tseats\tpaidTrips\tflightDays\tnetPerFlightDay\treserve")
    for seed: UInt64 in [1, 31, 999] {
        let (start, _) = try launchCareer(origin: .dockworker, seed: seed)
        guard start.state.player.currentStation == mars,
              let target = start.catalog.hulls[ShipHullID(rawValue: "hull.mule")] else { throw ProbeError.missingContent }
        let goal = PurchaseGoal(hull: target, reserve: 3_500, track: .freight)
        let cutoff = start.state.currentTime.addingDays(540)
        for branch in branches {
            var game = start
            if branch != "control" {
                game.catalog = try game.catalog.installingContent(data)
                try game.state.beginCampaigns(catalog: game.catalog)
                guard let run = game.state.campaigns.first, let step = run.active,
                      step.deadline == cutoff else { throw ProbeError.missingContent }
                if branch == "bridge-loan" {
                    try game.send(.declineCampaign(run.id, step: step.id))
                } else if branch == "sold" || branch == "cooperative" {
                    try game.deliverLetter(0)
                    if seed == 31, branch == "sold", let flag = options.firstIndex(of: "--sample") {
                        guard options.indices.contains(flag + 1) else { throw ProbeError.missingContent }
                        var sample = game
                        try sample.send(.setPaused(true))
                        let save = SaveEnvelope(savedAtUnixSeconds: 0, state: sample.state, catalog: sample.catalog)
                        let bytes = try JSONEncoder().encode(save)
                        let decoded = try JSONDecoder().decode(SaveEnvelope.self, from: bytes)
                        guard decoded == save, try decoded.state.restored(in: sample.catalog) == sample.state else {
                            throw ProbeError.inconsistentForecast
                        }
                        try bytes.write(to: URL(fileURLWithPath: options[flag + 1]), options: .withoutOverwriting)
                    }
                    try game.deliverLetter(branch == "sold" ? 1 : 0)
                    if branch == "cooperative" { try game.deliverLetter(0) }
                }
            }
            try game.send(.advanceTime(to: cutoff))
            guard branch == "control" || game.state.campaigns.first?.ending(in: game.catalog) == branch else {
                throw ProbeError.inconsistentForecast
            }
            let ore = try game.state.pricing(at: mars, for: .init(rawValue: "commodity.ore"), catalog: game.catalog)
            let tools = try game.state.pricing(at: mars, for: machinery, catalog: game.catalog)
            var visit = game.state
            visit.player.currentStation = mars
            let work = FreightBoard.posted(for: visit, catalog: game.catalog).offers.count
            let seats = visit.passengerOffers(catalog: game.catalog).flatMap(\.parties).reduce(0) { $0 + $1.seats }
            var trips = 0, net = 0
            var flightSeconds: Int64 = 0
            while try goal.quote(game) == nil {
                try game.maintain(track: .freight, reserve: 1_150)
                try game.earn(toward: goal)
                trips += 1
                guard let receipt = game.state.ledger.latest, trips <= 150 else { throw ProbeError.inconsistentForecast }
                flightSeconds += receipt.journey.arrivesAt.elapsedSeconds - receipt.journey.departedAt.elapsedSeconds
                net += receipt.realizedNet
            }
            guard let purchase = try goal.quote(game), purchase.canPurchase, purchase.balance >= goal.reserve,
                  game.state.ledger.paidTrips >= GameState.firstPurchaseTrips, net > 0,
                  flightSeconds > 0 else { throw ProbeError.inconsistentForecast }
            try game.send(.purchase(purchase))
            _ = try game.state.restored(in: game.catalog)
            let days = Double(flightSeconds) / Double(day)
            let fields = [String(seed), branch, String(ore.listing.stock), String(tools.listing.stock),
                          String(work), String(seats), String(game.state.ledger.paidTrips),
                          String(format: "%.1f", days), String(format: "%.2f", Double(net) / days),
                          String(game.state.player.credits)]
            print(fields.joined(separator: "\t"))
        }
    }
}

private extension Playthrough {
    mutating func deliverLetter(_ index: Int) throws {
        guard let offer = state.campaigns.first?.active?.offers.dropFirst(index).first,
              let plan = FreightDesk(state: state, catalog: catalog, planner: navigation, windows: false)
                .jobs.first(where: { $0.id == offer.id })?.best else { throw ProbeError.missingContent }
        try execute(plan)
        guard state.ledger.latest?.response?.id == offer.id else { throw ProbeError.inconsistentForecast }
    }
}

/// Start each branch with the same working Mule, then buy a medium and
/// trade up to a new Gantry. No gifted credits or hand-picked listings.
func surveyShipyards() throws {
    let launch = try GameContent.lastCaravel()
    print("seed\tmarket\twork\tseats\tfirst\ttoMedium\tprice\tcondition\ttoLarge\tflightDays\tnetPerFlightDay\tservice\ttrade\treserve")
    for seed: UInt64 in [1, 31, 999] {
        let (start, openingCash) = try launchCareer(origin: .dockworker, seed: seed)
        var common = start
        _ = try common.shop("hull.mule", reserve: 1_150, after: 3_500)
        guard common.state.ledger.paidTrips >= GameState.firstPurchaseTrips else { throw ProbeError.inconsistentForecast }
        let first = common.state.ledger.paidTrips
        var control: (Int, Int)?
        for branch in ["new", "used", "reach", "retired", "lease"] {
            var game = common
            if branch != "new" && branch != "used" {
                game.catalog = try game.catalog.installingContent(launch, at: game.state.currentTime)
            }
            let horizon = game.state.currentTime.addingDays(1_080)
            var observer = game
            try observer.send(.advanceTime(to: horizon))
            observer.state.player.currentStation = earth
            let work = FreightBoard.posted(for: observer.state, catalog: observer.catalog).offers.count
            let seats = observer.state.passengerOffers(catalog: observer.catalog).flatMap(\.parties).reduce(0) { $0 + $1.seats }
            if let control {
                guard control == (work, seats) else { throw ProbeError.inconsistentForecast }
            } else { control = (work, seats) }
            let target = branch == "reach" ? "hull.series.meridian.caravel" : "hull.caravel"
            let medium = try game.shop(target, reserve: 3_500, after: 8_000,
                                       used: branch != "new" && branch != "reach", lease: branch == "lease")
            let count = game.state.ledger.paidTrips
            let atSale = game.state.ledger.cash.service
            let large = try game.shop("hull.gantry", reserve: 8_000, after: 12_000)
            guard large.days > 0, large.net > 0,
                  game.state.player.credits == openingCash + game.state.ledger.cash.change else {
                throw ProbeError.inconsistentForecast
            }
            let fields = [String(seed), branch, String(work), String(seats), String(first), String(count - first),
                          String(medium.offer.price), String(medium.offer.ship.condition), String(game.state.ledger.paidTrips - count),
                          String(format: "%.1f", large.days), String(format: "%.2f", Double(large.net) / large.days),
                          String(game.state.ledger.cash.service - atSale), String(large.offer.allowance), String(large.offer.balance)]
            print(fields.joined(separator: "\t"))
        }
    }
}

private extension Playthrough {
    mutating func shop(_ model: String, reserve: Int, after: Int, used: Bool = false,
                       lease: Bool = false) throws -> (offer: ShipPurchase, days: Double, net: Int, fitted: Int) {
        guard let hull = catalog.hulls[ShipHullID(rawValue: model)] else { throw ProbeError.missingContent }
        let goal = PurchaseGoal(hull: hull, reserve: after, track: used ? .used : .freight, leaseOnly: lease)
        var seconds: Int64 = 0
        var net = 0, attempts = 0, fitted = 0
        while try goal.quote(self) == nil {
            try maintain(track: .freight, reserve: reserve)
            if state.player.boardedShip?.installedModules.count == 2 { fitted += 1 }
            let previous = state.ledger.latest?.id
            try earn(toward: goal)
            attempts += 1
            guard let receipt = state.ledger.latest, receipt.id != previous, attempts < 1_000 else {
                throw ProbeError.inconsistentForecast
            }
            seconds += receipt.journey.arrivesAt.elapsedSeconds - receipt.journey.departedAt.elapsedSeconds
            net += receipt.realizedNet
        }
        guard let quote = try goal.quote(self), quote.canPurchase, quote.balance >= after else {
            throw ProbeError.inconsistentForecast
        }
        try send(.purchase(quote))
        _ = try state.restored(in: catalog)
        return (quote, Double(seconds) / Double(day), net, fitted)
    }
}

/// Follow the first two ship purchases from the same registered captain.
/// The distress branch changes both ship availability and repair overhead.
func surveyBuilders() throws {
    let design = try GameContent.northlight(), failure = try GameContent.meridianClosure()
    print("seed\tbranch\twork\tseats\tfirst\tprice\tcash\ttoMedium\tbothSlots\tflightDays\tnetPerFlightDay\tservice\tmedium\treserve")
    for seed: UInt64 in [1, 31, 999] {
        let (start, initialCash) = try launchCareer(origin: .ownName, seed: seed)
        var control: (Int, Int)?
        for branch in ["swift", "vesper", "mule", "used", "wind-down"] {
            var game = start
            if branch == "vesper" {
                game.catalog = try game.catalog.installingContent(design, at: game.state.currentTime)
            }
            let packet = branch == "swift" || branch == "vesper"
            let model = packet ? (branch == "swift" ? "hull.swift" : "hull.design.northlight.vesper") : "hull.mule"
            // Inspect an identical horizon for ordinary work and cabin traffic.
            var observer = game
            if branch == "wind-down" {
                observer.catalog = try observer.catalog.installingContent(failure, at: observer.state.currentTime)
            }
            try observer.send(.advanceTime(to: observer.state.currentTime.addingDays(1_460)))
            observer.state.player.currentStation = earth
            let work = FreightBoard.posted(for: observer.state, catalog: observer.catalog).offers.count
            let seats = observer.state.passengerOffers(catalog: observer.catalog).flatMap(\.parties).reduce(0) { $0 + $1.seats }
            if let control {
                guard control == (work, seats) else { throw ProbeError.inconsistentForecast }
            } else { control = (work, seats) }
            let first = try game.shop(model, reserve: 1_150, after: 3_500)
            let paid = game.state.ledger.paidTrips
            guard paid >= GameState.firstPurchaseTrips else { throw ProbeError.inconsistentForecast }
            if branch == "wind-down" {
                game.catalog = try game.catalog.installingContent(failure, at: game.state.currentTime)
            }
            let spent = game.state.ledger.cash.service
            let mid = try game.shop("hull.caravel", reserve: 3_500, after: 8_000,
                                    used: branch == "used" || branch == "wind-down")
            if branch == "wind-down" {
                guard let end = game.catalog.builderTransitions.first?.closure, end <= game.state.currentTime,
                      let purchased = game.catalog.hulls[mid.offer.ship.hull],
                      purchased.factoryPorts(on: game.state.currentTime).isEmpty else { throw ProbeError.inconsistentForecast }
            }
            let flown = game.state.ledger.paidTrips - paid
            guard flown > 0, mid.days > 0, mid.net > 0, game.state.player.credits == initialCash + game.state.ledger.cash.change
            else { throw ProbeError.inconsistentForecast }
            print([String(seed), branch, String(work), String(seats), String(paid), String(first.offer.price),
                   String(first.offer.balance), String(flown), String(mid.fitted), String(format: "%.1f", mid.days),
                   String(format: "%.2f", Double(mid.net) / mid.days), String(game.state.ledger.cash.service - spent),
                   String(mid.offer.price), String(mid.offer.balance)].joined(separator: "\t"))
        }
    }
}

/// Continue each actual workshop career to the same first dealer purchase.
/// Include the setup voyages, use the same freight strategy and insist on
/// enough working cash after taking delivery of the new ship.
func firstFreighter(in career: Playthrough) throws -> (trips: Int, days: Int, cash: Int) {
    var game = career
    guard let target = game.catalog.hulls[ShipHullID(rawValue: "hull.mule")] else { throw ProbeError.missingContent }
    let goal = PurchaseGoal(hull: target, reserve: 3_500, track: .freight)
    for _ in 0..<150 {
        if let terms = try goal.quote(game), terms.canPurchase {
            try game.send(.purchase(terms))
            try game.state.checkCaptain(catalog: game.catalog)
            guard game.state.player.credits >= goal.reserve, game.state.player.activeShip == terms.ship.id,
                  game.state.ledger.paidTrips >= GameState.firstPurchaseTrips else { throw ProbeError.inconsistentForecast }
            let seconds = game.state.currentTime.elapsedSeconds - GameContent.newCareer.initialState.currentTime.elapsedSeconds
            return (game.state.ledger.paidTrips, Int(seconds / day), game.state.player.credits)
        }
        try game.maintain(track: goal.track, reserve: 1_150)
        try game.earn(toward: goal)
    }
    throw ProbeError.inconsistentForecast
}

/// What one flown load carried. A load can mix signed freight, a cabin
/// party and spot cargo; each part is named, joined with "+".
struct LoadMix: Equatable {
    var freight = false, cabin = false, spot = false

    init(freight: Bool = false, cabin: Bool = false, spot: Bool = false) {
        self.freight = freight
        self.cabin = cabin
        self.spot = spot
    }

    init(_ manifest: FlightManifest) {
        self.init(freight: manifest.contract != nil || manifest.forecastSales.contains { $0.kind == .through },
                  cabin: manifest.passengers != nil,
                  spot: manifest.forecastSales.contains { $0.kind == .spot })
    }

    var name: String {
        let parts = [freight ? "freight" : nil, cabin ? "cabin" : nil, spot ? "spot" : nil].compactMap { $0 }
        return parts.isEmpty ? "empty" : parts.joined(separator: "+")
    }

    var isMixed: Bool { [freight, cabin, spot].filter { $0 }.count > 1 }
}

/// A recommended trip as the survey prints it.
struct RecommendationTrip: Equatable {
    let trip: Int
    let corridor: String
    let mix: LoadMix
    let forecast: Int
    let realized: Int
    let days: Double
    let cash: Int
}

/// Why a career ended before its last trip: with `--immediate`, the desk
/// has work at this dock but all of it waits for a window. A desk with no
/// work at all, or an empty list without `--immediate`, throws instead.
struct RecommendationStop: Equatable {
    let trip: Int
    let port: StationID
    let reason: String
}

struct RecommendationRun: Equatable {
    var trips: [RecommendationTrip] = []
    var stop: RecommendationStop?
}

/// A survey fault, as opposed to a dock with nothing to fly.
struct SurveyFailure: Error, CustomStringConvertible {
    let description: String
}

/// Fly the desk's first recommendation from each dock. With `immediate`,
/// only loads that leave now qualify: no waiting for a window, no invented
/// departure. A dock with no such load ends that career with its reason.
func recommendationRun(origin: CaptainOrigin, seed: UInt64, priority: TradePriority, immediate: Bool,
                       demand: FreightDemandRules?? = SurveyDemand.override,
                       trips: ClosedRange<Int> = 2...25) throws -> RecommendationRun {
    var (game, _) = try launchCareer(origin: origin, seed: seed, demand: demand)
    var run = RecommendationRun()
    let career = "\(origin.rawValue) seed \(seed)"
    for trip in trips {
        try game.maintain(track: .freight, reserve: 1_150)
        guard let port = game.state.player.currentStation, let ship = game.state.player.boardedShip,
              game.state.activeJourney == nil else {
            throw SurveyFailure(description: "\(career) trip \(trip): the captain is not docked aboard a ship")
        }
        // The Ledger's Next loads for the hold as it is: every job, cabin,
        // job-and-party and spot departure, ranked on whole outcomes. A plan
        // sells only what it names; nothing is sold here first.
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: navigation)
        let advice = desk.onward(using: desk.jobs, mixed: true)
        guard let plan = advice.shortlist(priority, immediate: immediate).first?.plan else {
            let fuel = "tank \(ship.fuel)/\(ship.fuelCapacity), \(game.state.player.credits) cr"
            // Work this ranking would take if waiting were allowed. All of it
            // waits, since none qualified to leave now.
            let waiting = advice.ranked(priority).map(\.plan)
            guard immediate, let next = waiting.min(by: {
                ($0.waitSeconds, $0.destination.rawValue) < ($1.waitSeconds, $1.destination.rawValue)
            }), next.waitSeconds > 0 else {
                throw SurveyFailure(description: "\(career) trip \(trip): the desk recommends nothing at \(port.rawValue) " +
                                    "for \(priority.rawValue); \(fuel)")
            }
            let ports = Set(waiting.map(\.destination.rawValue)).sorted().joined(separator: ", ")
            let best = waiting.map(\.forecast.net).max() ?? 0
            let reason = "no load leaves now; \(waiting.count) loads to \(ports) wait for a window, the first in " +
                String(format: "%.1f", Double(next.waitSeconds) / Double(day)) + " days, best net \(best) cr; \(fuel)"
            run.stop = RecommendationStop(trip: trip, port: port, reason: reason)
            break
        }
        let start = game.state.currentTime
        let corridor = [port.rawValue, plan.destination.rawValue].sorted().joined(separator: "/")
        try game.execute(plan)
        guard game.state.activeJourney == nil, game.state.player.currentStation == plan.destination else {
            throw SurveyFailure(description: "\(career) trip \(trip): the ship did not arrive at \(plan.destination.rawValue)")
        }
        guard let receipt = game.state.ledger.latest, receipt.journey.origin == port,
              receipt.journey.destination == plan.destination, receipt.journey.departedAt >= start else {
            throw SurveyFailure(description: "\(career) trip \(trip): no receipt for the flight to \(plan.destination.rawValue)")
        }
        run.trips.append(RecommendationTrip(
            trip: trip, corridor: corridor, mix: LoadMix(receipt.manifest), forecast: plan.forecast.net,
            realized: receipt.realizedNet, days: Double(game.state.currentTime.elapsedSeconds - start.elapsedSeconds) / Double(day),
            cash: game.state.player.credits))
    }
    return run
}

/// Follow the first card, including forecast misses. Count two directions
/// together to catch a desk that sends every origin down one corridor.
func surveyRecommendations(_ arguments: ReportArguments) throws {
    let immediate = arguments.has("--immediate")
    guard let priority = TradePriority(rawValue: arguments.values["--priority"] ?? TradePriority.balanced.rawValue) else {
        throw SurveyFailure(description: "--priority: unknown value")
    }
    var lanes: [String: Int] = [:], mixes: [String: Int] = [:]
    var net = 0, days = 0.0, losses = 0, careers = 0, mixed = 0
    var stops: [String] = []
    print("Origin\tSeed\tTrip\tCorridor\tMode\tForecast\tRealized\tDays\tCash")
    for seed: UInt64 in [1, 31, 812, 998] {
        for origin in CaptainOrigin.allCases {
            let run = try recommendationRun(origin: origin, seed: seed, priority: priority, immediate: immediate)
            careers += 1
            for row in run.trips {
                days += row.days
                net += row.realized
                if row.realized <= 0 { losses += 1 }
                lanes[row.corridor, default: 0] += 1
                mixes[row.mix.name, default: 0] += 1
                if row.mix.isMixed { mixed += 1 }
                print([origin.rawValue, String(seed), String(row.trip), row.corridor, row.mix.name, String(row.forecast),
                       String(row.realized), String(row.days), String(row.cash)].joined(separator: "\t"))
            }
            if let stop = run.stop {
                stops.append("\(origin.rawValue) seed \(seed) at \(stop.port.rawValue) before trip \(stop.trip), " +
                             "after \(run.trips.count) recommended trips: \(stop.reason)")
            }
        }
    }
    let total = lanes.values.reduce(0, +)
    print("Careers \(careers) · completed \(careers - stops.count) · stopped early \(stops.count) · trips \(total)")
    for stop in stops { print("Stopped: " + stop) }
    guard total > 0 else {
        print("No recommended trips flown")
        return
    }
    let leader = lanes.max { ($0.value, $1.key) < ($1.value, $0.key) }
    if let leader {
        print("Top corridor \(leader.key) · \(leader.value)/\(total) trips across \(lanes.count) corridors")
    }
    print("Loads " + mixes.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " · ") +
          " · Mixed \(mixed) · Nonpositive \(losses)")
    print("Realized \(net) cr · \(net / total) cr/trip · " + (days > 0 ? String(format: "%.2f", Double(net) / days) : "-") + " cr/day")
}

/// Authorize the same run a player can sign and let the normal offline
/// reconciler settle it. No synthetic cargo, refunds, or automatic rescues.
func surveyStanding() throws {
    struct Clock: UnixWallClock { func nowUnixSeconds() -> Int64 { 14 * 86_400 } }
    print("Origin\tWork\tPriority\tLegs\tNet\tService\tWallet change\tWaits\tDays\tOutcome\tWhy it stopped")
    for origin in CaptainOrigin.allCases {
        let (career, _) = try launchCareer(origin: origin, seed: 31)
        guard let port = career.state.player.currentStation, let ship = career.state.player.boardedShip else {
            throw ProbeError.missingContent
        }
        for work in StandingOrders.Work.allCases {
            if work == .passengers && (career.catalog.hulls[ship.hull]?.passengerSeats ?? 0) < 1 { continue }
            for priority in [TradePriority.balanced, .daily, .perTrip] {
                var game = career
                let line = StandingOrders(home: port, work: work, priority: priority, pace: .longRun, trips: 50,
                                          maximumSpend: 6_000, cashReserve: 200, fuelReserve: 2,
                                          minimumNet: 20, waitDays: 30, service: true)
                try game.send(.schedule(.standing(line), ship: game.ship))
                let snapshot = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
                let summary = try OfflineReconciler(clock: Clock()).reconcile(snapshot, catalog: game.catalog,
                                                                             commandHandler: game.handler)
                let result = summary.state
                guard let report = result.orders.standing,
                      report.cashChange == result.player.credits - career.state.player.credits,
                      result.player.credits >= line.cashReserve, report.arrived <= line.trips,
                      (result.orders.active == nil) == (report.end != nil) else { throw ProbeError.inconsistentForecast }
                try result.checkOrders(catalog: game.catalog)
                let days = (result.currentTime.elapsedSeconds - career.state.currentTime.elapsedSeconds) / day
                let outcome = report.end?.kind.rawValue ?? "active"
                print([origin.rawValue, work.rawValue, priority.rawValue, String(report.arrived), String(report.net),
                       String(report.serviceCost), String(report.cashChange), String(report.waits), String(days),
                       outcome, report.end.flatMap { end in
                           end.kind == .stopped ? "\(result.player.currentStation?.rawValue ?? "in flight"): \(end.message)" : nil
                       } ?? "-"].joined(separator: "\t"))
            }
        }
    }
}

func surveySupply() throws {
    let game = Playthrough()
    print("Day\tStation\tCommodity\tStock\tBuy\tSell\tProduced\tUsed\tNet flow\tCarrier horizon")
    for days in [0, 180, 365, 1_825, 5_000] {
        var sample = game
        if days != 0 { try sample.send(.advanceTime(to: game.state.currentTime.addingDays(days))) }
        for port in sample.catalog.stations.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            for item in sample.catalog.commodities.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                let book = try sample.state.pricing(at: port, for: item, catalog: sample.catalog)
                let row = [String(days), port.rawValue, item.rawValue, String(book.listing.stock),
                           book.ask.map(String.init) ?? "-", book.bid.map(String.init) ?? "-",
                           String(book.rule.productionMilliPerDay), String(book.rule.consumptionMilliPerDay),
                           String(book.pressureMilliPerDay), String(book.rule.freightDays ?? 365)]
                print(row.joined(separator: "\t"))
            }
        }
    }
}
