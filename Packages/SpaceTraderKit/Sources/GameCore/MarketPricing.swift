import Foundation

public enum OrderSide: String, Codable, Sendable {
    case buy, sell
}

public struct OrderQuote: Equatable, Sendable {
    public let side: OrderSide
    public let commodity: CommodityID
    public let quantity: Int
    public let total: Int
    public let warehouseRoom: Int
    public let stockAfter: Int
    public var averagePrice: Double { Double(total) / Double(quantity) }
    /// The most expensive unit of a buy or the least valuable unit of a sale.
    public var lastUnitPrice: Int { lots.last?.unitCost ?? 0 }
    let lots: [CargoLot]
}

extension CommandRejection: Error {
    init(_ reason: CommandRejectionReason, _ message: String) {
        self.init(reason: reason, message: message)
    }

    static let arithmetic = CommandRejection(.invalidState, "This transaction exceeds the ledger’s limits.")
}

func checkedCredits(_ amount: Int128) throws -> Int {
    guard let result = Int(exactly: amount), result >= 0 else { throw CommandRejection.arithmetic }
    return result
}

/// One order book for displayed prices, bids at arrival and committed trades.
/// Intermediates stay exact even when a midpoint falls on a rounding boundary.
public struct MarketPricing: Sendable {
    public let rule: MarketRule
    public let listing: MarketListing
    public let warehouseRoom: Int
    public var ask: Int? { listing.stock > 0 ? try? price(stock: listing.stock, side: .buy) : nil }
    public var bid: Int? { warehouseRoom > 0 ? try? price(stock: listing.stock, side: .sell) : nil }
    public var pressureMilliPerDay: Int { rule.productionMilliPerDay - rule.consumptionMilliPerDay }

    public init(rule: MarketRule, listing: MarketListing) throws {
        guard rule.storageCapacity > 0, rule.storageCapacity <= Int.max / 1_000,
              rule.targetStock > 0, rule.targetStock <= rule.storageCapacity,
              rule.basePrice > 0, rule.productionMilliPerDay >= 0, rule.consumptionMilliPerDay >= 0,
              rule.minimumPermille > 0, rule.maximumPermille >= rule.minimumPermille,
              rule.maximumPermille <= Int(Int32.max), (0...Int(Int32.max)).contains(rule.sensitivityPermille),
              (0...rule.storageCapacity * 1_000).contains(listing.stockMilli) else {
            throw CommandRejection(.invalidState, "This market has invalid inventory or pricing data.")
        }
        self.rule = rule
        self.listing = listing
        warehouseRoom = (rule.storageCapacity * 1_000 - listing.stockMilli) / 1_000
    }

    private func price(stock: Int, side: OrderSide) throws -> Int {
        let target = 2 * Int128(rule.targetStock)
        let midpoint = 2 * Int128(stock) + (side == .buy ? -1 : 1)
        let curve = target * 1_000 + Int128(rule.sensitivityPermille) * (target - midpoint)
        let factor = min(target * Int128(rule.maximumPermille), max(target * Int128(rule.minimumPermille), curve))
        let base = Int128(rule.basePrice) * (side == .buy ? 103 : 97)
        let (numerator, overflow) = base.multipliedReportingOverflow(by: factor)
        guard !overflow else { throw CommandRejection.arithmetic }
        let divisor = target * 100_000
        let remainder = numerator % divisor
        return try checkedCredits(numerator / divisor + (side == .buy && remainder != 0 ? 1 : 0))
    }

