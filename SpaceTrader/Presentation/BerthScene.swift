import Foundation
import GameContent
import GameCore
import SpriteKit

/// Sprites are laid out in the source artist's pixel coordinates, top left
/// downwards. Convert at the node boundary and leave textures right side up.
@MainActor
extension SKNode {
    func place(_ x: CGFloat, _ y: CGFloat) { position = CGPoint(x: x, y: -y) }
    func place(_ point: CGPoint) { place(point.x, point.y) }

    @discardableResult
    func attach<T: SKNode>(_ node: T, depth: CGFloat, name: String? = nil) -> T {
        node.zPosition = depth
        node.name = name
        addChild(node)
        return node
    }
}

extension CGFloat {
    var unit: CGFloat { Swift.min(1, Swift.max(0, self)) }
    /// Zero velocity at both ends, including a change of hoist direction.
    func ramp(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        let t = ((self - start) / (end - start)).unit
        return t * t * (3 - 2 * t)
    }
}

extension CGPoint {
    func moving(to other: CGPoint, by t: CGFloat) -> CGPoint {
        CGPoint(x: x + (other.x - x) * t, y: y + (other.y - y) * t)
    }
}

@MainActor
final class BerthArt {
    private var sheets = [AssetID: SKTexture]()
    private var loads = [CommodityID: SKTexture]()

    /// One small falloff texture supplies contact shadows, light spill and
    /// translucent vapor. Its pixels never have to be regenerated per frame.
    private static let softDisc: SKTexture = {
        let side = 96
        var data = Data(capacity: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let dx = (Double(x) - 47.5) / 48
                let dy = (Double(y) - 47.5) / 48
                let k = max(0, 1 - dx * dx - dy * dy)
                let v = UInt8(k * k * k * 255)
                data.append(contentsOf: [v, v, v, v])
            }
        }
        return SKTexture(data: data, size: CGSize(width: side, height: side))
    }()

    func texture(_ asset: AssetID, _ rect: CGRect? = nil) -> SKTexture {
        let sheet: SKTexture
        if let stored = sheets[asset] {
            sheet = stored
        } else {
            sheet = SKTexture(imageNamed: asset.rawValue)
            sheet.filteringMode = .linear
            sheets[asset] = sheet
        }
        guard let rect else { return sheet }
        return region(rect, in: sheet)
    }

    func region(_ rect: CGRect, in sheet: SKTexture) -> SKTexture {
        let size = sheet.size()
        return SKTexture(rect: CGRect(x: rect.minX / size.width, y: 1 - rect.maxY / size.height,
                                      width: rect.width / size.width, height: rect.height / size.height),
                         in: sheet)
    }

    /// Side-on transport cases share a footprint with the spreader. An
    /// unitemized manifest still travels in a closed standard freight pod.
    func load(_ item: CommodityID?) -> SKTexture {
        guard let item else {
            return texture(AssetManifest.ceresHoist, CGRect(x: 23, y: 921, width: 1208, height: 307))
        }
        if let cached = loads[item] { return cached }
        let corner: (CGFloat, CGFloat)
        switch item.rawValue {
        case CommodityID.bearings.rawValue: return texture(AssetManifest.bearingCases)
        case "commodity.water": corner = (37, 73)
        case "commodity.fuel": corner = (779, 73)
        case "commodity.food": corner = (37, 379)
        case "commodity.mail": corner = (779, 379)
        case "commodity.ore": corner = (37, 688)
        case "commodity.machinery": corner = (779, 688)
        default: return texture(AssetManifest.charterCases)
        }
        let tile = texture(AssetManifest.dockLoads,
                           CGRect(x: corner.0, y: corner.1, width: 720, height: 274))
        loads[item] = tile
        return tile
    }

    func sprite(_ asset: AssetID, _ rect: CGRect? = nil, width: CGFloat,
                parent: SKNode, depth: CGFloat, name: String? = nil) -> SKSpriteNode {
        let node = SKSpriteNode(texture: texture(asset, rect))
        node.size = CGSize(width: width, height: width * node.size.height / max(1, node.size.width))
        return parent.attach(node, depth: depth, name: name)
    }

    func light(_ color: SKColor, _ w: CGFloat, _ h: CGFloat, parent: SKNode,
               depth: CGFloat, shadow: Bool = false) -> SKSpriteNode {
        let node = SKSpriteNode(texture: Self.softDisc, color: color, size: CGSize(width: w, height: h))
        node.colorBlendFactor = 1
        node.blendMode = shadow ? .alpha : .add
        return parent.attach(node, depth: depth)
    }

    static let warm = SKColor(red: 1, green: 0.48, blue: 0.12, alpha: 1)
    static let cold = SKColor(red: 0.28, green: 0.79, blue: 1, alpha: 1)
}

/// A lift is a visual receipt, never a second writer to the economy. The
/// endpoints are frozen for the duration of each move, even on fast resale.
struct CargoLift: Equatable {
    let handling: BerthScene.Handling
    let from, to: CGFloat
    let bins: [Int]
    var bulk: Bool { !bins.isEmpty }
    var duration: CGFloat { bulk ? 4.6 + CGFloat(bins.count) * 1.75 : 6.4 }

    init(_ handling: BerthScene.Handling, from: CGFloat, to: CGFloat) {
        self.handling = handling
        self.from = from
        self.to = to
        // Load from the bow towards the stern. Selling reverses that order.
        let order = to > from ? [2, 1, 0] : [0, 1, 2]
        bins = order.filter { Self.level($0, from) != Self.level($0, to) }
    }

    static func level(_ bin: Int, _ total: CGFloat) -> CGFloat {
        (3 * total - CGFloat(2 - bin)).unit
    }

