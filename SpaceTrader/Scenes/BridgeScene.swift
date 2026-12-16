import GameCore
import OrbitalMechanics
import SpriteKit
import SwiftUI

/// The bridge owns no game state. It can redraw any instant, including a
/// restored approach, without running through an earlier phase or sound.
@MainActor
final class BridgeScene: SKScene {
    struct Route: Equatable, Sendable {
        let id: JourneyID
        let size: BridgeSize
        let from, to: CelestialBodyID
        let departure, arrival: Int64
        let bearing: Double
        init(_ flight: ActiveJourney, size: BridgeSize, from: CelestialBodyID, to: CelestialBodyID) {
            id = flight.id
            self.size = size
            self.from = from
            self.to = to
            departure = flight.departedAt.elapsedSeconds
            arrival = flight.arrivesAt.elapsedSeconds
            let key = from.rawValue + to.rawValue + String(departure)
            let value = key.utf8.reduce(UInt64(5381)) { ($0 &* 33) &+ UInt64($1) }
            bearing = Double(value % 1001) / 1000
        }
    }

    /// Source rectangles in the original 1254px atlas. Saturn's rings extend
    /// slightly past a regular cell boundary. The strict crops exclude them
    /// from the neighbouring worlds.
    static func frame(for body: CelestialBodyID) -> CGRect? {
        let crop: CGRect
        switch body.rawValue {
        case "body.mercury": crop = CGRect(x: 16, y: 16, width: 400, height: 400)
        case "body.venus": crop = CGRect(x: 423, y: 16, width: 400, height: 400)
        case "body.earth": crop = CGRect(x: 831, y: 16, width: 400, height: 400)
        case "body.mars": crop = CGRect(x: 16, y: 423, width: 400, height: 400)
        case "body.ceres": crop = CGRect(x: 423, y: 423, width: 400, height: 400)
        case "body.vesta": crop = CGRect(x: 831, y: 423, width: 400, height: 400)
        case "body.jupiter": crop = CGRect(x: 16, y: 840, width: 380, height: 380)
        case "body.saturn": crop = CGRect(x: 396, y: 832, width: 448, height: 410)
        case "body.neptune": crop = CGRect(x: 845, y: 844, width: 375, height: 375)
        default: return nil
        }
        let span: CGFloat = 1254
        return CGRect(x: crop.minX / span, y: 1 - crop.maxY / span, width: crop.width / span, height: crop.height / span)
    }

    private let field = SKSpriteNode()
    private let home = SKSpriteNode()
    private let target = SKSpriteNode()
    private let tower = SKSpriteNode()
    private let deck = SKSpriteNode()
    private let light = SKSpriteNode()
    private let sun = SKSpriteNode()
    private let beacon = SKSpriteNode()
    private let lockLamp = SKSpriteNode()
    private let pulse = SKSpriteNode()
    private let atlas = SKTexture(imageNamed: "deck.worlds")

    private(set) var route: Route?
    private(set) var phase: FlightSample.Phase?
    private(set) var drawCount = 0
    private var path: TransferTrajectory?
    private var clock = OrbitalClock(seconds: 0)
    private var lastTime: Double?
    private var reduced = false

    override init(size: CGSize) {
        super.init(size: size)
        scaleMode = .resizeFill
        backgroundColor = SKColor(red: 0.003, green: 0.009, blue: 0.025, alpha: 1)
        install(field, "sky", texture: SKTexture(imageNamed: "deck.galactic.background"))
        install(sun, "sun", texture: Self.glow)
        install(home, "departure")
        install(target, "destination")
        install(tower, "control", texture: SKTexture(imageNamed: "deck.tower"))
        install(beacon, "beacon", texture: Self.glow)
        install(deck, "cockpit")
        install(light, "rim", texture: Self.glow)
        install(lockLamp, "latch", texture: Self.glow)
        install(pulse, "scan", texture: Self.glow)
        for lamp in [light, sun, beacon, lockLamp, pulse] {
            lamp.blendMode = .add
            lamp.colorBlendFactor = 1
        }
        sun.color = SKColor(red: 1, green: 0.91, blue: 0.75, alpha: 1)
        light.color = SKColor(red: 1, green: 0.67, blue: 0.33, alpha: 1)
        beacon.color = SKColor(red: 1, green: 0.15, blue: 0.09, alpha: 1)
        pulse.color = SKColor(red: 0.08, green: 0.96, blue: 0.9, alpha: 1)
    }

