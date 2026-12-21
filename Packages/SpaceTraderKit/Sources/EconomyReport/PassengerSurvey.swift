import Foundation
import GameContent
import GameCore
import OrbitalMechanics

private let passengerPlanner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private struct PassengerSample {
    var departures = 0, waits = 0, full = 0, seats = 0, net = 0, positive = 0
    var missed = 0, returns = 0, profitablePairs = 0, emptyGates = 0, pauses = 0, repairs = 0
    var seconds: Int64 = 0

    mutating func add(_ plan: LoadPlan, capacity: Int) throws {
        guard let cabin = plan.cabin, let flight = plan.forecast.manifest.passengers,
              (1...capacity).contains(cabin.seats), plan.forecast.manifest.passengerCount == cabin.seats,
              plan.forecast.net == flight.payout - plan.forecast.manifest.fuelValue else {
            throw ProbeError.inconsistentForecast
        }
        departures += 1
        if plan.waitSeconds > 0 { waits += 1 }
        if cabin.seats == capacity { full += 1 }
        if plan.forecast.net > 0 { positive += 1 }
        seats += cabin.seats
        net += plan.forecast.net
        seconds += plan.forecast.elapsedSeconds
    }

    func report(_ label: String, capacity: Int) {
        let count = Double(max(1, departures))
        let days = Double(max(1, seconds)) / Double(day)
        let values = [Double(seats) / (count * Double(capacity)) * 100, Double(net) / count, days / count, Double(net) / days]
        let trips = [label, "\(positive)/\(departures)", "\(waits)", "\(full)"]
        let extra = ["\(missed)", "\(returns)", "\(profitablePairs)", "\(emptyGates)", "\(pauses)", "\(repairs)"]
        print((trips + values.map { String(format: "%.1f", $0) } + extra).joined(separator: "\t"))
    }
}

extension Playthrough {
    mutating func board(_ model: ShipHullDefinition, at port: StationID, seed: UInt64, fitted: Bool = false) {
        state.worldSeed = seed
        state.player.currentStation = port
        state.player.credits = 20_000
        var stock = model.stockShip(id: ship, serial: 1)
        if fitted {
            stock = stock.configured(system: .rime).configured(with: .freightRack)
            stock.fuel = stock.fuelCapacity
        }
        state.player.ownedShips[ship] = stock
        state.board = .posted(for: state, catalog: catalog)
    }
}

extension Playthrough {
    /// Fly the approved choice through the normal pump, clock and settlement,
    /// including the shift wait and automatic order pause when appropriate.
    mutating func carry(_ plan: LoadPlan) throws {
        let old = state.ledger.paidTrips
        let balance = state.player.credits
        let flight = plan.forecast.quote
        // Only parties: a plan with a job or a sale is another choice.
        guard let booking = plan.cabin, plan.offer == nil, plan.spareCargo == .keep else { throw ProbeError.inconsistentForecast }
        if plan.waitSeconds > 0 {
            try send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship))
        } else {
            try send(.carryPassengers(booking, burn: flight.burnProfile, maximumFuelCost: plan.forecast.topUpCost, ship: ship))
        }
        try send(.advanceTime(to: .init(elapsedSeconds: flight.arrivalElapsedSeconds)))
        guard let receipt = state.ledger.latest, receipt.manifest == plan.forecast.manifest,
              receipt.realizedNet == plan.forecast.net, state.ledger.paidTrips == old + 1,
              receipt.passengerFare == state.player.credits - balance + plan.forecast.topUpCost,
              state.player.currentStation == plan.destination else { throw ProbeError.inconsistentForecast }
        if state.isPaused { try send(.setPaused(false)) }
    }
}

