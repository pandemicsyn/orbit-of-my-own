import GameCore
import OrbitalMechanics
import SwiftUI

@MainActor
struct TransitView: View {
    let store: GameStore
    let journey: ActiveJourney
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        GeometryReader { proxy in
            let wide = PortLayoutPolicy.layout(
                horizontalSizeClass: horizontalSizeClass, containerWidth: proxy.size.width
            ) == .wide || (proxy.size.height < 500 && proxy.size.width > 620)
            Group {
                if wide {
                    HStack(spacing: 0) {
                        chart
                        telemetry(compact: proxy.size.height < 535)
                            .frame(width: min(410, max(310, proxy.size.width * 0.37)))
                    }
                } else {
                    VStack(spacing: 0) {
                        chart.frame(height: proxy.size.height * 0.48)
                        telemetry(compact: true)
                    }
                }
            }
        }
        .foregroundStyle(PortPalette.ink)
        .background(Color(red: 0.008, green: 0.026, blue: 0.045))
    }

    private var chart: some View {
        VStack(spacing: 0) {
            HStack {
                TravelRadio(state: store.state, name: store.state.player.boardedShip?.displayName.uppercased() ?? "IN TRANSIT",
                            symbol: "location.north.fill")
                Spacer()
                if let ship = store.state.player.ownedShips[journey.ship], let hull = store.catalog.hulls[ship.hull] {
                    ShipPlansButton(hull: hull, ship: ship, catalog: store.catalog, compact: true)
                }
                CaptainKey(record: store.state.captain)
                WireButton(state: store.state, small: true)
            }
            .font(.system(.caption, design: .monospaced, weight: .bold))
            .padding(.horizontal, 16)
            .frame(minHeight: 40)
            .background(PortPalette.deepSteel)

            OrbitalMapView(
                catalog: store.catalog, origin: journey.origin, destination: journey.destination,
                clock: store.mapClock, journey: journey,
                markerAsset: store.state.player.boardedShip.flatMap { vessel in
                    store.catalog.hulls[vessel.hull].map { ShipFinish($0, ship: vessel, map: true) }
                },
                events: store.state.liveEvents
            )
        }
    }

    private func telemetry(compact: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: compact ? 14 : 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.catalog.stations[journey.destination]?.displayName ?? journey.destination.rawValue)
                        .font(.system(size: compact ? 23 : 29, weight: .bold, design: .rounded))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("From \(store.catalog.stations[journey.origin]?.displayName ?? journey.origin.rawValue)")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                }
                if let notice = store.persistenceNotice {
                    PersistenceNotice(notice: notice, dismiss: store.dismissPersistenceNotice)
                }
                FlightProgress(
                    departure: journey.departedAt.elapsedSeconds, arrival: journey.arrivesAt.elapsedSeconds,
                    clock: store.mapClock,
                    trajectory: store.catalog.trajectory(
                        from: journey.origin, to: journey.destination,
                        departure: journey.departedAt.elapsedSeconds, arrival: journey.arrivesAt.elapsedSeconds
                    ), contract: journey.manifest.contract
                )

                TravelSpeed(store: store)
                    .portHint(timeHint, automatic: .flight(journey.id))
                WireAdvisory(state: store.state, catalog: store.catalog, destination: journey.destination, arrival: journey.arrivesAt, offer: journey.manifest.contract)
                Divider().overlay(PortPalette.seam)
                manifest
                Divider().overlay(PortPalette.seam)

                VStack(alignment: .leading, spacing: 10) {
                    row("Departed", GameTimeText.stamp(journey.departedAt))
                    row("Docking", GameTimeText.stamp(journey.arrivesAt))
                    row("Burn profile", journey.burnProfile.rawValue.capitalized)
                    if let ship = store.state.player.ownedShips[journey.ship] {
                        let elapsed = journey.arrivesAt.elapsedSeconds - journey.departedAt.elapsedSeconds
                        let wear = ship.wear(for: journey.burnProfile, duration: elapsed)
                        row("Arrival condition", "\(ship.condition - wear)% · \(wear) wear")
                        if let system = ship.system { row("Builder mount", system.spec.name) }
                    }
                    row("Fuel committed", "\(journey.fuelCommitted) units")
                    row("Arrival reserve", "\(journey.projectedArrivalFuel) units")
                    row("Alignment", journey.alignment.rawValue.capitalized)
                }

                if let ship = store.state.player.ownedShips[journey.ship],
                   Double(journey.projectedArrivalFuel) < Double(ship.fuelCapacity) * 0.2 {
                    Label("Low arrival reserve. Refuel before the next leg.", systemImage: "fuelpump.exclamationmark")
                        .font(.caption).foregroundStyle(PortPalette.warning)
                }
                #if DEBUG
                Button("Advance to arrival") { store.send(.advanceTime(to: journey.arrivesAt)) }
                    .buttonStyle(StationKeyStyle())
                    .help("Debug time-compression control")
                #endif
            }
            .padding(compact ? 16 : 23)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(PortPalette.instrument)
    }

    private var timeHint: PortHint? {
        guard store.state.orders.active == nil, store.persistenceNotice == nil else { return nil }
        return PortHint(.time, store.state.isPaused
            ? "Time is frozen. Use Resume to continue the flight, then choose ×100 to reach port sooner."
            : "Use ×100 to reach port sooner. Pause freezes time, even while you’re away.")
    }

    private var manifest: some View {
        let load = journey.manifest
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Manifest", detail: "\(journey.projectedArrivalFuel) fuel on arrival")
            if let service = load.passengers {
                let booking = service.booking
                Label(booking.seatLabel + " · " + booking.baggageLabel, systemImage: "person.2.fill")
                    .font(.callout.bold()).foregroundStyle(PortPalette.brass)
                CabinList(booking: booking)
                row("Cabin fares", booking.fare.credits)
                if service.payout > booking.fare { row("Early arrival bonus", booking.bonus.credits) }
                let margin = DeliveryMargin(arriving: journey.arrivesAt, by: booking.dueAt)
                AccountLine("Connection margin", margin.label, color: margin.color)
            } else if let job = load.contract {
                Label(job.lane.name, systemImage: "lock.fill")
                    .font(.callout.bold()).foregroundStyle(PortPalette.brass)
                if let guest = load.passenger {
                    HStack(spacing: 10) {
                        CabinPortrait(guest: guest, side: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(guest.name).font(.callout.bold())
                            Text(guest.role + "  ·  Passenger aboard")
                                .font(.caption).foregroundStyle(PortPalette.keyLight)
                        }
                    }
                    row("Cabin fare", guest.fare.credits)
                }
                let freight = job.freightPayout(at: journey.arrivesAt)
                row("Locked · \(job.quantity) × \(store.catalog.good(job.commodity))", freight.credits)
                row("Deliver by", GameTimeText.deadline(job.dueAt))
            } else if let units = load.sponsoredFuel {
                row("Sealed crate · 1 hold", FlightManifest.sponsorshipPay.credits)
                row("Authority fuel", "\(units) units")
            } else if load.cargo.isEmpty {
                Text("Empty transfer").font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            ForEach(load.cargo, id: \.commodity) { item in
                row("\(item.quantity) × \(store.catalog.good(item.commodity))", "\(item.cost.credits) cost")
            }
            ForEach(load.forecastSales.filter { $0.kind == .spot }, id: \.basis.commodity) { sale in
                row("Spot est. · \(sale.basis.quantity) × \(store.catalog.good(sale.basis.commodity))", sale.proceeds.credits)
            }
            if load.keepExtras == true {
                Text("Keep \((load.quantity - load.forecastQuantity).itemCount) aboard at arrival.")
                    .font(.caption).foregroundStyle(PortPalette.instrumentBlue)
            } else if load.quantity > load.forecastQuantity {
                Text("\((load.quantity - load.forecastQuantity).itemCount) may remain unsold.")
                    .font(.caption).foregroundStyle(PortPalette.warning)
            }
            AccountLine("Estimated net", load.forecastNet.netText, color: load.forecastNet.netColor)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(.callout).foregroundStyle(PortPalette.secondaryInk)
            Spacer()
            Text(value)
                .font(.system(.callout, design: .monospaced, weight: .semibold))
                .multilineTextAlignment(.trailing)
        }
    }
}

