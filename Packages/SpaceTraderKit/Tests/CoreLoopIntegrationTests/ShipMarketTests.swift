import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let callisto = StationID(rawValue: "station.callisto-freeport")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")
private let vesper = ShipHullID(rawValue: "hull.design.northlight.vesper")
private let mule = ShipHullID(rawValue: "hull.mule")

private struct YardDate: UnixWallClock {
    let stamp: Int64
    func nowUnixSeconds() -> Int64 { stamp }
}

private extension Yard {
    mutating func file(_ data: Data) throws {
        catalog = try catalog.installingContent(data, at: state.currentTime)
    }

    mutating func restore(days: Int64 = 0) throws {
        let bytes = try JSONEncoder().encode(SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog))
        let saved = try JSONDecoder().decode(SaveEnvelope.self, from: bytes)
        let elapsed = days * CoreLoopCommandHandler.gameDaySeconds
        let restored = try OfflineReconciler(clock: YardDate(stamp: elapsed), maxOfflineGameSeconds: elapsed)
            .reconcile(saved, catalog: GameContent.coreLoop.catalog,
                       commandHandler: CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator()))
        state = restored.state
        catalog = restored.catalog
    }
}

private typealias Object = [String: Any]

private func revise(_ data: Data, _ edit: (inout Object) -> Void) throws -> Data {
    var object = try #require(JSONSerialization.jsonObject(with: data) as? Object)
    edit(&object)
    return try JSONSerialization.data(withJSONObject: object)
}

private func design(_ edit: (inout Object) -> Void) throws -> Data {
    try revise(GameContent.northlight()) {
        var model = $0["shipDesign"] as! Object
        edit(&model)
        $0["shipDesign"] = model
    }
}

/// Compile only once for the extended network sweeps. All original
/// classes remain in the fixture alongside an import and a successor.
enum ReviewedShipyards {
    static let sample = Result<GameScenario, Error> {
        var scenario = GameContent.coreLoop
        for data in try [GameContent.lastCaravel(), GameContent.meridianClosure(), GameContent.northlight()] {
            scenario.catalog = try scenario.catalog.installingContent(data, at: scenario.initialState.currentTime)
        }
        return scenario
    }
}

struct ShipMarketTests {
    @Test func territoryLossRequotesTheDealerAndWorkshopAtTheCutoff() throws {
        var yard = Yard(at: mars, credits: 500_000)
        try yard.file(GameContent.meridianClosure())
        let change = try #require(yard.catalog.builderTransitions.first)
        let withdrawal = try #require(change.withdrawal)
        try yard.send(.advanceTime(to: GameTime(elapsedSeconds: withdrawal.elapsedSeconds - 1)))
        let model = try #require(yard.catalog.hulls[mule])
        let quote = try yard.offer("mule")
        let refit = try yard.part(.relay)
        #expect(model.factoryPorts(on: yard.state.currentTime) == [mars, earth])
        try yard.send(.advanceTime(to: withdrawal))
        yard.reject(.purchase(quote), .dealerUnavailable)
        yard.reject(.install(refit))
        #expect(model.factoryPorts(on: withdrawal) == [earth])
        #expect(model.serviceProvider(on: withdrawal) == Shipbuilder.meridian.rawValue)
        #expect(yard.state.usedShips(at: mars, catalog: yard.catalog).contains { $0.ship.hull == mule })
        #expect(!yard.catalog.suppliers(of: .relay, for: model, on: withdrawal).contains(mars))
        #expect(yard.catalog.suppliers(of: .stacker, for: model, on: withdrawal).contains(callisto))
        try yard.fly(to: earth)
        try yard.send(.purchase(yard.offer("mule")))
        #expect(yard.ship.hull == mule)
    }

