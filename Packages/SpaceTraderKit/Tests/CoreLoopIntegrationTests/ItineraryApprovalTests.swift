import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let water = CommodityID(rawValue: "commodity.water")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let coolant = FreightLaneID(rawValue: "quiet.coolant")

/// Seed 31, the young captain's Pipit at Ceres on day 12: the ROADMAP gate.
private extension OrderTestRun {
    static func gate() throws -> OrderTestRun {
        let game = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
        #expect(game.now == .zero.addingDays(12) && game.state.player.currentStation == ceres)
        return game
    }

    var boarded: ShipState { state.player.ownedShips[ship]! }

    func coolantJob() throws -> FreightOffer {
        try #require(state.board.offers.first { $0.lane.id == coolant && $0.commission == nil && $0.eventID == nil })
    }

    func quote(_ plan: VoyageItinerary) -> ItineraryQuote { state.itineraryQuote(plan, catalog: catalog, planner: planner) }

    /// Ceres → Mars with a public party and the signed Vesta water, then Vesta.
    func gatePlan() throws -> VoyageItinerary {
        var plan = VoyageItinerary(origin: ceres)
        try plan.append(mars)
        try plan.append(vesta)
        let party = try #require(PassengerDesk(state: state, catalog: catalog, planner: planner)
            .departures.first { $0.offer.id == mars }?.now?.cabin)
        let ask = try #require(state.pricing(at: ceres, for: water, catalog: catalog).ask)
        let job = try coolantJob()
        try plan.update(at: 0) {
            $0.cabin = party
            $0.through = [job]
            $0.purchases = [PurchaseLimit(item: water, quantity: 4, unitCeiling: ask * 2)]
            $0.maximumSpend = 1_000
        }
        try plan.update(at: 1) { $0.maximumSpend = 1_000 }
        return plan
    }

    mutating func land() throws {
        let flight = try #require(state.activeJourney)
        try send(.advanceTime(to: flight.arrivesAt))
    }

    func reloaded() throws -> GameState {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        return try copy.state.restored(in: catalog)
    }
}

