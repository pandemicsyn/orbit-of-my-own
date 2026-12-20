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
        /// An ordinary job and public parties on one crossing. Both are
        /// signed only when the captain launches the selection.
        case mixed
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
        work = plan.offer != nil ? (plan.cabin != nil ? .mixed : .freight)
            : plan.cabin != nil ? .cabin : plan.purchases.isEmpty ? .carry : .spot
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
    /// The most mixed job-and-party quotes one desk prices. Jobs, boarding
    /// times, party groups and burns are tried in a fixed order, so the
    /// same dock always returns the same candidates.
    static let mixedQuoteLimit = 48

    /// Every departure a captain could review from this dock, for any hull.
    /// Public cabins on a single private berth are included for review. A
    /// full hold can still ride along with passengers. With `mixed`, an
    /// ordinary job and public parties bound for the same port are also
    /// priced together. Standing orders and surveys never call this.
    func onwardCandidates(using jobs: [JobPreview], mixed: Bool = true) -> [LoadPlan] {
        singleLoads(using: jobs, includeSingleSeat: true) + (mixed ? mixedLoads(using: jobs) : [])
    }

    /// An ordinary job plus public parties to the same port, leaving now
    /// or at the parties' next shift. Each is priced by `voyagePlan`, the
    /// launch's own check of seats, bags, mass, deadlines and charters. The
    /// only purchase is what the job lacks. When cargo beyond the job is
    /// aboard, both choices are priced: sell it at the projected bids, or
    /// keep it aboard at cost. Jobs are tried richest first, at most
    /// `perJob` quotes each and `limit` in all, so a busy board stays cheap.
    func mixedLoads(using jobs: [JobPreview], limit: Int = FreightDesk.mixedQuoteLimit,
                    perJob: Int = 12) -> [LoadPlan] {
        guard limit > 0, let ship = state.player.boardedShip, let hull = catalog.hulls[ship.hull],
              hull.passengerSeats > 0 else { return [] }
        let cabins = PassengerDesk(state: state, catalog: catalog, planner: planner)
        let offers = Dictionary(cabins.offers.filter { ports.contains($0.id) }.map { ($0.id, $0) }) { first, _ in first }
        guard !offers.isEmpty else { return [] }
        let open = jobs.filter { job in
            job.loadingIssue == nil && !job.offer.lane.exclusiveCabin && offers[job.offer.destination] != nil
        }.sorted { (a: JobPreview, b: JobPreview) -> Bool in
            let left = a.best?.forecast.net ?? Int.min, right = b.best?.forecast.net ?? Int.min
            return left != right ? left > right : a.offer.id < b.offer.id
        }
        var quotes = 0
        var plans: [LoadPlan] = []
        for job in open {
            guard let offer = offers[job.offer.destination] else { continue }
            var spent = 0
            let burns = profiles.filter { burn in hull.burns.contains(burn) && job.options.contains { $0.burnProfile == burn } }
            let times = Set(windows ? [state.currentTime, offer.nextShift] : [state.currentTime])
                .filter { $0 >= state.currentTime && job.offer.isOpen(at: $0) }.sorted()
            let buying = job.missing > 0 ? [job.offer.commodity: job.missing] : [:]
            let spare = ship.cargo.contains { $0.key != job.offer.commodity || $0.value > job.offer.quantity }
            let choices: [SpareCargoDisposition] = spare ? [.sell, .keep] : [.keep]
            // The job's own shortfall takes hold room first. Groups whose
            // bags still fit are tried before richer groups that cannot.
            let units = catalog.commodities[job.offer.commodity]?.cargoUnitsPerItem ?? 1
            for time in times {
                let room = state.passengerBaggageLimit(at: time, catalog: catalog) - job.missing * units
                let groups = cabins.combinations(for: offer, at: time).enumerated().sorted { a, b in
                    let fits = (a.element.baggage <= room, b.element.baggage <= room)
                    return fits.0 != fits.1 ? fits.0 : a.offset < b.offset
                }.map(\.element)
                for booking in groups.prefix(3) {
                    for burn in burns {
                        for choice in choices {
                            guard quotes < limit else { return plans }
                            guard spent < perJob else { break }
                            quotes += 1
                            spent += 1
                            let selection = VoyageSelection(destination: job.offer.destination, burn: burn, offer: job.offer,
                                                            cabin: booking, spareCargo: choice)
                            if let plan = try? state.voyagePlan(selection, departing: time, buying: buying,
                                                                catalog: catalog, planner: planner), plan.affordable {
                                plans.append(plan)
                            }
                        }
                    }
                }
            }
        }
        return plans
    }

    /// Advice for the hold as it is, and optionally after a previewed sale
    /// at this port. `selling` must be a desk for the same dock and time.
    /// Pass `keeping` to reuse candidates already priced for this desk.
    func onward(using jobs: [JobPreview], selling: FreightDesk? = nil, keeping: [LoadPlan]? = nil,
                mixed: Bool = true) -> OnwardAdvice {
        let kept = keeping ?? onwardCandidates(using: jobs, mixed: mixed)
        guard let selling else {
            return OnwardAdvice(keeping: kept, state: state, catalog: catalog)
        }
        let sold = selling.onwardCandidates(using: selling.jobs, mixed: mixed)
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

    /// Sell what the full sale sold, except `keep`, then requote the very
    /// same selection: job, parties, burn, departure and spare-cargo choice.
    /// Only the job's shortfall is bought. Nil when the smaller sale or the
    /// requote fails, or when the requote would change anything but the
    /// purchase: a lost party, another shift or a larger sale here.
    private func keepingGoods(_ keep: [CommodityID: Int], of sale: HoldSale, for plan: LoadPlan,
                              seats: Int) -> OnwardOption? {
        guard let port = state.player.currentStation, let ship = state.player.boardedShip, let offer = plan.offer else { return nil }
        var partial = state
        for (item, count) in sale.sold.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let units = count - keep[item, default: 0]
            guard units > 0 else { continue }
            guard (try? partial.clear(.sell, item, units, at: port, ship: ship.id, catalog: catalog)) != nil else { return nil }
        }
        let smaller = HoldSale(from: state, to: partial)
        guard smaller.sold.allSatisfy({ $0.value <= sale.sold[$0.key, default: 0] }),
              let held = partial.player.boardedShip else { return nil }
        let missing = max(0, offer.quantity - held.cargo[offer.commodity, default: 0])
        let departure = GameTime(elapsedSeconds: plan.forecast.quote.departureElapsedSeconds)
        guard let quote = try? partial.voyagePlan(VoyageSelection(plan: plan), departing: departure,
                                                  buying: missing > 0 ? [offer.commodity: missing] : [:],
                                                  catalog: catalog, planner: planner),
              quote.affordable, quote.offer == plan.offer, quote.cabin == plan.cabin,
              quote.forecast.quote.burnProfile == plan.forecast.quote.burnProfile,
              quote.forecast.quote.departureElapsedSeconds == plan.forecast.quote.departureElapsedSeconds
        else { return nil }
        return OnwardOption(quote, sale: smaller, seats: seats, retained: keep)
    }
}
