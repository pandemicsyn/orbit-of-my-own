import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let scenario = GameContent.newCareer
private let book = scenario.catalog
private let rules = book.registry!
private let calc = DeterministicTransferCalculator()
private let handler = CoreLoopCommandHandler(transferQuoting: calc)
private let planner = GameTransferPlanner(transferQuoting: calc)
private let machine = CommodityID(rawValue: "commodity.machinery")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private typealias L = CaptainMoment.Letter

private struct Clock: UnixWallClock {
    var elapsed: Int64
    func nowUnixSeconds() -> Int64 { elapsed }
}

private struct Letters {
    var state = scenario.initialState
    var catalog = book
    /// Off only where a test credits the wallet directly.
    var audited = true

    init(_ origin: CaptainOrigin, seed: UInt64 = 31) throws {
        state.worldSeed = seed
        var draft = rules.draft()
        draft.origin = origin
        if origin == .offWatch { draft.home = rules.earth }
        try send(.signLicense(draft))
    }

    var ship: ShipID { state.player.activeShip! }
    var record: CaptainRecord { state.captain! }

    mutating func send(_ command: GameCommand) throws {
        let transition = handler.transition(for: command, from: state, catalog: catalog)
        if case .rejected(let failure) = transition.result { throw failure }
        state = transition.state
        if audited { try state.checkCaptain(catalog: catalog) }
    }

    /// Fly the origin's first dispatch, which also opens the Wire.
    mutating func open() throws {
        try send(.sell(commodity: machine, quantity: 1, station: rules.ceres, ship: ship))
        let lane = try #require(catalog.starts[record.license.origin]?.dispatch)
        let desk = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false, profiles: [.economy])
        let plan = try #require(desk.jobs.first { $0.offer.lane.id == lane }?.best)
        for purchase in plan.purchases {
            try send(.buy(commodity: purchase.commodity, quantity: purchase.quantity, station: rules.ceres, ship: ship))
        }
        if plan.forecast.fuelToBuy > 0 { try send(.refuel(units: plan.forecast.fuelToBuy, station: rules.ceres, ship: ship)) }
        let offer = try #require(plan.offer)
        try send(.signAndDepart(offer: offer.id, burnProfile: plan.forecast.quote.burnProfile, ship: ship))
        let arrival = try #require(state.activeJourney?.arrivesAt)
        try send(.advanceTime(to: arrival))
    }

    mutating func editions(_ count: Int) throws {
        for _ in 0..<count {
            let next = try #require(state.world?.nextAnnouncement)
            try send(.advanceTime(to: next))
        }
    }

    mutating func until(_ kind: WorldEventKind, limit: Int = 60) throws -> RememberedEvent {
        for _ in 0..<limit {
            if let event = record.memory.recalled([kind]) { return event }
            try editions(1)
        }
        throw CommandRejection(reason: .invalidState, message: "No \(kind) in \(limit) editions")
    }

    mutating func reload(seconds: Int64 = 0) throws {
        let save = SaveEnvelope(savedAtUnixSeconds: 0, state: state)
        let checkpoint = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(save))
        #expect(save == checkpoint)
        state = try OfflineReconciler(clock: Clock(elapsed: seconds), maxOfflineGameSeconds: 100 * 365 * 86_400).reconcile(
            checkpoint, catalog: catalog, commandHandler: handler
        ).state
    }

    /// Take the first affordable job that leaves now, or wait for a board.
    mutating func work(until done: (CaptainRecord) -> Bool, limit: Int = 60) throws {
        for _ in 0..<limit where !done(record) {
            let port = try #require(state.player.currentStation)
            let desk = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false, profiles: [.economy])
            guard let plan = desk.jobs.compactMap(\.best).first(where: {
                $0.affordable && $0.waitSeconds == 0 && $0.offer?.commission == nil && $0.forecast.net > 0
            }), let offer = plan.offer else {
                let next = state.currentTime.elapsedSeconds + 90 * CoreLoopCommandHandler.gameDaySeconds
                try send(.advanceTime(to: GameTime(elapsedSeconds: next)))
                continue
            }
            for purchase in plan.purchases {
                try send(.buy(commodity: purchase.commodity, quantity: purchase.quantity, station: port, ship: ship))
            }
            if plan.forecast.fuelToBuy > 0 { try send(.refuel(units: plan.forecast.fuelToBuy, station: port, ship: ship)) }
            try send(.signAndDepart(offer: offer.id, burnProfile: plan.forecast.quote.burnProfile, ship: ship))
            let arrival = try #require(state.activeJourney?.arrivesAt)
            try send(.advanceTime(to: arrival))
        }
        #expect(done(record))
    }

    func text(_ moment: CaptainMoment) -> CaptainMessage { record.message(moment, catalog: catalog) }

    /// Every received message is fully rendered.
    func checkRendered(sourceLocation: SourceLocation = #_sourceLocation) {
        for entry in record.log {
            let note = text(entry.id)
            for part in [note.from, note.subject, note.text] {
                #expect(!part.contains("{") && !part.contains("}"), "\(entry.id.rawValue): \(part)", sourceLocation: sourceLocation)
            }
            #expect(note.subject != "Archived message", sourceLocation: sourceLocation)
        }
    }
}

