import Foundation
import OrbitalMechanics

public struct ShipState: Codable, Equatable, Sendable {
    public var id: ShipID
    public let hull: ShipHullID
    public var displayName: String
    /// The oldest lot is sold first. The displayed hold is derived from these
    /// entries, so a cargo count cannot get out of sync with its cost basis.
    public var lots: [CargoLot]
    public var cargo: [CommodityID: Int] {
        lots.reduce(into: [:]) { result, lot in
            result[lot.commodity] = Int(clamping: Int128(result[lot.commodity, default: 0]) + Int128(lot.quantity))
        }
    }
    public internal(set) var configuration: ShipConfiguration
    public var fuel: Int
    public var condition: Int
    private var savedRecord: ShipRecord?
    public internal(set) var record: ShipRecord {
        get { savedRecord ?? ShipRecord() }
        set { savedRecord = newValue }
    }
    /// A boarded ship follows the captain. Every other hull occupies one berth.
    public var berth: StationID?
    public internal(set) var fuelPurchasesAtPort = 0

    public init(
        id: ShipID,
        model: ShipHullDefinition,
        displayName: String,
        cargo: [CommodityID: Int],
        fuel: Int,
        condition: Int,
        openingCosts: [CommodityID: Int] = [:]
    ) {
        self.id = id
        self.hull = model.id
        self.displayName = displayName
        self.lots = cargo.keys.sorted { $0.rawValue < $1.rawValue }.map {
            CargoLot(commodity: $0, quantity: cargo[$0, default: 0], unitCost: openingCosts[$0, default: 0], opening: true)
        }
        self.configuration = ShipConfiguration(model)
        self.fuel = fuel
        self.condition = condition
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
    public internal(set) var project: ProjectProgress?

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

/// Projecting a scheduled trip makes several snapshots on one synchronous
/// stack. Share immutable signed terms, replacing the box on assignment.
/// The checkpoint still contains the manifest directly under its usual key.
@propertyWrapper
public indirect enum SignedManifest: Codable, Equatable, Sendable {
    case value(FlightManifest)

    public var wrappedValue: FlightManifest {
        get { switch self { case .value(let manifest): return manifest } }
        set { self = .value(newValue) }
    }

    public init(wrappedValue: FlightManifest) { self = .value(wrappedValue) }
    public init(from decoder: Decoder) throws { self = .value(try FlightManifest(from: decoder)) }
    public func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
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
    @SignedManifest public var manifest: FlightManifest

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
    // Keep a signed manifest off the synchronous command stack. Only
    // immutable values are shared when projecting routes on a state copy.
    private indirect enum Tender: Codable, Equatable, Sendable { case signed(BeltShift) }
    private var tender: Tender?
    public internal(set) var beltFlight: BeltShift? {
        get { if case .signed(let run) = tender { return run }; return nil }
        set { tender = newValue.map(Tender.signed) }
    }
    private var savedBeltReceipts: [BeltReceipt]?
    public internal(set) var beltReceipts: [BeltReceipt] {
        get { savedBeltReceipts ?? [] }
        set { savedBeltReceipts = newValue }
    }
    public var isTravelling: Bool { activeJourney != nil || passage != nil || beltFlight != nil }
    public var bookedArrival: GameTime? { activeJourney?.arrivesAt ?? passage?.ticket.arrival ?? beltFlight?.arrival }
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

extension GameState {
    /// Use the same flight invariants for a paused save and a live tick.
    /// Never recalculate a booked intercept with newer model performance.
    func checkJourney(_ journey: ActiveJourney, catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The ship and its voyage disagree.")
        if let flight = journey.manifest.passengers {
            let booking = flight.booking
            guard let ship = player.boardedShip, let hull = catalog.hulls[ship.hull],
                  !journey.manifest.sponsored, journey.manifest.contract == nil,
                  flight.arrival == journey.arrivesAt, journey.arrivesAt <= booking.dueAt else { throw invalid }
            try booking.check(on: hull, from: journey.origin, to: journey.destination, at: journey.departedAt)
        }
        guard let ship = player.boardedShip, ship.id == journey.ship, player.activeShip == ship.id,
              player.currentStation == nil, passage == nil, !journey.id.rawValue.isEmpty,
              journey.departedAt >= .zero, journey.departedAt <= currentTime, currentTime < journey.arrivesAt,
              journey.origin != journey.destination, journey.phaseErrorRadians.isFinite,
              catalog.stations[journey.origin]?.id == journey.origin,
              catalog.stations[journey.destination]?.id == journey.destination,
              journey.fuelCommitted > 0, ship.fuel >= 0, journey.projectedArrivalFuel == ship.fuel,
              Int128(ship.fuel) + Int128(journey.fuelCommitted) <= Int128(ship.fuelCapacity),
              (try? catalog.checkedVolume(of: ship)) != nil,
              catalog.availableVolume(on: ship) >= journey.manifest.sealedUnits,
              (try? ship.manifest()) == journey.manifest.cargo,
              !journey.manifest.sponsored || journey.manifest.contract == nil,
              journey.manifest.contract.map({ $0.origin == journey.origin && $0.destination == journey.destination }) ?? true
        else { throw invalid }
    }

    /// Resolve the whole checkpoint on a copy before either a same-second
    /// resume or an offline advance. No partially repaired state escapes.
    package func restored(in catalog: GameCatalog) throws -> GameState {
        try catalog.validateFreight()
        var copy = self
        try copy.restoreShips(catalog: catalog)
        try copy.checkLocations(catalog: catalog)
        if let flight = copy.activeJourney { try copy.checkJourney(flight, catalog: catalog) }
        try copy.checkWarehouses(catalog: catalog)
        try copy.checkProjects(catalog: catalog)
        if let registry = catalog.registry {
            // New stories may recognize past work. Deliver the introduction
            // once at the checkpoint, without replaying a sale or its reward.
            copy.captain?.awardMilestones(at: currentTime, registry: registry)
        }
        try copy.checkCaptain(catalog: catalog)
        try copy.checkWire(catalog: catalog)
        try copy.checkOrders(catalog: catalog)
        try copy.restoreFreight(catalog: catalog)
        return copy
    }
}
