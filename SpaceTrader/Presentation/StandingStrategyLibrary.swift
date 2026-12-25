import GameCore
import SwiftUI

// The captain's saved standing orders, in place of the Standing desk's
// columns. A strategy is a named copy of terms: saving, replacing or
// deleting one never approves, buys, signs, flies or changes running
// orders, and loading one only hands its terms back as the desk's draft.
// The desk prices and checks them again before anything is approved.
//
// Every change names the exact version the captain reviewed. A strategy
// changed or deleted since (another window, a restore) is refused by the
// engine, and the refusal is shown as it is: nothing is retried.

// MARK: Fit at this berth

/// A saved strategy read for the berth it would load at: its terms set to
/// leave `port` first, and what would stop them being approved here.
struct StrategyFit: Equatable {
    /// The exact saved terms, rotated or rebased to leave `port` first by
    /// `StandingOrders.starting(at:)`. Nil when a fixed route doesn't call at
    /// `port`: such a route is never loaded as open routing or reordered.
    let orders: StandingOrders?
    /// A fixed route that doesn't call here, in its saved flying order.
    let offRoute: [StationID]?
    /// Plain reasons approval would fail here, each saying what to change.
    let cautions: [String]
    /// The engine's own advisory approval check for these terms with every
    /// caution's cause set right: a refusal no caution explains, in the
    /// engine's words. Nil when nothing else stands in the way.
    let approval: String?

    var loadable: Bool { orders != nil }
    /// Nothing known stands in the way. The desk still reprices and checks
    /// again before approval.
    var clear: Bool { orders != nil && cautions.isEmpty && approval == nil }

    /// What a caution is about.
    enum Cause: Equatable {
        /// Orders are running. The engine refuses every approval while they
        /// do, before any other check.
        case running
        case noShip
        /// Public cabins only, on a hull without passenger seats.
        case seats
        /// The fuel kept on arrival fills or exceeds the tank.
        case fuel
        /// The cash kept back exceeds the balance.
        case cash
        /// The cash goal is already reached.
        case goal
    }

    /// The boarded hull, as the cautions read it.
    struct Hull: Equatable {
        let name: String
        let seats: Int
        let tank: Int
    }

    /// `checkApproval` also runs the engine's advisory check, which reads
    /// the whole state: use it for the strategy under review, not each row.
    init(_ terms: StandingOrders, port: StationID, state: GameState, catalog: GameCatalog, checkApproval: Bool = true) {
        let rotated = terms.starting(at: port)
        orders = rotated
        offRoute = rotated == nil ? terms.routePorts : nil
        guard let orders = rotated else {
            cautions = []
            approval = nil
            return
        }
        let hull = state.player.boardedShip.map {
            Hull(name: $0.displayName, seats: catalog.hulls[$0.hull]?.passengerSeats ?? 0, tank: $0.fuelCapacity)
        }
        let credits = state.player.credits, running = state.orders.active != nil
        let causes = Self.causes(orders, hull: hull, credits: credits, running: running)
        cautions = causes.map { Self.text($0, orders: orders, hull: hull, credits: credits) }
        // Running orders refuse every approval first and hide every other
        // check, and with no hull there is nothing to check against: the
        // caution says so. Otherwise ask the engine about the terms with
        // each named cause set right, so what it still refuses is a reason
        // of its own, shown as it says it, and what the cautions explain
        // isn't said twice.
        guard checkApproval, !running, let hull, let ship = state.player.activeShip else {
            approval = nil
            return
        }
        guard Self.canResolve(causes, tank: hull.tank, credits: credits) else {
            approval = nil
            return
        }
        let resolved = Self.resolving(causes, in: orders, tank: hull.tank, credits: credits)
        approval = state.standingApprovalIssue(resolved, ship: ship, catalog: catalog)?.message
    }

    /// What would stop `orders` being approved for this hull and wallet.
    /// Advisory: approval checks everything again.
    static func causes(_ orders: StandingOrders, hull: Hull?, credits: Int, running: Bool) -> [Cause] {
        var causes: [Cause] = running ? [.running] : []
        guard let hull else { return causes + [.noShip] }
        if orders.work == .passengers && hull.seats <= 0 { causes.append(.seats) }
        if orders.fuelReserve >= hull.tank { causes.append(.fuel) }
        if orders.cashReserve > credits { causes.append(.cash) }
        if let goal = orders.stopAtCash, credits >= goal { causes.append(.goal) }
        return causes
    }

    /// Whether `resolving` can set every cause right. A tank or balance
    /// below zero can't be met by any reserve, and asking the engine then
    /// only repeats the caution.
    static func canResolve(_ causes: [Cause], tank: Int, credits: Int) -> Bool {
        !(causes.contains(.fuel) && tank <= 0) && !(causes.contains(.cash) && credits < 0)
    }

    /// The terms with each cause set right, only to ask the engine what
    /// else it would refuse. Never loaded or shown as terms.
    static func resolving(_ causes: [Cause], in orders: StandingOrders, tank: Int, credits: Int) -> StandingOrders {
        var fixed = orders
        for cause in causes {
            switch cause {
            case .seats: fixed.work = .mixed
            case .fuel: fixed.fuelReserve = max(0, tank - 1)
            case .cash: fixed.cashReserve = max(0, credits)
            case .goal: fixed.stopAtCash = nil
            case .running, .noShip: break
            }
        }
        return fixed
    }

    /// A cause in the captain's terms, saying what to change.
    static func text(_ cause: Cause, orders: StandingOrders, hull: Hull?, credits: Int) -> String {
        let ship = hull?.name ?? "This ship"
        switch cause {
        case .running:
            return "Orders are running now. Loading only fills the draft: cancel the running orders before approving another line."
        case .noShip:
            return "Board a ship to approve standing orders. You can still load and edit these terms."
        case .seats:
            return "Public cabins only, but \(ship) has no passenger seats. Choose other work after loading, or board a hull with cabins."
        case .fuel:
            let tank = hull?.tank ?? 0
            return "Keeps \(orders.fuelReserve) fuel on arrival, but \(ship) holds \(tank). Lower Keep fuel to \(max(0, tank - 1)) or less after loading."
        case .cash:
            return "Keeps \(orders.cashReserve.credits) cash, more than your \(credits.credits). Lower Keep cash after loading."
        case .goal:
            return "Pauses at \((orders.stopAtCash ?? 0).credits), and you already hold \(credits.credits). Clear the pause after loading to keep trading."
        }
    }

