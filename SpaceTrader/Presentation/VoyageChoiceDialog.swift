import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

extension View {
    /// Ask the captain before a request moves, replaces or drops planned
    /// work. Cancelling keeps the current plan.
    func voyageChoice(_ choice: Binding<VoyageChoice?>, store: GameStore) -> some View {
        modifier(VoyageChoiceDialog(choice: choice, store: store))
    }
}

// MARK: - What an answer was given against

/// What a plan question or confirmation was shown against: the captain,
/// the boarded hull, where it is and the signed freight aboard. Captured
/// when the question is asked and checked again just before an answer is
/// applied, so an answer never lands on another captain's, hull's or
/// berth's state. The plan itself, and its revision, are checked when saved.
struct PlanWitness: Equatable {
    /// The career: its captain's license, when it was issued, its world.
    let captain: CaptainLicense?
    let issued: GameTime?
    let world: UInt64?
    let ship: ShipID?
    let port: StationID?
    let travelling: Bool
    let signed: [Consignment]

    @MainActor init(_ store: GameStore) {
        let state = store.state
        captain = state.captain?.license
        issued = state.captain?.issued
        world = state.worldSeed
        ship = state.player.activeShip
        port = state.player.currentStation
        travelling = state.isTravelling
        let ship = ship
        signed = state.consignments.filter { $0.ship == ship }
    }

    /// Nil while everything shown still holds; otherwise why nothing changes.
    @MainActor func refusal(_ store: GameStore) -> String? {
        let now = PlanWitness(store)
        if now.captain != captain || now.issued != issued || now.world != world { return "The captain changed since this was shown. Nothing changed." }
        if now.ship != ship { return "The boarded ship changed since this was shown. Nothing changed." }
        if now.port != port || now.travelling != travelling {
            return "The ship is no longer at the berth this was shown at. Nothing changed."
        }
        if now.signed != signed { return "Signed freight aboard changed since this was shown. Nothing changed. Check it again." }
        return nil
    }
}

/// Answering a plan question: the witness first, then the store's own
/// checks of ship, port, orders, board, plan and revision. Nothing is
/// saved unless every check holds.
enum PlanAnswer {
    @MainActor static func apply(_ asked: VoyageChoice, _ option: VoyageChoice.Option, witness: PlanWitness?,
                                 store: GameStore) -> GameStore.Resolution {
        if let why = witness?.refusal(store) { return .refused(why) }
        return store.resolveVoyage(asked, option)
    }
}

/// A refusal to acknowledge on its own plate.
struct PlanNotice: Equatable {
    let id = UUID()
    let department: String
    let text: String
}

// MARK: - The choice

private struct VoyageChoiceDialog: ViewModifier {
    @Binding var choice: VoyageChoice?
    let store: GameStore
    /// The state each question was asked against, by the choice's id.
    @State private var witness: (id: UUID, value: PlanWitness)?
    @State private var notice: PlanNotice?

    func body(content: Content) -> some View {
        content
            .gameDialog(item: $choice) { asked in
                VoyageChoicePlate.dialog(asked, store: store,
                                         witness: witness?.id == asked.id ? witness?.value : nil) { option in
                    answer(asked, option)
                }
            }
            .onChange(of: choice?.id, initial: true) {
                // A question this modifier asked again already carries the
                // state it was asked against; only a new one is witnessed here.
                guard witness?.id != choice?.id else { return }
                witness = choice.map { ($0.id, PlanWitness(store)) }
            }
            .gameDialog(item: $notice) { notice in
                .notice("Plan unchanged", department: notice.department, message: notice.text, refusal: true,
                        id: "plan.unchanged")
            }
    }

    /// Apply exactly the option on the plate, to exactly the plan it showed.
    /// The host has already closed it, so a follow-up question or a
    /// refusal is a fresh plate.
    private func answer(_ asked: VoyageChoice, _ option: VoyageChoice.Option) {
        let department = "Flight plan · \(store.catalog.portName(asked.port))"
        guard let held = witness?.id == asked.id ? witness?.value : nil else {
            // Never answered against unwitnessed state: ask again, now witnessed.
            witness = (asked.id, PlanWitness(store))
            choice = asked
            return
        }
        switch PlanAnswer.apply(asked, option, witness: held, store: store) {
        case .done: break
        case .ask(let next):
            // Witnessed as it is asked, not a frame later.
            witness = (next.id, PlanWitness(store))
            choice = next
        case .refused(let reason): notice = PlanNotice(department: department, text: reason)
        }
    }
}

