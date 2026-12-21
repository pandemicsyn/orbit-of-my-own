@testable import GameCore
import Testing

/// An independent reading of a posting's pay, written out here so a test
/// never checks pay with the code that sets it: the raw catalog base, then
/// the trade premiums and the market change, each its own percent of the
/// freight portion (base less any guest fare), truncated toward zero.
struct PostedPay: Equatable, CustomStringConvertible {
    let base: Int
    let premium: Int
    let market: Int
    var total: Int { base + premium + market }
    var description: String { "\(base) base \(premium >= 0 ? "+" : "")\(premium) premium \(market >= 0 ? "+" : "")\(market) market = \(total)" }

    init(base: Int, fare: Int = 0, premiumPercent: Int = 0, marketPercent: Int) {
        let freight = base - fare
        self.base = base
        // Swift integer division truncates toward zero, as posted pay does.
        premium = freight * premiumPercent / 100
        market = freight * marketPercent / 100
    }

    /// What `offer` must pay for `base`: its own premiums and market percent.
    init(_ offer: FreightOffer, base: Int) {
        self.init(base: base, fare: offer.lane.passenger?.fare ?? 0,
                  premiumPercent: offer.premiums.reduce(0) { $0 + $1.percent },
                  marketPercent: offer.demand?.percent ?? 0)
    }
}

/// A job re-posted after a catalog change: the same posting and market,
/// on the new raw base. Checks the raw bases, the market component and the
/// total against the oracle, and returns the old and new readings.
@discardableResult
func expectRepost(_ old: FreightOffer, _ new: FreightOffer, catalogWas: Int, catalogIs: Int,
                  sourceLocation: SourceLocation = #_sourceLocation) -> (old: PostedPay, new: PostedPay) {
    let before = PostedPay(old, base: catalogWas), after = PostedPay(new, base: catalogIs)
    #expect(old.basePayment == catalogWas && new.basePayment == catalogIs, sourceLocation: sourceLocation)
    #expect(new.id == old.id && new.lane.id == old.lane.id && new.demand == old.demand && new.premiums == old.premiums,
            "The same posting and market, re-priced only by the catalog", sourceLocation: sourceLocation)
    #expect(old.lane.payment == before.total && old.demandAdjustment == before.market && old.rateBonus == before.premium,
            "\(before)", sourceLocation: sourceLocation)
    #expect(new.lane.payment == after.total && new.demandAdjustment == after.market && new.rateBonus == after.premium,
            "\(after)", sourceLocation: sourceLocation)
    return (before, after)
}
