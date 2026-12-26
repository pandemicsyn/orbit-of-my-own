import Foundation
import GameCore

public struct AssetID: Codable, Hashable, RawRepresentable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// The original station painting is also the key for its layered set.
/// Keeping this in content lets remote showrooms use the destination's art.
public enum PortInterior: String, CaseIterable, Sendable {
    case ceres = "port.ceres.mining.background"
    case arcadia = "port.mars.arcadia.background"
    case gateway = "port.earth-luna.gateway.background"
    case aerostat = "port.venus.aerostat.background"
    case helios = "port.mercury.helios.background"
    case quiet = "port.vesta.quiet.background"
    case freeport = "port.callisto.freeport.background"
    case stillwater = "port.titan.stillwater.background"
    case farSound = "port.neptune.far-sound.background"

    private func layer(_ name: String) -> AssetID {
        AssetID(rawValue: String(rawValue.dropLast("background".count)) + name)
    }

    public var apron: AssetID { self == .ceres ? AssetManifest.ceresVault : layer("apron") }
    public var traffic: AssetID { self == .ceres ? AssetManifest.ceresTram : layer("traffic") }
    public var wings: AssetID { self == .ceres ? AssetManifest.ceresPortForeground : layer("wings") }
}

extension StationDefinition {
    public var interior: PortInterior? {
        visualIdentity.backgroundAssetName.flatMap(PortInterior.init(rawValue:))
    }
}

public enum AssetManifest {
    public static let lanternCutter = AssetID(rawValue: "port.ceres.lantern.background")
    public static let lanternBoss = AssetID(rawValue: "character.ceres.shift-boss")
    public static let lanternClaim = AssetID(rawValue: "body.lantern.surface")
    public static let ceresPortForeground = AssetID(rawValue: "port.ceres.mining.foreground")
    public static let ceresVault = AssetID(rawValue: "port.ceres.vault")
    public static let massifLanded = AssetID(rawValue: "ship.massif.landed")
    public static let ceresHoist = AssetID(rawValue: "port.ceres.hoist")
    public static let ceresCoupler = AssetID(rawValue: "port.ceres.coupler")
    public static let ceresRefinery = AssetID(rawValue: "port.ceres.refinery")
    public static let ceresTram = AssetID(rawValue: "port.ceres.tram")
    public static let ceresPickets = AssetID(rawValue: "port.ceres.pickets")
    public static let ceresOre = AssetID(rawValue: "port.ceres.ore")
    public static let ceresEquipment = AssetID(rawValue: "port.ceres.equipment")
    public static let dockLoads = AssetID(rawValue: "port.dock.loads")
    /// All chartered products ship in the same sealed exchange case.
    public static let charterCases = AssetID(rawValue: "port.dock.charter")
    public static let charterIcon = AssetID(rawValue: "commodity.charter.icon")
    public static let bearingCases = AssetID(rawValue: "port.dock.bearings")
    public static let dockShields = AssetID(rawValue: "port.dock.shields")
    public static let cargoCases: [CommodityID: AssetID] = [
        .bearings: bearingCases,
        .methane: AssetID(rawValue: "port.dock.methane"),
        .helium: AssetID(rawValue: "port.dock.helium"),
        .film: AssetID(rawValue: "port.dock.film"),
        .pumps: AssetID(rawValue: "port.dock.pumps")
    ]
    public static let dockEquipment = [
        dockLoads, charterCases, dockShields,
        ceresHoist, ceresCoupler, ceresPickets, ceresOre, ceresEquipment, ceresRefinery
    ] + cargoCases.values.sorted { $0.rawValue < $1.rawValue }
    public static let interiors = PortInterior.allCases.flatMap {
        [AssetID(rawValue: $0.rawValue), $0.apron, $0.traffic, $0.wings]
    }
    public static let freightRack = AssetID(rawValue: "fitting.freight-rack")
    public static let auxiliaryTank = AssetID(rawValue: "fitting.auxiliary-tank")
    // These ships also appear in registration or station scenery.
    public static let cicadaDocked = AssetID(rawValue: "ship.cicada.docked")
    public static let swiftDocked = AssetID(rawValue: "ship.swift.docked")
    public static let caravelDocked = AssetID(rawValue: "ship.caravel.docked")
    public static let starlinerDocked = AssetID(rawValue: "ship.starliner.docked")
    public static let ceresTradeAuthority = AssetID(rawValue: "character.ceres.trade-authority")
    public static let marsTradeAuthority = AssetID(rawValue: "character.mars.trade-authority")
    public static let earthLunaTradeAuthority = AssetID(rawValue: "character.earth-luna.trade-authority")
    public static let mercuryTradeAuthority = AssetID(rawValue: "character.mercury.trade-authority")
    public static let venusTradeAuthority = AssetID(rawValue: "character.venus.trade-authority")
    public static let callistoTradeAuthority = AssetID(rawValue: "character.callisto.trade-authority")
    public static let vestaTradeAuthority = AssetID(rawValue: "character.vesta.trade-authority")
    public static let vestaSurface = AssetID(rawValue: "body.vesta.surface")
    public static let earthSurface = AssetID(rawValue: "body.earth.surface")
    public static let marsSurface = AssetID(rawValue: "body.mars.surface")
    public static let ceresSurface = AssetID(rawValue: "body.ceres.surface")
    public static let mercurySurface = AssetID(rawValue: "body.mercury.surface")
    public static let venusSurface = AssetID(rawValue: "body.venus.surface")
    public static let titanTradeAuthority = AssetID(rawValue: "character.titan.trade-authority")
    public static let neptuneTradeAuthority = AssetID(rawValue: "character.neptune.trade-authority")
    public static let saturnSurface = AssetID(rawValue: "body.saturn.surface")
    public static let neptuneSurface = AssetID(rawValue: "body.neptune.surface")
    public static let jupiterSurface = AssetID(rawValue: "body.jupiter.surface")

