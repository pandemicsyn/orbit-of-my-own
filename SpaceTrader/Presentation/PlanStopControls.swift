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
            Label(title, systemImage: "sparkle.magnifyingglass")
        }
        .planMenuFace(tone: PortPalette.keyLight)
        .disabled(suggestions.isEmpty || store.state.orders.active != nil || store.state.isTravelling)
        .accessibilityIdentifier("plan.suggest")
        .help("Jobs, passengers and spot loads quoted from this berth. A pick joins the plan; anything that would move or drop work asks first.")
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
        VStack(alignment: .leading, spacing: 6) {
            BesideOrBelow {
                caption
                menu(backups)
            }
            if case .adaptive(let load) = stop.response {
                backup(load)
            } else if index == draft.stops.count - 1, backups.isEmpty, stop.response == nil {
                Text("A backup load needs the final stop, an empty hold, no passengers and a profitable load on this burn.")
                    .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            EditRefusal(text: notice)
        }
    }

    private var caption: some View {
        InstrumentLabel("If terms fail under orders").lineLimit(1).minimumScaleFactor(0.8).accessibilityHidden(true)
    }

    /// The native pull-down, its face showing the choice; VoiceOver reads
    /// the whole question with it.
    private func menu(_ backups: [BackupLoad]) -> some View {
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
            Text(name)
        }
        .accessibilityLabel("If terms fail under orders: " + name)
        .planMenuFace()
        .accessibilityIdentifier("\(id).response")
        .help("What approved orders do when this leg’s limits or posted terms fail: stop and report, retry daily for a few days, or on the final stop fly a backup load you approve here.")
    }

    private var name: String {
        switch stop.response {
        case nil: "Stop and report"
        case .flexible(let days): "Retry for \(days) \(days == 1 ? "day" : "days")"
        case .adaptive(let load): "Backup to \(catalog.portName(load.destination))"
        }
    }

    private func backup(_ load: AlternateLoad) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                CommodityIcon(id: load.purchase.item, size: 22)
                Text("\(load.purchase.quantity) × \(catalog.good(load.purchase.item)) → \(catalog.portName(load.destination))")
                    .font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            }
            ConsoleStepper("Unit ceiling", value: Binding(
                get: { load.purchase.unitCeiling }, set: { value in edit { $0.purchase.unitCeiling = max(1, value) } }),
                           in: 1...999_999) { $0.credits }
                .accessibilityIdentifier("\(id).backup.ceiling")
            ConsoleStepper("Minimum sale", value: Binding(
                get: { load.minimumProceeds }, set: { value in edit { $0.minimumProceeds = max(0, value) } }),
                           in: 0...10_000_000, step: 10) { $0.credits }
                .accessibilityIdentifier("\(id).backup.sale")
            ConsoleStepper("Minimum net", value: Binding(
                get: { load.minimumNet }, set: { value in edit { $0.minimumNet = value } }),
                           in: -10_000_000...10_000_000, step: 10) { $0.credits }
                .accessibilityIdentifier("\(id).backup.net")
            Text("Only if this departure fails. Same burn, cap and reserve. If the bid falls short on arrival, the load stays aboard.")
                .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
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
/// it may pay per unit, checked against the last unit bought at the
/// projected departure. With no unit ceiling only the stop's spending cap
/// applies. Each edit is saved.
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
        VStack(alignment: .leading, spacing: 6) {
            ForEach(stop.purchases, id: \.item) { buy in
                let price = review.quote.stops[safe: index]?.limits?.purchases.first { $0.item == buy.item }
                let capped = buy.unitCeiling < VoyageItinerary.maximumQuantity
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 8) {
                        CommodityIcon(id: buy.item, size: 24)
                        ConsoleStepper("Buy \(catalog.good(buy.item))", value: Binding(get: { buy.quantity }, set: { value in edit(buy.item) { $0.quantity = value } }),
                                       in: 1...max(1, hold)) { "\($0)" }
                            .accessibilityIdentifier("\(id).buy.\(buy.item.rawValue).quantity")
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle(isOn: Binding(
                            get: { capped },
                            set: { on in edit(buy.item) { $0.unitCeiling = on ? (price?.lastUnitPrice ?? 1) : VoyageItinerary.maximumQuantity } })) {
                            Text("Unit ceiling").font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.console)
                        if !capped {
                            // The quote's own last unit, or nothing when the plan can't price it.
                            Text(price.map { "No unit ceiling · last unit ≈\($0.lastUnitPrice.credits) at departure" }
                                 ?? "No unit ceiling · not priced")
                                .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                                .padding(.leading, 5)
                        } else {
                            ConsoleStepper("Most per unit", value: Binding(
                                get: { buy.unitCeiling }, set: { value in edit(buy.item) { $0.unitCeiling = max(1, value) } }),
                                           in: 1...999_999) { $0.credits + "/u" }
                        }
                    }
                    .padding(.leading, 32)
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
                Label("Buy goods at \(catalog.portName(port))", systemImage: "cart.badge.plus")
            }
            .planMenuFace()
            .disabled(goods.isEmpty)
            .accessibilityIdentifier("\(id).buy.add")
            .help("Plan a purchase at \(catalog.portName(port)) before this leg leaves. Nothing is bought until it departs.")
            EditRefusal(text: notice)
        }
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
    @State private var changing: StopWorkChange?
    @State private var notice: String?

    private var draft: VoyageDraft { review.draft }
    private var id: String { "plan.stop.\(index + 1)" }
    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        let from = catalog.portName(draft.itinerary.ports[index])
        let found = store.forecasts.suggestions(forLeg: index, of: draft)
        let options = found?.work(for: index, of: draft, state: store.state, catalog: catalog) ?? []
        VStack(alignment: .leading, spacing: 4) {
            Menu {
                ForEach(Array(options.enumerated()), id: \.offset) { _, plan in
                    Button(label(plan, asOf: found?.asOf)) { pick(plan, from: found) }
                        .accessibilityIdentifier("\(id).work.\(key(plan))")
                }
            } label: {
                Label("Work from \(from)", systemImage: "shippingbox")
            }
            .planMenuFace()
            .disabled(options.isEmpty)
            .accessibilityIdentifier("\(id).work")
            .help("Jobs, passengers and spot loads the plan projects at \(from) when this leg leaves. Nothing signs until it departs.")
            if options.isEmpty {
                Text("Nothing posted at \(from) is projected to fit this stop.")
                    .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            EditRefusal(text: notice)
        }
        .gameDialog(item: $changing) { item in
            item.dialog(catalog) { notice = item.apply(store) }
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
                                        held: found?.held, hull: found?.hull)
            // The stop’s own jobs and party are named by `assign` ("Replaces …").
            let lost = VoyageChoiceText.losses(draft, to: next.itinerary, catalog, sparing: draft.stops[safe: index]).all
            // A longer wait can move a window or latest-departure rule:
            // the edited plan's own quote says when the party's leg leaves.
            if let cabin = plan.cabin, next.stops[safe: index]?.waitSeconds != draft.stops[safe: index]?.waitSeconds,
               let leaves = store.forecasts.review(next).quote.stops[safe: index]?.leg?.departure, leaves > cabin.closesAt {
                let names = ListFormatter.localizedString(byJoining: cabin.parties.map(\.lead.name))
                notice = "\(names) must board by \(GameTimeText.stamp(cabin.closesAt)). With this wait and the stop’s departure rule the ship leaves \(catalog.portName(draft.itinerary.ports[index])) at \(GameTimeText.stamp(leaves)): a missed shift. Nothing changed."
                return
            }
            if names.isEmpty && lost.isEmpty { save(next, over: draft) } else {
                changing = StopWorkChange(index: index, shown: draft, next: next, names: names, drops: lost, plan: plan,
                                          witness: PlanWitness(store))
            }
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

/// Work picked for a later stop that changes the stop: what it adds,
/// every change it makes and the plan it was worked out from.
struct StopWorkChange: Equatable {
    let id = UUID()
    /// The stop's place on the route when asked.
    let index: Int
    let shown: VoyageDraft
    let next: VoyageDraft
    /// Each change, in the stop editor's own words.
    let names: [String]
    /// Planned work on other stops and backup loads the change gives up.
    let drops: [String]
    let plan: LoadPlan
    let witness: PlanWitness

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    /// Save exactly the change named, only onto the plan it was worked out
    /// from, for the same captain, hull, berth and signed freight.
    @MainActor func apply(_ store: GameStore) -> String? {
        if let why = witness.refusal(store) { return why }
        return store.editVoyage(from: shown) { $0 = next }.refusal
    }

    /// The work picked, in a line.
    static func subject(_ plan: LoadPlan, _ catalog: GameCatalog) -> String {
        if let cabin = plan.cabin {
            return "\(cabin.partyLabel) · \(seatCount(cabin.seats)) → \(catalog.portName(plan.destination)) · \(cabin.fare.credits) fare"
        }
        if let offer = plan.offer {
            return "\(offer.lane.name) · \(offer.quantity) × \(catalog.good(offer.commodity).lowercased()) → \(catalog.portName(offer.destination))"
        }
        return "Spot load · " + plan.purchases.map { "\($0.quantity) × \(catalog.good($0.commodity).lowercased())" }.joined(separator: ", ")
            + " → \(catalog.portName(plan.destination))"
    }

    @MainActor
    func dialog(_ catalog: GameCatalog, confirm: @escaping @MainActor () -> Void) -> GameDialog {
        let id = "plan.stop.\(index + 1)"
        let from = catalog.portName(shown.itinerary.ports[index])
        let now = RouteSketch(shown.itinerary, from: shown.origin)
        let after = RouteSketch(next.itinerary, from: next.origin, against: shown.itinerary)
        return GameDialog("Change this stop?", department: "Stop \(index + 1) · work from \(from)",
                          reading: "Plan · signs at departure", width: 620, identifier: "\(id).work.plate",
                          actions: [GameDialogAction("Add it and make these changes", id: "\(id).work.replace", role: .destructive,
                                                     help: "Plans \(VoyageChoiceText.route(after, catalog)). Nothing signs until the leg leaves \(from).") {
                              confirm()
                          }],
                          cancel: GameDialogCancel("Keep the plan as it is", id: "\(id).work.keep"))
            .emblem { PlanSubject(request: PlannerIntent(plan), target: plan.destination, catalog: catalog) }
            .details {
                VStack(alignment: .leading, spacing: 10) {
                    PlateField("Work") { Text(Self.subject(plan, catalog)).foregroundStyle(PortPalette.ink) }
                    RouteCard(title: "Now · keep the plan as it is", subtitle: "Current itinerary", route: now,
                              against: nil, role: nil, catalog: catalog)
                    RouteCard(title: "Add it and make these changes", subtitle: nil, route: after, against: now, role: .destructive,
                              catalog: catalog, drops: drops, changes: names)
                    if drops.isEmpty { PlateLine(.keeps, "Other stops keep their work.") }
                    PlateLine(.stays, "Cargo aboard and signed freight stay as they are.")
                }
            }
    }
}

/// Why an edit wasn't saved, under the control that made it.
struct EditRefusal: View {
    let text: String?

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 12)).foregroundStyle(PortPalette.warning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("plan.edit.refused")
        }
    }
}

