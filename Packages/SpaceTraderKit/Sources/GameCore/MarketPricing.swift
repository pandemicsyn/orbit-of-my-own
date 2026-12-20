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
    public internal(set) var warehouseRoom: Int
    public var ask: Int? { listing.stock > 0 ? try? price(stock: listing.stock, side: .buy) : nil }
    public var bid: Int? { warehouseRoom > 0 ? try? price(stock: listing.stock, side: .sell) : nil }
    public var pressureMilliPerDay: Int { rule.productionMilliPerDay - rule.consumptionMilliPerDay }

    public init(rule: MarketRule, listing: MarketListing) throws {
        guard rule.storageCapacity > 0, rule.storageCapacity <= Int.max / 1_000,
              rule.targetStock > 0, rule.targetStock <= rule.storageCapacity,
              (30...3_650).contains(rule.freightDays ?? 365),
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

    /// On one board, marginal bids only fall and asks only rise. Stop at
    /// the first unit that adds no spread. Fuel and time need a new quote.
    func profitableUnits(of purchase: OrderQuote) throws -> Int {
        var count = 0
        for lot in purchase.lots {
            for _ in 0..<lot.quantity {
                guard count < warehouseRoom, try price(stock: listing.stock + count, side: .sell) > lot.unitCost else {
                    return count
                }
                count += 1
            }
        }
        return count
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

    /// A day of ordinary production, consumption and independent freight.
    /// Both single listings and paired industrial inventories use this step.
    struct DailyFlow {
        let limit: Int
        private let target: Int
        private let pressure: Int
        private let freightDays: Int?

        init(_ book: MarketPricing, reserved: Int, carriers: Bool) throws {
            guard (0...book.warehouseRoom).contains(reserved) else {
                throw CommandRejection(.invalidState, "Invalid warehouse reservation.")
            }
            limit = (book.rule.storageCapacity - reserved) * 1_000
            target = book.rule.targetStock * 1_000
            pressure = book.pressureMilliPerDay
            self.freightDays = carriers ? book.rule.freightDays ?? 365 : nil
        }

        func next(_ stock: Int) -> Int {
            let freight = freightDays.map { (target - stock) / $0 } ?? 0
            let updated = Int(clamping: Int128(stock) + Int128(pressure) + Int128(freight))
            return min(limit, max(0, updated))
        }
    }

    /// Each period has constant rates. Stop at its integer fixed point.
    func advanced(
        days: Int64, reserved: Int = 0, carriers: Bool = true,
        sample: ((Int64, MarketListing) -> Void)? = nil
    ) throws -> MarketListing {
        guard days >= 0 else { throw CommandRejection(.invalidState, "Invalid market time.") }
        let flow = try DailyFlow(self, reserved: reserved, carriers: carriers)
        var next = listing
        for day in 0..<days {
            let stock = next.stockMilli
            next.stockMilli = flow.next(stock)
            if next.stockMilli == stock { break }
            sample?(day + 1, next)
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
        // Space signed for another delivery is not for sale, even to the
        // captain who signed it. Bids and order limits use the free room.
        return try market.pricing(for: commodity, at: currentTime, catalog: catalog, events: liveEvents, reservation: warehouseHolds)
            .holding(throughFreightHolds.reserved(for: commodity, at: station, catalog: catalog))
    }
}

typealias StockSample = (GameTime, CommodityID, MarketListing) -> Void

extension MarketState {
    func advanced(
        to time: GameTime, catalog: GameCatalog, reservation: WarehouseHolds = nil, events: [WorldEvent] = [],
        sample: StockSample? = nil
    ) throws -> MarketState {
        // Signed space is released exactly at its expiry, on every path.
        var market = self
        while let expiry = reservation.nextExpiry(after: market.lastUpdatedAt, before: time) {
            market = try market.advancedHolding(to: expiry, catalog: catalog, reservation: reservation.active(through: expiry),
                                                events: events, sample: sample)
        }
        return try market.advancedHolding(to: time, catalog: catalog, reservation: reservation.active(through: time),
                                          events: events, sample: sample)
    }

    private func advancedHolding(
        to time: GameTime, catalog: GameCatalog, reservation: WarehouseHolds, events: [WorldEvent],
        sample: StockSample?
    ) throws -> MarketState {
        // A shift changes after the old day's receipts have cleared. A
        // projected quote and a long offline interval cross the same dates.
        var market = self
        while market.settlement != nil {
            if let first = try market.firstStrain(through: time, catalog: catalog, reservation: reservation, events: events) {
                market.settlement?.scheduleReview(at: first)
            }
            guard let date = market.settlement?.nextReview, date <= time else { break }
            guard date > market.lastUpdatedAt, let plan = catalog.settlements[station] else {
                throw CommandRejection(.invalidState, "This exchange has an invalid inspection date.")
            }
            market = try market.integrating(to: date, catalog: catalog, reservation: reservation, events: events, sample: sample)
            try market.review(plan, in: catalog)
            if date == time { return market }
        }
        return try market.integrating(to: time, catalog: catalog, reservation: reservation, events: events, sample: sample)
    }

    private func integrating(to time: GameTime, catalog: GameCatalog, reservation: WarehouseHolds,
                             events: [WorldEvent], sample: StockSample?) throws -> MarketState {
        guard lastUpdatedAt >= .zero, time >= lastUpdatedAt,
              let definition = catalog.stations[station], definition.id == station,
              Set(listings.keys) == Set(definition.marketRules.keys) else {
            throw CommandRejection(.invalidState, "The station’s warehouse data is inconsistent.")
        }
        let day = CoreLoopCommandHandler.gameDaySeconds
        let days = time.elapsedSeconds / day - lastUpdatedAt.elapsedSeconds / day
        var copy = self
        let handled = try copy.advanceIndustry(through: time, catalog: catalog, reservation: reservation,
                                               events: events, sample: sample)
        for (id, listing) in listings where !handled.contains(id) {
            guard let original = definition.marketRules[id] else { throw CommandRejection.arithmetic }
            let rule = baseRule(original, for: id, in: catalog)
            let reserved = reservedSpace(for: id, reservation: reservation, catalog: catalog)
            if days > 0 && (!events.isEmpty || sample != nil) {
                copy.listings[id] = try advanceListing(listing, item: id, rule: rule, reserved: reserved,
                                                       to: time, events: events, sample: sample)
            } else {
                let book = try MarketPricing(rule: rule, listing: listing)
                copy.listings[id] = try book.advanced(days: days, reserved: reserved)
            }
        }
        copy.lastUpdatedAt = time
        return copy
    }

    func reservedSpace(for item: CommodityID, reservation: WarehouseHolds, catalog: GameCatalog) -> Int {
        reservation.reserved(for: item, at: station, catalog: catalog)
    }
}
