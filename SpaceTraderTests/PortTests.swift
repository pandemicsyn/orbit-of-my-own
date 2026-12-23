import GameContent
import GameCore
import GamePersistence
import SpriteKit
import SwiftUI
import Testing
@testable import SpaceTrader

@MainActor
private final class TestDockWindow: NSWindow {
    private var uncovered = true
    override var occlusionState: NSWindow.OcclusionState { uncovered ? .visible : [] }

    func setUncovered(_ value: Bool) {
        uncovered = value
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self)
    }
}

@MainActor
extension SpaceTraderTests {
    private func berth(_ station: StationDefinition, state: GameState,
                       asset: String = AssetManifest.cicadaDocked.rawValue) throws -> BerthState {
        try #require(BerthState(station: station, asset: asset, ship: state.player.boardedShip, state: state))
    }

    @Test
    func coveredMacWindowsPauseIndependentlyOfTheWireAndKeepTheSameScene() throws {
        let scenario = GameContent.coreLoop
        let station = try #require(scenario.catalog.stations.values.first { $0.interior == .gateway })
        let bounds = CGRect(x: 0, y: 0, width: 720, height: 306)
        let window = TestDockWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: true)
        let view = SceneDisplay(frame: bounds)
        let scene = BerthScene(size: bounds.size, berth: try berth(station, state: scenario.initialState))
        view.presentScene(scene)
        window.contentView = view
        #expect(!view.isPaused)
        window.setUncovered(false)
        #expect(view.isPaused)
        view.suspended = true
        window.setUncovered(true)
        #expect(view.isPaused)
        view.suspended = false
        #expect(!view.isPaused)
        window.setUncovered(false)
        window.setUncovered(true)
        #expect(!view.isPaused)
        #expect(view.scene === scene)
        window.contentView = nil
        #expect(view.isPaused)
    }

    @Test
    func arcadiaCraneHandsOffCargoAcrossResizeAndSuspension() throws {
        let game = try firstWire()
        let station = try #require(game.state.player.currentStation.flatMap { game.catalog.stations[$0] })
        let ship = try #require(game.state.player.boardedShip)
        let water = CommodityID(rawValue: "commodity.water")
        let scene = BerthScene(size: CGSize(width: 756, height: 315), berth: try berth(station, state: game.state))
        let hoist = try #require(scene.childNode(withName: "//hoist"))
        let cargo = try #require(hoist.childNode(withName: "cargo"))
        var time = 0.0
        scene.update(time)
        func advance(_ frames: Int) {
            for _ in 0..<frames {
                time += 1.0 / 24.0
                scene.update(time)
            }
        }
        func handle(_ action: GameCommand) throws {
            let receipt = GameFeedback(result: game.send(action), catalog: game.catalog)
            try #require(receipt.accepted)
            scene.configure(try berth(station, state: game.state), signal: receipt, reduced: false)
        }
        try handle(.buy(commodity: water, quantity: 1, station: station.id, ship: ship.id))
        #expect(!cargo.isHidden)
        advance(86)
        #expect(abs(hoist.position.x - scene.framing.hatch.x) < 0.01)
        scene.size = CGSize(width: 402, height: 220)
        #expect(abs(hoist.position.x - scene.framing.hatch.x) < 0.01)
        time += 900
        scene.update(time)
        #expect(scene.lift?.handling == .load(water))
        advance(25)
        #expect(cargo.isHidden)
        advance(52)
        #expect(scene.lift == nil)
        try handle(.sell(commodity: water, quantity: 1, station: station.id, ship: ship.id))
        #expect(cargo.isHidden)
        advance(69)
        #expect(!cargo.isHidden)
        advance(90)
        #expect(scene.lift == nil)
        #expect(scene.childNode(withName: "//hoist") === hoist)
        #expect(game.state.player.boardedShip?.cargo == ship.cargo)
    }

    @Test
    func rapidOrdersFinishTheCurrentHandoffAndCoalesceQueuedReceipts() throws {
        let game = try firstWire()
        let station = try #require(game.state.player.currentStation.flatMap { game.catalog.stations[$0] })
        let ship = try #require(game.state.player.boardedShip)
        let water = CommodityID(rawValue: "commodity.water")
        let mail = CommodityID(rawValue: "commodity.mail")
        let scene = BerthScene(size: CGSize(width: 400, height: 228), berth: try berth(station, state: game.state))
        let hoist = try #require(scene.childNode(withName: "//hoist"))
        let train = try #require(scene.childNode(withName: "//tram"))
        func handle(_ action: GameCommand) throws {
            let receipt = GameFeedback(result: game.send(action), catalog: game.catalog)
            try #require(receipt.accepted)
            scene.configure(try berth(station, state: game.state), signal: receipt, reduced: false)
        }
        scene.update(0)
        try handle(.buy(commodity: water, quantity: 1, station: station.id, ship: ship.id))
        for tick in 1...26 { scene.update(Double(tick) / 24) }
        let positions = (hoist.position.x, train.position.x)
        try handle(.refuel(units: 1, station: station.id, ship: ship.id))
        try handle(.buy(commodity: mail, quantity: 1, station: station.id, ship: ship.id))
        try handle(.sell(commodity: water, quantity: 1, station: station.id, ship: ship.id))
        #expect((hoist.position.x, train.position.x) == positions)
        #expect(scene.lift?.handling == .load(water))
        for tick in 27...162 { scene.update(Double(tick) / 24) }
        #expect(scene.lift?.handling == .unload(water))
        #expect(train.position.x > positions.1)
        for tick in 163...326 { scene.update(Double(tick) / 24) }
        #expect(scene.lift == nil)
        #expect(scene.childNode(withName: "//tram") === train)
        #expect(game.state.player.boardedShip?.cargo[mail] == 1)
    }

    @Test(arguments: PortInterior.allCases)
    func resizingDuringPickupKeepsThePodOnDeckAndBothWallsInFrame(_ port: PortInterior) throws {
        let scenario = GameContent.coreLoop
        let station = try #require(scenario.catalog.stations.values.first { $0.interior == port })
        let state = try berth(station, state: scenario.initialState)
        let art = BerthArt()
        let machinery = DockMachinery(art: art)
        let scenery = PortScenery(port, art: art)
        let cargo = CargoLift(.load(state.leftStock.commodity), from: 0, to: 0)
        let pod = try #require(machinery.node.childNode(withName: "//pod") as? SKSpriteNode)
        let left = try #require(scenery.background.childNode(withName: "//wall.left"))
        let right = try #require(scenery.background.childNode(withName: "//wall.right"))
        for width: CGFloat in [1210, 744, 1340, 1460, 1630, 1440, 1210] {
            let size = CGSize(width: width, height: width == 744 ? 503 : 311)
            let f = BerthFraming(size: size, berth: state, aspect: 1.6)
            scenery.layout(f)
            machinery.layout(f)
            _ = machinery.draw(f, berth: state, time: 0, lift: cargo, age: 0, service: -1, fitting: false)
            let bottom = machinery.node.convert(CGPoint(x: 0, y: pod.frame.minY), from: try #require(pod.parent))
            #expect(abs(bottom.x - f.pier.x) < 0.01)
            #expect(abs(bottom.y + f.pier.y) < 0.01)
            #expect(abs(pod.size.width * f.module - f.hatchWidth) < 0.01)
            #expect(left.isHidden == (f.extraWall == 0))
            #expect(right.isHidden == (f.extraWall == 0))
            #expect(left.frame.minX <= BerthFraming.center - f.span / 2)
            #expect(right.frame.maxX >= BerthFraming.center + f.span / 2)
        }
    }

    @Test(arguments: PortInterior.allCases)
    func everyLiveSetReframesAndTracksOnlyItsOwnInventory(_ port: PortInterior) throws {
        let scenario = GameContent.coreLoop
        let station = try #require(scenario.catalog.stations.values.first { $0.interior == port })
        var state = scenario.initialState
        let initial = try berth(station, state: state)
        let scene = BerthScene(size: CGSize(width: 1140, height: 633), berth: initial)
        let name: String = switch port {
        case .ceres: "tram"
        case .arcadia: "courier"
        case .gateway: "ferry"
        case .aerostat: "gondola.west"
        case .helios: "ladle"
        case .freeport: "iceLift"
        case .quiet: "race"
        case .stillwater: "barge"
        case .farSound: "skimmer"
        }
        let local = try #require(scene.childNode(withName: "//" + name))
        let start = local.position
        let angle = local.zRotation
        for tick in 0...57 { scene.update(Double(tick) / 24) }
        #expect(local.position != start || local.zRotation != angle)
        #expect(scene.childNode(withName: "//apron.tug") == nil)
        #expect(scene.childNode(withName: "//pump") != nil)
        let left = try #require(scene.childNode(withName: "//foreground.left"))
        let right = try #require(scene.childNode(withName: "//foreground.right"))
        for size in [CGSize(width: 385, height: 215), CGSize(width: 744, height: 501),
                     CGSize(width: 1366, height: 860), CGSize(width: 960, height: 211)] {
            scene.size = size
            let frame = scene.framing
            #expect(abs(right.position.x - left.position.x - frame.span) < 0.01)
            #expect(frame.origin.x > left.position.x)
            #expect(frame.origin.x + frame.shipWidth < right.position.x)
            #expect(frame.pier.x > frame.hatch.x && frame.pier.x < right.position.x)
            #expect(local === scene.childNode(withName: "//" + name))
        }
        let storage = try #require(station.marketRules[initial.leftStock.commodity]?.storageCapacity)
        state.markets[station.id]?.listings[initial.leftStock.commodity]?.stockMilli = storage * 1000
        state.markets[station.id]?.listings[initial.rightStock.commodity]?.stockMilli = 0
        let snapshot = try berth(station, state: state)
        let frozen = local.position
        scene.configure(snapshot, signal: nil, reduced: true)
        #expect(snapshot.leftStock.count == 6 && snapshot.rightStock.count == 0)
        let stacks = try #require(scene.childNode(withName: "//stores"))
        let full = String(snapshot.leftStock.commodity.rawValue.dropFirst("commodity.".count))
        let empty = String(snapshot.rightStock.commodity.rawValue.dropFirst("commodity.".count))
        #expect(stacks.children.filter { $0.name == full && !$0.isHidden }.count == 6)
        #expect(stacks.children.filter { $0.name == empty && $0.isHidden }.count == 6)
        scene.update(7_000)
        #expect(local.position == frozen)
        #expect(state.player == scenario.initialState.player)
    }

}

