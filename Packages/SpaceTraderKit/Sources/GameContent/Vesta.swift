import GameCore

public extension CommodityID {
    static let bearings = CommodityID(rawValue: "commodity.bearings")
}

extension ShippingNetwork {
    var spindleRoom: Workshop {
        Workshop("quiet.gauges", "Quiet Works", at: vesta,
                 recipe: .init(input: ore, output: .bearings, inputMilliPerDay: 500,
                               outputPerInput: 1, inputPerBatch: 4))
    }

    /// Grinding is a physical conversion. Nothing in the independent
    /// warehouse flow below supplies bearings or spends the mill's ore.
    var vestaRules: [CommodityID: MarketRule] {
        [
            ore: .init(basePrice: 32, targetStock: 310, storageCapacity: 620,
                       productionMilliPerDay: 0, consumptionMilliPerDay: 40),
            water: .init(basePrice: 50, targetStock: 100, storageCapacity: 200,
                         productionMilliPerDay: 10, consumptionMilliPerDay: 145),
            food: .init(basePrice: 52, targetStock: 100, storageCapacity: 210,
                        productionMilliPerDay: 40, consumptionMilliPerDay: 140),
            cells: .init(basePrice: 43, targetStock: 95, storageCapacity: 210,
                         productionMilliPerDay: 70, consumptionMilliPerDay: 90),
            machinery: .init(basePrice: 238, targetStock: 90, storageCapacity: 180,
                             productionMilliPerDay: 125, consumptionMilliPerDay: 60),
            mail: .init(basePrice: 51, targetStock: 50, storageCapacity: 125,
                        productionMilliPerDay: 10, consumptionMilliPerDay: 35),
            .bearings: .init(basePrice: 106, targetStock: 90, storageCapacity: 185,
                             productionMilliPerDay: 0, consumptionMilliPerDay: 35)
        ]
    }

    var expansion: MarketExpansion {
        .init(ports: [vesta], goods: [.bearings], opening: [
            mercury: [.bearings: 54], venus: [.bearings: 50], earth: [.bearings: 82],
            mars: [.bearings: 51], ceres: [.bearings: 45], callisto: [.bearings: 43],
            vesta: [ore: 136, water: 45, food: 59, cells: 88, machinery: 116, mail: 28, .bearings: 120]
        ])
    }

    func bearingRule(at port: StationID) -> MarketRule {
        let rates: (price: Int, production: Int, consumption: Int) = switch port {
        case mercury: (115, 20, 53)
        case venus: (116, 0, 52)
        case earth: (111, 70, 50)
        case mars: (113, 10, 55)
        case ceres: (117, 0, 61)
        case callisto: (120, 0, 67)
        default: preconditionFailure("Missing bearing market at \(port.rawValue)")
        }
        return MarketRule(basePrice: rates.price, targetStock: 75, storageCapacity: 160,
                          productionMilliPerDay: rates.production, consumptionMilliPerDay: rates.consumption)
    }

    var worksOrders: [FreightLane] {
        [
            FreightLane("Gauge House · Cooling loop", id: "quiet.coolant", from: ceres, to: vesta,
                        cargo: water, quantity: 6, payment: 920, days: 178,
                        earlyDays: 105, earlyBonus: 115, priorityDays: 60, priorityBonus: 210),
            FreightLane("Spindle stock", id: "quiet.steel", from: ceres, to: vesta,
                        cargo: ore, quantity: 22, payment: 1_355, days: 185,
                        earlyDays: 121, earlyBonus: 140, priorityDays: 70, priorityBonus: 310),
            FreightLane("Cold-forged blanks", id: "quiet.blanks", from: callisto, to: vesta,
                        cargo: ore, quantity: 90, reserve: 325, payment: 4_605, days: 318,
                        earlyDays: 188, earlyBonus: 560, priorityDays: 120, priorityBonus: 980),
            FreightLane("Quiet shift stores", id: "quiet.stores", from: mars, to: vesta,
                        cargo: food, quantity: 4, payment: 1_075, days: 164,
                        earlyDays: 86, earlyBonus: 130, priorityDays: 45, priorityBonus: 250),
            FreightLane("Lantern winch sets", id: "quiet.winches", from: vesta, to: ceres,
                        cargo: .bearings, quantity: 6, payment: 1_430, days: 179,
                        earlyDays: 110, earlyBonus: 160, priorityDays: 58, priorityBonus: 310),
            FreightLane("Replacement heads", id: "quiet.cutters", from: vesta, to: ceres,
                        cargo: machinery, quantity: 4, payment: 1_830, days: 175,
                        earlyDays: 114, earlyBonus: 150, priorityDays: 64, priorityBonus: 350),
            FreightLane("Arcadia spindle pairs", id: "quiet.arcadia", from: vesta, to: mars,
                        cargo: .bearings, quantity: 4, payment: 1_180, days: 165,
                        earlyDays: 92, earlyBonus: 125, priorityDays: 46, priorityBonus: 270),
            FreightLane("Runout test", id: "cabin.runout", from: vesta, to: ceres, cargo: .bearings,
                        quantity: 3, reserve: 87, payment: 1_185, days: 175, earlyDays: 69, earlyBonus: 170,
                        priorityDays: 31, priorityBonus: 295, passenger: .init(
                            .devPark, fare: 520,
                            request: "My optical gauge is still on the Ceres line. Can you take me back with three matched sets?",
                            arrival: "See that little wobble in the red dot? Good thing we brought the spares."
                        )),
            FreightLane("Freeport overhaul", id: "quiet.overhaul", from: vesta, to: callisto,
                        cargo: .bearings, quantity: 18, reserve: 85, payment: 3_350, days: 259,
                        earlyDays: 133, earlyBonus: 275, priorityDays: 81, priorityBonus: 520)
        ]
    }
}
