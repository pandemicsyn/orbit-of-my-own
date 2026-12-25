import GameCore
import SwiftUI

// Orders' decisions as in-game plates, and what an order did with money.
// Each plate is built from a request frozen when the captain asked, never
// from a newer read, and its key acts only on that request: a run or held
// route that changed since is refused, not cancelled or set aside. While
// the request no longer stands, its plate stays up but says so and offers
// only the way back, so a key never sits over a question that has lapsed.

// MARK: Cancelling

/// What cancelling leaves behind, in parts: the flight that still lands,
/// signed freight still owed, and what ends. `message` joins them in the
/// order the desk has always said them.
struct CancelOutcome: Equatable {
    /// A flight underway still lands and settles what is owed there.
    var lands: String?
    /// Signed freight for a later port, one line per buyer's port.
    var owed: [String]
    /// What stops now.
    var ends: String
    var inFlight: Bool

    init(_ state: GameState, _ catalog: GameCatalog) {
        guard let flight = state.activeJourney else {
            inFlight = false
            lands = nil
            ends = "The ship stays here. No more purchases or flights will be made."
            let ship = state.orders.active?.ship ?? state.player.activeShip
            let held = state.consignments.filter { $0.ship == ship }
            owed = Dictionary(grouping: held, by: \.destination).sorted { $0.key.rawValue < $1.key.rawValue }.map { destination, lots in
                "Still owed at \(catalog.portName(destination)) and staying aboard: \(OwedText.lots(lots, catalog: catalog)). Cancelled orders won’t deliver it: plan that leg yourself."
            }
            return
        }
        inFlight = true
        let port = catalog.portName(flight.destination)
        let held = state.consignments.filter { $0.ship == flight.ship }
        let landing = held.filter { $0.destination == flight.destination }
        lands = flight.manifest.contract != nil || !landing.isEmpty
            ? "This flight still lands at \(port) and delivers the work signed for \(port)."
            : "This flight still lands at \(port)."
        let later = Dictionary(grouping: held.filter { $0.destination != flight.destination }, by: \.destination)
        owed = later.sorted { $0.key.rawValue < $1.key.rawValue }.map { destination, lots in
            "Still owed at \(catalog.portName(destination)) and riding on to \(port): \(OwedText.lots(lots, catalog: catalog)). Cancelled orders won’t deliver it: plan that leg yourself."
        }
        ends = "Spot sales and later departures will be cancelled."
    }

    var message: String {
        (inFlight ? [lands].compactMap { $0 } + owed + [ends] : [ends] + owed).joined(separator: " ")
    }
}

/// The running orders as the captain saw them when asking to cancel.
/// Confirming cancels only if these are still the orders running.
struct CancelOrdersRequest: Equatable {
    let run: OrderRun
    /// The approval that gave these orders authority: its log entry, or
    /// nil for orders an update found running. A run carries no id of its
    /// own, so identical orders approved again in the same paused second
    /// compare equal; their new approval entry tells them apart.
    let approval: Int?
    let shipName: String
    let reading: String
    let outcome: CancelOutcome
    /// What these orders have done so far, when counted from approval.
    let soFar: OrderTotals?
    /// A fresh question each time, even for the same run.
    let serial = UUID()

    init?(_ state: GameState, _ catalog: GameCatalog) {
        guard let run = state.orders.active else { return nil }
        self.run = run
        approval = Self.approval(state.orders)
        shipName = state.player.ownedShips[run.ship]?.displayName ?? "Ship"
        reading = Self.reading(run)
        outcome = CancelOutcome(state, catalog)
        soFar = OrderFigures.current(state.orders).flatMap { $0.fromApproval ? $0.totals : nil }
    }

    static func reading(_ run: OrderRun) -> String {
        switch run.instruction {
        case .route(let legs): "Leg \(min(run.index + 1, legs.count)) of \(legs.count)"
        // A standing run's index counts the flights already landed.
        case .standing(let line): "\(run.index) of \(OrderTotalsText.count(line.trips, "flight"))"
        case .purchase: "Limit buy"
        }
    }

