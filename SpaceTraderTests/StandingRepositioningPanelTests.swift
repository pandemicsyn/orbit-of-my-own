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

    @Test func theAllowanceStartsOffAndOffersOnlyWhatItShows() throws {
        var line = StandingOrders(home: ceres, otherPort: vesta, trips: 4, maximumSpend: 1_200, cashReserve: 100)
        #expect(line.repositionBudget == nil && EmptyHopText.permission(line) == nil, "Off unless switched on")
        #expect(EmptyHopText.unavailable(line) == nil)
        #expect(EmptyHopAllowance.suggested(line) == 1_200, "Offers one departure's cap")

        // Typing while off changes nothing.
        EmptyHopAllowance.set(900, line: &line)
        #expect(line.repositionBudget == nil)

        // The cap as it is when switched on, not as it was.
        line.maximumSpend = 1_500
        EmptyHopAllowance.switchOn(true, line: &line)
        #expect(line.repositionBudget == 1_500)
        EmptyHopAllowance.set(2_500, line: &line)
        #expect(line.repositionBudget == 2_500)
        #expect(try #require(EmptyHopText.permission(line)) == "Fly empty to the next port · up to 2,500 cr in all")
        EmptyHopAllowance.switchOn(false, line: &line)
        #expect(line.repositionBudget == nil)
        // On again offers the cap in view, never an amount kept out of sight.
        EmptyHopAllowance.switchOn(true, line: &line)
        #expect(line.repositionBudget == 1_500, "No hidden amount comes back")

        // Never zero or past the field's limit; switching on twice is one switch.
        EmptyHopAllowance.set(0, line: &line)
        #expect(line.repositionBudget == 1)
        EmptyHopAllowance.set(5_000_000, line: &line)
        #expect(line.repositionBudget == EmptyHopAllowance.bounds.upperBound)
        // A larger amount from elsewhere stays until lowered.
        line.repositionBudget = 1_500_000
        #expect(EmptyHopAllowance.bounds(holding: 1_500_000) == 1...1_500_000)
        EmptyHopAllowance.set(1_400_000, line: &line)
        #expect(line.repositionBudget == 1_400_000)
        EmptyHopAllowance.set(700, line: &line)
        EmptyHopAllowance.switchOn(true, line: &line)
        #expect(line.repositionBudget == 700)
    }

    @Test func onlyAFixedLineOfTwoOrMoreFlightsMaySetIt() throws {
        var open = StandingOrders(home: ceres, trips: 6, maximumSpend: 500, cashReserve: 0)
        #expect(EmptyHopText.unavailable(open) == "Needs a fixed line or circuit.")
        EmptyHopAllowance.switchOn(true, line: &open)
        #expect(open.repositionBudget == nil)

        var single = StandingOrders(home: ceres, otherPort: vesta, trips: 1, maximumSpend: 500, cashReserve: 0)
        #expect(EmptyHopText.unavailable(single) == "Needs 2 or more flights.")
        EmptyHopAllowance.switchOn(true, line: &single)
        #expect(single.repositionBudget == nil)
        #expect(EmptyHopText.unavailable(opensEmpty(trips: 2)) == nil)

        // Terms changed under a set allowance: the control offers removal.
        var stale = opensEmpty()
        stale.circuitStops = nil
        #expect(EmptyHopText.unavailable(stale) != nil)
        let ids = identifiers(EmptyHopAllowanceControl(line: .constant(stale)))
        #expect(ids.contains("standing.emptyHop.blocked") && ids.contains("standing.emptyHop.remove"))
        #expect(!ids.contains("standing.emptyHop.budget"))
        EmptyHopAllowance.switchOn(false, line: &stale)
        #expect(stale.repositionBudget == nil)

        let on = identifiers(EmptyHopAllowanceControl(line: .constant(opensEmpty())))
        for id in ["standing.emptyHop", "standing.emptyHop.toggle", "standing.emptyHop.budget",
                   "standing.emptyHop.budget.minus", "standing.emptyHop.budget.plus", "standing.emptyHop.rule"] {
            #expect(on.contains(id), "\(id) in \(on)")
        }
        let off = identifiers(EmptyHopAllowanceControl(line: .constant(opensEmpty(budget: nil))))
        #expect(off.contains("standing.emptyHop.off") && !off.contains("standing.emptyHop.budget"))
    }

    // MARK: The permission among the desk's options

    /// Named with its amount wherever terms are listed, cleared with a note
    /// naming that amount when the route or flight count rules it out, and
    /// never switched on by anything but its own control.
    @Test func thePermissionNamesItsAmountAndClearsWithANote() throws {
        let permission = StandingPermission.repositions
        #expect(StandingPermission.allCases.contains(permission) && permission.id == EmptyHopAllowanceControl.ID.toggle)
        #expect(StandingPermission.labels(opensEmpty(budget: nil)).isEmpty, "No default permission")
        #expect(StandingPermission.labels(opensEmpty()) == ["Fly empty to the next port · up to 2,000 cr in all"])
        var none = opensEmpty(budget: nil)
        permission.set(true, in: &none)
        #expect(none.repositionBudget == nil, "Only the control, with an amount, switches it on")

        // Two flights keep it; one clears it, once, with the amount named.
        var terms = opensEmpty()
        terms.trips = 2
        #expect(StandingPermission.clearIncompatible(&terms).isEmpty && terms.repositionBudget == 2_000)
        terms.trips = 1
        #expect(StandingPermission.clearIncompatible(&terms)
                == ["Fly empty to reposition (2,000 cr) is now off. Needs 2 or more flights."])
        terms.trips = 2
        #expect(StandingPermission.clearIncompatible(&terms).isEmpty && terms.repositionBudget == nil, "Not brought back")

        // Open routing clears it and keeps every other term.
        var open = opensEmpty()
        open.circuitStops = nil
        let before = open
        #expect(StandingPermission.clearIncompatible(&open)
                == ["Fly empty to reposition (2,000 cr) is now off. Needs a fixed line or circuit."])
        var expected = before
        expected.repositionBudget = nil
        #expect(open == expected)
    }

    /// A strategy review names the allowance and its amount, so an
    /// amount-only change is a change, once each way.
    @Test func strategyReviewsNameTheAllowanceAndItsAmount() throws {
        let catalog = try ready().catalog
        func review(_ old: StandingOrders, _ new: StandingOrders) -> [StrategyText.ReviewRow] {
            StrategyText.review(from: old, to: new, options: StandingPermission.labels(old), StandingPermission.labels(new),
                                catalog: catalog)
        }
        let amount = review(opensEmpty(), opensEmpty(budget: 2_500))
        #expect(amount.map(\.label) == ["Removes", "Adds"], "\(amount)")
        #expect(amount.map(\.text) == ["Fly empty to the next port · up to 2,000 cr in all",
                                       "Fly empty to the next port · up to 2,500 cr in all"])
        let added = review(opensEmpty(budget: nil), opensEmpty())
        #expect(added.map(\.label) == ["Adds"] && added.first?.text.contains("2,000 cr") == true)
        let same = review(opensEmpty(), opensEmpty())
        #expect(same.map(\.id) == ["strategies.replace.same"])
        // Loading keeps a saved allowance at a berth on its route, rotated.
        let rotated = try #require(opensEmpty().starting(at: mars))
        #expect(rotated.repositionBudget == 2_000 && rotated.home == mars)
    }

    /// The route editor names the allowance a fixed route may use, and says
    /// open routing removes it before it is applied.
    @Test func theRouteEditorSaysWhatTheAllowanceChanges() throws {
        let store = try ready()
        let fixed = StandingRouteText.work(opensEmpty(), fixed: true)
        #expect(fixed.contains("2,000 cr allowance") && fixed.contains("one empty hop to the next port"))
        #expect(StandingRouteText.work(opensEmpty(), fixed: false) == StandingRouteText.work(opensEmpty(budget: nil), fixed: true))
        #expect(!StandingRouteText.work(opensEmpty(budget: nil), fixed: true).contains("empty"))

        let window = PanelWindow(StandingRouteEditor(line: opensEmpty(), catalog: store.catalog, narrow: false,
                                                     apply: { _ in }, cancel: {}), size: CGSize(width: 1_075, height: 710))
        defer { window.close() }
        typealias ID = StandingRouteEditor.ID
        #expect(window.has(ID.work) && !window.has(ID.emptyHopRemoved), "\(window.identifiers())")
        try window.press(ID.routing(.open))
        #expect(window.has(ID.emptyHopRemoved), "\(window.identifiers())")
        #expect(window.label(ID.emptyHopRemoved)?.contains("2,000 cr") == true)
    }

    /// The running line's next steps never promise a load, an empty hop
    /// or the best-paying port.
    @Test func theRunningLineSaysWhatMayFollowALanding() throws {
        let store = try ready()
        let catalog = store.catalog
        let line = opensEmpty()
        func after(_ line: StandingOrders, flight: Int, flyingEmpty: Bool = false, left: Int? = 2_000) -> String {
            StandingStatusText.afterLanding(line, at: mars, flight: flight, flyingEmpty: flyingEmpty, allowanceLeft: left,
                                            catalog: catalog)
        }
        #expect(after(line, flight: 1).hasPrefix("Then Mars → Vesta with a load that fits your limits, or empty within the allowance"))
        // After an empty hop, never another; nor when no paying flight
        // would follow, nor with nothing left to spend.
        let plain = "Then Mars → Vesta, if a load fits your limits."
        #expect(after(line, flight: 1, flyingEmpty: true) == plain)
        #expect(after(line, flight: 5) == plain)
        #expect(after(line, flight: 1, left: 0) == plain)
        #expect(after(opensEmpty(budget: nil), flight: 1, left: nil) == plain)
        let open = StandingOrders(home: ceres, trips: 6, maximumSpend: 500, cashReserve: 0)
        let next = after(open, flight: 1, left: nil)
        #expect(next == "Then from Mars, the next port is chosen by your priority and limits." && !next.contains("best"))
        #expect(!StandingStatusText.openNext.contains("best"))

        // A line waiting at its berth: with allowance left, the wait may
        // also end on an empty hop; without one, only a load ends it.
        let ship = try #require(store.state.player.activeShip)
        try #require(store.send(.schedule(.standing(opensEmpty(budget: 100)), ship: ship)).wasAccepted)
        let waiting = try #require(store.state.orders.standing)
        #expect(store.state.activeJourney == nil && waiting.repositioning == nil, "Too little allowance: it waits")
        #expect(StandingStatusText.waiting(waiting, at: ceres, landed: 0, catalog: catalog)
                .hasSuffix("or until a paying load is in sight at Mars for an empty hop within the allowance."))
        #expect(StandingStatusText.waiting(waiting, at: ceres, landed: 5, catalog: catalog)
                == "No departure fits your limits yet. Nothing is bought, signed or boarded until one does.")
    }

    /// After a paid first flight with no onward load, three flights or
    /// more may still fly empty there; the desk promises neither a stop nor
    /// a hop, and never looks a third leg out.
    @Test func aMissedReturnPromisesNeitherAStopNorAHop() throws {
        let catalog = try ready().catalog
        let may = StandingForecastText.afterMiss(opensEmpty(trips: 3), at: mars, catalog: catalog)
        #expect(may.hasPrefix("It may fly empty to Vesta") && may.contains("otherwise it waits up to 10 days there, then stops."), "\(may)")
        // Two flights leave nothing to follow a hop; no allowance never hops.
        #expect(StandingForecastText.afterMiss(opensEmpty(trips: 2), at: mars, catalog: catalog)
                == StandingForecastText.stopping(opensEmpty(trips: 2), at: catalog.portName(mars)))
        #expect(!StandingForecastText.afterMiss(opensEmpty(budget: nil), at: mars, catalog: catalog).contains("empty"))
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

    /// The allowance at the hop's exact charge flies it; a credit less
    /// declines, naming both figures.
    @Test func theAllowanceMustCoverTheWholeCharge() throws {
        let store = try ready()
        guard case .empty(let quote) = try first(opensEmpty(), store) else {
            Issue.record("Expected an empty hop")
            return
        }
        guard case .empty(let exact) = try first(opensEmpty(budget: quote.charge), store) else {
            Issue.record("\(quote.charge) cr covers a \(quote.charge) cr hop")
            return
        }
        #expect(exact.charge == quote.charge && exact.allowanceLeft == 0)
        guard case .none(_, let declined?) = try first(opensEmpty(budget: quote.charge - 1), store),
              case .overAllowance(let charge, let remaining) = declined else {
            Issue.record("A credit short declines")
            return
        }
        #expect(charge == quote.charge && remaining == quote.charge - 1)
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

        // Landed: the same charge, marked on the arrival as well.
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        let after = try #require(store.state.orders.standing)
        let landed = try #require(after.repositioning?.last)
        #expect(landed.landed && landed.charged == quote.charge && after.repositionAllowanceLeft == 2_000 - quote.charge)
        #expect(EmptyHopText.lastHop(landed, ended: false) == (title: "Last empty hop", detail: "Charged \(quote.charge.credits)"))
        let arrival = try #require(store.state.orders.entries.last { $0.emptyLeg != nil && $0.kind == .arrived }?.emptyLeg)
        #expect(arrival == mark, "The arrival repeats the departure's figures")
        #expect(identifiers(EmptyHopLogMark(mark: arrival)) == ["orders.log.emptyHop"])
        // The landing names what is left, not the charge a second time.
        #expect(EmptyHopText.landed(arrival) == "\((2_000 - quote.charge).credits) left · charged at departure")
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
        measure(EmptyHopLogMark(mark: mark), "log mark", tall: 10)
    }
}

