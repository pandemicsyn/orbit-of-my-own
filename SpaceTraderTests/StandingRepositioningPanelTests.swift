import AppKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private struct WallClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

private final class NoSave: GameSaveRepository, @unchecked Sendable {
    func load() throws -> SaveLoadResult { .missing }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws {}
}

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")

/// The empty-hop controls and readouts on real engine quotes and records.
/// Seed 31 under the captain's own name: the Pipit at Ceres, its starting
/// cargo sold. Nothing pays from Ceres to Mars, so the circuit Ceres → Mars
/// → Vesta → Ceres opens with an empty hop on the evidence of a load at Mars.
@MainActor @Suite(.serialized)
struct StandingRepositioningPanelTests {
    private func ready() throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: NoSave(), clock: WallClock(),
                              gameSecondsPerRealSecond: 1, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        let port = try #require(store.state.player.currentStation)
        let ship = try #require(store.state.player.activeShip)
        for (good, quantity) in try #require(store.state.player.boardedShip).cargo where quantity > 0 {
            try #require(store.send(.sell(commodity: good, quantity: quantity, station: port, ship: ship)).wasAccepted)
        }
        return store
    }

    private func opensEmpty(budget: Int? = 2_000, trips: Int = 6) -> StandingOrders {
        StandingOrders(home: ceres, circuitStops: [mars, vesta], work: .freight, trips: trips, maximumSpend: 3_000,
                       cashReserve: 100, fuelReserve: 0, minimumNet: 1, waitDays: 10, service: true,
                       repositionBudget: budget)
    }

    private func first(_ terms: StandingOrders, _ store: GameStore) throws -> StandingFirstFlight {
        try store.transferPlanner.standingFirstFlight(terms, from: store.state, catalog: store.catalog)
    }

    /// Every accessibility identifier `view` exposes, laid out `width` wide.
    private func identifiers(_ view: some View, width: CGFloat = 520) -> [String] {
        let host = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark).frame(width: width)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 1_400), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        func read(_ object: NSObject, _ getter: String) -> Any? {
            object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
        }
        func walk(_ node: Any) -> [String] {
            guard let object = node as? NSObject else { return [] }
            let own = (read(object, "accessibilityIdentifier") as? String).map { [$0] } ?? []
            return own + ((read(object, "accessibilityChildren") as? [Any]) ?? []).flatMap(walk)
        }
        var found: [String] = []
        for _ in 0..<12 where found.isEmpty {
            found = walk(host)
            if found.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
        }
        return found
    }

    // MARK: The allowance control

    @Test func theAllowanceStartsOffAndKeepsWhatWasTyped() throws {
        var line = StandingOrders(home: ceres, otherPort: vesta, trips: 4, maximumSpend: 1_200, cashReserve: 100)
        #expect(line.repositionBudget == nil && EmptyHopText.permission(line) == nil, "Off unless switched on")
        #expect(EmptyHopText.unavailable(line) == nil)
        var remembered: Int?
        #expect(EmptyHopAllowance.suggested(line) == 1_200, "Offers one departure's cap")

        // Typing while off changes nothing.
        EmptyHopAllowance.set(900, line: &line, remembered: &remembered)
        #expect(line.repositionBudget == nil && remembered == nil)

        // The cap as it is when switched on, not as it was.
        line.maximumSpend = 1_500
        EmptyHopAllowance.switchOn(true, line: &line, remembered: &remembered)
        #expect(line.repositionBudget == 1_500)
        EmptyHopAllowance.set(2_500, line: &line, remembered: &remembered)
        #expect(line.repositionBudget == 2_500)
        #expect(try #require(EmptyHopText.permission(line)) == "Fly empty to the next port · up to 2,500 cr in all")
        EmptyHopAllowance.switchOn(false, line: &line, remembered: &remembered)
        #expect(line.repositionBudget == nil && remembered == 2_500)
        EmptyHopAllowance.switchOn(true, line: &line, remembered: &remembered)
        #expect(line.repositionBudget == 2_500, "Off and on again keeps the amount")

        // Never zero or past the field's limit; switching on twice is one switch.
        EmptyHopAllowance.set(0, line: &line, remembered: &remembered)
        #expect(line.repositionBudget == 1)
        EmptyHopAllowance.set(5_000_000, line: &line, remembered: &remembered)
        #expect(line.repositionBudget == EmptyHopAllowance.bounds.upperBound)
        // A larger amount from elsewhere stays until lowered.
        line.repositionBudget = 1_500_000
        #expect(EmptyHopAllowance.bounds(holding: 1_500_000) == 1...1_500_000)
        EmptyHopAllowance.set(1_400_000, line: &line, remembered: &remembered)
        #expect(line.repositionBudget == 1_400_000)
        EmptyHopAllowance.set(700, line: &line, remembered: &remembered)
        EmptyHopAllowance.switchOn(true, line: &line, remembered: &remembered)
        #expect(line.repositionBudget == 700)
    }

    @Test func onlyAFixedLineOfTwoOrMoreFlightsMaySetIt() throws {
        var remembered: Int? = 500
        var open = StandingOrders(home: ceres, trips: 6, maximumSpend: 500, cashReserve: 0)
        #expect(EmptyHopText.unavailable(open) == "Needs a fixed line or circuit.")
        EmptyHopAllowance.switchOn(true, line: &open, remembered: &remembered)
        #expect(open.repositionBudget == nil)

        var single = StandingOrders(home: ceres, otherPort: vesta, trips: 1, maximumSpend: 500, cashReserve: 0)
        #expect(EmptyHopText.unavailable(single) == "Needs 2 or more flights.")
        EmptyHopAllowance.switchOn(true, line: &single, remembered: &remembered)
        #expect(single.repositionBudget == nil)
        #expect(EmptyHopText.unavailable(opensEmpty(trips: 2)) == nil)

        // Terms changed under a set allowance: the control offers removal.
        var stale = opensEmpty()
        stale.circuitStops = nil
        #expect(EmptyHopText.unavailable(stale) != nil)
        let ids = identifiers(EmptyHopAllowanceControl(line: .constant(stale)))
        #expect(ids.contains("standing.emptyHop.blocked") && ids.contains("standing.emptyHop.remove"))
        #expect(!ids.contains("standing.emptyHop.budget"))
        EmptyHopAllowance.switchOn(false, line: &stale, remembered: &remembered)
        #expect(stale.repositionBudget == nil && remembered == 2_000)

        let on = identifiers(EmptyHopAllowanceControl(line: .constant(opensEmpty())))
        for id in ["standing.emptyHop", "standing.emptyHop.toggle", "standing.emptyHop.budget",
                   "standing.emptyHop.budget.minus", "standing.emptyHop.budget.plus", "standing.emptyHop.rule"] {
            #expect(on.contains(id), "\(id) in \(on)")
        }
        let off = identifiers(EmptyHopAllowanceControl(line: .constant(opensEmpty(budget: nil))))
        #expect(off.contains("standing.emptyHop.off") && !off.contains("standing.emptyHop.budget"))
    }

    // MARK: The fresh preview

    @Test func theFreshPreviewShowsTheEnginesOwnQuote() throws {
        let store = try ready()
        let terms = opensEmpty()
        guard case .empty(let quote) = try first(terms, store) else {
            Issue.record("Expected an empty hop to Mars")
            return
        }
        #expect(quote.origin == ceres && quote.destination == mars && quote.onward.destination == vesta)
        let figures = EmptyHopFigures(quote, budget: terms.repositionBudget)
        #expect(figures.cashNow == quote.outlay && figures.netCost == quote.cost && figures.charged == quote.charge)
        #expect(figures.fuelBurned == quote.fuelBurned && figures.fuelPumped == quote.fuelBought)
        #expect(figures.fees == quote.fees && figures.service == quote.serviceCost)
        #expect(figures.budget == 2_000 && figures.allowanceLeft == 2_000 - quote.charge)
        #expect(figures.onwardNet == quote.onward.net && figures.onwardAfterEmpty == quote.onward.netAfterEmpty)
        #expect(figures.onwardAfterEmpty >= terms.minimumNet && figures.uncertainty.contains(.forecastOnly))
        #expect(EmptyHopText.load(quote.onward.plan, catalog: store.catalog) != "Paying load", "Names the load")
        // Freight-only work: a later passenger shift can't touch the evidence.
        #expect(EmptyHopText.caveats(figures.uncertainty, work: .freight) == [.forecastOnly])
        #expect(EmptyHopText.caveats([.forecastOnly, .passengersUnpublished], work: .mixed).count == 2)
        #expect(figures.fees == 0 && figures.service == 0 && figures.fuelPumped == 0)
        #expect(figures.breakdown == "Fuel \(quote.fuelBurned.credits) · all from the tank", "No zero fees or service")

        let ids = identifiers(EmptyHopFirstFlight(first: .empty(quote), line: terms, catalog: store.catalog))
        for id in ["standing.emptyHop.preview", "standing.emptyHop.preview.route", "standing.emptyHop.preview.cash",
                   "standing.emptyHop.preview.cost", "standing.emptyHop.preview.breakdown",
                   "standing.emptyHop.preview.allowance", "standing.emptyHop.preview.onward",
                   "standing.emptyHop.preview.uncertainty.forecastOnly"] {
            #expect(ids.contains(id), "\(id) in \(ids)")
        }
        #expect(!ids.contains("standing.emptyHop.preview.uncertainty.passengersUnpublished"), "Freight only")
    }

    @Test func aMissSaysWhyNoHopFliesAndWhatToChange() throws {
        let store = try ready()
        guard case .none(_, let declined?) = try first(opensEmpty(budget: 1), store) else {
            Issue.record("A 1 cr allowance should decline")
            return
        }
        guard case .overAllowance = declined else { Issue.record("Expected overAllowance, got \(declined)"); return }
        let note = try #require(EmptyHopText.decline(declined))
        #expect(note.cause == declined.message && note.fix == "Raise the allowance.")
        let ids = identifiers(EmptyHopFirstFlight(first: .none(.belowFloor(bestNet: 0, floor: 1), declined: declined),
                                                  line: opensEmpty(budget: 1), catalog: store.catalog))
        #expect(ids.contains("standing.emptyHop.declined") && ids.contains("standing.emptyHop.declined.cause")
                    && ids.contains("standing.emptyHop.declined.fix"))

        // With no allowance there is nothing to explain.
        guard case .none(_, nil) = try first(opensEmpty(budget: nil), store) else {
            Issue.record("Without an allowance the line only waits")
            return
        }
        #expect(EmptyHopText.decline(.notAllowed) == nil && EmptyHopText.decline(.loadQualifies) == nil)
        #expect(EmptyHopText.decline(.lastFlight(remaining: 1))?.fix == "Add flights to allow one.")
    }

    // MARK: The running line and its log

    @Test func theRunningLineShowsTheAllowanceLeftAndTheHopsCharge() throws {
        let store = try ready()
        let terms = opensEmpty()
        guard case .empty(let quote) = try first(terms, store) else {
            Issue.record("Expected an empty hop")
            return
        }
        let ship = try #require(store.state.player.activeShip)
        try #require(store.send(.schedule(.standing(terms), ship: ship)).wasAccepted)
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
        let report = try #require(store.state.orders.standing)
        let record = try #require(report.repositioning, "Flies the previewed hop")
        #expect(record.charged == quote.charge && report.repositionAllowanceLeft == 2_000 - quote.charge)
        #expect(record.last?.landed == false)
        let ids = identifiers(EmptyHopStatus(report: report, catalog: store.catalog))
        #expect(ids.contains("standing.emptyHop.status.allowance") && ids.contains("standing.emptyHop.status.last"))

        let leg = try #require(record.last)
        #expect(EmptyHopText.lastHop(leg, ended: false).title == "Flying empty")

        let entry = try #require(store.state.orders.entries.last { $0.emptyLeg != nil })
        let mark = try #require(entry.emptyLeg)
        #expect(entry.kind == .departed)
        #expect(mark.charged == quote.charge && mark.allowanceLeft == 2_000 - quote.charge && mark.cost == quote.cost)
        #expect(identifiers(EmptyHopLogMark(mark: mark, landed: false)) == ["orders.log.emptyHop"])

        // Landed: the same charge, marked on the arrival as well.
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        let after = try #require(store.state.orders.standing)
        let landed = try #require(after.repositioning?.last)
        #expect(landed.landed && landed.charged == quote.charge && after.repositionAllowanceLeft == 2_000 - quote.charge)
        #expect(EmptyHopText.lastHop(landed, ended: false) == (title: "Last empty hop", detail: "Charged \(quote.charge.credits)"))
        let arrival = try #require(store.state.orders.entries.last { $0.emptyLeg != nil && $0.kind == .arrived }?.emptyLeg)
        #expect(arrival == mark, "The arrival repeats the departure's figures")
        #expect(identifiers(EmptyHopLogMark(mark: arrival, landed: true)) == ["orders.log.emptyHop"])
    }

    @Test func aHopCancelledInFlightStaysCharged() throws {
        let store = try ready()
        let ship = try #require(store.state.player.activeShip)
        try #require(store.send(.schedule(.standing(opensEmpty()), ship: ship)).wasAccepted)
        let charged = try #require(store.state.orders.standing?.repositioning?.charged)
        try #require(store.send(.cancelOrders).wasAccepted)
        let report = try #require(store.state.orders.standing)
        let leg = try #require(report.repositioning?.last)
        #expect(report.end != nil && !leg.landed && report.repositionAllowanceLeft == 2_000 - charged)
        let hop = EmptyHopText.lastHop(leg, ended: true)
        #expect(hop.title == "Cancelled during an empty hop" && hop.detail.hasSuffix("not refunded"))
        #expect(identifiers(EmptyHopStatus(report: report, catalog: store.catalog)).contains("standing.emptyHop.status.last"))
    }

    @Test func aLineThatNeverFliesEmptyShowsTheAllowanceUnused() throws {
        let store = try ready()
        let ship = try #require(store.state.player.activeShip)
        // Too small for the hop: the line waits instead.
        try #require(store.send(.schedule(.standing(opensEmpty(budget: 1)), ship: ship)).wasAccepted)
        let report = try #require(store.state.orders.standing)
        #expect(report.repositioning == nil && report.repositionAllowanceLeft == 1)
        let ids = identifiers(EmptyHopStatus(report: report, catalog: store.catalog))
        #expect(ids.contains("standing.emptyHop.status.unused") && !ids.contains("standing.emptyHop.status.last"))
    }

    // MARK: Layout

    /// In the narrower column of the smallest wide desk and on the
    /// one-column floor, in large and accessibility type, each part's own
    /// width never runs over.
    @Test(arguments: [CGSize(width: 1_075, height: 710), CGSize(width: 600, height: 430)])
    func thePartsFitSmallWindows(_ size: CGSize) throws {
        // As `OrderDesk` and `OrderColumns` lay out at this size.
        let full = size.width < 760 || size.height < 555
        let desk = min(1_075, size.width - (full ? 0 : 42))
        let narrow = desk < 710
        let pad: CGFloat = narrow ? 16 : desk > 900 ? 20 : 14
        let column = (narrow ? desk : desk * 0.426) - 2 * pad
        let store = try ready()
        let terms = opensEmpty()
        guard case .empty(let quote) = try first(terms, store) else {
            Issue.record("Expected an empty hop")
            return
        }
        func measure(_ view: some View, _ name: String, tall: CGFloat = 20) {
            for type in [DynamicTypeSize.large, .accessibility2] {
                let host = NSHostingController(rootView: view.environment(\.dynamicTypeSize, type).environment(\.colorScheme, .dark))
                let fit = host.sizeThatFits(in: CGSize(width: column, height: 100_000))
                #expect(fit.width <= column + 1, "\(name) at \(type): \(fit.width) in \(column)")
                #expect(fit.height > tall, "\(name) at \(type) laid out: \(fit)")
            }
        }
        measure(EmptyHopPreview(quote: quote, budget: 2_000, catalog: store.catalog), "preview", tall: 150)
        measure(EmptyHopAllowanceControl(line: .constant(terms)), "control on", tall: 60)
        measure(EmptyHopAllowanceControl(line: .constant(opensEmpty(budget: nil))), "control off")
        var stale = terms
        stale.trips = 1
        measure(EmptyHopAllowanceControl(line: .constant(stale)), "control blocked", tall: 40)
        measure(EmptyHopDeclined(decline: .onwardBelowFloor(onwardNet: 120, emptyCost: 286, floor: 50)), "declined")
        let ship = try #require(store.state.player.activeShip)
        try #require(store.send(.schedule(.standing(terms), ship: ship)).wasAccepted)
        let report = try #require(store.state.orders.standing)
        measure(EmptyHopStatus(report: report, catalog: store.catalog), "status", tall: 30)
        let mark = try #require(store.state.orders.entries.last { $0.emptyLeg != nil }?.emptyLeg)
        measure(EmptyHopLogMark(mark: mark, landed: false), "log mark", tall: 10)
    }
}