    required init?(coder: NSCoder) { nil }

    private func install(_ node: SKSpriteNode, _ name: String, texture: SKTexture? = nil) {
        node.name = name
        node.texture = texture
        node.zPosition = CGFloat(children.count)
        addChild(node)
    }

    private static let glow: SKTexture = {
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 192, height: 192, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let colors = [1.0, 1, 0.51, 0.19, 0.055, 0].map {
            CGColor(red: 1, green: 1, blue: 1, alpha: CGFloat($0))
        }
        let ramp = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.035, 0.075, 0.18, 0.49, 1])!
        let center = CGPoint(x: 96, y: 96)
        ctx.drawRadialGradient(ramp, startCenter: center, startRadius: 0, endCenter: center, endRadius: 96, options: [])
        return SKTexture(cgImage: ctx.makeImage()!)
    }()

    func configure(_ newRoute: Route, path: TransferTrajectory?, clock: OrbitalClock, reduced: Bool) {
        if route != newRoute {
            route = newRoute
            self.path = path
            deck.texture = SKTexture(imageNamed: newRoute.size.frame)
            deck.texture?.filteringMode = .nearest
            home.texture = Self.frame(for: newRoute.from).map { SKTexture(rect: $0, in: atlas) }
            target.texture = Self.frame(for: newRoute.to).map { SKTexture(rect: $0, in: atlas) }
            lastTime = nil
        }
        if reduced != self.reduced { lastTime = nil }
        self.clock = clock
        self.reduced = reduced
        draw(at: clock.current)
    }

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        lastTime = nil
        draw(at: clock.current)
    }

    override func update(_ currentTime: TimeInterval) {
        guard !reduced && clock.rate > 0 else { return }
        draw(at: clock.current)
    }

    /// Simulated time handles intercepts. Only small variations such as the
    /// panel illumination use real seconds, and never at a compression factor.
    func draw(at elapsed: Double) {
        guard let route, size.width > 0, size.height > 0 else { return }
        let at = reduced ? Double(route.departure) + Double(route.arrival - route.departure) / 2 : elapsed
        guard at != lastTime else { return }
        lastTime = at
        drawCount += 1
        let sample = FlightSample(departure: route.departure, arrival: route.arrival, elapsed: at)
        phase = sample.phase
        let rate = reduced ? 1 : sample.phase == .cruise ? 15 : 30
        if let view, view.preferredFramesPerSecond != rate { view.preferredFramesPerSecond = rate }
        let f = CGFloat(sample.fraction)
        let w = size.width, h = size.height
        let center = CGPoint(x: w * 0.5, y: h * 0.5)
        let time = reduced ? 0 : ProcessInfo.processInfo.systemUptime
        let angle = CGFloat(route.bearing)
        let direction: CGFloat = angle > 0.5 ? 1 : -1
        let radius = CGFloat(path?.position(atProgress: sample.fraction).radiusAU ?? 2.5)
        let lightScale = 1 / sqrt(max(0.35, radius))

        // Keep the helm and a broad aperture on tall tablets. A very wide
        // view crops some of the lower panel rather than losing the sky.
        deck.size = CGSize(width: max(w, min(w * 1.16, h * 1.42)), height: max(h, min(w * 0.62, h * 1.34)))
        deck.position = CGPoint(x: center.x, y: h - deck.size.height / 2)
        func instrument(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: center.x + deck.size.width * (x - 0.5), y: h - deck.size.height * y)
        }
        let horizon = instrument(0.5, route.size == .large ? 0.29 : 0.35).y
        let skyWidth = max(1.53 * w, h * 2.30)
        field.size = CGSize(width: skyWidth, height: skyWidth / 2.4)
        field.position = CGPoint(x: center.x + (skyWidth - w) * ((angle - 0.5) * 0.78 + (0.5 - f) * 0.08),
                                 y: horizon - field.size.height * 0.12)
        field.xScale = direction
        let sunSpan = min(h, w) * (0.095 + min(1.8, lightScale) * 0.10)
        sun.size = CGSize(width: sunSpan, height: sunSpan)
        sun.position = CGPoint(x: w * (0.5 + direction * (0.29 - f * 0.2)), y: horizon + h * (0.015 + 0.1 * angle))
        light.position = CGPoint(x: sun.position.x, y: horizon - h * 0.27)
        light.size = CGSize(width: w * 1.12, height: h * 0.86)
        light.alpha = min(0.24, 0.16 * lightScale)

        // Keep each disk circular at every aspect ratio. Perspective opens
        // rapidly near the terminal and the nearer gantry crosses faster.
        let leaving = max(0, 1 - f / 0.19)
        let arriving = max(0, 1 - (1 - f) / 0.21)
        func world(_ node: SKSpriteNode, scale: CGFloat, side: CGFloat) {
            node.isHidden = scale <= 0 || node.texture == nil
            guard !node.isHidden else { return }
            let width = (0.012 + pow(scale, 3.4) * 0.86) * min(w, h * 1.6)
            let aspect = node.texture!.size()
            node.size = CGSize(width: width, height: width * aspect.height / max(1, aspect.width))
            node.position = CGPoint(x: w * (0.5 + side * (0.08 + scale * 0.162)), y: horizon - scale * 0.11 * h)
            node.alpha = min(1, scale * 7)
        }
        world(home, scale: leaving, side: 1)
        world(target, scale: arriving, side: -1)
        let near = max(0, 1 - min(f / FlightSample.clear, (1 - f) / (1 - FlightSample.approach)))
        tower.isHidden = near <= 0
        beacon.isHidden = tower.isHidden
        if near > 0 {
            let incoming = f > 0.5
            let scale = near * near
            let height = h * (0.25 + 0.51 * scale)
            tower.size = CGSize(width: height * 1.5, height: height)
            tower.xScale = incoming ? -1 : 1
            tower.position = CGPoint(x: w * (incoming ? 1.18 - 0.58 * near : -0.18 + 0.58 * near),
                                     y: horizon - h * (0.45 - 0.18 * scale))
            beacon.position = CGPoint(x: tower.position.x - tower.xScale * tower.size.width * 0.236,
                                      y: tower.position.y + height * 0.38)
            beacon.size = CGSize(width: height * 0.16, height: height * 0.16)
            beacon.alpha = (0.60 + 0.38 * sin(time * 3.5)) * near
        }
        let lamps = route.size.indicators
        lockLamp.position = instrument(lamps.latch.x, lamps.latch.y)
        lockLamp.color = f < 0.013 ? .orange : SKColor(red: 0.17, green: 1, blue: 0.45, alpha: 1)
        lockLamp.size = CGSize(width: w * 0.065, height: h * 0.07)
        pulse.position = instrument(lamps.scan.x, lamps.scan.y)
        pulse.alpha = 0.42 + 0.18 * sin(time * 0.95)
        pulse.size = CGSize(width: w * 0.23, height: h * 0.21)
    }
}