    /// The running orders' approval entry, from the engine's account. Stays
    /// nil for orders an update found running, even once it starts
    /// counting them; any new approval has one. Price alerts and clock
    /// ticks never change it.
    static func approval(_ orders: CaptainOrders) -> Int? {
        guard orders.active != nil, let run = orders.lastRun, run.closed == nil else { return nil }
        return run.opened
    }

    /// The same orders under the same approval, still running, with
    /// nothing about them changed.
    func isCurrent(in state: GameState) -> Bool {
        state.orders.active == run && Self.approval(state.orders) == approval
    }
}

// MARK: Setting a held route aside

/// The held route as the captain reviewed it, and the stop that held it.
/// Confirming sets aside only that route: one held again since, even with
/// identical terms in the same second, is a different stop.
struct SetAsideRequest: Equatable {
    let run: OrderRun
    /// The log entry that stopped and held the route; nil only for a route
    /// an older save already held.
    let stop: Int?
    let serial = UUID()

    init(_ run: OrderRun, _ orders: CaptainOrders) {
        self.run = run
        stop = orders.revision == nil ? nil : orders.account?.closed
    }

    func isCurrent(in state: GameState) -> Bool {
        state.orders.active == nil && state.orders.revision == run
            && state.orders.account?.closed == stop
    }
}

@MainActor
enum OrderDecisions {
    /// Cancel exactly the orders the captain reviewed, or say why nothing
    /// was cancelled. Orders that moved on since (another window, a
    /// catch-up, a new approval) keep running. Nil when cancelled.
    static func cancel(_ request: CancelOrdersRequest, in store: GameStore) -> String? {
        // Bring the clock to now, check, and send with no tick between.
        store.synchronizeClock()
        guard request.isCurrent(in: store.state) else {
            return store.state.orders.active == nil
                ? "These orders already ended. Check the log."
                : "The orders changed since you asked. Review them and cancel again if you still want to."
        }
        if case .rejected(let reason) = store.send(.cancelOrders, synchronizing: false) { return reason.message }
        return nil
    }

    /// Set aside exactly the held route the captain reviewed, or say why
    /// nothing changed. Nil when set aside.
    static func setAside(_ request: SetAsideRequest, in store: GameStore) -> String? {
        store.synchronizeClock()
        guard request.isCurrent(in: store.state) else {
            return store.state.orders.revision == nil
                ? "That held route is no longer held. Check the log."
                : "The held route changed since you reviewed it. Review it again."
        }
        if case .rejected(let reason) = store.send(.setAsideHeldRoute(request.run), synchronizing: false) { return reason.message }
        return nil
    }

    static func cancel(_ request: CancelOrdersRequest, state: GameState, catalog: GameCatalog,
                       confirm: @escaping @MainActor () -> Void) -> GameDialog {
        // Ended or changed elsewhere (another window, a landing, a new
        // approval): no consequences, reading or key for orders that no
        // longer run as asked. Clock ticks alone never get here.
        guard request.isCurrent(in: state) else {
            return state.orders.active == nil
                ? .notice("These orders already ended", department: "Orders · \(request.shipName)",
                          message: "Nothing is left to cancel here: these orders are no longer running.",
                          refusal: true, acknowledge: "Back to Orders", id: "orders.cancel.stale")
                : .notice("The orders changed", department: "Orders · \(request.shipName)",
                          message: "The orders running now are not the ones you asked about, so this prompt cancels nothing. Go back to Orders to review them and ask again if you still want to cancel.",
                          refusal: true, acknowledge: "Back to Orders", id: "orders.cancel.stale")
        }
        return GameDialog("Cancel pending orders?", department: "Orders · \(request.shipName)", reading: request.reading,
                   message: request.outcome.inFlight ? request.outcome.lands : "The ship stays at the berth.",
                   width: 620, identifier: "orders.cancel.dialog",
                   actions: [
                       GameDialogAction("Cancel orders", id: "orders.cancel.confirm", role: .destructive,
                                        help: "End these orders now. Cancelling buys, sells and refunds nothing.",
                                        perform: confirm),
                   ],
                   cancel: GameDialogCancel("Keep orders", id: "orders.cancel.keep"))
            .emblem { ShipEmblem(ship: state.player.ownedShips[request.run.ship], catalog: catalog) }
            .details {
                DecisionRows(rows: [DecisionRow("Ends", request.outcome.ends, tone: .warning, id: "orders.cancel.ends")]
                             + request.outcome.owed.enumerated().map { DecisionRow("Still owed", $1, id: "orders.cancel.owed.\($0)") }
                             + (request.soFar.map { [DecisionRow("So far", OrderTotalsText.brief($0), id: "orders.cancel.soFar")] } ?? []))
            }
    }

