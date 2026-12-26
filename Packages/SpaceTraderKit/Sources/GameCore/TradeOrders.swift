import Foundation
import OrbitalMechanics

/// A maximum applies to *every* unit, including the last one up the price curve.
public struct PurchaseLimit: Codable, Equatable, Sendable {
    public var item: CommodityID
    public var quantity: Int
    public var unitCeiling: Int

    public init(item: CommodityID, quantity: Int, unitCeiling: Int) {
        self.item = item
        self.quantity = quantity
        self.unitCeiling = unitCeiling
    }
}

public struct LimitOrder: Codable, Equatable, Sendable {
    public var station: StationID
    public var buy: PurchaseLimit
    public var maximumSpend: Int
    public var through: GameTime

    public init(station: StationID, buy: PurchaseLimit, maximumSpend: Int, through: GameTime) {
        self.station = station
        self.buy = buy
        self.maximumSpend = maximumSpend
        self.through = through
    }
}

/// A second explicitly approved spot purchase for this ship and burn.
/// It shares the primary spending cap and reserve. A diversion never signs
/// another customer, changes an in-flight destination or sells an old hold.
public struct AlternateLoad: Codable, Equatable, Sendable {
    public var destination: StationID
    public var purchase: PurchaseLimit
    public var minimumProceeds, minimumNet: Int

    public init(destination: StationID, purchase: PurchaseLimit, minimumProceeds: Int, minimumNet: Int) {
        self.destination = destination
        self.purchase = purchase
        self.minimumProceeds = minimumProceeds
        self.minimumNet = minimumNet
    }
}

public indirect enum RouteResponse: Codable, Equatable, Sendable {
    case flexible(days: Int)
    case adaptive(AlternateLoad)
}

/// One specific departure. Never substitute a renewed posting, a new burn or
/// another hull. `spareCargo` is the captain's disposition of goods outside
/// the job: `.keep` (no sale floor) or `.sellUnits` with a floor that both
/// the departure forecast and the arrival sale must meet. A leg never stores
/// `.sell`; scheduling records the plan's explicit units, so loading more
/// later never enlarges the sale. A nil `spareCargo` is a pre-beta-23 order:
/// no floor keeps everything, a floor offers the whole hold.
public struct ScheduledLeg: Codable, Equatable, Sendable {
    public var origin: StationID
    public var destination: StationID
    public var burn: BurnProfile
    public var departure: GameTime
    public var latestDeparture: GameTime
    public var offer: FreightOffer?
    public var cabin: CabinReservation?
    public var purchases: [PurchaseLimit]
    public var maximumSpend: Int
    public var fuelReserve: Int
    public var minimumSpotProceeds: Int?
    public var spareCargo: SpareCargoDisposition?
    /// No additional permission means stop at the berth and report.
    public var response: RouteResponse?
    // Absent from beta 22 legs, which signed at most the direct job.
    private var throughJobs: [FreightOffer]?
    /// Ordinary jobs signed at this leg's real departure, on exactly these
    /// reviewed terms, and carried to their buyers here or at a later stop.
    /// Their cargo must be aboard or bought by this leg's purchases.
    public var through: [FreightOffer] {
        get { throughJobs ?? [] }
        set { throughJobs = newValue.isEmpty ? nil : newValue }
    }

    public var policyName: String {
        switch response { case nil: "Conservative"; case .flexible: "Flexible"; case .adaptive: "Adaptive" }
    }

    public var alternative: ScheduledLeg? {
        guard case .adaptive(let load) = response else { return nil }
        return ScheduledLeg(origin: origin, destination: load.destination, burn: burn, departure: departure,
                            latestDeparture: departure, purchases: [load.purchase], maximumSpend: maximumSpend,
                            fuelReserve: fuelReserve, minimumSpotProceeds: load.minimumProceeds,
                            spareCargo: .selling(CargoDisposal(selling: [load.purchase.item: load.purchase.quantity])))
    }