    func parcelTime(_ age: CGFloat) -> CGFloat {
        if case .unload = handling { return duration - age }
        return age
    }

    /// The hatch opens before the spreader descends. On a sale the same
    /// sequence runs backwards, starting with the hold already occupied.
    func hatchOpening(at age: CGFloat) -> CGFloat {
        guard !bulk else { return 0 }
        let t = parcelTime(age)
        return t.ramp(2.2, 3.1) - t.ramp(4.55, 5.35)
    }

    func fill(at time: CGFloat) -> CGFloat {
        guard bulk else { return to }
        var change: CGFloat = 0
        for (i, bin) in bins.enumerated() {
            let start = 2.3 + CGFloat(i) * 1.75
            let portion = Self.level(bin, to) - Self.level(bin, from)
            change += portion * time.ramp(start, start + 1.08)
        }
        return (from + change / 3).unit
    }
}

@MainActor
final class BerthScene: SKScene {
    enum Handling: Equatable {
        case load(CommodityID)
        case unload(CommodityID?)
        case service
        case refit
    }

    var sound: DockSound?
    private let set = SKNode()
    private let scenery: PortScenery
    private let rig: DockMachinery
    private var hull: DockedShip
    private(set) var berth: BerthState
    private(set) var framing: BerthFraming
    private(set) var lift: CargoLift?
    private(set) var elapsed: CGFloat = 0
    private(set) var displayedFill: CGFloat
    private var cueID: UUID?
    private var waiting: BerthScene.Handling?
    private var liftStart: CGFloat = 0
    private var serviceStart: CGFloat = -10
    private var fitting = false
    private var lastFrame: TimeInterval?
    private var reduced = false

    init(size: CGSize, berth: BerthState) {
        self.berth = berth
        displayedFill = berth.fill
        let art = BerthArt()
        scenery = PortScenery(berth.interior, art: art)
        rig = DockMachinery(art: art)
        hull = DockedShip(berth: berth, art: art)
        framing = BerthFraming(size: size, berth: berth, aspect: hull.aspect)
        super.init(size: size)
        scaleMode = .resizeFill
        backgroundColor = .black
        addChild(set)
        set.attach(scenery.background, depth: 0)
        set.attach(hull.node, depth: 20)
        set.attach(rig.node, depth: 40)
        set.attach(scenery.foreground, depth: 60)
        if berth.departure != nil { scenery.depart(at: 0) }
        reframe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("The dock scene is built in code") }

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        if set.parent != nil { reframe() }
    }

    private func reframe() {
        guard size.width > 0, size.height > 0 else { return }
        framing = BerthFraming(size: size, berth: berth, aspect: hull.aspect)
        let k = size.height / BerthFraming.height
        set.setScale(k)
        set.position = CGPoint(x: size.width / 2 - k * BerthFraming.center, y: size.height)
        hull.layout(framing)
        scenery.layout(framing)
        rig.layout(framing)
        draw()
    }

    func configure(_ next: BerthState, signal: GameFeedback?, reduced: Bool, initial: Bool = false) {
        let changedShip = next.finish != berth.finish || next.ship != berth.ship
        let command = !initial && signal?.id != cueID ? signal?.handling : nil
        if let id = signal?.id { cueID = id }
        guard next != berth || self.reduced != reduced || command != nil else { return }
        self.reduced = reduced
        if next.departure != nil && next.departure != berth.departure && !reduced {
            scenery.depart(at: elapsed)
        }
        berth = next
        if changedShip || reduced || next.strike {
            // Spot trades still settle during a strike. The crew locks the
            // overhead crane, but the independent fuel pump remains open.
            lift = nil
            waiting = nil
            if changedShip || reduced { serviceStart = -10 }
            displayedFill = next.fill
            if changedShip {
                hull.node.removeFromParent()
                hull = DockedShip(berth: next, art: BerthArt())
                set.attach(hull.node, depth: 20)
                reframe()
            }
        }
        if !reduced, !changedShip, let command {
            switch command {
            case .service, .refit:
                fitting = command == .refit
                serviceStart = elapsed
            case .load, .unload:
                if !next.strike {
                    waiting = command
                    if lift == nil { startNextLift() }
                }
            }
        } else if lift == nil {
            displayedFill = next.fill
        }
        draw()
    }

    private func startNextLift() {
        guard let task = waiting else { return }
        lift = CargoLift(task, from: displayedFill, to: berth.fill)
        waiting = nil
        liftStart = elapsed
    }

    override func update(_ currentTime: TimeInterval) {
        defer { lastFrame = currentTime }
        guard !reduced else { return }
        let previous = elapsed
        if let lastFrame { elapsed += max(0, min(0.1, currentTime - lastFrame)) }
        if let sound {
            if let lift { sound.lift(lift, from: previous - liftStart, to: elapsed - liftStart) }
            sound.service(fitting: fitting, from: previous - serviceStart, to: elapsed - serviceStart)
        }
        if let active = lift, elapsed - liftStart >= active.duration {
            displayedFill = active.to
            lift = nil
            startNextLift()
            if lift == nil { displayedFill = berth.fill }
        }
        draw()
    }

    private func draw() {
        let t = elapsed - liftStart
        if let lift { displayedFill = lift.fill(at: t) }
        let service = elapsed - serviceStart
        scenery.draw(berth, time: elapsed, reduced: reduced, sound: sound)
        let light = rig.draw(framing, berth: berth, time: elapsed, lift: lift, age: t,
                             service: service, fitting: fitting)
        hull.draw(fill: displayedFill, time: elapsed, workLight: light, alarm: berth.flare,
                  opening: lift?.hatchOpening(at: t) ?? 0)
    }
}
