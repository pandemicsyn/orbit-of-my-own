import Foundation

/// Only the first registration of a model matters. The local used lot can
/// rotate a traded serial out of the game without losing the captain's title.
struct ModelBook: Codable, Equatable, Sendable {
    var collected: Set<ShipHullID> = []
    var target: ShipHullID?
    /// Distinctions entered in the register, by `CareerDistinctionKey`.
    /// Absent until the first one, so earlier saves encode unchanged.
    var honors: [String: GameTime]?
    /// Sorted keys met before the register kept dates. Never dated.
    var carried: [String]?
}

public extension ShipTier {
    /// General cargo, cabins, spot sales and Belt shifts all count. A captain
    /// may skip a purchase band without having to buy a particular model.
    var qualifyingTrips: Int {
        switch self {
        case .starter, .small: GameState.firstPurchaseTrips
        case .medium: 40
        case .large: 100
        case .epic: 200
        }
    }

    /// A working balance for the next load. The dealer never withholds it.
    var workingBalance: Int {
        switch self {
        case .starter: 1_150
        case .small: 3_500
        case .medium: 8_000
        case .large: 12_000
        case .epic: 20_000
        }
    }
}

public enum MerchantEndorsement: String, CaseIterable, Sendable, Equatable {
    case bulkOre = "Bulk ore"
    case tank = "Tank service"
    case passenger = "Passenger line"

    public var training: String {
        switch self {
        case .bulkOre: "Finish three ore contracts or paid Belt shifts. Mix both kinds of work."
        case .tank: "Deliver three propellant cell contracts. Small loads count."
        case .passenger: "Complete three paid public cabin flights. One party in a packet is enough."
        }
    }

    public func credits(_ shipment: CommodityID, in catalog: GameCatalog) -> Bool {
        switch self {
        case .bulkOre: shipment == catalog.belt?.ore
        case .tank: shipment.rawValue == "commodity.fuel"
        case .passenger: false
        }
    }
}

public extension ShipHullDefinition {
    /// The reference hull hands these capabilities to new series and charters.
    var endorsement: MerchantEndorsement? {
        if capabilities.contains(.oreBins) { return .bulkOre }
        if !capabilities.isDisjoint(with: [.bulkCells, .cryogenic]) { return .tank }
        if passengerSeats >= 5 { return .passenger }
        return nil
    }
}

public struct MerchantRating: Equatable, Sendable {
    public let tripsRequired: Int
    public let tripsRemaining: Int
    public let specialty: MerchantEndorsement?
    public let trainingRemaining: Int
    public var qualified: Bool { tripsRemaining == 0 && trainingRemaining == 0 }
    public var requirement: String? {
        var parts: [String] = []
        if tripsRemaining > 0 { parts.append("\(tripsRemaining) more paid \(tripsRemaining == 1 ? "trip" : "trips")") }
        if let specialty, trainingRemaining > 0 {
            parts.append("\(specialty.rawValue) · \(trainingRemaining) more qualifying \(trainingRemaining == 1 ? "run" : "runs")")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "  /  ")
    }
}

/// A savings target follows the posted price. It never includes imaginary
/// trade credit, changes a cash reserve, earmarks money or buys a ship.
public struct HullSavings: Equatable, Sendable {
    public let model: ShipHullDefinition
    public let askingPrice: Int
    public let usedAt: StationID?
    public let cash: Int
    public let rating: MerchantRating
    public var goal: Int { Int(clamping: Int128(askingPrice) + Int128(model.tier.workingBalance)) }
    public var needed: Int { max(0, goal - cash) }
    public var funded: Bool { needed == 0 }
    public var progress: Double { min(1, max(0, Double(cash) / Double(max(1, goal)))) }
}

public extension GameState {
    var savingsTarget: ShipHullID? { captain?.models?.wrappedValue.target }

    /// Reconstruct legacy ownership only from a known starter, ships in the
    /// hangar and actual trades. Dealer inventory and previews never qualify.
    func collectedModels(in catalog: GameCatalog) -> Set<ShipHullID> {
        var ids = captain?.models?.wrappedValue.collected ?? []
        ids.formUnion(player.ownedShips.values.map(\.hull))
        if let captain, captain.models == nil {
            if let start = catalog.starts[captain.license.origin] { ids.insert(start.hull) }
            for lot in shipExchange?.tradeIns.values ?? [:].values { ids.formUnion(lot.map(\.hull)) }
        }
        return ids
    }

