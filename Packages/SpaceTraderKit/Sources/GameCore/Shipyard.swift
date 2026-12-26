import Foundation
import OrbitalMechanics

/// Factory names and approved charters share one stable, case-sensitive key.
/// The single-value representation keeps existing builder IDs on the wire.
public struct Shipbuilder: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let kite = Self(rawValue: "Kite Packet Works")
    public static let meridian = Self(rawValue: "Meridian Freight")
    public static let caldera = Self(rawValue: "Caldera Heavy Industries")
    public static let pelagic = Self(rawValue: "Pelagic Orbital")
    public static let factoryBuilders: [Self] = [.kite, .meridian, .caldera, .pelagic]
}

/// Certifications are independent of model, manufacturer, and free space.
/// The bay and volume checks still apply to each load.
public enum ShipCapability: String, CaseIterable, Codable, Sendable {
    case secureMail, refrigeration, bulkCells, passengerBerth, externalLift, oreBins, cryogenic
    case luxuryCabin, expressPost, deepPacket, lineFreight

    public var title: String {
        switch self {
        case .secureMail: "Sealed mail vault"
        case .refrigeration: "Refrigerated hold"
        case .bulkCells: "Bulk cell handling"
        case .passengerBerth: "Passenger berth"
        case .externalLift: "External lift frame"
        case .oreBins: "Returnable ore bins"
        case .cryogenic: "Cryogenic tanks"
        case .luxuryCabin: "Luxury cabin"
        case .expressPost: "Express post"
        case .deepPacket: "Deep-range packet"
        case .lineFreight: "Line freight"
        }
    }
}

public extension Set where Element == ShipCapability {
    var equipmentList: String {
        ShipCapability.allCases.filter(contains).map(\.title).joined(separator: " · ")
    }
}

/// The reference product specifies a single commodity or an entire class
/// of tank cargo. Only loose freight can overflow into the general hold.
/// Utility fittings change only the general space.
public struct CargoBay: Codable, Equatable, Sendable {
    public let commodity: CommodityID
    public let capacity: Int

    public init(_ commodity: CommodityID, capacity: Int) {
        self.commodity = commodity
        self.capacity = capacity
    }
}

/// Price band and size of the permanent work needed to equip this hull.
/// A ship’s occupation is independent of its band. Both the Mule and Swift
/// are small purchases, but they serve different customers.
public enum ShipTier: String, Codable, CaseIterable, Sendable {
    case starter = "Starter"
    case small = "Small"
    case medium = "Medium"
    case large = "Large"
    case epic = "Epic"

    public var utilityRigging: Int {
        switch self {
        case .starter: 0
        case .small: 800
        case .medium: 4_800
        case .large: 17_500
        case .epic: 52_000
        }
    }

    public var systemRigging: Int {
        switch self {
        case .starter: 0
        case .small: 1_600
        case .medium: 9_200
        case .large: 34_000
        case .epic: 115_000
        }
    }
}

public struct ShipHullDefinition: Codable, Equatable, Sendable, Identifiable {
    public let id: ShipHullID
    public let displayName: String
    public let builder: Shipbuilder
    public let role: String
    public let tier: ShipTier
    public let description: String
    public let hold: Int
    public let tank: Int
    public let price: Int
    /// Earlier factory lists, oldest first. Only signed shipyard filings
    /// can cite these. New quotes always use the current price.
    let earlierLists: [Int]?
    public let dealers: [StationID]
    public let bay: CargoBay?
    public let capabilities: Set<ShipCapability>
    public let passengerSeats: Int
    /// A short-range license covers feeder routes even with an aftermarket tank.
    public let localServiceOnly: Bool
    public let burns: [BurnProfile]
    public let dryMass: Int
    public let driveRating: Int
    public let coastBias: Double
    public let expressCost: Double
    public let asset: String
    public let design: ShipDesign
    public internal(set) var production: ShipProduction?
    public internal(set) var introduction: ShipIntroduction?
    public internal(set) var builderChanges: [BuilderTransition] = []
    /// A refit can keep hardware from a previous builder until it is removed.
    /// New installations, dealer stock and locker refits use `systems` only.
    let retainedSystems: Set<ShipSystem>
    private let allowedSystems: [ShipSystem]?
    public var systems: [ShipSystem] {
        // A chartered yard installs the systems it licensed at registration.
        guard Shipbuilder.factoryBuilders.contains(builder) else { return allowedSystems ?? [] }
        return ShipSystem.allCases.filter(permitsFactorySystem)
    }

    private func permitsFactorySystem(_ part: ShipSystem) -> Bool {
        part.spec.builder == builder && (allowedSystems?.contains(part) ?? !part.isSpecialist)
    }

