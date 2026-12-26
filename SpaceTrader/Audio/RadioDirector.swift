import Foundation
import GameContent
import GameCore
import Observation
import SpaceAudio

struct RadioCaption: Equatable {
    let channel: String
    let text: String
    let background: Bool
}

/// A receiver follows the focused captain. It samples committed game time on
/// the existing foreground clock. Speech, fades and spacing use real seconds.
@MainActor @Observable
final class RadioDirector {
    private var currentLine: RadioCaption?
    private var captionMode: RadioCaptions = .calls
    var caption: RadioCaption? {
        guard lesson == nil, let line = currentLine, captionMode == .all || (captionMode == .calls && !line.background)
        else { return nil }
        return line
    }
    private(set) var playingID: String?
    var lesson: GuideLesson? { playingID.flatMap(GuideLesson.init(clipID:)) }
    var lessonDelay: TimeInterval { max(0, max(clearAt, quietUntil) - now()) }
    private let output: any SoundOutput
    private let defaults: UserDefaults
    private let library: RadioLibrary
    private let now: () -> TimeInterval
    private var history = RadioHistory()
    private var historyKey = ""
    @ObservationIgnored private var leg: RadioFlight.ID?
    @ObservationIgnored private var launchedAt: TimeInterval = -.infinity
    @ObservationIgnored private var captionTask: Task<Void, Never>?
    @ObservationIgnored private var clearAt: TimeInterval = 0
    @ObservationIgnored private var lastCall: TimeInterval = -.infinity
    @ObservationIgnored private var nextTraffic: TimeInterval = .infinity
    @ObservationIgnored private var reply: (id: String, until: TimeInterval)?
    @ObservationIgnored private var passengerHeard = false
    @ObservationIgnored private var paCaptain: String?
    @ObservationIgnored private var paCruise = false
    @ObservationIgnored private var paApproach = false
    @ObservationIgnored private var detailAt: TimeInterval = .infinity
    @ObservationIgnored private var quietUntil: TimeInterval = 0
    @ObservationIgnored private var auditioning = false

    init(output: any SoundOutput, defaults: UserDefaults, library: RadioLibrary = .shared,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.output = output
        self.defaults = defaults
        self.library = library
        self.now = now
    }

