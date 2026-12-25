import GameCore
import SpaceAudio
import SwiftUI

/// The route of one standing line, edited on a copy. Home stays first and
/// locked. Open routing names no ports; a fixed line names one more port
/// for a two-port line or two to five for a circuit, never both. Only
/// `otherPort` and `circuitStops` of the original ever change.
struct StandingRouteDraft: Equatable {
    enum Routing: String, CaseIterable, Hashable {
        case open, fixed

        var title: String {
            switch self { case .open: "Open routing"; case .fixed: "Fixed line" }
        }
    }

    enum Kind: Equatable {
        /// A fixed line with no port after home yet: not appliable.
        case open, empty, pair, circuit
    }

    /// The most ports after home: a circuit of six.
    static let maximumStops = StandingOrders.circuitStopLimits.upperBound

    let original: StandingOrders
    private(set) var routing: Routing
    /// Ports after home, in flying order. Kept while open routing is
    /// chosen, so switching back restores them as the captain left them.
    private(set) var stops: [StationID]
    /// What could not be carried over from the line as it arrived, named
    /// for the captain. Empty for every line the engine accepts.
    let repairs: [String]

    init(line: StandingOrders, catalog: GameCatalog) {
        original = line
        var notes: [String] = []
        let source = line.circuitStops ?? line.otherPort.map { [$0] } ?? []
        if let circuit = line.circuitStops, !StandingOrders.circuitStopLimits.contains(circuit.count) {
            notes.append("A circuit needs two to five ports after home; this one named \(circuit.count).")
        }
        if line.circuitStops != nil, let other = line.otherPort {
            notes.append("A second return port, \(catalog.portName(other)), was set beside the circuit and is not kept.")
        }
        var kept: [StationID] = []
        for port in source {
            if port == line.home {
                notes.append("\(catalog.portName(port)) is home and always flies first, so it is not repeated.")
            } else if catalog.stations[port] == nil {
                notes.append("An unknown port was removed.")
            } else if kept.contains(port) {
                notes.append("\(catalog.portName(port)) was listed twice; the first visit is kept.")
            } else if kept.count == Self.maximumStops {
                notes.append("\(catalog.portName(port)) is past the six-port limit and was removed.")
            } else {
                kept.append(port)
            }
        }
        stops = kept
        routing = line.circuitStops != nil || line.otherPort != nil ? .fixed : .open
        repairs = notes
    }

    var home: StationID { original.home }

    /// Every port in flying order, home first. Home alone for open routing.
    var ports: [StationID] { routing == .open ? [home] : [home] + stops }

    var kind: Kind {
        guard routing == .fixed else { return .open }
        if stops.isEmpty { return .empty }
        return stops.count == 1 ? .pair : .circuit
    }

    var isFull: Bool { stops.count >= Self.maximumStops }

    /// The port's place in flying order, home as 1. Nil when off the route.
    func position(of port: StationID) -> Int? {
        ports.firstIndex(of: port).map { $0 + 1 }
    }

    func canAdd(_ port: StationID, in catalog: GameCatalog) -> Bool {
        routing == .fixed && port != home && !stops.contains(port) && !isFull && catalog.stations[port] != nil
    }

    /// Appends one port at the end of the line, before the return home.
    /// Nothing else moves; a port that cannot be added changes nothing.
    @discardableResult
    mutating func add(_ port: StationID, in catalog: GameCatalog) -> Bool {
        guard canAdd(port, in: catalog) else { return false }
        stops.append(port)
        return true
    }

    @discardableResult
    mutating func remove(_ port: StationID) -> Bool {
        guard routing == .fixed, let index = stops.firstIndex(of: port) else { return false }
        stops.remove(at: index)
        return true
    }

    /// Moves a stop one place earlier (-1) or later (+1). Home never moves.
    @discardableResult
    mutating func move(_ port: StationID, by offset: Int) -> Bool {
        guard let (index, target) = step(port, by: offset) else { return false }
        stops.swapAt(index, target)
        return true
    }

    func canMove(_ port: StationID, by offset: Int) -> Bool { step(port, by: offset) != nil }

