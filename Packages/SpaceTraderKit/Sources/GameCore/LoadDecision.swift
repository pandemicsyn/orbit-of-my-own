import Foundation

// One way to find, check and rank departures. The Ledger's next loads, the
// flight planner's suggestions and backups, and standing orders each
// generate candidates with `FreightDesk.loads(_:using:)` under their own
// `LoadScope`. The Ledger ranks them with `TradeAdvice`, whose filter is
// `LoadCriteria.ranking`. The planner orders them with `LoadMenu`. Standing
// orders check them against `LoadCriteria` and rank them in
// `FreightDesk.decide`, keeping the reason for each refusal. Nothing here
// signs, buys, sells or changes a price.

/// The kinds of work one consumer may be offered at a dock. A scope only
/// narrows what the board, the market and the launch already allow.
public struct LoadScope: Equatable, Sendable {
    public enum Jobs: Equatable, Sendable {
        case none
        /// Ordinary public freight: no story event, commission, passenger
        /// charter or construction delivery. The only jobs orders may sign.
        case ordinary
        /// Every job the board lets this ship haul, for the captain to review.
        case all
    }

    public enum Cabins: Equatable, Sendable {
        case none
        /// Public parties on hulls with more than one seat.
        case shared
        /// Public parties on any passenger hull, a single private berth included.
        case anyBerth
    }

    public var jobs: Jobs
    /// Buy here and sell at the destination. Goods already aboard are
    /// always offered to buyers when the hold has free cargo.
    public var spot: Bool
    public var cabins: Cabins
    /// Also price an ordinary job with public parties on one crossing,
    /// where `jobs` admits the job and `cabins` admits the parties' hull.
    public var mixed: Bool
    /// Propellant units a spot load must leave in the tank at arrival; with
    /// a reserve, the wallet must also cover its goods and that propellant.
    /// Jobs, cabins, mixed pairings and sales of goods already aboard are
    /// not held to it here: use `LoadCriteria` to hold every departure to it.
    /// A negative reserve is no line's terms: the scope then offers nothing.
    public var fuelReserve: Int

    public init(jobs: Jobs, spot: Bool, cabins: Cabins, mixed: Bool = false, fuelReserve: Int = 0) {
        self.jobs = jobs
        self.spot = spot
        self.cabins = cabins
        self.mixed = mixed
        self.fuelReserve = fuelReserve
    }

    /// The dock's own desk: recommendations, flight suggestions and backups.
    public static let desk = LoadScope(jobs: .all, spot: true, cabins: .shared)

    /// Next loads in the Ledger: every departure a captain could review,
    /// with job-and-party pairings when `mixed`.
    public static func review(mixed: Bool) -> LoadScope {
        LoadScope(jobs: .all, spot: true, cabins: .anyBerth, mixed: mixed)
    }

    /// A standing line: only the kinds of work its terms approve, one kind
    /// per departure. Only a mixed line that combines loads also pairs an
    /// ordinary job with public parties.
    public static func standing(_ line: StandingOrders) -> LoadScope {
        let work = line.work
        return LoadScope(jobs: work == .freight || work == .mixed ? .ordinary : .none,
                         spot: work == .market || work == .mixed,
                         cabins: work == .passengers || work == .mixed ? .anyBerth : .none,
                         mixed: work == .mixed && line.combinesLoads, fuelReserve: line.fuelReserve)
    }

    /// Whether this scope may offer a posted job at all.
    public func admits(_ offer: FreightOffer, catalog: GameCatalog) -> Bool {
        switch jobs {
        case .none: return false
        case .all: return true
        case .ordinary: return Self.ordinary(offer, catalog: catalog)
        }
    }

    /// Ordinary public freight: no story event, commission, passenger
    /// charter or construction delivery. Standing orders hold every job
    /// they fly, offered or restored, to this.
    static func ordinary(_ offer: FreightOffer, catalog: GameCatalog) -> Bool {
        offer.eventID == nil && offer.commission == nil && offer.lane.passenger == nil &&
            catalog.construction(for: offer.lane) == nil
    }
}