@MainActor
extension SpaceTraderTests {
    /// Use actual issued stories, including their per-market delays and bids.
    /// The renderer can inspect any station, just like the remote dealer view.
    private func issued(_ kind: WorldEventKind) throws -> (GameState, WorldEvent, GameCatalog) {
        let game = try firstWire()
        for _ in 0..<192 {
            if let report = game.state.liveEvents.first(where: { $0.kind == kind }) {
                return (game.state, report, game.catalog)
            }
            let next = try #require(game.state.world?.nextAnnouncement)
            try #require(game.send(.advanceTime(to: next)).wasAccepted)
        }
        throw NoReport.missing(kind)
    }

    private enum NoReport: Error { case missing(WorldEventKind) }

    @Test
    func shuttersOpenOnLocalTimeAndFollowTheSameFlareAcrossAllPorts() throws {
        let (issuedState, story, catalog) = try issued(.storm)
        var state = issuedState
        var strengths = [CGFloat]()
        for impact in story.impacts {
            let port = try #require(catalog.stations[impact.station])
            let onset = story.begins(impact)
            state.currentTime = GameTime(elapsedSeconds: onset.elapsedSeconds - 1)
            let before = try berth(port, state: state)
            #expect(before.flare == 0)
            state.currentTime = onset
            let active = try berth(port, state: state)
            #expect(active.flare > 0)
            strengths.append(active.flare)
            let scene = BerthScene(size: CGSize(width: 841, height: 441), berth: before)
            let shield = try #require(scene.childNode(withName: "//shutters"))
            #expect(shield.isHidden)
            scene.configure(active, signal: nil, reduced: true)
            #expect(!shield.isHidden)
            #expect(abs(shield.position.y + 21 + active.flare * 215) < 0.01)
            state.currentTime = story.recoversAt
            scene.configure(try berth(port, state: state), signal: nil, reduced: true)
            #expect(shield.isHidden)
        }
        #expect(strengths.count == catalog.stations.count)
        #expect(zip(strengths, strengths.dropFirst()).allSatisfy { $0 > $1 })
    }

