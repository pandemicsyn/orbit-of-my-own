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
private func errand(_ id: String, when gate: Object, endings prefix: String = "") -> Object {
    func outcome(_ message: String, _ ending: String) -> Object { ["message": message, "ending": prefix + ending] }
    return [
        "id": id, "title": "A familiar name", "when": gate,
        "contacts": [["id": "noor", "name": "Noor Achebe", "role": "Dispatcher, Ceres Mining One"]],
        "steps": [[
            "id": "letter", "sender": "noor", "days": 240,
            "message": "Heard you were flying again. The shop on Ceres needs two crates of pump parts from Mars.",
            "jobs": [[
                "id": "parts", "sender": "noor", "name": "Shop spares", "origin": mars, "destination": ceres,
                "commodity": "commodity.machinery", "quantity": 2, "payment": 900, "bonus": 120,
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

/// A stand-in for the native personal story at its stable reference. The
/// engine supplies the real one as a separate native source. Until then the
/// fixture places it where `GameCatalog.campaign(_:)` can resolve it.
private func lives(_ base: GameCatalog) throws -> GameCatalog {
    var document = try #require(JSONSerialization.jsonObject(with: GameContent.familyBusiness()) as? Object)
    var arc = try #require((document["campaigns"] as? [Object])?.first)
    var steps = try #require(arc["steps"] as? [Object])
    var jobs = try #require(steps[0]["jobs"] as? [Object])
    jobs[0]["delivered"] = ["message": "The pump runs again.", "ending": "repaired"]
    steps[0]["jobs"] = jobs
    arc["id"] = "family"
    arc["steps"] = [steps[0]]
    document["namespace"] = "orbit.lives"
    document["title"] = "Under My Own Name"
    document["campaigns"] = [arc]
    var catalog = base
    catalog.contentPacks.append(try ContentPin(JSONSerialization.data(withJSONObject: document)))
    #expect(catalog.personalStory("family")?.endings == ["repaired", "bridge-loan", "breakers"])
    return catalog
}

/// Install beside the stand-in with the same document checks as an import.
private func admit(_ data: Data, to catalog: GameCatalog) throws -> GameCatalog {
    guard catalog.contentPacks.contains(where: { $0.id == Campaign.Trigger.personalNamespace }) else {
        return try catalog.installingContent(data)
    }
    let pin = try ContentPin(data)
    _ = try pin.document.compile(in: catalog)
    var next = catalog
    next.contentPacks.append(pin)
    return next
}

private extension OrderTestRun {
    /// Restore against the same catalog, as a relaunch of this build would.
    mutating func restore() throws {
        let copy = try JSONDecoder().decode(GameState.self, from: JSONEncoder().encode(state))
        state = try copy.restored(in: catalog)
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
        let base = try lives(GameContent.newCareer.catalog)
        let accepted: [Object] = [
            ["paidTrips": 25], ["collected": "hull.mule"], ["commission": ["id": "vale"]],
            ["commission": ["id": "vale", "deliveries": 3]], ["personal": ["story": "family", "result": "bridge-loan"]],
            ["paidTrips": 40, "collected": "hull.cicada", "origin": "beltRat"]
        ]
        for gate in accepted { _ = try admit(pack([errand("note", when: gate)]), to: base) }
        let rejected: [(Object, String)] = [
            (["paidTrips": 0], "paidTrips"), (["paidTrips": 10_001], "paidTrips"),
            (["collected": "hull.invented"], "collected"), (["collected": ""], "collected"),
            (["commission": ["id": "invented"]], "commission.id"),
            (["commission": ["id": "vale", "deliveries": 4]], "commission.deliveries"),
            (["commission": ["id": "finch", "deliveries": 0]], "commission.deliveries"),
            (["personal": ["story": "rival", "result": "bridge-loan"]], "personal.story"),
            (["personal": ["story": "watch", "result": "bridge-loan"]], "personal.story"),
            (["personal": ["story": "family", "result": "invented"]], "personal.result"),
            (["collectedHull": "hull.mule"], "when.collectedHull"),
            (["commission": ["id": "vale", "stage": "trusted"]], "commission.stage"),
            (["personal": ["story": "family"]], "personal.result")
        ]
        for (gate, field) in rejected {
            #expect {
                try admit(pack([errand("note", when: gate)]), to: base)
            } throws: { ($0 as? ContentError)?.field.hasSuffix(field) == true }
        }
        // Without the native story the reference is simply unknown.
        #expect(throws: ContentError.self) {
            try GameContent.newCareer.catalog.installingContent(pack([
                errand("note", when: ["personal": ["story": "family", "result": "bridge-loan"]])
            ]))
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
        #expect { try admit(pack([loud]), to: base) } throws: {
            ($0 as? ContentError)?.field == "campaigns[0].when"
        }
        var chained = loud
        chained["id"] = "sequel"
        chained["when"] = ["ending": ["campaign": "note", "result": "kept"]]
        #expect { try admit(pack([errand("note", when: ["paidTrips": 10]), chained]), to: base) } throws: {
            ($0 as? ContentError)?.field == "campaigns[1].when"
        }
        // The same public gate keeps its existing industrial powers.
        loud["when"] = ["deliveries": 1]
        _ = try admit(pack([loud]), to: base)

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

    @Test func personalEndingsAndRelationshipsOpenContinuationsOnEveryPath() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .ownName)
        game.catalog = try lives(game.catalog)
        try game.deliverWater()
        let story = try #require(run("family", in: game.state))
        #expect(story.source.namespace == "orbit.lives")
        game.catalog = try admit(pack([
            errand("loan", when: ["personal": ["story": "family", "result": "bridge-loan"]]),
            errand("breakers", when: ["personal": ["story": "family", "result": "breakers"]], endings: "b-"),
            errand("regular", when: ["commission": ["id": "family"], "paidTrips": 2], endings: "r-"),
            errand("repaired", when: ["personal": ["story": "family", "result": "repaired"]], endings: "f-")
        ]), to: game.catalog)
        try game.state.beginCampaigns(catalog: game.catalog)
        #expect(game.state.campaigns.count == 1)

        var declined = game
        try declined.send(.declineCampaign(story.id, step: "dry-dock"))
        #expect(run("loan", in: declined.state)?.eligibleAt == declined.now)
        #expect(run("breakers", in: declined.state) == nil)
        try declined.restore()

        var ignored = game
        let deadline = try #require(story.active?.deadline)
        try ignored.send(.advanceTime(to: deadline.addingDays(1)))
        #expect(run("breakers", in: ignored.state)?.eligibleAt == deadline)
        #expect(run("loan", in: ignored.state) == nil)
        try ignored.restore()

        // A second delivery to Mars earns the family's own commission offer.
        var carried = game
        let offer = try #require(story.active?.offers.first)
        for (item, count) in carried.state.player.boardedShip?.cargo ?? [:] where count > 0 && item != offer.commodity {
            try carried.send(.sell(commodity: item, quantity: count, station: offer.origin, ship: carried.ship))
        }
        try carried.flyResponse(offer)
        try carried.send(.advanceTime(to: carried.now.addingDays(400)))
        #expect(run("family", in: carried.state)?.ending(in: carried.catalog) == "repaired")
        #expect(carried.state.captain?.received("family") == false && run("regular", in: carried.state) == nil)
        let repaired = try #require(run("repaired", in: carried.state))
        #expect(repaired.eligibleAt == carried.state.campaigns.first?.visits.last?.decision?.at)
        // An older build without the family letter: the upgrade awards it
        // on load and opens the waiting relationship at that checkpoint.
        var upgraded = carried
        let registry = try #require(carried.catalog.registry)
        upgraded.catalog.registry = MerchantRegistry(
            homes: registry.homes, earth: registry.earth, ceres: registry.ceres, venus: registry.venus,
            mail: registry.mail, postcardPrompt: registry.postcardPrompt,
            milestones: registry.milestones.filter { !["family", "helpedFamily"].contains($0.id.rawValue) },
            commissions: registry.commissions)
        try upgraded.deliverWater()
        #expect(upgraded.state.captain?.received("family") == false && run("regular", in: upgraded.state) == nil)
        upgraded.catalog = carried.catalog
        try upgraded.restore()
        #expect(upgraded.state.captain?.received("family") == true)
        #expect(run("regular", in: upgraded.state)?.eligibleAt == upgraded.now)
        try upgraded.restore()
        try carried.deliverWater()
        #expect(carried.state.captain?.received("family") == true)
        let regular = try #require(run("regular", in: carried.state))
        #expect(carried.state.captain?.log.first { $0.id == "family" }?.at == regular.eligibleAt)
        #expect(run("loan", in: carried.state) == nil && run("breakers", in: carried.state) == nil)
        try carried.restore()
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
