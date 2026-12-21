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
private let arcadia = FreightLaneID(rawValue: "arcadia-coolant")
private let mule = ShipHullID(rawValue: "hull.mule")

/// Beta 22 playtest: seed 31, the young captain's Pipit at Ceres on day 12.
/// Six water for Quiet Works at Vesta, due day 190, carried by way of Mars.
private extension OrderTestRun {
    static func pipit() throws -> OrderTestRun {
        try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
    }

    var coolantJob: FreightOffer {
        get throws { try job(coolant) }
    }

    func job(_ lane: FreightLaneID) throws -> FreightOffer {
        try #require(state.board.offers.first { $0.lane.id == lane && $0.commission == nil && $0.eventID == nil })
    }

    /// The same captain and date with a stock hull swapped in at Ceres.
    mutating func swap(to hull: ShipHullID) throws {
        let model = try #require(catalog.hulls[hull])
        state.player.ownedShips[ship] = model.stockShip(id: ship, serial: 1)
        state.board = .posted(for: state, catalog: catalog)
    }

    var boarded: ShipState { state.player.ownedShips[ship]! }

    /// Buy the four missing units and sign at Ceres. No cash moves at signing.
    @discardableResult
    mutating func signCoolant(extra: Int = 0) throws -> Consignment {
        let job = try coolantJob
        if extra > 0, let spare = boarded.freeCargo[machinery] {
            try send(.sell(commodity: machinery, quantity: spare, station: ceres, ship: ship))
        }
        let missing = job.quantity - boarded.freeCargo[water, default: 0] + extra
        if missing > 0 { try send(.buy(commodity: water, quantity: missing, station: ceres, ship: ship)) }
        let cash = state.player.credits
        let signed = try state.consign(job.id, ship: ship, catalog: catalog)
        #expect(state.player.credits == cash)
        return signed
    }

