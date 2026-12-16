import GameContent
import GameCore
import SpriteKit
import SwiftUI
import Testing
@testable import SpaceTrader

@MainActor
struct CeresTests {
    private let port = StationID(rawValue: "station.ceres-mining-one")
    private let water = CommodityID(rawValue: "commodity.water")
    private let ore = BerthState.ore
    private let size = CGSize(width: 1_210, height: 640)

    private func game(localStrike: Bool = false) -> GameStore {
        var scenario = GameContent.coreLoop
        if localStrike {
            // Exercise the actual Ceres edition independently of how many
            // other stations are eligible for a walkout in this build.
            scenario.catalog.stories.removeAll { story in
                story.kind == .strike && !story.impacts.contains { $0.station == port }
            }
        }
        scenario.initialState.player.credits = (scenario.catalog.hulls[.init(rawValue: "hull.massif")]?.price ?? 0) + 22_300
        scenario.initialState.worldSeed = 11
        return GameStore(scenario: scenario, repository: nil, clock: SystemUnixWallClock(), gameSecondsPerRealSecond: 0)
    }

    private func view(_ game: GameStore) throws -> BerthState {
        let station = try #require(game.catalog.stations[port])
        let ship = try #require(game.state.player.boardedShip)
        let hull = try #require(game.catalog.hulls[ship.hull])
        return try #require(BerthState(station: station, asset: hull.asset, ship: ship, state: game.state))
    }

    private func settle(_ command: GameCommand, in game: GameStore) -> GameFeedback {
        let receipt = GameFeedback(result: game.send(command), catalog: game.catalog)
        #expect(receipt.accepted)
        return receipt
    }

    private func play(_ scene: BerthScene, frames: Int, after start: Int = 0) {
        for step in start...(start + frames) { scene.update(Double(step) / 24) }
    }

