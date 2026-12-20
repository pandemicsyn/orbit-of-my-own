import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let ore = CommodityID(rawValue: "commodity.ore")
private let machinery = CommodityID(rawValue: "commodity.machinery")
private let day = CoreLoopCommandHandler.gameDaySeconds

private func family(_ data: Data? = nil, seed: UInt64 = 31) throws -> OrderTestRun {
    var run = try OrderTestRun(seed: seed)
    run.catalog = try run.catalog.installingContent(data ?? GameContent.familyBusiness())
    #expect(run.state.campaigns.isEmpty)
    try run.openWire()
    return run
}

private extension OrderTestRun {
    mutating func carry(_ position: Int = 0) throws {
        let visit = try #require(state.campaigns.first?.active)
        let offer = try #require(visit.offers.dropFirst(position).first)
        try flyResponse(offer)
        var live = self
        try live.send(.advanceTime(to: now.addingDays(500)))
        try coldLoad(seconds: 28_800)
        #expect(state == live.state)
        #expect(state.ledger.latest?.manifest.contract == offer)
        #expect(state.ledger.latest?.deliveryPayment == offer.payout(at: now))
        #expect(state.ledger.latest?.response?.id == offer.id)
        try send(.setPaused(false))
        try coldLoad()
    }
}

struct CampaignTests {
    @Test(arguments: [1, 31, 999])
    func competitorsSettleExactlyOnceAndAFullChainReopensTheLine(_ seed: UInt64) throws {
        var crew = try family(seed: seed)
        #expect(crew.state.campaignOffers.count == 1)
        #expect(crew.state.markets[mars]?.industry?.change.status == .reduced)
        try crew.carry()
        let run = try #require(crew.state.campaigns.first)
        let bids = try #require(run.active)
        #expect(bids.offers.count == 2)
        crew.reject(.declineCampaign(run.id, step: "dry-dock"))
        var other = crew
        try other.carry(1)
        #expect(other.state.campaigns.first?.ending(in: other.catalog) == "sold")
        #expect(other.state.markets[mars]?.industry?.change.owner == "Keel Consolidated")
        other.reject(.declineCampaign(run.id, step: bids.id))
        #expect(other.state.campaignOffers.isEmpty)
        try crew.carry()
        #expect(crew.state.campaignOffers.count == 1)
        #expect(!crew.state.openResponses.contains(bids.offers[1]))
        try crew.carry()
        #expect(crew.state.campaigns.first?.ending(in: crew.catalog) == "cooperative")
        #expect(crew.state.markets[mars]?.industry?.change.status == .operating)
        #expect(crew.state.ledger.completedJobs == 4)
        let finalBalance = crew.state.player.credits
        try crew.send(.advanceTime(to: crew.now.addingDays(40_000)))
        try crew.coldLoad()
        #expect(crew.state.player.credits == finalBalance)
        #expect(crew.state.campaigns.first?.visits.count == 3)
        #expect(crew.state.markets[mars]?.industryNotices.count == 2)
        #expect(crew.state.campaignOffers.isEmpty)
    }

