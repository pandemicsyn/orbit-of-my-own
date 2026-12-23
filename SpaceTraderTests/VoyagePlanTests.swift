import AppKit
import Foundation
import GameContent
import GamePersistence
import GameCore
import OrbitalMechanics
import SwiftUI
import Testing
@testable import SpaceTrader

private struct StillClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

/// Real time for the dock clock, moved only by the test.
private final class TestUptime: @unchecked Sendable {
    var seconds: TimeInterval = 1_000
}

private final class PlanRepository: GameSaveRepository, @unchecked Sendable {
    var saved: SaveEnvelope?
    init(_ saved: SaveEnvelope?) { self.saved = saved }
    func load() throws -> SaveLoadResult { saved.map { .loaded($0) } ?? .missing }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws { saved = envelope }
}

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let earth = StationID(rawValue: "station.earth-luna-gateway")
private let water = CommodityID(rawValue: "commodity.water")
private let machinery = CommodityID(rawValue: "commodity.machinery")

/// Builds a plan the way a captain does from the desks: the best work at
/// this berth, then for each later leg the best work the plan projects at
/// that port, added as a blank stop and filled from its suggestions.
@MainActor
func planSuggestedRoute(_ store: GameStore, legs: Int, cabins: Bool = false) throws -> VoyageDraft {
    let here = store.forecasts.suggestions
    let opening = cabins ? here.cabins.first { $0.waitSeconds == 0 && $0.forecast.net > 0 }
        : here.lead ?? here.jobs.first { $0.forecast.net > 0 } ?? here.spot.first
    let first = try #require(opening)
    #expect(store.proposeVoyage(PlannerIntent(first)) == nil)
    while try #require(store.voyageDraft).stops.count < legs {
        let draft = try #require(store.voyageDraft)
        let index = draft.stops.count
        let from = draft.itinerary.ports[index]
        var probe = draft
        try probe.extend(try #require(store.catalog.orderPorts.first { $0 != from }))
        let quote = store.forecasts.itinerary(probe.itinerary)
        let found = try #require(PlanSuggestions.forLeg(index, of: probe, quote: quote, catalog: store.catalog,
                                                       planner: store.transferPlanner))
        let pool = cabins ? found.cabins.filter { $0.waitSeconds == 0 } : found.jobs + found.spot
        let next = try #require(pool.filter { $0.destination != from && $0.forecast.net > 0 }
            .max { $0.forecast.ratePerDay < $1.forecast.ratePerDay })
        let catalog = store.catalog
        let edited = store.editVoyage { draft in
            try draft.extend(next.destination)
            let key = try #require(draft.stops.last?.key)
            #expect(draft.stops.last?.hasWork == false, "A new stop starts blank")
            let changes = try draft.assign(next, to: key, catalog)
            #expect(!changes.contains { $0.hasPrefix("Replaces") }, "A blank stop replaces nothing")
        }
        try #require(edited.wasAccepted)
    }
    return try #require(store.voyageDraft)
}

