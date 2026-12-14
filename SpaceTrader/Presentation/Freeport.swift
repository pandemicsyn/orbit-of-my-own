import GameContent
import SpaceAudio
import SpriteKit

/// The co-op runs its second grapple and faster train service while the
/// blue ice seam is open. Distant exhaust still drifts when a shift ends.
@MainActor
final class Freeport: PortActivity {
    private let train: RailService
    private let grapple, reserve: SuspendedLoad
    private let tug, seam: SKSpriteNode
    private let west, east: Plume
    private var towers = [SKSpriteNode]()

    init(art: BerthArt, city: SKNode, exterior: SKNode) {
        let sheet = PortInterior.freeport.traffic
        train = RailService(art: art, city: city, interior: .freeport,
                            crop: CGRect(x: 2, y: 158, width: 1250, height: 247),
                            width: 318, track: 310...1551, elevation: 466,
                            travel: 19.4, interval: 25, offset: 5.16, tint: PortInterior.freeport.ambient,
                            haze: 0.22, beam: BerthArt.cold)

        let shafts = city.opening(CGRect(x: 345, y: 27, width: 1244, height: 425), depth: 2, name: "shafts")
        let ice = CGRect(x: 84, y: 649, width: 459, height: 556)
        let eye = CGPoint(x: 0.50, y: 0.099)
        grapple = SuspendedLoad(parent: shafts, art: art, interior: .freeport, crop: ice,
                                width: 98, eye: eye, anchor: CGPoint(x: 500, y: 29), name: "iceLift")
        reserve = SuspendedLoad(parent: shafts, art: art, interior: .freeport, crop: ice,
                                width: 98, eye: eye, anchor: CGPoint(x: 1447, y: 29), name: "secondShift")
        for hoist in [grapple, reserve] {
            hoist.beacon.color = BerthArt.cold
            hoist.beacon.place(0, 81)
            hoist.load.color = PortInterior.freeport.ambient
            hoist.load.colorBlendFactor = 0.23
        }
        seam = art.light(BerthArt.cold, 398, 306, parent: city, depth: 1)
        seam.place(1480, 375)
        tug = art.sprite(sheet, CGRect(x: 672, y: 796, width: 537, height: 292),
                         width: 113, parent: exterior, depth: 1, name: "iceTender")
        tug.color = SKColor(red: 0.12, green: 0.25, blue: 0.42, alpha: 1)
        tug.colorBlendFactor = 0.41
        for dy: CGFloat in [-4, 11] {
            let drive = art.light(BerthArt.cold, 78, 15, parent: tug, depth: -1)
            drive.place(-68, dy)
        }
        west = Plume(art: art, parent: city, x: 953, y: 392, color: .white, size: 0.52)
        east = Plume(art: art, parent: city, x: 1137, y: 393, color: BerthArt.cold, size: 0.50)
        for (x, y) in [(656, 328), (889, 349), (1218, 336), (293, 227), (1654, 235)] {
            let lamp = art.light(.red, 42, 47, parent: city, depth: 2)
            lamp.place(CGFloat(x), CGFloat(y))
            towers.append(lamp)
        }
    }

    func draw(_ state: BerthState, shift: DockShift, time: CGFloat) {
        train.draw(shift)
        let doubled = state.events.contains(.ice)
        seam.alpha = doubled ? 0.55 + 0.12 * sin(time * 2) : 0.06
        reserve.isHidden = !doubled
        let offset = shift.lineTime + 4.2
        for (i, hoist) in [grapple, reserve].enumerated() {
            let p = (offset + 10 * CGFloat(i)).cycle(20)
            if i == 0 || doubled {
                shift.line(STGantry, phase: p, period: 20, mark: 0.44,
                           gain: 0.40, pan: i == 0 ? -0.43 : 0.43)
            }
            let drop = p.ramp(0.05, 0.48) - p.ramp(0.56, 0.96)
            let sway = 0.018 * sin(shift.lineTime * 1.5 + CGFloat(i))
            hoist.move(length: 42 + 383 * drop, angle: sway)
            hoist.beacon.alpha = doubled ? 0.64 : 0.21
        }
        let t = (time + 6.8).cycle(29)
        tug.place(218 + 1570 * t, 246 - 114 * sin(.pi * t) + t * 80)
        tug.zRotation = 0.1 * cos(.pi * t)
        let pressure: CGFloat = state.strike ? 0.21 : doubled ? 1 : 0.61
        west.draw(time, drift: 126, pressure: pressure)
        east.draw(time + 0.74, drift: 114, pressure: pressure)
        for (i, lamp) in towers.enumerated() {
            lamp.alpha = 0.15 + 0.72 * pow((time * 1.4 + CGFloat(i % 2) * 0.36).cycle(1), 3)
        }
    }
}
