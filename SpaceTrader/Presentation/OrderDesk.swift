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
    @State private var ticket: MarketTicket
    @State private var error: String?
    /// The running orders as the captain saw them when asking to cancel.
    @State private var cancelling: CancelOrdersRequest?
    /// The held run as the captain reviewed it when asking to set it aside.
    @State private var settingAside: SetAsideRequest?
    @State private var editingWatch: PriceWatch?
    @State private var revisedBuy: LimitOrder?
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Closes Orders and opens the Ledger on the docked arrival, whatever
    /// desk was underneath. It sells nothing.
    let openArrival: (() -> Void)?

    init(store: GameStore, request: OrdersRequest, close: @escaping () -> Void, openArrival: (() -> Void)? = nil) {
        self.store = store
        self.request = request
        self.close = close
        self.openArrival = openArrival
        let state = store.state
        var selected = MarketTicket(item: CommodityID(rawValue: "commodity.water"))
        let initial: Page
        switch request {
        case .alert(let trade): selected = trade; initial = .alerts
        case .purchase(let trade): selected = trade; initial = .buy
        case .route: initial = .route
        case .report: initial = .log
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
            if page == .route { startRoute() }
            if page == .log, state.orders.unread > 0 { store.send(.readOrders) }
        }
        .onChange(of: state.currentTime) {
            // The plan is requoted from the new clock. Every button checks
            // its terms again when pressed.
            if state.orders.active != nil || state.isTravelling { page = .log }
            error = "Time advanced while away. Check the updated dates and prices."
        }
        .gameDialog(item: $cancelling) { request in
            OrderDecisions.cancel(request, state: state, catalog: catalog) { cancel(request) }
        }
        .gameDialog(item: $settingAside) { request in
            // Only the held route as reviewed, held by the same stop.
            OrderDecisions.setAside(request, state: state, catalog: catalog) {
                error = OrderDecisions.setAside(request, in: store)
            }
        }
    }

    /// Cancel only the orders the captain reviewed. Orders that moved on
    /// since (another window, a catch-up, a new approval) are left running
    /// and the captain is asked to look again.
    private func cancel(_ request: CancelOrdersRequest) {
        error = OrderDecisions.cancel(request, in: store)
        if error == nil { close() }
    }

    /// What an approved wait holds, until when, and the way out: cancel
    /// and fly by hand, then decide the sale at landing.
    static func retryNote(_ run: OrderRun, leg: ScheduledLeg, state: GameState, catalog: GameCatalog) -> String {
        let until = state.retryEnds(run).map { " until \(GameTimeText.stamp($0))" } ?? ""
        if run.retrySale != nil {
            return "Spare cargo stays aboard at \(catalog.portName(leg.destination)); the sale is retried daily\(until), then later legs are held for review. Signed freight is never sold. To decide now, cancel and sell or keep it at the Market."
        }
        return "The ship waits at \(catalog.portName(leg.origin)) and retries daily\(until). Nothing is bought, signed or boarded until it leaves. To go now, cancel and fly by hand; you choose the sale at landing."
    }

    /// What cancelling leaves behind, named. A flight in progress still
    /// lands and settles what is owed at that port; signed freight for a
    /// later port rides on, stays owed there, and no order will carry it.
    static func cancelMessage(_ state: GameState, _ catalog: GameCatalog) -> String {
        CancelOutcome(state, catalog).message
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
            // A new berth or hull starts a new draft. The clock does not:
            // typing and a forecast for the same decisions survive a tick.
            StandingTradeDesk(store: store, port: port, narrow: narrow, approve: approve)
                .id(StandingDeskKey(port: port, ship: state.player.activeShip))
        } else if page == .buy {
            LimitPurchaseDesk(store: store, ticket: ticket, narrow: narrow, revision: revisedBuy, approve: approve)
        } else if page == .route {
            routePage(narrow: narrow)
        } else {
            VStack(spacing: 12) {
                Image(systemName: "dock.arrow.down.rectangle").font(.largeTitle).foregroundStyle(PortPalette.brass)
                    .accessibilityHidden(true)
                Text("Dock to give standing orders.").font(.headline)
                Button("Open the order log") { page = .log }.buttonStyle(StationKeyStyle()).frame(maxWidth: 235)
            }
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("orders.undocked")
        }
    }

    /// The same saved plan Flight, Jobs and Cabin show. Opening Orders
    /// changes nothing; approval is explicit and covers the stops chosen.
    @ViewBuilder private func routePage(narrow: Bool) -> some View {
        if let review = store.voyageReview(), !review.draft.stops.isEmpty {
            // Each column already scrolls on a wide desk, and the whole
            // desk on a narrow one: no scroll view of their own inside.
            OrderColumns(narrow: narrow) {
                VoyagePlanPanel(store: store, review: review, compact: narrow).padding(12)
            } right: {
                VStack(alignment: .leading, spacing: 10) {
                    InstrumentLabel("Approve as orders", tone: PortPalette.keyLight)
                    Text("Orders fly the stops you approve with each stop’s limits. Stops after them stay in the plan to fly by hand or approve later.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    PlanAuthorizeBar(store: store, mode: .orders, done: close)
                }
                .padding(12)
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.largeTitle).foregroundStyle(PortPalette.brass)
                Text("No route planned yet.").font(.headline)
                Text("Choose a destination in Flight, or add a job or passengers. Your plan appears here to approve.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk).multilineTextAlignment(.center)
                if state.orders.active == nil, !state.isTravelling {
                    PlanSuggestionMenu(store: store, title: "Start from a suggestion")
                }
            }
            .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("orders.noPlan")
        }
    }

    /// A route request from another desk joins the shared plan first.
    private func startRoute() {
        guard state.orders.active == nil, !state.isTravelling else { return }
        if case .route(let entry) = request, !entry.isEmpty, store.voyageDraft == nil {
            store.proposeVoyage(entry)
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
        // A repeated press after approval finds orders running and does
        // nothing; the first press already closed the desk.
        guard state.orders.active == nil, let ship = state.player.activeShip,
              send(.schedule(instruction, ship: ship)) else { return }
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
                    // Only this run's summary, never one an earlier line left.
                    if let debrief = StandingDebrief.running(state) {
                        StandingStatus(debrief: debrief, figures: OrderFigures.current(state.orders), catalog: catalog)
                    } else {
                        if let figures = OrderFigures.current(state.orders) {
                            OrderTotalsPanel(figures: figures, running: true)
                        }
                        if let date = active.retryDeparture {
                            AccountLine("Recheck", GameTimeText.stamp(date))
                            // Only the entry that began this wait, never an
                            // earlier wait's or an earlier line's.
                            if let since = active.waitingSince,
                               let entry = state.orders.entries.first(where: { $0.kind == .waiting && $0.date == since && $0.date >= active.issued }) {
                                Text(entry.message).orderHint()
                            }
                        } else if let flight = state.activeJourney {
                            AccountLine("En route", catalog.portName(flight.destination))
                            AccountLine("Arrive", GameTimeText.stamp(flight.arrivesAt))
                        }
                        // The status lists the approved limits itself.
                        Text("Spend up to \(line.maximumSpend.credits) per flight. Keep \(line.cashReserve.credits) and \(line.fuelReserve) fuel. Minimum net \(line.minimumNet.credits).").orderHint()
                    }
                case .purchase(let order):
                    HStack {
                        CommodityIcon(id: order.buy.item, size: 55)
                        Text("\(order.buy.quantity) × \(catalog.good(order.buy.item))").font(.headline)
                    }
                    AccountLine("Unit limit", OrderLimitText.ceiling(order.buy.unitCeiling))
                    AccountLine("Maximum spend", OrderLimitText.cap(order.maximumSpend))
                    AccountLine("Expires", GameTimeText.stamp(order.through))
                    AccountLine("Available cash", state.player.credits.credits)
                    Text("Buy the full quantity as soon as both limits are met, then pause.").orderHint()
                case .route(let legs):
                    let work = state.routeWork(active)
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
                                Text(Self.retryNote(active, leg: leg, state: state, catalog: catalog))
                                    .orderHint().accessibilityIdentifier("orders.retry.note")
                            } else {
                                Text(approved.policyName).orderHint()
                            }
                            if let cabin = leg.cabin {
                                Text(cabin.seatLabel + " · " + cabin.baggageLabel).font(.callout.bold())
                                CabinList(booking: cabin)
                                Text("Connect by " + GameTimeText.stamp(cabin.dueAt)).orderHint()
                            }
                            if let job = leg.offer {
                                Text(job.lane.name).font(.callout.bold())
                                Text("Direct job · \(job.quantity) × \(catalog.good(job.commodity)) for \(catalog.portName(job.destination)) by \(GameTimeText.stamp(job.dueAt)) · signs at departure").orderHint()
                            }
                            RouteWorkRows(work: work.filter { $0.leg == index }, leg: index, origin: leg.origin, catalog: catalog)
                            ForEach(leg.purchases, id: \.item) { buy in
                                Text(OrderLimitText.buy(buy, catalog: catalog)).orderHint()
                            }
                            Text(OrderLimitText.cap(leg.maximumSpend) + " · \(leg.fuelReserve) fuel reserve").orderHint()
                            if leg.minimumSpotProceeds != nil {
                                Text(leg.saleSummary(catalog: catalog) + " on arrival, or keep it aboard. Signed freight is never sold.").orderHint()
                            }
                        }.opacity(index < active.index ? 0.65 : 1)
                        DockRule()
                    }
                    if let figures = OrderFigures.current(state.orders) {
                        OrderTotalsPanel(figures: figures, running: true)
                        DockRule()
                    }
                }
                Text(state.isPaused ? "Close Orders and press Resume to continue." : "The clock resumes when you close Orders.")
                    .orderHint()
                Button("Cancel pending orders") { cancelling = CancelOrdersRequest(state, catalog) }
                    .buttonStyle(StationKeyStyle()).accessibilityIdentifier("orders.cancel")
                    .consoleHelp("Review what cancelling ends and what stays owed. A flight already underway keeps its terms.")
            } else {
                let last = state.orders.entries.first { $0.kind != .price }
                let figures = LastOrderFigures.resolve(state.orders)
                // The last orders, when they were a standing line proven by
                // its own end: never an earlier line's summary.
                let debrief = StandingDebrief.ended(state.orders)
                // The line's tiles show its whole net and cash when the
                // engine's totals cover the same period: the breakdown below
                // then lists only the parts.
                let shared: Bool = if case .totals(let kept) = figures, let debrief { debrief.sharesPeriod(kept) } else { false }
                if let last {
                    InstrumentLabel(GameTimeText.stamp(last.date), tone: PortPalette.keyLight)
                    // One outcome: a standing line's names the port it ended at.
                    let headline: String = if let debrief, case .ended(let end) = debrief.phase {
                        StandingEnding.title(end, port: debrief.endPort, catalog: catalog)
                    } else { OrderHeadline.title(last) }
                    Text(headline)
                        .font(.system(size: 26, weight: .heavy).width(.condensed))
                        .foregroundStyle(debrief != nil ? StandingEnding.tone(last)
                                         : last.kind == .stopped ? PortPalette.warning : PortPalette.ink)
                        .accessibilityIdentifier("orders.last.title")
                    if last.kind == .stopped {
                        // The debrief names a known cause with its figures;
                        // the log's words stay whenever they say more.
                        if !(debrief.map { $0.namesStop(catalog) } ?? false) { Text(last.message).font(.callout) }
                        if !state.isPaused { Text("Ship held at the berth. Dock time continues outside Orders.").orderHint() }
                        // A final stop's sale fell short: nothing is held for
                        // review, the choice is the captain's at this berth.
                        berthSale
                    }
                    if let debrief {
                        StandingDebriefPanel(debrief: debrief, state: state, catalog: catalog, explained: figures.breaksDown,
                                             totalsIDs: shared, showsOutcome: false)
                    }
                    lastFigures(figures, debrief: debrief, wholeShown: shared)
                    DockRule()
                } else if figures != .none || debrief != nil {
                    // Price alerts rotated every order entry out of the log.
                    // The figures were kept, not the news that ended them:
                    // no date, no outcome, and nothing running or new.
                    InstrumentLabel("Captain’s desk", tone: PortPalette.brass)
                    Text("Last order")
                        .font(.system(size: 26, weight: .heavy).width(.condensed))
                        .accessibilityIdentifier("orders.last.rotated")
                    Text("No orders are running. Price alerts have since pushed this order out of the log. Its figures were kept.")
                        .orderHint()
                    // Only when the kept account proves that stop is still
                    // the last order news for this arrival.
                    berthSale
                    // The line's own summary keeps its end, its work and its
                    // last miss after the log lost them.
                    if let debrief {
                        StandingDebriefPanel(debrief: debrief, state: state, catalog: catalog, explained: figures.breaksDown,
                                             totalsIDs: shared)
                    }
                    lastFigures(figures, debrief: debrief, wholeShown: shared)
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
                    if let held = store.stoppedPlan() {
                        StoppedRouteCard(store: store, held: held,
                                         headline: last?.kind == .stopped ? last?.message : nil,
                                         openArrival: openArrival ?? close,
                                         openPlan: { page = .route },
                                         setAside: { settingAside = SetAsideRequest(held.run, state.orders) })
                    } else if let stopped = state.orders.revision {
                        if case .route(let legs) = stopped.instruction, legs.indices.contains(stopped.index) {
                            // Held for another hull or berth: reviewed there, on
                            // the shared plan, never as a one-leg copy here.
                            let leg = legs[stopped.index]
                            Text("A route is held for review at \(catalog.portName(leg.origin)) for \(state.player.ownedShips[stopped.ship]?.displayName ?? "another ship"). Board it there to review it, or set it aside.")
                                .orderHint().accessibilityIdentifier("orders.stopped.elsewhere")
                            Button("Set held route aside") { settingAside = SetAsideRequest(stopped, state.orders) }
                                .buttonStyle(StationKeyStyle()).accessibilityIdentifier("orders.setAside")
                        } else if case .purchase(let buy) = stopped.instruction {
                            Button("Review limit buy") {
                                revisedBuy = buy
                                page = .buy
                            }
                            .buttonStyle(StationKeyStyle(primary: true)).accessibilityIdentifier("orders.revise")
                            Text("Review the previous limits and choose a new expiry.").orderHint()
                        }
                    }
                    // One lit key: a sale waiting at this berth comes first,
                    // then reviewing the line that just ended, then a route.
                    let selling = berthSaleShown
                    let reviewing = state.orders.standing.map { $0.end != nil && $0.end?.id == last?.id } ?? false
                    if reviewing {
                        Button("Review standing orders") { page = .standing }
                            .buttonStyle(StationKeyStyle(primary: !selling)).accessibilityIdentifier("standing.again")
                            .consoleHelp("Open Standing to set up a new line from this berth. Nothing runs until you approve.")
                    }
                    Button("Plan a route") { startRoute(); page = .route }
                        .buttonStyle(StationKeyStyle(primary: state.orders.revision == nil && !reviewing && !selling))
                    Button("Place a limit buy") { revisedBuy = nil; page = .buy }.buttonStyle(StationKeyStyle())
                }
                Button("Manage price alerts") { page = .alerts }.buttonStyle(StationKeyStyle())
            }
        }
    }

    /// The spare cargo from the arrival held at this berth, still aboard:
    /// one action opens it in Ledger. Opening it sells nothing.
    @ViewBuilder private var berthSale: some View {
        if berthSaleShown, let arrival = store.forecasts.arrival {
            BerthSaleAction(aboard: arrival.aboard, open: openArrival ?? close)
        }
    }

    /// The berth sale's action is on the desk, and lit.
    private var berthSaleShown: Bool {
        guard let receipt = state.saleHeldAtBerth, let arrival = store.forecasts.arrival else { return false }
        return arrival.id == receipt.id && arrival.aboard > 0
    }

    /// The last orders' figures, by source: see `LastOrderFigures`.
    /// `debrief`: a standing debrief above already shows the flights, the
    /// whole line's net and its cash, so only the breakdown follows, and
    /// nothing at all for a line that flew and paid nothing. `wholeShown`:
    /// that net and cash are these totals' own, so they are not repeated.
    @ViewBuilder private func lastFigures(_ figures: LastOrderFigures, debrief: StandingDebrief? = nil,
                                          wholeShown: Bool = false) -> some View {
        let debriefed = debrief != nil
        let moved: Bool = switch figures {
        case .totals(let kept), .partial(let kept): kept.totals.moved
        case .report, .none: false
        }
        if !(debrief?.idle ?? false) || moved {
            lastFigureLines(figures, debriefed: debriefed, wholeShown: wholeShown)
        }
    }

    @ViewBuilder private func lastFigureLines(_ figures: LastOrderFigures, debriefed: Bool, wholeShown: Bool) -> some View {
        // Counted from approval: the engine's totals, which outlive the
        // log. An older run shows its whole summary or the log's report;
        // only without either does a count since the update appear,
        // labelled as partial.
        switch figures {
        case .totals(let figures):
            let totals = figures.totals
            if !debriefed, totals.departures > 0 || totals.landings > 0 {
                let duration = OrderFigures.lastSpan(state.orders).map { " · " + GameTimeText.interval($0) } ?? ""
                AccountLine("Legs flown", "\(totals.landings)" + duration)
            }
            OrderTotalsPanel(figures: figures, wholeShown: wholeShown)
        case .report(let report, let standing):
            if let net = report.net, !(debriefed && standing != nil) {
                AccountLine("Legs flown", "\(report.legs) · \(GameTimeText.interval(report.duration))")
                AccountLine(standing == nil ? "Realized net" : "Net after service", net.netText, color: net.netColor)
            }
            if !(debriefed && standing != nil) {
                AccountLine("Cash change", report.cashChange.netText, color: report.cashChange.netColor)
            }
            if let standing, !debriefed {
                AccountLine("Service included", standing.serviceCost.credits)
                Text("Whole run. Net already deducts authorized service and counts settled cargo. Unsold cargo stays in the hold.").orderHint()
            } else if standing == nil, report.net != nil {
                Text("Net deducts the cost of delivered goods and fuel burned. Cash counts payments and purchases.").orderHint()
            }
        case .partial(let figures):
            OrderTotalsPanel(figures: figures)
        case .none:
            EmptyView()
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
                        // This entry's cash by kind, from its own record.
                        if let money = entry.money, let parts = OrderTotalsText.money(money) {
                            Text(parts).font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("orders.log.money.\(entry.id)")
                        }
                        // An empty hop's landing: what the allowance has left.
                        if entry.kind == .arrived, let mark = entry.emptyLeg {
                            EmptyHopLogMark(mark: mark, key: "orders.log.emptyHop.\(entry.id)")
                        }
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

private struct StandingDeskKey: Hashable {
    let port: StationID
    let ship: ShipID?
}

/// Two columns side by side, each scrolling on its own, or one above the
/// other scrolling together on a narrow desk. Both are the same tree:
/// crossing the width moves the columns and switches which scroll view
/// scrolls, so nothing inside is rebuilt. A plate a column asked, a stop
/// being edited and the terms under review all survive a resize.
///
/// A desk that passes `reveal` can bring the right column into view on a
/// narrow desk by changing it. `ScrollViewProxy` can't reach the desk's
/// scroll view from inside a column, which sits in a scroll view of its
/// own, so the desk scrolls by its measured offset. Without `reveal`
/// nothing about scrolling changes.
struct OrderColumns<Left: View, Right: View>: View {
    let narrow: Bool
    /// Nil keeps the desk's scrolling as it always was. Pass a counter, and
    /// keep passing one, to scroll a narrow desk to the seam above the
    /// right column each time it changes.
    var reveal: Int? = nil
    @ViewBuilder let left: () -> Left
    @ViewBuilder let right: () -> Right
    /// Each column's full height, for the narrow desk to stack them.
    @State private var heights: [CGFloat] = [0, 0]
    @State private var position = ScrollPosition(edge: .top)
    @Environment(\.isScrollEnabled) private var scrollEnabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    /// Between the columns on a narrow desk.
    static var spacing: CGFloat { 17 }

    /// Where a reveal scrolls a narrow desk: the seam between the columns,
    /// one spacing below the left column, so the right column starts just
    /// under the top edge with the seam still showing what it follows.
    static func revealTop(leftHeight: CGFloat) -> CGFloat { leftHeight + spacing }

    var body: some View {
        GeometryReader { proxy in
            let pad: CGFloat = narrow ? 16 : proxy.size.width > 900 ? 20 : 14
            let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: Self.spacing)) : AnyLayout(HStackLayout(spacing: 0))
            // The desk scrolls only when narrow; on a wide desk it is held
            // to the window and each column scrolls instead.
            ScrollView(narrow ? .vertical : []) {
                layout {
                    column(0, left(), top: pad, bottom: narrow ? 0 : pad, pad: pad)
                        .frame(width: narrow ? nil : proxy.size.width * 0.426)
                    Rectangle().fill(PortPalette.seam)
                        .frame(width: narrow ? nil : 1, height: narrow ? 1 : nil)
                        .padding(.horizontal, narrow ? pad : 0)
                        // Decoration, kept out of VoiceOver on a desk that reveals.
                        .accessibilityHidden(reveal != nil)
                    column(1, right(), top: narrow ? 0 : pad, bottom: pad, pad: pad)
                        .background(PortPalette.deepSteel.opacity(narrow ? 0 : 0.77))
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: narrow ? nil : proxy.size.height, alignment: .topLeading)
            }
            .modifier(RevealPosition(position: $position, active: reveal != nil))
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: reveal) {
            guard narrow, reveal != nil else { return }
            let top = Self.revealTop(leftHeight: heights[0])
            withAnimation(reduced ? nil : .easeOut(duration: 0.2)) { position.scrollTo(y: top) }
        }
    }

    /// Tracks the desk's scroll position only for a desk that reveals, so
    /// every other desk scrolls exactly as before. Fixed for each desk:
    /// one that reveals always passes `reveal`.
    private struct RevealPosition: ViewModifier {
        @Binding var position: ScrollPosition
        let active: Bool

        func body(content: Content) -> some View {
            if active { content.scrollPosition($position) } else { content }
        }
    }

    /// One column in its own scroll view. On a wide desk it scrolls; on a
    /// narrow one it stands at its full height and the desk scrolls it.
    private func column(_ index: Int, _ content: some View, top: CGFloat, bottom: CGFloat, pad: CGFloat) -> some View {
        ScrollView(.vertical) {
            content
                .padding(EdgeInsets(top: top, leading: pad, bottom: bottom, trailing: pad))
                .frame(maxWidth: .infinity, alignment: .topLeading)
                // Laid out at its natural height either way: measured
                // here, it sizes the column on the narrow desk and places a
                // reveal. Rounded up,
                // so a fraction of a point never leaves it a scroll range.
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { heights[index] = $0 }
                // Only the column stops scrolling: a bounded box inside it,
                // such as long approval terms, still scrolls as before.
                .environment(\.isScrollEnabled, scrollEnabled)
        }
        .environment(\.isScrollEnabled, scrollEnabled && !narrow)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: narrow ? heights[index] : nil)
        .frame(maxWidth: .infinity, maxHeight: narrow ? nil : .infinity, alignment: .topLeading)
    }
}