    @Test(arguments: [PortInterior.stillwater, .farSound])
    func gasCollectionCoastsToRestWhenInputsRunDryAndResumesInPlace(_ port: PortInterior) throws {
        let game = GameContent.coreLoop
        let station = try #require(game.catalog.stations.values.first { $0.interior == port })
        let resource: CommodityID = port == .stillwater ? .helium : .film
        var state = game.initialState
        let working = try berth(station, state: state)
        #expect(working.collectionRate == 1 && !working.lineStopped)
        var shift = DockShift()
        shift.advance(to: 0, state: working, snap: true)
        shift.advance(to: 2, state: working, snap: false)
        let running = shift.lineTime
        state.markets[station.id]?.listings[resource]?.stockMilli = 0
        let empty = try berth(station, state: state)
        #expect(empty.collectionRate == 0 && empty.lineStopped && !empty.strike)
        shift.advance(to: 2.2, state: empty, snap: false)
        #expect(shift.lineTime > running && shift.lineSpeed > 0 && shift.lineSpeed < 1)
        shift.advance(to: 4, state: empty, snap: false)
        let stop = shift.lineTime
        shift.advance(to: 10, state: empty, snap: false)
        #expect(shift.lineTime == stop && shift.railSpeed == 1)
        state.markets[station.id]?.listings[resource]?.stockMilli = 12_000
        let supplied = try berth(station, state: state)
        shift.advance(to: 10.2, state: supplied, snap: false)
        #expect(!supplied.lineStopped && shift.lineTime > stop && shift.lineTime < stop + 0.2)
    }

