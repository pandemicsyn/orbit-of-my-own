import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics

private let pilot = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

/// Play one continuous signed career until every factory model is physically
/// in the hangar. No grants, editing the ledger or moving ships by hand.
func surveyCollection() throws {
    print("Freight progression · Dockworker · seed 31")
    var game = try surveyCareer(.freight, origin: .dockworker, seed: 31)
    let openingCredits = game.state.player.credits - game.state.ledger.cash.change
    let catalog = game.catalog
    let missing = catalog.hullsByPrice.filter { hull in
        !game.state.player.ownedShips.values.contains { $0.hull == hull.id }
    }
    let target = missing.reduce(100_000) { $0 + game.state.purchasePrice(for: $1) }
    print("Save for \(missing.count) more ships · \(target) cr including travel and operating reserve")
    // Scale the old 1,000-flight safety stop with the remaining purchase bill.
    // At 7,500 cr per trip the collector has room for service and thin returns
    // below the Massif’s usual earnings. A stalled economy still fails the run.
    let flightLimit = max(1_000, target / 7_500)
    for _ in 0..<flightLimit {
        let needsCells = game.state.qualifyingRuns(.tank, in: catalog) < 3
        if game.state.player.credits >= target && !needsCells { break }
        try game.maintain(track: .freight, reserve: 20_000)
        let desk = FreightDesk(state: game.state, catalog: catalog, planner: pilot)
        let training = needsCells ? desk.jobs.first { $0.offer.commodity == cells && $0.best?.affordable == true }?.best : nil
        guard let plan = training ?? desk.recommendations.first else { throw ProbeError.missingContent }
        try game.execute(plan)
    }
    guard game.state.player.credits >= target else { throw ProbeError.inconsistentForecast }
    print("Hull\tDealer\tTickets\tPaid trips\tShips owned\tCredits left")
    var tickets = 0
    for hull in missing {
        let dealers = hull.factoryPorts(on: game.state.currentTime)
        try game.send(.saveFor(hull.id))
        guard let position = game.state.player.currentStation else { throw ProbeError.missingContent }
        if !dealers.contains(position) {
            let timetable = pilot.starlinerOptions(for: game.state, catalog: catalog)
            let rides = dealers.compactMap { timetable[$0]?.earliest }
            guard let next = rides.min(by: { $0.arrival < $1.arrival }),
                  next.affordable, !next.standby else { throw ProbeError.networkThreshold(position) }
            try game.send(.book(next))
            try game.send(.advanceTime(to: next.arrival))
            tickets += 1
        }
        let quote = try game.state.purchaseQuote(for: hull.id, catalog: catalog)
        guard quote.canPurchase, game.state.savings(in: catalog)?.funded == true else {
            print("Cannot buy", hull.displayName, quote.rating.requirement ?? "Check balance")
            throw ProbeError.inconsistentForecast
        }
        try game.send(.purchase(quote))
        guard game.state.savingsTarget == nil, game.state.player.activeShip == quote.ship.id,
              game.state.player.credits == openingCredits + game.state.ledger.cash.change else {
            throw ProbeError.inconsistentForecast
        }
        print([hull.displayName, quote.station.rawValue, String(tickets), String(game.state.ledger.paidTrips),
               String(game.state.player.ownedShips.count), String(quote.balance)].joined(separator: "\t"))
        if hull.passengerSeats > 0 {
            while game.state.qualifyingRuns(.passenger, in: catalog) < 3 {
                let desk = PassengerDesk(state: game.state, catalog: catalog, planner: pilot)
                guard let flight = desk.departures.compactMap(\.best).first else { throw ProbeError.missingContent }
                try game.carry(flight)
            }
        }
    }
    try game.state.checkCaptain(catalog: catalog)
    let all = Set(catalog.hulls.keys)
    guard game.state.collectedModels(in: catalog) == all,
          Set(game.state.player.ownedShips.values.map(\.hull)) == all else { throw ProbeError.inconsistentForecast }

    // Continue working after the last purchase and compare a cold start
    // with the same saved voyage. Parked hulls must stay where we left them.
    let home = StationID(rawValue: "station.neptune-far-sound")
    let line = StandingOrders(home: home, otherPort: .init(rawValue: "station.titan-stillwater"),
                              priority: .perTrip, pace: .flight, trips: 4, maximumSpend: 28_000,
                              cashReserve: 20_000, fuelReserve: 4, minimumNet: 1_000, waitDays: 45, service: true)
    let owned = game.state.player.ownedShips.filter { $0.key != game.ship }
    try game.send(.schedule(.standing(line), ship: game.ship))
    struct Clock: UnixWallClock { func nowUnixSeconds() -> Int64 { 86_400 } }
    let snapshot = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: catalog)
    let reloaded = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(snapshot))
    let result = try OfflineReconciler(clock: Clock()).reconcile(reloaded, catalog: catalog, commandHandler: game.handler)
    guard let run = result.state.orders.standing, run.arrived == line.trips, run.net > 0,
          owned.allSatisfy({ result.state.player.ownedShips[$0.key] == $0.value }),
          result.state.player.credits == openingCredits + result.state.ledger.cash.change else {
        throw ProbeError.inconsistentForecast
    }
    print("Resumed · \(owned.count) parked · \(run.arrived) more flights · \(run.net) cr net · \(result.state.player.credits) cr cash")
}
