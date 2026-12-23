import GameContent
import GameCore
import SwiftUI

enum HarborDesk: String, CaseIterable {
    case hangar = "Hangar"
    case dealers = "Shipyard"
    case liners = "Starliners"
    case reports = "Reports"

    var help: String {
        switch self {
        case .hangar: "Locate your ships, change livery and preview refits."
        case .dealers: "Inspect local new and used ships or compare models across the system."
        case .liners: "Travel as a passenger. Your ships and their cargo stay where you parked them."
        case .reports: "Review activity across your ships."
        }
    }

    var icon: String {
        switch self {
        case .hangar: "building.2.fill"
        case .dealers: "tag.fill"
        case .liners: "ticket.fill"
        case .reports: "chart.bar.doc.horizontal"
        }
    }
}

/// The concourse is also the entire playable station when the captain is on
/// foot. It has no fallback ship reference and no remote trading controls.
@MainActor
struct Harbor {
    let store: GameStore
    let navigation: GameNavigation
    let station: StationDefinition
    let narrow: Bool
    let width: CGFloat
    let height: CGFloat
    let options: [StationID: PassengerOptions]
    let show: (HarborDesk) -> Void
    let passage: (StationID) -> Void
    let leave: (DockTab) -> Void
    let plan: (PlannerIntent) -> Void
    let send: (GameCommand) -> Bool

    var catalog: GameCatalog { store.catalog }
    var state: GameState { store.state }
    var player: PlayerState { state.player }
    var port: StationID { station.id }
    var location: String { catalog.portName(port) }
    var inset: CGFloat { narrow ? 15 : 22 }
    let landscape: Bool
    var panelLayout: AnyLayout {
        landscape ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
    }
    var listWidth: CGFloat { min(490, max(318, width * 0.355)) }
    var heroHeight: CGFloat {
        let panel = narrow ? width - (landscape ? 260 : 0) : width - listWidth - 1
        let limit = landscape ? 152 : max(197, height * 0.38)
        return min(limit, max(146, panel / 2.55))
    }
    var models: [ShipHullDefinition] { catalog.hullsByPrice }
    var builders: [(builder: Shipbuilder, models: [ShipHullDefinition])] {
        let families = Dictionary(grouping: models, by: \.builder)
        return catalog.builders.compactMap { builder in
            families[builder].map { (builder, $0) }
        }
    }
    var localStock: [ShipHullDefinition] { models.filter { $0.factoryPorts(on: state.currentTime).contains(port) } }
    var ports: [StationID] {
        catalog.stations.keys.sorted { a, b in
            let l = catalog.stations[a].flatMap { catalog.bodies[$0.body] }?.orbit.semiMajorAxisAU ?? 0
            let r = catalog.stations[b].flatMap { catalog.bodies[$0.body] }?.orbit.semiMajorAxisAU ?? 0
            return l < r
        }
    }
}

