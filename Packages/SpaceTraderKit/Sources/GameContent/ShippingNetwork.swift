import GameCore

public extension CommodityID {
    static let methane = Self(rawValue: "commodity.methane")
    static let helium = Self(rawValue: "commodity.helium")
    static let film = Self(rawValue: "commodity.film")
    static let pumps = Self(rawValue: "commodity.pumps")
}

public extension FreightLaneID {
    static let beltThreeSpares: Self = "wire.belt-three-spares"
    static let arcadiaCoolant: Self = "arcadia-coolant"
    static let lunarTugReserve: Self = "lunar-tug-reserve"
}

/// Dealers and service schedules share the station IDs used by this scenario.
struct ShippingNetwork {
    let mercury, venus, earth, mars, ceres, vesta, callisto, titan, neptune: StationID
    let ore, mail, water, food, machinery, cells: CommodityID

    var models: [ShipHullDefinition] {
        [
            ShipHullDefinition(
                id: .pipit, displayName: "Pipit", builder: .kite,
                role: "Fast packet", description: "Two seats under amber glass. Run a private charter and take a small load with you.",
                hold: 16, tank: 82, price: 3_000, dealers: [ceres, earth], capabilities: [.passengerBerth],
                dryMass: 63, driveRating: 80, coastBias: -0.48,
                design: .init(plan: .pipit, plating: .ceramic, cabin: .twoSeat)
            ),
            ShipHullDefinition(
                id: .cicada, displayName: "Cicada", builder: .meridian,
                role: "Light freighter", description: "A practical first freighter with a roof hatch and outboard cargo lockers. Carries twelve water.",
                hold: 24, tank: 80, price: 3_000, dealers: [ceres, mars],
                dryMass: 104, driveRating: 124,
                design: .init(plan: .cicada, rig: .packetHatch, cabin: .lightFreight),
                retainedSystems: [.dart, .longwing]
            ),
            ShipHullDefinition(
                id: .petrel, displayName: "Petrel", builder: .pelagic,
                role: "Touring cruiser", description: "A private cabin beside a long observation lounge. Fly a passenger to the inner worlds with fuel to spare.",
                hold: 20, tank: 108, price: 3_000, dealers: [venus, callisto], capabilities: [.passengerBerth],
                dryMass: 110, driveRating: 134, coastBias: 0.18, expressCost: 1.12,
                design: .init(plan: .petrel, plating: .enamel, cabin: .touring)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.mule"), displayName: "Mule", builder: .meridian,
                tier: .small, role: "Small freighter", description: "Ten machinery crates stock, fifteen with a Stacker and freight rack. Express burns use 25% extra fuel.",
                hold: 40, tank: 88, price: 21_500, dealers: [mars, earth],
                dryMass: 132, driveRating: 146, coastBias: 0.24, expressCost: 1.25,
                design: .init(plan: .mule, plating: .cobalt)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.swift"), displayName: "Swift", builder: .kite,
                tier: .small, role: "Priority courier", description: "A single passenger berth, a sealed mail vault and a fast ion drive. Carry a paying guest or take priority post.",
                hold: 14, tank: 94, price: 23_500, dealers: [earth], capabilities: [.secureMail, .passengerBerth],
                dryMass: 54, driveRating: 75, coastBias: -0.85,
                design: .init(plan: .swift, plating: .ceramic, cabin: .courier)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.tern"), displayName: "Tern", builder: .pelagic,
                tier: .small, role: "Starline Shuttle",
                description: "Four seats and a side airlock for quick crew changes. Fly local connections from Venus with room for baggage. Open Cabin to take bookings.",
                hold: 5, tank: 76, price: 24_500, dealers: [venus], passengerSeats: 4, localServiceOnly: true,
                dryMass: 50, driveRating: 83, coastBias: -0.93, expressCost: 1.06,
                design: .init(plan: .tern, plating: .enamel, cabin: .shuttle)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.manta"), displayName: "Manta", builder: .pelagic,
                tier: .medium, role: "Starline Jumper",
                description: "Eight seats, deep reserves and a windowed observation gallery. Bring a shift crew to Callisto and find a new group for the return in Cabin.",
                hold: 6, tank: 136, price: 139_000, dealers: [callisto], passengerSeats: 8,
                dryMass: 68, driveRating: 118, coastBias: -0.64, expressCost: 1.08,
                design: .init(plan: .manta, plating: .enamel, cabin: .jumper)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.skiff"), displayName: "Skiff", builder: .pelagic,
                tier: .medium, role: "Cold-chain packet", description: "Refrigeration wins fresh food orders at Venus and Earth. Cooling draws power from the drive.",
                hold: 28, tank: 104, price: 120_000, dealers: [venus], capabilities: [.refrigeration],
                dryMass: 105, driveRating: 111, coastBias: -0.25,
                design: .init(plan: .skiff, plating: .enamel, cabin: .coldChain)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.caravel"), displayName: "Caravel", builder: .meridian,
                tier: .medium, role: "Medium freighter", description: "Pair a Stacker and rack for 96 units. Carry condenser towers to Venus and haul water back to Earth.",
                hold: 76, tank: 116, price: 142_000, dealers: [venus, earth],
                dryMass: 156, driveRating: 168, coastBias: 0.44, expressCost: 1.15,
                design: .init(plan: .caravel, plating: .cobalt, cabin: .medium), earlierLists: [128_000]
            ),
            ShipHullDefinition(
                id: .yoke, displayName: "Yoke", builder: .caldera,
                tier: .medium, role: "Sling carrier", description: "Winch oversized machinery into an open frame. A separate hold leaves room for stores.",
                hold: 72, tank: 122, price: 125_000, dealers: [mercury, mars],
                bay: CargoBay(machinery, capacity: 48), capabilities: [.externalLift],
                burns: [.economy, .standard], dryMass: 143, driveRating: 166, coastBias: 0.32,
                design: .init(plan: .yoke, plating: .industrial, rig: .liftFrame, cabin: .openFrame)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.gantry"), displayName: "Gantry", builder: .caldera,
                tier: .large, role: "Industrial carrier", description: "Slow, high-paying industrial loads. Fit Saddle pods and a rack for 124 units. No Express burns.",
                hold: 96, tank: 134, price: 1_000_000, dealers: [mercury, ceres], burns: [.economy, .standard],
                dryMass: 218, driveRating: 188, coastBias: 0.65,
                design: .init(plan: .gantry, plating: .industrial, cabin: .carrier), earlierLists: [385_000, 425_000, 470_000]
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.sounding"), displayName: "Sounding", builder: .pelagic,
                tier: .medium, role: "Outer-system tanker", description: "Haul cells from Callisto in dedicated bays. A separate long-range tank powers the drive.",
                hold: 60, tank: 175, price: 142_000, dealers: [callisto], bay: CargoBay(cells, capacity: 36), capabilities: [.bulkCells],
                dryMass: 212, driveRating: 234, coastBias: 0.36,
                design: .init(plan: .sounding, plating: .enamel)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.massif"), displayName: "Massif", builder: .caldera,
                tier: .epic, role: "Deep-space ore hauler", description: "Move ore out of Ceres or Callisto. Take mine spares back in the general hold. Economy only.",
                hold: 240, tank: 220, price: 4_000_000, dealers: [ceres, callisto], bay: CargoBay(ore, capacity: 216), capabilities: [.oreBins],
                burns: [.economy], dryMass: 340, driveRating: 271, coastBias: 1,
                design: .init(plan: .massif, plating: .industrial, rig: .oreBins, landed: AssetManifest.massifLanded.rawValue),
                earlierLists: [1_480_000, 1_610_000]
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.narwhal"), displayName: "Narwhal", builder: .pelagic,
                tier: .large, role: "Fast gas carrier",
                description: "Two insulated lines take methane and helium. Bring spares back in 28 general units. Express can catch the early separator shift.",
                hold: 112, tank: 204, price: 1_250_000, dealers: [callisto, titan],
                bay: CargoBay(.methane, capacity: 84), capabilities: [.cryogenic],
                dryMass: 244, driveRating: 278, coastBias: 0.24, expressCost: 1.18,
                design: .init(plan: .narwhal, plating: .enamel, cabin: .gasCarrier), earlierLists: [510_000]
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.leviathan"), displayName: "Leviathan", builder: .pelagic,
                tier: .epic, role: "Heavy gas carrier",
                description: "Carry a season’s draw in 210 insulated units and up to 40 units of dry freight. The big collectors sell only at Far Sound.",
                hold: 250, tank: 276, price: 5_250_000, dealers: [neptune],
                bay: CargoBay(.methane, capacity: 210), capabilities: [.cryogenic],
                burns: [.economy, .standard], dryMass: 389, driveRating: 373, coastBias: 0.84,
                design: .init(plan: .leviathan, plating: .enamel, cabin: .gasDepot), earlierLists: [1_920_000]
            )
        ] + specialistHulls
    }

