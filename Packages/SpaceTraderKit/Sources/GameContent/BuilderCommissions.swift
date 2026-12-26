import Foundation
import GameCore

public extension BuilderContact {
    /// Portrait keys match `character.builder.<key>` in the art catalog.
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
extension ShippingNetwork {
    var builderRelationships: [BuilderRelationship] {
        [
            BuilderRelationship(.kite, contact: .init(key: "kite", name: "Nia Sato", role: "Dispatch chief", office: earth),
                introduction: "Visit Earth-Luna Gateway after completing a delivery.", rungs: [
                    .init("Introduced", moment: .kiteIntroduction, commission: .kiteYardPost),
                    .init("Known", moment: .kiteKnown, commission: .kiteSprintSpares, yards: [mars]),
                    .init("Trusted", moment: BuilderPrivilege.mailRate.moment, commission: .kiteDispatch,
                          yards: [venus], privilege: .mailRate),
                ]),
            BuilderRelationship(.meridian, contact: .init(key: "meridian", name: "Bram Okeke", role: "Dealer", office: mars),
                introduction: "Complete two deliveries to Mars Arcadia Exchange.", rungs: [
                    .init("Introduced", moment: .meridianIntroduction, commission: .meridianLotStores),
                    .init("Known", moment: .meridianKnown, commission: .meridianDemonstrators, yards: [vesta]),
                    .init("Trusted", moment: BuilderPrivilege.hullRate.moment, commission: .meridianAccount,
                          yards: [callisto], privilege: .hullRate),
                ]),
            BuilderRelationship(.caldera, contact: .init(key: "caldera", name: "Darya Volkov", role: "Rigging forewoman", office: mercury),
                introduction: "Visit Mercury Helios Forge, or complete three deliveries to one port.", rungs: [
                    .init("Introduced", moment: .calderaIntroduction, commission: .calderaTackle),
                    .init("Known", moment: .calderaKnown, commission: .calderaCastings, yards: [earth]),
                    .init("Trusted", moment: BuilderPrivilege.partsRate.moment, commission: .calderaAccount,
                          yards: [vesta], privilege: .partsRate),
                ]),
            BuilderRelationship(.pelagic, contact: .init(key: "pelagic", name: "Sol Almeida", role: "Thermal engineer", office: venus),
                introduction: "Visit Venus Aerostat Exchange or Callisto Freeport.", rungs: [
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
                                 "Three spares runs, no claims. You’re on our courier list: 15% more base pay on regular mail from any desk that posts it after today. Venus will fit our parts for you too. The standing dispatch is yours, {callsign}.")),
            .init(.meridianIntroduction, when: .deliveries(2, at: mars), authorityAt: mars,
                  message: .init("Bram Okeke · Meridian Freight", "A dealer who remembers manifests",
                                 "Captain {callsign}, Bram Okeke at the Arcadia lot. Twice now you’ve docked with a clean manifest. I need stores for delivery day, two loads. Look for Meridian lot stores in Jobs.")),
            .init(.meridianKnown, when: .completed(.meridianLotStores), authorityAt: mars,
                  message: .init("Bram Okeke · Meridian Freight", "Our agent at Vesta",
                                 "The lot is stocked and the buyers were fed. Our agent at Vesta will fit a Stacker or Relay on any Meridian hull you bring in. I have three demonstrator kits that need to reach our other yards.")),
            .init(BuilderPrivilege.hullRate.moment, when: .completed(.meridianDemonstrators), authorityAt: mars,
                  message: .init("Bram Okeke · Meridian Freight", "Dealer rate on file",
                                 "Every kit arrived ready to show. I’ve put your license on the dealer list: 5% off any new Meridian ship. Callisto Freeport fits our parts for you now, and the dealer account has regular loads.")),
            .init(.calderaIntroduction, when: .any([.visited(mercury), .deliveries(3, at: nil)]), authorityAt: mercury,
                  message: .init("Darya Volkov · Caldera Heavy Industries", "Tackle for the rigging crews",
                                 "{callsign}. Darya Volkov, rigging at Helios Forge. The crews have seen your ship tie up. I need rigging tackle moved before the next lift. Two loads. Look for Caldera rigging tackle.")),
            .init(.calderaKnown, when: .completed(.calderaTackle), authorityAt: mercury,
                  message: .init("Darya Volkov · Caldera Heavy Industries", "Drydock clearance",
                                 "Nothing dropped, nothing bent. Earth-Luna drydock will fit Forge and Saddle on your Caldera hulls. The foundry needs test castings from the ore yards. Three loads.")),
            .init(BuilderPrivilege.partsRate.moment, when: .completed(.calderaCastings), authorityAt: mercury,
                  message: .init("Darya Volkov · Caldera Heavy Industries", "Shop rate",
                                 "The castings passed. The crews have put you on the shop rate: 20% off new builder parts and utility fittings. Vesta’s works will fit our parts too. Ask for the yard account when you need work.")),
            .init(.pelagicIntroduction, when: .any([.visited(venus), .visited(callisto)]), authorityAt: venus,
                  message: .init("Sol Almeida · Pelagic Orbital", "Heat is a cargo too",
                                 "{callsign}, Sol Almeida, thermal bench at the Venus yard. I’m calibrating a cryo loop and need cold water from outside the inner worlds. Two loads. Look for Pelagic coolant samples.")),
            .init(.pelagicKnown, when: .completed(.pelagicSamples), authorityAt: venus,
                  message: .init("Sol Almeida · Pelagic Orbital", "A bench at Mining One",
                                 "Both samples held their temperature. Mining One will now fit Rime and Hadal on your Pelagic hulls. The loop needs cells next. Three loads from any desk that has them.")),
            .init(.pelagicTrusted, when: .completed(.pelagicLoopCells), authorityAt: venus,
                  message: .init("Sol Almeida · Pelagic Orbital", "Bench access",
                                 "The loop is cold and stable. Arcadia will fit our parts on your Pelagic hulls, and I’ve opened a thermal account in your name. Bring whatever the bench needs.")),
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
                builderLane("Kite standing dispatch", "kite.dispatch.earth", earth, venus, mail, 6, 1_380, 80, 30, 190, 16, 380),
                builderLane("Kite standing dispatch", "kite.dispatch.venus", venus, earth, mail, 6, 1_320, 80, 30, 190, 16, 380),
                builderLane("Kite heavy dispatch", "kite.dispatch.heavy", earth, mars, mail, 12, 2_450, 110, 44, 260, 25, 520),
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
                builderLane("Meridian dealer account", "meridian.account.cells", mars, earth, cells, 14, 1_650, 160, 100, 200, 72, 400),
                builderLane("Meridian dealer account", "meridian.account.water", venus, earth, water, 10, 1_700, 165, 98, 210, 65, 420),
                builderLane("Meridian fleet spares", "meridian.account.spares", earth, mars, machinery, 8, 3_700, 160, 100, 330, 72, 640),
            ]),
            .init(.calderaTackle, sender: "Darya Volkov", unlockedBy: .calderaIntroduction, limit: 2, lanes: [
                builderLane("Caldera rigging tackle", "caldera.tackle.mars", mars, ceres, machinery, 2, 1_500, 220, 150, 200, 110, 380),
                builderLane("Caldera rigging tackle", "caldera.tackle.mercury", mercury, mars, machinery, 2, 1_600, 220, 150, 200, 110, 380),
            ]),
            .init(.calderaCastings, sender: "Darya Volkov", unlockedBy: .calderaKnown, limit: 3, lanes: [
                builderLane("Caldera test castings", "caldera.castings.ceres", ceres, mercury, ore, 14, 2_150, 330, 240, 240, 180, 470),
                builderLane("Caldera test castings", "caldera.castings.callisto", callisto, mars, ore, 16, 2_300, 400, 310, 250, 260, 480),
            ]),
            .init(.calderaAccount, sender: "Darya Volkov", unlockedBy: BuilderPrivilege.partsRate.moment, limit: 20, lanes: [
                builderLane("Caldera yard account", "caldera.account.venus", mercury, venus, machinery, 3, 2_400, 146, 84, 230, 59, 460),
                builderLane("Caldera yard account", "caldera.account.cells", mercury, mars, cells, 16, 1_500, 220, 150, 170, 110, 340),
                builderLane("Caldera heavy rigging", "caldera.account.rigging", mars, ceres, machinery, 8, 3_300, 240, 150, 320, 106, 620),
            ]),
            .init(.pelagicSamples, sender: "Sol Almeida", unlockedBy: .pelagicIntroduction, limit: 2, lanes: [
                builderLane("Pelagic coolant samples", "pelagic.samples.ceres", ceres, venus, water, 6, 1_450, 260, 180, 180, 140, 360),
                builderLane("Pelagic coolant samples", "pelagic.samples.callisto", callisto, venus, water, 6, 1_750, 400, 300, 200, 250, 400),
            ]),
            .init(.pelagicLoopCells, sender: "Sol Almeida", unlockedBy: .pelagicKnown, limit: 3, lanes: [
                builderLane("Pelagic loop cells", "pelagic.cells.mercury", mercury, venus, cells, 12, 1_350, 146, 84, 150, 59, 300),
                builderLane("Pelagic loop cells", "pelagic.cells.callisto", callisto, venus, cells, 12, 2_350, 400, 300, 240, 250, 470),
            ]),
            .init(.pelagicAccount, sender: "Sol Almeida", unlockedBy: .pelagicTrusted, limit: 20, lanes: [
                builderLane("Pelagic thermal account", "pelagic.account.mercury", venus, mercury, water, 8, 1_350, 100, 45, 170, 25, 340),
                builderLane("Pelagic thermal account", "pelagic.account.ceres", callisto, ceres, cells, 14, 1_900, 280, 193, 220, 160, 440),
                builderLane("Pelagic bench supply", "pelagic.account.bench", callisto, venus, cells, 24, 3_000, 400, 300, 300, 250, 580),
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
