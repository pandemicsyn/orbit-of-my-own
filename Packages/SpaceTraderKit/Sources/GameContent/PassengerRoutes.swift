import GameCore

extension ShippingNetwork {
    /// Each end has its own reason to travel. The first party can leave
    /// immediately, the second group clocks off on the following shift.
    var passengerNetwork: PassengerNetwork {
        var routes: [PassengerRoute] = []
        typealias Party = (String, String)
        func link(_ a: StationID, _ b: StationID, _ service: PassengerRoute.Service,
                  _ fare: Int, _ priority: Int, _ due: Int, outbound: Party, back: Party) {
            for (from, to, party) in [(a, b, outbound), (b, a, back)] {
                routes.append(.init(from: from, to: to, service: service, fare: fare,
                                    priorityDays: priority, journeyDays: due, purpose: party.0, shift: party.1))
            }
        }
        link(mercury, venus, .local, 525, 16, 64,
             outbound: ("Cloud deck reunion", "Foundry apprentices"), back: ("Solar observatory tour", "Mirror repair team"))
        link(mercury, mars, .longRange, 500, 17, 104,
             outbound: ("Arcadia home leave", "Tram inspectors"), back: ("Forge site visit", "Heat shield fitters"))
        link(venus, earth, .local, 410, 10, 68,
             outbound: ("Lunar recital", "Lift crew on leave"), back: ("Atmosphere survey", "Aerostat night shift"))
        link(venus, mars, .local, 440, 19, 82,
             outbound: ("Orchard exchange", "Irrigation crew"), back: ("Upper deck wedding", "Pressure welders"))
        link(earth, mars, .local, 450, 12, 82,
             outbound: ("New settlers", "Glasshouse botanists"), back: ("Graduation on Luna", "Orbital tug crew"))
        link(mars, ceres, .local, 505, 26, 96,
             outbound: ("Prospecting partners", "Lantern relief crew"), back: ("Habitat lottery winners", "Miners on shore leave"))
        link(earth, ceres, .local, 510, 25, 94,
             outbound: ("Small claims hearing", "Mill technicians"), back: ("Family on transfer", "Rail union delegates"))
        link(mercury, ceres, .longRange, 610, 23, 113,
             outbound: ("Ore survey", "Smelter contractors"), back: ("Crystal buyers", "Helios metallurgists"))
        link(earth, callisto, .longRange, 565, 27, 138,
             outbound: ("Jovian expedition", "Freeport relief pilots"), back: ("Home leave on Earth", "Tug school intake"))
        link(venus, callisto, .longRange, 585, 28, 138,
             outbound: ("Subsurface survey", "Ice lab rotation"), back: ("Cloud deck holiday", "Life support specialists"))
        link(ceres, callisto, .longRange, 500, 21, 147,
             outbound: ("Ice claims hearing", "Cutter crew"), back: ("Mine rescue training", "Refinery rotation"))
        link(mercury, callisto, .longRange, 670, 33, 143,
             outbound: ("Outer moons survey", "Seismic team"), back: ("Solar physics conference", "Coolant plant crew"))
        link(ceres, vesta, .local, 465, 24, 103,
             outbound: ("Gauge House apprentices", "Winch technicians"), back: ("Cutter inspection", "Mine fitters"))
        link(mars, vesta, .local, 470, 22, 97,
             outbound: ("Bearing trials", "Surveyors on rotation"), back: ("Arcadia certification", "Factory installers"))
        link(callisto, titan, .longRange, 620, 41, 156,
             outbound: ("Kraken Mare homecoming", "Intake divers"), back: ("Pump certification", "Plastics mill crew"))
        link(titan, neptune, .longRange, 810, 47, 178,
             outbound: ("Triton relief roster", "Skimmer pilots"), back: ("Shore leave at Stillwater", "Cold store mechanics"))
        link(callisto, neptune, .longRange, 780, 44, 175,
             outbound: ("Far Sound apprentices", "Filter fitters"), back: ("Jovian family visit", "Return flight instructors"))
        return PassengerNetwork(routes: routes, contacts: PassengerProfile.all.map {
            .init(id: $0.id, name: $0.name, role: $0.role)
        })
    }
}
