import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics

/// Keep a common clock and common Wire for all three continuations. Run the
/// first-purchase strategy on a separate copy so its cargo cannot decide the
/// long-run comparison. Every sample uses production stock, jobs and orbits.
func surveySettlements() throws {
    let origin = GameContent.newCareer.initialState.currentTime.addingDays(10 * 365)
    let end = origin.addingDays(500 * 365)
    print("Three histories · 500 years each · annual stock and price samples · starter checks every 25 years")
    print("Seed\tHistory\tOpening trips\tMule trips\tMule day\tReserve\tFunded jobs\tProfitable now\tDepart now\tWindows\tWait max days\tRescues\tNet/flight day\tSeats\tCeres seats\tMars seats\tMedian save B\tMax save B\tFinal save B\tCatch-up ms\tDry years\tBid/base range\tCeres tools\tMars ore\tShifts")
    for seed: UInt64 in [31, 812, 1] {
        var networks: Set<String> = []
        for visit in [SettlementVisit.prospect, .operating, .needle] {
            var game = try Playthrough(visit.scenario(seed: seed))
            let start = game.state.ledger.paidTrips
            let purchase = try firstFreighter(in: game)
            try game.send(.advanceTime(to: origin))
            var leap = game
            let elapsed = try ContinuousClock().measure { try leap.send(.advanceTime(to: end)) }
            var sample = NetworkSample()
            for year in 0...500 {
                if year > 0 { try game.send(.advanceTime(to: origin.addingDays(year * 365))) }
                try sample.visit(game, year: year)
            }
            guard game.state == leap.state else {
                let a = game.state, b = leap.state
                print("Diverged", seed, visit.rawValue, "markets", a.markets == b.markets, "Wire", a.world == b.world,
                      "board", a.board == b.board, "ledger", a.ledger == b.ledger)
                throw ProbeError.inconsistentForecast
            }
            let state = game.state
            let markets = state.settlementReports(catalog: game.catalog)
            let active = markets.filter { $0.phase.shifts > 0 }
            let profile = active.map { "\($0.id) \($0.residents)" }.joined(separator: ",")
            let expected: StationID? = visit == .operating ? ceres : visit == .needle ? mars : nil
            guard active.map(\.plan.station) == [expected].compactMap({ $0 }),
                  networks.insert(profile).inserted,
                  let tools = state.markets[ceres]?.listings[machinery]?.stock,
                  let ore = state.markets[mars]?.listings[CommodityID(rawValue: "commodity.ore")]?.stock else {
                print("Unexpected network", seed, visit.rawValue, profile)
                throw ProbeError.inconsistentForecast
            }
            let ms = Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15
            let row = [String(seed), visit.rawValue, String(start), String(purchase.trips), String(purchase.days),
                       String(purchase.cash)] + sample.fields(ms) + [String(tools), String(ore), profile.isEmpty ? "No expansion" : profile]
            print(row.joined(separator: "\t"))
            try sample.validate()
        }
    }
}

private struct NetworkSample {
    private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    private var dry: [String: Int] = [:]
    private var drought = ""
    private var longest = 0, full = 0, all = 0, funded = 0, profitable = 0, rescued = 0
    private var files = [Int]()
    private var low = Double.greatestFiniteMagnitude, high = 0.0, rates = 0.0
    private var seats: [StationID: Int] = [:]
    private var earningRoutes = Set<String>()
    private var waits: [Int64] = []
    private var starts = 0