    @Test func oneFailureRetiresSeveralLinesWithoutVoidingAServiceAgreement() throws {
        var yard = Yard(at: earth, credits: 1_000_000)
        try yard.file(GameContent.lastCaravel())
        try yard.file(GameContent.meridianClosure())
        let line = try #require(yard.catalog.shipProductions.first)
        let end = try #require(yard.catalog.builderTransitions.first?.closure)
        try yard.send(.advanceTime(to: line.launch))
        try yard.send(.purchase(yard.state.purchaseQuote(for: line.successor, catalog: yard.catalog)))
        try yard.send(.install(yard.part(.relay)))
        let owned = yard.ship
        let new = try yard.offer("mule")
        try yard.send(.advanceTime(to: end))
        yard.reject(.purchase(new), .dealerUnavailable)
        let models = yard.catalog.hullsByPrice.filter { $0.builder == .meridian }
        #expect(models.count == 5)
        #expect(models.contains { $0.id == .bastion })
        for hull in models {
            #expect(hull.factoryPorts(on: end).isEmpty)
            #expect(hull.availability(at: end) == .independent)
            #expect(hull.serviceProvider(on: end) == (hull.id == line.original ? line.serviceName : "Outer Rail Cooperative"))
            #expect(!hull.canFileSeries(on: end))
            let supported: [ShipSystem] = hull.id == .bastion ? [.coldDeck, .highBay] : [.stacker, .relay]
            #expect(hull.systems == supported)
            for system in supported {
                #expect(yard.catalog.suppliers(of: system, for: hull, on: end) == [ceres, callisto])
            }
            let incompatible: ShipSystem = hull.id == .bastion ? .relay : .coldDeck
            #expect(yard.catalog.suppliers(of: incompatible, for: hull, on: end).isEmpty)
            #expect(yard.state.usedShips(at: callisto, catalog: yard.catalog).contains { $0.ship.hull == hull.id && $0.isLeaseReturn })
        }
        #expect(yard.ship == owned)
        try yard.fly(to: venus)
        let maintenance = try yard.state.serviceQuote(for: owned.id, catalog: yard.catalog)
        #expect(maintenance.provider == "Outer Rail Cooperative")
        try yard.send(.service(maintenance))
        #expect(yard.ship.condition == 100 && yard.ship.system == .relay)
        let repaired = yard.ship
        yard.catalog = try yard.catalog.settingContent("meridian.lastshift", enabled: false)
        try yard.restore()
        #expect(yard.ship == repaired)
        #expect(yard.catalog.hulls[line.successor]?.factoryPorts(on: yard.state.currentTime) == [])
    }

    @Test func offlineClosureMatchesLiveAndDoesNotRestartOnRevision() throws {
        var live = Yard(at: mars)
        try live.file(GameContent.meridianClosure())
        let first = live.catalog.builderTransitions
        var away = live
        try live.send(.advanceTime(to: live.state.currentTime.addingDays(1_500)))
        try away.restore(days: 1_500)
        #expect(live.catalog == away.catalog)
        #expect(away.state.currentTime == live.state.currentTime)
        #expect(live.state.usedShips(at: mars, catalog: live.catalog) == away.state.usedShips(at: mars, catalog: away.catalog))
        try away.file(revise(GameContent.meridianClosure()) { $0["revision"] = 2 })
        #expect(away.catalog.builderTransitions == first)
        let edited = try revise(GameContent.meridianClosure()) {
            $0["revision"] = 3
            var change = $0["builderChange"] as! Object
            change["closeInDays"] = 1_900
            $0["builderChange"] = change
        }
        #expect(throws: ContentError.self) { try away.file(edited) }
        #expect(throws: ContentError.self) { try away.file(GameContent.lastCaravel()) }
    }

    @Test(arguments: [0, 4])
    func noFactoryIsNeededToFinishAnApprovedRoute(wait: Int) throws {
        var game = try OrderTestRun()
        let leg = try game.first(wait: wait)
        let expected = try game.projected(leg)
        let pack = try revise(GameContent.meridianClosure()) {
            var change = $0["builderChange"] as! Object
            change.removeValue(forKey: "withdrawal")
            change["closeInDays"] = 1
            $0["builderChange"] = change
        }
        try game.send(.schedule(.route([leg]), ship: game.ship))
        let before = game.state
        let report = try #require(game.state.simulateContent(pack, catalog: game.catalog).first)
        let orders = try #require(report.orders)
        #expect(!orders.interrupted && !orders.proposed.stopped)
        #expect(orders.proposed.completedLegs == 1 && orders.baseline.completedLegs == 1)
        #expect(game.state == before)
        game.catalog = try game.catalog.installingContent(pack, at: game.now)
        let end = try #require(game.catalog.builderTransitions.first?.closure)
        #expect(end < expected.flight.arrivesAt)
        var live = game
        try live.send(.advanceTime(to: end))
        #expect(live.state.orders.active != nil)
        try live.send(.advanceTime(to: expected.flight.arrivesAt.addingDays(1)))
        try game.coldLoad(seconds: 28_800)
        #expect(live.state == game.state)
        #expect(game.state.player == expected.arrival.player)
        #expect(game.state.ledger.completedJobs == 1 && game.state.orders.latest?.kind == .arrived)
        let charge = try game.state.serviceQuote(for: game.ship, catalog: game.catalog)
        #expect(charge.provider == "Outer Rail Cooperative")
        let paid = game.state.player.credits
        try game.coldLoad(seconds: 10)
        #expect(game.state.player.credits == paid && game.state.ledger.completedJobs == 1)
    }

