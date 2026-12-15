import GameCore
import SwiftUI

extension WorldEventKind {
    var shortName: String {
        switch self {
        case .storm: "Solar flare"
        case .strike: "Strike"
        case .conveyor: "Ice line"
        case .dust: "Dust season"
        case .lift: "Lift outage"
        case .heat: "Coolant"
        case .convoy: "Convoy"
        case .relay: "Relay"
        case .scrap: "Salvage"
        case .ice: "Ice seam"
        case .yard: "Ring works"
        case .festival: "Festival"
        case .migration: "Settlers"
        case .printer: "Printing"
        case .foundry: "Casting"
        case .orchard: "Citrus"
        }
    }

    var guideTitle: String {
        switch self {
        case .storm: "Solar flares"
        case .strike: "Dock worker strikes"
        case .conveyor: "Ice conveyor failure"
        case .dust: "Martian dust season"
        case .lift: "Cloud lift outage"
        case .heat: "Helios heat wave"
        case .convoy: "Relief convoy"
        case .relay: "The Grand Relay"
        case .scrap: "Salvage dividend"
        case .ice: "Blue ice discovery"
        case .yard: "Lunar ring expansion"
        case .festival: "Lantern festival"
        case .migration: "Settlement boom"
        case .printer: "Turbine printing"
        case .foundry: "Lattice casting"
        case .orchard: "Orbital orchards"
        }
    }

    var tip: String {
        switch self {
        case .storm: "C, M, X and X+ flares draw progressively larger reserves of propellant cells. Mercury feels the steepest draw. Callisto is last and least exposed. Look for bids before the reserves return."
        case .strike: "Heavy crews can walk out at five ports. New outbound ore and machinery jobs pause and outside carriers stop moving those goods. Old agreements, hand trades, fuel and passenger service stay open."
        case .conveyor: "Fewer loads of ice reach the Ceres tanks. Bring parts from Mars on the funded run to cut up to 120 days from a 180-day shutdown."
        case .dust: "Martian farms lose sunlight and canteens turn to the exchange. Watch the food reserve and look for a priority shipment from Earth-Luna."
        case .lift: "The same outage hits three markets. Venus loses food output and needs parts. Mercury loses access to fresh produce. A repair run restores both routes sooner."
        case .heat: "Helios draws water to keep its foundries running. A short flight from Venus can beat the rush and bring the cooling loop back online."
        case .convoy: "Below 70% of target, the port with the thinnest food reserve can draw a convoy. Deliver before the influx or buy after it arrives."
        case .relay: "Collectors chase commemorative stamps from Mercury to Callisto. The demand for mail pods travels outward, with separate bonuses for each funded leg."
        case .scrap: "Breakers sell iron from old hulls, beginning in the outer system. Cheap ore reaches one port after another. A locked delivery protects you from falling bids."
        case .ice: "Callisto releases water from a fresh seam while crews buy machinery. Check the price of cutters before committing to the long haul."
        case .yard: "The Gateway needs bulk iron to extend its drydocks. Its workshops finance the build by selling surplus machinery."
        case .festival: "Visitors crowd the Venusian garden decks. The kitchens buy food and the post office needs extra pods for souvenirs."
        case .migration: "An incoming charter brings new families to Mars, Ceres or Callisto. Until the habitat is self-sufficient, local stores supply food and water."
        case .printer: "A new ceramic nozzle turns Venus from a machinery buyer into a source of cheap parts. Watch for the first production run to drive bids down within 45 days."
        case .foundry: "A casting process triggers a scramble for machine tools on Mercury and then Earth. A cheap outbound load can suddenly be worth more at home."
        case .orchard: "New low-gravity fruit floods cold stores at Ceres and Callisto. The windfall can send food prices tumbling in the first 45 days."
        }
    }
}