    @Test
    func resizingTheWindowKeepsTradingSpaceInBothViews() {
        for (width, height) in [(780, 1000), (904, 1240), (1080, 1440), (1133, 700),
                                (820, 604), (1140, 780), (1220, 540), (1460, 615), (1728, 850)] {
            let bounds = CGSize(width: width, height: height)
            for expand in [false, true] {
                let layout = StationLayout(size: bounds, sizeClass: .regular, folded: true,
                                           largeText: false, expand: expand)
                #expect(!layout.folded && !layout.compact)
                #expect(layout.expanded == expand)
                #expect(layout.counter == (expand && width > height))
                let occupied = layout.workHeight + layout.keyHeight + layout.instrumentHeight +
                    (layout.sideBySide ? 0 : layout.berthHeight)
                #expect(abs(occupied - bounds.height) < 0.01)
                if layout.sideBySide {
                    #expect(layout.berthWidth <= bounds.width - 820)
                    #expect(layout.radioHeight >= 140)
                }
                if expand { #expect(layout.radioWidth == 0 && layout.radioHeight == 0) }
                if layout.counter {
                    #expect(layout.keyHeight == 0 && layout.workHeight >= 85)
                } else {
                    #expect(layout.workHeight >= 310)
                    #expect(layout.keyHeight >= 44)
                }
            }
        }
        let compact = StationLayout(size: CGSize(width: 600, height: 640), sizeClass: .compact,
                                  folded: true, largeText: false, expand: true)
        #expect(compact.folded && !compact.expanded)
        #expect(!StationLayout(size: size, sizeClass: .regular, folded: false, largeText: true,
                               expand: true).canExpand)
        #expect(StationLayout(size: size, sizeClass: .regular, folded: false, largeText: false).canExpand)
    }

    @Test
    func loadingUsesThePacketHatchAndNeverReplaysAnOldReceipt() throws {
        let game = game()
        let empty = try view(game)
        let ship = try #require(empty.ship)
        let scene = BerthScene(size: size, berth: empty)
        let carriage = try #require(scene.childNode(withName: "//hoist"))
        let hatch = try #require(scene.childNode(withName: "//hatch"))
        #expect(scene.childNode(withName: "//apron.tug") == nil)
        #expect(hatch.isHidden)
        let receipt = settle(.buy(commodity: water, quantity: 1, station: port, ship: ship), in: game)
        let loaded = try view(game)
        scene.configure(loaded, signal: receipt, reduced: false)
        play(scene, frames: 85)
        #expect(!hatch.isHidden)
        #expect(abs(carriage.position.x - scene.framing.hatch.x) < 0.01)
        let time = scene.elapsed
        scene.size = CGSize(width: 744, height: 482)
        #expect(scene.elapsed == time)
        #expect(carriage === scene.childNode(withName: "//hoist"))
        #expect(abs(carriage.position.x - scene.framing.hatch.x) < 0.01)
        let frame = scene.framing
        #expect(abs((frame.hatch.x - frame.origin.x) / frame.shipWidth - 1121.0 / 1858) < 0.001)
        #expect(abs(frame.hatchWidth / frame.shipWidth - 86.0 / 1858) < 0.001)
        scene.configure(loaded, signal: nil, reduced: false)
        scene.configure(loaded, signal: receipt, reduced: false)
        play(scene, frames: 88, after: 85)
        #expect(hatch.isHidden && scene.lift == nil)
        let reopened = BerthScene(size: size, berth: loaded)
        reopened.configure(loaded, signal: receipt, reduced: false, initial: true)
        reopened.configure(loaded, signal: receipt, reduced: false)
        #expect(reopened.lift == nil)
        let sale = settle(.sell(commodity: water, quantity: 1, station: port, ship: ship), in: game)
        reopened.configure(empty, signal: sale, reduced: false)
        play(reopened, frames: 50)
        #expect(reopened.lift?.handling == .unload(water))
        #expect(reopened.childNode(withName: "//hatch")?.isHidden == false)
    }

    @Test
    func rigidPumpLinksActuallyReachTheHullSocket() throws {
        let game = game()
        let berth = try view(game)
        let ship = try #require(berth.ship)
        let scene = BerthScene(size: size, berth: berth)
        let service = settle(.refuel(units: 1, station: port, ship: ship), in: game)
        scene.configure(try view(game), signal: service, reduced: false)
        play(scene, frames: 55)
        let upper = try #require(scene.childNode(withName: "//upperArm") as? SKSpriteNode)
        let lower = try #require(scene.childNode(withName: "//lowerArm") as? SKSpriteNode)
        let parent = try #require(upper.parent)
        for bounds in [size, CGSize(width: 744, height: 480), CGSize(width: 375, height: 143)] {
            scene.size = bounds
            let socket = scene.framing.socket
            let joint = CGPoint(x: upper.size.width * 1555 / 1781, y: 0)
            let elbow = lower.convert(joint, to: parent)
            let tip = upper.convert(joint, to: parent)
            #expect(abs(upper.anchorPoint.x - 112.0 / 1781) < 0.0001)
            #expect(hypot(elbow.x - upper.position.x, elbow.y - upper.position.y) < 0.01)
            #expect(hypot(tip.x - socket.x, tip.y + socket.y) < 0.01)
        }
    }

    @Test
    func massifsRespectRealLoadsResaleAndReducedMotion() throws {
        let game = game()
        let scene = BerthScene(size: size, berth: try view(game))
        let offer = try game.state.purchaseQuote(for: .init(rawValue: "hull.massif"), catalog: game.catalog)
        let buy = settle(.purchase(offer), in: game)
        scene.configure(try view(game), signal: buy, reduced: false)
        #expect(scene.childNode(withName: "//hatch") == nil)
        #expect(scene.childNode(withName: "//bin.2")?.isHidden == true)
        let receipt = settle(.buy(commodity: ore, quantity: 240, station: port, ship: offer.ship.id), in: game)
        let full = try view(game)
        #expect(full.leftStock.count < scene.berth.leftStock.count)
        scene.configure(full, signal: receipt, reduced: false)
        #expect(scene.lift?.bins == [2, 1, 0])
        #expect(full.fill == 1 && scene.displayedFill == 0)
        play(scene, frames: 90)
        #expect(abs(scene.displayedFill - 1.0 / 3) < 0.001)
        #expect(scene.childNode(withName: "//bin.2")?.isHidden == false)
        #expect(scene.childNode(withName: "//bin.1")?.isHidden == true)
        let sale = settle(.sell(commodity: ore, quantity: 80, station: port, ship: offer.ship.id), in: game)
        let partial = try view(game)
        let settled = game.state
        scene.configure(partial, signal: sale, reduced: false)
        play(scene, frames: 162, after: 90)
        #expect(scene.lift?.bins == [0])
        #expect(scene.displayedFill == 1)
        play(scene, frames: 165, after: 252)
        #expect(scene.lift == nil && scene.displayedFill == partial.fill)
        #expect(scene.childNode(withName: "//bin.0")?.isHidden == true)
        #expect(game.state == settled)
        let last = settle(.sell(commodity: ore, quantity: 160, station: port, ship: offer.ship.id), in: game)
        let empty = try view(game)
        scene.configure(empty, signal: last, reduced: false)
        #expect(scene.lift?.bins == [1, 2])
        scene.configure(empty, signal: last, reduced: true)
        let frozen = scene.elapsed
        scene.update(90_000)
        #expect(scene.lift == nil && scene.displayedFill == 0 && scene.elapsed == frozen)
        scene.configure(empty, signal: last, reduced: false)
        scene.update(120_000)
        #expect(scene.lift == nil && scene.elapsed - frozen < 0.101)
    }
}

