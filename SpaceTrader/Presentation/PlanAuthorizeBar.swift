import GameCore
import SwiftUI

/// What one authorization buys, signs, boards and costs, in a line each.
/// The same words appear on the button the captain presses.
struct PlanTerms {
    let lines: [String]

    init(_ authorization: PlanAuthorization, review: VoyageReview, catalog: GameCatalog) {
        var lines: [String] = []
        for (index, leg) in authorization.legs.enumerated() {
            let stop = review.draft.stops[safe: index]
            let from = review.draft.itinerary.ports[safe: index].map { catalog.portName($0) } ?? ""
            var parts = ["\(from) → \(catalog.portName(leg.destination))"]
            for price in leg.purchases {
                parts.append("buy \(price.quantity) × \(catalog.good(price.item).lowercased()) ≈\(price.total.credits)")
            }
            if leg.fuelCost > 0 { parts.append("fuel ≈\(leg.fuelCost.credits)") }
            let jobs = (stop?.jobs ?? []).filter { leg.jobs.contains($0.id) }
            if !jobs.isEmpty { parts.append("sign " + jobs.map(\.lane.name).joined(separator: ", ")) }
            if let cabin = stop?.cabin, !leg.parties.isEmpty { parts.append("board " + cabin.partyLabel) }
            if let floor = leg.floor { parts.append(floor > 0 ? "sell spare ≥\(floor.credits)" : "sell spare cargo") }
            if !leg.departsNow, let time = leg.scheduled { parts.append("leaves " + GameTimeText.stamp(time)) }
            lines.append(parts.joined(separator: " · "))
        }
        self.lines = lines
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
                    if mode == .flight { fly(review) }
                    approve(review)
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

    @ViewBuilder private func fly(_ review: VoyageReview) -> some View {
        let catalog = store.catalog
        switch store.planAuthorization(.fly) {
        case .success(let shown):
            let terms = PlanTerms(shown, review: review, catalog: catalog)
            ForEach(terms.lines, id: \.self) { line in
                Text(line).font(.caption).foregroundStyle(PortPalette.secondaryInk).lineLimit(3)
            }
            Button {
                let result = store.flyPlan(shown)
                message = result.wasAccepted ? nil : result.refusal
                if result.wasAccepted { done?() }
            } label: {
                VStack(spacing: 2) {
                    Text("Fly to \(catalog.portName(shown.legs[0].destination)) now")
                    Text(shown.spend > 0 ? "Pays \(shown.spend.credits) for goods and fuel at departure" : "Nothing to buy first")
                        .font(.caption.bold())
                }
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 46))
            .accessibilityIdentifier("plan.fly")
            .consoleHelp("Buy the listed goods and fuel, sign the listed jobs, board the listed parties and depart, all at once. The rest of the plan stays for you.")
        case .failure(let rejection):
            Label(rejection.message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(PortPalette.warning)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("plan.blocked")
            if let wait = scheduledDeparture(review), store.state.orders.active == nil {
                Button("Wait at the dock until \(GameTimeText.stamp(wait))") {
                    let result = store.send(.advanceTime(to: wait))
                    message = result.wasAccepted ? nil : result.refusal
                }
                .buttonStyle(StationKeyStyle(height: 38))
                .disabled(store.state.isPaused)
                .accessibilityIdentifier("plan.wait")
                .consoleHelp("Advance time here. Prices and signing deadlines keep moving. You fly by hand when the leg is due.")
            }
        }
    }

    /// The first leg's scheduled departure, when it is valid but not due.
    private func scheduledDeparture(_ review: VoyageReview) -> GameTime? {
        guard let first = review.quote.stops.first, first.issue == nil, !first.departsNow,
              let departure = first.departure, departure > store.state.currentTime else { return nil }
        return departure
    }

    @ViewBuilder private func approve(_ review: VoyageReview) -> some View {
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
                let terms = PlanTerms(shown, review: review, catalog: store.catalog)
                if mode == .orders {
                    ForEach(terms.lines, id: \.self) { line in
                        Text(line).font(.caption).foregroundStyle(PortPalette.secondaryInk).lineLimit(3)
                    }
                }
                Button {
                    let result = store.approvePlan(shown)
                    message = result.wasAccepted ? nil : result.refusal
                    if result.wasAccepted { done?() }
                } label: {
                    Text(chosen == count ? "Approve the whole route · up to \(shown.spend.credits)"
                         : "Approve \(chosen == 1 ? "the next leg" : "\(chosen) stops") · up to \(shown.spend.credits)")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(StationKeyStyle(primary: mode == .orders, height: 40))
                .accessibilityIdentifier("plan.authorize")
                .consoleHelp("Orders fly these stops with these limits. Later stops stay in the plan for you to fly or approve.")
            case .failure(let rejection):
                Text(rejection.message).font(.caption).foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("plan.authorize.blocked")
            }
        }
    }
}
