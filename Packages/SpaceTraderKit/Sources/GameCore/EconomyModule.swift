import Foundation

/// A build-time catalog extension. A module describes resources and customer
/// demand, never a captain's holdings, future bids or executable behavior.
public struct EconomyModule: Codable, Equatable, Sendable, Identifiable {
    public struct Product: Codable, Equatable, Sendable, Identifiable {
        public let id: CommodityID
        public let name, detail: String
        public let space, target, capacity: Int
        public let markets: [Listing]
        public struct Listing: Codable, Equatable, Sendable {
            public let station: StationID
            public let price, opening, supply, demand: Int
            public let freightDays: Int?
        }
    }

    public struct Recipe: Codable, Equatable, Sendable, Identifiable {
        public struct Amount: Codable, Equatable, Sendable {
            public let item: CommodityID
            public let units: Int
        }
        public let id, name: String
        public let station: StationID
        public let inputs: [Amount]
        public let output: Amount
        public let batchesMilliPerDay: Int

        public func uses(_ item: CommodityID) -> Bool {
            output.item == item || inputs.contains { $0.item == item }
        }
    }

    struct Customer: Codable, Equatable, Sendable {
        let id: FreightLaneID
        let name: String
        let from, to: StationID
        let cargo: CommodityID
        let quantity, reserve, payment, days, earlyDays, bonus: Int
        let requires: [ShipCapability]?

        var lane: FreightLane {
            FreightLane(name, id: id, from: from, to: to, cargo: cargo, quantity: quantity, reserve: reserve,
                        payment: payment, days: days, earlyDays: earlyDays, earlyBonus: bonus,
                        priorityDays: earlyDays, priorityBonus: bonus, requires: Set(requires ?? []))
        }
    }

    public let schemaVersion: Int
    public let id: String
    public let products: [Product]
    public let recipes: [Recipe]
    let customers: [Customer]
    public var lanes: [FreightLane] { customers.map(\.lane) }
}

public extension GameCatalog {
    func product(_ item: CommodityID) -> EconomyModule.Product? {
        for module in economyModules {
            if let product = module.products.first(where: { $0.id == item }) { return product }
        }
        return nil
    }

    /// Validate and commit as one change, including migration inventory.
    /// Replaying a numbered module twice is an authoring error.
    func addingEconomy(_ data: Data) throws -> GameCatalog {
        guard !data.isEmpty, data.count <= 512 * 1_024 else {
            throw ContentError("economy", "Use a JSON document up to 512 KiB.")
        }
        let source = try JSONDecoder().decode(EconomyModule.self, from: data)
        let original = try JSONSerialization.jsonObject(with: data) as? NSDictionary
        let roundTrip = try JSONSerialization.jsonObject(with: JSONEncoder().encode(source)) as? NSDictionary
        guard source.schemaVersion == 1, original == roundTrip else {
            throw ContentError(source.id, "Use version 1 fields only. Omit optional fields instead of using null.")
        }
        var result = self
        try result.mount(source)
        try result.validateFreight()
        return result
    }
}

private extension GameCatalog {
    mutating func mount(_ module: EconomyModule) throws {
        func validID(_ id: String) -> Bool {
            (1...80).contains(id.utf8.count) && id.utf8.allSatisfy {
                (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
            }
        }
        func validText(_ text: String, _ maximum: Int = 64) -> Bool {
            (1...maximum).contains(text.count) && !text.trimmingCharacters(in: .whitespaces).isEmpty &&
                text.rangeOfCharacter(from: .controlCharacters) == nil
        }
        guard validID(module.id), !economyModules.contains(where: { $0.id == module.id }),
              !module.products.isEmpty || !module.recipes.isEmpty || !module.customers.isEmpty,
              module.products.count <= 32, module.recipes.count <= 64, module.customers.count <= 128 else {
            throw ContentError(module.id, "Check module identity and counts of goods, recipes and customers.")
        }
        var opening = Dictionary(uniqueKeysWithValues: stations.keys.map { ($0, [CommodityID: Int]()) })
        let ports = Set(stations.keys)
        for product in module.products {
            let name = product.id.rawValue
            guard name.hasPrefix("commodity."), name.count > 10, validID(name),
                  commodities[product.id] == nil, validText(product.name), validText(product.detail, 240),
                  (1...16).contains(product.space), (1...10_000).contains(product.capacity),
                  (1...product.capacity).contains(product.target), product.markets.count == ports.count,
                  Set(product.markets.map(\.station)) == ports else {
                throw ContentError(name, "Give each new product one listing per port, a distinct ID and a valid hold size and warehouse.")
            }
            commodities[product.id] = .init(id: product.id, displayName: product.name, cargoUnitsPerItem: product.space)
            for row in product.markets {
                guard (1...100_000).contains(row.price), (0...product.capacity).contains(row.opening),
                      (30...3_650).contains(row.freightDays ?? 365),
                      (0...20_000).contains(row.supply), (0...20_000).contains(row.demand) else {
                    throw ContentError(name + "." + row.station.rawValue, "Invalid price, opening stock or daily flow.")
                }
                var rule = MarketRule(basePrice: row.price, targetStock: product.target, storageCapacity: product.capacity,
                                      productionMilliPerDay: row.supply, consumptionMilliPerDay: row.demand)
                rule.freightDays = row.freightDays
                stations[row.station]?.marketRules[product.id] = rule
                opening[row.station]?[product.id] = row.opening
            }
        }
        var ids = Set(economyModules.flatMap { $0.recipes.map(\.id) })
        ids.formUnion(industries.map(\.id))
        ids.formUnion(workshops.map(\.id))
        for recipe in module.recipes {
            let ingredients = recipe.inputs.map(\.item)
            let amounts = recipe.inputs + [recipe.output]
            guard validID(recipe.id), ids.insert(recipe.id).inserted, validText(recipe.name),
                  let market = stations[recipe.station], (1...10_000).contains(recipe.batchesMilliPerDay),
                  recipe.inputs.count <= 8, !ingredients.contains(recipe.output.item),
                  Set(ingredients).count == ingredients.count,
                  amounts.allSatisfy({ amount in
                      guard let rule = market.marketRules[amount.item], (1...16).contains(amount.units) else { return false }
                      return recipe.batchesMilliPerDay * amount.units <= rule.storageCapacity * 1_000
                  }) else {
                throw ContentError(recipe.id, "Check the production site, batch size, unique inputs and available storage.")
            }
            economyRecipes[recipe.station, default: []].append(recipe)
        }
        for order in module.customers {
            guard validID(order.id.rawValue), !order.id.rawValue.hasPrefix("supply."),
                  validText(order.name), (1...2_000).contains(order.quantity),
                  let buyer = stations[order.to]?.marketRules[order.cargo], order.reserve >= order.quantity,
                  order.reserve <= buyer.storageCapacity, (1...5_000_000).contains(order.payment),
                  (0...order.payment).contains(order.bonus), (1...3_650).contains(order.days),
                  (1...order.days).contains(order.earlyDays),
                  hulls.values.contains(where: { model in
                      canHaul(order.lane, on: model.stockShip(id: ShipID(rawValue: "ship.trial"), serial: 1))
                  }) else {
                throw ContentError(order.id.rawValue, "Check the customer, the load, funding and delivery terms.")
            }
            freightLanes.append(order.lane)
        }
        if !module.products.isEmpty {
            expansions.append(MarketExpansion(ports: [], goods: module.products.map(\.id), opening: opening))
        }
        economyModules.append(module)
    }
}
