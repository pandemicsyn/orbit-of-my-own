import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private extension OrderTestRun {
    var accounts: CaptainAccounts { .init(state: state, catalog: catalog) }
}

struct CaptainAccountsTests {
    @Test func approvedCeilingsAndUnsoldLotsAreNeverBookedAsRevenue() throws {
        var game = try OrderTestRun(sellSpare: false)
        let start = game.accounts
        let first = try game.first(wait: 3)
        try game.send(.schedule(.route([first]), ship: game.ship))
        #expect(game.accounts.orderLimit == first.maximumSpend)
        #expect(game.accounts.balance == start.balance)
        #expect(game.accounts.assets == start.assets)
        try game.send(.advanceTime(to: first.departure))
        #expect(game.accounts.orderLimit == 0)
        #expect(game.accounts.recent.isEmpty)
        #expect(game.accounts.holdings.first?.station == nil)
        #expect(ArrivalReport(state: game.state, catalog: game.catalog) == nil)
        let flight = try #require(game.state.activeJourney)
        try game.send(.advanceTime(to: flight.arrivesAt))
        let arrival = game.accounts
        let before = try #require(arrival.recent.last)
        #expect(before.id == .voyage(flight.id))
        #expect(before.net == before.proceeds - before.cargoCost - before.fuelCost - before.fees)
        #expect(before.netPerDay == Double(before.net) * 86_400 / Double(before.duration))
        #expect(before.unsold > 0)
        #expect(ArrivalReport(state: game.state, catalog: game.catalog)?.defaultKeepAboard == true)
        let bids = try game.state.arrivalBids(catalog: game.catalog)
        let proceeds = bids.reduce(0) { $0 + $1.proceeds }
        let basis = bids.reduce(0) { $0 + $1.basis.cost }
        #expect(proceeds > 0)
        try game.send(.sellArrivalCargo(journey: flight.id))
        let sold = game.accounts
        #expect(sold.recent.count == 1)
        #expect(sold.recent.last?.net == before.net + proceeds - basis)
        #expect(sold.balance == arrival.balance + proceeds)
        #expect(sold.cargoCost == arrival.cargoCost - basis)
        #expect(sold.assets == arrival.assets + proceeds - basis)
        #expect(sold.inflow - sold.outflow == sold.cash.change)
        #expect(sold.balance - start.balance == sold.cash.change - start.cash.change)
        let restored = try game.sleep(0)
        #expect(CaptainAccounts(state: restored.state, catalog: game.catalog) == sold)
    }

    @Test func paidCabinsContributeToDeliveriesOnlyOnce() throws {
        var game = try OrderTestRun()
        let hull = try #require(game.catalog.hulls[.init(rawValue: "hull.manta")])
        game.state.player.currentStation = .init(rawValue: "station.callisto-freeport")
        game.state.player.ownedShips[game.ship] = hull.stockShip(id: game.ship, serial: 1)
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let board = PassengerDesk(state: game.state, catalog: game.catalog, planner: planner)
        let plan = try #require(board.departures.first { $0.now?.affordable == true }?.now)
        let original = game.accounts
        try game.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        try game.send(.advanceTime(to: flight.arrivesAt))
        let final = game.accounts
        let report = try #require(ArrivalReport(state: game.state, catalog: game.catalog))
        #expect(report.dueAt == plan.cabin?.dueAt)
        #expect(report.duration == final.recent.last?.duration)
        #expect(final.passengerIncome > 0)
        #expect(final.inflow - original.inflow == final.passengerIncome)
        #expect(final.recent.last?.proceeds == final.passengerIncome)
        #expect(final.balance == original.balance + final.passengerIncome - plan.forecast.topUpCost)
    }

    @Test func shiftProceedsAndSupplyCostsReconcileWithTheShipLog() throws {
        var game = try OrderTestRun(sellSpare: false)
        let original = game.accounts
        let shift = try #require(planner.beltForecast(from: game.state, catalog: game.catalog, sellAtClaim: false).shift)
        try game.send(.startBeltShift(shift))
        #expect(game.accounts.recent.isEmpty)
        try game.send(.advanceTime(to: shift.arrival))
        let final = game.accounts
        let run = try #require(final.recent.last)
        #expect(run.id == .belt(shift.id))
        #expect(run.proceeds == shift.proceeds)
        #expect(run.net == run.proceeds - run.cargoCost - run.fuelCost)
        #expect(run.net == final.holdings.first?.ship.record.captain.net)
        #expect(final.balance == original.balance - shift.spend + shift.proceeds)
        #expect(final.cash.change == final.balance - original.balance)
    }

    @Test func anEmptyRegisterAndAnOffsiteShipUseCostAndCondition() throws {
        var game = try OrderTestRun()
        let original = game.accounts
        #expect(original.recent.isEmpty)
        var parked = try #require(game.state.player.boardedShip)
        let hull = try #require(game.catalog.hulls[parked.hull])
        parked.id = .init(rawValue: "ship.parked")
        parked.berth = .init(rawValue: "station.mars-arcadia-exchange")
        parked.condition = 30
        game.state.player.ownedShips[parked.id] = parked
        let final = game.accounts
        #expect(final.hullValue - original.hullValue == hull.tradeValue(at: 30))
        #expect(final.cargoCost == 2 * original.cargoCost)
        #expect(final.assets == final.balance + final.hullValue + final.cargoCost)
        #expect(final.holdings.last?.station == parked.berth)
        #expect(final.cash == original.cash)
    }
}
