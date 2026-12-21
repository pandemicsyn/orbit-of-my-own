import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let calculator = DeterministicTransferCalculator()
private let engine = CoreLoopCommandHandler(transferQuoting: calculator)
private let planner = GameTransferPlanner(transferQuoting: calculator)
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let water = CommodityID(rawValue: "commodity.water")
private let quietCoolant = FreightLaneID(rawValue: "quiet.coolant")

/// Beta 22 playtest: a single-seat Pipit at Ceres signs six water for
/// Vesta and takes a carry-on traveler bound for the same port.
private struct PipitVoyage {
    var run: OrderTestRun
    let job: FreightOffer
    let traveler: CabinReservation

    init(seed: UInt64 = 31) throws {
        let start = try OrderTestRun(origin: .ownName, seed: seed)
        #expect(start.state.player.boardedShip?.hull == .pipit)
        #expect(start.catalog.hulls[.pipit]?.passengerSeats == 1)
        job = try #require(start.state.board.offers.first { $0.lane.id == quietCoolant && $0.commission == nil })
        let offer = try #require(start.state.passengerOffers(catalog: start.catalog).first { $0.id == vesta })
        let solo = try #require(offer.parties.first { $0.seats == 1 && $0.baggage == 0 && $0.canBoard(at: start.now) })
        traveler = try #require(offer.reserving([solo.id]))
        run = start
    }

    var missing: Int { max(0, job.quantity - (run.state.player.boardedShip?.cargo[water] ?? 0)) }

    mutating func loadJobCargo() throws {
        if missing > 0 { try run.send(.buy(commodity: water, quantity: missing, station: ceres, ship: run.ship)) }
    }

    func selection(offer: Bool = true, cabin: Bool = true, keep: Bool = true, fuel: Int = 10_000,
                   burn: BurnProfile = .economy) -> VoyageSelection {
        VoyageSelection(destination: vesta, burn: burn, offer: offer ? job : nil, cabin: cabin ? traveler : nil,
                        keepSpareCargo: keep, maximumFuelCost: fuel)
    }

    func plan(_ selection: VoyageSelection, departing: GameTime? = nil, buying: [CommodityID: Int] = [:]) throws -> LoadPlan {
        try run.state.voyagePlan(selection, departing: departing, buying: buying, catalog: run.catalog, planner: planner)
    }
}

private extension OrderTestRun {
    /// The engine's reason for refusing a command, after checking that the
    /// refusal left every part of the state untouched.
    func reason(_ command: GameCommand, location: SourceLocation = #_sourceLocation) -> CommandRejectionReason? {
        reject(command, location: location)
        guard case .rejected(let issue) = engine.transition(for: command, from: state, catalog: catalog).result else { return nil }
        return issue
            .reason
    }
}

private func refusal(_ body: () throws -> Any) -> CommandRejection? {
    do { _ = try body(); return nil } catch { return error as? CommandRejection }
}

struct MixedManifestTests {
    @Test func aPipitFliesTheVestaWaterJobAndACarryOnTravelerAndSettlesEachOnce() throws {
        var voyage = try PipitVoyage()
        #expect(voyage.missing > 0)
        // The draft can price the purchase before any cash moves.
        let preview = try voyage.plan(voyage.selection(), buying: [water: voyage.missing])
        #expect(preview.purchases.map(\.quantity) == [voyage.missing])
        try voyage.loadJobCargo()
        let plan = try voyage.plan(voyage.selection(fuel: 0))
        let manifest = plan.forecast.manifest
        let quote = plan.forecast.quote
        let arrival = GameTime(elapsedSeconds: quote.arrivalElapsedSeconds)
        #expect(manifest.isCombined && manifest.contract == voyage.job && manifest.passengers?.booking == voyage.traveler)
        #expect(manifest.passengerCount == 1 && manifest.sealedUnits == 0)
        #expect(manifest.forecastContractPayment == voyage.job.payout(at: arrival))
        #expect(manifest.forecastFares == voyage.traveler.payout(at: arrival))
        #expect(manifest.forecastSpotProceeds == 0)
        #expect(manifest.forecastProceeds == manifest.forecastContractPayment + manifest.forecastFares)
        #expect(plan.forecast.net == manifest.forecastProceeds - manifest.forecastCostOfGoods - manifest.fuelValue)
        // The traveler adds mass to the same loaded burn.
        let alone = try voyage.plan(voyage.selection(cabin: false, fuel: 0))
        #expect(quote.fuelRequired >= alone.forecast.quote.fuelRequired)
        #expect(plan.forecast.net > alone.forecast.net)

        let before = voyage.run.state
        let command = GameCommand.departVoyage(VoyageSelection(plan: plan, maximumFuelCost: plan.forecast.topUpCost), ship: voyage.run.ship)
        try voyage.run.send(command)
        let flight = try #require(voyage.run.state.activeJourney)
        #expect(flight.manifest == manifest)
        #expect(voyage.run.state.player.credits == before.player.credits - plan.forecast.topUpCost)
        #expect(voyage.run.state.ledger.paidTrips == before.ledger.paidTrips)
        // A checkpoint mid-flight restores and validates the combined manifest.
        _ = try voyage.run.state.restored(in: voyage.run.catalog)
        let offline = try voyage.run.sleep()
        try voyage.run.send(.advanceTime(to: flight.arrivesAt))
        #expect(offline.state == voyage.run.state)

        let state = voyage.run.state
        let receipt = try #require(state.ledger.latest)
        #expect(receipt.id == flight.id && state.player.currentStation == vesta)
        #expect(!receipt.late && !receipt.contractLate && !receipt.passengersLate)
        #expect(receipt.deliveredContract)
        #expect(receipt.freightPayment == voyage.job.payout(at: flight.arrivesAt))
        #expect(receipt.passengerFare == voyage.traveler.payout(at: flight.arrivesAt))
        #expect(receipt.deliveryPayment == receipt.freightPayment + receipt.passengerFare)
        #expect(receipt.proceeds == receipt.deliveryPayment)
        #expect(receipt.realizedNet == plan.forecast.net)
        #expect(receipt.remaining.isEmpty && state.player.boardedShip?.cargo[water] == nil)
        #expect(state.player.credits == before.player.credits - plan.forecast.topUpCost + receipt.deliveryPayment)
        #expect(state.ledger.cash.deliveries == before.ledger.cash.deliveries + receipt.deliveryPayment)
        #expect(state.ledger.completedJobs == before.ledger.completedJobs + 1)
        #expect(state.ledger.passengerFlights == before.ledger.passengerFlights + 1)
        #expect(state.ledger.combinedFlights == 1)
        #expect(state.ledger.passengersCarried == before.ledger.passengersCarried + 1)
        #expect(state.ledger.passengerIncome == before.ledger.passengerIncome + receipt.passengerFare)
        // One crossing is one paid trip for the shipyard and refit counters.
        #expect(state.ledger.paidTrips == before.ledger.paidTrips + 1)
        #expect(state.ledger.serviceTrips == before.ledger.serviceTrips + 1)
        #expect(ArrivalReport(state: state, catalog: voyage.run.catalog)?.dueAt == voyage.traveler.dueAt)
        // Settlement happens once, through reloads and repeated ticks.
        try voyage.run.send(.advanceTime(to: flight.arrivesAt))
        #expect(voyage.run.state.ledger == state.ledger && voyage.run.state.player == state.player)
        #expect(try voyage.run.sleep().state.ledger == state.ledger)
        // The traveler cannot be booked again from the same shift.
        #expect(!state.ledger.voyages.compactMap(\.manifest.passengers).isEmpty)
    }

