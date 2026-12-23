import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let water = CommodityID(rawValue: "commodity.water")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let machine = CommodityID(rawValue: "commodity.machinery")
private let calculator = DeterministicTransferCalculator()
private let engine = CoreLoopCommandHandler(transferQuoting: calculator)
private let planner = GameTransferPlanner(transferQuoting: calculator)

/// The beta 22 solo playtest: seed 31, Own Name, a Pipit at Ceres with two
/// opening water and one spare machine. Exact figures are pinned to beta 22
/// prices. Each test also checks the relations that hold at any price.
private extension OrderTestRun {
    static func pipit() throws -> OrderTestRun { try OrderTestRun(sellSpare: false, origin: .ownName) }

    func offer(_ lane: String, in state: GameState? = nil) throws -> FreightOffer {
        try #require((state ?? self.state).board.offers.first { $0.lane.id.rawValue == lane })
    }

    /// Price alerts that fire at once, enough to fill the order log. Each
    /// clears its watch, so it is set again.
    mutating func rotateOrderLog() throws {
        let alert = PriceWatch(station: ceres, item: water, side: .buy, target: 1_000_000)
        for _ in 0..<CaptainOrders.historyLimit { try send(.watch(alert)) }
        #expect(state.orders.entries.count == CaptainOrders.historyLimit && state.orders.entries.allSatisfy { $0.kind == .price })
    }

    func quote(to port: StationID, _ burn: BurnProfile, in state: GameState? = nil) throws -> TransferQuote {
        try planner.quote(destination: port, burnProfile: burn, ship: ship, state: state ?? self.state,
                          catalog: catalog, searchForWindow: false)
    }