    func permitsInstalledSystem(_ part: ShipSystem) -> Bool {
        if retainedSystems.contains(part) { return true }
        return Shipbuilder.factoryBuilders.contains(builder) ? permitsFactorySystem(part) : systems.contains(part)
    }

    public var tradeValue: Int { tradeValue(at: 100) }

    public init(
        id: ShipHullID, displayName: String, builder: Shipbuilder = .kite,
        tier: ShipTier = .starter, role: String = "Packet", description: String = "",
        hold: Int = 24, tank: Int = 80, price: Int = 0, dealers: [StationID] = [],
        bay: CargoBay? = nil, capabilities: Set<ShipCapability> = [],
        passengerSeats: Int = 0, localServiceOnly: Bool = false, burns: [BurnProfile] = BurnProfile.allCases,
        dryMass: Int = 0, driveRating: Int = 0, coastBias: Double = 0, expressCost: Double = 1,
        asset: String? = nil, design: ShipDesign = .init(), systems: [ShipSystem]? = nil,
        retainedSystems: Set<ShipSystem> = [], earlierLists: [Int]? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.builder = builder
        self.tier = tier
        self.role = role
        self.description = description
        self.hold = hold
        self.tank = tank
        self.price = price
        self.earlierLists = earlierLists
        self.dealers = dealers
        self.bay = bay
        self.passengerSeats = max(passengerSeats, capabilities.contains(.passengerBerth) ? 1 : 0)
        self.capabilities = passengerSeats > 0 ? capabilities.union([.passengerBerth]) : capabilities
        self.localServiceOnly = localServiceOnly
        self.burns = burns
        self.dryMass = dryMass
        self.driveRating = driveRating
        self.coastBias = coastBias
        self.expressCost = expressCost
        // Match the asset convention without requiring a second per-hull ID.
        let slug = id.rawValue.hasPrefix("hull.") ? String(id.rawValue.dropFirst("hull.".count)) : id.rawValue
        self.asset = asset ?? "ship.\(slug).docked"
        self.design = design
        self.allowedSystems = systems
        self.retainedSystems = retainedSystems
    }

    public func stockShip(id: ShipID, serial: Int, livery: ShipLivery = .factory) -> ShipState {
        var ship = ShipState(
            id: id, model: self, displayName: "\(displayName) \(serial)",
            cargo: [:], fuel: tank, condition: 100
        )
        let finish = livery == .factory ? factoryPaint : livery
        if finish != .factory { ship.record.livery = finish }
        return ship
    }
}

public extension GameCatalog {
    /// The dealer, tour and surveys share a stable order for equal-priced ships.
    var hullsByPrice: [ShipHullDefinition] {
        hulls.values.sorted { ($0.price, $0.id.rawValue) < ($1.price, $1.id.rawValue) }
    }
}

/// The serial, location, exchange hull, fitting and balance bind a confirmation
/// to one transaction. The same quote cannot purchase two identical ships.
public struct ShipPurchase: Equatable, Sendable {
    public let station: StationID
    public let ship: ShipState
    public let previousShip: ShipID?
    public let tradeIn: ShipID?
    public let stored: UtilityFitting?
    public let storedSystem: ShipSystem?
    public let listing: UsedShip?
    let tradeShip: ShipState?
    let serial: Int
    public let price: Int
    public let allowance: Int
    /// Included in the allowance. Zero means removable parts go to storage.
    public let equipmentCredit: Int
    public let rating: MerchantRating
    public var paidTripsRemaining: Int { rating.tripsRemaining }
    public let balance: Int
    public var payment: Int { price - allowance }
    public var affordable: Bool { balance >= 0 }
    public var canPurchase: Bool { affordable && rating.qualified }
}

public extension GameState {
    static var firstPurchaseTrips: Int { 25 }

    /// Captains who already own a purchased hull keep their shipyard access.
    /// Unlicensed economic fixtures have no captain’s service record.
    var shipyardTripsRemaining: Int {
        guard captain != nil, ledger.cash.shipsBought == 0 else { return 0 }
        return max(0, Self.firstPurchaseTrips - ledger.paidTrips)
    }

    var dockedReceipt: VoyageReceipt? {
        guard let ship = player.boardedShip, let station = player.currentStation,
              let latest = ledger.lastVoyage(of: ship.id), latest.journey.destination == station else { return nil }
        return latest
    }

    func purchaseQuote(
        for hull: ShipHullID, trading ship: ShipID? = nil, includingEquipment: Bool = false, catalog: GameCatalog
    ) throws -> ShipPurchase {
        guard !isTravelling, let port = player.currentStation, catalog.stations[port] != nil,
              let model = catalog.hulls[hull], model.id == hull, model.factoryPorts(on: currentTime).contains(port),
              model.price > 0, model.tank > 0, model.hold > 0 else {
            throw CommandRejection(.dealerUnavailable, "Visit a dealer that stocks this model.")
        }
        let id = ShipID(rawValue: "ship.player.\(player.nextSerial)")
        return try exchangeTerms(
            for: model.stockShip(id: id, serial: player.nextSerial), at: port, listing: nil,
            price: purchasePrice(for: model), trading: ship, includingEquipment: includingEquipment, catalog: catalog
        )
    }

