import Foundation
import OrbitalMechanics

public enum ShipLivery: String, CaseIterable, Codable, Sendable {
    case factory, ember, lagoon, solar, indigo, orchid, glacier, graphite

    public var title: String {
        switch self {
        case .factory: "Factory"
        case .ember: "Ember red"
        case .lagoon: "Lagoon"
        case .solar: "Solar gold"
        case .indigo: "Orbital blue"
        case .orchid: "Orchid"
        case .glacier: "Glacier"
        case .graphite: "Graphite"
        }
    }
}

/// The operator's figures follow the serial through a sale and repurchase.
/// A dealer supplies previous operating figures separately. They never reach
/// the captain's account or the freight board.
public struct ShipTotals: Codable, Equatable, Sendable {
    public internal(set) var voyages = 0
    public internal(set) var hauled = 0
    public internal(set) var revenue = 0
    public internal(set) var net = 0

    mutating func add(proceeds: Int, profit: Int) throws {
        revenue = try checkedCredits(Int128(revenue) + Int128(proceeds))
        guard let value = Int(exactly: Int128(net) + Int128(profit)) else { throw CommandRejection.arithmetic }
        net = value
    }

    var valid: Bool { voyages >= 0 && hauled >= 0 && revenue >= 0 && net <= revenue }
}

public struct ShipRecord: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let at: GameTime
        public let station: StationID
        public let note: String
    }

    public internal(set) var edition: FactoryEdition?
    public internal(set) var livery: ShipLivery = .factory
    public internal(set) var captain = ShipTotals()
    public internal(set) var previous = ShipTotals()
    public internal(set) var formerOwners: [String] = []
    public internal(set) var survey: String?
    /// The hardpoints stay with the serial, even when the hardware goes
    /// into a locker or the stripped ship changes hands.
    enum Mount: String, Codable, Sendable { case utility, system }
    private var prepared: Set<Mount>?

    func isPrepared(_ mount: Mount) -> Bool { prepared?.contains(mount) == true }

    mutating func prepare(_ mount: Mount) {
        if prepared == nil { prepared = [] }
        prepared?.insert(mount)
    }

    /// Keep title changes separately so repeated overhauls and repaints
    /// cannot erase the last sale. Old careers retain their text log.
    public struct Transfer: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            case commissioned, purchased, traded, repurchased
        }
        public let kind: Kind
        public let at: GameTime
        public let station: StationID
        public let price: Int
        public let equipment: ShipPlanFit
    }

    private var savedTransfers: [Transfer]?
    public var transfers: [Transfer] { savedTransfers ?? [] }

    mutating func transfer(_ kind: Transfer.Kind, at date: GameTime, station: StationID,
                           price: Int, equipment: ShipPlanFit) {
        let entry = Transfer(kind: kind, at: date, station: station, price: price, equipment: equipment)
        savedTransfers = [entry] + transfers.prefix(7)
    }

    public internal(set) var serviceSpend = 0
    public internal(set) var entries: [Entry] = []

    public var lifetime: ShipTotals {
        ShipTotals(
            voyages: Int(clamping: Int128(previous.voyages) + Int128(captain.voyages)),
            hauled: Int(clamping: Int128(previous.hauled) + Int128(captain.hauled)),
            revenue: Int(clamping: Int128(previous.revenue) + Int128(captain.revenue)),
            net: Int(clamping: Int128(previous.net) + Int128(captain.net))
        )
    }

    mutating func log(_ note: String, at time: GameTime, station: StationID) {
        entries.insert(.init(at: time, station: station, note: note), at: 0)
        entries = Array(entries.prefix(12))
    }

    func valid(at now: GameTime, catalog: GameCatalog) -> Bool {
        captain.valid && previous.valid && serviceSpend >= 0 && entries.count <= 12 && transfers.count <= 8 &&
            transfers.allSatisfy { $0.price > 0 && $0.at >= .zero && $0.at <= now && catalog.stations[$0.station] != nil } &&
            zip(transfers, transfers.dropFirst()).allSatisfy { $0.at >= $1.at } &&
            entries.allSatisfy { $0.at >= .zero && $0.at <= now && catalog.stations[$0.station] != nil }
    }
}

/// Stable across launches, unlike Swift's process-randomized Hasher.
func shipFingerprint(_ value: String) -> UInt64 {
    value.utf8.reduce(14_695_981_039_346_656_037) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
}

/// Shared thresholds for appraisal, route planning, service and the log.
public enum ShipWear {
    public static let reserve = 90
    public static let floor = 36
    public static let longHaulDays = DeterministicTransferCalculator.ionLongHaulDays

    static func pointsBelowReserve(_ condition: Int) -> Int {
        max(0, reserve - max(0, condition))
    }
}

public extension ShipState {
    var registration: String { Self.registration(for: id) }
    internal static func registration(for id: ShipID) -> String { String(format: "ST-%08X", UInt32(truncatingIfNeeded: shipFingerprint(id.rawValue))) }
    var livery: ShipLivery { record.livery }

    static func registeredName(_ text: String) throws -> String {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        let letters = CharacterSet.alphanumerics
        let allowed = letters.union(.init(charactersIn: " .-'’"))
        guard (1...22).contains(name.count), name.utf8.count <= 96,
              name.rangeOfCharacter(from: letters) != nil,
              name.unicodeScalars.allSatisfy(allowed.contains) else {
            throw CommandRejection(.invalidName, "Use 1–22 letters or numbers. Spaces, dots, apostrophes and dashes are allowed.")
        }
        return name
    }