// MARK: - Route instrument faces

/// A steel face for a borderless native menu. The menu stays an AppKit
/// pull-down: its items, identifiers, actions and keyboard handling are
/// native and choosing never moves through a button style. AppKit sizes the
/// clickable button to its title, so the face hugs it and never draws a
/// target the button does not cover.
struct PlanMenuFace: ViewModifier {
    var tone: Color = PortPalette.ink
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    /// Space between the native button and the edge of its face.
    static let inset = CGSize(width: 5, height: 3)

    func body(content: Content) -> some View {
        let plate = ClippedPlate(cut: 4)
        let firm = contrast == .increased
        content
            .menuStyle(.borderlessButton)
            .fixedSize()
            .foregroundStyle(tone)
            .padding(.horizontal, Self.inset.width).padding(.vertical, Self.inset.height)
            .background {
                plate.fill(LinearGradient(colors: [PortPalette.keyTop.opacity(0.8), PortPalette.keyBase],
                                          startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.6), radius: 0.5, y: 1)
                    .accessibilityHidden(true)
            }
            .overlay {
                plate.stroke(firm ? PortPalette.secondaryInk : PortPalette.emptyMeter, lineWidth: firm ? 1.5 : 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .modifier(ConsoleLight())
            .opacity(enabled ? 1 : 0.5)
    }
}

extension View {
    func planMenuFace(tone: Color = PortPalette.ink) -> some View {
        modifier(PlanMenuFace(tone: tone))
    }

    /// A raised steel key that keeps the plan's quiet: the flat keys it
    /// replaces made no sound, so neither does this one.
    func planKey(height: CGFloat = 28, selected: Bool = false) -> some View {
        buttonStyle(StationKeyStyle(selected: selected, height: height, expand: false))
            .environment(\.consoleSound, ConsoleSound())
    }
}