    func purchaseQuote(
        listing id: ShipID, trading ship: ShipID? = nil, includingEquipment: Bool = false, catalog: GameCatalog
    ) throws -> ShipPurchase {
        guard !isTravelling, let port = player.currentStation,
              let listing = usedShips(at: port, catalog: catalog).first(where: { $0.id == id }) else {
            throw CommandRejection(.staleQuote, "This hull is no longer listed at your station.")
        }
        return try exchangeTerms(
            for: listing.ship, at: port, listing: listing, price: listing.price, trading: ship, includingEquipment: includingEquipment, catalog: catalog
        )
    }

    private func exchangeTerms(
        for purchase: ShipState, at port: StationID, listing: UsedShip?, price: Int,
        trading ship: ShipID?, includingEquipment: Bool, catalog: GameCatalog
    ) throws -> ShipPurchase {
        guard player.credits >= 0, player.nextSerial > 0, player.nextSerial < Int.max,
              price > 0, player.ownedShips[purchase.id] == nil else { throw CommandRejection.arithmetic }
        var credit = 0
        var equipmentCredit = 0
        var outgoing: ShipState?
        if let ship {
            let old = try dockedShip(ship, at: port)
            guard old.lots.isEmpty else {
                throw CommandRejection(.tradeInUnavailable, "Empty the \(old.displayName) hold before trading in.")
            }
            guard let oldHull = catalog.hulls[old.hull], oldHull.price > 0 else {
                throw CommandRejection(.tradeInUnavailable, "The dealer cannot value this ship.")
            }
            equipmentCredit = includingEquipment ? old.fittedCredit : 0
            credit = try checkedCredits(Int128(oldHull.tradeValue(at: old.condition, on: currentTime)) + Int128(equipmentCredit))
            outgoing = old
        }
        guard let balance = Int(exactly: Int128(player.credits) - Int128(price) + Int128(credit)) else {
            throw CommandRejection.arithmetic
        }
        guard let model = catalog.hulls[purchase.hull] else { throw CommandRejection(.dealerUnavailable, "Unknown model.") }
        return ShipPurchase(
            station: port, ship: purchase, previousShip: player.activeShip, tradeIn: ship,
            stored: equipmentCredit > 0 ? nil : outgoing?.fitting,
            storedSystem: equipmentCredit > 0 ? nil : outgoing?.system, listing: listing,
            tradeShip: outgoing, serial: player.nextSerial,
            price: price, allowance: credit, equipmentCredit: equipmentCredit,
            rating: rating(for: model, in: catalog), balance: balance
        )
    }
}

extension GameState {
    /// Every hull is either under command or in exactly one known berth.
    /// A reserved passenger itinerary owns the captain's location until arrival.
    package func checkLocations(catalog: GameCatalog) throws {
        guard !player.ownedShips.isEmpty, player.ownedShips.allSatisfy({ id, ship in
            guard id == ship.id, ship.validEquipment(in: catalog),
                  catalog.hulls[ship.hull]?.availability(at: currentTime) != .announced,
                  ship.record.valid(at: currentTime, catalog: catalog) else { return false }
            if id == player.activeShip { return ship.berth == nil }
            guard let berth = ship.berth else { return false }
            return catalog.stations[berth]?.id == berth
        }), player.activeShip == nil || player.boardedShip != nil else {
            throw CommandRejection(.invalidState, "Check the ship register and occupied berths.")
        }
        guard shipExchange?.valid(in: self, catalog: catalog) != false,
              ledger.cash.service >= 0, player.systemLockers.allSatisfy({ port, systems in
            catalog.stations[port] != nil && systems.values.allSatisfy { $0 > 0 }
        }) else { throw CommandRejection(.invalidState, "Check the workshop register.") }
        try checkBelt(catalog: catalog)
        if beltFlight != nil { return }
        if let flight = activeJourney {
            guard flight.ship == player.activeShip, player.currentStation == nil, passage == nil else {
                throw CommandRejection(.invalidState, "This ship already has a voyage in progress.")
            }
        } else if let passage {
            try checkPassage(passage, catalog: catalog)
            guard player.activeShip == nil, player.currentStation == nil else {
                throw CommandRejection(.invalidState, "The captain has already checked in for passage.")
            }
        } else if let port = player.currentStation {
            guard catalog.stations[port]?.id == port else { throw CommandRejection(.wrongStation, "Unknown station.") }
        } else {
            throw CommandRejection(.wrongStation, "The captain needs to be at a station.")
        }
    }

