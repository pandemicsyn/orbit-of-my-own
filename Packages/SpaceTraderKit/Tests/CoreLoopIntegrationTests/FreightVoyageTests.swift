import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let day = CoreLoopCommandHandler.gameDaySeconds
private let water = CommodityID(rawValue: "commodity.water")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let cells = CommodityID(rawValue: "commodity.fuel")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

struct ArrivalQuoter: TransferQuoting {
    let at: Int64
    func quote(for request: TransferRequest) -> TransferQuote {
        TransferQuote(
            origin: request.origin.id, destination: request.destination.id,
            departureElapsedSeconds: request.departureElapsedSeconds, arrivalElapsedSeconds: at,
            flightDurationSeconds: at - request.departureElapsedSeconds, fuelRequired: 20,
            projectedArrivalFuel: max(0, request.currentFuel - 20), phaseErrorRadians: 0,
            alignment: .ideal, burnProfile: request.burnProfile,
            feasibility: request.currentFuel < 20 ? .insufficientCurrentFuel : .feasible
        )
    }
}

private struct WallClock: UnixWallClock {
    var time: Int64
    func nowUnixSeconds() -> Int64 { time }
}

private struct Run {
    var state = GameContent.coreLoop.initialState
    var catalog = GameContent.coreLoop.catalog
    var engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
    var ship: ShipID { state.player.activeShip! }
    var offer: FreightOffer { state.board.offers.first { $0.destination == mars && $0.commodity == water }! }
    var date: GameTime { state.currentTime }

    @discardableResult
    mutating func send(_ command: GameCommand) throws -> CommandReceipt {
        let result = engine.transition(for: command, from: state, catalog: catalog)
        switch result.result {
        case .accepted(let receipt):
            state = result.state
            return receipt
        case .rejected(let rejection):
            throw rejection
        }
    }

    func reject(_ command: GameCommand, _ reason: CommandRejectionReason, location: SourceLocation = #_sourceLocation) {
        let result = engine.transition(for: command, from: state, catalog: catalog)
        #expect(result.state == state, sourceLocation: location)
        #expect(result.events.isEmpty, sourceLocation: location)
        guard case .rejected(let error) = result.result else {
            Issue.record("Unexpected command acceptance", sourceLocation: location)
            return
        }
        #expect(error.reason == reason, sourceLocation: location)
    }

    mutating func load(_ quantity: Int = 8) throws {
        try send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship))
        try send(.buy(commodity: water, quantity: quantity, station: ceres, ship: ship))
    }

    mutating func sign(_ burn: BurnProfile = .economy) throws {
        try send(.signAndDepart(offer: offer.id, burnProfile: burn, ship: ship))
    }

    mutating func arrive() throws {
        let flight = try #require(state.activeJourney)
        try send(.advanceTime(to: flight.arrivesAt))
    }

    mutating func reload() throws {
        let envelope = SaveEnvelope(savedAtUnixSeconds: 100, state: state)
        let data = try JSONEncoder().encode(envelope)
        let restored = try JSONDecoder().decode(SaveEnvelope.self, from: data)
        #expect(restored == envelope)
        state = restored.state
    }
}

