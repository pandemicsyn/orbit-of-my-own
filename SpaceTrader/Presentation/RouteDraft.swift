import GameCore
import OrbitalMechanics

/// Editing is local to the desk. Only the exact, reviewed instruction reaches
/// GameCore. Drafts never reserve a job, move a ship or enter a checkpoint.
struct RouteDraft {
    enum Timing: String, CaseIterable {
        case now = "Now"
        case shift = "Next shift"
        case delay = "Delay"
        case window = "Window"
        case latest = "Latest"
    }

    let start: GameState
    let catalog: GameCatalog
    let planner: GameTransferPlanner
    let choices: [LoadPlan]
    let ship: ShipState
    private(set) var timing: Timing = .now
    private(set) var delay = 10
    private(set) var window: GameTime?
    private(set) var latest: GameTime?
    private(set) var leg: ScheduledLeg
    private(set) var projection: LegProjection?
    private(set) var issue: String?
    private(set) var alternateProjection: LegProjection?

    struct BackupQuote {
        let load: AlternateLoad
        let net: Int
    }
    private let spotLoads: [ScheduledLeg]
    private(set) var alternatives: [BackupQuote] = []
    // Quote-following defaults stop moving once the captain edits a limit.
    // `goods` pins the per-good quantities offered on arrival.
    private enum Limit { case unit, spend, sale, goods }
    private var pinned = Set<Limit>()

