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

    /// Run the clock to `end`, resuming after any finished line.
    mutating func settle(at end: GameTime) throws {
        for _ in 0..<20 where now < end {
            if state.isPaused { try send(.setPaused(false)) }
            try send(.advanceTime(to: end))
        }
        if state.isPaused { try send(.setPaused(false)) }
        #expect(now == end)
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
        // One short line per cause. Exact timing stays in the detail, and
        // nothing promises a date of full pay. A receipt reads as posted.
        let reasons = again.demandReasons(in: game.catalog)
        let water = (game.catalog.commodities[signed.commodity]?.displayName ?? "").lowercased()
        #expect(reasons.map(\.text) == [
            "Vesta still has your \(water) (−\(demand.supplyPercent.magnitude)%)",
            "More haulers on Ceres–Vesta (−\(demand.routePercent.magnitude)%)",
        ])
        #expect(reasons.allSatisfy { $0.text.count <= 48 })
        #expect(reasons[0].detail.contains("one load every 75 days") && reasons[1].detail.contains("every 60 days"))
        #expect(!reasons.contains { ($0.text + $0.detail).contains("full rate") })
        // Two causes: the row names the market, the reasons name each.
        #expect(again.demandTitle == "Market −\(demand.percent.magnitude)%")
        let receipt = again.demandReasons(in: game.catalog, settled: true)
        #expect(receipt.allSatisfy { $0.text.contains("when posted") && !$0.detail.contains("every") })

        // Untouched buyers on another route keep their rate.
        for offer in game.offers(to: mars) {
            #expect(offer.demand?.supplyPercent ?? 0 == 0 && offer.demand?.routePercent ?? 0 == 0)
        }

        // Pressure wears off with time at the dock and the next postings
        // return to the catalog rate, less any seasonal change.
        let recovery = max(rules.supplyLimit * rules.supplyRecoveryDays, rules.routeLimit * rules.routeRecoveryDays)
        try game.send(.advanceTime(to: game.now.addingDays(recovery + 91)))
        #expect(game.state.recentSupply(to: vesta, of: signed.commodity, catalog: game.catalog) == 0)
        for offer in game.offers(to: vesta) {
            #expect(offer.demand?.supplyPercent ?? 0 == 0 && offer.demand?.routePercent ?? 0 == 0)
            #expect(offer.demand.map { $0.percent == $0.seasonPercent } ?? true)
        }
    }

    @Test func aCappedDiscountSaysExactlyWhatTheBuyerPays() throws {
        let game = try OrderTestRun.cleared(.courier)
        let rules = try #require(game.catalog.freightDemand)
        let lane = try #require(game.catalog.freightLanes.first { $0.origin == ceres && $0.destination == vesta && !$0.isSpecialist })
        let capped = FreightDemand(edition: rules.edition, percent: rules.lowestPercent, supplyMilli: 4_000,
                                   supplyPercent: -40, routeMilli: 5_000, routePercent: -40, season: nil,
                                   seasonPercent: 0, seasonEnds: nil)
        let offer = try #require(FreightOffer(lane: lane, time: game.now, demand: capped))
        let reasons = offer.demandReasons(in: game.catalog)
        let paid = lane.payment + offer.demandAdjustment
        #expect(offer.marketBasePay == lane.payment)
        #expect(reasons.last?.text == "Maximum discount \(-rules.lowestPercent)% · \(paid.formatted()) of \(lane.payment.formatted()) cr catalog base")
        #expect(reasons.last?.detail.contains("Trade premiums, bonuses and guest fares are added separately") == true)
        let receipt = offer.demandReasons(in: game.catalog, settled: true)
        #expect(receipt.last?.detail.contains("were added separately") == true)
        #expect(offer.demandTitle == "Market −\(-rules.lowestPercent)%")
    }

    @Test func oneCauseKeepsItsNameAndSeveralReadAsTheMarket() throws {
        let game = try OrderTestRun.cleared(.courier)
        let rules = try #require(game.catalog.freightDemand)
        let lane = try #require(game.catalog.freightLanes.first { $0.origin == ceres && $0.destination == vesta && !$0.isSpecialist })
        let ends = game.now.addingDays(90)
        typealias Case = (percent: Int, supply: Int, route: Int, season: FreightDemand.Season?, seasonal: Int, title: String)
        let cases: [Case] = [
            (-10, -10, 0, nil, 0, "Buyer stocked −10%"),
            (-8, 0, -8, nil, 0, "Busy route −8%"),
            (-12, 0, 0, .rivalCarriers, -12, "Rival convoy −12%"),
            (25, 0, 0, .carrierShortage, 25, "Carrier shortage +25%"),
            // One cause past the floor keeps its name; the cap is a reason line.
            (rules.lowestPercent, -40, 0, nil, 0, "Buyer stocked −\(-rules.lowestPercent)%"),
            // The field case: stocked water and a busy route.
            (-12, -7, -5, nil, 0, "Market −12%"),
            // Opposing causes: a shortage outweighs a busy route.
            (17, 0, -8, .carrierShortage, 25, "Market +17%"),
            (15, -10, 0, .carrierShortage, 25, "Market +15%"),
            (-30, -10, -8, .rivalCarriers, -12, "Market −30%"),
            (rules.lowestPercent, -40, -40, nil, 0, "Market −\(-rules.lowestPercent)%"),
        ]
        for item in cases {
            let demand = FreightDemand(
                edition: rules.edition, percent: item.percent,
                supplyMilli: item.supply == 0 ? 0 : 1_000, supplyPercent: item.supply,
                routeMilli: item.route == 0 ? 0 : 1_000, routePercent: item.route,
                season: item.season, seasonPercent: item.seasonal, seasonEnds: item.season == nil ? nil : ends
            )
            try #require(demand.isWellFormed, "\(item)")
            let offer = try #require(FreightOffer(lane: lane, time: game.now, demand: demand))
            #expect(offer.demandTitle == item.title)
            // Each cause keeps its own line and share; a capped total adds
            // the maximum line. Board and receipt explain the same causes.
            let causes = [item.supply, item.route, item.seasonal].filter { $0 != 0 }
            let capped = causes.reduce(0, +) != item.percent
            for settled in [false, true] {
                let reasons = offer.demandReasons(in: game.catalog, settled: settled)
                #expect(reasons.map(\.percent) == causes + (capped ? [item.percent] : []), "\(item.title)")
                #expect(reasons.allSatisfy { !$0.detail.isEmpty })
            }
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
        var forgeries = 0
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
            guard let target = posted.firstIndex(where: { $0.demand?.season != .carrierShortage }),
                  let honest = posted.first(where: { $0.demand?.season == .carrierShortage }) else { continue }
            forgeries += 1
            let truth = honest.demand!
            for (index, offer, edition, percent, ends) in [
                (target, posted[target], rules.edition, rules.shortagePercent, game.now.addingDays(1)),
                (target, posted[target], rules.edition, rules.shortagePercent, truth.seasonEnds!),
                (posted.firstIndex(of: honest)!, honest, rules.edition, rules.highestPercent, truth.seasonEnds!),
                (posted.firstIndex(of: honest)!, honest, rules.edition + 1, truth.percent, truth.seasonEnds!),
            ] {
                let forged = FreightDemand(edition: edition, percent: percent, supplyMilli: 0, supplyPercent: 0,
                                           routeMilli: 0, routePercent: 0, season: .carrierShortage,
                                           seasonPercent: percent, seasonEnds: ends)
                let fake = try #require(FreightOffer(lane: offer.originalLane, time: offer.postedAt,
                                                     premiums: offer.premiums, demand: forged))
                #expect(fake.hasConsistentTerms)
                var edited = game.state
                edited.board.offers[index] = fake
                #expect(throws: CommandRejection.self) { try edited.restored(in: game.catalog) }
            }
        }
        #expect(Set(outcomes.values).count > 1, "Different worlds rotate different buyers")
        #expect(forgeries >= 2, "Most worlds post a shortage in that season")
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
        func terms(edition: Int = demand.edition, percent: Int = demand.percent, supplyMilli: Int = demand.supplyMilli,
                   supplyPercent: Int = demand.supplyPercent, routeMilli: Int = demand.routeMilli,
                   routePercent: Int = demand.routePercent, season: FreightDemand.Season? = nil,
                   seasonPercent: Int = 0, seasonEnds: GameTime? = nil) -> FreightDemand {
            FreightDemand(edition: edition, percent: percent, supplyMilli: supplyMilli, supplyPercent: supplyPercent,
                          routeMilli: routeMilli, routePercent: routePercent, season: season,
                          seasonPercent: seasonPercent, seasonEnds: seasonEnds)
        }
        // Every part is bounded before any sum, whatever the edition.
        for bad in [
            terms(percent: -95), terms(edition: 0), terms(supplyPercent: .min), terms(routePercent: .min),
            terms(percent: -40, supplyPercent: -200, routePercent: .min + 1), terms(supplyMilli: .max),
            terms(routeMilli: -1), terms(season: .carrierShortage, seasonPercent: .max, seasonEnds: game.now),
            terms(percent: 30, supplyMilli: 0, supplyPercent: 0, routeMilli: 0, routePercent: 0,
                  season: .carrierShortage, seasonPercent: 30),
        ] {
            #expect(!bad.isWellFormed)
            #expect(FreightOffer(lane: offer.originalLane, time: offer.postedAt, demand: bad) == nil)
        }
        let registry = try #require(game.catalog.registry)
        let commission = try #require(registry.commissions.first)
        #expect(FreightOffer(lane: commission.lanes[0], time: game.now, commission: commission.id, demand: demand) == nil)

        // A save that edits the posted rate no longer loads.
        var edited = game
        let index = try #require(edited.state.board.offers.firstIndex(of: offer))
        let doubled = terms(percent: demand.percent * 2, supplyPercent: demand.supplyPercent * 2,
                            routePercent: demand.routePercent * 2)
        let extreme = terms(supplyPercent: .min)
        for edit in [doubled, extreme] {
            var data = try JSONSerialization.jsonObject(with: JSONEncoder().encode(game.state)) as! [String: Any]
            var board = data["board"] as! [String: Any]
            var offers = board["offers"] as! [[String: Any]]
            offers[index]["demand"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edit))
            board["offers"] = offers
            data["board"] = board
            edited.state = try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: data))
            #expect(throws: CommandRejection.self) { try edited.state.restored(in: edited.catalog) }
        }
        // A receipt is shown as saved. Malformed terms explain nothing and
        // never trap.
        var receipt = try JSONSerialization.jsonObject(with: JSONEncoder().encode(offer)) as! [String: Any]
        receipt["demand"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            terms(supplyMilli: .max, supplyPercent: -1, routeMilli: .max)))
        let shown = try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: receipt))
        #expect(shown.demandReasons(in: game.catalog, settled: true).isEmpty)
        #expect(shown.demandTitle == nil)
        #expect(shown.demand?.recentShipments == FreightDemandRules.recordLimit / 1_000)

        #expect(throws: CommandRejection.self) {
            var future = game.state
            future.currentTime = game.state.freightHistory!.buyers[0].asOf.addingDays(-1)
            try future.checkFreightHistory()
        }

        var rules = try #require(game.catalog.freightDemand)
        rules.rivalPermille = 800
        rules.shortagePermille = 300
        #expect(throws: CommandRejection.self) { try rules.validate() }
        for edit in [\FreightDemandRules.supplyRecoveryDays, \.routeRecoveryDays, \.seasonDays, \.edition] {
            var zero = try #require(game.catalog.freightDemand)
            zero[keyPath: edit] = 0
            #expect(throws: CommandRejection.self) { try zero.validate() }
        }
        // Editions must be unique and in order.
        var catalog = game.catalog
        catalog.earlierFreightDemand = [try #require(catalog.freightDemand)]
        #expect(throws: CommandRejection.self) { try catalog.validateFreightDemand() }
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
            #expect(earned > 0 && earned * 20 > reference * 13, "\(origin) keeps about two thirds or more of the old circuit income: \(earned) of \(reference)")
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
    @Test func namedChartersAndExclusiveModelWorkKeepTheirAuthoredTerms() throws {
        let catalog = GameContent.newCareer.catalog
        let charters = catalog.freightLanes.filter(\.isCharter)
        #expect(charters.contains { $0.passenger != nil })
        for lane in charters { #expect(!catalog.takesMarketRate(lane)) }
        #expect(catalog.freightLanes.contains { catalog.takesMarketRate($0) })

        // After public deliveries and well into later seasons, a charter
        // still posts its authored pay, and delivering one adds no history.
        var game = try OrderTestRun.cleared(.courier, seed: 31)
        _ = try game.fly(game.line(trips: 12))
        try game.settle(at: game.now.addingDays(181))
        let posted = game.state.board.offers.filter(\.lane.isCharter)
        #expect(!posted.isEmpty)
        for offer in posted {
            #expect(offer.demand == nil)
            #expect(offer.lane.payment == offer.originalLane.payment + offer.rateBonus)
            var delivered = game.state
            delivered.recordPublicDeliveries([offer], catalog: game.catalog)
            #expect(delivered.freightHistory == game.state.freightHistory)
        }
    }

    @Test func aRebalanceKeepsTermsPricedByAnEarlierEdition() throws {
        var game = try OrderTestRun.cleared(.courier)
        _ = try game.fly(game.line(trips: 2, to: vesta))
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false,
                               profiles: [.economy], destinations: [vesta])
        let jobs = desk.jobs.filter { $0.offer.demand != nil && $0.best?.affordable == true }
        guard let plan = jobs.first?.best else {
            Issue.record("No adjusted job to sign")
            return
        }
        try game.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        let terms = try #require(flight.manifest.contract)
        let first = try #require(game.catalog.freightDemand)
        var next = first
        next.edition += 1
        next.supplyPercent = 20
        next.shortagePercent = 5
        next.seasonDays = 45
        next.rivalPermille = 0
        next.lowestPercent = -10
        // Lower limits than the history edition 1 recorded.
        next.supplyLimit = 1
        next.routeLimit = 1

        // The signed load and the unsigned board keep edition 1 terms.
        var rebalanced = game
        rebalanced.catalog.freightDemand = next
        rebalanced.catalog.earlierFreightDemand = [first]
        try rebalanced.catalog.validateFreightDemand()
        let loaded = try rebalanced.sleep(0).state
        #expect(loaded.activeJourney?.manifest.contract == terms)
        #expect(loaded.board == game.state.board)
        // Arrive while the history edition 1 recorded is still recent.
        let arrived = try rebalanced.sleep(flight.arrivesAt.elapsedSeconds - game.now.elapsedSeconds + 3_600).state
        let receipt = try #require(arrived.ledger.voyages.first { $0.id == flight.id })
        #expect(receipt.deliveryPayment == terms.payout(at: flight.arrivesAt))
        // Later postings use the new edition.
        #expect(arrived.board.postedAt! > game.now)
        #expect(arrived.board.offers.compactMap(\.demand).allSatisfy { $0.edition == next.edition })
        #expect(arrived.board.offers.contains { $0.demand != nil })
        // Edition 2 keeps only the work it prices, so its board reloads.
        var again = rebalanced
        again.state = arrived
        // Work edition 1 recorded past edition 2's limits prices and
        // checks under edition 2.
        try Self.pricesPastLowerLimits(game.state, catalog: rebalanced.catalog,
                                       route: FreightHistory.route(flight.origin, flight.destination))
        #expect(try again.sleep(0).state.board == arrived.board)

        // An edition a release has used can never be dropped.
        var dropped = game
        dropped.catalog.freightDemand = next
        #expect(throws: (any Error).self) { try dropped.sleep(0) }
    }

    static func pricesPastLowerLimits(_ state: GameState, catalog: GameCatalog, route: String) throws {
        let rules = try #require(catalog.freightDemand)
        #expect(state.freightHistory!.route(route, at: state.currentTime, rules: rules) > rules.routeLimit * 1_000)
        var priced = 0
        for lane in catalog.freightLanes {
            guard let terms = state.freightDemand(for: lane, catalog: catalog) else { continue }
            #expect(terms.supplyMilli <= rules.supplyLimit * 1_000 && terms.routeMilli <= rules.routeLimit * 1_000)
            let posting = try #require(FreightOffer(lane: lane, time: state.currentTime, demand: terms))
            #expect(state.checkMarketTerms(posting, catalog: catalog))
            if FreightHistory.route(lane.origin, lane.destination) == route { priced += 1 }
        }
        #expect(priced > 0)
    }

    @Test func aWithdrawnOrChangedPublicLaneStillLoads() throws {
        var game = try OrderTestRun.cleared(.courier)
        _ = try game.fly(game.line(trips: 2, to: vesta))
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false,
                               profiles: [.economy], destinations: [vesta])
        guard let plan = desk.jobs.first(where: { $0.offer.demand != nil && $0.best?.affordable == true })?.best else {
            Issue.record("No adjusted job to sign")
            return
        }
        let unsigned = game
        try game.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        let terms = try #require(flight.manifest.contract)
        #expect(game.catalog.freightLanes.contains { $0.id == terms.lane.id })

        // A release that withdraws the buyer still honours the load in flight.
        var withdrawn = game
        withdrawn.catalog.freightLanes.removeAll { $0.id == terms.lane.id }
        let loaded = try withdrawn.sleep(0).state
        #expect(loaded.activeJourney?.manifest.contract == terms)
        let arrived = try withdrawn.sleep(60 * 60 * 24 * 365).state
        #expect(arrived.ledger.voyages.first { $0.id == flight.id }?.deliveryPayment == terms.payout(at: flight.arrivesAt))

        // A release that makes an adjusted posting specialist work drops its
        // market terms, and the board it saves loads again.
        let posted = try #require(unsigned.state.board.offers.first { $0.demand != nil && !$0.lane.isSpecialist })
        var changed = unsigned
        let index = try #require(changed.catalog.freightLanes.firstIndex { $0.id == posted.lane.id })
        let old = changed.catalog.freightLanes[index]
        changed.catalog.freightLanes[index] = FreightLane(
            old.name, id: old.id, from: old.origin, to: old.destination, cargo: old.commodity, quantity: old.quantity,
            reserve: old.reserve, payment: old.payment, days: old.days, earlyDays: old.earlyDays, earlyBonus: old.earlyBonus,
            priorityDays: old.priorityDays, priorityBonus: old.priorityBonus, requires: [.secureMail])
        let restored = try changed.sleep(0).state
        let kept = try #require(restored.board.offers.first { $0.lane.id == posted.lane.id })
        #expect(kept.lane.isSpecialist)
        var reloaded = changed
        reloaded.state = restored
        #expect(try reloaded.sleep(0).state.board == restored.board)
    }

    /// Market rates change what a line earns, never what it may carry. A
    /// freight-only line approved before a rebalance stays freight-only,
    /// carries each signed load whole and is paid its signed terms.
    @Test func anApprovedFreightLineKeepsItsClausesAcrossARebalance() throws {
        var game = try OrderTestRun.cleared(.courier)
        var approved = game.line(trips: 6, to: vesta)
        approved.work = .freight
        try game.send(.schedule(.standing(approved), ship: game.ship))
        var flights: [ActiveJourney] = []
        var rebalanced = false
        while game.state.orders.active != nil {
            if flights.count == 3, !rebalanced {
                // Reload mid-line under a new edition.
                var next = try #require(game.catalog.freightDemand)
                next.edition += 1
                next.lowestPercent = -20
                next.routePercent = 4
                game.catalog.earlierFreightDemand = [try #require(game.catalog.freightDemand)]
                game.catalog.freightDemand = next
                game.state = try game.sleep(0).state
                rebalanced = true
                #expect(game.state.orders.active?.instruction == .standing(approved))
            }
            if let flight = game.state.activeJourney {
                flights.append(flight)
                try game.send(.advanceTime(to: flight.arrivesAt))
            } else {
                try game.send(.advanceTime(to: #require(game.state.orders.active?.retryDeparture)))
            }
            #expect(flights.count <= approved.trips)
        }
        #expect(rebalanced && flights.count == approved.trips)
        for flight in flights {
            let contract = try #require(flight.manifest.contract, "A freight line carries only signed freight")
            #expect(flight.manifest.passengers == nil && flight.manifest.quantity == contract.quantity)
            #expect([flight.origin, flight.destination].sorted { $0.rawValue < $1.rawValue } == [ceres, vesta])
            let receipt = try #require(game.state.ledger.voyages.first { $0.id == flight.id })
            #expect(receipt.deliveryPayment == contract.payout(at: flight.arrivesAt))
        }
        #expect(flights.contains { $0.manifest.contract?.demand != nil })
    }

    @Test func floodingABuyerOrRouteCountsOnlyTheLimitAndRecoversInBoundedTime() throws {
        let rules = try #require(GameContent.newCareer.catalog.freightDemand)
        var history = FreightHistory()
        let start = GameTime(elapsedSeconds: 86_400)
        for day in 0..<12 {
            history.record(buyers: ["port|good"], routes: ["a|b"], at: start.addingDays(day), rules: rules)
        }
        let last = start.addingDays(11)
        #expect(history.buyer("port|good", at: last, rules: rules) == rules.supplyLimit * 1_000)
        #expect(history.route("a|b", at: last, rules: rules) == rules.routeLimit * 1_000)
        let buyerClear = last.addingDays(rules.supplyLimit * rules.supplyRecoveryDays)
        let routeClear = last.addingDays(rules.routeLimit * rules.routeRecoveryDays)
        #expect(history.buyer("port|good", at: buyerClear, rules: rules) == 0)
        #expect(history.route("a|b", at: routeClear, rules: rules) == 0)
        #expect(history.buyer("port|good", at: buyerClear.addingDays(-1), rules: rules) > 0)
        try history.check(at: last)
    }

    @Test func uninterruptedReloadedPausedAndOfflineLinesAgree() throws {
        let start = try OrderTestRun.cleared(.beltRat, seed: 104)
        let line = start.line(trips: 10)
        var straight = start
        _ = try straight.fly(line)
        let end = straight.now.addingDays(30)
        try straight.settle(at: end)

        // Saved and reloaded at every stop.
        var reloaded = start
        try reloaded.send(.schedule(.standing(line), ship: reloaded.ship))
        while reloaded.state.orders.active != nil {
            let next = try #require(reloaded.state.activeJourney?.arrivesAt ?? reloaded.state.orders.active?.retryDeparture)
            try reloaded.send(.advanceTime(to: next))
            reloaded.state = try reloaded.sleep(0).state
        }
        try reloaded.settle(at: end)

        // Paused in flight, away while paused, then one long catch-up.
        var paused = start
        try paused.send(.schedule(.standing(line), ship: paused.ship))
        let first = try #require(paused.state.activeJourney)
        try paused.send(.advanceTime(to: first.arrivesAt.addingDays(-1)))
        try paused.send(.setPaused(true))
        paused.state = try paused.sleep(60 * 60 * 24 * 30).state
        try paused.settle(at: end)

        // Entirely away, then back at the dock.
        var offline = start
        try offline.send(.schedule(.standing(line), ship: offline.ship))
        offline.state = try offline.sleep(end.elapsedSeconds - offline.now.elapsedSeconds).state
        try offline.settle(at: end)

        #expect(straight.state.freightHistory != nil)
        for (name, other) in [("reloaded", reloaded), ("paused", paused), ("offline", offline)] {
            #expect(other.state.freightHistory == straight.state.freightHistory, "\(name)")
            #expect(other.state.board == straight.state.board, "\(name)")
            #expect(other.state.ledger == straight.state.ledger, "\(name)")
            #expect(other.state.player.credits == straight.state.player.credits, "\(name)")
        }
    }
}
