import Foundation
import GameCore
import GameContent
import OrbitalMechanics

private let routes = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private extension Playthrough {
    mutating func openWire(seed: UInt64) throws {
        state.worldSeed = seed
        try send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship))
        let desk = FreightDesk(state: state, catalog: catalog, planner: routes, windows: false, profiles: [.economy])
        guard let load = desk.jobs.first(where: { $0.offer.lane.id == .arcadiaCoolant })?.best else {
            throw ProbeError.missingContent
        }
        try execute(load)
    }

    func docked(_ model: ShipHullDefinition, at port: StationID, cash: Int = 10_000) -> Self {
        var visit = self
        visit.state.player.currentStation = port
        visit.state.player.credits = cash
        visit.state.player.ownedShips[ship] = model.stockShip(id: ship, serial: 1)
        visit.state.board = .posted(for: visit.state, catalog: catalog)
        return visit
    }

    /// Every order is tested in a disposable copy of the actual market that
    /// funded it. The main historical sample stays independent of our choices.
    func response(to order: FreightOffer, models: [ShipHullDefinition]) throws -> Bool {
        for model in models {
            var visit = docked(model, at: order.origin)
            let desk = FreightDesk(state: visit.state, catalog: catalog, planner: routes, windows: false, destinations: [order.destination])
            guard let plan = desk.jobs.first(where: { $0.offer.id == order.id })?.best,
                  plan.affordable, plan.forecast.net > 0 else { continue }
            try visit.execute(plan)
            guard let receipt = visit.state.ledger.latest, receipt.response?.id == order.id,
                  receipt.deliveryPayment == order.payout(at: receipt.journey.arrivesAt),
                  let event = visit.state.world?.history.first(where: { $0.id == order.eventID }),
                  event.paid == receipt.deliveryPayment, event.paid <= event.budget,
                  !event.openOrders.contains(order) else { throw ProbeError.inconsistentForecast }
            return true
        }
        return false
    }
}

