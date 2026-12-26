import Foundation

/// Ordinary freight signed at its actual origin and carried to the buyer
/// over one or more legs. The flight that carries it is not the job: a leg
/// to an intermediate port leaves these lots aboard, locked, and the buyer
/// keeps warehouse space for them until delivery or the deadline.
///
/// Invariants (checked on every restore by `checkConsignments`):
/// - Exactly `offer.quantity` lots of `offer.commodity` aboard `ship` carry
///   this ID, at the cost basis captured when the job was signed.
/// - No other lot anywhere carries this ID, and no other hull holds it.
/// - A docked hull holds no lapsed consignment. A hull in transit may carry
///   one past its deadline; its tags change only when it docks again.
/// - The buyer reserves the space until the deadline, independent of where
///   the ship and captain are.
public struct Consignment: Codable, Equatable, Sendable, Identifiable {
    public let offer: FreightOffer
    public let ship: ShipID
    public let signedAt: GameTime
    public let basis: CargoBasis
    public var id: ConsignmentID { Self.id(for: offer) }
    public var destination: StationID { offer.destination }
    public var dueAt: GameTime { offer.dueAt }

    static func id(for offer: FreightOffer) -> ConsignmentID { ConsignmentID(rawValue: offer.id) }
}

public extension ConsignmentID {
    /// The posted lane's display name. Through freight is always an
    /// ordinary board posting, `board:<lane>:<posted>`.
    func laneName(in catalog: GameCatalog) -> String {
        let parts = rawValue.split(separator: ":")
        guard parts.count == 3 else { return rawValue }
        return catalog.standingLanes.first { $0.id.rawValue == parts[1] }?.name ?? String(parts[1])
    }
}

private extension Optional where Wrapped == [ConsignmentID] {
    var orEmpty: [ConsignmentID] { self ?? [] }
}

/// What finally happened to signed through freight. Delivery is also the
/// guard against a second settlement of the same posting.
public struct ConsignmentOutcome: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The buyer took the lots and paid the signed terms.
        case delivered
        /// The deadline passed. The lots are free cargo again, unpaid.
        case lapsed
        /// The captain gave the job up. The lots are free cargo again.
        case released
        /// The buyer could not receive the shipment at the promised port.
        case refused
    }
    public let id: ConsignmentID
    public let ship: ShipID
    public let kind: Kind
    public let at: GameTime
    public let payment: Int

    static let retained = 24
}

/// Buyer space promised to signed freight, wherever it is: aboard a ship
/// in flight, waiting at an intermediate dock or parked while the captain
/// flies another hull. Production, carriers, spot sales and new postings
/// leave this space free. One lookup serves every warehouse calculation.
///
/// Each hold lasts through a known instant: the in-flight contract until
/// its intercept, through freight until its deadline. A warehouse step
/// stops at every expiry, so a live tick, an offline run and a projected
/// quote keep the same room on the same dates.
public struct WarehouseHolds: Equatable, Sendable, ExpressibleByNilLiteral {
    struct Hold: Equatable, Sendable {
        let offer: FreightOffer
        let until: GameTime
    }
    private(set) var holds: [Hold]
    public var offers: [FreightOffer] { holds.map(\.offer) }

    public init(nilLiteral: ()) { holds = [] }
    init(holds: [Hold]) { self.holds = holds }
    /// A hold that lasts for the whole calculation.
    public init(_ offer: FreightOffer?, until: GameTime = GameTime(elapsedSeconds: .max)) {
        holds = offer.map { [Hold(offer: $0, until: until)] } ?? []
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(holds: lhs.holds + rhs.holds.filter { hold in !lhs.holds.contains { $0.offer == hold.offer } })
    }

    /// The holds that still cover a step ending at this instant.
    func active(through end: GameTime) -> Self { Self(holds: holds.filter { $0.until >= end }) }

    func removing(_ offer: FreightOffer) -> Self { Self(holds: holds.filter { $0.offer != offer }) }

    /// The first instant strictly inside a step where some space is released.
    func nextExpiry(after start: GameTime, before end: GameTime) -> GameTime? {
        holds.map(\.until).filter { $0 > start && $0 < end }.min()
    }