    private func selectCareer(_ slot: CaptainSlot) {
        let key = RadioHistory.storageKey(for: slot)
        guard key != historyKey else { return }
        historyKey = key
        history = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(RadioHistory.self, from: $0) } ?? RadioHistory()
        lastCall = -.infinity
        quietUntil = 0
    }

    private func saveRotation() {
        if !historyKey.isEmpty, let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: historyKey)
        }
    }

    func arrivalCall(for receipt: VoyageReceipt, at port: PortInterior, slot: CaptainSlot) -> String {
        guard historyKey == RadioHistory.storageKey(for: slot),
              let id = history.arrivals[receipt.id], let line = library.clips[id] else { return port.arrivalCall }
        return id == "story.repaired" ? "Imani Vale · " + line.text : line.text
    }

    func restore(_ state: GameState, slot: CaptainSlot, catalog: GameCatalog, settings: SoundSettings) {
        selectCareer(slot)
        captionMode = settings.radio.captions
        resetLeg(RadioFlight(state, catalog: catalog, rate: Double(state.schedule.baseRate)), settings)
        // Restoring a flight is never a new departure or a PA invitation.
        detailAt = .infinity
        paCruise = true
    }

    func silence() {
        auditioning = false
        captionTask?.cancel()
        captionTask = nil
        currentLine = nil
        playingID = nil
        reply = nil
        clearAt = 0
        output.stopRecordings()
    }

    func settingsChanged(from old: SoundSettings, to mix: SoundSettings) {
        captionMode = mix.radio.captions
        let trafficOff = mix.radio.chatter == 0 || mix.radio.activity == .off
        let voiceOff = lesson == nil ? mix.radio.voices == 0 : mix.narration == 0
        if mix.muted || mix.quiet || (currentLine?.background == true && trafficOff)
            || (playingID != nil && currentLine?.background != true && voiceOff) {
            silence()
        }
        if trafficOff { reply = nil }
        if old.muted != mix.muted || old.quiet != mix.quiet || mix.radio.activity != old.radio.activity {
            nextTraffic = now() + mix.radio.activity.interval(first: true, distant: false)
        }
    }

    func interrupt() {
        quietUntil = now() + 4
        reply = nil
        if playingID != nil { silence() }
    }

    private func resetLeg(_ flight: RadioFlight?, _ settings: SoundSettings) {
        silence()
        leg = flight?.id
        launchedAt = -.infinity
        nextTraffic = now() + settings.radio.activity.interval(first: true, distant: false)
        detailAt = now() + Double.random(in: 8...15)
        paCaptain = nil
        paCruise = false
        paApproach = false
        passengerHeard = false
    }

    /// User-initiated playback doesn't consume a rotation or affect the trip.
    func audition(_ id: String, channel: String, settings: SoundSettings) {
        let ambient = id.hasPrefix("traffic.")
        let volume = GuideLesson(clipID: id) == nil ? settings.radio.voices : settings.narration
        guard !settings.muted, !settings.quiet,
              ambient ? settings.radio.chatter > 0 && settings.radio.activity != .off : volume > 0
        else { return }
        let stopping = playingID == id
        silence()
        if !stopping { auditioning = speak(id, channel, settings, background: ambient) }
    }

    func endAudition() { if auditioning { silence() } }

    /// A real port call takes precedence. Don't queue a lesson across a
    /// screen change or cut into a boarding call, alert, or landing.
    func introduce(_ topic: GuideLesson, settings: SoundSettings, before: Double) -> Bool {
        guard settings.canNarrate, lessonDelay == 0, !auditioning else { return false }
        reply = nil
        return speak(topic.clipID, "Captain’s notes", settings, before: before)
    }

    func stopIntroduction(_ topic: GuideLesson) {
        if !auditioning && lesson == topic { silence() }
    }

    @discardableResult
    private func speak(_ id: String, _ channel: String, _ settings: SoundSettings, background: Bool = false,
                       delay: Double = 0, distant: Bool = false, before: Double = .infinity) -> Bool {
        guard let clip = library.clips[id], delay + clip.duration + 0.45 < before else { return false }
        let playback = RadioPlayback.voice(clip, delay: delay, background: background, distant: distant,
                                           pan: background ? Float.random(in: -0.16...0.16) : 0)
        output.play(playback)
        playingID = id
        clearAt = now() + playback.duration + 0.45
        captionTask?.cancel()
        let line = RadioCaption(channel: channel, text: clip.text, background: background)
        captionMode = settings.radio.captions
        currentLine = delay > 0 ? nil : line
        captionTask = Task { [weak self] in
            do {
                if delay > 0 {
                    try await Task.sleep(for: .seconds(delay))
                    self?.currentLine = line
                }
                try await Task.sleep(for: .seconds(clip.duration + 0.12))
                self?.currentLine = nil
                self?.playingID = nil
                self?.auditioning = false
            } catch { return }
        }
        return true
    }

    private func fixture(_ name: String, before: Double) {
        guard let clip = library.clips["fx." + name], clip.duration < before else { return }
        output.play(.fixture(clip))
    }

    func consume(_ change: CommandTransition, previous: GameState, catalog: GameCatalog,
                 rate: Double, settings: SoundSettings, scene: SoundScene, cues: [STCue]) {
        guard change.result.wasAccepted else { interrupt(); return }
        let state = change.state
        let flight = RadioFlight(state, catalog: catalog, rate: rate)
        let report = change.report
        let instant = now()
        let changedLeg = flight?.id != leg
        let briefHop = instant - launchedAt <= 3.6
        if changedLeg { resetLeg(flight, settings) }
        if state.isPaused || settings.muted || settings.quiet || scene.space == STSilence {
            if changedLeg || report.contains(.pauseChanged) { silence() }
            return
        }
        if cues.contains(STStopped) || cues.contains(STPrice) || cues.contains(STMessage) || cues.contains(STWire) {
            interrupt()
            return
        }
        if report.contains(.pauseChanged) {
            nextTraffic = instant + settings.radio.activity.interval(first: true, distant: false)
            return
        }
        if let flight, cues.contains(STDeparture), changedLeg {
            launchedAt = instant
            guard report.arrivals.count <= 1 else { return }
            launch(flight, state: state, catalog: catalog, scene: scene, mix: settings)
            return
        }
        if cues.contains(STDocking), flight == nil {
            guard !briefHop, settings.radio.voices > 0, instant - lastCall > 5, report.arrivals.count <= 1,
                  state.orders.active == nil, previous.passage == nil, let port = scene.port else { return }
            let repaired = state.captain?.received(.repaired) == true && previous.captain?.received(.repaired) != true
            let id = repaired ? "story.repaired" : history.portCall(port, outbound: false)
            if speak(id, repaired ? "Imani Vale" : "Dock control", settings, delay: 1.04) {
                lastCall = instant
                if let journey = previous.activeJourney {
                    history.recordArrival(id, for: journey.id, ledger: state.ledger)
                }
                saveRotation()
            }
            return
        }
        guard let flight, instant >= clearAt, instant >= quietUntil else { return }
        if report.contains(.oreLoaded), settings.radio.voices > 0, !history.heardClaim,
           let shift = state.beltFlight, shift.keptOre > 0,
           speak("story.claim", "Nika Renn", settings, delay: 0.32, before: flight.remaining) {
            history.heardClaim = true
            saveRotation()
            return
        }
        if instant >= detailAt {
            detailAt = .infinity
            if settings.ambience > 0, flight.remaining > 6 {
                if flight.liner {
                    fixture("murmur", before: flight.remaining)
                } else if let cargo = state.activeJourney?.manifest.cargo, !cargo.isEmpty {
                    let hasGas = cargo.contains { catalog.commodities[$0.commodity]?.storage == .cryogenic }
                    fixture(hasGas ? "tank" : "tiedown", before: flight.remaining)
                }
            }
        }
        if flight.liner {
            onLiner(flight, mix: settings)
        } else if flight.remaining > 4 {
            inCockpit(flight, state: state, mix: settings)
        }
    }

    private func launch(_ flight: RadioFlight, state: GameState, catalog: GameCatalog,
                        scene: SoundScene, mix: SoundSettings) {
        guard flight.remaining > 3.6, now() - lastCall > 5 else { return }
        if mix.ambience > 0 {
            let heavy = [STHeavy, STCarrier, STGasCarrier, STGasDepot, STTanker, STLineFreight].contains(scene.cabin)
            fixture(flight.liner ? "aisle" : heavy ? "jaw" : "latch", before: flight.remaining)
        }
        guard mix.radio.voices > 0 else { return }
        var rotation = history
        let id: String
        if flight.liner {
            let evening = (17...23).contains(Calendar.current.component(.hour, from: Date()))
            let options = ((evening ? 1 : 2)...6).map { "liner.\($0)" }
            guard let line = rotation.choose(options) else { return }
            id = line
        } else {
            id = rotation.portCall(catalog.stations[flight.id.from]?.interior, outbound: true)
        }
        if speak(id, flight.liner ? "Starliner · Flight deck" : "Departure control", mix,
                 delay: 0.44, before: flight.remaining) {
            history = rotation
            if flight.liner { paCaptain = library.clips[id]?.speaker }
            lastCall = now()
            saveRotation()
        }
    }

    private func onLiner(_ flight: RadioFlight, mix: SoundSettings) {
        guard mix.radio.voices > 0, let paCaptain, now() - lastCall > 22 else { return }
        var id: String?
        if !paApproach && flight.remaining < 14 {
            paApproach = true
            id = flight.connection ? "liner.10" : paCaptain == "George" ? "liner.11" : "liner.12"
        } else if !paCruise && flight.progress > 0.36 && flight.remaining > 36 {
            paCruise = true
            id = Bool.random() ? "liner.9" : paCaptain == "George" ? "liner.7" : "liner.8"
        }
        guard let id, speak(id, "Starliner · Cabin PA", mix, before: flight.remaining) else { return }
        lastCall = now()
    }

    private func inCockpit(_ flight: RadioFlight, state: GameState, mix: SoundSettings) {
        let instant = now()
        if let follow = reply {
            reply = nil
            if instant <= follow.until, mix.radio.chatter > 0, mix.radio.activity != .off,
               speak(follow.id, "Open channel", mix, background: true, distant: flight.deep,
                     before: flight.remaining) { return }
        }
        if !passengerHeard, mix.radio.voices > 0, flight.remaining > 6, flight.progress >= 0.22,
           let journey = state.activeJourney {
            passengerHeard = true
            if let guest = history.passenger(on: journey),
               speak("guest.\(guest.id)", guest.name, mix, before: flight.remaining) {
                saveRotation()
                return
            }
        }
        guard instant >= nextTraffic, mix.radio.activity != .off, mix.radio.chatter > 0 else { return }
        nextTraffic = instant + mix.radio.activity.interval(first: false, distant: flight.deep)
        var rotation = history
        if let id = rotation.dispatch(in: state, near: flight.near) {
            if speak(id, "System Wire", mix, background: true, before: flight.remaining) {
                history = rotation
                saveRotation()
            }
            return
        }
        guard let pick = rotation.traffic(in: flight.regions) else { return }
        let weak = flight.deep || Int.random(in: 0..<10) < 6
        if speak(pick.id, "Open channel", mix, background: true, distant: weak, before: flight.remaining) {
            history = rotation
            if let answer = pick.reply { reply = (answer, clearAt + 2) }
            saveRotation()
        }
    }
}
