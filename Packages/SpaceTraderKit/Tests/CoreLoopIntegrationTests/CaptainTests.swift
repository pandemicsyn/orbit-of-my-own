import Foundation
import GameCore
import GameContent
import GamePersistence
import OrbitalMechanics
import Testing

private let day = CoreLoopCommandHandler.gameDaySeconds
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")
private let mercury = StationID(rawValue: "station.mercury-helios-forge")
private let callisto = StationID(rawValue: "station.callisto-freeport")
private let water = CommodityID(rawValue: "commodity.water")
private let cells = CommodityID(rawValue: "commodity.fuel")
private let ore = CommodityID(rawValue: "commodity.ore")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let packet = ShipID(rawValue: "ship.player.cicada")
private let catalog = GameContent.coreLoop.catalog
private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())

private func model(_ name: String) -> ShipHullID { ShipHullID(rawValue: "hull." + name) }
private func date(_ dayNumber: Int64) -> GameTime { GameTime(elapsedSeconds: day * dayNumber) }
private struct OfflineClock: UnixWallClock {
    var seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

private struct Captain {
    var state = GameContent.coreLoop.initialState

    var sailings: [StationID: PassengerOptions] { planner.starlinerOptions(for: state, catalog: catalog) }
    func quote(_ name: String, trade: ShipID? = nil) throws -> ShipPurchase {
        try state.purchaseQuote(for: model(name), trading: trade, catalog: catalog)
    }

    @discardableResult
    mutating func send(_ command: GameCommand) throws -> [GameEvent] {
        let transition = handler.transition(for: command, from: state, catalog: catalog)
        if case .rejected(let error) = transition.result { throw error }
        state = transition.state
        return transition.events
    }

    func reject(_ command: GameCommand, _ reason: CommandRejectionReason? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
        let transition = handler.transition(for: command, from: state, catalog: catalog)
        guard case .rejected(let error) = transition.result else {
            Issue.record("Command should have failed", sourceLocation: sourceLocation)
            return
        }
        if let reason { #expect(error.reason == reason, sourceLocation: sourceLocation) }
        #expect(transition.state == state, sourceLocation: sourceLocation)
        #expect(transition.events.isEmpty, sourceLocation: sourceLocation)
    }

    mutating func reload(away: Int64 = 0) throws {
        let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: state)
        let data = try JSONEncoder().encode(envelope)
        let saved = try JSONDecoder().decode(SaveEnvelope.self, from: data)
        #expect(envelope == saved)
        let report = try OfflineReconciler(clock: OfflineClock(seconds: away)).reconcile(
            saved, catalog: catalog, commandHandler: handler
        )
        state = report.state
    }

    mutating func sail(_ port: StationID) throws {
        let quote = try #require(sailings[port]?.cheapest)
        try send(.book(quote))
        try send(.advanceTime(to: quote.arrival))
    }

    mutating func deliverOpeningPair(fillTank: Bool = false) throws {
        try send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: packet))
        try send(.buy(commodity: water, quantity: 8, station: ceres, ship: packet))
        for target in [mars, earth] {
            let work = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false, profiles: [.economy])
            let plan = try #require(work.jobs.first { $0.offer.destination == target }?.best)
            let origin = try #require(state.player.currentStation)
            for item in plan.purchases {
                try send(.buy(commodity: item.commodity, quantity: item.quantity, station: origin, ship: packet))
            }
            if fillTank && origin == mars, let ship = state.player.boardedShip {
                try send(.refuel(units: ship.fuelCapacity - ship.fuel, station: origin, ship: packet))
            } else if plan.forecast.fuelToBuy > 0 {
                try send(.refuel(units: plan.forecast.fuelToBuy, station: origin, ship: packet))
            }
            let offer = try #require(plan.offer)
            try send(.signAndDepart(offer: offer.id, burnProfile: .economy, ship: packet))
            #expect(state.activeJourney?.manifest.contract == offer)
            try arrive()
        }
        #expect(state.ledger.completedJobs == 2)
    }

    mutating func arrive() throws {
        let trip = try #require(state.activeJourney)
        try send(.advanceTime(to: trip.arrivesAt))
    }
}

struct CaptainTests {
    @Test func localDealerTradeAndDuplicateProtection() throws {
        var run = Captain()
        run.state.player.currentStation = mars
        let mule = try #require(catalog.hulls[model("mule")])
        run.state.player.credits = mule.price - 2_100 + 474
        #expect(throws: CommandRejection.self) { try run.quote("swift") }
        #expect(throws: CommandRejection.self) { try run.quote("mule", trade: packet) }
        run.reject(.purchase(try run.quote("mule")), .insufficientCredits)
        run.state.player.ownedShips[packet]?.lots = []
        let trade = try run.quote("mule", trade: packet)
        #expect(trade.allowance == 2_100 && trade.payment == mule.price - 2_100 && trade.balance == 474)
        try run.send(.purchase(trade))
        try run.reload()
        #expect(run.state.player.ownedShips.count == 1)
        #expect(run.state.player.ownedShips[packet] == nil)
        #expect(run.state.player.activeShip == trade.ship.id)
        #expect(run.state.player.boardedShip?.fuel == 88)
        #expect(run.state.player.credits == 474)
        #expect(run.state.ledger.cash.change == -trade.payment)
        run.reject(.purchase(trade))
        run.reject(.board(ship: packet))
        run.state.player.credits = 100_000
        let next = try run.quote("mule")
        try run.send(.purchase(next))
        run.reject(.purchase(next), .staleQuote)
        #expect(next.ship.id != trade.ship.id)
        #expect(run.state.player.ownedShips[trade.ship.id]?.berth == mars)
        #expect(run.state.player.ownedShips.count == 2)
        var invalid = run
        invalid.state.player.ownedShips[next.ship.id]?.berth = mars
        invalid.reject(.advanceTime(to: date(13)), .invalidState)
    }