func surveyPassengers() throws {
    let catalog = GameContent.coreLoop.catalog
    guard let network = catalog.passengerNetwork else { throw ProbeError.missingContent }
    print("Passenger flights · active income after fuel · game days include boarding waits")
    print("24 starting dates per direction. Pairs fly straight back on the arrival roster, including next-shift options.")
    print("Continuous rows fly 9 × 100 legs from the dealer. Idle shifts count in elapsed time. Service spend is shown separately.")
    print("Ship\tRun\tProfitable\tWaited\tFull\tSeat %\tNet/trip\tDays/trip\tNet/day\tNo flight\tReturns\tProfitable pairs\tEmpty return gates\tIdle shifts\tRepairs")
    for model in catalog.hullsByPrice where model.passengerSeats > 1 {
        let capacity = model.passengerSeats
        guard let dealer = model.dealers.first else { throw ProbeError.missingContent }
        // Price one direction at a time and fly actual departures from
        // every named origin. No unpublished news in these controlled runs.
        for route in network.routes where !model.localServiceOnly || route.service == .local {
            var stats = PassengerSample()
            for number in 0..<24 {
                var test = Playthrough()
                test.catalog.stories = []
                test.board(model, at: route.origin, seed: UInt64(number))
                try test.send(.advanceTime(to: test.state.currentTime.addingDays(151 * number)))
                let desk = PassengerDesk(state: test.state, catalog: test.catalog, planner: passengerPlanner)
                guard let line = desk.departures.first(where: { $0.id == route.destination }),
                      let plan = line.best, plan.affordable else {
                    stats.missed += 1
                    continue
                }
                try stats.add(plan, capacity: capacity)
                try test.carry(plan)
                let after = PassengerDesk(state: test.state, catalog: test.catalog, planner: passengerPlanner)
                let inbound = after.departures.first { $0.id == route.origin }
                if inbound?.offer.parties.contains(where: { $0.canBoard(at: test.state.currentTime) }) != true {
                    stats.emptyGates += 1
                }
                if let back = inbound?.best, back.affordable {
                    try test.carry(back)
                    stats.returns += 1
                    if back.forecast.net + plan.forecast.net > 0 { stats.profitablePairs += 1 }
                    guard test.state.player.currentStation == route.origin, test.state.ledger.paidTrips == 2 else {
                        throw ProbeError.inconsistentForecast
                    }
                }
            }
            let name = [route.origin, route.destination].map { id in
                catalog.stations[id]?.displayName.components(separatedBy: " ").first ?? id.rawValue
            }.joined(separator: " → ")
            stats.report(model.displayName + "\t" + name, capacity: capacity)
            guard stats.positive >= 12, stats.profitablePairs >= 12 else {
                throw ProbeError.networkThreshold(route.origin)
            }
        }
        for fitted in [false, true] {
            var stats = PassengerSample()
            for seed in 1...9 {
                var test = Playthrough()
                test.board(model, at: dealer, seed: UInt64(seed), fitted: fitted)
                var flown = 0, pauses = 0
                while flown < 100 {
                    if let ship = test.state.player.boardedShip, ship.condition <= 55 {
                        let cash = test.state.player.credits
                        try test.send(.service(test.state.serviceQuote(for: ship.id, catalog: test.catalog)))
                        stats.repairs += cash - test.state.player.credits
                    }
                    let desk = PassengerDesk(state: test.state, catalog: test.catalog, planner: passengerPlanner)
                    // Fly a thin return, even at a loss, before considering
                    // a stand-down. Count any shift with no feasible flight.
                    guard let plan = desk.departures.compactMap(\.best).first(where: { $0.affordable }) else {
                        pauses += 1
                        stats.pauses += 1
                        guard pauses < 40 else { throw ProbeError.networkThreshold(test.state.player.currentStation ?? dealer) }
                        let wait = PassengerOffer.shiftDays
                        try test.send(.advanceTime(to: test.state.currentTime.addingDays(wait)))
                        stats.seconds += Int64(wait) * day
                        continue
                    }
                    try test.carry(plan)
                    try stats.add(plan, capacity: capacity)
                    flown += 1
                }
                guard test.state.player.credits > 20_000, test.state.ledger.paidTrips == 100 else {
                    throw ProbeError.inconsistentForecast
                }
            }
            stats.report(model.displayName + (fitted ? "\tRime + rack" : "\tStock"), capacity: capacity)
        }
    }
    try comparePassengerCircuits(catalog)
    try surveyPassengerCareer()
}