    /// The cautions for one hull and wallet, in words.
    static func cautions(_ orders: StandingOrders, ship: String?, seats: Int, tank: Int?,
                         credits: Int, running: Bool) -> [String] {
        let hull = ship.flatMap { name in tank.map { Hull(name: name, seats: seats, tank: $0) } }
        return causes(orders, hull: hull, credits: credits, running: running)
            .map { text($0, orders: orders, hull: hull, credits: credits) }
    }

    /// Why a fixed route can't be loaded here.
    static func offRouteText(_ route: [StationID], port: StationID, catalog: GameCatalog) -> String {
        let ports = route.map(catalog.portName)
        let list = ports.count <= 2 ? ports.joined(separator: " or ") :
            ports.dropLast().joined(separator: ", ") + " or " + (ports.last ?? "")
        return "This route doesn’t call at \(catalog.portName(port)). Dock at \(list) to load it from there. It is never loaded as open routing or reordered to fit."
    }
}

// MARK: Names

/// A name read by the engine's own rules, so a key can say why it is off
/// before it is pressed. The engine checks again when saving.
enum StrategyName {
    /// The normalized name, or why it can't be used.
    static func check(_ text: String, among presets: [StandingPreset], except id: Int? = nil) -> Result<String, StrategyRefusal> {
        let name: String
        do { name = try StandingPreset.normalizedName(text) } catch {
            return .failure(StrategyRefusal((error as? CommandRejection)?.message
                ?? "Name the strategy with 1–\(StandingPreset.nameLength) characters, including a letter or number."))
        }
        let key = StandingPreset.nameKey(name)
        if let taken = presets.first(where: { $0.id != id && StandingPreset.nameKey($0.name) == key }) {
            return .failure(StrategyRefusal("“\(taken.name)” is already saved. Choose another name, or select it and use Replace."))
        }
        return .success(name)
    }

    /// Characters the engine would count, for the length readout.
    static func length(_ text: String) -> Int {
        text.precomposedStringWithCanonicalMapping.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ").unicodeScalars.count
    }
}

// MARK: Changes

/// Why nothing changed, in words for the captain.
struct StrategyRefusal: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// A replace or delete exactly as the captain asked it: the version on
/// screen, frozen, and for a replace the draft it would save. Confirming
/// acts only on that version; a newer one is never touched.
struct StrategyChange: Equatable {
    enum Kind: Equatable { case replace, delete }
    let kind: Kind
    let preset: StandingPreset
    /// The terms a replace saves. Unused by a delete.
    let draft: StandingOrders
    /// A fresh question each time, even for the same version.
    let serial = UUID()

    /// Exactly this version is still saved: same id, revision and terms.
    func isCurrent(in state: GameState) -> Bool {
        state.standingPreset(id: preset.id) == preset
    }
}

@MainActor
enum StrategyLibraryActions {
    /// Save `draft` as a new strategy called `name`. Never overwrites one.
    static func save(_ draft: StandingOrders, name text: String, in store: GameStore) -> Result<StandingPreset.Version, StrategyRefusal> {
        let presets = store.state.standingPresets
        guard presets.count < StandingPreset.limit else {
            return .failure(StrategyRefusal("The library holds \(StandingPreset.limit) strategies. Delete one, or select one and replace it with this draft."))
        }
        let name: String
        switch StrategyName.check(text, among: presets) {
        case .success(let checked): name = checked
        case .failure(let refusal): return .failure(refusal)
        }
        return receipt(store.send(.saveStandingPreset(draft, name: name, replacing: nil)))
    }

    /// Overwrite exactly the version reviewed with its draft, keeping its
    /// name. Changed or deleted since: refused, nothing saved.
    static func replace(_ request: StrategyChange, in store: GameStore) -> Result<StandingPreset.Version, StrategyRefusal> {
        guard request.kind == .replace else { return .failure(StrategyRefusal("Nothing was replaced.")) }
        guard request.isCurrent(in: store.state) else { return .failure(stale(request, in: store.state, verb: "replaced")) }
        return receipt(store.send(.saveStandingPreset(request.draft, name: request.preset.name, replacing: request.preset.version)))
    }

    /// Delete exactly the version reviewed. Changed or deleted since:
    /// refused, nothing deleted.
    static func delete(_ request: StrategyChange, in store: GameStore) -> Result<Int, StrategyRefusal> {
        guard request.kind == .delete else { return .failure(StrategyRefusal("Nothing was deleted.")) }
        guard request.isCurrent(in: store.state) else { return .failure(stale(request, in: store.state, verb: "deleted")) }
        switch store.send(.deleteStandingPreset(request.preset.version)) {
        case .rejected(let reason): return .failure(StrategyRefusal(reason.message))
        case .accepted(.standingPresetDeleted(let id)): return .success(id)
        case .accepted: return .failure(StrategyRefusal("The library answered unexpectedly. Check the list before trying again."))
        }
    }

    /// The terms of exactly the version shown, set to leave `port`. A
    /// version changed or deleted since, or a fixed route that doesn't call
    /// here, loads nothing. Nothing is sent to the engine.
    static func load(_ shown: StandingPreset, port: StationID, from state: GameState,
                     catalog: GameCatalog) -> Result<StandingOrders, StrategyRefusal> {
        guard let live = state.standingPreset(id: shown.id) else {
            return .failure(StrategyRefusal("“\(shown.name)” was deleted in another window. Nothing was loaded."))
        }
        guard live == shown else {
            return .failure(StrategyRefusal("“\(shown.name)” changed in another window. Nothing was loaded. Review the new version first."))
        }
        let fit = StrategyFit(live.orders, port: port, state: state, catalog: catalog, checkApproval: false)
        guard let orders = fit.orders else {
            return .failure(StrategyRefusal(StrategyFit.offRouteText(fit.offRoute ?? [], port: port, catalog: catalog)))
        }
        return .success(orders)
    }

    private static func receipt(_ result: CommandResult) -> Result<StandingPreset.Version, StrategyRefusal> {
        switch result {
        case .rejected(let reason): .failure(StrategyRefusal(reason.message))
        case .accepted(.standingPresetSaved(let version)): .success(version)
        case .accepted: .failure(StrategyRefusal("The library answered unexpectedly. Check the list before trying again."))
        }
    }

