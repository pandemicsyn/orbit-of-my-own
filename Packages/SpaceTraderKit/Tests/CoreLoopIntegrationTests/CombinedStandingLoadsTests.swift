import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let mercury = StationID(rawValue: "station.mercury-helios-forge")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let water = CommodityID(rawValue: "commodity.water")
private let quietCoolant = FreightLaneID(rawValue: "quiet.coolant")

/// The beta 22 Pipit at Ceres with the opening water sold: an empty hold,
/// the Vesta water job on the board and a carry-on traveler for Vesta.
private func emptied(seed: UInt64 = 31) throws -> OrderTestRun {
    var game = try OrderTestRun(origin: .ownName, seed: seed)
    let port = try #require(game.state.player.currentStation)
    let aboard = game.state.player.boardedShip?.cargo ?? [:]
    for (item, count) in aboard.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
        try game.send(.sell(commodity: item, quantity: count, station: port, ship: game.ship))
    }
    try game.send(.setPaused(false))
    #expect(game.state.player.boardedShip?.lots.isEmpty == true && port == ceres)
    return game
}

/// A stock `hull` docked at `port` with a freshly posted board.
private func docked(_ hull: String, at port: StationID, seed: UInt64 = 1) throws -> OrderTestRun {
    var run = try OrderTestRun(origin: .dockworker, seed: seed)
    let model = try #require(run.catalog.hulls[ShipHullID(rawValue: hull)])
    run.state.player.currentStation = port
    run.state.player.ownedShips[run.ship] = model.stockShip(id: run.ship, serial: 1)
    run.state.board = .posted(for: run.state, catalog: run.catalog)
    return run
}

private func mixedLine(_ game: OrderTestRun, trips: Int = 1, combines: Bool = true) -> StandingOrders {
    StandingOrders(home: game.state.player.currentStation!, work: .mixed, trips: trips, maximumSpend: 6_000,
                   cashReserve: 200, fuelReserve: 2, minimumNet: 20, waitDays: 30, combinesLoads: combines)
}

/// The same departure: job, parties, burn and time, whatever the wallet.
private func same(_ a: LoadPlan, _ b: LoadPlan) -> Bool {
    a.offer == b.offer && a.cabin == b.cabin && a.purchases.map(\.quantity) == b.purchases.map(\.quantity) &&
        a.forecast.quote.burnProfile == b.forecast.quote.burnProfile &&
        a.forecast.quote.departureElapsedSeconds == b.forecast.quote.departureElapsedSeconds
}

private func every(_ search: StandingSearch) -> [LoadPlan] {
    search.departures + search.decision.rejected.map(\.plan)
}