extension CeresTests {
    @Test
    func localArrivalOfFlareDrivesShuttersAndStrikeStopsFreight() throws {
        let game = game(localStrike: true)
        let mars = StationID(rawValue: "station.mars-arcadia-exchange")
        let ship = try #require(game.state.player.boardedShip?.id)
        let order = try #require(game.state.board.offers.first { $0.destination == mars && $0.commodity == water })
        let parts = CommodityID(rawValue: "commodity.machinery")
        _ = settle(.sell(commodity: parts, quantity: 1, station: port, ship: ship), in: game)
        _ = settle(.buy(commodity: water, quantity: 8, station: port, ship: ship), in: game)
        _ = settle(.signAndDepart(offer: order.id, burnProfile: .economy, ship: ship), in: game)
        func advance(to date: GameTime?) throws {
            let target = try #require(date)
            #expect(game.send(.advanceTime(to: target)).wasAccepted)
        }
        try advance(to: game.state.activeJourney?.arrivesAt)
        let here = try #require(game.state.player.boardedShip)
        _ = settle(.refuel(units: here.fuelCapacity - here.fuel, station: mars, ship: ship), in: game)
        _ = settle(.depart(destination: port, burnProfile: .economy, ship: ship), in: game)
        try advance(to: game.state.activeJourney?.arrivesAt)

        func find(_ kind: WorldEventKind) throws -> WorldEvent? {
            for _ in 0..<192 {
                if let event = game.state.liveEvents.first(where: {
                    $0.kind == kind && $0.affects(port) && $0.startsAt > game.state.currentTime
                }) { return event }
                try advance(to: game.state.world?.nextAnnouncement)
            }
            return nil
        }

        let storm = try #require(try find(.storm))
        let impact = try #require(storm.impacts.first { $0.station == port })
        let onset = storm.begins(impact)
        try advance(to: GameTime(elapsedSeconds: onset.elapsedSeconds - 1))
        let before = try view(game)
        #expect(before.flare == 0)
        let scene = BerthScene(size: size, berth: before)
        let shutter = try #require(scene.childNode(withName: "//shutters"))
        #expect(shutter.isHidden)
        try advance(to: onset)
        let local = try view(game)
        #expect(local.flare > 0)
        scene.configure(local, signal: nil, reduced: false)
        play(scene, frames: 3)
        #expect(!shutter.isHidden)
        let start = shutter.position
        play(scene, frames: 60, after: 3)
        #expect(shutter.position.y < start.y)
        try advance(to: storm.recoversAt)
        scene.configure(try view(game), signal: nil, reduced: true)
        #expect(shutter.isHidden)

        let strike = try #require(try find(.strike))
        try advance(to: strike.startsAt)
        let trade = settle(.buy(commodity: water, quantity: 1, station: port, ship: ship), in: game)
        let picket = try view(game)
        #expect(picket.strike && picket.lineStopped)
        scene.configure(picket, signal: trade, reduced: false)
        play(scene, frames: 48, after: 63)
        #expect(scene.lift == nil && game.state.player.boardedShip?.cargo[water] == 1)
        #expect(scene.childNode(withName: "//pickets")?.isHidden == false)
        let train = try #require(scene.childNode(withName: "//tram"))
        let stopped = train.position
        play(scene, frames: 30, after: 111)
        #expect(train.position == stopped)
        try advance(to: strike.recoversAt)
        scene.configure(try view(game), signal: nil, reduced: false)
        play(scene, frames: 48, after: 141)
        #expect(train.position.x > stopped.x)
        #expect(scene.childNode(withName: "//pickets")?.isHidden == true)
    }

