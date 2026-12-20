import AppKit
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

/// The beta 22 playtest: a Pipit at Ceres with 2 water and 1 machinery,
/// a six-water delivery to Vesta and a carry-on traveler for Vesta.
@MainActor
struct VoyagePlanTests {
    private let ceres = StationID(rawValue: "station.ceres-mining-one")
    private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
    private let vesta = StationID(rawValue: "station.vesta-quiet-works")
    private let water = CommodityID(rawValue: "commodity.water")

    private func career(archive: VoyageDraftArchive? = nil, clock: TestUptime? = nil) throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = if let clock {
            GameStore(scenario: scenario, repository: nil, clock: StillClock(), drafts: archive,
                      gameSecondsPerRealSecond: 1, uptime: { clock.seconds })
        } else {
            GameStore(scenario: scenario, repository: nil, clock: StillClock(), drafts: archive)
        }
        var license = try #require(store.catalog.registry?.draft())
        license.origin = .ownName
        try #require(store.send(.signLicense(license)).wasAccepted)
        return store
    }

    /// The Vesta water job and the plan that loads its missing units.
    private func vestaJob(_ store: GameStore) throws -> (offer: FreightOffer, plan: LoadPlan) {
        let preview = try #require(store.forecasts.jobs.first { $0.offer.destination == vesta && $0.offer.commodity == water })
        return (preview.offer, try #require(preview.best))
    }

    @Test func playtestCaseStartsWithTwoWaterAndMachineryAboard() throws {
        let store = try career()
        let ship = try #require(store.state.player.boardedShip)
        #expect(store.state.player.currentStation == ceres)
        #expect(ship.cargo[water] == 2)
        #expect(ship.cargo[CommodityID(rawValue: "commodity.machinery")] == 1)
        let job = try vestaJob(store)
        #expect(job.offer.quantity == 6)
        #expect(job.plan.purchases.first?.quantity == 4)
    }

    @Test func lookingAtMarsThenVestaNeverWipesTheLoadedVestaJob() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let wallet = store.state.player.credits
        #expect(store.voyage.propose(PlannerIntent(job.plan), in: store.state) == nil)
        let planned = try #require(store.voyageDraft)
        #expect(planned.jobs == [job.offer] && planned.destination == vesta)
        #expect(planned.goods.isEmpty, "Cargo already bought is never proposed again")
        let status = try #require(store.voyageReview()?.jobs.first?.status)
        #expect(status == .aboard)

        // Looking at Mars asks first and changes nothing.
        let choice = try #require(store.voyage.propose(PlannerIntent(destination: mars), in: store.state))
        #expect(choice.kind == .destination && choice.target == mars)
        #expect(choice.options == [.keep, .replace, .stopFirst, .stopAfter])
        #expect(choice.dropped.jobs == [job.offer])
        #expect(store.voyageDraft == planned)
        store.voyage.resolve(choice, .keep, in: store.state)
        #expect(store.voyageDraft == planned)
        // Going back to Vesta keeps the job. No spot flight was implied.
        #expect(store.voyage.propose(PlannerIntent(destination: vesta), in: store.state) == nil)
        #expect(store.voyageDraft?.jobs == [job.offer])
        #expect(store.state.player.credits == wallet)
        #expect(store.state.activeJourney == nil)

        // A Mars stop first keeps the job, flagged until the route is direct.
        let again = try #require(store.voyage.propose(PlannerIntent(destination: mars), in: store.state))
        store.voyage.resolve(again, .stopFirst, in: store.state)
        let through = try #require(store.voyageReview())
        #expect(through.draft.stops == [mars, vesta] && through.draft.jobs == [job.offer])
        #expect(through.conflicts == [.through(job.offer, first: mars)])
        #expect(through.blocked)
        store.voyage.update(ship, at: store.state.currentTime) { $0.flyFirst(to: vesta) }
        #expect(store.voyageDraft?.stops == [vesta, mars])
        #expect(store.voyageReview()?.conflicts.isEmpty == true)

        // Replacing is explicit and names the dropped job.
        let replace = try #require(store.voyage.propose(PlannerIntent(destination: StationID(rawValue: "station.earth-luna-gateway")), in: store.state))
        store.voyage.resolve(replace, .replace, in: store.state)
        #expect(store.voyageDraft?.jobs.isEmpty == true)
        #expect(store.state.player.credits == wallet)
    }

    @Test func vestaPassengerJoinsThePlanWithoutLosingLimitsOrTheJob() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        #expect(store.voyage.propose(PlannerIntent(job.plan), in: store.state) == nil)
        // The missing units are proposed, not bought.
        let proposed = try #require(store.voyageDraft?.goods.first)
        #expect(proposed.item == water && proposed.quantity == 4 && proposed.baseline == 2)
        #expect(store.state.player.boardedShip?.cargo[water] == 2)
        store.voyage.update(ship, at: store.state.currentTime) {
            $0.fuelReserve = 3
            $0.limits.maximumSpend = 900
        }
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { $0.id == vesta })
        let carryOn = try #require(gate.parties.first { $0.baggage == 0 && $0.canBoard(at: store.state.currentTime) })
        var request = PlannerIntent(destination: vesta)
        request.cabin = gate.reserving([carryOn.id])
        #expect(store.voyage.propose(request, in: store.state) == nil, "Same stop: both intents join the plan")
        let draft = try #require(store.voyageDraft)
        #expect(draft.jobs == [job.offer])
        #expect(draft.cabin?.partyIDs == [carryOn.id])
        #expect(draft.fuelReserve == 3 && draft.limits.maximumSpend == 900)
        #expect(draft.goods.first?.quantity == 4)
        // This baseline flies one commitment per departure. The plan says so
        // and offers explicit choices instead of picking one.
        // The engine flies both on one crossing, so nothing blocks.
        let review = try #require(store.voyageReview())
        #expect(review.conflicts.isEmpty && !review.blocked)
        // Orders opens the same plan with both commitments and the limits.
        let route = try #require(OrderRoute(state: store.state, catalog: store.catalog,
                                            planner: store.transferPlanner, draft: draft))
        #expect(route.current.leg.offer == job.offer && route.current.leg.cabin == draft.cabin)
        #expect(route.current.leg.fuelReserve == 3 && route.current.leg.maximumSpend == 900)
        #expect(route.current.leg.purchases.first?.quantity == 4)
        // Dropping the job is an explicit removal that keeps the party.
        store.voyage.update(ship, at: store.state.currentTime) { $0.removeJob(job.offer.id) }
        let passengers = try #require(store.voyageReview())
        #expect(passengers.conflicts.isEmpty)
        #expect(passengers.draft.cabin?.partyIDs == [carryOn.id])
        #expect(passengers.draft.fuelReserve == 3 && passengers.draft.limits.maximumSpend == 900)
    }

    @Test func loadsBoughtAnywhereCompleteTheProposalOnce() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let draft = try #require(store.voyageDraft)
        #expect(store.proposedPurchase(draft) == .buy(commodity: water, quantity: 4, station: ceres, ship: ship))
        try #require(store.send(.buy(commodity: water, quantity: 3, station: ceres, ship: ship)).wasAccepted)
        let partial = try #require(store.voyageDraft)
        #expect(store.proposedPurchase(partial) == .buy(commodity: water, quantity: 1, station: ceres, ship: ship))
        #expect(store.voyageReview()?.loads.first?.status == .partlyAboard(have: 3, need: 4))
        try #require(store.send(.buy(commodity: water, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        #expect(store.voyageDraft?.goods.isEmpty == true)
        #expect(store.voyageDraft.flatMap(store.proposedPurchase) == nil)
        #expect(store.voyageReview()?.jobs.first?.status == .aboard)
    }

    @Test func signingTheDirectFlightConsumesOnlyThatLeg() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let onward = try #require(store.voyage.propose(PlannerIntent(destination: mars), in: store.state))
        store.voyage.resolve(onward, .stopAfter, in: store.state)
        #expect(store.voyageDraft?.stops == [vesta, mars])
        let burn = try #require(store.voyageDraft?.burn)
        // Fuel for the trip is the captain's explicit purchase.
        if let quote = try? store.transferPlanner.quote(destination: vesta, burnProfile: burn, ship: ship,
                                                       state: store.state, catalog: store.catalog),
           quote.feasibility == .insufficientCurrentFuel, let fuel = store.state.player.boardedShip?.fuel {
            try #require(store.send(.refuel(units: quote.fuelRequired - fuel, station: ceres, ship: ship)).wasAccepted)
        }
        try #require(store.send(.signAndDepart(offer: job.offer.id, burnProfile: burn, ship: ship)).wasAccepted)
        let next = try #require(store.voyage.draft(for: ship))
        #expect(next.origin == vesta && next.stops == [mars] && next.jobs.isEmpty)
        let arrival = try #require(store.state.activeJourney?.arrivesAt)
        try #require(store.send(.advanceTime(to: arrival)).wasAccepted)
        #expect(store.voyageDraft?.origin == vesta && store.voyageDraft?.destination == mars)
        #expect(store.voyageReview()?.conflicts.isEmpty == true)
    }

    @Test func draftsSurviveRelaunchPerCaptainAndIgnoreForeignOrDamagedRecords() throws {
        let suite = "dev.orb.qv.voyage." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let slot = UUID()
        let archive = VoyageDraftArchive(defaults: defaults, captain: slot)
        let store = try career(archive: archive)
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) { $0.fuelReserve = 2; $0.limits.unitCeiling = 30 }
        let saved = try #require(store.voyageDraft)

        // Relaunch: the same career restores the same draft.
        let reopened = VoyageDrafts(archive: archive)
        reopened.observe(store.state)
        #expect(reopened.draft(for: ship) == saved)
        // Another captain slot sees nothing.
        let other = VoyageDrafts(archive: VoyageDraftArchive(defaults: defaults, captain: UUID()))
        other.observe(store.state)
        #expect(other.draft(for: ship) == nil)
        // A new universe in the same slot never inherits the old plan.
        var reborn = store.state
        reborn.worldSeed = 32
        let fresh = VoyageDrafts(archive: archive)
        fresh.observe(reborn)
        #expect(fresh.draft(for: ship) == nil)
        // A damaged or legacy record loads as no draft, without a crash.
        defaults.set(Data("not json".utf8), forKey: VoyageDraftArchive.key(for: slot))
        let damaged = VoyageDrafts(archive: archive)
        damaged.observe(store.state)
        #expect(damaged.draft(for: ship) == nil)
        VoyageDraftArchive.forget(captain: slot, in: defaults)
        #expect(defaults.data(forKey: VoyageDraftArchive.key(for: slot)) == nil)
    }

    @Test func everyWindowSharesOnePlanAndKeepsItsOwnPendingChoice() throws {
        let store = try career()
        let job = try vestaJob(store)
        let first = GameNavigation(), second = GameNavigation()
        first.reconcile(NavigationContext(store))
        second.reconcile(NavigationContext(store))
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        first.plan(choice: store.voyage.propose(PlannerIntent(destination: mars), in: store.state))
        second.plan()
        #expect(first.choice?.target == mars)
        #expect(second.choice == nil)
        // Back never discards the plan, and reopening shows the same one.
        first.back()
        #expect(store.voyageDraft?.jobs == [job.offer])
        second.back()
        second.plan()
        #expect(store.voyageDraft?.destination == vesta)
    }

    @Test func ordersEditsReturnToTheSharedDraftAndKeepLaterWork() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let onward = try #require(store.voyage.propose(PlannerIntent(destination: mars), in: store.state))
        store.voyage.resolve(onward, .stopAfter, in: store.state)
        let draft = try #require(store.voyageDraft)
        var route = try #require(OrderRoute(state: store.state, catalog: store.catalog,
                                            planner: store.transferPlanner, draft: draft))
        #expect(route.rows.map(\.leg.destination) == [vesta, mars])
        #expect(route.rows.first?.leg.offer == job.offer)
        route = OrderRoute(current: route.rows[0])
        route.current.setReserve(4)
        route.current.setSpend(1_234)
        store.voyage.absorb(route, in: store.state)
        let edited = try #require(store.voyageDraft)
        #expect(edited.fuelReserve == 4 && edited.limits.maximumSpend == 1_234)
        #expect(edited.jobs == [job.offer])
        #expect(edited.stops.first == vesta)
        // Removing the contract in Orders is explicit and keeps the load.
        route.current.removeOffer()
        store.voyage.absorb(route, in: store.state)
        #expect(store.voyageDraft?.jobs.isEmpty == true)
        #expect(store.voyageDraft?.goods.first?.item == water)
        #expect(store.voyage.draft(for: ship)?.fuelReserve == 4)
    }

    @Test func staleTermsAndAnotherPortNeedAnExplicitDecision() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        // Edited terms on the board are flagged, never signed silently.
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(job.offer)) as? [String: Any])
        var lane = try #require(json["lane"] as? [String: Any])
        lane["payment"] = try #require(lane["payment"] as? Int) + 50
        json["lane"] = lane
        let older = try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(older.id == job.offer.id && older != job.offer)
        store.voyage.update(ship, at: store.state.currentTime) { $0.jobs = [older] }
        let review = try #require(store.voyageReview())
        guard case .changed = review.jobs.first?.status else {
            Issue.record("Expected changed terms")
            return
        }
        #expect(review.blocked)
        store.voyage.update(ship, at: store.state.currentTime) { $0.acceptTerms(job.offer) }
        #expect(store.voyageReview()?.jobs.first?.status.blocksDeparture == false)
        // After the board refreshes past the signing cutoff the job is gone.
        try #require(store.send(.advanceTime(to: job.offer.acceptUntil.addingDays(1))).wasAccepted)
        if case .expired = store.voyageReview()?.jobs.first?.status {} else { Issue.record("Expected an expired job") }
        #expect(store.voyageDraft?.jobs == [job.offer], "The plan keeps the job until the captain removes it")
    }

    // MARK: Review follow-ups

    /// One party per plan: a party for another port can't ride along as an
    /// extra stop, so the only choices are keep or an itemized replace.
    @Test func aPartyForAnotherPortCanOnlyReplaceThePlannedParty() throws {
        let store = try career()
        let offers = store.state.passengerOffers(catalog: store.catalog)
        let now = store.state.currentTime
        let gate = try #require(offers.first { $0.id == vesta })
        let vestaParty = try #require(gate.parties.first { $0.baggage == 0 && $0.canBoard(at: now) })
        var request = PlannerIntent(destination: vesta)
        request.cabin = gate.reserving([vestaParty.id])
        #expect(store.voyage.propose(request, in: store.state) == nil)
        let other = try #require(offers.first { $0.id != vesta && $0.parties.contains { $0.baggage == 0 && $0.canBoard(at: now) } })
        let party = try #require(other.parties.first { $0.baggage == 0 && $0.canBoard(at: now) })
        var second = PlannerIntent(destination: other.id)
        second.cabin = other.reserving([party.id])
        let choice = try #require(store.voyage.propose(second, in: store.state))
        #expect(choice.exclusive && choice.options == [.keep, .replace])
        #expect(choice.dropped.cabin?.partyIDs == [vestaParty.id], "Replace names the party it drops")
        #expect(store.voyageDraft?.cabin?.partyIDs == [vestaParty.id], "Nothing changes before the captain answers")
    }

    /// Orders can't show a unit ceiling without a purchase or a sale floor
    /// without spot sales. Editing anything there keeps both.
    @Test func ordersKeepLimitsTheFirstLegCannotShow() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) {
            $0.goods.removeAll()
            $0.limits.unitCeiling = 30
            $0.limits.saleFloor = 120
            $0.fuelReserve = 2
        }
        let draft = try #require(store.voyageDraft)
        var route = try #require(OrderRoute(state: store.state, catalog: store.catalog,
                                            planner: store.transferPlanner, draft: draft))
        #expect(route.current.leg.purchases.isEmpty && route.current.leg.minimumSpotProceeds == nil)
        route.current.setBurn(.standard)
        store.voyage.absorb(route, in: store.state)
        let edited = try #require(store.voyageDraft)
        #expect(edited.burn == .standard)
        #expect(edited.limits.unitCeiling == 30 && edited.limits.saleFloor == 120 && edited.fuelReserve == 2)
        route.current.matchQuote()
        store.voyage.absorb(route, in: store.state)
        #expect(store.voyageDraft?.limits.unitCeiling == nil, "Match quote is the explicit way to clear them")
    }

    /// Clearing a plan, or flying its last leg, drops the route and work
    /// but keeps the captain's reserve and limits for the next plan.
    @Test func clearingOrFinishingAPlanKeepsReserveAndLimits() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) {
            $0.fuelReserve = 3
            $0.limits.maximumSpend = 800
        }
        store.voyage.discard(ship, in: store.state)
        var cleared = try #require(store.voyageDraft)
        #expect(cleared.stops.isEmpty && !cleared.hasWork)
        #expect(cleared.fuelReserve == 3 && cleared.limits.maximumSpend == 800)
        #expect(store.voyageReview()?.blocked == false)
        #expect(store.voyage.propose(PlannerIntent(job.plan), in: store.state) == nil)
        cleared = try #require(store.voyageDraft)
        #expect(cleared.jobs == [job.offer] && cleared.fuelReserve == 3 && cleared.limits.maximumSpend == 800)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        try depart(store, job.offer, burn: cleared.burn)
        let after = try #require(store.voyage.draft(for: ship))
        #expect(after.origin == vesta && after.stops.isEmpty && !after.hasWork)
        #expect(after.fuelReserve == 3 && after.limits.maximumSpend == 800)
    }

    /// A route of several stops is planned work even before it carries any.
    @Test func aRouteWithSeveralStopsAsksBeforeItIsReplaced() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        #expect(store.voyage.propose(PlannerIntent(destination: mars), in: store.state) == nil)
        #expect(store.voyage.propose(PlannerIntent(destination: vesta), in: store.state) == nil, "One empty stop just moves")
        store.voyage.update(ship, at: store.state.currentTime) { $0.stops = [vesta, mars] }
        let earth = StationID(rawValue: "station.earth-luna-gateway")
        let choice = try #require(store.voyage.propose(PlannerIntent(destination: earth), in: store.state))
        #expect(choice.kind == .destination && choice.options.contains(.stopAfter))
        #expect(store.voyageDraft?.stops == [vesta, mars])
    }

    /// Answers apply only to the plan they were asked about. A plan edited
    /// in another window meanwhile gets the question again.
    @Test func anAnswerToAnOutdatedQuestionAsksAgain() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let choice = try #require(store.voyage.propose(PlannerIntent(destination: mars), in: store.state))
        store.voyage.update(ship, at: store.state.currentTime) { $0.fuelReserve = 5 }
        let edited = try #require(store.voyageDraft)
        guard case .ask(let again) = store.voyage.resolve(choice, .replace, in: store.state) else {
            Issue.record("Expected the question again")
            return
        }
        #expect(again.id != choice.id && again.current == edited)
        #expect(store.voyageDraft == edited, "The outdated answer changed nothing")
    }

    /// Orders at a new port never overwrite a plan made elsewhere that still
    /// holds work. The captain clears it from the plan card first.
    @Test func ordersNeverOverwriteAPlanFromAnotherPort() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) { $0.origin = mars }
        let stale = try #require(store.voyageDraft)
        #expect(store.voyageReview()?.blocked == true)
        let first = try #require(RouteDraft(state: store.state, catalog: store.catalog, planner: store.transferPlanner,
                                            intent: PlannerIntent(destination: vesta)))
        store.voyage.absorb(OrderRoute(current: first), in: store.state)
        #expect(store.voyageDraft == stale)
    }

    /// After a plan is cleared, Orders suggests a route with the captain's
    /// reserve and limits, and an edit there keeps them.
    @Test func ordersSuggestionKeepsTheSettingsOfAClearedPlan() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        store.voyage.propose(PlannerIntent(destination: vesta), in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) {
            $0.fuelReserve = 3
            $0.limits.maximumSpend = 700
            $0.limits.unitCeiling = 25
        }
        store.voyage.discard(ship, in: store.state)
        let cleared = try #require(store.voyageDraft)
        var step = try #require(RouteDraft(state: store.state, catalog: store.catalog, planner: store.transferPlanner, intent: nil))
        step.adoptSettings(of: cleared)
        #expect(step.leg.fuelReserve == 3 && step.leg.maximumSpend == 700)
        step.setBurn(.standard)
        store.voyage.absorb(OrderRoute(current: step), in: store.state)
        let edited = try #require(store.voyageDraft)
        #expect(edited.fuelReserve == 3 && edited.limits.maximumSpend == 700 && edited.limits.unitCeiling == 25)
    }

    /// A route flown while the app was closed is consumed leg by leg, even
    /// when the first update already finds the ship docked at the stop.
    @Test func aRouteFlownOfflineKeepsItsLaterStops() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        let drafts = VoyageDrafts()
        drafts.observe(store.state)
        drafts.propose(PlannerIntent(destination: vesta), in: store.state)
        drafts.update(ship, at: store.state.currentTime) { $0.stops = [vesta, mars] }
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        try depart(store, job.offer, burn: .economy)
        let arrival = try #require(store.state.activeJourney?.arrivesAt)
        try #require(store.send(.advanceTime(to: arrival)).wasAccepted)
        drafts.observe(store.state)
        let next = try #require(drafts.draft(for: ship))
        #expect(next.origin == vesta && next.stops == [mars])
    }

    // MARK: Combined voyages (engine 29dffc7)

    private func carryOn(_ store: GameStore) throws -> CabinReservation {
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { $0.id == vesta })
        let party = try #require(gate.parties.first { $0.baggage == 0 && $0.canBoard(at: store.state.currentTime) })
        return try #require(gate.reserving([party.id]))
    }

    /// Fuel the captain buys for the plan's first leg, as Flight's button does.
    private func fuelFor(_ store: GameStore, _ plan: LoadPlan) throws {
        let ship = try #require(store.state.player.boardedShip)
        let reserve = store.voyageDraft?.fuelReserve ?? 0
        let units = min(max(0, plan.forecast.quote.fuelRequired + reserve - ship.fuel), ship.fuelCapacity - ship.fuel)
        if units > 0 { try #require(store.send(.refuel(units: units, station: ceres, ship: ship.id)).wasAccepted) }
    }

    /// The beta 22 playtest, end to end: the Vesta job, the four missing
    /// water bought explicitly, a carry-on traveler and an Express burn fly
    /// one crossing that pays both. Planning never spends.
    @Test func theVestaJobAndATravelerFlyOneExpressCrossing() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        let cash = store.state.player.credits
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let booking = try carryOn(store)
        var request = PlannerIntent(destination: vesta)
        request.cabin = booking
        #expect(store.voyage.propose(request, in: store.state) == nil, "Job and traveler share the Vesta stop")
        store.voyage.update(ship, at: store.state.currentTime) { $0.burn = .express }
        #expect(store.state.player.credits == cash, "Planning spends nothing")
        var review = try #require(store.voyageReview())
        #expect(review.conflicts.isEmpty && !review.blocked)
        let draft = try #require(store.voyageDraft)
        let selection = try #require(draft.selection)
        #expect(selection.offer == job.offer && selection.cabin == booking && selection.burn == .express)
        #expect(selection.maximumFuelCost == 0, "The plan never authorizes fuel")
        // The four water are an explicit purchase.
        let buy = try #require(store.proposedPurchase(draft))
        try #require(store.send(buy).wasAccepted)
        #expect(store.state.player.boardedShip?.cargo[water] == 6)
        #expect(store.voyageDraft?.goods.isEmpty == true)
        review = try #require(store.voyageReview())
        #expect(!review.blocked)
        let bought = try #require(store.voyageDraft)
        let plan = try #require(try store.voyageLaunch(bought)?.get())
        #expect(plan.offer == job.offer && plan.cabin == booking && plan.forecast.manifest.isCombined)
        try fuelFor(store, plan)
        let fueled = try #require(store.voyageDraft)
        let ready = try #require(try store.voyageLaunch(fueled)?.get())
        #expect(ready.readiness(maximumFuelCost: 0) == .ready)
        let selection2 = try #require(store.voyageDraft?.selection)
        try #require(store.send(.departVoyage(selection2, ship: ship)).wasAccepted)
        let journey = try #require(store.state.activeJourney)
        #expect(journey.burnProfile == .express)
        #expect(journey.manifest.contract?.id == job.offer.id && journey.manifest.passengers?.booking == booking)
        let after = try #require(store.voyage.draft(for: ship))
        #expect(after.origin == vesta && after.stops.isEmpty && !after.hasWork, "The flown leg is consumed once")
        try #require(store.send(.advanceTime(to: journey.arrivesAt)).wasAccepted)
        let receipt = try #require(store.state.ledger.voyages.last)
        #expect(receipt.freightPayment > 0 && receipt.passengerFare > 0)
        #expect(store.state.ledger.combinedFlights == 1)
    }

    /// A flight to the same port without the planned job consumes nothing.
    /// The captain chooses to clear the plan or keep its later stops.
    @Test func aFlightWithoutThePlannedJobLeavesThePlanForReview() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let onward = try #require(store.voyage.propose(PlannerIntent(destination: mars), in: store.state))
        #expect(store.voyage.resolve(onward, .stopAfter, in: store.state) == .done)
        store.voyage.update(ship, at: store.state.currentTime) { $0.goods.removeAll() }
        let planned = try #require(store.voyageDraft)
        let quote = try store.transferPlanner.quote(destination: vesta, burnProfile: .economy, ship: ship,
                                                    state: store.state, catalog: store.catalog)
        let fuel = try #require(store.state.player.boardedShip?.fuel)
        if quote.fuelRequired > fuel {
            try #require(store.send(.refuel(units: quote.fuelRequired - fuel, station: ceres, ship: ship)).wasAccepted)
        }
        try #require(store.send(.depart(destination: vesta, burnProfile: .economy, ship: ship)).wasAccepted)
        #expect(store.voyage.draft(for: ship) == planned, "An unrelated flight never consumes the plan")
        let landing = try #require(store.state.activeJourney?.arrivesAt)
        try #require(store.send(.advanceTime(to: landing)).wasAccepted)
        #expect(store.voyageReview()?.blocked == true)
        store.voyage.dropMissedLeg(ship, in: store.state)
        let kept = try #require(store.voyageDraft)
        #expect(kept.origin == vesta && kept.stops == [mars] && kept.jobs.isEmpty)
    }

    /// A Cabin pick that swaps the planned group, or a party whose terms
    /// changed, needs a decision. A single-party toggle edits in place.
    @Test func cabinTogglesEditThePlanButAnotherGroupAsks() throws {
        let store = try career()
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { $0.parties.count >= 2 })
        let parties = gate.parties
        var first = PlannerIntent(destination: gate.id)
        first.cabin = gate.reserving([parties[0].id])
        #expect(store.voyage.propose(first, in: store.state) == nil)
        var both = PlannerIntent(destination: gate.id)
        both.cabin = gate.reserving([parties[0].id, parties[1].id])
        #expect(store.voyage.propose(both, in: store.state) == nil, "Adding one party is an explicit toggle")
        if parties.count >= 3 {
            var swapped = PlannerIntent(destination: gate.id)
            swapped.cabin = gate.reserving([parties[2].id])
            #expect(store.voyage.propose(swapped, in: store.state)?.kind == .sameStop, "Another group asks")
        }
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(both.cabin)) as? [String: Any])
        var listed = try #require(json["parties"] as? [[String: Any]])
        listed[0]["fare"] = try #require(listed[0]["fare"] as? Int) + 40
        json["parties"] = listed
        var repriced = PlannerIntent(destination: gate.id)
        repriced.cabin = try JSONDecoder().decode(CabinReservation.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(store.voyage.propose(repriced, in: store.state)?.kind == .sameStop, "Changed terms never replace silently")
        #expect(store.voyageDraft?.cabin == both.cabin)
    }

    /// An answer is checked against the live board: a job whose posted
    /// terms changed since the question is refused, not planned.
    @Test func anAnswerForChangedTermsIsRefused() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(destination: mars), in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) { $0.stops = [mars, StationID(rawValue: "station.earth-luna-gateway")] }
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(job.offer)) as? [String: Any])
        var lane = try #require(json["lane"] as? [String: Any])
        lane["payment"] = try #require(lane["payment"] as? Int) + 50
        json["lane"] = lane
        let older = try JSONDecoder().decode(FreightOffer.self, from: JSONSerialization.data(withJSONObject: json))
        let choice = try #require(store.voyage.propose(PlannerIntent(destination: vesta, job: older), in: store.state))
        let before = store.voyageDraft
        guard case .refused = store.voyage.resolve(choice, .stopAfter, in: store.state) else {
            Issue.record("Expected a refusal")
            return
        }
        #expect(store.voyageDraft == before)
    }

    /// Picking the job in Orders keeps the planned party for the same port,
    /// the reserve and the spend limit. Nothing needs confirming.
    @Test func ordersPickKeepsThePartyReserveAndLimits() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        var request = PlannerIntent(destination: vesta)
        request.cabin = try carryOn(store)
        store.voyage.propose(request, in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) {
            $0.fuelReserve = 3
            $0.limits.maximumSpend = 700
        }
        let draft = try #require(store.voyageDraft)
        var step = try #require(RouteDraft(state: store.state, catalog: store.catalog, planner: store.transferPlanner, draft: draft))
        #expect(step.dropped(by: job.plan).isEmpty)
        step.use(job.plan)
        #expect(step.leg.offer == job.offer && step.leg.cabin == request.cabin)
        #expect(step.leg.fuelReserve == 3 && step.leg.maximumSpend == 700)
        #expect(step.captainLimits.maximumSpend == 700)
    }

    /// Damaged or out-of-range drafts on disk are refused, not repaired.
    @Test func implausibleArchivesLoadNoPlan() throws {
        let suite = "dev.orb.qv.voyage." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let slot = UUID()
        let archive = VoyageDraftArchive(defaults: defaults, captain: slot)
        let store = try career(archive: archive)
        let ship = try #require(store.state.player.activeShip)
        store.voyage.propose(PlannerIntent(destination: vesta), in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) { $0.fuelReserve = -5 }
        let career = try #require(VoyageDrafts.fingerprint(store.state))
        #expect(archive.load(career: career).isEmpty)
    }

    /// A unit limit set in Orders belongs to its item. It carries through
    /// the plan and never applies to another item.
    @Test func aUnitLimitStaysWithItsItem() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let draft = try #require(store.voyageDraft)
        var route = try #require(OrderRoute(state: store.state, catalog: store.catalog,
                                            planner: store.transferPlanner, draft: draft))
        route.current.setCeiling(30)
        store.voyage.absorb(route, in: store.state)
        let limited = try #require(store.voyageDraft)
        #expect(limited.limits.unitCeiling == 30 && limited.limits.unitItem == water)
        let machinery = CommodityID(rawValue: "commodity.machinery")
        var other = try #require(OrderRoute(state: store.state, catalog: store.catalog,
                                            planner: store.transferPlanner, draft: limited))
        #expect(other.current.dropped(byItem: machinery).contains { $0.contains("unit limit") }, "Changing item names the dropped limit")
        other.current.chooseItem(machinery)
        #expect(other.current.leg.purchases.first?.item == machinery)
        #expect(other.current.captainLimits.unitCeiling == nil, "The water limit doesn't follow the load to machinery")
        // Purchases from the plan count against the spend cap.
        store.voyage.update(ship, at: store.state.currentTime) { $0.limits.maximumSpend = 500 }
        let capped = try #require(store.voyageDraft)
        let buy = try #require(store.proposedPurchase(capped))
        let result = store.send(buy)
        store.voyage.update(ship, at: store.state.currentTime) { $0.record(result) }
        let paid = try #require(store.voyageDraft?.spent)
        #expect(paid > 0 && store.voyageDraft?.capLeft == 500 - paid)
    }

    private func depart(_ store: GameStore, _ offer: FreightOffer, burn: BurnProfile) throws {
        let ship = try #require(store.state.player.activeShip)
        if let quote = try? store.transferPlanner.quote(destination: offer.destination, burnProfile: burn, ship: ship,
                                                       state: store.state, catalog: store.catalog),
           quote.feasibility == .insufficientCurrentFuel, let fuel = store.state.player.boardedShip?.fuel {
            try #require(store.send(.refuel(units: quote.fuelRequired - fuel, station: ceres, ship: ship)).wasAccepted)
        }
        try #require(store.send(.signAndDepart(offer: offer.id, burnProfile: burn, ship: ship)).wasAccepted)
    }

    // MARK: Paying for the plan

    private func charge(_ store: GameStore) throws -> PlanCharge {
        let draft = try #require(store.voyageDraft)
        return try #require(store.planCharge(draft))
    }

    private func orders(_ store: GameStore) throws -> OrderRoute {
        let draft = try #require(store.voyageDraft)
        return try #require(OrderRoute(state: store.state, catalog: store.catalog, planner: store.transferPlanner, draft: draft))
    }

    /// Each payment re-reads the live dock when pressed. The reserve's fuel
    /// counts before cargo is bought, a cap or a reserve the tank can't
    /// hold refuses the press, and a second press never buys twice.
    @Test func planPaymentsAreRevalidatedWhenPressed() throws {
        let store = try career(clock: TestUptime())
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        var request = PlannerIntent(job.plan)
        request.cabin = try carryOn(store)
        request.boardingTime = nil
        store.voyage.propose(request, in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) { $0.timing = .now }
        let bare = try charge(store)
        #expect(bare.issue == nil && bare.goodsCost > 0 && bare.goods != nil)
        // The fullest reserve the tank can land with needs fuel bought now.
        store.voyage.update(ship, at: store.state.currentTime) { $0.fuelReserve = bare.bestReserve }
        let open = try charge(store)
        try #require(open.fuelUnits > 0 && open.reserveFits && open.total > bare.total)
        let cash = store.state.player.credits

        // A cap one credit short of the load and its fuel refuses the load.
        store.voyage.update(ship, at: store.state.currentTime) { $0.limits.maximumSpend = open.total - 1 }
        #expect(try charge(store).issue != nil)
        #expect(!store.payForPlan(.load).wasAccepted)
        #expect(store.state.player.credits == cash && store.state.player.boardedShip?.cargo[water] == 2)
        // A cap that covers the load but not the reserve's fuel refuses it too.
        store.voyage.update(ship, at: store.state.currentTime) { $0.limits.maximumSpend = bare.total }
        #expect(!store.payForPlan(.load).wasAccepted, "No cargo is bought that the reserve's fuel can't follow")
        // A reserve the tank can't hold is refused and names the most it can keep.
        store.voyage.update(ship, at: store.state.currentTime) {
            $0.limits.maximumSpend = open.total
            $0.fuelReserve = open.bestReserve + 1
        }
        let over = try charge(store)
        #expect(!over.reserveFits && over.bestReserve == open.bestReserve && over.issue != nil)
        #expect(!store.payForPlan(.load).wasAccepted && !store.payForPlan(.fuel).wasAccepted)
        #expect(store.state.player.credits == cash)

        // Paid once, counted once.
        store.voyage.update(ship, at: store.state.currentTime) { $0.fuelReserve = open.bestReserve }
        #expect(!store.payForPlan(.fuel).wasAccepted, "Fuel waits for the load")
        #expect(store.payForPlan(.load).wasAccepted)
        #expect(store.voyageDraft?.spent == open.goodsCost)
        #expect(store.voyageDraft?.outside == nil, "A plan purchase is never listed as your own")
        #expect(!store.payForPlan(.load).wasAccepted, "A second press buys nothing")
        #expect(store.state.player.boardedShip?.cargo[water] == 6)
        #expect(!store.departPlan().wasAccepted, "Departing waits for the fuel")
        #expect(store.state.activeJourney == nil)
        #expect(store.payForPlan(.fuel).wasAccepted)
        #expect(store.voyageDraft?.spent == open.total && store.voyageDraft?.capLeft == 0)
        #expect(!store.payForPlan(.fuel).wasAccepted, "Fuel is bought once")
        #expect(store.departPlan().wasAccepted)
        let journey = try #require(store.state.activeJourney)
        #expect(journey.manifest.contract?.id == job.offer.id && journey.manifest.passengers?.booking == request.cabin)
    }

    /// A press after the dock clock moved checks the dock as it is then,
    /// not the charge the button showed. A job that closed buys nothing.
    @Test func aPressAfterTheClockMovesReadsTheLiveDock() throws {
        let clock = TestUptime()
        let store = try career(clock: clock)
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) { $0.timing = .now }
        let shown = try charge(store)
        #expect(shown.issue == nil && shown.goods != nil)
        let cash = store.state.player.credits
        clock.seconds += TimeInterval(job.offer.acceptUntil.elapsedSeconds - store.state.currentTime.elapsedSeconds + 60)
        #expect(!store.payForPlan(.load).wasAccepted)
        #expect(store.state.currentTime > job.offer.acceptUntil, "The press brought the dock up to date first")
        #expect(store.state.player.credits == cash && store.state.player.boardedShip?.cargo[water] == 2)
        #expect(!store.departPlan().wasAccepted && store.state.activeJourney == nil)
    }

    /// Orders gets what is left of the leg's cap, never the whole cap
    /// again. The captain's total cap is kept through each round trip.
    @Test func ordersKeepWhatIsLeftOfTheLegsCap() throws {
        let store = try career(clock: TestUptime())
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) {
            $0.limits.maximumSpend = 500
            $0.timing = .now
        }
        #expect(store.payForPlan(.load).wasAccepted)
        let paid = try #require(store.voyageDraft?.spent)
        #expect(paid > 0)
        var route = try orders(store)
        #expect(route.current.alreadySpent == paid)
        #expect(route.current.leg.maximumSpend == 500 - paid)
        #expect(route.current.captainLimits.maximumSpend == 500)
        store.voyage.absorb(route, in: store.state)
        #expect(store.voyageDraft?.limits.maximumSpend == 500 && store.voyageDraft?.capLeft == 500 - paid)
        route = try orders(store)
        #expect(route.current.leg.maximumSpend == 500 - paid, "Moving between desks never restores money spent")
        route.current.setSpend(100)
        store.voyage.absorb(route, in: store.state)
        #expect(store.voyageDraft?.limits.maximumSpend == 100 + paid && store.voyageDraft?.capLeft == 100)
    }

    /// Cargo the captain buys at Market or Jobs is theirs: listed with the
    /// plan, never counted against its cap.
    @Test func cargoBoughtAtTheMarketIsListedNotCounted() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) { $0.limits.maximumSpend = 500 }
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let draft = try #require(store.voyageDraft)
        #expect(draft.outside == [VoyageDraft.Outside(item: water, quantity: 4)])
        #expect(draft.spent == nil && draft.capLeft == 500 && draft.goods.isEmpty)
    }

    /// A plan that leaves later can't launch from Flight or Cabin. Orders
    /// opens it with its timing, work, reserve and limits for approval.
    @Test func laterDeparturesAreApprovedInOrdersWithTheirSettings() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try vestaJob(store)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let expected: [(VoyageDraft.Timing, RouteDraft.Timing)] = [(.delay(days: 2), .delay), (.latest, .latest), (.now, .now)]
        for (timing, desk) in expected {
            store.voyage.update(ship, at: store.state.currentTime) {
                $0.timing = timing
                $0.fuelReserve = 2
                $0.limits.maximumSpend = 800
            }
            let draft = try #require(store.voyageDraft)
            if timing != .now {
                let refused = store.departPlan()
                #expect(!refused.wasAccepted && store.state.activeJourney == nil, "\(timing) never departs now")
            }
            let route = try #require(OrderRoute(state: store.state, catalog: store.catalog,
                                                planner: store.transferPlanner, draft: draft))
            #expect(route.current.timing == desk)
            if case .delay(let days) = timing { #expect(route.current.delay == days) }
            #expect(route.current.leg.offer == job.offer && route.current.leg.fuelReserve == 2 && route.current.leg.maximumSpend == 800)
        }

        // A party boarding at the next shift is approved in Orders too.
        let other = try career()
        let gate = try #require(other.state.passengerOffers(catalog: other.catalog).first { $0.id == vesta })
        let party = try #require(gate.parties.first { $0.baggage == 0 && $0.canBoard(at: gate.nextShift) })
        var later = PlannerIntent(destination: vesta)
        later.cabin = gate.reserving([party.id])
        later.boardingTime = gate.nextShift
        other.voyage.propose(later, in: other.state)
        let boarding = try #require(other.voyageDraft)
        #expect(boarding.timing == .shift(gate.nextShift))
        #expect(!other.departPlan().wasAccepted && other.state.activeJourney == nil)
        let route = try #require(OrderRoute(state: other.state, catalog: other.catalog,
                                            planner: other.transferPlanner, draft: boarding))
        #expect(route.current.timing == .shift && route.current.leg.cabin == later.cabin)

        // Timings the leg can't use leave now, the same in Flight, Cabin and Orders.
        let mixed = try career()
        let crew = try #require(mixed.state.player.activeShip)
        try #require(mixed.send(.buy(commodity: water, quantity: 4, station: ceres, ship: crew)).wasAccepted)
        mixed.voyage.propose(PlannerIntent(job.plan), in: mixed.state)
        mixed.voyage.propose(later, in: mixed.state)
        #expect(mixed.voyageDraft?.legTiming == .shift(gate.nextShift))
        mixed.voyage.update(crew, at: mixed.state.currentTime) { $0.cabin = nil }
        let dropped = try #require(mixed.voyageDraft)
        #expect(dropped.timing == .shift(gate.nextShift) && dropped.legTiming == .now && dropped.departsNow)
        let opened = try #require(OrderRoute(state: mixed.state, catalog: mixed.catalog, planner: mixed.transferPlanner, draft: dropped))
        #expect(opened.current.timing == .now)
        mixed.voyage.update(crew, at: mixed.state.currentTime) {
            $0.timing = .latest
            $0.cabin = later.cabin
            $0.removeJob(job.offer.id)
        }
        #expect(mixed.voyageDraft?.legTiming == .now && mixed.voyageDraft?.departsNow == true, "Latest needs a job")
    }

    /// A load planned for sale keeps that choice after it's bought, in
    /// Flight and in Orders. Work on the leg keeps spare cargo aboard, and
    /// withdrawing a job never starts a sale.
    @Test func aBoughtSpeculativeLoadKeepsItsSaleChoice() throws {
        let store = try career(clock: TestUptime())
        let ship = try #require(store.state.player.activeShip)
        var request = PlannerIntent(destination: vesta)
        request.purchase = try store.state.orderQuote(.buy, commodity: water, quantity: 1, station: ceres, ship: ship, catalog: store.catalog)
        store.voyage.propose(request, in: store.state)
        store.voyage.update(ship, at: store.state.currentTime) { $0.timing = .now }
        #expect(store.voyageDraft?.spareCargo == .sell)
        func sells() throws -> Bool {
            try orders(store).current.leg.minimumSpotProceeds != nil
        }
        #expect(try sells())
        #expect(store.payForPlan(.load).wasAccepted)
        #expect(store.voyageDraft?.goods.isEmpty == true)
        #expect(store.voyageDraft?.spareCargo == .sell, "Buying the load keeps the captain's sale")
        #expect(try sells(), "Orders still sells all on arrival")
        var party = PlannerIntent(destination: vesta)
        party.cabin = try carryOn(store)
        store.voyage.propose(party, in: store.state)
        #expect(store.voyageDraft?.spareCargo == .keep, "A passenger flight keeps spare cargo unless chosen")

        store.voyage.update(ship, at: store.state.currentTime) { $0.cabin = nil }
        #expect(store.voyageDraft?.spareCargo == .keep, "Removing the party never restarts a sale")
        let sale = try career(clock: TestUptime())
        let hull = try #require(sale.state.player.activeShip)
        var market = PlannerIntent(destination: vesta)
        market.purchase = try sale.state.orderQuote(.buy, commodity: water, quantity: 1, station: ceres, ship: hull, catalog: sale.catalog)
        sale.voyage.propose(market, in: sale.state)
        let elsewhere = try #require(sale.state.passengerOffers(catalog: sale.catalog).first { $0.id != vesta && !$0.parties.isEmpty })
        var onward = PlannerIntent(destination: elsewhere.id)
        onward.cabin = elsewhere.reserving([elsewhere.parties[0].id])
        if let choice = sale.voyage.propose(onward, in: sale.state) { sale.voyage.resolve(choice, .stopAfter, in: sale.state) }
        #expect(sale.voyageDraft?.destination == vesta && sale.voyageDraft?.spareCargo == .sell, "Work for a later stop keeps the sale")

        let jobs = try career()
        let job = try vestaJob(jobs)
        let crew = try #require(jobs.state.player.activeShip)
        jobs.voyage.propose(PlannerIntent(job.plan), in: jobs.state)
        #expect(jobs.voyageDraft?.spareCargo == .keep)
        // A Market bid for the job's port doesn't make it a sale either.
        var bid = PlannerIntent(destination: vesta)
        bid.purchase = try jobs.state.orderQuote(.buy, commodity: water, quantity: 1, station: ceres, ship: crew, catalog: jobs.catalog)
        if let choice = jobs.voyage.propose(bid, in: jobs.state) { jobs.voyage.resolve(choice, .replace, in: jobs.state) }
        jobs.voyage.update(crew, at: jobs.state.currentTime) { $0.removeJob(job.offer.id) }
        #expect(jobs.voyageDraft?.goods.isEmpty == false)
        #expect(jobs.voyageDraft?.spareCargo == .keep, "Withdrawing a job never starts a sale")

        // Orders' own sale setting is what the plan keeps.
        let edited = try career(clock: TestUptime())
        let vessel = try #require(edited.state.player.activeShip)
        var load = PlannerIntent(destination: vesta)
        load.purchase = try edited.state.orderQuote(.buy, commodity: water, quantity: 1, station: ceres, ship: vessel, catalog: edited.catalog)
        edited.voyage.propose(load, in: edited.state)
        var route = try orders(edited)
        route.current.chooseDestination(mars)
        route.current.chooseDestination(vesta)
        let shown: SpareCargoDisposition = route.current.leg.minimumSpotProceeds == nil ? .keep : .sell
        edited.voyage.absorb(route, in: edited.state)
        #expect(edited.voyageDraft?.spareCargo == shown, "Flight sells only what Orders showed")
        #expect(try orders(edited).current.leg.minimumSpotProceeds == nil ? shown == .keep : shown == .sell)
    }

    /// Review flight, the Flight key and ⌘5 take one step from what Cabin
    /// shows. A suggestion asks first. A pick joins. Cleared or planned
    /// parties open the plan unchanged.
    @Test func cabinEntryPointsShareOneStep() throws {
        let store = try career()
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let planned = try #require(store.voyageDraft)
        let booking = try carryOn(store)
        let station = try #require(store.catalog.stations[ceres])
        let ship = try #require(store.state.player.boardedShip)
        final class Calls { var plans: [PlannerIntent] = []; var asked: [CabinIntent] = [] }
        let calls = Calls()
        let suggestion = CabinIntent(route: vesta, cabin: booking, boardingTime: nil, burn: .standard, picked: false)
        let dock = Dock(store: store, station: station, ship: ship,
                        layout: StationLayout(size: CGSize(width: 1_140, height: 780), sizeClass: nil, folded: false, largeText: false),
                        assistance: nil, show: { _ in }, service: { _ in }, reviewJob: { _ in }, trade: { _ in },
                        plan: { calls.plans.append($0) }, feedback: { _ in }, cabinOpen: true, cabinIntent: suggestion)
        dock.openPlan(from: suggestion) { calls.asked.append($0) }
        #expect(calls.asked == [suggestion] && calls.plans.isEmpty, "A suggestion asks before joining")
        #expect(store.voyageDraft == planned, "Browsing never adds the suggestion")

        var picked = suggestion
        picked.picked = true
        dock.openPlan(from: picked) { calls.asked.append($0) }
        let request = try #require(calls.plans.last)
        #expect(request.cabin == booking && request.destination == vesta && request.burn == .standard && request.boardingTime == nil)

        let cleared = CabinIntent(route: vesta, cabin: nil, boardingTime: nil, burn: .standard, picked: true)
        dock.openPlan(from: cleared) { calls.asked.append($0) }
        #expect(calls.plans.last?.cabin == nil && calls.plans.last?.destination == nil, "A cleared cabin opens the plan as it is")

        store.voyage.propose(picked.request, in: store.state)
        #expect(dock.inPlan(picked))
        dock.openPlan(from: picked) { calls.asked.append($0) }
        #expect(calls.plans.last?.cabin == nil && calls.asked.count == 1, "Planned parties open the plan unchanged")
        var nextShift = picked
        nextShift.boardingTime = GameTime(elapsedSeconds: store.state.currentTime.elapsedSeconds + 3_600)
        #expect(!dock.inPlan(nextShift), "Another shift isn't the planned boarding")

        // The combined footer quotes the job and the party on one crossing.
        let together = try #require(store.combinedEstimate(with: booking, departing: nil))
        #expect(together.job == job.offer && together.plan.forecast.manifest.isCombined)
        #expect(together.plan.forecast.quote.burnProfile == store.voyageDraft?.burn, "Quoted on the burn the plan flies")

        // Cabin keeps only the captain's own picks and clears, and a pick
        // only while the plan is unchanged since.
        #expect(suggestion.remembered(in: store.voyage, plan: store.voyageDraft) == nil, "The gate's suggestion isn't kept")
        #expect(picked.remembered(in: store.voyage, plan: store.voyageDraft) == nil, "The plan's own party isn't kept")
        let vessel = try #require(store.state.player.activeShip)
        store.voyage.update(vessel, at: store.state.currentTime) { $0.cabin = nil }
        let kept = try #require(picked.remembered(in: store.voyage, plan: store.voyageDraft))
        let clear = try #require(cleared.remembered(in: store.voyage, plan: store.voyageDraft))
        #expect(kept.restorable(in: store.voyage) && clear.restorable(in: store.voyage))
        // Taken and dropped elsewhere at the same instant, as with a paused clock.
        store.voyage.update(vessel, at: store.state.currentTime) { $0.cabin = booking }
        store.voyage.update(vessel, at: store.state.currentTime) { $0.cabin = nil }
        #expect(!kept.restorable(in: store.voyage), "A party taken and dropped elsewhere comes back as a suggestion")
        #expect(clear.restorable(in: store.voyage), "A clear stays clear")
        store.voyage.update(vessel, at: store.state.currentTime) { $0.cabin = booking }

        // A pick with no flight to quote opens the plan unchanged.
        var grounded = picked
        grounded.cabin = try carryOn(store)
        grounded.flyable = false
        store.voyage.update(try #require(store.state.player.activeShip), at: store.state.currentTime) { $0.cabin = nil }
        dock.openPlan(from: grounded) { calls.asked.append($0) }
        #expect(calls.plans.last?.cabin == nil && store.voyageDraft?.cabin == nil)
    }

    // MARK: Native views

    private func host(_ view: some View, width: CGFloat) -> NSHostingView<some View> {
        let content = view.frame(width: width).foregroundStyle(PortPalette.ink)
            .background(PortPalette.instrument).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(origin: .zero, size: CGSize(width: width, height: max(80, host.fittingSize.height)))
        host.layoutSubtreeIfNeeded()
        return host
    }

    @Test func planPanelStaysCompactOnSmallAndLargeDesks() throws {
        let store = try career()
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let choice = try #require(store.voyage.propose(PlannerIntent(destination: mars), in: store.state))
        store.voyage.resolve(choice, .stopFirst, in: store.state)
        let review = try #require(store.voyageReview())
        for width in [300.0, 455.0, 900.0] {
            let view = host(VoyagePlanPanel(store: store, review: review, compact: width < 400).padding(10), width: width)
            #expect(view.fittingSize.height > 90)
            #expect(view.fittingSize.height < (width < 400 ? 420 : 340), "Plan panel stays compact at \(width) pt")
        }
    }

    /// Flight, Cabin's Review flight and the station's gold key all open
    /// this view on the shared draft. It lays out on the smallest Mac
    /// window, a regular desk and a large display without resetting the plan.
    @Test func flightOpensTheSharedPlanAtEveryWindowSize() throws {
        let store = try career()
        let job = try vestaJob(store)
        store.voyage.propose(PlannerIntent(job.plan), in: store.state)
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { $0.id == vesta })
        let carryOn = try #require(gate.parties.first { $0.baggage == 0 && $0.canBoard(at: store.state.currentTime) })
        var request = PlannerIntent(destination: vesta)
        request.cabin = gate.reserving([carryOn.id])
        store.voyage.propose(request, in: store.state)
        let planned = try #require(store.voyageDraft)
        let navigation = GameNavigation()
        navigation.reconcile(NavigationContext(store))
        navigation.plan()
        for size in [CGSize(width: 390, height: 720), CGSize(width: 1_140, height: 704), CGSize(width: 2_560, height: 1_440)] {
            let host = NSHostingView(rootView: TransferPlannerView(store: store, navigation: navigation, returnTo: "Jobs") {}
                .frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width <= size.width + 1)
            #expect(store.voyageDraft == planned, "Opening Flight at \(size) never edits the plan")
        }
        #expect(store.state.player.boardedShip?.cargo[water] == 2, "Nothing was bought")
    }
}
