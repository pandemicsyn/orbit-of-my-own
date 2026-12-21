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
            #expect(try draft.assign(next, to: key, catalog).isEmpty)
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
        #expect(after.contains("Nell Ward") && after.contains("couldn’t board"))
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
        #expect(store.resolveVoyage(choice, .stopFirst) == .done)
        let draft = try #require(store.voyageDraft)
        #expect(draft.ports == [earth, vesta] && draft.first?.offer == charter.offer && draft.first?.through == [job.offer])

        // Nell for Mars can't be added before the charter without asking.
        var request = PlannerIntent(destination: mars)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        let nell = try #require(store.proposeVoyage(request))
        #expect(store.resolveVoyage(nell, .keep) == .done)
        #expect(store.voyageDraft == draft, "Backing out keeps the charter guest in full")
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
        #expect(result.removed == ["Nell Ward to Mars"])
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
        let saved = try #require(store.voyageDraft)
        var extended = saved
        try extended.extend(earth)
        #expect(extended.first?.response == nil && extended.first?.purchases.first?.unitCeiling == 900)
        #expect(saved.backupsLost(in: extended, store.catalog).count == 1, "A lost backup is named before saving")
        #expect(extended.first?.purchases.first?.item == item)
    }

    @Test func aStoppedOrderLegReturnsForReviewWithItsOwnLimits() throws {
        let store = try career()
        let job = try coolant(store)
        var leg = ScheduledLeg(plan: job.plan)
        leg.maximumSpend = 321
        leg.fuelReserve = 3
        #expect(store.reviewStoppedLeg(leg))
        let draft = try #require(store.voyageDraft)
        #expect(draft.first?.offer == job.offer && draft.first?.maximumSpend == 321 && draft.fuelReserve == 3)
        #expect(!store.reviewStoppedLeg(leg), "A plan already saved is the captain's and is kept")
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
}
