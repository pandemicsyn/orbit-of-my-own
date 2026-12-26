import CoreGraphics
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics
import SpriteKit
import SwiftUI
import Testing
@testable import SpaceTrader

struct SpaceTraderTests {
    private let ceres = StationID(rawValue: "station.ceres-mining-one")
    private let shipID = ShipID(rawValue: "ship.player.cicada")
    private let water = CommodityID(rawValue: "commodity.water")
    private let mars = StationID(rawValue: "station.mars-arcadia-exchange")

    @Test @MainActor
    func projectionsReuseOneRevisionAndNeverLeakAcrossEditsOrClockChanges() throws {
        let store = GameStore(scenario: GameContent.coreLoop, repository: nil, clock: FixedClock(now: 0))
        let snapshot = store.forecasts
        let direct = FreightDesk(state: store.state, catalog: store.catalog, planner: store.transferPlanner)
        #expect(snapshot.jobs(to: [mars, mars]) == direct.jobs.filter { $0.offer.destination == mars })
        #expect(snapshot.jobs == direct.jobs)
        #expect(snapshot.recommendations == direct.onward(using: direct.jobs, mixed: TradingForecasts.mixedAdvice).shortlist().map(\.plan))
        #expect(snapshot.buyers(for: water, buying: 2) == direct.buyers(for: water, buying: 2))
        #expect(snapshot.buyers(for: water, buying: 0) == direct.buyers(for: water, buying: 0))
        let order = GameCommand.buy(commodity: water, quantity: 1, station: ceres, ship: shipID)
        var requests = 0
        func draft(_ request: GameCommand) -> FlightProjections {
            store.forecasts.flight(purchase: request, cabin: nil) {
                requests += 1
                return store.preview($0)
            }
        }
        let first = draft(order)
        let same = draft(order)
        #expect(first === same)
        #expect(requests == 1)
        let loaded = try #require(first.loaded)
        #expect(loaded != store.state)
        let route = try #require(first.quote(mars, .standard, at: nil))
        // A bare purchase offers exactly what it buys, as Orders does.
        let predicted = try loaded.forecast(route, catalog: store.catalog,
                                            spareCargo: .sellUnits(CargoDisposal(selling: [water: 1])))
        #expect(first.forecast(route, offer: nil) == predicted)
        #expect(same.forecast(route, offer: nil) == predicted)
        let invalid = GameCommand.buy(commodity: water, quantity: -1, station: ceres, ship: shipID)
        #expect(draft(invalid).loaded == nil)
        #expect(requests == 2)
        #expect(!store.send(invalid).wasAccepted)
        #expect(store.forecasts === snapshot)
        #expect(store.send(order).wasAccepted)
        #expect(store.forecasts !== snapshot)
        #expect(store.state == loaded)
        let revised = store.forecasts
        #expect(store.tick()?.wasAccepted == true)
        #expect(store.forecasts !== revised)
        let later = try #require(draft(order).quote(mars, .standard, at: nil))
        #expect(later.departureElapsedSeconds > route.departureElapsedSeconds)
    }

    @Test @MainActor
    func checkpointsSkipRoutineTicksAndKeepDecisionsAndArrival() throws {
        let repo = MemoryRepository(loadResult: .missing)
        let game = GameStore(scenario: GameContent.coreLoop, repository: repo,
                             clock: FixedClock(now: 10), gameSecondsPerRealSecond: 1)
        for _ in 0..<90 { #expect(game.tick()?.wasAccepted == true) }
        #expect(repo.writes == 0)
        #expect(game.send(.buy(commodity: water, quantity: -1, station: ceres, ship: shipID)).wasAccepted == false)
        #expect(repo.writes == 0)
        #expect(game.send(.buy(commodity: water, quantity: 1, station: ceres, ship: shipID)).wasAccepted)
        #expect(repo.writes == 1)
        #expect(repo.savedEnvelope?.state == game.state)
        #expect(game.send(.depart(destination: mars, burnProfile: .standard, ship: shipID)).wasAccepted)
        let flight = try #require(game.state.activeJourney)
        #expect(repo.writes == 2)
        #expect(game.tick(realSeconds: 3)?.wasAccepted == true)
        #expect(repo.writes == 2)
        #expect(game.tick(realSeconds: Int64.max)?.wasAccepted == true)
        #expect(repo.writes == 3)
        #expect(repo.savedEnvelope?.state.currentTime == flight.arrivesAt)
        #expect(repo.savedEnvelope?.state == game.state)
        #expect(game.send(.advanceTime(to: game.state.currentTime.addingDays(1))).wasAccepted)
        #expect(repo.writes == 4)
    }

    @Test @MainActor
    func manualSaveSamplesClockOnceAndOnlyConfirmsDurableWrites() {
        var time = 10.0
        let clock = FixedClock(now: 100)
        let repo = MemoryRepository(loadResult: .missing)
        let game = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: clock, uptime: { time })
        let window = UUID()
        game.showWindow(window)
        let start = game.state.currentTime.elapsedSeconds
        time += 3.75
        clock.now += 3
        #expect(game.saveNow())
        #expect(repo.savedEnvelope?.state.currentTime.elapsedSeconds == start + 3)
        #expect(repo.savedEnvelope?.savedAtUnixSeconds == clock.now)
        #expect(game.mapClock.value(at: time) == Double(start) + 3.75)
        #expect(repo.writes == 1)
        time += 2
        #expect(game.send(.setPaused(true)).wasAccepted)
        #expect(repo.savedEnvelope?.state.isPaused == true)
        #expect(repo.writes == 2)
        let snapshot = game.state
        time += 44
        repo.failSaves = true
        #expect(!game.saveNow())
        #expect(game.persistenceNotice != nil)
        repo.failSaves = false
        #expect(game.saveNow())
        #expect(game.persistenceNotice == nil)
        #expect(game.state == snapshot)
        #expect(repo.writes == 3)
        #expect(game.send(.setPaused(false)).wasAccepted)
        time += 5
        game.hideWindow(window)
        #expect(repo.writes == 5)
        #expect(repo.savedEnvelope?.state.currentTime.elapsedSeconds == start + 10)
        game.enterBackground()
        #expect(repo.writes == 5)
        let draft = GameStore(scenario: GameContent.newCareer, repository: repo, clock: clock)
        #expect(!draft.saveNow())
        #expect(repo.writes == 5)
    }