extension View {
    func orderHint() -> some View {
        font(.system(size: 14, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
    }
}


/// Limits as the captain set them. "No unit limit" and "no spending cap"
/// stand for the sentinel a switched-off limit stores, never a price.
enum OrderLimitText {
    static func ceiling(_ value: Int) -> String {
        value >= VoyageItinerary.maximumQuantity ? "No unit limit" : value.credits + " each"
    }

    static func cap(_ value: Int) -> String {
        value >= VoyageItinerary.maximumQuantity ? "No spending cap" : value.credits + " cap"
    }

    static func buy(_ buy: PurchaseLimit, catalog: GameCatalog) -> String {
        let limit = buy.unitCeiling >= VoyageItinerary.maximumQuantity ? "no unit limit" : "up to \(buy.unitCeiling.credits) each"
        return "Buy \(buy.quantity) × \(catalog.good(buy.item)) · \(limit)"
    }
}

/// Signed freight on one approved leg: what it picks up at departure and
/// what is due at its port, each with its own state. Queued work is not
/// signed yet; a payment shown here is the buyer's, already in the log.
struct RouteWorkRows: View {
    let work: [RouteWork]
    let leg: Int
    let origin: StationID
    let catalog: GameCatalog

    var body: some View {
        ForEach(Array(work.enumerated()), id: \.offset) { _, item in
            let job = item.offer
            let goods = "\(job.quantity) × \(catalog.good(job.commodity))"
            let text = item.pickup
                ? "Picks up at \(catalog.portName(origin)): \(job.lane.name) · \(goods) for \(catalog.portName(job.destination)) by \(GameTimeText.stamp(job.dueAt))"
                : "Due here: \(job.lane.name) · \(goods) by \(GameTimeText.stamp(job.dueAt))"
            VStack(alignment: .leading, spacing: 2) {
                Text(text).font(.callout.bold()).fixedSize(horizontal: false, vertical: true)
                Text(Self.label(item.state, pickup: item.pickup))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.tone(item.state))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("orders.leg.\(leg + 1).\(item.pickup ? "pickup" : "due").\(job.id)")
        }
    }

    static func label(_ state: RouteWork.State, pickup: Bool) -> String {
        switch state {
        case .queued: pickup ? "Queued · signs when this leg departs, not signed yet" : "Queued · not signed yet"
        case .signed: "Signed · aboard and owed"
        case .delivered(let payment): "Delivered · buyer paid \(payment.credits)"
        case .released: "Released · unpaid, no longer owed"
        case .lapsed: "Expired · deadline passed, unpaid"
        case .refused: "Refused by the buyer · unpaid"
        case .closed: "Closed · signed on a flown leg; its record is no longer kept"
        }
    }

    static func tone(_ state: RouteWork.State) -> Color {
        switch state {
        case .queued: PortPalette.secondaryInk
        case .signed: PortPalette.keyLight
        case .delivered: PortPalette.instrumentBlue
        case .released, .lapsed, .refused: PortPalette.warning
        case .closed: PortPalette.secondaryInk
        }
    }
}

/// A route held for review at this berth, on the shared plan. The reason
/// is shown on the stop it belongs to; a leg that landed here is never
/// flown or paid again. Nothing runs until the captain approves the
/// reviewed stops again, or sets the held route aside.
struct StoppedRouteCard: View {
    let store: GameStore
    let held: StoppedPlan
    /// The stop message already shown above the card, if any.
    var headline: String? = nil
    /// Opens the Ledger on this berth's arrival, for a sale held here.
    var openArrival: (() -> Void)? = nil
    let openPlan: () -> Void
    let setAside: () -> Void

    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            InstrumentLabel("Held for review · \(held.completed) of \(held.total) legs flown", tone: PortPalette.warning)
                .accessibilityIdentifier("orders.stopped")
            if held.reason != headline {
                Text(held.reason).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("orders.stopped.reason")
            }
            if let landed = held.landed {
                Text(Self.landedLine(held, landed, catalog)).orderHint().accessibilityIdentifier("orders.stopped.landed")
            }
            if held.heldAtBerth {
                Text("The sale here stopped the route, at this berth. Sell or keep the spare cargo here, or change the next stop’s sale, before approving again.")
                    .orderHint().accessibilityIdentifier("orders.stopped.berth")
                if let open = openArrival, let arrival = store.forecasts.arrival, arrival.id == held.landed?.id, arrival.aboard > 0 {
                    BerthSaleAction(aboard: arrival.aboard, open: open)
                }
            } else if let line = Self.stopLine(held, catalog) {
                Text(line).orderHint().accessibilityIdentifier("orders.stopped.stop")
            }
            if !held.spare.isEmpty {
                Text("Spare aboard: \(Self.goods(held.spare, catalog)). It stays unless you sell it.")
                    .orderHint().accessibilityIdentifier("orders.stopped.spare")
            }
            ForEach(held.owed, id: \.id) { lot in
                Text("Still owed: \(lot.offer.lane.name) at \(catalog.portName(lot.destination)) by \(GameTimeText.stamp(lot.dueAt)).")
                    .orderHint().accessibilityIdentifier("orders.stopped.owed.\(lot.id.rawValue)")
            }
            if let index = held.blockedStop, let stop = held.quote.stops[safe: index] {
                let why = stop.issue?.message ?? stop.limits?.issue?.message ?? "Waits for prices within your limits."
                Label("Stop \(index + 1) · \(catalog.portName(stop.port)): \(why)", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("orders.stopped.blocked")
            }
            ForEach(held.requotes) { requote in
                RequoteRow(store: store, held: held, requote: requote)
            }
            let listed = held.changes.filter { !Self.shownAsRequote($0, held) }
            if !listed.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(held.planMatches || !held.planEdited ? "Since approval" : "Your plan differs from the held route").font(.caption.bold())
                    ForEach(Array(listed.enumerated()), id: \.offset) { _, change in
                        Text(Self.text(change, catalog)).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("orders.stopped.changes")
            }
            if let away = held.walkAway {
                Label(away, systemImage: "figure.walk.departure")
                    .font(.callout.bold()).foregroundStyle(PortPalette.brass).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("orders.stopped.walkAway")
            }
            if held.planMatches || held.planEdited {
                Button(held.planMatches ? "Review stopped route in plan" : "Review your plan") { openPlan() }
                    .buttonStyle(StationKeyStyle(primary: held.walkAway == nil)).accessibilityIdentifier("orders.revise")
            } else {
                Button("Rebuild stopped route in plan") {
                    if store.reviewStoppedRoute(held)?.wasAccepted ?? false { openPlan() }
                }
                .buttonStyle(StationKeyStyle(primary: held.walkAway == nil)).accessibilityIdentifier("orders.revise")
            }
            if held.planEdited {
                Button("Restore the held route in place of your plan") {
                    if store.reviewStoppedRoute(held, restore: true)?.wasAccepted ?? false { openPlan() }
                }
                .buttonStyle(StationKeyStyle()).accessibilityIdentifier("orders.restore")
                Text(Self.restoreNote(held)).orderHint().accessibilityIdentifier("orders.restore.note")
            }
            Text("Nothing runs until you approve the reviewed stops again. Approval rechecks today’s terms, caps and floors.")
                .orderHint()
            Button("Set held route aside") { setAside() }
                .buttonStyle(StationKeyStyle(primary: held.walkAway != nil)).accessibilityIdentifier("orders.setAside")
        }
    }

    /// Where the ship is held and which plan stop the problem is on, in
    /// the editor's stop numbers. Orders always hold before the next stop
    /// leaves; the recheck may have caught a later one.
    static func stopLine(_ held: StoppedPlan, _ catalog: GameCatalog) -> String? {
        guard let index = held.stoppedStop, let stop = held.itinerary.stops[safe: index],
              let first = held.itinerary.stops.first else { return nil }
        let origin = catalog.portName(held.itinerary.origin)
        func leg(_ i: Int, _ port: StationID) -> String {
            "stop \(i + 1) (\(catalog.portName(i == 0 ? held.itinerary.origin : held.itinerary.stops[i - 1].port)) → \(catalog.portName(port)))"
        }
        return index == 0
            ? "Held at \(origin) before \(leg(0, first.port)) left. Nothing was bought, signed or sold for it."
            : "Held at \(origin) before \(leg(0, first.port)) left, with nothing bought, signed or sold. The problem is on \(leg(index, stop.port))."
    }

    /// The leg that landed here, settled once. A zero payment says so.
    static func landedLine(_ held: StoppedPlan, _ landed: VoyageReceipt, _ catalog: GameCatalog) -> String {
        let port = catalog.portName(landed.journey.destination)
        let paid = landed.deliveryPayment > 0 ? "settled, \(landed.deliveryPayment.credits) paid" : "settled with nothing owed"
        return "The last leg landed at \(port) and \(paid). It is never flown or paid again."
    }

    /// A job change named by its own row with an action, not twice. Only
    /// the change for that same job is folded in; another job's change on
    /// the stop is still listed.
    static func shownAsRequote(_ change: RouteChange, _ held: StoppedPlan) -> Bool {
        held.requotes.contains { requote in
            guard requote.stop == change.leg else { return false }
            return switch change.kind {
            case .termsChanged(let from, _): from.id == requote.old.id
            case .jobWithdrawn(let name): requote.new == nil && name == requote.old.lane.name
            default: false
            }
        }
    }

    static func goods(_ items: [CommodityID: Int], _ catalog: GameCatalog) -> String {
        items.sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.value) × \(catalog.good($0.key))" }.joined(separator: ", ")
    }

