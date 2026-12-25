import GameCore
import SwiftUI

// Look one stop ahead (beta 25 #4) on the standing desk: the words for the
// captain's explicit choice (`StandingPermission.weighsNextLeg`, off unless
// set), and a compact account of what the engine's capped two-leg weighing
// decided for the first flight. Everything here reads a
// `StandingPreview` the desk already priced. Nothing here calls the planner,
// books, signs or authorizes the possible next load: the line searches
// again, with its ordinary ranking, when it docks.

enum StandingLookaheadText {
    static let title = "Look one stop ahead"
    /// What the switch authorizes, wherever granted terms are listed.
    static let label = "Look one stop ahead (next load estimated, not booked ahead)"
    static let hint = "Weighs up to \(LookaheadLimits.maximumCandidates) departures by the work each may leave at the next port. "
        + "A richer pair of flights can take longer, so it may earn more in all but less per day."

    /// The note under the switch for these terms.
    static func note(_ terms: StandingOrders) -> String {
        terms.trips > 1 ? hint
            : "With one flight there is nothing after it to weigh, so the line flies its usual pick. " + hint
    }
    /// The tradeoff in the captain's terms, never a promise.
    static let help = "Off by default. Picks a departure for the work it may leave at the next port, not just its own pay. "
        + "That pair can take longer, so it may earn more in all but less per day. The next load is only an estimate from "
        + "public information. Only the first job is booked; the line checks again when it lands."
    static let estimate = "Estimate · rechecked on landing"
}

/// What the line's look one stop ahead decided, in the desk's words.
/// Built only from a priced preview; equal inputs give equal text.
struct LookaheadBrief: Equatable, Sendable {
    enum Route: Equatable, Sendable {
        case open, twoPort, circuit

        init(_ line: StandingOrders) {
            self = line.circuitStops != nil ? .circuit : line.otherPort != nil ? .twoPort : .open
        }

        /// What the line looks for after the first landing.
        var nextWork: String {
            switch self { case .open: "load"; case .twoPort: "return"; case .circuit: "load to the next stop" }
        }
    }

    /// One flight of a compared path, named for the desk.
    struct Leg: Equatable, Sendable {
        let port: StationID
        let portName: String
        let load: String
        /// After service: projected for a first flight, forecast for a second.
        let net: Int
        let seconds: Int64
        let spent: Int
        let serviceCost: Int
        /// The quote's own forecast net, after service. For a first flight
        /// it can differ from the projection, which keeps a refused sale.
        var forecast: Int? = nil
    }

    /// What follows a first landing, as the weighing counted it.
    enum Ending: Equatable, Sendable {
        case next(Leg, eligible: Int)
        /// No flight is left after the landing.
        case lastFlight
        case cashGoal(credits: Int, goal: Int)
        /// Nothing eligible at the landing; counted as the whole wait, unpaid.
        case missing(StandingShortfall, waitDays: Int)
        case stops(String)
    }

    /// One departure with what may follow it, and its two-leg totals.
    struct Path: Equatable, Sendable {
        /// Its place in the line's own one-leg ranking, from 1.
        let rank: Int
        let first: Leg
        let then: Ending
        let searched: Bool
        let passengersPublished: Bool
        let totalNet: Int
        let totalSeconds: Int64
        let ratePerDay: Double

        var next: Leg? {
            if case .next(let leg, _) = then { return leg }
            return nil
        }
    }

    enum Tone: Equatable, Sendable { case good, neutral, warning }

    /// A row of the compact comparison.
    struct Row: Equatable, Sendable {
        let id: String
        let label: String
        let route: String
        let total: String
        let days: String
        let rate: String?
        let detail: String
    }

    let decision: NextLegDecision
    let chosen: Path?
    let other: Path?
    let compared: Int
    let flightsLeft: Int
    let uncertainties: [NextLegUncertainty]
    let priority: TradePriority
    let route: Route
    let maximumSpend: Int