private extension BridgeSize {
    var indicators: (latch: CGPoint, scan: CGPoint) {
        switch self {
        case .small: (.init(x: 0.378, y: 0.695), .init(x: 0.5, y: 0.755))
        case .medium: (.init(x: 0.217, y: 0.706), .init(x: 0.569, y: 0.778))
        case .large: (.init(x: 0.500, y: 0.941), .init(x: 0.50, y: 0.817))
        }
    }
}

@MainActor
struct BridgeSurface {
    let route: BridgeScene.Route
    let path: TransferTrajectory?
    let clock: OrbitalClock
    let size: CGSize
    let reduced, suspended: Bool

    func make() -> SceneDisplay {
        let view = SceneDisplay(frame: CGRect(origin: .zero, size: size))
        view.ignoresSiblingOrder = true
        view.presentScene(BridgeScene(size: size))
        refresh(view)
        return view
    }

    func refresh(_ view: SceneDisplay) {
        guard let scene = view.scene as? BridgeScene else { return }
        scene.configure(route, path: path, clock: clock, reduced: reduced)
        view.suspended = suspended || clock.rate == 0
    }
}

#if os(iOS)
extension BridgeSurface: UIViewRepresentable {
    func makeUIView(context: Context) -> SceneDisplay { make() }
    func updateUIView(_ view: SceneDisplay, context: Context) { refresh(view) }
}
#else
extension BridgeSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> SceneDisplay { make() }
    func updateNSView(_ view: SceneDisplay, context: Context) { refresh(view) }
}
#endif
