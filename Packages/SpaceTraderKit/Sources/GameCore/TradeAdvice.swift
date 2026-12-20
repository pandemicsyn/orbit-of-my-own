/// A ranking changes the shortlist only. It cannot authorize a purchase,
/// advance time, replace a contract or adjust a price.
public enum TradePriority: String, Codable, CaseIterable, Sendable {
    case balanced, daily, perTrip, spot
}

public extension LoadPlan {
    var isSpot: Bool { offer == nil && cabin == nil }
    var readyToBook: Bool { waitSeconds == 0 || cabin != nil }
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
        var options = ranked(priority, immediate: immediate)
        guard let first = options.first else { return [] }
        if first.forecast.net > 0 { options = options.filter { $0.forecast.net > 0 } }
        let second = options.first { $0.destination != first.destination } ?? options.dropFirst().first {
            $0.purchases != first.purchases || $0.offer != first.offer || $0.cabin != first.cabin ||
                $0.forecast.quote.burnProfile != first.forecast.quote.burnProfile
        }
        return [first] + [second].compactMap { $0 }
    }

    public func ranked(_ priority: TradePriority, immediate: Bool = false) -> [LoadPlan] {
        let options = candidates.filter {
            (priority != .spot || $0.isSpot) && (!immediate || $0.waitSeconds == 0)
        }
        // Normalize across this ship's real opportunities. No hard-coded
        // stations, credit scale or advantage for a particular product.
        let bestNet = Double(max(1, options.lazy.map { $0.forecast.net }.max() ?? 1))
        let bestRate = max(0.001, options.lazy.map { $0.forecast.ratePerDay }.max() ?? 1)
        func value(_ plan: LoadPlan) -> Double {
            switch priority {
            case .daily: return plan.forecast.ratePerDay
            case .perTrip: return Double(plan.forecast.net)
            case .balanced, .spot:
                return 0.6 * Double(plan.forecast.net) / bestNet + 0.4 * plan.forecast.ratePerDay / bestRate
            }
        }
        // Sorting is stable. The desk enumerates catalog ids and burns in a
        // fixed order, so identical quotes survive reload and fast-forward.
        var plans = options.sorted { a, b in
            let positive = a.forecast.net > 0
            if positive != (b.forecast.net > 0) { return positive }
            if !positive {
                if a.readyToBook != b.readyToBook { return a.readyToBook }
                if a.forecast.net != b.forecast.net { return a.forecast.net > b.forecast.net }
            } else {
                if priority == .balanced && a.readyToBook != b.readyToBook { return a.readyToBook }
                let lhs = value(a), rhs = value(b)
                if lhs != rhs { return lhs > rhs }
            }
            if a.forecast.ratePerDay != b.forecast.ratePerDay { return a.forecast.ratePerDay > b.forecast.ratePerDay }
            if a.outlay != b.outlay { return a.outlay < b.outlay }
            if a.forecast.unsold != b.forecast.unsold { return a.forecast.unsold < b.forecast.unsold }
            return a.destination.rawValue < b.destination.rawValue
        }
        // After a round trip, break a close call in favor of a different
        // market only when it actually pays more per trip or per day.
        if priority == .balanced, let top = plans.first, top.destination == repeatedBuyer, top.forecast.net > 0,
           let index = plans.firstIndex(where: {
               $0.destination != repeatedBuyer && $0.readyToBook == top.readyToBook &&
               value($0) >= 0.90 * value(top) &&
               ($0.forecast.net > top.forecast.net || $0.forecast.ratePerDay > top.forecast.ratePerDay)
           }) {
            plans.insert(plans.remove(at: index), at: 0)
        }
        return plans
    }
}