    init(decision: NextLegDecision, chosen: Path?, other: Path?, compared: Int, flightsLeft: Int,
         uncertainties: [NextLegUncertainty], priority: TradePriority, route: Route, maximumSpend: Int) {
        self.decision = decision
        self.chosen = chosen
        self.other = other
        self.compared = compared
        self.flightsLeft = flightsLeft
        self.uncertainties = uncertainties
        self.priority = priority
        self.route = route
        self.maximumSpend = maximumSpend
    }

    /// The preview's own weighing. Nil when the line does not look ahead.
    /// `line` must be the exact terms `preview` was priced for: they give
    /// the route, priority and cap the words use.
    init?(_ preview: StandingPreview, line: StandingOrders, catalog: GameCatalog) {
        guard let weighing = preview.weighing else { return nil }
        self.init(decision: weighing.decision, chosen: weighing.flown.map { Path($0, catalog: catalog) },
                  other: weighing.alternative.map { Path($0, catalog: catalog) }, compared: weighing.compared,
                  flightsLeft: weighing.flightsLeft, uncertainties: weighing.uncertainties, priority: line.priority,
                  route: Route(line), maximumSpend: line.maximumSpend)
    }

    // MARK: Words

    /// Whether the flown departure is forecast to leave the line stopped or
    /// without work at its landing, whatever the decision.
    var strands: Bool { chosen?.then.strands == true }

    var tone: Tone {
        if strands { return .warning }
        switch decision {
        case .changed, .fallback(.reachesTarget): return .good
        case .fallback(.unprojected): return .warning
        case .kept, .fallback: return .neutral
        }
    }

    /// One line: what won, or why nothing was weighed.
    var headline: String {
        switch decision {
        case .changed:
            guard let chosen, let other else { return "Chose a departure with a better next leg" }
            return "Chose " + Self.contrast(chosen.first, over: other.first)
        case .kept:
            guard let chosen else { return "Kept the usual pick" }
            // Name the load where the port alone can't tell the paths apart.
            let shared = route == .twoPort || other?.first.port == chosen.first.port
            let kept = shared ? "the usual \(chosen.first.load) to \(chosen.first.portName)" : chosen.first.portName
            return "Kept \(kept): " + (chosen.next != nil ? "best over two flights" : "best of those compared")
        case .fallback(.lastFlight): return "Last flight: nothing after it to weigh"
        case .fallback(.onlyChoice): return "One kind of departure here: nothing to weigh"
        case .fallback(.unprojected): return "Couldn’t project ahead: flying the usual pick"
        case .fallback(.reachesTarget): return "This landing should reach your cash target"
        case .fallback(.noComparableAlternative):
            return other == nil ? "Usual pick kept: no other departure could be projected"
                : "Usual pick kept: the others would stop the line or run out of time"
        }
    }

    /// "Mars over Vesta", or the loads when both go to one port.
    private static func contrast(_ chosen: Leg, over other: Leg) -> String {
        guard chosen.port == other.port else { return "\(chosen.portName) over \(other.portName)" }
        return chosen.load == other.load
            ? "another \(chosen.load) to \(chosen.portName)"
            : "\(chosen.load) over \(other.load) to \(chosen.portName)"
    }

    /// The chosen path against the other one compared, in plain deltas:
    /// total, rate where it matters, time. Nil without both.
    var tradeoff: String? {
        guard let chosen, let other else { return nil }
        switch decision {
        case .changed, .kept: break
        case .fallback: return nil
        }
        let versus = decision == .kept ? "vs runner-up" : "vs usual pick"
        var parts = [(chosen.totalNet - other.totalNet).deltaText + " in total"]
        let rate = chosen.ratePerDay - other.ratePerDay
        if showsRate, abs(rate) >= 0.05 {
            parts.append(Self.rate(abs(rate)) + (rate > 0 ? " cr more" : " cr less") + " per day")
        }
        let gap = chosen.totalSeconds - other.totalSeconds
        let days = Self.wholeDays(Int64(clamping: gap.magnitude))
        if days != 0 { parts.append(OrderTotalsText.count(Int(clamping: days), "day") + (gap > 0 ? " longer" : " shorter")) }
        return versus + ": " + parts.joined(separator: " · ")
    }