/// The first check a departure failed, in the order `LoadCriteria` applies
/// them. Every case before `belowFloor` means the departure is not funded.
public enum LoadRejection: Equatable, Sendable {
    /// The burn is out of range or the propellant is beyond the wallet.
    case unaffordable
    /// It leaves later and the consumer departs only now.
    case waits
    /// Some goods would find no buyer at the destination.
    case unsold
    /// The work is not a kind the consumer approved.
    case workNotApproved
    /// The burn would use propellant the arrival reserve protects, no ship
    /// is boarded to check it against, or the reserve, price or fuel aboard
    /// is impossible.
    case fuelReserve
    /// Goods and propellant bought here exceed the spending limit.
    case overBudget(spend: Int128)
    /// The forecast net, before service, misses the floor plus service.
    case belowFloor(net: Int)
    /// A spot-only priority, and this is not a spot load.
    case notSpot

    /// Rejected only after it was found funded: by its net or the priority.
    public var funded: Bool {
        switch self {
        case .belowFloor, .notSpot: return true
        default: return false
        }
    }
}

/// What a consumer requires of a departure before ranking it.
public struct LoadCriteria: Equatable, Sendable {
    /// Leave now; no departure that waits.
    public var immediate: Bool
    /// Every unit must have a buyer.
    public var fullySold: Bool
    /// The manifest must be a kind of work this line approved.
    public var work: StandingOrders.Work?
    /// The most goods plus propellant this departure may buy here. Nil
    /// skips the spending and reserve checks.
    public var spendLimit: Int?
    /// Propellant units the ship must still hold at arrival. With a
    /// `spendLimit`, keep it equal to the scope's own reserve.
    public var fuelReserve: Int
    /// The smallest forecast net, after `serviceCost`.
    public var minimumNet: Int?
    /// A repair already paid for this departure, counted against the net.
    public var serviceCost: Int
    /// Only buy-and-sell loads.
    public var spotOnly: Bool
    /// With `work` of `.mixed`, also accept one job and public parties on
    /// the same departure: see `StandingOrders.combinesLoads`. Without a
    /// catalog this cannot tell a construction delivery; pair it with a
    /// scope whose jobs are `.ordinary`, as `standing` does.
    public var combinesLoads: Bool

    public init(immediate: Bool = false, fullySold: Bool = false, work: StandingOrders.Work? = nil,
                spendLimit: Int? = nil, fuelReserve: Int = 0, minimumNet: Int? = nil, serviceCost: Int = 0,
                spotOnly: Bool = false, combinesLoads: Bool = false) {
        self.immediate = immediate
        self.fullySold = fullySold
        self.work = work
        self.spendLimit = spendLimit
        self.fuelReserve = fuelReserve
        self.minimumNet = minimumNet
        self.serviceCost = serviceCost
        self.spotOnly = spotOnly
        self.combinesLoads = combinesLoads
    }

    /// The ranking's own filter for `priority`.
    public static func ranking(_ priority: TradePriority, immediate: Bool) -> LoadCriteria {
        LoadCriteria(immediate: immediate, spotOnly: priority == .spot)
    }

    /// A standing line's limits for one departure: leave now, sell every
    /// unit, approved work only, within the budget left after `service`
    /// with the arrival reserve kept, and at or above the line's floor.
    public static func standing(_ line: StandingOrders, budget: Int, service: Int) -> LoadCriteria {
        LoadCriteria(immediate: true, fullySold: true, work: line.work, spendLimit: budget,
                     fuelReserve: line.fuelReserve, minimumNet: line.minimumNet, serviceCost: service,
                     spotOnly: line.priority == .spot, combinesLoads: line.combinesLoads)
    }

