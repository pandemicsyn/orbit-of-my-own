import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let day = CoreLoopCommandHandler.gameDaySeconds
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let water = CommodityID(rawValue: "commodity.water")
private let machine = CommodityID(rawValue: "commodity.machinery")
private let ore = CommodityID(rawValue: "commodity.ore")
private let calculator = DeterministicTransferCalculator()
private let engine = CoreLoopCommandHandler(transferQuoting: calculator)
private let planner = GameTransferPlanner(transferQuoting: calculator)

private struct OrderClock: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

/// Debug builds keep large frames, and swift-testing runs each test on a
/// 512 KB cooperative thread. Commands that approve and launch in the same
/// call run deep, as they do on the app's main thread, so run them on a
/// thread with a main-thread-sized stack.
private final class StackResult<Value>: @unchecked Sendable { var result: Result<Value, any Error>? }

func onLargeStack<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) throws -> Value {
    let box = StackResult<Value>()
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
        box.result = Result { try work() }
        done.signal()
    }
    thread.stackSize = 16 << 20
    thread.start()
    done.wait()
    return try box.result!.get()
}

struct OrderTestRun {
    var state = GameContent.newCareer.initialState
    var catalog = GameContent.newCareer.catalog
    var ship: ShipID { state.player.activeShip! }
    var now: GameTime { state.currentTime }

    init(sellSpare: Bool = true, origin: CaptainOrigin = .dockworker, seed: UInt64 = 31) throws {
        state.worldSeed = seed
        var license = catalog.registry!.draft()
        license.origin = origin
        if origin == .offWatch { license.home = earth }
        try send(.signLicense(license))
        if sellSpare { try send(.sell(commodity: machine, quantity: 1, station: ceres, ship: ship)) }
    }

    @discardableResult mutating func send(_ command: GameCommand) throws -> CommandTransition {
        let (start, catalog) = (state, catalog)
        let reply = try onLargeStack { engine.transition(for: command, from: start, catalog: catalog) }
        if case .rejected(let error) = reply.result { throw error }
        state = reply.state
        try state.checkOrders(catalog: catalog)
        try state.checkCaptain(catalog: catalog)
        return reply
    }

    func reject(_ command: GameCommand, location: SourceLocation = #_sourceLocation) {
        let (state, catalog) = (state, catalog)
        let reply = try? onLargeStack { engine.transition(for: command, from: state, catalog: catalog) }
        guard let reply else { Issue.record("The command did not run.", sourceLocation: location); return }
        #expect(!reply.result.wasAccepted, sourceLocation: location)
        #expect(reply.state == state, sourceLocation: location)
        #expect(reply.report == SimulationReport(), sourceLocation: location)
    }

    func sleep(_ seconds: Int64 = 28_800, cap: Int64? = nil) throws -> OfflineReconciliationSummary {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        #expect(saved == copy)
        let catalog = catalog
        return try onLargeStack {
            try OfflineReconciler(clock: OrderClock(seconds: seconds), maxOfflineGameSeconds: cap)
                .reconcile(copy, catalog: catalog, commandHandler: engine)
        }
    }

    func first(wait: Int = 0) throws -> ScheduledLeg {
        let desk = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false, profiles: [.economy])
        let opening = try #require(state.firstDispatch(in: catalog))
        let load = try #require(desk.jobs.first { $0.offer.id == opening.id }?.best)
        var leg = ScheduledLeg(plan: load)
        leg.departure = now.addingDays(wait)
        return leg
    }

    func projected(_ leg: ScheduledLeg, from start: GameState? = nil) throws -> LegProjection {
        try planner.project(leg, from: start ?? state, catalog: catalog)
    }

    func buy(item: CommodityID = water, quantity: Int = 1, unit: Int, spend: Int, days: Int = 90) -> TradeInstruction {
        .purchase(LimitOrder(station: ceres, buy: .init(item: item, quantity: quantity, unitCeiling: unit),
                             maximumSpend: spend, through: now.addingDays(days)))
    }
}

