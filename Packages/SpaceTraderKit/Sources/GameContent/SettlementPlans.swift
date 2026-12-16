import GameCore

extension ShippingNetwork {
    /// The two bids supply the same outer-system market. The Lantern co-op
    /// smelts its own castings. Needle Hall leases Arcadia's precision jigs.
    var settlementPlans: [StationID: SettlementPlan] {
        [
            ceres: SettlementPlan(
                "lantern.tools", "Lantern Toolworks", trade: "Cast pump heads", at: ceres, rival: mars,
                recipe: .init(input: ore, output: machinery, inputMilliPerDay: 880, outputPerInput: 1, inputPerBatch: 8),
                evidence: machinery, annualUnits: 2, residents: 72, provisions: food,
                construction: FreightLane("Lantern · Kiln bearings", id: "lantern.kiln", from: vesta, to: ceres,
                                         cargo: .bearings, quantity: 3, payment: 1_565, days: 205,
                                         earlyDays: 115, earlyBonus: 135, priorityDays: 64, priorityBonus: 285),
                feed: FreightLane("Lantern · Cast iron", id: "lantern.iron", from: callisto, to: ceres,
                                  cargo: ore, quantity: 36, reserve: 340, payment: 2_560, days: 332,
                                  earlyDays: 191, earlyBonus: 410, priorityDays: 118, priorityBonus: 680),
                export: FreightLane("Lantern · Pump heads", id: "lantern.pumps", from: ceres, to: callisto,
                                    cargo: machinery, quantity: 3, reserve: 105, payment: 2_150, days: 326,
                                    earlyDays: 180, earlyBonus: 250, priorityDays: 105, priorityBonus: 540),
                canteen: FreightLane("Lantern · Canteen stores", id: "lantern.stores", from: earth, to: ceres,
                                     cargo: food, quantity: 8, payment: 1_920, days: 240,
                                     earlyDays: 125, earlyBonus: 260, priorityDays: 72, priorityBonus: 490),
                // A fitted Mule loses Tunnel pumps when the kiln opens. The
                // Mars provisioning run uses its 60 units. Two 124-unit calls
                // give a fitted Gantry a round trip to the ice works.
                bulkLanes: [
                    FreightLane("Lantern · Shift rations", id: "lantern.rations", from: mars, to: ceres,
                                cargo: food, quantity: 20, reserve: 148, payment: 4_440, days: 265,
                                earlyDays: 161, earlyBonus: 370, priorityDays: 110, priorityBonus: 740),
                    FreightLane("Lantern · Furnace charge", id: "lantern.charge", from: callisto, to: ceres,
                                cargo: ore, quantity: 124, reserve: 520, payment: 9_300, days: 365,
                                earlyDays: 226, earlyBonus: 775, priorityDays: 149, priorityBonus: 1_550),
                    FreightLane("Lantern · Pump overhaul", id: "lantern.overhaul", from: ceres, to: callisto,
                                cargo: machinery, quantity: 31, reserve: 130, payment: 14_700, days: 365,
                                earlyDays: 226, earlyBonus: 1_225, priorityDays: 149, priorityBonus: 2_450)
                ],
                substitutes: ["tunnel-pumps", "crusher-relining", "quiet.cutters"]
            ),
            mars: SettlementPlan(
                "needle.hall", "Needle Hall", trade: "Printed pump heads", at: mars, rival: ceres,
                parent: "arcadia.works",
                recipe: .init(input: ore, output: machinery, inputMilliPerDay: 132, outputPerInput: 1, inputPerBatch: 3),
                evidence: ore, annualUnits: 10, residents: 60, provisions: food,
                construction: FreightLane("Needle Hall · Print bed", id: "needle.bed", from: vesta, to: mars,
                                         cargo: .bearings, quantity: 3, payment: 1_490, days: 188,
                                         earlyDays: 100, earlyBonus: 120, priorityDays: 51, priorityBonus: 270),
                feed: FreightLane("Needle Hall · Powder stock", id: "needle.powder", from: ceres, to: mars,
                                  cargo: ore, quantity: 28, reserve: 330, payment: 1_720, days: 232,
                                  earlyDays: 133, earlyBonus: 230, priorityDays: 81, priorityBonus: 460),
                export: FreightLane("Needle Hall · Pump heads", id: "needle.pumps", from: mars, to: callisto,
                                    cargo: machinery, quantity: 3, reserve: 105, payment: 2_210, days: 332,
                                    earlyDays: 190, earlyBonus: 290, priorityDays: 112, priorityBonus: 590)
            )
        ]
    }
}
