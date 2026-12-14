import Foundation

/// One signal per side of a listing. Replacing it changes the target.
public struct PriceWatch: Codable, Equatable, Sendable, Identifiable {
    public var station: StationID
    public var item: CommodityID
    public var side: OrderSide
    public var target: Int

    public init(station: StationID, item: CommodityID, side: OrderSide, target: Int) {
        self.station = station
        self.item = item
        self.side = side
        self.target = target
    }

    public var id: String { "\(station.rawValue)/\(item.rawValue)/\(side.rawValue)" }
    public var comparison: String { side == .buy ? "Ask ≤" : "Bid ≥" }

    func isValid(in catalog: GameCatalog) -> Bool {
        target > 0 && catalog.stations[station]?.marketRules[item] != nil
    }

    func hit(on book: MarketPricing) -> Int? {
        if side == .buy, let ask = book.ask, ask <= target { return ask }
        if side == .sell, let bid = book.bid, bid >= target { return bid }
        return nil
    }
}

extension GameState {
    mutating func setWatch(_ watch: PriceWatch, catalog: GameCatalog) throws {
        guard watch.isValid(in: catalog) else {
            throw CommandRejection(.invalidQuantity, "Choose a listed commodity and a positive price.")
        }
        orders.watches.removeAll { $0.id == watch.id }
        guard orders.watches.count < CaptainOrders.maximumWatches else {
            throw CommandRejection(.invalidState, "Remove a watch to make room for another.")
        }
        orders.watches.append(watch)
    }

    private mutating func signal(_ watch: PriceWatch, price: Int, at time: GameTime, catalog: GameCatalog) {
        let item = catalog.commodities[watch.item]?.displayName ?? watch.item.rawValue
        let port = catalog.stations[watch.station]?.displayName ?? watch.station.rawValue
        let side = watch.side == .buy ? "ask" : "bid"
        orders.watches.removeAll { $0 == watch }
        orders.record(.price, at: time, "\(port) · \(item) \(side) reached \(price) cr.", signal: watch)
    }

    /// Immediate quotes also change on a trade or a guaranteed delivery.
    mutating func checkWatches(catalog: GameCatalog) {
        for watch in orders.watches {
            if let book = try? pricing(at: watch.station, for: watch.item, catalog: catalog),
               let price = watch.hit(on: book) {
                signal(watch, price: price, at: currentTime, catalog: catalog)
            }
        }
    }

    /// Replay only watched listings through the existing flow integrator.
    /// A transient crossing in a long sleep counts even if the price recovers.
    /// Inventory, news and the authoritative market are still advanced once.
    mutating func sampleWatches(to time: GameTime, events: [WorldEvent], catalog: GameCatalog) throws {
        var hits: [(PriceWatch, Int, GameTime)] = []
        for watch in orders.watches {
            guard let market = markets[watch.station], let listing = market.listings[watch.item],
                  let rule = catalog.stations[watch.station]?.marketRules[watch.item] else { continue }
            let job = activeJourney?.manifest.contract
            let reserved = job?.destination == watch.station && job?.commodity == watch.item ? job?.quantity ?? 0 : 0
            let intercept = activeJourney?.arrivesAt
            var found = false
            _ = try market.advanceListing(
                listing, item: watch.item, rule: rule, reserved: reserved, to: time, events: events
            ) { date, stock in
                // Intercepts at midnight clear the signed load first.
                guard !found, date != intercept, let book = try? MarketPricing(rule: rule, listing: stock),
                      let price = watch.hit(on: book) else { return }
                found = true
                hits.append((watch, price, date))
            }
        }
        for (watch, price, date) in hits.sorted(by: { $0.2 < $1.2 }) {
            signal(watch, price: price, at: date, catalog: catalog)
        }
    }
}