struct ScheduledTradingTests {
    @Test func ordinaryTicksDoNotCheckpointAndOfflineNoticesMatchTheAuthoritativeAdvance() throws {
        var game = try OrderTestRun()
        let quiet = try game.send(.advanceTime(to: GameTime(elapsedSeconds: game.now.elapsedSeconds + 1)))
        #expect(quiet.report.signals == [.clockChanged])
        #expect(!quiet.report.needsCheckpoint && !quiet.report.warrantsSummary)
        game.reject(.cancelOrders)
        let leg = try game.first(wait: 3)
        let authorization = try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(authorization.report.reported(.approved))
        #expect(authorization.report.resetsClock && authorization.report.needsCheckpoint)
        let overnight = try game.sleep()
        let advance = try game.send(.advanceTime(to: .zero.addingDays(10_000)))
        #expect(overnight.report == advance.report)
        #expect(advance.report.arrivals.count == 1)
        #expect(advance.report.notices.map(\.kind) == [.arrived, .departed])
        #expect(advance.report.contains(.ordersChanged) && advance.report.contains(.pauseChanged))
        #expect(advance.report.needsCheckpoint && advance.report.warrantsSummary)
        #expect(try game.sleep().report == SimulationReport())
    }

    @Test func aFittedShipKeepsItsCrewRecordAndWearOfflineExactlyOnce() throws {
        var game = try OrderTestRun(origin: .ownName)
        try game.send(.customize(ship: game.ship, name: "Firefly", livery: .solar))
        let service = try game.state.serviceQuote(for: game.ship, catalog: game.catalog)
        try game.send(.service(service))
        let part = try game.state.systemQuote(.longwing, for: game.ship, catalog: game.catalog)
        try game.send(.install(part))
        let leg = try game.first(wait: 10)
        let expected = try game.projected(leg)
        let pending = try game.state.systemQuote(nil, for: game.ship, catalog: game.catalog)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        game.reject(.install(pending))
        let result = try game.sleep()
        let ship = try #require(result.state.player.boardedShip)
        #expect(ship == expected.arrival.player.boardedShip)
        #expect(ship.displayName == "Firefly" && ship.livery == .solar && ship.system == .longwing)
        #expect(ship.condition == 99)
        #expect(ship.record.captain.voyages == 1)
        #expect(ship.record.captain.hauled == 12)
        #expect(ship.record.captain.net == expected.receipt.realizedNet)
        #expect(ship.record.serviceSpend == service.cost)
        game.state = result.state
        try game.state.checkCaptain(catalog: game.catalog)
        #expect(try game.sleep().state.player.boardedShip == ship)
    }

