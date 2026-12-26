import Foundation
import OrbitalMechanics

/// Public dry runs only contain observations about the submitted pack.
/// They never run ahead through unpublished editions of the live calendar.
public struct ScenarioReport: Encodable, Sendable {
    public struct Reading: Encodable, Sendable {
        public let stock: Int
        public let bid: Int?
    }

    public struct Change: Encodable, Sendable {
        public let station, commodity: String
        public let baseline, beforeRecovery, closing, baselineClosing: Reading
    }

    public struct Run: Encodable, Sendable {
        public let hull, role: String
        public let net, outlay: Int
        public let perFlightDay: Double
        public let canReturn: Bool
    }

    public let headline: String
    public let markets: [Change]
    public let responseBudget: Int
    public let responses: [Run]
    public let qualifiedRoute, alternateRoute: String?
    public let standingBudget: Int
    public let qualifiedExample, alternateExample: Run?
    public internal(set) var viable: Bool
    public var economy: EconomyComparison?
    public var orders: OrderImpact?
    public var branches: [CampaignTrial]?
    public var warnings: [String]?
    public var shipLaunch: ShipLaunchTrial?
    public var shipDesign: ShipDesignTrial?
    public var builderChange: BuilderTrial?
    public var industryCharter: CharterTrial?
}

public extension GameState {
    /// Rehearse a draft on copies. The same inputs and starting snapshot
    /// yield the same observations. No unpublished edition is consulted.
    func simulateContent(_ data: Data, catalog: GameCatalog, startInDays: Int = 0,
                         observeDays: Int = 365) throws -> [ScenarioReport] {
        guard (0...3_650).contains(startInDays), (30...730).contains(observeDays) else {
            throw ContentError("Simulation", "Start within 3650 days and sample 30–730 days.")
        }
        let announcement = (bookedArrival ?? currentTime).addingDays(startInDays)
        let candidate = try catalog.installingContent(data, at: announcement)
        guard let pack = candidate.currentPacks.first(where: { !catalog.currentPacks.contains($0) }) else {
            throw ContentError("Pack", "No new revision to simulate.")
        }
        var known = candidate
        known.stories = []
        var base = self
        base.commissions = nil
        base.master = nil
        base.orders = CaptainOrders()
        // Price a proposed product from its stated launch day. Before then
        // use the existing public market, including any signed delivery.
        var prior = pack.industryCharter == nil ? known : catalog
        prior.stories = []
        if let arrival = bookedArrival { _ = try base.advanceTravel(to: arrival, catalog: prior) }
        let start = base.currentTime.addingDays(startInDays)
        if start > base.currentTime { _ = try base.advanceTravel(to: start, catalog: prior) }
        try base.openCharters(from: catalog, in: candidate)
        var results = [ScenarioReport]()
        for story in candidate.stories where story.source?.namespace == pack.id {
            try Task.checkCancellation()
            var copy = base
            let event = try copy.issueTrial(story, catalog: known)
            var result = try copy.report(on: event, baseline: base, catalog: known)
            let affected = event.impacts.map { TestMarket(port: $0.station, item: $0.commodity) }
            let days = Int((event.endsAt.elapsedSeconds - start.elapsedSeconds) / CoreLoopCommandHandler.gameDaySeconds)
            result.economy = try copy.measure(against: base, affected: affected, days: days + observeDays,
                                              recovery: days, catalog: known)
            result.orders = try replayOrders(startInDays: startInDays, catalog: known) {
                _ = try $0.issueTrial(story, catalog: known)
            }
            result.warnings = result.economy?.warnings ?? []
            if result.economy?.portsWithoutRescue.isEmpty == false { result.viable = false }
            if result.orders?.interrupted == true { result.warnings?.append("An approved route stops in this scenario.") }
            results.append(result)
        }
        for arc in pack.campaigns {
            try Task.checkCancellation()
            let source = pack.reference(for: arc)
            known.rehearsingCampaign = source
            var result = try base.testCampaign(arc, source: source, days: observeDays, catalog: known)
            // A privately gated campaign has no industrial effect, so it can
            // only touch a route if the captain takes its work. Replaying the
            // live route could expose a signed job or posting it left behind.
            if known.campaignIsPersonal(source) {
                result.warnings?.append("Approved routes are not replayed for a privately gated campaign. It changes no industry, so a route only changes if the captain takes its work.")
            } else {
                result.orders = try replayOrders(startInDays: startInDays, catalog: known) { state in
                    if !state.campaigns.contains(where: { $0.id == source.campaignKey }) {
                        try state.introduceCampaign(source, catalog: known)
                    }
                }
            }
            if result.orders?.interrupted == true { result.warnings?.append("An approved route stops if the captain ignores this story.") }
            results.append(result)
        }
        if pack.shipLaunch != nil, let line = candidate.shipProductions.first(where: { $0.id == pack.id }) {
            known.rehearsingCampaign = nil
            results.append(try base.rehearseLaunch(line, headline: pack.title, catalog: known, observeDays: observeDays))
        }
        if pack.shipDesign != nil, let model = candidate.shipIntroductions.first(where: { $0.id == pack.id }) {
            known.rehearsingCampaign = nil
            results.append(try base.rehearseDesign(model, headline: pack.title, catalog: known, observeDays: observeDays))
        }
        if pack.builderChange != nil, let change = candidate.builderTransitions.first(where: { $0.id == pack.id }) {
            known.rehearsingCampaign = nil
            results.append(try rehearseChange(change, headline: pack.title, catalog: known, control: catalog,
                                              startInDays: startInDays))
        }
        if let charter = pack.industryCharter, let product = pack.newProduct {
            results.append(try base.rehearseCharter(charter, product: product, title: pack.title,
                                                    catalog: known, days: observeDays))
        }
        return results
    }
}

