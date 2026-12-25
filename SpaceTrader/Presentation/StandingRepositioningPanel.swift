import GameCore
import SwiftUI

// Flying empty on a fixed standing line (beta 25, item 5), as the Orders
// desk shows it: the run-wide allowance and its control, the fresh preview
// of one empty hop with the paying load that justifies it, why no hop
// qualifies, and the allowance left while the line runs and in its log.
//
// Every figure here is read from the engine: `EmptyLegQuote` for a hop not
// yet flown, `StandingRepositioning` on the summary for hops flown and
// `EmptyLegEntry` on a log entry. Nothing here searches, prices or decides.

// MARK: Words

/// Short copy for empty hops, shared by the desk, the library and the log.
enum EmptyHopText {
    static let title = "Empty-leg allowance"
    /// The switch, and the permission's name where terms are listed.
    static let switchTitle = "Fly empty to reposition"

    /// Why the allowance cannot be set on these terms, nil when it can.
    /// A pre-check only, kept in step with `StandingOrders.validate`, which
    /// checks the same terms again when the engine approves them.
    static func unavailable(_ line: StandingOrders) -> String? {
        if line.routePorts == nil { return "Needs a fixed line or circuit." }
        if line.trips < 2 { return "Needs 2 or more flights." }
        return nil
    }

    /// The desk's option label for these terms, nil when they never fly empty.
    static func permission(_ line: StandingOrders) -> String? {
        line.repositionBudget.map { "Fly empty to the next port · up to \($0.credits) in all" }
    }

    /// What the allowance does, for the control and its help.
    static let rule = "Only when nothing pays, only to the next port, and only with a paying load in sight there. Never two in a row."
    static let off = "Off. With nothing paying, the line waits or stops."
    static let charge = "Charged at departure: the larger of cash paid and the hop’s full cost. Never refunded."
    /// A landed hop's log mark: what is left, the charge already taken.
    static func landed(_ mark: EmptyLegEntry) -> String {
        "\(mark.allowanceLeft.credits) left · charged at departure"
    }

    /// The money rule in a few words, beside the amount.
    static let money = "Each hop is charged at departure and never refunded."

    /// The caveats worth showing for `work`: a line that never takes
    /// passengers loses nothing to an unpublished passenger shift.
    static func caveats(_ items: [RepositionUncertainty], work: StandingOrders.Work?) -> [RepositionUncertainty] {
        let seats = work.map { $0 == .passengers || $0 == .mixed } ?? true
        return items.filter { seats || $0 != .passengersUnpublished }
    }

    static func uncertainty(_ item: RepositionUncertainty) -> String {
        switch item {
        case .forecastOnly: "Forecast only. Nothing is signed. Rechecked on landing; if it’s gone, the line waits or stops."
        case .passengersUnpublished: "Lands after this passenger shift, so no public parties are counted."
        }
    }

    /// The fuel the hop burns and where it comes from.
    static func fuel(burned: Int, pumped: Int) -> String {
        pumped == 0 ? "\(burned.credits) · all from the tank" : "\(burned.credits) · \(pumped.credits) pumped here"
    }

    /// The paying load the evidence found, in a few words: the job, the
    /// first other good bought and how many more, and any passengers.
    static func load(_ plan: LoadPlan, catalog: GameCatalog) -> String {
        var parts: [String] = []
        if let job = plan.offer { parts.append("\(job.quantity) × \(catalog.good(job.commodity)) job") }
        // Units bought to fill the job are the job's own cargo.
        let goods = plan.purchases.filter { $0.commodity != plan.offer?.commodity }
        if let buy = goods.first {
            let more = goods.count - 1
            parts.append("\(buy.quantity) × \(catalog.good(buy.commodity))" + (more > 0 ? " and \(more) more" : ""))
        }
        if let cabin = plan.cabin { parts.append(cabin.seatLabel) }
        return parts.isEmpty ? "Paying load" : parts.joined(separator: " + ")
    }

    /// The latest hop of a line, as its status names it. A hop not landed
    /// on an ended line was cancelled in flight: it stays charged.
    static func lastHop(_ leg: StandingRepositioning.Leg, ended: Bool) -> (title: String, detail: String) {
        let charged = "Charged \(leg.charged.credits)"
        if leg.landed { return ("Last empty hop", charged) }
        if ended { return ("Cancelled during an empty hop", charged + " · not refunded") }
        return ("Flying empty", charged)
    }