    /// A stop's index and the one a single step reaches, if both are stops.
    private func step(_ port: StationID, by offset: Int) -> (Int, Int)? {
        guard routing == .fixed, offset == 1 || offset == -1, let index = stops.firstIndex(of: port) else { return nil }
        return stops.indices.contains(index + offset) ? (index, index + offset) : nil
    }

    /// The same ports flown the other way round from home.
    mutating func reverse() {
        guard routing == .fixed else { return }
        stops.reverse()
    }

    mutating func choose(_ routing: Routing) {
        self.routing = routing
    }

    /// Why these terms cannot be applied, or nil.
    func issue(in catalog: GameCatalog) -> String? {
        guard catalog.stations[home] != nil else { return "This line's home port is unknown. Cancel and start a new draft." }
        guard routing == .fixed else { return nil }
        if stops.isEmpty { return "Add at least one port, or choose open routing." }
        guard stops.count <= Self.maximumStops, Set(ports).count == ports.count,
              stops.allSatisfy({ catalog.stations[$0] != nil }) else {
            return "Choose two to six different ports."
        }
        return nil
    }

    /// The original line with only its route replaced. Nil when invalid.
    func applied(in catalog: GameCatalog) -> StandingOrders? {
        guard issue(in: catalog) == nil else { return nil }
        var line = original
        switch kind {
        case .empty:
            return nil
        case .open:
            line.otherPort = nil
            line.circuitStops = nil
        case .pair:
            line.otherPort = stops[0]
            line.circuitStops = nil
        case .circuit:
            line.otherPort = nil
            line.circuitStops = stops
        }
        return line
    }

    func changed(in catalog: GameCatalog) -> Bool {
        applied(in: catalog).map { $0 != original } ?? true
    }

    /// The flights, from 1, that land at `port` within `trips`, counted no
    /// further than the engine's trip limit. Home is landed by each flight
    /// that completes a lap. Nil for open routing.
    func landings(at port: StationID, trips: Int) -> [Int]? {
        guard routing == .fixed, !stops.isEmpty, let position = ports.firstIndex(of: port) else { return nil }
        let count = ports.count
        let first = position == 0 ? count : position
        return Array(stride(from: first, through: min(max(0, trips), StandingOrders.tripLimit), by: count))
    }

    /// Where flight number `trips` lands. Nil for open routing.
    func finalPort(trips: Int) -> StationID? {
        guard routing == .fixed, !stops.isEmpty, trips > 0 else { return nil }
        return ports[trips % ports.count]
    }
}

/// What the route means for the line's flights, in the captain's words.
enum StandingRouteText {
    static func flights(_ count: Int) -> String { count == 1 ? "1 flight" : "\(count) flights" }
    static func days(_ count: Int) -> String { count == 1 ? "1 day" : "\(count) days" }

    static func landings(_ flights: [Int]) -> String {
        guard !flights.isEmpty else { return "" }
        let shown = flights.prefix(3).map(String.init).joined(separator: " · ")
        return (flights.count == 1 ? "Flight " : "Flights ") + shown + (flights.count > 3 ? " …" : "")
    }

    /// "Flight 2 lands here", "Flights 1 · 4 land here".
    static func landsHere(_ flights: [Int]) -> String {
        landings(flights) + (flights.count == 1 ? " lands here" : " land here")
    }

    /// How the line counts and where it ends.
    static func ending(_ draft: StandingRouteDraft, line: StandingOrders, catalog: GameCatalog) -> String {
        let trips = line.trips
        let counted = trips == 1 ? "The line flies 1 flight; its landing ends the orders." : "Each landing counts as one of \(flights(trips))."
        if draft.kind == .empty { return counted + " Add a port to see where each flight lands." }
        guard let last = draft.finalPort(trips: trips) else {
            return counted + " Open routing picks each next port after it lands, so the last flight can end at any port."
        }
        let laps = draft.ports.count
        let lap = draft.kind == .pair ? "One round trip is 2 flights." : "One lap is \(flights(laps))."
        let end = last == draft.home
            ? "Flight \(trips) lands back at \(catalog.portName(last))."
            : "Flight \(trips) ends at \(catalog.portName(last)), away from home. The ship stays there when the orders end."
        return [counted, lap, end].joined(separator: " ")
    }

