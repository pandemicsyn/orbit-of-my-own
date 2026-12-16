import Foundation
import Testing
import GameContent
@testable import GameCore
import GamePersistence

struct GameMasterTests {
    private func series(_ editor: WireMandate.Editor = .local, count: Int = 6,
                        themes: Set<WireMandate.Theme> = Set(WireMandate.Theme.allCases)) throws -> OrderTestRun {
        var game = try OrderTestRun()
        try game.openWire()
        var terms = WireMandate()
        terms.editor = editor
        terms.themes = themes
        terms.count = count
        let balance = game.state.player.credits
        try game.state.authorizeMaster(terms, catalog: game.catalog)
        #expect(game.state.player.credits == balance - terms.budget)
        try game.coldLoad()
        return game
    }

    @Test func longCareerKeepsFreshIssuesAndAnExactFinancialHistory() throws {
        var game = try series(count: 50)
        var segmented = game
        let target = game.now.addingDays(365 * 1100)
        try game.send(.advanceTime(to: target))
        for _ in 1...22 {
            try segmented.send(.advanceTime(to: segmented.now.addingDays(365 * 50)))
            try segmented.coldLoad()
        }
        try game.coldLoad()
        #expect(game.state == segmented.state)
        #expect(game.state.ongoingMaster == nil)
        #expect(game.state.wireEpisodes.count == 50)
        let all = game.state.wireEpisodes
        #expect(all.filter { $0.script != nil }.count < 4)
        #expect(Set(all.map(\.subject)).count >= 8)
        for (a, b) in zip(all, all.dropFirst()) {
            #expect(a.theme != b.theme)
            #expect(a.subject != b.subject)
            #expect(try #require(a.published).addingDays(15 * 365) <= #require(b.published))
        }
        var terms = WireMandate()
        terms.count = 25
        terms.pace = .frequent
        terms.intensity = .light
        try game.state.authorizeMaster(terms, catalog: game.catalog)
        try game.send(.advanceTime(to: game.now.addingDays(365 * 300)))
        try game.coldLoad()
        #expect(game.state.wireEpisodes.count == 75)
        #expect(game.state.ledger.cash.wire == 375)
        #expect(game.state.supplyDecisions.isEmpty)
    }

    @Test func themeIntensityAndPauseAreEnforced() throws {
        var game = try series(themes: [.provisions])
        try game.send(.setPaused(true))
        let paused = try game.sleep(315_360_000)
        #expect(paused.state == game.state)
        try game.send(.setPaused(false))
        try game.send(.advanceTime(to: game.now.addingDays(365 * 110)))
        let history = game.state.wireEpisodes
        #expect(history.count >= 4)
        #expect(history.allSatisfy { $0.theme == .provisions })
        #expect(Set(history.prefix(4).map(\.subject)).count == 4)
        for template in game.catalog.episodeTemplates {
            for strength in WireMandate.Intensity.allCases {
                let scaled = template.scaled(strength)
                try scaled.checkEpisode(theme: #require(scaled.topic), strength: strength)
            }
        }
        try game.coldLoad()
    }

    @Test func guestCannotBypassPermissionsOrSpendTwice() throws {
        var game = try series(.shared, themes: [.energy])
        let snapshot = game.state, catalog = game.catalog
        #expect(throws: ContentError.self) {
            try snapshot.prepareGuestIssue(requestID: "guest-1", theme: .provisions, pack: nil, catalog: catalog)
        }
        #expect(throws: ContentError.self) {
            try snapshot.prepareSurprise(requestID: "bypass", withinGameYears: 50, catalog: catalog)
        }
        let plan = try snapshot.prepareGuestIssue(requestID: "guest-1", theme: .energy, pack: nil, catalog: catalog)
        let before = snapshot.player.credits
        let issue = try game.state.acceptGuestIssue(plan, catalog: catalog)
        #expect(game.state.ongoingMaster?.remaining == 5)
        #expect(try game.state.acceptGuestIssue(plan, catalog: catalog) == issue)
        #expect(game.state.player.credits == before)
        #expect(issue.headline == nil)
        #expect(throws: ContentError.self) {
            try game.state.prepareGuestIssue(requestID: "guest-1", theme: .industry, pack: nil, catalog: catalog)
        }
        try game.coldLoad()
        try game.state.stopMaster()
        #expect(game.state.player.credits == before + 30)
        try game.coldLoad()
        try game.send(.advanceTime(to: game.now.addingDays(365 * 300)))
        try game.coldLoad()
        #expect(game.state.wireEpisodes.count == 1)
        #expect(game.state.wireEpisodes[0].published != nil)
        #expect(game.state.ledger.cash.wire == 6)
        #expect(try game.state.acceptGuestIssue(plan, catalog: catalog).published != nil)
        #expect(throws: ContentError.self) { try game.state.withdrawEpisode(id: issue.id) }
    }

    @Test func originalStoryHasARealMarketEffectAndCannotFilePermanentChanges() throws {
        var game = try series(.guests, count: 1)
        let catalog = game.catalog
        let draft = try #require(catalog.episodeTemplates.first { $0.topic == .energy })
        let pack = OrbitDocument(schemaVersion: 1, namespace: "author.watch", revision: 1, title: "Test",
                                 requires: nil, assets: nil, stories: [draft])
        let data = try JSONEncoder().encode(pack)
        let plan = try game.state.prepareGuestIssue(requestID: "episode", theme: .energy, pack: data, catalog: catalog)
        let item = try game.state.acceptGuestIssue(plan, catalog: catalog)
        #expect(game.state.ongoingMaster == nil)
        try game.coldLoad()
        var control = game
        try control.state.withdrawEpisode(id: item.id)
        #expect(control.state.ledger.cash.wire == 0)
        #expect(throws: ContentError.self) { try control.state.withdrawEpisode(id: item.id) }
        try control.coldLoad()
        let date = try #require(game.state.world?.commercialSlot(at: item.edition)?.date)
        try game.send(.advanceTime(to: date))
        #expect(game.state.world?.history.first?.headline == draft.headline)
        let end = try #require(game.state.world?.history.first?.recoversAt)
        try game.send(.advanceTime(to: end))
        try control.send(.advanceTime(to: end))
        #expect(game.state.markets != control.state.markets)
        try game.coldLoad()
        let rejected = try series(.guests)
        for payload in try [exampleDocument("CeresInspection"), GameContent.northlight(), GameContent.coldChain()] {
            #expect(throws: ContentError.self) {
                try rejected.state.prepareGuestIssue(requestID: "attach", theme: .industry,
                    pack: payload, catalog: catalog)
            }
        }
    }

    @Test func damagedGrantAndStaleReservationAreRejected() throws {
        var game = try series(.guests)
        let plan = try game.state.prepareGuestIssue(requestID: "stale", theme: .industry, pack: nil, catalog: game.catalog)
        var damaged = game
        damaged.state.master?.agreements[0].accepted = 50
        #expect(throws: (any Error).self) { try damaged.coldLoad() }
        try game.state.stopMaster()
        #expect(throws: ContentError.self) { try game.state.acceptGuestIssue(plan, catalog: game.catalog) }
        try game.coldLoad()
        #expect(game.state.ledger.cash.wire == 0)
        #expect(game.state.wireEpisodes.isEmpty)
    }
}