    static func commodity(_ plan: LoadPlan) -> CommodityID? {
        plan.offer?.commodity ?? plan.purchases.first?.commodity
    }

    /// The engine's reason no hop qualifies and what the captain can change.
    /// Nil when there is nothing to explain: no allowance, or a paying load.
    static func decline(_ why: RepositionDecline) -> (cause: String, fix: String)? {
        let fix: String
        switch why {
        case .notAllowed, .loadQualifies: return nil
        case .lastFlight: fix = "Add flights to allow one."
        case .afterEmptyLeg: fix = "Waits here for a paying load."
        case .holdNotEmpty: fix = "Clear the hold to allow one."
        case .noFlight: fix = "Check fuel and Keep fuel."
        case .overCap: fix = "Raise Spend up to."
        case .cashReserve: fix = "Lower Keep cash."
        case .overAllowance: fix = "Raise the allowance."
        case .onwardBelowFloor: fix = "Lower Minimum net."
        case .noOnward, .onwardRefused, .onwardBeyondHorizon: fix = "Waits or stops as usual."
        case .quoteChanged: fix = "Recheck before starting."
        }
        return (why.message, fix)
    }
}

// MARK: Allowance control

/// The run-wide allowance as the captain sets it: off unless switched on,
/// then an exact amount for the whole run. Switching on always offers the
/// amount shown in the field, never one kept out of sight. Unavailable
/// terms say why and never store an allowance the engine would refuse.
struct EmptyHopAllowanceControl: View {
    @Binding var line: StandingOrders
    var key = ID.root

    /// Stable names for UI automation, shared with the tests.
    enum ID {
        static let root = "standing.emptyHop"
        static let toggle = "standing.emptyHop.toggle"
        static let budget = "standing.emptyHop.budget"
        static let rule = "standing.emptyHop.rule"
        static let off = "standing.emptyHop.off"
        static let blocked = "standing.emptyHop.blocked"
        static let remove = "standing.emptyHop.remove"
    }

    var body: some View {
        let blocked = EmptyHopText.unavailable(line)
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: Binding(
                get: { line.repositionBudget != nil },
                set: { on in EmptyHopAllowance.switchOn(on, line: &line) }
            )) {
                Label(EmptyHopText.switchTitle, systemImage: "circle.dashed")
                    .font(.body.weight(.medium))
            }
            .toggleStyle(.console)
            .disabled(blocked != nil && line.repositionBudget == nil)
            .accessibilityIdentifier("\(key).toggle")
            .consoleHelp(blocked ?? (EmptyHopText.rule + " " + EmptyHopText.charge))
            if let budget = line.repositionBudget {
                if let blocked {
                    // Terms changed under a set allowance: the engine would
                    // refuse the order, so say so beside the way out.
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label("\(blocked) This allowance can’t be approved.", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("\(key).blocked")
                        Spacer(minLength: 4)
                        Button("Remove") { EmptyHopAllowance.switchOn(false, line: &line) }
                            .buttonStyle(StationKeyStyle(height: 34, expand: false))
                            .accessibilityLabel("Remove empty-leg allowance")
                            .accessibilityIdentifier("\(key).remove")
                            .consoleHelp("Remove the allowance. The line then waits or stops when nothing pays.")
                    }
                } else {
                    OrderNumber(title: EmptyHopText.title, detail: "Whole run · cr", value: budget,
                                bounds: EmptyHopAllowance.bounds(holding: budget), step: 100, key: "\(key).budget") { amount in
                        EmptyHopAllowance.set(amount, line: &line)
                    }
                    Text(EmptyHopText.rule + " " + EmptyHopText.money).orderHint().accessibilityIdentifier("\(key).rule")
                }
            } else {
                Text(blocked ?? EmptyHopText.off).orderHint().accessibilityIdentifier("\(key).off")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(key)
    }
}

/// The control's rules, apart from the view: off by default, and when on
/// a positive whole amount, first the line's spending cap as it is now.
enum EmptyHopAllowance {
    static let bounds = 1...999_999

    /// The field's range: a larger amount loaded from elsewhere stays in
    /// range until the captain lowers it.
    static func bounds(holding amount: Int) -> ClosedRange<Int> {
        bounds.lowerBound...max(bounds.upperBound, amount)
    }

