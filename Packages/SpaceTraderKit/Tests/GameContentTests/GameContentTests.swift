import Foundation
import GameContent
import GameCore
import ImageIO
import Testing

struct GameContentTests {
    @Test func eachPassengerHasAnIndependentPortraitAndAPlayableBooking() throws {
        let profiles = PassengerProfile.all
        let passengers = GameContent.newCareer.catalog.freightLanes.compactMap(\.passenger)
        let ids = Set(profiles.map(\.id))
        let art = Set(profiles.map(\.art))
        #expect(ids.count == profiles.count)
        #expect(art.count == profiles.count)
        #expect(art.isDisjoint(with: AssetManifest.captainPortraits))
        #expect(art.isSubset(of: AssetManifest.all))
        #expect(Set(passengers.compactMap(\.portrait)) == ids)
        for guest in passengers {
            let profile = try #require(guest.profile)
            #expect(guest.name == profile.name && guest.role == profile.role)
            #expect(!profile.bio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @Test func contactPortraitsMatchTheirExportedImageSets() throws {
        let contacts = AssetManifest.contactPortraits
        #expect(contacts.count == 12 && Set(contacts).count == 12)
        #expect(Set(contacts).isSubset(of: AssetManifest.all))
        #expect(Set(contacts).isDisjoint(with: AssetManifest.captainPortraits + AssetManifest.passengerPortraits))
        let project = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
        let catalog = project.appendingPathComponent("SpaceTrader/Assets.xcassets")
        for contact in contacts {
            let image = catalog.appendingPathComponent("\(contact.rawValue).imageset/\(contact.rawValue).png")
            let source = try #require(CGImageSourceCreateWithURL(image as CFURL, nil), "Missing \(contact.rawValue)")
            let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(properties[kCGImagePropertyPixelWidth] as? Int == 256, "\(contact.rawValue) width")
            #expect(properties[kCGImagePropertyPixelHeight] as? Int == 256, "\(contact.rawValue) height")
        }
    }

    @Test func savedBookingNumbersStayWithTheSamePeople() {
        // Published numbers live in signed manifests and old receipts.
        let names = ["Jo Ibarra", "Lale Okafor", "Tess Lin", "Jules Ortiz", "Sora Nadir", "Mira Sen", "Dev Park",
                     "Ari Bell", "Inés Batra", "Rafi Haddad", "Kofi Mensah", "Nell Ward", "Ivo Novak", "Emil Voss"]
        func booking(_ number: Int?) -> CabinBooking {
            CabinBooking("Guest", role: "Visitor", fare: 50, portrait: number, request: "Boarding", arrival: "Arrived")
        }
        for (id, name) in names.enumerated() {
            #expect(booking(id).profile?.name == name)
        }
        #expect(booking(nil).profile == nil)
        #expect(booking(-1).profile == nil)
        #expect(booking(Int.max).profile == nil)
    }

    @Test
    func ceresTradingRoomIsCompleteAndDeterministic() {
        let first = GameContent.coreLoop
        let second = GameContent.coreLoop

        #expect(first == second)
        #expect(first.catalog.commodities.count == 14)
        #expect(first.catalog.bodies.count == 9)
        #expect(first.catalog.stations.count == 9)
        #expect(first.catalog.characters.count == 9)
        #expect(first.initialState.markets.count == 9)
        #expect(first.initialState.player.credits == 1_600)
        #expect(first.initialState.player.ownedShips.count == 1)
    }

    @Test
    func coreLoopHasNineCompleteAndDistinctPorts() throws {
        let scenario = GameContent.coreLoop
        let commodityIDs = Set(scenario.catalog.commodities.keys)
        let ceres = StationID(rawValue: "station.ceres-mining-one")
        let mars = StationID(rawValue: "station.mars-arcadia-exchange")
        let earth = StationID(rawValue: "station.earth-luna-gateway")
        let mercury = StationID(rawValue: "station.mercury-helios-forge")
        let venus = StationID(rawValue: "station.venus-aerostat-exchange")
        let callisto = StationID(rawValue: "station.callisto-freeport")
        let expected = [ceres, mars, earth, mercury, venus, callisto, StationID(rawValue: "station.vesta-quiet-works"),
                        StationID(rawValue: "station.titan-stillwater"), StationID(rawValue: "station.neptune-far-sound")]

        #expect(Set(scenario.catalog.stations.keys) == Set(expected))

        for stationID in expected {
            let station = try #require(scenario.catalog.stations[stationID])
            let market = try #require(scenario.initialState.markets[stationID])

            #expect(Set(station.marketRules.keys) == commodityIDs)
            #expect(Set(market.listings.keys) == commodityIDs)
            #expect(station.services.propellantUnitPrice > 0)
            #expect(scenario.catalog.freightLanes.contains(where: { $0.origin == station.id }))
            #expect(!station.visualIdentity.theme.isEmpty)
            #expect(station.visualIdentity.backgroundAssetName != nil)
            #expect(station.visualIdentity.authorityPortraitAssetName != nil)
        }

        let themes = Set(scenario.catalog.stations.values.map(\.visualIdentity.theme))
        let servicePrices = Set(scenario.catalog.stations.values.map(\.services.propellantUnitPrice))
        #expect(themes.count == 9)
        #expect(servicePrices.count == 9)
    }

    @Test
    func authoredEconomiesExposeDifferentTradeRoles() throws {
        let scenario = GameContent.coreLoop
        let water = CommodityID(rawValue: "commodity.water")
        let cells = CommodityID(rawValue: "commodity.fuel")
        let food = CommodityID(rawValue: "commodity.food")
        let machinery = CommodityID(rawValue: "commodity.machinery")
        let ceres = StationID(rawValue: "station.ceres-mining-one")
        let mars = StationID(rawValue: "station.mars-arcadia-exchange")
        let earth = StationID(rawValue: "station.earth-luna-gateway")
        let state = scenario.initialState
        func ask(_ port: StationID, _ good: CommodityID) throws -> Int {
            let price = try state.pricing(at: port, for: good, catalog: scenario.catalog)
            return try #require(price.ask)
        }
        func bid(_ port: StationID, _ good: CommodityID) throws -> Int {
            let price = try state.pricing(at: port, for: good, catalog: scenario.catalog)
            return try #require(price.bid)
        }
        let ceresWater = try ask(ceres, water)
        let marsWater = try bid(mars, water)
        let marsCells = try ask(mars, cells)
        let earthCells = try bid(earth, cells)
        let earthFood = try ask(earth, food)
        let ceresFood = try bid(ceres, food)
        let earthMachinery = try ask(earth, machinery)
        let ceresMachinery = try bid(ceres, machinery)

        #expect(scenario.catalog.commodities[cells]?.displayName == "Propellant Cells")
        #expect(ceresWater < marsWater)
        #expect(marsCells < earthCells)
        #expect(earthFood < ceresFood)
        #expect(earthMachinery < ceresMachinery)
    }

    @Test
    func coreLoopCatalogAndStateRoundTripTogether() throws {
        let scenario = GameContent.coreLoop
        let data = try JSONEncoder().encode(scenario)
        let decoded = try JSONDecoder().decode(GameScenario.self, from: data)

        #expect(decoded == scenario)
    }

    @Test
    func assetManifestCoversFixtureCommodities() {
        let scenario = GameContent.coreLoop
        let manifestNames = Set(AssetManifest.all.map(\.rawValue))
        let stationAssetNames = scenario.catalog.stations.values.flatMap { station in
            [
                station.visualIdentity.backgroundAssetName,
                station.visualIdentity.foregroundAssetName,
                station.visualIdentity.authorityPortraitAssetName,
                station.visualIdentity.mapIconAssetName,
            ].compactMap { $0 }
        }

        #expect(Set(AssetManifest.commodityIcons.keys) == Set(scenario.catalog.commodities.keys))
        let stations = scenario.catalog.stations.values
        #expect(stations.allSatisfy { $0.interior != nil })
        #expect(Set(stations.compactMap(\.interior)) == Set(PortInterior.allCases))
        #expect(AssetManifest.interiors.count == stations.count * 4)
        #expect(Set(AssetManifest.interiors).isSubset(of: AssetManifest.all))
        #expect(Set(AssetManifest.dockEquipment).isSubset(of: AssetManifest.all))
        #expect(Set(AssetManifest.bulletins).isSubset(of: AssetManifest.all))
        #expect(Set(AssetManifest.all).count == AssetManifest.all.count)
        #expect(Set(scenario.catalog.stories.map(\.kind)) == Set(WorldEventKind.allCases))
        #expect(Set(scenario.catalog.stories.map { $0.kind.art }).isSubset(of: manifestNames))
        #expect(Set(stationAssetNames).isSubset(of: manifestNames))
    }

    @Test func publishedHullsKeepTheirRegistrationArtAndADealer() throws {
        let catalog = GameContent.newCareer.catalog
        // Published IDs survive changes of role or builder. New models need
        // no fixed total, equal-size families or matching array positions.
        for name in ["cicada", "swift", "mule", "caravel", "skiff", "sounding", "gantry", "massif"] {
            let hull = try #require(catalog.hulls[ShipHullID(rawValue: "hull." + name)])
            #expect(hull.asset == "ship.\(name).docked")
            #expect(!hull.dealers.isEmpty)
        }
        let cicada = try #require(catalog.hulls[.cicada])
        #expect(cicada.builder == .meridian && cicada.design.rig == .packetHatch)
        // The dock, yard and flight marker all use the same refittable side view.
        #expect(cicada.design.landed == nil && cicada.design.mapIcon == nil)
    }

    @Test func eachShipDeclaresAUsableWorkshopAndBerth() throws {
        let catalog = GameContent.coreLoop.catalog
        let assets = Set(AssetManifest.all)
        #expect(Set(AssetManifest.shipSystems).isSubset(of: assets))
        #expect(Set(AssetManifest.shipArt(in: catalog)).isSubset(of: assets))
        for model in catalog.hulls.values {
            let design = model.design
            let berth = design.berth
            #expect(model.hold > 0 && model.tank > 0 && model.price > 0)
            #expect(model.dryMass > 0 && model.driveRating > 0 && model.burns.contains(.economy))
            #expect(Set(model.burns).count == model.burns.count)
            #expect(!model.dealers.isEmpty && Set(model.dealers).count == model.dealers.count)
            #expect(model.dealers.allSatisfy { catalog.stations[$0] != nil })
            #expect(!model.asset.isEmpty)
            if let bay = model.bay {
                #expect(catalog.commodities[bay.commodity] != nil)
                #expect(bay.capacity > 0 && bay.capacity < model.hold)
            }
            #expect(berth.width > 0 && (1...809).contains(berth.bottom))
            #expect([berth.hatchX, berth.hatchY, berth.socketX, berth.socketY].allSatisfy { (0...1).contains($0) })
            #expect(design.pads.count >= 2 && Set(design.pads.map(\.x)).count == design.pads.count)
            for pad in design.pads {
                #expect((0...1).contains(pad.y))
                #expect((0...1).contains(pad.x))
            }
            for part in model.systems {
                #expect(part.spec.price > 0 && part.spec.builder == model.builder)
                #expect(assets.contains(AssetID(rawValue: part.asset)))
                #expect(Set(model.dealers).isSubset(of: catalog.suppliers(of: part)))
            }
        }
    }

    @Test func eachSaleableFittingHasItsOwnRegisteredStructure() throws {
        let catalog = GameContent.coreLoop.catalog
        var sheets = Set<String>()
        for hull in catalog.hulls.values {
            let plan = try #require(hull.design.plan, "\(hull.displayName) needs a drawing")
            #expect(sheets.insert(plan.sheet).inserted)
            #expect(AssetManifest.all.contains(AssetID(rawValue: plan.sheet)))
            #expect(plan.metres > 0 && plan.span > 0 && plan.span <= plan.width)
            #expect(!plan.story.isEmpty && !plan.rooms.isEmpty)
            #expect(Set(plan.rooms.map(\.title)).count == plan.rooms.count)
            for room in plan.rooms {
                #expect(!room.note.isEmpty && !room.title.isEmpty)
                #expect((0..<plan.width).contains(room.x) && (0..<plan.height).contains(room.y))
                #expect(room.width > 0 && room.width <= plan.width)
            }
            #expect(Set(plan.systems.keys) == Set(hull.systems))
            #expect(Set(plan.utilities.keys) == Set(UtilityFitting.allCases))
            let sites = Array(plan.systems.values) + Array(plan.utilities.values)
            let layers = sites.map(\.layer) + [plan.deck]
            #expect(Set(layers).count == layers.count)
            for layer in layers {
                #expect(layer.width > 0 && layer.height > 0)
                #expect(layer.x >= 0 && Double(layer.x + layer.width) <= plan.width)
                #expect(layer.y >= 0 && Double(layer.y + layer.height) <= plan.height)
                for other in layers where layer != other {
                    let beside = layer.left + layer.width <= other.left || other.left + other.width <= layer.left
                    let above = layer.top + layer.height <= other.top || other.top + other.height <= layer.top
                    #expect(beside || above, "\(plan.sheet) has overlapping crops")
                }
            }
            for site in sites {
                #expect(!site.name.isEmpty && !site.note.isEmpty && !site.roots.isEmpty)
                for root in site.roots {
                    let layer = site.layer
                    #expect((layer.x..<(layer.x + layer.width)).contains(Int(root.x)))
                    #expect((layer.y..<(layer.y + layer.height)).contains(Int(root.y)))
                }
            }
            for system in plan.systems.values {
                for fitting in plan.utilities.values {
                    #expect(Set(system.roots).isDisjoint(with: fitting.roots))
                }
            }
        }
    }
}