@Suite struct ItineraryApprovalTests {
    @Test func approvingOnlyToMarsSignsTheVestaJobAgainstTheReviewedContinuation() throws {
        var game = try OrderTestRun.gate()
        let plan = try game.gatePlan()
        let quote = game.quote(plan)
        #expect(quote.issue == nil && quote.authorizationIssue(forFirst: 1) == nil)
        let job = try game.coolantJob(), id = Consignment.id(for: job)
        // An unreviewed orphan, the first leg alone, is still refused.
        let before = game.state
        game.reject(.schedule(.route([quote.legs[0]]), ship: game.ship))
        #expect(game.state == before)
        game.state.orders.paused = true
        try game.send(.scheduleItinerary(plan, legs: 1, ship: game.ship))
        guard case .route(let legs)? = game.state.orders.active?.instruction else { Issue.record("No route"); return }
        #expect(legs == [quote.legs[0]] && game.state.orders.active?.followsPlan == true)
        #expect(game.state.voyagePlan(for: game.ship)?.itinerary == plan)
        // Cancelled before launch: nothing signed, nothing bought, the plan kept.
        var cancelled = game
        try cancelled.send(.cancelOrders)
        #expect(cancelled.boarded.consignments.isEmpty && cancelled.boarded == before.player.ownedShips[game.ship])
        #expect(try cancelled.reloaded().voyagePlan(for: game.ship)?.itinerary == plan)
        // The continuation is signed against, never approved: when the
        // captain edits it so the job no longer reaches Vesta, the launch
        // refuses before signing or buying anything.
        var rerouted = game
        var detour = plan
        _ = try detour.remove(at: 1)
        try detour.append(ceres)
        let revision = try #require(rerouted.state.voyagePlan(for: rerouted.ship)?.revision)
        try rerouted.send(.editVoyagePlan(detour, ship: rerouted.ship, revision: revision))
        try rerouted.send(.setPaused(false))
        try rerouted.send(.advanceTime(to: rerouted.now.addingDays(1)))
        #expect(rerouted.state.orders.active == nil && rerouted.state.orders.latest?.kind == .stopped)
        #expect(rerouted.boarded.consignments.isEmpty && rerouted.boarded == before.player.ownedShips[game.ship])
        #expect(rerouted.state.player.currentStation == before.player.currentStation)
        // Approved prefix, flown by the clock, and the same thing offline.
        var offline = game
        try game.send(.setPaused(false))
        let atMars = try #require(quote.stops[0].arrival)
        try game.send(.advanceTime(to: atMars))
        try offline.send(.setPaused(false))
        offline.state = try offline.sleep(Int64(atMars.elapsedSeconds - offline.now.elapsedSeconds)).state
        for run in [game, offline] {
            #expect(run.state.player.currentStation == mars && run.state.orders.active == nil)
            #expect(run.state.ledger.latest == quote.stops[0].projection?.receipt)
            // The job stays signed on the hull and the report says what is due.
            #expect(run.boarded.signedQuantity(id) == 6)
            let report = try #require(run.state.orders.latest)
            #expect(report.kind == .arrived && report.message.contains("Still signed aboard: \(job.lane.name)"))
            #expect(run.state.voyagePlan(for: run.ship)?.itinerary.stops == [plan.stops[1]])
        }
        #expect(offline.boarded == game.boarded && offline.state.player.credits == game.state.player.credits)
        // Accounts never call signed water for Vesta unsold at Mars.
        let receipt = try #require(game.state.ledger.latest)
        #expect(receipt.signedOnward == [water: 6] && receipt.unsold[water] == nil)
        let run = try #require(CaptainAccounts(state: game.state, catalog: game.catalog).recent.first)
        #expect(run.unsold == receipt.remaining.values.reduce(0, +) - 6)
        #expect(try game.reloaded() == game.state)
        // Released at Mars instead: the six units become free here, sell,
        // and the save still loads with nothing signed onward.
        var released = game
        try released.send(.releaseFreight(id, ship: released.ship))
        #expect(released.state.ledger.latest?.signedOnward == [:] && released.boarded.freeCargo[water] == 6)
        #expect(released.state.ledger.latest?.unsold[water] == receipt.remaining[water])
        try released.send(.sell(commodity: water, quantity: 6, station: mars, ship: released.ship))
        #expect(released.state.ledger.latest?.unsold[water] == nil)
        #expect(try released.reloaded() == released.state)
        // A fresh plan's first wait counts from the hull's arrival here.
        try released.send(.setPaused(false))
        var later = VoyageItinerary(origin: mars)
        try later.append(vesta)
        try later.update(at: 0) { $0.waitSeconds = 86_400; $0.maximumSpend = 1_000 }
        let due = try #require(released.quote(later).stops.first)
        #expect(due.departure == atMars.addingDays(1) && !due.departsNow)
        try released.send(.advanceTime(to: atMars.addingDays(1)))
        #expect(released.quote(later).stops.first?.departsNow == true)
        // The captain continues by hand on the reviewed rest of the plan.
        let rest = try #require(game.state.voyagePlan(for: game.ship)?.itinerary)
        let tail = game.quote(rest)
        #expect(tail.stops.first?.departsNow == true && tail.issue == nil)
        // Finished orders pause the clock at the last approved port.
        #expect(game.state.isPaused)
        try game.send(.setPaused(false))
        try game.send(.departItinerary(rest, ship: game.ship))
        try game.land()
        #expect(game.state.ledger.latest == quote.stops[1].projection?.receipt)
        #expect(game.state.outcome(of: id)?.kind == .delivered && game.state.voyagePlan(for: game.ship) == nil)
        #expect(try game.reloaded() == game.state)
    }

