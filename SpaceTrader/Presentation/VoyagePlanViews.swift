import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// A short state label shared by every desk. Signing happens only at
/// departure or under orders, never at preview.
struct VoyageStatusTag: View {
    let status: VoyageReview.Status

    var body: some View {
        Text(status.label.uppercased())
            .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
            .lineLimit(1).minimumScaleFactor(0.75)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tone)
            .overlay(Capsule().stroke(tone.opacity(0.55)))
            .accessibilityLabel(status.label)
    }

    private var tone: Color {
        switch status {
        case .proposed, .later: PortPalette.instrumentBlue
        case .partlyAboard: PortPalette.brass
        case .aboard: PortPalette.good
        case .approved: PortPalette.keyLight
        case .changed, .expired: PortPalette.warning
        }
    }
}

/// An edit the captain has to confirm: what it removes and what changes.
/// It holds the plan it was worked out from as well as the result, so
/// confirming saves only onto that plan, never onto a newer one.
struct PlanEditConfirmation: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let action: String
    /// The plan on screen when the edit was asked for.
    let shown: VoyageDraft
    /// The plan confirming saves.
    let draft: VoyageDraft
    /// Work and instructions the edit gives up, named.
    let removed: [String]
    /// What it moves or retimes.
    let notes: [String]
    /// Work it leaves needing repair; nothing else is removed for it.
    let breaks: [String]
    /// Removing or clearing: the key is marked as giving something up
    /// even when nothing is named.
    let removes: Bool
    let witness: PlanWitness

    /// Everything the plate says, in reading order. Kept for tests and
    /// VoiceOver; the plate draws it as typed lines.
    var detail: String {
        var parts: [String] = []
        if !removed.isEmpty { parts.append("Removes " + removed.joined(separator: "; ") + ".") }
        parts += notes
        if !breaks.isEmpty { parts += ["Needs repair after:"] + breaks + ["Other work is not removed."] }
        parts.append(Self.stays)
        return parts.joined(separator: " ")
    }

    static let stays = "Cargo aboard stays aboard and signed freight stays signed."

    /// Save the confirmed plan only onto the plan it was worked out from,
    /// for the same captain, hull, berth and signed freight. Returns why
    /// nothing changed, if it didn't.
    @MainActor func apply(_ store: GameStore) -> String? {
        if let why = witness.refusal(store) { return why }
        return store.editVoyage(from: shown) { $0 = draft }.refusal
    }

    var role: GameDialogAction.Role { removes || !removed.isEmpty ? .destructive : .standard }

    @MainActor
    func dialog(_ catalog: GameCatalog, confirm: @escaping @MainActor () -> Void) -> GameDialog {
        let after = RouteSketch(draft.itinerary, from: draft.origin, against: shown.itinerary)
        return GameDialog(title, department: "Voyage plan · \(catalog.portName(shown.origin))", reading: "Plan edit · signs at departure",
                          width: 640, identifier: "plan.confirm.plate",
                          actions: [GameDialogAction(action, id: "plan.confirm", role: role,
                                                     help: (after.stops.isEmpty ? "Clears the route." : "Plans " + VoyageChoiceText.route(after, catalog) + ".")
                                                        + " Nothing signs, boards or is bought until each leg departs.") { confirm() }],
                          cancel: GameDialogCancel("Keep the plan as it is", id: "plan.confirm.cancel"))
            .emblem { WorldBadge(port: shown.ports.first ?? shown.origin, catalog: catalog, size: 56).frame(width: 64, height: 64) }
            .details {
                VStack(alignment: .leading, spacing: 10) {
                    RouteCard(title: "Now", subtitle: "Planned, not signed or bought",
                              route: RouteSketch(shown.itinerary, from: shown.origin), against: nil, role: nil, catalog: catalog)
                    RouteCard(title: action, subtitle: nil, route: after, against: RouteSketch(shown.itinerary, from: shown.origin),
                              role: role, catalog: catalog, drops: removed, changes: notes, signed: breaks.map { "Needs repair after: " + $0 })
                    if !breaks.isEmpty { PlateLine(.keeps, "Other work is not removed.") }
                    PlateLine(.stays, Self.stays)
                }
            }
    }
}