    @Test @MainActor
    func arrivalComparisonsAreReadOnlyAndASaleUpdatesTheSameRunOnce() throws {
        let clock = FixedClock(now: 50)
        let repo = MemoryRepository(loadResult: .missing)
        let game = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: clock)
        let nav = GameNavigation()
        nav.reconcile(NavigationContext(game))
        #expect(game.send(.depart(destination: mars, burnProfile: .standard, ship: shipID)).wasAccepted)
        nav.reconcile(NavigationContext(game))
        let flight = try #require(game.state.activeJourney)
        #expect(game.forecasts.arrival == nil)
        #expect(game.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        nav.reconcile(NavigationContext(game))
        #expect(nav.tab == .ledger)
        let before = game.state
        let desk = game.forecasts
        let report = try #require(desk.arrival)
        #expect(report.id == flight.id)
        #expect(report.offered > 0)
        #expect(report.bidMargin < 0)
        // Selling everything loses money, but the water alone sells above cost.
        #expect(!report.defaultKeepAboard)
        #expect(report.defaultSelection == CargoDisposal(selling: [water: 2]))
        #expect(report.dueAt == nil)
        let paid = game.preview(report.sale)
        #expect(paid.result.wasAccepted)
        let comparison = desk.afterSelling(report.id) { paid }
        // Rank on the state after the full sale. A job that would buy back
        // goods sold here is shown with those goods kept instead, and every
        // option is ranked and filtered on its flight plus its sale here.
        let raw = try #require(comparison.selling)
        let after = raw.shortlist()
        let shown = comparison.shortlist()
        #expect(!shown.isEmpty)
        // A profit is on offer here, so no loss is shown beside it.
        try #require(shown.contains { $0.net > 0 })
        #expect(shown.allSatisfy { $0.net > 0 })
        let ranked = comparison.ranked(.balanced, sell: true)
        // This arrival has a machinery job that would buy back the crate.
        let variants = ranked.filter { !raw.candidates.contains($0.plan) }
        #expect(!variants.isEmpty)
        for option in variants {
            let twin = try #require(raw.candidates.first {
                $0.offer?.id == option.plan.offer?.id && $0.destination == option.plan.destination &&
                    $0.forecast.quote.burnProfile == option.plan.forecast.quote.burnProfile &&
                    $0.forecast.quote.departureElapsedSeconds == option.plan.forecast.quote.departureElapsedSeconds
            })
            #expect(option.partialSale && option.rebuys.isEmpty)
            #expect(option.net > OnwardOption(twin, sale: comparison.sale, seats: 0).net)
            #expect(!ranked.contains { $0.plan == twin })
        }
        for option in ranked where raw.candidates.contains(option.plan) { #expect(option.sale == comparison.sale) }
        let alternate = desk.afterSelling(report.id) {
            Issue.record("Changing the ranking unexpectedly ran the sale again")
            return paid
        }.shortlist(.spot)
        #expect(alternate.allSatisfy { $0.plan.isSpot && $0.plan.affordable && $0.sale != nil })
        let retained = desk.recommendations
        let sold = FreightDesk(state: paid.state, catalog: game.catalog, planner: game.transferPlanner)
        #expect(after == sold.onward(using: sold.jobs, mixed: TradingForecasts.mixedAdvice).keeping.shortlist())
        let kept = FreightDesk(state: before, catalog: game.catalog, planner: game.transferPlanner)
        #expect(retained == kept.onward(using: kept.jobs, mixed: TradingForecasts.mixedAdvice).shortlist().map(\.plan))
        #expect(comparison.shortlist(sell: false).map(\.plan) == retained)
        #expect(comparison.sale?.proceeds == paid.state.player.credits - before.player.credits)
        #expect(desk.accounts.recent.last?.net == report.receipt.realizedNet)
        #expect(before == game.state)
        game.dismissArrivalSummary()
        #expect(!nav.reconcile(NavigationContext(game)))
        #expect(game.forecasts.arrival == report)
        #expect(game.send(report.sale).wasAccepted)
        #expect(game.forecasts.arrival?.aboard == report.aboard - report.offered)
        #expect(game.forecasts.accounts.balance == desk.accounts.balance + report.bidTotal)
        #expect(game.forecasts.accounts.recent.count == 1)
        #expect(game.forecasts.accounts.recent.last?.net == report.netAfterSale)
        #expect(game.forecasts.recommendations == after)
        #expect(repo.savedEnvelope?.state == paid.state)
        #expect(!game.send(report.sale).wasAccepted)
        #expect(game.state == paid.state)
    }

    /// Beta 22: a full Pipit lands at Vesta on day 30. Next loads must lead
    /// with the carry-on passenger, not with losses on the cargo aboard.
    @Test @MainActor
    func aFullPipitAtVestaLeadsNextLoadsWithTheCarryOnPassenger() throws {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let game = GameStore(scenario: scenario, repository: nil, clock: FixedClock(now: 0))
        var license = try #require(game.catalog.registry?.draft())
        license.origin = .ownName
        try #require(game.send(.signLicense(license)).wasAccepted)
        let ship = try #require(game.state.player.activeShip)
        let vesta = StationID(rawValue: "station.vesta-quiet-works")
        let machinery = CommodityID(rawValue: "commodity.machinery")
        try #require(game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let party = try #require(game.forecasts.passengers.offers.first { $0.id == vesta })
        let rafi = try #require(party.parties.first { $0.lead.name == "Rafi Haddad" })
        let booking = try #require(party.reserving([rafi.id]))
        try #require(game.send(.carryPassengers(booking, burn: .express, maximumFuelCost: 10_000, ship: ship)).wasAccepted)
        let flight = try #require(game.state.activeJourney)
        try #require(game.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        #expect(game.state.player.boardedShip?.cargo == [water: 6, machinery: 1])

        let before = game.state
        let best = try #require(game.forecasts.advice.shortlist().first)
        #expect(best.work == .cabin && best.reviewOnly && best.net == 521)
        #expect(best.plan.destination == ceres && best.plan.cabin?.parties.map(\.lead.name) == ["Mira Sen"])
        #expect(game.forecasts.recommendations.first == best.plan)
        #expect(game.forecasts.advice.shortlist().allSatisfy { $0.net > 0 })
        // The planner intent carries the party for review. Nothing is booked.
        let intent = PlannerIntent(best.plan)
        #expect(intent.cabin == best.plan.cabin && intent.destination == ceres && intent.boardingTime == nil)

        // The arrival ledger prices both choices without selling.
        let report = try #require(game.forecasts.arrival)
        let both = game.forecasts.afterSelling(report.id) { game.preview(report.sale) }
        #expect(both.shortlist(sell: false).first?.plan == best.plan)
        #expect(both.keepAdvantage().map { $0 == best.net - (both.shortlist(sell: true).first?.net ?? 0) } == true)
        #expect(both.shortlist(.perTrip, sell: true).allSatisfy { $0.work != .freight || $0.rebuys.isEmpty })
        #expect(game.state == before)
    }

    /// The same full Pipit at Vesta, Keep all, no plan yet: following the
    /// first Spot resale of the cargo aboard plans exactly its burn, port
    /// and quoted units, floored at the quote, through a reload and into
    /// the approval. Nothing is widened or cleared.
    @Test @MainActor
    func aResaleOfCargoAboardKeepsItsExactSaleWithNoPlanYet() throws {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let game = GameStore(scenario: scenario, repository: nil, clock: FixedClock(now: 0))
        var license = try #require(game.catalog.registry?.draft())
        license.origin = .ownName
        try #require(game.send(.signLicense(license)).wasAccepted)
        let ship = try #require(game.state.player.activeShip)
        let vesta = StationID(rawValue: "station.vesta-quiet-works")
        try #require(game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let party = try #require(game.forecasts.passengers.offers.first { $0.id == vesta })
        let rafi = try #require(party.parties.first { $0.lead.name == "Rafi Haddad" })
        try #require(game.send(.carryPassengers(try #require(party.reserving([rafi.id])), burn: .express,
                                                maximumFuelCost: 10_000, ship: ship)).wasAccepted)
        try #require(game.send(.advanceTime(to: try #require(game.state.activeJourney).arrivesAt)).wasAccepted)
        #expect(game.voyageDraft == nil)
        let resale = try #require(game.forecasts.advice.shortlist(.spot, sell: false).first {
            $0.plan.offer == nil && $0.plan.cabin == nil && $0.plan.purchases.isEmpty && $0.plan.spareCargo != .keep
        }, "A Spot resale of the cargo aboard")
        // The quote's sale is its exact units, never "every free unit".
        let sale = try #require(PlannerIntent(resale.plan).sale)
        let units = try #require(sale.units, "\(sale)")
        #expect(units == resale.plan.plannedSale)
        #expect(game.proposeVoyage(PlannerIntent(resale.plan)) == nil)
        let stop = try #require(game.voyageDraft?.first)
        #expect(stop.port == resale.plan.destination && stop.burn == resale.plan.forecast.quote.burnProfile)
        #expect(stop.disposition == sale && stop.minimumSpotProceeds != nil, "\(stop.disposition) vs \(sale)")
        #expect(stop.saleUnits == units)
        let reloaded = try JSONDecoder().decode(GameState.self, from: JSONEncoder().encode(game.state))
        #expect(reloaded.voyagePlan(for: ship)?.itinerary.stops.first?.disposition == sale)
        let approval = try game.planAuthorization(.approve(legs: 1)).get()
        let leg = try #require(approval.legs.first)
        #expect(leg.floor != nil && leg.sale == sale.units?.units, "\(String(describing: leg.sale))")
    }

    @Test @MainActor
    func speedChangesAccountForPartialTicksAndClampTheLastFrame() throws {
        var uptime = 12.0
        let store = GameStore(
            scenario: GameContent.coreLoop, repository: nil, clock: FixedClock(now: 500),
            gameSecondsPerRealSecond: 86_400, uptime: { uptime }
        )
        store.send(.depart(destination: mars, burnProfile: .standard, ship: shipID))
        let trip = try #require(store.state.activeJourney)
        store.startClock()
        let initial = trip.departedAt.elapsedSeconds
        uptime += 0.25
        store.setClockSpeed(.x100)
        #expect(store.state.currentTime.elapsedSeconds == initial + 21_600)
        uptime += 0.125
        let beforeChange = store.mapClock.value(at: uptime)
        store.setClockSpeed(.x4)
        #expect(store.state.currentTime.elapsedSeconds == initial + 21_600 + 1_080_000)
        #expect(store.mapClock.value(at: uptime) == beforeChange)
        uptime += 0.5
        store.setClockSpeed(.x10)
        #expect(store.mapClock.value(at: uptime) == beforeChange + 172_800)
        uptime += 70
        #expect(store.mapClock.value(at: uptime) == Double(trip.arrivesAt.elapsedSeconds))
        store.stopClock()
        #expect(store.state.currentTime == trip.arrivesAt)
        #expect(store.arrivalSummary?.station == mars)
        #expect(store.clockSpeed == .x1)
        #expect(store.lastEvents.count == 1)
        #expect(store.mapClock.rate == 0)
    }

    @Test @MainActor
    func suspendedFlightMatchesRelaunchAtBaseSpeedAndArrivesOnlyOnce() throws {
        let clock = FixedClock(now: 10_000)
        let repository = MemoryRepository(loadResult: .missing)
        let store = GameStore(
            scenario: GameContent.coreLoop, repository: repository, clock: clock, uptime: { 12 }
        )
        store.send(.depart(destination: mars, burnProfile: .standard, ship: shipID))
        let journey = try #require(store.state.activeJourney)
        store.startClock()
        store.setClockSpeed(.x100)
        store.enterBackground()
        repository.loadResult = .loaded(try #require(repository.savedEnvelope))
        let halfway = (journey.arrivesAt.elapsedSeconds - journey.departedAt.elapsedSeconds) / (2 * 86_400)
        clock.now += halfway
        store.enterBackground()
        store.startClock()
        let relaunched = GameStore(
            scenario: GameContent.coreLoop, repository: repository, clock: clock
        )
        #expect(store.state == relaunched.state)
        #expect(store.state.activeJourney == journey)
        #expect(store.state.currentTime.elapsedSeconds == journey.departedAt.elapsedSeconds + halfway * 86_400)
        #expect(store.clockSpeed == .x1)
        #expect(store.mapClock.seconds == Double(store.state.currentTime.elapsedSeconds))

        store.enterBackground()
        clock.now += 500
        store.startClock()
        #expect(store.state.activeJourney == nil)
        #expect(store.arrivalSummary?.arrivedAt == journey.arrivesAt)
        #expect(store.lastEvents.count == 1)
        #expect(store.state.currentTime == journey.arrivesAt)
        store.dismissArrivalSummary()
        store.enterBackground()
        clock.now += 1
        store.startClock()
        #expect(store.arrivalSummary == nil)
        #expect(store.lastEvents.isEmpty)
        store.stopClock()
    }

    @Test @MainActor
    func previewScrubsInBothDirectionsWithoutTouchingTheVoyage() throws {
        let store = makeStore()
        let original = store.state
        let plan = try store.transferPlanner.quote(
            destination: mars, burnProfile: .standard, ship: shipID,
            state: original, catalog: store.catalog
        )
        let playing = FlightPreview(quote: plan, playing: true, uptime: 0)
        #expect(abs(playing.progress(at: 6) - 0.5) < 1e-9)
        #expect(playing.progress(at: 100) == 1)

        let scene = SystemMapScene(size: CGSize(width: 390, height: 290))
        func seek(_ fraction: Double) {
            let preview = FlightPreview(quote: plan, progress: fraction, playing: false)
            scene.configure(
                catalog: store.catalog, elapsedSeconds: plan.departureElapsedSeconds,
                origin: ceres, destination: mars, quote: plan, clock: preview.clock, preview: true
            )
        }
        seek(0)
        let marker = try #require(scene.childNode(withName: SystemMapScene.shipNodeName))
        let origin = try #require(store.catalog.stations[ceres]?.body)
        let departure = try #require(scene.childNode(withName: SystemMapScene.bodyNodeName(origin)))
        #expect(marker.position == departure.position)
        let initialBearing = marker.zRotation
        seek(0.35)
        let midflight = marker.position
        seek(0.85)
        #expect(marker.position != midflight)
        #expect(abs(marker.zRotation - initialBearing) > 0.2)
        let line = try #require(scene.childNode(withName: SystemMapScene.flownNodeName) as? SKShapeNode)
        let point = try #require(line.path?.currentPoint)
        #expect(hypot(marker.position.x - point.x, marker.position.y - point.y) < 6)
        seek(0.35)
        #expect(marker.position == midflight)
        #expect(scene.childNode(withName: SystemMapScene.shipNodeName) === marker)

        scene.size = CGSize(width: 820, height: 720)
        seek(1)
        let arrivalShip = try #require(scene.childNode(withName: SystemMapScene.shipNodeName))
        let intercept = try #require(scene.childNode(withName: SystemMapScene.arrivalInterceptNodeName))
        let target = try #require(store.catalog.stations[mars]?.body)
        let planet = try #require(scene.childNode(withName: SystemMapScene.bodyNodeName(target)))
        #expect(arrivalShip.position == intercept.position)
        #expect(hypot(planet.position.x - intercept.position.x, planet.position.y - intercept.position.y) < 0.001)
        #expect(scene.station(at: planet.position) == mars)
        #expect(store.state == original)
    }

    @Test @MainActor
    func deliveryMarginsKeepTheSignAndIncludeExactCutoffs() {
        let cutoff = GameTime(elapsedSeconds: 9 * 86_400)
        func margin(_ gap: Int64) -> DeliveryMargin {
            DeliveryMargin(arriving: GameTime(elapsedSeconds: cutoff.elapsedSeconds - gap), by: cutoff)
        }
        #expect(margin(2 * 86_400 + 3_600).label == "+2d 1h spare")
        #expect(margin(-86_400).label == "−1d 0h late")
        #expect(margin(-3599).label == "−59m late")
        #expect(margin(60).label == "+1m spare")
        #expect(margin(1).label == "+1s spare")
        #expect(margin(0).label == "At cutoff")
        #expect(margin(-1).label == "−1s late")
    }

    @Test @MainActor
    func deliveryReadoutUsesTheLoadedQuoteAndDistinguishesSigningFromArrival() throws {
        let game = makeStore()
        let job = try #require(game.state.board.offers.first { $0.lane.id == .arcadiaCoolant })
        let id = CommodityID(rawValue: "commodity.machinery")
        #expect(game.send(.sell(commodity: id, quantity: 1, station: ceres, ship: shipID)).wasAccepted)
        let loaded = game.preview(.buy(commodity: water, quantity: 8, station: ceres, ship: shipID)).state
        let flights = game.transferPlanner.routes(from: loaded, to: mars, catalog: game.catalog, windows: false)
        var q = try #require(flights.first { $0.burnProfile == .economy })
        let express = try #require(flights.first { $0.burnProfile == .express })
        let now = try #require(MissionTiming(job, flight: q))
        #expect(now.margin.seconds == job.dueAt.elapsedSeconds - q.arrivalElapsedSeconds)
        #expect(now.tier == "Base pay")
        #expect(MissionTiming(job, flight: express)?.tier == "Priority +310 cr")
        #expect(MissionTiming(nil, flight: q) == nil)
        q.arrivalElapsedSeconds = job.priorityBy.elapsedSeconds
        #expect(MissionTiming(job, flight: q)?.tier == "Priority +310 cr")
        q.arrivalElapsedSeconds += 1
        #expect(MissionTiming(job, flight: q)?.tier == "Early +130 cr")
        q.arrivalElapsedSeconds = job.dueAt.elapsedSeconds
        #expect(MissionTiming(job, flight: q)?.margin.label == "At cutoff")
        #expect(MissionTiming(job, flight: q)?.tier == "Base pay")
        q.arrivalElapsedSeconds += 1
        #expect(MissionTiming(job, flight: q)?.margin.label == "−1s late")
        #expect(MissionTiming(job, flight: q)?.tier == "Missed deadline")
        q.departureElapsedSeconds = job.acceptUntil.elapsedSeconds + 1
        q.arrivalElapsedSeconds = job.dueAt.elapsedSeconds - 1
        #expect(MissionTiming(job, flight: q)?.tier == "Closed at launch")
        q.feasibility = .exceedsTankCapacity
        #expect(MissionTiming(job, flight: q) == nil)
        q = express
        q.destination = q.origin
        #expect(MissionTiming(job, flight: q) == nil)
    }

    @Test @MainActor
    func rehearsalKeepsTheLoadedCostsAndBonusTiersWhileLiveOffersExpire() throws {
        let game = makeStore()
        let offer = try #require(game.state.board.offers.first { $0.destination == mars })
        let spare = CommodityID(rawValue: "commodity.machinery")
        game.send(.sell(commodity: spare, quantity: 1, station: ceres, ship: shipID))
        let loaded = game.preview(.buy(commodity: water, quantity: 8, station: ceres, ship: shipID)).state
        let options = game.transferPlanner.routes(from: loaded, to: mars, catalog: game.catalog, windows: false)
        let comparison = FlightComparison(options: options, loaded: loaded, offer: offer, catalog: game.catalog)
        let economy = try #require(options.first { $0.burnProfile == .economy })
        let express = try #require(options.first { $0.burnProfile == .express })
        let preview = FlightPreview(quote: economy, playing: false, comparison: comparison)
        let sampled = preview.seeking(0.6, playing: false)
        let expiry = GameTime(elapsedSeconds: offer.acceptUntil.elapsedSeconds + 1)
        #expect(game.send(.advanceTime(to: expiry)).wasAccepted)
        #expect(!game.state.board.offers.contains(offer))
        let now = game.state
        let fast = try #require(sampled.changingBurn(to: express))
        #expect(abs(fast.progress(at: 0) - 0.6) < 0.0001)
        #expect(GameTimeText.percentComplete(fast.progress(at: 0)) == 60)
        #expect(GameTimeText.percentComplete(0.999_999) == 99)
        #expect(GameTimeText.percentComplete(1) == 100)
        #expect(fast.comparison?.forecasts[.economy]?.net == 448)
        #expect(fast.comparison?.forecasts[.standard]?.net == 438)
        #expect(fast.comparison?.forecasts[.express]?.net == 408)
        #expect(fast.comparison?.availableCredits == 1_861)
        #expect(fast.comparison?.forecasts[.express]?.manifest.contract == offer)
        #expect(offer.terms(at: GameTime(elapsedSeconds: economy.arrivalElapsedSeconds))?.cutoff == offer.dueAt)
        #expect(offer.terms(at: GameTime(elapsedSeconds: express.arrivalElapsedSeconds))?.cutoff == offer.priorityBy)
        #expect(game.state == now)
        #expect(game.state.player.ownedShips[shipID]?.cargo[water] == 2)
        #expect(!game.send(.signAndDepart(offer: offer.id, burnProfile: .express, ship: shipID)).wasAccepted)
        #expect(game.state == now)
    }

    @Test @MainActor
    func futureWindowForecastIsReadOnlyAndMatchesTheActualWait() throws {
        let store = makeStore()
        let state = store.state
        let earth = StationID(rawValue: "station.earth-luna-gateway")
        func current(_ departure: GameTime? = nil) throws -> TransferQuote {
            try store.transferPlanner.quote(
                destination: earth, burnProfile: .economy, ship: shipID,
                state: store.state, catalog: store.catalog, departure: departure
            )
        }
        let now = try current()
        let date = GameTime(elapsedSeconds: try #require(now.nextEfficientDepartureElapsedSeconds))
        let forecast = try current(date)
        #expect(forecast.fuelRequired < now.fuelRequired)
        #expect(date.elapsedSeconds.isMultiple(of: 3_600))
        #expect(try current(GameTime(elapsedSeconds: state.currentTime.elapsedSeconds + 86_400))
            .nextEfficientDepartureElapsedSeconds == date.elapsedSeconds)
        let faster = try store.transferPlanner.quote(
            destination: earth, burnProfile: .express, ship: shipID,
            state: state, catalog: store.catalog, departure: date
        )
        let preview = FlightPreview(quote: forecast, playing: true, uptime: 4)
        let changed = try #require(preview.changingBurn(to: faster, at: 7))
        #expect(changed.quote.departureElapsedSeconds == date.elapsedSeconds)
        #expect(changed.quote.arrivalElapsedSeconds < forecast.arrivalElapsedSeconds)
        #expect(abs(changed.progress(at: 7) - preview.progress(at: 7)) < 1e-9)
        #expect(changed.progress(at: 8) > changed.progress(at: 7))
        let paused = FlightPreview(quote: faster, progress: 0.73, playing: false, uptime: 7)
        let back = try #require(paused.changingBurn(to: forecast, at: 12))
        #expect(abs(back.progress(at: 24) - 0.73) < 1e-9)
        #expect(paused.changingBurn(to: now, at: 12) == nil)
        #expect(store.state == state)
        #expect(store.send(.advanceTime(to: date)).wasAccepted)
        #expect(try current() == forecast)
    }

    @Test @MainActor
    func systemMapContainsBodiesAndPlannedRoute() throws {
        let store = makeStore()
        let plan = try #require(feasiblePlan(in: store))
        let quote = try store.transferPlanner.quote(
            destination: plan.destination,
            burnProfile: plan.profile,
            ship: shipID,
            state: store.state,
            catalog: store.catalog
        )
        let scene = SystemMapScene(size: CGSize(width: 1_200, height: 800))
        scene.configure(
            catalog: store.catalog,
            elapsedSeconds: store.state.currentTime.elapsedSeconds,
            origin: ceres,
            destination: plan.destination,
            quote: quote
        )

        #expect(scene.childNode(withName: SystemMapScene.sunNodeName) != nil)
        for body in store.catalog.bodies.keys {
            #expect(scene.childNode(withName: SystemMapScene.bodyNodeName(body)) != nil)
            #expect(scene.childNode(withName: SystemMapScene.orbitNodeName(body)) != nil)
        }
        #expect(scene.childNode(withName: SystemMapScene.routeNodeName) != nil)
        let intercept = try #require(
            scene.childNode(withName: SystemMapScene.arrivalInterceptNodeName)
        )

        scene.configure(
            catalog: store.catalog,
            elapsedSeconds: quote.arrivalElapsedSeconds,
            origin: ceres,
            destination: plan.destination,
            quote: quote
        )
        let destinationBody = try #require(store.catalog.stations[plan.destination]?.body)
        let bodyAtArrival = try #require(
            scene.childNode(withName: SystemMapScene.bodyNodeName(destinationBody))
        )
        let interceptAtArrival = try #require(
            scene.childNode(withName: SystemMapScene.arrivalInterceptNodeName)
        )
        #expect(hypot(
            bodyAtArrival.position.x - interceptAtArrival.position.x,
            bodyAtArrival.position.y - interceptAtArrival.position.y
        ) < 0.001)
        #expect(intercept.position != .zero)

        _ = store.send(.depart(
            destination: plan.destination,
            burnProfile: plan.profile,
            ship: shipID
        ))
        let journey = try #require(store.state.activeJourney)
        scene.configure(
            catalog: store.catalog,
            elapsedSeconds: store.state.currentTime.elapsedSeconds,
            origin: journey.origin,
            destination: journey.destination,
            journey: journey
        )
        #expect(scene.childNode(withName: SystemMapScene.shipNodeName) != nil)

        scene.configure(
            catalog: store.catalog,
            elapsedSeconds: journey.arrivesAt.elapsedSeconds,
            origin: journey.origin,
            destination: journey.destination,
            journey: journey
        )
        let shipAtArrival = try #require(
            scene.childNode(withName: SystemMapScene.shipNodeName)
        )
        let finalIntercept = try #require(
            scene.childNode(withName: SystemMapScene.arrivalInterceptNodeName)
        )
        #expect(hypot(
            shipAtArrival.position.x - finalIntercept.position.x,
            shipAtArrival.position.y - finalIntercept.position.y
        ) < 0.001)
    }

    @Test @MainActor
    func previewMovesEvenTheSlowOuterPlanetsOnTheSameClock() throws {
        let store = makeStore()
        let original = store.state
        let neptune = StationID(rawValue: "station.neptune-far-sound")
        let plan = try store.transferPlanner.quote(
            destination: neptune, burnProfile: .economy, ship: shipID,
            state: original, catalog: store.catalog
        )
        let month = 30.0 * 86_400
        try #require(Double(plan.flightDurationSeconds) > month)
        let scene = SystemMapScene(size: CGSize(width: 1_200, height: 880))
        let planets = ["jupiter", "saturn", "neptune"].map { CelestialBodyID(rawValue: "body." + $0) }
        func positions(after elapsed: Double) throws -> [CGPoint] {
            let preview = FlightPreview(quote: plan, progress: elapsed / Double(plan.flightDurationSeconds), playing: false)
            scene.configure(catalog: store.catalog, elapsedSeconds: plan.departureElapsedSeconds,
                            origin: ceres, destination: neptune, quote: plan, clock: preview.clock, preview: true)
            return try planets.map { id in
                let sprite = try #require(scene.childNode(withName: SystemMapScene.bodyNodeName(id)))
                let body = try #require(store.catalog.bodies[id])
                let position = try #require(OrbitalPositionCalculator.position(
                    for: body.orbit, atDisplaySeconds: Double(plan.departureElapsedSeconds) + elapsed
                ))
                // The map compresses radius but preserves bearing. Even a
                // sub-icon change in position must track the preview clock.
                let bearing = atan2(position.yAstronomicalUnits, position.xAstronomicalUnits)
                // SpriteKit stores node coordinates at single precision.
                let delta = atan2(sprite.position.y, sprite.position.x) - bearing
                #expect(abs(atan2(sin(delta), cos(delta))) < 1e-6)
                return sprite.position
            }
        }
        let start = try positions(after: 0)
        let later = try positions(after: month)
        let movement = zip(start, later).map { hypot($0.x - $1.x, $0.y - $1.y) }
        #expect(movement[0] > movement[1] && movement[1] > movement[2])
        #expect(movement[2] > 1 && movement[2] < 2)
        let finish = try positions(after: Double(plan.flightDurationSeconds))
        let preview = FlightPreview(quote: plan, playing: false)
        for (index, id) in planets.enumerated() {
            let orbit = try #require(store.catalog.bodies[id]?.orbit)
            let travel = try #require(preview.degreesTravelled(by: orbit))
            let angle = atan2(finish[index].y, finish[index].x) - atan2(start[index].y, start[index].x)
            #expect(abs(angle * 180 / .pi - travel) < 0.0001)
        }
        #expect(try positions(after: 0) == start)
        #expect(store.state == original)
    }

    @Test @MainActor
    func previewCountsCompleteOrbitsAndCrossingsThroughZero() throws {
        let store = makeStore()
        var plan = try store.transferPlanner.quote(
            destination: StationID(rawValue: "station.neptune-far-sound"), burnProfile: .economy,
            ship: shipID, state: store.state, catalog: store.catalog
        )
        let orbit = KeplerOrbit(radiusAstronomicalUnits: 1, periodSeconds: 400, phaseAtEpochRadians: 1.75 * .pi)
        plan.departureElapsedSeconds = 0
        for (duration, expected) in [(100, 90.0), (400, 360.0), (900, 810.0)] {
            plan.flightDurationSeconds = Int64(duration)
            plan.arrivalElapsedSeconds = Int64(duration)
            let preview = FlightPreview(quote: plan, progress: 0.25, playing: false)
            let travel = try #require(preview.degreesTravelled(by: orbit))
            #expect(abs(travel - expected) < 1e-8)
        }
    }

    @Test(arguments: ["callisto-freeport", "titan-stillwater", "neptune-far-sound"]) @MainActor
    func outerTransferKeepsScaleAndLabelsStableInASmallChart(_ name: String) throws {
        let store = makeStore()
        let port = StationID(rawValue: "station." + name)
        let target = try #require(store.catalog.stations[port]?.body)
        let scene = SystemMapScene(size: CGSize(width: 375, height: 256))
        let bounds = CGRect(x: -187.5, y: -128, width: 375, height: 256)
        var firstPlanet: SKNode?
        var originalExtent: CGFloat?
        for day: Int64 in [12, 4_942, 4_943] {
            let time = GameTime(elapsedSeconds: day * 86_400)
            let quote = try store.transferPlanner.quote(
                destination: port, burnProfile: .economy, ship: shipID,
                state: store.state, catalog: store.catalog, departure: time
            )
            scene.configure(
                catalog: store.catalog, elapsedSeconds: time.elapsedSeconds, origin: ceres,
                destination: port, quote: quote
            )
            let planet = try #require(scene.childNode(withName: SystemMapScene.bodyNodeName(target)))
            let orbit = try #require(scene.childNode(withName: SystemMapScene.orbitNodeName(target)) as? SKShapeNode)
            let width = try #require(orbit.path?.boundingBox.width)
            if let firstPlanet, let originalExtent {
                #expect(firstPlanet === planet)
                // Short powered arcs stay inside the outer system. Changing
                // departure dates must not make the chart jump in scale.
                #expect(abs(width - originalExtent) < 0.01)
            } else {
                firstPlanet = planet
                originalExtent = width
            }
            let track = try #require(scene.childNode(withName: SystemMapScene.routeNodeName) as? SKShapeNode)
            #expect(bounds.contains(try #require(track.path?.boundingBox)))
            var occupied: [CGRect] = []
            for id in store.catalog.bodies.keys {
                let label = try #require(scene.childNode(withName: SystemMapScene.bodyLabelNodeName(id)))
                if id == target {
                    #expect(!label.isHidden)
                    #expect((label as? SKLabelNode)?.text == store.catalog.chartName(port))
                    #expect(scene.station(at: label.position) == port)
                }
                guard !label.isHidden else { continue }
                let box = label.calculateAccumulatedFrame()
                #expect(bounds.contains(box))
                #expect(!occupied.contains(where: { $0.intersects(box) }))
                occupied.append(box)
            }
        }
    }

    @Test @MainActor
    func systemMapInterpolatesBetweenSimulationTicksWithoutRebuildingBodies() throws {
        let store = makeStore()
        let earth = CelestialBodyID(rawValue: "body.earth")
        let scene = SystemMapScene(size: CGSize(width: 1_200, height: 800))
        scene.configure(
            catalog: store.catalog,
            elapsedSeconds: store.state.currentTime.elapsedSeconds,
            origin: ceres,
            destination: nil,
            simulationSecondsPerRealSecond: 86_400
        )

        scene.update(10)
        let body = try #require(scene.childNode(withName: SystemMapScene.bodyNodeName(earth)))
        let startingPosition = body.position
        scene.update(10.5)

        #expect(body.position != startingPosition)

        scene.configure(
            catalog: store.catalog,
            elapsedSeconds: store.state.currentTime.elapsedSeconds + 86_400,
            origin: ceres,
            destination: nil,
            simulationSecondsPerRealSecond: 86_400
        )
        let bodyAfterTick = try #require(
            scene.childNode(withName: SystemMapScene.bodyNodeName(earth))
        )
        #expect(bodyAfterTick === body)
    }

    @Test @MainActor
    func defaultStoreTradesRefuelsDepartsAndEmitsArrival() throws {
        let store = makeStore()
        let creditsBefore = store.state.player.credits
        let cargoBefore = store.state.player.ownedShips[shipID]?.cargo[water] ?? 0

        let trade = store.send(.buy(
            commodity: water,
            quantity: 1,
            station: ceres,
            ship: shipID
        ))
        #expect(trade == .accepted(.bought(commodity: water, quantity: 1, totalCredits: 15)))
        #expect(store.state.player.credits == creditsBefore - 15)
        #expect(store.state.player.ownedShips[shipID]?.cargo[water] == cargoBefore + 1)

        let fuelBefore = try #require(store.state.player.ownedShips[shipID]?.fuel)
        let refuel = store.send(.refuel(units: 1, station: ceres, ship: shipID))
        #expect(refuel == .accepted(.refueled(ship: shipID, units: 1, totalCredits: 14)))
        #expect(store.state.player.ownedShips[shipID]?.fuel == fuelBefore + 1)

        let remaining = try #require(store.state.player.ownedShips[shipID]).fuelCapacity
            - (store.state.player.ownedShips[shipID]?.fuel ?? 0)
        if remaining > 0 {
            _ = store.send(.refuel(units: remaining, station: ceres, ship: shipID))
        }
        let plan = try #require(feasiblePlan(in: store))
        let departure = store.send(.depart(
            destination: plan.destination,
            burnProfile: plan.profile,
            ship: shipID
        ))
        guard case .accepted(.departed) = departure else {
            Issue.record("Expected an accepted departure, got \(departure)")
            return
        }
        let journey = try #require(store.state.activeJourney)
        #expect(store.state.player.currentStation == nil)

        let arrival = store.send(.advanceTime(to: journey.arrivesAt))
        #expect(arrival.wasAccepted)
        #expect(store.state.activeJourney == nil)
        #expect(store.state.player.currentStation == plan.destination)
        #expect(store.lastEvents == [.arrived(
            journey: journey.id,
            ship: shipID,
            origin: ceres,
            destination: plan.destination,
            arrivedAt: journey.arrivesAt
        )])
        #expect(store.arrivalSummary == StoreArrivalSummary(
            station: plan.destination,
            arrivedAt: journey.arrivesAt
        ))
    }

    @Test @MainActor
    func tickStopsExactlyAtArrivalAndClockDoesNotDuplicate() throws {
        let store = makeStore(gameSecondsPerRealSecond: 86_400)
        store.setClockSpeed(.x100)
        #expect(store.clockSpeed == .x1)
        let missingFuel = 80 - (store.state.player.ownedShips[shipID]?.fuel ?? 0)
        _ = store.send(.refuel(units: missingFuel, station: ceres, ship: shipID))
        let plan = try #require(feasiblePlan(in: store))
        _ = store.send(.depart(destination: plan.destination, burnProfile: plan.profile, ship: shipID))
        let arrival = try #require(store.state.activeJourney?.arrivesAt)
        let departureTime = store.state.currentTime

        store.setClockSpeed(.x4)
        _ = store.tick(realSeconds: 1)
        #expect(store.state.currentTime.elapsedSeconds == departureTime.elapsedSeconds + 4 * 86_400)

        store.setClockSpeed(.x100)
        _ = store.tick(realSeconds: 10_000)
        #expect(store.state.currentTime == arrival)
        #expect(store.state.activeJourney == nil)
        #expect(store.clockSpeed == .x1)

        store.startClock()
        #expect(store.isClockRunning)
        store.startClock()
        #expect(store.isClockRunning)
        store.stopClock()
        #expect(!store.isClockRunning)
    }

    @Test @MainActor
    func injectedSaveRoundTripsAndReconcilesOfflineProgress() throws {
        let clock = FixedClock(now: 1_000)
        let repository = MemoryRepository(loadResult: .missing)
        let first = GameStore(
            scenario: GameContent.coreLoop,
            repository: repository,
            clock: clock,
            gameSecondsPerRealSecond: 86_400
        )
        _ = first.send(.buy(commodity: water, quantity: 1, station: ceres, ship: shipID))
        let saved = try #require(repository.savedEnvelope)
        repository.loadResult = .loaded(saved)
        clock.now = 1_001

        let restored = GameStore(
            scenario: GameContent.coreLoop,
            repository: repository,
            clock: clock,
            gameSecondsPerRealSecond: 86_400
        )

        #expect(restored.state.currentTime.elapsedSeconds == saved.state.currentTime.elapsedSeconds + 86_400)
        #expect(restored.state.player.ownedShips[shipID]?.cargo[water] == saved.state.player.ownedShips[shipID]?.cargo[water])
        guard case .offlineProgress(let seconds, let capped, _) = restored.persistenceNotice else {
            Issue.record("Expected an offline-progress notice")
            return
        }
        #expect(seconds == 86_400)
        #expect(!capped)
        #expect(repository.savedEnvelope?.state == restored.state)
    }

    @Test @MainActor
    func restoredLongCoastKeepsItsScheduleAndAvoidsTheSun() throws {
        // A real old Earth–Mars quote. The new ephemeris puts the intercept
        // almost directly behind Earth, making a long-way coast unsafe.
        let earth = StationID(rawValue: "station.earth-luna-gateway")
        var state = GameContent.coreLoop.initialState
        let ship = try #require(state.player.ownedShips[shipID])
        let old = ActiveJourney(
            ship: shipID, origin: earth, destination: mars,
            departedAt: GameTime(elapsedSeconds: 262_483_200),
            arrivesAt: GameTime(elapsedSeconds: 294_423_247),
            id: JourneyID(rawValue: "journey.long-coast"), burnProfile: .economy,
            fuelCommitted: 46, projectedArrivalFuel: 34,
            phaseErrorRadians: 2.1349979057399286, alignment: .poor,
            manifest: FlightManifest(cargo: try ship.manifest(), fuelValue: 46 * 18)
        )
        state.board = FreightBoard()
        state.currentTime = old.departedAt
        state.activeJourney = old
        state.player.currentStation = nil
        state.player.ownedShips[shipID]?.fuel = old.projectedArrivalFuel
        let save = SaveEnvelope(savedAtUnixSeconds: 500, state: state)
        let decoded = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(save))
        let store = GameStore(
            scenario: GameContent.coreLoop, repository: MemoryRepository(loadResult: .loaded(decoded)),
            clock: FixedClock(now: 680)
        )
        #expect(store.state.activeJourney == old)
        #expect(store.state.currentTime.elapsedSeconds == old.departedAt.elapsedSeconds + 180 * 86_400)
        let coast = try #require(store.catalog.trajectory(
            from: old.origin, to: old.destination,
            departure: old.departedAt.elapsedSeconds, arrival: old.arrivesAt.elapsedSeconds
        ))
        #expect(coast.minimumRadiusAU > 0.1)
        let approach = coast.position(atProgress: 1 - 1e-10)
        #expect(hypot(
            approach.xAstronomicalUnits - coast.end.xAstronomicalUnits,
            approach.yAstronomicalUnits - coast.end.yAstronomicalUnits
        ) < 1e-7)
        #expect(store.send(.advanceTime(to: old.arrivesAt)).wasAccepted)
        #expect(store.arrivalSummary == StoreArrivalSummary(station: mars, arrivedAt: old.arrivesAt))
        #expect(store.state.player.ownedShips[shipID]?.fuel == 34)
    }

    @Test @MainActor
    func freshEconomySaveKeepsDatedOrdersAndOpeningCosts() throws {
        let scenario = GameContent.coreLoop
        let store = makeStore()
        let repository = MemoryRepository(loadResult: .loaded(SaveEnvelope(savedAtUnixSeconds: 1_000, state: store.state)))
        let restored = GameStore(scenario: scenario, repository: repository, clock: FixedClock(now: 1_001))
        #expect(restored.state.board == store.state.board)
        #expect(restored.state.player.credits == 1_600)
        let ship = try #require(restored.state.player.ownedShips[shipID])
        let basis = try ship.basis(of: water, quantity: 2)
        #expect(basis.openingCost == 34)
        #expect(restored.state.currentTime.elapsedSeconds == store.state.currentTime.elapsedSeconds + 1)
        #expect(repository.savedEnvelope?.schemaVersion == SaveEnvelope.currentSchemaVersion)
        #expect(GameStore.defaultSaveURL().lastPathComponent == "captain-v5.json")
    }

    @Test @MainActor
    func startingOverAfterARejectedRestoreKeepsTheOriginalFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("captain.json")
        let repository = JSONSaveRepository(fileURL: url)
        let scenario = GameContent.newCareer
        let draft = try #require(scenario.catalog.registry?.draft())
        let clock = FixedClock(now: 1_000)
        let old = GameStore(scenario: scenario, repository: nil, clock: clock, uptime: { 0 })
        #expect(old.send(.signLicense(draft)).wasAccepted)
        var invalid = old.state
        invalid.player.credits += 1
        try repository.save(SaveEnvelope(savedAtUnixSeconds: 1_000, state: invalid))
        let original = try Data(contentsOf: url)
        let store = GameStore(scenario: scenario, repository: repository, clock: clock, uptime: { 0 })
        #expect(store.needsLicense && store.persistenceNotice != nil)
        store.dismissPersistenceNotice()
        store.saveCurrentState()
        #expect(try Data(contentsOf: url) == original)
        var next = draft
        next.name = "Betty"
        #expect(store.send(.signLicense(next)).wasAccepted)
        store.saveCurrentState()
        store.enterBackground()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let archived = files.filter { $0.lastPathComponent.hasPrefix("captain.recovery-") }
        #expect(archived.count == 1)
        let copy = try #require(archived.first)
        #expect(try Data(contentsOf: copy) == original)
        #expect(try repository.load() == .loaded(SaveEnvelope(savedAtUnixSeconds: 1_000, state: store.state, catalog: store.catalog)))
    }

    @Test @MainActor
    func failedRecoveryBlocksBothExplicitAndLifecycleWritesUntilACopySucceeds() throws {
        let scenario = GameContent.newCareer
        let bad = SaveEnvelope(savedAtUnixSeconds: 1_000, state: scenario.initialState)
        let repository = MemoryRepository(loadResult: .loaded(bad))
        repository.failRecovery = true
        let store = GameStore(scenario: scenario, repository: repository, clock: FixedClock(now: 1_000), uptime: { 0 })
        #expect(store.persistenceNotice != nil)
        let draft = try #require(scenario.catalog.registry?.draft())
        #expect(store.send(.signLicense(draft)).wasAccepted)
        store.enterBackground()
        store.startClock()
        #expect(store.persistenceNotice?.message.contains("protected") == true)
        #expect(repository.savedEnvelope == nil)
        repository.failRecovery = false
        store.saveCurrentState()
        store.saveCurrentState()
        #expect(repository.recoveryCopies == 1)
        #expect(store.persistenceNotice == nil)
        #expect(repository.savedEnvelope?.state == store.state)
        store.stopClock()
    }

    @Test @MainActor
    func checkpointSaveFailureKeepsLoadedStateAndUsesSaveNotice() {
        var loadedState = GameContent.coreLoop.initialState
        loadedState.player.credits = 4_321
        let repository = MemoryRepository(loadResult: .loaded(SaveEnvelope(
            savedAtUnixSeconds: 500,
            state: loadedState
        )))
        repository.failSaves = true

        let store = GameStore(
            scenario: GameContent.coreLoop,
            repository: repository,
            clock: FixedClock(now: 500),
            gameSecondsPerRealSecond: 86_400
        )

        #expect(store.state.player.credits == 4_321)
        guard case .saveFailed(let detail) = store.persistenceNotice else {
            Issue.record("A checkpoint write failure must not be reported as a fresh-scenario load failure")
            return
        }
        #expect(!detail.isEmpty)
    }

    @Test
    func persistenceNoticeMessagesInterpolateValues() {
        #expect(StorePersistenceNotice.offlineProgress(gameSeconds: 2 * 86_400, wasCapped: false).message.contains("2 game days"))
        #expect(StorePersistenceNotice.recoveredFromLoadFailure("damaged").message.contains("damaged"))
        #expect(StorePersistenceNotice.saveFailed("disk full").message.contains("disk full"))
    }

    @Test
    func layoutPolicyAdaptsStructurally() {
        #expect(PortLayoutPolicy.layout(horizontalSizeClass: .compact, containerWidth: 1_206) == .compact)
        #expect(PortLayoutPolicy.layout(horizontalSizeClass: nil, containerWidth: 390) == .compact)
        #expect(PortLayoutPolicy.layout(horizontalSizeClass: .regular, containerWidth: 1_180) == .wide)
    }

    @Test func largeMacWindowsKeepTheWholeMarketBesideTheHold() {
        let count = GameContent.coreLoop.catalog.commodities.count
        for window in [CGSize(width: 1_920, height: 1_080), CGSize(width: 2_560, height: 1_440),
                       CGSize(width: 3_360, height: 1_856), CGSize(width: 3_840, height: 2_160),
                       CGSize(width: 3_440, height: 1_440), CGSize(width: 5_120, height: 2_880)] {
            let scale = InterfaceScale.automatic.factor(in: window)
            let size = CGSize(width: window.width / scale, height: window.height / scale - 44)
            let desk = StationLayout(size: size, sizeClass: nil, folded: false, largeText: false)
            #expect(desk.tallDesk)
            #expect(desk.visibleBuyerCount == 3)
            #expect(size.width - desk.berthWidth >= 820)
            #expect(desk.berthWidth >= size.width * 0.42)
            #expect(abs(desk.marketRowHeight(goods: count) * CGFloat(count) + 51 - desk.workHeight) < 0.01)
            #expect(desk.marketRowHeight(goods: 100) >= 50)
            #expect(desk.marketRowHeight(goods: 0).isFinite)
        }
        let dense = StationLayout(size: CGSize(width: 2_560, height: 1_396), sizeClass: nil,
                                  folded: false, largeText: false)
        #expect(dense.visibleBuyerCount > 3)
    }

    @Test func interfaceScaleIsPerWindowAndNeverShrinksTheMinimumWindow() {
        let monitor = CGSize(width: 3_840, height: 2_160)
        #expect(InterfaceScale.automatic.factor(in: monitor) == 2)
        #expect(InterfaceScale.native.factor(in: monitor) == 1)
        #expect(InterfaceScale.percent150.factor(in: monitor) == 1.5)
        for mode in InterfaceScale.allCases {
            #expect(mode.factor(in: CGSize(width: 600, height: 540)) == 1)
            #expect(mode.factor(in: CGSize(width: 1_140, height: 780)) == 1)
            #expect(mode.factor(in: CGSize(width: 2_560, height: 640)) == 1)
        }
    }

    @Test
    func stationKeepsControlsVisibleAcrossWindowSizes() {
        let cases: [CGSize] = [
            CGSize(width: 375, height: 647), CGSize(width: 402, height: 778),
            CGSize(width: 740, height: 380), CGSize(width: 600, height: 540),
            CGSize(width: 834, height: 1_160), CGSize(width: 1_140, height: 780),
            CGSize(width: 1_680, height: 1_040)
        ]
        for size in cases {
            let view = StationLayout(size: size, sizeClass: nil, folded: false, largeText: false)
            let height = view.workHeight + view.instrumentHeight + view.keyHeight +
                (view.sideBySide ? 0 : view.berthHeight)
            #expect(abs(height - size.height) < 0.1)
            #expect(view.instrumentHeight >= 44)
            #expect(view.keyHeight >= 44)
            #expect(view.workHeight >= 260)
            if !view.compact {
                #expect(view.marketRowHeight(goods: 14) * 4 + 51 <= view.workHeight)
            }
            if size.height < 400 { #expect(view.sideBySide) }
        }
        let regular = StationLayout(size: cases[1], sizeClass: .compact, folded: false, largeText: false)
        let folded = StationLayout(size: cases[1], sizeClass: .compact, folded: true, largeText: false)
        #expect(folded.workHeight > regular.workHeight)
        #expect(folded.keyHeight == regular.keyHeight)
        #expect(StationLayout(size: cases[4], sizeClass: .regular, folded: false, largeText: false).extended)
        #expect(StationLayout(size: cases[5], sizeClass: .regular, folded: false, largeText: true).compact)
    }

    @Test @MainActor
    func onlyCompletedTradesSignalTheDockCrew() {
        let store = makeStore()
        let result = store.send(.buy(commodity: water, quantity: 1, station: ceres, ship: shipID))
        #expect(GameFeedback(result: result, catalog: store.catalog).handling == .load(water))
        let sale = store.send(.sell(commodity: water, quantity: 1, station: ceres, ship: shipID))
        #expect(GameFeedback(result: sale, catalog: store.catalog).handling == .unload(water))
        let fuel = store.send(.refuel(units: 1, station: ceres, ship: shipID))
        #expect(GameFeedback(result: fuel, catalog: store.catalog).handling == .service)
        let before = store.state
        let rejected = store.send(.buy(commodity: water, quantity: 200, station: ceres, ship: shipID))
        let feedback = GameFeedback(result: rejected, catalog: store.catalog)
        #expect(!feedback.accepted)
        #expect(feedback.handling == nil)
        #expect(store.state == before)
    }

    @Test @MainActor
    func allFreightArtworkLoadsFromTheAppBundle() {
        for item in AssetManifest.all {
            #expect(NSImage(named: item.rawValue) != nil, "Missing \(item.rawValue)")
        }
    }

    @Test @MainActor
    func aMarketPreviewDoesNotCommitOrSaveAnOrder() throws {
        let repository = MemoryRepository(loadResult: .missing)
        let store = GameStore(scenario: GameContent.coreLoop, repository: repository, clock: FixedClock(now: 100))
        let old = store.state
        let proposed = store.preview(.buy(commodity: water, quantity: 8, station: ceres, ship: shipID))
        #expect(proposed.state.player.credits == 1_472)
        #expect(proposed.state.player.ownedShips[shipID]?.cargo[water] == 10)
        #expect(store.state == old)
        #expect(store.lastResult == nil)
        #expect(repository.savedEnvelope == nil)
        let offer = try #require(store.state.board.offers.first { $0.destination == mars })
        let flight = try store.transferPlanner.quote(destination: mars, burnProfile: .express, ship: shipID,
                                                     state: proposed.state, catalog: store.catalog)
        let forecast = try proposed.state.forecast(flight, catalog: store.catalog, offer: offer)
        #expect(forecast.manifest.quantity == 11)
        #expect(forecast.manifest.contract == offer)
        // The legacy estimate counts the spare machinery's bid. The Jobs
        // desk keeps it instead: keeping is a choice, not a price inference.
        let machinery = CommodityID(rawValue: "commodity.machinery")
        #expect(forecast.manifest.forecastSales.map(\.kind) == [.contract, .spot])
        #expect(forecast.manifest.keptUnits.isEmpty)
        let kept = try proposed.state.forecast(flight, catalog: store.catalog, offer: offer, spareCargo: .keep)
        #expect(kept.manifest.forecastSales.map(\.kind) == [.contract])
        #expect(kept.manifest.keptUnits == [machinery: 1])
        #expect(kept.keptBids.map(\.basis.commodity) == [machinery])
        #expect(store.state == old)
    }

    @Test @MainActor
    func readingTheBoardUsesDockPaceAcrossWindowsAndReloads() throws {
        let clock = FixedClock(now: 1_000)
        let repo = MemoryRepository(loadResult: .missing)
        let game = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: clock, uptime: { 50 })
        let original = game.state
        game.startClock()
        #expect(game.mapClock.rate == 1)
        _ = game.tick(realSeconds: 43_200)
        #expect(game.state.currentTime.elapsedSeconds == original.currentTime.elapsedSeconds + 43_200)
        #expect(game.state.board == original.board)
        game.enterBackground()
        let checkpoint = try #require(repo.savedEnvelope)
        clock.now += 43_200
        let reopened = GameStore(scenario: GameContent.coreLoop,
                                 repository: MemoryRepository(loadResult: .loaded(checkpoint)), clock: clock)
        #expect(reopened.state.currentTime == original.currentTime.addingDays(1))
        #expect(reopened.state.board == original.board)
        #expect(reopened.persistenceNotice == nil)
        game.startClock()
        #expect(game.state == reopened.state)
        game.stopClock()
    }

    @Test @MainActor
    func dockedOfflineNoticeDescribesMarketChangesOnce() throws {
        let clock = FixedClock(now: 1_000)
        let game = GameStore(scenario: GameContent.coreLoop, repository: nil, clock: clock, uptime: { 50 })
        game.enterBackground()
        clock.now += 366 * 86_400
        game.startClock()
        game.stopClock()
        let recap = try #require(game.persistenceNotice?.message)
        #expect(recap.contains("365 game days"))
        #expect(recap.contains("offline limit"))
        #expect(recap.contains("board refreshed"))
        #expect(recap.contains("bid moved"))
        game.dismissPersistenceNotice()
        game.startClock()
        game.stopClock()
        #expect(game.persistenceNotice == nil)
    }

    @Test @MainActor
    func signedFreightMatchesAcrossSpeedChangesSuspensionAndRelaunch() throws {
        let clock = FixedClock(now: 100)
        let repo = MemoryRepository(loadResult: .missing)
        let game = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: clock, uptime: { 50 })
        let job = try #require(game.state.board.offers.first { $0.destination == mars })
        #expect(game.send(.sell(commodity: CommodityID(rawValue: "commodity.machinery"), quantity: 1, station: ceres, ship: shipID)).wasAccepted)
        #expect(game.send(.buy(commodity: water, quantity: 10, station: ceres, ship: shipID)).wasAccepted)
        #expect(game.send(.signAndDepart(offer: job.id, burnProfile: .express, ship: shipID)).wasAccepted)
        let flight = try #require(game.state.activeJourney)
        let reference = game.preview(.advanceTime(to: flight.arrivesAt))
        #expect(reference.result.wasAccepted)
        game.setClockSpeed(.x4)
        _ = game.tick(realSeconds: 3)
        game.setClockSpeed(.x10)
        _ = game.tick(realSeconds: 2)
        game.setClockSpeed(.x100)
        #expect(game.state.currentTime == flight.departedAt.addingDays(32))
        game.enterBackground()
        let before = try #require(repo.savedEnvelope)
        clock.now += 300
        game.startClock()
        game.stopClock()
        let copy = GameStore(scenario: GameContent.coreLoop, repository: MemoryRepository(loadResult: .loaded(before)), clock: clock)
        #expect(game.state == reference.state)
        #expect(game.state == copy.state)
        #expect(game.state.ledger.latest?.deliveryPayment == 1_410)
        #expect(game.state.ledger.latest?.remaining[water] == 2)
        #expect(game.arrivalSummary?.arrivedAt == flight.arrivesAt)
        #expect(copy.arrivalSummary == game.arrivalSummary)
        #expect(game.persistenceNotice == copy.persistenceNotice)
        let notice = try #require(game.persistenceNotice?.message)
        #expect(notice.contains("\(1_410.formatted()) cr"))
        #expect(notice.contains("2 unsold items"))
        #expect(game.clockSpeed == .x1)
        #expect(game.lastEvents.count == 1)
        #expect(game.send(.sellArrivalCargo(journey: flight.id)).wasAccepted)
        let saved = try #require(repo.savedEnvelope)
        let after = GameStore(scenario: GameContent.coreLoop, repository: MemoryRepository(loadResult: .loaded(saved)), clock: clock)
        #expect(after.state == game.state)
        #expect(after.arrivalSummary == nil)
        #expect(after.state.ledger.voyages.count == 1)
        #expect(after.state.ledger.latest?.remaining.isEmpty == true)
        #expect(after.state.ledger.completedJobs == 1)
    }


    @Test @MainActor
    func stationLeadsRespectFittedCapacityAndGeneralSpaceOnTheReturnLeg() throws {
        let catalog = GameContent.newCareer.catalog
        let port = StationID(rawValue: "station.earth-luna-gateway")
        for (name, system, expected) in [("swift", ShipSystem.dart, "Court bundles"),
                                         ("caravel", .stacker, "Condenser towers"),
                                         ("gantry", .saddle, "Drydock expansion")] {
            let hull = try #require(catalog.hulls[.init(rawValue: "hull." + name)])
            let stock = hull.stockShip(id: .init(rawValue: "ship.example"), serial: 1)
            let fitted = stock.configured(system: system).configured(with: .freightRack)
            let job = try #require(catalog.suggestedLane(for: hull, fitted: fitted, from: port, among: catalog.freightLanes))
            #expect(job.name == expected)
            #expect(catalog.canHaul(job, on: fitted))
            #expect(!catalog.canHaul(job, on: stock))
        }
        let oreShip = try #require(catalog.hulls[.init(rawValue: "hull.massif")])
        let backhaul = try #require(catalog.suggestedLane(for: oreShip, from: port, among: catalog.freightLanes))
        #expect(backhaul.name == "Bin recertification")
    }

    @Test @MainActor
    func specialistShipyardAndStationFeatureMatchingFreight() throws {
        let scenario = GameContent.newCareer
        let catalog = scenario.catalog
        let cases = [
            ("pipit", "ceres-mining-one", "Relief engineer"),
            ("petrel", "ceres-mining-one", "Garden passage"),
            ("cicada", "ceres-mining-one", "Arcadia coolant"),
            ("yoke", "mars-arcadia-exchange", "Arcadia pump skids"),
            ("yoke", "mercury-helios-forge", "Aerostat truss"),
            ("swift", "earth-luna-gateway", "Cloud post"),
            ("skiff", "venus-aerostat-exchange", "Fresh greens"),
            ("sounding", "callisto-freeport", "Outer grid supply"),
            ("massif", "ceres-mining-one", "Lunar drydocks")
        ]
        for (model, station, order) in cases {
            let hull = try #require(catalog.hulls[ShipHullID(rawValue: "hull." + model)])
            let port = StationID(rawValue: "station." + station)
            let suggested = try #require(catalog.suggestedLane(for: hull, from: port, among: catalog.freightLanes))
            #expect(suggested.name == order)
            var state = scenario.initialState
            state.player.currentStation = port
            state.board = .posted(for: state, catalog: catalog)
            let posted = state.board.offers.map(\.lane)
            #expect(catalog.suggestedLane(for: hull, from: port, among: posted) == suggested)
            if hull.id == .pipit || hull.id == .yoke || model == "swift" {
                let trial = try #require(state.dealerTrial(
                    hull, at: port, to: suggested.destination, loading: suggested.commodity, burn: .economy,
                    catalog: catalog, planner: GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
                ))
                let forecast = try #require(trial.forecast)
                #expect(forecast.net > 0)
                #expect(forecast.manifest.contract?.lane.id == suggested.id)
            }
        }
        let markers = Set(catalog.hulls.values.map(\.mapAsset))
        #expect(markers.count == catalog.hulls.count)
        #expect(!markers.contains(AssetManifest.starlinerDocked.rawValue))
        #expect(markers.isSubset(of: Set(AssetManifest.all.map(\.rawValue))))
    }

    @Test @MainActor
    func countingOperatingCashAtCheckoutNeverBuysTheShip() throws {
        var scenario = GameContent.coreLoop
        scenario.initialState.player.credits = try #require(scenario.catalog.hulls[.init(rawValue: "hull.massif")]).price + 5_000
        let repo = MemoryRepository(loadResult: .missing)
        let game = GameStore(scenario: scenario, repository: repo, clock: FixedClock(now: 1_000))
        let start = game.state
        let offer = try start.purchaseQuote(for: ShipHullID(rawValue: "hull.massif"), catalog: game.catalog)
        let checkout = game.preview(.purchase(offer))
        #expect(checkout.result.wasAccepted)
        #expect(checkout.state.player.credits == 5_000)
        #expect(checkout.state.player.ownedShips[shipID]?.berth == ceres)
        let desk = FreightDesk(state: checkout.state, catalog: game.catalog, planner: game.transferPlanner)
        let plan = try #require(desk.recommendations.first)
        #expect(plan.cost + plan.forecast.topUpCost <= offer.balance)
        #expect(plan.forecast.quote.burnProfile == .economy)
        #expect(plan.forecast.net > 0)
        #expect(game.state == start && game.lastResult == nil)
        #expect(repo.savedEnvelope == nil)
        #expect(game.send(.purchase(offer)).wasAccepted)
        #expect(repo.savedEnvelope?.state == checkout.state)
    }

    @Test @MainActor
    func starlinerHonorsGateCutoffAndResetsAtFinalArrival() throws {
        var now = 100.0
        let store = GameStore(scenario: GameContent.coreLoop, repository: nil, clock: FixedClock(now: 10), uptime: { now })
        store.startClock()
        let ticket = try #require(store.transferPlanner.starlinerOptions(for: store.state, catalog: store.catalog)[mars]?.cheapest)
        #expect(store.send(.book(ticket)).wasAccepted)
        store.setClockSpeed(.x100)
        #expect(store.clockSpeed == .x100)
        #expect(store.mapClock.limit == Double(ticket.arrival.elapsedSeconds))
        now += 0.5
        #expect(!store.send(.cancelPassage(ticket: ticket.id)).wasAccepted)
        #expect(store.state.currentTime >= ticket.departure)
        #expect(store.state.player.credits == 1_450)
        now += 10
        store.stopClock()
        #expect(store.state.currentTime == ticket.arrival)
        #expect(store.state.player.currentStation == mars)
        #expect(store.state.player.activeShip == nil)
        #expect(store.state.player.ownedShips[shipID]?.berth == ceres)
        #expect(store.arrivalSummary == nil)
        #expect(store.clockSpeed == .x1)
        #expect(store.lastEvents == [.passengerArrived(ticket: ticket.id, destination: mars, arrivedAt: ticket.arrival)])
        #expect(store.state.ledger.voyages.isEmpty && store.state.ledger.tickets.count == 1)
    }

    @Test @MainActor
    func starlinerSuspendAndRelaunchUseOnlyBaseSpeed() throws {
        let clock = FixedClock(now: 200)
        let repository = MemoryRepository(loadResult: .missing)
        let game = GameStore(scenario: GameContent.coreLoop, repository: repository, clock: clock, uptime: { 10 })
        let ticket = try #require(game.transferPlanner.starlinerOptions(for: game.state, catalog: game.catalog)[mars]?.cheapest)
        #expect(game.send(.book(ticket)).wasAccepted)
        game.startClock()
        game.setClockSpeed(.x100)
        game.enterBackground()
        let parked = try #require(repository.savedEnvelope)
        repository.loadResult = .loaded(parked)
        clock.now += 60
        game.startClock()
        #expect(game.state.currentTime == parked.state.currentTime.addingDays(60))
        #expect(game.state.currentTime > ticket.departure && game.state.currentTime < ticket.arrival)
        #expect(game.clockSpeed == .x1)
        let restored = GameStore(scenario: GameContent.coreLoop, repository: repository, clock: clock)
        #expect(restored.state == game.state)
        #expect(restored.state.passage?.leg == ticket.first)
        game.enterBackground()
        clock.now += 300
        game.startClock()
        #expect(game.state.player.currentStation == mars)
        #expect(game.state.ledger.cash.fares == 150)
        #expect(game.state.ledger.tickets.count == 1)
        #expect(game.persistenceNotice?.message.contains("Starliner arrived") == true)
        #expect(game.arrivalSummary == nil)
        game.stopClock()
    }

    @Test @MainActor
    func cancellingAtTheGatePutsCaptainBackUnderNormalTime() throws {
        let store = makeStore(gameSecondsPerRealSecond: 86_400)
        let ticket = try #require(store.transferPlanner.starlinerOptions(for: store.state, catalog: store.catalog)[mars]?.cheapest)
        #expect(store.send(.book(ticket)).wasAccepted)
        store.setClockSpeed(.x10)
        #expect(store.send(.cancelPassage(ticket: ticket.id)).wasAccepted)
        #expect(store.state.player.activeShip == shipID)
        #expect(store.state.player.credits == 1_600)
        #expect(store.clockSpeed == .x1)
        #expect(store.mapClock.limit == nil)
        #expect(store.state.ledger.cash.fares == 0)
        #expect(store.state.ledger.tickets.first?.refunded == true)
    }

    @MainActor
    private func makeStore(gameSecondsPerRealSecond: Int64 = 0) -> GameStore {
        GameStore(
            scenario: GameContent.coreLoop,
            repository: nil,
            clock: FixedClock(now: 1_000),
            gameSecondsPerRealSecond: gameSecondsPerRealSecond
        )
    }

    @MainActor
    private func feasiblePlan(in store: GameStore) -> (destination: StationID, profile: BurnProfile)? {
        for station in store.catalog.stations.keys.sorted(by: { $0.rawValue < $1.rawValue })
        where station != store.state.player.currentStation {
            for profile in BurnProfile.allCases {
                guard let quote = try? store.transferPlanner.quote(
                    destination: station,
                    burnProfile: profile,
                    ship: shipID,
                    state: store.state,
                    catalog: store.catalog
                ) else { continue }
                if quote.feasibility == .feasible { return (station, profile) }
            }
        }
        return nil
    }
}

