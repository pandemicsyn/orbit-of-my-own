import AppKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private struct StillClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

private final class MemoryCareer: GameSaveRepository, @unchecked Sendable {
    var saved: SaveEnvelope?
    init(_ saved: SaveEnvelope? = nil) { self.saved = saved }
    func load() throws -> SaveLoadResult { saved.map { .loaded($0) } ?? .missing }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws { saved = envelope }
}

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")

/// The saved strategy library: loading hands back whole terms rotated to
/// the berth, every change acts only on the version reviewed, and nothing
/// in it approves or touches running orders.
@MainActor
struct StandingStrategyLibraryTests {
    // MARK: Fixtures

    /// A fresh signed career docked at Ceres, saved only in memory.
    private func career(repository: MemoryCareer = MemoryCareer()) throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: repository, clock: StillClock(),
                              gameSecondsPerRealSecond: 1, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        try #require(store.state.player.currentStation == ceres)
        return store
    }

    /// Two more ports for a circuit, neither Ceres nor Vesta.
    private func others(_ store: GameStore) throws -> (StationID, StationID) {
        let ports = store.catalog.orderPorts.filter { $0 != ceres && $0 != vesta }
        try #require(ports.count >= 2)
        return (ports[0], ports[1])
    }

    /// Every term set away from its default, so a dropped field shows.
    private func terms(home: StationID, other: StationID? = nil, circuit: [StationID]? = nil) -> StandingOrders {
        var orders = StandingOrders(home: home, otherPort: other, circuitStops: circuit, work: .market, priority: .daily,
                                    pace: .longRun, trips: 17, maximumSpend: 4_321, cashReserve: 321, fuelReserve: 3,
                                    minimumNet: 77, waitDays: 9, service: true)
        orders.stopAtCash = 987_654
        return orders
    }

    /// Sell what the new career starts with, so approval checks reach the terms.
    private func clearHold(_ store: GameStore) throws {
        let ship = try #require(store.state.player.activeShip)
        let port = try #require(store.state.player.currentStation)
        for (good, quantity) in try #require(store.state.player.boardedShip).cargo where quantity > 0 {
            try #require(store.send(.sell(commodity: good, quantity: quantity, station: port, ship: ship)).wasAccepted)
        }
    }

    @discardableResult
    private func save(_ orders: StandingOrders, _ name: String, in store: GameStore) throws -> StandingPreset {
        let version = try StrategyLibraryActions.save(orders, name: name, in: store).get()
        return try #require(store.state.standingPreset(id: version.id))
    }

    /// Everything a library action must never touch.
    private struct Untouched: Equatable {
        let orders: CaptainOrders
        let player: PlayerState
        let journey: ActiveJourney?
        let time: GameTime

        @MainActor init(_ store: GameStore) {
            orders = store.state.orders
            player = store.state.player
            journey = store.state.activeJourney
            time = store.state.currentTime
        }
    }

    private func expectSameTerms(_ loaded: StandingOrders, _ saved: StandingOrders) {
        #expect(loaded.work == saved.work)
        #expect(loaded.priority == saved.priority)
        #expect(loaded.pace == saved.pace)
        #expect(loaded.trips == saved.trips)
        #expect(loaded.maximumSpend == saved.maximumSpend)
        #expect(loaded.cashReserve == saved.cashReserve)
        #expect(loaded.fuelReserve == saved.fuelReserve)
        #expect(loaded.minimumNet == saved.minimumNet)
        #expect(loaded.waitDays == saved.waitDays)
        #expect(loaded.service == saved.service)
        #expect(loaded.stopAtCash == saved.stopAtCash)
    }

    // MARK: Loading rotates whole terms

    @Test func aCircuitLoadsRotatedToTheBerthWithEveryTermKept() throws {
        let store = try career()
        let (third, fourth) = try others(store)
        // Saved from Vesta's point of view: Vesta → Third → Ceres → Fourth.
        let saved = terms(home: vesta, circuit: [third, ceres, fourth])
        let preset = try save(saved, "Belt loop", in: store)
        let loaded = try StrategyLibraryActions.load(preset, port: ceres, from: store.state, catalog: store.catalog).get()
        #expect(loaded.home == ceres)
        #expect(loaded.circuitStops == [fourth, vesta, third], "Same order, never a skipped or reordered stop")
        #expect(loaded.otherPort == nil)
        #expect(loaded == saved.starting(at: ceres))
        expectSameTerms(loaded, saved)
        #expect(store.state.standingPreset(id: preset.id) == preset, "Loading saves nothing")
    }

    @Test func aTwoPortLineLoadsFromEitherEnd() throws {
        let store = try career()
        let saved = terms(home: vesta, other: ceres)
        let preset = try save(saved, "Vesta run", in: store)
        let loaded = try StrategyLibraryActions.load(preset, port: ceres, from: store.state, catalog: store.catalog).get()
        #expect(loaded.home == ceres && loaded.otherPort == vesta && loaded.circuitStops == nil)
        expectSameTerms(loaded, saved)
    }

    @Test func openRoutingLoadsRebasedHere() throws {
        let store = try career()
        let (third, _) = try others(store)
        let saved = terms(home: third)
        let preset = try save(saved, "Anywhere", in: store)
        let loaded = try StrategyLibraryActions.load(preset, port: ceres, from: store.state, catalog: store.catalog).get()
        #expect(loaded.home == ceres && loaded.otherPort == nil && loaded.circuitStops == nil)
        expectSameTerms(loaded, saved)
    }

    /// A fixed route that doesn't call here is refused, never opened up
    /// into open routing or reordered to fit.
    @Test func anOffRouteLoopIsNeverLoadedAsOpenRouting() throws {
        let store = try career()
        let (third, fourth) = try others(store)
        let preset = try save(terms(home: vesta, circuit: [third, fourth]), "Far loop", in: store)
        let fit = StrategyFit(preset.orders, port: ceres, state: store.state, catalog: store.catalog)
        #expect(fit.orders == nil && !fit.loadable && !fit.clear)
        #expect(fit.offRoute == [vesta, third, fourth])
        let refusal = try #require(StrategyLibraryActions.load(preset, port: ceres, from: store.state, catalog: store.catalog).failure)
        #expect(refusal.message.contains("doesn’t call at"))
        #expect(refusal.message.contains("never loaded as open routing"))
        let line = try save(terms(home: vesta, other: third), "Far line", in: store)
        #expect(StrategyLibraryActions.load(line, port: ceres, from: store.state, catalog: store.catalog).failure != nil)
    }

    @Test func aChangedOrDeletedVersionLoadsNothing() throws {
        let store = try career()
        let old = try save(terms(home: ceres, other: vesta), "Shuttle", in: store)
        // Another window saves new terms over it.
        var newer = terms(home: ceres, other: vesta)
        newer.trips = 3
        try #require(store.send(.saveStandingPreset(newer, name: "Shuttle", replacing: old.version)).wasAccepted)
        let stale = try #require(StrategyLibraryActions.load(old, port: ceres, from: store.state, catalog: store.catalog).failure)
        #expect(stale.message.contains("changed in another window"))
        let live = try #require(store.state.standingPreset(id: old.id))
        try #require(store.send(.deleteStandingPreset(live.version)).wasAccepted)
        let gone = try #require(StrategyLibraryActions.load(live, port: ceres, from: store.state, catalog: store.catalog).failure)
        #expect(gone.message.contains("deleted"))
    }

    // MARK: Saving

    @Test func savingKeepsTheDraftExactlyAndApprovesNothing() throws {
        let store = try career()
        let before = Untouched(store)
        let draft = terms(home: ceres, other: vesta)
        let preset = try save(draft, "  Night   shuttle ", in: store)
        #expect(preset.name == "Night shuttle")
        #expect(preset.orders == draft)
        #expect(store.state.standingPresets.count == 1)
        #expect(Untouched(store) == before, "No orders, flight, purchase or clock change")
        #expect(store.state.orders.active == nil)
    }

    @Test func aNameAlreadySavedIsNeverOverwritten() throws {
        let store = try career()
        let first = try save(terms(home: ceres, other: vesta), "Shuttle", in: store)
        var other = terms(home: ceres)
        other.trips = 2
        let refusal = try #require(StrategyLibraryActions.save(other, name: "SHUTTLE", in: store).failure)
        #expect(refusal.message.contains("“Shuttle” is already saved"))
        #expect(store.state.standingPresets == [first])
        // The engine refuses it as well when asked directly.
        #expect(!store.send(.saveStandingPreset(other, name: "shuttle", replacing: nil)).wasAccepted)
        #expect(store.state.standingPresets == [first])
    }

    @Test func badNamesAndAFullLibraryAreRefused() throws {
        let store = try career()
        let draft = terms(home: ceres, other: vesta)
        for bad in ["", "   ", "!!!", String(repeating: "a", count: StandingPreset.nameLength + 1)] {
            #expect(StrategyLibraryActions.save(draft, name: bad, in: store).failure != nil, "“\(bad)”")
        }
        #expect(store.state.standingPresets.isEmpty)
        for index in 1...StandingPreset.limit { try save(draft, "Line \(index)", in: store) }
        let full = try #require(StrategyLibraryActions.save(draft, name: "One more", in: store).failure)
        #expect(full.message.contains("holds \(StandingPreset.limit)"))
        #expect(store.state.standingPresets.count == StandingPreset.limit)
    }

    @Test func nameChecksMatchTheEngine() {
        #expect(StandingPreset.nameKey("Ｓｈｕｔｔｌｅ") == StandingPreset.nameKey("shuttle"), "Width and case don’t tell names apart")
        #expect(StandingPreset.nameKey("Shu\u{200D}ttle") == StandingPreset.nameKey("Shuttle"))
        #expect(StrategyName.length("  a   b ") == 3)
        #expect((try? StrategyName.check("  Ceres  run ", among: []).get()) == "Ceres run")
    }

    /// Names the library calls taken, the engine refuses too.
    @Test func theEngineAgreesWhichNamesAreTaken() throws {
        let store = try career()
        let draft = terms(home: ceres, other: vesta)
        let first = try save(draft, "Shuttle", in: store)
        for twin in ["Ｓｈｕｔｔｌｅ", "Shu\u{200D}ttle", "sHUTTLE"] {
            #expect(StrategyName.check(twin, among: store.state.standingPresets).failure != nil, "“\(twin)”")
            #expect(!store.send(.saveStandingPreset(draft, name: twin, replacing: nil)).wasAccepted, "“\(twin)”")
        }
        #expect(store.state.standingPresets == [first])
    }

    // MARK: Replacing and deleting the version reviewed

    @Test func replacingKeepsIdentityAndNameAndSavesTheDraft() throws {
        let store = try career()
        let preset = try save(terms(home: ceres, other: vesta), "Shuttle", in: store)
        let before = Untouched(store)
        var draft = terms(home: ceres)
        draft.trips = 5
        let request = StrategyChange(kind: .replace, preset: preset, draft: draft)
        let version = try StrategyLibraryActions.replace(request, in: store).get()
        let live = try #require(store.state.standingPreset(id: preset.id))
        #expect(version.id == preset.id && version.revision > preset.revision)
        #expect(live.name == "Shuttle" && live.orders == draft)
        #expect(Untouched(store) == before)
    }

    /// A confirmation built for one version never overwrites or deletes a
    /// newer one, and a refusal is final: nothing is retried.
    @Test func anOldConfirmationNeverTouchesANewerVersion() throws {
        let store = try career()
        let preset = try save(terms(home: ceres, other: vesta), "Shuttle", in: store)
        var draft = terms(home: ceres)
        draft.trips = 4
        let replace = StrategyChange(kind: .replace, preset: preset, draft: draft)
        let delete = StrategyChange(kind: .delete, preset: preset, draft: draft)
        #expect(replace.isCurrent(in: store.state) && delete.isCurrent(in: store.state))
        // Another window saves over it while both plates are up.
        var elsewhere = terms(home: vesta, other: ceres)
        elsewhere.trips = 9
        try #require(store.send(.saveStandingPreset(elsewhere, name: "Shuttle", replacing: preset.version)).wasAccepted)
        let newer = try #require(store.state.standingPreset(id: preset.id))
        #expect(!replace.isCurrent(in: store.state) && !delete.isCurrent(in: store.state))

        let replaced = try #require(StrategyLibraryActions.replace(replace, in: store).failure)
        #expect(replaced.message.contains("changed in another window") && replaced.message.contains("Nothing was replaced"))
        let deleted = try #require(StrategyLibraryActions.delete(delete, in: store).failure)
        #expect(deleted.message.contains("Nothing was deleted"))
        #expect(store.state.standingPresets == [newer], "The newer version is untouched")

        // The engine refuses the frozen version on its own, too.
        let direct = store.send(.deleteStandingPreset(preset.version))
        guard case .rejected(let reason) = direct else { Issue.record("A stale delete was accepted"); return }
        #expect(reason.reason == .staleQuote)
        #expect(store.state.standingPresets == [newer])
    }

    @Test func deletingRemovesOnlyThatStrategy() throws {
        let store = try career()
        let keep = try save(terms(home: ceres, other: vesta), "Keep", in: store)
        let drop = try save(terms(home: ceres), "Drop", in: store)
        let before = Untouched(store)
        let id = try StrategyLibraryActions.delete(StrategyChange(kind: .delete, preset: drop, draft: drop.orders), in: store).get()
        #expect(id == drop.id)
        #expect(store.state.standingPresets == [keep])
        #expect(Untouched(store) == before)
        // Asking again for the deleted version says so and changes nothing.
        let again = try #require(StrategyLibraryActions.delete(StrategyChange(kind: .delete, preset: drop, draft: drop.orders), in: store).failure)
        #expect(again.message.contains("already deleted"))
        #expect(store.state.standingPresets == [keep])
    }

    @Test func aMismatchedKindChangesNothing() throws {
        let store = try career()
        let preset = try save(terms(home: ceres, other: vesta), "Shuttle", in: store)
        let delete = StrategyChange(kind: .delete, preset: preset, draft: terms(home: ceres))
        #expect(StrategyLibraryActions.replace(delete, in: store).failure != nil)
        let replace = StrategyChange(kind: .replace, preset: preset, draft: terms(home: ceres))
        #expect(StrategyLibraryActions.delete(replace, in: store).failure != nil)
        #expect(store.state.standingPresets == [preset])
    }

    // MARK: Fit and cautions

    @Test func cautionsNameTheCauseTheEngineCallsAMismatch() {
        let passengers = StandingOrders(home: ceres, otherPort: vesta, work: .passengers, maximumSpend: 500, cashReserve: 0)
        let seatless = StrategyFit.cautions(passengers, ship: "Tug", seats: 0, tank: 20, credits: 1_000, running: false)
        #expect(seatless.count == 1 && seatless[0].contains("no passenger seats"))
        #expect(StrategyFit.cautions(passengers, ship: "Liner", seats: 4, tank: 20, credits: 1_000, running: false).isEmpty)

        var fuel = passengers
        fuel.work = .freight
        fuel.fuelReserve = 20
        let tank = StrategyFit.cautions(fuel, ship: "Tug", seats: 0, tank: 20, credits: 1_000, running: false)
        #expect(tank.count == 1 && tank[0].contains("holds 20") && tank[0].contains("19 or less"))

        var cash = fuel
        cash.fuelReserve = 0
        cash.cashReserve = 5_000
        cash.stopAtCash = 900
        let wallet = StrategyFit.cautions(cash, ship: "Tug", seats: 0, tank: 20, credits: 1_000, running: true)
        #expect(wallet.count == 3)
        #expect(wallet.contains { $0.contains("Orders are running") })
        #expect(wallet.contains { $0.contains("Keep cash") })
        #expect(wallet.contains { $0.contains("Clear the pause") })
        #expect(StrategyFit.cautions(cash, ship: nil, seats: 0, tank: nil, credits: 1_000, running: false)
            .contains { $0.contains("Board a ship") })
    }

    /// A fuel reserve the hull can't hold still loads for editing, with its
    /// own explanation in place of the engine's generic one.
    @Test func anIncompatibleStrategyStillLoadsToEdit() throws {
        let store = try career()
        try clearHold(store)
        let tank = try #require(store.state.player.boardedShip?.fuelCapacity)
        var thirsty = terms(home: ceres, other: vesta)
        thirsty.fuelReserve = tank + 5
        thirsty.stopAtCash = nil
        let preset = try save(thirsty, "Thirsty", in: store)
        let fit = StrategyFit(preset.orders, port: ceres, state: store.state, catalog: store.catalog)
        #expect(fit.loadable && !fit.clear)
        #expect(fit.cautions.contains { $0.contains("Keep fuel") })
        // The engine refuses the terms; the caution says why, once.
        let ship = try #require(store.state.player.activeShip)
        #expect(store.state.standingApprovalIssue(preset.orders, ship: ship, catalog: store.catalog) != nil)
        #expect(fit.approval == nil)
        let loaded = try StrategyLibraryActions.load(preset, port: ceres, from: store.state, catalog: store.catalog).get()
        #expect(loaded.fuelReserve == tank + 5, "Exact terms; the desk decides")
        #expect(store.state.orders.active == nil)
    }

    /// Passengers-only terms read the boarded hull's own seats: the starting
    /// hull has a cabin, so no seat caution, and the terms load as saved.
    /// The seatless case is `cautionsNameTheCauseTheEngineCallsAMismatch`.
    @Test func passengersOnlyReadsTheBoardedHullsSeats() throws {
        let store = try career()
        try clearHold(store)
        let hull = try #require(store.state.player.boardedShip?.hull)
        try #require((store.catalog.hulls[hull]?.passengerSeats ?? 0) > 0, "The starting hull has a cabin")
        var cabins = terms(home: ceres, other: vesta)
        cabins.work = .passengers
        cabins.stopAtCash = nil
        let preset = try save(cabins, "Cabins", in: store)
        let fit = StrategyFit(preset.orders, port: ceres, state: store.state, catalog: store.catalog)
        #expect(fit.loadable)
        #expect(!fit.cautions.contains { $0.contains("passenger seats") })
        #expect(try StrategyLibraryActions.load(preset, port: ceres, from: store.state, catalog: store.catalog).get().work == .passengers)
    }

    /// A cash reserve above the balance is explained once, not again as the
    /// engine's own refusal.
    @Test func aCashCautionIsNotRepeatedAsTheApprovalCheck() throws {
        let store = try career()
        try clearHold(store)
        var rich = terms(home: ceres, other: vesta)
        rich.stopAtCash = nil
        rich.cashReserve = store.state.player.credits + 1_000
        let preset = try save(rich, "Rich", in: store)
        let fit = StrategyFit(preset.orders, port: ceres, state: store.state, catalog: store.catalog)
        #expect(fit.cautions.contains { $0.contains("Keep cash") })
        #expect(fit.approval == nil)
    }

    /// A caution never hides an engine refusal it doesn't explain: with
    /// cargo aboard as well as too much fuel kept, both are shown.
    @Test func aCautionNeverHidesAnotherEngineRefusal() throws {
        let store = try career()
        try #require(store.state.player.boardedShip?.lots.isEmpty == false, "The new career starts with cargo aboard")
        let tank = try #require(store.state.player.boardedShip?.fuelCapacity)
        var thirsty = terms(home: ceres, other: vesta)
        thirsty.stopAtCash = nil
        thirsty.cashReserve = 0
        thirsty.fuelReserve = tank
        let fit = StrategyFit(thirsty, port: ceres, state: store.state, catalog: store.catalog)
        #expect(fit.cautions.count == 1 && fit.cautions[0].contains("Keep fuel"))
        #expect(fit.approval?.contains("Clear the hold first") == true)
    }

    /// A cash goal already reached is explained, not repeated.
    @Test func aReachedGoalIsExplainedOnce() throws {
        let store = try career()
        try clearHold(store)
        var done = terms(home: ceres, other: vesta)
        done.cashReserve = 0
        done.stopAtCash = 1
        let fit = StrategyFit(done, port: ceres, state: store.state, catalog: store.catalog)
        #expect(fit.cautions.count == 1 && fit.cautions[0].contains("Clear the pause"))
        let ship = try #require(store.state.player.activeShip)
        #expect(store.state.standingApprovalIssue(fit.orders!, ship: ship, catalog: store.catalog)?.reason == .invalidQuantity)
        #expect(fit.approval == nil)
    }

    /// A cause no reserve can meet asks the engine nothing more.
    @Test func anUnresolvableCauseAsksNothing() {
        #expect(StrategyFit.canResolve([.fuel, .cash], tank: 20, credits: 0))
        #expect(!StrategyFit.canResolve([.fuel], tank: 0, credits: 100))
        #expect(!StrategyFit.canResolve([.cash], tank: 20, credits: -1))
        #expect(StrategyFit.canResolve([.seats, .goal], tank: 0, credits: -1), "Only fuel and cash depend on them")
    }

    /// Each cause is set right, and only it, to ask what else is refused.
    @Test func resolvingSetsRightOnlyTheNamedCauses() {
        var orders = terms(home: ceres, other: vesta)
        orders.work = .passengers
        orders.fuelReserve = 50
        orders.cashReserve = 9_000
        orders.stopAtCash = 100
        let hull = StrategyFit.Hull(name: "Tug", seats: 0, tank: 20)
        let causes = StrategyFit.causes(orders, hull: hull, credits: 1_000, running: false)
        #expect(causes == [.seats, .fuel, .cash, .goal])
        let fixed = StrategyFit.resolving(causes, in: orders, tank: 20, credits: 1_000)
        #expect(fixed.work == .mixed && fixed.fuelReserve == 19 && fixed.cashReserve == 1_000 && fixed.stopAtCash == nil)
        #expect(fixed.trips == orders.trips && fixed.maximumSpend == orders.maximumSpend && fixed.routePorts == orders.routePorts)
        #expect(StrategyFit.resolving([.fuel], in: orders, tank: 20, credits: 1_000).work == .passengers)
        #expect(StrategyFit.causes(orders, hull: hull, credits: 1_000, running: true).first == .running)
        #expect(StrategyFit.causes(orders, hull: nil, credits: 1_000, running: false) == [.noShip])
    }

    /// An engine refusal no caution explains is shown in its own words.
    @Test func anUnexplainedRefusalIsShownAsTheEngineSaysIt() throws {
        let store = try career()
        try #require(store.state.player.boardedShip?.lots.isEmpty == false, "The new career starts with cargo aboard")
        var plain = terms(home: ceres, other: vesta)
        plain.stopAtCash = nil
        plain.cashReserve = 0
        let fit = StrategyFit(plain, port: ceres, state: store.state, catalog: store.catalog)
        #expect(fit.cautions.isEmpty)
        #expect(fit.approval?.contains("Clear the hold first") == true)
        #expect(fit.loadable && !fit.clear)
    }

    // MARK: Words

    @Test func routesReadInFlyingOrder() throws {
        let store = try career()
        let catalog = store.catalog
        let (third, _) = try others(store)
        let circuit = terms(home: ceres, circuit: [vesta, third])
        let text = StrategyText.route(circuit, catalog: catalog)
        #expect(text == [ceres, vesta, third, ceres].map(catalog.portName).joined(separator: " → "))
        #expect(StrategyText.route(terms(home: ceres, other: vesta), catalog: catalog).contains("⇄"))
        #expect(StrategyText.route(terms(home: ceres), catalog: catalog).hasPrefix("Open from"))
        let facts = StrategyText.facts(circuit)
        #expect(facts.map(\.id) == ["work", "priority", "pace", "flights", "spend", "cash", "fuel", "net", "wait", "service", "goal"])
        var draft = circuit
        draft.trips = 2
        draft.service = false
        let changes = StrategyText.changes(from: circuit, to: draft, catalog: catalog)
        #expect(changes.map(\.label) == ["Flights", "Service"])
        #expect(StrategyText.changes(from: circuit, to: circuit, catalog: catalog).isEmpty)
    }

    // MARK: Options in a replace review

    /// The desk's labels, shaped like the options it will offer.
    private func options(_ orders: StandingOrders, combined: Int? = nil, nextLeg: Bool = false, empty: Int? = nil) -> [String] {
        (combined.map { ["Combined budget \($0.credits) across both legs"] } ?? [])
            + (nextLeg ? ["Buy for the next leg before landing"] : [])
            + (empty.map { ["Fly empty up to \($0.credits) to reach work"] } ?? [])
    }

    /// Only the options differ, as when a field this summary doesn't list
    /// changes: the review names what goes and what comes, never a match.
    @Test func aReplaceReviewNamesOptionsRemovedAndAdded() throws {
        let store = try career()
        let line = terms(home: ceres, other: vesta)
        let saved = options(line, combined: 6_000, nextLeg: true)

        let toNone = StrategyText.review(from: line, to: line, options: saved, [], catalog: store.catalog)
        #expect(toNone.filter { $0.label == "Removes" }.map(\.text) == saved)
        #expect(toNone.contains { $0.id == "strategies.replace.options.none" && $0.warning })
        #expect(!toNone.contains { $0.id == "strategies.replace.same" })
        #expect(!toNone.contains { $0.label == "Adds" })

        let fromNone = StrategyText.review(from: line, to: line, options: [], options(line, empty: 2_500), catalog: store.catalog)
        #expect(fromNone.map(\.label) == ["Adds"])
        #expect(fromNone[0].text == "Fly empty up to 2,500 cr to reach work")

        // A changed allowance: the old figure goes and the new one comes.
        let raised = StrategyText.review(from: line, to: line, options: options(line, combined: 6_000, nextLeg: true),
                                         options(line, combined: 9_000, nextLeg: true), catalog: store.catalog)
        #expect(raised.map(\.label) == ["Removes", "Adds"])
        #expect(raised[0].text.contains("6,000") && raised[1].text.contains("9,000"))
        #expect(!raised.contains { $0.text.contains("Buy for the next leg") }, "An unchanged option isn't listed")
    }

    @Test func aReplaceReviewListsTermsBeforeOptionsAndMatchesOnlyWhenIdentical() throws {
        let store = try career()
        let line = terms(home: ceres, other: vesta)
        var draft = line
        draft.trips = 4
        let rows = StrategyText.review(from: line, to: draft, options: options(line, nextLeg: true), options(draft, combined: 5_000),
                                       catalog: store.catalog)
        #expect(rows.map(\.label) == ["Flights", "Removes", "Adds"])
        let same = StrategyText.review(from: line, to: line, options: options(line, nextLeg: true), options(line, nextLeg: true),
                                       catalog: store.catalog)
        #expect(same.map(\.id) == ["strategies.replace.same"])
        let diff = StrategyText.optionChanges(was: ["A", "A", "B"], now: ["A", "C"])
        #expect(diff.removed == ["A", "B"] && diff.added == ["C"], "Counted, not just compared as sets")
    }

    /// The plate's rows read the saved terms and the draft each through the
    /// desk's closure, in that order: an option only the saved copy has is
    /// removed, one only the draft has is added.
    @Test func theReplacePlateReadsSavedThenDraftThroughTheDesk() throws {
        let store = try career()
        let (third, fourth) = try others(store)
        // Saved at Vesta; reviewed at Ceres, rotated as Load would.
        var saved = terms(home: vesta, circuit: [third, ceres, fourth])
        saved.service = true
        let preset = try save(saved, "Loop", in: store)
        var draft = try #require(saved.starting(at: ceres))
        draft.service = false
        var asked: [StandingOrders] = []
        let desk: (StandingOrders) -> [String] = { orders in
            asked.append(orders)
            return orders.service ? ["Combined budget \(orders.maximumSpend.credits) across legs", "Service within the cap"]
                : ["Combined budget \(orders.maximumSpend.credits) across legs"]
        }
        let rows = StrategyText.replaceReview(preset, with: draft, port: ceres, permissions: desk, catalog: store.catalog)
        #expect(asked == [try #require(saved.starting(at: ceres)), draft])
        #expect(rows.map(\.label) == ["Service", "Removes"])
        #expect(rows.last?.text == "Service within the cap")
        let back = StrategyText.replaceReview(try save(draft, "Plain", in: store), with: try #require(saved.starting(at: ceres)), port: ceres,
                                              permissions: desk, catalog: store.catalog)
        #expect(back.map(\.label) == ["Service", "Adds"])
    }

    /// Every stored term is either in the route or in the listed facts, so
    /// a replace never calls different terms a match. A new field fails
    /// here until it is listed.
    @Test func everyTermIsListed() throws {
        let store = try career()
        let (third, _) = try others(store)
        let base = terms(home: ceres, other: vesta)
        let fields = Mirror(reflecting: base).children.compactMap(\.label).sorted()
        #expect(fields == ["cashReserve", "circuitStops", "fuelReserve", "home", "maximumSpend", "minimumNet", "otherPort",
                           "pace", "priority", "service", "stopAtCash", "trips", "waitDays", "work"])
        // Each field, changed alone, shows as a change.
        var edits: [String: StandingOrders] = [:]
        func edit(_ field: String, _ change: (inout StandingOrders) -> Void) { var copy = base; change(&copy); edits[field] = copy }
        edit("cashReserve") { $0.cashReserve += 1 }
        edit("circuitStops") { $0.otherPort = nil; $0.circuitStops = [vesta, third] }
        edit("fuelReserve") { $0.fuelReserve += 1 }
        // Rotated: the same line, leaving Vesta first.
        if let rotated = base.starting(at: vesta) { edits["home"] = rotated }
        edit("maximumSpend") { $0.maximumSpend += 1 }
        edit("minimumNet") { $0.minimumNet += 1 }
        edit("otherPort") { $0.otherPort = third }
        edit("pace") { $0.pace = .flight }
        edit("priority") { $0.priority = .balanced }
        edit("service") { $0.service.toggle() }
        edit("stopAtCash") { $0.stopAtCash = nil }
        edit("trips") { $0.trips += 1 }
        edit("waitDays") { $0.waitDays += 1 }
        edit("work") { $0.work = .freight }
        #expect(edits.keys.sorted() == fields)
        for (field, changed) in edits {
            #expect(changed != base, "\(field) changed")
            #expect(!StrategyText.changes(from: base, to: changed, catalog: store.catalog).isEmpty, "\(field) is listed")
        }
    }

    // MARK: Running orders

    /// With orders running, the library saves and deletes without touching
    /// them, and the engine's blanket refusal is the running caution.
    @Test func runningOrdersAreNeverTouched() throws {
        let store = try career()
        try clearHold(store)
        let ship = try #require(store.state.player.activeShip)
        let line = StandingOrders(home: ceres, otherPort: vesta, work: .mixed, priority: .balanced, pace: .flight, trips: 1,
                                  maximumSpend: 1_800, cashReserve: 250, fuelReserve: 2, minimumNet: 35, waitDays: 180, service: true)
        _ = try store.transferPlanner.standingPreview(line, from: store.state, catalog: store.catalog)
        try #require(store.send(.schedule(.standing(line), ship: ship)).wasAccepted)
        let running = try #require(store.state.orders.active)
        let before = store.state.orders

        let fit = StrategyFit(line, port: ceres, state: store.state, catalog: store.catalog)
        #expect(fit.cautions.first?.contains("Orders are running") == true)
        #expect(fit.approval == nil)
        #expect(fit.loadable, "Loading still only fills the draft")

        let preset = try save(line, "Running copy", in: store)
        var other = line
        other.trips = 2
        _ = try StrategyLibraryActions.replace(StrategyChange(kind: .replace, preset: preset, draft: other), in: store).get()
        let live = try #require(store.state.standingPreset(id: preset.id))
        _ = try StrategyLibraryActions.delete(StrategyChange(kind: .delete, preset: live, draft: other), in: store).get()
        #expect(store.state.orders.active == running)
        #expect(store.state.orders == before)
    }

    // MARK: The view

    /// The library at the desk's full and narrow sizes, with long names and
    /// every kind of route, builds without a window, shows the desk's
    /// labels and loads or closes nothing by itself.
    @Test(arguments: [(CGFloat(1_075), CGFloat(710), false), (600, 430, true)])
    func libraryBuildsAtDeskSizes(_ width: CGFloat, _ height: CGFloat, _ narrow: Bool) throws {
        let store = try career()
        let (third, fourth) = try others(store)
        try save(terms(home: ceres, circuit: [vesta, third, fourth]), "Long loop with a long name 1234", in: store)
        try save(terms(home: vesta, circuit: [third, fourth]), "Off route", in: store)
        try save(terms(home: ceres), "Open", in: store)
        var asked: [StandingOrders] = []
        let library = StandingStrategyLibrary(store: store, draft: terms(home: ceres, other: vesta), port: ceres, narrow: narrow,
                                              permissions: { asked.append($0); return ["Combined budget across legs"] },
                                              load: { _ in Issue.record("Nothing loads without a press") },
                                              cancel: { Issue.record("Nothing closes without a press") })
        let host = NSHostingView(rootView: library.frame(width: width, height: height).environment(\.colorScheme, .dark))
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        #expect(!asked.isEmpty, "The desk’s labels are shown with the terms")
        #expect(store.state.orders.active == nil)
    }

    private func measure(_ view: some View, width: CGFloat, type: DynamicTypeSize) -> CGSize {
        NSHostingController(rootView: view.environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, type))
            .sizeThatFits(in: CGSize(width: width, height: 10_000))
    }

    /// Long values and larger text wrap to more rows rather than widening
    /// the inspector: about 568 pt on the full desk, 568 narrow, 300 at worst.
    @Test(arguments: [CGFloat(300), 418, 568])
    func routeAndTermsFitTheColumn(_ width: CGFloat) throws {
        let store = try career()
        let ports = Array(store.catalog.orderPorts.prefix(6))
        try #require(ports.count == 6)
        var orders = terms(home: ports[0], circuit: Array(ports.dropFirst()))
        orders.maximumSpend = 999_999
        orders.stopAtCash = 999_999_999
        for type in [DynamicTypeSize.large, .xxxLarge, .accessibility1] {
            let route = measure(StrategyRouteStrip(orders: orders, catalog: store.catalog, here: ports[0]), width: width, type: type)
            #expect(route.width <= width + 0.5, "Route at \(width) pt, \(type)")
            let grid = measure(StrategyTermGrid(orders: orders, narrow: width < 500), width: width, type: type)
            #expect(grid.width <= width + 0.5, "Terms at \(width) pt, \(type)")
        }
    }
}