    @Test func aSingleDealerCanEndOneModelBeforeTheCompanyCloses() throws {
        var yard = Yard(at: earth)
        let swift = ShipHullID(rawValue: "hull.swift")
        let exit = try revise(GameContent.meridianClosure()) {
            $0["namespace"] = "kite.regional"
            $0["builderChange"] = [
                "builder": Shipbuilder.kite.rawValue, "summary": "The local franchise expires.",
                "withdrawal": ["inDays": 12, "ports": [earth.rawValue]],
                "serviceName": "Lunar Rebuilds", "servicePorts": [mars.rawValue]
            ] as Object
        }
        try yard.file(exit)
        let date = try #require(yard.catalog.builderTransitions.first?.withdrawal)
        try yard.send(.advanceTime(to: date))
        let model = try #require(yard.catalog.hulls[swift])
        #expect(model.factoryPorts(on: date).isEmpty && model.serviceProvider(on: date) == "Lunar Rebuilds")
        #expect(yard.catalog.hulls[.pipit]?.factoryPorts(on: date) == [ceres])
        #expect(yard.catalog.suppliers(of: .dart, for: model, on: date) == [ceres, mars])
        #expect(throws: ContentError.self) { try yard.file(revise(exit) { $0["namespace"] = "kite.again" }) }
        let closure = try revise(GameContent.meridianClosure()) {
            $0["namespace"] = "kite.final"
            var change = $0["builderChange"] as! Object
            change["builder"] = Shipbuilder.kite.rawValue
            change.removeValue(forKey: "withdrawal")
            $0["builderChange"] = change
        }
        try yard.file(closure)
        try yard.restore(days: 1_500)
        #expect(yard.catalog.hulls[swift]?.serviceProvider(on: yard.state.currentTime) == "Lunar Rebuilds")
        #expect(yard.catalog.hulls[.pipit]?.serviceProvider(on: yard.state.currentTime) == "Outer Rail Cooperative")
    }

    @Test func rejectUnsupportedShutdownOrChangesThatVoidAnAnnouncedLaunch() throws {
        var yard = Yard()
        try yard.file(GameContent.lastCaravel())
        let unchanged = yard.catalog
        for patch: Object in [
            ["closeInDays": 179], ["builder": "No such maker"], ["servicePorts": []],
            ["serviceName": "Meridian Freight"], ["servicePorts": [callisto.rawValue,callisto.rawValue]],
            ["servicePorts": ["station.invalid"]], ["closeInDays": Int.max],
            ["withdrawal": ["inDays": 1, "ports": [callisto.rawValue]]],
            ["withdrawal": ["inDays": 1, "ports": [earth.rawValue,mars.rawValue,venus.rawValue,ceres.rawValue]]]
        ] {
            let invalid = try revise(GameContent.meridianClosure()) {
                $0["builderChange"] = ($0["builderChange"] as! Object).merging(patch) { _, new in new }
            }
            #expect(throws: ContentError.self) { try yard.file(invalid) }
        }
        let tooSoon = try revise(GameContent.meridianClosure()) {
            var change = $0["builderChange"] as! Object
            change.removeValue(forKey: "withdrawal")
            change["closeInDays"] = 179
            $0["builderChange"] = change
        }
        #expect(throws: ContentError.self) { try yard.file(tooSoon) }
        #expect(yard.catalog == unchanged)
    }
}

struct NewShipDesignTests {
    @Test func aFactoryNamesakeDoesNotStrandAnExistingCareer() throws {
        var yard = Yard()
        let proposed = try design { $0["name"] = "SHRIKE" }
        #expect(throws: ContentError.self) { try yard.file(proposed) }
        // A beta 26 shipyard could accept this name. Reopen its real save
        // against the expanded catalog and keep the original filing intact.
        yard.catalog.hulls.removeValue(forKey: .shrike)
        try yard.file(proposed)
        let original = try #require(yard.catalog.hulls[vesper])
        try yard.restore()
        #expect(yard.catalog.hulls[.shrike]?.displayName == "Shrike")
        #expect(yard.catalog.hulls[vesper] == original)
        let revised = try revise(proposed) { $0["revision"] = 2 }
        try yard.file(revised)
        yard.catalog = try yard.catalog.settingContent("northlight.vesper", enabled: false)
        try yard.restore()
        #expect(yard.catalog.hulls[vesper] == original)
        #expect(yard.catalog.hulls[.shrike] == GameContent.coreLoop.catalog.hulls[.shrike])
    }