    /// Construction and project sites fill their own ledger, not a listing.
    public func reserved(for item: CommodityID, at station: StationID, catalog: GameCatalog) -> Int {
        offers.reduce(0) { total, offer in
            guard offer.destination == station, offer.commodity == item,
                  catalog.project(for: offer) == nil, catalog.construction(for: offer.lane) == nil else { return total }
            return Int(clamping: Int128(total) + Int128(offer.quantity))
        }
    }
}

extension MarketPricing {
    /// The same book, with signed space kept for another delivery.
    func holding(_ units: Int) -> MarketPricing {
        var copy = self
        copy.warehouseRoom = max(0, warehouseRoom - max(0, units))
        return copy
    }
}

extension ShipState {
    /// Tag the FIFO prefix of free lots for this job, splitting a lot if
    /// needed. Nothing is bought, sold or moved, so the hold volume and
    /// total basis are unchanged.
    mutating func consign(_ commodity: CommodityID, quantity: Int, to id: ConsignmentID) throws -> CargoBasis {
        let basis = try basis(of: commodity, quantity: quantity, from: .free)
        var remaining = quantity
        var result: [CargoLot] = []
        for lot in lots {
            guard remaining > 0, lot.commodity == commodity, lot.consignment == nil else {
                result.append(lot)
                continue
            }
            let count = min(remaining, lot.quantity)
            var signed = lot
            signed.quantity = count
            signed.consignment = id
            result.append(signed)
            if lot.quantity > count {
                var free = lot
                free.quantity = lot.quantity - count
                result.append(free)
            }
            remaining -= count
        }
        guard remaining == 0 else { throw CommandRejection.arithmetic }
        lots = result
        return basis
    }

    /// Return signed lots to free cargo in place. Adjacent identical free
    /// lots merge so a release leaves the same hold as never signing.
    mutating func release(_ id: ConsignmentID) {
        var result: [CargoLot] = []
        for var lot in lots {
            if lot.consignment == id { lot.consignment = nil }
            if let last = result.last, last.commodity == lot.commodity, last.consignment == lot.consignment,
               last.unitCost == lot.unitCost, last.opening == lot.opening {
                result[result.count - 1].quantity += lot.quantity
            } else {
                result.append(lot)
            }
        }
        lots = result
        consignments.removeAll { $0.id == id }
    }
}

extension MarketState {
    /// The buyer takes exactly the signed lots and pays the frozen terms for
    /// this arrival. Only ordinary listings qualify for through freight.
    mutating func receive(_ consignment: Consignment, from ship: inout ShipState, catalog: GameCatalog) throws -> CargoSale? {
        let offer = consignment.offer
        guard station == offer.destination, lastUpdatedAt <= offer.dueAt,
              accepts(offer.lane, commission: nil, catalog: catalog),
              let payment = offer.terms(at: lastUpdatedAt)?.payout else { return nil }
        let basis = try ship.consume(offer.commodity, quantity: offer.quantity, from: .consignment(consignment.id))
        guard basis == consignment.basis, listings[offer.commodity] != nil else {
            throw CommandRejection(.invalidState, "The signed cargo and its terms disagree.")
        }
        listings[offer.commodity]?.stockMilli += offer.quantity * 1_000
        return CargoSale(basis: basis, proceeds: payment, kind: .through)
    }
}

public extension GameState {
    /// Every hull's signed through freight.
    /// Cheap when nothing is signed: the clock asks on every step.
    var consignments: [Consignment] {
        var found: [Consignment] = []
        var hulls = 0
        for ship in player.ownedShips.values where !ship.consignments.isEmpty {
            found += ship.consignments
            hulls += 1
        }
        guard hulls > 1 else { return found }
        // Signing order within a hull, hulls in a stable order.
        let order = Dictionary(found.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: min)
        return found.sorted { ($0.ship.rawValue, order[$0.id] ?? 0) < ($1.ship.rawValue, order[$1.id] ?? 0) }
    }

    /// The single lookup for buyer space from this instant on. The in-flight
    /// contract holds until its intercept; through freight holds through its
    /// deadline. Warehouse steps release each hold at its own expiry.
    func warehouseHolds(from date: GameTime) -> WarehouseHolds {
        var holds: [WarehouseHolds.Hold] = []
        if let flight = activeJourney, let order = flight.manifest.contract, date <= flight.arrivesAt {
            holds.append(.init(offer: order, until: flight.arrivesAt))
        }
        for item in consignments where item.dueAt >= date && !holds.contains(where: { $0.offer == item.offer }) {
            holds.append(.init(offer: item.offer, until: item.dueAt))
        }
        return WarehouseHolds(holds: holds)
    }