    @Test func tradingDownPaysTheDifferenceOnceAndNeverDuplicatesFuel() throws {
        var run = Captain()
        let massif = try #require(catalog.hulls[model("massif")])
        run.state.player.credits = massif.price
        let first = try run.quote("massif")
        try run.send(.purchase(first))
        #expect(run.state.player.credits == 0)
        let small = try run.quote("cicada", trade: first.ship.id)
        let surplus = massif.tradeValue - small.price
        #expect(surplus > 0 && small.payment == -surplus)
        try run.send(.purchase(small))
        try run.reload()
        #expect(run.state.player.credits == surplus)
        #expect(run.state.player.ownedShips.count == 2)
        #expect(run.state.player.ownedShips[first.ship.id] == nil)
        #expect(run.state.player.boardedShip?.fuel == 80)
        #expect(run.state.player.ownedShips[packet]?.fuel == 68)
        #expect(run.state.ledger.cash.change == surplus - massif.price)
        run.reject(.purchase(small))
        #expect(run.state.player.credits == surplus)
    }

    @Test(arguments: [false, true])
    func twoSignedDeliveriesFundARefitButCannotBuyASmallFreighter(fillTank: Bool) throws {
        var run = Captain()
        try run.deliverOpeningPair(fillTank: fillTank)
        let deal = try run.quote("mule", trade: packet)
        #expect(run.state.player.credits == (fillTank ? 3_368 : 3_885))
        #expect(!deal.affordable)
        run.reject(.purchase(deal), .insufficientCredits)
        let cost = try run.state.refitCost(.auxiliaryTank, ship: packet, catalog: catalog)
        #expect(cost > 0 && cost < run.state.player.credits)
    }

    @Test func personalShipsKeepFuelLotsAndArrivalSalesAcrossOtherVoyages() throws {
        var run = Captain()
        run.state.player.credits = 40_000
        try run.send(.depart(destination: mars, burnProfile: .economy, ship: packet))
        try run.arrive()
        let first = try #require(run.state.dockedReceipt)
        try run.send(.refuel(units: 3, station: mars, ship: packet))
        let saved = try #require(run.state.player.boardedShip)
        let new = try run.quote("mule")
        try run.send(.purchase(new))
        run.reject(.sellArrivalCargo(journey: first.id), .wrongStation)
        try run.send(.depart(destination: earth, burnProfile: .economy, ship: new.ship.id))
        #expect(run.state.activeJourney?.manifest.fuelPurchases == 0)
        run.reject(.board(ship: packet))
        try run.arrive()
        let second = try #require(run.state.dockedReceipt)
        run.reject(.board(ship: packet), .wrongStation)
        try run.sail(mars)
        try run.reload()
        #expect(run.state.player.activeShip == nil)
        #expect(run.state.player.ownedShips[packet]?.berth == mars)
        #expect(run.state.player.ownedShips[new.ship.id]?.berth == earth)
        try run.send(.board(ship: packet))
        #expect(run.state.player.boardedShip == saved)
        #expect(run.state.dockedReceipt == first)
        try run.send(.sellArrivalCargo(journey: first.id))
        #expect(run.state.dockedReceipt?.remaining.isEmpty == true)
        #expect(run.state.ledger.latest == second)
        #expect(run.state.player.boardedShip?.lots.isEmpty == true)
        #expect(run.state.player.boardedShip?.fuelPurchasesAtPort == 33)
        #expect(run.state.ledger.cash.change == run.state.player.credits - 40_000)
    }

