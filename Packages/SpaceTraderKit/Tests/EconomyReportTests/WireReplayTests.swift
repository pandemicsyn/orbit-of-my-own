import Foundation
import GameContent
import GameCore
import OrbitalMechanics
import Testing
@testable import EconomyReport

/// The probe replays the plan the captain saw, with its own spare-cargo
/// choice. With only the printer story in the calendar, world seed 3
/// announces it on day 1436 and cuts Venus machinery from day 1531, so a
/// Mars–Venus load meets it in flight or during a dock wait. The days come
/// from the shipped story calendar: a content change that moves them fails
/// the `#require` premises loudly rather than passing without the story.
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

    /// Machinery a short sale at Venus left aboard after the mid-flight story.
    private func leftAtVenus() throws -> (career: Playthrough, kept: Int) {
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
        return (career, 24 - sold)
    }

    /// True when a launch that sells the whole spare hold, as the probe's
    /// old default departure did, would also sell the kept machinery.
    private func sellAllTakesMachinery(_ career: Playthrough, _ plan: LoadPlan) throws -> Bool {
        let all = try? career.state.forecast(plan.forecast.quote, catalog: career.catalog, offer: plan.offer, spareCargo: .sell)
        return all?.manifest.forecastSales.contains { $0.basis.commodity == machinery } == true
    }

    /// Fly `plan`, which keeps the machinery aboard, and check it lands
    /// exactly as forecast with the machinery still unsold.
    private func flyKeeping(_ career: inout Playthrough, _ plan: LoadPlan, kept: Int) throws {
        #expect(plan.forecast.manifest.keepExtras == true)
        #expect(!plan.forecast.manifest.forecastSales.contains { $0.basis.commodity == machinery })
        try career.execute(plan)
        let receipt = try #require(career.state.ledger.latest)
        #expect(receipt.manifest == plan.forecast.manifest && receipt.realizedNet == plan.forecast.net)
        #expect(!receipt.sales.contains { $0.basis.commodity == machinery })
        #expect(aboard(career, machinery) == kept)
    }

    /// The next leg buys one other good and names only it, to a port whose
    /// buyer would take the machinery on a sell-everything launch.
    private func spotPlanKeeping(_ career: Playthrough, kept: Int) throws -> LoadPlan {
        let goods = career.catalog.commodities.keys.filter { $0 != machinery }.sorted { $0.rawValue < $1.rawValue }
        let ports = career.catalog.stations.keys.filter { $0 != venus }.sorted { $0.rawValue < $1.rawValue }
        for port in ports {
            guard let quote = try? planner.quote(destination: port, burnProfile: .economy, ship: career.ship,
                                                 state: career.state, catalog: career.catalog) else { continue }
            for item in goods {
                let units = min(career.state.maximumOrder(.buy, for: item, catalog: career.catalog), 20)
                let sale = CargoDisposal(selling: [item: units])
                // Every named unit clears; the kept machinery is the only unsold cargo.
                guard units > 0, let plan = try? career.state.loadPlan(
                    for: quote, buying: [item: units], offer: nil, catalog: career.catalog, planner: planner,
                    spareCargo: .selling(sale)
                ), plan.affordable, plan.plannedSale == sale, plan.forecast.unsold == kept, plan.waitSeconds == 0,
                      try sellAllTakesMachinery(career, plan) else { continue }
                return plan
            }
        }
        throw ProbeError.missingContent
    }

    @Test func spareCargoLeftByAMidFlightStoryStaysAboardOnTheNextSpotFlight() throws {
        var (career, kept) = try leftAtVenus()
        let plan = try spotPlanKeeping(career, kept: kept)
        try flyKeeping(&career, plan, kept: kept)
    }

    @Test func aSignedJobKeepsTheLeftoverStockAboardAsItsPlanSays() throws {
        var (career, kept) = try leftAtVenus()
        let desk = FreightDesk(state: career.state, catalog: career.catalog, planner: planner, windows: false, profiles: [.economy])
        // A job's plan keeps spare goods; the old signed departure sold them.
        let plan = try #require(desk.jobs.compactMap(\.best).first {
            // The job hauls another good, so the kept machinery stays spare.
            $0.offer.map { $0.commodity != machinery } == true && $0.affordable && $0.waitSeconds == 0 &&
                (try? sellAllTakesMachinery(career, $0)) == true
        })
        #expect(plan.spareCargo == .keep)
        try flyKeeping(&career, plan, kept: kept)
        #expect(career.state.ledger.latest?.deliveredContract == true)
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
        let next = try spotPlanKeeping(career, kept: 24 - sold)
        try flyKeeping(&career, next, kept: 24 - sold)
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
        // No story is still to come before landing, so only this replay
        // runs: it refuses before buying or launching anything.
        let landing = GameTime(elapsedSeconds: plan.forecast.quote.arrivalElapsedSeconds)
        try #require(career.state.world?.nextAnnouncement.map { $0 >= landing } ?? true)
        let before = career.state
        #expect {
            try career.execute(plan)
        } throws: { error in
            if case ProbeError.inconsistentForecast = error { return true }
            return false
        }
        #expect(career.state == before)
    }

    @Test func aSaleThatNeverClearedIsNotReviewedWhateverTheNews() throws {
        // Quoted before the story, one plan names the 24 units aboard and
        // the Venus buyer takes them all; the other names 30, which never
        // cleared. News that shrinks the buyer's take reviews only the first.
        let career = try atMars(on: 1420)
        let leaving = GameTime(elapsedSeconds: 1440 * EconomyReport.day)
        let quote = try planner.quote(destination: venus, burnProfile: .economy, ship: career.ship,
                                      state: career.state, catalog: career.catalog, departure: leaving)
        func plan(naming units: Int) throws -> LoadPlan {
            try career.state.loadPlan(
                for: quote, buying: [machinery: 24], offer: nil, catalog: career.catalog, planner: planner,
                spareCargo: .selling(CargoDisposal(selling: [machinery: units]))
            )
        }
        let clears = try plan(naming: 24), never = try plan(naming: 30)
        try #require(clears.affordable && clears.plannedSale == CargoDisposal(selling: [machinery: 24]))
        try #require(never.affordable && never.plannedSale == clears.plannedSale)
        let fewer = CargoDisposal(selling: [machinery: 10])
        let moved: (CommodityID) -> Bool = { $0 == machinery }
        #expect(reviewedSale(for: clears, buyerTakes: fewer, shocked: moved) == fewer)
        #expect(reviewedSale(for: never, buyerTakes: fewer, shocked: moved) == nil)
        // The named units alone would pass the review: the quote is what stops it.
        #expect(reviewedSale(chose: CargoDisposal(selling: [machinery: 30]), buyerTakes: fewer, shocked: moved) == fewer)
        // Replayed with the story still to come, it is refused before
        // anything is bought or launched.
        let landing = GameTime(elapsedSeconds: never.forecast.quote.arrivalElapsedSeconds)
        try #require(career.state.world?.nextAnnouncement.map { $0 < landing } == true)
        var flown = career
        #expect {
            try flown.execute(never)
        } throws: { error in
            if case ProbeError.inconsistentForecast = error { return true }
            return false
        }
        #expect(flown.state == career.state)
    }

    /// A Manta at Mars on day 1435 with a party for Venus and one unit of
    /// machinery named for sale there: parties and sale are one selection.
    private func partyAndSale() throws -> (career: Playthrough, plan: LoadPlan) {
        var career = Playthrough()
        career.catalog.stories.removeAll { $0.kind != .printer }
        try career.openWire(seed: 3)
        try career.send(.advanceTime(to: GameTime(elapsedSeconds: 1435 * EconomyReport.day)))
        let manta = try #require(career.catalog.hulls[.init(rawValue: "hull.manta")])
        career = career.docked(manta, at: mars, cash: 3_000_000)
        let desk = PassengerDesk(state: career.state, catalog: career.catalog, planner: planner)
        let party = try #require(desk.departures.first { $0.offer.id == venus }?.now?.cabin)
        let sale = CargoDisposal(selling: [machinery: 1])
        let selection = VoyageSelection(destination: venus, burn: .economy, offer: nil, cabin: party, spareCargo: .selling(sale))
        let plan = try career.state.voyagePlan(selection, buying: [machinery: 1], catalog: career.catalog, planner: planner)
        try #require(plan.affordable && plan.plannedSale == sale && plan.waitSeconds == 0 && party.baggage > 0)
        return (career, plan)
    }

    @Test func aPartyAndANamedSaleLaunchTogetherAndLandAsQuoted() throws {
        var (career, plan) = try partyAndSale()
        // The launch re-quotes the named sale with the parties and their
        // bags aboard, as the launch itself charts the flight: the whole
        // quoted manifest, not only the units the buyer takes.
        var loaded = career
        for order in plan.purchases {
            try loaded.send(.buy(commodity: order.commodity, quantity: order.quantity, station: mars, ship: loaded.ship))
        }
        if plan.forecast.fuelToBuy > 0 {
            try loaded.send(.refuel(units: plan.forecast.fuelToBuy, station: mars, ship: loaded.ship))
        }
        let launch = try loaded.launchForecast(plan)
        #expect(launch.passengers == plan.forecast.manifest.passengers && launch.passengers != nil)
        #expect(launch == plan.forecast.manifest, "\(launch)\n\(plan.forecast.manifest)")
        try career.execute(plan)
        let receipt = try #require(career.state.ledger.latest)
        #expect(receipt.manifest == plan.forecast.manifest && receipt.realizedNet == plan.forecast.net)
        #expect(receipt.manifest.passengers?.booking == plan.cabin && receipt.passengerFare > 0)
        #expect(receipt.sales.filter { $0.basis.commodity == machinery }.reduce(0) { $0 + $1.basis.quantity } == 1)
    }

    @Test func newsRepricesOnlyTheSalesAndKeepsTheParties() throws {
        let expected = try partyAndSale().plan.forecast.manifest
        try #require(expected.passengers != nil && expected.forecastSales.contains { $0.kind == .spot })
        // What the launch loads after a story moved the spot price.
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(expected)) as? [String: Any])
        var sales = try #require(object["forecastSales"] as? [[String: Any]])
        let index = try #require(sales.firstIndex { $0["kind"] as? String == "spot" })
        sales[index]["proceeds"] = try #require(sales[index]["proceeds"] as? Int) - 40
        object["forecastSales"] = sales
        let loaded = try JSONDecoder().decode(FlightManifest.self, from: JSONSerialization.data(withJSONObject: object))
        try #require(loaded != expected && loaded.passengers == expected.passengers)
        // The parties, job, cargo, fuel and fees are the quote's; only the
        // sales are the launch's.
        #expect(repricedManifest(expected, loaded: loaded, reviewed: false) == loaded)
        let reviewed = repricedManifest(expected, loaded: loaded, reviewed: true)
        #expect(reviewed.passengers == expected.passengers && reviewed.keepExtras == true)
        #expect(reviewed.forecastSales == loaded.forecastSales && reviewed.cargo == expected.cargo)
    }

    @Test func onlyNewsForThisCargoHereBeforeArrivalCounts() throws {
        let career = try atMars(on: 1440)
        let story = try #require(printer(career))
        let cut = try #require(story.impacts.first { $0.station == venus && $0.commodity == machinery })
        let begins = story.begins(cut)
        let before = GameTime(elapsedSeconds: story.announcedAt.elapsedSeconds - 1)
        let history = career.state.world?.history ?? []
        let landing = GameTime(elapsedSeconds: begins.elapsedSeconds + 1)
        #expect(wireShock(machinery, at: venus, after: before, before: landing, in: history))
        // Another good, another port, published before the quote, or not
        // yet in effect at arrival: none of these may change a sale.
        #expect(!wireShock(water, at: venus, after: before, before: landing, in: history))
        #expect(!wireShock(machinery, at: mars, after: before, before: landing, in: history))
        #expect(!wireShock(machinery, at: venus, after: story.announcedAt, before: landing, in: history))
        #expect(!wireShock(machinery, at: venus, after: before, before: begins, in: history))
    }

    @Test func aReviewOnlyShrinksGoodsTheNewsMoved() {
        let chose = CargoDisposal(selling: [machinery: 24, water: 10])
        let moved: (CommodityID) -> Bool = { $0 == machinery }
        // The moved good sells fewer units; the other sells as chosen.
        let fewer = CargoDisposal(selling: [machinery: 10, water: 10])
        #expect(reviewedSale(chose: chose, buyerTakes: fewer, shocked: moved) == fewer)
        let none = CargoDisposal(selling: [water: 10])
        #expect(reviewedSale(chose: chose, buyerTakes: none, shocked: moved) == none)
        // Unchanged, an unmoved good that drops, a good that grows or a
        // good the captain never named are not reviews.
        #expect(reviewedSale(chose: chose, buyerTakes: chose, shocked: moved) == nil)
        #expect(reviewedSale(chose: chose, buyerTakes: CargoDisposal(selling: [machinery: 24, water: 4]), shocked: moved) == nil)
        #expect(reviewedSale(chose: chose, buyerTakes: CargoDisposal(selling: [machinery: 30, water: 10]), shocked: { _ in true }) == nil)
        #expect(reviewedSale(chose: chose, buyerTakes: CargoDisposal(selling: [machinery: 10, water: 10, cells: 1]),
                             shocked: { _ in true }) == nil)
    }
}