    @Test func aWholeSixStopPlanIsOneRouteAndItsHorizonIsFlaggedWhereItBreaks() throws {
        var game = try OrderTestRun.gate()
        var plan = VoyageItinerary(origin: ceres)
        for port in [mars, ceres, mars, ceres, mars, ceres] { try plan.append(port) }
        for index in plan.stops.indices { try plan.update(at: index) { $0.maximumSpend = 2_000 } }
        let quote = game.quote(plan)
        #expect(quote.issue == nil, "\(String(describing: quote.issue))")
        #expect(quote.legs.count == 6 && TradeInstruction.maximumLegs == 6)
        game.state.orders.paused = true
        try game.send(.scheduleItinerary(plan, legs: 6, ship: game.ship))
        guard case .route(let legs)? = game.state.orders.active?.instruction else { Issue.record("No route"); return }
        #expect(legs == quote.legs)
        // A seventh stop is refused by the editor.
        var long = plan
        #expect(throws: CommandRejection.self) { try long.append(mars) }
        // A wait past the horizon is flagged at its own stop.
        var late = plan
        try late.update(at: 2) { $0.waitSeconds = Int64(TradeInstruction.maximumRouteDays) * 86_400 }
        // A longer wait is refused by the editor itself.
        var longer = late
        #expect(throws: CommandRejection.self) { try longer.update(at: 2) { $0.waitSeconds += 1 } }
        let flagged = game.quote(late)
        #expect(flagged.stops[0].issue == nil && flagged.stops[1].issue == nil)
        #expect(flagged.stops[2].issue?.message.contains("horizon") == true)
        #expect(flagged.stops[3].issue?.message == "Fix stop 3 first.")
        // A departure inside the horizon whose landing is past it.
        let horizon = game.now.addingDays(TradeInstruction.maximumRouteDays)
        let landed = try #require(quote.stops[1].arrival)
        var edge = plan
        try edge.update(at: 2) { $0.waitSeconds = horizon.elapsedSeconds - 86_400 - landed.elapsedSeconds }
        let crossing = game.quote(edge)
        #expect(crossing.stops[1].issue == nil && crossing.stops[2].departure.map { $0 < horizon } == true)
        #expect(crossing.stops[2].issue?.message == "This stop lands beyond the planning horizon.")
        #expect(crossing.legs.count == 2)
    }

    @Test func limitsArePricedPerStopApartFromWhatTheShipCanFly() throws {
        let game = try OrderTestRun.gate()
        let plan = try game.gatePlan()
        let quote = game.quote(plan)
        let limits = try #require(quote.stops[0].limits)
        #expect(limits.overspend == 0 && limits.overCeiling.isEmpty && limits.floorShortfall == 0)
        #expect(limits.spend == quote.stops[0].projection?.spend && limits.purchases.first?.quantity == 4)
        // Ten credits over the cap: priced intent with a blocker, nothing signed.
        var tight = plan
        try tight.update(at: 0) { $0.maximumSpend = limits.spend - 10 }
        let capped = game.quote(tight)
        #expect(capped.stops[0].limits?.overspend == 10 && capped.stops[0].projection != nil)
        #expect(capped.stops[0].issue?.message == "Cargo and fuel cost \(limits.spend) cr, over your \(limits.spend - 10) cr cap.")
        #expect(capped.legs.isEmpty && capped.stops[1].issue?.message == "Fix stop 1 first.")
        let before = game.state
        game.reject(.departItinerary(tight, ship: game.ship))
        game.reject(.scheduleItinerary(tight, legs: 2, ship: game.ship))
        // One credit under the last unit's price.
        let last = try #require(limits.purchases.first?.lastUnitPrice)
        var ceiling = plan
        try ceiling.update(at: 0) { $0.purchases = [PurchaseLimit(item: water, quantity: 4, unitCeiling: last - 1)] }
        #expect(game.quote(ceiling).stops[0].limits?.overCeiling.count == 1)
        // A flexible leg may wait for prices; work signed on it still needs a
        // delivery that does not depend on them, so it cannot be signed now.
        var flexible = tight
        try flexible.update(at: 0) { $0.response = .flexible(days: 5) }
        let waiting = game.quote(flexible)
        #expect(waiting.stops[0].waitsOnLimits && waiting.stops[0].issue == nil)
        #expect(waiting.stops[1].issue?.message.contains("waits for prices") == true)
        #expect(waiting.commitments.first?.status == .undelivered)
        game.reject(.scheduleItinerary(flexible, legs: 1, ship: game.ship))
        // A continuation over its own cap cannot carry the delivery either,
        // so the prefix that signs it is refused: a fuel reserve at Mars
        // needs a priced top-up the stop's cap does not allow.
        var tailCap = plan
        try tailCap.update(at: 1) { $0.fuelReserve = 20; $0.maximumSpend = 0 }
        let capped2 = game.quote(tailCap)
        #expect(capped2.stops[1].limits?.overspend ?? 0 > 0)
        #expect(capped2.commitments.first?.status == .undelivered && capped2.authorizationIssue(forFirst: 1) != nil)
        game.reject(.scheduleItinerary(tailCap, legs: 1, ship: game.ship))
        // Physical limits stay separate: a reserve the tank cannot hold.
        var dry = plan
        try dry.update(at: 0) { $0.fuelReserve = game.boarded.fuelCapacity }
        let grounded = game.quote(dry)
        #expect(grounded.stops[0].issue != nil && grounded.stops[0].limits == nil)
        #expect(game.state == before)
    }

