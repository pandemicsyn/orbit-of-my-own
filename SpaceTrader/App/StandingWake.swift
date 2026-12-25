import Foundation
import GameCore

/// What one standing line did while the captain was away, for the report on
/// return. Built from the orders' own records at reconciliation: the totals
/// the account counted during the absence, and the line's summary and
/// activity before and after it. Nothing here prices, decides or moves money,
/// and nothing from before the absence is claimed as part of it.
struct StandingWake: Equatable, Identifiable {
    /// The money and counts the orders recorded while away, by kind, as the
    /// account counts them: `cash = freight + fares + spot − spent − service`.
    struct Figures: Equatable {
        var departures = 0, landings = 0, settled = 0, waits = 0
        var spent = 0, service = 0, freight = 0, fares = 0, spot = 0
        var cash = 0, realizedNet = 0
        /// False when only the line's summary was available: its landings,
        /// net, service and cash, without the payments by kind.
        var itemized = true

        init() {}

        init(_ totals: OrderTotals) {
            departures = totals.departures
            landings = totals.landings
            settled = totals.settled
            waits = totals.waits
            spent = totals.spent
            service = totals.service
            freight = totals.freight
            fares = totals.fares
            spot = totals.spot
            cash = totals.cashChange
            realizedNet = totals.realizedNet
        }

        /// The change in the line's own summary, for orders whose account
        /// can't be read as theirs. Every standing landing settles, so its
        /// landings are its settled legs; its net is already after service.
        init(from old: StandingReport, to new: StandingReport) {
            func minus(_ a: Int, _ b: Int) -> Int { Int(clamping: Int128(a) - Int128(b)) }
            landings = minus(new.arrived, old.arrived)
            settled = landings
            waits = minus(new.waits, old.waits)
            service = minus(new.serviceCost, old.serviceCost)
            cash = minus(new.cashChange, old.cashChange)
            realizedNet = Int(clamping: Int128(minus(new.net, old.net)) + Int128(service))
            itemized = false
        }

        /// Earned net: settled legs less the service paid for.
        var net: Int { Int(clamping: Int128(realizedNet) - Int128(service)) }
        /// A net is known once a leg settled or service was paid.
        var hasNet: Bool { settled > 0 || service > 0 }
        /// Nothing was counted, whichever record it came from.
        var isZero: Bool {
            [departures, landings, settled, waits, spent, service, freight, fares, spot, cash, realizedNet].allSatisfy { $0 == 0 }
        }

        static func + (a: Figures, b: Figures) -> Figures {
            func plus(_ x: Int, _ y: Int) -> Int { Int(clamping: Int128(x) + Int128(y)) }
            var sum = Figures()
            sum.departures = plus(a.departures, b.departures)
            sum.landings = plus(a.landings, b.landings)
            sum.settled = plus(a.settled, b.settled)
            sum.waits = plus(a.waits, b.waits)
            sum.spent = plus(a.spent, b.spent)
            sum.service = plus(a.service, b.service)
            sum.freight = plus(a.freight, b.freight)
            sum.fares = plus(a.fares, b.fares)
            sum.spot = plus(a.spot, b.spot)
            sum.cash = plus(a.cash, b.cash)
            sum.realizedNet = plus(a.realizedNet, b.realizedNet)
            sum.itemized = a.itemized && b.itemized
            return sum
        }
    }

    /// Where the line stood when the captain came back.
    enum Stance: Equatable {
        case flying(from: StationID, to: StationID, arrives: GameTime)
        /// Looking for a load at `port` since `since`; the engine's latest
        /// cause, when the line's record holds it for this wait.
        case waiting(at: StationID, since: GameTime, next: GameTime, reason: OrderReason?)
        /// Docked and about to look for its next load.
        case ready(at: StationID)
        /// The entry that ended the line during this absence, and the port
        /// the ship is docked at, if it is.
        case ended(OrderEntry, at: StationID?)
    }

    /// A wait that changed during the absence and is no longer the line's
    /// current one: it ended in a departure, or with the line.
    struct Miss: Equatable {
        let port: StationID
        let since: GameTime
        let reason: OrderReason
        /// When the line left after it. Nil when the line ended there.
        let left: GameTime?
    }

