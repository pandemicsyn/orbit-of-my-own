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

/// A gate strike at `port`, published on the captain's calendar.
private func strike(_ run: inout OrderTestRun, at port: StationID, days: Int) {
    var calendar = WorldCalendar(epoch: run.now, seed: 31)
    calendar.index = 1
    calendar.history = [
        WorldEvent(id: "onward.strike", kind: .strike, scope: .station, headline: "Gate crews out",
                   report: "Test", update: "Test", resolution: "Test", intensity: nil,
                   announcedAt: run.now, startsAt: run.now, recoversAt: run.now.addingDays(days),
                   endsAt: run.now.addingDays(days + 15),
                   impacts: [MarketImpact(port, CommodityID(rawValue: "commodity.ore"))])
    ]
    run.state.world = calendar
}

/// The bounded search is fair: boarding times and spare-cargo choices take
/// turns, and only groups whose bags fit after the job is loaded, by the
/// launch's own rule, spend the budget.
struct MixedSearchTests {
    private func trials(_ desk: FreightDesk, job: JobPreview) throws -> (PassengerOffer, [MixedTrial]) {
        let ship = try #require(desk.state.player.boardedShip)
        let hull = try #require(desk.catalog.hulls[ship.hull])
        let cabins = PassengerDesk(state: desk.state, catalog: desk.catalog, planner: planner)
        let offer = try #require(cabins.offers.first { $0.id == job.offer.destination })
        return (offer, desk.mixedTrials(for: job, cabins: cabins, offer: offer, ship: ship, hull: hull))
    }