extension WorldEvent {
    /// An authored story borrows a calendar slot. Describe its effect on
    /// this specific listing, including each port's delay, on the exchange.
    func marketLabel(at time: GameTime, port: StationID, item: CommodityID) -> String {
        guard source?.isBundled == false else { return kind.shortName }
        switch phase(at: time, port: port, commodity: item) {
        case .forecast: return "Forecast"
        case .recovery: return "Easing"
        case .closed: return "Closed"
        case .active:
            guard let impact = impacts.first(where: { $0.station == port && $0.commodity == item }) else { return "Wire" }
            let rate = flow(impact, at: time)
            if rate == 0 { return "Wire" }
            return rate < 0 ? "Stock draw" : "New supply"
        }
    }

    var recapName: String { source?.isBundled == false ? headline : kind.shortName }

    /// Keep the original filing on a receipt, even after the headline changes.
    func title(at time: GameTime) -> String {
        if source?.isBundled == false { return headline }
        return switch (kind, phase(at: time)) {
        case (.conveyor, .active): "Ceres ice line halted"
        case (.conveyor, .recovery), (.conveyor, .closed): "Ceres ice line reopens"
        case (.storm, .active): "Solar flare confirmed"
        case (.storm, .recovery), (.storm, .closed): "Solar alert lifted"
        case (.dust, .recovery), (.dust, .closed): "Skies clear over Mars"
        case (.lift, .recovery), (.lift, .closed): "Venus lift back in service"
        case (.heat, .recovery), (.heat, .closed): "Helios restores cooling"
        case (.strike, .recovery), (.strike, .closed): headline + " ends"
        default: headline
        }
    }

    func tone(at time: GameTime, port: StationID? = nil, commodity: CommodityID? = nil) -> Color {
        switch port.map({ phase(at: time, port: $0, commodity: commodity) }) ?? phase(at: time) {
        case .active: kind.isBreakthrough ? PortPalette.keyLight : PortPalette.warning
        case .forecast: PortPalette.instrumentBlue
        case .recovery: PortPalette.good
        case .closed: PortPalette.secondaryInk
        }
    }

    func summary(at port: StationID, now: GameTime, catalog: GameCatalog, offer: FreightOffer?) -> String {
        if let order = offer {
            return "\(order.quantity) × \(catalog.good(order.commodity)) to \(catalog.portName(order.destination)) by \(GameTimeText.day(order.dueAt))."
        }
        if kind == .strike && phase(at: now) == .active { return "New ore and machinery jobs paused. Spot trades remain open." }
        guard let market = impacts.first(where: { $0.station == port }) else { return headline }
        let start = begins(market)
        let goods = catalog.good(market.commodity)
        if now < start { return "\(goods) · \(flow(market, at: start) < 0 ? "Tighter supply" : "More supply") from \(GameTimeText.day(start))." }
        if phase(at: now) == .recovery { return "\(goods) · Recovery through \(GameTimeText.day(endsAt))." }
        let direction = flow(market, at: now) < 0 ? "Stock draw" : "Extra supply"
        return "\(goods) · \(direction) until \(GameTimeText.day(recoversAt))."
    }
}

extension Dock {
    /// A job can remain on the public Wire after the last feasible departure
    /// for this hull. Give the port operator something useful to say instead.
    var dispatch: (event: WorldEvent, offer: FreightOffer?)? {
        let relevant = state.news(at: port)
        let calls = state.board.offers.filter { $0.eventID != nil && $0.isOpen(at: state.currentTime) }
        if !calls.isEmpty {
            let jobs = desk.jobs(to: calls.map(\.destination))
            for event in relevant {
                if let job = jobs.first(where: {
                    $0.offer.eventID == event.id && $0.best?.affordable == true && ($0.best?.forecast.net ?? 0) > 0
                }) { return (event, job.offer) }
            }
        }
        let local = relevant.filter { $0.affects(port) }
        let active = local.filter { $0.phase(at: state.currentTime, port: port) == .active }
        guard let event = active.first(where: { $0.kind == .strike }) ?? active.first ?? local.first else { return nil }
        return (event, nil)
    }
}

struct WireButton: View {
    let state: GameState
    var dock: Dock?
    var harbor: Harbor?
    var small = false
    var keycap = false
    @Environment(\.openWire) private var openWire

