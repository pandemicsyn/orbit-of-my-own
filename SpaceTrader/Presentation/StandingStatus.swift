import GameCore
import SwiftUI

// The standing line on the Orders desk: what it is doing now while it runs,
// and the debrief once it ends. Both read one `StandingDebrief`, so the
// figures, the work flown and the last miss always belong to the same line.

/// A running standing line: where the ship is on its route, what it is
/// doing now and why, what comes next, and what it has earned and flown.
struct StandingStatus: View {
    let debrief: StandingDebrief
    /// The same run's totals by kind, counted by the engine.
    var figures: OrderFigures?
    let catalog: GameCatalog

    var body: some View {
        let summary = debrief.report
        let line = summary.terms
        VStack(alignment: .leading, spacing: 12) {
            StandingRouteStrip(line: line, catalog: catalog, at: position, next: upcoming,
                               here: flying ? "departed" : "ship here", coming: flying ? "flying to" : "next stop")
            HStack(alignment: .firstTextBaseline) {
                InstrumentLabel("Flights landed", tone: PortPalette.secondaryInk)
                Spacer(minLength: 4)
                Text("\(summary.arrived) / \(line.trips)")
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("standing.status.landed")
            ResourceGauge(value: summary.arrived, capacity: line.trips, color: PortPalette.good)
            now
            // When the engine's totals cover the same period, the tiles
            // carry their net and cash and the breakdown below explains them.
            let shared = debrief.sharesPeriod(figures)
            let breakdown = OrderFigures.standingUsesTotals(figures) && (figures?.totals.moved ?? false)
            StandingProfitCash(report: summary, running: true, explains: !breakdown, totalsIDs: shared && breakdown,
                               moved: breakdown, settled: (figures?.totals.settled ?? 0) > 0)
            if summary.arrived > 0 || debrief.activity?.lastLanding != nil {
                StandingWorkTally(tally: debrief.tally)
                if let landing = debrief.activity?.lastLanding {
                    StandingLandingLine(landing: landing, catalog: catalog)
                }
            }
            if let miss = debrief.pastMiss {
                StandingMissCard(title: "Last miss", brief: StandingMissBrief(miss, line: line, end: nil, catalog: catalog))
            } else if let gap = debrief.missGap, debrief.waitingMiss == nil {
                StandingMissUnknown(gap: gap)
            }
            if breakdown, let figures {
                // Service is a line of its own and already out of net.
                OrderTotalsPanel(figures: figures, running: true, wholeShown: shared)
            } else if !OrderFigures.standingUsesTotals(figures), summary.serviceCost > 0 {
                // Approved before the engine kept totals: the line's own
                // summary, which has always counted service once.
                AccountLine("Service paid", summary.serviceCost.credits)
            }
            VStack(alignment: .leading, spacing: 5) {
                InstrumentLabel("Approved limits", tone: PortPalette.instrumentBlue)
                AccountLine("Work", line.work.title + " · " + line.priority.label)
                if line.work == .mixed {
                    AccountLine("Freight + pax together", line.combinesLoads ? "Allowed · same port" : "Off")
                        .accessibilityIdentifier("standing.status.terms.pairs")
                }
                if line.weighsNextLeg {
                    AccountLine(StandingLookaheadText.title, "On · next load estimated, not booked ahead")
                        .accessibilityIdentifier("standing.status.terms.lookahead")
                }
                // The allowance and what it has charged, once: a hop in
                // flight is named on the "now" card above.
                EmptyHopStatus(report: summary, catalog: catalog, showsFlying: false)
                AccountLine("Spend up to", "\(line.maximumSpend.credits) per flight")
                    .accessibilityIdentifier("standing.status.terms.spend")
                AccountLine("Keep cash", line.cashReserve.credits)
                    .accessibilityIdentifier("standing.status.terms.cash")
                AccountLine("Keep fuel", "\(line.fuelReserve) on arrival")
                AccountLine("Minimum net", "\(line.minimumNet.credits) per flight")
                AccountLine("Service", line.service ? "Below \(ShipWear.reserve)% · within the cap" : "Off")
                AccountLine("Base pace", line.pace.detail)
                if let cash = line.stopAtCash { AccountLine("Pause at", cash.credits) }
                AccountLine("Stop after", "\(OrderTotalsText.count(line.waitDays, "day")) without work")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("standing.status.terms")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("standing.status")
    }

    private var flying: Bool { if case .flying = debrief.phase { true } else { false } }

    /// The port the ship is at, or left, on its route.
    private var position: StationID? {
        switch debrief.phase {
        case .flying(_, let origin, _, _): origin
        case .seeking(let port, _, _, _), .ready(let port): port
        case .ended: nil
        }
    }

    /// The port it is flying to, or will fly to next on a fixed route.
    private var upcoming: StationID? {
        switch debrief.phase {
        case .flying(_, _, let destination, _): destination
        case .seeking(let port, _, _, _), .ready(let port): debrief.nextPort(from: port)
        case .ended: nil
        }
    }

    @ViewBuilder private var now: some View {
        let line = debrief.line
        let landed = debrief.report.arrived
        switch debrief.phase {
        case .flying(let flight, let origin, let destination, let arrives):
            // The engine's record says whether this flight is the line's
            // empty hop: flown for the load it expects onward, not for pay.
            let empty = debrief.report.repositioning?.last.flatMap { $0.flight == flight && !$0.landed ? $0 : nil }
            StandingNowCard(symbol: empty == nil ? "arrow.up.right.circle.fill" : "circle.dashed",
                            tone: empty == nil ? PortPalette.instrumentBlue : PortPalette.brass,
                            title: "Flight \(flight)\(empty == nil ? "" : " · empty") · \(catalog.portName(origin)) → \(catalog.portName(destination))",
                            detail: "Lands \(GameTimeText.stamp(arrives)).", port: destination, catalog: catalog) {
                if let empty {
                    Text("No paying load for this leg. Charged \(empty.charged.credits) of the allowance. Expects a paying load on to \(catalog.portName(empty.onwardDestination)), rechecked on landing; if it’s gone, the line waits or stops.")
                        .orderHint().accessibilityIdentifier("standing.status.emptyHop")
                }
                Text(afterLanding(destination, flight: flight)).orderHint()
                    .accessibilityIdentifier("standing.status.next")
            }
        case .seeking(let port, _, let next, let givesUp):
            let place = port.map(catalog.portName) ?? "the berth"
            StandingNowCard(symbol: "clock.arrow.circlepath", tone: PortPalette.brass,
                            title: "Waiting at \(place) for flight \(landed + 1)",
                            detail: "Next check \(GameTimeText.stamp(next)). Gives up \(GameTimeText.stamp(givesUp)).",
                            port: port, catalog: catalog) {
                if let miss = debrief.waitingMiss {
                    // The check times are on the card already.
                    StandingMissCard(title: "Why it waits", brief: StandingMissBrief(miss, line: line, end: nil, catalog: catalog),
                                     embedded: true)
                } else {
                    Text(StandingStatusText.waiting(debrief.report, at: port, landed: landed, catalog: catalog))
                        .orderHint().accessibilityIdentifier("standing.status.waiting")
                }
                nextLeg(from: port)
            }
        case .ready(let port):
            StandingNowCard(symbol: "dock.arrow.up.rectangle", tone: PortPalette.keyLight,
                            title: "Docked at \(port.map(catalog.portName) ?? "the berth") · flight \(landed + 1) next",
                            detail: "Checks the live board for a departure within your limits.",
                            port: port, catalog: catalog) {
                nextLeg(from: port)
            }
        case .ended:
            EmptyView()
        }
    }

    @ViewBuilder private func nextLeg(from port: StationID?) -> some View {
        if let port, let next = debrief.nextPort(from: port) {
            Text("Next on the route: \(catalog.portName(port)) → \(catalog.portName(next)).").orderHint()
                .accessibilityIdentifier("standing.status.next")
        } else if debrief.line.routePorts == nil {
            Text(StandingStatusText.openNext).orderHint()
                .accessibilityIdentifier("standing.status.next")
        }
    }

    /// What follows this landing: the next leg of a fixed route, open
    /// routing's choice, or the end of the line.
    private func afterLanding(_ destination: StationID, flight: Int) -> String {
        let empty = debrief.report.repositioning?.last.map { $0.flight == flight && !$0.landed } ?? false
        return StandingStatusText.afterLanding(debrief.line, at: destination, flight: flight, flyingEmpty: empty,
                                               allowanceLeft: debrief.report.repositionAllowanceLeft, catalog: catalog)
    }
}

/// The running line's next steps in words. Nothing here ranks ports or
/// prices a load: it says what the engine may do, never what it will.
enum StandingStatusText {
    /// Open routing's next port: by priority, perhaps weighed, never simply
    /// the best-paying one.
    static let openNext = "Chooses each next port using your priority and limits."

    /// Whether, after `landed` flights, the next departure may be an empty
    /// hop: a fixed route, allowance left, no empty hop just flown, and a
    /// paying flight still approved after it. "May", never "will".
    static func mayFlyEmpty(_ line: StandingOrders, landed: Int, afterEmpty: Bool, allowanceLeft: Int?) -> Bool {
        line.repositionBudget != nil && line.routePorts != nil && (allowanceLeft ?? 0) > 0 && !afterEmpty
            && line.trips - landed >= 2
    }

    /// The waiting line with no miss to explain: what may still open it.
    static func waiting(_ report: StandingReport, at port: StationID?, landed: Int, catalog: GameCatalog) -> String {
        let plain = "No departure fits your limits yet. Nothing is bought, signed or boarded until one does."
        let afterEmpty = report.repositioning?.last?.flight == landed
        guard let port, let next = report.terms.nextPort(from: port),
              mayFlyEmpty(report.terms, landed: landed, afterEmpty: afterEmpty, allowanceLeft: report.repositionAllowanceLeft)
        else { return plain }
        return "No departure fits your limits yet. Nothing is bought, signed or boarded until one does, "
            + "or until a paying load is in sight at \(catalog.portName(next)) for an empty hop within the allowance."
    }

    /// What follows landing flight `flight` at `destination`.
    static func afterLanding(_ line: StandingOrders, at destination: StationID, flight: Int, flyingEmpty: Bool,
                             allowanceLeft: Int?, catalog: GameCatalog) -> String {
        let port = catalog.portName(destination)
        guard flight < line.trips else { return "The last approved flight: the line ends at \(port)." }
        let pause = line.stopAtCash.map { " Pauses there if cash reaches \($0.credits)." } ?? ""
        guard let next = line.nextPort(from: destination) else {
            return "Then from \(port), the next port is chosen by your priority and limits.\(pause)"
        }
        let leg = "\(port) → \(catalog.portName(next))"
        // Never two empty hops in a row, and one needs a paying flight after it.
        if mayFlyEmpty(line, landed: flight, afterEmpty: flyingEmpty, allowanceLeft: allowanceLeft) {
            return "Then \(leg) with a load that fits your limits, or empty within the allowance if a paying load is in sight beyond.\(pause)"
        }
        return "Then \(leg), if a load fits your limits.\(pause)"
    }
}

/// The debrief of a standing line that ended: how it finished, what it
/// earned against the cash it moved, the work it flew and its last miss.
struct StandingDebriefPanel: View {
    let debrief: StandingDebrief
    let state: GameState
    let catalog: GameCatalog
    /// The engine's breakdown follows on the desk and explains profit
    /// against cash, so the debrief does not say it twice.
    var explained = false
    /// The tiles carry the totals' net and cash ids: the breakdown below
    /// lists only the parts of the same period.
    var totalsIDs = false
    /// The desk's headline already names the outcome; after the log
    /// rotated, only the debrief does.
    var showsOutcome = true

    var body: some View {
        let report = debrief.report
        let line = report.terms
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ShipEmblem(ship: state.player.ownedShips[report.ship], catalog: catalog)
                VStack(alignment: .leading, spacing: 4) {
                    VStack(alignment: .leading, spacing: 4) {
                        InstrumentLabel("Standing line debrief", tone: PortPalette.keyLight)
                        Text(state.player.ownedShips[report.ship]?.displayName ?? "Ship").font(.title3.bold())
                    }
                    .accessibilityElement(children: .combine)
                    if showsOutcome, case .ended(let end) = debrief.phase {
                        Label(StandingEnding.title(end, port: debrief.endPort, catalog: catalog), systemImage: StandingEnding.symbol(end))
                            .font(.callout.bold()).foregroundStyle(StandingEnding.tone(end))
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("standing.debrief.outcome")
                    }
                }
                Spacer(minLength: 0)
            }
            StandingRouteStrip.ended(debrief, catalog: catalog)
            let end: OrderEntry? = if case .ended(let entry) = debrief.phase { entry } else { nil }
            if let end {
                let spent = end.date.elapsedSeconds - report.started.elapsedSeconds
                AccountLine("Flights landed", "\(report.arrived) / \(line.trips) · \(GameTimeText.interval(spent))")
                    .accessibilityIdentifier("standing.debrief.flights")
                if let detail = StandingEnding.detail(end) {
                    Text(detail).orderHint()
                }
            }
            // What stopped the line comes first: it is what to act on. A
            // cancellation ended it, not the wait it cut short.
            let cancelled = end.map(StandingEnding.cancelled) ?? false
            if let miss = debrief.pastMiss, miss.outcome == .ended, !cancelled {
                StandingMissCard(title: "Why it ended", brief: StandingMissBrief(miss, line: line, end: end, catalog: catalog))
            }
            if !debrief.idle {
                StandingProfitCash(report: report, running: false, explains: !explained, totalsIDs: totalsIDs,
                                   moved: true, settled: (debrief.totals?.settled ?? 0) > 0)
            }
            if report.arrived > 0 || debrief.activity?.lastLanding != nil {
                StandingWorkTally(tally: debrief.tally)
                if let landing = debrief.activity?.lastLanding {
                    StandingLandingLine(landing: landing, catalog: catalog)
                }
            }
            if let miss = debrief.pastMiss, miss.outcome != .ended || cancelled {
                StandingMissCard(title: cancelled ? "While it waited" : "Last miss",
                                 brief: StandingMissBrief(miss, line: line, end: end, catalog: catalog))
            } else if let gap = debrief.missGap {
                StandingMissUnknown(gap: gap)
            }
            EmptyHopStatus(report: report, catalog: catalog)
        }
        .padding(12)
        .background(PortPalette.deepSteel.opacity(0.62), in: ClippedPlate(cut: 10))
        .overlay { ClippedPlate(cut: 10).stroke(PortPalette.seam) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("standing.debrief")
    }
}

// MARK: Parts

/// The route as a strip of the real worlds, the ship's port lit and the
/// next one marked. Falls back to badges alone, then to words, as it narrows.
struct StandingRouteStrip: View {
    let line: StandingOrders
    let catalog: GameCatalog
    let at: StationID?
    let next: StationID?
    /// What the lit port means: where the ship is, the port it left, or
    /// where the line ended.
    var here = "ship here"
    /// What the marked port means: the next stop, or the one it flies to.
    var coming = "next stop"
    /// How the line ended, for an ended line; nil while it runs.
    var ending: Ending?
    @Environment(\.colorSchemeContrast) private var contrast

    enum Ending: Equatable {
        /// Ended at a berth: `at` is where it stopped, when known.
        case docked
        /// Cancelled in flight: `at` is the port it last left, when known.
        case inFlight
    }

    /// An ended line's strip: its last port lit, or the port it left when
    /// it was cancelled in flight.
    static func ended(_ debrief: StandingDebrief, catalog: GameCatalog) -> StandingRouteStrip {
        var inFlight = false
        if case .ended(let end) = debrief.phase, case .cancelled(inFlight: true)? = end.reason { inFlight = true }
        return StandingRouteStrip(line: debrief.line, catalog: catalog, at: debrief.endPort, next: nil,
                                  here: inFlight ? "departed" : "ended here", ending: inFlight ? .inFlight : .docked)
    }

    /// Open routing in words: where it is and where it may go while it
    /// runs, where it stopped once it ended, never a departure to come.
    var openRouting: String {
        switch (ending, at) {
        case (nil, let port?): "From \(catalog.portName(port)) to any profitable port"
        case (.docked?, let port?): "Ended at \(catalog.portName(port))"
        case (.inFlight?, let port?): "Cancelled in flight from \(catalog.portName(port))"
        case (.inFlight?, nil): "Cancelled in flight"
        case (.docked?, nil): "Line ended"
        case (nil, nil): "Any profitable destination"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            InstrumentLabel(line.circuitStops != nil ? "Circuit" : line.otherPort != nil ? "Two-port line" : "Open routing",
                            tone: PortPalette.instrumentBlue)
            if let ports = line.routePorts {
                let stops = line.circuitStops != nil ? ports + [ports[0]] : ports
                ViewThatFits(in: .horizontal) {
                    strip(stops, names: true)
                    strip(stops, names: false)
                    Text(line.route(in: catalog)).font(.headline).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: 8) {
                    if let at { WorldBadge(port: at, catalog: catalog, size: 30) }
                    Text(openRouting)
                        .font(.headline).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityIdentifier("standing.routeStrip")
    }

    private var spoken: String {
        // An ended open line says what it shows: where it stopped.
        if ending != nil, line.routePorts == nil { return "Open routing. " + openRouting }
        var text = line.spokenRoute(in: catalog)
        if let at { text += ". \(here.prefix(1).uppercased() + here.dropFirst()): \(catalog.portName(at))" }
        if let next { text += ". \(coming.prefix(1).uppercased() + coming.dropFirst()): \(catalog.portName(next))" }
        return text
    }

    private func strip(_ stops: [StationID], names: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(stops.enumerated()), id: \.offset) { index, port in
                if index > 0 {
                    Image(systemName: line.circuitStops == nil ? "arrow.left.arrow.right" : "arrow.right")
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(PortPalette.secondaryInk)
                }
                // The closing stop of a circuit is home again: lit only once.
                let here = port == at && !(line.circuitStops != nil && index == stops.count - 1)
                let marked = port == next && !here && !(line.circuitStops != nil && index == 0 && next == stops.last)
                VStack(spacing: 3) {
                    WorldBadge(port: port, catalog: catalog, size: names ? 30 : 26)
                        .padding(3)
                        .overlay {
                            Circle().stroke(here ? PortPalette.keyLight : marked ? PortPalette.instrumentBlue : .clear,
                                            lineWidth: contrast == .increased ? 2.5 : 1.6)
                        }
                    if names {
                        Text(catalog.portName(port)).font(.system(size: 11, weight: here ? .bold : .medium))
                            .foregroundStyle(here ? PortPalette.keyLight : PortPalette.ink).lineLimit(1).fixedSize()
                    }
                }
                .help(catalog.portName(port) + (here ? " · " + self.here : marked ? " · " + coming : ""))
            }
        }
    }
}

/// What the line is doing now, on a plate with the port's world.
struct StandingNowCard<Extra: View>: View {
    let symbol: String
    let tone: Color
    let title: String
    let detail: String
    let port: StationID?
    let catalog: GameCatalog
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol).font(.title3.bold()).foregroundStyle(tone).frame(width: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel("Now", tone: tone)
                    Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(detail).font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if let port { WorldBadge(port: port, catalog: catalog, size: 40) }
            }
            .accessibilityElement(children: .combine)
            extra()
        }
        .padding(10)
        .background(tone.opacity(0.08), in: ClippedPlate(cut: 8))
        .overlay { ClippedPlate(cut: 8).stroke(tone.opacity(0.45)) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("standing.status.now")
    }
}

/// Earned profit after service beside the cash the line moved: the two are
/// different numbers, so both are shown, and why they differ.
struct StandingProfitCash: View {
    let report: StandingReport
    let running: Bool
    /// Say why profit and cash differ; off when the breakdown follows.
    var explains = true
    /// These are also the engine's totals for the same period: the values
    /// carry its ids, and the breakdown omits them.
    var totalsIDs = false
    /// The line departed or moved money even if every sum is zero: the
    /// tiles show the zeros rather than claim nothing happened.
    var moved = false
    /// A flight has settled, so the net is the totals' earned net.
    var settled = true