/// A view in a key window off screen, read as an assistive client reads it
/// and pressed or clicked as one does.
@MainActor
private struct PanelWindow {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(_ view: some View, size: CGSize) {
        host = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)
            .gameDialogHost().environment(\.colorScheme, .dark)))
        window = NSWindow(contentRect: CGRect(x: -8_000, y: -8_000, width: size.width, height: size.height),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        settle()
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    func settle(_ rounds: Int = 4) {
        for _ in 0..<rounds { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    @discardableResult
    func wait(_ seconds: Double = 10, until done: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end {
            try? await Task.sleep(for: .milliseconds(40))
            settle(1)
        }
        return done()
    }

    private func withAccessibility<T>(_ body: () -> T) -> T {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        return body()
    }

    private static func read(_ object: NSObject, _ getter: String) -> Any? {
        object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
    }

    private func nodes() -> [NSObject] {
        func walk(_ node: Any) -> [NSObject] {
            guard let object = node as? NSObject else { return [] }
            return [object] + ((Self.read(object, "accessibilityChildren") as? [Any]) ?? []).flatMap(walk)
        }
        return walk(host)
    }

    func identifiers() -> [String] {
        withAccessibility { nodes().compactMap { Self.read($0, "accessibilityIdentifier") as? String } }
    }

    func has(_ id: String) -> Bool { identifiers().contains(id) }

    func count(_ id: String) -> Int { identifiers().filter { $0 == id }.count }

    private func element(_ id: String) -> NSObject? {
        nodes().first { Self.read($0, "accessibilityIdentifier") as? String == id }
    }

    func frame(_ id: String) -> CGRect? {
        withAccessibility { element(id).flatMap { (Self.read($0, "accessibilityFrame") as? NSValue)?.rectValue } }
    }

    var content: CGRect { window.convertToScreen(host.convert(host.bounds, to: nil)) }

    /// Everything an assistive client reads for the element and inside it.
    func label(_ id: String) -> String? {
        func words(_ node: NSObject) -> [String] {
            let own = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].map { Self.read(node, $0) }
                .compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }.filter { !$0.isEmpty }
            let inner = ((Self.read(node, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }.flatMap(words)
            return own + inner
        }
        return withAccessibility { element(id).map { words($0).joined(separator: " ") } }
    }

    func enabled(_ id: String) -> Bool? {
        withAccessibility { element(id).flatMap { Self.read($0, "isAccessibilityEnabled") as? Bool } }
    }

    /// Presses an element as an assistive client does, wherever it is scrolled.
    func press(_ id: String) throws {
        let target = try #require(withAccessibility { element(id) }, "No \(id) in \(identifiers())")
        let action = NSSelectorFromString("accessibilityPerformPress")
        try #require(target.responds(to: action), "\(id) cannot be pressed")
        withAccessibility { _ = target.perform(action) }
        settle()
    }

    /// A real click in the middle of the element labelled `text`.
    func click(labelled text: String) throws {
        let frame = try #require(withAccessibility {
            nodes().first { Self.read($0, "accessibilityLabel") as? String == text }
                .flatMap { (Self.read($0, "accessibilityFrame") as? NSValue)?.rectValue }
        })
        try click(at: frame)
    }

    /// A real click in the middle of the element with this identifier.
    func click(_ id: String) throws {
        try click(at: try #require(frame(id), "No \(id) in \(identifiers())"))
    }

    /// The field's text as an assistive client reads it.
    func text(_ id: String) -> String? {
        withAccessibility { element(id).flatMap { Self.read($0, "accessibilityValue") as? String } }
    }

    /// Keys typed into whatever has focus, each its own press.
    func type(_ keys: [(String, UInt16)]) {
        for (characters, code) in keys {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
                else { continue }
                window.sendEvent(event)
            }
            settle()
        }
    }

    private func click(at frame: CGRect) throws {
        let point = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            window.sendEvent(event)
        }
        settle()
    }
}