    /// Expanding the berth hides the radio. Keep the reason for a shutdown
    /// visible and open that exact report, even if another job ranks higher.
    private var localReport: WorldEvent? {
        guard let dock, dock.layout.expanded else { return nil }
        let active = state.weather(at: dock.port)
        for kind in [WorldEventKind.strike, .storm, .conveyor, .lift, .heat, .dust, .festival, .ice, .yard] {
            if let report = active.first(where: { $0.kind == kind }) { return report }
        }
        return active.first
    }

    private func read() {
        let local = localReport ?? dock?.dispatch?.event ?? state.player.currentStation.flatMap { state.news(at: $0).first }
        if let harbor {
            openWire(local, dock: dock) { port in harbor.passage(port) }
        } else {
            openWire(local, dock: dock)
        }
    }

    var body: some View {
        let count = state.liveEvents.count + state.supplyDecisions.filter { item in
            item.award == nil && !state.liveEvents.contains(where: { $0.id == item.announcement })
        }.count
        Button(action: read) {
            HStack(spacing: 6) {
                if let event = localReport {
                    let grade = event.intensity?.split(separator: " ").first.map { " " + $0 } ?? ""
                    Text((event.source?.isBundled == false ? "REPORT" : event.kind.shortName.uppercased()) + grade)
                        .foregroundStyle(event.tone(at: state.currentTime))
                    Rectangle().fill(PortPalette.seam).frame(width: 1, height: 15)
                }
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: small ? 15 : 13, weight: .bold))
                if !small { Text("WIRE").tracking(1) }
                if count > 0 {
                    Text("\(count)").monospacedDigit()
                        .foregroundStyle(PortPalette.actionInk).padding(.horizontal, 4)
                        .background(PortPalette.brass, in: ClippedPlate(cut: 2))
                }
            }
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            .foregroundStyle(PortPalette.keyLight)
            .padding(.horizontal, small ? 4 : 10)
            .frame(height: 27)
            .background(keycap ? PortPalette.deepSteel.opacity(0.94) : .clear, in: ClippedPlate(cut: 5))
            .overlay { if keycap { ClippedPlate(cut: 5).stroke(PortPalette.brass.opacity(0.5)) } }
            .frame(minWidth: 41, minHeight: 44, alignment: keycap ? .bottom : .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("7", modifiers: .command)
        .accessibilityLabel("System Wire, \(count) live reports")
        .accessibilityValue(localReport?.title(at: state.currentTime) ?? "")
        .accessibilityIdentifier("wire.open")
        .help("System Wire · ⌘7")
    }
}

struct WireDispatch: View {
    let dock: Dock
    let event: WorldEvent
    let offer: FreightOffer?
    let condensed: Bool
    @Environment(\.openWire) private var openWire

