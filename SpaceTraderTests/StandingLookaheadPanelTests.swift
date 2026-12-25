import AppKit
import Foundation
import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI
import Testing
@testable import SpaceTrader

// Look one stop ahead on the standing desk (beta 25 #4): the brief reads
// the engine's own weighing from a priced preview and says what won, or why
// nothing was weighed, without promising the second load.

private let calculator = DeterministicTransferCalculator()
private let planner = GameTransferPlanner(transferQuoting: calculator)
private let engine = CoreLoopCommandHandler(transferQuoting: calculator)
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let catalog = GameContent.newCareer.catalog

/// A signed dockworker at Ceres with an empty hold, `days` after the license.
private func docked(seed: UInt64, days: Int = 0) throws -> GameState {
    var state = GameContent.newCareer.initialState
    state.worldSeed = seed
    func send(_ command: GameCommand) throws {
        let reply = engine.transition(for: command, from: state, catalog: catalog)
        try #require(reply.result.wasAccepted, "\(command)")
        state = reply.state
    }
    var license = try #require(catalog.registry?.draft())
    license.origin = .dockworker
    try send(.signLicense(license))
    let port = try #require(state.player.currentStation), ship = try #require(state.player.activeShip)
    for (item, quantity) in (state.player.boardedShip?.cargo ?? [:]).sorted(by: { $0.key.rawValue < $1.key.rawValue }) where quantity > 0 {
        try send(.sell(commodity: item, quantity: quantity, station: port, ship: ship))
    }
    if days > 0 { try send(.advanceTime(to: state.currentTime.addingDays(days))) }
    return state
}

/// The route survey's standard terms.
private func line(_ state: GameState, priority: TradePriority = .perTrip, trips: Int = 12,
                  otherPort: StationID? = nil, weighs: Bool = true) throws -> StandingOrders {
    let credits = state.player.credits
    var terms = StandingOrders(home: try #require(state.player.currentStation), otherPort: otherPort, work: .mixed,
                               priority: priority, trips: trips, maximumSpend: min(999_999, max(500, credits - credits / 4)),
                               cashReserve: min(5_000, credits / 5), fuelReserve: 2, minimumNet: 50)
    terms.weighsNextLeg = weighs
    return terms
}

private func leg(_ port: StationID, _ load: String, net: Int, days: Int64, spent: Int = 200, service: Int = 0) -> LookaheadBrief.Leg {
    .init(port: port, portName: catalog.portName(port), load: load, net: net,
          seconds: days * CoreLoopCommandHandler.gameDaySeconds, spent: spent, serviceCost: service)
}

private func path(rank: Int, _ first: LookaheadBrief.Leg, then: LookaheadBrief.Ending, published: Bool = true) -> LookaheadBrief.Path {
    var net = first.net, seconds = first.seconds
    switch then {
    case .next(let next, _):
        net += next.net
        seconds += next.seconds
    case .missing(_, let wait):
        seconds += Int64(wait) * CoreLoopCommandHandler.gameDaySeconds
    case .lastFlight, .cashGoal, .stops: break
    }
    return .init(rank: rank, first: first, then: then, searched: true, passengersPublished: published,
                 totalNet: net, totalSeconds: seconds,
                 ratePerDay: Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(max(1, seconds)))
}

private func brief(_ decision: NextLegDecision, chosen: LookaheadBrief.Path? = nil, other: LookaheadBrief.Path? = nil,
                   compared: Int = 4, priority: TradePriority = .perTrip, route: LookaheadBrief.Route = .open,
                   uncertainties: [NextLegUncertainty]? = nil) -> LookaheadBrief {
    let known: [NextLegUncertainty] = chosen.map { $0.searched ? [.projectedLanding, .forecastSecondLoad] : [.projectedLanding] } ?? []
    return LookaheadBrief(decision: decision, chosen: chosen, other: other, compared: compared, flightsLeft: 12,
                          uncertainties: uncertainties ?? known, priority: priority, route: route, maximumSpend: 1_500)
}

