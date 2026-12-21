import GameCore
import OrbitalMechanics
import SwiftUI

/// A menu of jobs, passengers and spot loads quoted from this berth. A
/// pick is proposed to the shared plan like any desk request: compatible
/// work joins it, anything that would move or drop work asks first.
struct PlanSuggestionMenu: View {
    let store: GameStore
    var title = "Suggest work"
    @State private var choice: VoyageChoice?

    var body: some View {
        let suggestions = store.forecasts.suggestions
        let catalog = store.catalog
        Menu {
            if let lead = suggestions.lead, let offer = lead.offer {
                Section("First dispatch") {
                    Button("\(offer.lane.name) · \(offer.quantity) × \(catalog.good(offer.commodity)) → \(catalog.portName(lead.destination)) · \(lead.forecast.net.credits) net") {
                        propose(lead)
                    }
                    .accessibilityIdentifier("plan.suggest.lead")
                }
            }
            if !suggestions.cabins.isEmpty {
                Section("Passengers") {
                    ForEach(Array(suggestions.cabins.enumerated()), id: \.offset) { _, plan in
                        if let cabin = plan.cabin {
                            Button("\(catalog.portName(plan.destination)) · \(plan.waitSeconds > 0 ? "Next shift" : "Now") · \(cabin.seatLabel) · \(plan.forecast.net.credits) net") {
                                propose(plan)
                            }
                            .accessibilityIdentifier("plan.suggest.cabin.\(plan.destination.rawValue)\(plan.waitSeconds > 0 ? ".shift" : "")")
                        }
                    }
                }
            }
            if !suggestions.jobs.isEmpty {
                Section("Freight board") {
                    ForEach(Array(suggestions.jobs.enumerated()), id: \.offset) { _, plan in
                        if let offer = plan.offer {
                            Button("\(offer.lane.name) · \(offer.quantity) × \(catalog.good(offer.commodity)) → \(catalog.portName(plan.destination))") {
                                propose(plan)
                            }
                            .accessibilityIdentifier("plan.suggest.job.\(offer.id)")
                        }
                    }
                }
            }
            if !suggestions.spot.isEmpty {
                Section("Spot loads") {
                    ForEach(Array(suggestions.spot.enumerated()), id: \.offset) { _, plan in
                        if let load = plan.purchases.first {
                            Button("\(load.quantity) × \(catalog.good(load.commodity)) → \(catalog.portName(plan.destination)) · \(plan.forecast.net.credits) net") {
                                propose(plan)
                            }
                            .accessibilityIdentifier("plan.suggest.load.\(plan.destination.rawValue)")
                        }
                    }
                }
            }
        } label: {
            Label(title, systemImage: "sparkle.magnifyingglass").font(.caption.bold())
        }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled(suggestions.isEmpty || store.state.orders.active != nil || store.state.isTravelling)
        .accessibilityIdentifier("plan.suggest")
        .voyageChoice($choice, store: store)
    }

    private func propose(_ plan: LoadPlan) {
        choice = store.proposeVoyage(PlannerIntent(plan))
    }
}

/// What approved orders do when a stop's limits or posted terms fail:
/// stop and report, retry for a few days, or, on the final stop only,
/// fly a backup spot load the captain approves here.
struct StopResponse: View {
    let store: GameStore
    let review: VoyageReview
    let index: Int
    @State private var notice: String?

    private var draft: VoyageDraft { review.draft }
    private var stop: ItineraryStop { draft.stops[index] }
    private var id: String { "plan.stop.\(index + 1)" }
    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        let backups = AlternateLoad.allowed(on: index, of: draft) ? store.forecasts.backups(draft) : []
        VStack(alignment: .leading, spacing: 5) {
            Menu {
                Button("Stop and report") { set(nil) }.accessibilityIdentifier("\(id).response.stop")
                Section("Retry daily") {
                    ForEach([1, 3, 7, 14, 30], id: \.self) { days in
                        Button("For \(days) \(days == 1 ? "day" : "days")") { set(.flexible(days: days)) }
                            .accessibilityIdentifier("\(id).response.retry.\(days)")
                    }
                }
                if !backups.isEmpty {
                    Section("Fly a backup load") {
                        ForEach(backups, id: \.load.destination) { quote in
                            let load = quote.load
                            Button("\(load.purchase.quantity) × \(catalog.good(load.purchase.item)) → \(catalog.portName(load.destination)) · \(quote.net.netText) est. net") {
                                set(.adaptive(load))
                            }
                            .accessibilityIdentifier("\(id).response.backup.\(load.destination.rawValue)")
                        }
                    }
                }
            } label: {
                Text("If terms fail under orders: " + name).font(.caption)
            }
            .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("\(id).response")
            if case .adaptive(let load) = stop.response {
                backup(load)
            } else if index == draft.stops.count - 1, backups.isEmpty, stop.response == nil {
                Text("A backup load needs the final stop, an empty hold, no passengers and a profitable load on this burn.")
                    .font(.caption2).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            EditRefusal(text: notice)
        }
    }

