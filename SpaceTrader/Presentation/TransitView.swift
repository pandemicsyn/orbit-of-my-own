import GameCore
import OrbitalMechanics
import SwiftUI

@MainActor
struct TransitView: View {
    let store: GameStore
    let journey: ActiveJourney
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @Environment(\.berthObscured) private var obscured
    @SceneStorage("orbit.crossing.onDeck") private var onDeck = true
    private static let ready = Set(BridgeSize.allCases.filter { ShipPainter.source($0.frame) != nil })

    var body: some View {
        let display = FlightDisplay(journey, state: store.state, catalog: store.catalog)
        GeometryReader { proxy in
            let wide = (proxy.size.width >= 1.04 * proxy.size.height && PortLayoutPolicy.layout(
                horizontalSizeClass: horizontalSizeClass, containerWidth: proxy.size.width
            ) == .wide) || (proxy.size.height < 500 && proxy.size.width > 620)
            Group {
                if wide {
                    HStack(spacing: 0) {
                        glass(display)
                        telemetry(display, compact: proxy.size.height < 705)
                            .frame(width: min(410, max(310, proxy.size.width * 0.37)))
                    }
                } else {
                    VStack(spacing: 0) {
                        glass(display).frame(height: min(proxy.size.height * 0.49, proxy.size.width * 0.84 + 85))
                        telemetry(display, compact: true)
                    }
                }
            }
        }
        .foregroundStyle(PortPalette.ink)
        .background(Color(red: 0.008, green: 0.026, blue: 0.045))
    }

