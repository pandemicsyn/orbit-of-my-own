import Foundation
import OrbitalMechanics
import Testing
@testable import GameCore

struct SpecialistEquipmentTests {
    let f = CoreLoopFixture()

    private var shrike: ShipHullDefinition {
        .init(id: .init(rawValue: "hull.shrike"), displayName: "Shrike", tier: .medium,
              hold: 18, tank: 120, dealers: [f.origin], capabilities: [.expressPost], passengerSeats: 1,
              dryMass: 70, driveRating: 90, coastBias: -0.7, systems: [.horizon, .salon])
    }

    private var bastion: ShipHullDefinition {
        .init(id: .init(rawValue: "hull.bastion"), displayName: "Bastion", builder: .meridian, tier: .large,
              hold: 160, tank: 158, dealers: [f.origin], capabilities: [.lineFreight],
              dryMass: 230, driveRating: 260, systems: [.coldDeck, .highBay])
    }

    private func lane(_ requires: Set<ShipCapability>, guest: Bool = false) -> FreightLane {
        .init("Dispatch", id: .init(rawValue: "lane.dispatch"), from: f.origin, to: f.destination,
              cargo: f.water, quantity: 2, payment: 500, days: 100, earlyDays: 60, earlyBonus: 10,
              priorityDays: 30, priorityBonus: 20, requires: requires,
              passenger: guest ? .init("May", role: "Envoy", fare: 100, request: "Privacy", arrival: "Welcome") : nil)
    }

    private func setup(_ model: ShipHullDefinition, lane: FreightLane) -> (GameCatalog, GameState) {
        var catalog = f.catalog, state = f.state
        catalog.hulls = [model.id: model]
        catalog.freightLanes = [lane]
        state.player.credits = 300_000
        state.player.ownedShips[f.ship] = ShipState(id: f.ship, model: model, displayName: "Test",
                                                   cargo: [f.water: 2], fuel: model.tank, condition: 100)
        state.board = .posted(for: state, catalog: catalog)
        return (catalog, state)
    }

    @Test func specialistPartsRequireModelApproval() {
        #expect(Shipbuilder.kite.systems == [.dart, .longwing])
        #expect(Shipbuilder.meridian.systems == [.stacker, .relay])
        #expect(ShipSystem.allCases.filter(\.isSpecialist).count == 5)
        let charter = ShipHullDefinition(id: f.hull, displayName: "Charter", builder: .init(rawValue: "Yard"),
                                         systems: Shipbuilder.kite.systems)
        #expect(charter.systems == [.dart, .longwing])
        #expect(f.catalog.hulls[f.hull]?.systems == charter.systems)
        let unauthorized = charter.stockShip(id: f.ship, serial: 1).configured(system: .salon)
        #expect(charter.passengerSeats(on: unauthorized) == 0)
        #expect(!charter.capabilities(on: unauthorized).contains(.luxuryCabin))
        #expect(shrike.systems == [.horizon, .salon])
        #expect(bastion.systems == [.coldDeck, .highBay])
        #expect(ShipSystem.allCases.allSatisfy { !$0.spec.effects.isEmpty })
    }

    @Test func derivativePremiumComparesStandardLicences() {
        for model in [shrike, bastion] {
            let systems = model.builder.systems
            #expect(NewShipDesign.capacityRatio(hold: model.hold, systems: systems, against: model) == 1)
            #expect(NewShipDesign.capacityRatio(hold: model.hold * 6 / 5, systems: systems, against: model) > 1.1)
        }
    }

    @Test func salonQualifiesAtSigningAndForTwoSeatOrders() throws {
        let job = lane([.luxuryCabin, .expressPost], guest: true)
        let (catalog, state) = setup(shrike, lane: job)
        try catalog.validateFreight()
        let offer = try #require(state.board.offers.first)
        #expect(throws: CommandRejection.self) { try state.checkReservation(offer, at: f.start, catalog: catalog) }
        let quote = try state.systemQuote(.salon, for: f.ship, catalog: catalog)
        #expect(quote.cost == 18_000 + ShipTier.medium.systemRigging)
        var fitted = state
        _ = try fitted.install(quote, catalog: catalog)
        try fitted.checkReservation(offer, at: f.start, catalog: catalog)
        let ship = try #require(fitted.player.boardedShip)
        #expect(ship.cargoCapacity == 12)
        #expect(shrike.passengerSeats(on: ship) == 2)
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        #expect(PassengerDesk(state: fitted, catalog: catalog, planner: planner).capacity == 2)
        #expect(shrike.capabilities(on: ship) == [.luxuryCabin, .passengerBerth, .expressPost])
        let party = PassengerParty(lead: .init(id: 1, name: "Kai", role: "Pilot"), purpose: "Leave",
                                   seats: 2, baggage: 1, fare: 200, bonus: 10, readyAt: f.start, boardBy: f.start)
        let cabin = CabinReservation(origin: f.origin, destination: f.destination, service: .longRange,
                                     postedAt: f.start, closesAt: f.start, priorityBy: f.start.addingDays(1),
                                     dueAt: f.start.addingDays(60), parties: [party])
        let leg = ScheduledLeg(origin: f.origin, destination: f.destination, burn: .standard, departure: f.start,
                               latestDeparture: f.start, cabin: cabin, maximumSpend: 0)
        try leg.check(for: ship, catalog: catalog)
        #expect(throws: CommandRejection.self) { try leg.check(for: ship.configured(system: nil), catalog: catalog) }
        var held = fitted
        let run = OrderRun(ship: f.ship, issued: f.start, instruction: .route([leg]))
        held.orders.revision = run.heldForReview("Delayed", at: f.start)
        try #require(held.orders.revision != nil)
        try held.checkOrders(catalog: catalog)
        let removal = try held.systemQuote(nil, for: f.ship, catalog: catalog)
        let result = f.handler().transition(for: .install(removal), from: held, catalog: catalog)
        #expect(result.state.orders.revision == nil && result.state.player.boardedShip?.system == nil)

        var journey = f.journey
        journey.manifest = FlightManifest(cargo: try ship.manifest(), passengers: .init(booking: cabin, arrival: journey.arrivesAt))
        fitted.player.currentStation = nil
        fitted.player.ownedShips[f.ship]?.fuel = journey.projectedArrivalFuel
        fitted.activeJourney = journey
        #expect(try fitted.restored(in: catalog).player.boardedShip?.system == .salon)
        fitted.player.ownedShips[f.ship]?.configuration.system = nil
        #expect(throws: CommandRejection.self) { try fitted.restored(in: catalog) }
    }

