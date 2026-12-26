import GameCore
import Testing
@testable import EconomyReport

struct SpecialistCareerTests {
    @Test(arguments: [CareerTrack.express, .heavy])
    func firstPurchaseUsesPaidFlightsAndLeavesWorkingCash(_ track: CareerTrack) throws {
        var (game, opening) = try launchCareer(origin: .dockworker, seed: 31)
        let first = try #require(track.targets.first)
        let hull = try #require(game.catalog.hulls[ShipHullID(rawValue: "hull." + first)])
        let goal = PurchaseGoal(hull: hull, reserve: hull.tier.workingBalance, track: track)
        for _ in 0..<100 {
            if let terms = try goal.quote(game) {
                #expect(terms.canPurchase)
                try game.send(.purchase(terms))
                #expect(game.state.player.boardedShip?.hull == hull.id)
                #expect(game.state.player.credits >= goal.reserve)
                #expect(game.state.player.credits == opening + game.state.ledger.cash.change)
                #expect(game.state.ledger.paidTrips >= GameState.firstPurchaseTrips)
                return
            }
            try game.maintain(track: track, reserve: ShipTier.starter.workingBalance)
            let before = game.state.ledger.paidTrips
            try game.earn(toward: goal)
            #expect(game.state.ledger.paidTrips == before + 1)
        }
        Issue.record("No first purchase in 100 flights for \(track.rawValue)")
    }
}