extension GameState {
    private mutating func issueTrial(_ story: WorldStory, catalog: GameCatalog) throws -> WorldEvent {
        var calendar = world ?? WorldCalendar(epoch: currentTime, seed: 0)
        calendar.issue(in: self, catalog: catalog, reserved: story)
        guard let event = calendar.history.first, event.source == story.source else {
            throw ContentError("Pack", "Insufficient calendar space for a dry run.")
        }
        world = calendar
        registerSupplierCall(event, catalog: catalog)
        return event
    }
}

extension GameState {
    /// Run the shared prefix just once. Fork a second before the protected
    /// edition so the control still receives the ordinary commercial story.
    func canFulfill(_ item: WireCommission, catalog: GameCatalog) throws -> Bool {
        var baseline = self
        baseline.orders.paused = false
        let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
        let fork = GameTime(elapsedSeconds: item.date.elapsedSeconds - 1)
        _ = try engine.advanceSimulation(to: fork, in: &baseline, catalog: catalog)
        if baseline.currentTime < fork { _ = try baseline.advanceTravel(to: fork, catalog: catalog) }
        guard !baseline.isTravelling, !baseline.liveEvents.contains(where: { $0.scope == .system }) else { return false }
        baseline.orders = CaptainOrders()
        var test = baseline
        test.commissions = (commissions ?? []) + [item]
        _ = try baseline.advanceTravel(to: item.date, catalog: catalog)
        _ = try test.advanceTravel(to: item.date, catalog: catalog)
        guard let event = test.world?.history.first, event.source == item.source else { return false }
        return try test.report(on: event, baseline: baseline, catalog: catalog).viable
    }

    private func report(on event: WorldEvent, baseline: GameState, catalog: GameCatalog) throws -> ScenarioReport {
        func readings(_ state: Self) throws -> [ScenarioReport.Reading] {
            try event.impacts.map { impact in
                let book = try state.pricing(at: impact.station, for: impact.commodity, catalog: catalog)
                return .init(stock: book.listing.stock, bid: book.bid)
            }
        }
        func sample(_ state: inout Self) throws -> ([ScenarioReport.Reading], [ScenarioReport.Reading]) {
            _ = try state.advanceTravel(to: event.recoversAt, catalog: catalog)
            let active = try readings(state)
            _ = try state.advanceTravel(to: event.endsAt, catalog: catalog)
            try state.checkWarehouses(catalog: catalog)
            return (active, try readings(state))
        }
        var control = baseline, changed = self
        let (normal, end) = try sample(&control)
        let (active, close) = try sample(&changed)
        let changes = event.impacts.enumerated().map { i, impact in
            ScenarioReport.Change(station: impact.station.rawValue, commodity: impact.commodity.rawValue,
                                  baseline: normal[i], beforeRecovery: active[i], closing: close[i], baselineClosing: end[i])
        }
        let budget = 1_600, workingCapital = 10_000
        var trials: [ScenarioReport.Run] = []
        var winner: FreightLane?, fallback: FreightLane?
        var qualifiedExample: ScenarioReport.Run?, alternateExample: ScenarioReport.Run?
        if let id = event.supplyProgram, supplyDecisions.contains(where: { $0.announcement == event.id && $0.source == event.source }) {
            var attended = self
            try attended.reviewSupply(catalog: catalog)
            if let offer = attended.supplyDecisions.first(where: { $0.id == id })?.offer {
                var declined = attended
                try declined.declineSupply(id)
                fallback = declined.supplyDecisions.first { $0.id == id }?.route
                if let fallback {
                    alternateExample = try declined.standingTrial(fallback, from: event.endsAt,
                                                                  budget: workingCapital, catalog: catalog)
                }
                for model in catalog.hullsByPrice {
                    try Task.checkCancellation()
                    if let (run, arrival) = attended.trial(model, budget: budget, lane: offer.lane, catalog: catalog) {
                        trials.append(run)
                        if run.net > 0, run.canReturn, qualifiedExample == nil,
                           let route = arrival.supplyDecisions.first(where: { $0.id == id })?.route {
                            winner = route
                            qualifiedExample = try arrival.standingTrial(route, from: event.endsAt,
                                                                        budget: workingCapital, catalog: catalog)
                        }
                    }
                }
            }
        }
        let moved = changes.contains { $0.baseline.bid != $0.beforeRecovery.bid || $0.baseline.stock != $0.beforeRecovery.stock }
        let twoRoutes = qualifiedExample != nil && alternateExample != nil && winner?.id != fallback?.id
        return ScenarioReport(headline: event.headline, markets: changes, responseBudget: budget, responses: trials,
                              qualifiedRoute: winner?.name, alternateRoute: fallback?.name,
                              standingBudget: workingCapital, qualifiedExample: qualifiedExample, alternateExample: alternateExample,
                              viable: moved && (event.supplyProgram == nil || twoRoutes))
    }

