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
private let day = CoreLoopCommandHandler.gameDaySeconds

private typealias JSON = [String: Any]

private struct ActivityClock: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

/// Under My Own Name on world 31, docked at Ceres in the Pipit with an
/// empty hold: 2,415 cr.
private func ownName() throws -> OrderTestRun {
    var game = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
    let cargo = game.state.player.boardedShip?.cargo.sorted { $0.key.rawValue < $1.key.rawValue } ?? []
    for (item, quantity) in cargo {
        try game.send(.sell(commodity: item, quantity: quantity, station: ceres, ship: game.ship))
    }
    return game
}

private func line(_ work: StandingOrders.Work = .mixed, trips: Int = 12, minimumNet: Int = 50,
                  waitDays: Int = 30) -> StandingOrders {
    StandingOrders(home: ceres, otherPort: vesta, work: work, trips: trips, maximumSpend: 1_812,
                   cashReserve: 483, fuelReserve: 2, minimumNet: minimumNet, waitDays: waitDays)
}

/// `state` saved and reloaded `seconds` of real time later.
private func reconcile(_ state: GameState, catalog: GameCatalog, after seconds: Int64) throws -> OfflineReconciliationSummary {
    let save = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
    let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(save))
    #expect(copy == save)
    return try OfflineReconciler(clock: ActivityClock(seconds: seconds)).reconcile(copy, catalog: catalog, commandHandler: engine)
}

/// `state` saved, its standing summary edited as JSON, and loaded again
/// with every check.
private func tampered(_ state: GameState, catalog: GameCatalog, _ edit: (inout JSON) throws -> Void) throws -> GameState {
    let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
    var root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as? JSON)
    var saved = try #require(root["state"] as? JSON)
    var orders = try #require(saved["savedOrders"] as? JSON)
    var standing = try #require(orders["standing"] as? JSON)
    try edit(&standing)
    orders["standing"] = standing
    saved["savedOrders"] = orders
    root["state"] = saved
    let data = try JSONSerialization.data(withJSONObject: root)
    return try JSONDecoder().decode(SaveEnvelope.self, from: data).state.restored(in: catalog)
}

/// The same save as beta 24 wrote it: a standing summary with no activity.
private func asBeta24(_ state: GameState, catalog: GameCatalog) throws -> GameState {
    let old = try tampered(state, catalog: catalog) { $0["activity"] = nil }
    #expect(old.orders.standing?.activity == nil)
    return old
}

/// Edit the saved activity.
private func activity(_ standing: inout JSON, _ edit: (inout JSON) throws -> Void) throws {
    var record = try #require(standing["activity"] as? JSON)
    try edit(&record)
    standing["activity"] = record
}

/// What a landing carried, read independently of `StandingActivity.Load`.
private func kind(of manifest: FlightManifest) -> StandingActivity.Load {
    let freight = manifest.contract != nil && manifest.contract?.lane.passenger == nil
    let seated = manifest.passengers != nil || manifest.contract?.lane.passenger != nil
    if freight && seated { return .freightAndPassengers }
    if freight { return .freight }
    if seated { return .passengers }
    return manifest.cargo.isEmpty ? .empty : .market
}

struct StandingActivityTests {
    // MARK: What a landing carried

