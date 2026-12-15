import GameCore

extension ShippingNetwork {
    /// These are the lasting changes a story may request. The two routes
    /// compete for one license and share normal warehouse and premium rules.
    var supplyPrograms: [SupplyProgram] {
        [
            SupplyProgram(
                id: "ceres.airlocks", title: "Ceres airlock supply license",
                invitation: "Arcadia needs a courier for its pressure tests. Qualify the Martian workshop to open a small parts run. Without a test delivery, the lunar yard wins the bulk contract.",
                calls: [
                    .init("Airlock qualification rig", id: "supply.airlocks.rig", mars, ceres, machinery,
                          2, pay: 1_520, bonus: 280),
                    .init("Certified pressure records", id: "supply.airlocks.records", venus, ceres, mail,
                          4, pay: 1_350, bonus: 240)
                ], responseDays: 730,
                successful: .init("Arcadia seal kits", id: "supply.airlocks.seals", from: mars, to: ceres,
                                  cargo: machinery, quantity: 3, reserve: 67, payment: 1_440, days: 170,
                                  earlyDays: 115, earlyBonus: 120, priorityDays: 75, priorityBonus: 260),
                alternate: .init("Gateway lock assemblies", id: "supply.airlocks.assemblies", from: earth, to: ceres,
                                 cargo: machinery, quantity: 10, reserve: 65, payment: 3_740, days: 205,
                                 earlyDays: 130, earlyBonus: 270, priorityDays: 90, priorityBonus: 570)
            )
        ]
    }
}
