import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let day = CoreLoopCommandHandler.gameDaySeconds
private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let water = CommodityID(rawValue: "commodity.water")
private let cells = CommodityID(rawValue: "commodity.fuel")

private extension OrderTestRun {
    var site: StationProject { catalog.projects[ceres]! }
    var progress: ProjectProgress? { state.markets[ceres]?.project }

    mutating func resume() throws {
        if state.isPaused { try send(.setPaused(false)) }
    }

    /// Use posted jobs, one real ship and the captain's existing cash.
    mutating func plan(_ lane: FreightLaneID) throws -> LoadPlan {
        try resume()
        for _ in 0..<15 {
            let jobs = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false).jobs
            if let plan = jobs.first(where: { $0.offer.lane.id == lane })?.best, plan.affordable { return plan }
            try send(.advanceTime(to: now.addingDays(90)))
        }
        throw CommandRejection(reason: .offerUnavailable,
                               message: "Cannot fly \(lane.rawValue) with \(state.player.credits) cr at \(now)")
    }

    mutating func launch(_ lane: FreightLaneID) throws -> ActiveJourney {
        let load = try plan(lane)
        let leg = ScheduledLeg(plan: load)
        try send(.schedule(.route([leg]), ship: ship))
        let flight = try #require(state.activeJourney)
        #expect(flight.manifest.contract == load.offer)
        return flight
    }

    mutating func fly(_ lane: FreightLaneID) throws {
        let flight = try launch(lane)
        try send(.advanceTime(to: flight.arrivesAt))
        #expect(state.ledger.latest?.manifest.contract?.lane.id == lane)
        #expect(state.ledger.latest?.realizedNet == flight.manifest.forecastNet)
    }

    mutating func positionShip(at port: StationID) throws {
        try resume()
        let packet = state.player.boardedShip?.hull == .pipit
        try fly(port == mars ? (packet ? .reliefEngineer : .arcadiaCoolant) : (packet ? .lunarWatch : "gateway-cisterns"))
    }

    mutating func earnInvitation() throws {
        #expect(!state.board.offers.contains { $0.lane.id == .lunarCellShuttle })
        try fly(state.player.boardedShip?.hull == .pipit ? .reliefEngineer : .arcadiaCoolant)
        #expect(!state.board.offers.contains { $0.lane.id == .northCutFrame })
        try fly(.beltThreeSpares)
        #expect(state.captain?.received(site.invitation.id) == true)
        #expect(progress == nil)
    }

    mutating func commissionRefinery(via port: StationID = mars, stages: Int = 3) throws {
        try earnInvitation()
        for (index, pair) in [(mars, FreightLaneID.northCutFrame),
                              (port, port == mars ? .northCutTanks : .northCutVessels),
                              (earth, .northCutControls)].prefix(stages).enumerated() {
            let stage = site.stages[index]
            try positionShip(at: pair.0)
            let flight = try launch(pair.1)
            #expect(flight.manifest.forecastNet > 0)
            #expect((progress?.deliveries.count ?? 0) == index)
            let revenue = try #require(flight.manifest.contract?.payout(at: flight.arrivesAt))
            var live = self
            try live.send(.advanceTime(to: flight.arrivesAt))
            state = try sleep().state
            #expect(state == live.state)
            #expect(progress?.deliveries.count == index + 1)
            #expect(progress?.deliveries.last?.credits == revenue)
            #expect(progress?.deliveries.last?.lane == pair.1)
            #expect(progress?.deliveries.last?.at == flight.arrivesAt)
            #expect(state.captain?.completed(stage.id) == 1)
            #expect(state.captain?.received(stage.report.id) == true)
            #expect(state.isPaused && state.orders.active == nil)
            #expect(try sleep().state == state)
            let opened = index + 1 == site.stages.count
            #expect((state.production(at: ceres, catalog: catalog) != nil) == opened)
            #expect(state.board.offers.contains { $0.lane.id == .lunarCellShuttle } == opened)
        }
    }
}

struct RefineryTests {
    @Test(arguments: [mars, earth])
    func buildFromTheStarterWalletViaEitherSupplierThenSellTheOutput(_ supplier: StationID) throws {
        var game = try OrderTestRun()
        try game.commissionRefinery(via: supplier)
        #expect(game.state.ledger.completedJobs >= 7)
        #expect(game.progress?.isComplete(game.site) == true)
        #expect(game.state.player.ownedShips.count == 1)
        let records = game.progress
        try game.fly(.lunarCellShuttle)
        #expect(game.state.ledger.latest?.realizedNet ?? 0 > 0)
        #expect(game.progress == records)
    }
}

