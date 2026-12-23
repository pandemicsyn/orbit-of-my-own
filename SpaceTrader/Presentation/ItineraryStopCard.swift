import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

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
