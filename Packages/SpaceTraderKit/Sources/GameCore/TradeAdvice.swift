/// A ranking changes the shortlist only. It cannot authorize a purchase,
/// advance time, replace a contract or adjust a price.
public enum TradePriority: String, Codable, CaseIterable, Sendable {
    case balanced, daily, perTrip, spot
}

public extension LoadPlan {
    var isSpot: Bool { offer == nil && cabin == nil }
    /// Bookable now. A cabin-only departure's seats can be reserved for a
    /// later shift. A job, alone or with parties, is only signed at launch,
    /// so a waiting departure with a job is not ready until then.
    var readyToBook: Bool { waitSeconds == 0 || (cabin != nil && offer == nil) }
    var outlay: Int { cost + forecast.topUpCost }
}

/// Re-rank one immutable set of funded departures without another orbital
/// search. Quotes include any wait, fuel, FIFO basis and live buyer limits.
public struct TradeAdvice: Sendable {
    public let candidates: [LoadPlan]
    private let repeatedBuyer: StationID?

    public init(_ candidates: [LoadPlan], ledger: VoyageLedger) {
        self.candidates = candidates.filter(\.affordable)
        let recent = ledger.voyages.prefix(2)
        if recent.count == 2, let inbound = recent.first?.journey, let outbound = recent.last?.journey,
           inbound.ship == outbound.ship, inbound.destination == outbound.origin, inbound.origin == outbound.destination {
            repeatedBuyer = inbound.origin
        } else { repeatedBuyer = nil }
    }

    /// Show distinct buyers when possible. A second burn or cargo for the
    /// same port is useful when only one destination is within range. A
    /// projected loss never sits beside a profitable choice.
    public func shortlist(_ priority: TradePriority = .balanced, immediate: Bool = false) -> [LoadPlan] {
        shortlist(candidates, priority, immediate: immediate, plan: { $0 }, net: \.forecast.net, rate: \.forecast.ratePerDay)
    }

    public func ranked(_ priority: TradePriority, immediate: Bool = false) -> [LoadPlan] {
        ranked(candidates, priority, immediate: immediate, plan: { $0 }, net: \.forecast.net, rate: \.forecast.ratePerDay)
    }

    /// The same shortlist for outcomes built on these departures, such as
    /// a flight plus a sale at this port. Losses are judged on `net`.
    func shortlist<Outcome>(_ outcomes: [Outcome], _ priority: TradePriority, immediate: Bool,
                            plan: (Outcome) -> LoadPlan, net: (Outcome) -> Int,
                            rate: (Outcome) -> Double) -> [Outcome] {
        var options = ranked(outcomes, priority, immediate: immediate, plan: plan, net: net, rate: rate)
        guard let top = options.first else { return [] }
        if net(top) > 0 { options = options.filter { net($0) > 0 } }
        let first = plan(top)
        let second = options.first { plan($0).destination != first.destination } ?? options.dropFirst().first {
            let other = plan($0)
            return other.purchases != first.purchases || other.offer != first.offer || other.cabin != first.cabin ||
                other.forecast.quote.burnProfile != first.forecast.quote.burnProfile
        }
        return [top] + [second].compactMap { $0 }
    }

    /// Rank any outcome by its own total `net` and `rate`. Each outcome's
    /// departure supplies only timing, outlay and destination tie-breaks.
    func ranked<Outcome>(_ outcomes: [Outcome], _ priority: TradePriority, immediate: Bool,
                         plan: (Outcome) -> LoadPlan, net: (Outcome) -> Int,
                         rate: (Outcome) -> Double) -> [Outcome] {
        let criteria = LoadCriteria.ranking(priority, immediate: immediate)
        let options = outcomes.filter { criteria.rejection(of: plan($0), ship: nil, propellantPrice: 0) == nil }
        // Normalize across this ship's real opportunities. No hard-coded
        // stations, credit scale or advantage for a particular product.
        let bestNet = Double(max(1, options.lazy.map(net).max() ?? 1))
        let bestRate = max(0.001, options.lazy.map(rate).max() ?? 1)
        func value(_ item: Outcome) -> Double {
            switch priority {
            case .daily: return rate(item)
            case .perTrip: return Double(net(item))
            case .balanced, .spot:
                return 0.6 * Double(net(item)) / bestNet + 0.4 * rate(item) / bestRate
            }
        }
        // Sorting is stable. The desk enumerates catalog ids and burns in a
        // fixed order, so identical quotes survive reload and fast-forward.
        var ordered = options.sorted { lhs, rhs in
            let a = plan(lhs), b = plan(rhs)
            let positive = net(lhs) > 0
            if positive != (net(rhs) > 0) { return positive }
            if !positive {
                if a.readyToBook != b.readyToBook { return a.readyToBook }
                if net(lhs) != net(rhs) { return net(lhs) > net(rhs) }
            } else {
                if priority == .balanced && a.readyToBook != b.readyToBook { return a.readyToBook }
                let left = value(lhs), right = value(rhs)
                if left != right { return left > right }
            }
            if rate(lhs) != rate(rhs) { return rate(lhs) > rate(rhs) }
            if a.outlay != b.outlay { return a.outlay < b.outlay }
            if a.forecast.unsold != b.forecast.unsold { return a.forecast.unsold < b.forecast.unsold }
            return a.destination.rawValue < b.destination.rawValue
        }
        // After a round trip, break a close call in favor of a different
        // market only when it actually pays more per trip or per day.
        if priority == .balanced, let top = ordered.first, plan(top).destination == repeatedBuyer, net(top) > 0,
           let index = ordered.firstIndex(where: {
               plan($0).destination != repeatedBuyer && plan($0).readyToBook == plan(top).readyToBook &&
               value($0) >= 0.90 * value(top) && (net($0) > net(top) || rate($0) > rate(top))
           }) {
            ordered.insert(ordered.remove(at: index), at: 0)
        }
        return ordered
    }

    /// The flight planner's order: highest quoted rate first. The sort is
    /// stable, so equal rates keep the desk's fixed generation order.
    public static func byRate(_ plans: [LoadPlan]) -> [LoadPlan] {
        plans.sorted { $0.forecast.ratePerDay > $1.forecast.ratePerDay }
    }
}
