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
        case .stillwater: STStillwater
        case .farSound: STFarSound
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
        case .stillwater: STStillwaterCall
        case .farSound: STFarSoundCall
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
        case .stillwater: "Stillwater tide desk. You’re on the sheltered side. Keep the intake lane clear."
        case .farSound: "Far Sound receiving. Lock confirmed. The skimmers have the upper rail."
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
        case .gasCarrier: STGasCarrier
        case .gasDepot: STGasDepot
        case .express: STExpress
        case .lineFreight: STLineFreight
        case .diplomatic: STDiplomatic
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
    static func cues(for change: CommandTransition, catalog: GameCatalog) -> [STCue] {
        guard case .accepted(let receipt) = change.result else { return [STReject] }
        let next = change.state
        let report = change.report
        if report.reported(.stopped) { return [STStopped] }
        if report.reported(.filled) { return [STTrade] }
        if report.contains(.departed) { return next.isPaused ? [STConfirm] : [STDeparture] }
        if report.contains(.oreLoaded) { return [STTrade] }
        if report.contains(.passageDeparted) { return [STDeparture] }
        let connection = report.contains(.passageChanged) && (next.passage?.legIndex ?? 0) > 0
        if !report.arrivals.isEmpty || connection, let port = SoundScene(next, catalog).port {
            return [STDocking, port.call]
        }
        if report.reported(.price) { return [STPrice] }
        switch receipt {
        case .bought, .sold, .soldManifest: return [STTrade]
        case .clockPaused(let paused): return [paused ? STPause : STResume]
        case .surrendered, .freightReleased, .ordersCancelled, .refunded, .standingPresetDeleted: return [STClose]
        case .licenseSigned, .refueled, .outfitted, .serviced, .customized, .purchased, .booked, .scheduled, .watchUpdated,
             .standingPresetSaved:
            return [STConfirm]
        case .parked, .boarded, .targetChanged: return [STSelect]
        case .postcardSent: return [STTransmit]
        case .timeAdvanced:
            if report.contains(.captainLog) || report.contains(.correspondence) { return [STMessage] }
            if report.contains(.localNews) { return [STWire] }
            return []
        case .supplyUpdated: return [STMessage]
        case .departed, .shiftStarted, .ordersRead, .logRead, .voyagePlanSaved: return []
        }
    }
}