    @Test func contractOnlyAndCabinOnlySelectionsMatchTheExistingCommandsExactly() throws {
        var voyage = try PipitVoyage()
        try voyage.loadJobCargo()
        let ship = voyage.run.ship
        let state = voyage.run.state
        let catalog = voyage.run.catalog
        // Contract only: identical to signing from the board.
        let signed = engine.transition(for: .signAndDepart(offer: voyage.job.id, burnProfile: .economy, ship: ship),
                                       from: state, catalog: catalog)
        let job = engine.transition(for: .departVoyage(voyage.selection(cabin: false, keep: false, fuel: 0), ship: ship),
                                    from: state, catalog: catalog)
        #expect(signed.result.wasAccepted && job.result == signed.result && job.state == signed.state)
        // With nothing spare aboard, the default keep choice is the same flight.
        let kept = engine.transition(for: .departVoyage(voyage.selection(cabin: false), ship: ship), from: state, catalog: catalog)
        #expect(kept.state.activeJourney?.manifest == signed.state.activeJourney?.manifest)
        #expect(kept.state.activeJourney?.manifest.keepExtras == nil)
        let jobPlan = try voyage.plan(voyage.selection(cabin: false, keep: false, fuel: 0))
        #expect(job.state.activeJourney?.manifest == jobPlan.forecast.manifest)
        // Cabin only: identical to the Cabin desk's command and forecast.
        let desk = PassengerDesk(state: state, catalog: catalog, planner: planner)
        let cabinPlan = try desk.plan(voyage.traveler, departing: state.currentTime, burn: .economy)
        let carried = engine.transition(for: .carryPassengers(voyage.traveler, burn: .economy,
                                                              maximumFuelCost: cabinPlan.forecast.topUpCost, ship: ship),
                                        from: state, catalog: catalog)
        let cabin = engine.transition(for: .departVoyage(VoyageSelection(plan: cabinPlan, maximumFuelCost: cabinPlan.forecast.topUpCost), ship: ship), from: state, catalog: catalog)
        #expect(carried.result.wasAccepted && cabin.result == carried.result && cabin.state == carried.state)
        let selected = try voyage.plan(voyage.selection(offer: false, fuel: cabinPlan.forecast.topUpCost))
        #expect(selected.forecast == cabinPlan.forecast)
        #expect(cabin.state.activeJourney?.manifest.contract == nil)
    }

    @Test func spareGoodsRideAlongAndTheCaptainChoosesWhetherTheForecastSellsThem() throws {
        var voyage = try PipitVoyage()
        try voyage.loadJobCargo()
        try voyage.run.send(.buy(commodity: water, quantity: 2, station: ceres, ship: voyage.run.ship))
        let kept = try voyage.plan(voyage.selection(keep: true))
        let sold = try voyage.plan(voyage.selection(keep: false))
        #expect(kept.forecast.manifest.keepExtras == true && kept.forecast.manifest.forecastSpotProceeds == 0)
        #expect(sold.forecast.manifest.forecastSpotProceeds > 0)
        #expect(kept.forecast.manifest.forecastContractPayment == sold.forecast.manifest.forecastContractPayment)
        #expect(kept.forecast.manifest.forecastFares == sold.forecast.manifest.forecastFares)
        try voyage.run.send(.departVoyage(VoyageSelection(plan: kept, maximumFuelCost: kept.forecast.topUpCost), ship: voyage.run.ship))
        let flight = try #require(voyage.run.state.activeJourney)
        try voyage.run.send(.advanceTime(to: flight.arrivesAt))
        let receipt = try #require(voyage.run.state.ledger.latest)
        // Only the job's six units clear. The spare two stay free to sell.
        #expect(receipt.remaining == [water: 2])
        #expect(receipt.sales.map(\.kind) == [.contract])
        #expect(voyage.run.state.player.boardedShip?.cargo[water] == 2)
        let bids = try voyage.run.state.arrivalBids(catalog: voyage.run.catalog)
        let total = bids.reduce(0) { $0 + $1.proceeds }
        let paid = voyage.run.state.ledger.cash.deliveries
        // A quoted sale names the arrival's progress; a replay is refused.
        let sale = GameCommand.sellArrivalCargo(journey: receipt.id, bids: bids, after: receipt.settledUnits)
        try voyage.run.send(sale)
        voyage.run.reject(sale)
        #expect(voyage.run.state.ledger.cash.deliveries == paid)
        #expect(voyage.run.state.ledger.latest?.proceeds == receipt.deliveryPayment + total)
        #expect(voyage.run.state.ledger.paidTrips == 1 && voyage.run.state.ledger.combinedFlights == 1)
    }