    /// Check that the permanent license actually produces profitable work
    /// after the increased demand subsides. Sample different orbital windows
    /// on the real board, with no additional news to prop up either route.
    private func standingTrial(_ lane: FreightLane, from date: GameTime, budget: Int,
                               catalog: GameCatalog) throws -> ScenarioReport.Run? {
        var known = catalog, sample = self
        known.stories = []
        for index in 0..<12 {
            try Task.checkCancellation()
            _ = try sample.advanceTravel(to: max(date, currentTime).addingDays(index * 120), catalog: known)
            for model in catalog.hullsByPrice {
                if let (run, _) = sample.trial(model, budget: budget, lane: lane, catalog: known),
                   run.net > 0, run.canReturn { return run }
            }
        }
        return nil
    }

    /// Use a standard working balance and a stock example of every hull at
    /// the loading port. All cargo, fuel, payouts and dates come from the same
    /// planner used by a captain. The real player may be elsewhere or broke.
    func trial(_ model: ShipHullDefinition, budget: Int, lane: FreightLane,
                       catalog: GameCatalog) -> (ScenarioReport.Run, GameState)? {
        guard model.availability(at: currentTime) != .announced else { return nil }
        let id = ShipID(rawValue: "wire.trial")
        let ship = model.stockShip(id: id, serial: 1)
        guard catalog.canHaul(lane, on: ship) else { return nil }
        var state = self
        state.player = PlayerState(credits: budget, ownedShips: [id: ship], activeShip: id, currentStation: lane.origin)
        state.captain = nil
        state.ledger = VoyageLedger()
        state.board = .posted(for: state, catalog: catalog)
        state.board.offers.removeAll { $0.lane.id != lane.id }
        guard let offer = state.board.offers.first else { return nil }
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        let desk = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false,
                               profiles: model.burns, destinations: [offer.destination])
        guard let plan = desk.jobs.first?.best, plan.affordable,
              let trip = try? planner.project(ScheduledLeg(plan: plan), from: state, catalog: catalog),
              let sample = trip.benchmark(model, planner: planner, catalog: catalog) else { return nil }
        return (sample, trip.arrival)
    }
}

extension LegProjection {
    func benchmark(_ model: ShipHullDefinition, planner: GameTransferPlanner, catalog: GameCatalog) -> ScenarioReport.Run? {
        guard let ship = arrival.player.boardedShip else { return nil }
        let canReturn = model.burns.contains { burn in
            guard let back = try? planner.quote(destination: flight.origin, burnProfile: burn, ship: ship.id,
                                                state: arrival, catalog: catalog, searchForWindow: false),
                  back.withinTank else { return false }
            var berth = arrival
            let missing = back.fuelRequired - ship.fuel
            return missing <= 0 || (try? berth.refuel(missing, at: flight.destination, ship: ship.id, catalog: catalog)) != nil
        }
        return .init(hull: model.id.rawValue, role: model.role, net: net, outlay: spend,
                     perFlightDay: ratePerDay, canReturn: canReturn)
    }
}

extension GameState {
    /// Rehearse against the same commercial slot with and without a
    /// contributed story. Neither branch commissions further issues.
    func canPublishEpisode(_ issue: WireEpisode, on date: GameTime, catalog: GameCatalog) throws -> Bool {
        var control = self
        control.master = nil
        control.orders.paused = false
        let engine = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
        let before = GameTime(elapsedSeconds: date.elapsedSeconds - 1)
        _ = try engine.advanceSimulation(to: before, in: &control, catalog: catalog)
        if control.currentTime < before { _ = try control.advanceTravel(to: before, catalog: catalog) }
        guard !control.isTravelling, !control.liveEvents.contains(where: { $0.scope == .system }) else { return false }
        control.orders = CaptainOrders()
        var test = control
        test.master = master
        test.master?.reserve(issue)
        _ = try control.advanceTravel(to: date, catalog: catalog)
        _ = try test.advanceTravel(to: date, catalog: catalog)
        guard let event = test.world?.history.first, event.source == issue.source else { return false }
        test.master = nil
        return try test.report(on: event, baseline: control, catalog: catalog).viable
    }
}
