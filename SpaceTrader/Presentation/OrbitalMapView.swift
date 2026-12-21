import GameContent
import GameCore
import OrbitalMechanics
import SpriteKit
import SwiftUI

extension ShipHullDefinition {
    var mapAsset: String { design.mapIcon ?? asset }
}

/// Freeze the available burns at one launch time. Scrubbing or replaying an
/// animation never recalculates prices against a later market or board.
struct FlightComparison: Equatable {
    let options: [TransferQuote]
    let forecasts: [BurnProfile: VoyageForecast]
    /// The saved plan's first leg on each burn, frozen when the preview
    /// starts. Flight shows these: the plan's own terms, not a forecast.
    var legs: [BurnProfile: PlanLeg] = [:]
    let availableCredits: Int?
    let pricedAt: GameTime?
    let events: [WorldEvent]

    /// Freeze the plan's legs, as the engine quoted them, at one moment.
    init(options: [TransferQuote], legs: [BurnProfile: PlanLeg], state: GameState) {
        self.options = options
        self.legs = legs
        forecasts = [:]
        availableCredits = state.player.credits
        pricedAt = state.currentTime
        events = state.liveEvents
    }

    /// `spareCargo` is the disposition Flight forecasts and departs with,
    /// so each burn compares the same sale. Nil keeps the legacy estimate.
    init(options: [TransferQuote], loaded: GameState?, offer: FreightOffer?, catalog: GameCatalog, cabin: CabinReservation? = nil,
         spareCargo: SpareCargoDisposition? = nil) {
        self.options = options
        availableCredits = loaded?.player.credits
        pricedAt = loaded?.currentTime
        events = loaded?.liveEvents ?? []
        var estimates: [BurnProfile: VoyageForecast] = [:]
        if let loaded {
            for option in options where option.withinTank {
                estimates[option.burnProfile] = try? loaded.forecast(option, catalog: catalog, offer: offer, cabin: cabin,
                                                                     spareCargo: spareCargo ?? (cabin != nil ? .keep : .sell))
            }
        }
        forecasts = estimates
    }
}

/// A read-only rehearsal. It retains exactly the selected quote while the
/// dock clock runs independently. Scrubbing can never dispatch a command.
struct FlightPreview: Equatable {
    let quote: TransferQuote
    let clock: OrbitalClock
    let comparison: FlightComparison?

    init(
        quote: TransferQuote, progress: Double = 0, playing: Bool,
        comparison: FlightComparison? = nil,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        self.quote = quote
        self.comparison = comparison
        let duration = Double(quote.flightDurationSeconds)
        let playbackSeconds = max(12, duration / (70 * 86_400))
        clock = OrbitalClock(
            seconds: Double(quote.departureElapsedSeconds) + duration * max(0, min(1, progress)),
            rate: playing ? duration / playbackSeconds : 0,
            limit: Double(quote.arrivalElapsedSeconds),
            anchor: uptime
        )
    }

    func progress(at uptime: TimeInterval) -> Double {
        let elapsed = clock.value(at: uptime) - Double(quote.departureElapsedSeconds)
        return min(1, max(0, elapsed / Double(max(1, quote.flightDurationSeconds))))
    }

    func seeking(_ fraction: Double, playing: Bool) -> FlightPreview {
        FlightPreview(quote: quote, progress: fraction, playing: playing, comparison: comparison)
    }

    /// The chart compresses distances but preserves angles. Use its actual
    /// ephemeris, including complete inner orbits on long-haul flights.
    func degreesTravelled(by orbit: KeplerOrbit) -> Double? {
        let duration = quote.flightDurationSeconds
        guard duration > 0, orbit.isValid,
              let start = OrbitalPositionCalculator.angleRadians(for: orbit, atElapsedSeconds: quote.departureElapsedSeconds),
              let end = OrbitalPositionCalculator.angleRadians(for: orbit, atElapsedSeconds: quote.arrivalElapsedSeconds)
        else { return nil }
        let complete = Double(duration / orbit.periodSeconds) * 360
        if duration.isMultiple(of: orbit.periodSeconds) { return complete }
        let arc = end < start ? end - start + 2 * .pi : end - start
        return complete + arc * 180 / .pi
    }

    /// Compare burns at the same launch date and stage of the flight.
    func changingBurn(
        to plan: TransferQuote, at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> FlightPreview? {
        guard plan.origin == quote.origin, plan.destination == quote.destination,
              plan.departureElapsedSeconds == quote.departureElapsedSeconds,
              plan.feasibility != .invalidRequest else { return nil }
        let fraction = progress(at: uptime)
        return FlightPreview(
            quote: plan, progress: fraction, playing: clock.rate > 0 && fraction < 1,
            comparison: comparison, uptime: uptime
        )
    }
}

@MainActor
struct OrbitalMapView: View {
    let catalog: GameCatalog
    let origin: StationID?
    let destination: StationID?
    let clock: OrbitalClock
    var quote: TransferQuote?
    var journey: ActiveJourney?
    var preview = false
    var markerAsset: ShipFinish?
    var selectStation: ((StationID) -> Void)?
    var events: [WorldEvent] = []
    @Environment(\.accessibilityReduceMotion) private var reduced

