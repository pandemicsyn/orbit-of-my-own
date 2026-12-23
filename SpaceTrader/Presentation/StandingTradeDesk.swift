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

extension StandingOrders {
    func route(in catalog: GameCatalog) -> String {
        if let otherPort { return catalog.portName(home) + " ⇄ " + catalog.portName(otherPort) }
        return "Any profitable destination"
    }
}

struct StandingStatus: View {
    let summary: StandingReport
    /// The same run's totals by kind, when it was approved on this build.
    var totals: OrderTotals?
    let catalog: GameCatalog

    var body: some View {
        let line = summary.terms
        VStack(alignment: .leading, spacing: 11) {
            Label(line.route(in: catalog), systemImage: "repeat").font(.headline)
            Text(line.work.title + " · " + line.priority.label).orderHint()
            ProgressView(value: Double(summary.arrived), total: Double(line.trips)).tint(PortPalette.good)
                .accessibilityLabel("Standing trips complete")
            AccountLine("Flights landed", "\(summary.arrived) / \(line.trips)")
            AccountLine("Net after service", summary.net.netText, color: summary.net.netColor)
            if let totals {
                AccountLine("Received", totals.received.credits)
                AccountLine("Loads and fuel", totals.spent.credits)
            }
            AccountLine("Service paid", summary.serviceCost.credits)
            AccountLine("Cash change", summary.cashChange.netText, color: summary.cashChange.netColor)
            AccountLine("Base pace", line.pace.detail)
            if let cash = line.stopAtCash { AccountLine("Pause at", cash.credits) }
            AccountLine("Stop after", "\(line.waitDays) days without work")
        }
    }
}

struct StandingTradeDesk: View {
    let store: GameStore
    let port: StationID
    let narrow: Bool
    let approve: (TradeInstruction) -> Void
    @State private var line: StandingOrders
    @State private var result: Preview?

    private struct Preview: Sendable {
        let terms: StandingOrders
        var quote: StandingQuote?
        var next: StandingNext?
        var issue: String?
        var canWait = false
    }

    init(store: GameStore, port: StationID, narrow: Bool, approve: @escaping (TradeInstruction) -> Void) {
        self.store = store
        self.port = port
        self.narrow = narrow
        self.approve = approve
        let state = store.state
        let budget = min(999_999, max(500, state.player.credits - state.player.credits / 4))
        let work: StandingOrders.Work = state.player.boardedShip.flatMap { store.catalog.hulls[$0.hull] }
            .map { $0.passengerSeats >= 4 ? .passengers : .mixed } ?? .mixed
        var draft = StandingOrders(home: port, work: work, maximumSpend: budget,
                                   cashReserve: min(5_000, state.player.credits / 5), fuelReserve: 2, minimumNet: 50)
        if let last = state.orders.standing, last.ship == state.player.activeShip,
           last.terms.otherPort == port || last.terms.home == port || last.terms.otherPort == nil {
            let old = last.terms
            draft = StandingOrders(home: port, otherPort: old.otherPort == port ? old.home : old.otherPort,
                                   work: old.work, priority: old.priority, pace: old.pace, trips: old.trips,
                                   maximumSpend: old.maximumSpend, cashReserve: old.cashReserve, fuelReserve: old.fuelReserve,
                                   minimumNet: old.minimumNet, waitDays: old.waitDays, service: old.service)
        }
        _line = State(initialValue: draft)
    }

    private var catalog: GameCatalog { store.catalog }
    private var state: GameState { store.state }