/// The beta 22 playtest: a Pipit at Ceres on day 12 with 2 water and 1
/// machinery, Quiet Works' six-water job to Vesta (due day 190), Nell Ward
/// for Mars and Rafi Haddad for Vesta at the gate.
@MainActor
struct VoyagePlanTests {
    private func career(seed: UInt64 = 31, clock: TestUptime = TestUptime(),
                        repository: PlanRepository? = nil) throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = seed
        let store = GameStore(scenario: scenario, repository: repository, clock: StillClock(),
                              gameSecondsPerRealSecond: 1, uptime: { clock.seconds })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        return store
    }

    /// The same terms posted a second later: a second job of the same good.
    private func sibling(_ offer: FreightOffer) throws -> FreightOffer {
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(offer)) as? [String: Any])
        json["postedAt"] = ["elapsedSeconds": offer.postedAt.elapsedSeconds + 1]
        return try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func coolant(_ store: GameStore) throws -> (offer: FreightOffer, plan: LoadPlan) {
        let preview = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        return (preview.offer, try #require(preview.best))
    }

    private func party(_ store: GameStore, to port: StationID, named name: String) throws -> CabinReservation {
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { $0.id == port })
        let party = try #require(gate.parties.first { $0.lead.name == name })
        return try #require(gate.reserving([party.id]))
    }

    private func authorize(_ store: GameStore, _ kind: PlanAuthorization.Kind) throws -> PlanAuthorization {
        try store.planAuthorization(kind).get()
    }

    private func refusal(_ store: GameStore, _ kind: PlanAuthorization.Kind) -> String? {
        if case .failure(let rejection) = store.planAuthorization(kind) { return rejection.message }
        return nil
    }

    private func land(_ store: GameStore) throws {
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        #expect(store.state.activeJourney == nil && store.state.player.currentStation == flight.destination)
    }

    private func day(_ count: Int) -> GameTime { GameTime.zero.addingDays(count) }

    /// The same posting at a new price, as a board refresh would post it.
    private func repricing(_ state: GameState, _ id: String, by extra: Int) throws -> GameState {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        var board = try #require(json["board"] as? [String: Any])
        var offers = try #require(board["offers"] as? [[String: Any]])
        let lane = id.split(separator: ":")[1]
        let at = try #require(offers.firstIndex { ($0["lane"] as? [String: Any])?["id"] as? String == String(lane) })
        var terms = try #require(offers[at]["lane"] as? [String: Any])
        terms["payment"] = try #require(terms["payment"] as? Int) + extra
        offers[at]["lane"] = terms
        board["offers"] = offers
        json["board"] = board
        return try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// Jobs → Load, then Cabin → Mars → Review: the gate's own clicks.
    /// The water is bought, the job planned, and Nell asks before the
    /// route changes. Stopping at Mars first keeps the freight signed here.
    private func gatePlan(_ store: GameStore) throws -> (job: FreightOffer, nell: CabinReservation) {
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let nell = try party(store, to: mars, named: "Nell Ward")
        var request = PlannerIntent(destination: mars)
        request.cabin = nell
        let choice = try #require(store.proposeVoyage(request))
        #expect(store.resolveVoyage(choice, .stopFirst) == .done)
        return (job.offer, nell)
    }

    @Test func playtestCaseStartsWithTwoWaterAndMachineryAboard() throws {
        let store = try career()
        let ship = try #require(store.state.player.boardedShip)
        #expect(store.state.player.currentStation == ceres && store.state.currentTime == day(12))
        #expect(ship.cargo[water] == 2 && ship.cargo[machinery] == 1)
        let job = try coolant(store)
        #expect(job.offer.quantity == 6 && job.offer.destination == vesta && job.offer.dueAt == day(190))
        #expect(job.plan.purchases.first?.quantity == 4)
    }

    // MARK: The acceptance gate

    @Test func nellAtMarsFirstKeepsTheVestaJobSignedHereAndNamesWhyAfterIsImpossible() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        let cash = store.state.player.credits
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        var draft = try #require(store.voyageDraft)
        #expect(draft.ports == [vesta] && draft.first?.offer == job.offer)
        #expect(draft.goods == [PurchaseLimit(item: water, quantity: 4, unitCeiling: VoyageItinerary.maximumQuantity)])
        #expect(store.state.player.credits == cash, "Planning never spends")
        #expect(store.voyageReview()?.jobs.first?.status == .partlyAboard(have: 2, need: 6))

        // Jobs' Load buys the missing water. The plan stops proposing it.
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        draft = try #require(store.voyageDraft)
        #expect(draft.goods.isEmpty && draft.first?.offer == job.offer)
        #expect(store.voyageReview()?.jobs.first?.status == .aboard)

        // Cabin → Mars → Review asks first and changes nothing.
        let nell = try party(store, to: mars, named: "Nell Ward")
        #expect(nell.baggage == 0)
        var request = PlannerIntent(destination: mars)
        request.cabin = nell
        let choice = try #require(store.proposeVoyage(request))
        #expect(choice.kind == .destination && choice.target == mars)
        #expect(choice.options == [.keep, .stopFirst, .replace])
        let after = try #require(choice.unavailable.first { $0.0 == .stopAfter }?.1)
        #expect(after == "Nell Ward must fly directly from Ceres to Mars.", "\(after)")
        let stopFirst = VoyageChoiceText.label(.stopFirst, choice, store.catalog)
        #expect(stopFirst.hasPrefix("Stop at ") && stopFirst.hasSuffix("first, then Quiet Works · freight still signs here")
                || stopFirst.hasSuffix("freight still signs here"))
        let message = VoyageChoiceText.message(choice, store.catalog)
        #expect(message.contains("isn’t offered") && message.contains("Nell Ward"))
        guard case .plan(_, let dropped)? = choice.outcome(.replace) else { Issue.record("Replace is offered"); return }
        #expect(dropped.contains { $0.contains(job.offer.lane.name) }, "Replacing names the job it drops")
        #expect(store.voyageDraft == draft)

        #expect(store.resolveVoyage(choice, .stopFirst) == .done)
        let planned = try #require(store.voyageDraft)
        #expect(planned.ports == [mars, vesta])
        #expect(planned.first?.cabin == nell && planned.first?.through == [job.offer] && planned.first?.offer == nil)
        #expect(planned.stops[1].offer == nil && planned.stops[1].cabin == nil)
        let review = try #require(store.voyageReview())
        #expect(review.breaks.isEmpty && !review.blocked)
        #expect(review.jobs.map(\.status) == [.aboard] && review.parties.map(\.status) == [.proposed])
        #expect(review.deliveries(at: 1).map(\.offer) == [job.offer] && review.disembarking(at: 0) == nell)
        #expect(store.state.player.credits < cash, "Only the explicit water purchase spent")
        #expect(store.state.activeJourney == nil && store.state.player.boardedShip?.consignments.isEmpty == true)
    }

    @Test func theGateFliesByHandLegByLegAndVestaPaysOnce() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let (job, nell) = try gatePlan(store)
        let fly = try authorize(store, .fly)
        #expect(fly.legs.count == 1 && fly.legs[0].destination == mars)
        #expect(fly.legs[0].jobs == [job.id] && fly.legs[0].parties == nell.partyIDs && fly.legs[0].purchases.isEmpty)
        try #require(store.flyPlan(fly).wasAccepted)
        let outbound = try #require(store.state.activeJourney)
        #expect(outbound.destination == mars && outbound.manifest.passengers?.booking == nell)
        #expect(outbound.manifest.contract == nil)
        #expect(store.state.player.ownedShips[ship]?.signedQuantity(ConsignmentID(rawValue: job.id)) == 6)
        #expect(!store.state.board.offers.contains(job))
        #expect(store.state.lockedStops(for: ship) == 1)
        #expect(refusal(store, .fly) != nil, "A flying leg can't be flown again")

        try land(store)
        let toMars = try #require(store.state.ledger.latest)
        #expect(toMars.passengerFare > 0 && toMars.throughPayment == 0)
        #expect(toMars.margins.map(\.label) == ["Passenger connection"])
        // Layover: the signed water is held, never free cargo to sell.
        let hull = try #require(store.state.player.boardedShip)
        #expect(hull.signedQuantity(ConsignmentID(rawValue: job.id)) == 6 && hull.freeCargo[water] == nil)
        #expect(hull.freeCargo[machinery] == 1)
        // The signed water never stands in for another job's load.
        let twin = try sibling(job)
        let signedOnly = try #require(VoyageSelection.plannedLoad(on: hull, jobs: [job], purchases: [:], catalog: store.catalog))
        #expect(signedOnly.ship.cargo == hull.cargo, "The signed job is aboard already")
        let both = VoyageSelection.plannedLoad(on: hull, jobs: [job, twin], purchases: [:], catalog: store.catalog)
        if store.catalog.availableVolume(on: hull) >= 6 {
            #expect(both?.ship.cargo[water] == 12, "6 signed + 6 more for the twin")
        } else {
            #expect(both == nil, "6 more for the twin don't fit beside the signed 6")
        }
        let sale = store.send(.sell(commodity: water, quantity: 1, station: mars, ship: ship))
        guard case .rejected(let refused) = sale else { Issue.record("Signed water sold"); return }
        #expect(refused.message.contains("signed for Vesta"), "\(refused.message)")
        let layover = try #require(store.voyageDraft)
        #expect(layover.origin == mars && layover.ports == [vesta] && layover.jobs.isEmpty)
        let review = try #require(store.voyageReview())
        #expect(review.deliveries(at: 0).map(\.offer) == [job], "The signed job is still promised at Vesta")

        let onward = try authorize(store, .fly)
        try #require(store.flyPlan(onward).wasAccepted)
        try land(store)
        let paid = store.state.ledger.voyages.filter { $0.throughPayment > 0 }
        #expect(paid.count == 1 && paid.first?.margins.map(\.label) == ["Signed freight due"])
        #expect(store.state.player.boardedShip?.consignments.isEmpty == true)
        #expect(store.voyageDraft?.stops.isEmpty ?? true)
    }

    /// The playtest gate, approved two ways: the first leg, saved and
    /// reopened, then the rest; or both legs at once. Each pays Nell's
    /// 595 at Mars and the water's 1035 once at Vesta on day 72.56.
    /// Lets approved orders run until the ship lands at the port.
    private func run(_ store: GameStore, until port: StationID) throws {
        for _ in 0..<8 {
            // A reopened career keeps its orders paused until the captain resumes.
            if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
            if let flight = store.state.activeJourney {
                try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
                if flight.destination == port { return }
            } else {
                try #require(store.send(.advanceTime(to: GameTime(elapsedSeconds: store.state.currentTime.elapsedSeconds + 1_800))).wasAccepted)
            }
        }
        Issue.record("Never landed at \(port)")
    }

    @Test(arguments: [false, true])
    func theGatePaysTheSameApprovedLegByLegOrWhole(_ whole: Bool) throws {
        var store = try career()
        let (job, _) = try gatePlan(store)
        let full = try authorize(store, .approve(legs: 2))
        #expect(full.legs.map(\.destination) == [mars, vesta] && full.legs[1].burn == .express)
        if whole {
            try #require(store.approvePlan(full).wasAccepted)
        } else {
            try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted)
            let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: store.state)
            store = try career(repository: PlanRepository(try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))))
            #expect(store.state.orders.active != nil)
        }
        try run(store, until: mars)
        if !whole {
            #expect(store.state.orders.active == nil && store.voyageDraft?.ports == [vesta])
            try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted)
        }
        try run(store, until: vesta)
        let toMars = store.state.ledger.voyages.filter { $0.journey.destination == mars }
        let toVesta = store.state.ledger.voyages.filter { $0.journey.destination == vesta }
        #expect(toMars.map(\.passengerFare) == [595] && toMars.map(\.throughPayment) == [0])
        #expect(toVesta.map(\.throughPayment) == [1_035] && toVesta.map(\.passengerFare) == [0])
        let arrived = Double(try #require(toVesta.first).journey.arrivesAt.elapsedSeconds) / Double(CoreLoopCommandHandler.gameDaySeconds)
        #expect(abs(arrived - 72.56) < 0.005, "Arrives day \(arrived)")
        #expect(store.state.player.currentStation == vesta && store.state.activeJourney == nil)
        #expect(store.state.player.credits == 3_413 && store.state.player.boardedShip?.consignments.isEmpty == true)
        #expect(!store.state.board.offers.contains(job))
    }

    /// Reopening keeps the captain's pause, with or without approved orders.
    @Test(arguments: [false, true], [false, true])
    func aReopenedSaveKeepsItsPause(_ paused: Bool, _ approved: Bool) throws {
        let store = try career()
        _ = try gatePlan(store)
        if approved { try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted) }
        if store.state.isPaused != paused { try #require(store.send(.setPaused(paused)).wasAccepted) }
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: store.state)
        let reopened = try career(repository: PlanRepository(try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))))
        #expect(reopened.state.isPaused == paused)
        #expect((reopened.state.orders.active != nil) == approved)
        #expect(reopened.state.player.credits == store.state.player.credits && reopened.state.ledger == store.state.ledger)
    }

    /// The gate's plan reads in context: what the first leg burns and keeps,
    /// what approving the route may spend, and what is aboard for whom.
    @Test func theGateHintsAndAboardLineReadFromThePlan() throws {
        let store = try career()
        let (job, _) = try gatePlan(store)
        let review = try #require(store.voyageReview())
        let leg = PlanLeg(try #require(review.quote.stops.first))
        let reserve = try #require(PortHint.reserve(leg))
        #expect(reserve.text.contains("burns \(try #require(leg.fuelUsed)) fuel"))
        #expect(reserve.text.contains(leg.arrivalFuel == 0 ? "empty tank" : "\(try #require(leg.arrivalFuel)) in reserve"))
        let full = try authorize(store, .approve(legs: 2))
        let route = PortHint.route(full, paused: true)
        #expect(route.text.contains("2 stops") && route.text.contains("Resume"))
        #expect(route.text.contains(full.ceiling == 0 ? "can’t buy" : full.ceiling.credits), "\(route.text)")
        #expect(PortHint.route(full, paused: false).text.contains("when each leg is due"))
        let parts = ItineraryStopCard.aboardParts([water: 2, machinery: 1], stop: ItineraryStop(port: job.destination, offer: job), catalog: store.catalog)
        #expect(parts == ["2 × Water for Vesta", "1 × Machinery free"], "\(parts)")
        let more = ItineraryStopCard.aboardParts([water: 8], stop: ItineraryStop(port: job.destination, offer: job), catalog: store.catalog)
        #expect(more == ["6 × Water for Vesta", "2 × Water free"], "\(more)")
    }

    @Test func approvingOneLegThenFlyingTheRestByHand() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let (job, _) = try gatePlan(store)
        let next = try authorize(store, .approve(legs: 1))
        #expect(next.legs.map(\.destination) == [mars])
        try #require(store.approvePlan(next).wasAccepted)
        #expect(store.state.orders.active != nil && store.state.lockedStops(for: ship) == 1)
        #expect(store.voyageReview()?.locked == 1)
        try land(store)
        #expect(store.state.orders.active == nil, "Orders end after the approved leg")
        let rest = try #require(store.voyageDraft)
        #expect(rest.origin == mars && rest.ports == [vesta], "The unapproved stop stays to fly by hand")
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        try land(store)
        #expect(store.state.ledger.voyages.filter { $0.throughPayment > 0 }.count == 1)
        #expect(store.state.player.boardedShip?.consignments.contains { $0.offer == job } == false)
    }

    @Test func approvingTheFullRouteFliesBothLegsAsOrders() throws {
        let store = try career()
        let (_, nell) = try gatePlan(store)
        let full = try authorize(store, .approve(legs: 2))
        #expect(full.legs.map(\.destination) == [mars, vesta])
        let finish = try #require(store.voyageReview()?.quote.stops.last?.arrival)
        try #require(store.approvePlan(full).wasAccepted)
        try #require(store.send(.advanceTime(to: finish)).wasAccepted)
        #expect(store.state.player.currentStation == vesta && store.state.orders.active == nil)
        // The ledger lists the newest landing first.
        let legs = store.state.ledger.voyages.prefix(2)
        #expect(legs.map(\.journey.destination) == [vesta, mars])
        #expect(legs.last?.manifest.passengers?.booking == nell && legs.last?.throughPayment == 0)
        #expect(legs.first?.throughPayment ?? 0 > 0 && store.state.ledger.voyages.filter { $0.throughPayment > 0 }.count == 1)
    }

    // MARK: Stale buttons, windows and restarts

    @Test func aStaleButtonPaysNothingButTheClockAloneNeverBlocks() throws {
        let clock = TestUptime()
        let store = try career(clock: clock)
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let shown = try authorize(store, .fly)
        #expect(shown.spend > 0, "The button names what the leg pays for")
        clock.seconds += 3
        store.synchronizeClock()
        #expect(try authorize(store, .fly) == shown, "Seconds at the dock never change the terms")
        let cash = store.state.player.credits
        try #require(store.editVoyage { try $0.updateFirst { $0.fuelReserve = 2 } }.wasAccepted)
        let stale = store.flyPlan(shown)
        guard case .rejected(let rejection) = stale else { Issue.record("A stale button flew"); return }
        #expect(rejection.reason == .staleQuote)
        #expect(store.state.player.credits == cash && store.state.activeJourney == nil)
        #expect(store.approvePlan(shown).wasAccepted == false, "A fly button never approves")
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
    }

    @Test func aSecondWindowsEditAtAnOldRevisionIsRefused() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        var one = try #require(store.voyageDraft)
        var two = one
        try one.updateFirst { $0.fuelReserve = 3 }
        try two.updateFirst { $0.maximumSpend = 50 }
        #expect(store.saveVoyage(one).wasAccepted)
        #expect(!store.saveVoyage(two).wasAccepted, "The other window read an older plan")
        #expect(store.voyageDraft?.fuelReserve == 3 && store.voyageDraft?.first?.maximumSpend == nil)
        // An answer to a question asked before the edit asks again.
        var request = PlannerIntent(destination: mars)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        let asked = try #require(store.proposeVoyage(request))
        try #require(store.editVoyage { try $0.updateFirst { $0.fuelReserve = 4 } }.wasAccepted)
        guard case .ask(let again) = store.resolveVoyage(asked, .stopFirst) else { Issue.record("Asks again"); return }
        #expect(again.current.revision == store.voyageDraft?.revision)
        #expect(store.voyageDraft?.ports == [vesta])
    }

    @Test func marketBuysCompleteThePlannedPurchaseOnce() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 3, station: ceres, ship: ship)).wasAccepted)
        #expect(store.voyageDraft?.goods.map(\.quantity) == [1])
        #expect(store.voyageReview()?.jobs.first?.status == .partlyAboard(have: 5, need: 6))
        try #require(store.send(.buy(commodity: water, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        #expect(store.voyageDraft?.goods.isEmpty == true)
        #expect(store.voyageReview()?.jobs.first?.status == .aboard)
        let fly = try authorize(store, .fly)
        #expect(fly.legs[0].purchases.isEmpty, "Nothing is bought twice at departure")
    }

    @Test func aPlanAndItsLimitsSurviveARestart() throws {
        let store = try career()
        _ = try gatePlan(store)
        let edited = store.editVoyage { draft in
            try draft.updateFirst { $0.fuelReserve = 2; $0.maximumSpend = 400 }
            let last = try #require(draft.stops.last?.key)
            try draft.update(last) { $0.waitSeconds = 2 * CoreLoopCommandHandler.gameDaySeconds; $0.response = .flexible(days: 3) }
        }
        try #require(edited.wasAccepted)
        let planned = try #require(store.voyageDraft)
        let shown = try authorize(store, .fly)
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: store.state)
        let copy = try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))
        let reopened = try career(repository: PlanRepository(copy))
        #expect(reopened.voyageDraft == planned)
        #expect(try authorize(reopened, .fly) == shown, "The same terms, the same button")
    }

    // MARK: Timing and lapsed work

    @Test func aTenDayDelayWithRafiIsCheckedNotFlownNow() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        var request = PlannerIntent(destination: vesta)
        request.cabin = try party(store, to: vesta, named: "Rafi Haddad")
        #expect(store.proposeVoyage(request) == nil, "Rafi and the job share the Vesta stop")
        let delay = store.state.currentTime.addingDays(10)
        try #require(store.editVoyage { try $0.setTiming(.at(delay)) }.wasAccepted)
        #expect(store.voyageDraft?.timing == .at(delay) && delay == day(22))
        let review = try #require(store.voyageReview())
        #expect(review.blocked, "Rafi must board by day 19")
        #expect(refusal(store, .fly) != nil && refusal(store, .approve(legs: 1)) != nil)
        #expect(store.voyageDraft?.timing == .at(delay), "The chosen delay is kept, never replaced by now")
        #expect(store.voyageDraft?.firstLegCabin == request.cabin && store.voyageDraft?.first?.offer == job.offer)
    }

    /// Rafi on the next shift and the job, left as a draft with reserve 2.
    /// The party leaves the gate on day 19 and the job's posting closes on
    /// day 101. Lapsed work never lends deadlines or pay, nothing offers to
    /// fly it, the plan keeps every instruction for repair, and the hold and
    /// cash stay as they were.
    @Test func aLapsedPartyAndAnExpiredJobNeverFlyOrPromiseMargins() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let shift = try #require(store.forecasts.departures.first { $0.id == vesta }?.nextShift)
        #expect(shift.cabin?.parties.map(\.lead.name) == ["Rafi Haddad"])
        #expect(store.proposeVoyage(PlannerIntent(shift)) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.fuelReserve = 2 } }.wasAccepted)
        let planned = try #require(store.voyageDraft)
        #expect(planned.timing == .at(day(18)) && planned.firstLegCabin == shift.cabin && planned.first?.offer == job.offer)
        #expect(store.voyageReview()?.blocked == false)

        // A repriced posting with the same id is shown, never adopted.
        let repriced = try repricing(store.state, job.offer.id, by: 75)
        #expect(repriced.board.offers.contains { $0.id == job.offer.id && $0 != job.offer })
        let changed = VoyageReview(draft: planned, quote: store.forecasts.itinerary(planned.itinerary), state: repriced,
                                   catalog: store.catalog, gate: repriced.passengerOffers(catalog: store.catalog))
        guard case .changed? = changed.jobs.first?.status else { Issue.record("Repricing is flagged"); return }
        #expect(changed.blocked && changed.deliveries(at: 0).isEmpty)
        #expect(changed.draft.first?.offer == job.offer, "The plan keeps the signed-for terms")

        let hold = store.state.player.boardedShip?.cargo
        try #require(store.send(.advanceTime(to: day(26))).wasAccepted)
        var review = try #require(store.voyageReview())
        #expect(review.parties.first?.status == .expired("The group left the gate."))
        #expect(review.jobs.first?.status == .aboard)
        #expect(review.disembarking(at: 0) == nil, "A lapsed party promises no connection")
        #expect(refusal(store, .fly)?.contains("left the gate") == true)
        #expect(refusal(store, .approve(legs: 1)) != nil)

        try #require(store.send(.advanceTime(to: day(118))).wasAccepted)
        review = try #require(store.voyageReview())
        guard case .expired? = review.jobs.first?.status else { Issue.record("The job's signing closed"); return }
        #expect(review.parties.first?.status == .expired("The group left the gate."))
        #expect(review.deliveries(at: 0).isEmpty && review.disembarking(at: 0) == nil)
        #expect(review.blocked && refusal(store, .fly) != nil && refusal(store, .approve(legs: 1)) != nil)
        let kept = try #require(store.voyageDraft)
        #expect(kept.itinerary == planned.itinerary, "Every instruction stays for the captain to repair")
        #expect(store.state.player.boardedShip?.cargo == hold, "Bought goods stay aboard, unsold")
        #expect(store.state.player.boardedShip?.consignments.isEmpty == true && store.state.activeJourney == nil)
    }

    // MARK: Direct-only work and route edits

    @Test func lunarWatchIsDirectOnlyAndKeepingThePlanKeepsTheGuest() throws {
        let store = try career()
        let job = try coolant(store)
        let charter = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:cabin.lunar-watch") })
        #expect(charter.offer.lane.passenger != nil && charter.offer.destination == earth)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let plan = try #require(charter.best)
        let choice = try #require(store.proposeVoyage(PlannerIntent(plan)))
        let after = try #require(choice.unavailable.first { $0.0 == .stopAfter }?.1)
        #expect(after.contains("can’t wait for a later leg") && after.contains("direct"))
        // Earth first would carry both water loads out of Ceres at once:
        // 12 water can't fit the Pipit's hold, so it isn't offered.
        let first = try #require(choice.unavailable.first { $0.0 == .stopFirst }?.1)
        #expect(first.contains("don’t fit the hold together"), "\(first)")
        let draft = try #require(store.voyageDraft)
        #expect(store.resolveVoyage(choice, .keep) == .done && store.voyageDraft == draft)
        #expect(draft.ports == [vesta] && draft.first?.offer == job.offer, "Keeping the plan keeps the Vesta job in full")
    }

    @Test func reorderingThatStrandsNellIsRefusedAndRemovalNamesWhatGoes() throws {
        let store = try career()
        let (job, nell) = try gatePlan(store)
        let draft = try #require(store.voyageDraft)
        let vestaKey = try #require(draft.stops.last?.key), marsKey = try #require(draft.first?.key)

        var moved = draft
        _ = try moved.moveStop(vestaKey, to: 0, store.state, store.catalog)
        let broken = draft.newBreaks(moved, store.state, store.catalog)
        #expect(broken.first?.isParty == true && broken.first?.message.contains("Nell Ward") == true)

        var removed = draft
        let result = try removed.removeStop(marsKey, store.state, store.catalog)
        #expect(result.removed.count == 1 && result.removed[0].hasPrefix("Nell Ward (1 seat, boards at \(store.catalog.portName(ceres))"))
        #expect(removed.ports == [vesta] && removed.first?.offer == job, "The job flies direct again")
        #expect(draft.newBreaks(removed, store.state, store.catalog).isEmpty)

        // Insert before the delivery and extend after it are different edits.
        var inserted = draft
        _ = try inserted.insertStop(earth, before: 1, store.state, store.catalog)
        #expect(inserted.ports == [mars, earth, vesta] && inserted.stops[1].hasWork == false)
        #expect(inserted.first?.through == [job] && inserted.first?.cabin == nell)
        var extended = draft
        try extended.extend(earth)
        #expect(extended.ports == [mars, vesta, earth] && extended.stops[2].hasWork == false)
        #expect(store.voyageDraft == draft, "Edits are drafts until saved")
    }

    @Test func signedFreightCanBeReleasedAtBerthAndIsNeverSold() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let (job, _) = try gatePlan(store)
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        try land(store)
        let cash = store.state.player.credits
        try #require(store.send(.releaseFreight(ConsignmentID(rawValue: job.id), ship: ship)).wasAccepted)
        let hull = try #require(store.state.player.boardedShip)
        #expect(hull.consignments.isEmpty && hull.freeCargo[water] == 6)
        #expect(store.state.player.credits == cash, "Releasing sells nothing")
    }

    // MARK: Orders' limits, backups and suggestions

    @Test func purchaseLimitsAndAFinalBackupStayWithTheirStops() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        try #require(store.send(.sell(commodity: water, quantity: 2, station: ceres, ship: ship)).wasAccepted)
        try #require(store.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        let load = try #require(store.forecasts.suggestions.spot.first)
        #expect(store.proposeVoyage(PlannerIntent(load)) == nil)
        let draft = try #require(store.voyageDraft)
        let item = try #require(draft.goods.first?.item)
        #expect(draft.first?.minimumSpotProceeds != nil, "A spot load is planned for sale")
        try #require(store.editVoyage { try $0.updateFirst { $0.purchases[0].unitCeiling = 900 } }.wasAccepted)
        let backups = store.forecasts.backups(try #require(store.voyageDraft))
        let backup = try #require(backups.first)
        try #require(store.editVoyage { try $0.updateFirst { $0.response = .adaptive(backup.load) } }.wasAccepted)
        // A backup flies instead of the leg, within its cap: never on top.
        let orders = try authorize(store, .approve(legs: 1))
        #expect(orders.hasBackup && orders.legs[0].backupCeiling <= orders.legs[0].maximumSpend)
        let label = PlanAuthorizeBar.approveLabel(orders, chosen: 1, count: 1)
        #expect(orders.ceiling > orders.spend ? label.hasSuffix("up to \(orders.ceiling.credits)") : !label.contains("up to"))
        let terms = PlanTerms(orders, review: try #require(store.voyageReview()), catalog: store.catalog)
        #expect(terms.lines[0].contains("a backup flies instead to") && terms.lines[0].contains("within this leg’s \(orders.legs[0].maximumSpend.credits)"))
        #expect(terms.summary.contains("A backup may fly instead, within the same limit") && !terms.summary.contains("more"))
        let saved = try #require(store.voyageDraft)
        var extended = saved
        try extended.extend(earth)
        #expect(extended.first?.response == nil && extended.first?.purchases.first?.unitCeiling == 900)
        #expect(saved.backupsLost(in: extended, store.catalog).count == 1, "A lost backup is named before saving")
        #expect(extended.first?.purchases.first?.item == item)
    }

    @Test func threeSuggestedCabinLegsApproveAsOneRoute() throws {
        let store = try career()
        let draft = try planSuggestedRoute(store, legs: 3, cabins: true)
        #expect(draft.cabins.count == 3)
        let review = try #require(store.voyageReview())
        #expect(review.breaks.isEmpty && review.quote.issue == nil)
        let finish = try #require(review.quote.stops.last?.arrival)
        try #require(store.approvePlan(try authorize(store, .approve(legs: 3))).wasAccepted)
        try #require(store.send(.advanceTime(to: finish)).wasAccepted)
        #expect(store.state.orders.active == nil && store.state.player.currentStation == draft.ports.last)
        #expect(store.state.ledger.voyages.prefix(3).allSatisfy { $0.passengerFare > 0 })
    }

    @Test func anotherWorldPlansAndFliesTheSameWay() throws {
        let store = try career(seed: 17)
        let draft = try planSuggestedRoute(store, legs: 2)
        #expect(draft.stops.count == 2 && draft.stops.allSatisfy { $0.hasWork || !$0.purchases.isEmpty })
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        try land(store)
        #expect(store.voyageDraft?.stops.count == 1 && store.voyageDraft?.origin == draft.destination)
    }

    // MARK: Settings the captain chose stay

    private func bid(_ store: GameStore, _ ship: ShipID, _ count: Int, of item: CommodityID = water) throws -> PlannerIntent {
        var request = PlannerIntent(destination: vesta)
        request.purchase = try store.state.orderQuote(.buy, commodity: item, quantity: count, station: ceres, ship: ship, catalog: store.catalog)
        return request
    }

    private func dock(_ store: GameStore) throws -> Dock {
        let station = try #require(store.catalog.stations[ceres])
        let layout = StationLayout(size: CGSize(width: 1_140, height: 780), sizeClass: .regular, folded: false, largeText: false)
        return Dock(store: store, station: station, ship: try #require(store.state.player.boardedShip), layout: layout,
                    assistance: nil, show: { _ in }, service: { _ in }, reviewJob: { _ in }, trade: { _ in },
                    plan: { _ in }, feedback: { _ in })
    }

    /// Market → Water → Vesta, then the captain's ceiling, cap and floor in
    /// Flight. Previewing the same bid again changes only the quantity.
    @Test func aRepeatedMarketBidKeepsTheCeilingCapAndFloor() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        #expect(store.proposeVoyage(try bid(store, ship, 4)) == nil)
        var draft = try #require(store.voyageDraft)
        #expect(draft.goods.map(\.quantity) == [4] && draft.first?.saleUnits == CargoDisposal(selling: [water: 4]),
                "A bid with no job is for sale there: only the goods it buys")
        #expect(draft.first?.minimumSpotProceeds == store.voyageReview()?.quote.stops.first?.limits?.spotProceeds, "Floored at its quote")
        try #require(store.editVoyage(from: draft) { draft in
            try draft.updateFirst { stop in
                stop.purchases[0].unitCeiling = 15
                stop.maximumSpend = 15
                stop.minimumSpotProceeds = 50
            }
        }.wasAccepted)
        #expect(store.proposeVoyage(try bid(store, ship, 4)) == nil)
        draft = try #require(store.voyageDraft)
        #expect(draft.goods == [PurchaseLimit(item: water, quantity: 4, unitCeiling: 15)])
        #expect(draft.first?.maximumSpend == 15 && draft.first?.minimumSpotProceeds == 50)
        #expect(store.proposeVoyage(try bid(store, ship, 2)) == nil)
        #expect(store.voyageDraft?.goods == [PurchaseLimit(item: water, quantity: 2, unitCeiling: 15)], "Only the quantity follows the bid")
        #expect(store.voyageDraft?.first?.maximumSpend == 15 && store.voyageDraft?.first?.minimumSpotProceeds == 50)
    }

    /// A load bought at the Market leaves the plan with no work, only the
    /// captain's sale and burn. Rafi joining never drops or flips them, and
    /// the terms tell paid cargo from planned buys and a sale by hand from
    /// one under orders.
    @Test func aPaidLoadKeepsItsSaleAndBurnWhenRafiJoins() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        #expect(store.proposeVoyage(try bid(store, ship, 3)) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = 50 } }.wasAccepted)
        let burn = try #require(store.voyageDraft?.burn)
        try #require(store.send(.buy(commodity: water, quantity: 3, station: ceres, ship: ship)).wasAccepted)
        let paid = try #require(store.voyageDraft)
        #expect(paid.goods.isEmpty && !paid.hasWork && paid.first?.minimumSpotProceeds == 50, "Bought, the sale stays")
        let fly = try authorize(store, .fly)
        #expect(fly.legs[0].freeBefore[water] == 5 && fly.legs[0].purchases.isEmpty, "Paid water is aboard, not bought again")
        let manual = PlanTerms(fly, review: try #require(store.voyageReview()), catalog: store.catalog)
        #expect(manual.lines[0].contains("you decide what to sell at") && manual.lines[0].contains(": 1 × machinery, 5 × water stay aboard"))
        #expect(!manual.lines[0].contains("orders sell") && manual.summary.hasPrefix("You decide what to sell at"))
        #expect(!manual.lines[0].contains("no sale by hand"))
        let orders = PlanTerms(try authorize(store, .approve(legs: 1)), review: try #require(store.voyageReview()), catalog: store.catalog)
        // Fix 4: a bare Market buy sells only the goods it bought; the rest
        // of the free hold is named as kept, and the floor stays the captain's.
        #expect(orders.lines[0].contains("orders sell 3 × water at") && orders.lines[0].contains("never below 50"), "\(orders.lines[0])")
        #expect(orders.lines[0].contains("keeps 1 × machinery, 2 × water aboard"), "\(orders.lines[0])")

        var request = PlannerIntent(destination: vesta, burn: burn == .express ? .economy : .express)
        request.cabin = try party(store, to: vesta, named: "Rafi Haddad")
        let asked = store.proposeVoyage(request)
        let after = try #require(store.voyageDraft)
        #expect(after.first?.minimumSpotProceeds == 50 && after.burn == burn, "The sale and the burn are the captain's")
        #expect(asked == nil && after.firstLegCabin == request.cabin, "Rafi makes it on the planned burn: he joins it")

        // Rafi still connects on Economy: he joins the slower burn the
        // captain set, which stays, never flipped to the one he was quoted on.
        try #require(store.editVoyage { try $0.updateFirst { $0.cabin = nil; $0.burn = .economy } }.wasAccepted)
        let slow = try #require(store.voyageDraft)
        request.burn = .express
        let late = store.proposeVoyage(request)
        #expect(late == nil && store.voyageDraft?.firstLegCabin == request.cabin && store.voyageDraft?.burn == .economy)
        #expect(store.voyageDraft?.first?.minimumSpotProceeds == 50 && slow.first?.minimumSpotProceeds == 50)
    }

    /// Mars, then Vesta with its own reserve, cap and sale. Moving Vesta
    /// up and back never moves its limits to Mars.
    @Test func aCapStaysWithItsStopThroughMoves() throws {
        let store = try career()
        _ = try gatePlan(store)
        var draft = try #require(store.voyageDraft)
        let marsKey = try #require(draft.first?.key), vestaKey = try #require(draft.stops.last?.key)
        try #require(store.editVoyage(from: draft) { try $0.update(marsKey) { $0.cabin = nil } }.wasAccepted)
        draft = try #require(store.voyageDraft)
        try #require(store.editVoyage(from: draft) { draft in
            try draft.update(vestaKey) { $0.fuelReserve = 1; $0.maximumSpend = 165; $0.minimumSpotProceeds = 0 }
        }.wasAccepted)
        let set = try #require(store.voyageDraft)
        var moved = set
        let up = try moved.moveStop(vestaKey, to: 0, store.state, store.catalog)
        #expect(moved.ports == [vesta, mars] && moved.stop(vestaKey)?.maximumSpend == 165 && moved.stop(marsKey)?.maximumSpend == nil)
        let down = try moved.moveStop(vestaKey, to: 1, store.state, store.catalog)
        #expect(moved.ports == [mars, vesta] && up.removed.isEmpty && down.removed.isEmpty)
        let vesta = try #require(moved.stop(vestaKey)), mars = try #require(moved.stop(marsKey))
        #expect(vesta.maximumSpend == 165 && vesta.fuelReserve == 1 && vesta.minimumSpotProceeds == 0)
        #expect(mars.maximumSpend == nil && mars.fuelReserve == set.stop(marsKey)?.fuelReserve, "A cap never migrates")
        #expect(moved.jobs.map(\.id) == set.jobs.map(\.id), "The job is still signed at Ceres")
        try #require(store.editVoyage(from: set) { $0 = moved }.wasAccepted)
        #expect(store.voyageDraft?.stop(vestaKey)?.maximumSpend == 165)
    }

    /// Ceres → Mars (buy water at Ceres, cap) → Vesta (buy machinery at
    /// Mars, a wait there). Removing Mars passes the Ceres buy to the Vesta
    /// leg and names everything the Mars call loses.
    @Test func removingAStopNamesEveryLimitBuyAndWaitItTakes() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let dayLong = CoreLoopCommandHandler.gameDaySeconds
        let itinerary = VoyageItinerary(origin: ceres, stops: [
            ItineraryStop(port: mars, purchases: [PurchaseLimit(item: water, quantity: 2, unitCeiling: 80)], maximumSpend: 300),
            ItineraryStop(port: vesta, waitSeconds: dayLong, purchases: [PurchaseLimit(item: machinery, quantity: 1, unitCeiling: VoyageItinerary.maximumQuantity)]),
        ])
        try #require(store.saveVoyage(VoyageDraft(ship: ship, itinerary: itinerary, revision: 0)).wasAccepted)
        let draft = try #require(store.voyageDraft)
        let marsKey = try #require(draft.first?.key), vestaKey = try #require(draft.stops.last?.key)
        var removed = draft
        let edit = try removed.removeStop(marsKey, store.state, store.catalog)
        let marsName = store.catalog.portName(mars), ceresName = store.catalog.portName(ceres)
        #expect(removed.ports == [vesta])
        #expect(removed.stop(vestaKey)?.purchases == [PurchaseLimit(item: water, quantity: 2, unitCeiling: 80)])
        #expect(removed.stop(vestaKey)?.waitSeconds == 0 && removed.stop(vestaKey)?.maximumSpend == nil)
        #expect(edit.removed.contains { $0.hasPrefix("buying 1 × machinery at \(marsName)") })
        #expect(edit.removed.contains { $0.contains("wait at \(marsName)") })
        #expect(edit.removed.contains { $0.contains("spending cap on the leg to \(marsName)") })
        #expect(edit.notes.contains { $0.hasPrefix("Buying 2 × water at \(ceresName) now loads for the leg to") })
        #expect(store.voyageDraft == draft, "Nothing is saved before the captain confirms")
    }

    /// Ceres → Mars → Ceres → Vesta, each call with its own goods, waits and
    /// limits and the job riding through. Reordering, removing and repairing
    /// keep each on its own call or leg, and name what can't stay.
    @Test func ceresMarsCeresVestaKeepsEachCallsInstructions() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        let dayLong = CoreLoopCommandHandler.gameDaySeconds
        let marsWater = PurchaseLimit(item: water, quantity: 2, unitCeiling: 80)
        let marsTools = PurchaseLimit(item: machinery, quantity: 1, unitCeiling: VoyageItinerary.maximumQuantity)
        let lateWater = PurchaseLimit(item: water, quantity: 3, unitCeiling: 90)
        let itinerary = VoyageItinerary(origin: ceres, stops: [
            ItineraryStop(port: mars, through: [job.offer], purchases: [marsWater], maximumSpend: 400, fuelReserve: 1),
            ItineraryStop(port: ceres, waitSeconds: dayLong, purchases: [marsTools]),
            ItineraryStop(port: vesta, purchases: [lateWater], maximumSpend: 900, minimumSpotProceeds: 0),
        ])
        try #require(store.saveVoyage(VoyageDraft(ship: ship, itinerary: itinerary, revision: 0)).wasAccepted)
        let draft = try #require(store.voyageDraft)
        let keys = draft.stops.map(\.key)
        let (first, second, last) = (keys[0], keys[1], keys[2])

        // Removing Mars would leave Ceres twice in a row.
        var broken = draft
        #expect(throws: CommandRejection.self) { try broken.removeStop(first, store.state, store.catalog) }

        // Vesta second: it leaves the Mars call, so the Mars buy and wait
        // go before it. The second Ceres call is now the end of the route.
        var moved = draft
        let edit = try moved.moveStop(last, to: 1, store.state, store.catalog)
        #expect(moved.ports == [mars, vesta, ceres])
        #expect(moved.stop(last)?.purchases == [marsTools] && moved.stop(last)?.waitSeconds == dayLong)
        #expect(moved.stop(last)?.maximumSpend == 900 && moved.stop(last)?.minimumSpotProceeds == 0)
        #expect(moved.stop(first)?.purchases == [marsWater] && moved.stop(first)?.maximumSpend == 400 && moved.stop(first)?.fuelReserve == 1)
        #expect(moved.stop(second)?.purchases.isEmpty == true && moved.stop(second)?.maximumSpend == nil)
        #expect(moved.stop(first)?.through == [job.offer], "The job still signs at Ceres and rides through")
        #expect(edit.removed.contains { $0.hasPrefix("buying 3 × water at \(store.catalog.portName(ceres)) (at most") })
        #expect(edit.notes.contains { $0.contains("1 × machinery") } && edit.notes.contains { $0.contains("wait at") })

        // Repair: back where it was. Caps never moved; the dropped buy is gone.
        let back = try moved.moveStop(last, to: 2, store.state, store.catalog)
        #expect(moved.ports == [mars, ceres, vesta] && back.removed.isEmpty)
        #expect(moved.stop(second)?.purchases == [marsTools] && moved.stop(second)?.waitSeconds == dayLong)
        #expect(moved.stop(first)?.maximumSpend == 400 && moved.stop(last)?.maximumSpend == 900 && moved.stop(second)?.maximumSpend == nil)
        #expect(moved.stop(last)?.purchases.isEmpty == true)

        // Removing the middle call passes its Mars buy and wait to Vesta.
        var trimmed = draft
        let cut = try trimmed.removeStop(second, store.state, store.catalog)
        #expect(trimmed.ports == [mars, vesta] && trimmed.stop(last)?.purchases == [marsTools])
        #expect(trimmed.stop(last)?.waitSeconds == dayLong && trimmed.stop(last)?.maximumSpend == 900)
        #expect(cut.removed.contains { $0.hasPrefix("buying 3 × water") } && trimmed.stop(first)?.through == [job.offer])
        #expect(store.voyageDraft == draft)
    }

    // MARK: Charters, shifts and waits

    /// Jobs → Jo Ibarra's relief-engineer charter to Mars, then Cabin → Mars.
    /// Nell can't share a chartered cabin: nothing is added, and the
    /// captain keeps the charter or replaces it, with the water kept.
    @Test func joIbarrasCharterNeverSharesTheCabin() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let jo = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:cabin.relief-engineer") })
        #expect(jo.offer.lane.exclusiveCabin && jo.offer.lane.passenger?.name == "Jo Ibarra" && jo.offer.destination == mars)
        let joPlan = try #require(jo.best)
        #expect(store.proposeVoyage(PlannerIntent(joPlan)) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let charter = try #require(store.voyageDraft)
        let nell = try party(store, to: mars, named: "Nell Ward")
        let conflict = try #require(try dock(store).cabinConflict(nell, boarding: nil))
        #expect(conflict.contains("Jo Ibarra has chartered the whole cabin") && conflict.contains("Nell Ward"))

        var request = PlannerIntent(destination: mars, burn: charter.burn)
        request.cabin = nell
        let choice = try #require(store.proposeVoyage(request))
        #expect(choice.kind == .conflict && choice.options == [.keep, .replace])
        #expect(choice.reason?.contains("chartered") == true && choice.reason?.contains("6 × water already bought") == true)
        #expect(store.voyageDraft == charter, "Nothing joins before the captain answers")
        guard case .plan(_, let drops)? = choice.outcome(.replace) else { Issue.record("Replace is offered"); return }
        #expect(drops.count == 1 && drops[0].hasPrefix("Relief engineer (6 × water, signs at") && drops[0].contains("Jo Ibarra’s charter"))
        // Named buttons, and each fact said once.
        #expect(VoyageChoiceText.label(.keep, choice, store.catalog) == "Keep Jo’s charter")
        #expect(VoyageChoiceText.label(.replace, choice, store.catalog) == "Replace Jo’s charter with Nell Ward")
        let words = VoyageChoiceText.message(choice, store.catalog)
        #expect(words.components(separatedBy: "Relief engineer (6 × water").count == 2, "\(words)")
        #expect(words.contains("Nell Ward can’t board") && words.contains("stays aboard as your own cargo") && !words.contains("not yet signed"))

        // Keeping it: the charter alone still flies.
        #expect(store.resolveVoyage(choice, .keep) == .done && store.voyageDraft == charter)
        let alone = try authorize(store, .fly)
        #expect(alone.legs[0].cabin == nil && alone.legs[0].jobs == [jo.offer.id])

        // Replacing it: Nell boards, the water stays aboard unsold.
        #expect(store.resolveVoyage(choice, .replace) == .done)
        #expect(store.voyageDraft?.first?.offer == nil && store.voyageDraft?.firstLegCabin == nell)
        #expect(store.state.player.boardedShip?.freeCargo[water] == 6 && store.state.player.boardedShip?.consignments.isEmpty == true)

        // The other way round asks the same question.
        let back = try #require(store.proposeVoyage(PlannerIntent(joPlan)))
        #expect(back.kind == .conflict && store.voyageDraft?.firstLegCabin == nell && store.voyageDraft?.first?.offer == nil)
        guard case .plan(_, let gone)? = back.outcome(.replace) else { Issue.record("Replace is offered"); return }
        #expect(gone.count == 1 && gone[0].hasPrefix("Nell Ward (1 seat"))
        #expect(VoyageChoiceText.label(.replace, back, store.catalog) == "Replace Nell Ward with Jo’s charter")
        #expect(VoyageChoiceText.label(.keep, back, store.catalog) == "Keep Nell Ward")
    }

    /// The coolant job with Rafi on Vesta's next shift, saved and reopened.
    /// Waiting at the dock by hand would lose Rafi at the shift change, so
    /// it is never offered; approving the leg now holds the booking at these
    /// terms and pays only when the leg leaves.
    @Test func aNextShiftPartyIsHeldByApprovalNeverLostToAWait() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let shift = try #require(store.forecasts.departures.first { $0.id == vesta }?.nextShift)
        #expect(store.proposeVoyage(PlannerIntent(shift)) == nil)
        let saved = SaveEnvelope(savedAtUnixSeconds: 0, state: store.state)
        let reopened = try career(repository: PlanRepository(try JSONDecoder().decode(SaveEnvelope.self, from: JSONEncoder().encode(saved))))
        #expect(reopened.voyageDraft == store.voyageDraft)

        guard case .loses(let due, let why)? = reopened.dockWait() else { Issue.record("A wait that loses Rafi isn't safe"); return }
        #expect(due == day(18) && why.contains("Rafi Haddad") && why.contains("shift"))
        #expect(refusal(reopened, .fly)?.contains("Approve it as orders") == true)
        let before = reopened.state.currentTime
        #expect(!reopened.waitForDeparture(until: due, shown: try #require(reopened.voyageDraft)).wasAccepted && reopened.state.currentTime == before, "Time doesn't move")
        // The same wait sent as a plain clock advance does lose the party.
        let waited = reopened.preview(.advanceTime(to: due))
        let lapsed = TradingForecasts(state: waited.state, catalog: reopened.catalog, planner: reopened.transferPlanner)
            .review(try #require(reopened.voyageDraft))
        #expect(lapsed.parties.first?.status == .expired("The group left the gate."))

        // A button shown before an edit authorizes nothing.
        let shown = try authorize(reopened, .approve(legs: 1))
        let cash = reopened.state.player.credits
        try #require(reopened.editVoyage { try $0.updateFirst { $0.response = .flexible(days: 3) } }.wasAccepted)
        try #require(reopened.editVoyage { try $0.updateFirst { $0.response = nil } }.wasAccepted)
        #expect(!reopened.approvePlan(shown).wasAccepted && reopened.state.orders.active == nil)

        try #require(reopened.approvePlan(try authorize(reopened, .approve(legs: 1))).wasAccepted)
        #expect(reopened.state.player.credits == cash && reopened.state.currentTime == before, "Approving holds; it pays nothing yet")
        try #require(reopened.send(.advanceTime(to: day(36))).wasAccepted)
        let landed = try #require(reopened.state.ledger.latest)
        #expect(reopened.state.player.currentStation == vesta && reopened.state.player.credits == 3_723)
        #expect(landed.journey.arrivesAt == GameTime(elapsedSeconds: 3_104_895) && landed.passengerFare > 0 && landed.throughPayment == 0)
        #expect(landed.journey.departedAt == day(18))
    }

    /// A plan with nothing that lapses: the dock wait is offered and safe,
    /// and the leg flies by hand once it is due.
    @Test func aSafeWaitAtTheDockThenFliesByHand() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { try $0.setTiming(.at(day(14))) }.wasAccepted)
        #expect(store.dockWait() == .safe(day(14)))
        let shown = try #require(store.voyageDraft)
        // A press from a plan shown before an edit, due at the same moment,
        // never waits for the newer plan.
        try #require(store.editVoyage(from: shown) { try $0.updateFirst { $0.fuelReserve += 1 } }.wasAccepted)
        #expect(store.dockWait() == .safe(day(14)))
        #expect(!store.waitForDeparture(until: day(14), shown: shown).wasAccepted && store.state.currentTime < day(14))
        try #require(store.waitForDeparture(until: day(14), shown: try #require(store.voyageDraft)).wasAccepted)
        #expect(store.state.currentTime == day(14) && store.dockWait() == nil)
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
    }

    // MARK: Exact buttons and edits

    /// The button carries the hold, the cap and the terms it showed. A
    /// change to any of them refuses the press; nothing is paid.
    @Test func aButtonShownBeforeTheHoldOrCapChangedPaysNothing() throws {
        let store = try career(clock: TestUptime())
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let shown = try authorize(store, .fly)
        #expect(shown.legs[0].freeBefore == [water: 2, machinery: 1] && shown.legs[0].offers == [job.offer])
        try #require(store.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        let cash = store.state.player.credits
        guard case .rejected(let stale) = store.flyPlan(shown) else { Issue.record("A changed hold flew"); return }
        #expect(stale.reason == .staleQuote && store.state.activeJourney == nil && store.state.player.credits == cash)

        let quoted = try authorize(store, .approve(legs: 1))
        #expect(quoted.ceiling == quoted.spend && !PlanAuthorizeBar.approveLabel(quoted, chosen: 1, count: 1).contains("up to"))
        try #require(store.editVoyage { try $0.updateFirst { $0.maximumSpend = quoted.spend + 500 } }.wasAccepted)
        let capped = try authorize(store, .approve(legs: 1))
        #expect(capped.spend == quoted.spend && capped.ceiling == quoted.spend + 500)
        #expect(PlanAuthorizeBar.approveLabel(capped, chosen: 1, count: 1) == "Approve the next leg · ≈\(quoted.spend.credits), up to \((quoted.spend + 500).credits)")
        #expect(!store.approvePlan(quoted).wasAccepted && store.state.orders.active == nil)
    }

    /// A control answers for the plan it showed. Another window's edit, a
    /// cleared and recreated plan, or orders taking the leg refuse it, and
    /// a merge the save refuses says so instead of looking done.
    @Test func anOldControlNeverEditsANewerPlan() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let shown = try #require(store.voyageDraft)
        try #require(store.editVoyage(from: shown) { try $0.updateFirst { $0.fuelReserve = 2 } }.wasAccepted)
        let late = store.editVoyage(from: shown) { try $0.updateFirst { $0.maximumSpend = 50 } }
        #expect(late.refusal?.contains("changed since") == true && store.voyageDraft?.first?.maximumSpend == nil)

        let cleared = try #require(store.voyageDraft)
        try #require(store.clearVoyage().wasAccepted)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let again = try #require(store.voyageDraft)
        #expect(again.revision != cleared.revision)
        #expect(!store.editVoyage(from: cleared) { try $0.updateFirst { $0.fuelReserve = 9 } }.wasAccepted)
        #expect(!store.saveVoyage(cleared).wasAccepted && store.voyageDraft == again)

        try #require(store.editVoyage { try $0.setTiming(.at(day(14))) }.wasAccepted)
        let open = try #require(store.voyageDraft)
        try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted)
        #expect(store.state.orders.active != nil && !store.state.isTravelling)
        #expect(!store.editVoyage(from: open) { try $0.updateFirst { $0.fuelReserve = 5 } }.wasAccepted)
        let refused = try #require(store.proposeVoyage(try bid(store, ship, 1, of: machinery)))
        #expect(refused.kind == .refused && refused.options == [.keep] && refused.reason?.isEmpty == false)
        #expect(VoyageChoiceText.message(refused, store.catalog).contains("Nothing changed"))
        #expect(VoyageChoiceText.label(.keep, refused, store.catalog) == "OK")
        #expect(store.voyageDraft?.goods.contains { $0.item == machinery } == false)
    }

    // MARK: Routes with no work, replacements and signed freight

    /// A route with no work is the captain's settings. A party the delay
    /// would strand is refused, named, with nothing added; one that can
    /// board joins without changing them. A job for another port carries
    /// them to the new route.
    @Test func aRouteWithNoWorkKeepsItsSettingsWhenWorkArrives() throws {
        let store = try career()
        #expect(store.proposeVoyage(PlannerIntent(destination: vesta, burn: .economy)) == nil)
        try #require(store.editVoyage { draft in
            try draft.setTiming(.at(day(22)))
            try draft.updateFirst { $0.minimumSpotProceeds = 40; $0.fuelReserve = 2; $0.response = .flexible(days: 3) }
        }.wasAccepted)
        let late = try #require(store.voyageDraft)
        let rafi = try party(store, to: vesta, named: "Rafi Haddad")
        let shift = try #require(try dock(store).cabinConflict(rafi, boarding: nil))
        #expect(shift.contains("Rafi Haddad must board by") && shift.contains("missed shift"))
        var request = PlannerIntent(destination: vesta, burn: .economy)
        request.cabin = rafi
        let refused = try #require(store.proposeVoyage(request), "The Cabin prompt says nothing is added; nothing is")
        #expect(refused.kind == .refused && refused.reason?.hasPrefix(shift) == true && store.voyageDraft == late)

        try #require(store.editVoyage { try $0.setTiming(.at(day(14))) }.wasAccepted)
        #expect(try dock(store).cabinConflict(rafi, boarding: nil) == nil)
        #expect(store.proposeVoyage(request) == nil)
        let joined = try #require(store.voyageDraft)
        #expect(joined.timing == .at(day(14)) && joined.firstLegCabin == rafi && joined.burn == .economy)
        #expect(joined.first?.minimumSpotProceeds == 40 && joined.first?.response == .flexible(days: 3) && joined.fuelReserve == 2)
        #expect(store.voyageReview()?.blocked == false)

        try #require(store.editVoyage { try $0.updateFirst { $0.cabin = nil } }.wasAccepted)
        let other = try #require(store.forecasts.jobs.first { $0.offer.destination != vesta && $0.best != nil })
        let otherPlan = try #require(other.best)
        // The Vesta sale is the captain's work for Vesta's buyer: another
        // port asks, and the sale never moves there silently.
        let selling = try #require(store.voyageDraft)
        let asked = try #require(store.proposeVoyage(PlannerIntent(otherPlan)))
        #expect(asked.kind == .destination && store.voyageDraft == selling)
        // Said in a few lines: the kept sale, what Replace drops (the sale
        // and the captain's retry and timing), and the refused option.
        let short = VoyageChoiceText.message(asked, store.catalog)
        #expect(VoyageChoiceText.saleOnly(asked) == .addFirst && short.split(separator: "\n").count <= 6, "\(short)")
        #expect(short.contains("Your \(store.catalog.portName(vesta)) sale stays planned: all free cargo, at least \(40.credits)."))
        #expect(short.contains("Replacing the plan drops the \(store.catalog.portName(vesta)) sale") && short.contains("leaving no earlier than"))
        #expect(short.contains("Continuing to \(store.catalog.portName(other.offer.destination)) afterwards isn’t offered"), "\(short)")

        // Without a sale, settings carry over to the new port with no dialog.
        try #require(store.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = nil; $0.spareCargo = nil } }.wasAccepted)
        #expect(store.proposeVoyage(PlannerIntent(otherPlan)) == nil)
        let moved = try #require(store.voyageDraft)
        #expect(moved.ports == [other.offer.destination] && moved.first?.offer == other.offer)
        #expect(moved.timing == .at(day(14)) && moved.fuelReserve == 2 && moved.first?.response == .flexible(days: 3))
        // Only the new quote's own sale, at that buyer's floor.
        if let units = PlannerIntent(otherPlan).sale?.units, !units.keepsEverything {
            #expect(moved.first?.saleUnits == units && moved.first?.minimumSpotProceeds == store.voyageReview()?.quote.stops.first?.limits?.spotProceeds)
        } else {
            #expect(moved.first?.minimumSpotProceeds == nil)
        }
    }

    /// A bare plan that only sells, met by another port, is said in a few
    /// lines from the choice's own outcomes: both prices when the same goods
    /// can go to one buyer or the other; the kept sale when a party must
    /// fly first. Every decision stays offered.
    @Test func aSaleOnlyPlanMetByAnotherPortIsSaidInAFewLines() throws {
        let store = try career()
        let free = try #require(store.state.player.boardedShip?.freeCargo.filter { $0.value > 0 }.min { $0.key.rawValue < $1.key.rawValue })
        try #require(free.value == 1, "One unit aboard: not enough for two sales")
        let one = CargoDisposal(selling: [free.key: 1])
        #expect(store.proposeVoyage(PlannerIntent(destination: vesta)) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.sell(one, floor: 37) } }.wasAccepted)
        let planned = try #require(store.voyageDraft)
        let goods = try #require(planned.first?.saleGoods(store.catalog))
        func count(_ text: String, _ part: String) -> Int { text.components(separatedBy: part).count - 1 }

        var resale = PlannerIntent(destination: mars)
        resale.sale = .sellUnits(one)
        let swap = try #require(store.proposeVoyage(resale))
        #expect(VoyageChoiceText.saleOnly(swap) == .swap && store.voyageDraft == planned)
        guard case .plan(let replaced?, _)? = swap.outcome(.replace) else { Issue.record("Replace is offered"); return }
        let marsFloor = try #require(replaced.stops.first?.minimumSpotProceeds)
        let text = VoyageChoiceText.message(swap, store.catalog)
        let lines = text.split(separator: "\n")
        #expect((3...6).contains(lines.count), "\(text)")
        #expect(text.contains("Both buyers want the same \(goods)") && text.contains("only enough aboard for one sale"), "\(text)")
        #expect(text.contains(37.credits) && (marsFloor == 0 ? text.contains("no minimum") : text.contains("minimum to \(marsFloor.credits)")), "\(text)")
        #expect(text.contains("Nothing is sold now.") && count(text, goods) == 1)
        #expect(!text.contains("never the old buyer") && !text.contains("Replacing drops the sale of"))
        #expect(swap.options == [.keep, .replace] && Set(swap.unavailable.map(\.0)) == [.stopFirst, .stopAfter])

        var request = PlannerIntent(destination: mars)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        let add = try #require(store.proposeVoyage(request))
        #expect(VoyageChoiceText.saleOnly(add) == .addFirst && store.voyageDraft == planned)
        let added = VoyageChoiceText.message(add, store.catalog)
        #expect((3...6).contains(added.split(separator: "\n").count), "\(added)")
        #expect(added.contains("Nell Ward boards here at \(store.catalog.portName(ceres)), so \(store.catalog.portName(mars)) comes first"), "\(added)")
        #expect(added.contains("Your \(store.catalog.portName(vesta)) sale stays planned: \(goods), at least \(37.credits).") && count(added, goods) == 1)
        #expect(added.contains("Replacing the plan drops the \(store.catalog.portName(vesta)) sale"), "\(added)")
        #expect(add.options.contains(.stopFirst) && add.options.contains(.replace))
        guard case .plan(let first?, _)? = add.outcome(.stopFirst) else { Issue.record("Stop first is offered"); return }
        #expect(first.stops.map(\.port) == [mars, vesta] && first.stops[1].minimumSpotProceeds == 37)

        // A quote that also buys goods is not a pure resale.
        var trade = resale
        trade.purchase = try store.state.orderQuote(.buy, commodity: water, quantity: 1, station: ceres,
                                                    ship: try #require(store.state.player.activeShip), catalog: store.catalog)
        #expect(try #require(store.proposeVoyage(trade)).kind == .destination)
        let traded = try #require(store.proposeVoyage(trade))
        #expect(VoyageChoiceText.saleOnly(traded) == nil && !VoyageChoiceText.message(traded, store.catalog).contains("Nothing is sold now."))
        // Enough aboard for both: never "only enough for one".
        let plenty = try #require(store.state.player.boardedShip?.freeCargo.first { $0.value >= 2 }?.key, "Two free units of a good")
        let single = CargoDisposal(selling: [plenty: 1])
        try #require(store.editVoyage { try $0.updateFirst { $0.sell(single, floor: 37) } }.wasAccepted)
        var both = PlannerIntent(destination: mars)
        both.sale = .sellUnits(single)
        let twoBuyers = try #require(store.proposeVoyage(both))
        let note = VoyageChoiceText.message(twoBuyers, store.catalog)
        #expect(VoyageChoiceText.saleOnly(twoBuyers) == .swap && !note.contains("only enough") && note.contains("can’t promise them to both buyers"), "\(note)")

        // With a purchase as well, the plan isn't bare: the full message.
        try #require(store.editVoyage { try $0.updateFirst {
            $0.purchases = [PurchaseLimit(item: water, quantity: 1, unitCeiling: VoyageItinerary.maximumQuantity)]
        } }.wasAccepted)
        let full = try #require(store.proposeVoyage(resale))
        #expect(VoyageChoiceText.saleOnly(full) == nil && VoyageChoiceText.message(full, store.catalog).contains("Replacing drops"))
    }

    /// A work-free plan's sale belongs to its buyer. Choosing another port
    /// asks: Keep leaves everything; stopping first or after keeps the sale
    /// where it is; replacing drops it and the new stop starts with only
    /// the new quote's sale, never the old floor, even for the same goods.
    @Test func aSaleStaysWithItsBuyerWhenAnotherPortIsChosen() throws {
        let store = try career()
        let free = try #require(store.state.player.boardedShip?.freeCargo.filter { $0.value > 0 }.min { $0.key.rawValue < $1.key.rawValue })
        try #require(free.value == 1, "One unit aboard: not enough for two sales")
        let one = CargoDisposal(selling: [free.key: 1])
        // Floors of 0 and above, on goods aboard (no purchase).
        for floor in [0, 37] {
            try #require(store.voyageDraft == nil || store.clearVoyage().wasAccepted)
            #expect(store.proposeVoyage(PlannerIntent(destination: vesta)) == nil)
            try #require(store.editVoyage { try $0.updateFirst { $0.sell(one, floor: floor); $0.fuelReserve = 2 } }.wasAccepted)
            let planned = try #require(store.voyageDraft)
            // The same goods quoted for Mars's buyer.
            var resale = PlannerIntent(destination: mars)
            resale.sale = .sellUnits(one)
            let choice = try #require(store.proposeVoyage(resale), "Never applied silently")
            #expect(choice.kind == .destination && store.voyageDraft == planned)
            let message = VoyageChoiceText.message(choice, store.catalog)
            #expect(message.contains("only enough aboard for one sale") && message.contains("Nothing is sold now."), "\(message)")
            #expect(message.contains(floor > 0 ? "a \(floor.credits) minimum" : "no minimum"), "\(message)")
            // Keep (or closing the dialog) leaves everything alone.
            guard case .plan(let kept?, _)? = choice.outcome(.keep) else { Issue.record("Keep is offered"); return }
            #expect(kept == planned.itinerary)
            // Adding Mars can't sell those same goods before Vesta's buyer.
            #expect(choice.unavailable.first { $0.0 == .stopFirst }?.1.contains("would take them from the sale of") == true)
            // A chart pick (no sale) inserts Mars and keeps the Vesta sale at Vesta.
            let insert = try #require(store.proposeVoyage(PlannerIntent(destination: mars)))
            guard case .plan(let inserted?, _)? = insert.outcome(.stopFirst) else { Issue.record("Stop first is offered"); return }
            #expect(inserted.stops.map(\.port) == [mars, vesta] && inserted.stops[0].minimumSpotProceeds == nil)
            #expect(inserted.stops[1].saleUnits == one && inserted.stops[1].minimumSpotProceeds == floor)
            // Replacing: Mars sells only the quote's units at Mars's own floor; reserve kept.
            guard case .plan(let replaced?, let removes)? = choice.outcome(.replace) else { Issue.record("Replace is offered"); return }
            #expect(replaced.stops.map(\.port) == [mars] && replaced.stops[0].saleUnits == one)
            #expect(replaced.stops[0].fuelReserve == 2)
            #expect(removes.contains { $0.contains("the sale of") && $0.contains(store.catalog.portName(vesta)) }, "\(removes)")
            // A chart pick names no sale: replacing leaves Mars with none.
            guard case .plan(let bare?, _)? = insert.outcome(.replace) else { Issue.record("Replace is offered"); return }
            #expect(bare.stops[0].minimumSpotProceeds == nil && bare.stops[0].saleUnits == nil)
            // Replacing with the quote: Mars's own floor from today's quote.
            #expect(store.resolveVoyage(choice, .replace) == .done)
            let marsStop = try #require(store.voyageDraft?.first)
            let marsFloor = try #require(store.voyageReview()?.quote.stops.first?.limits?.spotProceeds)
            #expect(marsStop.port == mars && marsStop.saleUnits == one)
            #expect(marsStop.minimumSpotProceeds == marsFloor && marsFloor != floor, "Mars's own floor, not Vesta's \(floor)")
        }
        // A resale of other goods doesn't overlap: Mars can be added first
        // with its own sale while Vesta keeps its sale.
        try #require(store.clearVoyage().wasAccepted)
        #expect(store.proposeVoyage(PlannerIntent(destination: vesta)) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.sell(one, floor: 3) } }.wasAccepted)
        let otherGood = try #require(store.state.player.boardedShip?.freeCargo.first { $0.key != free.key && $0.value > 0 }?.key,
                                     "A second free good aboard")
        var different = PlannerIntent(destination: mars)
        different.sale = .sellUnits(CargoDisposal(selling: [otherGood: 1]))
        let apart = try #require(store.proposeVoyage(different))
        #expect(VoyageChoiceText.message(apart, store.catalog).contains("keeps it where it is"))
        guard case .plan(let added?, _)? = apart.outcome(.stopFirst) else { Issue.record("Stop first is offered"); return }
        #expect(added.stops.map(\.port) == [mars, vesta] && added.stops[0].saleUnits == CargoDisposal(selling: [otherGood: 1]))
        #expect(added.stops[1].saleUnits == one && added.stops[1].minimumSpotProceeds == 3)

        // With a bought quantity for that sale: the same, never inherited.
        try #require(store.clearVoyage().wasAccepted)
        #expect(store.proposeVoyage(PlannerIntent(destination: vesta)) == nil)
        let two = CargoDisposal(selling: [water: 2])
        try #require(store.editVoyage { try $0.updateFirst {
            $0.purchases = [PurchaseLimit(item: water, quantity: 2, unitCeiling: VoyageItinerary.maximumQuantity)]
            $0.sell(two, floor: 11)
        } }.wasAccepted)
        let paid = try #require(store.voyageDraft)
        // A Market buy of the same 2 water for Mars's buyer.
        let ship = try #require(store.state.player.activeShip)
        var same = PlannerIntent(destination: mars)
        same.purchase = try store.state.orderQuote(.buy, commodity: water, quantity: 2, station: ceres, ship: ship, catalog: store.catalog)
        same.sale = .sellUnits(two)
        let choice = try #require(store.proposeVoyage(same))
        #expect(choice.kind == .destination && store.voyageDraft == paid)
        guard case .plan(let replaced?, let removes)? = choice.outcome(.replace) else { Issue.record("Replace is offered"); return }
        #expect(replaced.stops.map(\.port) == [mars] && replaced.stops[0].saleUnits == two)
        #expect(replaced.stops[0].purchases.map(\.quantity) == [2])
        #expect(removes.contains { $0.contains("the sale of") && $0.contains(store.catalog.portName(vesta)) }, "\(removes)")
        // Neither added stop may sell Vesta's water first or after it.
        #expect(choice.unavailable.first { $0.0 == .stopFirst }?.1.contains("would take them from the sale of") == true)
        #expect(choice.unavailable.first { $0.0 == .stopAfter }?.1.contains("An earlier stop sells cargo first") == true)
        #expect(store.resolveVoyage(choice, .keep) == .done && store.voyageDraft == paid, "Keep leaves everything")
        #expect(store.resolveVoyage(choice, .replace) == .done)
        let bought = try #require(store.voyageDraft?.first)
        #expect(bought.port == mars && bought.saleUnits == two)
        let boughtFloor = try #require(store.voyageReview()?.quote.stops.first?.limits?.spotProceeds)
        #expect(bought.minimumSpotProceeds == boughtFloor && boughtFloor != 11, "Mars's own floor")

        // A sale-only plan left at another port is not replaced silently.
        try #require(store.editVoyage { try $0.updateFirst { $0.purchases = [] ; $0.sell(one, floor: 5) } }.wasAccepted)
        let left = try #require(store.voyageDraft)
        let rafi = try party(store, to: vesta, named: "Rafi Haddad")
        try #require(store.send(.carryPassengers(rafi, burn: .express, maximumFuelCost: 10_000, ship: ship)).wasAccepted)
        try #require(store.send(.advanceTime(to: try #require(store.state.activeJourney).arrivesAt)).wasAccepted)
        let stale = try #require(store.proposeVoyage(PlannerIntent(destination: ceres)), "The Mars sale isn't dropped silently")
        #expect(stale.kind == .stale && store.voyageDraft == left)
    }

    /// Stopping at Mars first moves the job off the Vesta leg, so that leg
    /// can't keep "the latest departure for its job": the change is named
    /// and the plan still flies.
    @Test func stopFirstNamesADepartureRuleItsJobLeft() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { try $0.setTiming(.latest) }.wasAccepted)
        var request = PlannerIntent(destination: mars)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        let choice = try #require(store.proposeVoyage(request))
        guard case .plan(_, let removes)? = choice.outcome(.stopFirst) else { Issue.record("Stop first is offered"); return }
        #expect(removes.contains { $0.contains("at the latest departure for its job: no job is signed for that leg now") })
        #expect(store.resolveVoyage(choice, .stopFirst) == .done)
        let next = try #require(store.voyageDraft)
        #expect(next.ports == [mars, vesta] && next.stops[1].departure == nil && next.first?.through == [job.offer])
        #expect(store.voyageReview()?.blocked == false && refusal(store, .approve(legs: 2)) == nil)
    }

    /// Seconds passing between showing and pressing never block a route
    /// whose later legs follow the first one's landing.
    @Test func aWholeRouteApprovalSurvivesTheClockTicking() throws {
        let clock = TestUptime()
        let store = try career(clock: clock)
        _ = try gatePlan(store)
        let shown = try authorize(store, .approve(legs: 2))
        #expect(shown.legs[1].scheduled == nil && shown.legs[1].arrival == nil, "The Vesta leg moves with the clock")
        clock.seconds += 3
        try #require(store.approvePlan(shown).wasAccepted)
        #expect(store.state.orders.active != nil)
    }

    /// A job's load never shrinks a larger buy the captain planned; a bid
    /// with no job sets the quantity it names, never below the jobs' need.
    @Test func aJobJoiningKeepsALargerPlannedBuy() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        #expect(store.proposeVoyage(try bid(store, ship, 4)) == nil)
        let job = try coolant(store)
        var draft = try #require(store.voyageDraft)
        let four = try #require(try bid(store, ship, 4).purchase), two = try #require(try bid(store, ship, 2).purchase)
        try draft.plan(four, for: job.offer, held: [water: 4])
        #expect(draft.goods.map(\.quantity) == [4], "The job needs 2 after 4 aboard; the captain's 4 stays")
        try draft.plan(two, for: nil, held: [water: 4])
        #expect(draft.goods.map(\.quantity) == [2], "A bid with no job sets its quantity")
        try draft.plan(four, for: job.offer, held: [water: 6])
        #expect(draft.goods.map(\.quantity) == [2], "A job's request never cuts the captain's buy")
        // Two jobs of one good: the hold counts once, for both.
        var twice = draft
        let second = try sibling(job.offer)
        try twice.updateFirst { $0.purchases = []; $0.offer = job.offer }
        try twice.plan(four, for: job.offer, held: [water: 4])
        #expect(twice.goods.map(\.quantity) == [2])
        try twice.plan(four, for: job.offer, held: [water: 6])
        #expect(twice.goods.map(\.quantity) == [2], "The job on the stop proposed again keeps the buy")
        // The desks place a job on the stop, then plan its goods.
        try twice.updateFirst { $0.through = [second] }
        try twice.plan(four, for: second, held: [water: 4])
        #expect(twice.goods.map(\.quantity) == [8], "6 + 6 water less the 4 aboard, never 4 counted twice")
        try twice.plan(four, for: second, held: [water: 4])
        #expect(twice.goods.map(\.quantity) == [8], "The same job again adds nothing")
        try twice.plan(two, for: nil, held: [water: 4])
        #expect(twice.goods.map(\.quantity) == [8], "A bid with no job never leaves the stop's jobs short")
        // Through the desks: the 4 planned before the job are kept.
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        #expect(store.voyageDraft?.first?.offer == job.offer && store.voyageDraft?.goods.map(\.quantity) == [4])
    }

    /// Two water jobs of 6, each covered alone by the 6 water aboard,
    /// proposed through the desks with no buy: together they need 6 more,
    /// which the Pipit's hold can't take. Joining the Vesta job to the plan
    /// is refused, by either merge, and the plan, cargo and cash stay.
    @Test func twoJobsCoveredAloneAreRefusedTogetherWhenTheTopUpCantFit() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        try #require(store.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let hull = try #require(store.state.player.boardedShip)
        #expect(hull.freeCargo[water] == 6 && store.catalog.availableVolume(on: hull) < 6)
        let relief = try job(store, "board:cabin.relief-engineer"), quiet = try job(store, "board:quiet.coolant")
        #expect(relief.job?.quantity == 6 && quiet.job?.quantity == 6 && relief.purchase == nil && quiet.purchase == nil)
        #expect(store.proposeVoyage(relief) == nil)
        #expect(store.voyageDraft?.goods.isEmpty == true, "Alone, the 6 aboard cover it")
        let cash = store.state.player.credits, cargo = store.state.player.boardedShip?.cargo
        // Vesta after Mars: added after the last stop.
        let after = try #require(store.proposeVoyage(quiet))
        let why = try #require(after.unavailable.first { $0.0 == .stopAfter }?.1)
        #expect(why.contains("don’t fit the hold together"), "\(why)")
        #expect(store.resolveVoyage(after, .keep) == .done)
        // Vesta already a later stop: the merge itself is refused.
        try #require(store.editVoyage { try $0.extend(vesta) }.wasAccepted)
        let before = try #require(store.voyageDraft)
        let merged = try #require(store.proposeVoyage(quiet))
        #expect(merged.kind == .refused && VoyageChoiceText.message(merged, store.catalog).contains("don’t fit the hold together"))
        #expect(store.voyageDraft == before, "The plan is as it was")
        #expect(store.state.player.credits == cash && store.state.player.boardedShip?.cargo == cargo, "Nothing bought or signed")
        #expect(store.state.player.boardedShip?.consignments.isEmpty == true)
    }

    /// Replacing a direct job for a party keeps the share of the buy that a
    /// job riding through still needs, and names only what goes.
    @Test func replacingTheDirectJobKeepsTheThroughJobsShareOfTheBuy() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let relief = try #require(try job(store, "board:cabin.relief-engineer").job)
        let quiet = try #require(try job(store, "board:quiet.coolant").job)
        // Room for Vesta's water and Nell's bags once the charter goes.
        try #require(store.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        let itinerary = VoyageItinerary(origin: ceres, stops: [
            ItineraryStop(port: mars, offer: relief, through: [quiet], purchases: [PurchaseLimit(item: water, quantity: 10, unitCeiling: 90)]),
            ItineraryStop(port: vesta),
        ])
        try #require(store.saveVoyage(VoyageDraft(ship: ship, itinerary: itinerary, revision: 0)).wasAccepted)
        var request = PlannerIntent(destination: mars)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        let choice = try #require(store.proposeVoyage(request))
        #expect(choice.kind == .conflict)
        guard case .plan(let next?, let removes)? = choice.outcome(.replace) else {
            Issue.record("Replace is offered: \(VoyageChoiceText.message(choice, store.catalog))")
            return
        }
        // 12 water less the 2 aboard needed 10; Vesta's job alone needs 4.
        #expect(next.stops.first?.purchases.map(\.quantity) == [4], "\(next.stops.first?.purchases ?? [])")
        #expect(next.stops.first?.purchases.first?.unitCeiling == 90)
        #expect(removes.contains { $0.contains("6 × water") }, "\(removes)")
    }

    /// The same requests' goods on the draft, where they fit: one top-up
    /// for both jobs, once, and a request with no buy still counts.
    @Test func aJobWithNoBuyStillTopsUpTheLegsGoodsOnce() throws {
        let store = try career()
        let relief = try #require(try job(store, "board:cabin.relief-engineer").job)
        let quiet = try #require(try job(store, "board:quiet.coolant").job)
        var draft = VoyageDraft(ship: try #require(store.state.player.activeShip), itinerary: VoyageItinerary(origin: ceres), revision: 0)
        try draft.itinerary.append(mars)
        try draft.itinerary.append(vesta)
        try draft.updateFirst { $0.offer = relief }
        try draft.plan(nil, for: relief, held: [water: 6])
        #expect(draft.goods.isEmpty, "The 6 aboard cover the first job")
        try draft.updateFirst { $0.through = [quiet] }
        try draft.plan(nil, for: quiet, held: [water: 6])
        #expect(draft.goods.map(\.quantity) == [6], "12 water less the 6 aboard, planned once")
        try draft.plan(nil, for: quiet, held: [water: 6])
        try draft.plan(nil, for: relief, held: [water: 6])
        #expect(draft.goods.map(\.quantity) == [6], "Again, nothing doubles")
        try draft.updateFirst { $0.purchases[0].quantity = 9 }
        try draft.plan(nil, for: quiet, held: [water: 6])
        #expect(draft.goods.map(\.quantity) == [9], "The captain's larger buy stays")
        try draft.updateFirst { $0.purchases = [] }
        try draft.plan(nil, for: quiet, held: [water: 2])
        #expect(draft.goods.map(\.quantity) == [10], "With 2 aboard the first job's need is no longer understated")
    }

    /// Orders cancelled in flight, then the landing while away: the recap
    /// counts only the free machinery as unsold and names the signed water
    /// for Vesta once.
    @Test func aCancelledFlightsRecapCountsOnlyFreeCargoAndNamesSignedFreight() throws {
        let store = try career()
        _ = try gatePlan(store)
        try #require(store.approvePlan(try authorize(store, .approve(legs: 2))).wasAccepted)
        for _ in 0..<8 where store.state.activeJourney == nil {
            if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
            try #require(store.send(.advanceTime(to: GameTime(elapsedSeconds: store.state.currentTime.elapsedSeconds + 600))).wasAccepted)
        }
        let flight = try #require(store.state.activeJourney)
        #expect(flight.destination == mars)
        try #require(store.send(.cancelOrders).wasAccepted)
        let saved = store.state
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        let seconds = store.state.currentTime.elapsedSeconds - saved.currentTime.elapsedSeconds
        let detail = ReturnReport(state: store.state, catalog: store.catalog, report: store.lastReport,
                                  projects: [], expansion: nil, yards: nil)
        guard case .offlineProgress(_, _, let text)? = detail.notice(since: saved, seconds: seconds, capped: false),
              let text else { Issue.record("No landing recap"); return }
        #expect(text.contains("Docked at Mars") && text.contains("1 unsold item aboard"), "\(text)")
        #expect(text.contains("Signed freight aboard: 6 × water for Vesta"), "\(text)")
        #expect(!text.contains("7 unsold"))
    }

    /// Away through the landing at Mars and on past the Vesta water's
    /// deadline: the recap says it lapsed unpaid and is the captain's cargo
    /// now, never a quiet "unsold" or still "signed".
    @Test func aThroughJobThatLapsesWhileAwayIsNamedInTheRecap() throws {
        let store = try career()
        let (job, _) = try gatePlan(store)
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        let flight = try #require(store.state.activeJourney)
        let saved = store.state
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
        try #require(store.send(.advanceTime(to: GameTime(elapsedSeconds: job.dueAt.elapsedSeconds + 86_400))).wasAccepted)
        #expect(store.state.consignmentOutcomes.contains { $0.kind == .lapsed })
        let seconds = store.state.currentTime.elapsedSeconds - saved.currentTime.elapsedSeconds
        let detail = ReturnReport(state: store.state, catalog: store.catalog, report: store.lastReport,
                                  projects: [], expansion: nil, yards: nil)
        guard case .offlineProgress(_, _, let text)? = detail.notice(since: saved, seconds: seconds, capped: false),
              let text else { Issue.record("No landing recap"); return }
        #expect(text.contains("\(job.lane.name) missed the deadline, unpaid. Its goods are your own cargo now."), "\(text)")
        #expect(!text.contains("Signed freight aboard"), "\(text)")
    }

    /// The desk's request for a posted job with nothing to buy: the job
    /// alone is covered by the hold.
    private func job(_ store: GameStore, _ prefix: String) throws -> PlannerIntent {
        let offer = try #require(store.state.board.offers.first { $0.id.hasPrefix(prefix) })
        return PlannerIntent(destination: offer.destination, burn: .express, job: offer)
    }

    /// A wait at the berth that outlasts a party's shift refuses the party,
    /// named, the same as a set delay.
    @Test func aBerthWaitPastTheShiftRefusesTheParty() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.waitSeconds = 30 * CoreLoopCommandHandler.gameDaySeconds } }.wasAccepted)
        let waiting = try #require(store.voyageDraft)
        let departs = try #require(store.voyageReview()?.quote.stops.first?.leg?.departure)
        #expect(departs > day(19), "The wait holds the ship past Rafi's shift")
        var request = PlannerIntent(destination: vesta, burn: waiting.burn)
        request.cabin = try party(store, to: vesta, named: "Rafi Haddad")
        let refused = try #require(store.proposeVoyage(request))
        #expect(refused.kind == .refused && refused.reason?.contains("missed shift") == true && store.voyageDraft == waiting)
        #expect(try dock(store).cabinConflict(try #require(request.cabin), boarding: nil)?.contains("missed shift") == true)
    }

    /// A job riding through to a later stop never shrinks the buy the
    /// captain planned on the first leg.
    @Test func aThroughJobKeepsTheCaptainsLargerBuy() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        // Room for the captain's buy: sell the machinery first.
        try #require(store.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        let itinerary = VoyageItinerary(origin: ceres, stops: [
            ItineraryStop(port: mars, purchases: [PurchaseLimit(item: water, quantity: 6, unitCeiling: 90)]),
            ItineraryStop(port: vesta),
        ])
        try #require(store.saveVoyage(VoyageDraft(ship: ship, itinerary: itinerary, revision: 0)).wasAccepted)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let draft = try #require(store.voyageDraft)
        #expect(draft.first?.through == [job.offer])
        #expect(draft.goods == [PurchaseLimit(item: water, quantity: 6, unitCeiling: 90)], "The job needs 4; the captain's 6 at 90 stays")
    }

    /// Replacing a plan names the timing it drops and keeps the reserve
    /// and spending cap.
    @Test func replacingAPlanNamesItsTimingAndKeepsReserveAndCap() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { draft in
            try draft.setTiming(.latest)
            try draft.updateFirst { $0.fuelReserve = 2; $0.maximumSpend = 400 }
        }.wasAccepted)
        var request = PlannerIntent(destination: mars)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        let choice = try #require(store.proposeVoyage(request))
        guard case .plan(_, let drops)? = choice.outcome(.replace) else { Issue.record("Replace is offered"); return }
        #expect(drops.contains { $0.hasPrefix("Gauge House · Cooling loop (6 × water, signs at") })
        #expect(drops.contains { $0.contains("at the latest departure for its job") })
        #expect(!drops.contains { $0.contains("spending cap") || $0.contains("fuel reserve") })
        #expect(store.resolveVoyage(choice, .replace) == .done)
        let replaced = try #require(store.voyageDraft)
        #expect(replaced.ports == [mars] && replaced.timing == .now && replaced.fuelReserve == 2 && replaced.first?.maximumSpend == 400)
    }

    /// Water signed for Vesta at the Mars layover protects Vesta. A chart
    /// pick asks; a detour that keeps the deadline is offered; replacing
    /// names the signed freight it would no longer deliver.
    @Test func signedFreightProtectsItsDestination() throws {
        let store = try career()
        _ = try gatePlan(store)
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        try land(store)
        let layover = try #require(store.voyageDraft)
        #expect(layover.ports == [vesta] && !layover.hasWork)
        let choice = try #require(store.proposeVoyage(PlannerIntent(destination: earth)))
        #expect(choice.kind == .destination && choice.options.contains(.stopFirst) && store.voyageDraft == layover)
        guard case .plan(_, let drops)? = choice.outcome(.replace) else { Issue.record("Replace is offered"); return }
        #expect(drops.contains { $0.hasPrefix("Skips \(store.catalog.portName(vesta)). Signed Gauge House · Cooling loop (6 × water") && $0.contains("remains due there by") })
        let message = VoyageChoiceText.message(choice, store.catalog)
        #expect(message.contains("Replacing skips \(store.catalog.portName(vesta)). Signed Gauge House"), "\(message)")
        #expect(!message.contains("drops signed") && !message.contains("no longer delivered"))
        // The signed sentence is never counted as an item the button drops.
        let dropped = drops.filter { !VoyageChoiceText.isSignedNote($0) }.count
        let label = VoyageChoiceText.label(.replace, choice, store.catalog)
        #expect(dropped == 0 ? label == "Replace the plan" : label.hasSuffix(dropped == 1 ? "drop 1 item" : "drop \(dropped) items"), "\(label)")
    }

    /// Mars layover with water signed for Vesta. Next loads name the signed
    /// job and the real spare sale for a Vesta option, never only a spot
    /// estimate; an option that bypasses Vesta says the water stays due
    /// there. Choosing a Vesta option that flies or sells differently asks,
    /// and taking it flies exactly the chosen burn and sale.
    @Test func nextLoadsAtALayoverNameSignedFreightAndHonorTheChosenBurn() throws {
        let store = try career()
        let (job, _) = try gatePlan(store)
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        try land(store)
        // The arrival sale at Mars never says the Vesta water has cleared.
        let arrival = try #require(store.forecasts.arrival)
        let help = ArrivalBrief.sellHelp(arrival, store.catalog)
        #expect(help.contains("\(job.lane.name) for \(store.catalog.portName(vesta))") && help.contains("stays protected aboard"), "\(help)")
        #expect(!help.contains("cleared"))
        let ship = try #require(store.state.player.activeShip)
        let options = TradePriority.allCases.flatMap { store.forecasts.advice.shortlist($0, immediate: false, sell: false) }
        try #require(!options.isEmpty)
        for option in options {
            let work = NextLoadWork(option.plan, state: store.state, ship: ship, catalog: store.catalog)
            if option.plan.destination == vesta {
                #expect(work.delivers?.hasPrefix("Delivers signed \(job.lane.name)") == true, "\(work)")
                #expect(work.kind != "Spot estimate" && work.skips == nil)
                if let sells = work.sells { #expect(sells.contains("signed freight is never sold") || sells == "Sells no spare cargo there.") }
            } else {
                #expect(work.delivers == nil)
                #expect(work.skips?.contains("still due at \(store.catalog.portName(vesta))") == true, "\(work)")
            }
        }
        let planned = try #require(store.voyageDraft)
        // The QA case: Vesta on Economy selling the spare machinery, while
        // the plan flies Express.
        let detour = try #require(options.first { $0.plan.destination == vesta && $0.plan.offer == nil && $0.plan.cabin == nil
                && $0.plan.purchases.isEmpty && $0.plan.forecast.quote.burnProfile != planned.first?.burn })
        do {
            let choice = try #require(store.proposeVoyage(PlannerIntent(detour.plan)))
            #expect(choice.kind == .suggestion && store.voyageDraft == planned, "Never applied or dropped silently")
            #expect(VoyageChoiceText.message(choice, store.catalog).contains("is delivered on time either way"))
            // The key only plans: the burn and a sale, never a launch or a
            // sale now; the card names the planned sale and its floor.
            let catalog = store.catalog
            let brief = VoyageChoiceText.brief(choice, catalog)
            let take = try #require(brief.options.first { $0.option == .adoptSuggestion })
            let burn = detour.plan.forecast.quote.burnProfile.rawValue.capitalized
            #expect(take.label.hasPrefix("Plan \(catalog.portName(vesta)) on \(burn)"), "\(take.label)")
            #expect(!take.label.hasPrefix("Fly") && !take.label.contains("sell"), "\(take.label)")
            #expect(brief.closing.contains(VoyageChoiceText.editsOnly) && VoyageChoiceText.planReading.hasPrefix("Plan edit"))
            guard case .plan(let next, _)? = choice.outcome(.adoptSuggestion), let stop = next?.stops.first else {
                Issue.record("The suggestion is offered"); return
            }
            if case .sellUnits(let units)? = choice.request.sale {
                let goods = units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
                #expect(take.label == "Plan \(catalog.portName(vesta)) on \(burn) · sale of \(goods)", "\(take.label)")
                let floor = try #require(stop.minimumSpotProceeds)
                let facts = take.route.stops.indices.flatMap { take.route.facts(at: $0) }.map { VoyageChoiceText.fact($0, catalog) }
                #expect(facts.contains("Planned sale · \(goods) · " + (floor > 0 ? "at least \(floor.credits)" : "no minimum")), "\(facts)")
                #expect(!facts.contains { $0.hasPrefix("Sells ") })
                #expect(VoyageChoiceText.help(take, catalog).hasSuffix(" " + VoyageChoiceText.saleRuns))
                #expect(brief.request == "Sale of \(goods) at \(catalog.portName(vesta))", "\(String(describing: brief.request))")
                // The lead names both as plans, the sale as planned.
                let lead = brief.lead.joined(separator: " ")
                let mine = try #require(planned.first?.burn).rawValue.capitalized
                #expect(lead.hasPrefix("Current plan · \(catalog.portName(vesta)) on \(mine) · "), "\(lead)")
                #expect(lead.contains("Suggested plan · \(catalog.portName(vesta)) on \(burn) · planned sale of \(goods)."), "\(lead)")
                #expect(!lead.contains("This suggestion flies") && !lead.contains(" sells "), "\(lead)")
                #expect(brief.closing.hasSuffix(VoyageChoiceText.editsOnly + " " + VoyageChoiceText.saleRuns), "\(brief.closing)")
            } else {
                Issue.record("The Vesta suggestion names its spare units: \(String(describing: choice.request.sale))")
            }
            // Taking it edits the plan only: still docked, nothing sold,
            // spent or signed.
            let cash = store.state.player.credits
            let free = store.state.player.ownedShips[ship]?.freeCargo
            let signed = store.state.player.ownedShips[ship]?.consignments
            let berth = store.state.player.currentStation
            #expect(store.resolveVoyage(choice, .adoptSuggestion) == .done)
            #expect(store.state.activeJourney == nil && !store.state.isTravelling && store.state.player.currentStation == berth)
            #expect(store.state.player.credits == cash && store.state.player.ownedShips[ship]?.freeCargo == free)
            #expect(store.state.player.ownedShips[ship]?.consignments == signed)
            #expect(store.voyageDraft?.first?.burn == detour.plan.forecast.quote.burnProfile)
            #expect(store.voyageDraft?.first?.saleUnits == detour.plan.spareCargo.units, "The chosen sale is the one flown")
            #expect(store.voyageDraft?.ports == planned.ports)
        }
    }

    /// Signed freight late on both burns is named as late either way, from
    /// each plan's own quoted delivery, never "on time" for lack of a change.
    @Test func aSuggestionNamesSignedFreightLateEitherWay() throws {
        let store = try career()
        let (job, _) = try gatePlan(store)
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        try land(store)
        let signed = try #require(store.state.player.boardedShip?.consignments.first { $0.destination == vesta })
        #expect(signed.offer.id == job.id)
        // Under four days before it is due: no burn reaches Vesta in time.
        try #require(store.send(.advanceTime(to: signed.dueAt.addingDays(-3))).wasAccepted)
        let planned = try #require(store.voyageDraft)
        let burn: BurnProfile = planned.first?.burn == .express ? .economy : .express
        var request = PlannerIntent(destination: vesta, burn: burn)
        request.sale = .sellUnits(CargoDisposal(selling: [machinery: 1]))
        let choice = try #require(store.proposeVoyage(request))
        let message = VoyageChoiceText.message(choice, store.catalog)
        #expect(choice.kind == .suggestion && store.voyageDraft == planned)
        #expect(message.contains("\(job.lane.name)") && message.contains("arrives late either way"), "\(message)")
        #expect(!message.contains("on time"), "\(message)")
    }

    /// Next loads with every option behind a wait say how long the nearest
    /// wait is and how many choices it opens; scheduling stays opt-in.
    @Test func aWaitNoteNamesTheNearestWaitAndTheChoicesItOpens() throws {
        let store = try career()
        // What the Ledger ranks, else every affordable load from here.
        let ranked = TradePriority.allCases.flatMap { store.forecasts.advice.ranked($0) }.map(\.plan).filter { $0.waitSeconds > 0 }
        let waiting = ranked.isEmpty ? store.forecasts.advice.keeping.candidates.filter { $0.waitSeconds > 0 } : ranked
        try #require(!waiting.isEmpty, "Some departure from Ceres waits for a window")
        let now = NextLoads.waitNote(waiting, leavingNow: true)
        let later = NextLoads.waitNote(waiting, leavingNow: false)
        // A forecast's net names the load's own sale, never the whole hold.
        for spare in [SpareCargoDisposition.keep, .sell, .sellUnits(CargoDisposal(selling: [water: 1]))] {
            #expect(!StarlinerView.netNote(spare).localizedCaseInsensitiveContains("whole hold"))
        }
        let span = GameTimeText.interval(try #require(waiting.map(\.waitSeconds).min()))
        #expect(now.contains("Waiting \(span)") && now.contains("Nothing is scheduled unless you choose one."))
        #expect(later.contains("at least \(span)"))
        #expect(now.contains(waiting.count == 1 ? "1 choice" : "\(waiting.count) choices"))
        #expect(NextLoads.waitNote([], leavingNow: true) == "The next feasible load requires a wait.")
    }

    /// Mixed advice is on: a job + party + quoted sale from the shortlist
    /// is planned as one stop with exactly that work and sale, and the
    /// approval carries the same units.
    @Test func aMixedRecommendationKeepsItsJobPartyAndExactSale() throws {
        #expect(TradingForecasts.mixedAdvice)
        // Spare water bought at Ceres rides with a job and a party.
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        try #require(store.send(.buy(commodity: water, quantity: 3, station: ceres, ship: ship)).wasAccepted)
        // The shortlist leads with keeping the spare (it nets more here);
        // the selling variant is a ranked Next-loads choice.
        let mixes = TradePriority.allCases.flatMap { store.forecasts.advice.shortlist($0, sell: false) }
            + TradePriority.allCases.flatMap { store.forecasts.advice.ranked($0) }
        #expect(mixes.contains { $0.work == .mixed && $0.plan.spareCargo == .keep }, "The kept variant is offered too")
        let mixed = try #require(mixes.first { $0.work == .mixed && $0.plan.spareCargo != .keep && !$0.plan.plannedSale.keepsEverything },
                                 "A job-and-party crossing that sells spare cargo is offered")
        let plan = mixed.plan
        // "Sell" in a quote is the units it sold, never every free unit.
        let request = PlannerIntent(plan)
        #expect(request.sale == .sellUnits(plan.plannedSale))
        // Free water is aboard too; a quote that sells only part never sells it.
        let free = try #require(store.state.player.boardedShip?.freeCargo)
        #expect(free.contains { $0.value > plan.plannedSale[$0.key] }, "More is aboard than the quote sells")
        #expect(store.proposeVoyage(request) == nil)
        let stop = try #require(store.voyageDraft?.first)
        #expect(stop.offer?.id == plan.offer?.id && stop.cabin?.partyIDs == plan.cabin?.partyIDs)
        #expect(stop.saleUnits == plan.plannedSale && stop.minimumSpotProceeds != nil, "\(stop.disposition)")
        let approval = try authorize(store, .approve(legs: 1))
        let leg = try #require(approval.legs.first)
        #expect(leg.offers.map(\.id) == [plan.offer?.id].compactMap { $0 } && leg.cabin?.partyIDs == plan.cabin?.partyIDs)
        #expect(leg.floor != nil && leg.sale == plan.plannedSale.units)
    }

    /// A quoted resale for a port the plan reaches later goes to that stop,
    /// exactly, floored at the plan's own quote there. A different sale the
    /// captain set on that stop stays until they choose otherwise.
    @Test func aQuotedSaleAtALaterStopIsAppliedExactlyOrAsked() throws {
        let store = try career()
        let free = try #require(store.state.player.boardedShip?.freeCargo.filter { $0.value >= 2 }.min { $0.key.rawValue < $1.key.rawValue },
                                "A good with two free units, so a different sale can be set")
        let one = CargoDisposal(selling: [free.key: 1])
        #expect(store.proposeVoyage(PlannerIntent(destination: mars)) == nil)
        try #require(store.editVoyage { try $0.itinerary.append(vesta, burn: .economy) }.wasAccepted)
        var request = PlannerIntent(destination: vesta)
        request.sale = .sellUnits(one)
        // While Mars sells every free unit first, the quote can't promise
        // these goods at Vesta: it asks, and the plan stays as it is.
        let mars1 = try #require(store.voyageDraft?.first?.key)
        try #require(store.editVoyage { try $0.update(mars1) { $0.sell(nil, floor: 1) } }.wasAccepted)
        let sellingFirst = try #require(store.voyageDraft)
        let first = try #require(store.proposeVoyage(request))
        #expect(first.kind == .laterStop && first.reason?.contains("an earlier stop sells cargo first") == true)
        #expect(store.voyageDraft == sellingFirst)
        try #require(store.editVoyage { try $0.update(mars1) { $0.keepCargo() } }.wasAccepted)
        #expect(store.proposeVoyage(request) == nil)
        let later = try #require(store.voyageDraft?.stops.last)
        #expect(later.port == vesta && later.saleUnits == one && later.minimumSpotProceeds != nil)
        #expect(store.voyageDraft?.first?.minimumSpotProceeds == nil, "The first stop keeps all")
        // The captain's own different sale there is kept: they choose.
        let two = CargoDisposal(selling: [free.key: 2])
        try #require(store.editVoyage { try $0.update(later.key) { $0.sell(two, floor: 5) } }.wasAccepted)
        let set = try #require(store.voyageDraft)
        let asked = try #require(store.proposeVoyage(request))
        #expect(asked.kind == .laterStop && asked.reason?.contains("your own sale") == true && store.voyageDraft == set)
        // Edit-only keys say they plan, never that the ship flies now.
        #expect(VoyageChoiceText.label(.flyFirst, asked, store.catalog) == "Plan \(store.catalog.portName(vesta)) as the next stop")
        #expect(VoyageChoiceText.label(.adoptBurn, asked, store.catalog)
                == "Add it and switch from \(asked.current.burn.rawValue.capitalized) to \(asked.request.burn.rawValue.capitalized)")
        // Keep leaves the plan; replacing takes the quote's exact sale.
        guard case .plan(let kept, _)? = asked.outcome(.keep), case .plan(let replaced, _)? = asked.outcome(.replace) else {
            Issue.record("Keep and Replace are offered")
            return
        }
        #expect(kept == set.itinerary)
        #expect(replaced?.stops.map(\.port) == [vesta] && replaced?.stops.first?.saleUnits == one)
        // Stop after: a new last stop takes the quoted sale exactly.
        var after = PlannerIntent(destination: earth)
        after.sale = .sellUnits(one)
        // While Vesta sells first, the resale can't be promised after it.
        let blocked = try #require(store.proposeVoyage(after))
        #expect(blocked.unavailable.first { $0.0 == .stopAfter }?.1.contains("An earlier stop sells cargo first") == true)
        try #require(store.editVoyage { try $0.update(later.key) { $0.keepCargo() } }.wasAccepted)
        let kept2 = try #require(store.voyageDraft)
        let choice = try #require(store.proposeVoyage(after), "Another port asks where it goes")
        guard case .plan(let planned, _)? = choice.outcome(.stopAfter), let added = planned else {
            Issue.record("Stop after is offered: \(choice.kind)")
            return
        }
        let last = try #require(added.stops.last)
        #expect(last.port == earth && last.saleUnits == one && last.minimumSpotProceeds != nil)
        #expect(added.stops.dropLast().map(\.disposition) == kept2.stops.map(\.disposition), "Earlier stops stay as set")
    }

    /// The requote confirmation saves only what the captain reviewed: a
    /// plan saved since in another window refuses it, unchanged; a fresh
    /// review takes the one posting and keeps the stop's sale and edits.
    @Test func aStaleRequoteConfirmationIsRefusedWithoutOverwriting() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = 250; $0.response = .flexible(days: 1) } }.wasAccepted)
        try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted)
        try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(3))).wasAccepted)
        let reviewed = try #require(store.stoppedPlan())
        let key = try #require(reviewed.itinerary.stops.first?.key)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job.offer)) as? [String: Any])
        var lane = try #require(object["lane"] as? [String: Any])
        lane["payment"] = (lane["payment"] as? Int ?? 0) - 114
        object["lane"] = lane
        if let base = object["basePayment"] as? Int { object["basePayment"] = base - 114 }
        let repost = try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: object))
        let requote = StoppedPlan.Requote(stop: 0, key: key, old: job.offer, new: repost)
        // Another window raises the reserve after this review was read.
        try #require(store.editVoyage { try $0.updateFirst { $0.fuelReserve += 1 } }.wasAccepted)
        let edited = try #require(store.voyageDraft)
        #expect(store.takeRequote(requote, in: reviewed).wasAccepted == false)
        #expect(store.voyageDraft == edited, "Nothing overwritten")
        let fresh = try #require(store.stoppedPlan())
        #expect(store.takeRequote(requote, in: fresh).wasAccepted)
        let taken = try #require(store.voyageDraft?.first)
        #expect(taken.offer == repost && taken.minimumSpotProceeds == 250 && taken.fuelReserve == edited.first?.fuelReserve)
        #expect(taken.purchases == edited.first?.purchases && taken.response == edited.first?.response)
        // Ledger is opened on the arrival from any desk; nothing is sold.
        let navigation = GameNavigation()
        navigation.plan()
        navigation.openArrival()
        // The Ledger turns to its Arrival page even when it was open on another.
        #expect(navigation.tab == .ledger && navigation.surface == .port && navigation.showArrival)
    }

    /// The same job re-posted with a lower payment (#6 not needed: the
    /// posted payment is changed here). Choosing it from Jobs names only
    /// the terms that changed and swaps the posting on its own stop: the
    /// party and every other stop stay, and nothing is replaced.
    @Test func aRepostedJobComparesItsTermsAndKeepsThePartyAndSignedFreight() throws {
        let store = try career()
        let (job, nell) = try gatePlan(store)
        let plan = try #require(store.voyageDraft)
        let index = try #require(plan.stops.firstIndex { $0.offer?.id == job.id || $0.through.contains { $0.id == job.id } })
        // The plan carries an older posting of the same job that paid 114 more.
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        var lane = try #require(object["lane"] as? [String: Any])
        lane["payment"] = (lane["payment"] as? Int ?? 0) + 114
        object["lane"] = lane
        if let base = object["basePayment"] as? Int { object["basePayment"] = base + 114 }
        for date in ["postedAt", "acceptUntil", "dueAt", "earlyBy", "priorityBy"] {
            var time = try #require(object[date] as? [String: Any], "\(object.keys)")
            time["elapsedSeconds"] = (time["elapsedSeconds"] as? Int ?? 0) - 60
            object[date] = time
        }
        let older = try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(older.id != job.id && older.lane.payment == job.lane.payment + 114)
        let key = plan.stops[index].key
        let swap: (inout ItineraryStop) -> Void = { stop in
            if stop.offer?.id == job.id { stop.offer = older }
            stop.through = stop.through.map { $0.id == job.id ? older : $0 }
        }
        let saved = store.editVoyage { try $0.update(key, swap) }
        try #require(saved.wasAccepted)
        let carried = try #require(store.voyageDraft)
        let choice = try #require(store.proposeVoyage(PlannerIntent(try coolant(store).plan)))
        #expect(choice.kind == .newTerms, "\(choice.kind) \(choice.outcomes.map { "\($0.0): \($0.1)" }) \(VoyageChoiceText.message(choice, store.catalog))")
        #expect(choice.options == [.keep, .useNewTerms] && store.voyageDraft == carried, "\(choice.unavailable)")
        let message = VoyageChoiceText.message(choice, store.catalog)
        #expect(message.contains("on stop \(index + 1) was re-posted"), "\(message)")
        #expect(message.contains("Pays \(older.lane.payment.credits) → \(job.lane.payment.credits) on time"))
        #expect(message.contains(nell.parties[0].lead.name) && !message.contains("Replacing") && !message.contains("drops"))
        #expect(VoyageChoiceText.label(.useNewTerms, choice, store.catalog) == "Use the new terms")
        #expect(VoyageChoiceText.label(.keep, choice, store.catalog) == "Keep the planned terms")
        #expect(store.resolveVoyage(choice, .useNewTerms) == .done)
        let taken = try #require(store.voyageDraft)
        #expect(taken.ports == carried.ports && taken.cabins == carried.cabins)
        #expect(taken.stops[index].offer?.id == job.id || taken.stops[index].through.contains { $0.id == job.id })
        #expect(!taken.jobs.contains { $0.id == older.id })
        for (a, b) in zip(taken.stops, carried.stops) {
            #expect(a.purchases == b.purchases && a.maximumSpend == b.maximumSpend && a.cabin == b.cabin && a.spareCargo == b.spareCargo)
        }
    }

    /// A stop that can't fly is named with its number and port, once; the
    /// stops after it say which stop they wait on. Shorter approvals work.
    @Test func aStopsProblemNamesTheStopAndPort() throws {
        let store = try career()
        _ = try gatePlan(store)
        let catalog = store.catalog
        let item = try #require(store.state.markets[vesta]?.listings.keys.sorted { $0.rawValue < $1.rawValue }.first)
        try #require(store.editVoyage { draft in
            try draft.extend(earth)
            try draft.extend(mars)
            try draft.update(draft.stops[2].key) { $0.purchases = [PurchaseLimit(item: item, quantity: 1, unitCeiling: 1)] }
        }.wasAccepted)
        let review = try #require(store.voyageReview())
        let third = try #require(review.stopIssue(2, catalog))
        #expect(third.hasPrefix("Stop 3, \(catalog.portName(earth)): "))
        #expect(review.stopIssue(3, catalog) == "Stop 4, \(catalog.portName(mars)), waits on stop 3, \(catalog.portName(earth)).")
        #expect(review.stopIssue(0, catalog) == nil && review.stopIssue(1, catalog) == nil)
        #expect(refusal(store, .approve(legs: 4)) == third && refusal(store, .approve(legs: 3)) == third)
        #expect(refusal(store, .approve(legs: 2)) == nil && refusal(store, .fly) == nil)
    }

    // MARK: Later stops and merges

    /// A later stop's work keeps the stop's limits and goods, adds the goods
    /// a through job needs, waits for a next-shift party and never puts a
    /// charter and a party in one cabin. Each change is named.
    @Test func laterStopWorkKeepsTheStopsSettingsAndNamesEveryChange() throws {
        let store = try career()
        let job = try coolant(store)
        var request = PlannerIntent(destination: mars)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        #expect(store.proposeVoyage(request) == nil)
        let tools = PurchaseLimit(item: machinery, quantity: 1, unitCeiling: 70)
        try #require(store.editVoyage { draft in
            try draft.extend(ceres)
            try draft.extend(vesta)
            try draft.update(draft.stops[1].key) { $0.maximumSpend = 300; $0.fuelReserve = 1; $0.purchases = [tools] }
        }.wasAccepted)
        let draft = try #require(store.voyageDraft)
        let marsKey = try #require(draft.first?.key), ceresKey = draft.stops[1].key

        // The job to Vesta signs at Ceres and rides through, with its water.
        var through = draft
        #expect(try through.assign(job.plan, to: marsKey, store.catalog).isEmpty)
        #expect(through.stop(marsKey)?.through == [job.offer] && through.stop(marsKey)?.purchases.map(\.quantity) == [4])
        #expect(through.stop(marsKey)?.burn == draft.first?.burn && through.stop(marsKey)?.cabin == draft.firstLegCabin)
        // Picking the same job again never buys its load a second time.
        #expect(try through.assign(job.plan, to: marsKey, store.catalog).isEmpty)
        #expect(try through.assign(job.plan, to: marsKey, store.catalog, held: [water: 2]).isEmpty)
        #expect(through.stop(marsKey)?.purchases.map(\.quantity) == [4] && through.stop(marsKey)?.through == [job.offer])

        // A next-shift party at the Mars call lengthens the wait there.
        let found = try #require(store.forecasts.suggestions(forLeg: 1, of: draft))
        let shift = try #require(found.work(for: 1, of: draft, state: store.state, catalog: store.catalog)
            .first { $0.cabin != nil && $0.waitSeconds > 0 })
        var waiting = draft
        let changes = try waiting.assign(shift, to: ceresKey, store.catalog)
        let stop = try #require(waiting.stop(ceresKey))
        #expect(stop.cabin == shift.cabin && stop.waitSeconds == shift.waitSeconds)
        #expect(stop.maximumSpend == 300 && stop.fuelReserve == 1 && stop.purchases == [tools])
        #expect(changes.contains { $0.hasPrefix("The ship waits") } && !changes.contains { $0.hasPrefix("Replaces") })
        // After a planned wait past the party's shift, it isn't added.
        let cabin = try #require(shift.cabin)
        var stranded = draft
        try stranded.update(ceresKey) { $0.waitSeconds = 30 * CoreLoopCommandHandler.gameDaySeconds }
        let docked = try #require(store.voyageReview()?.quote.stops.first?.arrival)
        #expect(throws: CommandRejection.self) { try stranded.assign(shift, to: ceresKey, store.catalog, docked: docked) }
        #expect(stranded.stop(ceresKey)?.cabin == nil && cabin.closesAt < GameTime(elapsedSeconds: docked.elapsedSeconds + 30 * CoreLoopCommandHandler.gameDaySeconds))
        var onTime = draft
        _ = try onTime.assign(shift, to: ceresKey, store.catalog, docked: docked)
        #expect(onTime.stop(ceresKey)?.cabin == cabin)
        // A window or latest-departure rule that leaves after the shift closes refuses it too.
        var windowed = draft
        let late = GameTime(elapsedSeconds: cabin.closesAt.elapsedSeconds + 1)
        #expect(throws: CommandRejection.self) { try windowed.assign(shift, to: ceresKey, store.catalog, docked: docked, departs: late) }

        // Jo's charter onto Nell's leg replaces her, named, never both.
        let jo = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:cabin.relief-engineer") }?.best)
        var charter = draft
        let named = try charter.assign(jo, to: marsKey, store.catalog)
        #expect(charter.stop(marsKey)?.offer == jo.offer && charter.stop(marsKey)?.cabin == nil)
        #expect(named.contains { $0.hasPrefix("Replaces Nell Ward (1 seat") && $0.contains("charters the whole cabin") })
        #expect(store.voyageDraft == draft)
    }

    /// A later stop's work is read from its dock when that leg leaves,
    /// after the planned wait there, and a pick's own wait counts on top.
    @Test func laterStopWorkIsReadWhenTheLegLeaves() throws {
        let store = try career()
        var request = PlannerIntent(destination: mars)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        #expect(store.proposeVoyage(request) == nil)
        try #require(store.editVoyage { try $0.extend(vesta) }.wasAccepted)
        let draft = try #require(store.voyageDraft)
        let landed = try #require(store.voyageReview()?.quote.stops.first?.arrival)
        let found = try #require(store.forecasts.suggestions(forLeg: 1, of: draft))
        #expect(found.asOf == store.voyageReview()?.quote.stops[1].leg?.departure && found.asOf.map { $0 >= landed } == true)
        let days5 = 5 * CoreLoopCommandHandler.gameDaySeconds
        try #require(store.editVoyage { try $0.update($0.stops[1].key) { $0.waitSeconds = days5 } }.wasAccepted)
        let waiting = try #require(store.voyageDraft)
        let later = try #require(store.forecasts.suggestions(forLeg: 1, of: waiting))
        let asOf = try #require(later.asOf)
        #expect(asOf.elapsedSeconds >= landed.elapsedSeconds + days5, "The Mars dock is read after the 5-day wait")
        // A next-shift party read then waits from that moment, in all.
        let shift = try #require(later.work(for: 1, of: waiting, state: store.state, catalog: store.catalog)
            .first(where: { $0.cabin != nil && $0.waitSeconds > 0 }), "Mars posts a next-shift party after the wait")
        var picked = waiting
        _ = try picked.assign(shift, to: waiting.stops[1].key, store.catalog, docked: landed, asOf: asOf)
        #expect(picked.stops[1].waitSeconds == asOf.elapsedSeconds - landed.elapsedSeconds + shift.waitSeconds)
    }

    /// The job's limits, ceiling and reserve stay when Rafi joins it.
    @Test func vestaPassengerJoinsThePlanWithoutLosingLimitsOrTheJob() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { draft in
            try draft.updateFirst { $0.maximumSpend = 900; $0.fuelReserve = 2; $0.purchases[0].unitCeiling = 95 }
        }.wasAccepted)
        let set = try #require(store.voyageDraft)
        var request = PlannerIntent(destination: vesta, burn: set.burn)
        request.cabin = try party(store, to: vesta, named: "Rafi Haddad")
        #expect(store.proposeVoyage(request) == nil)
        let joined = try #require(store.voyageDraft)
        #expect(joined.first?.offer == job.offer && joined.firstLegCabin == request.cabin)
        #expect(joined.first?.maximumSpend == 900 && joined.fuelReserve == 2 && joined.goods.first?.unitCeiling == 95)
        #expect(joined.burn == set.burn && joined.timing == set.timing)
    }

    /// Looking at Mars on the chart asks; looking back at Vesta changes nothing.
    @Test func lookingAtMarsThenVestaNeverWipesTheLoadedVestaJob() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let planned = try #require(store.voyageDraft)
        let mars = try #require(store.proposeVoyage(PlannerIntent(destination: mars, burn: .standard)))
        #expect(mars.kind == .destination && store.voyageDraft == planned)
        #expect(store.proposeVoyage(PlannerIntent(destination: vesta, burn: .standard)) == nil)
        #expect(store.voyageDraft == planned, "Even a different burn on the chart never rewrites the job's leg")
    }

    /// A later stop's wait and departure rule are part of what Orders approve.
    @Test func laterDeparturesAreApprovedWithTheirSettings() throws {
        let store = try career()
        let (_, nell) = try gatePlan(store)
        let vestaKey = try #require(store.voyageDraft?.stops.last?.key)
        try #require(store.editVoyage { try $0.update(vestaKey) { $0.waitSeconds = 2 * CoreLoopCommandHandler.gameDaySeconds } }.wasAccepted)
        let full = try authorize(store, .approve(legs: 2))
        let landing = try #require(store.voyageReview()?.quote.stops.first?.arrival)
        let leaves = try #require(store.voyageReview()?.quote.stops[1].leg?.departure)
        #expect(leaves >= landing.addingDays(2) && !full.legs[1].departsNow)
        #expect(full.legs[1].scheduled == nil, "It follows the first leg's landing and the wait, both in the plan's revision")
        let terms = PlanTerms(full, review: try #require(store.voyageReview()), catalog: store.catalog)
        #expect(terms.lines[1].contains("leaves ≈" + GameTimeText.stamp(leaves)))
        #expect(terms.lines[0].contains("boards \(nell.partyLabel)") && terms.lines[0].contains("Gauge House · Cooling loop pays"))
        #expect(terms.lines.count == 2 && !terms.summary.contains("Authorized") && !terms.summary.contains("≈"))
        // Fuel says what each leg buys apart from what it burns.
        for (line, leg) in zip(terms.lines, full.legs) {
            #expect(line.contains(PlanTerms.fuel(leg)) && !line.contains(" for \(leg.fuelUnits ?? -1) units"))
            if let bought = leg.fuelBought, bought > 0 {
                #expect(PlanTerms.fuel(leg).hasPrefix("fuel: buy \(bought) ≈\(leg.fuelCost.credits)"))
            }
            if let burned = leg.fuelUnits { #expect(PlanTerms.fuel(leg).contains("burns \(burned)")) }
        }
    }

    // MARK: Native views

    private func host(_ view: some View, size: CGSize) -> NSHostingView<some View> {
        let content = view.frame(width: size.width, height: size.height).foregroundStyle(PortPalette.ink)
            .background(PortPalette.instrument).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        return host
    }

    /// The smallest supported Mac window and a 4K desk. Opening any desk
    /// never edits the plan.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 3_840, height: 2_160)])
    func everyPlanDeskFitsSmallAndLargeWindows(_ size: CGSize) throws {
        let store = try career()
        _ = try gatePlan(store)
        let planned = try #require(store.voyageDraft)
        let review = try #require(store.voyageReview())
        let navigation = GameNavigation()
        navigation.reconcile(NavigationContext(store))
        navigation.plan()
        let flight = host(TransferPlannerView(store: store, navigation: navigation, returnTo: "Jobs") {}, size: size)
        #expect(flight.fittingSize.width <= size.width + 1)
        let orders = host(OrderDesk(store: store, request: .desk, close: {}), size: size)
        #expect(orders.fittingSize.width <= size.width + 1)
        let column = min(size.width / 2, 520)
        let panel = NSHostingView(rootView: VoyagePlanPanel(store: store, review: review, compact: column < 400)
            .frame(width: column).environment(\.colorScheme, .dark))
        #expect(panel.fittingSize.width <= column + 1 && panel.fittingSize.height < size.height)
        #expect(store.voyageDraft == planned)
    }

    /// A held route's card, its requote rows and the plan banner fit the
    /// smallest supported window and a 4K desk, reading one cached quote.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 1_876, height: 1_220), CGSize(width: 3_840, height: 2_160)])
    func aHeldRouteCardFitsSmallAndLargeWindows(_ size: CGSize) throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = 250; $0.response = .flexible(days: 1) } }.wasAccepted)
        try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted)
        try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(3))).wasAccepted)
        let held = try #require(store.stoppedPlan())
        let orders = host(OrderDesk(store: store, request: .desk, close: {}), size: size)
        #expect(orders.fittingSize.width <= size.width + 1)
        let column = min(size.width / 2, 520)
        let card = NSHostingView(rootView: StoppedRouteCard(store: store, held: held, headline: held.reason, openPlan: {}, setAside: {})
            .frame(width: column).environment(\.colorScheme, .dark))
        #expect(card.fittingSize.width <= column + 1 && card.fittingSize.height < size.height)
        let banner = NSHostingView(rootView: StoppedPlanBanner(held: held, catalog: store.catalog).frame(width: column))
        #expect(banner.fittingSize.width <= column + 1)
    }

    /// Six stops at the smallest window: the approve row goes compact with
    /// full words for VoiceOver, and wordy terms scroll in a bounded box.
    @Test func aSixStopRouteKeepsTheApproveRowAndTermsInTheWindow() throws {
        let store = try career()
        _ = try gatePlan(store)
        for port in [ceres, vesta, ceres, vesta] { try #require(store.editVoyage { try $0.extend(port) }.wasAccepted) }
        let count = try #require(store.voyageDraft).stops.count
        #expect(count == 6)
        #expect(PlanAuthorizeBar.prefixLabel(2, count: count, compact: true) == ("2", "2 stops"))
        #expect(PlanAuthorizeBar.prefixLabel(count, count: count, compact: true) == ("All", "Full route"))
        #expect(PlanAuthorizeBar.prefixLabel(1, count: 2, compact: false).shown == "Next leg")
        let full = try authorize(store, .approve(legs: count))
        let terms = PlanTerms(full, review: try #require(store.voyageReview()), catalog: store.catalog)
        #expect(PlanAuthorizeBar.scrolls(terms), "Six legs of terms scroll")
        for line in terms.lines where !line.contains("limit") {
            #expect(!line.contains("· ≈0 cr"), "\(line)")
        }
        // The row's own width, unwrapped: compact fits a 460 footer column;
        // the full words for six stops wouldn't.
        func rowWidth(_ count: Int) -> CGFloat {
            NSHostingView(rootView: PrefixRow(title: "Or approve as orders", count: count, chosen: 1) { _ in }
                .fixedSize().environment(\.colorScheme, .dark)).fittingSize.width
        }
        #expect(rowWidth(count) <= 460, "\(rowWidth(count))")
        // The Orders desk shows every term: six legs scroll in the box, so
        // the bar stays within a small window's footer.
        let bar = NSHostingView(rootView: PlanAuthorizeBar(store: store, mode: .orders, prefix: count).frame(width: 460)
            .environment(\.colorScheme, .dark))
        let raw = NSHostingView(rootView: VStack(alignment: .leading, spacing: 3) {
            ForEach(terms.lines, id: \.self) { Text($0).font(.caption).fixedSize(horizontal: false, vertical: true) }
        }.frame(width: 460)).fittingSize.height
        #expect(raw > PlanAuthorizeBar.termsHeight, "Six legs of terms are taller than the box: \(raw)")
        #expect(bar.fittingSize.height <= PlanAuthorizeBar.termsHeight + 200, "\(bar.fittingSize.height)")
    }
}

// MARK: Interrupted plans (roadmap P1 #5)

extension VoyagePlanTests {
    /// The same floor-only leg in the Cabin and Flight details: it flies,
    /// so Rafi's fare and the job still read as scheduled, but the leg's
    /// net counts a sale under the 250 cr minimum and claims nothing. With
    /// no floor the same sale counts only as an estimate; selling nothing,
    /// the net is scheduled pay alone.
    @Test func aFloorShortLegClaimsNoNetAndASaleOnlyAsAnEstimate() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let rafi = try party(store, to: vesta, named: "Rafi Haddad")
        try #require(store.editVoyage { try $0.updateFirst {
            $0.cabin = rafi
            $0.burn = .express
            $0.minimumSpotProceeds = 250
            $0.response = .flexible(days: 1)
        } }.wasAccepted)
        // With PLAN_SNAPSHOTS set, the Cabin and Flight job details as drawn.
        func shoot(_ name: String) throws {
            guard ProcessInfo.processInfo.environment["PLAN_SNAPSHOTS"] != nil else { return }
            let directory = FileManager.default.temporaryDirectory.appending(path: "PlanSnapshots", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let draft = try #require(store.voyageDraft)
            let leg = store.forecasts.firstLeg(of: draft.itinerary)
            let quotes = store.transferPlanner.routes(from: store.state, to: vesta, catalog: store.catalog, windows: false)
            try snapshot(CabinFlightPanel(store: store, booking: rafi, departure: leg?.departure, quotes: quotes,
                                          leg: { burn in store.forecasts.firstLeg(of: draft.itinerary) { $0.burn = burn } },
                                          burn: .constant(draft.first?.burn ?? .economy), preview: .constant(nil), review: nil, edit: {})
                            .frame(height: 900),
                         width: 400, to: directory.appending(path: "cabin-\(name)-400.png"))
            try snapshot(FlightCargoChoices(store: store, draft: draft, ship: store.state.player.boardedShip, destination: vesta,
                                            offer: draft.first?.offer, goods: draft.goods, planLeg: leg,
                                            pick: { _, _ in }, removePurchase: { _ in }),
                         width: 400, to: directory.appending(path: "flight-job-\(name)-400.png"))
        }
        let first = try #require(store.voyageReview()?.quote.stops.first)
        try #require(first.onlySaleFloorFails && first.projection != nil)
        try shoot("floor")
        let short = PlanLeg(first)
        try #require(short.flies && short.floorShort && short.spot > 0 && short.net != nil)
        #expect(StopCopy.legNet(short) == .belowFloor)
        #expect(StopCopy.legNet(short)?.net == nil)
        #expect(StopCopy.legNet(short)?.line.value == "needs review")
        #expect(StopCopy.legNet(short)?.short.contains("below floor") == true)
        // The scheduled pay still reads: the fares at Rafi's landing.
        let at = try #require(StopCopy.landing(short, preview: nil, for: rafi))
        #expect(at.quoted && StopCopy.quotedFares(short, landing: at) == short.fares && short.fares > 0)

        // A 0 cr floor: the same sale is an estimate the net is conditional on.
        try #require(store.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = 0 } }.wasAccepted)
        let sold = PlanLeg(try #require(store.voyageReview()?.quote.stops.first))
        let net = try #require(sold.net)
        try #require(sold.flies && !sold.floorShort && sold.spot > 0)
        try shoot("ifsold")
        #expect(StopCopy.legNet(sold) == .ifSold(net: net, rate: sold.ratePerDay, spot: sold.spot))
        #expect(StopCopy.legNet(sold)?.line.label.hasPrefix("Est. leg net if sold") == true)
        #expect(StopCopy.legNet(sold)?.note?.contains(sold.spot.credits) == true)

        // Selling nothing: the net is scheduled pay alone and says so plainly.
        try #require(store.editVoyage { try $0.updateFirst { $0.sell(CargoDisposal(), floor: 0) } }.wasAccepted)
        let kept = PlanLeg(try #require(store.voyageReview()?.quote.stops.first))
        try #require(kept.flies && kept.spot == 0)
        #expect(StopCopy.legNet(kept) == .scheduled(net: try #require(kept.net), rate: kept.ratePerDay))
        #expect(StopCopy.legNet(kept)?.note == nil && StopCopy.legNet(kept)?.line.label.hasPrefix("Leg net") == true)

        // A leg that can't fly claims no net at all.
        #expect(StopCopy.legNet(nil) == nil)
    }

    /// The Flight readout's leg details and the burn cards read the same
    /// leg as the Cabin and job cards: a floor-short sale claims no net,
    /// rate or cash; a sale, whole or partial, reads only as an estimate
    /// beside the wallet with nothing sold; keeping the cargo is scheduled
    /// pay with its rate; a leg that can't fly as quoted counts no pay.
    /// The wallet with nothing sold is the engine's own: the same figure
    /// the plan quotes when it keeps the cargo, never repriced. A partial
    /// sale reads the same way, on a bare plan with spare water aboard.
    @Test func theFlightReadoutAndBurnCardsClaimNoSaleTheLegCantMake() throws {
        var store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let rafi = try party(store, to: vesta, named: "Rafi Haddad")
        func edit(_ change: @escaping (inout ItineraryStop) -> Void) throws {
            try #require(store.editVoyage { try $0.updateFirst(change) }.wasAccepted)
        }
        func leg() throws -> PlanLeg { PlanLeg(try #require(store.voyageReview()?.quote.stops.first)) }
        func line(_ label: String, _ value: Int, _ tone: StopCopy.Tone) -> StopCopy.Line {
            StopCopy.Line(label: label, value: value.credits, tone: tone)
        }
        // With PLAN_SNAPSHOTS set, the readout and burn cards as drawn, at
        // the Flight column's width and a narrower laptop column.
        func shoot(_ name: String) throws {
            guard ProcessInfo.processInfo.environment["PLAN_SNAPSHOTS"] != nil else { return }
            let directory = FileManager.default.temporaryDirectory.appending(path: "PlanSnapshots", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let draft = try #require(store.voyageDraft)
            let quoted = store.forecasts.firstLeg(of: draft.itinerary)
            let plans = store.transferPlanner.routes(from: store.state, to: vesta, catalog: store.catalog, windows: false)
            let plan = try #require(plans.first { $0.burnProfile == draft.first?.burn })
            let ship = store.state.player.boardedShip
            for width: CGFloat in [400, 320] {
                try snapshot(FlightBurnCards(plans: plans, burn: plan.burnProfile,
                                             leg: { burn in store.forecasts.firstLeg(of: draft.itinerary) { $0.burn = burn } },
                                             offer: draft.first?.offer, ship: ship, here: true, disabled: false, choose: { _ in }),
                             width: width, to: directory.appending(path: "burns-\(name)-\(Int(width)).png"))
                try snapshot(FlightReadout(store: store, plan: plan, quoted: quoted, previewing: false, ship: ship,
                                           fuelPrice: 10, offer: draft.first?.offer),
                             width: width, to: directory.appending(path: "readout-\(name)-\(Int(width)).png"))
            }
            print("Flight readout snapshots: \(directory.path)")
        }

        // A 250 cr floor with a day's retry: the sale forecast at arrival misses it. The leg
        // flies; orders hold on the sale, then stop; by hand nothing sells.
        try edit {
            $0.cabin = rafi
            $0.burn = .express
            $0.minimumSpotProceeds = 250
            $0.response = .flexible(days: 1)
        }
        let floor = try leg()
        try #require(floor.flies && floor.floorShort && floor.waitsOnLimits && floor.issue == nil && floor.spot > 0 && floor.spot < 250)
        try shoot("floor-retry")
        let floorCash = try #require(floor.cash)
        let short = StopCopy.arrivalMoney(floor)
        #expect(short.net == .belowFloor && short.net?.rate == nil && short.net?.title == "Leg net")
        #expect(short.net?.line.value == "needs review" && short.paysScheduled && !short.unquoted)
        #expect(short.sale == line("Forecast sale at arrival · misses floor", floor.spot, .late))
        let missed = try #require(short.net?.note)
        #expect(missed.contains("sale forecast at arrival, after any delivery") && missed.contains("Flown by hand, nothing is sold")
                && !missed.contains(";"), "\(missed)")
        #expect(short.wallet == [line("Cash on arrival · nothing sold", floorCash - floor.spot, .plain)])
        #expect(!short.wallet.contains { $0.value == floorCash.credits }, "The engine's wallet counts the sale: never shown")
        #expect(StopCopy.legNet(floor)?.card == StopCopy.Line(label: "Sale below floor", value: "needs review", tone: .late))
        #expect(try authorize(store, .approve(legs: 1)).legs[0].floorShort, "With a retry, orders may be approved and hold on the sale")
        #expect(try authorize(store, .fly).legs[0].holds == nil, "By hand the floor never holds the leg")

        // The same floor with no retry: orders are refused; by hand it flies.
        try edit { $0.response = nil }
        let strict = try leg()
        try #require(strict.flies && strict.floorShort && strict.issue != nil)
        try shoot("floor-strict")
        let refused = StopCopy.arrivalMoney(strict)
        #expect(refused.net == .belowFloor && refused.net?.rate == nil && refused.sale?.tone == .late)
        // Flagged, the quote leaves out its cash; the readout still shows
        // the same wallet with nothing sold as the retried stop.
        #expect(strict.cash == floorCash && refused.wallet == short.wallet, "\(refused.wallet)")
        #expect(StopCopy.legNet(strict)?.card.label == "Sale below floor")
        #expect(refusal(store, .approve(legs: 1))?.contains("250 cr floor") == true)
        _ = try authorize(store, .fly)

        // A 0 cr floor on every spare unit: the sale is an estimate.
        try edit { $0.sell(nil, floor: 0); $0.response = .flexible(days: 1) }
        let sold = try leg()
        let soldNet = try #require(sold.net)
        let soldCash = try #require(sold.cash)
        try #require(sold.flies && !sold.floorShort && sold.spot > 0)
        try shoot("sale")
        let estimate = StopCopy.arrivalMoney(sold)
        #expect(estimate.net == .ifSold(net: soldNet, rate: sold.ratePerDay, spot: sold.spot))
        #expect(estimate.paysScheduled && !estimate.unquoted)
        #expect(estimate.net?.title == "Est. leg net if sold" && estimate.net?.rate == sold.ratePerDay && estimate.net?.line.tone != .good)
        #expect(estimate.sale == line("Est. sale at arrival", sold.spot, .quiet))
        #expect(estimate.wallet == [line("Cash on arrival · nothing sold", soldCash - sold.spot, .plain),
                                    line("Est. cash if sold", soldCash, .quiet)])
        let soldCard = try #require(StopCopy.legNet(sold)?.card)
        #expect(soldCard.label == "est. if sold" && soldCard.value == soldNet.netText && soldCard.tone != .good)
        let note = try #require(estimate.net?.note)
        #expect(note.contains(sold.spot.credits) && note.contains("for spare cargo sold at arrival, after any delivery")
                && note.contains("Approved orders sell it only if bids meet your floor. With a retry set, they try again daily until the retry ends.")
                && note.contains("Flown by hand, nothing sells unless you sell it") && !note.contains(";"), "\(note)")
        _ = try authorize(store, .approve(legs: 1))

        // Keep everything: scheduled pay alone, with its rate.
        try edit { $0.keepCargo() }
        let kept = try leg()
        let keptNet = try #require(kept.net)
        let keptCash = try #require(kept.cash)
        try #require(kept.flies && kept.spot == 0)
        try shoot("kept")
        let scheduled = StopCopy.arrivalMoney(kept)
        #expect(scheduled.net == .scheduled(net: keptNet, rate: kept.ratePerDay) && scheduled.net?.rate == kept.ratePerDay)
        #expect(scheduled.net?.title == "Leg net" && scheduled.net?.note == nil && scheduled.sale == nil)
        #expect(scheduled.paysScheduled && !scheduled.unquoted)
        #expect(scheduled.wallet == [line("Cash on arrival", keptCash, .plain)])
        #expect(StopCopy.legNet(kept)?.card == StopCopy.Line(label: try #require(kept.ratePerDay).rateText, value: keptNet.netText,
                                                             tone: keptNet > 0 ? .good : keptNet < 0 ? .late : .plain))
        // Nothing sold is one wallet, whatever sale the plan authorized.
        #expect(keptCash == floorCash - floor.spot && keptCash == soldCash - sold.spot, "The wallet with nothing sold is the engine's own")

        // Blocked: a cap the leg breaks. Held on a retry, it is projected
        // but can't fly as quoted: no pay, sale, wallet, net or rate.
        try edit { $0.maximumSpend = kept.spend - 25 }
        let held = try leg()
        try #require(!held.flies && held.waitsOnLimits && held.net != nil)
        try shoot("blocked")
        let unpaid = StopCopy.arrivalMoney(held)
        #expect(unpaid == StopCopy.ArrivalMoney(net: nil, sale: nil, wallet: [], unquoted: true) && !unpaid.paysScheduled)
        #expect(StopCopy.legNet(held) == nil, "The burn card reads Can’t fly")
        // Strict, the stop is flagged and nothing after it is quoted.
        try edit { $0.response = nil }
        let flagged = try leg()
        try #require(!flagged.flies && flagged.issue != nil)
        #expect(flagged.net != nil && flagged.cash == nil)
        #expect(StopCopy.arrivalMoney(flagged) == StopCopy.ArrivalMoney(net: nil, sale: nil, wallet: [], unquoted: true))

        // A partial sale on a fresh career's bare Vesta plan: one unit of
        // one spare good, for less than every spare unit aboard.
        store = try career()
        #expect(store.proposeVoyage(PlannerIntent(destination: vesta)) == nil)
        try edit { $0.response = .flexible(days: 1); $0.sell(nil, floor: 0) }
        let whole = try leg()
        try #require(whole.flies && whole.spot > 0, "\(whole.issue ?? "no issue")")
        var partial: (units: CargoDisposal, leg: PlanLeg)?
        for item in [water, machinery] where partial == nil {
            let units = CargoDisposal(selling: [item: 1])
            try edit { $0.sell(units, floor: 0) }
            let quoted = try leg()
            if quoted.flies, quoted.spot > 0, quoted.spot < whole.spot { partial = (units, quoted) }
        }
        let some = try #require(partial, "One spare unit sells for less than every spare unit")
        try edit { $0.sell(some.units, floor: 0) }
        try shoot("partial")
        let someCash = try #require(some.leg.cash)
        let part = StopCopy.arrivalMoney(some.leg)
        #expect(part.net == .ifSold(net: try #require(some.leg.net), rate: some.leg.ratePerDay, spot: some.leg.spot))
        #expect(part.net?.title == "Est. leg net if sold" && part.net?.note?.contains(some.leg.spot.credits) == true)
        #expect(part.sale == line("Est. sale at arrival", some.leg.spot, .quiet))
        #expect(part.wallet == [line("Cash on arrival · nothing sold", someCash - some.leg.spot, .plain),
                                line("Est. cash if sold", someCash, .quiet)])
        let wholeCash = try #require(whole.cash)
        #expect(someCash - some.leg.spot == wholeCash - whole.spot, "Selling part or all, nothing sold is one wallet")
        // The same units under a floor they miss, with a retry.
        try edit { $0.sell(some.units, floor: some.leg.spot + 1) }
        let partShort = try leg()
        try #require(partShort.flies && partShort.floorShort && partShort.spot == some.leg.spot)
        try shoot("partial-floor")
        let partHeld = StopCopy.arrivalMoney(partShort)
        #expect(partHeld.net == .belowFloor && partHeld.net?.rate == nil)
        #expect(partHeld.sale == line("Forecast sale at arrival · misses floor", partShort.spot, .late))
        #expect(partHeld.wallet == [line("Cash on arrival · nothing sold", someCash - some.leg.spot, .plain)])
        #expect(try authorize(store, .approve(legs: 1)).legs[0].floorShort, "A partial sale's floor holds orders on the retry")
        #expect(try authorize(store, .fly).legs[0].holds == nil, "By hand nothing is sold, so the floor never holds the leg")
    }

    /// Ceres, world 31, Own Name: the Quiet coolant water and Rafi on
    /// Express, the machinery kept as spare. Sell spare on arrival for at
    /// least 250 cr and retry for 1 day, against a lower arrival forecast. Orders
    /// may be approved with a plain warning that the leg may not fly; by
    /// hand it flies and sells nothing. Without the retry, orders are
    /// refused on that stop. A strict cap the leg breaks refuses both.
    @Test func aSaleFloorWithARetryIsApprovableAndAlwaysFliesByHand() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let rafi = try party(store, to: vesta, named: "Rafi Haddad")
        try #require(store.editVoyage { try $0.updateFirst {
            $0.cabin = rafi
            $0.burn = .express
            $0.minimumSpotProceeds = 250
            $0.response = .flexible(days: 1)
        } }.wasAccepted)
        let review = try #require(store.voyageReview())
        let first = try #require(review.quote.stops.first)
        let bid = try #require(first.limits?.spotProceeds)
        #expect(bid < 250 && first.onlySaleFloorFails && first.waitsOnLimits && first.issue == nil, "Bid \(bid) cr")
        #expect(PlanLeg(first).flies, "Flight never shows Can’t fly for a sale floor alone")

        let orders = try authorize(store, .approve(legs: 1))
        #expect(orders.legs[0].holds?.contains("250 cr floor") == true && orders.legs[0].floorShort)
        let warned = PlanTerms(orders, review: review, catalog: store.catalog).lines[0]
        #expect(warned.contains("MAY NOT FLY") && warned.contains("for up to 1 day") && warned.contains("orders stop at"))
        #expect(warned.contains("nothing is bought, signed, boarded or sold") && warned.contains("for your review") && !warned.contains("repair"))
        let fly = try authorize(store, .fly)
        #expect(fly.legs[0].holds == nil && fly.legs[0].floorShort)
        let manual = PlanTerms(fly, review: review, catalog: store.catalog).lines[0]
        #expect(manual.contains("you decide what to sell at") && manual.contains("forecast bids at") && manual.contains("miss your sale floor")
                && !manual.contains("today") && !manual.contains("MAY NOT FLY"), "\(manual)")

        // No retry: a strict order is refused on its stop; by hand it flies.
        try #require(store.editVoyage { try $0.updateFirst { $0.response = nil } }.wasAccepted)
        #expect(refusal(store, .approve(legs: 1))?.contains("250 cr floor") == true)
        let strictFly = try authorize(store, .fly)

        // A strict cap the leg breaks (664 against 639 in the report).
        let spend = strictFly.legs[0].spend
        let capped = store.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = nil; $0.maximumSpend = spend - 25 } }
        try #require(capped.wasAccepted)
        let over = "Cargo and fuel cost \(spend) cr, over your \(spend - 25) cr cap."
        #expect(refusal(store, .approve(legs: 1))?.contains(over) == true)
        #expect(refusal(store, .fly)?.contains(over) == true)

        // Back to the retried floor, flown by hand: paid once, nothing sold.
        try #require(store.editVoyage { try $0.updateFirst {
            $0.maximumSpend = nil
            $0.minimumSpotProceeds = 250
            $0.response = .flexible(days: 1)
        } }.wasAccepted)
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        try land(store)
        let receipt = try #require(store.state.ledger.latest)
        #expect(receipt.contractPayment > 0 && receipt.passengerFare > 0 && !receipt.sales.contains { $0.kind == .spot })
        #expect(store.state.player.boardedShip?.cargo[machinery] == 1)
    }

    /// The approved retry runs out: orders stop at Ceres with nothing
    /// bought, signed or sold. The held route is the saved plan's own stop,
    /// with its reason; only an explicit repair and a fresh approval of the
    /// reviewed terms run it again.
    @Test func aHeldRouteIsRepairedOnTheSharedPlanAndApprovedAfresh() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = 250; $0.response = .flexible(days: 1) } }.wasAccepted)
        let cash = store.state.player.credits
        try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted)
        try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(3))).wasAccepted)
        #expect(store.state.orders.active == nil && store.state.player.credits == cash)
        let held = try #require(store.stoppedPlan())
        #expect(held.planMatches && held.stoppedStop == 0 && held.reason.contains("250"))
        #expect(StoppedPlanBanner.identifier(held) == "plan.stop.1.stopped")
        #expect(StoppedPlanBanner.place(held, store.catalog).hasPrefix("Stop 1 · "))
        let line = try #require(StoppedRouteCard.stopLine(held, store.catalog))
        #expect(line.hasPrefix("Held at \(store.catalog.portName(held.itinerary.origin)) before stop 1 ("), "\(line)")
        #expect(!line.contains("Leg ") && !line.contains("/"))
        #expect(store.reviewStoppedRoute(held) == nil, "The plan already carries the held stop: nothing to save")
        // The waiting log reads plainly: one day, not "1 days".
        #expect(store.state.orders.entries.contains { $0.kind == .waiting && $0.message.contains("up to 1 day.") })
        #expect(!store.state.orders.entries.contains { $0.message.contains("1 days") })
        let key = try #require(store.voyageDraft?.first?.key)
        #expect(held.itinerary.stops.first?.key == key)
        // Repair in the shared editor, then approve the reviewed terms.
        try #require(store.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = nil } }.wasAccepted)
        #expect(store.voyageDraft?.first?.key == key, "Same stop, repaired in place")
        try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted)
        #expect(store.state.orders.revision == nil && store.stoppedPlan() == nil)
    }

    /// Two windows: the held route is restored and set aside only as the
    /// captain reviewed it. A plan saved since in another window is never
    /// overwritten by an older review; the retry note names the wait.
    @Test func aHeldRouteIsRestoredOnlyFromTheReviewedSnapshot() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { try $0.updateFirst { $0.minimumSpotProceeds = 250; $0.response = .flexible(days: 1) } }.wasAccepted)
        try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted)
        try #require(store.send(.advanceTime(to: GameTime(elapsedSeconds: store.state.currentTime.elapsedSeconds + 7_200))).wasAccepted)
        let waiting = try #require(store.state.orders.active)
        try #require(waiting.retryDeparture != nil, "The approved wait holds the departure")
        let leg = try #require(waiting.leg)
        let note = OrderDesk.retryNote(waiting, leg: leg, state: store.state, catalog: store.catalog)
        #expect(note.contains("until ") && note.contains("fly by hand") && note.contains("Nothing is bought"), "\(note)")
        try #require(store.send(.advanceTime(to: store.state.currentTime.addingDays(3))).wasAccepted)
        // The captain's own edit here: the held route now differs.
        let approvedBurn = try #require(store.voyageDraft?.first?.burn)
        let otherBurn: BurnProfile = approvedBurn == .express ? .standard : .express
        try #require(store.editVoyage { try $0.updateFirst { $0.burn = otherBurn } }.wasAccepted)
        let reviewed = try #require(store.stoppedPlan())
        #expect(reviewed.planEdited && !reviewed.planMatches)
        #expect(store.stoppedPlan()?.planRevision == reviewed.planRevision, "Cached once per state")
        // Another window saves the plan again before this one restores.
        try #require(store.editVoyage { try $0.updateFirst { $0.fuelReserve += 1 } }.wasAccepted)
        let stale = store.reviewStoppedRoute(reviewed, restore: true)
        #expect(stale?.wasAccepted == false, "An older review never overwrites a newer plan")
        let reserve = store.voyageDraft?.first?.fuelReserve
        let fresh = try #require(store.stoppedPlan())
        #expect(fresh.planRevision != reviewed.planRevision)
        try #require(store.reviewStoppedRoute(fresh, restore: true)?.wasAccepted == true)
        #expect(store.voyageDraft?.first?.burn == approvedBurn && store.voyageDraft?.first?.minimumSpotProceeds == 250)
        #expect(store.voyageDraft?.first?.fuelReserve != reserve || reserve == nil)
        // Set aside names the reviewed run; afterwards an old review is refused.
        try #require(store.send(.setAsideHeldRoute(fresh.run)).wasAccepted)
        #expect(store.state.orders.revision == nil && store.stoppedPlan() == nil)
        #expect(store.reviewStoppedRoute(fresh, restore: true)?.wasAccepted == false)
    }

    /// Jobs → Quiet coolant → Preview → stop 1. The leg's purchase is all
    /// claimed by the job, so Sell chosen starts from the free goods aboard
    /// instead of saving nothing; free and chosen units stay distinct, a
    /// stale request can be lowered, and the segment always matches the
    /// saved decision. With nothing free, the choice is refused, named.
    @Test func sellChosenStartsFromRealFreeGoodsAndMatchesTheSavedDecision() throws {
        let store = try career()
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        var review = try #require(store.voyageReview())
        let stop = review.draft.stops[0]
        let quoted = try #require(review.quote.stops.first)
        let rows = StopSaleModel.rows(stop, quoted)
        // Free units come from the projected free hold only: signed freight
        // and the job's claimed purchase are never spares.
        let spot = (quoted.projection?.receipt.sales ?? []).filter { $0.kind == .spot }
            .reduce(into: [CommodityID: Int]()) { $0[$1.basis.commodity, default: 0] += $1.basis.quantity }
        #expect(!rows.isEmpty)
        for row in rows { #expect(row.free == quoted.freeCargo[row.item, default: 0] + spot[row.item, default: 0] && row.chosen == 0) }
        #expect(!rows.contains { $0.item == job.offer.commodity && $0.free > 0 }, "\(rows)")
        let units = try StopSaleModel.start(stop, rows, projected: quoted.projection != nil).get()
        #expect(!units.keepsEverything, "Sell chosen never silently saves Keep all")
        #expect(Set(units.lines.map(\.item)) == Set(rows.filter { $0.free > 0 }.map(\.item)))
        let key = stop.key
        let forecasts = store.forecasts
        try #require(store.editVoyage { try $0.authorizeSale(key, units: units) { forecasts.itinerary($0) } }.wasAccepted)
        review = try #require(store.voyageReview())
        let saved = review.draft.stops[0]
        #expect(StopSaleModel.mode(saved) == .chosen && saved.saleUnits == units && saved.minimumSpotProceeds != nil)
        // A stale request above what is free: shown honestly, still lowerable.
        let item = try #require(units.lines.first?.item)
        let free = StopSaleModel.rows(saved, review.quote.stops.first).first { $0.item == item }?.free ?? 0
        try #require(store.editVoyage { try $0.update(key) { $0.sell(units.setting(item, to: free + 5), floor: 0) } }.wasAccepted)
        review = try #require(store.voyageReview())
        let stale = try #require(StopSaleModel.rows(review.draft.stops[0], review.quote.stops.first).first { $0.item == item })
        #expect(stale.chosen == free + 5 && stale.range == free + 5, "\(stale)")
        let staleLabel = StopSaleModel.label(stale, chosen: stale.chosen, store.catalog)
        // The request is refused before the stop is projected, so its free
        // hold isn't known: said so, never "only 0 free".
        #expect(!stale.known && review.quote.stops.first?.projection == nil)
        #expect(!staleLabel.contains("only 0 free") && staleLabel.contains("once this stop can be quoted"), "\(staleLabel)")
        // The stepper's caption says the same, beside the chosen count.
        #expect(StopSaleModel.detail(stale, chosen: stale.chosen) == "Free units show once this stop can be quoted")
        #expect(StopSaleModel.detail(.init(item: item, free: 3, chosen: 5), chosen: 5) == "Only 3 free")
        #expect(StopSaleModel.detail(.init(item: item, free: 3, chosen: 2), chosen: 2) == "3 free")
        #expect([StopSale.Mode.keep, .chosen, .all].map(StopSaleModel.title) == ["Keep all", "Sell chosen", "Sell all free"])
        #expect(Set([StopSale.Mode.keep, .chosen, .all].map(StopSaleModel.key)).count == 3)
        #expect(StopSaleModel.mode(review.draft.stops[0]) == .chosen, "A floor of 0 is still a sale")
        // Nothing chosen at all is Keep all, and the segment says so.
        try #require(store.editVoyage { try $0.update(key) { $0.sell(CargoDisposal(), floor: 0) } }.wasAccepted)
        #expect(StopSaleModel.mode(try #require(store.voyageReview()).draft.stops[0]) == .keep)
        // Nothing free: refused with a reason, never a lit segment over Keep all.
        let empty = StopSaleModel.start(stop, rows.map { .init(item: $0.item, free: 0, chosen: 0) }, projected: true)
        guard case .failure(let refusal) = empty else { Issue.record("Nothing free must be refused"); return }
        #expect(refusal.message.contains("nothing to choose"))
    }

    /// Nell to Mars with the Vesta water signed at Ceres, approved to
    /// Vesta: each leg lists its pickup and its due freight with its state,
    /// and a switched-off unit limit reads as none, never as a price.
    @Test func activeRouteRowsListPickupsDueFreightAndLimitsAsSet() throws {
        let store = try career()
        let (job, _) = try gatePlan(store)
        let catalog = store.catalog
        try #require(store.approvePlan(try authorize(store, .approve(legs: 2))).wasAccepted)
        let run = try #require(store.state.orders.active)
        let work = store.state.routeWork(run)
        #expect(work.map(\.leg) == [0, 1] && work.map(\.pickup) == [true, false] && work.allSatisfy { $0.offer.id == job.id })
        #expect(work.allSatisfy { $0.state == .signed })
        #expect(RouteWorkRows.label(.queued, pickup: true).contains("not signed yet"))
        #expect(RouteWorkRows.label(.signed, pickup: false).hasPrefix("Signed"))
        let open = PurchaseLimit(item: water, quantity: 6, unitCeiling: VoyageItinerary.maximumQuantity)
        #expect(OrderLimitText.buy(open, catalog: catalog) == "Buy 6 × \(catalog.good(water)) · no unit limit")
        #expect(!OrderLimitText.buy(open, catalog: catalog).contains("1,000,000,000"))
        #expect(OrderLimitText.buy(PurchaseLimit(item: water, quantity: 6, unitCeiling: 30), catalog: catalog).contains("up to 30"))
        #expect(OrderLimitText.cap(VoyageItinerary.maximumQuantity) == "No spending cap" && OrderLimitText.ceiling(12).hasPrefix("12"))
    }
}

