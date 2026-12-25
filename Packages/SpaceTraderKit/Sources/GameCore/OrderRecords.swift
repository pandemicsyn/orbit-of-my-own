import Foundation

// Typed records behind the order log. Each is written once, where the
// engine made the decision or moved the money, and is read only to explain:
// nothing here authorizes, prices or chooses a departure. The text of each
// log entry stays as the player has always read it.

/// The cash one order log entry moved, by kind. `cash` is exactly that
/// entry's `credits`, so the log, its totals and the wallet reconcile:
///
///     cash = freight + fares + spot − spent − service
public struct OrderMoney: Codable, Equatable, Sendable {
    /// Goods, propellant and fees paid for a departure or a limit buy.
    public let spent: Int
    /// Authorized wear service before a standing departure. Cash out, and
    /// deducted from earned net.
    public let service: Int
    /// Signed freight pay received: direct jobs, through freight and a
    /// sponsored crate.
    public let freight: Int
    /// Passenger fares received, a charter guest's fare included.
    public let fares: Int
    /// Optional spot sales of cargo.
    public let spot: Int

    public init(spent: Int = 0, service: Int = 0, freight: Int = 0, fares: Int = 0, spot: Int = 0) {
        self.spent = spent
        self.service = service
        self.freight = freight
        self.fares = fares
        self.spot = spot
    }

    /// Committed payments: freight and fares, without spot sales.
    public var payments: Int { Self.sum(freight, fares) }
    /// Everything received: payments and spot sales.
    public var received: Int { Self.sum(freight, fares, spot) }
    /// The change to the wallet.
    public var cash: Int {
        Int(clamping: Int128(freight) + Int128(fares) + Int128(spot) - Int128(spent) - Int128(service))
    }
    public var isZero: Bool { self == OrderMoney() }

    /// Every amount the engine records is a payment in one direction: goods
    /// and fuel only cost, service only costs, pay and sales only pay.
    var isValid: Bool { [spent, service, freight, fares, spot].allSatisfy { $0 >= 0 } }

    /// A departure that changed the wallet by `cash` (negative when it
    /// spent), of which `service` paid for wear service.
    static func departure(cash: Int, service: Int = 0) -> OrderMoney {
        OrderMoney(spent: Int(clamping: -Int128(cash) - Int128(service)), service: service)
    }

    /// An arrival's committed payments, split between freight and fares as
    /// the receipt splits them, plus any spot sale made with it.
    static func arrival(_ receipt: VoyageReceipt?, firstArrival: Bool = true, spot: Int = 0) -> OrderMoney {
        guard let receipt, firstArrival else { return OrderMoney(spot: spot) }
        return OrderMoney(freight: receipt.freightPayment, fares: receipt.passengerFare, spot: spot)
    }

    fileprivate static func sum(_ values: Int...) -> Int {
        Int(clamping: values.reduce(Int128(0)) { $0 + Int128($1) })
    }
}

/// Why orders waited, stopped or ended. A refusal keeps the engine's own
/// rejection reason; the log text keeps the wording the player read.
public enum OrderReason: Codable, Equatable, Sendable {
    /// Standing orders found nothing to fly from this dock.
    case noDeparture(StandingShortfall)
    /// The departure was refused before anything was spent.
    case departureRefused(CommandRejectionReason)
    /// The approved sale at the berth fell short, or found no buyer. The
    /// spare cargo stayed aboard.
    case saleRefused(CommandRejectionReason)
    /// A standing landing settled below the authorized floor: `net` is
    /// after service.
    case settledBelowFloor(net: Int, floor: Int)
    /// A standing landing left cargo in the hold.
    case holdNotCleared
    /// Signed freight closed unpaid while the orders ran.
    case signedWorkClosed(ConsignmentOutcome.Kind)
    /// The next leg's departure passed while a sale waited.
    case departurePassed
    /// A posting the next leg signs changed or closed.
    case termsChanged
    /// A limit buy reached its expiry without filling.
    case buyExpired
    /// A limit buy was refused at the moment it would have filled.
    case buyRefused(CommandRejectionReason)
    /// Standing orders reached their cash target after this landing.
    case cashTarget(cash: Int, goal: Int)
    /// Every approved standing flight has landed.
    case flightsComplete(Int)
    /// Every approved route leg has landed. Planned stops and signed jobs
    /// still remaining are the captain's.
    case routeComplete(legs: Int, remainingStops: Int, signedAboard: Int)
    /// The captain cancelled. A flight underway finishes on its own terms,
    /// outside these orders.
    case cancelled(inFlight: Bool)
    /// A route held for review was set aside unflown.
    case setAside
}

