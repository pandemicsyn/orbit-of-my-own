import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private typealias Object = [String: Any]
private let mars = "station.mars-arcadia-exchange"
private let ceres = "station.ceres-mining-one"

/// One private Mars → Ceres errand with three named endings and no
/// industrial effect, the shape a career-gated continuation must take.
private func errand(_ id: String, when gate: Object, endings prefix: String = "",
                    from origin: String = mars, to destination: String = ceres,
                    cargo: String = "commodity.machinery", quantity: Int = 2) -> Object {
    func outcome(_ message: String, _ ending: String) -> Object { ["message": message, "ending": prefix + ending] }
    return [
        "id": id, "title": "A familiar name", "when": gate,
        "contacts": [["id": "noor", "name": "Noor Achebe", "role": "Dispatcher, Ceres Mining One"]],
        "steps": [[
            "id": "letter", "sender": "noor", "days": 240,
            "message": "Heard you were flying again. The shop on Ceres needs two crates of pump parts from Mars.",
            "jobs": [[
                "id": "parts", "sender": "noor", "name": "Shop spares", "origin": origin, "destination": destination,
                "commodity": cargo, "quantity": quantity, "payment": 900, "bonus": 120,
                "delivered": outcome("The crates came in on time. Noor bought the round.", "kept")
            ]],
            "declined": outcome("Noor found another ship and said to call when you were back.", "passed"),
            "missed": outcome("The shop closed for the season without the spares.", "lapsed")
        ]]
    ]
}

private func pack(_ campaigns: [Object], namespace: String = "ceres.letters", revision: Int = 1) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "schemaVersion": 1, "namespace": namespace, "revision": revision, "title": "Letters from Ceres",
        "stories": [], "campaigns": campaigns
    ] as Object)
}

private let ceresPort = StationID(rawValue: ceres), marsPort = StationID(rawValue: mars)