private final class FixedClock: UnixWallClock, @unchecked Sendable {
    var now: Int64
    init(now: Int64) { self.now = now }
    func nowUnixSeconds() -> Int64 { now }
}

private final class MemoryRepository: GameSaveRepository, @unchecked Sendable {
    var loadResult: SaveLoadResult
    var savedEnvelope: SaveEnvelope?
    var writes = 0
    var failSaves = false

    init(loadResult: SaveLoadResult) { self.loadResult = loadResult }
    func load() throws -> SaveLoadResult { loadResult }
    var failRecovery = false
    var recoveryCopies = 0
    func archiveRejectedSave() throws {
        if failRecovery { throw SaveRepositoryError.recoveryFailed }
        recoveryCopies += 1
    }
    func save(_ envelope: SaveEnvelope) throws {
        if failSaves { throw TestPersistenceError.failed }
        writes += 1
        savedEnvelope = envelope
    }
}

private enum TestPersistenceError: Error { case failed }

@MainActor
struct OrbitLibraryTests {
    private let content = Data("""
        {"schemaVersion":1,"namespace":"union.line","revision":1,"title":"Foundry news","stories":[{
            "id":"new-shift","headline":"New shift","slot":"heat","scope":"Station",
            "report":"Hiring furnace operators.","update":"The new line is open.","resolution":"Work complete.",
            "leadDays":20,"durationDays":140,"recoveryDays":50,
            "impacts":[{"station":"station.mars-arcadia-exchange","commodity":"commodity.ore","demandMilliPerDay":125}]
        }]}
        """.utf8)

