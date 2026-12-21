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

/// One stop: where, when, what boards, signs, is bought, delivered and
/// sold there, and against which deadlines.
struct ItineraryStopCard: View {
    let store: GameStore
    let review: VoyageReview
    let index: Int
    @Binding var open: Int?
    let move: (Int) -> Void
    let remove: () -> Void
    /// Shows why an edit from this card wasn't saved.
    var report: (String?) -> Void = { _ in }

    private var draft: VoyageDraft { review.draft }
    private var stop: ItineraryStop { draft.stops[index] }
    private var quote: ItineraryQuote.Stop? { review.quote.stops[safe: index] }
    private var catalog: GameCatalog { store.catalog }
    private var ordinal: Int { index + 1 }
    private var locked: Bool { index < review.locked }
    private var id: String { "plan.stop.\(ordinal)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            title
            schedule
            if index == 0, !locked { aboard }
            ForEach(review.jobs.filter { $0.key == stop.key }) { job in
                JobLine(store: store, review: review, job: job, locked: locked, report: report)
            }
            ForEach(review.parties.filter { $0.key == stop.key }) { party in
                PartyLine(store: store, review: review, party: party, locked: locked, report: report)
            }
            ForEach(stop.purchases, id: \.item) { buy in purchase(buy) }
            deliveries
            if stop.minimumSpotProceeds != nil {
                Text(stop.saleSummary(catalog))
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(id).saleSummary")
            }
            if let issue = review.stopIssue(index, catalog) {
                warning(issue).accessibilityIdentifier(quote?.issue != nil ? "\(id).issue" : "\(id).limits")
            }
            ForEach(review.breaks.filter { $0.key == stop.key }, id: \.self) { problem in warning(problem.message) }
            if open == stop.key, !locked {
                StopSettings(store: store, review: review, index: index, report: report)
            }
        }
        .padding(.leading, 6)
        .overlay(alignment: .leading) {
            Rectangle().fill(locked ? PortPalette.keyLight : index == 0 ? PortPalette.brass : PortPalette.seam).frame(width: 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption).foregroundStyle(PortPalette.warning)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var phase: String {
        if locked { return store.state.activeJourney != nil && index == 0 ? "In flight" : "Approved" }
        return index == 0 ? "Next leg" : "Planned"
    }

    private var title: some View {
        HStack(spacing: 6) {
            Text("\(ordinal)").font(.system(.caption, design: .monospaced, weight: .bold))
                .frame(width: 18, height: 18).background(Circle().fill(PortPalette.selected))
            Text(catalog.portName(stop.port)).font(.callout.bold()).lineLimit(1)
            Text(phase.uppercased()).font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(locked ? PortPalette.keyLight : PortPalette.secondaryInk)
                .accessibilityIdentifier("\(id).phase")
            Spacer(minLength: 2)
            if !locked {
                Button { move(index - 1) } label: { Image(systemName: "arrow.up").frame(width: 22, height: 22) }
                    .buttonStyle(.console).disabled(index == 0 || index - 1 < review.locked)
                    .accessibilityLabel("Move \(catalog.portName(stop.port)) earlier")
                    .accessibilityIdentifier("\(id).moveUp")
                Button { move(index + 1) } label: { Image(systemName: "arrow.down").frame(width: 22, height: 22) }
                    .buttonStyle(.console).disabled(index == draft.stops.count - 1)
                    .accessibilityLabel("Move \(catalog.portName(stop.port)) later")
                    .accessibilityIdentifier("\(id).moveDown")
                Button { open = open == stop.key ? nil : stop.key } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 22, height: 22)
                }
                .buttonStyle(.console)
                .accessibilityLabel("Edit the \(catalog.portName(stop.port)) leg")
                .accessibilityIdentifier("\(id).edit")
                Button(action: remove) { Image(systemName: "xmark.circle").frame(width: 22, height: 22) }
                    .buttonStyle(.console)
                    .accessibilityLabel("Remove \(catalog.portName(stop.port))")
                    .accessibilityIdentifier("\(id).remove")
            }
        }
        .foregroundStyle(PortPalette.ink)
    }

    /// Free cargo aboard and what it is for, in one line: "6 × Water for
    /// Vesta · 1 × Machinery free". The proof (paid for, what each job no
    /// longer buys, what orders sell) is in the help text.
    @ViewBuilder private var aboard: some View {
        let free = store.state.player.ownedShips[draft.ship]?.freeCargo.filter { $0.value > 0 } ?? [:]
        if !free.isEmpty {
            let parts = Self.aboardParts(free, stop: stop, catalog: catalog) + Self.owedParts(free, stop: stop, catalog: catalog)
            let use = stop.minimumSpotProceeds != nil ? stop.saleSummary(catalog)
                : "What jobs don’t take stays aboard."
            let shares = stop.heldShares(from: free)
            let covered = stop.jobs.compactMap { job -> String? in
                let held = shares[job.id, default: 0]
                guard held > 0 else { return nil }
                let rest = max(0, job.quantity - held)
                return "\(job.lane.name) takes \(held) from the hold, "
                    + (rest == 0 ? "so none is bought for it." : "so \(rest) more is bought for it.")
            }
            Text(parts.joined(separator: " · "))
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                .consoleHelp((["Already aboard and paid for."] + covered + [use]).joined(separator: " "))
                .accessibilityIdentifier("\(id).aboard")
        }
    }

    /// Free cargo split between the stop's jobs, by their port, and the
    /// rest, free.
    static func aboardParts(_ free: [CommodityID: Int], stop: ItineraryStop, catalog: GameCatalog) -> [String] {
        let shares = stop.heldShares(from: free)
        var left = free
        var parts: [String] = []
        for job in stop.jobs {
            let take = shares[job.id, default: 0]
            guard take > 0 else { continue }
            left[job.commodity, default: 0] -= take
            parts.append("\(take) × \(catalog.good(job.commodity)) for \(catalog.portName(job.destination))")
        }
        for (item, units) in left.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where units > 0 {
            parts.append("\(units) × \(catalog.good(item)) free")
        }
        return parts
    }

    /// Per good, where jobs on this leg share it: what is aboard against
    /// what they need in all, and what the leg buys. Units are one pool,
    /// so the totals are the honest figure.
    static func owedParts(_ free: [CommodityID: Int], stop: ItineraryStop, catalog: GameCatalog) -> [String] {
        let goods = Dictionary(grouping: stop.jobs, by: \.commodity).filter { $0.value.count > 1 }
        return goods.keys.sorted { $0.rawValue < $1.rawValue }.map { item in
            let need = goods[item, default: []].reduce(0) { $0 + $1.quantity }
            let buys = stop.purchases.first { $0.item == item }?.quantity ?? 0
            let name = catalog.good(item).lowercased()
            return "\(name): \(free[item, default: 0]) aboard of \(need) for \(goods[item, default: []].count) jobs"
                + (buys > 0 ? " · buys \(buys)" : "")
        }
    }

    private var schedule: some View {
        var parts: [String] = [stop.burn.rawValue.capitalized]
        if stop.waitSeconds > 0 {
            parts.append("waits \(GameTimeText.interval(stop.waitSeconds)) at \(catalog.portName(draft.itinerary.ports[index]))")
        }
        if let departure = quote?.departure {
            parts.append(quote?.departsNow == true ? "leaves now" : "leaves " + GameTimeText.stamp(departure))
        }
        if let arrival = quote?.arrival { parts.append("ETA " + GameTimeText.stamp(arrival)) }
        if stop.fuelReserve > 0 { parts.append("reserve \(stop.fuelReserve)") }
        if let limits = quote?.limits, limits.spend > 0 || !limits.followsQuote {
            parts.append("spends \(limits.spend.credits)" + (limits.followsQuote ? "" : " of \(limits.maximumSpend.credits) cap"))
        }
        return Text(parts.joined(separator: " · "))
            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("\(id).schedule")
    }

    private func purchase(_ buy: PurchaseLimit) -> some View {
        let price = quote?.limits?.purchases.first { $0.item == buy.item }
        return HStack(spacing: 6) {
            Image(systemName: "cart").font(.caption).foregroundStyle(PortPalette.secondaryInk)
            Text("To buy \(buy.quantity) × \(catalog.good(buy.item)) at \(catalog.portName(draft.itinerary.ports[index])) · unpaid")
                .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 2)
            if let price { Text("≈" + price.total.credits).font(.system(.caption, design: .monospaced, weight: .semibold)) }
            if buy.unitCeiling < VoyageItinerary.maximumQuantity {
                Text("≤\(buy.unitCeiling.credits)/u").font(.caption2).foregroundStyle(PortPalette.secondaryInk)
            }
            if !locked {
                Button {
                    let key = stop.key
                    report(store.editVoyage(from: draft) { try $0.update(key) { $0.purchases.removeAll { $0.item == buy.item } } }.refusal)
                } label: {
                    Image(systemName: "minus.circle").frame(width: 20, height: 20)
                }
                .buttonStyle(.console).foregroundStyle(PortPalette.secondaryInk)
                .accessibilityLabel("Don’t buy \(catalog.good(buy.item).lowercased())")
                .accessibilityIdentifier("\(id).buy.\(buy.item.rawValue).remove")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(id).buy.\(buy.item.rawValue)")
    }

    /// Freight paid here and passengers leaving here, each against its own
    /// cutoffs at this stop's ETA.
    @ViewBuilder private var deliveries: some View {
        ForEach(review.deliveries(at: index), id: \.offer.id) { item in
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text("Delivers \(item.offer.quantity) × \(catalog.good(item.offer.commodity))").font(.caption.bold())
                    Spacer(minLength: 2)
                    let base = item.offer.lane.payment
                    Text(item.payment == base ? "pays \(item.payment.credits)" : "pays \(item.payment.credits) at this ETA · base \(base.credits)")
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                        .foregroundStyle(PortPalette.good)
                }
                MarginRow(label: "Freight due", margin: item.dueMargin)
                if item.offer.lane.priorityBonus > 0 { MarginRow(label: "Freight priority bonus", margin: item.priorityMargin) }
                if item.offer.lane.earlyBonus > 0 { MarginRow(label: "Freight early bonus", margin: item.earlyMargin) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("\(id).delivery.\(item.offer.id)")
        }
        if let cabin = review.disembarking(at: index), let arrival = quote?.arrival {
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text("\(cabin.partyLabel) leaves the ship here").font(.caption.bold())
                    Spacer(minLength: 2)
                    let payout = cabin.payout(at: arrival)
                    Text(payout == cabin.fare ? "pays \(payout.credits) · base fares" : "pays \(payout.credits) at this ETA · base \(cabin.fare.credits)")
                        .font(.system(.caption, design: .monospaced, weight: .semibold)).foregroundStyle(PortPalette.good)
                }
                MarginRow(label: "Passenger connection", margin: cabin.dueAt.elapsedSeconds - arrival.elapsedSeconds)
                if cabin.bonus > 0 {
                    MarginRow(label: "Early bonus of up to \(cabin.bonus.credits)", margin: cabin.priorityBy.elapsedSeconds - arrival.elapsedSeconds)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("\(id).disembark")
        }
    }
}

