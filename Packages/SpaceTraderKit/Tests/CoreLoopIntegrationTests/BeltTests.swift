import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let water = CommodityID(rawValue: "commodity.water")

private extension OrderTestRun {
    func tender(_ sell: Bool = false, burn: BurnProfile = .economy) -> BeltForecast {
        planner.beltForecast(from: state, catalog: catalog, sellAtClaim: sell, burn: burn)
    }

    func lease() throws -> BeltClaim { try #require(state.beltClaim(in: catalog)) }
}

struct BeltTests {
    @Test func paidClaimWorkEarnsTheOreEndorsementOnTheThirdReturn() throws {
        var game = try OrderTestRun(sellSpare: false)
        let massif = try #require(game.catalog.hulls[.init(rawValue: "hull.massif")])
        for number in 1...3 {
            let claim = try game.lease()
            if game.now < claim.nextRequest { try game.send(.advanceTime(to: claim.nextRequest)) }
            let shift = try #require(game.tender().shift)
            let away = try game.send(.startBeltShift(shift))
            #expect(away.report.qualifications.isEmpty)
            let docked = try game.send(.advanceTime(to: shift.arrival))
            #expect(game.state.qualifyingRuns(.bulkOre, in: game.catalog) == number)
            #expect(docked.report.qualifications == (number == 3 ? [.endorsement(.bulkOre)] : []))
        }
        let restored = try game.sleep(0).state
        let status = restored.rating(for: massif, in: game.catalog)
        #expect(!status.qualified && status.trainingRemaining == 0 && status.tripsRemaining == 197)
    }

    @Test(arguments: CaptainOrigin.allCases)
    func aNewCaptainCanMakeItHomeAndSellTheShare(_ origin: CaptainOrigin) throws {
        var game = try OrderTestRun(sellSpare: false, origin: origin)
        let original = game.state
        let region = try #require(game.catalog.belt)
        let preview = game.tender()
        let run = try #require(preview.shift)
        #expect(game.state == original)
        #expect(run.foodBought > 0 && run.machineryBought == 0)
        #expect(run.keptOre == 4 && run.fuelBought == 0)
        #expect(run.outFuel >= 1 && run.homeFuel >= 1)
        let booked = try game.send(.startBeltShift(run))
        #expect(booked.result == .accepted(.shiftStarted(run)))
        #expect(game.state.isTravelling && game.state.player.currentStation == nil)
        #expect(game.state.bookedArrival == run.arrival)
        #expect(game.state.player.credits == original.player.credits - run.spend)
        #expect(game.state.player.boardedShip?.fuel == run.fuelRemaining)
        #expect(game.state.player.boardedShip?.cargo[region.food] == 1)
        #expect(game.state.markets[region.hub]?.listings[region.food]?.stock == 37)
        #expect(game.state.markets[region.hub]?.listings[region.machinery] == original.markets[region.hub]?.listings[region.machinery])
        game.reject(.park(ship: game.ship))
        game.reject(.startBeltShift(run))
        game.reject(.buy(commodity: region.food, quantity: 1, station: region.hub, ship: game.ship))
        game.reject(.depart(destination: region.buyer, burnProfile: .economy, ship: game.ship))
        let offline = try game.sleep()
        #expect(offline.state.currentTime == run.arrival)
        #expect(offline.events.count == 1)
        try game.send(.advanceTime(to: run.handoff))
        #expect(game.state.player.boardedShip?.cargo == [water: 2])
        #expect(try game.sleep(0).state == game.state)
        try game.send(.advanceTime(to: run.loaded))
        #expect(game.state.player.boardedShip?.cargo[region.ore] == run.keptOre)
        #expect(try game.sleep(0).state == game.state)
        #expect(game.state.ledger.paidTrips == 0)
        let event = try game.send(.advanceTime(to: run.arrival))
        #expect(game.state.ledger.paidTrips == 1 && game.state.ledger.completedJobs == 0)
        let receipt = try #require(game.state.beltReceipts.first)
        #expect(event.events == [.shiftReturned(receipt)])
        #expect(receipt.shift == run)
        #expect(game.state == offline.state)
        #expect(game.state.player.boardedShip?.record.captain.voyages == 1)
        #expect(game.state.player.boardedShip?.record.captain.net == run.net)
        #expect(game.state.player.currentStation == region.hub)
        #expect(game.state.player.credits == original.player.credits - run.spend + run.proceeds)
        #expect(game.state.ledger.cash.change == original.ledger.cash.change + run.proceeds - run.spend)
        #expect(game.state.player.boardedShip?.record.captain.net == run.net)
        #expect(game.state.board.postedAt == original.board.postedAt)
        #expect(try game.sleep(0).events.isEmpty)
        #expect(try game.send(.advanceTime(to: run.arrival)).events.isEmpty)
        #expect(game.state.ledger.paidTrips == 1)
        #expect(game.tender().shift == nil)
        game.reject(.startBeltShift(run))
        let sale = try game.send(.sell(commodity: region.ore, quantity: run.keptOre, station: region.hub, ship: game.ship))
        #expect(sale.result == .accepted(.sold(commodity: region.ore, quantity: run.keptOre, totalCredits: preview.hubBid!)))
    }

