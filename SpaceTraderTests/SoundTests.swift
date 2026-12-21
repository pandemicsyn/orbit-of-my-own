import AVFoundation
import GameContent
import GameCore
import GamePersistence
import SpaceAudio
import Testing
@testable import SpaceTrader

@MainActor
final class SoundLog: SoundOutput {
    var mix = STMix()
    var played = [STCue]()
    var recordings = [RadioPlayback]()
    var stops = 0
    var updates = 0
    var clears = 0

    func update(_ mix: STMix) { self.mix = mix; updates += 1 }
    func play(_ cue: STCue, gain: Float, pan: Float) { played.append(cue) }
    func play(_ playback: RadioPlayback) { recordings.append(playback) }
    func stopRecordings() { stops += 1 }
    func clear() { clears += 1 }
}

final class SoundClock: UnixWallClock, @unchecked Sendable {
    var now: Int64 = 100
    func nowUnixSeconds() -> Int64 { now }
}

@MainActor
struct SoundTests {
    private let ceres = StationID(rawValue: "station.ceres-mining-one")
    private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
    private let ship = ShipID(rawValue: "ship.player.cicada")
    private let water = CommodityID(rawValue: "commodity.water")
    private let window = UUID()
    private let clock = SoundClock()
    private let log = SoundLog()

    private func game(_ scenario: GameScenario = GameContent.coreLoop) -> GameStore {
        GameStore(scenario: scenario, repository: nil, clock: clock, uptime: { 10 })
    }

    private func listen(_ game: GameStore) -> GameSound {
        let defaults = UserDefaults(suiteName: "SoundTests.\(window)")!
        let sound = GameSound(output: log, defaults: defaults)
        sound.focus(game, window: window)
        return sound
    }

    @Test func quoteTradeRejectionPauseAndArrival() throws {
        let game = game()
        let sound = listen(game)
        defer { sound.release(window: window) }
        #expect(log.mix.space == STCeres)
        let buy = GameCommand.buy(commodity: water, quantity: 1, station: ceres, ship: ship)
        #expect(game.preview(buy).result.wasAccepted)
        #expect(log.played.isEmpty)
        #expect(game.send(buy).wasAccepted)
        #expect(!game.send(.buy(commodity: water, quantity: 1000, station: ceres, ship: ship)).wasAccepted)
        #expect(log.played == [STTrade, STReject])
        #expect(game.send(.depart(destination: mars, burnProfile: .standard, ship: ship)).wasAccepted)
        let flight = try #require(game.state.activeJourney)
        #expect(log.played.last == STDeparture)
        #expect(log.mix.space == STPacket)
        let changes = log.updates
        game.setClockSpeed(.x100)
        game.setClockSpeed(.x1)
        game.tick()
        #expect(log.updates == changes)
        game.send(.setPaused(true))
        #expect(log.played.last == STPause && log.mix.space == STSilence)
        game.send(.setPaused(false))
        #expect(log.played.last == STResume && log.mix.space == STPacket)
        game.send(.advanceTime(to: flight.arrivesAt))
        #expect(log.mix.space == STArcadia)
        #expect(log.played.suffix(2) == [STDocking, STArcadiaCall])
        game.tick()
        #expect(log.played.filter { $0 == STArcadiaCall }.count == 1)
    }

    @Test func linerUsesTheTerminalUntilBoardingAndEndsAtTheCorrectConcourse() throws {
        let game = game()
        let sound = listen(game)
        defer { sound.release(window: window) }
        let options = game.transferPlanner.starlinerOptions(for: game.state, catalog: game.catalog)
        let ticket = try #require(options[mars]?.cheapest)
        #expect(game.send(.book(ticket)).wasAccepted)
        #expect(game.state.currentTime < ticket.departure)
        #expect(log.mix.space == STCeres && !log.mix.machinery)
        game.send(.advanceTime(to: ticket.departure))
        #expect(log.played.last == STDeparture && log.mix.space == STLiner)
        game.send(.advanceTime(to: ticket.arrival))
        #expect(log.mix.space == STArcadia && !log.mix.machinery)
        #expect(log.played.suffix(2) == [STDocking, STArcadiaCall])
        #expect(game.state.player.ownedShips[ship]?.berth == ceres)
    }