    @Test
    func theTimetableDrivesAFlightOnlyOnceAndTheShowroomHasEmptyBins() throws {
        let game = game()
        let station = try #require(game.catalog.stations[port])
        let layout = StationLayout(size: size, sizeClass: .regular, folded: false, largeText: false)
        let dock = Dock(store: game, station: station, ship: try #require(game.state.player.boardedShip),
                        layout: layout, assistance: nil, show: { _ in }, service: { _ in },
                        reviewJob: { _ in }, trade: { _ in }, plan: { _ in }, feedback: { _ in })
        let day = CoreLoopCommandHandler.gameDaySeconds
        let sailing = GameTime(elapsedSeconds: day * 60)
        try #require(game.send(.advanceTime(to: GameTime(elapsedSeconds: sailing.elapsedSeconds - 1))).wasAccepted)
        #expect(dock.linerDeparture == nil)
        try #require(game.send(.advanceTime(to: sailing)).wasAccepted)
        #expect(dock.linerDeparture == sailing)
        var berth = try view(game)
        berth.departure = dock.linerDeparture
        let scene = BerthScene(size: size, berth: berth)
        #expect(scene.childNode(withName: "//liner") != nil)
        play(scene, frames: 340)
        scene.configure(berth, signal: nil, reduced: false)
        #expect(scene.childNode(withName: "//liner") == nil)
        for model in game.catalog.hulls.values {
            let sample = try #require(BerthState(station: station, asset: model.asset, ship: nil, state: game.state))
            scene.configure(sample, signal: nil, reduced: true)
            #expect(scene.displayedFill == 0 && scene.lift == nil)
            #expect(scene.framing.origin.x < scene.framing.hatch.x)
            #expect(scene.framing.hatch.x < scene.framing.origin.x + scene.framing.shipWidth)
            if sample.isMassif {
                #expect(model.thumbnail() == AssetManifest.massifLanded.rawValue)
                #expect(scene.childNode(withName: "//bin.0")?.isHidden == true)
            }
        }
    }

    @Test func everyDockStandStaysOnTheDeckAsTheShipScales() throws {
        let scenario = GameContent.coreLoop
        let station = try #require(scenario.catalog.stations[port])
        for model in scenario.catalog.hulls.values {
            let ship = model.stockShip(id: ShipID(rawValue: "sample"), serial: 1)
                .configured(system: model.systems.last).configured(with: .auxiliaryTank)
            let sample = try #require(BerthState(station: station, asset: model.asset, ship: ship, state: scenario.initialState))
            let scene = BerthScene(size: size, berth: sample)
            let hull = try #require(scene.childNode(withName: "//hull"))
            let stage = try #require(hull.parent?.parent)
            for viewport in [size, CGSize(width: 394, height: 509), CGSize(width: 1248, height: 358)] {
                scene.size = viewport
                for (i, pad) in model.design.pads.enumerated() {
                    let stand = try #require(scene.childNode(withName: "//stand.\(i)"))
                    let foot = try #require(stand.childNode(withName: "foot") as? SKSpriteNode)
                    let base = foot.convert(CGPoint(x: 0, y: -foot.size.height), to: stage)
                    let head = stand.convert(CGPoint.zero, to: stage)
                    let frame = scene.framing
                    #expect(abs(base.y + 704) < 0.01)
                    #expect(abs(head.x - frame.origin.x - frame.shipWidth * pad.x) < 0.01)
                    #expect(abs(-head.y - frame.origin.y - frame.shipHeight * pad.y) < 0.01)
                    #expect(head.y > base.y)
                }
            }
        }
    }