    /// What restoring gives up: the edited plan, every stop of it.
    static func restoreNote(_ held: StoppedPlan) -> String {
        func stops(_ count: Int) -> String { count == 1 ? "1 stop" : "\(count) stops" }
        var note = "Restoring replaces your plan (\(stops(held.itinerary.stops.count))) with the held route’s \(stops(held.rebuilt.stops.count)). "
            + "Every edit since the stop is dropped."
        if held.unrebuilt > 0 { note += " \(stops(held.unrebuilt)) of the held route couldn’t be rebuilt and \(held.unrebuilt == 1 ? "is" : "are") left off." }
        return note
    }

    /// One difference from the approved legs, on its plan stop.
    static func text(_ change: RouteChange, _ catalog: GameCatalog) -> String {
        let leg = "Stop \(change.leg + 1)"
        return switch change.kind {
        case .departureMoved(let from, let to):
            "\(leg) leaves \(GameTimeText.stamp(to)), approved \(GameTimeText.stamp(from))."
        case .windowChanged(let from, let to):
            "\(leg) latest departure \(GameTimeText.stamp(to)), approved \(GameTimeText.stamp(from))."
        case .termsChanged(let from, let to):
            "\(leg) job revised · pays \(to.payout(at: to.dueAt).credits) by \(GameTimeText.stamp(to.dueAt)). Was \(from.payout(at: from.dueAt).credits) by \(GameTimeText.stamp(from.dueAt))."
        case .jobWithdrawn(let name): "\(leg) · \(name) was withdrawn."
        case .jobReleased(let name): "\(leg) · \(name) is no longer on this stop."
        case .purchaseKept(let item, let quantity, _): "\(leg) still buys \(quantity) × \(catalog.good(item))."
        case .capChanged(let from, let to): "\(leg) spend limit \(OrderLimitText.cap(to)), approved \(OrderLimitText.cap(from))."
        case .ceilingChanged(let item, let from, let to):
            "\(leg) \(catalog.good(item)) unit limit \(to.map(OrderLimitText.ceiling) ?? "none"), approved \(from.map(OrderLimitText.ceiling) ?? "none")."
        case .floorChanged(let from, let to):
            "\(leg) spare cargo: \(to.map { "sell ≥ \($0.credits)" } ?? "keep aboard"), approved \(from.map { "sell ≥ \($0.credits)" } ?? "keep aboard")."
        case .saleChanged(let from, let to):
            "\(leg) sells \(to.map { goods($0.units, catalog) } ?? "every free unit"), approved \(from.map { goods($0.units, catalog) } ?? "every free unit")."
        case .reserveChanged(let from, let to): "\(leg) fuel reserve \(to), approved \(from)."
        case .burnChanged(let from, let to): "\(leg) burn \(to.rawValue.capitalized), approved \(from.rawValue.capitalized)."
        case .responseChanged: "\(leg) response to failed limits differs from the approval."
        case .originChanged(let from, let to): "\(leg) leaves from \(catalog.portName(to)) instead of \(catalog.portName(from))."
        case .jobAdded(let name): "\(leg) · adds \(name)."
        case .cabinChanged: "\(leg) passengers differ from the approved booking."
        case .buyQuoteMoved(let item, let quoted, let approved):
            "\(leg) \(catalog.good(item)) last unit now \(quoted.credits) · approved up to \(OrderLimitText.ceiling(approved))."
        case .purchaseChanged(let item, let from, let to): "\(leg) buys \(to) × \(catalog.good(item)), approved \(from)."
        case .rerouted(let from, let to): "\(leg) goes to \(catalog.portName(to)) instead of \(catalog.portName(from))."
        case .legsDropped(let count): "\(count) approved \(count == 1 ? "stop is" : "stops are") no longer on the plan."
        case .continuationDropped(let count):
            "\(count) later planned \(count == 1 ? "stop" : "stops") (never approved) couldn’t be rebuilt and \(count == 1 ? "is" : "are") left off. Add \(count == 1 ? "it" : "them") again in the plan."
        }
    }
}

