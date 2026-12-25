import GameCore
import SwiftUI

// What one standing line flew, earned and missed, read for the Orders desk
// from that line's own summary. Nothing here prices, approves or moves
// money: every figure is the engine's, and a summary is only read while it
// is provably the line running now or the last orders' news.

extension StandingOrders {
    /// The route as approved: a circuit's ports in flying order and back
    /// home, a two-port line both ways, or open routing.
    func route(in catalog: GameCatalog) -> String {
        if let circuitStops {
            return ([home] + circuitStops + [home]).map(catalog.portName).joined(separator: " → ")
        }
        if let otherPort { return catalog.portName(home) + " ⇄ " + catalog.portName(otherPort) }
        return "Any profitable destination"
    }

    /// The same route for VoiceOver, without arrows.
    func spokenRoute(in catalog: GameCatalog) -> String {
        if let circuitStops {
            let ports = ([home] + circuitStops).map(catalog.portName)
            return "Circuit " + ports.joined(separator: ", ") + ", then back to " + catalog.portName(home)
        }
        if let otherPort { return "Between \(catalog.portName(home)) and \(catalog.portName(otherPort))" }
        return "Open routing, any profitable destination"
    }
}

/// One standing line as the desk reports it: running now, or the last
/// orders that ended. Built only by `running` and `ended`, which prove the
/// summary is that line's and never an earlier or later one's.
struct StandingDebrief: Equatable {
    enum Phase: Equatable {
        /// Underway on flight `flight`, from `origin` to `destination`.
        case flying(flight: Int, origin: StationID, destination: StationID, arrives: GameTime)
        /// Docked at `port`, looking again at `next`, giving up at `givesUp`.
        case seeking(port: StationID?, since: GameTime, next: GameTime, givesUp: GameTime)
        /// Docked and about to look for its next load.
        case ready(port: StationID?)
        /// Ended by this entry: the summary's own copy, which outlives the log.
        case ended(OrderEntry)
    }

    let report: StandingReport
    let phase: Phase
    /// The breakdown by kind, only when counted from this same line's
    /// approval. The summary's net and cash are whole either way.
    let totals: OrderTotals?

    var line: StandingOrders { report.terms }
    var activity: StandingActivity? { report.activity }
    var isRunning: Bool { if case .ended = phase { false } else { true } }

    /// The running line's own summary, never one an earlier line left or
    /// one for other terms, another hull or another approval.
    static func running(_ state: GameState) -> StandingDebrief? {
        let orders = state.orders
        guard let run = orders.active, let report = OrderFigures.liveSummary(orders) else { return nil }
        let totals = OrderFigures.current(orders).flatMap { $0.fromApproval ? $0.totals : nil }
        let phase: Phase
        let docked = state.activeJourney == nil ? state.player.currentStation : nil
        if let journey = run.journey, let flight = state.activeJourney, flight.id == journey {
            phase = .flying(flight: run.index + 1, origin: flight.origin, destination: flight.destination, arrives: flight.arrivesAt)
        } else if let since = run.waitingSince, let next = run.retryDeparture {
            let authority = run.issued.addingDays(TradeInstruction.maximumRouteDays)
            phase = .seeking(port: docked, since: since, next: next, givesUp: min(authority, since.addingDays(report.terms.waitDays)))
        } else {
            phase = .ready(port: docked)
        }
        return StandingDebrief(report: report, phase: phase, totals: totals)
    }

    /// The last orders, when they were a standing line: its end is the
    /// latest order news, or, once price alerts rotated every order entry
    /// out, the entry that closed the kept account. Any later order, even
    /// one with no record left in the log, rules the summary out.
    static func ended(_ orders: CaptainOrders) -> StandingDebrief? {
        guard orders.active == nil, let report = orders.standing, let end = report.end else { return nil }
        if let news = orders.entries.first(where: { $0.kind != .price }) {
            guard news.id == end.id else { return nil }
        } else {
            guard let account = orders.account, account.closed == end.id, account.ship == report.ship else { return nil }
        }
        let totals: OrderTotals? = if let account = orders.account, account.fromApproval, account.closed == end.id,
                                      account.ship == report.ship { account.totals } else { nil }
        return StandingDebrief(report: report, phase: .ended(end), totals: totals)
    }