    /// Kinds come from what is aboard, never from what it paid: freight and
    /// a cabin on the same landing count once, as both, and a flight with
    /// nothing aboard is empty.
    @Test func loadKindsComeFromTheManifestItself() throws {
        let game = try ownName()
        let freight = try planner.standingPreview(line(.freight), from: game.state, catalog: game.catalog).first.plan.forecast.manifest
        let market = try planner.standingPreview(line(.market, minimumNet: 20), from: game.state, catalog: game.catalog).first.plan.forecast.manifest
        let cabin = try planner.standingPreview(line(.passengers, minimumNet: 1), from: game.state, catalog: game.catalog).first.plan.forecast.manifest
        #expect(freight.contract != nil && market.contract == nil && cabin.passengers != nil)
        #expect(StandingActivity.Load(freight) == .freight)
        #expect(StandingActivity.Load(market) == .market)
        #expect(StandingActivity.Load(cabin) == .passengers)
        // Paired work, as a later change will sign it: one landing, both kinds.
        let paired = FlightManifest(cargo: freight.cargo, contract: freight.contract, passengers: cabin.passengers,
                                    fuelValue: freight.fuelValue)
        #expect(StandingActivity.Load(paired) == .freightAndPassengers)
        // A sponsored crate is signed freight; a manifest with nothing aboard
        // is an empty hop, whatever it cost.
        #expect(StandingActivity.Load(FlightManifest(sponsoredFuel: 4)) == .freight)
        #expect(StandingActivity.Load(FlightManifest(fuelValue: 300, fees: 40)) == .empty)
        // Passengers with spare market cargo are still a passenger landing.
        let seatedCargo = FlightManifest(cargo: market.cargo, passengers: cabin.passengers)
        #expect(StandingActivity.Load(seatedCargo) == .passengers)
        var counts = StandingActivity.Landings()
        for load in StandingActivity.Load.allCases { counts.add(load) }
        counts.add(.freightAndPassengers)
        #expect(counts.total == 6 && counts[.freightAndPassengers] == 2 && counts[.empty] == 1)
    }

    // MARK: Work flown through a long absence