/// The shared itinerary as Flight, Cabin and Orders show it. Every change
/// is an explicit edit of the saved plan at the revision on screen. Each
/// removal names what it removes, and work on other stops stays.
struct VoyagePlanPanel: View {
    let store: GameStore
    let review: VoyageReview
    var compact = false
    @State private var open: Int?
    /// The edit on the plate, frozen with the plan it was made from.
    @State private var confirming: PlanEditConfirmation?
    @State private var notice: String?

    private var draft: VoyageDraft { review.draft }
    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            header
            if review.elsewhere {
                StalePlanNotice(store: store, review: review)
            }
            // Orders stopped here: the reason, on the stop it belongs to.
            if store.state.orders.revision != nil, let held = store.stoppedPlan(),
               held.itinerary.origin == draft.origin, held.planMatches || held.planEdited {
                StoppedPlanBanner(held: held, catalog: catalog)
            }
            SignedCargoList(store: store, review: review)
            route
            PlanIssues(store: store, review: review)
            if let notice {
                Label(notice, systemImage: "info.circle")
                    .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plan.notice")
            }
        }
        .padding(compact ? 10 : 12)
        .background {
            ClippedPlate(cut: 8).fill(LinearGradient(colors: [PortPalette.instrument, PortPalette.deepSteel],
                                                     startPoint: .top, endPoint: .bottom))
                .accessibilityHidden(true)
        }
        .overlay {
            ClippedPlate(cut: 8).stroke(review.attention ? PortPalette.warning.opacity(0.6) : PortPalette.seam)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan.panel")
        .gameDialog(item: $confirming) { edit in
            edit.dialog(catalog) { confirm(edit) }
        }
    }

    /// Save exactly the confirmed plan, only onto the plan it was worked
    /// out from, for the same captain, hull and signed freight. Another
    /// window's edit since then refuses it, and the refusal is shown.
    private func confirm(_ edit: PlanEditConfirmation) {
        notice = edit.apply(store)
    }

    /// The port the plan leaves from, each stop on the rail in order, and
    /// between them the native menus that insert or extend.
    @ViewBuilder private var route: some View {
        if !draft.stops.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                // Inserting before the first stop sits on the origin's line.
                RouteOrigin(port: draft.origin, leg: RouteLeg(0, review), catalog: catalog) {
                    if review.locked == 0 { insert(0) }
                }
                ForEach(Array(draft.stops.enumerated()), id: \.element.key) { index, stop in
                    if index > 0 {
                        insert(index).railRow(RouteLeg(index, review))
                    }
                    ItineraryStopCard(store: store, review: review, index: index, open: $open,
                                      move: { target in move(stop.key, to: target) },
                                      remove: { remove(stop.key) },
                                      report: { notice = $0 })
                }
                ExtendRouteButton(store: store, draft: draft) { port in
                    apply("Extend to \(catalog.portName(port))", { try $0.extend(port); return RouteEdit() })
                }
                .railRow(.open, ends: true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("plan.route")
        }
    }

    private func insert(_ index: Int) -> some View {
        InsertStopButton(store: store, draft: draft, index: index, locked: index < review.locked) { port in
            apply("Insert \(catalog.portName(port))", { try $0.insertStop(port, before: index, store.state, catalog) })
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                InstrumentLabel("Voyage plan", tone: PortPalette.keyLight)
                Text(standing)
                    .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    .consoleHelp("Nothing new is signed, boarded or bought until its leg departs. Freight already signed stays protected.")
                    .accessibilityIdentifier("plan.standing")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !review.elsewhere {
                PlanSuggestionMenu(store: store, title: "Suggest")
            }
            if review.locked == 0, !draft.stops.isEmpty {
                Button {
                    var cleared = draft
                    cleared.itinerary = VoyageItinerary(origin: draft.origin)
                    var names = draft.stops.flatMap { draft.workNames(on: $0.key, catalog) }
                    if let ready = draft.itinerary.readyAt { names.append("leaving no earlier than \(GameTimeText.stamp(ready))") }
                    names += draft.backupsLost(in: cleared, catalog)
                    confirming = PlanEditConfirmation(
                        title: "Clear the whole plan?", action: "Clear plan", shown: draft, draft: cleared,
                        removed: names.isEmpty ? [] : names, notes: names.isEmpty ? ["The route goes."] : [], breaks: [],
                        removes: true, witness: PlanWitness(store))
                } label: {
                    Text("Clear").font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.secondaryInk)
                }
                .planKey(height: 28)
                .accessibilityIdentifier("plan.clear")
                .help("Remove every stop from the plan. You see everything it takes with it before anything changes.")
            }
        }
    }

    /// What the plan has done. New work signs only when its leg departs;
    /// freight signed earlier is already aboard and is said so.
    private var standing: String {
        if review.locked > 0 { return review.locked == 1 ? "1 leg approved or flying" : "\(review.locked) legs approved or flying" }
        if draft.stops.isEmpty { return "No stops" }
        let signed = store.state.player.ownedShips[draft.ship]?.consignments.count ?? 0
        // Short enough for the 1140-wide Flight header; the help says the rest.
        if signed > 0 { return "\(signed) signed aboard · new work signs at departure" }
        return review.jobs.isEmpty && review.parties.isEmpty ? "Planned route" : "Signs at departure"
    }

    private func move(_ key: Int, to target: Int) {
        var next = draft
        do {
            let edit = try next.moveStop(key, to: target, store.state, catalog)
            if let party = draft.newBreaks(next, store.state, catalog).first(where: \.isParty) {
                notice = party.message + " The stop stays where it is."
                return
            }
            confirmOrSave(next, title: "Move \(catalog.portName(draft.stop(key)?.port ?? draft.origin))?", action: "Move stop", edit: edit)
        } catch {
            notice = (error as? CommandRejection)?.message ?? "This stop can’t move there."
        }
    }

    private func remove(_ key: Int) {
        var next = draft
        do {
            let edit = try next.removeStop(key, store.state, catalog)
            let port = catalog.portName(draft.stop(key)?.port ?? draft.origin)
            confirmOrSave(next, title: "Remove \(port)?", action: "Remove \(port)", edit: edit, always: true)
        } catch {
            notice = (error as? CommandRejection)?.message ?? "This stop can’t be removed."
        }
    }

    private func apply(_ title: String, _ change: (inout VoyageDraft) throws -> RouteEdit) {
        var next = draft
        do {
            let edit = try change(&next)
            if let party = draft.newBreaks(next, store.state, catalog).first(where: \.isParty) {
                notice = party.message + " Nothing changed."
                return
            }
            confirmOrSave(next, title: title + "?", action: title, edit: edit)
        } catch {
            notice = (error as? CommandRejection)?.message ?? "This change can’t be made."
        }
    }

    /// Save a route change only after the captain has read every drop and
    /// move it makes. One that changes nothing else is saved at once.
    private func confirmOrSave(_ next: VoyageDraft, title: String, action: String, edit: RouteEdit, always: Bool = false) {
        let added = draft.newBreaks(next, store.state, catalog).map(\.message)
        let removed = edit.removed + draft.backupsLost(in: next, catalog)
        guard always || !removed.isEmpty || !edit.notes.isEmpty || !added.isEmpty else {
            notice = nil
            save(next)
            return
        }
        confirming = PlanEditConfirmation(title: title, action: action, shown: draft, draft: next, removed: removed,
                                          notes: edit.notes, breaks: added, removes: always, witness: PlanWitness(store))
    }

    /// Saved only onto the plan this panel showed.
    private func save(_ next: VoyageDraft) {
        notice = store.editVoyage(from: draft) { $0 = next }.refusal
    }
}