    mutating func fuel(for destination: StationID, burn: BurnProfile = .economy) throws {
        let quote = try planner.quote(destination: destination, burnProfile: burn, ship: ship, state: state, catalog: catalog)
        let missing = quote.fuelRequired - boarded.fuel
        if missing > 0 {
            try send(.refuel(units: missing, station: try #require(state.player.currentStation), ship: ship))
        }
    }

    /// A public party to Mars if the gate has one for this hull, otherwise a plain transfer.
    mutating func flyToMars() throws -> ActiveJourney {
        let desk = PassengerDesk(state: state, catalog: catalog, planner: planner)
        if let plan = desk.departures.first(where: { $0.offer.id == mars })?.now, let booking = plan.cabin {
            try send(.carryPassengers(booking, burn: plan.forecast.quote.burnProfile,
                                      maximumFuelCost: max(1, plan.forecast.topUpCost), ship: ship))
        } else {
            try fuel(for: mars)
            try send(.depart(destination: mars, burnProfile: .economy, ship: ship))
        }
        return try #require(state.activeJourney)
    }

    mutating func land() throws {
        let flight = try #require(state.activeJourney)
        try send(.advanceTime(to: flight.arrivesAt))
        #expect(state.activeJourney == nil && state.player.currentStation == flight.destination)
    }

    func reloaded() throws -> GameState {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        #expect(copy == saved)
        return try copy.state.restored(in: catalog)
    }
}

struct ThroughFreightTests {
    @Test func signingAtTheOriginLocksOnlyThatCargoAndHoldsTheBuyersSpace() throws {
        var game = try OrderTestRun.pipit()
        #expect(game.now == .zero.addingDays(12) && game.state.player.currentStation == ceres)
        let job = try game.coolantJob
        #expect(job.destination == vesta && job.quantity == 6 && job.dueAt == .zero.addingDays(190))
        #expect(game.state.throughFreightIssue(job, catalog: game.catalog) == nil)
        let roomBefore = try game.state.pricing(at: vesta, for: water, catalog: game.catalog).warehouseRoom
        let fifo = try game.boarded.basis(of: water, quantity: 2)

        let signed = try game.signCoolant(extra: 2)
        let ship = game.boarded
        #expect(ship.cargo[water] == 8 && ship.freeCargo[water] == 2 && ship.signedQuantity(signed.id) == 6)
        #expect(ship.consignments == [signed] && signed.basis.quantity == 6)
        // The opening lots are the oldest, so they are the ones signed.
        #expect(signed.basis.openingQuantity == fifo.openingQuantity && signed.basis.openingQuantity == 2)
        #expect(try ship.manifest().first { $0.commodity == water }?.quantity == 8)
        #expect(!game.state.board.offers.contains { $0.id == job.id })
        #expect(game.state.warehouseHolds.reserved(for: water, at: vesta, catalog: game.catalog) == 6)
        #expect(try game.state.pricing(at: vesta, for: water, catalog: game.catalog).warehouseRoom == roomBefore - 6)

        // Signed cargo cannot be sold, surrendered, re-signed or offered again.
        game.reject(.sell(commodity: water, quantity: 3, station: ceres, ship: game.ship))
        game.reject(.surrender(commodity: water, quantity: 3, station: ceres, ship: game.ship))
        #expect(game.state.maximumOrder(.sell, for: water, catalog: game.catalog) == 2)
        #expect(throws: CommandRejection.self) { var copy = game.state; try copy.consign(job.id, ship: game.ship, catalog: game.catalog) }
        try game.send(.sell(commodity: water, quantity: 2, station: ceres, ship: game.ship))
        #expect(game.boarded.freeCargo[water, default: 0] == 0 && game.boarded.signedQuantity(signed.id) == 6)
        #expect(game.state.maximumOrder(.sell, for: water, catalog: game.catalog) == 0)

        // The checkpoint keeps the tags and the hold, and loading changes nothing.
        #expect(try game.reloaded() == game.state)
        #expect(try game.sleep(0).state == game.state)
    }

    @Test func directOnlyWorkIsExplainedAndNeverSignedThrough() throws {
        let game = try OrderTestRun.pipit()
        let charter = try #require(game.state.board.offers.first { $0.lane.passenger != nil })
        #expect(game.state.throughFreightIssue(charter, catalog: game.catalog)?.message.contains("charter") == true)
        var copy = game.state
        #expect(throws: CommandRejection.self) { try copy.consign(charter.id, ship: game.ship, catalog: game.catalog) }
        #expect(copy == game.state)
        let job = try game.coolantJob
        let wire = try #require(FreightOffer(lane: job.lane, time: game.now, eventID: "wire.test"))
        #expect(game.state.throughFreightIssue(wire, catalog: game.catalog)?.message.contains("Wire") == true)
        let favor = try #require(FreightOffer(lane: job.lane, time: game.now, commission: "commission.test"))
        #expect(game.state.throughFreightIssue(favor, catalog: game.catalog)?.message.contains("Private") == true)
        let original = job.lane
        let exclusive = FreightLane(original.name, id: original.id, from: original.origin, to: original.destination,
                                    cargo: original.commodity, quantity: original.quantity, payment: original.payment,
                                    days: original.days, earlyDays: original.earlyDays, earlyBonus: original.earlyBonus,
                                    priorityDays: original.priorityDays, priorityBonus: original.priorityBonus,
                                    requiredHull: .pipit)
        let model = try #require(FreightOffer(lane: exclusive, time: game.now))
        #expect(game.state.throughFreightIssue(model, catalog: game.catalog)?.message.contains("Exclusive") == true)
        // Without the cargo aboard nothing is signed and nothing is bought.
        #expect(throws: CommandRejection.self) { try copy.consign(job.id, ship: game.ship, catalog: game.catalog) }
        #expect(copy == game.state)
    }

    @Test func theFreightRidesThroughMarsProtectedAndPaysOnceAtVesta() throws {
        var game = try OrderTestRun.pipit()
        let signed = try game.signCoolant()
        let cash = game.state.player.credits
        let jobs = game.state.ledger.completedJobs

        let outbound = try game.flyToMars()
        #expect(outbound.destination == mars && outbound.manifest.contract == nil)
        // The playtest's public passenger to Mars travels with the signed water.
        #expect(outbound.manifest.passengers != nil)
        #expect(!outbound.manifest.forecastSales.contains { $0.basis.commodity == water })
        #expect(try game.reloaded() == game.state)
        try game.land()
        let leg = try #require(game.state.ledger.latest)
        // The first leg pays its own fares only. The freight is still signed.
        #expect(leg.freightPayment == 0 && leg.passengerFare > 0 && game.state.ledger.completedJobs == jobs)
        #expect(leg.sales.allSatisfy { $0.basis.commodity != water })
        #expect(game.boarded.consignments == [signed] && game.boarded.signedQuantity(signed.id) == 6)
        #expect(game.state.unsoldArrival(leg, aboard: game.boarded)[water] == nil)
        #expect(try game.state.arrivalBids(catalog: game.catalog).allSatisfy { $0.basis.commodity != water })
        // The signed water's exact cost is carried on, never kept cargo.
        let signedCost = game.boarded.lots.filter { $0.consignment == signed.id }.reduce(0) { $0 + $1.quantity * $1.unitCost }
        #expect(leg.signedOnward == [water: 6] && leg.signedOnwardCost == signedCost && signedCost > 0)
        #expect(StopAccount(receipt: leg).kept[water] == nil)
        #expect(StopAccount(receipt: leg).carriedCost == max(0, leg.carriedBasis - signedCost))
        // Releasing part of it frees exactly the released lots' cost.
        var released = leg
        released.freeOnward(water, 2, cost: 2 * 7)
        #expect(released.signedOnward == [water: 4] && released.signedOnwardCost == signedCost - 14)
        released.freeOnward(water, 4, cost: signedCost - 14)
        #expect(released.signedOnward.isEmpty && released.signedOnwardCost == 0)
        game.reject(.sell(commodity: water, quantity: 1, station: mars, ship: game.ship))
        game.reject(.surrender(commodity: water, quantity: 1, station: mars, ship: game.ship))
        #expect(game.state.warehouseHolds.reserved(for: water, at: vesta, catalog: game.catalog) == 6)
        #expect(try game.reloaded() == game.state)
        // Water bought and resold at Mars is a port trade, never arrival cargo.
        try game.send(.sell(commodity: machinery, quantity: 1, station: mars, ship: game.ship))
        let sold = try #require(game.state.ledger.latest)
        let trips = game.state.ledger.paidTrips
        try game.send(.buy(commodity: water, quantity: 1, station: mars, ship: game.ship))
        try game.send(.sell(commodity: water, quantity: 1, station: mars, ship: game.ship))
        #expect(game.state.ledger.latest == sold && game.state.ledger.paidTrips == trips)
        #expect(try game.state.arrivalBids(catalog: game.catalog).allSatisfy { $0.basis.commodity != water })
        // Wait at Mars for a few days: the hold and the tags stay put.
        try game.send(.advanceTime(to: game.now.addingDays(5)))
        #expect(game.boarded.signedQuantity(signed.id) == 6)

        try game.fuel(for: vesta)
        try game.send(.depart(destination: vesta, burnProfile: .economy, ship: game.ship))
        let final = try #require(game.state.activeJourney)
        #expect(final.arrivesAt <= signed.dueAt)
        #expect(try game.reloaded() == game.state)
        let stock = try #require(game.state.markets[vesta]?.listings[water]?.stockMilli)
        let departed = game.state.player.credits
        let paidTrips = game.state.ledger.paidTrips
        try game.land()
        // Arrival settles the signed job once, on its frozen terms.
        let receipt = try #require(game.state.ledger.latest)
        let payment = try #require(signed.offer.terms(at: final.arrivesAt)?.payout)
        #expect(receipt.throughPayment == payment && receipt.deliveryPayment == payment && receipt.freightPayment == payment)
        #expect(receipt.sales.filter { $0.kind == .through }.map(\.basis) == [signed.basis])
        #expect(!receipt.deliveredContract && receipt.deliveredJobs == 1 && receipt.remaining[water] == nil)
        // The stop's accounts count it once, as through pay, never as a
        // spot sale or a kept or disposed good.
        let account = StopAccount(receipt: receipt)
        #expect(account.payments.total == payment && account.spotProceeds == 0 && account.kept.isEmpty)
        #expect(account.payments.through + account.payments.throughBonus == payment && account.payments.throughJobs.count == 1)
        #expect(account.payments.through == min(payment, signed.offer.lane.payment))
        #expect(receipt.disposedGoods.isEmpty, "A delivery is not a deliberate sale")
        #expect(game.state.player.credits == departed + payment)
        #expect(game.state.ledger.completedJobs == jobs + 1 && game.state.ledger.paidTrips == paidTrips + 1)
        #expect(game.state.markets[vesta]?.listings[water]?.stockMilli ?? 0 >= stock + 6_000 - 1_000)
        #expect(game.boarded.consignments.isEmpty && game.boarded.cargo[water, default: 0] == 0)
        #expect(game.state.outcome(of: signed.id) == ConsignmentOutcome(
            id: signed.id, ship: game.ship, kind: .delivered, at: final.arrivesAt, payment: payment))
        #expect(game.state.warehouseHolds.reserved(for: water, at: vesta, catalog: game.catalog) == 0)
        #expect(game.state.player.credits > cash)
        // A reload or another tick cannot pay again.
        #expect(try game.reloaded() == game.state)
        try game.send(.advanceTime(to: game.now.addingDays(1)))
        #expect(game.state.ledger.completedJobs == jobs + 1)
    }

