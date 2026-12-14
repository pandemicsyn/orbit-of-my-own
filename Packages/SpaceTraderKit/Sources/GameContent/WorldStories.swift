import GameCore

extension ShippingNetwork {
    var stories: [WorldStory] {
        localStories + mobileStories + systemStories + research
    }

    private var localStories: [WorldStory] {
        [
            WorldStory(
                .conveyor, .station, "Ceres ice line at risk",
                "Imani Vale reports a split drive shaft under Belt Three. The mine expects it to hold until the next shutdown. A replacement from Mars cuts up to 120 days off the repair.",
                update: "Belt Three has stopped. The night shift is moving ice by cart while the fitters rebuild the drive. Water output is down and the mine is drawing spare parts from the exchange.",
                resolution: "Belt Three is turning again. The ice trains have the night shift back.",
                lead: 1_050, duration: 180, recovery: 90,
                impacts: [.init(ceres, water, supply: -220), .init(ceres, machinery, demand: 95)],
                orders: [.init("Belt Three spares", id: .beltThreeSpares, mars, ceres, machinery, 4, pay: 2_150, bonus: 420, repairDays: 120)]
            ),
            WorldStory(
                .dust, .planet, "Dust season on Mars",
                "Arcadia’s greenhouse crews expect two transfer windows of poor light. Cassian Rook has opened the emergency canteens to every surface settlement.",
                update: "Dust has covered the greenhouse roofs. Arcadia’s canteens are buying food for the surface settlements until the farms can bring in another crop.",
                resolution: "Sunlight is back over the greenhouses. Arcadia has stood down its food reserve.",
                lead: 1_420, duration: 600, recovery: 240,
                impacts: [.init(mars, food, demand: 160)],
                orders: [.init("Arcadia relief", id: "wire.arcadia-relief", earth, mars, food, 6, pay: 1_690, bonus: 480, below: 95, repairDays: 150)]
            ),
            WorldStory(
                .lift, .region, "Venus cloud lift stalls",
                "Amara Sol has grounded the produce gondolas. Machinery will get the lift moving up to 280 days sooner. Sera Kade is looking to Earth for Mercury’s next meal.",
                update: "The gondolas are tied off above the cloud deck. Venus is buying machinery, and Mercury’s kitchens have only their reserves until the next shipment from Earth.",
                resolution: "The freight gondolas have passed inspection. Fresh produce is moving to Helios again.",
                lead: 240, duration: 540, recovery: 165,
                impacts: [.init(venus, food, supply: -210), .init(venus, machinery, demand: 110),
                          .init(mercury, food, demand: 125, delay: 65)],
                orders: [.init("Cloud lift motors", id: "wire.cloud-lift-motors", mercury, venus, machinery, 4, pay: 2_340, bonus: 395, repairDays: 280),
                         .init("Helios pantry", id: "wire.helios-pantry", earth, mercury, food, 7, pay: 2_220, bonus: 490, below: 74)]
            ),
            WorldStory(
                .ice, .planet, "Blue ice on Callisto",
                "A survey crawler has opened a clean seam beneath the old landing field. Jun Okafor is releasing ice to the docks and buying cutters for a second shift.",
                update: "The first ice train has reached Callisto. The co-op is cutting prices on water while it looks for enough machinery to double the cutting shift.",
                resolution: "The easy ice is gone. The co-op is back to its regular cutting schedule.",
                lead: 950, duration: 1_280, recovery: 325,
                impacts: [.init(callisto, water, supply: 155, batch: 32), .init(callisto, machinery, demand: 80)],
                orders: [.init("Ice field cutters", id: "wire.ice-field-cutters", ceres, callisto, machinery, 4, pay: 3_060, bonus: 660)]
            ),
            WorldStory(
                .yard, .station, "A new ring for Luna",
                "The Gateway has voted to double its drydock space. Orbital yards need iron for the trusses. Their tool shops are selling spare machinery to pay for it.",
                update: "The first trusses are in place over Luna. The drydock crews are buying iron as fast as it arrives and auctioning their spare machine tools.",
                resolution: "Elara Finch has opened the last berth. The yard’s construction tenders are closed.",
                lead: 635, duration: 845, recovery: 210,
                impacts: [.init(earth, ore, demand: 250), .init(earth, machinery, supply: 125)],
                orders: [.init("Lunar ring trusses", id: "wire.lunar-ring-trusses", ceres, earth, ore, 38, pay: 3_650, bonus: 730)]
            ),
            WorldStory(
                .heat, .planet, "Helios loses coolant",
                "Mercury’s sunward radiators are venting steam. Helios is drawing water from the exchange to keep the foundries open. Tankers from Venus have priority.",
                update: "Helios is feeding drinking water into its cooling loop. Sera Kade has given incoming water tankers the sunward berths while the radiator crews work.",
                resolution: "The new fins are holding pressure. The foundries have disconnected the emergency water lines.",
                lead: 135, duration: 335, recovery: 110,
                impacts: [.init(mercury, water, demand: 220, batch: -9)],
                orders: [.init("Helios coolant", id: "wire.helios-coolant", venus, mercury, water, 12, pay: 1_950, bonus: 450, repairDays: 95)]
            ),
            WorldStory(
                .festival, .planet, "Venus in bloom",
                "The garden decks are opening for the lantern festival. Kitchen crews are buying local produce and visitors are sending pressed flowers home by packet.",
                update: "The lanterns are lit. Garden kitchens are buying produce by the crate and the packet offices are running short of pods for the flower mail.",
                resolution: "Lanterns are coming down across the aerostats. The last flower mail has left the exchange.",
                lead: 215, duration: 325, recovery: 110,
                impacts: [.init(venus, food, demand: 365), .init(venus, mail, demand: 145)],
                orders: [.init("Festival post", id: "wire.festival-post", earth, venus, mail, 11, pay: 1_650, bonus: 465)]
            )
        ]
    }