    var body: some View {
        OrderColumns(narrow: narrow) {
            VStack(alignment: .leading, spacing: 13) {
                InstrumentLabel("Standing orders", tone: PortPalette.keyLight)
                if let ship = state.player.boardedShip {
                    HStack {
                        WorldBadge(port: port, catalog: catalog, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ship.displayName).font(.title2.bold())
                            Text("\(catalog.portName(port))  ·  \(state.player.credits.credits)").orderHint()
                        }
                    }
                }
                OrderMenu(text: line.route(in: catalog), key: "standing.route") {
                    Button("Any profitable destination") { line.otherPort = nil }
                    ForEach(catalog.orderPorts.filter { $0 != port }, id: \.self) { target in
                        Button(catalog.portName(port) + " ⇄ " + catalog.portName(target)) { line.otherPort = target }
                    }
                }
                OrderMenu(text: line.work.title, key: "standing.work") {
                    ForEach([StandingOrders.Work.mixed, .freight, .market, .passengers], id: \.self) { work in
                        Button(work.title) { line.work = work }
                    }
                }
                Text(line.work.detail).orderHint()
                Selector(choices: [.balanced, .daily, .perTrip], selection: $line.priority) { $0.label }
                Text(line.priority.explanation).orderHint()
                DockRule()
                InstrumentLabel("Clock at ×1", tone: PortPalette.instrumentBlue)
                Selector(choices: StandingOrders.Pace.allCases, selection: $line.pace) { $0.title }
                Text("\(line.pace.detail), including while away. The clock pauses at completion. An interruption returns to dock time.").orderHint()
                Toggle("Service below \(ShipWear.reserve)%", isOn: $line.service)
                    .font(.body.weight(.medium)).toggleStyle(.switch).accessibilityIdentifier("standing.service")
                    .consoleHelp("Allow the route to pay for servicing within its limits.")
                Text("Service counts toward both the spending cap and your minimum net.").orderHint()
                if let target = state.savings(in: catalog), !target.funded {
                    Toggle("Pause at \((line.stopAtCash ?? target.goal).credits)", isOn: Binding(
                        get: { line.stopAtCash != nil }, set: { line.stopAtCash = $0 ? target.goal : nil }
                    )).font(.body.weight(.medium)).toggleStyle(.switch).accessibilityIdentifier("standing.savings")
                    Text("\(target.model.displayName) plus working cash. Checked after each sale or delivery. No automatic purchase.").orderHint()
                } else if let goal = line.stopAtCash {
                    Button("Clear \(goal.credits) stop") { line.stopAtCash = nil }
                }
            }
        } right: {
            VStack(alignment: .leading, spacing: 12) {
                InstrumentLabel("Limits per departure", tone: PortPalette.keyLight)
                fields
                DockRule()
                preview
                Text("Check fresh quotes at each stop. Skip story choices and private contracts. Authority ends after \(line.trips) flights or 50 game years, whichever comes first. Cancel anytime.").orderHint()
                Button(state.isPaused ? "Queue standing orders" : "Start standing orders") { approve(.standing(line)) }
                    .buttonStyle(StationKeyStyle(primary: true, height: 49))
                    .disabled(result?.terms != line || (result?.quote == nil && result?.canWait != true))
                    .accessibilityIdentifier("standing.start")
                    .consoleHelp(result?.terms != line ? "Checking available work against your limits." :
                                    result?.quote == nil && result?.canWait != true ? "No qualifying departure. Check the forecast and adjust the limits." :
                                    "Approve recurring trade within these budget and stop conditions.")
            }
        }.task(id: line) { await forecast(line) }
    }

    @ViewBuilder private var fields: some View {
        OrderNumber(title: "Flights", detail: "Each landing counts", value: line.trips,
                    bounds: 1...StandingOrders.tripLimit, key: "standing.trips") { line.trips = $0 }
        OrderNumber(title: "Spend up to", detail: "Load, fuel and service · cr", value: line.maximumSpend,
                    bounds: 1...999_999, step: 100, key: "standing.spend") { line.maximumSpend = $0 }
        OrderNumber(title: "Keep cash", detail: "Never spend this · cr", value: line.cashReserve,
                    step: 50, key: "standing.cash") { line.cashReserve = $0 }
        OrderNumber(title: "Keep fuel", detail: "On arrival", value: line.fuelReserve,
                    bounds: 0...max(0, (state.player.boardedShip?.fuelCapacity ?? 1) - 1),
                    key: "standing.fuel") { line.fuelReserve = $0 }
        OrderNumber(title: "Minimum net", detail: "Per flight · cr", value: line.minimumNet,
                    bounds: 1...999_999, step: 25, key: "standing.profit") { line.minimumNet = $0 }
        OrderNumber(title: "Days to wait", detail: "No eligible work", value: line.waitDays,
                    bounds: 0...StandingOrders.waitLimit, step: 6, key: "standing.wait") { line.waitDays = $0 }
    }

    @ViewBuilder private var preview: some View {
        if let result, result.terms == line {
            if let first = result.quote {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        InstrumentLabel("First flight", tone: PortPalette.instrumentBlue)
                        Spacer(minLength: 4)
                        Text(first.net.netText).font(.title3.bold().monospacedDigit()).foregroundStyle(PortPalette.good)
                    }
                    HStack(spacing: 10) {
                        WorldBadge(port: first.leg.destination, catalog: catalog, size: 37)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(catalog.portName(first.leg.destination) + " · " + load(first)).font(.headline)
                            let rate = CoreLoopCommandHandler.gameDaySeconds / line.pace.secondsPerDay
                            let seconds = (first.plan.forecast.elapsedSeconds + rate - 1) / rate
                            let duration = GameTimeText.wallCountdown(seconds)
                            Text("Spend \(first.spent.credits) · About \(duration) at ×1").orderHint()
                        }
                    }
                    afterFirst(result.next, at: first.leg.destination)
                }
            } else if let issue = result.issue {
                Label(issue, systemImage: result.canWait ? "clock" : "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(PortPalette.warning)
                if result.canWait { Text("Start to wait for up to \(line.waitDays) days. No charge until departure.").orderHint() }
            }
        } else {
            HStack { ProgressView().controlSize(.small); Text("Checking the live board…").orderHint() }
                .frame(minHeight: 68)
        }
    }

    /// What the forecast expects after the first landing: a return, a
    /// pause at the cash target, the end of the orders or a missing load.
    @ViewBuilder private func afterFirst(_ next: StandingNext?, at destination: StationID) -> some View {
        let port = catalog.portName(destination)
        switch next {
        case .returning(let quote)?:
            AccountLine("Possible return · \(load(quote))", quote.net.netText, color: PortPalette.good)
        case .cashTarget(let cash, let goal)?:
            Text("Pauses at \(port) · about \(cash.credits) reaches your \(goal.credits) target.").orderHint()
        case .noReturn(let shortfall)?:
            Text("No eligible return at today’s terms. \(missing(shortfall)) \(stopping(at: port))")
                .font(.callout).foregroundStyle(PortPalette.warning)
        case .returnRefused(let issue)?:
            Text("No return from \(port). \(issue.message)")
                .font(.callout).foregroundStyle(PortPalette.warning)
        case .singleFlight?:
            Text("One flight. The orders end at \(port).").orderHint()
        case .openRouting?:
            Text("Open routing picks each next port after landing.").orderHint()
        case nil:
            EmptyView()
        }
    }

    private func missing(_ shortfall: StandingShortfall) -> String {
        switch shortfall {
        case .belowFloor(let best, let floor): "The best nets \(best.netText), below your \(floor.credits) floor."
        case .noEligibleLoad(_, let budget, let reserve): "Nothing fits \(budget.credits) with \(reserve) fuel in reserve."
        }
    }

    private func stopping(at port: String) -> String {
        line.waitDays > 0 ? "The ship waits up to \(line.waitDays) days at \(port), then stops." : "The ship stops at \(port)."
    }

    private func load(_ quote: StandingQuote) -> String {
        if let order = quote.plan.purchases.first { return "\(order.quantity) × \(catalog.good(order.commodity))" }
        return quote.plan.cabin?.seatLabel ?? "Cabin fare"
    }

    private func forecast(_ draft: StandingOrders) async {
        let planner = store.transferPlanner, sample = state, network = catalog
        // Changing several limits in sequence should not queue a route search
        // for each digit. The command handler checks the final values again.
        do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
        let calculated = await Task.detached(priority: .userInitiated) {
            do {
                let preview = try planner.standingPreview(draft, from: sample, catalog: network)
                return Preview(terms: draft, quote: preview.first, next: preview.next)
            } catch {
                let reason = error as? CommandRejection
                let wait = draft.waitDays > 0 && (reason?.reason == .staleQuote || reason?.reason == .offerUnavailable)
                return Preview(terms: draft, issue: reason?.message ?? "Unable to check the next departure.", canWait: wait)
            }
        }.value
        if !Task.isCancelled && draft == line { result = calculated }
    }
}