    @Test func futureWorkUsesTheFareAndTheActualParkedHold() throws {
        var run = Captain()
        run.state.player.credits = 40_000
        // Keep the opening machinery and water aboard while visiting Mars.
        try run.sail(mars)
        let newShip = try run.quote("mule")
        try run.send(.purchase(newShip))
        let before = run.state
        let home = try #require(run.sailings[ceres]?.cheapest)
        #expect(planner.workAtBerth(for: newShip.ship.id, after: home, state: before, catalog: catalog) == nil)
        let work = try #require(planner.workAtBerth(for: packet, after: home, state: before, catalog: catalog))
        #expect(work.forecast.quote.departureElapsedSeconds >= home.arrival.elapsedSeconds)
        if let job = work.offer { #expect(job.postedAt == home.arrival) }
        #expect(work.forecast.net > 0)
        #expect(run.state == before)
        try run.send(.book(home))
        try run.send(.advanceTime(to: home.arrival))
        try run.send(.board(ship: packet))
        let desk = FreightDesk(state: run.state, catalog: catalog, planner: planner)
        #expect(run.state.player.credits == before.player.credits - home.charge)
        #expect(desk.singleLoads().contains(work))
        #expect(planner.workAtBerth(for: packet, after: home, state: run.state, catalog: catalog) == nil)
    }

    @Test func fareCanSpendTheWalletWhileTheParkedCargoFundsTheNextTrip() throws {
        var run = Captain()
        try run.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: packet))
        try run.send(.buy(commodity: water, quantity: 10, station: ceres, ship: packet))
        try run.sail(mars)
        run.state.player.credits = 150
        let home = try #require(run.sailings[ceres]?.cheapest)
        #expect(home.balance == 0 && !home.standby)
        var spotOnly = catalog
        spotOnly.freightLanes = []
        let trip = try #require(planner.workAtBerth(for: packet, after: home, state: run.state, catalog: spotOnly))
        #expect(trip.purchases.isEmpty)
        #expect(trip.forecast.fuelToBuy == 0)
        #expect(trip.forecast.manifest.quantity == 12)
        #expect(trip.forecast.net > 0)
        try run.sail(ceres)
        try run.send(.board(ship: packet))
        try run.send(.advanceTime(to: GameTime(elapsedSeconds: trip.forecast.quote.departureElapsedSeconds)))
        try run.send(.depart(destination: trip.destination, burnProfile: trip.forecast.quote.burnProfile, ship: packet))
        try run.arrive()
        let receipt = try #require(run.state.dockedReceipt)
        try run.send(.sellArrivalCargo(journey: receipt.id))
        #expect(run.state.dockedReceipt?.realizedNet == trip.forecast.net)
    }

    @Test func anUnsoldManifestSurvivesAFullHistoryOnAnotherShip() throws {
        var run = Captain()
        run.state.player.credits = 100_000
        try run.send(.depart(destination: mars, burnProfile: .economy, ship: packet))
        try run.arrive()
        let original = try #require(run.state.dockedReceipt)
        let terms = try run.quote("mule")
        try run.send(.purchase(terms))
        for leg in 0..<14 {
            let ship = try #require(run.state.player.boardedShip)
            let port = try #require(run.state.player.currentStation)
            if ship.fuel < ship.fuelCapacity {
                try run.send(.refuel(units: ship.fuelCapacity - ship.fuel, station: port, ship: ship.id))
            }
            let destination = leg.isMultiple(of: 2) ? earth : mars
            let route = try #require(planner.routes(
                from: run.state, to: destination, catalog: catalog, profiles: [.economy]
            ).first)
            try run.send(.advanceTime(to: GameTime(elapsedSeconds: route.departureElapsedSeconds)))
            try run.send(.depart(destination: destination, burnProfile: .economy, ship: ship.id))
            try run.arrive()
        }
        try run.reload()
        #expect(run.state.ledger.voyages.count == 13)
        #expect(run.state.ledger.lastVoyage(of: packet) == original)
        try run.send(.board(ship: packet))
        try run.send(.sellArrivalCargo(journey: original.id))
        #expect(run.state.player.boardedShip?.lots.isEmpty == true)
        #expect(run.state.dockedReceipt?.remaining.isEmpty == true)
        run.reject(.sellArrivalCargo(journey: original.id))
    }

    @Test func parkingIsFreeAndCutsOffAllRemoteCommands() throws {
        var run = Captain()
        let original = run.state
        try run.send(.park(ship: packet))
        try run.reload()
        #expect(run.state.player.boardedShip == nil)
        #expect(run.state.player.ownedShips[packet]?.berth == ceres)
        #expect(run.state.maximumOrder(.buy, for: water, catalog: catalog) == 0)
        #expect(planner.departureAssistance(for: run.state, catalog: catalog) == nil)
        #expect(planner.routes(from: run.state, to: mars, catalog: catalog).isEmpty)
        run.reject(.sell(commodity: water, quantity: 1, station: ceres, ship: packet))
        run.reject(.buy(commodity: water, quantity: 1, station: ceres, ship: packet))
        run.reject(.surrender(commodity: water, quantity: 1, station: ceres, ship: packet))
        run.reject(.refuel(units: 2, station: ceres, ship: packet))
        run.reject(.refit(.auxiliaryTank, ship: packet))
        run.reject(.depart(destination: mars, burnProfile: .economy, ship: packet))
        run.reject(.sponsoredDeparture(destination: mars, waitUntil: nil, ship: packet))
        try run.send(.board(ship: packet))
        #expect(run.state == original)
    }
}