/// The allowance on the real Orders desk: the Pipit at Ceres on seed 31, a
/// saved Ceres → Mars → Vesta circuit loaded as a strategy. Nothing pays to
/// Mars, so the line can open only by waiting or, with the allowance on,
/// by flying empty on the evidence of a load at Mars.
@MainActor @Suite(.serialized)
struct StandingRepositioningDeskTests {
    private func ready() throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: nil, clock: WallClock(),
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

    private func circuit(budget: Int?) -> StandingOrders {
        StandingOrders(home: ceres, circuitStops: [mars, vesta], work: .freight, trips: 6, maximumSpend: 3_000,
                       cashReserve: 100, fuelReserve: 0, minimumNet: 1, waitDays: 10, service: true,
                       repositionBudget: budget)
    }

    /// The Orders desk with `terms` saved as the only strategy and loaded.
    private func desk(_ store: GameStore, loading terms: StandingOrders, size: CGSize) async throws -> PanelWindow {
        try #require(store.send(.saveStandingPreset(terms, name: "Mars loop", replacing: nil)).wasAccepted)
        let desk = PanelWindow(OrderDesk(store: store, request: .desk, close: {}), size: size)
        try desk.click(labelled: "Standing")
        #expect(await desk.wait { desk.has("standing.start") }, "\(desk.identifiers())")
        // A fresh draft is open routing: the allowance can't be switched on.
        #expect(desk.has(EmptyHopAllowanceControl.ID.toggle) && desk.has(EmptyHopAllowanceControl.ID.off))
        #expect(desk.label(EmptyHopAllowanceControl.ID.off)?.contains("Needs a fixed line or circuit.") == true)
        #expect(desk.enabled(EmptyHopAllowanceControl.ID.toggle) == false)
        try desk.press("standing.strategies")
        #expect(await desk.wait { desk.has("strategies.load") }, "\(desk.identifiers())")
        try desk.press("strategies.load")
        #expect(await desk.wait { desk.has("standing.bar.empty") || desk.has("standing.bar.wait") }, "\(desk.identifiers())")
        return desk
    }

