import Foundation

/// A passenger travels with a small, specified consignment. One signed
/// contract reserves the berth and the freight. The fare is included in
/// the posting, frozen at signing and settled exactly once on delivery.
public struct CabinBooking: Codable, Equatable, Sendable {
    public let name: String
    public let role: String
    public let fare: Int
    public let portrait: Int?
    public let request: String
    public let arrival: String

    public init(_ name: String, role: String, fare: Int, portrait: Int? = nil, request: String, arrival: String) {
        self.name = name
        self.role = role
        self.fare = fare
        self.portrait = portrait
        self.request = request
        self.arrival = arrival
    }

    func valid(for payment: Int) -> Bool {
        fare > 0 && fare < payment && [name, role, request, arrival].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

/// A buyer's standing request. A posting is made only when the warehouse is
/// short by at least a full shipment. A specific reserve can be higher than
/// the market target, e.g. Arcadia's emergency cell stock.
public struct FreightLane: Codable, Equatable, Sendable, Identifiable {
    public let id: FreightLaneID
    public var name: String
    public let origin: StationID
    public let destination: StationID
    public let commodity: CommodityID
    public let quantity: Int
    public let reserve: Int?
    public var payment: Int
    public let days: Int
    public let earlyDays: Int
    public let earlyBonus: Int
    public let priorityDays: Int
    public let priorityBonus: Int
    // Keep the lane small on deep forecast stacks. Its saved shape stays unchanged.
    @OptionalSnapshot public internal(set) var passenger: CabinBooking?
    /// Catalog posting policy, independent of a signed passenger's terms.
    public internal(set) var minimumRepostDays: Int?
    public let requiredCapabilities: Set<ShipCapability>
    /// Use only for intentionally exclusive model commissions.
    public let requiredHull: ShipHullID?

    public init(
        _ name: String, id: FreightLaneID, from origin: StationID, to destination: StationID,
        cargo commodity: CommodityID, quantity: Int, reserve: Int? = nil,
        payment: Int, days: Int, earlyDays: Int, earlyBonus: Int,
        priorityDays: Int, priorityBonus: Int, requires: Set<ShipCapability> = [], requiredHull: ShipHullID? = nil,
        minimumRepostDays: Int? = nil, passenger: CabinBooking? = nil
    ) {
        self.id = id
        self.name = name
        self.origin = origin
        self.destination = destination
        self.commodity = commodity
        self.quantity = quantity
        self.reserve = reserve
        self.payment = payment
        self.days = days
        self.earlyDays = earlyDays
        self.earlyBonus = earlyBonus
        self.priorityDays = priorityDays
        self.priorityBonus = priorityBonus
        self.minimumRepostDays = minimumRepostDays
        self.passenger = passenger
        self.requiredCapabilities = passenger == nil ? requires : requires.union([.passengerBerth])
        self.requiredHull = requiredHull
    }

    /// An editorial change is safe. A different passenger or a change in
    /// the split between freight and fare requires fresh approval.
    mutating func adoptCopy(from other: Self) {
        minimumRepostDays = other.minimumRepostDays
        name = other.name
        if passenger?.name == other.passenger?.name, passenger?.fare == other.passenger?.fare {
            passenger = other.passenger
        }
    }

    public var isSpecialist: Bool { !requiredCapabilities.isEmpty || requiredHull != nil }

    public func accepts(_ model: ShipHullDefinition?, on ship: ShipState? = nil) -> Bool {
        guard let model else { return false }
        if let requiredHull, requiredHull != model.id, requiredHull != model.parentHull,
           requiredHull != model.introduction?.classHull { return false }
        if let ship {
            return ship.hull == model.id && model.capabilities(on: ship).isSuperset(of: requiredCapabilities)
        }
        return model.capabilities.isSuperset(of: requiredCapabilities)
    }

    public func requirements(in catalog: GameCatalog) -> String {
        var parts = [String]()
        if let id = requiredHull {
            let model = catalog.hulls[id]
            let hasClass = catalog.shipIntroductions.contains { $0.classHull == id }
            let scope = hasClass ? " class" : (model?.production?.original == id ? " series" : " only")
            parts.append((model?.displayName ?? id.rawValue) + scope)
        }
        if !requiredCapabilities.isEmpty { parts.append(requiredCapabilities.equipmentList) }
        return parts.joined(separator: " · ")
    }
}

/// All deadlines and amounts are frozen when the board is posted. Once
/// signed this entire value travels with the ship, independent of later boards.
public struct FreightOffer: Codable, Equatable, Sendable, Identifiable {
    @SnapshotValue public private(set) var lane: FreightLane
    public let postedAt: GameTime
    public let acceptUntil: GameTime
    public let dueAt: GameTime
    public let earlyBy: GameTime
    public let priorityBy: GameTime
    public let eventID: String?
    public let commission: CaptainCommission?
    public let premiums: [FreightPremium]
    public let rateBonus: Int
    /// Present when the buyer's market moved base pay at posting. Absent
    /// on catalog-rate work and on offers saved before market pricing.
    public let demand: FreightDemand?
    let basePayment: Int
    /// The signed credits the market added to or took from base pay.
    public var demandAdjustment: Int { Self.adjustment(basePayment, fare: lane.passenger?.fare ?? 0, demand: demand) ?? 0 }
    /// The catalog base pay the market adjusted: the freight portion,
    /// before trade premiums and bonuses.
    public var marketBasePay: Int { basePayment - (lane.passenger?.fare ?? 0) }
    public var id: String {
        let issuer = eventID.map { "event.\($0)" } ?? commission.map { "private.\($0.rawValue)" } ?? "board"
        return "\(issuer):\(lane.id.rawValue):\(postedAt.elapsedSeconds)"
    }
    public var origin: StationID { lane.origin }
    public var destination: StationID { lane.destination }
    public var commodity: CommodityID { lane.commodity }
    public var quantity: Int { lane.quantity }

    /// Truncates toward zero, like the trade premiums.
    private static func adjustment(_ payment: Int, fare: Int, demand: FreightDemand?) -> Int? {
        guard let demand else { return 0 }
        return Int(exactly: (Int128(payment) - Int128(fare)) * Int128(demand.percent) / 100)
    }

    init?(lane: FreightLane, time: GameTime, eventID: String? = nil,
          commission: CaptainCommission? = nil, premiums: [FreightPremium] = [], demand: FreightDemand? = nil) {
        guard lane.passenger.map({ $0.valid(for: lane.payment) }) ?? true,
              lane.requiredCapabilities.contains(.passengerBerth) == (lane.passenger != nil),
              demand.map({ $0.isWellFormed && eventID == nil && commission == nil }) ?? true else { return nil }
        if let days = lane.minimumRepostDays {
            guard lane.passenger != nil, eventID == nil, commission == nil, days > 0,
                  Int64(exactly: Int128(days) * Int128(CoreLoopCommandHandler.gameDaySeconds)) != nil else { return nil }
        }
        // Trade premiums apply only to the freight portion of a combined job.
        let freight = lane.payment - (lane.passenger?.fare ?? 0)
        let percent = premiums.reduce(0) { $0 + $1.percent }
        guard let rateBonus = Int(exactly: Int128(freight) * Int128(percent) / 100),
              let market = Self.adjustment(lane.payment, fare: lane.passenger?.fare ?? 0, demand: demand),
              let amount = Int(exactly: Int128(lane.payment) + Int128(rateBonus) + Int128(market)),
              amount > (lane.passenger?.fare ?? 0) else { return nil }
        self.demand = demand
        basePayment = lane.payment
        var lane = lane
        lane.minimumRepostDays = nil
        lane.payment = amount
        self.commission = commission
        self.premiums = premiums
        self.rateBonus = rateBonus
        self.eventID = eventID
        func date(_ days: Int) -> GameTime? {
            let seconds = Int128(time.elapsedSeconds) + Int128(days) * Int128(CoreLoopCommandHandler.gameDaySeconds)
            return Int64(exactly: seconds).map(GameTime.init(elapsedSeconds:))
        }
        guard lane.quantity > 0, lane.payment > 0, lane.earlyBonus >= 0, lane.priorityBonus >= lane.earlyBonus,
              lane.payment <= Int.max - lane.priorityBonus, lane.priorityDays > 0,
              lane.priorityDays <= lane.earlyDays, lane.earlyDays <= lane.days,
              let due = date(lane.days), let early = date(lane.earlyDays),
              let priority = date(lane.priorityDays) else { return nil }
        self.lane = lane
        postedAt = time
        // A funded call survives a normal board refresh. The planner still
        // requires a loaded intercept on or before the delivery deadline.
        acceptUntil = eventID == nil
            ? GameTime(elapsedSeconds: min(due.elapsedSeconds, Int64(clamping: Int128(time.elapsedSeconds) + Int128(FreightBoard.interval) - 1)))
            : due
        dueAt = due
        earlyBy = early
        priorityBy = priority
    }

    /// Catalog terms before any personal rate was applied at posting.
    var originalLane: FreightLane {
        var original = lane
        original.payment = basePayment
        return original
    }

    /// The approved posting and every financial term must still match.
    /// A copy edit or localization is harmless.
    func matches(_ other: Self) -> Bool {
        var copy = self
        copy.lane.adoptCopy(from: other.lane)
        return copy == other
    }

    var hasConsistentTerms: Bool {
        guard eventID == nil || commission == nil, postedAt >= .zero,
              Set(premiums).count == premiums.count else { return false }
        return Self(lane: originalLane, time: postedAt, eventID: eventID,
                    commission: commission, premiums: premiums, demand: demand) == self
    }

    public func isOpen(at time: GameTime) -> Bool { postedAt <= time && time <= acceptUntil }

    /// The price and its inclusive cutoff always come from the same tier.
    public func terms(at arrival: GameTime) -> (payout: Int, cutoff: GameTime)? {
        if arrival <= priorityBy { return (lane.payment + lane.priorityBonus, priorityBy) }
        if arrival <= earlyBy { return (lane.payment + lane.earlyBonus, earlyBy) }
        if arrival <= dueAt { return (lane.payment, dueAt) }
        return nil
    }

    public func payout(at arrival: GameTime) -> Int {
        terms(at: arrival)?.payout ?? 0
    }

    /// The guest pays a fixed fare. Speed bonuses belong to the freight.
    public func freightPayout(at arrival: GameTime) -> Int {
        guard let terms = terms(at: arrival) else { return 0 }
        return terms.payout - (lane.passenger?.fare ?? 0)
    }
}

public struct FreightBoard: Codable, Equatable, Sendable {
    static let interval = 90 * CoreLoopCommandHandler.gameDaySeconds
    public private(set) var postedAt: GameTime?
    public internal(set) var offers: [FreightOffer] = []

    public init() {}

    public static func posted(for state: GameState, catalog: GameCatalog) -> Self {
        var board = Self()
        guard !state.isTravelling, let port = state.player.currentStation else { return board }
        board.postedAt = state.currentTime
        if let captain = state.captain, let registry = catalog.registry {
            // Private buyers fund their own orders. Each quote expires on a
            // normal board refresh. Taking either load uses one allocation.
            for job in registry.commissions where job.available(to: captain) {
                if catalog.evaluationClosed(job.id, on: state.currentTime) { continue }
                for lane in job.lanes where lane.origin == port {
                    guard !state.liveEvents.contains(where: { $0.suspends(lane, at: state.currentTime) }),
                          let source = try? state.pricing(at: port, for: lane.commodity, catalog: catalog),
                          Int128(source.listing.stock) + Int128(state.player.boardedShip?.freeCargo[lane.commodity] ?? 0) >= Int128(lane.quantity),
                          state.markets[lane.destination]?.accepts(lane, commission: job.id, catalog: catalog,
                                                                    holding: state.held(lane, catalog: catalog)) == true,
                          let offer = FreightOffer(lane: lane, time: state.currentTime, commission: job.id) else { continue }
                    board.offers.append(offer)
                }
            }
        }
        var requests = catalog.freightLanes + state.industryRelief(catalog: catalog) + catalog.settlementLanes
        requests += state.supplyDecisions.compactMap(\.route)
        if let site = catalog.projects[port], state.markets[port]?.project?.isComplete(site) == true {
            requests.append(site.export)
        }
        for lane in requests where lane.origin == port && lane.destination != port {
            guard state.charterReturn(for: lane) == nil, !state.withdrawn(lane, catalog: catalog) else { continue }
            let premiums = catalog.registry.map { state.premiums(for: lane, registry: $0) } ?? []
            guard !state.liveEvents.contains(where: { $0.suspends(lane, at: state.currentTime) }),
                  let offer = FreightOffer(lane: lane, time: state.currentTime, premiums: premiums,
                                           demand: state.freightDemand(for: lane, catalog: catalog)) else { continue }
            if catalog.construction(for: lane) != nil {
                board.offers.append(offer)
                continue
            }
            guard let book = try? state.pricing(at: lane.destination, for: lane.commodity, catalog: catalog),
                  book.warehouseRoom >= lane.quantity else { continue }
            // Signed freight already on its way covers part of the shortfall.
            let reserve = min(book.rule.storageCapacity, lane.reserve ?? book.rule.targetStock)
            let inbound = Int128(state.held(lane, catalog: catalog)) * 1_000
            guard Int128(reserve) * 1_000 - Int128(book.listing.stockMilli) - inbound >= Int128(lane.quantity) * 1_000 else { continue }
            board.offers.append(offer)
        }
        board.refreshCalls(in: state)
        return board
    }

    func uniqueOffer(_ id: String) -> FreightOffer? {
        let matches = offers.filter { $0.id == id }
        return matches.count == 1 ? matches[0] : nil
    }

    mutating func refreshCalls(in state: GameState) {
        offers.removeAll { $0.eventID != nil }
        guard let port = state.freightBoardPort else { return }
        offers += state.openResponses.filter { $0.origin == port && $0.isOpen(at: state.currentTime) }
    }
}

extension GameState {
    /// Only new postings observe this date. A normal board refresh and
    /// sufficient warehouse demand are still required after it passes.
    func charterReturn(for lane: FreightLane) -> GameTime? {
        guard let days = lane.minimumRepostDays,
              let paid = ledger.lastCharterPayment?[lane.id.rawValue] else { return nil }
        let seconds = Int128(paid.elapsedSeconds) + Int128(days) * Int128(CoreLoopCommandHandler.gameDaySeconds)
        guard seconds > Int128(currentTime.elapsedSeconds) else { return nil }
        return GameTime(elapsedSeconds: Int64(clamping: seconds))
    }

    public func nextReturningCharter(in catalog: GameCatalog) -> (name: String, eligible: GameTime)? {
        guard ledger.lastCharterPayment != nil, !isTravelling, let ship = player.boardedShip else { return nil }
        return catalog.freightLanes.compactMap { lane -> (name: String, eligible: GameTime)? in
            guard lane.origin == player.currentStation, let guest = lane.passenger,
                  let date = charterReturn(for: lane), catalog.canHaul(lane, on: ship),
                  !board.offers.contains(where: { $0.lane.id == lane.id }) else { return nil }
            return (guest.name, date)
        }.min { $0.eligible < $1.eligible }
    }

    /// Units still promised to the same buyer and cargo by other signed
    /// freight at this departure. A hold that expires first frees its room.
    func held(_ lane: FreightLane, at departure: GameTime? = nil, catalog: GameCatalog) -> Int {
        warehouseHolds.active(through: departure ?? currentTime)
            .reserved(for: lane.commodity, at: lane.destination, catalog: catalog)
    }

    /// A passenger can still cancel at the gate. A new dispatch or
    /// withdrawal changes the origin board even before the next clock tick.
    var freightBoardPort: StationID? {
        if let passage, passage.refundable(at: currentTime) { return passage.ticket.origin }
        return isTravelling ? nil : player.currentStation
    }

    func checkReservation(_ offer: FreightOffer, at departure: GameTime, catalog: GameCatalog) throws {
        if let plant = closedCustomer(for: offer.lane, catalog: catalog) {
            throw CommandRejection(.offerUnavailable, "\(plant.name) closed. This work has been withdrawn.")
        }
        if let issue = settlementWithdrawal(offer.lane, catalog: catalog) {
            throw CommandRejection(.offerUnavailable, issue)
        }
        let key = Consignment.id(for: offer)
        guard !consignments.contains(where: { $0.id == key }), outcome(of: key) == nil else {
            throw CommandRejection(.offerUnavailable, "This posting has already been signed.")
        }
        guard !withdrawn(offer.lane, catalog: catalog),
              offer.origin == player.currentStation, offer.isOpen(at: departure),
              board.uniqueOffer(offer.id)?.matches(offer) == true, offer.hasCurrentTerms(in: catalog), offer.quantity > 0,
              isAvailable(offer.lane.id, catalog: catalog),
              offer.eventID == nil || openResponses.contains(offer) else {
            throw CommandRejection(.offerUnavailable, "This offer has closed. Check the current freight board.")
        }
        if let job = offer.commission {
            guard let registry = catalog.registry, captain?.available(job, in: registry) == true,
                  !catalog.evaluationClosed(job, on: departure),
                  !liveEvents.contains(where: { $0.suspends(offer.lane, at: departure) }) else {
                throw CommandRejection(.offerUnavailable, "This private commission is no longer available.")
            }
        }
        if let plant = catalog.projects[offer.origin], plant.export.id == offer.lane.id,
           markets[offer.origin]?.project?.isComplete(plant) != true {
            throw CommandRejection(.offerUnavailable, "This plant has not opened for dispatch.")
        }
        guard markets[offer.destination]?.accepts(offer.lane, commission: offer.commission, catalog: catalog,
                                                  holding: held(offer.lane, at: departure, catalog: catalog)) == true else {
            throw CommandRejection(.warehouseFull, "The destination can no longer reserve this much cargo.")
        }
        guard let ship = player.boardedShip, offer.lane.accepts(catalog.hulls[ship.hull], on: ship) else {
            throw CommandRejection(.incompatibleHull, "Required for this job · \(offer.lane.requirements(in: catalog))")
        }
        guard ship.freeCargo[offer.commodity, default: 0] >= offer.quantity else {
            let signed = ship.cargo[offer.commodity, default: 0] - ship.freeCargo[offer.commodity, default: 0]
            throw CommandRejection(.insufficientCargo, signed > 0
                ? "Load the required cargo before signing. \(signed) aboard \(signed == 1 ? "is" : "are") already signed to another buyer."
                : "Load the required cargo before signing.")
        }
    }
}
