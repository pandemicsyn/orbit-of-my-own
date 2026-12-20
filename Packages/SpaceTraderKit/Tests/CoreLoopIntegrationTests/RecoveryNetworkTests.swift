import Foundation
import GameContent
import GameCore
import OrbitalMechanics
import Testing

struct RecoveryNetworkTests {
    static let offsets = ProcessInfo.processInfo.environment["SPACE_TRADER_ECONOMY_SWEEP"] == "1"
        ? Array(stride(from: 0, to: 3_650, by: 30)) : [0, 60, 1_800, 3_630]
    private let scenario = GameContent.coreLoop
    private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    private let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())

    @Test(arguments: offsets)
    func allPortsAndFittingsCanRecoverFromEmptyTanksWithoutBankingFuel(offset: Int) throws {
        let scenario = try ReviewedShipyards.sample.get()
        let shipID = try #require(scenario.initialState.player.activeShip)
        let time = GameTime(elapsedSeconds: scenario.initialState.currentTime.elapsedSeconds + Int64(offset) * 86_400)
        let start = handler.transition(for: .advanceTime(to: time), from: scenario.initialState, catalog: scenario.catalog)
        // Recovery must still work when the ship needs service and a rack
        // leaves less room for fuel. Include every compatible builder part.
        let ships = scenario.catalog.hulls.values.flatMap { model -> [ShipState] in
            guard model.availability(at: time) != .announced else { return [] }
            let factory = model.stockShip(id: shipID, serial: 1)
            var worn = factory
            worn.condition = ShipWear.floor
            return [factory, worn] + model.systems.map { worn.configured(system: $0) }
        }
        for port in scenario.catalog.stations.keys {
            for hull in ships {
                for fitting in [nil, UtilityFitting.freightRack, .auxiliaryTank] {
                    var state = start.state
                    state.player.currentStation = port
                    state.player.credits = 0
                    var ship = hull.configured(with: fitting)
                    ship.fuel = 0
                    state.player.ownedShips[shipID] = ship
                    state.board = .posted(for: state, catalog: scenario.catalog)
                    let route = try #require(planner.sponsorship(for: state, catalog: scenario.catalog),
                                             "No sponsor for \(ship.displayName), \(ship.condition)%, \(ship.system?.spec.name ?? "stock"), \(ship.fuelCapacity) tank at \(port.rawValue)")
                    #expect(!route.needsSpace)
                    #expect(route.fuelProvided > 0 && route.fuelProvided <= ship.fuelCapacity)
                    let departure = handler.transition(
                        for: .sponsoredDeparture(destination: route.destination, waitUntil: route.waitUntil, ship: shipID),
                        from: state, catalog: scenario.catalog
                    )
                    let flight = try #require(departure.state.activeJourney)
                    #expect(flight.departedAt == (route.waitUntil ?? time))
                    #expect(flight.arrivesAt == route.arrival)
                    #expect(flight.fuelCommitted == route.fuelProvided)
                    let arrival = handler.transition(for: .advanceTime(to: route.arrival), from: departure.state, catalog: scenario.catalog)
                    #expect(arrival.state.player.credits == 120)
                    #expect(arrival.state.player.ownedShips[shipID]?.fuel == 0)
                    #expect(arrival.state.ledger.completedJobs == 0)
                    #expect(arrival.state.player.boardedShip?.record.captain.voyages == 1)
                    #expect(arrival.state.player.boardedShip?.record.captain.hauled == 1)
                    #expect(arrival.state.player.boardedShip?.system == ship.system)
                    #expect(arrival.state.player.boardedShip?.condition == max(ShipWear.floor, ship.condition - ship.wear(
                        for: flight.burnProfile, duration: flight.arrivesAt.elapsedSeconds - flight.departedAt.elapsedSeconds
                    )))
                }
            }
        }
    }

    @Test
    func sufficientCashForACheaperWindowDisqualifiesSponsorship() throws {
        let mercury = StationID(rawValue: "station.mercury-helios-forge")
        let venus = StationID(rawValue: "station.venus-aerostat-exchange")
        var state = scenario.initialState
        let id = try #require(state.player.activeShip)
        state.player.currentStation = mercury
        state.player.ownedShips[id]?.lots = []
        state.player.ownedShips[id]?.fuel = 0
        let price = try #require(scenario.catalog.stations[mercury]?.services.propellantUnitPrice)
        var verified = false
        for _ in 0..<12 {
            let flights = planner.routes(from: state, to: venus, catalog: scenario.catalog, profiles: [.economy])
            if let first = flights.first, first.departureElapsedSeconds > state.currentTime.elapsedSeconds {
                state.player.credits = first.fuelRequired * price
                #expect(planner.sponsorship(for: state, catalog: scenario.catalog) == nil)
                #expect(planner.departureAssistance(for: state, catalog: scenario.catalog)
                    == .window(first, topUpCost: state.player.credits))
                var waited = handler.transition(
                    for: .advanceTime(to: GameTime(elapsedSeconds: first.departureElapsedSeconds)),
                    from: state, catalog: scenario.catalog
                ).state
                #expect(planner.departureAssistance(for: waited, catalog: scenario.catalog) == nil)
                waited = handler.transition(for: .refuel(units: first.fuelRequired, station: mercury, ship: id),
                                             from: waited, catalog: scenario.catalog).state
                #expect(waited.player.credits == 0)
                let takeoff = handler.transition(for: .depart(destination: venus, burnProfile: first.burnProfile, ship: id),
                                                  from: waited, catalog: scenario.catalog)
                #expect(takeoff.result.wasAccepted)
                #expect(takeoff.state.activeJourney?.arrivesAt.elapsedSeconds == first.arrivalElapsedSeconds)
                state.player.credits -= 1
                let aid = try #require(planner.sponsorship(for: state, catalog: scenario.catalog))
                // The sealed crate weighs the same as a single cell. The
                // loaded window and burn may differ from the unfunded one.
                var loaded = state
                loaded.player.ownedShips[id]?.lots = [
                    CargoLot(commodity: CommodityID(rawValue: "commodity.fuel"), quantity: 1, unitCost: 0)
                ]
                let withCrate = try #require(planner.routes(
                    from: loaded, to: venus, catalog: scenario.catalog, profiles: [.economy]
                ).first)
                #expect(aid.destination == venus)
                #expect(aid.waitUntil?.elapsedSeconds == withCrate.departureElapsedSeconds)
                #expect(aid.fuelProvided == withCrate.fuelRequired)
                #expect(aid.arrival.elapsedSeconds == withCrate.arrivalElapsedSeconds)
                let bogus = handler.transition(for: .sponsoredDeparture(destination: venus, waitUntil: nil, ship: id),
                                               from: state, catalog: scenario.catalog)
                #expect(!bogus.result.wasAccepted)
                #expect(bogus.state == state)
                verified = true
                break
            }
            let time = GameTime(elapsedSeconds: state.currentTime.elapsedSeconds + 15 * 86_400)
            state = handler.transition(for: .advanceTime(to: time), from: state, catalog: scenario.catalog).state
        }
        #expect(verified)
    }

    @Test
    func aBurnBeyondTankCapacityCannotBeQuotedAsAPumpPurchase() throws {
        var state = scenario.initialState
        state.player.currentStation = StationID(rawValue: "station.mercury-helios-forge")
        let callisto = StationID(rawValue: "station.callisto-freeport")
        let quote = try planner.quote(destination: callisto, burnProfile: .express, ship: #require(state.player.activeShip),
                                      state: state, catalog: scenario.catalog)
        #expect(quote.feasibility == .exceedsTankCapacity)
        #expect(throws: CommandRejection.self) {
            try state.forecast(quote, catalog: scenario.catalog)
        }
    }

    @Test
    func starterCanPriceASpotReturnWhenMercuryContractsCloseBeforeTheWindow() throws {
        let mercury = StationID(rawValue: "station.mercury-helios-forge")
        let venus = StationID(rawValue: "station.venus-aerostat-exchange")
        var state = scenario.initialState
        let ship = try #require(state.player.activeShip)
        state.player.currentStation = mercury
        state.player.ownedShips[ship]?.lots = []
        state.player.ownedShips[ship]?.fuel = 80
        state.board = .posted(for: state, catalog: scenario.catalog)
        let date = GameTime(elapsedSeconds: state.currentTime.elapsedSeconds + 1_950 * 86_400)
        let dock = handler.transition(for: .advanceTime(to: date), from: state, catalog: scenario.catalog)
        let desk = FreightDesk(state: dock.state, catalog: scenario.catalog, planner: planner, destinations: [venus])
        #expect(desk.jobs.isEmpty)
        let returnLoad = try #require(desk.recommendations.first)
        #expect(returnLoad.offer == nil)
        #expect(returnLoad.waitSeconds > 0)
        let immediate = desk.advice(using: desk.jobs).shortlist(.spot, immediate: true)
        #expect(immediate.allSatisfy { $0.waitSeconds == 0 && $0.forecast.net <= 0 })
        #expect(returnLoad.forecast.net > 0)
        #expect(returnLoad.purchases.first?.commodity == CommodityID(rawValue: "commodity.machinery"))
        #expect(returnLoad.purchases.first?.quantity == 6)
    }

    @Test
    func mercuryReturnsAreQuotedAtActualIntercept() throws {
        let mercury = StationID(rawValue: "station.mercury-helios-forge")
        let venus = StationID(rawValue: "station.venus-aerostat-exchange")
        var state = scenario.initialState
        let id = try #require(state.player.activeShip)
        state.player.currentStation = venus
        state.player.ownedShips[id]?.fuel = 80
        let inbound = try #require(planner.routes(from: state, to: mercury, catalog: scenario.catalog, profiles: [.economy]).first)
        let projected = try #require(planner.onwardEconomy(after: inbound, to: venus, state: state, catalog: scenario.catalog))
        let expectedSales = try state.forecast(inbound, catalog: scenario.catalog).manifest.forecastSales
        let afterSales = try #require(planner.onwardEconomy(
            after: inbound, to: venus, state: state, catalog: scenario.catalog, unloading: expectedSales
        ))
        let wait = GameTime(elapsedSeconds: inbound.departureElapsedSeconds)
        state = handler.transition(for: .advanceTime(to: wait), from: state, catalog: scenario.catalog).state
        state = handler.transition(for: .depart(destination: mercury, burnProfile: .economy, ship: id), from: state, catalog: scenario.catalog).state
        let arrival = GameTime(elapsedSeconds: inbound.arrivalElapsedSeconds)
        state = handler.transition(for: .advanceTime(to: arrival), from: state, catalog: scenario.catalog).state
        let actual = try #require(planner.routes(from: state, to: venus, catalog: scenario.catalog, profiles: [.economy]).first)
        #expect(projected == actual)
        let planned = try #require(ArrivalReport(state: state, catalog: scenario.catalog)).defaultSelection
        let sale = try #require(ArrivalSale(state: state, selecting: planned, catalog: scenario.catalog)?.command)
        state = handler.transition(for: sale, from: state, catalog: scenario.catalog).state
        let empty = try #require(planner.routes(from: state, to: venus, catalog: scenario.catalog, profiles: [.economy]).first)
        #expect(afterSales == empty)
        #expect(empty.fuelRequired < actual.fuelRequired)
    }
}
