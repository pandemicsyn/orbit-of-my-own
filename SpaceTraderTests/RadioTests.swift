import AVFoundation
import GameContent
import GameCore
import GamePersistence
import SpaceAudio
import Testing
@testable import SpaceTrader

@MainActor
struct RadioTests {
    private let clock = SoundClock()
    private let output = SoundLog()
    private let window = UUID()
    private let ceres = StationID(rawValue: "station.ceres-mining-one")
    private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
    private var suite: String { "RadioTests." + window.uuidString }

    private func game(_ scenario: GameScenario = GameContent.coreLoop, speed: Int64? = nil) -> GameStore {
        GameStore(scenario: scenario, repository: nil, clock: clock, gameSecondsPerRealSecond: speed, uptime: { 10 })
    }

    private func receiver(_ game: GameStore) -> GameSound {
        let wall = clock
        let sound = GameSound(output: output, defaults: UserDefaults(suiteName: suite)!, now: { Double(wall.now) })
        sound.focus(game, window: window)
        return sound
    }

    private func depart(_ store: GameStore) throws -> ActiveJourney {
        let vessel = try #require(store.state.player.activeShip)
        try #require(store.send(.depart(destination: mars, burnProfile: .standard, ship: vessel)).wasAccepted)
        return try #require(store.state.activeJourney)
    }

    private var speech: [String] {
        output.recordings.filter { $0.bus != STFixture }.map(\.clip.id)
    }

    @Test func localAndCommonDecksSurviveRelaunchWithoutRepeatingEitherEndOfTheRun() throws {
        for _ in 0..<50 {
            var history = RadioHistory(), drawn: [String] = []
            for turn in 0..<11 {
                for port in [PortInterior.ceres, .arcadia] {
                    drawn.append(history.portCall(port, outbound: true))
                    drawn.append(history.portCall(port == .ceres ? .arcadia : .ceres, outbound: false))
                }
                if turn == 5 {
                    history = try JSONDecoder().decode(RadioHistory.self, from: JSONEncoder().encode(history))
                }
            }
            #expect(drawn[0] == "depart.ceres.1")
            #expect(drawn[1] == "arrive.arcadia.1")
            #expect(Set(drawn).count == 44)
            #expect(drawn.filter { $0.contains("shared") }.count == 24)
        }
    }

    @Test func auditionCannotConsumeRealClearanceOrLeakAcrossWindows() throws {
        let store = game()
        let sound = receiver(store)
        defer { sound.release(window: window); UserDefaults.standard.removePersistentDomain(forName: suite) }
        let before = store.state
        sound.listen("depart.ceres.1", channel: "Test", window: UUID())
        #expect(speech.isEmpty)
        sound.listen("depart.ceres.1", channel: "Test", window: window)
        #expect(speech == ["depart.ceres.1"])
        #expect(before == store.state)
        sound.endAudition(window: window)
        #expect(sound.radio.playingID == nil)
        let trip = try depart(store)
        #expect(speech == ["depart.ceres.1", "depart.ceres.1"])
        clock.now += 12
        sound.release(window: window)
        #expect(sound.radio.playingID == nil)
        sound.focus(store, window: window)
        #expect(speech.count == 2)
        try #require(store.send(.advanceTime(to: trip.arrivesAt)).wasAccepted)
        #expect(speech.last == "arrive.arcadia.1")
        let restoredStore = game()
        let restored = receiver(restoredStore)
        defer { restored.release(window: window) }
        _ = try depart(restoredStore)
        #expect(speech.last != "depart.ceres.1")
    }

    @Test func muteQuietAndShortFlightsNeverQueueSpeechOrCatchUpCalls() throws {
        let store = game(speed: 86_400 * 100)
        let sound = receiver(store)
        defer { sound.release(window: window); UserDefaults.standard.removePersistentDomain(forName: suite) }
        _ = try depart(store)
        #expect(output.recordings.isEmpty)
        sound.settings.radio.activity = .off
        sound.listen("traffic.common.1", channel: "Traffic", window: window)
        #expect(speech.isEmpty)
        sound.settings.quiet = true
        sound.listen("liner.1", channel: "PA", window: window)
        #expect(speech.isEmpty && output.mix.voices == 0 && output.mix.chatter == 0)
        sound.settings.muted = true
        sound.settings.quiet = false
        store.tick(realSeconds: 2)
        sound.settings.muted = false
        #expect(output.mix.voices > 0 && output.mix.chatter == 0)
        #expect(output.recordings.isEmpty)
        #expect(SoundSettings.load(UserDefaults(suiteName: suite)!).radio.activity == .off)
    }

