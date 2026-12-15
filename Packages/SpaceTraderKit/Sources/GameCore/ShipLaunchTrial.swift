import Foundation
import OrbitalMechanics

/// A matched trial. Both ships buy the same load, fly the same burn on
/// the same day and sell to the same buyer. No operator's logs are exposed.
public struct ShipLaunchTrial: Encodable, Equatable, Sendable {
    public struct Reading: Encodable, Equatable, Sendable {
        public let fuel, net: Int
        public let returnPossible: Bool
    }

    public struct Crossing: Encodable, Equatable, Sendable {
        public let origin, destination: String
        public let day, seconds: Int
        public let burn: String
        public let cargo: [String: Int]
        public let passengers: Int
        public let original, successor: Reading
        public let originalWithDrive, withDrive: Reading?
    }

    /// Full payload on today's orbit, independent of market stock. No
    /// waiting for launch windows, so added range is visible to an author.
    public struct RangeCheck: Encodable, Equatable, Sendable {
        public let origin, destination, item: String
        public let day, quantity, originalFuel, successorFuel: Int
        public let originalReachable, successorReachable: Bool
    }

    public let original, successor: String
    public let premium, originalList, successorList: Int
    public let launchDay, retirementDay, handoverDay: Int
    public let originalUsedBefore, originalUsedAfter, serviceBefore, serviceAfter: Int
    public let upgrade: String?
    public let upgradeCost: Int?
    public let crossings: [Crossing]
    public let rangeChecks: [RangeCheck]
    public let premiumRecoveryTrips: Int?

    public var profitable: [Crossing] { crossings.filter { $0.successor.net > 0 && $0.successor.returnPossible } }
    public var meanSaving: Int? {
        guard !crossings.isEmpty else { return nil }
        return crossings.reduce(0) { $0 + $1.successor.net - $1.original.net } / crossings.count
    }
}