extension RefineryTests {
    @Test(arguments: CaptainOrigin.allCases)
    func everyOriginCanBuildWithoutAnAdvanceOrRefit(_ origin: CaptainOrigin) throws {
        let seeds: [UInt64] = [0, 1, 7, 39, 83, .max]
        let index = try #require(CaptainOrigin.allCases.firstIndex(of: origin))
        var game = try OrderTestRun(origin: origin, seed: seeds[index])
        let startingBalance = game.state.player.credits
        let hasHeavyHold = (game.state.player.boardedShip?.cargoCapacity ?? 0) >= 24
        try game.commissionRefinery(via: hasHeavyHold && index.isMultiple(of: 2) ? mars : earth)
        #expect(game.state.player.credits > startingBalance)
        #expect(game.state.player.boardedShip?.condition ?? 0 > 0)
    }

    @Test func theOperatingPlantRepricesBothBooksAndLeavesUnrelatedGoodsAlone() throws {
        var game = try OrderTestRun()
        try game.commissionRefinery()
        var operating = try #require(game.state.markets[ceres])
        operating.listings[water] = MarketListing(stock: 120)
        operating.listings[cells] = MarketListing(stock: 80)
        var idle = operating
        idle.project = nil
        let future = game.now.addingDays(5_000)
        let active = try operating.advanced(to: future, catalog: game.catalog)
        let original = try idle.advanced(to: future, catalog: game.catalog)
        #expect(original.listings[water]?.stockMilli == 185_700)
        #expect(original.listings[cells]?.stockMilli == 94_600)
        #expect(active.listings[water]?.stockMilli == 149_200)
        #expect(active.listings[cells]?.stockMilli == 167_600)
        for (item, listing) in original.listings where item != water && item != cells {
            #expect(active.listings[item] == listing)
        }
        func ask(_ market: MarketState, _ item: CommodityID) throws -> Int {
            let book = try market.pricing(for: item, at: future, catalog: game.catalog, events: [], reservation: nil)
            return try #require(book.ask)
        }
        #expect(try ask(active, water) > ask(original, water))
        #expect(try ask(active, cells) < ask(original, cells))
        #expect(try active.advanced(to: future.addingDays(10_000_000), catalog: game.catalog).listings == active.listings)
    }

    @Test func lunarShuttleRepeatsAndTheSiteRecordOutlastsTheVoyageLedger() throws {
        var game = try OrderTestRun()
        try game.commissionRefinery()
        let records = try #require(game.progress)
        let launchDay = game.now
        let opening = game.state.player.credits
        for _ in 0..<6 {
            try game.fly(.lunarCellShuttle)
            try game.fly("belt-pantry")
            #expect(game.progress == records)
        }
        #expect(game.state.ledger.voyages.count == 12)
        #expect(game.state.ledger.voyages.allSatisfy { $0.journey.arrivesAt > launchDay })
        #expect(game.state.player.credits > opening)
        let restored = try game.sleep(0).state
        #expect(restored == game.state)
        #expect(restored.markets[ceres]?.project == records)
        #expect(restored.production(at: ceres, catalog: game.catalog) != nil)
        #expect(restored.captain?.completed(game.site.stages[1].id) == 1)
    }

    @Test func exportRequiresAnOperatingSiteAndSpaceForAFullShipmentBelowTheBuyerReserve() throws {
        var game = try OrderTestRun()
        let plant = game.site
        let export = plant.export
        let reserve = try #require(export.reserve)
        var forged = game.state
        let posting = try #require(FreightOffer(lane: export, time: game.now))
        forged.board.offers.append(posting)
        #expect(throws: CommandRejection.self) { try forged.restored(in: game.catalog) }
        try game.commissionRefinery()
        game.state.markets[earth]?.listings[cells] = MarketListing(stock: reserve - export.quantity)
        #expect(FreightBoard.posted(for: game.state, catalog: game.catalog).offers.contains { $0.lane.id == export.id })
        game.state.markets[earth]?.listings[cells]?.stockMilli += 1
        #expect(!FreightBoard.posted(for: game.state, catalog: game.catalog).offers.contains { $0.lane.id == export.id })
    }