    /// What each departure needs on this route. A fixed route with an
    /// empty-leg allowance may fly one hop empty instead.
    static func work(_ line: StandingOrders, fixed: Bool) -> String {
        guard fixed, let budget = line.repositionBudget else {
            return "Each departure still needs a load that clears your limits at that port's live quote."
        }
        return "Each departure needs a load that clears your limits at that port's live quote, or, within the \(budget.credits) allowance, one empty hop to the next port when a paying load is in sight there."
    }

    /// The line can also end sooner. Said once, beside the preview.
    static func sooner(_ line: StandingOrders) -> String {
        let wait = line.waitDays == 0 ? "a port has no qualifying work" : "a port has no qualifying work for \(days(line.waitDays))"
        return "It ends sooner if \(wait)" + (line.stopAtCash != nil ? " or cash reaches the target." : ".")
    }
}

/// Edits only the route of a standing line, on a local copy. Back discards
/// the copy; Apply hands back the whole line with its route replaced.
/// Nothing here approves, departs, saves or changes the game.
struct StandingRouteEditor: View {
    let line: StandingOrders
    let catalog: GameCatalog
    let narrow: Bool
    let apply: (StandingOrders) -> Void
    let cancel: () -> Void
    @State private var draft: StandingRouteDraft
    /// The stop most recently added, lit briefly in the manifest.
    @State private var added: StationID?
    /// Counts additions, so adding the same port again relights it.
    @State private var flash = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(line: StandingOrders, catalog: GameCatalog, narrow: Bool,
         apply: @escaping (StandingOrders) -> Void, cancel: @escaping () -> Void) {
        self.line = line
        self.catalog = catalog
        self.narrow = narrow
        self.apply = apply
        self.cancel = cancel
        _draft = State(initialValue: StandingRouteDraft(line: line, catalog: catalog))
    }

    /// Stable names for UI automation, shared with the tests.
    enum ID {
        static let editor = "standing.route.editor"
        static let cancel = "standing.route.cancel"
        static let apply = "standing.route.apply"
        static let routing = "standing.route.mode"
        static func routing(_ choice: StandingRouteDraft.Routing) -> String { "standing.route.mode.\(choice.rawValue)" }
        static let home = "standing.route.home"
        static let wrap = "standing.route.wrap"
        static let reverse = "standing.route.reverse"
        static let summary = "standing.route.summary"
        static let issue = "standing.route.issue"
        static let repairs = "standing.route.repairs"
        static let work = "standing.route.work"
        static let emptyHopRemoved = "standing.route.emptyHop.removed"
        static func add(_ port: StationID) -> String { "standing.route.add.\(port.rawValue)" }
        static func stop(_ port: StationID) -> String { "standing.route.stop.\(port.rawValue)" }
        static func up(_ port: StationID) -> String { "standing.route.up.\(port.rawValue)" }
        static func down(_ port: StationID) -> String { "standing.route.down.\(port.rawValue)" }
        static func remove(_ port: StationID) -> String { "standing.route.remove.\(port.rawValue)" }
    }