struct FreightVoyageTests {
    @Test
    func rankingDoesNotRewritePricesAndTheDeskCanPutASpotLoadAheadOfAJob() throws {
        var run = Run()
        try run.load()
        try run.sign()
        try run.arrive()
        let snapshot = run.state
        let desk = FreightDesk(state: snapshot, catalog: run.catalog, planner: planner)
        let advice = desk.advice(using: desk.jobs)
        let spot = advice.shortlist(.spot)
        let daily = try #require(advice.shortlist(.daily).first)
        let payout = try #require(advice.shortlist(.perTrip).first)
        #expect(!spot.isEmpty && spot.allSatisfy { $0.isSpot && $0.affordable })
        #expect(advice.shortlist() == desk.recommendations)
        // Exercise the same choice even as additional contracts join the board.
        let cheaperJob = try #require(advice.candidates.first {
            $0.offer != nil && $0.forecast.net > 0 && $0.forecast.net < (spot.first?.forecast.net ?? 0) &&
            $0.forecast.ratePerDay < (spot.first?.forecast.ratePerDay ?? 0)
        })
        let contest = TradeAdvice([cheaperJob] + spot, ledger: snapshot.ledger)
        #expect(contest.shortlist().first?.isSpot == true)
        #expect(payout.forecast.net == advice.candidates.map(\.forecast.net).max())
        #expect(daily.forecast.ratePerDay == advice.candidates.map(\.forecast.ratePerDay).max())
        #expect(payout.forecast.net > daily.forecast.net)
        #expect(daily.forecast.ratePerDay > payout.forecast.ratePerDay)
        for priority in TradePriority.allCases {
            let plans = advice.shortlist(priority)
            #expect(plans == advice.shortlist(priority))
            let immediate = advice.shortlist(priority, immediate: true)
            #expect(!immediate.isEmpty && immediate.allSatisfy { $0.waitSeconds == 0 })
            #expect(Set(plans.map(\.destination)).count == 2)
            #expect(plans.allSatisfy { advice.candidates.contains($0) && $0.outlay <= snapshot.player.credits })
        }
        #expect(run.state == snapshot)
    }

    @Test(arguments: BurnProfile.allCases)
    func starterQuoteSettlementAndSaveAgree(_ profile: BurnProfile) throws {
        var run = Run()
        let quoted = run.offer
        #expect(quoted.dueAt.elapsedSeconds == 157 * day)
        #expect(quoted.earlyBy.elapsedSeconds == 112 * day)
        #expect(quoted.priorityBy.elapsedSeconds == 92 * day)
        try run.reload()
        #expect(run.offer == quoted)
        try run.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: run.ship))
        let flight = try planner.quote(destination: mars, burnProfile: profile, ship: run.ship, state: run.state, catalog: run.catalog)
        let plan = try run.state.loadPlan(for: flight, buying: [water: 8], offer: run.offer, catalog: run.catalog)
        let expected: (pay: Int, net: Int, fuel: Int) = switch profile {
        case .economy: (1_100, 448, 33)
        case .standard: (1_230, 438, 23)
        case .express: (1_410, 408, 8)
        }
        #expect(plan.cost == 128)
        #expect(plan.forecast.net == expected.net)
        #expect(plan.forecast.manifest.basis == 162)
        #expect(run.state.player.ownedShips[run.ship]?.cargo[water] == 2)
        try run.send(.buy(commodity: water, quantity: 8, station: ceres, ship: run.ship))
        let cash = run.state.player.credits
        try run.sign(profile)
        #expect(run.state.activeJourney?.manifest == plan.forecast.manifest)
        #expect(run.state.board.offers.isEmpty)
        #expect(run.state.player.credits == cash)
        #expect(run.state.player.ownedShips[run.ship]?.fuel == expected.fuel)
        try run.reload()
        try run.arrive()
        let receipt = try #require(run.state.ledger.latest)
        #expect(receipt.deliveryPayment == expected.pay)
        #expect(receipt.realizedNet == expected.net)
        #expect(receipt.sales.first?.basis.openingQuantity == 2)
        #expect(receipt.sales.first?.basis.openingCost == 34)
        #expect(receipt.remaining.isEmpty)
        #expect(run.state.player.credits == cash + expected.pay)
        #expect(run.state.ledger.completedJobs == 1)
        #expect(run.state.ledger.cash.change == run.state.player.credits - 1_600)
        #expect(run.state.player.ownedShips[run.ship]?.cargo.isEmpty == true)
        try run.reload()
        let once = run.state
        try run.send(.advanceTime(to: run.date))
        #expect(run.state == once)
        run.reject(.sellArrivalCargo(journey: receipt.id), .warehouseFull)
        run.reject(.signAndDepart(offer: quoted.id, burnProfile: profile, ship: run.ship), .offerUnavailable)
    }

    @Test
    func inclusiveDeadlinesPayOnlyOneTierAndLateCargoStaysInHold() throws {
        var start = Run()
        try start.load()
        let priority = start.offer.priorityBy.elapsedSeconds
        let early = start.offer.earlyBy.elapsedSeconds
        let due = start.offer.dueAt.elapsedSeconds
        for (time, payout) in [(priority, 1_410), (priority + 1, 1_230), (early, 1_230),
                               (early + 1, 1_100), (due, 1_100)] {
            var run = start
            run.engine = CoreLoopCommandHandler(transferQuoting: ArrivalQuoter(at: time))
            try run.sign()
            try run.arrive()
            #expect(run.state.ledger.latest?.deliveryPayment == payout)
        }
        var late = start
        late.engine = CoreLoopCommandHandler(transferQuoting: ArrivalQuoter(at: due + 1))
        late.reject(.signAndDepart(offer: late.offer.id, burnProfile: .economy, ship: late.ship), .deadlineMissed)
        try late.signWithSimulatedDelay()
        let cash = late.state.player.credits
        try late.arrive()
        #expect(late.state.player.credits == cash)
        #expect(late.state.ledger.latest?.late == true)
        #expect(late.state.ledger.completedJobs == 0)
        #expect(late.state.ledger.paidTrips == 0)
        #expect(late.state.player.ownedShips[late.ship]?.cargo[water] == 10)
        let id = try #require(late.state.ledger.latest?.id)
        try late.send(.sellArrivalCargo(journey: id))
        #expect(late.state.ledger.paidTrips == 1)
        #expect(late.state.ledger.latest?.sales.first?.kind == .spot)
        #expect(late.state.player.credits > cash)
    }

    @Test
    func postingRequiresAWholeShipmentOfDemandAndUsesFractionalStock() throws {
        var run = Run()
        let order = run.offer
        let target = try #require(run.catalog.stations[mars]?.marketRules[water]?.targetStock)
        run.state.markets[mars]?.listings[water] = MarketListing(stock: target - order.quantity)
        let posted = FreightBoard.posted(for: run.state, catalog: run.catalog)
        #expect(posted.offers.contains(order))
        run.state.markets[mars]?.listings[water]?.stockMilli += 1
        let next = FreightBoard.posted(for: run.state, catalog: run.catalog)
        #expect(!next.offers.contains(order))
        #expect(run.state.board.offers.contains(order))
    }

    @Test
    func waitingChangesOffersWithoutRerollingMenusOrAcceptingStaleTerms() throws {
        var run = Run()
        let command = GameCommand.signAndDepart(offer: run.offer.id, burnProfile: .economy, ship: run.ship)
        run.reject(command, .insufficientCargo)
        try run.load()
        var emptyTank = run
        emptyTank.state.player.ownedShips[run.ship]?.fuel = 0
        emptyTank.reject(command, .insufficientFuel)
        var full = run
        full.state.markets[mars]?.listings[water] = MarketListing(stock: 171)
        full.reject(command, .warehouseFull)

        let original = run.offer
        let boundary = original.acceptUntil
        try run.send(.advanceTime(to: boundary))
        try run.reload()
        #expect(run.offer == original)
        var atClose = run
        atClose.engine = CoreLoopCommandHandler(transferQuoting: ArrivalQuoter(at: original.dueAt.elapsedSeconds))
        try atClose.send(command)
        try atClose.arrive()
        #expect(atClose.state.ledger.latest?.deliveryPayment == original.lane.payment)
        let desk = FreightDesk(state: run.state, catalog: run.catalog, planner: planner)
        #expect(desk.jobs == desk.jobs)
        let expired = GameTime(elapsedSeconds: boundary.elapsedSeconds + 1)
        let later = try planner.quote(destination: mars, burnProfile: .express, ship: run.ship, state: run.state, catalog: run.catalog, departure: expired)
        let preview = try run.state.forecast(later, catalog: run.catalog, offer: original)
        #expect(preview.contractIssue?.reason == .offerUnavailable)
        #expect(preview.manifest.contract == nil)
        try run.send(.advanceTime(to: expired))
        #expect(run.offer.id != original.id)
        run.reject(command, .offerUnavailable)
    }

    @Test
    func productionCannotConsumeReservedSpaceAndOfflineArrivalKeepsBonus() throws {
        var run = Run()
        try run.load(10)
        run.catalog.stations[mars]?.marketRules[water]?.productionMilliPerDay = 10_000
        try run.sign(.express)
        let flight = try #require(run.state.activeJourney)
        #expect(flight.manifest.forecastQuantity == 10)
        #expect(flight.manifest.quantity == 12)
        let approaching = GameTime(elapsedSeconds: flight.arrivesAt.elapsedSeconds - day)
        try run.send(.advanceTime(to: approaching))
        #expect(run.state.markets[mars]?.listings[water]?.stock == 170)
        try run.reload()
        var exact = run
        try exact.arrive()
        #expect(exact.state.markets[mars]?.listings[water]?.stock == 180)
        #expect(exact.state.ledger.latest?.remaining[water] == 2)
        let receipt = try #require(exact.state.ledger.latest)
        #expect(receipt.carriedBasis == 34)
        exact.reject(.sellArrivalCargo(journey: receipt.id), .warehouseFull)

        let envelope = SaveEnvelope(savedAtUnixSeconds: 42, state: run.state)
        let reconciler = OfflineReconciler(clock: WallClock(time: 442))
        let away = try reconciler.reconcile(envelope, catalog: run.catalog, commandHandler: run.engine)
        #expect(!away.wasCapped)
        #expect(away.advancedGameSeconds == day)
        #expect(away.state.currentTime == flight.arrivesAt)
        #expect(away.events.count == 1)
        #expect(away.state.ledger.latest?.deliveryPayment == 1_410)
        #expect(away.state.ledger.latest?.journey.arrivesAt == flight.arrivesAt)
        #expect(away.state.player.currentStation == mars)
        #expect(away.state.activeJourney == nil)
        #expect(away.state == exact.state)
        var chunked = run
        for offset in [1, day / 2, day - 1, day] {
            try chunked.send(.advanceTime(to: GameTime(elapsedSeconds: approaching.elapsedSeconds + offset)))
        }
        #expect(chunked.state == away.state)
        let replay = try reconciler.reconcile(away.envelope, catalog: run.catalog, commandHandler: run.engine)
        #expect(replay.events.isEmpty)
        #expect(replay.state == away.state)
    }
}