private func median(_ observations: [Double]) -> Double {
    let values = observations.sorted()
    guard !values.isEmpty else { return 0 }
    return (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
}

private struct HullSurvey {
    var margins: [Double] = []
    var departures = 0, offered = 0, waits = 0, safety = 0, winners = 0, minimumCash = Int.max

    mutating func sample(model: ShipHullDefinition, game: Playthrough, port: StationID) throws -> Double? {
        let dock = game.docked(model, at: port)
        let desk = FreightDesk(state: dock.state, catalog: dock.catalog, planner: routes)
        let plans = desk.singleLoads().filter { $0.forecast.net > 0 }
        var stranded = game.docked(model, at: port, cash: 0)
        stranded.state.player.ownedShips[stranded.ship]?.fuel = 0
        guard let aid = routes.sponsorship(for: stranded.state, catalog: stranded.catalog), !aid.needsSpace else {
            throw ProbeError.networkThreshold(port)
        }
        safety += 1
        departures += 1
        if plans.contains(where: { $0.offer != nil || $0.cabin != nil }) { offered += 1 }
        guard let plan = plans.max(by: { $0.forecast.ratePerDay < $1.forecast.ratePerDay }) else { return nil }
        if plan.waitSeconds > 0 { waits += 1 }
        minimumCash = min(minimumCash, dock.state.player.credits - plan.cost - plan.forecast.topUpCost)
        margins.append(plan.forecast.ratePerDay)
        return plan.forecast.ratePerDay
    }
}

func surveyEvents() throws {
    let catalog = Playthrough().catalog
    let models = catalog.hullsByPrice
    var visits: [ShipHullID: HullSurvey] = [:]
    var counts: [WorldEventKind: Int] = [:]
    var grades: [String: Int] = [:]
    var calls = 0, filled = 0
    var missed: [String] = []
    var research: [WorldEventKind: [Double]] = [:]
    var seen: Set<WorldEventKind> = []
    var tested: Set<FreightLaneID> = []
    print("System Wire · four seeds · 96 announcements each · no player trades between samples")
    for seed: UInt64 in [31, 871, 29_703, 691_241] {
        var game = Playthrough()
        try game.openWire(seed: seed)
        for slot in 0..<96 {
            guard let event = game.state.world?.history.first, event.announcedAt == game.state.currentTime,
                  let next = game.state.world?.nextAnnouncement else { throw ProbeError.missingContent }
            counts[event.kind, default: 0] += 1
            if let grade = event.intensity { grades[grade, default: 0] += 1 }
            var loaded = game
            try loaded.send(.advanceTime(to: .init(elapsedSeconds: event.announcedAt.elapsedSeconds + day * 15)))
            for order in event.orders {
                calls += 1
                if try loaded.response(to: order, models: models) {
                    filled += 1
                    tested.insert(order.lane.id)
                } else {
                    missed.append("\(seed) · slot \(slot) · \(order.lane.name)")
                }
            }
            if event.kind.isBreakthrough, let item = event.impacts.first {
                var observed = game
                try observed.send(.advanceTime(to: event.begins(item)))
                let before = try observed.state.pricing(at: item.station, for: item.commodity, catalog: game.catalog)
                try observed.send(.advanceTime(to: .init(elapsedSeconds: observed.state.currentTime.elapsedSeconds + day * 45)))
                let after = try observed.state.pricing(at: item.station, for: item.commodity, catalog: game.catalog)
                if let a = before.bid, a > 0, let b = after.bid {
                    research[event.kind, default: []].append(100 * Double(b - a) / Double(a))
                }
            }
            if seen.insert(event.kind).inserted {
                // One edition of each story, three phases, every port.
                // The same port, instant, empty tank recovery and 10k wallet
                // are applied to every stock model, independent of dealership.
                var sample = game
                let peak = GameTime(elapsedSeconds: (event.startsAt.elapsedSeconds + event.recoversAt.elapsedSeconds) / 2)
                for time in [event.announcedAt, peak, event.recoversAt] {
                    try sample.send(.advanceTime(to: time))
                    for port in game.catalog.stations.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                        var winner: (ShipHullID, Double)?
                        for model in models {
                            let rate = try visits[model.id, default: HullSurvey()].sample(model: model, game: sample, port: port)
                            if let rate, rate > (winner?.1 ?? 0) { winner = (model.id, rate) }
                        }
                        if let winner { visits[winner.0]?.winners += 1 }
                    }
                }
            }
            try game.send(.advanceTime(to: next))
        }
    }
    for kind in WorldEventKind.allCases {
        let values = research[kind, default: []]
        let movement = values.isEmpty ? "" : "\tMedian first 45 days \(Int(median(values).rounded()))% · \(values.count) quoted bids"
        print("\(kind.rawValue)\t\(counts[kind, default: 0])\(movement)")
    }
    print("Flares\t" + grades.keys.sorted().map { "\($0) × \(grades[$0, default: 0])" }.joined(separator: " · "))
    print("Profitable funded orders flown 15 days after posting\t\(filled)/\(calls) · \(tested.count) distinct freight lanes")
    print("\(seen.count) stories · forecast / active / recovery · \(catalog.stations.count) ports · 10,000 cr and a full tank")
    print("Hull\tProfit+\tSigned+\tWaits\tMedian best net/day\tMinimum launch cash\tZero-cash rescue\tFastest earning hull")
    for model in models {
        guard let row = visits[model.id], !row.margins.isEmpty else { throw ProbeError.missingContent }
        let rate = String(format: "%.2f", median(row.margins))
        print("\(model.displayName)\t\(row.margins.count)/\(row.departures)\t\(row.offered)\t\(row.waits)\t\(rate)\t\(row.minimumCash)\t\(row.safety)/\(row.departures)\t\(row.winners)")
    }
    guard seen == Set(WorldEventKind.allCases), grades.count == 4 else { throw ProbeError.missingContent }
    if !missed.isEmpty { throw ProbeError.unservedOrders(missed) }
}
