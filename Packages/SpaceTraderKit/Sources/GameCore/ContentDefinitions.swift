import Foundation
import OrbitalMechanics

/// Commodities in a storage class must remain inside compatible tanks.
/// Ordinary freight can still use general space and single-product bays.
public enum CargoStorage: String, Codable, Sendable {
    case cryogenic

    public var title: String {
        switch self {
        case .cryogenic: "Cryogenic gas"
        }
    }
}

public struct CommodityDefinition: Codable, Equatable, Sendable {
    public var id: CommodityID
    public var displayName: String
    public var cargoUnitsPerItem: Int

    public var storage: CargoStorage?

    public init(id: CommodityID, displayName: String, cargoUnitsPerItem: Int, storage: CargoStorage? = nil) {
        self.storage = storage
        self.id = id
        self.displayName = displayName
        self.cargoUnitsPerItem = cargoUnitsPerItem
    }
}

public struct CelestialBodyDefinition: Codable, Equatable, Sendable {
    public var id: CelestialBodyID
    public var displayName: String
    public var orbit: KeplerOrbit

    public init(
        id: CelestialBodyID,
        displayName: String,
        orbitalRadiusAstronomicalUnits: Double,
        orbitalPeriodSeconds: Int64,
        phaseAtEpochRadians: Double,
        eccentricity: Double = 0,
        longitudeOfPerihelionRadians: Double = 0
    ) {
        self.id = id
        self.displayName = displayName
        self.orbit = KeplerOrbit(
            radiusAstronomicalUnits: orbitalRadiusAstronomicalUnits,
            periodSeconds: orbitalPeriodSeconds,
            phaseAtEpochRadians: phaseAtEpochRadians,
            eccentricity: eccentricity,
            longitudeOfPerihelionRadians: longitudeOfPerihelionRadians
        )
    }
}

/// Production is measured in thousandths of an item per absolute game day.
/// Price multipliers use parts per thousand, so no rounding mode depends on
/// the platform or the order in which time is advanced.
public struct MarketRule: Codable, Equatable, Sendable {
    public var basePrice: Int
    public var targetStock: Int
    public var storageCapacity: Int
    public var productionMilliPerDay: Int
    public var consumptionMilliPerDay: Int
    public var minimumPermille: Int
    public var maximumPermille: Int
    public var sensitivityPermille: Int
    /// Independent carriers close this fraction of the gap to target
    /// stock per day. A difficult import can depend more on the player.
    public var freightDays: Int?

    public init(
        basePrice: Int, targetStock: Int, storageCapacity: Int,
        productionMilliPerDay: Int, consumptionMilliPerDay: Int,
        minimumPermille: Int = 600, maximumPermille: Int = 1_800, sensitivityPermille: Int = 800
    ) {
        self.basePrice = basePrice
        self.targetStock = targetStock
        self.storageCapacity = storageCapacity
        self.productionMilliPerDay = productionMilliPerDay
        self.consumptionMilliPerDay = consumptionMilliPerDay
        self.minimumPermille = minimumPermille
        self.maximumPermille = maximumPermille
        self.sensitivityPermille = sensitivityPermille
    }
}

public struct StationServiceDefinition: Codable, Equatable, Sendable {
    public static let unavailable = StationServiceDefinition(propellantUnitPrice: 0)
    public var propellantUnitPrice: Int
    public init(propellantUnitPrice: Int) { self.propellantUnitPrice = propellantUnitPrice }
}

/// Semantic presentation references stay as strings here so GameCore does not
/// depend on the platform asset catalog or GameContent's `AssetID` wrapper.
public struct StationVisualIdentity: Codable, Equatable, Sendable {
    public var theme: String
    public var backgroundAssetName: String?
    public var foregroundAssetName: String?
    public var authorityPortraitAssetName: String?
    public var mapIconAssetName: String?
    public var homeIconAssetName: String?

    public init(
        theme: String,
        backgroundAssetName: String? = nil,
        foregroundAssetName: String? = nil,
        authorityPortraitAssetName: String? = nil,
        mapIconAssetName: String? = nil,
        homeIconAssetName: String? = nil
    ) {
        self.theme = theme
        self.backgroundAssetName = backgroundAssetName
        self.foregroundAssetName = foregroundAssetName
        self.authorityPortraitAssetName = authorityPortraitAssetName
        self.mapIconAssetName = mapIconAssetName
        self.homeIconAssetName = homeIconAssetName
    }
}

