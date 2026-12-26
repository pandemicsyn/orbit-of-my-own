import Foundation
import SpaceAudio
import Testing

private let rate = Int(STSampleRate)
// Steady room tone at the default ambience setting, after the dock fades in.
private let portAmbienceDBFS = -44.0 ... -36.0

private final class Synth {
    let handle: OpaquePointer
    init(recordings: [Int16] = []) {
        handle = recordings.withUnsafeBufferPointer {
            STCreateWithRecordings($0.baseAddress, UInt32($0.count))!
        }
    }
    var mix = STMix(space: STPacket, master: 1, ambience: 0.6, effects: 0.52, signals: 0.64,
                    music: 0, airflow: 0.56, machinery: true, cabinTones: true, voices: 0.6, chatter: 0.22, narration: 0.54)
    deinit { STDestroy(handle) }

    func render(_ count: Int, block: Int = 480) -> Stereo {
        STSetMix(handle, mix)
        var samples = Stereo(count)
        samples.left.withUnsafeMutableBufferPointer { l in
            samples.right.withUnsafeMutableBufferPointer { r in
                for offset in stride(from: 0, to: count, by: block) {
                    STRender(handle, l.baseAddress! + offset, r.baseAddress! + offset,
                             UInt32(min(block, count - offset)))
                }
            }
        }
        return samples
    }
}

private struct Stereo: Equatable {
    var left, right: [Float]
    init(_ count: Int) {
        left = .init(repeating: 0, count: count)
        right = left
    }
    var peak: Float { max(left.lazy.map(abs).max() ?? 0, right.lazy.map(abs).max() ?? 0) }
    var rms: Double { sqrt(left.reduce(0.0) { $0 + Double($1 * $1) } / Double(left.count)) }
}

struct SpaceAudioTests {
    @Test func hardwareBufferLengthDoesNotChangeTheSound() {
        let a = Synth(), b = Synth()
        a.mix.music = 0.5
        b.mix = a.mix
        for space in [STCeres, STPacket, STHeavy, STArcadia] {
            a.mix.space = space
            b.mix.space = space
            #expect(STPlay(a.handle, STKey, 1, 0))
            #expect(STPlay(b.handle, STKey, 1, 0))
            let same = a.render(rate / 2, block: 127) == b.render(rate / 2, block: 1024)
            #expect(same)
        }
    }

    @Test func everySpaceHasItsOwnSoundWithoutMusic() {
        let all = [STCeres, STArcadia, STGateway, STAerostat, STHelios, STFreeport, STQuietWorks, STStillwater, STFarSound,
                   STPacket, STFreight, STHeavy, STTanker, STLiner, STCourier, STColdChain, STMedium, STCarrier,
                   STTwoSeat, STTouring, STOpenFrame, STShuttle, STJumper, STGasCarrier, STGasDepot,
                   STExpress, STLineFreight, STDiplomatic]
        #expect(all.count == Int(STSpaceCount.rawValue) - 1)
        var signatures = Set<[Float]>()
        for space in all {
            let s = Synth()
            s.mix.space = space
            let audio = s.render(rate * 2)
            if space.rawValue < STPacket.rawValue {
                let working = s.render(rate)
                #expect(portAmbienceDBFS.contains(20 * log10(working.rms)))
                s.mix.machinery = false
                let idle = s.render(rate)
                #expect(portAmbienceDBFS.contains(20 * log10(idle.rms)))
            } else {
                #expect(audio.rms > 0.01)
            }
            #expect(audio.peak < 0.48)
            #expect(audio.left != audio.right)
            signatures.insert(Array(audio.left.suffix(24)))
        }
        #expect(signatures.count == all.count)
    }