    @Test func oneMountCannotGrantTwoCertifications() {
        let model = ShipHullDefinition(id: f.hull, displayName: "Licensed", builder: .init(rawValue: "Charter"),
                                       passengerSeats: 1, systems: [.salon, .coldDeck])
        let (catalog, _) = setup(model, lane: lane([.luxuryCabin, .refrigeration], guest: true))
        #expect(throws: CommandRejection.self) { try catalog.validateFreight() }
    }

    @Test func refrigerationMustStayWithSignedCargo() throws {
        let job = lane([.refrigeration, .lineFreight])
        let (catalog, initial) = setup(bastion, lane: job)
        try catalog.validateFreight()
        var state = initial
        let offer = try #require(state.board.offers.first)
        let stock = try #require(state.player.boardedShip)
        #expect(!catalog.canHaul(job, on: stock))
        #expect(throws: CommandRejection.self) { try state.consign(offer.id, ship: f.ship, catalog: catalog) }
        _ = try state.install(state.systemQuote(.coldDeck, for: f.ship, catalog: catalog), catalog: catalog)
        let signed = try state.consign(offer.id, ship: f.ship, catalog: catalog)
        let cold = try #require(state.player.boardedShip)
        #expect(cold.cargoCapacity == 148 && catalog.canHaul(job, on: cold))
        #expect(throws: CommandRejection.self) { try state.systemQuote(.highBay, for: f.ship, catalog: catalog) }
        var restored = try state.restored(in: catalog)
        restored.player.ownedShips[f.ship] = cold.configured(system: nil)
        #expect(throws: CommandRejection.self) { try restored.restored(in: catalog) }
        _ = try state.releaseConsignment(signed.id)
        let high = try state.systemQuote(.highBay, for: f.ship, catalog: catalog).refitted
        #expect(high.cargoCapacity == 208 && !catalog.canHaul(job, on: high))
        #expect(high.configuration.performance(for: bastion, payload: 2, burn: .standard, fuelPenalty: 0).fuelScale >
                stock.configuration.performance(for: bastion, payload: 2, burn: .standard, fuelPenalty: 0).fuelScale)
    }

    @Test func rangeDriveAndSailTradeSpaceForDifferentFlightProfiles() throws {
        let long = shrike.stockShip(id: f.ship, serial: 1).configured(system: .horizon)
        #expect(long.cargoCapacity == 14 && long.fuelCapacity == 160)
        #expect(long.configuration.performance(for: shrike, payload: 0, burn: .standard, fuelPenalty: 0).coastBias < shrike.coastBias)
        let bird = ShipHullDefinition(id: .init(rawValue: "hull.albatross"), displayName: "Albatross", tier: .epic,
                                      hold: 26, tank: 220, capabilities: [.expressPost, .deepPacket], passengerSeats: 2,
                                      dryMass: 100, driveRating: 120, coastBias: -1, systems: [.sunfoil, .salon])
        let stock = bird.stockShip(id: f.ship, serial: 1)
        #expect(bird.passengerSeats(on: stock.configured(system: .salon)) == 2)
        let sail = stock.configured(system: .sunfoil)
        let flight = sail.configuration.performance(for: bird, payload: 20, burn: .standard, fuelPenalty: 0)
        #expect(flight.fuelScale < 0.7 && flight.coastBias > bird.coastBias)
        #expect(sail.cargoCapacity == 21 && bird.capabilities(on: sail) == bird.capabilities)
        let (catalog, state) = setup(bird, lane: lane([.deepPacket]))
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        func quote(_ ship: ShipState) throws -> TransferQuote {
            var demo = state
            demo.player.ownedShips[f.ship] = ship
            return try planner.quote(destination: f.destination, burnProfile: .standard, ship: f.ship,
                                     state: demo, catalog: catalog, searchForWindow: false)
        }
        let plain = try quote(stock), rigged = try quote(sail)
        #expect(rigged.flightDurationSeconds > plain.flightDurationSeconds)
        #expect(rigged.fuelRequired < plain.fuelRequired)
    }
}