/// "Freight due +3d 4h spare", always with its own label.
struct MarginRow: View {
    let label: String
    let margin: Int64?

    var body: some View {
        HStack {
            Text(label).font(.caption2).foregroundStyle(PortPalette.secondaryInk)
            Spacer(minLength: 2)
            if let margin {
                let value = DeliveryMargin(seconds: margin)
                Text(value.label).font(.system(.caption2, design: .monospaced, weight: .semibold)).foregroundStyle(value.color)
            } else {
                Text("—").font(.caption2).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension DeliveryMargin {
    init(seconds: Int64) { self.init(arriving: GameTime(elapsedSeconds: 0), by: GameTime(elapsedSeconds: seconds)) }
}

/// A job on a stop: where it signs and where it is paid, with what to do
/// about it. Expired work offers only its removal, never a flight.
private struct JobLine: View {
    let store: GameStore
    let review: VoyageReview
    let job: VoyageReview.Job
    let locked: Bool
    let report: (String?) -> Void

    var body: some View {
        let offer = job.planned
        let catalog = store.catalog
        let through = review.draft.stop(job.key).map { $0.offer?.id != offer.id } ?? false
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("\(offer.quantity) × \(catalog.good(offer.commodity))").font(.callout.bold()).fixedSize()
                VoyageStatusTag(status: job.status).fixedSize()
                Spacer(minLength: 2)
                Text("base " + offer.lane.payment.credits).font(.system(.caption, design: .monospaced, weight: .semibold))
                    .foregroundStyle(job.status.blocksDeparture ? PortPalette.secondaryInk : PortPalette.good).fixedSize()
            }
            Text(offer.lane.name + (job.status.blocksDeparture ? " · was posted at \(catalog.portName(offer.origin)) · can’t be signed as planned"
                                    : " · signs at \(catalog.portName(offer.origin)) when its leg departs")
                 + (through ? " · rides through to \(catalog.portName(offer.destination))" : ""))
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).lineLimit(2)
            switch job.status {
            case .changed(let detail):
                note(detail)
                HStack(spacing: 8) {
                    if let live = job.live {
                        Button("Use current terms") { replace(offer, with: live) }
                            .buttonStyle(StationKeyStyle(height: 30))
                            .accessibilityIdentifier("plan.job.\(offer.id).acceptTerms")
                    }
                    removeButton(offer, quiet: false)
                }
            case .expired(let detail):
                note(detail)
                removeButton(offer, quiet: false)
            default:
                if !locked { removeButton(offer, quiet: true) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan.job.\(offer.id)")
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func removeButton(_ offer: FreightOffer, quiet: Bool) -> some View {
        if quiet {
            removal(offer).buttonStyle(.console).font(.caption).foregroundStyle(PortPalette.secondaryInk)
        } else {
            removal(offer).buttonStyle(StationKeyStyle(height: 30))
        }
    }

    private func removal(_ offer: FreightOffer) -> some View {
        Button("Remove this job") {
            let removal = store.removeJob(offer, from: review)
            report(removal.refusal ?? removal.account)
        }
        .accessibilityIdentifier("plan.job.\(offer.id).remove")
        .consoleHelp("Take \(offer.lane.name) off the plan. Its cargo stays aboard. The buy drops by only what this job needed; other work and extra goods you planned stay.")
    }

    private func replace(_ offer: FreightOffer, with live: FreightOffer) {
        let key = job.key
        report(store.editVoyage(from: review.draft) { draft in
            try draft.update(key) { stop in
                if stop.offer?.id == offer.id { stop.offer = live }
                if let at = stop.through.firstIndex(where: { $0.id == offer.id }) { stop.through[at] = live }
            }
        }.refusal)
    }
}

/// A party on a stop: where they board and where they leave.
private struct PartyLine: View {
    let store: GameStore
    let review: VoyageReview
    let party: VoyageReview.Party
    let locked: Bool
    let report: (String?) -> Void

    var body: some View {
        let cabin = party.planned
        let catalog = store.catalog
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "person.2.fill").foregroundStyle(PortPalette.keyLight).font(.caption)
                Text(cabin.partyLabel).font(.callout.bold()).lineLimit(1)
                VoyageStatusTag(status: party.status).fixedSize()
                Spacer(minLength: 2)
                Text("base " + cabin.fare.credits).font(.system(.caption, design: .monospaced, weight: .semibold))
                    .foregroundStyle(party.status.blocksDeparture ? PortPalette.secondaryInk : PortPalette.good).fixedSize()
            }
            Text((party.status.blocksDeparture ? "Was to board at \(catalog.portName(cabin.origin))"
                  : "Boards at \(catalog.portName(cabin.origin)) by \(GameTimeText.stamp(cabin.closesAt))")
                 + " · leaves at \(catalog.portName(cabin.destination)) · \(cabin.baggageLabel)")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).lineLimit(2)
            if case .expired(let detail) = party.status { note(detail) }
            if case .changed(let detail) = party.status { note(detail) }
            if !locked {
                if party.status.blocksDeparture { removal.buttonStyle(StationKeyStyle(height: 30)) }
                else { removal.buttonStyle(.console).font(.caption).foregroundStyle(PortPalette.secondaryInk) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("plan.party.\(party.key)")
    }

    private var removal: some View {
        Button("Remove passengers") {
            let key = party.key
            report(store.editVoyage(from: review.draft) { draft in try draft.update(key) { $0.cabin = nil } }.refusal)
        }
        .accessibilityIdentifier("plan.party.\(party.key).remove")
        .consoleHelp("The parties stay at the gate. Other work stays.")
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
    }
}

/// One stop's leg settings: burn, departure, reserve, spending, sale and
/// what orders do if terms change. Each change is saved at once.
private struct StopSettings: View {
    let store: GameStore
    let review: VoyageReview
    let index: Int
    let report: (String?) -> Void

    private var draft: VoyageDraft { review.draft }
    private var stop: ItineraryStop { draft.stops[index] }
    private var id: String { "plan.stop.\(index + 1)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Burn", selection: binding(\.burn)) {
                ForEach(BurnProfile.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("\(id).burn")
            departure
            if index > 0 { StopWorkMenu(store: store, review: review, index: index) }
            StopPurchases(store: store, review: review, index: index)
            Stepper("Fuel reserve \(stop.fuelReserve)", value: binding(\.fuelReserve), in: 0...10_000)
                .font(.caption).accessibilityIdentifier("\(id).reserve")
            cap
            StopSale(store: store, review: review, index: index, report: report)
            StopResponse(store: store, review: review, index: index)
        }
        .padding(8)
        .background(PortPalette.instrument, in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private var departure: some View {
        if index == 0 {
            Picker("Leave", selection: Binding(get: { choice(draft.timing) }, set: { timing($0) })) {
                Text("Now").tag(0)
                Text("Next window").tag(1)
                Text("Latest for job").tag(2)
                ForEach([1, 3, 7, 10, 14, 30], id: \.self) { Text($0 == 1 ? "In 1 day" : "In \($0) days").tag(100 + $0) }
                if case .at(let time) = draft.timing { Text("At " + GameTimeText.stamp(time)).tag(-1) }
            }
            .font(.caption).accessibilityIdentifier("\(id).timing")
            if stop.waitSeconds > 0 {
                HStack {
                    Text("Then waits \(GameTimeText.interval(stop.waitSeconds)) more at \(store.catalog.portName(draft.origin))")
                        .foregroundStyle(PortPalette.secondaryInk)
                    Button("Don’t wait") { edit { $0.waitSeconds = 0 } }
                        .buttonStyle(.console).accessibilityIdentifier("\(id).wait.clear")
                }
                .font(.caption).accessibilityIdentifier("\(id).wait")
            }
        } else {
            // The exact wait is shown, never rounded to whole days: a party's
            // shift may need part of one.
            let day = CoreLoopCommandHandler.gameDaySeconds
            let standard = [0, 1, 2, 3, 5, 7, 14, 30].map { Int64($0) * day }
            Picker("Wait after arriving", selection: Binding(
                get: { stop.waitSeconds },
                set: { seconds in edit { $0.waitSeconds = seconds } })) {
                ForEach(standard, id: \.self) { Text($0 == 0 ? "No wait" : $0 == day ? "1 day" : "\($0 / day) days").tag($0) }
                if !standard.contains(stop.waitSeconds) {
                    Text(GameTimeText.interval(stop.waitSeconds)).tag(stop.waitSeconds)
                }
            }
            .font(.caption).accessibilityIdentifier("\(id).wait")
            Picker("Then leave", selection: Binding(
                get: { stop.departure }, set: { value in edit { $0.departure = value } })) {
                Text("At once").tag(StopDeparture?.none)
                Text("Next window").tag(StopDeparture?.some(.window))
                Text("Latest for job").tag(StopDeparture?.some(.latest))
            }
            .font(.caption).accessibilityIdentifier("\(id).departure")
        }
    }

    private var cap: some View {
        let quoted = review.quote.stops[safe: index]?.limits?.spend ?? 0
        return HStack {
            Toggle("Cap goods + fuel", isOn: Binding(
                get: { stop.maximumSpend != nil },
                set: { on in edit { $0.maximumSpend = on ? quoted : nil } }))
            if let cap = stop.maximumSpend {
                Stepper(cap.credits, value: Binding(get: { cap }, set: { value in edit { $0.maximumSpend = max(0, value) } }),
                        in: 0...10_000_000, step: 25)
            } else {
                Text("Follows the quote · \(quoted.credits)").foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .font(.caption).accessibilityIdentifier("\(id).cap")
    }

    private func choice(_ timing: VoyageDraft.Timing) -> Int {
        switch timing {
        case .now: 0
        case .window: 1
        case .latest: 2
        case .at: -1
        }
    }

    private func timing(_ tag: Int) {
        let next: VoyageDraft.Timing = switch tag {
        case 1: .window
        case 2: .latest
        case 101...: .at(store.state.currentTime.addingDays(tag - 100))
        case -1: draft.timing
        default: .now
        }
        report(store.editVoyage(from: draft) { try $0.setTiming(next) }.refusal)
    }

    private func binding<Value>(_ path: WritableKeyPath<ItineraryStop, Value>) -> Binding<Value> {
        Binding(get: { stop[keyPath: path] }, set: { value in edit { $0[keyPath: path] = value } })
    }

    /// Saved only onto the plan these controls showed.
    private func edit(_ change: @escaping (inout ItineraryStop) -> Void) {
        let key = stop.key
        report(store.editVoyage(from: draft) { try $0.update(key, change) }.refusal)
    }
}

/// What orders do with free cargo on arriving at one stop: keep it all,
/// sell chosen quantities, or sell every free unit. Signed freight is never
/// offered. Each choice is floored at the plan's quote for exactly those
/// units, and approving records the units, so nothing widens it later.
struct StopSale: View {
    enum Mode: Hashable { case keep, chosen, all }

    let store: GameStore
    let review: VoyageReview
    let index: Int
    let report: (String?) -> Void

    private var draft: VoyageDraft { review.draft }
    private var stop: ItineraryStop { draft.stops[index] }
    private var id: String { "plan.stop.\(index + 1)" }
    private var catalog: GameCatalog { store.catalog }
    private var quoted: ItineraryQuote.Stop? { review.quote.stops[safe: index] }

    /// Bumped when a choice is refused, so the segmented control redraws
    /// on the saved decision instead of keeping the refused segment lit.
    @State private var resync = 0
    @State private var refusal: String?

    private var mode: Mode { StopSaleModel.mode(stop) }
    private var goods: [StopSaleModel.Row] { StopSaleModel.rows(stop, quoted) }

    /// Units the quote sells here, per good.
    private var sold: [CommodityID: Int] {
        (quoted?.projection?.receipt.sales ?? []).filter { $0.kind == .spot }
            .reduce(into: [:]) { $0[$1.basis.commodity, default: 0] += $1.basis.quantity }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Cargo at \(catalog.portName(stop.port))", selection: Binding(get: { mode }, set: { choose($0) })) {
                Text("Keep all").tag(Mode.keep)
                Text("Sell chosen").tag(Mode.chosen)
                Text("Sell all free").tag(Mode.all)
            }
            .pickerStyle(.segmented)
            .font(.caption)
            .id(resync)
            .accessibilityIdentifier("\(id).sale")
            .consoleHelp("Keep all sells nothing here. Sell chosen offers only the quantities you set. Sell all free offers every unit no job needs, as quoted now. Signed freight is never sold.")
            if case .sellUnits(let units) = stop.disposition {
                ForEach(goods, id: \.item) { good in
                    let chosen = units[good.item]
                    // The range reaches a stale request so it can be lowered;
                    // the label always says what is really free.
                    Stepper(StopSaleModel.label(good, chosen: chosen, catalog), value: Binding(
                        get: { chosen },
                        set: { value in sell(units.setting(good.item, to: min(good.range, max(0, value)))) }), in: 0...max(good.range, 0))
                        .font(.caption)
                        .accessibilityIdentifier("\(id).sale.\(good.item.rawValue)")
                }
                let short = units.lines.filter { sold[$0.item, default: 0] < $0.quantity }
                if quoted?.projection != nil, !short.isEmpty {
                    Text(short.map { "The buyer here takes \(sold[$0.item, default: 0]) of \($0.quantity) × \(catalog.good($0.item).lowercased())" }
                        .joined(separator: "; ") + ". The rest stays aboard.")
                        .font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(id).sale.short")
                }
            }
            if mode != .keep, goods.isEmpty {
                Text(quoted?.projection == nil ? "Fix this stop to see the goods it can sell." : "No free cargo is projected aboard here.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
            }
            if let refusal {
                Text(refusal).font(.caption).foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(id).sale.refused")
            }
            if let floor = stop.minimumSpotProceeds {
                Stepper("Only for at least \(floor.credits)", value: Binding(
                    get: { floor }, set: { value in edit { $0.minimumSpotProceeds = max(0, value) } }), in: 0...10_000_000, step: 50)
                    .font(.caption).accessibilityIdentifier("\(id).saleFloor")
                if let limits = quoted?.limits {
                    Text("Quoted \(limits.spotProceeds.credits) for these units now")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .accessibilityIdentifier("\(id).saleQuote")
                }
            }
        }
    }

    private func choose(_ next: Mode) {
        guard next != mode else { return }
        refusal = nil
        switch next {
        case .keep: edit { $0.keepCargo() }
        case .all: sell(nil)
        case .chosen:
            switch StopSaleModel.start(stop, goods, projected: quoted?.projection != nil, current: mode) {
            case .success(let units): sell(units)
            case .failure(let why):
                refusal = why.message
                resync += 1
            }
        }
    }

    /// Saved onto the plan shown, floored at the new quote for these units.
    private func sell(_ units: CargoDisposal?) {
        let key = stop.key
        let forecasts = store.forecasts
        let result = store.editVoyage(from: draft) { draft in
            try draft.authorizeSale(key, units: units) { forecasts.itinerary($0) }
        }
        if result.refusal != nil { resync += 1 }
        report(result.refusal)
    }

    private func edit(_ change: @escaping (inout ItineraryStop) -> Void) {
        let key = stop.key
        let refusal = store.editVoyage(from: draft) { try $0.update(key, change) }.refusal
        if refusal != nil { resync += 1 }
        report(refusal)
    }
}

/// What a stop's sale control shows, apart from the view so it is tested:
/// the saved decision, the goods really free on arrival (never signed
/// freight), and the captain's chosen units kept distinct from them.
enum StopSaleModel {
    struct Row: Equatable {
        let item: CommodityID
        /// Free units the plan projects aboard on arrival, before any sale.
        let free: Int
        /// Units the captain chose here, which may exceed `free` when the
        /// plan changed since.
        let chosen: Int
        /// The quote projected this stop, so `free` is known. Unprojected,
        /// no free count is claimed.
        var known = true
        /// The stepper's reach: enough to lower a stale request.
        var range: Int { max(free, chosen) }
    }

    /// The segment that matches the saved decision, always.
    static func mode(_ stop: ItineraryStop) -> StopSale.Mode {
        switch stop.disposition {
        case .keep: .keep
        case .sell: .all
        case .sellUnits: .chosen
        }
    }

    static func rows(_ stop: ItineraryStop, _ quoted: ItineraryQuote.Stop?) -> [Row] {
        var free = quoted?.freeCargo ?? [:]
        for sale in quoted?.projection?.receipt.sales ?? [] where sale.kind == .spot {
            free[sale.basis.commodity, default: 0] += sale.basis.quantity
        }
        let chosen = stop.saleUnits.map { Dictionary($0.lines.map { ($0.item, $0.quantity) }) { first, _ in first } } ?? [:]
        let items = Set(free.filter { $0.value > 0 }.keys).union(chosen.filter { $0.value > 0 }.keys)
        let known = quoted?.projection != nil
        return items.sorted { $0.rawValue < $1.rawValue }
            .map { Row(item: $0, free: free[$0, default: 0], chosen: chosen[$0, default: 0], known: known) }
    }

    static func label(_ row: Row, chosen: Int, _ catalog: GameCatalog) -> String {
        let good = catalog.good(row.item).lowercased()
        guard row.known else { return "Sell \(chosen) × \(good) · free units show once this stop can be quoted" }
        return chosen > row.free
            ? "Sell \(chosen) × \(good) · only \(row.free) free"
            : "Sell \(chosen) of \(row.free) free × \(good)"
    }

    /// The first selection for Sell chosen: the free goods this leg buys,
    /// else every free good. A purchase a job claims is never a spare, so
    /// with none of it free the other free goods are offered instead. With
    /// nothing free there is nothing to choose: refused, named.
    static func start(_ stop: ItineraryStop, _ rows: [Row], projected: Bool,
                      current: StopSale.Mode = .keep) -> Result<CargoDisposal, StopSaleRefusal> {
        let free = rows.filter { $0.free > 0 }
        let bought = Set(stop.purchases.map(\.item))
        let start = free.contains { bought.contains($0.item) } ? free.filter { bought.contains($0.item) } : free
        guard !start.isEmpty else {
            let kept = current == .keep ? "Keep all stays." : "The saved sale stays as it is."
            return .failure(StopSaleRefusal(message: projected
                ? "No free cargo is projected aboard here, so there is nothing to choose. Signed freight is never sold. \(kept)"
                : "Fix this stop to see the goods it can sell. \(kept)"))
        }
        return .success(CargoDisposal(selling: Dictionary(start.map { ($0.item, $0.free) }) { first, _ in first }))
    }
}

struct StopSaleRefusal: Error, Equatable { let message: String }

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

extension View {
    /// Ask the captain before a request moves, replaces or drops planned
    /// work. Cancelling keeps the current plan.
    func voyageChoice(_ choice: Binding<VoyageChoice?>, store: GameStore) -> some View {
        modifier(VoyageChoiceDialog(choice: choice, store: store))
    }
}

private struct VoyageChoiceDialog: ViewModifier {
    @Binding var choice: VoyageChoice?
    let store: GameStore
    @State private var notice: String?

    func body(content: Content) -> some View {
        let current = choice
        content.confirmationDialog(title(current), isPresented: Binding(
            get: { choice != nil }, set: { if !$0 { choice = nil } }
        ), titleVisibility: .visible, presenting: current) { choice in
            ForEach(choice.options.filter { $0 != .keep }) { option in
                Button(VoyageChoiceText.label(option, choice, catalog), role: option == .replace ? .destructive : nil) {
                    let result = store.resolveVoyage(choice, option)
                    self.choice = nil
                    switch result {
                    case .done: break
                    case .ask(let next): DispatchQueue.main.async { self.choice = next }
                    case .refused(let reason): DispatchQueue.main.async { notice = reason }
                    }
                }
                .accessibilityIdentifier("plan.choice.\(option.rawValue)")
            }
            Button(VoyageChoiceText.label(.keep, choice, catalog), role: .cancel) { self.choice = nil }
                .accessibilityIdentifier(choice.kind == .refused ? "plan.choice.ok" : "plan.choice.keep")
        } message: { choice in
            Text(VoyageChoiceText.message(choice, catalog))
        }
        .alert("Plan unchanged", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    private var catalog: GameCatalog { store.catalog }

    private func title(_ choice: VoyageChoice?) -> String {
        guard let choice else { return "" }
        switch choice.kind {
        case .destination:
            if VoyageChoiceText.saleOnly(choice) == .swap { return "Sell at \(catalog.portName(choice.target)) instead?" }
            return "Add \(catalog.portName(choice.target)) to the route?"
        case .sameStop: return "Replace planned work?"
        case .laterStop: return "\(catalog.portName(choice.target)) is a later stop"
        case .stale: return "Start a new plan at \(catalog.portName(choice.port))?"
        case .conflict: return "This can’t share the leg to \(catalog.portName(choice.target))"
        case .burn: return "Late on the planned burn"
        case .suggestion:
            if let planned = choice.current.destination, planned != choice.target {
                return "Fly to \(catalog.portName(choice.target)) instead of \(catalog.portName(planned))?"
            }
            return "Your plan already flies to \(catalog.portName(choice.target))"
        case .newTerms: return "Use the new terms for \(choice.request.job?.lane.name ?? "this job")?"
        case .refused: return "Plan unchanged"
        }
    }
}

/// The words of a plan choice, shared with tests.
enum VoyageChoiceText {
    /// A sentence about signed freight an option makes late or skips: said
    /// on its own, never counted as an item the option drops.
    static func isSignedNote(_ text: String) -> Bool {
        (text.hasPrefix("Skips ") && text.contains(". Signed ")) || (text.hasPrefix("Reaches ") && text.contains(" too late for signed "))
    }

    static func label(_ option: VoyageChoice.Option, _ choice: VoyageChoice, _ catalog: GameCatalog) -> String {
        let target = catalog.portName(choice.target)
        let next = choice.current.destination.map { catalog.portName($0) } ?? "the plan"
        switch option {
        case .keep:
            switch choice.kind {
            case .stale: return "Keep the old plan"
            case .refused: return "OK"
            case .conflict: return conflictNames(choice).map { "Keep \($0.planned)" } ?? "Keep the plan as it is"
            case .suggestion: return "Keep my plan"
            case .newTerms: return "Keep the planned terms"
            default: return "Keep the plan as it is"
            }
        case .replace:
            if choice.kind == .conflict, let names = conflictNames(choice) {
                return "Replace \(names.planned) with \(names.requested)"
            }
            guard case .plan(_, let removes)? = choice.outcome(.replace) else { return "Replace the plan" }
            let dropped = removes.filter { !isSignedNote($0) }.count
            return dropped == 0 ? "Replace the plan" : "Replace the plan · drop \(dropped == 1 ? "1 item" : "\(dropped) items")"
        case .useNewTerms:
            return "Use the new terms"
        case .adoptSuggestion:
            let sale: String = switch choice.request.sale {
            case nil: ""
            case .keep?: " and keep the cargo"
            case .sell?: " and sell all free cargo"
            case .sellUnits(let units)?:
                " and sell " + units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
            }
            let moves = choice.current.destination.map { $0 != choice.target } ?? false
            return (moves ? "Fly to \(target) on " : "Fly ") + "\(choice.request.burn.rawValue.capitalized)\(sale)"
        case .adoptBurn:
            return "Add it and fly \(choice.request.burn.rawValue.capitalized) instead of \(choice.current.burn.rawValue.capitalized)"
        case .stopFirst:
            let carried = choice.current.firstLegJobs.contains { $0.destination != choice.target }
            return "Stop at \(target) first, then \(next)" + (carried ? " · freight still signs here" : "")
        case .stopAfter: return "Continue to \(target) after \(choice.current.ports.last.map { catalog.portName($0) } ?? next)"
        case .flyFirst: return "Fly to \(target) first"
        case .continueHere: return "Keep the later stops from here"
        }
    }

    /// Who can't share the leg, by name: "Jo’s charter" and "Nell Ward".
    static func conflictNames(_ choice: VoyageChoice) -> (planned: String, requested: String)? {
        // Only a replacement that can be made names what it would drop.
        guard case .plan? = choice.outcome(.replace) else { return nil }
        func charter(_ job: FreightOffer) -> String {
            job.lane.passenger.map { "\($0.name.split(separator: " ").first.map(String.init) ?? $0.name)’s charter" } ?? job.lane.name
        }
        func party(_ cabin: CabinReservation) -> String {
            ListFormatter.localizedString(byJoining: cabin.parties.map(\.lead.name))
        }
        // Name exactly what Replace drops: a party request drops the
        // stop's direct job; a job request drops the stop's party.
        let first = choice.current.first
        if let cabin = choice.request.cabin, let held = first?.offer, choice.request.job?.id != held.id {
            return (charter(held), party(cabin))
        }
        if let job = choice.request.job, choice.request.cabin == nil, let cabin = first?.cabin {
            return (party(cabin), charter(job))
        }
        return nil
    }

    /// A bare one-stop plan that only sells, met by another port: either a
    /// resale of the same goods (one sale or the other) or work that must
    /// fly first. Nil for anything else, which gets the full message.
    enum SaleOnly: Equatable { case swap, addFirst }

    static func saleOnly(_ choice: VoyageChoice) -> SaleOnly? {
        let plan = choice.current
        guard choice.kind == .destination, plan.stops.count == 1, let stop = plan.first, stop.minimumSpotProceeds != nil,
              !stop.hasWork, stop.purchases.isEmpty, stop.backup == nil else { return nil }
        // Signed freight an option makes late or skips: the full message.
        let signed = choice.outcomes.contains { _, outcome in
            if case .plan(_, let notes) = outcome { notes.contains(where: isSignedNote) } else { false }
        }
        guard !signed else { return nil }
        func refused(_ option: VoyageChoice.Option) -> Bool {
            if case .unavailable? = choice.outcome(option) { true } else { false }
        }
        let request = choice.request
        if request.job == nil, request.cabin == nil, request.purchase == nil, let sale = request.sale, sale != .keep,
           VoyageProposer.sellsFirst(stop, of: sale), refused(.stopFirst), refused(.stopAfter),
           case .plan? = choice.outcome(.replace) {
            return .swap
        }
        // Continuing after, when offered with its own changes: the full text.
        if case .plan(_, let notes)? = choice.outcome(.stopAfter), !notes.isEmpty { return nil }
        if request.job != nil || request.cabin != nil, case .plan? = choice.outcome(.stopFirst) { return .addFirst }
        return nil
    }

    private static func saleOnlyMessage(_ choice: VoyageChoice, _ kind: SaleOnly, _ catalog: GameCatalog) -> String? {
        let plan = choice.current
        guard let stop = plan.first, let floor = stop.minimumSpotProceeds else { return nil }
        let old = catalog.portName(stop.port), new = catalog.portName(choice.target)
        let ours = stop.saleGoods(catalog)
        // What Replace gives up beyond this sale, from its own outcome.
        var replaced: VoyageItinerary?
        var others: [String] = []
        var replaceRefused: String?
        switch choice.outcome(.replace) {
        case .plan(let next, let removes)?:
            replaced = next
            others = removes.filter { $0 != plan.saleName(floor, of: stop, catalog) }
        case .unavailable(let why)?: replaceRefused = why
        case nil: break
        }
        var lines: [String] = []
        switch kind {
        case .swap:
            let quoted = choice.request.sale?.units
            let theirs = quoted.map { units in
                units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
            } ?? "all free cargo"
            // Only enough for one when, for a good both name, the free hold
            // is short of both sales together; "every free unit" always is.
            let short: Bool = {
                guard let mine = stop.saleUnits, let quoted else { return true }
                return mine.units.contains { item, count in
                    let other = quoted.units[item, default: 0]
                    return count > 0 && other > 0 && choice.held[item, default: 0] < count + other
                }
            }()
            let wanted = theirs == ours ? (ours == "all free cargo" ? "Both buyers want all free cargo." : "Both buyers want the same \(ours).")
                : "Your \(old) sale (\(ours)) and this \(new) quote (\(theirs)) name the same goods."
            lines.append(wanted + (short ? " There’s only enough aboard for one sale."
                : " Orders can’t promise them to both buyers; set each stop’s sale in the plan to sell at both."))
            lines.append("Your \(old) order has " + (floor > 0 ? "a \(floor.credits) minimum." : "no minimum."))
            if let replaceRefused {
                lines.append("Replacing it isn’t offered. \(replaceRefused)")
            } else if choice.outcome(.replace) != nil {
                let newFloor = replaced?.stops.first?.minimumSpotProceeds
                lines.append("Replacing it " + (newFloor.map { $0 > 0 ? "sets the \(new) minimum to \($0.credits)." : "plans a sale at \(new) with no minimum." }
                    ?? "plans no sale at \(new)."))
                if !others.isEmpty { lines.append("Replacing also drops " + joined(others) + ".") }
            }
            lines.append("Nothing is sold now.")
        case .addFirst:
            let afterImplied = choice.request.cabin != nil
            let afterOffered: Bool = if case .plan? = choice.outcome(.stopAfter) { true } else { false }
            if let cabin = choice.request.cabin {
                lines.append("\(cabin.partyLabel) boards here at \(catalog.portName(cabin.origin)), so \(new) comes first.")
            } else if let job = choice.request.job {
                lines.append("\(job.lane.name) signs here at \(catalog.portName(job.origin)); \(new) can come "
                    + (afterOffered ? "before or after \(old)." : "first."))
            }
            lines.append("Your \(old) sale stays planned: \(ours), " + (floor > 0 ? "at least \(floor.credits)." : "with no minimum."))
            if case .plan(_, let notes)? = choice.outcome(.stopFirst), !notes.isEmpty { lines.append(notes.joined(separator: " ")) }
            if let replaceRefused {
                lines.append("Replacing isn’t offered. \(replaceRefused)")
            } else if choice.outcome(.replace) != nil {
                let own = replaced?.stops.first?.minimumSpotProceeds.map { floor in
                    " \(new) then plans only this quote’s sale" + (floor > 0 ? ", at least \(floor.credits)." : ", with no minimum.")
                } ?? ""
                lines.append("Replacing the plan drops " + joined(["the \(old) sale"] + others) + "." + own)
            }
            for (option, why) in choice.unavailable where !(afterImplied && option == .stopAfter) && option != .replace {
                lines.append(unavailableName(option, choice, catalog) + " isn’t offered. " + why)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// "a", "a and b", "a, b and c": in the dialog's own language.
    private static func joined(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }

    static func message(_ choice: VoyageChoice, _ catalog: GameCatalog) -> String {
        if let kind = saleOnly(choice), let short = saleOnlyMessage(choice, kind, catalog) { return short }
        let plan = choice.current
        if choice.kind == .refused {
            return (choice.reason ?? "The save refused this change.") + "\nNothing changed. The plan is as it was."
        }
        if choice.kind == .newTerms {
            var lines = [choice.reason ?? ""]
            switch choice.outcome(.useNewTerms) {
            case .plan(_, let notes)?: lines += notes
            case .unavailable(let why)?: lines.append(why)
            case nil: break
            }
            return lines.joined(separator: "\n")
        }
        // A conflict says who can't ride together, what replacing gives up
        // and what stays aboard, once each.
        if choice.kind == .conflict {
            var lines = [choice.reason ?? "This can’t share the leg with the planned work."]
            if case .plan(_, let removes)? = choice.outcome(.replace), !removes.isEmpty {
                lines.append("Replacing gives up " + removes.joined(separator: "; ") + ".")
            }
            return lines.joined(separator: "\n")
        }
        var work: [String] = plan.jobs.map { VoyageDraft.jobName($0, catalog) }
        work += plan.cabins.map { VoyageDraft.partyName($0, catalog) }
        for (index, stop) in plan.stops.enumerated() {
            work += stop.purchases.map { plan.purchaseName($0, at: plan.itinerary.ports[index], catalog) }
        }
        let route = plan.ports.map { catalog.portName($0) }.joined(separator: " → ")
        var lines = [work.isEmpty ? "Planned route: \(route)." : "Planned (\(route)), not yet signed or bought: " + work.joined(separator: "; ") + "."]
        if choice.kind == .stale {
            lines.insert("The plan from \(catalog.portName(plan.origin)) can’t sign or load anything here.", at: 0)
        }
        if let reason = choice.reason { lines.insert(reason, at: 0) }
        // Every option that would change the plan names what it breaks,
        // moves or makes late, a suggestion's other burn included.
        var signedLate = false
        for option in [VoyageChoice.Option.adoptSuggestion, .stopFirst, .stopAfter, .flyFirst, .continueHere] {
            if case .plan(_, let notes)? = choice.outcome(option), !notes.isEmpty {
                signedLate = signedLate || notes.contains(where: isSignedNote)
                lines.append(unavailableName(option, choice, catalog) + ": " + notes.joined(separator: " "))
            }
        }
        if case .plan(_, let removes)? = choice.outcome(.replace), !removes.isEmpty {
            // Signed freight a replacement makes late or skips is named in
            // its own sentences; the rest is what the plan gives up.
            let (signed, dropped) = removes.partitioned(VoyageChoiceText.isSignedNote)
            signedLate = signedLate || !signed.isEmpty
            if !dropped.isEmpty { lines.append("Replacing drops " + dropped.joined(separator: "; ") + ".") }
            lines += signed.map { "Replacing " + $0.prefix(1).lowercased() + $0.dropFirst() }
        }
        for (option, why) in choice.unavailable {
            lines.append(unavailableName(option, choice, catalog) + " isn’t offered. " + why)
        }
        lines.append(signedLate
            ? "Signed freight stays signed aboard whichever you choose; only a late arrival forfeits its pay."
            : "Cargo aboard and signed freight stay as they are.")
        return lines.joined(separator: "\n")
    }

    private static func unavailableName(_ option: VoyageChoice.Option, _ choice: VoyageChoice, _ catalog: GameCatalog) -> String {
        let target = catalog.portName(choice.target)
        switch option {
        case .stopFirst: return "Stopping at \(target) first"
        case .stopAfter: return "Continuing to \(target) afterwards"
        case .flyFirst: return "Flying to \(target) first"
        case .continueHere: return "Keeping the later stops"
        case .replace: return "Replacing"
        case .keep: return "Keeping"
        case .adoptBurn: return "Flying the request’s burn"
        case .adoptSuggestion: return "Taking the suggestion"
        case .useNewTerms: return "Using the new terms"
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

extension Array {
    /// Elements matching `test`, then the rest, each in order.
    func partitioned(_ test: (Element) -> Bool) -> ([Element], [Element]) {
        reduce(into: ([], [])) { if test($1) { $0.0.append($1) } else { $0.1.append($1) } }
    }
}