    @Test func quieterPortAmbiencePreservesCargoHandlingVolume() {
        let dock = Synth(), room = Synth(), hoist = Synth()
        dock.mix.space = STCeres
        room.mix.space = STCeres
        hoist.mix.space = STSilence
        for s in [dock, room, hoist] { _ = s.render(rate * 2) }
        #expect(STPlay(dock.handle, STHoist, 0.6, 0))
        #expect(STPlay(hoist.handle, STHoist, 0.6, 0))
        let combined = dock.render(rate), background = room.render(rate), isolated = hoist.render(rate)
        #expect(isolated.peak > 0)
        // Subtract an identical room to recover the sound of the hoist.
        let matches = combined.left.indices.allSatisfy { i in
            abs(combined.left[i] - background.left[i] - isolated.left[i]) < 0.000001 &&
                abs(combined.right[i] - background.right[i] - isolated.right[i]) < 0.000001
        }
        #expect(matches)
    }

    @Test func mutePauseAndPreviewCancellationSilenceTheRender() {
        let s = Synth()
        s.mix.music = 0.7
        _ = s.render(rate)
        #expect(STPlay(s.handle, STDeparture, 1, 0))
        s.mix.space = STSilence
        s.mix.machinery = false
        _ = s.render(rate)
        #expect(s.render(rate / 2).peak == 0)
        #expect(STPlay(s.handle, STCeresCall, 1, 0))
        STClearCues(s.handle)
        #expect(s.render(rate).peak == 0)
        #expect(STPlay(s.handle, STStopped, 1, 0))
        #expect(s.render(rate / 8).peak > 0.03)
        s.mix.master = 0
        _ = s.render(rate / 3)
        #expect(s.render(rate).peak == 0)
        s.mix.master = 1
        #expect(s.render(rate).peak == 0)
    }

    @Test func allOneShotsAreDistinctAndUseTheRightChannel() {
        var signatures = Set<[Float]>()
        for raw in 0..<STCueCount.rawValue {
            let cue = STCue(rawValue: raw)
            let s = Synth()
            s.mix.space = STSilence
            // An engine launch is deliberately retired outside a cabin.
            if cue == STDeparture { s.mix.space = STPacket; s.mix.ambience = 0 }
            #expect(STPlay(s.handle, cue, 1, 0))
            let data = s.render(rate)
            #expect(data.peak > 0.003 && data.peak < 0.85)
            signatures.insert(stride(from: 0, to: rate, by: 97).map { data.left[$0] })

            if raw >= STHoist.rawValue { s.mix.ambience = 0 }
            else if raw >= STPrice.rawValue { s.mix.signals = 0 }
            else { s.mix.effects = 0 }
            STClearCues(s.handle)
            _ = s.render(rate / 3)
            #expect(STPlay(s.handle, cue, 1, 0))
            #expect(s.render(rate).peak == 0)
        }
        #expect(signatures.count == Int(STCueCount.rawValue))
    }

    @Test func cabinHasLowDriveAndNoBroadbandHissEvenAtFullAirflow() {
        for raw in STPacket.rawValue..<STSpaceCount.rawValue {
            for balance: Float in [0, 0.56, 1] {
                let s = Synth()
                s.mix.space = STSpace(rawValue: raw)
                s.mix.airflow = balance
                let samples = s.render(rate * 2).left.suffix(rate / 2)
                // First differences strongly weight hiss and are independent
                // of the volume. Also check that the low end is still there.
                var power = 0.0, differences = 0.0
                var previous = Double(samples.first!)
                for sample in samples {
                    let x = Double(sample)
                    power += x * x
                    differences += (x - previous) * (x - previous)
                    previous = x
                }
                #expect(power / Double(samples.count) > 0.0004)
                #expect(differences < 0.004 * power)
            }
        }
    }

    @Test func consoleGesturesCutOffCleanlyWithoutRinging() {
        let s = Synth()
        s.mix.space = STSilence
        for raw in STKey.rawValue..<STHoist.rawValue {
            let cue = STCue(rawValue: raw)
            if cue == STDeparture || cue == STDocking { continue }
            let limit: Int
            switch cue {
            case STKey, STSelect: limit = 70
            case STOpen, STClose, STTrade, STConfirm: limit = 160
            case _ where raw >= STCeresCall.rawValue: limit = 1_100 // Includes 640 ms radio delay.
            default: limit = 380
            }
            #expect(STPlay(s.handle, cue, 1, 0))
            let gesture = s.render(limit * rate / 1_000)
            #expect(gesture.peak > 0.04)
            #expect(s.render(rate / 4).peak == 0)
        }
    }

