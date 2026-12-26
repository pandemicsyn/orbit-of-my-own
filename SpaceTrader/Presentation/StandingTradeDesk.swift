import GameCore
import SwiftUI

extension StandingOrders.Work {
    var title: String {
        switch self {
        case .freight: "Freight contracts"
        case .market: "Open market"
        case .passengers: "Public cabins"
        case .mixed: "All public work"
        }
    }

    var detail: String {
        switch self {
        case .freight: "Sign ordinary board jobs and deliver the requested cargo. Skip private work and event choices."
        case .market: "Buy a load for resale. If the load cannot clear your profit floor on arrival, keep it and stop."
        case .passengers: "Take paying parties from the public cabin board. Leave private charters to you."
        case .mixed: "Sign freight, take public passengers or trade cargo. Stop with the cargo aboard if a bid falls below your floor."
        }
    }
}

extension StandingOrders.Pace {
    var title: String {
        switch self { case .flight: "Normal"; case .overnight: "Overnight"; case .longRun: "Long run" }
    }

    var detail: String {
        switch self {
        case .flight: "1 day per second"
        case .overnight: "1 day per minute"
        case .longRun: "1 day per 5 minutes"
        }
    }
}

/// One ship's standing line, drafted at the berth: who and where, the
/// route, the work and options it may take, its limits, and the forecast.
/// The approval bar stays in view at every size. The route editor and the
/// strategy library replace the draft while open, each from the draft as it
/// stands, and hand back only terms; nothing there approves or changes
/// running orders. Escape or Back from either returns here first.
struct StandingTradeDesk: View {
    let store: GameStore
    let port: StationID
    let narrow: Bool
    let approve: (TradeInstruction) -> Void
    @State private var line: StandingOrders
    @State private var origin: StandingDraftOrigin
    /// The terms the draft opened or was loaded with, to mark later edits.
    @State private var originTerms: StandingOrders
    /// Options a change of work switched off, named until dismissed.
    @State private var notes: [String] = []
    @State private var result: Preview?
    @State private var page: Page?
    @State private var visits = 0
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    /// A page shown in place of the draft. Every visit is a new page, made
    /// from the draft as it stands then.
    private enum Page: Equatable {
        case route(Int)
        case strategies(Int)
    }

    private struct Preview: Sendable {
        let terms: StandingOrders
        /// The store's decisions it was priced for. A command, arrival,
        /// board change or restore since makes it stale; a quiet tick does not.
        let decisions: UInt64
        /// The game hour it was priced in. A result from an earlier hour
        /// stays on screen while the recheck runs, but can't be signed.
        let hour: Int64
        var quote: StandingQuote?
        var next: StandingNext?
        /// The engine's look one stop ahead for this quote, in words; nil
        /// unless the terms weigh the next leg.
        var lookahead: LookaheadBrief?
        var issue: String?
        var canWait = false
        /// No paying load qualifies, but the line's allowance flies this
        /// empty hop first, as dispatch would choose it.
        var empty: EmptyLegQuote?
        /// No paying load and no empty hop: the engine's reason for the hop.
        var declined: RepositionDecline?
        /// The engine's own approval check, as the command will run it.
        /// Signing requires it clear, whatever the cautions say.
        var approval: String?
        /// What the engine would still refuse with every caution's cause set
        /// right, in its own words: the refusal no caution explains.
        var unexplained: String?
    }

    init(store: GameStore, port: StationID, narrow: Bool, approve: @escaping (TradeInstruction) -> Void) {
        self.store = store
        self.port = port
        self.narrow = narrow
        self.approve = approve
        let opening = StandingDraftOrigin.opening(store.state, catalog: store.catalog, port: port)
        _line = State(initialValue: opening.terms)
        _origin = State(initialValue: opening.origin)
        _originTerms = State(initialValue: opening.terms)
    }