    /// Space signed for delivery as of now.
    var warehouseHolds: WarehouseHolds { warehouseHolds(from: currentTime) }

    /// Only the through-freight part of the holds. Live bids and order limits
    /// exclude this space. The in-flight contract never shared a dock with
    /// its captain, so its room was never offered for sale either way.
    var throughFreightHolds: WarehouseHolds { throughFreightHolds(from: currentTime) }

    func throughFreightHolds(from date: GameTime) -> WarehouseHolds {
        WarehouseHolds(holds: consignments.filter { $0.dueAt >= date }.map { .init(offer: $0.offer, until: $0.dueAt) })
    }

    /// Lots from this arrival that are still aboard, free and unsold.
    ///
    /// Provenance follows from lot order. Lots stay in acquisition order:
    /// a purchase or loaded share is appended, signing and release split or
    /// merge lots in place, and a removal never reorders what remains. Every
    /// removal of an arrival unit at this dock is recorded on the receipt
    /// (sale, surrender, belt supply), and free removals take the oldest
    /// free unit first. So the units that arrived are exactly the first
    /// `remaining` units of each good, and only the free ones among them
    /// are arrival stock. A dock purchase signed to a new buyer, or freed by
    /// a release, is never counted as inbound.
    func unsoldArrival(_ receipt: VoyageReceipt, aboard ship: ShipState) -> [CommodityID: Int] {
        arrivalUnits(receipt, aboard: ship).free
    }

    /// The arrival's remaining units aboard, split into free and signed.
    func arrivalUnits(_ receipt: VoyageReceipt, aboard ship: ShipState) -> (free: [CommodityID: Int], signed: [CommodityID: Int]) {
        var inbound = receipt.remaining
        var free: [CommodityID: Int] = [:], signed: [CommodityID: Int] = [:]
        for lot in ship.lots {
            let left = inbound[lot.commodity, default: 0]
            guard left > 0 else { continue }
            let count = min(left, lot.quantity)
            inbound[lot.commodity] = left - count
            if lot.consignment == nil { free[lot.commodity, default: 0] += count } else { signed[lot.commodity, default: 0] += count }
        }
        return (free.filter { $0.value > 0 }, signed.filter { $0.value > 0 })
    }

    /// Nil when this posting can be signed now and carried through other
    /// ports. Private, Wire, campaign, construction, supplier, charter and
    /// exclusive-model work keeps its own direct rules.
    func throughFreightIssue(_ offer: FreightOffer, catalog: GameCatalog) -> CommandRejection? {
        let direct = CommandRejection.self
        if offer.eventID != nil { return direct.init(.offerUnavailable, "Wire and campaign calls fly direct to the buyer.") }
        if offer.commission != nil { return direct.init(.offerUnavailable, "Private commissions fly direct to the customer.") }
        if offer.lane.passenger != nil {
            return direct.init(.offerUnavailable, "A charter guest travels direct with their consignment.")
        }
        if offer.lane.requiredHull != nil {
            return direct.init(.offerUnavailable, "Exclusive model work flies direct to the buyer.")
        }
        if catalog.project(for: offer) != nil || catalog.construction(for: offer.lane) != nil {
            return direct.init(.offerUnavailable, "Construction deliveries fly direct to the site.")
        }
        if catalog.supplyPrograms.contains(where: { $0.successful.id == offer.lane.id || $0.alternate.id == offer.lane.id }) ||
            supplyDecisions.contains(where: { $0.offer == offer }) {
            return direct.init(.offerUnavailable, "Supplier trials fly direct to the buyer.")
        }
        return nil
    }

    /// The latest recorded outcome for a consignment, if any.
    func outcome(of id: ConsignmentID) -> ConsignmentOutcome? {
        consignmentOutcomes.last { $0.id == id }
    }
}

