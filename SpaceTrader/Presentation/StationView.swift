import GameContent
import GameCore
import SwiftUI

@MainActor
struct StationView: View {
    let store: GameStore
    @Bindable var navigation: GameNavigation
    private var tab: DockTab { navigation.stationTab }
    let openPlanner: (PlannerIntent) -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var feedback: GameFeedback?
    @State private var folded = false
    @State var expanded = false

    var body: some View {
        GeometryReader { proxy in
            if let port = store.state.player.currentStation, let station = store.catalog.stations[port],
               let ship = store.state.player.boardedShip {
                let layout = StationLayout(
                    size: proxy.size, sizeClass: horizontalSizeClass, folded: folded,
                    largeText: typeSize.isAccessibilitySize, topInset: proxy.safeAreaInsets.top,
                    expand: expanded
                )
                let dock = Dock(
                    store: store, station: station, ship: ship, layout: layout,
                    assistance: store.forecasts.assistance,
                    show: changeTab, service: openService,
                    reviewJob: { offer in
                        if offer.id == store.state.firstDispatch(in: store.catalog)?.id { store.guide.reviewedDispatch() }
                        changeTab(.jobs)
                        navigation.selectedJob = offer.id
                    },
                    trade: { request in
                        changeTab(.market)
                        navigation.ticket = request
                        navigation.ticket.editing = true
                    },
                    plan: openPlanner, feedback: { feedback = $0 },
                    cabinOpen: tab == .cabin && !layout.counter, cabinIntent: navigation.cabin, cabinPicks: navigation.cabinPicks,
                    guideOpening: tab == .market && !navigation.ticket.reviewing && !layout.expanded &&
                        store.persistenceNotice == nil,
                    guidedJob: tab == .jobs && store.firstVoyage != nil &&
                        navigation.selectedJob == store.state.firstDispatch(in: store.catalog)?.id ? navigation.selectedJob : nil
                )
                VStack(spacing: 0) {
                    // Keep one live SKView across window changes and Dock view.
                    HStack(spacing: 0) {
                        berth(dock, layout).frame(width: layout.berthWidth)
                        if layout.sideBySide { workspace(dock) }
                    }
                    .frame(height: layout.berthHeight)
                    StationInstruments(dock: dock, layout: layout, service: openService)
                    if !layout.sideBySide {
                        if layout.counter {
                            DockCounter(dock: dock, ticket: $navigation.ticket)
                                .frame(height: layout.workHeight)
                        } else {
                            workspace(dock)
                        }
                    }
                    if !layout.counter { StationKeys(dock: dock, tab: tab, layout: layout) }
                }
                .onChange(of: navigation.guidanceVisit) { expanded = false }
                .onChange(of: layout.canExpand) { if !layout.canExpand { expanded = false } }
                .background {
                    if layout.expanded {
                        // The visible Back key handles Escape. Keep the dock
                        // toggle shortcut available in both orientations.
                        Button { expanded = false } label: { EmptyView() }
                            .buttonStyle(.console)
                            .keyboardShortcut("8", modifiers: .command)
                            .accessibilityHidden(true)
                    }
                }
                .onChange(of: ship.id, initial: true) {
                    if tab == .cabin && dock.seats == 0 { navigation.tab = .market }
                    navigation.prepare(port: port, ship: ship.id, featured: dock.featuredCargo)
                }
            }
        }
        .foregroundStyle(PortPalette.ink)
        .tint(PortPalette.brass)
        .background(PortPalette.deepSteel.ignoresSafeArea())
        .onChange(of: store.state.player.currentStation) {
            expanded = false
            feedback = nil
        }
        .selectionSound(tab)
        .selectionSound(navigation.ticket.item)
        .selectionSound(navigation.selectedJob)
        .selectionSound(expanded)
        .selectionSound(folded)
        .sensoryFeedback(.selection, trigger: tab)
        .sensoryFeedback(trigger: feedback?.id) { _, next in
            guard next != nil, let feedback else { return nil }
            return feedback.accepted ? .success : .warning
        }
    }