private extension Run {
    /// The flight model normally rejects a late quote. Delay an accepted
    /// intercept to exercise the independent settlement fallback.
    mutating func signWithSimulatedDelay() throws {
        engine = CoreLoopCommandHandler(transferQuoting: ArrivalQuoter(at: offer.dueAt.elapsedSeconds))
        try sign()
        state.activeJourney?.arrivesAt.elapsedSeconds += 1
    }
}

struct LedgerAndFittingTests {
    @Test
    func partialAndMixedSalesNeverRecognizeNewPortPurchasesAsVoyageIncome() throws {
        var run = Run()
        try run.load(10)
        try run.send(.depart(destination: mars, burnProfile: .economy, ship: run.ship))
        try run.arrive()
        let flight = try #require(run.state.ledger.latest)
        #expect(flight.realizedNet == -36 * 14)
        #expect(flight.carriedBasis == 196)
        #expect(flight.remaining[water] == 12)
        #expect(run.state.ledger.paidTrips == 0)
        let first = try run.state.orderQuote(.sell, commodity: water, quantity: 4, station: mars, ship: run.ship, catalog: run.catalog)
        try run.send(.sell(commodity: water, quantity: 4, station: mars, ship: run.ship))
        let partial = try #require(run.state.ledger.latest)
        #expect(partial.sales.first?.basis.openingQuantity == 2)
        #expect(partial.sales.first?.basis.cost == 34 + 15 + 16)
        #expect(partial.proceeds == first.total)
        #expect(partial.remaining[water] == 8)
        #expect(run.state.ledger.paidTrips == 1)
        try run.reload()
        try run.send(.buy(commodity: water, quantity: 3, station: mars, ship: run.ship))
        let oldBid = try run.state.orderQuote(.sell, commodity: water, quantity: 8, station: mars, ship: run.ship, catalog: run.catalog)
        try run.send(.sell(commodity: water, quantity: 10, station: mars, ship: run.ship))
        let final = try #require(run.state.ledger.latest)
        #expect(final.proceeds == partial.proceeds + oldBid.total)
        #expect(run.state.ledger.paidTrips == 1 && run.state.ledger.completedJobs == 0)
        #expect(final.realizedBasis == 196)
        #expect(final.carriedBasis == 0)
        #expect(final.remaining.isEmpty)
        #expect(run.state.player.ownedShips[run.ship]?.cargo[water] == 1)
        run.reject(.sellArrivalCargo(journey: flight.id), .warehouseFull)
        try run.send(.refuel(units: 7, station: mars, ship: run.ship))
        #expect(run.state.ledger.latest == final)
        #expect(run.state.ledger.cash.propellant == 77)
        #expect(run.state.player.boardedShip?.fuelPurchasesAtPort == 77)
        #expect(run.state.ledger.cash.change == run.state.player.credits - 1_600)
    }