struct HarborView: View {
    let store: GameStore
    let station: StationDefinition
    @Bindable var navigation: GameNavigation
    let plan: (PlannerIntent) -> Void
    private var desk: HarborDesk { navigation.harborDesk }
    @Environment(\.openAccounts) private var accounts
    @State private var problem: String?
    @State private var depth = 0
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        GeometryReader { proxy in
            let landscape = proxy.size.height < 500
            let narrow = proxy.size.width < 758 || landscape || textSize.isAccessibilitySize
            let harbor = Harbor(
                store: store, navigation: navigation, station: station, narrow: narrow,
                width: proxy.size.width, height: proxy.size.height,
                options: store.transferPlanner.starlinerOptions(for: store.state, catalog: store.catalog),
                show: changeDesk, passage: { navigation.linerDestination = $0; navigation.harborDesk = .liners },
                leave: navigation.leaveHarbor, plan: plan, send: send, landscape: landscape
            )
            VStack(spacing: 0) {
                if harbor.landscape {
                    HStack(spacing: 0) {
                        header(harbor).frame(width: min(275, proxy.size.width * 0.41))
                        navigation(harbor)
                    }
                } else {
                    header(harbor)
                    navigation(harbor)
                }
                if let notice = store.persistenceNotice {
                    PersistenceNotice(notice: notice, dismiss: store.dismissPersistenceNotice)
                        .padding(.horizontal, 10)
                }
                switch desk {
                case .hangar: HangarView(harbor: harbor)
                case .dealers: ShipDealerView(harbor: harbor)
                case .liners: StarlinerView(harbor: harbor, destination: $navigation.linerDestination)
                case .reports: HarborReports(harbor: harbor)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .foregroundStyle(PortPalette.ink)
        .tint(PortPalette.brass)
        .background(PortPalette.deepSteel.ignoresSafeArea())
        .onPreferenceChange(HarborDepth.self) { [binding = $depth] in binding.wrappedValue = $0 }
        .selectionSound(desk)
        .selectionSound(navigation.linerDestination)
        .sensoryFeedback(.selection, trigger: desk)
        // A refused purchase, refit or booking: nothing was charged, and the
        // desk beneath shows the current terms once this is acknowledged.
        .gameDialog(item: $problem) { reason in
            .notice("Unable to confirm", department: "Harbor · \(store.catalog.portName(station.id))",
                    message: reason, refusal: true, acknowledge: "Review", id: "harbor.problem")
        }
    }

    private func changeDesk(_ next: HarborDesk) {
        if next == .liners { navigation.linerDestination = nil }
        navigation.harborDesk = next
    }

    private func send(_ command: GameCommand) -> Bool {
        let result = store.send(command)
        if case .rejected(let reason) = result { problem = reason.message }
        return result.wasAccepted
    }

    private func header(_ h: Harbor) -> some View {
        HStack(spacing: h.landscape ? 4 : h.narrow ? 8 : 18) {
            if let ship = h.player.boardedShip {
                BackKey(destination: navigation.stationTab.rawValue, handlesEscape: depth == 0) {
                    navigation.leaveHarbor(navigation.stationTab)
                }
                .accessibilityIdentifier("harbor.back")
                if !h.narrow { Text(h.location).font(.headline) }
                if !h.narrow {
                    Label(ship.displayName, systemImage: "location.north.fill")
                        .font(.callout.bold()).foregroundStyle(PortPalette.good)
                }
            } else {
                Text(h.narrow ? h.location : station.displayName).font(.headline)
                InstrumentLabel("On foot", tone: PortPalette.instrumentBlue)
            }
            Spacer(minLength: 0)
            CaptainKey(record: h.state.captain)
            WireButton(state: h.state, harbor: h, small: h.narrow)
            Button { accounts.open() } label: {
                ViewThatFits(in: .horizontal) {
                    Text(h.player.credits.credits)
                    Text(h.player.credits, format: .number.notation(.compactName))
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.console).help("Open accounts")
            .font(.system(size: h.narrow ? 15 : 20, weight: .bold, design: .monospaced))
            .foregroundStyle(PortPalette.brass)
            .accessibilityLabel("Balance \(h.player.credits.credits)").accessibilityHint("Open accounts")
        }
        .lineLimit(1).minimumScaleFactor(0.67)
        .padding(.horizontal, h.inset)
        .frame(minHeight: h.landscape ? 59 : h.narrow ? 46 : 56)
        .background(PortPalette.instrument)
        .overlay(alignment: .bottom) { DockRule() }
    }

    private func navigation(_ h: Harbor) -> some View {
        HStack(spacing: h.narrow ? 5 : 9) {
            ForEach(HarborDesk.allCases, id: \.self) { item in
                let axis = h.narrow ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 9))
                Button { changeDesk(item) } label: {
                    axis {
                        Image(systemName: item.icon).font(.system(size: 16, weight: .medium))
                        Text(item.rawValue).font(.system(size: h.narrow ? 12 : 16, weight: .semibold))
                    }.lineLimit(1).minimumScaleFactor(0.7)
                }
                .buttonStyle(StationKeyStyle(selected: desk == item, height: h.narrow ? 51 : 44))
                .accessibilityAddTraits(desk == item ? .isSelected : [])
                .accessibilityIdentifier("harbor.\(item.rawValue.lowercased())")
                .consoleHelp(item.help)
            }
        }
        .padding(.horizontal, h.narrow ? 7 : 15).padding(.vertical, h.landscape ? 4 : 8)
        .background(LinearGradient(colors: [PortPalette.keyBase, PortPalette.instrument], startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .bottom) { DockRule() }
    }
}

/// A route check covers a ship detail, which on a narrow desk covers
/// the ship list. Only the deepest visible Back key can own Escape.
struct HarborDepth: PreferenceKey {
    static let defaultValue = 0
    static func reduce(value: inout Int, nextValue: () -> Int) { value = max(value, nextValue()) }
}

/// The list beside its detail, or on a narrow desk one of them with a Back
/// key. Both widths share one tree, so a resize moves the panes instead of
/// rebuilding them: a plate asked from the detail, the terms it shows and
/// the choices behind it stay put.
struct HarborSplit<List: View, Detail: View>: View {
    @State private var depth = 0
    /// A plate or workspace asked from the detail is open.
    @State private var asking = false
    /// The narrow desk keeps showing a detail it opened only because it was
    /// asking, such as the default selection a wide desk showed, until Back.
    @State private var held = false
    let harbor: Harbor
    let detailOpen: Bool
    let back: () -> Void
    @ViewBuilder var list: () -> List
    @ViewBuilder var detail: () -> Detail

    private var showsDetail: Bool { !harbor.narrow || detailOpen || asking || held }

    var body: some View {
        let layout = harbor.narrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            if !harbor.narrow || !showsDetail {
                WorkPane { list() }.frame(width: harbor.narrow ? nil : harbor.listWidth)
            }
            if !harbor.narrow {
                Rectangle().fill(PortPalette.seam).frame(width: 1)
            }
            if showsDetail {
                VStack(spacing: 0) {
                    if harbor.narrow {
                        HStack {
                            BackKey(destination: "list", handlesEscape: depth < 2) {
                                held = false
                                back()
                            }
                            .preference(key: HarborDepth.self, value: 1)
                            .accessibilityIdentifier("harbor.list")
                            Spacer()
                        }.padding(.horizontal, harbor.inset)
                        DockRule()
                    }
                    detail()
                        .onPreferenceChange(HarborDepth.self) { [binding = $depth] in binding.wrappedValue = $0 }
                        .onGameRequest($asking)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .background(PortPalette.instrument)
            }
        }
        .onChange(of: harbor.narrow && asking && !detailOpen) { _, keep in
            if keep { held = true }
        }
        .onChange(of: harbor.narrow) { _, narrow in
            if !narrow { held = false }
        }
    }
}

private struct HarborAsking: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
    /// Whether a plate or workspace asked from inside this view is open:
    /// read from the requests the window's host draws, so every decision
    /// counts without each desk reporting its own.
    func onGameRequest(_ asking: Binding<Bool>) -> some View {
        overlayPreferenceValue(GamePresentationKey.self) { requests in
            Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                .preference(key: HarborAsking.self, value: !requests.isEmpty)
        }
        .onPreferenceChange(HarborAsking.self) { [asking] in asking.wrappedValue = $0 }
        .transformPreference(HarborAsking.self) { $0 = false }
    }
}

struct HarborLabel: View {
    let title: String
    var detail: String = ""
    var body: some View {
        HStack {
            InstrumentLabel(title, tone: PortPalette.instrumentBlue)
            Spacer(minLength: 4)
            InstrumentLabel(detail)
        }
        .padding(.horizontal, 16).frame(minHeight: 36)
        .background(PortPalette.instrument)
        .overlay(alignment: .bottom) { DockRule() }
    }
}

struct HarborArt: View {
    let station: StationDefinition
    let asset: String
    let state: GameState
    var ship: ShipState?
    var hull: ShipHullDefinition?
    var catalog: GameCatalog?
    let caption: String
    let height: CGFloat
    var body: some View {
        BerthPanorama(station: station, asset: asset, state: state, ship: ship, design: hull?.design,
                      catalog: catalog ?? GameContent.newCareer.catalog)
            .frame(height: height)
            .overlay(alignment: .top) {
                HStack(spacing: 8) {
                    InstrumentLabel(caption, tone: PortPalette.ink)
                        .lineLimit(1).minimumScaleFactor(0.78)
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(PortPalette.deepSteel.opacity(0.90), in: ClippedPlate(cut: 4))
                    Spacer(minLength: 0)
                    if let hull, let catalog {
                        ShipPlansButton(hull: hull, ship: ship, catalog: catalog, dock: .init(station: station, state: state))
                            .fixedSize()
                    }
                }.padding(.horizontal, 12).padding(.top, 4)
            }
            .clipped()
            .overlay(alignment: .bottom) { DockRule() }
    }
}

struct HarborAction<Content: View>: View {
    let harbor: Harbor
    @ViewBuilder let content: () -> Content

