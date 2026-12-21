import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let works = StationID(rawValue: "station.vesta-quiet-works")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let silicon = CommodityID(rawValue: "commodity.silicon")
private let metals = CommodityID(rawValue: "commodity.metals")
private let chips = CommodityID(rawValue: "commodity.chips")
private let food = CommodityID(rawValue: "commodity.food")

struct EconomyModuleTests {
    @Test func gasStorageComesFromDataAndGeneralTrialsCannotLoadItByMistake() throws {
        let catalog = GameContent.coreLoop.catalog
        let id = CommodityID(rawValue: "commodity.argon")
        let listings = catalog.stations.keys.map {
            #"{"station":"\#($0.rawValue)","price":45,"opening":40,"supply":8,"demand":7}"#
        }.joined(separator: ",")
        let module = """
        {"schemaVersion":1,"id":"test.argon","products":[
          {"id":"commodity.argon","name":"Argon","detail":"Cold purge gas","space":2,"storage":"cryogenic",
           "target":44,"capacity":60,"markets":[\(listings)]}
        ],"recipes":[],"customers":[]}
        """
        let mounted = try catalog.addingEconomy(Data(module.utf8))
        let packet = try #require(mounted.hulls[.pipit])
        let hauler = try #require(mounted.hulls[.init(rawValue: "hull.narwhal")])
        let left = try #require(mounted.trialCargo(for: packet))
        #expect(mounted.commodities[left]?.storage == nil)
        #expect(mounted.trialCargo(for: hauler) == .methane)
        #expect(!mounted.accepts(id, in: packet.bay) && mounted.accepts(id, in: hauler.bay))
        var ship = hauler.stockShip(id: .init(rawValue: "ship.gas"), serial: 1)
        ship.lots = [.init(commodity: id, quantity: 21, unitCost: 40)]
        #expect(mounted.availableVolume(on: ship, for: .helium) == 42)
        #expect(mounted.availableVolume(on: ship, for: .film) == 28)
        var dry = catalog
        dry.hulls = dry.hulls.filter { !$0.value.capabilities.contains(.cryogenic) }
        #expect(throws: ContentError.self) { try dry.addingEconomy(Data(module.utf8)) }
        let typo = module.replacingOccurrences(of: "cryogenic", with: "cyrogenic")
        #expect(throws: (any Error).self) { try catalog.addingEconomy(Data(typo.utf8)) }
        #expect(catalog.commodities[id] == nil)
    }

    @Test func aNewPortCanOnlyOpenOnceWithAllOfItsListings() throws {
        var catalog = GameContent.coreLoop.catalog
        let port = StationID(rawValue: "station.neptune-far-sound")
        catalog.stations[port]?.marketRules.removeAll()
        let listings = catalog.commodities.keys.map {
            #"{"item":"\#($0.rawValue)","price":20,"opening":30,"target":50,"capacity":610,"supply":32,"demand":12}"#
        }
        func module(_ rows: [String]) -> Data {
            Data("""
            {"id":"test.port","schemaVersion":1,"products":[],"recipes":[],"customers":[],
             "ports":[{"station":"station.neptune-far-sound","listings":[\(rows.joined(separator: ","))]}]}
            """.utf8)
        }
        let missing = Array(listings.dropLast())
        #expect(throws: ContentError.self) { try catalog.addingEconomy(module(missing)) }
        #expect(throws: ContentError.self) { try catalog.addingEconomy(module(missing + [listings[0]])) }
        #expect(throws: ContentError.self) { try GameContent.coreLoop.catalog.addingEconomy(module(listings)) }
        let result = try catalog.addingEconomy(module(listings))
        #expect(result.expansions.last?.opening[port]?.count == catalog.commodities.count)
        #expect(catalog.stations[port]?.marketRules.isEmpty == true)
    }