    @Test func declineAndSilenceAlterPhysicalMarketsAndSurviveUpgrades() throws {
        var ignored = try family()
        let original = try #require(ignored.state.campaigns.first)
        let step = try #require(original.active)
        var passed = ignored
        try passed.send(.declineCampaign(original.id, step: step.id))
        #expect(passed.state.campaigns.first?.ending(in: passed.catalog) == "bridge-loan")
        let revised = String(decoding: try GameContent.familyBusiness(), as: UTF8.self)
            .replacingOccurrences(of: "\"revision\": 1", with: "\"revision\": 2")
        ignored.catalog = try ignored.catalog.installingContent(Data(revised.utf8)).settingContent("arcadia.family", enabled: false)
        try ignored.coldLoad()
        #expect(ignored.state.campaigns.first == original)
        var split = ignored
        try ignored.send(.advanceTime(to: step.deadline.addingDays(60)))
        try split.send(.advanceTime(to: step.deadline.addingDays(-1)))
        try split.coldLoad(seconds: 61 * day)
        #expect(split.state == ignored.state)
        #expect(ignored.state.campaigns.first?.ending(in: ignored.catalog) == "breakers")
        #expect(ignored.state.markets[mars]?.industry?.at == step.deadline)
        #expect(ignored.state.passengerOffers(catalog: ignored.catalog).contains { $0.news?.contains("crew transfers") == true })
        #expect(ignored.state.player.credits == passed.state.player.credits)
        try passed.send(.advanceTime(to: ignored.now))
        let closed = try ignored.state.pricing(at: mars, for: ore, catalog: ignored.catalog)
        let acquired = try passed.state.pricing(at: mars, for: ore, catalog: passed.catalog)
        #expect(closed.pressureMilliPerDay > acquired.pressureMilliPerDay)
        #expect(closed.listing.stockMilli > acquired.listing.stockMilli)
        #expect(ignored.state.markets[mars]?.listings[machinery]?.stockMilli ?? 0 < passed.state.markets[mars]?.listings[machinery]?.stockMilli ?? 0)
        let lane = try #require(ignored.catalog.freightLanes.first(where: { $0.id == "belt-smelter" }))
        #expect(ignored.state.closedCustomer(for: lane, catalog: ignored.catalog)?.id == "arcadia.works")
        #expect(passed.state.closedCustomer(for: lane, catalog: passed.catalog) == nil)
        ignored.catalog = try ignored.catalog.settingContent("arcadia.family", enabled: true)
        try ignored.state.beginCampaigns(catalog: ignored.catalog)
        #expect(ignored.state.campaigns.map(\.source.revision) == [1])
        try ignored.coldLoad()
    }

    @Test func delayedStepsAndCompetingBidsRejectTampering() throws {
        let delayed = String(decoding: try GameContent.familyBusiness(), as: UTF8.self)
            .replacingOccurrences(of: "\"days\": 540", with: "\"days\": 540, \"delayDays\": 10")
        var run = try family(Data(delayed.utf8))
        #expect(run.state.campaignOffers.isEmpty)
        try run.coldLoad(seconds: 10 * day)
        #expect(run.state.campaignOffers.count == 1)
        var bad = run
        bad.state.markets[mars]?.industrialHistory = []
        #expect(throws: OfflineReconciliationError.self) { try bad.coldLoad() }
        try run.carry()
        let rival = try #require(run.state.campaignOffers.last)
        try run.carry()
        run.state.board.offers.append(rival)
        #expect(throws: OfflineReconciliationError.self) { try run.coldLoad() }
    }

    @Test func invalidBranchesCannotChangeACareer() throws {
        let catalog = GameContent.newCareer.catalog
        let source = String(decoding: try GameContent.familyBusiness(), as: UTF8.self)
        for (old, bad) in [("\"next\": \"bids\"", "\"next\": \"dry-dock\""),
                           ("\"next\": \"bids\"", "\"next\": \"charter\""),
                           ("\"sender\": \"ivo\"", "\"sender\": \"missing\""),
                           ("\"payment\": 1150", "\"payment\": 9223372036854775807"),
                           ("\"quantity\": 2", "\"quantity\": -1"),
                           ("\"site\": \"arcadia.works\"", "\"site\": \"invented\""),
                           ("\"days\": 540", "\"days\": 0"),
                           ("\"industry\":", "\"script\":")] {
            let data = Data(source.replacingOccurrences(of: old, with: bad).utf8)
            #expect(throws: ContentError.self) { try catalog.installingContent(data) }
        }
    }
}

