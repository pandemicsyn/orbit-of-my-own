import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let water = CommodityID(rawValue: "commodity.water")
private let ore = CommodityID(rawValue: "commodity.ore")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let calculator = DeterministicTransferCalculator()
private let planner = GameTransferPlanner(transferQuoting: calculator)
private let handler = CoreLoopCommandHandler(transferQuoting: calculator)
private let packet = ShipID(rawValue: "ship.player.cicada")

private struct YardClock: UnixWallClock {
    let elapsed: Int64
    func nowUnixSeconds() -> Int64 { elapsed }
}

struct Yard {
    var state = GameContent.coreLoop.initialState
    var catalog = GameContent.coreLoop.catalog
    var ship: ShipState { state.player.boardedShip! }
    var port: StationID { state.player.currentStation! }

    init(at port: StationID = ceres, credits: Int = 100_000, hull: ShipHullID = .cicada) {
        if hull != .cicada {
            let model = catalog.hulls[hull]!
            var boat = model.stockShip(id: packet, serial: 1)
            boat.fuel = model.tank - 12
            boat.condition = 94
            boat.lots = ship.lots
            state.player.ownedShips[packet] = boat
        }
        state.player.currentStation = port
        state.player.credits = credits
        state.worldSeed = 21
    }

    mutating func send(_ command: GameCommand) throws {
        let reply = handler.transition(for: command, from: state, catalog: catalog)
        if case .rejected(let failure) = reply.result { throw failure }
        state = reply.state
        try state.checkLocations(catalog: catalog)
    }

    func reject(_ command: GameCommand, _ reason: CommandRejectionReason? = nil,
                location: SourceLocation = #_sourceLocation) {
        let reply = handler.transition(for: command, from: state, catalog: catalog)
        guard case .rejected(let failure) = reply.result else {
            Issue.record("Expected rejection", sourceLocation: location)
            return
        }
        if let reason { #expect(failure.reason == reason, sourceLocation: location) }
        #expect(reply.state == state, sourceLocation: location)
        #expect(reply.events.isEmpty, sourceLocation: location)
    }

    mutating func reload(away: Int64 = 0) throws {
        let save = SaveEnvelope(savedAtUnixSeconds: 0, state: state)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(save))
        #expect(copy == save)
        state = try OfflineReconciler(clock: YardClock(elapsed: away))
            .reconcile(copy, catalog: catalog, commandHandler: handler).state
    }

    func offer(_ model: String, trading: ShipID? = nil) throws -> ShipPurchase {
        try state.purchaseQuote(for: ShipHullID(rawValue: "hull." + model), trading: trading, catalog: catalog)
    }

    func part(_ system: ShipSystem?, ship: ShipID? = nil) throws -> OutfitQuote {
        try state.systemQuote(system, for: ship ?? self.ship.id, catalog: catalog)
    }

    mutating func fly(to destination: StationID, burn: BurnProfile = .economy) throws {
        if ship.fuel < ship.fuelCapacity {
            try send(.refuel(units: ship.fuelCapacity - ship.fuel, station: port, ship: ship.id))
        }
        try send(.depart(destination: destination, burnProfile: burn, ship: ship.id))
        let flight = try #require(state.activeJourney)
        try send(.advanceTime(to: flight.arrivesAt))
    }
}

struct ShipOwnershipTests {
    @Test func twoMountQuoteChecksTheFinalTankAndCommitsBothPartsOnce() throws {
        var game = Yard(hull: .pipit)
        let model = try #require(game.catalog.hulls[game.ship.hull])
        game.state.ledger.completedJobs = 2
        // The rack alone would leave fuel outside the tank. Longwing makes
        // the complete work order valid, regardless of selection order.
        try game.send(.refuel(units: 12, station: ceres, ship: packet))
        game.reject(.refit(.freightRack, ship: packet), .capacityConflict)
        let proposed = ShipPlanFit(system: .longwing, utility: .freightRack)
        let start = game.state
        let quote = try start.outfitQuote(proposed, for: packet, catalog: game.catalog)
        #expect(quote.refitted.fuelCapacity == model.tank + 4)
        #expect(quote.refitted.cargoCapacity == model.hold + 8)
        #expect(quote.rigging == model.tier.systemRigging + model.tier.utilityRigging)
        #expect(quote.cost == quote.rigging + game.state.systemPrice(.longwing) + game.state.fittingPrice)
        #expect(game.state == start)
        try game.send(.install(quote))
        #expect(ShipPlanFit(game.ship) == proposed)
        #expect(game.ship.record.entries.count == quote.ship.record.entries.count + 1)
        #expect(game.state.ledger.cash.fittings == quote.cost)
        #expect(game.state.player.credits == start.player.credits - quote.cost)
        game.reject(.install(quote))
        let remove = try game.state.outfitQuote(.stock, for: packet, catalog: game.catalog)
        try game.send(.install(remove))
        #expect(game.state.player.storedSystem(.longwing, at: ceres) == 1)
        #expect(game.state.player.stored(.freightRack, at: ceres) == 1)
        let again = try game.state.outfitQuote(proposed, for: packet, catalog: game.catalog)
        #expect(again.cost == 0)
        try game.send(.install(again))
        #expect(game.state.player.storedSystem(.longwing, at: ceres) == 0)
        #expect(game.state.player.stored(.freightRack, at: ceres) == 0)
        #expect(game.state.ledger.cash.fittings == quote.cost)
    }

