import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private extension OrderTestRun {
    static func cleared(_ origin: CaptainOrigin = .dockworker) throws -> OrderTestRun {
        var game = try OrderTestRun(origin: origin)
        let leg = try game.first()
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
        try game.send(.setPaused(false))
        #expect(game.state.player.boardedShip?.lots.isEmpty == true)
        return game
    }

    var standing: StandingOrders {
        StandingOrders(home: state.player.currentStation!, trips: 30, maximumSpend: 6_000, cashReserve: 200,
                       fuelReserve: 2, minimumNet: 20, waitDays: 30, service: true)
    }
}

struct StandingOrdersTests {
    @Test func savingsStopChecksSettledCashAndSurvivesAChangeOfTarget() throws {
        var game = try OrderTestRun.cleared()
        let id = ShipHullID(rawValue: "hull.mule")
        try game.send(.saveFor(id))
        let target = try #require(game.state.savings(in: game.catalog))
        #expect(target.goal == 25_000 && target.needed == 25_000 - game.state.player.credits)
        var orders = game.standing
        orders.stopAtCash = game.state.player.credits
        game.reject(.schedule(.standing(orders), ship: game.ship))
        orders.stopAtCash = target.goal
        try game.send(.schedule(.standing(orders), ship: game.ship))
        try game.send(.saveFor(nil))
        #expect(game.state.savingsTarget == nil)
        let resumed = try game.sleep(60 * 60 * 24 * 14).state
        let summary = try #require(resumed.orders.standing)
        #expect(summary.end?.kind == .arrived)
        #expect(summary.terms.stopAtCash == 25_000)
        #expect(summary.arrived < orders.trips)
        #expect(resumed.player.credits >= 25_000)
        #expect(resumed.orders.active == nil && resumed.isPaused && resumed.player.ownedShips.count == 1)
        try resumed.checkOrders(catalog: game.catalog)
        try resumed.checkCaptain(catalog: game.catalog)
        game.state = resumed
        #expect(try game.sleep().state == resumed)
    }

    @Test func oneLongRunMatchesEveryInterceptAndOutlivesBothReceiptLogs() throws {
        var game = try OrderTestRun.cleared()
        var line = game.standing
        line.pace = .longRun
        let sent = game.state.player.credits
        let preview = try planner.nextStandingLoad(line, from: game.state, catalog: game.catalog)
        try game.send(.schedule(.standing(line), ship: game.ship))
        #expect(game.state.schedule.baseRate == 288)
        #expect(game.state.activeJourney?.destination == preview.plan.destination)
        #expect(sent - game.state.player.credits == preview.spent)
        let full = try game.sleep(60 * 60 * 24 * 14)
        #expect(full.report.qualifications.contains(.band(.small)))
        #expect(!full.report.qualifications.contains(.band(.medium)))
        var arrivals = 0
        while let run = game.state.orders.active {
            #expect(run.ship == game.ship)
            #expect(game.state.player.credits >= line.cashReserve)
            if let active = game.state.activeJourney {
                #expect(active.projectedArrivalFuel >= line.fuelReserve)
                #expect(active.manifest.contract?.eventID == nil)
                #expect(active.manifest.contract?.commission == nil)
                #expect(active.manifest.passengers == nil)
                #expect(active.manifest.contract != nil)
                arrivals += 1
            }
            let step = try #require(game.state.schedule.nextBoundary)
            try game.send(.advanceTime(to: step))
            if arrivals == 12 {
                try game.send(.setPaused(true))
                #expect(try game.sleep().state == game.state)
                try game.send(.setPaused(false))
            }
        }
        let summary = try #require(game.state.orders.standing)
        #expect(summary.arrived == arrivals && arrivals == line.trips)
        #expect(!game.state.orders.entries.contains { $0.kind == .approved })
        #expect(summary.net > 0 && summary.serviceCost > 0)
        #expect(game.state.orders.lastReport?.legs == arrivals)
        #expect(game.state.orders.lastReport?.net == summary.net)
        #expect(summary.cashChange == game.state.player.credits - sent)
        #expect(game.state.isPaused && game.state == full.state)
        #expect(full.events.count == arrivals)
    }

    @Test func ceilingAndReserveProtectServiceAndCargoTogether() throws {
        var game = try OrderTestRun.cleared()
        var line = game.standing
        line.maximumSpend = 1
        line.waitDays = 0
        line.cashReserve = game.state.player.credits
        let wallet = game.state.player
        let before = game.state.markets
        let ledger = game.state.ledger
        try game.send(.schedule(.standing(line), ship: game.ship))
        #expect(game.state.orders.latest?.kind == .stopped)
        #expect(game.state.orders.active == nil && game.state.orders.revision == nil)
        #expect(!game.state.isPaused)
        #expect(game.state.schedule.baseRate == 1)
        #expect(wallet == game.state.player && ledger == game.state.ledger && before == game.state.markets)
        #expect(game.state.orders.standing?.cashChange == 0)
        #expect(game.state.orders.standing?.serviceCost == 0)
    }

    @Test func unavailableWorkWaitsToAnExactCutoffThenReturnsToRealTime() throws {
        var game = try OrderTestRun.cleared()
        var line = game.standing
        line.minimumNet = 1_000_000
        line.waitDays = 13
        let start = game.now
        let wallet = game.state.player
        try game.send(.schedule(.standing(line), ship: game.ship))
        #expect(game.state.orders.latest?.kind == .waiting)
        #expect(game.state.schedule.baseRate == 1_440)
        #expect(game.state.schedule.nextBoundary == start.addingDays(6))
        let away = try game.sleep(13 * 60 + 98)
        #expect(away.state.currentTime.elapsedSeconds == start.addingDays(13).elapsedSeconds + 98)
        #expect(away.state.orders.standing?.waits == 1)
        #expect(away.state.player == wallet)
        #expect(away.state.orders.lastReport?.last.kind == .stopped)
        #expect(away.state.schedule.baseRate == 1)
    }

