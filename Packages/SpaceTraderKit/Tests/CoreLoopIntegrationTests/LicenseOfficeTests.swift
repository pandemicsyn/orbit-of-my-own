import GameContent
import GameCore
import OrbitalMechanics
import Testing

private let scenario = GameContent.newCareer
private let book = scenario.catalog
private let rules = book.registry!
private let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())

/// The license office offers three lives. Every earlier origin still signs
/// through `.signLicense` for saves, replays and simulations.
struct LicenseOfficeTests {
    private let legacy: [CaptainOrigin] = [.courier, .dockworker, .corporate]

    @Test func officeOffersThreeDistinctLives() {
        #expect(CaptainOrigin.newCareers == [.ownName, .offWatch, .beltRat])
        #expect(Set(CaptainOrigin.newCareers).union(legacy) == Set(CaptainOrigin.allCases))
        #expect(CaptainOrigin.allCases.count == 6, "All six identities stay decodable")
        let starts = CaptainOrigin.newCareers.compactMap { book.starts[$0]?.hull }
        #expect(starts == [.pipit, .petrel, .cicada])
        for text in [\CaptainOrigin.title, \.epithet, \.circle, \.promise, \.edge, \.story, \.benefit] {
            let lines = CaptainOrigin.newCareers.map { $0[keyPath: text] }
            #expect(Set(lines).count == 3 && lines.allSatisfy { !$0.isEmpty })
        }
    }

    @Test func draftAndRandomizeOnlyDrawTheThreeLives() throws {
        #expect(rules.draft().origin.opensNewCareers)
        var seen: Set<CaptainOrigin> = []
        for _ in 1...300 {
            let random = rules.randomLicense()
            #expect(random.origin.opensNewCareers)
            #expect(random.origin != .offWatch || random.home == rules.earth)
            _ = try random.validated(in: rules)
            seen.insert(random.origin)
        }
        #expect(seen == Set(CaptainOrigin.newCareers))
    }

    @Test func newCareerRejectsEarlierOriginsAndPinsOffWatchToEarth() throws {
        for origin in legacy {
            var draft = rules.draft()
            draft.origin = origin
            #expect(throws: CommandRejection.self) { try rules.newCareer(draft) }
        }
        var watch = rules.draft()
        watch.home = rules.ceres
        watch.origin = .offWatch
        #expect(try rules.newCareer(watch).home == rules.earth)
        var own = rules.draft()
        own.home = try #require(rules.homes.last)
        #expect(try rules.newCareer(own) == own, "Other lives keep the chosen homeworld")
    }

    /// The office quote equals the job the freight board posts on signing.
    @Test(arguments: CaptainOrigin.newCareers)
    func officeQuotesTheDispatchTheBoardPosts(_ origin: CaptainOrigin) throws {
        var draft = rules.draft()
        draft.origin = origin
        let license = try rules.newCareer(draft)
        var initial = scenario.initialState
        initial.worldSeed = 31
        let shown = try #require(initial.startingShip(for: origin, in: book))
        let quote = try #require(book.openingDispatch(for: origin))
        let signed = handler.transition(for: .signLicense(license), from: initial, catalog: book)
        #expect(signed.result.wasAccepted)
        let offer = try #require(signed.state.firstDispatch(in: book))
        #expect(offer.lane.id == quote.lane.id)
        #expect(offer.lane.payment == quote.payment)
        #expect(offer.premiums == (quote.premium.map { [$0] } ?? []))
        #expect(signed.state.player.boardedShip?.hull == shown.hull)
        #expect(signed.state.player.credits == initial.player.credits + origin.workingCapital)
    }

    /// Existing programmatic clients keep every origin and its benefit.
    @Test func signLicenseStillAcceptsEarlierOrigins() throws {
        for origin in legacy {
            var draft = rules.draft()
            draft.origin = origin
            let signed = handler.transition(for: .signLicense(draft), from: scenario.initialState, catalog: book)
            #expect(signed.result.wasAccepted)
            #expect(signed.state.captain?.license.origin == origin)
            #expect(book.openingDispatch(for: origin) != nil)
        }
    }
}