    @Test func signedDepartureExecutesAtTheWindowWithReserveAndStopsOnce() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 10)
        leg.fuelReserve = 42
        leg.maximumSpend = 600
        let quote = try game.projected(leg)
        #expect(quote.fuelCost > 0)
        #expect(quote.flight.projectedArrivalFuel == 42)
        #expect(quote.duration == quote.flight.arrivesAt.elapsedSeconds - game.now.elapsedSeconds)
        #expect(quote.ratePerDay == Double(quote.net) * Double(day) / Double(quote.duration))
        let start = game.state
        try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(game.state.player == start.player)
        let overnight = try game.sleep()
        let step = try game.sleep(8)
        #expect(step.state.currentTime == game.now.addingDays(8))
        #expect(step.state.activeJourney == nil)
        try game.send(.advanceTime(to: GameTime(elapsedSeconds: leg.departure.elapsedSeconds - 1)))
        #expect(game.state.player == start.player)
        try game.send(.advanceTime(to: leg.departure))
        #expect(game.state.activeJourney == quote.flight)
        #expect(game.state.player.credits == start.player.credits - quote.spend)
        let midflight = try game.sleep()
        let result = try game.send(.advanceTime(to: .zero.addingDays(10_000)))
        #expect(result.result == .accepted(.timeAdvanced(from: leg.departure, to: quote.flight.arrivesAt)))
        #expect(game.state.isPaused)
        #expect(game.state.orders.active == nil)
        #expect(game.state.ledger.latest == quote.receipt)
        #expect(game.state.player == quote.arrival.player)
        #expect(game.state == midflight.state)
        #expect(game.state == overnight.state)
        #expect(overnight.advancedGameSeconds == quote.duration)
        #expect(!overnight.wasCapped)
        #expect(overnight.events == result.events)
        #expect(game.state.orders.entries.map(\.kind) == [.arrived, .departed, .approved])
        #expect(try game.sleep().state == game.state)
        #expect(try game.sleep().advancedGameSeconds == 0)
    }

    @Test func efficientLoadedWindowUsesTheSameBurnAndSpendsNothingWhileWaiting() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        leg.offer = nil
        leg.maximumSpend = 1_000
        leg.purchases[0].unitCeiling = 60
        let window = try #require(try planner.window(for: leg, from: game.state, catalog: game.catalog))
        #expect(window > game.now)
        leg.departure = window
        leg.latestDeparture = window
        let projected = try game.projected(leg)
        let cash = game.state.player.credits
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let partial = try game.sleep(cap: window.elapsedSeconds - game.now.elapsedSeconds - 1)
        #expect(partial.wasCapped)
        #expect(partial.state.player.credits == cash)
        #expect(partial.state.activeJourney == nil)
        let full = try game.sleep()
        #expect(full.state.currentTime == projected.flight.arrivesAt)
        #expect(full.state.ledger.latest?.journey == projected.flight)
        #expect(full.state.player.boardedShip?.cargo[water] == 10)
        #expect(full.state.orders.active == nil)
    }

    @Test func rejectsLateExpiredOverlongAndDisconnectedPlansBeforeApproval() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 10)
        let fresh = leg
        leg.latestDeparture = game.now.addingDays(9)
        game.reject(.schedule(.route([leg]), ship: game.ship))
        leg.departure = game.now.addingDays(90)
        leg.latestDeparture = leg.departure
        game.reject(.schedule(.route([leg]), ship: game.ship))
        game.reject(.schedule(.route([]), ship: game.ship))
        game.reject(.schedule(.route(Array(repeating: fresh, count: 4)), ship: game.ship))
        game.reject(.schedule(.route([fresh, fresh]), ship: game.ship))
        game.reject(.schedule(game.buy(unit: 8, spend: 10, days: 366), ship: game.ship))
        game.reject(.schedule(game.buy(quantity: .max, unit: 20, spend: 300), ship: game.ship))
        try game.send(.advanceTime(to: game.now.addingDays(11)))
        game.reject(.schedule(.route([fresh]), ship: game.ship))
    }

    @Test func unaffordableFuelOrHigherPricesRollBackEveryPartOfDeparture() throws {
        for mode in 0..<3 {
            var game = try OrderTestRun()
            var leg = try game.first(wait: 8)
            leg.fuelReserve = 45
            leg.maximumSpend = mode == 2 ? 130 : 2_000
            leg.purchases[0].unitCeiling = 20
            try game.send(.schedule(.route([leg]), ship: game.ship))
            if mode == 0 { game.catalog.stations[ceres]?.services.propellantUnitPrice = 5_000 }
            if mode == 1 { game.catalog.stations[ceres]?.marketRules[water]?.basePrice = 42 }
            let before = game.state
            let result = try game.send(.advanceTime(to: .zero.addingDays(1_000)))
            #expect(game.now == leg.departure)
            #expect(game.state.player == before.player)
            #expect(game.state.ledger == before.ledger)
            #expect(game.state.activeJourney == nil)
            #expect(game.state.orders.active == nil)
            #expect(!game.state.isPaused)
            #expect(game.state.orders.latest?.kind == .stopped)
            let reason = ["Fuel needs", "per unit", "cap"][mode]
            #expect(game.state.orders.latest?.message.contains(reason) == true)
            #expect(result.events.isEmpty)
            #expect(game.state.board.offers.contains(leg.offer!))
            #expect(game.state.markets[ceres]?.listings[water] ==
                    (try before.projectedPricing(at: ceres, for: water, on: leg.departure, catalog: game.catalog)).listing)
        }
    }

    @Test func multiLegOvernightMatchesSegmentedClocksAndNeverTouchesParkedShips() throws {
        var game = try OrderTestRun()
        var parked = game.state.player.boardedShip!
        parked.id = ShipID(rawValue: "ship.berthed")
        parked.berth = earth
        game.state.player.ownedShips[parked.id] = parked
        let first = try game.first(wait: 3)
        let p1 = try game.projected(first)
        let returnDate = p1.flight.arrivesAt.addingDays(4)
        let second = ScheduledLeg(
            origin: mars, destination: ceres, burn: .economy, departure: returnDate, latestDeparture: returnDate,
            purchases: [.init(item: machine, quantity: 2, unitCeiling: 450)], maximumSpend: 1_900,
            fuelReserve: 3, minimumSpotProceeds: 1
        )
        let p2 = try game.projected(second, from: p1.arrival)
        let third = ScheduledLeg(
            origin: ceres, destination: mars, burn: .economy, departure: p2.flight.arrivesAt,
            latestDeparture: p2.flight.arrivesAt, maximumSpend: 1_900
        )
        let p3 = try game.projected(third, from: p2.arrival)
        let start = game.state.player.credits
        try game.send(.schedule(.route([first, second, third]), ship: game.ship))
        let overnight = try game.sleep()
        #expect(overnight.events.count == 3)
        #expect(overnight.state.currentTime == p3.flight.arrivesAt)
        #expect(overnight.state.orders.latest?.kind == .arrived)
        #expect(overnight.state.player.ownedShips[parked.id] == parked)
        #expect(overnight.state.ledger.voyages.count == 3)
        let report = try #require(overnight.state.orders.lastReport)
        #expect(report.cashChange == overnight.state.player.credits - start)
        #expect(report.legs == 3)
        #expect(report.net == overnight.state.ledger.voyages.reduce(0) { $0 + $1.realizedNet })
        #expect(report.duration == overnight.advancedGameSeconds)
        #expect(overnight.state.player.currentStation == mars)
        #expect(overnight.state.player.credits == start + overnight.state.orders.entries.reduce(0) { $0 + $1.credits })
        #expect(overnight.state.player.boardedShip?.lots.isEmpty == true)
        #expect(overnight.state.isPaused)
        var events: [GameEvent] = []
        while !game.state.isPaused && game.now < p3.flight.arrivesAt {
            events += try game.send(.advanceTime(to: game.now.addingDays(17))).events
        }
        #expect(events == overnight.events)
        #expect(game.state == overnight.state)
        #expect(try game.sleep().state == overnight.state)
    }

    @Test func actualArrivalSaleCannotUndoTheFreightSignatureOrDumpCargoBelowItsFloor() throws {
        var game = try OrderTestRun(sellSpare: false)
        var leg = try game.first()
        leg.minimumSpotProceeds = 0
        let expected = try game.projected(leg)
        #expect(expected.spotProceeds > 0)
        leg.minimumSpotProceeds = expected.spotProceeds
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let cash = game.state.player.credits
        #expect(game.state.activeJourney != nil)
        game.catalog.stations[mars]?.marketRules[machine]?.basePrice = 1
        let stopped = try game.sleep()
        #expect(!stopped.state.isPaused)
        #expect(stopped.state.orders.latest?.kind == .stopped)
        #expect(stopped.state.orders.latest?.message.contains("below") == true)
        #expect(stopped.state.orders.latest?.credits == expected.receipt.deliveryPayment)
        #expect(stopped.state.player.credits == cash + expected.receipt.deliveryPayment)
        #expect(stopped.state.player.boardedShip?.cargo == [machine: 1])
        #expect(stopped.state.ledger.latest?.sales.count == 1)
        #expect(stopped.state.orders.lastReport?.net == stopped.state.ledger.latest?.realizedNet)
        #expect(stopped.state.ledger.completedJobs == 1)
        #expect(stopped.events.count == 1)
    }

    @Test func cancellingInFlightDropsRemainingSalesAndLegsButKeepsTheBookedArrival() throws {
        var game = try OrderTestRun(sellSpare: false)
        var leg = try game.first()
        leg.minimumSpotProceeds = 0
        let arrival = try game.projected(leg).flight.arrivesAt
        let back = ScheduledLeg(origin: mars, destination: ceres, burn: .economy, departure: arrival,
                                latestDeparture: arrival, maximumSpend: 1_500)
        try game.send(.schedule(.route([leg, back]), ship: game.ship))
        let signed = game.state.activeJourney
        try game.send(.cancelOrders)
        #expect(game.state.orders.active == nil)
        #expect(game.state.activeJourney == signed)
        let after = try game.sleep()
        #expect(after.events.count == 1)
        #expect(after.state.currentTime == arrival)
        #expect(after.state.player.currentStation == mars)
        #expect(after.state.player.boardedShip?.cargo == [machine: 1])
        #expect(after.state.ledger.completedJobs == 1)
        #expect(after.state.orders.latest?.kind == .cancelled)
    }

    @Test func conflictAndCancelBeforeDepartureNeverSpendOrMoveTheCaptain() throws {
        var game = try OrderTestRun()
        let initial = game.state
        let leg = try game.first(wait: 5)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        game.reject(.schedule(.route([leg]), ship: game.ship))
        game.reject(.park(ship: game.ship))
        game.reject(.refuel(units: 1, station: ceres, ship: game.ship))
        game.reject(.buy(commodity: water, quantity: 1, station: ceres, ship: game.ship))
        game.reject(.depart(destination: mars, burnProfile: .economy, ship: game.ship))
        let ticket = try #require(planner.starlinerOptions(for: game.state, catalog: game.catalog)[mars]?.earliest)
        game.reject(.book(ticket))
        try game.send(.cancelOrders)
        #expect(game.state.player == initial.player)
        #expect(game.state.markets == initial.markets)
        #expect(game.state.ledger == initial.ledger)
        #expect(game.state.orders.active == nil)
        try game.send(.park(ship: game.ship))
        game.reject(.schedule(.route([leg]), ship: initial.player.activeShip!))
    }

    @Test func manualPauseGuardsWaitingFlightTicketAndOfflineElapsedTime() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        try game.send(.setPaused(true))
        try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(game.state.activeJourney == nil)
        game.reject(.advanceTime(to: game.now.addingDays(100)))
        #expect(try game.sleep().state == game.state)
        try game.send(.setPaused(false))
        #expect(game.state.activeJourney != nil)
        try game.send(.advanceTime(to: game.now.addingDays(2)))
        try game.send(.setPaused(true))
        let frozen = try game.sleep()
        #expect(frozen.elapsedRealSeconds == 28_800)
        #expect(frozen.advancedGameSeconds == 0)
        #expect(!frozen.wasCapped)
        #expect(frozen.state == game.state)
        try game.send(.setPaused(false))
        #expect(try game.sleep(1).state.currentTime == game.now.addingDays(1))
        var rider = try OrderTestRun()
        let ticket = try #require(planner.starlinerOptions(for: rider.state, catalog: rider.catalog)[earth]?.cheapest)
        try rider.send(.book(ticket))
        try rider.send(.setPaused(true))
        #expect(try rider.sleep().state == rider.state)
        rider.reject(.advanceTime(to: ticket.arrival))
        try rider.send(.setPaused(false))
        #expect(try rider.sleep().state.currentTime == ticket.arrival)
    }

    @Test func purchaseWaitsForEveryMarginalPriceAndFillsOnceAtFirstEligibleMidnight() throws {
        var game = try OrderTestRun()
        // A recovering warehouse makes the last unit more expensive than the first.
        game.state.markets[ceres]?.listings[water] = MarketListing(stock: 50)
        game.catalog.stations[ceres]?.marketRules[water]?.productionMilliPerDay = 2_000
        let book = try game.state.pricing(at: ceres, for: water, catalog: game.catalog)
        let initial = try book.order(.buy, commodity: water, quantity: 8)
        let ceiling = try #require(book.ask)
        #expect(initial.lastUnitPrice > ceiling)
        let cap = ceiling * 8 - 18
        let request = game.buy(quantity: 8, unit: ceiling, spend: cap)
        let start = game.state
        try game.send(.schedule(request, ship: game.ship))
        #expect(game.state.player == start.player)
        #expect(game.state.orders.active != nil)
        let overnight = try game.sleep()
        #expect(overnight.state.orders.latest?.kind == .filled)
        #expect(overnight.state.isPaused)
        #expect(overnight.state.player.boardedShip?.cargo[water] == 10)
        #expect(overnight.state.currentTime.elapsedSeconds % day == 0)
        let date = overnight.state.currentTime
        let before = try start.projectedPricing(at: ceres, for: water, on: date.addingDays(-1), catalog: game.catalog)
        let current = try start.projectedPricing(at: ceres, for: water, on: date, catalog: game.catalog)
        let quote = try current.order(.buy, commodity: water, quantity: 8)
        #expect(try before.order(.buy, commodity: water, quantity: 8).total > cap)
        #expect(quote.total <= cap)
        #expect(quote.lastUnitPrice <= ceiling)
        #expect(overnight.state.player.credits == start.player.credits - quote.total)
        while !game.state.isPaused && game.now < date {
            try game.send(.advanceTime(to: game.now.addingDays(1)))
        }
        #expect(game.state == overnight.state)
        #expect(try game.sleep().state == game.state)
    }

    @Test func impossiblePurchaseExpiresInclusivelyAndLeavesTheHoldUntouched() throws {
        var game = try OrderTestRun()
        let player = game.state.player
        let expiry = game.now.addingDays(20)
        try game.send(.schedule(game.buy(quantity: 8, unit: 1, spend: 8, days: 20), ship: game.ship))
        let result = try game.sleep()
        #expect(result.state.orders.active == nil)
        #expect(result.state.player == player)
        #expect(result.state.currentTime == expiry)
        #expect(result.state.orders.latest?.kind == .stopped)
        #expect(result.state.orders.latest?.message.contains("expired") == true)
        #expect(result.state.isPaused)
    }
}

