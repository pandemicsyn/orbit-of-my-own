import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let ore = CommodityID(rawValue: "commodity.ore")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let day = CoreLoopCommandHandler.gameDaySeconds
private let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

/// A stand-in for the author's CaptainLives.json. It uses the same document
/// shape and gates, never ships in the bundle and is only installed here.
private let fixture = """
{
  "schemaVersion": 1, "namespace": "orbit.lives", "revision": 1, "title": "Captain's lives",
  "stories": [],
  "campaigns": [
    {
      "id": "family", "title": "Under my own name", "when": { "origin": "ownName", "paidTrips": 6 },
      "contacts": [
        { "id": "mara", "name": "Mara", "role": "Your mother · Tern, family freighter" },
        { "id": "jo", "name": "Jo", "role": "Your cousin · Wren, family freighter" }
      ],
      "steps": [
        {
          "id": "invoice", "sender": "mara", "days": 540,
          "message": "We framed your first invoice. Tern has a load of ore waiting for Mars if you have room.",
          "jobs": [{
            "id": "frame", "sender": "mara", "name": "Family ore",
            "origin": "station.ceres-mining-one", "destination": "station.mars-arcadia-exchange",
            "commodity": "commodity.ore", "quantity": 8, "payment": 780, "bonus": 145,
            "delivered": { "message": "The ore made it. Jo wants a word about the season.", "next": "season" }
          }],
          "declined": { "message": "We found another hauler. Fly safe.", "ending": "own-way" },
          "missed": { "message": "The ore sat on the dock all year.", "ending": "quiet-year" }
        },
        {
          "id": "season", "sender": "jo", "delayDays": 30, "days": 460,
          "message": "A bad season. Wren needs spares at Ceres, or we sell her at Earth.",
          "jobs": [
            {
              "id": "spares", "sender": "jo", "name": "Wren spares",
              "origin": "station.mars-arcadia-exchange", "destination": "station.ceres-mining-one",
              "commodity": "commodity.machinery", "quantity": 2, "payment": 1150, "bonus": 180,
              "delivered": { "message": "Wren is flying again.", "ending": "afloat" }
            },
            {
              "id": "earth", "sender": "jo", "name": "Wren sale papers",
              "origin": "station.mars-arcadia-exchange", "destination": "station.earth-luna-gateway",
              "commodity": "commodity.machinery", "quantity": 2, "payment": 1280, "bonus": 200,
              "delivered": { "message": "Wren has a new owner.", "ending": "sold" }
            }
          ],
          "declined": { "message": "We laid Wren up for the year.", "ending": "laid-up" },
          "missed": { "message": "Wren went to auction.", "ending": "lost" }
        }
      ]
    },
    {
      "id": "watch", "title": "Off watch", "when": { "origin": "offWatch", "paidTrips": 6 },
      "contacts": [{ "id": "tamsin", "name": "Tamsin", "role": "Former watchmate · Terran Navy" }],
      "steps": [{
        "id": "gardens", "sender": "tamsin", "days": 540,
        "message": "I put in my papers. Carry my discharge mail to Mars?",
        "jobs": [{
          "id": "papers", "sender": "tamsin", "name": "Discharge papers",
          "origin": "station.ceres-mining-one", "destination": "station.mars-arcadia-exchange",
          "commodity": "commodity.mail", "quantity": 2, "payment": 970, "bonus": 190,
          "delivered": { "message": "I'm a civilian.", "ending": "civilian" }
        }],
        "declined": { "message": "I'll stay on another tour.", "ending": "stayed" },
        "missed": { "message": "The papers expired.", "ending": "expired" }
      }]
    },
    {
      "id": "belt", "title": "Belt rat", "when": { "origin": "beltRat", "paidTrips": 6 },
      "contacts": [{ "id": "orla", "name": "Orla", "role": "Dispatcher · Ceres docks" }],
      "steps": [{
        "id": "shipment", "sender": "orla", "days": 460,
        "message": "The miners and the buyers both want the next run. Pick one.",
        "jobs": [
          {
            "id": "miners", "sender": "orla", "name": "Miners' ore",
            "origin": "station.ceres-mining-one", "destination": "station.mars-arcadia-exchange",
            "commodity": "commodity.ore", "quantity": 8, "payment": 780, "bonus": 145,
            "delivered": { "message": "The miners kept their jobs.", "ending": "miners" }
          },
          {
            "id": "buyers", "sender": "orla", "name": "Buyers' mail",
            "origin": "station.ceres-mining-one", "destination": "station.mars-arcadia-exchange",
            "commodity": "commodity.mail", "quantity": 2, "payment": 970, "bonus": 190,
            "delivered": { "message": "The buyers set the season's price.", "ending": "buyers" }
          }
        ],
        "declined": { "message": "Somebody else chose.", "ending": "neutral" },
        "missed": { "message": "Nobody got the run.", "ending": "idle" }
      }]
    }
  ]
}
"""