    @discardableResult
    mutating func park(_ id: ShipID) throws -> CommandReceipt {
        let ship = try dockedShip(id, at: player.currentStation)
        player.ownedShips[ship.id]?.berth = player.currentStation
        player.activeShip = nil
        return .parked(ship: id)
    }

    @discardableResult
    mutating func board(_ id: ShipID) throws -> CommandReceipt {
        guard !isTravelling, let port = player.currentStation else {
            throw CommandRejection(.shipInTransit, "Wait until you arrive at the station.")
        }
        guard let ship = player.ownedShips[id], ship.id == id, id != player.activeShip else {
            throw CommandRejection(.unknownShip, "Choose a parked ship.")
        }
        guard ship.berth == port else { throw CommandRejection(.wrongStation, "Travel to this ship’s berth first.") }
        if let previous = player.activeShip { try park(previous) }
        player.ownedShips[id]?.berth = nil
        player.activeShip = id
        return .boarded(ship: id)
    }

    mutating func purchase(_ quote: ShipPurchase, catalog: GameCatalog) throws -> CommandReceipt {
        let current: ShipPurchase
        if let listing = quote.listing {
            current = try purchaseQuote(listing: listing.id, trading: quote.tradeIn,
                                        includingEquipment: quote.equipmentCredit > 0, catalog: catalog)
        } else {
            current = try purchaseQuote(for: quote.ship.hull, trading: quote.tradeIn,
                                        includingEquipment: quote.equipmentCredit > 0, catalog: catalog)
        }
        guard current == quote else {
            throw CommandRejection(.staleQuote, "The exchange terms have changed. Review this purchase again.")
        }
        if let requirement = current.rating.requirement {
            throw CommandRejection(.dealerUnavailable, "License required · \(requirement).")
        }
        guard current.affordable else {
            throw CommandRejection(.insufficientCredits, "Earn \(-current.balance) more credits for this purchase.")
        }
        recordPurchase(current.ship.hull, catalog: catalog)
        if current.listing != nil || current.tradeShip != nil {
            if shipExchange == nil { shipExchange = ShipExchange() }
            if let listing = current.listing { shipExchange?.claim(listing, at: currentTime) }
        }
        if let old = current.tradeShip {
            if let fitting = current.stored { try player.store(fitting, at: current.station) }
            if let part = current.storedSystem { try player.storeSystem(part, at: current.station) }
            shipExchange?.accept(old, at: current.station, time: currentTime,
                                 owner: captain?.license.name ?? "Independent captain",
                                 allowance: current.allowance, fitted: current.equipmentCredit > 0)
            player.ownedShips[old.id] = nil
            voyagePlans.removeAll { $0.ship == old.id }
            player.activeShip = nil
        } else if let active = player.activeShip {
            try park(active)
        }
        player.credits = current.balance
        ledger.cash.shipsBought = try checkedCredits(Int128(ledger.cash.shipsBought) + Int128(current.price))
        ledger.cash.tradeIns = try checkedCredits(Int128(ledger.cash.tradeIns) + Int128(current.allowance))
        var acquired = current.ship
        let action = current.listing?.isTradeIn == true ? "Bought back" : (current.listing == nil ? "Commissioned" : "Bought used")
        let kind: ShipRecord.Transfer.Kind = current.listing?.isTradeIn == true
            ? .repurchased : (current.listing == nil ? .commissioned : .purchased)
        acquired.record.transfer(kind, at: currentTime, station: current.station,
                                 price: current.price, equipment: ShipPlanFit(current.ship))
        acquired.record.log("\(action) · \(current.price) cr", at: currentTime, station: current.station)
        player.ownedShips[acquired.id] = acquired
        player.activeShip = current.ship.id
        player.nextSerial += 1
        return .purchased(ship: current.ship.id, totalCredits: current.payment)
    }
}

extension ShipHullDefinition {
    /// One unit of occupied volume is one payload unit. The drive rating
    /// is the loaded mass at which this engine pays the reference burn.
    func performance(payload: Int, burn: BurnProfile) -> (fuelScale: Double, coastBias: Double) {
        guard driveRating > 0, dryMass > 0 else { return (1, 0) }
        let factor = (Double(dryMass) + Double(payload)) / Double(driveRating)
        let fill = min(1, Double(payload) / Double(max(hold, 1)))
        // Heavy ships slow down as they load. The packet drive holds its
        // timetable under load by using more propellant instead.
        let bias = coastBias > 0 ? coastBias * (0.65 + 0.35 * fill) : coastBias
        return (factor * (burn == .express ? expressCost : 1), bias)
    }
}