    var services: [StarlinerService] {
        [
            StarlinerService(mercury, venus, every: 30, fare: 85),
            StarlinerService(venus, earth, every: 30, fare: 90),
            StarlinerService(earth, mars, every: 45, fare: 120),
            StarlinerService(mars, ceres, every: 60, fare: 150),
            StarlinerService(earth, ceres, every: 90, fare: 165),
            StarlinerService(ceres, callisto, every: 90, fare: 230),
            StarlinerService(ceres, vesta, every: 45, fare: 115),
            StarlinerService(mars, vesta, every: 60, fare: 145),
            StarlinerService(callisto, titan, every: 75, fare: 265),
            StarlinerService(titan, neptune, every: 90, fare: 375),
        ]
    }

    var orders: [FreightLane] {
        [
            FreightLane("Gateway depot", id: "gateway-depot", from: mars, to: earth, cargo: cells, quantity: 36, reserve: 145,
                        payment: 2_970, days: 157, earlyDays: 96, earlyBonus: 230, priorityDays: 70, priorityBonus: 550),
            FreightLane("Arcadia canteens", id: "arcadia-canteens", from: earth, to: mars, cargo: food, quantity: 12, reserve: 120,
                        payment: 2_690, days: 154, earlyDays: 97, earlyBonus: 280, priorityDays: 73, priorityBonus: 620),
            // A light return shipment still clears the high-cost Mercury
            // departure when a full pallet would put a packet out of range.
            FreightLane("Foundry manifests", id: "foundry-manifests", from: mercury, to: venus, cargo: mail, quantity: 4, reserve: 86,
                        payment: 2_275, days: 148, earlyDays: 43, earlyBonus: 90, priorityDays: 20, priorityBonus: 190),
            FreightLane("Cloud post", id: "cloud-post", from: earth, to: venus, cargo: mail, quantity: 12, reserve: 90,
                        payment: 1_545, days: 54, earlyDays: 16, earlyBonus: 185, priorityDays: 11, priorityBonus: 345, requires: [.secureMail]),
            FreightLane("Lunar express", id: "lunar-express", from: venus, to: earth, cargo: mail, quantity: 12, reserve: 108,
                        payment: 1_675, days: 56, earlyDays: 17, earlyBonus: 205, priorityDays: 12, priorityBonus: 410, requires: [.secureMail]),
            FreightLane("Arcadia dispatches", id: "arcadia-dispatches", from: earth, to: mars, cargo: mail, quantity: 10, reserve: 90,
                        payment: 1_475, days: 64, earlyDays: 20, earlyBonus: 200, priorityDays: 15, priorityBonus: 400, requires: [.secureMail]),
            FreightLane("Diplomatic pouch", id: "diplomatic-pouch", from: mars, to: earth, cargo: mail, quantity: 10, reserve: 108,
                        payment: 1_325, days: 65, earlyDays: 20, earlyBonus: 155, priorityDays: 14, priorityBonus: 325, requires: [.secureMail]),
            FreightLane("Fresh greens", id: "fresh-greens", from: venus, to: mercury, cargo: food, quantity: 9, reserve: 120,
                        payment: 2_850, days: 76, earlyDays: 26, earlyBonus: 445, priorityDays: 18, priorityBonus: 850, requires: [.refrigeration]),
            FreightLane("Aerostat fruit", id: "aerostat-fruit", from: venus, to: earth, cargo: food, quantity: 8, reserve: 236,
                        payment: 1_895, days: 91, earlyDays: 34, earlyBonus: 475, priorityDays: 26, priorityBonus: 945, requires: [.refrigeration]),
            FreightLane("Icebox delivery", id: "icebox-delivery", from: earth, to: mars, cargo: food, quantity: 9, reserve: 135,
                        payment: 2_285, days: 101, earlyDays: 42, earlyBonus: 550, priorityDays: 30, priorityBonus: 1_025, requires: [.refrigeration]),
            FreightLane("Lift overhaul", id: "lift-overhaul", from: earth, to: venus, cargo: machinery, quantity: 16, reserve: 105,
                        payment: 6_525, days: 171, earlyDays: 94, earlyBonus: 570, priorityDays: 69, priorityBonus: 1_050),
            FreightLane("Dome irrigation", id: "dome-irrigation", from: venus, to: earth, cargo: water, quantity: 36, reserve: 145,
                        payment: 4_265, days: 165, earlyDays: 98, earlyBonus: 515, priorityDays: 65, priorityBonus: 1_120),
            FreightLane("Foundry relocation", id: "foundry-relocation", from: mercury, to: venus, cargo: machinery, quantity: 24, reserve: 123,
                        payment: 10_480, days: 146, earlyDays: 84, earlyBonus: 740, priorityDays: 59, priorityBonus: 1_370),
            FreightLane("Belt smelter", id: "belt-smelter", from: ceres, to: mars, cargo: ore, quantity: 84, reserve: 380,
                        payment: 4_865, days: 247, earlyDays: 180, earlyBonus: 580, priorityDays: 137, priorityBonus: 1_000),
            FreightLane("Jovian cell train", id: "jovian-cell-train", from: callisto, to: ceres, cargo: cells, quantity: 56, reserve: 170,
                        payment: 5_175, days: 280, earlyDays: 193, earlyBonus: 950, priorityDays: 160, priorityBonus: 1_650, requires: [.bulkCells]),
            FreightLane("Outer grid supply", id: "outer-grid-supply", from: callisto, to: mars, cargo: cells, quantity: 60, reserve: 225,
                        payment: 5_560, days: 273, earlyDays: 188, earlyBonus: 950, priorityDays: 156, priorityBonus: 1_770, requires: [.bulkCells]),
            FreightLane("Arcadia refineries", id: "arcadia-refineries", from: ceres, to: mars, cargo: ore, quantity: 216, reserve: 540,
                        payment: 15_650, days: 331, earlyDays: 220, earlyBonus: 1_250, priorityDays: 181, priorityBonus: 2_450),
            FreightLane("Lunar drydocks", id: "lunar-drydocks", from: ceres, to: earth, cargo: ore, quantity: 240, reserve: 550,
                        payment: 18_500, days: 323, earlyDays: 231, earlyBonus: 1_520, priorityDays: 172, priorityBonus: 2_650),
            FreightLane("Jovian ore convoy", id: "jovian-ore-convoy", from: callisto, to: mars, cargo: ore, quantity: 230, reserve: 555,
                        payment: 20_100, days: 395, earlyDays: 310, earlyBonus: 1_250, priorityDays: 259, priorityBonus: 2_600),
        ] + backhauls
    }