    /// A 60-flight line: each landing is counted once by its real manifest,
    /// the counts add up to the summary's landings, and they survive the
    /// rolling log, price alerts that displace every order entry, ledger
    /// rotation and a reload. Nothing about the flights, cash or net
    /// changes, and an ended line counts nothing more.
    @Test func aLongLineCountsEachLandingOnceAndOutlivesTheLogs() throws {
        var game = try ownName()
        let terms = StandingOrders(home: ceres, otherPort: vesta, work: .mixed, trips: 60, maximumSpend: 1_800,
                                   cashReserve: 250, fuelReserve: 2, minimumNet: 35, waitDays: 180, service: true)
        try game.send(.schedule(.standing(terms), ship: game.ship))
        let approved = try #require(game.state.orders.standing?.activity)
        #expect(approved.fromApproval && approved.landingsComplete && approved.lastMissKnown)
        #expect(approved.landings.total == 0 && approved.lastLanding == nil && approved.lastMiss == nil)

        var expected = StandingActivity.Landings()
        var firstFlight: JourneyID?
        var lastFlight: ActiveJourney?
        var flown = 0
        while game.state.orders.active != nil {
            let flight = game.state.activeJourney
            try game.send(.advanceTime(to: #require(game.state.schedule.nextBoundary)))
            if let flight, game.state.ledger.latest?.id == flight.id, flight.id != lastFlight?.id {
                expected.add(kind(of: flight.manifest))
                firstFlight = firstFlight ?? flight.id
                lastFlight = flight
                flown += 1
            }
            try #require(flown <= 60)
        }
        let summary = try #require(game.state.orders.standing)
        let record = try #require(summary.activity)
        #expect(record.landings.freight > 0 && record.landings.passengers > 0, "Mixed work flew both kinds")
        #expect(summary.arrived == 60 && flown == 60)
        #expect(record.landings == expected && record.landings.total == summary.arrived)
        #expect(record.landings.total == game.state.orders.lastRun?.totals.landings)
        let last = try #require(record.lastLanding)
        let final = try #require(lastFlight)
        #expect(last.journey == final.id && last.flight == 60 && last.port == final.destination)
        #expect(last.origin == final.origin && last.date == final.arrivesAt && last.load == kind(of: final.manifest))
        #expect(last.cargo == final.manifest.quantity && last.passengers == final.manifest.passengerCount)
        #expect(game.state.orders.entries.count == CaptainOrders.historyLimit)
        #expect(game.state.orders.latest?.reason == .flightsComplete(60))

        // Price alerts push every order entry out of the log.
        let alert = PriceWatch(station: vesta, item: water, side: .buy, target: 1_000_000)
        for _ in 0..<CaptainOrders.historyLimit { try game.send(.watch(alert)) }
        #expect(game.state.orders.entries.allSatisfy { $0.kind == .price })
        #expect(game.state.orders.standing == summary, "Alerts change no part of the ended summary")
        let reloaded = try reconcile(game.state, catalog: game.catalog, after: 3_600).state
        try reloaded.checkOrders(catalog: game.catalog)
        #expect(reloaded.orders.standing == summary)
        let opening = try #require(firstFlight)
        #expect(!reloaded.ledger.voyages.contains { $0.id == opening }, "The first landing's receipt has rotated out")
    }

    // MARK: Missed work

    /// A floor no departure meets: the line waits once, remembers the best
    /// net and the floor, looks again without counting further waits, and
    /// the stop at the end of the wait is the same miss, ended.
    @Test func aWaitRemembersItsShortfallAndEachLookIsNotAnotherWait() throws {
        var game = try ownName()
        let wallet = game.state.player.credits
        let idle = line(minimumNet: 1_000_000, waitDays: 30)
        try game.send(.schedule(.standing(idle), ship: game.ship))
        let start = game.now
        let first = try #require(game.state.orders.standing?.activity?.lastMiss)
        #expect(first.reason == .noDeparture(.belowFloor(bestNet: 911, floor: 1_000_000)))
        #expect(first.shortfall == .belowFloor(bestNet: 911, floor: 1_000_000) && !first.atLanding)
        #expect(first.since == start && first.checked == start && first.looks == 1)
        #expect(first.port == ceres && first.flight == 1 && first.outcome == .waiting && first.looksComplete)

        try game.send(.advanceTime(to: start.addingDays(20)))
        let later = try #require(game.state.orders.standing?.activity?.lastMiss)
        #expect(later.looks > 1 && later.checked > start && later.since == start && later.outcome == .waiting)
        #expect(game.state.orders.standing?.waits == 1 && game.state.orders.account?.totals.waits == 1)

        // The same wait in many short reloads reaches the same record.
        var split = game.state
        var reloads = 0
        try game.send(.advanceTime(to: start.addingDays(40)))
        while split.orders.active != nil {
            split = try reconcile(split, catalog: game.catalog, after: 3 * 60).state
            reloads += 1
            try #require(reloads < 500)
        }
        let ended = try #require(game.state.orders.standing)
        let miss = try #require(ended.activity?.lastMiss)
        #expect(ended.end?.kind == .stopped && ended.end?.reason == .noDeparture(.belowFloor(bestNet: 911, floor: 1_000_000)))
        #expect(miss.outcome == .ended && miss.since == start && miss.checked == ended.end?.date)
        #expect(miss.looks > later.looks && miss.looks <= 30 / PassengerOffer.shiftDays + 1)
        #expect(ended.waits == 1 && ended.arrived == 0 && ended.activity?.landings.total == 0)
        #expect(game.state.player.credits == wallet, "A miss records no loss and moves no money")
        #expect(split.orders.standing == ended)
    }

    /// Cancelled while waiting: the miss ends with the line. A wait that a
    /// departure resolves says when it flew, and the line goes on.
    @Test func aWaitEndsWithACancellationOrADeparture() throws {
        var waiting = try ownName()
        try waiting.send(.schedule(.standing(line(minimumNet: 1_000_000)), ship: waiting.ship))
        try waiting.send(.cancelOrders)
        #expect(waiting.state.orders.standing?.activity?.lastMiss?.outcome == .ended)
        #expect(waiting.state.orders.standing?.end?.reason == .cancelled(inFlight: false))

        // A floor today's best freight misses, met once the Vesta ore bid rises.
        var game = try ownName()
        var market = line(.mixed, minimumNet: 1_000)
        market.trips = 2
        try game.send(.schedule(.standing(market), ship: game.ship))
        let start = game.now
        #expect(game.state.orders.standing?.activity?.lastMiss?.outcome == .waiting)
        let base = try #require(game.catalog.stations[vesta]?.marketRules[ore]?.basePrice)
        game.catalog.stations[vesta]?.marketRules[ore]?.basePrice = base * 8
        try game.send(.advanceTime(to: start.addingDays(PassengerOffer.shiftDays)))
        let flight = try #require(game.state.activeJourney)
        let miss = try #require(game.state.orders.standing?.activity?.lastMiss)
        #expect(miss.outcome == .departed(flight.departedAt) && miss.since == start && miss.looks == 1)
        #expect(game.state.orders.standing?.waits == 1)
    }

    /// A bid that collapses in flight: the landing counts once as market
    /// work, and the refused sale is the miss that ended the line, with
    /// the run it belongs to. Nothing is invented about its value.
    @Test func aRefusedSaleAtTheLandingIsTheLastMiss() throws {
        var game = try ownName()
        try game.send(.schedule(.standing(line(.market, minimumNet: 20)), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        game.catalog.stations[vesta]?.marketRules[ore]?.basePrice = 1
        try game.send(.advanceTime(to: flight.arrivesAt))
        let summary = try #require(game.state.orders.standing)
        let record = try #require(summary.activity)
        #expect(summary.end?.reason == .saleRefused(.staleQuote) && summary.arrived == 1)
        #expect(record.landings.market == 1 && record.landings.total == 1)
        #expect(record.lastLanding?.journey == flight.id && record.lastLanding?.load == .market)
        let miss = try #require(record.lastMiss)
        #expect(miss.reason == .saleRefused(.staleQuote) && miss.atLanding && miss.outcome == .ended)
        #expect(miss.flight == 1 && miss.port == vesta && miss.since == flight.arrivesAt && miss.looks == 1)
        #expect(game.state.player.boardedShip?.cargo[ore] == 16)
        try game.coldLoad(seconds: 3_600)
        #expect(game.state.orders.standing == summary)
    }

    /// Cancelled in flight: the departure was the line's, the landing is
    /// not. No landing is counted, then or after the ship lands.
    @Test func cancellingInFlightCountsNoLanding() throws {
        var game = try ownName()
        try game.send(.schedule(.standing(line()), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        try game.send(.cancelOrders)
        try game.send(.advanceTime(to: flight.arrivesAt))
        let summary = try #require(game.state.orders.standing)
        #expect(game.state.ledger.latest?.id == flight.id && summary.arrived == 0)
        #expect(summary.activity?.landings.total == 0 && summary.activity?.lastLanding == nil)
        #expect(summary.activity?.lastMiss == nil && summary.end?.reason == .cancelled(inFlight: true))
        try game.coldLoad(seconds: 3_600)
        #expect(game.state.orders.standing == summary)
    }

    /// A line that reaches its cash target ends with its landing counted,
    /// and a wait on a later run is that run's, after a known landing.
    @Test func aCashTargetEndAndALaterWaitKeepTheirRecords() throws {
        // A wallet set by hand: the orders are checked, not the account history.
        let start = try ownName()
        var rich = start.state
        rich.player.credits = 24_999
        var target = line()
        target.stopAtCash = 25_000
        func apply(_ command: GameCommand) throws {
            let reply = engine.transition(for: command, from: rich, catalog: start.catalog)
            if case .rejected(let issue) = reply.result { throw issue }
            rich = reply.state
            try rich.checkOrders(catalog: start.catalog)
        }
        try apply(.schedule(.standing(target), ship: start.ship))
        try apply(.advanceTime(to: #require(rich.activeJourney).arrivesAt))
        let summary = try #require(rich.orders.standing)
        #expect(summary.end?.reason == .cashTarget(cash: 26_036, goal: 25_000))
        #expect(summary.activity?.landings.total == 1 && summary.activity?.lastMiss == nil)
        // Paused at the target: a save round trip and later days change nothing.
        let copy = try JSONDecoder().decode(GameState.self, from: JSONEncoder().encode(rich))
        #expect(copy.orders.standing == summary)
        try apply(.setPaused(false))
        try apply(.advanceTime(to: rich.currentTime.addingDays(30)))
        #expect(rich.orders.standing == summary)

        // 827 cr out to Vesta; with 500 cr to spend there, the best return nets 566.
        var game = try ownName()
        var short = line(minimumNet: 800)
        short.maximumSpend = 500
        try game.send(.schedule(.standing(short), ship: game.ship))
        let out = try #require(game.state.activeJourney)
        try game.send(.advanceTime(to: out.arrivesAt))
        let record = try #require(game.state.orders.standing?.activity)
        #expect(record.lastLanding?.journey == out.id && record.lastLanding?.flight == 1)
        let miss = try #require(record.lastMiss)
        #expect(miss.port == vesta && miss.flight == 2 && miss.outcome == .waiting && miss.since == out.arrivesAt)
        #expect(miss.shortfall == .belowFloor(bestNet: 566, floor: 800))
        try game.coldLoad(seconds: 0)
        #expect(game.state.orders.standing?.activity == record)
    }

    // MARK: Older saves

    /// Approved while paused, saved before the update, flown after it: a
    /// record from the first landing that still knows every landing.
    @Test func aBeta24LineApprovedWhilePausedCountsEveryLanding() throws {
        var game = try ownName()
        try game.send(.setPaused(true))
        try game.send(.schedule(.standing(line(trips: 2)), ship: game.ship))
        #expect(game.state.activeJourney == nil && game.state.orders.standing?.activity?.fromApproval == true)
        game.state = try asBeta24(game.state, catalog: game.catalog)
        try game.send(.setPaused(false))
        while game.state.orders.active != nil {
            try game.send(.advanceTime(to: #require(game.state.schedule.nextBoundary)))
        }
        let record = try #require(game.state.orders.standing?.activity)
        #expect(!record.fromApproval && record.landingsComplete && record.lastMissKnown)
        #expect(record.landings.total == 2 && game.state.orders.standing?.arrived == 2)
    }

    /// A beta 24 save at approval, underway and ended: each loads, flies
    /// exactly as the current build does, and says what it cannot know.
    @Test func beta24SavesLoadAndSayWhatTheyCannotKnow() throws {
        var game = try ownName()
        let terms = StandingOrders(home: ceres, otherPort: vesta, work: .mixed, trips: 8, maximumSpend: 1_800,
                                   cashReserve: 250, fuelReserve: 2, minimumNet: 35, waitDays: 180)
        try game.send(.schedule(.standing(terms), ship: game.ship))
        let atApproval = game.state
        while (game.state.orders.standing?.arrived ?? 0) < 3 {
            try game.send(.advanceTime(to: #require(game.state.schedule.nextBoundary)))
        }
        let underway = game.state

        for (name, current, landed) in [("approval", atApproval, 0), ("underway", underway, 3)] {
            let old = try asBeta24(current, catalog: game.catalog)
            try old.checkOrders(catalog: game.catalog)
            let modern = try reconcile(current, catalog: game.catalog, after: 200 * 60)
            let legacy = try reconcile(old, catalog: game.catalog, after: 200 * 60)
            #expect(legacy.state.player == modern.state.player && legacy.state.ledger == modern.state.ledger, "\(name)")
            #expect(legacy.state.orders.entries == modern.state.orders.entries, "\(name)")
            let now = try #require(modern.state.orders.standing)
            let then = try #require(legacy.state.orders.standing)
            #expect(then.arrived == now.arrived && then.net == now.net && then.cashChange == now.cashChange, "\(name)")
            #expect(then.end == now.end && then.waits == now.waits, "\(name)")
            let record = try #require(then.activity, "\(name)")
            #expect(!record.fromApproval && record.earlierLandings == landed && record.earlierWaits == current.orders.standing?.waits, "\(name)")
            #expect(record.landingsComplete == (landed == 0), "\(name)")
            #expect(record.landings.total + record.earlierLandings == then.arrived, "\(name)")
            #expect(record.lastLanding == now.activity?.lastLanding, "\(name)")
            try legacy.state.checkOrders(catalog: game.catalog)
            let again = try reconcile(legacy.state, catalog: game.catalog, after: 0)
            #expect(again.state.orders.standing == then, "\(name)")
        }

        // Ended before the update: nothing to count, and nothing invented.
        try game.send(.cancelOrders)
        let ended = try asBeta24(game.state, catalog: game.catalog)
        try ended.checkOrders(catalog: game.catalog)
        let after = try reconcile(ended, catalog: game.catalog, after: 24 * 3_600)
        #expect(after.state.orders.standing?.activity == nil)
        #expect(after.state.orders.standing?.end == game.state.orders.standing?.end)
    }

    /// A beta 24 line already waiting at the update: the next look records
    /// the miss from the wait's real start, and says an earlier wait exists.
    @Test func aBeta24LineAlreadyWaitingRecordsItsNextLook() throws {
        var game = try ownName()
        try game.send(.schedule(.standing(line(minimumNet: 1_000_000)), ship: game.ship))
        let start = game.now
        var old = try asBeta24(game.state, catalog: game.catalog)
        #expect(old.orders.standing?.waits == 1)
        let reply = engine.transition(for: .advanceTime(to: start.addingDays(PassengerOffer.shiftDays)), from: old, catalog: game.catalog)
        try #require(reply.result.wasAccepted)
        old = reply.state
        try old.checkOrders(catalog: game.catalog)
        let record = try #require(old.orders.standing?.activity)
        #expect(!record.fromApproval && record.earlierWaits == 1 && record.earlierLandings == 0 && record.landingsComplete)
        let miss = try #require(record.lastMiss)
        #expect(miss.since == start && miss.looks == 1 && miss.outcome == .waiting && record.lastMissKnown)
        #expect(!miss.looksComplete && miss.firstLook == start.addingDays(PassengerOffer.shiftDays), "Earlier looks are not counted")
        #expect(old.orders.standing?.waits == 1)
    }

    // MARK: Inconsistent saves

    /// The activity explains and authorizes nothing, so a save whose
    /// activity the engine could not have written is refused whole, like
    /// any other inconsistent summary, including counts at the clamp.
    @Test func activityTheEngineCouldNotHaveWrittenIsRefused() throws {
        var game = try ownName()
        try game.send(.schedule(.standing(line(trips: 3)), ship: game.ship))
        try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
        let underway = game.state
        let catalog = game.catalog
        var idle = try ownName()
        try idle.send(.schedule(.standing(line(minimumNet: 1_000_000)), ship: idle.ship))
        let waiting = idle.state
        for state in [underway, waiting] {
            #expect(try tampered(state, catalog: catalog) { _ in }.orders == state.orders)
        }
        let record = try #require(underway.orders.standing?.activity)
        #expect(record.landings.total == 1 && underway.orders.standing?.arrived == 1)
        let kind = try #require(record.lastLanding?.load.rawValue)

        func landings(_ edit: @escaping (inout JSON) -> Void) -> (inout JSON) throws -> Void {
            { try activity(&$0) { record in
                var counts = try #require(record["landings"] as? JSON)
                edit(&counts)
                record["landings"] = counts
            } }
        }
        func landing(_ edit: @escaping (inout JSON) -> Void) -> (inout JSON) throws -> Void {
            { try activity(&$0) { record in
                var last = try #require(record["lastLanding"] as? JSON)
                edit(&last)
                record["lastLanding"] = last
            } }
        }
        func miss(_ edit: @escaping (inout JSON) -> Void) -> (inout JSON) throws -> Void {
            { try activity(&$0) { record in
                var last = try #require(record["lastMiss"] as? JSON)
                edit(&last)
                record["lastMiss"] = last
            } }
        }
        let refused: [(String, GameState, (inout JSON) throws -> Void)] = [
            ("a landing counted twice", underway, landings { $0[kind] = 2 }),
            ("a negative count", underway, landings { $0[kind] = 2; $0["empty"] = -1 }),
            ("counts that overflow back to the summary", underway, landings { $0["empty"] = Int.max; $0["market"] = Int.max; $0["freight"] = 3 }),
            ("a count at the clamp", underway, landings { $0["passengers"] = Int.max }),
            ("earlier landings beyond the summary", underway, { try activity(&$0) { $0["earlierLandings"] = 2 } }),
            ("earlier landings at approval", underway, { try activity(&$0) {
                $0["earlierLandings"] = 1
                $0["landings"] = ["freight": 0, "passengers": 0, "freightAndPassengers": 0, "market": 0, "empty": 0]
            } }),
            ("negative earlier waits", waiting, { try activity(&$0) { $0["earlierWaits"] = -1 } }),
            ("a last landing without a landing", waiting, { try activity(&$0) { $0["lastLanding"] = underway.orders.standing?.activity?.lastLanding.map(encode) } }),
            ("a landing for a later run", underway, landing { $0["flight"] = 2 }),
            ("an empty landing with passengers", underway, landing { $0["load"] = "empty"; $0["passengers"] = 2 }),
            ("a landing before the line", underway, landing { $0["date"] = ["elapsedSeconds": -1] }),
            ("no looks", waiting, miss { $0["looks"] = 0 }),
            ("looks past any wait", waiting, miss { $0["looks"] = Int.max }),
            ("a look before the wait", waiting, miss { $0["since"] = ["elapsedSeconds": waiting.currentTime.elapsedSeconds + 1] }),
            ("a miss for a later run", waiting, miss { $0["flight"] = 4 }),
            ("a floor that is not the line's", waiting, miss {
                $0["reason"] = ["noDeparture": ["_0": ["belowFloor": ["bestNet": 911, "floor": 5]]]]
            }),
            ("a reason no standing line gives", waiting, miss { $0["reason"] = ["buyExpired": [:] as JSON] }),
            ("still waiting after a departure", underway, { try activity(&$0) { record in
                record["lastMiss"] = waiting.orders.standing?.activity?.lastMiss.map(encode)
            } }),
            ("ended while the line runs", waiting, miss { $0["outcome"] = ["ended": [:] as JSON] }),
            ("departed in the future", waiting, miss { $0["outcome"] = ["departed": ["_0": ["elapsedSeconds": Int64.max]]] }),
            ("a first look after the latest", waiting, miss { $0["firstLook"] = ["elapsedSeconds": waiting.currentTime.elapsedSeconds + 1] }),
            ("more earlier waits than waits", waiting, { try activity(&$0) { $0["earlierWaits"] = 2 } }),
            ("earlier waits at approval", waiting, { try activity(&$0) { $0["earlierWaits"] = 1 } }),
        ]
        for (name, state, edit) in refused {
            let issue = #expect(throws: CommandRejection.self, "\(name)") { try tampered(state, catalog: catalog, edit) }
            #expect(issue?.reason == .invalidState && issue?.message == "The standing order summary is inconsistent.", "\(name)")
        }

        // A newer build's kind of landing or miss reads as unknown, not a
        // refused save; its counts still have to add up.
        let newer = try tampered(waiting, catalog: catalog, miss { $0["reason"] = ["emptyBudgetSpent": ["_0": 3]] })
        #expect(newer.orders.standing?.activity?.lastMiss == nil && newer.orders.standing?.activity?.lastMissKnown == false)
        // Still unknown after another save, until the line misses again.
        let resaved = try tampered(newer, catalog: catalog) { _ in }
        #expect(resaved.orders.standing?.activity?.lastMissKnown == false)
        let unknown = try tampered(underway, catalog: catalog, landing { $0["load"] = "teleported" })
        #expect(unknown.orders.standing?.activity?.lastLanding == nil && unknown.orders.standing?.activity?.landings.total == 1)
    }
}

private func encode<Value: Encodable>(_ value: Value) -> Any {
    (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(value))) ?? NSNull()
}
