import Foundation
import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")
private let mercury = StationID(rawValue: "station.mercury-helios-forge")
private let quietCoolant = FreightLaneID(rawValue: "quiet.coolant")

/// A stock `hull` docked at `port` with a freshly posted board.
private func docked(_ hull: String, at port: StationID, seed: UInt64 = 1) throws -> OrderTestRun {
    var run = try OrderTestRun(origin: .dockworker, seed: seed)
    let model = try #require(run.catalog.hulls[ShipHullID(rawValue: hull)])
    run.state.player.currentStation = port
    run.state.player.ownedShips[run.ship] = model.stockShip(id: run.ship, serial: 1)
    run.state.board = .posted(for: run.state, catalog: run.catalog)
    return run
}

/// Every mixed plan is a real combined crossing the captain could approve:
/// an ordinary job, parties that fit, only the job's shortfall bought, and
/// both deadlines met. Its net counts the goods' cost once.
private func checkMixed(_ plans: [LoadPlan], on run: OrderTestRun, location: SourceLocation = #_sourceLocation) throws {
    let ship = try #require(run.state.player.boardedShip)
    let seats = try #require(run.catalog.hulls[ship.hull]).passengerSeats
    for plan in plans {
        let manifest = plan.forecast.manifest
        let offer = try #require(plan.offer, sourceLocation: location)
        let cabin = try #require(plan.cabin, sourceLocation: location)
        let arrival = GameTime(elapsedSeconds: plan.forecast.quote.arrivalElapsedSeconds)
        let departure = GameTime(elapsedSeconds: plan.forecast.quote.departureElapsedSeconds)
        #expect(manifest.isCombined && !offer.lane.exclusiveCabin, sourceLocation: location)
        #expect(cabin.seats <= seats && plan.affordable && departure >= run.now, sourceLocation: location)
        #expect(arrival <= offer.dueAt && arrival <= cabin.dueAt && offer.isOpen(at: departure), sourceLocation: location)
        let shortfall = max(0, offer.quantity - ship.cargo[offer.commodity, default: 0])
        #expect(plan.purchases.map(\.commodity).allSatisfy { $0 == offer.commodity }, sourceLocation: location)
        #expect(plan.purchases.reduce(0) { $0 + $1.quantity } == shortfall, sourceLocation: location)
        #expect(plan.forecast.net == manifest.forecastProceeds - manifest.forecastCostOfGoods - manifest.fuelValue,
                sourceLocation: location)
    }
}

/// Captain advice offers one crossing with an ordinary job and compatible
/// public parties. It is shown for review and never signs either, and the
/// automated and standing desks keep their single-work candidates.
struct OnwardMixedTests {
    @Test func aPipitAtCeresIsShownTheVestaJobAndATravelerTogetherForReviewOnly() throws {
        var game = try OrderTestRun(origin: .ownName, seed: 31)
        let before = game.state
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let jobs = desk.jobs
        let mixed = desk.mixedLoads(using: jobs)
        try checkMixed(mixed, on: game)
        #expect(!mixed.isEmpty && mixed.allSatisfy { $0.cabin?.seats == 1 })
        // Automation, standing lines and the plain job desk never combine.
        #expect(!desk.singleLoads(using: jobs, includeSingleSeat: true).contains { $0.forecast.manifest.isCombined })
        #expect(!desk.advice(using: jobs).candidates.contains { $0.forecast.manifest.isCombined })
        // Standing lines start from an empty hold.
        var empty = game
        for (item, count) in (game.state.player.boardedShip?.cargo ?? [:]).sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            try empty.send(.sell(commodity: item, quantity: count, station: ceres, ship: empty.ship))
        }
        #expect(empty.state.player.boardedShip?.cargo.isEmpty == true)
        var standing = 0
        for work in StandingOrders.Work.allCases {
            let line = StandingOrders(home: ceres, work: work, maximumSpend: 2_000, cashReserve: 0, fuelReserve: 1)
            if let load = try? planner.nextStandingLoad(line, from: empty.state, catalog: game.catalog) {
                #expect(!load.plan.forecast.manifest.isCombined && (load.plan.offer == nil || load.plan.cabin == nil))
                standing += 1
            }
        }
        #expect(standing >= 2)

