import GameCore
import SwiftUI

struct OrderDesk: View {
    enum Page: String, CaseIterable {
        case route = "Route"
        case standing = "Standing"
        case buy = "Limit buy"
        case alerts = "Alerts"
        case log = "Log"
    }

    let store: GameStore
    let request: OrdersRequest
    let close: () -> Void
    @State private var page: Page
    @State private var route: OrderRoute?
    @State private var ticket: MarketTicket
    @State private var error: String?
    @State private var confirmCancel = false
    @State private var editingWatch: PriceWatch?
    @State private var revisedBuy: LimitOrder?
    @State private var recovery: RecoveryEdit?
    @Environment(\.dynamicTypeSize) private var typeSize

    init(store: GameStore, request: OrdersRequest, close: @escaping () -> Void) {
        self.store = store
        self.request = request
        self.close = close
        let state = store.state
        var selected = MarketTicket(item: CommodityID(rawValue: "commodity.water"))
        let initial: Page
        switch request {
        case .alert(let trade): selected = trade; initial = .alerts
        case .purchase(let trade): selected = trade; initial = .buy
        case .route: initial = .route
        case .desk:
            if state.orders.active != nil || state.orders.revision != nil || state.orders.unread > 0 { initial = .log }
            else { initial = state.isTravelling || state.player.boardedShip == nil ? .alerts : .route }
        }
        _ticket = State(initialValue: selected)
        _page = State(initialValue: state.orders.active != nil && initial != .alerts ? .log : initial)
    }