    @Test func importAndDisableCommitOnlyAfterSuccessfulPersistence() throws {
        let repository = MemoryRepository(loadResult: .missing)
        let clock = FixedClock(now: 100)
        let store = GameStore(scenario: GameContent.coreLoop, repository: repository, clock: clock)
        let baseline = store.catalog
        let forecasts = store.forecasts
        #expect(throws: ContentError.self) { try store.installContent(Data("{}".utf8)) }
        #expect(repository.writes == 0)
        repository.failSaves = true
        #expect(throws: ContentError.self) { try store.installContent(content) }
        #expect(store.catalog == baseline)
        #expect(store.forecasts === forecasts)
        repository.failSaves = false
        try store.installContent(content)
        #expect(store.forecasts !== forecasts)
        #expect(store.catalog.stories.count == baseline.stories.count + 1)
        #expect(repository.writes == 1)
        #expect(repository.savedEnvelope?.contentPacks == store.catalog.contentPacks)
        repository.loadResult = .loaded(try #require(repository.savedEnvelope))
        let restored = GameStore(scenario: GameContent.coreLoop, repository: repository, clock: clock)
        #expect(restored.catalog == store.catalog)
        repository.failSaves = true
        #expect(throws: ContentError.self) { try restored.setContent("union.line", enabled: false) }
        #expect(restored.catalog == store.catalog)
        repository.failSaves = false
        try restored.setContent("union.line", enabled: false)
        #expect(restored.catalog.stories == baseline.stories)
        #expect(repository.savedEnvelope?.contentPacks == restored.catalog.contentPacks)
        #expect(restored.state == store.state)
    }
}

extension SpaceTraderTests {
    @MainActor
    func firstWire(in source: GameScenario = GameContent.coreLoop) throws -> GameStore {
        var scenario = source
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: nil, clock: FixedClock(now: 200))
        if var license = store.catalog.registry?.draft() {
            license.origin = .dockworker
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        let ship = try #require(store.state.player.activeShip)
        let job = try #require(store.state.board.offers.first { $0.destination == mars && $0.commodity == water })
        let parts = CommodityID(rawValue: "commodity.machinery")
        try #require(store.send(.sell(commodity: parts, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        try #require(store.send(.buy(commodity: water, quantity: 8, station: ceres, ship: ship)).wasAccepted)
        try #require(store.send(.signAndDepart(offer: job.id, burnProfile: .economy, ship: ship)).wasAccepted)
        let arrival = try #require(store.state.activeJourney?.arrivesAt)
        try #require(store.send(.advanceTime(to: arrival)).wasAccepted)
        return store
    }

    @Test @MainActor
    func standingOrderPaceAndReturnRecapUseTheAuthorizedClock() throws {
        let store = try firstWire(in: GameContent.newCareer)
        let home = try #require(store.state.player.currentStation)
        let ship = try #require(store.state.player.activeShip)
        let line = StandingOrders(home: home, work: .mixed, pace: .longRun, trips: 4, maximumSpend: 6_000,
                                  cashReserve: 250, fuelReserve: 2, minimumNet: 20, service: true)
        try #require(store.send(.schedule(.standing(line), ship: ship)).wasAccepted)
        let start = store.state
        #expect(store.paceLabel == "1 day/5 min")
        #expect(start.schedule.baseRate == 288)
        store.setClockSpeed(.x4)
        #expect(store.paceLabel == "1 day/5 min ×4")
        store.setClockSpeed(.x1)
        let day = start.currentTime.addingDays(1_500)
        try #require(store.send(.advanceTime(to: day)).wasAccepted)
        let summary = try #require(store.state.orders.standing)
        #expect(summary.arrived == 4 && summary.net > 0)
        #expect(store.paceLabel == "Paused")
        let detail = ReturnReport(state: store.state, catalog: store.catalog, report: store.lastReport,
                                  projects: [], expansion: nil, yards: nil)
        let elapsed = store.state.currentTime.elapsedSeconds - start.currentTime.elapsedSeconds
        guard case .offlineProgress(_, _, let text) = detail.notice(since: start, seconds: elapsed, capped: false) else {
            Issue.record("Missing overnight receipt")
            return
        }
        #expect(text?.contains("4 landings") == true)
        #expect(text?.contains(summary.net.netText) == true)
        // Orders that predate the totals fall back to the summary's change,
        // which wins over a pending sale; an unchanged summary does not.
        let old = try #require(start.orders.standing)
        let fallback = ReturnReport.ordersEarnings(nil, standing: true, summaries: (old: old, latest: summary), salePending: true)
        #expect(fallback?.hasPrefix("4 landings while away · ") == true && fallback?.contains("pending") == false)
        #expect(ReturnReport.ordersEarnings(nil, standing: true, summaries: (old: summary, latest: summary), salePending: true) == "Sale pending.")
        #expect(ReturnReport.ordersEarnings(nil, standing: true, summaries: (old: summary, latest: summary), salePending: false) == nil)
        // Money by kind, from the totals the orders recorded while away.
        let totals = try #require(store.lastReport.orderTotals)
        #expect(totals.landings == 4 && totals.received - totals.spent - totals.service == totals.cashChange)
        for (label, amount) in [("Freight", totals.freight), ("Fares", totals.fares), ("Sales", totals.spot),
                                ("Spent", totals.spent), ("Service", totals.service)] where amount > 0 {
            #expect(text?.contains("\(label) \(amount.credits)") == true, "\(label) in \(text ?? "")")
        }
        try #require(store.send(.setPaused(false)).wasAccepted)
        #expect(store.paceLabel == "Real time")
    }

    /// A pending sale comes from the phase the orders end in, never from
    /// counts: a sale held at departure that settled while away, then a new
    /// landing held again, counts as many settlements as landings.
    @Test @MainActor
    func returnRecapNamesAPendingSaleOnlyWhileOneIsHeld() throws {
        func totals(_ fields: [String: Int]) throws -> OrderTotals {
            var all = ["departures": 0, "landings": 0, "settled": 0, "waits": 0, "spent": 0, "service": 0,
                       "freight": 0, "fares": 0, "spot": 0, "cashChange": 0, "realizedNet": 0]
            all.merge(fields) { $1 }
            return try JSONDecoder().decode(OrderTotals.self, from: JSONEncoder().encode(all))
        }
        let resold = try totals(["departures": 1, "landings": 1, "settled": 1, "waits": 1, "spent": 30,
                                 "spot": 160, "cashChange": 130, "realizedNet": 205])
        let held = try #require(ReturnReport.ordersRecap(resold, standing: false, saleHeld: true))
        #expect(held.contains("Sale pending") && held.contains("Sales \(160.credits)") && !held.contains("Freight"))
        #expect(ReturnReport.ordersRecap(resold, standing: false, saleHeld: false)?.contains("pending") == false)
        // A landing not yet settled, then cancelled or stopped: no sale is
        // held by the orders, so none is pending.
        let unsettled = try totals(["landings": 1, "freight": 1_100, "cashChange": 1_100])
        let ended = try #require(ReturnReport.ordersRecap(unsettled, standing: false, saleHeld: false))
        #expect(!ended.contains("pending") && ended.contains("Freight \(1_100.credits)"))
        // A sale held since before the absence writes nothing while it waits:
        // no totals, yet the note still says it is pending, once.
        #expect(ReturnReport.ordersEarnings(nil, standing: false, summaries: nil, salePending: true) == "Sale pending.")
        #expect(ReturnReport.ordersEarnings(nil, standing: false, summaries: nil, salePending: false) == nil)
        let recapped = try #require(ReturnReport.ordersEarnings(resold, standing: false, summaries: nil, salePending: true))
        #expect(recapped == held && recapped.components(separatedBy: "pending").count == 2)
    }