/// On the narrow desk, a reveal scrolls the desk itself, not a column, to
/// the seam above the review column. Never shown on screen.
@MainActor @Observable private final class ScrollRequest { var reveal = 0 }

@MainActor private struct ColumnsHarness: View {
    let request: ScrollRequest
    var body: some View {
        StrategyColumns(narrow: true, reveal: request.reveal) {
            VStack(spacing: 0) { ForEach(0..<40, id: \.self) { Text("Row \($0)").frame(height: 30) } }
        } right: {
            // Tall enough that the reveal isn't clipped at the desk's end.
            Text("Review").frame(height: 900, alignment: .top)
        }
        .frame(width: 600, height: 430)
    }
}

@MainActor
struct StrategyColumnsScrollTests {
    @Test func choosingARowOnTheNarrowDeskScrollsToTheReview() {
        let request = ScrollRequest()
        let host = NSHostingView(rootView: ColumnsHarness(request: request))
        // Offscreen: never ordered front, so no window appears.
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 430), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        defer { window.close() }
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        /// The desk's scroll offset once `done` holds, or at the deadline.
        func offset(until done: (CGFloat) -> Bool) -> CGFloat? {
            let deadline = Date().addingTimeInterval(3)
            var last: CGFloat?
            repeat {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                // The desk is the outermost scroll view; each column has its own inside.
                last = scrolls(host).first?.contentView.bounds.origin.y
                if let last, done(last) { return last }
            } while Date() < deadline
            return last
        }
        #expect(offset { _ in true } == 0)
        #expect(scrolls(host).first?.frame.height == 430, "The desk, not a column")
        request.reveal += 1
        // The left column: 16 pt of padding over 40 rows of 30 pt.
        let expected = StrategyColumns<EmptyView, EmptyView>.revealTop(leftHeight: 16 + 40 * 30)
        #expect(expected == 1_233)
        let landed = offset { abs($0 - expected) < 1 } ?? 0
        #expect(abs(landed - expected) < 1, "Landed at \(landed), the seam is at \(expected)")
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}

