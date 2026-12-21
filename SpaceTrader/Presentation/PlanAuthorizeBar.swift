import GameCore
import SwiftUI

/// What one authorization buys, signs, boards, sells, costs and risks, a
/// line per leg. A flight by hand never sells: the sale is the captain's at
/// the berth. Orders sell only where the captain authorized it.
struct PlanTerms {
    let lines: [String]
    /// One line for a compact desk: the money and the ceiling.
    let summary: String

    init(_ authorization: PlanAuthorization, review: VoyageReview, catalog: GameCatalog) {
        let manual = authorization.kind == .fly
        var lines: [String] = []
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
            if leg.fuelCost > 0 || leg.fuelUnits != nil {
                parts.append("fuel ≈\(leg.fuelCost.credits)" + (leg.fuelUnits.map { " for \($0) units" } ?? ""))
            }
            if leg.fuelReserve > 0 { parts.append("keeps reserve \(leg.fuelReserve)") }
            parts.append(leg.followsQuote ? "spends exactly the quote ≈\(leg.spend.credits)"
                         : "quote ≈\(leg.spend.credits), cap \(leg.maximumSpend.credits)")
            if !leg.offers.isEmpty {
                parts.append("signs " + leg.offers.map {
                    "\($0.lane.name) (\($0.quantity) × \(catalog.good($0.commodity).lowercased()), base \($0.lane.payment.credits))"
                }.joined(separator: ", "))
            }
            if let cabin = leg.cabin {
                let pays = leg.payout.map { ", pays \($0.credits) on arrival" } ?? ""
                parts.append("boards \(cabin.partyLabel) (board by \(GameTimeText.stamp(cabin.closesAt)), base fares \(cabin.fare.credits)\(pays))")
            }
            let spare = leg.spare.sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.value) × \(catalog.good($0.key).lowercased())" }.joined(separator: ", ")
            if let floor = leg.floor {
                let goods = spare.isEmpty ? "spare cargo" : spare
                if manual {
                    parts.append("no sale by hand: \(goods) stays aboard for you to sell at \(to)")
                } else {
                    parts.append("orders sell \(goods) at \(to) ≈\(leg.spotProceeds.credits)" + (floor > 0 ? ", never below \(floor.credits)" : ""))
                }
            } else if !spare.isEmpty {
                parts.append("keeps \(spare) aboard, unsold")
            }
            if !manual, case .flexible(let days)? = leg.response {
                parts.append("retries for \(days) \(days == 1 ? "day" : "days") if terms fail")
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
        var summary = manual ? "Pays ≈\(authorization.spend.credits) at departure"
            : authorization.ceiling > authorization.spend
                ? "Quote ≈\(authorization.spend.credits) · authorized up to \(authorization.ceiling.credits)"
                : "Authorized at the quote, ≈\(authorization.spend.credits)"
        if !manual, authorization.hasBackup { summary += " · a backup flies instead within the same limit" }
        if authorization.legs.contains(where: { $0.floor != nil }) {
            summary += manual ? " · no sale by hand" : " · sells spare cargo where set"
        }
        self.summary = summary
    }
}

/// Fly the next leg by hand, or approve the first stops as orders. Each
/// press carries exactly the terms shown and is checked again against the
/// live dock first; nothing is bought or signed before the press.
struct PlanAuthorizeBar: View {
    enum Mode { case flight, orders }

    let store: GameStore
    let mode: Mode
    var openOrders: (() -> Void)?
    var done: (() -> Void)?
    @State private var prefix = 1
    @State private var message: String?
    @State private var showTerms = false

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
                    if let flown { fly(review, flown) }
                    approve(review, flyRefusal: flown.flatMap { if case .failure(let why) = $0 { why.message } else { nil } })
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