    /// Show rates when the captain ranks by them, or when the chosen path
    /// earns less per day than the one it beat: the tradeoff to see.
    var showsRate: Bool {
        guard priority == .perTrip else { return true }
        guard let chosen, let other else { return false }
        return chosen.ratePerDay < other.ratePerDay
    }

    /// What follows the chosen first landing, unless it is a possible flight.
    var ending: String? {
        guard let chosen else { return nil }
        let port = chosen.first.portName
        switch chosen.then {
        case .next: return nil
        case .lastFlight: return "No flight left after this one: the orders end at \(port)."
        case .cashGoal(let credits, let goal):
            return "Landing near \(credits.credits) reaches your \(goal.credits) target: the line pauses at \(port)."
        case .missing(let shortfall, let wait):
            let waits = wait > 0
                ? "The ship would wait up to \(OrderTotalsText.count(wait, "day")) unpaid, then stop."
                : "The line would stop there."
            return "No eligible \(route.nextWork) expected from \(port). \(Self.missing(shortfall)) \(waits)"
        case .stops(let reason): return "The line would stop at \(port). \(reason)"
        }
    }

    private static func missing(_ shortfall: StandingShortfall) -> String {
        switch shortfall {
        case .belowFloor(let best, let floor): "The best nets \(best.netText), below your \(floor.credits) floor."
        case .noEligibleLoad(_, let budget, let reserve): "Nothing fits \(budget.credits) with \(reserve) fuel in reserve."
        }
    }

    /// The compact comparison: the chosen path, then the one it beat or
    /// the runner-up. Empty unless the weighing projected both.
    var rows: [Row] {
        guard let chosen, let other else { return [] }
        let otherLabel: String
        switch decision {
        case .changed: otherLabel = "Usual pick"
        case .kept: otherLabel = "Runner-up"
        case .fallback(.noComparableAlternative): otherLabel = "Set aside"
        case .fallback: return []
        }
        let chosenLabel = if case .changed = decision { "Chosen" } else { "Usual pick" }
        return [row(chosen, id: StandingLookaheadPanel.ID.chosen, label: chosenLabel),
                row(other, id: StandingLookaheadPanel.ID.other, label: otherLabel)]
    }

    private func row(_ path: Path, id: String, label: String) -> Row {
        let route = path.next.map { "\(path.first.portName) → \($0.portName)" }
            ?? path.first.portName + " · " + Self.short(path.then)
        let rate = showsRate ? Self.rate(path.ratePerDay) + " cr/d" : nil
        var detail = "\(label), #\(path.rank) in the usual ranking: \(path.first.load) to \(path.first.portName), "
            + "\(path.first.net.netText)"
        if let next = path.next { detail += ", then possibly \(next.load) to \(next.portName), \(next.net.netText)" }
        detail += ". \(path.totalNet.netText) over \(Self.days(path.totalSeconds))"
        if let rate { detail += ", \(rate)" }
        return Row(id: id, label: label, route: route, total: path.totalNet.netText, days: Self.days(path.totalSeconds),
                   rate: rate, detail: detail + ".")
    }

    private static func short(_ ending: Ending) -> String {
        switch ending {
        case .next: "next"
        case .lastFlight: "last flight"
        case .cashGoal: "target"
        case .missing: "no work"
        case .stops: "stops"
        }
    }

