import OrbitalMechanics

/// Conditional comparisons for an author. Rehearse one winning bid at a
/// time. The only assumption is that the import hurdle has already cleared.
/// Buy, carry and install the bearings before measuring a day of production.
public struct CharterTrial: Encodable, Sendable {
    public struct Bid: Encodable, Sendable {
        public let station, name, installationLane, supplyLane, exportLane: String
        public let annualUnits, residents: Int
        public let delivery, feed, export: ScenarioReport.Run?
        public let openingDay, baselineSeats, operatingSeats: Int?
        public let economy: EconomyComparison?
    }

    public let commodity, input, buyer, supplier: String
    public let conditionalOnFunding: Bool
    public let bids: [Bid]
}

extension GameCatalog {
    /// At first registration verify reach independently of the captain’s
    /// current prices, ship and orders. A subsequent market swing cannot
    /// invalidate an established industry or strand a save on load.
    func certifyCharter(_ charter: IndustrialCharter) throws {
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        let hulls = hullsByPrice.filter { $0.tier == .starter }
        func connected(_ lane: FreightLane) -> Bool {
            for hull in hulls {
                var ship = hull.stockShip(id: .init(rawValue: "charter.survey"), serial: 1)
                guard canHaul(lane, on: ship) else { continue }
                let captain = PlayerState(credits: 0, ownedShips: [ship.id: ship], activeShip: ship.id, currentStation: lane.destination)
                let empty = GameState(currentTime: .zero, player: captain, markets: [:], activeJourney: nil)
                ship.lots = [.init(commodity: lane.commodity, quantity: lane.quantity, unitCost: 1)]
                var loaded = empty
                loaded.player.currentStation = lane.origin
                loaded.player.ownedShips[ship.id] = ship
                for day in stride(from: 0, through: 3_650, by: 17) {
                    let start = GameTime.zero.addingDays(day)
                    for profile in hull.burns {
                        guard let flight = try? planner.quote(destination: lane.destination, burnProfile: profile,
                                                              ship: ship.id, state: loaded, catalog: self, departure: start,
                                                              searchForWindow: false), flight.withinTank,
                              flight.arrivalElapsedSeconds <= start.addingDays(lane.days).elapsedSeconds else { continue }
                        let back = GameTime(elapsedSeconds: flight.arrivalElapsedSeconds)
                        if hull.burns.contains(where: { burn in
                            (try? planner.quote(destination: lane.origin, burnProfile: burn, ship: ship.id,
                                                state: empty, catalog: self, departure: back, searchForWindow: false))?.withinTank == true
                        }) { return true }
                    }
                }
            }
            return false
        }
        for (index, bid) in charter.bids.enumerated() {
            guard let plan = settlements[bid.port] else { throw CommandRejection.arithmetic }
            for lane in plan.lanes {
                try Task.checkCancellation()
                guard connected(lane) else {
                    throw ContentError("industryCharter.bids[\(index)]", "\(lane.name) needs a loaded starter flight and a return window. Change the route or shipment size.")
                }
            }
        }
    }
}

extension GameState {
    func rehearseCharter(_ charter: IndustrialCharter, product: CommodityID, title: String,
                         catalog: GameCatalog, days: Int) throws -> ScenarioReport {
        let budget = 1_600
        var warnings: [String] = []
        var bids: [CharterTrial.Bid] = []
        var viable = true
        let hulls = catalog.hullsByPrice.filter { $0.tier == .starter }
        func seats(_ state: Self, into port: StationID) -> Int {
            state.publicPassengerDemand(catalog: catalog).filter { $0.route.destination == port }
                .reduce(0) { sum, gate in sum + gate.parties.reduce(0) { $0 + $1.seats } }
        }
        func dispatch(_ lane: FreightLane, from state: Self) throws -> (ScenarioReport.Run, Self)? {
            var sample = state
            for delay in [0, 17, 42, 68, 100, 148, 210, 265, 365] {
                try Task.checkCancellation()
                if delay > 0 { _ = try sample.advanceTravel(to: state.currentTime.addingDays(delay), catalog: catalog) }
                for hull in hulls {
                    let example = sample.trial(hull, budget: budget, lane: lane, catalog: catalog)
                    if let run = example, run.0.net > 0, run.0.canReturn { return run }
                }
            }
            return nil
        }
        for bid in charter.bids {
            try Task.checkCancellation()
            guard let site = catalog.settlements[bid.port] else { throw CommandRejection.arithmetic }
            var funded = self
            var award = SettlementProgress(id: site.id)
            award.enter(.funded, at: currentTime, cause: .imports)
            funded.markets[site.station]?.settlement = award
            let shipment = try dispatch(site.construction, from: funded)
            var feed, export: ScenarioReport.Run?
            var openingDay, before, after: Int?
            var economy: EconomyComparison?
            if let shipment, let opening = shipment.1.markets[bid.port]?.settlement?.nextReview {
                var commissioned = shipment.1, control = self
                _ = try commissioned.advanceTravel(to: opening, catalog: catalog)
                _ = try control.advanceTravel(to: opening, catalog: catalog)
                openingDay = Int((opening.elapsedSeconds - currentTime.elapsedSeconds) / CoreLoopCommandHandler.gameDaySeconds)
                before = seats(control, into: bid.port)
                after = seats(commissioned, into: bid.port)
                let observations = [site.recipe.input, product, site.provisions, site.construction.commodity].map {
                    TestMarket(port: bid.port, item: $0)
                } + [
                    .init(port: site.construction.origin, item: site.construction.commodity),
                    .init(port: charter.source, item: site.recipe.input), .init(port: charter.customer, item: product)
                ]
                let comparison = try commissioned.measure(against: control, affected: observations, days: days, catalog: catalog)
                economy = comparison
                warnings.append(contentsOf: comparison.warnings.map { "\(site.name) · " + $0 })
                if !comparison.portsWithoutRescue.isEmpty { viable = false }
                feed = try dispatch(site.feed, from: commissioned)?.0
                export = try dispatch(site.export, from: commissioned)?.0
            }
            let tested = openingDay == nil ? [("installation", shipment?.0)] : [("supplier", feed), ("export", export)]
            for (label, run) in tested where run == nil {
                viable = false
                warnings.append("\(site.name) · No profitable starter \(label) with return fuel in the sampled year.")
            }
            bids.append(.init(station: bid.station, name: site.name, installationLane: site.construction.id.rawValue,
                              supplyLane: site.feed.id.rawValue, exportLane: site.export.id.rawValue,
                              annualUnits: site.annualUnits, residents: site.residents, delivery: shipment?.0,
                              feed: feed, export: export, openingDay: openingDay, baselineSeats: before,
                              operatingSeats: after, economy: economy))
        }
        let trial = CharterTrial(commodity: product.rawValue, input: charter.input, buyer: charter.buyer,
                                 supplier: charter.supplier, conditionalOnFunding: true, bids: bids)
        return ScenarioReport(headline: title, markets: [], responseBudget: budget, responses: bids.compactMap(\.delivery),
                              qualifiedRoute: nil, alternateRoute: nil, standingBudget: budget,
                              qualifiedExample: nil, alternateExample: nil, viable: viable,
                              warnings: warnings, industryCharter: trial)
    }
}