    private var mobileStories: [WorldStory] {
        let ports = [(mercury, "Helios"), (venus, "Venus"), (earth, "Gateway"), (mars, "Arcadia"),
                     (ceres, "Ceres"), (callisto, "Callisto")]
        var stories: [WorldStory] = []
        for (port, name) in ports {
            if port != venus {
                stories.append(WorldStory(
                    .strike, .station, "\(name) dock strike",
                    "Crane crews have voted to walk out over double shifts. Outside carriers and new outbound ore and machinery jobs stop during the strike. Open contracts, spot trades and Starliners continue.",
                    update: "Crane operators have walked out. Outside carriers have stopped moving ore and machinery. No new heavy jobs will post here until the crews return. Existing orders, spot trades and Starliners remain open.",
                    resolution: "The union has won a shorter rotation. Cranes are moving again and heavy contracts can post on the next board.",
                    lead: 115, duration: 375, recovery: 105,
                    impacts: [.init(port, ore, demand: 230), .init(port, machinery, demand: 100)]
                ))
            }
            stories.append(WorldStory(
                .convoy, .station, "Convoy diverts to \(name)",
                "Food stocks fell below seven tenths of target. The relief co-op picked the leanest pantry on the network for a diversion. Incoming pallets will undercut local bids.",
                update: "The relief ships are unloading fresh provisions. The first refrigerated holds take 45 days to empty. Food buyers are cutting their bids as pallets reach the exchange.",
                resolution: "The last refrigerated hold is empty. Regular carriers have the route again.",
                lead: 125, duration: 180, recovery: 100,
                impacts: [.init(port, food, supply: 120, batch: 66)]
            ))
            if [ceres, callisto, mars].contains(port) {
                let source = port == callisto ? ceres : earth
                let far = port == callisto
                stories.append(WorldStory(
                    .migration, .station, "New settlers at \(name)",
                    "A Starliner charter is bringing the first families to a new habitat. Builders need water to fill the tanks and food until the first crop comes in.",
                    update: "The charter has docked. Until the first crop comes in, families in the new habitat need water for the tanks and food for the communal kitchens.",
                    resolution: "The habitat’s first harvest is in. Its residents have joined the regular freight pool.",
                    lead: far ? 1_250 : 550, duration: far ? 1_300 : 745, recovery: 190,
                    impacts: [.init(port, food, demand: 120), .init(port, water, demand: 180)],
                    orders: [.init("Settlement stores", id: .init(rawValue: "wire.settlement-stores.\(port.rawValue)"), source, port, food, 6, pay: far ? 2_300 : 1_790, bonus: 450, below: 85)]
                ))
            }
        }
        return stories
    }

