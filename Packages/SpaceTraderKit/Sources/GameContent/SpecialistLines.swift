import GameCore

public extension ShipHullID {
    static let shrike = Self(rawValue: "hull.shrike")
    static let bastion = Self(rawValue: "hull.bastion")
    static let albatross = Self(rawValue: "hull.albatross")
}

extension ShippingNetwork {
    var specialistHulls: [ShipHullDefinition] {
        [
            ShipHullDefinition(
                id: .shrike, displayName: "Shrike", builder: .kite, tier: .medium, role: "Express courier",
                description: "Rush dialysis equipment to Mars and bring the patent filings home. A private salon makes room for a second guest.",
                hold: 18, tank: 120, price: 185_000, dealers: [earth], capabilities: [.secureMail, .expressPost],
                passengerSeats: 1, dryMass: 73, driveRating: 107, coastBias: -0.76, expressCost: 1.04,
                design: .init(plan: .shrike, plating: .ceramic, cabin: .express), systems: [.horizon, .salon]
            ),
            ShipHullDefinition(
                id: .bastion, displayName: "Bastion", builder: .meridian, tier: .large, role: "Line freighter",
                description: "Load hoists for Ceres and control chips for Vesta together on Mars. The enclosed deck can take refrigeration for orchard work.",
                hold: 160, tank: 158, price: 1_400_000, dealers: [mars], capabilities: [.lineFreight],
                burns: [.economy, .standard], dryMass: 274, driveRating: 226, coastBias: 0.83,
                design: .init(plan: .bastion, plating: .cobalt, cabin: .lineFreight), systems: [.coldDeck, .highBay]
            ),
            ShipHullDefinition(
                id: .albatross, displayName: "Albatross", builder: .kite, tier: .epic, role: "Deep-range packet",
                description: "Run sealed dispatches from Neptune to Titan and carry processors back. Two guests can cross the outer system with you.",
                hold: 26, tank: 220, price: 5_000_000, dealers: [neptune], capabilities: [.secureMail, .expressPost, .deepPacket],
                passengerSeats: 2, dryMass: 112, driveRating: 177, coastBias: -0.82, expressCost: 1.08,
                design: .init(plan: .albatross, plating: .ceramic, cabin: .diplomatic), systems: [.sunfoil, .salon]
            )
        ]
    }