    public init(
        origin: StationID, destination: StationID, burn: BurnProfile, departure: GameTime,
        latestDeparture: GameTime, offer: FreightOffer? = nil, cabin: CabinReservation? = nil,
        purchases: [PurchaseLimit] = [],
        maximumSpend: Int, fuelReserve: Int = 0, minimumSpotProceeds: Int? = nil,
        spareCargo: SpareCargoDisposition? = nil, through: [FreightOffer] = []
    ) {
        self.origin = origin
        self.destination = destination
        self.burn = burn
        self.departure = departure
        self.latestDeparture = latestDeparture
        self.offer = offer
        self.cabin = cabin
        self.purchases = purchases
        self.maximumSpend = maximumSpend
        self.fuelReserve = fuelReserve
        self.minimumSpotProceeds = minimumSpotProceeds
        self.spareCargo = spareCargo
        self.through = through
    }

    /// Exact quote defaults. Keep what the plan keeps; offer exactly the
    /// units it sells, at no less than the displayed proceeds.
    public init(plan: LoadPlan) {
        let flight = plan.forecast.quote
        let date = GameTime(elapsedSeconds: flight.departureElapsedSeconds)
        let sale = plan.spareCargo.units ?? (plan.spareCargo == .keep ? .keepAll : plan.plannedSale)
        let proceeds = plan.forecast.manifest.forecastSales.filter { $0.kind == .spot }
            .reduce(Int128(0)) { $0 + Int128($1.proceeds) }
        self.init(
            origin: StationID(rawValue: flight.origin.rawValue), destination: plan.destination,
            burn: flight.burnProfile, departure: date,
            latestDeparture: [plan.offer?.acceptUntil, plan.cabin?.closesAt].compactMap { $0 }.min() ?? date,
            offer: plan.offer, cabin: plan.cabin,
            purchases: plan.purchases.map { PurchaseLimit(item: $0.commodity, quantity: $0.quantity, unitCeiling: $0.lastUnitPrice) },
            maximumSpend: Int(clamping: Int128(plan.cost) + Int128(plan.forecast.topUpCost)),
            minimumSpotProceeds: sale.keepsEverything ? nil : Int(clamping: proceeds)
        )
        spareCargo = .selling(sale)
    }

    /// The explicit units this leg sells, nil when it keeps its cargo or
    /// is a pre-beta-23 whole-hold order.
    public var saleUnits: CargoDisposal? { spareCargo?.units }

    /// The disposition the departure forecast records.
    var departureDisposition: SpareCargoDisposition {
        if let spareCargo { return spareCargo }
        return minimumSpotProceeds == nil ? .keep : .sell
    }

    /// The units this leg offers on arrival from `cargo`, the free hold
    /// left after any signed delivery. Nil keeps everything aboard.
    public func offered(from cargo: [CommodityID: Int]) -> [CommodityID: Int]? {
        guard minimumSpotProceeds != nil else { return nil }
        switch spareCargo {
        case nil, .sell?: return cargo
        case .keep?: return nil
        case .sellUnits(let units)?: return units.units
        }
    }
}

extension ScheduledLeg {
    /// Through jobs one departure may sign.
    public static let maximumThroughJobs = 4
}

public extension ScheduledLeg {
    /// How long a flexible leg may hold its departure for better terms:
    /// its approved days, cut short by its own latest departure. Zero
    /// means a tripped limit stops the leg at once.
    var departureWait: Int64 {
        guard case .flexible(let days) = response else { return 0 }
        let end = min(departure.addingDays(days), latestDeparture)
        return max(0, end.elapsedSeconds - departure.elapsedSeconds)
    }
}

public enum TradeInstruction: Codable, Equatable, Sendable {
    case purchase(LimitOrder)
    case route([ScheduledLeg])
    indirect case standing(StandingOrders)

    /// One bound for approved routes and authored itineraries.
    public static let maximumLegs = 6
    public static let maximumBuyDays = 365
    public static let maximumRouteDays = 50 * 365
}