    /// Reuse one registered test fixture to exercise the class rules.
    /// Real submissions supply the appropriate art for each class.
    @Test func everyFactoryClassCanCertifyACorrespondingDesign() throws {
        let catalog = GameContent.coreLoop.catalog
        for base in catalog.designClasses {
            let pack = try design {
                $0.removeValue(forKey: "charter")
                $0.removeValue(forKey: "cabin")
                $0["builder"] = base.builder.rawValue
                $0["classHull"] = base.id.rawValue
                $0["hold"] = base.hold
                $0["seats"] = base.passengerSeats
                $0["tank"] = base.tank
                $0["dryMass"] = base.dryMass
                $0["driveRating"] = base.driveRating
                $0["dealers"] = base.dealers.map(\.rawValue)
                $0["price"] = base.price * 11 / 10
                var drawing = $0["drawing"] as! Object
                var slots = drawing["slots"] as! [Object]
                for (index, part) in base.builder.systems.enumerated() { slots[index]["part"] = part.rawValue }
                drawing["slots"] = slots
                $0["drawing"] = drawing
            }
            let test = try catalog.installingContent(pack)
            let hull = try #require(test.hulls[vesper])
            #expect(hull.builder == base.builder && hull.tier == base.tier)
            #expect(hull.bay == base.bay && hull.localServiceOnly == base.localServiceOnly)
            #expect(hull.design.cabin == base.design.cabin && hull.passengerSeats == base.passengerSeats)
            #expect(hull.burns == base.burns && hull.capabilities == base.capabilities)
            for job in catalog.freightLanes {
                #expect(job.accepts(hull) == job.accepts(base))
            }
        }
    }

    @Test func validationBoundsTheClassAndRejectsUnregisteredArt() throws {
        var yard = Yard()
        let original = yard.catalog
        let patches: [Object] = [
            ["price": 23_500], ["price": Int.max], ["tank": Int.min], ["seats": 2],
            ["dryMass": Int.min], ["driveRating": Int.max], ["hold": Int.max], ["name": "SWIFT"],
            ["builder": "Medusa\nWorks"], ["classHull": "hull.cicada"], ["launchInDays": Int.max],
            ["dealers": [ceres.rawValue, ceres.rawValue]], ["builder": "kite packet works"],
            ["charter": ["signature": "Round portholes", "licensedFrom": "Unregistered"]]
        ]
        for patch in patches {
            let pack = try design { $0.merge(patch) { _, new in new } }
            #expect(throws: ContentError.self) { try yard.file(pack) }
        }
        let edits: [(inout Object) -> Void] = [
            { $0["stock"] = "missing" }, { $0["sheet"] = "exterior" },
            { $0["metres"] = 0 }, { $0["berthBottom"] = 1_000 },
            { $0["hatch"] = ["x": Int.min, "y": 200] }, { $0["socket"] = $0["hatch"] },
            { $0["hatch"] = ["x": 230, "y": 233] },
            { $0["pads"] = [["x": 320, "y": 230], ["x": 323, "y": 230]] },
            { $0["slots"] = [] }, { $0["rooms"] = [] },
            { drawing in
                var rooms = drawing["rooms"] as! [Object]
                rooms[0]["x"] = 214
                drawing["rooms"] = rooms
            },
            { drawing in
                var deck = drawing["deck"] as! Object
                deck["left"] = Int.max
                drawing["deck"] = deck
            }
        ]
        for edit in edits {
            let pack = try design {
                var drawing = $0["drawing"] as! Object
                edit(&drawing)
                $0["drawing"] = drawing
            }
            #expect(throws: ContentError.self) { try yard.file(pack) }
        }
        for index in 0..<5 {
            let pack = try design {
                var drawing = $0["drawing"] as! Object
                var slots = drawing["slots"] as! [Object]
                var layer = slots[0]["layer"] as! Object
                switch index {
                case 0: slots[0]["roots"] = [["x": 1, "y": 1]]
                case 1: slots[0]["part"] = slots[1]["part"]
                case 2: layer["x"] = Int.max
                case 3: layer["height"] = Int.min
                default: layer["left"] = 0
                }
                slots[0]["layer"] = layer
                drawing["slots"] = slots
                $0["drawing"] = drawing
            }
            #expect(throws: ContentError.self) { try yard.file(pack) }
        }
        #expect(yard.catalog == original)
    }