extension GameState {
    /// Sign a posted job at its actual origin with its cargo aboard the
    /// boarded hull. No credit, stock or fuel moves. The lots are locked and
    /// the buyer's space is held from this moment.
    @discardableResult
    mutating func consign(_ offerID: String, ship id: ShipID, catalog: GameCatalog) throws -> Consignment {
        var ship = try dockedShip(id, at: player.currentStation)
        guard let offer = board.uniqueOffer(offerID) else {
            throw CommandRejection(.offerUnavailable, "This job has closed. Check the current board.")
        }
        if let issue = throughFreightIssue(offer, catalog: catalog) { throw issue }
        let key = Consignment.id(for: offer)
        // Offer IDs embed the posting time, so a closed posting can never be
        // offered again. The outcome check also covers a stale board copy.
        guard !consignments.contains(where: { $0.id == key }), outcome(of: key) == nil else {
            throw CommandRejection(.offerUnavailable, "This posting has already been signed.")
        }
        guard currentTime <= offer.dueAt, offer.origin == player.currentStation else {
            throw CommandRejection(.offerUnavailable, "Sign this job at its origin before the deadline.")
        }
        try checkReservation(offer, at: currentTime, catalog: catalog)
        let basis = try ship.consign(offer.commodity, quantity: offer.quantity, to: key)
        let signed = Consignment(offer: offer, ship: id, signedAt: currentTime, basis: basis)
        ship.consignments.append(signed)
        player.ownedShips[id] = ship
        board.offers.removeAll { $0.id == offer.id }
        return signed
    }

    /// Give up signed freight without payment. The lots become free cargo
    /// where they are. Nothing is sold, bought or refunded.
    mutating func releaseConsignment(_ id: ConsignmentID) throws -> ConsignmentOutcome {
        guard let held = consignments.first(where: { $0.id == id }) else {
            throw CommandRejection(.offerUnavailable, "This freight is no longer signed.")
        }
        guard position(of: held.ship)?.station != nil else {
            throw CommandRejection(.shipInTransit, "The hold is sealed in transit. Release the job at the next dock.")
        }
        return closeConsignment(held, .released)
    }

    /// A docked hull holds no expired job. The buyer's space was already
    /// released at the deadline. A hull in flight keeps its tags until it
    /// docks, so an in-flight manifest never changes under the crew.
    mutating func releaseLapsedConsignments() {
        guard player.ownedShips.values.contains(where: { !$0.consignments.isEmpty }) else { return }
        // Deadline order, as a foreground clock would meet them.
        let lapsed = consignments.filter { $0.dueAt < currentTime && position(of: $0.ship)?.station != nil }
            .sorted { ($0.dueAt, $0.id.rawValue) < ($1.dueAt, $1.id.rawValue) }
        for item in lapsed { closeConsignment(item, .lapsed, at: item.dueAt) }
    }

    /// Unpaid closure: the lots become free cargo where they are.
    @discardableResult
    mutating func closeConsignment(_ item: Consignment, _ kind: ConsignmentOutcome.Kind,
                                   at time: GameTime? = nil) -> ConsignmentOutcome {
        // Onward work freed at the berth it docked at: those units are no
        // longer signed on that arrival, so they become free cargo there.
        if let port = position(of: item.ship)?.station, item.destination != port,
           let index = ledger.voyages.firstIndex(where: { $0.journey.ship == item.ship }),
           ledger.voyages[index].journey.destination == port {
            let lots = player.ownedShips[item.ship]?.lots.filter { $0.consignment == item.id } ?? []
            let units = lots.reduce(0) { $0 + $1.quantity }
            // The exact FIFO cost of this job's own lots, never a share.
            let cost = Int(clamping: lots.reduce(Int128(0)) { $0 + Int128($1.quantity) * Int128($1.unitCost) })
            ledger.voyages[index].freeOnward(item.offer.commodity, units, cost: cost)
        }
        player.ownedShips[item.ship]?.release(item.id)
        let result = ConsignmentOutcome(id: item.id, ship: item.ship, kind: kind, at: time ?? currentTime, payment: 0)
        appendOutcome(result)
        return result
    }

    mutating func appendOutcome(_ outcome: ConsignmentOutcome) {
        var list = consignmentOutcomes
        list.append(outcome)
        if list.count > ConsignmentOutcome.retained { list.removeFirst(list.count - ConsignmentOutcome.retained) }
        consignmentOutcomes = list
    }