    var body: some View {
        if report.arrived == 0 && report.net == 0 && report.cashChange == 0 && !moved {
            Text(running ? "Nothing flown or paid yet." : "Nothing was flown, bought or paid.")
                .orderHint().accessibilityIdentifier("standing.money.none")
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { tiles }
                    VStack(spacing: 8) { tiles }
                }
                if explains || report.net == report.cashChange { Text(note).orderHint() }
            }
        }
    }

    @ViewBuilder private var tiles: some View {
        tile(report.serviceCost > 0 ? "Earned · after service" : "Earned profit", report.net, id: "standing.money.net",
             value: totalsIDs && settled ? "orders.totals.net" : "standing.money.net.value",
             help: "Profit on cargo sold or delivered and fares paid, less the goods’ cost, fuel burned, fees and service.")
        tile("Cash change", report.cashChange, id: "standing.money.cash",
             value: totalsIDs ? "orders.totals.cash" : "standing.money.cash.value",
             help: "Money in and out while the line ran: payments, sales, purchases, fuel, fees and service.")
    }

    private func tile(_ label: String, _ value: Int, id: String, value valueID: String, help: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(label).accessibilityHidden(true)
            Text(value.netText).font(.system(size: 22, weight: .heavy, design: .monospaced))
                .foregroundStyle(value.netColor).lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityLabel("\(label), \(value.netText)")
                .accessibilityIdentifier(valueID)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PortPalette.instrument, in: ClippedPlate(cut: 6))
        .overlay { ClippedPlate(cut: 6).stroke(PortPalette.seam) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
        .consoleHelp(help)
    }

    private var note: String {
        let whole = running ? "So far, whole line." : "Whole line."
        let service = report.serviceCost > 0 ? " Service \(report.serviceCost.credits) is in both." : ""
        if report.net == report.cashChange { return whole + service }
        return whole + " Profit is settled work less goods, fuel burned, fees and service. Cash is money in and out, so fuel or cargo bought earlier or still aboard sets them apart." + service
    }
}

