import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let water = CommodityID(rawValue: "commodity.water")
private let ore = CommodityID(rawValue: "commodity.ore")
private let machine = CommodityID(rawValue: "commodity.machinery")

/// `OrderRun` exactly as beta 23 declared it, with the coder Swift
/// synthesized for it: what a beta 23 build reads and writes.
private struct Beta23OrderRun: Codable, Equatable {
    let ship: ShipID
    let issued: GameTime
    let instruction: TradeInstruction
    var index = 0
    var journey: JourneyID?
    var waitingSince: GameTime?
    var retryDeparture: GameTime?
    var usedAlternate: Bool?
    var retrySale: GameTime?
    var closedAtIssue: [ConsignmentID]?
    var followsPlan: Bool?
    var heldAfterLanding: JourneyID?
    var stopReason: String?
    var stoppedAt: GameTime?
}

private typealias JSON = [String: Any]

private struct LifecycleClock: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

private let lifecycleEngine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())

/// A save as JSON, edited at `state.savedOrders`.
private struct SavedCareer {
    var root: JSON
    let catalog: GameCatalog

    init(_ game: OrderTestRun) throws {
        let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
        root = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)) as? JSON)
        catalog = game.catalog
    }

    var orders: JSON {
        get { ((root["state"] as? JSON)?["savedOrders"] as? JSON) ?? [:] }
        set {
            var state = root["state"] as? JSON ?? [:]
            state["savedOrders"] = newValue
            root["state"] = state
        }
    }

    subscript(run key: String) -> JSON? {
        get { orders[key] as? JSON }
        set { orders[key] = newValue }
    }

    func decoded() throws -> SaveEnvelope {
        try JSONDecoder().decode(SaveEnvelope.self, from: JSONSerialization.data(withJSONObject: root))
    }

    func restored() throws -> GameState { try decoded().state.restored(in: catalog) }

    /// The run under `key`, read by a beta 23 build.
    func beta23(_ key: String) throws -> Beta23OrderRun {
        let run = try #require(self[run: key])
        return try JSONDecoder().decode(Beta23OrderRun.self, from: JSONSerialization.data(withJSONObject: run))
    }

    /// The same save with `run` under `key` as a beta 23 build writes it.
    func writing(_ run: Beta23OrderRun, as key: String) throws -> SavedCareer {
        var copy = self
        copy[run: key] = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(run)) as? JSON)
        return copy
    }
}

private extension OrderTestRun {
    /// Docked at Mars with an empty hold, as standing orders require.
    static func clearedAtMars() throws -> OrderTestRun {
        var game = try OrderTestRun()
        try game.send(.schedule(.route([game.first()]), ship: game.ship))
        try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
        try game.send(.setPaused(false))
        #expect(game.state.player.boardedShip?.lots.isEmpty == true)
        return game
    }

    var line: StandingOrders {
        StandingOrders(home: state.player.currentStation!, trips: 30, maximumSpend: 6_000, cashReserve: 200,
                       fuelReserve: 2, minimumNet: 20, waitDays: 30, service: true)
    }

    var phase: OrderPhase? { state.orders.active?.phase }

    /// Read and written by a beta 23 build, this checkpoint restores to
    /// itself, field for field. Returns what that build read.
    @discardableResult
    func crossesBeta23(_ key: String = "active", location: SourceLocation = #_sourceLocation) throws -> Beta23OrderRun {
        let save = try SavedCareer(self)
        let old = try save.beta23(key)
        let current = try #require(key == "active" ? state.orders.active : state.orders.revision)
        #expect(old.index == current.index && old.followsPlan == current.followsPlan
                    && old.closedAtIssue == current.closedAtIssue, sourceLocation: location)
        let fields = current.phase.savedFields
        #expect(old.journey == fields.journey && old.waitingSince == fields.waitingSince
                    && old.retryDeparture == fields.retryDeparture && old.usedAlternate == fields.usedAlternate
                    && old.retrySale == fields.retrySale && old.heldAfterLanding == fields.heldAfterLanding
                    && old.stopReason == fields.stopReason && old.stoppedAt == fields.stoppedAt, sourceLocation: location)
        // Field for field, the same JSON object a beta 23 build writes back.
        let written = try #require(save[run: key]) as NSDictionary
        let rewritten = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? JSON) as NSDictionary
        #expect(written == rewritten, sourceLocation: location)
        #expect(try save.writing(old, as: key).restored() == state.restored(in: catalog), sourceLocation: location)
        return old
    }
}