@MainActor @Suite(.serialized)
struct StandingLookaheadPanelTests {
    // MARK: The engine's own weighing

    /// Seeds where the engine's comparison moves an open mixed line at
    /// Ceres off its one-leg pick (StandingNextLegTests).
    @Test(arguments: [(UInt64(17), 100, TradePriority.perTrip), (17, 100, .balanced), (1, 0, .perTrip)])
    func aChangedPickNamesTheUsualPickAndBothTotals(_ seed: UInt64, _ days: Int, _ priority: TradePriority) throws {
        let state = try docked(seed: seed, days: days)
        let terms = try line(state, priority: priority)
        let preview = try planner.standingPreview(terms, from: state, catalog: catalog)
        let weighing = try #require(preview.weighing)
        let brief = try #require(LookaheadBrief(preview, line: terms, catalog: catalog))
        guard case .changed(let rank) = brief.decision else {
            Issue.record("Expected a changed pick, got \(brief.decision)")
            return
        }
        let chosen = try #require(brief.chosen), usual = try #require(brief.other)
        let flown = try #require(weighing.flown), pick = try #require(weighing.alternative)
        // The engine's rows, named: the flown departure is the preview's first flight.
        #expect(chosen.rank == rank && rank > 1 && usual.rank == 1)
        #expect(chosen.first.port == preview.first.plan.destination && chosen.first.spent == preview.first.spent)
        #expect(chosen.totalNet == flown.totalNet && chosen.totalSeconds == flown.totalSeconds && chosen.ratePerDay == flown.ratePerDay)
        #expect(usual.totalNet == pick.totalNet && usual.first.port == pick.first.destination)
        #expect(chosen.first.net == flown.first.projectedNet && usual.first.net == pick.first.projectedNet)
        #expect(chosen.first.portName == catalog.portName(chosen.first.port) && !chosen.first.load.isEmpty)
        let contrast = chosen.first.port == usual.first.port
            ? "\(chosen.first.load) over \(usual.first.load) to \(chosen.first.portName)"
            : "\(chosen.first.portName) over \(usual.first.portName)"
        #expect(brief.headline == "Chose " + contrast)
        #expect(brief.tone == .good)
        // Comparable: both rows, with the totals' difference spelled out.
        #expect(brief.rows.map(\.label) == ["Chosen", "Usual pick"])
        #expect(brief.rows.map(\.total) == [chosen.totalNet.netText, usual.totalNet.netText])
        let tradeoff = try #require(brief.tradeoff)
        #expect(tradeoff.hasPrefix("vs usual pick: "))
        if priority == .perTrip { #expect(chosen.totalNet > usual.totalNet && tradeoff.contains(" over two flights")) }
        #expect(brief.showsRate == (priority != .perTrip || chosen.ratePerDay < usual.ratePerDay))
        // The possible next flight is the engine's forecast, never booked.
        let next = try #require(chosen.next)
        #expect(next.port == weighing.possibleNext?.destination && next.net == weighing.possibleNext?.net)
        #expect(brief.ending == nil)
        #expect(brief.notes.first?.hasPrefix("Only an estimate. Just the first flight is booked") == true)
        #expect(brief.notes.contains { $0.contains("#\(rank) departure") })
        #expect(brief.notes.contains("Next-port freight assumes the lowest seasonal pay the rules allow."))
        #expect(brief.notes.contains { $0.contains("passenger listings") || $0.contains("Passenger listings") }
                == weighing.uncertainties.contains(.unpublishedParties))
        // The same preview gives the same words.
        #expect(LookaheadBrief(preview, line: terms, catalog: catalog) == brief)
    }

    @Test func aLineThatDoesNotLookAheadHasNoBrief() throws {
        let state = try docked(seed: 17, days: 100)
        let terms = try line(state, weighs: false)
        #expect(StandingOrders(home: ceres, maximumSpend: 500, cashReserve: 0).weighsNextLeg == false)
        let preview = try planner.standingPreview(terms, from: state, catalog: catalog)
        #expect(LookaheadBrief(preview, line: terms, catalog: catalog) == nil)
    }

