import Foundation

public struct CargoLot: Codable, Equatable, Sendable {
    public let commodity: CommodityID
    public var quantity: Int
    public let unitCost: Int
    public let opening: Bool
    /// Set while the lot belongs to signed through freight. Absent in
    /// every free lot, so older checkpoints decode and encode unchanged.
    public internal(set) var consignment: ConsignmentID?

    public init(commodity: CommodityID, quantity: Int, unitCost: Int, opening: Bool = false) {
        self.commodity = commodity
        self.quantity = quantity
        self.unitCost = unitCost
        self.opening = opening
    }
}

/// Which lots a removal may draw from. Free cargo is the default for
/// every sale, supply run, surrender and new contract. Only the buyer's
/// delivery takes signed lots, and only a manifest summary spans both.
public enum CargoClaim: Equatable, Sendable {
    case free
    case consignment(ConsignmentID)
    case any

    func covers(_ lot: CargoLot) -> Bool {
        switch self {
        case .free: lot.consignment == nil
        case .consignment(let id): lot.consignment == id
        case .any: true
        }
    }
}

public struct CargoBasis: Codable, Equatable, Sendable {
    public let commodity: CommodityID
    public let quantity: Int
    public let cost: Int
    public let openingQuantity: Int
    public let openingCost: Int
}

extension GameCatalog {
    public func storage(of bay: CargoBay?) -> CargoStorage? {
        bay.flatMap { commodities[$0.commodity]?.storage }
    }

    public func bayLabel(_ bay: CargoBay) -> String {
        storage(of: bay)?.title ?? commodities[bay.commodity]?.displayName ?? "Cargo"
    }

    /// Checks the required equipment regardless of remaining volume.
    /// A ship can carry dry cargo even if it has no dedicated bay.
    public func hasStorage(for item: CommodityID, in bay: CargoBay?) -> Bool {
        guard let good = commodities[item] else { return false }
        return good.storage == nil || good.storage == storage(of: bay)
    }

    public func accepts(_ item: CommodityID, in bay: CargoBay?) -> Bool {
        guard let bay else { return false }
        if let type = storage(of: bay) { return commodities[item]?.storage == type }
        return bay.commodity == item
    }

    /// The same split controls spot trades, loading orders, route trials,
    /// cabin baggage, rescue capacity and the signed flight's manifest.
    public struct Stowage: Equatable, Sendable {
        public let units, reserved, generalFree, reservedFree: Int
    }

    public func stowage(of ship: ShipState) throws -> Stowage {
        let bay = ship.configuration.bay
        let limit = bay?.capacity ?? 0
        var total = 0, dedicated = 0, value = 0
        for lot in ship.lots {
            guard let item = commodities[lot.commodity], item.id == lot.commodity,
                  item.cargoUnitsPerItem > 0, lot.quantity > 0, lot.unitCost >= 0 else {
                throw CommandRejection(.invalidState, "Invalid cargo lot or item size.")
            }
            let units = Int128(item.cargoUnitsPerItem) * Int128(lot.quantity)
            total = try checkedCredits(Int128(total) + units)
            if accepts(item.id, in: bay) {
                dedicated += Int(units)
            } else if item.storage != nil {
                throw CommandRejection(.invalidState, "This ship cannot store \(item.displayName).")
            }
            value = try checkedCredits(Int128(value) + Int128(lot.unitCost) * Int128(lot.quantity))
        }
        let reserved = min(limit, dedicated)
        guard (0...max(0, ship.cargoCapacity)).contains(limit), total <= ship.cargoCapacity,
              total - reserved <= ship.cargoCapacity - limit,
              dedicated <= limit || storage(of: bay) == nil else {
            throw CommandRejection(.invalidState, "The hold is over capacity.")
        }
        return .init(units: total, reserved: reserved, generalFree: ship.cargoCapacity - limit - (total - reserved),
                     reservedFree: limit - reserved)
    }

    func checkedVolume(of ship: ShipState) throws -> Int { try stowage(of: ship).units }

    /// Can this configuration take this job after unloading? Inventory,
    /// cash, distance and deadlines are checked against the live market.
    public func canHaul(_ lane: FreightLane, on ship: ShipState) -> Bool {
        guard lane.accepts(hulls[ship.hull], on: ship), lane.quantity > 0,
              let size = commodities[lane.commodity]?.cargoUnitsPerItem, size > 0 else { return false }
        var empty = ship
        empty.lots = []
        return lane.quantity <= availableVolume(on: empty, for: lane.commodity) / size
    }

    /// Passing nil asks for general space (including space for a sealed crate).
    public func availableVolume(on ship: ShipState, for item: CommodityID? = nil) -> Int {
        guard let used = try? stowage(of: ship) else { return 0 }
        guard let item else { return used.generalFree }
        guard hasStorage(for: item, in: ship.configuration.bay) else { return 0 }
        if commodities[item]?.storage != nil { return used.reservedFree }
        let compatible = accepts(item, in: ship.configuration.bay)
        return used.generalFree + (compatible ? used.reservedFree : 0)
    }
}

