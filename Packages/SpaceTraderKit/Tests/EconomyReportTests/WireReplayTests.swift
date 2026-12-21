import Foundation
import GameContent
import GameCore
import OrbitalMechanics
import Testing
@testable import EconomyReport

/// The probe replays the plan the captain saw, with its own spare-cargo
/// choice. In world seed 3 the Venus printer story is announced on day 1436
/// and cuts machinery from day 1531, so a Mars–Venus load can meet it in
/// flight or during a dock wait.
struct WireReplayTests {
    private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    private let venus = StationID(rawValue: "station.venus-aerostat-exchange")

    /// A Gantry at Mars on `day`, with only the printer story in the calendar.
    private func atMars(on day: Int) throws -> Playthrough {
        var career = Playthrough()
        career.catalog.stories.removeAll { $0.kind != .printer }
        try career.openWire(seed: 3)
        try career.send(.advanceTime(to: GameTime(elapsedSeconds: Int64(day) * EconomyReport.day)))
        let gantry = try #require(career.catalog.hulls[.init(rawValue: "hull.gantry")])
        return career.docked(gantry, at: mars, cash: 3_000_000)
    }

    /// Exactly the units bought, sold at Venus; nothing else aboard is named.
    private func machineryRun(_ career: Playthrough, leaving: GameTime? = nil) throws -> LoadPlan {
        let quote = try planner.quote(destination: venus, burnProfile: .economy, ship: career.ship,
                                      state: career.state, catalog: career.catalog, departure: leaving)
        let plan = try career.state.loadPlan(
            for: quote, buying: [machinery: 24], offer: nil, catalog: career.catalog, planner: planner,
            spareCargo: .selling(CargoDisposal(selling: [machinery: 24]))
        )
        try #require(plan.affordable && plan.plannedSale == CargoDisposal(selling: [machinery: 24]) && plan.forecast.unsold == 0)
        return plan
    }

    private func printer(_ career: Playthrough) -> WorldEvent? {
        career.state.world?.history.first { $0.kind == .printer }
    }

    private func aboard(_ career: Playthrough, _ item: CommodityID) -> Int {
        career.state.player.ownedShips[career.ship]?.cargo[item] ?? 0
    }

    /// The next leg from Venus buys one other good and names only it. Goods
    /// a short sale left aboard must stay aboard, exactly as forecast.
    private func flyOnKeeping(_ career: inout Playthrough, kept: Int) throws {
        let goods = career.catalog.commodities.keys.filter { $0 != machinery }.sorted { $0.rawValue < $1.rawValue }
        let ports = career.catalog.stations.keys.filter { $0 != venus }.sorted { $0.rawValue < $1.rawValue }
        var next: LoadPlan?
        search: for port in ports {
            guard let quote = try? planner.quote(destination: port, burnProfile: .economy, ship: career.ship,
                                                 state: career.state, catalog: career.catalog) else { continue }
            for item in goods {
                let units = min(career.state.maximumOrder(.buy, for: item, catalog: career.catalog), 20)
                let sale = CargoDisposal(selling: [item: units])
                // Every named unit clears; the kept machinery is the only unsold cargo.
                guard units > 0, let plan = try? career.state.loadPlan(
                    for: quote, buying: [item: units], offer: nil, catalog: career.catalog, planner: planner,
                    spareCargo: .selling(sale)
                ), plan.affordable, plan.plannedSale == sale, plan.forecast.unsold == kept, plan.waitSeconds == 0 else { continue }
                next = plan
                break search
            }
        }
        let plan = try #require(next)
        #expect(plan.forecast.manifest.keepExtras == true)
        #expect(!plan.forecast.manifest.forecastSales.contains { $0.basis.commodity == machinery })
        // A default launch would sell the leftover machinery: the forecast
        // the captain saw differs from it, so only the plan's own choice fits.
        let quote = plan.forecast.quote
        let sellAll = try career.state.forecast(quote, catalog: career.catalog, offer: nil, spareCargo: .sell)
        #expect(sellAll.manifest.forecastSales.contains { $0.basis.commodity == machinery })
        try career.execute(plan)
        let receipt = try #require(career.state.ledger.latest)
        #expect(receipt.manifest == plan.forecast.manifest && receipt.realizedNet == plan.forecast.net)
        #expect(!receipt.sales.contains { $0.basis.commodity == machinery })
        #expect(aboard(career, machinery) == kept)
    }

    @Test func spareCargoLeftByAMidFlightStoryStaysAboardOnTheNextPlannedFlight() throws {
        var career = try atMars(on: 1435)
        let plan = try machineryRun(career)
        let arrival = GameTime(elapsedSeconds: plan.forecast.quote.arrivalElapsedSeconds)
        let announced = try #require(career.state.world?.nextAnnouncement)
        try #require(plan.waitSeconds == 0 && announced < arrival)
        try career.execute(plan)

        let story = try #require(printer(career))
        let cut = try #require(story.impacts.first { $0.station == venus && $0.commodity == machinery })
        #expect(story.announcedAt > GameTime(elapsedSeconds: plan.forecast.quote.departureElapsedSeconds))
        #expect(story.begins(cut) < arrival)
        let receipt = try #require(career.state.ledger.latest)
        let sold = receipt.sales.filter { $0.basis.commodity == machinery }.reduce(0) { $0 + $1.basis.quantity }
        // The buyer takes fewer units; the rest stays aboard, unsold.
        #expect(sold > 0 && sold < 24)
        #expect(receipt.realizedNet < plan.forecast.net)
        #expect(aboard(career, machinery) == 24 - sold)
        try flyOnKeeping(&career, kept: 24 - sold)
    }

    @Test func aStoryDuringADockWaitReviewsTheSaleToWhatTheBuyerTakes() throws {
        var career = try atMars(on: 1420)
        let leaving = GameTime(elapsedSeconds: 1440 * EconomyReport.day)
        let plan = try machineryRun(career, leaving: leaving)
        let announced = try #require(career.state.world?.nextAnnouncement)
        try #require(plan.waitSeconds > 0 && announced < leaving)
        try career.execute(plan)

        let story = try #require(printer(career))
        #expect(story.announcedAt < leaving)
        let receipt = try #require(career.state.ledger.latest)
        let sold = receipt.sales.filter { $0.basis.commodity == machinery }.reduce(0) { $0 + $1.basis.quantity }
        // The launch carried the reviewed sale, not the old 24 units, and
        // the receipt sells exactly it.
        #expect(sold > 0 && sold < 24)
        #expect(receipt.manifest.plannedSale == CargoDisposal(selling: [machinery: sold]))
        #expect(receipt.manifest.keepExtras == true)
        #expect(aboard(career, machinery) == 24 - sold)
        try flyOnKeeping(&career, kept: 24 - sold)
    }

    @Test func namedUnitsTheBuyerCannotTakeWithoutNewsStillFail() throws {
        // After the story the buyer takes fewer units. A plan quoted then
        // that still names all 24 was never clearable: no review applies.
        var career = try atMars(on: 1440)
        try #require(printer(career) != nil)
        let quote = try planner.quote(destination: venus, burnProfile: .economy, ship: career.ship,
                                      state: career.state, catalog: career.catalog)
        let plan = try career.state.loadPlan(
            for: quote, buying: [machinery: 24], offer: nil, catalog: career.catalog, planner: planner,
            spareCargo: .selling(CargoDisposal(selling: [machinery: 24]))
        )
        try #require(plan.plannedSale.quantity < 24)
        #expect {
            try career.execute(plan)
        } throws: { error in
            if case ProbeError.inconsistentForecast = error { return true }
            return false
        }
    }
}
