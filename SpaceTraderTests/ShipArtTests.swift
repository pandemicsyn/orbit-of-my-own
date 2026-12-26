import GameContent
import GameCore
import SpriteKit
import Testing
@testable import SpaceTrader

@MainActor
struct ShipArtTests {
    @Test func everyMountRendersAtNativeSizeWithoutRepaintingTheFactorySprite() throws {
        let game = GameContent.coreLoop
        let id = try #require(game.initialState.player.activeShip)
        for model in game.catalog.hulls.values {
            let stock = model.stockShip(id: id, serial: 1)
            let factory = ShipFinish(model, ship: stock)
            #expect(ShipPainter.image(factory) == nil)
            let base = SKTexture(imageNamed: factory.asset).size()
            for part in model.systems {
                let fitted = stock.configured(system: part)
                let finish = ShipFinish(model, ship: fitted, paint: .lagoon)
                let image = try #require(ShipPainter.image(finish))
                #expect(image.width == Int(base.width) && image.height == Int(base.height))
                #expect(ShipPainter.image(finish) === image)
                let utility = fitted.configured(with: .freightRack)
                let both = ShipFinish(model, ship: utility, paint: .lagoon)
                let layered = try #require(ShipPainter.image(both))
                #expect(image !== layered)
                #expect(both.fitting == .freightRack && both.system == part)
                #expect(image.dataProvider?.data != layered.dataProvider?.data)
                let map = ShipFinish(model, ship: utility, paint: .lagoon, map: true)
                #expect(map.asset == (model.design.mapIcon ?? model.thumbnail(ship: utility)))
                #expect(map.paint == .lagoon)
                if model.design.mapIcon != nil { #expect(map.system == nil && map.fitting == nil) }
            }
        }
    }

    /// Test the actual compiled catalog. A structural part may project into
    /// space, but every root must physically connect on both drawings.
    @Test func fittedHardwareHasSolidSupportOnEveryHull() throws {
        let scenario = GameContent.coreLoop
        for model in scenario.catalog.hulls.values {
            let plan = try #require(model.design.plan)
            let sheet = try HullPixels(#require(ShipPainter.source(plan.sheet)))
            let sites = Array(plan.systems.values) + Array(plan.utilities.values)
            for asset in Set([model.asset, model.thumbnail()]) {
                let stock = try HullPixels(#require(ShipPainter.source(asset)))
                try #require(stock.width == Int(plan.width) && stock.height == Int(plan.height))
                let contacts = [(plan.berth.hatchX, plan.berth.hatchY), (plan.berth.socketX, plan.berth.socketY)]
                for site in sites {
                    let tile = site.layer
                    let note = "\(asset) · \(site.name)"
                    try #require(tile.left + tile.width <= sheet.width && tile.top + tile.height <= sheet.height)
                    for root in site.roots {
                        let x = Int(root.x), y = Int(root.y)
                        #expect(stock.solid(x, y), "\(note) misses the hull")
                        #expect(sheet.solid(x - tile.x + tile.left, y - tile.y + tile.top), "\(note) misses the fitting")
                    }
                    for (u, v) in contacts {
                        let x = Int((u * plan.width).rounded()), y = Int((v * plan.height).rounded())
                        #expect(stock.solid(x, y), "\(note) has no dock contact")
                        #expect(sheet.opacity(x, y, in: tile) == 0, "\(note) obstructs dock equipment")
                    }
                }
            }
        }
    }

    @Test func everyCombinationKeepsItsStructureAndPressureSection() throws {
        let scenario = GameContent.coreLoop
        let catalog = try scenario.catalog.installingContent(GameContent.northlight())
        let id = try #require(scenario.initialState.player.activeShip)
        for model in catalog.hulls.values {
            let plan = try #require(model.design.plan)
            let stock = model.stockShip(id: id, serial: 1)
            let atlas = model.design.plates.flatMap { ShipPainter.plate($0.sheet) } ?? ShipPainter.source(plan.sheet)
            let base = ShipPainter.image(ShipFinish(model, ship: stock)) ?? ShipPainter.source(model.thumbnail())
            let sheet = try HullPixels(#require(atlas))
            let factory = try HullPixels(#require(base))
            let baseDeck = try HullPixels(#require(ShipPainter.image(ShipFinish(model, ship: stock, cutaway: true))))
            var fingerprints = Set<Int>()
            let systems: [ShipSystem?] = [nil] + model.systems
            let utilities: [UtilityFitting?] = [nil] + UtilityFitting.allCases
            for system in systems {
                for utility in utilities {
                    try autoreleasepool {
                        let ship = stock.configured(system: system).configured(with: utility)
                        let finish = ShipFinish(model, ship: ship)
                        let section = ShipFinish(model, ship: ship, cutaway: true)
                        let exterior = try ShipPainter.image(finish).map(HullPixels.init) ?? factory
                        let opened = try HullPixels(#require(ShipPainter.image(section)))
                        let layers = [system.flatMap { plan.systems[$0]?.layer }, utility.flatMap { plan.utilities[$0]?.layer }]
                            .compactMap { $0 }
                        let note = "\(model.displayName) · \(system?.spec.name ?? "stock") · \(utility?.title ?? "stock")"
                        try #require(exterior.width == factory.width && exterior.height == factory.height)
                        try #require(opened.width == factory.width && opened.height == factory.height)
                        let sample = exterior.compare(factory: factory, opened: opened, baseDeck: baseDeck,
                                                      sheet: sheet, layers: layers, deck: plan.deck)
                        #expect(fingerprints.insert(sample.hash).inserted, "\(note) duplicates another build")
                        #expect(sample.drift == 0, "\(note) displaced a room, assembly or section boundary")
                        #expect(sample.deck > 100, "\(note) has no interior")
                        #expect(sample.hits.allSatisfy { $0 > 90 }, "\(note) lost an assembly")
                        for pad in plan.pads {
                            let x = Int((pad.x * plan.width).rounded()), y = Int((pad.y * plan.height).rounded())
                            #expect(exterior.alpha(x, y) > 190, "\(note) misses a support")
                        }
                    }
                }
            }
            #expect(fingerprints.count == systems.count * utilities.count)
        }
    }

    @Test func portablePlatesReachTheLibraryTheMapAndTheActualDock() throws {
        var sample = GameContent.coreLoop
        sample.catalog = try sample.catalog.installingContent(GameContent.northlight())
        let filing = try #require(sample.catalog.shipIntroductions.first)
        let model = try #require(sample.catalog.hulls[filing.hull])
        let plates = try #require(model.design.plates)
        #expect(GameContent.northlightPortrait == plates.stock)
        let station = try #require(sample.catalog.stations[model.dealers[0]])
        let id = try #require(sample.initialState.player.activeShip)
        let stock = model.stockShip(id: id, serial: 1)
        let miniature = try #require(ShipPainter.image(ShipFinish(model, ship: stock), maxWidth: 120))
        #expect(miniature.width == 120 && miniature.height == 42)
        let unpainted = try HullPixels(miniature)
        let repainted = try HullPixels(#require(ShipPainter.image(ShipFinish(model, ship: stock, paint: .lagoon), maxWidth: 120)))
        #expect(unpainted.pixels != repainted.pixels)
        #expect(unpainted.pixels.map { $0 >> 24 } == repainted.pixels.map { $0 >> 24 })
        let ship = stock.configured(system: .longwing).configured(with: .freightRack)
        let map = ShipFinish(model, ship: ship, map: true)
        #expect(map.texture(maxWidth: 120)?.size().width == 120)
        let berth = try #require(BerthState(station: station, asset: model.asset, ship: ship,
                                             state: sample.initialState, catalog: sample.catalog))
        let scene = BerthScene(size: CGSize(width: 985, height: 412), berth: berth)
        let hull = try #require(scene.childNode(withName: "//hull") as? SKSpriteNode)
        #expect(hull.texture?.size() == CGSize(width: 1086, height: 380))
        #expect(berth.finish.fitting == .freightRack && berth.finish.system == .longwing)
    }

    private struct HullPixels {
        let width, height: Int
        let pixels: [UInt32]

        init(_ image: CGImage) throws {
            width = image.width
            height = image.height
            let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                 bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: format))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let data = try #require(context.data).assumingMemoryBound(to: UInt32.self)
            pixels = Array(UnsafeBufferPointer(start: data, count: width * height))
        }

        func alpha(_ x: Int, _ y: Int) -> UInt32 { pixels[y * width + x] >> 24 }

        func solid(_ x: Int, _ y: Int) -> Bool {
            guard x >= 4, x + 4 < width, y >= 4, y + 4 < height else { return false }
            for j in -4...4 {
                for i in -4...4 where alpha(x + i, y + j) < 235 { return false }
            }
            return true
        }

        func opacity(_ x: Int, _ y: Int, in tile: ShipDesign.Layer) -> UInt32 {
            let i = x - tile.x, j = y - tile.y
            guard i >= 0, j >= 0, i < tile.width, j < tile.height else { return 0 }
            return alpha(tile.left + i, tile.top + j)
        }

        // Sample registered pixels across the entire frame. Compare opaque
        // structure exactly, excluding fractional edges at the painted seams.
        func compare(factory: Self, opened: Self, baseDeck: Self, sheet: Self,
                     layers: [ShipDesign.Layer], deck: ShipDesign.Layer)
        -> (hash: Int, drift: Int, hits: [Int], deck: Int) {
            var hash = Hasher(), drift = 0, deckHits = 0
            var hits = [Int](repeating: 0, count: layers.count)
            for y in stride(from: 3, to: height, by: 7) {
                for x in stride(from: 3, to: width, by: 7) {
                    let i = y * width + x
                    hash.combine(pixels[i])
                    if opened.alpha(x, y) != alpha(x, y) { drift += 1 }
                    if sheet.opacity(x, y, in: deck) == 255 && factory.alpha(x, y) == 255 {
                        if opened.pixels[i] != baseDeck.pixels[i] { drift += 1 }
                        if opened.pixels[i] != factory.pixels[i] { deckHits += 1 }
                    }
                    for (n, part) in layers.enumerated() where sheet.opacity(x, y, in: part) == 255 {
                        let source = (y - part.y + part.top) * sheet.width + x - part.x + part.left
                        if pixels[i] != sheet.pixels[source] { drift += 1 }
                        if factory.pixels[i] != pixels[i] { hits[n] += 1 }
                    }
                }
            }
            return (hash.finalize(), drift, hits, deckHits)
        }
    }

@Test func plansPreviewBothSlotsAtListPriceWithoutChangingTheShip() throws {
        let catalog = GameContent.coreLoop.catalog
        for hull in catalog.hulls.values {
            let ship = hull.stockShip(id: ShipID(rawValue: "sample"), serial: 1, livery: .orchid)
            let builds = ShipPlanFit.builds(hull)
            #expect(Set(builds).count == (hull.systems.count + 1) * (UtilityFitting.allCases.count + 1))
            for fit in builds {
                let preview = fit.applying(to: ship)
                let price = fit.newCost(on: hull)
                let parts = (fit.system?.spec.price ?? 0) + (fit.utility == nil ? 0 : UtilityFitting.price)
                let rig = hull.rigging(for: nil)
                let rigging = (fit.system == nil ? 0 : rig.system) + (fit.utility == nil ? 0 : rig.utility)
                #expect(price.parts == parts && price.rigging == rigging)
                #expect(preview.system == fit.system && preview.fitting == fit.utility)
                #expect(preview.livery == .orchid && preview.id == ship.id)
                #expect(ShipPlanFit.stock.applying(to: preview) == ship)
            }
            #expect(ship.system == nil && ship.fitting == nil)
        }
    }

    @Test func roomTargetsStayOnTheDeckAndCenterInPortraitAndLandscape() throws {
        for hull in GameContent.coreLoop.catalog.hulls.values {
            let plan = try #require(hull.design.plan)
            let sheet = try HullPixels(#require(ShipPainter.source(plan.sheet)))
            for room in plan.rooms {
                let note = "\(hull.displayName) · \(room.title)"
                #expect(sheet.opacity(Int(room.x), Int(room.y), in: plan.deck) > 192, "\(note) is outside the pressure section")
                for size in [CGSize(width: 1080, height: 466), CGSize(width: 834, height: 440),
                             CGSize(width: 390, height: 244)] {
                    let overview = ShipPlanFrame(plan: plan, size: size, room: nil, cutaway: true)
                    let detail = ShipPlanFrame(plan: plan, size: size, room: room, cutaway: true)
                    #expect(overview.bounds.contains(overview.point(room)))
                    #expect(detail.scale > overview.scale)
                    #expect(abs(detail.point(room).x - size.width / 2) < 0.001)
                    #expect(abs(detail.point(room).y - size.height / 2) < 12)
                }
            }
        }
    }

    @Test func factoryBandsFollowPaintablePlatingWithoutChangingTheSilhouette() throws {
        let catalog = GameContent.coreLoop.catalog
        let editions: [FactoryEdition] = [.slipstream, .loadstar, .anvil, .thermocline]
        for hull in catalog.hulls.values {
            let edition = try #require(editions.first { $0.builder == hull.builder })
            let ship = hull.stockShip(id: ShipID(rawValue: "edition"), serial: 1)
            let plain = ShipFinish(hull, ship: ship, paint: .lagoon)
            let proof = ShipFinish(hull, ship: ship, paint: .lagoon, previewEdition: edition)
            let base = try HullPixels(#require(ShipPainter.image(plain, maxWidth: 320)))
            let paint = try HullPixels(#require(ShipPainter.image(proof, maxWidth: 320)))
            var changed = 0, moved = 0, outside = 0
            for i in base.pixels.indices {
                let a = base.pixels[i], b = paint.pixels[i]
                if abs(Int(a >> 24) - Int(b >> 24)) > 1 { moved += 1 }
                if a != b && a >> 24 == 255 {
                    let x = i % base.width
                    if x < base.width / 4 || x > base.width * 55 / 100 { outside += 1 }
                    changed += 1
                }
            }
            #expect(changed > 12, "\(hull.displayName) has no visible proof bands")
            #expect(moved == 0 && outside == 0, "\(hull.displayName) repainted beyond the bands")
        }
    }

    @Test func aRepaintReachesNewStructureAndLeavesTheOccupiedDeckAlone() throws {
        for model in GameContent.coreLoop.catalog.hulls.values {
            let plan = try #require(model.design.plan)
            let ship = model.stockShip(id: ShipID(rawValue: "sample"), serial: 1)
                .configured(system: model.systems.first).configured(with: .freightRack)
            let plain = ShipFinish(model, ship: ship, cutaway: true)
            let custom = ShipFinish(model, ship: ship, paint: .indigo, cutaway: true)
            let first = try HullPixels(#require(ShipPainter.image(plain)))
            let painted = try HullPixels(#require(ShipPainter.image(custom)))
            let sheet = try HullPixels(#require(ShipPainter.source(plan.sheet)))
            let stock = try HullPixels(#require(ShipPainter.source(model.thumbnail())))
            var tinted = 0, shifted = 0
            for y in stride(from: 1, to: first.height, by: 5) {
                for x in stride(from: 1, to: first.width, by: 5) {
                    let i = y * first.width + x
                    guard first.pixels[i] != painted.pixels[i] else { continue }
                    if first.alpha(x, y) == 255 && sheet.opacity(x, y, in: plan.deck) == 255 { shifted += 1 }
                    if stock.alpha(x, y) == 0 && first.alpha(x, y) == 255 { tinted += 1 }
                }
            }
            #expect(shifted == 0, "\(model.displayName) has painted rooms")
            #expect(tinted > 12, "\(model.displayName) left the entire conversion unpainted")
            let mini = try #require(ShipPainter.image(custom, maxWidth: 320))
            #expect(mini.width == 320)
            #expect(abs(Double(mini.height) - 320 * plan.height / plan.width) <= 0.5)
            #expect(ShipPainter.image(custom, maxWidth: 320) === mini)
        }
    }
}