/// Landings by what they carried, each counted once.
struct StandingWorkTally: View {
    let tally: StandingDebrief.Tally

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            let known = tally.total - tally.unknown
            InstrumentLabel("Work flown · \(OrderTotalsText.count(tally.total, "landing"))"
                            + (tally.unknown > 0 && known > 0 ? " · \(known) by load" : ""), tone: PortPalette.instrumentBlue)
            // With no landing split by load, no chip claims a zero.
            if known > 0 {
                StandingChipColumns(spacing: 6) {
                    // Only the loads flown: a kind never carried adds no chip.
                    ForEach(StandingActivity.Load.allCases.filter { tally[$0] > 0 }, id: \.self) { load in
                        StandingWorkChip(load: load, count: tally[load])
                    }
                }
            }
            if tally.unknown > 0 {
                Text("\(OrderTotalsText.count(tally.unknown, "earlier landing")) · load details unavailable")
                    .orderHint().accessibilityIdentifier("standing.work.unknown")
                    .consoleHelp("These landings flew before this record kept what each carried. They count in the total.")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("standing.work")
    }
}

/// One kind of load and how many landings carried it: the load's own
/// symbols, its whole short name and a count with room for three digits,
/// never shrunk or cut.
struct StandingWorkChip: View {
    let load: StandingActivity.Load
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                // One slot per glyph, so one-glyph chips' names line up.
                ForEach(load.symbols, id: \.self) { Image(systemName: $0).frame(minWidth: 17) }
            }
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(PortPalette.keyLight)
            .fixedSize()
            Text(load.short).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
            Spacer(minLength: 4)
            // Room for 365 whatever the count, so chips keep one width.
            ZStack(alignment: .trailing) {
                Text("888").hidden()
                Text("\(count)").foregroundStyle(PortPalette.ink)
            }
            .font(.system(size: 14, weight: .bold, design: .monospaced))
            .fixedSize()
        }
        .padding(.horizontal, 8).frame(minHeight: 30)
        .background(PortPalette.selected.opacity(0.55), in: ClippedPlate(cut: 4))
        .overlay { ClippedPlate(cut: 4).stroke(PortPalette.seam) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(load.title), \(count)")
        .accessibilityIdentifier("standing.work.\(load.rawValue)")
        .consoleHelp(load.help)
    }
}

