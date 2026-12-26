import GameCore
import OrbitalMechanics
import SwiftUI

/// Structural classes inherit the bridge even if an industrial charter
/// changes the builder, the finish, the list price or the sound profile.
enum BridgeSize: String, CaseIterable, Sendable {
    case small, medium, large

    init(_ tier: ShipTier) {
        switch tier {
        case .starter, .small: self = .small
        case .medium: self = .medium
        case .large, .epic: self = .large
        }
    }

    var frame: String { "deck.\(rawValue).frame" }
    var label: String {
        switch self {
        case .small: "Flight cabin"
        case .medium: "Operations deck"
        case .large: "Command bridge"
        }
    }
}

/// A fractional wall-clock sample never mutates the simulation or replans
/// the flight. Both presentations use these same phase boundaries and ETA.
struct FlightSample: Equatable {
    enum Phase: String {
        case departure = "Departure", cruise = "Ion cruise", approach = "Approach", rendezvous = "Rendezvous"
    }
    static let clear = 0.05
    static let approach = 0.93
    let fraction: Double
    let remaining: Double
    let phase: Phase

    init(departure: Int64, arrival: Int64, elapsed: Double) {
        let duration = max(1, Double(arrival) - Double(departure))
        remaining = min(duration, max(0, Double(arrival) - elapsed))
        fraction = 1 - remaining / duration
        switch fraction {
        case ..<Self.clear: phase = .departure
        case ..<Self.approach: phase = .cruise
        case ..<1: phase = .approach
        default: phase = .rendezvous
        }
    }
}

struct FlightDisplay {
    let flight: ActiveJourney
    let ship: ShipState?
    let model: ShipHullDefinition?
    let trajectory: TransferTrajectory?
    let cabin: BridgeSize?
    let scenery: BridgeScene.Route?
    let aboard: Int
    let dedicated: Int
    let payment: Int
    let deadline: GameTime?

    init(_ flight: ActiveJourney, state: GameState, catalog: GameCatalog) {
        self.flight = flight
        let vessel = state.player.ownedShips[flight.ship]
        let hull = vessel.flatMap { catalog.hulls[$0.hull] }
        ship = vessel
        model = hull
        let size = hull.map { BridgeSize($0.tier) }
        cabin = size
        let cargo = flight.manifest
        let bay = vessel?.configuration.bay
        var volume = cargo.sealedUnits
        var reserved = 0
        for lot in cargo.cargo {
            let units = (catalog.commodities[lot.commodity]?.cargoUnitsPerItem ?? 1) * lot.quantity
            volume += units
            if catalog.accepts(lot.commodity, in: bay) { reserved += units }
        }
        aboard = volume
        dedicated = min(reserved, bay?.capacity ?? 0)
        // A combined crossing pays the job and the fares, each once. Signed
        // through freight due at this port pays on its own terms too. The
        // tighter of the two deadlines sets the margin shown in flight.
        let fares = cargo.passengers?.payout ?? 0
        let job = cargo.contract?.payout(at: flight.arrivesAt)
        let base = job.map { Int(clamping: Int128($0) + Int128(fares)) } ?? (cargo.passengers != nil ? fares :
            (cargo.sponsored ? FlightManifest.sponsorshipPay : 0))
        payment = Int(clamping: Int128(base) + Int128(cargo.forecastThroughPayment))
        deadline = [cargo.contract?.dueAt, cargo.passengers?.booking.dueAt].compactMap { $0 }.min()
        trajectory = catalog.trajectory(from: flight.origin, to: flight.destination,
                                        departure: flight.departedAt.elapsedSeconds,
                                        arrival: flight.arrivesAt.elapsedSeconds)
        if let size, let start = catalog.stations[flight.origin], let end = catalog.stations[flight.destination] {
            scenery = .init(flight, size: size, from: start.body, to: end.body)
        } else { scenery = nil }
    }

    var margin: DeliveryMargin? { deadline.map { DeliveryMargin(arriving: flight.arrivesAt, by: $0) } }
    var assignment: String {
        let cargo = flight.manifest
        if let passenger = cargo.passenger { return passenger.name }
        if let job = cargo.contract, let party = cargo.passengers { return job.lane.name + " · " + party.booking.seatLabel }
        if let job = cargo.contract { return job.lane.name }
        if let party = cargo.passengers { return party.booking.seatLabel }
        if cargo.sponsored { return "Sealed crate" }
        if cargo.forecastThroughPayment > 0 { return "Signed freight" }
        return cargo.quantity == 0 ? "Empty transfer" : "Open cargo"
    }
}

struct DeckStrip: View {
    let display: FlightDisplay
    let catalog: GameCatalog
    let compact: Bool

    var body: some View {
        let load = display.flight.manifest
        HStack(spacing: 12) {
            if let guest = load.passenger, !compact {
                CabinPortrait(guest: guest, side: 40).accessibilityHidden(true)
            }
            if let ship = display.ship, let model = display.model {
                line(model.displayName, display.assignment)
                if let bay = ship.configuration.bay {
                    line(catalog.bayLabel(bay), "\(display.dedicated)/\(bay.capacity)")
                } else if model.passengerSeats(on: ship) > 0 {
                    line("Cabin", "\(load.passengerCount)/\(model.passengerSeats(on: ship))")
                }
                let general = ship.cargoCapacity - (ship.configuration.bay?.capacity ?? 0)
                line(ship.configuration.bay == nil ? "Hold" : "General", "\(display.aboard - display.dedicated)/\(general)")
                if !compact {
                    line("Reserve", "\(display.flight.projectedArrivalFuel) fuel")
                }
            }
        }
        .padding(.vertical, compact ? 8 : 12).padding(.horizontal, compact ? 12 : 18)
        .background(PortPalette.instrument)
        .overlay(alignment: .top) { DockRule() }
        .accessibilityElement(children: .combine)
    }

    private func line(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(name, tone: PortPalette.instrumentBlue)
            Text(value).font(.system(.callout, design: .monospaced, weight: .semibold))
                .foregroundStyle(PortPalette.ink)
        }
        .lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading)
    }
}