extension CampaignTests {
    @Test func rehearsalsCoverAllBranchesWithoutAdvancingTheCaptain() throws {
        var run = try OrderTestRun()
        try run.openWire()
        let start = run.state
        let pack = try GameContent.familyBusiness()
        let report = try #require(run.state.simulateContent(pack, catalog: run.catalog).first)
        let outcomes = try #require(report.branches)
        #expect(report.viable)
        #expect(outcomes.count == 10)
        #expect(Set(outcomes.compactMap(\.ending)) == ["cooperative", "option", "dark", "sold", "foreclosed",
                                                        "half-pay", "bridge-loan", "breakers"])
        #expect(outcomes.filter { $0.action == .delivered }.allSatisfy { $0.flights.contains { $0.net > 0 && $0.canReturn } })
        let stopped = try #require(outcomes.first { $0.ending == "breakers" }?.economy)
        #expect(stopped.newPostings.contains("relief.arcadia.works"))
        #expect(stopped.lostPostings.contains("belt-smelter"))
        #expect(stopped.starterWork.contains { $0.flight?.canReturn == true })
        #expect(stopped.portsWithoutRescue.isEmpty)
        let marketTest = try #require(stopped.spotCheck)
        #expect(marketTest.hulls.map(\.hull) == run.catalog.hullsByPrice.map(\.id.rawValue))
        #expect(marketTest.hulls.contains { $0.baseline != nil && $0.proposed != nil })
        #expect(marketTest.hulls.contains { $0.baseline?.net != $0.proposed?.net })
        let due = try #require(stopped.markets.first { $0.commodity == ore.rawValue && $0.station == mars.rawValue })
        #expect(due.finalStock > due.baselineStock)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let again = try #require(run.state.simulateContent(pack, catalog: run.catalog).first)
        #expect(try encoder.encode(again) == encoder.encode(report))
        #expect(run.state == start)
    }

    @Test func temporaryStockoutAndApprovedRouteAreMeasuredIndependentlyOfViability() throws {
        var run = try OrderTestRun()
        try run.openWire()
        let date = run.now.addingDays(270)
        let leg = ScheduledLeg(origin: mars, destination: ceres, burn: .economy,
                               departure: date, latestDeparture: date,
                               purchases: [.init(item: ore, quantity: 3, unitCeiling: 59)], maximumSpend: 900)
        try run.send(.schedule(.route([leg]), ship: run.ship))
        let start = run.state
        let original = String(decoding: try exampleDocument("ArcadiaNightShift"), as: UTF8.self)
        let pack = Data(original.replacingOccurrences(of: "140", with: "750")
            .replacingOccurrences(of: "180", with: "520").utf8)
        let report = try #require(run.state.simulateContent(pack, catalog: run.catalog).first)
        #expect(report.viable)
        let impact = try #require(report.orders)
        #expect(impact.interrupted)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(impact)) as? [String: Any]
        #expect(encoded?["interrupted"] as? Bool == true)
        #expect(report.orders?.baseline.completedLegs == 1)
        #expect(report.economy?.spotCheck?.hulls.count == run.catalog.hulls.count)
        #expect(report.economy?.portsWithoutRescue.isEmpty == true)
        #expect(report.orders?.proposed.completedLegs == 0)
        let effect = try #require(report.economy?.markets.first)
        #expect(effect.emptyDays > 0 && effect.baselineEmptyDays == 0)
        #expect(effect.highestBid ?? 0 > effect.lowestBid ?? 0)
        #expect(run.state == start)
    }
}