    @Test func marginalSizingFindsThePeakOfTheWholeOrderCurve() throws {
        let scenario = GameContent.coreLoop
        let book = try scenario.initialState.pricing(at: works, for: silicon, catalog: scenario.catalog)
        let buyer = try scenario.initialState.pricing(at: ceres, for: silicon, catalog: scenario.catalog)
        let limit = min(book.listing.stock, buyer.warehouseRoom)
        let purchase = try book.order(.buy, commodity: silicon, quantity: limit)
        let sized = try buyer.profitableUnits(of: purchase)
        func gross(_ units: Int) throws -> Int {
            try buyer.order(.sell, commodity: silicon, quantity: units).total
                - book.order(.buy, commodity: silicon, quantity: units).total
        }
        let value = try gross(sized)
        #expect(sized > 0 && sized < limit)
        #expect(value > (try gross(limit)))
        for n in 1...limit { #expect(try gross(n) <= value) }
    }

    @Test func newProductsHaveSuppliersPhysicalDemandAndReachableCustomers() throws {
        let scenario = GameContent.coreLoop
        let catalog = scenario.catalog, state = scenario.initialState
        let module = try #require(catalog.economyModules.first { $0.id == "arcadia.circuits" })
        #expect(module.lanes.count == 12)
        #expect(Set(module.products.map(\.id)) == [silicon, metals, chips])
        for lane in module.lanes {
            #expect(catalog.hulls.values.contains { hull in
                catalog.canHaul(lane, on: hull.stockShip(id: state.player.activeShip!, serial: 1))
            })
        }
        for (port, item) in [(earth, food), (ceres, metals), (works, silicon), (mars, chips)] {
            let prices = try catalog.stations.keys.map { try state.pricing(at: $0, for: item, catalog: catalog) }
            let local = try state.pricing(at: port, for: item, catalog: catalog)
            #expect(local.pressureMilliPerDay > 0)
            #expect(local.pressureMilliPerDay == prices.map(\.pressureMilliPerDay).max())
            #expect(prices.contains { $0.pressureMilliPerDay < 0 })
            #expect(module.lanes.contains { $0.origin == port && $0.commodity == item })
        }
    }

    @Test func aDeliveryRestartsTheFabAndReducesTheNextChipQuote() throws {
        let scenario = GameContent.coreLoop
        let catalog = scenario.catalog
        var state = scenario.initialState
        let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
        let ship = try #require(state.player.activeShip)
        func apply(_ command: GameCommand) throws {
            let reply = engine.transition(for: command, from: state, catalog: catalog)
            if case .rejected(let error) = reply.result { throw error }
            state = reply.state
        }
        try apply(.sell(commodity: .init(rawValue: "commodity.machinery"), quantity: 1, station: ceres, ship: ship))
        try apply(.advanceTime(to: state.currentTime.addingDays(400)))
        try apply(.buy(commodity: silicon, quantity: 8, station: ceres, ship: ship))
        try apply(.depart(destination: mars, burnProfile: .economy, ship: ship))
        let arrival = try #require(state.activeJourney?.arrivesAt)
        try apply(.advanceTime(to: arrival))
        let short = try #require(state.factories(at: mars, catalog: catalog).first)
        #expect(short.missing == [silicon])
        #expect(short.outputMilli == 31)
        let after = arrival.addingDays(50)
        let idle = engine.transition(for: .advanceTime(to: after), from: state, catalog: catalog)
        #expect(idle.result.wasAccepted)
        try apply(.sell(commodity: silicon, quantity: 8, station: mars, ship: ship))
        #expect(try state.factories(at: mars, catalog: catalog).first?.runningAtCapacity == true)
        try apply(.advanceTime(to: after))
        let filled = try state.pricing(at: mars, for: chips, catalog: catalog)
        let stalled = try idle.state.pricing(at: mars, for: chips, catalog: catalog)
        #expect(filled.listing.stockMilli > stalled.listing.stockMilli + 3_000)
        #expect(try #require(filled.ask) < #require(stalled.ask))
        #expect(try state.pricing(at: mars, for: metals, catalog: catalog).listing.stockMilli <
                idle.state.pricing(at: mars, for: metals, catalog: catalog).listing.stockMilli)
    }

    @Test func eitherMissingMaterialStopsTheFabAndAnInboundOrderOwnsItsSpace() throws {
        let scenario = GameContent.coreLoop
        let catalog = scenario.catalog
        var off = catalog
        off.economyRecipes[mars] = nil
        let opening = try #require(scenario.initialState.markets[mars])
        let day = opening.lastUpdatedAt.addingDays(1)
        for absent in [metals, silicon] {
            var warehouse = opening
            warehouse.listings[absent]?.stockMilli = 0
            let paused = try warehouse.factories(at: warehouse.lastUpdatedAt, catalog: catalog, events: [], reservation: nil)
            #expect(paused.first?.missing == [absent])
            #expect(paused.first?.outputMilli == 0)
            let stopped = try warehouse.advanced(to: day, catalog: catalog)
            #expect(stopped == (try warehouse.advanced(to: day, catalog: off)))
        }
        var full = opening
        let capacity = try #require(catalog.stations[mars]?.marketRules[chips]?.storageCapacity)
        full.listings[chips] = MarketListing(stock: capacity - 4)
        let lane = FreightLane("Reserved", id: "test.berth", from: earth, to: mars, cargo: chips,
                               quantity: 4, payment: 100, days: 300, earlyDays: 150, earlyBonus: 20,
                               priorityDays: 100, priorityBonus: 30)
        let reserved = try #require(FreightOffer(lane: lane, time: full.lastUpdatedAt))
        let report = try full.factories(at: full.lastUpdatedAt, catalog: catalog, events: [], reservation: WarehouseHolds(reserved))
        #expect(report.first?.storageLimited == true && report.first?.batchesMilli == 0)
        let paused = try full.advanced(to: day, catalog: catalog, reservation: WarehouseHolds(reserved))
        #expect(paused == (try full.advanced(to: day, catalog: off, reservation: WarehouseHolds(reserved))))
    }

    @Test func aShortShiftClearsInWholeMilliBatchesAndReportsActualDemand() throws {
        let scenario = GameContent.coreLoop
        let catalog = scenario.catalog
        var state = scenario.initialState, off = catalog
        off.economyRecipes[mars] = nil
        state.markets[mars]?.listings[silicon]?.stockMilli = 73
        let report = try #require(state.factories(at: mars, catalog: catalog).first)
        #expect(report.batchesMilli == 36)
        #expect(report.consumed(silicon) == 72 && report.consumed(metals) == 36 && report.outputMilli == 36)
        let opening = try #require(state.markets[mars])
        let day = opening.lastUpdatedAt.addingDays(1)
        let shift = try opening.advanced(to: day, catalog: catalog)
        let plain = try opening.advanced(to: day, catalog: off)
        for (item, expected) in [(silicon, -72), (metals, -36), (chips, 36)] {
            let delta = shift.listings[item]!.stockMilli - plain.listings[item]!.stockMilli
            let working = try state.pricing(at: mars, for: item, catalog: catalog)
            let closed = try state.pricing(at: mars, for: item, catalog: off)
            #expect(delta == expected)
            #expect(working.pressureMilliPerDay - closed.pressureMilliPerDay == expected)
        }
    }

    @Test func aDataOnlyWorkshopCanShareStockWithoutCascadingTodaysOutput() throws {
        let game = GameContent.coreLoop
        let module = """
        {"schemaVersion":1,"id":"test.boards","products":[],"customers":[],"recipes":[
          {"id":"test.alloy","name":"Alloy recovery","station":"station.mars-arcadia-exchange",
           "inputs":[{"item":"commodity.silicon","units":1}],"output":{"item":"commodity.metals","units":1},"batchesMilliPerDay":70},
          {"id":"test.cards","name":"Card reader","station":"station.mars-arcadia-exchange",
           "inputs":[{"item":"commodity.chips","units":1}],"output":{"item":"commodity.mail","units":1},"batchesMilliPerDay":60}
        ]}
        """
        let extended = try game.catalog.addingEconomy(Data(module.utf8))
        #expect(extended.expansions == game.catalog.expansions)
        #expect(throws: ContentError.self) { try extended.addingEconomy(Data(module.utf8)) }
        for invalid in [
            module.replacingOccurrences(of: "schemaVersion\":1", with: "schemaVersion\":2"),
            module.replacingOccurrences(of: "commodity.silicon", with: "commodity.unknown"),
            module.replacingOccurrences(of: "commodity.silicon", with: "commodity.metals"),
            module.replacingOccurrences(of: "batchesMilliPerDay\":70", with: "batchesMilliPerDay\":0"),
            module.replacingOccurrences(of: "\"units\":1", with: "\"units\":1,\"typo\":1")
        ] {
            #expect(throws: (any Error).self) { try game.catalog.addingEconomy(Data(invalid.utf8)) }
        }
        var state = game.initialState
        state.markets[mars]?.listings[silicon]?.stockMilli = 210
        state.markets[mars]?.listings[chips]?.stockMilli = 0
        let shifts = try state.factories(at: mars, catalog: extended)
        #expect(shifts.map(\.batchesMilli) == [100, 10, 0])
        let opening = try #require(state.markets[mars])
        let end = opening.lastUpdatedAt.addingDays(3_000)
        let fast = try opening.advanced(to: end, catalog: extended)
        var step = opening
        for _ in 0..<3_000 { step = try step.advanced(to: step.lastUpdatedAt.addingDays(1), catalog: extended) }
        #expect(fast == step)
    }
}
