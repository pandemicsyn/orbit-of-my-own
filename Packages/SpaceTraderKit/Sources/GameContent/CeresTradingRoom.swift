import Foundation
import GameCore

public enum GameContent {
    /// The deterministic freight scenario.
    public static let coreLoop = makeScenario(registration: false)
    public static let newCareer = makeScenario(registration: true)

    private static func makeScenario(registration: Bool) -> GameScenario {
        let earth = CelestialBodyID(rawValue: "body.earth")
        let mercury = CelestialBodyID(rawValue: "body.mercury")
        let venus = CelestialBodyID(rawValue: "body.venus")
        let mars = CelestialBodyID(rawValue: "body.mars")
        let ceres = CelestialBodyID(rawValue: "body.ceres")
        let vesta = CelestialBodyID(rawValue: "body.vesta")
        let jupiter = CelestialBodyID(rawValue: "body.jupiter")
        let saturn = CelestialBodyID(rawValue: "body.saturn")
        let neptune = CelestialBodyID(rawValue: "body.neptune")

        let ceresStation = StationID(rawValue: "station.ceres-mining-one")
        let marsStation = StationID(rawValue: "station.mars-arcadia-exchange")
        let earthStation = StationID(rawValue: "station.earth-luna-gateway")
        let mercuryStation = StationID(rawValue: "station.mercury-helios-forge")
        let venusStation = StationID(rawValue: "station.venus-aerostat-exchange")
        let works = StationID(rawValue: "station.vesta-quiet-works")
        let callistoStation = StationID(rawValue: "station.callisto-freeport")
        let stillwater = StationID(rawValue: "station.titan-stillwater")
        let farSound = StationID(rawValue: "station.neptune-far-sound")

        let ship = ShipID(rawValue: registration ? "ship.player.1" : "ship.player.cicada")
        let hull = ShipHullID.cicada

        let water = CommodityID(rawValue: "commodity.water")
        let propellantCells = CommodityID(rawValue: "commodity.fuel")
        let food = CommodityID(rawValue: "commodity.food")
        let machinery = CommodityID(rawValue: "commodity.machinery")

        let ore = CommodityID(rawValue: "commodity.ore")
        let mail = CommodityID(rawValue: "commodity.mail")
        let network = ShippingNetwork(
            mercury: mercuryStation, venus: venusStation, earth: earthStation,
            mars: marsStation, ceres: ceresStation, vesta: works, callisto: callistoStation,
            titan: stillwater, neptune: farSound,
            ore: ore, mail: mail, water: water, food: food, machinery: machinery, cells: propellantCells
        )

        let commodities = [
            CommodityDefinition(id: .bearings, displayName: "Bearing Sets", cargoUnitsPerItem: 2),
            CommodityDefinition(id: ore, displayName: "Iron Ore", cargoUnitsPerItem: 1),
            CommodityDefinition(id: mail, displayName: "Mail Pods", cargoUnitsPerItem: 1),
            CommodityDefinition(id: water, displayName: "Water", cargoUnitsPerItem: 2),
            CommodityDefinition(
                id: propellantCells,
                displayName: "Propellant Cells",
                cargoUnitsPerItem: 1
            ),
            CommodityDefinition(id: food, displayName: "Food", cargoUnitsPerItem: 3),
            CommodityDefinition(id: machinery, displayName: "Machinery", cargoUnitsPerItem: 4),
        ]

        // Approximate J2000 shapes and apsidal directions, with our authored
        // longitudes at the game epoch. Callisto and Titan follow their primaries.
        let bodies = [
            CelestialBodyDefinition(
                id: mercury,
                displayName: "Mercury",
                orbitalRadiusAstronomicalUnits: 0.387,
                orbitalPeriodSeconds: 7_600_522,
                phaseAtEpochRadians: 1.1,
                eccentricity: 0.20564,
                longitudeOfPerihelionRadians: 77.46 * .pi / 180
            ),
            CelestialBodyDefinition(
                id: venus,
                displayName: "Venus",
                orbitalRadiusAstronomicalUnits: 0.723,
                orbitalPeriodSeconds: 19_414_166,
                phaseAtEpochRadians: 3.0,
                eccentricity: 0.00678,
                longitudeOfPerihelionRadians: 131.60 * .pi / 180
            ),
            CelestialBodyDefinition(
                id: earth,
                displayName: "Earth",
                orbitalRadiusAstronomicalUnits: 1.0,
                orbitalPeriodSeconds: 31_558_149,
                phaseAtEpochRadians: 0.15,
                eccentricity: 0.01671,
                longitudeOfPerihelionRadians: 102.94 * .pi / 180
            ),
            CelestialBodyDefinition(
                id: mars,
                displayName: "Mars",
                orbitalRadiusAstronomicalUnits: 1.524,
                orbitalPeriodSeconds: 59_355_072,
                phaseAtEpochRadians: 2.4,
                eccentricity: 0.09339,
                longitudeOfPerihelionRadians: -23.94 * .pi / 180
            ),
            CelestialBodyDefinition(
                id: ceres,
                displayName: "Ceres",
                orbitalRadiusAstronomicalUnits: 2.77,
                orbitalPeriodSeconds: 145_219_680,
                phaseAtEpochRadians: 4.1,
                eccentricity: 0.07914,
                longitudeOfPerihelionRadians: 152.98 * .pi / 180
            ),
            CelestialBodyDefinition(
                id: vesta,
                displayName: "Vesta",
                orbitalRadiusAstronomicalUnits: 2.36137,
                orbitalPeriodSeconds: 114_513_696,
                phaseAtEpochRadians: 3.57,
                eccentricity: 0.09020,
                longitudeOfPerihelionRadians: 255.17 * .pi / 180
            ),
            CelestialBodyDefinition(
                id: jupiter,
                displayName: "Jupiter",
                orbitalRadiusAstronomicalUnits: 5.204,
                orbitalPeriodSeconds: 374_335_776,
                phaseAtEpochRadians: 5.0,
                eccentricity: 0.04839,
                longitudeOfPerihelionRadians: 14.73 * .pi / 180
            ),
            CelestialBodyDefinition(
                id: saturn, displayName: "Saturn",
                orbitalRadiusAstronomicalUnits: 9.53668, orbitalPeriodSeconds: 929_292_363,
                phaseAtEpochRadians: 5.94, eccentricity: 0.05386,
                longitudeOfPerihelionRadians: 92.60 * .pi / 180
            ),
            CelestialBodyDefinition(
                id: neptune, displayName: "Neptune",
                orbitalRadiusAstronomicalUnits: 30.06992, orbitalPeriodSeconds: 5_200_418_560,
                phaseAtEpochRadians: 1.58, eccentricity: 0.00859,
                longitudeOfPerihelionRadians: 44.96 * .pi / 180
            ),
        ]

        let ceresRules: [CommodityID: MarketRule] = [
            ore: MarketRule(
                basePrice: 16, targetStock: 300, storageCapacity: 600,
                productionMilliPerDay: 780, consumptionMilliPerDay: 0
            ),
            mail: MarketRule(
                basePrice: 48, targetStock: 48, storageCapacity: 120,
                productionMilliPerDay: 0, consumptionMilliPerDay: 25
            ),
            water: MarketRule(
                basePrice: 24, targetStock: 120, storageCapacity: 240,
                productionMilliPerDay: 240, consumptionMilliPerDay: 60
            ),
            propellantCells: MarketRule(
                basePrice: 46, targetStock: 80, storageCapacity: 180,
                productionMilliPerDay: 80, consumptionMilliPerDay: 40
            ),
            food: MarketRule(
                basePrice: 50, targetStock: 100, storageCapacity: 180,
                productionMilliPerDay: 20, consumptionMilliPerDay: 160
            ),
            machinery: MarketRule(
                basePrice: 250, targetStock: 60, storageCapacity: 120,
                productionMilliPerDay: 10, consumptionMilliPerDay: 70
            ),
        ]

        let marsRules: [CommodityID: MarketRule] = [
            ore: MarketRule(
                basePrice: 36, targetStock: 300, storageCapacity: 600,
                productionMilliPerDay: 0, consumptionMilliPerDay: 520
            ),
            mail: MarketRule(
                basePrice: 50, targetStock: 48, storageCapacity: 120,
                productionMilliPerDay: 15, consumptionMilliPerDay: 0
            ),
            water: MarketRule(
                basePrice: 60, targetStock: 90, storageCapacity: 180,
                productionMilliPerDay: 40, consumptionMilliPerDay: 140
            ),
            propellantCells: MarketRule(
                // Keep room above the 161-cell equilibrium for a whole Sounding delivery.
                basePrice: 38, targetStock: 110, storageCapacity: 240,
                productionMilliPerDay: 200, consumptionMilliPerDay: 60
            ),
            food: MarketRule(
                basePrice: 48, targetStock: 100, storageCapacity: 200,
                productionMilliPerDay: 40, consumptionMilliPerDay: 160
            ),
            machinery: MarketRule(
                basePrice: 230, targetStock: 90, storageCapacity: 180,
                productionMilliPerDay: 160, consumptionMilliPerDay: 60
            ),
        ]

        let earthRules: [CommodityID: MarketRule] = [
            ore: MarketRule(
                basePrice: 39, targetStock: 300, storageCapacity: 600,
                productionMilliPerDay: 0, consumptionMilliPerDay: 500
            ),
            mail: MarketRule(
                basePrice: 43, targetStock: 48, storageCapacity: 120,
                productionMilliPerDay: 55, consumptionMilliPerDay: 0
            ),
            water: MarketRule(
                basePrice: 34, targetStock: 100, storageCapacity: 200,
                productionMilliPerDay: 80, consumptionMilliPerDay: 120
            ),
            propellantCells: MarketRule(
                basePrice: 48, targetStock: 100, storageCapacity: 200,
                productionMilliPerDay: 60, consumptionMilliPerDay: 140
            ),
            food: MarketRule(
                basePrice: 36, targetStock: 120, storageCapacity: 240,
                productionMilliPerDay: 260, consumptionMilliPerDay: 100
            ),
            machinery: MarketRule(
                basePrice: 220, targetStock: 100, storageCapacity: 200,
                productionMilliPerDay: 180, consumptionMilliPerDay: 80
            ),
        ]

        let mercuryRules: [CommodityID: MarketRule] = [
            ore: MarketRule(
                basePrice: 43, targetStock: 300, storageCapacity: 600,
                productionMilliPerDay: 0, consumptionMilliPerDay: 630
            ),
            mail: MarketRule(
                basePrice: 58, targetStock: 48, storageCapacity: 120,
                productionMilliPerDay: 0, consumptionMilliPerDay: 32
            ),
            water: MarketRule(
                basePrice: 45, targetStock: 100, storageCapacity: 200,
                productionMilliPerDay: 20, consumptionMilliPerDay: 140
            ),
            propellantCells: MarketRule(
                basePrice: 42, targetStock: 100, storageCapacity: 200,
                productionMilliPerDay: 160, consumptionMilliPerDay: 80
            ),
            food: MarketRule(
                basePrice: 123, targetStock: 100, storageCapacity: 180,
                productionMilliPerDay: 10, consumptionMilliPerDay: 140
            ),
            machinery: MarketRule(
                basePrice: 210, targetStock: 100, storageCapacity: 200,
                productionMilliPerDay: 180, consumptionMilliPerDay: 70
            ),
        ]

        let venusRules: [CommodityID: MarketRule] = [
            ore: MarketRule(
                basePrice: 26, targetStock: 300, storageCapacity: 600,
                productionMilliPerDay: 0, consumptionMilliPerDay: 65
            ),
            mail: MarketRule(
                basePrice: 53, targetStock: 48, storageCapacity: 120,
                productionMilliPerDay: 15, consumptionMilliPerDay: 0
            ),
            water: MarketRule(
                basePrice: 32, targetStock: 110, storageCapacity: 220,
                productionMilliPerDay: 180, consumptionMilliPerDay: 100
            ),
            propellantCells: MarketRule(
                basePrice: 50, targetStock: 90, storageCapacity: 180,
                productionMilliPerDay: 40, consumptionMilliPerDay: 120
            ),
            food: MarketRule(
                basePrice: 38, targetStock: 120, storageCapacity: 240,
                productionMilliPerDay: 220, consumptionMilliPerDay: 100
            ),
            machinery: MarketRule(
                basePrice: 328, targetStock: 80, storageCapacity: 160,
                productionMilliPerDay: 50, consumptionMilliPerDay: 130
            ),
        ]

        let callistoRules: [CommodityID: MarketRule] = [
            ore: MarketRule(
                basePrice: 15, targetStock: 300, storageCapacity: 600,
                productionMilliPerDay: 775, consumptionMilliPerDay: 0
            ),
            mail: MarketRule(
                basePrice: 64, targetStock: 48, storageCapacity: 120,
                productionMilliPerDay: 0, consumptionMilliPerDay: 40
            ),
            water: MarketRule(
                basePrice: 28, targetStock: 120, storageCapacity: 240,
                productionMilliPerDay: 220, consumptionMilliPerDay: 80
            ),
            propellantCells: MarketRule(
                basePrice: 36, targetStock: 110, storageCapacity: 220,
                productionMilliPerDay: 180, consumptionMilliPerDay: 70
            ),
            food: MarketRule(
                basePrice: 70, targetStock: 90, storageCapacity: 180,
                productionMilliPerDay: 20, consumptionMilliPerDay: 120
            ),
            machinery: MarketRule(
                basePrice: 300, targetStock: 70, storageCapacity: 140,
                productionMilliPerDay: 30, consumptionMilliPerDay: 120
            ),
        ]

        var stations = [
            StationDefinition(
                id: ceresStation,
                displayName: "Ceres Mining Station One",
                body: ceres,
                marketRules: ceresRules,
                services: StationServiceDefinition(
                    propellantUnitPrice: 14
                ),
                visualIdentity: StationVisualIdentity(
                    theme: "Gritty belt logistics and water extraction",
                    backgroundAssetName: "port.ceres.mining.background",
                    foregroundAssetName: "port.ceres.mining.foreground",
                    authorityPortraitAssetName: "character.ceres.trade-authority",
                    mapIconAssetName: "body.ceres.surface"
                )
            ),
            StationDefinition(
                id: marsStation,
                displayName: "Mars Arcadia Exchange",
                body: mars,
                marketRules: marsRules,
                services: StationServiceDefinition(
                    propellantUnitPrice: 11
                ),
                visualIdentity: StationVisualIdentity(
                    theme: "Corporate industrial port with military undertones",
                    backgroundAssetName: "port.mars.arcadia.background",
                    authorityPortraitAssetName: "character.mars.trade-authority",
                    mapIconAssetName: "body.mars.surface"
                )
            ),
            StationDefinition(
                id: earthStation,
                displayName: "Earth-Luna Gateway",
                body: earth,
                marketRules: earthRules,
                services: StationServiceDefinition(
                    propellantUnitPrice: 18
                ),
                visualIdentity: StationVisualIdentity(
                    theme: "Prosperous retro-idyllic commercial gateway",
                    backgroundAssetName: "port.earth-luna.gateway.background",
                    authorityPortraitAssetName: "character.earth-luna.trade-authority",
                    mapIconAssetName: "body.earth.surface"
                )
            ),
            StationDefinition(
                id: mercuryStation,
                displayName: "Mercury Helios Forge",
                body: mercury,
                marketRules: mercuryRules,
                services: StationServiceDefinition(
                    // Still the dearest pump. A loaded Cicada can cover the burn
                    // on machinery to Venus after the signed offers close.
                    propellantUnitPrice: 20
                ),
                visualIdentity: StationVisualIdentity(
                    theme: "Solar foundry under hard-light industrial protocols",
                    backgroundAssetName: "port.mercury.helios.background",
                    authorityPortraitAssetName: "character.mercury.trade-authority",
                    mapIconAssetName: "body.mercury.surface"
                )
            ),
            StationDefinition(
                id: venusStation,
                displayName: "Venus Aerostat Exchange",
                body: venus,
                marketRules: venusRules,
                services: StationServiceDefinition(
                    propellantUnitPrice: 16
                ),
                visualIdentity: StationVisualIdentity(
                    theme: "Cloudborne mercantile habitat with botanical civic spaces",
                    backgroundAssetName: "port.venus.aerostat.background",
                    authorityPortraitAssetName: "character.venus.trade-authority",
                    mapIconAssetName: "body.venus.surface"
                )
            ),
            StationDefinition(
                id: callistoStation,
                displayName: "Callisto Freeport",
                body: jupiter,
                marketRules: callistoRules,
                services: StationServiceDefinition(
                    propellantUnitPrice: 9
                ),
                visualIdentity: StationVisualIdentity(
                    theme: "Remote ice-port cooperative at the Jovian frontier",
                    backgroundAssetName: "port.callisto.freeport.background",
                    authorityPortraitAssetName: "character.callisto.trade-authority",
                    mapIconAssetName: "body.jupiter.surface",
                    homeIconAssetName: AssetManifest.callistoHome.rawValue
                )
            ),
        ]

        for index in stations.indices {
            stations[index].marketRules[.bearings] = network.bearingRule(at: stations[index].id)
        }
        stations.append(StationDefinition(
            id: network.vesta, displayName: "Vesta Quiet Works", body: vesta,
            marketRules: network.vestaRules,
            services: StationServiceDefinition(propellantUnitPrice: 15),
            visualIdentity: StationVisualIdentity(
                theme: "Precision bearings in an isolated workshop above Rheasilvia",
                backgroundAssetName: "port.vesta.quiet.background",
                authorityPortraitAssetName: "character.vesta.trade-authority",
                mapIconAssetName: "body.vesta.surface"
            )
        ))

        // The rates, opening stocks and customer orders for each new
        // warehouse arrive together in Economy-020-Outer.json.
        stations.append(StationDefinition(
            id: stillwater, displayName: "Titan Stillwater", body: saturn, marketRules: [:],
            services: StationServiceDefinition(propellantUnitPrice: 12),
            visualIdentity: StationVisualIdentity(
                theme: "The intake piers of Kraken Mare under amber haze",
                backgroundAssetName: "port.titan.stillwater.background",
                authorityPortraitAssetName: "character.titan.trade-authority",
                mapIconAssetName: "body.saturn.surface"
            )
        ))
        stations.append(StationDefinition(
            id: farSound, displayName: "Neptune Far Sound", body: neptune, marketRules: [:],
            services: StationServiceDefinition(propellantUnitPrice: 17),
            visualIdentity: StationVisualIdentity(
                theme: "A skimmer terminal in orbit above Neptune, crewed from Triton",
                backgroundAssetName: "port.neptune.far-sound.background",
                authorityPortraitAssetName: "character.neptune.trade-authority",
                mapIconAssetName: "body.neptune.surface"
            )
        ))

        let characters = [
            CharacterDefinition(
                id: CharacterID(rawValue: "character.titan.trade-authority"),
                displayName: "Tidekeeper Reva Das", role: "Stillwater Pump Cooperative", station: stillwater
            ),
            CharacterDefinition(
                id: CharacterID(rawValue: "character.neptune.trade-authority"),
                displayName: "Receiver Nilo Serrat", role: "Far Sound Skimmer Union", station: farSound
            ),
            CharacterDefinition(
                id: CharacterID(rawValue: "character.vesta.trade-authority"),
                displayName: "Examiner Tova Bell",
                role: "Vesta Gauge House",
                station: network.vesta
            ),
            CharacterDefinition(
                id: CharacterID(rawValue: "character.ceres.trade-authority"),
                displayName: "Controller Imani Vale",
                role: "Ceres Trade Authority",
                station: ceresStation
            ),
            CharacterDefinition(
                id: CharacterID(rawValue: "character.mars.trade-authority"),
                displayName: "Director Cassian Rook",
                role: "Arcadia Commercial Command",
                station: marsStation
            ),
            CharacterDefinition(
                id: CharacterID(rawValue: "character.earth-luna.trade-authority"),
                displayName: "Harbormaster Elara Finch",
                role: "Gateway Mercantile Office",
                station: earthStation
            ),
            CharacterDefinition(
                id: CharacterID(rawValue: "character.mercury.trade-authority"),
                displayName: "Warden Sera Kade",
                role: "Helios Materials Directorate",
                station: mercuryStation
            ),
            CharacterDefinition(
                id: CharacterID(rawValue: "character.venus.trade-authority"),
                displayName: "Broker Amara Sol",
                role: "Aerostat Exchange",
                station: venusStation
            ),
            CharacterDefinition(
                id: CharacterID(rawValue: "character.callisto.trade-authority"),
                displayName: "Portmaster Jun Okafor",
                role: "Jovian Freeport Authority",
                station: callistoStation
            ),
        ]

        let now = GameTime(elapsedSeconds: 12 * 86_400)
        let hulls = Dictionary(uniqueKeysWithValues: network.models.map { ($0.id, $0) })
        let cicada = ShipState(
            id: ship,
            model: hulls[hull]!,
            displayName: "Cicada",
            cargo: [water: 2, machinery: 1],
            fuel: 68,
            condition: 94,
            openingCosts: [water: 17, machinery: 389]
        )

        var catalog = GameCatalog(
            commodities: Dictionary(uniqueKeysWithValues: commodities.map { ($0.id, $0) }),
            hulls: hulls,
            bodies: Dictionary(uniqueKeysWithValues: bodies.map { ($0.id, $0) }),
            stations: Dictionary(uniqueKeysWithValues: stations.map { ($0.id, $0) }),
            characters: Dictionary(uniqueKeysWithValues: characters.map { ($0.id, $0) }),
            freightLanes: [
                FreightLane("Arcadia coolant", id: .arcadiaCoolant, from: ceresStation, to: marsStation, cargo: water, quantity: 10,
                            payment: 1_100, days: 145, earlyDays: 100, earlyBonus: 130, priorityDays: 80, priorityBonus: 310),
                FreightLane("Gateway cisterns", id: "gateway-cisterns", from: ceresStation, to: earthStation, cargo: water, quantity: 10,
                            payment: 1_260, days: 154, earlyDays: 96, earlyBonus: 125, priorityDays: 77, priorityBonus: 300),
                FreightLane("Freeport provisions", id: "freeport-provisions", from: ceresStation, to: callistoStation, cargo: food, quantity: 6,
                            payment: 1_480, days: 205, earlyDays: 136, earlyBonus: 190, priorityDays: 102, priorityBonus: 420),
                FreightLane("Mine overhaul", id: "mine-overhaul", from: marsStation, to: ceresStation, cargo: machinery, quantity: 6,
                            payment: 2_600, days: 168, earlyDays: 104, earlyBonus: 170, priorityDays: 78, priorityBonus: 405),
                FreightLane("Lunar tug reserve", id: .lunarTugReserve, from: marsStation, to: earthStation, cargo: propellantCells, quantity: 20,
                            payment: 1_490, days: 130, earlyDays: 70, earlyBonus: 160, priorityDays: 49, priorityBonus: 360),
                FreightLane("Greenhouse rations", id: "greenhouse-rations", from: earthStation, to: marsStation, cargo: food, quantity: 6,
                            payment: 1_250, days: 130, earlyDays: 81, earlyBonus: 175, priorityDays: 61, priorityBonus: 360),
                FreightLane("Belt pantry", id: "belt-pantry", from: earthStation, to: ceresStation, cargo: food, quantity: 8,
                            payment: 1_715, days: 160, earlyDays: 99, earlyBonus: 190, priorityDays: 76, priorityBonus: 420),
                FreightLane("Aerostat winches", id: "aerostat-winches", from: earthStation, to: venusStation, cargo: machinery, quantity: 5,
                            payment: 1_900, days: 116, earlyDays: 64, earlyBonus: 150, priorityDays: 49, priorityBonus: 335),
                FreightLane("Habitat water", id: "habitat-water", from: venusStation, to: earthStation, cargo: water, quantity: 10,
                            payment: 1_180, days: 112, earlyDays: 64, earlyBonus: 145, priorityDays: 48, priorityBonus: 310),
                FreightLane("Foundry mess", id: "foundry-mess", from: venusStation, to: mercuryStation, cargo: food, quantity: 6,
                            payment: 1_540, days: 96, earlyDays: 46, earlyBonus: 110, priorityDays: 34, priorityBonus: 235),
                FreightLane("Cloud deck spares", id: "cloud-deck-spares", from: mercuryStation, to: venusStation, cargo: machinery, quantity: 5,
                            payment: 2_620, days: 154, earlyDays: 78, earlyBonus: 95, priorityDays: 36, priorityBonus: 225),
                FreightLane("Lift station backup", id: "lift-station-backup", from: mercuryStation, to: venusStation, cargo: propellantCells, quantity: 16,
                            payment: 2_060, days: 143, earlyDays: 69, earlyBonus: 175, priorityDays: 35, priorityBonus: 375),
                FreightLane("Belt tug batteries", id: "belt-tug-batteries", from: callistoStation, to: ceresStation, cargo: propellantCells,
                            quantity: 20, reserve: 125, payment: 1_520, days: 207, earlyDays: 130, earlyBonus: 150,
                            priorityDays: 99, priorityBonus: 320),
                FreightLane("Arcadia grid reserve", id: "arcadia-grid-reserve", from: callistoStation, to: marsStation, cargo: propellantCells,
                            quantity: 20, reserve: 195, payment: 1_730, days: 192, earlyDays: 139, earlyBonus: 145,
                            priorityDays: 102, priorityBonus: 355),
            ] + network.orders + network.cabinAndLiftJobs + network.worksOrders,
            starliners: network.services, stories: network.stories
        )

        catalog.belt = network.lantern
        catalog.passengerNetwork = network.passengerNetwork
        catalog.supplyPrograms = network.supplyPrograms
        catalog.industries = network.industries
        catalog.workshops = [network.spindleRoom]
        catalog.settlements = network.settlementPlans
        catalog.expansions = [network.expansion]
        if registration {
            catalog.firstRegistration = ship
            catalog.starts = network.starts
            let projects = [network.refinery]
            for site in projects {
                precondition(catalog.projects[site.station] == nil, "Duplicate construction site")
                catalog.projects[site.station] = site
            }
            catalog.registry = network.registry(projects: projects)
            catalog.freightDemand = network.freightDemand
            catalog.earlierFreightDemand = network.earlierFreightDemand
        }
        // These definitions ship together. Catch conflicting content at assembly.
        do {
            guard let source = Bundle.module.url(forResource: "SalvageDividend", withExtension: "json") else {
                preconditionFailure("Missing SalvageDividend.json in GameContent")
            }
            catalog = try catalog.installingBundledPack(Data(contentsOf: source))
            guard let scenarios = Bundle.module.url(forResource: "CommissionDesk", withExtension: "json") else {
                preconditionFailure("Missing CommissionDesk.json in GameContent")
            }
            try catalog.loadCommissionDesk(Data(contentsOf: scenarios))
            guard let series = Bundle.module.url(forResource: "WireSeries", withExtension: "json") else {
                preconditionFailure("Missing WireSeries.json in GameContent")
            }
            try catalog.loadSeries(Data(contentsOf: series))
            // Append-only, deterministic order preserves warehouse migrations.
            let resources = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? []
            let markets = resources.map { $0 as URL }.filter { $0.lastPathComponent.hasPrefix("Economy-") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !markets.isEmpty else { preconditionFailure("Missing market modules") }
            catalog = try catalog.addingEconomies(markets.map { try Data(contentsOf: $0) })
            catalog.freightLanes += network.specialistLines
            try catalog.validateFreight()
            try catalog.validateStarts()
            // Personal correspondence belongs to licensed careers. A licensed
            // catalog requires the frozen edition, validated against the
            // finished catalog and never pinned. Unlicensed fixtures have none.
            if registration {
                guard let lives = Bundle.module.url(forResource: "CaptainLives", withExtension: "json") else {
                    preconditionFailure("Missing CaptainLives.json in GameContent")
                }
                catalog = try catalog.installingBundledLives(Data(contentsOf: lives))
            }
        } catch { preconditionFailure("Invalid shipping network: \(error)") }

        let markets = [
            MarketState(
                station: ceresStation,
                listings: [
                    ore: MarketListing(stock: 485),
                    mail: MarketListing(stock: 26),
                    water: MarketListing(stock: 180),
                    propellantCells: MarketListing(stock: 96),
                    food: MarketListing(stock: 38),
                    machinery: MarketListing(stock: 14),
                ],
                lastUpdatedAt: now
            ),
            MarketState(
                station: marsStation,
                listings: [
                    ore: MarketListing(stock: 125),
                    mail: MarketListing(stock: 47),
                    water: MarketListing(stock: 35),
                    propellantCells: MarketListing(stock: 160),
                    food: MarketListing(stock: 30),
                    machinery: MarketListing(stock: 120),
                ],
                lastUpdatedAt: now
            ),
            MarketState(
                station: earthStation,
                listings: [
                    ore: MarketListing(stock: 93),
                    mail: MarketListing(stock: 78),
                    water: MarketListing(stock: 60),
                    propellantCells: MarketListing(stock: 50),
                    food: MarketListing(stock: 190),
                    machinery: MarketListing(stock: 140),
                ],
                lastUpdatedAt: now
            ),
            MarketState(
                station: mercuryStation,
                listings: [
                    ore: MarketListing(stock: 38),
                    mail: MarketListing(stock: 19),
                    water: MarketListing(stock: 30),
                    propellantCells: MarketListing(stock: 150),
                    food: MarketListing(stock: 25),
                    machinery: MarketListing(stock: 150),
                ],
                lastUpdatedAt: now
            ),
            MarketState(
                station: venusStation,
                listings: [
                    ore: MarketListing(stock: 301),
                    mail: MarketListing(stock: 50),
                    water: MarketListing(stock: 150),
                    propellantCells: MarketListing(stock: 45),
                    food: MarketListing(stock: 180),
                    machinery: MarketListing(stock: 35),
                ],
                lastUpdatedAt: now
            ),
            MarketState(
                station: callistoStation,
                listings: [
                    ore: MarketListing(stock: 492),
                    mail: MarketListing(stock: 17),
                    water: MarketListing(stock: 190),
                    propellantCells: MarketListing(stock: 170),
                    food: MarketListing(stock: 25),
                    machinery: MarketListing(stock: 20),
                ],
                lastUpdatedAt: now
            ),
        ]

        var state = GameState(
            currentTime: now,
            player: PlayerState(
                credits: 1_600,
                ownedShips: [ship: cicada],
                activeShip: ship,
                currentStation: ceresStation
            ),
            markets: Dictionary(uniqueKeysWithValues: markets.map { ($0.station, $0) }),
            activeJourney: nil
        )

        do { try state.openMarkets(in: catalog) }
        catch { preconditionFailure("Invalid opening inventory: \(error)") }
        state.board = .posted(for: state, catalog: catalog)
        return GameScenario(catalog: catalog, initialState: state)
    }
}

private extension ShippingNetwork {
    var lantern: BeltRegion {
        BeltRegion(
            hub: ceres, buyer: mars, food: food, machinery: machinery, ore: ore,
            cooperative: "Lantern Cooperative", boss: "Nika Renn",
            background: "port.ceres.lantern.background", portrait: "character.ceres.shift-boss",
            marker: "body.lantern.surface",
            sites: [
                .init("Far Lantern", "A bright seam under a split ridge. The short approach leaves room for a Mars run.",
                      ore: 48, travelDays: 6, fee: 582, share: 4),
                .init("Bellweather", "A hollow iron shell. Listen for the cutter ringing through the crew quarters.",
                      ore: 60, travelDays: 9, fee: 608, share: 6),
                .init("The Narrows", "The tug can only take one sling through the gap. The best metal lies on the far side.",
                      ore: 54, travelDays: 12, fee: 626, share: 8)
            ]
        )
    }
}
