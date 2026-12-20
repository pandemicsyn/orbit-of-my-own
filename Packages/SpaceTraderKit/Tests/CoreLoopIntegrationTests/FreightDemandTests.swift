import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private extension OrderTestRun {
    /// A signed captain at Ceres with the opening cargo sold, as the
    /// standing desk requires an empty hold.
    static func cleared(_ origin: CaptainOrigin, seed: UInt64 = 31) throws -> OrderTestRun {
        var game = try OrderTestRun(origin: origin, seed: seed)
        let port = try #require(game.state.player.currentStation)
        for (item, quantity) in game.state.player.boardedShip?.cargo.sorted(by: { $0.key.rawValue < $1.key.rawValue }) ?? [] {
            try game.send(.sell(commodity: item, quantity: quantity, station: port, ship: game.ship))
        }
        return game
    }

    /// The desk's draft for this balance, open or limited to two ports.
    func line(trips: Int, priority: TradePriority = .balanced, to other: StationID? = nil) -> StandingOrders {
        let credits = state.player.credits
        return StandingOrders(home: state.player.currentStation!, otherPort: other, work: .mixed, priority: priority,
                              trips: trips, maximumSpend: max(500, credits - credits / 4),
                              cashReserve: min(5_000, credits / 5), fuelReserve: 2, minimumNet: 50)
    }

    /// Fly the approved line through ordinary clock commands. Returns every
    /// departure in order.
    mutating func fly(_ line: StandingOrders) throws -> [ActiveJourney] {
        try send(.schedule(.standing(line), ship: ship))
        var flights: [ActiveJourney] = []
        while state.orders.active != nil {
            if let flight = state.activeJourney {
                flights.append(flight)
                try send(.advanceTime(to: flight.arrivesAt))
            } else {
                try send(.advanceTime(to: #require(state.orders.active?.retryDeparture)))
            }
            #expect(flights.count <= line.trips)
        }
        // A finished line pauses for review. Resume the dock clock.
        if state.isPaused { try send(.setPaused(false)) }
        return flights
    }

    func offers(to port: StationID) -> [FreightOffer] {
        state.board.offers.filter { $0.destination == port && $0.commission == nil && $0.eventID == nil }
    }
}

struct FreightDemandTests {
    @Test func deliveriesLowerTheNextPostingForThatBuyerAndRouteThenWearOff() throws {
        var game = try OrderTestRun.cleared(.courier)
        let fresh = game.offers(to: vesta)
        #expect(!fresh.isEmpty)
        #expect(fresh.allSatisfy { $0.demand == nil && $0.demandAdjustment == 0 }, "The opening season is calm")
        let flights = try game.fly(game.line(trips: 2, to: vesta))
        #expect(flights.map(\.destination) == [vesta, ceres])
        let signed = try #require(flights.first?.manifest.contract)
        #expect(game.state.player.currentStation == ceres)

        let rules = try #require(game.catalog.freightDemand)
        let history = try #require(game.state.freightHistory)
        #expect(history.route(FreightHistory.route(ceres, vesta), at: game.now, rules: rules) > 1_000)
        #expect(game.state.recentSupply(to: vesta, of: signed.commodity, catalog: game.catalog) > 0)

        // The same buyer and the same route both post below catalog rate.
        let again = try #require(game.offers(to: vesta).first { $0.lane.id == signed.lane.id })
        let demand = try #require(again.demand)
        #expect(demand.routePercent < 0 && demand.supplyPercent < 0)
        #expect(demand.recentShipments == 1 && demand.recentRuns == 2)
        #expect(again.demandAdjustment < 0)
        #expect(again.lane.payment == again.originalLane.payment + again.rateBonus + again.demandAdjustment)
        #expect(again.hasConsistentTerms)
        let notes = again.demandNotes(in: game.catalog)
        #expect(notes.contains { $0.contains("Vesta") && $0.contains("from you") })
        #expect(notes.contains { $0.hasPrefix("Rival haulers") })
        #expect(notes.last?.hasPrefix("Back to the full rate") == true)

        // Untouched buyers on another route keep their rate.
        for offer in game.offers(to: mars) {
            #expect(offer.demand?.supplyPercent ?? 0 == 0 && offer.demand?.routePercent ?? 0 == 0)
        }

        // Pressure wears off with time at the dock and the next postings
        // return to the catalog rate, less any seasonal change.
        let recovered = try #require(demand.recoveredBy)
        try game.send(.advanceTime(to: recovered.addingDays(91)))
        #expect(game.state.recentSupply(to: vesta, of: signed.commodity, catalog: game.catalog) == 0)
        for offer in game.offers(to: vesta) {
            #expect(offer.demand?.supplyPercent ?? 0 == 0 && offer.demand?.routePercent ?? 0 == 0)
            #expect(offer.demand.map { $0.percent == $0.seasonPercent } ?? true)
        }
    }

    @Test func signedTermsKeepTheirPostedRateThroughReloadAndArrival() throws {
        var game = try OrderTestRun.cleared(.courier)
        _ = try game.fly(game.line(trips: 2, to: vesta))
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false,
                               profiles: [.economy], destinations: [vesta])
        let jobs = desk.jobs.filter { $0.offer.demand != nil && $0.best?.affordable == true }
        #expect(!jobs.isEmpty)
        guard let job = jobs.first, let plan = job.best else { return }
        try game.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        let terms = try #require(flight.manifest.contract)
        #expect(terms.demand == job.offer.demand)

        // A checkpoint mid-flight keeps the posted adjustment exactly.
        let reloaded = try game.sleep(0).state
        #expect(reloaded.activeJourney?.manifest.contract == terms)
        let arrived = try game.sleep(60 * 60 * 24 * 365)
        let receipt = try #require(arrived.state.ledger.voyages.first { $0.id == flight.id })
        #expect(receipt.deliveryPayment == terms.payout(at: flight.arrivesAt))
        #expect(receipt.manifest.contract?.demandAdjustment == terms.demandAdjustment)
    }

    @Test func offlineArrivalsRecordTheSameHistoryAsTheForeground() throws {
        var foreground = try OrderTestRun.cleared(.dockworker, seed: 17)
        let line = foreground.line(trips: 8, priority: .daily)
        var offline = foreground
        _ = try foreground.fly(line)
        try offline.send(.schedule(.standing(line), ship: offline.ship))
        let away = try offline.sleep(60 * 60 * 24 * 60).state
        #expect(away.orders.active == nil)
        #expect(away.freightHistory == foreground.state.freightHistory)
        #expect(away.player.credits == foreground.state.player.credits)
        #expect(away.board == foreground.state.board)
        #expect(away.ledger == foreground.state.ledger)
    }

    @Test func seasonsFollowTheWorldSeedAndSpareSpecialistsFromRivals() throws {
        var outcomes: [UInt64: [String]] = [:]
        for seed: UInt64 in [1, 17, 31, 104] {
            var game = try OrderTestRun.cleared(.dockworker, seed: seed)
            #expect(game.state.board.offers.allSatisfy { $0.demand == nil })
            let rules = try #require(game.catalog.freightDemand)
            // Docked boards refresh every 90 days. Wait for one inside a
            // later season than the opening one.
            let issued = try #require(game.state.captain?.issued)
            try game.send(.advanceTime(to: issued.addingDays(2 * 90 + 1)))
            let postedAt = try #require(game.state.board.postedAt)
            let season = (postedAt.elapsedSeconds - issued.elapsedSeconds) / (Int64(rules.seasonDays) * 86_400)
            #expect(season >= 1)
            let posted = game.state.board.offers
            outcomes[seed] = posted.map { "\($0.lane.id.rawValue):\($0.demand?.season?.rawValue ?? "-")" }.sorted()
            for offer in posted {
                if offer.lane.isSpecialist { #expect(offer.demand?.season != .rivalCarriers) }
                guard let demand = offer.demand else { continue }
                #expect(demand.supplyPercent == 0 && demand.routePercent == 0)
                #expect(demand.seasonEnds == issued.addingDays(Int(season + 1) * rules.seasonDays))
            }
            // Replaying the same world draws the same seasons.
            var replay = try OrderTestRun.cleared(.dockworker, seed: seed)
            try replay.send(.advanceTime(to: game.now))
            #expect(replay.state.board == game.state.board)
            // A drawn shortage reloads. A consistent but invented one, or a
            // stretched real one, is refused like any forged rate.
            _ = try game.state.restored(in: game.catalog)
            let target = try #require(posted.firstIndex { $0.demand?.season != .carrierShortage })
            let honest = try #require(posted.first { $0.demand?.season == .carrierShortage })
            for (index, offer, percent, ends) in [
                (target, posted[target], rules.shortagePercent, game.now.addingDays(1)),
                (target, posted[target], rules.shortagePercent, honest.demand!.seasonEnds!),
                (posted.firstIndex(of: honest)!, honest, rules.highestPercent + 10, honest.demand!.seasonEnds!),
            ] {
                let forged = FreightDemand(percent: percent, supplyMilli: 0, supplyPercent: 0, routeMilli: 0, routePercent: 0,
                                           season: .carrierShortage, seasonPercent: percent, seasonEnds: ends, recoveredBy: nil)
                let fake = try #require(FreightOffer(lane: offer.originalLane, time: offer.postedAt,
                                                     premiums: offer.premiums, demand: forged))
                #expect(fake.hasConsistentTerms)
                var edited = game.state
                edited.board.offers[index] = fake
                #expect(throws: CommandRejection.self) { try edited.restored(in: game.catalog) }
            }
        }
        #expect(Set(outcomes.values).count > 1, "Different worlds rotate different buyers")
        // Pinned against an independent SplitMix64 and FNV-1a calculation.
        #expect(GameState.seasonRoll(seed: 0, key: "", season: 0) == 0x08035F29ACC108B3)
        #expect(GameState.seasonRoll(seed: 31, key: "station.vesta-quiet-works|commodity.water", season: 1)
            == 0xC48238A330781009)
    }

    @Test func privateWireWorksAndPlantContractsKeepAuthoredTerms() throws {
        let catalog = GameContent.newCareer.catalog
        let registry = try #require(catalog.registry)
        for lane in registry.commissions.flatMap(\.lanes) where !catalog.freightLanes.contains(where: { $0.id == lane.id }) {
            #expect(!catalog.takesMarketRate(lane))
        }
        for site in catalog.projects.values { #expect(!catalog.takesMarketRate(site.export)) }
        for plan in catalog.settlements.values { #expect(!catalog.takesMarketRate(plan.construction)) }
        // Wire calls are funded by their event, never by a standing lane.
        for order in catalog.stories.flatMap(\.orders) { #expect(!catalog.freightLanes.contains { $0.id == order.id }) }

        // A long open run never adjusts a reserved or funded posting.
        var game = try OrderTestRun.cleared(.corporate)
        _ = try game.fly(game.line(trips: 12, priority: .perTrip))
        for offer in game.state.board.offers where offer.commission != nil || offer.eventID != nil {
            #expect(offer.demand == nil)
        }
    }

    @Test func malformedTermsAndRulesAreRefused() throws {
        var game = try OrderTestRun.cleared(.courier)
        _ = try game.fly(game.line(trips: 2, to: vesta))
        let offer = try #require(game.offers(to: vesta).first { $0.demand != nil })
        let demand = try #require(offer.demand)
        let tampered = FreightDemand(percent: -95, supplyMilli: demand.supplyMilli, supplyPercent: demand.supplyPercent,
                                     routeMilli: demand.routeMilli, routePercent: demand.routePercent, season: nil,
                                     seasonPercent: 0, seasonEnds: nil, recoveredBy: demand.recoveredBy)
        #expect(FreightOffer(lane: offer.originalLane, time: offer.postedAt, demand: tampered) == nil)
        let inflated = FreightDemand(percent: 30, supplyMilli: 0, supplyPercent: 0, routeMilli: 0, routePercent: 0,
                                     season: .carrierShortage, seasonPercent: 30, seasonEnds: nil, recoveredBy: nil)
        #expect(FreightOffer(lane: offer.originalLane, time: offer.postedAt, demand: inflated) == nil)
        let registry = try #require(game.catalog.registry)
        let commission = try #require(registry.commissions.first)
        #expect(FreightOffer(lane: commission.lanes[0], time: game.now, commission: commission.id, demand: demand) == nil)

        // A save that edits the posted rate no longer loads.
        var edited = game
        let index = try #require(edited.state.board.offers.firstIndex(of: offer))
        let doubled = FreightDemand(percent: demand.percent * 2, supplyMilli: demand.supplyMilli,
                                    supplyPercent: demand.supplyPercent * 2, routeMilli: demand.routeMilli,
                                    routePercent: demand.routePercent * 2, season: nil, seasonPercent: 0,
                                    seasonEnds: nil, recoveredBy: demand.recoveredBy)
        var data = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edited.state)) as! [String: Any]
        var board = data["board"] as! [String: Any]
        var offers = board["offers"] as! [[String: Any]]
        offers[index]["demand"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(doubled))
        board["offers"] = offers
        data["board"] = board
        edited.state = try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: data))
        #expect(throws: CommandRejection.self) { try edited.state.restored(in: edited.catalog) }
        #expect(throws: CommandRejection.self) {
            var future = game.state
            future.currentTime = game.state.freightHistory!.buyers[0].asOf.addingDays(-1)
            try future.checkFreightHistory()
        }

        var rules = try #require(game.catalog.freightDemand)
        rules.rivalPermille = 800
        rules.shortagePermille = 300
        #expect(throws: CommandRejection.self) { try rules.validate() }
    }

    @Test func aCareerSavedBeforeMarketRatesKeepsItsBoardUntilTheNextPosting() throws {
        var legacy = try OrderTestRun.cleared(.dockworker)
        legacy.catalog.freightDemand = nil
        _ = try legacy.fly(legacy.line(trips: 4, priority: .daily))
        #expect(legacy.state.freightHistory == nil)
        #expect(legacy.state.board.offers.allSatisfy { $0.demand == nil })

        var current = legacy
        current.catalog = GameContent.newCareer.catalog
        let loaded = try current.sleep(0).state
        #expect(loaded.board == legacy.state.board)
        #expect(loaded.freightHistory == nil)
        // The next posting applies current terms. No earlier work counts.
        current.state = loaded
        try current.send(.advanceTime(to: current.now.addingDays(91)))
        #expect(current.state.board.offers.allSatisfy { ($0.demand?.supplyPercent ?? 0) == 0 && ($0.demand?.routePercent ?? 0) == 0 })
    }

    @Test func theStarterCircuitStaysDependableOnAnExplicitLine() throws {
        for origin in [CaptainOrigin.courier, .dockworker, .offWatch] {
            var market = try OrderTestRun.cleared(origin)
            var catalogRate = market
            catalogRate.catalog.freightDemand = nil
            let line = market.line(trips: 12, priority: .daily, to: vesta)
            let start = market.state.player.credits
            let flights = try market.fly(line)
            _ = try catalogRate.fly(line)
            #expect(flights.count == 12, "\(origin) completes every leg")
            #expect(Set(flights.map(\.destination)) == [ceres, vesta])
            let report = try #require(market.state.orders.standing)
            #expect(report.end?.kind == .arrived)
            let earned = market.state.player.credits - start
            let reference = catalogRate.state.player.credits - start
            #expect(earned > 0 && earned * 2 > reference, "\(origin) keeps at least half the old circuit income")
            #expect(earned < reference)
        }
    }

    @Test func openRoutingNowLeavesTheStarterCircuit() throws {
        for origin in [CaptainOrigin.courier, .beltRat] {
            var market = try OrderTestRun.cleared(origin, seed: 31)
            var catalogRate = market
            catalogRate.catalog.freightDemand = nil
            let line = market.line(trips: 12)
            let ports = Set(try market.fly(line).flatMap { [$0.origin, $0.destination] })
            let before = Set(try catalogRate.fly(line).flatMap { [$0.origin, $0.destination] })
            #expect(before == [ceres, vesta])
            #expect(ports.count >= 3, "\(origin) found a reason to fly elsewhere")
        }
    }
}
