import Foundation
import GameContent
import GameCore
import SpaceAudio

extension PortInterior {
    var acousticSpace: STSpace {
        switch self {
        case .ceres: STCeres
        case .arcadia: STArcadia
        case .gateway: STGateway
        case .aerostat: STAerostat
        case .helios: STHelios
        case .freeport: STFreeport
        case .quiet: STQuietWorks
        }
    }

    var call: STCue {
        switch self {
        case .ceres: STCeresCall
        case .arcadia: STArcadiaCall
        case .gateway: STGatewayCall
        case .aerostat: STAerostatCall
        case .helios: STHeliosCall
        case .freeport: STFreeportCall
        case .quiet: STQuietWorksCall
        }
    }

    // These are text transmissions paired with the port's radio signature.
    var arrivalCall: String {
        switch self {
        case .ceres: "Mining One to inbound. Clamps green. Welcome to the Belt."
        case .arcadia: "Arcadia Control. Berth secure. Welcome to Mars."
        case .gateway: "Gateway to inbound. Pressure equalized. Earthside concourse is open."
        case .aerostat: "Aerostat Control. Lines secure above the clouds."
        case .helios: "Helios Control. Sunshields locked. You’re clear to disembark."
        case .quiet: "Vesta Gauge House. Cut the drive, please. We’re taking a reading."
        case .freeport: "Freeport receiving. Welcome to Callisto. The ice crews have the line."
        }
    }
}

extension Shipbuilder {
    var cabin: STSpace {
        switch self {
        case .kite: STPacket
        case .meridian: STFreight
        case .caldera: STHeavy
        case .pelagic: STTanker
        default: STFreight
        }
    }
}

extension ShipHullDefinition {
    var cabin: STSpace {
        switch design.cabin {
        case .courier: STCourier
        case .coldChain: STColdChain
        case .medium: STMedium
        case .carrier: STCarrier
        case .lightFreight: STPacket
        case .twoSeat: STTwoSeat
        case .touring: STTouring
        case .openFrame: STOpenFrame
        case .shuttle: STShuttle
        case .jumper: STJumper
        case .builder: (introduction?.cabinBuilder ?? builder).cabin
        }
    }
}

/// Listen to the captain's actual location. A map preview, a dealer display
/// and a quote are silent, even if they use the same ship and port artwork.
struct SoundScene: Equatable {
    let space: STSpace
    let cabin: STSpace
    let cabinName: String
    let port: PortInterior?
    let paused: Bool
    let working: Bool

    init(_ state: GameState, _ catalog: GameCatalog) {
        let waiting = state.passage.map { state.currentTime < $0.leg.departure } ?? false
        let berthed = waiting ? state.passage?.leg.origin : state.player.currentStation
        let interior = berthed.flatMap { catalog.stations[$0]?.interior }
        let model = state.player.boardedShip.flatMap { catalog.hulls[$0.hull] }
        let flying = state.isTravelling && !waiting
        cabin = state.passage != nil ? STLiner : model?.cabin ?? STPacket
        cabinName = state.passage != nil ? "Starliner" : model?.displayName ?? "Cicada"
        port = flying ? nil : interior
        paused = state.isPaused
        working = !state.isPaused && !flying && state.passage == nil && state.player.boardedShip != nil
        if state.needsLicense(in: catalog) { space = STSilence }
        else { space = flying ? cabin : interior?.acousticSpace ?? STSilence }
    }

    // One notification per transition. In particular an instant connection
    // cannot play three departures or compete with a failed order for attention.
    static func cues(from old: GameState, to change: CommandTransition, catalog: GameCatalog) -> [STCue] {
        guard case .accepted(let receipt) = change.result else { return [STReject] }
        let next = change.state
        let reports = next.orders.entries.prefix { $0.id > (old.orders.latest?.id ?? 0) }
        if reports.contains(where: { $0.kind == .stopped }) { return [STStopped] }
        if reports.contains(where: { $0.kind == .filled }) { return [STTrade] }

        let before = SoundScene(old, catalog)
        let after = SoundScene(next, catalog)
        if next.activeJourney != nil, next.activeJourney?.id != old.activeJourney?.id {
            return next.isPaused ? [STConfirm] : [STDeparture]
        }
        if let run = next.beltFlight {
            if old.beltFlight == nil { return next.isPaused ? [STConfirm] : [STDeparture] }
            if old.currentTime < run.loaded, next.currentTime >= run.loaded { return [STTrade] }
        }
        if let booking = next.passage, next.currentTime >= booking.leg.departure,
           old.passage?.leg != booking.leg || old.currentTime < booking.leg.departure {
            return [STDeparture]
        }
        if let port = after.port,
           !change.events.isEmpty || (old.passage != nil && next.passage != nil && before.port != after.port) {
            return [STDocking, port.call]
        }
        if reports.contains(where: { $0.kind == .price }) { return [STPrice] }
        switch receipt {
        case .bought, .sold, .soldManifest: return [STTrade]
        case .clockPaused(let paused): return [paused ? STPause : STResume]
        case .surrendered, .ordersCancelled, .refunded: return [STClose]
        case .licenseSigned, .refueled, .outfitted, .serviced, .customized, .purchased, .booked, .scheduled, .watchUpdated:
            return [STConfirm]
        case .parked, .boarded: return [STSelect]
        case .postcardSent: return [STTransmit]
        case .timeAdvanced:
            if next.captain?.log.count != old.captain?.log.count ||
                (next.campaigns != old.campaigns && next.correspondence != old.correspondence) { return [STMessage] }
            if let news = next.world?.history.first, news.id != old.world?.history.first?.id {
                let destination = next.activeJourney?.destination ?? next.passage?.leg.destination ?? next.player.currentStation
                if news.scope == .system || news.impacts.contains(where: { $0.station == destination }) {
                    return [STWire]
                }
            }
            return []
        case .supplyUpdated: return [STMessage]
        case .departed, .shiftStarted, .ordersRead, .logRead: return []
        }
    }

    static func needsSummary(from old: GameState, to next: GameState, events: [GameEvent]) -> Bool {
        !events.isEmpty || old.orders.latest?.id != next.orders.latest?.id ||
        old.captain?.log.count != next.captain?.log.count || (old.campaigns != next.campaigns && old.correspondence != next.correspondence) ||
        old.world?.history.first?.id != next.world?.history.first?.id ||
        old.activeJourney?.id != next.activeJourney?.id || old.passage?.legIndex != next.passage?.legIndex
    }
}
