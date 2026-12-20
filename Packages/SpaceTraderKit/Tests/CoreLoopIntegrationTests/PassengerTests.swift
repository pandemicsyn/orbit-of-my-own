import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let callisto = StationID(rawValue: "station.callisto-freeport")
private let tern = ShipHullID(rawValue: "hull.tern")
private let manta = ShipHullID(rawValue: "hull.manta")
private let ore = CommodityID(rawValue: "commodity.ore")

private extension OrderTestRun {
    var cabin: PassengerDesk { .init(state: state, catalog: catalog, planner: planner) }

    init(hull: ShipHullID, at port: StationID, seed: UInt64 = 31) throws {
        try self.init(seed: seed)
        let model = try #require(catalog.hulls[hull])
        state.player.currentStation = port
        state.player.ownedShips[ship] = model.stockShip(id: ship, serial: 1)
        state.board = .posted(for: state, catalog: catalog)
    }

    func depart(_ plan: LoadPlan, limit: Int? = nil) throws -> GameCommand {
        let booking = try #require(plan.cabin)
        return .carryPassengers(booking, burn: plan.forecast.quote.burnProfile,
                                maximumFuelCost: limit ?? plan.forecast.topUpCost, ship: ship)
    }
}

struct PassengerTests {
    @Test func theBoardBelongsToThePortAndTheCaptainChoosesWholeParties() throws {
        let run = try OrderTestRun(hull: tern, at: venus)
        let board = run.state.passengerOffers(catalog: run.catalog)
        let contacts = board.flatMap(\.parties).map(\.id)
        #expect(Set(contacts).count == contacts.count)
        #expect(contacts.allSatisfy { id in PassengerProfile.all.contains { $0.id == id } })
        #expect(board == run.state.passengerOffers(catalog: run.catalog))
        let express = try OrderTestRun(hull: manta, at: venus)
        #expect(run.cabin.capacity == 4)
        #expect(express.cabin.capacity == 8)
        #expect(run.cabin.offers.allSatisfy { $0.route.service == .local })
        #expect(express.cabin.offers == board)
        let offer = try #require(run.cabin.offers.first { $0.id == earth })
        #expect(offer.parties.count == 3)
        #expect(offer.reserving([]) == nil)
        #expect(offer.reserving([999]) == nil)
        let ready = run.cabin.combinations(for: offer, at: run.now)
        let next = run.cabin.combinations(for: offer, at: offer.nextShift)
        #expect(!ready.isEmpty && !next.isEmpty && next.contains { $0.readyAt == offer.nextShift })
        #expect(ready.allSatisfy { $0.readyAt <= run.now && $0.seats <= 4 })
        #expect(next.allSatisfy { $0.baggage <= run.cabin.hold && $0.seats <= 4 })
        let single = try OrderTestRun(hull: .pipit, at: venus)
        #expect(single.cabin.combinations(for: offer, at: offer.nextShift).allSatisfy { $0.seats == 1 })
        let cargo = try OrderTestRun(hull: .cicada, at: venus)
        #expect(cargo.cabin.departures.isEmpty)
        let chosen = try #require(run.cabin.best(for: offer, at: run.now))
        cargo.reject(try cargo.depart(chosen))
        let deep = try #require(express.cabin.departures.first { $0.id == callisto }?.now)
        run.reject(try run.depart(deep))
    }

