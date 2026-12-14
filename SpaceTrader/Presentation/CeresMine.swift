import GameContent
import SpaceAudio
import SpriteKit

/// The two conveyor inclines, cutting arcs and ore railway of Mining One.
@MainActor
final class CeresMine: PortActivity {
    private let rail: RailService
    private let welder, bounce: SKSpriteNode
    private var belt = [SKSpriteNode]()
    private var sparks = [SKSpriteNode]()
    private var dust = [SKSpriteNode]()
    private var lamps = [SKSpriteNode]()
    private var mist = [SKSpriteNode]()

    init(art: BerthArt, city: SKNode) {
        rail = RailService(art: art, city: city, interior: .ceres,
                           crop: CGRect(x: 66, y: 227, width: 2106, height: 264),
                           width: 319, track: 402...1574, elevation: 459,
                           travel: 17.8, interval: 26.3, offset: 3.6,
                           tint: SKColor(red: 0.09, green: 0.32, blue: 0.5, alpha: 1),
                           haze: 0.4, beam: BerthArt.cold)
        // Small, regularly spaced buckets on the inclines cut into the far
        // rock face. Each moves only across its own visible span of belt.
        for i in 0..<30 {
            let bucket = art.sprite(AssetManifest.ceresTram, CGRect(x: 109, y: 272, width: 426, height: 192),
                                    width: i < 20 ? 21 : 14, parent: city, depth: 1)
            bucket.color = .darkGray
            bucket.colorBlendFactor = 0.52
            bucket.zRotation = i < 20 ? 0.245 : 0.31
            belt.append(bucket)
        }
        welder = art.light(BerthArt.cold, 170, 135, parent: city, depth: 3)
        welder.place(1092, 352)
        bounce = art.light(BerthArt.cold, 440, 337, parent: city, depth: 3)
        bounce.place(1102, 345)
        for i in 0..<14 {
            let size = CGSize(width: 2, height: i.isMultiple(of: 3) ? 6 : 3)
            let pixel = SKSpriteNode(color: i.isMultiple(of: 2) ? BerthArt.warm : .white, size: size)
            sparks.append(city.attach(pixel, depth: 3))
        }
        for _ in 0..<26 {
            let cloud = art.light(BerthArt.cold, 87, 126, parent: city, depth: 2)
            mist.append(cloud)
        }
        for i in 0..<64 {
            let point = SKSpriteNode(color: i.isMultiple(of: 3) ? .white : BerthArt.cold,
                                     size: CGSize(width: 1 + i % 3, height: 2))
            point.blendMode = .add
            dust.append(city.attach(point, depth: 2))
        }
        for (x, y) in [(123, 428), (1820, 428), (559, 535), (827, 535), (1116, 535), (1384, 535),
                       (533, 284), (939, 263), (1390, 295), (1610, 375), (231, 210), (1694, 200)] {
            let light = art.light(BerthArt.warm, 139, 114, parent: city, depth: 5)
            light.place(CGFloat(x), CGFloat(y))
            lamps.append(light)
        }
    }

    func draw(_ state: BerthState, shift: DockShift, time: CGFloat) {
        let halted = state.strike
        rail.draw(shift)
        for (i, car) in belt.enumerated() {
            let far = i >= 20
            let motion = far ? shift.lineTime / 15 : shift.railTime / 24
            let t = (motion + CGFloat(i) / (far ? 10 : 20)).truncatingRemainder(dividingBy: 1)
            car.place(far ? 607 + t * 304 : 804 + t * 740, far ? 350 - t * 95 : 435 - t * 180)
            car.alpha = far ? 0.46 : 0.78
        }
        for (i, lamp) in lamps.enumerated() {
            let phase = CGFloat(i)
            let emergency = halted || (state.lineStopped && (i == 6 || i == 7))
            lamp.color = emergency ? .red :
                state.events.contains(.relay) && i % 2 == 1 ? BerthArt.cold : BerthArt.warm
            let pulse = 0.5 + 0.5 * cos(time * 3.9 - phase * 0.76)
            lamp.alpha = emergency ? 0.44 + 0.45 * pulse :
                0.13 + pulse * (state.events.contains(.relay) ? 0.58 : 0.2) + state.flare * 0.45
        }
        let cycle = (time + 8.3).truncatingRemainder(dividingBy: 13.7)
        shift.line(STWeld, phase: cycle / 13.7, period: 13.7, mark: 0.01, gain: 0.34, pan: 0.24, wallTime: true)
        let flash = shift.lineSpeed * (cycle.ramp(0, 0.25) - cycle.ramp(1.07, 1.37))
        welder.alpha = flash * (0.73 + 0.21 * cos(time * 24))
        bounce.alpha = welder.alpha * 0.39
        for (i, spark) in sparks.enumerated() {
            let t = (cycle * 1.52 + CGFloat(i) / 14).truncatingRemainder(dividingBy: 1)
            let delta = CGFloat(i % 7 - 3)
            spark.place(1092 + t * delta * 10, 352 + t * t * 86 - t * 21)
            spark.alpha = flash * (1 - t)
        }
        for (i, wisp) in mist.enumerated() {
            let n = CGFloat(i)
            let p = (time * 0.14 + n * 0.151).truncatingRemainder(dividingBy: 1)
            let warm = i < 13
            wisp.color = warm ? BerthArt.warm : BerthArt.cold
            wisp.place((warm ? 1624 : 528) - p * (warm ? 95 : -103) + 29 * cos(n * 13.5 + p * 4),
                       (warm ? 232 : 395) - p * 218)
            wisp.setScale(0.4 + p * 1.93)
            wisp.alpha = sin(.pi * p) * (warm ? 0.058 : 0.105) * (halted ? 0.25 : 1)
        }
        for (i, speck) in dust.enumerated() {
            let n = CGFloat(i)
            let p = (time * 0.044 + n * 0.145).truncatingRemainder(dividingBy: 1)
            speck.place(325 + CGFloat(i * 137 % 1227) + p * 127, 432 - p * 395 + sin(n) * 29)
            speck.alpha = (0.28 + state.flare * 0.53) * sin(p * .pi)
        }
    }
}