    @Test func rangeAdvicePricesAllEighteenCellsAndWaitingLeavesTheShipAndWalletUntouched() throws {
        var game = try OrderTestRun()
        try game.commissionRefinery()
        try game.resume()
        let opening = game.state
        let offer = try #require(opening.board.offers.first { $0.lane.id == .lunarCellShuttle })
        let range = try planner.freightWindow(for: offer, state: opening, catalog: game.catalog)
        #expect(range.purchase?.quantity == offer.quantity)
        #expect(range.now.withinTank == false)
        #expect(game.state == opening)
        let efficient = try #require(range.efficient)
        let target = GameTime(elapsedSeconds: efficient.departureElapsedSeconds)
        #expect(efficient.withinTank && target > offer.acceptUntil && !range.canSignLater)
        let load = try opening.loadPlan(for: efficient, buying: [cells: offer.quantity], catalog: game.catalog, planner: planner)
        #expect(load.forecast.quote.fuelRequired == efficient.fuelRequired)
        try game.send(.advanceTime(to: target))
        #expect(game.state.player == opening.player)
        #expect(game.state.activeJourney == nil)
        #expect(!game.state.board.offers.contains { $0.id == offer.id })
        let newer = try #require(game.state.board.offers.first { $0.lane.id == .lunarCellShuttle })
        let current = try planner.freightWindow(for: newer, state: game.state, catalog: game.catalog)
        #expect(current.now.fuelRequired == efficient.fuelRequired)
        try game.fly(.lunarCellShuttle)
    }

    @Test func constructionUsesASiteBayEvenWithAFullWarehouseAndOnlyConsumesASignedLoadOnce() throws {
        var game = try OrderTestRun()
        try game.earnInvitation()
        try game.positionShip(at: mars)
        let offer = try #require(try game.plan(.northCutFrame).offer)
        let item = offer.commodity
        let limit = try #require(game.catalog.stations[ceres]?.marketRules[item]?.storageCapacity)
        game.state.markets[ceres]?.listings[item] = MarketListing(stock: limit)
        let full = try #require(game.state.markets[ceres])
        #expect(!full.accepts(offer.lane, commission: nil, catalog: game.catalog))
        #expect(full.accepts(offer.lane, commission: offer.commission, catalog: game.catalog))
        #expect(full.reservedSpace(for: item, reservation: WarehouseHolds(offer), catalog: game.catalog) == 0)
        let flight = try game.launch(.northCutFrame)
        var ship = try #require(game.state.player.ownedShips[game.ship])
        var bay = full
        bay.lastUpdatedAt = flight.arrivesAt
        let sale = try #require(try bay.deliver(offer, from: &ship, catalog: game.catalog))
        #expect(sale.basis.quantity == offer.quantity)
        #expect(bay.listings == full.listings)
        #expect(bay.project?.deliveries.count == 1)
        #expect(!bay.accepts(offer.lane, commission: offer.commission, catalog: game.catalog))
        #expect(throws: CommandRejection.self) { try bay.deliver(offer, from: &ship, catalog: game.catalog) }
        #expect(bay.project?.deliveries.count == 1)
        var late = full
        late.lastUpdatedAt = offer.dueAt.addingDays(1)
        #expect(try late.deliver(offer, from: &ship, catalog: game.catalog) == nil)
        #expect(late.project == nil)
        game.state = try game.sleep().state
        #expect(game.progress == bay.project)
    }

    @Test func commissionedLineFirstRunsTheMidnightAfterHandoverAndAppearsInArrivalForecasts() throws {
        var game = try OrderTestRun()
        try game.commissionRefinery(stages: 2)
        try game.positionShip(at: earth)
        let flight = try game.launch(.northCutControls)
        let arrival = flight.arrivesAt
        let close = GameTime(elapsedSeconds: (arrival.elapsedSeconds / day + 1) * day)
        let known = game.state.liveEvents
        var baseline = try #require(game.state.markets[ceres])
        baseline = try baseline.advanced(to: arrival, catalog: game.catalog, events: known)
        let after = try baseline.advanced(to: close, catalog: game.catalog, events: known)
        for (item, delta) in [(water, -100), (cells, 200)] {
            let old = try game.state.projectedPricing(at: ceres, for: item, on: arrival, catalog: game.catalog)
            #expect(old.listing == baseline.listings[item])
            let next = try game.state.projectedPricing(at: ceres, for: item, on: close, catalog: game.catalog)
            let initial = try #require(after.listings[item])
            #expect(next.listing.stockMilli == initial.stockMilli + delta)
        }
        #expect(game.progress?.deliveries.count == 2)
        #expect(game.state.production(at: ceres, catalog: game.catalog) == nil)
        try game.send(.advanceTime(to: arrival))
        #expect(game.state.production(at: ceres, catalog: game.catalog)?.status == .running)
        #expect(game.progress?.deliveries.count == 3)
    }