    @Test func aLaterShiftAndAKeptHoldAreTriedBeforeTheBudgetRunsOut() throws {
        let game = try OrderTestRun(sellSpare: false, origin: .ownName, seed: 31)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let jobs = desk.jobs
        let job = try #require(jobs.first { $0.offer.lane.id == quietCoolant })
        // Spare machinery rides beside the job's water, so both sale choices count.
        #expect(game.state.player.boardedShip?.cargo.contains { $0.key != job.offer.commodity } == true)
        let (offer, order) = try trials(desk, job: job)
        #expect(offer.nextShift > game.now && job.offer.isOpen(at: offer.nextShift))
        #expect(Set(order.map(\.time)) == [game.now, offer.nextShift])
        let opening = order.prefix(4)
        #expect(Set(opening.map(\.time)).count == 2 && Set(opening.map(\.spare)) == [.sell, .keep])
        // A budget that once went to the first shift alone reaches the next.
        let full = desk.mixedLoads(using: [job])
        let later = full.filter { $0.forecast.quote.departureElapsedSeconds == offer.nextShift.elapsedSeconds }
        #expect(!later.isEmpty)
        let small = desk.mixedLoads(using: [job], perJob: 2)
        #expect(small.contains { $0.forecast.quote.departureElapsedSeconds == offer.nextShift.elapsedSeconds })
        #expect(Array(full.prefix(small.count)) == small)
        #expect(Set(full.map(\.spareCargo)) == [.sell, .keep])
        // Each choice is its own departure, never merged with the other.
        for plan in full where plan.spareCargo == .keep {
            let twin = full.first {
                $0.spareCargo == .sell && $0.cabin == plan.cabin &&
                    $0.forecast.quote.burnProfile == plan.forecast.quote.burnProfile &&
                    $0.forecast.quote.departureElapsedSeconds == plan.forecast.quote.departureElapsedSeconds
            }
            if let twin { #expect(twin.forecast.manifest != plan.forecast.manifest) }
        }
        // A mixed plan that waits is not bookable until its job can be signed.
        let waiting = try #require(later.first)
        #expect(waiting.waitSeconds > 0 && !waiting.readyToBook)
        let seats = desk.singleLoads(using: jobs, includeSingleSeat: true).filter { $0.cabin != nil && $0.offer == nil && $0.waitSeconds > 0 }
        #expect(seats.allSatisfy { $0.readyToBook })
    }

    /// Three parties, two shifts, two sale choices and three burns make 36
    /// trials for one job, over its budget of 16. Every burn, Express
    /// included, is still tried at both shifts within that budget, and the
    /// first rounds at each shift meet every group and both sale choices.
    @Test func everyBurnIncludingExpressIsTriedWithinTheJobBudget() throws {
        var game = try docked("hull.manta", at: mercury)
        let posted = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let lane = try #require(posted.jobs.first { $0.offer.lane.id.rawValue == "foundry-manifests" }).offer
        // One spare unit of another good aboard, so both sale choices count.
        let rules = try #require(game.catalog.stations[mercury]?.marketRules.keys)
        let other = try #require(rules.sorted { $0.rawValue < $1.rawValue }.first { item in
            item != lane.commodity && (try? game.state.pricing(at: mercury, for: item, catalog: game.catalog).ask) != nil
        })
        try game.send(.buy(commodity: other, quantity: 1, station: mercury, ship: game.ship))
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let job = try #require(desk.jobs.first { $0.offer.id == lane.id })
        let (offer, order) = try trials(desk, job: job)
        let burns = Set(order.map(\.burn)), groups = Set(order.map { "\($0.booking.partyIDs)" })
        #expect(burns.count >= 3 && burns.contains(.express), "\(burns)")
        #expect(Set(order.map(\.time)) == [game.now, offer.nextShift])
        let budget = order.prefix(FreightDesk.mixedQuotesPerJob)
        for time in [game.now, offer.nextShift] {
            let here = budget.filter { $0.time == time }
            #expect(Set(here.map(\.burn)) == burns, "Every burn at \(time.elapsedSeconds): \(here.map(\.burn))")
            #expect(Set(here.map(\.spare)) == [.sell, .keep])
            // One round at this time: every burn, each with another choice.
            let round = order.filter { $0.time == time }.prefix(burns.count)
            #expect(Set(round.map(\.burn)) == burns && Set(round.map(\.spare)) == [.sell, .keep])
        }
        print("mixed trials: \(order.count) for \(burns.count) burns, \(groups.count) groups")
        // Each burn meets every group and choice exactly once: nothing repeats.
        let keys = order.map { "\($0.time.elapsedSeconds) \($0.burn) \($0.booking.partyIDs) \($0.spare)" }
        #expect(Set(keys).count == keys.count)
        // The quoted plans at this budget include an Express departure.
        let plans = desk.mixedLoads(using: [job])
        #expect(plans.contains { $0.forecast.quote.burnProfile == .express })
    }

    /// The case the budget binds on: three parties, two shifts, two sale
    /// choices and three burns are 36 trials for 16 quotes. Burn-major
    /// order spent all 16 on Economy and Standard; every burn is now tried
    /// at both shifts, and each burn meets every party and choice once.
    @Test func sixteenQuotesReachExpressAcrossThreePartiesTwoShiftsAndTwoSaleChoices() {
        let burns: [BurnProfile] = [.economy, .standard, .express]
        let pairs = ["A", "B", "C"].flatMap { party in ["sell", "keep"].map { party + "/" + $0 } }
        let lanes = ["now", "shift"].map { time in FreightDesk.rotation(burns, pairs).map { (time, $0.0, $0.1) } }
        let order = FreightDesk.interleave(lanes)
        #expect(order.count == 36)
        let keys = order.map { "\($0.0) \($0.1) \($0.2)" }
        #expect(Set(keys).count == 36, "Nothing repeats, nothing is skipped")
        let budget = order.prefix(FreightDesk.mixedQuotesPerJob)
        for time in ["now", "shift"] {
            let here = budget.filter { $0.0 == time }
            #expect(Set(here.map(\.1)) == Set(burns), "\(time): \(here.map(\.1))")
            #expect(Set(here.map { $0.2.hasSuffix("keep") }) == [true, false])
            #expect(Set(here.map { $0.2.prefix(1) }) == ["A", "B", "C"], "\(time): \(here.map(\.2))")
            // Each burn alone meets every party and choice once.
            for burn in burns {
                #expect(Set(order.filter { $0.0 == time && $0.1 == burn }.map(\.2)) == Set(pairs))
            }
        }
        // The old burn-major order for comparison: no Express in 16.
        let old = FreightDesk.interleave(["now", "shift"].map { time in burns.flatMap { burn in pairs.map { (time, burn, $0) } } })
        #expect(!old.prefix(FreightDesk.mixedQuotesPerJob).contains { $0.1 == .express })
    }

    @Test func aStrikeGateKeepsCarryOnPartiesAndDropsCheckedBagsBeforeQuoting() throws {
        var manta = try docked("hull.manta", at: mercury)
        strike(&manta, at: mercury, days: 30)
        #expect(manta.state.passengerBaggageLimit(at: manta.now, catalog: manta.catalog) <= 1)
        let desk = FreightDesk(state: manta.state, catalog: manta.catalog, planner: planner)
        let jobs = desk.jobs
        let job = try #require(jobs.first { $0.offer.lane.id.rawValue == "foundry-manifests" })
        let (offer, order) = try trials(desk, job: job)
        #expect(order.allSatisfy { $0.booking.baggage <= 1 })
        let light = offer.parties.contains { $0.baggage <= 1 && $0.seats <= 8 && $0.canBoard(at: manta.now) }
        #expect(!order.isEmpty == light)
        let plans = desk.mixedLoads(using: [job])
        try checkMixed(plans, on: manta)
        #expect(plans.allSatisfy { ($0.cabin?.baggage ?? 0) <= 1 })
        if light { #expect(!plans.isEmpty) }
    }

    @Test func goodsBoundForASpecialistBayLeaveTheGeneralHoldToLuggage() throws {
        var run = try docked("hull.manta", at: mercury)
        // A Manta variant: a four-unit sealed mail vault and two general units.
        let mail = CommodityID(rawValue: "commodity.mail")
        let vault = ShipHullID(rawValue: "hull.manta-vault")
        let base = try #require(run.catalog.hulls[ShipHullID(rawValue: "hull.manta")])
        run.catalog.hulls[vault] = ShipHullDefinition(
            id: vault, displayName: "Manta Vault", builder: base.builder, tier: base.tier, hold: 6,
            tank: base.tank, bay: CargoBay(mail, capacity: 4), passengerSeats: base.passengerSeats,
            burns: base.burns, dryMass: base.dryMass, driveRating: base.driveRating, coastBias: base.coastBias,
            expressCost: base.expressCost)
        let model = try #require(run.catalog.hulls[vault])
        run.state.player.ownedShips[run.ship] = model.stockShip(id: run.ship, serial: 1)
        run.state.board = .posted(for: run.state, catalog: run.catalog)
        let desk = FreightDesk(state: run.state, catalog: run.catalog, planner: planner)
        let job = try #require(desk.jobs.first { $0.offer.lane.id.rawValue == "foundry-manifests" })
        #expect(job.offer.commodity == mail && job.missing == 4 && job.loadingIssue == nil)
        let general = run.state.passengerBaggageLimit(at: run.now, catalog: run.catalog)
        #expect(general == 2)
        let (_, order) = try trials(desk, job: job)
        // Taking the mail out of the general hold would leave no room even
        // for carry-ons. The vault takes it, and two checked bags still fit.
        #expect(general - job.missing < 0)
        #expect(order.contains { $0.booking.baggage == 2 } && order.contains { $0.booking.baggage == 0 })
        #expect(order.allSatisfy { $0.booking.baggage <= general })
        let plans = desk.mixedLoads(using: [job])
        try checkMixed(plans, on: run)
        #expect(plans.contains { $0.cabin?.baggage == 2 })

        // Three pods already in the vault: one more is loaded. Counting it
        // against the general hold would rank the richest group, with two
        // checked bags, behind a lone carry-on traveler.
        var preloaded = run
        try preloaded.send(.buy(commodity: mail, quantity: 3, station: mercury, ship: preloaded.ship))
        let loadedDesk = FreightDesk(state: preloaded.state, catalog: preloaded.catalog, planner: planner)
        let lastPod = try #require(loadedDesk.jobs.first { $0.offer.lane.id == job.offer.lane.id })
        #expect(lastPod.missing == 1)
        #expect(preloaded.state.passengerBaggageLimit(at: preloaded.now, catalog: preloaded.catalog) == 2)
        let (podOffer, podOrder) = try trials(loadedDesk, job: lastPod)
        let richest = try #require(PassengerDesk(state: preloaded.state, catalog: preloaded.catalog, planner: planner)
            .combinations(for: podOffer, at: preloaded.now).first)
        #expect(richest.baggage == 2 && podOrder.first?.booking == richest)
        let first = loadedDesk.mixedLoads(using: [lastPod], perJob: 1)
        #expect(first.count == 1 && first.first?.cabin == richest)
        try checkMixed(first, on: preloaded)
        // The same hull without the vault puts the mail in the general hold.
        let open = ShipHullID(rawValue: "hull.manta-open")
        run.catalog.hulls[open] = ShipHullDefinition(
            id: open, displayName: "Manta Open", builder: base.builder, tier: base.tier, hold: 6,
            tank: base.tank, passengerSeats: base.passengerSeats, burns: base.burns, dryMass: base.dryMass,
            driveRating: base.driveRating, coastBias: base.coastBias, expressCost: base.expressCost)
        let plain = try #require(run.catalog.hulls[open])
        run.state.player.ownedShips[run.ship] = plain.stockShip(id: run.ship, serial: 1)
        let openDesk = FreightDesk(state: run.state, catalog: run.catalog, planner: planner)
        let openJob = try #require(openDesk.jobs.first { $0.offer.lane.id.rawValue == "foundry-manifests" })
        let (_, openOrder) = try trials(openDesk, job: openJob)
        #expect(!openOrder.isEmpty && openOrder.allSatisfy { $0.booking.baggage <= 2 })
        let openPlans = openDesk.mixedLoads(using: [openJob])
        try checkMixed(openPlans, on: run)
    }
}