    var body: some View {
        VStack(spacing: 0) {
            actionBar
            DockRule()
            OrderColumns(narrow: narrow) {
                manifest
            } right: {
                VStack(alignment: .leading, spacing: 14) {
                    portGrid
                    DockRule()
                    RoutePreview(draft: draft, line: draft.original, catalog: catalog)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(ID.editor)
        .task(id: flash) {
            guard added != nil else { return }
            do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
            withAnimation(motion) { added = nil }
        }
    }

    private var motion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.16) }

    private func edit(_ change: (inout StandingRouteDraft) -> Void) {
        withAnimation(motion) { change(&draft) }
    }

    // MARK: Action bar

    private var actionBar: some View {
        let issue = draft.issue(in: catalog)
        let changed = draft.changed(in: catalog)
        return HStack(spacing: 12) {
            BackKey(destination: "Standing orders", handlesEscape: false, action: cancel)
                .layoutPriority(1)
                .accessibilityIdentifier(ID.cancel)
                .accessibilityHint(Text("Discard route changes and return to standing orders. Escape also goes back."))
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                title(detail: true)
                title(detail: false)
                // A long circuit beside both keys on a narrow desk: the
                // manifest below names every port.
                VStack(alignment: .leading, spacing: 1) {
                    InstrumentLabel("Route editor", tone: PortPalette.secondaryInk)
                    Text(kindLabel.capitalized).font(.system(size: 15, weight: .bold)).lineLimit(1)
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Route editor, \(routeName)")
            }
            Spacer(minLength: 0)
            if changed && issue == nil && !narrow {
                InstrumentLabel("Edited", tone: PortPalette.keyLight).accessibilityHidden(true)
            }
            Button {
                guard let result = draft.applied(in: catalog) else { return }
                apply(result)
            } label: {
                Label("Apply route", systemImage: "checkmark").labelStyle(.titleAndIcon).fixedSize()
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 44, expand: false))
            .disabled(issue != nil)
            .keyboardShortcut(issue == nil ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .accessibilityIdentifier(ID.apply)
            .accessibilityValue(changed ? "Edited" : "Unchanged")
            .consoleHelp(issue ?? "Use this route in the standing orders draft. Nothing departs until you start the orders. · ⌘Return")
        }
        .padding(.horizontal, narrow ? 10 : 16).padding(.vertical, 6)
        .background(PortPalette.deepSteel.opacity(0.6))
    }

    private func title(detail: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: draft.kind == .open ? "point.3.filled.connected.trianglepath.dotted" : "arrow.triangle.2.circlepath")
                .foregroundStyle(PortPalette.instrumentBlue).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                InstrumentLabel("Route editor", tone: PortPalette.secondaryInk)
                Text(routeName).font(.system(size: 15, weight: .bold)).lineLimit(1)
            }
            if detail {
                Text(kindLabel).font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(PortPalette.secondaryInk)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .overlay { ClippedPlate(cut: 3).stroke(PortPalette.seam) }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var routeName: String {
        switch draft.kind {
        case .open: return catalog.portName(draft.home) + " → any port"
        case .empty: return catalog.portName(draft.home) + " · no ports yet"
        case .pair: return draft.ports.map(catalog.portName).joined(separator: " ⇄ ")
        case .circuit: return (draft.ports + [draft.home]).map(catalog.portName).joined(separator: " → ")
        }
    }

    private var kindLabel: String {
        switch draft.kind {
        case .open: "OPEN"
        case .empty: "FIXED LINE"
        case .pair: "2 PORTS"
        case .circuit: "\(draft.ports.count)-PORT CIRCUIT"
        }
    }

    // MARK: Manifest

    private var manifest: some View {
        VStack(alignment: .leading, spacing: 12) {
            InstrumentLabel("Routing", tone: PortPalette.keyLight)
            Selector("Routing", choices: StandingRouteDraft.Routing.allCases,
                     selection: Binding(get: { draft.routing }, set: { choice in edit { $0.choose(choice) } }),
                     key: { ID.routing($0) }) { $0.title }
                .accessibilityIdentifier(ID.routing)
            Text(draft.routing == .open
                 ? "After each landing, the line flies to whichever port has the best qualifying work."
                 : "A two-port line alternates. Three to six ports fly in this order, then back home. A blocked stop waits; it is never skipped.")
                .orderHint()
            if !draft.repairs.isEmpty {
                Label {
                    Text("Adjusted on opening: " + draft.repairs.joined(separator: " "))
                } icon: { Image(systemName: "wrench.adjustable") }
                    .font(.callout).foregroundStyle(PortPalette.keyLight)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(ID.repairs)
            }
            DockRule()
            HStack(alignment: .firstTextBaseline) {
                InstrumentLabel("Route manifest", tone: PortPalette.instrumentBlue)
                Spacer(minLength: 4)
                if draft.routing == .fixed && draft.stops.count > 1 {
                    Button { edit { $0.reverse() } } label: {
                        Label("Reverse", systemImage: "arrow.left.arrow.right").font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(StationKeyStyle(height: 32, expand: false))
                    .accessibilityIdentifier(ID.reverse)
                    .consoleHelp("Fly the same ports the other way round. Home stays first.")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                ManifestHome(draft: draft, catalog: catalog)
                if draft.routing == .fixed {
                    ForEach(Array(draft.stops.enumerated()), id: \.element) { index, port in
                        ManifestStop(draft: draft, port: port, number: index + 2, trips: draft.original.trips, catalog: catalog,
                                     lit: added == port, edit: edit)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .leading)))
                    }
                    if draft.stops.isEmpty {
                        Text("No ports after home yet. Choose one or more from the port grid.")
                            .orderHint().padding(.vertical, 8).padding(.leading, 42)
                    } else {
                        ManifestWrap(draft: draft, trips: draft.original.trips, catalog: catalog)
                    }
                } else {
                    Text("No fixed ports. Each next port is chosen after landing, from today's public work.")
                        .orderHint().padding(.vertical, 8).padding(.leading, 42)
                }
            }
            if let issue = draft.issue(in: catalog) {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(ID.issue)
            }
        }
    }