    @Test func aLoadedCabinBurnsRealFuelAndSettlesOnceAfterAnOfflineArrival() throws {
        var run = try OrderTestRun(hull: manta, at: callisto)
        run.state.player.ownedShips[run.ship]?.fuel = 0
        let plan = try #require(run.cabin.departures.compactMap(\.now).first(where: {
            $0.affordable && ($0.cabin?.seats ?? 0) > 1
        }))
        let cabin = try #require(plan.cabin)
        let q = plan.forecast.quote
        let empty = try planner.quote(destination: plan.destination, burnProfile: q.burnProfile, ship: run.ship,
                                      state: run.state, catalog: run.catalog, searchForWindow: false)
        #expect(q.fuelRequired > empty.fuelRequired)
        #expect(plan.forecast.topUpCost > 0)
        #expect(cabin.seats > 1)
        run.reject(try run.depart(plan, limit: plan.forecast.topUpCost - 1))
        let initial = run.state.player.credits
        try run.send(run.depart(plan))
        let flight = try #require(run.state.activeJourney)
        #expect(flight.manifest == plan.forecast.manifest)
        #expect(flight.manifest.sealedUnits == cabin.baggage)
        #expect(flight.manifest.passengerCount == cabin.seats)
        #expect(run.state.player.credits == initial - plan.forecast.topUpCost)
        #expect(run.state.ledger.paidTrips == 0)
        let offline = try run.sleep()
        try run.send(.advanceTime(to: flight.arrivesAt))
        let receipt = try #require(run.state.ledger.latest)
        #expect(offline.state.ledger == run.state.ledger)
        #expect(offline.state.player == run.state.player)
        #expect(receipt.realizedNet == plan.forecast.net)
        #expect(receipt.deliveryPayment == cabin.payout(at: flight.arrivesAt))
        #expect(receipt.freightPayment == 0)
        #expect(receipt.passengerFare == receipt.proceeds)
        #expect(receipt.sales.isEmpty && receipt.remaining.isEmpty)
        #expect(run.state.ledger.passengerIncome == receipt.deliveryPayment)
        #expect(run.state.ledger.passengersCarried == cabin.seats)
        #expect(run.state.ledger.paidTrips == 1 && run.state.ledger.completedJobs == 0)
        #expect(run.state.player.credits == initial + receipt.realizedNet)
        #expect(run.state.player.boardedShip?.record.captain.net == receipt.realizedNet)
        let settled = run.state.ledger
        try run.send(.advanceTime(to: flight.arrivesAt))
        #expect(run.state.ledger == settled)
        #expect(try run.sleep(0).state.ledger == settled)
        #expect(cabin.payout(at: cabin.priorityBy) == cabin.fare + cabin.bonus)
        #expect(cabin.payout(at: cabin.dueAt) == cabin.fare)
        #expect(cabin.payout(at: cabin.dueAt.addingDays(1)) == 0)
    }

    @Test func scheduledCrewSurvivesShiftChangeAndPauseWithNoUpfrontCharge() throws {
        var run = try OrderTestRun(hull: tern, at: venus)
        let offer = try #require(run.cabin.offers.first { $0.id == earth })
        let later = try #require(run.cabin.combinations(for: offer, at: offer.nextShift).first { $0.readyAt == offer.nextShift })
        let plan = try run.cabin.plan(later, departing: offer.nextShift, burn: .economy)
        let leg = ScheduledLeg(plan: plan)
        #expect(leg.cabin == later && leg.purchases.isEmpty && leg.offer == nil)
        let forecast = try run.projected(leg)
        let initial = run.state.player.credits
        run.reject(try run.depart(plan))
        var expired = leg
        expired.latestDeparture = offer.closesAt.addingDays(1)
        run.reject(.schedule(.route([expired]), ship: run.ship))
        try run.send(.schedule(.route([leg]), ship: run.ship))
        #expect(run.state.player.credits == initial)
        #expect(run.state.activeJourney == nil)
        try run.send(.setPaused(true))
        #expect(try run.sleep().state == run.state)
        try run.send(.setPaused(false))
        let overnight = try run.sleep()
        try run.send(.advanceTime(to: offer.nextShift))
        #expect(run.state.activeJourney?.manifest.passengers?.booking == later)
        try run.send(.advanceTime(to: forecast.flight.arrivesAt))
        #expect(run.state == overnight.state)
        #expect(run.state.orders.active == nil && run.state.isPaused)
        #expect(run.state.ledger.latest?.realizedNet == forecast.net)
        #expect(run.state.orders.latest?.credits == forecast.receipt.passengerFare)
        #expect(run.state.ledger.paidTrips == 1)
    }

    @Test func luggageCompetesWithGoodsAndSalesNeverCountTheFlightTwice() throws {
        var run = try OrderTestRun(hull: tern, at: venus)
        let chosen = try #require(run.cabin.departures.first { $0.id == earth }?.now)
        let passengers = try #require(chosen.cabin)
        let ship = try #require(run.state.player.boardedShip)
        let allowed = ship.cargoCapacity - passengers.baggage
        #expect(allowed > 0)
        run.state.player.ownedShips[run.ship]?.lots = [.init(commodity: ore, quantity: allowed + 1, unitCost: 1)]
        run.reject(try run.depart(chosen))
        run.reject(.schedule(.route([ScheduledLeg(plan: chosen)]), ship: run.ship))
        run.state.player.ownedShips[run.ship]?.lots = [.init(commodity: ore, quantity: allowed, unitCost: 1)]
        let revised = try run.cabin.plan(passengers, departing: run.now, burn: .economy)
        #expect(revised.forecast.manifest.keepExtras == true && revised.forecast.unsold == allowed)
        try run.send(run.depart(revised))
        let landing = try #require(run.state.bookedArrival)
        try run.send(.advanceTime(to: landing))
        #expect(run.state.player.boardedShip?.cargo[ore] == allowed)
        let receipt = try #require(run.state.ledger.latest)
        try run.send(.sellArrivalCargo(journey: receipt.id))
        #expect(run.state.ledger.paidTrips == 1)
        #expect(run.state.ledger.latest?.passengerFare == receipt.passengerFare)
        #expect(run.state.ledger.latest?.proceeds ?? 0 > receipt.proceeds)
    }

    @Test func staleMixedAndOverbookedFlightsFailAsOneTransaction() throws {
        var run = try OrderTestRun(hull: manta, at: venus)
        let plan = try #require(run.cabin.departures.first { $0.id == earth }?.now)
        let offer = try #require(run.cabin.offers.first { $0.id == earth })
        var mixed = ScheduledLeg(plan: plan)
        let freight = try #require(run.state.board.offers.first)
        mixed.offer = freight
        run.reject(.schedule(.route([mixed]), ship: run.ship))
        let tiny = try OrderTestRun(hull: .pipit, at: venus)
        tiny.reject(try tiny.depart(plan))
        try run.send(.advanceTime(to: offer.nextShift))
        run.reject(try run.depart(plan))
    }
}