public struct OrderEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case approved, departed, arrived, filled, stopped, cancelled, price, waiting
    }

    public let id: Int
    public let date: GameTime
    public let kind: Kind
    public let message: String
    /// Cash movement for just this entry. Inventory and burned fuel are
    /// valued separately on the voyage receipt.
    public let credits: Int
    public let signal: PriceWatch?
    /// Net at the intercept, before any subsequent manual sales.
    public let realizedNet: Int?
    public internal(set) var usedAlternate: Bool?
    /// The cash this entry moved, by kind; its `cash` is `credits`. Nil
    /// when nothing moved, and on entries written before beta 24.
    public let money: OrderMoney?
    /// Why the orders waited, stopped or ended here. Nil when the kind says
    /// it all, on older entries, and for a reason a newer build wrote.
    public let reason: OrderReason?
    /// The departure or first arrival this entry records.
    public let flight: OrderFlight?
    /// Set only on the departure and first arrival of a standing line's
    /// empty hop, never on a paying or spot flight.
    public let emptyLeg: EmptyLegEntry?

    enum CodingKeys: String, CodingKey {
        case id, date, kind, message, credits, signal, realizedNet, usedAlternate, money, reason, flight, emptyLeg
    }

    init(id: Int, date: GameTime, kind: Kind, message: String, credits: Int, signal: PriceWatch?,
         realizedNet: Int?, usedAlternate: Bool?, money: OrderMoney? = nil, reason: OrderReason? = nil,
         flight: OrderFlight? = nil, emptyLeg: EmptyLegEntry? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.message = message
        self.credits = credits
        self.signal = signal
        self.realizedNet = realizedNet
        self.usedAlternate = usedAlternate
        self.money = money
        self.reason = reason
        self.flight = flight
        self.emptyLeg = emptyLeg
    }

    /// Every beta 23 field reads as it always has. The records are
    /// explanations only: a reason or flight this build cannot read is
    /// dropped rather than refusing the save.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        date = try c.decode(GameTime.self, forKey: .date)
        kind = try c.decode(Kind.self, forKey: .kind)
        message = try c.decode(String.self, forKey: .message)
        credits = try c.decode(Int.self, forKey: .credits)
        signal = try c.decodeIfPresent(PriceWatch.self, forKey: .signal)
        realizedNet = try c.decodeIfPresent(Int.self, forKey: .realizedNet)
        usedAlternate = try c.decodeIfPresent(Bool.self, forKey: .usedAlternate)
        money = try c.decodeIfPresent(OrderMoney.self, forKey: .money)
        reason = (try? c.decodeIfPresent(OrderReason.self, forKey: .reason)) ?? nil
        flight = (try? c.decodeIfPresent(OrderFlight.self, forKey: .flight)) ?? nil
        emptyLeg = try c.decodeIfPresent(EmptyLegEntry.self, forKey: .emptyLeg)
    }
}

public struct CaptainOrders: Codable, Equatable, Sendable {
    public static let maximumWatches = 14
    static let historyLimit = 48
    public internal(set) var paused = false
    @OptionalSnapshot public internal(set) var active: OrderRun?
    @OptionalSnapshot public internal(set) var standing: StandingReport?
    /// A failed, uncommitted instruction may be edited while stopped at
    /// this berth. It has no authority to move cargo or advance time.
    @OptionalSnapshot public internal(set) var revision: OrderRun?
    /// The arrival whose final authorized sale fell short, and the stop
    /// entry that said so. Its spares wait at the berth for the captain;
    /// nothing is held for review. Read through `GameState.saleHeldAtBerth`.
    public internal(set) var unsoldArrival: UnsoldArrival?
    public internal(set) var watches: [PriceWatch] = []
    public private(set) var entries: [OrderEntry] = []
    public internal(set) var readThrough = 0
    /// Totals of the latest orders, counted entry by entry as they are
    /// written, so they survive the rolling log. Absent before beta 24.
    public private(set) var account: OrderAccount?
    public var unread: Int { entries.prefix { $0.id > readThrough }.count }
    public var latest: OrderEntry? { entries.first }

    enum CodingKeys: String, CodingKey {
        case paused, active, standing, revision, unsoldArrival, watches, entries, readThrough, account
    }