    // MARK: Work flown

    /// Landings by what they carried, and how many the record cannot split.
    struct Tally: Equatable {
        let counts: [StandingActivity.Load: Int]
        /// Landed before this build kept kinds: counted in the total only.
        let unknown: Int
        let total: Int

        subscript(load: StandingActivity.Load) -> Int { counts[load] ?? 0 }
    }

    var tally: Tally {
        guard let record = activity else {
            return Tally(counts: [:], unknown: report.arrived, total: report.arrived)
        }
        var counts: [StandingActivity.Load: Int] = [:]
        for load in StandingActivity.Load.allCases { counts[load] = record.landings[load] }
        return Tally(counts: counts, unknown: record.earlierLandings, total: report.arrived)
    }

    /// The line waited before this build kept misses, and has not missed
    /// since: the last miss is unknown rather than none.
    var missUnknown: Bool {
        guard let record = activity else { return report.waits > 0 }
        return !record.lastMissKnown
    }

    /// Why the last miss is unknown, when it is.
    enum MissGap: Equatable {
        /// Waits before this record kept misses.
        case older(waits: Int)
        /// A newer build saved a miss this one cannot read.
        case unreadable
    }

    var missGap: MissGap? {
        guard missUnknown else { return nil }
        guard let record = activity else { return .older(waits: report.waits) }
        return record.earlierWaits > 0 ? .older(waits: record.earlierWaits) : .unreadable
    }

    /// The miss still in progress, when the line waits now for that wait.
    var waitingMiss: StandingActivity.Miss? {
        guard case .seeking(_, let since, _, _) = phase, let miss = activity?.lastMiss,
              miss.outcome == .waiting, miss.since == since else { return nil }
        return miss
    }

    /// A miss already decided: the line left or ended after it.
    var pastMiss: StandingActivity.Miss? {
        guard let miss = activity?.lastMiss, miss.outcome != .waiting else { return nil }
        return miss
    }

    /// The miss that ended the line names its cause with figures, so the
    /// log's words need not repeat it.
    func namesStop(_ catalog: GameCatalog) -> Bool {
        guard let miss = pastMiss, miss.outcome == .ended else { return false }
        return StandingMissBrief(miss, line: line, end: nil, catalog: catalog).specific
    }

    /// Where an ended line finished: the miss it ended on, or its last landing.
    var endPort: StationID? {
        guard case .ended = phase else { return nil }
        if let miss = activity?.lastMiss, miss.outcome == .ended { return miss.port }
        return activity?.lastLanding?.port
    }

    /// The engine's totals stand for the same period as the line's summary,
    /// so its net and cash are the summary's and need showing only once.
    func sharesPeriod(_ figures: OrderFigures?) -> Bool {
        guard let figures, figures.fromApproval, let totals, figures.totals == totals else { return false }
        return totals.cashChange == report.cashChange && totals.net == report.net
    }

    /// Nothing flew, settled or moved money: no money panel belongs here.
    var idle: Bool {
        report.arrived == 0 && report.net == 0 && report.cashChange == 0 && report.serviceCost == 0
            && !(totals?.moved ?? false)
    }

    /// The port a fixed route flies to next from `port`. Nil for open routing.
    func nextPort(from port: StationID?) -> StationID? {
        port.flatMap { line.nextPort(from: $0) }
    }
}

// MARK: Words

extension StandingActivity.Load {
    var title: String {
        switch self {
        case .freight: "Freight"
        case .passengers: "Passengers"
        case .freightAndPassengers: "Freight and passengers"
        case .market: "Market cargo"
        case .empty: "Empty"
        }
    }

    /// The chip's label, beside the load's symbols.
    var short: String {
        switch self {
        case .freight: "Freight"
        case .passengers: "Passengers"
        case .freightAndPassengers: "Freight + pax"
        case .market: "Market"
        case .empty: "Empty"
        }
    }

    /// One symbol per thing aboard: both kinds show both.
    var symbols: [String] {
        switch self {
        case .freight: ["shippingbox.fill"]
        case .passengers: ["person.2.fill"]
        case .freightAndPassengers: ["shippingbox.fill", "person.fill"]
        case .market: ["cart.fill"]
        case .empty: ["circle.dashed"]
        }
    }

