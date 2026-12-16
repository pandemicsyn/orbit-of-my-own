import GameContent
import SpaceAudio
import SpriteKit

/// The tow passes behind the jetty on one side and the cold plant on the
/// other. The reflected hull stays at the waterline as the pumps wind down.
@MainActor
final class Stillwater: PortActivity {
    private let barge, reflection, mast, pump, sun: SKSpriteNode

    init(art: BerthArt, city: SKNode) {
        let lake = city.opening([[(169, 402), (544, 468), (587, 489), (585, 451),
                                  (1495, 451), (1490, 464), (1467, 476), (1460, 545),
                                  (1443, 578), (216, 578), (216, 490), (169, 470)]],
                                depth: 1.5, name: "lake")
        let hull = PortInterior.stillwater.traffic
        barge = art.sprite(hull, width: 210, parent: lake, depth: 1, name: "barge")
        barge.anchorPoint.y = 0
        barge.color = PortInterior.stillwater.ambient
        barge.colorBlendFactor = 0.14
        reflection = art.sprite(hull, width: 210, parent: lake, depth: 0)
        reflection.anchorPoint.y = 0
        reflection.alpha = 0.37
        mast = art.light(BerthArt.warm, 26, 22, parent: barge, depth: 1)
        mast.place(-77, -43)
        pump = art.light(BerthArt.warm, 65, 46, parent: city, depth: 2)
        pump.place(1528, 279)
        sun = art.light(BerthArt.warm, 19, 91, parent: lake, depth: -1)
        sun.place(633, 520)
    }

    func draw(_ state: BerthState, shift: DockShift, time: CGFloat) {
        let p = (shift.lineTime + 7.9).cycle(39)
        let x = 40 + p * 1580
        let surface = 524 + 0.9 * sin(1.53 * time) + 0.5 * sin(0.52 * time)
        barge.place(x, surface)
        reflection.place(x, surface - 1)
        reflection.yScale = -0.73 + 0.09 * sin(time * 2.1)
        mast.alpha = 0.12 + 0.75 * pow(max(0, cos(time * 2.41)), 11)
        sun.alpha = 0.18 + 0.09 * sin(time * 1.2)
        let press = shift.lineTime.cycle(13)
        pump.alpha = state.lineStopped ? 0.07 : 0.15 + 0.64 * (press.ramp(0.1, 0.3) - press.ramp(0.4, 0.8))
        shift.line(STPump, phase: press, period: 13, mark: 0.22, gain: 0.14, pan: 0.56)
    }
}

/// The upper sockets in the painted window frame form the transfer rail.
/// A skimmer brakes below a socket, rises vertically and stays until transfer
/// completes. When filters run short the ship finishes the cycle more slowly.
@MainActor
final class FarSound: PortActivity {
    private let skimmer, exhaust, coupling, lock: SKSpriteNode

    init(art: BerthArt, city: SKNode, exterior: SKNode) {
        skimmer = art.sprite(PortInterior.farSound.traffic, width: 228, parent: exterior, depth: 1, name: "skimmer")
        skimmer.color = PortInterior.farSound.ambient
        skimmer.colorBlendFactor = 0.19
        // Center of the dorsal collar within the trimmed sprite.
        skimmer.anchorPoint = CGPoint(x: 0.435, y: 0.92)
        exhaust = art.light(.systemPink, 72, 26, parent: skimmer, depth: -1)
        exhaust.place(-105, 20)
        coupling = art.light(BerthArt.cold, 92, 20, parent: city, depth: 2)
        coupling.place(1204, 109)
        lock = art.light(BerthArt.cold, 49, 20, parent: city, depth: 2)
        lock.place(1465, 564)
    }

    func draw(_ state: BerthState, shift: DockShift, time: CGFloat) {
        let p = (shift.lineTime + 5.6).cycle(36)
        let approach = p.ramp(0, 0.42)
        let joined = p.ramp(0.41, 0.5) - p.ramp(0.68, 0.79)
        let leave = p.ramp(0.78, 1)
        skimmer.place(36 + 1168 * approach + 744 * leave, 359 - 159 * approach - 94 * joined + 54 * leave)
        skimmer.zRotation = 0.20 * (1 - approach) - 0.10 * leave
        let throttle = 1 - p.ramp(0.13, 0.34) + p.ramp(0.79, 0.91)
        exhaust.alpha = 0.09 + throttle * min(1, shift.lineSpeed) * 0.61
        coupling.alpha = (state.lineStopped ? 0.05 : 0.18 + 0.54 * joined) * (0.9 + 0.1 * sin(time * 3))
        lock.color = state.lineStopped ? BerthArt.warm : BerthArt.cold
        lock.alpha = 0.25 + joined * 0.44
        shift.line(STLatch, phase: p, period: 36, mark: 0.50, gain: 0.20, pan: 0.24)
        shift.line(STCoolant, phase: p, period: 36, mark: 0.56, gain: 0.20, pan: 0.24)
    }
}