// MARK: - Goods to keep or sell, per stop (fix 4 on the shared plan)

extension VoyagePlanTests {
    private func units(_ disposal: CargoDisposal?) -> [CommodityID: Int]? {
        disposal.map { Dictionary($0.lines.map { ($0.item, $0.quantity) }) { first, _ in first } }
    }

    /// Market → Water → Vesta: the stop sells only the water bought for
    /// it, floored at its quote. The machinery aboard stays. Approving
    /// records exactly those units; "Sell all free" records the units it
    /// quotes, never a whole-hold sale; "Keep all" sells nothing.
    @Test func aMarketBuySellsOnlyItsGoodsAndApprovalRecordsTheExactUnits() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        #expect(store.proposeVoyage(try bid(store, ship, 3)) == nil)
        let draft = try #require(store.voyageDraft)
        let stop = try #require(draft.first)
        #expect(stop.disposition == .sellUnits(CargoDisposal(selling: [water: 3])))
        let quoted = try #require(store.voyageReview()?.quote.stops.first)
        let floor = try #require(stop.minimumSpotProceeds)
        #expect(floor == quoted.limits?.spotProceeds && floor > 0, "Floored at the quote for those units")
        #expect(quoted.freeCargo[machinery] == 1 && quoted.freeCargo[water] == 2, "Machinery and the 2 water held stay aboard")
        #expect(stop.saleSummary(store.catalog).contains("sell 3 × water at"))