struct OrderLifecycleTests {
    // MARK: Saved fields

    /// Every phase an instruction reaches saves one combination of the
    /// beta 23 fields, and that combination reads back as the same phase.
    /// (A held route saved with no reason looks like one that is ready or
    /// holding its departure; only its place in the save tells them apart.
    /// See `aHeldRouteSavedWithoutItsReasonIsStillHeld` and
    /// `olderAndCorruptHeldRunsAreReadOrRefused`.)
    @Test func everyReachablePhaseSavesOneBeta23CombinationAndReadsItBack() throws {
        let game = try OrderTestRun()
        var leg = try game.first()
        leg.response = .flexible(days: 3)
        let route = TradeInstruction.route([leg])
        let standing = TradeInstruction.standing(game.line)
        let purchase = game.buy(unit: 10, spend: 100)
        let t = game.now, j = JourneyID(rawValue: "journey.lifecycle")
        let review = OrderReview(reason: "Held", stoppedAt: t)
        let reachable: [(TradeInstruction, [OrderPhase])] = [
            (route, [.ready, .holdingDeparture(next: t), .flying(j, departure: .scheduled),
                     .flying(j, departure: .retried(t)), .flying(j, departure: .alternate),
                     .holdingSale(next: t, retried: nil), .holdingSale(next: t, retried: t.addingDays(1)),
                     .review(review), .review(OrderReview(reason: "Held", stoppedAt: t, retried: t)),
                     .review(OrderReview(reason: "Sale short", stoppedAt: t, afterLanding: j))]),
            (standing, [.ready, .seekingLoad(since: t, next: t.addingDays(6)), .flying(j, departure: .scheduled)]),
            (purchase, [.ready, .review(review)]),
        ]
        for (instruction, phases) in reachable {
            for phase in phases {
                #expect(OrderPhase(saved: phase.savedFields, for: instruction) == phase, "\(phase)")
            }
            #expect(Set(phases.map { "\($0.savedFields)" }).count == phases.count, "One combination per phase")
        }
    }

    /// Field combinations no transition writes are refused, never repaired.
    @Test func impossibleFieldCombinationsAreRefusedForEachInstruction() throws {
        let game = try OrderTestRun()
        let route = TradeInstruction.route([try game.first()])
        let standing = TradeInstruction.standing(game.line)
        let purchase = game.buy(unit: 10, spend: 100)
        let t = game.now, j = JourneyID(rawValue: "journey.lifecycle")
        typealias F = SavedOrderFields
        let refused: [(TradeInstruction, F, String)] = [
            (route, F(journey: j, retrySale: t), "in flight and waiting for a buyer"),
            (route, F(usedAlternate: false), "an alternate flag that says no"),
            (route, F(usedAlternate: true), "a diversion with no flight"),
            (route, F(journey: j, retryDeparture: t, usedAlternate: true), "a diversion on a retried departure"),
            (route, F(waitingSince: t, retryDeparture: t), "a standing wait on a route"),
            (route, F(journey: j, waitingSince: t), "a standing wait in flight"),
            (route, F(usedAlternate: true, retrySale: t), "a diverted leg waiting for a buyer"),
            (route, F(journey: j, stopReason: "Held"), "held in flight"),
            (route, F(retrySale: t, stoppedAt: t), "held while its sale is pending"),
            (route, F(retryDeparture: t, heldAfterLanding: j), "held after landing on a retried departure"),
            (standing, F(retryDeparture: t), "a standing retry with no wait"),
            (standing, F(waitingSince: t), "a standing wait with no retry"),
            (standing, F(journey: j, retryDeparture: t), "a standing flight on a retry"),
            (standing, F(retrySale: t), "standing orders waiting for a buyer"),
            (standing, F(stopReason: "Held"), "standing orders held for review"),
            (standing, F(journey: j, usedAlternate: true), "a standing diversion"),
            (purchase, F(journey: j), "a limit buy in flight"),
            (purchase, F(retryDeparture: t), "a limit buy waiting to depart"),
            (purchase, F(heldAfterLanding: j, stopReason: "Held"), "a limit buy held after landing"),
        ]
        for (instruction, fields, name) in refused {
            #expect(OrderPhase(saved: fields, for: instruction) == nil, "\(name)")
        }
    }

    // MARK: Transitions