    @Test func lockedFuelAndPurchaseCeilingsAreAtomic() throws {
        var game = try OrderTestRun()
        let id = game.ship
        game.state.player.ownedShips[id]?.fuel = 0
        let run = try #require(game.tender().shift)
        #expect(run.fuelBought == run.fuel && run.fuelRemaining == 0)
        #expect(run.machineryBought > 0)
        game.state.player.credits = run.spend - 1
        game.reject(.startBeltShift(run))
        #expect(game.tender().issue?.reason == .insufficientCredits)
        game.state.ledger.cash.service += game.state.captain!.openingBalance + game.state.ledger.cash.change - run.spend
        game.state.player.credits = run.spend
        try game.send(.startBeltShift(run))
        #expect(game.state.player.credits == 0)
        try game.send(.setPaused(true))
        #expect(try game.sleep().state == game.state)
        try game.send(.setPaused(false))
        let back = try game.sleep().state
        #expect(back.player.currentStation == run.hub && back.player.boardedShip?.fuel == 0)
        #expect(back.player.credits == run.proceeds)
        #expect(back.ledger.cash.propellant == run.fuelValue)
    }

    @Test func staleTermsFullHoldsAndMissingSupplyAreRejected() throws {
        var game = try OrderTestRun(sellSpare: false)
        let run = try #require(game.tender().shift)
        let region = try #require(game.catalog.belt)
        try game.send(.advanceTime(to: game.now.addingDays(1)))
        game.reject(.startBeltShift(run))
        let empty = game
        try game.send(.buy(commodity: water, quantity: 8, station: run.hub, ship: game.ship))
        #expect(game.tender().issue?.reason == .cargoFull)
        game = empty
        game.state.markets[run.hub]?.listings[region.food] = MarketListing(stock: 0)
        #expect(game.tender().issue?.reason == .insufficientStock)
        game.reject(.startBeltShift(run))
        game = empty
        try game.send(.park(ship: game.ship))
        #expect(game.tender().issue?.reason == .wrongStation)
    }

    @Test func reliefRestartsExtractionAndDepletesTheLease() throws {
        var game = try OrderTestRun(sellSpare: false)
        try game.send(.advanceTime(to: .zero.addingDays(25)))
        var missed = game
        #expect(try game.lease().isSlow)
        let run = try #require(game.tender().shift)
        try game.send(.startBeltShift(run))
        let later = run.arrival.addingDays(14)
        try game.send(.advanceTime(to: later))
        try missed.send(.advanceTime(to: later))
        let active = try game.lease()
        let idle = try missed.lease()
        #expect(!active.isSlow && idle.isSlow)
        #expect(active.remaining + run.oreCount < idle.remaining)
        for _ in 0..<4 {
            let lease = try game.lease()
            if !lease.accepting { break }
            try game.send(.advanceTime(to: lease.nextRequest))
            guard let shift = game.tender().shift else { break }
            try game.send(.startBeltShift(shift))
            try game.send(.advanceTime(to: shift.arrival))
        }
        let final = try game.lease()
        #expect(final.depleted && game.tender().shift == nil)
        try game.send(.advanceTime(to: final.closes))
        let next = try game.lease()
        #expect(next.site.name == final.nextSite.name && next.remaining == next.site.ore)
    }

    @Test func claimClosureAndBuyerDepartureCannotRewriteSignedTerms() throws {
        var game = try OrderTestRun(sellSpare: false, seed: 0)
        let old = try game.lease()
        try game.send(.advanceTime(to: old.closes.addingDays(-1)))
        let run = try #require(game.tender().shift)
        try game.send(.startBeltShift(run))
        try game.send(.advanceTime(to: old.closes))
        #expect(try game.lease().cycle == old.cycle + 1)
        game.state = try game.sleep().state
        #expect(game.state.beltReceipts.first?.shift == run)
        try game.send(.advanceTime(to: old.closes.addingDays(83)))
        let peak = try game.lease()
        let sale = try #require(game.tender(true).shift)
        #expect(peak.rushEnds != nil && sale.keptOre == 0)
        #expect(sale.oreCount > peak.site.share)
        let before = game.state.player.credits
        try game.send(.startBeltShift(sale))
        game.state = try game.sleep().state
        #expect(try game.lease().rushEnds == nil)
        #expect(game.state.player.credits == before + sale.proceeds - sale.spend)
        #expect(game.state.player.boardedShip?.cargo[run.ore] == run.keptOre)
        #expect(game.state.ledger.cash.spotSales == sale.oreCount * (peak.buyerPrice ?? 0))
    }