struct StarlinerTests {
    @Test func dayTwelveExampleAndEntirePublishedTimetable() throws {
        let run = Captain()
        let sample = try #require(run.sailings[mars]?.cheapest)
        #expect(sample.charge == 150)
        #expect(sample.departure == date(60))
        #expect(sample.arrival.elapsedSeconds == 9_247_876)
        #expect(sample.balance == 1_450)
        var count = 0
        var peak = 0
        for line in catalog.starliners {
            for origin in [line.a, line.b] {
                for d in stride(from: line.intervalDays, through: 3_650, by: line.intervalDays) {
                    let leg = try #require(planner.sailing(on: line, from: origin, at: date(Int64(d)), catalog: catalog))
                    #expect(leg.destination == line.otherEnd(from: origin))
                    #expect(leg.flight.burnProfile == .standard)
                    #expect(leg.flight.nextEfficientDepartureElapsedSeconds == nil)
                    peak = max(peak, leg.flight.fuelRequired)
                    count += 1
                }
            }
        }
        #expect(count == 1_384)
        #expect(peak == 167)
    }

    @Test func bookExactlyOnceAndStepOffWithNoShipOrFreightIncome() throws {
        var run = Captain()
        let original = run.state
        let ticket = try #require(run.sailings[mars]?.cheapest)
        try run.send(.book(ticket))
        run.reject(.book(ticket))
        #expect(run.state.player.activeShip == nil && run.state.player.currentStation == nil)
        #expect(run.state.player.location(of: packet) == ceres)
        #expect(run.state.player.credits == 1_450)
        #expect(run.state.ledger.cash.fares == 150)
        #expect(run.state.ledger.paidTrips == 0)
        #expect(run.sailings.isEmpty)
        try run.send(.advanceTime(to: ticket.departure))
        run.reject(.cancelPassage(ticket: ticket.id), .alreadyDeparted)
        try run.reload(away: 25)
        #expect(run.state.currentTime == ticket.departure.addingDays(25))
        #expect(run.state.passage?.ticket == ticket)
        let events = try run.send(.advanceTime(to: ticket.arrival))
        #expect(events == [.passengerArrived(ticket: ticket.id, destination: mars, arrivedAt: ticket.arrival)])
        let replay = try run.send(.advanceTime(to: ticket.arrival))
        #expect(replay.isEmpty)
        #expect(run.state.passage == nil)
        #expect(run.state.player.activeShip == nil && run.state.player.currentStation == mars)
        #expect(run.state.player.ownedShips[packet]?.lots == original.player.ownedShips[packet]?.lots)
        #expect(run.state.ledger.voyages.isEmpty && run.state.ledger.completedJobs == 0)
        #expect(run.state.ledger.tickets.count == 1)
        #expect(run.state.ledger.cash.change == -150)
        #expect(run.state.markets != original.markets)
        #expect(run.state.board.postedAt == ticket.arrival)
        run.reject(.cancelPassage(ticket: ticket.id))
        run.reject(.board(ship: packet))
        run.state.player.credits = try #require(catalog.hulls[model("mule")]).price + 100
        let mule = try run.quote("mule")
        try run.send(.purchase(mule))
        #expect(run.state.player.activeShip == mule.ship.id)
        #expect(run.state.player.ownedShips[packet]?.berth == ceres)
    }

