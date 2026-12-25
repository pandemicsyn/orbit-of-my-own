import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mule = ShipHullID(rawValue: "hull.mule")
private let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())

private extension OrderTestRun {
    /// Docked with an empty hold after the first job, clock running.
    static func docked() throws -> OrderTestRun {
        var game = try OrderTestRun()
        let leg = try game.first()
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt))
        try game.send(.setPaused(false))
        #expect(game.state.player.boardedShip?.lots.isEmpty == true)
        return game
    }

    var line: StandingOrders {
        var line = StandingOrders(home: state.player.currentStation!, work: .mixed, priority: .perTrip, pace: .longRun,
                                  trips: 9, maximumSpend: 4_000, cashReserve: 150, fuelReserve: 2, minimumNet: 25,
                                  waitDays: 12, service: true)
        line.stopAtCash = state.player.credits + 40_000
        return line
    }

    var presets: [StandingPreset] { state.standingPresets }

    @discardableResult
    mutating func keep(_ orders: StandingOrders, _ name: String,
                       replacing: StandingPreset.Version? = nil) throws -> StandingPreset.Version {
        let reply = try send(.saveStandingPreset(orders, name: name, replacing: replacing))
        guard case .accepted(.standingPresetSaved(let version)) = reply.result else {
            Issue.record("Expected a saved preset"); return StandingPreset.Version(id: 0, revision: 0)
        }
        #expect(reply.events.isEmpty)
        return version
    }

    func refuse(_ command: GameCommand, _ reason: CommandRejectionReason, location: SourceLocation = #_sourceLocation) {
        let reply = engine.transition(for: command, from: state, catalog: catalog)
        #expect(reply.rejection?.reason == reason, "\(reply.result)", sourceLocation: location)
        #expect(reply.state == state, sourceLocation: location)
    }

    func reloaded() throws -> GameState {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        return try copy.state.restored(in: catalog)
    }

    func saveJSON() throws -> [String: Any] {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        let root = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        return try #require(root["state"] as? [String: Any])
    }

    /// Edit the saved state's JSON, then decode and restore.
    func restoreEdited(_ change: (inout [String: Any]) -> Void) throws -> GameState {
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: state, catalog: catalog)
        var root = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        var game = try #require(root["state"] as? [String: Any])
        change(&game)
        root["state"] = game
        let data = try JSONSerialization.data(withJSONObject: root)
        return try JSONDecoder().decode(SaveEnvelope.self, from: data).state.restored(in: catalog)
    }

    /// A second, stock hull berthed where the captain is, then boarded.
    mutating func boardSecondHull(_ hull: ShipHullID) throws -> ShipID {
        let model = try #require(catalog.hulls[hull])
        let second = ShipID(rawValue: "ship.player.2")
        var spare = model.stockShip(id: second, serial: 2)
        spare.berth = state.player.currentStation
        state.player.ownedShips[second] = spare
        try send(.board(ship: second))
        return second
    }
}

private extension CommandTransition {
    var rejection: CommandRejection? {
        if case .rejected(let rejection) = result { return rejection }
        return nil
    }
}

private extension GameState {
    /// This state with no presets and a fresh counter.
    var withoutPresets: GameState {
        var copy = self
        copy.standingPresets = []
        copy.presetCounter = 0
        return copy
    }
}

@Suite struct StandingPresetTests {
    @Test func savingOverwritingAndDeletingAuthorizeAndMoveNothing() throws {
        var game = try OrderTestRun.docked()
        let before = game.state
        let first = try game.keep(game.line, "Ceres overnight")
        #expect(game.state.withoutPresets == before)
        #expect(game.state.player == before.player && game.state.orders == before.orders)
        #expect(game.state.currentTime == before.currentTime && game.state.markets == before.markets)
        #expect(game.state.ledger == before.ledger && game.state.voyagePlans == before.voyagePlans)
        #expect(game.state.orders.active == nil && game.state.orders.standing == nil)
        var other = game.line
        other.trips = 3
        let second = try game.keep(other, "Short run", replacing: first)
        #expect(game.state.withoutPresets == before)
        try game.send(.deleteStandingPreset(second))
        #expect(game.state.withoutPresets == before)
        #expect(game.presets.isEmpty)
        // The paused clock stays paused and nothing is queued.
        try game.send(.setPaused(true))
        let paused = game.state
        try game.keep(game.line, "While paused")
        #expect(game.state.withoutPresets == paused.withoutPresets && game.state.isPaused)
    }

