import AppKit
import Foundation
import GameContent
import GamePersistence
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
        #expect(brief.tone == (brief.strands ? .warning : .good))
        // Comparable: both rows, with the totals' difference spelled out.
        #expect(brief.rows.map(\.label) == ["Chosen", "Usual pick"])
        #expect(brief.rows.map(\.total) == [chosen.totalNet.netText, usual.totalNet.netText])
        let tradeoff = try #require(brief.tradeoff)
        #expect(tradeoff.hasPrefix("vs usual pick: "))
        #expect(tradeoff.contains(" in total"))
        #expect(chosen.totalNet > usual.totalNet || chosen.ratePerDay > usual.ratePerDay)
        #expect(brief.showsRate == (priority != .perTrip || chosen.ratePerDay < usual.ratePerDay))
        // The possible next flight is the engine's forecast, never booked.
        let next = try #require(chosen.next)
        #expect(next.port == weighing.possibleNext?.destination && next.net == weighing.possibleNext?.net)
        #expect(brief.ending == nil)
        #expect(brief.notes.first == "The next load is only an estimate. A paused order waits for you to resume. "
                + "The captain checks the board at each stop before taking work.")
        #expect(!brief.notes.contains { $0.contains("books") || $0.contains("Approving") })
        #expect(brief.notes.contains { $0.hasPrefix("This pick is #\(rank) in the usual ranking. Compared ") })
        #expect(brief.notes.contains { $0.hasPrefix("Totals use the first landing as projected") }
                == (flown.first.projectedNet != flown.first.forecastNet))
        #expect(brief.notes.contains("Next-port freight assumes the lowest seasonal pay the rules allow."))
        #expect(brief.notes.contains { $0.contains("passenger listings") || $0.contains("Passenger listings") }
                == weighing.uncertainties.contains(.unpublishedParties))
        // The same preview gives the same words.
        #expect(LookaheadBrief(preview, line: terms, catalog: catalog) == brief)
    }

    /// On a fixed line the possible next flight is the preview's own
    /// return, so the desk can show it once, in the look-ahead display.
    @Test func aFixedLinesPossibleNextIsThePreviewsReturn() throws {
        let state = try docked(seed: 17, days: 100)
        var checked = 0
        for priority in [TradePriority.perTrip, .balanced, .daily] {
            for port in [vesta, mars] {
                let terms = try line(state, priority: priority, otherPort: port)
                let preview = try planner.standingPreview(terms, from: state, catalog: catalog)
                let brief = try #require(LookaheadBrief(preview, line: terms, catalog: catalog))
                #expect(brief.route == .twoPort)
                guard let next = brief.chosen?.next else { continue }
                let back = try #require(preview.returning, "\(priority) \(port): \(preview.next)")
                #expect(next.port == back.leg.destination && next.net == back.net && next.spent == back.spent,
                        "\(priority) \(port)")
                #expect(brief.chosen?.first.port == preview.first.leg.destination)
                checked += 1
            }
        }
        #expect(checked > 0, "No fixed line here had a possible next flight to compare")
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
        #expect(!brief.notes.contains { $0.hasPrefix("Compared") }, "Nothing was ranked at the target")
    }

    // MARK: Every ending in words

    @Test func theSwitchIsAnOrdinaryOptInPermission() {
        var terms = StandingOrders(home: ceres, otherPort: vesta, work: .freight, trips: 12, maximumSpend: 900, cashReserve: 100)
        let permission = StandingPermission.weighsNextLeg
        #expect(StandingPermission.allCases.contains(permission) && permission.id == "standing.lookahead")
        #expect(!permission.isOn(terms) && StandingPermission.labels(terms).isEmpty)
        // Any work, any route: nothing switches it off.
        for work in StandingOrders.Work.allCases {
            terms.work = work
            #expect(permission.conflict(terms) == nil)
        }
        permission.set(true, in: &terms)
        #expect(terms.weighsNextLeg && StandingPermission.labels(terms) == [StandingLookaheadText.label])
        #expect(StandingPermission.clearIncompatible(&terms).isEmpty && terms.weighsNextLeg)
        terms.otherPort = nil
        #expect(permission.conflict(terms) == nil)
        #expect(StandingLookaheadText.note(terms) == StandingLookaheadText.hint)
        terms.trips = 1
        #expect(StandingLookaheadText.note(terms).hasPrefix("With one flight there is nothing after it to weigh"))
        // The help promises nothing past the next departure.
        #expect(permission.help == StandingLookaheadText.help)
        #expect(StandingLookaheadText.help.hasSuffix("The next load is only an estimate. "
                + "The preview reserves no onward work. Only the next departure is committed at dispatch."))
        #expect(!StandingLookaheadText.help.contains("booked") && !StandingLookaheadText.help.contains(";"))
        permission.set(false, in: &terms)
        #expect(!terms.weighsNextLeg)
    }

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
        #expect(aside.headline == "Usual pick kept: the others would stop the line or run out of time")
        #expect(aside.tone == .neutral)
        #expect(aside.rows.map(\.label) == ["Usual pick", "Set aside"])
        #expect(brief(.fallback(.noComparableAlternative), chosen: mine, compared: 1).headline
                == "Usual pick kept: no other departure could be projected")
        // The compared count is never set beside "nothing was weighed".
        #expect(!brief(.fallback(.unprojected), compared: 2).notes.contains { $0.hasPrefix("Compared") })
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
        #expect(slower.tradeoff == "vs usual pick: +200 cr in total · 2.5 cr less per day · 40 days longer")
        #expect(slower.rows.map(\.route) == ["\(catalog.portName(mars)) → \(catalog.portName(ceres))",
                                             "\(catalog.portName(vesta)) → \(catalog.portName(ceres))"])
        #expect(slower.rows.map(\.days) == ["120 d", "80 d"] && slower.rows.map(\.rate) == ["10.0 cr/d", "12.5 cr/d"])
        #expect(slower.rows.first?.detail == "Chosen, #3 in the usual ranking: Iron Ore job to \(catalog.portName(mars)), +900 cr, "
                + "then possibly Machinery job to \(catalog.portName(ceres)), +300 cr. +1,200 cr over 120 d, 10.0 cr/d.")
        // Faster and richer per trip: no rate to clutter it.
        let quicker = path(rank: 2, leg(mars, "Iron Ore job", net: 900, days: 40), then: .next(leg(ceres, "Machinery job", net: 300, days: 30), eligible: 1))
        let plain = brief(.changed(rank: 2), chosen: quicker, other: usual)
        #expect(!plain.showsRate && plain.rows.allSatisfy { $0.rate == nil })
        #expect(plain.tradeoff == "vs usual pick: +200 cr in total · 10 days shorter")
        // Per day: always the rate.
        #expect(brief(.changed(rank: 2), chosen: quicker, other: usual, priority: .daily).tradeoff
                == "vs usual pick: +200 cr in total · 4.6 cr more per day · 10 days shorter")
        // Kept: the runner-up by name, and a tie reads as one.
        let kept = brief(.kept, chosen: usual, other: path(rank: 2, leg(mars, "Water job", net: 600, days: 40),
                                                           then: .next(leg(ceres, "2 passengers", net: 400, days: 40), eligible: 2)))
        #expect(kept.headline == "Kept \(catalog.portName(vesta)): best over two flights")
        #expect(kept.rows.map(\.label) == ["Usual pick", "Runner-up"])
        #expect(kept.tradeoff == "vs runner-up: ±0 cr in total")
        // One flight on the kept side: no claim about two.
        let alone = brief(.kept, chosen: path(rank: 1, leg(vesta, "Water job", net: 600, days: 40), then: .lastFlight),
                          other: usual)
        #expect(alone.headline == "Kept the usual Water job to \(catalog.portName(vesta)): best of those compared")
        #expect(brief(.kept, chosen: usual, other: alone.chosen, route: .twoPort).headline
                == "Kept the usual Water job to \(catalog.portName(vesta)): best over two flights")
        // A chosen path that strands the line warns, whatever won.
        let stuck = brief(.changed(rank: 2), chosen: path(rank: 2, leg(mars, "Iron Ore job", net: 900, days: 40),
                                                         then: .stops("Cargo would remain aboard at the landing.")), other: usual)
        #expect(stuck.strands && stuck.tone == .warning)
        // Day gaps come from the totals' difference, not two roundings.
        let near = path(rank: 2, leg(mars, "Iron Ore job", net: 900, days: 40), then: .next(leg(ceres, "Machinery job", net: 300, days: 40), eligible: 1))
        #expect(brief(.changed(rank: 2), chosen: near, other: usual).tradeoff == "vs usual pick: +200 cr in total")
        // Two jobs of one good to one port.
        let twin = path(rank: 2, leg(vesta, "Water job", net: 900, days: 40), then: .lastFlight)
        #expect(brief(.changed(rank: 2), chosen: twin, other: usual).headline == "Chose another Water job to \(catalog.portName(vesta))")
        #expect(brief(.changed(rank: 2), chosen: twin, other: path(rank: 1, leg(vesta, "Water job", net: 960, days: 40), then: .lastFlight))
                .tradeoff == "vs usual pick: -60 cr in total · 1.5 cr less per day")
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
            "The next load is only an estimate. A paused order waits for you to resume. The captain checks the board at each stop before taking work.",
            "This pick is #2 in the usual ranking. Compared 4 distinct departures (the limit is 4).",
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

    private struct Desk: View {
        let brief: LookaheadBrief
        let narrow: Bool

        var body: some View {
            OrderColumns(narrow: narrow) {
                VStack(alignment: .leading, spacing: 13) {
                    InstrumentLabel("Standing orders", tone: PortPalette.keyLight)
                    Text(StandingLookaheadText.hint).orderHint()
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

    /// The display in the desk's columns at their largest and smallest
    /// sizes: every part named once, inside the window, and the fine print
    /// opening in place.
    @Test(arguments: [(CGSize(width: 1_075, height: 710), false), (CGSize(width: 600, height: 430), true)])
    func theDisplayFitsTheDesk(_ size: CGSize, _ narrow: Bool) throws {
        let (window, host) = window(Desk(brief: changed, narrow: narrow), size: size)
        defer { window.close() }
        typealias ID = StandingLookaheadPanel.ID
        let shown = [ID.panel, ID.verdict, ID.estimate, ID.tradeoff, ID.next, ID.compare, ID.chosen, ID.other, ID.details]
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
    }

    /// A fallback with nothing compared shows the reason alone, on one
    /// slim line: no estimate tag, no comparison, no possible next flight.
    @Test func aFallbackShowsOnlyItsReason() throws {
        let (window, host) = window(StandingLookaheadPanel(brief: brief(.fallback(.lastFlight), compared: 0), catalog: catalog)
                                        .frame(width: 420), size: CGSize(width: 460, height: 300))
        defer { window.close() }
        let ids = Set(elements(host).map(\.0))
        typealias ID = StandingLookaheadPanel.ID
        #expect(ids.isSuperset(of: [ID.panel, ID.verdict, ID.details]))
        #expect(ids.isDisjoint(with: [ID.estimate, ID.next, ID.compare, ID.tradeoff, ID.ending]))
        let panel = try #require(frames(host).first { $0.0 == ID.panel }?.1)
        #expect(panel.height < 60, "\(panel)")
        try press(ID.details, in: host)
        #expect(elements(host).contains { $0.0 == ID.notes })
    }
}

// MARK: - On the real Orders desk

private struct StillClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

/// The real Orders desk in a key window, read as an assistive client reads
/// it and driven with real clicks through the window's event path.
@MainActor
private struct LookaheadOrders {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(store: GameStore, size: CGSize) {
        let desk = OrderDesk(store: store, request: .desk, close: {})
            .frame(width: size.width, height: size.height)
            .gameDialogHost()
            .environment(\.colorScheme, .dark)
        host = NSHostingView(rootView: AnyView(desk))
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

    private func element(_ id: String) -> NSObject? {
        nodes().first { Self.read($0, "accessibilityIdentifier") as? String == id }
    }

    func frame(_ id: String) -> CGRect? {
        withAccessibility { element(id).flatMap { (Self.read($0, "accessibilityFrame") as? NSValue)?.rectValue } }
    }

    /// What an assistive client reads for the element and everything in it:
    /// static text speaks its value or title rather than a label.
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

    /// Every identified element's screen frame.
    func frames() -> [(String, CGRect)] {
        withAccessibility {
            nodes().compactMap { node in
                guard let id = Self.read(node, "accessibilityIdentifier") as? String,
                      let frame = (Self.read(node, "accessibilityFrame") as? NSValue)?.rectValue else { return nil }
                return (id, frame)
            }
        }
    }

    /// A real click in the middle of the element with this identifier.
    func click(_ id: String) throws {
        let frame = try #require(frame(id), "No \(id) in \(identifiers())")
        clickAt(window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY)))
    }

    func click(labelled text: String) throws {
        let frame = try #require(withAccessibility {
            nodes().first { Self.read($0, "accessibilityLabel") as? String == text }
                .flatMap { (Self.read($0, "accessibilityFrame") as? NSValue)?.rectValue }
        })
        clickAt(window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY)))
    }

    func clickAt(_ point: CGPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            window.sendEvent(event)
        }
        settle()
    }

    /// Presses an element as an assistive client does, wherever it is
    /// scrolled: the one-column desk keeps much of it below the window.
    func press(_ id: String) throws {
        let target = try #require(withAccessibility { element(id) }, "No \(id) in \(identifiers())")
        let action = NSSelectorFromString("accessibilityPerformPress")
        try #require(target.responds(to: action), "\(id) cannot be pressed")
        withAccessibility { _ = target.perform(action) }
        settle()
    }

    func openStanding() async throws {
        try click(labelled: "Standing")
        #expect(await wait { has("standing.start") }, "\(identifiers())")
        #expect(await wait { forecastShown }, "\(identifiers())")
    }

    var forecastShown: Bool {
        let ids = identifiers()
        return ids.contains("standing.bar.quote") || ids.contains("standing.bar.wait") || ids.contains("standing.bar.blocked")
    }
}