    @Test func compressedHopKeepsTheDataBurstWithoutBurningAnArrivalLine() throws {
        let store = game(speed: 86_400 * 100)
        let sound = receiver(store)
        defer { sound.release(window: window); UserDefaults.standard.removePersistentDomain(forName: suite) }
        let trip = try depart(store)
        clock.now += 1
        try #require(store.send(.advanceTime(to: trip.arrivesAt)).wasAccepted)
        #expect(speech.isEmpty)
        #expect(output.played.contains(STArcadiaCall))
        #expect(UserDefaults(suiteName: suite)?.data(forKey: RadioHistory.storageKey(for: store.captainSlot)) == nil)
    }

    @Test func radioFollowsRealTimeAndCancelsTheOtherSideOfAnExchangeOnPause() throws {
        let store = game()
        let sound = receiver(store)
        defer { sound.release(window: window); UserDefaults.standard.removePersistentDomain(forName: suite) }
        sound.settings.radio.activity = .busy
        _ = try depart(store)
        store.tick(realSeconds: 18)
        #expect(speech.count == 1)
        clock.now += 14
        store.tick()
        #expect(speech.count == 2 && speech.last?.hasPrefix("traffic.") == true)
        try #require(store.send(.setPaused(true)).wasAccepted)
        #expect(sound.radio.playingID == nil)
        clock.now += 100
        try #require(store.send(.setPaused(false)).wasAccepted)
        store.tick()
        #expect(speech.count == 2)
        sound.settings.radio.activity = .off
        clock.now += 150
        store.tick()
        #expect(speech.count == 2)
    }

    @Test func ticketAnnouncementsUseTheBookedLegAndOneCaptain() throws {
        let store = game()
        let sound = receiver(store)
        defer { sound.release(window: window); UserDefaults.standard.removePersistentDomain(forName: suite) }
        let choice = try #require(store.transferPlanner.starlinerOptions(for: store.state, catalog: store.catalog)[mars]?.cheapest)
        try #require(store.send(.book(choice)).wasAccepted)
        #expect(speech.isEmpty)
        try #require(store.send(.advanceTime(to: choice.first.departure)).wasAccepted)
        let first = try #require(output.recordings.last)
        #expect(first.clip.id.hasPrefix("liner."))
        clock.now += 30
        try #require(store.send(.advanceTime(to: choice.arrival.addingDays(-9))).wasAccepted)
        let last = try #require(output.recordings.last)
        #expect(["liner.11", "liner.12"].contains(last.clip.id))
        #expect(last.clip.speaker == first.clip.speaker)
        try #require(store.send(.advanceTime(to: choice.arrival)).wasAccepted)
        #expect(speech.count == 2)
    }

