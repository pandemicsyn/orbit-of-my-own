import AppKit
import GameCore
import SwiftUI

// The Standing desk's parts that read a draft without owning it: the
// options a line may carry beyond its limits, where a draft came from, the
// forecast in words, and the cockpit's ship plate and route strip. Nothing
// here sends a command; the desk approves only the exact terms it priced.

// MARK: Permissions

/// An opt-in authority a standing line can carry beyond its numbers. Each
/// is off in a fresh draft, is named before signing wherever terms are
/// shown, and is switched off, with a note, only when the draft's work no
/// longer allows it. The desk's switches, the strategy library and the
/// approval bar all read this list, so a new permission is one more case.
enum StandingPermission: CaseIterable, Hashable {
    case combinesLoads
    /// Look one stop ahead (StandingLookaheadPanel.swift).
    case weighsNextLeg
    /// Fly empty to the next port within a whole-run allowance
    /// (StandingRepositioningPanel.swift). Its switch and amount are the
    /// desk's `EmptyHopAllowanceControl`; this case names and clears it.
    case repositions

    /// The switch's identifier.
    var id: String {
        switch self {
        case .combinesLoads: "standing.combine"
        case .weighsNextLeg: StandingLookaheadPanel.ID.toggle
        case .repositions: EmptyHopAllowanceControl.ID.toggle
        }
    }

    /// The switch's label.
    var title: String {
        switch self {
        case .combinesLoads: "Combine freight and passengers"
        case .weighsNextLeg: StandingLookaheadText.title
        case .repositions: EmptyHopText.switchTitle
        }
    }

    /// What it authorizes, in a few words, without an amount.
    var label: String {
        switch self {
        case .combinesLoads: "Freight and public passengers on one departure"
        case .weighsNextLeg: StandingLookaheadText.label
        case .repositions: EmptyHopText.switchTitle
        }
    }

    /// What these terms authorize, wherever terms are listed. An allowance
    /// names its amount, so a changed amount reads as a change.
    func label(_ terms: StandingOrders) -> String {
        self == .repositions ? EmptyHopText.permission(terms) ?? label : label
    }

    /// The switch's hover and VoiceOver explanation.
    var help: String {
        switch self {
        case .combinesLoads:
            "Off unless you switch it on. Lets one ordinary board job and public passengers bound for the same port share a departure when seats, bags, hold, deadlines, fuel and cash all fit. Private work, story choices and through cargo stay with you."
        case .weighsNextLeg:
            StandingLookaheadText.help
        case .repositions:
            "Off unless you switch it on and set an amount. " + EmptyHopText.rule + " " + EmptyHopText.charge
        }
    }

    func isOn(_ terms: StandingOrders) -> Bool {
        switch self {
        case .combinesLoads: terms.combinesLoads
        case .weighsNextLeg: terms.weighsNextLeg
        case .repositions: terms.repositionBudget != nil
        }
    }

    /// Switching an allowance on needs an amount the captain sets in its
    /// own control, so here it only ever switches off.
    func set(_ on: Bool, in terms: inout StandingOrders) {
        switch self {
        case .combinesLoads: terms.combinesLoads = on
        case .weighsNextLeg: terms.weighsNextLeg = on
        case .repositions: if !on { terms.repositionBudget = nil }
        }
    }

    /// Why these terms' work rules it out, or nil when it can apply.
    func conflict(_ terms: StandingOrders) -> String? {
        switch self {
        case .combinesLoads: terms.work == .mixed ? nil : "It applies only to \(StandingOrders.Work.mixed.title)."
        // Any work and any route, fixed or open.
        case .weighsNextLeg: nil
        // Any work; a fixed route of at least two flights.
        case .repositions: EmptyHopText.unavailable(terms)
        }
    }

    /// Every permission these terms grant, in words, for the library and
    /// the approval bar. Empty for beta 24 terms.
    static func labels(_ terms: StandingOrders) -> [String] {
        allCases.filter { $0.isOn(terms) }.map { $0.label(terms) }
    }

    /// Switches off what the terms' work, route or flights no longer
    /// allow, and says so for each, naming any amount it drops. Nothing
    /// else changes; nothing is ever switched on.
    static func clearIncompatible(_ terms: inout StandingOrders) -> [String] {
        allCases.compactMap { permission in
            guard permission.isOn(terms), let reason = permission.conflict(terms) else { return nil }
            let amount = permission == .repositions ? terms.repositionBudget.map { " (\($0.credits))" } ?? "" : ""
            permission.set(false, in: &terms)
            return "\(permission.title)\(amount) is now off. \(reason)"
        }
    }
}