    @Test
    func emptyLegAndPartialClearStillPayFuelExactlyOnce() throws {
        var run = Run()
        try run.load(10)
        try run.sign()
        try run.arrive()
        let receipt = try #require(run.state.ledger.latest)
        #expect(receipt.realizedNet == 434)
        #expect(receipt.remaining[water] == 2)
        let full = try #require(ArrivalReport(state: run.state, catalog: run.catalog))
        #expect(full.aboard == 2)
        #expect(full.offered == 2)
        #expect(full.dueAt == receipt.manifest.contract?.dueAt)
        let limit = try #require(run.catalog.stations[mars]?.marketRules[water]?.storageCapacity)
        run.state.markets[mars]?.listings[water] = MarketListing(stock: limit - 1)
        let bids = try run.state.arrivalBids(catalog: run.catalog)
        #expect(bids.first?.basis.quantity == 1)
        run.reject(full.sale, .staleQuote)
        let partial = try #require(ArrivalReport(state: run.state, catalog: run.catalog))
        let cash = run.state.player.credits
        #expect(partial.aboard == 2 && partial.offered == 1)
        try run.send(partial.sale)
        #expect(run.state.ledger.latest?.realizedNet == partial.netAfterSale)
        #expect(run.state.player.credits == cash + partial.bidTotal)
        run.reject(partial.sale, .staleQuote)
        #expect(ArrivalReport(state: run.state, catalog: run.catalog)?.offered == 0)
        #expect(run.state.ledger.latest?.carriedBasis == 17)
        #expect(run.state.ledger.paidTrips == 1)
        let wallet = run.state.player.credits
        run.reject(.surrender(commodity: water, quantity: 2, station: mars, ship: run.ship), .insufficientCargo)
        try run.send(.surrender(commodity: water, quantity: 1, station: mars, ship: run.ship))
        #expect(run.state.player.credits == wallet)
        #expect(run.state.ledger.latest?.sales.last?.kind == .surrender)
        #expect(run.state.ledger.latest?.carriedBasis == 0)
        try run.send(.refuel(units: 47, station: mars, ship: run.ship))
        try run.send(.depart(destination: earth, burnProfile: .economy, ship: run.ship))
        try run.arrive()
        let empty = try #require(run.state.ledger.latest)
        #expect(empty.realizedNet == -27 * 11)
        #expect(run.state.ledger.paidTrips == 1)
        #expect(empty.manifest.fuelPurchases == 47 * 11)
        #expect(empty.manifest.forecastNet == empty.realizedNet)
        #expect(run.state.player.boardedShip?.fuelPurchasesAtPort == 0)
        #expect(run.state.ledger.voyages.count == 2)
        run.reject(.sellArrivalCargo(journey: receipt.id), .wrongStation)
    }