private extension OrderTestRun {
    /// A licensed career with real history: its signed first dispatch, then
    /// spot trades until the sixth paid trip opens the captain's own letter.
    static func career(_ origin: CaptainOrigin) throws -> Self {
        var run = try OrderTestRun(sellSpare: false, origin: origin)
        let opening = try #require(run.state.firstDispatch(in: run.catalog))
        let aboard = run.state.player.boardedShip?.cargo[opening.commodity] ?? 0
        if aboard < opening.quantity {
            try run.send(.buy(commodity: opening.commodity, quantity: opening.quantity - aboard, station: ceresPort, ship: run.ship))
        }
        run.topUp()
        try run.send(.signAndDepart(offer: opening.id, burnProfile: .economy, ship: run.ship))
        try run.send(.advanceTime(to: #require(run.state.activeJourney?.arrivesAt)))
        // An origin without a life (the dockworker control) runs to the belt
        // life's verified gate, so both careers hold the same paid history.
        let threshold = try #require((run.catalog.personalCampaign(for: origin) ?? run.catalog.personalCampaign(for: .beltRat))?.when?.paidTrips)
        while run.state.ledger.paidTrips < threshold {
            try run.spotTrip(to: run.state.player.currentStation == ceresPort ? marsPort : ceresPort)
        }
        return run
    }

    /// Restore against the same catalog, as a relaunch of this build would.
    mutating func restore() throws {
        let copy = try JSONDecoder().decode(GameState.self, from: JSONEncoder().encode(state))
        state = try copy.restored(in: catalog)
    }

    /// Advance the clock, resuming it first if a letter paused it.
    mutating func wait(until time: GameTime) throws {
        if state.isPaused { try send(.setPaused(false)) }
        try send(.advanceTime(to: time))
    }

    mutating func topUp() {
        guard let vessel = state.player.boardedShip, let port = state.player.currentStation,
              vessel.fuelCapacity > vessel.fuel else { return }
        _ = try? send(.refuel(units: vessel.fuelCapacity - vessel.fuel, station: port, ship: ship))
    }

    /// One paid crossing: buy a little of the cheap local good and sell it.
    mutating func spotTrip(to destination: StationID) throws {
        if state.isPaused { try send(.setPaused(false)) }
        let here = try #require(state.player.currentStation)
        for (item, count) in state.player.boardedShip?.cargo ?? [:] where count > 0 {
            _ = try? send(.sell(commodity: item, quantity: count, station: here, ship: ship))
        }
        topUp()
        let item = CommodityID(rawValue: here == ceresPort ? "commodity.ore" : "commodity.machinery")
        try send(.buy(commodity: item, quantity: 3, station: here, ship: ship))
        for _ in 0..<240 where state.activeJourney == nil {
            if (try? send(.depart(destination: destination, burnProfile: .economy, ship: ship))) == nil {
                try send(.advanceTime(to: now.addingDays(1)))
            }
        }
        try send(.advanceTime(to: #require(state.activeJourney?.arrivesAt)))
        try send(.sell(commodity: item, quantity: 3, station: destination, ship: ship))
    }

    /// Wait for a personal step to open, reach its pickup and deliver a job.
    mutating func deliverPersonal(_ story: String, job: String) throws {
        let arc = try #require(catalog.personalCampaign(story))
        if let due = state.personalRun(story)?.pending(in: arc)?.date, due > now {
            try wait(until: due)
        }
        let visit = try #require(state.personalRun(story)?.active)
        let step = try #require(arc.step(visit.id))
        let index = try #require(step.jobs.firstIndex { $0.id == job })
        let offer = visit.offers[index]
        if state.player.currentStation != offer.origin { try spotTrip(to: offer.origin) }
        if state.isPaused { try send(.setPaused(false)) }
        for (item, count) in state.player.boardedShip?.cargo ?? [:] where count > 0 && item != offer.commodity {
            try send(.sell(commodity: item, quantity: count, station: offer.origin, ship: ship))
        }
        topUp()
        try flyResponse(offer)
        for _ in 0..<60 where state.personalRun(story)?.visits.first(where: { $0.id == visit.id })?.decision == nil {
            try send(.advanceTime(to: state.activeJourney?.arrivesAt ?? now.addingDays(5)))
        }
        #expect(state.personalRun(story)?.visits.first { $0.id == visit.id }?.decision?.job == job)
    }

    /// Approve any affordable public job at this berth and leave on it.
    mutating func flyPublicRoute() throws {
        let desk = FreightDesk(state: state, catalog: catalog, planner: GameTransferPlanner(transferQuoting: DeterministicTransferCalculator()))
        let plan = try #require(desk.jobs.lazy.filter { $0.offer.eventID == nil }.compactMap(\.best)
            .first { $0.affordable && $0.forecast.net > 0 })
        try send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship))
    }

    mutating func leave() throws {
        for _ in 0..<120 where state.activeJourney == nil { try send(.advanceTime(to: now.addingDays(1))) }
        #expect(state.activeJourney != nil)
    }

    /// Any water contract to Mars, sized for the ship at the berth.
    mutating func deliverWater() throws {
        let water = CommodityID(rawValue: "commodity.water")
        if state.isPaused { try send(.setPaused(false)) }
        let port = try #require(state.player.currentStation)
        let size = try #require(catalog.commodities[water]?.cargoUnitsPerItem)
        let aboard = state.player.boardedShip?.cargo[water] ?? 0
        let room = (state.player.boardedShip.map { catalog.availableVolume(on: $0, for: water) } ?? 0) / size + aboard
        let job = try #require(state.board.offers.first {
            $0.destination.rawValue == mars && $0.commodity == water && $0.quantity <= room
        })
        if job.quantity > aboard { try send(.buy(commodity: water, quantity: job.quantity - aboard, station: port, ship: ship)) }
        if let tank = state.player.boardedShip, tank.fuel < tank.fuelCapacity {
            try send(.refuel(units: tank.fuelCapacity - tank.fuel, station: port, ship: ship))
        }
        try send(.signAndDepart(offer: job.id, burnProfile: .economy, ship: ship))
        try send(.advanceTime(to: #require(state.activeJourney?.arrivesAt)))
    }

    mutating func fund(_ amount: Int) {
        state.player.credits += amount
        state.ledger.cash.spotSales += amount
    }
}

private func run(_ id: String, in state: GameState) -> CampaignRun? {
    state.campaigns.first { $0.source.story == id }
}

struct CareerConditionTests {
    @Test func privateConditionsAreCheckedAgainstTheCatalogNeverTheCaptain() throws {
        let base = GameContent.newCareer.catalog
        #expect(base.personalCampaigns.map(\.id) == ["family", "watch", "belt"])
        let accepted: [Object] = [
            ["paidTrips": 25], ["collected": "hull.mule"], ["commission": ["id": "vale"]],
            ["commission": ["id": "vale", "deliveries": 3]], ["personal": ["story": "family", "result": "both-boats"]],
            ["personal": ["story": "belt", "result": "split-terms"], "origin": "beltRat"],
            ["commission": ["id": "family"], "origin": "ownName"], ["commission": ["id": "vale"], "origin": "beltRat"],
            ["commission": ["id": "family"], "personal": ["story": "family", "result": "both-boats"]],
            ["commission": ["id": "vale"], "personal": ["story": "belt", "result": "regular-money"]],
            ["paidTrips": 40, "collected": "hull.cicada", "origin": "beltRat"]
        ]
        for gate in accepted { _ = try base.installingContent(pack([errand("note", when: gate)])) }
        let rejected: [(Object, String)] = [
            (["paidTrips": 0], "paidTrips"), (["paidTrips": 10_001], "paidTrips"),
            (["collected": "hull.invented"], "collected"), (["collected": ""], "collected"),
            (["commission": ["id": "invented"]], "commission.id"),
            (["commission": ["id": "vale", "deliveries": 4]], "commission.deliveries"),
            (["commission": ["id": "finch", "deliveries": 0]], "commission.deliveries"),
            (["personal": ["story": "rival", "result": "both-boats"]], "personal.story"),
            (["personal": ["story": "orbit.lives/family", "result": "both-boats"]], "personal.story"),
            (["personal": ["story": "watch", "result": "both-boats"]], "personal.result"),
            (["personal": ["story": "family", "result": "invented"]], "personal.result"),
            (["personal": ["story": "family", "result": "both-boats"], "origin": "beltRat"], "when.origin"),
            (["personal": ["story": "watch", "result": "station-kept"], "origin": "ownName"], "when.origin"),
            (["commission": ["id": "family"], "origin": "beltRat"], "when.origin"),
            // No stated origin, but the story implies one the customer never meets.
            (["commission": ["id": "family"], "personal": ["story": "belt", "result": "regular-money"]], "when.commission.id"),
            (["commission": ["id": "family", "deliveries": 1], "personal": ["story": "watch", "result": "station-kept"]], "when.commission.id"),
            // A malformed story still reports at its own field first.
            (["commission": ["id": "family"], "personal": ["story": "rival", "result": "regular-money"]], "when.personal.story"),
            (["commission": ["id": "family"], "personal": ["story": "belt", "result": "invented"]], "when.personal.result"),
            (["commission": ["id": "family", "deliveries": 2], "personal": ["story": "belt", "result": "regular-money"]], "when.commission.deliveries"),
            (["collectedHull": "hull.mule"], "when.collectedHull"),
            (["commission": ["id": "vale", "stage": "trusted"]], "commission.stage"),
            (["personal": ["story": "family"]], "personal.result")
        ]
        for (gate, field) in rejected {
            #expect {
                try base.installingContent(pack([errand("note", when: gate)]))
            } throws: { ($0 as? ContentError)?.field.hasSuffix(field) == true }
        }
        #expect {
            try base.installingContent(pack([errand("note", when: [
                "commission": ["id": "family"], "personal": ["story": "belt", "result": "regular-money"]])]))
        } throws: { ($0 as? ContentError)?.detail.contains("belt story reaches only beltRat") == true }
        #expect {
            try base.installingContent(pack([errand("note", when: [
                "commission": ["id": "invented"], "personal": ["story": "belt", "result": "regular-money"]])]))
        } throws: { ($0 as? ContentError).map { $0.field.hasSuffix("when.commission.id") && $0.detail == "Unknown private commission." } == true }
        // Without the native stories the reference is simply unknown.
        var bare = base
        bare.lives = nil
        #expect(throws: ContentError.self) {
            try bare.installingContent(pack([errand("note", when: ["personal": ["story": "family", "result": "both-boats"]])]))
        }
        // Spoofing the built-in namespace is refused before any condition.
        #expect(throws: ContentError.self) {
            try GameContent.newCareer.catalog.installingContent(
                pack([errand("family", when: ["deliveries": 1])], namespace: "orbit.lives", revision: 2))
        }
        // A private gate, directly or through a later ending, cannot drive
        // a public industrial change that an observer could watch for.
        var loud = errand("note", when: ["collected": "hull.mule"])
        var steps = try #require(loud["steps"] as? [Object])
        steps[0]["industry"] = ["site": "arcadia.works", "status": "reduced"]
        loud["steps"] = steps
        #expect { try base.installingContent(pack([loud])) } throws: {
            ($0 as? ContentError)?.field == "campaigns[0].when"
        }
        var chained = loud
        chained["id"] = "sequel"
        chained["when"] = ["ending": ["campaign": "note", "result": "kept"]]
        #expect { try base.installingContent(pack([errand("note", when: ["paidTrips": 10]), chained])) } throws: {
            ($0 as? ContentError)?.field == "campaigns[1].when"
        }
        // The same public gate keeps its existing industrial powers.
        loud["when"] = ["deliveries": 1]
        _ = try base.installingContent(pack([loud]))

        // A later revision cannot make a private campaign public, or give
        // a sequel of it an industrial effect, once a revision is installed.
        let installed = try GameContent.newCareer.catalog.installingContent(
            pack([errand("note", when: ["collected": "hull.mule"])]))
        var opened = loud
        opened["id"] = "note"
        opened["when"] = ["deliveries": 1]
        #expect { try installed.installingContent(pack([opened], revision: 2)) } throws: {
            ($0 as? ContentError)?.field == "campaigns[0].when"
        }
        var sequel = loud
        sequel["id"] = "sequel"
        sequel["when"] = ["ending": ["campaign": "note", "result": "kept"]]
        #expect { try installed.installingContent(pack([errand("note", when: ["deliveries": 1]), sequel], revision: 2)) } throws: {
            ($0 as? ContentError)?.field == "campaigns[1].when"
        }
        // The other direction is allowed once the industry is gone.
        let industrial = try GameContent.newCareer.catalog.installingContent(pack([loud]))
        _ = try industrial.installingContent(pack([errand("note", when: ["collected": "hull.mule"])], revision: 2))
        let quiet = try installed.installingContent(pack([errand("note", when: ["deliveries": 1])], revision: 2))
        #expect(quiet.isPrivatelyGated(try #require(quiet.currentPacks.first { $0.id == "ceres.letters" }?.campaigns.first)))
    }

    @Test func aNewHullOpensACollectorLetterThatSurvivesAnImmediateReload() throws {
        var game = try OrderTestRun()
        try game.openWire()
        let starter = try #require(game.state.player.boardedShip?.hull.rawValue)
        game.catalog = try game.catalog.installingContent(pack([
            errand("collector", when: ["collected": "hull.mule", "paidTrips": 25]),
            errand("first-hull", when: ["collected": starter])
        ]))
        try game.state.beginCampaigns(catalog: game.catalog)
        #expect(run("first-hull", in: game.state)?.active != nil)
        #expect(run("collector", in: game.state) == nil)
        for _ in 0..<25 { try game.state.ledger.recordOtherPaidTrip() }
        let mule = try #require(game.catalog.hulls[ShipHullID(rawValue: "hull.mule")])
        game.fund(mule.price + 20_000)
        game.state.player.ownedShips[game.ship]?.lots = []
        try game.coldLoad()
        #expect(run("collector", in: game.state) == nil)
        let quote = try game.state.purchaseQuote(for: mule.id, trading: game.ship, catalog: game.catalog)
        try game.send(.purchase(quote))
        let letter = try #require(run("collector", in: game.state))
        #expect(letter.eligibleAt == game.now && letter.active?.openedAt == game.now)
        // The traded starter still counts, and the save reloads at once.
        #expect(!game.state.player.ownedShips.values.contains { $0.hull.rawValue == starter })
        let live = game.state
        try game.coldLoad()
        #expect(game.state == live)
        #expect(run("first-hull", in: game.state)?.active != nil)
        // A qualifying pack without its history is still a damaged save.
        var erased = game
        erased.state.campaignHistory?.removeAll { $0.source.story == "collector" }
        #expect(throws: OfflineReconciliationError.self) { try erased.coldLoad() }
    }

    @Test func everyWayABeltStoryEndsOpensOnlyTheContinuationWrittenForIt() throws {
        var start = try OrderTestRun.career(.beltRat)
        #expect(start.state.player.currentStation == ceresPort)
        let letter = try #require(start.state.personalRun("belt")?.active)
        #expect(letter.id == "berth-window")
        start.catalog = try start.catalog.installingContent(pack([
            errand("regular", when: ["personal": ["story": "belt", "result": "regular-money"]], endings: "r-"),
            errand("plate", when: ["personal": ["story": "belt", "result": "the-plate"]], endings: "p-"),
            errand("clinic", when: ["personal": ["story": "belt", "result": "split-terms"], "origin": "beltRat"], endings: "c-")
        ]))
        try start.state.beginCampaigns(catalog: start.catalog)
        #expect(start.state.campaigns.map(\.id) == ["orbit.lives/belt"])
        func letters(_ game: OrderTestRun) -> [String] {
            game.state.campaigns.filter { !$0.source.isPersonal }.map(\.source.story)
        }

        // Turning Orla down twice: the corvid offer, then regular money.
        var declined = start
        try declined.send(.declineCampaign("orbit.lives/belt", step: "berth-window"))
        #expect(letters(declined).isEmpty)
        let arc = try #require(start.catalog.personalCampaign("belt"))
        let corvid = try #require(declined.state.personalRun("belt")?.pending(in: arc))
        #expect(corvid.step.id == "corvid")
        try declined.wait(until: corvid.date)
        try declined.send(.declineCampaign("orbit.lives/belt", step: "corvid"))
        #expect(declined.state.personalRun("belt")?.ending(in: declined.catalog) == "regular-money")
        #expect(letters(declined) == ["regular"])
        #expect(run("regular", in: declined.state)?.eligibleAt == declined.now)
        try declined.restore()
        try declined.coldLoad()

        // Silence through both deadlines settles the plate, on the second deadline.
        var ignored = start
        try ignored.wait(until: letter.deadline)
        let missed = try #require(ignored.state.personalRun("belt")?.pending(in: arc))
        try ignored.wait(until: missed.date.addingDays(700))
        let lapse = try #require(ignored.state.personalRun("belt")?.visits.last?.decision)
        #expect(lapse.reason == .missed && ignored.state.personalRun("belt")?.ending(in: ignored.catalog) == "the-plate")
        #expect(letters(ignored) == ["plate"] && run("plate", in: ignored.state)?.eligibleAt == lapse.at)
        try ignored.restore()

        // Carrying water for Luz three times reaches the split terms.
        var carried = start
        try carried.deliverPersonal("belt", job: "luz-water")
        try carried.deliverPersonal("belt", job: "three-year-ice")
        #expect(letters(carried).isEmpty)
        try carried.deliverPersonal("belt", job: "clinic-water")
        let settled = try #require(carried.state.personalRun("belt")?.visits.last?.decision)
        #expect(carried.state.personalRun("belt")?.ending(in: carried.catalog) == "split-terms")
        #expect(carried.state.personalRun("belt")?.visits.map(\.id) == ["berth-window", "luz-season", "strike"])
        #expect(letters(carried) == ["clinic"] && run("clinic", in: carried.state)?.eligibleAt == settled.at)
        let live = carried.state
        try carried.restore()
        #expect(carried.state == live)
        try carried.coldLoad()
        #expect(carried.state == live)
    }

    @Test func aFamilyRelationshipOpensItsLetterWhenTheRegistryAwardsIt() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .ownName)
        game.catalog = try game.catalog.installingContent(pack([
            errand("regular", when: ["commission": ["id": "family"], "paidTrips": 2], endings: "r-")
        ]))
        try game.deliverWater()
        try game.spotTrip(to: ceresPort)
        #expect(game.state.captain?.received("family") == false && run("regular", in: game.state) == nil)
        // An older build without the family letter: the upgrade awards it
        // on load and opens the waiting relationship at that checkpoint.
        var upgraded = game
        let registry = try #require(game.catalog.registry)
        upgraded.catalog.registry = MerchantRegistry(
            homes: registry.homes, earth: registry.earth, ceres: registry.ceres, venus: registry.venus,
            mail: registry.mail, postcardPrompt: registry.postcardPrompt,
            milestones: registry.milestones.filter { !["family", "helpedFamily"].contains($0.id.rawValue) },
            commissions: registry.commissions)
        try upgraded.deliverWater()
        #expect(upgraded.state.captain?.received("family") == false && run("regular", in: upgraded.state) == nil)
        upgraded.catalog = game.catalog
        try upgraded.restore()
        #expect(upgraded.state.captain?.received("family") == true)
        #expect(run("regular", in: upgraded.state)?.eligibleAt == upgraded.now)
        try upgraded.restore()
        // In play, the second delivery to Mars earns it and opens the letter.
        try game.deliverWater()
        #expect(game.state.captain?.received("family") == true)
        let regular = try #require(run("regular", in: game.state))
        #expect(game.state.captain?.log.first { $0.id == "family" }?.at == regular.eligibleAt)
        #expect(game.state.personalRuns.isEmpty, "Two paid trips are not yet the captain's own letter.")
        try game.restore()
    }

    @Test func anApprovedRouteRehearsesAPrivateCampaignTheSameWhetherItIsSignedOrAbsent() throws {
        let gate: Object = ["paidTrips": 6, "origin": "beltRat"]
        let draft = try pack([errand("ore", when: gate, from: ceres, to: mars, cargo: "commodity.ore", quantity: 3)])
        // A belt captain who qualifies, signs the private job and is flying it.
        var signed = try OrderTestRun.career(.beltRat)
        signed.catalog = try signed.catalog.installingContent(draft)
        try signed.state.beginCampaigns(catalog: signed.catalog)
        let job = try #require(run("ore", in: signed.state)?.active?.offers.first)
        try signed.flyResponse(job)
        try signed.leave()
        #expect(signed.state.activeJourney?.manifest.contract == job && signed.state.orders.active != nil)
        // A dockworker who never qualifies, flying an approved public route.
        var absent = try OrderTestRun.career(.dockworker)
        absent.catalog = try absent.catalog.installingContent(draft)
        try absent.state.beginCampaigns(catalog: absent.catalog)
        #expect(run("ore", in: absent.state) == nil)
        try absent.flyPublicRoute()
        try absent.leave()
        #expect(absent.state.orders.active != nil)

        let revision = try pack([errand("ore", when: gate, from: ceres, to: mars, cargo: "commodity.ore", quantity: 3)], revision: 2)
        func shape(_ game: OrderTestRun) throws -> (warnings: [String], branches: [String]) {
            let before = game.state
            let report = try #require(game.state.simulateContent(revision, catalog: game.catalog).first)
            #expect(game.state == before)
            #expect(report.orders == nil)
            let branches = (report.branches ?? []).map { "\($0.step) \($0.action) \($0.job ?? "-") \($0.ending ?? "-") \($0.warnings)" }
            return (report.warnings ?? [], branches)
        }
        let one = try shape(signed), other = try shape(absent)
        #expect(one.warnings == other.warnings && one.branches == other.branches)
        #expect(one.branches.count == 3)
        #expect(one.warnings.contains { $0.hasPrefix("Approved routes are not replayed") })
        for leak in ["already started", "signed", "active", "qualif", "eligible", "in flight"] {
            #expect(!one.warnings.joined().localizedCaseInsensitiveContains(leak))
        }
    }

    @Test func aRehearsalCannotTellWhetherAPrivateGateEverHeld() throws {
        var game = try OrderTestRun()
        try game.openWire()
        let starter = try #require(game.state.player.boardedShip?.hull.rawValue)
        let gate: Object = ["collected": starter, "paidTrips": 2]
        game.catalog = try game.catalog.installingContent(pack([errand("note", when: gate)]))
        // Two careers that differ only in a private fact: one more paid trip.
        var never = game
        try game.state.ledger.recordOtherPaidTrip()
        try game.state.beginCampaigns(catalog: game.catalog)
        try never.state.beginCampaigns(catalog: never.catalog)
        #expect(run("note", in: game.state) != nil)
        #expect(run("note", in: never.state) == nil)
        #expect(game.state.board.offers.count > never.state.board.offers.count)
        let revision = try pack([errand("note", when: gate)], revision: 2)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let started = try #require(game.state.simulateContent(revision, catalog: game.catalog).first)
        let fresh = try #require(never.state.simulateContent(revision, catalog: never.catalog).first)
        #expect(try encoder.encode(started) == encoder.encode(fresh))
        #expect(started.branches?.count == 3)
        #expect(started.warnings?.contains { $0.hasPrefix("An installed revision defines this campaign") } == true)
        #expect(started.warnings?.contains { $0.hasPrefix("Private career conditions") } == true)
        #expect(started.warnings?.contains { $0.hasPrefix("This campaign has already started") } == false)
        #expect(started.orders == nil && started.warnings?.contains { $0.hasPrefix("Approved routes are not replayed") } == true)
        // A rehearsal awards nothing and leaves the career untouched.
        let before = game.state
        _ = try game.state.simulateContent(try pack([errand("later", when: ["collected": "hull.gantry"])],
                                                   namespace: "ceres.later"), catalog: game.catalog)
        #expect(game.state == before)

        // Existing public gates keep the direct notice that tooling relies on.
        var family = try OrderTestRun()
        family.catalog = try family.catalog.installingContent(GameContent.familyBusiness())
        try family.openWire()
        let text = String(decoding: try GameContent.familyBusiness(), as: UTF8.self)
            .replacingOccurrences(of: "\"revision\": 1", with: "\"revision\": 2")
        let report = try #require(family.state.simulateContent(Data(text.utf8), catalog: family.catalog).first)
        #expect(report.warnings?.contains("This campaign has already started. Installing a revision will not restart it.") == true)
    }
}