    init?(state: GameState, catalog: GameCatalog, planner: GameTransferPlanner, intent: PlannerIntent? = nil) {
        guard let port = state.player.currentStation, !state.isTravelling, let ship = state.player.boardedShip,
              let hull = catalog.hulls[ship.hull], let burn = hull.burns.first else { return nil }
        start = state
        self.catalog = catalog
        self.planner = planner
        self.ship = ship
        // Calculate suggestions once per arrival, not on every keystroke.
        let desk = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false)
        let ranked = desk.singleLoads().sorted { $0.forecast.ratePerDay > $1.forecast.ratePerDay }
        var jobs: Set<String> = [], ports: Set<StationID> = []
        let paid = ranked.filter { plan in
            guard let job = plan.offer else { return false }
            return jobs.insert(job.id).inserted
        }
        let spot = ranked.filter { $0.offer == nil && $0.cabin == nil && ports.insert($0.destination).inserted }
        let cabins = PassengerDesk(state: state, catalog: catalog, planner: planner).departures
            .flatMap { [$0.now, $0.nextShift].compactMap { $0 } }
        choices = paid + cabins + spot
        spotLoads = ranked.compactMap { plan in
            guard plan.offer == nil, plan.cabin == nil, plan.purchases.count == 1,
                  plan.forecast.unsold == 0, plan.affordable else { return nil }
            return ScheduledLeg(plan: plan)
        }
        let service = hull.passengerSeats > 1 ? cabins.filter { $0.affordable && $0.forecast.net > 0 }
            .max { $0.forecast.ratePerDay < $1.forecast.ratePerDay } : nil
        // Match the first lead at the dock when it can still earn a profit.
        // An explicit planner selection always takes precedence.
        let opening = state.firstDispatch(in: catalog).flatMap { lead in
            paid.first { $0.offer?.id == lead.id && $0.forecast.net > 0 }
        }
        if let intent, let destination = intent.destination {
            leg = ScheduledLeg(
                origin: port, destination: destination, burn: intent.burn, departure: state.currentTime,
                latestDeparture: intent.job?.acceptUntil ?? intent.cabin?.closesAt ?? state.currentTime,
                offer: intent.job, cabin: intent.cabin,
                purchases: intent.purchase.map { [.init(item: $0.commodity, quantity: $0.quantity, unitCeiling: $0.lastUnitPrice)] } ?? [],
                maximumSpend: state.player.credits
            )
            timing = intent.cabin != nil ? (intent.boardingTime == nil ? .now : .shift) : (intent.preferWindow ? .window : .now)
            // Carry the plan's own disposition. A bare spot purchase offers
            // the goods bought for it. Nothing else aboard is sold unless the
            // plan or the captain named it, and a price is never permission.
            switch intent.sale {
            case .sellUnits(let units)?:
                // Only what this leg will actually have spare; never more.
                let held = units.limited(to: freeCargo)
                sell(held)
                if held != purchasedGoods { pinned.insert(.goods) }
            case .keep?:
                sell(nil)
            case .sell?, nil:
                if intent.job == nil, intent.cabin == nil, intent.purchase != nil { suggestSale() } else { sell(nil) }
            }
        } else if let best = service ?? opening ?? paid.first(where: { $0.forecast.net > 0 }) ?? ranked.first {
            leg = ScheduledLeg(plan: best)
            if best.cabin != nil && best.waitSeconds > 0 { timing = .shift }
        } else {
            let target = desk.flights.first.map { StationID(rawValue: $0.destination.rawValue) }
                ?? catalog.stations.keys.filter { $0 != port }.sorted { $0.rawValue < $1.rawValue }.first
            guard let target else { return nil }
            leg = ScheduledLeg(origin: port, destination: target, burn: burn, departure: state.currentTime,
                               latestDeparture: state.currentTime, maximumSpend: state.player.credits)
        }
        recalculate()
    }

    var spend: Int { projection?.spend ?? 0 }
    var availableBurns: [BurnProfile] {
        BurnProfile.allCases.filter { catalog.hulls[ship.hull]?.burns.contains($0) == true }
    }

    var availableTimings: [Timing] {
        if leg.cabin != nil { return [.now, .shift] }
        return Timing.allCases.filter { $0 != .shift && ($0 != .latest || leg.offer != nil) }
    }

    var hasExtras: Bool { !freeCargo.isEmpty }

    /// Free goods expected aboard at the destination before any sale: the
    /// hold plus this leg's purchases, less the signed delivery.
    var freeCargo: [CommodityID: Int] {
        var cargo = ship.cargo
        for buy in leg.purchases { cargo[buy.item, default: 0] += buy.quantity }
        if let offer = leg.offer { cargo[offer.commodity, default: 0] -= offer.quantity }
        return cargo.filter { $0.value > 0 }
    }

    /// The approved arrival sale in words, for summaries and logs.
    var saleSummary: String { leg.saleSummary(catalog: catalog) }

    var limitWarning: String? {
        guard let projection else { return issue }
        if case .adaptive(let backup) = leg.response {
            guard let other = alternateProjection else { return "Review the alternate load for this burn and window." }
            if other.spend > leg.maximumSpend { return "The alternate exceeds your spending cap." }
            if other.net < backup.minimumNet || other.spotProceeds < backup.minimumProceeds ||
                (other.purchases.first?.lastUnitPrice ?? 0) > backup.purchase.unitCeiling {
                return "The alternate is outside its limits and would stop today."
            }
        }
        if let order = leg.purchases.first, let price = projection.purchases.first?.lastUnitPrice, price > order.unitCeiling {
            return "Last unit quoted at \(price.credits). The unit limit would stop this leg."
        }
        if projection.spend > leg.maximumSpend { return "The load and fuel exceed your spending cap." }
        if let floor = leg.minimumSpotProceeds, projection.spotProceeds < floor {
            return "Expected spot proceeds are below your sale floor."
        }
        return nil
    }

    var description: String {
        if let cabin = leg.cabin { return cabin.seatLabel }
        if let offer = leg.offer { return offer.lane.name }
        if let load = leg.purchases.first { return "\(load.quantity) × \(catalog.good(load.item))" }
        return ship.lots.isEmpty ? "Empty transfer" : "Cargo aboard"
    }

    mutating func review(_ failed: ScheduledLeg) {
        leg = failed
        // Requote only while the captain is explicitly reviewing a stopped
        // leg. Never select a later posting or change the purchase limits.
        if let old = failed.offer,
           let current = start.board.offers.first(where: { $0.id == old.id }),
           current.origin == old.origin, current.destination == old.destination,
           current.commodity == old.commodity, current.quantity == old.quantity {
            leg.offer = current
        }
        timing = failed.cabin != nil && failed.departure > start.currentTime ? .shift : .now
        pinned = [.unit, .spend, .sale, .goods]
        recalculate()
    }

    mutating func use(_ plan: LoadPlan) {
        leg = ScheduledLeg(plan: plan)
        pinned.removeAll()
        timing = plan.cabin != nil && plan.waitSeconds > 0 ? .shift : .now
        recalculate()
    }

    mutating func chooseDestination(_ destination: StationID) {
        leg.response = nil
        leg.destination = destination
        pinned.remove(.sale)
        leg.offer = nil
        leg.cabin = nil
        if timing == .shift || timing == .latest { timing = .now }
        pinned.remove(.goods)
        sell(nil)
        if !leg.purchases.isEmpty { suggestSale() }
        recalculate()
    }

    mutating func chooseItem(_ item: CommodityID?) {
        leg.response = nil
        leg.offer = nil
        leg.cabin = nil
        if timing == .shift || timing == .latest { timing = .now }
        pinned.remove(.unit)
        pinned.remove(.sale)
        pinned.remove(.goods)
        leg.purchases = item.map { [PurchaseLimit(item: $0, quantity: 1, unitCeiling: 1)] } ?? []
        sell(nil)
        if item != nil { suggestSale() }
        recalculate()
    }

    mutating func setTiming(_ value: Timing) { timing = value; recalculate() }
    mutating func setDelay(_ value: Int) { delay = value; recalculate() }
    mutating func setBurn(_ value: BurnProfile) { leg.burn = value; recalculate() }
    mutating func setQuantity(_ value: Int) {
        guard !leg.purchases.isEmpty else { return }
        leg.purchases[0].quantity = value
        if leg.minimumSpotProceeds != nil {
            if !pinned.contains(.goods) { suggestSale() } else { clampSale() }
        }
        recalculate()
    }

    mutating func setReserve(_ value: Int) {
        leg.fuelReserve = value
        recalculate()
    }

    /// Turning the sale on suggests goods from the projected bids. It never
    /// offers the whole hold: each good must be chosen or suggested.
    mutating func setSpotSale(_ sell: Bool) {
        pinned.remove(.sale)
        pinned.remove(.goods)
        self.sell(nil)
        if sell { suggestSale() }
        recalculate()
    }

    /// Offer exactly `units` of one good on arrival, never more than is free.
    mutating func setSale(_ item: CommodityID, units: Int) {
        pinned.insert(.goods)
        let current = leg.minimumSpotProceeds == nil ? CargoDisposal.keepAll : leg.saleUnits ?? .everything(in: freeCargo)
        sell(current.setting(item, to: units).limited(to: freeCargo))
        recalculate()
    }

    /// A smaller load can leave less to sell than the captain chose. The
    /// sale only ever shrinks here.
    private mutating func clampSale() {
        guard let units = leg.saleUnits else { return }
        sell(units.limited(to: freeCargo))
    }

    /// The goods this leg buys, which a spot load exists to sell.
    private var purchasedGoods: CargoDisposal {
        var units: [CommodityID: Int] = [:]
        for buy in leg.purchases { units[buy.item, default: 0] += buy.quantity }
        return CargoDisposal(selling: units).limited(to: freeCargo)
    }

    /// Suggest the purchased goods, never other cargo and never by price.
    private mutating func suggestSale() { sell(purchasedGoods) }

    /// One place sets the leg's disposition: exact units with a floor, or
    /// keep everything with no floor.
    private mutating func sell(_ units: CargoDisposal?) {
        let sale = units ?? .keepAll
        leg.spareCargo = .selling(sale)
        leg.minimumSpotProceeds = sale.keepsEverything ? nil : (leg.minimumSpotProceeds ?? 0)
    }

    mutating func setSpend(_ value: Int) {
        pinned.insert(.spend)
        leg.maximumSpend = value
    }
    mutating func setFloor(_ value: Int) {
        pinned.insert(.sale)
        leg.minimumSpotProceeds = value
    }
    mutating func setCeiling(_ value: Int) {
        pinned.insert(.unit)
        if !leg.purchases.isEmpty { leg.purchases[0].unitCeiling = value }
    }

    /// The general load list can use a different burn for each destination.
    /// A fallback must work with the primary leg's actual timing and reserve.
    private func backupQuotes() -> [BackupQuote] {
        guard ship.cargo.isEmpty, leg.cabin == nil, leg.offer?.lane.passenger == nil else { return [] }
        var seen: Set<StationID> = []
        var quotes: [BackupQuote] = []
        for var candidate in spotLoads where candidate.burn == leg.burn {
            guard let buy = candidate.purchases.first,
                  leg.offer != nil || leg.destination != candidate.destination || leg.purchases.first?.item != buy.item,
                  seen.insert(candidate.destination).inserted else { continue }
            candidate.departure = leg.departure
            candidate.latestDeparture = leg.departure
            candidate.fuelReserve = leg.fuelReserve
            guard let quote = try? planner.project(candidate, from: start, catalog: catalog),
                  quote.net > 0, quote.arrival.player.boardedShip?.cargo.isEmpty == true,
                  let purchase = quote.purchases.first else { continue }
            let load = AlternateLoad(destination: candidate.destination,
                                     purchase: .init(item: buy.item, quantity: buy.quantity, unitCeiling: purchase.lastUnitPrice),
                                     minimumProceeds: quote.spotProceeds, minimumNet: 1)
            quotes.append(BackupQuote(load: load, net: quote.net))
        }
        return quotes
    }

    mutating func setResponse(_ response: RouteResponse?) {
        leg.response = response
        recalculate()
    }

    mutating func editBackup(_ edit: (inout AlternateLoad) -> Void) {
        if case .adaptive(var load) = leg.response {
            edit(&load)
            leg.response = .adaptive(load)
        }
    }

    mutating func matchQuote() {
        pinned.removeAll()
        refreshDefaults()
    }

    private mutating func refreshDefaults() {
        guard let projection else { return }
        if !pinned.contains(.spend) { leg.maximumSpend = max(projection.spend, alternateProjection?.spend ?? 0) }
        if !pinned.contains(.unit), let price = projection.purchases.first?.lastUnitPrice, !leg.purchases.isEmpty {
            leg.purchases[0].unitCeiling = price
        }
        if !pinned.contains(.sale), leg.minimumSpotProceeds != nil { leg.minimumSpotProceeds = projection.spotProceeds }
    }

    private mutating func recalculate() {
        projection = nil
        alternateProjection = nil
        alternatives = []
        issue = nil
        window = leg.cabin == nil ? try? planner.window(for: leg, from: start, catalog: catalog) : nil
        latest = leg.offer == nil ? nil : try? planner.latestDeparture(for: leg, from: start, catalog: catalog)
        switch timing {
        case .now: leg.departure = start.currentTime
        case .shift:
            guard let cabin = leg.cabin, cabin.nextShift >= start.currentTime, cabin.nextShift <= cabin.closesAt else {
                issue = "This party cannot wait for the next shift. Choose Now or change passengers."
                return
            }
            leg.departure = cabin.nextShift
        case .delay: leg.departure = start.currentTime.addingDays(delay)
        case .latest:
            guard let latest else {
                issue = "No departure can meet this deadline with the selected burn, load and reserve."
                return
            }
            leg.departure = latest
        case .window:
            guard let window else {
                issue = "No better window is available. Choose Now, Delay or another burn."
                return
            }
            leg.departure = window
        }
        leg.latestDeparture = latest ?? leg.offer?.acceptUntil ?? leg.cabin?.closesAt ?? leg.departure
        if case .flexible(let days) = leg.response, leg.offer == nil, leg.cabin == nil {
            leg.latestDeparture = leg.departure.addingDays(days)
        }
        if let cabin = leg.cabin, leg.departure < cabin.readyAt {
            issue = "This group arrives on the next shift. Wait for them or choose a group ready now."
            return
        }
        if let offer = leg.offer, leg.departure > leg.latestDeparture {
            issue = leg.departure > offer.acceptUntil
                ? "This window opens after the posting closes. Choose an earlier time or remove the contract."
                : "This burn would miss the deadline or cut into your reserve. Choose an earlier departure."
            return
        }
        do {
            projection = try planner.project(leg, from: start, catalog: catalog)
            alternatives = backupQuotes()
            if let other = leg.alternative {
                alternateProjection = try planner.project(other, from: start, catalog: catalog)
            }
            refreshDefaults()
        } catch {
            let message = (error as? CommandRejection)?.message ?? "Cannot quote this load and burn together."
            issue = projection == nil ? message : "Backup · " + message
        }
    }
}

