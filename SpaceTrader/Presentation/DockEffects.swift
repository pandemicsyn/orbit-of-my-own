import GameContent
import GameCore
import SpriteKit

/// Rail and production lines coast separately. Keep the stopping point
/// through a resize or a change in operating conditions.
struct DockShift {
    var railTime: CGFloat = 0
    var lineTime: CGFloat = 0
    var railSpeed: CGFloat = 1
    var lineSpeed: CGFloat = 1
    var shutter: CGFloat = 0
    var banner: CGFloat = 0
    var sound: DockSound?
    private(set) var stepTime: CGFloat = 0
    private(set) var lineMoving = true
    var railStep: CGFloat { stepTime * railSpeed }
    var lineStep: CGFloat { stepTime * lineSpeed }
    private var last: CGFloat?

    mutating func advance(to now: CGFloat, state: BerthState, snap: Bool) {
        let dt = max(0, now - (last ?? now))
        let step = snap || last == nil ? 3 : dt
        last = now
        stepTime = snap ? 0 : dt
        lineMoving = !state.lineStopped
        func approach(_ value: CGFloat, _ target: CGFloat, _ duration: CGFloat) -> CGFloat {
            let distance = step / duration
            return value + min(distance, max(-distance, target - value))
        }
        let iceRush = state.events.contains(.ice)
        let busy = iceRush || state.events.contains(.foundry) || state.events.contains(.printer)
        railSpeed = approach(railSpeed, state.strike ? 0 : iceRush ? 1.45 : 1, 1.6)
        lineSpeed = approach(lineSpeed, state.lineStopped ? 0 : state.collectionRate * (busy ? 1.38 : 1), 1.2)
        railTime += dt * railSpeed
        lineTime += dt * lineSpeed
        shutter = approach(shutter, state.flare, 1.9)
        banner = approach(banner, state.strike ? 1 : 0, 1.5)
    }
}

extension CGFloat {
    /// Periodic travel in the unit interval, including negative offsets.
    func cycle(_ period: CGFloat) -> CGFloat {
        let turns = self / period
        return turns - floor(turns)
    }
}

@MainActor
extension SKNode {
    /// Polygon points use the painting's downward-positive coordinates.
    /// Multiple disjoint panes leave the original window mullions intact.
    func opening(_ panes: [[(CGFloat, CGFloat)]], depth: CGFloat, name: String) -> SKCropNode {
        let path = CGMutablePath()
        for pane in panes {
            path.addLines(between: pane.map { CGPoint(x: $0.0, y: -$0.1) })
            path.closeSubpath()
        }
        let mask = SKShapeNode(path: path)
        mask.lineWidth = 0
        mask.fillColor = .white
        let aperture = attach(SKCropNode(), depth: depth, name: name)
        aperture.maskNode = mask
        return aperture
    }

    func opening(_ frame: CGRect, depth: CGFloat, name: String) -> SKCropNode {
        let mask = SKSpriteNode(color: .white, size: frame.size)
        mask.place(frame.midX, frame.midY)
        let aperture = attach(SKCropNode(), depth: depth, name: name)
        aperture.maskNode = mask
        return aperture
    }
}

/// A carriage moves on the bridge painted into a particular station. Portal
/// masks hide both ends. There is no vehicle path across the player's deck.
@MainActor
final class RailService {
    private let train, headlight: SKSpriteNode
    private let start, distance, elevation, duration, interval, offset: CGFloat

    init(art: BerthArt, city: SKNode, interior: PortInterior, crop: CGRect, width: CGFloat,
         track: ClosedRange<CGFloat>, elevation: CGFloat, travel: CGFloat, interval: CGFloat,
         offset: CGFloat, tint: SKColor, haze: CGFloat, beam: SKColor = BerthArt.warm) {
        let height = width * crop.height / crop.width
        let portal = CGRect(x: track.lowerBound, y: elevation - height - 28,
                            width: track.upperBound - track.lowerBound, height: height + 42)
        let bridge = city.opening(portal, depth: 3, name: "bridge")
        train = art.sprite(interior.traffic, crop, width: width, parent: bridge, depth: 0, name: "tram")
        train.color = tint
        train.colorBlendFactor = haze
        headlight = art.light(beam, width * 0.31, height, parent: train, depth: 1)
        headlight.place(width * 0.47, height * 0.13)
        start = track.lowerBound - width * 0.67
        distance = portal.width + width * 1.34
        self.elevation = elevation - height / 2
        duration = travel
        self.interval = interval
        self.offset = offset
    }