public extension ShipState {
    func basis(of commodity: CommodityID, quantity: Int, from claim: CargoClaim = .free) throws -> CargoBasis {
        var copy = self
        return try copy.consume(commodity, quantity: quantity, from: claim)
    }

    /// Everything physically aboard, signed or free. Volume, the flight
    /// manifest and the cost basis carried on a leg use this summary.
    func manifest() throws -> [CargoBasis] {
        try cargo.sorted { $0.key.rawValue < $1.key.rawValue }.map {
            try basis(of: $0.key, quantity: $0.value, from: .any)
        }
    }

    /// Cargo the captain may sell, surrender, supply or sign to a new buyer.
    var freeCargo: [CommodityID: Int] {
        lots.reduce(into: [:]) { result, lot in
            guard lot.consignment == nil else { return }
            result[lot.commodity] = Int(clamping: Int128(result[lot.commodity, default: 0]) + Int128(lot.quantity))
        }
    }

    func signedQuantity(_ id: ConsignmentID) -> Int {
        lots.reduce(0) { $0 + ($1.consignment == id ? $1.quantity : 0) }
    }

    internal mutating func load(_ newLots: [CargoLot]) throws {
        for lot in newLots {
            if let last = lots.last, last.commodity == lot.commodity, last.consignment == lot.consignment,
               last.unitCost == lot.unitCost, last.opening == lot.opening {
                lots[lots.count - 1].quantity = try checkedCredits(Int128(last.quantity) + Int128(lot.quantity))
            } else {
                lots.append(lot)
            }
        }
    }

    /// Remove exactly the FIFO prefix for this good, leaving the basis of
    /// every other item untouched. The same routine prices partial sales.
    /// Signed lots are skipped unless the claim names their consignment.
    internal mutating func consume(_ commodity: CommodityID, quantity: Int, from claim: CargoClaim = .free) throws -> CargoBasis {
        guard quantity > 0 else { throw CommandRejection(.invalidQuantity, "Choose at least one item.") }
        var remaining = quantity
        var retained: [CargoLot] = []
        var cost = 0, openingCost = 0, openingQuantity = 0
        for var lot in lots {
            if lot.commodity == commodity, remaining > 0, claim.covers(lot) {
                guard lot.quantity > 0, lot.unitCost >= 0 else { throw CommandRejection.arithmetic }
                let count = min(remaining, lot.quantity)
                let amount = Int128(count) * Int128(lot.unitCost)
                cost = try checkedCredits(Int128(cost) + amount)
                if lot.opening {
                    openingCost = try checkedCredits(Int128(openingCost) + amount)
                    openingQuantity += count
                }
                remaining -= count
                lot.quantity -= count
            }
            if lot.quantity > 0 { retained.append(lot) }
        }
        guard remaining == 0 else {
            let signed = lots.reduce(0) { $0 + ($1.commodity == commodity && !claim.covers($1) ? $1.quantity : 0) }
            if claim == .free, signed > 0 {
                throw CommandRejection(.insufficientCargo,
                                       "\(signed) aboard \(signed == 1 ? "is" : "are") signed for delivery. Only \(quantity - remaining) free.")
            }
            throw CommandRejection(.insufficientCargo, "Load \(remaining) more before committing this order.")
        }
        lots = retained
        return CargoBasis(
            commodity: commodity, quantity: quantity, cost: cost,
            openingQuantity: openingQuantity, openingCost: openingCost
        )
    }
}

/// Cash movements are independent of the replacement value charged to a
/// voyage. Refuelling changes cash, never the realized profit a second time.
public struct CashFlow: Codable, Equatable, Sendable {
    public internal(set) var stockBought = 0
    public internal(set) var spotSales = 0
    public internal(set) var deliveries = 0
    public internal(set) var propellant = 0
    public internal(set) var fittings = 0
    public internal(set) var shipsBought = 0
    public internal(set) var tradeIns = 0
    public internal(set) var fares = 0
    private var savedWire: Int?
    public internal(set) var wire: Int {
        get { savedWire ?? 0 }
        set { savedWire = newValue }
    }
    private var savedService: Int?
    public internal(set) var service: Int {
        get { savedService ?? 0 }
        set { savedService = newValue }
    }

    public var change: Int {
        Int(clamping: Int128(spotSales) + Int128(deliveries) + Int128(tradeIns)
            - Int128(propellant) - Int128(stockBought) - Int128(fittings) - Int128(shipsBought) - Int128(fares) - Int128(service) - Int128(wire))
    }
}

