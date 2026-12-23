import Foundation
import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")

/// A quoter that claims a feasible burn needing `fuel` units, however
/// impossible, to show the spot generator refuses it instead of trapping.
private struct ImpossibleFuelQuoter: TransferQuoting {
    let fuel: Int
    func quote(for request: TransferRequest) -> TransferQuote {
        let arrival = request.departureElapsedSeconds + 86_400 * 30
        return TransferQuote(
            origin: request.origin.id, destination: request.destination.id,
            departureElapsedSeconds: request.departureElapsedSeconds, arrivalElapsedSeconds: arrival,
            flightDurationSeconds: arrival - request.departureElapsedSeconds, fuelRequired: fuel,
            projectedArrivalFuel: request.currentFuel, phaseErrorRadians: 0,
            alignment: .ideal, burnProfile: request.burnProfile, feasibility: .feasible
        )
    }
}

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

/// Beta 23's `nextStandingLoad` selection, copied from 9fc3595 with the
/// private service step inlined, as the reference the shared decision must
/// reproduce. It calls today's `singleLoads(using:…)` generator and
/// `TradeAdvice.ranked`: their changed reserve check and filter are
/// checked against beta 23 separately, in `theGeneratorsReserveCheckIsBeta23s`
/// and `rankingFiltersAreTheSharedCriteria`. Returns the plan, its spend,
/// service and leg, or the rejection it threw.
private func beta23Standing(_ line: StandingOrders, from state: GameState,
                            catalog: GameCatalog) -> Result<(plan: LoadPlan, spent: Int, service: Int, leg: ScheduledLeg), CommandRejection> {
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
        var leg = ScheduledLeg(plan: winner)
        leg.maximumSpend = budget
        leg.fuelReserve = line.fuelReserve
        if winner.isSpot {
            let payload = winner.forecast.manifest
            leg.minimumSpotProceeds = try checkedCredits(Int128(line.minimumNet) + Int128(service)
                + Int128(payload.fuelValue) + Int128(payload.fees) + Int128(payload.basis))
        }
        return .success((winner, spend + service, service, leg))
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
        var excluded = 0, singleBerth = 0
        for game in docks {
            let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
            let jobs = desk.jobs
            // Loads the standing filter must refuse, not merely board postings.
            excluded += desk.singleLoads(using: jobs.filter { !beta23Ordinary($0, game.catalog) },
                                         spot: false, cabins: false).count
            let seats = game.state.player.boardedShip.flatMap { game.catalog.hulls[$0.hull]?.passengerSeats } ?? 0
            // The dock's desk: recommendations, suggestions and backups.
            #expect(desk.loads(.desk, using: jobs) == desk.singleLoads(using: jobs))
            #expect(desk.singleLoads() == desk.singleLoads(using: jobs))
            #expect(desk.advice(using: jobs).candidates == desk.singleLoads(using: jobs).filter(\.affordable))
            // Next loads in the Ledger, with and without mixed pairings.
            let reviewed = desk.singleLoads(using: jobs, includeSingleSeat: true)
            #expect(desk.loads(.review(mixed: false), using: jobs) == reviewed)
            if reviewed != desk.singleLoads(using: jobs) { singleBerth += 1 }
            // A pairing needs a scope that admits the parties.
            #expect(desk.loads(LoadScope(jobs: .all, spot: true, cabins: .none, mixed: true), using: jobs)
                == desk.singleLoads(using: jobs, cabins: false))
            #expect(desk.loads(LoadScope(jobs: .all, spot: true, cabins: .shared, mixed: true), using: jobs)
                == desk.singleLoads(using: jobs) + (seats > 1 ? desk.mixedLoads(using: jobs) : []))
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
        // Story, commission or charter work is on some board for the
        // standing filter to refuse, and a single private berth is offered
        // public parties only in the Ledger.
        #expect(excluded > 0 && singleBerth > 0)
    }

    @Test func standingSelectionMatchesBeta23AcrossSeedsWorkAndPriorities() throws {
        var compared = 0, flown = 0
        var refusals: Set<CommandRejectionReason> = []
        for seed: UInt64 in [1, 31, 104] {
            for origin in [CaptainOrigin.dockworker, .ownName] {
                let game = try cleared(origin, seed: seed, worn: seed == 104)
                let credits = game.state.player.credits
                for work in StandingOrders.Work.allCases {
                    // A line may not rank by spot alone: validation refuses
                    // it before any search, checked separately below.
                    for priority in TradePriority.allCases where priority != .spot {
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
                        // Every credit protected: nothing can be funded.
                        var broke = roomy
                        broke.cashReserve = credits
                        broke.service = false
                        for line in [roomy, tight, broke] {
                            let reference = beta23Standing(line, from: game.state, catalog: game.catalog)
                            let search = Result { try planner.standingDepartures(line, from: game.state, catalog: game.catalog) }
                            let shared = Result { try planner.nextStandingLoad(line, from: game.state, catalog: game.catalog) }
                            compared += 1
                            switch (reference, shared) {
                            case (.success(let old), .success(let new)):
                                flown += 1
                                #expect(new.plan == old.plan && new.spent == old.spent && new.serviceCost == old.service)
                                #expect(new.leg == old.leg)
                                #expect(try search.get().departures.first == old.plan)
                                #expect(try search.get().shortfall == nil)
                                #expect(try search.get().spend(old.plan) == old.spent)
                            case (.failure(let old), .failure(let new as CommandRejection)):
                                #expect(new == old)
                                refusals.insert(old.reason)
                                if case .failure(let early) = search { #expect(early as? CommandRejection == old) }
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
        #expect(compared == 216)
        // Departures, a missed floor and an unfunded line are all compared.
        #expect(flown > 0 && refusals.isSuperset(of: [.staleQuote, .offerUnavailable]), "flown \(flown), refusals \(refusals)")
        let game = try cleared(.dockworker, seed: 31)
        let spot = StandingOrders(home: ceres, priority: .spot, maximumSpend: 1_000, cashReserve: 0)
        guard case .failure(let old) = beta23Standing(spot, from: game.state, catalog: game.catalog) else {
            Issue.record("Beta 23 accepted a spot-priority line")
            return
        }
        #expect(throws: old) { try planner.standingDepartures(spot, from: game.state, catalog: game.catalog) }
        #expect(throws: old) { try planner.nextStandingLoad(spot, from: game.state, catalog: game.catalog) }
    }

    @Test func theGeneratorsReserveCheckIsBeta23s() throws {
        // Beta 23's spot reserve check, verbatim but for the ship, wallet
        // and price it read from the desk.
        func beta23(_ plan: LoadPlan, ship: ShipState, reserve: Int, credits: Int, price: Int) -> Bool {
            guard plan.forecast.quote.fuelRequired <= ship.fuelCapacity - reserve else { return false }
            if reserve > 0 {
                let fuel = max(0, plan.forecast.quote.fuelRequired + reserve - ship.fuel)
                guard Int128(fuel) * Int128(price) <= Int128(credits - plan.cost) else { return false }
            }
            return true
        }
        var checked = 0, refused = 0
        for game in [try cleared(.dockworker, seed: 31), try OrderTestRun(origin: .ownName, seed: 17),
                     try docked("hull.pipit", at: mars, seed: 104)] {
            let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
            let ship = try #require(game.state.player.boardedShip)
            let unit = price(game)
            for plan in desk.loads(.review(mixed: false)) {
                for reserve in 0...ship.fuelCapacity {
                    // The same plan against a full wallet and against one
                    // that only just covers, or misses, the goods.
                    for credits in [game.state.player.credits, plan.cost, plan.cost + unit, max(0, plan.cost - 1)] {
                        let old = beta23(plan, ship: ship, reserve: reserve, credits: credits, price: unit)
                        let spend = plan.departureSpend(ship: ship, reserve: reserve, propellantPrice: unit)
                        let new = spend.map { reserve == 0 || $0 <= Int128(credits) } ?? false
                        #expect(old == new)
                        checked += 1
                        if !old { refused += 1 }
                    }
                }
            }
        }
        #expect(checked > 1_000 && refused > 0 && refused < checked)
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
        // Every listed departure is one the line may fly, each quoted on the
        // same terms the winner is.
        for plan in search.departures {
            let quote = try search.quote(plan)
            #expect(quote.spent <= line.maximumSpend && quote.serviceCost == search.serviceCost)
            #expect(quote.net >= line.minimumNet && quote.plan.waitSeconds == 0 && quote.plan.forecast.unsold == 0)
            #expect(line.work.accepts(plan.forecast.manifest) && !plan.forecast.manifest.isCombined)
            #expect(quote.leg.maximumSpend == search.budget && quote.leg.fuelReserve == line.fuelReserve)
            #expect(search.spend(plan) == quote.spent)
        }
        // Daily priority: best rate first among departures that profit.
        let rates = search.departures.map(\.forecast.ratePerDay)
        #expect(rates == rates.sorted(by: >))
        // A refused plan names a check it truly fails, and cannot be quoted.
        let ship = try #require(game.state.player.boardedShip)
        #expect(!search.decision.rejected.isEmpty)
        for refused in search.decision.rejected {
            #expect(throws: CommandRejection.self) { try search.quote(refused.plan) }
            #expect(search.spend(refused.plan) == nil)
            let plan = refused.plan
            switch refused.reason {
            case .unaffordable: #expect(!plan.affordable)
            case .waits: #expect(plan.waitSeconds > 0)
            case .unsold: #expect(plan.forecast.unsold > 0)
            case .workNotApproved: #expect(!line.work.accepts(plan.forecast.manifest))
            case .fuelReserve: #expect(plan.forecast.quote.fuelRequired > ship.fuelCapacity - line.fuelReserve)
            case .overBudget(let spend): #expect(spend > Int128(search.budget))
            case .belowFloor(let net): #expect(net == plan.forecast.net && net - search.serviceCost < line.minimumNet)
            case .notSpot: Issue.record("A standing line never ranks by spot alone")
            }
        }
    }

    @Test func backupsAreBeta23sSpotLoadsForTheLeg() throws {
        // Beta 23's BackupLoads selection, verbatim from the flight planner.
        func beta23(_ leg: ScheduledLeg, start: GameState, catalog: GameCatalog) -> [BackupOption] {
            guard start.player.currentStation == leg.origin, start.player.boardedShip?.cargo.isEmpty == true else { return [] }
            let desk = FreightDesk(state: start, catalog: catalog, planner: planner, windows: false)
            let ranked = desk.singleLoads().sorted { $0.forecast.ratePerDay > $1.forecast.ratePerDay }
            var seen: Set<StationID> = []
            var quotes: [BackupOption] = []
            for plan in ranked where plan.offer == nil && plan.cabin == nil && plan.purchases.count == 1
                && plan.forecast.unsold == 0 && plan.affordable {
                var candidate = ScheduledLeg(plan: plan)
                guard candidate.burn == leg.burn, let buy = candidate.purchases.first,
                      leg.offer != nil || leg.destination != candidate.destination || leg.purchases.first?.item != buy.item,
                      seen.insert(candidate.destination).inserted else { continue }
                candidate.departure = leg.departure
                candidate.latestDeparture = leg.departure
                candidate.fuelReserve = leg.fuelReserve
                guard let projection = try? planner.project(candidate, from: start, catalog: catalog),
                      projection.net > 0, projection.arrival.player.boardedShip?.cargo.isEmpty == true,
                      let purchase = projection.purchases.first else { continue }
                let load = AlternateLoad(destination: candidate.destination,
                                         purchase: PurchaseLimit(item: buy.item, quantity: buy.quantity, unitCeiling: purchase.lastUnitPrice),
                                         minimumProceeds: projection.spotProceeds, minimumNet: 1)
                quotes.append(BackupOption(load: load, net: projection.net))
            }
            return quotes
        }
        var offered = 0
        for game in [try cleared(.dockworker, seed: 31), try cleared(.ownName, seed: 104)] {
            let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
            let loads = desk.loads(.desk)
            // A spot leg, a job leg and a leg from the wrong port.
            var legs = [loads.first { $0.isSpot && $0.purchases.count == 1 }, loads.first { $0.offer != nil }]
                .compactMap { $0.map(ScheduledLeg.init(plan:)) }
            #expect(legs.count == 2)
            if var away = legs.first {
                away.origin = vesta
                legs.append(away)
            }
            for leg in legs {
                let shared = planner.backups(for: leg, from: game.state, catalog: game.catalog)
                #expect(shared == beta23(leg, start: game.state, catalog: game.catalog))
                offered += shared.count
            }
        }
        #expect(offered > 0)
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
    }

    @Test func impossibleReservesAndPricesAreRefusedBeforeAnySum() throws {
        let game = try cleared(.dockworker, seed: 31)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
        let ship = try #require(game.state.player.boardedShip)
        let unit = price(game)
        #expect(unit > 0)
        let plans = desk.loads(.review(mixed: true))
        #expect(plans.contains { $0.isSpot } && plans.contains { $0.offer != nil })
        func refused(_ plan: LoadPlan) -> LoadRejection { plan.affordable ? .fuelReserve : .unaffordable }
        for plan in plans {
            let required = plan.forecast.quote.fuelRequired
            let most = ship.fuelCapacity - required
            // Negative reserves and prices, and reserves past the tank, are
            // refused without trapping, on every real quote.
            for reserve in [Int.min, Int.min + 1, -1, ship.fuelCapacity + 1, Int.max - 1, Int.max] {
                #expect(plan.departureSpend(ship: ship, reserve: reserve, propellantPrice: unit) == nil)
                for limit in [Int.min, 0, Int.max] {
                    let criteria = LoadCriteria(spendLimit: limit, fuelReserve: reserve)
                    #expect(criteria.rejection(of: plan, ship: ship, propellantPrice: unit) == refused(plan))
                }
                // Without a spending limit the reserve is not checked, as documented.
                #expect(LoadCriteria(fuelReserve: reserve).rejection(of: plan, ship: ship, propellantPrice: unit) == (plan.affordable ? nil : .unaffordable))
            }
            // A negative price, with or without a reserve the burn allows.
            for reserve in Set([0, 1, max(0, most)]) where reserve <= ship.fuelCapacity {
                for bad in [Int.min, Int.min + 1, -1] {
                    #expect(plan.departureSpend(ship: ship, reserve: reserve, propellantPrice: bad) == nil)
                    #expect(LoadCriteria(spendLimit: .max, fuelReserve: reserve)
                        .rejection(of: plan, ship: ship, propellantPrice: bad) == refused(plan))
                }
            }
            // Fuel aboard below empty or above the tank is refused, not summed.
            for fuel in [Int.min, Int.min + 1, -1, ship.fuelCapacity + 1, Int.max] {
                var odd = ship
                odd.fuel = fuel
                for reserve in [0, 1] {
                    #expect(plan.departureSpend(ship: odd, reserve: reserve, propellantPrice: unit) == nil)
                    #expect(LoadCriteria(spendLimit: .max, fuelReserve: reserve)
                        .rejection(of: plan, ship: odd, propellantPrice: unit) == refused(plan))
                }
            }
            // Valid edges still price exactly: a free pump, the largest
            // reserve the burn allows, and the dearest possible pump.
            #expect(plan.departureSpend(ship: ship, reserve: 0, propellantPrice: 0) == (most >= 0 ? Int128(plan.cost) : nil))
            if most >= 0 {
                let units = Int128(max(0, required + most - ship.fuel))
                #expect(plan.departureSpend(ship: ship, reserve: most, propellantPrice: .max)
                    == Int128(plan.cost) + units * Int128(Int.max))
                #expect(plan.departureSpend(ship: ship, reserve: most + 1, propellantPrice: unit) == nil)
            }
        }
        // Scopes with an impossible reserve offer nothing, whichever work
        // they name; the internal generator refuses it the same way.
        let kinds: [LoadScope] = [.desk, .review(mixed: true), .review(mixed: false),
                                  LoadScope(jobs: .none, spot: true, cabins: .none)]
        for var scope in kinds {
            scope.fuelReserve = 0
            let zero = desk.loads(scope)
            #expect(zero.contains { $0.isSpot && !$0.purchases.isEmpty })
            for reserve in [Int.min, Int.min + 1, -1] {
                scope.fuelReserve = reserve
                #expect(desk.loads(scope).isEmpty)
            }
            // A reserve past the tank leaves no purchase to resell; jobs,
            // parties and pairings are not held to it, as before.
            for reserve in [ship.fuelCapacity + 1, Int.max] {
                scope.fuelReserve = reserve
                #expect(desk.loads(scope) == zero.filter { !$0.isSpot || $0.purchases.isEmpty })
            }
        }
        for reserve in [Int.min, -1] {
            #expect(desk.singleLoads(using: desk.jobs, reserve: reserve).isEmpty)
            #expect(desk.singleLoads(using: [], cabins: false, includeSingleSeat: true, reserve: reserve).isEmpty)
        }
        #expect(desk.singleLoads(using: [], cabins: false) == desk.loads(LoadScope(jobs: .none, spot: true, cabins: .none)))
        // A ship whose fuel is impossible gets no route from the planner
        // (GameTransferPlanner refuses fuel outside the tank), so the desk
        // offers nothing and nothing traps.
        for fuel in [Int.min, -1, ship.fuelCapacity + 1, Int.max] {
            var odd = game.state
            odd.player.ownedShips[game.ship]?.fuel = fuel
            let oddDesk = FreightDesk(state: odd, catalog: game.catalog, planner: planner, windows: false)
            #expect(oddDesk.flights.isEmpty)
            for reserve in [0, 2] {
                #expect(oddDesk.singleLoads(using: [], cabins: false, reserve: reserve).isEmpty)
            }
        }
        // A catalog with a negative pump price prices no purchase and never
        // traps. Every forecast already needs a pump priced above zero
        // (VoyageForecast), so no spot load reaches the reserve check.
        var full = game.state
        full.player.ownedShips[game.ship]?.fuel = ship.fuelCapacity
        // The same state with the real pump does offer spot loads.
        #expect(FreightDesk(state: full, catalog: game.catalog, planner: planner, windows: false)
            .singleLoads(using: [], cabins: false, reserve: 1).contains { $0.isSpot && !$0.purchases.isEmpty })
        for bad in [Int.min, -5] {
            var negative = game.catalog
            negative.stations[ceres]?.services.propellantUnitPrice = bad
            let badDesk = FreightDesk(state: full, catalog: negative, planner: planner, windows: false)
            for reserve in [0, 1] {
                #expect(badDesk.singleLoads(using: [], cabins: false, reserve: reserve).isEmpty)
            }
        }
        // A quoter claiming a burn needs less than no fuel gets no spot load,
        // and the propellant sum is never reached.
        for fuel in [Int.min, Int.min + 1, -1] {
            let odd = GameTransferPlanner(transferQuoting: ImpossibleFuelQuoter(fuel: fuel))
            let oddDesk = FreightDesk(state: game.state, catalog: game.catalog, planner: odd, windows: false)
            #expect(oddDesk.flights.contains { $0.fuelRequired == fuel })
            for reserve in [0, 2] {
                #expect(oddDesk.loads(LoadScope(jobs: .none, spot: true, cabins: .none, fuelReserve: reserve)).isEmpty)
            }
        }
        // Standing lines still refuse a negative reserve up front.
        let line = StandingOrders(home: ceres, maximumSpend: 1_000, cashReserve: 0, fuelReserve: -1)
        #expect(throws: CommandRejection.self) { try planner.standingDepartures(line, from: game.state, catalog: game.catalog) }
    }

    @Test func rankingFiltersAreTheSharedCriteria() throws {
        let game = try OrderTestRun(origin: .ownName, seed: 31)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        // The desk only lists departures it can fund, so add one it cannot:
        // every part of the filter then has something to remove.
        let advice = TradeAdvice([], ledger: game.state.ledger)
        let listed = desk.loads(.desk)
        let first = try #require(listed.first { $0.isSpot && $0.waitSeconds == 0 })
        let candidates = listed + [LoadPlan(purchases: first.purchases, forecast: first.forecast, affordable: false,
                                            spareCargo: first.spareCargo, cashAfterPurchases: first.cashAfterPurchases)]
        for priority in TradePriority.allCases {
            for immediate in [false, true] {
                // Beta 23's filter, verbatim.
                let kept = candidates.filter {
                    $0.affordable && (priority != .spot || $0.isSpot) && (!immediate || $0.waitSeconds == 0)
                }
                let ranked = advice.ranked(candidates, priority, immediate: immediate, plan: { $0 },
                                           net: \.forecast.net, rate: \.forecast.ratePerDay)
                #expect(ranked.count == kept.count)
                #expect(ranked.allSatisfy { plan in kept.contains(plan) })
                // Both filters actually remove something here.
                #expect(kept.count < candidates.count)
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