    var body: some View {
        if harbor.landscape {
            ViewThatFits(in: .vertical) {
                controls.fixedSize(horizontal: false, vertical: true)
                WorkPane { controls }
            }
            .frame(width: 260)
            .frame(maxHeight: .infinity)
            .background(PortPalette.deepSteel)
            .overlay(alignment: .leading) { Rectangle().fill(PortPalette.seam).frame(width: 1) }
        } else {
            controls.overlay(alignment: .top) { DockRule() }
        }
    }

    private var controls: some View {
        VStack(spacing: 8) { content() }
            .padding(.horizontal, 15).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(PortPalette.deepSteel)
    }
}

extension Shipbuilder {
    var livery: Color {
        switch self {
        case .kite: PortPalette.brass
        case .meridian: PortPalette.instrumentBlue
        case .caldera: PortPalette.warning
        case .pelagic: PortPalette.good
        default: Color(red: 0.92, green: 0.63, blue: 0.44)
        }
    }
}

/// The same small builder insignia appears on the sales list and the ship's nameplate.
struct BuilderMark: View {
    let builder: Shipbuilder
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 24, y: size.height / 16)
            var mark = Path()
            func band(_ points: [(CGFloat, CGFloat)]) {
                mark.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
                mark.closeSubpath()
            }
            switch builder {
            case .kite:
                band([(0, 2), (24, 0), (9, 15), (10, 8), (18, 3), (8, 6)])
                band([(1, 9), (8, 8), (6, 13)])
            case .meridian:
                band([(0, 2), (10, 2), (8, 7), (0, 7)])
                band([(12, 2), (24, 2), (24, 7), (10, 7)])
                band([(0, 9), (14, 9), (12, 14), (0, 14)])
                band([(16, 9), (24, 9), (24, 14), (14, 14)])
            case .caldera:
                band([(0, 15), (9, 0), (12, 5), (6, 15)])
                band([(9, 15), (16, 3), (24, 15), (18, 15), (16, 11), (14, 15)])
            case .pelagic:
                for y: CGFloat in [0, 7] {
                    mark.move(to: CGPoint(x: 0, y: y + 3))
                    mark.addCurve(to: CGPoint(x: 24, y: y + 2),
                                  control1: CGPoint(x: 10, y: y - 5), control2: CGPoint(x: 14, y: y + 10))
                    mark.addLine(to: CGPoint(x: 24, y: y + 6))
                    mark.addCurve(to: CGPoint(x: 0, y: y + 7),
                                  control1: CGPoint(x: 14, y: y + 14), control2: CGPoint(x: 10, y: y - 1))
                    mark.closeSubpath()
                }
            default:
                band([(1, 2), (7, 2), (23, 12), (19, 12), (6, 6), (9, 12), (5, 12)])
                band([(10, 9), (17, 12), (11, 12)])
                band([(0, 14), (24, 14), (22, 16), (2, 16)])
            }
            context.fill(mark, with: .color(builder.livery))
        }.accessibilityHidden(true)
    }
}

