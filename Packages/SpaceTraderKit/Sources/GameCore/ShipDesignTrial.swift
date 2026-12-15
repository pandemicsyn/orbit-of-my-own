import Foundation
import OrbitalMechanics

/// Compare each build from the same docks, dates and capital. Unlike the
/// paired series test, different holds and cabins may choose different work.
public struct ShipDesignTrial: Encodable, Sendable {
    public struct Departure: Encodable, Sendable {
        public let day: Int
        public let origin: String
        public let fullLoadPorts: [String]
        public let destination: String?
        public let seconds, fuel: Int?
        public let run: ScenarioReport.Run?
    }

    public struct Build: Encodable, Sendable {
        public let fit: ShipPlanFit
        public let hold, tank, fittingCost: Int
        public var departures: [Departure] = []
        public var profitableReturns: Int = 0
        public var meanNet: Int?
        public var tripsToFundFit: Int?
    }

    public let hull, classHull: String
    public let listPrice, classPrice: Int
    public let reference: Build
    public let builds: [Build]

    public var stock: Build { builds[0] }
}

extension GameCatalog {
    /// Only the initial approval needs a bench test. A later shortage must
    /// never invalidate a ship in an existing career. Start with ordinary
    /// warehouse targets, no private history, and a year of orbital samples.
    func certifyDesign(_ filing: ShipIntroduction) throws {
        guard let model = hulls[filing.hull], let home = model.dealers.first else {
            throw ContentError("shipDesign", "Missing design or dealer.")
        }
        let stock = model.stockShip(id: .init(rawValue: "trial.certification"), serial: 1)
        let markets = stations.mapValues { station in
            MarketState(station: station.id, listings: station.marketRules.mapValues { MarketListing(stock: $0.targetStock) },
                        lastUpdatedAt: filing.launch)
        }
        let test = GameState(currentTime: filing.launch, player: PlayerState(
            credits: 20_000, ownedShips: [stock.id: stock], activeShip: stock.id, currentStation: home
        ), markets: markets, activeJourney: nil)
        let result = try test.testDesign(filing, catalog: self, observeDays: 365, qualifying: true)
        guard result.stock.profitableReturns > 0 else {
            throw ContentError("shipDesign", "No profitable factory flight with return funding. Recheck the class, fuel and dealers.")
        }
        for port in model.dealers where !result.stock.departures.contains(where: {
            $0.origin == port.rawValue && !$0.fullLoadPorts.isEmpty
        }) {
            throw ContentError("shipDesign.dealers", "No full-load route from \(port.rawValue) in the factory trial.")
        }
        guard result.builds.allSatisfy({ $0.departures.contains { !$0.fullLoadPorts.isEmpty } }) else {
            throw ContentError("shipDesign.drawing.slots", "A fitted build has no full-load departure in the factory trial.")
        }
    }
}

extension GameState {
    func rehearseDesign(_ filing: ShipIntroduction, headline: String, catalog: GameCatalog,
                        observeDays: Int) throws -> ScenarioReport {
        let test = try testDesign(filing, catalog: catalog, observeDays: observeDays)
        var warnings: [String] = []
        if let model = catalog.hulls[filing.hull], test.stock.departures.count < 3 * model.dealers.count {
            warnings.append("A franchise ends during this trial. Samples use only dealers still taking orders.")
        }
        if test.stock.profitableReturns == 0 {
            warnings.append("No profitable stock flight with return funding in the current market.")
        }
        if test.builds.dropFirst().contains(where: { $0.profitableReturns == 0 }) {
            warnings.append("One or more refits had no profitable return in this sample.")
        }
        if test.stock.departures.contains(where: { $0.fullLoadPorts.isEmpty }) {
            warnings.append("Some departures require a smaller load or a better alignment.")
        }
        return ScenarioReport(headline: headline, markets: [], responseBudget: 20_000, responses: [],
                              qualifiedRoute: nil, alternateRoute: nil, standingBudget: 20_000,
                              qualifiedExample: nil, alternateExample: nil, viable: test.stock.profitableReturns > 0,
                              warnings: warnings, shipDesign: test)
    }