    /// Restore validation. Signed terms are frozen: a later premium,
    /// balance change or withdrawn lane never rewrites them, but every
    /// lot, hull and amount must still agree.
    ///
    /// Safety checks that never depend on today's catalog lists: a closed
    /// job never comes back, no posting is both signed and open, and every
    /// lot and amount agrees. Restrictions checked at signing (hull
    /// equipment, the standing, supplier, story and commission lists) are
    /// not re-run, so a re-issued or retired program cannot strand a
    /// legitimate save: signed work settles on its frozen terms. An
    /// unsigned launch is still checked against today's lists when it signs.
    /// One exception: market terms are re-derived by `checkMarketTerms`,
    /// which refuses a lane ID the catalog now gives to authored work. A
    /// withdrawn lane's ID is never reused, so this strands no real save.
    func checkConsignments(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "Signed through freight and the hold disagree.")
        let closed = consignmentOutcomes
        guard closed.count <= ConsignmentOutcome.retained, Set(closed.map(\.id)).count == closed.count,
              closed.allSatisfy({ $0.at >= .zero && $0.at <= currentTime &&
                  ($0.kind == .delivered ? $0.payment > 0 : $0.payment == 0) }) else { throw invalid }
        let closedIDs = Set(closed.map(\.id))
        var seen = Set<ConsignmentID>()
        for (shipID, ship) in player.ownedShips {
            let ids = Set(ship.consignments.map(\.id))
            guard ids.count == ship.consignments.count,
                  ship.lots.allSatisfy({ $0.consignment.map(ids.contains) ?? true }) else { throw invalid }
            for item in ship.consignments {
                let offer = item.offer
                guard item.ship == shipID, seen.insert(item.id).inserted, !closedIDs.contains(item.id),
                      // A save cannot pass off direct-only work as ordinary through
                      // freight: wire and campaign calls, commissions, charters, model
                      // work or recorded supplier trials, all frozen on the offer. Nor
                      // a project or construction delivery: those sites keep their own
                      // ledgers. Both match by the frozen lane and commission, so a
                      // retired site never strands a legitimate save.
                      offer.eventID == nil, offer.commission == nil, offer.lane.passenger == nil, offer.lane.requiredHull == nil,
                      !supplyDecisions.contains(where: { $0.offer == offer }),
                      catalog.project(for: offer) == nil, catalog.construction(for: offer.lane) == nil,
                      // Market terms are re-derived under the edition that priced
                      // them, so a rebalance or a withdrawn public lane keeps them.
                      offer.hasConsistentTerms, checkMarketTerms(offer, catalog: catalog),
                      offer.postedAt >= .zero, offer.postedAt <= item.signedAt,
                      item.signedAt <= currentTime, offer.isOpen(at: item.signedAt), item.signedAt <= offer.dueAt,
                      // Physical facts only: both ports still trade the good.
                      offer.lane.id.isValid, offer.origin != offer.destination,
                      catalog.stations[offer.origin]?.marketRules[offer.commodity] != nil,
                      catalog.stations[offer.destination]?.marketRules[offer.commodity] != nil,
                      offer.lane.accepts(catalog.hulls[ship.hull], on: ship),
                      ship.lots.allSatisfy({ $0.consignment != item.id || $0.commodity == offer.commodity }),
                      ship.signedQuantity(item.id) == offer.quantity,
                      (try? ship.basis(of: offer.commodity, quantity: offer.quantity, from: .consignment(item.id))) == item.basis
                else { throw invalid }
                if position(of: shipID)?.station != nil, offer.dueAt < currentTime { throw invalid }
            }
        }
        // Standing automation never runs a hull that carries signed freight.
        if let run = orders.active, case .standing = run.instruction,
           player.ownedShips[run.ship]?.consignments.isEmpty == false { throw invalid }
        // Every receipt names each through job it paid, on its own terms,
        // and a delivered job is never aboard again.
        let paid = ledger.voyages.flatMap(\.throughDeliveries).map(\.id)
        guard ledger.voyages.allSatisfy({ $0.checkThrough() }), Set(paid).count == paid.count,
              !paid.contains(where: seen.contains) else { throw invalid }
        // A signed or closed posting cannot be offered or flown again.
        let taken = seen.union(closedIDs).union(paid)
        let open = board.offers.map(Consignment.id(for:)) + (activeJourney?.manifest.contract).map { [Consignment.id(for: $0)] }.orEmpty
        guard !open.contains(where: taken.contains) else { throw invalid }
        for ships in (shipExchange?.tradeIns ?? [:]).values {
            guard ships.allSatisfy({ $0.consignments.isEmpty && $0.lots.allSatisfy { $0.consignment == nil } }) else {
                throw invalid
            }
        }
    }
}
