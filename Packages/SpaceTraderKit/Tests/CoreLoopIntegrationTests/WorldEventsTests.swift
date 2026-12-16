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
private let food = CommodityID(rawValue: "commodity.food")
private let ore = CommodityID(rawValue: "commodity.ore")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")
private let mercury = StationID(rawValue: "station.mercury-helios-forge")
private let callisto = StationID(rawValue: "station.callisto-freeport")
private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())

private struct Clock: UnixWallClock {
    let now: Int64
    func nowUnixSeconds() -> Int64 { now }
}
private extension GameTime {
    func plus(_ days: Int64, _ seconds: Int64 = 0) -> Self {
        Self(elapsedSeconds: elapsedSeconds + days * day + seconds)
    }
}

private struct Career {
    var state = GameContent.coreLoop.initialState
    var catalog = GameContent.coreLoop.catalog
    var ship: ShipID { state.player.activeShip! }
    var now: GameTime { state.currentTime }
    var desk: FreightDesk { FreightDesk(state: state, catalog: catalog, planner: planner) }

    mutating func apply(_ command: GameCommand) throws {
        let result = handler.transition(for: command, from: state, catalog: catalog)
        if case .rejected(let reason) = result.result { throw reason }
        state = result.state
    }

    mutating func start(_ seed: UInt64 = 31) throws {
        state.worldSeed = seed
        let first = try #require(state.board.offers.first { $0.destination == mars && $0.commodity == water })
        try apply(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship))
        try apply(.buy(commodity: water, quantity: 8, station: ceres, ship: ship))
        try apply(.signAndDepart(offer: first.id, burnProfile: .economy, ship: ship))
        let arrival = try #require(state.activeJourney?.arrivesAt)
        try apply(.advanceTime(to: arrival))
    }

    mutating func next(_ kind: WorldEventKind) throws -> WorldEvent {
        for _ in 0..<100 {
            if let event = state.liveEvents.first(where: { $0.kind == kind }) { return event }
            let date = try #require(state.world?.nextAnnouncement)
            try apply(.advanceTime(to: date))
        }
        throw CommandRejection(reason: .invalidState, message: "Missing \(kind)")
    }

    mutating func reload() throws -> SaveEnvelope {
        let envelope = SaveEnvelope(savedAtUnixSeconds: 100, state: state)
        let restored = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(envelope))
        #expect(restored == envelope)
        try restored.state.checkWire(catalog: catalog)
        state = restored.state
        return restored
    }
}

struct WorldEventsTests {
    @Test
    func openingProtectedThenLocalResponseFundedAndReachable() throws {
        var run = Career()
        var idle = run
        try idle.apply(.advanceTime(to: idle.now.plus(8_000)))
        #expect(idle.state.world == nil)
        #expect(idle.state.board.offers.allSatisfy { $0.eventID == nil })
        try run.start()
        let event = try #require(run.state.liveEvents.first)
        #expect(event.kind == .conveyor)
        #expect(event.phase(at: run.now) == .forecast)
        #expect(event.recoversAt.elapsedSeconds - event.startsAt.elapsedSeconds == 180 * day)
        #expect(event.orders.count == 1)
        let offer = try #require(event.orders.first)
        #expect(run.state.board.offers.contains(offer))
        #expect(event.budget == offer.lane.payment + offer.lane.priorityBonus)
        #expect(run.state.news(at: mars).first?.id == event.id)
        try run.apply(.advanceTime(to: run.now.plus(90)))
        #expect(run.state.board.offers.contains(offer))
    }

