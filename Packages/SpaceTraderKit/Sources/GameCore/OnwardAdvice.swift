import Foundation

/// The goods and money of a sale previewed at the current port, before the
/// next departure. Nothing is sold until the captain confirms a sale.
public struct HoldSale: Equatable, Sendable {
    public let sold: [CommodityID: Int]
    public let proceeds: Int
    /// FIFO cost of the goods that left the hold.
    public let basis: Int
    public var gain: Int { Int(clamping: Int128(proceeds) - Int128(basis)) }

    public init(from before: GameState, to after: GameState) {
        let start = before.player.boardedShip, end = after.player.boardedShip
        var sold: [CommodityID: Int] = [:]
        for (item, count) in start?.cargo ?? [:] {
            let left = end?.cargo[item, default: 0] ?? 0
            if count > left { sold[item] = count - left }
        }
        func cost(_ ship: ShipState?) -> Int128 {
            ship?.lots.reduce(Int128(0)) { $0 + Int128($1.quantity) * Int128($1.unitCost) } ?? 0
        }
        self.sold = sold
        proceeds = Int(clamping: Int128(after.player.credits) - Int128(before.player.credits))
        basis = Int(clamping: cost(start) - cost(end))
    }
}

/// How one recommended departure uses the ship. Labels only: the plan's
/// forecast is still the single source of the quoted flight net.
public struct OnwardOption: Equatable, Sendable {
    public enum Work: String, Sendable {
        /// A posted job, including a charter with a passenger.
        case freight
        /// Public passengers. Any cargo aboard is carried, not sold.
        case cabin
        /// Buy here and sell at the destination.
        case spot
        /// No new purchase. Find a buyer for goods already aboard.
        case carry
    }

    public let plan: LoadPlan
    public let work: Work
    /// The sale at this port the option assumes first. Nil keeps the hold.
    public let sale: HoldSale?
    /// Goods still aboard after landing: carried on purpose, or beyond the
    /// destination's warehouse room. Valued at cost, never at a hoped-for bid.
    public let kept: [CommodityID: Int]
    /// Public passengers in a single private berth. Advice never books
    /// them: the captain chooses, or a standing line whose work the captain
    /// set to passengers or mixed may sign them under its own limits.
    public let reviewOnly: Bool
    /// Goods this departure buys again after `sale` sold them here.
    public let rebuys: [CommodityID: Int]
    /// Goods held back from the port's sale because this job needs them.
    public let retained: [CommodityID: Int]

    public init(_ plan: LoadPlan, sale: HoldSale?, seats: Int, retained: [CommodityID: Int] = [:]) {
        self.plan = plan
        self.sale = sale
        self.retained = sale == nil ? [:] : retained.filter { $0.value > 0 }
        work = plan.offer != nil ? .freight : plan.cabin != nil ? .cabin : plan.purchases.isEmpty ? .carry : .spot
        var kept: [CommodityID: Int] = [:]
        for lot in plan.forecast.manifest.cargo { kept[lot.commodity, default: 0] += lot.quantity }
        for sold in plan.forecast.manifest.forecastSales { kept[sold.basis.commodity, default: 0] -= sold.basis.quantity }
        self.kept = kept.filter { $0.value > 0 }
        reviewOnly = plan.cabin != nil && seats == 1
        var rebuys: [CommodityID: Int] = [:]
        for buy in plan.purchases {
            let units = min(buy.quantity, sale?.sold[buy.commodity, default: 0] ?? 0)
            if units > 0 { rebuys[buy.commodity] = units }
        }
        self.rebuys = rebuys
    }

    /// The flight's quoted net plus the gain or loss of the sale it assumes.
    public var net: Int { Int(clamping: Int128(plan.forecast.net) + Int128(sale?.gain ?? 0)) }
    public var ratePerDay: Double {
        Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(max(1, plan.forecast.elapsedSeconds))
    }
    public var keepsCargo: Bool { !kept.isEmpty }
    /// Sells part of the hold here and keeps the rest for this job.
    public var partialSale: Bool { !retained.isEmpty }

    /// The same departure: job, cabin, destination, burn and time.
    func sameDeparture(as other: LoadPlan) -> Bool {
        plan.offer?.id == other.offer?.id && plan.cabin == other.cabin && plan.destination == other.destination &&
            plan.forecast.quote.burnProfile == other.forecast.quote.burnProfile &&
            plan.forecast.quote.departureElapsedSeconds == other.forecast.quote.departureElapsedSeconds
    }
}

/// Next loads for the dock the captain is standing at. Every option comes
/// from the board's desk, forecast and ranking, and none of it can sign,
/// buy or sell. With a previewed sale, both ways of handling the hold are
/// compared on one basis: goods kept aboard stay at their cost.
public struct OnwardAdvice: Sendable {
    public let keeping: TradeAdvice
    public let selling: TradeAdvice?
    public let sale: HoldSale?
    /// Jobs that would buy back goods the full sale sold here, priced again
    /// with those goods kept aboard and the rest of the hold sold.
    public let retained: [OnwardOption]
    private let seats: Int

    public init(keeping: [LoadPlan], state: GameState, catalog: GameCatalog,
                selling: [LoadPlan]? = nil, sale: HoldSale? = nil, retained: [OnwardOption] = []) {
        self.keeping = TradeAdvice(keeping, ledger: state.ledger)
        self.selling = selling.map { TradeAdvice($0, ledger: state.ledger) }
        self.sale = selling == nil ? nil : sale
        self.retained = selling == nil ? [] : retained
        seats = state.player.boardedShip.flatMap { catalog.hulls[$0.hull]?.passengerSeats } ?? 0
    }