/// Chips in equal, aligned columns, each at least as wide as the widest
/// chip needs: as many columns as fit, down to one, so a chip is never
/// narrowed below its own name and count.
struct StandingChipColumns: Layout {
    var spacing: CGFloat = 6

    private struct Grid {
        let columns: Int
        let cell: CGFloat
        let rows: [CGFloat]
    }

    /// Columns at least as wide as the widest chip, as many as the width
    /// holds, sharing it equally; unproposed, one row at the chips' width.
    private func grid(_ proposed: CGFloat?, _ subviews: Subviews) -> Grid {
        // An infinite proposal asks for the ideal size, like none.
        let width = proposed.flatMap { $0.isFinite ? max(0, $0) : nil }
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let columns = width.map { fitting($0, widest: widest) } ?? subviews.count
        // Never below the widest chip: a column too narrow for one reports
        // its true width rather than cut a name or a count.
        let cell = max(widest, width.map { ($0 - spacing * CGFloat(columns - 1)) / CGFloat(columns) } ?? 0)
        let rows = stride(from: 0, to: subviews.count, by: columns).map { start in
            subviews[start..<min(start + columns, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }.max() ?? 0
        }
        return Grid(columns: columns, cell: cell, rows: rows)
    }

    /// Columns that fit `width`, at least one, worked out before any
    /// conversion to an integer, so a huge proposal caps rather than traps.
    /// A hair of slack keeps the count this layout reported when it is
    /// placed at that same width.
    private func fitting(_ width: CGFloat, widest: CGFloat) -> Int {
        let fit = ((width + spacing) / (widest + spacing) + 0.001).rounded(.down)
        return Int(fit.isNaN ? 1 : min(max(fit, 1), 1_000))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let grid = grid(proposal.width, subviews)
        let used = grid.cell * CGFloat(grid.columns) + spacing * CGFloat(grid.columns - 1)
        let width = max(used, proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0)
        return CGSize(width: width, height: grid.rows.reduce(0, +) + spacing * CGFloat(grid.rows.count - 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let grid = grid(bounds.width, subviews)
        var y = bounds.minY
        for (row, height) in grid.rows.enumerated() {
            for column in 0..<grid.columns {
                let index = row * grid.columns + column
                guard index < subviews.count else { break }
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (grid.cell + spacing), y: y),
                                      proposal: ProposedViewSize(width: grid.cell, height: height))
            }
            y += height + spacing
        }
    }
}

/// The line's latest landing, with the world it landed on.
struct StandingLandingLine: View {
    let landing: StandingActivity.Landing
    let catalog: GameCatalog