/// Spare cargo from this arrival waits at the berth: one action opens the
/// Ledger on that arrival. Opening it sells nothing.
struct BerthSaleAction: View {
    let aboard: Int
    let open: () -> Void

    var body: some View {
        Text("\(aboard.itemCount) of spare cargo from this arrival is still aboard. Choose the units to sell on its Ledger arrival, or keep them all at cost. Signed freight is never offered.")
            .orderHint().accessibilityIdentifier("orders.berth.note")
        Button("Open the arrival in Ledger") { open() }
            .buttonStyle(StationKeyStyle(primary: true)).accessibilityIdentifier("orders.berth.sale")
            .consoleHelp("Closes Orders and opens this arrival in Ledger. Nothing is sold until you choose.")
    }
}

/// A job on a held stop whose posting changed since approval. The new
/// terms go on the plan only when the captain takes them here; a withdrawn
/// job is named so the captain removes it in the plan.
struct RequoteRow: View {
    let store: GameStore
    let held: StoppedPlan
    let requote: StoppedPlan.Requote
    /// The row and route exactly as shown when the captain asked: the
    /// dialog's terms and the save both use it, never a newer read.
    @State private var pending: Pending?
    @State private var error: String?

    struct Pending: Equatable {
        let held: StoppedPlan
        let requote: StoppedPlan.Requote
        let new: FreightOffer
        /// A fresh question each time the captain asks.
        let serial = UUID()