    @Test func aLateBuyerShowsItsNegativeMarginBeforeAnythingIsSigned() throws {
        var game = try OrderTestRun.gate()
        let plan = try game.gatePlan()
        let arrival = try #require(game.quote(plan).stops.last?.arrival)
        // A water job for Vesta due five days before the Pipit can land there.
        let days = Int((arrival.elapsedSeconds - game.now.elapsedSeconds) / 86_400) - 5
        let lane = FreightLane("Quiet late water", id: FreightLaneID(rawValue: "test.quiet-late"), from: ceres, to: vesta,
                               cargo: water, quantity: 6, payment: 700, days: days, earlyDays: days - 2, earlyBonus: 0,
                               priorityDays: days - 4, priorityBonus: 0)
        game.catalog.freightLanes.append(lane)
        let late = try #require(FreightOffer(lane: lane, time: game.now))
        game.state.board.offers.append(late)
        var risky = plan
        try risky.update(at: 0) { $0.through = [late] }
        let quote = game.quote(risky)
        let work = try #require(quote.commitments.first { $0.offer == late })
        #expect(work.status == .missed && work.signedAtStop == 0)
        #expect(work.eta == quote.stops[1].arrival && (work.dueMargin ?? 0) < 0)
        #expect(quote.stops[1].issue != nil && quote.stops[1].projection == nil)
        let before = game.state
        game.reject(.departItinerary(risky, ship: game.ship))
        game.reject(.scheduleItinerary(risky, legs: 1, ship: game.ship))
        #expect(game.state == before)
        // Due before the hull can even reach Mars: lost on the way, with no
        // computable landing at the buyer.
        let atMars = try #require(quote.stops[0].arrival)
        let short = Int((atMars.elapsedSeconds - game.now.elapsedSeconds) / 86_400) - 2
        let doomedLane = FreightLane("Quiet doomed water", id: FreightLaneID(rawValue: "test.quiet-doomed"), from: ceres,
                                     to: vesta, cargo: water, quantity: 6, payment: 700, days: short, earlyDays: short - 1,
                                     earlyBonus: 0, priorityDays: short - 1, priorityBonus: 0)
        game.catalog.freightLanes.append(doomedLane)
        let doomed = try #require(FreightOffer(lane: doomedLane, time: game.now))
        game.state.board.offers.append(doomed)
        var hopeless = plan
        try hopeless.update(at: 0) { $0.through = [doomed] }
        let lost = try #require(game.quote(hopeless).commitments.first { $0.offer == doomed })
        #expect(lost.status == .missed && lost.lostAtStop == 0 && lost.eta == nil && lost.dueMargin == nil)
        // A doomed job a later stop would sign never blocks the prefix
        // that does not sign it: Ceres → Mars → Vesta → Ceres, its job at
        // Vesta is already late.
        var longer = plan
        try longer.append(ceres)
        let backLane = FreightLane("Quiet late return", id: FreightLaneID(rawValue: "test.quiet-back"), from: vesta,
                                   to: ceres, cargo: water, quantity: 1, payment: 100, days: 1, earlyDays: 1,
                                   earlyBonus: 0, priorityDays: 1, priorityBonus: 0)
        let back = try #require(FreightOffer(lane: backLane, time: game.now))
        try longer.update(at: 2) { $0.through = [back]; $0.maximumSpend = 1_000 }
        let mixed = game.quote(longer)
        #expect(mixed.commitments.first { $0.offer == back }?.status == .missed)
        #expect(mixed.authorizationIssue(forFirst: 2) == nil && mixed.authorizationIssue(forFirst: 3) != nil)
    }