    // MARK: Port grid

    private var portGrid: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                InstrumentLabel("Ports", tone: PortPalette.keyLight)
                Spacer(minLength: 4)
                Text(gridStatus).font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(draft.isFull ? PortPalette.keyLight : PortPalette.secondaryInk)
            }
            Text(draft.routing == .open
                 ? "Choose Fixed line to name the ports this ship flies."
                 : draft.isFull ? "Six ports is the longest line. Remove a stop to choose another."
                 : "Choose a port to add it after the last stop, before the return home.")
                .orderHint()
            // Every port is built at once, so each keeps its identifier
            // below the fold of a narrow desk.
            TileGrid(minimum: 104, spacing: 8) {
                ForEach(catalog.orderPorts, id: \.self) { port in
                    PortTile(port: port, draft: draft, catalog: catalog) {
                        edit { _ = $0.add(port, in: catalog) }
                        added = port
                        flash += 1
                    }
                }
            }
        }
    }

    private var gridStatus: String {
        guard draft.routing == .fixed else { return "OPEN ROUTING" }
        return "\(draft.ports.count) / \(StandingRouteDraft.maximumStops + 1) PORTS"
    }
}

// MARK: - Manifest rows

/// The number plate that leads each manifest row.
private struct RouteNumber: View {
    let text: String
    var tone: Color = PortPalette.instrumentBlue

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .heavy, design: .monospaced))
            .foregroundStyle(tone)
            .frame(width: 28, height: 28)
            .background(PortPalette.deepSteel, in: ClippedPlate(cut: 4))
            .overlay { ClippedPlate(cut: 4).stroke(tone.opacity(0.55)) }
            .accessibilityHidden(true)
    }
}

private struct ManifestHome: View {
    let draft: StandingRouteDraft
    let catalog: GameCatalog