    let id = UUID()
    let ship: ShipID
    let terms: StandingOrders
    let started: GameTime
    /// The game time the first of these absences began.
    let awayFrom: GameTime
    private(set) var seconds: Int64
    private(set) var capped: Bool
    /// Silent returns this report covers: several reconciliations can
    /// precede a game window. Each counts only its own span.
    private(set) var absences = 1
    private(set) var figures: Figures
    /// Landings while away by what they carried, one kind per landing. Nil
    /// when the line's record can't account for every one of them.
    private(set) var kinds: [StandingActivity.Load: Int]?
    /// Flights landed and approved, as of the return.
    private(set) var arrived: Int
    private(set) var stance: Stance?
    private(set) var missed: Miss?
    /// The newest order entry other than a price alert at the return. The
    /// stance describes the line only until a later one is written.
    private(set) var entry: Int?
    /// The summary and account as the return left them. A later absence
    /// continues this report only if nothing touched the line in between.
    private(set) var summary: StandingReport
    private(set) var account: OrderAccount?

    /// The report for one reconciled absence, continuing `pending` when
    /// nothing in play touched its line since. When the line did nothing
    /// new, `pending` carried on with the time away, or nil once it is past.
    static func after(_ saved: GameState, to state: GameState, totals: OrderTotals?, seconds: Int64, capped: Bool,
                      continuing pending: StandingWake?) -> StandingWake? {
        guard seconds > 0 else { return pending }
        // A pending report carries on only while nothing in play touched its
        // line since that return. A look for a load while the menu bar is
        // open only refreshes the line's record; a departure, landing, wait,
        // ending or new orders move the counts or the account. Otherwise it
        // is past, and this return's own note stands alone.
        let untouched = pending.map { report in
            saved.orders.standing.map {
                $0.ship == report.ship && $0.started == report.started && Self.sameCounts(report.summary, $0)
            } == true && report.account == saved.orders.account
        } ?? false
        let carried = untouched ? pending.map { $0.extended(seconds, capped) } : nil
        guard let run = saved.orders.active, let terms = run.standing,
              let before = saved.orders.standing, before.end == nil, before.terms == terms, before.ship == run.ship,
              let after = state.orders.standing, after.started == before.started, after.ship == before.ship,
              after.terms == before.terms else { return carried }
        // The account's change counts these orders only while it is theirs:
        // open on this run, or closed on the entry that ended it.
        let accountIsLine = state.orders.account.map { account in
            account.ship == before.ship && (account.closed == nil
                ? state.orders.active?.issued == before.started && state.orders.active?.standing == terms
                : account.closed == after.end?.id)
        } ?? false
        let figures = accountIsLine ? totals.map(Figures.init) ?? Figures() : Figures(from: before, to: after)
        guard !figures.isZero || after != before else { return carried }

        let kinds = Self.kinds(from: before, to: after)
        let latest = state.orders.entries.first { $0.kind != .price }?.id
        let stance = Self.stance(of: after, in: state)
        let missed = Self.missed(from: before, to: after)
        guard untouched, var report = pending else {
            return StandingWake(ship: after.ship, terms: terms, started: after.started, awayFrom: saved.currentTime,
                                seconds: seconds, capped: capped, figures: figures, kinds: kinds, arrived: after.arrived,
                                stance: stance, missed: missed, entry: latest, summary: after, account: state.orders.account)
        }
        report = report.extended(seconds, capped)
        report.figures = report.figures + figures
        if let earlier = report.kinds, let kinds {
            report.kinds = earlier.merging(kinds) { Int(clamping: Int128($0) + Int128($1)) }
        } else {
            report.kinds = nil
        }
        report.arrived = after.arrived
        report.stance = stance
        report.missed = missed ?? report.missed
        report.entry = latest
        report.summary = after
        report.account = state.orders.account
        return report
    }

    private static func sameCounts(_ a: StandingReport, _ b: StandingReport) -> Bool {
        a.arrived == b.arrived && a.waits == b.waits && a.net == b.net && a.cashChange == b.cashChange
            && a.serviceCost == b.serviceCost && a.end == b.end
    }