    /// The first check `plan` fails, or nil. `ship` and `propellantPrice`
    /// describe the dock it departs from; only the spending check reads them.
    public func rejection(of plan: LoadPlan, ship: ShipState?, propellantPrice: Int) -> LoadRejection? {
        if !plan.affordable { return .unaffordable }
        if immediate && plan.waitSeconds != 0 { return .waits }
        if fullySold && plan.forecast.unsold != 0 { return .unsold }
        if let work, !work.accepts(plan.forecast.manifest),
           !(combinesLoads && work == .mixed && StandingOrders.combined(plan.forecast.manifest)) { return .workNotApproved }
        if let spendLimit {
            guard let ship, let spend = plan.departureSpend(ship: ship, reserve: fuelReserve, propellantPrice: propellantPrice)
            else { return .fuelReserve }
            if spend > Int128(spendLimit) { return .overBudget(spend: spend) }
        }
        if let minimumNet, Int128(plan.forecast.net) < Int128(minimumNet) + Int128(serviceCost) {
            return .belowFloor(net: plan.forecast.net)
        }
        if spotOnly && !plan.isSpot { return .notSpot }
        return nil
    }
}

public extension LoadPlan {
    /// Goods plus the propellant bought at this dock so `reserve` units
    /// remain at arrival. Nil when the burn needs fuel the reserve protects,
    /// or for a negative reserve or price or a tank holding less than none
    /// or more than it can, which no dock, line or ship can have.
    func departureSpend(ship: ShipState, reserve: Int, propellantPrice: Int) -> Int128? {
        // Refuse impossible inputs before any arithmetic: with the reserve
        // and the fuel aboard inside the tank, nothing below can overflow.
        guard reserve >= 0, propellantPrice >= 0, reserve <= ship.fuelCapacity,
              ship.fuel >= 0, ship.fuel <= ship.fuelCapacity else { return nil }
        let required = forecast.quote.fuelRequired
        guard required <= ship.fuelCapacity - reserve else { return nil }
        let units = max(0, required + reserve - ship.fuel)
        return Int128(cost) + Int128(units) * Int128(propellantPrice)
    }
}

/// The departures one consumer may take from a dock, checked and ranked.
public struct LoadDecision: Sendable {
    public struct Rejected: Equatable, Sendable {
        public let plan: LoadPlan
        public let reason: LoadRejection
    }

    /// Every departure that met the criteria, best first for the priority.
    public let ranked: [LoadPlan]
    /// Every other generated departure with the first check it failed, in
    /// the desk's fixed generation order.
    public let rejected: [Rejected]
    /// The best forecast net, before service, among funded departures:
    /// those that failed nothing, or only the floor or the priority.
    public let bestFundedNet: Int?
}

extension FreightDesk {
    /// Every departure `scope` may offer from this dock, in the desk's fixed
    /// order. `jobs` reuses previews already priced for this desk. A
    /// negative reserve offers nothing.
    public func loads(_ scope: LoadScope, using jobs: [JobPreview]? = nil) -> [LoadPlan] {
        guard scope.fuelReserve >= 0 else { return [] }
        let work = scope.jobs == .none ? [] : (jobs ?? self.jobs).filter { scope.admits($0.offer, catalog: catalog) }
        let single = singleLoads(using: work, spot: scope.spot, cabins: scope.cabins != .none,
                                 includeSingleSeat: scope.cabins == .anyBerth, reserve: scope.fuelReserve)
        let seats = state.player.boardedShip.flatMap { catalog.hulls[$0.hull]?.passengerSeats(on: $0) } ?? 0
        let parties = scope.cabins == .anyBerth || (scope.cabins == .shared && seats > 1)
        return scope.mixed && parties ? single + mixedLoads(using: work) : single
    }