    /// Distinguish changes to the wallet from profit on goods actually
    /// delivered. The summary is immutable even if the hold is sold later.
    public var lastReport: OrderReport? {
        if active == nil, let summary = standing, let end = summary.end,
           entries.first(where: { $0.kind != .price })?.id == end.id {
            return OrderReport(last: end, duration: end.date.elapsedSeconds - summary.started.elapsedSeconds,
                               cashChange: summary.cashChange, legs: summary.arrived,
                               net: summary.arrived == 0 ? nil : summary.net)
        }
        guard active == nil, let end = entries.firstIndex(where: { $0.kind != .price }),
              let start = entries.firstIndex(where: { $0.kind == .approved }), start > end else { return nil }
        let actions = entries[end...start]
        let settled = actions.compactMap(\.realizedNet)
        return OrderReport(
            last: entries[end], duration: entries[end].date.elapsedSeconds - entries[start].date.elapsedSeconds,
            cashChange: Int(clamping: actions.reduce(Int128(0)) { $0 + Int128($1.credits) }),
            legs: settled.count,
            net: settled.isEmpty ? nil : Int(clamping: settled.reduce(Int128(0)) { $0 + Int128($1) })
        )
    }

    /// Write one log entry. Its `credits` are `money.cash`, so the log and
    /// the account always reconcile with the wallet.
    mutating func record(
        _ kind: OrderEntry.Kind, at date: GameTime, _ message: String,
        money: OrderMoney = OrderMoney(), reason: OrderReason? = nil, flight: OrderFlight? = nil,
        signal: PriceWatch? = nil, realizedNet: Int? = nil, emptyLeg: EmptyLegEntry? = nil
    ) {
        // Orders running from an older save start counting at this entry.
        if kind != .price && kind != .approved { openAccountIfNeeded() }
        let id = (latest?.id ?? 0) + 1
        let entry = OrderEntry(id: id, date: date, kind: kind, message: message,
                               credits: money.cash, signal: signal, realizedNet: realizedNet,
                               usedAlternate: kind == .departed ? active?.usedAlternate : nil,
                               money: money.isZero ? nil : money, reason: reason, flight: flight, emptyLeg: emptyLeg)
        entries.insert(entry, at: 0)
        standing?.account(entry)
        if kind == .approved, let run = active {
            account = OrderAccount(ship: run.ship, opened: id, fromApproval: true)
        }
        // Price alerts belong to no orders; anything else after the orders
        // ended, such as setting a held route aside, is not theirs either.
        if kind != .price, var open = account, open.closed == nil {
            open.totals.add(entry)
            if active == nil { open.closed = id }
            account = open
        }
        if entries.count > Self.historyLimit { entries.removeLast() }
    }

    /// Orders approved before accounts existed start counting at the next
    /// entry written, and say so. Called while they are still running,
    /// before that entry is written.
    private mutating func openAccountIfNeeded() {
        guard let run = active, account == nil || account?.closed != nil else { return }
        account = OrderAccount(ship: run.ship, opened: (latest?.id ?? 0) + 1, fromApproval: false)
    }

    /// The last approved leg or flight landed and settled: pause for the
    /// captain and close the account on that entry.
    mutating func finish() {
        active = nil
        paused = true
        if account?.closed == nil, let last = entries.first(where: { $0.kind != .price })?.id { account?.closed = last }
    }

    /// The captain cancelled the running orders.
    mutating func cancel(at date: GameTime, inFlight: Bool) {
        openAccountIfNeeded()
        active = nil
        record(.cancelled, at: date, inFlight ? "Remaining orders cancelled. The signed flight continues." : "Pending orders cancelled.",
               reason: .cancelled(inFlight: inFlight))
    }

    /// A limit buy filled: it ends and pauses for the captain. The fill
    /// entry that follows closes the account.
    mutating func endFilled() {
        openAccountIfNeeded()
        active = nil
        paused = true
    }

    /// Move the running orders by one lifecycle transition. A refused
    /// transition leaves them exactly as they were and fails the whole
    /// command: a broken invariant stops the clock on the last good
    /// checkpoint rather than being repaired in place.
    mutating func transitionActive(_ step: (inout OrderRun) throws -> Void) throws {
        guard var run = active else { throw CommandRejection(.invalidState, "There are no running orders.") }
        try step(&run)
        active = run
    }