private struct HullTierMark: View {
    let tier: ShipTier

    var body: some View {
        HStack(spacing: 5) {
            let rank = ShipTier.allCases.firstIndex(of: tier) ?? 0
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(ShipTier.allCases.indices, id: \.self) { index in
                    Rectangle()
                        .fill(PortPalette.brass.opacity(index <= rank ? 1 : 0.22))
                        .frame(width: 4, height: CGFloat(5 + 2 * index))
                }
            }
            InstrumentLabel(tier.rawValue, tone: PortPalette.brass)
        }
        .fixedSize().accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tier.rawValue) tier")
    }
}

struct ShipPlate: View {
    let hull: ShipHullDefinition
    let name: String
    private var model: String { name == hull.displayName ? hull.role : "\(hull.displayName) · \(hull.role)" }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                BuilderMark(builder: hull.builder).frame(width: 23, height: 16)
                InstrumentLabel(hull.builder.rawValue, tone: hull.builder.livery)
                    .lineLimit(1).minimumScaleFactor(0.77)
                Spacer(minLength: 2)
                HullTierMark(tier: hull.tier)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(name).font(.system(size: 29, weight: .black, design: .rounded))
                    Text(model).font(.headline).foregroundStyle(PortPalette.secondaryInk)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: 25, weight: .black, design: .rounded))
                    Text(model).font(.subheadline.bold()).foregroundStyle(PortPalette.secondaryInk)
                }
            }
        }
    }
}

