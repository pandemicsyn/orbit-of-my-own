import GameCore

public extension FreightLaneID {
    static let beltThreeSpares: Self = "wire.belt-three-spares"
    static let arcadiaCoolant: Self = "arcadia-coolant"
    static let lunarTugReserve: Self = "lunar-tug-reserve"
}

/// Dealers and service schedules share the station IDs used by this scenario.
struct ShippingNetwork {
    let mercury, venus, earth, mars, ceres, callisto: StationID
    let ore, mail, water, food, machinery, cells: CommodityID

    var models: [ShipHullDefinition] {
        [
            ShipHullDefinition(
                id: .pipit, displayName: "Pipit", builder: .kite,
                role: "Fast packet", description: "Two seats under amber glass. Run a private charter and take a small load with you.",
                hold: 16, tank: 82, price: 3_000, dealers: [ceres, earth], capabilities: [.passengerBerth],
                dryMass: 63, driveRating: 80, coastBias: -0.48,
                design: .init(plating: .ceramic, mount: .init(0.40, 0.48, 0.21), driveMount: .init(0.30, 0.835, 0.25),
                              utilityMount: .init(0.54, 0.64, 0.15),
                              pads: [.init(0.31, 0.88, 0.12), .init(0.535, 0.70, 0.11), .init(0.76, 0.74, 0.13)],
                              berth: .init(617, 689, hatch: (0.53, 0.415), socket: (0.607, 0.64)), cabin: .twoSeat)
            ),
            ShipHullDefinition(
                id: .cicada, displayName: "Cicada", builder: .meridian,
                role: "Light freighter", description: "A practical first freighter with a roof hatch and outboard cargo lockers. Carries twelve water.",
                hold: 24, tank: 80, price: 3_000, dealers: [ceres, mars],
                dryMass: 104, driveRating: 124,
                design: .init(mount: .init(0.32, 0.63, 0.26), driveMount: .init(0.16, 0.54, 0.25),
                              utilityMount: .init(0.53, 0.68, 0.19),
                              berth: .init(732, 696, hatch: (1043.0 / 1586, 210.0 / 992), socket: (1075.0 / 1586, 609.0 / 992)),
                              rig: .packetHatch, landed: AssetManifest.cicadaLanded.rawValue, mapIcon: AssetManifest.cicadaMapIcon.rawValue,
                              cabin: .lightFreight),
                retainedSystems: [.dart, .longwing]
            ),
            ShipHullDefinition(
                id: .petrel, displayName: "Petrel", builder: .pelagic,
                role: "Touring cruiser", description: "A private cabin in a quiet ring. Fly a passenger to the inner worlds with fuel to spare.",
                hold: 20, tank: 108, price: 3_000, dealers: [venus, callisto], capabilities: [.passengerBerth],
                dryMass: 110, driveRating: 134, coastBias: 0.18, expressCost: 1.12,
                design: .init(plating: .enamel, mount: .init(0.20, 0.58, 0.18),
                              utilityMount: .init(0.492, 0.49, 0.16),
                              pads: [.init(0.395, 0.898, 0.135), .init(0.568, 0.919, 0.135)],
                              berth: .init(726, 664, hatch: (0.472, 0.079), socket: (0.664, 0.52)), cabin: .touring)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.mule"), displayName: "Mule", builder: .meridian,
                role: "Small freighter", description: "Ten machinery crates in a single lift. Express burns use 25% extra fuel.",
                hold: 40, tank: 88, price: 5_000, dealers: [mars, earth],
                dryMass: 132, driveRating: 146, coastBias: 0.24, expressCost: 1.25,
                design: .init(plating: .cobalt, mount: .init(0.5, 0.67, 0.34), driveMount: .init(0.17, 0.56, 0.23),
                              utilityMount: .init(0.41, 0.37, 0.2),
                              pads: ShipDesign.stance(0.71, 0.8, 0.83, 0.8),
                              berth: .init(774, 673, hatch: (0.43, 0.245), socket: (0.75, 0.58)))
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.swift"), displayName: "Swift", builder: .kite,
                role: "Priority courier", description: "A sealed mail vault and the fastest drive in service. Look for priority post at Earth, Mars and Venus.",
                hold: 14, tank: 94, price: 7_800, dealers: [earth], capabilities: [.secureMail],
                dryMass: 54, driveRating: 75, coastBias: -0.85,
                design: .init(plating: .ceramic, mount: .init(0.37, 0.69, 0.25), driveMount: .init(0.26, 0.65, 0.27),
                              utilityMount: .init(0.58, 0.65, 0.157),
                              pads: ShipDesign.stance(0.7, 0.7, 0.73, 0.76),
                              berth: .init(811, 685, hatch: (0.56, 0.28), socket: (0.765, 0.58)),
                              cabin: .courier)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.skiff"), displayName: "Skiff", builder: .pelagic,
                role: "Cold-chain packet", description: "Refrigeration wins fresh food orders at Venus and Earth. Cooling draws power from the drive.",
                hold: 28, tank: 104, price: 9_600, dealers: [venus], capabilities: [.refrigeration],
                dryMass: 105, driveRating: 111, coastBias: -0.25,
                design: .init(plating: .enamel, mount: .init(0.46, 0.55, 0.26),
                              utilityMount: .init(0.28, 0.34, 0.16),
                              pads: ShipDesign.stance(0.67, 0.76, 0.78, 0.77),
                              berth: .init(752, 685, hatch: (0.46, 0.26), socket: (0.76, 0.59)),
                              cabin: .coldChain)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.caravel"), displayName: "Caravel", builder: .meridian,
                role: "Medium freighter", description: "Stack machinery and small consignments together. A loaded Caravel takes longer to brake.",
                hold: 76, tank: 116, price: 14_000, dealers: [venus, earth],
                dryMass: 156, driveRating: 168, coastBias: 0.44, expressCost: 1.15,
                design: .init(plating: .cobalt, mount: .init(0.5, 0.67, 0.25), driveMount: .init(0.13, 0.51, 0.21),
                              utilityMount: .init(0.34, 0.39, 0.168),
                              pads: ShipDesign.stance(0.74, 0.785, 0.837, 0.87),
                              berth: .init(924, 680, hatch: (0.53, 0.22), socket: (0.76, 0.59)),
                              cabin: .medium)
            ),
            ShipHullDefinition(
                id: .yoke, displayName: "Yoke", builder: .caldera,
                role: "Sling carrier", description: "Winch oversized machinery into an open frame. A separate hold leaves room for stores.",
                hold: 72, tank: 122, price: 12_400, dealers: [mercury, mars],
                bay: CargoBay(machinery, capacity: 48), capabilities: [.externalLift],
                burns: [.economy, .standard], dryMass: 143, driveRating: 166, coastBias: 0.32,
                design: .init(plating: .industrial, mount: .init(0.234, 0.35, 0.177),
                              utilityMount: .init(0.663, 0.33, 0.161),
                              pads: [.init(0.267, 0.89, 0.113), .init(0.746, 0.947, 0.117)],
                              berth: .init(850, 652, hatch: (0.51, 0.226), socket: (0.827, 0.42)),
                              rig: .liftFrame, cabin: .openFrame)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.gantry"), displayName: "Gantry", builder: .caldera,
                role: "Industrial carrier", description: "Moves a whole production line. Heavy lift gear rules out Express departures.",
                hold: 96, tank: 134, price: 19_500, dealers: [mercury, ceres], burns: [.economy, .standard],
                dryMass: 218, driveRating: 188, coastBias: 0.65,
                design: .init(plating: .industrial, mount: .init(0.48, 0.63, 0.28),
                              utilityMount: .init(0.7, 0.61, 0.16),
                              pads: ShipDesign.stance(0.75, 0.84, 0.85, 0.86),
                              berth: .init(975, 683, hatch: (0.56, 0.245), socket: (0.763, 0.62)),
                              cabin: .carrier)
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.sounding"), displayName: "Sounding", builder: .pelagic,
                role: "Outer-system tanker", description: "Haul cells from Callisto in dedicated bays. A separate long-range tank powers the drive.",
                hold: 60, tank: 175, price: 24_000, dealers: [callisto], bay: CargoBay(cells, capacity: 36), capabilities: [.bulkCells],
                dryMass: 212, driveRating: 234, coastBias: 0.36,
                design: .init(plating: .enamel, mount: .init(0.49, 0.52, 0.23),
                              utilityMount: .init(0.70, 0.52, 0.15),
                              pads: ShipDesign.stance(0.71, 0.83, 0.90, 0.81),
                              berth: .init(981, 673, hatch: (0.44, 0.24), socket: (0.75, 0.6)))
            ),
            ShipHullDefinition(
                id: .init(rawValue: "hull.massif"), displayName: "Massif", builder: .caldera,
                role: "Deep-space ore hauler", description: "Built for refinery orders from Ceres and Callisto. Three bulk bins and a small general hold. Economy only.",
                hold: 240, tank: 220, price: 42_000, dealers: [ceres, callisto], bay: CargoBay(ore, capacity: 216),
                burns: [.economy], dryMass: 340, driveRating: 271, coastBias: 1,
                design: .init(plating: .industrial, mount: .init(0.21, 0.49, 0.18),
                              utilityMount: .init(0.68, 0.68, 0.155),
                              berth: .init(1190, 685, hatch: (0.79, 0.44), socket: (0.812, 0.62)),
                              rig: .oreBins, landed: AssetManifest.massifLanded.rawValue)
            )
        ]
    }