    @Test func charterGuestsKeepTheCabinAndConflictsLeaveTheDockUntouched() throws {
        var voyage = try PipitVoyage()
        let ship = voyage.run.ship
        let catalog = voyage.run.catalog
        // Relief engineer: a private guest with six drums for Mars.
        let charter = try #require(voyage.run.state.board.offers.first { $0.lane.id == .reliefEngineer })
        #expect(charter.lane.exclusiveCabin)
        let marsOffer = try #require(voyage.run.state.passengerOffers(catalog: catalog).first { $0.id == mars })
        let marsSolo = try #require(marsOffer.parties.first { $0.seats == 1 && $0.canBoard(at: voyage.run.now) })
        let marsCabin = try #require(marsOffer.reserving([marsSolo.id]))
        let missing = max(0, charter.quantity - (voyage.run.state.player.boardedShip?.cargo[water] ?? 0))
        if missing > 0 { try voyage.run.send(.buy(commodity: water, quantity: missing, station: ceres, ship: ship)) }
        let both = VoyageSelection(destination: mars, burn: .economy, offer: charter, cabin: marsCabin, maximumFuelCost: 10_000)
        let vessel = try #require(voyage.run.state.player.boardedShip)
        #expect(both.conflict(on: vessel, at: ceres, catalog: catalog)?.reason == .capacityConflict)
        #expect(refusal { try voyage.run.state.voyagePlan(both, catalog: catalog, planner: planner) }?.reason == .capacityConflict)
        #expect(voyage.run.reason(.departVoyage(both, ship: ship)) == .capacityConflict)
        // The forecast itself refuses the pairing, whatever the caller.
        let charterQuote = try planner.quote(destination: mars, burnProfile: .economy, ship: ship, state: voyage.run.state,
                                             catalog: catalog, searchForWindow: false, cabin: marsCabin)
        #expect(refusal { try voyage.run.state.forecast(charterQuote, catalog: catalog, offer: charter, cabin: marsCabin) }?
            .reason == .capacityConflict)
        let leg = ScheduledLeg(origin: ceres, destination: mars, burn: .economy, departure: voyage.run.now,
                               latestDeparture: voyage.run.now, offer: charter, cabin: marsCabin, maximumSpend: 10_000)
        #expect(voyage.run.reason(.schedule(.route([leg]), ship: ship)) == .offerUnavailable)
        // The charter alone still flies with its guest and agreed fare.
        let alone = VoyageSelection(destination: mars, burn: .economy, offer: charter, maximumFuelCost: 10_000)
        try voyage.run.send(.departVoyage(alone, ship: ship))
        let flight = try #require(voyage.run.state.activeJourney)
        #expect(flight.manifest.passenger == charter.lane.passenger && flight.manifest.passengers == nil)
        try voyage.run.send(.advanceTime(to: flight.arrivesAt))
        let receipt = try #require(voyage.run.state.ledger.latest)
        #expect(receipt.passengerFare == charter.lane.passenger?.fare)
        #expect(receipt.deliveryPayment == charter.payout(at: flight.arrivesAt))
        #expect(voyage.run.state.ledger.combinedFlights == 0 && voyage.run.state.ledger.paidTrips == 1)
    }

    @Test func destinationsSeatsBagsAndFuelLimitsRejectTheWholeDeparture() throws {
        var voyage = try PipitVoyage()
        let ship = voyage.run.ship
        let catalog = voyage.run.catalog
        try voyage.loadJobCargo()
        // A traveler bound elsewhere never silently drops the job.
        let earthOffer = try #require(voyage.run.state.passengerOffers(catalog: catalog).first { $0.id == earth })
        let earthSolo = try #require(earthOffer.parties.first { $0.seats == 1 && $0.canBoard(at: voyage.run.now) })
        var wrong = voyage.selection()
        wrong.cabin = earthOffer.reserving([earthSolo.id])
        let vessel = try #require(voyage.run.state.player.boardedShip)
        #expect(wrong.conflict(on: vessel, at: ceres, catalog: catalog)?.reason == .offerUnavailable)
        #expect(voyage.run.reason(.departVoyage(wrong, ship: ship)) == .offerUnavailable)
        // Two seats do not fit a single-seat Pipit.
        let pair = try #require(earthOffer.parties.first { $0.seats > 1 && $0.canBoard(at: voyage.run.now) })
        let crew = try #require(earthOffer.reserving([pair.id]))
        let cisterns = try #require(voyage.run.state.board.offers.first { $0.lane.id.rawValue == "gateway-cisterns" })
        let crowded = VoyageSelection(destination: earth, burn: .economy, offer: cisterns, cabin: crew, maximumFuelCost: 10_000)
        #expect(crowded.conflict(on: vessel, at: ceres, catalog: catalog)?.reason == .incompatibleHull)
        #expect(voyage.run.reason(.departVoyage(crowded, ship: ship)) == .incompatibleHull)
        // Fill the general hold. Checked bags then have nowhere to go.
        let free = try catalog.stowage(of: vessel).generalFree
        let bulk = try #require(catalog.commodities.values.sorted { $0.id.rawValue < $1.id.rawValue }.first { item in
            item.storage == nil && item.cargoUnitsPerItem == 1 &&
                (try? voyage.run.state.pricing(at: ceres, for: item.id, catalog: catalog))?.listing.stock ?? 0 >= free
        })
        var full = voyage.run
        if free > 0 { try full.send(.buy(commodity: bulk.id, quantity: free, station: ceres, ship: ship)) }
        let packed = try #require(full.state.player.boardedShip)
        #expect(try catalog.stowage(of: packed).generalFree == 0)
        let vestaOffer = try #require(full.state.passengerOffers(catalog: catalog).first { $0.id == vesta })
        let bags = try #require(vestaOffer.parties.first { $0.baggage > 0 && $0.seats == 1 })
        let checked = try #require(vestaOffer.reserving([bags.id]))
        var heavy = voyage.selection()
        heavy.cabin = checked
        #expect(heavy.conflict(on: packed, at: ceres, catalog: catalog)?.reason == .cargoFull)
        #expect(refusal { try full.state.voyagePlan(heavy, departing: checked.readyAt, catalog: catalog, planner: planner) }?
            .reason == .cargoFull)
        // With room in the hold the same party prices at its boarding time.
        let roomy = try voyage.plan(heavy, departing: checked.readyAt)
        #expect(roomy.forecast.manifest.sealedUnits == checked.baggage && roomy.forecast.manifest.isCombined)
        // A plan's leg counts its planned buys beside the job, once: bags fit
        // up to the last free unit and not one past it.
        let job = try #require(heavy.offer)
        let loaded = try #require(VoyageSelection.plannedLoad(on: vessel, jobs: [job], purchases: [:], catalog: catalog))
        let spare = loaded.stowage.generalFree - checked.baggage
        #expect(spare >= 0)
        #expect(heavy.conflict(on: vessel, at: ceres, catalog: catalog, purchases: [bulk.id: spare]) == nil)
        let over = heavy.conflict(on: vessel, at: ceres, catalog: catalog, purchases: [bulk.id: spare + 1])
        #expect(over?.reason == .cargoFull && over?.message.contains("after the planned cargo") == true, "\(over?.message ?? "")")
        // Goods past the hold itself are refused before any bag is weighed.
        let past = VoyageSelection(destination: vesta, burn: .economy).conflict(
            on: vessel, at: ceres, catalog: catalog, purchases: [bulk.id: vessel.cargoCapacity + 1])
        #expect(past?.reason == .cargoFull && past?.message.contains("doesn’t fit the hold") == true)
        // A carry-on still fits the full hold alongside the job.
        _ = try full.state.voyagePlan(voyage.selection(), catalog: catalog, planner: planner)
        // A fuel cap below the top-up rolls back the purchase and the signature.
        voyage.run.state.player.ownedShips[ship]?.fuel = 1
        let thirsty = try voyage.plan(voyage.selection())
        #expect(thirsty.forecast.topUpCost > 0)
        // Re-quoting never authorizes fuel. The captain must approve it.
        var capped = VoyageSelection(plan: thirsty)
        #expect(capped.maximumFuelCost == 0)
        capped.maximumFuelCost = thirsty.forecast.topUpCost - 1
        #expect(voyage.run.reason(.departVoyage(capped, ship: ship)) == .staleQuote)
        capped.maximumFuelCost = 0
        #expect(voyage.run.reason(.departVoyage(capped, ship: ship)) == .insufficientFuel)
        capped.maximumFuelCost = -1
        #expect(voyage.run.reason(.departVoyage(capped, ship: ship)) == .invalidQuantity)
        try voyage.run.send(.departVoyage(VoyageSelection(plan: thirsty, maximumFuelCost: thirsty.forecast.topUpCost), ship: ship))
        #expect(voyage.run.state.activeJourney?.manifest == thirsty.forecast.manifest)
    }

    @Test func staleJobsStaleCabinsAndMissedConnectionsAreNeverSubstituted() throws {
        var voyage = try PipitVoyage()
        try voyage.loadJobCargo()
        let ship = voyage.run.ship
        let catalog = voyage.run.catalog
        let selection = voyage.selection()
        // A connection the flight cannot make is a rejection, not a spot run.
        let quote = try planner.quote(destination: vesta, burnProfile: .economy, ship: ship, state: voyage.run.state,
                                      catalog: catalog, searchForWindow: false, cabin: voyage.traveler)
        let t = voyage.traveler
        let tight = CabinReservation(origin: t.origin, destination: t.destination, service: t.service, postedAt: t.postedAt,
                                     closesAt: t.closesAt, priorityBy: voyage.run.now.addingDays(1),
                                     dueAt: GameTime(elapsedSeconds: quote.arrivalElapsedSeconds - 1), parties: t.parties)
        #expect(refusal { try voyage.run.state.forecast(quote, catalog: catalog, offer: voyage.job, cabin: tight, keepCargo: true) }?
            .reason == .deadlineMissed)
        var late = selection
        late.cabin = tight
        // Altered terms are not on the cabin board, so they cannot launch.
        #expect(voyage.run.reason(.departVoyage(late, ship: ship)) == .offerUnavailable)
        let cabinShift = voyage.traveler.nextShift
        // Different terms under the same posting id are refused.
        var altered = voyage.job.lane
        altered.payment += 1
        let forged = try #require(FreightOffer(lane: altered, time: voyage.job.postedAt))
        #expect(forged.id == voyage.job.id && !voyage.job.matches(forged))
        var changed = selection
        changed.offer = forged
        #expect(voyage.run.reason(.departVoyage(changed, ship: ship)) == .offerUnavailable)
        // The cabin rotates at the next shift. Its old parties cannot board.
        var later = voyage.run
        try later.send(.advanceTime(to: cabinShift))
        #expect(later.reason(.departVoyage(selection, ship: ship)) == .offerUnavailable)
        #expect(refusal { try later.state.voyagePlan(selection, catalog: catalog, planner: planner) }?.reason == .offerUnavailable)
        // The job alone is still open and signable from the same dock.
        var jobOnly = selection
        jobOnly.cabin = nil
        _ = try later.state.voyagePlan(jobOnly, catalog: catalog, planner: planner)
        // The job board refreshes after its signing window. A closed job
        // never becomes a spot load or drops the traveler silently.
        var closed = voyage.run
        try closed.send(.advanceTime(to: voyage.job.acceptUntil.addingDays(1)))
        guard case .rejected(let closedIssue) = engine.transition(for: .departVoyage(selection, ship: ship),
                                                                  from: closed.state, catalog: catalog).result else {
            Issue.record("A closed job launched.")
            return
        }
        closed.reject(.departVoyage(selection, ship: ship))
        #expect(closedIssue.reason == .offerUnavailable && closedIssue.message.contains(voyage.job.lane.name))
        // Stale selections leave the hold and wallet untouched.
        #expect(closed.state.player.boardedShip?.cargo[water] == voyage.job.quantity)
    }

    @Test func scheduledCombinedLegBuysLaunchesAndSettlesOfflineThroughPauseAndReload() throws {
        var voyage = try PipitVoyage()
        let ship = voyage.run.ship
        let start = voyage.run.now.addingDays(2)
        let plan = try voyage.plan(voyage.selection(), departing: start, buying: [water: voyage.missing])
        var leg = ScheduledLeg(plan: plan)
        #expect(leg.offer == voyage.job && leg.cabin == voyage.traveler)
        #expect(leg.latestDeparture == min(voyage.job.acceptUntil, voyage.traveler.closesAt))
        #expect(leg.purchases.map(\.quantity) == [voyage.missing] && leg.minimumSpotProceeds == nil)
        leg.maximumSpend += 50
        // The parties' boarding cutoff bounds the whole window.
        var tooLate = leg
        tooLate.latestDeparture = voyage.traveler.closesAt.addingDays(1)
        #expect(voyage.run.reason(.schedule(.route([tooLate]), ship: ship)) == .offerUnavailable)
        // A flexible retry stays inside the same cutoff, even with 30 days allowed.
        var retry = leg
        retry.response = .flexible(days: 30)
        let vessel = try #require(voyage.run.state.player.boardedShip)
        try retry.check(for: vessel, catalog: voyage.run.catalog)
        #expect(min(retry.latestDeparture, retry.departure.addingDays(30)) <= voyage.traveler.closesAt)
        let latest = try planner.latestDeparture(for: leg, from: voyage.run.state, catalog: voyage.run.catalog)
        #expect(latest.map { $0 <= voyage.traveler.closesAt && $0 >= start } == true)
        let forecast = try voyage.run.projected(leg)
        #expect(forecast.receipt.deliveryPayment == plan.forecast.manifest.forecastContractPayment + plan.forecast.manifest.forecastFares)
        let initial = voyage.run.state.player.credits
        try voyage.run.send(.schedule(.route([leg]), ship: ship))
        #expect(voyage.run.state.player.credits == initial && voyage.run.state.activeJourney == nil)
        try voyage.run.send(.setPaused(true))
        #expect(try voyage.run.sleep().state == voyage.run.state)
        try voyage.run.send(.setPaused(false))
        let overnight = try voyage.run.sleep(Int64(forecast.flight.arrivesAt.elapsedSeconds - voyage.run.now.elapsedSeconds))
        try voyage.run.send(.advanceTime(to: start))
        let flight = try #require(voyage.run.state.activeJourney)
        #expect(flight.manifest.isCombined && flight.manifest.keepExtras == nil)
        _ = try voyage.run.state.restored(in: voyage.run.catalog)
        try voyage.run.send(.advanceTime(to: forecast.flight.arrivesAt))
        #expect(voyage.run.state == overnight.state)
        let receipt = try #require(voyage.run.state.ledger.latest)
        #expect(receipt.realizedNet == forecast.net && receipt.deliveryPayment == forecast.receipt.deliveryPayment)
        #expect(voyage.run.state.orders.latest?.credits == receipt.deliveryPayment)
        // The completion names both commitments the crossing settled.
        let done = try #require(voyage.run.state.orders.latest?.message)
        let bonus = receipt.contractPayment - voyage.job.lane.payment
        let split = bonus > 0 ? " (\(voyage.job.lane.payment) base + \(bonus) bonus)" : ""
        #expect(done.contains("Job delivered · \(voyage.job.lane.name) · \(receipt.contractPayment) cr\(split).") && done.contains("disembarked") && done.contains("Route complete."))
        #expect(voyage.run.state.ledger.paidTrips == 1 && voyage.run.state.ledger.combinedFlights == 1)
        #expect(voyage.run.state.orders.active == nil && voyage.run.state.isPaused)
    }

    @Test func aBeta22LedgerWithoutCombinedFlightsStillLoads() throws {
        // A beta 22 career: one public cabin flight and one signed job.
        var voyage = try PipitVoyage()
        let desk = PassengerDesk(state: voyage.run.state, catalog: voyage.run.catalog, planner: planner)
        let cabinPlan = try desk.plan(voyage.traveler, departing: voyage.run.now, burn: .economy)
        try voyage.run.send(.carryPassengers(voyage.traveler, burn: .economy,
                                             maximumFuelCost: cabinPlan.forecast.topUpCost, ship: voyage.run.ship))
        let flight = try #require(voyage.run.state.activeJourney)
        try voyage.run.send(.advanceTime(to: flight.arrivesAt))
        let ledger = voyage.run.state.ledger
        #expect(ledger.passengerFlights == 1 && ledger.combinedFlights == 0 && ledger.paidTrips == 1)
        let data = try JSONEncoder().encode(ledger)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["publicFlights"] as? Int == 1 && object["earnedFares"] != nil)
        #expect(object["sharedFlights"] == nil)
        let decoded = try JSONDecoder().decode(VoyageLedger.self, from: data)
        #expect(decoded == ledger && decoded.serviceTrips == decoded.completedJobs + decoded.passengerFlights)
        // The whole checkpoint, including the single-kind receipt, restores.
        #expect(try voyage.run.state.restored(in: voyage.run.catalog) == voyage.run.state)
        #expect(try voyage.run.sleep(0).state == voyage.run.state)
    }

    /// A construction delivery shares an eight-seat Manta with public
    /// passengers. The settlement's restore check reads only the job's credit.
    @Test func aConstructionJobAndAPassengerSettleAndRestore() throws {
        let lantern = StationID(rawValue: "station.ceres-mining-one")
        let game = try SettlementVisit.funded.scenario(seed: 31)
        var run = try OrderTestRun()
        run.catalog = game.catalog
        run.state = game.initialState
        let manta = try #require(run.catalog.hulls[ShipHullID(rawValue: "hull.manta")])
        #expect(run.state.player.currentStation == vesta)
        run.state.player.ownedShips[run.ship] = manta.stockShip(id: run.ship, serial: 1)
        run.state.board = .posted(for: run.state, catalog: run.catalog)
        let plan = try #require(run.catalog.settlements[lantern])
        let job = try #require(run.state.board.offers.first { $0.lane.id == plan.construction.id })
        let gate = try #require(run.state.passengerOffers(catalog: run.catalog).first { $0.id == lantern })
        let vessel = try #require(run.state.player.boardedShip)
        // Six bearing units fill the hold, so a party with bags is refused.
        let bags = try #require(gate.parties.first { $0.baggage > 0 && $0.canBoard(at: run.now) })
        let heavy = VoyageSelection(destination: lantern, burn: .economy, offer: job,
                                    cabin: gate.reserving([bags.id]), maximumFuelCost: 50_000)
        #expect(heavy.conflict(on: vessel, at: vesta, catalog: run.catalog)?.reason == .cargoFull)
        let party = try #require(gate.parties.first { $0.baggage == 0 && $0.canBoard(at: run.now) })
        let crew = try #require(gate.reserving([party.id]))
        let selection = VoyageSelection(destination: lantern, burn: .economy, offer: job, cabin: crew, maximumFuelCost: 50_000)
        let preview = try run.state.voyagePlan(selection, buying: [job.commodity: job.quantity], catalog: run.catalog, planner: planner)
        #expect(preview.forecast.manifest.isCombined && preview.forecast.manifest.passengerCount == crew.seats)
        try run.send(.buy(commodity: job.commodity, quantity: job.quantity, station: vesta, ship: run.ship))
        let plan2 = try run.state.voyagePlan(selection, catalog: run.catalog, planner: planner)
        #expect(plan2.forecast.manifest == preview.forecast.manifest)
        let before = run.state.ledger
        try run.send(.departVoyage(VoyageSelection(plan: plan2, maximumFuelCost: plan2.forecast.topUpCost), ship: run.ship))
        let flight = try #require(run.state.activeJourney)
        let offline = try run.sleep()
        try run.send(.advanceTime(to: flight.arrivesAt))
        #expect(offline.state == run.state)
        let receipt = try #require(run.state.ledger.latest)
        let site = try #require(run.state.markets[lantern]?.settlement)
        #expect(site.built?.credits == receipt.contractPayment && receipt.contractPayment == job.payout(at: flight.arrivesAt))
        #expect(receipt.deliveryPayment == receipt.contractPayment + crew.payout(at: flight.arrivesAt))
        #expect(receipt.passengerFare == crew.payout(at: flight.arrivesAt) && receipt.passengerFare > 0)
        #expect(run.state.ledger.paidTrips == before.paidTrips + 1 && run.state.ledger.combinedFlights == 1)
        #expect(run.state.ledger.passengersCarried == before.passengersCarried + crew.seats)
        #expect(try run.state.restored(in: run.catalog) == run.state)
        #expect(try run.sleep(86_400 * 30).state.ledger == run.state.ledger)
    }

    /// Every generated cabin party that shares a port with a posted job
    /// prices consistently, or is refused for a stated reason. Covers
    /// single-seat starters at Ceres and multi-seat Pelagic hulls elsewhere.
    @Test(arguments: [UInt64(1), 17, 31, 104])
    func generatedJobsAndPartiesCombineConsistently(seed: UInt64) throws {
        let venus = StationID(rawValue: "station.venus-aerostat-exchange")
        let callisto = StationID(rawValue: "station.callisto-freeport")
        let fleets: [(CaptainOrigin, ShipHullID?, StationID)] = [
            (.ownName, nil, ceres), (.offWatch, nil, ceres),
            (.dockworker, ShipHullID(rawValue: "hull.tern"), venus),
            (.dockworker, ShipHullID(rawValue: "hull.manta"), callisto),
        ]
        var combined = 0
        for (origin, model, port) in fleets {
            var run = try OrderTestRun(origin: origin, seed: seed)
            if let model {
                let hull = try #require(run.catalog.hulls[model])
                run.state.player.currentStation = port
                run.state.player.ownedShips[run.ship] = hull.stockShip(id: run.ship, serial: 1)
                run.state.board = .posted(for: run.state, catalog: run.catalog)
            }
            let catalog = run.catalog
            let ship = try #require(run.state.player.boardedShip)
            let hull = try #require(catalog.hulls[ship.hull])
            let cabins = run.state.passengerOffers(catalog: catalog)
            for job in run.state.board.offers where job.origin == port && catalog.canHaul(job.lane, on: ship) {
                guard let offer = cabins.first(where: { $0.id == job.destination }) else { continue }
                let missing = max(0, job.quantity - ship.cargo[job.commodity, default: 0])
                for party in offer.parties where party.seats <= hull.passengerSeats {
                    guard let cabin = offer.reserving([party.id]) else { continue }
                    let departure = max(run.now, party.readyAt)
                    for burn in hull.burns {
                        let selection = VoyageSelection(destination: job.destination, burn: burn, offer: job,
                                                        cabin: cabin, maximumFuelCost: 100_000)
                        do {
                            let plan = try run.state.voyagePlan(selection, departing: departure,
                                                                buying: missing > 0 ? [job.commodity: missing] : [:],
                                                                catalog: catalog, planner: planner)
                            let manifest = plan.forecast.manifest
                            let arrival = GameTime(elapsedSeconds: plan.forecast.quote.arrivalElapsedSeconds)
                            #expect(!job.lane.exclusiveCabin && manifest.isCombined)
                            #expect(manifest.forecastContractPayment == job.payout(at: arrival) && arrival <= job.dueAt)
                            #expect(manifest.forecastFares == cabin.payout(at: arrival) && arrival <= cabin.dueAt)
                            #expect(manifest.sealedUnits == cabin.baggage && manifest.passengerCount == cabin.seats)
                            combined += 1
                        } catch let issue as CommandRejection {
                            // Only stated, physical or commercial limits may refuse a pairing.
                            let allowed: Set<CommandRejectionReason> = [
                                .capacityConflict, .cargoFull, .insufficientCredits, .deadlineMissed,
                                .unavailableRoute, .insufficientFuel, .offerUnavailable, .warehouseFull,
                                .insufficientStock, .incompatibleHull,
                            ]
                            #expect(allowed.contains(issue.reason) && !issue.message.isEmpty, "\(issue)")
                            #expect(job.lane.exclusiveCabin == (issue.reason == .capacityConflict))
                        }
                    }
                }
            }
        }
        // Ceres posts the Vesta coolant job beside a Vesta cabin every seed.
        #expect(combined >= 7)
    }
}