    /// The first ten points are a reserve. Wear affects operating cost and
    /// valuation, never the ability to board, park or accept rescue work.
    var fuelPenalty: Int {
        let wear = ShipWear.pointsBelowReserve(max(condition, ShipWear.floor))
        return (wear + 2) / 3
    }

    func wear(for burn: BurnProfile, duration: Int64) -> Int {
        let base = switch burn { case .economy: 1; case .standard: 2; case .express: 3 }
        let longHaul = duration > Int64(ShipWear.longHaulDays) * CoreLoopCommandHandler.gameDaySeconds ? 1 : 0
        let available = max(ShipWear.floor, condition) - ShipWear.floor
        return min(available, max(1, base + longHaul - configuration.protection))
    }

    internal mutating func logArrival(_ receipt: VoyageReceipt, volume: Int) throws {
        let flight = receipt.journey
        record.captain.voyages = try checkedCredits(Int128(record.captain.voyages) + 1)
        record.captain.hauled = try checkedCredits(Int128(record.captain.hauled) + Int128(volume))
        try record.captain.add(proceeds: receipt.proceeds, profit: receipt.realizedNet)
        condition -= wear(for: flight.burnProfile, duration: flight.arrivesAt.elapsedSeconds - flight.departedAt.elapsedSeconds)
    }
}

public extension ShipHullDefinition {
    /// Only serviceable parts wear out. Pricing repairs against the full
    /// hull would spend hundreds of voyages' income on an ore carrier.
    private var serviceBase: Int {
        let parts: Int = switch tier {
        case .starter: 3_000
        case .small: 4_500
        case .medium: 6_500
        case .large: 10_000
        case .epic: 15_000
        }
        return min(price, parts)
    }

    func tradeValue(at condition: Int) -> Int {
        let loss = ShipWear.pointsBelowReserve(condition) * 4
        return Int(clamping: (Int128(price) * 700 - Int128(serviceBase) * Int128(loss)) / 1_000)
    }

    func serviceCost(at condition: Int) -> Int {
        let missing = 100 - min(100, max(condition, 0))
        return missing == 0 ? 0 : Int(clamping: 25 + (Int128(serviceBase) * Int128(missing) + 199) / 200)
    }
}

public struct ShipServiceQuote: Equatable, Sendable {
    public let station: StationID
    public let ship: ShipState
    public let cost: Int
    public let provider: String
    public let balance: Int
    public var restored: ShipState {
        var copy = ship
        copy.condition = 100
        return copy
    }
}

extension GameState {
    /// Hangar work is available on a parked hull while its captain is at
    /// that port. It never transfers command or unloads the ship.
    func localShip(_ id: ShipID) throws -> (ship: ShipState, port: StationID) {
        guard !isTravelling else { throw CommandRejection(.shipInTransit, "Wait until you dock.") }
        guard let ship = player.ownedShips[id], ship.id == id else {
            throw CommandRejection(.unknownShip, "This ship is unavailable.")
        }
        guard let port = player.currentStation, position(of: id)?.station == port else {
            throw CommandRejection(.wrongStation, "Visit this ship’s berth to use the workshop.")
        }
        return (ship, port)
    }

    mutating func customize(_ id: ShipID, name: String, livery: ShipLivery) throws -> CommandReceipt {
        let (original, port) = try localShip(id)
        var ship = original
        ship.displayName = try ShipState.registeredName(name)
        if ship.displayName != original.displayName {
            ship.record.log("Renamed from \(original.displayName) to \(ship.displayName)", at: currentTime, station: port)
        }
        if ship.livery != livery {
            ship.record.livery = livery
            ship.record.log("Paint applied · \(livery.title)", at: currentTime, station: port)
        }
        player.ownedShips[id] = ship
        return .customized(ship: id)
    }

    public func serviceQuote(for id: ShipID, catalog: GameCatalog) throws -> ShipServiceQuote {
        let (ship, port) = try localShip(id)
        guard let model = catalog.hulls[ship.hull], model.price > 0, (0...100).contains(ship.condition),
              player.credits >= 0 else { throw CommandRejection(.invalidState, "Cannot inspect this hull.") }
        guard ship.condition < 100 else {
            throw CommandRejection(.serviceUnavailable, "Already in factory condition.")
        }
        let cost = model.serviceCost(at: ship.condition, on: currentTime)
        return ShipServiceQuote(station: port, ship: ship, cost: cost,
                                provider: model.serviceProvider(on: currentTime), balance: player.credits - cost)
    }

    mutating func service(_ quote: ShipServiceQuote, catalog: GameCatalog) throws -> CommandReceipt {
        guard try serviceQuote(for: quote.ship.id, catalog: catalog) == quote else {
            throw CommandRejection(.staleQuote, "The service terms have changed. Review the quote again.")
        }
        guard quote.balance >= 0 else {
            throw CommandRejection(.insufficientCredits, "Earn \(-quote.balance) more credits for service.")
        }
        var ship = quote.restored
        ship.record.serviceSpend = try checkedCredits(Int128(ship.record.serviceSpend) + Int128(quote.cost))
        ship.record.log("Overhaul · \(quote.ship.condition)% → 100% · \(quote.cost) cr · \(quote.provider)", at: currentTime, station: quote.station)
        player.credits = quote.balance
        ledger.cash.service = try checkedCredits(Int128(ledger.cash.service) + Int128(quote.cost))
        player.ownedShips[ship.id] = ship
        return .serviced(ship: ship.id, totalCredits: quote.cost)
    }
}