    private var name: String {
        switch stop.response {
        case nil: "Stop and report"
        case .flexible(let days): "Retry for \(days) \(days == 1 ? "day" : "days")"
        case .adaptive(let load): "Backup to \(catalog.portName(load.destination))"
        }
    }

    private func backup(_ load: AlternateLoad) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(load.purchase.quantity) × \(catalog.good(load.purchase.item)) → \(catalog.portName(load.destination))")
                .font(.caption.bold())
            Stepper("Unit ceiling \(load.purchase.unitCeiling.credits)", value: Binding(
                get: { load.purchase.unitCeiling }, set: { value in edit { $0.purchase.unitCeiling = max(1, value) } }), in: 1...999_999)
                .font(.caption).accessibilityIdentifier("\(id).backup.ceiling")
            Stepper("Minimum sale \(load.minimumProceeds.credits)", value: Binding(
                get: { load.minimumProceeds }, set: { value in edit { $0.minimumProceeds = max(0, value) } }), in: 0...10_000_000, step: 10)
                .font(.caption).accessibilityIdentifier("\(id).backup.sale")
            Stepper("Minimum net \(load.minimumNet.credits)", value: Binding(
                get: { load.minimumNet }, set: { value in edit { $0.minimumNet = value } }), in: -10_000_000...10_000_000, step: 10)
                .font(.caption).accessibilityIdentifier("\(id).backup.net")
            Text("Only if this departure fails. Same burn, cap and reserve. If the bid falls short on arrival, the load stays aboard.")
                .font(.caption2).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("\(id).backup")
    }

    private func set(_ response: RouteResponse?) {
        let key = stop.key
        notice = store.editVoyage(from: draft) { try $0.update(key) { $0.response = response } }.refusal
    }

    private func edit(_ change: @escaping (inout AlternateLoad) -> Void) {
        guard case .adaptive(var load) = stop.response else { return }
        change(&load)
        set(.adaptive(load))
    }
}

/// Goods a stop buys at the port it leaves from: how many, and the most
/// it may pay per unit. A ceiling set to the quote follows today's price;
/// "Any price" leaves only the stop's spending cap. Each edit is saved.
struct StopPurchases: View {
    let store: GameStore
    let review: VoyageReview
    let index: Int
    @State private var notice: String?

    private var draft: VoyageDraft { review.draft }
    private var stop: ItineraryStop { draft.stops[index] }
    private var id: String { "plan.stop.\(index + 1)" }
    private var catalog: GameCatalog { store.catalog }
    private var port: StationID { draft.itinerary.ports[index] }