    private var systemStories: [WorldStory] {
        let ports = [mercury, venus, earth, mars, ceres, callisto]
        return [
            WorldStory(
                .storm, .system, "Solar flare watch",
                "A sunspot complex is turning toward the shipping lanes. Ports will bank propellant cells, starting with the exposed inner orbits. Reserves return to market as the alert clears. Pump prices and Starliners are protected.",
                update: "The observatory has confirmed a flare. Inner ports are drawing on the cell market first. The bars show the size of each reserve call. Tank fuel and Starliner service remain protected.",
                resolution: "The solar observatory has sounded the all-clear. Ports have released their emergency cells.",
                lead: 440, duration: 475, recovery: 215,
                impacts: ports.map { .init($0, cells) },
                orders: [.init("Gateway shield cells", id: "wire.gateway-shield-cells", mars, earth, cells, 18, pay: 1_880, bonus: 540),
                         .init("Aerostat power bank", id: "wire.aerostat-power-bank", mercury, venus, cells, 14, pay: 2_150, bonus: 400)]
            ),
            WorldStory(
                .relay, .system, "The Grand Relay",
                "The postmasters’ race is on. Collectors want a pod stamped at every stop, and sorting offices are pulling empties from the exchange as the relay moves outward.",
                update: "The first race packets are away. Sorting offices are buying empty mail pods in sequence from Mercury to Callisto. Each handoff pays its own bonus.",
                resolution: "Callisto has stamped the final pod. The postmasters have declared the course closed.",
                lead: 330, duration: 660, recovery: 165,
                impacts: ports.enumerated().map { .init($1, mail, demand: 105, delay: $0 * 67) },
                orders: [.init("Relay first leg", id: "wire.relay-first-leg", mercury, venus, mail, 7, pay: 2_280, bonus: 420),
                         .init("Relay handoff", id: "wire.relay-handoff", venus, earth, mail, 10, pay: 1_910, bonus: 490),
                         .init("Relay sprint", id: "wire.relay-sprint", earth, mars, mail, 12, pay: 2_080, bonus: 560)]
            ),
            WorldStory(
                .scrap, .system, "Salvage dividend",
                "All six exchanges have agreed to grade retired hulls as iron ore. Breakers will sell their first cut in the outer ports. Expect cheaper ore as the scrap reaches the inner yards.",
                update: "The salvage crews have opened the first hulls. Iron is reaching the outer exchanges first and moving inward. Check the local release date before loading ore.",
                resolution: "The last retired hull has cleared the breakers. Ore buyers are looking to the mines again.",
                lead: 300, duration: 710, recovery: 180,
                impacts: ports.reversed().enumerated().map { .init($1, ore, supply: 260, batch: 140, delay: $0 * 74) }
            )
        ]
    }

    private var research: [WorldStory] {
        [
            WorldStory(
                .printer, .planet, "Venus prints its own parts",
                "A ceramic nozzle has survived a full turbine run. Aerostat workshops are flooding the exchange with cheap machinery. The first batch lands over 45 days.",
                update: "Aerostat’s turbine line is running. The workshops are filling local orders from printed stock and selling the surplus through the machinery exchange.",
                resolution: "The launch run has sold through. The workshops are accepting custom orders again.",
                lead: 95, duration: 475, recovery: 160,
                impacts: [.init(venus, machinery, supply: 235, batch: 95)]
            ),
            WorldStory(
                .foundry, .region, "Helios cracks lattice casting",
                "Mercury can cast a drive ring in a single pour. Competing foundries on Mercury and Earth are buying machine tools faster than shops can make them. The first buying rush lasts 45 days.",
                update: "The first single-pour rings have passed inspection. Mercury’s yards are buying every machine tool they can find. Earth-Luna’s conversion orders follow 65 days later.",
                resolution: "The conversion rush is over. Both foundry districts are selling surplus tooling again.",
                lead: 135, duration: 505, recovery: 195,
                impacts: [.init(mercury, machinery, demand: 325, batch: -108),
                          .init(earth, machinery, demand: 275, batch: -95, delay: 65)]
            ),
            WorldStory(
                .orchard, .region, "First harvest in orbit",
                "A dwarf citrus variety is fruiting in low gravity. The first crop will fill cold stores across the outer settlements in 45 days. Food importers are cutting bids.",
                update: "Fresh oranges are leaving the orbital greenhouses. Ceres receives the first harvest and Callisto follows 90 days later. Provisions buyers are giving up their import slots.",
                resolution: "The orchards are between crops. The frontier is buying provisions again.",
                lead: 225, duration: 770, recovery: 205,
                impacts: [.init(ceres, food, supply: 295, batch: 105),
                          .init(callisto, food, supply: 270, batch: 86, delay: 90)]
            )
        ]
    }
}