    public func order(_ side: OrderSide, commodity: CommodityID, quantity: Int) throws -> OrderQuote {
        guard quantity > 0 else { throw CommandRejection(.invalidQuantity, "Choose at least one item.") }
        if side == .buy && listing.stock < quantity {
            throw CommandRejection(.insufficientStock, "Only \(listing.stock) available at this port.")
        }
        if side == .sell && warehouseRoom < quantity {
            throw CommandRejection(.warehouseFull, "The warehouse has room for \(warehouseRoom) more.")
        }
        var stock = listing.stock
        var total = 0
        var lots: [CargoLot] = []
        for _ in 0..<quantity {
            let unit = try price(stock: stock, side: side)
            total = try checkedCredits(Int128(total) + Int128(unit))
            if lots.last?.unitCost == unit {
                lots[lots.count - 1].quantity += 1
            } else {
                lots.append(CargoLot(commodity: commodity, quantity: 1, unitCost: unit))
            }
            stock += side == .buy ? -1 : 1
        }
        return OrderQuote(
            side: side, commodity: commodity, quantity: quantity, total: total,
            warehouseRoom: warehouseRoom, stockAfter: stock, lots: lots
        )
    }

    /// Cross each absolute midnight exactly once. The recurrence is monotone
    /// and stops at its integer fixed point, including for very large waits.
    func advanced(
        days: Int64, reserved: Int = 0, carriers: Bool = true,
        sample: ((Int64, MarketListing) -> Void)? = nil
    ) throws -> MarketListing {
        guard days >= 0, (0...warehouseRoom).contains(reserved) else {
            throw CommandRejection(.invalidState, "Invalid market time or warehouse reservation.")
        }
        let limit = (rule.storageCapacity - reserved) * 1_000
        let target = rule.targetStock * 1_000
        let pressure = pressureMilliPerDay
        var next = listing
        var remaining = days
        while remaining > 0 {
            let stock = next.stockMilli
            let freight = carriers ? (target - stock) / 365 : 0
            let change = Int128(pressure) + Int128(freight)
            let updated = Int(clamping: Int128(stock) + change)
            next.stockMilli = min(limit, max(0, updated))
            if next.stockMilli == stock { break }
            sample?(days - remaining + 1, next)
            remaining -= 1
        }
        return next
    }
}

public extension GameState {
    func pricing(at station: StationID, for commodity: CommodityID, catalog: GameCatalog) throws -> MarketPricing {
        guard let market = markets[station], let definition = catalog.stations[station] else {
            throw CommandRejection(.wrongStation, "This market is unavailable.")
        }
        guard market.station == station, definition.id == station else {
            throw CommandRejection(.invalidState, "Invalid station identifier.")
        }
        guard let listing = market.listings[commodity], let rule = definition.marketRules[commodity] else {
            throw CommandRejection(.unknownCommodity, "This station does not trade this cargo.")
        }
        let effective = rule.adjusted(at: station, for: commodity, on: currentTime, events: world?.history ?? [])
        return try MarketPricing(rule: effective, listing: listing)
    }
}

extension MarketState {
    func advanced(
        to time: GameTime, catalog: GameCatalog, reservation: FreightOffer? = nil, events: [WorldEvent] = []
    ) throws -> MarketState {
        guard lastUpdatedAt.elapsedSeconds >= 0, time >= lastUpdatedAt,
              let definition = catalog.stations[station], definition.id == station,
              Set(listings.keys) == Set(definition.marketRules.keys) else {
            throw CommandRejection(.invalidState, "The station’s warehouse data is inconsistent.")
        }
        let day = CoreLoopCommandHandler.gameDaySeconds
        let days = time.elapsedSeconds / day - lastUpdatedAt.elapsedSeconds / day
        var copy = self
        for (id, listing) in listings {
            guard let rule = definition.marketRules[id] else { throw CommandRejection.arithmetic }
            let book = try MarketPricing(rule: rule, listing: listing)
            let reserved = reservation?.destination == station && reservation?.commodity == id
                ? reservation?.quantity ?? 0 : 0
            if days > 0 && !events.isEmpty {
                copy.listings[id] = try advanceListing(listing, item: id, rule: rule, reserved: reserved, to: time, events: events)
            } else {
                copy.listings[id] = try book.advanced(days: days, reserved: reserved)
            }
        }
        copy.lastUpdatedAt = time
        return copy
    }
}