private let mercury = StationID(rawValue: "station.mercury-helios-forge")

private extension OrderTestRun {
    /// A gate strike at one port, published on the captain's own calendar.
    mutating func strike(at port: StationID, cargo: CommodityID, days: Int) {
        var calendar = WorldCalendar(epoch: now, seed: 31)
        calendar.index = 1
        calendar.history = [
            WorldEvent(id: "mixed.strike", kind: .strike, scope: .station, headline: "Gate crews out",
                       report: "Test", update: "Test", resolution: "Test", intensity: nil,
                       announcedAt: now, startsAt: now, recoversAt: now.addingDays(days),
                       endsAt: now.addingDays(days + 15), impacts: [MarketImpact(port, cargo)])
        ]
        state.world = calendar
    }
}

/// Seed 1: a stock eight-seat Manta at Mercury. The posted foundry job
/// and a two-person crew with two checked cases fill the six-unit hold.
private struct ForgeVoyage {
    var run: OrderTestRun
    let job: FreightOffer
    let crew: CabinReservation

    init() throws {
        var start = try OrderTestRun(seed: 1)
        let manta = try #require(start.catalog.hulls[ShipHullID(rawValue: "hull.manta")])
        start.state.player.currentStation = mercury
        start.state.player.ownedShips[start.ship] = manta.stockShip(id: start.ship, serial: 1)
        start.state.board = .posted(for: start.state, catalog: start.catalog)
        let posted = try #require(start.state.board.offers.first { $0.lane.id.rawValue == "foundry-manifests" })
        #expect(posted.commission == nil && posted.eventID == nil && !posted.lane.exclusiveCabin)
        let gate = try #require(start.state.passengerOffers(catalog: start.catalog).first { $0.id == posted.destination })
        let party = try #require(gate.parties.first { $0.seats > 1 && $0.baggage > 1 && $0.canBoard(at: start.now) })
        crew = try #require(gate.reserving([party.id]))
        job = posted
        run = start
    }