    func qualifyingRuns(_ specialty: MerchantEndorsement, in catalog: GameCatalog) -> Int {
        guard let captain else { return 0 }
        if specialty == .passenger { return ledger.passengerFlights }
        // Eight receipts survive and every paid return counts. Once there
        // are three, rotation can never take the endorsement away.
        let belt = specialty == .bulkOre ? min(3, beltReceipts.count) : 0
        return Int(clamping: captain.work.values.reduce(Int128(belt)) { total, job in
            total + (specialty.credits(job.route.commodity, in: catalog) ? Int128(job.count) : 0)
        })
    }

    func rating(for model: ShipHullDefinition, in catalog: GameCatalog) -> MerchantRating {
        let held = collectedModels(in: catalog)
        let required = model.tier.qualifyingTrips
        let known = held.contains(model.id)
        let experienced = captain == nil || (known && ledger.cash.shipsBought > 0)
        let remaining = experienced ? 0 : max(shipyardTripsRemaining, max(0, required - ledger.paidTrips))
        let training = model.endorsement.map { specialty in
            if experienced || held.contains(where: { catalog.hulls[$0]?.endorsement == specialty }) { return 0 }
            return max(0, 3 - qualifyingRuns(specialty, in: catalog))
        } ?? 0
        return MerchantRating(tripsRequired: required, tripsRemaining: remaining,
                              specialty: model.endorsement, trainingRemaining: training)
    }

    func savings(in catalog: GameCatalog) -> HullSavings? {
        guard let id = savingsTarget, let model = catalog.hulls[id] else { return nil }
        let used: UsedShip?
        switch model.availability(at: currentTime) {
        case .independent, .retired:
            used = catalog.stations.keys.sorted(by: { $0.rawValue < $1.rawValue })
                .flatMap { usedShips(at: $0, catalog: catalog) }.filter { $0.ship.hull == id }.min { $0.price < $1.price }
        default: used = nil
        }
        return HullSavings(model: model, askingPrice: used?.price ?? purchasePrice(for: model),
                           usedAt: used?.station, cash: player.credits, rating: rating(for: model, in: catalog))
    }
}

extension GameState {
    mutating func recordPurchase(_ id: ShipHullID, catalog: GameCatalog) {
        guard captain != nil else { return }
        var models = captain?.models?.wrappedValue ?? ModelBook()
        models.collected = collectedModels(in: catalog)
        enteringHonors(&models, adding: id, catalog: catalog)
        if models.target == id { models.target = nil }
        captain?.models = .value(models)
        rememberShip(id, catalog: catalog)
    }

    mutating func saveFor(_ id: ShipHullID?, catalog: GameCatalog) throws -> CommandReceipt {
        guard captain != nil else { throw CommandRejection(.invalidState, "Sign your license first.") }
        if let id {
            guard let model = catalog.hulls[id], model.price > 0,
                  model.availability(at: currentTime) != .announced else {
                throw CommandRejection(.dealerUnavailable, "Choose a model already in service.")
            }
            guard !player.ownedShips.values.contains(where: { $0.hull == id }) else {
                throw CommandRejection(.invalidState, "That model is already in your hangar.")
            }
        }
        var models = captain?.models?.wrappedValue ?? ModelBook()
        models.collected = collectedModels(in: catalog)
        models.target = id
        captain?.models = .value(models)
        return .targetChanged(id)
    }
}

extension CaptainRecord {
    func validCollection(in state: GameState, catalog: GameCatalog) -> Bool {
        guard let book = models?.wrappedValue else { return true }
        guard state.validHonors(book, issued: issued, catalog: catalog) else { return false }
        guard !book.collected.isEmpty, book.collected.allSatisfy({ id in
            guard let hull = catalog.hulls[id] else { return false }
            return hull.availability(at: state.currentTime) != .announced
        }) else { return false }
        guard let goal = book.target else { return true }
        guard let hull = catalog.hulls[goal], hull.price > 0, hull.availability(at: state.currentTime) != .announced else { return false }
        return !state.player.ownedShips.values.contains { $0.hull == goal }
    }
}
