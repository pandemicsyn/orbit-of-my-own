import GameCore
import SwiftUI

/// What one authorization buys, signs, boards, sells, costs and risks, a
/// line per leg. A flight by hand never sells: the sale is the captain's at
/// the berth. Orders sell only where the captain authorized it. Money the
/// button already names is not repeated here.
struct PlanTerms {
    let lines: [String]
    /// Anything the button doesn't say: a backup, a sale. Empty if none.
    let summary: String

    init(_ authorization: PlanAuthorization, review: VoyageReview, catalog: GameCatalog) {
        let manual = authorization.kind == .fly
        let several = authorization.legs.count > 1
        var lines: [String] = []
        var sales: [String] = []
        for (index, leg) in authorization.legs.enumerated() {
            let from = review.draft.itinerary.ports[safe: index].map { catalog.portName($0) } ?? ""
            let to = catalog.portName(leg.destination)
            var parts = ["\(index + 1). \(from) → \(to) · \(leg.burn.rawValue.capitalized)"]
            if !leg.departsNow, let time = leg.scheduled {
                parts.append("leaves " + GameTimeText.stamp(time))
            } else if !leg.departsNow, let time = review.quote.stops[safe: index]?.leg?.departure {
                // It leaves when the leg before lands and waits: the time moves with the clock.
                parts.append("leaves ≈" + GameTimeText.stamp(time))
            }
            for price in leg.purchases {
                let ceiling = price.unitCeiling < VoyageItinerary.maximumQuantity ? " (≤\(price.unitCeiling.credits)/u)" : ""
                parts.append("buy \(price.quantity) × \(catalog.good(price.item).lowercased()) ≈\(price.total.credits)\(ceiling)")
            }
            parts.append(Self.fuel(leg))
            // A leg's own total only where it adds something: goods beside
            // the fuel already listed, or a cap above the quote.
            if several, !leg.followsQuote {
                parts.append("≈\(leg.spend.credits), limit \(leg.maximumSpend.credits)")
            } else if several, leg.spend != leg.fuelCost {
                parts.append("≈\(leg.spend.credits)")
            }
            if !leg.offers.isEmpty {
                parts.append("signs " + leg.offers.map {
                    "\($0.lane.name) (\($0.quantity) × \(catalog.good($0.commodity).lowercased()), base \($0.lane.payment.credits))"
                }.joined(separator: ", "))
            }
            if let cabin = leg.cabin {
                let pays = leg.payout.map { ", pays \($0.credits) on arrival" } ?? ""
                parts.append("boards \(cabin.partyLabel) (board by \(GameTimeText.stamp(cabin.closesAt)), base fares \(cabin.fare.credits)\(pays))")
            }
            func words(_ units: [CommodityID: Int]) -> String {
                units.filter { $0.value > 0 }.sorted { $0.key.rawValue < $1.key.rawValue }
                    .map { "\($0.value) × \(catalog.good($0.key).lowercased())" }.joined(separator: ", ")
            }
            let spare = words(leg.spare)
            if let floor = leg.floor {
                if manual {
                    let goods = spare.isEmpty ? "spare cargo" : spare
                    let stay = leg.spare.count == 1 || spare.isEmpty ? "stays" : "stay"
                    parts.append("you decide what to sell at \(to): \(goods) \(stay) aboard")
                    sales.append("You decide what to sell at \(to)")
                } else {
                    // Only the units named: the rest of the free hold stays.
                    let offered = leg.sale ?? leg.spare
                    let kept = leg.spare.merging(offered) { $0 - $1 }.filter { $0.value > 0 }
                    let goods = words(offered).isEmpty ? "spare cargo" : words(offered)
                    parts.append("orders sell \(goods) at \(to) ≈\(leg.spotProceeds.credits)" + (floor > 0 ? ", never below \(floor.credits)" : ""))
                    if !kept.isEmpty { parts.append("keeps \(words(kept)) aboard") }
                    sales.append("Orders sell \(goods) at \(to)")
                }
            } else if !spare.isEmpty {
                parts.append("keeps \(spare) aboard, unsold")
            }
            if !manual, case .flexible(let days)? = leg.response {
                if let why = leg.holds {
                    // Today's prices already miss this leg's limits: say what
                    // the retry does, and what happens if it doesn't recover.
                    parts.append("MAY NOT FLY: \(why) Orders hold this departure for up to \(days) \(days == 1 ? "day" : "days") for prices within your limits. If they don’t recover, orders stop at \(from) for your repair: nothing is bought, signed, boarded or sold, and the cargo aboard stays")
                    if leg.floorShort {
                        parts.append("if bids recover enough to leave but the sale at \(to) still falls short, the freight and fares are paid once on landing, the spare stays aboard, and after the same retry orders stop at \(to) for your repair")
                    }
                } else {
                    parts.append("retries for \(days) \(days == 1 ? "day" : "days") if terms fail")
                }
            }
            if manual, leg.floorShort {
                parts.append("bids at \(to) miss your sale floor today: flown by hand nothing is sold")
            }
            if !manual, case .adaptive(let load)? = leg.response {
                parts.append("if this departure fails, a backup flies instead to \(catalog.portName(load.destination)) and buys \(load.purchase.quantity) × \(catalog.good(load.purchase.item).lowercased()) at most \(load.purchase.unitCeiling.credits) a unit, within this leg’s \(leg.maximumSpend.credits)")
            }
            for item in review.quote.commitments where item.signedAtStop == index || (index == 0 && item.signedAtStop == nil) {
                guard case .delivered(let at) = item.status else {
                    if item.signedAtStop == index { parts.append("RISK: \(item.offer.lane.name) isn’t delivered on time") }
                    continue
                }
                let port = review.quote.stops[safe: at].map { catalog.portName($0.port) } ?? ""
                var line = "\(item.offer.lane.name) pays \(item.payment.credits) at \(port)"
                if let margin = item.dueMargin, margin < CoreLoopCommandHandler.gameDaySeconds { line += " (under a day to spare)" }
                parts.append(line)
            }
            lines.append(parts.joined(separator: " · "))
        }
        self.lines = lines
        var notes: [String] = []
        if !manual, authorization.hasBackup { notes.append("A backup may fly instead, within the same limit") }
        notes += sales
        summary = notes.joined(separator: " · ")
    }