    @Test func offlineAndForegroundCarryTheSameSignedHoldAcrossTheDeadline() throws {
        var game = try OrderTestRun.pipit()
        let signed = try game.signCoolant()
        let after = signed.dueAt.addingDays(3)
        // One long step.
        var single = game
        try single.send(.advanceTime(to: after))
        // Many short steps, including one ending exactly at the deadline.
        var ticks = game
        for day in [40, 120, 189] { try ticks.send(.advanceTime(to: .zero.addingDays(day))) }
        try ticks.send(.advanceTime(to: signed.dueAt))
        #expect(ticks.boarded.signedQuantity(signed.id) == 6)
        #expect(ticks.state.warehouseHolds.reserved(for: water, at: vesta, catalog: ticks.catalog) == 6)
        try ticks.send(.advanceTime(to: GameTime(elapsedSeconds: signed.dueAt.elapsedSeconds + 1)))
        #expect(ticks.boarded.consignments.isEmpty && ticks.boarded.freeCargo[water] == 6)
        try ticks.send(.advanceTime(to: after))
        #expect(single.state == ticks.state)
        #expect(single.state.outcome(of: signed.id) == ConsignmentOutcome(
            id: signed.id, ship: game.ship, kind: .lapsed, at: signed.dueAt, payment: 0))
        #expect(single.state.warehouseHolds.reserved(for: water, at: vesta, catalog: single.catalog) == 0)
        // Lapsed water is ordinary cargo again and can be sold.
        try single.send(.sell(commodity: water, quantity: 6, station: ceres, ship: single.ship))
        // A docked absence of the same length reaches the same state.
        let offline = try game.sleep(Int64(after.elapsedSeconds - game.now.elapsedSeconds))
        #expect(offline.state.currentTime == after)
        #expect(offline.state == ticks.state)
    }

    @Test func aFlightThatWouldLandAfterTheDeadlineWaitsForAnInformedRelease() throws {
        var game = try OrderTestRun.pipit()
        let signed = try game.signCoolant()
        try game.send(.advanceTime(to: .zero.addingDays(186)))
        try game.fuel(for: vesta)
        // Every launch path refuses to drop the job in transit.
        let late = #expect(throws: CommandRejection.self) {
            try game.send(.depart(destination: vesta, burnProfile: .economy, ship: game.ship))
        }
        #expect(late?.reason == .deadlineMissed && late?.message.contains(signed.offer.lane.name) == true)
        game.reject(.depart(destination: vesta, burnProfile: .economy, ship: game.ship))
        #expect(game.boarded.signedQuantity(signed.id) == 6)
        // Releasing at the berth is explicit, unpaid and final.
        let cash = game.state.player.credits
        let released = try game.send(.releaseFreight(signed.id, ship: game.ship))
        guard case .accepted(.freightReleased(let outcome)) = released.result else {
            Issue.record("Expected a release receipt")
            return
        }
        #expect(outcome.kind == .released && outcome.payment == 0 && game.state.player.credits == cash)
        #expect(game.boarded.consignments.isEmpty && game.boarded.freeCargo[water] == 6)
        game.reject(.releaseFreight(signed.id, ship: game.ship))
        try game.send(.depart(destination: vesta, burnProfile: .economy, ship: game.ship))
        try game.land()
        #expect(game.state.ledger.latest?.deliveryPayment == 0 && game.state.player.credits == cash)
        // The water is ordinary arrival cargo and the captain may sell it.
        #expect(try game.state.arrivalBids(catalog: game.catalog).contains { $0.basis.commodity == water })
        #expect(try game.reloaded() == game.state)
    }

    @Test func severalJobsLapseInDeadlineOrderHoweverTheClockRuns() throws {
        var game = try OrderTestRun.pipit()
        try game.swap(to: mule)
        let late = try game.job(coolant), early = try game.job(arcadia)
        #expect(early.dueAt < late.dueAt)
        try game.send(.buy(commodity: water, quantity: late.quantity + early.quantity - game.boarded.freeCargo[water, default: 0],
                           station: ceres, ship: game.ship))
        // Signed in the opposite order to their deadlines.
        let first = try game.state.consign(late.id, ship: game.ship, catalog: game.catalog)
        let second = try game.state.consign(early.id, ship: game.ship, catalog: game.catalog)
        #expect(game.state.warehouseHolds.reserved(for: water, at: mars, catalog: game.catalog) == early.quantity)
        #expect(try game.reloaded() == game.state)
        var single = game, ticks = game
        try single.send(.advanceTime(to: late.dueAt.addingDays(2)))
        try ticks.send(.advanceTime(to: early.dueAt.addingDays(1)))
        #expect(ticks.boarded.consignments == [first])
        try ticks.send(.advanceTime(to: late.dueAt.addingDays(2)))
        #expect(single.state == ticks.state)
        #expect(single.state.consignmentOutcomes.map(\.id) == [second.id, first.id])
    }

    @Test func aBindingHoldIsReleasedAtItsExpiryInOneStepOrMany() throws {
        let game = try OrderTestRun.pipit()
        // Ceres produces water, so its warehouse fills toward capacity.
        let start = try #require(game.state.markets[ceres])
        let rule = try #require(game.catalog.stations[ceres]?.marketRules[water])
        // Leave two units of free room above a stock that is still rising.
        let opening = rule.targetStock - 15
        let quantity = rule.storageCapacity - opening - 2
        var full = start
        full.listings[water]?.stockMilli = opening * 1_000
        let job = try game.coolantJob
        let lane = FreightLane("Test hold", id: job.lane.id, from: vesta, to: ceres, cargo: water, quantity: quantity,
                               payment: 100, days: 30, earlyDays: 20, earlyBonus: 0, priorityDays: 10, priorityBonus: 0)
        let offer = try #require(FreightOffer(lane: lane, time: game.now))
        let expiry = game.now.addingDays(20), end = game.now.addingDays(60)
        let holds = WarehouseHolds(offer, until: expiry)
        let once = try full.advanced(to: end, catalog: game.catalog, reservation: holds)
        let split = try full.advanced(to: expiry, catalog: game.catalog, reservation: holds)
            .advanced(to: end, catalog: game.catalog)
        let neverHeld = try full.advanced(to: end, catalog: game.catalog)
        let heldThroughout = try full.advanced(to: end, catalog: game.catalog, reservation: WarehouseHolds(offer))
        // One step releases the space exactly where two steps would.
        #expect(once == split)
        #expect(once != neverHeld && once != heldThroughout)
        let midway = try full.advanced(to: expiry, catalog: game.catalog, reservation: holds)
        let unheld = try full.advanced(to: expiry, catalog: game.catalog)
        let held = try #require(midway.listings[water]?.stockMilli), free = try #require(unheld.listings[water]?.stockMilli)
        // The hold binds while it lasts.
        #expect(held <= (rule.storageCapacity - quantity) * 1_000 && held < free)
        #expect(heldThroughout.listings[water]?.stockMilli ?? .max <= (rule.storageCapacity - quantity) * 1_000)
    }

    @Test func aDockedSaveWithAnExpiredJobIsRejected() throws {
        var game = try OrderTestRun.pipit()
        let signed = try game.signCoolant()
        var stale = game.state
        stale.currentTime = signed.dueAt.addingDays(1)
        #expect(throws: CommandRejection.self) { try stale.checkConsignments(catalog: game.catalog) }
        #expect(throws: Never.self) { try game.state.checkConsignments(catalog: game.catalog) }
    }

    @Test func parkedCustodyStaysWithTheHullAndReleaseNeverSpends() throws {
        var game = try OrderTestRun.pipit()
        let signed = try game.signCoolant()
        try game.send(.park(ship: game.ship))
        #expect(game.state.player.ownedShips[signed.ship]?.consignments == [signed])
        #expect(game.state.warehouseHolds.reserved(for: water, at: vesta, catalog: game.catalog) == 6)
        #expect(try game.reloaded() == game.state)
        try game.send(.board(ship: signed.ship))
        let cash = game.state.player.credits
        let stock = game.state.markets.mapValues(\.listings)
        let released = try game.state.releaseConsignment(signed.id)
        #expect(released.kind == .released && released.payment == 0)
        #expect(game.state.player.credits == cash && game.state.markets.mapValues(\.listings) == stock)
        #expect(game.boarded.freeCargo[water] == 6 && game.boarded.consignments.isEmpty)
        #expect(game.boarded.lots.allSatisfy { $0.consignment == nil })
        #expect(try game.reloaded() == game.state)
    }

    @Test func aTamperedHoldIsRejectedOnLoad() throws {
        var game = try OrderTestRun.pipit()
        let signed = try game.signCoolant(extra: 1)
        var lost = game.state
        _ = try lost.player.ownedShips[game.ship]?.consume(water, quantity: 1, from: .consignment(signed.id))
        #expect(throws: CommandRejection.self) { try lost.restored(in: game.catalog) }
        var stray = game.state
        stray.player.ownedShips[game.ship]?.consignments = []
        #expect(throws: CommandRejection.self) { try stray.restored(in: game.catalog) }
        var duplicate = game.state
        var twin = signed
        twin = Consignment(offer: twin.offer, ship: game.ship, signedAt: twin.signedAt, basis: twin.basis)
        duplicate.player.ownedShips[game.ship]?.consignments.append(twin)
        #expect(throws: CommandRejection.self) { try duplicate.restored(in: game.catalog) }
        #expect(try game.state.restored(in: game.catalog) == game.state)
    }

    // MARK: - Hardening

    @Test func aBindingBuyerHoldReleasesAtTheDeadlineOnEveryClock() throws {
        var game = try OrderTestRun.pipit()
        // A Quiet Works that fills its own warehouse, so the signed room binds.
        var rule = try #require(game.catalog.stations[vesta]?.marketRules[water])
        rule.storageCapacity = 60
        rule.targetStock = 40
        rule.productionMilliPerDay = 5_000
        rule.consumptionMilliPerDay = 0
        game.catalog.stations[vesta]?.marketRules[water] = rule
        let signed = try game.signCoolant()
        try game.send(.advanceTime(to: .zero.addingDays(150)))
        func book(_ run: OrderTestRun) throws -> MarketPricing {
            try run.state.pricing(at: vesta, for: water, catalog: run.catalog)
        }
        // Stock stops below the signed room: no space and no bid while the job is live.
        #expect(game.state.markets[vesta]?.listings[water]?.stockMilli == (60 - 6) * 1_000)
        #expect(try book(game).warehouseRoom == 0 && book(game).bid == nil)
        try game.send(.watch(PriceWatch(station: vesta, item: water, side: .sell, target: 1)))
        #expect(game.state.orders.watches.count == 1)
        let end = signed.dueAt.addingDays(3)
        // The projection a forecast uses from here agrees with execution.
        let projected = try #require(game.state.markets[vesta])
            .advanced(to: end, catalog: game.catalog, reservation: game.state.warehouseHolds)

        var ticks = game
        for day in [170, 189] { try ticks.send(.advanceTime(to: .zero.addingDays(day))) }
        try ticks.send(.advanceTime(to: signed.dueAt))
        #expect(try book(ticks).warehouseRoom == 0 && book(ticks).bid == nil)
        #expect(ticks.state.warehouseHolds.reserved(for: water, at: vesta, catalog: ticks.catalog) == 6)
        #expect(ticks.state.orders.watches.count == 1 && ticks.boarded.signedQuantity(signed.id) == 6)
        var restored = ticks
        restored.state = try ticks.reloaded()
        // One second later the room is free, bid and watch agree, and the water is free cargo.
        var after = ticks
        try after.send(.advanceTime(to: GameTime(elapsedSeconds: signed.dueAt.elapsedSeconds + 1)))
        #expect(try book(after).warehouseRoom == 6 && book(after).bid != nil)
        #expect(after.state.warehouseHolds.reserved(for: water, at: vesta, catalog: after.catalog) == 0)
        #expect(after.state.orders.watches.isEmpty)
        #expect(after.boarded.consignments.isEmpty && after.boarded.freeCargo[water] == 6)
        for day in [191, 192] { try ticks.send(.advanceTime(to: .zero.addingDays(day))) }
        try ticks.send(.advanceTime(to: end))

        var single = game
        try single.send(.advanceTime(to: end))
        try restored.send(.advanceTime(to: end))
        let offline = try game.sleep(Int64(end.elapsedSeconds - game.now.elapsedSeconds))
        #expect(single.state == ticks.state)
        #expect(restored.state == ticks.state)
        #expect(offline.state == ticks.state)
        #expect(ticks.state.markets[vesta]?.listings[water] == projected.listings[water])
        // The watch fired once, after the deadline, on every clock.
        let fired = ticks.state.orders.entries.filter { $0.signal != nil }
        #expect(fired.count == 1 && fired.allSatisfy { $0.date > signed.dueAt })
        #expect(ticks.state.orders.watches.isEmpty)
    }

    /// Older through freight and dock trades share one commodity. The units
    /// that arrived are the oldest lots, so every release order, later
    /// purchase and removal keeps the arrival count and its FIFO cost.
    @Test func arrivalCargoKeepsItsProvenanceAmongSignedAndNewLots() throws {
        var game = try OrderTestRun.pipit()
        try game.swap(to: mule)
        let signed = try game.signCoolant(extra: 2)
        let carried = try game.boarded.basis(of: water, quantity: 2)
        // A standing water job from Mars, signed later at that dock.
        let lane = FreightLane("Arcadia return water", id: FreightLaneID(rawValue: "test.arcadia-water"), from: mars, to: ceres,
                               cargo: water, quantity: 3, payment: 90, days: 80, earlyDays: 60, earlyBonus: 0,
                               priorityDays: 40, priorityBonus: 0)
        game.catalog.freightLanes.append(lane)
        try game.fuel(for: mars)
        try game.send(.depart(destination: mars, burnProfile: .economy, ship: game.ship))
        try game.land()
        func receipt(_ run: OrderTestRun) throws -> VoyageReceipt {
            try #require(run.state.ledger.voyages.first { $0.journey.ship == run.ship })
        }
        func inbound(_ run: OrderTestRun) throws -> Int {
            run.state.unsoldArrival(try receipt(run), aboard: run.boarded)[water, default: 0]
        }
        #expect(try receipt(game).remaining[water] == 8 && inbound(game) == 2)
        try game.send(.buy(commodity: water, quantity: 1, station: mars, ship: game.ship))
        #expect(try inbound(game) == 2)
        if !game.state.board.offers.contains(where: { $0.lane.id == lane.id }) {
            game.state.board.offers.append(try #require(FreightOffer(lane: lane, time: game.now)))
        }
        let local = try game.state.consign(try game.job(lane.id).id, ship: game.ship, catalog: game.catalog)
        // The two arrival units and the one bought here are signed to Ceres.
        #expect(local.basis.quantity == 3 && game.boarded.freeCargo[water, default: 0] == 0)
        #expect(try inbound(game) == 0)
        #expect(try game.reloaded() == game.state)
        let trips = game.state.ledger.paidTrips

        // Release the older job first: its six are arrival cargo again.
        var older = game
        _ = try older.state.releaseConsignment(signed.id)
        #expect(try inbound(older) == 6)
        #expect(try older.reloaded() == older.state)
        try older.send(.buy(commodity: water, quantity: 2, station: mars, ship: older.ship))
        #expect(try inbound(older) == 6 && older.boarded.freeCargo[water] == 8)
        try older.send(.sell(commodity: water, quantity: 7, station: mars, ship: older.ship))
        let sale = try #require(receipt(older).sales.last)
        // Six inbound units at their carried cost; the seventh is a port trade.
        #expect(sale.basis.quantity == 6 && sale.basis.cost == signed.basis.cost && sale.proceeds > 0)
        #expect(older.state.ledger.paidTrips == trips + 1)
        #expect(try inbound(older) == 0 && receipt(older).remaining[water] == 2)
        try older.send(.sell(commodity: water, quantity: 1, station: mars, ship: older.ship))
        #expect(try receipt(older).sales.count == 1 && older.state.ledger.paidTrips == trips + 1)
        #expect(older.boarded.signedQuantity(local.id) == 3)
        // Releasing the local job afterwards frees no more inbound units.
        _ = try older.state.releaseConsignment(local.id)
        #expect(try inbound(older) == 2 && older.boarded.freeCargo[water] == 3)
        try older.send(.surrender(commodity: water, quantity: 3, station: mars, ship: older.ship))
        #expect(try receipt(older).remaining[water] == nil && older.state.ledger.paidTrips == trips + 1)

        // Release the local job first: only the two free arrival units return.
        var newer = game
        _ = try newer.state.releaseConsignment(local.id)
        #expect(try inbound(newer) == 2 && newer.boarded.freeCargo[water] == 3)
        // Surrendering two free units takes the arrival ones, at their own cost.
        try newer.send(.surrender(commodity: water, quantity: 2, station: mars, ship: newer.ship))
        let given = try #require(receipt(newer).sales.last)
        #expect(given.basis.quantity == 2 && given.basis.cost == carried.cost && given.proceeds == 0)
        #expect(newer.state.ledger.paidTrips == trips && newer.boarded.freeCargo[water] == 1)
        #expect(try inbound(newer) == 0)
        _ = try newer.state.releaseConsignment(signed.id)
        #expect(try inbound(newer) == 6)
        // Parking, boarding and a reload keep the count with the hull.
        try newer.send(.park(ship: newer.ship))
        try newer.send(.board(ship: signed.ship))
        newer.state = try newer.reloaded()
        #expect(try inbound(newer) == 6)
        try newer.send(.sell(commodity: water, quantity: 7, station: mars, ship: newer.ship))
        #expect(try receipt(newer).sales.last?.basis.quantity == 6)
        #expect(newer.state.ledger.paidTrips == trips + 1)
        #expect(newer.boarded.cargo[water, default: 0] == 0)
    }

    @Test func restoreRejectsClosedOrDuplicatedJobsAndBadTerms() throws {
        var game = try OrderTestRun.pipit()
        let signed = try game.signCoolant(extra: 1)
        let base = game.state
        func rejects(_ change: (inout GameState) throws -> Void, _ location: SourceLocation = #_sourceLocation) rethrows {
            var copy = base
            try change(&copy)
            // Rejected by the custody check itself, not by an unrelated rule.
            let error = #expect(throws: CommandRejection.self, sourceLocation: location) { try copy.restored(in: game.catalog) }
            #expect(error?.message == "Signed through freight and the hold disagree.", sourceLocation: location)
        }
        // A live job that already has an outcome of any kind cannot come back.
        for kind in [ConsignmentOutcome.Kind.released, .lapsed, .refused, .delivered] {
            rejects { state in
                state.consignmentOutcomes = [.init(id: signed.id, ship: game.ship, kind: kind, at: game.now,
                                                   payment: kind == .delivered ? 920 : 0)]
            }
        }
        // The signed posting cannot be open on the board.
        rejects { $0.board.offers.append(signed.offer) }
        // Nor can a saved standing order run the hull that carries it.
        let standing = StandingOrders(home: ceres, trips: 3, maximumSpend: 1_000, cashReserve: 200,
                                      fuelReserve: 2, minimumNet: 20, waitDays: 30, service: true)
        rejects { $0.orders.active = OrderRun(ship: game.ship, issued: game.now, instruction: .standing(standing)) }
        // Terms and dates must match what was signed.
        let wrong = CargoBasis(commodity: water, quantity: 6, cost: signed.basis.cost + 1,
                               openingQuantity: signed.basis.openingQuantity, openingCost: signed.basis.openingCost)
        for twin in [
            Consignment(offer: signed.offer, ship: game.ship, signedAt: signed.signedAt, basis: wrong),
            Consignment(offer: signed.offer, ship: game.ship, signedAt: game.now.addingDays(1), basis: signed.basis),
            Consignment(offer: signed.offer, ship: game.ship, signedAt: .zero, basis: signed.basis),
        ] {
            try #require(twin != signed)
            rejects { $0.player.ownedShips[game.ship]?.consignments = [twin] }
        }
        // The outcome log itself: payments, dates and duplicates.
        let stranger = ConsignmentID(rawValue: "board:quiet.coolant:1")
        let bad: [[ConsignmentOutcome]] = [
            [.init(id: stranger, ship: game.ship, kind: .delivered, at: game.now, payment: 0)],
            [.init(id: stranger, ship: game.ship, kind: .released, at: game.now, payment: 5)],
            [.init(id: stranger, ship: game.ship, kind: .lapsed, at: game.now.addingDays(1), payment: 0)],
            Array(repeating: .init(id: stranger, ship: game.ship, kind: .released, at: game.now, payment: 0), count: 2),
        ]
        for log in bad { rejects { $0.consignmentOutcomes = log } }
        // An expired job on a docked hull.
        rejects { $0.currentTime = signed.dueAt.addingDays(1) }
        // A closed posting that reappears on the board is refused at signing too.
        var closed = game
        _ = try closed.state.releaseConsignment(signed.id)
        closed.state.board.offers.append(signed.offer)
        #expect(throws: CommandRejection.self) { try closed.state.consign(signed.offer.id, ship: closed.ship, catalog: closed.catalog) }
        #expect(throws: CommandRejection.self) { try closed.state.restored(in: closed.catalog) }

        // A later balance patch keeps the frozen terms and still loads.
        var patched = game.catalog
        let index = try #require(patched.freightLanes.firstIndex { $0.id == coolant })
        let old = patched.freightLanes[index]
        patched.freightLanes[index] = FreightLane(old.name, id: old.id, from: old.origin, to: old.destination,
                                                  cargo: old.commodity, quantity: old.quantity, payment: old.payment * 2,
                                                  days: old.days, earlyDays: old.earlyDays, earlyBonus: old.earlyBonus,
                                                  priorityDays: old.priorityDays, priorityBonus: old.priorityBonus)
        let loaded = try base.restored(in: patched)
        #expect(loaded.consignments == [signed] && loaded.consignments.first?.offer.lane.payment == old.payment)
        #expect(try base.restored(in: game.catalog) == base)
        // A retired lane, or one re-issued on another route, never strands
        // the signed job: it settles on the terms it was signed on.
        var retired = game.catalog
        retired.freightLanes.remove(at: index)
        #expect(try base.restored(in: retired).consignments == [signed])
        var moved = game.catalog
        moved.freightLanes[index] = FreightLane(old.name, id: old.id, from: mars, to: old.destination,
                                                cargo: old.commodity, quantity: old.quantity, payment: old.payment,
                                                days: old.days, earlyDays: old.earlyDays, earlyBonus: old.earlyBonus,
                                                priorityDays: old.priorityDays, priorityBonus: old.priorityBonus)
        #expect(try base.restored(in: moved).consignments == [signed])
    }

    @Test func explicitRoutesCarrySignedFreightButStandingOrdersNever() throws {
        var game = try OrderTestRun.pipit()
        let signed = try game.signCoolant()
        let standing = StandingOrders(home: ceres, trips: 3, maximumSpend: 1_000, cashReserve: 200,
                                      fuelReserve: 2, minimumNet: 20, waitDays: 30, service: true)
        game.reject(.schedule(.standing(standing), ship: game.ship))
        // A route whose leg lands after the deadline is refused at approval.
        var late = game
        try late.send(.advanceTime(to: .zero.addingDays(186)))
        try late.fuel(for: vesta)
        let tooLate = ScheduledLeg(origin: ceres, destination: vesta, burn: .economy, departure: late.now,
                                   latestDeparture: late.now, maximumSpend: 0)
        let refused = #expect(throws: CommandRejection.self) { try late.send(.schedule(.route([tooLate]), ship: late.ship)) }
        #expect(refused?.reason == .deadlineMissed)
        // A one-leg prefix to Mars carries the signed water and leaves it signed.
        let leg = ScheduledLeg(origin: ceres, destination: mars, burn: .economy, departure: game.now,
                               latestDeparture: game.now.addingDays(5), maximumSpend: 500)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(flight.destination == mars && game.boarded.signedQuantity(signed.id) == 6)
        // Cancelling the remaining orders never revokes the signature.
        try game.send(.cancelOrders)
        #expect(game.boarded.consignments == [signed])
        try game.land()
        #expect(game.boarded.consignments == [signed] && game.state.ledger.latest?.deliveryPayment == 0)
        #expect(try game.reloaded() == game.state)
    }

    @Test func ordersSignThroughWorkOnlyWhenTheirLegsDeliverIt() throws {
        var game = try OrderTestRun.pipit()
        let job = try game.coolantJob
        let price = try game.state.pricing(at: ceres, for: water, catalog: game.catalog)
        let buy = PurchaseLimit(item: water, quantity: 4, unitCeiling: (price.ask ?? 100) * 2)
        // Signed at Ceres, but this prefix stops at Mars: not approved.
        let prefix = ScheduledLeg(origin: ceres, destination: mars, burn: .economy, departure: game.now,
                                  latestDeparture: game.now, purchases: [buy], maximumSpend: 800, through: [job])
        let undelivered = #expect(throws: CommandRejection.self) { try game.send(.schedule(.route([prefix]), ship: game.ship)) }
        #expect(undelivered?.message.contains("not delivered") == true)
        #expect(game.state.board.offers.contains(job) && game.boarded.consignments.isEmpty)
        // Direct-only work cannot be added as through work.
        let charter = try #require(game.state.board.offers.first { $0.lane.passenger != nil && $0.origin == ceres })
        var direct = prefix
        direct.through = [charter]
        game.reject(.schedule(.route([direct]), ship: game.ship))
    }
}