    @Test func aWaitingItineraryProtectsTheApprovedDeparture() throws {
        var game = try OrderTestRun(sellSpare: false)
        let tender = try #require(game.tender().shift)
        var early = try game.first(wait: 3)
        early.maximumSpend = 1_400
        early.purchases[0].unitCeiling = 100
        try game.send(.schedule(.route([early]), ship: game.ship))
        #expect(game.tender().issue?.reason == .deadlineMissed)
        game.reject(.startBeltShift(tender))
        try game.send(.cancelOrders)
        var scheduled = early
        scheduled.departure = tender.arrival
        try game.send(.schedule(.route([scheduled]), ship: game.ship))
        let approved = try #require(game.tender().shift)
        try game.send(.startBeltShift(approved))
        let booked = game
        let overnight = try game.sleep()
        try game.send(.advanceTime(to: scheduled.departure))
        #expect(game.state.beltFlight == nil)
        #expect(game.state.activeJourney?.departedAt == tender.arrival)
        #expect(game.state.activeJourney?.manifest.contract == scheduled.offer)
        try game.send(.advanceTime(to: scheduled.departure.addingDays(2_000)))
        #expect(game.state == overnight.state)
        #expect(game.state.isPaused && game.state.ledger.completedJobs == 1)
        #expect(overnight.events.count == 2)
        #expect(game.state.beltReceipts.count == 1)
        var cancel = booked
        try cancel.send(.cancelOrders)
        let returned = try cancel.sleep().state
        #expect(returned.player.currentStation == tender.hub && returned.beltReceipts.count == 1)
    }

    @Test func aLoadedBurnAndTheActualMarsReceiptAgree() throws {
        var game = try OrderTestRun(sellSpare: false)
        let value = game.tender()
        let shift = try #require(value.shift)
        let after = try #require(value.afterShift)
        #expect(after.plan.offer?.lane.id == .arcadiaCoolant)
        let sale = try #require(after.plan.forecast.manifest.forecastSales.first { $0.basis.commodity == shift.ore })
        #expect(sale.proceeds > (value.hubBid ?? Int.max))
        try game.send(.startBeltShift(shift))
        try game.send(.advanceTime(to: shift.arrival))
        let offer = try #require(after.plan.offer)
        for order in after.plan.purchases {
            try game.send(.buy(commodity: order.commodity, quantity: order.quantity, station: shift.hub, ship: game.ship))
        }
        #expect(game.catalog.cargoUnitsUsed(by: try #require(game.state.player.boardedShip)) == 24)
        try game.send(.signAndDepart(offer: offer.id, burnProfile: .economy, ship: game.ship))
        #expect(game.state.activeJourney?.arrivesAt == after.arrival)
        try game.send(.advanceTime(to: after.arrival))
        let receipt = try #require(game.state.ledger.latest)
        try game.send(.sellArrivalCargo(journey: receipt.id))
        #expect(shift.net + (game.state.ledger.latest?.realizedNet ?? 0) == after.net)
        #expect(game.state.player.boardedShip?.record.captain.net == after.net)
    }

    @Test func immediatePriorityAndAnEconomyDetourBothHaveAReasonToFly() throws {
        // At the same berth with the same lots, the decision can change
        // purely because an urgent bonus is lost during a supply shift.
        let game = try OrderTestRun()
        let economy = game.tender(burn: .economy)
        let express = game.tender(burn: .express)
        let leave = try #require(economy.direct)
        let stay = try #require(economy.afterShift)
        let priority = try #require(express.direct)
        let delayed = try #require(express.afterShift)
        #expect(stay.net > leave.net && stay.arrival > leave.arrival)
        #expect(priority.net > delayed.net && priority.arrival < delayed.arrival)
        #expect(priority.bonus == 310 && delayed.bonus == 130)
        #expect(priority.plan.offer?.id == delayed.plan.offer?.id)
        #expect(leave.plan.offer?.id == stay.plan.offer?.id)
    }

