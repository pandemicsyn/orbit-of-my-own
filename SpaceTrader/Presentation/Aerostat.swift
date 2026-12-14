import GameContent
import SpaceAudio
import SpriteKit

/// The two counterweighted produce cars stop together during a lift outage.
/// The passenger airship and drifting lanterns do not depend on the lift.
@MainActor
final class Aerostat: PortActivity {
    private let airship, distant: SKSpriteNode
    private let west, east: SuspendedLoad
    private let sky: SKNode
    private let art: BerthArt
    private let festival = SKNode()
    private var lanterns = [SKSpriteNode]()
    private let sunshine: SKSpriteNode

    init(art: BerthArt, city: SKNode, exterior: SKNode) {
        self.art = art
        sky = exterior
        let sheet = PortInterior.aerostat.traffic
        let dirigible = CGRect(x: 30, y: 65, width: 1195, height: 421)
        airship = art.sprite(sheet, dirigible, width: 217, parent: exterior, depth: 1, name: "airship")
        airship.color = BerthArt.warm
        airship.colorBlendFactor = 0.13
        distant = art.sprite(sheet, dirigible, width: 104, parent: exterior, depth: 0)
        distant.color = BerthArt.warm
        distant.colorBlendFactor = 0.47
        distant.xScale = -1
        distant.alpha = 0.77
        sunshine = art.light(BerthArt.warm, 635, 354, parent: exterior, depth: 0)
        sunshine.place(1037, 256)
        let car = CGRect(x: 34, y: 694, width: 556, height: 504)
        let eye = CGPoint(x: 0.5, y: 0.079)
        west = SuspendedLoad(parent: city, art: art, interior: .aerostat, crop: car, width: 134,
                             eye: eye, anchor: CGPoint(x: 537, y: 31), name: "gondola.west")
        east = SuspendedLoad(parent: city, art: art, interior: .aerostat, crop: car, width: 134,
                             eye: eye, anchor: CGPoint(x: 1405, y: 31), name: "gondola.east")
        for car in [west, east] {
            car.beacon.place(0, 96)
            car.load.color = SKColor(red: 0.29, green: 0.15, blue: 0.05, alpha: 1)
            car.load.colorBlendFactor = 0.13
        }
    }

    private func lightFestival() {
        sky.attach(festival, depth: 1.5, name: "festival")
        for i in 0..<18 {
            let width = CGFloat(24 + (i * 17) % 40)
            let lantern = art.sprite(PortInterior.aerostat.traffic,
                                     CGRect(x: 736, y: 674, width: 405, height: 550),
                                     width: width, parent: festival, depth: CGFloat(i) * 0.01)
            let fire = art.light(BerthArt.warm, width * 2.4, width * 2.7, parent: lantern, depth: -1)
            fire.alpha = 0.72
            lanterns.append(lantern)
        }
    }

    func draw(_ state: BerthState, shift: DockShift, time: CGFloat) {
        let t = (time + 21).cycle(68)
        airship.place(98 + 1754 * t, 189 - 39 * sin(t * 4.7) + 6 * sin(time * 0.38))
        airship.zRotation = 0.021 * sin(time * 0.32)
        let far = (time + 27).cycle(99)
        distant.place(1830 - 1670 * far, 304 - 14 * sin(far * 12))
        sunshine.alpha = 0.13 + 0.045 * sin(time * 0.44)

        let p = (shift.lineTime + 6.2).cycle(25)
        shift.line(STFan, phase: p, period: 25, mark: 0.33, gain: 0.49, pan: -0.32)
        shift.line(STFan, phase: p, period: 25, mark: 0.83, gain: 0.49, pan: 0.32)
        let balance = p.ramp(0.05, 0.46) - p.ramp(0.55, 0.96)
        let sway = 0.024 * sin(1.25 * time) * shift.lineSpeed
        west.move(length: 41 + 326 * balance, angle: sway)
        east.move(length: 367 - 326 * balance, angle: -sway)
        for car in [west, east] {
            car.beacon.color = state.lineStopped ? .red : BerthArt.warm
            car.beacon.alpha = state.lineStopped ? 0.75 + 0.23 * cos(time * 3) : 0.17
        }
        let lit = state.events.contains(.festival)
        festival.isHidden = !lit
        guard lit else { return }
        if lanterns.isEmpty { lightFestival() }
        for (i, lantern) in lanterns.enumerated() {
            let n = CGFloat(i)
            let rise = (time / (31 + CGFloat(i % 7)) + n * 0.371).cycle(1)
            let x = CGFloat(347 + i * 127 % 1138)
            lantern.place(x + 79 * rise + sin(time * 0.5 + n) * 12, 535 - 535 * rise)
            lantern.zRotation = 0.056 * sin(n + time * 1.4)
            lantern.alpha = (rise.ramp(0, 0.15) - rise.ramp(0.82, 0.96)) * (0.66 + CGFloat(i % 4) * 0.1)
        }
    }
}