    @Test
    func contributionIsPaidOnceAndRepairsShortenThePhysicalDisruption() throws {
        var run = Career()
        try run.start()
        var untreated = run
        let story = try #require(run.state.liveEvents.first)
        let job = try #require(run.desk.jobs.first { $0.offer.eventID == story.id })
        let load = try #require(job.best)
        let offer = job.offer
        #expect(load.affordable)
        try run.apply(.buy(commodity: machinery, quantity: job.missing, station: mars, ship: run.ship))
        if load.forecast.fuelToBuy > 0 {
            try run.apply(.refuel(units: load.forecast.fuelToBuy, station: mars, ship: run.ship))
        }
        let flight = load.forecast.quote
        try run.apply(.advanceTime(to: GameTime(elapsedSeconds: flight.departureElapsedSeconds)))
        try run.apply(.signAndDepart(offer: offer.id, burnProfile: flight.burnProfile, ship: run.ship))
        let arrival = try #require(run.state.activeJourney?.arrivesAt)
        let money = run.state.player.credits
        let envelope = try run.reload()
        let seconds = arrival.elapsedSeconds - run.now.elapsedSeconds
        let clock = OfflineReconciler(clock: Clock(now: 100 + seconds), gameSecondsPerRealSecond: 1, maxOfflineGameSeconds: seconds)
        let offline = try clock.reconcile(envelope, catalog: run.catalog, commandHandler: handler)
        try run.apply(.advanceTime(to: arrival))
        #expect(offline.state == run.state)
        let updated = try #require(run.state.world?.history.first { $0.id == story.id })
        #expect(updated.deliveries.count == 1)
        #expect(updated.openOrders.isEmpty)
        #expect(updated.paid <= updated.budget)
        #expect(updated.paid == offer.payout(at: arrival))
        #expect(updated.daysSaved > 0)
        #expect(updated.endsAt == story.endsAt.plus(-Int64(updated.daysSaved)))
        #expect(run.state.ledger.latest?.response == updated.deliveries.first)
        #expect(run.state.ledger.latest?.marketNews?.contains(story.headline) == true)
        #expect(run.state.player.credits == money + updated.paid)
        let paid = try run.reload()
        try run.apply(.advanceTime(to: arrival))
        #expect(run.state == paid.state)
        try run.apply(.advanceTime(to: story.recoversAt))
        try untreated.apply(.advanceTime(to: story.recoversAt))
        let restored = try run.state.pricing(at: ceres, for: water, catalog: run.catalog)
        let stalled = try untreated.state.pricing(at: ceres, for: water, catalog: run.catalog)
        #expect(restored.listing.stock > stalled.listing.stock)
        #expect(run.state.ledger.completedJobs == 2)
    }

    @Test
    func tickSizeSavesAndBoardBoundariesCannotChangeAnEditionOrInventory() throws {
        var whole = Career()
        try whole.start()
        let epoch = whole.now
        var split = whole
        for i in 1...76 {
            try split.apply(.advanceTime(to: epoch.plus(Int64(317 * i), Int64(i))))
            if i.isMultiple(of: 11) { _ = try split.reload() }
        }
        try whole.apply(.advanceTime(to: split.now))
        #expect(whole.state == split.state)
        #expect(whole.state.world?.history.count == 24)
        #expect(whole.state.world?.history == split.state.world?.history)
        #expect(whole.state.markets == split.state.markets)
    }

    @Test
    func seededCalendarCoversEveryStoryWithoutIllegalOverlaps() throws {
        var run = Career()
        try run.start()
        var kinds = Set<WorldEventKind>()
        var intensity = Set<String>()
        var breakCount = 0
        var ports = Set<StationID>()
        for _ in 0..<96 {
            let event = try #require(run.state.world?.history.first)
            #expect(event.announcedAt == run.now)
            try run.state.checkWire(catalog: run.catalog)
            if let label = event.intensity { intensity.insert(label) }
            if event.kind == .strike, let port = event.impacts.first?.station { ports.insert(port) }
            if event.kind.isBreakthrough { breakCount += 1 }
            kinds.insert(event.kind)
            #expect(event.announcedAt < event.startsAt)
            #expect(event.startsAt < event.recoversAt)
            #expect(event.recoversAt < event.endsAt)
            #expect(run.state.liveEvents.filter { $0.scope == .system }.count <= 1)
            for other in run.state.liveEvents where other.id != event.id {
                if event.scope != .system && other.scope != .system {
                    #expect(event.impacts.allSatisfy { !other.affects($0.station, $0.commodity) })
                }
            }
            let date = try #require(run.state.world?.nextAnnouncement)
            try run.apply(.advanceTime(to: date))
        }
        #expect(kinds == Set(WorldEventKind.allCases))
        #expect(ports.count >= 2)
        #expect(intensity.count >= 3)
        #expect(breakCount == 12)
    }

