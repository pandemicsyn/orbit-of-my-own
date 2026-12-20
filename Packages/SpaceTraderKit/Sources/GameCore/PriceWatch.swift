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

    /// The same midnight samples that update the warehouse drive watches.
    /// Hold crossings until every market succeeds, then emit them in time
    /// order. Equal timestamps follow the captain's original watch order.
    mutating func advanceWarehouses(to time: GameTime, events: [WorldEvent], catalog: GameCatalog) throws {
        let watches = orders.watches
        let intercept = activeJourney?.arrivesAt
        let holds = warehouseHolds, throughNow = throughFreightHolds
        var hits = [Int: (date: GameTime, price: Int)]()
        for (port, market) in markets {
            let local = watches.indices.filter { watches[$0].station == port }
            var sample: StockSample?
            if !local.isEmpty {
                // A lagging market samples from its own last update.
                let through = market.lastUpdatedAt == currentTime ? throughNow : throughFreightHolds(from: market.lastUpdatedAt)
                sample = { date, item, listing in
                    guard date != intercept else { return }
                    for i in local where watches[i].item == item && hits[i] == nil {
                        // Room signed to through freight is not a bid, exactly as in a live quote.
                        let held = through.offers.isEmpty ? 0 : through.active(through: date).reserved(for: item, at: port, catalog: catalog)
                        guard let rule = catalog.stations[port]?.marketRules[item],
                              let book = try? MarketPricing(rule: rule, listing: listing).holding(held),
                              let price = watches[i].hit(on: book) else { continue }
                        hits[i] = (date, price)
                    }
                }
            }
            markets[port] = try market.advanced(to: time, catalog: catalog, reservation: market.lastUpdatedAt == currentTime ? holds : warehouseHolds(from: market.lastUpdatedAt),
                                                events: events, sample: sample)
        }
        for (index, hit) in hits.sorted(by: { ($0.value.date, $0.key) < ($1.value.date, $1.key) }) {
            signal(watches[index], price: hit.price, at: hit.date, catalog: catalog)
        }
    }
}
