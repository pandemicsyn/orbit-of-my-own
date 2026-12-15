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
            ),
            SupplyProgram(
                id: "mars.galley", title: "Arcadia catering agreement",
                invitation: "The Venus growing platforms want a trial shipment delivered to the Arcadia kitchens. Qualify them for fresh, frequent loads. Otherwise the depot will take bulk rations from Earth-Luna.",
                calls: [
                    .init("Kitchen trial trays", id: "supply.galley.trial", venus, mars, food, 3, pay: 1_260, bonus: 240),
                    .init("Kitchen cold-chain logs", id: "supply.galley.logs", earth, mars, mail, 3, pay: 990, bonus: 180)
                ], responseDays: 600,
                successful: .init("Cloud harvest crates", id: "supply.galley.harvest", from: venus, to: mars,
                                  cargo: food, quantity: 5, reserve: 102, payment: 1_150, days: 200,
                                  earlyDays: 125, earlyBonus: 120, priorityDays: 72, priorityBonus: 230),
                alternate: .init("Gateway ration pallets", id: "supply.galley.pallets", from: earth, to: mars,
                                 cargo: food, quantity: 22, reserve: 98, payment: 2_020, days: 200,
                                 earlyDays: 125, earlyBonus: 170, priorityDays: 80, priorityBonus: 340)
            ),
            SupplyProgram(
                id: "venus.trim", title: "Aerostat trim equipment",
                invitation: "Mercury has offered a compact valve kit. Bring the test load to Venus to clear it for service. Otherwise the station will replace whole valve banks from Earth-Luna.",
                calls: [
                    .init("Forge valve trial", id: "supply.trim.trial", mercury, venus, machinery, 2, pay: 1_380, bonus: 290),
                    .init("Flight certification", id: "supply.trim.cert", mars, venus, mail, 3, pay: 1_290, bonus: 240)
                ], responseDays: 670,
                successful: .init("Helios trim kits", id: "supply.trim.kits", from: mercury, to: venus,
                                  cargo: machinery, quantity: 3, reserve: 94, payment: 2_140, days: 170,
                                  earlyDays: 110, earlyBonus: 120, priorityDays: 75, priorityBonus: 245),
                alternate: .init("Gateway valve banks", id: "supply.trim.banks", from: earth, to: venus,
                                 cargo: machinery, quantity: 12, reserve: 90, payment: 3_940, days: 190,
                                 earlyDays: 125, earlyBonus: 220, priorityDays: 80, priorityBonus: 390)
            )
        ]
    }
}