    @Test func paintAndRefitsRefreshTheLiveDockWithoutChangingItsRigOrCargo() throws {
        let game = game()
        let before = try view(game)
        let id = try #require(game.state.player.activeShip)
        let scene = BerthScene(size: size, berth: before)
        let original = scene.childNode(withName: "//hull")
        let geometry = scene.framing
        try #require(game.send(.customize(ship: id, name: "Lark", livery: .solar)).wasAccepted)
        let painted = try view(game)
        scene.configure(painted, signal: nil, reduced: false)
        #expect(painted.finish.paint == .solar)
        #expect(scene.childNode(withName: "//hull") !== original)
        #expect(scene.framing == geometry)
        let offer = try game.state.systemQuote(.relay, for: id, catalog: game.catalog)
        try #require(game.send(.install(offer)).wasAccepted)
        let modified = try view(game)
        scene.configure(modified, signal: nil, reduced: false)
        #expect(modified.finish.system == .relay)
        #expect(scene.framing == geometry && modified.fill == before.fill)
        #expect(scene.lift == nil)
        try #require(game.send(.customize(ship: id, name: "Firefly", livery: .solar)).wasAccepted)
        #expect(try view(game) == modified)
    }
}

#if DEBUG || DOCK_TOUR
extension CeresTests {
    private func visit(_ phase: NorthCutVisit) throws -> GameStore {
        let scenario = try #require(phase.scenario())
        return GameStore(scenario: scenario, repository: nil, clock: SystemUnixWallClock(), gameSecondsPerRealSecond: 0)
    }