public struct StationDefinition: Codable, Equatable, Sendable {
    public var id: StationID
    public var displayName: String
    public var body: CelestialBodyID
    public var marketRules: [CommodityID: MarketRule]
    public var services: StationServiceDefinition
    public var visualIdentity: StationVisualIdentity

    public init(
        id: StationID,
        displayName: String,
        body: CelestialBodyID,
        marketRules: [CommodityID: MarketRule] = [:],
        services: StationServiceDefinition = .unavailable,
        visualIdentity: StationVisualIdentity = StationVisualIdentity(theme: "Unspecified")
    ) {
        self.id = id
        self.displayName = displayName
        self.body = body
        self.marketRules = marketRules
        self.services = services
        self.visualIdentity = visualIdentity
    }
}

public struct CharacterDefinition: Codable, Equatable, Sendable {
    public var id: CharacterID
    public var displayName: String
    public var role: String
    public var station: StationID

    public init(id: CharacterID, displayName: String, role: String, station: StationID) {
        self.id = id
        self.displayName = displayName
        self.role = role
        self.station = station
    }
}

public struct GameCatalog: Codable, Equatable, Sendable {
    public var commodities: [CommodityID: CommodityDefinition]
    public var hulls: [ShipHullID: ShipHullDefinition]
    public var bodies: [CelestialBodyID: CelestialBodyDefinition]
    public var stations: [StationID: StationDefinition]
    public var characters: [CharacterID: CharacterDefinition]
    public var freightLanes: [FreightLane]
    public var starliners: [StarlinerService]
    public var passengerNetwork: PassengerNetwork?
    public var stories: [WorldStory]
    public internal(set) var contentPacks: [ContentPin] = []
    /// Built-in personal correspondence. Assembled from the app bundle,
    /// never from a save's pins, and outside the pack library's limits.
    public internal(set) var lives: CaptainLives?
    public package(set) var expansions: [MarketExpansion] = []
    public internal(set) var economyModules: [EconomyModule] = []
    public internal(set) var economyRecipes: [StationID: [EconomyModule.Recipe]] = [:]
    public package(set) var workshops: [Workshop] = []
    public package(set) var settlements: [StationID: SettlementPlan] = [:]
    public package(set) var industries: [IndustrySite] = []
    public package(set) var supplyPrograms: [SupplyProgram] = []
    var episodeTemplates: [OrbitDocument.Story] = []
    var surpriseTemplates: [OrbitDocument.Story] = []
    /// Ordinary quotes suppress calendar publication and unpublished letters.
    /// A sandbox may advance only the draft whose choices it is testing.
    var rehearsingCampaign: StoryReference?
    @OptionalSnapshot public package(set) var belt: BeltRegion?
    @OptionalSnapshot public package(set) var registry: MerchantRegistry?
    public package(set) var firstRegistration: ShipID?
    public package(set) var starts: [CaptainOrigin: CareerStart] = [:]
    public package(set) var projects: [StationID: StationProject] = [:]
    /// Market pricing for public freight. Nil posts every lane at its
    /// catalog rate, as in fixtures and careers without a license.
    public package(set) var freightDemand: FreightDemandRules?
    /// Every earlier edition of those rules a release has posted with, in
    /// order. Saved and signed terms are checked against their own edition.
    public package(set) var earlierFreightDemand: [FreightDemandRules] = []

    public init(
        commodities: [CommodityID: CommodityDefinition],
        hulls: [ShipHullID: ShipHullDefinition],
        bodies: [CelestialBodyID: CelestialBodyDefinition],
        stations: [StationID: StationDefinition],
        characters: [CharacterID: CharacterDefinition],
        freightLanes: [FreightLane] = [],
        starliners: [StarlinerService] = [],
        stories: [WorldStory] = []
    ) {
        self.commodities = commodities
        self.hulls = hulls
        self.bodies = bodies
        self.stations = stations
        self.characters = characters
        self.freightLanes = freightLanes
        self.starliners = starliners
        self.stories = stories
    }

    public func cargoUnitsUsed(by ship: ShipState) -> Int {
        (try? checkedVolume(of: ship)) ?? Int.max
    }
}

public struct GameScenario: Codable, Equatable, Sendable {
    public var catalog: GameCatalog
    public var initialState: GameState

    public init(catalog: GameCatalog, initialState: GameState) {
        self.catalog = catalog
        self.initialState = initialState
    }
}
