import Foundation
import GameCore

public extension BuilderContact {
    /// One portrait per contact. The app maps each key to its builder art.
    static let portraitKeys = ["kite", "meridian", "caldera", "pelagic"]
}

public extension CaptainMoment {
    static let kiteIntroduction: Self = "builder.kite.introduction"
    static let kiteKnown: Self = "builder.kite.known"
    static let meridianIntroduction: Self = "builder.meridian.introduction"
    static let meridianKnown: Self = "builder.meridian.known"
    static let calderaIntroduction: Self = "builder.caldera.introduction"
    static let calderaKnown: Self = "builder.caldera.known"
    static let pelagicIntroduction: Self = "builder.pelagic.introduction"
    static let pelagicKnown: Self = "builder.pelagic.known"
    static let pelagicTrusted: Self = "builder.pelagic.trusted"
}

public extension CaptainCommission {
    static let kiteYardPost: Self = "kite.yard-post"
    static let kiteSprintSpares: Self = "kite.sprint-spares"
    static let kiteDispatch: Self = "kite.standing-dispatch"
    static let meridianLotStores: Self = "meridian.lot-stores"
    static let meridianDemonstrators: Self = "meridian.demonstrators"
    static let meridianAccount: Self = "meridian.dealer-account"
    static let calderaTackle: Self = "caldera.rigging-tackle"
    static let calderaCastings: Self = "caldera.test-castings"
    static let calderaAccount: Self = "caldera.yard-account"
    static let pelagicSamples: Self = "pelagic.coolant-samples"
    static let pelagicLoopCells: Self = "pelagic.loop-cells"
    static let pelagicAccount: Self = "pelagic.thermal-account"
}

/// Each builder has a named contact and three rungs. An introduction
/// opens two short runs. Finishing them opens a parts counter at an extra
/// yard and three larger runs. Finishing those earns the builder's career
/// rate, a second yard and a standing account of twenty loads.
///
/// The work fits a starting Pipit, Cicada or Petrel. A standing account
/// adds one larger lot for a small freighter. Each relationship awards the
/// benefit an earlier license already carries, and never pays it twice.
/// The standing accounts deliver to buyers and cargo no public lane posts,
/// so twenty repeat loads never fill a shortfall a public run would use.
extension ShippingNetwork {
    var builderRelationships: [BuilderRelationship] {
        [
            BuilderRelationship(.kite, contact: .init(key: "kite", name: "Nia Sato", role: "Dispatch chief", office: earth),
                introduction: "Complete a delivery and visit Earth-Luna Gateway.", edition: .slipstream, rungs: [
                    .init("Introduced", moment: .kiteIntroduction, commission: .kiteYardPost),
                    .init("Known", moment: .kiteKnown, commission: .kiteSprintSpares, yards: [mars]),
                    .init("Trusted", moment: BuilderPrivilege.mailRate.moment, commission: .kiteDispatch,
                          yards: [venus], privilege: .mailRate),
                ]),
            BuilderRelationship(.meridian, contact: .init(key: "meridian", name: "Bram Okeke", role: "Dealer", office: mars),
                introduction: "Complete two deliveries to Mars Arcadia Exchange.", edition: .loadstar, rungs: [
                    .init("Introduced", moment: .meridianIntroduction, commission: .meridianLotStores),
                    .init("Known", moment: .meridianKnown, commission: .meridianDemonstrators, yards: [vesta]),
                    .init("Trusted", moment: BuilderPrivilege.hullRate.moment, commission: .meridianAccount,
                          yards: [callisto], privilege: .hullRate),
                ]),
            BuilderRelationship(.caldera, contact: .init(key: "caldera", name: "Darya Volkov", role: "Rigging forewoman", office: mercury),
                introduction: "Visit Mercury Helios Forge, or complete three deliveries to one port.", edition: .anvil, rungs: [
                    .init("Introduced", moment: .calderaIntroduction, commission: .calderaTackle),
                    .init("Known", moment: .calderaKnown, commission: .calderaCastings, yards: [earth]),
                    .init("Trusted", moment: BuilderPrivilege.partsRate.moment, commission: .calderaAccount,
                          yards: [vesta], privilege: .partsRate),
                ]),
            BuilderRelationship(.pelagic, contact: .init(key: "pelagic", name: "Sol Almeida", role: "Thermal engineer", office: venus),
                introduction: "Visit Venus Aerostat Exchange or Callisto Freeport.", edition: .thermocline, rungs: [
                    .init("Introduced", moment: .pelagicIntroduction, commission: .pelagicSamples),
                    .init("Known", moment: .pelagicKnown, commission: .pelagicLoopCells, yards: [ceres]),
                    .init("Trusted", moment: .pelagicTrusted, commission: .pelagicAccount, yards: [mars]),
                ]),
        ]
    }