    @Test
    func stalledProduceLiftCoastsToARestAndMercuryKeepsCasting() throws {
        let (snapshot, report, catalog) = try issued(.lift)
        let venus = try #require(catalog.stations.values.first { $0.interior == .aerostat })
        let mercury = try #require(catalog.stations.values.first { $0.interior == .helios })
        let delayed = try #require(report.impacts.first { $0.station == mercury.id })
        var state = snapshot
        state.currentTime = report.announcedAt
        let scene = BerthScene(size: CGSize(width: 790, height: 320), berth: try berth(venus, state: state))
        let car = try #require(scene.childNode(withName: "//gondola.west"))
        let ship = try #require(scene.childNode(withName: "//airship"))
        let start = car.position
        scene.update(0)
        state.currentTime = report.startsAt
        let affected = try berth(venus, state: state)
        #expect(affected.lineStopped && !affected.strike)
        let nearby = try berth(mercury, state: state)
        #expect(!nearby.events.contains(.lift))
        scene.configure(affected, signal: nil, reduced: false)
        for tick in 1...36 { scene.update(Double(tick) / 24) }
        let carStop = car.position
        let flight = ship.position
        #expect(carStop != start)
        for tick in 37...84 { scene.update(Double(tick) / 24) }
        #expect(car.position == carStop && ship.position != flight)
        state.currentTime = report.begins(delayed)
        let later = try berth(mercury, state: state)
        #expect(later.events.contains(.lift) && !later.lineStopped)
        state.currentTime = report.recoversAt
        scene.configure(try berth(venus, state: state), signal: nil, reduced: false)
        for tick in 85...132 { scene.update(Double(tick) / 24) }
        #expect(car.position != carStop)
    }

    @Test(arguments: [WorldEventKind.festival, .ice, .yard, .dust, .relay, .orchard, .foundry, .printer])
    func localWorkAppearsAndClearsWithItsStory(_ kind: WorldEventKind) throws {
        let (snapshot, story, catalog) = try issued(kind)
        let impact = try #require(story.impacts.first)
        let port = try #require(catalog.stations[impact.station])
        var state = snapshot
        state.currentTime = story.announcedAt
        let scene = BerthScene(size: CGSize(width: 936, height: 568), berth: try berth(port, state: state))
        let name: String = switch kind {
        case .festival: "festival"
        case .ice: "secondShift"
        case .yard: "newRing"
        case .dust: "dustSeason"
        case .relay: "relay"
        default: "consignment"
        }
        func visible() -> Bool {
            guard let node = scene.childNode(withName: "//" + name) else { return false }
            return !node.isHidden && node.parent?.isHidden != true
        }
        let unique = name != "consignment"
        if unique { #expect(!visible()) }
        state.currentTime = story.begins(impact)
        let active = try berth(port, state: state)
        #expect(active.events.contains(kind))
        scene.configure(active, signal: nil, reduced: true)
        #expect(visible())
        if kind == .yard {
            state.currentTime = GameTime(elapsedSeconds: story.recoversAt.elapsedSeconds - 1)
            let end = try berth(port, state: state)
            #expect(active.yardProgress == 0 && end.yardProgress > 0.99)
            scene.configure(end, signal: nil, reduced: true)
        }
        state.currentTime = story.recoversAt
        let recovery = try berth(port, state: state)
        scene.configure(recovery, signal: nil, reduced: true)
        #expect(!recovery.events.contains(kind))
        if unique { #expect(!visible()) }
    }

    @Test
    func festivalAndSolarAlertCanShareTheSameShift() throws {
        let game = try firstWire()
        let venus = try #require(game.catalog.stations.values.first { $0.interior == .aerostat })
        for _ in 0..<192 {
            let local = game.state.liveEvents.filter { $0.affects(venus.id) }
            if let festival = local.first(where: { $0.kind == .festival }),
               let storm = local.first(where: { $0.kind == .storm }),
               let impact = storm.impacts.first(where: { $0.station == venus.id }) {
                let overlap = max(storm.begins(impact), festival.startsAt, game.state.currentTime)
                if overlap < min(festival.recoversAt, storm.recoversAt) {
                    try #require(game.send(.advanceTime(to: overlap)).wasAccepted)
                    let view = try berth(venus, state: game.state)
                    let scene = BerthScene(size: CGSize(width: 980, height: 500), berth: view)
                    #expect(scene.childNode(withName: "//festival")?.isHidden == false)
                    #expect(scene.childNode(withName: "//shutters")?.isHidden == false)
                    return
                }
            }
            let next = try #require(game.state.world?.nextAnnouncement)
            try #require(game.send(.advanceTime(to: next)).wasAccepted)
        }
        Issue.record("The seeded calendar never produced the Venus overlap")
    }
}

#if DOCK_TOUR
@MainActor
extension SpaceTraderTests {
    @Test func tryingAnotherOriginKeepsTheSignedCaptainSeparate() throws {
        let first = CaptainPreview.sample()
        let draft = try #require(first.catalog.registry?.draft())
        #expect(first.send(.signLicense(draft)).wasAccepted)
        first.stopClock()
        let started = first.state
        let second = CaptainPreview.sample()
        #expect(second.needsLicense)
        #expect(!second.isClockRunning)
        var other = draft
        other.origin = .offWatch
        other.home = try #require(second.catalog.registry?.earth)
        #expect(second.send(.signLicense(other)).wasAccepted)
        second.stopClock()
        #expect(second.state.captain?.license == other)
        #expect(first.state == started)
        #expect(CaptainPreview.sample().needsLicense)
    }

    @Test func galleryOffersFactoryAndEveryCompatiblePartWithoutChangingThePort() async throws {
        var tour = DockVisit()
        let port = tour.port
        let models = GameContent.coreLoop.catalog.hulls.values
        let variants = models.flatMap { HullSample.samples(for: $0) }
        #expect(Set(variants.map(\.id)).count == models.reduce(0) { $0 + 1 + $1.systems.count })
        for sample in variants {
            tour.apply(sample)
            #expect(tour.port == port)
            let dock = await tour.scenario()
            let active = try #require(dock?.initialState.player.boardedShip)
            #expect(active.hull == sample.model.id)
            #expect(active.system == sample.part && active.fitting == sample.utility)
            #expect(active.livery == sample.paint)
            #expect(active.cargoCapacity == sample.ship.cargoCapacity && active.fuelCapacity == sample.ship.fuelCapacity)
        }
    }

    @Test func workshopVisitsAutomaticallyFollowTheSelectedBuilder() async throws {
        var visit = DockVisit()
        visit.paint = .orchid
        visit.utility = .auxiliaryTank
        visit.condition = 50
        let content = GameContent.coreLoop
        for hull in content.catalog.hulls.values.sorted(by: { $0.price < $1.price }) {
            visit.hull = hull.id
            #expect(visit.system == nil || visit.system?.spec.builder == hull.builder)
            for part in hull.systems {
                visit.system = part
                let result = await visit.scenario()
                let ship = try #require(result?.initialState.player.boardedShip)
                #expect(ship.livery == .orchid && ship.condition == 50)
                #expect(ship.fitting == .auxiliaryTank && ship.system == part)
                #expect(ship.fuelCapacity == hull.tank + part.spec.tank + UtilityFitting.auxiliaryTank.tankChange)
                #expect(ship.cargoCapacity == hull.hold + part.spec.hold + UtilityFitting.auxiliaryTank.holdChange)
            }
        }
        visit.resetWorkshop()
        #expect(visit.paint == .factory && visit.condition == 100 && visit.system == nil && visit.utility == nil)
        #expect(content.initialState.player.boardedShip?.livery == .factory)
    }

    @Test(arguments: PortInterior.allCases)
    func demoVisitsOpenEveryOfferedShiftWithAWorkingMarket(_ interior: PortInterior) async throws {
        let content = GameContent.coreLoop
        let station = try #require(content.catalog.stations.values.first { $0.interior == interior })
        var tour = DockVisit(port: station.id)
        for kind in tour.highlights {
            tour.event = kind
            let visit = await tour.scenario()
            let game = try #require(visit, "Missing shift \(kind) at \(interior)")
            let sample = game.initialState
            #expect(sample.player.currentStation == station.id)
            #expect(sample.weather(at: station.id).contains { $0.kind == kind })
            let id = try #require(sample.player.activeShip)
            let test = GameStore(scenario: game, repository: nil, clock: SystemUnixWallClock())
            #expect(test.send(.refuel(units: 1, station: station.id, ship: id)).wasAccepted)
            #expect(content.initialState.player != test.state.player)
        }
        for hull in content.catalog.hulls.values {
            tour.event = nil
            tour.hull = hull.id
            let visit = await tour.scenario()
            let game = try #require(visit)
            let sample = try #require(game.initialState.player.boardedShip)
            #expect(sample.hull == hull.id && sample.fuel < sample.fuelCapacity)
            #expect(game.initialState.player.currentStation == station.id)
        }
    }
}
#endif

// MARK: Live resizing

private struct StillDockClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

/// The game viewport as a window draws it: laid out at the automatic
/// interface scale and drawn at the window's size.
private struct ResizableDock<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { window in
            let factor = InterfaceScale.automatic.factor(in: window.size)
            content
                .frame(width: window.size.width / factor, height: window.size.height / factor)
                .scaleEffect(factor)
                .frame(width: window.size.width, height: window.size.height)
        }
    }
}

