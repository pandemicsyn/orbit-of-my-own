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
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")

struct StartingShipTests {
    @Test(arguments: CaptainOrigin.allCases)
    func licensePreviewIsTheShipYouFlyAndTheDispatchPaysFromOpeningCash(_ origin: CaptainOrigin) throws {
        let scenario = GameContent.newCareer
        let preview = try #require(scenario.initialState.startingShip(for: origin, in: scenario.catalog))
        let expected: (ShipHullID, Int, Shipbuilder, FreightLaneID) = switch origin {
        case .ownName, .courier: (.pipit, 16, .kite, .reliefEngineer)
        case .offWatch: (.petrel, 20, .pelagic, .gardenPassage)
        case .beltRat, .corporate, .dockworker: (.cicada, 24, .meridian, .arcadiaCoolant)
        }
        var game = try OrderTestRun(sellSpare: false, origin: origin)
        let model = try #require(game.catalog.hulls[preview.hull])
        #expect(model.id == expected.0 && model.hold == expected.1 && model.builder == expected.2)
        #expect(game.state.player.ownedShips == [preview.id: preview])
        #expect(preview.lots == scenario.initialState.player.boardedShip?.lots)
        #expect(game.state.startingShip(for: origin, in: game.catalog) == nil)
        #expect(try game.sleep(0).state == game.state)
        let balance = game.state.player.credits
        let first = try #require(game.state.firstDispatch(in: game.catalog))
        #expect(first.lane.id == expected.3)
        #expect(model.capabilities.contains(.passengerBerth) == (first.lane.passenger != nil))
        try game.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: game.ship))
        let leg = try game.first()
        let result = try game.projected(leg)
        #expect(result.receipt.realizedNet > 0)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(game.state.activeJourney?.manifest.passenger == first.lane.passenger)
        let arrival = try game.sleep().state
        let receipt = try #require(arrival.ledger.latest)
        #expect(receipt.deliveryPayment == result.receipt.deliveryPayment)
        #expect(receipt.passengerFare == (first.lane.passenger?.fare ?? 0))
        #expect(receipt.deliveryPayment == receipt.freightPayment + receipt.passengerFare)
        if let passenger = first.lane.passenger {
            #expect(arrival.orders.lastReport?.last.message.contains(passenger.name) == true)
        }
        #expect(arrival.player.credits > balance && arrival.ledger.completedJobs == 1)
        #expect(arrival.player.currentStation == first.destination)
        #expect(arrival.firstDispatch(in: game.catalog) == nil)
        if origin == .offWatch {
            #expect(first.destination == venus && arrival.captain?.received(.gardens) == true)
        }
        if origin == .ownName {
            #expect(first.destination == mars && arrival.captain?.received(.firstInvoice) == true)
        }
        game.state = arrival
        #expect(try game.sleep().state == arrival)
    }

    @Test func aFullPacketStillHasItsSecondSeatAndTheFareSettlesOnce() throws {
        var game = try OrderTestRun(origin: .ownName)
        let job = try #require(game.state.firstDispatch(in: game.catalog))
        let guest = try #require(job.lane.passenger)
        try game.send(.buy(commodity: water, quantity: 6, station: ceres, ship: game.ship))
        #expect(game.state.maximumOrder(.buy, for: water, catalog: game.catalog) == 0)
        let departureCash = game.state.player.credits
        try game.send(.signAndDepart(offer: job.id, burnProfile: .economy, ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(flight.manifest.passenger == guest && flight.manifest.sealedUnits == 0)
        #expect(flight.manifest.quantity == 8)
        #expect(game.state.player.credits == departureCash)
        game.reject(.signAndDepart(offer: job.id, burnProfile: .economy, ship: game.ship))
        let saved = try game.sleep(0).state
        #expect(saved == game.state)
        var offline = game
        try game.send(.advanceTime(to: flight.arrivesAt))
        offline.state = try offline.sleep().state
        #expect(offline.state == game.state)
        let receipt = try #require(game.state.ledger.latest)
        #expect(receipt.passengerFare == guest.fare && receipt.remaining[water] == 2)
        #expect(game.state.player.credits == departureCash + job.payout(at: flight.arrivesAt))
        #expect(game.state.player.boardedShip?.cargo == [water: 2])
        #expect(try game.sleep(0).state == game.state)
    }

    @Test func aFreightRackOrEmptyHoldCannotStandInForGuestAccommodation() throws {
        var game = try OrderTestRun(origin: .beltRat)
        let job = try #require(game.state.board.offers.first { $0.lane.id == .reliefEngineer })
        let guest = try #require(job.lane.passenger)
        #expect(job.rateBonus == (1_040 - guest.fare) / 10)
        try game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: game.ship))
        #expect(!FreightDesk(state: game.state, catalog: game.catalog, planner: planner).jobs.contains { $0.id == job.id })
        game.reject(.signAndDepart(offer: job.id, burnProfile: .economy, ship: game.ship))
        let pipit = try #require(game.catalog.hulls[.pipit])
        #expect(job.lane.accepts(pipit))
        let liner = ShipHullDefinition(id: .init(rawValue: "hull.other"), displayName: "Cab boat",
                                       builder: .caldera, hold: 24, capabilities: [.passengerBerth])
        #expect(job.lane.accepts(liner))
        #expect(!job.lane.accepts(game.catalog.hulls[.cicada]))
    }

    @Test func berthAndFareAreValidatedBeforeDepartureAndOnRestore() throws {
        var game = try OrderTestRun(origin: .ownName)
        let leg = try game.first()
        let index = try #require(game.catalog.freightLanes.firstIndex { $0.id == .reliefEngineer })
        var invalid = game.catalog
        invalid.freightLanes[index].payment = 1
        #expect(throws: CommandRejection.self) { try invalid.validateFreight() }
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let original = try #require(game.catalog.hulls[.pipit])
        game.catalog.hulls[original.id] = ShipHullDefinition(
            id: original.id, displayName: original.displayName, hold: original.hold, tank: original.tank
        )
        #expect(throws: OfflineReconciliationError.self) { try game.sleep(0) }
    }

    @Test func waitingForACharterAcceptsRevisedDialogueButKeepsTheAgreedGuestAndFare() throws {
        var game = try OrderTestRun(origin: .ownName)
        let leg = try game.first(wait: 10)
        let guest = try #require(leg.offer?.lane.passenger)
        let i = try #require(game.catalog.freightLanes.firstIndex { $0.id == .reliefEngineer })
        try game.send(.schedule(.route([leg]), ship: game.ship))
        func revised(_ name: String, _ fare: Int) -> CabinBooking {
            CabinBooking(name, role: guest.role, fare: fare,
                         request: "My next shift starts on Mars.", arrival: "Thanks for the lift.")
        }
        game.catalog.freightLanes[i].passenger = revised(guest.name, guest.fare)
        let completed = try game.sleep().state
        #expect(completed.ledger.completedJobs == 1)
        #expect(completed.ledger.latest?.passengerFare == guest.fare)
        for change in [revised(guest.name, guest.fare + 1), revised("New passenger", guest.fare)] {
            game.catalog.freightLanes[i].passenger = change
            let stopped = try game.sleep().state
            #expect(!stopped.isPaused && stopped.orders.active == nil)
            #expect(stopped.orders.latest?.kind == .stopped)
            #expect(stopped.orders.revision?.leg == leg)
            #expect(stopped.player == game.state.player)
        }
    }

    @Test(arguments: [ShipHullID.pipit, .petrel, .init(rawValue: "hull.swift")])
    func cabinWorkFromEveryPortPaysForItsFreightAndFuel(_ hullID: ShipHullID) throws {
        let scenario = GameContent.coreLoop
        let hull = try #require(scenario.catalog.hulls[hullID])
        // A berth is the only certification shared by all three ships.
        let charters = scenario.catalog.freightLanes.filter {
            $0.passenger != nil && $0.requiredHull == nil && $0.requiredCapabilities.isSubset(of: [.passengerBerth])
        }
        let original: Set<FreightLaneID> = [
            .reliefEngineer, .gardenPassage, .lunarWatch, .tugHandover, "cabin.deep-intake", "cabin.weather-glass",
            "cabin.rehearsal", "cabin.cloud-survey", "cabin.mirror-crew", "cabin.night-shift", "cabin.lift-inspection",
            "cabin.first-bake", "cabin.signal-lamps", "cabin.last-collection", "cabin.assay-samples",
            "cabin.pier-recordings", "cabin.runout",
        ]
        #expect(original.isSubset(of: Set(charters.map(\.id))))
        #expect(Set(charters.map(\.origin)) == Set(scenario.catalog.stations.keys))
        for lane in charters {
            let passenger = try #require(lane.passenger?.profile)
            var game = try OrderTestRun()
            game.catalog = scenario.catalog
            game.state = scenario.initialState
            game.state.player.currentStation = lane.origin
            game.state.player.credits = 10_000
            let stock = hull.stockShip(id: game.ship, serial: 1)
            game.state.player.ownedShips[game.ship] = stock
            if !scenario.catalog.canHaul(lane, on: stock) {
                // Some passengers travel with more cargo than the little
                // courier can hold. The rack adds space, never a berth.
                #expect(hull.displayName == "Swift")
                var fitted = stock.configured(with: .freightRack).configured(system: .longwing)
                fitted.fuel = fitted.fuelCapacity
                game.state.player.ownedShips[game.ship] = fitted
            }
            // At the opening geometry the cruiser can go straight to Venus.
            // The smaller packet can do it with a full hold two issues later.
            if hullID != .petrel && lane.id == .gardenPassage {
                let elapsed = game.now.elapsedSeconds + 180 * CoreLoopCommandHandler.gameDaySeconds
                try game.send(.advanceTime(to: GameTime(elapsedSeconds: elapsed)))
            }
            game.state.board = .posted(for: game.state, catalog: game.catalog)
            let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, destinations: [lane.destination])
            guard let plan = desk.jobs.first(where: { $0.offer.lane.id == lane.id })?.best else {
                Issue.record("No departure for \(hull.displayName) · \(lane.name)")
                continue
            }
            #expect(plan.forecast.net > 0 && plan.affordable, "\(hull.displayName) · \(lane.name)")
            try game.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: game.ship))
            #expect(game.state.activeJourney?.manifest.passenger?.profile?.id == passenger.id)
            let settled = try #require(try game.sleep().state.ledger.latest)
            #expect(settled.manifest.passenger?.profile?.art == passenger.art)
            #expect(settled.realizedNet == plan.forecast.net)
            #expect(settled.passengerFare == lane.passenger?.fare)
            let offer = try #require(plan.offer)
            #expect(settled.freightPayment == offer.freightPayout(at: settled.journey.arrivesAt))
            #expect(offer.freightPayout(at: offer.dueAt.addingDays(1)) == 0)
        }
    }

    @Test func theSlingPaysForRealMachineryAndLeavesTheRestOfTheHoldFree() throws {
        // An independent visit with the dealer's test budget. Do not
        // rewrite the working balance of an issued license.
        var game = try OrderTestRun()
        game.state = GameContent.coreLoop.initialState
        game.catalog = GameContent.coreLoop.catalog
        game.state.player.currentStation = mars
        game.state.player.credits = try #require(game.catalog.hulls[.yoke]).price + 12_000
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let terms = try game.state.purchaseQuote(for: .yoke, catalog: game.catalog)
        try game.send(.purchase(terms))
        let model = try #require(game.catalog.hulls[.yoke])
        #expect(model.dealers.contains(mars) && !model.dealers.contains(earth))
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let lift = try #require(desk.jobs.first { $0.offer.lane.id == "lift.pump-skids" })
        let plan = try #require(lift.best)
        #expect(plan.forecast.net > 0 && plan.affordable)
        #expect(!lift.offer.lane.accepts(game.catalog.hulls[.init(rawValue: "hull.gantry")]))
        #expect(game.state.maximumOrder(.buy, for: water, catalog: game.catalog) == 12)
        #expect(game.state.maximumOrder(.buy, for: machinery, catalog: game.catalog) == 18)
        try game.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: game.ship))
        let result = try game.sleep().state
        #expect(result.ledger.latest?.realizedNet == plan.forecast.net)
        #expect(result.player.boardedShip?.cargo.isEmpty == true)
    }
}