    var help: String {
        switch self {
        case .freight: "Landings carrying signed freight and no passengers."
        case .passengers: "Landings carrying paying passengers and no signed freight."
        case .freightAndPassengers: "Signed freight and passengers on the same landing, counted once."
        case .market: "Landings carrying only market cargo bought for resale."
        case .empty: "Landings with nothing aboard."
        }
    }
}

/// A miss in the captain's terms: where and when, what fell short with the
/// engine's own figures, what the line did about it, and what to change.
struct StandingMissBrief: Equatable {
    struct Figure: Equatable {
        let label: String
        let value: String
        var warning = false
    }

    let port: StationID
    let flight: Int
    let when: String
    let cause: String
    let figures: [Figure]
    let outcome: String
    let response: String
    /// The cause names what fell short. False for a refusal only the log's
    /// own words explain, which the desk then keeps on show.
    let specific: Bool

    init(_ miss: StandingActivity.Miss, line: StandingOrders, end: OrderEntry?, catalog: GameCatalog) {
        port = miss.port
        flight = miss.flight
        when = GameTimeText.stamp(miss.since)
        let checks = miss.looksComplete ? OrderTotalsText.count(miss.looks, "check") : "\(miss.looks)+ checks"
        var figures: [Figure] = []
        var specific = true
        switch miss.reason {
        case .noDeparture(.belowFloor(let best, let floor)):
            cause = best > 0 ? "No departure cleared your profit floor." : "No departure from here would turn a profit."
            figures = [Figure(label: "Best net found", value: best.netText, warning: best < floor),
                       Figure(label: "Your floor", value: floor.credits)]
            response = best > 0
                ? "To take loads like the best one, lower the minimum net to \(best.credits) or less. Otherwise give the line longer to wait for prices."
                : "Waiting longer, allowing more kinds of work or a different route may find paying work."
        case .noDeparture(.noEligibleLoad(let destination, let budget, let reserve)):
            cause = destination.map { "Nothing the line may carry to \(catalog.portName($0)) fit its limits." }
                ?? "Nothing the line may carry fit its limits."
            figures = [Figure(label: "Budget for the load", value: budget.credits, warning: budget < line.maximumSpend),
                       Figure(label: "Spending cap", value: line.maximumSpend.credits),
                       Figure(label: "Fuel kept on arrival", value: "\(reserve) fuel")]
            if budget < line.maximumSpend {
                // The engine's budget is the cap less service due, or the
                // cash above the reserve, whichever is smaller.
                response = line.service
                    ? "Service due or cash above your \(line.cashReserve.credits) reserve held the budget below the cap. Service the hull by hand, add cash or lower the reserve."
                    : "Cash above your \(line.cashReserve.credits) reserve set this budget, below the cap. Add cash or lower the reserve to fund larger loads."
            } else {
                response = line.work == .mixed
                    ? "Raise the spending cap or lower the fuel reserve to reach more work."
                    : "Raise the spending cap, lower the fuel reserve or allow more kinds of work."
            }
        case .departureRefused(let reason):
            (cause, response, specific) = Self.refusal(reason, service: line.service)
        case .saleRefused:
            // The engine's own words name why; the log keeps them.
            cause = "At landing, the approved sale did not go through. The cargo stayed aboard."
            response = "Sell or keep that cargo yourself. Standing orders start only from a clear hold."
            specific = false
        case .settledBelowFloor(let net, let floor):
            cause = "The landing settled below your profit floor."
            figures = [Figure(label: "Settled net · after service", value: net.netText, warning: true),
                       Figure(label: "Your floor", value: floor.credits)]
            response = "Check what is left in the hold and whether the floor still fits this route before starting again."
        case .holdNotCleared:
            cause = "Cargo stayed in the hold after landing."
            response = "Sell or keep that cargo yourself. Standing orders start only from a clear hold."
        default:
            cause = "The line could not continue from here."
            response = "Review the line’s limits in Standing before starting again."
            specific = false
        }
        self.figures = figures
        self.specific = specific
        switch miss.outcome {
        case .waiting:
            outcome = "Still looking · \(checks) so far."
        case .departed(let date):
            let waited = date.elapsedSeconds - miss.since.elapsedSeconds
            outcome = waited >= 3_600
                ? "Found a qualifying load and left \(GameTimeText.stamp(date)), after \(GameTimeText.interval(waited)) and \(checks)."
                : "Found a qualifying load and left \(GameTimeText.stamp(date))."
        case .ended:
            if end?.kind == .cancelled {
                outcome = "You cancelled the line while it waited here."
            } else if miss.atLanding {
                outcome = "The line stopped at this landing."
            } else if miss.checked > miss.since {
                outcome = "Waited \(GameTimeText.interval(miss.checked.elapsedSeconds - miss.since.elapsedSeconds)) with \(checks), then stopped."
            } else {
                outcome = line.waitDays == 0 ? "The line stopped here: it was not allowed to wait." : "The line stopped here."
            }
        }
    }