    mutating func stop(at date: GameTime, _ message: String, money: OrderMoney = OrderMoney(),
                       reason: OrderReason? = nil, flight: OrderFlight? = nil, realizedNet: Int? = nil) {
        unsoldArrival = nil
        openAccountIfNeeded()
        // Only a docked route or buy is held. A leg in flight or awaiting
        // its sale has already spent; standing orders simply end.
        if let held = active?.heldForReview(message, at: date) { revision = held }
        // A local limit buy ends at an explicit decision point. A route
        // interruption relinquishes the accelerated clock to the berth.
        if case .purchase = active?.instruction { paused = true }
        active = nil
        record(.stopped, at: date, message, money: money, reason: reason, flight: flight, realizedNet: realizedNet)
    }
}

extension CaptainOrders {
    /// Running orders never decode as held, and a held order always does:
    /// one saved before review was its own phase is held as it stopped.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        paused = try c.decode(Bool.self, forKey: .paused)
        let active = try c.decodeIfPresent(OrderRun.self, forKey: .active)
        if active?.isHeldForReview == true {
            throw DecodingError.dataCorruptedError(forKey: .active, in: c, debugDescription: "Running orders cannot be held for review.")
        }
        _active = OptionalSnapshot(wrappedValue: active)
        _standing = OptionalSnapshot(wrappedValue: try c.decodeIfPresent(StandingReport.self, forKey: .standing))
        do {
            _revision = OptionalSnapshot(wrappedValue: try c.decodeIfPresent(OrderRun.self, forKey: .revision)?.promotedToReview())
        } catch let issue as CommandRejection {
            throw DecodingError.dataCorruptedError(forKey: .revision, in: c, debugDescription: issue.message)
        }
        unsoldArrival = try c.decodeIfPresent(UnsoldArrival.self, forKey: .unsoldArrival)
        watches = try c.decode([PriceWatch].self, forKey: .watches)
        entries = try c.decode([OrderEntry].self, forKey: .entries)
        readThrough = try c.decode(Int.self, forKey: .readThrough)
        account = try c.decodeIfPresent(OrderAccount.self, forKey: .account)
    }
}

public struct UnsoldArrival: Codable, Equatable, Sendable {
    public let journey: JourneyID
    public let entry: Int
}

extension GameState {
    /// The docked arrival whose final authorized sale fell short, while
    /// that stop is still the latest order news and nothing is held or
    /// running. Its spare cargo is the captain's to sell or keep here.
    ///
    /// Once price alerts rotate every order entry out of the log, the stop
    /// is still the latest news only if the kept account closed on it, for
    /// the boarded ship, and it is older than every entry kept: any later
    /// approval opens a new account, and nothing else writes order news
    /// while this is held without first clearing it.
    public var saleHeldAtBerth: VoyageReceipt? {
        guard let held = orders.unsoldArrival, orders.revision == nil, orders.active == nil,
              let receipt = dockedReceipt, receipt.journey.id == held.journey else { return nil }
        if let news = orders.entries.first(where: { $0.kind != .price }) {
            return news.id == held.entry ? receipt : nil
        }
        guard let account = orders.account, account.closed == held.entry, account.ship == player.boardedShip?.id,
              let oldest = orders.entries.last?.id, held.entry < oldest else { return nil }
        return receipt
    }
}

public struct OrderReport: Equatable, Sendable {
    public let last: OrderEntry
    public let duration: Int64
    public let cashChange: Int
    public let legs: Int
    public let net: Int?
}

extension PurchaseLimit {
    func check(at station: StationID, for ship: ShipState, catalog: GameCatalog) throws {
        guard let definition = catalog.commodities[item], definition.cargoUnitsPerItem > 0,
              catalog.stations[station]?.marketRules[item] != nil else {
            throw CommandRejection(.unknownCommodity, "Select cargo traded at this station.")
        }
        guard quantity > 0, quantity <= ship.cargoCapacity / definition.cargoUnitsPerItem, unitCeiling > 0 else {
            throw CommandRejection(.invalidQuantity, "Choose a load that fits this ship and a positive unit limit.")
        }
    }
}