    @Test func returnCargoUsedOnAShiftCannotBeSoldOrChargedTwice() throws {
        var game = try OrderTestRun()
        let region = try #require(game.catalog.belt)
        let home = region.hub
        let mars = region.buyer
        try game.send(.depart(destination: mars, burnProfile: .economy, ship: game.ship))
        game.state = try game.sleep().state
        try game.send(.buy(commodity: region.machinery, quantity: 2, station: mars, ship: game.ship))
        let tank = try #require(game.state.player.boardedShip)
        try game.send(.refuel(units: tank.fuelCapacity - tank.fuel, station: mars, ship: game.ship))
        try game.send(.depart(destination: home, burnProfile: .economy, ship: game.ship))
        game.state = try game.sleep().state
        let inbound = try #require(game.state.ledger.latest)
        let shift = try #require(game.tender().shift)
        #expect(shift.machineryBought == 0)
        try game.send(.startBeltShift(shift))
        game.state = try game.sleep().state
        let prior = try #require(game.state.ledger.latest)
        #expect(prior.remaining[region.machinery] == 1)
        #expect(prior.carriedBasis == inbound.carriedBasis - shift.machinery.cost)
        #expect(prior.realizedNet == inbound.realizedNet)
        try game.send(.sellArrivalCargo(journey: prior.id))
        let sale = try #require(game.state.ledger.latest)
        #expect(sale.remaining.isEmpty && sale.carriedBasis == 0)
        #expect(game.state.player.boardedShip?.cargo[region.ore] == shift.keptOre)
        #expect(try game.sleep(0).state == game.state)
    }

    /// The last inbound unit handed to the crew leaves the receipt, so a
    /// unit bought at the hub later is a port trade, never arrival cargo.
    @Test func theLastInboundSupplyUnitLeavesTheReceipt() throws {
        var game = try OrderTestRun()
        let region = try #require(game.catalog.belt)
        let home = region.hub
        let mars = region.buyer
        try game.send(.depart(destination: mars, burnProfile: .economy, ship: game.ship))
        game.state = try game.sleep().state
        try game.send(.buy(commodity: region.machinery, quantity: 1, station: mars, ship: game.ship))
        let tank = try #require(game.state.player.boardedShip)
        try game.send(.refuel(units: tank.fuelCapacity - tank.fuel, station: mars, ship: game.ship))
        try game.send(.depart(destination: home, burnProfile: .economy, ship: game.ship))
        game.state = try game.sleep().state
        let inbound = try #require(game.state.ledger.latest)
        #expect(inbound.remaining[region.machinery] == 1)
        let shift = try #require(game.tender().shift)
        #expect(shift.machineryBought == 0)
        try game.send(.startBeltShift(shift))
        game.state = try game.sleep().state
        let prior = try #require(game.state.ledger.voyages.first { $0.id == inbound.id })
        #expect(prior.remaining[region.machinery] == nil)
        #expect(prior.carriedBasis == inbound.carriedBasis - shift.machinery.cost)
        let trips = game.state.ledger.paidTrips
        let sales = prior.sales
        try game.send(.buy(commodity: region.machinery, quantity: 1, station: home, ship: game.ship))
        try game.send(.sell(commodity: region.machinery, quantity: 1, station: home, ship: game.ship))
        #expect(game.state.ledger.voyages.first { $0.id == inbound.id }?.sales == sales)
        #expect(game.state.ledger.paidTrips == trips)
    }

    @Test func invalidManifestAndOverlappingReceiptsCannotResume() throws {
        var game = try OrderTestRun(sellSpare: false)
        let run = try #require(game.tender().shift)
        try game.send(.startBeltShift(run))
        let data = try JSONEncoder().encode(run)
        for (key, value) in [("oreCount", 99), ("outFuel", Int.max), ("fee", 12_000), ("buyerPrice", 31)] {
            var record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            record[key] = value
            let altered = try JSONSerialization.data(withJSONObject: record)
            var broken = game
            broken.state.beltFlight = try JSONDecoder().decode(BeltShift.self, from: altered)
            #expect(throws: OfflineReconciliationError.self) { try broken.sleep(0) }
        }
        game.state = try game.sleep().state
        let last = try #require(game.state.beltReceipts.first)
        game.state.beltReceipts = [last, last]
        #expect(throws: OfflineReconciliationError.self) { try game.sleep(0) }
    }

    @Test func anUnresuppliedCalendarSkipsStraightToTheCorrectClaim() throws {
        var game = try OrderTestRun(sellSpare: false)
        let lease = try game.lease()
        let last = game.now.addingDays(18_000)
        try game.send(.advanceTime(to: last))
        let remote = try game.lease()
        #expect(remote.cycle == lease.cycle + 100)
        #expect(remote.site == lease.nextSite)
        #expect(game.state.beltReceipts.isEmpty)
        #expect(try game.sleep(0).state.beltClaim(in: game.catalog) == remote)
    }
}