    @Test func aPresetIsAnExactCompleteCopyThatSurvivesReload() throws {
        var game = try OrderTestRun.docked()
        let line = game.line
        let version = try game.keep(line, "  Ceres\t  long\nrun  ")
        let preset = try #require(game.state.standingPreset(id: version.id))
        #expect(preset.orders == line)
        #expect(preset.orders.stopAtCash == line.stopAtCash)
        #expect(preset.name == "Ceres long run")
        #expect(preset.version == version && preset.id == 1 && preset.revision == 1)
        #expect(preset.saved == game.state.currentTime)
        let reloaded = try game.reloaded()
        #expect(reloaded == game.state)
        #expect(reloaded.standingPresets == [preset])
        // Every field of the terms is stored, not a chosen subset: the
        // encoded preset carries exactly the keys the terms encode.
        let encodedTerms = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(line)) as? [String: Any])
        let presets = try #require(try game.saveJSON()["savedStandingPresets"] as? [[String: Any]])
        let stored = try #require(presets.first?["orders"] as? [String: Any])
        #expect(Set(stored.keys) == Set(encodedTerms.keys))
    }

    @Test func revisionsNameOneVersionAndStaleRequestsChangeNothing() throws {
        var game = try OrderTestRun.docked()
        let a = try game.keep(game.line, "Alpha")
        var short = game.line
        short.trips = 2
        let b = try game.keep(short, "Bravo")
        #expect(a == .init(id: 1, revision: 1) && b == .init(id: 2, revision: 2))
        // An overwrite keeps the id and place, renames and gets a new revision.
        var long = game.line
        long.trips = 40
        let a2 = try game.keep(long, "Alpha prime", replacing: a)
        #expect(a2 == .init(id: 1, revision: 3))
        #expect(game.presets.map(\.name) == ["Alpha prime", "Bravo"])
        #expect(game.presets.first?.orders == long)
        // A second window's stale overwrite or delete is refused.
        game.refuse(.saveStandingPreset(short, name: "Alpha", replacing: a), .staleQuote)
        game.refuse(.deleteStandingPreset(a), .staleQuote)
        game.refuse(.deleteStandingPreset(.init(id: 9, revision: 9)), .staleQuote)
        game.refuse(.saveStandingPreset(short, name: "Ghost", replacing: .init(id: 9, revision: 3)), .staleQuote)
        // The right id with another preset's revision is still stale.
        game.refuse(.deleteStandingPreset(.init(id: 1, revision: 2)), .staleQuote)
        try game.send(.deleteStandingPreset(a2))
        game.refuse(.deleteStandingPreset(a2), .staleQuote)
        game.refuse(.saveStandingPreset(short, name: "Alpha", replacing: a2), .staleQuote)
        // Ids and revisions are never reused, even after a delete.
        let c = try game.keep(short, "Alpha")
        #expect(c == .init(id: 4, revision: 4))
        #expect(game.presets.map(\.id) == [2, 4])
        #expect(try game.reloaded() == game.state)
        // Deleting everything keeps the counter, so nothing is reused after a reload.
        try game.send(.deleteStandingPreset(b))
        try game.send(.deleteStandingPreset(c))
        let json = try game.saveJSON()
        #expect(json["savedStandingPresets"] == nil && json["savedPresetCounter"] as? Int == 4)
        game.state = try game.reloaded()
        #expect(try game.keep(short, "Delta") == .init(id: 5, revision: 5))
    }

    @Test func namesAreNormalizedBoundedAndUniqueIgnoringCaseAndWidth() throws {
        var game = try OrderTestRun.docked()
        let line = game.line
        let cafe = try game.keep(line, "Cafe\u{301} loop")
        #expect(game.state.standingPreset(id: cafe.id)?.name == "Caf\u{E9} loop")
        // Ordinary spacing, line breaks and no-break spaces collapse to one space.
        #expect(try StandingPreset.normalizedName("a\u{00A0}\u{2028} b") == "a b")
        for bad in ["", "   ", "\n\t", "---", "!!", String(repeating: "x", count: StandingPreset.nameLength + 1),
                    "Zero\u{200B}width", "Bell\u{7}", "Right\u{202E}left"] {
            game.refuse(.saveStandingPreset(line, name: bad, replacing: nil), .invalidName)
        }
        // Unassigned (or newer than Unicode 14.0), private-use and
        // noncharacter code points, and a mark with no letter, are refused:
        // only assigned characters keep a stable composed form across OS
        // releases.
        for unstable in ["a\u{0378}", "\u{E000}x", "\u{FFFF}a", "\u{0301}", "-\u{0301}", "x\u{10FFFF}"] {
            game.refuse(.saveStandingPreset(line, name: unstable, replacing: nil), .invalidName)
        }
        // Names keep to characters every supported Mac knows. Unicode 14.0
        // is the newest version a name may use: its melting face saves, the
        // shaking face (15.0) and later emoji are refused with their own
        // reason, whether or not this Mac's runtime knows them.
        #expect(StandingPreset.unicodeVersion == (major: 14, minor: 0))
        let melting = try #require(Unicode.Scalar(0x1FAE0))
        #expect(melting.properties.age.map { $0 == StandingPreset.unicodeVersion } == true)
        let face = try game.keep(line, "Melting \u{1FAE0}")
        #expect(game.state.standingPreset(id: face.id)?.name == "Melting \u{1FAE0}")
        for newer in ["Shaking \u{1FAE8}", "Tired \u{1FAE9}", "\u{1FAEA} later", "Ok a\u{0378}", "Apple \u{F8FF}"] {
            let reply = engine.transition(for: .saveStandingPreset(line, name: newer, replacing: nil), from: game.state,
                                          catalog: game.catalog)
            #expect(reply.rejection == CommandRejection(.invalidName,
                "This name uses a character some supported Macs can’t read, such as a newer emoji. Choose another."))
            #expect(reply.state == game.state)
        }
        // Joiners stay in emoji and scripts that need them, and never make
        // a second name that looks the same.
        let astronaut = try game.keep(line, "Astronaut \u{1F469}\u{200D}\u{1F680}")
        #expect(game.state.standingPreset(id: astronaut.id)?.name.unicodeScalars.contains("\u{200D}") == true)
        try game.keep(line, "ab")
        game.refuse(.saveStandingPreset(line, name: "a\u{200D}b", replacing: nil), .invalidName)
        game.refuse(.saveStandingPreset(line, name: "a\u{200C}b", replacing: nil), .invalidName)
        let longest = String(repeating: "é", count: StandingPreset.nameLength)
        try game.keep(line, longest)
        // Duplicates, ignoring case, width and spacing, are refused.
        for duplicate in ["CAFÉ LOOP", "café   loop", "Cafe\u{301} Loop", "ｃａｆé loop"] {
            game.refuse(.saveStandingPreset(line, name: duplicate, replacing: nil), .invalidName)
        }
        let other = try game.keep(line, "Vesta shuttle")
        game.refuse(.saveStandingPreset(line, name: "café loop", replacing: other), .invalidName)
        // A preset may be renamed to a variant of its own name.
        let recased = try game.keep(line, "CAFÉ LOOP", replacing: cafe)
        #expect(game.state.standingPreset(id: recased.id)?.name == "CAFÉ LOOP")
        #expect(try game.reloaded() == game.state)
        #expect(throws: CommandRejection.self) { try StandingPreset.normalizedName("\u{0}") }
        #expect(try StandingPreset.normalizedName(" Ceres → Mars ") == "Ceres → Mars")
    }

    @Test func theCollectionIsBoundedAndCountersCannotOverflow() throws {
        var game = try OrderTestRun.docked()
        var versions: [StandingPreset.Version] = []
        for index in 1...StandingPreset.limit { versions.append(try game.keep(game.line, "Strategy \(index)")) }
        game.refuse(.saveStandingPreset(game.line, name: "One too many", replacing: nil), .invalidQuantity)
        // Overwriting at the limit is still allowed.
        let replaced = try game.keep(game.line, "Strategy one", replacing: versions[0])
        #expect(game.presets.count == StandingPreset.limit)
        #expect(try game.reloaded() == game.state)
        try game.send(.deleteStandingPreset(replaced))
        let room = try game.keep(game.line, "Room again")
        try game.send(.deleteStandingPreset(room))
        // The last revision a save may take restores.
        game.state.presetCounter = Int.max - 3
        let last = try game.keep(game.line, "Last revision")
        #expect(last.revision == Int.max - 2 && last.id == Int.max - 2)
        #expect(try game.reloaded() == game.state)
        try game.send(.deleteStandingPreset(last))
        // A counter at its bound refuses another save without changing anything.
        game.state.presetCounter = Int.max - 2
        game.refuse(.saveStandingPreset(game.line, name: "Overflow", replacing: nil), .invalidState)
        game.refuse(.saveStandingPreset(game.line, name: "Overflow", replacing: versions[1]), .invalidState)
    }

    @Test func termsAreCheckedByTheStandingOrdersRulesBeforeSaving() throws {
        var game = try OrderTestRun.docked()
        func refused(_ change: (inout StandingOrders) -> Void, _ reason: CommandRejectionReason) {
            var line = game.line
            change(&line)
            game.refuse(.saveStandingPreset(line, name: "Bad", replacing: nil), reason)
        }
        refused({ $0.trips = 0 }, .invalidQuantity)
        refused({ $0.trips = StandingOrders.tripLimit + 1 }, .invalidQuantity)
        refused({ $0.waitDays = -1 }, .invalidQuantity)
        refused({ $0.maximumSpend = 0 }, .invalidQuantity)
        refused({ $0.minimumNet = 0 }, .invalidQuantity)
        refused({ $0.cashReserve = -1 }, .invalidQuantity)
        refused({ $0.stopAtCash = 0 }, .invalidQuantity)
        refused({ $0.priority = .spot }, .invalidQuantity)
        refused({ $0.otherPort = $0.home }, .unavailableRoute)
        refused({ $0.otherPort = StationID(rawValue: "station.nowhere") }, .unavailableRoute)
        let nowhere = StandingOrders(home: StationID(rawValue: "station.nowhere"), maximumSpend: 10, cashReserve: 0)
        game.refuse(.saveStandingPreset(nowhere, name: "Nowhere", replacing: nil), .unavailableRoute)
        // An existing preset is not overwritten by bad terms.
        let kept = try game.keep(game.line, "Good")
        var bad = game.line
        bad.trips = 0
        game.refuse(.saveStandingPreset(bad, name: "Good", replacing: kept), .invalidQuantity)
        #expect(game.state.standingPreset(id: kept.id)?.orders == game.line)
    }

    @Test func runningAndFinishedOrdersKeepTheirOwnTerms() throws {
        var game = try OrderTestRun.docked()
        var line = game.line
        line.pace = .overnight
        line.trips = 4
        let version = try game.keep(line, "Four flights")
        let loaded = try #require(game.state.standingPreset(id: version.id)).orders
        try game.send(.schedule(.standing(loaded), ship: game.ship))
        let run = try #require(game.state.orders.active)
        let summary = try #require(game.state.orders.standing)
        #expect(run.standing == line && summary.terms == line)
        // Presets stay editable while orders run, and never reach the run.
        var edited = line
        edited.trips = 1
        edited.maximumSpend = 1
        edited.stopAtCash = nil
        let overwritten = try game.keep(edited, "Renamed", replacing: version)
        #expect(game.state.orders.active == run && game.state.orders.standing == summary)
        try game.keep(edited, "Another")
        try game.send(.deleteStandingPreset(overwritten))
        #expect(game.state.orders.active == run && game.state.orders.standing == summary)
        #expect(try game.reloaded() == game.state)
        // Let the line run; its terms are the ones approved.
        let away = try game.sleep(60 * 60 * 24 * 7).state
        let after = try #require(away.orders.standing)
        #expect(after.terms == line)
        #expect(away.orders.active.map { $0.standing == line } ?? true)
        #expect(away.standingPresets == game.state.standingPresets)
        // A finished summary is history: overwriting or deleting presets keeps it.
        game.state = away
        if game.state.orders.active != nil { try game.send(.cancelOrders) }
        let history = try #require(game.state.orders.standing)
        #expect(game.state.orders.active == nil && history.end != nil && history.terms == line)
        let current = try #require(game.presets.first).version
        try game.keep(line, "History", replacing: current)
        try game.send(.deleteStandingPreset(#require(game.presets.first).version))
        #expect(game.state.orders.standing == history && game.presets.isEmpty)
        #expect(try game.reloaded() == game.state)
    }

    @Test func loadingOnAnotherHullOrBerthRevalidatesAndKeepsTheGoal() throws {
        var game = try OrderTestRun.docked()
        let pipit = game.ship
        let tank = try #require(game.state.player.boardedShip).fuelCapacity
        var line = game.line
        let version = try game.keep(line, "Pipit line")
        // The advisory check agrees with approval, and neither edits the preset.
        func agrees(_ terms: StandingOrders, ship: ShipID, location: SourceLocation = #_sourceLocation) -> Bool {
            let issue = game.state.standingApprovalIssue(terms, ship: ship, catalog: game.catalog)
            let reply = engine.transition(for: .schedule(.standing(terms), ship: ship), from: game.state, catalog: game.catalog)
            #expect(issue == reply.rejection, sourceLocation: location)
            #expect(game.state.standingPreset(id: version.id)?.orders == line, sourceLocation: location)
            return issue == nil
        }
        #expect(agrees(line, ship: pipit))
        // The goal is kept exactly. Once reached, approval names it; the
        // preset is not rewritten to fit.
        line.stopAtCash = game.state.player.credits
        let reached = try game.keep(line, "Pipit line", replacing: version)
        #expect(game.state.standingPreset(id: reached.id)?.orders.stopAtCash == game.state.player.credits)
        let goal = game.state.standingApprovalIssue(line, ship: pipit, catalog: game.catalog)
        #expect(goal?.reason == .invalidQuantity)
        let reply = engine.transition(for: .schedule(.standing(line), ship: pipit), from: game.state, catalog: game.catalog)
        #expect(reply.rejection == goal)
        // A reserve the wallet can't cover.
        var rich = game.line
        rich.cashReserve = game.state.player.credits + 1
        #expect(!agrees(rich, ship: pipit))
        // Another hull at the same berth: the same preset is checked for it.
        line = game.line
        let shared = try game.keep(line, "Pipit line", replacing: reached)
        let second = try game.boardSecondHull(mule)
        let muleTank = try #require(game.state.player.boardedShip).fuelCapacity
        var tight = line
        tight.fuelReserve = min(tank, muleTank)
        #expect(!agrees(tight, ship: second) || muleTank > tank)
        // Whatever the stock hull's tank and berth allow, advice and approval agree.
        _ = agrees(line, ship: second)
        // The parked Pipit can't take orders from here.
        #expect(game.state.standingApprovalIssue(line, ship: pipit, catalog: game.catalog)?.reason == .unknownShip)
        // A seatless hull refuses passenger-only work.
        if (game.catalog.hulls[mule]?.passengerSeats ?? 0) == 0 {
            var cabins = line
            cabins.work = .passengers
            #expect(!agrees(cabins, ship: second))
        }
        #expect(game.state.standingPreset(id: shared.id)?.orders == line)
        // Away from the preset's home port, a fixed line cannot start.
        try game.send(.board(ship: pipit))
        let away = try #require(game.state.player.currentStation)
        var elsewhere = line
        if away == ceres {
            elsewhere = StandingOrders(home: StationID(rawValue: "station.mars-arcadia-exchange"), otherPort: ceres,
                                       maximumSpend: 4_000, cashReserve: 150)
        } else {
            elsewhere = StandingOrders(home: ceres, otherPort: away, maximumSpend: 4_000, cashReserve: 150)
        }
        try game.keep(elsewhere, "From elsewhere")
        #expect(!agrees(elsewhere, ship: pipit))
        // With orders running, the advisory check says so.
        try game.send(.schedule(.standing(line), ship: pipit))
        #expect(game.state.orders.active?.standing == line)
        #expect(!agrees(line, ship: pipit))
        #expect(game.state.standingApprovalIssue(line, ship: pipit, catalog: game.catalog)
            == CommandRejection(.invalidState, "Cancel the active orders before changing ship or cargo."))
    }

    @Test func nothingIsSavedBeforeTheLicenseIsSigned() throws {
        var game = try OrderTestRun()
        game.state = GameContent.newCareer.initialState
        let line = StandingOrders(home: ceres, maximumSpend: 500, cashReserve: 0)
        #expect(game.state.needsLicense(in: game.catalog))
        game.refuse(.saveStandingPreset(line, name: "Too early", replacing: nil), .invalidState)
        game.refuse(.deleteStandingPreset(.init(id: 1, revision: 1)), .invalidState)
        if let ship = game.state.player.activeShip {
            let issue = game.state.standingApprovalIssue(line, ship: ship, catalog: game.catalog)
            #expect(issue == CommandRejection(.invalidState, "Sign your merchant license before starting the clock."))
            let reply = engine.transition(for: .schedule(.standing(line), ship: ship), from: game.state, catalog: game.catalog)
            #expect(reply.rejection == issue)
        }
    }

    @Test func oldSavesLoadAndCorruptedPresetsAreRefused() throws {
        var game = try OrderTestRun.docked()
        // A career that never saved a strategy writes neither key, so
        // checkpoints are unchanged from before presets.
        let plain = try game.saveJSON()
        #expect(plain["savedStandingPresets"] == nil && plain["savedPresetCounter"] == nil)
        #expect(try game.reloaded().standingPresets.isEmpty)
        try game.keep(game.line, "Alpha")
        var b = game.line
        b.trips = 5
        try game.keep(b, "Bravo")
        #expect(try game.reloaded() == game.state)

        enum Refusal { case malformed, terms(CommandRejectionReason), unreadable }
        // Each case must fail on the check it names, not on another.
        func refuses(_ label: String, _ change: @escaping (inout [String: Any]) -> Void,
                     location: SourceLocation = #_sourceLocation) {
            refuses(label, .malformed, change, location: location)
        }
        func refuses(_ label: String, _ kind: Refusal, _ change: @escaping (inout [String: Any]) -> Void,
                     location: SourceLocation = #_sourceLocation) {
            do {
                _ = try game.restoreEdited(change)
                Issue.record("\(label): restored", sourceLocation: location)
            } catch let rejection as CommandRejection {
                switch kind {
                case .malformed:
                    #expect(rejection == CommandRejection(.invalidState, "A saved strategy is malformed."), "\(label)",
                            sourceLocation: location)
                case .terms(let reason): #expect(rejection.reason == reason, "\(label)", sourceLocation: location)
                case .unreadable: Issue.record("\(label): \(rejection)", sourceLocation: location)
                }
            } catch is DecodingError {
                guard case .unreadable = kind else { Issue.record("\(label): unreadable", sourceLocation: location); return }
            } catch {
                Issue.record("\(label): \(error)", sourceLocation: location)
            }
        }
        func editPresets(_ change: @escaping (inout [[String: Any]]) -> Void) -> (inout [String: Any]) -> Void {
            { state in
                var presets = state["savedStandingPresets"] as? [[String: Any]] ?? []
                change(&presets)
                state["savedStandingPresets"] = presets
            }
        }
        func editOrders(_ index: Int, _ change: @escaping (inout [String: Any]) -> Void) -> (inout [String: Any]) -> Void {
            editPresets { presets in
                var orders = presets[index]["orders"] as? [String: Any] ?? [:]
                change(&orders)
                presets[index]["orders"] = orders
            }
        }
        refuses("missing counter") { $0.removeValue(forKey: "savedPresetCounter") }
        refuses("counter behind") { $0["savedPresetCounter"] = 1 }
        refuses("counter at bound") { $0["savedPresetCounter"] = Int.max }
        refuses("negative counter") { $0["savedPresetCounter"] = -1 }
        refuses("duplicate id", editPresets { $0[1]["id"] = 1 })
        refuses("ids out of order", editPresets { $0.swapAt(0, 1) })
        refuses("id zero", editPresets { $0[0]["id"] = 0 })
        refuses("revision before id", editPresets { $0[1]["revision"] = 1 })
        refuses("duplicate revision", editPresets { $0[1]["id"] = 2; $0[1]["revision"] = 2; $0[0]["revision"] = 2 })
        refuses("revision ahead", editPresets { $0[1]["revision"] = 99 })
        refuses("empty name", editPresets { $0[0]["name"] = "" })
        refuses("unnormalized name", editPresets { $0[0]["name"] = " Alpha" })
        refuses("decomposed name", editPresets { $0[0]["name"] = "Cafe\u{301}" })
        refuses("format character", editPresets { $0[0]["name"] = "Al\u{200B}pha" })
        refuses("unassigned", editPresets { $0[0]["name"] = "Alpha\u{0378}" })
        refuses("newer than Unicode 14", editPresets { $0[0]["name"] = "Alpha \u{1FAE8}" })
        // A name within Unicode 14.0, emoji included, restores.
        let melting = try game.restoreEdited { state in
            var presets = state["savedStandingPresets"] as? [[String: Any]] ?? []
            presets[0]["name"] = "Alpha \u{1FAE0}"
            state["savedStandingPresets"] = presets
        }
        #expect(melting.standingPresets.first?.name == "Alpha \u{1FAE0}")
        refuses("joiner duplicate", editPresets { $0[1]["name"] = "Al\u{200D}pha" })
        refuses("long name", editPresets { $0[0]["name"] = String(repeating: "a", count: 33) })
        refuses("duplicate name", editPresets { $0[1]["name"] = "ALPHA" })
        refuses("missing name", .unreadable, editPresets { $0[0].removeValue(forKey: "name") })
        refuses("future save", editPresets { $0[0]["saved"] = ["elapsedSeconds": Int64.max] })
        refuses("negative save", editPresets { $0[0]["saved"] = ["elapsedSeconds": -1] })
        refuses("no trips", .terms(.invalidQuantity), editOrders(0) { $0["trips"] = 0 })
        refuses("unknown home", .terms(.unavailableRoute), editOrders(1) { $0["home"] = "station.nowhere" })
        refuses("spot priority", .terms(.invalidQuantity), editOrders(0) { $0["priority"] = "spot" })
        refuses("zero goal", .terms(.invalidQuantity), editOrders(0) { $0["stopAtCash"] = 0 })
        refuses("missing field", .unreadable, editOrders(0) { $0.removeValue(forKey: "maximumSpend") })
        refuses("unknown work", .unreadable, editOrders(0) { $0["work"] = "smuggling" })
        refuses("not a list", .unreadable) { $0["savedStandingPresets"] = ["id": 1] }
        refuses("nine presets") { state in
            var presets = state["savedStandingPresets"] as? [[String: Any]] ?? []
            for index in 3...9 {
                var extra = presets[0]
                extra["id"] = index
                extra["revision"] = index
                extra["name"] = "Extra \(index)"
                presets.append(extra)
            }
            state["savedStandingPresets"] = presets
            state["savedPresetCounter"] = 9
        }
        // Nine presets fail only on the bound: eight of the same shape load.
        let eight = try game.restoreEdited { state in
            var presets = state["savedStandingPresets"] as? [[String: Any]] ?? []
            for index in 3...8 {
                var extra = presets[0]
                extra["id"] = index
                extra["revision"] = index
                extra["name"] = "Extra \(index)"
                presets.append(extra)
            }
            state["savedStandingPresets"] = presets
            state["savedPresetCounter"] = 8
        }
        #expect(eight.standingPresets.count == StandingPreset.limit)
        // An empty list after deletes, with the counter alone, loads.
        let counted = try game.restoreEdited { $0.removeValue(forKey: "savedStandingPresets") }
        #expect(counted.standingPresets.isEmpty && counted.presetCounter == 2)
    }
}