    @Test @MainActor
    func routeDeskOffersAnExplicitBackupOnTheFinalStopAndSharesTheCaptainsLimits() throws {
        let store = try firstWire()
        let original = store.state
        let ship = try #require(original.player.boardedShip)
        for (item, units) in ship.cargo where units > 0 {
            try #require(store.send(.sell(commodity: item, quantity: units, station: try #require(original.player.currentStation),
                                          ship: ship.id)).wasAccepted)
        }
        let load = try #require(store.forecasts.suggestions.spot.first)
        #expect(store.proposeVoyage(PlannerIntent(load)) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.maximumSpend = 2_000; $0.fuelReserve = 2 } }.wasAccepted)
        let draft = try #require(store.voyageDraft)
        let options = store.forecasts.backups(draft)
        try #require(!options.isEmpty)
        for quote in options {
            #expect(quote.net > 0 && quote.load.minimumNet == 1)
            #expect(quote.load.destination != draft.destination || quote.load.purchase.item != draft.goods.first?.item)
            var adaptive = draft
            try adaptive.updateFirst { $0.response = .adaptive(quote.load) }
            #expect(store.forecasts.itinerary(adaptive.itinerary).stops.first?.issue == nil)
        }
        let backup = try #require(options.last?.load)
        try #require(store.editVoyage { try $0.updateFirst { $0.response = .adaptive(backup) } }.wasAccepted)
        let saved = try #require(store.voyageDraft)
        #expect(saved.first?.response == .adaptive(backup))
        #expect(saved.first?.maximumSpend == 2_000 && saved.fuelReserve == 2, "The backup shares the leg's cap and reserve")
        try #require(store.editVoyage { try $0.updateFirst { $0.response = .flexible(days: 4) } }.wasAccepted)
        #expect(store.voyageDraft?.first?.response == .flexible(days: 4))
        #expect(store.state.board == original.board && store.state.orders == original.orders)
    }

    @Test @MainActor
    func inboxSurvivesInstallationReviewBidsAndAColdRelaunch() throws {
        let initial = try firstWire()
        let clock = FixedClock(now: 200)
        let repository = MemoryRepository(loadResult: .loaded(.init(savedAtUnixSeconds: clock.now, state: initial.state)))
        let store = GameStore(scenario: GameContent.coreLoop, repository: repository, clock: clock)
        let pack = try GameContent.familyBusiness()
        let old = store.state
        repository.failSaves = true
        #expect(throws: ContentError.self) { try store.installContent(pack) }
        #expect(store.state == old)
        #expect(store.state.correspondence.isEmpty)
        repository.failSaves = false
        try store.installContent(pack)
        let run = try #require(store.state.correspondence.first)
        let arc = try #require(store.catalog.campaign(run.source))
        try store.setContent("arcadia.family", enabled: false)
        #expect(store.state.correspondence == [run])
        for phase in ["opening", "bids", "closed"] {
            if phase == "bids" {
                let offer = try #require(run.active?.offers.first)
                let job = try #require(store.forecasts.jobs(to: offer.destination).first { $0.offer.id == offer.id })
                let plan = try #require(job.best)
                #expect(store.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: shipID)).wasAccepted)
                let arrival = try #require(store.state.activeJourney?.arrivesAt)
                #expect(store.send(.advanceTime(to: arrival)).wasAccepted)
                #expect(store.state.campaignOffers.count == 2)
            } else if phase == "closed" {
                #expect(store.send(.declineCampaign(run.id, step: "bids")).wasAccepted)
                #expect(store.state.campaignOffers.isEmpty)
                #expect(store.state.correspondence.first?.ending(in: store.catalog) == "half-pay")
            }
            repository.loadResult = .loaded(try #require(repository.savedEnvelope))
            let restored = GameStore(scenario: GameContent.coreLoop, repository: repository, clock: clock)
            #expect(restored.state == store.state)
            let current = try #require(restored.state.correspondence.first)
            let station = try #require(restored.state.player.currentStation.flatMap { restored.catalog.stations[$0] })
            let layout = StationLayout(size: CGSize(width: 1140, height: 704), sizeClass: .regular,
                                       folded: false, largeText: false)
            let dock = Dock(store: restored, station: station, ship: try #require(restored.state.player.boardedShip),
                            layout: layout, assistance: nil, show: { _ in }, service: { _ in }, reviewJob: { _ in },
                            trade: { _ in }, plan: { _ in }, feedback: { _ in })
            let request = WireRequest(campaignID: current.id, dock: dock)
            for width in [360, 600, 780] {
                let screen = CampaignThread(store: restored, request: request, run: current, arc: arc, close: {})
                    .padding(20).frame(width: CGFloat(width))
                    .foregroundStyle(PortPalette.ink).background(PortPalette.deepSteel)
                    .environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: screen).cgImage)
                #expect(image.width == width && image.height > 280)
            }
        }
    }

    @Test @MainActor
    func marketRateReasonsStayShortAndFitNarrowAndWideColumns() throws {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: nil, clock: FixedClock(now: 200))
        let license = try #require(store.catalog.registry?.draft())
        try #require(store.send(.signLicense(license)).wasAccepted)
        let posted = try #require(store.state.board.offers.first {
            $0.demand == nil && $0.commission == nil && $0.eventID == nil && !$0.lane.isSpecialist
        })
        let ends = ["elapsedSeconds": store.state.currentTime.addingDays(90).elapsedSeconds]
        let samples: [[String: Any]] = [
            ["edition": 1, "percent": -22, "supplyMilli": 1_000, "supplyPercent": -8, "routeMilli": 2_000,
             "routePercent": -14, "seasonPercent": 0],
            ["edition": 1, "percent": 25, "supplyMilli": 0, "supplyPercent": 0, "routeMilli": 0, "routePercent": 0,
             "season": "carrierShortage", "seasonPercent": 25, "seasonEnds": ends],
            ["edition": 1, "percent": -32, "supplyMilli": 4_000, "supplyPercent": -40, "routeMilli": 5_000,
             "routePercent": -40, "seasonPercent": 0],
        ]
        // A change that rounds to no credits stays neutral.
        var small = try JSONSerialization.jsonObject(with: JSONEncoder().encode(posted)) as! [String: Any]
        small["basePayment"] = 40
        small["demand"] = ["edition": 1, "percent": -1, "supplyMilli": 100, "supplyPercent": -1, "routeMilli": 0,
                           "routePercent": 0, "seasonPercent": 0]
        let rounded = try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: small))
        #expect(rounded.demandAdjustment == 0 && rounded.demandTone == PortPalette.secondaryInk)
        for (index, demand) in samples.enumerated() {
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(posted)) as! [String: Any]
            json["demand"] = demand
            let offer = try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: json))
            let title = try #require(offer.demandTitle)
            // Two causes read as the market; a lone shortage keeps its name.
            #expect(title == ["Market −22%", "Carrier shortage +25%", "Market −32%"][index])
            let reasons = offer.demandReasons(in: store.catalog, port: store.catalog.portName)
            #expect(!reasons.isEmpty && reasons.allSatisfy { $0.text.count <= 64 && !$0.detail.isEmpty })
            #expect(!reasons.contains { $0.text.contains("Limited to") || $0.text.contains("full rate") })
            if index == 1 { #expect(reasons.map(\.text).first?.hasPrefix("Carrier shortage at ") == true) }
            if index == 2 { #expect(reasons.last?.text.hasPrefix("Maximum discount 32% · ") == true) }
            #expect(offer.demandTone == (offer.demandAdjustment > 0 ? PortPalette.good : PortPalette.warning))
            for settled in [false, true] {
                var heights: [Int] = []
                for width in [280, 560, 1_100] {
                    let notes = MarketRateNotes(offer: offer, catalog: store.catalog, settled: settled)
                        .padding(12).frame(width: CGFloat(width), alignment: .leading)
                        .foregroundStyle(PortPalette.ink).background(PortPalette.deepSteel)
                        .environment(\.colorScheme, .dark)
                    let image = try #require(ImageRenderer(content: notes).cgImage)
                    #expect(image.width == width)
                    heights.append(image.height)
                }
                // Short lines wrap on a narrow column but never become a wall.
                #expect(heights[0] < 190 && heights[2] <= heights[0], "\(heights)")
            }
        }
    }

    @Test @MainActor
    func unansweredMailUsesTheSameCutoffOnATapOrBackgroundReturn() throws {
        let initial = try firstWire()
        let clock = FixedClock(now: 200)
        var uptime: TimeInterval = 12
        let repo = MemoryRepository(loadResult: .loaded(.init(savedAtUnixSeconds: clock.now, state: initial.state)))
        let game = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: clock, uptime: { uptime })
        let pack = String(decoding: try GameContent.familyBusiness(), as: UTF8.self)
            .replacingOccurrences(of: #""days": 540"#, with: #""days": 60"#)
        try game.installContent(Data(pack.utf8))
        let letter = try #require(game.state.correspondence.first)
        let visit = try #require(letter.active)
        let installed = try #require(repo.savedEnvelope)
        game.startClock()
        uptime += 60 * 86_400
        #expect(!game.send(.declineCampaign(letter.id, step: visit.id)).wasAccepted)
        #expect(game.state.currentTime == visit.deadline)
        #expect(game.state.campaigns.first?.ending(in: game.catalog) == "breakers")
        let offline = MemoryRepository(loadResult: .loaded(installed))
        let later = FixedClock(now: clock.now + 60 * 86_400)
        let other = GameStore(scenario: GameContent.coreLoop, repository: offline, clock: later)
        #expect(other.state == game.state)
        guard case .offlineProgress(_, _, let recap) = other.persistenceNotice else {
            Issue.record("A closure must appear in the return summary.")
            return
        }
        #expect(recap?.contains("Arcadia Machine Works") == true)
        #expect(recap?.contains("Inbox") == true)
    }

    @Test @MainActor
    func supplierRegisterWorksBeforeAndAfterAwardAndSurvivesALaunch() throws {
        let prior = try firstWire()
        let clock = FixedClock(now: 200)
        let repository = MemoryRepository(loadResult: .loaded(.init(savedAtUnixSeconds: clock.now, state: prior.state)))
        let store = GameStore(scenario: GameContent.coreLoop, repository: repository, clock: clock)
        try store.installContent(Data("""
            {"namespace":"pilot.hatches","schemaVersion":1,"revision":1,"title":"Inspection","stories":[{
              "id":"hatches","slot":"scrap","scope":"System","headline":"Ports adopt a shared airlock standard",
              "report":"Ports are buying test rigs.","update":"The inspections have begun.","resolution":"The locks passed.",
              "supplyProgram":"ceres.airlocks","leadDays":120,"durationDays":450,"recoveryDays":120,"impacts":[
                {"station":"station.ceres-mining-one","commodity":"commodity.machinery","demandMilliPerDay":95,"delayDays":25},
                {"station":"station.ceres-mining-one","commodity":"commodity.water","supplyMilliPerDay":50},
                {"station":"station.earth-luna-gateway","commodity":"commodity.machinery","demandMilliPerDay":80}
              ]}]}
            """.utf8))
        for _ in 0..<20 where !store.state.needsSupplyReview {
            let next = try #require(store.state.world?.nextAnnouncement)
            #expect(store.send(.advanceTime(to: next)).wasAccepted)
        }
        #expect(store.state.needsSupplyReview)
        #expect(store.send(.reviewSupply).wasAccepted)
        let decision = try #require(store.state.supplyDecisions.first)
        let event = try #require(store.state.liveEvents.first { $0.id == decision.announcement })
        let parts = CommodityID(rawValue: "commodity.machinery")
        #expect(event.recapName == "Ports adopt a shared airlock standard")
        #expect(event.marketLabel(at: event.startsAt, port: ceres, item: water) == "New supply")
        #expect(event.marketLabel(at: event.startsAt, port: ceres, item: parts) == "Forecast")
        #expect(event.marketLabel(at: event.startsAt.addingDays(25), port: ceres, item: parts) == "Stock draw")
        #expect(event.marketLabel(at: event.recoversAt, port: ceres, item: parts) == "Easing")
        #expect(decision.offer != nil)
        for phase in ["open", "awarded"] {
            if phase == "awarded" { #expect(store.send(.declineSupply(decision.id)).wasAccepted) }
            repository.loadResult = .loaded(try #require(repository.savedEnvelope))
            let restored = GameStore(scenario: GameContent.coreLoop, repository: repository, clock: clock)
            #expect(restored.state == store.state)
            let entry = try #require(restored.state.supplyDecisions.first)
            for width in [360, 600, 780] {
                let request = WireRequest(awardID: decision.id)
                // Render the document directly. The platform scroll view
                // does not participate in offscreen SwiftUI snapshots.
                let screen = AwardFiling(store: restored, request: request, entry: entry, close: {})
                    .padding(20).frame(width: CGFloat(width))
                    .foregroundStyle(PortPalette.ink).background(PortPalette.deepSteel)
                    .environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: screen).cgImage)
                #expect(image.width == width && image.height > 200)
            }
        }
    }

    @Test @MainActor
    func staggeredFlareFollowsMapPreviewAndReduceMotion() throws {
        let game = try firstWire()
        let day = CoreLoopCommandHandler.gameDaySeconds
        let time = GameTime(elapsedSeconds: game.state.currentTime.elapsedSeconds + 420 * day)
        #expect(game.send(.advanceTime(to: time)).wasAccepted)
        let event = try #require(game.state.liveEvents.first { $0.kind == .storm })
        let close = try #require(event.impacts.first)
        let far = try #require(event.impacts.last)
        let nearOnset = event.begins(close)
        #expect(event.phase(at: nearOnset, port: close.station) == .active)
        #expect(event.phase(at: nearOnset, port: far.station) == .forecast)
        let scene = SystemMapScene(size: CGSize(width: 880, height: 520))
        let before = game.state
        func show(_ time: GameTime, reduced: Bool) {
            scene.configure(catalog: game.catalog, elapsedSeconds: time.elapsedSeconds, origin: mars, destination: ceres,
                            preview: true, events: [event], reducedMotion: reduced)
        }
        show(event.announcedAt, reduced: false)
        let sun = try #require(scene.childNode(withName: SystemMapScene.sunNodeName))
        let nearBody = try #require(game.catalog.stations[close.station]?.body)
        let farBody = try #require(game.catalog.stations[far.station]?.body)
        let nearNode = try #require(scene.childNode(withName: SystemMapScene.bodyNodeName(nearBody)))
        let farNode = try #require(scene.childNode(withName: SystemMapScene.bodyNodeName(farBody)))
        #expect(sun.childNode(withName: "wire.signal") == nil)
        show(nearOnset, reduced: false)
        #expect(sun.childNode(withName: "wire.signal")?.hasActions() == true)
        #expect(nearNode.childNode(withName: "wire.signal")?.hasActions() == true)
        #expect(farNode.childNode(withName: "wire.signal")?.hasActions() == false)
        show(event.begins(far), reduced: false)
        #expect(farNode.childNode(withName: "wire.signal")?.hasActions() == true)
        show(event.begins(far), reduced: true)
        #expect(sun.childNode(withName: "wire.signal")?.hasActions() == false)
        #expect(farNode.childNode(withName: "wire.signal")?.hasActions() == false)
        show(event.endsAt, reduced: true)
        #expect(sun.childNode(withName: "wire.signal") == nil)
        #expect(farNode.childNode(withName: "wire.signal") == nil)
        #expect(game.state == before)
    }

    @Test @MainActor
    func wireTimingDistinguishesPassengerMissedCutoffAndOutOfRangeBurns() throws {
        let game = try firstWire()
        let story = try #require(game.state.liveEvents.first)
        let job = try #require(story.orders.first)
        let before = GameTime(elapsedSeconds: job.dueAt.elapsedSeconds - 2 * 86_400)
        let after = GameTime(elapsedSeconds: job.dueAt.elapsedSeconds + 86_400)
        #expect(WireAdvisory.comparison(story, port: mars, arrival: before, onFoot: true).contains("No ship"))
        #expect(WireAdvisory.comparison(story, port: mars, arrival: after).contains("before arrival"))
        #expect(WireAdvisory.comparison(story, port: ceres, arrival: before, offer: job, withinTank: false).contains("tank range"))
        #expect(WireAdvisory.comparison(story, port: ceres, arrival: job.dueAt, offer: job).contains("exactly"))
        #expect(WireMove.leaders(state: game.state, catalog: game.catalog).isEmpty)
        #expect(game.send(.advanceTime(to: story.recoversAt)).wasAccepted)
        #expect(!WireMove.leaders(state: game.state, catalog: game.catalog).isEmpty)
    }

    @Test @MainActor
    func repairWhileAwayHasOneReceiptAndARevisedReopeningDate() throws {
        let game = try firstWire()
        let event = try #require(game.state.liveEvents.first)
        let desk = FreightDesk(state: game.state, catalog: game.catalog, planner: game.transferPlanner)
        let load = try #require(desk.jobs.first { $0.offer.eventID == event.id }?.best)
        let parts = try #require(load.purchases.first)
        let offer = try #require(load.offer)
        #expect(game.send(.buy(commodity: parts.commodity, quantity: parts.quantity, station: mars, ship: shipID)).wasAccepted)
        #expect(game.send(.refuel(units: load.forecast.fuelToBuy, station: mars, ship: shipID)).wasAccepted)
        #expect(game.send(.signAndDepart(offer: offer.id, burnProfile: load.forecast.quote.burnProfile, ship: shipID)).wasAccepted)
        let arrival = try #require(game.state.activeJourney?.arrivesAt)
        let before = arrival.addingDays(-10)
        #expect(game.send(.advanceTime(to: before)).wasAccepted)
        let repo = MemoryRepository(loadResult: .loaded(SaveEnvelope(savedAtUnixSeconds: 1_000, state: game.state)))
        let restored = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: FixedClock(now: 1_100))
        let message = try #require(restored.persistenceNotice?.message)
        #expect(message.contains(event.headline))
        #expect(message.contains("120 days"))
        #expect(restored.state.ledger.latest?.deliveryPayment == offer.payout(at: arrival))
        #expect(restored.state.ledger.latest?.response?.daysSaved == 120)
        #expect(restored.state.world?.history.first { $0.id == event.id }?.recoversAt.elapsedSeconds ==
                event.recoversAt.elapsedSeconds - 120 * 86_400)
        repo.loadResult = .loaded(try #require(repo.savedEnvelope))
        let again = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: FixedClock(now: 1_100))
        #expect(again.state == restored.state)
        #expect(again.persistenceNotice == nil)
    }
}

extension SpaceTraderTests {
    /// The license office signs one of three lives. An earlier origin is
    /// refused there without a save, and still signs through `.signLicense`.
    @Test @MainActor
    func licenseOfficeSignsOnlyTheThreeLives() throws {
        let scenario = GameContent.newCareer
        let registry = try #require(scenario.catalog.registry)
        for origin in [CaptainOrigin.courier, .dockworker, .corporate] {
            let repo = MemoryRepository(loadResult: .missing)
            let store = GameStore(scenario: scenario, repository: repo, clock: FixedClock(now: 100), uptime: { 1 })
            var draft = registry.draft()
            draft.origin = origin
            #expect(!store.signNewCareer(draft).wasAccepted)
            #expect(store.needsLicense && store.state == scenario.initialState)
            #expect(repo.savedEnvelope == nil)
            #expect(store.send(.signLicense(draft)).wasAccepted, "Programmatic clients keep every origin")
            #expect(store.state.captain?.license.origin == origin)
        }
        for origin in CaptainOrigin.newCareers {
            let repo = MemoryRepository(loadResult: .missing)
            let store = GameStore(scenario: scenario, repository: repo, clock: FixedClock(now: 100), uptime: { 1 })
            var draft = registry.draft()
            draft.origin = origin
            draft.home = registry.ceres
            #expect(store.signNewCareer(draft).wasAccepted)
            let license = try #require(store.state.captain?.license)
            #expect(license.origin == origin)
            #expect(license.home == (origin == .offWatch ? registry.earth : registry.ceres))
            #expect(store.state.player.credits == scenario.initialState.player.credits + origin.workingCapital)
            #expect(store.state.firstDispatch(in: store.catalog)?.lane.id == scenario.catalog.openingDispatch(for: origin)?.lane.id)
            #expect(repo.savedEnvelope != nil)
        }
    }

    @Test @MainActor
    func onlyTheSignedLicenseStartsTimeAndSavesOnce() throws {
        let scenario = GameContent.newCareer
        let registry = try #require(scenario.catalog.registry)
        let repo = MemoryRepository(loadResult: .missing)
        let clock = FixedClock(now: 100)
        let store = GameStore(scenario: scenario, repository: repo, clock: clock, uptime: { 1 })
        store.startClock()
        store.enterBackground()
        clock.now += 7200
        store.startClock()
        store.saveCurrentState()
        #expect(store.needsLicense && !store.isClockRunning)
        #expect(store.state == scenario.initialState)
        #expect(store.tick() == nil)
        #expect(repo.savedEnvelope == nil)

        let sign = GameCommand.signLicense(registry.draft())
        #expect(store.preview(sign).result.wasAccepted)
        #expect(store.needsLicense)
        #expect(store.send(sign).wasAccepted)
        #expect(!store.needsLicense && store.isClockRunning)
        let after = store.state
        #expect(after.player.credits == 2_000)
        #expect(after.currentTime == scenario.initialState.currentTime)
        #expect(!store.send(sign).wasAccepted)
        #expect(store.state == after)
        #expect(repo.savedEnvelope?.savedAtUnixSeconds == clock.now)
        repo.loadResult = .loaded(try #require(repo.savedEnvelope))
        store.stopClock()
        let resumed = GameStore(scenario: scenario, repository: repo, clock: clock)
        #expect(!resumed.needsLicense)
        #expect(resumed.state == after)
        #expect(resumed.persistenceNotice == nil)
    }

    @Test @MainActor
    func theInstallationArrivesOfflineOnceAndTheWireKeepsTheWorksHistory() throws {
        let example = try SettlementVisit.funded.scenario()
        let store = GameStore(scenario: example, repository: nil, clock: FixedClock(now: 0))
        let works = try #require(store.works.first { $0.commission != nil })
        let tender = try #require(works.commission)
        #expect(tender.origin == store.state.player.currentStation)
        let job = try #require(store.forecasts.jobs.first { $0.offer.lane.id == tender.id })
        let plan = try #require(job.best)
        let ship = try #require(store.state.player.activeShip)
        #expect(store.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship)).wasAccepted)
        let ticket = try #require(store.state.activeJourney)
        let envelope = SaveEnvelope(savedAtUnixSeconds: 0, state: store.state, catalog: store.catalog)
        let repo = MemoryRepository(loadResult: .loaded(envelope))
        let wall = FixedClock(now: 28_800)
        let morning = GameStore(scenario: GameContent.newCareer, repository: repo, clock: wall)
        #expect(morning.arrivalSummary?.station == tender.destination)
        let fitting = try #require(morning.worksBulletin)
        #expect(fitting.phase == .fitting)
        #expect(fitting.progress.built?.at == ticket.arrivesAt)
        #expect(fitting.progress.built?.credits == morning.state.ledger.latest?.deliveryPayment)
        #expect(morning.persistenceNotice?.message.contains("Lantern Toolworks · Fitting out") == true)
        #expect(morning.state.isPaused)
        repo.loadResult = .loaded(try #require(repo.savedEnvelope))
        let again = GameStore(scenario: GameContent.newCareer, repository: repo, clock: wall)
        #expect(again.state == morning.state && again.persistenceNotice == nil)
        #expect(again.send(.setPaused(false)).wasAccepted)
        let opening = try #require(fitting.progress.nextReview)
        #expect(again.send(.advanceTime(to: opening)).wasAccepted)
        #expect(again.worksNews(since: morning.state)?.contains("Full shifts") == true)
        #expect(again.worksBulletin?.id == works.id)
        #expect(again.send(.advanceTime(to: opening.addingDays(181))).wasAccepted)
        #expect(again.worksBulletin == nil)
        let report = try #require(again.works.first { $0.id == works.id })
        #expect(report.progress.history.map(\.phase) == [.funded, .fitting, .operating])
        #expect(report.currentRequests.contains { $0.commodity == works.plan.provisions })
    }

    @Test @MainActor
    func returningCaptainGetsOneReceiptWithTheNextOffersIntact() throws {
        let clock = FixedClock(now: 100)
        let repo = MemoryRepository(loadResult: .missing)
        let scenario = GameContent.newCareer
        let game = GameStore(scenario: scenario, repository: repo, clock: clock, uptime: { 50 })
        let draft = try #require(scenario.catalog.registry?.draft())
        #expect(game.send(.signLicense(draft)).wasAccepted)
        #expect(game.send(.readCaptainLog).wasAccepted)
        let shipID = try #require(game.state.player.activeShip)
        let job = try #require(game.state.firstDispatch(in: game.catalog))
        let passenger = try #require(job.lane.passenger)
        let spare = CommodityID(rawValue: "commodity.machinery")
        #expect(game.send(.sell(commodity: spare, quantity: 1, station: ceres, ship: shipID)).wasAccepted)
        #expect(game.send(.buy(commodity: water, quantity: job.quantity, station: ceres, ship: shipID)).wasAccepted)
        #expect(game.send(.signAndDepart(offer: job.id, burnProfile: .economy, ship: shipID)).wasAccepted)
        let flight = try #require(game.state.activeJourney)
        let expected = game.preview(.advanceTime(to: flight.arrivesAt))
        #expect(expected.result.wasAccepted)
        game.setClockSpeed(.x100)
        game.enterBackground()
        let before = try #require(repo.savedEnvelope)
        clock.now += 8 * 60 * 60
        game.startClock()
        game.stopClock()
        #expect(game.state == expected.state)
        #expect(game.clockSpeed == .x1)
        #expect(game.arrivalSummary?.arrivedAt == flight.arrivesAt)
        let message = try #require(game.persistenceNotice?.message)
        #expect(message.contains("Received"))
        #expect(message.contains("2 unsold items"))
        #expect(message.contains(passenger.name))
        #expect(game.state.ledger.latest?.passengerFare == passenger.fare)
        #expect(!message.contains("offline limit"))
        #expect(game.state.captain?.hasMail == true)
        #expect(game.state.captain?.received(.firstInvoice) == true)
        #expect(game.state.board.postedAt == flight.arrivesAt)
        #expect(game.state.board.offers.contains { $0.lane.name == "Lunar tug reserve" })
        let cold = GameStore(scenario: scenario, repository: MemoryRepository(loadResult: .loaded(before)), clock: clock)
        #expect(cold.state == expected.state)
        #expect(cold.arrivalSummary == game.arrivalSummary)
        repo.loadResult = .loaded(try #require(repo.savedEnvelope))
        let again = GameStore(scenario: scenario, repository: repo, clock: clock)
        #expect(again.state == expected.state)
        #expect(again.state.ledger.completedJobs == 1)
        #expect(again.persistenceNotice == nil)
    }

    @Test @MainActor
    func passengerPortraitsLoadAtBothCabinSizes() throws {
        let guests = GameContent.newCareer.catalog.freightLanes.compactMap(\.passenger)
        for guest in guests {
            let profile = try #require(guest.profile)
            let texture = SKTexture(imageNamed: profile.art.rawValue)
            #expect(texture.size() == CGSize(width: 256, height: 256), "\(profile.name)")
            for side: CGFloat in [40, 62] {
                let renderer = ImageRenderer(content: CabinPortrait(guest: guest, side: side))
                renderer.scale = 2
                let rendered = try #require(renderer.cgImage)
                #expect(rendered.width == Int(side * 2) && rendered.height == Int(side * 2))
            }
        }
    }

    @Test @MainActor
    func portraitRosterIsCompleteAndAvailableInTheApp() throws {
        let all = CaptainPortrait.allCases
        #expect(all.count == 10)
        #expect(all.filter { $0.rawValue.hasPrefix("m") }.count == 5)
        #expect(all.filter { $0.rawValue.hasPrefix("f") }.count == 5)
        #expect(Set(all.map(\.art)).count == 10)
        #expect(Set(AssetManifest.keepsakes).count == CaptainOrigin.allCases.count)
        for origin in CaptainOrigin.allCases {
            #expect(AssetManifest.all.contains(origin.keepsake))
            #expect(SKTexture(imageNamed: origin.keepsake.rawValue).size() == CGSize(width: 756, height: 330))
        }
        for portrait in all {
            #expect(AssetManifest.all.contains(portrait.art))
            let image = SKTexture(imageNamed: portrait.art.rawValue)
            #expect(image.size() == CGSize(width: 256, height: 256))
        }
    }
}

extension SpaceTraderTests {
    @Test @MainActor
    func pauseFreezesTheInterpolatedClockAcrossBackgroundAndColdLaunch() throws {
        let wall = FixedClock(now: 200)
        let repo = MemoryRepository(loadResult: .missing)
        var uptime = 60.0
        let store = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: wall, uptime: { uptime })
        store.startClock()
        let start = store.state.currentTime
        uptime += 0.25
        #expect(store.send(.setPaused(true)).wasAccepted)
        #expect(!store.isClockRunning)
        #expect(store.state.currentTime.elapsedSeconds == start.elapsedSeconds)
        let frozen = store.state
        uptime += 500
        #expect(store.mapClock.value(at: uptime) == Double(frozen.currentTime.elapsedSeconds))
        #expect(store.tick() == nil)
        store.enterBackground()
        let save = try #require(repo.savedEnvelope)
        wall.now += 28_800
        store.startClock()
        #expect(store.state == frozen)
        repo.loadResult = .loaded(save)
        let reopened = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: wall, uptime: { uptime })
        reopened.startClock()
        #expect(reopened.state == frozen)
        #expect(reopened.persistenceNotice == nil)
        #expect(reopened.send(.setPaused(false)).wasAccepted)
        #expect(reopened.isClockRunning)
        uptime += 86_400
        reopened.stopClock()
        #expect(reopened.state.currentTime == frozen.currentTime.addingDays(1))
        #expect(repo.savedEnvelope?.state == reopened.state)
        store.stopClock()
    }

    @Test @MainActor
    func closingAReviewWindowKeepsTheOtherGameWindowRunning() {
        var uptime = 25.0
        let store = GameStore(scenario: GameContent.coreLoop, repository: nil, clock: FixedClock(now: 0), uptime: { uptime })
        let start = store.state.currentTime
        let a = UUID(), b = UUID()
        store.showWindow(a)
        store.showWindow(b)
        uptime += 2
        store.beginOrderReview(a)
        uptime += 300
        store.hideWindow(a)
        #expect(!store.isReviewingOrders)
        #expect(store.isClockRunning)
        #expect(store.state.currentTime == GameTime(elapsedSeconds: start.elapsedSeconds + 2))
        uptime += 3
        store.hideWindow(b)
        #expect(!store.isClockRunning)
        #expect(store.state.currentTime == GameTime(elapsedSeconds: start.elapsedSeconds + 5))
    }

    @Test @MainActor
    func onlyTheLastOpenOrderEditorReleasesTheClockAndNeverClearsPause() throws {
        var uptime = 50.0
        let store = GameStore(scenario: GameContent.coreLoop, repository: nil, clock: FixedClock(now: 0), uptime: { uptime })
        let a = UUID(), b = UUID()
        store.startClock()
        uptime += 1
        store.beginOrderReview(a)
        let held = store.state
        store.beginOrderReview(b)
        #expect(!store.isClockRunning)
        #expect(store.tick() == nil)
        uptime += 60
        store.endOrderReview(a)
        #expect(!store.isClockRunning)
        #expect(store.state == held)
        store.endOrderReview(b)
        #expect(store.isClockRunning)
        #expect(store.state == held)
        store.send(.setPaused(true))
        store.beginOrderReview(a)
        store.endOrderReview(a)
        #expect(store.state.isPaused)
        #expect(!store.isClockRunning)
        store.stopClock()
    }

    @Test @MainActor
    func acceleratedDepartureAndOvernightRunStopAtTheSameSecondWithOneReceipt() throws {
        var uptime = 5.0
        let wall = FixedClock(now: 500)
        let repo = MemoryRepository(loadResult: .missing)
        let store = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: wall, uptime: { uptime })
        store.startClock()
        let date = store.state.currentTime.addingDays(6)
        let leg = ScheduledLeg(origin: ceres, destination: mars, burn: .economy, departure: date,
                               latestDeparture: date, purchases: [.init(item: water, quantity: 2, unitCeiling: 50)],
                               maximumSpend: 1_200, minimumSpotProceeds: 1)
        let preview = try store.transferPlanner.project(leg, from: store.state, catalog: store.catalog)
        #expect(store.send(.schedule(.route([leg]), ship: shipID)).wasAccepted)
        #expect(store.mapClock.limit == Double(date.elapsedSeconds))
        let armed = try #require(repo.savedEnvelope)
        store.setClockSpeed(.x100)
        uptime += 0.25
        store.setClockSpeed(.x10)
        #expect(store.state.activeJourney?.departedAt == date)
        #expect(store.state.currentTime == date.addingDays(19))
        uptime += 2_000
        store.stopClock()
        #expect(store.state.isPaused)
        #expect(store.mapClock.rate == 0)
        #expect(store.clockSpeed == .x1)
        #expect(store.arrivalSummary?.station == mars)
        #expect(store.state.ledger.latest == preview.receipt)
        #expect(store.state.currentTime == preview.flight.arrivesAt)
        repo.loadResult = .loaded(armed)
        wall.now += 28_800
        let morning = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: wall)
        #expect(morning.state == store.state)
        #expect(morning.arrivalSummary == store.arrivalSummary)
        #expect(morning.persistenceNotice?.message.contains("Route complete") == true)
        #expect(morning.persistenceNotice?.message.contains("Cash") == true)
        #expect(repo.savedEnvelope?.state == morning.state)
    }
}