    /// A departure refused before anything was spent, by the engine's
    /// reason. `specific` is false where only the log's words explain it.
    static func refusal(_ reason: CommandRejectionReason, service: Bool) -> (cause: String, response: String, specific: Bool) {
        switch reason {
        case .insufficientCredits:
            service
                ? ("Not enough cash above your reserve, or service due would pass the spending cap.",
                   "Add cash, lower the cash reserve or service the hull by hand.", true)
                : ("Not enough cash above your reserve to pay for the departure.", "Add cash or lower the cash reserve.", true)
        case .insufficientFuel, .tankFull:
            ("The tank could not keep your fuel reserve for this flight.", "Refuel by hand or lower the fuel reserve.", true)
        case .cargoFull, .insufficientCargo, .warehouseFull:
            ("Cargo already in the hold blocked the departure.", "Sell or keep that cargo yourself, then start again.", true)
        case .deadlineMissed:
            ("The next arrival would fall outside the line’s authorization.", "Approve a fresh line to keep trading.", true)
        case .staleQuote, .offerUnavailable, .insufficientStock, .ticketUnavailable:
            ("The quote changed at departure, so nothing left.", "Check the board, then approve again with the limits that fit.", true)
        case .serviceUnavailable:
            ("Service was unavailable before departure.", "Repair by hand, or turn standing service off.", true)
        default:
            ("The departure was refused before anything was spent.", "Review the line’s limits in Standing before starting again.", false)
        }
    }
}

/// How an ended line finished, in a short line under the debrief.
enum StandingEnding {
    static func title(_ end: OrderEntry, port: StationID?, catalog: GameCatalog) -> String {
        switch (end.kind, end.reason) {
        case (_, .flightsComplete(let count)?): "All \(OrderTotalsText.count(count, "flight")) flown"
        case (_, .cancelled?), (.cancelled, _): "Cancelled by you"
        case (_, .cashTarget?): "Savings target reached"
        case (.stopped, _): port.map { "Stopped at \(catalog.portName($0))" } ?? "Stopped"
        default: "Line ended"
        }
    }

    static func detail(_ end: OrderEntry) -> String? {
        switch end.reason {
        case .cashTarget(let cash, let goal)?:
            "Cash reached \(cash.credits) against your \(goal.credits) target. Nothing was bought for you."
        case .cancelled(let inFlight)?:
            inFlight ? "The flight already underway finishes on its own terms, outside the line." : "Ended at the berth. Nothing more was bought or flown."
        default:
            nil
        }
    }

    static func symbol(_ end: OrderEntry) -> String {
        switch (end.kind, end.reason) {
        case (.stopped, _): "exclamationmark.triangle.fill"
        case (_, .cancelled?), (.cancelled, _): "xmark.circle"
        case (_, .cashTarget?): "banknote.fill"
        default: "flag.checkered"
        }
    }

    static func cancelled(_ end: OrderEntry) -> Bool {
        if end.kind == .cancelled { return true }
        if case .cancelled? = end.reason { return true }
        return false
    }

    static func tone(_ end: OrderEntry) -> Color {
        switch (end.kind, end.reason) {
        case (.stopped, _): PortPalette.warning
        case (_, .cancelled?), (.cancelled, _): PortPalette.brass
        default: PortPalette.good
        }
    }
}