    private func extended(_ more: Int64, _ limited: Bool) -> StandingWake {
        var report = self
        report.seconds = Int64(clamping: Int128(seconds) + Int128(more))
        report.capped = capped || limited
        report.absences += 1
        return report
    }

    /// Landings by kind: the line's record after the absence less before
    /// it. A record begun during the absence counted every landing since.
    /// Nil unless the kinds add up to exactly the landings flown.
    static func kinds(from before: StandingReport, to after: StandingReport) -> [StandingActivity.Load: Int]? {
        let flown = Int128(after.arrived) - Int128(before.arrived)
        guard flown > 0 else { return flown == 0 ? [:] : nil }
        guard let record = after.activity else { return nil }
        if before.activity == nil, record.earlierLandings != before.arrived { return nil }
        var kinds: [StandingActivity.Load: Int] = [:]
        for load in StandingActivity.Load.allCases {
            let count = Int128(record.landings[load]) - Int128(before.activity?.landings[load] ?? 0)
            guard count >= 0 else { return nil }
            if count > 0 { kinds[load] = Int(count) }
        }
        return kinds.values.reduce(Int128(0)) { $0 + Int128($1) } == flown ? kinds : nil
    }

    static func stance(of summary: StandingReport, in state: GameState) -> Stance? {
        let docked = state.player.boardedShip?.id == summary.ship && !state.isTravelling ? state.player.currentStation : nil
        if let end = summary.end { return .ended(end, at: endPort(summary, end)) }
        guard let run = state.orders.active, run.standing == summary.terms else { return nil }
        switch run.phase {
        case .flying(let journey, _):
            guard let flight = state.activeJourney, flight.id == journey else { return nil }
            return .flying(from: flight.origin, to: flight.destination, arrives: flight.arrivesAt)
        case .seekingLoad(let since, let next):
            guard let docked else { return nil }
            let miss = summary.activity?.lastMiss
            let current = miss.flatMap { $0.outcome == .waiting && $0.since == since ? $0.reason : nil }
            return .waiting(at: docked, since: since, next: next, reason: current)
        case .ready:
            return docked.map { .ready(at: $0) }
        case .holdingDeparture, .holdingSale, .review:
            return nil
        }
    }

    /// Where the line ended, from its own record rather than wherever the
    /// ship is now: the wait or refused landing it ended on, or the landing
    /// it ended with. Nil when the record can't say, as for a cancellation
    /// in flight.
    private static func endPort(_ summary: StandingReport, _ end: OrderEntry) -> StationID? {
        if let miss = summary.activity?.lastMiss, miss.outcome == .ended { return miss.port }
        if let landing = summary.activity?.lastLanding, landing.date == end.date, end.kind != .cancelled { return landing.port }
        return nil
    }

    /// A wait that changed while away and is over: it ended in a departure,
    /// or the captain's cancellation ended it. A stop's own cause is the
    /// stance's; the current wait is the stance.
    static func missed(from before: StandingReport, to after: StandingReport) -> Miss? {
        guard let miss = after.activity?.lastMiss, miss != before.activity?.lastMiss, !miss.atLanding else { return nil }
        switch miss.outcome {
        case .departed(let date): return Miss(port: miss.port, since: miss.since, reason: miss.reason, left: date)
        case .ended where after.end?.kind == .cancelled: return Miss(port: miss.port, since: miss.since, reason: miss.reason, left: nil)
        case .ended, .waiting: return nil
        }
    }
}

/// The words of the report and the menu bar's standing line. Reasons come
/// from the engine's typed causes, never from the log's wording.
enum StandingWakeText {
    /// Game time away, never wall time: the clock the line flew on.
    static func elapsed(_ seconds: Int64) -> String {
        let days = seconds / CoreLoopCommandHandler.gameDaySeconds
        if days > 0 { return days == 1 ? "1 game day" : "\(days.formatted()) game days" }
        let hours = seconds / 3_600
        return hours > 0 ? (hours == 1 ? "1 game hour" : "\(hours) game hours") : "under a game hour"
    }

    static func load(_ kind: StandingActivity.Load) -> String {
        switch kind {
        case .freight: "freight"
        case .passengers: "cabin"
        case .freightAndPassengers: "freight + cabin"
        case .market: "market cargo"
        case .empty: "empty"
        }
    }