    @Test func idleBleepsAreSparseQuietAndIndependentOfBufferSize() {
        let cabin = Synth(), other = Synth(), plain = Synth()
        plain.mix.cabinTones = false
        var first = [Int]()
        var peak: Float = 0
        var end = -rate
        // Subtract the identical continuous room to isolate the instruments.
        for second in 0..<65 {
            let a = cabin.render(rate, block: 127)
            let b = other.render(rate, block: 1024)
            let same = a == b
            #expect(same)
            let base = plain.render(rate)
            for i in a.left.indices where a.left[i] != base.left[i] {
                let frame = second * rate + i
                if frame - end > rate / 2 { first.append(frame) }
                end = frame
                peak = max(peak, abs(a.left[i] - base.left[i]), abs(a.right[i] - base.right[i]))
            }
        }
        #expect((2...3).contains(first.count))
        #expect((7 * rate...15 * rate).contains(first.first ?? 0))
        for (a, b) in zip(first, first.dropFirst()) {
            #expect((21 * rate...46 * rate).contains(b - a))
        }
        #expect(peak > 0.01 && peak < 0.05)
    }

    @Test func idleBleepsYieldToAlertsAndStopOutsideTheCabin() {
        let cabin = Synth(), plain = Synth()
        plain.mix.cabinTones = false
        func identical(seconds: Int) -> Bool {
            for _ in 0..<seconds {
                if cabin.render(rate) != plain.render(rate) { return false }
            }
            return true
        }
        #expect(identical(seconds: 6))
        // Cover the whole first 7–15 second window with price alerts.
        for _ in 0..<5 {
            #expect(STPlay(cabin.handle, STPrice, 1, 0))
            #expect(STPlay(plain.handle, STPrice, 1, 0))
            #expect(identical(seconds: 2))
        }
        for s in [cabin, plain] { s.mix.space = STCeres }
        #expect(identical(seconds: 16))
        for s in [cabin, plain] { s.mix.space = STLiner; s.mix.effects = 0 }
        #expect(identical(seconds: 16))
        for s in [cabin, plain] { s.mix.effects = 1; s.mix.ambience = 0 }
        #expect(identical(seconds: 16))
    }

    @Test func busyConsoleAndChangingRoutesStayBounded() {
        let s = Synth()
        s.mix.effects = 1
        s.mix.signals = 1
        s.mix.ambience = 1
        s.mix.music = 1
        var dropped = false
        for i in 0..<150 {
            if !STPlay(s.handle, STDocking, 2, Float(i % 3) - 1) { dropped = true }
        }
        #expect(dropped)
        #expect(!STPlay(s.handle, STCueCount, 1, 0))
        #expect(!STPlay(s.handle, STTrade, 1, .nan))
        #expect(!STPlay(s.handle, STTrade, .infinity, 0))
        for i in 0..<8 {
            s.mix.space = [STLiner, STCeres, STFreeport, STPacket][i % 4]
            s.mix.airflow = i == 3 ? .nan : Float(i)
            let audio = s.render(rate / 3)
            #expect(audio.peak <= 0.881)
            #expect(audio.rms.isFinite)
        }
    }
    // Opt in to the long run in Release. Keep only one second of audio
    // resident, the same memory bound for short or overnight listening.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPACE_TRADER_SOUND_SWEEP"] == "1"))
    func halfHourInEveryCabinAndAtEveryStation() {
        for raw in STCeres.rawValue..<STSpaceCount.rawValue {
            let s = Synth()
            s.mix.space = STSpace(rawValue: raw)
            var low = 1.0, high = 0.0, peak = 0.0, mono = 0.0, sum = 0.0, dc = 0.0
            for second in 0..<1_800 {
                let audio = s.render(rate)
                var power = 0.0
                for frame in audio.left.indices {
                    let l = Double(audio.left[frame]), r = Double(audio.right[frame])
                    power += (l * l + r * r) / 2
                    mono += (l + r) * (l + r) / 4
                    peak = max(peak, abs(l), abs(r))
                    dc += l + r
                }
                sum += power
                if second >= 2 {
                    high = max(high, power / Double(rate))
                    low = min(low, power / Double(rate))
                }
            }
            let variation = 10 * log10(high / low)
            let loss = 10 * log10(mono / sum)
            print("Space \(raw) | peak \(20 * log10(peak)) dBFS | 1 s range \(variation) dB | mono \(loss) dB")
            #expect(sum.isFinite)
            if raw < STPacket.rawValue {
                #expect(portAmbienceDBFS.contains(10 * log10(low)))
                #expect(portAmbienceDBFS.contains(10 * log10(high)))
            } else {
                #expect(low > 0.0001)
            }
            #expect(peak < 0.5)
            #expect(variation < 3.5)
            #expect(loss > -1.1)
            #expect(abs(dc) / Double(rate * 3_600) < 0.0001)
        }
    }
}