    /// The transitions accept only their own source phases and instruction,
    /// and a refused one leaves the orders exactly as they were.
    @Test func transitionsAcceptOnlyTheirOwnSourcePhase() throws {
        var game = try OrderTestRun()
        var leg = try game.first()
        leg.response = .flexible(days: 3)
        let t = game.now, j = JourneyID(rawValue: "journey.lifecycle")
        var run = OrderRun(ship: game.ship, issued: t, instruction: .route([leg, leg]))
        #expect(throws: CommandRejection.self) { try run.holdSale(until: t) }
        #expect(throws: CommandRejection.self) { try run.advance() }
        #expect(throws: CommandRejection.self) { try run.seekLoad(since: t, next: t) }
        #expect(throws: CommandRejection.self) { try run.depart(on: j, alternate: true) }
        #expect(run.phase == .ready && run.index == 0, "Refused transitions change nothing")
        try run.holdDeparture(until: t.addingDays(1))
        try run.holdDeparture(until: t.addingDays(2))
        #expect(run.phase == .holdingDeparture(next: t.addingDays(2)) && run.retryDeparture == t.addingDays(2))
        let held = try #require(run.heldForReview("Held", at: t))
        #expect(held.review == OrderReview(reason: "Held", stoppedAt: t, retried: t.addingDays(2)))
        #expect(held.leg?.departure == t.addingDays(2), "A held route remembers the retry it waited on")
        #expect(held.heldForReview("Again", at: t) == nil, "A held route is never held twice")
        var stale = held
        #expect(throws: CommandRejection.self) { try stale.depart(on: j) }
        #expect(stale == held, "A held route has no authority to fly")
        try run.depart(on: j)
        #expect(run.phase == .flying(j, departure: .retried(t.addingDays(2))) && run.nextCheck == nil)
        #expect(run.heldForReview("In flight", at: t) == nil, "A leg in flight has already spent")
        #expect(throws: CommandRejection.self) { try run.holdDeparture(until: t) }
        try run.holdSale(until: t.addingDays(3))
        #expect(run.phase == .holdingSale(next: t.addingDays(3), retried: t.addingDays(2)))
        #expect(run.nextCheck == t.addingDays(3) && run.leg?.departure == t.addingDays(2))
        #expect(run.heldForReview("Sale", at: t) == nil)
        try run.advance()
        #expect(run.phase == .ready && run.index == 1 && run.retryDeparture == nil && run.retrySale == nil)
        let later = try #require(run.heldForReview("Later legs", at: t, afterLanding: j))
        #expect(later.heldAfterLanding == j && later.index == 1)

        // Only an adaptive leg diverts, and only from its own departure.
        var plain = OrderRun(ship: game.ship, issued: t, instruction: .route([try game.first()]))
        #expect(throws: CommandRejection.self) { try plain.depart(on: j, alternate: true) }
        #expect(throws: CommandRejection.self) { try plain.holdDeparture(until: t) }
        try plain.depart(on: j)
        #expect(throws: CommandRejection.self) { try plain.holdSale(until: t) }

        // Standing orders look for loads and fly; they are never held.
        var standing = OrderRun(ship: game.ship, issued: t, instruction: .standing(game.line))
        #expect(throws: CommandRejection.self) { try standing.holdDeparture(until: t) }
        try standing.seekLoad(since: t, next: t.addingDays(6))
        #expect(throws: CommandRejection.self) { try standing.seekLoad(since: t.addingDays(1), next: t.addingDays(7)) }
        try standing.seekLoad(since: t, next: t.addingDays(12))
        #expect(standing.waitingSince == t && standing.retryDeparture == t.addingDays(12))
        #expect(standing.heldForReview("Held", at: t) == nil)
        try standing.depart(on: j)
        #expect(standing.phase == .flying(j, departure: .scheduled) && standing.retryDeparture == nil)
        try standing.advance()
        #expect(standing.phase == .ready && standing.index == 1)

        // A limit buy only waits on its market or is held.
        var buy = OrderRun(ship: game.ship, issued: t, instruction: game.buy(unit: 10, spend: 100))
        #expect(throws: CommandRejection.self) { try buy.depart(on: j) }
        #expect(throws: CommandRejection.self) { try buy.advance() }
        #expect(buy.heldForReview("Expired", at: t)?.isHeldForReview == true)

        // The running orders move only by a transition that succeeds.
        try game.send(.setPaused(true))
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let before = game.state.orders
        #expect(throws: CommandRejection.self) { try game.state.orders.transitionActive { try $0.advance() } }
        #expect(game.state.orders == before)
    }