    /// The finer print, revealed on request. The first is always the promise
    /// this is not.
    var notes: [String] {
        var list = ["Only an estimate. Approving books only the first flight now; nothing after it is signed or bought. "
                    + "Each later flight is chosen when the ship lands, from the board then."]
        if case .changed(let rank) = decision {
            list.append("It is #\(rank) in the line’s usual order, counting each burn; "
                        + "\(OrderTotalsText.count(compared, "distinct departure")) were compared (the limit is \(LookaheadLimits.maximumCandidates)).")
        } else if compared > 0, decision != .fallback(.unprojected), decision != .fallback(.reachesTarget) {
            list.append("Compared \(OrderTotalsText.count(compared, "distinct departure")) (the limit is \(LookaheadLimits.maximumCandidates)).")
        }
        switch decision {
        case .fallback(.lastFlight):
            list.append("With one flight left, the line flies its usual pick.")
        case .fallback(.onlyChoice):
            list.append("Every eligible departure goes to the same port with the same load.")
        case .fallback(.unprojected):
            list.append("Today’s public information could not project the usual pick, so nothing was weighed.")
        case .fallback(.noComparableAlternative):
            list.append("No other departure projected, or each would leave the line stopped or without work, "
                        + "or land after its authorization ends.")
        case .fallback(.reachesTarget), .kept, .changed:
            break
        }
        if uncertainties.contains(.projectedLanding) { list.append("The first landing is projected with news published today.") }
        if uncertainties.contains(.forecastSecondLoad) {
            list.append("Next-port freight assumes the lowest seasonal pay the rules allow.")
        }
        if uncertainties.contains(.unpublishedParties) {
            list.append("Passenger listings for that landing are not published yet, so no cabin fares count there.")
        }
        if let chosen {
            if let forecast = chosen.first.forecast, forecast != chosen.first.net {
                list.append("Totals use the first landing as projected, \(chosen.first.net.netText); the quote above says \(forecast.netText).")
            }
            if chosen.first.serviceCost > 0 {
                list.append("Service of \(chosen.first.serviceCost.credits) is paid first and counted in the net and your \(maximumSpend.credits) cap.")
            }
            if let next = chosen.next {
                var spend = "The next flight would spend about \(next.spent.credits) of your \(maximumSpend.credits) cap"
                if next.serviceCost > 0 { spend += ", \(next.serviceCost.credits) of it service" }
                list.append(spend + ".")
            }
            if case .next(_, let eligible) = chosen.then, eligible > 1 {
                list.append("\(OrderTotalsText.count(eligible, "departure")) may qualify there; only the line’s usual pick is counted.")
            }
        }
        return list
    }

    // MARK: Figures

    static func wholeDays(_ seconds: Int64) -> Int64 {
        (max(0, seconds) + CoreLoopCommandHandler.gameDaySeconds / 2) / CoreLoopCommandHandler.gameDaySeconds
    }

    static func days(_ seconds: Int64) -> String {
        let days = wholeDays(seconds)
        return days < 1 ? "<1 d" : "\(days.formatted()) d"
    }

    static func rate(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    /// A load as the desk names it: the job's good, the cabin, or the
    /// spot goods bought.
    static func load(_ plan: LoadPlan, catalog: GameCatalog) -> String {
        let job = plan.offer.map { catalog.good($0.commodity) + " job" }
        let cabin = plan.cabin?.seatLabel
        if let job, let cabin { return job + " + " + cabin }
        if let job { return job }
        if let cabin { return cabin }
        guard let first = plan.purchases.first else { return "No load" }
        let goods = "\(first.quantity) × \(catalog.good(first.commodity))"
        return plan.purchases.count > 1 ? goods + " + more" : goods
    }
}

extension LookaheadBrief.Ending {
    /// The line stops, or finds nothing to fly, at this landing.
    var strands: Bool {
        switch self {
        case .missing, .stops: true
        case .next, .lastFlight, .cashGoal: false
        }
    }
}

extension LookaheadBrief.Path {
    init(_ item: StandingLookahead.Candidate, catalog: GameCatalog) {
        let first = item.first
        self.init(rank: first.rank,
                  first: .init(port: first.destination, portName: catalog.portName(first.destination),
                               load: LookaheadBrief.load(first.plan, catalog: catalog), net: first.projectedNet,
                               seconds: first.elapsedSeconds, spent: first.spent, serviceCost: first.serviceCost,
                               forecast: first.forecastNet),
                  then: .init(item.then, catalog: catalog), searched: item.searched,
                  passengersPublished: item.passengersPublished, totalNet: item.totalNet,
                  totalSeconds: item.totalSeconds, ratePerDay: item.ratePerDay)
    }
}

extension LookaheadBrief.Ending {
    init(_ then: StandingLookahead.Continuation, catalog: GameCatalog) {
        switch then {
        case .next(let leg):
            self = .next(.init(port: leg.destination, portName: catalog.portName(leg.destination),
                               load: LookaheadBrief.load(leg.plan, catalog: catalog), net: leg.net,
                               seconds: leg.elapsedSeconds, spent: leg.spent, serviceCost: leg.serviceCost),
                         eligible: leg.eligible)
        case .tripLimit: self = .lastFlight
        case .cashGoal(let credits, let goal): self = .cashGoal(credits: credits, goal: goal)
        case .missing(let shortfall, let wait): self = .missing(shortfall, waitDays: wait)
        case .stops(let reason): self = .stops(reason)
        }
    }
}

private extension Int {
    /// A signed difference in credits: "+212 cr", "-40 cr", "±0 cr".
    var deltaText: String {
        if self == 0 { return "±0 cr" }
        return netText
    }
}

/// The compact look-ahead display, for just below the desk's First flight.
/// Routine view: the verdict, the possible next flight or why there is
/// none, and the comparison. The fine print opens in place.
struct StandingLookaheadPanel: View {
    enum ID {
        /// The desk's switch; its note is `toggle + ".note"`.
        static let toggle = "standing.lookahead"
        static let panel = "standing.lookahead.panel"
        static let verdict = "standing.lookahead.verdict"
        static let estimate = "standing.lookahead.estimate"
        static let tradeoff = "standing.lookahead.tradeoff"
        static let next = "standing.lookahead.next"
        static let ending = "standing.lookahead.ending"
        static let compare = "standing.lookahead.compare"
        static let chosen = "standing.lookahead.compare.chosen"
        static let other = "standing.lookahead.compare.other"
        static let details = "standing.lookahead.details"
        static let notes = "standing.lookahead.notes"
    }