    private var catalog: GameCatalog { store.catalog }
    private var state: GameState { store.state }
    private var hour: Int64 { state.currentTime.elapsedSeconds / 3_600 }
    private var firm: Bool { contrast == .increased }
    private var motion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.14) }

    var body: some View {
        Group {
            switch page {
            case .route(let visit)?:
                StandingRouteEditor(line: line, catalog: catalog, narrow: narrow, apply: applyRoute, cancel: back)
                    .id(visit)
                    .accessibilityAction(.escape, back)
            case .strategies(let visit)?:
                StandingStrategyLibrary(store: store, draft: line, port: port, narrow: narrow,
                                        permissions: StandingPermission.labels, load: load(_:from:), cancel: back)
                    .id(visit)
                    .accessibilityAction(.escape, back)
            case nil:
                draft
            }
        }
        // Orders' own close key takes Escape everywhere else. On a page,
        // Escape goes back to the draft; a plate asked above disables the
        // desk, so its own cancel answers first.
        .background(StandingEscapeClaim(active: page != nil && enabled, action: back))
        .gameWorkspaceClaimsEscape(page != nil)
        .task(id: ForecastKey(terms: line, decisions: store.decisions, hour: hour)) {
            await forecast(line)
        }
    }

    /// Re-forecast for new terms or new decisions, and hourly as the
    /// board's clock moves. A quiet tick inside the hour asks nothing.
    private struct ForecastKey: Equatable {
        let terms: StandingOrders
        let decisions: UInt64
        let hour: Int64
    }

    /// The forecast for these terms and today's decisions, perhaps from an
    /// earlier hour while it is rechecked. A result for older decisions is
    /// never shown.
    private var current: Preview? {
        guard let result, result.terms == line, result.decisions == store.decisions else { return nil }
        return result
    }

    /// The forecast that may be signed: these exact terms, today's
    /// decisions and this hour, passing the engine's approval check, with a
    /// departure or a wait to approve.
    private var signable: Preview? {
        guard let current, current.hour == hour, current.approval == nil,
              current.quote != nil || current.empty != nil || current.canWait else { return nil }
        return current
    }

    // MARK: Draft

    private var draft: some View {
        VStack(spacing: 0) {
            OrderColumns(narrow: narrow) {
                VStack(alignment: .leading, spacing: 13) {
                    identity
                    routePlate
                    work
                    DockRule()
                    clock
                }
            } right: {
                VStack(alignment: .leading, spacing: 12) {
                    InstrumentLabel("Limits per departure", tone: PortPalette.keyLight)
                    fields
                    DockRule()
                    forecastPanel
                    Text("Check fresh quotes at each stop. Skip story choices and private contracts. Authority ends after \(OrderTotalsText.count(line.trips, "flight")) or 50 game years, whichever comes first. Cancel anytime.").orderHint()
                }
            }
            approvalBar
        }
    }

    @ViewBuilder private var identity: some View {
        HStack(alignment: .firstTextBaseline) {
            InstrumentLabel("Standing orders", tone: PortPalette.keyLight).fixedSize()
            Spacer(minLength: 6)
            InstrumentLabel(origin.badge(edited: line != originTerms), tone: origin.tone)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .overlay { ClippedPlate(cut: 3).stroke(origin.tone.opacity(firm ? 1 : 0.6)) }
                .accessibilityIdentifier("standing.origin.badge")
        }
        if let ship = state.player.boardedShip {
            StandingShipPlate(ship: ship, port: port, credits: state.player.credits, catalog: catalog, compact: narrow)
            if let text = origin.note(ship: ship.displayName, port: port, catalog: catalog) {
                notice(text, symbol: origin.tone == PortPalette.warning ? "info.circle" : "doc.text.magnifyingglass",
                       tone: origin.tone, id: "standing.origin")
            }
        }
        if !notes.isEmpty {
            HStack(alignment: .top, spacing: 6) {
                notice(notes.joined(separator: " "), symbol: "switch.2", tone: PortPalette.keyLight, id: "standing.notes")
                Button { withAnimation(motion) { notes = [] } } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.console)
                .accessibilityLabel("Dismiss note")
                .accessibilityIdentifier("standing.notes.dismiss")
                .consoleHelp("Dismiss this note. It changes nothing.")
            }
        }
    }

    private func notice(_ text: String, symbol: String, tone: Color, id: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tone)
                .padding(.top, 1).accessibilityHidden(true)
            Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.opacity(0.1), in: ClippedPlate(cut: 5))
        .overlay { ClippedPlate(cut: 5).stroke(tone.opacity(firm ? 0.9 : 0.45)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityIdentifier(id)
    }

    private var routePlate: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                InstrumentLabel("Route", tone: PortPalette.instrumentBlue)
                Spacer(minLength: 6)
                InstrumentLabel(StrategyText.kind(line))
            }
            StandingDraftRouteStrip(terms: line, catalog: catalog)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { routeKeys }
                VStack(spacing: 8) { routeKeys }
            }
        }
        .padding(12)
        .background(PortPalette.deepSteel.opacity(0.7), in: ClippedPlate(cut: 8))
        .overlay { ClippedPlate(cut: 8).stroke(firm ? PortPalette.secondaryInk : PortPalette.seam) }
    }

    @ViewBuilder private var routeKeys: some View {
                Button { open(Page.route) } label: {
                    Label("Change route", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
                .buttonStyle(StationKeyStyle(height: 40))
                .accessibilityIdentifier("standing.route")
                .consoleHelp("Choose open routing, a two-port line or a circuit of three to six ports, in order. Nothing departs; the draft is repriced when you apply.")
                Button { open(Page.strategies) } label: {
                    Label(state.standingPresets.isEmpty ? "Strategies" : "Strategies · \(state.standingPresets.count)",
                          systemImage: "books.vertical")
                }
                .buttonStyle(StationKeyStyle(height: 40))
                .accessibilityIdentifier("standing.strategies")
                .consoleHelp("Save this draft by name, or load a saved strategy into it. Loading never approves anything.")
    }

    @ViewBuilder private var work: some View {
        WorkChoice(selection: line.work, choose: setWork)
        Text(line.work.detail).orderHint()
        Selector(choices: [.balanced, .daily, .perTrip], selection: $line.priority) { $0.label }
        Text(line.priority.explanation).orderHint()
        options
    }

    /// Every kind of work on its own key, under a heading that names the
    /// choice in full, so all four can be seen and taken in one click. A key
    /// only asks for its work: `choose` is the desk's `setWork`, which clears
    /// what the new work can't use and says so. Selection shows as a raised
    /// face with an underline, in the heading's words and as the selected
    /// trait, not by colour alone. Left and Right move focus between keys;
    /// Space chooses, as in the system control.
    private struct WorkChoice: View {
        static let choices: [StandingOrders.Work] = [.mixed, .freight, .market, .passengers]
        let selection: StandingOrders.Work
        let choose: (StandingOrders.Work) -> Void
        @FocusState private var focus: StandingOrders.Work?
        @Environment(\.consoleSound) private var console
        @Environment(\.colorSchemeContrast) private var contrast

        /// Distinct from the debrief's `standing.work.*` load chips.
        static func id(_ work: StandingOrders.Work) -> String {
            switch work {
            case .mixed: "standing.choose.mixed"
            case .freight: "standing.choose.freight"
            case .market: "standing.choose.market"
            case .passengers: "standing.choose.passengers"
            }
        }

        private static func short(_ work: StandingOrders.Work) -> String {
            switch work {
            case .mixed: "All work"
            case .freight: "Freight"
            case .market: "Market"
            case .passengers: "Cabins"
            }
        }

        private static func symbol(_ work: StandingOrders.Work) -> String {
            switch work {
            case .mixed: "square.grid.2x2.fill"
            case .freight: "shippingbox.fill"
            case .market: "cart.fill"
            case .passengers: "person.2.fill"
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    InstrumentLabel("Work", tone: PortPalette.instrumentBlue)
                    Spacer(minLength: 6)
                    InstrumentLabel(selection.title, tone: PortPalette.ink)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .accessibilityHidden(true)
                HStack(spacing: 2) {
                    ForEach(Self.choices, id: \.self) { key($0) }
                }
                .padding(2)
                .instrumentWell(cut: 4)
                .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                    guard let focused = focus, let index = Self.choices.firstIndex(of: focused) else { return .ignored }
                    let next = min(Self.choices.count - 1, max(0, index + (press.key == .leftArrow ? -1 : 1)))
                    focus = Self.choices[next]
                    return .handled
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Work")
            .accessibilityIdentifier("standing.work")
        }

        private func key(_ work: StandingOrders.Work) -> some View {
            let active = work == selection
            let firm = contrast == .increased
            let text = Self.short(work)
            return Button { pick(work) } label: {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        Image(systemName: Self.symbol(work)).font(.system(size: 12, weight: .semibold))
                        Text(text).fixedSize()
                    }
                    Text(text).lineLimit(1).minimumScaleFactor(0.7)
                }
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 40)
                .foregroundStyle(active ? PortPalette.ink : firm ? PortPalette.ink.opacity(0.86) : PortPalette.secondaryInk)
                .background {
                    if active {
                        ClippedPlate(cut: 3)
                            .fill(LinearGradient(colors: [PortPalette.selected, PortPalette.keyBase],
                                                 startPoint: .top, endPoint: .bottom))
                            .overlay { ClippedPlate(cut: 3).stroke(.white.opacity(firm ? 0.5 : 0.14)) }
                    }
                }
                .overlay(alignment: .bottom) {
                    if active {
                        Rectangle().fill(PortPalette.brass).frame(height: firm ? 3 : 2).padding(.horizontal, 6)
                            .shadow(color: firm ? .clear : PortPalette.brass.opacity(0.7), radius: 2)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .focused($focus, equals: work)
            .accessibilityLabel(work.title)
            // Voice Control answers to the words on the key as well.
            .accessibilityInputLabels([Text(work.title), Text(text)])
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier(Self.id(work))
            .consoleHelp("\(work.title). \(work.detail)")
        }

        /// Always through `choose`, even for the work already chosen, as
        /// the menu this replaces did; only a change sounds.
        private func pick(_ work: StandingOrders.Work) {
            if work != selection { console() }
            choose(work)
        }
    }

    /// The opt-in permissions this work allows, each with what limits it
    /// on this hull. One the terms already hold always shows, so it can be
    /// read and switched off. New permissions appear here from
    /// `StandingPermission`.
    @ViewBuilder private var options: some View {
        let shown = StandingPermission.allCases.filter {
            $0 != .repositions && ($0.conflict(line) == nil || $0.isOn(line))
        }
        InstrumentLabel("Options · off unless you switch them on", tone: PortPalette.instrumentBlue)
        ForEach(shown, id: \.self) { permissionSwitch($0) }
        // An amount as well as a switch; it says itself why a route or
        // flight count rules it out.
        EmptyHopAllowanceControl(line: $line)
            .onChange(of: line.repositionBudget != nil) { _, on in
                // Switched back on: its "now off" note no longer holds.
                guard on else { return }
                withAnimation(motion) { notes.removeAll { $0.hasPrefix(StandingPermission.repositions.title) } }
            }
    }

    /// A switch that can't start on where the hull rules it out. Terms that
    /// already hold it keep it, with the reason it can do nothing here.
    @ViewBuilder private func permissionSwitch(_ permission: StandingPermission) -> some View {
        let on = permission.isOn(line)
        let reach = reach(permission)
        Toggle(permission.title, isOn: Binding(get: { permission.isOn(line) }, set: { permission.set($0, in: &line) }))
            .font(.body.weight(.medium)).toggleStyle(.console)
            .disabled(!reach.possible && !on)
            .accessibilityIdentifier(permission.id)
            .consoleHelp(reach.possible || on ? permission.help : reach.note)
        Text(reach.note)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(on && !reach.possible ? PortPalette.instrumentBlue : PortPalette.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(permission.id + ".note")
    }

    /// Whether the boarded hull can use a permission, and its constraint.
    private func reach(_ permission: StandingPermission) -> (possible: Bool, note: String) {
        switch permission {
        case .combinesLoads:
            let fit = StandingCombineFit(ship: state.player.boardedShip, catalog: catalog)
            return (fit.possible, fit.note(on: permission.isOn(line)))
        case .weighsNextLeg:
            // Any hull, work and route; the last flight only has nothing to weigh.
            return (true, StandingLookaheadText.note(line))
        case .repositions:
            // Shown by its own control, never as a plain switch.
            return (EmptyHopText.unavailable(line) == nil, EmptyHopText.unavailable(line) ?? EmptyHopText.rule)
        }
    }

    @ViewBuilder private var clock: some View {
        InstrumentLabel("Clock at ×1", tone: PortPalette.instrumentBlue)
        Selector(choices: StandingOrders.Pace.allCases, selection: $line.pace) { $0.title }
        Text("\(line.pace.detail), including while away. The clock pauses at completion. An interruption returns to dock time.").orderHint()
        Toggle("Service below \(ShipWear.reserve)%", isOn: $line.service)
            .font(.body.weight(.medium)).toggleStyle(.console).accessibilityIdentifier("standing.service")
            .consoleHelp("Allow the route to pay for servicing within its limits.")
        Text("Service counts toward both the spending cap and your minimum net.").orderHint()
        savings
    }

    /// The savings stop is a snapshot of an amount: it names the target
    /// ship only while that target still asks for it.
    @ViewBuilder private var savings: some View {
        if let target = state.savings(in: catalog), !target.funded {
            Toggle("Pause at \((line.stopAtCash ?? target.goal).credits)", isOn: Binding(
                get: { line.stopAtCash != nil }, set: { line.stopAtCash = $0 ? target.goal : nil }
            )).font(.body.weight(.medium)).toggleStyle(.console).accessibilityIdentifier("standing.savings")
                .consoleHelp("Pause the line once a sale or delivery brings cash to the target. Nothing is bought for you.")
            if let stop = line.stopAtCash, stop != target.goal {
                Text("Saved with these terms. Your target now is \(target.model.displayName) at \(target.goal.credits).").orderHint()
                Button("Use \(target.goal.credits)") { line.stopAtCash = target.goal }
                    .buttonStyle(StationKeyStyle(height: 38, expand: false)).accessibilityIdentifier("standing.savings.target")
                    .consoleHelp("Pause at your current target instead of the amount saved with these terms.")
            } else {
                Text("\(target.model.displayName) plus working cash. Checked after each sale or delivery. No automatic purchase.").orderHint()
            }
        } else if let goal = line.stopAtCash {
            Text("Pause at \(goal.credits)").font(.body.weight(.medium))
            Text(state.player.credits >= goal
                 ? "You already hold \(state.player.credits.credits). Clear the stop to approve these orders."
                 : "Saved with these terms; no savings target asks for it now. Checked after each sale or delivery.")
                .orderHint()
            Button("Clear \(goal.credits) stop") { line.stopAtCash = nil }
                .buttonStyle(StationKeyStyle()).accessibilityIdentifier("standing.savings.clear")
                .consoleHelp("Your savings target is met or no longer set. Clear the pause to approve these orders.")
        }
    }

    @ViewBuilder private var fields: some View {
        OrderNumber(title: "Flights", detail: "Each landing counts", value: line.trips,
                    bounds: 1...StandingOrders.tripLimit, key: "standing.trips",
                    set: { line.trips = $0 }, settle: setTrips)
        OrderNumber(title: "Spend up to", detail: "Load, fuel and service · cr", value: line.maximumSpend,
                    bounds: 1...999_999, step: 100, key: "standing.spend") { line.maximumSpend = $0 }
        OrderNumber(title: "Keep cash", detail: "Never spend this · cr", value: line.cashReserve,
                    step: 50, key: "standing.cash") { line.cashReserve = $0 }
        OrderNumber(title: "Keep fuel", detail: "On arrival", value: line.fuelReserve,
                    bounds: 0...max(0, (state.player.boardedShip?.fuelCapacity ?? 1) - 1),
                    key: "standing.fuel") { line.fuelReserve = $0 }
        OrderNumber(title: "Minimum net", detail: "Per flight · cr", value: line.minimumNet,
                    bounds: 1...999_999, step: 25, key: "standing.profit") { line.minimumNet = $0 }
        OrderNumber(title: "Days to wait", detail: "If no load qualifies", value: line.waitDays,
                    bounds: 0...StandingOrders.waitLimit, step: 6, key: "standing.wait") { line.waitDays = $0 }
    }

    // MARK: Forecast

    /// Plain reasons these terms can't be approved here, each saying what
    /// to change. Advisory: the engine's own check decides.
    private var cautions: [String] {
        let ship = state.player.boardedShip
        return StrategyFit.cautions(line, ship: ship?.displayName,
                                    seats: ship.flatMap { catalog.hulls[$0.hull]?.passengerSeats(on: $0) } ?? 0,
                                    tank: ship?.fuelCapacity, credits: state.player.credits,
                                    running: state.orders.active != nil, context: .draft)
    }

    /// The seat caution already says public cabins only can't fly this
    /// hull, so the forecast's own refusal for it is not said again. Only
    /// when the engine's check with every cause set right can run, so any
    /// other refusal still shows as `standing.approval`.
    private var seatsCautioned: Bool {
        guard let ship = state.player.boardedShip else { return false }
        let hull = StrategyFit.Hull(name: ship.displayName, seats: catalog.hulls[ship.hull]?.passengerSeats(on: ship) ?? 0,
                                    tank: ship.fuelCapacity)
        let credits = state.player.credits
        let causes = StrategyFit.causes(line, hull: hull, credits: credits, running: state.orders.active != nil)
        return causes.contains(.seats) && StrategyFit.canResolve(causes, tank: hull.tank, credits: credits)
    }

    @ViewBuilder private var forecastPanel: some View {
        let notes = cautions
        ForEach(Array(notes.enumerated()), id: \.offset) { index, text in
            Label(text, systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(PortPalette.warning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("standing.caution.\(index)")
        }
        if let result = current {
            VStack(alignment: .leading, spacing: 9) {
                if let approval = result.unexplained {
                    Label(approval, systemImage: "hand.raised")
                        .font(.callout).foregroundStyle(PortPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("standing.approval")
                }
                if let first = result.quote {
                    firstFlight(first, next: result.next, lookahead: result.lookahead)
                } else if let empty = result.empty {
                    EmptyHopPreview(quote: empty, budget: line.repositionBudget, work: line.work, catalog: catalog)
                } else if let issue = result.issue, !seatsCautioned {
                    Label(issue, systemImage: result.canWait ? "clock" : "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(PortPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("standing.issue")
                    if result.canWait { Text("Start to wait for up to \(OrderTotalsText.count(line.waitDays, "day")). No charge until departure.").orderHint() }
                    if let declined = result.declined { EmptyHopDeclined(decline: declined) }
                }
            }
            .opacity(result.hour == hour ? 1 : 0.55)
        } else {
            Label("Checking the live board…", systemImage: "antenna.radiowaves.left.and.right")
                .orderHint()
                .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        }
    }

    private func firstFlight(_ first: StandingQuote, next: StandingNext?, lookahead: LookaheadBrief?) -> some View {
        let destination = first.leg.destination
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                WorldBadge(port: destination, catalog: catalog, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    InstrumentLabel(StandingForecastText.combined(first.plan) ? "First flight · combined" : "First flight",
                                    tone: PortPalette.instrumentBlue)
                    Text(catalog.portName(destination)).font(.headline)
                    Text(StandingForecastText.load(first.plan, catalog: catalog)).orderHint()
                }
                Spacer(minLength: 4)
                Text(first.net.netText).font(.title3.bold().monospacedDigit()).foregroundStyle(first.net.netColor)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("standing.first")
            VStack(spacing: 4) {
                ForEach(StandingForecastText.rows(first, pace: line.pace, catalog: catalog)) { row in
                    AccountLine(row.label, row.value, color: row.positive ? PortPalette.good : PortPalette.ink)
                        .accessibilityIdentifier("standing.first.\(row.id)")
                }
            }
            // A projected look ahead says what follows the landing itself,
            // the possible next load included; otherwise it adds its reason.
            if let lookahead, lookahead.chosen != nil {
                StandingLookaheadPanel(brief: lookahead, catalog: catalog)
            } else {
                if let after = StandingForecastText.after(next, line: line, destination: destination, catalog: catalog) {
                    afterFirst(after)
                }
                if let lookahead { StandingLookaheadPanel(brief: lookahead, catalog: catalog) }
            }
        }
    }

    private func afterFirst(_ after: StandingForecastText.After) -> some View {
        let tint: Color = switch after.tone {
        case .plain: PortPalette.secondaryInk
        case .good: PortPalette.good
        case .warning: PortPalette.warning
        }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(after.title).font(.system(size: 14, weight: .bold))
                    .foregroundStyle(after.tone == .warning ? PortPalette.warning : PortPalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let value = after.value {
                    Text(value).font(.system(size: 14, weight: .bold, design: .monospaced)).foregroundStyle(tint)
                }
            }
            Text(after.detail).orderHint()
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) { Rectangle().fill(tint.opacity(0.8)).frame(width: 2) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(after.id)
    }

    // MARK: Approval

    /// Price, destination, the options granted and the start key, in view
    /// at every size.
    private var approvalBar: some View {
        let ready = signable
        let granted = StandingPermission.labels(line)
        return VStack(spacing: 0) {
            Rectangle().fill(firm ? PortPalette.secondaryInk : PortPalette.seam).frame(height: 1)
            HStack(alignment: .center, spacing: narrow ? 10 : 16) {
                VStack(alignment: .leading, spacing: 4) {
                    barReading
                    if !granted.isEmpty {
                        Label("Authorizes · " + granted.joined(separator: " · "), systemImage: "checkmark.seal")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(PortPalette.instrumentBlue)
                            .lineLimit(narrow ? 3 : 2).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("standing.authorizes")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(state.isPaused ? "Queue standing orders" : "Start standing orders") {
                    // Only the exact terms forecast for today's decisions in
                    // this hour; the engine checks them again when it approves.
                    guard let ready = signable, ready.terms == line else { return }
                    approve(.standing(ready.terms))
                }
                .buttonStyle(StationKeyStyle(primary: true, height: narrow ? 44 : 49))
                .frame(width: narrow ? 168 : 236)
                .disabled(ready == nil)
                .accessibilityIdentifier("standing.start")
                .consoleHelp(startHelp)
            }
            .padding(.horizontal, narrow ? 12 : 18).padding(.vertical, narrow ? 7 : 9)
        }
        .background(LinearGradient(colors: [PortPalette.selected.opacity(0.5), PortPalette.deepSteel],
                                   startPoint: .top, endPoint: .bottom))
    }

    @ViewBuilder private var barReading: some View {
        if let result = current, result.hour == hour {
            if let blocked = cautions.first ?? result.approval {
                Label(blocked, systemImage: "hand.raised")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.warning)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("standing.bar.blocked")
            } else if let first = result.quote {
                HStack(spacing: 9) {
                    WorldBadge(port: first.leg.destination, catalog: catalog, size: narrow ? 26 : 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("First flight → \(catalog.portName(first.leg.destination))")
                            .font(.system(size: 14, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                        Text("\(StandingForecastText.load(first.plan, catalog: catalog)) · spend \(first.spent.credits)")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: 4)
                    Text(first.net.netText).font(.system(size: narrow ? 17 : 20, weight: .bold, design: .monospaced))
                        .foregroundStyle(first.net.netColor).lineLimit(1).fixedSize()
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("standing.bar.quote")
            } else if let empty = result.empty {
                HStack(spacing: 9) {
                    WorldBadge(port: empty.destination, catalog: catalog, size: narrow ? 26 : 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("First flight → \(catalog.portName(empty.destination)) · empty")
                            .font(.system(size: 14, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                        Text("No paying load · charges \(empty.charge.credits) of the allowance, never refunded")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                            .lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Text((-empty.cost).netText).font(.system(size: narrow ? 17 : 20, weight: .bold, design: .monospaced))
                        .foregroundStyle((-empty.cost).netColor).lineLimit(1).fixedSize()
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("standing.bar.empty")
            } else if result.canWait {
                Label("No load yet · waits up to \(OrderTotalsText.count(line.waitDays, "day")), no charge until departure",
                      systemImage: "clock")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.keyLight)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("standing.bar.wait")
            } else {
                Label(result.issue ?? "No qualifying departure.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.warning)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("standing.bar.blocked")
            }
        } else {
            Label(current == nil ? "Checking the live board…" : "Rechecking for the new hour…",
                  systemImage: "antenna.radiowaves.left.and.right")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.secondaryInk)
                .accessibilityIdentifier("standing.checking")
        }
    }

    private var startHelp: String {
        guard let result = current, result.hour == hour else {
            return "Checking available work against these exact terms. The key opens when the forecast is current."
        }
        if let blocked = cautions.first ?? result.approval { return blocked }
        if result.quote == nil, let empty = result.empty {
            return "Approve, and fly empty to \(catalog.portName(empty.destination)). \(empty.charge.credits) of the allowance is charged at departure and never refunded. The next load is an estimate; nothing onward is booked."
        }
        guard result.quote != nil || result.canWait else {
            return "No qualifying departure. Check the forecast and adjust the limits."
        }
        return "Approve recurring trade within these budget and stop conditions."
    }

    // MARK: Changes

    private func setWork(_ choice: StandingOrders.Work) {
        change { $0.work = choice }
    }

    /// Fewer than two flights can't carry an empty-leg allowance: once the
    /// captain settles on such a count, it is switched off, with a note,
    /// and never comes back by itself. Digits on the way to "12" don't.
    private func setTrips(_ trips: Int) {
        change { $0.trips = trips }
    }

    /// One change to the draft, then whatever it rules out switched off
    /// and named. Every other term stays as it was.
    private func change(_ edit: (inout StandingOrders) -> Void) {
        var next = line
        edit(&next)
        let cleared = StandingPermission.clearIncompatible(&next)
        line = next
        if !cleared.isEmpty {
            withAnimation(motion) { notes = cleared }
            AccessibilityNotification.Announcement(cleared.joined(separator: " ")).post()
        }
    }

    private func open(_ kind: (Int) -> Page) {
        visits += 1
        page = kind(visits)
    }

    private func back() {
        page = nil
    }

    /// Only the route comes back from the editor; every other term stays
    /// as the draft holds it.
    private func applyRoute(_ edited: StandingOrders) {
        defer { page = nil }
        // The editor was made from this draft; a route for another home
        // port is never taken.
        guard edited.home == line.home else { return }
        change {
            $0.otherPort = edited.otherPort
            $0.circuitStops = edited.circuitStops
        }
    }

    /// A strategy's whole terms become the draft, to review and reprice.
    /// Nothing is approved.
    private func load(_ terms: StandingOrders, from preset: StandingPreset) {
        // Named by the version loaded, even when another strategy has the
        // same terms.
        line = terms
        originTerms = terms
        origin = .loaded(name: preset.name)
        notes = []
        page = nil
        AccessibilityNotification.Announcement("“\(preset.name)” loaded into the draft. Nothing is approved.").post()
    }

    private func forecast(_ draft: StandingOrders) async {
        // Changing several limits in sequence should not queue a route search
        // for each digit. The command handler checks the final values again.
        do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
        // One copy of the state, read with the decisions it belongs to.
        let planner = store.transferPlanner, sample = state, network = catalog, decisions = store.decisions
        let hour = sample.currentTime.elapsedSeconds / 3_600
        let calculated = await Task.detached(priority: .userInitiated) {
            let approval = sample.player.activeShip.map {
                sample.standingApprovalIssue(draft, ship: $0, catalog: network)?.message
            } ?? "Board a ship to approve standing orders."
            // With no caution, the engine's refusal is the only reason
            // shown; with cautions, only what it refuses beyond them.
            let fit = StrategyFit(draft, port: draft.home, state: sample, catalog: network)
            let unexplained = fit.cautions.isEmpty ? approval : fit.approval
            do {
                let preview = try planner.standingPreview(draft, from: sample, catalog: network)
                return Preview(terms: draft, decisions: decisions, hour: hour, quote: preview.first, next: preview.next,
                               lookahead: LookaheadBrief(preview, line: draft, catalog: network),
                               approval: approval, unexplained: unexplained)
            } catch {
                let reason = error as? CommandRejection
                let missing = reason?.reason == .staleQuote || reason?.reason == .offerUnavailable
                var preview = Preview(terms: draft, decisions: decisions, hour: hour,
                                      issue: reason?.message ?? "Unable to check the next departure.",
                                      canWait: draft.waitDays > 0 && missing, approval: approval, unexplained: unexplained)
                // Nothing pays: an allowance may still fly empty first,
                // exactly as dispatch would choose. Only then is the board
                // searched again; a paying line never pays for this.
                if missing, draft.repositionBudget != nil {
                    switch try? planner.standingFirstFlight(draft, from: sample, catalog: network) {
                    case .empty(let quote)?: preview.empty = quote
                    case .none(_, let why)?: preview.declined = why
                    case .load?, nil: break
                    }
                }
                return preview
            }
        }.value
        // Priced from a state that is no longer current: drop it. The
        // task for the newer decisions is already on its way.
        if !Task.isCancelled && draft == line && decisions == store.decisions && hour == self.hour { result = calculated }
    }
}