/// A plan made at another port. Its work signs only where it was posted.
private struct StalePlanNotice: View {
    let store: GameStore
    let review: VoyageReview
    @State private var notice: String?

    var body: some View {
        let draft = review.draft
        let catalog = store.catalog
        VStack(alignment: .leading, spacing: 6) {
            Text("This plan was made at \(catalog.portName(draft.origin)). Its jobs and passengers sign only there, so nothing from it can be signed here.")
                .font(.callout).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
            if let port = store.state.player.currentStation, !store.state.isTravelling {
                let here = draft.ports.firstIndex(of: port).map { $0 + 1 } ?? 1
                if here < draft.stops.count {
                    let later = draft.ports.dropFirst(here).map { catalog.portName($0) }.joined(separator: " → ")
                    Button("Keep \(later) from here") {
                        notice = store.editVoyage(from: draft) { try $0.itinerary.reorigin(port, dropping: here) }.refusal
                    }
                    .buttonStyle(StationKeyStyle(height: 34))
                    .accessibilityIdentifier("plan.continueHere")
                    .consoleHelp("Fly the later stops from \(catalog.portName(port)). Work from \(catalog.portName(draft.origin)) stays flagged for you to review.")
                }
            }
            EditRefusal(text: notice)
        }
        .accessibilityIdentifier("plan.stale")
    }
}