        static func == (a: Pending, b: Pending) -> Bool { a.serial == b.serial }
    }

    private var catalog: GameCatalog { store.catalog }
    /// Unique per job, so two jobs on one stop never share an identifier.
    private var id: String { "orders.requote.\(requote.stop + 1).\(requote.old.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let new = requote.new {
                Text("Stop \(requote.stop + 1) · \(new.lane.name) re-posted").font(.caption.bold())
                ForEach(Self.terms(requote.old, new, catalog), id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                }
                Button("Use the new terms for \(new.lane.name)") {
                    error = nil
                    pending = Pending(held: held, requote: requote, new: new)
                }
                .buttonStyle(StationKeyStyle()).accessibilityIdentifier(id)
                .consoleHelp("Compare the re-posted terms before putting them on the plan. Nothing is signed.")
            } else {
                Text("Stop \(requote.stop + 1) · \(requote.old.lane.name) is no longer posted. Remove it from the stop in the plan.")
                    .font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).font(.caption).foregroundStyle(PortPalette.warning) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id + ".row")
        // The plate shows and takes exactly the terms the row showed; the
        // store refuses them if the held route or the plan moved since.
        .gameDialog(item: $pending) { shown in
            OrderDecisions.requote(shown, id: id, catalog: catalog) {
                let result = store.takeRequote(shown.requote, in: shown.held)
                if case .rejected(let refusal) = result { error = refusal.message } else { error = nil }
            }
        }
    }

    /// The terms that actually differ, old → new.
    static func terms(_ old: FreightOffer, _ new: FreightOffer, _ catalog: GameCatalog) -> [String] {
        VoyageDraft.termChanges(old, new)
    }
}
