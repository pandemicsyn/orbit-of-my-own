import Foundation

/// Compare the exact same ships, wear and dates with and without a filing.
/// Model retirements already on the books are part of both cases.
public struct BuilderTrial: Encodable, Sendable {
    public struct Market: Encodable, Sendable {
        public let factoryPorts, usedPorts, partsPorts: [String]
        public let usedPrice, serviceCost: Int
        public let provider: String
    }
    public struct Model: Encodable, Sendable {
        public let hull: String
        public let day: Int
        public let baseline, proposed: Market
    }
    public let builder, serviceName: String
    public let servicePorts: [String]
    public let comparisons: [Model]
}

extension GameState {
    func rehearseChange(_ change: BuilderTransition, headline: String, catalog: GameCatalog, control: GameCatalog,
                         startInDays: Int) throws -> ScenarioReport {
        let dates = [change.withdrawal, change.closure].compactMap { $0 }
        let models = catalog.hullsByPrice.filter { $0.builder == change.builder }
        var observations: [BuilderTrial.Model] = []
        var warnings: [String] = []
        for date in dates {
            for model in models {
                guard let base = control.hulls[model.id], base.availability(at: date) != .announced else { continue }
                func market(_ hull: ShipHullDefinition, from source: GameCatalog) -> BuilderTrial.Market {
                    var stock = hull.stockShip(id: ShipID(rawValue: "demo.yard"), serial: 1)
                    stock.condition = 75
                    let complete = hull.systems.map { source.suppliers(of: $0, for: hull, on: date) }
                        .reduce(Set(source.stations.keys)) { $0.intersection($1) }
                    return .init(factoryPorts: hull.factoryPorts(on: date).map(\.rawValue),
                                 usedPorts: hull.usedPorts(on: date).map(\.rawValue),
                                 partsPorts: complete.map(\.rawValue).sorted(),
                                 usedPrice: hull.askingPrice(for: stock, on: date),
                                 serviceCost: hull.serviceCost(at: 75, on: date),
                                 provider: hull.serviceProvider(on: date))
                }
                let after = market(model, from: catalog)
                if after.partsPorts.isEmpty || after.usedPorts.isEmpty {
                    warnings.append("Check service coverage for \(model.displayName).")
                }
                observations.append(.init(hull: model.id.rawValue,
                                          day: Int(date.elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds),
                                          baseline: market(base, from: control), proposed: after))
            }
        }
        let trial = BuilderTrial(builder: change.builder.rawValue, serviceName: change.serviceName,
                                 servicePorts: change.servicePorts.map(\.rawValue), comparisons: observations)
        let orders = try replayOrders(startInDays: startInDays, catalog: control, proposedCatalog: catalog) { _ in }
        return ScenarioReport(headline: headline, markets: [], responseBudget: 0, responses: [],
                              qualifiedRoute: nil, alternateRoute: nil, standingBudget: 0,
                              qualifiedExample: nil, alternateExample: nil, viable: warnings.isEmpty && !observations.isEmpty,
                              orders: orders, warnings: warnings, builderChange: trial)
    }
}