extension SpaceTraderTests {
    @Test @MainActor
    func aRepricedJobRequiresAnExplicitReviewAndPreservesSpendingLimits() throws {
        let prior = makeStore()
        let desk = FreightDesk(state: prior.state, catalog: prior.catalog, planner: prior.transferPlanner,
                               windows: false, profiles: [.economy])
        let load = try #require(desk.jobs.first { $0.offer.lane.id == .arcadiaCoolant }?.best)
        var approved = ScheduledLeg(plan: load)
        approved.departure = prior.state.currentTime.addingDays(10)
        approved.maximumSpend += 100
        #expect(prior.send(.schedule(.route([approved]), ship: shipID)).wasAccepted)
        let repository = MemoryRepository(loadResult: .loaded(SaveEnvelope(savedAtUnixSeconds: 0, state: prior.state)))
        var scenario = GameContent.coreLoop
        let index = try #require(scenario.catalog.freightLanes.firstIndex { $0.id == .arcadiaCoolant })
        scenario.catalog.freightLanes[index].payment += 1
        let store = GameStore(scenario: scenario, repository: repository, clock: FixedClock(now: 100))
        let before = store.state
        #expect(before.orders.active == nil && !before.isPaused)
        #expect(before.orders.revision?.leg == approved)
        #expect(before.player == prior.state.player)
        #expect(!store.preview(.schedule(.route([approved]), ship: shipID)).result.wasAccepted)
        // The stopped leg returns to the shared plan on its own terms and
        // limits. The new price is shown, never adopted without the captain.
        let held = try #require(store.stoppedPlan())
        #expect(held.approved == [approved] && !held.planMatches)
        #expect(store.reviewStoppedRoute(held)?.wasAccepted == true)
        let draft = try #require(store.voyageDraft)
        #expect(draft.first?.offer == approved.offer)
        #expect(draft.first?.maximumSpend == approved.maximumSpend && draft.first?.purchases == approved.purchases)
        let review = try #require(store.voyageReview())
        guard case .changed? = review.jobs.first?.status else {
            Issue.record("The repriced posting needs review")
            return
        }
        let live = try #require(review.jobs.first?.live)
        #expect(live.id == approved.offer?.id && live.lane.payment == scenario.catalog.freightLanes[index].payment)
        #expect(throws: CommandRejection.self) { try store.planAuthorization(.approve(legs: 1)).get() }
        #expect(store.state.player == before.player && store.state.orders == before.orders)
        try #require(store.editVoyage { try $0.updateFirst { $0.offer = live } }.wasAccepted)
        let approval = try store.planAuthorization(.approve(legs: 1)).get()
        #expect(store.approvePlan(approval).wasAccepted)
        #expect(store.state.orders.active?.leg?.offer == live && store.state.orders.active?.leg?.maximumSpend == approved.maximumSpend)
        // The held leg keeps its own departure: the job is signed then.
        let departure = try #require(store.state.orders.active?.leg?.departure)
        #expect(departure == approved.departure && store.state.activeJourney == nil)
        try #require(store.send(.advanceTime(to: departure.addingDays(1))).wasAccepted)
        #expect(store.state.activeJourney?.manifest.contract == live)
    }

    @Test(arguments: CaptainOrigin.allCases)
    @MainActor func firstRouteMatchesTheLicenseAndDockWithTheSpareStillAboard(_ origin: CaptainOrigin) throws {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let registry = try #require(scenario.catalog.registry)
        var license = registry.draft()
        license.origin = origin
        if origin == .offWatch { license.home = registry.earth }
        let store = GameStore(scenario: scenario, repository: nil, clock: FixedClock(now: 0), gameSecondsPerRealSecond: 0)
        #expect(store.send(.signLicense(license)).wasAccepted)
        let start = store.state
        let lead = try #require(start.firstDispatch(in: store.catalog))
        let suggested = try #require(store.forecasts.suggestions.lead)
        #expect(suggested.offer == lead)
        #expect(store.proposeVoyage(PlannerIntent(suggested)) == nil)
        let draft = try #require(store.voyageDraft)
        #expect(draft.first?.offer == lead)
        let quote = try #require(store.voyageReview()?.quote.stops.first)
        let projection = try #require(quote.projection)
        #expect(projection.receipt.manifest.passenger == lead.lane.passenger)
        #expect(projection.receipt.realizedNet > 0)
        #expect((quote.limits?.spend ?? .max) <= start.player.credits)
        #expect(store.state.player == start.player && store.state.board == start.board)
    }

    @Test @MainActor
    func plannerHandoffCarriesPurchaseWindowAndPinnedLimitsWithoutMutatingTheDock() throws {
        let store = makeStore()
        let start = store.state
        let desk = FreightDesk(state: start, catalog: store.catalog, planner: store.transferPlanner,
                               windows: false, profiles: [.economy])
        let job = try #require(desk.jobs.first { $0.offer.lane.name == "Arcadia coolant" }?.best)
        var intent = PlannerIntent(job)
        intent.preferWindow = true
        #expect(store.proposeVoyage(intent) == nil)
        var draft = try #require(store.voyageDraft)
        #expect(draft.first?.offer == job.offer)
        #expect(draft.goods.first?.quantity == job.purchases.first?.quantity)
        #expect(draft.timing == .window)
        let window = try #require(store.voyageReview()?.quote.stops.first)
        #expect(!window.departsNow, "A window departure is approved, not flown now")
        // Every limit the captain sets stays with the leg.
        let delay = start.currentTime.addingDays(4)
        let edited = store.editVoyage { draft in
            try draft.setTiming(.at(delay))
            try draft.updateFirst { leg in
                leg.burn = .standard
                leg.fuelReserve = 9
                leg.maximumSpend = 740
                leg.purchases[0].unitCeiling = 35
                leg.minimumSpotProceeds = 135
            }
        }
        try #require(edited.wasAccepted)
        draft = try #require(store.voyageDraft)
        #expect(draft.timing == .at(delay) && draft.burn == .standard && draft.fuelReserve == 9)
        #expect(draft.first?.maximumSpend == 740 && draft.goods.first?.unitCeiling == 35)
        #expect(draft.first?.minimumSpotProceeds == 135)
        let delayed = try #require(store.voyageReview()?.quote.stops.first)
        #expect(delayed.departure == delay)
        // Following the quote again clears only the cap.
        try #require(store.editVoyage { try $0.updateFirst { $0.maximumSpend = nil } }.wasAccepted)
        let follows = try #require(store.voyageReview()?.quote.stops.first?.limits)
        #expect(follows.followsQuote && store.voyageDraft?.goods.first?.unitCeiling == 35)
        #expect(store.state.player == start.player && store.state.board == start.board)
    }

    @Test @MainActor
    func threeLegDraftProposesContinuationsAndUndoRestoresExactTerms() throws {
        let store = makeStore()
        let initial = store.state
        let one = try planSuggestedRoute(store, legs: 1)
        let draft = try planSuggestedRoute(store, legs: 3)
        #expect(draft.stops.count == 3 && draft.stops.first == one.stops.first)
        let quote = try #require(store.voyageReview()?.quote)
        #expect(quote.issue == nil && quote.stops.allSatisfy { $0.projection != nil })
        #expect(quote.stops[1].projection?.start == quote.stops[0].projection?.arrival.currentTime)
        let proposed = store.preview(.approveVoyagePlan(ship: shipID, legs: 3, revision: draft.revision))
        #expect(proposed.result.wasAccepted)
        #expect(store.state.player == initial.player && store.state.orders == initial.orders)
        let catalog = store.catalog, state = store.state
        let edited = store.editVoyage { draft in
            for key in draft.stops.dropFirst().map(\.key).reversed() { _ = try draft.removeStop(key, state, catalog) }
        }
        try #require(edited.wasAccepted)
        #expect(store.voyageDraft?.stops == one.stops, "Removing the continuations restores the first leg's exact terms")
    }

    @Test @MainActor
    func anApprovedWaitSurvivesAWarmBackgroundAndAShortLivedAlertAppearsInTheRecap() throws {
        var game = GameContent.coreLoop
        game.initialState.markets[ceres]?.listings[water] = MarketListing(stock: 50)
        game.catalog.stations[ceres]?.marketRules[water]?.productionMilliPerDay = 2_000
        let wall = FixedClock(now: 600)
        let repo = MemoryRepository(loadResult: .missing)
        let store = GameStore(scenario: game, repository: repo, clock: wall, uptime: { 100 })
        store.startClock()
        let through = store.state.currentTime.addingDays(75)
        let limit = LimitOrder(station: ceres, buy: .init(item: water, quantity: 2, unitCeiling: 30),
                               maximumSpend: 60, through: through)
        let signal = PriceWatch(station: ceres, item: water, side: .buy, target: 32)
        #expect(store.send(.watch(signal)).wasAccepted)
        #expect(store.send(.schedule(.purchase(limit), ship: shipID)).wasAccepted)
        #expect(store.state.orders.active != nil)
        store.setClockSpeed(.x100)
        store.enterBackground()
        wall.now += 86_400
        store.startClock()
        #expect(store.clockSpeed == .x1)
        #expect(store.state.isPaused && !store.isClockRunning)
        #expect(store.state.currentTime < through)
        #expect(store.state.orders.watches.isEmpty)
        #expect(store.state.orders.latest?.kind == .filled)
        #expect(store.persistenceNotice?.message.contains("ask reached") == true)
        #expect(store.persistenceNotice?.message.contains("Order filled") == true)
        #expect(repo.savedEnvelope?.state == store.state)
        store.stopClock()
    }
}

#if DEBUG || DOCK_TOUR
extension SpaceTraderTests {
    @Test(arguments: ShipyardVisit.allCases.filter { $0.phase == nil }) @MainActor
    func yardPreviewsReachACharterAndEachFactoryChange(_ visit: ShipyardVisit) throws {
        let sample = try #require(visit.scenario())
        let store = GameStore(scenario: sample, repository: nil, clock: FixedClock(now: 0))
        let now = store.state.currentTime
        let catalog = store.catalog
        #expect(!store.canSave && !store.needsLicense)
        #expect(catalog.yardBulletins(at: now).first?.id == visit.bulletin)
        let ship = try #require(store.state.player.boardedShip)
        if visit == .clipper {
            #expect(catalog.shipIntroductions.first?.launch == now)
            #expect(ship.hull.rawValue == "hull.design.northlight.vesper" && ship.system == .longwing && ship.fitting == .freightRack)
            #expect(store.state.player.currentStation == ceres)
        } else {
            let company = try #require(catalog.builderTransitions.first)
            #expect((visit == .withdrawal ? company.withdrawal : company.closure) == now)
            #expect(ship.system == .relay && ship.fitting == .auxiliaryTank)
            if visit == .lastRun {
                #expect(store.state.activeJourney != nil && store.state.isPaused)
                #expect(store.state.orders.active != nil)
            }
        }
    }

    @Test(arguments: ShipyardVisit.allCases.filter { $0.phase != nil }) @MainActor
    func yardVisitsStartWithAWorkingRefitAndNoSave(_ visit: ShipyardVisit) throws {
        let sample = try #require(visit.scenario())
        let store = GameStore(scenario: sample, repository: nil, clock: FixedClock(now: 0))
        let line = try #require(store.catalog.shipProductions.first)
        let state = store.state
        let boat = try #require(state.player.boardedShip)
        #expect(!store.canSave && !store.needsLicense && !state.isPaused)
        #expect(state.player.currentStation?.rawValue == "station.earth-luna-gateway")
        #expect(state.ledger.serviceTrips == 2)
        #expect(boat.hull == line.original && boat.system == .relay && boat.fitting == .auxiliaryTank)
        #expect(line.phase(at: state.currentTime) == visit.phase)
        if visit != .announcement {
            let offer = try state.purchaseQuote(for: line.successor, trading: boat.id,
                                                includingEquipment: true, catalog: store.catalog)
            #expect(offer.canPurchase && offer.equipmentCredit > 0)
        }
    }

    @Test @MainActor
    func productionHeadlineRunsOnceAndTheDealerOpensTheSelectedSerial() throws {
        let scene = try #require(ShipyardVisit.announcement.scenario())
        let line = try #require(scene.catalog.shipProductions.first)
        let then = scene.initialState.currentTime
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: scene.initialState, catalog: scene.catalog)
        let files = MemoryRepository(loadResult: .loaded(saved))
        let wall = FixedClock(now: line.launch.elapsedSeconds - then.elapsedSeconds)
        let store = GameStore(scenario: GameContent.coreLoop, repository: files, clock: wall)
        #expect(store.state.currentTime == line.launch)
        #expect(store.persistenceNotice?.message.contains("Caravel Reach goes on sale") == true)
        #expect(store.shipyardNews(since: line.launch) == nil)
        files.loadResult = .loaded(try #require(files.savedEnvelope))
        let again = GameStore(scenario: GameContent.coreLoop, repository: files, clock: wall)
        #expect(again.persistenceNotice?.message.contains("Caravel Reach") != true)
        #expect(again.catalog.shipProductions == [line])
        let port = try #require(again.state.player.currentStation)
        let current = try #require(again.state.player.boardedShip)
        let next = try #require(again.catalog.hulls[line.successor])
        let proposal = ShipPlanFit(current)
        let fresh = next.stockShip(id: current.id, serial: 1)
        let fitted = proposal.applying(to: fresh)
        #expect(ShipFinish(next, ship: nil) == ShipFinish(next, ship: fresh))
        #expect(ShipFinish(next, ship: fitted).paint == .glacier)
        for boat in [fresh, fitted] {
            for rooms in [false, true] {
                let finish = ShipFinish(next, ship: boat, cutaway: rooms)
                #expect(ShipPainter.image(finish) != nil)
            }
        }
        #expect(again.send(.advanceTime(to: line.retirement)).wasAccepted)
        let listing = try #require(again.state.usedShips(at: port, catalog: again.catalog).first { $0.isLeaseReturn })
        #expect(listing.ship.system != nil && listing.ship.hull == line.original)
        let navigation = GameNavigation()
        navigation.showDealer(line.original, listing: listing.id)
        #expect(navigation.tab == .hangar && navigation.harborDesk == .dealers)
        #expect(navigation.dealerFocus?.listing == listing.id)
        #expect(again.state.player.boardedShip == current)
        let purchase = try again.state.purchaseQuote(listing: listing.id, catalog: again.catalog)
        #expect(again.send(.purchase(purchase)).wasAccepted)
        #expect(again.state.player.boardedShip?.id == listing.id)
        #expect(again.state.player.ownedShips[current.id]?.berth == port)
    }

    @Test(arguments: FamilyVisit.allCases) @MainActor
    func temporaryCaptainsReachTheChosenLetterOrIndustrialOutcome(_ visit: FamilyVisit) throws {
        let sample = try #require(visit.scenario())
        let state = sample.initialState
        let run = try #require(state.campaigns.first)
        #expect(state.captain != nil)
        #expect(!state.isTravelling && !state.isPaused)
        let store = GameStore(scenario: sample, repository: nil, clock: FixedClock(now: 0))
        #expect(!store.canSave)
        #expect(store.state == state)
        let receipt = try #require(state.ledger.latest)
        #expect(state.correspondence(for: receipt).map(\.id) == [run.id])
        switch visit {
        case .letter: #expect(run.active?.id == "dry-dock")
        case .bids: #expect(run.active?.offers.count == 2 && state.player.currentStation == ceres)
        case .hearing: #expect(run.active?.offers.count == 1 && run.visits.count == 3)
        case .acquired: #expect(run.ending(in: sample.catalog) == "sold")
        case .cooperative: #expect(run.ending(in: sample.catalog) == "cooperative")
        case .closed:
            #expect(run.ending(in: sample.catalog) == "breakers")
            #expect(state.markets[mars]?.industry?.change.status == .closed)
        }
    }