/// Compare the same two endpoints in each direction, on identical starting
/// dates. Fly the return using the actual remaining tank and working cash.
private func comparePassengerCircuits(_ catalog: GameCatalog) throws {
    let venus = StationID(rawValue: "station.venus-aerostat-exchange")
    let earth = StationID(rawValue: "station.earth-luna-gateway")
    let ceres = StationID(rawValue: "station.ceres-mining-one")
    let callisto = StationID(rawValue: "station.callisto-freeport")
    print("Matched routes · 24 stock starts · 20,000 cr · net after fuel, including waits")
    print("Circuit\tShip\tRound trips\tProfitable\tFull legs\tNet/leg\tDays/leg\tNet/day\tDepartures/365d")
    for (origin, other, names) in [(venus, earth, ["tern", "swift"]), (callisto, ceres, ["manta", "caravel"])] {
        let label = [origin, other].compactMap { catalog.stations[$0]?.displayName.components(separatedBy: " ").first }.joined(separator: " ↔ ")
        for name in names {
            guard let model = catalog.hulls[.init(rawValue: "hull." + name)] else { throw ProbeError.missingContent }
            var pairs = 0, wins = 0, full = 0, net = 0
            var elapsed: Int64 = 0
            for number in 0..<24 {
                var test = Playthrough()
                test.catalog.stories = []
                test.board(model, at: origin, seed: UInt64(number))
                try test.send(.advanceTime(to: test.state.currentTime.addingDays(151 * number)))
                let start = test.state.currentTime
                var profit = 0, packed = 0, legs = 0
                for port in [other, origin] {
                    guard let plan = try test.circuitLeg(to: port, model: model) else { break }
                    if let cabin = plan.cabin {
                        if cabin.seats == model.passengerSeats { packed += 1 }
                        try test.carry(plan)
                    } else {
                        if plan.volume(in: catalog) == model.hold { packed += 1 }
                        try test.execute(plan)
                    }
                    guard let actual = test.state.ledger.latest else { throw ProbeError.inconsistentForecast }
                    profit += actual.realizedNet
                    legs += 1
                }
                guard legs == 2 else { continue }
                pairs += 1
                if profit > 0 { wins += 1 }
                elapsed += test.state.currentTime.elapsedSeconds - start.elapsedSeconds
                full += packed
                net += profit
            }
            guard pairs > 0, elapsed > 0 else { throw ProbeError.networkThreshold(origin) }
            let days = Double(elapsed) / Double(day), legs = Double(pairs * 2)
            let values = [Double(net) / legs, days / legs, Double(net) / days, 365 * legs / days]
            print(([label, model.displayName, "\(pairs)/24", "\(wins)", "\(full)/\(pairs * 2)"] +
                values.map { String(format: "%.1f", $0) }).joined(separator: "\t"))
        }
    }
}

private extension Playthrough {
    func circuitLeg(to port: StationID, model: ShipHullDefinition) throws -> LoadPlan? {
        if model.passengerSeats > 1 {
            let desk = PassengerDesk(state: state, catalog: catalog, planner: passengerPlanner)
            return desk.departures.first { $0.id == port }?.best
        }
        let desk = FreightDesk(state: state, catalog: catalog, planner: passengerPlanner)
        let direct = desk.singleLoads().filter { $0.destination == port && $0.forecast.unsold == 0 }
        let options = try direct + mixedLoads(basedOn: direct).filter { $0.forecast.unsold == 0 }
        // Use the fastest-paying full hold on the freighter. The Swift can
        // also choose priority mail and charter work with spare hold space.
        let loads = options.filter { model.passengerSeats > 0 || $0.volume(in: catalog) == model.hold }
        return loads.max { $0.forecast.ratePerDay < $1.forecast.ratePerDay }
    }
}

private extension LoadPlan {
    func volume(in catalog: GameCatalog) -> Int {
        purchases.reduce(0) { $0 + $1.quantity * (catalog.commodities[$1.commodity]?.cargoUnitsPerItem ?? 0) }
    }
}