    /// Off in the loaded draft, the line can only wait. Switched on, the
    /// desk shows the engine's own empty hop, names the allowance and its
    /// amount by the start key, and starting flies exactly that hop.
    @Test func switchingOnShowsAndFliesTheFreshEmptyHop() async throws {
        let store = try ready()
        let desk = try await desk(store, loading: circuit(budget: nil), size: CGSize(width: 1_075, height: 710))
        defer { desk.close() }
        typealias ID = EmptyHopAllowanceControl.ID
        #expect(desk.has("standing.bar.wait") && !desk.has("standing.authorizes"), "\(desk.identifiers())")
        #expect(desk.enabled(ID.toggle) == true && !desk.has(ID.budget))

        try desk.press(ID.toggle)
        #expect(await desk.wait { desk.has("standing.bar.empty") }, "\(desk.identifiers())")
        var terms = circuit(budget: 3_000)
        guard case .empty(let quote) = try store.transferPlanner.standingFirstFlight(terms, from: store.state,
                                                                                     catalog: store.catalog) else {
            Issue.record("Expected an empty hop")
            return
        }
        #expect(desk.has(ID.budget) && desk.has("standing.emptyHop.preview"))
        #expect(desk.label("standing.authorizes")?.contains("Fly empty to the next port · up to 3,000 cr in all") == true)
        #expect(desk.label("standing.bar.empty")?.contains("Mars") == true)
        #expect(desk.label("standing.bar.empty")?.contains(quote.charge.credits) == true)
        #expect(desk.label("standing.emptyHop.preview.route")?.contains("No qualifying load for Ceres → Mars") == true)
        for id in ["standing.emptyHop.preview", "standing.bar.empty", ID.toggle, ID.budget] {
            #expect(desk.count(id) == 1, "\(id) once in \(desk.identifiers())")
        }
        // In view, inside the window.
        for id in ["standing.start", "standing.bar.empty"] {
            let frame = try #require(desk.frame(id))
            #expect(desk.content.insetBy(dx: -1, dy: -1).contains(frame), "\(id) at \(frame)")
        }

        #expect(desk.enabled("standing.start") == true)
        try desk.press("standing.start")
        #expect(await desk.wait { store.state.activeJourney != nil }, "\(String(describing: store.lastResult))")
        terms.repositionBudget = 3_000
        #expect(store.state.orders.active?.standing == terms)
        let record = try #require(store.state.orders.standing?.repositioning)
        #expect(store.state.activeJourney?.destination == mars && record.charged == quote.charge && record.departures == 1)
        // The running line: the "now" card names the hop, the allowance once.
        #expect(await desk.wait { desk.has("standing.status.emptyHop") }, "\(desk.identifiers())")
        #expect(desk.count("standing.emptyHop.status.allowance") == 1 && !desk.has("standing.emptyHop.status.last"))
        let left = desk.label("standing.emptyHop.status.allowance") ?? ""
        #expect(left.contains("\((3_000 - quote.charge).credits) of 3,000 cr left"), "\(left)")
    }