extension CareerConditionTests {
    /// The published skill sample validates against the shipped catalog and
    /// rehearses every branch without reading or changing this career.
    @Test func theFamiliarHullSampleValidatesAndRehearsesEveryBranch() throws {
        let project = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { path, _ in path.deletingLastPathComponent() }
        let sample = try Data(contentsOf: project.appendingPathComponent(
            ".agents/skills/orbit-game-master/references/familiar-hull.json"))
        var game = try OrderTestRun()
        try game.openWire()
        let catalog = try game.catalog.installingContent(sample)
        #expect(catalog.currentPacks.contains { $0.id == "ceres.familiar-hull" })
        let start = game.state
        let reports = try game.state.simulateContent(sample, catalog: game.catalog)
        #expect(reports.count == 2)
        let berth = try #require(reports.first)
        #expect(berth.branches?.count == 7)
        #expect(Set(berth.branches?.compactMap(\.ending) ?? []) ==
                ["passed-over", "quiet-season", "crew-first", "buyers-first", "split-shift", "strike-vote"])
        #expect(berth.branches?.filter { $0.action == .delivered }.allSatisfy { !$0.flights.isEmpty } == true)
        #expect(reports.allSatisfy { $0.warnings?.contains { $0.hasPrefix("Private career conditions") } == true })
        #expect(game.state == start)
        // Installed, it waits privately: this dockworker owns no Mule yet.
        game.catalog = catalog
        try game.state.beginCampaigns(catalog: game.catalog)
        #expect(game.state.campaigns.isEmpty)
        try game.coldLoad()
    }
}