extension ScheduledLeg {
    func check(for ship: ShipState, catalog: GameCatalog) throws {
        guard origin != destination, catalog.stations[origin] != nil, catalog.stations[destination] != nil,
              catalog.hulls[ship.hull]?.burns.contains(burn) == true else {
            throw CommandRejection(.unavailableRoute, "Choose a reachable destination and a supported burn.")
        }
        guard departure >= .zero, departure <= latestDeparture else {
            throw CommandRejection(.deadlineMissed, "The selected window is past your latest departure.")
        }
        if let cabin {
            // An ordinary job may share the flight. A charter guest may not.
            if let offer, offer.lane.exclusiveCabin {
                let guest = offer.lane.passenger?.name ?? "The charter guest"
                throw CommandRejection(.offerUnavailable, "\(guest) has chartered the cabin on \(offer.lane.name). Fly public passengers on another leg.")
            }
            guard latestDeparture <= cabin.closesAt else {
                let who = cabin.parties.map(\.lead.name).joined(separator: ", ")
                throw CommandRejection(.offerUnavailable, "\(who.isEmpty ? "The party" : who) must board by \(cabin.closesAt.dayStamp). This leg may leave later.")
            }
            guard let hull = catalog.hulls[ship.hull] else {
                throw CommandRejection(.incompatibleHull, "This ship can’t carry passengers.")
            }
            try cabin.check(on: hull, ship: ship, from: origin, to: destination, at: departure)
        }
        if let offer {
            guard offer.hasConsistentTerms, offer.origin == origin, offer.destination == destination, offer.isOpen(at: departure),
                  latestDeparture <= offer.acceptUntil else {
                throw CommandRejection(.offerUnavailable, "The freight posting closes before this departure window.")
            }
        }
        let jobs = through
        guard jobs.count <= ScheduledLeg.maximumThroughJobs, Set(jobs.map(\.id)).count == jobs.count,
              !jobs.contains(where: { $0.id == offer?.id }) else {
            throw CommandRejection(.invalidState, "List each through job once, apart from the direct job.")
        }
        for job in jobs + (offer.map { [$0] } ?? []) {
            guard job.lane.accepts(catalog.hulls[ship.hull], on: ship) else {
                throw CommandRejection(.incompatibleHull, "Required for this job · \(job.lane.requirements(in: catalog))")
            }
        }
        for job in jobs {
            // Direct-only work keeps its own rules; see `throughFreightIssue`.
            // Only facts frozen in the offer are read here, so a later change
            // to supplier or project lists never invalidates saved orders.
            // Approval and signing check today's lists.
            guard job.eventID == nil, job.commission == nil, job.lane.passenger == nil, job.lane.requiredHull == nil else {
                throw CommandRejection(.offerUnavailable, "\(job.lane.name) flies direct to its buyer only.")
            }
            guard job.hasConsistentTerms, job.origin == origin, job.destination != origin, job.isOpen(at: departure),
                  latestDeparture <= job.acceptUntil, departure <= job.dueAt else {
                throw CommandRejection(.offerUnavailable, "\(job.lane.name) must be signed here before its posting closes.")
            }
        }
        guard maximumSpend >= 0, (0...ship.fuelCapacity).contains(fuelReserve),
              (minimumSpotProceeds ?? 0) >= 0, purchases.count <= catalog.commodities.count,
              Set(purchases.map(\.item)).count == purchases.count else {
            throw CommandRejection(.invalidQuantity, "Check the spending cap, reserve and cargo limits.")
        }
        switch spareCargo {
        case nil: break
        case .keep?:
            guard minimumSpotProceeds == nil else {
                throw CommandRejection(.invalidQuantity, "A leg that keeps its cargo has no sale floor.")
            }
        case .sell?:
            throw CommandRejection(.invalidQuantity, "Name the units to sell on arrival, or keep them all aboard.")
        case .sellUnits(let units)?:
            guard minimumSpotProceeds != nil, !units.keepsEverything,
                  units.isValid(in: catalog, capacity: ship.cargoCapacity) else {
                throw CommandRejection(.invalidQuantity, "Choose the cargo to sell on arrival, or keep it all aboard.")
            }
        }
        // Validate the whole group even on a paused save, before an
        // arrival is projected. Two products may draw on the same tanks.
        if !purchases.isEmpty {
            var load = ship
            load.lots = try purchases.map { buy in
                try buy.check(at: origin, for: ship, catalog: catalog)
                return CargoLot(commodity: buy.item, quantity: buy.quantity, unitCost: 0)
            }
            guard let hold = try? catalog.stowage(of: load), hold.generalFree >= (cabin?.baggage ?? 0) else {
                throw CommandRejection(.cargoFull, "These loads do not fit the ship’s cargo bays together.")
            }
        }
        switch response {
        case nil: break
        case .flexible(let days):
            guard (1...30).contains(days) else {
                throw CommandRejection(.invalidState, "Allow between one and thirty days for a retry.")
            }
        case .adaptive(let backup):
            guard cabin == nil, offer?.lane.passenger == nil, through.isEmpty, backup.minimumNet >= 0,
                  let other = alternative, other.destination != destination || other.purchases != purchases || offer != nil else {
                throw CommandRejection(.invalidState, "Choose a different spot load without passenger commitments.")
            }
            try other.check(for: ship, catalog: catalog)
        }
    }
}