struct ShipGauges: View {
    let ship: ShipState
    let catalog: GameCatalog
    var body: some View {
        let volume = catalog.cargoUnitsUsed(by: ship)
        HStack(spacing: 22) {
            gauge("Hold", volume, ship.cargoCapacity, PortPalette.good)
            gauge("Fuel", ship.fuel, ship.fuelCapacity, PortPalette.instrumentBlue)
        }
    }

    private func gauge(_ title: String, _ amount: Int, _ max: Int, _ color: Color) -> some View {
        VStack(spacing: 6) {
            HStack {
                InstrumentLabel(title)
                Spacer()
                Text("\(amount)/\(max)").font(.system(.callout, design: .monospaced, weight: .bold))
            }
            ResourceGauge(value: amount, capacity: max, color: color)
        }
    }
}

private struct HangarView: View {
    let harbor: Harbor
    private var selected: ShipID? { harbor.navigation.selectedShip }
    private var player: PlayerState { harbor.player }
    private var catalog: GameCatalog { harbor.catalog }
    private var selection: ShipState? { selected.flatMap { player.ownedShips[$0] } ?? player.hangar.first }
    /// Ship plans opened from the narrow list's berth stay open on a wider desk.
    @State private var plansOpen = false

    var body: some View {
        HarborSplit(harbor: harbor, detailOpen: selected != nil, back: { harbor.navigation.selectShip(nil) }) {
            VStack(spacing: 0) {
                if (harbor.narrow && harbor.height >= 500) || plansOpen {
                    let local = player.hangar.first { harbor.state.position(of: $0.id)?.station == harbor.port }
                    let art = local.flatMap { catalog.hulls[$0.hull]?.asset } ?? AssetManifest.starlinerDocked.rawValue
                    HarborArt(station: harbor.station, asset: art, state: harbor.state, ship: local,
                              hull: local.flatMap { catalog.hulls[$0.hull] }, catalog: catalog,
                              caption: "\(harbor.location)  /  \(local?.displayName ?? "Arrivals")",
                              height: min(182, harbor.height * 0.22))
                        .onGameRequest($plansOpen)
                }
                if player.boardedShip == nil { onFoot }
                let local = player.hangar.filter { harbor.state.position(of: $0.id)?.station == harbor.port }
                let remote = player.hangar.filter { harbor.state.position(of: $0.id)?.station != harbor.port }
                if !local.isEmpty { group("At \(harbor.location)", ships: local) }
                if !remote.isEmpty { group("Other ports", ships: remote) }
                facilities
            }
        } detail: {
            if let ship = selection, let model = catalog.hulls[ship.hull],
               let port = harbor.state.position(of: ship.id)?.station, let station = catalog.stations[port] {
                ShipWorkshop(harbor: harbor, ship: ship, hull: model, station: station).id(ship.id)
            }
        }
        .selectionSound(selected)
    }

