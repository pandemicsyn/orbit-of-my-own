import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let water = CommodityID(rawValue: "commodity.water")
private let ore = CommodityID(rawValue: "commodity.ore")
private let machine = CommodityID(rawValue: "commodity.machinery")
private let day = CoreLoopCommandHandler.gameDaySeconds

private typealias JSON = [String: Any]

private struct RecordsClock: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

/// Under My Own Name on world 31, docked at Ceres in the Pipit with the
/// opening water and machinery sold: 2,415 cr and an empty hold.
private func ownName(clear: Bool = true) throws -> OrderTestRun {
    var game = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
    let cargo = game.state.player.boardedShip?.cargo.sorted { $0.key.rawValue < $1.key.rawValue } ?? []
    for (item, quantity) in cargo where clear {
        try game.send(.sell(commodity: item, quantity: quantity, station: ceres, ship: game.ship))
    }
    return game
}

/// The reported playtest line: Ceres ⇄ Vesta, all public work, the desk's
/// limits for a 2,415 cr captain, no service, pausing at 25,000 cr.
private func playtestLine(minimumNet: Int = 50) -> StandingOrders {
    var line = StandingOrders(home: ceres, otherPort: vesta, work: .mixed, trips: 12, maximumSpend: 1_812,
                              cashReserve: 483, fuelReserve: 2, minimumNet: minimumNet)
    line.stopAtCash = 25_000
    return line
}

/// Apply commands to a state whose wallet a test set by hand: the captain's
/// account history is not checked, the orders are.
private func apply(_ command: GameCommand, to state: inout GameState, catalog: GameCatalog) throws -> SimulationReport {
    let reply = engine.transition(for: command, from: state, catalog: catalog)
    if case .rejected(let issue) = reply.result { throw issue }
    state = reply.state
    try state.checkOrders(catalog: catalog)
    return reply.report
}

/// `state` saved and reloaded `seconds` of real time later.
private func reconcile(_ state: GameState, catalog: GameCatalog, after seconds: Int64) throws -> OfflineReconciliationSummary {
    let save = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
    let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(save))
    #expect(copy == save)
    return try OfflineReconciler(clock: RecordsClock(seconds: seconds)).reconcile(copy, catalog: catalog, commandHandler: engine)
}

/// The same save as a beta 23 build wrote it: no account and no records
/// on its log entries.
private func asBeta23(_ state: GameState, catalog: GameCatalog) throws -> GameState {
    let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
    var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as? JSON)
    var saved = try #require(root["state"] as? JSON)
    var orders = try #require(saved["savedOrders"] as? JSON)
    orders["account"] = nil
    let entries = try #require(orders["entries"] as? [JSON])
    orders["entries"] = entries.map { entry in
        var old = entry
        for key in ["money", "reason", "flight"] { old[key] = nil }
        return old
    }
    saved["savedOrders"] = orders
    root["state"] = saved
    let data = try JSONSerialization.data(withJSONObject: root)
    return try JSONDecoder().decode(SaveEnvelope.self, from: data).state.restored(in: catalog)
}

/// Every entry's money is its credits, and the totals add up to the wallet.
private func reconciles(_ totals: OrderTotals, location: SourceLocation = #_sourceLocation) {
    #expect(Int128(totals.received) - Int128(totals.spent) - Int128(totals.service) == Int128(totals.cashChange),
            sourceLocation: location)
    #expect(totals.received == totals.freight + totals.fares + totals.spot, sourceLocation: location)
    #expect(totals.net == totals.realizedNet - totals.service, sourceLocation: location)
}

private func sum(_ parts: [OrderTotals?]) -> OrderTotals {
    parts.compactMap { $0 }.reduce(into: OrderTotals()) { total, part in
        total.departures += part.departures
        total.landings += part.landings
        total.settled += part.settled
        total.waits += part.waits
        total.spent += part.spent
        total.service += part.service
        total.freight += part.freight
        total.fares += part.fares
        total.spot += part.spot
        total.cashChange += part.cashChange
        total.realizedNet += part.realizedNet
    }
}

struct OrderRecordsTests {
    // MARK: The standing preview