    private func glass(_ display: FlightDisplay) -> some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 570
            let canShow = display.scenery.map { Self.ready.contains($0.size) } ?? false
            VStack(spacing: 0) {
                HStack(spacing: compact ? 5 : 12) {
                    if canShow {
                        Selector(choices: [true, false], selection: $onDeck) { $0 ? "Deck" : "Chart" }
                            .frame(width: compact ? 137 : 173)
                            .accessibilityIdentifier("flight.display")
                    }
                    if !compact {
                        TravelRadio(state: store.state, name: display.ship?.displayName.uppercased() ?? "IN TRANSIT",
                                    symbol: "location.north.fill")
                    }
                    Spacer(minLength: 0)
                    if let ship = display.ship, let hull = display.model {
                        ShipPlansButton(hull: hull, ship: ship, catalog: store.catalog, compact: true)
                    }
                    CaptainKey(record: store.state.captain)
                    WireButton(state: store.state, small: true)
                }
                .font(.system(.caption, design: .monospaced, weight: .bold))
                .padding(.horizontal, compact ? 7 : 14).padding(.vertical, 6)
                .background(PortPalette.deepSteel)
                DockRule()
                if onDeck, canShow, let frame = display.scenery {
                    GeometryReader { aperture in
                        if aperture.size.width > 0 && aperture.size.height > 0 {
                            BridgeSurface(route: frame, path: display.trajectory, clock: store.mapClock,
                                          size: aperture.size, reduced: reduced, suspended: phase != .active || obscured)
                                .allowsHitTesting(false)
                        }
                    }
                    .clipped()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(frame.size.label) · \(store.catalog.portName(journey.origin)) to \(store.catalog.portName(journey.destination))")
                    .accessibilityIdentifier("flight.deck")
                } else {
                    OrbitalMapView(
                        catalog: store.catalog, origin: journey.origin, destination: journey.destination,
                        clock: store.mapClock, journey: journey,
                        markerAsset: display.model.map { ShipFinish($0, ship: display.ship, map: true) },
                        events: store.state.liveEvents
                    )
                }
                if proxy.size.height >= 313 {
                    DeckStrip(display: display, catalog: store.catalog, compact: compact)
                }
            }
            .overlay { GuideSubtitle(forLesson: .time) }
        }
    }

    private func telemetry(_ display: FlightDisplay, compact: Bool) -> some View {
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
                    trajectory: display.trajectory, contract: journey.manifest.contract
                )
                VStack(spacing: 8) {
                    AccountLine("Docking", GameTimeText.stamp(journey.arrivesAt))
                    if journey.manifest.isCombined, let job = journey.manifest.contract, let party = journey.manifest.passengers {
                        // Each commitment keeps its own deadline and payment.
                        let delivery = DeliveryMargin(arriving: journey.arrivesAt, by: job.dueAt)
                        let connection = DeliveryMargin(arriving: journey.arrivesAt, by: party.booking.dueAt)
                        AccountLine("Freight due margin", delivery.label, color: delivery.color)
                        AccountLine("Passenger connection margin", connection.label, color: connection.color)
                        AccountLine("Fares · " + party.booking.seatLabel, party.payout.credits, color: PortPalette.good)
                    } else if let margin = display.margin {
                        AccountLine(journey.manifest.passengers == nil ? "Freight due margin" : "Passenger connection margin",
                                    margin.label, color: margin.color)
                    }
                    if display.payment > 0, journey.manifest.contract == nil {
                        AccountLine("Signed payment", display.payment.credits, color: PortPalette.good)
                    }
                }

                TravelSpeed(store: store)
                    .portHint(timeHint, automatic: .flight(journey.id))
                WireAdvisory(state: store.state, catalog: store.catalog, destination: journey.destination, arrival: journey.arrivesAt, offer: journey.manifest.contract)
                Divider().overlay(PortPalette.seam)
                manifest
                Divider().overlay(PortPalette.seam)

                VStack(alignment: .leading, spacing: 10) {
                    row("Departed", GameTimeText.stamp(journey.departedAt))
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
            // A public party and a direct job can share one crossing: each
            // gets its own block, named and paid on its own terms. A charter
            // guest rides with the job and is never a second party.
            ForEach(Self.sections(load), id: \.self) { section in
                switch section {
                case .party: if let service = load.passengers { party(service) }
                case .job: if let job = load.contract { directJob(job, guest: load.passenger) }
                case .sponsored:
                    if let units = load.sponsoredFuel {
                        row("Sealed crate · 1 hold", FlightManifest.sponsorshipPay.credits)
                        row("Authority fuel", "\(units) units")
                    }
                case .empty:
                    Text("Empty transfer").font(.callout).foregroundStyle(PortPalette.secondaryInk)
                }
            }
            // Free cargo only: signed units are listed with their buyer and
            // the direct job's units in its Locked row.
            let held = store.state.consignments.filter { $0.ship == journey.ship }
            ForEach(Self.freeRows(load, signed: held), id: \.item) { row in
                self.row("\(row.units) × \(store.catalog.good(row.item))", row.cost.map { "\($0.credits) cost" } ?? "free")
            }
            // Signed freight rides protected to its own buyer: paid here on
            // its signed terms, or carried on and still owed further on.
            ForEach(store.state.consignments.filter { $0.ship == journey.ship }) { lot in
                let here = lot.destination == journey.destination
                let pay = lot.offer.payout(at: journey.arrivesAt)
                row("Signed · \(lot.basis.quantity) × \(store.catalog.good(lot.basis.commodity)) for \(store.catalog.portName(lot.destination))",
                    here ? (pay > 0 ? PaymentText.paid(pay, base: lot.offer.lane.payment) + " here" : "Late · unpaid")
                         : "Owed by " + GameTimeText.day(lot.dueAt))
                    .accessibilityIdentifier("transit.signed")
            }
            ForEach(load.forecastSales.filter { $0.kind == .spot }, id: \.basis.commodity) { sale in
                row("Spot est. · \(sale.basis.quantity) × \(store.catalog.good(sale.basis.commodity))", sale.proceeds.credits)
            }
            let unsold = Self.unsold(load, signed: held, landing: journey.destination)
            if load.keepExtras == true, unsold > 0 {
                Text("Keep \(unsold.itemCount) aboard at arrival.")
                    .font(.caption).foregroundStyle(PortPalette.instrumentBlue)
            } else if unsold > 0 {
                Text("\(unsold.itemCount) may remain unsold.")
                    .font(.caption).foregroundStyle(PortPalette.warning)
            }
            AccountLine("Estimated net", load.forecastNet.netText, color: load.forecastNet.netColor)
        }
    }

    enum ManifestSection: Hashable { case party, job, sponsored, empty }

    /// The work blocks a manifest shows, in order: the public party, then
    /// the direct job. A sealed crate or an empty transfer only stands alone.
    static func sections(_ load: FlightManifest) -> [ManifestSection] {
        var sections: [ManifestSection] = []
        if load.passengers != nil { sections.append(.party) }
        if load.contract != nil { sections.append(.job) }
        if sections.isEmpty {
            if load.sponsoredFuel != nil { sections.append(.sponsored) } else if load.cargo.isEmpty { sections.append(.empty) }
        }
        return sections
    }

    private func party(_ service: PassengerFlight) -> some View {
        let booking = service.booking
        return VStack(alignment: .leading, spacing: 6) {
            Label(booking.seatLabel + " · " + booking.baggageLabel, systemImage: "person.2.fill")
                .font(.callout.bold()).foregroundStyle(PortPalette.brass)
            CabinList(booking: booking)
            row("Cabin fares", booking.fare.credits)
            if service.payout > booking.fare { row("Early arrival bonus", booking.bonus.credits) }
            row("Connect by", GameTimeText.deadline(booking.dueAt))
        }
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transit.party")
    }

    private func directJob(_ job: FreightOffer, guest: CabinBooking?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(job.lane.name, systemImage: "lock.fill")
                .font(.callout.bold()).foregroundStyle(PortPalette.brass)
            if let guest {
                HStack(spacing: 10) {
                    CabinPortrait(guest: guest, side: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(guest.name).font(.callout.bold())
                        Text(guest.role + "  ·  Passenger aboard")
                            .font(.caption).foregroundStyle(PortPalette.keyLight)
                    }
                }
                row("Cabin fare", (job.payout(at: journey.arrivesAt) > 0 ? guest.fare : 0).credits)
            }
            row("Locked · \(job.quantity) × \(store.catalog.good(job.commodity))", job.freightPayout(at: journey.arrivesAt).credits)
            row("Deliver by", GameTimeText.deadline(job.dueAt))
        }
        .padding(.bottom, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transit.job")
    }

    /// Free units of each good: the manifest less signed freight and the
    /// direct job's load. Cost shows only where no other lot is mixed in.
    static func freeRows(_ load: FlightManifest, signed: [Consignment]) -> [(item: CommodityID, units: Int, cost: Int?)] {
        load.cargo.compactMap { item in
            var taken = signed.filter { $0.basis.commodity == item.commodity }.reduce(0) { $0 + $1.basis.quantity }
            if let job = load.contract, job.commodity == item.commodity { taken += job.quantity }
            let free = item.quantity - min(item.quantity, taken)
            return free > 0 ? (item.commodity, free, taken == 0 ? item.cost : nil) : nil
        }
    }

    /// Units that may land without a buyer: the manifest less every
    /// forecast sale (job, signed freight paid here, spot) and signed
    /// freight riding on to a later port, as the engine counts it.
    static func unsold(_ load: FlightManifest, signed: [Consignment], landing: StationID) -> Int {
        let onward = signed.filter { $0.destination != landing }.reduce(0) { $0 + $1.basis.quantity }
        return max(0, load.quantity - load.forecastQuantity - onward)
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
            let sample = FlightSample(departure: departure, arrival: arrival, elapsed: clock.current)
            let remaining = sample.remaining
            let fraction = sample.fraction
            VStack(spacing: 10) {
                HStack {
                    Text(sample.phase.rawValue)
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
                        if tier != "Base" || isPreview {
                            Text((tier == "Base" ? "Due " : "Bonus ") + (spare > 0 ? "+\(GameTimeText.interval(spare))" : "at cutoff"))
                                .foregroundStyle(PortPalette.secondaryInk)
                        }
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
                        let realSeconds = Int64(ceil(remaining / clock.rate))
                        Text("\(GameTimeText.wallCountdown(realSeconds)) at this speed")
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

}

struct TravelSpeed: View {
    let store: GameStore

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                InstrumentLabel("Time compression", tone: PortPalette.instrumentBlue)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityHidden(true) // The selector carries the name.
                Spacer(minLength: 6)
                Text(store.isClockRunning ? store.clockSpeed.label : "Paused")
                    .font(.system(.callout, design: .monospaced, weight: .bold))
                    .foregroundStyle(PortPalette.brass)
            }
            // The selector sounds once for a changed speed.
            Selector("Time compression", choices: GameClockSpeed.allCases,
                     selection: Binding(get: { store.clockSpeed }, set: { store.setClockSpeed($0) }),
                     key: { "clock.compression.\($0.rawValue)" }) { $0.label }
                .consoleHelp("Change how quickly time passes during this flight. Fuel use and arrival date stay the same.")
            Text(store.state.orders.active == nil ? "Returns to ×1 at docking. Offline travel runs at ×1."
                 : "Applies through this route. Offline travel runs at ×1.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