extension OrderRun {
    /// A held route or buy is checked with `revision`; running orders
    /// without. The phase must be one this instruction reaches, and its
    /// facts must match the berth, flight or receipt it names.
    func check(in state: GameState, catalog: GameCatalog, revision: Bool = false, approving: Bool = false) throws {
        guard let vessel = state.player.boardedShip, vessel.id == ship, state.passage == nil,
              issued >= .zero, issued <= state.currentTime else {
            throw CommandRejection(.unknownShip, "The captain must be aboard the assigned ship.")
        }
        try checkPhase(held: revision)
        guard !approving || phase == .ready else { throw CommandRejection(.invalidState, "New orders start at the berth.") }
        switch instruction {
        case .standing(let terms):
            try checkStanding(terms, in: state, catalog: catalog, vessel: vessel, approving: approving)
        case .purchase(let order):
            try order.buy.check(at: order.station, for: vessel, catalog: catalog)
            guard index == 0, !state.isTravelling, order.station == state.player.currentStation,
                  order.maximumSpend > 0, order.through > issued, order.through >= state.currentTime,
                  order.through <= issued.addingDays(TradeInstruction.maximumBuyDays) else {
                throw CommandRejection(.invalidState, "Set a local spending limit and an expiry within one year.")
            }
        case .route(let legs):
            try checkRoute(legs, in: state, catalog: catalog, vessel: vessel, revision: revision)
        }
    }

