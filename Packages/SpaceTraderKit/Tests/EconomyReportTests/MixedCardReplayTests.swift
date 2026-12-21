import Foundation
import GameContent
import GameCore
import OrbitalMechanics
import Testing
@testable import EconomyReport

/// The probe flies the Ledger's job-and-party cards as the one selection
/// they are: the job, the parties and the card's own spare-cargo choice.
/// Own Name, world seed 1, docks at Mars for trip 2 with an empty 16-unit
/// hold, one seat and a Belt spares job whose best card carries a party.
/// The premises are `#require`d, so a content change fails loudly here.
struct MixedCardReplayTests {
    private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

    private func atMars() throws -> Playthrough {
        var (career, _) = try launchCareer(origin: .ownName, seed: 1, demand: nil)
        try career.maintain(track: .freight, reserve: 1_150)
        try #require(career.state.player.currentStation == mars && career.state.player.boardedShip?.cargo.isEmpty == true)
        return career
    }

    private func advice(_ career: Playthrough) -> OnwardAdvice {
        let desk = FreightDesk(state: career.state, catalog: career.catalog, planner: planner)
        return desk.onward(using: desk.jobs, mixed: true)
    }

    private func aboard(_ career: Playthrough, _ item: CommodityID) -> Int {
        career.state.player.ownedShips[career.ship]?.cargo[item] ?? 0
    }

    /// Fly `plan` through the probe and check the receipt delivered the
    /// job, carried the parties and landed where the card said.
    @discardableResult
    private func fly(_ career: inout Playthrough, _ plan: LoadPlan) throws -> VoyageReceipt {
        let job = try #require(plan.offer), cabin = try #require(plan.cabin)
        let trips = career.state.ledger.paidTrips
        try career.execute(plan)
        let receipt = try #require(career.state.ledger.latest)
        #expect(career.state.ledger.paidTrips == trips + 1)
        #expect(career.state.player.currentStation == plan.destination)
        #expect(receipt.manifest.contract == job && receipt.deliveredContract)
        #expect(receipt.manifest.passengers?.booking == cabin && receipt.passengerFare > 0)
        return receipt
    }

    @Test func theFirstMixedCardFliesItsJobAndPartiesTogether() throws {
        var career = try atMars()
        let card = try #require(advice(career).shortlist(.daily).first)
        try #require(card.work == .mixed && card.plan.waitSeconds == 0 && card.plan.spareCargo == .keep)
        let receipt = try fly(&career, card.plan)
        // Signed pay, fares, fuel and fees exactly as quoted; nothing left.
        #expect(receipt.manifest == card.plan.forecast.manifest)
        #expect(receipt.realizedNet == card.plan.forecast.net)
        #expect(career.state.player.boardedShip?.cargo.isEmpty == true)
    }

    @Test func spareStockStaysAboardOrSellsAsTheMixedCardSays() throws {
        var career = try atMars()
        // Two units of a one-unit good the job does not haul. The spares
        // job no longer fits; the stores job takes the next shift's party,
        // so both cards fly as approved orders.
        let spare = CommodityID(rawValue: "commodity.ore")
        try career.send(.buy(commodity: spare, quantity: 2, station: mars, ship: career.ship))
        let mixed = advice(career).ranked(.daily).filter { $0.work == .mixed && $0.plan.offer?.commodity != spare }
        let keeps = try #require(mixed.first { $0.plan.spareCargo == .keep })
        let sells = try #require(mixed.first {
            $0.plan.spareCargo == .sell && $0.plan.offer == keeps.plan.offer && $0.plan.cabin == keeps.plan.cabin
        })
        try #require(keeps.plan.waitSeconds > 0 && sells.plan.waitSeconds > 0)
        #expect(keeps.kept[spare] == 2 && keeps.plan.plannedSale[spare] == 0)
        #expect(sells.kept[spare] == nil && sells.plan.plannedSale[spare] == 2)

        func sold(_ receipt: VoyageReceipt) -> Int {
            receipt.sales.filter { $0.basis.commodity == spare }.reduce(0) { $0 + $1.basis.quantity }
        }
        var kept = career
        let held = try fly(&kept, keeps.plan)
        let heldDrift = try #require(purchaseDrift(held.manifest, from: keeps.plan.forecast.manifest))
        #expect(held.realizedNet == keeps.plan.forecast.net - heldDrift)
        #expect(sold(held) == 0 && aboard(kept, spare) == 2)

        var sale = career
        let receipt = try fly(&sale, sells.plan)
        let drift = try #require(purchaseDrift(receipt.manifest, from: sells.plan.forecast.manifest))
        #expect(receipt.realizedNet == sells.plan.forecast.net - drift)
        #expect(sold(receipt) == 2 && aboard(sale, spare) == 0)
    }

    @Test func partiesBookedForTheNextShiftFlyAsApprovedOrders() throws {
        // Follow the daily first card until it waits for a later shift.
        var career = try atMars()
        var found: LoadPlan?
        for _ in 2...12 {
            try career.maintain(track: .freight, reserve: 1_150)
            let card = try #require(advice(career).shortlist(.daily).first?.plan)
            if card.offer != nil, card.cabin != nil, card.waitSeconds > 0 { found = card; break }
            try career.execute(card)
        }
        let plan = try #require(found)

        // By hand, the launch re-checks the cabin board at the new shift and
        // refuses the booking quoted before it: the Ledger approves orders.
        var hand = career
        let port = try #require(career.state.player.currentStation)
        for order in plan.purchases {
            try hand.send(.buy(commodity: order.commodity, quantity: order.quantity, station: port, ship: hand.ship))
        }
        try hand.send(.advanceTime(to: GameTime(elapsedSeconds: plan.forecast.quote.departureElapsedSeconds)))
        #expect {
            try hand.send(.departVoyage(VoyageSelection(plan: plan), ship: hand.ship))
        } throws: { error in
            guard case ProbeError.rejected(_, let rejection) = error else { return false }
            return rejection.reason == .offerUnavailable
        }

        // As orders: cargo bought at departure within the card's unit
        // limits, the job signed and the parties boarded then. Only the
        // cargo price may move from the quote, and the net moves with it.
        let receipt = try fly(&career, plan)
        let drift = try #require(purchaseDrift(receipt.manifest, from: plan.forecast.manifest))
        #expect(receipt.realizedNet == plan.forecast.net - drift)
        #expect(receipt.journey.departedAt.elapsedSeconds == plan.forecast.quote.departureElapsedSeconds)
        for order in plan.purchases {
            let paid = receipt.manifest.cargo.filter { $0.commodity == order.commodity }.reduce(0) { $0 + $1.cost }
            #expect(paid <= order.quantity * order.lastUnitPrice)
        }
    }

    @Test func onlyTheCargoPriceMayDriftFromAQuote() throws {
        var career = try atMars()
        let first = try #require(advice(career).shortlist(.daily).first?.plan)
        let one = try fly(&career, first)
        try career.maintain(track: .freight, reserve: 1_150)
        let second = try #require(advice(career).shortlist(.daily).first?.plan)
        let two = try fly(&career, second)
        #expect(purchaseDrift(one.manifest, from: one.manifest) == 0)
        // Another job, other parties or other goods are not a price drift.
        #expect(purchaseDrift(two.manifest, from: one.manifest) == nil)
    }
}
