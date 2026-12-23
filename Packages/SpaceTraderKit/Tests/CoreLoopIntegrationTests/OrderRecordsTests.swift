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
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let callisto = StationID(rawValue: "station.callisto-freeport")
private let bearings = CommodityID(rawValue: "commodity.bearings")
private let water = CommodityID(rawValue: "commodity.water")
private let ore = CommodityID(rawValue: "commodity.ore")
private let machine = CommodityID(rawValue: "commodity.machinery")
private let day = CoreLoopCommandHandler.gameDaySeconds

private typealias JSON = [String: Any]

private struct RecordsClock: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

/// The deterministic quoter, until `budget` quotes are spent; after that
/// every burn needs more propellant than any tank holds.
private final class ExhaustingQuoter: TransferQuoting, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    var budget = Int.max

    var count: Int { lock.withLock { calls } }

    func quote(for request: TransferRequest) -> TransferQuote {
        let spent = lock.withLock { () -> Bool in
            calls += 1
            return calls > budget
        }
        var quote = DeterministicTransferCalculator().quote(for: request)
        if spent { quote.fuelRequired = 1_000_000 }
        return quote
    }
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

/// `state` saved, edited as JSON, and loaded again with every check.
private func tampered(_ state: GameState, catalog: GameCatalog, _ edit: (inout JSON) throws -> Void) throws -> GameState {
    let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
    var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as? JSON)
    var saved = try #require(root["state"] as? JSON)
    var orders = try #require(saved["savedOrders"] as? JSON)
    try edit(&orders)
    saved["savedOrders"] = orders
    root["state"] = saved
    let data = try JSONSerialization.data(withJSONObject: root)
    return try JSONDecoder().decode(SaveEnvelope.self, from: data).state.restored(in: catalog)
}