    /// One flight can't carry the allowance: stepping down to it clears it
    /// with a note naming the amount, and stepping back up never restores
    /// it. On the one-column desk, nothing runs past the window.
    @Test func oneFlightClearsTheAllowanceWithANote() async throws {
        let store = try ready()
        let desk = try await desk(store, loading: circuit(budget: 2_000), size: CGSize(width: 600, height: 430))
        defer { desk.close() }
        typealias ID = EmptyHopAllowanceControl.ID
        #expect(await desk.wait { desk.has("standing.bar.empty") }, "\(desk.identifiers())")
        #expect(desk.label("standing.authorizes")?.contains("2,000 cr in all") == true)
        for (id, frame) in [ID.toggle, ID.budget, "standing.emptyHop.preview", "standing.start"].compactMap({ id in desk.frame(id).map { (id, $0) } }) {
            #expect(frame.width > 0 && frame.minX >= desk.content.minX - 1 && frame.maxX <= desk.content.maxX + 1, "\(id) at \(frame)")
        }

        for _ in 0..<5 { try desk.press("standing.trips.minus") }
        #expect(await desk.wait { desk.has("standing.notes") }, "\(desk.identifiers())")
        #expect(desk.label("standing.notes")?.contains("Fly empty to reposition (2,000 cr) is now off. Needs 2 or more flights.") == true)
        #expect(!desk.has(ID.budget) && desk.label(ID.off)?.contains("Needs 2 or more flights.") == true)
        #expect(desk.label("standing.authorizes")?.contains("Fly empty") != true)

        try desk.press("standing.trips.plus")
        #expect(await desk.wait { desk.has("standing.bar.wait") }, "\(desk.identifiers())")
        #expect(!desk.has(ID.budget) && !desk.has("standing.bar.empty"), "Two flights again: still off")
        // Switched on again on purpose, at the amount it shows: the "now
        // off" note no longer holds and goes.
        try desk.press(ID.toggle)
        #expect(await desk.wait { desk.has(ID.budget) && !desk.has("standing.notes") }, "\(desk.identifiers())")
        #expect(desk.label("standing.authorizes")?.contains("up to 3,000 cr in all") == true)
        #expect(store.state.orders.active == nil, "Nothing was approved")
    }