    private static func stale(_ request: StrategyChange, in state: GameState, verb: String) -> StrategyRefusal {
        state.standingPreset(id: request.preset.id) == nil
            ? StrategyRefusal("“\(request.preset.name)” was already deleted in another window. Nothing was \(verb).")
            : StrategyRefusal("“\(request.preset.name)” changed in another window. Nothing was \(verb). Review the new version and ask again.")
    }
}

// MARK: Terms in words

enum StrategyText {
    /// The route in flying order: a two-port line, a circuit back home, or
    /// open routing from its first port.
    static func route(_ orders: StandingOrders, catalog: GameCatalog) -> String {
        guard let ports = orders.routePorts else { return "Open from \(catalog.portName(orders.home)) · any profitable port" }
        if orders.circuitStops == nil { return ports.map(catalog.portName).joined(separator: " ⇄ ") }
        return (ports + [orders.home]).map(catalog.portName).joined(separator: " → ")
    }

    static func kind(_ orders: StandingOrders) -> String {
        if let stops = orders.circuitStops { return "Circuit · \(stops.count + 1) ports" }
        return orders.otherPort == nil ? "Open routing" : "Two-port line"
    }

    struct Fact: Identifiable, Equatable {
        let id: String
        let label: String
        let value: String
    }

    /// Every term, labelled, in the desk's order.
    static func facts(_ orders: StandingOrders) -> [Fact] {
        [
            Fact(id: "work", label: "Work", value: orders.work.title),
            Fact(id: "priority", label: "Priority", value: orders.priority.label),
            Fact(id: "pace", label: "Pace", value: "\(orders.pace.title) · \(orders.pace.detail)"),
            Fact(id: "flights", label: "Flights", value: OrderTotalsText.count(orders.trips, "flight")),
            Fact(id: "spend", label: "Spend cap", value: orders.maximumSpend.credits),
            Fact(id: "cash", label: "Keep cash", value: orders.cashReserve.credits),
            Fact(id: "fuel", label: "Keep fuel", value: "\(orders.fuelReserve) on arrival"),
            Fact(id: "net", label: "Minimum net", value: orders.minimumNet.credits + " a flight"),
            Fact(id: "wait", label: "Wait for work", value: OrderTotalsText.count(orders.waitDays, "day")),
            Fact(id: "service", label: "Service", value: orders.service ? "Below \(ShipWear.reserve)%" : "Off"),
            Fact(id: "goal", label: "Pause at", value: orders.stopAtCash?.credits ?? "No cash goal"),
        ]
    }

    /// The terms a replace would change, as they are saved and as the draft
    /// has them. Empty when the draft matches.
    static func changes(from old: StandingOrders, to new: StandingOrders, catalog: GameCatalog) -> [(label: String, was: String, now: String)] {
        var rows: [(String, String, String)] = []
        let oldRoute = route(old, catalog: catalog), newRoute = route(new, catalog: catalog)
        if oldRoute != newRoute { rows.append(("Route", oldRoute, newRoute)) }
        for (before, after) in zip(facts(old), facts(new)) where before.value != after.value {
            rows.append((before.label, before.value, after.value))
        }
        return rows.map { (label: $0.0, was: $0.1, now: $0.2) }
    }

    /// Option labels the draft drops and adds, each in its own order. A
    /// label in both, as many times as in both, is unchanged; a changed
    /// allowance reads as its old label removed and its new one added.
    static func optionChanges(was: [String], now: [String]) -> (removed: [String], added: [String]) {
        var added = now
        var removed: [String] = []
        for label in was {
            if let match = added.firstIndex(of: label) { added.remove(at: match) } else { removed.append(label) }
        }
        return (removed, added)
    }

    /// One line of a replace review.
    struct ReviewRow: Equatable, Identifiable {
        let id: String
        let label: String
        let text: String
        var warning = false
    }

    /// The review a replace shows: the saved terms as loaded at `port`
    /// against the draft, each read through the desk's option labels.
    static func replaceReview(_ preset: StandingPreset, with draft: StandingOrders, port: StationID,
                              permissions: (StandingOrders) -> [String], catalog: GameCatalog) -> [ReviewRow] {
        let saved = preset.orders.starting(at: port) ?? preset.orders
        return review(from: saved, to: draft, options: permissions(saved), permissions(draft), catalog: catalog)
    }

    /// What replacing `old` with `new` changes: every listed term, then
    /// every option removed and added, by the desk's own labels for each.
    /// Says the draft matches only when the terms are identical.
    static func review(from old: StandingOrders, to new: StandingOrders, options was: [String], _ now: [String],
                       catalog: GameCatalog) -> [ReviewRow] {
        var rows = changes(from: old, to: new, catalog: catalog).enumerated().map { index, change in
            ReviewRow(id: "strategies.replace.change.\(index)", label: change.label, text: "\(change.was) → \(change.now)")
        }
        let options = optionChanges(was: was, now: now)
        rows += options.removed.enumerated().map { index, label in
            ReviewRow(id: "strategies.replace.option.removed.\(index)", label: "Removes", text: label, warning: true)
        }
        rows += options.added.enumerated().map { index, label in
            ReviewRow(id: "strategies.replace.option.added.\(index)", label: "Adds", text: label)
        }
        if !was.isEmpty && now.isEmpty {
            rows.append(ReviewRow(id: "strategies.replace.options.none", label: "Options",
                                  text: "None in the draft. Every saved option is removed.", warning: true))
        }
        if rows.isEmpty {
            rows.append(old == new
                ? ReviewRow(id: "strategies.replace.same", label: "Terms", text: "The draft matches these terms and options.")
                : ReviewRow(id: "strategies.replace.other", label: "Other terms",
                            text: "The draft differs in terms not listed here. Replacing saves the draft exactly.", warning: true))
        }
        return rows
    }
}

// MARK: Library

/// Saved standing orders for this career, drawn where the Standing desk's
/// columns go. Back and Load hand control to the desk; the library never
/// approves or changes running orders.
struct StandingStrategyLibrary: View {
    let store: GameStore
    /// The desk's terms as they stand, for saving or replacing.
    let draft: StandingOrders
    /// Where the captain is docked: loaded terms leave here first.
    let port: StationID
    let narrow: Bool
    /// The desk's labels for what terms authorize, shown with them.
    let permissions: (StandingOrders) -> [String]
    /// Receives whole saved terms, rotated to leave `port`, as a draft only.
    let load: (StandingOrders) -> Void
    let cancel: () -> Void
    /// The desk binds Escape to its own way back; set when it doesn't.
    var handlesEscape = false

