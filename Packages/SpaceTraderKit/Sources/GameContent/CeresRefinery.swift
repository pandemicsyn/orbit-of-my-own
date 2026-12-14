import GameCore

public extension FreightLaneID {
    static let northCutFrame: Self = "north-cut.frame"
    static let northCutVessels: Self = "north-cut.vessels"
    static let northCutTanks: Self = "north-cut.arcadia-tanks"
    static let northCutControls: Self = "north-cut.controls"
    static let lunarCellShuttle: Self = "north-cut.lunar-shuttle"
}

extension ShippingNetwork {
    /// Construction is one physical choice per stage. Either supplier can
    /// deliver the vessels, even if the captain flies a different ship home.
    var refinery: StationProject {
        let frame: CaptainCommission = "north-cut.frame"
        let stills: CaptainCommission = "north-cut.stills"
        let controls: CaptainCommission = "north-cut.controls"
        let invite: CaptainMoment = "north-cut.invitation"
        let raised: CaptainMoment = "north-cut.frame-raised"
        let installed: CaptainMoment = "north-cut.tanks-installed"
        let online: CaptainMoment = "north-cut.first-light"
        let sponsor = "Imani Vale"

        return StationProject(
            id: "ceres.north-cut", name: "North Cut Refinery", station: ceres,
            invitation: .init(invite, when: .deliveries(1, at: ceres), authorityAt: ceres, message: .init(
                sponsor, "The empty ledge above the tracks",
                "Watch the right wall next time the ore train comes through, {callsign}. We’ve got a permit to split ice into propellant there. Bring four crates of Machinery from Mars and my crew can start on the frame."
            )),
            stages: [
                .init("Raise the frame", job: .init(frame, sender: sponsor, unlockedBy: invite, lanes: [
                    FreightLane("North Cut · Frame jacks", id: .northCutFrame, from: mars, to: ceres,
                                cargo: machinery, quantity: 4, payment: 2_260, days: 1_900,
                                earlyDays: 1_030, earlyBonus: 190, priorityDays: 735, priorityBonus: 420),
                ]), report: .init(raised, when: .completed(frame), authorityAt: ceres, message: .init(
                    sponsor, "First steel at North Cut",
                    "We set the last anchor at shift change. Gateway has a pair of pressure vessels ready at Earth-Luna. Arcadia can ship a heavier kit out of Mars. Bring either load and I’ll release the other."
                ))),
                .init("Fit the tanks", job: .init(stills, sender: sponsor, unlockedBy: raised, lanes: [
                    FreightLane("North Cut · Gateway vessels", id: .northCutVessels, from: earth, to: ceres,
                                cargo: machinery, quantity: 4, payment: 2_760, days: 1_870,
                                earlyDays: 1_120, earlyBonus: 250, priorityDays: 820, priorityBonus: 510),
                    FreightLane("North Cut · Arcadia tanks", id: .northCutTanks, from: mars, to: ceres,
                                cargo: machinery, quantity: 6, payment: 2_690, days: 1_980,
                                earlyDays: 1_070, earlyBonus: 185, priorityDays: 780, priorityBonus: 420),
                ]), report: .init(installed, when: .completed(stills), authorityAt: ceres, message: .init(
                    sponsor, "Both tanks held pressure",
                    "The night shift took bets on the first leak. Nobody won. The final control wafers are sealed in eight Mail Pods at Earth-Luna. I’ve put your name on the manifest."
                ))),
                .init("Start the line", job: .init(controls, sender: sponsor, unlockedBy: installed, lanes: [
                    FreightLane("North Cut · Control wafers", id: .northCutControls, from: earth, to: ceres,
                                cargo: mail, quantity: 8, payment: 2_440, days: 1_800,
                                earlyDays: 940, earlyBonus: 200, priorityDays: 705, priorityBonus: 470),
                ]), report: .init(online, when: .completed(controls), authorityAt: ceres, message: .init(
                    sponsor, "First light at North Cut",
                    "See the blue rings? That’s your work, {callsign}. The plant draws water from the same tanks we sell from. Earth-Luna will take eighteen cells at a time when their reserve runs low. Watch the shuttle rate against the price of water."
                ))),
            ],
            production: .init(input: water, output: cells, inputMilliPerDay: 100, outputPerInput: 2),
            export: FreightLane("Lunar cell shuttle", id: .lunarCellShuttle, from: ceres, to: earth, cargo: cells,
                                quantity: 18, reserve: 145, payment: 2_150, days: 1_710,
                                earlyDays: 890, earlyBonus: 185, priorityDays: 660, priorityBonus: 405)
        )
    }
}
