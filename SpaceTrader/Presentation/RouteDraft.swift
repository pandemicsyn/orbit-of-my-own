import GameCore
import OrbitalMechanics

/// Editing is local to the desk. Only the exact, reviewed instruction reaches
/// GameCore. Drafts never reserve a job, move a ship or enter a checkpoint.
struct RouteDraft {
    enum Timing: String, CaseIterable {
        case now = "Now"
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
    // Quote-following defaults stop moving once the captain edits a limit.
    private enum Limit { case unit, spend, sale }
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
        let spot = ranked.filter { $0.offer == nil && ports.insert($0.destination).inserted }
        choices = paid + spot
        // Match the first lead at the dock when it can still earn a profit.
        // An explicit planner selection always takes precedence.
        let opening = state.firstDispatch(in: catalog).flatMap { lead in
            paid.first { $0.offer?.id == lead.id && $0.forecast.net > 0 }
        }
        if let intent, let destination = intent.destination {
            leg = ScheduledLeg(
                origin: port, destination: destination, burn: intent.burn, departure: state.currentTime,
                latestDeparture: intent.job?.acceptUntil ?? state.currentTime, offer: intent.job,
                purchases: intent.purchase.map { [.init(item: $0.commodity, quantity: $0.quantity, unitCeiling: $0.lastUnitPrice)] } ?? [],
                maximumSpend: state.player.credits, minimumSpotProceeds: intent.job == nil && intent.purchase != nil ? 0 : nil
            )
            timing = intent.preferWindow ? .window : .now
        } else if let best = opening ?? paid.first(where: { $0.forecast.net > 0 }) ?? ranked.first {
            leg = ScheduledLeg(plan: best)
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

    var hasExtras: Bool {
        ship.lots.reduce(0) { $0 + $1.quantity } + leg.purchases.reduce(0) { $0 + $1.quantity } > (leg.offer?.quantity ?? 0)
    }

    var limitWarning: String? {
        guard let projection else { return issue }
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
        timing = .now
        pinned = [.unit, .spend, .sale]
        recalculate()
    }

    mutating func use(_ plan: LoadPlan) {
        leg = ScheduledLeg(plan: plan)
        pinned.removeAll()
        timing = .now
        recalculate()
    }

    mutating func chooseDestination(_ destination: StationID) {
        leg.destination = destination
        pinned.remove(.sale)
        leg.offer = nil
        if timing == .latest { timing = .now }
        leg.minimumSpotProceeds = nil
        recalculate()
    }

    mutating func chooseItem(_ item: CommodityID?) {
        leg.offer = nil
        if timing == .latest { timing = .now }
        pinned.remove(.unit)
        pinned.remove(.sale)
        leg.purchases = item.map { [PurchaseLimit(item: $0, quantity: 1, unitCeiling: 1)] } ?? []
        leg.minimumSpotProceeds = item == nil ? nil : 0
        recalculate()
    }

    mutating func setTiming(_ value: Timing) { timing = value; recalculate() }
    mutating func setDelay(_ value: Int) { delay = value; recalculate() }
    mutating func setBurn(_ value: BurnProfile) { leg.burn = value; recalculate() }
    mutating func setQuantity(_ value: Int) {
        guard !leg.purchases.isEmpty else { return }
        leg.purchases[0].quantity = value
        recalculate()
    }

    mutating func setReserve(_ value: Int) {
        leg.fuelReserve = value
        recalculate()
    }

    mutating func setSpotSale(_ sell: Bool) {
        leg.minimumSpotProceeds = sell ? 0 : nil
        pinned.remove(.sale)
        recalculate()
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

    mutating func matchQuote() {
        pinned.removeAll()
        refreshDefaults()
    }

    private mutating func refreshDefaults() {
        guard let projection else { return }
        if !pinned.contains(.spend) { leg.maximumSpend = projection.spend }
        if !pinned.contains(.unit), let price = projection.purchases.first?.lastUnitPrice, !leg.purchases.isEmpty {
            leg.purchases[0].unitCeiling = price
        }
        if !pinned.contains(.sale), leg.minimumSpotProceeds != nil { leg.minimumSpotProceeds = projection.spotProceeds }
    }

    private mutating func recalculate() {
        projection = nil
        issue = nil
        window = try? planner.window(for: leg, from: start, catalog: catalog)
        latest = leg.offer == nil ? nil : try? planner.latestDeparture(for: leg, from: start, catalog: catalog)
        switch timing {
        case .now: leg.departure = start.currentTime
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
        leg.latestDeparture = latest ?? leg.offer?.acceptUntil ?? leg.departure
        if let offer = leg.offer, leg.departure > leg.latestDeparture {
            issue = leg.departure > offer.acceptUntil
                ? "This window opens after the posting closes. Choose an earlier time or remove the contract."
                : "This burn would miss the deadline or cut into your reserve. Choose an earlier departure."
            return
        }
        do {
            projection = try planner.project(leg, from: start, catalog: catalog)
            refreshDefaults()
        } catch {
            issue = (error as? CommandRejection)?.message ?? "Cannot quote this load and burn together."
        }
    }
}

struct OrderRoute {
    private(set) var previous: [RouteDraft] = []
    var current: RouteDraft

    var rows: [RouteDraft] { previous + [current] }
    var instruction: TradeInstruction { .route(rows.map(\.leg)) }
    var net: Int { rows.reduce(0) { $0 + ($1.projection?.net ?? 0) } }
    var budget: Int { rows.reduce(0) { $0 + $1.leg.maximumSpend } }
    var duration: Int64 { rows.reduce(0) { $0 + ($1.projection?.duration ?? 0) } }
    var rate: Double { duration > 0 ? Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(duration) : 0 }
    var canAdd: Bool { current.projection != nil && rows.count < TradeInstruction.maximumLegs }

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
