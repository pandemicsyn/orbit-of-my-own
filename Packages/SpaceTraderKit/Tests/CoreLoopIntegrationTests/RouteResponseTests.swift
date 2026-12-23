import Foundation
import OrbitalMechanics
import GameContent
@testable import GameCore
import GamePersistence
import Testing

private let day = CoreLoopCommandHandler.gameDaySeconds
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let water = CommodityID(rawValue: "commodity.water")
private let ore = CommodityID(rawValue: "commodity.ore")
private let machine = CommodityID(rawValue: "commodity.machinery")

struct RouteResponseTests {
    @Test func retryDoesNotSpendUntilTheApprovedDateAndSurvivesReload() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 3)
        leg.response = .flexible(days: 5)
        leg.maximumSpend = 600
        leg.purchases[0].unitCeiling = 20
        let original = game.catalog
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let player = game.state.player
        game.catalog.stations[ceres]?.marketRules[water]?.basePrice = 50
        try game.send(.advanceTime(to: leg.departure.addingDays(2)))
        #expect(game.state.player == player)
        #expect(game.state.orders.active?.retryDeparture == leg.departure.addingDays(3))
        #expect(game.state.orders.entries.map(\.kind) == [.waiting, .approved])
        game.catalog = original
        try game.coldLoad()
        var live = game
        try live.send(.advanceTime(to: game.now.addingDays(500)))
        try game.coldLoad(seconds: 28_800)
        #expect(live.state == game.state)
        #expect(game.state.ledger.completedJobs == 1)
        #expect(game.state.ledger.latest?.journey.departedAt == leg.departure.addingDays(3))
        #expect(game.state.orders.entries.map(\.kind) == [.arrived, .departed, .waiting, .approved])
    }

    @Test func suspendedOrdersReturnToRealTimeAndNeverResumeByThemselves() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 1)
        leg.purchases[0].unitCeiling = 1
        leg.response = .flexible(days: 31)
        game.reject(.schedule(.route([leg]), ship: game.ship))
        leg.response = .flexible(days: 4)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let initial = game.state
        let elapsed = 25 * day
        try game.coldLoad(seconds: elapsed)
        #expect(game.state.orders.lastReport?.last.date == leg.departure.addingDays(4))
        #expect(!game.state.schedule.accelerated && !game.state.isPaused)
        #expect(game.now.elapsedSeconds == initial.currentTime.elapsedSeconds + 5 * day + elapsed - 5)
        #expect(game.state.player == initial.player)
        #expect(game.state.orders.revision?.leg?.departure == leg.departure.addingDays(4))
        let before = game.state
        try game.coldLoad(seconds: 1_234)
        #expect(game.now.elapsedSeconds == before.currentTime.elapsedSeconds + 1_234)
        #expect(game.state.orders.revision == before.orders.revision)
        try game.send(.setPaused(true))
        let paused = game.state
        try game.coldLoad(seconds: 7 * day)
        #expect(game.state == paused)
    }

    @Test func aWaitingSalePaysSignedFreightExactlyOnce() throws {
        var game = try OrderTestRun(sellSpare: false)
        var leg = try game.first()
        // A job plan keeps its spare goods; this order names the units it sells.
        leg.spareCargo = nil
        leg.minimumSpotProceeds = 0
        let quote = try game.projected(leg)
        leg.spareCargo = .selling(quote.receipt.manifest.plannedSale)
        leg.minimumSpotProceeds = quote.spotProceeds
        leg.response = .flexible(days: 5)
        let initial = game.state.player.credits
        let catalog = game.catalog
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        game.catalog.stations[mars]?.marketRules[machine]?.basePrice = 1
        try game.send(.advanceTime(to: flight.arrivesAt.addingDays(2)))
        let waiting = game.state
        #expect(waiting.orders.active?.retrySale == flight.arrivesAt.addingDays(3))
        #expect(waiting.ledger.completedJobs == 1)
        #expect(waiting.player.boardedShip?.cargo[machine] == 1)
        // The first arrival records the landing and its payment, once; the
        // sale that waits has not settled the leg's net yet.
        let landed = try #require(waiting.orders.latest)
        let paid = try #require(waiting.ledger.latest)
        #expect(landed.kind == .waiting && landed.flight == .landed(flight.id) && landed.realizedNet == nil)
        #expect(landed.reason == .saleRefused(.staleQuote))
        #expect(landed.money == OrderMoney(freight: paid.freightPayment, fares: paid.passengerFare))
        let held = try #require(waiting.orders.lastRun?.totals)
        #expect(held.landings == 1 && held.settled == 0 && held.payments == paid.deliveryPayment && held.spot == 0)
        // Signed work lost during the wait stops the route and settles the
        // landed leg's net, without paying it again.
        var lost = game
        let gone = ConsignmentID(rawValue: "records.lost")
        lost.state.consignmentOutcomes.append(ConsignmentOutcome(id: gone, ship: lost.ship, kind: .lapsed,
                                                                 at: lost.now, payment: 0))
        try lost.send(.advanceTime(to: flight.arrivesAt.addingDays(3)))
        let lapse = try #require(lost.state.orders.latest)
        #expect(lapse.kind == .stopped && lapse.reason == .signedWorkClosed(.lapsed))
        #expect(lapse.money == nil && lapse.flight == nil && lapse.realizedNet == paid.realizedNet)
        let closed = try #require(lost.state.orders.lastRun?.totals)
        #expect(closed.landings == 1 && closed.settled == 1 && closed.payments == held.payments)
        var expired = game
        try expired.send(.advanceTime(to: flight.arrivesAt.addingDays(10)))
        #expect(expired.now == flight.arrivesAt.addingDays(5))
        #expect(expired.state.player == waiting.player)
        #expect(expired.state.orders.lastReport?.legs == 1)
        #expect(expired.state.orders.revision == nil && !expired.state.isPaused)
        let stopped = try #require(expired.state.orders.latest)
        #expect(stopped.reason == .saleRefused(.staleQuote) && stopped.flight == nil && stopped.money == nil)
        let gaveUp = try #require(expired.state.orders.lastRun?.totals)
        #expect(gaveUp.landings == 1 && gaveUp.settled == 1 && gaveUp.payments == held.payments && gaveUp.spot == 0)
        #expect(gaveUp.cashChange == expired.state.orders.lastReport?.cashChange)
        game.catalog = catalog
        try game.coldLoad(seconds: 600)
        #expect(game.state.orders.latest?.kind == .arrived)
        #expect(game.state.ledger.completedJobs == 1)
        #expect(game.state.orders.lastReport?.cashChange == game.state.player.credits - initial)
        #expect(game.state.player.boardedShip?.cargo.isEmpty == true)
        // The later sale adds only its proceeds: no second landing or payment.
        let sold = try #require(game.state.orders.latest)
        #expect(sold.flight == nil && sold.money?.payments == 0 && (sold.money?.spot ?? 0) > 0)
        let totals = try #require(game.state.orders.lastRun?.totals)
        #expect(totals.landings == 1 && totals.settled == 1 && totals.payments == held.payments)
        #expect(totals.cashChange == game.state.player.credits - initial)
        #expect(totals.received - totals.spent == totals.cashChange)
    }

    @Test func onlyApprovedDiversionCanDepartAndItsOwnFloorIsEnforced() throws {
        var game = try OrderTestRun()
        try game.send(.sell(commodity: water, quantity: 2, station: ceres, ship: game.ship))
        var leg = try game.first(wait: 2)
        leg.maximumSpend = 800
        leg.purchases[0].unitCeiling = 1
        var load = AlternateLoad(destination: mars, purchase: .init(item: ore, quantity: 20, unitCeiling: 50),
                                 minimumProceeds: 50, minimumNet: 50)
        leg.response = .adaptive(load)
        let approved = try #require(leg.alternative)
        let quote = try game.projected(approved)
        #expect(quote.net > 50)
        var failed = game
        load.minimumNet = quote.net + 1
        var restrictive = leg
        restrictive.response = .adaptive(load)
        try failed.send(.schedule(.route([restrictive]), ship: failed.ship))
        try failed.send(.advanceTime(to: leg.departure))
        #expect(failed.state.player == game.state.player)
        #expect(failed.state.orders.latest?.kind == .stopped)
        #expect(failed.state.orders.latest?.message.contains("Alternate net") == true)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: leg.departure))
        #expect(game.state.activeJourney == quote.flight)
        #expect(game.state.orders.active?.usedAlternate == true)
        #expect(game.state.orders.entries.first?.message.contains("approved alternate") == true)
        // The diversion is recorded as the flight that actually left.
        let diverted = try #require(game.state.orders.latest)
        #expect(diverted.flight == .departed(quote.flight.id, destination: mars, forecastNet: quote.flight.manifest.forecastNet))
        #expect(diverted.usedAlternate == true && diverted.money?.spent == -diverted.credits)
        #expect(failed.state.orders.latest?.reason == .departureRefused(.staleQuote))
        try game.coldLoad()
        var weak = game
        weak.catalog.stations[mars]?.marketRules[ore]?.basePrice = 4
        try weak.send(.advanceTime(to: quote.flight.arrivesAt))
        #expect(weak.state.player.boardedShip?.cargo == [ore: 20])
        #expect(weak.state.orders.lastReport?.last.kind == .stopped)
        try game.coldLoad(seconds: 3_600)
        #expect(game.state.ledger.latest?.realizedNet == quote.net)
        #expect(game.state.player == quote.arrival.player)
        #expect(game.state.ledger.completedJobs == 0)
    }

    /// The saved plan's final stop to Mars, approved with a backup load to
    /// another port. The
    /// planned job is withdrawn before departure, so orders fly the backup
    /// instead: that flight is the stop's own launch. It stays locked in
    /// flight and after a reload, lands once and retires the plan.
    @Test func anApprovedBackupToAnotherPortRetiresThePlansFinalStop() throws {
        var game = try OrderTestRun()
        try game.send(.sell(commodity: water, quantity: 2, station: ceres, ship: game.ship))
        let leg = try game.first()
        let job = try #require(leg.offer)
        #expect(leg.destination == mars)
        // A profitable spot load elsewhere on the same burn, as Flight offers.
        let desk = FreightDesk(state: game.state, catalog: game.catalog,
                               planner: GameTransferPlanner(transferQuoting: DeterministicTransferCalculator()), windows: false)
        let loads: [LoadPlan] = desk.singleLoads().filter { (plan: LoadPlan) -> Bool in
            guard plan.offer == nil, plan.cabin == nil, plan.purchases.count == 1, plan.destination != mars else { return false }
            return plan.forecast.quote.burnProfile == leg.burn && plan.forecast.unsold == 0 && plan.forecast.net > 0
        }
        let spot = try #require(loads.max { $0.forecast.net < $1.forecast.net })
        let buy = try #require(spot.purchases.first)
        let load = AlternateLoad(destination: spot.destination,
                                 purchase: .init(item: buy.commodity, quantity: buy.quantity, unitCeiling: buy.lastUnitPrice * 2),
                                 minimumProceeds: 1, minimumNet: 1)
        let away = spot.destination
        let stop = ItineraryStop(port: leg.destination, burn: leg.burn, offer: job,
                                 purchases: leg.purchases, maximumSpend: 800, fuelReserve: leg.fuelReserve,
                                 response: .adaptive(load))
        try game.send(.editVoyagePlan(VoyageItinerary(origin: ceres, stops: [stop]), ship: game.ship, revision: 0))
        let revision = try #require(game.state.voyagePlan(for: game.ship)?.revision)
        game.state.orders.paused = true
        try game.send(.approveVoyagePlan(ship: game.ship, legs: 1, revision: revision))
        #expect(game.state.lockedStops(for: game.ship) == 1)
        // The planned job closes before the leg is due.
        game.state.board.offers.removeAll { $0.id == job.id }
        var backup = try #require(game.state.orders.active?.original?.alternative)
        backup.departure = game.now
        let quote = try game.projected(backup)
        try game.send(.setPaused(false))
        if game.state.activeJourney == nil { try game.send(.advanceTime(to: GameTime(elapsedSeconds: game.now.elapsedSeconds + 1))) }
        let flight = try #require(game.state.activeJourney)
        #expect(flight.destination == away && game.state.orders.active?.usedAlternate == true)
        #expect(game.state.voyagePlan(for: game.ship)?.launched == flight.id)
        #expect(game.state.lockedStops(for: game.ship) == 1)
        // Locked in flight: no edit, no clear, and cancelling keeps it.
        let saved = try #require(game.state.voyagePlan(for: game.ship))
        game.reject(.editVoyagePlan(nil, ship: game.ship, revision: saved.revision))
        var cancelled = game
        try cancelled.send(.cancelOrders)
        #expect(cancelled.state.lockedStops(for: game.ship) == 1 && cancelled.state.voyagePlan(for: game.ship) == saved)
        // A reload in flight keeps which flight flies the stop.
        try game.coldLoad()
        #expect(game.state.voyagePlan(for: game.ship)?.launched == flight.id)
        let voyages = game.state.ledger.voyages.count
        #expect(!game.state.isPaused, "A reload keeps the running clock")
        try game.send(.advanceTime(to: flight.arrivesAt))
        #expect(game.state.player.currentStation == away && game.state.voyagePlan(for: game.ship) == nil)
        #expect(game.state.ledger.voyages.count == voyages + 1 && game.state.ledger.latest?.realizedNet == quote.net)
        #expect(game.state.player.credits == quote.arrival.player.credits)
        #expect(game.state.orders.active == nil)
        // Later time replays nothing.
        let landed = game.state
        if game.state.isPaused { try game.send(.setPaused(false)) }
        try game.send(.advanceTime(to: flight.arrivesAt.addingDays(3)))
        #expect(game.state.ledger.voyages.count == landed.ledger.voyages.count && game.state.player.credits == landed.player.credits)
        if cancelled.state.isPaused { try cancelled.send(.setPaused(false)) }
        try cancelled.send(.advanceTime(to: flight.arrivesAt))
        #expect(cancelled.state.voyagePlan(for: game.ship) == nil && cancelled.state.player.currentStation == away)
    }

    @Test func extraCargoAndUnapprovedConnectionsPreventAdaptiveAuthority() throws {
        var game = try OrderTestRun()
        var leg = try game.first(wait: 1)
        let backup = AlternateLoad(destination: .init(rawValue: "station.earth-luna-gateway"),
                                   purchase: .init(item: ore, quantity: 8, unitCeiling: 40),
                                   minimumProceeds: 1, minimumNet: 1)
        leg.response = .adaptive(backup)
        game.reject(.schedule(.route([leg]), ship: game.ship))
        try game.send(.sell(commodity: water, quantity: 2, station: ceres, ship: game.ship))
        leg = try game.first(wait: 1)
        leg.response = .adaptive(backup)
        let departure = leg.departure.addingDays(300)
        let next = ScheduledLeg(origin: mars, destination: ceres, burn: .economy,
                                departure: departure, latestDeparture: departure, maximumSpend: 500)
        game.reject(.schedule(.route([leg, next]), ship: game.ship))
    }
}