    @Test func namedTravelerSpeaksOnceAndOnlyWhileOnBoard() throws {
        let store = game(GameContent.newCareer)
        let sound = receiver(store)
        defer { sound.release(window: window); store.stopClock(); UserDefaults.standard.removePersistentDomain(forName: suite) }
        var draft = try #require(store.catalog.registry?.draft())
        draft.origin = .ownName
        try #require(store.send(.signLicense(draft)).wasAccepted)
        let vessel = try #require(store.state.player.activeShip)
        let job = try #require(store.state.firstDispatch(in: store.catalog))
        let spare = CommodityID(rawValue: "commodity.machinery")
        try #require(store.send(.sell(commodity: spare, quantity: 1, station: ceres, ship: vessel)).wasAccepted)
        try #require(store.send(.buy(commodity: job.commodity, quantity: job.quantity, station: ceres, ship: vessel)).wasAccepted)
        try #require(store.send(.signAndDepart(offer: job.id, burnProfile: .economy, ship: vessel)).wasAccepted)
        sound.settings.radio.activity = .off
        let trip = try #require(store.state.activeJourney)
        let guest = try #require(trip.manifest.passenger?.portrait)
        clock.now += 20
        let midpoint = GameTime(elapsedSeconds: (trip.departedAt.elapsedSeconds + trip.arrivesAt.elapsedSeconds) / 2)
        try #require(store.send(.advanceTime(to: midpoint)).wasAccepted)
        #expect(speech.last == "guest.\(guest)")
        sound.release(window: window)
        sound.focus(store, window: window)
        clock.now += 22
        store.tick()
        #expect(speech.filter { $0.hasPrefix("guest.") }.count == 1)
        #expect(RadioLibrary.shared.message(.licensed, origin: .ownName)?.speaker ==
                RadioLibrary.shared.message(.firstInvoice, origin: .ownName)?.speaker)
    }

    @Test func claimCrewCallWaitsForActualOreHandoff() throws {
        let store = game(GameContent.newCareer)
        var draft = try #require(store.catalog.registry?.draft())
        draft.origin = .dockworker
        try #require(store.send(.signLicense(draft)).wasAccepted)
        let sound = receiver(store)
        defer { sound.release(window: window); store.stopClock(); UserDefaults.standard.removePersistentDomain(forName: suite) }
        let shift = try #require(store.transferPlanner.beltForecast(from: store.state, catalog: store.catalog,
                                                                    sellAtClaim: false, burn: .economy).shift)
        try #require(store.send(.startBeltShift(shift)).wasAccepted)
        #expect(!speech.contains("story.claim"))
        clock.now += 10
        try #require(store.send(.advanceTime(to: shift.loaded)).wasAccepted)
        #expect(speech.last == "story.claim")
    }
}

extension RadioTests {
    @Test func wireIsLocalDelayedAndConsumedOnceAndTheCrewKnowsWhoMadeTheRepair() throws {
        let store = try SpaceTraderTests().firstWire(in: GameContent.newCareer)
        let sound = receiver(store)
        defer { sound.release(window: window); store.stopClock(); UserDefaults.standard.removePersistentDomain(forName: suite) }
        let story = try #require(store.state.liveEvents.first)
        #expect(story.radioCall(at: story.announcedAt, near: ceres) == nil)
        #expect(story.radioCall(at: story.startsAt, near: mars) == nil)
        #expect(story.radioCall(at: story.startsAt, near: ceres) == "wire.conveyor")
        #expect(story.radioCall(at: story.recoversAt, near: ceres) == nil)
        var snapshot = store.state
        snapshot.currentTime = story.startsAt
        var list = RadioHistory()
        #expect(list.dispatch(in: snapshot, near: ceres) == "wire.conveyor")
        #expect(list.dispatch(in: snapshot, near: ceres) == nil)
        let desk = FreightDesk(state: store.state, catalog: store.catalog, planner: store.transferPlanner)
        let load = try #require(desk.jobs.first { $0.offer.eventID == story.id }?.best)
        let parts = try #require(load.purchases.first)
        let offer = try #require(load.offer)
        let ship = try #require(store.state.player.activeShip)
        try #require(store.send(.buy(commodity: parts.commodity, quantity: parts.quantity, station: mars, ship: ship)).wasAccepted)
        try #require(store.send(.refuel(units: load.forecast.fuelToBuy, station: mars, ship: ship)).wasAccepted)
        try #require(store.send(.signAndDepart(offer: offer.id, burnProfile: load.forecast.quote.burnProfile, ship: ship)).wasAccepted)
        clock.now += 60
        let arrival = try #require(store.state.activeJourney?.arrivesAt)
        try #require(store.send(.advanceTime(to: arrival)).wasAccepted)
        #expect(store.state.captain?.received(.repaired) == true)
        #expect(speech.last == "story.repaired")
        #expect(speech.filter { $0.hasPrefix("arrive.") }.isEmpty)
        let receipt = try #require(store.state.ledger.voyages.first)
        let hail = sound.radio.arrivalCall(for: receipt, at: .ceres, slot: store.captainSlot)
        #expect(hail == "Imani Vale · Your parts bought us time. The night shift says thanks.")
        #expect(sound.radio.arrivalCall(for: receipt, at: .ceres, slot: CaptainSlot()) == PortInterior.ceres.arrivalCall)
        sound.release(window: window)
        let restored = receiver(store)
        defer { restored.release(window: window) }
        #expect(restored.radio.arrivalCall(for: receipt, at: .ceres, slot: store.captainSlot) == hail)
        #expect(speech.filter { $0 == "story.repaired" }.count == 1)
    }

