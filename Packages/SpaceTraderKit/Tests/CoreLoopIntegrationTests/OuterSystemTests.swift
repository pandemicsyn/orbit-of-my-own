import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let freeport = StationID(rawValue: "station.callisto-freeport")
private let titan = StationID(rawValue: "station.titan-stillwater")
private let neptune = StationID(rawValue: "station.neptune-far-sound")
private let water = CommodityID(rawValue: "commodity.water")
private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

/// Keep buying, booking, travel, settlement and the save validator real.
/// Supply a stock ship at a named dealer in place of a long career setup.
private func board(_ model: String, at station: StationID, credits: Int = 40_000) throws -> OrderTestRun {
    var game = try OrderTestRun(sellSpare: false)
    let registry = try #require(game.catalog.registry)
    let license = try #require(game.state.captain?.license)
    game.state.captain = CaptainRecord(license: license, at: game.now, balance: credits, port: ceres, registry: registry)
    let start = game.now
    game.state.captain?.visit(station, at: start, registry: registry)
    let hull = try #require(game.catalog.hulls[ShipHullID(rawValue: "hull." + model)])
    let id = game.ship
    game.state.player.currentStation = station
    game.state.player.credits = credits
    game.state.player.ownedShips[id] = hull.stockShip(id: id, serial: 1)
    game.state.recordPurchase(hull.id, catalog: game.catalog)
    game.state.board = .posted(for: game.state, catalog: game.catalog)
    return game
}