    @Test func processingNeverSpendsAbsentWaterOrMakesUnsellableCells() throws {
        var game = try OrderTestRun()
        try game.commissionRefinery()
        let tomorrow = game.now.addingDays(1)
        let market = try #require(game.state.markets[ceres])
        let capacity = try #require(game.catalog.stations[ceres]?.marketRules[cells]?.storageCapacity)
        let inbound = FreightLane("Inbound cells", id: "test.inbound", from: mars, to: ceres, cargo: cells,
                                  quantity: 12, payment: 800, days: 100, earlyDays: 90, earlyBonus: 0,
                                  priorityDays: 80, priorityBonus: 0)
        let order = try #require(FreightOffer(lane: inbound, time: game.now))
        func check(waterMilli: Int, cellsInStore: Int, order: FreightOffer? = nil, consumed: Int,
                   status: ProductionLine.Flow.Status) throws {
            var dock = market
            dock.listings[water]?.stockMilli = waterMilli
            dock.listings[cells] = MarketListing(stock: cellsInStore)
            let flow = try #require(try dock.production(at: game.now, catalog: game.catalog, events: [], reservation: WarehouseHolds(order)))
            #expect(flow.status == status)
            #expect(flow.inputMilli == consumed)
            #expect(flow.outputMilli == consumed * 2)
            let tomorrowWith = try dock.advanced(to: tomorrow, catalog: game.catalog, reservation: WarehouseHolds(order))
            dock.project = nil
            let without = try dock.advanced(to: tomorrow, catalog: game.catalog, reservation: WarehouseHolds(order))
            #expect(tomorrowWith.listings[water]?.stockMilli == without.listings[water]!.stockMilli - consumed)
            #expect(tomorrowWith.listings[cells]?.stockMilli == without.listings[cells]!.stockMilli + consumed * 2)
        }
        try check(waterMilli: 0, cellsInStore: 80, consumed: 0, status: .needsInput)
        try check(waterMilli: 59, cellsInStore: 80, consumed: 59, status: .needsInput)
        try check(waterMilli: 120_000, cellsInStore: capacity, consumed: 0, status: .storageLimited)
        try check(waterMilli: 120_000, cellsInStore: capacity - 12, order: order, consumed: 0, status: .storageLimited)
        try check(waterMilli: 120_000, cellsInStore: capacity - 13, order: order, consumed: 100, status: .running)
    }

    @Test func watchTriggersOnTheSameMidnightOnlineAndOfflineAndProductionOutlivesTheWire() throws {
        var game = try OrderTestRun()
        try game.commissionRefinery()
        let records = game.progress
        let opened = game.now
        let wallet = game.state.player.credits
        game.state.markets[ceres]?.listings[cells] = MarketListing(stock: 80)
        game.state.markets[ceres]?.listings[water] = MarketListing(stock: 120)
        let ask = try #require(try game.state.pricing(at: ceres, for: cells, catalog: game.catalog).ask)
        let watch = PriceWatch(station: ceres, item: cells, side: .buy, target: ask - 2)
        try game.send(.watch(watch))
        #expect(try game.sleep().state == game.state)
        try game.resume()
        let offline = try game.sleep(365 * OfflineReconciler.dockSecondsPerDay)
        let crossing = try #require(offline.state.orders.latest?.date)
        #expect(offline.state.orders.latest?.signal == watch)
        #expect(crossing.elapsedSeconds.isMultiple(of: day))
        try game.send(.advanceTime(to: GameTime(elapsedSeconds: crossing.elapsedSeconds - 1)))
        #expect(game.state.orders.watches == [watch])
        try game.send(.advanceTime(to: crossing))
        #expect(game.state.orders.watches.isEmpty)
        for offset in 1...365 {
            let next = opened.addingDays(offset)
            if next > game.now { try game.send(.advanceTime(to: next)) }
        }
        #expect(game.state == offline.state)
        #expect(game.state.player.credits == wallet)
        try game.send(.advanceTime(to: opened.addingDays(40_000)))
        #expect(game.state.world?.history.count == 24)
        #expect(game.state.world?.history.allSatisfy { $0.announcedAt > opened } == true)
        #expect(game.progress == records)
        #expect(game.state.production(at: ceres, catalog: game.catalog) != nil)
        #expect(try game.sleep(0).state == game.state)
    }

