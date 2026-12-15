import Foundation
import GameContent
import GameCore
import OrbitalMechanics

/// Comparable careers start with an issued ship and the same world seed.
/// All trips, workshop visits and local trades go through the command handler.
enum CareerTrack: String, CaseIterable {
    case freight, single, stock, used, courier
}

private let navigation = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private extension ShipHullDefinition {
    /// Prefer the largest frame for cargo builders, otherwise use the
    /// strongest available fuel saving. Respect the model's allowed parts.
    var surveySystem: ShipSystem? {
        systems.max { ($0.spec.hold, $0.spec.saving) < ($1.spec.hold, $1.spec.saving) }
    }
}

private struct PurchaseGoal {
    let hull: ShipHullDefinition
    let reserve: Int
    let track: CareerTrack

    func price(in game: Playthrough, at port: StationID) -> Int? {
        if track == .used {
            return game.state.usedShips(at: port, catalog: game.catalog).first { $0.ship.hull == hull.id }?.price
        }
        return game.state.purchasePrice(for: hull)
    }

    func canTrade(_ game: Playthrough, at port: StationID) -> Bool {
        guard game.state.shipyardTripsRemaining == 0, hull.dealers.contains(port),
              let price = price(in: game, at: port), let ship = game.state.player.boardedShip,
              let old = game.catalog.hulls[ship.hull] else { return false }
        return game.state.player.credits + old.tradeValue(at: ship.condition) >= price + reserve
    }

    func quote(_ game: Playthrough) throws -> ShipPurchase? {
        guard let port = game.state.player.currentStation, canTrade(game, at: port),
              game.state.player.boardedShip?.lots.isEmpty == true else { return nil }
        if track == .used {
            guard let item = game.state.usedShips(at: port, catalog: game.catalog).first(where: { $0.ship.hull == hull.id }) else {
                throw ProbeError.missingContent
            }
            return try game.state.purchaseQuote(listing: item.id, trading: game.ship, catalog: game.catalog)
        }
        return try game.state.purchaseQuote(for: hull.id, trading: game.ship, catalog: game.catalog)
    }
}

private extension Playthrough {
    /// Equip incrementally. A full factory tank can block a rack until
    /// after departure. The first dealer may also lack a builder's parts.
    mutating func maintain(track: CareerTrack, reserve: Int) throws {
        guard let active = state.player.boardedShip, let model = catalog.hulls[active.hull] else {
            throw ProbeError.missingContent
        }
        if active.condition <= 55, let quote = try? state.serviceQuote(for: ship, catalog: catalog), quote.balance >= reserve {
            try send(.service(quote))
        }
        guard track != .stock, state.ledger.completedJobs >= UtilityFitting.requiredJobs else { return }
        if track != .single, active.fitting == nil, let cost = try? state.refitCost(.freightRack, ship: ship, catalog: catalog),
           state.player.credits >= cost + reserve {
            try send(.refit(.freightRack, ship: ship))
        }
        if active.system == nil, let part = model.surveySystem,
           let terms = try? state.systemQuote(part, for: ship, catalog: catalog),
           terms.balance >= reserve {
            try send(.install(terms))
        }
    }

    mutating func earn(toward goal: PurchaseGoal) throws {
        let desk = FreightDesk(state: state, catalog: catalog, planner: navigation)
        if goal.hull.dealers.contains(where: { goal.canTrade(self, at: $0) }) {
            let direct = desk.singleLoads().filter { goal.hull.dealers.contains($0.destination) && $0.waitSeconds == 0 }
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

func surveyCareer(_ track: CareerTrack, origin: CaptainOrigin, seed: UInt64) throws {
    var game = Playthrough(GameContent.newCareer)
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
    var previous = 0, lastTime = GameContent.newCareer.initialState.currentTime, reserve = 1_150
    let targets = [(track == .courier ? "swift" : "mule", 3_500), ("caravel", 8_000), ("gantry", 12_000), ("massif", 20_000)]
    for (name, nextReserve) in targets {
        guard let target = game.catalog.hulls[ShipHullID(rawValue: "hull." + name)] else { throw ProbeError.missingContent }
        let goal = PurchaseGoal(hull: target, reserve: nextReserve, track: track)
        var attempts = 0, fitted = 0
        while try goal.quote(game) == nil {
            try game.maintain(track: track, reserve: reserve)
            if game.state.player.boardedShip?.installedModules.count == 2 { fitted += 1 }
            try game.earn(toward: goal)
            attempts += 1
            guard attempts < 1_000 else { throw ProbeError.inconsistentForecast }
        }
        guard let terms = try goal.quote(game), terms.canPurchase, terms.balance >= nextReserve,
              let source = game.state.player.boardedShip.flatMap({ game.catalog.hulls[$0.hull] }) else {
            throw ProbeError.inconsistentForecast
        }
        try game.send(.purchase(terms))
        let trips = game.state.ledger.paidTrips
        let days = (game.state.currentTime.elapsedSeconds - lastTime.elapsedSeconds) / day
        try game.state.checkCaptain(catalog: game.catalog)
        guard trips >= GameState.firstPurchaseTrips, game.state.player.credits == start + game.state.ledger.cash.change,
              game.state.player.activeShip == terms.ship.id else { throw ProbeError.inconsistentForecast }
        print([track.rawValue, origin.rawValue, String(seed), source.displayName, target.displayName, String(trips - previous),
               String(trips), String(fitted), String(days), String(terms.price), String(terms.allowance), String(terms.balance)].joined(separator: "\t"))
        lastTime = game.state.currentTime
        previous = trips
        reserve = nextReserve
        if track == .courier && target.tier == .medium { break }
    }
}

func surveyProgression() throws {
    print("Career\tOrigin\tSeed\tFrom\tTo\tPaid trips\tTotal\tBoth slots\tDays\tPrice\tTrade-in\tCash left")
    if let index = CommandLine.arguments.firstIndex(of: "--worlds") {
        guard CommandLine.arguments.indices.contains(index + 1),
              let count = UInt64(CommandLine.arguments[index + 1]), count > 0 else {
            throw ProbeError.missingContent
        }
        for seed in 1...count {
            for origin in CaptainOrigin.allCases {
                for track in CareerTrack.allCases {
                    try surveyCareer(track, origin: origin, seed: seed)
                }
            }
        }
    } else {
        for track in CareerTrack.allCases {
            try surveyCareer(track, origin: .dockworker, seed: 31)
        }
    }
}


/// Keep the ship and ports in play for 100 legs. A successful first load
/// alone says little about finding a paying return or exhausting a market.
func surveyEarnings() throws {
    func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    func number(_ value: Double) -> String { String(format: "%.1f", value) }
    print("100 legs per start · 9 seeds · 20,000 cr for operating expenses")
    print("Hull\tEquipment\tNet per trip\tDays per trip\tNet per day\tNonpositive legs / 900")
    for model in GameContent.coreLoop.catalog.hullsByPrice {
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