extension ScheduledTradingTests {
    @Test func offPortAlertRecordsTheFirstMidnightOfAShortSolarFlareEvenAfterRecovery() throws {
        var game = try OrderTestRun()
        try game.send(.schedule(.route([game.first()]), ship: game.ship))
        game.state = try game.sleep().state
        try game.send(.setPaused(false))
        for _ in 0..<30 {
            if game.state.liveEvents.contains(where: { $0.kind == .storm }) { break }
            let next = try #require(game.state.world?.nextAnnouncement)
            try game.send(.advanceTime(to: next))
        }
        let flare = try #require(game.state.liveEvents.first(where: { $0.kind == .storm }))
        let nearest = try #require(flare.impacts.first)
        try game.send(.advanceTime(to: flare.begins(nearest)))
        let current = try game.state.pricing(at: nearest.station, for: nearest.commodity, catalog: game.catalog)
        let high = try game.state.projectedPricing(at: nearest.station, for: nearest.commodity, on: flare.recoversAt, catalog: game.catalog)
        let target = try #require(high.bid)
        #expect(try #require(current.bid) < target)
        let watch = PriceWatch(station: nearest.station, item: nearest.commodity, side: .sell, target: target)
        try game.send(.readOrders)
        try game.send(.watch(watch))
        #expect(game.state.orders.watches == [watch])
        let wait = (flare.endsAt.elapsedSeconds - game.now.elapsedSeconds) / day
        let overnight = try game.sleep(wait * OfflineReconciler.dockSecondsPerDay, cap: wait * day)
        #expect(overnight.state.orders.unread == 1)
        #expect(overnight.state.orders.latest?.signal == watch)
        #expect(overnight.state.orders.watches.isEmpty)
        #expect(overnight.state.player == game.state.player)
        let final = try overnight.state.pricing(at: nearest.station, for: nearest.commodity, catalog: game.catalog)
        #expect(try #require(final.bid) < target)
        let fired = try #require(overnight.state.orders.latest?.date)
        #expect(fired <= flare.recoversAt)
        #expect(fired.elapsedSeconds.isMultiple(of: day))
        let justBefore = GameTime(elapsedSeconds: fired.elapsedSeconds - 1)
        try game.send(.advanceTime(to: justBefore))
        #expect(game.state.orders.unread == 0)
        try game.send(.advanceTime(to: fired))
        #expect(game.state.orders.unread == 1)
        try game.send(.advanceTime(to: overnight.state.currentTime))
        #expect(game.state == overnight.state)
        try game.send(.readOrders)
        #expect(try game.sleep(0).state.orders.unread == 0)
    }

