import GameCore

public extension ShipHullID {
    static let cicada = Self(rawValue: "hull.cicada")
    static let pipit = Self(rawValue: "hull.pipit")
    static let petrel = Self(rawValue: "hull.petrel")
    static let yoke = Self(rawValue: "hull.yoke")
}

public extension FreightLaneID {
    static let reliefEngineer: Self = "cabin.relief-engineer"
    static let gardenPassage: Self = "cabin.garden-passage"
    static let tugHandover: Self = "cabin.tug-handover"
    static let lunarWatch: Self = "cabin.lunar-watch"
}

extension ShippingNetwork {
    var starts: [CaptainOrigin: CareerStart] {
        let packet = CareerStart(.pipit, fuel: 70, dispatch: .reliefEngineer)
        let freight = CareerStart(.cicada, fuel: 68, dispatch: .arcadiaCoolant)
        return [
            .ownName: packet, .courier: packet,
            .offWatch: CareerStart(.petrel, fuel: 96, dispatch: .gardenPassage),
            .beltRat: freight, .dockworker: freight, .corporate: freight
        ]
    }

    /// Each passenger travels with a consignment to the same port. The
    /// warehouse reserves only the freight. The ship supplies the cabin.
    var cabinAndLiftJobs: [FreightLane] {
        [
            FreightLane("The deep intake", id: "cabin.deep-intake", from: titan, to: callisto, cargo: cells,
                        quantity: 8, reserve: 208, payment: 1_735, days: 221, earlyDays: 87, earlyBonus: 285,
                        priorityDays: 49, priorityBonus: 495, passenger: .init(
                            .julesOrtiz, fare: 655,
                            request: "The tug that laid our intake pipe is going back under the ice. I need a lift to Freeport with eight cells for her.",
                            arrival: "See the little red light blinking under that jetty? She’s already waiting for us."
                        )),
            FreightLane("Weather glass", id: "cabin.weather-glass", from: neptune, to: titan, cargo: mail,
                        quantity: 5, reserve: 109, payment: 1_860, days: 224, earlyDays: 99, earlyBonus: 265,
                        priorityDays: 58, priorityBonus: 510, passenger: .init(
                            .miraSen, fare: 730,
                            request: "Five pods of recordings from the skimmer. Will you take me to Titan before the next lake crossing?",
                            arrival: "That first sharp turn in the wind is in every recording. Reva, listen to this."
                        )),
            FreightLane("Relief engineer", id: .reliefEngineer, from: ceres, to: mars, cargo: water,
                        quantity: 6, reserve: 138, payment: 1_040, days: 158, earlyDays: 40, earlyBonus: 125,
                        priorityDays: 30, priorityBonus: 270, passenger: .init(
                            .joIbarra, fare: 360,
                            request: "The liner gets in a shift too late. Can you take me and six drums of coolant to Arcadia?",
                            arrival: "They saved me a locker by the pump room. Thanks for getting me here."
                        )),
            FreightLane("Garden passage", id: .gardenPassage, from: ceres, to: venus, cargo: water,
                        quantity: 8, reserve: 176, payment: 1_660, days: 170, earlyDays: 50, earlyBonus: 240,
                        priorityDays: 31, priorityBonus: 390, passenger: .init(
                            .laleOkafor, fare: 610,
                            request: "I owe the aerostat eight drums for the new trees. There’s a terrace above the orchard I think you’d like.",
                            arrival: "Take the green lift to the top. You can see the whole orchard from there."
                        )),
            FreightLane("Lunar watch", id: .lunarWatch, from: ceres, to: earth, cargo: water,
                        quantity: 6, reserve: 156, payment: 1_330, days: 165, earlyDays: 42, earlyBonus: 190,
                        priorityDays: 29, priorityBonus: 345, passenger: .init(
                            .tessLin, fare: 475,
                            request: "My packet’s still at Gateway. Take me back with six drums for the dock and I’ll cover a private berth.",
                            arrival: "That green light on the far pier is my old girl. I can take it from here."
                        )),
            FreightLane("Tug handover", id: .tugHandover, from: mars, to: earth, cargo: cells,
                        quantity: 12, reserve: 137, payment: 1_190, days: 121, earlyDays: 35, earlyBonus: 125,
                        priorityDays: 22, priorityBonus: 235, passenger: .init(
                            .julesOrtiz, fare: 290,
                            request: "The tug needs fresh cells and a new pilot. I can do the second part.",
                            arrival: "See the little red boat under the gantry? That’s my next command."
                        )),
            FreightLane("First rehearsal", id: "cabin.rehearsal", from: earth, to: mars, cargo: food,
                        quantity: 4, reserve: 130, payment: 950, days: 134, earlyDays: 35, earlyBonus: 155,
                        priorityDays: 24, priorityBonus: 315, passenger: .init(
                            .soraNadir, fare: 380,
                            request: "My quartet is waiting on Mars. We promised to bring supper for the stage crew.",
                            arrival: "Two tickets at the door under your ship’s name. Bring a friend."
                        )),
            FreightLane("Cloud survey", id: "cabin.cloud-survey", from: venus, to: earth, cargo: mail,
                        quantity: 5, reserve: 102, payment: 990, days: 112, earlyDays: 26, earlyBonus: 120,
                        priorityDays: 18, priorityBonus: 235, passenger: .init(
                            .miraSen, fare: 320,
                            request: "Five pods of cloud records. The panel wants me in the room when they open them.",
                            arrival: "The first image came through. You can see our wake above the clouds."
                        )),
            FreightLane("Mirror crew", id: "cabin.mirror-crew", from: mercury, to: venus, cargo: machinery,
                        quantity: 2, reserve: 129, payment: 1_630, days: 95, earlyDays: 20, earlyBonus: 150,
                        priorityDays: 13, priorityBonus: 290, passenger: .init(
                            .devPark, fare: 655,
                            request: "The mirror motors have to go up together. I’m the one who knows which way round.",
                            arrival: "Give me a day and you’ll see both mirrors tracking from orbit."
                        )),
            FreightLane("Night shift home", id: "cabin.night-shift", from: callisto, to: ceres, cargo: cells,
                        quantity: 8, reserve: 155, payment: 1_890, days: 222, earlyDays: 55, earlyBonus: 310,
                        priorityDays: 37, priorityBonus: 610, passenger: .init(
                            .ariBell, fare: 790,
                            request: "My tour is up. I promised the rail crew a bank of fresh cells when I got home.",
                            arrival: "I’d forgotten how the floor shakes when the ore train comes through."
                        )),
            FreightLane("Lift inspection", id: "cabin.lift-inspection", from: earth, to: venus, cargo: machinery,
                        quantity: 2, reserve: 105, payment: 1_165, days: 103, earlyDays: 26, earlyBonus: 115,
                        priorityDays: 17, priorityBonus: 195, passenger: .init(
                            .inesBatra, fare: 340,
                            request: "The orchard lift stops a handspan below the floor. Two crates of shims and I can put that right.",
                            arrival: "My sister’s on the platform with a spirit level. She’s been waiting all week to prove me wrong."
                        )),
            FreightLane("First bake", id: "cabin.first-bake", from: venus, to: mercury, cargo: food,
                        quantity: 4, reserve: 120, payment: 1_270, days: 90, earlyDays: 21, earlyBonus: 140,
                        priorityDays: 14, priorityBonus: 240, passenger: .init(
                            .rafiHaddad, fare: 475,
                            request: "Helios finally has a bread oven. Give me a bunk and room for four sacks of flour. I’ll mind the starter.",
                            arrival: "If you’re awake when the foundry changes shifts, follow your nose. I owe you a loaf."
                        )),
            FreightLane("Signal lamps", id: "cabin.signal-lamps", from: mars, to: ceres, cargo: machinery,
                        quantity: 2, reserve: 98, payment: 1_575, days: 172, earlyDays: 89, earlyBonus: 175,
                        priorityDays: 60, priorityBonus: 320, passenger: .init(
                            .kofiMensah, fare: 510,
                            request: "A whole bend of the ore line’s gone dark. I’ve got the relays in two crates. Can we go together?",
                            arrival: "See those three lights in a row? There should be four. Hand me my chalk."
                        )),
            FreightLane("Last collection", id: "cabin.last-collection", from: mercury, to: venus, cargo: mail,
                        quantity: 3, reserve: 86, payment: 1_560, days: 98, earlyDays: 42, earlyBonus: 130,
                        priorityDays: 29, priorityBonus: 205, passenger: .init(
                            .nellWard, fare: 720,
                            request: "Three sacks for the families who moved up to the clouds. The little blue bag stays with me.",
                            arrival: "That woman by the lift used to live above the post office. I’ve got a letter for her."
                        )),
            FreightLane("Assay samples", id: "cabin.assay-samples", from: callisto, to: mars, cargo: ore,
                        quantity: 6, reserve: 380, payment: 1_850, days: 221, earlyDays: 123, earlyBonus: 225,
                        priorityDays: 90, priorityBonus: 360, passenger: .init(
                            .ivoNovak, fare: 865,
                            request: "Six ore samples for the Arcadia lab. Please keep the seals on. I have to open them in front of the buyers.",
                            arrival: "See the green seam? Dad used to bring home stones just like these."
                        )),
            FreightLane("Pier recordings", id: "cabin.pier-recordings", from: earth, to: ceres, cargo: mail,
                        quantity: 4, reserve: 78, payment: 1_790, days: 175, earlyDays: 85, earlyBonus: 175,
                        priorityDays: 59, priorityBonus: 285, passenger: .init(
                            .emilVoss, fare: 895,
                            request: "Four mail pods of dock recordings for the Ceres archive. Any chance of a berth near the engines?",
                            arrival: "I caught the exact moment your drive cut out and the station took over. Want a copy?"
                        )),
            FreightLane("Arcadia pump skids", id: "lift.pump-skids", from: mars, to: ceres, cargo: machinery,
                        quantity: 16, reserve: 97, payment: 5_950, days: 210, earlyDays: 150, earlyBonus: 590,
                        priorityDays: 110, priorityBonus: 960, requires: [.externalLift]),
            FreightLane("Aerostat truss", id: "lift.aerostat-truss", from: mercury, to: venus, cargo: machinery,
                        quantity: 18, reserve: 130, payment: 7_470, days: 140, earlyDays: 81, earlyBonus: 480,
                        priorityDays: 65, priorityBonus: 960, requires: [.externalLift])
        ]
    }
}