    @Test func changedTermsStopTheLaunchWithoutSigningOrBuying() throws {
        var game = try OrderTestRun.gate()
        let plan = try game.gatePlan()
        game.state.orders.paused = true
        try game.send(.scheduleItinerary(plan, legs: 2, ship: game.ship))
        let before = game.state
        // The buyer reposts the job on new terms before the departure.
        let job = try game.coolantJob()
        game.state.board.offers.removeAll { $0 == job }
        // Approved orders still load against a board that has moved on.
        #expect(try game.reloaded() == game.state)
        try game.send(.setPaused(false))
        #expect(game.state.orders.active == nil && game.state.orders.latest?.kind == .stopped)
        #expect(game.boarded.consignments.isEmpty && game.boarded.cargo == before.player.ownedShips[game.ship]?.cargo)
        #expect(game.state.player.credits == before.player.credits && game.state.player.currentStation == ceres)
        // The reviewed plan stays for the captain to change.
        #expect(game.state.voyagePlan(for: game.ship)?.itinerary == plan)
        #expect(try game.reloaded() == game.state)
    }

    /// A six-stop mixed quote, its first leg approved and launched on unpause
    /// against the signed continuation, an offline reconcile and the next
    /// stop flown by hand all fit a fresh ordinary task on the cooperative
    /// pool, as a command does in the app's background work. Unstructured,
    /// not detached, so its expectations report to this test.
    @Test func aSixStopMixedPlanRunsOnAnOrdinaryTask() async throws {
        let (foreground, offline) = try await Task {
            var game = try OrderTestRun.gate()
            var plan = try game.gatePlan()
            for port in [ceres, mars, vesta, ceres] { try plan.append(port) }
            for index in 2..<plan.stops.count { try plan.update(at: index) { $0.maximumSpend = 1_000 } }
            let quote = game.quote(plan)
            #expect(quote.issue == nil && quote.legs.count == 6 && quote.authorizationIssue(forFirst: 1) == nil)
            game.state.orders.paused = true
            try game.send(.scheduleItinerary(plan, legs: 1, ship: game.ship))
            var offline = game
            try game.send(.setPaused(false))
            let atMars = try #require(quote.stops[0].arrival)
            try game.send(.advanceTime(to: atMars))
            try offline.send(.setPaused(false))
            offline.state = try offline.sleep(atMars.elapsedSeconds - offline.now.elapsedSeconds).state
            #expect(game.state.ledger.latest == quote.stops[0].projection?.receipt)
            let rest = try #require(offline.state.voyagePlan(for: offline.ship)?.itinerary)
            #expect(rest.stops == Array(plan.stops.dropFirst()))
            try offline.send(.setPaused(false))
            try offline.send(.departItinerary(rest, ship: offline.ship))
            try offline.land()
            #expect(offline.state.voyagePlan(for: offline.ship)?.itinerary.stops == Array(plan.stops.dropFirst(2)))
            return (game.state, offline)
        }.value
        #expect(offline.state.ledger.voyages.dropFirst().first == foreground.ledger.latest)
        #expect(offline.state.player.currentStation == vesta && offline.boarded.consignments.isEmpty)
        #expect(try offline.reloaded() == offline.state)
    }
}