    func draw(_ shift: DockShift) {
        let phase = (shift.railTime + offset).cycle(interval)
        shift.train(phase: phase, period: interval, travel: duration)
        let p = phase * interval / duration
        train.isHidden = p > 1
        train.place(start + distance * p, elevation)
        headlight.alpha = min(1, 0.74 * shift.railSpeed)
    }
}

/// A cable and its hanging load share a pivot. A small angular deflection
/// rotates the entire suspension so the cable always reaches the lift eye.
@MainActor
final class SuspendedLoad {
    private let pivot = SKNode()
    private let cable, rim: SKSpriteNode
    let load: SKSpriteNode
    let beacon: SKSpriteNode

    init(parent: SKNode, art: BerthArt, interior: PortInterior, crop: CGRect, width: CGFloat,
         eye: CGPoint, anchor: CGPoint, name: String) {
        parent.attach(pivot, depth: 2)
        pivot.place(anchor)
        cable = pivot.attach(SKSpriteNode(color: SKColor(white: 0.105, alpha: 1),
                                          size: CGSize(width: width * 0.027, height: 1)), depth: 0)
        cable.anchorPoint.y = 1
        rim = cable.attach(SKSpriteNode(color: BerthArt.warm, size: CGSize(width: 1, height: 1)), depth: 1)
        rim.anchorPoint.y = 1
        rim.alpha = 0.7
        load = art.sprite(interior.traffic, crop, width: width, parent: pivot, depth: 1, name: name)
        load.anchorPoint = CGPoint(x: eye.x, y: 1 - eye.y)
        beacon = art.light(BerthArt.warm, width * 0.68, width * 0.6, parent: load, depth: 1)
    }

    var isHidden: Bool {
        get { pivot.isHidden }
        set { pivot.isHidden = newValue }
    }

    func move(length: CGFloat, angle: CGFloat) {
        pivot.zRotation = angle
        cable.size.height = max(1, length)
        rim.size.height = cable.size.height
        load.place(0, length)
        load.zRotation = -angle * 0.65
    }
}

/// A bounded set of additive sprites. Velocities and gravity are relative
/// to the moving source, and all particles are reused across firings.
@MainActor
final class HotWork {
    private let source = SKNode()
    private let glow, spill: SKSpriteNode
    private var sparks = [SKSpriteNode]()

    init(art: BerthArt, parent: SKNode, color: SKColor, scale: CGFloat = 1) {
        parent.attach(source, depth: 2)
        source.setScale(scale)
        glow = art.light(color, 122, 98, parent: source, depth: 0)
        spill = art.light(color, 358, 224, parent: source, depth: 0)
        for i in 0..<19 {
            let part = SKSpriteNode(color: i % 3 == 0 ? .white : BerthArt.warm,
                                    size: CGSize(width: 2 + i % 2, height: 3 + i % 5))
            part.blendMode = .add
            sparks.append(source.attach(part, depth: 1))
        }
    }

    func draw(x: CGFloat, y: CGFloat, time: CGFloat, intensity: CGFloat) {
        source.isHidden = intensity <= 0
        guard !source.isHidden else { return }
        source.place(x, y)
        glow.alpha = intensity * (0.83 + 0.17 * cos(time * 15))
        spill.alpha = glow.alpha * 0.34
        for (i, spark) in sparks.enumerated() {
            let p = (time * 1.27 + CGFloat(i) * 0.341).cycle(1)
            let dx = CGFloat(i * 79 % 115 - 57)
            let vy = CGFloat(i * 29 % 70 + 22)
            spark.place(p * dx, p * (135 * p - vy))
            spark.zRotation = atan2(dx, 270 * p - vy)
            spark.alpha = intensity * (1 - p)
        }
    }
}

/// Local vapor follows the axis of a radiator or exhaust stack.
@MainActor
final class Plume {
    private var wisps = [SKSpriteNode]()
    private let root = SKNode()

    init(art: BerthArt, parent: SKNode, x: CGFloat, y: CGFloat, color: SKColor, size: CGFloat = 1) {
        parent.attach(root, depth: 2, name: "plume")
        root.place(x, y)
        root.setScale(size)
        for _ in 0..<14 {
            wisps.append(art.light(color, 105, 134, parent: root, depth: 0))
        }
    }

    func draw(_ time: CGFloat, drift: CGFloat, pressure: CGFloat) {
        root.alpha = pressure
        guard pressure > 0 else { return }
        for (i, wisp) in wisps.enumerated() {
            let p = (time * 0.21 + CGFloat(i) * 0.142).cycle(1)
            wisp.place(p * (drift + 28 * cos(CGFloat(i) * 17 + p * 5)), -p * 201)
            wisp.setScale(0.21 + p * 1.72)
            wisp.alpha = sin(.pi * p) * 0.21
        }
    }
}