/// Giving up one signed lot at the berth, as the captain was shown it.
/// Unlike a plan edit this acts at once, so the plate says so.
struct SignedRelease: Equatable {
    let id = UUID()
    let lot: Consignment
    let witness: PlanWitness

    @MainActor init(_ lot: Consignment, store: GameStore) {
        self.lot = lot
        witness = PlanWitness(store)
    }

    /// What giving it up costs and what stays, line by line.
    static func lines(_ lot: Consignment, _ catalog: GameCatalog) -> (loses: [String], keeps: [String]) {
        let goods = "\(lot.basis.quantity) × \(catalog.good(lot.basis.commodity).lowercased())"
        return (["You give up \(lot.offer.lane.name) here. It pays nothing and can’t be signed again."],
                ["The \(goods) stay aboard as your own cargo.", "Nothing is sold or transferred."])
    }

    /// `prefix` keeps each desk's identifiers: `plan` or `flight`.
    @MainActor
    func dialog(_ catalog: GameCatalog, prefix: String, port: StationID?,
                confirm: @escaping @MainActor () -> Void) -> GameDialog {
        let (loses, keeps) = Self.lines(lot, catalog)
        let at = port.map { " · " + catalog.portName($0) } ?? ""
        return GameDialog("Release \(lot.offer.lane.name)?", department: "Signed freight" + at, reading: "Acts now · at berth",
                          width: 560, identifier: "\(prefix).release.plate",
                          actions: [GameDialogAction("Release without payment", id: "\(prefix).release.confirm", role: .destructive,
                                                     help: "Give up this signed job now. It pays nothing; the goods stay aboard.") { confirm() }],
                          cancel: GameDialogCancel("Keep it signed", id: "\(prefix).release.keep"))
            .emblem {
                CommodityIcon(id: lot.basis.commodity, size: 52)
                    .frame(width: 72, height: 72)
                    .background(PortPalette.deepSteel, in: ClippedPlate(cut: 6))
                    .overlay(ClippedPlate(cut: 6).stroke(PortPalette.keyLight.opacity(0.7)))
                    .overlay(alignment: .bottomTrailing) { ManifestMark(symbol: "lock.fill", tone: PortPalette.keyLight).offset(x: 4, y: 4) }
                    .accessibilityHidden(true)
            }
            .details {
                VStack(alignment: .leading, spacing: 8) {
                    PlateField("Signed") {
                        Text("\(lot.basis.quantity) × \(catalog.good(lot.basis.commodity).lowercased()) for \(catalog.portName(lot.destination)) · due \(GameTimeText.day(lot.dueAt)) · \(lot.offer.lane.payment.credits) base pay")
                            .foregroundStyle(PortPalette.ink)
                    }
                    ForEach(Array(loses.enumerated()), id: \.offset) { PlateLine(.drop, $0.element) }
                    ForEach(Array(keeps.enumerated()), id: \.offset) { PlateLine(.keeps, $0.element) }
                    PlateLine(.note, "This happens now at the berth, not at departure.")
                }
            }
    }

    /// Release only the lot shown, for the same captain, hull, berth and
    /// signed freight. Returns why nothing changed, if it didn't.
    @MainActor func apply(_ store: GameStore) -> CommandResult? {
        if let why = witness.refusal(store) {
            return .rejected(CommandRejection(reason: .staleQuote, message: why))
        }
        return store.send(.releaseFreight(lot.id, ship: lot.ship))
    }
}

/// Signed freight aboard: protected through to its buyer, never sold or
/// counted as free. At a berth, a blocked item can be released.
private struct SignedCargoList: View {
    let store: GameStore
    let review: VoyageReview
    @State private var releasing: SignedRelease?
    @State private var refusal: String?

