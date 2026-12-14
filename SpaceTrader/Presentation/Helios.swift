import GameContent
import SpaceAudio
import SpriteKit

/// The foundry's pour, feed train and cooling circuit have separate drives.
/// Losing coolant boosts the vents while the casting line keeps running.
@MainActor
final class Helios: PortActivity {
    private let rail: RailService
    private let ladle, stream, halo, pool, reflection: SKSpriteNode
    private let cast, furnace: HotWork
    private let west, east: Plume
    private var rotors = [SKSpriteNode]()
    private var embers = [SKSpriteNode]()
    private let axle = CGPoint(x: 447, y: 173)

    init(art: BerthArt, city: SKNode) {
        let sheet = PortInterior.helios.traffic
        rail = RailService(art: art, city: city, interior: .helios,
                           crop: CGRect(x: 18, y: 186, width: 1218, height: 239),
                           width: 302, track: 269...1742, elevation: 393,
                           travel: 17.6, interval: 22.5, offset: 5.2,
                           tint: SKColor(red: 0.33, green: 0.15, blue: 0.06, alpha: 1), haze: 0.21)
        pool = art.light(BerthArt.warm, 542, 390, parent: city, depth: 1)
        pool.place(1439, 284)
        reflection = art.light(BerthArt.warm, 170, 446, parent: city, depth: 2)
        reflection.place(1441, 598)
        reflection.zRotation = 0.24
        furnace = HotWork(art: art, parent: city, color: BerthArt.warm, scale: 1.45)
        for i in 0..<42 {
            let cinder = SKSpriteNode(color: i.isMultiple(of: 3) ? .yellow : BerthArt.warm,
                                      size: CGSize(width: i % 3 + 1, height: i % 4 + 2))
            cinder.blendMode = .add
            embers.append(city.attach(cinder, depth: 2))
        }
        for x: CGFloat in [224, 1715] {
            let rotor = art.sprite(sheet, CGRect(x: 36, y: 658, width: 544, height: 544),
                                   width: 102, parent: city, depth: 2, name: "radiator")
            rotor.place(x, 289)
            rotor.color = .black
            rotor.colorBlendFactor = 0.29
            rotors.append(rotor)
        }
        west = Plume(art: art, parent: city, x: 630, y: 122, color: .white, size: 1.18)
        east = Plume(art: art, parent: city, x: 1570, y: 232, color: .white, size: 1.35)
        // The ladle turns on a fixed cantilever bolted to the cliff.
        let bracket = art.sprite(AssetManifest.ceresCoupler, CGRect(x: 101, y: 57, width: 1781, height: 253),
                                 width: 157, parent: city, depth: 1)
        bracket.place(axle.x - 66, axle.y)
        bracket.color = .darkGray
        bracket.colorBlendFactor = 0.53
        ladle = art.sprite(sheet, CGRect(x: 673, y: 733, width: 559, height: 414),
                           width: 150, parent: city, depth: 1, name: "ladle")
        ladle.anchorPoint = CGPoint(x: 0.416, y: 0.48)
        ladle.place(axle)
        stream = city.attach(SKSpriteNode(color: SKColor(red: 1, green: 0.83, blue: 0.26, alpha: 1),
                                         size: CGSize(width: 7, height: 1)), depth: 1, name: "pour")
        stream.anchorPoint.y = 1
        stream.blendMode = .add
        halo = art.light(BerthArt.warm, 57, 120, parent: city, depth: 2)
        cast = HotWork(art: art, parent: city, color: BerthArt.warm, scale: 0.89)
    }

    func draw(_ state: BerthState, shift: DockShift, time: CGFloat) {
        rail.draw(shift)
        let hot = state.events.contains(.heat)
        let rush = state.events.contains(.foundry)
        let pulse = 0.12 * sin(time * 3.2) + 0.06 * cos(time * 5.6)
        let power = min(1, shift.lineSpeed)
        pool.alpha = (rush || hot ? 0.77 : 0.38) + pulse
        reflection.alpha = pool.alpha * 0.35
        furnace.draw(x: 1442, y: 291, time: time, intensity: (rush ? 0.89 : 0.45) * power)
        for (i, cinder) in embers.enumerated() {
            let n = CGFloat(i)
            let p = (time * (0.22 + CGFloat(i % 5) * 0.041) + n * 0.218).cycle(1)
            let spread = CGFloat(i * 107 % 274 - 137)
            cinder.place(1440 + spread * (0.5 + p) + 9 * sin(p * 8 + n), 290 - p * 239)
            cinder.alpha = sin(.pi * p) * (rush || hot ? 0.93 : 0.51) * power
        }
        // The emergency cooling circuit continues even with the rail shut.
        for (i, fan) in rotors.enumerated() {
            fan.zRotation = (i == 0 ? 1 : -1) * time * 0.86
        }
        west.draw(time, drift: -135, pressure: hot ? 1 : 0.08)
        east.draw(time + 1.3, drift: -110, pressure: hot ? 1 : 0.13)

        let p = (shift.lineTime + 2.95).cycle(10.8)
        shift.line(STCoolant, phase: p, period: 10.8, mark: 0.21, gain: hot ? 0.52 : 0.40, pan: -0.28)
        let angle = 0.89 * (p.ramp(0.07, 0.29) - p.ramp(0.56, 0.78))
        ladle.zRotation = -angle
        // Rotate the measured spout around its trunnion. Gravity keeps the
        // stream vertical from that point down to the painted launder.
        let x = axle.x + 82 * cos(angle) + 27 * sin(angle)
        let y = axle.y + 82 * sin(angle) - 27 * cos(angle)
        let flow = (p.ramp(0.18, 0.30) - p.ramp(0.58, 0.70)) * power
        stream.place(x, y)
        stream.size = CGSize(width: (rush ? 11 : 7) * flow, height: max(0, 246 - y))
        stream.alpha = flow
        halo.place(x, y + stream.size.height / 2)
        halo.size.height = 2.4 * stream.size.height
        halo.alpha = flow * (0.83 + pulse)
        cast.draw(x: x, y: 246, time: time, intensity: flow)
    }
}