    // Register after the economy modules supply processors, metals and wafers.
    var specialistLines: [FreightLane] {
        let chips = CommodityID(rawValue: "commodity.chips")
        return [
            // Premiums pay for a difficult intercept. The common round trip
            // also has room for a public fare, even on the stock courier.
            FreightLane("Clinic dialysis machines", id: "express.dialysis", from: earth, to: mars, cargo: machinery,
                        quantity: 4, reserve: 175, payment: 2_010, days: 42, earlyDays: 23, earlyBonus: 420,
                        priorityDays: 16, priorityBonus: 1_350, requires: [.expressPost]),
            FreightLane("Sealed patent filings", id: "express.patents", from: mars, to: earth, cargo: mail,
                        quantity: 12, reserve: 118, payment: 1_810, days: 48, earlyDays: 22, earlyBonus: 360,
                        priorityDays: 16, priorityBonus: 960, requires: [.expressPost, .secureMail]),
            FreightLane("Freeport landing permits", id: "express.permits", from: earth, to: callisto, cargo: mail,
                        quantity: 14, reserve: 113, payment: 2_820, days: 90, earlyDays: 40, earlyBonus: 575,
                        priorityDays: 26, priorityBonus: 1_250, requires: [.expressPost, .secureMail]),
            FreightLane("Jovian mine deeds", id: "express.deeds", from: callisto, to: earth, cargo: mail,
                        quantity: 12, reserve: 116, payment: 2_620, days: 93, earlyDays: 42, earlyBonus: 555,
                        priorityDays: 28, priorityBonus: 1_210, requires: [.expressPost, .secureMail]),
            FreightLane("Executive charter · Postal board", id: "express.board", from: earth, to: mars, cargo: mail,
                        quantity: 6, reserve: 109, payment: 4_260, days: 56, earlyDays: 23, earlyBonus: 480,
                        priorityDays: 15, priorityBonus: 960, requires: [.luxuryCabin, .expressPost], minimumRepostDays: 210, passenger: .init(
                            .nellWard, fare: 2_750,
                            request: "I chair the postal board this year. Give me a private table and six pods of ballots. We vote on night service at Arcadia.",
                            arrival: "We kept the night run. My first letter goes to the lone clerk on that shift."
                        )),
            FreightLane("Executive charter · Flight school", id: "express.school", from: mars, to: earth, cargo: mail,
                        quantity: 5, reserve: 116, payment: 4_130, days: 55, earlyDays: 22, earlyBonus: 460,
                        priorityDays: 14, priorityBonus: 890, requires: [.luxuryCabin, .expressPost], minimumRepostDays: 210, passenger: .init(
                            .tessLin, fare: 2_680,
                            request: "The pilots elected me director. I need a quiet cabin to review five pods of applications before we reach Luna.",
                            arrival: "See that crowd at the rail? Three of them start their first watch tonight."
                        )),

            // Together the Ceres and Vesta buyers fill a stock Bastion.
            // Their combined margin rewards planning the extra delivery.
            FreightLane("North Cut hoists", id: "line.hoists", from: mars, to: ceres, cargo: machinery,
                        quantity: 22, reserve: 124, payment: 9_060, days: 285, earlyDays: 201, earlyBonus: 940,
                        priorityDays: 139, priorityBonus: 1_740, requires: [.lineFreight]),
            FreightLane("Saw control chips", id: "line.controls", from: mars, to: vesta, cargo: chips,
                        quantity: 24, reserve: 150, payment: 9_220, days: 495, earlyDays: 320, earlyBonus: 940,
                        priorityDays: 155, priorityBonus: 1_680, requires: [.lineFreight]),
            FreightLane("Arcadia conductors", id: "line.conductors", from: ceres, to: mars, cargo: .init(rawValue: "commodity.metals"),
                        quantity: 52, reserve: 182, payment: 8_750, days: 295, earlyDays: 214, earlyBonus: 910,
                        priorityDays: 150, priorityBonus: 1_770, requires: [.lineFreight]),
            FreightLane("Wafer cassettes", id: "line.wafers", from: vesta, to: mars, cargo: .init(rawValue: "commodity.silicon"),
                        quantity: 78, reserve: 180, payment: 7_850, days: 290, earlyDays: 211, earlyBonus: 980,
                        priorityDays: 148, priorityBonus: 1_860, requires: [.lineFreight]),
            FreightLane("Arcadia station batteries", id: "line.batteries", from: mars, to: earth, cargo: cells,
                        quantity: 118, reserve: 198, payment: 9_700, days: 242, earlyDays: 138, earlyBonus: 990,
                        priorityDays: 97, priorityBonus: 1_710, requires: [.lineFreight]),
            FreightLane("Chilled orchard harvest", id: "line.harvest", from: earth, to: mars, cargo: food,
                        quantity: 42, reserve: 194, payment: 9_050, days: 181, earlyDays: 108, earlyBonus: 1_270,
                        priorityDays: 76, priorityBonus: 2_180, requires: [.lineFreight, .refrigeration]),
            FreightLane("Lunar grid processors", id: "line.grid", from: mars, to: earth, cargo: chips,
                        quantity: 58, reserve: 165, payment: 17_280, days: 265, earlyDays: 148, earlyBonus: 1_260,
                        priorityDays: 107, priorityBonus: 2_230, requires: [.lineFreight]),
            FreightLane("Packed field rations", id: "line.rations", from: earth, to: mars, cargo: food,
                        quantity: 57, reserve: 189, payment: 7_990, days: 240, earlyDays: 147, earlyBonus: 930,
                        priorityDays: 102, priorityBonus: 1_610, requires: [.lineFreight]),

            // Deep-range packets
            FreightLane("Far Sound dispatches", id: "packet.dispatches", from: neptune, to: titan, cargo: mail,
                        quantity: 20, reserve: 150, payment: 8_170, days: 158, earlyDays: 72, earlyBonus: 1_450,
                        priorityDays: 34, priorityBonus: 3_450, requires: [.deepPacket, .secureMail]),
            FreightLane("Skimmer processors", id: "packet.processors", from: titan, to: neptune, cargo: chips,
                        quantity: 7, reserve: 175, payment: 9_180, days: 160, earlyDays: 75, earlyBonus: 1_540,
                        priorityDays: 44, priorityBonus: 1_980, requires: [.deepPacket]),
            FreightLane("Freeport pump sets", id: "packet.pumps", from: neptune, to: callisto, cargo: .pumps,
                        quantity: 8, reserve: 132, payment: 10_080, days: 180, earlyDays: 86, earlyBonus: 1_740,
                        priorityDays: 35, priorityBonus: 3_710, requires: [.deepPacket]),
            FreightLane("Skimmer flight records", id: "packet.records", from: callisto, to: neptune, cargo: mail,
                        quantity: 18, reserve: 144, payment: 8_760, days: 177, earlyDays: 83, earlyBonus: 1_680,
                        priorityDays: 36, priorityBonus: 3_630, requires: [.deepPacket, .secureMail]),
            FreightLane("Diplomatic charter · Skimmer rights", id: "packet.envoy", from: neptune, to: titan, cargo: mail,
                        quantity: 8, reserve: 146, payment: 12_250, days: 155, earlyDays: 76, earlyBonus: 1_180,
                        priorityDays: 49, priorityBonus: 2_680, requires: [.deepPacket, .luxuryCabin], minimumRepostDays: 360, passenger: .init(
                            .miraSen, fare: 7_850,
                            request: "Far Sound has asked me to negotiate the cloud boundary. I need a private cabin for the eight survey records under seal.",
                            arrival: "Both delegations brought the same map. We might yet open that corridor."
                        )),
            FreightLane("Diplomatic charter · Ice accord", id: "packet.accord", from: titan, to: neptune, cargo: mail,
                        quantity: 9, reserve: 145, payment: 12_560, days: 158, earlyDays: 74, earlyBonus: 1_260,
                        priorityDays: 48, priorityBonus: 2_850, requires: [.deepPacket, .luxuryCabin], minimumRepostDays: 360, passenger: .init(
                            .ariBell, fare: 8_100,
                            request: "I speak for the cutters at the treaty table. Keep the cabin private until I hand over all nine copies of the accord.",
                            arrival: "They put the youngest cutter’s name first. He gets to sign for the whole night shift."
                        ))
        ]
    }
}
