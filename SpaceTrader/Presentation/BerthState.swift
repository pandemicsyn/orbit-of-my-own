import Foundation
import GameContent
import GameCore
import SpriteKit
import SwiftUI

extension GameState {
    func weather(at port: StationID) -> [WorldEvent] {
        liveEvents.filter { event in
            event.phase(at: currentTime) == .active && event.impacts.contains { impact in
                impact.station == port && event.begins(impact) <= currentTime
            }
        }
    }
}

extension ShipHullDefinition {
    /// The catalog illustration of the Massif is full. Use its empty hull
    /// in the dealer and hangar lists, even at thumbnail size.
    func thumbnail(ship: ShipState? = nil) -> String {
        if design.rig == .oreBins, (ship?.cargo[BerthState.ore] ?? 0) > 0 { return asset }
        return design.landed ?? asset
    }
}

extension Dock {
    /// The upper gallery shares the passenger desk's timetable and flight
    /// feasibility. Several simultaneous departures share one distant flyby.
    var linerDeparture: GameTime? {
        let seconds = CoreLoopCommandHandler.gameDaySeconds
        let day = state.currentTime.elapsedSeconds / seconds
        guard day > 0 else { return nil }
        let departure = GameTime(elapsedSeconds: day * seconds)
        for line in catalog.starliners where line.otherEnd(from: port) != nil && line.intervalDays > 0 {
            if day.isMultiple(of: Int64(line.intervalDays)),
               store.transferPlanner.sailing(on: line, from: port, at: departure, catalog: catalog) != nil {
                return departure
            }
        }
        return nil
    }
}

/// Each warehouse bank represents six equal slices of a local market's
/// physical storage. A single crate is still visible for a partial slice.
struct DockStock: Equatable {
    let commodity: CommodityID
    let count: Int
}

extension PortInterior {
    var stores: (left: CommodityID, right: CommodityID) {
        let ids: (String, String) = switch self {
        case .ceres: ("ore", "water")
        case .arcadia: ("fuel", "machinery")
        case .gateway: ("food", "mail")
        case .aerostat: ("food", "water")
        case .helios: ("ore", "machinery")
        case .freeport: ("water", "fuel")
        case .quiet: ("ore", "bearings")
        case .stillwater: ("methane", "helium")
        case .farSound: ("film", "helium")
        }
        return (.init(rawValue: "commodity." + ids.0), .init(rawValue: "commodity." + ids.1))
    }

    /// The first row of pallet skids sits on the painted floor.
    var storeFloor: CGFloat {
        switch self {
        case .ceres: 561
        case .arcadia: 583
        case .gateway: 548
        case .aerostat: 550
        case .helios: 558
        case .freeport: 576
        case .quiet: 562
        case .stillwater: 609
        case .farSound: 582
        }
    }
}

/// Only data that can change a drawing crosses into the renderer. In particular
/// a forecast, inspecting a trade and opening a ticket are not animation cues.
struct BerthState: Equatable {
    static let ore = CommodityID(rawValue: "commodity.ore")
    let interior: PortInterior
    let asset: String
    let finish: ShipFinish
    let ship: ShipID?
    let fill: CGFloat
    let slingCargo: CommodityID?
    let leftStock, rightStock: DockStock
    let events: Set<WorldEventKind>
    let flare: CGFloat
    let yardProgress: CGFloat
    struct Refinery: Equatable {
        let completed: Int
        let throughput: CGFloat
    }
    let refinery: Refinery?
    let spindleRunning: Bool
    let collectionRate: CGFloat
    var departure: GameTime?

    var isMassif: Bool { finish.design.rig == .oreBins }
    var hasRoofHatch: Bool { finish.design.rig == .packetHatch }
    var strike: Bool { events.contains(.strike) }
    var lineStopped: Bool {
        strike || collectionRate == 0 || (interior == .quiet && !spindleRunning) || (interior == .ceres && events.contains(.conveyor)) ||
            (interior == .aerostat && events.contains(.lift))
    }

