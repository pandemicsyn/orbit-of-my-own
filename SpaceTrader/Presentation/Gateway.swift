import GameContent
import SpaceAudio
import SpriteKit

/// Earth–Luna's transit line runs inside the glass. The orbital works and
/// shuttle traffic are outside it, occluded by the conservatory's ribs.
@MainActor
final class Gateway: PortActivity {
    private let express: RailService
    private let shuttle, yard, extensionRing: SKSpriteNode
    private let construction: SKCropNode
    private let trusses = SKShapeNode()
    private let arc: HotWork
    private var completed = -1

    static func windows(in city: SKNode) -> SKCropNode {
        // Top-left and bottom-left endpoints of each angled gold mullion.
        let ribs: [(CGFloat, CGFloat, CGFloat)] = [
            (358, 206, 303), (433, 174, 376), (607, 125, 551), (772, 99, 732),
            (971, 91, 971), (1170, 99, 1205), (1335, 125, 1390), (1509, 174, 1564),
            (1585, 206, 1638)
        ]
        let panes: [[(CGFloat, CGFloat)]] = zip(ribs, ribs.dropFirst()).map { a, b in
            [(a.0 + 6, a.1), (b.0 - 6, b.1), (b.2 - 5, 366), (a.2 + 5, 366)]
        }
        return city.opening(panes, depth: 1, name: "glass")
    }

    init(art: BerthArt, city: SKNode, exterior: SKNode) {
        let sheet = PortInterior.gateway.traffic
        express = RailService(art: art, city: city, interior: .gateway,
                              crop: CGRect(x: 20, y: 228, width: 1216, height: 152),
                              width: 409, track: 312...1632, elevation: 370,
                              travel: 12.4, interval: 17.9, offset: 3.21,
                              tint: SKColor(red: 0.02, green: 0.17, blue: 0.22, alpha: 1), haze: 0.19)
        let wheel = CGRect(x: 30, y: 618, width: 596, height: 592)
        yard = art.sprite(sheet, wheel, width: 124, parent: exterior, depth: 0, name: "drydock")
        yard.place(1090, 169)
        yard.color = .darkGray
        yard.colorBlendFactor = 0.17
        construction = exterior.attach(SKCropNode(), depth: 0, name: "newRing")
        construction.place(1293, 249)
        extensionRing = art.sprite(sheet, wheel, width: 106, parent: construction, depth: 0)
        extensionRing.color = .darkGray
        extensionRing.colorBlendFactor = 0.13
        trusses.lineWidth = 0
        trusses.fillColor = .white
        construction.maskNode = trusses
        arc = HotWork(art: art, parent: exterior, color: BerthArt.cold, scale: 0.57)
        shuttle = art.sprite(sheet, CGRect(x: 696, y: 777, width: 532, height: 246),
                             width: 92, parent: exterior, depth: 1, name: "ferry")
        shuttle.color = PortInterior.gateway.ambient
        shuttle.colorBlendFactor = 0.22
        let glow = art.light(BerthArt.cold, 73, 16, parent: shuttle, depth: -1)
        glow.place(-48, 5)
    }

    func draw(_ state: BerthState, shift: DockShift, time: CGFloat) {
        express.draw(shift)
        let t = (time + 4.8).cycle(22)
        shuttle.place(177 + t * 1578, 267 - 62 * sin(t * .pi) + 14 * cos(t * 11))
        shuttle.setScale(1 - 0.35 * sin(t * .pi))
        shuttle.zRotation = 0.08 * sin(t * 6)
        yard.zRotation = time * 0.036
        let building = state.events.contains(.yard)
        construction.isHidden = !building
        let amount = 4 + Int(state.yardProgress * 28)
        let angle = CGFloat(amount) * .pi / 16
        if building && amount != completed {
            let path = CGMutablePath()
            path.move(to: .zero)
            path.addArc(center: .zero, radius: 63, startAngle: 0, endAngle: angle, clockwise: false)
            path.closeSubpath()
            trusses.path = path
            completed = amount
        }
        let p = shift.lineTime.cycle(3.1)
        let active = building || state.events.contains(.foundry)
        if active {
            // Let just one in four distant arcs carry across the glass.
            shift.line(STWeld, phase: shift.lineTime.cycle(12.4), period: 12.4,
                       mark: 0.02, gain: 0.26, pan: 0.27)
        }
        let flash = active ? p.ramp(0, 0.14) - p.ramp(0.60, 0.69) : 0
        let a = building ? angle : yard.zRotation
        let radius: CGFloat = building ? 49 : 57
        arc.draw(x: (building ? 1293 : 1090) + radius * cos(a),
                 y: (building ? 249 : 169) - radius * sin(a),
                 time: time, intensity: flash * shift.lineSpeed)
    }
}