    @Test func localSignalsCanBeChangedRemovedAndTriggeredByATradeWhilePaused() throws {
        var game = try OrderTestRun()
        try game.send(.setPaused(true))
        let bid = try #require(try game.state.pricing(at: ceres, for: water, catalog: game.catalog).bid)
        var watch = PriceWatch(station: ceres, item: water, side: .sell, target: bid + 3)
        try game.send(.watch(watch))
        watch.target = bid + 1
        try game.send(.watch(watch))
        #expect(game.state.orders.watches == [watch])
        let ask = PriceWatch(station: mars, item: ore, side: .buy, target: 1)
        try game.send(.watch(ask))
        try game.send(.removeWatch(ask))
        #expect(game.state.orders.watches == [watch])
        try game.send(.buy(commodity: water, quantity: 10, station: ceres, ship: game.ship))
        #expect(game.state.orders.watches.isEmpty)
        #expect(game.state.orders.latest?.signal == watch)
        #expect(game.state.orders.latest?.date == game.now)
        let immediate = PriceWatch(station: mars, item: ore, side: .buy, target: 100)
        try game.send(.watch(immediate))
        #expect(game.state.orders.latest?.signal == immediate)
        #expect(try game.sleep().state == game.state)
    }

    @Test func secondLegCanFailAtTheFirstArrivalWithoutRollingBackThatDelivery() throws {
        var game = try OrderTestRun()
        let first = try game.first()
        let date = try game.projected(first).flight.arrivesAt
        let second = ScheduledLeg(
            origin: mars, destination: ceres, burn: .economy, departure: date, latestDeparture: date,
            purchases: [.init(item: machine, quantity: 2, unitCeiling: 1)], maximumSpend: 1_900
        )
        try game.send(.schedule(.route([first, second]), ship: game.ship))
        let result = try game.sleep()
        let flight = date.elapsedSeconds - game.now.elapsedSeconds
        #expect(result.advancedGameSeconds == flight + 28_800 - (flight + day - 1) / day)
        #expect(result.state.orders.latest?.date == date)
        #expect(result.events.count == 1)
        #expect(result.state.orders.latest?.message.contains("Leg 2/2") == true)
        #expect(result.state.orders.latest?.kind == .stopped)
        #expect(result.state.ledger.completedJobs == 1)
        #expect(result.state.player.currentStation == mars)
        #expect(result.state.player.boardedShip?.cargo.isEmpty == true)
        #expect(!result.state.isPaused)
        #expect(result.state.player.credits == game.state.player.credits + (result.state.ledger.latest?.deliveryPayment ?? 0))
        #expect(result.state.orders.active == nil)
    }
}