    /// Listed in ladder order, after every prerequisite.
    var builderMilestones: [StoryMilestone] {
        [
            .init(.kiteIntroduction, when: .all([.visited(earth), .deliveries(1, at: nil)]), authorityAt: earth,
                  message: .init("Nia Sato · Kite Packet Works", "A place on the dispatch board",
                                 "{callsign}, Nia Sato, dispatch at the Kite yard. Our yard post needs a careful packet between Earth-Luna and Arcadia. Two clean runs and I’ll put your name on the spares list. Look for Kite yard post in Jobs.")),
            .init(.kiteKnown, when: .completed(.kiteYardPost), authorityAt: earth,
                  message: .init("Nia Sato · Kite Packet Works", "The Arcadia counter",
                                 "Both bags arrived sealed. The Arcadia counter will now sell you Dart drives and Longwing tanks for any Kite hull. Next I need sprint spares taken out to the Belt. Three loads.")),
            .init(BuilderPrivilege.mailRate.moment, when: .completed(.kiteSprintSpares), authorityAt: earth,
                  message: .init("Nia Sato · Kite Packet Works", "On the courier list",
                                 "Three spares runs, no claims. You’re on our courier list: 15% more base pay on regular mail posted from today. If an old courier rate already covers you, nothing changes. Venus will fit our parts too. The standing dispatch to Helios Forge is yours, {callsign}.")),
            .init(.meridianIntroduction, when: .deliveries(2, at: mars), authorityAt: mars,
                  message: .init("Bram Okeke · Meridian Freight", "A dealer who remembers manifests",
                                 "Captain {callsign}, Bram Okeke at the Arcadia lot. Twice now you’ve docked with a clean manifest. I need stores for delivery day, two loads. Look for Meridian lot stores in Jobs.")),
            .init(.meridianKnown, when: .completed(.meridianLotStores), authorityAt: mars,
                  message: .init("Bram Okeke · Meridian Freight", "Our agent at Vesta",
                                 "The lot is stocked and the buyers were fed. Our agent at Vesta will fit a Stacker or Relay on any Meridian hull you bring in. I have three demonstrator kits that need to reach our other yards.")),
            .init(BuilderPrivilege.hullRate.moment, when: .completed(.meridianDemonstrators), authorityAt: mars,
                  message: .init("Bram Okeke · Meridian Freight", "Dealer rate on file",
                                 "Every kit arrived ready to show. Your license is on the dealer list: 5% off any new Meridian ship. If you kept a staff rate, it stays as it is. Callisto Freeport fits our parts for you now, and the dealer account has regular loads.")),
            .init(.calderaIntroduction, when: .any([.visited(mercury), .deliveries(3, at: nil)]), authorityAt: mercury,
                  message: .init("Darya Volkov · Caldera Heavy Industries", "Tackle for the rigging crews",
                                 "{callsign}. Darya Volkov, rigging at Helios Forge. The crews have seen your ship tie up. I need rigging tackle moved before the next lift. Two loads. Look for Caldera rigging tackle.")),
            .init(.calderaKnown, when: .completed(.calderaTackle), authorityAt: mercury,
                  message: .init("Darya Volkov · Caldera Heavy Industries", "Drydock clearance",
                                 "Nothing dropped, nothing bent. Earth-Luna drydock will fit Forge and Saddle on your Caldera hulls. The foundry needs test castings from the ore yards. Three loads.")),
            .init(BuilderPrivilege.partsRate.moment, when: .completed(.calderaCastings), authorityAt: mercury,
                  message: .init("Darya Volkov · Caldera Heavy Industries", "Shop rate",
                                 "The castings passed. The crews have put you on the shop rate: 20% off new builder parts and utility fittings. If you already had it, it doesn’t double. Vesta’s works will fit our parts too. Ask for the yard account when you need work.")),
            .init(.pelagicIntroduction, when: .any([.visited(venus), .visited(callisto)]), authorityAt: venus,
                  message: .init("Sol Almeida · Pelagic Orbital", "Heat is a cargo too",
                                 "{callsign}, Sol Almeida, thermal bench at the Venus yard. I’m calibrating a cryo loop and need cold water from Ceres or Arcadia. Two loads. Look for Pelagic coolant samples.")),
            .init(.pelagicKnown, when: .completed(.pelagicSamples), authorityAt: venus,
                  message: .init("Sol Almeida · Pelagic Orbital", "A bench at Mining One",
                                 "Both samples held their temperature. Mining One will now fit Rime and Hadal on your Pelagic hulls. The loop needs cells next. Three loads from any desk that has them.")),
            .init(.pelagicTrusted, when: .completed(.pelagicLoopCells), authorityAt: venus,
                  message: .init("Sol Almeida · Pelagic Orbital", "Bench access",
                                 "The loop is cold and stable. Arcadia will fit our parts on your Pelagic hulls, and I’ve opened a thermal account in your name. Bring whatever the bench needs.")),
            .init(FactoryEdition.slipstream.invitation, when: .received(BuilderPrivilege.mailRate.moment), authorityAt: earth,
                  message: .init("Nia Sato", "Slipstream bag test",
                                 "The new dispatch sleeve has a telltale under each clasp. Take five sealed bags from Earth-Luna to Arcadia. Leave the tabs intact so our crew can count false releases after docking. While our yards are open, take this paid run in Jobs and claim one numbered finish under Shipbuilders.")),
            .init(FactoryEdition.loadstar.invitation, when: .received(BuilderPrivilege.hullRate.moment), authorityAt: mars,
                  message: .init("Bram Okeke", "Loadstar cradle test",
                                 "The slides in our new cargo cradle creep under thrust. Take three machinery cases from Arcadia to Mining One. The receiving crew will gauge the witness marks before they lift the cases out. While our yards are open, take this paid run in Jobs and claim one numbered finish under Shipbuilders.")),
            .init(FactoryEdition.anvil.invitation, when: .received(BuilderPrivilege.partsRate.moment), authorityAt: mercury,
                  message: .init("Darya Volkov", "Anvil sling test",
                                 "We stitched a second strain thread into our ore slings. Haul fourteen units of ore from Mining One to Arcadia. The lift crew there will cut both threads out for the tensile bench. While our yards are open, take this paid run in Jobs and claim one numbered finish under Shipbuilders.")),
            .init(FactoryEdition.thermocline.invitation, when: .received(.pelagicTrusted), authorityAt: venus,
                  message: .init("Sol Almeida", "Thermocline jacket test",
                                 "Our new tank jacket has a strip of melt beads along the seam. Take six units of water from Arcadia to Venus. I’ll read the strip at unloading to see where the heat got through. While our yards are open, take this paid run in Jobs and claim one numbered finish under Shipbuilders.")),
        ]
    }