    @Test func refusedWorkOrdersNeverHalfInstallOrConsumeLockerParts() throws {
        var game = Yard(hull: .pipit)
        let proposed = ShipPlanFit(system: .dart, utility: .freightRack)
        #expect(throws: CommandRejection.self) {
            try game.state.outfitQuote(proposed, for: packet, catalog: game.catalog)
        }
        game.state.ledger.completedJobs = 2
        try game.state.player.storeSystem(.dart, at: ceres)
        let quote = try game.state.outfitQuote(proposed, for: packet, catalog: game.catalog)
        #expect(quote.builder.parts == 0)
        game.state.player.credits = quote.cost - 1
        game.reject(.install(quote), .staleQuote)
        let short = try game.state.outfitQuote(proposed, for: packet, catalog: game.catalog)
        game.reject(.install(short), .insufficientCredits)
        #expect(game.state.player.storedSystem(.dart, at: ceres) == 1)
        #expect(ShipPlanFit(game.ship) == .stock)
        game.state.player.credits = 100_000
        game.state.ledger.cash.fittings = Int.max
        game.reject(.install(quote))
        #expect(game.state.player.storedSystem(.dart, at: ceres) == 1)
        #expect(ShipPlanFit(game.ship) == .stock)
    }

    @Test func futureHullInheritsBuilderEquipmentAndAllOwnershipFeatures() throws {
        var game = Yard()
        let model = ShipHullDefinition(
            id: .init(rawValue: "hull.test-sparrow"), displayName: "Sparrow", builder: .meridian,
            hold: 32, tank: 102, price: 6_100, dealers: [ceres],
            dryMass: 98, driveRating: 115
        )
        game.catalog.hulls[model.id] = model
        #expect(model.systems == [.stacker, .relay])
        #expect(model.design == ShipDesign())
        #expect(model.asset == "ship.test-sparrow.docked")
        #expect(AssetManifest.shipArt(in: game.catalog).contains(AssetID(rawValue: model.asset)))
        #expect(game.catalog.suppliers(of: .relay).contains(ceres))
        let used = try #require(game.state.usedShips(at: ceres, catalog: game.catalog).first { $0.ship.hull == model.id })
        try game.send(.purchase(try game.state.purchaseQuote(listing: used.id, catalog: game.catalog)))
        let id = game.ship.id
        try game.send(.customize(ship: id, name: "  L’Étoile 9  ", livery: .lagoon))
        try game.send(.service(try game.state.serviceQuote(for: id, catalog: game.catalog)))
        let plain = game.ship
        let preview = try game.part(.stacker)
        try game.send(.install(preview))
        #expect(game.ship.displayName == "L’Étoile 9")
        #expect(game.ship.livery == .lagoon)
        #expect(game.ship.cargoCapacity == 44)
        #expect(game.ship.condition == 100)
        let baseline = try #require(game.state.loadTrial(plain, at: ceres, to: mars, loading: water, burn: .economy,
                                                         catalog: game.catalog, planner: planner))
        let trial = try #require(game.state.loadTrial(game.ship, at: ceres, to: mars, loading: water, burn: .economy,
                                                      catalog: game.catalog, planner: planner))
        #expect(baseline.quantity == 16 && trial.quantity == 22)
        try game.send(.buy(commodity: water, quantity: trial.quantity, station: ceres, ship: id))
        #expect(throws: CommandRejection.self) { try game.part(.relay) }
        try game.fly(to: mars)
        let actual = try #require(game.state.ledger.latest)
        #expect(actual.journey.fuelCommitted == trial.full.fuelRequired)
        #expect(actual.journey.arrivesAt.elapsedSeconds == trial.full.arrivalElapsedSeconds)
        try game.reload()
        #expect(game.ship.record.captain.hauled == 44)
        #expect(game.ship.record.lifetime.voyages == used.ship.record.lifetime.voyages + 1)
        #expect(game.ship.record.formerOwners == used.ship.record.formerOwners)
        #expect(game.ship.registration == plain.registration)
        #expect(game.ship.system == .stacker)
        #expect(game.ship.condition == 99)
        #expect(100_000 + game.state.ledger.cash.change == game.state.player.credits)
    }

    @Test func aSpecializedVariantCanRestrictItsBuilderMount() throws {
        var game = Yard()
        let model = ShipHullDefinition(
            id: .init(rawValue: "hull.test-express"), displayName: "Express", builder: .meridian,
            hold: 30, tank: 88, price: 6_400, dealers: [ceres], dryMass: 94, driveRating: 125,
            asset: "ship.express.docked", systems: [.relay]
        )
        game.catalog.hulls[model.id] = model
        game.state.player.ownedShips[packet] = model.stockShip(id: packet, serial: 1)
        #expect(model.systems == [.relay])
        #expect(throws: CommandRejection.self) { try game.part(.stacker) }
        #expect(throws: CommandRejection.self) { try game.part(.dart) }
        try game.send(.install(try game.part(.relay)))
        #expect(game.ship.system == .relay)
        try game.reload()
        #expect(game.ship.system == .relay)
        game.state.player.ownedShips[packet] = game.ship.configured(system: .stacker)
        game.reject(.park(ship: packet), .invalidState)
    }

    @Test func registrationLocalityAndServiceAreQuoteBound() throws {
        var game = Yard()
        for name in ["", "    ", "–", "a\nb", "a\u{202E}b", String(repeating: "x", count: 23)] {
            game.reject(.customize(ship: packet, name: name, livery: .solar), .invalidName)
        }
        let original = game.ship
        let service = try game.state.serviceQuote(for: packet, catalog: game.catalog)
        try game.send(.park(ship: packet))
        game.reject(.service(service), .staleQuote)
        try game.send(.customize(ship: packet, name: "Little Bear", livery: .solar))
        let parked = try game.state.serviceQuote(for: packet, catalog: game.catalog)
        try game.send(.service(parked))
        game.reject(.service(parked))
        #expect(game.state.player.activeShip == nil)
        try game.send(.install(try game.part(.relay, ship: packet)))
        try game.reload()
        try game.send(.board(ship: packet))
        #expect(game.ship.registration == original.registration)
        #expect(game.ship.record.serviceSpend == parked.cost)
        #expect(game.state.ledger.cash.service == parked.cost)
        #expect(game.ship.lots == original.lots && game.ship.fuel == original.fuel)
        try game.send(.park(ship: packet))
        let ticket = try #require(planner.starlinerOptions(for: game.state, catalog: game.catalog)[mars]?.cheapest)
        let before = game.state.player.ownedShips[packet]
        try game.send(.book(ticket))
        game.reject(.customize(ship: packet, name: "Stolen", livery: .glacier), .shipInTransit)
        try game.send(.advanceTime(to: ticket.arrival))
        game.reject(.customize(ship: packet, name: "Stolen", livery: .glacier), .wrongStation)
        #expect(throws: CommandRejection.self) { try game.part(.stacker, ship: packet) }
        #expect(game.state.player.ownedShips[packet] == before)
    }
    @Test func usedStockIsRegionalStableAndTurnsOverWithoutDuplicates() throws {
        var game = Yard()
        let local = game.state.usedShips(at: ceres, catalog: game.catalog)
        let elsewhere = game.state.usedShips(at: mars, catalog: game.catalog)
        #expect(Set(local.map(\.ship.hull)) == Set(game.catalog.hulls.values.filter { $0.dealers.contains(ceres) }.map(\.id)))
        #expect(Set(local.map(\.id)).isDisjoint(with: elsewhere.map(\.id)))
        let sale = try #require(local.first)
        let terms = try game.state.purchaseQuote(listing: sale.id, catalog: game.catalog)
        #expect(sale.ship.fuel < sale.ship.fuelCapacity)
        #expect(sale.ship.record.captain.voyages == 0 && sale.ship.record.lifetime.voyages > 0)
        #expect(!sale.ship.record.formerOwners.isEmpty && sale.ship.record.survey != nil)
        try game.reload()
        try game.send(.advanceTime(to: game.state.nextUsedRotation.addingDays(-1)))
        #expect(local == game.state.usedShips(at: ceres, catalog: game.catalog))
        var expired = game
        try expired.send(.advanceTime(to: game.state.nextUsedRotation))
        expired.reject(.purchase(terms), .staleQuote)
        #expect(Set(local.map(\.id)).isDisjoint(with: expired.state.usedShips(at: ceres, catalog: expired.catalog).map(\.id)))
        try game.send(.purchase(terms))
        try game.reload()
        game.reject(.purchase(terms), .staleQuote)
        #expect(game.ship.id == sale.id)
        #expect(game.state.player.ownedShips[packet]?.berth == ceres)
        #expect(!game.state.usedShips(at: ceres, catalog: game.catalog).contains { $0.id == sale.id })
        #expect(game.state.ledger.cash.change == -terms.price)
        #expect(game.ship.record.lifetime == sale.ship.record.lifetime)
    }

    @Test func buybackRetainsSerialHistoryAndStoresTheSystemOnce() throws {
        var game = Yard(hull: .pipit)
        game.state.player.ownedShips[packet]?.lots = []
        try game.send(.customize(ship: packet, name: "My Kite", livery: .orchid))
        try game.send(.install(try game.part(.longwing)))
        try game.send(.refuel(units: 28, station: ceres, ship: packet))
        try game.fly(to: mars)
        let before = game.ship
        let trade = try game.offer("mule", trading: packet)
        #expect(trade.storedSystem == .longwing)
        try game.send(.customize(ship: packet, name: "Finch", livery: .orchid))
        game.reject(.purchase(trade), .staleQuote)
        try game.send(.purchase(try game.offer("mule", trading: packet)))
        let returned = try #require(game.state.usedShips(at: mars, catalog: game.catalog).first { $0.id == packet })
        #expect(returned.isTradeIn && returned.price > trade.allowance)
        #expect(returned.ship.installedModules.isEmpty)
        #expect(returned.ship.fuelCapacity == 82)
        #expect(returned.ship.fuel == min(82, before.fuel))
        #expect(returned.ship.record.captain == before.record.captain)
        #expect(returned.ship.displayName == "Finch" && returned.ship.livery == .orchid)
        #expect(game.state.player.storedSystem(.longwing, at: mars) == 1)
        try game.reload()
        try game.send(.advanceTime(to: game.state.nextUsedRotation))
        let terms = try game.state.purchaseQuote(listing: packet, catalog: game.catalog)
        try game.send(.purchase(terms))
        game.reject(.purchase(terms), .staleQuote)
        let install = try game.part(.longwing)
        #expect(install.cost == 0)
        try game.send(.install(install))
        #expect(game.state.player.storedSystem(.longwing, at: mars) == 0)
        #expect(game.ship.fuelCapacity == 98)
        #expect(game.ship.record.captain == before.record.captain)
        #expect(game.state.player.credits == 100_000 + game.state.ledger.cash.change)
        try game.reload()
    }

    @Test func componentOwnershipAndSwapsRespectLocationCargoAndFuel() throws {
        var game = Yard(hull: .pipit)
        #expect(throws: CommandRejection.self) { try game.part(.rime) }
        let first = try game.part(.longwing)
        try game.send(.install(first))
        game.reject(.install(first))
        try game.send(.refuel(units: 28, station: ceres, ship: packet))
        #expect(throws: CommandRejection.self) { try game.part(nil) }
        #expect(throws: CommandRejection.self) { try game.part(.dart) }
        try game.fly(to: earth)
        #expect(try game.part(.dart).cost == ShipSystem.dart.spec.price)
        try game.send(.install(try game.part(.dart)))
        #expect(game.state.player.storedSystem(.longwing, at: earth) == 1)
        #expect(game.state.player.storedSystem(.longwing, at: ceres) == 0)
        try game.send(.install(try game.part(.longwing)))
        #expect(game.state.player.storedSystem(.dart, at: earth) == 1)
        try game.fly(to: .init(rawValue: "station.venus-aerostat-exchange"))
        #expect(throws: CommandRejection.self) { try game.part(.dart) }
        try game.send(.install(try game.part(nil)))
        #expect(try game.part(.longwing).cost == 0)
        var poor = Yard(credits: 0, hull: .pipit)
        poor.reject(.install(try poor.part(.longwing)), .insufficientCredits)
        poor.reject(.service(try poor.state.serviceQuote(for: packet, catalog: poor.catalog)), .insufficientCredits)
        poor.state.player.ownedShips[packet]?.condition = -1
        poor.reject(.park(ship: packet), .invalidState)
    }

    @Test func flownUnitsAndLateSalesStayWithTheRightSerialAfterParking() throws {
        var game = Yard()
        try game.fly(to: mars)
        #expect(game.ship.record.captain.voyages == 1 && game.ship.record.captain.hauled == 8)
        #expect(game.ship.record.captain.revenue == 0)
        #expect(game.ship.condition == 93)
        try game.send(.sell(commodity: water, quantity: 1, station: mars, ship: packet))
        let parked = game.ship
        try game.send(.purchase(try game.offer("mule")))
        for _ in 0..<14 {
            try game.fly(to: game.port == mars ? earth : mars)
        }
        #expect(game.state.ledger.voyages.count == 13)
        #expect(game.ship.record.captain.voyages == 14)
        #expect(game.ship.record.captain.hauled == 0)
        let other = game.ship
        try game.reload()
        try game.send(.board(ship: packet))
        #expect(game.ship == parked)
        try game.send(.buy(commodity: water, quantity: 2, station: mars, ship: packet))
        try game.send(.sell(commodity: water, quantity: 3, station: mars, ship: packet))
        try game.send(.surrender(commodity: machinery, quantity: 1, station: mars, ship: packet))
        let receipt = try #require(game.state.dockedReceipt)
        #expect(receipt.remaining.isEmpty)
        #expect(game.ship.record.captain.revenue == receipt.proceeds)
        #expect(game.ship.record.captain.net == receipt.realizedNet)
        #expect(game.ship.record.captain.revenue < game.state.ledger.cash.spotSales)
        #expect(game.state.player.ownedShips[other.id]?.record == other.record)
        #expect(game.state.player.credits == 100_000 + game.state.ledger.cash.change)
    }

    @Test func reserveAndWearBoundariesAgreeWithTheWorkshop() throws {
        let game = Yard()
        let hull = try #require(game.catalog.hulls[game.ship.hull])
        var ship = game.ship
        for (condition, penalty) in [(100, 0), (90, 0), (89, 1), (87, 1), (86, 2), (37, 18), (36, 18)] {
            ship.condition = condition
            #expect(ship.fuelPenalty == penalty)
            #expect((hull.tradeValue(at: condition) < hull.tradeValue) == (penalty > 0))
            #expect(ship.condition - ship.wear(for: .express, duration: .max) >= ShipWear.floor)
        }
        let boundary = 180 * CoreLoopCommandHandler.gameDaySeconds
        #expect(game.ship.wear(for: .economy, duration: boundary) == 1)
        #expect(game.ship.wear(for: .economy, duration: boundary + 1) == 2)
        #expect(game.ship.wear(for: .express, duration: boundary + 1) == 4)
    }

    @Test func serviceChangesLoadedRouteAndCannotProduceTradeInProfit() throws {
        var game = Yard()
        game.state.player.ownedShips[packet]?.condition = 36
        let quote = try game.state.serviceQuote(for: packet, catalog: game.catalog)
        func trial(_ ship: ShipState) throws -> DealerTrial {
            try #require(game.state.loadTrial(ship, at: ceres, to: mars, loading: water, burn: .economy,
                                              catalog: game.catalog, planner: planner, searchForWindow: false))
        }
        let worn = try trial(game.ship)
        let before = game.state
        let restored = try trial(quote.restored)
        #expect(game.state == before)
        #expect(worn.full.fuelRequired > restored.full.fuelRequired)
        #expect(worn.quantity == restored.quantity)
        #expect(game.ship.fuelPenalty == 18)
        #expect(game.ship.wear(for: .express, duration: 1) == 0)
        try game.send(.service(quote))
        #expect(game.ship.condition == 100 && game.ship.fuelPenalty == 0)
        #expect(try trial(game.ship) == restored)
        #expect(game.ship.record.serviceSpend == quote.cost)
        game.reject(.service(quote))
        for hull in game.catalog.hulls.values {
            for condition in 36...100 {
                let allowance = hull.tradeValue(at: condition)
                #expect(hull.serviceCost(at: condition) >= hull.tradeValue - allowance)
            }
            for port in hull.dealers {
                for used in game.state.usedShips(at: port, catalog: game.catalog) where used.ship.hull == hull.id {
                    #expect(used.price > hull.tradeValue(at: used.ship.condition))
                    #expect(used.price < game.state.purchasePrice(for: hull))
                    #expect(used.price + hull.serviceCost(at: used.ship.condition) > hull.tradeValue)
                }
            }
        }
    }

    @Test func allBuilderPartsFitTheirCatalogPreserveSpecializedBaysAndHaveVisibleEffects() throws {
        var game = Yard()
        // Check the entire parts catalogue even before a specialist model
        // enters production. Each test rig explicitly opts into its parts.
        for builder in [Shipbuilder.kite, .meridian] {
            let parts = ShipSystem.allCases.filter { $0.isSpecialist && $0.spec.builder == builder }
            let rig = ShipHullDefinition(id: .init(rawValue: "hull.test." + builder.rawValue), displayName: "Test rig",
                                         builder: builder, hold: 160, tank: 158, dealers: [earth],
                                         dryMass: 90, driveRating: 110, systems: parts)
            game.catalog.hulls[rig.id] = rig
        }
        var seen = Set<ShipSystem>()
        for hull in game.catalog.hulls.values {
            let port = try #require(hull.dealers.first)
            let ship = hull.stockShip(id: packet, serial: 1)
            var state = game.state
            state.player.currentStation = port
            state.player.ownedShips[packet] = ship
            let destination = port == mars ? ceres : mars
            let original = try planner.request(destination: destination, burnProfile: .economy, ship: packet,
                                               state: state, catalog: game.catalog)
            for part in hull.systems {
                seen.insert(part)
                let quote = try state.systemQuote(part, for: packet, catalog: game.catalog)
                let preview = quote.refitted
                #expect(preview.system == part && preview.configured(system: nil) == ship)
                #expect(game.catalog.availableVolume(on: preview) == hull.hold - (hull.bay?.capacity ?? 0) + part.spec.hold)
                #expect(preview.fuelCapacity == hull.tank + part.spec.tank)
                var test = state
                test.player.ownedShips[packet] = preview
                let updated = try planner.request(destination: destination, burnProfile: .economy, ship: packet,
                                                  state: test, catalog: game.catalog)
                if part.spec.saving > 0 { #expect(updated.fuelScale < original.fuelScale) }
                if part.spec.coast < 0 {
                    #expect(updated.coastBias < original.coastBias)
                    let stock = calculator.quote(for: original)
                    let tuned = calculator.quote(for: updated)
                    #expect(tuned.flightDurationSeconds > 0 && tuned.flightDurationSeconds < stock.flightDurationSeconds)
                }
                if part.spec.protection > 0 {
                    #expect(preview.wear(for: .standard, duration: 2) < ship.wear(for: .standard, duration: 2))
                }
            }
        }
        #expect(seen == Set(ShipSystem.allCases))
    }

    @Test func aRefitAndTradeUpEachWinDifferentWork() throws {
        let game = Yard(at: mars, hull: .pipit)
        let dart = game.ship.configured(system: .dart)
        let mule = try game.offer("mule").ship
        func run(_ ship: ShipState, _ load: CommodityID) throws -> DealerTrial {
            try #require(game.state.loadTrial(ship, at: mars, to: earth, loading: load, burn: .standard,
                                              catalog: game.catalog, planner: planner, searchForWindow: false))
        }
        let mail = CommodityID(rawValue: "commodity.mail")
        let priority = try run(dart, mail)
        let regular = try run(mule, mail)
        #expect(priority.full.arrivalElapsedSeconds < regular.full.arrivalElapsedSeconds)
        #expect(priority.full.fuelRequired < regular.full.fuelRequired)
        let small = try run(dart, machinery)
        let heavy = try run(mule, machinery)
        #expect(small.quantity == 4 && heavy.quantity == 10)
        #expect(heavy.full.withinTank)
    }

    @Test func marsMachineryRewardsDifferentHullsOnDifferentSchedules() throws {
        var game = Yard(at: mars)
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let relay = game.ship.configured(system: .relay)
        let mule = try game.offer("mule").ship
        func forecast(_ ship: ShipState, _ burn: BurnProfile) throws -> VoyageForecast {
            let trial = game.state.loadTrial(ship, at: mars, to: ceres, loading: machinery, burn: burn,
                                             catalog: game.catalog, planner: planner, searchForWindow: false)
            return try #require(trial?.forecast)
        }
        let economyPacket = try forecast(relay, .economy)
        let economyFreighter = try forecast(mule, .economy)
        #expect(economyFreighter.net > economyPacket.net && economyPacket.net > 0)
        #expect(economyFreighter.ratePerDay > economyPacket.ratePerDay)
        let standardPacket = try forecast(relay, .standard)
        let standardFreighter = try forecast(mule, .standard)
        #expect(standardFreighter.net > standardPacket.net && standardPacket.net > 0)
        #expect(standardPacket.ratePerDay > standardFreighter.ratePerDay)
    }

    @Test func bindingsPreventMovingOrDuplicatingUpgradesAndExpiredListings() throws {
        var game = Yard(at: mars)
        let a = try game.part(.relay)
        try game.send(.customize(ship: packet, name: "North Light", livery: .indigo))
        game.reject(.install(a), .staleQuote)
        game.state.player.ownedShips[packet]?.lots = []
        let stale = try game.offer("mule", trading: packet)
        try game.send(.install(try game.part(.relay)))
        game.reject(.purchase(stale), .staleQuote)
        let ids = try (0..<5).map { _ -> ShipID in
            let old = game.ship.id
            try game.send(.purchase(try game.offer("mule", trading: old)))
            return old
        }
        try game.reload()
        let buybacks = game.state.usedShips(at: mars, catalog: game.catalog).filter(\.isTradeIn)
        #expect(buybacks.map(\.id) == Array(ids.suffix(3).reversed()))
        #expect(game.state.player.storedSystem(.relay, at: mars) == 1)
        #expect(game.state.player.credits == 100_000 + game.state.ledger.cash.change)
    }
}