    var body: some View {
        let hold = store.state.player.ownedShips[draft.ship]?.cargoCapacity ?? 1
        VStack(alignment: .leading, spacing: 4) {
            ForEach(stop.purchases, id: \.item) { buy in
                let price = review.quote.stops[safe: index]?.limits?.purchases.first { $0.item == buy.item }
                VStack(alignment: .leading, spacing: 2) {
                    Stepper("Buy \(buy.quantity) × \(catalog.good(buy.item))", value: Binding(
                        get: { buy.quantity }, set: { value in edit(buy.item) { $0.quantity = value } }), in: 1...max(1, hold))
                        .accessibilityIdentifier("\(id).buy.\(buy.item.rawValue).quantity")
                    HStack {
                        Toggle("Unit ceiling", isOn: Binding(
                            get: { buy.unitCeiling < VoyageItinerary.maximumQuantity },
                            set: { on in edit(buy.item) { $0.unitCeiling = on ? (price?.lastUnitPrice ?? 1) : VoyageItinerary.maximumQuantity } }))
                        if buy.unitCeiling < VoyageItinerary.maximumQuantity {
                            Stepper(buy.unitCeiling.credits + "/u", value: Binding(
                                get: { buy.unitCeiling }, set: { value in edit(buy.item) { $0.unitCeiling = max(1, value) } }), in: 1...999_999)
                        } else {
                            Text("Any price · ≈\((price?.lastUnitPrice ?? 0).credits)/u now").foregroundStyle(PortPalette.secondaryInk)
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("\(id).buy.\(buy.item.rawValue).ceiling")
                }
            }
            Menu {
                ForEach(goods, id: \.self) { item in
                    Button(catalog.good(item)) {
                        let key = stop.key
                        notice = store.editVoyage(from: draft) {
                            try $0.update(key) { $0.purchases.append(PurchaseLimit(item: item, quantity: 1, unitCeiling: VoyageItinerary.maximumQuantity)) }
                        }.refusal
                    }
                    .accessibilityIdentifier("\(id).buy.add.\(item.rawValue)")
                }
            } label: {
                Label("Buy goods at \(catalog.portName(port))", systemImage: "cart.badge.plus").font(.caption)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .disabled(goods.isEmpty)
            .accessibilityIdentifier("\(id).buy.add")
            EditRefusal(text: notice)
        }
        .font(.caption)
    }

    /// Goods listed at the departure port that the stop doesn't buy yet.
    private var goods: [CommodityID] {
        let listed = store.state.markets[port]?.listings.keys.map { $0 } ?? []
        let planned = Set(stop.purchases.map(\.item))
        return listed.filter { !planned.contains($0) }.sorted { catalog.good($0) < catalog.good($1) }
    }

    private func edit(_ item: CommodityID, _ change: @escaping (inout PurchaseLimit) -> Void) {
        let key = stop.key
        notice = store.editVoyage(from: draft) { draft in
            try draft.update(key) { stop in
                guard let at = stop.purchases.firstIndex(where: { $0.item == item }) else { return }
                change(&stop.purchases[at])
            }
        }.refusal
    }
}

/// Jobs, passengers and spot loads for a later stop, from the dock the
/// plan projects at that leg's departure. Nothing is signed until the leg
/// departs. A pick that replaces planned work or changes the stop's burn,
/// goods or wait asks first, naming each change.
struct StopWorkMenu: View {
    let store: GameStore
    let review: VoyageReview
    let index: Int
    /// The plan the question described, and the plan confirming saves.
    @State private var changing: (shown: VoyageDraft, next: VoyageDraft, names: [String])?
    @State private var notice: String?

    private var draft: VoyageDraft { review.draft }
    private var id: String { "plan.stop.\(index + 1)" }
    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        let from = catalog.portName(draft.itinerary.ports[index])
        let found = store.forecasts.suggestions(forLeg: index, of: draft)
        let options = found?.work(for: index, of: draft, state: store.state, catalog: catalog) ?? []
        VStack(alignment: .leading, spacing: 3) {
            Menu {
                ForEach(Array(options.enumerated()), id: \.offset) { _, plan in
                    Button(label(plan, asOf: found?.asOf)) { pick(plan, from: found) }
                        .accessibilityIdentifier("\(id).work.\(key(plan))")
                }
            } label: {
                Label("Work from \(from)", systemImage: "shippingbox").font(.caption)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .disabled(options.isEmpty)
            .accessibilityIdentifier("\(id).work")
            if options.isEmpty {
                Text("Nothing posted at \(from) is projected to fit this stop.")
                    .font(.caption2).foregroundStyle(PortPalette.secondaryInk)
            }
            EditRefusal(text: notice)
        }
        .confirmationDialog("Change this stop?", isPresented: Binding(
            get: { changing != nil }, set: { if !$0 { changing = nil } }
        ), titleVisibility: .visible, presenting: changing) { item in
            Button("Add it and make these changes", role: .destructive) { save(item.next, over: item.shown) }
                .accessibilityIdentifier("\(id).work.replace")
            Button("Keep the plan as it is", role: .cancel) {}
        } message: { item in
            Text(item.names.joined(separator: " ") + " Other stops keep their work.")
        }
    }

    /// When the ship is at this stop's departure dock.
    private var docked: GameTime? {
        index == 0 ? max(store.state.currentTime, draft.itinerary.readyAt ?? store.state.currentTime)
            : review.quote.stops[safe: index - 1]?.arrival
    }

    private func label(_ plan: LoadPlan, asOf: GameTime?) -> String {
        if let cabin = plan.cabin {
            let planned = draft.stops[safe: index]?.waitSeconds ?? 0
            let before = max(0, (asOf?.elapsedSeconds ?? 0) - (docked?.elapsedSeconds ?? asOf?.elapsedSeconds ?? 0))
            let total = before + plan.waitSeconds
            let when = plan.waitSeconds > 0 ? "boards next shift, waits \(GameTimeText.interval(total)) in all"
                : planned > 0 ? "boards during the planned \(GameTimeText.interval(planned)) wait" : "boards on arrival"
            return "\(cabin.parties.map(\.lead.name).joined(separator: ", ")) · \(cabin.seatLabel) → \(catalog.portName(plan.destination)) · \(when) · \(plan.forecast.net.credits) net"
        }
        if let offer = plan.offer {
            let via = offer.destination == draft.stops[index].port ? "" : " · rides through"
            let buys = plan.purchases.isEmpty ? "" : " · buys " + plan.purchases.map { "\($0.quantity) × \(catalog.good($0.commodity).lowercased())" }.joined(separator: ", ")
            return "\(offer.lane.name) · \(offer.quantity) × \(catalog.good(offer.commodity)) → \(catalog.portName(offer.destination))\(via)\(buys)"
        }
        let goods = plan.purchases.map { "\($0.quantity) × \(catalog.good($0.commodity))" }.joined(separator: ", ")
        return "Spot load · \(goods) → \(catalog.portName(plan.destination)) · \(plan.forecast.net.credits) net"
    }

    private func key(_ plan: LoadPlan) -> String {
        if let offer = plan.offer { return "job.\(offer.id)" }
        if plan.cabin != nil { return plan.waitSeconds > 0 ? "cabin.shift" : "cabin" }
        return "load"
    }

    private func pick(_ plan: LoadPlan, from found: PlanSuggestions?) {
        var next = draft
        guard let key = draft.stops[safe: index]?.key else { return }
        do {
            let departs = review.quote.stops[safe: index]?.leg?.departure
            let names = try next.assign(plan, to: key, catalog, docked: docked, departs: departs, asOf: found?.asOf,
                                        held: found?.held, hull: found?.hull) + draft.backupsLost(in: next, catalog).map { "Drops \($0)." }
            // A longer wait can move a window or latest-departure rule:
            // the edited plan's own quote says when the party's leg leaves.
            if let cabin = plan.cabin, next.stops[safe: index]?.waitSeconds != draft.stops[safe: index]?.waitSeconds,
               let leaves = store.forecasts.review(next).quote.stops[safe: index]?.leg?.departure, leaves > cabin.closesAt {
                let names = ListFormatter.localizedString(byJoining: cabin.parties.map(\.lead.name))
                notice = "\(names) must board by \(GameTimeText.stamp(cabin.closesAt)). With this wait and the stop’s departure rule the ship leaves \(catalog.portName(draft.itinerary.ports[index])) at \(GameTimeText.stamp(leaves)): a missed shift. Nothing changed."
                return
            }
            if names.isEmpty { save(next, over: draft) } else { changing = (draft, next, names) }
        } catch {
            notice = (error as? CommandRejection)?.message ?? "This work can’t join the stop."
        }
    }

    /// Exactly the change the menu named, saved only onto the plan it
    /// showed. Another window's edit since then refuses it.
    private func save(_ next: VoyageDraft, over shown: VoyageDraft) {
        notice = store.editVoyage(from: shown) { $0 = next }.refusal
    }
}

/// Why an edit wasn't saved, under the control that made it.
struct EditRefusal: View {
    let text: String?

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.caption2).foregroundStyle(PortPalette.warning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("plan.edit.refused")
        }
    }
}