    @Test func inconsistentPaidPassageIsRejectedEvenAtTheSameWallTime() throws {
        var run = Captain()
        let ticket = try #require(run.sailings[callisto]?.cheapest)
        try run.send(.book(ticket))
        let paid = run.state
        run.state.player.ownedShips[packet]?.berth = mars
        run.reject(.cancelPassage(ticket: ticket.id), .invalidState)
        #expect(throws: OfflineReconciliationError.self) { try run.reload() }
        run.state = paid
        run.state.player.credits += 1
        #expect(throws: OfflineReconciliationError.self) { try run.reload(away: 10) }
        run.state = paid
        // A damaged connection index must never reach the on-screen clock.
        var data = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(paid)) as? [String: Any])
        var trip = try #require(data["passage"] as? [String: Any])
        trip["legIndex"] = 99
        data["passage"] = trip
        run.state = try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: data))
        #expect(throws: OfflineReconciliationError.self) { try run.reload() }
    }

    @Test func gateCutoffRefundAndStaleQuote() throws {
        var run = Captain()
        let ticket = try #require(run.sailings[mars]?.cheapest)
        var control = run
        try run.send(.book(ticket))
        let lastSecond = GameTime(elapsedSeconds: ticket.departure.elapsedSeconds - 1)
        try run.send(.advanceTime(to: lastSecond))
        try control.send(.advanceTime(to: lastSecond))
        try run.reload()
        try run.send(.cancelPassage(ticket: ticket.id))
        #expect(run.state.ledger.tickets.first?.refunded == true)
        #expect(run.state.ledger.cash == control.state.ledger.cash)
        #expect(run.state.player == control.state.player)
        #expect(run.state.board == control.state.board)
        #expect(run.state.markets == control.state.markets)
        run.reject(.cancelPassage(ticket: ticket.id))
        run.reject(.book(ticket), .staleQuote)
        try control.send(.advanceTime(to: ticket.departure))
        control.reject(.book(ticket), .staleQuote)
        let next = try #require(control.sailings[mars]?.cheapest)
        #expect(next.departure > ticket.departure)
    }

    @Test func multiLegCheckpointAtEveryBoundaryMatchesOneAdvance() throws {
        var run = Captain()
        run.state.player.currentStation = mercury
        run.state.board = .posted(for: run.state, catalog: catalog)
        let ticket = try #require(run.sailings[callisto]?.cheapest)
        #expect(ticket.legs.count == 4)
        #expect(ticket.charge == 570)
        try run.send(.book(ticket))
        var whole = run
        for (index, leg) in ticket.legs.enumerated() {
            if index > 0 {
                let previous = ticket.legs[index - 1]
                #expect(leg.departure.elapsedSeconds - previous.arrival.elapsedSeconds >= day)
                run.reject(.cancelPassage(ticket: ticket.id), .alreadyDeparted)
            }
            try run.send(.advanceTime(to: leg.departure))
            #expect(run.state.passage?.legIndex == index)
            #expect(run.state.passage?.leg == leg)
            try run.reload()
            try run.send(.advanceTime(to: leg.arrival))
            #expect(run.state.player.credits == 1_030)
            try run.reload()
        }
        try whole.send(.advanceTime(to: ticket.arrival))
        #expect(run.state == whole.state)
        #expect(run.state.player.currentStation == callisto)
        #expect(run.state.player.location(of: packet) == mercury)
        #expect(run.state.ledger.cash.change == -570)
    }

    @Test(arguments: [0, 11, 149, 150])
    func standbyReturnsToAnOwnedBerthOnlyAndCannotBeCashedOut(_ remaining: Int) throws {
        var run = Captain()
        run.state.player.credits = 150 + remaining
        try run.sail(mars)
        let options = run.sailings
        let home = try #require(options[ceres]?.cheapest)
        #expect(home.standby == (remaining < 150))
        #expect(home.charge == remaining)
        #expect(home.regularFare == 150)
        #expect(options[earth]?.cheapest.standby == false)
        try run.send(.book(home))
        #expect(run.state.player.credits == 0)
        try run.send(.cancelPassage(ticket: home.id))
        #expect(run.state.player.credits == remaining)
        #expect(run.state.player.activeShip == nil)
        try run.sail(ceres)
        #expect(run.state.player.credits == 0)
        #expect(run.sailings.values.allSatisfy { !$0.cheapest.standby })
        try run.send(.board(ship: packet))
        #expect(run.state.player.activeShip == packet)
    }

    @Test func routesIncludeOvertakingAndAlternateFares() throws {
        var run = Captain()
        var alternatives = 0
        for d in stride(from: 12, through: 3_650, by: 90) {
            run.state.currentTime = date(Int64(d))
            for port in catalog.stations.keys {
                run.state.player.currentStation = port
                let options = run.sailings
                #expect(options.count == catalog.stations.count - 1)
                for (destination, journeys) in options {
                    #expect(journeys.earliest.arrival <= journeys.cheapest.arrival)
                    #expect(journeys.cheapest.regularFare <= journeys.earliest.regularFare)
                    if journeys.choices.count > 1 { alternatives += 1 }
                    guard let direct = catalog.starliners.first(where: { $0.otherEnd(from: port) == destination }) else { continue }
                    let first = date(Int64((d / direct.intervalDays + 1) * direct.intervalDays))
                    let leg = try #require(planner.sailing(on: direct, from: port, at: first, catalog: catalog))
                    #expect(journeys.earliest.arrival <= leg.arrival)
                }
            }
        }
        #expect(alternatives > 0)

        // With faster engines the regular timetable can be entirely ordered.
        // Give the first sailing a delay so we still exercise overtaking.
        struct Delayed: TransferQuoting {
            func quote(for request: TransferRequest) -> TransferQuote {
                var result = DeterministicTransferCalculator().quote(for: request)
                if request.departureElapsedSeconds == 60 * day {
                    result.flightDurationSeconds += 120 * day
                    result.arrivalElapsedSeconds += 120 * day
                }
                return result
            }
        }
        let delayed = GameTransferPlanner(transferQuoting: Delayed())
        let options = try #require(delayed.starlinerOptions(for: Captain().state, catalog: catalog)[mars])
        #expect(options.cheapest.departure == date(120))
        #expect(options.cheapest.arrival < date(180))
    }
}