    /// The amount offered on switching on: one departure's spending cap.
    static func suggested(_ line: StandingOrders) -> Int {
        min(bounds.upperBound, max(bounds.lowerBound, line.maximumSpend))
    }

    static func switchOn(_ on: Bool, line: inout StandingOrders) {
        if on {
            guard line.repositionBudget == nil, EmptyHopText.unavailable(line) == nil else { return }
            line.repositionBudget = suggested(line)
        } else {
            line.repositionBudget = nil
        }
    }

    static func set(_ amount: Int, line: inout StandingOrders) {
        guard let budget = line.repositionBudget else { return }
        let range = bounds(holding: budget)
        line.repositionBudget = min(range.upperBound, max(range.lowerBound, amount))
    }
}

// MARK: Preview

/// One fresh empty hop's figures, exactly as its quote has them.
struct EmptyHopFigures: Equatable {
    let origin: StationID
    let destination: StationID
    let arrives: GameTime
    /// Cash out at departure: fuel pumped here, fees and service.
    let cashNow: Int
    /// Fuel burned, tank fuel included, fees and service.
    let netCost: Int
    let fuelBurned: Int
    let fuelPumped: Int
    let fees: Int
    let service: Int
    let charged: Int
    let allowanceLeft: Int
    /// The run's whole allowance, for the gauge.
    let budget: Int
    let onwardDestination: StationID
    let onwardNet: Int
    let onwardAfterEmpty: Int
    let uncertainty: [RepositionUncertainty]

    init(_ quote: EmptyLegQuote, budget: Int?) {
        origin = quote.origin
        destination = quote.destination
        arrives = quote.arrives
        cashNow = quote.outlay
        netCost = quote.cost
        fuelBurned = quote.fuelBurned
        fuelPumped = quote.fuelBought
        fees = quote.fees
        service = quote.serviceCost
        charged = quote.charge
        allowanceLeft = quote.allowanceLeft
        self.budget = max(budget ?? quote.allowance, quote.allowance)
        onwardDestination = quote.onward.destination
        onwardNet = quote.onward.net
        onwardAfterEmpty = quote.onward.netAfterEmpty
        uncertainty = quote.uncertainty
    }

    /// Fuel, then fees and service, each only when charged.
    var breakdown: String {
        var parts = ["Fuel " + EmptyHopText.fuel(burned: fuelBurned, pumped: fuelPumped)]
        if fees > 0 { parts.append("fees \(fees.credits)") }
        if service > 0 { parts.append("service \(service.credits)") }
        return parts.joined(separator: " · ")
    }
}

/// What a line would fly first from this berth, when that is not a paying
/// load: the empty hop it takes, or why it takes none. A paying load is
/// the desk's own preview, so this shows nothing for it.
struct EmptyHopFirstFlight: View {
    let first: StandingFirstFlight
    let line: StandingOrders
    let catalog: GameCatalog

    var body: some View {
        switch first {
        case .empty(let quote):
            EmptyHopPreview(quote: quote, budget: line.repositionBudget, work: line.work, catalog: catalog)
        case .none(_, let declined?):
            EmptyHopDeclined(decline: declined)
        case .none, .load:
            EmptyView()
        }
    }
}