    /// The strategy under review, exactly as last reviewed.
    @State private var seen: StandingPreset?
    @State private var name = ""
    @State private var note: Note?
    @State private var change: StrategyChange?
    /// Counts choices that bring the review into view on a narrow desk.
    @State private var reveal = 0
    @FocusState private var focus: Focus?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize

    private enum Focus: Hashable { case name, row(Int) }

    /// The last result, kept until the next action or dismissed.
    struct Note: Equatable {
        let accepted: Bool
        let title: String
        let message: String
    }

    init(store: GameStore, draft: StandingOrders, port: StationID, narrow: Bool,
         permissions: @escaping (StandingOrders) -> [String], load: @escaping (StandingOrders) -> Void,
         cancel: @escaping () -> Void, handlesEscape: Bool = false) {
        self.store = store
        self.draft = draft
        self.port = port
        self.narrow = narrow
        self.permissions = permissions
        self.load = load
        self.cancel = cancel
        self.handlesEscape = handlesEscape
        _seen = State(initialValue: store.state.standingPresets.first)
    }

    private var state: GameState { store.state }
    private var catalog: GameCatalog { store.catalog }
    private var presets: [StandingPreset] { state.standingPresets }
    private var firm: Bool { contrast == .increased }

    var body: some View {
        StrategyColumns(narrow: narrow, reveal: reveal) { columns } right: { inspector }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("strategies.library")
        .gameDialog(item: $change) { request in dialog(request) }
    }