    let brief: LookaheadBrief
    let catalog: GameCatalog
    @State private var details = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let firm = contrast == .increased
        VStack(alignment: .leading, spacing: 7) {
            if brief.chosen == nil {
                // Nothing projected: one line, the reason and the fine print key.
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(toneColor)
                        .accessibilityHidden(true)
                    Text(brief.headline)
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Text("Look ahead: " + brief.headline))
                        .accessibilityIdentifier(ID.verdict)
                    Spacer(minLength: 4)
                    detailsKey
                }
            } else {
                verdict
            }
            if let tradeoff = brief.tradeoff {
                Text(tradeoff)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(ID.tradeoff)
            }
            if let next = brief.chosen?.next {
                NextFlightRow(leg: next, catalog: catalog)
            } else if let ending = brief.ending {
                Text(ending)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(brief.chosen?.then.strands == true ? PortPalette.warning : PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(ID.ending)
            }
            let rows = brief.rows
            if !rows.isEmpty { comparison(rows) }
            if brief.chosen != nil { detailsKey }
            if details {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(brief.notes.enumerated()), id: \.offset) { _, note in
                        Label {
                            Text(note).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "smallcircle.filled.circle").font(.system(size: 6))
                                .foregroundStyle(PortPalette.instrumentBlue)
                        }
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(ID.notes)
                .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, brief.chosen == nil ? 4 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PortPalette.instrument.opacity(0.72), in: ClippedPlate(cut: 5))
        .overlay {
            ClippedPlate(cut: 5).stroke(firm ? PortPalette.secondaryInk : PortPalette.seam, lineWidth: firm ? 1.5 : 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.panel)
    }

    private var toneColor: Color {
        switch brief.tone {
        case .good: PortPalette.good
        case .neutral: PortPalette.instrumentBlue
        case .warning: PortPalette.warning
        }
    }

    private var icon: String {
        if brief.strands { return "exclamationmark.triangle" }
        return switch brief.decision {
        case .changed: "arrow.triangle.branch"
        case .kept: "checkmark.circle"
        case .fallback(.reachesTarget): "flag.checkered"
        case .fallback(.unprojected): "exclamationmark.triangle"
        case .fallback: "arrow.right.circle"
        }
    }