private extension OrderTestRun {
    mutating func bulletin(_ kind: WorldEventKind, at port: StationID, startsIn days: Int = 0) {
        var calendar = WorldCalendar(epoch: now, seed: 31)
        calendar.index = 1
        calendar.history = [
            WorldEvent(id: "cabin.test", kind: kind, scope: .station, headline: "Shift change",
                       report: "Test", update: "Test", resolution: "Test", intensity: nil,
                       announcedAt: now, startsAt: now.addingDays(days), recoversAt: now.addingDays(30),
                       endsAt: now.addingDays(45), impacts: [MarketImpact(port, ore)])
        ]
        state.world = calendar
    }
}

extension PassengerTests {
    @Test func newsChangesDemandAtEitherEndAndStrikesLimitCheckedCases() throws {
        var run = try OrderTestRun(hull: manta, at: venus)
        let standard = try #require(run.cabin.offers.first { $0.id == earth })
        let prior = try #require(run.cabin.best(for: standard, at: run.now))
        run.bulletin(.festival, at: earth)
        let rush = try #require(run.cabin.offers.first { $0.id == earth })
        #expect(rush.news == "Shift change")
        #expect(rush.parties[0].fare > standard.parties[0].fare)
        #expect(rush.parties[1].seats == standard.parties[1].seats + 1)
        #expect(run.cabin.offers.filter { $0.id != earth }.allSatisfy { $0.news == nil })
        run.reject(try run.depart(prior))
        run.bulletin(.strike, at: venus)
        #expect(run.state.passengerBaggageLimit(at: run.now, catalog: run.catalog) == 1)
        #expect(run.cabin.combinations(for: standard, at: run.now).allSatisfy { $0.baggage <= 1 })
        let solo = try #require(standard.reserving([standard.parties[0].id]))
        let flight = try run.cabin.plan(solo, departing: run.now, burn: .economy)
        try run.send(run.depart(flight))
        #expect(run.state.activeJourney?.manifest.passengers?.booking == solo)
    }

    @Test func anUnexpectedStrikeStopsAScheduledCrewBeforeBuyingFuel() throws {
        var run = try OrderTestRun(hull: manta, at: callisto)
        run.state.player.ownedShips[run.ship]?.fuel = 0
        let plan = try #require(run.cabin.departures.compactMap(\.nextShift).first { ($0.cabin?.baggage ?? 0) > 1 })
        let leg = ScheduledLeg(plan: plan)
        #expect(leg.maximumSpend > 0)
        let before = run.state.player
        try run.send(.schedule(.route([leg]), ship: run.ship))
        run.bulletin(.strike, at: callisto, startsIn: 1)
        try run.send(.advanceTime(to: leg.departure))
        #expect(run.state.orders.active == nil && !run.state.isPaused)
        #expect(run.state.orders.revision?.leg == leg)
        #expect(run.state.orders.latest?.kind == .stopped)
        #expect(run.state.activeJourney == nil && run.state.player == before)
        #expect(run.state.ledger.paidTrips == 0)
    }