    private var columns: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if let note { banner(note) }
            draftCard
            library
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                BackKey(destination: "Standing", handlesEscape: handlesEscape, action: cancel)
                    .accessibilityIdentifier("strategies.back")
                Spacer(minLength: 6)
                InstrumentLabel("\(presets.count) of \(StandingPreset.limit) saved",
                                tone: presets.count >= StandingPreset.limit ? PortPalette.warning : PortPalette.secondaryInk)
                    .accessibilityIdentifier("strategies.count")
            }
            VStack(alignment: .leading, spacing: 4) {
                InstrumentLabel("Strategy library", tone: PortPalette.keyLight)
                Text("Saved standing orders").font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("Load copies a strategy into the Standing draft. Nothing is approved, bought or flown until you start it there, and running orders keep their terms.")
                    .orderHint()
            }
        }
    }

    private func banner(_ note: Note) -> some View {
        let tint = note.accepted ? PortPalette.good : PortPalette.warning
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: note.accepted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(tint).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text((note.accepted ? "" : "Refused · ") + note.title).font(.system(size: 14, weight: .bold))
                    .foregroundStyle(note.accepted ? PortPalette.ink : PortPalette.warning)
                Text(note.message).font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("strategies.feedback")
            Button { self.note = nil } label: {
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .accessibilityLabel("Dismiss notice")
            .accessibilityIdentifier("strategies.feedback.dismiss")
            .consoleHelp("Dismiss this notice. It changes nothing.")
        }
        .padding(.leading, 11).padding(.vertical, 6)
        .background(tint.opacity(0.11), in: ClippedPlate(cut: 6))
        .overlay { ClippedPlate(cut: 6).stroke(tint.opacity(firm ? 0.9 : 0.55), lineWidth: firm ? 2 : 1) }
        .transition(reduced ? .opacity : .opacity.combined(with: .move(edge: .top)))
    }

    // MARK: Draft

    private var draftCard: some View {
        let check = StrategyName.check(name, among: presets)
        let full = presets.count >= StandingPreset.limit
        let typed = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let canSave = !full && typed && (try? check.get()) != nil
        let twin = presets.first { $0.orders.starting(at: port) == draft }
        return VStack(alignment: .leading, spacing: 12) {
            InstrumentLabel("Current draft", tone: PortPalette.instrumentBlue)
            HStack(alignment: .center, spacing: 12) {
                WorldBadge(port: port, catalog: catalog, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(StrategyText.route(draft, catalog: catalog)).font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(StrategyText.kind(draft)) · \(draft.work.title) · \(draft.pace.title)").orderHint()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("strategies.draft.route")
            summary(draft, key: "strategies.draft")
            options(draft, title: "Options", key: "strategies.draft.permissions")
            if let twin {
                Label("Same terms as “\(twin.name)”.", systemImage: "equal.circle")
                    .orderHint().accessibilityIdentifier("strategies.draft.match")
            }
            DockRule()
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    InstrumentLabel("Save as")
                    Spacer(minLength: 4)
                    let length = StrategyName.length(name)
                    Text("\(length)/\(StandingPreset.nameLength)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(length > StandingPreset.nameLength ? PortPalette.warning : PortPalette.secondaryInk)
                        .accessibilityLabel("\(length) of \(StandingPreset.nameLength) characters")
                }
                // One field in either arrangement, so typing or a resize
                // never rebuilds it and takes its focus.
                let stacked = narrow || typeSize >= .xxLarge
                let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    nameField(canSave: canSave)
                    saveKey(enabled: canSave, full: full, typed: typed).fixedSize(horizontal: !stacked, vertical: false)
                }
                if full {
                    Text("The library holds \(StandingPreset.limit). Delete one, or select one and replace it with this draft.")
                        .font(.callout).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("strategies.save.full")
                } else if typed, case .failure(let refusal) = check {
                    Label(refusal.message, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("strategies.name.issue")
                } else {
                    Text("Saves a named copy. A name already in the library is never overwritten.").orderHint()
                }
            }
        }
        .padding(14)
        .background(PortPalette.deepSteel.opacity(0.6), in: ClippedPlate(cut: 9))
        .overlay { ClippedPlate(cut: 9).stroke(firm ? PortPalette.secondaryInk : PortPalette.seam, lineWidth: firm ? 2 : 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("strategies.draft")
    }

    private func nameField(canSave: Bool) -> some View {
        TextField("Strategy name", text: $name, prompt: Text("Name this strategy"))
            .textFieldStyle(.plain)
            .font(.system(size: 15, weight: .semibold))
            .focused($focus, equals: .name)
            .padding(.horizontal, 10)
            .frame(minWidth: 0, idealWidth: 160, maxWidth: .infinity, minHeight: 40)
            .instrumentWell(focused: focus == .name)
            // The line under the field already says why a name can't be saved.
            .onSubmit { if canSave { save() } }
            .accessibilityLabel("Strategy name")
            .accessibilityIdentifier("strategies.name")
            .consoleHelp("Up to \(StandingPreset.nameLength) characters, including a letter or number. Return saves.")
    }

    private func saveKey(enabled: Bool, full: Bool, typed: Bool) -> some View {
        Button(action: save) {
            Label("Save draft", systemImage: "square.and.arrow.down").padding(.horizontal, 6)
        }
        .buttonStyle(StationKeyStyle(primary: enabled, height: 40))
        .disabled(!enabled)
        .accessibilityIdentifier("strategies.save")
        .consoleHelp(full ? "The library is full. Delete or replace a strategy first." :
                        !typed ? "Name the draft to save it." :
                        !enabled ? "Choose a name not already in the library." :
                        "Keep a named copy of this draft. Nothing is approved and running orders keep their terms.")
    }

    // MARK: List

    private var library: some View {
        VStack(alignment: .leading, spacing: 8) {
            InstrumentLabel("Saved strategies", tone: PortPalette.keyLight)
            if presets.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("No strategies yet").font(.headline)
                    Text("Name the draft above and save it. Up to \(StandingPreset.limit) strategies stay with this career.")
                        .orderHint()
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .instrumentWell(cut: 6)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("strategies.empty")
            } else {
                VStack(spacing: 6) {
                    ForEach(presets) { preset in row(preset) }
                }
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    step(press.key == .downArrow ? 1 : -1) ? .handled : .ignored
                }
                // Return on a focused row shows its review, as a click does.
                .onKeyPress(.return) {
                    guard case .row(let id)? = focus, let preset = presets.first(where: { $0.id == id }) else { return .ignored }
                    select(preset)
                    return .handled
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("strategies.list")
            }
        }
    }

    private func row(_ preset: StandingPreset) -> some View {
        let active = seen?.id == preset.id
        let fit = StrategyFit(preset.orders, port: port, state: state, catalog: catalog, checkApproval: false)
        let shown = fit.orders ?? preset.orders
        let status: (text: String, icon: String, tint: Color) =
            !fit.loadable ? ("Off route", "arrow.triangle.branch", PortPalette.warning) :
            !fit.cautions.isEmpty ? ("Check", "exclamationmark.triangle.fill", PortPalette.warning) :
            ("Fits", "checkmark.circle.fill", PortPalette.good)
        let plate = ClippedPlate(cut: 5)
        return Button { select(preset) } label: {
            HStack(alignment: .center, spacing: 11) {
                WorldBadge(port: shown.home, catalog: catalog, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(PortPalette.ink)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Text(StrategyText.route(shown, catalog: catalog) + " · " + shown.work.title)
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    Image(systemName: status.icon).font(.system(size: 12, weight: .bold))
                    Text(status.text).font(.system(size: 12, weight: .bold, design: .monospaced))
                }
                .foregroundStyle(status.tint)
                .fixedSize()
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .background {
                plate.fill(LinearGradient(colors: active ? [PortPalette.selected, PortPalette.keyBase] :
                                            [PortPalette.keyBase.opacity(0.7), PortPalette.deepSteel.opacity(0.7)],
                                          startPoint: .top, endPoint: .bottom))
            }
            .overlay(alignment: .leading) {
                if active {
                    Rectangle().fill(PortPalette.brass).frame(width: firm ? 4 : 3).padding(.vertical, 7)
                        .shadow(color: firm ? .clear : PortPalette.brass.opacity(0.6), radius: 2)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                plate.stroke(active ? PortPalette.brass.opacity(firm ? 1 : 0.55) : firm ? PortPalette.secondaryInk : PortPalette.seam,
                             lineWidth: firm || active ? 1.5 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .focused($focus, equals: .row(preset.id))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(preset.name)
        .accessibilityValue("\(StrategyText.route(shown, catalog: catalog)), \(shown.work.title), \(status.text)")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("strategies.row.\(preset.id)")
        .consoleHelp("Inspect “\(preset.name)”. Nothing loads until you press Load.")
        .animation(reduced ? nil : .easeOut(duration: 0.12), value: active)
    }

    // MARK: Inspector

    @ViewBuilder private var inspector: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let seen {
                if let live = state.standingPreset(id: seen.id) {
                    if live != seen { changed(live) }
                    details(live, current: live == seen)
                } else {
                    deleted(seen)
                }
            } else {
                unselected
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("strategies.inspector")
    }

    private var unselected: some View {
        VStack(alignment: .leading, spacing: 8) {
            InstrumentLabel("Review", tone: PortPalette.instrumentBlue)
            Text(presets.isEmpty ? "Your strategies appear here" : "Choose a strategy").font(.title3.bold())
            Text(presets.isEmpty
                 ? "Each one keeps a route, work, pace, limits, reserves and stops exactly as saved, ready to load at any port on its route."
                 : "Select a saved strategy to read its terms, check it against this berth and hull, and load it into the draft.")
                .orderHint()
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("strategies.inspector.empty")
    }

    private func deleted(_ shown: StandingPreset) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("“\(shown.name)” is no longer saved", systemImage: "trash.slash").font(.headline)
                .foregroundStyle(PortPalette.warning)
            Text("It was deleted, here or in another window. Nothing was loaded or changed.").orderHint()
            Button("Clear selection") { seen = nil }
                .buttonStyle(StationKeyStyle(height: 40, expand: false))
                .accessibilityIdentifier("strategies.deleted.clear")
                .consoleHelp("Return to the list.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("strategies.deleted")
    }

    private func changed(_ live: StandingPreset) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(PortPalette.warning).padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Changed in another window").font(.system(size: 14, weight: .bold)).foregroundStyle(PortPalette.warning)
                Text("“\(live.name)” was saved again at \(GameTimeText.stamp(live.saved)). These are its new terms. Review them before you load, replace or delete it.")
                    .font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                Button("I’ve reviewed the new version") { seen = live }
                    .buttonStyle(StationKeyStyle(height: 36, expand: false))
                    .accessibilityIdentifier("strategies.changed.review")
                    .consoleHelp("Use the version shown now. Nothing is loaded or saved.")
            }
        }
        .padding(11)
        .background(PortPalette.warning.opacity(0.1), in: ClippedPlate(cut: 6))
        .overlay { ClippedPlate(cut: 6).stroke(PortPalette.warning.opacity(firm ? 0.9 : 0.5), lineWidth: firm ? 2 : 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("strategies.changed")
    }

    private func details(_ preset: StandingPreset, current: Bool) -> some View {
        let fit = StrategyFit(preset.orders, port: port, state: state, catalog: catalog)
        let shown = fit.orders ?? preset.orders
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 13) {
                WorldBadge(port: shown.home, catalog: catalog, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel(StrategyText.kind(shown), tone: PortPalette.instrumentBlue)
                    Text(preset.name).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("strategies.inspector.name")
                    Text("Saved \(GameTimeText.stamp(preset.saved))" +
                         (shown.home == preset.orders.home ? "" : " at \(catalog.portName(preset.orders.home))"))
                        .orderHint()
                }
            }
            StrategyRouteStrip(orders: shown, catalog: catalog, here: fit.loadable ? port : nil)
                .accessibilityIdentifier("strategies.inspector.route")
            StrategyTermGrid(orders: shown, narrow: narrow)
                .accessibilityIdentifier("strategies.inspector.terms")
            options(shown, title: "Saved options", key: "strategies.inspector.permissions")
            verdict(fit)
            actions(preset, fit: fit, current: current)
        }
    }

    @ViewBuilder private func verdict(_ fit: StrategyFit) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let route = fit.offRoute {
                Label(StrategyFit.offRouteText(route, port: port, catalog: catalog), systemImage: "arrow.triangle.branch")
                    .accessibilityIdentifier("strategies.offRoute")
            }
            ForEach(Array(fit.cautions.enumerated()), id: \.offset) { index, caution in
                Label(caution, systemImage: "exclamationmark.triangle")
                    .accessibilityIdentifier("strategies.caution.\(index)")
            }
            if let approval = fit.approval {
                Label("Approval check: " + approval, systemImage: "exclamationmark.triangle")
                    .accessibilityIdentifier("strategies.approval")
            }
        }
        .font(.callout).foregroundStyle(PortPalette.warning)
        .fixedSize(horizontal: false, vertical: true)
        if fit.loadable {
            Text(fit.clear
                 ? "Fits this berth and hull today. The desk prices it from the live board before you approve."
                 : "You can load these terms to edit them. The desk checks them again before anything is approved.")
                .orderHint()
                .accessibilityIdentifier("strategies.verdict")
        }
    }

    private func actions(_ preset: StandingPreset, fit: StrategyFit, current: Bool) -> some View {
        let same = fit.orders == draft
        let review = current ? nil : "Review the new version first."
        let loadHelp = review ?? (fit.loadable
            ? "Copy these terms into the Standing draft, leaving \(catalog.portName(port)) first. Nothing is approved."
            : "This route doesn’t call here, so it can’t be loaded at this berth.")
        let replaceHelp = review ?? (same ? "The draft already has these terms."
            : "Overwrite “\(preset.name)” with the current draft, after you confirm. Its old terms can’t be restored.")
        return VStack(alignment: .leading, spacing: 8) {
            Button { loadShown(preset) } label: {
                Label(fit.clear ? "Load into draft" : "Load to edit", systemImage: "tray.and.arrow.down.fill")
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 47))
            .disabled(!current || !fit.loadable)
            .accessibilityIdentifier("strategies.load")
            .consoleHelp(loadHelp)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { replaceKey(preset, same: same, current: current, help: replaceHelp); deleteKey(preset, current: current) }
                VStack(spacing: 8) { replaceKey(preset, same: same, current: current, help: replaceHelp); deleteKey(preset, current: current) }
            }
            Text("Replace and Delete ask first and act only on the version shown.").orderHint()
        }
    }

    private func replaceKey(_ preset: StandingPreset, same: Bool, current: Bool, help: String) -> some View {
        Button { ask(.replace, preset) } label: { Label("Replace with draft", systemImage: "arrow.triangle.2.circlepath") }
            .buttonStyle(StationKeyStyle(height: 42))
            .disabled(!current || same)
            .accessibilityIdentifier("strategies.replace")
            .consoleHelp(help)
    }

    private func deleteKey(_ preset: StandingPreset, current: Bool) -> some View {
        Button { ask(.delete, preset) } label: { Label("Delete…", systemImage: "trash") }
            .buttonStyle(StationKeyStyle(height: 42))
            .disabled(!current)
            .accessibilityIdentifier("strategies.delete")
            .consoleHelp(current ? "Delete “\(preset.name)” after you confirm. Running orders keep their terms." : "Review the new version first.")
    }

    // MARK: Shared pieces

    /// Flights, spend, reserves and floor in one line.
    private func summary(_ orders: StandingOrders, key: String) -> some View {
        let parts = [OrderTotalsText.count(orders.trips, "flight"), "cap \(orders.maximumSpend.credits)",
                     "keep \(orders.cashReserve.credits)", "fuel \(orders.fuelReserve)", "net ≥ \(orders.minimumNet.credits)"]
            + (orders.service ? ["service"] : []) + (orders.stopAtCash.map { ["pause at \($0.credits)"] } ?? [])
        return Text(parts.joined(separator: " · "))
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .foregroundStyle(PortPalette.ink.opacity(firm ? 1 : 0.88))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(key + ".terms")
    }

    /// The desk's labels for the options these terms set. Options, not
    /// authority: nothing here is approved until the desk approves it.
    @ViewBuilder private func options(_ orders: StandingOrders, title: String, key: String) -> some View {
        let labels = permissions(orders)
        if !labels.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                InstrumentLabel(title)
                ForEach(Array(labels.enumerated()), id: \.offset) { _, label in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: "smallcircle.filled.circle").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(PortPalette.instrumentBlue).accessibilityHidden(true)
                        Text(label).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(key)
        }
    }

    // MARK: Decisions

    private func dialog(_ request: StrategyChange) -> GameDialog {
        let department = "Strategies · \(catalog.portName(port))"
        guard request.isCurrent(in: state) else {
            let gone = state.standingPreset(id: request.preset.id) == nil
            return .notice(gone ? "“\(request.preset.name)” is gone" : "“\(request.preset.name)” changed",
                           department: department,
                           message: gone
                            ? "It was deleted in another window, so this prompt changes nothing."
                            : "It was saved again in another window, so this prompt changes nothing. Review the new version and ask again if you still want to.",
                           refusal: true, acknowledge: "Back to strategies", id: "strategies.change.stale")
        }
        let preset = request.preset
        let shown = preset.orders.starting(at: port) ?? preset.orders
        let reading = "\(presets.count) of \(StandingPreset.limit) saved"
        switch request.kind {
        case .delete:
            return GameDialog("Delete “\(preset.name)”?", department: department, reading: reading,
                              message: "Only this saved copy goes. Running orders, the Standing draft and your other strategies keep their terms.",
                              width: 600, identifier: "strategies.delete.dialog",
                              actions: [
                                  GameDialogAction("Delete “\(preset.name)”", id: "strategies.delete.confirm", role: .destructive,
                                                   help: "Remove this strategy from the library. It can’t be restored.") { commit(request) },
                              ],
                              cancel: GameDialogCancel("Keep it", id: "strategies.delete.keep"))
                .emblem { WorldBadge(port: shown.home, catalog: catalog, size: 64) }
                .details {
                    DecisionRows(rows: [
                        DecisionRow("Route", StrategyText.route(shown, catalog: catalog), id: "strategies.delete.route"),
                        DecisionRow("Work", "\(shown.work.title) · \(OrderTotalsText.count(shown.trips, "flight"))", id: "strategies.delete.work"),
                        DecisionRow("Saved", GameTimeText.stamp(preset.saved), id: "strategies.delete.saved"),
                        DecisionRow("Can’t undo", "A deleted strategy can’t be restored.", tone: .warning, id: "strategies.delete.final"),
                    ])
                }
        case .replace:
            // The desk's own option labels for both, so a change only an
            // option shows is never read as a match.
            var rows = StrategyText.replaceReview(preset, with: request.draft, port: port, permissions: permissions, catalog: catalog)
                .map { DecisionRow($0.label, $0.text, tone: $0.warning ? .warning : .plain, id: $0.id) }
            rows.append(DecisionRow("Can’t undo", "The saved terms are overwritten. The name stays “\(preset.name)”.",
                                    tone: .warning, id: "strategies.replace.final"))
            return GameDialog("Replace “\(preset.name)” with the current draft?", department: department, reading: reading,
                              message: "Nothing is approved. Running orders keep their terms, and the draft stays as it is.",
                              width: 640, identifier: "strategies.replace.dialog",
                              actions: [
                                  GameDialogAction("Replace “\(preset.name)”", id: "strategies.replace.confirm", role: .destructive,
                                                   help: "Overwrite this version with the draft. The old terms can’t be restored.") { commit(request) },
                              ],
                              cancel: GameDialogCancel("Keep saved terms", id: "strategies.replace.keep"))
                .emblem { WorldBadge(port: port, catalog: catalog, size: 64) }
                .details { DecisionRows(rows: rows) }
        }
    }

    // MARK: Actions

    private func select(_ preset: StandingPreset, reveal shows: Bool = true) {
        seen = preset
        if focus != .row(preset.id) { focus = .row(preset.id) }
        if narrow && shows { reveal &+= 1 }
    }

    /// Arrow keys move the selection along the list, held at either end.
    private func step(_ offset: Int) -> Bool {
        guard !presets.isEmpty else { return false }
        let index = seen.flatMap { shown in presets.firstIndex { $0.id == shown.id } }
        let next = index.map { min(presets.count - 1, max(0, $0 + offset)) } ?? 0
        guard next != index else { return true }
        // Stepping keeps the list in view; a click, Space or Return on a row shows its review.
        select(presets[next], reveal: false)
        return true
    }

    private func save() {
        switch StrategyLibraryActions.save(draft, name: name, in: store) {
        case .success(let version):
            let saved = state.standingPreset(id: version.id)
            seen = saved
            name = ""
            show(Note(accepted: true, title: "Saved “\(saved?.name ?? "strategy")”",
                      message: "A named copy of the draft. Nothing was approved, and running orders keep their terms."))
        case .failure(let refusal):
            show(Note(accepted: false, title: "Nothing saved", message: refusal.message))
        }
    }

    private func ask(_ kind: StrategyChange.Kind, _ preset: StandingPreset) {
        note = nil
        change = StrategyChange(kind: kind, preset: preset, draft: draft)
    }

    private func commit(_ request: StrategyChange) {
        switch request.kind {
        case .replace:
            switch StrategyLibraryActions.replace(request, in: store) {
            case .success(let version):
                seen = state.standingPreset(id: version.id)
                show(Note(accepted: true, title: "Replaced “\(request.preset.name)”",
                          message: "It now holds the draft’s terms. Nothing was approved, and running orders keep their terms."))
            case .failure(let refusal):
                show(Note(accepted: false, title: "Nothing replaced", message: refusal.message))
            }
        case .delete:
            switch StrategyLibraryActions.delete(request, in: store) {
            case .success:
                if seen?.id == request.preset.id { seen = nil }
                show(Note(accepted: true, title: "Deleted “\(request.preset.name)”",
                          message: "Running orders, the draft and your other strategies keep their terms."))
            case .failure(let refusal):
                show(Note(accepted: false, title: "Nothing deleted", message: refusal.message))
            }
        }
    }

    private func loadShown(_ preset: StandingPreset) {
        switch StrategyLibraryActions.load(preset, port: port, from: state, catalog: catalog) {
        case .success(let orders): load(orders)
        case .failure(let refusal): show(Note(accepted: false, title: "Nothing loaded", message: refusal.message))
        }
    }

    private func show(_ next: Note) {
        withAnimation(reduced ? nil : .easeOut(duration: 0.15)) { note = next }
        AccessibilityNotification.Announcement(next.title + ". " + next.message).post()
    }
}