/// Run approved orders in the foreground, one scheduled boundary at a time.
private func fly(_ game: inout OrderTestRun) throws {
    while game.state.orders.active != nil {
        try game.send(.advanceTime(to: #require(game.state.schedule.nextBoundary)))
    }
}

private func object<Value: Encodable>(_ value: Value) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
}

private func decoded<Value: Decodable>(_: Value.Type, _ json: [String: Any]) throws -> Value {
    try JSONDecoder().decode(Value.self, from: JSONSerialization.data(withJSONObject: json))
}

private func encoded(_ state: GameState) throws -> String {
    try #require(String(data: JSONEncoder().encode(state), encoding: .utf8))
}

struct CombinedStandingLoadsTests {
    @Test func anApprovedMixedLineFliesTheWinningJobAndTravelerTogetherAndSettlesEachOnce() throws {
        var game = try emptied()
        let terms = mixedLine(game)
        let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
        let winner = try #require(search.departures.first)
        let offer = try #require(winner.offer)
        let cabin = try #require(winner.cabin)
        #expect(offer.lane.id == quietCoolant && offer.commission == nil && offer.eventID == nil)
        #expect(!offer.lane.exclusiveCabin && winner.destination == vesta && cabin.destination == vesta)
        #expect(winner.forecast.manifest.isCombined && cabin.seats == 1 && cabin.baggage == 0)
        #expect(winner.purchases.map(\.commodity) == [water] && winner.purchases.map(\.quantity) == [offer.quantity])
        // Either half alone earns less than the pair on the same crossing.
        let alone = try planner.standingDepartures(mixedLine(game, combines: false), from: game.state, catalog: game.catalog)
        #expect(every(alone).allSatisfy { !$0.forecast.manifest.isCombined })
        #expect(winner.forecast.net > (alone.departures.first?.forecast.net ?? .max))
        let quote = try search.best()
        #expect(quote.plan == winner && quote.leg.offer == offer && quote.leg.cabin == cabin && quote.leg.through.isEmpty)
        #expect(quote.leg.minimumSpotProceeds == nil && quote.leg.saleUnits == nil)
        #expect(try planner.standingPreview(terms, from: game.state, catalog: game.catalog).first.plan == winner)

        let before = game.state
        try game.send(.schedule(.standing(terms), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(flight.manifest == winner.forecast.manifest && flight.destination == vesta)
        #expect(flight.manifest.contract == offer && flight.manifest.passengers?.booking == cabin)
        #expect(before.player.credits - game.state.player.credits == quote.spent)
        #expect(game.state.player.credits >= terms.cashReserve && quote.spent <= terms.maximumSpend)
        #expect(flight.projectedArrivalFuel >= terms.fuelReserve)
        let departed = try #require(game.state.orders.latest)
        let goods = try #require(game.catalog.commodities[water]?.displayName)
        let port = try #require(game.catalog.stations[vesta]?.displayName)
        #expect(departed.kind == .departed)
        #expect(departed.message == "Run 1/1 · \(offer.quantity) × \(goods) and 1 passenger to \(port). Forecast \(quote.net) cr.")
        #expect(departed.money == OrderMoney(spent: quote.spent))
        // The signed job and the boarded party survive a mid-flight checkpoint.
        _ = try game.state.restored(in: game.catalog)
        let overnight = try game.sleep()

        try fly(&game)
        let state = game.state
        #expect(state == overnight.state)
        let receipt = try #require(state.ledger.latest)
        #expect(receipt.id == flight.id && state.player.currentStation == vesta && !receipt.late)
        #expect(receipt.deliveredContract && receipt.freightPayment == offer.payout(at: flight.arrivesAt))
        #expect(receipt.passengerFare == cabin.payout(at: flight.arrivesAt) && receipt.passengerFare > 0)
        #expect(receipt.realizedNet == winner.forecast.net)
        #expect(receipt.realizedNet == receipt.proceeds - receipt.realizedBasis - receipt.manifest.fuelValue - receipt.manifest.fees)
        #expect(state.player.boardedShip?.lots.isEmpty == true)
        #expect(state.player.credits == before.player.credits - quote.spent + receipt.deliveryPayment)
        let landed = try #require(state.orders.entries.last { $0.kind == .arrived })
        #expect(landed.money == OrderMoney(freight: receipt.freightPayment, fares: receipt.passengerFare))
        #expect(landed.realizedNet == receipt.realizedNet && landed.reason == .flightsComplete(1))
        #expect(state.ledger.paidTrips == before.ledger.paidTrips + 1)
        #expect(state.ledger.completedJobs == before.ledger.completedJobs + 1)
        #expect(state.ledger.passengerFlights == before.ledger.passengerFlights + 1)
        #expect(state.ledger.combinedFlights == before.ledger.combinedFlights + 1)
        let summary = try #require(state.orders.standing)
        #expect(summary.arrived == 1 && summary.net == receipt.realizedNet && summary.end?.kind == .arrived)
        #expect(summary.cashChange == state.player.credits - before.player.credits)
        #expect(state.orders.active == nil && state.isPaused)
        // Repeated ticks and reloads never pay either half again.
        try game.send(.setPaused(false))
        try game.send(.advanceTime(to: state.currentTime))
        #expect(game.state.ledger == state.ledger && game.state.player == state.player)
        try game.send(.setPaused(true))
        #expect(try game.sleep().state == state)
        _ = try state.restored(in: game.catalog)
    }

    @Test func pauseReloadAndOneLongAbsenceMatchTheForegroundRun() throws {
        let start = try emptied()
        let terms = mixedLine(start, trips: 3)
        var foreground = start
        try foreground.send(.schedule(.standing(terms), ship: foreground.ship))
        let first = try #require(foreground.state.activeJourney)
        #expect(first.manifest.isCombined)
        let away = try foreground.sleep(60 * 60 * 24 * 60)

        // Pause mid-flight, reload the checkpoint and resume.
        var interrupted = foreground
        try interrupted.send(.advanceTime(to: GameTime(elapsedSeconds: (first.departedAt.elapsedSeconds + first.arrivesAt.elapsedSeconds) / 2)))
        try interrupted.send(.setPaused(true))
        #expect(try interrupted.sleep().state == interrupted.state)
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: interrupted.state, catalog: interrupted.catalog)
        interrupted.state = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved)).state
        interrupted.state = try interrupted.state.restored(in: interrupted.catalog)
        try interrupted.send(.setPaused(false))

        try fly(&foreground)
        try fly(&interrupted)
        #expect(foreground.state == away.state)
        let foregroundLog = foreground.state.orders.entries.map { [$0.kind.rawValue, $0.message] }
        let interruptedLog = interrupted.state.orders.entries.map { [$0.kind.rawValue, $0.message] }
        #expect(interruptedLog == foregroundLog)
        #expect(interrupted.state.ledger == foreground.state.ledger && interrupted.state.player == foreground.state.player)
        #expect(interrupted.state.orders.standing == foreground.state.orders.standing)
        let summary = try #require(foreground.state.orders.standing)
        let receipts = foreground.state.ledger.voyages.filter { $0.journey.departedAt >= summary.started }
        #expect(summary.arrived == receipts.count && summary.arrived > 0)
        #expect(summary.net == receipts.reduce(0) { $0 + $1.realizedNet })
        #expect(foreground.state.ledger.combinedFlights == receipts.filter { $0.manifest.isCombined }.count)
    }

    @Test func withoutThePermissionAMixedLineSearchesFliesAndSavesExactlyAsBefore() throws {
        var game = try emptied()
        let legacy = StandingOrders(home: ceres, work: .mixed, trips: 1, maximumSpend: 6_000, cashReserve: 200,
                                    fuelReserve: 2, minimumNet: 20, waitDays: 30)
        var toggled = legacy
        toggled.combinesLoads = true
        #expect(toggled != legacy)
        toggled.combinesLoads = false
        #expect(toggled == legacy && !legacy.combinesLoads && mixedLine(game, combines: false) == legacy)
        // Beta 24 keys only, and a beta 24 line decodes with the permission off.
        let data = try JSONEncoder().encode(legacy)
        let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        #expect(Set(keys) == ["home", "work", "priority", "pace", "trips", "maximumSpend", "cashReserve",
                              "fuelReserve", "minimumNet", "waitDays", "service"])
        #expect(try JSONDecoder().decode(StandingOrders.self, from: data) == legacy)
        let sorted = JSONEncoder()
        sorted.outputFormatting = .sortedKeys
        #expect(try sorted.encode(toggled) == sorted.encode(legacy))
        var allowed = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(mixedLine(game))) as? [String: Any])
        #expect(allowed["combinesLoads"] as? Bool == true && allowed.count == keys.count + 1)
        // An explicit refusal reads, compares and saves as the absent key.
        allowed["combinesLoads"] = false
        let refused = try JSONDecoder().decode(StandingOrders.self, from: JSONSerialization.data(withJSONObject: allowed))
        #expect(refused == legacy)
        #expect(try sorted.encode(refused) == sorted.encode(legacy))
        #expect(try JSONDecoder().decode(StandingOrders.self, from: JSONEncoder().encode(mixedLine(game))) == mixedLine(game))

        #expect(LoadScope.standing(legacy) == LoadScope(jobs: .ordinary, spot: true, cabins: .anyBerth, mixed: false, fuelReserve: 2))
        #expect(LoadScope.standing(mixedLine(game)).mixed)
        let criteria = LoadCriteria.standing(legacy, budget: 6_000, service: 0)
        #expect(criteria == LoadCriteria(immediate: true, fullySold: true, work: .mixed, spendLimit: 6_000,
                                         fuelReserve: 2, minimumNet: 20))
        let search = try planner.standingDepartures(legacy, from: game.state, catalog: game.catalog)
        #expect(every(search).allSatisfy { !$0.forecast.manifest.isCombined })
        // A pairing these terms never approved is refused as unapproved work.
        let pair = try #require(try planner.standingDepartures(mixedLine(game), from: game.state, catalog: game.catalog)
            .departures.first { $0.forecast.manifest.isCombined })
        let ship = try #require(game.state.player.boardedShip)
        let price = try #require(game.catalog.stations[ceres]?.services.propellantUnitPrice)
        #expect(criteria.rejection(of: pair, ship: ship, propellantPrice: price) == .workNotApproved)
        #expect(LoadCriteria.standing(mixedLine(game), budget: 6_000, service: 0).rejection(of: pair, ship: ship, propellantPrice: price) == nil)
        #expect(!legacy.accepts(pair.forecast.manifest, in: game.catalog) && !legacy.work.accepts(pair.forecast.manifest))
        for plan in every(search) {
            #expect(legacy.accepts(plan.forecast.manifest, in: game.catalog) == legacy.work.accepts(plan.forecast.manifest))
            #expect(mixedLine(game).accepts(plan.forecast.manifest, in: game.catalog) == legacy.work.accepts(plan.forecast.manifest))
        }

        let before = game.state
        try game.send(.schedule(.standing(legacy), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        let winner = try #require(search.departures.first)
        #expect(!flight.manifest.isCombined && flight.manifest == winner.forecast.manifest)
        #expect(before.player.credits - game.state.player.credits == (try search.best().spent))
        #expect(!(try encoded(game.state)).contains("combinesLoads"))
        try fly(&game)
        #expect(!(try encoded(game.state)).contains("combinesLoads"))
        #expect(game.state.ledger.combinedFlights == before.ledger.combinedFlights)
    }

    @Test func onlyMixedWorkMayCombineAndUnauthorizedOrMalformedTermsAreRefused() throws {
        var game = try emptied()
        for work in [StandingOrders.Work.freight, .market, .passengers] {
            var terms = mixedLine(game)
            terms.work = work
            game.reject(.schedule(.standing(terms), ship: game.ship))
            let issue = #expect(throws: CommandRejection.self) {
                try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
            }
            #expect(issue?.reason == .invalidState)
            terms.combinesLoads = false
            #expect(throws: Never.self) { try terms.validate(in: game.catalog) }
        }
        // A hand-edited save that grants the permission to freight work is
        // decoded but never approved.
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(mixedLine(game))) as? [String: Any])
        json["work"] = "freight"
        let forged = try JSONDecoder().decode(StandingOrders.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(forged.combinesLoads && forged.work == .freight)
        game.reject(.schedule(.standing(forged), ship: game.ship))

        // A combined crossing in flight under terms that do not allow it
        // cannot be restored, whether the permission or the work is changed.
        try game.send(.schedule(.standing(mixedLine(game, trips: 2)), ship: game.ship))
        #expect(game.state.activeJourney?.manifest.isCombined == true)
        _ = try game.state.restored(in: game.catalog)
        let save = try encoded(game.state)
        #expect(save.contains("\"combinesLoads\":true"))
        for forgery in [save.replacingOccurrences(of: "\"combinesLoads\":true", with: "\"combinesLoads\":false"),
                        save.replacingOccurrences(of: ",\"combinesLoads\":true", with: "")
                            .replacingOccurrences(of: "\"combinesLoads\":true,", with: "")] {
            #expect(!forgery.contains("\"combinesLoads\":true"))
            // Ordinary terms left under the extended key are refused as read.
            #expect(forgery.contains("\"extendedInstruction\":"))
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(GameState.self, from: Data(forgery.utf8)) }
            // Saved in the ordinary shape, they read, and are not restored.
            let ordinary = forgery.replacingOccurrences(of: "\"extendedInstruction\":", with: "\"instruction\":")
            let state = try JSONDecoder().decode(GameState.self, from: Data(ordinary.utf8))
            let issue = #expect(throws: CommandRejection.self) { try state.restored(in: game.catalog) }
            #expect(issue?.message == "The captain’s standing orders do not match this ship or port.")
        }
    }

    @Test func excludedWorkNeverPairsWithPartiesUnderTheseTerms() throws {
        let game = try emptied()
        let terms = mixedLine(game)
        let search = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
        let pair = try #require(search.departures.first { $0.forecast.manifest.isCombined })
        let manifest = pair.forecast.manifest
        let job = try #require(manifest.contract)
        #expect(terms.accepts(manifest, in: game.catalog) && StandingOrders.combined(manifest))
        // The board's private charter is never paired, nor generated.
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        #expect(desk.jobs.contains { $0.offer.lane.exclusiveCabin })
        #expect(every(search).allSatisfy { !$0.forecast.manifest.isCombined || $0.offer?.lane.exclusiveCabin == false })

        func variant(_ edit: (inout [String: Any]) -> Void) throws -> FreightOffer {
            var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
            edit(&json)
            return try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: json))
        }
        func with(cargo: [CargoBasis]? = nil, contract: FreightOffer? = nil, passengers: PassengerFlight?? = nil,
                  sponsored: Int? = nil, sales: [CargoSale]? = nil) -> FlightManifest {
            FlightManifest(cargo: cargo ?? manifest.cargo, contract: contract ?? manifest.contract,
                           passengers: passengers ?? manifest.passengers, sponsoredFuel: sponsored,
                           fuelValue: manifest.fuelValue, fuelPurchases: manifest.fuelPurchases, fees: manifest.fees,
                           forecastSales: sales ?? manifest.forecastSales, keepExtras: manifest.keepExtras)
        }
        #expect(with() == manifest)
        let event = try variant { $0["eventID"] = "event.test" }
        let commission = try variant { $0["commission"] = "commission.test" }
        #expect(event.eventID != nil && commission.commission != nil)
        let charter = try #require(desk.jobs.first { $0.offer.lane.exclusiveCabin }?.offer)
        let extra = manifest.cargo + [CargoBasis(commodity: water, quantity: 1, cost: 10, openingQuantity: 1, openingCost: 10)]
        let spot = manifest.forecastSales.map { sale in
            CargoSale(basis: sale.basis, proceeds: sale.proceeds, kind: .spot)
        }
        for refused in [with(contract: event), with(contract: commission), with(contract: charter), with(cargo: extra),
                        with(sponsored: 1), with(sales: spot)] {
            #expect(!terms.accepts(refused, in: game.catalog) && !StandingOrders.combined(refused))
        }
        // Without its parties the job alone is ordinary mixed work, as before.
        let jobOnly = FlightManifest(cargo: manifest.cargo, contract: job, fuelValue: manifest.fuelValue,
                                     forecastSales: manifest.forecastSales)
        #expect(!StandingOrders.combined(jobOnly) && terms.accepts(jobOnly, in: game.catalog) == terms.work.accepts(jobOnly))
    }

    @Test func spendingCapCashReserveAndFuelReserveHoldTheCombinedDepartureToTheLine() throws {
        var game = try emptied()
        let open = try planner.standingDepartures(mixedLine(game), from: game.state, catalog: game.catalog)
        let pair = try #require(open.departures.first)
        #expect(pair.forecast.manifest.isCombined)
        let cost = try #require(open.spend(pair))

        // A cap of exactly its spend still flies it.
        var exact = mixedLine(game)
        exact.maximumSpend = cost
        #expect(try planner.standingDepartures(exact, from: game.state, catalog: game.catalog).departures.contains { same($0, pair) })
        // A credit below the cheapest pair leaves no pair eligible: the line
        // falls back to its best single kind of work, priced within the cap.
        let cheapest = try #require(open.departures.filter { $0.forecast.manifest.isCombined }.compactMap(open.spend).min())
        var capped = mixedLine(game)
        capped.maximumSpend = cheapest - 1
        let short = try planner.standingDepartures(capped, from: game.state, catalog: game.catalog)
        #expect(!short.departures.contains { $0.forecast.manifest.isCombined })
        #expect(short.departures.allSatisfy { (short.spend($0) ?? .max) <= capped.maximumSpend })
        #expect(short.decision.rejected.filter { $0.plan.forecast.manifest.isCombined }.allSatisfy {
            if case .overBudget = $0.reason { true } else { $0.reason.funded }
        })
        let single = try #require(short.departures.first)
        let singleCost = try #require(short.spend(single))
        let shortBest = try short.best()
        #expect(singleCost <= capped.maximumSpend && shortBest.spent == singleCost)

        // Protected cash does the same at the same boundaries.
        var funded = mixedLine(game)
        funded.cashReserve = game.state.player.credits - cost
        #expect(try planner.standingDepartures(funded, from: game.state, catalog: game.catalog).departures.contains { same($0, pair) })
        var reserved = mixedLine(game)
        reserved.cashReserve = game.state.player.credits - (cheapest - 1)
        let held = try planner.standingDepartures(reserved, from: game.state, catalog: game.catalog)
        #expect(held.budget == cheapest - 1 && !held.departures.contains { $0.forecast.manifest.isCombined })
        #expect(held.departures.allSatisfy { (held.spend($0) ?? .max) <= held.budget })
        let fallback = try #require(held.departures.first)
        let fallbackCost = try #require(held.spend(fallback))
        let heldBest = try held.best()
        #expect(fallbackCost <= held.budget && heldBest.spent == fallbackCost)

        // An arrival reserve the pair's burn would cut into refuses it.
        let ship = try #require(game.state.player.boardedShip)
        var tank = mixedLine(game)
        tank.fuelReserve = ship.fuelCapacity - pair.forecast.quote.fuelRequired + 1
        let dry = try planner.standingDepartures(tank, from: game.state, catalog: game.catalog)
        #expect(!dry.departures.contains { same($0, pair) || $0.forecast.quote.fuelRequired > ship.fuelCapacity - tank.fuelReserve })
        #expect(dry.decision.rejected.contains { $0.plan.forecast.manifest.isCombined && $0.reason == .fuelReserve })

        // The reserved line flies that priced fallback, within its limits.
        let before = game.state.player.credits
        try game.send(.schedule(.standing(reserved), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(flight.manifest == fallback.forecast.manifest && !flight.manifest.isCombined)
        #expect(game.state.player.credits >= reserved.cashReserve)
        #expect(before - game.state.player.credits == fallbackCost)
    }

    @Test func theCashTargetPausesTheLineAfterTheCombinedLanding() throws {
        var game = try emptied()
        var terms = mixedLine(game, trips: 6)
        let quote = try planner.nextStandingLoad(terms, from: game.state, catalog: game.catalog)
        #expect(quote.plan.forecast.manifest.isCombined)
        let goal = game.state.player.credits + 1
        terms.stopAtCash = goal
        let preview = try planner.standingPreview(terms, from: game.state, catalog: game.catalog)
        #expect(preview.first.plan == quote.plan)
        if case .cashTarget(_, let goal) = preview.next { #expect(goal == terms.stopAtCash) } else { Issue.record("No cash target") }
        try game.send(.schedule(.standing(terms), ship: game.ship))
        try fly(&game)
        let summary = try #require(game.state.orders.standing)
        let receipt = try #require(game.state.ledger.latest)
        #expect(receipt.manifest.isCombined && summary.arrived == 1)
        #expect(summary.end?.reason == .cashTarget(cash: game.state.player.credits, goal: goal))
        #expect(game.state.player.credits >= goal && receipt.realizedNet == quote.plan.forecast.net)
        #expect(game.state.orders.active == nil && game.state.isPaused)
        // Already funded: the same line is refused before any purchase.
        game.reject(.schedule(.standing(terms), ship: game.ship))
    }

    @Test func aHullWithoutSeatsSearchesExactlyAsBeforeAndSeatsAndBagsBindTheParties() throws {
        let mule = try docked("hull.mule", at: ceres)
        #expect(mule.catalog.hulls[ShipHullID(rawValue: "hull.mule")]?.passengerSeats == 0)
        let on = try planner.standingDepartures(mixedLine(mule), from: mule.state, catalog: mule.catalog)
        let off = try planner.standingDepartures(mixedLine(mule, combines: false), from: mule.state, catalog: mule.catalog)
        #expect(on.departures == off.departures && on.decision.rejected == off.decision.rejected)
        #expect(every(on).allSatisfy { $0.cabin == nil })

        // A multi-seat hull pairs parties that fit its seats and its hold.
        var manta = try docked("hull.manta", at: mercury)
        try manta.send(.setPaused(false))
        let ship = try #require(manta.state.player.boardedShip)
        let seats = try #require(manta.catalog.hulls[ship.hull]).passengerSeats
        let search = try planner.standingDepartures(mixedLine(manta), from: manta.state, catalog: manta.catalog)
        let pairs = every(search).filter { $0.forecast.manifest.isCombined }
        #expect(!pairs.isEmpty)
        for plan in pairs {
            let offer = try #require(plan.offer)
            let cabin = try #require(plan.cabin)
            let arrival = GameTime(elapsedSeconds: plan.forecast.quote.arrivalElapsedSeconds)
            #expect(cabin.seats <= seats && plan.forecast.manifest.sealedUnits == cabin.baggage)
            #expect(arrival <= offer.dueAt && arrival <= cabin.dueAt && plan.waitSeconds == 0)
            #expect(StandingOrders.combined(plan.forecast.manifest))
            var loaded = manta.state
            for buy in plan.purchases {
                _ = try loaded.clear(.buy, buy.commodity, buy.quantity, at: mercury, ship: ship.id, catalog: manta.catalog)
            }
            #expect(cabin.baggage <= loaded.passengerBaggageLimit(at: manta.now, catalog: manta.catalog))
        }
        // Here the winner is a party with checked bags beside the job.
        let winner = try #require(search.departures.first)
        let offer = try #require(winner.offer)
        let cabin = try #require(winner.cabin)
        #expect(winner.forecast.manifest.isCombined && cabin.baggage > 0 && cabin.seats > 1)
        let before = manta.state
        try manta.send(.schedule(.standing(mixedLine(manta)), ship: manta.ship))
        let flight = try #require(manta.state.activeJourney)
        #expect(flight.manifest == winner.forecast.manifest && flight.manifest.sealedUnits == cabin.baggage)
        let goods = try #require(manta.catalog.commodities[offer.commodity]?.displayName)
        #expect(manta.state.orders.latest?.message.hasPrefix(
            "Run 1/1 · \(offer.quantity) × \(goods) and \(cabin.seats) passengers to ") == true)
        #expect(before.player.credits - manta.state.player.credits == (try search.best().spent))
        try fly(&manta)
        let receipt = try #require(manta.state.ledger.latest)
        #expect(receipt.id == flight.id && receipt.deliveredContract && !receipt.late)
        #expect(receipt.freightPayment == offer.payout(at: flight.arrivesAt))
        #expect(receipt.passengerFare == cabin.payout(at: flight.arrivesAt))
        #expect(receipt.realizedNet == winner.forecast.net)
        #expect(manta.state.ledger.paidTrips == before.ledger.paidTrips + 1)
        #expect(manta.state.ledger.passengersCarried == before.ledger.passengersCarried + cabin.seats)
        #expect(manta.state.player.boardedShip?.lots.isEmpty == true)
    }

    @Test func theSelectionIsStableAcrossRepeatedSearchesAndAReload() throws {
        let game = try emptied()
        let terms = mixedLine(game, trips: 3)
        let first = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
        let again = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
        #expect(first.departures == again.departures && first.decision.rejected == again.decision.rejected)
        #expect(first.decision.bestFundedNet == again.decision.bestFundedNet)
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
        let reloaded = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved)).state
        let restored = try planner.standingDepartures(terms, from: reloaded.restored(in: game.catalog), catalog: game.catalog)
        #expect(restored.departures == first.departures && restored.decision.rejected == first.decision.rejected)
        // Pairs are a bounded search, and the line flies the first of them.
        let pairs = every(first).filter { $0.forecast.manifest.isCombined }
        #expect(!pairs.isEmpty && pairs.count <= FreightDesk.mixedQuoteLimit)
        #expect(try first.best().plan == first.departures.first)
        var flown = game
        try flown.send(.schedule(.standing(terms), ship: flown.ship))
        #expect(flown.state.activeJourney?.manifest == first.departures.first?.forecast.manifest)
    }

    @Test func thePermissionIsSavedOnlyWhileOnBesideEveryOtherTerm() throws {
        let game = try emptied()
        var terms = StandingOrders(home: ceres, circuitStops: [vesta, mars], work: .mixed, trips: 3, maximumSpend: 6_000,
                                   cashReserve: 200, fuelReserve: 2, minimumNet: 1, waitDays: 60, combinesLoads: true)
        terms.stopAtCash = 99_999
        try terms.validate(in: game.catalog)
        var json = try object(terms)
        #expect(json["combinesLoads"] as? Bool == true && json["stopAtCash"] as? Int == 99_999)
        #expect(json["circuitStops"] as? [String] == [vesta.rawValue, mars.rawValue])
        #expect(try decoded(StandingOrders.self, json) == terms)
        var off = terms
        off.combinesLoads = false
        // Missing, null and false all read as off and save without the key.
        for value: Any? in [nil, NSNull(), false] {
            json["combinesLoads"] = value
            let read = try decoded(StandingOrders.self, json)
            #expect(read == off && read.circuitStops == [vesta, mars] && read.stopAtCash == 99_999)
            #expect(try object(read)["combinesLoads"] == nil)
        }
        // Anything else is not a permission.
        for value: Any in ["true", [true], ["on": true]] {
            json["combinesLoads"] = value
            #expect(throws: DecodingError.self) { try decoded(StandingOrders.self, json) }
        }
    }

    @Test func everyJobTheLineFliesMustBeOrdinaryAloneOrWithParties() throws {
        let game = try emptied()
        let terms = mixedLine(game)
        let pair = try #require(try planner.standingDepartures(terms, from: game.state, catalog: game.catalog).departures.first)
        let manifest = pair.forecast.manifest
        let job = try #require(manifest.contract)
        let party = try #require(manifest.passengers)
        #expect(terms.accepts(manifest, in: game.catalog) && LoadScope.ordinary(job, catalog: game.catalog))
        // The same posting rewritten as a settlement's construction delivery.
        let site = try #require(game.catalog.settlements.values.sorted { $0.id < $1.id }.first).construction
        var posting = try object(job)
        posting["lane"] = try object(site)
        let build = try decoded(FreightOffer.self, posting)
        #expect(game.catalog.construction(for: build.lane) != nil && build.commission == nil && build.eventID == nil)
        #expect(!LoadScope.ordinary(build, catalog: game.catalog))
        #expect(!LoadScope.standing(terms).admits(build, catalog: game.catalog))
        let cargo = [CargoBasis(commodity: build.commodity, quantity: build.quantity, cost: 1,
                                openingQuantity: build.quantity, openingCost: 1)]
        let alone = FlightManifest(cargo: cargo, contract: build, fuelValue: manifest.fuelValue)
        var cabin = try object(party)
        var booking = try #require(cabin["booking"] as? [String: Any])
        booking["origin"] = build.origin.rawValue
        booking["destination"] = build.destination.rawValue
        cabin["booking"] = booking
        let paired = FlightManifest(cargo: cargo, contract: build, passengers: try decoded(PassengerFlight.self, cabin),
                                    fuelValue: manifest.fuelValue)
        #expect(StandingOrders.Work.freight.accepts(alone) && StandingOrders.combined(paired))
        var freight = terms
        freight.work = .freight
        freight.combinesLoads = false
        for (line, flown) in [(freight, alone), (mixedLine(game, combines: false), alone), (terms, alone), (terms, paired)] {
            #expect(!line.accepts(flown, in: game.catalog))
        }
    }

    @Test func aJobDueBeforeThePairCouldLandIsNeverPairedOrFlown() throws {
        var game = try emptied()
        let terms = mixedLine(game)
        let open = try planner.standingDepartures(terms, from: game.state, catalog: game.catalog)
        let pair = try #require(open.departures.first)
        let job = try #require(pair.offer)
        let landing = GameTime(elapsedSeconds: pair.forecast.quote.arrivalElapsedSeconds)
        let day = CoreLoopCommandHandler.gameDaySeconds
        // The same lane re-filed with a shorter deadline and posted on the
        // same day, so the board, the catalog and the posting all agree.
        func repost(_ days: Int) throws -> (offer: FreightOffer, catalog: GameCatalog) {
            var lane = try object(job.originalLane)
            lane["days"] = days
            for key in ["earlyDays", "priorityDays"] { lane[key] = min(days, lane[key] as? Int ?? days) }
            let filed = try decoded(FreightLane.self, lane)
            var catalog = game.catalog
            let index = try #require(catalog.freightLanes.firstIndex { $0.id == job.lane.id })
            catalog.freightLanes[index] = filed
            let offer = try #require(FreightOffer(lane: filed, time: job.postedAt, premiums: job.premiums, demand: job.demand))
            #expect(offer.id == job.id && offer.hasConsistentTerms && offer.hasCurrentTerms(in: catalog))
            #expect(offer.isOpen(at: game.now) && offer.dueAt.elapsedSeconds == job.postedAt.elapsedSeconds + Int64(days) * day)
            return (offer, catalog)
        }
        func search(with posting: (offer: FreightOffer, catalog: GameCatalog)) throws -> StandingSearch {
            var state = game.state
            state.board.offers = state.board.offers.map { $0.id == job.id ? posting.offer : $0 }
            return try planner.standingDepartures(terms, from: state, catalog: posting.catalog)
        }
        func arrival(_ plan: LoadPlan) -> Int64 { plan.forecast.quote.arrivalElapsedSeconds }

        // Re-filed on its original deadline, the posting pairs as before.
        let refiled = try search(with: repost(job.originalLane.days))
        #expect(refiled.departures.first.map { same($0, pair) } == true)

        // Due between the pair's fastest and slowest landings: the posting
        // stays on the board, and only the burns that land in time pair.
        let paired = every(open).filter { $0.forecast.manifest.isCombined && $0.offer?.id == job.id }
        let slowest = try #require(paired.map(arrival).max())
        let fastest = try #require(paired.map(arrival).min())
        let midway = try repost(Int((slowest - 1 - job.postedAt.elapsedSeconds) / day))
        let due = midway.offer.dueAt.elapsedSeconds
        #expect(fastest <= due && due < slowest)
        let some = try search(with: midway)
        let survivors = every(some).filter { $0.forecast.manifest.isCombined && $0.offer?.id == job.id }
        #expect(!survivors.isEmpty && survivors.count < paired.count)
        #expect(survivors.allSatisfy { arrival($0) <= due && arrival($0) <= ($0.cabin?.dueAt.elapsedSeconds ?? 0) })
        #expect(!every(some).contains { $0.offer?.id == job.id && arrival($0) > due })

        // Due a day after posting, before any landing: nothing takes it.
        let tight = try repost(1)
        #expect(tight.offer.dueAt < landing)
        let late = try search(with: tight)
        #expect(!every(late).contains { $0.offer?.id == job.id })
        game.catalog = tight.catalog
        game.state.board.offers = game.state.board.offers.map { $0.id == job.id ? tight.offer : $0 }

        // Approved while paused, the line re-searches at departure.
        try game.send(.setPaused(true))
        try game.send(.schedule(.standing(terms), ship: game.ship))
        try game.send(.setPaused(false))
        // Here the traveler flies alone, logged in the singular.
        let flight = try #require(game.state.activeJourney)
        let fallback = try #require(late.departures.first)
        #expect(flight.manifest == fallback.forecast.manifest && flight.manifest.contract == nil)
        #expect(flight.manifest.passengerCount == 1)
        let port = try #require(game.catalog.stations[vesta]?.displayName)
        let net = try late.best().net
        #expect(game.state.orders.latest?.message == "Run 1/1 · 1 passenger to \(port). Forecast \(net) cr.")
    }

    @Test func aCombiningCircuitKeepsItsTermsAndOrderAcrossAReloadOfEveryStep() throws {
        let start = try emptied()
        var terms = StandingOrders(home: ceres, circuitStops: [vesta, mars], work: .mixed, trips: 3, maximumSpend: 6_000,
                                   cashReserve: 200, fuelReserve: 2, minimumNet: 1, waitDays: 60, combinesLoads: true)
        terms.stopAtCash = start.state.player.credits + 1_000_000
        var foreground = start
        try foreground.send(.schedule(.standing(terms), ship: foreground.ship))
        let first = try #require(foreground.state.activeJourney)
        #expect(first.manifest.isCombined && first.destination == vesta)
        let away = try foreground.sleep()
        var reloaded = foreground

        var flights: [ActiveJourney] = []
        while foreground.state.orders.active != nil {
            try foreground.send(.advanceTime(to: #require(foreground.state.schedule.nextBoundary)))
            if let flight = foreground.state.activeJourney, flights.last?.id != flight.id { flights.append(flight) }
        }
        while reloaded.state.orders.active != nil {
            try reloaded.send(.advanceTime(to: #require(reloaded.state.schedule.nextBoundary)))
            let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: reloaded.state, catalog: reloaded.catalog)
            let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
            #expect(copy.state == reloaded.state)
            reloaded.state = try copy.state.restored(in: reloaded.catalog)
            #expect(reloaded.state.orders.standing?.terms == terms)
        }
        #expect(reloaded.state == foreground.state && away.state == foreground.state)
        let legs = [first] + flights.filter { $0.id != first.id }
        #expect(legs.map(\.destination) == [vesta, mars, ceres])
        #expect(legs.map(\.manifest.isCombined) == [true, true, false])
        let summary = try #require(foreground.state.orders.standing)
        #expect(summary.terms == terms && summary.terms.combinesLoads && summary.terms.circuitStops == [vesta, mars])
        let receipts = foreground.state.ledger.voyages.filter { $0.journey.departedAt >= summary.started }
        #expect(summary.arrived == receipts.count && summary.net == receipts.reduce(0) { $0 + $1.realizedNet })
        #expect(receipts.first { $0.id == first.id }?.manifest.isCombined == true)
    }
}
