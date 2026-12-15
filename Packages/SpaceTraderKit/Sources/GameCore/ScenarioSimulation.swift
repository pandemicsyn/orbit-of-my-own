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
    public let viable: Bool
}

public extension GameState {
    /// Issue each proposed story independently against today's books. Include
    /// live shortages and signed freight but no future news or purchases.
    func simulateContent(_ data: Data, catalog: GameCatalog) throws -> [ScenarioReport] {
        let candidate = try catalog.installingContent(data)
        guard let pack = candidate.currentPacks.first(where: { !catalog.currentPacks.contains($0) }) else {
            throw ContentError("Pack", "No new revision to simulate.")
        }
        var known = candidate
        known.stories = []
        var base = self
        base.orders = CaptainOrders()
        if let arrival = bookedArrival { _ = try base.advanceTravel(to: arrival, catalog: known) }
        base.commissions = nil
        return try candidate.stories.filter { $0.source?.namespace == pack.id }.map { story in
            try Task.checkCancellation()
            var copy = base
            var calendar = copy.world ?? WorldCalendar(epoch: copy.currentTime, seed: 0)
            calendar.issue(in: copy, catalog: known, reserved: story)
            guard let event = calendar.history.first, event.source == story.source else {
                throw ContentError("Pack", "Insufficient calendar space for a dry run.")
            }
            copy.world = calendar
            copy.registerSupplierCall(event, catalog: known)
            return try copy.report(on: event, baseline: base, catalog: known)
        }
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
    private func trial(_ model: ShipHullDefinition, budget: Int, lane: FreightLane,
                       catalog: GameCatalog) -> (ScenarioReport.Run, GameState)? {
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
              let landed = trip.arrival.player.boardedShip else { return nil }
        let canReturn = model.burns.contains { burn in
            guard let flight = try? planner.quote(destination: offer.origin, burnProfile: burn, ship: id,
                                                  state: trip.arrival, catalog: catalog, searchForWindow: false),
                  flight.withinTank else { return false }
            var berth = trip.arrival
            let missing = flight.fuelRequired - landed.fuel
            return missing <= 0 || (try? berth.refuel(missing, at: offer.destination, ship: id, catalog: catalog)) != nil
        }
        return (.init(hull: model.id.rawValue, role: model.role, net: trip.net, outlay: trip.spend,
                      perFlightDay: trip.ratePerDay, canReturn: canReturn), trip.arrival)
    }
}