    /// "3 landings", then their loads when every one is known: a mixed load
    /// is one landing of freight and cabin together.
    static func landings(_ wake: StandingWake, detailed: Bool) -> String? {
        let count = wake.figures.landings
        guard count > 0 else {
            if wake.figures.departures > 0 {
                return wake.figures.departures == 1 ? "1 departure" : "\(wake.figures.departures) departures"
            }
            return nil
        }
        var text = count == 1 ? "1 landing" : "\(count.formatted()) landings"
        if detailed, let kinds = wake.kinds, !kinds.isEmpty {
            let parts = StandingActivity.Load.allCases.compactMap { kind in
                kinds[kind].map { kinds.count == 1 ? load(kind) : "\($0) \(load(kind))" }
            }
            text += " · " + parts.joined(separator: ", ")
        }
        return text
    }

    /// Net after service, then cash: what the line earned, and what the
    /// wallet moved by while away.
    static func money(_ figures: StandingWake.Figures) -> [(label: String, value: Int)] {
        var lines: [(String, Int)] = []
        if figures.hasNet { lines.append((figures.service > 0 ? "Net after service" : "Net", figures.net)) }
        if figures.cash != 0 || figures.departures > 0 || figures.landings > 0 { lines.append(("Cash", figures.cash)) }
        return lines
    }

    /// The same figures under the short labels a narrow plate uses: net
    /// stays net and cash stays cash, whatever the width.
    static func shortMoney(_ figures: StandingWake.Figures) -> [(label: String, value: Int)] {
        money(figures).map { (label: $0.label == "Cash" ? "Cash" : "Net", value: $0.value) }
    }

    /// Payments by kind and why cash differs from net, for help text.
    static func breakdown(_ figures: StandingWake.Figures, inFlight: Bool) -> String {
        var parts: [String] = []
        if figures.itemized {
            if figures.freight != 0 { parts.append("Freight \(figures.freight.netText)") }
            if figures.fares != 0 { parts.append("Fares \(figures.fares.netText)") }
            if figures.spot != 0 { parts.append("Sales \(figures.spot.netText)") }
            if figures.spent != 0 { parts.append("Spent \((-figures.spent).netText)") }
        }
        if figures.service != 0 { parts.append("Service \((-figures.service).netText)") }
        var note = parts.isEmpty ? "" : parts.joined(separator: " · ") + ". "
        note += "Net counts only legs settled while away, with fuel, fees and service. Cash counts every payment and purchase, so a load still aboard lowers cash, not net."
        if inFlight { note += " A flight was still out at your return: its spend is in cash, not net." }
        return note
    }

    /// The engine's cause in a few words, or nil where the entry's own
    /// headline says it.
    static func reason(_ reason: OrderReason, catalog: GameCatalog) -> String? {
        switch reason {
        case .noDeparture(.belowFloor(let best, let floor)):
            "best load nets \(best.netText), under your \(floor.credits) floor"
        case .noDeparture(.noEligibleLoad(let destination, let budget, let reserve)):
            (destination.map { "no load to \(catalog.portName($0))" } ?? "no load")
                + " fits \(budget.credits) with \(reserve) fuel in reserve"
        case .departureRefused(let why): "departure refused · " + refusal(why)
        case .saleRefused: "the landing sale fell short · cargo kept aboard"
        case .settledBelowFloor(let net, let floor): "landing netted \(net.netText), under your \(floor.credits) floor"
        case .holdNotCleared: "cargo left in the hold"
        case .cashTarget(let cash, let goal): "\(cash.credits) reached your \(goal.credits) target"
        case .flightsComplete(let flights): flights == 1 ? "its flight is flown" : "all \(flights) flights flown"
        case .cancelled(let inFlight): inFlight ? "the signed flight continues" : nil
        default: nil
        }
    }

    private static func refusal(_ reason: CommandRejectionReason) -> String {
        switch reason {
        case .insufficientCredits: "cash below the reserve"
        case .insufficientFuel: "not enough propellant"
        case .cargoFull, .capacityConflict: "no room aboard"
        case .insufficientStock: "goods ran out"
        case .offerUnavailable: "the posting closed"
        case .staleQuote: "terms changed"
        case .deadlineMissed: "outside the deadline"
        default: "check Orders"
        }
    }