    @Test func cancelledSpotTripFinishesWithoutSellingOrRebooking() throws {
        var game = try OrderTestRun.cleared()
        var line = game.standing
        line.work = .market
        line.pace = .flight
        try game.send(.schedule(.standing(line), ship: game.ship))
        let booked = try #require(game.state.activeJourney)
        let hold = try #require(game.state.player.boardedShip?.lots)
        #expect(!hold.isEmpty && booked.manifest.contract == nil)
        #expect(game.state.schedule.baseRate == 86_400)
        try game.send(.cancelOrders)
        #expect(game.state.activeJourney == booked)
        #expect(game.state.orders.standing?.end?.kind == .cancelled)
        try game.send(.advanceTime(to: booked.arrivesAt))
        #expect(game.state.player.boardedShip?.lots == hold)
        #expect(game.state.orders.active == nil && game.state.orders.standing?.arrived == 0)
        game.reject(.schedule(.standing(line), ship: game.ship))
    }

    @Test func aNewPriceShockKeepsTheWholeLoadAndEndsTheLine() throws {
        var game = try OrderTestRun.cleared()
        var line = game.standing
        line.work = .market
        try game.send(.schedule(.standing(line), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        let cargo = try #require(game.state.player.boardedShip?.lots.first)
        game.catalog.stations[flight.destination]?.marketRules[cargo.commodity]?.basePrice = 1
        let wallet = game.state.player.credits
        try game.send(.advanceTime(to: flight.arrivesAt.addingDays(1)))
        #expect(game.state.player.currentStation == flight.destination)
        #expect(game.state.orders.standing?.end?.kind == .stopped)
        #expect(game.state.orders.latest?.message.contains("kept aboard") == true)
        #expect(game.state.player.credits == wallet && game.state.currentTime == flight.arrivesAt)
        #expect(game.state.ledger.latest?.sales.isEmpty == true)
        #expect(game.state.player.boardedShip?.cargo[cargo.commodity] == flight.manifest.quantity)
    }

    @Test func fixedDestinationAndPassengersStayWithinPermission() throws {
        var game = try OrderTestRun.cleared(.ownName)
        var line = game.standing
        line.work = .passengers
        line.trips = 2
        line.minimumNet = 1
        line.service = false
        let first = try planner.nextStandingLoad(line, from: game.state, catalog: game.catalog)
        line.otherPort = first.plan.destination
        try game.send(.schedule(.standing(line), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(flight.destination == line.otherPort && flight.manifest.passengers != nil)
        #expect(flight.manifest.quantity == 0 && flight.manifest.contract == nil)
        try game.send(.advanceTime(to: flight.arrivesAt))
        if let second = game.state.activeJourney {
            #expect(second.destination == line.home && second.manifest.passengers != nil)
        } else {
            #expect(game.state.orders.latest?.kind == .waiting || game.state.orders.latest?.kind == .stopped)
        }
    }

    @Test func aRehearsalUsesCurrentOrdersButNeverChangesTheirBudgetOrBooking() throws {
        var game = try OrderTestRun.cleared()
        var line = game.standing
        line.work = .market
        try game.send(.schedule(.standing(line), ship: game.ship))
        let start = game.state
        let flight = try #require(start.activeJourney)
        let item = try #require(start.player.boardedShip?.lots.first?.commodity)
        var proposal = game.catalog
        proposal.stories = []
        let baseline = proposal
        proposal.stations[flight.destination]?.marketRules[item]?.basePrice = 1
        let result = try #require(start.replayOrders(startInDays: 0, catalog: baseline, proposedCatalog: proposal) { _ in })
        #expect(result.windowDays == 365)
        #expect(result.proposed.stopped && result.proposed.completedLegs == 1)
        #expect(try start.replayOrders(startInDays: 366, catalog: baseline) { _ in } == nil)
        #expect(game.state == start)
    }

    @Test func aFixedRoundTripPreviewChecksBothLegsAndTheRealFirstSpend() throws {
        var game = try OrderTestRun.cleared()
        var line = game.standing
        let opening = try planner.nextStandingLoad(line, from: game.state, catalog: game.catalog)
        line.otherPort = opening.plan.destination
        let preview = try planner.standingPreview(line, from: game.state, catalog: game.catalog)
        #expect(preview.first.plan.destination == line.otherPort)
        if let returning = preview.returning {
            #expect(returning.plan.destination == line.home)
            #expect(returning.spent <= line.maximumSpend)
        }
        let credits = game.state.player.credits
        try game.send(.schedule(.standing(line), ship: game.ship))
        #expect(credits - game.state.player.credits == preview.first.spent)
        #expect(game.state.activeJourney?.destination == line.otherPort)
    }

    @Test func pendingAndTamperedMandatesAreValidatedAtRest() throws {
        var game = try OrderTestRun.cleared()
        var line = game.standing
        line.otherPort = line.home
        game.reject(.schedule(.standing(line), ship: game.ship))
        line.otherPort = nil
        line.trips = .max
        game.reject(.schedule(.standing(line), ship: game.ship))
        line.trips = 4
        try game.send(.setPaused(true))
        try game.send(.schedule(.standing(line), ship: game.ship))
        #expect(try game.sleep().state == game.state)
        try game.send(.setPaused(false))
        var broken = game.state
        broken.orders.standing?.arrived = 3
        #expect(throws: CommandRejection.self) { try broken.checkOrders(catalog: game.catalog) }
        broken = game.state
        broken.orders.standing = nil
        #expect(throws: CommandRejection.self) { try broken.checkOrders(catalog: game.catalog) }
    }
}