extension ScheduledTradingTests {
    @Test func retainedCargoDoesNotSlipIntoTransitForecastAndManualResaleCannotChangeTheOrderReport() throws {
        var game = try OrderTestRun(sellSpare: false)
        let leg = try game.first(wait: 3)
        let plan = try game.projected(leg)
        #expect(plan.flight.manifest.keepExtras == true)
        #expect(plan.flight.manifest.forecastQuantity == leg.offer?.quantity)
        #expect(plan.flight.manifest.forecastNet == plan.net)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure))
        #expect(game.state.activeJourney?.manifest.forecastNet == plan.net)
        try game.send(.advanceTime(to: plan.flight.arrivesAt))
        let close = try #require(game.state.orders.lastReport)
        #expect(close.net == plan.net)
        #expect(game.state.ledger.latest?.realizedNet == plan.net)
        try game.send(.sell(commodity: machine, quantity: 1, station: mars, ship: game.ship))
        #expect(game.state.orders.lastReport == close)
        #expect(game.state.ledger.latest?.realizedNet != close.net)
    }
}

extension ScheduledTradingTests {
    @Test func latestDepartureAccountsForLoadedArrivalBeforeTheBoardCloses() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        let offer = try #require(leg.offer)
        let cutoff = try #require(try planner.latestDeparture(for: leg, from: game.state, catalog: game.catalog))
        #expect(cutoff < offer.acceptUntil)
        leg.departure = cutoff
        leg.latestDeparture = cutoff
        leg.purchases[0].unitCeiling = 30
        leg.maximumSpend = 500
        let forecast = try game.projected(leg)
        #expect(forecast.flight.arrivesAt <= offer.dueAt)
        var late = leg
        late.departure = GameTime(elapsedSeconds: cutoff.elapsedSeconds + 1)
        late.latestDeparture = offer.acceptUntil
        game.reject(.schedule(.route([late]), ship: game.ship))
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let actual = try game.sleep()
        #expect(actual.state.ledger.latest == forecast.receipt)
        #expect(actual.state.ledger.completedJobs == 1)
        #expect(actual.state.ledger.paidTrips == 1)
        #expect(actual.state.currentTime == forecast.flight.arrivesAt)
    }
}

