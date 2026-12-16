import Foundation

/// One additive revision of the shipping network. The same opening inventory
/// seeds a new captain and upgrades a signed career at its own checkpoint.
/// A missing warehouse in an already updated save is still an error.
public struct MarketExpansion: Codable, Equatable, Sendable {
    public let ports: [StationID]
    public let goods: [CommodityID]
    public let opening: [StationID: [CommodityID: Int]]

    package init(ports: [StationID], goods: [CommodityID], opening: [StationID: [CommodityID: Int]]) {
        self.ports = ports
        self.goods = goods
        self.opening = opening
    }
}

extension GameState {
    package mutating func openMarkets(in catalog: GameCatalog) throws {
        let revision = networkRevision ?? 0
        let invalid = CommandRejection(.invalidState, "This career’s shipping network is incomplete.")
        guard (0...catalog.expansions.count).contains(revision) else { throw invalid }
        guard revision < catalog.expansions.count else { return }
        for addition in catalog.expansions.dropFirst(revision) {
            let newPorts = Set(addition.ports), goods = Set(addition.goods)
            guard Set(addition.opening.keys) == Set(markets.keys).union(newPorts),
                  newPorts.isDisjoint(with: markets.keys) else { throw invalid }
            let previousGoods = Set(markets.values.first?.listings.keys.map { $0 } ?? [])
            guard goods.isDisjoint(with: previousGoods) else { throw invalid }
            for (port, base) in addition.opening {
                var stock = base
                // An installed industrial charter can predate this port.
                // Seed only those products already held by this career.
                if newPorts.contains(port) {
                    for pin in catalog.contentPacks {
                        guard let product = pin.newProduct, previousGoods.contains(product),
                              let charter = pin.industryCharter else { continue }
                        stock[product] = charter.openingStock(at: port)
                    }
                }
                var warehouse = markets[port] ?? MarketState(station: port, listings: [:], lastUpdatedAt: currentTime)
                let existing = newPorts.contains(port) ? Set<CommodityID>() : previousGoods
                guard Set(warehouse.listings.keys) == existing,
                      Set(stock.keys) == previousGoods.union(goods).subtracting(existing) else { throw invalid }
                for (item, units) in stock {
                    guard let rule = catalog.stations[port]?.marketRules[item],
                          units >= 0, units <= rule.storageCapacity else { throw invalid }
                    warehouse.listings[item] = MarketListing(stock: units)
                }
                markets[port] = warehouse
            }
        }
        networkRevision = catalog.expansions.count
    }
}

/// Unconditional workshops use the same stock and reservations as a line
/// commissioned by a captain. One material belongs to one line per port.
public struct Workshop: Codable, Equatable, Identifiable, Sendable {
    public let id, name: String
    public let station: StationID
    public let recipe: ProductionLine

    package init(_ id: String, _ name: String, at station: StationID, recipe: ProductionLine) {
        self.id = id
        self.name = name
        self.station = station
        self.recipe = recipe
    }
}

extension GameCatalog {
    func validateWorkshops() throws {
        var ids = Set(industries.map(\.id))
        var uses: [StationID: Set<CommodityID>] = [:]
        for site in industries { uses[site.station] = [site.input, site.output] }
        for (port, project) in projects { uses[port] = [project.production.input, project.production.output] }
        for site in workshops {
            let line = site.recipe, port = site.station
            guard ids.insert(site.id).inserted, !site.name.isEmpty,
                  let rules = stations[port]?.marketRules,
                  rules[line.input] != nil, rules[line.output] != nil,
                  uses[port, default: []].insert(line.input).inserted,
                  uses[port, default: []].insert(line.output).inserted,
                  line.isValid else {
                throw ContentError(site.id, "Check the ingredients, output and available production lines.")
            }
        }
    }
}

extension ProductionLine {
    var isValid: Bool {
        (1...16).contains(inputPerBatch) && (1...16).contains(outputPerInput) &&
            (1...10_000).contains(inputMilliPerDay) && inputMilliPerDay.isMultiple(of: inputPerBatch)
    }
}
