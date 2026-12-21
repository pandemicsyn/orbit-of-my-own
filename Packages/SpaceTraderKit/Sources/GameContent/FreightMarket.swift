import Foundation
import GameCore

extension ShippingNetwork {
    /// Public buyers' response to recent supply, rival haulers and the
    /// carrier season. See ECONOMY_PLAN.md#competing-for-public-freight
    /// before changing a value. Any change needs a new edition, with the
    /// replaced rules appended to `earlierFreightDemand`, so saved and
    /// signed postings are still checked against the rules that set them.
    var freightDemand: FreightDemandRules {
        FreightDemandRules(
            edition: 1,
            supplyPercent: 10, supplyLimit: 4, supplyRecoveryDays: 75,
            routePercent: 8, routeLimit: 5, routeRecoveryDays: 60, specialistShare: 25,
            seasonDays: 90, rivalPermille: 250, rivalPercent: -12, shortagePermille: 250, shortagePercent: 25,
            lowestPercent: -32, highestPercent: 40
        )
    }

    /// Editions released before `freightDemand`, oldest first. Never
    /// remove one: a career may hold a posting priced by it.
    var earlierFreightDemand: [FreightDemandRules] { [] }
}

/// One reason a public buyer moved base pay, short enough for a row.
public struct MarketRateReason: Equatable, Sendable, Identifiable {
    /// What the captain reads, with the share of base pay.
    public let text: String
    /// Exact counts and timing, for a tooltip and VoiceOver.
    public let detail: String
    public let percent: Int
    public var id: String { text }
}

public extension FreightOffer {
    /// A short label for a board row: the main cause behind the posted
    /// change, so a shortage stands out from a busy route.
    var demandTitle: String? {
        guard let demand, demand.isWellFormed else { return nil }
        let season = demand.season == .carrierShortage ? "Carrier shortage" : "Rival convoy"
        let causes = [("Busy route", demand.routePercent), ("Buyer stocked", demand.supplyPercent), (season, demand.seasonPercent)]
        let main = causes.filter { $0.1.signum() == demand.percent.signum() }
            .reduce(nil as (String, Int)?) { best, cause in
                guard let best, best.1.magnitude >= cause.1.magnitude else { return cause }
                return best
            }
        return "\(main?.0 ?? "Market rate") \(Self.signed(demand.percent))"
    }

    /// Why the buyer moved base pay, one short line per cause. An open
    /// posting's detail says how later postings recover. A receipt reads in
    /// the past tense: its rate was fixed when it was signed, whatever the
    /// board pays today.
    func demandReasons(in catalog: GameCatalog, settled: Bool = false,
                       port: ((StationID) -> String)? = nil) -> [MarketRateReason] {
        guard let demand, demand.isWellFormed else { return [] }
        let name = port ?? { id in
            catalog.stations[id].map { catalog.bodies[$0.body]?.displayName ?? $0.displayName } ?? id.rawValue
        }
        func days(_ count: Int) -> String { count == 1 ? "day" : "\(count) days" }
        let good = (catalog.commodities[commodity]?.displayName ?? commodity.rawValue).lowercased()
        let posted = settled ? " when posted" : ""
        // Later postings recover under the rules in force now, whatever
        // edition priced this one.
        let rules = settled ? nil : catalog.freightDemand
        var reasons: [MarketRateReason] = []
        if demand.supplyPercent != 0 {
            let loads = demand.recentShipments == 1 ? "1 recent load" : "\(demand.recentShipments) recent loads"
            let text = settled ? "\(name(destination)) still had your \(good)" : "\(name(destination)) still has your \(good)"
            var detail = "\(loads) from you, one per paid job"
            if let rules { detail += ". Later postings recover as the buyer uses one load every \(days(rules.supplyRecoveryDays))" }
            reasons.append(MarketRateReason(text: "\(text)\(posted) (\(Self.signed(demand.supplyPercent)))",
                                            detail: detail + ".", percent: demand.supplyPercent))
        }
        if demand.routePercent != 0 {
            let runs = demand.recentRuns == 1 ? "Your last run" : "Your \(demand.recentRuns) recent runs"
            // A crossing is one run, however many jobs it pays. Freight
            // carried through other stops counts on its posted ports.
            var detail = "\(runs) drew rival haulers. Each crossing counts once; freight via other stops counts on these ports"
            if let rules { detail += ". One run wears off every \(days(rules.routeRecoveryDays))" }
            reasons.append(MarketRateReason(
                text: "More haulers on \(name(origin))–\(name(destination))\(posted) (\(Self.signed(demand.routePercent)))",
                detail: detail + ".", percent: demand.routePercent))
        }
        if let season = demand.season, let end = demand.seasonEnds {
            let cause = season == .carrierShortage ? "Carrier shortage" : "Rival convoy"
            let day = end.elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds
            let detail = "Drawn for the season to day \(day)."
            reasons.append(MarketRateReason(
                text: "\(cause) at \(name(destination)) when posted (\(Self.signed(demand.seasonPercent)))",
                detail: detail, percent: demand.seasonPercent))
        }
        let total = Int128(demand.supplyPercent) + Int128(demand.routePercent) + Int128(demand.seasonPercent)
        if total != Int128(demand.percent) {
            let kind = demand.percent < 0 ? "discount" : "premium"
            let base = marketBasePay
            let paid = Int128(base) + Int128(demandAdjustment)
            let moves = settled ? "moved" : "moves"
            let added = settled ? "were added" : "are added"
            reasons.append(MarketRateReason(
                text: "Maximum \(kind) \(demand.percent.magnitude)% · \(paid.formatted()) of \(base.formatted()) cr catalog base",
                detail: "The causes add to \(Self.signed(total)), but the market \(moves) catalog base pay at most " +
                    "\(demand.percent.magnitude)%. Trade premiums, bonuses and guest fares \(added) separately.",
                percent: demand.percent))
        }
        return reasons
    }

    private static func signed(_ percent: some BinaryInteger) -> String {
        percent > 0 ? "+\(percent)%" : "−\(percent.magnitude)%"
    }
}