extension GameState {
    func rehearseLaunch(_ line: ShipProduction, headline: String, catalog: GameCatalog,
                         observeDays: Int) throws -> ScenarioReport {
        guard let old = catalog.hulls[line.original], let new = catalog.hulls[line.successor] else {
            throw ContentError("shipLaunch", "Missing an approved design.")
        }
        let dayLength = CoreLoopCommandHandler.gameDaySeconds
        func day(_ date: GameTime) -> Int { Int(date.elapsedSeconds / dayLength) }
        let budget = 20_000
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        let drive = new.systems.filter { $0.spec.saving > 0 }.max { $0.spec.saving < $1.spec.saving }
        let id = ShipID(rawValue: "yard.trial")
        let stock = old.stockShip(id: id, serial: 1)
        let prototype = new.stockShip(id: id, serial: 1)
        var salesExample = stock
        salesExample.condition = 75
        var sample = self
        var crossings: [ShipLaunchTrial.Crossing] = []
        var ranges: [ShipLaunchTrial.RangeCheck] = []
        let ports = catalog.stations.keys.sorted { $0.rawValue < $1.rawValue }
        let item = old.bay?.commodity ?? catalog.commodities.values
            .filter { $0.cargoUnitsPerItem == 1 }.map(\.id).min { $0.rawValue < $1.rawValue }
        var warnings: [String] = []
        for offset in [0, observeDays / 2, observeDays] {
            let date = max(currentTime, line.launch).addingDays(offset)
            _ = try sample.advanceTravel(to: date, catalog: catalog)
            let dealers = new.factoryPorts(on: date)
            if dealers.count < old.dealers.count && warnings.isEmpty {
                warnings.append("A franchise ends during this launch. Samples use only dealers still taking orders.")
            }
            for origin in dealers {
                try Task.checkCancellation()
                var demo = GameState(currentTime: date, player: PlayerState(
                    credits: budget, ownedShips: [id: stock], activeShip: id, currentStation: origin
                ), markets: sample.markets, activeJourney: nil)
                demo.worldSeed = sample.worldSeed
                demo.world = sample.world
                demo.board = .posted(for: demo, catalog: catalog)
                if let item {
                    for destination in ports where origin != destination {
                        func loaded(_ ship: ShipState) -> DealerTrial? {
                            demo.loadTrial(ship, at: origin, to: destination, loading: item, burn: .economy,
                                           catalog: catalog, planner: planner, searchForWindow: false)
                        }
                        guard let a = loaded(stock), let b = loaded(prototype), a.quantity == b.quantity else { continue }
                        ranges.append(.init(origin: origin.rawValue, destination: destination.rawValue, item: item.rawValue,
                                            day: day(date), quantity: a.quantity, originalFuel: a.full.fuelRequired,
                                            successorFuel: b.full.fuelRequired, originalReachable: a.full.withinTank,
                                            successorReachable: b.full.withinTank))
                    }
                }
                let desk = FreightDesk(state: demo, catalog: catalog, planner: planner, windows: false, profiles: old.burns)
                // Project a real posting (or a spot load or cabin booking).
                // A failed projection does not count as a zero-cost flight.
                for plan in desk.recommendations where plan.affordable && plan.forecast.net > 0 {
                    let leg = ScheduledLeg(plan: plan)
                    func fly(_ ship: ShipState) -> (ShipLaunchTrial.Reading, LegProjection)? {
                        var test = demo
                        var full = ship
                        full.fuel = ship.fuelCapacity
                        test.player.ownedShips[id] = full
                        guard let model = catalog.hulls[ship.hull],
                              let trip = try? planner.project(leg, from: test, catalog: catalog),
                              let run = trip.benchmark(model, planner: planner, catalog: catalog) else { return nil }
                        return (.init(fuel: trip.flight.fuelCommitted, net: trip.net, returnPossible: run.canReturn), trip)
                    }
                    guard let baseline = fly(stock), let revised = fly(prototype) else { continue }
                    let oldFit = drive.flatMap { fly(stock.configured(system: $0))?.0 }
                    let fitted = drive.flatMap { fly(prototype.configured(system: $0))?.0 }
                    let purchases = leg.purchases.map { ($0.item.rawValue, $0.quantity) }
                    crossings.append(.init(origin: origin.rawValue, destination: plan.destination.rawValue,
                                           day: day(leg.departure), seconds: Int(revised.1.duration),
                                           burn: leg.burn.rawValue, cargo: Dictionary(purchases, uniquingKeysWith: +),
                                           passengers: leg.cabin?.seats ?? 0, original: baseline.0,
                                           successor: revised.0, originalWithDrive: oldFit, withDrive: fitted))
                }
            }
        }
        let savings = crossings.reduce(Int128(0)) { $0 + Int128($1.successor.net) - Int128($1.original.net) }
        let premium = Int128(new.price - old.price) * Int128(crossings.count)
        let trips = savings > 0 ? Int(clamping: (premium + savings - 1) / savings) : nil
        let trial = ShipLaunchTrial(
            original: old.id.rawValue, successor: new.id.rawValue, premium: new.price - old.price,
            originalList: old.price, successorList: new.price, launchDay: day(line.launch),
            retirementDay: day(line.retirement), handoverDay: day(line.handover),
            originalUsedBefore: old.askingPrice(for: salesExample, on: line.announcedAt),
            originalUsedAfter: old.askingPrice(for: salesExample, on: line.retirement),
            serviceBefore: old.serviceCost(at: salesExample.condition, on: line.announcedAt),
            serviceAfter: old.serviceCost(at: salesExample.condition, on: line.handover),
            upgrade: drive?.spec.name, upgradeCost: drive.map { new.tier.systemRigging + $0.spec.price },
            crossings: crossings, rangeChecks: ranges, premiumRecoveryTrips: trips
        )
        if trial.profitable.isEmpty { warnings.append("No profitable departure with an affordable return in this sample.") }
        if crossings.contains(where: { !$0.successor.returnPossible }) { warnings.append("Some loads need another return window.") }
        if let trips, trips > 100 {
            warnings.append("The premium takes over 100 comparable trips to recover from fuel savings alone.")
        } else if trips == nil, !crossings.isEmpty {
            warnings.append("These flights did not recover any of the premium.")
        }
        if ranges.isEmpty { warnings.append("No paired full-load range check was available.") }
        return ScenarioReport(headline: headline, markets: [], responseBudget: budget, responses: [],
                              qualifiedRoute: nil, alternateRoute: nil, standingBudget: budget,
                              qualifiedExample: nil, alternateExample: nil, viable: !trial.profitable.isEmpty,
                              warnings: warnings, shipLaunch: trial)
    }
}