    /// `request` is the held route exactly as reviewed and the stop that
    /// held it. Once either changed, the plate says so instead of asking;
    /// confirming still checks both again before sending.
    static func setAside(_ request: SetAsideRequest, state: GameState, catalog: GameCatalog,
                         confirm: @escaping @MainActor () -> Void) -> GameDialog {
        guard request.isCurrent(in: state) else {
            return state.orders.revision == nil
                ? .notice("That route is no longer held", department: "Orders · Held for review",
                          message: "Nothing is left to set aside here: this route is no longer held for review.",
                          refusal: true, acknowledge: "Back to Orders", id: "orders.setAside.stale")
                : .notice("The held route changed", department: "Orders · Held for review",
                          message: "The route held now is not the one you reviewed, so this prompt sets nothing aside. Go back to Orders to review it and ask again if you still want to.",
                          refusal: true, acknowledge: "Back to Orders", id: "orders.setAside.stale")
        }
        let run = request.run
        let legs: [ScheduledLeg] = if case .route(let legs) = run.instruction { legs } else { [] }
        let unflown = Array(legs.dropFirst(min(run.index, legs.count)))
        let port = unflown.first?.origin ?? state.player.currentStation
        let ship = state.player.ownedShips[run.ship]
        let owed = state.consignments.filter { $0.ship == run.ship }
        var rows: [DecisionRow] = []
        if let port {
            rows.append(DecisionRow("Held at", "\(catalog.portName(port)) · \(ship?.displayName ?? "Ship")", id: "orders.setAside.port"))
        }
        if let first = unflown.first {
            let route = ([first.origin] + unflown.map(\.destination)).map(catalog.portName).joined(separator: " → ")
            rows.append(DecisionRow("Not flown", route, id: "orders.setAside.route"))
        }
        for (destination, lots) in Dictionary(grouping: owed, by: \.destination).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            rows.append(DecisionRow("Still owed", "\(OwedText.lots(lots, catalog: catalog)) at \(catalog.portName(destination)). Plan that leg yourself.",
                                    id: "orders.setAside.owed.\(destination.rawValue)"))
        }
        return GameDialog("Set the held route aside?", department: "Orders · Held for review",
                          reading: legs.isEmpty ? nil : "\(min(run.index, legs.count)) of \(OrderTotalsText.count(legs.count, "leg")) flown",
                          message: "Nothing is flown, bought, signed or sold. The saved plan stays as it is, and signed freight aboard is still owed at its buyer.",
                          width: 600, identifier: "orders.setAside.dialog",
                          actions: [
                              GameDialogAction("Set aside", id: "orders.setAside.confirm", role: .destructive,
                                               help: "Close this held route without flying it. Approving any route later needs a fresh review.",
                                               perform: confirm),
                          ],
                          cancel: GameDialogCancel("Keep it for review", id: "orders.setAside.keep"))
            .emblem { if let port { WorldBadge(port: port, catalog: catalog, size: 64) } }
            .details { DecisionRows(rows: rows) }
    }

    /// The re-posted job as the row showed it. Taking it edits the plan
    /// revision read then; nothing is signed.
    static func requote(_ shown: RequoteRow.Pending, id: String, catalog: GameCatalog,
                        confirm: @escaping @MainActor () -> Void) -> GameDialog {
        let new = shown.new
        let rows = RequoteRow.terms(shown.requote.old, new, catalog).enumerated().map {
            DecisionRow($0 == 0 ? "Changed" : "", $1, id: "\(id).term.\($0)")
        } + [DecisionRow("Due at", "\(catalog.portName(new.destination)) by \(GameTimeText.stamp(new.dueAt))", id: "\(id).due")]
        return GameDialog("Use the new terms for \(new.lane.name)?", department: "Held route · Stop \(shown.requote.stop + 1)",
                          reading: "\(new.quantity) × \(catalog.good(new.commodity))",
                          message: "Nothing is signed now. The stop’s other jobs, passengers, purchases, limits and sale stay as they are, and you approve the route again.",
                          width: 600, identifier: "\(id).dialog",
                          actions: [
                              GameDialogAction("Use the new terms", id: "\(id).confirm",
                                               help: "Put these terms on the held stop in your plan. Nothing is signed until you approve and depart.",
                                               perform: confirm),
                          ],
                          cancel: GameDialogCancel("Keep reviewing", id: "\(id).keep"))
            .emblem { CommodityIcon(id: new.commodity, size: 64) }
            .details { DecisionRows(rows: rows) }
    }
}