        let approval = try authorize(store, .approve(legs: 1))
        #expect(approval.legs[0].sale == [water: 3] && approval.legs[0].floor == floor)
        let terms = PlanTerms(approval, review: try #require(store.voyageReview()), catalog: store.catalog)
        #expect(terms.lines[0].contains("orders sell 3 × water at") && terms.lines[0].contains("keeps 1 × machinery, 2 × water aboard"),
                "\(terms.lines[0])")
        let approved = store.preview(.approveVoyagePlan(ship: ship, legs: 1, revision: draft.revision))
        guard case .route(let legs)? = approved.state.orders.active?.instruction else { Issue.record("Approved"); return }
        #expect(legs.first?.spareCargo == .sellUnits(CargoDisposal(selling: [water: 3])))

        // The same bid again at 2: the sale it derived follows the buy.
        #expect(store.proposeVoyage(try bid(store, ship, 2)) == nil)
        #expect(store.voyageDraft?.first?.saleUnits == CargoDisposal(selling: [water: 2]), "Never the 2 water held")
        let rebid = try #require(store.voyageReview())
        #expect(rebid.draft.goods.map(\.quantity) == [2] && rebid.quote.stops.first?.issue == nil)
        #expect(rebid.draft.first?.minimumSpotProceeds == rebid.quote.stops.first?.limits?.spotProceeds, "The quoted floor follows the new quote")
        #expect(store.proposeVoyage(try bid(store, ship, 3)) == nil)
        #expect(store.voyageDraft?.first?.saleUnits == CargoDisposal(selling: [water: 3]))

