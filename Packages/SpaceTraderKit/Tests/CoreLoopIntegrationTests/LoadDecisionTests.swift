import Foundation
import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")

/// A signed captain at Ceres with the opening cargo sold, so a standing
/// line may start. `worn` leaves the hull below the service threshold.
private func cleared(_ origin: CaptainOrigin, seed: UInt64, worn: Bool = false) throws -> OrderTestRun {
    var game = try OrderTestRun(origin: origin, seed: seed)
    let port = try #require(game.state.player.currentStation)
    for (item, quantity) in game.state.player.boardedShip?.cargo.sorted(by: { $0.key.rawValue < $1.key.rawValue }) ?? [] {
        try game.send(.sell(commodity: item, quantity: quantity, station: port, ship: game.ship))
    }
    if worn { game.state.player.ownedShips[game.ship]?.condition = ShipWear.reserve - 20 }
    return game
}

/// A stock `hull` docked at `port` with a freshly posted board.
private func docked(_ hull: String, at port: StationID, seed: UInt64 = 1) throws -> OrderTestRun {
    var run = try OrderTestRun(origin: .dockworker, seed: seed)
    let model = try #require(run.catalog.hulls[ShipHullID(rawValue: hull)])
    run.state.player.currentStation = port
    run.state.player.ownedShips[run.ship] = model.stockShip(id: run.ship, serial: 1)
    run.state.board = .posted(for: run.state, catalog: run.catalog)
    return run
}

/// Beta 23's job filter for standing lines, verbatim.
private func beta23Ordinary(_ job: JobPreview, _ catalog: GameCatalog) -> Bool {
    job.offer.eventID == nil && job.offer.commission == nil && job.offer.lane.passenger == nil &&
        catalog.construction(for: job.offer.lane) == nil
}

/// Beta 23's `nextStandingLoad` selection, verbatim from 9fc3595, as the
/// reference the shared decision must reproduce. Returns the plan, its
/// spend and service, or the rejection it threw.
private func beta23Standing(_ line: StandingOrders, from state: GameState,
                            catalog: GameCatalog) -> Result<(plan: LoadPlan, spent: Int, service: Int), CommandRejection> {
    do {
        try line.validate(in: catalog)
        guard let ship = state.player.boardedShip, let port = state.player.currentStation,
              !state.isTravelling, let station = catalog.stations[port] else {
            throw CommandRejection(.wrongStation, "Dock and board a ship to start a line.")
        }
        guard ship.lots.isEmpty else {
            throw CommandRejection(.cargoFull, "Clear your hold first. Existing cargo is never sold automatically.")
        }
        guard line.otherPort == nil || port == line.home || port == line.otherPort else {
            throw CommandRejection(.wrongStation, "Start at one of the two approved ports.")
        }
        guard line.fuelReserve < ship.fuelCapacity else {
            throw CommandRejection(.insufficientFuel, "Reduce the arrival reserve to leave room for a burn.")
        }
        if line.work == .passengers, (catalog.hulls[ship.hull]?.passengerSeats ?? 0) == 0 {
            throw CommandRejection(.incompatibleHull, "Choose a ship with a passenger berth.")
        }
        var sample = state
        sample.orders = CaptainOrders()
        var service = 0
        if line.service, ship.condition < ShipWear.reserve {
            let repair = try sample.serviceQuote(for: ship.id, catalog: catalog)
            _ = try sample.service(repair, catalog: catalog)
            service = repair.cost
        }
        guard service <= line.maximumSpend, sample.player.credits >= line.cashReserve else {
            throw CommandRejection(.insufficientCredits, "Service would exceed the cap or use protected cash.")
        }
        let budget = min(line.maximumSpend - service, sample.player.credits - line.cashReserve)
        sample.player.credits = budget
        let freight = line.work == .freight || line.work == .mixed
        let spot = line.work == .market || line.work == .mixed
        let cabins = line.work == .passengers || line.work == .mixed
        let desk = FreightDesk(state: sample, catalog: catalog, planner: planner, windows: false,
                               destinations: line.destinations(from: port))
        let jobs = freight ? desk.jobs.filter { beta23Ordinary($0, catalog) } : []
        let loads = desk.singleLoads(using: jobs, spot: spot, cabins: cabins, includeSingleSeat: true, reserve: line.fuelReserve)
        func cost(_ plan: LoadPlan) -> Int? {
            let required = plan.forecast.quote.fuelRequired
            guard required <= ship.fuelCapacity - line.fuelReserve else { return nil }
            let units = max(0, required + line.fuelReserve - ship.fuel)
            let price = Int128(plan.cost) + Int128(units) * Int128(station.services.propellantUnitPrice)
            return price <= Int128(budget) ? Int(price) : nil
        }
        let funded = loads.filter { plan in
            plan.affordable && plan.waitSeconds == 0 && plan.forecast.unsold == 0 &&
                line.work.accepts(plan.forecast.manifest) && cost(plan) != nil
        }
        let eligible = funded.filter { Int128($0.forecast.net) >= Int128(line.minimumNet) + Int128(service) }
        let advice = TradeAdvice(eligible, ledger: state.ledger)
        guard let winner = advice.ranked(line.priority, immediate: true).first, let spend = cost(winner) else {
            if let best = funded.map(\.forecast.net).max() {
                throw CommandRejection(.staleQuote, "Best net \(best - service) cr, below your \(line.minimumNet) cr floor.")
            }
            let scope = line.destinations(from: port)?.first.flatMap { catalog.stations[$0]?.displayName }
            throw CommandRejection(.offerUnavailable, "No eligible load\(scope.map { " to " + $0 } ?? "") with \(budget) cr available and \(line.fuelReserve) fuel in reserve.")
        }
        return .success((winner, spend + service, service))
    } catch let issue as CommandRejection {
        return .failure(issue)
    } catch {
        return .failure(.arithmetic)
    }
}