    @Test @MainActor
    func projectBulletinSurvivesAnOvernightDeliveryAndExpiresIndependentlyOfThePlant() throws {
        let underway = try #require(NorthCutVisit.underway.scenario())
        let outbound = GameStore(scenario: underway, repository: nil, clock: FixedClock(now: 0))
        let order = try #require(outbound.projects.first?.signed?.manifest.contract)
        #expect(order.lane.id == .northCutControls)
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: outbound.state)
        let repository = MemoryRepository(loadResult: .loaded(saved))
        let wall = FixedClock(now: 28_800)
        let morning = GameStore(scenario: GameContent.newCareer, repository: repository, clock: wall)
        let news = try #require(morning.projectNews)
        #expect(news.online && news.onAir && news.signed == nil)
        #expect(morning.persistenceNotice?.message.contains("North Cut Refinery is online.") == true)
        #expect(morning.arrivalSummary?.station == news.site.station)
        #expect(morning.state.isPaused)
        repository.loadResult = .loaded(try #require(repository.savedEnvelope))
        let again = GameStore(scenario: GameContent.newCareer, repository: repository, clock: wall)
        #expect(again.state == morning.state)
        #expect(again.persistenceNotice == nil)
        #expect(again.send(.setPaused(false)).wasAccepted)
        #expect(again.send(.advanceTime(to: again.state.currentTime.addingDays(365))).wasAccepted)
        #expect(again.projectNews == nil)
        #expect(again.projects.first?.records == news.records)
        #expect(again.projects.first?.online == true)
    }
}
#endif

@MainActor
struct CabinPlanningTests {
    private func desk() throws -> (GameStore, PassengerDesk) {
        var scenario = GameContent.coreLoop
        let model = try #require(scenario.catalog.hulls[ShipHullID(rawValue: "hull.manta")])
        let ship = try #require(scenario.initialState.player.activeShip)
        let dealer = try #require(model.dealers.first)
        scenario.initialState.player.currentStation = dealer
        scenario.initialState.player.credits = 20_000
        scenario.initialState.worldSeed = 31
        scenario.initialState.player.ownedShips[ship] = model.stockShip(id: ship, serial: 1)
        scenario.initialState.board = .posted(for: scenario.initialState, catalog: scenario.catalog)
        let store = GameStore(scenario: scenario, repository: nil, clock: FixedClock(now: 0), uptime: { 0 })
        return (store, PassengerDesk(state: store.state, catalog: store.catalog, planner: store.transferPlanner))
    }

    @Test func chosenGroupsSurviveTheChartAndOrderEditor() throws {
        let (store, board) = try desk()
        let initial = store.state
        let flight = try #require(board.departures.compactMap(\.nextShift).first {
            $0.cabin?.readyAt == $0.cabin?.nextShift
        })
        let party = try #require(flight.cabin)
        let plan = PlannerIntent(flight)
        #expect(plan.boardingTime == party.nextShift)
        #expect(store.proposeVoyage(plan) == nil)
        let draft = try #require(store.voyageDraft)
        #expect(draft.timing == .at(party.nextShift) && draft.firstLegCabin == party)
        let quote = try #require(store.voyageReview()?.quote.stops.first?.projection)
        #expect(quote.receipt.passengerFare == flight.forecast.manifest.passengers?.payout)
        #expect(quote.net == flight.forecast.net)
        try #require(store.editVoyage { try $0.setTiming(.now) }.wasAccepted)
        #expect(store.voyageReview()?.blocked == true, "The group isn't ready to board now")
        #expect(store.voyageDraft?.firstLegCabin == party, "A timing change never drops the group")
        try #require(store.editVoyage { try $0.setTiming(.at(party.nextShift)) }.wasAccepted)
        #expect(store.voyageReview()?.blocked == false)
        try #require(store.editVoyage { try $0.updateFirst { $0.cabin = nil } }.wasAccepted)
        #expect(store.voyageDraft?.firstLegCabin == nil && store.voyageDraft?.timing == .at(party.nextShift))
        #expect(store.proposeVoyage(plan) == nil)
        #expect(store.voyageDraft?.firstLegCabin == party)
        #expect(store.state.player == initial.player && store.state.board == initial.board)
    }

    @Test func threeCabinLegsKeepTheirOwnGroupsAndSpendLimits() throws {
        let (store, board) = try desk()
        let before = store.state
        let draft = try planSuggestedRoute(store, legs: 3, cabins: true)
        let first = try #require(draft.firstLegCabin)
        #expect(draft.cabins.count == 3)
        #expect(board.departures.compactMap(\.now).contains { $0.cabin == first })
        let review = try #require(store.voyageReview())
        #expect(review.quote.stops.allSatisfy { ($0.limits?.spend ?? 0) <= ($0.limits?.maximumSpend ?? 0) })
        let id = try #require(before.player.activeShip)
        let proposed = store.preview(.approveVoyagePlan(ship: id, legs: 3, revision: draft.revision))
        #expect(proposed.result.wasAccepted && store.state.player == before.player)
        #expect(proposed.state.activeJourney?.manifest.passengers?.booking == first)
        let readout = MenuBarReadout(state: proposed.state, catalog: store.catalog)
        #expect(readout.heading == first.seatLabel && readout.inSpace)
        let finish = try #require(review.quote.stops.last?.projection)
        #expect(store.approvePlan(try store.planAuthorization(.approve(legs: 3)).get()).wasAccepted)
        #expect(store.send(.advanceTime(to: finish.flight.arrivesAt)).wasAccepted)
        #expect(store.state.orders.active == nil && store.state.isPaused)
        #expect(store.state.ledger.paidTrips == 3)
        #expect(store.state.ledger.passengersCarried == draft.cabins.map(\.seats).reduce(0, +))
        #expect(store.state.player.credits == finish.arrival.player.credits)
    }

    @Test func passengerDisembarkationAppearsInTheColdStartRecap() throws {
        let (store, board) = try desk()
        let plan = try #require(board.departures.compactMap(\.now).first)
        let party = try #require(plan.cabin)
        let id = try #require(store.state.player.activeShip)
        let command = GameCommand.carryPassengers(party, burn: plan.forecast.quote.burnProfile,
                                                 maximumFuelCost: plan.forecast.topUpCost, ship: id)
        #expect(store.send(command).wasAccepted)
        let repo = MemoryRepository(loadResult: .loaded(.init(savedAtUnixSeconds: 0, state: store.state)))
        let resumed = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: FixedClock(now: 28_800))
        #expect(resumed.state.ledger.latest?.manifest.passengers?.booking == party)
        #expect(resumed.state.ledger.paidTrips == 1)
        guard case .offlineProgress(_, _, let recap) = resumed.persistenceNotice else {
            Issue.record("The completed crossing needs a recap")
            return
        }
        #expect(recap?.contains(party.seatLabel) == true)
    }
}

// Fix 4: selected arrival sales and explicit per-good order sales.
extension SpaceTraderTests {
    @Test @MainActor
    func aSelectedPartOfTheArrivalCargoSellsOnceAndKeepsTheRest() throws {
        let repo = MemoryRepository(loadResult: .missing)
        let game = GameStore(scenario: GameContent.coreLoop, repository: repo, clock: FixedClock(now: 50))
        #expect(game.send(.depart(destination: mars, burnProfile: .standard, ship: shipID)).wasAccepted)
        let flight = try #require(game.state.activeJourney)
        #expect(game.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        let desk = game.forecasts
        let report = try #require(desk.arrival)
        let good = try #require(report.offerable.keys.sorted { $0.rawValue < $1.rawValue }.first)
        let aboard = try #require(game.state.player.boardedShip?.cargo[good])
        try #require(aboard >= 1)
        let one = CargoDisposal(selling: [good: 1])
        let sale = try #require(desk.arrivalSale(one))
        #expect(sale.selection == one)
        #expect(sale.bids.map(\.basis.quantity) == [1])
        #expect(sale.kept[good, default: 0] == aboard - 1)
        #expect(sale.cashAfter == game.state.player.credits + sale.proceeds)
        #expect(desk.arrivalSale(.keepAll)?.command == nil)
        let command = try #require(sale.command)
        let paid = game.preview(command)
        #expect(paid.result.wasAccepted)
        let before = game.state
        let selected = desk.afterSelling(report.id, selection: one) { paid }
        let cached = desk.afterSelling(report.id, selection: one) {
            Issue.record("The same selection ran its sale again")
            return paid
        }
        #expect(selected.shortlist() == cached.shortlist())
        var everything = false
        _ = desk.afterSelling(report.id, selection: .everything(in: report.offerable)) {
            everything = true
            return game.preview(report.sale)
        }
        #expect(everything)
        #expect(game.state == before)
        #expect(game.send(command).wasAccepted)
        #expect(game.state.player.boardedShip?.cargo[good, default: 0] == aboard - 1)
        #expect(game.state.player.credits == sale.cashAfter)
        #expect(game.forecasts.accounts.recent.last?.net == sale.netAfter)
        #expect(repo.savedEnvelope?.state == game.state)
        #expect(!game.send(command).wasAccepted)
        // The rest of a partly sold good defaults to staying aboard, so the
        // Sell button cannot re-arm it, now or after a relaunch. A deliberate
        // further sale still quotes every remaining unit.
        func holdsBack(_ store: GameStore, sourceLocation: SourceLocation = #_sourceLocation) throws {
            let next = try #require(store.forecasts.arrival, sourceLocation: sourceLocation)
            #expect(next.defaultSelection[good] == 0, sourceLocation: sourceLocation)
            let button = store.forecasts.arrivalSale(next.defaultSelection)
            #expect(button?.bids.contains { $0.basis.commodity == good } != true, sourceLocation: sourceLocation)
            if aboard > 1 {
                #expect(store.forecasts.arrivalSale(CargoDisposal(selling: [good: 1]))?.command != nil, sourceLocation: sourceLocation)
            }
        }
        try holdsBack(game)
        let saved = try #require(repo.savedEnvelope)
        let relaunched = GameStore(scenario: GameContent.coreLoop, repository: MemoryRepository(loadResult: .loaded(saved)),
                                   clock: FixedClock(now: 50))
        try holdsBack(relaunched)
    }
}

/// The basis and source revision of each pricing, in the order they ran.
private actor PricingOrder {
    private(set) var bases: [AdviceBasis] = []
    private(set) var revisions: [UInt64] = []
    func note(_ basis: AdviceBasis, _ revision: UInt64) {
        bases.append(basis)
        revisions.append(revision)
    }
}

/// Records whether each arrival pricing was handed the kept hold.
private actor ReuseLog {
    private(set) var notes: [Bool] = []
    func note(_ reused: Bool) { notes.append(reused) }
    func clear() { notes.removeAll() }
}

/// Holds each pricing until released. Both waits are bounded (two minutes,
/// a hang guard only, never a timing check) so a broken advisor fails a
/// test instead of hanging it: waiting for a pricing that never starts
/// returns false, and a pricing nobody releases (an extra one) is let
/// through after the limit and marked `overheld`.
private actor PricingGate {
    private var started: [Int: (waiter: CheckedContinuation<Bool, Never>, timeout: Task<Void, Never>)] = [:]
    private var held: [Int: (pricing: CheckedContinuation<Void, Never>, timeout: Task<Void, Never>)] = [:]
    private var next = 0
    private var entered = false
    private(set) var running = 0
    private(set) var mostAtOnce = 0
    private(set) var overheld = false
    private let limit: Duration = .seconds(120)

    func enter() async {
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        entered = true
        for (waiter, timeout) in started.values {
            timeout.cancel()
            waiter.resume(returning: true)
        }
        started.removeAll()
        next += 1
        let id = next
        await withCheckedContinuation { pricing in
            let timeout = Task {
                guard (try? await Task.sleep(for: limit)) != nil else { return }
                self.letThrough(id)
            }
            held[id] = (pricing, timeout)
        }
        running -= 1
    }

    func waitUntilEntered() async -> Bool {
        if entered { return true }
        next += 1
        let id = next
        return await withCheckedContinuation { waiter in
            let timeout = Task {
                guard (try? await Task.sleep(for: limit)) != nil else { return }
                self.expire(id)
            }
            started[id] = (waiter, timeout)
        }
    }

    private func expire(_ id: Int) {
        started.removeValue(forKey: id)?.waiter.resume(returning: false)
    }

    private func letThrough(_ id: Int) {
        guard let entry = held.removeValue(forKey: id) else { return }
        overheld = true
        entry.pricing.resume()
    }

    func release() {
        entered = false
        for (pricing, timeout) in held.values {
            timeout.cancel()
            pricing.resume()
        }
        held.removeAll()
    }
}

/// Beta 24: Next loads is priced off the main actor. Results must match the
/// synchronous Ledger exactly and must never outlive the decisions they
/// were priced for. No timing is measured here; see PERFORMANCE.md.
@MainActor
struct OnwardAdvisorTests {
    private let ceres = StationID(rawValue: "station.ceres-mining-one")
    private let water = CommodityID(rawValue: "commodity.water")