/// The ship the orders belong to, in its own paint.
struct ShipEmblem: View {
    let ship: ShipState?
    let catalog: GameCatalog

    var body: some View {
        if let ship, let hull = catalog.hulls[ship.hull] {
            ShipPortrait(finish: ShipFinish(hull, ship: ship), maxWidth: 240)
                .frame(width: 112, height: 72)
                .padding(6)
                .background(PortPalette.deepSteel, in: ClippedPlate(cut: 6))
                .overlay { ClippedPlate(cut: 6).stroke(.white.opacity(0.22), lineWidth: 1) }
        }
    }
}

struct DecisionRow: Identifiable {
    enum Tone { case plain, warning }
    let label: String
    let text: String
    var tone: Tone = .plain
    let id: String

    init(_ label: String, _ text: String, tone: Tone = .plain, id: String) {
        self.label = label
        self.text = text
        self.tone = tone
        self.id = id
    }
}

/// Labelled consequence rows under a plate's message: compact, one fact
/// per row, readable in increased contrast.
struct DecisionRows: View {
    let rows: [DecisionRow]
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { row in
                // One element per row, so VoiceOver reads label and text together.
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    InstrumentLabel(row.label).frame(width: 96, alignment: .leading)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if row.tone == .warning {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11, weight: .bold))
                                .accessibilityHidden(true)
                        }
                        Text(row.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(row.tone == .warning ? PortPalette.warning
                                     : contrast == .increased ? PortPalette.ink : PortPalette.ink.opacity(0.92))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(row.id)
            }
        }
        .font(.system(size: 13))
    }
}

// MARK: What an order did

/// The figures to show for the current or last order, and whether they
/// count from its approval or only from the update that started counting.
struct OrderFigures: Equatable {
    let totals: OrderTotals
    let fromApproval: Bool

    /// The running orders' totals. Nil for orders an update found running
    /// before it counted anything, or with no orders running.
    static func current(_ orders: CaptainOrders) -> OrderFigures? {
        guard let run = orders.active, let account = orders.account, account.closed == nil,
              account.ship == run.ship else { return nil }
        return OrderFigures(totals: account.totals, fromApproval: account.fromApproval)
    }

    /// The last orders' totals: the engine's `lastRun`, counted from
    /// approval. Two cases it leaves out are read here and nothing else: a
    /// held route set aside after it stopped (the set-aside moves no money
    /// and is not counted, so the route's totals stand), and a count an
    /// update started, which callers label as partial. A later order, even
    /// one with no account, is never mixed in.
    static func last(_ orders: CaptainOrders) -> OrderFigures? {
        guard orders.active == nil else { return nil }
        if let run = orders.lastRun { return OrderFigures(totals: run.totals, fromApproval: true) }
        guard let account = orders.account, let closed = account.closed else { return nil }
        let news = orders.entries.filter { $0.kind != .price }
        // Price alerts rotated every order entry out. As in `lastRun`, the
        // closed account is still the last orders'; here, a partial count.
        guard let latest = news.first else { return OrderFigures(totals: account.totals, fromApproval: account.fromApproval) }
        // Only these orders' own held route is set aside after them, so
        // once their stop rotated out the set-aside still follows it.
        let setAside = latest.reason == .setAside && (news.dropFirst().first.map { $0.id == closed } ?? (latest.id > closed))
        let partial = !account.fromApproval && latest.id == closed
        return setAside || partial ? OrderFigures(totals: account.totals, fromApproval: account.fromApproval) : nil
    }