/// The flight an entry is about, when it is about one.
public enum OrderFlight: Codable, Equatable, Sendable {
    /// Left the berth on `journey` for `destination`, forecast to net
    /// `forecastNet`: after service on a standing run, as quoted on a route.
    case departed(JourneyID, destination: StationID, forecastNet: Int)
    /// The first arrival of `journey`: its signed payments settled here,
    /// once. A sale retried later records no second landing.
    case landed(JourneyID)
}

/// Running totals for one set of orders, counted from the typed records
/// as they are written. They outlive the 48-entry log and its receipts.
public struct OrderTotals: Codable, Equatable, Sendable {
    public internal(set) var departures = 0
    /// First arrivals settled by these orders.
    public internal(set) var landings = 0
    /// Legs whose realized net is known: the landing and its approved sale
    /// both finished, or the orders stopped there.
    public internal(set) var settled = 0
    public internal(set) var waits = 0
    public internal(set) var spent = 0
    public internal(set) var service = 0
    public internal(set) var freight = 0
    public internal(set) var fares = 0
    public internal(set) var spot = 0
    /// The sum of every entry's `credits`.
    public internal(set) var cashChange = 0
    /// Realized net of the settled legs, before service.
    public internal(set) var realizedNet = 0

    public init() {}

    /// Earned net: realized net less the service these orders paid for.
    public var net: Int { Int(clamping: Int128(realizedNet) - Int128(service)) }
    public var payments: Int { OrderMoney.sum(freight, fares) }
    public var received: Int { OrderMoney.sum(freight, fares, spot) }
    public var isZero: Bool { self == OrderTotals() }

    mutating func add(_ entry: OrderEntry) {
        func plus(_ a: Int, _ b: Int) -> Int { Int(clamping: Int128(a) + Int128(b)) }
        switch entry.flight {
        case .departed?: departures = plus(departures, 1)
        case .landed?: landings = plus(landings, 1)
        case nil: break
        }
        if entry.kind == .waiting { waits = plus(waits, 1) }
        if let net = entry.realizedNet {
            settled = plus(settled, 1)
            realizedNet = plus(realizedNet, net)
        }
        if let money = entry.money {
            spent = plus(spent, money.spent)
            service = plus(service, money.service)
            freight = plus(freight, money.freight)
            fares = plus(fares, money.fares)
            spot = plus(spot, money.spot)
        }
        cashChange = plus(cashChange, entry.credits)
    }

    /// What `self` added since `earlier`, figure by figure.
    func since(_ earlier: OrderTotals) -> OrderTotals {
        func minus(_ a: Int, _ b: Int) -> Int { Int(clamping: Int128(a) - Int128(b)) }
        var change = OrderTotals()
        change.departures = minus(departures, earlier.departures)
        change.landings = minus(landings, earlier.landings)
        change.settled = minus(settled, earlier.settled)
        change.waits = minus(waits, earlier.waits)
        change.spent = minus(spent, earlier.spent)
        change.service = minus(service, earlier.service)
        change.freight = minus(freight, earlier.freight)
        change.fares = minus(fares, earlier.fares)
        change.spot = minus(spot, earlier.spot)
        change.cashChange = minus(cashChange, earlier.cashChange)
        change.realizedNet = minus(realizedNet, earlier.realizedNet)
        return change
    }

    /// What the orders did between two states: the growth of the same
    /// account, or all of a newer one. Nil when nothing was counted.
    static func change(from old: OrderAccount?, to new: OrderAccount?) -> OrderTotals? {
        guard let new else { return nil }
        let change = old.map { $0.opened == new.opened ? new.totals.since($0.totals) : new.totals } ?? new.totals
        return change.isZero ? nil : change
    }
}

/// The totals of the most recent orders, from their approval to the entry
/// that ended them. Orders approved before this record existed are counted
/// from the first entry after the update, and say so.
public struct OrderAccount: Codable, Equatable, Sendable {
    public let ship: ShipID
    /// Where counting starts: the approval's id, or for orders an update
    /// found already running, the id the next entry was given. Price alerts
    /// in between are never counted.
    public let opened: Int
    /// False for orders already running when the update loaded them.
    public let fromApproval: Bool
    public internal(set) var totals = OrderTotals()
    /// The entry that ended the orders. Nil while they run.
    public internal(set) var closed: Int?