    /// The large lots use actual hold space. Any hull with sufficient
    /// capacity and the required equipment can compete for the work.
    private var backhauls: [FreightLane] {
        [
            FreightLane("Court bundles", id: "court-bundles", from: earth, to: mars, cargo: mail, quantity: 18, reserve: 115,
                        payment: 1_925, days: 68, earlyDays: 22, earlyBonus: 415, priorityDays: 14, priorityBonus: 795, requires: [.secureMail]),
            FreightLane("Survey returns", id: "survey-returns", from: mars, to: earth, cargo: mail, quantity: 18, reserve: 118,
                        payment: 2_100, days: 68, earlyDays: 22, earlyBonus: 415, priorityDays: 14, priorityBonus: 795, requires: [.secureMail]),
            FreightLane("Seed bank", id: "seed-bank", from: mars, to: earth, cargo: food, quantity: 8, reserve: 234,
                        payment: 2_250, days: 101, earlyDays: 46, earlyBonus: 450, priorityDays: 30, priorityBonus: 940, requires: [.refrigeration]),
            FreightLane("Clinic cultures", id: "clinic-cultures", from: earth, to: venus, cargo: food, quantity: 12, reserve: 220,
                        payment: 3_050, days: 94, earlyDays: 43, earlyBonus: 650, priorityDays: 30, priorityBonus: 1_050, requires: [.refrigeration]),
            // An extra rack or a cargo frame opens a smaller lot on
            // the way to a fully equipped Mule, Caravel or Gantry.
            FreightLane("Drill batteries", id: "drill-batteries", from: mars, to: ceres, cargo: cells, quantity: 48, reserve: 178,
                        payment: 3_760, days: 230, earlyDays: 154, earlyBonus: 290, priorityDays: 109, priorityBonus: 610),
            FreightLane("Rail stock", id: "rail-stock", from: ceres, to: mars, cargo: ore, quantity: 48, reserve: 400,
                        payment: 2_470, days: 226, earlyDays: 150, earlyBonus: 305, priorityDays: 106, priorityBonus: 630),
            FreightLane("Festival kitchens", id: "festival-kitchens", from: earth, to: mars, cargo: food, quantity: 28, reserve: 198,
                        payment: 4_685, days: 195, earlyDays: 111, earlyBonus: 505, priorityDays: 76, priorityBonus: 940),
            FreightLane("Shipyard power", id: "shipyard-power", from: mars, to: earth, cargo: cells, quantity: 84, reserve: 200,
                        payment: 6_625, days: 193, earlyDays: 112, earlyBonus: 525, priorityDays: 83, priorityBonus: 975),
            FreightLane("Cloud compressors", id: "cloud-compressors", from: mars, to: venus, cargo: machinery, quantity: 26, reserve: 158,
                        payment: 10_965, days: 254, earlyDays: 175, earlyBonus: 775, priorityDays: 123, priorityBonus: 1_270),
            FreightLane("Aquifer recharge", id: "aquifer-recharge", from: venus, to: mars, cargo: water, quantity: 52, reserve: 180,
                        payment: 7_785, days: 252, earlyDays: 171, earlyBonus: 780, priorityDays: 121, priorityBonus: 1_320),
            // A Mule with a Stacker and a rack holds sixty units.
            FreightLane("Tunnel pumps", id: "tunnel-pumps", from: mars, to: ceres, cargo: machinery, quantity: 15, reserve: 115,
                        payment: 5_725, days: 242, earlyDays: 150, earlyBonus: 485, priorityDays: 106, priorityBonus: 945),
            FreightLane("Foundry coolant", id: "foundry-coolant", from: ceres, to: mars, cargo: water, quantity: 30, reserve: 177,
                        payment: 3_040, days: 238, earlyDays: 155, earlyBonus: 445, priorityDays: 110, priorityBonus: 865),
            FreightLane("Orbital kitchens", id: "orbital-kitchens", from: earth, to: mars, cargo: food, quantity: 20, reserve: 192,
                        payment: 3_310, days: 184, earlyDays: 102, earlyBonus: 375, priorityDays: 76, priorityBonus: 775),
            FreightLane("Gateway storage", id: "gateway-storage", from: mars, to: earth, cargo: cells, quantity: 60, reserve: 198,
                        payment: 4_610, days: 182, earlyDays: 105, earlyBonus: 475, priorityDays: 79, priorityBonus: 845),
            // Medium freighters can reach ninety-six. A sling carrier
            // can take the folded cranes in its dedicated machinery bay.
            FreightLane("Condenser towers", id: "condenser-towers", from: earth, to: venus, cargo: machinery, quantity: 24, reserve: 148,
                        payment: 9_650, days: 185, earlyDays: 110, earlyBonus: 685, priorityDays: 75, priorityBonus: 1_175),
            FreightLane("Lunar reservoirs", id: "lunar-reservoirs", from: venus, to: earth, cargo: water, quantity: 48, reserve: 194,
                        payment: 6_255, days: 171, earlyDays: 107, earlyBonus: 690, priorityDays: 75, priorityBonus: 1_235),
            FreightLane("Dismantled cranes", id: "lift.cranes", from: ceres, to: mars, cargo: machinery, quantity: 12, reserve: 179,
                        payment: 7_890, days: 245, earlyDays: 161, earlyBonus: 730, priorityDays: 113, priorityBonus: 1_245, requires: [.externalLift]),
            FreightLane("Return canisters", id: "return-canisters", from: mars, to: callisto, cargo: cells, quantity: 40, reserve: 218,
                        payment: 5_360, days: 321, earlyDays: 233, earlyBonus: 770, priorityDays: 165, priorityBonus: 1_430, requires: [.bulkCells]),
            FreightLane("Cryostat refills", id: "cryostat-refills", from: ceres, to: callisto, cargo: cells, quantity: 38, reserve: 215,
                        payment: 4_760, days: 317, earlyDays: 232, earlyBonus: 780, priorityDays: 165, priorityBonus: 1_530, requires: [.bulkCells]),
            FreightLane("Excavator heads", id: "lift.excavators", from: mars, to: ceres, cargo: machinery, quantity: 25, reserve: 117,
                        payment: 10_675, days: 242, earlyDays: 164, earlyBonus: 740, priorityDays: 119, priorityBonus: 1_350, requires: [.externalLift]),
            FreightLane("Lunar cell returns", id: "lunar-cell-returns", from: earth, to: ceres, cargo: cells, quantity: 44, reserve: 179,
                        payment: 6_650, days: 251, earlyDays: 180, earlyBonus: 715, priorityDays: 139, priorityBonus: 1_270, requires: [.bulkCells]),
            FreightLane("Deep grid reserve", id: "deep-grid-reserve", from: callisto, to: mars, cargo: cells, quantity: 68, reserve: 240,
                        payment: 7_475, days: 293, earlyDays: 205, earlyBonus: 1_120, priorityDays: 165, priorityBonus: 1_825, requires: [.bulkCells]),
            // Gantry, Saddle and rack. Ore also fits in the Massif.
            FreightLane("Bore train", id: "bore-train", from: mars, to: ceres, cargo: machinery, quantity: 31, reserve: 120,
                        payment: 13_985, days: 287, earlyDays: 211, earlyBonus: 810, priorityDays: 156, priorityBonus: 1_355),
            FreightLane("Arcadia casting", id: "arcadia-casting", from: ceres, to: mars, cargo: ore, quantity: 124, reserve: 521,
                        payment: 8_625, days: 289, earlyDays: 209, earlyBonus: 860, priorityDays: 151, priorityBonus: 1_420),
            FreightLane("Drydock expansion", id: "drydock-expansion", from: earth, to: venus, cargo: machinery, quantity: 31, reserve: 160,
                        payment: 13_915, days: 214, earlyDays: 133, earlyBonus: 870, priorityDays: 94, priorityBonus: 1_480),
            FreightLane("Polar storage", id: "polar-storage", from: venus, to: earth, cargo: water, quantity: 62, reserve: 200,
                        payment: 9_325, days: 216, earlyDays: 139, earlyBonus: 830, priorityDays: 96, priorityBonus: 1_490),
            // Get the empty bins back to a mine with spares in the
            // general hold. Even a stock Massif has twenty-four free.
            FreightLane("Crusher relining", id: "crusher-relining", from: mars, to: ceres, cargo: machinery, quantity: 6, reserve: 120,
                        payment: 8_455, days: 323, earlyDays: 224, earlyBonus: 910, priorityDays: 171, priorityBonus: 1_625, requires: [.oreBins]),
            FreightLane("Bin recertification", id: "bin-recertification", from: earth, to: ceres, cargo: machinery, quantity: 6, reserve: 120,
                        payment: 8_845, days: 335, earlyDays: 237, earlyBonus: 975, priorityDays: 185, priorityBonus: 1_685, requires: [.oreBins]),
            FreightLane("Pit expansion", id: "pit-expansion", from: mars, to: callisto, cargo: machinery, quantity: 13, reserve: 138,
                        payment: 14_845, days: 401, earlyDays: 315, earlyBonus: 1_350, priorityDays: 255, priorityBonus: 2_370, requires: [.oreBins]),
        ]
    }
}