    @Test func flareDoesNotLeakToOuterPortsBeforeTheirLocalOnset() throws {
        let store = try SpaceTraderTests().firstWire()
        defer { store.stopClock() }
        for _ in 0..<2 {
            let next = try #require(store.state.world?.nextAnnouncement)
            try #require(store.send(.advanceTime(to: next)).wasAccepted)
        }
        let flare = try #require(store.state.liveEvents.first { $0.kind == .storm })
        let near = try #require(flare.impacts.min(by: { $0.delay < $1.delay }))
        let far = try #require(flare.impacts.max(by: { $0.delay < $1.delay }))
        let local = try #require(flare.radioCall(at: flare.begins(near), near: near.station))
        #expect(local.hasPrefix("wire.storm"))
        #expect(RadioLibrary.shared.clips[local] != nil)
        #expect(flare.radioCall(at: flare.begins(near), near: far.station) == nil)
        #expect(flare.radioCall(at: flare.begins(far), near: far.station) == local)
    }

    @Test func theNativeReceiverDecodesTheBankAndPlaysAnActualCall() throws {
        let library = RadioLibrary.shared
        let mixer = library.makeMixer()
        defer { STDestroy(mixer) }
        let clip = try #require(library.clips["depart.ceres.1"])
        var mix = STMix()
        mix.master = 1
        mix.voices = 0.52
        STSetMix(mixer, mix)
        let recording = RadioPlayback(clip: clip, bus: STAnnouncement).recording
        try #require(STPlayRecording(mixer, recording))
        var left = Array(repeating: Float(0), count: 48_000)
        var right = left
        STRender(mixer, &left, &right, 48_000)
        #expect(left == right)
        #expect(left.lazy.map(abs).max() ?? 0 > 0.04)
        #expect(left.allSatisfy { $0.isFinite && abs($0) < 0.9 })
        STStopRecordings(mixer)
        STRender(mixer, &left, &right, 48_000)
        #expect(left.suffix(40_000).allSatisfy { $0 == 0 })
    }

    @Test func restoredVoicePreferencesAndCaptionsStayLocalToTheFocusedWindow() throws {
        let store = game()
        let sound = receiver(store)
        defer { sound.release(window: window); UserDefaults.standard.removePersistentDomain(forName: suite) }
        sound.settings.radio.captions = .all
        sound.settings.radio.chatter = 0.15
        sound.listen("traffic.common.1", channel: "Traffic", window: window)
        #expect(sound.caption(window: window)?.text == RadioLibrary.shared.clips["traffic.common.1"]?.text)
        #expect(sound.caption(window: UUID()) == nil)
        sound.settings.radio.captions = .calls
        #expect(sound.caption(window: window) == nil)
        sound.settings.radio.voices = 0.42
        sound.settings.radio.activity = .sparse
        let saved = SoundSettings.load(UserDefaults(suiteName: suite)!)
        #expect(saved.radio == sound.settings.radio)
        sound.settings.quiet = true
        #expect(sound.radio.playingID == nil && sound.caption(window: window) == nil)
    }
}

