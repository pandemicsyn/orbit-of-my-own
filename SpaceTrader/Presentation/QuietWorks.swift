import GameContent
import SpaceAudio
import SpriteKit

/// The probe slides in only while the spindle is stopped. Both are driven
/// by the same work clock, so a walkout holds them in physical contact.
@MainActor
final class QuietWorks: PortActivity {
    private let race, probe, lamp, indicator: SKSpriteNode
    private let tower: SKSpriteNode
    private let axle = CGPoint(x: 402, y: 448)

    init(art: BerthArt, city: SKNode, exterior: SKNode) {
        let sheet = PortInterior.quiet.traffic
        tower = art.light(BerthArt.warm, 48, 34, parent: exterior, depth: 1)
        tower.place(1248, 183)
        let pedestal = art.sprite(sheet, CGRect(x: 623, y: 8, width: 630, height: 669),
                                  width: 193, parent: city, depth: 2, name: "spindle")
        pedestal.place(axle.x, axle.y - 3)
        race = art.sprite(sheet, CGRect(x: 10, y: 53, width: 600, height: 604),
                          width: 92, parent: city, depth: 2.1, name: "race")
        race.place(axle)
        probe = art.sprite(sheet, CGRect(x: 6, y: 795, width: 598, height: 295),
                           width: 146, parent: city, depth: 2.2, name: "gauge")
        probe.anchorPoint = CGPoint(x: 0.954, y: 0.074)
        lamp = art.light(BerthArt.cold, 88, 29, parent: city, depth: 2.3)
        indicator = art.light(BerthArt.cold, 49, 20, parent: city, depth: 2.4)
        indicator.place(396, 375)
        let shadow = art.light(.black, 280, 32, parent: city, depth: 1.5, shadow: true)
        shadow.place(402, 548)
        shadow.alpha = 0.81
    }

    func draw(_ state: BerthState, shift: DockShift, time: CGFloat) {
        let p = (shift.lineTime + 0.56).cycle(9.6)
        let reading = p.ramp(0.46, 0.54) - p.ramp(0.66, 0.73)
        let carriage = p.ramp(0.37, 0.48) - p.ramp(0.72, 0.87)
        let turns = p.ramp(0, 0.37) + p.ramp(0.87, 1)
        race.zRotation = -turns * 2 * .pi
        let tip = CGPoint(x: axle.x - 91 + 90 * carriage, y: axle.y - 63 + 20 * reading)
        probe.place(tip)
        lamp.place(tip)
        lamp.alpha = reading * min(1, shift.lineSpeed) * 0.78
        indicator.color = state.lineStopped ? .orange : BerthArt.cold
        indicator.alpha = state.lineStopped ? 0.38 : 0.32 + reading * 0.54
        tower.alpha = 0.15 + 0.72 * pow(max(0, cos(time * 1.55)), 10)
        shift.line(STLatch, phase: p, period: 9.6, mark: 0.54, gain: 0.22, pan: -0.46)
    }
}
