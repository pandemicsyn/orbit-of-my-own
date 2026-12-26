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

    /// Kit and Ren are kept for story characters (the sister Kit and the
    /// organizer Ren Dlamini), so a random captain never shares their first name.
    @Test func randomNamesAvoidStoryCharacters() {
        for _ in 1...300 {
            let given = rules.randomLicense().name.split(separator: " ").first.map(String.init)
            #expect(given != "Kit" && given != "Ren")
        }
    }

    @Test func newCareerRejectsEarlierOriginsAndPinsOffWatchToEarth() throws {
        for origin in legacy { #expect(rules.sampleLicense(for: origin) == nil) }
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

    /// The office previews the opening job by signing a sample license on a
    /// scratch copy. That preview is the same offer a real signing posts,
    /// whatever name, portrait or homeworld the player picks.
    @Test(arguments: CaptainOrigin.newCareers)
    func samplePreviewIsTheDispatchARealSigningPosts(_ origin: CaptainOrigin) throws {
        var initial = scenario.initialState
        initial.worldSeed = 31
        let sample = try #require(rules.sampleLicense(for: origin))
        let normalized = try rules.newCareer(sample)
        #expect(sample.origin == origin && sample == normalized)
        let preview = handler.transition(for: .signLicense(sample), from: initial, catalog: book)
        #expect(preview.result.wasAccepted && preview.state.captain?.license == sample)
        let quoted = try #require(preview.state.firstDispatch(in: book))
        #expect(quoted.lane.id == book.starts[origin]?.dispatch)
        #expect(quoted.premiums == (origin == .beltRat ? [.minersRate] : []))
        #expect((quoted.rateBonus > 0) == (origin == .beltRat), "Only the miners’ rate lifts the opening pay")

        var chosen = rules.draft()
        chosen.origin = origin
        chosen.name = "Ines Okafor"
        chosen.callsign = "SKIP"
        chosen.portrait = .m4
        chosen.home = try #require(rules.homes.last)
        let signed = handler.transition(for: .signLicense(try rules.newCareer(chosen)), from: initial, catalog: book)
        #expect(signed.result.wasAccepted)
        let offer = try #require(signed.state.firstDispatch(in: book))
        #expect(offer == quoted)
        #expect(signed.state.player.boardedShip?.hull == initial.startingShip(for: origin, in: book)?.hull)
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
            #expect(signed.state.firstDispatch(in: book)?.lane.id == book.starts[origin]?.dispatch)
        }
    }
}
