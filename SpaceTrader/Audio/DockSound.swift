import GameContent
import SpaceAudio
import SwiftUI

extension EnvironmentValues {
    // Only the working berth opts in. The registry, remote dealers and
    // decorative views of the same port never receive a sound connection.
    @Entry var dockSound: DockSound?
}

extension ConsoleSound {
    func dock(at port: PortInterior?) -> DockSound? {
        guard let window, let port else { return nil }
        return DockSound { cue, gain, pan in
            GameSound.shared.work(cue, at: port, window: window, gain: gain, pan: pan)
        }
    }
}

/// Match physical work to the local SpriteKit clock. Testing the interval
/// rather than the frame number also handles a dropped frame or a resize.
struct DockSound: Sendable {
    let play: @MainActor @Sendable (STCue, Float, Float) -> Void

    @MainActor
    func lift(_ task: CargoLift, from: CGFloat, to: CGFloat) {
        func crosses(_ mark: CGFloat) -> Bool { from < mark && mark <= to }
        if crosses(0.09) { play(STHoist, 0.60, 0.21) }
        if task.bulk {
            for (index, bin) in task.bins.enumerated() {
                if crosses(2.12 + 1.75 * CGFloat(index)) { play(STOre, 0.58, Float(bin - 1) * 0.25) }
            }
        } else {
            if crosses(task.parcelTime(1.04)) { play(STLatch, 0.40, 0.40) }
            if crosses(task.parcelTime(4.12)) { play(STLatch, 0.66, 0.04) }
        }
    }

    @MainActor
    func service(fitting: Bool, from: CGFloat, to: CGFloat) {
        if from < 1.44 && to >= 1.44 { play(fitting ? STFit : STPump, 0.62, 0.32) }
    }
}

extension DockShift {
    /// Phase is measured in turns just like the drawing. Zero motion
    /// (including extra draws at the same instant) never crosses a mark.
    private func crossed(_ mark: CGFloat, phase: CGFloat, period: CGFloat, delta: CGFloat) -> Bool {
        guard delta > 0 else { return false }
        let distance = phase - mark
        return (distance < 0 ? distance + 1 : distance) * period < delta
    }

    @MainActor
    func train(phase: CGFloat, period: CGFloat, travel: CGFloat) {
        // The rail clip already moves from left to right over three seconds.
        if let sound, crossed((travel * 0.5 - 1.52) / period, phase: phase, period: period, delta: railStep) {
            sound.play(STRail, 0.32, 0)
        }
    }

    @MainActor
    func line(_ cue: STCue, phase: CGFloat, period: CGFloat, mark: CGFloat,
              gain: Float, pan: Float, wallTime: Bool = false) {
        if let sound, lineMoving,
           crossed(mark, phase: phase, period: period, delta: wallTime ? stepTime : lineStep) {
            sound.play(cue, gain, pan)
        }
    }
}