    var selection: VoyageSelection {
        VoyageSelection(destination: job.destination, burn: .economy, offer: job, cabin: crew)
    }

    func plan(_ selection: VoyageSelection, buying: [CommodityID: Int] = [:]) throws -> LoadPlan {
        try run.state.voyagePlan(selection, buying: buying, catalog: run.catalog, planner: planner)
    }

    mutating func loadJob() throws {
        try run.send(.buy(commodity: job.commodity, quantity: job.quantity, station: mercury, ship: run.ship))
    }
}

extension MixedManifestTests {
    @Test func theCaptainsSpareCargoChoiceSurvivesExactLoadsEmptyHoldsAndLaterPurchases() throws {
        var voyage = try PipitVoyage()
        try voyage.loadJobCargo()
        #expect(voyage.run.state.player.boardedShip?.cargo == [water: voyage.job.quantity])
        for choice in [SpareCargoDisposition.keep, .sell] {
            var chosen = voyage.selection()
            chosen.spareCargo = choice
            // The job takes every unit. The manifest stays canonical.
            let plan = try voyage.plan(chosen)
            #expect(plan.spareCargo == choice && plan.forecast.manifest.keepExtras == nil)
            let reopened = VoyageSelection(plan: plan)
            #expect(reopened.spareCargo == choice && reopened.keepSpareCargo == (choice == .keep))
            // Goods bought after reopening the draft follow the same choice.
            var later = voyage.run
            try later.send(.buy(commodity: water, quantity: 2, station: ceres, ship: later.ship))
            let extra = try later.state.voyagePlan(reopened, catalog: later.catalog, planner: planner)
            #expect(extra.spareCargo == choice)
            if choice == .keep {
                #expect(extra.forecast.manifest.keepExtras == true && extra.forecast.manifest.forecastSpotProceeds == 0)
            } else {
                #expect(extra.forecast.manifest.keepExtras == nil && extra.forecast.manifest.forecastSpotProceeds > 0)
            }
            let encoded = try JSONDecoder().decode(VoyageSelection.self, from: JSONEncoder().encode(reopened))
            #expect(encoded == reopened)
        }
        // An empty hold keeps an explicit sale (or keep) through the round trip.
        var empty = try PipitVoyage()
        let aboard = try #require(empty.run.state.player.boardedShip?.cargo[water])
        try empty.run.send(.sell(commodity: water, quantity: aboard, station: ceres, ship: empty.run.ship))
        #expect(empty.run.state.player.boardedShip?.cargo.isEmpty == true)
        var manifests: [FlightManifest] = []
        for choice in [SpareCargoDisposition.sell, .keep] {
            var cabinOnly = empty.selection(offer: false)
            cabinOnly.spareCargo = choice
            let plan = try empty.plan(cabinOnly)
            #expect(plan.spareCargo == choice && VoyageSelection(plan: plan).spareCargo == choice)
            #expect(plan.forecast.manifest.keepExtras == nil)
            manifests.append(plan.forecast.manifest)
            var stocked = empty.run
            try stocked.send(.buy(commodity: water, quantity: 2, station: ceres, ship: stocked.ship))
            let later = try stocked.state.voyagePlan(VoyageSelection(plan: plan), catalog: stocked.catalog, planner: planner)
            #expect((later.forecast.manifest.forecastSpotProceeds > 0) == (choice == .sell))
        }
        #expect(manifests[0] == manifests[1])
        // Existing desks keep their own dispositions. Since fix 4 a signed
        // job keeps spare goods unless the captain names units to sell, so
        // Jobs, Flight and Orders agree and no price implies a sale.
        let desk = FreightDesk(state: voyage.run.state, catalog: voyage.run.catalog, planner: planner, windows: false)
        #expect(!desk.jobs.isEmpty && desk.jobs.compactMap(\.best).allSatisfy { $0.spareCargo == .keep })
        let cabin = PassengerDesk(state: voyage.run.state, catalog: voyage.run.catalog, planner: planner)
        #expect(try cabin.plan(voyage.traveler, departing: voyage.run.now, burn: .economy).spareCargo == .keep)
    }