    @Test func throughTicketUsesEachLayoverAndNeverSoundsTheParkedPacket() throws {
        let game = game(GameContent.newCareer)
        let registry = try #require(game.catalog.registry)
        #expect(game.send(.signLicense(registry.draft())).wasAccepted)
        let ship = try #require(game.state.player.activeShip)
        let sound = listen(game)
        defer { sound.release(window: window); game.stopClock() }
        let options = game.transferPlanner.starlinerOptions(for: game.state, catalog: game.catalog)
        let ticket = try #require(options[registry.venus]?.cheapest)
        try #require(ticket.legs.count > 1)
        #expect(game.send(.book(ticket)).wasAccepted)
        for leg in ticket.legs {
            let terminal = try #require(game.catalog.stations[leg.origin]?.interior)
            #expect(log.mix.space == terminal.acousticSpace)
            let launch = game.preview(.advanceTime(to: leg.departure))
            #expect(SoundScene.cues(for: launch, catalog: game.catalog) == [STDeparture])
            #expect(game.send(.advanceTime(to: leg.departure)).wasAccepted)
            #expect(log.mix.space == STLiner)
            let arrival = game.preview(.advanceTime(to: leg.arrival))
            let port = try #require(game.catalog.stations[leg.destination]?.interior)
            #expect(SoundScene.cues(for: arrival, catalog: game.catalog) == [STDocking, port.call])
            #expect(game.send(.advanceTime(to: leg.arrival)).wasAccepted)
            #expect(log.mix.space == port.acousticSpace)
        }
        #expect(game.state.player.ownedShips[ship]?.berth == ceres)
    }

    @Test func returnProducesOneSummaryAfterCatchUpAndNeverAReplay() throws {
        let game = game(GameContent.newCareer)
        let registry = try #require(game.catalog.registry)
        #expect(game.send(.signLicense(registry.draft())).wasAccepted)
        let ship = try #require(game.state.player.activeShip)
        let sound = listen(game)
        #expect(game.send(.depart(destination: mars, burnProfile: .economy, ship: ship)).wasAccepted)
        sound.release(window: window)
        #expect(log.mix.master == 0)
        game.enterBackground()
        clock.now += 8 * 3_600
        game.startClock()
        #expect(game.state.player.currentStation == mars)
        #expect(log.played == [STDeparture])
        sound.focus(game, window: window)
        sound.focus(game, window: window)
        #expect(log.mix.space == STArcadia)
        #expect(log.played == [STDeparture, STSummary])
        #expect(!game.pendingSoundSummary)
        game.stopClock()
        sound.release(window: window)
    }

    @Test func twoLegRunAndPriceAlertMatchWithOrWithoutSound() throws {
        let source = game()
        // Both careers plan the same two suggested legs and approve them.
        let destination = try #require(try planSuggestedRoute(game(), legs: 2).ports.last)
        let call = try #require(source.catalog.stations[destination]?.interior?.call)
        let watch = PriceWatch(station: ceres, item: water, side: .buy, target: 100)
        let sound = listen(source)
        defer {
            sound.release(window: window)
            UserDefaults.standard.removePersistentDomain(forName: "SoundTests.\(window)")
        }
        func run(_ store: GameStore) throws {
            #expect(store.send(.watch(watch)).wasAccepted)
            let route = try planSuggestedRoute(store, legs: 2)
            #expect(route.ports.last == destination)
            let approval = try store.planAuthorization(.approve(legs: 2)).get()
            #expect(store.approvePlan(approval).wasAccepted)
            store.setClockSpeed(.x100)
            #expect(store.send(.advanceTime(to: store.state.currentTime.addingDays(4_000))).wasAccepted)
            #expect(store.state.isPaused)
            #expect(store.state.player.currentStation == destination)
            #expect(store.state.ledger.voyages.count == 2)
        }
        try run(source)
        #expect(log.played.contains(STPrice))
        #expect(log.played.suffix(2) == [STDocking, call])
        let muted = game()
        sound.focus(muted, window: window)
        sound.settings.muted = true
        log.played.removeAll()
        try run(muted)
        #expect(source.state == muted.state)
        #expect(log.played.isEmpty && log.mix.master == 0)
    }

    @Test func priceWatchAndStoppedOrderAreDifferentEvenWithAutoPause() {
        var scenario = GameContent.coreLoop
        scenario.initialState.markets[ceres]?.listings[water] = MarketListing(stock: 50)
        scenario.catalog.stations[ceres]?.marketRules[water]?.productionMilliPerDay = 2_000
        let game = game(scenario)
        let sound = listen(game)
        defer { sound.release(window: window) }
        let signal = PriceWatch(station: ceres, item: water, side: .buy, target: 32)
        #expect(game.send(.watch(signal)).wasAccepted)
        game.send(.advanceTime(to: game.state.currentTime.addingDays(75)))
        #expect(log.played.last == STPrice)
        let expiry = game.state.currentTime.addingDays(20)
        let limit = LimitOrder(station: ceres, buy: .init(item: water, quantity: 8, unitCeiling: 1),
                               maximumSpend: 8, through: expiry)
        #expect(game.send(.schedule(.purchase(limit), ship: ship)).wasAccepted)
        game.send(.advanceTime(to: expiry))
        #expect(game.state.isPaused && log.mix.space == STSilence)
        #expect(log.played.last == STStopped)
    }