struct HullTests {
    @Test func fullHoldAfterABuyerClosesCanFindAnotherBidWithoutANewPurchase() throws {
        var run = Captain()
        let hull = try #require(catalog.hulls[model("gantry")])
        run.state.player.currentStation = venus
        run.state.player.credits = 50_000
        var ship = hull.stockShip(id: packet, serial: 1)
        ship.lots = [CargoLot(commodity: machinery, quantity: 24, unitCost: 550)]
        ship.fuel = 0
        run.state.player.ownedShips[packet] = ship
        run.state.board = .posted(for: run.state, catalog: catalog)
        #expect(catalog.availableVolume(on: ship) == 0)
        let desk = FreightDesk(state: run.state, catalog: catalog, planner: planner)
        let bid = try #require(desk.recommendations.first)
        #expect(bid.purchases.isEmpty && bid.offer == nil && bid.forecast.net < 0)
        #expect(bid.forecast.unsold == 0 && bid.forecast.fuelToBuy > 0)
        #expect(bid.forecast.net == desk.singleLoads().filter { $0.waitSeconds == 0 }.map(\.forecast.net).max())
        try run.send(.refuel(units: bid.forecast.fuelToBuy, station: venus, ship: packet))
        try run.send(.depart(destination: bid.destination, burnProfile: bid.forecast.quote.burnProfile, ship: packet))
        try run.arrive()
        let flight = try #require(run.state.ledger.latest)
        try run.send(.sellArrivalCargo(journey: flight.id))
        #expect(run.state.ledger.latest?.realizedNet == bid.forecast.net)
        #expect(run.state.player.boardedShip?.lots.isEmpty == true)
        #expect(run.state.ledger.paidTrips == 1)
    }

    @Test func anIntermediateLotFitsEitherCargoUpgrade() throws {
        let examples: [(String, ShipSystem, FreightLaneID, FreightLaneID)] = [
            ("mule", .stacker, "drill-batteries", "rail-stock"),
            ("caravel", .stacker, "festival-kitchens", "shipyard-power"),
            ("gantry", .saddle, "cloud-compressors", "aquifer-recharge")
        ]
        for (name, frame, outbound, inbound) in examples {
            let hull = try #require(catalog.hulls[model(name)])
            let ship = hull.stockShip(id: packet, serial: 1)
            let there = try #require(catalog.freightLanes.first { $0.id == outbound })
            let back = try #require(catalog.freightLanes.first { $0.id == inbound })
            #expect(there.origin == back.destination && there.destination == back.origin)
            for lane in [there, back] {
                #expect(!catalog.canHaul(lane, on: ship))
                #expect(catalog.canHaul(lane, on: ship.configured(with: .freightRack)))
                #expect(catalog.canHaul(lane, on: ship.configured(system: frame)))
            }
        }
    }

    @Test func fullFreightKitsWinContractsByVolume() throws {
        let examples: [(String, ShipTier, ShipSystem, Int, FreightLaneID)] = [
            ("mule", .small, .stacker, 60, "tunnel-pumps"),
            ("caravel", .medium, .stacker, 96, "condenser-towers"),
            ("yoke", .medium, .saddle, 100, "lift.excavators"),
            ("gantry", .large, .saddle, 124, "bore-train"),
            ("massif", .epic, .saddle, 268, "pit-expansion")
        ]
        for (name, tier, frame, capacity, id) in examples {
            let hull = try #require(catalog.hulls[model(name)])
            let job = try #require(catalog.freightLanes.first { $0.id == id })
            let stock = hull.stockShip(id: packet, serial: 1)
            #expect(hull.tier == tier && hull.systems.contains(frame))
            #expect(!catalog.canHaul(job, on: stock))
            #expect(!catalog.canHaul(job, on: stock.configured(with: .freightRack)))
            #expect(!catalog.canHaul(job, on: stock.configured(system: frame)))
            let fitted = stock.configured(system: frame).configured(with: .freightRack)
            #expect(fitted.cargoCapacity == capacity)
            #expect(catalog.canHaul(job, on: fitted))
        }
    }

    @Test func everyPriceBandHasStockAndServiceDoesNotSwallowTheHullPrice() throws {
        var lastPrice = 0, lastRigging = -1
        for tier in ShipTier.allCases {
            let stock = catalog.hullsByPrice.filter { $0.tier == tier }
            let cheapest = try #require(stock.first)
            #expect(cheapest.price > lastPrice)
            #expect(tier.systemRigging + tier.utilityRigging > lastRigging)
            for hull in stock {
                let overhaul = hull.serviceCost(at: ShipWear.floor)
                #expect(overhaul > 0 && overhaul <= 5_000)
                #expect(hull.tradeValue(at: ShipWear.floor) + overhaul > hull.tradeValue)
            }
            lastPrice = try #require(stock.last).price
            lastRigging = tier.systemRigging + tier.utilityRigging
        }
    }

