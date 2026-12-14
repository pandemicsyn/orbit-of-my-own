import Foundation
import OrbitalMechanics

public struct ShipState: Codable, Equatable, Sendable {
    public var id: ShipID
    public var hull: ShipHullID
    public var displayName: String
    /// The oldest lot is sold first. The displayed hold is derived from these
    /// entries, so a cargo count cannot get out of sync with its cost basis.
    public var lots: [CargoLot]
    public var cargo: [CommodityID: Int] {
        lots.reduce(into: [:]) { result, lot in
            result[lot.commodity] = Int(clamping: Int128(result[lot.commodity, default: 0]) + Int128(lot.quantity))
        }
    }
    public var cargoCapacity: Int
    public var fuel: Int
    public var fuelCapacity: Int
    public var condition: Int
    private var savedRecord: ShipRecord?
    public internal(set) var record: ShipRecord {
        get { savedRecord ?? ShipRecord() }
        set { savedRecord = newValue }
    }
    public var installedModules: [ModuleID]
    /// A boarded ship follows the captain. Every other hull occupies one berth.
    public var berth: StationID?
    public internal(set) var fuelPurchasesAtPort = 0

    public init(
        id: ShipID,
        hull: ShipHullID,
        displayName: String,
        cargo: [CommodityID: Int],
        cargoCapacity: Int,
        fuel: Int,
        fuelCapacity: Int,
        condition: Int,
        installedModules: [ModuleID],
        openingCosts: [CommodityID: Int] = [:]
    ) {
        self.id = id
        self.hull = hull
        self.displayName = displayName
        self.lots = cargo.keys.sorted { $0.rawValue < $1.rawValue }.map {
            CargoLot(commodity: $0, quantity: cargo[$0, default: 0], unitCost: openingCosts[$0, default: 0], opening: true)
        }
        self.cargoCapacity = cargoCapacity
        self.fuel = fuel
        self.fuelCapacity = fuelCapacity
        self.condition = condition
        self.installedModules = installedModules
    }
}

public struct PlayerState: Codable, Equatable, Sendable {
    public var credits: Int
    public var ownedShips: [ShipID: ShipState]
    public var activeShip: ShipID?
    public internal(set) var nextSerial = 2
    public internal(set) var lockers: [StationID: [UtilityFitting: Int]] = [:]

    private var savedSystems: [StationID: [ShipSystem: Int]]?
    public internal(set) var systemLockers: [StationID: [ShipSystem: Int]] {
        get { savedSystems ?? [:] }
        set { savedSystems = newValue }
    }

    public var boardedShip: ShipState? {
        guard let activeShip, let ship = ownedShips[activeShip], ship.berth == nil else { return nil }
        return ship
    }

    public func location(of id: ShipID) -> StationID? {
        guard let ship = ownedShips[id] else { return nil }
        return activeShip == id ? currentStation : ship.berth
    }

    public var hangar: [ShipState] {
        ownedShips.values.sorted { a, b in
            func rank(_ ship: ShipState) -> Int {
                if ship.id == activeShip { return 0 }
                return ship.berth == currentStation ? 1 : 2
            }
            return (rank(a), a.berth?.rawValue ?? "", a.displayName, a.id.rawValue)
                < (rank(b), b.berth?.rawValue ?? "", b.displayName, b.id.rawValue)
        }
    }
    public var currentStation: StationID?

    public init(
        credits: Int,
        ownedShips: [ShipID: ShipState],
        activeShip: ShipID?,
        currentStation: StationID?
    ) {
        self.credits = credits
        self.ownedShips = ownedShips
        self.activeShip = activeShip
        self.currentStation = currentStation
    }
}

public struct MarketListing: Codable, Equatable, Sendable {
    /// One unit is 1,000 milliunits. Only whole units are traded.
    public var stockMilli: Int
    public var stock: Int { stockMilli / 1_000 }

    public init(stock: Int) {
        stockMilli = Int(clamping: Int128(stock) * 1_000)
    }
}

public struct MarketState: Codable, Equatable, Sendable {
    public var station: StationID
    public var listings: [CommodityID: MarketListing]
    public var lastUpdatedAt: GameTime

    public init(
        station: StationID,
        listings: [CommodityID: MarketListing],
        lastUpdatedAt: GameTime
    ) {
        self.station = station
        self.listings = listings
        self.lastUpdatedAt = lastUpdatedAt
    }
}

public struct ActiveJourney: Codable, Equatable, Sendable {
    public var id: JourneyID
    public var ship: ShipID
    public var origin: StationID
    public var destination: StationID
    public var departedAt: GameTime
    public var arrivesAt: GameTime
    public var burnProfile: BurnProfile
    public var fuelCommitted: Int
    public var projectedArrivalFuel: Int
    public var phaseErrorRadians: Double
    public var alignment: TransferAlignment
    public var manifest: FlightManifest

    public init(
        ship: ShipID,
        origin: StationID,
        destination: StationID,
        departedAt: GameTime,
        arrivesAt: GameTime,
        id: JourneyID = JourneyID(rawValue: "journey.unidentified"),
        burnProfile: BurnProfile = .standard,
        fuelCommitted: Int = 0,
        projectedArrivalFuel: Int = 0,
        phaseErrorRadians: Double = 0,
        alignment: TransferAlignment = .unknown,
        manifest: FlightManifest = FlightManifest()
    ) {
        self.id = id
        self.ship = ship
        self.origin = origin
        self.destination = destination
        self.departedAt = departedAt
        self.arrivesAt = arrivesAt
        self.burnProfile = burnProfile
        self.fuelCommitted = fuelCommitted
        self.projectedArrivalFuel = projectedArrivalFuel
        self.phaseErrorRadians = phaseErrorRadians
        self.alignment = alignment
        self.manifest = manifest
    }
}

public struct GameState: Codable, Equatable, Sendable {
    public var currentTime: GameTime
    public var player: PlayerState
    public var markets: [StationID: MarketState]
    public var activeJourney: ActiveJourney?
    public var passage: Passage?
    public var isTravelling: Bool { activeJourney != nil || passage != nil }
    public var bookedArrival: GameTime? { activeJourney?.arrivesAt ?? passage?.ticket.arrival }
    public internal(set) var captain: CaptainRecord?
    // Absent in a new career and in checkpoints from before the orders desk.
    private var savedOrders: CaptainOrders?
    public internal(set) var orders: CaptainOrders {
        get { savedOrders ?? CaptainOrders() }
        set { savedOrders = newValue }
    }
    public var isPaused: Bool { savedOrders?.paused == true }
    var shipExchange: ShipExchange?
    public var ledger = VoyageLedger()
    public var board = FreightBoard()
    /// The exchange opens the wire after the first freight delivery.
    public internal(set) var world: WorldCalendar?
    /// Optional scenario seed, chosen once when a new career is created.
    public var worldSeed: UInt64?

    public init(
        currentTime: GameTime,
        player: PlayerState,
        markets: [StationID: MarketState],
        activeJourney: ActiveJourney?
    ) {
        self.currentTime = currentTime
        self.player = player
        self.markets = markets
        self.activeJourney = activeJourney
    }
}