    @Test func restoringACareerRecognizesPastDeliveriesAndRefusesFabricatedOrMissingConstruction() throws {
        var game = try OrderTestRun()
        let catalog = game.catalog
        let site = game.site
        let registry = try #require(catalog.registry)
        game.catalog.projects = [:]
        game.catalog.registry = MerchantRegistry(
            homes: registry.homes, earth: registry.earth, ceres: registry.ceres, venus: registry.venus,
            mail: registry.mail, postcardPrompt: registry.postcardPrompt,
            milestones: registry.milestones.filter { !site.milestones.contains($0) },
            commissions: registry.commissions.filter { site.stage(for: $0.id) == nil },
            builders: registry.builders
        )
        try game.fly(.arcadiaCoolant)
        try game.fly(.beltThreeSpares)
        #expect(game.state.captain?.received(site.invitation.id) == false)
        let legacy = game.state
        game.catalog = catalog
        game.state = try game.sleep(0).state
        #expect(game.state.captain?.received(site.invitation.id) == true)
        #expect(game.state.ledger == legacy.ledger)
        #expect(game.state.player == legacy.player)
        #expect(try game.sleep(0).state == game.state)
        let invited = game.state
        try game.positionShip(at: mars)
        try game.fly(.northCutFrame)
        var forged = invited
        forged.markets[ceres]?.project = game.progress
        #expect(throws: CommandRejection.self) { try forged.restored(in: catalog) }
        var erased = game.state
        erased.markets[ceres]?.project = nil
        #expect(throws: CommandRejection.self) { try erased.restored(in: catalog) }
        var tampered = game.state
        let encoded = try JSONEncoder().encode(game.progress)
        var payload = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var receipts = try #require(payload["deliveries"] as? [[String: Any]])
        receipts[0]["credits"] = 1
        payload["deliveries"] = receipts
        tampered.markets[ceres]?.project = try JSONDecoder().decode(
            ProjectProgress.self, from: JSONSerialization.data(withJSONObject: payload)
        )
        #expect(throws: CommandRejection.self) { try tampered.restored(in: catalog) }
    }
}

extension RefineryTests {
    /// Roadmap fix 2: a station-project stage can share the Pipit with a
    /// public traveler. The site register keeps only the job's credit.
    @Test func theFrameRunCarriesAPublicTravelerAndTheSiteRecordRestores() throws {
        var game = try OrderTestRun(origin: .ownName)
        try game.earnInvitation()
        try game.positionShip(at: mars)
        let load = try game.plan(.northCutFrame)
        let offer = try #require(load.offer)
        #expect(offer.commission != nil && !offer.lane.exclusiveCabin)
        for buy in load.purchases {
            try game.send(.buy(commodity: buy.commodity, quantity: buy.quantity, station: mars, ship: game.ship))
        }
        // Wait at the gate for the next cabin shift if nobody fits today.
        var cabin: CabinReservation?
        for _ in 0..<4 where cabin == nil {
            let free = game.state.player.boardedShip.map { game.catalog.availableVolume(on: $0) } ?? 0
            let gate = try #require(game.state.passengerOffers(catalog: game.catalog).first { $0.id == ceres })
            if let party = gate.parties.first(where: { $0.seats == 1 && $0.baggage <= free && $0.canBoard(at: game.now) }) {
                cabin = gate.reserving([party.id])
            } else {
                try game.send(.advanceTime(to: gate.nextShift))
            }
        }
        let traveler = try #require(cabin)
        #expect(offer.isOpen(at: game.now))
        let selection = VoyageSelection(destination: ceres, burn: load.forecast.quote.burnProfile, offer: offer, cabin: traveler)
        let plan = try game.state.voyagePlan(selection, catalog: game.catalog, planner: planner)
        #expect(plan.forecast.manifest.isCombined)
        let stage = try #require(game.site.stages.first)
        try game.send(.departVoyage(VoyageSelection(plan: plan, maximumFuelCost: plan.forecast.topUpCost), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        var live = game
        try live.send(.advanceTime(to: flight.arrivesAt))
        game.state = try game.sleep().state
        #expect(game.state == live.state)
        let receipt = try #require(game.state.ledger.latest)
        let delivery = try #require(game.progress?.deliveries.last)
        #expect(delivery.lane == .northCutFrame && delivery.credits == receipt.contractPayment)
        #expect(receipt.contractPayment == offer.payout(at: flight.arrivesAt))
        #expect(receipt.deliveryPayment == receipt.contractPayment + traveler.payout(at: flight.arrivesAt))
        #expect(receipt.passengerFare > 0 && game.state.ledger.combinedFlights == 1)
        #expect(game.state.captain?.completed(stage.id) == 1)
        #expect(try game.state.restored(in: game.catalog) == game.state)
        #expect(try game.sleep(86_400 * 30).state.ledger == game.state.ledger)
    }
}
