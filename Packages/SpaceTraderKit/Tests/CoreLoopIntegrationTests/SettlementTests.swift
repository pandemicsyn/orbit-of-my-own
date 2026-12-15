import Foundation
import GameContent
@testable import GameCore
import GamePersistence
import OrbitalMechanics
import Testing

private let lantern = StationID(rawValue: "station.ceres-mining-one")
private let needle = StationID(rawValue: "station.mars-arcadia-exchange")
private let works = StationID(rawValue: "station.vesta-quiet-works")
private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

private extension OrderTestRun {
    init(at snapshot: SettlementVisit, seed: UInt64 = 31) throws {
        try self.init()
        let game = try snapshot.scenario(seed: seed)
        catalog = game.catalog
        state = game.initialState
    }
}

struct SettlementTests {
    @Test(arguments: SettlementVisit.allCases)
    func playableCareerRestoresEachMilestone(_ visit: SettlementVisit) throws {
        let game = try OrderTestRun(at: visit)
        let target = visit == .needle ? needle : lantern
        let progress = try #require(game.state.markets[target]?.settlement)
        let phase: SettlementProgress.Phase = switch visit {
        case .prospect: .prospect
        case .funded: .funded
        case .fitting: .fitting
        case .operating, .needle, .competing, .reopened: .operating
        case .warning: .watch
        case .reduced: .reduced
        case .closed: .closed
        }
        #expect(progress.phase == phase)
        if visit == .reopened { #expect(progress.openings == 2) }
        if visit == .competing { #expect(game.state.markets[needle]?.settlement?.phase == .operating) }
        #expect(try game.sleep(0).state == game.state)
    }

    @Test func anAnniversaryCannotBeSplitAndUnusedYearsExpire() throws {
        let plan = try #require(GameContent.newCareer.catalog.settlements[lantern])
        var progress = SettlementProgress(id: plan.id)
        let start = GameTime.zero.addingDays(350)
        progress.credit(1, arrived: start, at: start, plan: plan)
        progress.credit(5, arrived: start, at: start.addingDays(50), plan: plan)
        progress.credit(100, arrived: start, at: start.addingDays(366), plan: plan)
        #expect(progress.periods.count == 1)
        #expect(progress.periods.first?.units == 2)
        for year in [1, 5, 6] {
            let date = start.addingDays(year * 365)
            progress.credit(2, arrived: date, at: date, plan: plan)
        }
        #expect(progress.periods.map(\.year) == [5, 6])
        #expect(progress.phase == .prospect)
        let third = start.addingDays(7 * 365)
        progress.credit(2, arrived: third, at: third, plan: plan)
        #expect(progress.phase == .funded)
        #expect(progress.history.last?.cause == .imports)
    }

    @Test func unloadingLocalLotsOrOversupplyingAMarketCannotManufactureBacking() throws {
        var game = try OrderTestRun()
        let plan = try #require(game.catalog.settlements[lantern])
        for _ in 0..<3 {
            try game.send(.buy(commodity: plan.evidence, quantity: 2, station: lantern, ship: game.ship))
            try game.send(.sell(commodity: plan.evidence, quantity: 2, station: lantern, ship: game.ship))
            try game.send(.advanceTime(to: game.now.addingDays(366)))
        }
        #expect(game.state.markets[lantern]?.settlement == nil)
        let signed = try OrderTestRun(at: .prospect)
        let flight = try #require(signed.state.ledger.latest?.journey)
        var stock = try #require(game.state.markets[lantern])
        let target = try #require(game.catalog.stations[lantern]?.marketRules[plan.evidence]?.targetStock)
        stock.listings[plan.evidence] = .init(stock: target)
        game.state.currentTime = flight.arrivesAt
        game.state.recordImport(plan.evidence, units: 9, on: flight, before: stock, catalog: game.catalog)
        #expect(game.state.markets[lantern]?.settlement == nil)
        stock.listings[plan.evidence]?.stockMilli -= 1_950
        game.state.recordImport(plan.evidence, units: 9, on: flight, before: stock, catalog: game.catalog)
        #expect(game.state.markets[lantern]?.settlement?.periods.first?.units == 1)
    }

    @Test func installationBypassesFullStockAndSurvivesAnOfflineFlight() throws {
        var game = try OrderTestRun(at: .funded)
        let plan = try #require(game.catalog.settlements[lantern])
        let maximum = try #require(game.catalog.stations[lantern]?.marketRules[.bearings]?.storageCapacity)
        game.state.markets[lantern]?.listings[.bearings] = .init(stock: maximum)
        game.state.board = .posted(for: game.state, catalog: game.catalog)
        let leg = try #require(FreightDesk(state: game.state, catalog: game.catalog, planner: planner, windows: false)
            .jobs.first { $0.offer.lane.id == plan.construction.id }?.best)
        try game.send(.schedule(.route([ScheduledLeg(plan: leg)]), ship: game.ship))
        let flight = try #require(game.state.activeJourney)
        let offline = try game.sleep()
        var withoutShipment = game.state
        try withoutShipment.advanceMarkets(to: flight.arrivesAt, catalog: game.catalog)
        try game.send(.advanceTime(to: flight.arrivesAt))
        #expect(offline.state == game.state)
        let landed = try #require(game.state.markets[lantern])
        #expect(landed.listings == withoutShipment.markets[lantern]?.listings)
        let ship = try #require(game.state.player.boardedShip)
        #expect(ship.cargo[.bearings] == nil)
        #expect(landed.settlement?.phase == .fitting)
        #expect(landed.settlement?.nextReview == flight.arrivesAt.addingDays(180))
        #expect(landed.settlement?.built?.credits == flight.manifest.contract?.payout(at: flight.arrivesAt))
        #expect(landed.reservedSpace(for: .bearings, reservation: flight.manifest.contract, catalog: game.catalog) == 0)
        #expect(game.state.withdrawn(plan.construction, catalog: game.catalog))
        #expect(!landed.accepts(plan.construction, commission: nil, catalog: game.catalog))
        #expect(try game.sleep(86400 * 300).state == game.state)
    }

    @Test func openingAndFirstYearMatchQuotesSingleTicksAndOfflineTime() throws {
        var live = try OrderTestRun(at: .fitting)
        let day = CoreLoopCommandHandler.gameDaySeconds
        let initial = live.state
        let plan = try #require(live.catalog.settlements[lantern])
        let port = try #require(initial.markets[lantern])
        let opening = try #require(port.settlement?.nextReview)
        let through = opening.addingDays(41)
        let offline = try live.sleep(through.elapsedSeconds - live.now.elapsedSeconds, cap: 300 * day)
        let start = live.now
        for offset in 1...221 {
            try live.send(.advanceTime(to: start.addingDays(offset)))
            if offset == 179 { #expect(live.state.markets[lantern]?.settlement?.phase == .fitting) }
            if offset == 180 { #expect(live.state.markets[lantern]?.settlement?.phase == .operating) }
        }
        #expect(live.state == offline.state)
        let open = try port.projected(to: opening, changes: [], catalog: live.catalog, events: [])
        let actual = try port.advanced(to: through, catalog: live.catalog)
        #expect(try open.advanced(to: through, catalog: live.catalog) == actual)
        let sheet = try #require(live.state.settlementReports(catalog: live.catalog).first { $0.id == plan.id })
        #expect(sheet.shift?.outputMilli == 110)
        #expect(sheet.shift?.inputMilli == 880)
        #expect(sheet.residents == 84)
        #expect(try live.state.pricing(at: lantern, for: plan.recipe.input, catalog: live.catalog).pressureMilliPerDay < 0)
        let ordinary = try #require(live.catalog.stations[lantern]?.marketRules[plan.provisions])
        #expect(open.baseRule(ordinary, for: plan.provisions, in: live.catalog).consumptionMilliPerDay ==
                ordinary.consumptionMilliPerDay + plan.residents)
    }

    @Test func oneBadYearCanRecoverAndOnlyThreeConsecutiveLossesShutterThePlant() throws {
        var game = try OrderTestRun(at: .warning)
        let warning = try #require(game.state.markets[lantern]?.settlement)
        #expect(warning.phase.shifts == 100)
        #expect(warning.history.last?.cause == .competition)
        #expect(warning.history.last?.rivalSales == 3)
        let review = try #require(warning.nextReview)
        try game.send(.advanceTime(to: review))
        #expect(game.state.markets[lantern]?.settlement?.phase == .operating)
        #expect(game.state.markets[lantern]?.settlement?.history.last?.cause == .recovery)
        let reduced = try OrderTestRun(at: .reduced)
        let half = try #require(reduced.state.settlementReports(catalog: reduced.catalog).first { $0.plan.station == lantern })
        #expect(half.residents == 42)
        #expect(half.shift?.outputMilli == 55)
        let closed = try OrderTestRun(at: .closed)
        let plant = try #require(closed.state.markets[lantern]?.settlement)
        #expect(plant.phase == .closed)
        #expect(plant.history.suffix(3).map(\.phase) == [.watch, .reduced, .closed])
        #expect(plant.history.suffix(3).allSatisfy { $0.cause == .competition && $0.rivalSales >= 2 })
        #expect(plant.yearsNeeded == 2 && plant.periods.isEmpty)
        #expect(closed.state.markets[lantern]?.shift(in: game.catalog) == nil)
        #expect(try closed.sleep(0).state == closed.state)
    }

    @Test func independentTenantAndParentShareOnePhysicalBatchWithoutDoubleCharging() throws {
        var game = try OrderTestRun(at: .needle)
        let host = try #require(game.catalog.industries.first { $0.station == needle })
        let plan = try #require(game.catalog.settlements[needle])
        let site = try #require(game.state.markets[needle])
        #expect(site.productionLines(in: game.catalog).count == 1)
        let baseline = try #require(game.state.production(for: host, catalog: game.catalog))
        #expect(baseline.inputMilli == host.inputRate)
        let full = try #require(game.state.production(at: needle, catalog: game.catalog))
        #expect(full.inputMilli == host.inputRate + plan.recipe.inputMilliPerDay)
        game.state.markets[needle]?.listings[host.input] = .init(stock: 0)
        let shortage = try #require(game.state.production(for: host, catalog: game.catalog))
        #expect(shortage.status == .needsInput && shortage.inputMilli == 0)
        #expect(game.state.settlementReports(catalog: game.catalog).first { $0.id == plan.id }?.shift?.outputMilli == 0)
        let rule = try #require(game.catalog.stations[needle]?.marketRules[host.output])
        game.state.markets[needle]?.listings[host.input] = .init(stock: 60)
        game.state.markets[needle]?.listings[host.output] = .init(stock: rule.storageCapacity)
        #expect(game.state.production(for: host, catalog: game.catalog)?.status == .storageLimited)
    }

    @Test func retirementAppliesToUnsignedWorkOnlyAndHiringOpensGateSeats() throws {
        var game = try OrderTestRun(at: .operating)
        let plan = try #require(game.catalog.settlements[lantern])
        let lane = try #require(game.catalog.freightLanes.first { $0.id == "quiet.cutters" })
        #expect(game.state.withdrawn(lane, catalog: game.catalog))
        #expect(!game.state.withdrawn(plan.feed, catalog: game.catalog))
        #expect(!game.state.withdrawn(plan.export, catalog: game.catalog))
        game.state.player.currentStation = works
        let jobs = FreightBoard.posted(for: game.state, catalog: game.catalog)
        #expect(!jobs.offers.contains { $0.lane.id == lane.id })
        let incoming = try #require(game.state.passengerOffers(catalog: game.catalog).first { $0.route.destination == lantern })
        #expect(incoming.news?.contains(plan.name) == true)
        #expect(incoming.parties.contains { $0.seats == 1 && $0.purpose.contains("technicians") })
        guard var ship = game.state.player.boardedShip, var market = game.state.markets[lantern] else {
            Issue.record("Missing destination")
            return
        }
        let signed = try #require(FreightOffer(lane: lane, time: game.now))
        try ship.load([.init(commodity: lane.commodity, quantity: lane.quantity, unitCost: 1)])
        let original = market.listings[lane.commodity]?.stock
        let paid = try market.deliver(signed, from: &ship, catalog: game.catalog)
        #expect(paid?.proceeds == signed.payout(at: game.now))
        #expect(market.listings[lane.commodity]?.stock == (original ?? 0) + lane.quantity)
        let lost = try OrderTestRun(at: .closed)
        #expect(!lost.state.withdrawn(lane, catalog: game.catalog))
        #expect(lost.state.withdrawn(plan.feed, catalog: game.catalog))
        #expect(lost.state.withdrawn(plan.export, catalog: game.catalog))
    }

    @Test func damagedProgressCannotGrantProductionOrRepeatAConstructionPayment() throws {
        let fixture = try OrderTestRun(at: .operating)
        for edit in 0..<6 {
            var bad = fixture
            switch edit {
            case 0: bad.state.markets[lantern]?.settlement?.built = nil
            case 1: bad.state.markets[lantern]?.settlement?.nextReview = fixture.now
            case 2: bad.state.markets[lantern]?.settlement?.periods = []
            case 3: bad.state.markets[lantern]?.settlement?.history = []
            case 4: bad.state.markets[lantern]?.settlement?.openings = Int.max
            default: bad.state.markets[lantern]?.settlement = nil
            }
            #expect(throws: OfflineReconciliationError.self) { try bad.sleep() }
        }
    }
}