    private var onFoot: some View {
        let local = player.hangar.filter { $0.berth == harbor.port }
        let arrived = harbor.state.ledger.tickets.first
        return VStack(alignment: .leading, spacing: 8) {
            if let arrived, !arrived.refunded, arrived.ticket.destination == harbor.port,
               arrived.closedAt >= (harbor.state.ledger.latest?.journey.arrivesAt ?? .zero),
               harbor.state.currentTime.elapsedSeconds - arrived.closedAt.elapsedSeconds < 90 * CoreLoopCommandHandler.gameDaySeconds {
                Label("Arrived from \(catalog.portName(arrived.ticket.origin))", systemImage: "ticket.fill")
                    .font(.headline).foregroundStyle(PortPalette.good)
                let ticket = arrived.ticket
                let elapsed = ticket.arrival.elapsedSeconds - ticket.departure.elapsedSeconds
                let service = ticket.legs.count == 1 ? "Direct" : "\(ticket.legs.count) legs"
                AccountLine("\(service) · \(GameTimeText.interval(elapsed))", "\(ticket.charge.credits) paid")
                if let port = catalog.stations[harbor.port]?.interior {
                    Label(port.arrivalCall, systemImage: "waveform")
                        .font(.callout).foregroundStyle(PortPalette.instrumentBlue)
                }
            } else {
                Text("Station concourse").font(.headline)
            }
            Text(local.isEmpty ? "No ship here. Visit the yard or take a Starliner to one of your ships."
                 : "Board a local ship for free to trade or fly.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            if let ship = local.first {
                Button("Board \(ship.displayName) · Free") {
                    if harbor.send(.board(ship: ship.id)) {
                        harbor.leave(harbor.state.dockedReceipt?.remaining.isEmpty == false ? .ledger : .market)
                    }
                }.buttonStyle(StationKeyStyle(primary: true))
                    .accessibilityIdentifier("hangar.boardLocal")
            }
            if let rescue = harbor.options.values.first(where: { $0.cheapest.standby })?.cheapest {
                Button("Standby to \(catalog.portName(rescue.destination)) · \(rescue.charge.credits)") {
                    harbor.passage(rescue.destination)
                }.buttonStyle(StationKeyStyle(primary: true))
                    .accessibilityIdentifier("hangar.standby")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).background(PortPalette.selected)
    }

    private func group(_ title: String, ships: [ShipState]) -> some View {
        VStack(spacing: 0) {
            HarborLabel(title: title, detail: "\(ships.count)")
            ForEach(ships, id: \.id) { ship in
                if let model = catalog.hulls[ship.hull], let port = harbor.state.position(of: ship.id)?.station {
                    let active = player.activeShip == ship.id
                    let local = port == harbor.port
                    Button { harbor.navigation.selectShip(ship.id) } label: {
                        HStack(spacing: 10) {
                            ShipPortrait(finish: ShipFinish(model, ship: ship))
                                .frame(width: 88, height: 64).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(ship.displayName).font(.system(size: 17, weight: .bold)).lineLimit(2).minimumScaleFactor(0.82)
                                InstrumentLabel(active ? "In command" : local ? "Parked" : catalog.portName(port),
                                                tone: active ? PortPalette.good : local ? PortPalette.secondaryInk : PortPalette.brass)
                                Text("\(model.displayName)  ·  \(ship.condition)%  ·  \(ship.system?.spec.name ?? ship.livery.title)")
                                    .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                                    .lineLimit(1).minimumScaleFactor(0.78)
                                Text(ship.registration).font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundStyle(PortPalette.secondaryInk)
                            }
                            Spacer(minLength: 1)
                            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.console)
                    .modifier(SelectionRow(selected: !harbor.narrow && ship.id == selection?.id))
                    .accessibilityIdentifier("hangar.\(ship.id.rawValue)")
                    DockRule()
                }
            }
        }
    }

    private var facilities: some View {
        VStack(alignment: .leading, spacing: 0) {
            HarborLabel(title: "Station services")
            VStack(alignment: .leading, spacing: 14) {
                Button { harbor.show(.dealers) } label: {
                    HStack {
                        Label("Local dealers", systemImage: "tag.fill")
                        Spacer()
                        Text("\(harbor.localStock.count) \(harbor.localStock.count == 1 ? "model" : "models")")
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }.padding(.horizontal, 6)
                }.buttonStyle(StationKeyStyle())
                Button { harbor.show(.liners) } label: {
                    HStack {
                        Label("Starliners", systemImage: "ticket.fill")
                        Spacer()
                        if let price = harbor.options.values.map(\.cheapest.charge).min() {
                            Text("From \(price.credits)")
                        }
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }.padding(.horizontal, 6)
                }.buttonStyle(StationKeyStyle())
                let locker = player.lockers[harbor.port] ?? [:]
                let systems = player.systemLockers[harbor.port] ?? [:]
                if !locker.isEmpty || !systems.isEmpty {
                    InstrumentLabel("Stored at \(harbor.location)")
                    ForEach(ShipSystem.allCases, id: \.self) { item in
                        if let count = systems[item] {
                            HStack(spacing: 9) {
                                Image(item.asset).resizable().scaledToFit().frame(width: 47, height: 30)
                                AccountLine(item.spec.name, "× \(count)")
                            }
                        }
                    }
                    ForEach(UtilityFitting.allCases, id: \.self) { item in
                        if let count = locker[item] { AccountLine(item.title, "× \(count)") }
                    }
                }
                Text("One captain, one ship under command. Parked ships keep their cargo and fuel. Berths are free.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }.padding(16)
        }
    }


}

private struct HarborReports: View {
    let harbor: Harbor
    private var catalog: GameCatalog { harbor.catalog }
    private var ledger: VoyageLedger { harbor.state.ledger }

    var body: some View {
        if harbor.narrow {
            WorkPane { VStack(spacing: 0) { exchange; accounts } }
        } else {
            HarborSplit(harbor: harbor, detailOpen: false, back: {}) {
                exchange
            } detail: {
                WorkPane { accounts }
            }
        }
    }

    private var exchange: some View {
        VStack(alignment: .leading, spacing: 0) {
            HarborLabel(title: "\(harbor.location) exchange", detail: "Ask  /  Bid")
            ForEach(catalog.commodities.values.sorted { $0.displayName < $1.displayName }, id: \.id) { item in
                if let book = try? harbor.state.pricing(at: harbor.port, for: item.id, catalog: catalog) {
                    HStack(spacing: 9) {
                        CommodityIcon(id: item.id, size: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.displayName).font(.callout.bold())
                            Text("\(book.listing.stock) units available").font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        }
                        Spacer(minLength: 0)
                        Text("\(book.ask.map(String.init) ?? "—") / \(book.bid.map(String.init) ?? "—") cr")
                            .font(.system(.callout, design: .monospaced, weight: .medium))
                    }.padding(.horizontal, 15).padding(.vertical, 9)
                    DockRule()
                }
            }
            HarborLabel(title: "Open orders", detail: "Base pay")
            ForEach(harbor.state.board.offers) { job in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(job.lane.name).font(.callout.bold())
                        Spacer(minLength: 4)
                        Text(job.lane.payment.credits).font(.callout.monospacedDigit().bold()).foregroundStyle(PortPalette.good)
                    }
                    Text("\(job.quantity) × \(catalog.good(job.commodity))  →  \(catalog.portName(job.destination))")
                        .font(.caption)
                    let equipment = job.lane.isSpecialist ? job.lane.requirements(in: catalog) + "  ·  " : ""
                    Text(equipment + (job.eventID == nil ? "Sign by " : "Wire · Deliver by ") + GameTimeText.stamp(job.acceptUntil))
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                }.padding(.horizontal, 15).padding(.vertical, 10)
                DockRule()
            }
            Text("Board a ship to trade and see which orders fit its hold, range and arrival time.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk).padding(16)
        }
    }

    private var accounts: some View {
        VStack(alignment: .leading, spacing: 0) {
            CaptainCashFlow(store: harbor.store)
            HarborLabel(title: "Starliner tickets", detail: "Last 12")
            if ledger.tickets.isEmpty {
                Text("No passenger trips yet.").font(.callout).foregroundStyle(PortPalette.secondaryInk).padding(16)
            }
            ForEach(ledger.tickets) { entry in
                let ticket = entry.ticket
                VStack(alignment: .leading, spacing: 6) {
                    AccountLine("\(catalog.portName(ticket.origin)) → \(catalog.portName(ticket.destination))",
                                entry.refunded ? "Refunded" : ticket.charge.credits)
                    let status = entry.refunded ? "Cancelled" : "Arrived"
                    InstrumentLabel("\(status)  ·  \(GameTimeText.stamp(entry.closedAt))\(ticket.standby ? "  ·  Standby" : "")")
                }.padding(16)
                DockRule()
            }
            HarborLabel(title: "Voyages", detail: "\(ledger.paidTrips) paid · \(ledger.completedJobs) contracts")
            if ledger.passengersCarried > 0 {
                AccountLine("\(ledger.passengersCarried) passengers carried", ledger.passengerIncome.credits)
                    .padding(16)
                DockRule()
            }
            if ledger.voyages.isEmpty {
                Text("No completed voyages yet.").font(.callout).foregroundStyle(PortPalette.secondaryInk).padding(16)
            }
            ForEach(ledger.voyages) { receipt in
                let flight = receipt.journey
                VStack(alignment: .leading, spacing: 6) {
                    AccountLine("\(catalog.portName(flight.origin)) → \(catalog.portName(flight.destination))",
                                receipt.realizedNet.netText, color: receipt.realizedNet.netColor)
                    if let cabin = flight.manifest.passengers?.booking {
                        Label(cabin.seatLabel + " · " + receipt.passengerFare.credits + " in fares", systemImage: "person.2.fill")
                            .font(.caption).foregroundStyle(PortPalette.keyLight)
                    }
                    InstrumentLabel("\(harbor.player.ownedShips[flight.ship]?.displayName ?? "Traded ship")  ·  \(GameTimeText.stamp(flight.arrivesAt))")
                }.padding(16)
                DockRule()
            }
            if !harbor.player.lockers.isEmpty {
                HarborLabel(title: "Equipment storage")
                ForEach(harbor.ports, id: \.self) { port in
                    ForEach(UtilityFitting.allCases, id: \.self) { item in
                        let count = harbor.player.stored(item, at: port)
                        if count > 0 {
                            AccountLine(catalog.portName(port), "\(count) × \(item.title)").padding(16)
                        }
                    }
                }
            }
        }
    }
}

// MARK: Hangar decisions

/// Label and value rows for a hangar, dealer or ticket decision: what
/// changes, what it costs and the wallet after. Figures are monospaced; a
/// warning row carries a mark as well as color.
struct DecisionLedger: View {
    struct Row: Equatable {
        enum Tone: Equatable {
            case plain, gain, total, warning
        }