    @Test func threeReceiptsRebuildTheSameLedgeBehindTheRailAndOnlyTheLastStartsProduction() throws {
        let invited = try visit(.invitation)
        #expect(invited.projectNews?.next?.job.lanes.first?.id == .northCutFrame)
        let scene = try BerthScene(size: size, berth: view(invited))
        let ledge = try #require(scene.childNode(withName: "//northCut"))
        let bridge = try #require(scene.childNode(withName: "//bridge"))
        #expect(ledge.isHidden && ledge.children.isEmpty)
        #expect(ledge.zPosition < bridge.zPosition)
        var previous: SKTexture?
        for (i, phase) in [NorthCutVisit.frame, .tanks, .online].enumerated() {
            let store = try visit(phase)
            let brief = try #require(store.projectNews)
            #expect(brief.records.count == i + 1)
            #expect(brief.online == (phase == .online))
            if phase == .frame { #expect(Set(brief.cargo.map(\.id)) == [.northCutVessels, .northCutTanks]) }
            if phase == .tanks { #expect(brief.cargo.first?.id == .northCutControls) }
            if phase == .online { #expect(brief.cargo.first?.id == .lunarCellShuttle) }
            let sample = try view(store)
            scene.configure(sample, signal: nil, reduced: false)
            let installed = try #require(ledge.childNode(withName: "installation") as? SKSpriteNode)
            let pressure = try #require(ledge.childNode(withName: "pressure"))
            #expect(!ledge.isHidden)
            #expect(installed.texture !== previous)
            #expect(installed.size.width > 599 && installed.size.width < 601)
            #expect((pressure.alpha > 0) == (phase == .online))
            previous = installed.texture
            scene.configure(sample, signal: nil, reduced: true)
            let frozen = pressure.alpha
            play(scene, frames: 36)
            #expect(pressure.alpha == frozen)
            #expect(scene.lift == nil)
        }
        scene.configure(try view(invited), signal: nil, reduced: false)
        #expect(ledge.isHidden)
    }

    @Test func pressureLightsAndExchangeReadFromTheSameFiniteWaterSupply() throws {
        var scenario = try #require(NorthCutVisit.online.scenario())
        scenario.initialState.markets[port]?.listings[water] = MarketListing(stock: 0)
        let empty = GameStore(scenario: scenario, repository: nil, clock: SystemUnixWallClock())
        let brief = try #require(empty.projectNews)
        #expect(brief.flow?.status == .needsInput)
        #expect(brief.flow?.outputMilli == 0)
        #expect(brief.contribution(to: water) != nil)
        #expect(brief.contribution(to: ore) == nil)
        let scene = try BerthScene(size: size, berth: view(empty))
        let light = try #require(scene.childNode(withName: "//pressure"))
        #expect(light.alpha == 0)
        let producing = try visit(.online)
        scene.configure(try view(producing), signal: nil, reduced: false)
        #expect(light.alpha > 0)
        #expect(producing.projectNews?.flow?.outputMilli == 200)
        let before = light.alpha
        play(scene, frames: 30)
        #expect(before != light.alpha)
    }
}
#endif

extension CeresTests {
    @Test func yokeOnlyShowsTheMachineryUnderItsClamps() throws {
        let fittings = CommodityID(rawValue: "commodity.machinery")
        var scenario = GameContent.coreLoop
        let model = try #require(scenario.catalog.hulls[.yoke])
        let id = try #require(scenario.initialState.player.activeShip)
        scenario.initialState.player.ownedShips[id] = model.stockShip(id: id, serial: 1)
        scenario.initialState.player.credits = 20_000
        let game = GameStore(scenario: scenario, repository: nil, clock: SystemUnixWallClock(), gameSecondsPerRealSecond: 0)
        let empty = try view(game)
        #expect(empty.slingCargo == fittings && empty.fill == 0)
        let scene = BerthScene(size: size, berth: empty)
        let upper = try #require(scene.childNode(withName: "//sling.0"))
        let lower = try #require(scene.childNode(withName: "//sling.1"))
        #expect(upper.isHidden && lower.isHidden)
        try #require(game.send(.buy(commodity: water, quantity: 4, station: port, ship: id)).wasAccepted)
        #expect(try view(game).fill == 0)
        let buy = settle(.buy(commodity: fittings, quantity: 2, station: port, ship: id), in: game)
        scene.configure(try view(game), signal: buy, reduced: false)
        play(scene, frames: 155)
        #expect(!upper.isHidden && lower.isHidden)
        let more = settle(.buy(commodity: fittings, quantity: 6, station: port, ship: id), in: game)
        scene.configure(try view(game), signal: more, reduced: true)
        #expect(!upper.isHidden && !lower.isHidden)
        let sell = settle(.sell(commodity: fittings, quantity: 8, station: port, ship: id), in: game)
        scene.configure(try view(game), signal: sell, reduced: true)
        #expect(upper.isHidden && lower.isHidden)
    }

    @Test func eachStarterUsesItsOwnBerthAndEquipment() throws {
        let scenario = GameContent.newCareer
        let catalog = scenario.catalog
        let station = try #require(catalog.stations[port])
        let origins: [CaptainOrigin] = [.ownName, .offWatch, .dockworker]
        for origin in origins {
            let ship = try #require(scenario.initialState.startingShip(for: origin, in: catalog))
            let hull = try #require(catalog.hulls[ship.hull])
            let berth = try #require(BerthState(station: station, asset: hull.asset, ship: ship,
                                                state: scenario.initialState, catalog: catalog))
            let scene = BerthScene(size: size, berth: berth)
            let sprite = try #require(scene.childNode(withName: "//hull") as? SKSpriteNode)
            #expect(sprite.size.width > 500 && sprite.size.height > 255)
            #expect(berth.finish.design == hull.design)
            #expect(berth.hasRoofHatch == (hull.id == .cicada))
            #expect(scene.framing.shipWidth == CGFloat(hull.design.berth.width))
        }
    }
}