    var body: some View {
        HStack(spacing: 10) {
            RouteNumber(text: "1", tone: PortPalette.keyLight)
            WorldBadge(port: draft.home, catalog: catalog, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(catalog.portName(draft.home)).font(.system(size: 15, weight: .semibold))
                Text(draft.routing == .open ? "Home · first departure" : "Home · flight 1 departs here")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Image(systemName: "lock.fill").font(.system(size: 13)).foregroundStyle(PortPalette.keyLight.opacity(0.8))
                .frame(width: 40, height: 40)
                .help("Home is where the line starts. Start standing orders at another berth to change it.")
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(PortPalette.brass.opacity(0.07), in: ClippedPlate(cut: 6))
        .overlay { ClippedPlate(cut: 6).stroke(PortPalette.brass.opacity(0.35)) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Port 1, \(catalog.portName(draft.home)), home, locked")
        .accessibilityIdentifier(StandingRouteEditor.ID.home)
    }
}

private struct ManifestStop: View {
    let draft: StandingRouteDraft
    let port: StationID
    let number: Int
    let trips: Int
    let catalog: GameCatalog
    let lit: Bool
    let edit: ((inout StandingRouteDraft) -> Void) -> Void

    var body: some View {
        let name = catalog.portName(port)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                identity(name)
                Spacer(minLength: 4)
                keys(name)
            }
            VStack(alignment: .leading, spacing: 6) {
                identity(name)
                HStack { Spacer(minLength: 0); keys(name) }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background((lit ? PortPalette.instrumentBlue.opacity(0.14) : PortPalette.keyBase.opacity(0.55)), in: ClippedPlate(cut: 6))
        .overlay { ClippedPlate(cut: 6).stroke(lit ? PortPalette.instrumentBlue.opacity(0.8) : PortPalette.seam) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(StandingRouteEditor.ID.stop(port))
    }

    private var landings: [Int] { draft.landings(at: port, trips: trips) ?? [] }

    private func identity(_ name: String) -> some View {
        HStack(spacing: 10) {
            RouteNumber(text: "\(number)")
            WorldBadge(port: port, catalog: catalog, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(landings.isEmpty ? "Not reached in \(StandingRouteText.flights(trips))" : StandingRouteText.landsHere(landings))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(landings.isEmpty ? PortPalette.warning : PortPalette.secondaryInk)
                    .lineLimit(1)
            }
            .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Port \(number), \(name). " + (landings.isEmpty ? "Not reached in \(StandingRouteText.flights(trips))." : StandingRouteText.landsHere(landings) + "."))
    }

    private func keys(_ name: String) -> some View {
        HStack(spacing: 4) {
            key("chevron.up", label: "Move \(name) earlier", id: StandingRouteEditor.ID.up(port),
                enabled: draft.canMove(port, by: -1)) { _ = $0.move(port, by: -1) }
            key("chevron.down", label: "Move \(name) later", id: StandingRouteEditor.ID.down(port),
                enabled: draft.canMove(port, by: 1)) { _ = $0.move(port, by: 1) }
            key("xmark", label: "Remove \(name)", id: StandingRouteEditor.ID.remove(port), enabled: true) { _ = $0.remove(port) }
        }
        .fixedSize()
    }

    private func key(_ symbol: String, label: String, id: String, enabled: Bool,
                     change: @escaping (inout StandingRouteDraft) -> Void) -> some View {
        Button { edit(change) } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .bold)).frame(width: 26)
        }
        .buttonStyle(StationKeyStyle(height: 40, expand: false))
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
        .help(label)
    }
}

/// The return home that closes every fixed line: drawn, never a stop.
private struct ManifestWrap: View {
    let draft: StandingRouteDraft
    let trips: Int
    let catalog: GameCatalog

    var body: some View {
        let home = catalog.portName(draft.home)
        let landings = draft.landings(at: draft.home, trips: trips) ?? []
        let detail = landings.isEmpty
            ? "Not reached in \(StandingRouteText.flights(trips))"
            : StandingRouteText.landings(landings) + (draft.kind == .pair ? " · then out again" : " · then the loop repeats")
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 13, weight: .heavy)).foregroundStyle(PortPalette.keyLight)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("Back to \(home)").font(.system(size: 15, weight: .semibold))
                Text(detail).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(landings.isEmpty ? PortPalette.warning : PortPalette.secondaryInk)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .overlay {
            ClippedPlate(cut: 6).stroke(PortPalette.keyLight.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Then back to \(home). \(detail).")
        .accessibilityIdentifier(StandingRouteEditor.ID.wrap)
    }
}

// MARK: - Port grid

/// A port to choose: its picture, short name and distance from the Sun.
/// On the route it shows its number; home shows its lock.
private struct PortTile: View {
    let port: StationID
    let draft: StandingRouteDraft
    let catalog: GameCatalog
    let add: () -> Void

    var body: some View {
        let name = catalog.portName(port)
        let position = draft.position(of: port)
        let home = port == draft.home
        let available = draft.canAdd(port, in: catalog)
        let onRoute = position != nil && (home || draft.routing == .fixed)
        Button(action: add) {
            VStack(spacing: 5) {
                WorldBadge(port: port, catalog: catalog, size: 44)
                    .frame(width: 44, height: 44)
                Text(name).font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Text(subtitle).font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(PortPalette.secondaryInk).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.top, 10).padding(.bottom, 8).padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 104)
            .overlay(alignment: .topTrailing) { marker(position: onRoute ? position : nil, home: home, available: available) }
        }
        .buttonStyle(RouteTileStyle(onRoute: onRoute, home: home, dim: !available && !onRoute))
        .disabled(!available)
        .accessibilityLabel(label(name, position: onRoute ? position : nil, home: home, available: available))
        .accessibilityAddTraits(onRoute ? .isSelected : [])
        .accessibilityIdentifier(StandingRouteEditor.ID.add(port))
        .help(help(name, position: onRoute ? position : nil, home: home, available: available))
    }

    private var subtitle: String {
        guard let station = catalog.stations[port] else { return "" }
        if let distance = catalog.bodies[station.body]?.orbit.semiMajorAxisAU, distance.isFinite {
            return distance.formatted(.number.precision(.fractionLength(distance < 10 ? 2 : 1))) + " AU"
        }
        return station.displayName
    }

    @ViewBuilder private func marker(position: Int?, home: Bool, available: Bool) -> some View {
        if home {
            Image(systemName: "lock.fill").font(.system(size: 10, weight: .bold))
                .foregroundStyle(PortPalette.keyLight).padding(6)
        } else if let position {
            Text("\(position)").font(.system(size: 12, weight: .heavy, design: .monospaced))
                .foregroundStyle(PortPalette.actionInk)
                .frame(minWidth: 20, minHeight: 20)
                .background(PortPalette.instrumentBlue, in: ClippedPlate(cut: 3))
                .padding(5)
        } else if available {
            Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                .foregroundStyle(PortPalette.instrumentBlue.opacity(0.8)).padding(6)
        }
    }

    private func label(_ name: String, position: Int?, home: Bool, available: Bool) -> String {
        if home { return "\(name), home port, always first" }
        if let position { return "\(name), port \(position) on this route" }
        if available { return "Add \(name) as port \(draft.ports.count + 1)" }
        return name
    }

    private func help(_ name: String, position: Int?, home: Bool, available: Bool) -> String {
        if home { return "\(name) is home. Every fixed line starts here and returns here." }
        if let position { return "\(name) is port \(position). Move or remove it in the route manifest." }
        if available { return "Add \(name) after the last stop, before the return home." }
        if draft.routing == .open { return "Choose Fixed line to add ports." }
        return "Six ports is the longest line. Remove a stop to add \(name)."
    }
}

/// Equal tiles in as many columns of at least `minimum` as the width takes,
/// each row as tall as its tallest tile. Not lazy: nine ports at most.
struct TileGrid: Layout {
    let minimum: CGFloat
    let spacing: CGFloat