    // MARK: Play, saves and beta 23

    /// A held departure, its retried flight and the landing it settles,
    /// each saved, read and written back by a beta 23 build. Cancelling
    /// the wait spends nothing and holds nothing.
    @Test func aHeldDepartureCrossesBeta23SavesAndCancelsCleanly() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 3)
        leg.response = .flexible(days: 5)
        leg.maximumSpend = 600
        leg.purchases[0].unitCeiling = 20
        try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(game.phase == .ready)
        try game.crossesBeta23()
        let wallet = game.state.player
        let prices = game.catalog
        game.catalog.stations[ceres]?.marketRules[water]?.basePrice = 50
        try game.send(.advanceTime(to: leg.departure.addingDays(2)))
        let retry = leg.departure.addingDays(3)
        #expect(game.phase == .holdingDeparture(next: retry) && game.state.player == wallet)
        game.catalog = prices
        let old = try game.crossesBeta23()
        #expect(old.retryDeparture == retry && old.journey == nil)

        var cancelled = game
        try cancelled.send(.cancelOrders)
        #expect(cancelled.state.orders.active == nil && cancelled.state.orders.revision == nil)
        #expect(cancelled.state.player == wallet && cancelled.state.orders.latest?.kind == .cancelled)

        try game.coldLoad()
        #expect(game.phase == .holdingDeparture(next: retry))
        try game.send(.advanceTime(to: retry))
        let flight = try #require(game.state.activeJourney)
        #expect(game.phase == .flying(flight.id, departure: .retried(retry)) && flight.departedAt == retry)
        let flying = try game.crossesBeta23()
        #expect(flying.journey == flight.id && flying.retryDeparture == retry)
        // Offline to the landing, then again: one receipt, one payment.
        let voyages = game.state.ledger.voyages.count
        try game.coldLoad(seconds: 3_600)
        #expect(game.state.ledger.voyages.count == voyages + 1 && game.state.orders.active == nil)
        let landed = game.state
        try game.coldLoad(seconds: 3_600)
        #expect(game.state.ledger.voyages == landed.ledger.voyages && game.state.player.credits == landed.player.credits)
    }

    /// A landing that waits for a buyer settles its signed job once: from a
    /// save a beta 23 build wrote, day by day and offline past the cutoff.
    @Test func aSaleWaitSettlesOnceAcrossBeta23Saves() throws {
        var game = try OrderTestRun(sellSpare: false)
        var leg = try game.first()
        leg.spareCargo = nil
        leg.minimumSpotProceeds = 0
        let quote = try game.projected(leg)
        leg.spareCargo = .selling(quote.receipt.manifest.plannedSale)
        leg.minimumSpotProceeds = quote.spotProceeds
        leg.response = .flexible(days: 5)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(game.phase == .flying(flight.id, departure: .scheduled))
        try game.crossesBeta23()
        game.catalog.stations[mars]?.marketRules[machine]?.basePrice = 1
        try game.send(.advanceTime(to: flight.arrivesAt))
        let next = flight.arrivesAt.addingDays(1)
        #expect(game.phase == .holdingSale(next: next, retried: nil))
        let old = try game.crossesBeta23()
        #expect(old.retrySale == next && old.journey == nil && old.retryDeparture == nil)
        let jobs = game.state.ledger.completedJobs, credits = game.state.player.credits
        // Resume from what the beta 23 build wrote. Each daily retry fails;
        // the cutoff keeps the hold, pays nothing again and holds nothing.
        let written = try SavedCareer(game).writing(old, as: "active")
        var stepped = game
        stepped.state = try written.restored()
        #expect(try stepped.state == game.state.restored(in: game.catalog))
        for day in 1...9 {
            try stepped.send(.advanceTime(to: flight.arrivesAt.addingDays(day)))
            if stepped.state.orders.active == nil { break }
            #expect(stepped.phase == .holdingSale(next: min(flight.arrivesAt.addingDays(day + 1), flight.arrivesAt.addingDays(5)),
                                                  retried: nil), "Day \(day) retried and failed")
            #expect(stepped.state.ledger.completedJobs == jobs && stepped.state.player.credits == credits)
        }
        #expect(stepped.state.orders.latest?.kind == .stopped && stepped.state.orders.latest?.date == flight.arrivesAt.addingDays(5),
                "The wait ends at its five-day cutoff")
        // Offline straight from the beta 23 bytes: twelve seconds away, a
        // game day a second while the orders run, then berth time.
        let offline = try OfflineReconciler(clock: LifecycleClock(seconds: 12))
            .reconcile(written.decoded(), catalog: game.catalog, commandHandler: lifecycleEngine).state
        for end in [stepped.state, offline] {
            #expect(end.ledger.completedJobs == jobs && end.player.credits == credits)
            #expect(end.ledger.voyages == game.state.ledger.voyages, "The landing is never settled again")
            #expect(end.orders.active == nil && end.orders.revision == nil)
            #expect(end.player.boardedShip?.cargo[machine] == 1)
        }
        #expect(stepped.state.orders.latest == offline.orders.latest)
    }

    /// The approved alternate flies on its own flag through a beta 23 save.
    @Test func anApprovedDiversionCrossesBeta23Saves() throws {
        var game = try OrderTestRun()
        try game.send(.sell(commodity: water, quantity: 2, station: ceres, ship: game.ship))
        var leg = try game.first(wait: 2)
        leg.maximumSpend = 800
        leg.purchases[0].unitCeiling = 1
        leg.response = .adaptive(AlternateLoad(destination: mars, purchase: .init(item: ore, quantity: 20, unitCeiling: 50),
                                               minimumProceeds: 50, minimumNet: 50))
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure))
        let flight = try #require(game.state.activeJourney)
        #expect(game.phase == .flying(flight.id, departure: .alternate))
        #expect(game.state.orders.active?.leg == leg.alternative)
        let old = try game.crossesBeta23()
        #expect(old.usedAlternate == true && old.retryDeparture == nil)
    }

    /// Standing orders waiting for work and flying a run, saved and read
    /// by a beta 23 build; the wait resumes on the same first miss.
    @Test func standingWaitsAndRunsCrossBeta23Saves() throws {
        var game = try OrderTestRun.clearedAtMars()
        var line = game.line
        line.minimumNet = 1_000_000
        line.waitDays = 13
        let start = game.now
        var waiting = game
        try waiting.send(.schedule(.standing(line), ship: waiting.ship))
        #expect(waiting.phase == .seekingLoad(since: start, next: start.addingDays(6)))
        let old = try waiting.crossesBeta23()
        #expect(old.waitingSince == start && old.retryDeparture == start.addingDays(6))
        try waiting.send(.advanceTime(to: start.addingDays(6)))
        #expect(waiting.phase == .seekingLoad(since: start, next: start.addingDays(12)))
        #expect(waiting.state.orders.standing?.waits == 1, "The same wait, not a new one")

        var spot = game.line
        spot.work = .market
        try game.send(.schedule(.standing(spot), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(game.phase == .flying(flight.id, departure: .scheduled))
        try game.crossesBeta23()
    }

    /// Held routes and buys: saved and read by beta 23, held after a
    /// landing whose sale fell short, and spending nothing while held.
    @Test func heldOrdersCrossBeta23SavesWithoutAuthority() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 2)
        leg.purchases[0].unitCeiling = 1
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure))
        let revision = try #require(game.state.orders.revision)
        #expect(game.state.orders.active == nil && revision.isHeldForReview)
        #expect(revision.stopReason == game.state.orders.latest?.message && revision.stoppedAt == leg.departure)
        let old = try game.crossesBeta23("revision")
        #expect(old.stopReason == revision.stopReason && old.journey == nil)
        let wallet = game.state.player
        try game.send(.advanceTime(to: game.now.addingDays(3)))
        #expect(game.state.player == wallet && game.state.orders.revision == revision)

        // A limit buy that expires is held the same way.
        var buy = try OrderTestRun()
        try buy.send(.schedule(buy.buy(unit: 1, spend: 10, days: 1), ship: buy.ship))
        #expect(buy.phase == .ready)
        try buy.crossesBeta23()
        try buy.send(.setPaused(false))
        try buy.send(.advanceTime(to: buy.now.addingDays(1)))
        #expect(buy.state.orders.revision?.isHeldForReview == true && buy.state.orders.active == nil)
        try buy.crossesBeta23("revision")

        // The first leg lands and pays, its sale falls short: the later leg
        // is held at this berth, naming that landing.
        var landed = try OrderTestRun(sellSpare: false)
        var first = try landed.first()
        first.spareCargo = nil
        first.minimumSpotProceeds = 0
        let quote = try landed.projected(first)
        first.spareCargo = .selling(quote.receipt.manifest.plannedSale)
        first.minimumSpotProceeds = quote.spotProceeds
        let arrival = quote.flight.arrivesAt
        let back = ScheduledLeg(origin: mars, destination: ceres, burn: .economy, departure: arrival.addingDays(1),
                                latestDeparture: arrival.addingDays(1), maximumSpend: 1_500)
        try landed.send(.schedule(.route([first, back]), ship: landed.ship))
        let flight = try #require(landed.state.activeJourney)
        landed.catalog.stations[mars]?.marketRules[machine]?.basePrice = 1
        try landed.send(.advanceTime(to: arrival))
        let held = try #require(landed.state.orders.revision)
        #expect(held.index == 1 && held.heldAfterLanding == flight.id && held.retryDeparture == nil)
        #expect(landed.state.ledger.completedJobs == 1)
        let beta23 = try landed.crossesBeta23("revision")
        #expect(beta23.heldAfterLanding == flight.id && beta23.index == 1)
    }

    // MARK: Corrupt and older saves

    /// A beta 22 or early beta 23 save held a stopped route with no reason:
    /// it still reads as held, explained by the order log.
    @Test func aHeldRouteSavedWithoutItsReasonIsStillHeld() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 2)
        leg.purchases[0].unitCeiling = 1
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure))
        var save = try SavedCareer(game)
        var old = try save.beta23("revision")
        old.stopReason = nil
        old.stoppedAt = nil
        save = try save.writing(old, as: "revision")
        let restored = try save.restored()
        let held = try #require(restored.orders.revision)
        #expect(held.isHeldForReview && held.stopReason == nil && held.leg == leg)
        let review = try #require(restored.stoppedPlan(catalog: game.catalog))
        #expect(review.reason == game.state.orders.latest?.message && review.stoppedAt == leg.departure)
    }

    /// A route whose departure retries ran out, and an expired buy, saved
    /// by a beta 23 build with or without their reasons, are still held;
    /// held runs that claim a pending sale or an overlong reason are not.
    @Test func olderAndCorruptHeldRunsAreReadOrRefused() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 1)
        leg.purchases[0].unitCeiling = 1
        leg.response = .flexible(days: 4)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure.addingDays(5)))
        let held = try #require(game.state.orders.revision)
        let retried = leg.departure.addingDays(4)
        #expect(held.review == OrderReview(reason: game.state.orders.latest?.message, stoppedAt: retried, retried: retried))
        let old = try game.crossesBeta23("revision")
        #expect(old.retryDeparture == retried && old.stopReason != nil)
        let save = try SavedCareer(game)

        // Saved before reasons were kept: still held, on the same retry.
        var bare = old
        bare.stopReason = nil
        bare.stoppedAt = nil
        let legacy = try save.writing(bare, as: "revision").restored()
        #expect(legacy.orders.revision?.review == OrderReview(reason: nil, stoppedAt: nil, retried: retried))
        #expect(legacy.orders.revision?.leg?.departure == retried && legacy.orders.active == nil)

        // A held route cannot also be waiting for a buyer, with or without
        // its reason.
        var selling = bare
        selling.retryDeparture = nil
        selling.retrySale = retried
        #expect(throws: DecodingError.self) { _ = try save.writing(selling, as: "revision").decoded() }
        var claimed = old
        claimed.retrySale = retried
        #expect(throws: DecodingError.self) { _ = try save.writing(claimed, as: "revision").decoded() }
        // Nor carry a reason longer than any stop writes.
        var longest = old
        longest.stopReason = String(repeating: "x", count: 2_000)
        #expect(try save.writing(longest, as: "revision").restored().orders.revision?.stopReason?.count == 2_000)
        longest.stopReason? += "x"
        #expect(throws: CommandRejection.self) { _ = try save.writing(longest, as: "revision").restored() }

        // An expired limit buy saved without its reason is still held.
        var buy = try OrderTestRun()
        try buy.send(.schedule(buy.buy(unit: 1, spend: 10, days: 1), ship: buy.ship))
        try buy.send(.advanceTime(to: buy.now.addingDays(1)))
        try buy.crossesBeta23("revision")
        let buySave = try SavedCareer(buy)
        var plain = try buySave.beta23("revision")
        plain.stopReason = nil
        plain.stoppedAt = nil
        let restored = try buySave.writing(plain, as: "revision").restored()
        #expect(restored.orders.revision?.isHeldForReview == true && restored.orders.revision?.stopReason == nil)
        // A buy pauses where it stops; the older save keeps that decision.
        #expect(restored.isPaused && restored.orders.active == nil)
    }

    /// Saves whose orders say two things at once are refused whole, and
    /// the untouched save still loads.
    @Test func contradictorySavedOrdersAreRefusedRatherThanRepaired() throws {
        var game = try OrderTestRun(sellSpare: false)
        var leg = try game.first()
        leg.response = .flexible(days: 5)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        let save = try SavedCareer(game)
        #expect(try save.restored() == game.state.restored(in: game.catalog))
        let stamp = try JSONSerialization.jsonObject(with: JSONEncoder().encode(game.now.addingDays(1)),
                                                     options: .fragmentsAllowed)
        let edits: [(String, (inout JSON) -> Void)] = [
            ("in flight and waiting for a buyer", { $0["retrySale"] = stamp }),
            ("diverted without an alternate", { $0["usedAlternate"] = false }),
            ("waiting for a standing load", { $0["waitingSince"] = stamp }),
            ("held for review while running", { $0["stopReason"] = "Stopped" }),
            ("held after a landing while running", { $0["heldAfterLanding"] = flight.id.rawValue }),
            ("an explicit no to the plan", { $0["followsPlan"] = false }),
        ]
        for (name, edit) in edits {
            var broken = save
            var run = try #require(broken[run: "active"])
            edit(&run)
            broken[run: "active"] = run
            #expect(throws: (any Error).self, "\(name)") { _ = try broken.decoded() }
        }
        // A running leg cannot be passed off as a held one.
        var moved = save
        moved[run: "revision"] = moved[run: "active"]
        moved.orders["active"] = nil
        #expect(throws: (any Error).self) { _ = try moved.decoded() }
        // Nor can a held route be passed off as running.
        var held = try OrderTestRun()
        var stopped = try held.first(wait: 2)
        stopped.purchases[0].unitCeiling = 1
        try held.send(.schedule(.route([stopped]), ship: held.ship))
        try held.send(.advanceTime(to: stopped.departure))
        var revived = try SavedCareer(held)
        revived[run: "active"] = revived[run: "revision"]
        revived.orders["revision"] = nil
        #expect(throws: (any Error).self) { _ = try revived.decoded() }
    }

    // MARK: Engine boundary

    /// A held or mismatched run handed to the engine never buys, flies or
    /// writes the order log, even when its terms could be met right now.
    @Test func heldOrMismatchedOrdersNeverActWhenHandedToTheEngine() throws {
        var buy = try OrderTestRun()
        try buy.send(.schedule(buy.buy(unit: 1, spend: 10, days: 1), ship: buy.ship))
        try buy.send(.advanceTime(to: buy.now.addingDays(1)))
        let held = try #require(buy.state.orders.revision)
        #expect(held.isHeldForReview)
        // The market now meets the buy; only its held phase stands in the way.
        buy.catalog.stations[ceres]?.marketRules[water]?.basePrice = 1
        var forced = buy.state
        forced.orders.active = held
        forced.orders.revision = nil
        forced.orders.paused = false
        var attempt = forced
        #expect(throws: CommandRejection.self) {
            try lifecycleEngine.processOrder(held, after: nil, in: &attempt, catalog: buy.catalog)
        }
        #expect(attempt == forced, "Nothing bought, flown or logged")
        var advanced = forced
        #expect(throws: CommandRejection.self) {
            _ = try lifecycleEngine.advanceSimulation(to: forced.currentTime.addingDays(1), in: &advanced, catalog: buy.catalog)
        }
        #expect(advanced == forced)
        // Control: the same buy, running, fills on that market at once.
        var fresh = buy
        fresh.state.orders.revision = nil
        try fresh.send(.schedule(fresh.buy(unit: 1, spend: 10, days: 1), ship: fresh.ship))
        try fresh.send(.setPaused(false))
        #expect(fresh.state.orders.latest?.kind == .filled && fresh.state.player.credits < buy.state.player.credits)

        // A running order only acts as itself: another run is refused.
        var game = try OrderTestRun()
        let leg = try game.first(wait: 1)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let other = OrderRun(ship: game.ship, issued: game.now, instruction: .route([leg]), followsPlan: true)
        var due = game.state
        due.currentTime = leg.departure
        var mismatch = due
        #expect(throws: CommandRejection.self) {
            try lifecycleEngine.processOrder(other, after: nil, in: &mismatch, catalog: game.catalog)
        }
        #expect(mismatch == due)
    }

    /// A refused lifecycle transition after a successful dispatch fails the
    /// command; it is never mistaken for a refused quote that stops the
    /// route and writes the log. Here a saved adaptive leg claims a flexible
    /// retry, so its approved alternate can fly but cannot depart from there.
    @Test func aRefusedTransitionAfterDispatchFailsInsteadOfStopping() throws {
        var game = try OrderTestRun()
        try game.send(.sell(commodity: water, quantity: 2, station: ceres, ship: game.ship))
        var leg = try game.first(wait: 2)
        leg.maximumSpend = 800
        leg.purchases[0].unitCeiling = 1
        leg.response = .adaptive(AlternateLoad(destination: mars, purchase: .init(item: ore, quantity: 20, unitCeiling: 50),
                                               minimumProceeds: 50, minimumNet: 50))
        try game.send(.setPaused(true))
        try game.send(.schedule(.route([leg]), ship: game.ship))
        // The same order, saved as if waiting on a retry at its departure.
        var save = try SavedCareer(game)
        var run = try save.beta23("active")
        run.retryDeparture = leg.departure.addingDays(1)
        save = try save.writing(run, as: "active")
        var state = try save.decoded().state
        let mismatched = try #require(state.orders.active)
        #expect(mismatched.phase == .holdingDeparture(next: leg.departure.addingDays(1)))
        #expect(throws: CommandRejection.self) { try state.checkOrders(catalog: game.catalog) }
        state.orders.paused = false
        state.currentTime = leg.departure.addingDays(1)
        let due = state
        var attempt = due
        let refusal = #expect(throws: CommandRejection.self) {
            try lifecycleEngine.processOrder(mismatched, after: nil, in: &attempt, catalog: game.catalog)
        }
        #expect(refusal?.message == "These orders cannot depart from where they stand.", "Refused at the launch transition")
        #expect(attempt == due, "No departure, stop, revision or log entry")
        #expect(attempt.orders.latest == game.state.orders.latest)
    }

    /// Ordinary refusals keep their beta 23 outcomes: a conservative leg
    /// stops and is held with no charge, a flexible one waits, an adaptive
    /// one flies its alternate, and standing orders look again later.
    @Test func ordinaryRefusalsStillStopWaitOrDivert() throws {
        func scheduled(_ response: RouteResponse?) throws -> OrderTestRun {
            var game = try OrderTestRun()
            try game.send(.sell(commodity: water, quantity: 2, station: ceres, ship: game.ship))
            var leg = try game.first(wait: 2)
            leg.maximumSpend = 800
            leg.purchases[0].unitCeiling = 1
            leg.response = response
            try game.send(.schedule(.route([leg]), ship: game.ship))
            try game.send(.advanceTime(to: leg.departure))
            return game
        }
        let stopped = try scheduled(nil)
        #expect(stopped.state.orders.entries.map(\.kind) == [.stopped, .approved])
        #expect(stopped.state.orders.latest?.message.contains("before departure") == true
                    && stopped.state.orders.latest?.message.hasSuffix("No departure charge.") == true)
        #expect(stopped.state.orders.revision?.isHeldForReview == true && stopped.state.activeJourney == nil)

        let waiting = try scheduled(.flexible(days: 3))
        #expect(waiting.state.orders.entries.map(\.kind) == [.waiting, .approved])
        if case .holdingDeparture = waiting.phase {} else { Issue.record("Expected a held departure, got \(String(describing: waiting.phase))") }

        let diverted = try scheduled(.adaptive(AlternateLoad(destination: mars, purchase: .init(item: ore, quantity: 20, unitCeiling: 50),
                                                             minimumProceeds: 50, minimumNet: 50)))
        #expect(diverted.state.orders.entries.map(\.kind) == [.departed, .approved])
        #expect(diverted.state.orders.latest?.usedAlternate == true && diverted.state.orders.active?.usedAlternate == true)

        var line = try OrderTestRun.clearedAtMars()
        var standing = line.line
        standing.minimumNet = 1_000_000
        try line.send(.schedule(.standing(standing), ship: line.ship))
        #expect(line.state.orders.entries.prefix(2).map(\.kind) == [.waiting, .approved])
        if case .seekingLoad = line.phase {} else { Issue.record("Expected a standing wait") }
    }
}
