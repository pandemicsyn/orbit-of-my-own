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

/// Beta 22 playtest: seed 31, the young captain's Pipit at Ceres on day 12.
/// Six water for Quiet Works at Vesta, due day 190, carried by way of Mars.
private extension OrderTestRun {
    static func pipit() throws -> OrderTestRun {
        try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
    }

    var coolantJob: FreightOffer {
        get throws { try #require(state.board.offers.first { $0.lane.id == coolant && $0.commission == nil && $0.eventID == nil }) }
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
        // Without the cargo aboard nothing is signed and nothing is bought.
        let job = try game.coolantJob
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
        let marsWater = game.state.markets[mars]?.listings[water]
        try game.land()
        let leg = try #require(game.state.ledger.latest)
        // The first leg pays its own fares only. The freight is still signed.
        #expect(leg.freightPayment == 0 && game.state.ledger.completedJobs == jobs)
        #expect(game.boarded.consignments == [signed] && game.boarded.signedQuantity(signed.id) == 6)
        #expect(game.state.markets[mars]?.listings[water]?.stockMilli ?? 0 >= 0 && marsWater != nil)
        #expect(try game.state.arrivalBids(catalog: game.catalog).allSatisfy { $0.basis.commodity != water })
        game.reject(.sell(commodity: water, quantity: 1, station: mars, ship: game.ship))
        game.reject(.surrender(commodity: water, quantity: 1, station: mars, ship: game.ship))
        #expect(game.state.warehouseHolds.reserved(for: water, at: vesta, catalog: game.catalog) == 6)
        #expect(try game.reloaded() == game.state)
        // Wait at Mars for a few days: the hold and the tags stay put.
        try game.send(.advanceTime(to: game.now.addingDays(5)))
        #expect(game.boarded.signedQuantity(signed.id) == 6)
        let afterMars = game.state.player.credits

        try game.fuel(for: vesta)
        try game.send(.depart(destination: vesta, burnProfile: .economy, ship: game.ship))
        let final = try #require(game.state.activeJourney)
        #expect(final.arrivesAt <= signed.dueAt)
        #expect(try game.reloaded() == game.state)
        try game.land()
        let stock = try #require(game.state.markets[vesta]?.listings[water]?.stockMilli)
        let landed = game.state.player.credits

        let delivered = try game.state.deliverConsignments(aboard: game.ship, catalog: game.catalog)
        let payment = try #require(signed.offer.terms(at: final.arrivesAt)?.payout)
        #expect(delivered.count == 1 && delivered.first?.1.proceeds == payment)
        #expect(game.state.player.credits == landed + payment)
        #expect(game.state.ledger.completedJobs == jobs + 1)
        #expect(game.state.markets[vesta]?.listings[water]?.stockMilli == stock + 6_000)
        #expect(game.boarded.consignments.isEmpty && game.boarded.cargo[water, default: 0] == 0)
        #expect(game.state.outcome(of: signed.id)?.kind == .delivered)
        #expect(game.state.warehouseHolds.reserved(for: water, at: vesta, catalog: game.catalog) == 0)
        #expect(afterMars >= cash - 10_000)
        // A second call, a reload or a re-signing cannot pay again.
        #expect(try game.state.deliverConsignments(aboard: game.ship, catalog: game.catalog).isEmpty)
        #expect(game.state.player.credits == landed + payment)
        #expect(try game.reloaded() == game.state)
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
        // The offline reconciler reaches the same state as the foreground clock.
        let offline = try game.sleep(Int64(after.elapsedSeconds - game.now.elapsedSeconds))
        if offline.state.currentTime == after { #expect(offline.state == ticks.state) }
    }

    @Test func aJobThatLapsesInFlightKeepsItsTagsUntilTheShipDocks() throws {
        var game = try OrderTestRun.pipit()
        let signed = try game.signCoolant()
        try game.send(.advanceTime(to: .zero.addingDays(180)))
        try game.fuel(for: mars)
        try game.send(.depart(destination: mars, burnProfile: .economy, ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(flight.arrivesAt > signed.dueAt)
        try game.send(.advanceTime(to: signed.dueAt.addingDays(1)))
        // The buyer's room is released at the deadline; the sealed hold is not touched.
        #expect(game.state.warehouseHolds.reserved(for: water, at: vesta, catalog: game.catalog) == 0)
        #expect(game.boarded.signedQuantity(signed.id) == 6)
        #expect(try game.reloaded() == game.state)
        try game.land()
        #expect(game.boarded.consignments.isEmpty && game.boarded.freeCargo[water] == 6)
        #expect(game.state.outcome(of: signed.id)?.kind == .lapsed)
        #expect(try game.reloaded() == game.state)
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
}
