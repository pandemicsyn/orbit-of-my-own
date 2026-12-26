import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let water = CommodityID(rawValue: "commodity.water")

struct TwoBuyerTests {
    private func fixture() throws -> (OrderTestRun, FreightOffer) {
        var game = try OrderTestRun(sellSpare: false, origin: .ownName)
        let model = try #require(game.catalog.hulls[ShipHullID(rawValue: "hull.mule")])
        game.state.player.ownedShips[game.ship] = model.stockShip(id: game.ship, serial: 1)
        let port = try #require(game.state.player.currentStation)
        try game.send(.buy(commodity: water, quantity: 2, station: port, ship: game.ship))
        let job = try #require(game.state.board.offers.first { $0.lane.id.rawValue == "arcadia-coolant" })
        return (game, job)
    }

    @Test func twoBuyersShareOnePurchaseAndSettleAcrossReload() throws {
        var (game, job) = try fixture()
        let before = game.state
        let plan = try #require(game.state.twoBuyerPlan(for: job, catalog: game.catalog, planner: planner))
        let first = plan.drops[0].offer, last = plan.drops[1].offer
        let total = first.quantity + last.quantity
        #expect(first.destination != last.destination && first.commodity == water && last.commodity == water)
        #expect(plan.itinerary.stops[0].purchases.map(\.quantity) == [total - 2])
        #expect(plan.load == total * game.catalog.commodities[water]!.cargoUnitsPerItem)
        #expect(game.state.canAdopt(plan, catalog: game.catalog, planner: planner))
        #expect(before == game.state)
        try game.send(.editVoyagePlan(plan.itinerary, ship: game.ship, revision: 0))
        #expect(game.state.player == before.player && game.state.board == before.board)
        #expect(!game.state.canAdopt(plan, catalog: game.catalog, planner: planner))
        for (index, drop) in plan.drops.enumerated() {
            let saved = try #require(game.state.voyagePlan(for: game.ship))
            try game.send(.flyVoyagePlan(ship: game.ship, revision: saved.revision))
            let flight = try #require(game.state.activeJourney)
            #expect(flight.manifest.contract == (index == 0 ? first : nil))
            #expect(game.state.player.boardedShip?.consignments.map(\.offer) == [last])
            #expect(drop.margin == drop.offer.dueAt.elapsedSeconds - flight.arrivesAt.elapsedSeconds)
            try game.send(.advanceTime(to: flight.arrivesAt))
            let receipt = try #require(game.state.ledger.latest)
            #expect(receipt.deliveryPayment == drop.payment && drop.payment > 0)
            if index == 0 {
                #expect(receipt.contractPayment == drop.payment && receipt.signedOnward[water] == last.quantity)
                #expect(game.state.player.boardedShip?.freeCargo[water, default: 0] == 0)
                game.reject(.sell(commodity: water, quantity: 1, station: first.destination, ship: game.ship))
                let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: game.state, catalog: game.catalog)
                let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
                game.state = try copy.state.restored(in: game.catalog)
            } else {
                #expect(receipt.throughPayment == drop.payment && receipt.contractPayment == 0)
            }
        }
        #expect(game.state.player.boardedShip?.consignments.isEmpty == true)
        #expect(game.state.ledger.completedJobs == before.ledger.completedJobs + 2)
        let receipts = game.state.ledger.voyages.prefix(2)
        #expect(receipts.reduce(0) { $0 + $1.realizedNet } == plan.combined.net)
        #expect(receipts.reduce(0) { $0 + $1.manifest.fuelValue } == plan.combined.fuel)
        #expect(game.now.elapsedSeconds - before.currentTime.elapsedSeconds == plan.combined.seconds)
    }

    @Test func rejectsDirectOnlyWorkAndImpossibleSecondBuyer() throws {
        var (game, job) = try fixture()
        let charter = try #require(game.state.board.offers.first { $0.lane.passenger != nil })
        #expect(game.state.twoBuyerPlan(for: charter, catalog: game.catalog, planner: planner) == nil)
        let other = try #require(game.state.board.offers.first { $0.lane.id.rawValue == "quiet.coolant" })
        let rush = FreightLane("Rush", id: FreightLaneID(rawValue: "test.rush"), from: job.origin, to: other.destination,
                               cargo: water, quantity: 6, payment: 700, days: 3, earlyDays: 2, earlyBonus: 0,
                               priorityDays: 1, priorityBonus: 0)
        game.catalog.freightLanes.append(rush)
        game.state.board.offers = [job, charter, try #require(FreightOffer(lane: rush, time: game.now))]
        #expect(game.state.twoBuyerPlan(for: job, catalog: game.catalog, planner: planner) == nil)

        game.state.board.offers = [job, other]
        let ship = try #require(game.state.player.boardedShip)
        let machinery = CommodityID(rawValue: "commodity.machinery")
        let size = try #require(game.catalog.commodities[machinery]?.cargoUnitsPerItem)
        let spare = (ship.cargoCapacity - job.quantity * game.catalog.commodities[water]!.cargoUnitsPerItem) / size
        game.state.player.ownedShips[game.ship]?.lots.append(CargoLot(commodity: machinery, quantity: spare, unitCost: 1))
        #expect(game.state.twoBuyerPlan(for: job, catalog: game.catalog, planner: planner) == nil)
    }

    @Test func staleOrUnfundedPairIsRefused() throws {
        var (game, job) = try fixture()
        let plan = try #require(game.state.twoBuyerPlan(for: job, catalog: game.catalog, planner: planner))
        var stale = game.state
        stale.board.offers.removeAll { $0 != job }
        #expect(!stale.canAdopt(plan, catalog: game.catalog, planner: planner))
        #expect(stale.twoBuyerPlan(for: job, catalog: game.catalog, planner: planner) == nil)
        game.state.player.credits = 0
        #expect(!game.state.canAdopt(plan, catalog: game.catalog, planner: planner))
        #expect(game.state.twoBuyerPlan(for: job, catalog: game.catalog, planner: planner) == nil)
    }
}