/// Whether the boarded hull can fly a combined departure, in its own numbers.
struct StandingCombineFit: Equatable {
    let ship: String
    let seats: Int
    let hold: Int
    /// Whether a ship is boarded at all. Without one there are no seats to
    /// speak of, and the desk's caution asks to board one.
    let boarded: Bool

    init(ship: ShipState?, catalog: GameCatalog) {
        self.ship = ship?.displayName ?? "This ship"
        boarded = ship != nil
        seats = ship.flatMap { catalog.hulls[$0.hull]?.passengerSeats } ?? 0
        hold = ship?.cargoCapacity ?? 0
    }

    var possible: Bool { seats > 0 }

    /// The constraint under the switch, or why it can do nothing here.
    func note(on: Bool) -> String {
        guard boarded else {
            return on ? "Kept in these terms. Board a ship to see whether it can pair."
                : "Board a ship to see whether it can pair."
        }
        guard possible else {
            return on
                ? "Pairing can stay on; it doesn’t hold back approval. \(ship) has no passenger seats, so only freight and market cargo fly; pairing stays in these terms for a hull with cabins."
                : "\(ship) has no passenger seats, so freight and passengers can’t share a departure."
        }
        return "\(seatCount(seats)) and \(hold) hold for cargo and bags. The job and every party must land at the same port before their deadlines; it counts as one landing."
    }
}

// MARK: Where the draft came from

/// How the desk's draft was made. Shown once at the top, so terms the
/// captain approved before or just loaded are never mistaken for a new start.
enum StandingDraftOrigin: Equatable {
    /// Today's defaults, every permission off.
    case fresh
    /// This ship's last line, its exact terms set to leave this berth first.
    case previous
    /// This ship's last fixed line, which doesn't call at this berth. The
    /// draft is fresh; the old route is named, never reopened as open routing.
    case unreachable(route: [StationID])
    /// A saved strategy, named by the exact version loaded.
    case loaded(name: String)

    /// The badge, marked once the captain has changed reopened or loaded
    /// terms, so it never vouches for terms it no longer describes.
    func badge(edited: Bool) -> String {
        switch self {
        case .previous, .loaded: edited ? badge + " · edited" : badge
        case .fresh, .unreachable: badge
        }
    }

    var badge: String {
        switch self {
        case .fresh, .unreachable: "Fresh draft"
        case .previous: "Previous line"
        case .loaded(let name): "Loaded · \(name)"
        }
    }

    var tone: Color {
        switch self {
        case .fresh: PortPalette.secondaryInk
        case .unreachable: PortPalette.warning
        case .previous, .loaded: PortPalette.instrumentBlue
        }
    }

    /// What the captain should know before reviewing, or nil for a plain
    /// fresh draft.
    func note(ship: String, port: StationID, catalog: GameCatalog) -> String? {
        let here = catalog.portName(port)
        switch self {
        case .fresh:
            return nil
        case .previous:
            return "\(ship)’s last standing line, set to leave \(here) first. Review every term; the options it grants are listed by the start key."
        case .unreachable(let route):
            let ports = route.map(catalog.portName)
            let line = ports.count > 2 ? (ports + [ports[0]]).joined(separator: " → ") : ports.joined(separator: " ⇄ ")
            return "\(ship)’s last line, \(line), doesn’t call at \(here), so it can’t start here. This is a fresh draft with every option off."
        case .loaded(let name):
            return "“\(name)” is loaded into this draft. Nothing is approved until you start it, and the live board is checked again."
        }
    }

    /// The desk's opening draft at `port`: this ship's last line rotated or
    /// rebased with `starting(at:)` when it can leave here, otherwise
    /// today's defaults. Never a copy of single fields, so no term widens.
    static func opening(_ state: GameState, catalog: GameCatalog, port: StationID) -> (terms: StandingOrders, origin: Self) {
        let fresh = freshTerms(state, catalog: catalog, port: port)
        guard let last = state.orders.standing, last.ship == state.player.activeShip else { return (fresh, .fresh) }
        guard let terms = last.terms.starting(at: port) else {
            return (fresh, .unreachable(route: last.terms.routePorts ?? [last.terms.home]))
        }
        return (terms, .previous)
    }

