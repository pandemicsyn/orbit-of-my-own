import Foundation

/// A portable contract for a new product and two independent bids. Public
/// prices, shipping deadlines and port policy stay within the game's rules.
/// The charter cannot create residents, a funded order or an operating line.
public struct IndustrialCharter: Codable, Equatable, Sendable {
    public struct Bid: Codable, Equatable, Sendable {
        public let station, name, trade: String
        public let installer: String?
        public let annualUnits, residents, unitsIn, unitsOut, batchesMilliPerDay: Int
        public var port: StationID { StationID(rawValue: station) }
    }

    public let product, input, supplier, buyer: String
    public let cargoUnits, basePrice: Int
    public let bids: [Bid]
    public var feedstock: CommodityID { CommodityID(rawValue: input) }
    public var source: StationID { StationID(rawValue: supplier) }
    public var customer: StationID { StationID(rawValue: buyer) }

    func openingStock(at port: StationID) -> Int {
        if port == customer { return 18 }
        return bids.contains { $0.port == port } ? 36 : 27
    }

    func rule(at port: StationID) -> MarketRule {
        let factory = bids.contains { $0.port == port }
        let price = port == customer ? basePrice * 6 / 5 : basePrice
        let use = port == customer ? 85 : factory ? 25 : 45
        return MarketRule(basePrice: price, targetStock: 60, storageCapacity: 130,
                          productionMilliPerDay: 0, consumptionMilliPerDay: use)
    }
}

public extension ContentPin {
    var industryCharter: IndustrialCharter? { document.industryCharter }
    var newProduct: CommodityID? {
        industryCharter == nil ? nil : CommodityID(rawValue: "commodity." + id)
    }
}

extension GameCatalog {
    /// Replaying the pinned library on an already expanded catalog must
    /// reproduce the same recipes and market rules, in any namespace order.
    mutating func removeCharters() {
        for pin in contentPacks {
            guard let product = pin.newProduct else { continue }
            commodities[product] = nil
            for port in stations.keys { stations[port]?.marketRules[product] = nil }
            settlements = settlements.filter { $0.value.recipe.output != product }
        }
    }

