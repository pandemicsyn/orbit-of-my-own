import Foundation

/// The captain's explicit choice for free cargo at one port: how many units
/// of each good to offer the warehouse. Anything not listed stays aboard at
/// its FIFO cost. Signed deliveries and cabin baggage are never part of it.
///
/// Stored sorted by commodity so a saved order encodes deterministically.
/// `SpareCargoDisposition.sellUnits` carries it into plans, launches and
/// orders; an arrival sale carries the same quantities.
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

public extension FlightManifest {
    /// The spot units this plan offers at the destination.
    var plannedSale: CargoDisposal {
        CargoDisposal(selling: forecastSales.filter { $0.kind == .spot }.reduce(into: [:]) {
            $0[$1.basis.commodity, default: 0] += $1.basis.quantity
        })
    }

    /// Free cargo the plan deliberately leaves aboard after any delivery and sale.
    var keptUnits: [CommodityID: Int] { keptUnits(excluding: [:]) }

    /// Signed through freight still owed at a later port (`onward`) is
    /// neither kept nor unsold, so it is left out.
    func keptUnits(excluding onward: [CommodityID: Int]) -> [CommodityID: Int] {
        var counts = cargo.reduce(into: [CommodityID: Int]()) { $0[$1.commodity, default: 0] += $1.quantity }
        for sale in forecastSales { counts[sale.basis.commodity, default: 0] -= sale.basis.quantity }
        for (item, units) in onward { counts[item, default: 0] -= units }
        return counts.filter { $0.value > 0 }
    }
}

extension MarketState {
    /// Resolve the captain's disposition against one projected or live
    /// warehouse. Contract units have already left `ship`, so only spare
    /// cargo is offered. Explicit units are never enlarged; a warehouse
    /// that cannot take them all yields fewer, which a launch rejects.
    func spotSales(
        from ship: ShipState, disposition: SpareCargoDisposition, catalog: GameCatalog, holds: WarehouseHolds = nil
    ) throws -> [CargoSale] {
        // Free units only: signed freight, even of the same good, is never sold.
        let free = ship.freeCargo
        switch disposition {
        case .keep:
            return []
        case .sell:
            return try spotSales(from: ship, upTo: free, catalog: catalog, holds: holds)
        case .sellUnits(let units):
            return try spotSales(from: ship, upTo: units.limited(to: free).units, catalog: catalog, holds: holds)
        }
    }
}