    @Test func fuelIsPricedBeforeAuthorizationAndOnlyAReadyPlanLaunches() throws {
        var voyage = try PipitVoyage()
        let ship = voyage.run.ship
        let preview = try voyage.plan(voyage.selection(), buying: [water: voyage.missing])
        #expect(preview.cashAfterPurchases == voyage.run.state.player.credits - preview.cost)
        try voyage.loadJobCargo()
        let fueled = try voyage.plan(voyage.selection(fuel: 0))
        #expect(fueled.forecast.topUpCost == 0 && fueled.readiness(maximumFuelCost: 0) == .ready)
        #expect(fueled.cashAfterPurchases == voyage.run.state.player.credits)
        // A full enough tank launches with no authorization at all.
        let tankFull = engine.transition(for: .departVoyage(VoyageSelection(plan: fueled), ship: ship),
                                         from: voyage.run.state, catalog: voyage.run.catalog)
        #expect(tankFull.result.wasAccepted && tankFull.state.activeJourney?.manifest == fueled.forecast.manifest)
        #expect(tankFull.state.player.credits == voyage.run.state.player.credits)
        // A negative authorization is never ready, and the launch refuses it.
        #expect(fueled.readiness(maximumFuelCost: -1) == .needsFuelAuthorization(topUpCost: 0))
        #expect(voyage.run.reason(.departVoyage(VoyageSelection(plan: fueled, maximumFuelCost: -1), ship: ship)) == .invalidQuantity)
        voyage.run.state.player.ownedShips[ship]?.fuel = 1
        // A zero authorization still prices the top-up instead of refusing.
        let plan = try voyage.plan(voyage.selection(fuel: 0))
        let topUp = plan.forecast.topUpCost
        #expect(topUp > 0 && topUp <= plan.cashAfterPurchases)
        #expect(try voyage.plan(voyage.selection(fuel: topUp)) == plan)
        let expected: [(Int, VoyageReadiness)] = [
            (0, .needsFuelAuthorization(topUpCost: topUp)), (topUp - 1, .needsFuelAuthorization(topUpCost: topUp)),
            (topUp, .ready), (topUp + 1, .ready),
        ]
        for (cap, readiness) in expected {
            #expect(plan.readiness(maximumFuelCost: cap) == readiness)
            let command = GameCommand.departVoyage(VoyageSelection(plan: plan, maximumFuelCost: cap), ship: ship)
            let reply = engine.transition(for: command, from: voyage.run.state, catalog: voyage.run.catalog)
            #expect(reply.result.wasAccepted == (readiness == .ready))
            if readiness != .ready { #expect(reply.state == voyage.run.state) }
            if readiness == .ready {
                #expect(reply.state.activeJourney?.manifest == plan.forecast.manifest)
                #expect(reply.state.player.credits == voyage.run.state.player.credits - topUp)
            }
        }
        // Missing credits are reported ahead of any authorization.
        let short = LoadPlan(purchases: plan.purchases, forecast: plan.forecast, affordable: false,
                             spareCargo: plan.spareCargo, cashAfterPurchases: topUp - 1)
        #expect(short.readiness(maximumFuelCost: 0) == .needsCredits(shortfall: 1))
        #expect(short.readiness(maximumFuelCost: topUp) == .needsCredits(shortfall: 1))
        // The engine agrees: with too few credits even an authorized top-up is refused.
        var broke = voyage.run.state
        broke.player.credits = topUp - 1
        let poorPlan = try broke.voyagePlan(voyage.selection(fuel: 0), catalog: voyage.run.catalog, planner: planner)
        #expect(poorPlan.readiness(maximumFuelCost: topUp) == .needsCredits(shortfall: 1))
        let refused = engine.transition(for: .departVoyage(VoyageSelection(plan: poorPlan, maximumFuelCost: topUp), ship: ship),
                                        from: broke, catalog: voyage.run.catalog)
        #expect(refused.state == broke)
        guard case .rejected(let unpaid) = refused.result else {
            Issue.record("A top-up the captain cannot pay for launched.")
            return
        }
        #expect(unpaid.reason == .insufficientCredits)
    }

    @Test func aMantaFliesAnOrdinaryJobWithACrewAndTheirBagsInOneFullHold() throws {
        var forge = try ForgeVoyage()
        let catalog = forge.run.catalog
        let preview = try forge.plan(forge.selection, buying: [forge.job.commodity: forge.job.quantity])
        #expect(preview.forecast.manifest.isCombined && preview.forecast.manifest.passengerCount == forge.crew.seats)
        #expect(forge.crew.seats > 1 && preview.forecast.manifest.sealedUnits == forge.crew.baggage)
        try forge.loadJob()
        let ship = try #require(forge.run.state.player.boardedShip)
        #expect(try catalog.stowage(of: ship).generalFree == forge.crew.baggage)
        let plan = try forge.plan(forge.selection)
        #expect(plan.forecast.manifest == preview.forecast.manifest)
        // Seats and bags add mass to the same loaded burn.
        let alone = try forge.plan(VoyageSelection(destination: forge.job.destination, burn: .economy, offer: forge.job))
        #expect(plan.forecast.quote.fuelRequired > alone.forecast.quote.fuelRequired)
        let before = forge.run.state
        let authorized = VoyageSelection(plan: plan, maximumFuelCost: plan.forecast.topUpCost)
        #expect(plan.readiness(maximumFuelCost: authorized.maximumFuelCost) == .ready)
        try forge.run.send(.departVoyage(authorized, ship: forge.run.ship))
        let flight = try #require(forge.run.state.activeJourney)
        #expect(try forge.run.state.restored(in: catalog) == forge.run.state)
        let offline = try forge.run.sleep()
        try forge.run.send(.advanceTime(to: flight.arrivesAt))
        #expect(offline.state == forge.run.state)
        let state = forge.run.state
        let receipt = try #require(state.ledger.latest)
        #expect(receipt.contractPayment == forge.job.payout(at: flight.arrivesAt))
        #expect(receipt.passengerFare == forge.crew.payout(at: flight.arrivesAt) && receipt.passengerFare > 0)
        #expect(receipt.deliveryPayment == receipt.contractPayment + receipt.passengerFare)
        #expect(receipt.realizedNet == plan.forecast.net && receipt.remaining.isEmpty)
        #expect(state.ledger.passengersCarried == before.ledger.passengersCarried + forge.crew.seats)
        #expect(state.ledger.paidTrips == before.ledger.paidTrips + 1 && state.ledger.combinedFlights == 1)
        // Both applicable endorsements see this one successful crossing.
        #expect(state.qualifyingRuns(.passenger, in: catalog) == before.qualifyingRuns(.passenger, in: catalog) + 1)
        #expect(state.captain?.work[forge.job.lane.id]?.count == 1)
        #expect(try forge.run.sleep(86_400 * 10).state.ledger == state.ledger)
    }

    @Test func aDockStrikeLimitsCheckedBagsAndAStrikeAtTheNextPostingClosesTheJob() throws {
        var forge = try ForgeVoyage()
        try forge.loadJob()
        let ship = forge.run.ship
        _ = try forge.plan(forge.selection)
        let other = try #require(forge.run.catalog.commodities.keys.sorted { $0.rawValue < $1.rawValue }
            .first { $0 != forge.job.commodity })
        var gate = forge.run
        gate.strike(at: mercury, cargo: other, days: 30)
        #expect(gate.state.passengerBaggageLimit(at: gate.now, catalog: gate.catalog) == 1)
        let selection = VoyageSelection(destination: forge.job.destination, burn: .economy, offer: forge.job,
                                        cabin: forge.crew, maximumFuelCost: 50_000)
        // Today's cabin board is unchanged, so the refusal is the gate's bag limit.
        try gate.state.checkPassengerOffer(forge.crew, catalog: gate.catalog)
        let gated = try #require(refusal { try gate.state.voyagePlan(selection, catalog: gate.catalog, planner: planner) })
        #expect(gated.reason == .offerUnavailable && gated.message.contains("Dock strike"))
        guard case .rejected(let blocked) = engine.transition(for: .departVoyage(selection, ship: ship),
                                                              from: gate.state, catalog: gate.catalog).result else {
            Issue.record("A party over the strike's bag limit launched.")
            return
        }
        #expect(blocked.reason == .offerUnavailable && blocked.message.contains("Dock strike"))
        // The job is unaffected and still flies alone through the strike.
        var jobOnly = selection
        jobOnly.cabin = nil
        _ = try gate.state.voyagePlan(jobOnly, catalog: gate.catalog, planner: planner)
        // A strike on the job's own goods keeps it off the next posting.
        // Control: without the strike the same repost offers the lane again.
        let posted = try #require(forge.run.state.board.postedAt)
        let repost = GameTime(elapsedSeconds: posted.elapsedSeconds + FreightBoard.interval)
        var open = forge.run
        try open.send(.advanceTime(to: repost))
        #expect(open.state.board.postedAt != posted)
        #expect(open.state.board.offers.contains { $0.lane.id == forge.job.lane.id })
        var closed = forge.run
        closed.strike(at: mercury, cargo: forge.job.commodity, days: 200)
        try closed.send(.advanceTime(to: repost))
        #expect(closed.state.board.postedAt == open.state.board.postedAt)
        #expect(closed.state.liveEvents.contains { $0.suspends(forge.job.lane, at: closed.now) })
        #expect(!closed.state.board.offers.contains { $0.lane.id == forge.job.lane.id })
        guard case .rejected(let issue) = engine.transition(for: .departVoyage(jobOnly, ship: ship),
                                                            from: closed.state, catalog: closed.catalog).result else {
            Issue.record("A job closed by the strike launched.")
            return
        }
        #expect(issue.reason == .offerUnavailable && issue.message.contains(forge.job.lane.name))
        #expect(closed.reason(.departVoyage(jobOnly, ship: ship)) == .offerUnavailable)
        #expect(closed.state.player.boardedShip?.cargo[forge.job.commodity] == forge.job.quantity)
    }
}