    /// The running standing line's own summary: never one an earlier line
    /// left, one that already ended, or one for other terms or another hull.
    static func liveSummary(_ orders: CaptainOrders) -> StandingReport? {
        guard let run = orders.active, case .standing(let line) = run.instruction,
              let report = orders.standing, report.end == nil, report.ship == run.ship, report.terms == line,
              report.started == run.issued else { return nil }
        return report
    }

    /// How long the last orders ran, counted from approval: the engine's
    /// report, except that a held route set aside later ends when it
    /// stopped, not after the captain's review. Once the log rotated, only
    /// a standing line's own summary still times it. Nil for a partial
    /// count, and when nothing kept says when the orders ran.
    static func lastSpan(_ orders: CaptainOrders) -> Int64? {
        guard let figures = last(orders), figures.fromApproval,
              let account = orders.account, let closed = account.closed else { return nil }
        let standing = orders.standing.flatMap { $0.end?.id == closed ? $0 : nil }
        if orders.lastRun != nil { return orders.lastReport?.duration ?? standing?.endReport?.duration }
        guard let start = orders.entries.first(where: { $0.id == account.opened })?.date ?? standing?.started,
              let end = orders.entries.first(where: { $0.id == closed })?.date ?? standing?.end?.date else { return nil }
        return end.elapsedSeconds - start.elapsedSeconds
    }

    /// Standing orders show the engine's totals only when they count from
    /// approval. A line an update found running keeps its own summary,
    /// which is whole; totals counted since the update never stand in.
    static func standingUsesTotals(_ figures: OrderFigures?) -> Bool { figures?.fromApproval == true }
}

/// What the last order's figures are, by source, so a partial count is
/// never presented as the whole run.
enum LastOrderFigures: Equatable {
    /// The engine's totals from approval.
    case totals(OrderFigures)
    /// Older orders: the log's report, which for a standing line is its
    /// whole summary, net already after service.
    case report(OrderReport, standing: StandingReport?)
    /// Only what was counted since the update, labelled so.
    case partial(OrderFigures)
    case none

    static func resolve(_ orders: CaptainOrders) -> LastOrderFigures {
        let figures = OrderFigures.last(orders)
        if let figures, figures.fromApproval { return .totals(figures) }
        if let report = orders.lastReport {
            let standing = orders.standing.flatMap { $0.end?.id == report.last.id ? $0 : nil }
            return .report(report, standing: standing)
        }
        // The log rotated past a line an update found running. Its own
        // summary is whole and keeps its end, so it still stands in when
        // that end closed these orders; a route's report is not kept.
        if figures != nil, let closed = orders.account?.closed, let standing = orders.standing,
           standing.end?.id == closed, let report = standing.endReport {
            return .report(report, standing: standing)
        }
        return figures.map(LastOrderFigures.partial) ?? .none
    }
    /// The engine's totals panel follows, which explains net against cash.
    var breaksDown: Bool {
        switch self {
        case .totals, .partial: true
        case .report, .none: false
        }
    }
}

extension OrderTotals {
    /// Anything flew, settled or moved money: a wait alone does not.
    var moved: Bool {
        departures > 0 || landings > 0 || settled > 0 || spent != 0 || service != 0 || freight != 0 || fares != 0
            || spot != 0 || cashChange != 0 || realizedNet != 0
    }
}

enum OrderTotalsText {
    /// "1 flight", "36 flights".
    static func count(_ value: Int, _ noun: String) -> String { "\(value) \(noun)\(value == 1 ? "" : "s")" }

    /// One line for a plate: the wallet change and, once a leg settled,
    /// the net after service.
    static func brief(_ totals: OrderTotals) -> String {
        var parts = ["Cash \(totals.cashChange.netText)"]
        if totals.settled > 0 { parts.append("net \(totals.net.netText)" + (totals.service != 0 ? " after service" : "")) }
        if totals.departures > 0 { parts.append(totals.departures == 1 ? "1 departure" : "\(totals.departures) departures") }
        return parts.joined(separator: " · ")
    }

