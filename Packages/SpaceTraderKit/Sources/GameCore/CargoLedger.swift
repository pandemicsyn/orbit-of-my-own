import Foundation

public struct CargoLot: Codable, Equatable, Sendable {
    public let commodity: CommodityID
    public var quantity: Int
    public let unitCost: Int
    public let opening: Bool

    public init(commodity: CommodityID, quantity: Int, unitCost: Int, opening: Bool = false) {
        self.commodity = commodity
        self.quantity = quantity
        self.unitCost = unitCost
        self.opening = opening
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
    func checkedVolume(of ship: ShipState) throws -> Int {
        var volume = 0
        let bay = ship.configuration.bay
        var general = 0
        var value = 0
        for lot in ship.lots {
            guard let item = commodities[lot.commodity], item.id == lot.commodity,
                  item.cargoUnitsPerItem > 0, lot.quantity > 0, lot.unitCost >= 0 else {
                throw CommandRejection(.invalidState, "Invalid cargo lot or item size.")
            }
            volume = try checkedCredits(Int128(volume) + Int128(item.cargoUnitsPerItem) * Int128(lot.quantity))
            if lot.commodity != bay?.commodity {
                general = try checkedCredits(Int128(general) + Int128(item.cargoUnitsPerItem) * Int128(lot.quantity))
            }
            value = try checkedCredits(Int128(value) + Int128(lot.unitCost) * Int128(lot.quantity))
        }
        let reserved = bay?.capacity ?? 0
        guard volume <= ship.cargoCapacity, reserved >= 0, general <= ship.cargoCapacity - reserved else {
            throw CommandRejection(.invalidState, "The hold is over capacity.")
        }
        return volume
    }

    /// Can this configuration take this job after unloading? Inventory,
    /// cash, distance and deadlines are checked against the live market.
    public func canHaul(_ lane: FreightLane, on ship: ShipState) -> Bool {
        guard lane.accepts(hulls[ship.hull]), lane.quantity > 0,
              let size = commodities[lane.commodity]?.cargoUnitsPerItem, size > 0 else { return false }
        var empty = ship
        empty.lots = []
        return lane.quantity <= availableVolume(on: empty, for: lane.commodity) / size
    }

    /// Passing nil asks for general space (including space for a sealed crate).
    public func availableVolume(on ship: ShipState, for item: CommodityID? = nil) -> Int {
        guard let used = try? checkedVolume(of: ship) else { return 0 }
        let free = ship.cargoCapacity - used
        guard let bay = ship.configuration.bay, bay.commodity != item,
              let definition = commodities[bay.commodity] else { return free }
        let filled = ship.cargo[bay.commodity, default: 0] * definition.cargoUnitsPerItem
        return free - max(0, bay.capacity - filled)
    }
}

public extension ShipState {
    func basis(of commodity: CommodityID, quantity: Int) throws -> CargoBasis {
        var copy = self
        return try copy.consume(commodity, quantity: quantity)
    }

    func manifest() throws -> [CargoBasis] {
        try cargo.sorted { $0.key.rawValue < $1.key.rawValue }.map {
            try basis(of: $0.key, quantity: $0.value)
        }
    }

    internal mutating func load(_ newLots: [CargoLot]) throws {
        for lot in newLots {
            if let last = lots.last, last.commodity == lot.commodity,
               last.unitCost == lot.unitCost, last.opening == lot.opening {
                lots[lots.count - 1].quantity = try checkedCredits(Int128(last.quantity) + Int128(lot.quantity))
            } else {
                lots.append(lot)
            }
        }
    }

    /// Remove exactly the FIFO prefix for this good, leaving the basis of
    /// every other item untouched. The same routine prices partial sales.
    internal mutating func consume(_ commodity: CommodityID, quantity: Int) throws -> CargoBasis {
        guard quantity > 0 else { throw CommandRejection(.invalidQuantity, "Choose at least one item.") }
        var remaining = quantity
        var retained: [CargoLot] = []
        var cost = 0, openingCost = 0, openingQuantity = 0
        for var lot in lots {
            if lot.commodity == commodity, remaining > 0 {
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
    // Older ledgers already retain the lifetime number of signed jobs.
    // Keep other paid trips independently of the rotating receipt history.
    private var otherPaidTrips: Int?
    private var publicFlights: Int?
    private var peopleDelivered: Int?
    private var earnedFares: Int?
    public var passengerFlights: Int { publicFlights ?? 0 }
    public var passengersCarried: Int { peopleDelivered ?? 0 }
    public var passengerIncome: Int { earnedFares ?? 0 }
    public var serviceTrips: Int { Int(clamping: Int128(completedJobs) + Int128(passengerFlights)) }
    public var paidTrips: Int { Int(clamping: Int128(serviceTrips) + Int128(otherPaidTrips ?? 0)) }

    /// A freight charter already scored a signed delivery. Public bookings
    /// count once per flight, however many seats and spot sales it contains.
    mutating func recordPassengers(_ receipt: VoyageReceipt) throws {
        guard receipt.passengerFare > 0 else { return }
        peopleDelivered = try checkedCredits(Int128(passengersCarried) + Int128(receipt.manifest.passengerCount))
        earnedFares = try checkedCredits(Int128(passengerIncome) + Int128(receipt.passengerFare))
        if receipt.manifest.passengers != nil {
            publicFlights = try checkedCredits(Int128(passengerFlights) + 1)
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