/// Edit the saved account's totals.
private func totals(_ orders: inout JSON, _ edit: (inout JSON) -> Void) throws {
    var account = try #require(orders["account"] as? JSON)
    var totals = try #require(account["totals"] as? JSON)
    edit(&totals)
    account["totals"] = totals
    orders["account"] = account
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

    // MARK: Totals behind price alerts

    /// The reported loss: price alerts rotate every order entry out of the
    /// 48-entry log. The last line's totals still stand, through more
    /// alerts and a save; the log's report goes with its entries, and the
    /// line's own summary keeps its end. A new approval counts on its own,
    /// and the old totals never return as its figures.
    @Test func priceAlertsThatRotateEveryOrderEntryOutKeepTheLastTotals() throws {
        let start = try ownName()
        var state = start.state
        let catalog = start.catalog
        var line = playtestLine()
        line.stopAtCash = nil
        line.trips = 1
        _ = try apply(.schedule(.standing(line), ship: start.ship), to: &state, catalog: catalog)
        _ = try apply(.advanceTime(to: #require(state.activeJourney).arrivesAt), to: &state, catalog: catalog)
        let account = try #require(state.orders.lastRun)
        let report = try #require(state.orders.lastReport)
        #expect(state.orders.active == nil && account.closed == state.orders.latest?.id)
        #expect(account.totals.departures == 1 && account.totals.landings == 1 && account.totals.settled == 1)
        #expect(state.orders.standing?.endReport == report, "While its end is the news, the two reports agree")

        // An alert that fires at once fills one entry and clears its
        // watch, so the captain can set it again.
        let alert = PriceWatch(station: ceres, item: water, side: .buy, target: 1_000_000)
        func alerts(_ count: Int) throws {
            for _ in 0..<count { _ = try apply(.watch(alert), to: &state, catalog: catalog) }
        }
        try alerts(CaptainOrders.historyLimit - 1)
        #expect(state.orders.entries.last?.id == account.closed && state.orders.lastRun == account)
        try alerts(1)
        #expect(state.orders.entries.count == CaptainOrders.historyLimit)
        #expect(state.orders.entries.allSatisfy { $0.kind == .price }, "No order news is left")
        #expect(state.orders.lastRun == account, "The account outlives the log")
        #expect(state.orders.lastReport == nil, "The log's report goes with its entries")
        #expect(state.orders.standing?.endReport == report, "The line's own summary keeps its end")
        try alerts(30)
        #expect(state.orders.lastRun == account && state.orders.watches.isEmpty)
        let reloaded = try reconcile(state, catalog: catalog, after: 0).state
        try reloaded.checkOrders(catalog: catalog)
        #expect(reloaded.orders == state.orders && reloaded.orders.lastRun == account)

        // A new line from Vesta: its own account from its own approval,
        // never the old totals. Cancelled unflown, it alone is the last run.
        state = reloaded
        _ = try apply(.setPaused(true), to: &state, catalog: catalog)
        let back = StandingOrders(home: vesta, otherPort: ceres, work: .mixed, trips: 1, maximumSpend: 1_812,
                                  cashReserve: 483, fuelReserve: 2, minimumNet: 50)
        _ = try apply(.schedule(.standing(back), ship: start.ship), to: &state, catalog: catalog)
        let approval = try #require(state.orders.latest)
        let fresh = try #require(state.orders.lastRun)
        #expect(approval.kind == .approved && fresh.opened == approval.id && fresh.closed == nil)
        #expect(fresh.totals.isZero && fresh != account)
        _ = try apply(.cancelOrders, to: &state, catalog: catalog)
        let cancelled = try #require(state.orders.latest)
        #expect(state.orders.lastRun?.closed == cancelled.id && state.orders.standing?.end == cancelled)
        try alerts(CaptainOrders.historyLimit)
        #expect(state.orders.entries.allSatisfy { $0.kind == .price })
        let last = try #require(state.orders.lastRun)
        #expect(last.opened == approval.id && last.closed == cancelled.id && last.totals.isZero)
        #expect(state.orders.standing?.terms == back && state.orders.standing?.endReport?.last == cancelled)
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
        #expect(!waiting.state.orders.salePending, "A load search holds no sale")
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

    // MARK: Edge cases

    /// One approved flight whose landing reaches the cash target: the live
    /// landing names the target before the trip count, and the preview
    /// says the same. Short of the target it is one flight.
    @Test func oneFlightThatReachesTheTargetPausesThereAsTheLandingSays() throws {
        let start = try ownName()
        var single = playtestLine()
        single.trips = 1
        var rich = start.state
        rich.player.credits = 24_999
        let preview = try planner.standingPreview(single, from: rich, catalog: start.catalog)
        guard case .cashTarget(26_036, 25_000) = preview.next else {
            Issue.record("Expected a pause at the target, got \(preview.next)")
            return
        }
        #expect(preview.first.net == 827 && preview.returning == nil)
        _ = try apply(.schedule(.standing(single), ship: start.ship), to: &rich, catalog: start.catalog)
        _ = try apply(.advanceTime(to: #require(rich.activeJourney).arrivesAt), to: &rich, catalog: start.catalog)
        let landing = try #require(rich.orders.latest)
        #expect(landing.message == "Run 1/1 · Vesta Quiet Works. Cash target reached · 26036 cr. Net 827 cr.")
        #expect(landing.reason == .cashTarget(cash: 26_036, goal: 25_000))
        #expect(rich.player.credits == 26_036 && rich.orders.active == nil)

        // Short of the target, from 2,415 cr or with a higher target.
        var higher = single
        higher.stopAtCash = 30_000
        var near = start.state
        near.player.credits = 24_999
        for (line, state) in [(single, start.state), (higher, near)] {
            guard case .singleFlight = try planner.standingPreview(line, from: state, catalog: start.catalog).next else {
                Issue.record("One flight short of its target ends at its destination")
                continue
            }
            var flown = state
            _ = try apply(.schedule(.standing(line), ship: start.ship), to: &flown, catalog: start.catalog)
            _ = try apply(.advanceTime(to: #require(flown.activeJourney).arrivesAt), to: &flown, catalog: start.catalog)
            #expect(flown.orders.latest?.reason == .flightsComplete(1))
            #expect(flown.orders.latest?.message.contains("Standing orders complete.") == true)
        }
        // A projection that cannot be made never refuses a quote the
        // line could fly: one flight, or open routing, says so instead.
        let quoter = ExhaustingQuoter()
        let failing = GameTransferPlanner(transferQuoting: quoter)
        var open = single
        open.otherPort = nil
        open.trips = 12
        for (line, expected) in [(single, "single"), (open, "open")] {
            quoter.budget = .max
            // With every quote, the first landing reaches the target.
            guard case .cashTarget = try failing.standingPreview(line, from: near, catalog: start.catalog).next else {
                Issue.record("Expected the \(expected) line to reach its target")
                continue
            }
            let before = quoter.count
            let first = try failing.nextStandingLoad(line, from: near, catalog: start.catalog)
            // Enough quotes for the first load again, none for its projection.
            quoter.budget = quoter.count + (quoter.count - before)
            let preview = try failing.standingPreview(line, from: near, catalog: start.catalog)
            #expect(preview.first.net == first.net)
            switch preview.next {
            case .singleFlight: #expect(expected == "single")
            case .openRouting: #expect(expected == "open")
            default: Issue.record("A failed projection forecasts \(preview.next)")
            }
        }
        // Without a target, one flight needs no projection at all.
        var plain = single
        plain.stopAtCash = nil
        guard case .singleFlight = try planner.standingPreview(plain, from: start.state, catalog: start.catalog).next else {
            Issue.record("One flight without a target")
            return
        }
    }

    /// A route's first sale is held when the captain leaves. While away it
    /// sells, the second leg flies, and its sale is held in turn. The
    /// absence counts one landing and one settled leg, yet a sale is
    /// pending: only the ending phase says so. The first leg's pay, made
    /// before the absence, is not counted again.
    @Test func aSaleHeldAtSleepSettlesWhileAnotherIsHeldByTheEnd() throws {
        var game = try OrderTestRun(sellSpare: false)
        var first = try game.first()
        first.spareCargo = nil
        first.minimumSpotProceeds = 0
        let quote = try game.projected(first)
        first.spareCargo = .selling(quote.receipt.manifest.plannedSale)
        first.minimumSpotProceeds = quote.spotProceeds
        first.response = .flexible(days: 5)
        let desk = FreightDesk(state: quote.arrival, catalog: game.catalog, planner: planner, windows: false, profiles: [.economy])
        let plan = try #require(desk.singleLoads().first { $0.destination == callisto && $0.purchases.first?.commodity == bearings })
        var second = ScheduledLeg(plan: plan)
        second.departure = quote.arrival.currentTime.addingDays(2)
        second.latestDeparture = second.departure
        second.response = .flexible(days: 5)
        let catalog = game.catalog
        try game.send(.schedule(.route([first, second]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        game.catalog.stations[mars]?.marketRules[machine]?.basePrice = 1
        try game.send(.advanceTime(to: GameTime(elapsedSeconds: flight.arrivesAt.elapsedSeconds + 43_200)))
        let asleep = game.state
        let paid = try #require(asleep.ledger.latest)
        #expect(asleep.orders.salePending && paid.freightPayment == 1_100)
        #expect(asleep.orders.account?.totals.freight == 1_100)

        // Away: the Mars bid recovers, the second leg leaves, and Callisto's
        // bid falls while it flies.
        game.catalog = catalog
        try game.send(.advanceTime(to: second.departure))
        #expect(!game.state.orders.salePending, "In flight, nothing is held")
        let leaving = try #require(game.state.activeJourney)
        #expect(leaving.destination == callisto)
        game.catalog.stations[callisto]?.marketRules[bearings]?.basePrice = 1
        try game.send(.advanceTime(to: leaving.arrivesAt))
        let back = game.state
        #expect(back.orders.salePending && back.orders.latest?.kind == .waiting)
        #expect(back.orders.latest?.reason == .saleRefused(.staleQuote) && back.orders.latest?.flight == .landed(leaving.id))
        // What one report from `asleep` to `back` counts.
        let away = try #require(OrderTotals.change(from: asleep.orders.account, to: back.orders.account))
        #expect(away.departures == 1 && away.landings == 1 && away.settled == 1 && away.waits == 1)
        #expect(away.landings - away.settled == 0, "Counts alone would say nothing is pending")
        #expect(away.freight == 0 && away.fares == 0 && away.spot == quote.spotProceeds)
        #expect(away.cashChange == back.player.credits - asleep.player.credits)
        reconciles(away)
        let run = try #require(back.orders.lastRun?.totals)
        #expect(run.freight == 1_100 && run.landings == 2 && run.settled == 1)
        try back.checkOrders(catalog: game.catalog)

        // Cancelled, nothing is pending, and no net is made up for the
        // unsold landing.
        try game.send(.cancelOrders)
        #expect(!game.state.orders.salePending)
        #expect(game.state.orders.latest?.reason == .cancelled(inFlight: false))
        let closed = try #require(game.state.orders.lastRun?.totals)
        #expect(closed.settled == run.settled && closed.realizedNet == run.realizedNet)
    }

    /// Signed freight closed unpaid while the first flight was underway: the
    /// landing still pays what it delivered, once, and stops with that
    /// reason. The save reloads, and a catch-up adds nothing.
    @Test func signedWorkLostBeforeTheFirstLandingPaysOnceAndStops() throws {
        var game = try OrderTestRun()
        let initial = game.state.player.credits
        let leg = try game.first()
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        game.state.consignmentOutcomes.append(ConsignmentOutcome(id: ConsignmentID(rawValue: "records.lost"), ship: game.ship,
                                                                 kind: .lapsed, at: game.now, payment: 0))
        try game.send(.advanceTime(to: flight.arrivesAt))
        let receipt = try #require(game.state.ledger.latest)
        let stop = try #require(game.state.orders.latest)
        #expect(receipt.id == flight.id && receipt.deliveryPayment > 0)
        #expect(stop.kind == .stopped && stop.reason == .signedWorkClosed(.lapsed) && stop.flight == .landed(flight.id))
        #expect(stop.money == OrderMoney(freight: receipt.freightPayment, fares: receipt.passengerFare))
        #expect(stop.realizedNet == receipt.realizedNet)
        let totals = try #require(game.state.orders.lastRun?.totals)
        #expect(totals.departures == 1 && totals.landings == 1 && totals.settled == 1)
        #expect(totals.payments == receipt.deliveryPayment && totals.cashChange == game.state.player.credits - initial)
        reconciles(totals)
        try game.coldLoad(seconds: 3_600)
        #expect(game.state.orders.lastRun?.totals == totals && game.state.orders.latest == stop)
    }

    /// The records explain and authorize nothing, so a save whose records
    /// the engine could not have written is refused whole, like any other
    /// inconsistent order. Totals that reached the clamp still load.
    @Test func recordsTheEngineCouldNotHaveWrittenAreRefused() throws {
        var game = try ownName()
        var line = playtestLine()
        line.stopAtCash = nil
        line.trips = 1
        try game.send(.schedule(.standing(line), ship: game.ship))
        let open = game.state
        try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
        let closed = game.state
        let catalog = game.catalog
        // Untouched, both load as they were.
        for state in [closed, open] {
            #expect(try tampered(state, catalog: catalog) { _ in }.orders == state.orders)
        }
        let account = try #require(closed.orders.lastRun)
        #expect(account.totals.departures == 1 && account.totals.landings == 1 && account.closed == closed.orders.latest?.id)
        func shift(_ key: String, by amount: Int) -> (inout JSON) -> Void {
            { $0[key] = ($0[key] as? Int ?? 0) + amount }
        }

        let refused: [(String, GameState, (inout JSON) throws -> Void)] = [
            // Each keeps cash equal to pay less spend, so only the sign is wrong.
            ("negative service", closed, { try totals(&$0) { $0["service"] = -5; shift("spent", by: 5)(&$0) } }),
            ("negative spot", closed, { try totals(&$0) { shift("freight", by: ($0["spot"] as? Int ?? 0) + 1)(&$0); $0["spot"] = -1 } }),
            ("more landings than entries", closed, { try totals(&$0) { $0["landings"] = 4 } }),
            ("a departure and a landing per entry", closed, { try totals(&$0) { $0["departures"] = 2; $0["landings"] = 2 } }),
            ("negative waits", closed, { try totals(&$0) { $0["waits"] = -1 } }),
            ("cash that is not pay less spend", closed, { try totals(&$0, shift("cashChange", by: 1)) }),
            ("an entry's negative spend", closed, { orders in
                var entries = try #require(orders["entries"] as? [JSON])
                let index = try #require(entries.firstIndex { $0["kind"] as? String == "departed" })
                // Still `credits == cash`: 7 - service == credits.
                let credits = try #require(entries[index]["credits"] as? Int)
                entries[index]["money"] = ["spent": -7, "service": 7 - credits, "freight": 0, "fares": 0, "spot": 0]
                orders["entries"] = entries
            }),
            ("closed while the orders run", open, { orders in
                var account = try #require(orders["account"] as? JSON)
                let entries = try #require(orders["entries"] as? [JSON])
                account["closed"] = try #require(entries.first?["id"])
                orders["account"] = account
            }),
        ]
        for (name, state, edit) in refused {
            // Refused by the orders check itself, not by decoding.
            let issue = #expect(throws: CommandRejection.self, "\(name)") { try tampered(state, catalog: catalog, edit) }
            #expect(issue?.reason == .invalidState && issue?.message == "The captain’s orders or market watches are inconsistent.", "\(name)")
        }
        // A total at the clamp no longer has to reconcile exactly.
        let capped = try tampered(closed, catalog: catalog) { try totals(&$0) { $0["freight"] = Int.max; $0["cashChange"] = Int.max } }
        #expect(capped.orders.account?.totals.freight == .max)
        // Pay past the clamp, none of it at `.max`: cash may have saturated
        // and come back down, so it need not reconcile either.
        let passed = try tampered(closed, catalog: catalog) { try totals(&$0) { $0["freight"] = Int.max - 10; $0["fares"] = 100 } }
        #expect(passed.orders.account?.totals.freight == .max - 10)
        #expect(passed.orders.account?.totals.cashChange == account.totals.cashChange)
    }
}