    /// Buy four water, then carry the best Vesta party with the hold kept.
    static func vestaPassengerArrival() throws -> OrderTestRun {
        var game = try pipit()
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        let desk = PassengerDesk(state: game.state, catalog: game.catalog, planner: planner)
        let plan = try #require(desk.departures.first { $0.offer.id == vesta }?.now)
        try game.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: game.ship))
        game.state = try game.sleep().state
        try game.send(.setPaused(false))
        return game
    }

    /// Take Replacement heads home on Express, buying only what is missing.
    mutating func flyReplacementHeads() throws -> Int {
        let job = try offer("quiet.cutters")
        let missing = job.quantity - (state.player.boardedShip?.cargo[machine] ?? 0)
        if missing > 0 { try send(.buy(commodity: machine, quantity: missing, station: vesta, ship: ship)) }
        try send(.signAndDepart(offer: job.id, burnProfile: .express, ship: ship))
        try send(.advanceTime(to: #require(state.activeJourney?.arrivesAt)))
        return state.player.credits
    }
}

struct FinancialConsistencyTests {
    @Test func aSignedJobKeepsSpareMachineryInEveryQuoteAndOnArrival() throws {
        var game = try OrderTestRun.pipit()
        #expect(game.state.player.boardedShip?.cargo == [water: 2, machine: 1])
        let job = try game.offer("quiet.coolant")
        let keep = VoyageSelection(destination: vesta, burn: .express, offer: job, spareCargo: .keep)
        // Jobs quote the job from the board before buying, and keep spares.
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false,
                               profiles: [.express], destinations: [vesta])
        let listed = try #require(desk.jobs.first { $0.offer.id == job.id }?.best)
        #expect(listed.spareCargo == .keep && listed.forecast.net == 809)
        let plan = try game.state.voyagePlan(keep, buying: [water: 4], catalog: game.catalog, planner: planner)
        #expect(plan.forecast.manifest == listed.forecast.manifest)
        #expect(plan.forecast.net == 809 && plan.plannedSale == .keepAll)
        #expect(plan.forecast.manifest.keptUnits == [machine: 1])
        // Flight after buying by hand gives the identical manifest.
        var bought = game
        try bought.send(.buy(commodity: water, quantity: 4, station: ceres, ship: bought.ship))
        let manual = try bought.state.voyagePlan(VoyageSelection(plan: plan), catalog: game.catalog, planner: planner)
        #expect(manual.forecast.manifest == plan.forecast.manifest && manual.spareCargo == .keep)
        // Orders take the same plan and keep the machinery.
        let leg = ScheduledLeg(plan: plan)
        #expect(leg.minimumSpotProceeds == nil && leg.spareCargo == .keep)
        let order = try game.projected(leg)
        #expect(order.net == plan.forecast.net)

        let quoted = StopAccount(plan: plan, cashBefore: game.state.player.credits)
        let ordered = StopAccount(projection: order, catalog: game.catalog)
        #expect(quoted.payments.job == job.lane.payment && quoted.payments.jobBonus == job.lane.priorityBonus)
        #expect(quoted.payments.charterFare == 0 && quoted.payments.fares == 0 && !quoted.payments.jobMissed)
        #expect(quoted.spotProceeds == 0 && quoted.profit == 809)
        #expect(quoted.costOfGoods == 97 && quoted.fuelBurned == 224 && quoted.cargoBought == 63)
        #expect(quoted.kept == [machine: 1] && quoted.carriedCost == 389)
        #expect(quoted.keptBidProceeds == 178 && quoted.profitIfKeptSold == 598)
        #expect(quoted.payments == ordered.payments)
        let pairs: [(Int, Int)] = [
            (quoted.spotProceeds, ordered.spotProceeds), (quoted.costOfGoods, ordered.costOfGoods),
            (quoted.fuelBurned, ordered.fuelBurned), (quoted.fuelBought, ordered.fuelBought),
            (quoted.profit, ordered.profit), (quoted.cargoBought ?? -1, ordered.cargoBought ?? -2),
            (quoted.carriedCost, ordered.carriedCost),
        ]
        for (a, b) in pairs { #expect(a == b) }
        #expect(quoted.cashAfter == ordered.cashAfter && quoted.keptBids == ordered.keptBids)
        #expect(quoted.cashAfter == quoted.cashBefore.map { $0 - quoted.cashSpent + quoted.earnings })

        // Selling the machine is a separate, explicit line. It costs 211 cr.
        var sellMachine = keep
        sellMachine.spareCargo = .sellUnits(CargoDisposal(selling: [machine: 1]))
        let sold = try game.state.voyagePlan(sellMachine, buying: [water: 4], catalog: game.catalog, planner: planner)
        #expect(sold.forecast.net == 598 && sold.plannedSale == CargoDisposal(selling: [machine: 1]))
        var selling = leg
        selling.minimumSpotProceeds = 0
        selling.spareCargo = sold.spareCargo
        #expect(try game.projected(selling).net == 598)
        #expect(sold.forecast.net - plan.forecast.net == quoted.profitIfKeptSold! - quoted.profit)

        try game.send(.schedule(.route([leg]), ship: game.ship))
        let result = try game.sleep().state
        let receipt = try #require(result.ledger.latest)
        #expect(receipt.realizedNet == 809 && receipt.manifest.forecastNet == 809)
        #expect(receipt.manifest.keepExtras == true)
        #expect(result.player.boardedShip?.cargo == [machine: 1])
        let actual = StopAccount(receipt: receipt, cashAfter: result.player.credits)
        #expect(actual.source == .actual && actual.profit == ordered.profit && actual.payments == ordered.payments)
        #expect(actual.costOfGoods == ordered.costOfGoods && actual.fuelBurned == ordered.fuelBurned)
        #expect(actual.kept == ordered.kept && actual.carriedCost == ordered.carriedCost)
        #expect(actual.cashAfter == ordered.cashAfter)
        #expect(StopAccount(departureEstimateOf: receipt).profit == actual.profit)
        // The arrival ledger starts from the same plan: nothing selected.
        let report = try #require(ArrivalReport(state: result, catalog: game.catalog))
        #expect(report.defaultSelection == .keepAll && report.defaultKeepAboard)
    }

    @Test func approvedSaleFloorsHoldAtDepartureAndSignedWorkSettlesWhenTheSaleFails() throws {
        var game = try OrderTestRun.pipit()
        let job = try game.offer("quiet.coolant")
        // Free the hold, then carry two spare water. The plan sells one.
        try game.send(.sell(commodity: machine, quantity: 1, station: ceres, ship: game.ship))
        let one = CargoDisposal(selling: [water: 1])
        let selection = VoyageSelection(destination: vesta, burn: .express, offer: job, spareCargo: .sellUnits(one))
        let plan = try game.state.voyagePlan(selection, buying: [water: 6], catalog: game.catalog, planner: planner)
        #expect(plan.plannedSale == one && plan.spareCargo == .sellUnits(one))
        #expect(plan.forecast.manifest.keptUnits == [water: 1] && plan.forecast.manifest.keepExtras == true)
        let leg = ScheduledLeg(plan: plan)
        #expect(leg.spareCargo == .sellUnits(one) && leg.minimumSpotProceeds != nil)
        // The quote prices the kept water after the planned unit, as the
        // order preview does once that unit is actually sold.
        let quoted = StopAccount(plan: plan, cashBefore: game.state.player.credits)
        let ordered = StopAccount(projection: try game.projected(leg), catalog: game.catalog)
        #expect(quoted.keptBids == ordered.keptBids && quoted.keptBids != nil)
        #expect(quoted.profit == ordered.profit && quoted.fuelBought == ordered.fuelBought)
        #expect(quoted.cashAfter == ordered.cashAfter)
        #expect(quoted.cashAfter == quoted.cashBefore.map { $0 - quoted.cashSpent + quoted.earnings })

        let start = game
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let result = try game.sleep().state
        let receipt = try #require(result.ledger.latest)
        #expect(receipt.sales.filter { $0.kind == .spot }.map(\.basis.quantity) == [1])
        #expect(result.player.boardedShip?.cargo == [water: 1])
        #expect(receipt.realizedNet == ordered.profit)
        // The order already sold its unit. The ledger offers nothing again.
        let report = try #require(ArrivalReport(state: result, catalog: game.catalog))
        #expect(report.defaultSelection == .keepAll && report.defaultKeepAboard)

        // A floor the forecast cannot meet keeps the approved terms: a
        // strict leg is refused before approval, and with a retry window
        // it waits at the berth. Either way nothing is bought, pumped or
        // signed, and the leg never departs.
        var strict = start
        var high = leg
        high.minimumSpotProceeds = 1_000_000
        #expect(throws: CommandRejection.self) { try strict.send(.schedule(.route([high]), ship: strict.ship)) }
        #expect(strict.state.orders.active == nil && strict.state.player == start.state.player)
        high.response = .flexible(days: 1)
        try strict.send(.schedule(.route([high]), ship: strict.ship))
        let held = try strict.sleep(3 * CoreLoopCommandHandler.gameDaySeconds).state
        #expect(held.ledger.voyages.count == start.state.ledger.voyages.count)
        #expect(held.player.credits == start.state.player.credits && held.player.currentStation == ceres)
        #expect(held.player.boardedShip?.cargo == start.state.player.boardedShip?.cargo)
        #expect(held.orders.active == nil && held.orders.lastReport?.last.kind == .stopped)
        // The held revision and its rebuilt plan stop keep the exact units.
        #expect(held.orders.revision?.original?.spareCargo == .sellUnits(one))
        let review = try #require(held.stoppedPlan(catalog: game.catalog, planner: planner))
        #expect(review.rebuilt.stops.first?.saleUnits == one && review.rebuilt.stops.first?.disposition == .selling(one))

        // Missed at arrival with an approved retry: the spares wait aboard
        // and the retry sells exactly the chosen unit, never the other.
        var retried = start
        var flexible = leg
        flexible.response = .flexible(days: 2)
        try retried.send(.schedule(.route([flexible]), ship: retried.ship))
        try retried.send(.advanceTime(to: retried.now))
        let outbound = try #require(retried.state.activeJourney)
        try retried.send(.advanceTime(to: GameTime(elapsedSeconds: outbound.arrivesAt.elapsedSeconds - 1)))
        let room = try #require(retried.catalog.stations[vesta]?.marketRules[water]?.storageCapacity)
        retried.state.markets[vesta]?.listings[water]?.stockMilli = (room - job.quantity) * 1_000
        try retried.send(.advanceTime(to: outbound.arrivesAt))
        let waiting = try #require(retried.state.orders.active)
        #expect(waiting.retrySale != nil && retried.state.player.boardedShip?.cargo == [water: 2])
        #expect(retried.state.retryEnds(waiting) == outbound.arrivesAt.addingDays(2))
        retried.state.markets[vesta]?.listings[water]?.stockMilli = 0
        let sold = try retried.sleep(CoreLoopCommandHandler.gameDaySeconds + 60).state
        #expect(sold.player.boardedShip?.cargo == [water: 1], "Only the chosen unit is sold on the retry")
        #expect(sold.ledger.latest?.sales.filter { $0.kind == .spot }.map(\.basis.quantity) == [1])

        // Met at departure, missed at arrival: the job still settles, the
        // spare water stays aboard and the route stops for review.
        var late = start
        try late.send(.schedule(.route([leg]), ship: late.ship))
        try late.send(.advanceTime(to: late.now))
        let flight = try #require(late.state.activeJourney)
        try late.send(.advanceTime(to: GameTime(elapsedSeconds: flight.arrivesAt.elapsedSeconds - 1)))
        let capacity = try #require(late.catalog.stations[vesta]?.marketRules[water]?.storageCapacity)
        // Fill the warehouse up to the job's own reservation.
        late.state.markets[vesta]?.listings[water]?.stockMilli = (capacity - job.quantity) * 1_000
        try late.send(.advanceTime(to: flight.arrivesAt))
        let missed = try #require(late.state.ledger.latest)
        #expect(missed.id == flight.id && missed.deliveredContract && missed.contractPayment > 0)
        #expect(missed.sales.filter { $0.kind == .spot }.isEmpty)
        #expect(late.state.player.boardedShip?.cargo == [water: 2])
        #expect(late.state.orders.active == nil && late.state.orders.lastReport?.last.kind == .stopped)
        // The final stop: no held route, the choice is the captain's here.
        #expect(late.state.orders.revision == nil)
        #expect(late.state.orders.entries.first { $0.kind == .stopped }?.message.hasSuffix("Spare cargo kept aboard. Sell it at the berth, or keep it.") == true)
        let berth = try #require(ArrivalReport(state: late.state, catalog: late.catalog))
        #expect(berth.aboard == 2 && berth.owed.isEmpty)
        // That arrival is named as the sale held at this berth, through a
        // save and reload; any later order news clears it.
        #expect(late.state.saleHeldAtBerth?.id == flight.id)
        let reloaded = try JSONDecoder().decode(GameState.self, from: JSONEncoder().encode(late.state))
        #expect(reloaded.saleHeldAtBerth?.id == flight.id)
        // A save from before this field decodes with nothing held.
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(late.state.orders)) as? [String: Any])
        #expect(object.removeValue(forKey: "unsoldArrival") != nil)
        let older = try JSONDecoder().decode(CaptainOrders.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(older.unsoldArrival == nil && older.revision == late.state.orders.revision && older.active == late.state.orders.active)
        // A held route (later legs) or a route stopped before departure is never this.
        #expect(held.saleHeldAtBerth == nil)
        var next = late.state
        next.orders.stop(at: late.now, "A later, unrelated stop.")
        #expect(next.saleHeldAtBerth == nil)

        // Price alerts rotate the stop, and every other order entry, out of
        // the log. The kept account still closes on that stop for this ship,
        // so the arrival is still the sale held here, through a reload.
        let stopEntry = try #require(late.state.orders.unsoldArrival?.entry)
        var rotated = late
        try rotated.rotateOrderLog()
        #expect(rotated.state.orders.account?.closed == stopEntry && rotated.state.orders.account?.ship == rotated.ship)
        #expect(rotated.state.saleHeldAtBerth?.id == flight.id)
        let rotatedReload = try JSONDecoder().decode(GameState.self, from: JSONEncoder().encode(rotated.state))
        #expect(rotatedReload.orders.entries.allSatisfy { $0.kind == .price })
        #expect(rotatedReload.saleHeldAtBerth?.id == flight.id)
        // Without a kept account, as in a save from before accounts, the
        // rotated stop cannot be proven: nothing is named.
        var unproven = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(rotated.state.orders)) as? [String: Any])
        #expect(unproven.removeValue(forKey: "account") != nil)
        var noAccount = rotated.state
        noAccount.orders = try JSONDecoder().decode(CaptainOrders.self, from: JSONSerialization.data(withJSONObject: unproven))
        #expect(noAccount.orders.unsoldArrival != nil && noAccount.saleHeldAtBerth == nil)

        // A later run at this same berth that never departs: a limit buy,
        // rotated out while it waits, names nothing while it runs; once
        // cancelled and rotated out again, its own account closed on its
        // cancellation, so the old stop is never named again, though the
        // field and the docked arrival are unchanged.
        var later = late
        let wait = LimitOrder(station: vesta, buy: .init(item: water, quantity: 1, unitCeiling: 1),
                              maximumSpend: 1, through: later.now.addingDays(30))
        try later.send(.schedule(.purchase(wait), ship: later.ship))
        #expect(later.state.orders.active != nil && later.state.saleHeldAtBerth == nil)
        try later.rotateOrderLog()
        #expect(later.state.orders.active != nil && later.state.saleHeldAtBerth == nil, "Running orders are never this")
        try later.send(.cancelOrders)
        #expect(later.state.saleHeldAtBerth == nil)
        try later.rotateOrderLog()
        #expect(later.state.orders.unsoldArrival?.entry == stopEntry && later.state.dockedReceipt?.id == flight.id)
        #expect(later.state.orders.account?.closed != stopEntry && later.state.saleHeldAtBerth == nil)
    }

    /// The change list names a wider sale at the same floor and through
    /// freight released, added or revised, never only the direct job.
    @Test func theChangeListNamesSoldUnitsAndThroughFreight() throws {
        let game = try OrderTestRun.pipit()
        let job = try game.offer("quiet.coolant")
        let one = CargoDisposal(selling: [water: 1]), wider = CargoDisposal(selling: [water: 1, machine: 1])
        let selection = VoyageSelection(destination: vesta, burn: .express, offer: nil, spareCargo: .sellUnits(one))
        var approved = ScheduledLeg(plan: try game.state.voyagePlan(selection, catalog: game.catalog, planner: planner))
        approved.minimumSpotProceeds = 10
        approved.through = [job]
        var now = approved
        now.spareCargo = .sellUnits(wider)
        now.through = []
        var changes = GameTransferPlanner.differences([approved], [now], projections: [nil], holds: [nil]).map(\.kind)
        #expect(changes.contains(.saleChanged(from: one, to: wider)) && changes.contains(.jobReleased(job.lane.name)))
        now = approved
        var revised = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        var lane = try #require(revised["lane"] as? [String: Any])
        lane["payment"] = (lane["payment"] as? Int ?? 0) + 9
        revised["lane"] = lane
        if let base = revised["basePayment"] as? Int { revised["basePayment"] = base + 9 }
        let repost = try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: revised))
        now.through = [repost]
        changes = GameTransferPlanner.differences([approved], [now], projections: [nil], holds: [nil]).map(\.kind)
        #expect(changes == [.termsChanged(from: job, to: repost)], "\(changes)")
    }

    @Test func anExplicitSaleNeverGrowsWithLaterLoadingOrARequote() throws {
        var game = try OrderTestRun.pipit()
        let job = try game.offer("quiet.coolant")
        try game.send(.sell(commodity: machine, quantity: 1, station: ceres, ship: game.ship))
        let one = CargoDisposal(selling: [water: 1])
        let selection = VoyageSelection(destination: vesta, burn: .express, offer: job, spareCargo: .sellUnits(one))
        // Priced before any spare is aboard, the choice is kept as chosen.
        let empty = try game.state.voyagePlan(selection, buying: [water: 4], catalog: game.catalog, planner: planner)
        #expect(empty.spareCargo == .sellUnits(one) && empty.plannedSale == .keepAll)
        #expect(throws: CommandRejection.self) {
            try game.projected(ScheduledLeg(plan: empty))
        }
        var leg = ScheduledLeg(plan: try game.state.voyagePlan(selection, buying: [water: 6], catalog: game.catalog, planner: planner))
        #expect(leg.saleUnits == one)
        // Loading the job by hand after scheduling, a different burn or a
        // later departure never enlarges the approved sale.
        try game.send(.buy(commodity: water, quantity: 6, station: ceres, ship: game.ship))
        leg.purchases = []
        for burn in [BurnProfile.express, .standard] {
            var other = leg
            other.burn = burn
            let projection = try game.projected(other)
            #expect(projection.receipt.sales.filter { $0.kind == .spot }.map(\.basis.quantity) == [1])
            #expect(projection.arrival.player.boardedShip?.cargo == [water: 1])
        }
        let requote = try game.state.voyagePlan(VoyageSelection(plan: try game.state.voyagePlan(selection, catalog: game.catalog, planner: planner)),
                                                catalog: game.catalog, planner: planner)
        #expect(requote.spareCargo == .sellUnits(one) && requote.plannedSale == one)
        // A leg records explicit units, never a whole-hold sale.
        var whole = leg
        whole.spareCargo = .sell
        let ship = try #require(game.state.player.boardedShip)
        #expect(throws: CommandRejection.self) { try whole.check(for: ship, catalog: game.catalog) }
        // A whole-hold plan is recorded as its units when scheduled.
        let sellAll = try game.state.voyagePlan(VoyageSelection(destination: vesta, burn: .express, offer: job, spareCargo: .sell),
                                                catalog: game.catalog, planner: planner)
        #expect(ScheduledLeg(plan: sellAll).spareCargo == .sellUnits(CargoDisposal(selling: [water: 2])))
        // Launching an explicit sale that cannot clear in full is refused,
        // never shrunk: two spare water cannot honour a sale of five.
        let five = VoyageSelection(destination: vesta, burn: .express, offer: job,
                                   spareCargo: .sellUnits(CargoDisposal(selling: [water: 5])), maximumFuelCost: 10_000)
        #expect(try game.state.voyagePlan(five, catalog: game.catalog, planner: planner).plannedSale == CargoDisposal(selling: [water: 2]))
        game.reject(.departVoyage(five, ship: game.ship))
        try game.send(.departVoyage(VoyageSelection(destination: vesta, burn: .express, offer: job,
                                                    spareCargo: .sellUnits(one), maximumFuelCost: 10_000), ship: game.ship))
        #expect(game.state.activeJourney?.manifest.plannedSale == one)
    }

    @Test func aDeskPlanRecordsOnlyTheUnitsItsBuyerTakesAndStillLaunches() throws {
        var game = try OrderTestRun.pipit()
        // Every water buyer has room for one of the two aboard, and holds
        // its stock steady while the ship is in flight.
        for (station, definition) in game.catalog.stations {
            guard let capacity = definition.marketRules[water]?.storageCapacity,
                  game.state.markets[station]?.listings[water] != nil else { continue }
            game.catalog.stations[station]?.marketRules[water]?.productionMilliPerDay = 0
            game.catalog.stations[station]?.marketRules[water]?.consumptionMilliPerDay = 0
            game.catalog.stations[station]?.marketRules[water]?.targetStock = capacity - 1
            game.state.markets[station]?.listings[water]?.stockMilli = (capacity - 1) * 1_000
        }
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
        let plans = desk.advice(using: []).candidates.filter { $0.offer == nil && $0.cabin == nil && $0.purchases.isEmpty }
            + desk.buyers(for: water, buying: 0)
        #expect(!plans.isEmpty)
        var partial = 0
        for plan in plans {
            // The recorded sale is exactly what the forecast sells.
            #expect(plan.spareCargo.units == plan.plannedSale || plan.spareCargo == .keep)
            if plan.plannedSale[water] < 2 { partial += 1 }
            guard plan.affordable, !plan.plannedSale.keepsEverything else { continue }
            let leg = ScheduledLeg(plan: plan)
            #expect(leg.saleUnits == plan.plannedSale)
            let projection = try game.projected(leg)
            #expect(projection.receipt.manifest.plannedSale == plan.plannedSale)
            var launched = game
            try launched.send(.departVoyage(VoyageSelection(plan: plan, maximumFuelCost: 10_000), ship: game.ship))
            #expect(launched.state.activeJourney?.manifest.plannedSale == plan.plannedSale)
        }
        #expect(partial > 0)
    }

    @Test func aSpotOrderSellsTheSameGoodsWhetherScheduledBeforeOrAfterBuying() throws {
        let game = try OrderTestRun.pipit()
        var bought = game
        try bought.send(.buy(commodity: water, quantity: 4, station: ceres, ship: bought.ship))
        let before = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
            .buyers(for: water, buying: 4)
        let after = FreightDesk(state: bought.state, catalog: game.catalog, planner: planner, windows: false)
            .buyers(for: water, buying: 0)
        #expect(!before.isEmpty && before.map(\.destination) == after.map(\.destination))
        for (first, later) in zip(before, after) {
            #expect(first.forecast.manifest == later.forecast.manifest)
            #expect(first.spareCargo == later.spareCargo && first.plannedSale.goods == [water])
            #expect(first.spareCargo == .sellUnits(CargoDisposal(selling: [water: 6])))
            #expect(first.forecast.manifest.keptUnits[machine] == 1)
            let early = ScheduledLeg(plan: first), late = ScheduledLeg(plan: later)
            #expect(early.spareCargo == late.spareCargo && early.minimumSpotProceeds == late.minimumSpotProceeds)
            #expect(early.purchases.count == 1 && late.purchases.isEmpty)
            guard first.affordable, first.forecast.net > 0 else { continue }
            let p1 = try game.projected(early), p2 = try bought.projected(late)
            #expect(p1.net == p2.net && p1.spotProceeds == p2.spotProceeds)
            #expect(p1.arrival.player.credits == p2.arrival.player.credits)
            #expect(p1.arrival.player.boardedShip?.cargo == [machine: 1])
            #expect(p2.arrival.player.boardedShip?.cargo == [machine: 1])
            // A pre-beta-23 order with a floor and no disposition sold everything.
            var legacy = early
            legacy.spareCargo = nil
            let whole = try game.projected(legacy)
            #expect(whole.arrival.player.boardedShip?.cargo.isEmpty == true)
        }
        // Fly one of them both ways. Neither sells the spare machine.
        let pick = try #require(zip(before, after).first { $0.0.affordable && $0.0.forecast.net > 0 })
        var early = game, late = bought
        try early.send(.schedule(.route([ScheduledLeg(plan: pick.0)]), ship: early.ship))
        try late.send(.schedule(.route([ScheduledLeg(plan: pick.1)]), ship: late.ship))
        let a = try early.sleep().state, b = try late.sleep().state
        #expect(a.player.credits == b.player.credits)
        #expect(a.ledger.latest?.realizedNet == pick.0.forecast.net)
        #expect(a.player.boardedShip?.cargo == [machine: 1] && b.player.boardedShip?.cargo == [machine: 1])
    }

    @Test func sellingOnlyTheWaterAtVestaAvoidsTheMachineryBuyback() throws {
        let base = try OrderTestRun.vestaPassengerArrival()
        let report = try #require(ArrivalReport(state: base.state, catalog: base.catalog))
        #expect(report.receipt.remaining == [water: 6, machine: 1])
        #expect(report.defaultSelection == .keepAll)
        let waterOnly = try #require(ArrivalSale(state: base.state, selecting: CargoDisposal(selling: [water: 6]),
                                                 catalog: base.catalog))
        let everything = try #require(ArrivalSale(state: base.state, selecting: .everything(in: report.receipt.remaining),
                                                  catalog: base.catalog))
        #expect(waterOnly.kept == [machine: 1] && everything.kept.isEmpty)
        #expect(everything.bids == report.bids && everything.command == report.sale)

        // Next loads use the hold the captain actually keeps.
        func replacementHeads(after sale: ArrivalSale) throws -> (job: JobPreview, cash: Int) {
            let preview = engine.transition(for: try #require(sale.command), from: base.state, catalog: base.catalog)
            #expect(preview.result.wasAccepted)
            #expect(preview.state.player.credits == sale.cashAfter)
            let desk = FreightDesk(state: preview.state, catalog: base.catalog, planner: planner,
                                   windows: false, profiles: [.express], destinations: [ceres])
            let job = try #require(desk.jobs.first { $0.offer.lane.id.rawValue == "quiet.cutters" })
            return (job, preview.state.player.credits)
        }
        let kept = try replacementHeads(after: waterOnly)
        let cleared = try replacementHeads(after: everything)
        #expect(kept.job.missing == 3 && cleared.job.missing == 4)
        let keptPlan = try #require(kept.job.best), clearedPlan = try #require(cleared.job.best)
        let keptAccount = StopAccount(plan: keptPlan, cashBefore: kept.cash)
        let clearedAccount = StopAccount(plan: clearedPlan, cashBefore: cleared.cash)

        var keep = base, sell = base
        try keep.send(#require(waterOnly.command))
        try sell.send(#require(everything.command))
        let keptFinal = try keep.flyReplacementHeads()
        let soldFinal = try sell.flyReplacementHeads()
        #expect(keptFinal == 4_599 && soldFinal == 4_587)
        #expect(keptAccount.cashAfter == keptFinal && clearedAccount.cashAfter == soldFinal)
        // The gap is exactly one machine's spread at Vesta.
        let machineBid = try #require(everything.bids.first { $0.basis.commodity == machine })
        let rebuy = clearedAccount.cargoBought! - keptAccount.cargoBought!
        #expect(keptFinal - soldFinal == rebuy - machineBid.proceeds)
    }

    @Test func partialArrivalSalesUseFifoLotsAndNeverRepeat() throws {
        var game = try OrderTestRun.vestaPassengerArrival()
        let ship = try #require(game.state.player.boardedShip)
        let lots = ship.lots.filter { $0.commodity == water }
        #expect(lots.first?.opening == true && lots.first?.quantity == 2)
        func fifo(_ count: Int, skipping skip: Int = 0) -> Int {
            var units = lots.flatMap { Array(repeating: $0.unitCost, count: $0.quantity) }
            units.removeFirst(skip)
            return units.prefix(count).reduce(0, +)
        }
        let netBefore = try #require(game.state.dockedReceipt).realizedNet
        let three = try #require(ArrivalSale(state: game.state, selecting: CargoDisposal(selling: [water: 3]),
                                             catalog: game.catalog))
        #expect(three.bids.count == 1 && three.bids[0].basis.quantity == 3)
        #expect(three.bids[0].basis.cost == fifo(3))
        #expect(three.bids[0].basis.openingQuantity == 2)

        // Market movement after the quote invalidates it before cargo moves.
        var moved = game
        try moved.send(.sell(commodity: water, quantity: 1, station: vesta, ship: moved.ship))
        moved.reject(try #require(three.command))

        try game.send(#require(three.command))
        var receipt = try #require(game.state.dockedReceipt)
        #expect(receipt.remaining == [water: 3, machine: 1])
        #expect(game.state.player.boardedShip?.cargo == [water: 3, machine: 1])
        #expect(receipt.realizedNet == three.netAfter && game.state.player.credits == three.cashAfter)
        // The same quote cannot sell twice.
        game.reject(try #require(three.command))

        let rest = try #require(ArrivalSale(state: game.state, selecting: CargoDisposal(selling: [water: 3]),
                                            catalog: game.catalog))
        #expect(rest.bids[0].basis.cost == fifo(3, skipping: 3))
        try game.send(#require(rest.command))
        receipt = try #require(game.state.dockedReceipt)
        #expect(receipt.remaining == [machine: 1])
        #expect(receipt.sales.filter { $0.kind == .spot }.map(\.basis.quantity) == [3, 3])
        #expect(receipt.realizedNet == netBefore + three.margin + rest.margin)
        #expect(receipt.carriedBasis == 389)
        let sale = try #require(ArrivalSale(state: game.state, selecting: CargoDisposal(selling: [water: 1]),
                                            catalog: game.catalog))
        #expect(sale.isEmpty && sale.command == nil)
    }

    /// A hand flight planned to sell the spare machinery lands where the
    /// bid is below its cost: the price check leaves it unselected and
    /// names it, with today's bid and the cost, so the captain can still
    /// choose to sell it. The plan's other goods stay preselected.
    @Test func aPlannedSaleBelowCostIsNamedNotPreselected() throws {
        var game = try OrderTestRun.pipit()
        let machinery = CargoDisposal(selling: [machine: 1])
        try game.send(.departVoyage(VoyageSelection(destination: vesta, burn: .economy, spareCargo: .sellUnits(machinery),
                                                    maximumFuelCost: 10_000), ship: game.ship))
        try game.send(.advanceTime(to: #require(game.state.activeJourney?.arrivesAt)))
        let report = try #require(ArrivalReport(state: game.state, catalog: game.catalog))
        let held = try #require(report.heldBelowCost.first)
        #expect(report.heldBelowCost.count == 1 && held.item == machine && held.quantity == 1)
        #expect(held.proceeds < held.cost && held.cost == 389, "\(held)")
        #expect(report.defaultSelection[machine] == 0 && report.offerable[machine, default: 0] >= 1)
        // Selected by hand, it sells at exactly that bid.
        let sale = try #require(ArrivalSale(state: game.state, selecting: machinery, catalog: game.catalog))
        #expect(sale.proceeds == held.proceeds && sale.margin == held.proceeds - held.cost)
    }

    /// The beta 23 click-through: buy one water for the Vesta buyer, arrive,
    /// sell two of the three preselected and keep one. Nothing may re-arm it.
    @Test func aPartialArrivalSaleNeverReArmsTheUnitsTheCaptainHeldBack() throws {
        var game = try OrderTestRun.pipit()
        let plan = try #require(FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
            .buyers(for: water, buying: 1).first { $0.destination == vesta })
        let three = CargoDisposal(selling: [water: 3])
        #expect(plan.spareCargo == .sellUnits(three))
        try game.send(.buy(commodity: water, quantity: 1, station: ceres, ship: game.ship))
        try game.send(.departVoyage(VoyageSelection(destination: vesta, burn: .economy, spareCargo: .sellUnits(three),
                                                    maximumFuelCost: 10_000), ship: game.ship))
        try game.send(.advanceTime(to: #require(game.state.activeJourney?.arrivesAt)))
        let arrived = game
        let first = try #require(ArrivalReport(state: game.state, catalog: game.catalog))
        #expect(first.defaultSelection == three)

        // Another window quotes the planned three before this one sells two.
        let other = try #require(ArrivalSale(state: game.state, selecting: three, catalog: game.catalog))
        let two = try #require(ArrivalSale(state: game.state, selecting: CargoDisposal(selling: [water: 2]), catalog: game.catalog))
        try game.send(#require(two.command))
        #expect(game.state.player.credits == two.cashAfter)
        #expect(game.state.player.boardedShip?.cargo == [water: 1, machine: 1])

        // What remains defaults to staying aboard: the button has nothing to
        // sell, so a second press is a no-op, and stale quotes are refused.
        func keepsTheRest(_ state: GameState, sourceLocation: SourceLocation = #_sourceLocation) throws {
            let report = try #require(ArrivalReport(state: state, catalog: game.catalog), sourceLocation: sourceLocation)
            #expect(report.defaultSelection.keepsEverything && report.defaultKeepAboard, sourceLocation: sourceLocation)
            let button = try #require(ArrivalSale(state: state, selecting: report.defaultSelection, catalog: game.catalog),
                                      sourceLocation: sourceLocation)
            #expect(button.command == nil, sourceLocation: sourceLocation)
            // More bids stay visible; nothing is hidden from a deliberate sale.
            #expect(report.offerable[water, default: 0] > 0 && report.offerable[water] == report.receipt.remaining[water],
                    sourceLocation: sourceLocation)
        }
        try keepsTheRest(game.state)
        game.reject(try #require(two.command))
        game.reject(try #require(other.command))

        // The same holds after a relaunch.
        let relaunched = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(
            SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog))).state
        try keepsTheRest(relaunched)

        // Selling one of a good through Market also holds back the rest of it.
        var market = arrived
        try market.send(.sell(commodity: water, quantity: 1, station: vesta, ship: market.ship))
        try keepsTheRest(market.state)
        // So does selling a different good: the planned water, untouched so
        // far, is not re-armed once the captain has acted on this arrival.
        var machinery = arrived
        try machinery.send(.sell(commodity: machine, quantity: 1, station: vesta, ship: machinery.ship))
        #expect(machinery.state.dockedReceipt?.remaining[water] == 3)
        try keepsTheRest(machinery.state)

        // A deliberate second sale is still one press, exactly once.
        let last = try #require(ArrivalSale(state: game.state, selecting: CargoDisposal(selling: [water: 1]), catalog: game.catalog))
        try game.send(#require(last.command))
        #expect(game.state.player.boardedShip?.cargo == [machine: 1])
        game.reject(try #require(last.command))
    }

    @Test func malformedStaleAndReplayedArrivalQuotesNeverSell() throws {
        var game = try OrderTestRun.vestaPassengerArrival()
        let one = try #require(ArrivalSale(state: game.state, selecting: CargoDisposal(selling: [water: 1]),
                                           catalog: game.catalog))
        let bid = one.bids[0]
        let journey = one.journey
        let settled = one.settled
        // Malformed quotes are refused before any arithmetic or side effect.
        func spot(_ item: CommodityID, _ quantity: Int, _ proceeds: Int = 1) -> CargoSale {
            CargoSale(basis: CargoBasis(commodity: item, quantity: quantity, cost: 0, openingQuantity: 0, openingCost: 0),
                      proceeds: proceeds, kind: .spot)
        }
        for bids in [[bid, bid], [spot(water, Int.max), spot(water, Int.max)], [spot(water, Int.max), spot(machine, Int.max)],
                     [spot(water, 0)], [spot(water, -1)], [spot(water, 1, -1)],
                     [CargoSale(basis: bid.basis, proceeds: bid.proceeds + 1, kind: .spot)],
                     [CargoSale(basis: bid.basis, proceeds: bid.proceeds, kind: .contract)],
                     [CargoSale(basis: bid.basis, proceeds: bid.proceeds, kind: .surrender)], []] {
            game.reject(.sellArrivalCargo(journey: journey, bids: bids, after: settled))
        }
        // A quote without the arrival's progress, or with another, is stale.
        game.reject(.sellArrivalCargo(journey: journey, bids: one.bids))
        game.reject(.sellArrivalCargo(journey: journey, bids: one.bids, after: settled + 1))
        game.reject(.sellArrivalCargo(journey: JourneyID(rawValue: "journey:other"), bids: one.bids, after: settled))

        // Two windows quote the same unit. Restore the market after the
        // first sale so the next unit prices identically on an identical
        // opening lot: only the arrival's progress tells the quotes apart.
        let listing = try #require(game.state.markets[vesta]?.listings[water])
        let second = try #require(one.command)
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
        try game.send(#require(one.command))
        game.state.markets[vesta]?.listings[water] = listing
        let again = try #require(ArrivalSale(state: game.state, selecting: CargoDisposal(selling: [water: 1]),
                                             catalog: game.catalog))
        #expect(again.bids == one.bids && again.settled == settled + 1)
        game.reject(second)
        // A quote taken in another window for a different good is stale too.
        var window = try OrderTestRun.vestaPassengerArrival()
        let machineQuote = try #require(ArrivalSale(state: window.state, selecting: CargoDisposal(selling: [machine: 1]),
                                                    catalog: window.catalog))
        try window.send(#require(one.command))
        window.reject(try #require(machineQuote.command))
        // The fresh quote sells exactly one more unit, once.
        try game.send(#require(again.command))
        #expect(game.state.dockedReceipt?.remaining == [water: 4, machine: 1])
        game.reject(try #require(again.command))

        // A save taken before the sale still honours the quote once, and
        // the progress it records refuses the replay after reloading.
        var loaded = game
        let decoded = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        loaded.state = decoded.state
        try loaded.send(second)
        let resaved = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(
            SaveEnvelope(savedAtUnixSeconds: 0, state: loaded.state, catalog: loaded.catalog)))
        loaded.state = resaved.state
        #expect(loaded.state.dockedReceipt?.settledUnits == settled + 1)
        loaded.reject(second)
    }

    @Test func aMixedFlightItemizesEachPaymentOnceAndSellsExactlyTheChosenUnits() throws {
        var run = try OrderTestRun(origin: .ownName)
        let job = try #require(run.state.board.offers.first { $0.lane.id.rawValue == "quiet.coolant" && $0.commission == nil })
        let offer = try #require(run.state.passengerOffers(catalog: run.catalog).first { $0.id == vesta })
        let solo = try #require(offer.parties.first { $0.seats == 1 && $0.baggage == 0 && $0.canBoard(at: run.now) })
        let traveler = try #require(offer.reserving([solo.id]))
        let missing = max(0, job.quantity - (run.state.player.boardedShip?.cargo[water] ?? 0))
        try run.send(.buy(commodity: water, quantity: missing + 2, station: ceres, ship: run.ship))
        let one = CargoDisposal(selling: [water: 1])
        let selection = VoyageSelection(destination: vesta, burn: .economy, offer: job, cabin: traveler,
                                        spareCargo: .sellUnits(one), maximumFuelCost: 10_000)
        #expect(try JSONDecoder().decode(VoyageSelection.self, from: JSONEncoder().encode(selection)) == selection)
        let plan = try run.state.voyagePlan(selection, catalog: run.catalog, planner: planner)
        let manifest = plan.forecast.manifest
        #expect(manifest.isCombined && plan.plannedSale == one && manifest.keptUnits == [water: 1])
        let quoted = StopAccount(plan: plan, cashBefore: run.state.player.credits)
        #expect(quoted.payments.job + quoted.payments.jobBonus == manifest.forecastContractPayment)
        #expect(quoted.payments.fares + quoted.payments.fareBonus == manifest.forecastFares)
        #expect(quoted.payments.fares == traveler.fare && quoted.payments.charterFare == 0)
        #expect(quoted.spotProceeds == manifest.forecastSpotProceeds && quoted.profit == plan.forecast.net)
        #expect(quoted.cashAfter == quoted.cashBefore.map { $0 - quoted.cashSpent + quoted.earnings })

        // The order preview and the manual launch record the same manifest.
        let leg = ScheduledLeg(plan: plan)
        #expect(leg.spareCargo == .sellUnits(one))
        let ordered = StopAccount(projection: try run.projected(leg), catalog: run.catalog)
        #expect(ordered.payments == quoted.payments && ordered.profit == quoted.profit)
        #expect(ordered.cashAfter == quoted.cashAfter)
        var manual = run
        try manual.send(.departVoyage(selection, ship: manual.ship))
        let flight = try #require(manual.state.activeJourney)
        #expect(flight.manifest == manifest)
        try manual.send(.advanceTime(to: flight.arrivesAt))
        // A manual flight never sells by itself. The ledger pre-selects
        // exactly the chosen unit; selling it completes the forecast.
        var receipt = try #require(manual.state.dockedReceipt)
        #expect(receipt.remaining == [water: 2] && receipt.sales.allSatisfy { $0.kind == .contract })
        let report = try #require(ArrivalReport(state: manual.state, catalog: manual.catalog))
        #expect(report.defaultSelection == one)
        let sale = try #require(ArrivalSale(state: manual.state, selecting: report.defaultSelection, catalog: manual.catalog))
        let reloaded = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(
            SaveEnvelope(savedAtUnixSeconds: 0, state: manual.state, catalog: manual.catalog)))
        manual.state = reloaded.state
        try manual.send(#require(sale.command))
        receipt = try #require(manual.state.dockedReceipt)
        let actual = StopAccount(receipt: receipt, cashAfter: manual.state.player.credits)
        #expect(actual.payments == quoted.payments && actual.profit == quoted.profit)
        #expect(actual.kept == [water: 1] && actual.cashAfter == quoted.cashAfter)
        #expect(ArrivalReport(state: manual.state, catalog: manual.catalog)?.defaultSelection == .keepAll)

        // The same choice as an order sells the unit on arrival itself.
        try run.send(.schedule(.route([leg]), ship: run.ship))
        let routed = try run.sleep().state
        let done = try #require(routed.ledger.latest)
        #expect(done.sales.filter { $0.kind == .spot }.map(\.basis.quantity) == [1])
        #expect(StopAccount(receipt: done).payments == quoted.payments && done.realizedNet == quoted.profit)
        #expect(routed.player.credits == quoted.cashAfter)
    }

    @Test func charterFaresLateJobsAndMissedPartiesAreItemizedOnce() throws {
        var run = try OrderTestRun(origin: .ownName)
        let charter = try #require(run.state.board.offers.first { $0.lane.id == .reliefEngineer })
        let fare = try #require(charter.lane.passenger?.fare)
        let missing = max(0, charter.quantity - (run.state.player.boardedShip?.cargo[water] ?? 0))
        if missing > 0 { try run.send(.buy(commodity: water, quantity: missing, station: ceres, ship: run.ship)) }
        let alone = VoyageSelection(destination: mars, burn: .economy, offer: charter, maximumFuelCost: 10_000)
        let plan = try run.state.voyagePlan(alone, catalog: run.catalog, planner: planner)
        let quoted = StopAccount(plan: plan)
        #expect(quoted.payments.charterFare == fare && quoted.payments.fares == 0)
        #expect(quoted.payments.job + quoted.payments.charterFare == charter.lane.payment)
        #expect(quoted.payments.total == plan.forecast.manifest.forecastContractPayment)
        try run.send(.departVoyage(alone, ship: run.ship))
        try run.send(.advanceTime(to: #require(run.state.activeJourney?.arrivesAt)))
        let receipt = try #require(run.state.ledger.latest)
        let actual = StopAccount(receipt: receipt)
        #expect(actual.payments == quoted.payments && receipt.passengerFare == fare)
        #expect(actual.payments.total == receipt.deliveryPayment)

        // Missed deadlines pay nothing and say so; nothing is counted twice.
        let manifest = receipt.manifest
        let late = StopAccount.Payments(manifest, jobPaid: 0, faresPaid: 0, throughJobs: [])
        #expect(late.jobMissed && late.total == 0 && !late.faresMissed)
    }

    @Test func aTwoStopOrderReconcilesEachStopAndTheWholeVoyage() throws {
        var game = try OrderTestRun.pipit()
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        let cabin = try #require(PassengerDesk(state: game.state, catalog: game.catalog, planner: planner)
            .departures.first { $0.offer.id == vesta }?.now)
        var outbound = ScheduledLeg(plan: cabin)
        #expect(outbound.spareCargo == .keep && outbound.minimumSpotProceeds == nil)
        // The captain names the water. The machine stays aboard.
        outbound.spareCargo = .sellUnits(CargoDisposal(selling: [water: 6]))
        outbound.minimumSpotProceeds = 1
        let first = try game.projected(outbound)
        #expect(first.arrival.player.boardedShip?.cargo == [machine: 1])

        let job = try game.offer("quiet.cutters", in: first.arrival)
        let home = ScheduledLeg(origin: vesta, destination: ceres, burn: .express, departure: first.flight.arrivesAt,
                                latestDeparture: job.acceptUntil, offer: job,
                                purchases: [.init(item: machine, quantity: 3, unitCeiling: 999)],
                                maximumSpend: 5_000, spareCargo: .keep)
        let second = try game.projected(home, from: first.arrival)
        let forecast = VoyageAccounts(projections: [first, second], catalog: game.catalog)
        #expect(forecast.cashBefore == game.state.player.credits)
        #expect(forecast.cashAfter == 4_599)
        #expect(forecast.stops[0].cashAfter == forecast.stops[1].cashBefore)
        #expect(forecast.profit == first.net + second.net)
        #expect(forecast.cargoBought == second.purchases.reduce(0) { $0 + $1.total })
        #expect(forecast.stops[0].spotProceeds == first.spotProceeds && forecast.stops[0].kept == [machine: 1])
        #expect(forecast.stops[0].payments.fares > 0 && forecast.stops[1].payments.job == job.lane.payment)
        #expect(forecast.kept.isEmpty && forecast.carriedCost == 0)
        for stop in forecast.stops {
            #expect(stop.cashAfter == stop.cashBefore.map { $0 - stop.cashSpent + stop.earnings })
        }

        try game.send(.schedule(.route([outbound, home]), ship: game.ship))
        let result = try game.sleep().state
        #expect(result.player.credits == 4_599)
        let receipts = Array(result.ledger.voyages.prefix(2).reversed())
        let actual = VoyageAccounts(receipts.map { StopAccount(receipt: $0) })
        #expect(actual.profit == forecast.profit)
        for (done, planned) in zip(actual.stops, forecast.stops) {
            #expect(done.profit == planned.profit && done.payments == planned.payments)
            #expect(done.spotProceeds == planned.spotProceeds)
            #expect(done.costOfGoods == planned.costOfGoods && done.fuelBurned == planned.fuelBurned)
            #expect(done.kept == planned.kept && done.carriedCost == planned.carriedCost)
        }
        let report = try #require(result.orders.lastReport)
        #expect(report.net == actual.profit && report.cashChange == 4_599 - game.state.player.credits)
    }

    @Test func dispositionsSaveDurablyAndRejectImpossibleQuantities() throws {
        let game = try OrderTestRun.pipit()
        let job = try game.offer("quiet.coolant")
        var leg = ScheduledLeg(origin: ceres, destination: vesta, burn: .express, departure: game.now,
                               latestDeparture: game.now, offer: job,
                               purchases: [.init(item: water, quantity: 4, unitCeiling: 99)], maximumSpend: 500,
                               minimumSpotProceeds: 0, spareCargo: .sellUnits(CargoDisposal(selling: [machine: 1])))
        let data = try JSONEncoder().encode(leg)
        #expect(try JSONDecoder().decode(ScheduledLeg.self, from: data) == leg)
        // An older save has no disposition and keeps its floor's meaning.
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["spareCargo"] = nil
        let legacy = try JSONDecoder().decode(ScheduledLeg.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.spareCargo == nil && legacy.minimumSpotProceeds == 0)
        #expect(legacy.offered(from: [water: 2, machine: 1]) == [water: 2, machine: 1])
        #expect(leg.offered(from: [water: 2, machine: 1]) == [machine: 1])

        // The disposition keeps #2's encoding for keep and sell.
        for (choice, json) in [(SpareCargoDisposition.keep, #"{"keep":{}}"#), (.sell, #"{"sell":{}}"#)] {
            #expect(String(decoding: try JSONEncoder().encode(choice), as: UTF8.self) == json)
            #expect(try JSONDecoder().decode(SpareCargoDisposition.self, from: Data(json.utf8)) == choice)
        }
        for bad in [#"{"sellUnits":{"lines":[]}}"#, #"{"keep":{},"sell":{}}"#, #"{}"#,
                    #"{"sellUnits":{"lines":[{"item":"commodity.water","quantity":0}]}}"#] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(SpareCargoDisposition.self, from: Data(bad.utf8)) }
        }
        for bad in [#"{"lines":[{"item":"commodity.water","quantity":0}]}"#,
                    #"{"lines":[{"item":"commodity.water","quantity":-3}]}"#,
                    #"{"lines":[{"item":"commodity.water","quantity":1},{"item":"commodity.machinery","quantity":1}]}"#,
                    #"{"lines":[{"item":"commodity.water","quantity":1},{"item":"commodity.water","quantity":1}]}"#] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(CargoDisposal.self, from: Data(bad.utf8)) }
        }
        #expect(CargoDisposal(selling: [water: 0, machine: -2]) == .keepAll)
        #expect(SpareCargoDisposition.selling(.keepAll) == .keep)
        #expect(CargoDisposal(selling: [water: 4]).setting(water, to: -1) == .keepAll)
        #expect(CargoDisposal(selling: [water: Int.max, machine: Int.max]).quantity == Int.max)

        let ship = try #require(game.state.player.boardedShip)
        try leg.check(for: ship, catalog: game.catalog)
        for disposal in [CargoDisposal(selling: [machine: Int.max]),
                         CargoDisposal(selling: [CommodityID(rawValue: "commodity.unknown"): 1]), .keepAll] {
            var invalid = leg
            invalid.spareCargo = .sellUnits(disposal)
            #expect(throws: CommandRejection.self) { try invalid.check(for: ship, catalog: game.catalog) }
        }
        var keepWithFloor = leg
        keepWithFloor.spareCargo = .keep
        #expect(throws: CommandRejection.self) { try keepWithFloor.check(for: ship, catalog: game.catalog) }
        leg.minimumSpotProceeds = nil
        #expect(throws: CommandRejection.self) { try leg.check(for: ship, catalog: game.catalog) }
        // An approved order that names a missing good stops without selling.
        leg.minimumSpotProceeds = 0
        leg.spareCargo = .sellUnits(CargoDisposal(selling: [machine: 2]))
        game.reject(.schedule(.route([leg]), ship: game.ship))
    }
}