    @Test func everyDealerStocksAReachableShipAndEachModelHasWork() throws {
        let launchModels = ["cicada", "pipit", "petrel", "yoke", "mule", "swift", "skiff", "caravel", "gantry", "sounding", "massif",
                            "tern", "manta", "narwhal", "leviathan"]
        #expect(Set(launchModels.map(model)).isSubset(of: catalog.hulls.keys))
        #expect(Set(catalog.hulls.values.map(\.builder)) == Set(Shipbuilder.factoryBuilders))
        #expect(catalog.starliners.count == 10)
        var accessible = Set<String>()
        for hull in catalog.hulls.values {
            #expect(!hull.dealers.isEmpty && hull.dealers.count < catalog.stations.count)
            #expect(AssetManifest.all.contains(AssetID(rawValue: hull.asset)))
            for dealer in hull.dealers {
                var run = Captain()
                run.state.player.credits = hull.price + 20_000
                run.state.player.currentStation = dealer
                run.state.board = .posted(for: run.state, catalog: catalog)
                let sale = try run.state.purchaseQuote(for: hull.id, catalog: catalog)
                try run.send(.purchase(sale))
                let desk = FreightDesk(state: run.state, catalog: catalog, planner: planner)
                let jobs = desk.jobs.compactMap(\.best)
                for job in jobs where job.affordable && job.forecast.net > 0 {
                    if let offer = job.offer { accessible.insert(offer.lane.name) }
                }
                #expect(!desk.flights.isEmpty, "\(hull.displayName) at \(dealer.rawValue)")
                #expect(desk.flights.allSatisfy { hull.burns.contains($0.burnProfile) })
                run.state.player.credits = 0
                run.state.player.ownedShips[sale.ship.id]?.fuel = 0
                let aid = try #require(planner.sponsorship(for: run.state, catalog: catalog))
                try run.send(.sponsoredDeparture(destination: aid.destination, waitUntil: aid.waitUntil, ship: sale.ship.id))
                try run.arrive()
                #expect(run.state.player.credits == 120)
                #expect(run.state.player.boardedShip?.fuel == 0)
            }
        }
        #expect(accessible.contains("Arcadia refineries"))
        #expect(accessible.contains("Jovian cell train"))
        #expect(accessible.contains("Outer grid supply"))
        #expect(accessible.contains("Fresh greens"))
        #expect(accessible.contains("Cloud post") || accessible.contains("Arcadia dispatches"))
    }

    @Test func bulkWarehousesAndGeneralHoldAreIndependent() throws {
        for (name, port, commodity, capacity) in [("massif", ceres, ore, 216), ("sounding", callisto, cells, 36)] {
            var run = Captain()
            run.state.player.credits = try #require(catalog.hulls[model(name)]).price + 20_000
            run.state.player.currentStation = port
            let terms = try run.quote(name)
            try run.send(.purchase(terms))
            let id = terms.ship.id
            #expect(run.state.maximumOrder(.buy, for: water, catalog: catalog) == 12)
            run.reject(.buy(commodity: water, quantity: 13, station: port, ship: id), .cargoFull)
            try run.send(.buy(commodity: water, quantity: 12, station: port, ship: id))
            #expect(run.state.maximumOrder(.buy, for: commodity, catalog: catalog) == capacity)
            try run.send(.buy(commodity: commodity, quantity: capacity, station: port, ship: id))
            let ship = try #require(run.state.player.boardedShip)
            #expect(catalog.cargoUnitsUsed(by: ship) == capacity + 24)
            #expect(ship.fuel == ship.fuelCapacity)
            #expect(catalog.availableVolume(on: ship) == 0)
            if name == "massif" {
                run.reject(.depart(destination: mars, burnProfile: .standard, ship: id), .unavailableRoute)
                run.reject(.depart(destination: mars, burnProfile: .express, ship: id), .unavailableRoute)
            }
            try run.reload()
        }
    }

    @Test func preparedMountsStayWithTheSerialAcrossBuyback() throws {
        var run = Captain()
        try run.deliverOpeningPair()
        run.state.player.credits = 100_000
        let sale = try run.quote("mule")
        try run.send(.purchase(sale))
        let id = sale.ship.id
        let frame = try run.state.systemQuote(.stacker, for: id, catalog: catalog)
        #expect(frame.cost == ShipSystem.stacker.spec.price + ShipTier.small.systemRigging)
        try run.send(.install(frame))
        try run.send(.refit(.auxiliaryTank, ship: id))
        let swap = try run.quote("swift", trade: id)
        try run.send(.purchase(swap))
        try run.reload()
        let buyback = try run.state.purchaseQuote(listing: id, trading: swap.ship.id, catalog: catalog)
        try run.send(.purchase(buyback))
        #expect(run.state.player.boardedShip?.installedModules.isEmpty == true)
        let reinstall = try run.state.systemQuote(.stacker, for: id, catalog: catalog)
        #expect(reinstall.cost == 0)
        #expect(try run.state.refitCost(.auxiliaryTank, ship: id, catalog: catalog) == 0)
        let spent = run.state.ledger.cash.fittings
        try run.send(.install(reinstall))
        try run.send(.refit(.auxiliaryTank, ship: id))
        #expect(run.state.ledger.cash.fittings == spent)
        #expect(run.state.player.stored(.auxiliaryTank, at: earth) == 0)
        #expect(run.state.player.storedSystem(.stacker, at: earth) == 0)
    }