    private func checkRoute(_ legs: [ScheduledLeg], in state: GameState, catalog: GameCatalog,
                            vessel: ShipState, revision: Bool) throws {
        // Outcomes the captain already saw at approval. Each one closed in
        // that second on this hull; none is work these orders could carry.
        if let known = closedAtIssue {
            let carried = Set(legs.flatMap(\.through).map { Consignment.id(for: $0) })
                .union((state.player.ownedShips[ship]?.consignments ?? []).map(\.id))
            guard !known.isEmpty, known.count <= ConsignmentOutcome.retained, Set(known).count == known.count,
                  known.allSatisfy({ id in
                      !carried.contains(id)
                          && state.outcome(of: id).map { $0.at == issued && $0.ship == ship } ?? (issued < state.currentTime)
                  }) else {
                throw CommandRejection(.invalidState, "The orders list signed freight that did not close at approval.")
            }
        }
        // Without a matching saved plan the continuation is empty, so a
        // launch can only become stricter. `checkPhase` checks the flag's form.
        let end = issued.addingDays(TradeInstruction.maximumRouteDays)
        guard (1...TradeInstruction.maximumLegs).contains(legs.count), let leg, revision || state.currentTime <= end else {
            throw CommandRejection(.invalidState, "Approve one to \(TradeInstruction.maximumLegs) flights at a time.")
        }
        for (i, step) in legs.enumerated() {
            try step.check(for: vessel, catalog: catalog)
            if let backup = step.alternative, i + 1 < legs.count, backup.destination != step.destination {
                throw CommandRejection(.invalidState, "Only the last leg can divert to another port.")
            }
            guard step.departure >= issued, step.latestDeparture <= end,
                  i == 0 || (legs[i - 1].destination == step.origin && legs[i - 1].departure < step.departure) else {
                throw CommandRejection(.deadlineMissed, "Check the order of your ports and departure dates.")
            }
        }
        // A retried departure, wherever the leg is now, stays inside the
        // approved flexible window.
        if let retryDeparture {
            guard case .flexible(let days) = legs[index].response, retryDeparture > legs[index].departure,
                  retryDeparture <= min(legs[index].latestDeparture, legs[index].departure.addingDays(days)) else {
                throw CommandRejection(.invalidState, "The retry is outside the approved window.")
            }
        }
        switch phase {
        case .holdingSale(let next, _):
            guard case .flexible(let days) = leg.response, leg.minimumSpotProceeds != nil,
                  !state.isTravelling, state.player.currentStation == leg.destination,
                  let receipt = state.ledger.latest, receipt.journey.ship == ship,
                  receipt.journey.departedAt == leg.departure, receipt.journey.destination == leg.destination,
                  receipt.manifest.contract == leg.offer, receipt.journey.origin == leg.origin,
                  receipt.journey.arrivesAt <= state.currentTime, state.currentTime < next,
                  next <= receipt.journey.arrivesAt.addingDays(days) else {
                throw CommandRejection(.invalidState, "The pending sale has no matching arrival.")
            }
        case .flying(let journey, let departure):
            if departure == .alternate {
                guard let backup = original?.alternative, backup == leg else {
                    throw CommandRejection(.invalidState, "The diversion was not authorized.")
                }
            }
            guard let flight = state.activeJourney, flight.id == journey, flight.ship == ship,
                  flight.origin == leg.origin, flight.destination == leg.destination,
                  flight.burnProfile == leg.burn, flight.departedAt == leg.departure,
                  flight.manifest.contract == leg.offer, flight.manifest.passengers?.booking == leg.cabin,
                  leg.through.allSatisfy({ job in
                      let id = Consignment.id(for: job)
                      return state.player.ownedShips[ship]?.consignments.contains { $0.id == id } == true
                          || state.outcome(of: id)?.ship == ship
                  }),
                  flight.projectedArrivalFuel >= leg.fuelReserve,
                  flight.departedAt <= state.currentTime, state.currentTime < flight.arrivesAt,
                  flight.arrivesAt <= end else {
                throw CommandRejection(.invalidState, "The approved leg does not match the flight in progress.")
            }
        case .ready, .holdingDeparture, .review:
            let atOrigin = !state.isTravelling && state.player.currentStation == leg.origin
            let backInTime = state.beltFlight.map { $0.hub == leg.origin && $0.arrival <= leg.departure } ?? false
            guard atOrigin || backInTime, revision || state.currentTime <= leg.departure else {
                throw CommandRejection(.staleQuote, "That departure has passed. Review the route from your current port.")
            }
        case .seekingLoad:
            throw CommandRejection(.invalidState, "Only standing orders look for a load.")
        }
    }
}

public extension GameState {
    /// Validate even on a same-second reload or a paused save, when no
    /// simulation command would otherwise run.
    func checkOrders(catalog: GameCatalog) throws {
        try orders.active?.check(in: self, catalog: catalog)
        try orders.standing?.check(in: self, catalog: catalog)
        if let revision = orders.revision {
            guard orders.active == nil, !isTravelling else {
                throw CommandRejection(.invalidState, "The stopped order does not belong to this berth.")
            }
            try revision.check(in: self, catalog: catalog, revision: true)
        }
        guard orders.watches.count <= CaptainOrders.maximumWatches,
              Set(orders.watches.map(\.id)).count == orders.watches.count,
              orders.watches.allSatisfy({ $0.isValid(in: catalog) }),
              orders.entries.count <= CaptainOrders.historyLimit,
              orders.readThrough <= (orders.latest?.id ?? 0),
              orders.readThrough >= 0,
              orders.entries.allSatisfy({ entry in entry.date >= .zero && entry.date <= currentTime &&
                  entry.id > 0 && entry.id < Int.max - 1_000 && entry.credits != Int.min &&
                  (entry.money.map { $0.isValid && $0.cash == entry.credits } ?? true) &&
                  (entry.emptyLeg.map { $0.isValid && (entry.kind == .departed || entry.kind == .arrived) } ?? true) }),
              orders.account?.check(orders) ?? true,
              zip(orders.entries, orders.entries.dropFirst()).allSatisfy({ $0.id > $1.id && $0.date >= $1.date }) else {
            throw CommandRejection(.invalidState, "The captain’s orders or market watches are inconsistent.")
        }
    }
}
