import Foundation
import GameContent
import GameCore
import Observation
import SpaceAudio

struct SoundSettings: Codable, Equatable {
    var muted = false
    var quiet = false
    var ambience: Float = 0.60
    var effects: Float = 0.52
    var alerts: Float = 0.64
    var music: Float = 0
    var airflow: Float = 0.56

    // Older saved mixes have no preference. Preserve their mute and levels.
    private var cabinTonePreference: Bool?
    var cabinTones: Bool {
        get { cabinTonePreference ?? true }
        set { cabinTonePreference = newValue }
    }

    private static let key = "spaceTrader.sound.v1"

    static func load(_ defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(Self.self, from: data),
              [saved.ambience, saved.effects, saved.alerts, saved.music, saved.airflow]
                .allSatisfy({ (0...1).contains($0) }) else { return Self() }
        return saved
    }

    func save(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    func mix(for scene: SoundScene?, preview: Bool) -> STMix {
        guard let scene, !muted else { return STMix() }
        let space = preview ? scene.cabin : scene.paused ? STSilence : scene.space
        return STMix(space: space, master: 1, ambience: ambience, effects: quiet ? 0 : effects,
                     signals: quiet ? 0 : alerts, music: quiet ? 0 : music, airflow: airflow,
                     machinery: !quiet && !preview && scene.working,
                     cabinTones: cabinTones && !quiet)
    }
}

/// Sound belongs to the foreground captain. All windows share one mix and
/// one device. Only the window in focus can emit UI or berth gestures.
@MainActor
@Observable
final class GameSound {
    #if SILENT_PREVIEW
    // Capture and test hosts never acquire the audio device. The player's
    // mixer preferences and the injected outputs in sound tests stay intact.
    private final class SilentOutput: SoundOutput {
        func update(_ mix: STMix) {}
        func play(_ cue: STCue, gain: Float, pan: Float) {}
        func clear() {}
    }
    static let shared = GameSound(output: SilentOutput(), defaults: .standard)
    #else
    static let shared = GameSound(output: NativeSoundOutput(), defaults: .standard)
    #endif
    private let output: any SoundOutput
    private let defaults: UserDefaults
    @ObservationIgnored private weak var store: GameStore?
    @ObservationIgnored private var window: UUID?
    @ObservationIgnored private var lastPlayed: [UInt32: ContinuousClock.Instant] = [:]
    private(set) var previewing = false
    private(set) var scene: SoundScene?
    var settings: SoundSettings {
        didSet {
            guard settings != oldValue else { return }
            if settings.muted { previewing = false }
            if settings.muted != oldValue.muted || settings.quiet != oldValue.quiet {
                output.clear()
            }
            settings.save(defaults)
            update()
        }
    }

    init(output: any SoundOutput, defaults: UserDefaults) {
        self.output = output
        self.defaults = defaults
        settings = .load(defaults)
    }

    func focus(_ store: GameStore, window id: UUID) {
        if window != id || self.store !== store {
            self.store?.sound = nil
            previewing = false
            lastPlayed.removeAll(keepingCapacity: true)
            output.clear()
            self.store = store
            window = id
            store.sound = self
        }
        restore(store)
    }

    func release(window id: UUID) {
        guard window == id else { return }
        store?.sound = nil
        store = nil
        window = nil
        scene = nil
        previewing = false
        output.clear()
        update()
    }

    func restore(_ store: GameStore) {
        scene = SoundScene(store.state, store.catalog)
        update()
        if store.pendingSoundSummary {
            store.pendingSoundSummary = false
            emit(STSummary)
        }
    }

    func preview(_ enabled: Bool, window id: UUID) {
        guard window == id, !settings.muted, previewing != enabled else { return }
        previewing = enabled
        update()
    }

    func gesture(_ cue: STCue, window id: UUID) {
        guard window == id else { return }
        emit(cue)
    }

    // Auditioning an alert never consumes a real alert's rate limit.
    func audition(_ cue: STCue, window id: UUID) {
        guard window == id, !settings.muted, !settings.quiet,
              (cue == STTrade ? settings.effects : settings.alerts) > 0 else { return }
        output.play(cue, gain: 1, pan: 0)
    }

    func work(_ cue: STCue, at port: PortInterior, window id: UUID, gain: Float, pan: Float) {
        guard window == id, !previewing, scene?.port == port, scene?.working == true else { return }
        emit(cue, gain: gain, pan: pan)
    }

    func consume(from old: GameState, to change: CommandTransition, catalog: GameCatalog) {
        if change.result.wasAccepted {
            let next = SoundScene(change.state, catalog)
            if next != scene {
                if next.paused && !old.isPaused { output.clear() }
                if scene?.space != next.space || scene?.paused != next.paused { previewing = false }
                scene = next
                update()
            }
        }
        guard !settings.muted, !settings.quiet else { return }
        for cue in SoundScene.cues(from: old, to: change, catalog: catalog) { emit(cue) }
    }

    private func update() {
        output.update(settings.mix(for: scene, preview: previewing))
    }

    private func emit(_ cue: STCue, gain: Float = 1, pan: Float = 0) {
        guard scene != nil, !settings.muted, !settings.quiet else { return }
        if cue.rawValue >= STHoist.rawValue {
            guard settings.ambience > 0 else { return }
        } else if cue.rawValue >= STPrice.rawValue {
            guard settings.alerts > 0 else { return }
        } else if settings.effects == 0 { return }

        // Real-time rate limits keep fast-forward, rapid key presses and
        // multi-field changes from producing a flurry of near-identical tones.
        let interval: Duration
        switch cue {
        case STWire: interval = .seconds(45)
        case STMessage, STPrice: interval = .seconds(3)
        case STSelect, STKey: interval = .milliseconds(85)
        default: interval = .milliseconds(40)
        }
        let now = ContinuousClock.now
        if let last = lastPlayed[cue.rawValue], last.duration(to: now) < interval { return }
        lastPlayed[cue.rawValue] = now
        output.play(cue, gain: gain, pan: pan)
    }
}