/// Only the small progress display needs SwiftUI refreshes between simulation
/// ticks. The ship follows the same monotonic clock at SpriteKit frame rate.
struct FlightProgress: View {
    let departure: Int64
    let arrival: Int64
    let clock: OrbitalClock
    let trajectory: TransferTrajectory?
    var contract: FreightOffer?
    var isPreview = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: clock.rate == 0)) { _ in
            let duration = Double(max(1, arrival - departure))
            let remaining = min(duration, max(0, Double(arrival) - clock.current))
            let fraction = 1 - remaining / duration
            VStack(spacing: 10) {
                HStack {
                    Text(phase(at: fraction))
                        .font(.headline)
                    Spacer()
                    Text("\(GameTimeText.percentComplete(fraction))%")
                        .font(.system(.title3, design: .monospaced, weight: .bold))
                        .foregroundStyle(PortPalette.brass)
                }
                if let contract, let terms = contract.terms(at: GameTime(elapsedSeconds: arrival)) {
                    let spare = terms.cutoff.elapsedSeconds - arrival
                    let tier = terms.cutoff == contract.priorityBy ? "Priority" : terms.cutoff == contract.earlyBy ? "Early" : "Base"
                    HStack {
                        Label("\(tier) · \(terms.payout.credits)", systemImage: isPreview ? "timer" : "lock.fill")
                            .foregroundStyle(PortPalette.good)
                        Spacer(minLength: 4)
                        Text(spare > 0 ? "\(GameTimeText.interval(spare)) to spare" : "At cutoff")
                            .foregroundStyle(PortPalette.secondaryInk)
                    }
                    .font(.caption.weight(.semibold))
                    .accessibilityElement(children: .combine)
                }
                ProgressView(value: fraction)
                    .tint(PortPalette.brass)
                    .accessibilityLabel("Flight progress")
                HStack {
                    Text("\(GameTimeText.interval(Int64(remaining))) left")
                    Spacer()
                    if isPreview {
                        Text("Flight preview")
                    } else if clock.rate > 0 {
                        let realSeconds = Int(ceil(remaining / clock.rate))
                        Text(String(format: "%d:%02d at this speed", realSeconds / 60, realSeconds % 60))
                    }
                }
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(PortPalette.secondaryInk)
                if let sample = trajectory?.telemetry(atProgress: fraction) {
                    HStack(spacing: 6) {
                        Label(String(format: "%.2f AU", sample.radiusAU), systemImage: "sun.max")
                            .accessibilityLabel("Distance from Sun")
                            .accessibilityValue(String(format: "%.2f astronomical units", sample.radiusAU))
                        Spacer()
                        Label(String(format: "%.1f km/s", sample.speedKMPerSecond), systemImage: "gauge.with.dots.needle.67percent")
                            .accessibilityLabel("Flight speed")
                            .accessibilityValue(String(format: "%.1f kilometres per second", sample.speedKMPerSecond))
                    }
                    .font(.system(.caption, design: .monospaced, weight: .medium))
                    .foregroundStyle(PortPalette.ink)
                }
            }
            .padding(13)
            .background(PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private func phase(at fraction: Double) -> String {
        switch fraction {
        case ..<0.05: "Departure"
        case ..<0.93: "Ion cruise"
        case ..<1: "Approach"
        default: "Rendezvous"
        }
    }
}

struct TravelSpeed: View {
    @Environment(\.consoleSound) private var console
    let store: GameStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Time compression").font(.callout.bold())
                Spacer()
                Text(store.isClockRunning ? store.clockSpeed.label : "Paused")
                    .font(.system(.callout, design: .monospaced, weight: .bold))
                    .foregroundStyle(PortPalette.brass)
            }
            Picker("Time compression", selection: Binding(
                get: { store.clockSpeed }, set: { speed in
                    if speed != store.clockSpeed { console() }
                    store.setClockSpeed(speed)
                }
            )) {
                ForEach(GameClockSpeed.allCases, id: \.self) { speed in
                    Text(speed.label).tag(speed)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            Text(store.state.orders.active == nil ? "Returns to ×1 at docking. Offline travel runs at ×1."
                 : "Applies through this route. Offline travel runs at ×1.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
        }
    }
}