    @Test func twoLegServiceSurvivesAColdStartAndUnlocksTheWorkshop() throws {
        var run = try OrderTestRun(hull: tern, at: venus)
        let out = try #require(run.cabin.departures.first { $0.id == earth }?.nextShift)
        let first = ScheduledLeg(plan: out)
        let next = try run.projected(first).arrival
        let home = PassengerDesk(state: next, catalog: run.catalog, planner: planner)
        let back = try #require(home.departures.first { $0.id == venus }?.best)
        let second = ScheduledLeg(plan: back)
        let expected = try run.projected(second, from: next)
        let count = try #require(out.cabin).seats + (try #require(back.cabin).seats)
        try run.send(.schedule(.route([first, second]), ship: run.ship))
        let offline = try run.sleep()
        try run.send(.advanceTime(to: expected.flight.arrivesAt))
        #expect(run.state == offline.state)
        #expect(run.state.player.currentStation == venus)
        #expect(run.state.ledger.passengerFlights == 2 && run.state.ledger.passengersCarried == count)
        #expect(run.state.ledger.serviceTrips == 2 && run.state.ledger.completedJobs == 0)
        #expect(run.state.ledger.paidTrips == 2)
        #expect(run.state.ledger.passengerIncome == run.state.ledger.voyages.reduce(0) { $0 + $1.passengerFare })
        #expect(try run.state.refitCost(.freightRack, ship: run.ship, catalog: run.catalog) > 0)
        #expect(run.state.world != nil)
    }

    @Test func cancellingBeforeBoardingIsFreeAndCancellingInFlightKeepsTheFare() throws {
        var run = try OrderTestRun(hull: tern, at: venus)
        let plan = try #require(run.cabin.departures.compactMap(\.nextShift).first)
        let leg = ScheduledLeg(plan: plan)
        let start = run.state.player
        try run.send(.schedule(.route([leg]), ship: run.ship))
        try run.send(.cancelOrders)
        #expect(run.state.player == start && run.state.ledger.paidTrips == 0)
        #expect(run.state.activeJourney == nil)
        try run.send(.schedule(.route([leg]), ship: run.ship))
        try run.send(.advanceTime(to: leg.departure))
        try run.send(.cancelOrders)
        let flight = try #require(run.state.activeJourney)
        #expect(flight.manifest.passengers?.booking == plan.cabin)
        try run.send(.advanceTime(to: flight.arrivesAt))
        #expect(run.state.ledger.latest?.realizedNet == plan.forecast.net)
        #expect(run.state.ledger.paidTrips == 1)
    }

    @Test func dealerTrialsMatchTheLiveBoardAndDoNotPromiseOutOfRangeService() throws {
        for (model, origin) in [(tern, venus), (manta, callisto)] {
            let run = try OrderTestRun(hull: model, at: origin)
            let stock = try #require(run.catalog.hulls[model])
            let quoted = run.state.cabinTrial(stock, at: origin, catalog: run.catalog, planner: planner)
            #expect(!quoted.isEmpty && quoted.map(\.offer) == run.cabin.departures.map(\.offer))
            #expect(quoted.map { $0.best?.forecast.net } == run.cabin.departures.map { $0.best?.forecast.net })
            #expect(run.state.cabinTrial(stock, at: earth, catalog: run.catalog, planner: planner).isEmpty)
        }
    }

    @Test func soldOutCabinsQuietGatesAndLightlyLoadedBurnsAllOccur() throws {
        for (hull, origin) in [(tern, venus), (manta, callisto)] {
            var run = try OrderTestRun(hull: hull, at: origin)
            let capacity = run.cabin.capacity
            var full = false, half = false, quiet = false
            for seed in 0..<64 {
                run.state.worldSeed = UInt64(seed)
                let desk = run.cabin
                for offer in desk.offers {
                    let groups = desk.combinations(for: offer, at: run.now) + desk.combinations(for: offer, at: offer.nextShift)
                    full = full || groups.contains { $0.seats == capacity }
                    half = half || groups.contains { $0.seats == capacity / 2 }
                    if !offer.parties.contains(where: { $0.canBoard(at: run.now) }) {
                        quiet = true
                        #expect(desk.best(for: offer, at: run.now) == nil)
                        #expect(offer.parties.allSatisfy { $0.readyAt == offer.nextShift })
                    }
                }
                if full && half && quiet { break }
            }
            #expect(full && half && quiet)
        }
    }
}