    init?(station: StationDefinition, asset: String, ship: ShipState?, state: GameState, departure: GameTime? = nil,
          design: ShipDesign? = nil, catalog: GameCatalog = GameContent.newCareer.catalog, paint: ShipLivery? = nil) {
        guard let interior = station.interior else { return nil }
        self.interior = interior
        spindleRunning = interior == .quiet && (state.production(at: station.id, catalog: catalog)?.outputMilli ?? 0) > 0
        if interior == .stillwater || interior == .farSound {
            let product: CommodityID = interior == .stillwater ? .methane : .helium
            let factories = try? state.factories(at: station.id, catalog: catalog)
            if let plant = factories?.first(where: { $0.recipe.output.item == product }) {
                collectionRate = CGFloat(plant.batchesMilli) / CGFloat(plant.recipe.batchesMilliPerDay)
            } else {
                collectionRate = 0
            }
        } else {
            collectionRate = 1
        }
        if interior == .ceres, let project = catalog.projects[station.id],
           let work = state.markets[station.id]?.project, work.projectID == project.id {
            let rate = state.production(for: project, catalog: catalog)?.inputMilli ?? 0
            refinery = Refinery(completed: work.deliveries.count,
                                throughput: CGFloat(rate) / CGFloat(project.production.inputMilliPerDay))
        } else {
            refinery = nil
        }
        self.departure = departure
        self.asset = asset
        self.ship = ship?.id
        let design = design ?? catalog.hulls.values.first { $0.asset == asset }?.design ?? ShipDesign()
        finish = ShipFinish(asset: design.landed ?? asset, design: design, ship: ship, paint: paint)
        slingCargo = design.rig == .liftFrame ? ship?.configuration.bay?.commodity : nil
        if let ship, design.rig == .oreBins {
            fill = min(1, CGFloat(ship.cargo[Self.ore, default: 0]) / CGFloat(max(1, ship.cargoCapacity)))
        } else if let ship, design.rig == .liftFrame, let bay = ship.configuration.bay,
                  let units = catalog.commodities[bay.commodity]?.cargoUnitsPerItem {
            let occupied = CGFloat(ship.cargo[bay.commodity, default: 0]) * CGFloat(units)
            fill = min(1, occupied / CGFloat(max(1, bay.capacity)))
        } else {
            fill = 0
        }
        func stock(_ id: CommodityID) -> DockStock {
            let available = state.markets[station.id]?.listings[id]?.stock ?? 0
            let limit = station.marketRules[id]?.storageCapacity ?? 1
            let fraction = (CGFloat(available) / CGFloat(max(limit, 1))).unit
            return DockStock(commodity: id, count: Int(ceil(6 * fraction)))
        }
        let stores = interior.stores
        leftStock = stock(stores.left)
        rightStock = stock(stores.right)
        let reports = state.weather(at: station.id)
        // Imported stories borrow a calendar slot. They don't inherit the
        // coolant shutdown or race lighting specific to a built-in report.
        events = Set(reports.filter { $0.source?.isBundled != false }.map(\.kind))
        let draw = reports.first { $0.kind == .storm }?.impacts.first { $0.station == station.id }?.demand ?? 0
        // A single scale across the system. An extreme flare calls for
        // about 700 milliunits/day at Mercury, 174 at Ceres and 99 at Callisto.
        flare = sqrt((CGFloat(draw) / 700).unit)
        if let yard = reports.first(where: { $0.kind == .yard }) {
            let start = yard.startsAt.elapsedSeconds
            let span = max(1, yard.recoversAt.elapsedSeconds - start)
            yardProgress = (CGFloat(state.currentTime.elapsedSeconds - start) / CGFloat(span)).unit
        } else {
            yardProgress = 0
        }
    }
}

/// Distances in the common 1,942 × 809 coordinate system.
/// The centre of the hatch, feet, lamps and fuel socket belong to the hull.
/// A reframe moves all of them together, even partway through a lift.
struct BerthFraming: Equatable {
    static let width: CGFloat = 1_942
    static let height: CGFloat = 809
    static let center = width / 2

    let span: CGFloat
    let shipWidth: CGFloat
    let shipHeight: CGFloat
    let origin: CGPoint
    let hatch: CGPoint
    let hatchWidth: CGFloat
    let socket: CGPoint
    let pier: CGPoint
    let pump: CGPoint
    let module: CGFloat
    var extraWall: CGFloat { max(0, (span - Self.width) / 2) }