/// A window AppKit doesn't shrink to the test Mac's screen, so a 4K
/// viewport is laid out at its full size.
private final class UnconstrainedWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor @Observable
private final class SurfaceSwitch {
    var active = true
}

/// Where each probe landed, by name, in window points.
@MainActor @Observable
private final class Frames {
    var named: [String: CGRect] = [:]
}

/// A captain drags a real window between laptop and desktop sizes while the
/// desk has something open. The desk moves between the berth's row and the
/// space below the gauges, but stays one view, so what it opened stays open.
@MainActor @Suite(.serialized)
struct StationResizeTests {
    private let chips = CommodityID(rawValue: "commodity.chips")
    private let mars = StationID(rawValue: "station.mars-arcadia-exchange")

    private func career() throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: nil, clock: StillDockClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        return store
    }

    private func layout(_ size: CGSize, expand: Bool = false, folded: Bool = false) -> StationLayout {
        StationLayout(size: size, sizeClass: .regular, folded: folded, largeText: false, expand: expand)
    }

    // MARK: Window, accessibility and settling

    private func window(_ view: some View, size: CGSize) -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark)))
        let window = UnconstrainedWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                                         backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // No open or close animation: while the screen is locked each one stalls and strands a thread.
        window.animationBehavior = .none
        window.orderFrontRegardless()
        resize(window, to: size)
        return (window, host)
    }

    private func settle() {
        for _ in 0..<4 { RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
    }

    private func resize(_ window: NSWindow, to size: CGSize) {
        window.setContentSize(size)
        window.contentView?.layoutSubtreeIfNeeded()
        settle()
        #expect(window.contentView?.bounds.size == size)
    }

    /// Builds SwiftUI's accessibility tree, as an assistive client does,
    /// for the length of `body`.
    private func assisted(_ body: () throws -> Void) rethrows {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        try body()
    }

    private func read(_ element: NSObject, _ getter: String) -> Any? {
        element.responds(to: NSSelectorFromString(getter)) ? element.value(forKey: getter) : nil
    }

    private func find(_ id: String, in node: Any) -> NSObject? {
        guard let object = node as? NSObject else { return nil }
        if read(object, "accessibilityIdentifier") as? String == id { return object }
        for child in (read(object, "accessibilityChildren") as? [Any]) ?? [] {
            if let found = find(id, in: child) { return found }
        }
        return nil
    }

    /// Waits up to two seconds for SwiftUI to build the element.
    private func element(_ id: String, in host: NSView) -> NSObject? {
        var found = find(id, in: host)
        for _ in 0..<20 where found == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            found = find(id, in: host)
        }
        return found
    }

    private func press(_ id: String, in host: NSView) throws {
        let target = try #require(element(id, in: host), "No \(id) on screen")
        let selector = NSSelectorFromString("accessibilityPerformPress")
        try #require(target.responds(to: selector))
        typealias Action = @convention(c) (AnyObject, ObjectiveC.Selector) -> Bool
        _ = unsafeBitCast(target.method(for: selector), to: Action.self)(target, selector)
        settle()
    }

    private func frame(_ id: String, in host: NSView) -> CGRect? {
        find(id, in: host).flatMap { read($0, "accessibilityFrame") as? CGRect }
    }

    /// The dock's one SpriteKit view, wherever the window placed it.
    private func scenes(in view: NSView) -> [SKView] {
        (view as? SKView).map { [$0] } ?? view.subviews.flatMap(scenes)
    }

    // MARK: The supply chain over the Exchange

    @Test func theSupplyChainStaysOpenAsAWideWindowNarrowsToALaptop() throws {
        #expect(layout(CGSize(width: 1_920, height: 1_080)).sideBySide)
        #expect(layout(CGSize(width: 1_770, height: 964)).sideBySide)
        #expect(!layout(CGSize(width: 1_140, height: 780)).sideBySide, "The resize moves the desk below the berth")

        let store = try career()
        let navigation = GameNavigation()
        let surface = SurfaceSwitch()
        let dock = ResizableDock { CoverableDock(store: store, navigation: navigation, surface: surface) }
        try assisted {
            let (window, host) = window(dock, size: CGSize(width: 1_920, height: 1_080))
            defer { window.close() }
            let scene = try #require(scenes(in: host).first, "The berth is live")
            try press("exchange." + chips.rawValue, in: host)
            #expect(navigation.ticket.item == chips)
            try press("exchange.supply", in: host)
            let plate = try #require(frame("supply.workspace", in: host), "Supply chain opened")
            #expect(plate.width <= SupplyChainView.largest.width + 1.5 && plate.height <= SupplyChainView.largest.height + 1.5,
                    "A wide window gets the supply chain's own cap, not the full-size panel's: \(plate)")

            for size in [CGSize(width: 1_770, height: 964), CGSize(width: 1_140, height: 780), CGSize(width: 1_920, height: 1_080)] {
                resize(window, to: size)
                #expect(element("supply.workspace", in: host) != nil, "Still open at \(size)")
                #expect(scenes(in: host).count == 1 && scenes(in: host).first === scene, "One live berth at \(size)")
            }

            // The kept workspace still acts on its own item, once.
            resize(window, to: CGSize(width: 1_140, height: 780))
            navigation.ticket.editing = false
            try press("supply.ticket", in: host)
            #expect(element("supply.workspace", in: host) == nil)
            #expect(navigation.ticket.item == chips && navigation.ticket.editing, "The handoff opened the ticket for microchips")

            // Leaving the desk takes the workspace with it, and coming back
            // never brings it back.
            try press("exchange.supply", in: host)
            try #require(element("supply.workspace", in: host) != nil)
            navigation.tab = .jobs
            settle()
            #expect(find("supply.workspace", in: host) == nil, "A tab change withdraws the workspace")
            navigation.tab = .market
            settle()
            #expect(find("supply.workspace", in: host) == nil)

            // Covering the dock withdraws it at either size.
            try press("exchange.supply", in: host)
            try #require(element("supply.workspace", in: host) != nil)
            resize(window, to: CGSize(width: 1_920, height: 1_080))
            #expect(element("supply.workspace", in: host) != nil)
            surface.active = false
            settle()
            #expect(find("supply.workspace", in: host) == nil, "A covered dock withdraws the workspace")
            surface.active = true
            settle()
            #expect(find("supply.workspace", in: host) == nil)
        }
    }

    /// On a 4K display the automatic scale lays the dock out at 1,920 ×
    /// 1,080: the supply chain keeps its cap there, and a good with two or
    /// three production lines shows them, every port and the key unscrolled.
    @Test(arguments: [CGSize(width: 1_920, height: 1_080), CGSize(width: 3_840, height: 2_160)],
          ["commodity.chips", "commodity.metals"])
    func theSupplyChainKeepsItsTicketNearTheTable(_ size: CGSize, _ good: String) throws {
        let item = CommodityID(rawValue: good)
        let store = try career()
        let navigation = GameNavigation()
        try assisted {
            let (window, host) = window(ResizableDock {
                StationView(store: store, navigation: navigation, openPlanner: { _ in }).gameDialogHost()
            }, size: size)
            defer { window.close() }
            try press("exchange." + item.rawValue, in: host)
            try #require(navigation.ticket.item == item)
            try press("exchange.supply", in: host)
            #expect(host.bounds.size == size)
            let factor = InterfaceScale.automatic.factor(in: host.bounds.size)
            let plate = try #require(frame("supply.workspace", in: host))
            let key = try #require(frame("supply.ticket", in: host))
            #expect(plate.width <= SupplyChainView.largest.width * factor + 2 * factor)
            #expect(plate.height <= SupplyChainView.largest.height * factor + 2 * factor)
            #expect(plate.contains(key), "The ticket key is on the plate")
            // Every port's row sits on the plate above the key, unscrolled.
            let rows = portRows(in: host)
            #expect(rows.count == store.catalog.stations.count, "The table lists every port")
            #expect(rows.allSatisfy { plate.contains($0) && $0.minY > key.maxY })
            if let snapshots = ProcessInfo.processInfo.environment["STATION_RESIZE_SNAPSHOTS"],
               let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(snapshots, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try rep.representation(using: .png, properties: [:])?
                    .write(to: folder.appendingPathComponent("supply-\(good)-\(Int(size.width))x\(Int(size.height)).png"))
            }
        }
    }

    /// The supply chain's port rows, in screen coordinates (y up).
    private func portRows(in host: NSView) -> [CGRect] {
        func search(_ node: Any) -> [CGRect] {
            guard let object = node as? NSObject else { return [] }
            if let label = read(object, "accessibilityLabel") as? String, label.contains(" a day, "), label.contains(" in stock, buy "),
               let frame = read(object, "accessibilityFrame") as? CGRect { return [frame] }
            return ((read(object, "accessibilityChildren") as? [Any]) ?? []).flatMap(search)
        }
        return search(host)
    }

    // MARK: The boarding decision over Cabin

    @Test func theBoardingDecisionStaysOpenAsALaptopWindowWidens() throws {
        #expect(!layout(CGSize(width: 1_140, height: 780)).sideBySide)
        #expect(layout(CGSize(width: 1_920, height: 1_080)).sideBySide, "The resize moves the desk beside the berth")
        let store = try career()
        let navigation = GameNavigation()
        navigation.tab = .cabin
        var planned: [PlannerIntent] = []
        let before = store.state
        try assisted {
            let (window, host) = window(ResizableDock {
                StationView(store: store, navigation: navigation, openPlanner: { planned.append($0) }).gameDialogHost()
            }, size: CGSize(width: 1_140, height: 780))
            defer { window.close() }
            try #require(navigation.tab == .cabin, "This ship carries passengers")
            try press("cabin.route." + mars.rawValue, in: host)
            try press("cabin.review", in: host)
            try #require(element("cabin.prompt", in: host) != nil, "The gate's suggestion asks first")
            let scene = try #require(scenes(in: host).first)

            resize(window, to: CGSize(width: 1_920, height: 1_080))
            #expect(element("cabin.prompt", in: host) != nil, "The decision is still open")
            #expect(scenes(in: host).first === scene)
            resize(window, to: CGSize(width: 1_140, height: 780))
            #expect(element("cabin.prompt", in: host) != nil)

            // It still answers for the parties it showed, once.
            try press("cabin.prompt.add", in: host)
            #expect(find("cabin.prompt", in: host) == nil)
            #expect(planned.count == 1 && planned.first?.destination == mars && planned.first?.cabin != nil)
            #expect(store.state == before, "Answering only asked for a plan")
        }
    }

    /// Assistive clients read the parts in the stacks' order: beside the
    /// berth the desk comes before the gauge strip, below it after.
    @Test func theDockReadsInTheStacksOrderAtEitherSize() throws {
        let store = try career()
        let navigation = GameNavigation()
        try assisted {
            let (window, host) = window(ResizableDock {
                StationView(store: store, navigation: navigation, openPlanner: { _ in }).gameDialogHost()
            }, size: CGSize(width: 1_920, height: 1_080))
            defer { window.close() }
            for size in [CGSize(width: 1_920, height: 1_080), CGSize(width: 1_140, height: 780)] {
                resize(window, to: size)
                try #require(element("exchange.supply", in: host) != nil)
                let order = identifiers(in: host)
                let desk = try #require(order.firstIndex(of: "exchange.supply"))
                let gauges = try #require(order.firstIndex(of: "balance.open"))
                let keys = try #require(order.firstIndex(of: "dock.plan"))
                if layout(size).sideBySide {
                    #expect(desk < gauges && gauges < keys, "Beside the berth: desk, gauges, keys")
                } else {
                    #expect(gauges < desk && desk < keys, "Below the berth: gauges, desk, keys")
                }
            }
        }
    }

    /// Every identifier in the accessibility tree, depth first.
    private func identifiers(in node: Any) -> [String] {
        guard let object = node as? NSObject else { return [] }
        let own = (read(object, "accessibilityIdentifier") as? String).map { [$0] } ?? []
        return own + ((read(object, "accessibilityChildren") as? [Any]) ?? []).flatMap(identifiers)
    }

    // MARK: Geometry

    /// The arrangement puts every part exactly where the two stacks did, at
    /// laptop, desktop, portrait, compact, folded and Dock view sizes.
    @Test(arguments: [
        (CGSize(width: 1_140, height: 780), false, false), (CGSize(width: 1_920, height: 1_080), false, false),
        (CGSize(width: 1_770, height: 964), false, false), (CGSize(width: 1_460, height: 615), false, false),
        (CGSize(width: 2_560, height: 1_440), false, false), (CGSize(width: 900, height: 1_200), false, false),
        (CGSize(width: 600, height: 540), false, false), (CGSize(width: 600, height: 540), false, true),
        (CGSize(width: 700, height: 480), false, false), (CGSize(width: 1_140, height: 780), true, false),
        (CGSize(width: 900, height: 1_200), true, false), (CGSize(width: 1_920, height: 1_080), true, false),
    ])
    func theArrangementMatchesTheStacks(_ size: CGSize, _ expand: Bool, _ folded: Bool) {
        let layout = StationLayout(size: size, sizeClass: .regular, folded: folded, largeText: false, expand: expand)
        let stacked = Frames(), arranged = Frames()
        func measure(_ view: some View) {
            let host = NSHostingView(rootView: view)
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            settle()
        }
        measure(StackedProbe(layout: layout, frames: stacked))
        measure(ArrangedProbe(layout: layout, frames: arranged))
        #expect(stacked.named.count == (layout.counter ? 3 : 4))
        #expect(arranged.named == stacked.named, "At \(size), expanded \(expand), folded \(folded)")
    }
}