    /// Generate, check and rank departures for one consumer. `ledger`
    /// supplies the recent round trip the balanced ranking breaks ties on.
    /// Callers read it through `standingDepartures`, which keeps the
    /// scope's and the criteria's reserve the same.
    func decide(_ scope: LoadScope, criteria: LoadCriteria, priority: TradePriority,
                using jobs: [JobPreview]? = nil, ledger: VoyageLedger? = nil) -> LoadDecision {
        precondition(criteria.spendLimit == nil || criteria.fuelReserve == scope.fuelReserve,
                     "One departure is held to one arrival reserve.")
        let ship = state.player.boardedShip
        let price = state.player.currentStation.flatMap { catalog.stations[$0]?.services.propellantUnitPrice } ?? 0
        var passed: [LoadPlan] = [], rejected: [LoadDecision.Rejected] = []
        var best: Int?
        for plan in loads(scope, using: jobs) {
            let reason = criteria.rejection(of: plan, ship: ship, propellantPrice: price)
            if reason?.funded ?? true { best = max(best ?? plan.forecast.net, plan.forecast.net) }
            if let reason {
                rejected.append(.init(plan: plan, reason: reason))
            } else {
                passed.append(plan)
            }
        }
        let ranked = TradeAdvice(passed, ledger: ledger ?? state.ledger).ranked(priority, immediate: criteria.immediate)
        return LoadDecision(ranked: ranked, rejected: rejected, bestFundedNet: best)
    }
}

/// The flight planner's suggestion rules: by quoted rate, best first, equal
/// rates in the desk's order. One card per posted job and one spot load per
/// buyer. The license's first dispatch leads while it earns a profit.
public struct LoadMenu: Equatable, Sendable {
    public let lead: LoadPlan?
    public let jobs: [LoadPlan]
    public let spot: [LoadPlan]

    public init(_ loads: [LoadPlan], lead: FreightOffer? = nil) {
        let ranked = TradeAdvice.byRate(loads)
        var signed: Set<String> = [], ports: Set<StationID> = []
        let posted = ranked.filter { plan in plan.offer.map { signed.insert($0.id).inserted } ?? false }
        jobs = posted
        spot = ranked.filter { $0.isSpot && !$0.purchases.isEmpty && ports.insert($0.destination).inserted }
        self.lead = lead.flatMap { first in posted.first { $0.offer?.id == first.id && $0.forecast.net > 0 } }
    }
}

/// A spot load approved orders may fly instead if a final leg's own
/// departure fails, with its estimated net when approved.
public struct BackupOption: Equatable, Sendable {
    public let load: AlternateLoad
    public let net: Int
}

public extension GameTransferPlanner {
    /// Profitable spot loads `start` could fly in place of `leg`: one
    /// purchase, every unit sold, by quoted rate, on the leg's own burn,
    /// timing and reserve, at most one per buyer and never the leg's own
    /// load. Each is projected by the walk orders fly; it must land with an
    /// empty hold. The hold must be empty at `leg`'s origin.
    func backups(for leg: ScheduledLeg, from start: GameState, catalog: GameCatalog) -> [BackupOption] {
        guard start.player.currentStation == leg.origin, start.player.boardedShip?.cargo.isEmpty == true else { return [] }
        let desk = FreightDesk(state: start, catalog: catalog, planner: self, windows: false)
        var seen: Set<StationID> = []
        var options: [BackupOption] = []
        for plan in TradeAdvice.byRate(desk.loads(.desk)) where plan.isSpot && plan.purchases.count == 1
            && plan.forecast.unsold == 0 && plan.affordable {
            var candidate = ScheduledLeg(plan: plan)
            guard candidate.burn == leg.burn, let buy = candidate.purchases.first,
                  leg.offer != nil || leg.destination != candidate.destination || leg.purchases.first?.item != buy.item,
                  seen.insert(candidate.destination).inserted else { continue }
            candidate.departure = leg.departure
            candidate.latestDeparture = leg.departure
            candidate.fuelReserve = leg.fuelReserve
            guard let projection = try? project(candidate, from: start, catalog: catalog),
                  projection.net > 0, projection.arrival.player.boardedShip?.cargo.isEmpty == true,
                  let purchase = projection.purchases.first else { continue }
            let load = AlternateLoad(destination: candidate.destination,
                                     purchase: PurchaseLimit(item: buy.item, quantity: buy.quantity, unitCeiling: purchase.lastUnitPrice),
                                     minimumProceeds: projection.spotProceeds, minimumNet: 1)
            options.append(BackupOption(load: load, net: projection.net))
        }
        return options
    }
}