public struct VoyageLedger: Codable, Equatable, Sendable {
    public internal(set) var cash = CashFlow()
    public internal(set) var completedJobs = 0
    /// One paid arrival per opted-in charter, independent of receipt rotation.
    var lastCharterPayment: [String: GameTime]?
    // Older ledgers already retain the lifetime number of signed jobs.
    // Keep other paid trips independently of the rotating receipt history.
    private var otherPaidTrips: Int?
    private var publicFlights: Int?
    private var peopleDelivered: Int?
    private var earnedFares: Int?
    // Crossings that paid both a signed job and public fares. Absent from
    // beta 22 and earlier saves, which could not combine them.
    private var sharedFlights: Int?
    // Jobs beyond the first paid on one crossing. Absent from beta 22 and
    // earlier saves, which delivered at most one job per flight.
    private var stackedJobs: Int?
    public var passengerFlights: Int { publicFlights ?? 0 }
    /// Jobs counted in `completedJobs` that shared a crossing with another job.
    public var additionalJobs: Int { stackedJobs ?? 0 }
    public var passengersCarried: Int { peopleDelivered ?? 0 }
    public var passengerIncome: Int { earnedFares ?? 0 }
    /// Paid crossings counted in both `completedJobs` and `passengerFlights`.
    public var combinedFlights: Int { sharedFlights ?? 0 }
    /// One paid flight per crossing, however many customers it served.
    public var serviceTrips: Int {
        Int(clamping: Int128(completedJobs) - Int128(additionalJobs) + Int128(passengerFlights) - Int128(combinedFlights))
    }
    /// Crossings that delivered at least one job.
    public var jobFlights: Int { Int(clamping: Int128(completedJobs) - Int128(additionalJobs)) }

    /// Every job on the crossing enters the captain's history; the crossing
    /// itself is one paid trip however many buyers it served at this port.
    mutating func recordJobs(_ receipt: VoyageReceipt) throws {
        let jobs = receipt.deliveredJobs
        guard jobs > 0 else { return }
        completedJobs = try checkedCredits(Int128(completedJobs) + Int128(jobs))
        if jobs > 1 { stackedJobs = try checkedCredits(Int128(additionalJobs) + Int128(jobs - 1)) }
    }
    public var paidTrips: Int { Int(clamping: Int128(serviceTrips) + Int128(otherPaidTrips ?? 0)) }

    mutating func recordCharters(_ paid: [FreightOffer], at arrival: GameTime, catalog: GameCatalog) {
        for offer in paid where offer.commission == nil && offer.eventID == nil && offer.lane.passenger != nil {
            if catalog.freightLanes.contains(where: { $0.id == offer.lane.id && $0.minimumRepostDays != nil }) {
                if lastCharterPayment == nil { lastCharterPayment = [:] }
                lastCharterPayment?[offer.lane.id.rawValue] = arrival
            }
        }
    }

    /// A freight charter already scored a signed delivery. Public bookings
    /// count once per flight, however many seats and spot sales it contains.
    mutating func recordPassengers(_ receipt: VoyageReceipt) throws {
        guard receipt.passengerFare > 0 else { return }
        peopleDelivered = try checkedCredits(Int128(passengersCarried) + Int128(receipt.manifest.passengerCount))
        earnedFares = try checkedCredits(Int128(passengerIncome) + Int128(receipt.passengerFare))
        if receipt.manifest.passengers != nil {
            publicFlights = try checkedCredits(Int128(passengerFlights) + 1)
            // The signed job on the same crossing already scored a trip.
            if receipt.deliveredJobs > 0 {
                sharedFlights = try checkedCredits(Int128(combinedFlights) + 1)
            }
        }
    }

    mutating func recordOtherPaidTrip() throws {
        otherPaidTrips = try checkedCredits(Int128(otherPaidTrips ?? 0) + 1)
    }
    public internal(set) var fittings: Set<UtilityFitting> = []
    public internal(set) var voyages: [VoyageReceipt] = []
    public internal(set) var tickets: [TicketReceipt] = []
    public func lastVoyage(of ship: ShipID) -> VoyageReceipt? {
        voyages.first { $0.journey.ship == ship }
    }
    public var latest: VoyageReceipt? { voyages.first }

    public init() {}

    /// Pin the last unsold manifests of parked ships even after a dozen
    /// trips on another hull. Never duplicate a receipt or count a sale twice.
    mutating func add(_ receipt: VoyageReceipt, owned: Set<ShipID>) {
        voyages.insert(receipt, at: 0)
        guard voyages.count > 12 else { return }
        var seen = Set(voyages.prefix(12).map { $0.journey.ship })
        let parked = voyages.dropFirst(12).filter {
            let id = $0.journey.ship
            return owned.contains(id) && seen.insert(id).inserted && !$0.remaining.isEmpty
        }
        voyages = Array(voyages.prefix(12)) + parked
    }
}

/// "1 hold unit", "3 hold units".
func holdUnits(_ count: Int) -> String { count == 1 ? "1 hold unit" : "\(count) hold units" }