    var services: [StarlinerService] {
        [
            StarlinerService(mercury, venus, every: 30, fare: 85),
            StarlinerService(venus, earth, every: 30, fare: 90),
            StarlinerService(earth, mars, every: 45, fare: 120),
            StarlinerService(mars, ceres, every: 60, fare: 150),
            StarlinerService(earth, ceres, every: 90, fare: 165),
            StarlinerService(ceres, callisto, every: 90, fare: 230),
        ]
    }

    var orders: [FreightLane] {
        [
            FreightLane("Gateway depot", id: "gateway-depot", from: mars, to: earth, cargo: cells, quantity: 36, reserve: 145,
                        payment: 2_750, days: 870, earlyDays: 450, earlyBonus: 230, priorityDays: 320, priorityBonus: 550),
            FreightLane("Arcadia canteens", id: "arcadia-canteens", from: earth, to: mars, cargo: food, quantity: 12, reserve: 120,
                        payment: 2_620, days: 820, earlyDays: 450, earlyBonus: 280, priorityDays: 330, priorityBonus: 620),
            // A light return shipment still clears the high-cost Mercury
            // departure when a full pallet would put a packet out of range.
            FreightLane("Foundry manifests", id: "foundry-manifests", from: mercury, to: venus, cargo: mail, quantity: 4, reserve: 86,
                        payment: 2_275, days: 330, earlyDays: 170, earlyBonus: 90, priorityDays: 125, priorityBonus: 190),
            FreightLane("Cloud post", id: "cloud-post", from: earth, to: venus, cargo: mail, quantity: 12, reserve: 90,
                        payment: 1_880, days: 295, earlyDays: 205, earlyBonus: 550, priorityDays: 138, priorityBonus: 1_080, requires: [.secureMail]),
            FreightLane("Lunar express", id: "lunar-express", from: venus, to: earth, cargo: mail, quantity: 12, reserve: 108,
                        payment: 2_150, days: 360, earlyDays: 225, earlyBonus: 500, priorityDays: 154, priorityBonus: 950, requires: [.secureMail]),
            FreightLane("Arcadia dispatches", id: "arcadia-dispatches", from: earth, to: mars, cargo: mail, quantity: 14, reserve: 90,
                        payment: 2_600, days: 490, earlyDays: 342, earlyBonus: 650, priorityDays: 235, priorityBonus: 1_450, requires: [.secureMail]),
            FreightLane("Diplomatic pouch", id: "diplomatic-pouch", from: mars, to: earth, cargo: mail, quantity: 10, reserve: 108,
                        payment: 2_080, days: 460, earlyDays: 310, earlyBonus: 600, priorityDays: 240, priorityBonus: 1_200, requires: [.secureMail]),
            FreightLane("Fresh greens", id: "fresh-greens", from: venus, to: mercury, cargo: food, quantity: 9, reserve: 120,
                        payment: 2_600, days: 205, earlyDays: 134, earlyBonus: 445, priorityDays: 90, priorityBonus: 850, requires: [.refrigeration]),
            FreightLane("Aerostat fruit", id: "aerostat-fruit", from: venus, to: earth, cargo: food, quantity: 8, reserve: 236,
                        payment: 2_550, days: 350, earlyDays: 230, earlyBonus: 475, priorityDays: 160, priorityBonus: 945, requires: [.refrigeration]),
            FreightLane("Icebox delivery", id: "icebox-delivery", from: earth, to: mars, cargo: food, quantity: 9, reserve: 135,
                        payment: 2_945, days: 515, earlyDays: 400, earlyBonus: 550, priorityDays: 285, priorityBonus: 1_025, requires: [.refrigeration]),
            FreightLane("Lift overhaul", id: "lift-overhaul", from: earth, to: venus, cargo: machinery, quantity: 16, reserve: 105,
                        payment: 6_200, days: 550, earlyDays: 300, earlyBonus: 570, priorityDays: 185, priorityBonus: 1_050),
            FreightLane("Dome irrigation", id: "dome-irrigation", from: venus, to: earth, cargo: water, quantity: 36, reserve: 145,
                        payment: 3_970, days: 650, earlyDays: 350, earlyBonus: 515, priorityDays: 250, priorityBonus: 1_120),
            FreightLane("Foundry relocation", id: "foundry-relocation", from: mercury, to: venus, cargo: machinery, quantity: 24, reserve: 123,
                        payment: 9_600, days: 460, earlyDays: 230, earlyBonus: 740, priorityDays: 160, priorityBonus: 1_370),
            FreightLane("Belt smelter", id: "belt-smelter", from: ceres, to: mars, cargo: ore, quantity: 90, reserve: 380,
                        payment: 4_800, days: 1_970, earlyDays: 1_500, earlyBonus: 580, priorityDays: 990, priorityBonus: 1_000),
            FreightLane("Jovian cell train", id: "jovian-cell-train", from: callisto, to: ceres, cargo: cells, quantity: 56, reserve: 170,
                        payment: 5_750, days: 4_300, earlyDays: 2_500, earlyBonus: 950, priorityDays: 1_940, priorityBonus: 1_650, requires: [.bulkCells]),
            FreightLane("Outer grid supply", id: "outer-grid-supply", from: callisto, to: mars, cargo: cells, quantity: 60, reserve: 225,
                        payment: 6_450, days: 3_700, earlyDays: 2_350, earlyBonus: 950, priorityDays: 1_750, priorityBonus: 1_770, requires: [.bulkCells]),
            FreightLane("Arcadia refineries", id: "arcadia-refineries", from: ceres, to: mars, cargo: ore, quantity: 216, reserve: 540,
                        payment: 12_960, days: 2_200, earlyDays: 1_640, earlyBonus: 1_250, priorityDays: 1_130, priorityBonus: 2_450),
            FreightLane("Lunar drydocks", id: "lunar-drydocks", from: ceres, to: earth, cargo: ore, quantity: 240, reserve: 550,
                        payment: 15_650, days: 2_150, earlyDays: 1_500, earlyBonus: 1_520, priorityDays: 1_030, priorityBonus: 2_650),
            FreightLane("Jovian ore convoy", id: "jovian-ore-convoy", from: callisto, to: mars, cargo: ore, quantity: 230, reserve: 555,
                        payment: 16_270, days: 4_800, earlyDays: 3_200, earlyBonus: 1_250, priorityDays: 2_200, priorityBonus: 2_600),
        ]
    }
}