        let label: String
        let value: String
        var detail: String?
        var tone: Tone = .plain
        /// Accessibility identifier of the value.
        var id: String?
    }

    let rows: [Row]
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let soft = contrast == .increased ? PortPalette.ink : PortPalette.secondaryInk
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 9) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    InstrumentLabel(row.label, tone: soft)
                        .gridColumnAlignment(.leading)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if row.tone == .warning {
                                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .bold))
                            }
                            Text(row.value)
                                .font(row.tone == .total ? .system(size: 17, weight: .bold, design: .monospaced)
                                        : .system(size: 14, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(color(row.tone))
                        }
                        if let detail = row.detail {
                            Text(detail).font(.system(size: 13)).foregroundStyle(soft)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.label)
                    .accessibilityValue([row.tone == .warning ? "Warning" : nil, row.value, row.detail]
                        .compactMap { $0 }.joined(separator: ", "))
                    .modifier(DecisionIdentifier(id: row.id))
                }
            }
        }
    }

    private func color(_ tone: Row.Tone) -> Color {
        switch tone {
        case .plain: PortPalette.ink
        case .gain: PortPalette.good
        case .total: PortPalette.keyLight
        case .warning: PortPalette.warning
        }
    }

    /// The wallet before and after, or the shortfall.
    static func wallet(_ now: Int, after: Int) -> Row {
        after < 0 ? Row(label: "Wallet", value: "Short by \((-after).credits)", detail: "You have \(now.credits).", tone: .warning)
            : Row(label: "Wallet", value: "\(now.credits) → \(after.credits)", id: "decision.wallet")
    }
}

