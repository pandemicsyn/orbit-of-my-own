import Foundation

/// The captain's explicit choice for free cargo at one port: how many units
/// of each good to offer the warehouse. Anything not listed stays aboard at
/// its FIFO cost. Signed deliveries and cabin baggage are never part of it.
///
/// Stored sorted by commodity so a saved order encodes deterministically.
public struct CargoDisposal: Codable, Hashable, Sendable {
    public struct Line: Codable, Hashable, Sendable {
        public let item: CommodityID
        public let quantity: Int
    }

    public private(set) var lines: [Line]

    public static let keepAll = CargoDisposal()

    /// Zero and negative requests mean "keep". Duplicate keys cannot occur.
    public init(selling units: [CommodityID: Int] = [:]) {
        lines = units.filter { $0.value > 0 }.sorted { $0.key.rawValue < $1.key.rawValue }
            .map { Line(item: $0.key, quantity: $0.value) }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let lines = try container.decode([Line].self, forKey: .lines)
        guard lines.allSatisfy({ $0.quantity > 0 }),
              zip(lines, lines.dropFirst()).allSatisfy({ $0.item.rawValue < $1.item.rawValue }) else {
            throw DecodingError.dataCorruptedError(forKey: .lines, in: container,
                                                   debugDescription: "A cargo sale needs positive, unique, sorted lines.")
        }
        self.lines = lines
    }

    public var units: [CommodityID: Int] {
        Dictionary(uniqueKeysWithValues: lines.map { ($0.item, $0.quantity) })
    }

    public var keepsEverything: Bool { lines.isEmpty }
    public var goods: Set<CommodityID> { Set(lines.map(\.item)) }
    /// Clamped: the total is a display figure, never a price input.
    public var quantity: Int { Int(clamping: lines.reduce(Int128(0)) { $0 + Int128($1.quantity) }) }

    public subscript(item: CommodityID) -> Int {
        lines.first { $0.item == item }?.quantity ?? 0
    }

    /// A copy with one good changed. Zero keeps the good aboard.
    public func setting(_ item: CommodityID, to quantity: Int) -> Self {
        var next = units
        next[item] = max(0, quantity)
        return Self(selling: next)
    }

    /// Never offer more than is actually aboard and free.
    public func limited(to cargo: [CommodityID: Int]) -> Self {
        Self(selling: units.reduce(into: [:]) { result, line in
            result[line.key] = min(line.value, max(0, cargo[line.key, default: 0]))
        })
    }

    /// Every unit of every free good.
    public static func everything(in cargo: [CommodityID: Int]) -> Self { Self(selling: cargo) }

    /// Every free unit of the named goods and nothing else.
    public static func all(of goods: Set<CommodityID>, in cargo: [CommodityID: Int]) -> Self {
        Self(selling: cargo.filter { goods.contains($0.key) })
    }

    func isValid(in catalog: GameCatalog, capacity: Int) -> Bool {
        lines.allSatisfy { catalog.commodities[$0.item] != nil && $0.quantity > 0 && $0.quantity <= max(0, capacity) }
    }
}

/// How a forecast treats free cargo at the destination. Every caller states
/// one. A scheduled leg always records the resolved, explicit quantities.
public enum CargoSalePolicy: Hashable, Sendable {
    /// A cabin flight keeps its hold. Otherwise offer each free good whose
    /// bid covers the FIFO cost of the units sold, and keep the rest.
    case standard
    case keep
    /// Offer every free unit of these goods, even at a loss.
    case goods(Set<CommodityID>)
    case profitable
    /// Offer every free unit aboard. Use only when that is the stated intent.
    case everything
    /// Offer exactly these units, clamped to what the hold actually has.
    case exactly(CargoDisposal)
}

public extension FlightManifest {
    /// The spot units this plan offers at the destination.
    var plannedSale: CargoDisposal {
        CargoDisposal(selling: forecastSales.filter { $0.kind == .spot }.reduce(into: [:]) {
            $0[$1.basis.commodity, default: 0] += $1.basis.quantity
        })
    }

    /// Free cargo the plan deliberately leaves aboard after any delivery and sale.
    var keptUnits: [CommodityID: Int] {
        var counts = cargo.reduce(into: [CommodityID: Int]()) { $0[$1.commodity, default: 0] += $1.quantity }
        for sale in forecastSales { counts[sale.basis.commodity, default: 0] -= sale.basis.quantity }
        return counts.filter { $0.value > 0 }
    }
}

extension MarketState {
    /// Resolve a policy against one projected or live warehouse. Contract
    /// units have already left `ship`, so only free cargo can be offered.
    func spotSales(
        from ship: ShipState, policy: CargoSalePolicy, cabin: Bool, catalog: GameCatalog
    ) throws -> [CargoSale] {
        let cargo = ship.cargo
        switch policy {
        case .keep:
            return []
        case .standard:
            if cabin { return [] }
            return try spotSales(from: ship, policy: .profitable, cabin: cabin, catalog: catalog)
        case .goods(let goods):
            return try spotSales(from: ship, upTo: CargoDisposal.all(of: goods, in: cargo).units, catalog: catalog)
        case .everything:
            return try spotSales(from: ship, upTo: cargo, catalog: catalog)
        case .exactly(let disposal):
            return try spotSales(from: ship, upTo: disposal.limited(to: cargo).units, catalog: catalog)
        case .profitable:
            // Each good is all or nothing, so one losing lot never hides
            // behind a profitable one of a different commodity.
            return try spotSales(from: ship, upTo: cargo, catalog: catalog).filter { $0.proceeds >= $0.basis.cost }
        }
    }
}