    var body: some View {
        let ship = review.draft.ship
        let signed = store.state.consignments.filter { $0.ship == ship }
        if !signed.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(signed) { item in row(item) }
                EditRefusal(text: refusal)
            }
            .gameDialog(item: $releasing) { release in
                release.dialog(store.catalog, prefix: "plan", port: release.witness.port) {
                    refusal = release.apply(store)?.refusal
                }
            }
        }
    }

    private func row(_ item: Consignment) -> some View {
        let catalog = store.catalog
        let commitment = review.quote.commitments.first { $0.offer.id == item.offer.id }
        let docked = !store.state.isTravelling && store.state.orders.active == nil
            && store.state.position(of: item.ship)?.station != nil
        return ManifestLine {
            ManifestIcon(item: item.offer.commodity, mark: "lock.fill", tone: PortPalette.keyLight)
        } content: {
            ManifestHeadline {
                ManifestTitle("\(item.offer.quantity) × \(catalog.good(item.offer.commodity))")
            } tag: {
                Text("SIGNED").font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
                    .foregroundStyle(PortPalette.keyLight)
            } figure: {
                Text("to \(catalog.portName(item.destination))").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PortPalette.ink.opacity(0.86))
            }
            Text("\(item.offer.lane.name) · protected through to \(catalog.portName(item.destination)) · due \(GameTimeText.day(item.dueAt))")
                .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if let issue = commitment?.issue {
                Text(issue.message).font(.system(size: 12)).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                if docked {
                    Button { refusal = nil; releasing = SignedRelease(item, store: store) } label: {
                        Text("Release at berth…").font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.warning)
                    }
                    .planKey(height: 28)
                    .accessibilityIdentifier("plan.signed.\(item.id.rawValue).release")
                    .help("Give up this signed job here. You confirm first; the goods stay aboard as your own cargo.")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan.signed.\(item.id.rawValue)")
    }
}

/// Route-wide problems the stop cards don't show: signed work with no
/// buyer stop, or a commitment missed on this plan.
private struct PlanIssues: View {
    let store: GameStore
    let review: VoyageReview

    var body: some View {
        let shown = Set(review.quote.stops.compactMap { $0.issue?.message })
        let lines = review.quote.commitments.compactMap { $0.signedAtStop != nil ? $0.issue?.message : nil }
            .filter { !shown.contains($0) }
        ForEach(Array(Set(lines)).sorted(), id: \.self) { line in
            Label(line, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12)).foregroundStyle(PortPalette.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Insert before the stop at `index`: a stop on the way to its deliveries.
private struct InsertStopButton: View {
    let store: GameStore
    let draft: VoyageDraft
    let index: Int
    let locked: Bool
    let add: (StationID) -> Void

    var body: some View {
        let before = draft.itinerary.ports[index]
        let after = draft.itinerary.ports[index + 1]
        let ordinal = index + 1
        Menu {
            ForEach(store.catalog.destinations(from: before).filter { $0.id != after }, id: \.id) { station in
                Button(store.catalog.portName(station.id)) { add(station.id) }
                    .accessibilityIdentifier("plan.insert.\(ordinal).\(station.id.rawValue)")
            }
        } label: {
            Label("Insert a stop before \(store.catalog.portName(after))", systemImage: "plus.circle")
        }
        .planMenuFace(tone: PortPalette.secondaryInk)
        .disabled(locked || draft.stops.count >= VoyageItinerary.maximumStops)
        .accessibilityIdentifier("plan.insert.\(ordinal)")
        .help("Add an empty stop before \(store.catalog.portName(after)). Its deliveries still reach \(store.catalog.portName(after)). The new stop has no work until you add some.")
    }
}

/// Extend beyond the last stop and its deliveries.
private struct ExtendRouteButton: View {
    let store: GameStore
    let draft: VoyageDraft
    let add: (StationID) -> Void

    var body: some View {
        let last = draft.itinerary.ports.last ?? draft.origin
        Menu {
            ForEach(store.catalog.destinations(from: last), id: \.id) { station in
                Button(store.catalog.portName(station.id)) { add(station.id) }
                    .accessibilityIdentifier("plan.extend.\(station.id.rawValue)")
            }
        } label: {
            Label("Continue after \(store.catalog.portName(last))", systemImage: "arrow.forward.circle")
        }
        .planMenuFace(tone: PortPalette.brass)
        .disabled(draft.stops.count >= VoyageItinerary.maximumStops)
        .accessibilityIdentifier("plan.extend")
        .help("Add an empty stop after \(store.catalog.portName(last)), beyond every delivery on the plan.")
    }
}

// MARK: - Route rail

/// A part and its control side by side when both fit at their natural
/// widths, the control pushed to the trailing edge; otherwise the control
/// drops below, indented. Unlike ViewThatFits it holds a single copy of
/// each, so a native pull-down or key keeps one identifier and its focus
/// when the column flips.
struct BesideOrBelow: Layout {
    var spacing: CGFloat = 8
    var rowSpacing: CGFloat = 4
    var indent: CGFloat = 0

    private func beside(_ subviews: Subviews, width: CGFloat?) -> Bool {
        guard subviews.count == 2, let width else { return subviews.count == 2 }
        let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }
        return ideal[0] + spacing + ideal[1] <= width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let first = subviews.first else { return .zero }
        if beside(subviews, width: proposal.width) {
            let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
            return CGSize(width: proposal.width ?? sizes[0].width + spacing + sizes[1].width,
                          height: max(sizes[0].height, sizes[1].height))
        }
        let top = first.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        guard subviews.count > 1 else { return top }
        let below = subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width.map { max(0, $0 - indent) }, height: nil))
        return CGSize(width: max(top.width, indent + below.width), height: top.height + rowSpacing + below.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first else { return }
        if beside(subviews, width: bounds.width) {
            let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
            first.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(sizes[0]))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(sizes[1]))
            return
        }
        let top = first.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        first.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: top.height))
        guard subviews.count > 1 else { return }
        let width = max(0, bounds.width - indent)
        let below = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        subviews[1].place(at: CGPoint(x: bounds.minX + indent, y: bounds.minY + top.height + rowSpacing),
                          proposal: ProposedViewSize(width: width, height: below.height))
    }
}