    /// Typing "12" flights passes through "1" without clearing the
    /// allowance; settling on one flight clears it with the note.
    @Test func typingAFlightCountClearsOnlyWhatItSettlesOn() async throws {
        let store = try ready()
        let desk = try await desk(store, loading: circuit(budget: 2_000), size: CGSize(width: 1_075, height: 710))
        defer { desk.close() }
        typealias ID = EmptyHopAllowanceControl.ID
        #expect(await desk.wait { desk.has("standing.bar.empty") }, "\(desk.identifiers())")
        try desk.click("standing.trips")
        (desk.window.firstResponder as? NSTextView)?.selectAll(nil)
        desk.type([("1", 18), ("2", 19)])
        #expect(desk.text("standing.trips") == "12")
        desk.type([("\r", 36)])
        #expect(await desk.wait { desk.has("standing.bar.empty") }, "\(desk.identifiers())")
        #expect(desk.has(ID.budget) && !desk.has("standing.notes"), "\(desk.identifiers())")
        #expect(desk.label("standing.authorizes")?.contains("up to 2,000 cr in all") == true)

        try desk.click("standing.trips")
        (desk.window.firstResponder as? NSTextView)?.selectAll(nil)
        desk.type([("1", 18), ("\r", 36)])
        #expect(await desk.wait { desk.has("standing.notes") }, "\(desk.identifiers())")
        #expect(desk.label("standing.notes")?.contains("Fly empty to reposition (2,000 cr) is now off.") == true)
        #expect(!desk.has(ID.budget) && store.state.orders.active == nil)
    }

    /// An allowance too small for the hop: the line waits, and the desk
    /// says why no hop flies and what to raise.
    @Test func aShortAllowanceWaitsAndSaysWhy() async throws {
        let store = try ready()
        let desk = try await desk(store, loading: circuit(budget: 100), size: CGSize(width: 1_075, height: 710))
        defer { desk.close() }
        #expect(await desk.wait { desk.has("standing.emptyHop.declined") }, "\(desk.identifiers())")
        #expect(desk.has("standing.bar.wait") && desk.has("standing.issue"))
        #expect(desk.label("standing.emptyHop.declined.fix")?.contains("Raise the allowance.") == true)
        #expect(desk.label("standing.authorizes")?.contains("100 cr in all") == true)
    }
}