    @Test func nativeStereoGraphRendersCruiseAndCuesThenFadesToSilence() throws {
        let engine = AVAudioEngine()
        let audio = SoundRenderer()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        audio.attach(to: engine)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
        try engine.start()
        defer { engine.stop() }
        func peaks(_ blocks: Int) throws -> (Float, Float) {
            var peaks: (Float, Float) = (0, 0)
            for _ in 0..<blocks {
                let result = try engine.renderOffline(512, to: buffer)
                try #require(result == .success)
                let samples = try #require(buffer.floatChannelData)
                for frame in 0..<Int(buffer.frameLength) {
                    peaks.0 = max(peaks.0, abs(samples[0][frame]))
                    peaks.1 = max(peaks.1, abs(samples[1][frame]))
                }
            }
            return peaks
        }
        var mix = STMix(space: STPacket, master: 1, ambience: 0.6, effects: 0.52, signals: 0.64,
                        music: 0, airflow: 0.56, machinery: false, cabinTones: true, voices: 0.6, chatter: 0.22, narration: 0.54)
        audio.update(mix)
        let cruise = try peaks(130)
        #expect(cruise.0 > 0.05 && cruise.1 > 0.05)
        mix.space = STSilence
        audio.update(mix)
        _ = try peaks(25)
        #expect(try peaks(10).0 == 0)
        audio.play(STStopped, gain: 1, pan: 0)
        #expect(try peaks(16).1 > 0.01)
        audio.update(STMix())
        _ = try peaks(30)
        let end = try peaks(20)
        #expect(end.0 == 0 && end.1 == 0)
    }

    @Test func quietMutePreviewAndFocusAvoidGhostSounds() {
        let suite = "SoundTests.\(window)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let game = game()
        let sound = GameSound(output: log, defaults: defaults)
        sound.focus(game, window: window)
        let second = UUID()
        sound.focus(game, window: second)
        sound.release(window: window)
        sound.gesture(STSelect, window: window)
        sound.work(STOre, at: .arcadia, window: second, gain: 1, pan: 0)
        sound.work(STOre, at: .ceres, window: window, gain: 1, pan: 0)
        #expect(log.played.isEmpty)
        sound.work(STOre, at: .ceres, window: second, gain: 1, pan: 0)
        #expect(log.played == [STOre])
        sound.settings.music = 0.25
        sound.settings.quiet = true
        #expect(log.mix.ambience > 0 && !log.mix.machinery)
        #expect(log.mix.signals == 0 && log.mix.effects == 0 && log.mix.music == 0)
        sound.gesture(STTrade, window: second)
        sound.work(STPump, at: .ceres, window: second, gain: 1, pan: 0)
        #expect(game.send(.buy(commodity: water, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        #expect(log.played == [STOre])
        sound.preview(true, window: second)
        #expect(log.mix.space == STPacket)
        sound.settings.muted = true
        #expect(!sound.previewing && log.mix.master == 0)
        sound.settings.airflow = 0.86
        #expect(SoundSettings.load(defaults) == sound.settings)
        sound.settings.quiet = false
        sound.gesture(STKey, window: second)
        #expect(log.played == [STOre])
        sound.settings.muted = false
        #expect(log.mix.music == 0.25 && log.mix.space == STCeres && log.mix.airflow == 0.86)
        sound.settings.alerts = 0
        sound.gesture(STPrice, window: second)
        sound.gesture(STSelect, window: second)
        #expect(log.played == [STOre, STSelect])
        sound.release(window: second)
        #expect(log.mix.master == 0 && game.sound == nil)
    }

    @Test func idleCabinBleepsAreOptionalAndIndependentOfTradeAndAlertKeys() throws {
        let suite = "SoundTests.\(window)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let game = game()
        let sound = GameSound(output: log, defaults: defaults)
        sound.focus(game, window: window)
        defer { sound.release(window: window) }
        sound.preview(true, window: window)
        #expect(log.mix.space == STPacket && log.mix.cabinTones)
        sound.settings.cabinTones = false
        #expect(!log.mix.cabinTones && log.mix.space == STPacket)
        #expect(!SoundSettings.load(defaults).cabinTones)
        sound.audition(STTrade, window: window)
        sound.audition(STPrice, window: window)
        #expect(log.played == [STTrade, STPrice])
        sound.settings.cabinTones = true
        sound.settings.quiet = true
        #expect(!log.mix.cabinTones && log.mix.ambience > 0)
        #expect(SoundSettings.load(defaults).cabinTones)
        sound.settings.quiet = false
        #expect(log.mix.cabinTones)
        sound.settings.muted = true
        #expect(!log.mix.cabinTones && log.mix.master == 0)
        // A saved mix from before the switch should still respect mute.
        let data = try JSONEncoder().encode(sound.settings)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "cabinTonePreference")
        let previous = try JSONDecoder().decode(SoundSettings.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(previous.muted && previous.cabinTones)
    }