/// The bundled catalog without any shipped edition, and with the fixture.
private let bare: GameCatalog = {
    var catalog = GameContent.newCareer.catalog
    catalog.lives = nil
    return catalog
}()
private let lives = try! bare.installingLives(Data(fixture.utf8))

/// The resource exactly as the app bundles it.
private func bundledLives() throws -> Data {
    let package = (0..<3).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
    return try Data(contentsOf: package.appendingPathComponent("Sources/GameContent/Resources/CaptainLives.json"))
}

private struct Wall: UnixWallClock {
    let seconds: Int64
    func nowUnixSeconds() -> Int64 { seconds }
}

private extension OrderTestRun {
    /// A licensed career whose sixth paid trip ends at Ceres: the signed
    /// first dispatch, then five spot trades that each sell one unit.
    static func career(_ origin: CaptainOrigin, catalog: GameCatalog = lives, trips: Int = 6) throws -> Self {
        var run = try OrderTestRun(origin: origin)
        run.catalog = catalog
        // Off Watch opens with a passenger passage. That captain reaches the
        // sixth trip by spot trading alone; the others start with signed freight.
        let dispatched = origin != .offWatch
        if dispatched {
            let opening = try #require(run.state.firstDispatch(in: catalog))
            let aboard = run.state.player.boardedShip?.cargo[opening.commodity] ?? 0
            if aboard < opening.quantity {
                try run.send(.buy(commodity: opening.commodity, quantity: opening.quantity - aboard, station: ceres, ship: run.ship))
            }
            let vessel = try #require(run.state.player.boardedShip)
            if vessel.fuelCapacity > vessel.fuel {
                try run.send(.refuel(units: vessel.fuelCapacity - vessel.fuel, station: ceres, ship: run.ship))
            }
            try run.send(.signAndDepart(offer: opening.id, burnProfile: .economy, ship: run.ship))
            try run.send(.advanceTime(to: #require(run.state.activeJourney?.arrivesAt)))
            #expect(run.state.ledger.paidTrips == 1 && run.state.ledger.completedJobs == 1)
        }
        for _ in (dispatched ? 1 : 0)..<trips {
            try run.spotTrip(to: run.state.player.currentStation == ceres ? mars : ceres)
        }
        return run
    }

    mutating func spotTrip(to destination: StationID, sell: Bool = true) throws {
        let here = try #require(state.player.currentStation)
        let vessel = try #require(state.player.boardedShip)
        if vessel.fuelCapacity > vessel.fuel {
            try send(.refuel(units: vessel.fuelCapacity - vessel.fuel, station: here, ship: ship))
        }
        // Ore is cheap at Ceres and machinery at Mars, so each crossing pays.
        let item = here == ceres ? ore : machinery
        let units = 3
        try send(.buy(commodity: item, quantity: units, station: here, ship: ship))
        // A small tank waits for a closer approach rather than buying more range.
        for _ in 0..<240 where state.activeJourney == nil {
            if (try? send(.depart(destination: destination, burnProfile: .economy, ship: ship))) == nil {
                try send(.advanceTime(to: now.addingDays(1)))
            }
        }
        try send(.advanceTime(to: #require(state.activeJourney?.arrivesAt)))
        if sell { try send(.sell(commodity: item, quantity: units, station: destination, ship: ship)) }
    }

    /// Save, decode and reconcile against the bundled catalog plus lives.
    mutating func reload(days: Int64 = 0, until time: GameTime? = nil, base: GameCatalog = lives) throws {
        let seconds = time.map { $0.elapsedSeconds - state.currentTime.elapsedSeconds } ?? days * day
        let save = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(save))
        #expect(copy.contentPacks?.contains { $0.id.hasPrefix("orbit.lives") } == false)
        let summary = try OfflineReconciler(clock: Wall(seconds: seconds), gameSecondsPerRealSecond: 1,
                                            maxOfflineGameSeconds: 4_000 * day)
            .reconcile(copy, catalog: base, commandHandler: engine)
        state = summary.state
        catalog = summary.catalog
    }

    var family: CampaignRun? { state.personalRun("family") }
}

struct CaptainLivesTests {
    @Test func theBuiltInEditionStaysOutOfThePackLibraryAndCannotBeImpersonated() throws {
        let base = bare
        #expect(base.personalCampaigns.isEmpty && base.personalCampaign("family") == nil)
        #expect(GameContent.newCareer.catalog.personalCampaigns.map(\.id) == ["family", "watch", "belt"])
        #expect(GameContent.coreLoop.catalog.lives == nil, "Unlicensed fixtures never receive personal mail.")
        #expect(lives.contentPacks == base.contentPacks)
        #expect(lives.personalCampaigns.map(\.id) == ["family", "watch", "belt"])
        #expect(lives.personalCampaign("orbit.lives/watch")?.title == "Off watch")
        #expect(lives.personalCampaign(for: .beltRat)?.id == "belt")
        #expect(lives.personalCampaign(for: .dockworker) == nil)
        let family = StoryReference(namespace: "orbit.lives", revision: 1, story: "family")
        #expect(lives.campaign(family)?.steps.count == 2)
        #expect(lives.campaign(StoryReference(namespace: "orbit.lives", revision: 2, story: "family")) == nil)
        #expect(lives.campaignLane(family.laneID(step: "invoice", job: "frame"))?.payment == 780)

        // Trusted content arrives only through assembly, exactly once, and the
        // real loader takes nothing but the frozen bundled document.
        #expect(throws: ContentError.self) { try lives.installingLives(Data(fixture.utf8)) }
        #expect(throws: ContentError.self) { try bare.installingBundledLives(Data(fixture.utf8)) }
        let shipped = try bare.installingBundledLives(bundledLives())
        #expect(shipped.lives == GameContent.newCareer.catalog.lives)
        #expect(shipped.lives?.checksum == CaptainLives.publishedChecksum)
        #expect(throws: ContentError.self) { try base.installingContent(Data(fixture.utf8)) }
        for (old, bad) in [("\"revision\": 1", "\"revision\": 2"),
                           ("\"namespace\": \"orbit.lives\"", "\"namespace\": \"orbit.salvage\""),
                           ("\"origin\": \"offWatch\"", "\"origin\": \"ownName\""),
                           ("\"id\": \"belt\"", "\"id\": \"strike\""),
                           ("\"origin\": \"beltRat\", \"paidTrips\": 6", "\"origin\": \"beltRat\""),
                           ("\"days\": 460,\n        \"message\": \"The miners", "\"days\": 460, \"industry\": { \"site\": \"arcadia.works\", \"status\": \"reduced\" },\n        \"message\": \"The miners"),
                           ("\"payment\": 780", "\"payment\": 90000")] {
            #expect(throws: ContentError.self) { try base.installingLives(Data(fixture.replacingOccurrences(of: old, with: bad).utf8)) }
        }

        // A save cannot smuggle a richer edition in as a pinned pack.
        let forged = try ContentPin(Data(fixture.replacingOccurrences(of: "\"payment\": 780", with: "\"payment\": 900").utf8))
        #expect(throws: ContentError.self) { try lives.resolving(lives.contentPacks + [forged]) }
        var run = try OrderTestRun.career(.ownName)
        var save = SaveEnvelope(savedAtUnixSeconds: 0, state: run.state, catalog: run.catalog)
        save.contentPacks = (save.contentPacks ?? []) + [forged]
        #expect(throws: OfflineReconciliationError.self) {
            try OfflineReconciler(clock: Wall(seconds: 0)).reconcile(save, catalog: lives, commandHandler: engine)
        }
        try run.reload()
    }

    @Test(arguments: [CaptainOrigin.ownName, .offWatch, .beltRat])
    func eachOriginHearsFromItsOwnPeopleOnceAtTheSixthPaidTrip(_ origin: CaptainOrigin) throws {
        var run = try OrderTestRun.career(origin, trips: 5)
        #expect(run.state.campaigns.isEmpty)
        #expect(run.state.paidTripsBeforePersonalMail(catalog: run.catalog) == 1)
        let here = try #require(run.state.player.currentStation)
        try run.spotTrip(to: here == ceres ? mars : ceres, sell: false)
        #expect(run.state.campaigns.isEmpty, "Docking with unsold cargo is not a paid trip.")
        let sale = run.now
        let unsold = try #require(run.state.player.boardedShip?.cargo.first { $0.key == ore || $0.key == machinery })
        try run.send(.sell(commodity: unsold.key, quantity: unsold.value, station: #require(run.state.player.currentStation), ship: run.ship))
        #expect(run.state.ledger.paidTrips == 6)
        let arc = try #require(run.catalog.personalCampaign(for: origin))
        let letter = try #require(run.state.personalRuns.first)
        #expect(run.state.campaigns.map(\.id) == ["orbit.lives/" + arc.id])
        #expect(letter.eligibleAt == sale && letter.active?.openedAt == sale && letter.active?.id == arc.steps[0].id)
        #expect(run.state.paidTripsBeforePersonalMail(catalog: run.catalog) == nil)
        #expect(run.state.correspondence.map(\.id) == [letter.id])

        // Saves, offline advancement and later trips never repeat it.
        try run.reload()
        try run.reload(days: 3)
        try run.spotTrip(to: run.state.player.currentStation == ceres ? mars : ceres)
        try run.reload()
        #expect(run.state.campaigns.count == 1 && run.state.personalRuns.first?.visits.count == 1)

        // Other careers never receive another origin's letter.
        let control = try OrderTestRun.career(.dockworker)
        #expect(control.state.campaigns.isEmpty && control.state.paidTripsBeforePersonalMail(catalog: lives) == nil)
        #expect(control.state.personalMailEdition == 1, "Every career with an open wire is checked against the edition.")
    }

    @Test func eachArcOpensAtItsOwnAuthoredThreshold() throws {
        // The shipped edition holds every origin's first letter for six trips.
        #expect(GameContent.newCareer.catalog.personalCampaigns.map { $0.when?.paidTrips } == [6, 6, 6])
        let early = try bare.installingLives(Data(fixture.replacingOccurrences(
            of: "\"origin\": \"ownName\", \"paidTrips\": 6", with: "\"origin\": \"ownName\", \"paidTrips\": 3").utf8))
        var run = try OrderTestRun.career(.ownName, catalog: early, trips: 2)
        #expect(run.state.campaigns.isEmpty && run.state.paidTripsBeforePersonalMail(catalog: early) == 1)
        try run.spotTrip(to: run.state.player.currentStation == ceres ? mars : ceres)
        #expect(run.state.ledger.paidTrips == 3 && run.family?.eligibleAt == run.now)
        #expect(run.state.paidTripsBeforePersonalMail(catalog: early) == nil)
        try run.reload(base: early)
        #expect(run.state.personalRuns.count == 1)
    }

    @Test func aFullPackLibraryKeepsEveryRunBesideThePersonalStory() throws {
        // orbit.salvage holds one of the 32 pins, so 31 packs of four campaigns
        // is the largest library a career can install: 124 public runs, inside
        // the 128 cap even counted with the personal run. The exemption is
        // defensive; this proves the largest real library and its reloads.
        var catalog = lives
        let slots = 32 - catalog.contentPacks.count
        for index in 0..<slots {
            let arcs = (0..<4).map { arc in """
                {"id": "c\(arc)", "title": "Library \(index)-\(arc)", "when": {"deliveries": 1},
                 "contacts": [{"id": "desk", "name": "Desk", "role": "Library clerk"}],
                 "steps": [{"id": "ask", "sender": "desk", "days": 540, "message": "A small favor.",
                   "jobs": [{"id": "run", "sender": "desk", "name": "Favor", "origin": "station.ceres-mining-one",
                     "destination": "station.mars-arcadia-exchange", "commodity": "commodity.ore", "quantity": 8, "payment": 780,
                     "delivered": {"message": "Thanks.", "ending": "done"}}],
                   "declined": {"message": "Fine.", "ending": "no"}, "missed": {"message": "Late.", "ending": "late"}}]}
                """ }
            let pack = """
                {"schemaVersion": 1, "namespace": "library.p\(index)", "revision": 1, "title": "Library \(index)",
                 "stories": [], "campaigns": [\(arcs.joined(separator: ","))]}
                """
            catalog = try catalog.installingContent(Data(pack.utf8))
        }
        #expect(catalog.contentPacks.count == 32)
        var run = try OrderTestRun.career(.ownName, catalog: catalog)
        #expect(run.state.campaigns.count == slots * 4 + 1 && run.state.personalRuns.count == 1)
        try run.reload()
        try run.reload(days: 600)
        #expect(run.state.campaigns.count == slots * 4 + 1)
        #expect(run.family?.ending(in: run.catalog) == "quiet-year")
        // Independent checks still reject a duplicated or forged entry.
        var twice = run
        twice.state.campaignHistory?.append(try #require(run.state.campaigns.first))
        #expect(throws: OfflineReconciliationError.self) { try twice.reload() }
        var doubled = run
        doubled.state.campaignHistory?.append(try #require(run.family))
        #expect(throws: OfflineReconciliationError.self) { try doubled.reload() }
        var lost = run
        lost.state.campaignHistory?.removeFirst()
        #expect(throws: OfflineReconciliationError.self) { try lost.reload() }
    }

    @Test func personalLettersAddWorkWithoutDisplacingPublicOrPrivateOffers() throws {
        let control = try OrderTestRun.career(.ownName, catalog: bare)
        var run = try OrderTestRun.career(.ownName)
        let offer = try #require(run.state.campaignOffers.first)
        #expect(run.state.board.offers.contains(offer))
        #expect(run.state.board.offers.filter { $0 != offer } == control.state.board.offers)
        #expect(run.state.board.offers.contains { $0.commission != nil } == control.state.board.offers.contains { $0.commission != nil })
        #expect(run.state.player == control.state.player && run.state.markets == control.state.markets)
        #expect(run.state.ledger == control.state.ledger && run.state.orders == control.state.orders)

        // Letting it lapse changes the story only. No money, market or order moves.
        var silent = control
        try run.send(.advanceTime(to: run.now.addingDays(1_200)))
        try silent.send(.advanceTime(to: run.now))
        #expect(run.family?.ending(in: run.catalog) == "quiet-year")
        #expect(run.state.player == silent.state.player && run.state.markets == silent.state.markets)
        #expect(run.state.board == silent.state.board && run.state.ledger == silent.state.ledger)
    }

    @Test func declineAndSilenceSettleTheSameInForegroundBackgroundAndALongAbsence() throws {
        let start = try OrderTestRun.career(.ownName)
        let visit = try #require(start.family?.active)

        var declined = start
        try declined.send(.declineCampaign("orbit.lives/family", step: visit.id))
        #expect(declined.family?.ending(in: declined.catalog) == "own-way")
        #expect(declined.state.campaignOffers.isEmpty)
        try declined.reload()
        try declined.reload(days: 900)
        #expect(declined.state.campaigns.count == 1 && declined.family?.visits.count == 1, "A finished story never restarts.")
        #expect(declined.family?.ending(in: declined.catalog) == "own-way")
        declined.reject(.declineCampaign("orbit.lives/family", step: visit.id))
        // An unpaid history cannot be erased to receive the letter again.
        var erased = declined
        erased.state.campaignHistory = []
        #expect(throws: OfflineReconciliationError.self) { try erased.reload() }
        var unstamped = declined
        unstamped.state.personalMailEdition = nil
        #expect(throws: OfflineReconciliationError.self) { try unstamped.reload() }
        // Stripping the stamp with the history still leaves the saved read
        // receipt, which no career from before personal mail could hold. (In
        // memory the history's didSet would clear it; a save edit does not.)
        var stripped = unstamped
        stripped.state.campaignHistory = []
        stripped.state.captain?.personalMail = unstamped.state.captain?.personalMail
        #expect(stripped.state.carriesPersonalMail)
        #expect(throws: OfflineReconciliationError.self) { try stripped.reload() }
        var future = declined
        future.state.personalMailEdition = 2
        #expect(throws: OfflineReconciliationError.self) { try future.reload() }

        let end = visit.deadline.addingDays(400)
        var background = start
        try background.send(.advanceTime(to: end))
        var foreground = start
        while foreground.now < end {
            try foreground.send(.advanceTime(to: min(end, foreground.now.addingDays(7))))
        }
        var absent = start
        try absent.reload(days: (end.elapsedSeconds - start.now.elapsedSeconds) / day)
        var split = start
        try split.send(.advanceTime(to: visit.deadline.addingDays(-1)))
        try split.reload(days: 401)
        for other in [foreground, absent, split] { #expect(other.state == background.state) }
        let decision = try #require(background.family?.visits.first?.decision)
        #expect(decision.reason == .missed && decision.at == visit.deadline)
        #expect(background.family?.ending(in: background.catalog) == "quiet-year")
        #expect(background.state.player.credits == start.state.player.credits)
    }

    @Test func aSaleUnderOrdersOpensTheLetterAtTheSameSecondOnEveryClock() throws {
        var run = try OrderTestRun.career(.ownName, trips: 5)
        #expect(run.state.player.currentStation == mars)
        let date = run.now.addingDays(1)
        let leg = ScheduledLeg(origin: mars, destination: ceres, burn: .economy, departure: date, latestDeparture: date,
                               purchases: [.init(item: machinery, quantity: 3, unitCeiling: 999)], maximumSpend: 2_500,
                               minimumSpotProceeds: 1, spareCargo: .sellUnits(CargoDisposal(selling: [machinery: 3])))
        try run.send(.schedule(.route([leg]), ship: run.ship))
        let end = run.now.addingDays(400)
        var background = run
        try background.send(.advanceTime(to: end))
        var foreground = run
        while foreground.now < end, !foreground.state.isPaused {
            try foreground.send(.advanceTime(to: min(end, foreground.now.addingDays(3))))
        }
        var offline = run
        try offline.reload(days: 400)
        let arrival = try #require(background.state.ledger.latest)
        #expect(background.state.ledger.paidTrips == 6 && arrival.journey.destination == ceres)
        let letter = try #require(background.family)
        #expect(letter.eligibleAt == arrival.journey.arrivesAt)
        for other in [foreground, offline] { #expect(other.state == background.state) }
    }

    @Test func aBeltReturnIsAPaidTripThatOpensTheLetterAtTheHub() throws {
        var run = try OrderTestRun.career(.beltRat, trips: 4)
        #expect(run.state.player.currentStation == ceres && run.state.ledger.paidTrips == 4)
        for number in 5...6 {
            let claim = try #require(run.state.beltClaim(in: run.catalog))
            if run.now < claim.nextRequest { try run.send(.advanceTime(to: claim.nextRequest)) }
            let shift = try #require(planner.beltForecast(from: run.state, catalog: run.catalog, sellAtClaim: false, burn: .economy).shift)
            try run.send(.startBeltShift(shift))
            if number == 5 {
                try run.send(.advanceTime(to: shift.arrival))
                #expect(run.state.campaigns.isEmpty)
                continue
            }
            var foreground = run
            while foreground.now < shift.arrival {
                try foreground.send(.advanceTime(to: min(shift.arrival, foreground.now.addingDays(1))))
            }
            var offline = run
            try offline.reload(until: shift.arrival.addingDays(1))
            try run.send(.advanceTime(to: shift.arrival))
            #expect(run.state.ledger.paidTrips == 6)
            let letter = try #require(run.state.personalRun("belt"))
            #expect(letter.eligibleAt == shift.arrival && letter.active?.offers.count == 2)
            #expect(run.state.board.offers.filter { $0.eventID != nil } == letter.active?.offers)
            // Both personal jobs run to the belt's buyer. No comparison picks one for the captain.
            let after = planner.beltForecast(from: run.state, catalog: run.catalog, sellAtClaim: false, burn: .economy)
            let follow = try #require(after.direct)
            #expect(follow.plan.offer.map { run.state.campaign(for: $0) == nil } ?? true)
            // An absence ends at the booked return, exactly like live play.
            #expect(offline.now == shift.arrival)
            for other in [foreground, offline] { #expect(other.state == run.state) }
        }
    }

    @Test func aDeliveredJobOpensTheDelayedFollowUpAcrossAColdStart() throws {
        var run = try OrderTestRun.career(.ownName)
        let offer = try #require(run.state.campaignOffers.first)
        #expect(offer.origin == run.state.player.currentStation)
        try run.flyResponse(offer)
        for _ in 0..<120 where run.state.activeJourney == nil { try run.send(.advanceTime(to: run.now.addingDays(1))) }
        let flight = try #require(run.state.activeJourney)
        #expect(flight.manifest.contract == offer)
        // A signed personal job keeps its terms through a mid-flight save.
        try run.reload()
        var live = run
        try live.send(.advanceTime(to: flight.arrivesAt.addingDays(29)))
        try run.reload(days: (flight.arrivesAt.elapsedSeconds - run.now.elapsedSeconds) / day + 29)
        #expect(run.state == live.state)
        let decision = try #require(run.family?.visits.first?.decision)
        #expect(decision.reason == .delivered && decision.job == "frame" && decision.at == flight.arrivesAt)
        #expect(run.state.ledger.voyages.first?.response == decision.receipt)
        #expect(run.state.captain?.work[offer.lane.id]?.count == 1)
        #expect(run.family?.active == nil)

        try run.send(.setPaused(false))
        try run.send(.advanceTime(to: decision.at.addingDays(30)))
        let season = try #require(run.family?.active)
        #expect(season.id == "season" && season.openedAt == decision.at.addingDays(30) && season.offers.count == 2)
        try run.reload()
        try run.send(.declineCampaign("orbit.lives/family", step: "season"))
        #expect(run.family?.ending(in: run.catalog) == "laid-up")
        try run.reload()

        // Removing a paid run, or rewriting its edition, cannot restore.
        var erased = run
        erased.state.campaignHistory = []
        #expect(throws: OfflineReconciliationError.self) { try erased.reload() }
        var forged = run
        let original = try #require(run.family)
        var copy = CampaignRun(source: StoryReference(namespace: "orbit.lives", revision: 2, story: "family"),
                               eligibleAt: original.eligibleAt)
        copy.visits = original.visits
        forged.state.campaignHistory = [copy]
        #expect(throws: OfflineReconciliationError.self) { try forged.reload() }
    }

    @Test func aCareerSavedBeforePersonalMailOpensItsLetterAtTheCheckpoint() throws {
        var old = try OrderTestRun.career(.ownName, catalog: bare)
        #expect(old.state.campaigns.isEmpty && old.state.ledger.paidTrips == 6)
        let checkpoint = old.now
        var resumed = old
        try resumed.reload()
        #expect(old.state.personalMailEdition == nil && resumed.state.personalMailEdition == 1)
        #expect(resumed.family?.eligibleAt == checkpoint && resumed.family?.active?.openedAt == checkpoint)
        try resumed.reload()
        try old.reload(days: 20)
        #expect(old.family?.eligibleAt == checkpoint)
        try resumed.send(.advanceTime(to: checkpoint.addingDays(20)))
        #expect(old.state == resumed.state)

        // Without the edition, the same save still restores unchanged.
        var unchanged = try OrderTestRun.career(.ownName, catalog: bare)
        let before = unchanged.state
        try unchanged.reload(base: bare)
        #expect(unchanged.state == before)
    }

    @Test func aPackAndThePersonalArcRunSideBySide() throws {
        var run = try OrderTestRun.career(.ownName, catalog: lives.installingContent(GameContent.familyBusiness()))
        #expect(run.state.campaigns.map(\.id) == ["arcadia.family/pump", "orbit.lives/family"])
        // An installed pack stays strict: its missing history is never repaired.
        var lost = run
        lost.state.campaignHistory?.removeAll { $0.id == "arcadia.family/pump" }
        #expect(throws: OfflineReconciliationError.self) { try lost.reload() }
        #expect(run.catalog.contentPacks.count == bare.contentPacks.count + 1)
        try run.reload()
        run.catalog = try run.catalog.settingContent("arcadia.family", enabled: false)
        try run.reload()
        try run.send(.declineCampaign("orbit.lives/family", step: "invoice"))
        #expect(run.family?.ending(in: run.catalog) == "own-way")
        #expect(run.state.campaigns.first?.active != nil, "The pack keeps its own letter.")
        try run.reload()
    }
}