    private var state: GameState { store.state }
    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        GeometryReader { proxy in
            let full = proxy.size.width < 760 || proxy.size.height < 555
            let width = min(1_075, proxy.size.width - (full ? 0 : 42))
            let height = min(786, proxy.size.height - (full ? 0 : 32))
            let narrow = width < 710 || typeSize.isAccessibilitySize
            VStack(spacing: 0) {
                header(width: width)
                DockRule()
                if let error {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(error).font(.callout)
                        Spacer()
                        Button { self.error = nil } label: { Image(systemName: "xmark").frame(width: 38, height: 38) }
                            .buttonStyle(.console).accessibilityLabel("Dismiss")
                    }
                    .foregroundStyle(PortPalette.warning).padding(.horizontal, 14)
                    .background(PortPalette.deepSteel)
                }
                content(narrow: narrow)
            }
            .frame(width: max(0, width), height: max(0, height))
            .clipShape(ClippedPlate(cut: full ? 0 : 14))
            .background { if full { PortPalette.instrument } else { RegistryPlate() } }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(PortPalette.ink).tint(PortPalette.keyLight)
        .background(Color.black.opacity(0.72).ignoresSafeArea())
        .onChange(of: page, initial: true) { _, page in
            error = nil
            if page == .route, route == nil { startRoute() }
            if page == .log, state.orders.unread > 0 { store.send(.readOrders) }
        }
        .onChange(of: state) {
            // A sale in another window, a posting or the clock can change
            // the quotes. Requote the proposal and keep the captain's edits.
            recovery = recovery?.revalidated(in: state, catalog: catalog)
        }
        .onChange(of: catalog) {
            recovery = recovery?.revalidated(in: state, catalog: catalog)
        }
        .onChange(of: state.currentTime) {
            // A background reconciliation may replace the quote being edited.
            route = nil
            if state.orders.active != nil || state.isTravelling { page = .log }
            else if page == .route { startRoute() }
            error = "Time advanced while away. Check the updated dates and prices."
        }
        .confirmationDialog("Cancel pending orders?", isPresented: $confirmCancel, titleVisibility: .visible) {
            Button("Cancel orders", role: .destructive) {
                if send(.cancelOrders) { close() }
            }
            Button("Keep orders", role: .cancel) {}
        } message: {
            Text(state.isTravelling
                 ? "This flight and its signed delivery will finish. Spot sales and later departures will be cancelled."
                 : "The ship stays here. No more purchases or flights will be made.")
        }
    }

    private func header(width: CGFloat) -> some View {
        let single = width >= 810
        return VStack(spacing: 5) {
            HStack(spacing: width > 880 ? 18 : 9) {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet.clipboard.fill")
                        .font(.title2).foregroundStyle(PortPalette.keyLight)
                    Text("Orders").font(.system(size: 26, weight: .heavy).width(.condensed))
                }
                Spacer(minLength: 0)
                if single { tabs.frame(maxWidth: 552) }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 4) {
                    InstrumentLabel(state.isPaused ? "Paused" : "Clock held", tone: PortPalette.keyLight)
                    Text(GameTimeText.day(state.currentTime))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                CloseKey(panel: "orders", action: close)
                    .accessibilityIdentifier("orders.close")
            }
            if !single { tabs }
        }
        .padding(.horizontal, single ? 18 : 10).padding(.vertical, single ? 10 : 6)
        .background(PortPalette.selected.opacity(0.45))
    }

    private var tabs: some View {
        Selector(choices: state.orders.active == nil ? Page.allCases : [.log, .alerts], selection: $page) { tab in
            if tab == .log, state.orders.active != nil { return "Active orders" }
            return tab == .log && state.orders.unread > 0 ? "Log · \(state.orders.unread)" : tab.rawValue
        }
    }

    @ViewBuilder private func content(narrow: Bool) -> some View {
        if page == .alerts {
            MarketWatches(store: store, ticket: ticket, initial: editingWatch, narrow: narrow) { command in
                if send(command), case .watch = command { close() }
            }
        } else if page == .log || state.orders.active != nil {
            OrderColumns(narrow: narrow) {
                orderStatus
            } right: {
                history
            }
        } else if state.isTravelling || state.player.boardedShip == nil {
            VStack(spacing: 15) {
                Image(systemName: "person.crop.rectangle.stack").font(.largeTitle).foregroundStyle(PortPalette.brass)
                Text(state.isTravelling ? "Finish this trip to give new orders." : "Board a ship to give trading orders.")
                    .font(.headline).multilineTextAlignment(.center)
                Text("Market alerts are available at every port and in transit.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk).multilineTextAlignment(.center)
                Button("Set price alert") { page = .alerts }.buttonStyle(StationKeyStyle()).frame(maxWidth: 235)
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if page == .standing, let port = state.player.currentStation {
            StandingTradeDesk(store: store, port: port, narrow: narrow, approve: approve)
                .id(state.currentTime)
        } else if page == .buy {
            LimitPurchaseDesk(store: store, ticket: ticket, narrow: narrow, revision: revisedBuy, approve: approve)
        } else if let route = Binding($route) {
            FlightOrderDesk(route: route, live: state, narrow: narrow, paused: state.isPaused, approve: approve)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func startRoute() {
        guard state.orders.active == nil, !state.isTravelling else { return }
        let intent: PlannerIntent?
        if case .route(let entry) = request { intent = entry } else { intent = nil }
        if let step = RouteDraft(state: state, catalog: catalog, planner: store.transferPlanner, intent: intent) {
            route = OrderRoute(current: step)
        }
    }

    @discardableResult private func send(_ command: GameCommand) -> Bool {
        if case .rejected(let reason) = store.send(command) {
            error = reason.message
            return false
        }
        error = nil
        return true
    }

    private func approve(_ instruction: TradeInstruction) {
        guard let ship = state.player.activeShip, send(.schedule(instruction, ship: ship)) else { return }
        close()
    }

    private var orderStatus: some View {
        VStack(alignment: .leading, spacing: 15) {
            if let active = state.orders.active {
                InstrumentLabel(state.isPaused ? "Orders paused" : "Orders active", tone: PortPalette.keyLight)
                if let ship = state.player.boardedShip {
                    Text(ship.displayName).font(.title2.bold())
                }
                switch active.instruction {
                case .standing(let line):
                    if let report = state.orders.standing {
                        StandingStatus(summary: report, catalog: catalog)
                    }
                    if let date = active.retryDeparture {
                        AccountLine("Recheck", GameTimeText.stamp(date))
                        if let entry = state.orders.entries.first(where: { $0.kind == .waiting }) {
                            Text(entry.message).orderHint()
                        }
                    } else if let flight = state.activeJourney {
                        AccountLine("En route", catalog.portName(flight.destination))
                        AccountLine("Arrive", GameTimeText.stamp(flight.arrivesAt))
                    }
                    Text("Spend up to \(line.maximumSpend.credits) per run. Keep \(line.cashReserve.credits) and \(line.fuelReserve) fuel. Minimum net \(line.minimumNet.credits).").orderHint()
                case .purchase(let order):
                    HStack {
                        CommodityIcon(id: order.buy.item, size: 55)
                        Text("\(order.buy.quantity) × \(catalog.good(order.buy.item))").font(.headline)
                    }
                    AccountLine("Unit limit", order.buy.unitCeiling.credits)
                    AccountLine("Maximum spend", order.maximumSpend.credits)
                    AccountLine("Expires", GameTimeText.stamp(order.through))
                    Text("Buy the full quantity as soon as both limits are met, then pause.").orderHint()
                case .route(let legs):
                    ForEach(Array(legs.enumerated()), id: \.offset) { index, approved in
                        let live = active.index == index
                        let leg = live ? (active.leg ?? approved) : approved
                        VStack(alignment: .leading, spacing: 6) {
                            InstrumentLabel("Leg \(index + 1) · \(index < active.index ? "Complete" : live && active.journey != nil ? "In flight" : live ? "Waiting" : "Queued")",
                                            tone: live ? PortPalette.keyLight : PortPalette.secondaryInk)
                            HStack {
                                WorldBadge(port: leg.destination, catalog: catalog, size: 34)
                                Text("\(catalog.portName(leg.origin)) → \(catalog.portName(leg.destination))").font(.headline)
                            }
                            Text("\(GameTimeText.stamp(leg.departure)) · \(leg.burn.rawValue.capitalized)").orderHint()
                            if live, active.usedAlternate == true {
                                Text("Using approved alternate").orderHint()
                            } else if live, let next = active.retrySale ?? active.retryDeparture, active.journey == nil {
                                Text("\(active.retrySale == nil ? "Departure retry" : "Sale retry") · \(GameTimeText.stamp(next))").orderHint()
                            } else {
                                Text(approved.policyName).orderHint()
                            }
                            if let cabin = leg.cabin {
                                Text(cabin.seatLabel + " · " + cabin.baggageLabel).font(.callout.bold())
                                CabinList(booking: cabin)
                                Text("Connect by " + GameTimeText.stamp(cabin.dueAt)).orderHint()
                            }
                            if let job = leg.offer { Text(job.lane.name).font(.callout.bold()) }
                            ForEach(leg.purchases, id: \.item) { buy in
                                Text("Buy \(buy.quantity) × \(catalog.good(buy.item)) up to \(buy.unitCeiling.credits) each").orderHint()
                            }
                            Text("\(leg.maximumSpend.credits) cap · \(leg.fuelReserve) fuel reserve").orderHint()
                            if let floor = leg.minimumSpotProceeds { Text("Sell all extras for at least \(floor.credits)").orderHint() }
                        }.opacity(index < active.index ? 0.65 : 1)
                        DockRule()
                    }
                }
                Text(state.isPaused ? "Close Orders and press Resume to continue." : "The clock resumes when you close Orders.")
                    .orderHint()
                Button("Cancel pending orders") { confirmCancel = true }
                    .buttonStyle(StationKeyStyle()).accessibilityIdentifier("orders.cancel")
                    .consoleHelp("Review cancellation of pending work. A flight already underway keeps its terms.")
            } else {
                let last = state.orders.entries.first { $0.kind != .price }
                if let last {
                    InstrumentLabel(GameTimeText.stamp(last.date), tone: PortPalette.keyLight)
                    Text(last.kind == .stopped ? "Orders stopped" : last.kind == .arrived ? "Route complete" : "Last order")
                        .font(.system(size: 26, weight: .heavy).width(.condensed))
                        .foregroundStyle(last.kind == .stopped ? PortPalette.warning : PortPalette.ink)
                    if last.kind == .stopped {
                        Text(last.message).font(.callout)
                        if !state.isPaused { Text("Ship held at the berth. Dock time continues outside Orders.").orderHint() }
                    }
                    if let report = state.orders.lastReport {
                        if let net = report.net {
                            AccountLine("Legs flown", "\(report.legs) · \(GameTimeText.interval(report.duration))")
                            AccountLine("Realized net", net.netText, color: net.netColor)
                        }
                        AccountLine("Cash change", report.cashChange.netText, color: report.cashChange.netColor)
                        if report.net != nil && state.orders.standing?.end?.id != last.id {
                            Text("Net deducts the cost of delivered goods and fuel burned. Cash counts payments and purchases.").orderHint()
                        }
                    }
                    DockRule()
                } else {
                    InstrumentLabel("Captain’s desk", tone: PortPalette.brass)
                    Text("No active orders").font(.title2.bold())
                }
                AccountLine("Balance", state.player.credits.credits)
                if let ship = state.player.boardedShip {
                    AccountLine("Ship", ship.displayName)
                    AccountLine("On board", ship.lots.reduce(0) { $0 + $1.quantity }.itemCount)
                    AccountLine("Fuel", "\(ship.fuel) / \(ship.fuelCapacity)")
                }
                if let station = state.player.currentStation { AccountLine("Port", catalog.portName(station)) }
                if state.isPaused { Text("The clock will stay paused until you press Resume.").orderHint() }
                if !state.isTravelling, state.player.boardedShip != nil {
                    if let recovery {
                        StoppedRoute(edit: Binding(get: { self.recovery ?? recovery }, set: { self.recovery = $0 }),
                                     state: state, catalog: catalog, paused: state.isPaused) {
                            // Approve exactly the proposal on screen now.
                            approve((self.recovery ?? recovery).proposal.instruction)
                        } discard: {
                            self.recovery = nil
                        }
                        DockRule()
                    } else if let stopped = state.orders.revision, case .route(let legs) = stopped.instruction {
                        Button("Review stopped route") {
                            if let found = store.transferPlanner.recovery(from: state, catalog: catalog) {
                                recovery = RecoveryEdit(found, run: stopped, planner: store.transferPlanner)
                            } else {
                                error = "The held legs no longer start at this berth. Plan a new route."
                            }
                        }
                        .buttonStyle(StationKeyStyle(primary: true)).accessibilityIdentifier("orders.resume")
                        .consoleHelp("Requote the unflown legs with your approved limits. Nothing runs until you approve again.")
                        Text(stopped.index == 0 && legs.count == 1
                             ? "Requote this leg at the current time and approve it again."
                             : stopped.index + 1 == legs.count
                                ? "Leg \(legs.count) of \(legs.count) is held with its limits. Completed legs are never repeated."
                                : "Legs \(stopped.index + 1)–\(legs.count) of \(legs.count) are held with their limits. Completed legs are never repeated.")
                            .orderHint()
                    }
                    if recovery == nil, let stopped = state.orders.revision {
                        if let leg = stopped.leg {
                            Button("Edit stopped leg") {
                                if var edit = RouteDraft(state: state, catalog: catalog, planner: store.transferPlanner) {
                                    edit.review(leg)
                                    route = OrderRoute(current: edit)
                                    page = .route
                                }
                            }
                            .buttonStyle(StationKeyStyle()).accessibilityIdentifier("orders.revise")
                            Text("Open the first held leg in the planner. Later legs are dropped from that draft.").orderHint()
                        } else if case .purchase(let buy) = stopped.instruction {
                            Button("Review limit buy") {
                                revisedBuy = buy
                                page = .buy
                            }
                            .buttonStyle(StationKeyStyle(primary: true)).accessibilityIdentifier("orders.revise")
                            Text("Review the previous limits and choose a new expiry.").orderHint()
                        }
                    }
                    if let record = state.orders.standing, record.end?.id == last?.id {
                        AccountLine("Service included", record.serviceCost.credits)
                        Text("Net includes authorized service and settled cargo. Unsold cargo stays in the hold.").orderHint()
                        Button("Review standing orders") { page = .standing }
                            .buttonStyle(StationKeyStyle(primary: true)).accessibilityIdentifier("standing.again")
                    }
                    Button("Plan a route") { startRoute(); page = .route }
                        .buttonStyle(StationKeyStyle(primary: state.orders.revision == nil))
                    Button("Place a limit buy") { revisedBuy = nil; page = .buy }.buttonStyle(StationKeyStyle())
                }
                Button("Manage price alerts") { page = .alerts }.buttonStyle(StationKeyStyle())
            }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 14) {
            InstrumentLabel("Order log • Cash movement", tone: PortPalette.keyLight)
            if state.orders.entries.isEmpty {
                Text("Departures, fills, stopped orders and price alerts will appear here.").orderHint()
            }
            ForEach(state.orders.entries) { entry in
                let tone = entry.kind == .stopped ? PortPalette.warning : PortPalette.instrumentBlue
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: entry.kind.symbol).font(.body.bold()).foregroundStyle(tone)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            InstrumentLabel(GameTimeText.stamp(entry.date), tone: tone)
                            Spacer(minLength: 4)
                            if entry.credits != 0 {
                                Text(entry.credits.netText).font(.system(.callout, design: .monospaced, weight: .bold))
                                    .foregroundStyle(entry.credits.netColor)
                            }
                        }
                        Text(entry.message).font(.system(size: 15, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                        if let signal = entry.signal {
                            Button("Review price target") { editingWatch = signal; page = .alerts }
                                .buttonStyle(.console).font(.callout.bold()).foregroundStyle(PortPalette.keyLight)
                                .frame(minHeight: 35)
                        }
                    }
                }
                DockRule()
            }
        }
    }
}

/// The unflown legs of a stopped route with the captain's own edits. Every
/// edit and every state change requotes the whole proposal. Only an
/// explicit approval turns it back into orders.
struct RecoveryEdit {
    private(set) var proposal: RouteRecovery
    /// The stopped instruction this proposal resumes.
    let run: OrderRun
    private let planner: GameTransferPlanner

    init(_ recovery: RouteRecovery, run: OrderRun, planner: GameTransferPlanner) {
        proposal = recovery
        self.run = run
        self.planner = planner
    }

    var legs: [ScheduledLeg] { proposal.legs }
    var review: RouteReview { proposal.review }

    mutating func apply(_ conflict: RouteConflict, in state: GameState, catalog: GameCatalog) {
        proposal = planner.revising(proposal, legs: review.fixing(conflict), from: state, catalog: catalog)
    }

    mutating func repair(_ change: RouteChange, in state: GameState, catalog: GameCatalog) {
        if let next = planner.repairing(change, in: proposal, from: state, catalog: catalog) { proposal = next }
    }

    /// Stop the route after `count` legs.
    mutating func keep(_ count: Int, in state: GameState, catalog: GameCatalog) {
        guard (1..<legs.count).contains(count) else { return }
        proposal = planner.revising(proposal, legs: Array(legs.prefix(count)), from: state, catalog: catalog)
    }

    /// The same edits against the current state, or nil once the stopped
    /// route is gone, approved elsewhere or no longer at this berth.
    func revalidated(in state: GameState, catalog: GameCatalog) -> RecoveryEdit? {
        guard state.orders.revision == run,
              let next = planner.recovery(from: state, catalog: catalog, editing: legs) else { return nil }
        var copy = self
        copy.proposal = next
        return copy
    }
}

/// Resume a stopped route at this berth: what changed, which limit would
/// trip where, and one edit for each. Approval is a fresh authorization.
private struct StoppedRoute: View {
    @Binding var edit: RecoveryEdit
    let state: GameState
    let catalog: GameCatalog
    let paused: Bool
    let approve: () -> Void
    let discard: () -> Void

    private var proposal: RouteRecovery { edit.proposal }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            InstrumentLabel("Resume route · \(edit.legs.count) of \(proposal.total) legs", tone: PortPalette.keyLight)
            if proposal.completed > 0 {
                Text("\(proposal.completed) completed \(proposal.completed == 1 ? "leg is" : "legs are") settled and will not run again.").orderHint()
            }
            ForEach(Array(edit.legs.enumerated()), id: \.offset) { index, leg in
                let changes = Array(proposal.changes(on: index).enumerated())
                DockRule()
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentLabel("Leg \(proposal.completed + index + 1) · \(catalog.portName(leg.origin)) → \(catalog.portName(leg.destination))",
                                    tone: PortPalette.secondaryInk)
                    Text("\(GameTimeText.stamp(leg.departure)) · latest \(GameTimeText.stamp(leg.latestDeparture)) · \(leg.burn.rawValue.capitalized) · \(leg.policyName)").orderHint()
                    if let job = leg.offer { Text(job.lane.name).font(.callout.bold()) }
                    if let cabin = leg.cabin { Text(cabin.seatLabel + " · " + cabin.baggageLabel).font(.callout.bold()) }
                    ForEach(leg.purchases, id: \.item) { buy in
                        Text("Buy \(buy.quantity) × \(catalog.good(buy.item)) up to \(buy.unitCeiling.credits) each").orderHint()
                    }
                    Text("\(leg.maximumSpend.credits) cap · \(leg.fuelReserve) fuel reserve · "
                         + (leg.minimumSpotProceeds.map { "Sell extras ≥ \($0.credits)" } ?? "Keep extras")).orderHint()
                    if let quote = edit.review.projections.indices.contains(index) ? edit.review.projections[index] : nil {
                        AccountLine("Est. net", quote.net.netText, color: quote.net.netColor)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("orders.resume.leg.\(index)")
                ForEach(changes, id: \.offset) { offset, change in
                    changeRow(change, id: "\(index).\(offset)")
                }
                ForEach(Array(edit.review.conflicts(on: index).enumerated()), id: \.offset) { _, conflict in
                    RouteConflictRow(conflict: conflict, catalog: catalog) { edit.apply(conflict, in: state, catalog: catalog) }
                }
                if index > 0 {
                    Button("End the route before this leg") { edit.keep(index, in: state, catalog: catalog) }
                        .buttonStyle(StationKeyStyle()).accessibilityIdentifier("orders.resume.drop.\(index)")
                }
            }
            ForEach(Array(proposal.changes(on: edit.legs.count).enumerated()), id: \.offset) { offset, change in
                changeRow(change, id: "end.\(offset)")
            }
            DockRule()
            Button("\(paused ? "Queue" : "Approve") \(edit.legs.count) \(edit.legs.count == 1 ? "leg" : "legs") again", action: approve)
                .buttonStyle(StationKeyStyle(primary: true))
                .disabled(!proposal.approvable)
                .accessibilityIdentifier("orders.resume.approve")
                .consoleHelp(proposal.approvable ? "Authorize the remaining legs with these terms and limits."
                             : "Settle each flagged change before approving.")
            Text(proposal.approvable
                 ? "This is a new approval of the terms shown. Each leg is checked again before any purchase or departure."
                 : "A flagged leg can’t fly as shown. Settle it here or edit the first leg in the planner.").orderHint()
            Button("Close review", action: discard).buttonStyle(StationKeyStyle())
        }
    }

    private func goods(_ items: [CommodityID: Int]) -> String {
        items.sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.value) × \(catalog.good($0.key))" }.joined(separator: ", ")
    }

    @ViewBuilder private func changeRow(_ change: RouteChange, id: String) -> some View {
        let leg = "Leg \(proposal.completed + change.leg + 1)"
        let tone = change.needsAction ? PortPalette.warning : PortPalette.brass
        Label(text(change, leg: leg), systemImage: change.needsAction ? "exclamationmark.triangle.fill" : "doc.badge.ellipsis")
            .font(.callout).foregroundStyle(tone).fixedSize(horizontal: false, vertical: true)
        if let action = action(change) {
            Button(action) { edit.repair(change, in: state, catalog: catalog) }
                .buttonStyle(StationKeyStyle()).accessibilityIdentifier("orders.resume.repair.\(id)")
        }
    }

    private func text(_ change: RouteChange, leg: String) -> String {
        switch change.kind {
        case .departureMoved(let from, let to):
            "\(leg) departure moved from \(GameTimeText.stamp(from)) to \(GameTimeText.stamp(to))."
        case .windowPassed(let latest, _):
            "\(leg) was approved to leave by \(GameTimeText.stamp(latest)). That window has passed."
        case .windowChanged(let from, let to):
            "\(leg) latest departure \(GameTimeText.stamp(to)), approved \(GameTimeText.stamp(from))."
        case .termsChanged(let from, let to):
            "\(leg) job revised · pays \(to.payout(at: to.dueAt).credits) by \(GameTimeText.stamp(to.dueAt)), sign by \(GameTimeText.stamp(to.acceptUntil)). Was \(from.payout(at: from.dueAt).credits) by \(GameTimeText.stamp(from.dueAt))."
        case .jobWithdrawn(let name): "\(leg) · \(name) was withdrawn."
        case .jobLapsed(let name): "\(leg) · \(name) can no longer be signed and delivered on time."
        case .jobBlocked(let name, let reason): "\(leg) · \(name) can’t be carried as set. \(reason)"
        case .jobReleased(let name): "\(leg) · \(name) released."
        case .purchaseKept(let item, let quantity, let jobUnits):
            jobUnits > 0
                ? "\(leg) still buys \(quantity) × \(catalog.good(item)). About \(jobUnits) were for the released job."
                : "\(leg) still buys \(quantity) × \(catalog.good(item)) for the released job's port. Edit the purchase to change it."
        case .capChanged(let from, let to): "\(leg) spending cap \(to.credits), approved \(from.credits)."
        case .ceilingChanged(let item, let from, let to):
            "\(leg) \(catalog.good(item)) ceiling \(to.map(\.credits) ?? "none"), approved \(from.map(\.credits) ?? "none")."
        case .floorChanged(let from, let to):
            "\(leg) spare cargo: \(to.map { "sell ≥ \($0.credits)" } ?? "keep aboard"), approved \(from.map { "sell ≥ \($0.credits)" } ?? "keep aboard")."
        case .reserveChanged(let from, let to): "\(leg) fuel reserve \(to), approved \(from)."
        case .burnChanged(let from, let to): "\(leg) burn \(to.rawValue.capitalized), approved \(from.rawValue.capitalized)."
        case .responseChanged: "\(leg) response to tripped limits differs from approval."
        case .originChanged(let from, let to):
            "\(leg) leaves from \(catalog.portName(to)) instead of \(catalog.portName(from))."
        case .jobAdded(let name): "\(leg) · adds \(name)."
        case .cabinUnavailable: "\(leg) passengers can no longer board this departure."
        case .cabinChanged: "\(leg) passengers differ from the approved booking."
        case .buyQuoteMoved(let item, let quoted, let approved):
            "\(leg) \(catalog.good(item)) last unit now \(quoted.credits) · approved up to \(approved.credits)."
        case .purchaseChanged(let item, let from, let to):
            "\(leg) buys \(to) × \(catalog.good(item)), approved \(from)."
        case .rerouted(let from, let to):
            "\(leg) goes to \(catalog.portName(to)) instead of \(catalog.portName(from))."
        case .legsDropped(let count):
            "\(count) approved \(count == 1 ? "leg is" : "legs are") dropped from the end of the route."
        case .cargoAboard(let held):
            "Aboard: \(goods(held)). Sold only where a leg has an approved floor. A job's goods aboard can stand in for its purchase; other purchases stay as approved."
        }
    }

    private func action(_ change: RouteChange) -> String? {
        guard edit.legs.indices.contains(change.leg) else { return nil }
        var trial = edit.legs[change.leg]
        let before = edit.legs[change.leg].purchases
        guard change.repair(&trial) else { return nil }
        // Show the quantity change on the button before it is made.
        func buying(_ item: CommodityID) -> String {
            let from = before.first { $0.item == item }?.quantity ?? 0
            let to = trial.purchases.first { $0.item == item }?.quantity ?? 0
            return "Buy \(to) × \(catalog.good(item)) instead of \(from)"
        }
        return switch change.kind {
        case .jobWithdrawn, .jobLapsed, .jobBlocked: "Release the job · purchases stay until you change them"
        case .termsChanged: "Decline the revised job · purchases stay until you change them"
        case .cabinUnavailable: "Clear passengers"
        case .windowPassed: "Set a new window from \(GameTimeText.stamp(trial.departure)) to \(GameTimeText.stamp(trial.latestDeparture))"
        case .cargoAboard: trial.offer.map { buying($0.commodity) + " · the job still gets \($0.quantity)" }
        case .purchaseKept(let item, _, _): buying(item)
        default: nil
        }
    }
}