    /// Defaults sized to the wallet and hull, with every permission off.
    static func freshTerms(_ state: GameState, catalog: GameCatalog, port: StationID) -> StandingOrders {
        let credits = state.player.credits
        let budget = min(999_999, max(500, credits - credits / 4))
        let work: StandingOrders.Work = state.player.boardedShip.flatMap { catalog.hulls[$0.hull] }
            .map { $0.passengerSeats >= 4 ? .passengers : .mixed } ?? .mixed
        return StandingOrders(home: port, work: work, maximumSpend: budget,
                              cashReserve: min(5_000, credits / 5), fuelReserve: 2, minimumNet: 50)
    }
}

// MARK: The forecast in words

/// The first flight and what follows it, as the desk and approval bar say
/// it. Figures come straight from the engine's quote; nothing is rounded
/// into a promise beyond the first landing.
enum StandingForecastText {
    struct Row: Identifiable, Equatable {
        let id: String
        let label: String
        let value: String
        var positive = false
    }

    /// The load in a few words: "6 × Water and 1 passenger".
    static func load(_ plan: LoadPlan, catalog: GameCatalog) -> String {
        var parts: [String] = []
        if let offer = plan.offer {
            parts.append("\(offer.quantity) × \(catalog.good(offer.commodity))")
        } else if !plan.purchases.isEmpty {
            parts.append(plan.purchases.map { "\($0.quantity) × \(catalog.good($0.commodity))" }.joined(separator: ", "))
        }
        if let cabin = plan.cabin { parts.append(cabin.seatLabel) }
        return parts.isEmpty ? "Cabin fare" : parts.joined(separator: " and ")
    }

    /// Whether the quote flies a job and public parties together.
    static func combined(_ plan: LoadPlan) -> Bool { plan.offer != nil && plan.cabin != nil }

    /// The first flight's money and time, each figure the engine's own.
    static func rows(_ quote: StandingQuote, pace: StandingOrders.Pace, catalog: GameCatalog) -> [Row] {
        let manifest = quote.plan.forecast.manifest
        var rows: [Row] = []
        let freight = manifest.forecastSales.filter { $0.kind == .contract }.reduce(0) { $0 + $1.proceeds }
        if let offer = quote.plan.offer {
            rows.append(Row(id: "freight", label: "Freight payment · \(offer.quantity) × \(catalog.good(offer.commodity))",
                            value: "+" + freight.credits, positive: true))
        }
        if let party = manifest.passengers {
            let booking = party.booking
            rows.append(Row(id: "fares", label: "Fares · \(booking.partyLabel) · \(booking.baggageLabel)",
                            value: "+" + party.payout.credits, positive: true))
        }
        let spot = manifest.forecastSales.filter { $0.kind == .spot }
        if !spot.isEmpty {
            let units = spot.reduce(0) { $0 + $1.basis.quantity }
            let proceeds = spot.reduce(0) { $0 + $1.proceeds }
            rows.append(Row(id: "sale", label: "Market sale · \(units) unit\(units == 1 ? "" : "s")",
                            value: "+" + proceeds.credits, positive: true))
        }
        rows.append(Row(id: "spend", label: "Spend before departure · load, fuel and service", value: quote.spent.credits))
        if quote.serviceCost > 0 {
            rows.append(Row(id: "service", label: "Service within the cap", value: quote.serviceCost.credits))
        }
        rows.append(Row(id: "net", label: "Net after service", value: quote.net.netText, positive: quote.net > 0))
        rows.append(Row(id: "time", label: "Door to door", value: duration(quote.plan.forecast.elapsedSeconds, pace: pace)))
        return rows
    }

    /// Game time and wall time at ×1 for this pace: "2d 6h · about 2m 15s at ×1".
    static func duration(_ seconds: Int64, pace: StandingOrders.Pace) -> String {
        let rate = CoreLoopCommandHandler.gameDaySeconds / pace.secondsPerDay
        let wall = (seconds + rate - 1) / rate
        return "\(GameTimeText.interval(seconds)) · about \(GameTimeText.wallCountdown(wall)) at ×1"
    }

    /// What the forecast expects after the first landing at `destination`.
    struct After: Equatable {
        enum Tone: Equatable { case plain, good, warning }
        let id: String
        let title: String
        let detail: String
        var value: String?
        var tone: Tone = .plain
    }