    /// The header carries the estimate tag on one line; the verdict below
    /// reads as one element, and the tag stays its own, so both are found.
    private var verdict: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(toneColor)
                    .accessibilityHidden(true)
                InstrumentLabel("Look ahead", tone: PortPalette.instrumentBlue).accessibilityHidden(true)
                Spacer(minLength: 4)
                // Shown only with a projected path, so always an estimate.
                ViewThatFits(in: .horizontal) {
                    InstrumentLabel(StandingLookaheadText.estimate).lineLimit(1).fixedSize()
                    InstrumentLabel("Estimate · rechecked").lineLimit(1).fixedSize()
                    InstrumentLabel("Estimate").lineLimit(1).fixedSize()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(StandingLookaheadText.estimate))
                .accessibilityIdentifier(ID.estimate)
            }
            Text(brief.headline)
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(PortPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text("Look ahead: " + brief.headline))
                .accessibilityIdentifier(ID.verdict)
        }
    }

    /// Aligned columns. A grid row passes its modifiers to every cell, so
    /// the label cell speaks for the whole row and the others stay silent.
    private func comparison(_ rows: [LookaheadBrief.Row]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            ForEach(rows, id: \.id) { row in
                GridRow {
                    InstrumentLabel(row.label, tone: row.id == ID.chosen ? PortPalette.keyLight : PortPalette.secondaryInk)
                        .lineLimit(1).fixedSize()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(row.detail))
                        .accessibilityIdentifier(row.id)
                    Group {
                        Text(row.route).font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
                            .lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(-1)
                        Text(row.total).font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(row.id == ID.chosen ? PortPalette.good : PortPalette.ink)
                            .gridColumnAlignment(.trailing).fixedSize()
                        Text(row.days).font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(PortPalette.secondaryInk).gridColumnAlignment(.trailing).fixedSize()
                        if let rate = row.rate {
                            Text(rate).font(.system(size: 13, weight: .medium, design: .monospaced))
                                .foregroundStyle(PortPalette.secondaryInk).gridColumnAlignment(.trailing).fixedSize()
                        }
                    }
                    .accessibilityHidden(true)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.compare)
    }

    private var detailsKey: some View {
        Button {
            if reduceMotion { details.toggle() } else { withAnimation(.easeOut(duration: 0.12)) { details.toggle() } }
        } label: {
            HStack(spacing: 5) {
                Text(details ? "Hide details" : brief.chosen == nil ? "Why?" : "How sure is this?")
                Image(systemName: details ? "chevron.up" : "chevron.down").font(.caption.bold())
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(PortPalette.brass)
            .padding(.horizontal, 6)
            .frame(minHeight: 36)
        }
        .buttonStyle(.console)
        .accessibilityIdentifier(ID.details)
        .accessibilityValue(Text(details ? "Shown" : "Hidden"))
        .consoleHelp(details ? "Hide what the estimate rests on." : "Show what the estimate rests on and what is not booked.")
    }
}

/// The possible second flight: a smaller, outlined badge and "possible"
/// wording, so it never reads as a booked flight.
private struct NextFlightRow: View {
    let leg: LookaheadBrief.Leg
    let catalog: GameCatalog
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 8) {
            WorldBadge(port: leg.port, catalog: catalog, size: 24)
                .opacity(contrast == .increased ? 1 : 0.85)
                .padding(3)
                .overlay {
                    Circle().strokeBorder(contrast == .increased ? PortPalette.secondaryInk : PortPalette.emptyMeter,
                                          style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                }
            VStack(alignment: .leading, spacing: 1) {
                InstrumentLabel("Possible next · not booked", tone: PortPalette.instrumentBlue)
                ViewThatFits(in: .horizontal) {
                    Text("\(leg.portName) · \(leg.load)").lineLimit(1)
                    Text(leg.portName).lineLimit(1)
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
            }
            Spacer(minLength: 4)
            Text(leg.net.netText + " est.")
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(PortPalette.instrumentBlue).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Possible next flight, not booked: \(leg.load) to \(leg.portName), estimated \(leg.net.netText)."))
        .accessibilityIdentifier(StandingLookaheadPanel.ID.next)
    }
}