    var body: some View {
        HStack(spacing: 8) {
            WorldBadge(port: landing.port, catalog: catalog, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text("Last landing · flight \(landing.flight) · \(catalog.portName(landing.origin)) → \(catalog.portName(landing.port))")
                    .font(.callout.bold()).fixedSize(horizontal: false, vertical: true)
                Text("\(GameTimeText.stamp(landing.date)) · \(aboard)").orderHint()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("standing.lastLanding")
    }

    private var aboard: String {
        var parts: [String] = []
        if landing.cargo > 0 { parts.append(landing.cargo.itemCount) }
        if landing.passengers > 0 { parts.append(OrderTotalsText.count(landing.passengers, "passenger")) }
        return parts.isEmpty ? "Nothing aboard" : landing.load.title + " · " + parts.joined(separator: ", ")
    }
}

/// A miss on a warning plate: where and when, the engine's figures, what
/// the line did, and what the captain can change.
struct StandingMissCard: View {
    let title: String
    let brief: StandingMissBrief
    /// Inside another plate: no plate of its own.
    var embedded = false
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            InstrumentLabel("\(title) · flight \(brief.flight) · \(brief.when)", tone: PortPalette.warning)
            Label(brief.cause, systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.warning)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(brief.figures.enumerated()), id: \.offset) { _, figure in
                AccountLine(figure.label, figure.value, color: figure.warning ? PortPalette.warning : PortPalette.ink)
            }
            Text(brief.outcome).font(.system(size: 13, weight: .medium))
                .foregroundStyle(contrast == .increased ? PortPalette.ink : PortPalette.ink.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("standing.miss.outcome")
            Label(brief.response, systemImage: "arrow.turn.down.right")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.keyLight)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("standing.miss.response")
        }
        .padding(embedded ? 0 : 10)
        .background(embedded ? .clear : PortPalette.warning.opacity(0.07), in: ClippedPlate(cut: 8))
        .overlay { if !embedded { ClippedPlate(cut: 8).stroke(PortPalette.warning.opacity(contrast == .increased ? 0.9 : 0.45)) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("standing.miss")
    }
}

/// The last miss is not known: an older line waited before this build
/// kept misses, or a newer build saved one this build cannot read.
struct StandingMissUnknown: View {
    let gap: StandingDebrief.MissGap

    var body: some View {
        Label(text, systemImage: "questionmark.circle")
            .orderHint()
            .accessibilityIdentifier("standing.miss.unknown")
            .consoleHelp(help)
    }

    var text: String {
        switch gap {
        case .older(let waits):
            // The log may have rolled past them: it is only somewhere to look.
            "\(OrderTotalsText.count(waits, "earlier wait")) · details unavailable. Check the order log for any remaining entries."
        case .unreadable:
            "The last miss was saved by a newer build and can’t be read here."
        }
    }

    private var help: String {
        switch gap {
        case .older: "These waits came before this record kept misses. The order log may have rolled past them."
        case .unreadable: "A newer build saved this miss in a form this one doesn’t know."
        }
    }
}