        let onward = desk.onward(using: jobs)
        let ranked = onward.ranked(.perTrip)
        let option = try #require(ranked.first { option in
            option.work == .mixed && option.plan.offer?.lane.id == quietCoolant && option.plan.waitSeconds == 0
        })
        #expect(option.reviewOnly && option.sale == nil && option.net == option.plan.forecast.net)
        // The fare is on top of the same job, burn and departure alone.
        let burn = option.plan.forecast.quote.burnProfile
        let leaving = option.plan.forecast.quote.departureElapsedSeconds
        let singles = desk.singleLoads(using: jobs)
        let alone = try #require(singles.first { plan in
            plan.offer == option.plan.offer && plan.cabin == nil && plan.forecast.quote.burnProfile == burn &&
                plan.forecast.quote.departureElapsedSeconds == leaving
        })
        #expect(option.net > alone.forecast.net)
        #expect(game.state == before)
        #expect(desk.onward(using: jobs, mixed: false).ranked(.perTrip).allSatisfy { $0.work != .mixed })

        // The captain chooses it and flies exactly what was priced.
        for purchase in option.plan.purchases {
            try game.send(.buy(commodity: purchase.commodity, quantity: purchase.quantity, station: ceres, ship: game.ship))
        }
        let selection = VoyageSelection(plan: option.plan, maximumFuelCost: option.plan.forecast.topUpCost)
        try game.send(.departVoyage(selection, ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        #expect(flight.manifest == option.plan.forecast.manifest)
        try game.send(.advanceTime(to: flight.arrivesAt))
        let receipt = try #require(game.state.ledger.latest)
        #expect(receipt.realizedNet == option.net && game.state.player.currentStation == vesta)
        #expect(game.state.ledger.completedJobs == before.ledger.completedJobs + 1)
        #expect(game.state.ledger.passengerFlights == before.ledger.passengerFlights + 1)
        #expect(game.state.ledger.combinedFlights == before.ledger.combinedFlights + 1)
    }

    @Test func multiSeatHullsFillSeatsTheyHaveAndAPlainFreighterGetsNoMixedWork() throws {
        let manta = try docked("hull.manta", at: mercury)
        let mantaDesk = FreightDesk(state: manta.state, catalog: manta.catalog, planner: planner)
        let crews = mantaDesk.mixedLoads(using: mantaDesk.jobs)
        try checkMixed(crews, on: manta)
        #expect(crews.contains { $0.offer?.lane.id.rawValue == "foundry-manifests" && ($0.cabin?.seats ?? 0) > 1 })
        #expect(mantaDesk.onward(using: mantaDesk.jobs).ranked(.perTrip).contains { $0.work == .mixed })

        let tern = try docked("hull.tern", at: venus)
        let ternDesk = FreightDesk(state: tern.state, catalog: tern.catalog, planner: planner)
        try checkMixed(ternDesk.mixedLoads(using: ternDesk.jobs), on: tern)

        let mule = try docked("hull.mule", at: mars)
        let muleDesk = FreightDesk(state: mule.state, catalog: mule.catalog, planner: planner)
        #expect(mule.catalog.hulls[ShipHullID(rawValue: "hull.mule")]?.passengerSeats == 0)
        #expect(muleDesk.mixedLoads(using: muleDesk.jobs).isEmpty)
        #expect(muleDesk.onward(using: muleDesk.jobs).ranked(.perTrip).allSatisfy { $0.plan.cabin == nil })

        // A private charter keeps its cabin: never paired with public parties.
        let pipit = try OrderTestRun(origin: .ownName, seed: 31)
        let desk = FreightDesk(state: pipit.state, catalog: pipit.catalog, planner: planner)
        #expect(desk.jobs.contains { $0.offer.lane.exclusiveCabin })
        #expect(desk.mixedLoads(using: desk.jobs).allSatisfy { $0.offer?.lane.exclusiveCabin == false })
    }

    @Test func theSearchIsBoundedRepeatableAndCheapNextToTheSingleWorkDesk() throws {
        let manta = try docked("hull.manta", at: mercury)
        let desk = FreightDesk(state: manta.state, catalog: manta.catalog, planner: planner)
        let jobs = desk.jobs
        #expect(desk.mixedLoads(using: jobs, limit: 0).isEmpty)
        #expect(desk.mixedLoads(using: jobs, limit: 2).count <= 2)
        let first = desk.mixedLoads(using: jobs)
        #expect(first == desk.mixedLoads(using: jobs) && first.count <= FreightDesk.mixedQuoteLimit)

        // Smaller budgets price a prefix of the same order.
        let few = desk.mixedLoads(using: jobs, limit: 6)
        #expect(Array(first.prefix(few.count)) == few)

        let clock = ContinuousClock()
        var single = Duration.zero, mixed = Duration.zero, extra = Duration.zero
        for _ in 0..<3 {
            single += clock.measure { _ = desk.onwardCandidates(using: jobs, mixed: false) }
            mixed += clock.measure { _ = desk.onwardCandidates(using: jobs, mixed: true) }
            extra += clock.measure { _ = desk.mixedLoads(using: jobs) }
        }
        let pipit = try OrderTestRun(origin: .ownName, seed: 31)
        let small = FreightDesk(state: pipit.state, catalog: pipit.catalog, planner: planner)
        let smallJobs = small.jobs
        let pipitSingle = clock.measure { _ = small.onwardCandidates(using: smallJobs, mixed: false) }
        let pipitMixed = clock.measure { _ = small.onwardCandidates(using: smallJobs, mixed: true) }
        let pipitExtra = clock.measure { _ = small.mixedLoads(using: smallJobs) }
        print("onward candidates: Manta single \(single / 3) mixed \(mixed / 3) mixed-only \(extra / 3); " +
            "Pipit single \(pipitSingle) mixed \(pipitMixed) mixed-only \(pipitExtra)")
        // Generous absolute bounds for debug builds on a loaded machine. The
        // quote budget above is what keeps the search bounded.
        #expect(extra / 3 < .seconds(2) && pipitExtra < .seconds(2))
    }
}
