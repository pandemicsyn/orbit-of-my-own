import AVFoundation
import SpaceAudio

@MainActor
protocol SoundOutput: AnyObject {
    func update(_ mix: STMix)
    func play(_ cue: STCue, gain: Float, pan: Float)
    func clear()
}

/// A single producer on the main actor and a single consumer in the source
/// node. The node retains this owner until its last callback has returned.
final class SoundRenderer: @unchecked Sendable {
    private let mixer = STCreate()!

    deinit { STDestroy(mixer) }

    @MainActor func update(_ mix: STMix) { STSetMix(mixer, mix) }
    @MainActor func play(_ cue: STCue, gain: Float, pan: Float) { STPlay(mixer, cue, gain, pan) }
    @MainActor func clear() { STClearCues(mixer) }

    // Construct the render closure outside the main actor. No UI, dispatch,
    // locks or Swift collection allocation in the device callback.
    private func source(format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { [self] silent, _, count, buffers in
            let pair = UnsafeMutableAudioBufferListPointer(buffers)
            guard pair.count == 2, let left = pair[0].mData, let right = pair[1].mData else {
                return kAudio_ParamError
            }
            STRender(mixer, left.assumingMemoryBound(to: Float.self),
                     right.assumingMemoryBound(to: Float.self), count)
            silent.pointee = false
            return noErr
        }
    }

    @MainActor func attach(to engine: AVAudioEngine) {
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(STSampleRate), channels: 2)!
        let node = source(format: format)
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }
}

extension STMix {
    var hasBed: Bool { master > 0 && space != STSilence && (ambience > 0 || music > 0) }
}

/// Own the device only while audible. Leave a short tail for confirmation
/// tones in paused menus, then release the audio session.
@MainActor
final class NativeSoundOutput: NSObject, SoundOutput {
    private var engine: AVAudioEngine?
    private var renderer: SoundRenderer?
    private var mix = STMix()
    private var preparing = false
    private var interrupted = false
    private var sleepTask: Task<Void, Never>?
    private var pending: (cue: STCue, gain: Float, pan: Float, time: ContinuousClock.Instant)?
    #if os(iOS)
    private let session = AVAudioSession.sharedInstance()
    private var sessionActive = false
    #endif

    override init() {
        super.init()
        #if os(iOS)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interruption(_:)),
                           name: AVAudioSession.interruptionNotification, object: session)
        center.addObserver(self, selector: #selector(resetServices),
                           name: AVAudioSession.mediaServicesWereResetNotification, object: session)
        #endif
    }

    func update(_ mix: STMix) {
        let wasEnabled = self.mix.master > 0
        self.mix = mix
        renderer?.update(mix)
        if mix.master <= 0 {
            if wasEnabled { clear() }
            sleepAfter(.milliseconds(180))
        } else if renderer == nil {
            prepare()
        } else if mix.hasBed {
            start()
        } else {
            sleepAfter(.seconds(3))
        }
    }

    func play(_ cue: STCue, gain: Float, pan: Float) {
        guard mix.master > 0, !interrupted else { return }
        guard let renderer else {
            if pending?.cue != STSummary { pending = (cue, gain, pan, .now) }
            prepare()
            return
        }
        start()
        guard engine?.isRunning == true else { return }
        renderer.play(cue, gain: gain, pan: pan)
        if !mix.hasBed { sleepAfter(.seconds(3)) }
    }

    func clear() {
        pending = nil
        renderer?.clear()
    }

    private func prepare() {
        guard !preparing else { return }
        preparing = true
        Task { [weak self] in
            let audio = await Task.detached(priority: .userInitiated) { SoundRenderer() }.value
            guard let self else { return }
            preparing = false
            renderer = audio
            update(mix)
            if let key = pending {
                pending = nil
                let expiry: Duration = key.cue == STSummary ? .seconds(3) : .milliseconds(300)
                if key.time.duration(to: .now) < expiry {
                    play(key.cue, gain: key.gain, pan: key.pan)
                }
            }
        }
    }

    private func start() {
        guard !interrupted, let renderer else { return }
        sleepTask?.cancel()
        sleepTask = nil
        guard engine?.isRunning != true else { return }
        do {
            #if os(iOS)
            if !sessionActive {
                // Ambient coexists with a podcast or another music player
                // and honors the device's silent mode.
                try session.setCategory(.ambient, mode: .default)
                try session.setActive(true)
                sessionActive = true
            }
            #endif
            if engine == nil {
                let graph = AVAudioEngine()
                renderer.attach(to: graph)
                engine = graph
                NotificationCenter.default.addObserver(self, selector: #selector(configurationChanged(_:)),
                                                       name: .AVAudioEngineConfigurationChange, object: graph)
            }
            try engine?.start()
        } catch {
            // Output can temporarily disappear during a route change. Keep
            // the simulation live and retry at the next focus or interaction.
            stop()
        }
    }

    private func sleepAfter(_ delay: Duration) {
        guard engine != nil else { return }
        sleepTask?.cancel()
        sleepTask = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.stop()
        }
    }

    private func stop() {
        sleepTask?.cancel()
        sleepTask = nil
        clear()
        if let engine {
            NotificationCenter.default.removeObserver(self, name: .AVAudioEngineConfigurationChange, object: engine)
            engine.stop()
            self.engine = nil
        }
        #if os(iOS)
        if sessionActive {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            sessionActive = false
        }
        #endif
    }

    @objc nonisolated private func configurationChanged(_ note: Notification) {
        guard let graph = note.object as? AVAudioEngine else { return }
        let id = ObjectIdentifier(graph)
        Task { @MainActor [weak self] in
            guard let self, let engine, ObjectIdentifier(engine) == id, !engine.isRunning else { return }
            stop()
            if mix.hasBed { start() }
        }
    }

    #if os(iOS)
    @objc nonisolated private func interruption(_ note: Notification) {
        let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            if type == AVAudioSession.InterruptionType.began.rawValue {
                interrupted = true
                sessionActive = false
                stop()
            } else if type == AVAudioSession.InterruptionType.ended.rawValue {
                interrupted = false
                if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume), mix.hasBed {
                    start()
                }
            }
        }
    }

    @objc nonisolated private func resetServices() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            interrupted = false
            sessionActive = false
            stop()
            if mix.hasBed { start() }
        }
    }
    #endif
}