/// A plan choice as an in-game decision: the request, the plan now and
/// each offered route side by side, with what it keeps and gives up.
@MainActor
enum VoyageChoicePlate {
    static func dialog(_ choice: VoyageChoice, store: GameStore, witness: PlanWitness?,
                       answer: @escaping @MainActor (VoyageChoice.Option) -> Void) -> GameDialog {
        let catalog = store.catalog
        let brief = VoyageChoiceText.brief(choice, catalog)
        let moved = moved(choice, store: store, witness: witness)
        if brief.refusal {
            return GameDialog(brief.title, department: brief.department, message: brief.lead.joined(separator: "\n"),
                              tone: .refusal, width: 520, identifier: "plan.choice",
                              cancel: GameDialogCancel(brief.keep, id: brief.keepID))
        }
        let actions = brief.options.map { option in
            // A stale plate's keys never plan what they name: say what they do.
            GameDialogAction(option.label, id: option.id, role: option.role,
                             help: moved ? "The plan, hold or berth changed since this was asked. This asks again, or changes nothing."
                                : VoyageChoiceText.help(option, catalog)) {
                answer(option.option)
            }
        }
        // Wide enough for a row of long keys and two routes at a glance.
        return GameDialog(brief.title, department: brief.department, reading: VoyageChoiceText.planReading,
                          message: ([brief.request].compactMap { $0 } + brief.lead).joined(separator: "\n"),
                          width: brief.options.count > 1 ? 1_000 : 760, identifier: "plan.choice", actions: actions,
                          cancel: GameDialogCancel(brief.keep, id: brief.keepID))
            .emblem { PlanSubject(request: choice.request, target: choice.target, catalog: catalog) }
            .details {
                VoyageChoiceDetails(brief: brief, held: choice.held, signed: (witness ?? PlanWitness(store)).signed, moved: moved,
                                    catalog: catalog)
            }
    }
}

extension VoyageChoicePlate {
    /// The plate keeps showing the plan it asked about. If the live plan,
    /// hold, hull, captain, berth or signed freight moved on, it says so:
    /// any key then asks again or refuses, and never applies to the newer
    /// state.
    static func moved(_ choice: VoyageChoice, store: GameStore, witness: PlanWitness?) -> Bool {
        store.state.player.activeShip != choice.ship
            || (store.state.voyagePlan(for: choice.ship)?.revision ?? 0) != choice.current.revision
            || (store.state.voyagePlan(for: choice.ship)?.itinerary ?? VoyageItinerary(origin: choice.current.origin))
                != choice.current.itinerary
            || (store.state.player.ownedShips[choice.ship]?.freeCargo ?? [:]) != choice.held
            || (witness.map { $0 != PlanWitness(store) } ?? false)
    }
}

/// The plate's body: the request, what's aboard, the plan now, each
/// option and what isn't offered.
private struct VoyageChoiceDetails: View {
    let brief: VoyageChoiceBrief
    let held: [CommodityID: Int]
    let signed: [Consignment]
    let moved: Bool
    let catalog: GameCatalog

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if moved { PlanMovedBanner() }
            AboardReadout(held: held, signed: signed, catalog: catalog)
            RouteCard(title: "Now · " + brief.keep, subtitle: "Current itinerary", route: brief.now,
                      against: nil, role: nil, catalog: catalog)
                .accessibilityIdentifier("plan.choice.now")
            ForEach(brief.options) { option in
                RouteCard(title: option.label, subtitle: nil, route: option.route, against: brief.now, role: option.role,
                          catalog: catalog, drops: option.drops, changes: option.changes, signed: option.signed,
                          keeps: option.keeps)
                    .accessibilityIdentifier(option.id + ".card")
            }
            ForEach(Array(brief.unoffered.enumerated()), id: \.offset) { PlateLine(.unoffered, $0.element) }
            PlateLine(.stays, brief.closing)
        }
    }
}

// MARK: - Shared plate parts