    @AppStorage("showJupiterTrojans") private var trojans = true
    @Environment(\.isEnabled) private var enabled
    @State private var scene: SystemMapScene?

    private struct Inputs: Equatable {
        let origin: StationID?
        let destination: StationID?
        let clock: OrbitalClock
        let quote: TransferQuote?
        let journey: ActiveJourney?
        let preview: Bool
        let markerAsset: ShipFinish?
        let events: [WorldEvent]
        let reduced: Bool
        let trojans: Bool
    }

    var body: some View {
        let inputs = Inputs(
            origin: origin, destination: destination, clock: clock,
            quote: quote, journey: journey, preview: preview, markerAsset: markerAsset, events: events, reduced: reduced, trojans: trojans
        )
        GeometryReader { proxy in
            ZStack {
                if let scene {
                    SpriteView(scene: scene, isPaused: !enabled, preferredFramesPerSecond: 60)
                        .allowsHitTesting(false)
                } else {
                    Color.clear
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if enabled, selectStation != nil, case .active(let location) = phase {
                    scene?.point(at: CGPoint(x: location.x - proxy.size.width / 2, y: proxy.size.height / 2 - location.y))
                } else { scene?.point(at: nil) }
            }
            .onChange(of: enabled && selectStation != nil) { scene?.point(at: nil) }
            .onTapGesture { location in
                guard enabled, let scene, let selectStation else { return }
                let point = CGPoint(x: location.x - proxy.size.width / 2, y: proxy.size.height / 2 - location.y)
                if let station = scene.station(at: point) { selectStation(station) }
            }
            // A first click can select a destination just like the port buttons.
            .allowsWindowActivationEvents(enabled && selectStation != nil)
            .onChange(of: inputs, initial: true) { _, value in
                let map = scene ?? SystemMapScene(size: proxy.size)
                if scene == nil { scene = map }
                map.configure(
                    catalog: catalog,
                    elapsedSeconds: value.quote?.departureElapsedSeconds ?? value.journey?.departedAt.elapsedSeconds ?? 0,
                    origin: value.origin, destination: value.destination,
                    quote: value.quote, journey: value.journey, clock: value.clock, preview: value.preview,
                    markerAsset: value.markerAsset, events: value.events, reducedMotion: value.reduced, showTrojans: value.trojans
                )
            }
        }
        .accessibilityHidden(true)
        .clipped()
    }
}

struct FlightPreviewBar: View {
    let quote: TransferQuote
    @Binding var preview: FlightPreview?
    let begin: (TransferQuote) -> Void

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: (preview?.clock.rate ?? 0) == 0)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let fraction = preview?.progress(at: now) ?? 0
            let playing = (preview?.clock.rate ?? 0) > 0 && fraction < 1
            HStack(spacing: 12) {
                if let preview {
                    Button {
                        seek(fraction >= 1 ? 0 : fraction, playing: !playing)
                    } label: {
                        Image(systemName: playing ? "pause.fill" : fraction >= 1 ? "arrow.counterclockwise" : "play.fill")
                            .frame(width: 32, height: 40)
                    }
                    .help(playing ? "Pause rehearsal" : fraction >= 1 ? "Replay the route" : "Continue rehearsal")
                    .accessibilityLabel(playing ? "Pause preview" : fraction >= 1 ? "Replay flight" : "Play preview")
                    Slider(value: Binding(
                        get: { fraction },
                        set: { seek($0, playing: false) }
                    ), in: 0...1)
                    .tint(PortPalette.brass)
                    .accessibilityLabel("Preview position")
                    .accessibilityValue("\(GameTimeText.percentComplete(fraction)) percent")
                    Text("Day \(Int(preview.clock.value(at: now) / 86_400).formatted(.number.grouping(.never)))")
                        .font(.system(.caption, design: .monospaced, weight: .medium))
                        .foregroundStyle(PortPalette.ink)
                    Button("Live") { self.preview = nil }
                        .frame(minWidth: 42, minHeight: 40)
                        .accessibilityLabel("Return to live positions")
                        .help("End the preview and return to your live flight plan. · Esc")
                } else {
                    Label("Live orbits", systemImage: "circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PortPalette.good)
                    Spacer()
                    Button {
                        begin(quote)
                    } label: {
                        Label("Preview flight", systemImage: "play.circle.fill")
                            .frame(minHeight: 40)
                    }
                    .consoleHelp("Rehearse the flight without spending fuel or advancing game time.")
                    .accessibilityIdentifier("flight.preview")
                }
            }
            .onChange(of: fraction >= 1) { _, ended in
                if ended, (preview?.clock.rate ?? 0) > 0 { seek(1, playing: false) }
            }
        }
        .buttonStyle(.console)
        .font(.callout.weight(.semibold))
        .foregroundStyle(PortPalette.brass)
        .padding(.horizontal, 16)
        .background(PortPalette.deepSteel)
    }

    private func seek(_ fraction: Double, playing: Bool) {
        preview = preview?.seeking(fraction, playing: playing)
    }
}