    /// One entry's cash by kind. Its parts add up to the entry's credits.
    static func money(_ money: OrderMoney) -> String? {
        var parts: [String] = []
        if money.freight != 0 { parts.append("Freight \(money.freight.netText)") }
        if money.fares != 0 { parts.append("Fares \(money.fares.netText)") }
        if money.spot != 0 { parts.append("Spot \(money.spot.netText)") }
        if money.spent != 0 { parts.append("Spent \((-money.spent).netText)") }
        if money.service != 0 { parts.append("Service \((-money.service).netText)") }
        return parts.count > 1 ? parts.joined(separator: " · ") : nil
    }

    /// Why cash and net differ, in words that hold for every order.
    static func note(_ totals: OrderTotals) -> String {
        guard totals.departures > 0 || totals.settled > 0 else {
            return "Cargo bought stays aboard at its cost until you sell it. Cash counts the purchase."
        }
        var note = "Net counts only cargo sold or delivered, at its cost, with fuel burned, fees and service. Cash counts every payment and purchase, so cargo or fuel still aboard lowers cash, not net."
        let open = max(0, totals.departures - totals.settled)
        if open > 0 {
            note += open == 1 ? " One departure isn’t settled yet: it is in cash only."
                : " \(open) departures aren’t settled yet: they are in cash only."
        }
        return note
    }
}

/// An order's money from the engine's running totals, which outlive the
/// 48-entry log: payments, spot sales, spending, service, the wallet
/// change and the net of settled legs. Service is one line, deducted once.
struct OrderTotalsPanel: View {
    let figures: OrderFigures
    /// "So far" while the orders run.
    var running = false
    /// The same period's cash change and net are already on screen, with
    /// these ids: only the breakdown is listed here.
    var wholeShown = false

    var body: some View {
        let totals = figures.totals
        VStack(alignment: .leading, spacing: 7) {
            InstrumentLabel(figures.fromApproval ? (running ? "So far · since approval" : "Since approval")
                            : "Counted since the update · earlier legs not included",
                            tone: figures.fromApproval ? PortPalette.instrumentBlue : PortPalette.brass)
            // Freight pay and fares apart, even when one landing paid both.
            if totals.freight != 0 { AccountLine("Freight pay", totals.freight.credits).accessibilityIdentifier("orders.totals.freight") }
            if totals.fares != 0 { AccountLine("Passenger fares", totals.fares.credits).accessibilityIdentifier("orders.totals.fares") }
            if totals.spot != 0 { AccountLine("Spot sales", totals.spot.credits) }
            AccountLine("Loads, fuel and fees", (-totals.spent).netText, color: totals.spent > 0 ? PortPalette.secondaryInk : PortPalette.ink)
            if totals.service != 0 { AccountLine("Service", (-totals.service).netText, color: PortPalette.secondaryInk) }
            if !wholeShown {
                AccountLine("Cash change", totals.cashChange.netText, color: totals.cashChange.netColor)
                    .accessibilityIdentifier("orders.totals.cash")
                if totals.settled > 0 {
                    AccountLine(totals.service != 0 ? "Earned net · after service" : "Earned net", totals.net.netText, color: totals.net.netColor)
                        .accessibilityIdentifier("orders.totals.net")
                }
            }
            Text(OrderTotalsText.note(totals)).orderHint()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("orders.totals")
    }
}

enum OrderHeadline {
    /// The last order's outcome by its typed reason, so reaching a savings
    /// target never reads as a missing return load.
    static func title(_ entry: OrderEntry) -> String {
        switch (entry.kind, entry.reason) {
        case (.stopped, _): "Orders stopped"
        case (_, .cashTarget?): "Savings target reached"
        case (_, .flightsComplete?): "Standing orders complete"
        case (_, .setAside?): "Held route set aside"
        case (_, .cancelled?), (.cancelled, _): "Orders cancelled"
        case (.filled, _): "Limit buy filled"
        case (.arrived, _): "Route complete"
        default: "Last order"
        }
    }
}