/// A fresh empty hop: where it flies, what it costs now and in all, what
/// it takes from the allowance, and the paying load in sight beyond it.
struct EmptyHopPreview: View {
    let quote: EmptyLegQuote
    /// The run's whole allowance; the quote's own when nil.
    let budget: Int?
    /// The line's work, to leave out caveats that cannot touch it.
    var work: StandingOrders.Work?
    let catalog: GameCatalog
    var key = "standing.emptyHop.preview"
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let figures = EmptyHopFigures(quote, budget: budget)
        VStack(alignment: .leading, spacing: 9) {
            header(figures)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { tiles(figures) }
                VStack(spacing: 8) { tiles(figures) }
            }
            Text(figures.breakdown)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("\(key).breakdown")
            EmptyHopAllowanceMeter(charged: figures.charged, left: figures.allowanceLeft, budget: figures.budget,
                                   key: "\(key).allowance")
            onward(figures)
        }
        .padding(10)
        .background(PortPalette.brass.opacity(0.06), in: ClippedPlate(cut: 8))
        .overlay { ClippedPlate(cut: 8).stroke(PortPalette.brass.opacity(contrast == .increased ? 0.9 : 0.4)) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(key)
    }

    private func header(_ figures: EmptyHopFigures) -> some View {
        HStack(alignment: .center, spacing: 10) {
            WorldBadge(port: figures.destination, catalog: catalog, size: 37)
            VStack(alignment: .leading, spacing: 2) {
                InstrumentLabel("First flight · empty hop", tone: PortPalette.brass)
                Text("Empty to \(catalog.portName(figures.destination))").font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text("No qualifying load for \(catalog.portName(figures.origin)) → \(catalog.portName(figures.destination)). "
                     + "Lands \(GameTimeText.stamp(figures.arrives)).")
                    .orderHint()
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("\(key).route")
    }

    @ViewBuilder private func tiles(_ figures: EmptyHopFigures) -> some View {
        EmptyHopTile(label: "Cash now", value: (-figures.cashNow).netText, tone: (-figures.cashNow).netColor, id: "\(key).cash",
                     help: "Paid at departure: fuel pumped here, fees and service.")
        EmptyHopTile(label: "Hop cost", value: (-figures.netCost).netText, tone: (-figures.netCost).netColor,
                     id: "\(key).cost",
                     help: "Fuel burned, tank fuel included at this port’s price, plus fees and service.")
    }

    private func onward(_ figures: EmptyHopFigures) -> some View {
        let plan = quote.onward.plan
        return VStack(alignment: .leading, spacing: 6) {
            InstrumentLabel("Why · paying load in sight", tone: PortPalette.instrumentBlue)
            HStack(alignment: .center, spacing: 9) {
                ZStack(alignment: .bottomTrailing) {
                    WorldBadge(port: figures.onwardDestination, catalog: catalog, size: 32)
                    if let good = EmptyHopText.commodity(plan) {
                        CommodityIcon(id: good, size: 20).offset(x: 6, y: 4)
                    }
                }
                .frame(width: 38, height: 36, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(catalog.portName(figures.destination)) → \(catalog.portName(figures.onwardDestination))")
                        .font(.callout.bold()).fixedSize(horizontal: false, vertical: true)
                    Text(EmptyHopText.load(plan, catalog: catalog)).orderHint()
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(figures.onwardAfterEmpty.netText)
                        .font(.system(size: 16, weight: .heavy, design: .monospaced))
                        .foregroundStyle(figures.onwardAfterEmpty.netColor).lineLimit(1)
                    Text("after the hop").font(.system(size: 12, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                }
                .fixedSize()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spokenOnward(figures, plan: plan))
            .accessibilityIdentifier("\(key).onward")
            .consoleHelp("Forecast \(figures.onwardNet.netText) for that load, less the \(figures.netCost.credits) hop. Projected net, not a promise.")
            ForEach(EmptyHopText.caveats(figures.uncertainty, work: work), id: \.self) { item in
                Label(EmptyHopText.uncertainty(item), systemImage: item == .forecastOnly ? "binoculars" : "person.2.slash")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(contrast == .increased ? PortPalette.ink : PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(key).uncertainty.\(item.rawValue)")
            }
        }
    }

    private func spokenOnward(_ figures: EmptyHopFigures, plan: LoadPlan) -> String {
        "Then \(catalog.portName(figures.destination)) to \(catalog.portName(figures.onwardDestination)), "
            + "\(EmptyHopText.load(plan, catalog: catalog)). Forecast \(figures.onwardNet.netText), "
            + "\(figures.onwardAfterEmpty.netText) after the hop."
    }
}

/// One headline figure in a recessed well.
private struct EmptyHopTile: View {
    let label: String
    let value: String
    let tone: Color
    let id: String
    let help: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            InstrumentLabel(label)
            Text(value).font(.system(size: 19, weight: .heavy, design: .monospaced))
                .foregroundStyle(tone).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 9).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PortPalette.instrument, in: ClippedPlate(cut: 5))
        .overlay { ClippedPlate(cut: 5).stroke(PortPalette.seam) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
        .consoleHelp(help)
    }
}

/// The allowance as a gauge: what this hop, or the run so far, has charged
/// and what is left of the whole.
struct EmptyHopAllowanceMeter: View {
    /// What this hop charges, or nil to show only what is left.
    let charged: Int?
    let left: Int
    let budget: Int
    var key = "standing.emptyHop.allowance"

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                InstrumentLabel("Allowance", tone: PortPalette.brass)
                Spacer(minLength: 4)
                Text("\(left.credits) of \(budget.credits) left")
                    .font(.system(size: 13, weight: .bold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.8)
            }
            ResourceGauge(value: left, capacity: budget, color: PortPalette.brass)
            if let charged {
                Text("Charges \(charged.credits) at departure. Never refunded.").orderHint()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(EmptyHopText.title): " + (charged.map { "charges \($0.credits), " } ?? "")
                            + "\(left.credits) of \(budget.credits) left")
        .accessibilityIdentifier(key)
        .consoleHelp(EmptyHopText.charge)
    }
}

/// Why the line takes no empty hop here, with what the captain can change.
struct EmptyHopDeclined: View {
    let decline: RepositionDecline
    var key = "standing.emptyHop.declined"

    var body: some View {
        if let note = EmptyHopText.decline(decline) {
            VStack(alignment: .leading, spacing: 4) {
                InstrumentLabel("No empty hop", tone: PortPalette.warning).accessibilityHidden(true)
                Label(note.cause, systemImage: "circle.dashed")
                    .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("No empty hop. \(note.cause)")
                    .accessibilityIdentifier("\(key).cause")
                Label(note.fix, systemImage: "arrow.turn.down.right")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.keyLight)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(key).fix")
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(key)
        }
    }
}

// MARK: Running line and log

/// A running or ended line's allowance: what is left, the hops flown and
/// the latest one, from the summary the engine keeps. Nothing for a line
/// without an allowance.
struct EmptyHopStatus: View {
    let report: StandingReport
    let catalog: GameCatalog
    /// Name a hop still in flight. Off where the line's own "now" card
    /// already says it is flying empty.
    var showsFlying = true
    var key = "standing.emptyHop.status"

    var body: some View {
        if let budget = report.terms.repositionBudget, let left = report.repositionAllowanceLeft {
            VStack(alignment: .leading, spacing: 6) {
                EmptyHopAllowanceMeter(charged: nil, left: left, budget: budget, key: "\(key).allowance")
                if let record = report.repositioning, let last = record.last {
                    let hop = EmptyHopText.lastHop(last, ended: report.end != nil)
                    let flying = !last.landed && report.end == nil
                    if !flying || showsFlying {
                        HStack(spacing: 8) {
                            WorldBadge(port: last.destination, catalog: catalog, size: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(hop.title) · flight \(last.flight) · "
                                     + "\(catalog.portName(last.origin)) → \(catalog.portName(last.destination))")
                                    .font(.callout.bold()).fixedSize(horizontal: false, vertical: true)
                                Text(hop.detail
                                     + (flying ? " · expects paid work on to \(catalog.portName(last.onwardDestination))" : "")
                                     + (record.departures > 1 ? " · \(OrderTotalsText.count(record.departures, "hop")) in all" : ""))
                                    .orderHint()
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("\(key).last")
                    }
                } else {
                    Text(report.end == nil ? "Unused so far." : "Unused.").orderHint().accessibilityIdentifier("\(key).unused")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(key)
        }
    }
}

/// The allowance an empty hop's landing leaves, on its log entry. The
/// departure's own entry already names the charge, so the landing says
/// only what is left, and that nothing more was charged.
struct EmptyHopLogMark: View {
    let mark: EmptyLegEntry
    var key = "orders.log.emptyHop"
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { parts }
            VStack(alignment: .leading, spacing: 3) { parts }
        }
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(PortPalette.brass.opacity(0.08), in: ClippedPlate(cut: 4))
        .overlay { ClippedPlate(cut: 4).stroke(PortPalette.brass.opacity(contrast == .increased ? 0.9 : 0.35)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(EmptyHopText.title): \(EmptyHopText.landed(mark))")
        .accessibilityIdentifier(key)
        .consoleHelp(EmptyHopText.charge)
    }

    @ViewBuilder private var parts: some View {
        Label(EmptyHopText.title, systemImage: "circle.dashed")
            .font(.system(size: 12, weight: .bold)).foregroundStyle(PortPalette.brass).lineLimit(1).fixedSize()
        Text(EmptyHopText.landed(mark))
            .font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(PortPalette.ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}