    /// What the leg burns, what it buys first and the reserve it keeps:
    /// "fuel: buy 14 ≈154 · burns 50 · keeps 1 in reserve".
    static func fuel(_ leg: PlanAuthorization.Leg) -> String {
        var fuel: [String] = []
        if let bought = leg.fuelBought, bought > 0 {
            fuel.append("buy \(bought) ≈\(leg.fuelCost.credits)")
        } else if leg.fuelCost > 0 {
            fuel.append("buy ≈\(leg.fuelCost.credits)")
        }
        if let burned = leg.fuelUnits { fuel.append("burns \(burned)" + (fuel.isEmpty ? " from the tank" : "")) }
        if leg.fuelReserve > 0 { fuel.append("keeps \(leg.fuelReserve) in reserve") }
        return "fuel: " + (fuel.isEmpty ? "from the tank" : fuel.joined(separator: " · "))
    }
}

/// Fly the next leg by hand, or approve the first stops as orders. Each
/// press carries exactly the terms shown and is checked again against the
/// live dock first; nothing is bought or signed before the press. One
/// action leads: flying now when the leg is due, otherwise approving it.
struct PlanAuthorizeBar: View {
    enum Mode { case flight, orders }

    let store: GameStore
    let mode: Mode
    var openOrders: (() -> Void)?
    var done: (() -> Void)?
    @State private var prefix: Int
    @State private var message: String?
    @State private var showFlightTerms = false
    @State private var showOrderTerms = false

    init(store: GameStore, mode: Mode, prefix: Int = 1, openOrders: (() -> Void)? = nil, done: (() -> Void)? = nil) {
        self.store = store
        self.mode = mode
        self.openOrders = openOrders
        self.done = done
        _prefix = State(initialValue: prefix)
    }

    var body: some View {
        if let review = store.voyageReview(), !review.draft.stops.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if store.state.orders.active != nil {
                    Text("Orders are flying this ship. Cancel them in Orders to fly by hand or approve again.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .accessibilityIdentifier("plan.ordersActive")
                    if let openOrders {
                        Button("Review active orders", action: openOrders).buttonStyle(StationKeyStyle(primary: true))
                            .accessibilityIdentifier("plan.openOrders")
                    }
                } else {
                    let flown = mode == .flight ? store.planAuthorization(.fly) : nil
                    let canFly = if case .success? = flown { true } else { false }
                    if let flown { fly(review, flown) }
                    approve(review, leads: !canFly,
                            flyRefusal: flown.flatMap { if case .failure(let why) = $0 { why.message } else { nil } })
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(PortPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("plan.result")
                }
            }
            .onChange(of: review.draft.revision) { message = nil }
        }
    }

