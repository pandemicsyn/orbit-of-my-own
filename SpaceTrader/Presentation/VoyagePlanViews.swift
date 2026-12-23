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
struct PlanEditConfirmation: Identifiable {
    let id = UUID()
    let title: String
    let action: String
    let detail: String
    let draft: VoyageDraft
}

/// The shared itinerary as Flight, Cabin and Orders show it. Every change
/// is an explicit edit of the saved plan at the revision on screen. Each
/// removal names what it removes, and work on other stops stays.
struct VoyagePlanPanel: View {
    let store: GameStore
    let review: VoyageReview
    var compact = false
    @State private var open: Int?
    @State private var confirming: PlanEditConfirmation?
    @State private var notice: String?

    private var draft: VoyageDraft { review.draft }
    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 9) {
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
            ForEach(Array(draft.stops.enumerated()), id: \.element.key) { index, stop in
                if index > 0 || review.locked == 0 {
                    InsertStopButton(store: store, draft: draft, index: index, locked: index < review.locked) { port in
                        apply("Insert \(catalog.portName(port))", { try $0.insertStop(port, before: index, store.state, catalog) })
                    }
                }
                ItineraryStopCard(store: store, review: review, index: index, open: $open,
                                  move: { target in move(stop.key, to: target) },
                                  remove: { remove(stop.key) },
                                  report: { notice = $0 })
            }
            if !draft.stops.isEmpty {
                ExtendRouteButton(store: store, draft: draft) { port in
                    apply("Extend to \(catalog.portName(port))", { try $0.extend(port); return RouteEdit() })
                }
            }
            PlanIssues(store: store, review: review)
            if let notice {
                Label(notice, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plan.notice")
            }
        }
        .padding(compact ? 9 : 11)
        .background(PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).stroke(review.attention ? PortPalette.warning.opacity(0.6) : PortPalette.seam)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan.panel")
        .confirmationDialog(confirming?.title ?? "", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), titleVisibility: .visible, presenting: confirming) { edit in
            Button(edit.action, role: .destructive) { save(edit.draft) }
                .accessibilityIdentifier("plan.confirm")
            Button("Keep the plan as it is", role: .cancel) {}
                .accessibilityIdentifier("plan.confirm.cancel")
        } message: { edit in
            Text(edit.detail)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            InstrumentLabel("Voyage plan", tone: PortPalette.keyLight)
            Text(standing)
                .font(.caption2).foregroundStyle(PortPalette.secondaryInk)
                .lineLimit(1).minimumScaleFactor(0.75)
                .consoleHelp("Nothing new is signed, boarded or bought until its leg departs. Freight already signed stays protected.")
                .accessibilityIdentifier("plan.standing")
            Spacer(minLength: 4)
            if !review.elsewhere {
                PlanSuggestionMenu(store: store, title: "Suggest")
            }
            if review.locked == 0, !draft.stops.isEmpty {
                Button("Clear") {
                    var cleared = draft
                    cleared.itinerary = VoyageItinerary(origin: draft.origin)
                    var names = draft.stops.flatMap { draft.workNames(on: $0.key, catalog) }
                    if let ready = draft.itinerary.readyAt { names.append("leaving no earlier than \(GameTimeText.stamp(ready))") }
                    names += draft.backupsLost(in: cleared, catalog)
                    confirming = PlanEditConfirmation(
                        title: "Clear the whole plan?", action: "Clear plan",
                        detail: (names.isEmpty ? "The route goes. " : "Removes " + names.joined(separator: "; ") + ". ")
                            + "Cargo aboard stays aboard and signed freight stays signed.",
                        draft: cleared)
                }
                .buttonStyle(.console).font(.caption.bold()).foregroundStyle(PortPalette.secondaryInk)
                .accessibilityIdentifier("plan.clear")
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
        var parts: [String] = []
        if !removed.isEmpty { parts.append("Removes " + removed.joined(separator: "; ") + ".") }
        parts += edit.notes
        if !added.isEmpty { parts += ["Needs repair after:"] + added + ["Other work is not removed."] }
        parts.append("Cargo aboard stays aboard and signed freight stays signed.")
        confirming = PlanEditConfirmation(title: title, action: action, detail: parts.joined(separator: " "), draft: next)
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

/// Signed freight aboard: protected through to its buyer, never sold or
/// counted as free. At a berth, a blocked item can be released.
private struct SignedCargoList: View {
    let store: GameStore
    let review: VoyageReview
    @State private var releasing: Consignment?

    var body: some View {
        let ship = review.draft.ship
        let signed = store.state.consignments.filter { $0.ship == ship }
        if !signed.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(signed) { item in row(item) }
            }
            .confirmationDialog("Release \(releasing?.offer.lane.name ?? "")?", isPresented: Binding(
                get: { releasing != nil }, set: { if !$0 { releasing = nil } }
            ), titleVisibility: .visible, presenting: releasing) { item in
                Button("Release without payment", role: .destructive) {
                    store.send(.releaseFreight(item.id, ship: item.ship))
                }
                .accessibilityIdentifier("plan.release.confirm")
                Button("Keep it signed", role: .cancel) {}
            } message: { item in
                Text("You give up \(item.offer.lane.name) here. It pays nothing and can’t be signed again. The \(item.offer.quantity) × \(store.catalog.good(item.offer.commodity).lowercased()) stay aboard as your own cargo. Nothing is sold or transferred.")
            }
        }
    }

    private func row(_ item: Consignment) -> some View {
        let catalog = store.catalog
        let commitment = review.quote.commitments.first { $0.offer.id == item.offer.id }
        let docked = !store.state.isTravelling && store.state.orders.active == nil
            && store.state.position(of: item.ship)?.station != nil
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(PortPalette.keyLight)
                Text("\(item.offer.quantity) × \(catalog.good(item.offer.commodity))").font(.callout.bold()).fixedSize()
                Text("SIGNED").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(PortPalette.keyLight)
                Spacer(minLength: 2)
                Text("to \(catalog.portName(item.destination))").font(.caption).foregroundStyle(PortPalette.secondaryInk)
            }
            Text("\(item.offer.lane.name) · protected through to \(catalog.portName(item.destination)) · due \(GameTimeText.day(item.dueAt))")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).lineLimit(2)
            if let issue = commitment?.issue {
                Text(issue.message).font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                if docked {
                    Button("Release at berth…") { releasing = item }
                        .buttonStyle(.console).font(.caption.bold()).foregroundStyle(PortPalette.warning)
                        .accessibilityIdentifier("plan.signed.\(item.id.rawValue).release")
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
                .font(.caption).foregroundStyle(PortPalette.warning)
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
                .font(.caption).frame(minHeight: 24)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .foregroundStyle(PortPalette.secondaryInk)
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
                .font(.caption).frame(minHeight: 24)
        }
        .menuStyle(.borderlessButton).fixedSize()
        .foregroundStyle(PortPalette.brass)
        .disabled(draft.stops.count >= VoyageItinerary.maximumStops)
        .accessibilityIdentifier("plan.extend")
        .help("Add an empty stop after \(store.catalog.portName(last)), beyond every delivery on the plan.")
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