extension ScheduledTradingTests {
    @Test func stoppedTermsSurviveDockTimeWithoutAuthorityUntilReapprovedOrDiscardedOnDeparture() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 2)
        leg.purchases[0].unitCeiling = 1
        try game.send(.schedule(.route([leg]), ship: game.ship))
        game.state = try game.sleep().state
        #expect(!game.state.isPaused)
        #expect(game.state.orders.active == nil)
        #expect(game.state.orders.revision?.leg == leg)
        #expect(game.now.elapsedSeconds == leg.departure.elapsedSeconds + 28_800 - 2)
        #expect(try game.sleep().state.orders.revision == game.state.orders.revision)
        let wallet = game.state.player.credits
        var resumed = game
        try resumed.send(.setPaused(false))
        try resumed.send(.advanceTime(to: game.now.addingDays(1)))
        #expect(resumed.state.orders.revision?.leg == leg)
        #expect(resumed.state.player == game.state.player)
        var rebooked = game
        try rebooked.send(.depart(destination: mars, burnProfile: .economy, ship: rebooked.ship))
        #expect(rebooked.state.orders.revision == nil)
        #expect(!rebooked.state.isPaused)
        try game.send(.setPaused(true))
        leg.departure = game.now
        leg.purchases[0].unitCeiling = 100
        leg.maximumSpend = 300
        try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(game.state.orders.revision == nil)
        #expect(game.state.orders.active?.leg == leg)
        #expect(game.state.player.credits == wallet)
        try game.send(.setPaused(false))
        #expect(game.state.activeJourney?.manifest.contract == leg.offer)
        #expect(game.state.player.credits < wallet)
        #expect(try game.sleep().state.ledger.completedJobs == 1)
    }

    @Test func aPausedScheduledFlightMustStillBeInProgressAtItsCheckpoint() throws {
        var game = try OrderTestRun()
        let leg = try game.first(wait: 10)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure))
        try game.send(.setPaused(true))
        let flight = try #require(game.state.activeJourney)
        #expect(try game.sleep().state == game.state)
        for time in [flight.departedAt.addingDays(-1), flight.arrivesAt, flight.arrivesAt.addingDays(1)] {
            game.state.currentTime = time
            #expect(throws: OfflineReconciliationError.self) {
                _ = try game.sleep(0)
            }
        }
    }

    @Test func watchesAreBoundedAndBadSavedOrdersAreRejectedEvenWhilePaused() throws {
        var game = try OrderTestRun()
        try game.send(.setPaused(true))
        for station in [ceres, mars] {
            for item in game.catalog.commodities.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                if game.state.orders.watches.count == CaptainOrders.maximumWatches { break }
                try game.send(.watch(.init(station: station, item: item, side: .buy, target: 1)))
            }
        }
        #expect(game.state.orders.watches.count == CaptainOrders.maximumWatches)
        game.reject(.watch(.init(station: earth, item: ore, side: .buy, target: 1)))
        game.reject(.watch(.init(station: earth, item: ore, side: .sell, target: -1)))
        let first = try game.first()
        try game.send(.schedule(.route([first]), ship: game.ship))
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state)
        let data = try JSONEncoder().encode(saved)
        let original = try #require(String(data: data, encoding: .utf8))
        let broken = original.replacingOccurrences(of: "\"unitCeiling\":\(first.purchases[0].unitCeiling)", with: "\"unitCeiling\":-1")
        #expect(original != broken)
        let corrupt = try JSONDecoder().decode(SaveEnvelope.self, from: Data(broken.utf8))
        let loader = OfflineReconciler(clock: OrderClock(seconds: 0))
        #expect(throws: OfflineReconciliationError.self) {
            _ = try loader.reconcile(corrupt, catalog: game.catalog, commandHandler: engine)
        }
        #expect(try game.sleep().state == game.state)
    }
}