    /// The headline of an ending, by its typed reason.
    static func ending(_ entry: OrderEntry) -> String {
        switch (entry.kind, entry.reason) {
        case (.stopped, _): "Stopped"
        case (_, .cashTarget?): "Savings target reached"
        case (_, .flightsComplete?): "Line complete"
        case (_, .cancelled?), (.cancelled, _): "Cancelled"
        default: "Line ended"
        }
    }

    /// The cause in a few words for a plate or the menu bar; the figures
    /// stay in `reason`, for help and VoiceOver. Nil where the headline
    /// already says it.
    static func shortReason(_ reason: OrderReason) -> String? {
        switch reason {
        case .noDeparture(.belowFloor): "best load under your floor"
        case .noDeparture(.noEligibleLoad): "nothing fits the budget"
        case .departureRefused(let why): refusal(why)
        case .saleRefused: "sale fell short · cargo aboard"
        case .settledBelowFloor: "landing under your floor"
        case .holdNotCleared: "cargo left aboard"
        case .cancelled(let inFlight): inFlight ? "flight continues" : nil
        default: nil
        }
    }

    /// Where the line stood on return, short: the port first, then what
    /// it is doing or how it ended, and the cause in a few words.
    static func shortStance(_ stance: StandingWake.Stance, catalog: GameCatalog) -> String {
        switch stance {
        case .flying(_, let to, let arrives):
            return "Bound for \(catalog.portName(to)) · ETA \(GameTimeText.stamp(arrives))"
        case .waiting(let port, let since, _, let why):
            let cause = why.flatMap(shortReason).map { " · " + $0 } ?? ""
            return "\(catalog.portName(port)) · Waiting since \(GameTimeText.day(since))\(cause)"
        case .ready(let port):
            return "\(catalog.portName(port)) · Choosing the next load"
        case .ended(let entry, let port):
            let cause = entry.reason.flatMap(shortReason).map { " · " + $0 } ?? ""
            return (port.map { catalog.portName($0) + " · " } ?? "") + ending(entry) + cause
        }
    }

    /// Where the line stood on return, in full.
    static func stance(_ stance: StandingWake.Stance, catalog: GameCatalog) -> String {
        switch stance {
        case .flying(_, let to, let arrives):
            return "Bound for \(catalog.portName(to)) · ETA \(GameTimeText.stamp(arrives))"
        case .waiting(let port, let since, let next, let why):
            let cause = why.flatMap { reason($0, catalog: catalog) }.map { " · " + $0 } ?? ""
            return "Waiting at \(catalog.portName(port)) since \(GameTimeText.day(since))\(cause) · looks again \(GameTimeText.day(next))"
        case .ready(let port):
            return "Docked at \(catalog.portName(port)) · choosing the next load"
        case .ended(let entry, let port):
            let place = port.map { " at \(catalog.portName($0))" } ?? ""
            let cause = entry.reason.flatMap { reason($0, catalog: catalog) }.map { " · " + $0 } ?? ""
            return ending(entry) + place + cause
        }
    }

    /// A wait that ended before the return, short: where, when, and the
    /// cause in a few words.
    static func shortMissed(_ miss: StandingWake.Miss, catalog: GameCatalog) -> String {
        let cause = shortReason(miss.reason).map { " · " + $0 } ?? ""
        let port = catalog.portName(miss.port)
        if let left = miss.left {
            return "Waited at \(port) \(GameTimeText.day(miss.since))–\(GameTimeText.day(left))\(cause)"
        }
        return "Waited at \(port) from \(GameTimeText.day(miss.since))\(cause)"
    }

    static func missed(_ miss: StandingWake.Miss, catalog: GameCatalog) -> String {
        let cause = reason(miss.reason, catalog: catalog).map { " · " + $0 } ?? ""
        let port = catalog.portName(miss.port)
        if let left = miss.left {
            return "Waited at \(port) from \(GameTimeText.day(miss.since))\(cause) · left \(GameTimeText.day(left))"
        }
        return "Was waiting at \(port) from \(GameTimeText.day(miss.since))\(cause)"
    }
}