/// The state of one leg on the rail: approved or flying, the next leg to
/// fly, a later planned leg, or room to extend.
enum RouteLeg: Equatable {
    case approved, next, planned, open

    init(_ index: Int, _ review: VoyageReview) {
        self = index < review.locked ? .approved : index == 0 ? .next : .planned
    }

    var tone: Color {
        switch self {
        case .approved: PortPalette.keyLight
        case .next: PortPalette.brass
        case .planned: PortPalette.instrumentBlue
        case .open: PortPalette.secondaryInk
        }
    }

    /// Committed legs are solid; anything still a plan is dashed.
    var dashed: Bool { self == .planned || self == .open }
}

/// The line joining consecutive stops, drawn behind a row's gutter. A
/// node sits on it at `node` points from the top.
struct RouteRail: View {
    var above: RouteLeg?
    var below: RouteLeg?
    var node: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    static let gutter: CGFloat = 34
    static let spacing: CGFloat = 9

    var body: some View {
        VStack(spacing: 0) {
            segment(above).frame(height: node)
            segment(below).frame(maxHeight: .infinity)
        }
        .frame(width: Self.gutter)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func segment(_ leg: RouteLeg?) -> some View {
        if let leg {
            let firm = contrast == .increased
            RailStroke()
                .stroke(leg == .open ? leg.tone.opacity(firm ? 0.8 : 0.45) : leg.tone.opacity(leg == .planned && !firm ? 0.7 : 1),
                        style: StrokeStyle(lineWidth: firm ? 3 : 2, lineCap: .butt, dash: leg.dashed ? [4, 3] : []))
        } else {
            Color.clear
        }
    }
}

private struct RailStroke: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return path
    }
}

extension View {
    /// A row between stops: the rail runs through its gutter.
    func railRow(_ leg: RouteLeg, ends: Bool = false) -> some View {
        padding(.leading, RouteRail.gutter + RouteRail.spacing)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .topLeading) {
                RouteRail(above: leg, below: ends ? nil : leg, node: 14)
            }
    }
}

/// The planet a stop reaches, with its place in the route.
struct StopBadge: View {
    let port: StationID
    let ordinal: Int
    let leg: RouteLeg
    let catalog: GameCatalog
    static let side: CGFloat = 32

    var body: some View {
        let lit = leg == .approved || leg == .next
        ZStack {
            Circle().fill(PortPalette.deepSteel)
            WorldBadge(port: port, catalog: catalog, size: Self.side - 6)
            Circle().stroke(leg.tone.opacity(lit ? 1 : 0.7), lineWidth: lit ? 2 : 1.5)
        }
        .frame(width: Self.side, height: Self.side)
        .overlay(alignment: .bottomTrailing) {
            Text("\(ordinal)")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(lit ? PortPalette.actionInk : PortPalette.ink)
                .frame(minWidth: 17, minHeight: 17)
                .background(lit ? leg.tone : PortPalette.keyBase, in: Circle())
                .overlay(Circle().stroke(PortPalette.deepSteel, lineWidth: 1.5))
                .offset(x: 4, y: 4)
                .accessibilityLabel("Stop \(ordinal)")
        }
        .frame(width: RouteRail.gutter)
    }
}