    mutating func registerCharter(_ pin: ContentPin) throws {
        guard let contract = pin.industryCharter, let product = pin.newProduct else { return }
        let path = "industryCharter"
        try OrbitDocument.identifier(product.rawValue, field: "namespace")
        try OrbitDocument.label(contract.product, field: path + ".product", limit: 22)
        guard pin.enabled, pin.document.stories.isEmpty, pin.campaigns.isEmpty, !pin.hasFiling,
              (pin.document.assets ?? []).isEmpty, contract.bids.count == 2,
              contentPacks.filter({ $0.id == pin.id }).count == 1 else {
            throw ContentError(path, "File two bids in one permanent, standalone charter. Established markets cannot be withdrawn or replaced.")
        }
        guard (1...3).contains(contract.cargoUnits), (55...180).contains(contract.basePrice),
              commodities[product] == nil, !commodities.values.contains(where: {
                  $0.displayName.caseInsensitiveCompare(contract.product) == .orderedSame
              }) else { throw ContentError(path + ".product", "Use a new name, 1–3 hold units and a base price of 55–180 cr.") }
        let item = contract.feedstock
        let provisions = CommodityID(rawValue: "commodity.food")
        guard let mill = workshops.first(where: { $0.id == "quiet.gauges" }),
              let supply = stations[contract.source]?.marketRules[item],
              supply.productionMilliPerDay > supply.consumptionMilliPerDay,
              item != provisions, item != mill.recipe.output,
              let size = commodities[item]?.cargoUnitsPerItem, (1...4).contains(size),
              stations[contract.customer] != nil, Set(contract.bids.map(\.port)).count == 2,
              contract.bids[0].name.caseInsensitiveCompare(contract.bids[1].name) != .orderedSame else {
            throw ContentError(path, "Choose a surplus feedstock, a customer, and two distinct workshops. Reserve food and bearings for the workforce.")
        }
        commodities[product] = .init(id: product, displayName: contract.product, cargoUnitsPerItem: contract.cargoUnits)
        for port in stations.keys { stations[port]?.marketRules[product] = contract.rule(at: port) }
        for (index, bid) in contract.bids.enumerated() {
            let field = "\(path).bids[\(index)]"
            try OrbitDocument.label(bid.name, field: field + ".name", limit: 26)
            try OrbitDocument.label(bid.trade, field: field + ".trade", limit: 46)
            let port = bid.port
            let installer = bid.installer.map(StationID.init(rawValue:)) ?? mill.station
            guard let parts = stations[installer]?.marketRules[mill.recipe.output], installer == mill.station ||
                    parts.productionMilliPerDay > parts.consumptionMilliPerDay else {
                throw ContentError(field + ".installer", "Choose the bearing mill or an exchange with surplus bearings.")
            }
            guard port != contract.customer, port != installer, port != contract.source,
                  settlements[port] == nil,
                  !settlements.values.contains(where: { $0.name.caseInsensitiveCompare(bid.name) == .orderedSame }),
                  let stock = stations[port]?.marketRules[item], stock.consumptionMilliPerDay > stock.productionMilliPerDay,
                  let pantry = stations[port]?.marketRules[provisions], let spares = stations[port]?.marketRules[mill.recipe.output],
                  passengerNetwork?.routes.contains(where: { $0.destination == port }) == true else {
                throw ContentError(field + ".station", "Use a free site with regular inbound passengers and unmet input demand, separate from the customer, supplier and mill.")
            }
            guard (1...4).contains(bid.unitsIn), (1...3).contains(bid.unitsOut),
                  (15...90).contains(bid.batchesMilliPerDay), (12...96).contains(bid.residents),
                  (2...min(12, 16 / size)).contains(bid.annualUnits),
                  (30...125).contains(bid.batchesMilliPerDay * bid.unitsOut) else {
                throw ContentError(field, "Check the crew, annual cargo, batch size and production. Make 30–125 milliunits of output per day.")
            }
            let consumption = bid.batchesMilliPerDay * bid.unitsIn
            try Self.checkSupplies(stock, provisions: pantry, spares: spares, consumption: consumption,
                                   residents: bid.residents, field: field)
            let prefix = "works.\(pin.id).\(index + 1)"
            func order(_ title: String, _ suffix: String, _ from: StationID, _ to: StationID,
                       _ commodity: CommodityID, _ quantity: Int, _ payment: Int) -> FreightLane {
                // Match the high-energy approach in the foundry freight
                // schedule. The route, never the author, sets this premium.
                let solar = [from, to].contains { id in
                    guard let body = stations[id]?.body, let orbit = bodies[body]?.orbit else { return false }
                    return orbit.radiusAstronomicalUnits < 0.5
                }
                let tariff = payment + (solar ? 850 : 0)
                return FreightLane(bid.name + " · " + title, id: FreightLaneID(rawValue: prefix + "." + suffix),
                            from: from, to: to, cargo: commodity, quantity: quantity, payment: tariff, days: 330,
                            earlyDays: 170, earlyBonus: tariff / 10, priorityDays: 93, priorityBonus: tariff / 5)
            }
            let kit = order("Installation", "build", installer, port, mill.recipe.output, 3, 1_495)
            let feed = order("Supply", "feed", contract.source, port, item, bid.annualUnits, 860 + supply.basePrice * bid.annualUnits)
            let outbound = order("Dispatch", "export", port, contract.customer, product, 4, 970 + contract.basePrice * 5)
            let recipe = ProductionLine(input: item, output: product, inputMilliPerDay: consumption,
                                        outputPerInput: bid.unitsOut, inputPerBatch: bid.unitsIn)
            settlements[port] = SettlementPlan(
                prefix, bid.name, trade: bid.trade, at: port, rival: contract.bids[1 - index].port,
                recipe: recipe, evidence: item, annualUnits: bid.annualUnits, residents: bid.residents,
                provisions: provisions, construction: kit, feed: feed, export: outbound
            )
        }
    }
}

public extension GameState {
    /// Called atomically at adoption, never as a repair for a damaged save.
    /// The rule is inert without a charter and never resets an existing stock.
    mutating func openCharters(from previous: GameCatalog, in next: GameCatalog) throws {
        let additions = next.contentPacks.filter { pin in
            pin.industryCharter != nil && !previous.contentPacks.contains(where: { $0.id == pin.id })
        }
        guard !additions.isEmpty else { return }
        var candidate = self
        for pin in additions {
            guard let contract = pin.industryCharter, let product = pin.newProduct else { throw CommandRejection.arithmetic }
            for port in candidate.markets.keys {
                guard candidate.markets[port]?.listings[product] == nil else {
                    throw ContentError(pin.id, "This product already has inventory.")
                }
                candidate.markets[port]?.listings[product] = .init(stock: contract.openingStock(at: port))
            }
        }
        try candidate.checkWarehouses(catalog: next)
        self = candidate
    }
}