/// The switch and the display on the real Standing desk: a dockworker's
/// Pipit at Ceres on seed 17, 100 days in, where the engine's look ahead
/// moves the desk's own fresh open draft off its one-leg pick.
@MainActor @Suite(.serialized)
struct StandingLookaheadDeskTests {
    private func career() throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 17
        let store = GameStore(scenario: scenario, repository: nil, clock: StillClock(),
                              gameSecondsPerRealSecond: 1, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .dockworker
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        let port = try #require(store.state.player.currentStation), ship = try #require(store.state.player.activeShip)
        for (good, quantity) in (store.state.player.boardedShip?.cargo ?? [:]).sorted(by: { $0.key.rawValue < $1.key.rawValue })
        where quantity > 0 {
            try #require(store.send(.sell(commodity: good, quantity: quantity, station: port, ship: ship)).wasAccepted)
        }
        try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(100))).wasAccepted)
        return store
    }

    /// The desk's own opening draft, as it will price it.
    private func draft(_ store: GameStore, weighs: Bool) throws -> StandingOrders {
        var terms = StandingDraftOrigin.opening(store.state, catalog: store.catalog,
                                                port: try #require(store.state.player.currentStation)).terms
        terms.weighsNextLeg = weighs
        return terms
    }

    /// Off in a fresh draft and listed with the options; on, it reprices
    /// the first flight to the engine's weighed choice, shows why in a
    /// compact display in place of the open-routing line, names itself by
    /// the start key, and approves exactly one flight with those terms.
    @Test func theSwitchRepricesAndApprovesOneWeighedFlight() async throws {
        let store = try career()
        let plain = try draft(store, weighs: false), weighed = try draft(store, weighs: true)
        let expected = try store.transferPlanner.standingPreview(weighed, from: store.state, catalog: store.catalog)
        let brief = try #require(LookaheadBrief(expected, line: weighed, catalog: store.catalog))
        guard case .changed = brief.decision else {
            Issue.record("Seed 17 day 100 should move the fresh draft: \(brief.decision)")
            return
        }
        let desk = LookaheadOrders(store: store, size: CGSize(width: 1_075, height: 710))
        defer { desk.close() }
        try await desk.openStanding()
        typealias ID = StandingLookaheadPanel.ID
        #expect(desk.has(ID.toggle) && desk.has(ID.toggle + ".note"), "\(desk.identifiers())")
        #expect(desk.label(ID.toggle + ".note")?.contains(StandingLookaheadText.hint) == true)
        #expect(!desk.has(ID.panel) && !desk.has("standing.authorizes"), "Off in a fresh draft")
        #expect(await desk.wait { desk.has("standing.bar.quote") })
        let usual = try store.transferPlanner.standingPreview(plain, from: store.state, catalog: store.catalog)
        let before = try #require(desk.label("standing.bar.quote"))
        #expect(before.contains(store.catalog.portName(usual.first.leg.destination)), "\(before)")

        // Pressed as an assistive client does: in testing, a click at the
        // row's centre landed between the label and the rocker.
        try desk.press(ID.toggle)
        #expect(store.state.orders.active == nil && store.state.activeJourney == nil, "Switching books nothing")
        #expect(await desk.wait { desk.has(ID.panel) && desk.has("standing.bar.quote") }, "\(desk.identifiers())")
        #expect(desk.label("standing.authorizes")?.contains(StandingLookaheadText.label) == true)
        let chosen = try #require(brief.chosen)
        let after = try #require(desk.label("standing.bar.quote"))
        #expect(after.contains(store.catalog.portName(chosen.first.port)), "\(after)")
        #expect(desk.label(ID.verdict)?.hasPrefix("Look ahead: " + brief.headline) == true, "\(desk.label(ID.verdict) ?? "")")
        for id in [ID.estimate, ID.tradeoff, ID.next, ID.compare, ID.chosen, ID.other, ID.details] {
            #expect(desk.identifiers().filter { $0 == id }.count == 1, "\(id) in \(desk.identifiers())")
        }
        #expect(!desk.has("standing.after.open"), "The open-routing line would say no later flight is forecast")
        // Inside the window's width, and compact.
        let content = desk.window.convertToScreen(desk.host.convert(desk.host.bounds, to: nil))
        for (id, frame) in desk.frames() where id.hasPrefix("standing.lookahead") {
            #expect(frame.width > 0 && frame.minX >= content.minX - 1 && frame.maxX <= content.maxX + 1, "\(id) at \(frame)")
        }
        let panel = try #require(desk.frame(ID.panel))
        #expect(panel.height < 240, "\(panel)")
        // Below the right column's fold: pressed as an assistive client would.
        try desk.press(ID.details)
        #expect(desk.has(ID.notes))
        try desk.press(ID.details)
        #expect(!desk.has(ID.notes))

        // Exactly these terms, one departure, nothing after it booked.
        #expect(desk.enabled("standing.start") == true)
        let credits = store.state.player.credits
        try desk.click("standing.start")
        #expect(await desk.wait { store.state.activeJourney != nil }, "\(String(describing: store.lastResult))")
        #expect(store.state.orders.active?.standing == weighed)
        let journey = try #require(store.state.activeJourney)
        #expect(journey.destination == chosen.first.port && journey.manifest == expected.first.plan.forecast.manifest)
        #expect(credits - store.state.player.credits == expected.first.spent)
        #expect(store.state.voyagePlans.isEmpty)
        // The running line names the approved choice among its limits.
        #expect(await desk.wait { desk.has("standing.status.terms.lookahead") }, "\(desk.identifiers())")
        #expect(desk.label("standing.status.terms.lookahead")?.contains("not booked ahead") == true)
    }

    /// The one-column desk: the switch and the whole display are named
    /// once and fit the window's width; switching off removes the display
    /// and the authorization line again.
    @Test func theOneColumnDeskFitsAndSwitchesBackOff() async throws {
        let store = try career()
        let desk = LookaheadOrders(store: store, size: CGSize(width: 600, height: 430))
        defer { desk.close() }
        try await desk.openStanding()
        typealias ID = StandingLookaheadPanel.ID
        try desk.press(ID.toggle)
        #expect(await desk.wait { desk.has(ID.panel) && desk.has("standing.bar.quote") }, "\(desk.identifiers())")
        let content = desk.window.convertToScreen(desk.host.convert(desk.host.bounds, to: nil))
        let ids = desk.identifiers()
        for id in [ID.toggle, ID.toggle + ".note", ID.panel, ID.verdict, ID.estimate, ID.compare, ID.chosen, ID.other, ID.details] {
            #expect(ids.filter { $0 == id }.count == 1, "\(id) in \(ids)")
        }
        for (id, frame) in desk.frames() where id.hasPrefix("standing.lookahead") || id == "standing.start" {
            #expect(frame.width > 0 && frame.minX >= content.minX - 1 && frame.maxX <= content.maxX + 1, "\(id) at \(frame)")
        }
        let start = try #require(desk.frame("standing.start"))
        #expect(content.insetBy(dx: -1, dy: -1).contains(start), "The start key stays in view: \(start)")
        try desk.press(ID.toggle)
        #expect(await desk.wait { !desk.has(ID.panel) && desk.has("standing.bar.quote") }, "\(desk.identifiers())")
        #expect(!desk.has("standing.authorizes") && store.state.orders.active == nil)
    }
}