extension RadioTests {
    @Test func theShippedBankCoversEveryRouteAndSpeaker() throws {
        let library = RadioLibrary.shared
        var expected = Set<String>()
        func include(_ prefix: String, _ count: Int) {
            for index in 1...count { expected.insert("\(prefix).\(index)") }
        }
        for phase in ["depart", "arrive"] {
            include(phase + ".shared", 12)
            for port in PortInterior.allCases { include(phase + "." + port.radioKey, 5) }
        }
        for region in ["common", "inner", "express", "belt", "outer", "deep"] {
            include("traffic." + region, 8)
        }
        include("liner", 12)
        for profile in PassengerProfile.all { expected.insert("guest.\(profile.id)") }
        for event in WorldEventKind.allCases where event != .storm { expected.insert(event.art) }
        for severity in ["C", "M", "X", "Plus"] { expected.insert("wire.storm" + severity) }
        for origin in CaptainOrigin.allCases {
            expected.insert("story." + origin.rawValue)
            #expect(library.message(.licensed, origin: origin)?.id == "story." + origin.rawValue)
        }
        for moment: CaptainMoment in [.firstInvoice, .repaired, .vale, .finch, .rook, .deliveredSpares, .helpedFamily] {
            expected.insert("story." + moment.rawValue)
        }
        expected.insert("story.claim")
        for name in ["latch", "jaw", "tiedown", "tank", "aisle", "murmur"] { expected.insert("fx." + name) }
        let lessons = GuideLesson.allCases.map(\.clipID)
        expected.formUnion(lessons)
        #expect(Set(library.clips.keys) == expected)
        #expect(lessons.count == 9)
        for id in lessons {
            let clip = try #require(library.clips[id])
            #expect(clip.speaker == "Bill" && (5...13).contains(clip.duration))
            #expect(RadioPlayback.voice(clip).bus == STNarration)
        }
        let speech = library.clips.values.filter { !$0.id.hasPrefix("fx.") }
        #expect(Set(speech.map(\.text)).count == 221 + lessons.count)
        #expect(Set(speech.map(\.speaker)).count == 20)
        #expect(library.message("an.unrecorded.story", origin: .corporate) == nil)

        let url = try #require(library.audioURL)
        let file = try AVAudioFile(forReading: url)
        #expect(file.processingFormat.sampleRate == Double(STRecordingRate))
        #expect(file.processingFormat.channelCount == 1)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: pcm)
        let samples = try #require(pcm.floatChannelData?.pointee)
        var end: UInt32 = 0
        for clip in library.clips.values.sorted(by: { $0.first < $1.first }) {
            try #require(clip.first > end && UInt64(clip.first) + UInt64(clip.count) <= pcm.frameLength)
            end = clip.first + clip.count
            #expect((0.20...30).contains(clip.duration))
            let audio = UnsafeBufferPointer(start: samples + Int(clip.first), count: Int(clip.count))
            let peak = audio.reduce(Float.zero) { max($0, abs($1)) }
            #expect((0.02..<1).contains(peak), "Invalid level in \(clip.id)")
            #expect(abs(audio[0]) < 0.01 && abs(audio[audio.count - 1]) < 0.01, "Hard cut in \(clip.id)")
        }
    }

    @Test func historyBelongsToTheSaveEvenWhenTwoCaptainsStartOnTheSameSeed() throws {
        let first = game()
        let second = GameStore(scenario: GameContent.coreLoop, repository: nil, clock: clock, captainSlot: CaptainSlot())
        let sound = receiver(first)
        defer { sound.release(window: window); UserDefaults.standard.removePersistentDomain(forName: suite) }
        _ = try depart(first)
        sound.focus(second, window: window)
        _ = try depart(second)
        #expect(speech == ["depart.ceres.1", "depart.ceres.1"])
        let defaults = UserDefaults(suiteName: suite)!
        for slot in [first.captainSlot, second.captainSlot] {
            #expect(defaults.data(forKey: RadioHistory.storageKey(for: slot)) != nil)
        }
    }