extension CampaignTests {
    /// Same unsigned posting, same dated closure, different captain choices.
    /// The quote cannot use a letter that has not been published.
    @Test func closureInterruptsQueuedWorkButHonorsSignedCargoAcrossAColdStart() throws {
        let data = String(decoding: try GameContent.familyBusiness(), as: UTF8.self)
            .replacingOccurrences(of: #""days": 540"#, with: #""days": 540, "delayDays": 3"#)
            .replacingOccurrences(of: #""status": "reduced""#, with: #""status": "closed""#)
        var game = try OrderTestRun()
        try game.openWire()
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        for _ in 0..<24 where !game.state.board.offers.contains(where: { $0.lane.id == "mine-overhaul" }) {
            try game.send(.advanceTime(to: game.now.addingDays(30)))
        }
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let plan = try #require(desk.jobs.first { $0.offer.lane.id == "mine-overhaul" }?.best)
        var leg = ScheduledLeg(plan: plan)
        leg.maximumSpend = game.state.player.credits
        for index in leg.purchases.indices { leg.purchases[index].unitCeiling = 1_000 }
        var comparison = game
        var later = leg
        later.departure = game.now.addingDays(5)
        try comparison.send(.schedule(.route([later]), ship: comparison.ship))
        let test = try #require(comparison.state.simulateContent(Data(data.utf8), catalog: comparison.catalog).first)
        #expect(test.orders?.interrupted == true)
        game.catalog = try game.catalog.installingContent(Data(data.utf8))
        try game.state.beginCampaigns(catalog: game.catalog)
        #expect(game.state.campaignOffers.isEmpty)
        let before = game.state.player
        let quoteDate = game.now.addingDays(30)
        let estimated = try game.state.projectedPricing(at: mars, for: machinery, on: quoteDate, catalog: game.catalog)
        let baseline = try comparison.state.projectedPricing(at: mars, for: machinery, on: quoteDate, catalog: comparison.catalog)
        #expect(estimated.listing == baseline.listing)
        #expect(estimated.pressureMilliPerDay == baseline.pressureMilliPerDay)
        var signed = game
        try signed.send(.schedule(.route([leg]), ship: signed.ship))
        let contract = try #require(signed.state.activeJourney?.manifest.contract)
        try game.send(.schedule(.route([later]), ship: game.ship))
        var live = game
        for i in 1...5 {
            try live.send(.advanceTime(to: game.now.addingDays(i)))
        }
        try game.coldLoad(seconds: 5)
        #expect(game.state == live.state)
        #expect(!game.state.isPaused && !game.state.schedule.accelerated)
        #expect(game.state.orders.latest?.kind == .stopped)
        #expect(game.state.orders.latest?.message.contains("Arcadia Machine Works closed") == true)
        #expect(game.state.player == before)
        #expect(!game.state.board.offers.contains { $0.lane.id == "mine-overhaul" })
        try game.coldLoad(seconds: day)
        #expect(game.now == live.now.addingDays(1))
        try signed.coldLoad(seconds: 4)
        #expect(signed.state.markets[mars]?.industry?.change.status == .closed)
        #expect(signed.state.activeJourney?.manifest.contract == contract)
        try signed.coldLoad(seconds: 86_400)
        #expect(signed.state.ledger.latest?.deliveryPayment == contract.payout(at: signed.now))
        #expect(signed.state.ledger.completedJobs == 2)
        let paid = signed.state.player.credits
        try signed.coldLoad(seconds: 5)
        #expect(signed.state.player.credits == paid)
    }

    @Test func priorOutcomesUnlockDatedFollowupsAndPreserveTheOriginalEmployer() throws {
        typealias Object = [String: Any]
        var document = try #require(JSONSerialization.jsonObject(with: GameContent.familyBusiness()) as? Object)
        let first = try #require((document["campaigns"] as? [Object])?.first)
        var followup = first
        followup["id"] = "second-shift"
        followup["title"] = "Another owner"
        followup["when"] = ["ending": ["campaign": "pump", "result": "bridge-loan"],
                            "origin": "dockworker", "deliveries": 1]
        var steps = try #require(first["steps"] as? [Object])
        steps[0]["delayDays"] = 60
        followup["steps"] = steps
        document["campaigns"] = [first, followup]
        let data = try JSONSerialization.data(withJSONObject: document)
        var game = try family(data)
        var ignored = game
        let id = try #require(game.state.campaigns.first?.id)
        try game.send(.declineCampaign(id, step: "dry-dock"))
        #expect(game.state.campaigns.count == 2)
        #expect(game.state.campaigns.last?.visits.isEmpty == true)
        #expect(game.state.markets[mars]?.industry?.change.owner == "Keel Consolidated")
        try game.coldLoad(seconds: 59 * day)
        #expect(game.state.campaignOffers.isEmpty)
        try game.coldLoad(seconds: day)
        #expect(game.state.campaignOffers.count == 1)
        #expect(game.state.markets[mars]?.industryNotices.map(\.change.status) == [.reduced, .acquired, .reduced])
        #expect(game.state.markets[mars]?.industry?.source.story == "second-shift")
        try game.coldLoad()
        try ignored.send(.advanceTime(to: ignored.now.addingDays(800)))
        #expect(ignored.state.campaigns.count == 1)
        var erased = game
        erased.state.campaignHistory?.removeLast()
        erased.state.markets[mars]?.industrialHistory?.removeLast()
        #expect(throws: OfflineReconciliationError.self) { try erased.coldLoad() }
    }

    @Test func signingAtTheFinalPossibleSecondSettlesBeforeSilence() throws {
        // A 539-day call has a loaded intercept exactly at the deadline.
        let pack = String(decoding: try GameContent.familyBusiness(), as: UTF8.self)
            .replacingOccurrences(of: #""days": 540"#, with: #""days": 539"#)
        var game = try family(Data(pack.utf8))
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        let offer = try #require(game.state.campaignOffers.first)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: planner)
        let plan = try #require(desk.jobs.first(where: { $0.id == offer.id })?.best)
        var leg = ScheduledLeg(plan: plan)
        let last = try #require(try planner.latestDeparture(for: leg, from: game.state, catalog: game.catalog))
        leg.departure = last
        leg.maximumSpend = game.state.player.credits
        for index in leg.purchases.indices { leg.purchases[index].unitCeiling = 1_000 }
        try game.send(.schedule(.route([leg]), ship: game.ship))
        try game.send(.advanceTime(to: last))
        let arrival = try #require(game.state.activeJourney?.arrivesAt)
        #expect(arrival == offer.dueAt)
        try game.coldLoad(seconds: 28_800)
        #expect(game.state.ledger.latest?.response?.id == offer.id)
        #expect(game.state.campaigns.first?.visits.first?.decision?.reason == .delivered)
        #expect(game.state.campaigns.first?.active?.id == "bids")
        #expect(game.state.ledger.latest?.deliveryPayment == offer.lane.payment)
        try game.coldLoad()
    }
}

extension CampaignTests {
    @Test func quotesHonorPublishedDeadlinesAndSignedOutcomesWithoutOpeningLaterLetters() throws {
        let game = try family()
        let deadline = try #require(game.state.campaigns.first?.active?.deadline)
        let date = deadline.addingDays(91)
        var known = game.catalog
        known.stories = []
        var ignored = game.state
        _ = try ignored.advanceTravel(to: date, catalog: known)
        let forecast = try game.state.projectedPricing(at: mars, for: ore, on: date, catalog: game.catalog)
        let actual = try ignored.pricing(at: mars, for: ore, catalog: known)
        #expect(forecast.listing == actual.listing)
        #expect(forecast.pressureMilliPerDay == actual.pressureMilliPerDay)
        #expect(ignored.markets[mars]?.industry?.change.status == .closed)

        var signed = game
        try signed.carry()
        let bid = try #require(signed.state.campaignOffers.last)
        try signed.flyResponse(bid)
        let horizon = try #require(signed.state.activeJourney?.arrivesAt).addingDays(90)
        let price = try signed.state.projectedPricing(at: mars, for: machinery, on: horizon, catalog: signed.catalog)
        var expected = signed.state
        _ = try expected.advanceTravel(to: horizon, catalog: known)
        let after = try expected.pricing(at: mars, for: machinery, catalog: known)
        #expect(price.listing == after.listing)
        #expect(price.pressureMilliPerDay == after.pressureMilliPerDay)
        #expect(expected.markets[mars]?.industry?.change.status == .acquired)
        #expect(signed.state.markets[mars]?.industry?.change.status == .reduced)
    }

    @Test func supplierOutcomeAndLaneHistoryGateAnIntroductionWhenItsDeadlinePasses() throws {
        var run = try OrderTestRun()
        run.catalog = try run.catalog.installingContent(exampleDocument("CeresInspection"))
        try run.openWire()
        let lane = try #require(run.state.ledger.latest?.manifest.contract?.lane.id.rawValue)
        let criteria = #""deliveries": 1, "deliveredLane": "\#(lane)", "award": {"program":"ceres.airlocks","reason":"expired"}"#
        let doc = String(decoding: try GameContent.familyBusiness(), as: UTF8.self)
            .replacingOccurrences(of: #""deliveries": 1"#, with: criteria)
        run.catalog = try run.catalog.installingContent(Data(doc.utf8))
        try run.state.beginCampaigns(catalog: run.catalog)
        for _ in 0..<24 where run.state.supplyDecisions.isEmpty {
            try run.send(.advanceTime(to: #require(run.state.world?.nextAnnouncement)))
        }
        try run.send(.reviewSupply)
        let filing = try #require(run.state.supplyDecisions.first)
        let cutoff = try #require(filing.deadline)
        var passed = run
        try passed.send(.declineSupply(filing.id))
        try passed.send(.advanceTime(to: cutoff.addingDays(15)))
        #expect(passed.state.campaigns.isEmpty)
        // Both schedules use the controls, so the same optional orders
        // ledger exists even when no trade was ever queued.
        try run.send(.setPaused(true))
        try run.send(.setPaused(false))
        var divided = run
        try divided.send(.advanceTime(to: cutoff.addingDays(-1)))
        try divided.send(.setPaused(true))
        try divided.coldLoad(seconds: day * 16)
        #expect(divided.state.campaigns.isEmpty)
        try divided.send(.setPaused(false))
        try divided.coldLoad(seconds: day * 16)
        try run.send(.advanceTime(to: cutoff.addingDays(15)))
        #expect(run.state == divided.state)
        #expect(run.state.campaigns.first?.eligibleAt == cutoff)
        #expect(run.state.campaigns.first?.active?.openedAt == cutoff)
        try run.coldLoad()
    }
}

extension CampaignTests {
    @Test func everySiteRespectsRawStockOutputSpaceAndItsOwnPort() throws {
        let sample = String(decoding: try GameContent.familyBusiness(), as: UTF8.self)
        for site in GameContent.newCareer.catalog.industries {
            let data = Data(sample.replacingOccurrences(of: "arcadia.works", with: site.id).utf8)
            var run = try family(data)
            var market = try #require(run.state.markets[site.station])
            #expect(market.industrySite(in: run.catalog) == site)
            #expect(run.state.markets.values.filter { $0.industry != nil }.count == 1)
            let output = try #require(run.catalog.stations[site.station]?.marketRules[site.output])
            func next(_ input: Int, _ stock: Int) throws -> ProductionLine.Flow {
                market.listings[site.input] = MarketListing(stock: input)
                market.listings[site.output] = MarketListing(stock: stock)
                let flow = try market.production(at: run.now, catalog: run.catalog, events: [], reservation: nil)
                return try #require(flow)
            }
            let ordinary = try next(10, 10)
            #expect(ordinary.status == .running)
            #expect(ordinary.inputMilli == site.inputRate / 2)
            #expect(ordinary.outputMilli == site.outputRate / 2)
            let starved = try next(0, 10)
            #expect(starved.status == .needsInput)
            #expect(starved.inputMilli == 0 && starved.outputMilli == 0)
            let full = try next(10, output.storageCapacity)
            #expect(full.status == .storageLimited)
            #expect(full.inputMilli == 0 && full.outputMilli == 0)
            let deadline = try #require(run.state.campaigns.first?.active?.deadline)
            try run.send(.advanceTime(to: deadline))
            #expect(run.state.production(at: site.station, catalog: run.catalog) == nil)
            #expect(run.state.industryRelief(catalog: run.catalog) == [site.replacement])
            #expect(run.state.closedCustomer(for: site.replacement, catalog: run.catalog) == nil)
            try run.coldLoad()
        }
    }

    @Test func aNewDispatchAtTheStarlinerGateSurvivesAnImmediateRefund() throws {
        var game = try OrderTestRun()
        try game.openWire()
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        let seats = planner.starlinerOptions(for: game.state, catalog: game.catalog)
        let seat = try #require(seats[ceres]?.cheapest)
        let wallet = game.state.player.credits
        try game.send(.book(seat))
        game.catalog = try game.catalog.installingContent(GameContent.familyBusiness())
        try game.state.beginCampaigns(catalog: game.catalog)
        let job = try #require(game.state.campaignOffers.first)
        #expect(game.state.board.offers.contains(job))
        try game.coldLoad()
        try game.send(.cancelPassage(ticket: seat.id))
        #expect(game.state.player.credits == wallet)
        #expect(game.state.board.offers.filter { $0.id == job.id } == [job])
        try game.carry()
        #expect(game.state.campaignOffers.count == 2)
    }

    @Test func aReliefContractUsesTheRealBoardAndPaysAfterTheWorksClose() throws {
        var game = try family()
        let deadline = try #require(game.state.campaigns.first?.active?.deadline)
        try game.send(.advanceTime(to: deadline))
        let lane = try #require(game.state.industryRelief(catalog: game.catalog).first)
        let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
        let ship = try #require(game.state.player.boardedShip)
        let reposition = try planner.quote(destination: lane.origin, burnProfile: .economy, ship: ship.id,
                                           state: game.state, catalog: game.catalog, searchForWindow: false)
        if ship.fuel < reposition.fuelRequired {
            try game.send(.refuel(units: reposition.fuelRequired - ship.fuel, station: mars, ship: ship.id))
        }
        try game.send(.depart(destination: lane.origin, burnProfile: .economy, ship: ship.id))
        try game.send(.advanceTime(to: #require(game.state.activeJourney?.arrivesAt)))
        let offer = try #require(game.state.board.offers.first { $0.lane.id == lane.id })
        try game.flyResponse(offer)
        try game.coldLoad(seconds: 28_800)
        #expect(game.state.ledger.latest?.deliveryPayment == offer.payout(at: game.now))
        #expect(game.state.captain?.work[lane.id]?.count == 1)
        #expect(game.state.markets[mars]?.industry?.change.status == .closed)
        try game.coldLoad()
    }
}

extension CampaignTests {
    /// Roadmap fix 2: a campaign job shares a ship with a public traveler.
    /// The family career's Cicada has no cabin. As in the passenger tests,
    /// the fixture puts the captain in a stock Pipit at the same berth:
    /// a Manta's six-unit hold cannot take the machinery.
    @Test func aCampaignJobSharesAPipitWithATravelerAndItsDecisionRestores() throws {
        var crew = try family()
        let visit = try #require(crew.state.campaigns.first?.active)
        let offer = try #require(visit.offers.first)
        #expect(offer.eventID?.hasPrefix("campaign.") == true && crew.state.player.currentStation == offer.origin)
        let pipit = try #require(crew.catalog.hulls[.pipit])
        crew.state.player.ownedShips[crew.ship] = pipit.stockShip(id: crew.ship, serial: 1)
        let missing = max(0, offer.quantity - (crew.state.player.boardedShip?.cargo[offer.commodity] ?? 0))
        if missing > 0 {
            try crew.send(.buy(commodity: offer.commodity, quantity: missing, station: offer.origin, ship: crew.ship))
        }
        let free = crew.state.player.boardedShip.map { crew.catalog.availableVolume(on: $0) } ?? 0
        let gate = try #require(crew.state.passengerOffers(catalog: crew.catalog).first { $0.id == offer.destination })
        let party = try #require(gate.parties.first { $0.seats == 1 && $0.baggage <= free && $0.canBoard(at: crew.now) })
        let cabin = try #require(gate.reserving([party.id]))
        let selection = VoyageSelection(destination: offer.destination, burn: .economy, offer: offer, cabin: cabin)
        let plan = try crew.state.voyagePlan(selection, catalog: crew.catalog,
                                             planner: GameTransferPlanner(transferQuoting: DeterministicTransferCalculator()))
        #expect(plan.forecast.manifest.isCombined && plan.forecast.manifest.passengerCount == cabin.seats)
        try crew.send(.departVoyage(VoyageSelection(plan: plan, maximumFuelCost: plan.forecast.topUpCost), ship: crew.ship))
        let flight = try #require(crew.state.activeJourney)
        var live = crew
        try live.send(.advanceTime(to: flight.arrivesAt))
        try crew.coldLoad(seconds: Int64(flight.arrivesAt.elapsedSeconds - crew.now.elapsedSeconds))
        #expect(crew.state == live.state)
        let receipt = try #require(crew.state.ledger.latest)
        #expect(receipt.manifest.contract == offer && receipt.response?.id == offer.id)
        #expect(receipt.contractPayment == offer.payout(at: flight.arrivesAt) && receipt.response?.amount == receipt.contractPayment)
        #expect(receipt.passengerFare == cabin.payout(at: flight.arrivesAt) && receipt.passengerFare > 0)
        #expect(receipt.deliveryPayment == receipt.contractPayment + receipt.passengerFare)
        #expect(crew.state.ledger.combinedFlights == 1 && crew.state.ledger.passengersCarried == cabin.seats)
        #expect(try crew.state.restored(in: crew.catalog) == crew.state)
        try crew.coldLoad()
        #expect(crew.state.ledger == live.state.ledger)
    }
}