    /// After the previewed sale when there is one, otherwise the hold as it
    /// is. Options are ranked and loss-filtered on their whole outcome: the
    /// flight plus the sale it assumes here, with any partial sale applied.
    public func shortlist(_ priority: TradePriority = .balanced, immediate: Bool = false,
                          sell: Bool? = nil) -> [OnwardOption] {
        let afterSale = sell ?? (selling != nil)
        guard let advice = afterSale ? selling : keeping else { return [] }
        return advice.shortlist(options(afterSale: afterSale), priority, immediate: immediate,
                                plan: \.plan, net: \.net, rate: \.ratePerDay)
    }

    public func ranked(_ priority: TradePriority, immediate: Bool = false, sell: Bool = false) -> [OnwardOption] {
        guard let advice = sell ? selling : keeping else { return [] }
        return advice.ranked(options(afterSale: sell), priority, immediate: immediate,
                             plan: \.plan, net: \.net, rate: \.ratePerDay)
    }

    private func options(afterSale: Bool) -> [OnwardOption] {
        ((afterSale ? selling : keeping)?.candidates ?? []).map { option($0, afterSale: afterSale) }
    }

    /// The best kept-hold option minus the best option after selling here,
    /// each including its own sale. Positive favors keeping the hold.
    public func keepAdvantage(_ priority: TradePriority = .balanced, immediate: Bool = false) -> Int? {
        guard selling != nil, let kept = shortlist(priority, immediate: immediate, sell: false).first,
              let sold = shortlist(priority, immediate: immediate, sell: true).first else { return nil }
        return Int(clamping: Int128(kept.net) - Int128(sold.net))
    }

    /// A departure that buys back goods sold here is replaced by keeping
    /// those goods when that nets more. The captain still chooses the sale.
    public func option(_ plan: LoadPlan, afterSale: Bool) -> OnwardOption {
        let full = OnwardOption(plan, sale: afterSale ? sale : nil, seats: seats)
        guard afterSale, !full.rebuys.isEmpty,
              let kept = retained.first(where: { $0.sameDeparture(as: plan) }), kept.net > full.net else { return full }
        return kept
    }
}

public extension FreightDesk {
    /// Every departure a captain could review from this dock, for any hull.
    /// Public cabins on a single private berth are included for review. A
    /// full hold can still ride along with passengers.
    func onwardCandidates(using jobs: [JobPreview]) -> [LoadPlan] {
        singleLoads(using: jobs, includeSingleSeat: true)
    }

    /// Advice for the hold as it is, and optionally after a previewed sale
    /// at this port. `selling` must be a desk for the same dock and time.
    /// Pass `keeping` to reuse candidates already priced for this desk.
    func onward(using jobs: [JobPreview], selling: FreightDesk? = nil, keeping: [LoadPlan]? = nil) -> OnwardAdvice {
        let kept = keeping ?? onwardCandidates(using: jobs)
        guard let selling else {
            return OnwardAdvice(keeping: kept, state: state, catalog: catalog)
        }
        let sold = selling.onwardCandidates(using: selling.jobs)
        let sale = HoldSale(from: state, to: selling.state)
        let seats = state.player.boardedShip.flatMap { catalog.hulls[$0.hull]?.passengerSeats } ?? 0
        var retained: [OnwardOption] = []
        for plan in sold where plan.offer != nil {
            let full = OnwardOption(plan, sale: sale, seats: seats)
            guard !full.rebuys.isEmpty, let variant = keepingGoods(full.rebuys, of: sale, for: plan, seats: seats),
                  variant.net > full.net else { continue }
            retained.append(variant)
        }
        return OnwardAdvice(keeping: kept, state: state, catalog: catalog,
                            selling: sold, sale: sale, retained: retained)
    }

    /// Sell what the full sale sold, except `keep`, then requote the same
    /// job and departure. Nil when the partial sale or quote fails.
    private func keepingGoods(_ keep: [CommodityID: Int], of sale: HoldSale, for plan: LoadPlan,
                              seats: Int) -> OnwardOption? {
        guard let port = state.player.currentStation, let ship = state.player.boardedShip, let offer = plan.offer else { return nil }
        var partial = state
        for (item, count) in sale.sold.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let units = count - keep[item, default: 0]
            guard units > 0 else { continue }
            guard (try? partial.clear(.sell, item, units, at: port, ship: ship.id, catalog: catalog)) != nil else { return nil }
        }
        let desk = FreightDesk(state: partial, catalog: catalog, planner: planner, windows: windows,
                               profiles: profiles, destinations: [plan.destination])
        guard let job = desk.jobs.first(where: { $0.offer.id == offer.id }), job.loadingIssue == nil else { return nil }
        let buying = job.missing > 0 ? [offer.commodity: job.missing] : [:]
        let flight = job.options.first {
            $0.burnProfile == plan.forecast.quote.burnProfile &&
                $0.departureElapsedSeconds == plan.forecast.quote.departureElapsedSeconds
        }
        guard let flight, let quote = try? partial.loadPlan(for: flight, buying: buying, offer: offer, catalog: catalog,
                                                           planner: planner), quote.affordable else { return nil }
        return OnwardOption(quote, sale: HoldSale(from: state, to: partial), seats: seats, retained: keep)
    }
}