    var builderCommissions: [CommissionDefinition] {
        [
            .init(.kiteYardPost, sender: "Nia Sato", unlockedBy: .kiteIntroduction, limit: 2, lanes: [
                builderLane("Kite yard post", "kite.yard-post.earth", earth, mars, mail, 5, 1_240, 110, 44, 170, 25, 340),
                builderLane("Kite yard post", "kite.yard-post.mars", mars, earth, mail, 5, 1_180, 110, 44, 170, 25, 340),
            ]),
            .init(.kiteSprintSpares, sender: "Nia Sato", unlockedBy: .kiteKnown, limit: 3, lanes: [
                builderLane("Kite sprint spares", "kite.sprint-spares.earth", earth, ceres, machinery, 3, 2_350, 250, 170, 260, 130, 520),
                builderLane("Kite sprint spares", "kite.sprint-spares.mars", mars, ceres, machinery, 3, 1_980, 200, 120, 230, 90, 460),
            ]),
            .init(.kiteDispatch, sender: "Nia Sato", unlockedBy: BuilderPrivilege.mailRate.moment, limit: 20, lanes: [
                builderLane("Kite standing dispatch", "kite.dispatch.earth", earth, mercury, mail, 6, 1_480, 150, 90, 200, 60, 400),
                builderLane("Kite standing dispatch", "kite.dispatch.venus", venus, mercury, mail, 6, 1_260, 116, 64, 190, 40, 380),
                builderLane("Kite heavy dispatch", "kite.dispatch.heavy", earth, mercury, mail, 12, 2_650, 150, 90, 270, 60, 540),
            ]),
            .init(.meridianLotStores, sender: "Bram Okeke", unlockedBy: .meridianIntroduction, limit: 2, lanes: [
                builderLane("Meridian lot stores", "meridian.lot-stores.earth", earth, mars, food, 4, 1_320, 150, 95, 170, 70, 330),
                builderLane("Meridian lot stores", "meridian.lot-stores.ceres", ceres, mars, water, 7, 1_180, 150, 90, 150, 67, 300),
            ]),
            .init(.meridianDemonstrators, sender: "Bram Okeke", unlockedBy: .meridianKnown, limit: 3, lanes: [
                builderLane("Meridian demonstrator kit", "meridian.demonstrators.venus", mars, venus, machinery, 3, 2_280, 250, 170, 240, 120, 480),
                builderLane("Meridian demonstrator kit", "meridian.demonstrators.earth", mars, earth, machinery, 3, 2_050, 160, 100, 220, 72, 440),
            ]),
            .init(.meridianAccount, sender: "Bram Okeke", unlockedBy: BuilderPrivilege.hullRate.moment, limit: 20, lanes: [
                builderLane("Meridian dealer account", "meridian.account.venus", venus, earth, machinery, 3, 1_950, 165, 98, 210, 65, 420),
                builderLane("Meridian hull plate", "meridian.account.plate", ceres, venus, ore, 14, 1_700, 260, 180, 200, 140, 400),
                builderLane("Meridian fleet spares", "meridian.account.spares", mars, earth, machinery, 8, 3_500, 160, 100, 320, 72, 620),
            ]),
            .init(.calderaTackle, sender: "Darya Volkov", unlockedBy: .calderaIntroduction, limit: 2, lanes: [
                builderLane("Caldera rigging tackle", "caldera.tackle.mars", mars, ceres, machinery, 2, 1_500, 220, 150, 200, 110, 380),
                builderLane("Caldera rigging tackle", "caldera.tackle.mercury", mercury, venus, machinery, 2, 1_300, 146, 84, 180, 59, 340),
            ]),
            .init(.calderaCastings, sender: "Darya Volkov", unlockedBy: .calderaKnown, limit: 3, lanes: [
                builderLane("Caldera test castings", "caldera.castings.ceres", ceres, mars, ore, 14, 1_650, 226, 150, 200, 106, 400),
                builderLane("Caldera test castings", "caldera.castings.callisto", callisto, mars, ore, 16, 2_300, 400, 310, 250, 260, 480),
            ]),
            .init(.calderaAccount, sender: "Darya Volkov", unlockedBy: BuilderPrivilege.partsRate.moment, limit: 20, lanes: [
                builderLane("Caldera yard account", "caldera.account.earth", earth, mercury, machinery, 3, 2_150, 150, 90, 220, 60, 420),
                builderLane("Caldera crane returns", "caldera.account.cranes", venus, mercury, machinery, 3, 1_750, 116, 64, 200, 40, 380),
                builderLane("Caldera heavy rigging", "caldera.account.rigging", earth, mercury, machinery, 8, 3_400, 150, 90, 320, 60, 620),
            ]),
            .init(.pelagicSamples, sender: "Sol Almeida", unlockedBy: .pelagicIntroduction, limit: 2, lanes: [
                builderLane("Pelagic coolant samples", "pelagic.samples.ceres", ceres, venus, water, 6, 1_450, 260, 180, 180, 140, 360),
                builderLane("Pelagic coolant samples", "pelagic.samples.mars", mars, venus, water, 6, 1_300, 250, 170, 170, 120, 340),
            ]),
            .init(.pelagicLoopCells, sender: "Sol Almeida", unlockedBy: .pelagicKnown, limit: 3, lanes: [
                builderLane("Pelagic loop cells", "pelagic.cells.mercury", mercury, venus, cells, 12, 1_350, 146, 84, 150, 59, 300),
                builderLane("Pelagic loop cells", "pelagic.cells.mars", mars, venus, cells, 12, 1_700, 250, 170, 200, 120, 400),
            ]),
            .init(.pelagicAccount, sender: "Sol Almeida", unlockedBy: .pelagicTrusted, limit: 20, lanes: [
                builderLane("Pelagic heat exchangers", "pelagic.account.exchangers", venus, mercury, machinery, 2, 1_450, 116, 64, 170, 40, 340),
                builderLane("Pelagic radiator billets", "pelagic.account.billets", ceres, venus, ore, 14, 1_750, 260, 180, 200, 140, 400),
                builderLane("Pelagic billet train", "pelagic.account.train", ceres, venus, ore, 22, 2_550, 260, 180, 260, 140, 500),
            ]),
            .init(FactoryEdition.slipstream.commission, sender: "Nia Sato", unlockedBy: FactoryEdition.slipstream.invitation, lanes: [
                builderLane("Slipstream bag test", "evaluation.slipstream.flight", earth, mars, mail, 5, 1_560, 145, 80, 180, 45, 360),
            ]),
            .init(FactoryEdition.loadstar.commission, sender: "Bram Okeke", unlockedBy: FactoryEdition.loadstar.invitation, lanes: [
                builderLane("Loadstar cradle test", "evaluation.loadstar.flight", mars, ceres, machinery, 3, 2_180, 230, 145, 240, 90, 480),
            ]),
            .init(FactoryEdition.anvil.commission, sender: "Darya Volkov", unlockedBy: FactoryEdition.anvil.invitation, lanes: [
                builderLane("Anvil sling test", "evaluation.anvil.flight", ceres, mars, ore, 14, 1_940, 226, 150, 200, 106, 400),
            ]),
            .init(FactoryEdition.thermocline.commission, sender: "Sol Almeida", unlockedBy: FactoryEdition.thermocline.invitation, lanes: [
                builderLane("Thermocline jacket test", "evaluation.thermocline.flight", mars, venus, water, 6, 1_720, 250, 170, 210, 120, 420),
            ]),
        ]
    }

    private func builderLane(_ name: String, _ id: FreightLaneID, _ from: StationID, _ to: StationID, _ cargo: CommodityID,
                          _ quantity: Int, _ payment: Int, _ days: Int, _ earlyDays: Int, _ earlyBonus: Int,
                          _ priorityDays: Int, _ priorityBonus: Int) -> FreightLane {
        FreightLane(name, id: id, from: from, to: to, cargo: cargo, quantity: quantity, payment: payment, days: days,
                    earlyDays: earlyDays, earlyBonus: earlyBonus, priorityDays: priorityDays, priorityBonus: priorityBonus)
    }
}