    @Test func fittingsStayLocalAndCannotBeClonedByTradeOrBoarding() throws {
        var run = Captain()
        try run.deliverOpeningPair()
        run.state.player.credits = 100_000
        try run.send(.refit(.auxiliaryTank, ship: packet))
        let system = try run.state.systemQuote(.stacker, for: packet, catalog: catalog)
        try run.send(.install(system))
        #expect(run.state.player.boardedShip?.fuelCapacity == 98)
        #expect(run.state.player.boardedShip?.cargoCapacity == 32)
        let purchase = try run.quote("mule", trade: packet)
        #expect(purchase.storedSystem == .stacker)
        #expect(purchase.stored == .auxiliaryTank)
        try run.send(.purchase(purchase))
        #expect(run.state.player.stored(.auxiliaryTank, at: earth) == 1)
        #expect(run.state.player.storedSystem(.stacker, at: earth) == 1)
        let parked = try #require(run.state.usedShips(at: earth, catalog: catalog).first { $0.id == packet })
        #expect(parked.ship.installedModules.isEmpty && parked.ship.fuelCapacity == 80 && parked.ship.cargoCapacity == 24)
        let id = purchase.ship.id
        #expect(try run.state.refitCost(.auxiliaryTank, ship: id, catalog: catalog) == ShipTier.small.utilityRigging)
        let stacker = try run.state.systemQuote(.stacker, for: id, catalog: catalog)
        #expect(stacker.cost == ShipTier.small.systemRigging)
        try run.send(.install(stacker))
        #expect(run.state.player.storedSystem(.stacker, at: earth) == 0)
        try run.send(.install(run.state.systemQuote(nil, for: id, catalog: catalog)))
        try run.reload()
        #expect(try run.state.systemQuote(.stacker, for: id, catalog: catalog).cost == 0)
        try run.send(.refit(.auxiliaryTank, ship: id))
        #expect(run.state.player.boardedShip?.cargoCapacity == 36)
        #expect(run.state.player.boardedShip?.fuelCapacity == 106)
        #expect(run.state.player.stored(.auxiliaryTank, at: earth) == 0)
        let another = try run.quote("swift")
        try run.send(.purchase(another))
        #expect(try run.state.refitCost(.auxiliaryTank, ship: another.ship.id, catalog: catalog) == UtilityFitting.price + ShipTier.small.utilityRigging)
        try run.send(.board(ship: id))
        try run.send(.refit(nil, ship: id))
        try run.reload()
        #expect(try run.state.refitCost(.auxiliaryTank, ship: id, catalog: catalog) == 0)
        try run.sail(mars)
        let replacement = try run.quote("mule")
        try run.send(.purchase(replacement))
        try run.reload()
        #expect(try run.state.refitCost(.auxiliaryTank, ship: replacement.ship.id, catalog: catalog) == UtilityFitting.price + ShipTier.small.utilityRigging)
        #expect(run.state.player.stored(.auxiliaryTank, at: earth) == 1)
    }

    @Test func dealerTrialMatchesLoadedDepartureAndMovingIntercept() throws {
        let names = ["cicada", "pipit", "petrel", "yoke", "swift", "mule", "caravel", "gantry", "sounding", "massif", "skiff"]
        for name in names {
            let hull = try #require(catalog.hulls[model(name)])
            let port = try #require(hull.dealers.first)
            let to = port == mars ? earth : mars
            let cargo = hull.bay?.commodity ?? ore
            var run = Captain()
            run.state.player.credits = hull.price + 100_000
            run.state.player.currentStation = port
            run.state.board = .posted(for: run.state, catalog: catalog)
            let before = run.state
            let trial = try #require(run.state.dealerTrial(
                hull, at: port, to: to, loading: cargo, burn: .economy, catalog: catalog, planner: planner
            ))
            #expect(before == run.state)
            #expect(trial.full.fuelRequired > trial.empty.fuelRequired)
            guard let estimate = trial.forecast else { continue }
            let terms = try run.quote(name)
            try run.send(.purchase(terms))
            try run.send(.buy(commodity: cargo, quantity: trial.quantity, station: port, ship: terms.ship.id))
            try run.send(.advanceTime(to: GameTime(elapsedSeconds: trial.full.departureElapsedSeconds)))
            if let offer = estimate.manifest.contract {
                try run.send(.signAndDepart(offer: offer.id, burnProfile: .economy, ship: terms.ship.id))
            } else {
                try run.send(.depart(destination: to, burnProfile: .economy, ship: terms.ship.id))
            }
            let journey = try #require(run.state.activeJourney)
            #expect(journey.arrivesAt.elapsedSeconds == trial.full.arrivalElapsedSeconds)
            #expect(journey.fuelCommitted == trial.full.fuelRequired)
            #expect(journey.manifest == estimate.manifest)
            let path = try #require(catalog.trajectory(from: port, to: to, departure: journey.departedAt.elapsedSeconds,
                                                       arrival: journey.arrivesAt.elapsedSeconds))
            let destination = try #require(catalog.stations[to])
            let body = try #require(catalog.bodies[destination.body])
            #expect(path.end == OrbitalPositionCalculator.position(for: body.orbit, atElapsedSeconds: journey.arrivesAt.elapsedSeconds))
            try run.arrive()
            // Sell what the estimate planned to sell. Lots bid below cost stay aboard.
            let planned = try #require(ArrivalReport(state: run.state, catalog: catalog)).defaultSelection
            if let sale = ArrivalSale(state: run.state, selecting: planned, catalog: catalog)?.command {
                try run.send(sale)
            }
            #expect(run.state.dockedReceipt?.realizedNet == estimate.net)
        }
    }
}
