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
    // Absent unless this hull holds signed through freight. Custody stays
    // with the hull when the captain parks it, boards another or flies on.
    private var savedConsignments: [Consignment]?
    public internal(set) var consignments: [Consignment] {
        get { savedConsignments ?? [] }
        set { savedConsignments = newValue.isEmpty ? nil : newValue }
    }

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
    public internal(set) var settlement: SettlementProgress?
    var industrialHistory: [IndustryNotice]?
    public var industry: IndustryNotice? { industrialHistory?.last }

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

/// Deep forecasts can hold many independent timelines on a Swift worker
/// stack. Store large records indirectly. Assigning to a copy replaces
/// just that value, and Codable still writes the original save format.
@propertyWrapper
public indirect enum SnapshotValue<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    case value(Value)

    public var wrappedValue: Value {
        get { switch self { case .value(let record): return record } }
        set { self = .value(newValue) }
    }

    public init(wrappedValue: Value) { self = .value(wrappedValue) }
    public init(from decoder: Decoder) throws { self = .value(try Value(from: decoder)) }
    public func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
}

/// A large optional record held like `SnapshotValue`, one word inline and
/// nothing allocated while empty. It is saved exactly as a plain optional:
/// the key is absent when nil.
@propertyWrapper
public struct OptionalSnapshot<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    private var record: SnapshotValue<Value>?

    public var wrappedValue: Value? {
        get { record?.wrappedValue }
        set { record = newValue.map(SnapshotValue.value) }
    }

    public init(wrappedValue: Value?) { record = wrappedValue.map(SnapshotValue.value) }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        self.init(wrappedValue: container.decodeNil() ? nil : try container.decode(Value.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value = wrappedValue { try container.encode(value) } else { try container.encodeNil() }
    }
}

// Synthesized coding picks these over the generic members wherever the
// wrapper is used.
public extension KeyedDecodingContainer {
    func decode<Value>(_: OptionalSnapshot<Value>.Type, forKey key: Key) throws -> OptionalSnapshot<Value> {
        OptionalSnapshot(wrappedValue: try decodeIfPresent(Value.self, forKey: key))
    }
}