    var body: some View {
        let now = dock.state.currentTime
        let phase = event.phase(at: now, port: dock.port)
        let short = dock.compact || condensed
        Button { openWire(event, dock: dock) } label: {
            VStack(alignment: .leading, spacing: short ? 5 : 9) {
                HStack(spacing: 6) {
                    Image(systemName: "waveform")
                    InstrumentLabel([event.intensity, phase.rawValue].compactMap { $0 }.joined(separator: " / "), tone: event.tone(at: now, port: dock.port))
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                }
                .foregroundStyle(event.tone(at: now, port: dock.port))
                Text(event.title(at: now)).font(.system(size: short ? 16 : 19, weight: .bold))
                    .lineLimit(2).minimumScaleFactor(0.8)
                Text(event.summary(at: dock.port, now: now, catalog: dock.catalog, offer: offer))
                    .font(.system(size: short ? 14 : 15, weight: .medium))
                    .foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                if !short {
                    Text("Read dispatch").font(.callout.bold()).foregroundStyle(PortPalette.brass)
                }
            }
            .multilineTextAlignment(.leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("wire.dispatch")
    }
}

/// Timing copy is shared by the selected route, a paid liner and the fare
/// confirmation. Orders shown here never reserve a place on the freight board.
struct WireAdvisory: View {
    let state: GameState
    let catalog: GameCatalog
    let destination: StationID
    let arrival: GameTime
    var offer: FreightOffer?
    var passenger = false
    var withinTank = true
    @Environment(\.openWire) private var openWire

    static func comparison(
        _ event: WorldEvent, port: StationID, arrival: GameTime,
        offer: FreightOffer? = nil, withinTank: Bool = true, onFoot: Bool = false
    ) -> String {
        if !withinTank { return "Beyond tank range on this burn. Report ends \(GameTimeText.day(event.endsAt))." }
        if let order = (offer?.eventID == event.id ? offer : nil) ??
            event.openOrders.first(where: { $0.origin == port }) {
            let gap = order.dueAt.elapsedSeconds - arrival.elapsedSeconds
            let margin = GameTimeText.interval(abs(gap))
            if gap < 0 { return "\(order.lane.name) closes \(margin) before arrival." }
            if order.origin == port {
                if gap == 0 { return "No time for delivery after arrival." }
                if onFoot { return "\(order.lane.name) due \(GameTimeText.day(order.dueAt)). No ship berthed here." }
                return "\(order.lane.name) due \(margin) after arrival. Check the loaded flight."
            }
            if gap == 0 { return "Arrive exactly at the delivery cutoff." }
            return "Arrive \(margin) before the \(GameTimeText.day(order.dueAt)) cutoff."
        }
        let start = event.impacts.filter { $0.station == port }.map { event.begins($0) }.min() ?? event.startsAt
        if arrival < start { return "Arrive before local effects on \(GameTimeText.day(start))." }
        if arrival >= event.endsAt { return "Ends \(GameTimeText.day(event.endsAt)), before arrival." }
        return "\(event.phase(at: arrival).rawValue) on arrival · Ends \(GameTimeText.day(event.endsAt))."
    }

    var body: some View {
        let relevant = state.news(at: destination)
        let selected = relevant.first(where: { $0.id == offer?.eventID }) ?? relevant.first
        if let event = selected {
            Button { openWire(event) } label: {
                HStack(spacing: 9) {
                    catalog.wireImage(event.kind, source: event.source).resizable().interpolation(.none).scaledToFill()
                        .frame(width: 51, height: 42).clipShape(ClippedPlate(cut: 4))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(event.title(at: state.currentTime)).font(.callout.bold()).foregroundStyle(PortPalette.keyLight)
                        Text(Self.comparison(event, port: destination, arrival: arrival, offer: offer,
                                             withinTank: withinTank, onFoot: passenger && !state.player.ownedShips.values.contains { $0.berth == destination }))
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("wire.advisory")
        }
        if withinTank, let next = state.world?.nextAnnouncement, arrival >= next {
            Text(passenger ? "More reports may change work at arrival. Your fare is fixed when paid."
                           : "New reports may move spot bids en route. Signed payouts stay fixed.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Give incoming reports a few seconds on the radio without covering the
/// orbit, taking focus or interrupting time compression.
struct TravelRadio: View {
    let state: GameState
    let name: String
    let symbol: String
    @State private var incoming: WorldEvent?
    @Environment(\.openWire) private var openWire
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Group {
            if let incoming {
                Button { openWire(incoming) } label: {
                    Label(incoming.headline, systemImage: "waveform")
                        .foregroundStyle(PortPalette.keyLight).frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityIdentifier("wire.incoming")
                .accessibilityHint("Read incoming report")
            } else {
                Label(name, systemImage: symbol).foregroundStyle(PortPalette.brass)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.76)
        .animation(reduced ? nil : .easeOut(duration: 0.18), value: incoming?.id)
        .onChange(of: state.world?.history.first?.id) {
            incoming = state.liveEvents.first
        }
        .task(id: incoming?.id) {
            guard incoming != nil else { return }
            do { try await Task.sleep(for: .seconds(5)) }
            catch { return }
            incoming = nil
        }
    }
}