    @Test func aCharterSurvivesRevisionsAndCanSupportAnotherModelAndSeries() throws {
        var yard = Yard()
        let source = try design { $0["builder"] = "Western Basin Yards" }
        try yard.file(source)
        let model = try #require(yard.catalog.hulls[vesper])
        let launch = try #require(model.firstSale)
        try yard.send(.advanceTime(to: launch))
        let reordered = try revise(source) {
            $0["revision"] = 2
            var assets = $0["assets"] as! [Object]
            assets.reverse()
            $0["assets"] = assets
        }
        try yard.file(reordered)
        #expect(yard.catalog.hulls[vesper] == model)
        let changed = try revise(source) {
            $0["revision"] = 3
            var images = $0["assets"] as! [Object]
            images[0]["sha256"] = images[1]["sha256"]
            images[0]["png"] = images[1]["png"]
            $0["assets"] = images
        }
        #expect(throws: ContentError.self) { try yard.file(changed) }
        let second = try revise(source) {
            $0["namespace"] = "basin.corona"
            var designer = $0["shipDesign"] as! Object
            designer.removeValue(forKey: "charter")
            designer["name"] = "Corona"
            $0["shipDesign"] = designer
        }
        try yard.file(second)
        let series = try revise(GameContent.lastCaravel()) {
            $0["namespace"] = "basin.arc"
            var launch = $0["shipLaunch"] as! Object
            launch["baseHull"] = vesper.rawValue
            launch["price"] = 27_000
            launch["tank"] = 105
            launch["driveRating"] = 82
            $0["shipLaunch"] = launch
        }
        try yard.file(series)
        yard.catalog = try yard.catalog.settingContent("northlight.vesper", enabled: false)
        let expected = yard.catalog
        try yard.restore(days: 2_900)
        #expect(yard.catalog == expected)
        #expect(yard.catalog.shipIntroductions.count == 2)
        #expect(yard.catalog.hulls[vesper]?.availability(at: yard.state.currentTime) == .independent)
        #expect(yard.catalog.builders.count == 5)
        let added = yard.catalog.hulls.values.filter { $0.builder.rawValue == "Western Basin Yards" }
        #expect(added.count == 3)
        #expect(added.allSatisfy { $0.systems == [.dart, .longwing] && $0.design.plates == model.design.plates })
        #expect(added.allSatisfy { added in !yard.catalog.designClasses.contains(where: { $0.id == added.id }) })
    }

    @Test func buyRefitFlyReloadAndTradeAnImportedClipper() throws {
        var yard = Yard(at: ceres, credits: 400_000)
        try yard.file(GameContent.northlight())
        let launch = try #require(yard.catalog.shipIntroductions.first?.launch)
        let model = try #require(yard.catalog.hulls[vesper])
        #expect(yard.catalog.builders.count == 5)
        #expect(model.builder.rawValue == "Northlight Works")
        #expect(model.tier == .small && model.systems == [.dart, .longwing])
        #expect(model.design.cabin == .courier && model.capabilities.contains(.secureMail))
        #expect(model.design.plates != nil && model.design.plan?.rooms.count == 6)
        #expect(model.factoryPorts(on: yard.state.currentTime).isEmpty)
        #expect(!yard.state.usedShips(at: ceres, catalog: yard.catalog).contains { $0.ship.hull == vesper })
        #expect(!yard.catalog.suppliers(of: .dart, for: model, on: yard.state.currentTime).contains(venus))
        #expect(throws: CommandRejection.self) { try yard.state.purchaseQuote(for: vesper, catalog: yard.catalog) }
        try yard.send(.advanceTime(to: launch))
        #expect(model.factoryPorts(on: launch) == [ceres,venus])
        #expect(yard.catalog.suppliers(of: .dart, for: model, on: launch).contains(venus))
        try yard.send(.purchase(yard.state.purchaseQuote(for: vesper, catalog: yard.catalog)))
        let fitting = ShipPlanFit(system: .longwing, utility: .freightRack)
        yard.state.ledger.completedJobs = 2
        try yard.send(.install(yard.state.outfitQuote(fitting, for: yard.ship.id, catalog: yard.catalog)))
        #expect(yard.ship.cargoCapacity == 24 && yard.ship.fuelCapacity == 106)
        try yard.fly(to: mars)
        let ship = yard.ship
        let trade = try yard.state.purchaseQuote(for: mule, trading: ship.id, includingEquipment: true, catalog: yard.catalog)
        try yard.send(.purchase(trade))
        yard.catalog = try yard.catalog.settingContent("northlight.vesper", enabled: false)
        try yard.restore()
        let restored = try #require(yard.catalog.hulls[vesper])
        #expect(restored == model)
        let buyback = try yard.state.purchaseQuote(listing: ship.id, catalog: yard.catalog)
        try yard.send(.purchase(buyback))
        #expect(yard.ship.id == ship.id && yard.ship.hull == vesper)
        #expect(ShipPlanFit(yard.ship) == fitting)
        try yard.fly(to: ceres)
    }
}