        // More than the buyer takes is flagged before anything is spent,
        // with the figures still shown.
        let key = stop.key
        try #require(store.editVoyage { try $0.update(key) { $0.sell(CargoDisposal(selling: [water: 3, machinery: 2]), floor: 0) } }.wasAccepted)
        let short = try #require(store.voyageReview()?.quote.stops.first)
        let shortage = short.issue?.message ?? ""
        #expect(shortage.contains("takes only") || shortage.contains("Only 1 of 2"), "\(shortage)")
        #expect(refusal(store, .approve(legs: 1)) != nil && refusal(store, .fly) != nil)
        try #require(store.editVoyage { try $0.update(key) { $0.sell(CargoDisposal(selling: [water: 3]), floor: floor) } }.wasAccepted)

        // Every free unit, as quoted now, recorded as those exact units.
        let forecasts = { store.forecasts }
        try #require(store.editVoyage { try $0.authorizeSale(key, units: nil) { forecasts().itinerary($0) } }.wasAccepted)
        #expect(store.voyageDraft?.first?.spareCargo == .sell)
        let all = try authorize(store, .approve(legs: 1))
        let whole = try #require(all.legs[0].sale)
        let sold = try #require(store.voyageReview()?.quote.stops.first?.projection?.receipt.manifest.plannedSale)
        #expect(whole == units(sold) && whole[machinery, default: 0] <= 1 && whole[water, default: 0] <= 5)
        let revision = try #require(store.voyageDraft?.revision)
        let flown = store.preview(.approveVoyagePlan(ship: ship, legs: 1, revision: revision))
        guard case .route(let wide)? = flown.state.orders.active?.instruction else { Issue.record("Approved"); return }
        #expect(wide.first?.spareCargo == .sellUnits(sold), "Never stored as a whole-hold sale")

