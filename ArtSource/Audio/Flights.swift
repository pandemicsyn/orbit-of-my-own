// Offline listening pass. Use the shipping decoder, channel gains and native
// stereo renderer. This command never starts an AVAudioEngine or a game save.
import AVFoundation
import SpaceAudio

@main
private final class Flight {
    private let library: RadioLibrary
    private let mixer: OpaquePointer
    private let file: AVAudioFile
    private let pcm: AVAudioPCMBuffer
    private var mix = STMix(space: STSilence, master: 1, ambience: 0.60, effects: 0.52, signals: 0.64,
                            music: 0, airflow: 0.56, machinery: false, cabinTones: true, voices: 0.52, chatter: 0.20, narration: 0.54)
    private var position = 0

    private init(_ name: String, library: RadioLibrary, folder: URL) throws {
        let url = folder.appendingPathComponent(name + ".wav")
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: STSampleRate,
            AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false
        ])
        pcm = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 512)!
        self.library = library
        mixer = library.makeMixer()
        print(url.path)
    }

    deinit { STDestroy(mixer) }

    private func until(_ seconds: Double) throws {
        let end = Int((Double(STSampleRate) * seconds).rounded())
        precondition(position <= end)
        STSetMix(mixer, mix)
        while position < end {
            pcm.frameLength = min(pcm.frameCapacity, UInt32(end - position))
            let channels = pcm.floatChannelData!
            STRender(mixer, channels[0], channels[1], pcm.frameLength)
            try file.write(from: pcm)
            position += Int(pcm.frameLength)
        }
    }

    private func cue(_ id: STCue) { precondition(STPlay(mixer, id, 1, 0)) }

    private func play(_ id: String, delay: Double = 0, pan: Float = 0, distant: Bool = false) {
        guard let clip = library.clips[id] else { fatalError("Missing \(id)") }
        let background = id.hasPrefix("traffic.") || id.hasPrefix("wire.")
        let sound = id.hasPrefix("fx.") ? RadioPlayback.fixture(clip)
            : RadioPlayback.voice(clip, delay: delay, background: background, distant: distant, pan: pan)
        precondition(STPlayRecording(mixer, sound.recording), "Cannot play \(id)")
    }

    private func dock(_ space: STSpace, _ call: STCue, line: String? = nil) {
        STStopRecordings(mixer)
        mix.space = space
        cue(STDocking)
        cue(call)
        if let line { play(line, delay: 1.04) }
    }

    private func finish(_ seconds: Double) throws {
        try until(seconds - 0.25)
        mix.space = STSilence
        try until(seconds - 0.1)
        mix.master = 0
        try until(seconds)
    }

    static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "build/Sound")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bank = RadioLibrary(directory: URL(fileURLWithPath: "SpaceTrader/Audio/Radio"))
        do {
            let t = try Flight("Mining-One-to-Arcadia", library: bank, folder: folder)
            t.mix.space = STCeres
            try t.until(1)
            t.cue(STTrade)
            try t.until(3)
            t.mix.space = STPacket
            t.cue(STDeparture)
            t.play("fx.latch")
            t.play("depart.ceres.1", delay: 0.44)
            try t.until(14)
            t.play("fx.tiedown")
            try t.until(19)
            t.play("traffic.belt.1", pan: -0.13)
            try t.until(22.5)
            t.play("traffic.belt.2", pan: 0.12, distant: true)
            try t.until(63)
            t.play("traffic.deep.6", pan: 0.08, distant: true)
            try t.until(89)
            t.dock(STArcadia, STArcadiaCall, line: "arrive.arcadia.1")
            try t.finish(98)
        }
        do {
            let t = try Flight("Starliner", library: bank, folder: folder)
            t.mix.space = STGateway
            try t.until(2)
            t.mix.space = STLiner
            t.cue(STDeparture)
            t.play("fx.aisle")
            t.play("liner.3", delay: 0.44)
            try t.until(11)
            t.play("fx.murmur")
            try t.until(32)
            t.play("liner.11")
            try t.until(42)
            t.dock(STArcadia, STArcadiaCall)
            try t.finish(46)
        }
        // Audition every lesson at the shipping gain against a real room
        // or cabin. Follow the bank order and leave space between lines.
        do {
            let t = try Flight("Captains-Notes", library: bank, folder: folder)
            let lessons = bank.clips.values.filter { $0.id.hasPrefix("guide.") }.sorted { $0.first < $1.first }
            precondition(!lessons.isEmpty)
            var clock = 0.8
            t.mix.space = STCeres
            for lesson in lessons {
                if lesson.id == "guide.time" { t.mix.space = STPacket }
                if lesson.id == "guide.arrival" { t.mix.space = STArcadia }
                try t.until(clock)
                t.play(lesson.id)
                clock += lesson.duration + 0.9
                try t.until(clock - 0.6)
            }
            try t.finish(clock)
        }
        // Condensed comparison with short gaps to check voice levels.
        do {
            let t = try Flight("Radio-Sampler", library: bank, folder: folder)
            t.mix.space = STGasCarrier
            try t.until(0.55)
            t.cue(STDeparture)
            t.play("fx.jaw")
            t.play("depart.farSound.1", delay: 0.44)
            try t.until(7)
            t.play("traffic.outer.1", pan: -0.14)
            try t.until(11.5)
            t.play("traffic.outer.2", pan: 0.12, distant: true)
            try t.until(15)
            t.play("fx.tank")
            t.play("wire.stormX")
            try t.until(20)
            t.mix.space = STTwoSeat
            t.play("guest.0")
            try t.until(25)
            t.mix.space = STLiner
            t.play("liner.2", delay: 0.44)
            try t.until(32)
            t.dock(STCeres, STCeresCall, line: "story.repaired")
            try t.finish(40)
        }
    }
}