    @Test
    func flareStrengthAndStaggerFollowDistanceAndNeverRepriceAPumpOrSeat() throws {
        var run = Career()
        try run.start()
        let storm = try run.next(.storm)
        #expect(storm.scope == .system)
        #expect(storm.impacts.map(\.station) == [mercury, venus, earth, mars, StationID(rawValue: "station.vesta-quiet-works"), ceres,
                                                  callisto, StationID(rawValue: "station.titan-stillwater"),
                                                  StationID(rawValue: "station.neptune-far-sound")])
        #expect(storm.impacts.count == 9)
        #expect(storm.orders.count == 2)
        for (near, far) in zip(storm.impacts, storm.impacts.dropFirst()) {
            #expect(near.demand > far.demand)
            #expect(near.delay < far.delay)
            #expect(near.commodity == cells)
        }
        let near = try #require(storm.impacts.first)
        let far = try #require(storm.impacts.last)
        #expect(storm.flow(near, at: storm.begins(near)) == -near.demand)
        #expect(storm.flow(far, at: storm.begins(near)) == 0)
        #expect(storm.flow(near, at: storm.recoversAt) > 0)
        #expect(storm.flow(near, at: storm.endsAt) == 0)
        let fuel = try run.state.pricing(at: mercury, for: cells, catalog: run.catalog)
        let target = storm.begins(far).plus(120)
        let projected = try run.state.projectedPricing(at: mercury, for: cells, on: target, catalog: run.catalog)
        try run.apply(.advanceTime(to: target))
        let observed = try run.state.pricing(at: mercury, for: cells, catalog: run.catalog)
        #expect(projected.listing == observed.listing)
        #expect(observed.pressureMilliPerDay == fuel.pressureMilliPerDay - near.demand)
        #expect(observed.listing.stockMilli < fuel.listing.stockMilli)
        #expect(observed.bid! > fuel.bid!)
        let seats = planner.starlinerOptions(for: run.state, catalog: run.catalog)
        #expect(seats.count == run.catalog.stations.count - 1)
        #expect(seats[earth]?.cheapest.charge == 120)
        #expect(run.catalog.stations[mercury]?.services.propellantUnitPrice == 20)
    }

    @Test
    func researchCreatesSharpOpposingSwingsInTheSelectedGoods() throws {
        for kind in [WorldEventKind.printer, .foundry, .orchard] {
            var run = Career()
            try run.start()
            let story = try run.next(kind)
            let impact = try #require(story.impacts.first)
            let start = story.begins(impact)
            try run.apply(.advanceTime(to: start))
            let before = try run.state.pricing(at: impact.station, for: impact.commodity, catalog: run.catalog)
            let predicted = try run.state.projectedPricing(at: impact.station, for: impact.commodity, on: start.plus(45), catalog: run.catalog)
            try run.apply(.advanceTime(to: start.plus(45)))
            let after = try run.state.pricing(at: impact.station, for: impact.commodity, catalog: run.catalog)
            #expect(after.listing == predicted.listing)
            let old = try #require(before.bid)
            let new = try #require(after.bid)
            if kind == .foundry { #expect(new * 10 > old * 15) }
            else { #expect(new * 10 < old * 7) }
            #expect((new > old) == (after.listing.stock < before.listing.stock))
        }
    }

    @Test
    func aWalkoutPausesNewHeavyJobsButLeavesOtherWorkAndPassengerService() throws {
        var run = Career()
        try run.start()
        let strike = try run.next(.strike)
        let port = try #require(strike.impacts.first?.station)
        run.state.player.currentStation = port
        try run.apply(.advanceTime(to: strike.startsAt.plus(95)))
        let postings = FreightBoard.posted(for: run.state, catalog: run.catalog).offers
        #expect(!postings.isEmpty)
        #expect(postings.allSatisfy { $0.eventID != nil || ![ore, machinery].contains($0.commodity) })
        let ticket = try #require(planner.starlinerOptions(for: run.state, catalog: run.catalog)[earth == port ? mars : earth]?.cheapest)
        try run.apply(.book(ticket))
        let paid = try run.reload()
        var split = run
        try split.apply(.advanceTime(to: ticket.departure))
        try split.apply(.advanceTime(to: ticket.arrival))
        try run.apply(.advanceTime(to: ticket.arrival))
        #expect(run.state == split.state)
        #expect(run.state.player.credits == paid.state.player.credits)
        #expect(run.state.ledger.tickets.first?.ticket == ticket)
        #expect(run.state.player.currentStation == ticket.destination)
    }
}

extension WorldEventsTests {
    @Test
    func distantClockSkipsOnlyRecoveredCyclesAndRebuildsActualOffers() throws {
        var whole = Career()
        try whole.start()
        var split = whole
        let far = whole.now.plus(1_023_800, 958)
        try whole.apply(.advanceTime(to: far))
        // Several chunks smaller than a weather cycle force ordinary issuance.
        while split.now < far {
            try split.apply(.advanceTime(to: min(far, split.now.plus(60_000))))
        }
        #expect(whole.state == split.state)
        let last = GameTime(elapsedSeconds: .max)
        try whole.apply(.advanceTime(to: last))
        try split.apply(.advanceTime(to: .init(elapsedSeconds: .max / 2)))
        try split.apply(.advanceTime(to: last))
        #expect(whole.state == split.state)
        #expect(whole.state.world?.nextAnnouncement == nil)
        #expect(whole.state.world?.history.count == 24)
        #expect(whole.state.markets.values.allSatisfy { $0.lastUpdatedAt == last })
    }
}

private extension Career {
    mutating func position(at port: StationID, model: String = "cicada") throws {
        let hull = try #require(catalog.hulls[ShipHullID(rawValue: "hull." + model)])
        state.player.currentStation = port
        state.player.credits = 10_000
        state.player.ownedShips[ship] = hull.stockShip(id: ship, serial: 2)
        state.board = .posted(for: state, catalog: catalog)
    }

    mutating func launch(_ load: LoadPlan) throws {
        let port = try #require(state.player.currentStation)
        let order = try #require(load.offer)
        for buy in load.purchases {
            try apply(.buy(commodity: buy.commodity, quantity: buy.quantity, station: port, ship: ship))
        }
        if load.forecast.fuelToBuy > 0 {
            try apply(.refuel(units: load.forecast.fuelToBuy, station: port, ship: ship))
        }
        let leg = load.forecast.quote
        try apply(.advanceTime(to: GameTime(elapsedSeconds: leg.departureElapsedSeconds)))
        try apply(.signAndDepart(offer: order.id, burnProfile: leg.burnProfile, ship: ship))
    }
}

extension WorldEventsTests {
    @Test
    func archiveHasTheActualClosingQuoteAndIgnoresLaterTrades() throws {
        var run = Career()
        try run.start()
        let event = try #require(run.state.liveEvents.first)
        let opened = try #require(event.impacts.first)
        let opening = try run.state.pricing(at: ceres, for: water, catalog: run.catalog)
        #expect(opened.openingBid == opening.bid)
        var split = run
        for time in [event.startsAt, event.recoversAt, event.endsAt] {
            try split.apply(.advanceTime(to: time.plus(0, -1)))
            _ = try split.reload()
            try split.apply(.advanceTime(to: time))
        }
        let close = try #require(split.state.world?.history.first { $0.id == event.id })
        let price = try split.state.pricing(at: ceres, for: water, catalog: split.catalog)
        #expect(close.impacts.first?.closingBid == price.bid)
        #expect(!split.state.liveEvents.contains { $0.id == event.id })
        try run.apply(.advanceTime(to: event.endsAt.plus(111)))
        try split.apply(.advanceTime(to: run.now))
        #expect(run.state == split.state)
        try split.position(at: ceres)
        try split.apply(.buy(commodity: water, quantity: 6, station: ceres, ship: split.ship))
        #expect(split.state.world?.history.first { $0.id == event.id } == close)
    }

    @Test
    func repairInTransitChangesTheDownstreamProjectionAndPreservesTheSisterOrder() throws {
        var run = Career()
        try run.start()
        let lift = try run.next(.lift)
        let repair = try #require(lift.orders.first { $0.origin == mercury })
        let sister = try #require(lift.orders.first { $0.origin == earth })
        try run.position(at: mercury)
        let load = try #require(run.desk.jobs.first { $0.id == repair.id }?.best)
        let untreated = try run.state.projectedPricing(at: mercury, for: food, on: lift.recoversAt, catalog: run.catalog)
        try run.launch(load)
        let arrival = try #require(run.state.activeJourney?.arrivesAt)
        let estimate = try run.state.projectedPricing(at: mercury, for: food, on: lift.recoversAt, catalog: run.catalog)
        #expect(estimate.listing.stockMilli > untreated.listing.stockMilli)
        try run.apply(.advanceTime(to: arrival))
        let fixed = try #require(run.state.world?.history.first { $0.id == lift.id })
        #expect(fixed.openOrders == [sister])
        #expect(sister.dueAt <= fixed.recoversAt)
        #expect(fixed.paid == repair.payout(at: arrival))
        try run.apply(.advanceTime(to: lift.recoversAt))
        let actual = try run.state.pricing(at: mercury, for: food, catalog: run.catalog)
        #expect(estimate.listing == actual.listing)
        #expect(estimate.pressureMilliPerDay == actual.pressureMilliPerDay)
    }

    @Test
    func breakthroughBatchIsExactAndSeparateFromSustainedDemand() throws {
        var run = Career()
        try run.start()
        for kind in [WorldEventKind.printer, .foundry, .orchard, .scrap] {
            let event = try run.next(kind)
            for item in event.impacts {
                let start = event.begins(item)
                var shipped = 0
                for d in 0..<45 {
                    shipped += event.flow(item, at: start.plus(Int64(d))) - (item.supply - item.demand)
                }
                #expect(shipped == item.batch * 1_000)
                #expect(event.flow(item, at: start.plus(45)) == item.supply - item.demand)
            }
        }
    }

    @Test
    func remotePickupRequiresBothBurnsAndDoesNotSpendOrReserve() throws {
        var run = Career()
        try run.start()
        let dust = try run.next(.dust)
        let offer = try #require(dust.orders.first)
        try run.position(at: venus)
        let before = run.state
        let route = try #require(planner.responseRoute(for: offer, in: run.state, catalog: run.catalog))
        #expect(run.state == before)
        #expect(route.delivery.offer == offer)
        #expect(route.pickup.destination.rawValue == offer.origin.rawValue)
        #expect(route.delivery.forecast.quote.arrivalElapsedSeconds <= offer.dueAt.elapsedSeconds)
        let pickup = route.pickup
        try run.apply(.advanceTime(to: GameTime(elapsedSeconds: pickup.departureElapsedSeconds)))
        try run.apply(.depart(destination: offer.origin, burnProfile: pickup.burnProfile, ship: run.ship))
        try run.apply(.advanceTime(to: GameTime(elapsedSeconds: pickup.arrivalElapsedSeconds)))
        let load = try #require(run.desk.jobs.first { $0.id == offer.id }?.best)
        #expect(load.forecast.quote.arrivalElapsedSeconds == route.delivery.forecast.quote.arrivalElapsedSeconds)
        try run.launch(load)
        try run.apply(.advanceTime(to: try #require(run.state.activeJourney?.arrivesAt)))
        #expect(run.state.ledger.latest?.response?.id == offer.id)
        #expect(planner.responseRoute(for: offer, in: run.state, catalog: run.catalog) == nil)
        run.state = before
        try run.apply(.advanceTime(to: offer.dueAt.plus(0, -1)))
        #expect(planner.responseRoute(for: offer, in: run.state, catalog: run.catalog) == nil)
    }
}

extension WorldEventsTests {
    @Test
    func anActualSaleRedirectsTheConvoyAndHealthyPantriesGetNone() throws {
        var run = Career()
        try run.start()
        run.catalog.stories.removeAll { $0.kind != .convoy }
        let issue = try #require(run.state.world?.nextAnnouncement)
        try run.apply(.advanceTime(to: issue.plus(0, -1)))
        for (port, station) in run.catalog.stations {
            let target = try #require(station.marketRules[food]?.targetStock)
            run.state.markets[port]?.listings[food]?.stockMilli = target * 700
        }
        var healthy = run
        try healthy.apply(.advanceTime(to: issue))
        #expect(!healthy.state.liveEvents.contains { $0.kind == .convoy })
        try run.position(at: earth)
        let earthTarget = try #require(run.catalog.stations[earth]?.marketRules[food]?.targetStock)
        let outerTarget = try #require(run.catalog.stations[callisto]?.marketRules[food]?.targetStock)
        run.state.markets[earth]?.listings[food]?.stockMilli = earthTarget * 500
        run.state.markets[callisto]?.listings[food]?.stockMilli = outerTarget * 510
        run.state.player.ownedShips[run.ship]?.lots = [.init(commodity: food, quantity: 5, unitCost: 50)]
        var supplied = run
        try supplied.apply(.sell(commodity: food, quantity: 5, station: earth, ship: supplied.ship))
        try supplied.apply(.advanceTime(to: issue))
        try run.apply(.advanceTime(to: issue))
        #expect(run.state.liveEvents.first?.kind == .convoy)
        #expect(run.state.liveEvents.first?.impacts.first?.station == earth)
        #expect(supplied.state.liveEvents.first?.kind == .convoy)
        #expect(supplied.state.liveEvents.first?.impacts.first?.station == callisto)
    }

    @Test
    func signedPartsSurviveAStrikeAtTheLoadingPort() throws {
        var run = Career()
        try run.start()
        run.catalog.stories.removeAll { $0.kind != .strike || $0.impacts.first?.station != mars }
        let offer = try #require(run.state.liveEvents.first?.orders.first)
        let strike = try run.next(.strike)
        // Dispatch just ahead of the walkout so the ship is still flying
        // when the port closes, even on the faster timetable.
        let lastCall = strike.startsAt.addingDays(-10)
        if lastCall > run.now { try run.apply(.advanceTime(to: lastCall)) }
        let before = try #require(run.desk.jobs.first { $0.offer == offer }?.best)
        #expect(before.waitSeconds == 0)
        try run.launch(before)
        #expect(strike.affects(mars, machinery))
        let arrival = try #require(run.state.activeJourney?.arrivesAt)
        #expect(run.now < strike.startsAt)
        #expect(arrival > strike.startsAt)
        try run.apply(.advanceTime(to: strike.startsAt))
        #expect(run.state.activeJourney?.manifest.contract == offer)
        _ = try run.reload()
        try run.apply(.advanceTime(to: arrival))
        #expect(run.state.ledger.latest?.response?.amount == offer.payout(at: arrival))
        #expect(run.state.ledger.latest?.remaining.isEmpty == true)
    }
}

extension WorldEventsTests {
    @Test
    func priceTapeSeparatesKnownBidsFromForecastsDuringOfflineCatchUp() throws {
        var run = Career()
        try run.start()
        let event = try run.next(.printer)
        let item = try #require(event.impacts.first)
        let first = run.state.firstRun(of: event, at: item, catalog: run.catalog)
        #expect(first.map(\.day) == Array(stride(from: 0, through: 45, by: 5)))
        #expect(first.allSatisfy { !$0.recorded })
        try run.apply(.advanceTime(to: event.startsAt.plus(19)))
        let mid = run.state.firstRun(of: event, at: item, catalog: run.catalog)
        #expect(mid.filter(\.recorded).map(\.day) == [0, 5, 10, 15])
        let saved = try run.reload()
        let clock = OfflineReconciler(clock: Clock(now: 126), gameSecondsPerRealSecond: day)
        let offline = try clock.reconcile(saved, catalog: run.catalog, commandHandler: handler)
        let prices = offline.state.firstRun(of: event, at: item, catalog: run.catalog)
        #expect(prices.allSatisfy { $0.recorded })
        #expect(prices.map(\.bid) == first.map(\.bid))
        try run.apply(.advanceTime(to: event.endsAt))
        #expect(run.state.firstRun(of: event, at: item, catalog: run.catalog) == prices)
    }

    @Test
    func damagedClockAndForgedOffersAreRejectedBeforeReload() throws {
        var run = Career()
        try run.start()
        let data = try JSONEncoder().encode(run.state)
        let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let calendar = try #require(payload["world"] as? [String: Any])
        for field in ["dates", "order", "rates"] {
            var object = payload
            var broken = calendar
            var history = try #require(calendar["history"] as? [[String: Any]])
            if field == "dates" {
                history[0]["recoversAt"] = ["elapsedSeconds": -1]
            } else if field == "order" {
                history[0]["orders"] = []
            } else {
                var impacts = try #require(history[0]["impacts"] as? [[String: Any]])
                impacts[0]["batch"] = Int.max
                history[0]["impacts"] = impacts
            }
            broken["history"] = history
            object["world"] = broken
            let state = try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: object))
            let envelope = SaveEnvelope(savedAtUnixSeconds: 99, state: state)
            for now in [99, 101] {
                let clock = OfflineReconciler(clock: Clock(now: Int64(now)))
                #expect(throws: OfflineReconciliationError.self) {
                    _ = try clock.reconcile(envelope, catalog: run.catalog, commandHandler: handler)
                }
            }
        }
    }
}