extension PassengerTests {
    @Test func aMissedConnectionCannotBeSoldEvenOnTheFastestBurn() throws {
        var run = try OrderTestRun(hull: manta, at: callisto)
        let network = try #require(run.catalog.passengerNetwork)
        let routes = network.routes.map { route in
            PassengerRoute(from: route.origin, to: route.destination, service: route.service,
                           fare: route.fare, priorityDays: 7, journeyDays: 8,
                           purpose: route.purpose, shift: route.shift)
        }
        run.catalog.passengerNetwork = .init(routes: routes, contacts: network.contacts)
        let offer = try #require(run.cabin.offers.first { $0.id == ceres })
        let party = try #require(offer.reserving([offer.parties[0].id]))
        #expect(run.cabin.best(for: offer, at: run.now) == nil)
        run.reject(.carryPassengers(party, burn: .express, maximumFuelCost: 9_000, ship: run.ship))
        let leg = ScheduledLeg(origin: callisto, destination: ceres, burn: .express,
                               departure: run.now, latestDeparture: party.closesAt, cabin: party, maximumSpend: 9_000)
        run.reject(.schedule(.route([leg]), ship: run.ship))
    }

    @Test func anUpdatedTariffInvalidatesADraftButHonorsTheSignedFlight() throws {
        var run = try OrderTestRun(hull: tern, at: venus)
        let plan = try #require(run.cabin.departures.compactMap(\.nextShift).first)
        let command = GameCommand.schedule(.route([ScheduledLeg(plan: plan)]), ship: run.ship)
        var unsigned = run
        try run.send(command)
        let network = try #require(run.catalog.passengerNetwork)
        let routes = network.routes.map { route in
            PassengerRoute(from: route.origin, to: route.destination, service: route.service,
                           fare: route.fare * 2, priorityDays: route.priorityDays, journeyDays: route.journeyDays,
                           purpose: route.purpose, shift: route.shift)
        }
        run.catalog.passengerNetwork = .init(routes: routes, contacts: network.contacts)
        unsigned.catalog = run.catalog
        unsigned.reject(command)
        let offline = try run.sleep().state
        #expect(offline.ledger.paidTrips == 1)
        #expect(offline.ledger.latest?.manifest.passengers == plan.forecast.manifest.passengers)
        #expect(offline.ledger.latest?.realizedNet == plan.forecast.net)
    }

    @Test func shelfAndCabinAgreeAboutTimingBurnAndDestinationFilters() throws {
        let run = try OrderTestRun(hull: tern, at: venus)
        let offer = try #require(run.cabin.offers.first { $0.id == earth })
        for windows in [false, true] {
            let desk = FreightDesk(state: run.state, catalog: run.catalog, planner: planner,
                                   windows: windows, profiles: [.economy], destinations: [earth])
            let choices = desk.singleLoads().filter { $0.cabin != nil }
            let times = windows ? [run.now, offer.nextShift] : [run.now]
            #expect(choices.map(\.forecast.quote.departureElapsedSeconds) == times.map(\.elapsedSeconds))
            #expect(choices.allSatisfy { $0.destination == earth && $0.forecast.quote.burnProfile == .economy })
        }
    }

    @Test func anApprovedSpotSaleCanRideWithTheBagsButCannotDoubleTheFare() throws {
        var run = try OrderTestRun(hull: manta, at: callisto)
        run.state.player.ownedShips[run.ship]?.lots = [.init(commodity: ore, quantity: 1, unitCost: 1)]
        let plan = try #require(run.cabin.departures.first { $0.id == earth }?.now)
        let signed = ScheduledLeg(plan: plan)
        #expect(signed.minimumSpotProceeds == nil)
        let kept = try run.projected(signed)
        #expect(kept.spotProceeds == 0 && kept.receipt.manifest.keepExtras == true)
        var sell = signed
        // Selling the bags' neighbour is the captain's explicit choice of units.
        sell.spareCargo = .selling(CargoDisposal(selling: [ore: 1]))
        sell.minimumSpotProceeds = 0
        let forecast = try run.projected(sell)
        #expect(forecast.spotProceeds > 0)
        sell.minimumSpotProceeds = forecast.spotProceeds
        try run.send(.schedule(.route([sell]), ship: run.ship))
        try run.send(.advanceTime(to: forecast.flight.arrivesAt))
        let receipt = try #require(run.state.ledger.latest)
        #expect(receipt.proceeds == forecast.spotProceeds + receipt.passengerFare)
        #expect(receipt.passengerFare == kept.receipt.passengerFare)
        #expect(receipt.realizedNet == forecast.net)
        #expect(run.state.ledger.paidTrips == 1 && run.state.ledger.passengerFlights == 1)
        #expect(run.state.player.boardedShip?.lots.isEmpty == true)
    }
}
