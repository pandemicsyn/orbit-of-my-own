import AVFoundation
import SpaceAudio

/// Source-frame ranges in the shipped mono track. A caption and its audio
/// always come from the same performance, even on repeat visits.
struct RadioClip: Decodable, Equatable, Sendable, Identifiable {
    let id: String
    let text: String
    let speaker: String
    let first: UInt32
    let count: UInt32
    var duration: Double { Double(count) / Double(STRecordingRate) }
}

struct RadioPlayback {
    let clip: RadioClip
    let bus: STRecordingBus
    var gain: Float = 0.78
    var pan: Float = 0
    var delay: Double = 0
    var distant = false

    static func voice(_ clip: RadioClip, delay: Double = 0, background: Bool = false,
                      distant: Bool = false, pan: Float = 0) -> Self {
        Self(clip: clip, bus: clip.id.hasPrefix("guide.") ? STNarration : background ? STTraffic : STAnnouncement,
             gain: background ? (distant ? 0.44 : 0.57) : 0.78,
             pan: pan, delay: delay, distant: distant)
    }

    static func fixture(_ clip: RadioClip) -> Self {
        let gain: Float = switch clip.id {
        case "fx.aisle": 0.18
        case "fx.murmur": 0.11
        case "fx.tank", "fx.tiedown": 0.19
        default: 0.32
        }
        return Self(clip: clip, bus: STFixture, gain: gain, pan: 0.1)
    }

    var recording: STRecording {
        STRecording(first: clip.first, count: clip.count, bus: bus, gain: gain,
                    pan: pan, delaySeconds: Float(delay), distant: distant)
    }

    var duration: Double { delay + clip.duration }
}

struct RadioLibrary: Sendable {
    static let shared = RadioLibrary(bundle: .main)
    let clips: [String: RadioClip]
    let audioURL: URL?

    init(bundle: Bundle) {
        self.init(directory: bundle.resourceURL?.appendingPathComponent("Radio"))
    }

    init(directory: URL?) {
        guard let url = directory?.appendingPathComponent("Receiver.m4a"),
              FileManager.default.fileExists(atPath: url.path),
              let index = directory?.appendingPathComponent("Receiver.json"),
              let data = try? Data(contentsOf: index),
              let entries = try? JSONDecoder().decode([RadioClip].self, from: data),
              !entries.isEmpty,
              entries.allSatisfy({ $0.count > 0 && $0.count <= STRecordingRate * 30 }),
              Set(entries.map(\.id)).count == entries.count else {
            clips = [:]
            audioURL = nil
            return
        }
        audioURL = url
        clips = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
    }

    // Called on the preparation worker. The PCM buffer is transient. Only the
    // immutable 16-bit bank remains in the mixer when the device starts.
    func makeMixer() -> OpaquePointer {
        guard let audioURL,
              let file = try? AVAudioFile(forReading: audioURL, commonFormat: .pcmFormatInt16, interleaved: false),
              file.processingFormat.sampleRate == Double(STRecordingRate),
              file.processingFormat.channelCount == 1,
              file.length > 0, file.length < Int64(STRecordingRate) * 1_800,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                             frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil,
              let channel = buffer.int16ChannelData?.pointee,
              clips.values.allSatisfy({ $0.count > 0 && UInt64($0.first) + UInt64($0.count) <= buffer.frameLength })
        else { return STCreate()! }
        return STCreateWithRecordings(channel, buffer.frameLength)!
    }
}