struct OrderRoute {
    private(set) var previous: [RouteDraft] = []
    var current: RouteDraft

    var rows: [RouteDraft] { previous + [current] }
    /// The shared breakdown per stop and for the whole route. Nil until
    /// every leg has a quote.
    var accounts: VoyageAccounts? {
        let quotes = rows.compactMap(\.projection)
        return quotes.count == rows.count ? VoyageAccounts(projections: quotes, catalog: current.catalog) : nil
    }
    var instruction: TradeInstruction { .route(rows.map(\.leg)) }
    var net: Int { rows.reduce(0) { $0 + ($1.projection?.net ?? 0) } }
    var budget: Int { rows.reduce(0) { $0 + $1.leg.maximumSpend } }
    var duration: Int64 { rows.reduce(0) { $0 + ($1.projection?.duration ?? 0) } }
    var rate: Double { duration > 0 ? Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(duration) : 0 }
    var canAdd: Bool {
        let alternate = current.leg.alternative?.destination
        return current.projection != nil && current.issue == nil && rows.count < TradeInstruction.maximumLegs &&
            (alternate == nil || alternate == current.leg.destination)
    }

    mutating func add() {
        guard canAdd, let projected = current.projection,
              let next = RouteDraft(state: projected.arrival, catalog: current.catalog, planner: current.planner) else { return }
        previous.append(current)
        current = next
    }

    mutating func remove() {
        if let step = previous.popLast() { current = step }
    }
}