extension ShipOwnershipTests {
    @Test func aSecondBuilderCanQualifyForExistingMailWorkUsingOnlyCatalogData() throws {
        let id = ShipHullID(rawValue: "hull.test-meridian-courier")
        func courier(vault: Bool) throws -> Yard {
            var game = Yard(at: earth)
            let model = ShipHullDefinition(
                id: id, displayName: "Runner", builder: .meridian, hold: 14, tank: 94, price: 8_200,
                dealers: [earth], capabilities: vault ? [.secureMail] : [], dryMass: 54,
                driveRating: 75, coastBias: -0.85
            )
            game.catalog.hulls[id] = model
            try game.send(.purchase(try game.state.purchaseQuote(for: id, catalog: game.catalog)))
            game.state.board = .posted(for: game.state, catalog: game.catalog)
            return game
        }
        func jobs(_ game: Yard) -> [JobPreview] {
            FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false).jobs
        }
        var licensed = try courier(vault: true)
        var ordinary = try courier(vault: false)
        let specialist = try #require(jobs(licensed).first { $0.offer.lane.requiredCapabilities == [.secureMail] })
        let plan = try #require(specialist.best)
        let contract = specialist.offer
        #expect(contract.lane.requiredHull == nil)
        #expect(!jobs(ordinary).contains { $0.id == contract.id })
        #expect(ordinary.state.board.offers.contains(contract))
        let leg = ScheduledLeg(plan: plan)
        ordinary.reject(.schedule(.route([leg]), ship: ordinary.ship.id), .incompatibleHull)
        try ordinary.send(.buy(commodity: contract.commodity, quantity: contract.quantity, station: earth, ship: ordinary.ship.id))
        let quote = try planner.quote(destination: contract.destination, burnProfile: leg.burn, ship: ordinary.ship.id,
                                      state: ordinary.state, catalog: ordinary.catalog)
        let projection = try ordinary.state.forecast(quote, catalog: ordinary.catalog, offer: contract)
        #expect(projection.contractIssue?.reason == .incompatibleHull)
        ordinary.reject(.signAndDepart(offer: contract.id, burnProfile: leg.burn, ship: ordinary.ship.id), .incompatibleHull)
        try licensed.send(.schedule(.route([leg]), ship: licensed.ship.id))
        let flight = try #require(licensed.state.activeJourney)
        try licensed.reload(away: 28_800)
        #expect(licensed.state.ledger.latest?.manifest.contract == contract)
        #expect(licensed.state.ledger.latest?.deliveryPayment == contract.payout(at: flight.arrivesAt))
    }

    @Test func hullEditsRebindStockFittedParkedAndTradedShips() throws {
        var game = Yard()
        let cicada = game.ship.hull
        try game.send(.install(try game.part(.relay)))
        try game.send(.purchase(try game.offer("cicada")))
        let forTrade = game.ship.id
        try game.send(.purchase(try game.offer("cicada", trading: forTrade)))
        let stock = game.ship.id
        let original = game.state
        game.catalog.hulls[cicada] = ShipHullDefinition(id: cicada, displayName: "Cicada", builder: .meridian,
                                                       hold: 25, tank: 81, price: 3_000, dealers: [ceres])
        try game.reload()
        let parked = try #require(game.state.player.ownedShips[packet])
        let traded = try #require(game.state.usedShips(at: ceres, catalog: game.catalog).first { $0.id == forTrade })
        #expect(game.ship.id == stock && game.ship.cargoCapacity == 25 && game.ship.fuelCapacity == 81)
        #expect(parked.cargoCapacity == 25 && parked.fuelCapacity == 81 && parked.system == .relay)
        #expect(parked.lots == original.player.ownedShips[packet]?.lots && parked.fuel == 68)
        #expect(traded.ship.cargoCapacity == 25 && traded.ship.fuelCapacity == 81)
        #expect(game.ship.fuel == 80 && traded.ship.fuel == 80)
        let refreshed = game.state
        try game.reload()
        #expect(game.state == refreshed)

        for (hold, tank) in [(7, 81), (25, 79)] {
            game.catalog.hulls[cicada] = ShipHullDefinition(id: cicada, displayName: "Cicada", builder: .meridian, hold: hold, tank: tank)
            #expect(throws: OfflineReconciliationError.self) { try game.reload() }
            #expect(game.state == refreshed)
        }
    }

    @Test(arguments: [ShipSystem.dart, .longwing])
    func fittedKiteEquipmentSurvivesTheCicadaTransferUntilRemoved(_ part: ShipSystem) throws {
        var game = Yard()
        let hull = try #require(game.catalog.hulls[.cicada])
        #expect(hull.builder == .meridian && hull.systems == [.stacker, .relay])
        #expect(throws: CommandRejection.self) { try game.part(part) }
        var previous = game.ship.configured(system: part)
        previous.fuel = previous.fuelCapacity
        game.state.player.ownedShips[packet] = previous
        try game.reload()
        #expect(game.ship == previous)
        if part == .longwing {
            #expect(game.ship.fuel == 96)
            #expect(throws: CommandRejection.self) { try game.part(nil) }
        }
        try game.fly(to: mars)
        try game.reload()
        #expect(game.ship.system == part)
        try game.send(.install(try game.part(.relay)))
        #expect(game.state.player.storedSystem(part, at: mars) == 1)
        #expect(throws: CommandRejection.self) { try game.part(part) }
        try game.reload()
        #expect(game.ship.system == .relay)
    }

    @Test func savedDimensionsCannotGrantHoldOrTankAndIncompatibleSystemsFailClosed() throws {
        for system: ShipSystem? in [nil, .relay] {
            var game = Yard()
            if let system { try game.send(.install(try game.part(system))) }
            let bytes = try JSONEncoder().encode(SaveEnvelope(savedAtUnixSeconds: 0, state: game.state))
            let source = String(decoding: bytes, as: UTF8.self)
            func restore(_ json: String) throws -> GameState {
                let save = try JSONDecoder().decode(SaveEnvelope.self, from: Data(json.utf8))
                return try OfflineReconciler(clock: YardClock(elapsed: 0))
                    .reconcile(save, catalog: game.catalog, commandHandler: handler).state
            }
            let edited = source.replacingOccurrences(of: #""stockHold":24"#, with: #""stockHold":124"#)
                .replacingOccurrences(of: #""stockTank":80"#, with: #""stockTank":180"#)
            #expect(edited != source)
            #expect(try restore(edited) == game.state)
            if system != nil {
                let invalid = source.replacingOccurrences(of: #""system":"relay""#, with: #""system":"rime""#)
                #expect(invalid != source)
                #expect(throws: OfflineReconciliationError.self) { try restore(invalid) }
            }
        }
    }

    @Test func mountOrderCannotAccumulateCapacityOrChangeTheReservedBay() {
        for model in GameContent.coreLoop.catalog.hulls.values {
            let stock = model.stockShip(id: packet, serial: 1)
            for system in model.systems {
                for fitting in UtilityFitting.allCases {
                    let ship = stock.configured(system: system).configured(with: fitting)
                    #expect(ship == stock.configured(with: fitting).configured(system: system))
                    #expect(ship.cargoCapacity == model.hold + fitting.holdChange + system.spec.hold)
                    #expect(ship.fuelCapacity == model.tank + fitting.tankChange + system.spec.tank)
                    #expect(ship.configuration.bay == model.bay)
                    #expect(ship.configured(system: system).configured(with: fitting) == ship)
                    #expect(ship.configured(with: nil).configured(system: nil) == stock)
                }
            }
        }
    }
}