/// The same departure with a different purchase list and cash figure, so
/// two plans tie on every quoted figure but the outlay.
private func variant(_ plan: LoadPlan, purchases: [OrderQuote]? = nil, cash: Int? = nil) -> LoadPlan {
    LoadPlan(purchases: purchases ?? plan.purchases, forecast: plan.forecast, affordable: plan.affordable,
             spareCargo: plan.spareCargo, cashAfterPurchases: cash ?? plan.cashAfterPurchases)
}

/// The Ledger, the flight planner and standing orders find, check and rank
/// departures through one GameCore path. Each consumer states its own
/// permissions and limits; beta 23's choices are reproduced exactly.
struct LoadDecisionTests {
    @Test func everyConsumerScopeGeneratesBeta23sCandidates() throws {
        let docks = [try OrderTestRun(origin: .ownName, seed: 31), try cleared(.dockworker, seed: 17),
                     try docked("hull.manta", at: vesta), try docked("hull.pipit", at: mars, seed: 104)]
        for game in docks {
            let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
            let jobs = desk.jobs
            // The dock's desk: recommendations, suggestions and backups.
            #expect(desk.loads(.desk, using: jobs) == desk.singleLoads(using: jobs))
            #expect(desk.singleLoads() == desk.singleLoads(using: jobs))
            #expect(desk.advice(using: jobs).candidates == desk.singleLoads(using: jobs).filter(\.affordable))
            // Next loads in the Ledger, with and without mixed pairings.
            let reviewed = desk.singleLoads(using: jobs, includeSingleSeat: true)
            #expect(desk.loads(.review(mixed: false), using: jobs) == reviewed)
            #expect(desk.loads(.review(mixed: true), using: jobs) == reviewed + desk.mixedLoads(using: jobs))
            #expect(desk.onward(using: jobs).keeping.candidates == (reviewed + desk.mixedLoads(using: jobs)).filter(\.affordable))
            // Standing lines: ordinary freight only, never a mixed pairing.
            for work in StandingOrders.Work.allCases {
                let line = StandingOrders(home: ceres, work: work, maximumSpend: 1_000, cashReserve: 0, fuelReserve: 2)
                let freight = work == .freight || work == .mixed
                let expected = desk.singleLoads(using: freight ? jobs.filter { beta23Ordinary($0, game.catalog) } : [],
                                                spot: work == .market || work == .mixed,
                                                cabins: work == .passengers || work == .mixed,
                                                includeSingleSeat: true, reserve: 2)
                let scoped = desk.loads(.standing(line), using: jobs)
                #expect(scoped == expected)
                #expect(desk.loads(.standing(line)) == scoped)
                #expect(!scoped.contains { $0.forecast.manifest.isCombined })
                #expect(scoped.compactMap(\.offer).allSatisfy {
                    $0.eventID == nil && $0.commission == nil && $0.lane.passenger == nil &&
                        game.catalog.construction(for: $0.lane) == nil
                })
            }
        }
    }

    @Test func standingSelectionMatchesBeta23AcrossSeedsWorkAndPriorities() throws {
        var compared = 0, flown = 0
        for seed: UInt64 in [1, 31, 104] {
            for origin in [CaptainOrigin.dockworker, .ownName] {
                let game = try cleared(origin, seed: seed, worn: seed == 104)
                let credits = game.state.player.credits
                for work in StandingOrders.Work.allCases {
                    for priority in TradePriority.allCases {
                        // A roomy line, then one so tight or demanding that
                        // most departures are refused.
                        let roomy = StandingOrders(home: ceres, work: work, priority: priority,
                                                   maximumSpend: max(500, credits - credits / 4),
                                                   cashReserve: min(5_000, credits / 5), fuelReserve: 2,
                                                   minimumNet: 50, service: true)
                        var tight = roomy
                        tight.otherPort = vesta
                        tight.maximumSpend = 180
                        tight.minimumNet = 400
                        for line in [roomy, tight] {
                            let reference = beta23Standing(line, from: game.state, catalog: game.catalog)
                            let search = Result { try planner.standingDepartures(line, from: game.state, catalog: game.catalog) }
                            let shared = Result { try planner.nextStandingLoad(line, from: game.state, catalog: game.catalog) }
                            compared += 1
                            switch (reference, shared) {
                            case (.success(let old), .success(let new)):
                                flown += 1
                                #expect(new.plan == old.plan && new.spent == old.spent && new.serviceCost == old.service)
                                #expect(try search.get().departures.first == old.plan)
                                #expect(try search.get().shortfall == nil)
                            case (.failure(let old), .failure(let new as CommandRejection)):
                                #expect(new == old)
                                if case .success(let found) = search {
                                    #expect(found.departures.isEmpty && found.shortfall != nil)
                                }
                            default:
                                Issue.record("Seed \(seed) \(origin) \(work) \(priority): beta 23 \(reference), shared \(shared)")
                            }
                        }
                    }
                }
            }
        }
        #expect(compared == 192)
        // Both outcomes are exercised, not only one.
        #expect(flown > 0 && flown < compared)
    }

    @Test func standingSearchListsEveryEligibleDepartureInOrderWithStructuredRefusals() throws {
        let game = try cleared(.dockworker, seed: 31, worn: true)
        let credits = game.state.player.credits
        let line = StandingOrders(home: ceres, work: .mixed, priority: .daily, maximumSpend: credits - credits / 4,
                                  cashReserve: credits / 5, fuelReserve: 2, minimumNet: 20, service: true)
        let search = try planner.standingDepartures(line, from: game.state, catalog: game.catalog)
        let again = try planner.standingDepartures(line, from: game.state, catalog: game.catalog)
        #expect(search.departures == again.departures && search.decision.rejected == again.decision.rejected)
        #expect(search.serviceCost > 0)
        #expect(search.departures.count > 1)
        let best = try search.best()
        #expect(best.plan == search.departures.first)
        #expect(try planner.nextStandingLoad(line, from: game.state, catalog: game.catalog).plan == best.plan)
        // Read-only: searching never moves money, goods or the clock.
        #expect(game.state.player.credits == credits)
        // Every listed departure is one the line may fly, each quoted on the
        // same terms the winner is.
        for plan in search.departures {
            let quote = try search.quote(plan)
            #expect(quote.spent <= line.maximumSpend && quote.serviceCost == search.serviceCost)
            #expect(quote.net >= line.minimumNet && quote.plan.waitSeconds == 0 && quote.plan.forecast.unsold == 0)
            #expect(line.work.accepts(plan.forecast.manifest) && !plan.forecast.manifest.isCombined)
            #expect(quote.leg.maximumSpend == search.budget && quote.leg.fuelReserve == line.fuelReserve)
        }
        // The ranking is the line's own priority over exactly those plans.
        #expect(search.departures == TradeAdvice(search.departures, ledger: game.state.ledger).ranked(.daily, immediate: true))
        // A refused plan keeps the first check it failed, and cannot be quoted.
        for refused in search.decision.rejected {
            #expect(throws: CommandRejection.self) { try search.quote(refused.plan) }
            let reason = LoadCriteria.standing(line, budget: search.budget, service: search.serviceCost)
                .rejection(of: refused.plan, ship: game.state.player.boardedShip, propellantPrice: price(game))
            #expect(reason == refused.reason)
        }
    }

    @Test func aRaisedFloorReportsTheBestFundedNetWithoutParsingText() throws {
        let game = try cleared(.dockworker, seed: 31)
        let credits = game.state.player.credits
        var line = StandingOrders(home: ceres, work: .mixed, maximumSpend: credits - credits / 4,
                                  cashReserve: credits / 5, fuelReserve: 2, minimumNet: 20)
        let open = try planner.standingDepartures(line, from: game.state, catalog: game.catalog)
        let top = try #require(open.departures.map(\.forecast.net).max())
        // At exactly the best net the line still flies; one credit more and
        // it explains the shortfall with the same figure.
        line.minimumNet = top
        #expect(try planner.standingDepartures(line, from: game.state, catalog: game.catalog).departures.count >= 1)
        line.minimumNet = top + 1
        let short = try planner.standingDepartures(line, from: game.state, catalog: game.catalog)
        #expect(short.departures.isEmpty)
        #expect(short.shortfall == .belowFloor(bestNet: top, floor: top + 1))
        #expect(short.decision.bestFundedNet == top)
        #expect(short.decision.rejected.contains { $0.reason == .belowFloor(net: top) })
        #expect(throws: CommandRejection(.staleQuote, "Best net \(top) cr, below your \(top + 1) cr floor.")) {
            try short.best()
        }
        // A line may not rank by spot alone; both paths refuse it up front.
        var spot = line
        spot.priority = .spot
        #expect(throws: CommandRejection.self) { try planner.standingDepartures(spot, from: game.state, catalog: game.catalog) }
        // No cash to spend: nothing is funded.
        var broke = line
        broke.otherPort = vesta
        broke.cashReserve = credits
        let empty = try planner.standingDepartures(broke, from: game.state, catalog: game.catalog)
        #expect(empty.shortfall == .noEligibleLoad(destination: vesta, budget: 0, fuelReserve: 2))
        #expect(empty.decision.bestFundedNet == nil)
        #expect(empty.decision.rejected.allSatisfy { !$0.reason.funded })
        #expect(throws: CommandRejection(.offerUnavailable, "No eligible load to \(game.catalog.stations[vesta]?.displayName ?? "") with 0 cr available and 2 fuel in reserve.")) {
            try empty.best()
        }
    }

    @Test func budgetAndReserveEdgesAreExact() throws {
        let game = try cleared(.dockworker, seed: 31)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
        let ship = try #require(game.state.player.boardedShip)
        let unit = price(game)
        let plan = try #require(desk.loads(.desk).first {
            $0.isSpot && !$0.purchases.isEmpty && $0.waitSeconds == 0 && $0.forecast.unsold == 0
        })
        let required = plan.forecast.quote.fuelRequired
        for reserve in [0, 2] {
            let spend = try #require(plan.departureSpend(ship: ship, reserve: reserve, propellantPrice: unit))
            #expect(spend == Int128(plan.cost) + Int128(max(0, required + reserve - ship.fuel)) * Int128(unit))
            let exact = LoadCriteria(spendLimit: Int(spend), fuelReserve: reserve)
            #expect(exact.rejection(of: plan, ship: ship, propellantPrice: unit) == nil)
            let under = LoadCriteria(spendLimit: Int(spend) - 1, fuelReserve: reserve)
            #expect(under.rejection(of: plan, ship: ship, propellantPrice: unit) == .overBudget(spend: spend))
        }
        // The last reserve unit the burn allows, then one too many.
        let most = ship.fuelCapacity - required
        #expect(plan.departureSpend(ship: ship, reserve: most, propellantPrice: unit) != nil)
        #expect(plan.departureSpend(ship: ship, reserve: most + 1, propellantPrice: unit) == nil)
        #expect(LoadCriteria(spendLimit: .max, fuelReserve: most + 1).rejection(of: plan, ship: ship, propellantPrice: unit) == .fuelReserve)
        // The floor counts service: met exactly, then missed by one.
        let service = 7
        let met = LoadCriteria(minimumNet: plan.forecast.net - service, serviceCost: service)
        #expect(met.rejection(of: plan, ship: ship, propellantPrice: unit) == nil)
        let missed = LoadCriteria(minimumNet: plan.forecast.net - service + 1, serviceCost: service)
        #expect(missed.rejection(of: plan, ship: ship, propellantPrice: unit) == .belowFloor(net: plan.forecast.net))
        // Checks apply in a fixed order: the earliest failure is reported.
        let all = LoadCriteria(immediate: true, fullySold: true, work: .freight, spendLimit: 0, minimumNet: .max, spotOnly: true)
        #expect(all.rejection(of: plan, ship: ship, propellantPrice: unit) == .workNotApproved)
        // A reserve the generator was given keeps every spot load within it.
        let reserved = desk.loads(LoadScope(jobs: .none, spot: true, cabins: .none, fuelReserve: 3))
        #expect(!reserved.isEmpty)
        #expect(reserved.filter { $0.isSpot && !$0.purchases.isEmpty }.allSatisfy {
            guard let cost = $0.departureSpend(ship: ship, reserve: 3, propellantPrice: unit) else { return false }
            return cost <= Int128(game.state.player.credits)
        })
    }

    @Test func rankingFiltersAreTheSharedCriteria() throws {
        let game = try OrderTestRun(origin: .ownName, seed: 31)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let advice = desk.advice(using: desk.jobs)
        for priority in TradePriority.allCases {
            for immediate in [false, true] {
                // Beta 23's filter, verbatim.
                let kept = advice.candidates.filter {
                    $0.affordable && (priority != .spot || $0.isSpot) && (!immediate || $0.waitSeconds == 0)
                }
                let ranked = advice.ranked(priority, immediate: immediate)
                #expect(ranked.count == kept.count)
                #expect(ranked.allSatisfy { plan in kept.contains(plan) })
            }
        }
    }

    @Test func tiesBreakOnOutlayThenKeepTheDesksOrder() throws {
        let game = try cleared(.dockworker, seed: 31)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
        let spot = try #require(desk.loads(.desk).first { $0.isSpot && !$0.purchases.isEmpty && $0.forecast.net > 0 })
        let ledger = game.state.ledger
        // Equal net, rate, timing and destination: the smaller outlay wins,
        // whichever order the desk produced them in.
        let cheaper = variant(spot, purchases: [])
        for priority in TradePriority.allCases {
            let advice = TradeAdvice([spot, cheaper], ledger: ledger)
            let reversed = TradeAdvice([cheaper, spot], ledger: ledger)
            #expect(advice.ranked(priority).first == cheaper)
            #expect(reversed.ranked(priority).first == cheaper)
        }
        // Equal in every ranked figure: the desk's order stands.
        let first = variant(spot, cash: spot.cashAfterPurchases + 1), second = variant(spot, cash: spot.cashAfterPurchases + 2)
        for priority in TradePriority.allCases {
            #expect(TradeAdvice([first, second], ledger: ledger).ranked(priority) == [first, second])
            #expect(TradeAdvice([second, first], ledger: ledger).ranked(priority) == [second, first])
        }
        #expect(TradeAdvice.byRate([first, second]) == [first, second])
        #expect(TradeAdvice.byRate([second, first]) == [second, first])
        // The planner's menu keeps the first of equal-rate plans per buyer.
        #expect(LoadMenu([second, first]).spot == [second])
        #expect(LoadMenu([first, second]).spot == [first])
    }

    @Test func theMenuKeepsBeta23sSuggestionRules() throws {
        for game in [try OrderTestRun(origin: .ownName, seed: 31), try cleared(.dockworker, seed: 17),
                     try docked("hull.manta", at: vesta)] {
            let loads = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false).loads(.desk)
            let lead = game.state.firstDispatch(in: game.catalog)
            let menu = LoadMenu(loads, lead: lead)
            // Beta 23's PlanSuggestions, verbatim.
            let ranked = loads.sorted { $0.forecast.ratePerDay > $1.forecast.ratePerDay }
            var signed: Set<String> = [], ports: Set<StationID> = []
            let jobs = ranked.filter { plan in plan.offer.map { signed.insert($0.id).inserted } ?? false }
            let spot = ranked.filter { $0.offer == nil && $0.cabin == nil && !$0.purchases.isEmpty && ports.insert($0.destination).inserted }
            #expect(menu.jobs == jobs && menu.spot == spot)
            #expect(menu.lead == lead.flatMap { first in jobs.first { $0.offer?.id == first.id && $0.forecast.net > 0 } })
            #expect(TradeAdvice.byRate(loads) == ranked)
        }
        // The authored first dispatch leads only while it earns a profit.
        let opening = try OrderTestRun(origin: .ownName, seed: 31)
        let lead = try #require(opening.state.firstDispatch(in: opening.catalog))
        let loads = FreightDesk(state: opening.state, catalog: opening.catalog, planner: planner, windows: false).loads(.desk)
        let card = try #require(LoadMenu(loads, lead: lead).lead)
        #expect(card.offer?.id == lead.id && card.forecast.net > 0)
        let unpaid = loads.filter { $0.offer?.id != lead.id || $0.forecast.net <= 0 }
        #expect(LoadMenu(unpaid, lead: lead).lead == nil)
    }
}

private func price(_ game: OrderTestRun) -> Int {
    game.state.player.currentStation.flatMap { game.catalog.stations[$0]?.services.propellantUnitPrice } ?? 0
}