    init(ship: ShipID, opened: Int, fromApproval: Bool) {
        self.ship = ship
        self.opened = opened
        self.fromApproval = fromApproval
    }

    /// What the engine guarantees by construction, so a save that breaks
    /// it was not written by these orders. The account explains; nothing
    /// reads it to decide, spend or authorize.
    func check(_ orders: CaptainOrders) -> Bool {
        let latest = orders.latest?.id ?? 0
        let t = totals
        // Ids are consecutive, so the entries this account may have counted
        // are at most the ids from its opening to its end.
        let span = Int128(closed ?? latest) - Int128(opened) + 1
        let counts = [t.departures, t.landings, t.settled, t.waits]
        let money = [t.spent, t.service, t.freight, t.fares, t.spot]
        // Every counted entry has `credits == money.cash`, so the sums agree
        // exactly unless one of them reached the clamp.
        let received = Int128(t.freight) + Int128(t.fares) + Int128(t.spot)
        let exact = received - Int128(t.spent) - Int128(t.service)
        // Once pay alone passed the clamp, cash may have saturated on the
        // way and come back down.
        let capped = received > Int128(Int.max) || (money + [t.cashChange]).contains(.max)
        return opened > 0 && opened <= latest + 1 && (closed.map { $0 >= opened && $0 <= latest } ?? true)
            // An open account counts the running orders, on their ship; a
            // closed one never claims orders still running.
            && (closed == nil ? orders.active?.ship == ship : orders.active == nil)
            && counts.allSatisfy { $0 >= 0 && Int128($0) <= span }
            // One entry is one departure or one landing, never both.
            && Int128(t.departures) + Int128(t.landings) <= span
            && money.allSatisfy { $0 >= 0 }
            && t.cashChange != .min && t.realizedNet != .min
            && (capped || Int128(t.cashChange) == exact)
    }
}

/// What a standing line expects after its first flight.
public enum StandingNext: Sendable {
    /// The line's possible return from the other port at today's terms.
    /// For a circuit, its departure from the first stop to the second.
    case returning(StandingQuote)
    /// The first landing is forecast to reach the cash target, so the line
    /// pauses there. `cash` is the forecast balance after that landing.
    case cashTarget(cash: Int, goal: Int)
    /// No departure back fits the limits at today's public terms.
    case noReturn(StandingShortfall)
    /// The line cannot start again at the other port: the hold, service or
    /// cash reserve would stop it.
    case returnRefused(CommandRejection)
    /// One flight is approved: the orders end at its destination.
    case singleFlight
    /// Open routing chooses each next port after landing.
    case openRouting
}

/// The first flight a standing line would take now, and what follows it.
public struct StandingPreview: Sendable {
    public let first: StandingQuote
    public let next: StandingNext
    /// Why `first` was chosen when the line weighs the next leg; nil when
    /// it does not.
    public internal(set) var weighing: StandingWeighing? = nil

    /// The forecast return, when there is one.
    public var returning: StandingQuote? {
        if case .returning(let quote) = next { return quote }
        return nil
    }
}

extension CaptainOrders {
    /// A route leg landed and was paid, and its approved sale is retried
    /// later. Only the phase says so: a load search, a departure wait, a
    /// stop or a cancellation holds no sale, whatever the counts.
    public var salePending: Bool { active?.retrySale != nil }

    /// The account of the orders now running, or of the last ones, if the
    /// latest order news ended them. Nil when they predate accounts.
    ///
    /// Price alerts can rotate every order entry out of the log. The closed
    /// account is then still the last orders': any later orders open their
    /// own, and only setting their held route aside, which moves nothing and
    /// is not counted, can follow them.
    public var lastRun: OrderAccount? {
        guard let account, account.fromApproval else { return nil }
        if active != nil { return account }
        guard let news = entries.first(where: { $0.kind != .price }) else {
            return account.closed == nil ? nil : account
        }
        return news.id == account.closed ? account : nil
    }
}

extension StandingReport {
    /// The ended line's whole report, from its own summary: what the log's
    /// report reads while that end is the latest order news. The summary
    /// keeps its end entry, so this outlives the 48-entry log. Read only to
    /// explain; nil while the line runs.
    public var endReport: OrderReport? {
        guard let end else { return nil }
        return OrderReport(last: end, duration: end.date.elapsedSeconds - started.elapsedSeconds,
                           cashChange: cashChange, legs: arrived, net: arrived == 0 ? nil : net)
    }
}