private extension OrderEntry.Kind {
    var symbol: String {
        switch self {
        case .waiting: "clock.arrow.circlepath"
        case .approved: "signature"
        case .departed: "arrow.up.right.circle.fill"
        case .arrived: "flag.checkered"
        case .filled: "shippingbox.fill"
        case .stopped: "exclamationmark.triangle.fill"
        case .price: "bell.fill"
        case .cancelled: "xmark.circle"
        }
    }
}

struct OrderColumns<Left: View, Right: View>: View {
    let narrow: Bool
    @ViewBuilder let left: () -> Left
    @ViewBuilder let right: () -> Right

    var body: some View {
        if narrow {
            WorkPane {
                VStack(alignment: .leading, spacing: 17) { left(); DockRule(); right() }.padding(16)
            }.scrollDismissesKeyboard(.interactively)
        } else {
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    WorkPane { left().padding(proxy.size.width > 900 ? 20 : 14) }
                        .frame(width: proxy.size.width * 0.426)
                    Rectangle().fill(PortPalette.seam).frame(width: 1)
                    WorkPane { right().padding(proxy.size.width > 900 ? 20 : 14) }
                        .background(PortPalette.deepSteel.opacity(0.77))
                }
            }
        }
    }
}

extension View {
    func orderHint() -> some View {
        font(.system(size: 14, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
    }
}