    @Test func allPortsHaveDistinctBedsCallsAndActivity() throws {
        let game = game()
        var ports = Set<UInt32>(), calls = Set<UInt32>(), texts = Set<String>()
        for station in game.catalog.stations.values {
            let port = try #require(station.interior)
            ports.insert(port.acousticSpace.rawValue)
            calls.insert(port.call.rawValue)
            texts.insert(port.arrivalCall)
            let berth = try #require(BerthState(station: station, asset: AssetManifest.cicadaDocked.rawValue,
                                                ship: game.state.player.boardedShip, state: game.state))
            let scene = BerthScene(size: CGSize(width: 900, height: 360), berth: berth)
            let track = SoundLog()
            scene.sound = DockSound { cue, _, _ in track.played.append(cue) }
            for frame in 0...360 { scene.update(Double(frame) / 12) }
            #expect(!track.played.isEmpty, "No activity at \(port)")
            #expect(track.played.count <= 12)
            let events = track.played
            scene.configure(berth, signal: nil, reduced: true)
            for frame in 361...600 { scene.update(Double(frame) / 12) }
            #expect(track.played == events)
        }
        #expect(ports.count == game.catalog.stations.count && calls.count == ports.count && texts.count == ports.count)
        #expect(Set(Shipbuilder.factoryBuilders.map { $0.cabin.rawValue }).count == 4)
        // Every current hull has its own sound. Future variants can
        // deliberately share one by naming the same profile.
        let cabins = game.catalog.hulls.values.map { $0.cabin.rawValue }
        #expect(Set(cabins).count == game.catalog.hulls.count)
        for hull in game.catalog.hulls.values where hull.design.cabin == .builder {
            #expect(hull.cabin == hull.builder.cabin)
        }
    }

    @Test func importedCabinsUseTheExplicitPresetOrInheritTheReferenceHouseSound() throws {
        let catalog = GameContent.coreLoop.catalog
        let pack = try GameContent.northlight()
        let fleet = try catalog.installingContent(pack)
        let id = try #require(fleet.shipIntroductions.first?.hull)
        #expect(fleet.hulls[id]?.cabin == STCourier)
        typealias Object = [String: Any]
        var document = try #require(JSONSerialization.jsonObject(with: pack) as? Object)
        var draft = try #require(document["shipDesign"] as? Object)
        let ore = try #require(catalog.hulls[ShipHullID(rawValue: "hull.massif")])
        draft["classHull"] = ore.id.rawValue
        draft["hold"] = ore.hold
        draft["tank"] = ore.tank
        draft["seats"] = ore.passengerSeats
        draft["driveRating"] = ore.driveRating
        draft["dryMass"] = ore.dryMass
        draft["dealers"] = ore.dealers.map(\.rawValue)
        draft["price"] = ore.price
        draft.removeValue(forKey: "cabin")
        document["shipDesign"] = draft
        let inherited = try catalog.installingContent(JSONSerialization.data(withJSONObject: document))
        #expect(inherited.hulls[id]?.cabin == STHeavy)
        draft["cabin"] = "builder"
        document["shipDesign"] = draft
        let licensed = try catalog.installingContent(JSONSerialization.data(withJSONObject: document))
        #expect(licensed.hulls[id]?.cabin == STPacket)
    }

    @Test func liftFollowsTheCargoInBothDirectionsAndEmitsOncePerBin() {
        let audio = DockSound { [log] cue, _, _ in log.played.append(cue) }
        let load = CargoLift(.load(water), from: 0, to: 0)
        let sale = CargoLift(.unload(water), from: 0, to: 0)
        let ore = CargoLift(.load(BerthState.ore), from: 0, to: 1)
        for task in [load, sale, ore] {
            log.played = []
            for frame in 1...250 {
                let age = CGFloat(frame) / 24
                audio.lift(task, from: CGFloat(frame - 1) / 24, to: age)
                audio.lift(task, from: age, to: age)
                if frame == 35 { #expect(log.played.count == (task == load ? 2 : 1)) }
            }
            let expected = task.bulk ? [STHoist, STOre, STOre, STOre] : [STHoist, STLatch, STLatch]
            #expect(log.played == expected)
        }
    }
}