public extension KeyedEncodingContainer {
    mutating func encode<Value>(_ snapshot: OptionalSnapshot<Value>, forKey key: Key) throws {
        try encodeIfPresent(snapshot.wrappedValue, forKey: key)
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
    @SnapshotValue public var manifest: FlightManifest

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
    var networkRevision: Int?
    @OptionalSnapshot public var activeJourney: ActiveJourney?
    @OptionalSnapshot public var passage: Passage?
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
    private var savedOrders: SnapshotValue<CaptainOrders>?
    public internal(set) var orders: CaptainOrders {
        get { savedOrders?.wrappedValue ?? CaptainOrders() }
        // Pausing then resuming an otherwise untouched career must leave
        // the same checkpoint as an uninterrupted crossing.
        set { savedOrders = newValue == CaptainOrders() ? nil : .value(newValue) }
    }
    public var isPaused: Bool { savedOrders?.wrappedValue.paused == true }
    var shipExchange: ShipExchange?
    @SnapshotValue public var ledger = VoyageLedger()
    public var board = FreightBoard()
    /// The exchange opens the wire after the first freight delivery.
    public internal(set) var world: WorldCalendar?
    var campaignHistory: [CampaignRun]? { didSet { notePersonalMail() } }
    /// The built-in personal edition this career has been checked against,
    /// set at the first evaluation once the wire is open. Absent from earlier
    /// saves, which open a qualifying letter once at their checkpoint.
    var personalMailEdition: Int?
    var supplierHistory: [SupplyDecision]?
    var commissions: [WireCommission]?
    var master: MasterDesk?
    /// Optional scenario seed, chosen once when a new career is created.
    public var worldSeed: UInt64?
    /// Recent public deliveries by buyer and route. Absent before the first.
    public internal(set) var freightHistory: FreightHistory?
    // Absent until the first through freight closes.
    private var savedConsignmentOutcomes: [ConsignmentOutcome]?
    public internal(set) var consignmentOutcomes: [ConsignmentOutcome] {
        get { savedConsignmentOutcomes ?? [] }
        set { savedConsignmentOutcomes = newValue.isEmpty ? nil : newValue }
    }
    // Absent until a captain plans a stop.
    private var savedVoyagePlans: [VoyagePlan]?
    private var savedPlanCounter: Int?
    /// The captain's working itineraries, one per hull. They authorize
    /// nothing. Every desk shows and edits the same one.
    public internal(set) var voyagePlans: [VoyagePlan] {
        get { savedVoyagePlans ?? [] }
        set { savedVoyagePlans = newValue.isEmpty ? nil : newValue }
    }
    /// Never reused, so a revision names one version of one plan.
    var planCounter: Int {
        get { savedPlanCounter ?? 0 }
        set { savedPlanCounter = newValue == 0 ? nil : newValue }
    }
    // Absent until a captain saves a strategy.
    private var savedStandingPresets: [StandingPreset]?
    private var savedPresetCounter: Int?
    /// Named standing orders kept with the career, in the order they were
    /// first saved. They authorize nothing. See `StandingPreset`.
    public internal(set) var standingPresets: [StandingPreset] {
        get { savedStandingPresets ?? [] }
        set { savedStandingPresets = newValue.isEmpty ? nil : newValue }
    }
    /// Never reused, so an id or revision names one preset or one version.
    var presetCounter: Int {
        get { savedPresetCounter ?? 0 }
        set { savedPresetCounter = newValue == 0 ? nil : newValue }
    }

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
    func checkJourney(_ journey: ActiveJourney, catalog: GameCatalog) throws {
        guard player.activeShip == journey.ship, player.currentStation == nil,
              passage == nil, beltFlight == nil, let ship = player.ownedShips[journey.ship] else {
            throw CommandRejection(.invalidState, "The captain and assigned vessel disagree.")
        }
        try journey.validate(vessel: ship, at: currentTime, catalog: catalog)
    }

    /// Resolve the whole checkpoint on a copy before either a same-second
    /// resume or an offline advance. No partially repaired state escapes.
    package func restored(in catalog: GameCatalog) throws -> GameState {
        try catalog.validateFreight()
        guard !catalog.contentPacks.contains(where: { ($0.announcedAt ?? .zero) > currentTime }) else {
            throw CommandRejection(.invalidState, "A filing is dated after this checkpoint.")
        }
        var copy = self
        try copy.openMarkets(in: catalog)
        try copy.restoreShips(catalog: catalog)
        try copy.checkLocations(catalog: catalog)
        if let flight = copy.activeJourney { try copy.checkJourney(flight, catalog: catalog) }
        try copy.checkConsignments(catalog: catalog)
        try copy.checkVoyagePlans(catalog: catalog)
        try copy.checkStandingPresets(catalog: catalog)
        // A career saved before personal mail shipped opens its own letter at
        // the checkpoint. A later save already holds it, and its edition stamp
        // keeps a deleted history from being sent again.
        if copy.personalMailEdition == nil {
            guard !copy.campaigns.contains(where: { $0.source.isPersonal }) else {
                throw CommandRejection(.invalidState, "The correspondence, industry records and signed freight disagree.")
            }
            if !catalog.stories.isEmpty { try copy.beginPersonalCampaigns(catalog: catalog) }
        }
        try copy.checkCampaigns(catalog: catalog)
        copy.notePersonalMail()
        try copy.checkSettlements(catalog: catalog)
        try copy.checkWarehouses(catalog: catalog)
        try copy.checkProjects(catalog: catalog)
        if let registry = catalog.registry {
            copy.rememberLegacyCareer(catalog: catalog)
            // New stories may recognize past work. Deliver the introduction
            // once at the checkpoint, without replaying a sale or its reward.
            let letters = copy.captain?.log.count
            copy.captain?.awardMilestones(at: currentTime, registry: registry)
            // Only a letter first awarded here can open a commission that an
            // installed pack waits for. Saved history was verified above.
            if copy.captain?.log.count != letters, !catalog.stories.isEmpty { try copy.beginCampaigns(catalog: catalog) }
        }
        try copy.checkCaptain(catalog: catalog)
        try copy.checkFreightHistory()
        try copy.checkCommissions(catalog: catalog)
        try copy.checkMaster(catalog: catalog)
        try copy.checkSupply(catalog: catalog)
        try copy.checkWire(catalog: catalog)
        try copy.checkOrders(catalog: catalog)
        try copy.restoreFreight(catalog: catalog)
        return copy
    }
}