struct OuterSystemTests {
    @Test func comparingSpotLoadsMatchesIndependentQuotesAcrossPortsFuelBudgetsAndDates() throws {
        var game = try board("narwhal", at: titan, credits: 7_500)
        let ship = game.ship
        game.state.player.ownedShips[ship]?.fuel = 15
        let simultaneous = GameTransferPlanner(transferQuoting: ArrivalQuoter(
            at: game.now.addingDays(80).elapsedSeconds
        ))
        // The controlled quote gives different buyers the same arrival date.
        // The normal planner also varies fuel and arrival time with cargo mass.
        for clock in [simultaneous, planner] {
            let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: clock, windows: false,
                                   profiles: [.economy, .standard], destinations: [freeport, neptune])
            let plans = desk.singleLoads(using: [], cabins: false, reserve: 4)
            #expect(Set(plans.map(\.destination)) == [freeport, neptune])
            #expect(plans.contains { $0.purchases.first?.commodity == .methane })
            #expect(plans.contains { $0.purchases.first?.commodity == .film })
            for plan in plans {
                let buy = try #require(plan.purchases.first)
                let direct = try game.state.loadPlan(for: plan.forecast.quote, buying: [buy.commodity: buy.quantity],
                                                     catalog: game.catalog, planner: clock, sale: .goods([buy.commodity]))
                #expect(plan == direct)
            }
        }
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
        let first = desk.singleLoads(using: [], cabins: false)
        try game.send(.buy(commodity: .methane, quantity: 4, station: titan, ship: ship))
        let updated = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
        #expect(updated.singleLoads(using: [], cabins: false) != first)
        #expect(desk.singleLoads(using: [], cabins: false) == first)
    }

    @Test func aRackCannotCarryLiquidsAndTheTwoTankProductsShareOnlyTheInsulatedSpace() throws {
        var game = try board("narwhal", at: titan)
        let catalog = game.catalog, ship = game.ship
        try game.send(.buy(commodity: .methane, quantity: 60, station: titan, ship: ship))
        try game.send(.buy(commodity: .helium, quantity: 24, station: titan, ship: ship))
        let loaded = try #require(game.state.player.boardedShip)
        let hold = try catalog.stowage(of: loaded)
        #expect(hold.reserved == 84 && hold.generalFree == 28 && hold.reservedFree == 0)
        for fitting in UtilityFitting.allCases {
            let changed = loaded.configured(with: fitting)
            #expect(catalog.availableVolume(on: changed, for: .methane) == 0)
            #expect(catalog.availableVolume(on: changed, for: .helium) == 0)
            #expect(catalog.availableVolume(on: changed, for: .film) == changed.cargoCapacity - 84)
        }
        for id in [CommodityID.helium, .methane] {
            game.reject(.buy(commodity: id, quantity: 1, station: titan, ship: ship))
            #expect(game.state.maximumOrder(.buy, for: id, catalog: catalog) == 0)
        }
        try game.send(.buy(commodity: .film, quantity: 14, station: titan, ship: ship))
        game.reject(.buy(commodity: water, quantity: 1, station: titan, ship: ship))
        let full = try #require(game.state.player.boardedShip)
        #expect(try catalog.stowage(of: full).units == 112)
        try game.send(.sell(commodity: .methane, quantity: 2, station: titan, ship: ship))
        #expect(game.state.maximumOrder(.buy, for: .helium, catalog: catalog) == 2)
        #expect(game.state.maximumOrder(.buy, for: water, catalog: catalog) == 0)
        try game.send(.buy(commodity: .helium, quantity: 2, station: titan, ship: ship))
        #expect(try game.sleep(0).state == game.state)
        var over = loaded
        over.lots.append(CargoLot(commodity: .helium, quantity: 1, unitCost: 34))
        #expect(throws: CommandRejection.self) { try catalog.stowage(of: over) }
    }

    @Test func anItineraryMayOnlyPromiseEachInsulatedSlotOnce() throws {
        var game = try board("narwhal", at: titan)
        let hull = try #require(game.state.player.boardedShip)
        let departure = game.now.addingDays(2)
        var leg = ScheduledLeg(origin: titan, destination: neptune, burn: .economy, departure: departure,
                               latestDeparture: departure, purchases: [
                                .init(item: .methane, quantity: 50, unitCeiling: 300),
                                .init(item: .helium, quantity: 50, unitCeiling: 300)
                               ], maximumSpend: 30_000)
        #expect(throws: CommandRejection.self) { try leg.check(for: hull, catalog: game.catalog) }
        game.reject(.schedule(.route([leg]), ship: game.ship))
        leg.purchases[1].quantity = 34
        try leg.check(for: hull, catalog: game.catalog)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let resumed = try game.sleep(0)
        #expect(resumed.state.orders.active?.leg == leg)
    }

    @Test(arguments: ["sounding", "skiff", "caravel", "massif"])
    func refrigerationOreBinsAndCellRacksAreNotGasTanks(_ name: String) throws {
        let game = try board(name, at: neptune)
        let cargo = try #require(game.state.player.boardedShip)
        let lane = try #require(game.catalog.freightLanes.first { $0.id.rawValue == "outer.cold" })
        #expect(!game.catalog.canHaul(lane, on: cargo))
        let id = game.ship
        game.reject(.buy(commodity: .helium, quantity: 1, station: neptune, ship: id))
        let limit = PurchaseLimit(item: .methane, quantity: 1, unitCeiling: 200)
        let order = LimitOrder(station: neptune, buy: limit, maximumSpend: 500, through: game.now.addingDays(30))
        game.reject(.schedule(.purchase(order), ship: id))
        var altered = cargo
        altered.lots = [CargoLot(commodity: .methane, quantity: 1, unitCost: 1)]
        #expect(throws: CommandRejection.self) { try game.catalog.stowage(of: altered) }
        let route = try planner.quote(destination: titan, burnProfile: .economy, ship: id, state: game.state,
                                      catalog: game.catalog, departure: game.now)
        #expect(throws: (any Error).self) {
            try game.state.loadPlan(for: route, buying: [.helium: 1], catalog: game.catalog, planner: planner)
        }
        #expect(try game.state.loadPlan(for: route, buying: [.pumps: 1], catalog: game.catalog, planner: planner)
            .purchases.first?.commodity == .pumps)
    }

    @Test(arguments: ["narwhal", "leviathan"])
    func bothCarriersHaveRealPaidWorkOnBothSidesOfTheGasLine(_ name: String) throws {
        var game = try board(name, at: neptune)
        let line = StandingOrders(home: neptune, otherPort: titan, priority: .perTrip, pace: .flight,
                                  trips: 4, maximumSpend: 28_000, cashReserve: 4_000,
                                  fuelReserve: 4, minimumNet: 1_000, waitDays: 45, service: true)
        let planned = try planner.nextStandingLoad(line, from: game.state, catalog: game.catalog)
        #expect(planned.plan.offer?.commodity == .helium)
        #expect(planned.plan.offer?.quantity == (name == "leviathan" ? 202 : 78))
        let before = game.state.player.credits
        try game.send(.schedule(.standing(line), ship: game.ship))
        let offline = try game.sleep(86_400)
        for index in 0..<line.trips {
            let flight = try #require(game.state.activeJourney)
            let contract = try #require(flight.manifest.contract)
            #expect(contract.commodity == (index.isMultiple(of: 2) ? .helium : .methane))
            #expect(flight.projectedArrivalFuel >= line.fuelReserve)
            #expect(flight.manifest.forecastNet > 1_000)
            try game.send(.advanceTime(to: flight.arrivesAt))
        }
        #expect(game.state == offline.state)
        #expect(game.state.player.credits > before + 4_000)
        #expect(game.state.orders.standing?.arrived == line.trips)
        #expect(game.state.player.boardedShip?.lots.isEmpty == true)
        #expect(game.state.ledger.paidTrips == line.trips)
        #expect(game.state.player.currentStation == neptune)
    }

    @Test func aDeliveryFromTitanCreatesPayingWorkAtAnEmptyFreeport() throws {
        var game = try board("leviathan", at: titan)
        let catalog = game.catalog
        let original = try #require(game.state.player.boardedShip)
        var refit = original.configured(system: .rime).configured(with: .freightRack)
        refit.fuel = refit.fuelCapacity
        game.state.player.ownedShips[game.ship] = refit
        try game.send(.advanceTime(to: game.now.addingDays(5_000)))
        let stock = try game.state.pricing(at: freeport, for: .methane, catalog: catalog)
        #expect(stock.listing.stock == 0)

        func immediateLoad(_ id: String) throws -> LoadPlan {
            let desk = FreightDesk(state: game.state, catalog: catalog, planner: planner, windows: false)
            let job = try #require(desk.jobs.first { $0.offer.lane.id.rawValue == id }, "Expected \(id)")
            let plan = try #require(job.best)
            #expect(plan.forecast.net > 0 && plan.affordable)
            return plan
        }

        let season = try immediateLoad("outer.poly-season")
        let offer = try #require(season.offer)
        try game.send(.buy(commodity: .methane, quantity: offer.quantity, station: titan, ship: game.ship))
        try game.send(.signAndDepart(offer: offer.id, burnProfile: season.forecast.quote.burnProfile, ship: game.ship))
        let arrival = try #require(game.state.activeJourney).arrivesAt
        var idle = game
        try game.send(.advanceTime(to: arrival))
        let available = try game.state.pricing(at: freeport, for: .methane, catalog: catalog).listing.stock
        #expect(available >= offer.quantity)

        let onward = try immediateLoad("outer.buffer")
        #expect(onward.destination == neptune && onward.offer?.quantity == 78)
        try game.send(.schedule(.route([ScheduledLeg(plan: onward)]), ship: game.ship))
        #expect(try game.state.pricing(at: freeport, for: .methane, catalog: catalog).listing.stock == available - 78)
        let delivery = try #require(game.state.activeJourney).arrivesAt
        try game.send(.advanceTime(to: delivery))
        try idle.send(.advanceTime(to: delivery))
        let received = try game.state.pricing(at: neptune, for: .methane, catalog: catalog).listing.stock
        let without = try idle.state.pricing(at: neptune, for: .methane, catalog: catalog).listing.stock
        #expect(received == without + 78)
        #expect(game.state.ledger.paidTrips == 2)
    }

    @Test func theDryReturnCargoAndTheColdPlantRespondToRealDeliveries() throws {
        var game = try board("cicada", at: freeport)
        try game.send(.advanceTime(to: game.now.addingDays(850)))
        let catalog = game.catalog
        try game.send(.buy(commodity: .film, quantity: 12, station: freeport, ship: game.ship))
        try game.send(.depart(destination: neptune, burnProfile: .economy, ship: game.ship))
        try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
        let date = game.now.addingDays(80)
        var idle = game
        let denied = try #require(game.state.factories(at: neptune, catalog: catalog).first { $0.id == "outer.separation" })
        #expect(denied.missing.contains(.film))
        try game.send(.sell(commodity: .film, quantity: 12, station: neptune, ship: game.ship))
        let resumed = try #require(game.state.factories(at: neptune, catalog: catalog).first { $0.id == "outer.separation" })
        #expect(resumed.outputMilli > denied.outputMilli)
        try idle.send(.advanceTime(to: date))
        try game.send(.advanceTime(to: date))
        let filled = try game.state.pricing(at: neptune, for: .helium, catalog: catalog)
        let stalled = try idle.state.pricing(at: neptune, for: .helium, catalog: catalog)
        #expect(filled.listing.stockMilli > stalled.listing.stockMilli)
        #expect(try #require(filled.ask) < #require(stalled.ask))
        let jobs = FreightDesk(state: game.state, catalog: catalog, planner: planner, windows: false).jobs
        #expect(jobs.contains { $0.offer.commodity == .pumps && ($0.best?.forecast.net ?? 0) > 0 })
    }

    @Test func aCharteredSevenPortFlightOpensBothNewWarehousesExactlyOnce() throws {
        var game = try OrderTestRun()
        let leg = try game.first()
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let original = game.catalog
        let updated = try original.installingContent(GameContent.coldChain(), at: game.now)
        try game.state.openCharters(from: original, in: updated)
        game.catalog = updated
        let expected = game.state
        let revision = try #require(game.catalog.expansions.last)
        #expect(Set(revision.ports) == [titan, neptune])
        #expect(Set(revision.goods) == [.methane, .helium, .film, .pumps])
        for port in revision.ports { game.state.markets[port] = nil }
        for port in game.state.markets.keys {
            for item in revision.goods { game.state.markets[port]?.listings[item] = nil }
        }
        game.state.networkRevision = game.catalog.expansions.count - 1
        let reopened = try game.sleep(0)
        #expect(reopened.state == expected)
        game.state = reopened.state
        #expect(try game.sleep(0).state == expected)
        game.state.markets[neptune]?.listings[.helium] = nil
        #expect(throws: OfflineReconciliationError.self) { try game.sleep(0) }
    }
}