    @Test func theLastFlightHasNothingToWeigh() throws {
        let state = try docked(seed: 17, days: 100)
        let terms = try line(state, trips: 1)
        let preview = try planner.standingPreview(terms, from: state, catalog: catalog)
        let brief = try #require(LookaheadBrief(preview, line: terms, catalog: catalog))
        #expect(brief.decision == .fallback(.lastFlight) && brief.chosen == nil && brief.rows.isEmpty)
        #expect(brief.headline == "Last flight: nothing after it to weigh")
        #expect(brief.tradeoff == nil && brief.ending == nil)
        #expect(brief.notes.contains("With one flight left, the line flies its usual pick."))
    }

    @Test func aFirstLandingAtTheTargetSaysSo() throws {
        let state = try docked(seed: 17, days: 100)
        var terms = try line(state)
        terms.stopAtCash = state.player.credits + 1
        let preview = try planner.standingPreview(terms, from: state, catalog: catalog)
        let brief = try #require(LookaheadBrief(preview, line: terms, catalog: catalog))
        #expect(brief.decision == .fallback(.reachesTarget))
        #expect(brief.headline == "This landing should reach your cash target")
        let chosen = try #require(brief.chosen)
        guard case .cashGoal(let credits, let goal) = chosen.then else {
            Issue.record("Expected the target, got \(chosen.then)")
            return
        }
        #expect(goal == terms.stopAtCash && credits >= goal)
        #expect(brief.ending == "Landing near \(credits.credits) reaches your \(goal.credits) target: the line pauses at \(chosen.first.portName).")
        #expect(brief.rows.isEmpty && brief.tradeoff == nil)
    }

    // MARK: Every ending in words

    @Test func eachFallbackHasItsOwnReason() {
        #expect(brief(.fallback(.onlyChoice), compared: 0).headline == "One kind of departure here: nothing to weigh")
        #expect(brief(.fallback(.onlyChoice), compared: 0).notes.contains("Every eligible departure goes to the same port with the same load."))
        let unprojected = brief(.fallback(.unprojected), compared: 0)
        #expect(unprojected.headline == "Couldn’t project ahead: flying the usual pick" && unprojected.tone == .warning)
        #expect(unprojected.notes.count == 2 && unprojected.rows.isEmpty)
        // Set aside: the pick and the first rival it would not trade for.
        let mine = path(rank: 1, leg(vesta, "Water job", net: 600, days: 47), then: .next(leg(ceres, "Machinery job", net: 400, days: 45), eligible: 3))
        let stranded = path(rank: 2, leg(mars, "Iron Ore job", net: 900, days: 60),
                            then: .missing(.belowFloor(bestNet: 20, floor: 50), waitDays: 30))
        let aside = brief(.fallback(.noComparableAlternative), chosen: mine, other: stranded, compared: 2)
        #expect(aside.headline == "Usual pick: no alternative holds up past landing")
        #expect(aside.rows.map(\.label) == ["Chosen", "Set aside"])
        #expect(aside.rows.last?.route == "\(catalog.portName(mars)) · no work")
        #expect(aside.tradeoff == nil)
    }