    /// Four tiles across, for a proposal without a usable width.
    var idealWidth: CGFloat { minimum * 4 + spacing * 3 }

    /// The width to lay out in: finite and not negative, whatever is
    /// proposed. No usable width (nil, infinite, NaN) takes the ideal.
    func width(for proposed: CGFloat?) -> CGFloat {
        guard let proposed, proposed.isFinite else { return idealWidth }
        return max(0, proposed)
    }

    /// At least one column and never more than there are tiles, worked out
    /// before any conversion to an integer.
    func columns(_ width: CGFloat, tiles: Int) -> (count: Int, width: CGFloat) {
        let fit = ((width + spacing) / (minimum + spacing)).rounded(.down)
        let count = Int(fit.isNaN ? 1 : min(max(fit, 1), CGFloat(max(1, tiles))))
        return (count, max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count)))
    }

    private func rows(_ subviews: Subviews, count: Int, width: CGFloat) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: count).map { start in
            subviews[start..<min(start + count, subviews.count)].map {
                let height = $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
                return height.isFinite ? max(0, height) : 0
            }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = width(for: proposal.width)
        let (count, tile) = columns(width, tiles: subviews.count)
        let heights = rows(subviews, count: count, width: tile)
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (count, tile) = columns(width(for: bounds.width), tiles: subviews.count)
        let heights = rows(subviews, count: count, width: tile)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            for column in 0..<count {
                let index = row * count + column
                guard index < subviews.count else { break }
                let x = bounds.minX + CGFloat(column) * (tile + spacing)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: tile, height: height))
            }
            y += height + spacing
        }
    }
}