    @Test
    func firstTwoJobsUnlockAnAffordableSlotAndStorageDoesNotDiscardInventory() throws {
        var run = Run()
        run.reject(.refit(.freightRack, ship: run.ship), .fittingLocked)
        try run.load()
        try run.sign()
        try run.arrive()
        run.reject(.refit(.auxiliaryTank, ship: run.ship), .fittingLocked)
        let desk = FreightDesk(state: run.state, catalog: run.catalog, planner: planner)
        let advice = desk.advice(using: desk.jobs)
        let options = advice.shortlist(.daily)
        #expect(options.count == 2)
        #expect(Set(options.map(\.destination)) == [ceres, earth])
        #expect(options.allSatisfy { $0.affordable && $0.forecast.net > 0 })
        let second = try #require(desk.jobs.first { $0.offer.destination == ceres })
        #expect(second.offer.commodity == machinery)
        #expect(desk.jobs.contains(where: { $0.offer.destination == earth && $0.offer.commodity == cells }))
        try run.send(.buy(commodity: machinery, quantity: 6, station: mars, ship: run.ship))
        try run.send(.refuel(units: 30, station: mars, ship: run.ship))
        try run.send(.signAndDepart(offer: second.id, burnProfile: .economy, ship: run.ship))
        try run.arrive()
        #expect(run.state.ledger.completedJobs == 2)
        #expect(run.state.player.credits >= UtilityFitting.price)
        let balance = run.state.player.credits
        try run.send(.refit(.freightRack, ship: run.ship))
        try run.reload()
        let rack = try #require(run.state.player.ownedShips[run.ship])
        #expect(rack.cargoCapacity == 32)
        #expect(rack.fuelCapacity == 68)
        #expect(rack.fitting == .freightRack)
        #expect(run.state.player.credits == balance - 2_400)
        run.reject(.refit(.freightRack, ship: run.ship), .capacityConflict)
        try run.send(.buy(commodity: water, quantity: 16, station: ceres, ship: run.ship))
        run.reject(.refit(nil, ship: run.ship), .capacityConflict)
        run.reject(.refit(.auxiliaryTank, ship: run.ship), .capacityConflict)
        try run.send(.sell(commodity: water, quantity: 16, station: ceres, ship: run.ship))
        try run.send(.refit(nil, ship: run.ship))
        let wallet = run.state.player.credits
        try run.send(.refit(.freightRack, ship: run.ship))
        #expect(run.state.player.credits == wallet)
        #expect(run.state.ledger.cash.change == wallet - 1_600)
        #expect(run.state.ledger.cash.fittings == 2_400)
        run.reject(.refit(.auxiliaryTank, ship: run.ship), .insufficientCredits)

        run.state.player.credits = 5_000
        try run.send(.refit(.auxiliaryTank, ship: run.ship))
        let tank = try #require(run.state.player.ownedShips[run.ship])
        #expect(tank.fuelCapacity == 98)
        #expect(tank.cargoCapacity == 20)
        #expect(tank.installedModules == [UtilityFitting.auxiliaryTank.module])
        #expect(run.state.ledger.fittings == [.freightRack, .auxiliaryTank])
        try run.send(.refuel(units: 98 - tank.fuel, station: ceres, ship: run.ship))
        #expect(run.state.player.boardedShip?.fuel == 98)
        run.reject(.refit(.freightRack, ship: run.ship), .capacityConflict)
        run.reject(.refit(nil, ship: run.ship), .capacityConflict)
    }