    private func berth(_ dock: Dock, _ layout: StationLayout) -> some View {
        let clearance: CGFloat = layout.roomForCaptain && dock.state.captain != nil ? 60 : layout.folded ? 42 : 0
        return StationBerth(dock: dock, layout: layout, feedback: feedback,
                     flagAssistance: tab != .market || navigation.ticket.editing,
                     returnTo: tab.rawValue, toggleExpansion: { expanded.toggle() }) {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                folded.toggle()
            }
        }
        .frame(height: layout.berthHeight)
        .overlay(alignment: .topLeading) {
            if let feedback {
                FeedbackView(feedback: feedback, condensed: layout.folded) { self.feedback = nil }
                .background(PortPalette.deepSteel, in: ClippedPlate())
                .frame(maxWidth: layout.canExpand ? 310 : 510)
                .padding(.horizontal, 10)
                .padding(.trailing, layout.radioWidth + clearance)
                .padding(.top, layout.expanded ? 52 : layout.folded ? 0 : 9)
                .fixedSize(horizontal: false, vertical: true)
                .task(id: feedback.id) {
                    AccessibilityNotification.Announcement("\(feedback.title). \(feedback.message)").post()
                    try? await Task.sleep(for: .seconds(4))
                    if !Task.isCancelled, self.feedback?.id == feedback.id { self.feedback = nil }
                }
            }
        }
        .overlay(alignment: layout.canExpand ? .topLeading : .top) {
            if feedback == nil, let notice = store.persistenceNotice {
                PersistenceNotice(notice: notice, dismiss: store.dismissPersistenceNotice)
                    .frame(maxWidth: layout.canExpand ? 320 : 660)
                    .padding(.horizontal, 8)
                    .padding(.trailing, layout.radioWidth + clearance)
                    .padding(.top, layout.expanded ? 52 : layout.folded ? 0 : 8)
            }
        }
        .zIndex(1)
    }

    private func openService(_ service: ShipService) {
        if service == .outfit, let id = store.state.player.activeShip {
            if tab == .ledger { store.dismissArrivalSummary() }
            navigation.outfit(id, in: store.state)
        } else {
            navigation.service = service
            changeTab(.ship)
        }
    }

    private func changeTab(_ newTab: DockTab) {
        expanded = false
        feedback = nil
        if tab == .ledger, newTab != tab { store.dismissArrivalSummary() }
        if newTab == .market { navigation.ticket.editing = false }
        if newTab == .jobs { navigation.selectedJob = nil }
        if newTab == .hangar { navigation.enterHarbor() }
        else { navigation.tab = newTab }
    }

    private func workspace(_ dock: Dock) -> some View {
        Group {
            switch tab {
            case .market:
                MarketView(dock: dock, ticket: $navigation.ticket) { model in
                    navigation.showDealer(model)
                }
            case .jobs: FreightJobsView(dock: dock, selected: $navigation.selectedJob)
            case .ship: ShipyardView(dock: dock, service: $navigation.service)
            case .ledger: VoyageLedgerView(dock: dock, showFirstReceipt: $navigation.showFirstReceipt,
                                              showArrival: $navigation.showArrival)
            case .hangar: EmptyView()
            case .cabin:
                PassengerBoardView(dock: dock)
                    .onPreferenceChange(CabinSelectionKey.self) { [binding = $navigation.cabin, picks = $navigation.cabinPicks] value in
                        binding.wrappedValue = value
                        // Remember a pick or a clear per route. The plan's own
                        // parties and the gate's suggestion aren't kept, so a
                        // party dropped from the plan elsewhere never returns.
                        if let value { picks.wrappedValue[value.route] = value.remembered(plan: store.voyageDraft) }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PortPalette.deepSteel)
    }
}

enum PortLayoutMode: Equatable { case compact, wide }

enum PortLayoutPolicy {
    static let wideLayoutMinimumWidth: CGFloat = 820
    static func layout(
        horizontalSizeClass: UserInterfaceSizeClass?,
        containerWidth: CGFloat
    ) -> PortLayoutMode {
        if horizontalSizeClass == .compact { return .compact }
        return containerWidth < wideLayoutMinimumWidth ? .compact : .wide
    }
}

struct GameTimeText {
    /// Keep a scrubbed fraction consistent with the slider and reserve 100%
    /// for the exact intercept, even when the ship is very close.
    static func percentComplete(_ fraction: Double) -> Int {
        if fraction >= 1 { return 100 }
        return min(99, Int((max(0, fraction) * 100).rounded()))
    }

    static func interval(_ seconds: Int64) -> String {
        let remaining = max(0, seconds)
        let days = remaining / 86_400
        let hours = remaining % 86_400 / 3_600
        if days > 0 { return "\(days.formatted())d \(hours)h" }
        if hours > 0 { return "\(hours)h \(remaining % 3_600 / 60)m" }
        if remaining >= 60 { return "\(remaining / 60)m" }
        return "\(remaining)s"
    }

    /// Wall time uses hours, including overnight crossings. Game time
    /// remains in days so the two clocks are distinguishable in transit.
    static func wallCountdown(_ seconds: Int64) -> String {
        let remaining = max(0, seconds)
        if remaining < 60 { return "\(remaining)s" }
        if remaining < 3_600 {
            return String(format: "%lldm %02llds", remaining / 60, remaining % 60)
        }
        return String(format: "%lldh %02lldm", remaining / 3_600, remaining / 60 % 60)
    }

    static func stamp(_ time: GameTime) -> String {
        let day = time.elapsedSeconds / 86_400
        let hour = (time.elapsedSeconds % 86_400) / 3_600
        let minute = time.elapsedSeconds % 3_600 / 60
        return "Day \(day.formatted(.number.grouping(.never))) · \(String(format: "%02d:%02d", hour, minute))"
    }

    static func duration(_ seconds: Int64) -> String {
        let days = max(0, seconds / 86_400)
        if days >= 365 {
            let years = Double(days) / 365.25
            return "\(years.formatted(.number.precision(.fractionLength(1)))) years"
        }
        return "\(days.formatted()) days"
    }
}

enum PortPalette {
    static let ink = Color(red: 0.936, green: 0.956, blue: 0.968)
    static let secondaryInk = Color(red: 0.68, green: 0.75, blue: 0.80)
    static let instrument = Color(red: 0.072, green: 0.111, blue: 0.149)
    static let deepSteel = Color(red: 0.036, green: 0.064, blue: 0.089)
    static let seam = Color(red: 0.188, green: 0.250, blue: 0.291)
    static let selected = Color(red: 0.111, green: 0.22, blue: 0.276)
    static let keyTop = Color(red: 0.196, green: 0.265, blue: 0.321)
    static let keyBase = Color(red: 0.104, green: 0.155, blue: 0.203)
    static let emptyMeter = Color(red: 0.229, green: 0.306, blue: 0.364)
    static let instrumentBlue = Color(red: 0.40, green: 0.79, blue: 0.98)
    static let keyLight = Color(red: 1.00, green: 0.823, blue: 0.455)
    static let brass = Color(red: 0.994, green: 0.708, blue: 0.282)
    static let actionInk = Color(red: 0.083, green: 0.073, blue: 0.05)
    static let good = Color(red: 0.39, green: 0.858, blue: 0.68)
    static let warning = Color(red: 1.0, green: 0.571, blue: 0.405)
}

struct CommodityIcon: View {
    let id: CommodityID
    var size: CGFloat = 40

    var body: some View {
        let asset = AssetManifest.commodityIcons[id] ?? AssetManifest.charterIcon
        Image(asset.rawValue).resizable().interpolation(.none).scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct FeedbackView: View {
    let feedback: GameFeedback
    var condensed = false
    var dismiss: (() -> Void)?

    var body: some View {
        let color = feedback.accepted ? PortPalette.good : PortPalette.warning
        HStack(spacing: 10) {
            Image(systemName: feedback.accepted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                if !condensed { Text(feedback.title).font(.callout.bold()) }
                Text(feedback.message).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PortPalette.ink)
                    .lineLimit(condensed ? 2 : nil).minimumScaleFactor(0.84)
            }
            Spacer(minLength: 0)
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.console).accessibilityLabel("Dismiss transaction").help("Dismiss this transaction notice.")
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, dismiss == nil ? 11 : 0)
        .padding(.vertical, condensed ? 2 : 7)
        .background(color.opacity(0.11), in: ClippedPlate())
        .overlay { ClippedPlate().stroke(color.opacity(0.55)) }
    }
}

struct PersistenceNotice: View {
    let notice: StorePersistenceNotice
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(PortPalette.brass)
            Text(notice.message).font(.system(size: 13, weight: .medium))
                .foregroundStyle(PortPalette.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Dismiss", action: dismiss).buttonStyle(.borderless).frame(minHeight: 44)
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(PortPalette.instrument, in: ClippedPlate())
        .overlay { ClippedPlate().stroke(PortPalette.seam) }
    }
}

struct GameFeedback: Identifiable {
    let id = UUID()
    let accepted: Bool
    let title, message: String
    private(set) var handling: BerthScene.Handling?

    init(result: CommandResult, catalog: GameCatalog, arrivalItem: CommodityID? = nil) {
        switch result {
        case .accepted(let receipt):
            accepted = true
            switch receipt {
            case .clockPaused(let paused):
                title = paused ? "Clock paused" : "Clock running"
                message = paused ? "Time will stay frozen while away." : "Time is advancing again."
            case .scheduled:
                title = "Orders approved"
                message = "Check Orders for progress."
            case .voyagePlanSaved:
                title = "Plan saved"
                message = "Nothing is bought or signed until you fly or approve it."
            case .ordersCancelled:
                title = "Orders cancelled"
                message = "All signed flights keep their terms."
            case .watchUpdated:
                title = "Price watch"
                message = "Your market watches have been updated."
            case .ordersRead:
                title = "Orders"
                message = "Reports read."
            case .supplyUpdated:
                title = "Supplier register"
                message = "The System Wire has updated the contract record."
            case .licenseSigned:
                title = "License issued"
                message = "Welcome aboard, Captain."
            case .targetChanged(let model):
                title = model == nil ? "Savings target cleared" : "Savings target updated"
                message = model.flatMap { catalog.hulls[$0]?.displayName } ?? "Choose a ship in Accounts."
            case .logRead:
                title = "Captain’s log"
                message = "Messages read."
            case .postcardSent:
                title = "Postcard sent"
                message = "Your message is on its way."
            case .bought(let id, let quantity, let total):
                handling = .load(id)
                title = "Cargo received"
                message = "\(quantity) × \(catalog.good(id)) loaded for \(total.credits)."
            case .sold(let id, let quantity, let total):
                handling = .unload(id)
                title = "Cargo released"
                message = "\(quantity) × \(catalog.good(id)) sold for \(total.credits)."
            case .refueled(_, let units, let total):
                handling = .service
                title = "Propellant loaded"
                message = "\(units) tank unit\(units == 1 ? "" : "s") loaded for \(total.formatted()) credits."
            case .shiftStarted(let run):
                title = "Shift signed"
                message = "\(run.name) · Back at Ceres \(GameTimeText.stamp(run.arrival))."
            case .departed(_, _, let destination, let fuel, let arrival):
                title = "Transfer committed"
                message = "\(fuel) fuel units committed for \(catalog.stations[destination]?.displayName ?? destination.rawValue). Arrives \(GameTimeText.stamp(arrival))."
            case .soldManifest(_, let quantity, let total):
                handling = .unload(arrivalItem)
                title = "Arrival sale cleared"
                message = "\(quantity.itemCount) sold for \(total.credits)."
            case .surrendered(let item, let count):
                handling = .unload(item)
                title = "Cargo surrendered"
                message = "\(count) × \(catalog.good(item)) removed without payment."
            case .freightReleased:
                title = "Signed freight released"
                message = "No payment. The cargo is free to sell and the buyer’s space is released."
            case .customized:
                title = "Register updated"
                message = "Name and paint saved."
            case .serviced(_, let total):
                handling = .service
                title = "Overhaul complete"
                message = "Restored to 100% for \(total.credits)."
            case .outfitted(_, let fit, let total):
                handling = .refit
                title = "Refit complete"
                message = "\(fit.name) · " + (total > 0 ? "\(total.credits) paid to the workshop." : "Local locker updated.")
            case .parked:
                title = "Ship parked"
                message = "Cargo and fuel remain aboard."
            case .boarded:
                title = "Aboard"
                message = "The ship is ready for commands."
            case .purchased(_, let amount):
                title = "Ship registered"
                message = "Wallet change \((-amount).netText)."
            case .booked(_, let amount):
                title = "Passage booked"
                message = "Paid \(amount.credits) for all legs."
            case .refunded(_, let amount):
                title = "Ticket cancelled"
                message = "\(amount.credits) refunded."
            case .timeAdvanced(let from, let to):
                title = "Clock advanced"
                message = "Simulation advanced \(GameTimeText.duration(to.elapsedSeconds - from.elapsedSeconds))."
            }
        case .rejected(let rejection):
            accepted = false
            title = Self.rejectionTitle(rejection.reason)
            message = rejection.message
        }
    }

    private static func rejectionTitle(_ reason: CommandRejectionReason) -> String {
        switch reason {
        case .invalidName: "Check ship name"
        case .serviceUnavailable: "No service needed"
        case .invalidQuantity: "Check quantity"
        case .insufficientCredits: "Insufficient credits"
        case .cargoFull: "Cargo hold full"
        case .insufficientStock: "Stock unavailable"
        case .insufficientCargo: "Cargo unavailable"
        case .wrongStation: "Wrong port"
        case .unknownShip: "Ship unavailable"
        case .unknownCommodity: "Commodity unavailable"
        case .shipInTransit: "Ship in transit"
        case .invalidState: "Simulation state invalid"
        case .timeCannotMoveBackward: "Clock conflict"
        case .unknownDestination: "Destination unavailable"
        case .sameDestination: "Choose another port"
        case .insufficientFuel: "Insufficient fuel"
        case .tankFull: "Tank limit reached"
        case .unavailableRoute: "Route unavailable"
        case .unsupportedCommand: "Service unavailable"
        case .warehouseFull: "Warehouse full"
        case .offerUnavailable: "Offer closed"
        case .deadlineMissed: "Outside deadline"
        case .recoveryUnavailable: "Dispatch unavailable"
        case .fittingLocked: "Utility slot locked"
        case .capacityConflict: "Refit unavailable"
        case .dealerUnavailable: "Dealer unavailable"
        case .tradeInUnavailable: "Trade-in unavailable"
        case .staleQuote: "Review updated terms"
        case .ticketUnavailable: "Ticket unavailable"
        case .alreadyDeparted: "Already departed"
        case .incompatibleHull: "Different ship required"
        }
    }
}