    @Test func endingsNameThePortTheWaitAndTheReason() {
        let first = leg(vesta, "Water job", net: 600, days: 47)
        let waits = brief(.kept, chosen: path(rank: 1, first, then: .missing(.belowFloor(bestNet: 20, floor: 50), waitDays: 30)),
                          route: .twoPort)
        #expect(waits.ending == "No eligible return expected from \(catalog.portName(vesta)). "
                + "The best nets +20 cr, below your 50 cr floor. The ship would wait up to 30 days unpaid, then stop.")
        #expect(waits.tone == .warning)
        let none = brief(.kept, chosen: path(rank: 1, first, then: .missing(.noEligibleLoad(destination: nil, budget: 900, fuelReserve: 2), waitDays: 0)),
                         route: .circuit)
        #expect(none.ending == "No eligible load to the next stop expected from \(catalog.portName(vesta)). "
                + "Nothing fits 900 cr with 2 fuel in reserve. The line would stop there.")
        let stops = brief(.kept, chosen: path(rank: 1, first, then: .stops("Settlement below the authorized floor.")))
        #expect(stops.ending == "The line would stop at \(catalog.portName(vesta)). Settlement below the authorized floor.")
        let last = brief(.kept, chosen: path(rank: 1, first, then: .lastFlight))
        #expect(last.ending == "No flight left after this one: the orders end at \(catalog.portName(vesta)).")
    }

    @Test func theTradeoffShowsRateWhenItMatters() {
        // More in total, slower per day: the rate appears even per trip.
        let usual = path(rank: 1, leg(vesta, "Water job", net: 600, days: 40), then: .next(leg(ceres, "2 passengers", net: 400, days: 40), eligible: 2))
        let longer = path(rank: 3, leg(mars, "Iron Ore job", net: 900, days: 70), then: .next(leg(ceres, "Machinery job", net: 300, days: 50), eligible: 1))
        let slower = brief(.changed(rank: 3), chosen: longer, other: usual)
        #expect(longer.ratePerDay < usual.ratePerDay && slower.showsRate)
        #expect(slower.headline == "Chose \(catalog.portName(mars)) over \(catalog.portName(vesta))")
        #expect(slower.tradeoff == "vs usual pick: +200 cr over two flights · 2.5 cr less per day · 40 days longer")
        #expect(slower.rows.map(\.route) == ["\(catalog.portName(mars)) → \(catalog.portName(ceres))",
                                             "\(catalog.portName(vesta)) → \(catalog.portName(ceres))"])
        #expect(slower.rows.map(\.days) == ["120 d", "80 d"] && slower.rows.map(\.rate) == ["10.0 cr/d", "12.5 cr/d"])
        #expect(slower.rows.first?.detail == "Chosen, #3 in the usual ranking: Iron Ore job to \(catalog.portName(mars)), +900 cr, "
                + "then possibly Machinery job to \(catalog.portName(ceres)), +300 cr. +1,200 cr over 120 d, 10.0 cr/d.")
        // Faster and richer per trip: no rate to clutter it.
        let quicker = path(rank: 2, leg(mars, "Iron Ore job", net: 900, days: 40), then: .next(leg(ceres, "Machinery job", net: 300, days: 30), eligible: 1))
        let plain = brief(.changed(rank: 2), chosen: quicker, other: usual)
        #expect(!plain.showsRate && plain.rows.allSatisfy { $0.rate == nil })
        #expect(plain.tradeoff == "vs usual pick: +200 cr over two flights · 10 days shorter")
        // Per day: always the rate.
        #expect(brief(.changed(rank: 2), chosen: quicker, other: usual, priority: .daily).tradeoff
                == "vs usual pick: +200 cr over two flights · 4.6 cr more per day · 10 days shorter")
        // Kept: the runner-up by name, and a tie reads as one.
        let kept = brief(.kept, chosen: usual, other: path(rank: 2, leg(mars, "Water job", net: 600, days: 40),
                                                           then: .next(leg(ceres, "2 passengers", net: 400, days: 40), eligible: 2)))
        #expect(kept.headline == "Kept \(catalog.portName(vesta)): best over two flights")
        #expect(kept.rows.map(\.label) == ["Usual pick", "Runner-up"])
        #expect(kept.tradeoff == "vs \(catalog.portName(mars)): ±0 cr over two flights")
        // One port, two loads: the loads tell them apart.
        let cabin = path(rank: 2, leg(vesta, "3 passengers", net: 900, days: 40), then: .lastFlight)
        #expect(brief(.changed(rank: 2), chosen: cabin, other: usual).headline
                == "Chose 3 passengers over Water job to \(catalog.portName(vesta))")
    }

    @Test func theFinePrintCoversServiceSpendAndUnpublishedParties() {
        let next = leg(ceres, "Machinery job", net: 300, days: 30, spent: 420, service: 80)
        let first = leg(mars, "Iron Ore job", net: 900, days: 40, spent: 600, service: 120)
        let chosen = path(rank: 2, first, then: .next(next, eligible: 5), published: false)
        let brief = brief(.changed(rank: 2), chosen: chosen, other: path(rank: 1, leg(vesta, "Water job", net: 100, days: 20), then: .lastFlight),
                          uncertainties: [.projectedLanding, .forecastSecondLoad, .unpublishedParties])
        #expect(brief.notes == [
            "Only an estimate. Just the first flight is booked; nothing after it is signed or bought. The line rechecks the board when it lands.",
            "This is the line’s #2 departure by its usual ranking, out of 4 distinct departures compared (the limit is 4).",
            "The first landing is projected with news published today.",
            "Next-port freight assumes the lowest seasonal pay the rules allow.",
            "Passenger listings for that landing are not published yet, so no cabin fares count there.",
            "Service of 120 cr is paid first and counted in the net and your 1,500 cr cap.",
            "The next flight would spend about 420 cr of your 1,500 cr cap, 80 cr of it service.",
            "5 departures may qualify there; only the line’s usual pick is counted.",
        ])
    }

    @Test func loadsNameTheirCargo() throws {
        let state = try docked(seed: 17, days: 100)
        let search = try planner.standingDepartures(try line(state), from: state, catalog: catalog)
        for plan in search.departures {
            let text = LookaheadBrief.load(plan, catalog: catalog)
            if let job = plan.offer { #expect(text.hasPrefix(catalog.good(job.commodity) + " job")) }
            else if let cabin = plan.cabin { #expect(text == cabin.seatLabel) }
            else if let goods = plan.purchases.first { #expect(text.hasPrefix("\(goods.quantity) × \(catalog.good(goods.commodity))")) }
        }
        #expect(LookaheadBrief.days(0) == "<1 d" && LookaheadBrief.days(CoreLoopCommandHandler.gameDaySeconds * 92) == "92 d")
    }

    // MARK: On screen

    private final class Choice: ObservableObject { @Published var on = false }

    private struct Desk: View {
        @ObservedObject var choice: Choice
        let brief: LookaheadBrief
        let narrow: Bool

        var body: some View {
            OrderColumns(narrow: narrow) {
                VStack(alignment: .leading, spacing: 13) {
                    InstrumentLabel("Standing orders", tone: PortPalette.keyLight)
                    StandingLookaheadToggle(isOn: $choice.on)
                }
            } right: {
                VStack(alignment: .leading, spacing: 12) {
                    InstrumentLabel("First flight", tone: PortPalette.instrumentBlue)
                    StandingLookaheadPanel(brief: brief, catalog: catalog)
                }
            }
        }
    }

    private func window(_ view: some View, size: CGSize) -> (NSWindow, NSHostingView<AnyView>) {
        let content = view.frame(width: size.width, height: size.height).foregroundStyle(PortPalette.ink)
            .tint(PortPalette.keyLight).background(PortPalette.instrument)
        let host = NSHostingView(rootView: AnyView(content.environment(\.colorScheme, .dark)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.animationBehavior = .none
        window.orderFrontRegardless()
        settle(host)
        return (window, host)
    }

    private func settle(_ host: NSView) {
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.06)) }
    }

    private func elements(_ host: NSView) -> [(String, NSObject)] {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        func read(_ object: NSObject, _ getter: String) -> Any? {
            object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
        }
        func walk(_ node: Any) -> [(String, NSObject)] {
            guard let object = node as? NSObject else { return [] }
            let own = (read(object, "accessibilityIdentifier") as? String).map { [($0, object)] } ?? []
            return own + ((read(object, "accessibilityChildren") as? [Any]) ?? []).flatMap(walk)
        }
        var found: [(String, NSObject)] = []
        for _ in 0..<20 where found.isEmpty {
            found = walk(host)
            if found.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        }
        return found
    }

    private func frames(_ host: NSView) -> [(String, CGRect)] {
        elements(host).compactMap { id, element in
            guard element.responds(to: NSSelectorFromString("accessibilityFrame")),
                  let frame = (element.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue else { return nil }
            return (id, frame)
        }
    }

    private func press(_ id: String, in host: NSView) throws {
        let element = try #require(elements(host).first { $0.0 == id }?.1, "No \(id)")
        let action = NSSelectorFromString("accessibilityPerformPress")
        try #require(element.responds(to: action), "\(id) cannot be pressed")
        _ = element.perform(action)
        settle(host)
    }

    private var changed: LookaheadBrief {
        let usual = path(rank: 1, leg(vesta, "Water job", net: 600, days: 40), then: .next(leg(ceres, "2 passengers", net: 400, days: 40), eligible: 2))
        let longer = path(rank: 3, leg(mars, "Iron Ore job + 2 passengers", net: 900, days: 70),
                          then: .next(leg(ceres, "Machinery job", net: 300, days: 50), eligible: 1), published: false)
        return brief(.changed(rank: 3), chosen: longer, other: usual,
                     uncertainties: [.projectedLanding, .forecastSecondLoad, .unpublishedParties])
    }

    /// The choice and the display at the desk's largest and smallest
    /// sizes: every part named once, inside the window, the fine print
    /// opening in place, and the choice off until the captain sets it.
    @Test(arguments: [(CGSize(width: 1_075, height: 710), false), (CGSize(width: 600, height: 430), true)])
    func theChoiceAndTheDisplayFitTheDesk(_ size: CGSize, _ narrow: Bool) throws {
        let choice = Choice()
        let (window, host) = window(Desk(choice: choice, brief: changed, narrow: narrow), size: size)
        defer { window.close() }
        typealias ID = StandingLookaheadPanel.ID
        let shown = [ID.toggle, ID.hint, ID.panel, ID.verdict, ID.estimate, ID.tradeoff, ID.next, ID.compare,
                     ID.chosen, ID.other, ID.details]
        let ids = elements(host).map(\.0).filter { $0.hasPrefix("standing.lookahead") }
        for id in shown { #expect(ids.filter { $0 == id }.count == 1, "\(id) in \(ids)") }
        #expect(!ids.contains(ID.notes) && !ids.contains(ID.ending))
        let content = window.convertToScreen(host.convert(host.bounds, to: nil))
        for (id, frame) in frames(host) where id.hasPrefix("standing.lookahead") {
            #expect(frame.width > 0 && frame.minX >= content.minX - 1 && frame.maxX <= content.maxX + 1,
                    "\(id) at \(frame) leaves \(content) at \(size)")
        }
        // A compact display: the panel is not a wall of text.
        let panel = try #require(frames(host).first { $0.0 == ID.panel }?.1)
        #expect(panel.height < 240, "\(panel) at \(size)")
        try press(ID.details, in: host)
        #expect(elements(host).map(\.0).filter { $0 == ID.notes }.count == 1)
        try press(ID.details, in: host)
        #expect(!elements(host).map(\.0).contains(ID.notes))
        #expect(!choice.on)
        try press(ID.toggle, in: host)
        #expect(choice.on)
    }

    /// A fallback with nothing compared shows the reason alone: no
    /// estimate tag, no comparison, no possible next flight.
    @Test func aFallbackShowsOnlyItsReason() throws {
        let (window, host) = window(StandingLookaheadPanel(brief: brief(.fallback(.lastFlight), compared: 0), catalog: catalog)
                                        .frame(width: 420), size: CGSize(width: 460, height: 300))
        defer { window.close() }
        let ids = Set(elements(host).map(\.0))
        typealias ID = StandingLookaheadPanel.ID
        #expect(ids.isSuperset(of: [ID.panel, ID.verdict, ID.details]))
        #expect(ids.isDisjoint(with: [ID.estimate, ID.next, ID.compare, ID.tradeoff, ID.ending]))
    }
}