    /// The legs' full terms behind one labelled toggle per action.
    private func terms(_ terms: PlanTerms, label: String, shown: Binding<Bool>, always: Bool, id: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if !terms.summary.isEmpty {
                Text(terms.summary).font(.caption.bold()).foregroundStyle(PortPalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(id).summary")
            }
            if always || shown.wrappedValue {
                let lines = VStack(alignment: .leading, spacing: 3) {
                    ForEach(terms.lines, id: \.self) { line in
                        Text(line).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if Self.scrolls(terms) {
                    // Wordy terms scroll in a bounded box: the actions and
                    // departure stay in the window.
                    ScrollView { lines.frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: Self.termsHeight)
                        .accessibilityIdentifier("\(id).scroll")
                } else {
                    lines
                }
            }
            if !always {
                Button((shown.wrappedValue ? "Hide " : "Show ") + label) { shown.wrappedValue.toggle() }
                    .buttonStyle(.console).font(.caption.bold()).foregroundStyle(PortPalette.brass)
                    .accessibilityIdentifier("\(id).toggle")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private func fly(_ review: VoyageReview, _ result: Result<PlanAuthorization, CommandRejection>) -> some View {
        let catalog = store.catalog
        switch result {
        case .success(let shown):
            Button {
                let result = store.flyPlan(shown)
                message = result.wasAccepted ? nil : result.refusal
                if result.wasAccepted { done?() }
            } label: {
                VStack(spacing: 2) {
                    Text("Fly to \(catalog.portName(shown.legs[0].destination)) now")
                    Text(shown.spend > 0 ? "Pays ≈\(shown.spend.credits) for goods and fuel at departure" : "Nothing to buy first")
                        .font(.caption.bold())
                }
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 46))
            .guideTarget(Self.guided(store, shown))
            .accessibilityHint(Self.guided(store, shown) ? "Guided step: sign the job and fly it now." : "")
            .accessibilityIdentifier("plan.fly")
            .consoleHelp("By hand, now: buy the listed goods and fuel, sign the listed jobs, board the listed parties and depart, all at once. You decide what to sell when you arrive. The rest of the plan stays for you.")
            terms(PlanTerms(shown, review: review, catalog: catalog), label: "flight terms", shown: $showFlightTerms,
                  always: false, id: "plan.fly.terms")
        case .failure(let rejection):
            switch store.dockWait() {
            case .safe(let time)?:
                Label(rejection.message, systemImage: "clock")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plan.blocked")
                Button("Wait at the dock until \(GameTimeText.stamp(time))") {
                    let result = store.waitForDeparture(until: time, shown: review.draft)
                    message = result.wasAccepted ? nil : result.refusal
                }
                .buttonStyle(StationKeyStyle(height: 38))
                .disabled(store.state.isPaused)
                .accessibilityIdentifier("plan.wait")
                .consoleHelp("Advance time here. Prices keep moving. Nothing planned lapses before the leg is due. You fly by hand when it is due.")
            case .loses(let time, let why)?:
                // Waiting by hand loses the work: approving below is the one way.
                Text(why + " Approve it as orders now to hold today’s terms; it leaves \(GameTimeText.stamp(time)).")
                    .font(.caption).foregroundStyle(PortPalette.keyLight)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plan.wait.loses")
            case nil:
                Label(rejection.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plan.blocked")
            }
        }
    }

    @ViewBuilder private func approve(_ review: VoyageReview, leads: Bool, flyRefusal: String?) -> some View {
        let count = review.draft.stops.count
        let chosen = min(max(1, prefix), count)
        VStack(alignment: .leading, spacing: 6) {
            PrefixRow(title: mode == .orders ? "Approve" : leads ? "Approve as orders" : "Or approve as orders",
                      count: count, chosen: chosen) { prefix = $0 }
                .layoutPriority(1)
            switch store.planAuthorization(.approve(legs: chosen)) {
            case .success(let shown):
                Button {
                    let result = store.approvePlan(shown)
                    message = result.wasAccepted ? nil : result.refusal
                    if result.wasAccepted { done?() }
                } label: {
                    Text(Self.approveLabel(shown, chosen: chosen, count: count)).frame(maxWidth: .infinity)
                }
                .buttonStyle(StationKeyStyle(primary: mode == .orders || leads, height: 40))
                .accessibilityIdentifier("plan.authorize")
                .consoleHelp("Automated: orders fly these stops when due, within these limits, and sell only where a sale is set. Later stops stay in the plan for you to fly or approve.")
                terms(PlanTerms(shown, review: review, catalog: store.catalog), label: "order terms", shown: $showOrderTerms,
                      always: mode == .orders, id: "plan.terms")
            case .failure(let rejection):
                if rejection.message != flyRefusal {
                    Text(rejection.message).font(.caption).foregroundStyle(PortPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("plan.authorize.blocked")
                }
            }
        }
    }

    static let termsHeight: CGFloat = 132

    /// Terms taller than the box scroll rather than grow the footer; any
    /// that fit show in full, with no empty box. Rows are estimated at the
    /// narrowest footer column (about 70 caption characters a row).
    static func scrolls(_ terms: PlanTerms) -> Bool {
        terms.lines.reduce(0) { $0 + max(1, ($1.count + 69) / 70) } > 8
    }

    /// The prefix buttons' words: full when two or three fit, or a compact
    /// "1 2 3 … All" under "Order stops" for a longer route. The full words
    /// stay the accessibility label and help.
    static func prefixLabel(_ legs: Int, count: Int, compact: Bool) -> (shown: String, full: String) {
        let full = legs == count ? "Full route" : legs == 1 ? "Next leg" : "\(legs) stops"
        return (compact ? (legs == count ? "All" : "\(legs)") : full, full)
    }

    /// The guided first dispatch is flown here: a job on the first leg,
    /// ready to fly now.
    static func guided(_ store: GameStore, _ shown: PlanAuthorization) -> Bool {
        store.firstVoyage == .plan && shown.kind == .fly && shown.legs.first?.offers.isEmpty == false
    }

    /// The approve button's words: what it approves and the money, said
    /// once. A cap that authorizes more than the quote is named as the
    /// limit. A backup flies within its leg's cap.
    static func approveLabel(_ shown: PlanAuthorization, chosen: Int, count: Int) -> String {
        let what = chosen == count && count > 1 ? "the whole route" : chosen == 1 ? "the next leg" : "\(chosen) stops"
        let top = shown.ceiling
        let money = top > shown.spend ? "≈\(shown.spend.credits), up to \(top.credits)"
            : shown.spend > 0 ? "≈\(shown.spend.credits)" : "nothing to buy"
        return "Approve \(what) · \(money)"
    }
}

/// "Approve as orders" and how many stops: full words for two or three
/// stops, a compact "Order stops 1 2 3 … All" for a longer route. The full
/// words stay the accessibility label and help.
struct PrefixRow: View {
    let title: String
    let count: Int
    let chosen: Int
    let select: (Int) -> Void

    var body: some View {
        let compact = count > 3
        HStack(spacing: 6) {
            Text(title).font(.caption.bold()).foregroundStyle(PortPalette.secondaryInk)
                .lineLimit(1).fixedSize()
            Spacer(minLength: 2)
            if count > 1 {
                if compact {
                    Text("Order stops").font(.caption2).foregroundStyle(PortPalette.secondaryInk)
                        .lineLimit(1).fixedSize()
                }
                ForEach(1...count, id: \.self) { legs in
                    let label = PlanAuthorizeBar.prefixLabel(legs, count: count, compact: compact)
                    Button(label.shown) { select(legs) }
                        .buttonStyle(StationKeyStyle(selected: legs == chosen, height: 28, expand: false))
                        .fixedSize()
                        .accessibilityLabel(label.full)
                        .accessibilityAddTraits(legs == chosen ? .isSelected : [])
                        .consoleHelp("Approve \(legs == count ? "every stop" : legs == 1 ? "only the next leg" : "the first \(legs) stops") as orders.")
                        .accessibilityIdentifier("plan.prefix.\(legs)")
                }
            }
        }
    }
}