    /// The reported false "No eligible return": a captain 1 cr short of the
    /// target lands at Vesta above it, so the line pauses there. The same
    /// line from 4,500 cr still forecasts its 1,012 cr return.
    @Test func aForecastCashTargetIsNotAMissingReturn() throws {
        let start = try ownName()
        #expect(start.state.player.credits == 2_415)
        var rich = start.state
        rich.player.credits = 24_999
        let line = playtestLine()
        let preview = try planner.standingPreview(line, from: rich, catalog: start.catalog)
        #expect(preview.first.net == 827 && preview.first.spent == 93)
        guard case .cashTarget(let forecast, let goal) = preview.next else {
            Issue.record("Expected a pause at the cash target, got \(preview.next)")
            return
        }
        #expect(forecast == 26_036 && goal == 25_000)
        #expect(preview.returning == nil)

        // The flight lands where and as the preview said, and says why it paused.
        _ = try apply(.schedule(.standing(line), ship: start.ship), to: &rich, catalog: start.catalog)
        let departure = try #require(rich.orders.latest)
        #expect(departure.kind == .departed && departure.credits == -93)
        #expect(departure.money == OrderMoney(spent: 93))
        guard case .departed(_, let destination, let forecastNet)? = departure.flight else {
            Issue.record("The departure names no flight")
            return
        }
        #expect(destination == vesta && forecastNet == 827)
        let report = try apply(.advanceTime(to: #require(rich.activeJourney).arrivesAt), to: &rich, catalog: start.catalog)
        let landing = try #require(rich.orders.latest)
        #expect(rich.player.credits == 26_036 && rich.orders.active == nil && rich.isPaused)
        #expect(landing.message == "Run 1/12 · Vesta Quiet Works. Cash target reached · 26036 cr. Net 827 cr.")
        #expect(landing.reason == .cashTarget(cash: 26_036, goal: 25_000))
        #expect(landing.money == OrderMoney(freight: 1_130) && landing.credits == 1_130)
        #expect(landing.realizedNet == 827)
        let account = try #require(rich.orders.lastRun)
        #expect(account.closed == landing.id && account.fromApproval)
        #expect(account.totals.cashChange == 1_037 && account.totals.net == 827)
        #expect(account.totals.departures == 1 && account.totals.landings == 1 && account.totals.settled == 1)
        #expect(report.orderTotals?.landings == 1 && report.orderTotals?.freight == 1_130)
        reconciles(account.totals)

        var modest = start.state
        modest.player.credits = 4_500
        let returning = try planner.standingPreview(line, from: modest, catalog: start.catalog)
        #expect(returning.returning?.net == 1_012)
        // And the line flies that return after the first landing.
        _ = try apply(.schedule(.standing(line), ship: start.ship), to: &modest, catalog: start.catalog)
        _ = try apply(.advanceTime(to: #require(modest.activeJourney).arrivesAt), to: &modest, catalog: start.catalog)
        #expect(modest.orders.latest?.kind == .departed && modest.orders.latest?.credits == -(returning.returning?.spent ?? 0))
        #expect(modest.orders.entries.dropFirst().first?.reason == nil, "A landing that continues gives no reason to stop")
    }

    /// A fixed line with no eligible return, one flight, and open routing
    /// each say so, rather than all reading as a missing return.
    @Test func thePreviewNamesOneFlightOpenRoutingAndAShortfall() throws {
        let game = try ownName()
        // With 500 cr to spend at Vesta, the machinery return is out of reach.
        var floor = playtestLine(minimumNet: 800)
        floor.maximumSpend = 500
        let short = try planner.standingPreview(floor, from: game.state, catalog: game.catalog)
        #expect(short.first.net == 827)
        guard case .noReturn(.belowFloor(let best, let minimum)) = short.next else {
            Issue.record("Expected a return below the floor, got \(short.next)")
            return
        }
        #expect(best == 566 && minimum == 800)

        var single = playtestLine()
        single.trips = 1
        guard case .singleFlight = try planner.standingPreview(single, from: game.state, catalog: game.catalog).next else {
            Issue.record("One flight forecasts no return")
            return
        }
        var open = playtestLine()
        open.otherPort = nil
        guard case .openRouting = try planner.standingPreview(open, from: game.state, catalog: game.catalog).next else {
            Issue.record("Open routing forecasts no fixed return")
            return
        }
        // Open routing still says when its first landing reaches the target.
        var near = game.state
        near.player.credits = 24_999
        guard case .cashTarget(let cash, 25_000) = try planner.standingPreview(open, from: near, catalog: game.catalog).next else {
            Issue.record("Open routing that reaches the target pauses there")
            return
        }
        #expect(cash >= 25_000)
        var stale = playtestLine()
        stale.stopAtCash = game.state.player.credits
        #expect(throws: CommandRejection.self) { try planner.standingPreview(stale, from: game.state, catalog: game.catalog) }
    }

    /// The forecast says the target is met, but the Vesta bid falls in
    /// flight. A small drop lands short of the target, so the line goes on;
    /// a drop through the sale floor keeps the cargo and stops for that
    /// reason, never as a reached target.
    @Test func aBidCutoffAndTheCashTargetAreDifferentStops() throws {
        let game = try ownName()
        var line = playtestLine(minimumNet: 20)
        line.work = .market
        let open = try planner.standingPreview(line, from: game.state, catalog: game.catalog)
        #expect(open.first.plan.purchases.map(\.commodity) == [ore])
        let projected = try planner.project(open.first.leg, from: game.state, catalog: game.catalog).arrival.player.credits
        line.stopAtCash = projected
        let preview = try planner.standingPreview(line, from: game.state, catalog: game.catalog)
        guard case .cashTarget(let cash, _) = preview.next else {
            Issue.record("Expected a pause at the target, got \(preview.next)")
            return
        }
        #expect(cash == projected)
        let floor = try #require(preview.first.leg.minimumSpotProceeds)

        // 0: as forecast. -1: a credit off the base price. 1: a collapse.
        for shock in [0, -1, 1] {
            var state = game.state
            var catalog = game.catalog
            _ = try apply(.schedule(.standing(line), ship: game.ship), to: &state, catalog: catalog)
            let flight = try #require(state.activeJourney)
            if shock != 0 {
                let base = try #require(catalog.stations[vesta]?.marketRules[ore]?.basePrice)
                catalog.stations[vesta]?.marketRules[ore]?.basePrice = shock < 0 ? base + shock : shock
            }
            _ = try apply(.advanceTime(to: flight.arrivesAt), to: &state, catalog: catalog)
            let landing = try #require(state.orders.entries.first { $0.flight == .landed(flight.id) })
            switch shock {
            case 0:
                #expect(state.player.credits == projected && landing.reason == .cashTarget(cash: projected, goal: projected))
                #expect(landing.money?.spot ?? 0 >= floor)
            case -1:
                #expect(state.player.credits < projected && state.orders.active != nil, "Short of the target: keep trading")
                #expect(landing.kind == .arrived && landing.reason == nil && (landing.money?.spot ?? 0) >= floor)
            default:
                #expect(landing.kind == .stopped && landing.reason == .saleRefused(.staleQuote))
                #expect(landing.money == nil && landing.realizedNet != nil)
                #expect(state.player.boardedShip?.cargo[ore] == 16, "The whole load stays aboard")
                #expect(state.player.credits < projected && state.orders.active == nil)
            }
            #expect(state.orders.active != nil || state.orders.lastRun?.closed == landing.id)
            if let account = state.orders.lastRun { reconciles(account.totals) }
        }
    }

    // MARK: Totals through long absences

    /// The reported 365-flight line: its outcome is unchanged, and the
    /// totals survive the 48-entry log. One catch-up and the same time in
    /// many short reloads reach the same state and add up the same.
    @Test func aYearOfFlightsAddsUpInOneCatchUpOrManyReloads() throws {
        var game = try ownName()
        #expect(game.state.player.credits == 2_415)
        let line = StandingOrders(home: ceres, otherPort: vesta, work: .mixed, priority: .balanced, pace: .overnight,
                                  trips: 365, maximumSpend: 1_800, cashReserve: 250, fuelReserve: 2, minimumNet: 35,
                                  waitDays: 180, service: true)
        let approval = try game.send(.schedule(.standing(line), ship: game.ship)).report
        let approved = game.state
        let away = try game.sleep(60 * 60 * 24 * 400)
        let final = away.state
        let summary = try #require(final.orders.standing)
        #expect(final.player.credits == 236_916 && summary.arrived == 365)
        #expect(summary.net == 233_518 && summary.serviceCost == 8_145)
        #expect(final.orders.entries.count == 48 && away.report.notices.count == 48)

        let account = try #require(final.orders.lastRun)
        let totals = account.totals
        #expect(totals.departures == 365 && totals.landings == 365 && totals.settled == 365)
        #expect(totals.service == 8_145 && totals.net == 233_518 && totals.waits == summary.waits)
        #expect(totals.cashChange == 236_916 - 2_415 && totals.cashChange == summary.cashChange)
        reconciles(totals)
        #expect(final.orders.latest?.reason == .flightsComplete(365) && account.closed == final.orders.latest?.id)
        #expect(final.orders.lastReport?.cashChange == totals.cashChange && final.orders.lastReport?.net == totals.net)
        #expect(sum([approval.orderTotals, away.report.orderTotals]) == totals)

        // The same year in reloads of 97 game days each.
        var split = approved
        var parts = [approval.orderTotals]
        var reloads = 0
        while split.orders.active != nil {
            let step = try reconcile(split, catalog: game.catalog, after: 97 * 60)
            split = step.state
            parts.append(step.report.orderTotals)
            reloads += 1
            try #require(reloads < 1_000)
        }
        #expect(reloads > 100)
        #expect(split.player == final.player && split.ledger == final.ledger && split.orders == final.orders)
        #expect(sum(parts) == totals)
        #expect(try reconcile(final, catalog: game.catalog, after: 7 * 24 * 3_600).report.orderTotals == nil)
    }

    /// A line approved by beta 23 and still flying when the update loads
    /// it: the same decisions, its summary unchanged, and totals counted
    /// from the update, labeled as such. A reason this build cannot read
    /// is dropped rather than refusing the save.
    @Test func aBeta23LineCountsFromTheUpdateWithoutChangingItsFlights() throws {
        var game = try ownName()
        let line = StandingOrders(home: ceres, otherPort: vesta, work: .mixed, pace: .overnight, trips: 20,
                                  maximumSpend: 1_800, cashReserve: 250, fuelReserve: 2, minimumNet: 35,
                                  waitDays: 180, service: true)
        try game.send(.schedule(.standing(line), ship: game.ship))
        while (game.state.orders.standing?.arrived ?? 0) < 3 {
            try game.send(.advanceTime(to: #require(game.state.schedule.nextBoundary)))
        }
        let current = game.state
        let old = try asBeta23(current, catalog: game.catalog)
        #expect(old.orders.account == nil)
        #expect(old.orders.entries.allSatisfy { $0.money == nil && $0.reason == nil && $0.flight == nil })
        #expect(old.orders.entries.map(\.credits) == current.orders.entries.map(\.credits))
        try old.checkOrders(catalog: game.catalog)

        let modern = try reconcile(current, catalog: game.catalog, after: 150 * 60)
        let legacy = try reconcile(old, catalog: game.catalog, after: 150 * 60)
        #expect(legacy.state.player == modern.state.player && legacy.state.ledger == modern.state.ledger)
        #expect(legacy.state.orders.standing == modern.state.orders.standing)
        #expect(legacy.state.orders.active == modern.state.orders.active)
        #expect(legacy.state.orders.entries.map(\.message) == modern.state.orders.entries.map(\.message))
        let since = try #require(legacy.state.orders.account)
        #expect(!since.fromApproval && legacy.state.orders.lastRun == nil)
        #expect(modern.state.orders.lastRun?.fromApproval == true)
        #expect(legacy.report.orderTotals == modern.report.orderTotals && since.totals == modern.report.orderTotals)
        #expect((modern.report.orderTotals?.landings ?? 0) > 0)
        try legacy.state.checkOrders(catalog: game.catalog)

        // A newer build's reason reads as none; everything else is kept.
        let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: current, catalog: game.catalog)
        var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as? JSON)
        var saved = try #require(root["state"] as? JSON)
        var orders = try #require(saved["savedOrders"] as? JSON)
        var entries = try #require(orders["entries"] as? [JSON])
        entries[0]["reason"] = ["tidalLock": ["_0": 3]]
        entries[0]["flight"] = ["teleported": [:] as JSON]
        orders["entries"] = entries
        saved["savedOrders"] = orders
        root["state"] = saved
        let read = try JSONDecoder().decode(SaveEnvelope.self, from: JSONSerialization.data(withJSONObject: root)).state
        #expect(read.orders.entries[0].reason == nil && read.orders.entries[0].flight == nil)
        #expect(read.orders.entries[0].money == current.orders.entries[0].money)
        #expect(Array(read.orders.entries.dropFirst()) == Array(current.orders.entries.dropFirst()))
    }

    /// Beta 23 orders whose final landing is the first entry after the
    /// update: counted from that entry, closed on it, and the save still
    /// loads afterwards.
    @Test func beta23OrdersThatEndOnTheirFirstUpdatedEntryReloadCleanly() throws {
        var route = try OrderTestRun()
        try route.send(.schedule(.route([route.first()]), ship: route.ship))
        var line = playtestLine()
        line.stopAtCash = nil
        line.trips = 1
        var standing = try ownName()
        try standing.send(.schedule(.standing(line), ship: standing.ship))
        for game in [route, standing] {
            let flight = try #require(game.state.activeJourney)
            let old = try asBeta23(game.state, catalog: game.catalog)
            let landed = try reconcile(old, catalog: game.catalog, after: 400 * 24 * 3_600)
            let account = try #require(landed.state.orders.account)
            let last = try #require(landed.state.orders.latest)
            #expect(last.flight == .landed(flight.id) && landed.state.orders.active == nil)
            #expect(account.opened == last.id && account.closed == last.id && !account.fromApproval)
            #expect(account.totals.landings == 1 && account.totals.departures == 0)
            #expect(landed.report.orderTotals == account.totals)
            try landed.state.checkOrders(catalog: game.catalog)
            let again = try reconcile(landed.state, catalog: game.catalog, after: 3_600)
            #expect(again.state.orders.account == account && again.report.orderTotals == nil)
        }
    }

    // MARK: Ends of orders

    /// Cancelled in flight: the departure counts, the landing settles the
    /// signed work outside the orders, and nothing is counted twice.
    @Test func cancellingInFlightClosesTheTotalsBeforeTheLanding() throws {
        var game = try ownName()
        var line = playtestLine()
        line.stopAtCash = nil
        try game.send(.schedule(.standing(line), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        try game.send(.cancelOrders)
        let cancelled = try #require(game.state.orders.latest)
        #expect(cancelled.kind == .cancelled && cancelled.reason == .cancelled(inFlight: true))
        #expect(cancelled.message == "Remaining orders cancelled. The signed flight continues.")
        let account = try #require(game.state.orders.lastRun)
        #expect(account.closed == cancelled.id && game.state.orders.standing?.end == cancelled)
        #expect(account.totals.departures == 1 && account.totals.landings == 0 && account.totals.spent == 93)
        #expect(account.totals.cashChange == -93 && account.totals.settled == 0)
        let landing = try game.send(.advanceTime(to: flight.arrivesAt))
        #expect(landing.report.orderTotals == nil && landing.report.notices.isEmpty)
        #expect(game.state.orders.account == account && game.state.ledger.latest?.id == flight.id)
        game.reject(.cancelOrders)

        // Cancelled at the berth: nothing in flight.
        var waiting = try ownName()
        var idle = playtestLine(minimumNet: 1_000_000)
        idle.stopAtCash = nil
        try waiting.send(.schedule(.standing(idle), ship: waiting.ship))
        #expect(waiting.state.orders.latest?.reason == .noDeparture(.belowFloor(bestNet: 911, floor: 1_000_000)))
        #expect(waiting.state.orders.latest?.kind == .waiting)
        try waiting.send(.cancelOrders)
        #expect(waiting.state.orders.latest?.reason == .cancelled(inFlight: false))
        #expect(waiting.state.orders.lastRun?.totals == {
            var waited = OrderTotals()
            waited.waits = 1
            return waited
        }())
    }

    /// Service is paid once, at the departure that needed it; the landing
    /// carries none, and net after service matches the line's summary.
    @Test func serviceIsPaidOnceAtDepartureAndCountedOnceInNet() throws {
        var game = try ownName()
        game.state.player.ownedShips[game.ship]?.condition = ShipWear.reserve - 20
        var line = playtestLine()
        line.stopAtCash = nil
        line.service = true
        line.trips = 2
        let preview = try planner.standingPreview(line, from: game.state, catalog: game.catalog)
        #expect(preview.first.serviceCost > 0)
        #expect(preview.returning?.serviceCost == 0, "Serviced before the first leg, the return owes none")
        var state = game.state
        _ = try apply(.schedule(.standing(line), ship: game.ship), to: &state, catalog: game.catalog)
        let departure = try #require(state.orders.latest)
        #expect(departure.money?.service == preview.first.serviceCost)
        #expect(departure.money?.spent == preview.first.spent - preview.first.serviceCost)
        #expect(departure.credits == -preview.first.spent)
        _ = try apply(.advanceTime(to: #require(state.activeJourney).arrivesAt), to: &state, catalog: game.catalog)
        let landing = try #require(state.orders.entries.first { $0.kind == .arrived })
        #expect(landing.money?.service ?? 0 == 0)
        let totals = try #require(state.orders.lastRun?.totals)
        let summary = try #require(state.orders.standing)
        #expect(totals.service == summary.serviceCost && totals.service == preview.first.serviceCost)
        #expect(totals.net == summary.net && totals.cashChange == summary.cashChange)
        reconciles(totals)
    }

    /// A limit buy records what it spent, or why it ended without buying.
    @Test func limitBuysRecordTheirSpendOrTheirExpiry() throws {
        var game = try OrderTestRun()
        let wallet = game.state.player.credits
        try game.send(.schedule(game.buy(unit: 200, spend: 400), ship: game.ship))
        let filled = try #require(game.state.orders.latest)
        #expect(filled.kind == .filled && filled.money?.spent == wallet - game.state.player.credits)
        #expect(game.state.orders.lastRun?.closed == filled.id && game.state.orders.lastRun?.totals.spent == filled.money?.spent)

        var late = try OrderTestRun()
        try late.send(.schedule(late.buy(unit: 1, spend: 400, days: 2), ship: late.ship))
        try late.send(.advanceTime(to: late.now.addingDays(3)))
        let expired = try #require(late.state.orders.latest)
        #expect(expired.kind == .stopped && expired.reason == .buyExpired && expired.money == nil)
        #expect(late.state.orders.lastRun?.closed == expired.id && late.state.orders.lastRun?.totals.isZero == true)
    }

    /// A route launched and landed while away: the catch-up reports what it
    /// spent and was paid, and the completed route says why it ended.
    @Test func aRouteLaunchedWhileAwayReportsItsSpendAndPayment() throws {
        var game = try OrderTestRun()
        let leg = try game.first(wait: 3)
        let quote = try game.projected(leg)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let before = game.state.player.credits
        let away = try game.sleep()
        let totals = try #require(away.report.orderTotals)
        #expect(totals.departures == 1 && totals.landings == 1 && totals.settled == 1)
        #expect(totals.freight + totals.fares == quote.receipt.deliveryPayment)
        #expect(totals.cashChange == away.state.player.credits - before)
        #expect(totals.realizedNet == quote.receipt.realizedNet && totals.service == 0)
        reconciles(totals)
        let entries = away.state.orders.entries
        #expect(entries.map(\.kind) == [.arrived, .departed, .approved])
        #expect(entries[0].reason == .routeComplete(legs: 1, remainingStops: 0, signedAboard: 0))
        #expect(entries[0].flight == .landed(quote.flight.id))
        #expect(entries[1].flight == .departed(quote.flight.id, destination: leg.destination, forecastNet: quote.flight.manifest.forecastNet))
        #expect(away.state.orders.lastReport?.cashChange == totals.cashChange)
        #expect(away.state.orders.lastReport?.legs == totals.settled)
    }

    /// Approving only the first of two planned stops: the orders end there
    /// and say a planned stop remains.
    @Test func approvingPartOfAPlanEndsWithTheRemainingStopsNamed() throws {
        var game = try ownName(clear: false)
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(vesta, burn: .express)
        try plan.append(ceres, burn: .economy)
        let job = try #require(game.state.board.offers.first {
            $0.lane.id == FreightLaneID(rawValue: "quiet.coolant") && $0.commission == nil && $0.eventID == nil
        })
        let ask = try #require(game.state.pricing(at: ceres, for: water, catalog: game.catalog).ask)
        try plan.update(at: 0) {
            $0.offer = job
            $0.purchases = [PurchaseLimit(item: water, quantity: 4, unitCeiling: ask * 2)]
        }
        try game.send(.editVoyagePlan(plan, ship: game.ship, revision: 0))
        let revision = try #require(game.state.voyagePlan(for: game.ship)?.revision)
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: revision))
        try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
        let landing = try #require(game.state.orders.latest)
        #expect(landing.kind == .arrived && landing.reason == .routeComplete(legs: 1, remainingStops: 1, signedAboard: 0))
        #expect(landing.message.contains("1 planned stop remains"))
        #expect(landing.money?.freight == game.state.ledger.latest?.freightPayment)
        #expect((landing.money?.freight ?? 0) > 0 && (landing.money?.spot ?? 0) == 0)
        let totals = try #require(game.state.orders.lastRun?.totals)
        #expect(totals.landings == 1 && totals.departures == 1)
        reconciles(totals)
    }
}