private struct DecisionIdentifier: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id { content.accessibilityIdentifier(id) } else { content }
    }
}

/// Why a decision's key is off: the terms behind it changed while the
/// plate was open. Nothing was charged; Cancel shows the current terms.
struct DecisionWarning: View {
    let text: String
    var id = "decision.changed"

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(PortPalette.warning)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { ClippedPlate(cut: 5).stroke(PortPalette.warning.opacity(0.6), lineWidth: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }
}

/// The port through its hangar window with the subject ship across it.
/// Still art: a plate never starts a second live berth.
struct BerthDecisionHero: View {
    let station: StationDefinition?
    let finish: ShipFinish?
    let caption: String
    var height: CGFloat = 132
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let art = station?.visualIdentity.backgroundAssetName {
                // The backdrops frame their view of the body in the upper
                // middle. Show that band, not the hangar floor.
                Image(art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(height: 300, alignment: .top)
                    .offset(y: -38)
                    .frame(height: height, alignment: .top)
                    .clipped()
            } else {
                PortPalette.deepSteel.frame(height: height)
            }
            LinearGradient(colors: [.clear, PortPalette.deepSteel.opacity(contrast == .increased ? 0.96 : 0.84)],
                           startPoint: .center, endPoint: .bottom)
            if let finish {
                ShipPortrait(finish: finish, maxWidth: 900)
                    .shadow(color: .black.opacity(0.7), radius: 10, y: 8)
                    .padding(.vertical, 12).padding(.horizontal, 22)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            }
            Text(caption.uppercased())
                .font(.system(size: 13, weight: .bold, design: .monospaced)).tracking(1)
                .foregroundStyle(PortPalette.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
                .shadow(color: .black.opacity(0.85), radius: 2, y: 1)
                .padding(.horizontal, 20).padding(.bottom, 10)
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
    }
}