    private func terms(_ terms: PlanTerms, always: Bool, id: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(terms.summary).font(.caption.bold()).foregroundStyle(PortPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("\(id).summary")
            if always || showTerms {
                ForEach(terms.lines, id: \.self) { line in
                    Text(line).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !always {
                Button(showTerms ? "Hide the full terms" : "Show the full terms") { showTerms.toggle() }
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
            terms(PlanTerms(shown, review: review, catalog: catalog), always: false, id: "plan.fly.terms")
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
            .accessibilityIdentifier("plan.fly")
            .consoleHelp("Buy the listed goods and fuel, sign the listed jobs, board the listed parties and depart, all at once. Nothing is sold by hand. The rest of the plan stays for you.")
        case .failure(let rejection):
            Label(rejection.message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(PortPalette.warning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("plan.blocked")
            switch store.dockWait() {
            case .safe(let time)?:
                Button("Wait at the dock until \(GameTimeText.stamp(time))") {
                    let result = store.waitForDeparture(until: time)
                    message = result.wasAccepted ? nil : result.refusal
                }
                .buttonStyle(StationKeyStyle(height: 38))
                .disabled(store.state.isPaused)
                .accessibilityIdentifier("plan.wait")
                .consoleHelp("Advance time here. Prices keep moving. Nothing planned lapses before the leg is due. You fly by hand when it is due.")
            case .loses(let time, let why)?:
                Text(why + " Waiting here by hand would lose it. Approving the next leg as orders now holds it at today’s terms and leaves \(GameTimeText.stamp(time)). Nothing is paid until it leaves.")
                    .font(.caption).foregroundStyle(PortPalette.keyLight)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plan.wait.loses")
                if case .success(let next) = store.planAuthorization(.approve(legs: 1)) {
                    Button("Approve the next leg now · leaves \(GameTimeText.stamp(time))") {
                        let result = store.approvePlan(next)
                        message = result.wasAccepted ? nil : result.refusal
                        if result.wasAccepted { done?() }
                    }
                    .buttonStyle(StationKeyStyle(primary: true, height: 40))
                    .accessibilityIdentifier("plan.wait.approve")
                }
            case nil:
                EmptyView()
            }
        }
    }

    @ViewBuilder private func approve(_ review: VoyageReview, flyRefusal: String?) -> some View {
        let count = review.draft.stops.count
        let chosen = min(max(1, prefix), count)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(mode == .flight ? "Or approve as orders" : "Approve").font(.caption.bold())
                    .foregroundStyle(PortPalette.secondaryInk)
                Spacer(minLength: 2)
                ForEach(1...count, id: \.self) { legs in
                    Button(legs == count && count > 1 ? "Full route" : legs == 1 ? "Next leg" : "\(legs) stops") { prefix = legs }
                        .buttonStyle(StationKeyStyle(selected: legs == chosen, height: 28, expand: false))
                        .accessibilityAddTraits(legs == chosen ? .isSelected : [])
                        .accessibilityIdentifier("plan.prefix.\(legs)")
                }
            }
            switch store.planAuthorization(.approve(legs: chosen)) {
            case .success(let shown):
                terms(PlanTerms(shown, review: review, catalog: store.catalog), always: mode == .orders, id: "plan.terms")
                Button {
                    let result = store.approvePlan(shown)
                    message = result.wasAccepted ? nil : result.refusal
                    if result.wasAccepted { done?() }
                } label: {
                    Text(Self.approveLabel(shown, chosen: chosen, count: count)).frame(maxWidth: .infinity)
                }
                .buttonStyle(StationKeyStyle(primary: mode == .orders, height: 40))
                .accessibilityIdentifier("plan.authorize")
                .consoleHelp("Orders fly these stops with these limits and sell only where a sale is set. Later stops stay in the plan for you to fly or approve.")
            case .failure(let rejection):
                if rejection.message != flyRefusal {
                    Text(rejection.message).font(.caption).foregroundStyle(PortPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("plan.authorize.blocked")
                }
            }
        }
    }

    /// The approve button's words: the quote, and the ceiling when a cap
    /// authorizes more. A backup flies within its leg's cap.
    static func approveLabel(_ shown: PlanAuthorization, chosen: Int, count: Int) -> String {
        let what = chosen == count && count > 1 ? "the whole route" : chosen == 1 ? "the next leg" : "\(chosen) stops"
        let top = shown.ceiling
        let money = top > shown.spend ? "≈\(shown.spend.credits), up to \(top.credits)" : "≈\(shown.spend.credits)"
        return "Approve \(what) · \(money)"
    }
}