private let strikeLetter: [CaptainOrigin: (CaptainMoment, ContactID)] = [
    .ownName: (L.kitStrike, .kit), .offWatch: (L.adaMediator, .ada), .beltRat: (L.renStrike, .ren),
    .courier: (L.strike, .imani), .dockworker: (L.strike, .imani), .corporate: (L.strike, .imani),
]

struct CorrespondenceTests {
    @Test func everyLetterIsValidatedAndWrittenByTheCast() throws {
        try book.validateFreight()
        let letters = rules.milestones.filter { $0.id.rawValue.hasPrefix("letter.") }
        #expect(letters.count >= 30)
        #expect(Set(rules.milestones.map(\.id)).count == rules.milestones.count)
        let cast = Set(Correspondent.cast.map(\.id))
        #expect(cast == [.dad, .kit, .rue, .tamsin, .del, .ada, .ren, .luz, .imani])
        #expect(Set(Correspondent.cast.map(\.portrait.rawValue)).count == cast.count)
        // Imani keeps her trade authority portrait; the rest are contact art.
        for person in Correspondent.cast {
            let art = person.id == .imani ? [AssetManifest.ceresTradeAuthority] : AssetManifest.contactPortraits
            #expect(art.contains(person.portrait), "\(person.id.rawValue)")
            #expect(AssetManifest.all.contains(person.portrait), "\(person.id.rawValue)")
        }
        for letter in letters {
            for contact in [letter.contact] + letter.variants.map(\.contact) {
                if let contact { #expect(cast.contains(contact), "\(letter.id.rawValue)") }
            }
            // A letter never names the captain beyond the callsign.
            for note in [letter.message] + letter.variants.map(\.message) {
                #expect(!note.text.contains("Mika") && !note.text.contains("{name}"))
            }
        }
        // Every origin has its own letters, and the three earlier ones share.
        for origin in CaptainOrigin.allCases {
            let mine = letters.filter { $0.condition.mentions(origin) }
            #expect(mine.count >= (origin.workingCapital > 0 || origin == .beltRat ? 8 : 4), "\(origin)")
        }
    }

    @Test(arguments: CaptainOrigin.allCases)
    func eachOriginHearsAboutTheSameStrikeFromItsOwnPeople(_ origin: CaptainOrigin) throws {
        var run = try Letters(origin)
        try run.open()
        let strike = try run.until(.strike)
        let (moment, contact) = try #require(strikeLetter[origin])
        let entry = try #require(run.record.log.first { $0.id == moment })
        #expect(entry.at == strike.announcedAt)
        #expect(run.record.correspondent(for: moment, catalog: book)?.id == contact)
        let struck = try #require(strike.ports.first)
        let port = try #require(book.stations[struck]?.displayName.split(separator: " ").first.map(String.init))
        let letter = run.text(moment)
        #expect(letter.text.contains(port) || letter.subject == "We voted")
        #expect(letter.text.contains("double shifts"))
        // The lead is in calendar days from the letter's own date.
        let day = CoreLoopCommandHandler.gameDaySeconds
        let ahead = strike.startsAt.elapsedSeconds / day - entry.at.elapsedSeconds / day
        #expect(ahead > 1)
        #expect(letter.text.contains("in \(ahead) days"))
        #expect(!letter.text.contains("days from today") && !letter.text.contains("walked out"))
        // Only one strike letter per career, whoever the origin.
        #expect(run.record.log.filter { $0.id.rawValue.contains("strike") || $0.id == L.adaMediator }.count == 1)
        run.checkRendered()

        // The story leaves the Wire archive. The letter reads the same.
        try run.reload()
        try run.editions(26)
        #expect(!(run.state.world?.history.contains { $0.id == strike.id } ?? true))
        #expect(run.text(moment) == letter)
        #expect(run.record.log.filter { $0.id == moment }.count == 1)
        run.checkRendered()
    }

    @Test func lettersNeverChangePlayAndSurviveSplitsAndReloads() throws {
        var quiet = try Letters(.ownName)
        quiet.catalog.registry = MerchantRegistry(
            homes: rules.homes, earth: rules.earth, ceres: rules.ceres, venus: rules.venus, mail: rules.mail,
            postcardPrompt: rules.postcardPrompt,
            milestones: rules.milestones.filter { !$0.id.rawValue.hasPrefix("letter.") }, commissions: rules.commissions, builders: rules.builders)
        var loud = try Letters(.ownName)
        try quiet.open()
        try loud.open()
        let target = GameTime(elapsedSeconds: loud.state.currentTime.elapsedSeconds + 4_000 * CoreLoopCommandHandler.gameDaySeconds)
        var split = loud
        let start = loud.state.currentTime.elapsedSeconds
        try loud.send(.advanceTime(to: target))
        try quiet.send(.advanceTime(to: target))
        #expect(loud.record.log.contains { $0.id.rawValue.hasPrefix("letter.") })
        #expect(loud.state.player == quiet.state.player)
        #expect(loud.state.ledger == quiet.state.ledger)
        #expect(loud.state.board == quiet.state.board)
        #expect(loud.state.orders == quiet.state.orders)
        #expect(loud.state.world == quiet.state.world)
        #expect(loud.record.memory == quiet.record.memory)

        // Four pieces, a save and an offline catch-up agree with one step.
        for piece in 1...3 {
            let stop = start + Int64(piece) * 700 * CoreLoopCommandHandler.gameDaySeconds
            try split.send(.advanceTime(to: GameTime(elapsedSeconds: stop)))
            try split.reload()
        }
        let remaining = target.elapsedSeconds - split.state.currentTime.elapsedSeconds
        try split.reload(seconds: remaining)
        #expect(split.state.currentTime == target)
        #expect(split.record.log == loud.record.log)
        #expect(split.record.memory == loud.record.memory)
        for entry in loud.record.log { #expect(split.text(entry.id) == loud.text(entry.id)) }
        loud.checkRendered()
    }

    @Test func aCareerFromBeforeLettersRemembersOnlyWhatIsStillOnRecord() throws {
        var run = try Letters(.beltRat)
        try run.open()
        let strike = try run.until(.strike)
        let upgraded = run.state
        run.state = try legacy(run.state)
        #expect(run.state.captain?.received(L.renStrike) == false)
        try run.reload()
        let record = run.record
        // The live strike reaches the captain at the upgrade, once.
        #expect(record.memory.recalled([.strike])?.id == strike.id)
        #expect(record.memory.seasons == upgraded.world?.index)
        #expect(record.log.last { $0.id == L.renStrike }?.at == upgraded.currentTime)
        #expect(record.hasMail)
        #expect(run.state.player == upgraded.player)
        #expect(run.state.ledger == upgraded.ledger)
        let again = run.state
        try run.reload()
        #expect(run.state == again)
        // Earlier entries count from the upgrade edition.
        #expect(record.log.allSatisfy { $0.season == upgraded.world?.index })
        run.checkRendered()
    }

    @Test func aStrikeAlreadyUnderWayAtTheUpgradeIsHistoryNotNews() throws {
        var run = try Letters(.offWatch)
        try run.open()
        let strike = try run.until(.strike)
        try run.send(.advanceTime(to: strike.startsAt.addingDays(30)))
        run.state = try legacy(run.state)
        try run.reload()
        #expect(run.record.memory.recalled([.strike]) == nil)
        #expect(!run.record.received(L.adaMediator))
        #expect(run.record.log.allSatisfy { $0.season == run.state.world?.index })
        try run.editions(3)
        #expect(run.record.memory.recalled([.strike]) == nil || run.record.memory.recalled([.strike])?.id != strike.id)
        run.checkRendered()
    }

    @Test func commissionedStoriesNeverStandInForBuiltInNews() throws {
        var run = try Letters(.ownName)
        try run.open()
        var memory = CareerMemory()
        let story = try #require(run.state.world?.history.first)
        var commissioned = story
        commissioned.source = StoryReference(namespace: "agent.desk", revision: 1, story: "strike-hoax")
        memory.remember(commissioned)
        #expect(memory.events.isEmpty)
        var supplied = story
        supplied.supplyProgram = "program"
        memory.remember(supplied)
        #expect(memory.events.isEmpty)
        memory.remember(story)
        #expect(memory.events.map(\.id) == [story.id])
    }

    @Test func aDeliveredVariantIsKeptByIDWhenContentReorders() throws {
        var run = try Letters(.beltRat)
        try run.open()
        _ = try run.until(.strike)
        let entry = try #require(run.record.log.first { $0.id == L.renStrike })
        let before = run.text(L.renStrike)
        let beat = try #require(rules.milestone(L.renStrike))
        // Put a decoy first and reverse the authored variants.
        let decoy = StoryVariant("decoy", when: .jobs(1), message: .init("Decoy", "Decoy", "Decoy"))
        let reordered = StoryMilestone(beat.id, when: beat.condition, contact: beat.contact,
                                       variants: [decoy] + beat.variants.reversed(), message: beat.message)
        run.catalog.registry = MerchantRegistry(
            homes: rules.homes, earth: rules.earth, ceres: rules.ceres, venus: rules.venus, mail: rules.mail,
            postcardPrompt: rules.postcardPrompt,
            milestones: rules.milestones.map { $0.id == beat.id ? reordered : $0 }, commissions: rules.commissions, builders: rules.builders)
        #expect(run.text(L.renStrike) == before)
        #expect(run.record.log.first { $0.id == L.renStrike } == entry)
    }

    @Test func repeatedCyclesAreOnlySkippedOnceNoEditionCanDeliverALetter() throws {
        var run = try Letters(.offWatch)
        try run.open()
        // Nothing but time can deliver a letter yet, so a skip is safe.
        #expect(!run.record.awaitsEditions(in: rules))
        try run.send(.sendPostcard)
        // Tamsin's reply needs one more edition, so a skip must wait.
        #expect(run.record.awaitsEditions(in: rules))
        var finished = run.record
        finished.memory.seasons = Int.max / 2
        finished.awardMilestones(at: run.state.currentTime, registry: rules)
        #expect(!finished.awaitsEditions(in: rules))
    }

    @Test func firstTradeUpAndFirstLargeShipEachWriteOnceWithTheHullName() throws {
        var run = try Letters(.ownName)
        try run.open()
        let invoice = run.text(.firstInvoice)
        #expect(invoice.text.contains("galley wall"))
        // Kit speaks the recorded invoice line, and the family letters after it.
        #expect(run.record.correspondent(for: .firstInvoice, catalog: book)?.id == .kit)
        #expect(run.record.memory.ships.map(\.hull) == [.pipit])
        for _ in 0..<200 { try run.state.ledger.recordOtherPaidTrip() }
        run.audited = false
        run.state.player.credits = 6_000_000
        run.state.player.currentStation = mars
        let mule = ShipHullID(rawValue: "hull.mule")
        try run.send(.purchase(try run.state.purchaseQuote(for: mule, catalog: book)))
        let tradeUp = run.text(L.dadTradeUp)
        #expect(tradeUp.text.contains("a Mule") && tradeUp.text.contains("first invoice"))
        #expect(!run.record.received(L.dadBerth))
        run.state.player.currentStation = rules.ceres
        let gantry = ShipHullID(rawValue: "hull.gantry")
        try run.send(.purchase(try run.state.purchaseQuote(for: gantry, catalog: book)))
        // Dad asks for a bunk an edition after the trade-up letter, never with it.
        #expect(!run.record.received(L.dadBerth))
        try run.editions(1)
        let berth = run.text(L.dadBerth)
        #expect(berth.text.contains("Your Gantry made the registry"))
        #expect(berth.text.contains("You said no"))
        // A later medium hull changes neither letter.
        run.state.player.currentStation = rules.earth
        try run.send(.purchase(try run.state.purchaseQuote(for: .init(rawValue: "hull.caravel"), catalog: book)))
        #expect(run.record.memory.ships.map(\.tier) == [.starter, .small, .large, .medium])
        #expect(run.text(L.dadBerth) == berth && run.text(L.dadTradeUp) == tradeUp)
        #expect(run.record.log.filter { $0.id == L.dadBerth || $0.id == L.dadTradeUp }.count == 2)
        let saved = try JSONDecoder().decode(GameState.self, from: JSONEncoder().encode(run.state))
        #expect(saved.captain == run.state.captain)
        run.checkRendered()
    }

    @Test func thePostcardIsAnsweredAnEditionLaterAndTheVariantIsKept() throws {
        var run = try Letters(.offWatch)
        try run.open()
        #expect(run.record.received(.gardens))
        try run.send(.sendPostcard)
        #expect(!run.record.received(L.tamsinReply))
        try run.editions(1)
        #expect(run.record.received(L.tamsinReply))
        #expect(run.record.correspondent(for: L.tamsinReply, catalog: book)?.name == "Tamsin")
        // Del writes later and remembers the postcard.
        try run.work { $0.lifetimeJobs >= 5 }
        let del = try #require(run.record.log.first { $0.id == L.delTerrace })
        #expect(del.variant == "postcard")
        #expect(run.text(L.delTerrace).text.contains("passed your postcard"))
        #expect(run.record.correspondent(for: L.delTerrace, catalog: book)?.role.contains("surgeon") == true)
        run.checkRendered()
    }

    @Test func invalidLetterReferencesAreRejected() throws {
        var catalog = GameContent.newCareer.catalog
        let missing = StationID(rawValue: "station.nowhere")
        for condition: StoryCondition in [.witnessed([], at: nil), .witnessed([.strike], at: missing), .jobs(0),
                                         .seasons(0), .after("letter.unknown", seasons: 1), .called(missing, season: 1)] {
            catalog.registry = MerchantRegistry(
                homes: rules.homes, earth: rules.earth, ceres: rules.ceres, venus: rules.venus, mail: rules.mail,
                postcardPrompt: rules.postcardPrompt,
                milestones: rules.milestones + [.init("letter.test", when: condition, message: .init("A", "B", "C"))],
                commissions: rules.commissions, builders: rules.builders)
            #expect(throws: CommandRejection.self) { try catalog.validateFreight() }
        }
    }
}

private extension StoryCondition {
    func mentions(_ origin: CaptainOrigin) -> Bool {
        switch self {
        case .origin(let value): value == origin
        case .all(let tests), .any(let tests): tests.contains { $0.mentions(origin) }
        default: false
        }
    }
}

extension CorrespondenceTests {
    @Test func aLargeFirstUpgradeStillSpacesTheTwoLetters() throws {
        var run = try Letters(.beltRat)
        try run.open()
        for _ in 0..<200 { try run.state.ledger.recordOtherPaidTrip() }
        run.audited = false
        run.state.player.credits = 6_000_000
        run.state.player.currentStation = rules.ceres
        try run.send(.purchase(try run.state.purchaseQuote(for: .init(rawValue: "hull.gantry"), catalog: book)))
        #expect(run.text(L.luzTradeUp).text.contains("a Gantry"))
        #expect(!run.record.received(L.luzBerth))
        try run.editions(1)
        #expect(run.text(L.luzBerth).text.contains("Your Gantry"))
    }

    @Test func tamsinsLettersLeaveHerCareerOpen() throws {
        var run = try Letters(.offWatch)
        try run.open()
        try run.work { $0.lifetimeJobs >= 3 }
        let strike = try run.until(.strike)
        try run.editions(2)
        // She reports the outcome only once the walkout can be over.
        #expect(!run.record.received(L.tamsinPapers))
        try run.editions(1)
        #expect(run.record.received(L.tamsinPapers))
        let papersAt = try #require(run.record.log.first { $0.id == L.tamsinPapers }?.at)
        #expect(papersAt >= (strike.recoversAt ?? strike.endsAt))
        let papers = run.text(L.tamsinPapers).text
        #expect(papers.contains("shorter rotation") && !papers.contains("I put my papers in"))
        try run.send(.sendPostcard)
        try run.editions(1)
        #expect(run.record.received(L.tamsinReply))
        // Nothing she writes later says whether she stayed or retired.
        for id in [L.adaCountersigned, L.adaMediator, L.tamsinPapers, L.tamsinReply, L.tamsinTradeUp, L.tamsinVenus,
                   L.adaBoard, L.watchBerth] {
            for word in ["patrol", "locker", "civilian now", "on duty", "retired", "in this service",
                         "read about them", "decided", "ashore", "aboard her"] {
                #expect(!(rules.milestone(id).map { ([$0.message] + $0.variants.map(\.message)).contains { $0.text.contains(word) } } ?? false), "\(id.rawValue) \(word)")
            }
        }
        run.checkRendered()
    }
}

extension CorrespondenceTests {
    /// A belt career whose registry lacks Ren's strike letters until `at`,
    /// as when content adds a letter to a career that already remembers it.
    private func addedLetter(at time: (RememberedEvent) -> GameTime) throws -> (Letters, RememberedEvent) {
        var run = try Letters(.beltRat)
        let full = run.catalog
        run.catalog.registry = MerchantRegistry(
            homes: rules.homes, earth: rules.earth, ceres: rules.ceres, venus: rules.venus, mail: rules.mail,
            postcardPrompt: rules.postcardPrompt,
            milestones: rules.milestones.filter { $0.id != L.renStrike && $0.id != L.renRotation },
            commissions: rules.commissions, builders: rules.builders)
        try run.open()
        let strike = try run.until(.strike)
        try run.send(.advanceTime(to: time(strike)))
        #expect(!run.record.received(L.renStrike))
        run.catalog = full
        try run.reload()
        #expect(run.record.log.first { $0.id == L.renStrike }?.at == time(strike))
        return (run, strike)
    }

    /// Once the walkout has begun, the letter reports it as history.
    @Test(arguments: [false, true])
    func aLetterAddedAfterTheWalkoutBeganReportsItAsHistory(_ over: Bool) throws {
        let (run, strike) = try addedLetter { over ? ($0.recoversAt ?? $0.endsAt).addingDays(1) : $0.startsAt.addingDays(30) }
        let letter = run.text(L.renStrike)
        #expect(letter.from == "Ren Dlamini")
        let day = CoreLoopCommandHandler.gameDaySeconds
        let since = (run.state.currentTime.elapsedSeconds - strike.startsAt.elapsedSeconds) / day
        #expect(letter.text.contains("walked out over double shifts " + (since < 365 ? "\(since) days ago" : "over a year ago")))
        #expect(letter.text.contains(over ? "shorter rotation" : "still stopped"))
        for word in ["tomorrow", "later today", "starting", "voted to walk out", "We voted"] {
            #expect(!letter.text.contains(word), "\(word)")
        }
        run.checkRendered()
    }

    /// Before it begins, the lead counts calendar days and never rounds up.
    @Test(arguments: [1, 86_400, 86_401])
    func theLeadNamesTheCalendarDay(_ secondsBefore: Int64) throws {
        let (run, strike) = try addedLetter { GameTime(elapsedSeconds: $0.startsAt.elapsedSeconds - secondsBefore) }
        let day = CoreLoopCommandHandler.gameDaySeconds
        let ahead = strike.startsAt.elapsedSeconds / day - run.state.currentTime.elapsedSeconds / day
        let phrase = ahead == 0 ? "later today" : ahead == 1 ? "tomorrow" : "in \(ahead) days"
        #expect(ahead <= 2)
        let letter = run.text(L.renStrike)
        #expect(letter.text.contains("double shifts \(phrase).") || letter.text.contains("starting \(phrase)."), "\(letter.text)")
        #expect(!letter.text.contains("walked out") && !letter.text.contains("in 1 days"))
        run.checkRendered()
    }

    @Test func familyAndBeltLettersLeaveTheArcsOpen() throws {
        // The personal arcs decide who sells which boat, who skippers, who
        // stays in service and whose tug survives. Passive letters never do.
        let banned = ["my boat", "his boat", "our boat", "Dad’s boat", "his own boat", "hull survey", "chart table",
                      "Kit and I", "my hauler", "her last survey", "runs the lane", "passengers on time",
                      "cargo intact", "on a cutter", "putting my papers in", "a desk with a window"]
        for letter in rules.milestones where letter.id.rawValue.hasPrefix("letter.") {
            for note in [letter.message] + letter.variants.map(\.message) {
                for phrase in banned { #expect(!note.text.contains(phrase), "\(letter.id.rawValue): \(phrase)") }
            }
        }
    }
}

/// The checkpoint a beta 25 career would have saved: no memory, no letters
/// and no edition stamps on its log.
private func legacy(_ state: GameState) throws -> GameState {
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
    var captain = try #require(json["captain"] as? [String: Any])
    captain.removeValue(forKey: "savedMemory")
    let log = try #require(captain["log"] as? [[String: Any]]).filter {
        !(($0["id"] as? String)?.hasPrefix("letter.") ?? false)
    }.map { entry in entry.filter { $0.key == "id" || $0.key == "at" } }
    captain["log"] = log
    captain["readCount"] = log.count
    json["captain"] = captain
    return try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: json))
}