/// A port key: lit by the pointer and keyboard like every console key,
/// outlined when on the route, dimmed only when it cannot be chosen.
private struct RouteTileStyle: ButtonStyle {
    let onRoute: Bool
    let home: Bool
    let dim: Bool
    @Environment(\.consoleSound) private var console
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && enabled
        let plate = ClippedPlate(cut: 7)
        let edge = home ? PortPalette.keyLight.opacity(0.7) : onRoute ? PortPalette.instrumentBlue : PortPalette.seam
        configuration.label
            .foregroundStyle(PortPalette.ink)
            .background {
                plate.fill(LinearGradient(colors: onRoute ? [PortPalette.selected, PortPalette.deepSteel]
                                                         : [PortPalette.keyBase, PortPalette.deepSteel],
                                          startPoint: .top, endPoint: .bottom))
            }
            .overlay { plate.stroke(edge, lineWidth: onRoute || contrast == .increased ? 2 : 1) }
            .contentShape(Rectangle())
            .modifier(ConsoleLight(pressed: pressed))
            .offset(y: pressed && !reduceMotion ? 1 : 0)
            .opacity(dim ? 0.45 : pressed ? 0.8 : 1)
            .onChange(of: pressed) { if pressed { console(STKey) } }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
    }
}

// MARK: - Preview

/// The order the ports are flown in and how the line counts. A plan of
/// ports, never a promise of work.
private struct RoutePreview: View {
    let draft: StandingRouteDraft
    let line: StandingOrders
    let catalog: GameCatalog

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                InstrumentLabel("Route preview", tone: PortPalette.instrumentBlue)
                Spacer(minLength: 4)
                Text("NOT BOOKED WORK").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
                    .foregroundStyle(PortPalette.secondaryInk)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay { ClippedPlate(cut: 2).stroke(PortPalette.seam) }
            }
            if draft.routing == .fixed && !draft.stops.isEmpty {
                ViewThatFits(in: .horizontal) {
                    strip(size: 30)
                    strip(size: 22)
                    Text(lap).font(.system(size: 14, weight: .semibold))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Flying order: " + lap)
            }
            Text(StandingRouteText.ending(draft, line: line, catalog: catalog))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(endsAway ? PortPalette.keyLight : PortPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier(StandingRouteEditor.ID.summary)
            if let budget = line.repositionBudget, draft.routing == .open {
                Label("Open routing removes the \(budget.credits) empty-leg allowance. Applying switches it off.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(StandingRouteEditor.ID.emptyHopRemoved)
            }
            Text(StandingRouteText.work(line, fixed: draft.routing == .fixed && draft.kind != .empty) + " "
                 + StandingRouteText.sooner(line) + " Applying changes only this draft; nothing departs until you start the orders.")
                .orderHint()
                .accessibilityIdentifier(StandingRouteEditor.ID.work)
        }
    }

    private var endsAway: Bool { draft.finalPort(trips: line.trips).map { $0 != draft.home } ?? false }

    private var lap: String { (draft.ports + [draft.home]).map(catalog.portName).joined(separator: " → ") }

    private func strip(size: CGFloat) -> some View {
        HStack(spacing: 5) {
            ForEach(Array((draft.ports + [draft.home]).enumerated()), id: \.offset) { index, port in
                if index > 0 {
                    Image(systemName: index == draft.ports.count ? "arrow.uturn.right" : "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(index == draft.ports.count ? PortPalette.keyLight : PortPalette.secondaryInk)
                }
                VStack(spacing: 3) {
                    WorldBadge(port: port, catalog: catalog, size: size).frame(width: size, height: size)
                    Text(catalog.portName(port)).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
                }
            }
        }
        .fixedSize()
    }
}
