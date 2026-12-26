import Foundation
import GameCore

extension ShippingNetwork {
    func registry(projects: [StationProject]) -> MerchantRegistry {
        MerchantRegistry(
            homes: [earth, mars, ceres, venus, mercury, callisto, vesta],
            earth: earth, ceres: ceres, venus: venus, mail: mail,
            postcardPrompt: .gardens, milestones: milestones + letters + projects.flatMap(\.milestones) + builderMilestones,
            commissions: [
                .init(.vale, sender: "Imani Vale", unlockedBy: .vale, limit: 3, lanes: [
                    FreightLane("Vale’s packet run", id: "vale-packet-run", from: ceres, to: mars, cargo: water, quantity: 6,
                                payment: 990, days: 125, earlyDays: 40, earlyBonus: 125, priorityDays: 29, priorityBonus: 230),
                    FreightLane("Vale’s water share", id: "vale-water-share", from: ceres, to: mars, cargo: water, quantity: 10,
                                payment: 1_410, days: 145, earlyDays: 90, earlyBonus: 150, priorityDays: 67, priorityBonus: 330),
                    FreightLane("Vale’s full allocation", id: "vale-full-allocation", from: ceres, to: mars, cargo: water, quantity: 20,
                                payment: 2_540, days: 198, earlyDays: 117, earlyBonus: 250, priorityDays: 96, priorityBonus: 450),
                ]),
                .init(.finch, sender: "Elara Finch", unlockedBy: .finch, lanes: [
                    FreightLane("Finch’s express", id: "finch-express", from: earth, to: mars, cargo: mail, quantity: 6,
                                payment: 1_650, days: 110, earlyDays: 44, earlyBonus: 380, priorityDays: 25, priorityBonus: 950),
                ]),
                .init(.rook, sender: "Cassian Rook", unlockedBy: .rook, lanes: [
                    FreightLane("Rook’s priority spares", id: "rook-priority-spares", from: mars, to: ceres, cargo: machinery, quantity: 4,
                                payment: 2_490, days: 163, earlyDays: 91, earlyBonus: 230, priorityDays: 69, priorityBonus: 510),
                ]),
                .init(.family, sender: "Family dispatch", unlockedBy: .family, lanes: [
                    // A small overflow load, available from whichever of the
                    // six counters the young captain reaches with a free hold.
                    relief(ceres, earth, water, 7, 1_650, 149),
                    relief(mars, earth, cells, 10, 1_430, 112),
                    relief(earth, mars, food, 5, 1_390, 120),
                    relief(venus, earth, water, 8, 1_080, 99),
                    relief(mercury, venus, machinery, 3, 2_030, 93),
                    relief(callisto, ceres, cells, 12, 2_150, 208),
                ]),
            ] + projects.flatMap { $0.stages.map(\.job) } + builderCommissions,
            builders: builderRelationships
        )
    }

    private func relief(_ from: StationID, _ to: StationID, _ item: CommodityID,
                        _ quantity: Int, _ pay: Int, _ days: Int) -> FreightLane {
        FreightLane("Family overflow", id: .init(rawValue: "family.overflow.\(from.rawValue)"), from: from, to: to, cargo: item, quantity: quantity,
                    payment: pay, days: days, earlyDays: days * 4 / 5, earlyBonus: 110,
                    priorityDays: days * 3 / 5, priorityBonus: 230)
    }
}

public extension CaptainPortrait {
    var art: AssetID { AssetID(rawValue: "character.captain." + rawValue) }

    var description: String {
        switch self {
        case .m1: "Young man with short curls and an orange jacket"
        case .m2: "Smiling young man with dark waves and an olive jacket"
        case .m3: "Man with sandy hair, stubble and a blue jacket"
        case .m4: "Man with a beard, ear implant and yellow jacket"
        case .m5: "Older man with silver hair and a red jacket"
        case .f1: "Young woman with a dark bob and orange jacket"
        case .f2: "Young woman with copper curls and freckles"
        case .f3: "Woman with tied-back hair and a gold jacket"
        case .f4: "Woman with dark curls, gold earrings and a green jacket"
        case .f5: "Older woman with a silver braid and a red jacket"
        }
    }
}