// MARK: Columns

/// `OrderColumns`, able to bring its right column into view on a narrow
/// desk. The same tree at every width: crossing the width moves the
/// columns and switches which scroll view scrolls, so the name being
/// typed, focus and an open plate survive a resize. `ScrollViewProxy`
/// can't reach the desk's scroll view from inside a column, which sits in
/// a scroll view of its own, so the desk scrolls by its measured offset.
struct StrategyColumns<Left: View, Right: View>: View {
    let narrow: Bool
    /// Changing it scrolls a narrow desk to the seam above the right column.
    var reveal = 0
    @ViewBuilder let left: () -> Left
    @ViewBuilder let right: () -> Right
    @State private var heights: [CGFloat] = [0, 0]
    @State private var position = ScrollPosition(edge: .top)
    @Environment(\.isScrollEnabled) private var scrollEnabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    /// Between the columns on a narrow desk.
    static var spacing: CGFloat { 17 }

    /// Where a reveal scrolls a narrow desk: the seam between the columns,
    /// one spacing below the left column, so the review starts just under
    /// the top edge with the seam still showing what it follows.
    static func revealTop(leftHeight: CGFloat) -> CGFloat { leftHeight + spacing }

    var body: some View {
        GeometryReader { proxy in
            let pad: CGFloat = narrow ? 16 : proxy.size.width > 900 ? 20 : 14
            let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: Self.spacing)) : AnyLayout(HStackLayout(spacing: 0))
            // The desk scrolls only when narrow; on a wide desk it is held
            // to the window and each column scrolls instead.
            ScrollView(narrow ? .vertical : []) {
                layout {
                    column(0, left(), top: pad, bottom: narrow ? 0 : pad, pad: pad)
                        .frame(width: narrow ? nil : proxy.size.width * 0.426)
                    Rectangle().fill(PortPalette.seam)
                        .frame(width: narrow ? nil : 1, height: narrow ? 1 : nil)
                        .padding(.horizontal, narrow ? pad : 0)
                        .accessibilityHidden(true)
                    column(1, right(), top: narrow ? 0 : pad, bottom: pad, pad: pad)
                        .background(PortPalette.deepSteel.opacity(narrow ? 0 : 0.77))
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: narrow ? nil : proxy.size.height, alignment: .topLeading)
            }
            .scrollPosition($position)
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .onChange(of: reveal) {
            guard narrow else { return }
            let top = Self.revealTop(leftHeight: heights[0])
            withAnimation(reduced ? nil : .easeOut(duration: 0.2)) { position.scrollTo(y: top) }
        }
    }

    /// One column in its own scroll view. On a wide desk it scrolls; on a
    /// narrow one it stands at its full height and the desk scrolls it.
    private func column(_ index: Int, _ content: some View, top: CGFloat, bottom: CGFloat, pad: CGFloat) -> some View {
        ScrollView(.vertical) {
            content
                .padding(EdgeInsets(top: top, leading: pad, bottom: bottom, trailing: pad))
                .frame(maxWidth: .infinity, alignment: .topLeading)
                // Laid out at its natural height either way: measured here,
                // it sizes the column on the narrow desk and places a
                // reveal. Rounded up, so a fraction of a point never leaves
                // it a scroll range.
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: { heights[index] = $0 }
                // Only the column stops scrolling: a bounded box inside it
                // still scrolls as before.
                .environment(\.isScrollEnabled, scrollEnabled)
        }
        .environment(\.isScrollEnabled, scrollEnabled && !narrow)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: narrow ? heights[index] : nil)
        .frame(maxWidth: .infinity, maxHeight: narrow ? nil : .infinity, alignment: .topLeading)
    }
}

