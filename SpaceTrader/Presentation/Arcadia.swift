import GameContent
import SpaceAudio
import SpriteKit

/// Arcadia runs orbital couriers over the canyons and welds cell racks in
/// matching shops on the two sides of the pressure window.
@MainActor
final class Arcadia: PortActivity {
    private let rail: RailService
    private var benches = [Bench]()
    private var settlements = [SKSpriteNode]()
    private let dust: SKCropNode
    private var clouds = [SKSpriteNode]()
    private let courier: SKSpriteNode

    init(art: BerthArt, city: SKNode, exterior: SKNode) {
        rail = RailService(art: art, city: city, interior: .arcadia,
                           crop: CGRect(x: 26, y: 226, width: 1204, height: 181),
                           width: 344, track: 290...1652, elevation: 461,
                           travel: 13.4, interval: 19.4, offset: 3.24, tint: .black, haze: 0.19)
        for side in 0...1 {
            benches.append(Bench(art: art, city: city, right: side == 1))
        }
        for (x, y) in [(655, 407), (821, 368), (1092, 284), (1371, 351), (1482, 337)] {
            let light = art.light(BerthArt.warm, 146, 39, parent: exterior, depth: 0)
            light.place(CGFloat(x), CGFloat(y))
            settlements.append(light)
        }

        // Dust belongs below the blue atmospheric limb. The far side of
        // the planet and the orbital traffic stay clear above it.
        dust = exterior.opening([[(365, 320), (572, 275), (824, 232), (1048, 202),
                                  (1293, 186), (1650, 177), (1648, 440), (376, 440)]],
                                depth: 0.2, name: "dustSeason")
        let ochre = SKColor(red: 0.91, green: 0.43, blue: 0.19, alpha: 1)
        for _ in 0..<18 {
            let cloud = art.light(ochre, 769, 141, parent: dust, depth: 0, shadow: true)
            cloud.zRotation = 0.10
            clouds.append(cloud)
        }
        courier = art.sprite(AssetManifest.swiftDocked, width: 107, parent: exterior,
                             depth: 1, name: "courier")
        courier.color = SKColor(red: 0.58, green: 0.27, blue: 0.23, alpha: 1)
        courier.colorBlendFactor = 0.27
        let exhaust = art.light(BerthArt.cold, 95, 14, parent: courier, depth: -1)
        exhaust.place(-60, -7)
    }

    func draw(_ state: BerthState, shift: DockShift, time: CGFloat) {
        rail.draw(shift)
        for (i, bench) in benches.enumerated() {
            let local = shift.lineTime + CGFloat(i) * 4.4
            bench.draw(time: local, power: shift.lineSpeed)
            shift.line(STWeld, phase: local.cycle(9.4), period: 9.4, mark: 0.26,
                       gain: 0.36, pan: i == 0 ? -0.48 : 0.48)
        }
        for (i, light) in settlements.enumerated() {
            light.alpha = 0.27 + 0.12 * sin(time * 0.9 + CGFloat(i) * 7.3)
        }
        let t = (time + 6.1).cycle(23.4)
        courier.place(135 + t * 1760, 302 - 109 * t + 27 * sin(t * 5.1))
        courier.zRotation = 0.22 - 0.052 * cos(t * 5.1)
        courier.setScale(0.74 + 0.22 * sin(.pi * t))
        dust.isHidden = !state.events.contains(.dust)
        guard !dust.isHidden else { return }
        for (i, cloud) in clouds.enumerated() {
            let depth = CGFloat(i % 3)
            let p = (time / (38 + 7 * depth) + CGFloat(i) * 0.379).cycle(1)
            cloud.place(34 + 1910 * p, 342 + CGFloat(i * 107 % 192) - 174 * p)
            cloud.setScale(1 + depth * 0.26)
            cloud.alpha = 0.55 + 0.20 * cos(.pi * p)
        }
    }

    @MainActor
    private final class Bench {
        private let arm: SKSpriteNode
        private let weld: HotWork

        init(art: BerthArt, city: SKNode, right: Bool) {
            let shop = city.attach(SKNode(), depth: 2, name: "cellShop")
            if right { shop.xScale = -1; shop.place(BerthFraming.width, 0) }
            let shelf = art.sprite(PortInterior.arcadia.apron,
                                   CGRect(x: 389, y: 461, width: 181, height: 35),
                                   width: 155, parent: shop, depth: -1)
            shelf.place(327, 458)
            let rack = art.sprite(PortInterior.arcadia.traffic,
                                  CGRect(x: 726, y: 730, width: 450, height: 388),
                                  width: 90, parent: shop, depth: 0)
            rack.place(346, 408)
            rack.color = .darkGray
            rack.colorBlendFactor = 0.22
            arm = art.sprite(PortInterior.arcadia.traffic,
                             CGRect(x: 50, y: 848, width: 550, height: 178),
                             width: 109, parent: shop, depth: 1, name: "weldingArm")
            arm.anchorPoint = CGPoint(x: 0.165, y: 0.494)
            arm.place(264, 342)
            weld = HotWork(art: art, parent: shop, color: BerthArt.cold, scale: 0.72)
        }

        func draw(time: CGFloat, power: CGFloat) {
            let p = time.cycle(9.4)
            let plunge = p.ramp(0.08, 0.24) - p.ramp(0.61, 0.8)
            let angle = -0.22 + plunge * 0.59 + 0.42 * p.ramp(0.26, 0.59) * plunge
            arm.zRotation = -angle
            let firing = p.ramp(0.23, 0.29) - p.ramp(0.56, 0.62)
            weld.draw(x: 264 + 89 * cos(angle), y: 342 + 89 * sin(angle),
                      time: time, intensity: power * firing)
        }
    }
}