    static func after(_ next: StandingNext?, line: StandingOrders, destination: StationID, catalog: GameCatalog) -> After? {
        let port = catalog.portName(destination)
        switch next {
        case .returning(let quote)?:
            let target = quote.leg.destination
            let back = line.circuitStops == nil && target == line.home
            return After(id: "standing.after.onward",
                         title: (back ? "Possible return" : "Possible onward") + " · \(port) → \(catalog.portName(target))",
                         detail: "\(load(quote.plan, catalog: catalog)) on today’s board at \(port). Rechecked on landing; not guaranteed."
                            + (line.trips > 2 ? " Later stops are priced when the ship gets there." : ""),
                         value: quote.net.netText, tone: .good)
        case .cashTarget(let cash, let goal)?:
            return After(id: "standing.after.cash", title: "Pauses at \(port)",
                         detail: "About \(cash.credits) after this landing reaches your \(goal.credits) stop. Nothing is bought for you.")
        case .noReturn(let shortfall)?:
            return After(id: "standing.after.none", title: "No onward load from \(port) at today’s terms",
                         detail: missing(shortfall) + " " + afterMiss(line, at: destination, catalog: catalog), tone: .warning)
        case .returnRefused(let issue)?:
            return After(id: "standing.after.blocked", title: "Blocked at \(port)", detail: issue.message, tone: .warning)
        case .singleFlight?:
            return After(id: "standing.after.single", title: "One flight",
                         detail: "The orders end at \(port), and the ship stays there.")
        case .openRouting?:
            return After(id: "standing.after.open", title: "Open routing",
                         detail: "Each next port is chosen after landing at \(port). No later flight is forecast.")
        case nil:
            return nil
        }
    }

    static func missing(_ shortfall: StandingShortfall) -> String {
        switch shortfall {
        case .belowFloor(let best, let floor): "The best nets \(best.netText), below your \(floor.credits) floor."
        case .noEligibleLoad(_, let budget, let reserve): "Nothing fits \(budget.credits) with \(reserve) fuel in reserve."
        }
    }

    /// What a line does at `port` with nothing paying there. With an
    /// allowance and two flights still to fly, the engine may yet fly empty
    /// on, which nothing here forecasts: so neither a stop nor a hop is promised.
    static func afterMiss(_ line: StandingOrders, at port: StationID, catalog: GameCatalog) -> String {
        let name = catalog.portName(port)
        guard line.repositionBudget != nil, line.trips >= 3, let next = line.nextPort(from: port) else {
            return stopping(line, at: name)
        }
        let otherwise = line.waitDays > 0
            ? "otherwise it waits up to \(OrderTotalsText.count(line.waitDays, "day")) there, then stops."
            : "otherwise it stops there."
        return "It may fly empty to \(catalog.portName(next)) within the allowance if a paying load is in sight there on landing; "
            + otherwise
    }

    static func stopping(_ line: StandingOrders, at port: String) -> String {
        line.waitDays > 0
            ? "The ship waits up to \(OrderTotalsText.count(line.waitDays, "day")) at \(port), then stops."
            : "The ship stops at \(port)."
    }
}

// MARK: Ship plate

/// The boarded ship in its own art, where it is docked and what it can spend.
struct StandingShipPlate: View {
    let ship: ShipState
    let port: StationID
    let credits: Int
    let catalog: GameCatalog
    let compact: Bool