        // Keep all: no floor, nothing sold.
        try #require(store.editVoyage { try $0.update(key) { $0.keepCargo() } }.wasAccepted)
        let kept = try #require(store.voyageReview())
        #expect(kept.draft.first?.disposition == .keep && kept.draft.first?.minimumSpotProceeds == nil)
        #expect(kept.quote.stops.first?.projection?.receipt.sales.contains { $0.kind == .spot } == false)
        #expect(try authorize(store, .approve(legs: 1)).legs[0].sale == nil)
        #expect(store.state.player.boardedShip?.cargo[water] == 2, "Nothing was bought or sold")
    }

    /// A sale the captain chose of goods already aboard is theirs: a first
    /// Market buy of that good, or a Keep choice, never rewrites it.
    @Test func aFirstMarketBuyNeverRewritesTheCaptainsSale() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        #expect(store.proposeVoyage(PlannerIntent(destination: vesta)) == nil)
        let key = try #require(store.voyageDraft?.first?.key)
        let forecasts = { store.forecasts }
        let held = CargoDisposal(selling: [water: 2])
        try #require(store.editVoyage { try $0.authorizeSale(key, units: held) { forecasts().itinerary($0) } }.wasAccepted)
        let floor = store.voyageDraft?.first?.minimumSpotProceeds
        #expect(store.proposeVoyage(try bid(store, ship, 3)) == nil)
        let after = try #require(store.voyageDraft?.first)
        #expect(after.saleUnits == held && after.minimumSpotProceeds == floor, "\(after.disposition)")
        #expect(after.purchases.map(\.quantity) == [3])
    }

    /// A chosen sale survives a re-quote, a move and a smaller buy, and
    /// it saves and loads exactly.
    @Test func aChosenSaleIsNeverWidenedByMovesBuysOrReload() throws {
        let repository = PlanRepository(nil)
        let store = try career(repository: repository)
        let ship = try #require(store.state.player.activeShip)
        _ = try gatePlan(store)
        let draft = try #require(store.voyageDraft)
        let vestaKey = try #require(draft.stops.last?.key)
        let forecasts = { store.forecasts }
        let chosen = CargoDisposal(selling: [machinery: 1])
        try #require(store.editVoyage { try $0.authorizeSale(vestaKey, units: chosen) { forecasts().itinerary($0) } }.wasAccepted)
        let set = try #require(store.voyageDraft?.stop(vestaKey))
        #expect(set.disposition == .sellUnits(chosen))
        #expect(set.minimumSpotProceeds == store.voyageReview()?.quote.stops.last?.limits?.spotProceeds)
        var moved = try #require(store.voyageDraft)
        _ = try moved.moveStop(vestaKey, to: 0, store.state, store.catalog)
        _ = try moved.moveStop(vestaKey, to: 1, store.state, store.catalog)
        #expect(moved.stop(vestaKey)?.spareCargo == set.spareCargo && moved.stop(vestaKey)?.minimumSpotProceeds == set.minimumSpotProceeds)
        try #require(store.editVoyage { try $0.update(vestaKey) { $0.burn = .express } }.wasAccepted)
        #expect(store.voyageDraft?.stop(vestaKey)?.spareCargo == .sellUnits(chosen), "A re-quote never widens it")
        #expect(store.state.player.boardedShip?.cargo[water] == 6 && ship == store.state.player.activeShip)
        let sold = store.voyageReview()?.quote.stops.last?.projection?.receipt.sales.filter { $0.kind == .spot } ?? []
        #expect(sold.allSatisfy { $0.basis.commodity == machinery } && sold.reduce(0) { $0 + $1.basis.quantity } <= 1)
        let saved = try #require(repository.saved)
        let reopened = GameStore(scenario: GameContent.newCareer, repository: PlanRepository(saved), clock: StillClock(),
                                 gameSecondsPerRealSecond: 1, uptime: { 1_000 })
        #expect(reopened.voyageDraft == store.voyageDraft)
        #expect(reopened.voyageDraft?.stop(vestaKey)?.spareCargo == .sellUnits(chosen))
    }

    /// Older plans keep their meaning: no choice and a floor offers every
    /// free unit; a choice encodes and decodes exactly; a malformed one is
    /// refused, never read as keep or as a wider sale.
    @Test func olderAndMalformedStopSalesLoadWithTheSameIntent() throws {
        var legacy = ItineraryStop(port: vesta, minimumSpotProceeds: 40)
        #expect(legacy.disposition == .sell && legacy.saleUnits == nil, "A whole sale names no units: read `disposition`")
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        #expect(json["spareCargo"] == nil, "Encoded as plans saved before per-stop selections")
        legacy.sell(CargoDisposal(selling: [water: 2]), floor: 30)
        let round = try JSONDecoder().decode(ItineraryStop.self, from: JSONEncoder().encode(legacy))
        #expect(round == legacy && round.disposition == .sellUnits(CargoDisposal(selling: [water: 2])))
        legacy.keepCargo()
        #expect(legacy.disposition == .keep && legacy.minimumSpotProceeds == nil)
        json["spareCargo"] = ["keep": [String: Any]()]
        json["minimumSpotProceeds"] = 40
        let contradictory = try JSONDecoder().decode(ItineraryStop.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(throws: CommandRejection.self) { try VoyageItinerary(origin: ceres, stops: [contradictory]).validate() }
        json["spareCargo"] = ["sellUnits": ["lines": [[String: Any]]()]]
        #expect(throws: (any Error).self) { try JSONDecoder().decode(ItineraryStop.self, from: JSONSerialization.data(withJSONObject: json)) }
        // A whole sale with no floor contradicts itself: refused, never
        // read as keep. An explicit keep with no floor persists.
        let unfloored = ItineraryStop(port: vesta, spareCargo: .sell)
        #expect(unfloored.disposition == .keep)
        #expect(throws: CommandRejection.self) { try VoyageItinerary(origin: ceres, stops: [unfloored]).validate() }
        var kept = ItineraryStop(port: vesta)
        kept.keepCargo()
        var plan = VoyageItinerary(origin: ceres, stops: [kept])
        try plan.validate()
        try plan.update(at: 0) { $0.burn = .express; $0.fuelReserve = 3 }
        let again = try JSONDecoder().decode(VoyageItinerary.self, from: JSONEncoder().encode(plan))
        #expect(again.stops.first?.spareCargo == .keep && again.stops.first?.disposition == .keep)
    }

    /// Two jobs of one good on the first leg draw on one pool of free
    /// units, in the order the engine signs them: never "Goods aboard"
    /// twice from the same six water. Signed units never count.
    @Test func jobsSharingAGoodCountEachHeldUnitOnce() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store).offer
        // The same terms posted a second earlier, so both are open now.
        var posting = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        posting["postedAt"] = ["elapsedSeconds": job.postedAt.elapsedSeconds - 1]
        let twin = try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: posting))
        #expect(twin.id != job.id && twin.isOpen(at: store.state.currentTime))
        let stop = ItineraryStop(port: vesta, offer: job, through: [twin])
        #expect(stop.heldShares(from: [water: 6]) == [twin.id: 6, job.id: 0])
        #expect(stop.heldShares(from: [water: 9]) == [twin.id: 6, job.id: 3])
        #expect(stop.heldShares(from: [water: 12]) == [twin.id: 6, job.id: 6])
        #expect(stop.heldShares(from: [:]) == [twin.id: 0, job.id: 0], "Signed water is not free")
        #expect(ItineraryStopCard.owedParts([water: 9], stop: stop, catalog: store.catalog) == ["water: 9 aboard of 12 for 2 jobs"])

        // The review on a board that posts both, with 6 then 9 aboard.
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(store.state)) as? [String: Any])
        var board = try #require(json["board"] as? [String: Any])
        var offers = try #require(board["offers"] as? [Any])
        offers.append(try JSONSerialization.jsonObject(with: JSONEncoder().encode(twin)))
        board["offers"] = offers
        json["board"] = board
        let posted = try JSONDecoder().decode(GameState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(posted.board.offers.filter { $0.commodity == water && $0.destination == vesta }.count >= 2)
        func statuses(_ state: GameState) throws -> [VoyageReview.Status] {
            var draft = VoyageDraft(ship: ship, itinerary: VoyageItinerary(origin: ceres), revision: 0)
            try draft.itinerary.append(vesta, burn: .economy)
            try draft.updateFirst { $0.offer = job; $0.through = [twin] }
            let review = VoyageReview(draft: draft, quote: state.itineraryQuote(draft.itinerary, catalog: store.catalog,
                                                                                planner: store.transferPlanner),
                                      state: state, catalog: store.catalog, gate: [])
            return review.jobs.map(\.status)
        }
        let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
        let six = handler.transition(for: .buy(commodity: water, quantity: 4, station: ceres, ship: ship), from: posted,
                                     catalog: store.catalog).state
        #expect(six.player.boardedShip?.freeCargo[water] == 6)
        let sixStatuses = try statuses(six)
        #expect(sixStatuses == [.proposed, .aboard], "The twin signs first and takes all six: \(sixStatuses)")
        // The Pipit's hold is full at 7: sell the machinery, buy one more.
        let sold = handler.transition(for: .sell(commodity: machinery, quantity: 1, station: ceres, ship: ship), from: six,
                                      catalog: store.catalog).state
        let seven = handler.transition(for: .buy(commodity: water, quantity: 1, station: ceres, ship: ship), from: sold,
                                       catalog: store.catalog).state
        #expect(seven.player.boardedShip?.freeCargo[water] == 7)
        let sevenStatuses = try statuses(seven)
        #expect(sevenStatuses == [.partlyAboard(have: 1, need: 6), .aboard], "\(sevenStatuses)")
        #expect(VoyageReview.Status.aboard.label == "Goods aboard")
    }

    /// Remove takes the job off the plan by one rule from Jobs and Flight:
    /// the buy drops by only that job's need; another job's share and the
    /// captain's extra stay and are named; cargo aboard stays aboard; a
    /// whole-hold sale is held to what it sold before; a stale row refuses.
    @Test func removingAJobKeepsOtherWorkAndExtrasAndSaysSo() throws {
        let store = try career()
        let job = try coolant(store).offer
        let twin = try sibling(job)
        var draft = VoyageDraft(ship: try #require(store.state.player.activeShip), itinerary: VoyageItinerary(origin: ceres), revision: 0)
        try draft.itinerary.append(vesta, burn: .economy)
        try draft.updateFirst { stop in
            stop.offer = job
            stop.through = [twin]
            stop.purchases = [PurchaseLimit(item: water, quantity: 13, unitCeiling: 40)]
        }
        let quote = store.forecasts.itinerary(draft.itinerary)
        var both = draft
        let first = try both.removeJob(job, quote: quote, free: [water: 2], catalog: store.catalog)
        #expect(both.goods == [PurchaseLimit(item: water, quantity: 7, unitCeiling: 40)], "12 − 2 aboard = 10 needed; 3 extra; twin still needs 4")
        #expect(first.contains("still buys 7 × water") && first.contains("2 × water aboard now goes to the other work"), "\(first)")
        #expect(!first.contains("stays aboard as your cargo"), "The twin takes the 2 aboard: \(first)")
        let second = try both.removeJob(twin, quote: quote, free: [water: 2], catalog: store.catalog)
        #expect(both.goods.map(\.quantity) == [3] && second.contains("as you planned beyond the job"), "\(second)")
        #expect(second.contains("2 × water already aboard stays aboard as your cargo"), "\(second)")
        // A whole-hold sale holds to what it sold as quoted: freed water stays.
        var whole = draft
        try whole.updateFirst { $0.sell(nil, floor: 0) }
        let wholeQuote = store.forecasts.itinerary(whole.itinerary)
        let unquoted = try whole.removeJob(job, quote: wholeQuote, free: [water: 2], catalog: store.catalog)
        #expect(wholeQuote.stops.first?.projection == nil, "13 water can't load on this Pipit")
        #expect(whole.first?.disposition == .sell, "An unquoted stop is left as set, to be quoted again")
        #expect(unquoted.contains("can’t be quoted yet") && !unquoted.contains("stays aboard as your cargo"), "\(unquoted)")
        var exact = draft
        try exact.updateFirst { $0.purchases[0].quantity = 10 }
        _ = try exact.removeJob(job, quote: quote, free: [water: 2], catalog: store.catalog)
        let last = try exact.removeJob(twin, quote: quote, free: [water: 2], catalog: store.catalog)
        #expect(exact.goods.isEmpty && last.contains("no longer buys water"), "\(last)")
        #expect(throws: CommandRejection.self) { _ = try exact.removeJob(job, quote: quote, free: [:], catalog: store.catalog) }

        // Through the store, from the review a row was drawn from.
        let plan = try coolant(store).plan
        #expect(store.proposeVoyage(PlannerIntent(plan)) == nil)
        let review = try #require(store.voyageReview())
        try #require(store.editVoyage { try $0.updateFirst { $0.fuelReserve = 1 } }.wasAccepted)
        let stale = store.removeJob(job, from: review)
        #expect(stale.refusal?.contains("changed since") == true && store.voyageDraft?.first?.offer == job, "A stale row changes nothing")
        // With a sale of all free cargo set, the freed water is never added to it.
        let forecasts = { store.forecasts }
        let firstKey = try #require(store.voyageDraft?.first?.key)
        let selling = store.editVoyage { try $0.authorizeSale(firstKey, units: nil) { forecasts().itinerary($0) } }
        try #require(selling.wasAccepted)
        let shown = try #require(store.voyageReview())
        let quotedSale = shown.quote.stops.first?.projection?.receipt.manifest.plannedSale
        #expect(quotedSale?[water] == 0, "The job takes the water: the sale is the rest")
        let removal = store.removeJob(job, from: shown)
        #expect(removal.refusal == nil && store.voyageDraft?.first?.offer == nil && store.voyageDraft?.goods.isEmpty == true)
        #expect(removal.account?.contains("no longer buys water") == true, "\(removal.account ?? "")")
        let after = try #require(store.voyageDraft?.first)
        #expect(after.disposition != .sell && (after.saleUnits?[water] ?? 0) == 0, "Freed water stays aboard: \(after.disposition)")
        #expect(removal.account?.contains("keeps to the goods it was quoted to sell") == true || after.disposition == .keep)
        #expect(store.state.player.boardedShip?.cargo[water] == 2, "Cargo aboard stays")
    }

    /// Rafi and Quiet coolant on one crossing: the manifest shows the
    /// party and the direct job, each once, apart from free cargo.
    @Test func aMixedFlightManifestShowsThePartyAndTheDirectJob() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        var request = PlannerIntent(destination: vesta)
        request.cabin = try party(store, to: vesta, named: "Rafi Haddad")
        #expect(store.proposeVoyage(request) == nil)
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        let manifest = try #require(store.state.activeJourney?.manifest)
        #expect(manifest.passengers != nil && manifest.contract == job.offer)
        #expect(TransitView.sections(manifest) == [.party, .job])
        let held = store.state.consignments.filter { $0.ship == ship }
        let rows = TransitView.freeRows(manifest, signed: held)
        #expect(rows.map(\.item) == [machinery] && rows.first?.units == 1, "The 6 water are the job's, shown once")
        #expect(TransitView.sections(FlightManifest()) == [.empty])
    }
}