/// The dock under a cover the test can draw over it, as the Wire or Orders do.
private struct CoverableDock: View {
    let store: GameStore
    let navigation: GameNavigation
    let surface: SurfaceSwitch

    var body: some View {
        StationView(store: store, navigation: navigation, openPlanner: { _ in })
            .gameSurface(active: surface.active)
            .gameDialogHost()
    }
}

/// Main-actor isolated like `Frames`: the geometry action inherits this
/// isolation, and SwiftUI delivers it on the main thread during layout.
@MainActor
private func probe(_ name: String, _ frames: Frames) -> some View {
    Color.clear.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.named[name] = $0 }
}

/// The parts as the two stacks placed them before the arrangement.
private struct StackedProbe: View {
    let layout: StationLayout
    let frames: Frames

    var body: some View {
        GeometryReader { _ in
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    probe("berth", frames).frame(height: layout.berthHeight).frame(width: layout.berthWidth)
                    if layout.sideBySide { desk }
                }
                .frame(height: layout.berthHeight)
                instruments
                if !layout.sideBySide {
                    if layout.counter { probe("desk", frames).frame(height: layout.workHeight) } else { desk }
                }
                if !layout.counter { keys }
            }
        }
    }

    private var desk: some View { probe("desk", frames).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
    private var instruments: some View {
        probe("instruments", frames).frame(maxWidth: .infinity, minHeight: layout.instrumentHeight, maxHeight: layout.instrumentHeight)
    }
    private var keys: some View {
        probe("keys", frames).frame(maxWidth: .infinity, minHeight: layout.keyHeight, maxHeight: layout.keyHeight)
    }
}

/// The same parts in the arrangement StationView uses.
private struct ArrangedProbe: View {
    let layout: StationLayout
    let frames: Frames

    var body: some View {
        GeometryReader { _ in
            StationArrangement(layout: layout) {
                probe("berth", frames).frame(height: layout.berthHeight).frame(width: layout.berthWidth)
                    .stationPart(.berth, layout: layout)
                probe("instruments", frames)
                    .frame(maxWidth: .infinity, minHeight: layout.instrumentHeight, maxHeight: layout.instrumentHeight)
                    .stationPart(.instruments, layout: layout)
                Group {
                    if layout.counter { probe("desk", frames).frame(height: layout.workHeight) }
                    else { probe("desk", frames).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
                }
                .stationPart(.desk, layout: layout)
                if !layout.counter {
                    probe("keys", frames).frame(maxWidth: .infinity, minHeight: layout.keyHeight, maxHeight: layout.keyHeight)
                        .stationPart(.keys, layout: layout)
                }
            }
        }
    }
}