    @Test func changingOneChannelKeepsTheOtherAndUsesLiveCaptionSettings() throws {
        let store = game()
        let sound = receiver(store)
        defer { sound.release(window: window); UserDefaults.standard.removePersistentDomain(forName: suite) }
        sound.listen("liner.2", channel: "Flight deck", window: window)
        sound.settings.radio.chatter = 0
        #expect(sound.radio.playingID == "liner.2")
        sound.settings.radio.captions = .off
        #expect(sound.caption(window: window) == nil)
        sound.settings.radio.captions = .calls
        #expect(sound.caption(window: window)?.channel == "Flight deck")
        sound.settings.radio.chatter = 0.2
        sound.listen("traffic.common.1", channel: "Traffic", window: window)
        sound.settings.radio.voices = 0
        #expect(sound.radio.playingID == "traffic.common.1")
        #expect(sound.caption(window: window) == nil)
        sound.settings.radio.captions = .all
        #expect(sound.caption(window: window)?.background == true)
        sound.settings.radio.activity = .off
        #expect(sound.radio.playingID == nil)
    }
}

extension RadioTests {
    @Test func lessonsHaveAnIndependentFaderAndOnlyClaimPlaybackInTheFocusedCareer() throws {
        let game = game()
        let guide = game.guide
        let sound = receiver(game)
        defer { sound.release(window: window); UserDefaults.standard.removePersistentDomain(forName: suite) }
        guide.restart()
        let before = game.state
        sound.settings.radio.voices = 0
        sound.settings.radio.chatter = 0
        sound.settings.narration = 0
        sound.introduce(.dispatch, guide: guide, requiring: .dispatch, window: window)
        #expect(speech.isEmpty && guide.canIntroduce(.dispatch))
        sound.settings.narration = 0.35
        #expect(output.mix.narration == 0.35 && output.mix.voices == 0)
        sound.introduce(.dispatch, guide: guide, requiring: .dispatch, window: UUID())
        sound.introduce(.dispatch, guide: PortGuide(), requiring: .dispatch, window: window)
        #expect(speech.isEmpty)
        sound.introduce(.dispatch, guide: guide, requiring: .dispatch, window: window)
        #expect(output.recordings.last?.bus == STNarration)
        #expect(sound.caption(window: window) == nil && sound.lesson(window: window) == .dispatch)
        #expect(sound.lesson(window: UUID()) == nil)
        sound.settings.ambience = 0.7
        #expect(sound.radio.lesson == .dispatch)
        sound.stopIntroduction(.dispatch, window: window)
        sound.introduce(.dispatch, guide: guide, requiring: .dispatch, window: window)
        #expect(speech == ["guide.dispatch"] && sound.radio.playingID == nil)
        guide.setEnabled(false)
        sound.listen("guide.dispatch", channel: "Replay", window: window)
        #expect(speech.count == 2)
        sound.stopIntroduction(.dispatch, window: window)
        #expect(sound.radio.lesson == .dispatch)
        sound.settings.narration = 0
        #expect(sound.radio.lesson == nil)
        sound.settings.narration = 0.7
        sound.settings.quiet = true
        sound.listen("guide.dispatch", channel: "Replay", window: window)
        #expect(output.mix.narration == 0 && speech.count == 2)
        sound.settings.quiet = false
        sound.settings.muted = true
        sound.listen("guide.dispatch", channel: "Replay", window: window)
        #expect(output.mix.narration == 0 && speech.count == 2 && game.state == before)
    }

    @Test func lessonsYieldToRealCallsAndDoNotStartDuringFinalApproach() throws {
        let game = game()
        let sound = receiver(game)
        defer { sound.release(window: window); UserDefaults.standard.removePersistentDomain(forName: suite) }
        game.guide.restart()
        let trip = try depart(game)
        let trigger = GuideTrigger.flight(trip.id)
        sound.introduce(.time, guide: game.guide, requiring: trigger, window: window)
        #expect(speech == ["depart.ceres.1"] && sound.radio.lessonDelay > 0)
        #expect(game.guide.canIntroduce(.time, requiring: trigger))
        clock.now += 12
        #expect(!sound.radio.introduce(.time, settings: sound.settings, before: 3))
        sound.introduce(.time, guide: game.guide, requiring: trigger, window: window)
        #expect(speech == ["depart.ceres.1", "guide.time"])
        try #require(game.send(.setPaused(true)).wasAccepted)
        #expect(sound.radio.lesson == nil)
        sound.introduce(.route, guide: game.guide, requiring: nil, window: window)
        #expect(sound.radio.lesson == nil && game.guide.canIntroduce(.route))
    }
}