// MARK: - Planner decomposition: names, the dock strip and party edits

extension VoyagePlanTests {
    /// A stop's own instructions are named leg first (cap, reserve,
    /// departure rule, retry), then the wait at the dock call it leaves,
    /// and its work names end with them for a removal confirmation.
    @Test func instructionsAreNamedOnTheirLegThenTheWaitBeforeIt() throws {
        let store = try career()
        _ = try gatePlan(store)
        var draft = try #require(store.voyageDraft)
        #expect(draft.ports == [mars, vesta])
        let later = try #require(draft.stops.last)
        let day = CoreLoopCommandHandler.gameDaySeconds
        try draft.update(later.key) { stop in
            stop.maximumSpend = 1_500
            stop.fuelReserve = 4
            stop.departure = .window
            stop.response = .flexible(days: 2)
            stop.waitSeconds = day
        }
        let leg = "the leg to \(store.catalog.portName(vesta))"
        let from = store.catalog.portName(mars)
        let named = ["the \(1_500.credits) spending cap on \(leg)", "the fuel reserve of 4 on \(leg)",
                     "leaving \(from) at the next window", "retrying \(leg) for 2 days"]
        let wait = "the \(GameTimeText.interval(day)) wait at \(from)"
        #expect(draft.legInstructionNames(on: later.key, store.catalog) == named)
        #expect(draft.instructionNames(on: later.key, store.catalog) == named + [wait])
        #expect(Array(draft.workNames(on: later.key, store.catalog).suffix(5)) == named + [wait])
        #expect(draft.instructionNames(on: -1, store.catalog).isEmpty, "A stop off the route names nothing")
    }

    /// The dock strip's one line: the route, then jobs, parties and the
    /// goods the first leg still buys. No stops, no destination.
    @Test func theDockStripNamesTheRouteThenItsWork() throws {
        let store = try career()
        let catalog = store.catalog
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let water4 = "buy 4 \(catalog.good(water).lowercased())"
        #expect(store.voyageReview()?.summary(catalog) == "\(catalog.portName(vesta)) · 1 job · \(water4)")
        let (_, nell) = try gatePlan(store)
        #expect(store.voyageReview()?.summary(catalog)
                == "\(catalog.portName(mars)) → \(catalog.portName(vesta)) · 1 job · \(nell.partyLabel)")
        let empty = store.forecasts.review(VoyageDraft(ship: ship, itinerary: VoyageItinerary(origin: ceres), revision: 0))
        #expect(empty.summary(catalog) == "No destination yet")
    }

    /// A planned booking takes a one-party toggle on the same posting in
    /// place; swapping one party for another needs the captain.
    @Test func aPlannedPartyTakesOnlyAOnePartyToggleInPlace() throws {
        let store = try career()
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { gate in
            gate.parties.count >= 2 && gate.reserving([gate.parties[0].id, gate.parties[1].id]) != nil
        })
        let first = gate.parties[0].id, second = gate.parties[1].id
        let one = try #require(gate.reserving([first]))
        let both = try #require(gate.reserving([first, second]))
        let other = try #require(gate.reserving([second]))
        #expect(one.acceptsEdit(one) && one.acceptsEdit(both) && both.acceptsEdit(one))
        #expect(!one.acceptsEdit(other), "A swap replaces the booking")
    }
}

// MARK: Route rail (beta 24 route editor)