    var body: some View {
        HStack(alignment: .center, spacing: compact ? 10 : 14) {
            if let hull = catalog.hulls[ship.hull] {
                ShipPortrait(finish: ShipFinish(hull, ship: ship), maxWidth: 240)
                    .frame(width: compact ? 82 : 116, height: compact ? 44 : 60)
                    .padding(4)
                    .background(PortPalette.deepSteel.opacity(0.85), in: ClippedPlate(cut: 6))
                    .overlay { ClippedPlate(cut: 6).stroke(PortPalette.seam) }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(ship.displayName)
                    .font(.system(size: compact ? 19 : 23, weight: .heavy).width(.condensed))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    WorldBadge(port: port, catalog: catalog, size: 18)
                    Text("Docked at \(catalog.portName(port))")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.secondaryInk)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                Text("\(credits.credits) available")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(PortPalette.good)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(ship.displayName), docked at \(catalog.portName(port)), \(credits.credits) available")
        .accessibilityIdentifier("standing.ship")
    }
}

// MARK: Route strip

/// The draft's route at a glance: each port's world in flying order, the
/// way back home for a circuit, and every name in order beside it.
struct StandingDraftRouteStrip: View {
    let terms: StandingOrders
    let catalog: GameCatalog
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(StrategyText.route(terms, catalog: catalog))
                .font(.system(size: 16, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                strip(size: 30)
                strip(size: 22)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Route, \(StrategyText.kind(terms)): \(StrategyText.route(terms, catalog: catalog))")
        .accessibilityIdentifier("standing.route.current")
    }

    private func strip(size: CGFloat) -> some View {
        let ports = terms.routePorts ?? [terms.home]
        let circuit = terms.circuitStops != nil
        return HStack(spacing: 4) {
            ForEach(Array(ports.enumerated()), id: \.offset) { index, port in
                if index > 0 {
                    Image(systemName: circuit ? "arrow.right" : "arrow.left.arrow.right")
                        .font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(PortPalette.brass)
                }
                stop(port, number: index + 1, size: size)
            }
            if circuit {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(PortPalette.brass)
                WorldBadge(port: terms.home, catalog: catalog, size: size * 0.8)
                    .opacity(contrast == .increased ? 1 : 0.7)
            } else if terms.otherPort == nil {
                Image(systemName: "arrow.right").font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(PortPalette.brass)
                Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                    .font(.system(size: size * 0.6, weight: .semibold)).foregroundStyle(PortPalette.instrumentBlue)
            }
        }
        .fixedSize()
    }

    private func stop(_ port: StationID, number: Int, size: CGFloat) -> some View {
        WorldBadge(port: port, catalog: catalog, size: size)
            .overlay(alignment: .bottomTrailing) {
                if terms.routePorts != nil {
                    Text("\(number)")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundStyle(PortPalette.actionInk)
                        .padding(.horizontal, 3)
                        .background(PortPalette.keyLight, in: ClippedPlate(cut: 2))
                        .offset(x: 4, y: 3)
                }
            }
    }
}

// MARK: Escape

/// Takes Escape in its own window while `active`, ahead of any key
/// equivalent such as an enclosing panel's close key, and keeps a held key
/// from repeating into that close once it has acted. A repeat never acts,
/// so a key held through a plate's cancel stops on the page. A plate
/// asked above disables the desk, so `active` is false and the plate keeps
/// Escape.
struct StandingEscapeClaim: NSViewRepresentable {
    let active: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> StandingEscapeView { StandingEscapeView() }

    func updateNSView(_ view: StandingEscapeView, context: Context) {
        view.active = active
        view.action = action
    }

    static func dismantleNSView(_ view: StandingEscapeView, coordinator: ()) { view.stop() }
}

final class StandingEscapeView: NSView {
    var active = false
    var action: () -> Void = {}
    /// Set by the press this view acted on, until its key comes up.
    private var holding = false
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let press = Press(code: event.keyCode, up: event.type == .keyUp, repeated: event.isARepeat,
                              modifiers: event.modifierFlags, window: event.windowNumber)
            return MainActor.assumeIsolated { self?.claims(press) ?? false } ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        holding = false
    }

    /// What the monitor reads of a key event.
    struct Press: Sendable {
        let code: UInt16
        let up: Bool
        let repeated: Bool
        let modifiers: NSEvent.ModifierFlags
        let window: Int
    }

    /// Whether this view takes the event: Escape in its window while
    /// active, and the rest of a press it took.
    func claims(_ press: Press) -> Bool {
        guard press.code == 53, let window, press.window == window.windowNumber else { return false }
        if press.up {
            defer { holding = false }
            return holding
        }
        // A repeat never acts, and while a page is open it never reaches
        // the enclosing close either: a key held through a plate's cancel
        // stops on the page.
        if press.repeated { return holding || active }
        guard active, press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        // A field being typed in keeps its text: an input method cancels
        // its own composition, and a first Escape only ends the edit.
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor {
            if editor.hasMarkedText() { return false }
            if !editor.string.isEmpty {
                // Ends the edit; a field that won't let go keeps its text
                // and the page, and Back stays in view.
                holding = true
                window.makeFirstResponder(nil)
                return true
            }
        }
        holding = true
        action()
        return true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}