    mutating func visit(_ game: Playthrough, year: Int) throws {
        let state = game.state, catalog = game.catalog
        for (port, station) in catalog.stations.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            for (item, rule) in station.marketRules.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                let order = try state.pricing(at: port, for: item, catalog: catalog)
                let key = port.rawValue + "/" + item.rawValue
                dry[key] = order.ask == nil ? (dry[key] ?? 0) + 1 : 0
                if let years = dry[key], years > longest {
                    longest = years
                    drought = "\(station.displayName) / \(catalog.commodities[item]?.displayName ?? item.rawValue) through Y\(year)"
                }
                if let bid = order.bid {
                    let ratio = Double(bid) / Double(rule.basePrice)
                    low = min(low, ratio)
                    high = max(high, ratio)
                }
            }
        }
        guard year % 25 == 0 else { return }
        let save = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let data = try JSONEncoder().encode(save)
        files.append(data.count)
        let restored = try JSONDecoder().decode(SaveEnvelope.self, from: data)
        guard restored == save, try restored.state.restored(in: catalog.resolving(restored.contentPacks ?? [])) == state
        else { throw ProbeError.inconsistentForecast }
        let starters = catalog.hullsByPrice.filter { $0.tier == .starter }
        starts = starters.count * catalog.stations.count
        for port in catalog.stations.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            var local = state.publicDock(at: port, catalog: catalog)
            for gate in local.passengerOffers(catalog: catalog) {
                seats[gate.route.destination, default: 0] += gate.parties.reduce(0) { $0 + $1.seats }
            }
            funded += local.board.offers.count
            for hull in starters {
                let ship = hull.stockShip(id: game.ship, serial: 1)
                local.player = PlayerState(credits: 1_600, ownedShips: [ship.id: ship], activeShip: ship.id, currentStation: port)
                let desk = FreightDesk(state: local, catalog: catalog, planner: planner, windows: false)
                all += 1
                if !desk.flights.isEmpty {
                    full += 1
                } else if case .window(let quote, let cost) = planner.departureAssistance(for: local, catalog: catalog),
                          quote.withinTank, cost == 0, quote.departureElapsedSeconds > local.currentTime.elapsedSeconds {
                    waits.append(quote.departureElapsedSeconds - local.currentTime.elapsedSeconds)
                } else {
                    print("Stranded", port.rawValue, hull.id.rawValue, year)
                    throw ProbeError.networkThreshold(port)
                }
                if let best = desk.singleLoads().filter({ $0.affordable && $0.forecast.net > 0 }).max(by: {
                    $0.forecast.ratePerDay < $1.forecast.ratePerDay
                }) {
                    profitable += 1
                    rates += best.forecast.ratePerDay
                    earningRoutes.insert(port.rawValue + "/" + hull.id.rawValue)
                }
                local.player.credits = 0
                local.player.ownedShips[ship.id]?.fuel = 0
                if planner.sponsorship(for: local, catalog: catalog)?.needsSpace == false { rescued += 1 }
            }
        }
    }

    func fields(_ ms: Double) -> [String] {
        let samples = max(1, files.count)
        func average(_ count: Int) -> String { String(format: "%.1f", Double(count) / Double(samples)) }
        let latest = Double(waits.max() ?? 0) / Double(day)
        return [average(funded), "\(profitable)/\(all)", "\(full)/\(all)", String(waits.count), String(format: "%.1f", latest),
                "\(rescued)/\(all)", String(format: "%.2f", rates / Double(max(1, profitable))),
                average(seats.values.reduce(0, +)), average(seats[ceres, default: 0]), average(seats[mars, default: 0]),
                String(files.sorted()[samples / 2]), String(files.max() ?? 0), String(files.last ?? 0),
                String(format: "%.1f", ms), "\(longest) \(drought)", String(format: "%.2f–%.2f", low, high)]
    }

    func validate() throws {
        guard full + waits.count == all, earningRoutes.count == starts, rescued == all, profitable * 5 >= all * 4, longest < 5, low > 0, high < 3,
              (files.max() ?? 0) < (files.first ?? 0) + 64 * 1_024 else {
            print("No departure", all - full - waits.count, "missing earnings", starts - earningRoutes.count, "no rescue", all - rescued,
                  "empty exchanges", dry.filter { $0.value > 0 })
            throw ProbeError.inconsistentForecast
        }
    }
}