/// Where the route starts: the berth the first leg leaves, and beside it,
/// when the column allows, the menu that inserts a stop before the first.
private struct RouteOrigin<Accessory: View>: View {
    let port: StationID
    let leg: RouteLeg
    let catalog: GameCatalog
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        BesideOrBelow(spacing: RouteRail.spacing + 6, rowSpacing: 5, indent: RouteRail.gutter + RouteRail.spacing) {
            label
            accessory()
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .topLeading) { RouteRail(above: nil, below: leg, node: 14) }
    }

    private var label: some View {
        HStack(alignment: .center, spacing: RouteRail.spacing) {
            ZStack {
                Circle().fill(PortPalette.deepSteel)
                WorldBadge(port: port, catalog: catalog, size: 18)
                Circle().stroke(PortPalette.seam, lineWidth: 1.5)
            }
            .frame(width: 22, height: 22)
            .frame(width: RouteRail.gutter)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                InstrumentLabel("From")
                Text(catalog.portName(port)).font(.system(size: 14, weight: .semibold)).foregroundStyle(PortPalette.ink)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("From \(catalog.portName(port))")
        .accessibilityIdentifier("plan.origin")
    }
}

/// One line at the top of Jobs, Market and Cabin that opens the plan.
struct VoyagePlanStrip: View {
    let dock: Dock

    var body: some View {
        if let review = dock.store.voyageReview(), review.draft.hasWork || review.draft.stops.count > 1 {
            Button { dock.plan(PlannerIntent()) } label: {
                HStack(spacing: 8) {
                    Image(systemName: review.attention ? "exclamationmark.triangle.fill" : "point.topleft.down.to.point.bottomright.curvepath")
                        .foregroundStyle(review.attention ? PortPalette.warning : PortPalette.brass)
                    InstrumentLabel("Plan", tone: PortPalette.keyLight)
                    Text(review.summary(dock.catalog))
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: 4)
                    Text(review.attention ? "Review" : "Open")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(review.attention ? PortPalette.warning : PortPalette.brass)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                }
                .padding(.horizontal, 14).frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .background(PortPalette.deepSteel)
            .accessibilityIdentifier("voyage.strip")
            .consoleHelp(review.attention
                         ? "Your plan needs a decision before departure. Open Flight to review it. · ⌘5"
                         : "Open your voyage plan in Flight. Nothing is bought or signed until a leg flies or you approve it. · ⌘5")
            DockRule()
        }
    }
}

/// Where held orders stopped, on the plan the captain is repairing: the
/// berth itself when a landed leg's sale stopped them, otherwise stop 1.
struct StoppedPlanBanner: View {
    let held: StoppedPlan
    let catalog: GameCatalog

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label("Orders stopped · \(Self.place(held, catalog))", systemImage: "exclamationmark.octagon.fill")
                .font(.callout.bold()).foregroundStyle(PortPalette.warning)
            Text(held.reason).font(.caption).fixedSize(horizontal: false, vertical: true)
            Text(held.planMatches
                 ? "These are the held stops, with the same numbers and work. Check each stop’s limits, repair them here, then approve again. Nothing runs until you do."
                 : "This saved plan differs from the held route. Approving it authorizes these stops, not the held route.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .background(PortPalette.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(Self.identifier(held))
    }

    /// The berth when a landed leg's sale held the route, else the stop
    /// the problem is on: the first, or a later one the recheck caught.
    static func place(_ held: StoppedPlan, _ catalog: GameCatalog) -> String {
        guard !held.heldAtBerth, let index = held.stoppedStop else {
            return "At this berth, \(catalog.portName(held.itinerary.origin)), after the landed leg settled"
        }
        let port = held.itinerary.stops[safe: index]?.port ?? held.itinerary.origin
        return "Stop \(index + 1) · \(catalog.portName(port))"
    }

    static func identifier(_ held: StoppedPlan) -> String {
        guard !held.heldAtBerth, let index = held.stoppedStop else { return "plan.stopped.berth" }
        return "plan.stop.\(index + 1).stopped"
    }
}
