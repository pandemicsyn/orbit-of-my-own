import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let water = CommodityID(rawValue: "commodity.water")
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
        let express = try game.quote(to: vesta, .express)
        // Jobs and Flight quote the job from the board before buying.
        let plan = try game.state.loadPlan(for: express, buying: [water: 4], offer: job,
                                           catalog: game.catalog, planner: planner)
        #expect(plan.forecast.net == 809)
        #expect(plan.disposal == .keepAll)
        #expect(plan.forecast.manifest.keptUnits == [machine: 1])
        // Flight after buying by hand gives the identical manifest.
        var bought = game
        try bought.send(.buy(commodity: water, quantity: 4, station: ceres, ship: bought.ship))
        let manual = try bought.state.forecast(bought.quote(to: vesta, .express), catalog: game.catalog, offer: job)
        #expect(manual.manifest == plan.forecast.manifest)
        // Orders take the same plan and keep the machinery.
        let leg = ScheduledLeg(plan: plan)
        #expect(leg.minimumSpotProceeds == nil && leg.disposal == nil)
        let order = try game.projected(leg)
        #expect(order.net == plan.forecast.net)

        let quoted = StopAccount(plan: plan, cashBefore: game.state.player.credits)
        let ordered = StopAccount(projection: order, catalog: game.catalog)
        #expect(quoted.contracted == job.lane.payment && quoted.bonuses == job.lane.priorityBonus)
        #expect(quoted.spotProceeds == 0 && quoted.profit == 809)
        #expect(quoted.costOfGoods == 97 && quoted.fuelBurned == 224 && quoted.cargoBought == 63)
        #expect(quoted.kept == [machine: 1] && quoted.carriedCost == 389)
        #expect(quoted.keptBidProceeds == 178 && quoted.profitIfKeptSold == 598)
        for (a, b) in [(quoted.contracted, ordered.contracted), (quoted.bonuses, ordered.bonuses),
                       (quoted.spotProceeds, ordered.spotProceeds), (quoted.costOfGoods, ordered.costOfGoods),
                       (quoted.fuelBurned, ordered.fuelBurned), (quoted.fuelBought, ordered.fuelBought),
                       (quoted.profit, ordered.profit), (quoted.cargoBought ?? -1, ordered.cargoBought ?? -2),
                       (quoted.carriedCost, ordered.carriedCost)] {
            #expect(a == b)
        }
        #expect(quoted.cashAfter == ordered.cashAfter && quoted.keptBids == ordered.keptBids)

        // Selling the machine is a separate, explicit line. It costs 211 cr.
        var selling = leg
        selling.minimumSpotProceeds = 0
        selling.disposal = CargoDisposal(selling: [machine: 1])
        let sold = try game.projected(selling)
        #expect(sold.net == 598)
        #expect(sold.net - order.net == quoted.profitIfKeptSold! - quoted.profit)
        #expect(sold.arrival.player.boardedShip?.cargo.isEmpty == true)

        try game.send(.schedule(.route([leg]), ship: game.ship))
        let result = try game.sleep().state
        let receipt = try #require(result.ledger.latest)
        #expect(receipt.realizedNet == 809 && receipt.manifest.forecastNet == 809)
        #expect(receipt.manifest.keepExtras == true)
        #expect(result.player.boardedShip?.cargo == [machine: 1])
        let actual = StopAccount(receipt: receipt, cashAfter: result.player.credits)
        #expect(actual.source == .actual && actual.profit == ordered.profit)
        #expect(actual.contracted == ordered.contracted && actual.bonuses == ordered.bonuses)
        #expect(actual.costOfGoods == ordered.costOfGoods && actual.fuelBurned == ordered.fuelBurned)
        #expect(actual.kept == ordered.kept && actual.carriedCost == ordered.carriedCost)
        #expect(actual.cashAfter == ordered.cashAfter)
        #expect(StopAccount(departureEstimateOf: receipt).profit == actual.profit)
        // The arrival ledger starts from the same plan: nothing selected.
        let report = try #require(ArrivalReport(state: result, catalog: game.catalog))
        #expect(report.defaultSelection == .keepAll && report.defaultKeepAboard)
    }

    @Test func anOrderSaleIsNeverOfferedAgainAndASpareFloorNeverCancelsTheJob() throws {
        var game = try OrderTestRun.pipit()
        let job = try game.offer("quiet.coolant")
        // Free the hold, then carry two spare water. The plan sells one.
        try game.send(.sell(commodity: machine, quantity: 1, station: ceres, ship: game.ship))
        let one = CargoDisposal(selling: [water: 1])
        let plan = try game.state.loadPlan(for: game.quote(to: vesta, .express), buying: [water: 6], offer: job,
                                           catalog: game.catalog, planner: planner, sale: .exactly(one))
        #expect(plan.disposal == one)
        #expect(plan.forecast.manifest.keptUnits == [water: 1])
        let leg = ScheduledLeg(plan: plan)
        #expect(leg.disposal == one && leg.minimumSpotProceeds != nil)
        // The quote prices the kept water after the planned unit, as the
        // order preview does once that unit is actually sold.
        let quoted = StopAccount(plan: plan, cashBefore: game.state.player.credits)
        let ordered = StopAccount(projection: try game.projected(leg), catalog: game.catalog)
        #expect(quoted.keptBids == ordered.keptBids && quoted.keptBids != nil)
        #expect(quoted.profit == ordered.profit && quoted.fuelBought == ordered.fuelBought)
        #expect(quoted.cashAfter == ordered.cashAfter)
        #expect(quoted.cashAfter == quoted.cashBefore.map { $0 - quoted.cashSpent + quoted.earnings })

        var strict = game
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let result = try game.sleep().state
        let receipt = try #require(result.ledger.latest)
        #expect(receipt.sales.filter { $0.kind == .spot }.map(\.basis.quantity) == [1])
        #expect(result.player.boardedShip?.cargo == [water: 1])
        #expect(receipt.realizedNet == ordered.profit)
        // The order already sold its unit. The ledger offers nothing again.
        let report = try #require(ArrivalReport(state: result, catalog: game.catalog))
        #expect(report.defaultSelection == .keepAll && report.defaultKeepAboard)

        // A spare-goods floor the bids cannot reach never cancels signed
        // work. The job flies and pays, and the spare water stays aboard.
        var high = leg
        high.minimumSpotProceeds = 1_000_000
        try strict.send(.schedule(.route([high]), ship: strict.ship))
        let kept = try strict.sleep().state
        #expect(kept.ledger.latest?.manifest.contract == job)
        #expect(kept.ledger.latest?.sales.filter { $0.kind == .spot }.isEmpty == true)
        #expect(kept.player.boardedShip?.cargo == [water: 2])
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
            #expect(first.disposal == later.disposal && first.disposal.goods == [water])
            #expect(first.forecast.manifest.keptUnits[machine] == 1)
            let early = ScheduledLeg(plan: first), late = ScheduledLeg(plan: later)
            #expect(early.disposal == late.disposal && early.minimumSpotProceeds == late.minimumSpotProceeds)
            #expect(early.purchases.count == 1 && late.purchases.isEmpty)
            guard first.affordable, first.forecast.net > 0 else { continue }
            let p1 = try game.projected(early), p2 = try bought.projected(late)
            #expect(p1.net == p2.net && p1.spotProceeds == p2.spotProceeds)
            #expect(p1.arrival.player.credits == p2.arrival.player.credits)
            #expect(p1.arrival.player.boardedShip?.cargo == [machine: 1])
            #expect(p2.arrival.player.boardedShip?.cargo == [machine: 1])
            // A pre-beta-23 order with a floor but no disposal sold everything.
            var legacy = early
            legacy.disposal = nil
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
        #expect(everything.bids == report.bids)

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

        // Malformed quotes are refused without side effects.
        let bid = three.bids[0]
        let doubled = GameCommand.sellArrivalCargo(journey: three.journey, bids: [bid, bid])
        game.reject(doubled)
        let zero = CargoSale(basis: CargoBasis(commodity: water, quantity: 0, cost: 0, openingQuantity: 0, openingCost: 0),
                             proceeds: 0, kind: .spot)
        game.reject(.sellArrivalCargo(journey: three.journey, bids: [zero]))
        let inflated = CargoSale(basis: bid.basis, proceeds: bid.proceeds + 1, kind: .spot)
        game.reject(.sellArrivalCargo(journey: three.journey, bids: [inflated]))
        let contract = CargoSale(basis: bid.basis, proceeds: bid.proceeds, kind: .contract)
        game.reject(.sellArrivalCargo(journey: three.journey, bids: [contract]))
        #expect(ArrivalSale(state: game.state, selecting: CargoDisposal(selling: [water: 99]), catalog: game.catalog)?
            .bids.first?.basis.quantity == 6)

        try game.send(#require(three.command))
        var receipt = try #require(game.state.dockedReceipt)
        #expect(receipt.remaining == [water: 3, machine: 1])
        #expect(game.state.player.boardedShip?.cargo == [water: 3, machine: 1])
        #expect(receipt.realizedNet == three.netAfter && game.state.player.credits == three.cashAfter)
        // The same quote cannot sell twice: the next three units price differently.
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

    @Test func aTwoStopOrderReconcilesEachStopAndTheWholeVoyage() throws {
        var game = try OrderTestRun.pipit()
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        let cabin = try #require(PassengerDesk(state: game.state, catalog: game.catalog, planner: planner)
            .departures.first { $0.offer.id == vesta }?.now)
        var outbound = ScheduledLeg(plan: cabin)
        #expect(outbound.disposal == nil)
        // The suggested sale reads the projected Vesta bids: water covers its
        // cost, the machine does not.
        let suggested = try planner.standardDisposal(for: outbound, from: game.state, catalog: game.catalog)
        #expect(suggested == CargoDisposal(selling: [water: 6]))
        outbound.disposal = suggested
        outbound.minimumSpotProceeds = 1
        let first = try game.projected(outbound)
        #expect(first.arrival.player.boardedShip?.cargo == [machine: 1])

        let job = try game.offer("quiet.cutters", in: first.arrival)
        let home = ScheduledLeg(origin: vesta, destination: ceres, burn: .express, departure: first.flight.arrivesAt,
                                latestDeparture: job.acceptUntil, offer: job,
                                purchases: [.init(item: machine, quantity: 3, unitCeiling: 999)],
                                maximumSpend: 5_000)
        let second = try game.projected(home, from: first.arrival)
        let forecast = VoyageAccounts(projections: [first, second], catalog: game.catalog)
        #expect(forecast.cashBefore == game.state.player.credits)
        #expect(forecast.cashAfter == 4_599)
        #expect(forecast.stops[0].cashAfter == forecast.stops[1].cashBefore)
        #expect(forecast.profit == first.net + second.net)
        #expect(forecast.cargoBought == second.purchases.reduce(0) { $0 + $1.total })
        #expect(forecast.stops[0].spotProceeds == first.spotProceeds && forecast.stops[0].kept == [machine: 1])
        #expect(forecast.kept.isEmpty && forecast.carriedCost == 0)

        try game.send(.schedule(.route([outbound, home]), ship: game.ship))
        let result = try game.sleep().state
        #expect(result.player.credits == 4_599)
        let receipts = Array(result.ledger.voyages.prefix(2).reversed())
        let actual = VoyageAccounts(receipts.map { StopAccount(receipt: $0) })
        #expect(actual.profit == forecast.profit)
        for (done, planned) in zip(actual.stops, forecast.stops) {
            #expect(done.profit == planned.profit && done.contracted == planned.contracted)
            #expect(done.bonuses == planned.bonuses && done.spotProceeds == planned.spotProceeds)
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
                               minimumSpotProceeds: 0, disposal: CargoDisposal(selling: [machine: 1]))
        let data = try JSONEncoder().encode(leg)
        #expect(try JSONDecoder().decode(ScheduledLeg.self, from: data) == leg)
        // An older save has no disposal and keeps its floor's meaning.
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["disposal"] = nil
        let legacy = try JSONDecoder().decode(ScheduledLeg.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.disposal == nil && legacy.minimumSpotProceeds == 0)
        #expect(legacy.offered(from: [water: 2, machine: 1]) == [water: 2, machine: 1])
        #expect(leg.offered(from: [water: 2, machine: 1]) == [machine: 1])

        for bad in [#"{"lines":[{"item":"commodity.water","quantity":0}]}"#,
                    #"{"lines":[{"item":"commodity.water","quantity":-3}]}"#,
                    #"{"lines":[{"item":"commodity.water","quantity":1},{"item":"commodity.machinery","quantity":1}]}"#,
                    #"{"lines":[{"item":"commodity.water","quantity":1},{"item":"commodity.water","quantity":1}]}"#] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(CargoDisposal.self, from: Data(bad.utf8)) }
        }
        #expect(CargoDisposal(selling: [water: 0, machine: -2]) == .keepAll)
        #expect(CargoDisposal(selling: [water: 4]).setting(water, to: -1) == .keepAll)
        #expect(CargoDisposal(selling: [water: Int.max, machine: Int.max]).quantity == Int.max)

        let ship = try #require(game.state.player.boardedShip)
        try leg.check(for: ship, catalog: game.catalog)
        for disposal in [CargoDisposal(selling: [machine: Int.max]),
                         CargoDisposal(selling: [CommodityID(rawValue: "commodity.unknown"): 1])] {
            var invalid = leg
            invalid.disposal = disposal
            #expect(throws: CommandRejection.self) { try invalid.check(for: ship, catalog: game.catalog) }
        }
        leg.minimumSpotProceeds = nil
        #expect(throws: CommandRejection.self) { try leg.check(for: ship, catalog: game.catalog) }
        // An approved order that names a missing good stops without selling.
        leg.minimumSpotProceeds = 0
        leg.disposal = CargoDisposal(selling: [machine: 2])
        game.reject(.schedule(.route([leg]), ship: game.ship))
    }
}