extension VoyagePlanTests {
    private func fits(_ view: some View, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view.environment(\.colorScheme, .dark))
            .sizeThatFits(in: CGSize(width: width, height: 20_000))
    }

    /// Every SwiftUI-hosted native control under `view`, in its frame.
    private func nativeControls(_ view: NSView, in root: NSView) -> [(NSControl, CGRect)] {
        view.subviews.flatMap { child -> [(NSControl, CGRect)] in
            let own = (child as? NSControl).map { [($0, $0.convert($0.bounds, to: root))] } ?? []
            return own + nativeControls(child, in: root)
        }
    }

    private func windowed(_ view: AnyView, size: CGSize, _ body: (NSView) throws -> Void) throws {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        try body(host)
    }

    /// Ceres → Mars with Nell, the Quiet Works water riding through to
    /// Vesta: each leg reads as one rail with its planet, ETA and the
    /// work it carries, from a narrow Cabin column to a wide desk, closed
    /// and with each stop's settings open. Looking never edits the plan.
    @Test(arguments: [CGFloat(300), 340, 400, 520, 760])
    func theRouteRailFitsNarrowAndWideColumns(_ width: CGFloat) throws {
        let store = try career()
        _ = try gatePlan(store)
        let planned = try #require(store.voyageDraft)
        let review = try #require(store.voyageReview())
        #expect(RouteLeg(0, review) == .next && RouteLeg(1, review) == .planned)
        let panel = fits(VoyagePlanPanel(store: store, review: review, compact: width < 400), width: width)
        #expect(panel.width <= width + 1, "panel at \(width): \(panel)")
        // At the 1,140 × 780 Flight column the closed plan stays within a
        // screen: no scrolling just to see both stops.
        if width >= 400 { #expect(panel.height < 640, "panel at \(width): \(panel)") }
        // Measured at its own width, not framed: a fixed dial or pull-down
        // that cannot shrink would report wider than the column.
        for index in planned.stops.indices {
            let card = fits(ItineraryStopCard(store: store, review: review, index: index,
                                              open: .constant(planned.stops[index].key), move: { _ in }, remove: {}), width: width)
            #expect(card.width <= width + 1, "stop \(index + 1) open at \(width): \(card)")
        }
        #expect(store.voyageDraft == planned)
    }

    /// In flight to Mars the first stop is locked and shows no keys; the
    /// rail marks it approved. Six stops still fit the narrow column.
    @Test func aFlyingLegAndASixStopRouteKeepTheirColumns() throws {
        let store = try career()
        _ = try gatePlan(store)
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        let flying = try #require(store.voyageReview())
        #expect(flying.locked == 1 && RouteLeg(0, flying) == .approved && RouteLeg(1, flying) == .planned)
        for width in [CGFloat(300), 400] {
            #expect(fits(VoyagePlanPanel(store: store, review: flying), width: width).width <= width + 1)
        }

        let six = try career()
        _ = try gatePlan(six)
        for port in [ceres, vesta, ceres, vesta] { try #require(six.editVoyage { try $0.extend(port) }.wasAccepted) }
        let review = try #require(six.voyageReview())
        #expect(review.draft.stops.count == 6)
        for width in [CGFloat(300), 400] {
            let size = fits(VoyagePlanPanel(store: six, review: review, compact: width < 400), width: width)
            #expect(size.width <= width + 1, "six stops at \(width): \(size)")
        }
    }

    /// The Vesta water job with its buy still planned, a unit ceiling, a
    /// spending cap, chosen units for sale with a floor and a retry: every
    /// stepper, switch and selector the stop offers, open in a narrow and
    /// a Flight column.
    private func limitedStop(_ store: GameStore) throws -> VoyageReview {
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage {
            try $0.updateFirst { stop in
                stop.maximumSpend = 400
                stop.fuelReserve = 2
                stop.response = .flexible(days: 3)
                if !stop.purchases.isEmpty { stop.purchases[0].unitCeiling = 30 }
            }
        }.wasAccepted)
        var review = try #require(store.voyageReview())
        let rows = StopSaleModel.rows(review.draft.stops[0], review.quote.stops.first)
        if case .success(let units) = StopSaleModel.start(review.draft.stops[0], rows, projected: review.quote.stops.first?.projection != nil) {
            let key = review.draft.stops[0].key
            let forecasts = store.forecasts
            try #require(store.editVoyage { try $0.authorizeSale(key, units: units) { forecasts.itinerary($0) } }.wasAccepted)
            review = try #require(store.voyageReview())
        }
        return review
    }

    @Test func aStopWithEveryLimitSetFitsItsColumn() throws {
        let store = try career()
        let review = try limitedStop(store)
        let stop = review.draft.stops[0]
        #expect(!stop.purchases.isEmpty && stop.maximumSpend == 400 && StopSaleModel.mode(stop) == .chosen, "\(stop)")
        let planned = store.voyageDraft
        for width in [CGFloat(300), 400, 560] {
            let card = fits(ItineraryStopCard(store: store, review: review, index: 0, open: .constant(stop.key),
                                              move: { _ in }, remove: {}), width: width)
            #expect(card.width <= width + 1, "open at \(width): \(card)")
            #expect(fits(VoyagePlanPanel(store: store, review: review), width: width).width <= width + 1)
        }
        #expect(store.voyageDraft == planned, "Laying out the controls never edits the plan")
    }

    /// A column narrow enough to drop the keys, the insert pull-down and
    /// the response pull-down below their labels still holds one native
    /// copy of each, hidden or not: nothing left behind to tab into or to
    /// answer an identifier lookup.
    @Test func narrowColumnsHoldOneCopyOfEachPullDown() throws {
        let store = try career()
        _ = try gatePlan(store)
        let review = try #require(store.voyageReview())
        func popups(_ view: some View, width: CGFloat) throws -> [String] {
            var found: [String] = []
            let content = view.frame(width: width).environment(\.colorScheme, .dark)
            try windowed(AnyView(content), size: CGSize(width: width, height: 3_000)) { host in
                found = nativeControls(host, in: host).compactMap { ($0.0 as? NSPopUpButton)?.title }
            }
            return found
        }
        for width in [CGFloat(760), 260] {
            let panel = try popups(VoyagePlanPanel(store: store, review: review), width: width)
            #expect(panel.count >= 3 && Set(panel).count == panel.count, "panel at \(width): \(panel)")
            for (index, stop) in review.draft.stops.enumerated() {
                let card = try popups(ItineraryStopCard(store: store, review: review, index: index, open: .constant(stop.key),
                                                        move: { _ in }, remove: {}), width: width)
                #expect(!card.isEmpty && Set(card).count == card.count, "stop \(index + 1) at \(width): \(card)")
            }
        }
    }

    /// Side by side while both parts fit at their natural widths, else the
    /// second drops below, indented; an absent control takes no room.
    @Test func besideOrBelowStacksOnlyWhenBothDoNotFit() {
        let pair = BesideOrBelow(spacing: 8, rowSpacing: 4, indent: 30) {
            Color.clear.frame(width: 150, height: 20)
            Color.clear.frame(width: 100, height: 28)
        }
        #expect(fits(pair, width: 258).height == 28)
        #expect(fits(pair, width: 257).height == 52)
        let alone = BesideOrBelow { Color.clear.frame(width: 150, height: 20); if Bool(false) { Color.red } }
        #expect(fits(alone, width: 100).height == 20)
    }

    /// The insert, extend, suggest, work, buy and response menus stay
    /// borderless AppKit pull-downs. Their steel face hugs the native
    /// button, so no part of the face is a dead target and nothing outside
    /// it opens a menu.
    @Test func aMenuFaceNeverDrawsBeyondItsNativeButton() throws {
        let titles = ["Suggest", "Insert a stop before Mars", "Continue after Earth-Luna", "If terms fail under orders: Retry for 30 days"]
        for title in titles {
            let face = Menu { Button("Vesta") {} } label: { Label(title, systemImage: "plus.circle") }
                .planMenuFace()
                .fixedSize()
                .environment(\.colorScheme, .dark)
            try windowed(AnyView(face), size: CGSize(width: 600, height: 80)) { host in
                let outer = CGRect(origin: .zero, size: host.fittingSize)
                let buttons = nativeControls(host, in: host).filter { $0.0 is NSPopUpButton || String(describing: type(of: $0.0)).contains("Popup") }
                let button = try #require(buttons.first?.1, "\(title) is a native pull-down")
                // Native popups sit at the top-left of an unflipped host: compare sizes and the gap on each side.
                let insetX = PlanMenuFace.inset.width, insetY = PlanMenuFace.inset.height
                #expect(outer.width - button.width <= 2 * insetX + 1, "\(title): face \(outer) button \(button)")
                #expect(outer.height - button.height <= 2 * insetY + 1, "\(title): face \(outer) button \(button)")
                #expect(button.width <= outer.width + 1 && button.height <= outer.height + 1, "\(title): face \(outer) button \(button)")
            }
        }
    }

    /// An owed deadline reads late; a bonus window only reads missed, in a
    /// quiet tone, with its signed days and hours. Cutoffs are inclusive,
    /// so on the dot reads at cutoff, and no ETA reads nothing.
    @Test func owedDeadlinesReadLateAndMissedBonusesReadMissed() {
        let hours: Int64 = 3_600
        #expect(StopCopy.reading(-13 * hours, .owed) == .init(text: DeliveryMargin(seconds: -13 * hours).label, tone: .late))
        #expect(StopCopy.reading(0, .owed) == .init(text: "At cutoff", tone: .cutoff))
        #expect(StopCopy.reading(5 * hours, .owed)?.tone == .good)
        let missed = StopCopy.reading(-13 * hours - 1_200, .bonus)
        #expect(missed == .init(text: "missed by " + GameTimeText.interval(13 * hours + 1_200), tone: .quiet))
        #expect(missed?.text.contains("late") == false)
        #expect(StopCopy.reading(0, .bonus) == .init(text: "At cutoff", tone: .cutoff))
        #expect(StopCopy.reading(2 * hours, .bonus) == .init(text: DeliveryMargin(seconds: 2 * hours).label, tone: .good))
        #expect(StopCopy.reading(2 * hours, .fallback)?.tone == .quiet)
        #expect(StopCopy.reading(nil, .owed) == nil && StopCopy.reading(nil, .bonus) == nil)
    }

    /// Ceres → Mars with Nell, the Quiet Works water on to Vesta: Nell's
    /// early bonus is missed, not late, and her connection is owed. At
    /// Vesta the water pays base plus the early bonus only; the missed
    /// priority bonus reads missed, never late, and never adds on.
    @Test func theMixedRouteSaysWhichBonusPaysAndWhichWasMissed() throws {
        let store = try career()
        let (job, nell) = try gatePlan(store)
        let review = try #require(store.voyageReview())
        let arrival = try #require(review.quote.stops.first?.arrival)

        // The playtest case: Nell lands inside her connection but after her bonus cutoff.
        try #require(nell.bonus > 0 && arrival > nell.priorityBy && arrival <= nell.dueAt)
        let passengers = StopCopy.passengerWindows(nell, at: arrival)
        #expect(passengers.map(\.kind) == (nell.bonus > 0 ? [.owed, .bonus] : [.owed]))
        #expect(StopCopy.reading(passengers[0].margin, .owed)?.tone == (arrival <= nell.dueAt ? .good : .late))
        if nell.bonus > 0 {
            #expect(passengers[1].label == "Early bonus \(nell.bonus.credits)")
            if arrival > nell.priorityBy {
                #expect(StopCopy.reading(passengers[1].margin, .bonus)?.tone == .quiet)
                #expect(StopCopy.reading(passengers[1].margin, .bonus)?.text.hasPrefix("missed by ") == true)
                #expect(StopCopy.passengerPays(nell, at: arrival, underParty: true) == "pays \(nell.fare.credits)")
            }
        }

        let delivery = try #require(review.deliveries(at: 1).first { $0.offer.id == job.id })
        let lane = delivery.offer.lane
        let tier = StopCopy.tier(delivery.offer, at: delivery.eta)
        #expect(tier == .early && lane.priorityBonus > 0, "the water lands after its priority cutoff, before its early one")
        #expect(delivery.payment == delivery.offer.payout(at: try #require(delivery.eta)))
        let windows = StopCopy.freightWindows(delivery)
        #expect(windows.first == .init(label: "Freight due", margin: delivery.dueMargin, kind: .owed, cutoff: delivery.offer.dueAt))
        switch tier {
        case .early:
            #expect(StopCopy.freightPays(delivery) == "pays \(delivery.payment.credits) · base \(lane.payment.credits) + early \(lane.earlyBonus.credits)")
            let priority = try #require(windows.first { $0.label.hasPrefix("Freight priority bonus") })
            #expect(priority.kind == .bonus && StopCopy.reading(priority.margin, .bonus)?.tone == .quiet)
            #expect(StopCopy.reading(priority.margin, .bonus)?.text.hasPrefix("missed by ") == true)
            let early = try #require(windows.first { $0.label.hasPrefix("Freight early bonus") })
            #expect(early.kind == .bonus && StopCopy.reading(early.margin, .bonus)?.tone != .quiet)
        case .priority:
            #expect(windows.contains { $0.kind == .fallback && $0.label.hasSuffix("if priority slips") })
        default:
            #expect(!StopCopy.freightPays(delivery).contains("+"))
        }
        // The engine's tiers, at each inclusive cutoff and past due.
        let offer = delivery.offer
        #expect(StopCopy.tier(offer, at: offer.priorityBy) == .priority)
        #expect(StopCopy.tier(offer, at: offer.earlyBy) == (offer.earlyBy == offer.priorityBy ? .priority : .early))
        #expect(StopCopy.tier(offer, at: offer.dueAt) == .base)
        #expect(StopCopy.tier(offer, at: GameTime(elapsedSeconds: offer.dueAt.elapsedSeconds + 1)) == .unpaid)
        #expect(StopCopy.tier(offer, at: nil) == .unpaid)
    }

    /// The water's own lane has separate cutoffs: landing by priority, the
    /// early bonus is only a fallback. A customer lane sharing one cutoff
    /// for both shows a single bonus, never one "if priority slips".
    @Test func anEarlyBonusShowsOnlyAsItsOwnTier() throws {
        let store = try career()
        let water = try coolant(store).offer
        try #require(water.earlyBy > water.priorityBy && water.lane.earlyBonus > 0)
        let byPriority = StopCopy.freightWindows(water, eta: water.priorityBy)
        #expect(byPriority.map(\.kind) == [.owed, .bonus, .fallback])
        #expect(byPriority.last?.label == "Freight early bonus \(water.lane.earlyBonus.credits) if priority slips")
        let byEarly = StopCopy.freightWindows(water, eta: water.earlyBy)
        #expect(byEarly.map(\.kind) == [.owed, .bonus, .bonus])
        #expect(StopCopy.reading(byEarly[1].margin, .bonus)?.tone == .quiet && StopCopy.reading(byEarly[2].margin, .bonus)?.tone == .cutoff)
        #expect(StopCopy.freightWindows(water, eta: nil).allSatisfy { $0.margin == nil })

        let shared = try #require(store.state.board.offers.first { $0.earlyBy == $0.priorityBy && $0.lane.earlyBonus > 0 },
                                  "a customer lane on the board shares its cutoffs")
        for eta in [shared.priorityBy, GameTime(elapsedSeconds: shared.priorityBy.elapsedSeconds + 3_600)] {
            let windows = StopCopy.freightWindows(shared, eta: eta)
            #expect(windows.map(\.kind) == [.owed, .bonus], "\(windows)")
            #expect(!windows.contains { $0.label.hasPrefix("Freight early bonus") })
        }
    }

    /// The Cabin and Flight details beside the rail read Nell's bonus and
    /// connection from the same windows: quoted, the bonus is missed, not
    /// late. Unquoted they show only exact deadlines, never a margin from
    /// the dock clock; a fuel-and-time preview of her own route gives a
    /// labelled, conditional ETA, and a leg to another port gives none.
    @Test func flightDetailsReadPassengersFromTheRailsWindows() throws {
        let store = try career()
        let (_, nell) = try gatePlan(store)
        let draft = try #require(store.voyageDraft)
        let leg = try #require(store.forecasts.firstLeg(of: draft.itinerary))
        let quoted = try #require(StopCopy.landing(leg, preview: nil, for: nell))
        #expect(quoted == .init(at: try #require(store.voyageReview()?.quote.stops.first?.arrival), quoted: true))
        #expect(quoted.label == "ETA " + GameTimeText.day(quoted.at))
        #expect(leg.net != nil && StopCopy.quotedFares(leg, landing: quoted) == leg.fares && leg.fares == nell.fare)
        #expect(StopCopy.quotedFares(leg, landing: nil) == nil && StopCopy.quotedFares(nil, landing: quoted) == nil)
        #expect(StopCopy.quotedFares(leg, landing: .init(at: quoted.at, quoted: false)) == nil, "a preview prices no fares")

        let lines = StopCopy.passengerLines(nell, landing: quoted)
        let windows = StopCopy.passengerWindows(nell, at: quoted.at)
        let bonus = try #require(lines.bonus)
        #expect(bonus.label == "Early bonus \(nell.bonus.credits) · " + GameTimeText.day(nell.priorityBy))
        #expect(bonus.value == StopCopy.reading(windows[1].margin, .bonus)?.text && bonus.value.hasPrefix("missed by "))
        #expect(bonus.tone == .quiet && !bonus.value.contains("late"))
        #expect(lines.connection == .init(label: "Passenger connection · " + quoted.label,
                                          value: try #require(StopCopy.reading(windows[0].margin, .owed)).text, tone: .good))

        // No quote: terms only, at their exact cutoffs.
        #expect(StopCopy.landing(nil, preview: nil, for: nell) == nil)
        #expect(StopCopy.landing(leg, preview: nil, from: ceres, to: vesta) { _ in true } == nil, "a leg to Mars never times a party for Vesta")
        let departure = try #require(leg.departure)
        #expect(StopCopy.landing(leg, preview: nil, from: ceres, to: mars) { $0 == departure } == quoted, "boarding is checked at the leg's departure")
        #expect(StopCopy.landing(leg, preview: nil, from: ceres, to: mars) { $0 != departure } == nil, "a quoted leg the party can't board")
        let routesNow = store.transferPlanner.routes(from: store.state, to: mars, catalog: store.catalog, windows: false)
        var boardable = try #require(routesNow.first { $0.withinTank })
        boardable.departureElapsedSeconds = departure.elapsedSeconds + 60
        #expect(StopCopy.landing(nil, preview: boardable, from: ceres, to: mars) { $0 != departure } != nil, "the preview alone would time her")
        #expect(StopCopy.landing(leg, preview: boardable, from: ceres, to: mars) { $0 != departure } == nil,
                "no preview stands in for a quoted leg the party can't board")
        // The booking's own window, at both ends.
        #expect(StopCopy.boards(nell, at: nell.readyAt) && StopCopy.boards(nell, at: nell.closesAt))
        #expect(!StopCopy.boards(nell, at: GameTime(elapsedSeconds: nell.readyAt.elapsedSeconds - 1)))
        #expect(!StopCopy.boards(nell, at: GameTime(elapsedSeconds: nell.closesAt.elapsedSeconds + 1)))
        // The engine priced this landing, so the rail and panels may say it pays.
        let stop = try #require(store.voyageReview()?.quote.stops.first)
        #expect(StopCopy.priced(stop) && !StopCopy.priced(nil) && leg.flies)
        let unquoted = StopCopy.passengerLines(nell, landing: nil)
        #expect(unquoted.bonus == .init(label: "Early bonus \(nell.bonus.credits)", value: "by " + GameTimeText.deadline(nell.priorityBy), tone: .plain))
        #expect(unquoted.connection == .init(label: "Passenger connection", value: "by " + GameTimeText.deadline(nell.dueAt), tone: .plain))

        // A fuel-and-time preview of her own route: conditional, and labelled so.
        let routes = store.transferPlanner.routes(from: store.state, to: mars, catalog: store.catalog, windows: false)
        var economy = try #require(routes.first { $0.burnProfile == .economy && $0.withinTank })
        let preview = try #require(StopCopy.landing(nil, preview: economy, for: nell))
        #expect(!preview.quoted && preview.at.elapsedSeconds == economy.arrivalElapsedSeconds)
        #expect(StopCopy.passengerLines(nell, landing: preview).connection.label.hasPrefix("Passenger connection · preview ETA "))
        #expect(StopCopy.passengerLines(nell, landing: preview).bonus?.label.hasSuffix(" · preview") == true)
        #expect(StopCopy.landing(nil, preview: economy, from: ceres, to: vesta) { _ in true } == nil, "another route's preview")
        var elsewhere = economy
        elsewhere.origin = TransferLocationID(rawValue: vesta.rawValue)
        #expect(StopCopy.landing(nil, preview: elsewhere, for: nell) == nil, "a preview from another port")
        var tooEarly = economy
        tooEarly.departureElapsedSeconds = min(nell.readyAt.elapsedSeconds, nell.postedAt.elapsedSeconds) - 1
        #expect(StopCopy.landing(nil, preview: tooEarly, for: nell) == nil, "a departure before Nell is ready")
        var tooLate = economy
        tooLate.departureElapsedSeconds = nell.closesAt.elapsedSeconds + 1
        #expect(StopCopy.landing(nil, preview: tooLate, for: nell) == nil, "a departure Nell can't board")
        economy.feasibility = .exceedsTankCapacity
        #expect(StopCopy.landing(nil, preview: economy, for: nell) == nil, "out of range")

        // On the bonus cutoff it pays; past the connection she is late.
        let onCutoff = StopCopy.passengerLines(nell, landing: .init(at: nell.priorityBy, quoted: true))
        #expect(onCutoff.bonus?.value == "At cutoff" && onCutoff.bonus?.tone == .cutoff)
        let overdue = StopCopy.passengerLines(nell, landing: .init(at: GameTime(elapsedSeconds: nell.dueAt.elapsedSeconds + 3_600), quoted: true))
        #expect(overdue.connection.tone == .late && overdue.connection.value.hasSuffix("late"))
        #expect(overdue.bonus?.tone == .quiet, "a missed bonus stays quiet even when the connection is late")
    }

    /// The Flight job lines show each true bonus tier with its exact
    /// cutoff: terms alone without a quoted landing, earned or missed with
    /// one, and a single bonus where the cutoffs coincide.
    @Test func flightJobBonusesAreTheRailsTiers() throws {
        let store = try career()
        let water = try coolant(store).offer
        let terms = StopCopy.bonusWindows(water, eta: nil)
        #expect(terms.map(\.cutoff) == [water.priorityBy, water.earlyBy] && terms.allSatisfy { $0.margin == nil })
        #expect(terms.allSatisfy { StopCopy.reading($0.margin, $0.kind) == nil })
        let missed = StopCopy.bonusWindows(water, eta: GameTime(elapsedSeconds: water.earlyBy.elapsedSeconds + 60))
        #expect(missed.allSatisfy { StopCopy.reading($0.margin, $0.kind)?.tone == .quiet })
        #expect(missed.allSatisfy { StopCopy.reading($0.margin, $0.kind)?.text.hasPrefix("missed by ") == true })
        let overdue = StopCopy.freightWindows(water, eta: GameTime(elapsedSeconds: water.dueAt.elapsedSeconds + 60))
        #expect(StopCopy.reading(overdue[0].margin, .owed)?.tone == .late, "only the owed due date reads late")
        #expect(overdue.dropFirst().allSatisfy { StopCopy.reading($0.margin, $0.kind)?.tone == .quiet })
        let shared = try #require(store.state.board.offers.first { $0.earlyBy == $0.priorityBy && $0.lane.earlyBonus > 0 })
        #expect(StopCopy.bonusWindows(shared, eta: nil).count == 1)
    }

    /// A stop held or flagged on its own limits keeps a projection, but it
    /// won't fly as quoted, so the shared readings the rail, the Cabin and
    /// the Flight details use price nothing there, as the engine's flies rule.
    @Test func aStopHeldOnItsLimitsShowsNoPay() throws {
        let store = try career()
        let review = try limitedStop(store)
        let key = review.draft.stops[0].key
        try #require(store.editVoyage(from: review.draft) { try $0.update(key) { $0.maximumSpend = 1 } }.wasAccepted)
        let held = try #require(store.voyageReview())
        let stop = try #require(held.quote.stops.first)
        let leg = try #require(store.forecasts.firstLeg(of: held.draft.itinerary))
        try #require(stop.projection != nil && !stop.onlySaleFloorFails && (stop.issue != nil || stop.waitsOnLimits),
                     "a 1 cr cap holds or flags the stop: \(String(describing: stop.issue)) waits \(stop.waitsOnLimits)")
        #expect(!StopCopy.priced(stop))
        #expect(!leg.flies)
        let landing = StopCopy.Landing(at: try #require(leg.arrival ?? stop.arrival), quoted: true)
        #expect(StopCopy.quotedFares(leg, landing: landing) == nil)
    }

    /// Nell on the dot: the bonus still pays and the price says where the
    /// rest came from. Past her connection the fare is returned: late.
    @Test func aPassengerBonusOnTheDotPaysAndAMissedConnectionIsLate() throws {
        let store = try career()
        let (_, nell) = try gatePlan(store)
        try #require(nell.bonus > 0)
        let onTheDot = StopCopy.passengerWindows(nell, at: nell.priorityBy)
        #expect(StopCopy.reading(onTheDot[1].margin, .bonus) == .init(text: "At cutoff", tone: .cutoff))
        #expect(StopCopy.passengerPays(nell, at: nell.priorityBy, underParty: false)
                == "pays \((nell.fare + nell.bonus).credits) · fares \(nell.fare.credits) + early \(nell.bonus.credits)")
        #expect(StopCopy.passengerPays(nell, at: nell.priorityBy, underParty: true)
                == "pays \((nell.fare + nell.bonus).credits) · with early \(nell.bonus.credits)")
        let due = StopCopy.passengerWindows(nell, at: nell.dueAt)
        #expect(StopCopy.reading(due[0].margin, .owed) == .init(text: "At cutoff", tone: .cutoff))
        let late = StopCopy.passengerWindows(nell, at: GameTime(elapsedSeconds: nell.dueAt.elapsedSeconds + 3_600))
        #expect(StopCopy.reading(late[0].margin, .owed)?.tone == .late)
        #expect(StopCopy.passengerPays(nell, at: GameTime(elapsedSeconds: nell.dueAt.elapsedSeconds + 3_600), underParty: true) == "pays \(0.credits) at this ETA")
    }

    /// In flight to Mars the water is signed and Nell is aboard, so the
    /// stop no longer says they will sign or board; the leg says when it
    /// left on what burn. A flight that doesn't carry them says so, and
    /// goods bought for a job never make it signed.
    @Test func theLegInFlightSaysWhatItCarriesNotWhatItWillDo() throws {
        let store = try career()
        let (job, nell) = try gatePlan(store)
        let docked = try #require(store.voyageReview())
        #expect(!StopCopy.unquotedInFlight(docked, index: 0, flight: store.state.activeJourney))
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        let flight = try #require(store.state.activeJourney)
        let catalog = store.catalog
        let review = try #require(store.voyageReview())
        let planned = try #require(review.jobs.first { $0.id == job.id }).planned
        #expect(StopCopy.signed(planned, on: flight, store.state.consignments))
        #expect(StopCopy.boarded(nell, on: flight))
        #expect(StopCopy.jobDetail(planned, blocked: false, signed: true, catalog) == "\(planned.lane.name) · signed at Ceres")
        #expect(StopCopy.partyDetail(nell, blocked: false, boarded: true, leavesHere: true, catalog) == "Boarded at Ceres · \(nell.baggageLabel)")
        #expect(flight.burnProfile == .economy)
        #expect(StopCopy.flown(flight, planned: mars, catalog) == ["Economy", "left Ceres " + GameTimeText.stamp(flight.departedAt)])
        #expect(StopCopy.flown(flight, planned: vesta, catalog).last == "bound for Mars instead")
        // In the air the quote has no berth: every stop reads a calm note,
        // not a fault. Another ship's flight, or none, never quiets them.
        #expect(review.quote.stops.first?.issue?.reason == .wrongStation && RouteLeg(0, review) == .approved)
        #expect(review.draft.stops.indices.allSatisfy { StopCopy.unquotedInFlight(review, index: $0, flight: flight) })
        var otherShip = flight
        otherShip.ship = ShipID(rawValue: "ship.someone-else")
        #expect(!StopCopy.unquotedInFlight(review, index: 1, flight: otherShip))
        #expect(!StopCopy.unquotedInFlight(review, index: 0, flight: nil))

        // The same leg flown without the contract or the party aboard.
        var empty = flight
        empty.manifest = FlightManifest(cargo: flight.manifest.cargo)
        #expect(!StopCopy.signed(planned, on: empty, []))
        #expect(!StopCopy.boarded(nell, on: empty))
        #expect(StopCopy.jobDetail(planned, blocked: false, signed: false, catalog) == "\(planned.lane.name) · not signed on this flight")
        #expect(StopCopy.partyDetail(nell, blocked: false, boarded: false, leavesHere: false, catalog)
                == "Didn’t board at Ceres · leaves at Mars · \(nell.baggageLabel)")
        // Before the leg leaves the old promises stand.
        #expect(StopCopy.jobDetail(planned, blocked: false, signed: nil, catalog).hasSuffix("signs at Ceres when its leg departs"))
        #expect(StopCopy.partyDetail(nell, blocked: false, boarded: nil, leavesHere: true, catalog).hasPrefix("Boards at Ceres by "))
        #expect(!StopCopy.pastBuy(from: "Ceres").contains("unpaid") && !StopCopy.pastBuy(from: "Ceres").contains("signed"))
    }

    /// Set PLAN_SNAPSHOTS=1 (TEST_RUNNER_PLAN_SNAPSHOTS under xcodebuild)
    /// to write PNGs of the plan in the sandboxed test host's temporary
    /// folder: the mixed Mars and Vesta route closed and open, in flight
    /// and with six stops, at Cabin, Flight and desk widths.
    @Test func writePlanSnapshotsWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["PLAN_SNAPSHOTS"] != nil else { return }
        let directory = FileManager.default.temporaryDirectory.appending(path: "PlanSnapshots", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try career()
        _ = try gatePlan(store)
        let review = try #require(store.voyageReview())
        for width in [CGFloat(300), 400, 560] {
            try snapshot(VoyagePlanPanel(store: store, review: review, compact: width < 400), width: width,
                         to: directory.appending(path: "plan-\(Int(width)).png"))
            for index in review.draft.stops.indices {
                try snapshot(ItineraryStopCard(store: store, review: review, index: index,
                                               open: .constant(review.draft.stops[index].key), move: { _ in }, remove: {}),
                             width: width, to: directory.appending(path: "stop\(index + 1)-open-\(Int(width)).png"))
            }
        }
        let limited = try career()
        let review2 = try limitedStop(limited)
        do {
            // The Flight job lines for the direct Vesta leg: quoted, then without a quote.
            let draft = review2.draft
            let leg = limited.forecasts.firstLeg(of: draft.itinerary)
            for (name, quoted) in [("quoted", leg), ("unquoted", nil)] {
                try snapshot(FlightCargoChoices(store: limited, draft: draft, ship: limited.state.player.boardedShip, destination: vesta,
                                                offer: draft.first?.offer, goods: draft.goods, planLeg: quoted,
                                                pick: { _, _ in }, removePurchase: { _ in }),
                             width: 400, to: directory.appending(path: "flight-job-\(name)-400.png"))
            }
        }
        for width in [CGFloat(300), 400] {
            try snapshot(ItineraryStopCard(store: limited, review: review2, index: 0, open: .constant(review2.draft.stops[0].key),
                                           move: { _ in }, remove: {}),
                         width: width, to: directory.appending(path: "limits-open-\(Int(width)).png"))
        }
        try #require(limited.flyPlan(try authorize(limited, .fly)).wasAccepted)
        try snapshot(VoyagePlanPanel(store: limited, review: try #require(limited.voyageReview())), width: 400,
                     to: directory.appending(path: "limits-flying-400.png"))
        if let nell = review.draft.first?.cabin {
            let leg = store.forecasts.firstLeg(of: review.draft.itinerary)
            try snapshot(FlightPartySummary(cabin: nell, planLeg: leg, withJob: true), width: 400,
                         to: directory.appending(path: "party-quoted-400.png"))
            try snapshot(FlightPartySummary(cabin: nell, planLeg: nil, withJob: true), width: 400,
                         to: directory.appending(path: "party-unquoted-400.png"))
            let quotes = store.transferPlanner.routes(from: store.state, to: mars, catalog: store.catalog, windows: false)
            for (name, legs) in [("quoted", true), ("preview", false)] {
                let draft = review.draft
                try snapshot(CabinFlightPanel(store: store, booking: nell, departure: leg?.departure, quotes: quotes,
                                              leg: { burn in legs ? store.forecasts.firstLeg(of: draft.itinerary) { $0.burn = burn } : nil },
                                              burn: .constant(draft.first?.burn ?? .economy), preview: .constant(nil), review: nil, edit: {})
                                .frame(height: 900),
                             width: 400, to: directory.appending(path: "cabin-\(name)-400.png"))
            }
        }
        try snapshot(VoyagePlanPanel(store: store, review: review).environment(\._colorSchemeContrast, .increased), width: 400,
                     to: directory.appending(path: "plan-400-contrast.png"))
        let six = try career()
        _ = try gatePlan(six)
        for port in [ceres, vesta, ceres, vesta] { try #require(six.editVoyage { try $0.extend(port) }.wasAccepted) }
        try snapshot(VoyagePlanPanel(store: six, review: try #require(six.voyageReview())), width: 400,
                     to: directory.appending(path: "plan-six-400.png"))
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        try snapshot(VoyagePlanPanel(store: store, review: try #require(store.voyageReview())), width: 400,
                     to: directory.appending(path: "plan-flying-400.png"))
        print("Plan snapshots: \(directory.path)")
    }

    private func snapshot(_ view: some View, width: CGFloat, to url: URL) throws {
        let height = min(4_000, fits(view.frame(width: width).padding(10), width: width + 20).height)
        let size = CGSize(width: width + 20, height: height)
        let content = view.frame(width: width).padding(10).frame(width: size.width, height: size.height, alignment: .top)
            .foregroundStyle(PortPalette.ink).background(PortPalette.instrument).environment(\.colorScheme, .dark)
        try windowed(AnyView(content), size: size) { host in
            host.display()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        }
    }
}