extension SpaceAudioTests {
    @Test func recordingSpansAreCheckedBeforeTheyEnterTheAudioThread() {
        let synth = Synth(recordings: [0, 500, -700, 1024])
        var clip = STRecording(first: 1, count: 3, bus: STAnnouncement, gain: 0.5,
                               pan: 0, delaySeconds: 0, distant: false)
        #expect(STPlayRecording(synth.handle, clip))
        let empty = Synth()
        #expect(!STPlayRecording(empty.handle, clip))
        clip.first = .max
        #expect(!STPlayRecording(synth.handle, clip))
        clip.first = 0
        clip.count = .max
        #expect(!STPlayRecording(synth.handle, clip))
        clip.count = 0
        #expect(!STPlayRecording(synth.handle, clip))
        clip.count = 1
        clip.gain = .infinity
        #expect(!STPlayRecording(synth.handle, clip))
        clip.gain = 1
        clip.delaySeconds = .nan
        #expect(!STPlayRecording(synth.handle, clip))
    }

    @Test func receiverIsSampleTimedAndDoesNotLeakAcrossFocusOrBusChanges() {
        let pcm = (0..<24_000).map { Int16(8_000 * sin(Double($0) * 0.2)) }
        let speech = STRecording(first: 0, count: 24_000, bus: STAnnouncement, gain: 1,
                                 pan: 0.2, delaySeconds: 0.25, distant: false)
        func fresh() -> Synth {
            let synth = Synth(recordings: pcm)
            synth.mix.ambience = 0
            synth.mix.effects = 0
            return synth
        }
        let a = fresh(), b = fresh()
        #expect(STPlayRecording(a.handle, speech))
        #expect(STPlayRecording(b.handle, speech))
        let x = a.render(rate, block: 127), y = b.render(rate, block: 512)
        #expect(x == y)
        #expect(x.left.prefix(rate / 4).allSatisfy { $0 == 0 })
        #expect(x.rms > 0.04)
        STStopRecordings(a.handle)
        #expect(a.render(600).left.suffix(80).allSatisfy { $0 == 0 })
        #expect(STPlayRecording(a.handle, speech))
        STClearCues(a.handle)
        #expect(a.render(rate).peak == 0)
        var background = speech
        background.bus = STTraffic
        background.distant = true
        let c = fresh()
        c.mix.chatter = 0
        #expect(STPlayRecording(c.handle, background))
        #expect(c.render(rate).peak == 0)
        c.mix.chatter = 0.25
        #expect(STPlayRecording(c.handle, background))
        #expect(c.render(rate).rms > 0.005)
        c.mix.chatter = 0
        #expect(c.render(600).left.suffix(80).allSatisfy { $0 == 0 })

        // The narrator has an independent fader on the same receiver.
        var lesson = speech
        lesson.bus = STNarration
        let d = fresh()
        d.mix.voices = 0
        d.mix.chatter = 0
        #expect(STPlayRecording(d.handle, lesson))
        #expect(d.render(rate).rms > 0.03)
        d.mix.narration = 0
        #expect(d.render(600).left.suffix(80).allSatisfy { $0 == 0 })
        d.mix.voices = 0.6
        #expect(STPlayRecording(d.handle, lesson))
        #expect(d.render(rate).peak == 0)
        #expect(STPlayRecording(d.handle, speech))
        #expect(d.render(rate).rms > 0.04)
    }
}