    /// Qualification needs one proof for each limit. Leave the complete
    /// set of paired observations to the agent's explicit rehearsal.
    fileprivate func testDesign(_ filing: ShipIntroduction, catalog: GameCatalog, observeDays: Int,
                                qualifying: Bool = false) throws -> ShipDesignTrial {
        guard let model = catalog.hulls[filing.hull], let reference = catalog.hulls[filing.classHull],
              let item = model.bay?.commodity ?? catalog.commodities.values.filter({ $0.cargoUnitsPerItem == 1 })
                .map(\.id).min(by: { $0.rawValue < $1.rawValue }) else {
            throw ContentError("shipDesign", "Missing class or cargo for the trial.")
        }
        let profiles = ([nil] + model.systems.map(Optional.some)).flatMap { system in
            ([nil] + UtilityFitting.allCases.map(Optional.some)).map { ShipPlanFit(system: system, utility: $0) }
        }
        let id = ShipID(rawValue: "trial.design")
        let models = [reference] + Array(repeating: model, count: profiles.count)
        let vessels = zip(models, [.stock] + profiles).map { type, fit in
            var ship = fit.applying(to: type.stockShip(id: id, serial: 1))
            ship.fuel = ship.fuelCapacity
            return ship
        }
        var builds = try zip(models, vessels).map { type, ship in
            guard ship.validEquipment(in: catalog) else { throw ContentError("shipDesign", "Invalid fitted dimensions.") }
            let price = (ship.system.map { $0.spec.price + type.tier.systemRigging } ?? 0) +
                (ship.fitting == nil ? 0 : UtilityFitting.price + type.tier.utilityRigging)
            return ShipDesignTrial.Build(fit: ShipPlanFit(ship), hold: ship.cargoCapacity, tank: ship.fuelCapacity,
                                         fittingCost: price)
        }
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        let destinations = catalog.stations.keys.sorted { $0.rawValue < $1.rawValue }
        var sample = self
        for offset in [0, observeDays / 2, observeDays] {
            let instant = max(currentTime, filing.launch).addingDays(offset)
            _ = try sample.advanceTravel(to: instant, catalog: catalog)
            for port in model.factoryPorts(on: instant) {
                for index in vessels.indices {
                    try Task.checkCancellation()
                    let stock = index == 1
                    if qualifying {
                        if index == 0 { continue }
                        let prior = builds[index].departures
                        if stock {
                            if prior.contains(where: { $0.origin == port.rawValue && !$0.fullLoadPorts.isEmpty }),
                               prior.contains(where: { ($0.run?.net ?? 0) > 0 && $0.run?.canReturn == true }) { continue }
                        } else if prior.contains(where: { !$0.fullLoadPorts.isEmpty }) { continue }
                    }
                    let ship = vessels[index], type = models[index]
                    var demo = GameState(currentTime: instant, player: PlayerState(
                        credits: 20_000, ownedShips: [id: ship], activeShip: id, currentStation: port
                    ), markets: sample.markets, activeJourney: nil)
                    demo.world = sample.world
                    demo.worldSeed = sample.worldSeed
                    demo.board = .posted(for: demo, catalog: catalog)
                    let reachable = destinations.filter { target in
                        target != port && demo.loadTrial(ship, at: port, to: target, loading: item, burn: .economy,
                            catalog: catalog, planner: planner, searchForWindow: false)?.full.withinTank == true
                    }
                    var best: (LegProjection, ScenarioReport.Run)?
                    let plans = qualifying && !stock ? [] :
                        FreightDesk(state: demo, catalog: catalog, planner: planner, windows: false, profiles: type.burns).recommendations
                    for plan in plans where plan.affordable {
                        guard let trip = try? planner.project(ScheduledLeg(plan: plan), from: demo, catalog: catalog),
                              let run = trip.benchmark(type, planner: planner, catalog: catalog) else { continue }
                        if let prior = best?.1 {
                            let funded = run.canReturn && run.net > 0, old = prior.canReturn && prior.net > 0
                            if funded == old ? run.perFlightDay <= prior.perFlightDay : !funded { continue }
                        }
                        best = (trip, run)
                        if qualifying, run.net > 0, run.canReturn { break }
                    }
                    builds[index].departures.append(.init(
                        day: Int(instant.elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds), origin: port.rawValue,
                        fullLoadPorts: reachable.map(\.rawValue), destination: best?.0.flight.destination.rawValue,
                        seconds: best.map { Int($0.0.duration) }, fuel: best?.0.flight.fuelCommitted, run: best?.1
                    ))
                }
            }
        }
        for index in builds.indices {
            let jobs = builds[index].departures.compactMap(\.run).filter { $0.net > 0 && $0.canReturn }
            builds[index].profitableReturns = jobs.count
            if !jobs.isEmpty { builds[index].meanNet = jobs.reduce(0) { $0 + $1.net } / jobs.count }
            if let net = builds[1].meanNet, net > 0, builds[index].fittingCost > 0 {
                builds[index].tripsToFundFit = (builds[index].fittingCost + net - 1) / net
            }
        }
        return ShipDesignTrial(hull: model.id.rawValue, classHull: reference.id.rawValue,
                               listPrice: model.price, classPrice: reference.price, reference: builds[0],
                               builds: Array(builds.dropFirst()))
    }
}