    public static let commodityIcons: [CommodityID: AssetID] = [
        CommodityID(rawValue: "commodity.silicon"): AssetID(rawValue: "commodity.silicon.icon"),
        CommodityID(rawValue: "commodity.metals"): AssetID(rawValue: "commodity.metals.icon"),
        CommodityID(rawValue: "commodity.chips"): AssetID(rawValue: "commodity.chips.icon"),
        .bearings: AssetID(rawValue: "commodity.bearings.icon"),
        .methane: AssetID(rawValue: "commodity.methane.icon"),
        .helium: AssetID(rawValue: "commodity.helium.icon"),
        .film: AssetID(rawValue: "commodity.film.icon"),
        .pumps: AssetID(rawValue: "commodity.pumps.icon"),
        CommodityID(rawValue: "commodity.ore"): AssetID(rawValue: "commodity.ore.icon"),
        CommodityID(rawValue: "commodity.mail"): AssetID(rawValue: "commodity.mail.icon"),
        CommodityID(rawValue: "commodity.water"): AssetID(rawValue: "commodity.water.icon"),
        CommodityID(rawValue: "commodity.fuel"): AssetID(rawValue: "commodity.fuel.icon"),
        CommodityID(rawValue: "commodity.food"): AssetID(rawValue: "commodity.food.icon"),
        CommodityID(rawValue: "commodity.machinery"): AssetID(rawValue: "commodity.machinery.icon"),
    ]

    public static let callistoHome = AssetID(rawValue: "body.callisto.home")
    public static let independentWings = AssetID(rawValue: "registry.independent-wings")
    public static let keepsakes = CaptainOrigin.allCases.map { $0.keepsake }
    public static let passengerPortraits = PassengerProfile.all.map(\.art)
    public static let captainPortraits = CaptainPortrait.allCases.map { $0.art }
    /// The recurring cast for the three origins and four shipyards, in
    /// ArtSource/Contacts sheet order.
    public static let contactPortraits = [
        "dad", "kit", "rue", "ren",
        "tamsin", "del", "ada", "luz",
        "kite", "meridian", "caldera", "pelagic"
    ].map { AssetID(rawValue: "character.contact." + $0) }

    public static let shipSystems = ShipSystem.allCases.map { AssetID(rawValue: $0.asset) }
    public static let bulletins = WorldEventKind.allCases.map { AssetID(rawValue: $0.art) }

    /// A ship registered in ShippingNetwork brings all its view assets
    /// along. A standard side view can serve as its own map and dock art.
    public static func shipArt(in catalog: GameCatalog) -> [AssetID] {
        let names = catalog.hulls.values.flatMap { model in
            [model.asset, model.design.landed, model.design.mapIcon, model.design.plan?.sheet].compactMap { $0 }
        }
        return Set(names).sorted().map { AssetID(rawValue: $0) }
    }

    public static let all: [AssetID] = [
        AssetID(rawValue: "deck.small.frame"),
        AssetID(rawValue: "deck.medium.frame"),
        AssetID(rawValue: "deck.large.frame"),
        AssetID(rawValue: "deck.galactic.background"),
        AssetID(rawValue: "deck.worlds"),
        AssetID(rawValue: "deck.tower"),
        starlinerDocked,
        freightRack,
        auxiliaryTank,
        lanternCutter, lanternBoss, lanternClaim,
        ceresTradeAuthority,
        marsTradeAuthority,
        earthLunaTradeAuthority,
        mercuryTradeAuthority,
        venusTradeAuthority,
        callistoTradeAuthority,
        vestaTradeAuthority,
        titanTradeAuthority, neptuneTradeAuthority,
        saturnSurface, neptuneSurface,
        vestaSurface,
        earthSurface,
        marsSurface,
        ceresSurface,
        mercurySurface,
        venusSurface,
        jupiterSurface,
        callistoHome,
        independentWings,
    ] + shipArt(in: GameContent.coreLoop.catalog) + shipSystems + captainPortraits + contactPortraits + passengerPortraits + keepsakes
        + dockEquipment + interiors + bulletins + [charterIcon] + commodityIcons.values.sorted { $0.rawValue < $1.rawValue }
}