    @Test
    func fittedRangeAndMaximumMachineryLoadChangeActualQuotes() throws {
        var run = Run()
        run.state.player.credits = 10_000
        run.state.player.ownedShips[run.ship]?.lots = []
        var reachable: [Int: Set<StationID>] = [:]
        for fitting in [nil, UtilityFitting.freightRack, UtilityFitting.auxiliaryTank] {
            let id = run.ship
            var ship = try #require(run.state.player.ownedShips[id]?.configured(with: fitting))
            ship.fuel = ship.fuelCapacity
            run.state.player.ownedShips[id] = ship
            #expect(run.state.maximumOrder(.buy, for: machinery, catalog: run.catalog) == ship.cargoCapacity / 4)
            let desk = FreightDesk(state: run.state, catalog: run.catalog, planner: planner, windows: false)
            reachable[ship.fuelCapacity] = Set(desk.flights.map { StationID(rawValue: $0.destination.rawValue) })
        }
        let base = try #require(reachable[80])
        let rack = try #require(reachable[68])
        let tank = try #require(reachable[98])
        #expect(rack.isSubset(of: base))
        #expect(base.isSubset(of: tank))
        #expect(tank.count > rack.count)
    }

    @Test
    func sponsoredLoadUsesExistingFuelAndAFullHoldNeedsAnExplicitRelease() throws {
        var run = Run()
        try run.load(10)
        run.state.player.credits = 0
        run.state.player.ownedShips[run.ship]?.fuel = 3
        let blocked = try #require(planner.sponsorship(for: run.state, catalog: run.catalog))
        #expect(blocked.needsSpace)
        let command = GameCommand.sponsoredDeparture(destination: blocked.destination, waitUntil: blocked.waitUntil, ship: run.ship)
        run.reject(command, .cargoFull)
        try run.send(.surrender(commodity: water, quantity: 1, station: ceres, ship: run.ship))
        #expect(run.state.player.credits == 0)
        try run.send(command)
        let flight = try #require(run.state.activeJourney)
        #expect(flight.manifest.sponsoredFuel == flight.fuelCommitted - 3)
        #expect(flight.manifest.fuelValue == 3 * 14)
        #expect(run.state.player.ownedShips[run.ship]?.fuel == 0)
        run.reject(.sell(commodity: water, quantity: 1, station: ceres, ship: run.ship), .shipInTransit)
        try run.arrive()
        #expect(run.state.player.credits == 120)
        #expect(run.state.ledger.latest?.realizedNet == 78)
        #expect(run.state.player.ownedShips[run.ship]?.cargo[water] == 11)
        #expect(run.state.ledger.completedJobs == 0)
        #expect(run.state.ledger.paidTrips == 0)
    }
}
