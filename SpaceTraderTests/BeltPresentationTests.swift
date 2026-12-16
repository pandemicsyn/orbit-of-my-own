import CoreGraphics
import GameContent
import GameCore
import OrbitalMechanics
import SpriteKit
import Testing
@testable import SpaceTrader

@MainActor
struct BeltPresentationTests {
    private func makeStore() -> GameStore {
        GameStore(scenario: GameContent.coreLoop, repository: nil, clock: SystemUnixWallClock(), uptime: { 12 })
    }

    @Test func localRunChangesPaceAtSigningAndReturnsOnceAtTheBerth() throws {
        let store = makeStore()
        store.startClock()
        defer { store.stopClock() }
        let quote = store.transferPlanner.beltForecast(from: store.state, catalog: store.catalog)
        let run = try #require(quote.shift)
        #expect(store.mapClock.rate == 1)
        try #require(store.send(.startBeltShift(run)).wasAccepted)
        #expect(store.canCompress && store.mapClock.rate == 86_400)
        try #require(store.send(.advanceTime(to: run.handoff)).wasAccepted)
        #expect(run.phase(at: store.state.currentTime) == .loading)
        try #require(store.send(.setPaused(true)).wasAccepted)
        #expect(store.tick(realSeconds: 30) == nil && store.mapClock.rate == 0)
        try #require(store.send(.setPaused(false)).wasAccepted)
        store.setClockSpeed(.x100)
        #expect(store.mapClock.rate == 8_640_000)
        #expect(store.tick()?.wasAccepted == true)
        let receipt = try #require(store.state.beltReceipts.first)
        #expect(store.lastEvents == [.shiftReturned(receipt)])
        #expect(store.state.player.currentStation == run.hub && store.state.currentTime == run.arrival)
        #expect(store.state.beltFlight == nil && !store.canCompress)
        #expect(store.clockSpeed == .x1 && store.mapClock.rate == 1)
        #expect(store.tick()?.wasAccepted == true)
        #expect(store.state.currentTime.elapsedSeconds == run.arrival.elapsedSeconds + 1)
        #expect(store.lastEvents.isEmpty && store.state.beltReceipts.count == 1)
    }

    @Test func oneFieldCanBeScrubbedAndToggledWithoutHidingThePlanets() throws {
        let store = makeStore()
        let scene = SystemMapScene(size: CGSize(width: 880, height: 690))
        let hub = try #require(store.catalog.belt?.hub)
        let mars = StationID(rawValue: "station.mars-arcadia-exchange")
        func draw(_ day: Int64, _ trojans: Bool = true) throws -> BeltLayer {
            scene.configure(catalog: store.catalog, elapsedSeconds: day * 86_400, origin: hub,
                            destination: mars, showTrojans: trojans)
            return try #require(scene.childNode(withName: BeltLayer.layerName) as? BeltLayer)
        }
        let field = try draw(12)
        let all = try #require(field.children as? [SKSpriteNode])
        #expect(all.count == 504)
        let epoch = all.map(\.position)
        let visible = all.map(\.isHidden)
        #expect(visible.filter { !$0 }.count > 400)
        #expect(all.suffix(84).contains { !$0.isHidden })
        let body = try #require(store.catalog.stations[mars]?.body)
        let planet = try #require(scene.childNode(withName: SystemMapScene.bodyNodeName(body)))
        #expect(scene.station(at: planet.position) == mars)
        scene.point(at: planet.position)
        #expect(scene.pointedPort == nil)
        let other = try #require(store.catalog.stations.values.first { $0.id != hub && $0.id != mars })
        let target = try #require(scene.childNode(withName: SystemMapScene.bodyNodeName(other.body)))
        scene.point(at: target.position)
        #expect(scene.pointedPort == scene.station(at: target.position) && scene.pointedPort != nil)
        scene.point(at: nil)
        #expect(scene.pointedPort == nil)
        for id in store.catalog.bodies.keys {
            let label = try #require(scene.childNode(withName: SystemMapScene.bodyLabelNodeName(id)))
            if !label.isHidden {
                let box = label.calculateAccumulatedFrame()
                #expect(!all.contains { !$0.isHidden && box.contains($0.position) })
            }
        }
        #expect(try draw(12, false) === field)
        #expect(all.suffix(84).allSatisfy { $0.isHidden })
        #expect(all.prefix(420).map(\.position) == Array(epoch.prefix(420)))
        #expect(try draw(35) === field)
        #expect(all.map(\.position) != epoch)
        #expect(try draw(12) === field)
        #expect(all.map(\.position) == epoch)
        #expect(all.map(\.isHidden) == visible)
    }

    @Test func nativeArtHasTheRightResolutionAndTheClaimHasAClearSilhouette() throws {
        let region = try #require(makeStore().catalog.belt)
        #expect(SKTexture(imageNamed: region.background).size() == CGSize(width: 1536, height: 864))
        #expect(SKTexture(imageNamed: region.portrait).size() == CGSize(width: 256, height: 256))
        let marker = SKTexture(imageNamed: region.marker)
        #expect(marker.size() == CGSize(width: 64, height: 64))
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                             bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
        context.clear(CGRect(x: 0, y: 0, width: 64, height: 64))
        context.draw(marker.cgImage(), in: CGRect(x: 0, y: 0, width: 64, height: 64))
        let alpha = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(alpha[32 * 64 + 32] > 200)
        for index in [0, 63, 4032, 4095] { #expect(alpha[index] < 5) }
    }

    #if os(macOS)
    @Test func companionKnowsWhichHalfOfTheShiftIsUnderway() throws {
        let store = makeStore()
        let run = try #require(store.transferPlanner.beltForecast(from: store.state, catalog: store.catalog).shift)
        try #require(store.send(.startBeltShift(run)).wasAccepted)
        for sample in [run.departure, run.handoff, run.loaded] {
            try #require(store.send(.advanceTime(to: sample)).wasAccepted)
            let readout = MenuBarReadout(state: store.state, catalog: store.catalog)
            #expect(readout.inSpace && readout.heading.contains(run.phase(at: sample).rawValue))
            #expect(readout.location.contains(run.name))
            #expect(readout.countdown?.end == run.arrival && readout.countdown?.start == run.departure)
        }
        try #require(store.send(.advanceTime(to: run.arrival)).wasAccepted)
        let dock = MenuBarReadout(state: store.state, catalog: store.catalog)
        #expect(!dock.inSpace && dock.port?.id == run.hub && dock.countdown == nil)
    }
    #endif
}