// MARK: Route and terms

/// The route in flying order with each port's own badge. A circuit ends
/// back home; open routing shows where it leaves from.
struct StrategyRouteStrip: View {
    let orders: StandingOrders
    let catalog: GameCatalog
    /// The berth, marked when it is on the route.
    var here: StationID?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            InstrumentLabel("Route · " + StrategyText.kind(orders))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { stops(down: false) }
                VStack(alignment: .leading, spacing: 4) { stops(down: true) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Route")
        .accessibilityValue(spoken)
    }

    @ViewBuilder private func stops(down: Bool) -> some View {
        let ports = orders.routePorts ?? [orders.home]
        ForEach(Array(ports.enumerated()), id: \.offset) { index, port in
            if index > 0 { link(down: down, both: orders.circuitStops == nil && orders.otherPort != nil) }
            stop(port)
        }
        if orders.circuitStops != nil {
            link(down: down, both: false)
            Label("back to \(catalog.portName(orders.home))", systemImage: "arrow.uturn.backward")
                .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk).fixedSize()
        } else if orders.otherPort == nil {
            link(down: down, both: false)
            Text("any profitable port").font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk).fixedSize()
        }
    }

    private func stop(_ port: StationID) -> some View {
        HStack(spacing: 6) {
            WorldBadge(port: port, catalog: catalog, size: 26)
            Text(catalog.portName(port)).font(.system(size: 14, weight: .semibold)).fixedSize()
        }
        .padding(.leading, 4).padding(.trailing, 9).padding(.vertical, 3)
        .background(port == here ? PortPalette.selected : PortPalette.keyBase.opacity(0.6), in: ClippedPlate(cut: 4))
        .overlay { ClippedPlate(cut: 4).stroke(port == here ? PortPalette.brass.opacity(0.7) : PortPalette.seam) }
    }

    private func link(down: Bool, both: Bool) -> some View {
        Image(systemName: both ? (down ? "arrow.up.arrow.down" : "arrow.left.arrow.right") : (down ? "arrow.down" : "arrow.right"))
            .font(.system(size: 11, weight: .bold)).foregroundStyle(PortPalette.keyLight)
            .padding(.leading, down ? 14 : 0)
    }

    private var spoken: String {
        let ports = (orders.routePorts ?? [orders.home]).map(catalog.portName)
        if orders.circuitStops != nil { return ports.joined(separator: ", then ") + ", then back to " + (ports.first ?? "") }
        if orders.otherPort != nil { return ports.joined(separator: " to ") + " and back" }
        return "Open routing from \(ports.first ?? ""), any profitable port"
    }
}

/// Every saved term as a labelled readout in a recessed well. Cells wrap
/// to more rows rather than clipping long values or larger text.
struct StrategyTermGrid: View {
    let orders: StandingOrders
    var narrow = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let minimum: CGFloat = typeSize.isAccessibilitySize ? 240 : narrow ? 150 : 140
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: 7, alignment: .topLeading)],
                  alignment: .leading, spacing: 7) {
            ForEach(StrategyText.facts(orders)) { fact in
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel(fact.label)
                    Text(fact.value).font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PortPalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 9).padding(.vertical, 7)
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .topLeading)
                .instrumentWell(cut: 4)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("strategies.term.\(fact.id)")
            }
        }
        // An identifier on the grid must not replace its cells' own.
        .accessibilityElement(children: .contain)
    }
}