    private func signed(_ origin: CaptainOrigin = .dockworker, rate: Int64? = nil) throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        // A fixed uptime: stopping the clock commits no real time.
        let store = GameStore(scenario: scenario, repository: nil, clock: FixedClock(now: 0),
                              gameSecondsPerRealSecond: rate, uptime: { 0 })
        var license = try #require(store.catalog.registry?.draft())
        license.origin = origin
        try #require(store.send(.signLicense(license)).wasAccepted)
        // Signing starts the foreground clock. Tests step it explicitly so
        // no wall-clock tick lands while a pricing is awaited.
        store.stopClock()
        try #require(!store.isClockRunning)
        return store
    }

    private func same(_ a: OnwardAdvice, _ b: OnwardAdvice, location: SourceLocation = #_sourceLocation) {
        for priority in TradePriority.allCases {
            for immediate in [false, true] {
                for sell in [false, true] {
                    #expect(a.shortlist(priority, immediate: immediate, sell: sell)
                        == b.shortlist(priority, immediate: immediate, sell: sell), sourceLocation: location)
                    #expect(a.ranked(priority, immediate: immediate, sell: sell)
                        == b.ranked(priority, immediate: immediate, sell: sell), sourceLocation: location)
                }
                #expect(a.keepAdvantage(priority, immediate: immediate) == b.keepAdvantage(priority, immediate: immediate),
                        sourceLocation: location)
            }
        }
        #expect(a.sale == b.sale && a.retained == b.retained && (a.selling == nil) == (b.selling == nil),
                sourceLocation: location)
    }

    private func gated(_ gate: PricingGate) -> OnwardAdvisor {
        OnwardAdvisor { basis, inputs, kept in
            await gate.enter()
            return PricedAdvice.price(basis, inputs, keeping: kept)
        }
    }

    @Test func theHoldIsPricedOffTheMainActorExactlyAsTheLedgerPricesIt() async throws {
        let store = try signed()
        await store.advisor.load(.hold, from: store)
        let priced = try #require(store.advisor.advice(.hold, at: store.adviceClock))
        #expect(priced.revision == store.revision && !priced.afterSale && !priced.keeping)
        #expect(!priced.advice.shortlist().isEmpty)
        same(priced.advice, store.forecasts.advice)
        // The same revision is never priced twice.
        let pricings = store.advisor.pricings
        await store.advisor.load(.hold, from: store)
        #expect(store.advisor.pricings == pricings)
    }

    /// The Pipit lands full at Vesta. Every sale choice prices as the
    /// Ledger did inline: the selected sale, the whole bid, or the hold.
    @Test func anArrivalPricesEachSaleChoiceAsTheLedgerDidInline() async throws {
        let game = try signed(.ownName)
        let ship = try #require(game.state.player.activeShip)
        let vesta = StationID(rawValue: "station.vesta-quiet-works")
        try #require(game.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let party = try #require(game.forecasts.passengers.offers.first { $0.id == vesta })
        let rafi = try #require(party.parties.first { $0.lead.name == "Rafi Haddad" })
        let booking = try #require(party.reserving([rafi.id]))
        try #require(game.send(.carryPassengers(booking, burn: .express, maximumFuelCost: 10_000, ship: ship)).wasAccepted)
        try #require(game.send(.advanceTime(to: #require(game.state.activeJourney).arrivesAt)).wasAccepted)
        let before = game.state
        let report = try #require(game.forecasts.arrival)
        #expect(!report.bids.isEmpty)
        // Fresh, then reusing the kept hold already priced this revision.
        // The pricer records whether it was handed that hold.
        let reused = ReuseLog()
        func recording() -> OnwardAdvisor {
            OnwardAdvisor { basis, inputs, kept in
                if basis != .hold { await reused.note(kept != nil) }
                return await OnwardAdvisor.standard(basis, inputs, kept)
            }
        }
        for (advisor, reuse) in [(recording(), false), (recording(), true)] {
            await reused.clear()
            if reuse { await advisor.load(.hold, from: game) }
            var asked: [CargoDisposal] = []
            for choice in [report.defaultSelection, .keepAll, .everything(in: report.offerable)] {
                let chosen = choice.limited(to: report.offerable)
                if !asked.contains(chosen) { asked.append(chosen) }
                let basis = AdviceBasis.arrival(report.id, chosen)
                await advisor.load(basis, from: game)
                let priced = try #require(advisor.advice(basis, at: game.adviceClock))
                // The Ledger's former inline choice, on the synchronous desk.
                let quote = game.forecasts.arrivalSale(chosen)
                let command = quote?.command
                let inline = if let quote, let command {
                    game.forecasts.afterSelling(report.id, selection: quote.selection) { game.preview(command) }
                } else {
                    game.forecasts.afterSelling(report.id) { game.preview(report.sale) }
                }
                #expect(priced.afterSale == (command != nil))
                #expect(priced.keeping == (command == nil && report.aboard > 0))
                same(priced.advice, inline)
            }
            #expect(advisor.results.count <= OnwardAdvisor.capacity)
            // Each distinct choice is priced once; a repeated one is cached.
            #expect(advisor.pricings == asked.count + (reuse ? 1 : 0))
            #expect(await reused.notes == Array(repeating: reuse, count: asked.count))
        }
        // Pricing a sale never sells.
        #expect(game.state == before)
        // Once the bid is sold there is nothing left to bid on: the card
        // falls back to the hold, as the Ledger did.
        try #require(game.send(report.sale).wasAccepted)
        let sold = try #require(game.forecasts.arrival)
        #expect(sold.bids.isEmpty)
        let empty = AdviceBasis.arrival(sold.id, sold.defaultSelection.limited(to: sold.offerable))
        await game.advisor.load(empty, from: game)
        let fallback = try #require(game.advisor.advice(empty, at: game.adviceClock))
        #expect(!fallback.afterSale && fallback.keeping == (sold.aboard > 0))
        same(fallback.advice, game.forecasts.advice)
        // A departed arrival is no longer priced.
        let gone = AdviceBasis.arrival(JourneyID(rawValue: "journey.elsewhere"), .keepAll)
        await game.advisor.load(gone, from: game)
        #expect(game.advisor.advice(gone, at: game.adviceClock) == nil)
    }

    @Test func aDecisionDuringPricingDiscardsTheOldResult() async throws {
        let store = try signed()
        let gate = PricingGate()
        let advisor = gated(gate)
        let load = Task { await advisor.load(.hold, from: store) }
        try #require(await gate.waitUntilEntered())
        let decided = store.decisions
        let ship = try #require(store.state.player.activeShip)
        #expect(store.send(.buy(commodity: water, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        #expect(store.decisions != decided)
        await gate.release()
        _ = await load.value
        #expect(advisor.pricings == 1)
        #expect(advisor.results.isEmpty)
        #expect(advisor.advice(.hold, at: store.adviceClock) == nil)
        // The next price comes from the new hold and matches it.
        let next = Task { await advisor.load(.hold, from: store) }
        try #require(await gate.waitUntilEntered())
        await gate.release()
        _ = await next.value
        let priced = try #require(advisor.advice(.hold, at: store.adviceClock))
        same(priced.advice, store.forecasts.advice)
        // No pricing was let through by the hang guard instead of the test.
        #expect(await gate.overheld == false)
    }

    @Test func uneventfulTicksKeepTheCardWhileCommandsClearIt() async throws {
        let store = try signed()
        try #require(!store.state.isPaused)
        var carried: PricedAdvice?
        for _ in 0..<20 where carried == nil {
            await store.advisor.load(.hold, from: store)
            let priced = try #require(store.advisor.advice(.hold, at: store.adviceClock))
            #expect(priced.revision == store.revision)
            let decided = store.decisions
            try #require(store.tick()?.wasAccepted == true)
            let shown = store.advisor.advice(.hold, at: store.adviceClock)
            if store.decisions == decided {
                // The previous second's advice may stay up until the new one lands.
                #expect(shown?.revision == priced.revision && store.revision == priced.revision + 1)
                carried = priced
            } else {
                #expect(shown == nil)
            }
        }
        let priced = try #require(carried)
        let aged = AdviceClock(revision: priced.revision + OnwardAdvisor.carryLimit + 1, decisions: store.decisions,
                               time: store.state.currentTime)
        #expect(store.advisor.advice(.hold, at: aged) == nil)
        await store.advisor.load(.hold, from: store)
        #expect(store.advisor.advice(.hold, at: store.adviceClock)?.revision == store.revision)
        // A purchase, an explicit wait or a pause is a new decision.
        let decided = store.decisions
        let ship = try #require(store.state.player.activeShip)
        #expect(store.send(.buy(commodity: water, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        #expect(store.decisions != decided)
        #expect(store.advisor.advice(.hold, at: store.adviceClock) == nil)
        // Waiting on purpose is a decision too, even when nothing else moves.
        let bought = store.decisions
        let later = GameTime(elapsedSeconds: store.state.currentTime.elapsedSeconds + 60)
        #expect(store.send(.advanceTime(to: later)).wasAccepted)
        #expect(store.decisions != bought)
        let waited = store.decisions
        #expect(store.send(.setPaused(true)).wasAccepted)
        #expect(store.decisions != waited)
    }

    /// Ticks classified as clock-only never change the open postings or
    /// the passenger parties, across board refreshes and passenger shifts.
    /// Prices drift, and a posting's last feasible flight can lapse within
    /// one pricing; see PERFORMANCE.md.
    @Test func aClockOnlyTickNeverChangesThePostingsOrParties() throws {
        let store = try signed(.ownName, rate: 12 * 3_600)
        func open() -> [String] {
            store.state.board.offers.filter { $0.isOpen(at: store.state.currentTime) }.map(\.id)
        }
        // Whole offers: parties, seats, fares, rushes and quiet routes.
        func parties() -> [PassengerOffer] { store.forecasts.passengers.offers }
        let posted = store.state.board.postedAt
        var quiet = 0, decided = 0
        var previous = (decisions: store.decisions, open: open(), parties: parties())
        for _ in 0..<240 {
            guard store.tick()?.wasAccepted == true else { break }
            if store.decisions == previous.decisions {
                quiet += 1
                #expect(open() == previous.open && parties() == previous.parties)
            } else {
                decided += 1
            }
            previous = (store.decisions, open(), parties())
        }
        #expect(store.state.board.postedAt != posted)
        #expect(quiet > 0 && decided > 0)
    }

    /// A real Wire story from the seeded calendar: its impact at another
    /// port begins at least a day after the story starts. The second that local
    /// clock starts is a decision, though the story's own phase and
    /// everything else are unchanged; the second before it is not.
    @Test func aLocalEventStartAtAnotherPortIsADecision() throws {
        let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
        let catalog = GameContent.coreLoop.catalog
        var state = GameContent.coreLoop.initialState
        state.worldSeed = 31
        struct Refused: Error { let command: GameCommand }
        // Only an accepted command moves the fixture on; a refusal fails
        // the test before the state changes.
        func apply(_ command: GameCommand) throws {
            let step = handler.transition(for: command, from: state, catalog: catalog)
            guard step.result.wasAccepted else { throw Refused(command: command) }
            state = step.state
        }
        // The first paid delivery opens the Wire.
        let ship = try #require(state.player.activeShip)
        let mars = StationID(rawValue: "station.mars-arcadia-exchange")
        let first = try #require(state.board.offers.first { $0.destination == mars && $0.commodity == water })
        try apply(.sell(commodity: CommodityID(rawValue: "commodity.machinery"), quantity: 1, station: ceres, ship: ship))
        try apply(.buy(commodity: water, quantity: 8, station: ceres, ship: ship))
        try apply(.signAndDepart(offer: first.id, burnProfile: .economy, ship: ship))
        let journey = try #require(state.activeJourney)
        try apply(.advanceTime(to: journey.arrivesAt))
        // Every phase but the one under test, and the open postings.
        func others(_ state: GameState, except event: String, _ port: StationID) -> [String] {
            state.liveEvents.flatMap { live in
                ["\(live.id) \(live.phase(at: state.currentTime))"] + live.impacts
                    .filter { live.id != event || $0.station != port }
                    .map { "\(live.id) \($0.station.rawValue) \(live.phase(at: state.currentTime, port: $0.station))" }
            }
        }
        func open(_ state: GameState) -> [String] {
            state.board.offers.filter { $0.isOpen(at: state.currentTime) }.map(\.id)
        }
        let shift = Int64(PassengerOffer.shiftDays) * CoreLoopCommandHandler.gameDaySeconds
        struct Crossing {
            let event: WorldEvent, port: StationID, begins: GameTime
            let start: GameState, quiet: CommandTransition, crossing: CommandTransition
        }
        func step(to time: GameTime, from start: GameState) -> CommandTransition? {
            let moved = handler.transition(for: .advanceTime(to: time), from: start, catalog: catalog)
            return moved.result.wasAccepted ? moved : nil
        }
        // Everything `onlyClockMoved` reads, except the phase under test.
        func isolated(_ quiet: CommandTransition, _ crossing: CommandTransition, _ event: String, _ port: StationID) -> Bool {
            let report = crossing.report, (was, now) = (quiet.state, crossing.state)
            return report.signals.isSubset(of: [.clockChanged]) && crossing.events.isEmpty &&
                report.notices.isEmpty && report.settlements.isEmpty && report.qualifications.isEmpty &&
                now.player == was.player && now.board == was.board && now.world == was.world &&
                now.orders == was.orders && now.activeJourney == was.activeJourney && now.passage == was.passage &&
                now.beltFlight == was.beltFlight && now.voyagePlans == was.voyagePlans &&
                was.liveEvents.map(\.id) == now.liveEvents.map(\.id) &&
                others(was, except: event, port) == others(now, except: event, port) &&
                open(was) == open(now) &&
                was.currentTime.elapsedSeconds / shift == now.currentTime.elapsedSeconds / shift
        }
        // Wire boundaries share a time of day, so another story may change
        // in the same second. Candidates are taken in the Wire's own order
        // (newest story first) and port order. The fixture is the first
        // whose crossing second changes nothing else `onlyClockMoved` reads,
        // after a quiet second that the classifier accepts.
        var found: Crossing?
        for _ in 0..<100 where found == nil {
            for event in state.liveEvents where found == nil {
                let ports = Set(event.impacts.map(\.station)).sorted { $0.rawValue < $1.rawValue }
                for port in ports where found == nil && port != state.player.currentStation {
                    guard let begins = event.impacts.filter({ $0.station == port }).map(event.begins).min(),
                          begins > event.startsAt, begins < event.recoversAt,
                          begins.elapsedSeconds - 2 > state.currentTime.elapsedSeconds else { continue }
                    guard let start = step(to: GameTime(elapsedSeconds: begins.elapsedSeconds - 2), from: state)?.state,
                          let quiet = step(to: GameTime(elapsedSeconds: begins.elapsedSeconds - 1), from: start),
                          let crossing = step(to: begins, from: quiet.state),
                          GameStore.onlyClockMoved(.advanceTime(to: quiet.state.currentTime), quiet, from: start),
                          isolated(quiet, crossing, event.id, port) else { continue }
                    found = Crossing(event: event, port: port, begins: begins, start: start, quiet: quiet, crossing: crossing)
                }
            }
            if found == nil {
                let announcement = try #require(state.world?.nextAnnouncement)
                try apply(.advanceTime(to: announcement))
            }
        }
        let fixture = try #require(found)
        let (port, begins, quiet, crossing) = (fixture.port, fixture.begins, fixture.quiet, fixture.crossing)
        let before = quiet.state.currentTime
        // The story as it stands in that second.
        let event = try #require(crossing.state.liveEvents.first { $0.id == fixture.event.id })
        #expect(event.phase(at: before) == .active && event.phase(at: begins) == .active)
        #expect(event.phase(at: before, port: port) == .forecast && event.phase(at: begins, port: port) == .active)
        // Only that port's local start remains, and it is a decision. (The
        // quiet second's classification is also a selection condition.)
        #expect(GameStore.onlyClockMoved(.advanceTime(to: before), quiet, from: fixture.start))
        #expect(!GameStore.onlyClockMoved(.advanceTime(to: begins), crossing, from: quiet.state))
    }

    @Test func pricingIsSerializedAndSkipsWorkNobodyWaitsFor() async throws {
        let store = try signed()
        let gate = PricingGate()
        let advisor = gated(gate)
        // A card closed before its turn never prices.
        let closed = Task { await advisor.load(.hold, from: store) }
        closed.cancel()
        _ = await closed.value
        #expect(advisor.pricings == 0)
        // Five redraws of one revision price it once, one at a time.
        let loads = (0..<5).map { _ in Task { await advisor.load(.hold, from: store) } }
        try #require(await gate.waitUntilEntered())
        await gate.release()
        for load in loads { _ = await load.value }
        #expect(advisor.pricings == 1)
        // A newer revision asked while one is pricing waits its turn.
        func quietTick() throws {
            let decided = store.decisions
            try #require(store.tick()?.wasAccepted == true)
            try #require(store.decisions == decided)
        }
        try quietTick()
        let held = Task { await advisor.load(.hold, from: store) }
        try #require(await gate.waitUntilEntered())
        try quietTick()
        let queued = Task { await advisor.load(.hold, from: store) }
        for _ in 0..<50 { await Task.yield() }
        // Counted on the main actor before a pricing starts: the queued
        // load has not started while the first is held.
        #expect(advisor.pricings == 2)
        #expect(await gate.running == 1)
        await gate.release()
        _ = await held.value
        try #require(await gate.waitUntilEntered())
        await gate.release()
        _ = await queued.value
        #expect(advisor.pricings == 3)
        #expect(await gate.mostAtOnce == 1)
        #expect(await gate.overheld == false)
        // An older revision never replaces a newer one.
        let newest = try #require(advisor.advice(.hold, at: store.adviceClock))
        let older = PricedAdvice(basis: .hold, revision: newest.revision - 1, decisions: newest.decisions,
                                 time: newest.time, advice: OnwardAdvice(keeping: [], state: store.state, catalog: store.catalog),
                                 afterSale: false, keeping: false)
        advisor.install(older, at: store.adviceClock)
        #expect(advisor.advice(.hold, at: store.adviceClock)?.revision == newest.revision)
        #expect(!(advisor.results.last?.advice.shortlist().isEmpty ?? true))
    }

    /// A price that finishes after more than `carryLimit` ticks is too old
    /// to show and is dropped. The card's newer request then prices the
    /// newest state, and only that is shown.
    @Test func aStalledPriceIsDroppedAndALaterRequestCatchesUp() async throws {
        let store = try signed()
        let gate = PricingGate()
        let advisor = gated(gate)
        let first = Task { await advisor.load(.hold, from: store) }
        try #require(await gate.waitUntilEntered())
        let stale = store.revision
        for _ in 0...Int(OnwardAdvisor.carryLimit) {
            let decided = store.decisions
            try #require(store.tick()?.wasAccepted == true)
            // Only uneventful ticks; a decision would discard it anyway.
            try #require(store.decisions == decided)
        }
        // The visible card asks again on its newest revision.
        let latest = Task { await advisor.load(.hold, from: store) }
        await gate.release()
        _ = await first.value
        #expect(advisor.results.isEmpty)
        #expect(advisor.advice(.hold, at: store.adviceClock) == nil)
        try #require(await gate.waitUntilEntered())
        await gate.release()
        _ = await latest.value
        let shown = try #require(advisor.advice(.hold, at: store.adviceClock))
        #expect(shown.revision == store.revision && shown.revision > stale)
        #expect(advisor.pricings == 2)
        same(shown.advice, store.forecasts.advice)
        // No pricing was let through by the hang guard instead of the test.
        #expect(await gate.overheld == false)
    }

    /// A price that lands a couple of uneventful ticks late is still within
    /// the bound: it is shown, aged from its own source revision.
    @Test func aSlightlyLatePriceIsShownAgedFromItsSource() async throws {
        let store = try signed()
        let gate = PricingGate()
        let advisor = gated(gate)
        let load = Task { await advisor.load(.hold, from: store) }
        try #require(await gate.waitUntilEntered())
        let source = store.revision
        for _ in 0..<2 {
            let decided = store.decisions
            try #require(store.tick()?.wasAccepted == true)
            try #require(store.decisions == decided)
        }
        await gate.release()
        _ = await load.value
        let shown = try #require(advisor.advice(.hold, at: store.adviceClock))
        #expect(shown.revision == source && store.revision == source + 2)
        // It lapses after `carryLimit` revisions from its source, not from
        // when it landed.
        let last = AdviceClock(revision: source + OnwardAdvisor.carryLimit, decisions: store.decisions,
                               time: store.state.currentTime)
        #expect(advisor.advice(.hold, at: last)?.revision == source)
        let lapsed = AdviceClock(revision: source + OnwardAdvisor.carryLimit + 1, decisions: store.decisions,
                                 time: store.state.currentTime)
        #expect(advisor.advice(.hold, at: lapsed) == nil)
        // No pricing was let through by the hang guard instead of the test.
        #expect(await gate.overheld == false)
    }

    /// One large clock jump ages advice by game time, even though it is a
    /// single revision. A short tick keeps it.
    @Test func aLargeClockJumpNeverCarriesAdvice() async throws {
        for (rate, carries) in [(Int64(600), true), (OnwardAdvisor.carrySeconds + 1, false)] {
            let store = try signed(rate: rate)
            await store.advisor.load(.hold, from: store)
            let priced = try #require(store.advisor.advice(.hold, at: store.adviceClock))
            let decided = store.decisions
            try #require(store.tick()?.wasAccepted == true)
            try #require(store.decisions == decided && store.revision == priced.revision + 1)
            #expect((store.advisor.advice(.hold, at: store.adviceClock) != nil) == carries)
        }
    }

    /// More cards than the shared cache holds, each on its own basis, as
    /// several windows with different sale choices would show. Requests
    /// follow the card's rule: one per store, basis and revision. Every
    /// card keeps its own result, so evictions blank nothing and start no
    /// pricing, and the requests settle.
    @Test func moreCardsThanTheCacheHoldsAllShowAdviceAndSettle() async throws {
        let store = try signed()
        let blank = OnwardAdvice(keeping: [], state: store.state, catalog: store.catalog)
        let advisor = OnwardAdvisor { basis, inputs, _ in
            PricedAdvice(basis: basis, revision: inputs.revision, decisions: inputs.decisions,
                         time: inputs.state.currentTime, advice: blank, afterSale: false, keeping: false)
        }
        struct Card { let basis: AdviceBasis; var own: CardAdvice?; var asked: UInt64? }
        var cards = [Card(basis: .hold)] + (0...OnwardAdvisor.capacity).map {
            Card(basis: .arrival(JourneyID(rawValue: "journey.window-\($0)"), .keepAll))
        }
        try #require(cards.count > OnwardAdvisor.capacity + 1)
        // Redraw until no card has a new request; returns the passes that
        // asked for anything.
        func settle() async -> Int {
            var passes = 0
            for _ in 0..<5 {
                let due = cards.indices.filter { cards[$0].asked != store.revision }
                if due.isEmpty { break }
                passes += 1
                let loads = due.map { index in
                    cards[index].asked = store.revision
                    let basis = cards[index].basis
                    return (index, Task { await advisor.load(basis, from: store) })
                }
                for (index, load) in loads {
                    let asking = AdviceRequest(advisor: advisor.identity, basis: cards[index].basis)
                    if let result = await load.value, result.replaces(cards[index].own, asking: asking) {
                        cards[index].own = result
                    }
                }
            }
            return passes
        }
        func allShown() -> Bool {
            cards.allSatisfy { advisor.shown($0.basis, at: store.adviceClock, own: $0.own)?.revision == store.revision }
        }
        #expect(await settle() == 1)
        #expect(allShown())
        #expect(advisor.pricings == cards.count)
        // The cache could not keep them all; the cards still show theirs.
        #expect(advisor.results.count <= OnwardAdvisor.capacity)
        #expect(cards.contains { advisor.advice($0.basis, at: store.adviceClock) == nil })
        // Nothing changed, nothing asks again: the requests have settled.
        #expect(await settle() == 0 && advisor.pricings == cards.count)
        // An uneventful tick asks once per card, and every card follows it.
        let decided = store.decisions
        try #require(store.tick()?.wasAccepted == true)
        try #require(store.decisions == decided)
        #expect(cards.allSatisfy { advisor.shown($0.basis, at: store.adviceClock, own: $0.own) != nil })
        #expect(await settle() == 1 && allShown() && advisor.pricings == 2 * cards.count)
        // A decision clears every card until its own new price lands.
        #expect(store.send(.setPaused(true)).wasAccepted)
        #expect(cards.allSatisfy { advisor.shown($0.basis, at: store.adviceClock, own: $0.own) == nil })
        #expect(await settle() == 1 && allShown() && advisor.pricings == 3 * cards.count)
        #expect(await settle() == 0)
        // A card's own result is shown only from its advisor, for its basis,
        // and within the carry bounds.
        let card = try #require(cards.last?.own)
        let other = try signed()
        #expect(other.advisor.shown(card.priced.basis, at: store.adviceClock, own: card) == nil)
        let unseen = AdviceBasis.arrival(JourneyID(rawValue: "journey.unseen"), .keepAll)
        #expect(advisor.shown(unseen, at: store.adviceClock, own: card) == nil)
        let aged = AdviceClock(revision: card.priced.revision + OnwardAdvisor.carryLimit + 1,
                               decisions: store.decisions, time: store.state.currentTime)
        #expect(advisor.shown(card.priced.basis, at: aged, own: card) == nil)
    }

    #if DEBUG
    /// A card's waiting pricing keeps its place when a new revision asks
    /// again, so cards already queued are reached before ones that asked
    /// later, rather than pushed back each second. Each prices the newest
    /// revision when its turn comes. A pricing nobody waits for any more is
    /// skipped.
    @Test func aWaitingCardKeepsItsPlaceAcrossRevisions() async throws {
        let store = try signed()
        let gate = PricingGate()
        let order = PricingOrder()
        let advisor = OnwardAdvisor { basis, inputs, kept in
            await order.note(basis, inputs.revision)
            await gate.enter()
            return PricedAdvice.price(basis, inputs, keeping: kept)
        }
        let (b, c, d, e) = (AdviceBasis.arrival(JourneyID(rawValue: "journey.b"), .keepAll),
                            AdviceBasis.arrival(JourneyID(rawValue: "journey.c"), .keepAll),
                            AdviceBasis.arrival(JourneyID(rawValue: "journey.d"), .keepAll),
                            AdviceBasis.arrival(JourneyID(rawValue: "journey.e"), .keepAll))
        func joined(_ basis: AdviceBasis, _ count: Int) async -> Bool {
            for _ in 0..<1_000 where advisor.waiting(for: basis) != count { await Task.yield() }
            return advisor.waiting(for: basis) == count
        }
        let first = Task { await advisor.load(.hold, from: store) }
        try #require(await gate.waitUntilEntered())
        let asked = store.revision
        let (b1, c1, d1) = (Task { await advisor.load(b, from: store) }, Task { await advisor.load(c, from: store) },
                            Task { await advisor.load(d, from: store) })
        try #require(await joined(b, 1))
        try #require(await joined(c, 1))
        try #require(await joined(d, 1))
        // A new revision. E asks for the first time; then B and C ask again
        // and join their waiting pricing, and D's card closes.
        let decided = store.decisions
        try #require(store.tick()?.wasAccepted == true)
        try #require(store.decisions == decided)
        let newest = store.revision
        let e1 = Task { await advisor.load(e, from: store) }
        try #require(await joined(e, 1))
        let (b2, c2) = (Task { await advisor.load(b, from: store) }, Task { await advisor.load(c, from: store) })
        try #require(await joined(b, 2))
        try #require(await joined(c, 2))
        b1.cancel(); c1.cancel(); d1.cancel()
        try #require(await joined(b, 1))
        try #require(await joined(c, 1))
        try #require(await joined(d, 0))
        await gate.release()
        _ = await first.value
        // B, C, then E, each priced once from the newest revision; D never.
        for expected in 2...4 {
            try #require(await gate.waitUntilEntered())
            #expect(advisor.pricings == expected)
            await gate.release()
        }
        for load in [b1, c1, d1, b2, c2, e1] { _ = await load.value }
        #expect(await order.bases == [.hold, b, c, e])
        #expect(await order.revisions == [asked, newest, newest, newest])
        #expect(advisor.pricings == 4)
        #expect(await gate.mostAtOnce == 1)
        #expect(await gate.overheld == false)
    }
    #endif

    /// A card takes only results for what it asks now, whichever of its
    /// requests they answer: a late result for an old selection or store
    /// never displaces the current one, and a result for the current one is
    /// taken even when it lands on a request the card has since replaced.
    @Test func aCardTakesOnlyResultsForWhatItAsksNow() throws {
        let store = try signed()
        let blank = OnwardAdvice(keeping: [], state: store.state, catalog: store.catalog)
        func card(_ basis: AdviceBasis, _ revision: UInt64, from advisor: UUID) -> CardAdvice {
            CardAdvice(advisor: advisor, priced: PricedAdvice(
                basis: basis, revision: revision, decisions: store.decisions, time: store.state.currentTime,
                advice: blank, afterSale: false, keeping: false))
        }
        let (mine, other) = (store.advisor.identity, UUID())
        let old = AdviceBasis.arrival(JourneyID(rawValue: "journey.old"), .keepAll)
        let asking = AdviceRequest(advisor: mine, basis: .hold)
        let current = card(.hold, 5, from: mine)
        // A newer result for what the card asks advances it; an older one doesn't.
        #expect(card(.hold, 6, from: mine).replaces(current, asking: asking))
        #expect(!card(.hold, 4, from: mine).replaces(current, asking: asking))
        // An old selection's or another store's result never displaces it.
        #expect(!card(old, 9, from: mine).replaces(current, asking: asking))
        #expect(!card(.hold, 9, from: other).replaces(current, asking: asking))
        #expect(!card(old, 1, from: mine).replaces(nil, asking: asking))
        // After a selection or store change, the card still holds the old
        // result; the first result for what it asks now replaces it, even
        // from a request the card has since replaced on a newer revision.
        #expect(card(.hold, 1, from: mine).replaces(card(old, 9, from: mine), asking: asking))
        #expect(card(.hold, 1, from: mine).replaces(card(.hold, 9, from: other), asking: asking))
        #expect(card(.hold, 1, from: mine).replaces(nil, asking: asking))
    }

    @Test func aRetiredCaptainKeepsAndStartsNoPricing() async throws {
        let store = try signed()
        let gate = PricingGate()
        let advisor = gated(gate)
        let load = Task { await advisor.load(.hold, from: store) }
        try #require(await gate.waitUntilEntered())
        advisor.retire()
        await gate.release()
        _ = await load.value
        #expect(advisor.results.isEmpty)
        await advisor.load(.hold, from: store)
        #expect(advisor.pricings == 1)
        // Switching captains retires the old store's advisor with it.
        await store.advisor.load(.hold, from: store)
        #expect(!store.advisor.results.isEmpty)
        store.retire()
        #expect(store.advisor.results.isEmpty)
        let pricings = store.advisor.pricings
        await store.advisor.load(.hold, from: store)
        #expect(store.advisor.pricings == pricings && store.advisor.results.isEmpty)
        // No pricing was let through by the hang guard instead of the test.
        #expect(await gate.overheld == false)
    }
}