/// The live plan or hull changed while the plate was open.
struct PlanMovedBanner: View {
    var text = "The plan, hold or berth changed since this was asked, here or in another window. No answer here applies to it: a key asks again or changes nothing."

    var body: some View {
        PlateLine(.signed, text)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay { ClippedPlate(cut: 5).stroke(PortPalette.warning.opacity(0.6), lineWidth: 1) }
            .accessibilityIdentifier("plan.dialog.moved")
    }
}

/// A labelled field: an instrument caption over its value.
struct PlateField<Value: View>: View {
    let label: String
    @ViewBuilder let value: () -> Value

    init(_ label: String, @ViewBuilder value: @escaping () -> Value) {
        self.label = label
        self.value = value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            InstrumentLabel(label)
            value().font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Free cargo and signed freight aboard as the question was asked.
struct AboardReadout: View {
    let held: [CommodityID: Int]
    let signed: [Consignment]
    let catalog: GameCatalog

    var body: some View {
        let free = held.filter { $0.value > 0 }.sorted { catalog.good($0.key) < catalog.good($1.key) }
        PlateFlow(spacing: 10, rowSpacing: 4) {
                InstrumentLabel("Aboard")
                if free.isEmpty && signed.isEmpty {
                    Text("Hold empty").foregroundStyle(PortPalette.secondaryInk)
                }
                ForEach(free, id: \.key) { item, count in
                    HStack(spacing: 4) {
                        CommodityIcon(id: item, size: 16)
                        Text("\(count) × \(catalog.good(item).lowercased())").foregroundStyle(PortPalette.ink)
                    }
                }
                ForEach(signed) { lot in
                    HStack(spacing: 4) {
                        ManifestIcon(item: lot.basis.commodity, mark: "lock.fill", tone: PortPalette.keyLight)
                            .scaleEffect(0.66).frame(width: 20, height: 20)
                        Text("\(lot.basis.quantity) × \(catalog.good(lot.basis.commodity).lowercased()) signed for \(catalog.portName(lot.destination))")
                            .foregroundStyle(PortPalette.keyLight)
                    }
                }
                if signed.isEmpty && !free.isEmpty {
                    Text("nothing signed yet").foregroundStyle(PortPalette.secondaryInk)
                }
        }
        .font(.system(size: 13))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("plan.dialog.aboard")
    }
}

/// What a plate line says about its subject, in a mark as well as color.
enum PlateLineKind {
    case drop, change, signed, keeps, stays, unoffered, note

    var symbol: String {
        switch self {
        case .drop: "minus.circle.fill"
        case .change: "arrow.triangle.swap"
        case .signed: "exclamationmark.triangle.fill"
        case .keeps: "checkmark.circle.fill"
        case .stays: "lock.fill"
        case .unoffered: "nosign"
        case .note: "info.circle"
        }
    }

    var tone: Color {
        switch self {
        case .drop, .signed: PortPalette.warning
        case .change: PortPalette.brass
        case .keeps: PortPalette.good
        case .stays: PortPalette.keyLight
        case .unoffered, .note: PortPalette.secondaryInk
        }
    }

    /// Spoken before the line, since the mark is hidden.
    var spoken: String {
        switch self {
        case .drop: "Gives up"
        case .change: "Changes"
        case .signed: "Warning"
        case .keeps: "Keeps"
        case .stays: "Stays"
        case .unoffered: "Not offered"
        case .note: "Note"
        }
    }
}

struct PlateLine: View {
    let kind: PlateLineKind
    let text: String
    @Environment(\.colorSchemeContrast) private var contrast

    init(_ kind: PlateLineKind, _ text: String) {
        self.kind = kind
        self.text = text
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: kind.symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(kind.tone)
                .frame(width: 14).accessibilityHidden(true)
            Text(text)
                .font(.system(size: 13, weight: kind == .drop || kind == .signed ? .medium : .regular))
                .foregroundStyle(kind == .unoffered && contrast != .increased ? PortPalette.secondaryInk
                                 : kind == .drop || kind == .signed ? PortPalette.warning : PortPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(kind.spoken): \(text)")
    }
}

/// The subject of a request beside the title: the party, the goods or the
/// port, in the game's own art.
struct PlanSubject: View {
    let request: PlannerIntent
    let target: StationID
    let catalog: GameCatalog

    var body: some View {
        Group {
            if let cabin = request.cabin, let lead = cabin.parties.first {
                ZStack(alignment: .bottomTrailing) {
                    PartyPortrait(party: lead, side: 72)
                    if cabin.parties.count > 1 {
                        Text("+\(cabin.parties.count - 1)").font(.system(size: 11, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 4).background(PortPalette.deepSteel, in: Capsule())
                            .foregroundStyle(PortPalette.ink).offset(x: 4, y: 4)
                    }
                }
            } else if let item = request.job?.commodity ?? request.purchase?.commodity ?? request.sale?.units?.lines.first?.item {
                CommodityIcon(id: item, size: 52)
                    .frame(width: 72, height: 72)
                    .background(PortPalette.deepSteel, in: ClippedPlate(cut: 6))
                    .overlay(ClippedPlate(cut: 6).stroke(PortPalette.seam))
            } else {
                WorldBadge(port: target, catalog: catalog, size: 60)
                    .frame(width: 72, height: 72)
            }
        }
        .accessibilityHidden(true)
    }
}

/// A route and what happens on it, as one card: the stops on a line, then
/// a row for each stop that is new or changed, then what the route gives
/// up, moves or keeps.
struct RouteCard: View {
    let title: String
    let subtitle: String?
    let route: RouteSketch
    /// The plan now. Stops that match it are only drawn on the line.
    let against: RouteSketch?
    /// The key this card explains, for its rim; nil for the plan now.
    let role: GameDialogAction.Role?
    let catalog: GameCatalog
    var drops: [String] = []
    var changes: [String] = []
    var signed: [String] = []
    var keeps: [String] = []
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let rim: Color = switch role {
        case .destructive?: PortPalette.warning.opacity(0.7)
        case .primary?: PortPalette.keyLight.opacity(0.7)
        default: contrast == .increased ? PortPalette.secondaryInk : PortPalette.seam
        }
        let rows = route.changedStops(from: against)
        // An option that gives nothing up says so once, on its title row;
        // one that gives up some work names what it keeps.
        let whole = against != nil && drops.isEmpty && signed.isEmpty && route.dropped.isEmpty && !keeps.isEmpty
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if role == .destructive {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(PortPalette.warning).accessibilityHidden(true)
                }
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(0.6)
                    .foregroundStyle(role == .destructive ? PortPalette.warning : role == nil ? PortPalette.secondaryInk : PortPalette.keyLight)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Spacer(minLength: 6)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(PortPalette.secondaryInk).lineLimit(1)
                        .layoutPriority(-1)
                } else if whole {
                    Spacer(minLength: 6)
                    Label("Keeps all planned work", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(PortPalette.good)
                        .lineLimit(1).fixedSize()
                        .accessibilityIdentifier("plan.dialog.keepsAll")
                }
            }
            RouteLine(route: route, catalog: catalog)
            if !rows.isEmpty {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 4) {
                    ForEach(rows, id: \.self) { index in
                        GridRow {
                            Text(catalog.portName(route.stops[index].port).uppercased())
                                .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.5)
                                .foregroundStyle(route.stops[index].added ? PortPalette.brass : PortPalette.secondaryInk)
                                .lineLimit(1).fixedSize()
                                .gridColumnAlignment(.leading)
                            VStack(alignment: .leading, spacing: 3) {
                                let facts = route.facts(at: index)
                                if facts.isEmpty {
                                    Text("No work · stop only").font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                                }
                                ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                                    FactLine(fact: fact, catalog: catalog)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            ForEach(Array(drops.enumerated()), id: \.offset) { PlateLine(.drop, "Drops " + $0.element) }
            ForEach(Array(signed.enumerated()), id: \.offset) { PlateLine(.signed, $0.element) }
            ForEach(Array(changes.enumerated()), id: \.offset) { PlateLine(.change, $0.element) }
            if !keeps.isEmpty && !whole { PlateLine(.keeps, "Keeps " + VoyageChoiceText.joinedNames(keeps)) }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PortPalette.deepSteel.opacity(0.7), in: ClippedPlate(cut: 6))
        .overlay { ClippedPlate(cut: 6).stroke(rim, lineWidth: role == nil ? 1 : 1.5).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// One fact on a stop, with the party's face or the good's icon.
private struct FactLine: View {
    let fact: RouteSketch.Fact
    let catalog: GameCatalog

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            switch fact {
            case .leaves(let cabin):
                if let lead = cabin.parties.first { PartyPortrait(party: lead, side: 18) }
            case .delivers(let job), .rides(let job):
                CommodityIcon(id: job.commodity, size: 16)
            case .buys(let buy, _):
                CommodityIcon(id: buy.item, size: 16)
            case .sells:
                Image(systemName: "tag").font(.system(size: 11)).frame(width: 16).accessibilityHidden(true)
            }
            Text(VoyageChoiceText.fact(fact, catalog))
                .font(.system(size: 13))
                .foregroundStyle(tone)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var tone: Color {
        switch fact {
        case .rides: PortPalette.instrumentBlue
        case .delivers, .leaves: PortPalette.good
        case .buys, .sells: PortPalette.ink
        }
    }
}

/// The berth and each stop on one line, wrapping when long. New stops are
/// lit; ports the route no longer reaches are struck through at the end.
struct RouteLine: View {
    let route: RouteSketch
    let catalog: GameCatalog

    var body: some View {
        PlateFlow(spacing: 5, rowSpacing: 5) {
            port(route.origin, added: false, dropped: false)
            ForEach(route.stops) { stop in
                arrow
                port(stop.port, added: stop.added, dropped: false)
            }
            if route.stops.isEmpty {
                arrow
                Text("no stops").font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
            }
            ForEach(route.dropped, id: \.self) { port in
                self.port(port, added: false, dropped: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var label: String {
        let line = VoyageChoiceText.route(route, catalog)
        guard !route.dropped.isEmpty else { return "Route " + line }
        return "Route \(line). No longer stops at " + route.dropped.map { catalog.portName($0) }.joined(separator: ", ")
    }

    private var arrow: some View {
        Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold)).foregroundStyle(PortPalette.secondaryInk)
    }

    private func port(_ id: StationID, added: Bool, dropped: Bool) -> some View {
        HStack(spacing: 5) {
            ZStack {
                Circle().fill(PortPalette.deepSteel)
                WorldBadge(port: id, catalog: catalog, size: 16)
                Circle().stroke(added ? PortPalette.brass : dropped ? PortPalette.warning : PortPalette.seam,
                                lineWidth: added || dropped ? 2 : 1)
            }
            .frame(width: 22, height: 22)
            .opacity(dropped ? 0.6 : 1)
            Text(catalog.portName(id))
                .font(.system(size: 13, weight: added ? .bold : .semibold))
                .strikethrough(dropped, color: PortPalette.warning)
                .foregroundStyle(dropped ? PortPalette.warning : PortPalette.ink)
                .lineLimit(1)
            if added {
                Text("NEW").font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundStyle(PortPalette.actionInk)
                    .padding(.horizontal, 3).background(PortPalette.brass, in: RoundedRectangle(cornerRadius: 2))
            }
            if dropped {
                Text("OFF ROUTE").font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundStyle(PortPalette.warning)
            }
        }
        .fixedSize()
    }
}

/// Left-to-right rows that wrap at the proposed width.
struct PlateFlow: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 4

    private func rows(_ subviews: Subviews, width: CGFloat) -> [[(Int, CGSize)]] {
        var rows: [[(Int, CGSize)]] = [[]]
        var x: CGFloat = 0
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                rows.append([])
                x = 0
            }
            rows[rows.count - 1].append((index, size))
            x += size.width + spacing
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = rows(subviews, width: width)
        let height = rows.reduce(0) { $0 + ($1.map(\.1.height).max() ?? 0) } + rowSpacing * CGFloat(max(0, rows.count - 1))
        let used = rows.map { row in row.reduce(0) { $0 + $1.1.width } + spacing * CGFloat(max(0, row.count - 1)) }.max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            let height = row.map(\.1.height).max() ?? 0
            var x = bounds.minX
            for (index, size) in row {
                subviews[index].place(at: CGPoint(x: x, y: y + (height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += height + rowSpacing
        }
    }
}

extension VoyageChoiceText {
    /// "a", "a and b", "a, b and c".
    static func joinedNames(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }
}