    init(size: CGSize, berth: BerthState, aspect: CGFloat) {
        let width = max(1, size.width) / max(1, size.height) * Self.height
        span = width
        let mid = Self.center
        let profile = berth.finish.design.berth
        let w = min(profile.width, width * 0.69)
        let h = min(w / max(1, aspect), 550)
        shipWidth = w
        shipHeight = h
        let left = mid - w / 2
        let top = profile.bottom - h
        origin = CGPoint(x: left, y: top)
        hatchWidth = w * (berth.hasRoofHatch ? 86.0 / 1858 : 0.118)
        hatch = CGPoint(x: left + w * profile.hatchX, y: top + h * profile.hatchY)
        socket = CGPoint(x: left + w * profile.socketX, y: top + h * profile.socketY)
        module = min(1, width / 1_580)
        // A low receiving table sits in front of the first warehouse
        // column. Keep both the table and the carriage inside the view.
        let storeFront = min(822, 706 * max(0.88, width / Self.width))
        pier = CGPoint(x: mid + min(storeFront, width * 0.403), y: berth.interior.storeFloor + module * 41)
        pump = CGPoint(x: mid + min(514, width * 0.362), y: 685)
    }

    /// The ore masks and crane stops are surveyed on the empty landing
    /// drawing. Use the same registration as unloaded() in Fleet/game.mjs.
    static func binPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: 0.9975 * x + 19.5, y: 1.001 * y - 0.0025 * x - 15)
    }

    func bin(_ number: Int) -> CGPoint {
        let pos = [Self.binPoint(571, 216), Self.binPoint(965, 262), Self.binPoint(1360, 312)][number]
        return CGPoint(x: origin.x + shipWidth * pos.x / 2010, y: origin.y + shipHeight * pos.y / 791)
    }
}

struct LiveBerth: View {
    let berth: BerthState
    let signal: GameFeedback?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @Environment(\.dockSound) private var dockSound
    @Environment(\.berthObscured) private var obscured

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width > 0, proxy.size.height > 0 {
                BerthSurface(berth: berth, size: proxy.size, signal: signal, reduced: reduced,
                            paused: phase != .active || obscured, sound: dockSound)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    @Entry var berthObscured = false
}

/// On a Mac an active app can have several open windows. A covered or
/// minimized scene need not render another frame until it is visible again.
@MainActor
final class SceneDisplay: SKView {
    var suspended = false {
        didSet { if oldValue != suspended { updatePlayback() } }
    }

    #if os(macOS)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        let notice = NSWindow.didChangeOcclusionStateNotification
        center.removeObserver(self, name: notice, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(visibilityChanged(_:)), name: notice, object: window)
        }
        updatePlayback()
    }

    @objc private func visibilityChanged(_ notice: Notification) {
        updatePlayback()
    }
    #endif

    private func updatePlayback() {
        #if os(macOS)
        let hidden = window?.occlusionState.contains(.visible) != true
        #else
        let hidden = false
        #endif
        let pause = suspended || hidden
        if isPaused != pause { isPaused = pause }
    }
}

/// The SKView owns its scene. Modifying a price or resizing the window must
/// not re-create the physical set or restart the local animation clock.
@MainActor
private struct BerthSurface {
    let berth: BerthState
    let size: CGSize
    let signal: GameFeedback?
    let reduced: Bool
    let paused: Bool
    let sound: DockSound?

    func make() -> SceneDisplay {
        let view = SceneDisplay(frame: CGRect(origin: .zero, size: size))
        let scene = BerthScene(size: size, berth: berth)
        view.presentScene(scene)
        refresh(view, initial: true)
        return view
    }

    func refresh(_ view: SceneDisplay, initial: Bool = false) {
        guard let scene = view.scene as? BerthScene else { return }
        // SKScene.resizeFill owns the drawable size, including live resize.
        scene.sound = paused || reduced ? nil : sound
        scene.configure(berth, signal: signal, reduced: reduced, initial: initial)
        // A static reduced-motion view still needs to present new stock and
        // lighting when a transaction settles or the port changes shift.
        let rate = reduced ? 1 : 24
        if view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }
        view.suspended = paused
    }
}

#if os(iOS)
extension BerthSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> SceneDisplay { make() }
    func updateUIView(_ view: SceneDisplay, context: Context) { refresh(view) }
}
#else
extension BerthSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> SceneDisplay { make() }
    func updateNSView(_ view: SceneDisplay, context: Context) { refresh(view) }
}
#endif
