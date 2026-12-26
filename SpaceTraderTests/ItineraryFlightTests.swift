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

private final class SavedCareer: GameSaveRepository, @unchecked Sendable {
    var saved: SaveEnvelope?
    init(_ saved: SaveEnvelope? = nil) { self.saved = saved }
    func load() throws -> SaveLoadResult { saved.map { .loaded($0) } ?? .missing }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws { saved = envelope }
}

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let vesta = StationID(rawValue: "station.vesta-quiet-works")
private let water = CommodityID(rawValue: "commodity.water")
private let machinery = CommodityID(rawValue: "commodity.machinery")

/// Flight, Arrival, Market and Orders read the one saved itinerary. Seed
/// 31: a Pipit at Ceres on day 12 with 2 water and 1 machinery, Quiet
/// Works' six-water job to Vesta, Nell Ward for Mars and Rafi Haddad for
/// Vesta at the gate.
@MainActor
struct ItineraryFlightTests {
    private func career(repository: SavedCareer? = nil) throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: repository, clock: StillClock(),
                              gameSecondsPerRealSecond: 1, uptime: { 1_000 })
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

    private func land(_ store: GameStore) throws {
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
    }

    /// Jobs → Load, buy the water, then Nell for Mars, stopping there first:
    /// the Vesta job signs at Ceres and rides through Mars.
    private func gatePlan(_ store: GameStore) throws -> FreightOffer {
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        var request = PlannerIntent(destination: mars)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        let choice = try #require(store.proposeVoyage(request))
        #expect(store.resolveVoyage(choice, .stopFirst) == .done)
        #expect(store.voyageDraft?.ports == [mars, vesta])
        return job.offer
    }

    /// Approve the first leg and land at the Mars layover with the water
    /// signed for Vesta.
    private func layover(_ store: GameStore) throws -> FreightOffer {
        let job = try gatePlan(store)
        try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted)
        try land(store)
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
        #expect(store.state.player.currentStation == mars && store.voyageDraft?.ports == [vesta])
        return job
    }

    /// Flight in a real window, so it appears and runs its first pass.
    private func openFlight(_ store: GameStore) -> (NSWindow, NSHostingView<some View>) {
        let navigation = GameNavigation()
        navigation.reconcile(NavigationContext(store))
        let view = TransferPlannerView(store: store, navigation: navigation, returnTo: "Jobs") {}
            .frame(width: 1_140, height: 780).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1_140, height: 780), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // No open or close animation: while the screen is locked each one stalls and strands a thread.
        window.animationBehavior = .none
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    // MARK: Clearing stays cleared

    /// Clear plan never comes back as another route: Flight offers a
    /// suggestion and saves nothing, and the save reloads with no plan.
    @Test func aClearedPlanStaysClearedThroughFlightAndReload() throws {
        let repository = SavedCareer()
        let store = try career(repository: repository)
        let ship = try #require(store.state.player.activeShip)
        _ = try gatePlan(store)
        let revision = try #require(store.state.voyagePlan(for: ship)?.revision)
        try #require(store.send(.editVoyagePlan(nil, ship: ship, revision: revision)).wasAccepted)
        #expect(store.voyageDraft == nil)
        let cleared = store.state

        let (window, host) = openFlight(store)
        defer { window.close() }
        #expect(host.fittingSize.width <= 1_141, "The empty chart still fits the smallest window")
        #expect(store.voyageDraft == nil && store.state.voyagePlans == cleared.voyagePlans, "Opening Flight saved nothing")

        let reopened = try career(repository: SavedCareer(repository.saved))
        #expect(reopened.voyageDraft == nil)
        #expect(reopened.state.voyagePlan(for: ship) == nil)
    }

    // MARK: The Mars layover

    /// At Mars the 6 water are signed for Vesta: never free, never for
    /// sale, named in the arrival and still owed when the captain detours.
    @Test func theMarsLayoverNamesTheSignedWaterEverywhere() throws {
        let store = try career()
        let job = try gatePlan(store)
        try #require(store.approvePlan(try authorize(store, .approve(legs: 1))).wasAccepted)

        // Cancelling in flight: the water rides on to Mars and stays owed.
        let cancel = OrderDesk.cancelMessage(store.state, store.catalog)
        #expect(cancel.contains("Still owed at Vesta and riding on to Mars: 6 × Water by Day 190."), "\(cancel)")
        #expect(!cancel.contains("will finish"))

        try land(store)
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
        let hull = try #require(store.state.player.boardedShip)
        #expect(hull.cargo[water] == 6 && hull.freeCargo[water] == nil && hull.freeCargo[machinery] == 1)
        let report = try #require(ArrivalReport(state: store.state, catalog: store.catalog))
        #expect(report.owed.map(\.offer) == [job] && report.owed.first?.destination == vesta)
        #expect(report.free[water] == nil, "Signed water is never listed as free cargo")
        #expect(!report.bids.contains { $0.basis.commodity == water }, "Signed water is never bid on")
        #expect(PaymentText.owed(job, now: store.state.currentTime).contains("base"))

        // Cancelling at the berth still names what stays owed.
        let docked = OrderDesk.cancelMessage(store.state, store.catalog)
        #expect(docked.contains("Still owed at Vesta and staying aboard: 6 × Water by Day 190."), "\(docked)")

        // Picking Ceres on the chart asks first and keeps Vesta.
        let draft = try #require(store.voyageDraft)
        let detour = try #require(FlightDetour(to: ceres, from: draft, state: store.state, catalog: store.catalog))
        #expect(detour.detour?.ports == [ceres, vesta])
        #expect(detour.message.contains("Signed for Vesta and still owed there: 6 × Water by Day 190."), "\(detour.message)")
        #expect(detour.keepLabel == "Ceres, then Vesta" && store.voyageDraft == draft, "Asking saves nothing")
        try #require(store.saveVoyage(try #require(detour.detour)).wasAccepted)
        #expect(store.voyageDraft?.ports == [ceres, vesta])

        // A plan that no longer reaches Vesta offers Vesta back.
        try #require(store.editVoyage { _ = try $0.itinerary.remove(at: 1) }.wasAccepted)
        #expect(FlightDetour.unreached(store.state, plan: store.voyageDraft) == [vesta])
        try #require(store.editVoyage { try FlightDetour.addOwed(to: &$0, state: store.state) }.wasAccepted)
        #expect(store.voyageDraft?.ports == [ceres, vesta])
        #expect(FlightDetour.unreached(store.state, plan: store.voyageDraft).isEmpty)

        // Add back never silently costs the final stop's backup load.
        var onlyCeres = try #require(store.voyageDraft)
        _ = try onlyCeres.itinerary.remove(at: 1)
        let backup = AlternateLoad(destination: vesta, purchase: PurchaseLimit(item: water, quantity: 1, unitCeiling: 40),
                                   minimumProceeds: 0, minimumNet: 0)
        try onlyCeres.itinerary.update(at: 0) { $0.response = .adaptive(backup) }
        var restored = onlyCeres
        try FlightDetour.addOwed(to: &restored, state: store.state)
        #expect(restored.ports == [ceres, vesta])
        let costs = FlightDetour.changes(from: onlyCeres, to: restored, catalog: store.catalog)
        #expect(costs.contains { $0.contains("backup load to Vesta") }, "\(costs)")
    }

    /// Mixed signed lots for one port are counted per good and due date,
    /// never as one total of several goods.
    @Test func owedFreightIsNamedPerGoodAndDueDate() throws {
        let store = try career()
        _ = try layover(store)
        let lot = try #require(store.state.consignments.first)
        func variant(_ change: (inout [String: Any]) -> Void) throws -> Consignment {
            var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(lot)) as? [String: Any])
            change(&json)
            return try JSONDecoder().decode(Consignment.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let parts = try variant { json in
            var basis = json["basis"] as? [String: Any] ?? [:]
            basis["commodity"] = machinery.rawValue
            basis["quantity"] = 2
            json["basis"] = basis
        }
        let text = OwedText.lots([lot, parts], catalog: store.catalog)
        #expect(text == "2 × Machinery by Day 190 and 6 × Water by Day 190", "\(text)")
        #expect(!text.contains("8 ×"))
        #expect(OwedText.lots([lot, lot], catalog: store.catalog) == "12 × Water by Day 190")
        // The same good due on two dates is two amounts, earliest first.
        let later = try variant { json in
            var offer = json["offer"] as? [String: Any] ?? [:]
            offer["dueAt"] = ["elapsedSeconds": lot.dueAt.elapsedSeconds + 15 * 86_400]
            json["offer"] = offer
        }
        #expect(later.dueAt != lot.dueAt)
        #expect(OwedText.lots([later, lot], catalog: store.catalog) == "6 × Water by Day 190 and 6 × Water by Day 205")
    }

    /// "Plan only" replaces exactly the plan the confirmation described,
    /// names every piece of work it gives up, and never touches a plan
    /// changed since in another window.
    @Test func planningOnlyThePickNamesItsCostAndNeverReplacesANewerPlan() throws {
        let store = try career()
        _ = try gatePlan(store)
        // A backup load and a later departure are given up too.
        let backup = AlternateLoad(destination: ceres, purchase: PurchaseLimit(item: water, quantity: 1, unitCeiling: 40),
                                   minimumProceeds: 0, minimumNet: 0)
        try #require(store.editVoyage { draft in
            try draft.updateFirst { $0.waitSeconds = 86_400 }
            try draft.update(try #require(draft.stops.last).key) { $0.response = .adaptive(backup) }
        }.wasAccepted)
        let draft = try #require(store.voyageDraft)
        let pick = try #require(store.catalog.destinations(from: ceres).first { ![ceres, mars, vesta].contains($0.id) }).id
        let detour = try #require(FlightDetour(to: pick, from: draft, state: store.state, catalog: store.catalog))
        #expect(detour.detour.map { $0.ports.first == pick } ?? true)
        let names = draft.stops.flatMap { draft.workNames(on: $0.key, store.catalog) }
        #expect(!names.isEmpty && Array(detour.droppedWork.prefix(names.count)) == names)
        #expect(detour.message.contains("backup load to Ceres") && detour.message.contains("planned departure timing"),
                "\(detour.message)")
        for name in names { #expect(detour.message.contains(name), "\(name) in \(detour.message)") }
        let only = try #require(detour.only)
        #expect(only.ports == [pick] && only.revision == draft.revision && only.burn == draft.burn)
        #expect(only.first?.hasWork == false && only.first?.purchases.isEmpty == true)
        #expect(only.fuelReserve == draft.fuelReserve && only.first?.maximumSpend == draft.first?.maximumSpend)
        #expect(store.voyageDraft == draft, "Asking saves nothing")

        // Another window changes the plan while the confirmation is open.
        let other: BurnProfile = draft.burn == .express ? .economy : .express
        try #require(store.editVoyage { try $0.updateFirst { $0.burn = other } }.wasAccepted)
        let newer = try #require(store.voyageDraft)
        #expect(newer.revision != draft.revision)
        for stale in [only] + [detour.detour].compactMap({ $0 }) {
            let result = store.saveVoyage(stale)
            #expect(!result.wasAccepted && store.voyageDraft == newer)
        }
        // Planned from the current plan, it replaces it in one save.
        let fresh = try #require(FlightDetour(to: pick, from: newer, state: store.state, catalog: store.catalog))
        try #require(store.saveVoyage(try #require(fresh.only)).wasAccepted)
        #expect(store.voyageDraft?.ports == [pick] && store.voyageDraft?.burn == other)
    }

    /// With the plan cleared at Mars the signed water is still owed, shown
    /// and repairable, and at the berth it can be given up, never sold.
    @Test func signedFreightStaysOwedAndReleasableWithNoPlan() throws {
        let store = try career()
        let job = try layover(store)
        let ship = try #require(store.state.player.activeShip)
        let revision = try #require(store.state.voyagePlan(for: ship)?.revision)
        try #require(store.send(.editVoyagePlan(nil, ship: ship, revision: revision)).wasAccepted)
        #expect(store.voyageDraft == nil)
        #expect(FlightDetour.unreached(store.state, plan: nil) == [vesta], "Flight offers Vesta to repair")
        #expect(FlightDetour.owed(store.state, ship: ship).map(\.port) == [vesta])
        let cash = store.state.player.credits
        let lot = try #require(store.state.consignments.first { $0.offer == job })
        try #require(store.send(.releaseFreight(lot.id, ship: ship)).wasAccepted)
        let hull = try #require(store.state.player.boardedShip)
        #expect(hull.consignments.isEmpty && hull.freeCargo[water] == 6 && store.state.player.credits == cash)
    }

    /// In flight, Transit lists only free cargo and counts as unsold only
    /// what has no buyer: not freight signed for a later port, and not
    /// signed freight paid where the ship lands.
    @Test func transitCountsOnlyFreeCargoWithoutABuyer() throws {
        let store = try career()
        let job = try gatePlan(store)
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        var flight = try #require(store.state.activeJourney)
        var held = store.state.consignments.filter { $0.ship == flight.ship }
        #expect(held.map(\.offer) == [job])
        let outbound = TransitView.freeRows(flight.manifest, signed: held)
        #expect(outbound.map(\.item) == [machinery] && outbound.first?.units == 1, "Signed water is never a free row")
        let machinerySold = flight.manifest.forecastSales.filter { $0.basis.commodity == machinery }.reduce(0) { $0 + $1.basis.quantity }
        #expect(TransitView.unsold(flight.manifest, signed: held, landing: mars) == 1 - machinerySold)

        try land(store)
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
        try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        flight = try #require(store.state.activeJourney)
        held = store.state.consignments.filter { $0.ship == flight.ship }
        let through = flight.manifest.forecastSales.filter { $0.kind == .through }.reduce(0) { $0 + $1.basis.quantity }
        #expect(through == 6, "The water is forecast as paid at Vesta")
        let free = flight.manifest.quantity - 6
        let spot = flight.manifest.forecastQuantity - through
        #expect(TransitView.unsold(flight.manifest, signed: held, landing: vesta) == max(0, free - spot),
                "Water paid here is counted once, never twice")
    }

    /// A short tank never blocks Fly or Approve: the plan buys its fuel.
    @Test func aShortTankIsNoReasonNotToFly() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        var short = try store.transferPlanner.quote(destination: vesta, burnProfile: .economy, ship: ship,
                                                    state: store.state, catalog: store.catalog)
        short.feasibility = .insufficientCurrentFuel
        #expect(TransferPlannerView.unavailableReason(short, planned: true) == nil)
        short.feasibility = .exceedsTankCapacity
        #expect(TransferPlannerView.unavailableReason(short, planned: true) != nil)
        #expect(TransferPlannerView.unavailableReason(nil, planned: false) == nil, "No plan, no blocker")
    }

    // MARK: One projection

    /// Flight's burn cards and readout are the plan's own leg: the figures
    /// the Fly button authorizes, and, for another burn, exactly the plan
    /// with that burn saved.
    @Test func flightShowsThePlansOwnLegOnEveryBurn() throws {
        let store = try career()
        let job = try gatePlan(store)
        let review = try #require(store.voyageReview())
        let shown = try #require(review.quote.stops.first.map(PlanLeg.init))
        let fly = try authorize(store, .fly)
        #expect(shown.fuelCost == fly.legs[0].fuelCost && shown.spend == fly.legs[0].spend)
        #expect(shown.signedOnward[water] == 6, "The water is still signed aboard at Mars")
        #expect(shown.flies && shown.departure == review.quote.stops.first?.departure)

        let draft = try #require(store.voyageDraft)
        let other: BurnProfile = draft.burn == .express ? .economy : .express
        let compared = try #require(store.forecasts.firstLeg(of: draft.itinerary) { $0.burn = other })
        try #require(store.editVoyage { try $0.updateFirst { $0.burn = other } }.wasAccepted)
        let saved = try #require(store.voyageReview()?.quote.stops.first.map(PlanLeg.init))
        #expect(compared == saved, "A compared burn is the plan with that burn")
        #expect(compared.burn == other && compared.arrival != shown.arrival)

        // The Vesta stop pays the signed job once, base and bonus named.
        let last = try #require(store.voyageReview()?.quote.stops.last.map(PlanLeg.init))
        let paid = try #require(last.through.first { $0.offer == job })
        let label = PaymentText.paid(paid.payment, base: job.lane.payment)
        #expect(paid.payment > job.lane.payment ? label.contains("base") && label.contains("bonus") : label == paid.payment.credits)
    }

    enum GatePath: String, CaseIterable { case byHand, approveFirstThenReload, approveAll }

    /// Ceres job, then Nell for Mars with Stop first, flown three ways: by
    /// hand, approving the first leg and reloading at the layover, or
    /// approving both. Each pays Nell's 595 at Mars and the job's 1035 once
    /// at Vesta on day 72.56, ending on 3,413 cr, and every log names it.
    @Test(arguments: GatePath.allCases)
    func everyGatePathPaysOnceAndSaysWhatRemains(_ path: GatePath) throws {
        let repository = SavedCareer()
        var store = try career(repository: repository)
        let job = try gatePlan(store)
        switch path {
        case .byHand:
            try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
            try land(store)
        case .approveFirstThenReload, .approveAll:
            let legs = path == .approveAll ? 2 : 1
            try #require(store.approvePlan(try authorize(store, .approve(legs: legs))).wasAccepted)
            try land(store)
        }
        let atMars = try #require(store.state.ledger.voyages.first { $0.journey.destination == mars })
        #expect(atMars.passengerFare == 595 && atMars.throughPayment == 0)
        if path != .approveAll {
            if path == .approveFirstThenReload {
                let log = try #require(store.state.orders.entries.first { $0.kind == .arrived }?.message)
                #expect(log.contains("Approved legs complete. 1 planned stop remains: Vesta"), "\(log)")
                #expect(log.contains("Still signed aboard: \(job.lane.name) for Vesta"), "\(log)")
                let ship = try #require(store.state.player.activeShip)
                let saved = try #require(store.state.voyagePlan(for: ship))
                store = try career(repository: SavedCareer(repository.saved))
                #expect(store.state.voyagePlan(for: ship) == saved, "The layover's plan reloads as it was")
            }
            if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
            #expect(store.voyageDraft?.ports == [vesta])
            try #require(store.flyPlan(try authorize(store, .fly)).wasAccepted)
        }
        try land(store)
        let paid = store.state.ledger.voyages.filter { $0.throughPayment > 0 }
        #expect(paid.count == 1 && paid.first?.throughPayment == 1_035 && paid.first?.journey.destination == vesta)
        let landed = try #require(paid.first?.journey.arrivesAt)
        #expect(abs(Double(landed.elapsedSeconds) / 86_400 - 72.56) < 0.01, "Day \(Double(landed.elapsedSeconds) / 86_400)")
        #expect(store.state.player.credits == 3_413)
        #expect(store.state.player.boardedShip?.consignments.isEmpty == true && store.voyageDraft == nil)
        if path == .approveAll {
            let log = try #require(store.state.orders.entries.first { $0.kind == .arrived }?.message)
            #expect(log.contains("Signed freight delivered · \(job.lane.name) · 1035 cr") && log.contains("Route complete"), "\(log)")
        }
    }

    // MARK: Ported from the original itinerary desks

    /// Looking at Mars with the loaded Vesta job asks first; it never
    /// replaces the plan or needs a detour (nothing is signed yet).
    @Test func lookingAtMarsNeverWipesTheLoadedVestaJob() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let wallet = store.state.player.credits
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let planned = try #require(store.voyageDraft)
        #expect(planned.first?.offer == job.offer && planned.goods.isEmpty, "Cargo already bought is never proposed again")
        #expect(FlightDetour(to: mars, from: planned, state: store.state, catalog: store.catalog) == nil)
        let choice = try #require(store.proposeVoyage(PlannerIntent(destination: mars)))
        #expect(choice.kind == .destination)
        #expect(store.voyageDraft == planned && store.state.player.credits == wallet && store.state.activeJourney == nil)
    }

    /// A hand flight that did not carry the plan's job leaves the plan for
    /// the captain to review at the new port.
    @Test func aFlightWithoutThePlannedJobLeavesThePlanForReview() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { draft in
            try draft.updateFirst { $0.purchases.removeAll() }
            try draft.extend(mars)
        }.wasAccepted)
        let planned = try #require(store.voyageDraft)
        let quote = try store.transferPlanner.quote(destination: vesta, burnProfile: planned.burn, ship: ship,
                                                    state: store.state, catalog: store.catalog)
        let fuel = try #require(store.state.player.boardedShip?.fuel)
        if quote.fuelRequired > fuel {
            try #require(store.send(.refuel(units: quote.fuelRequired - fuel, station: ceres, ship: ship)).wasAccepted)
        }
        try #require(store.send(.depart(destination: vesta, burnProfile: planned.burn, ship: ship)).wasAccepted)
        #expect(store.voyageDraft?.itinerary == planned.itinerary, "An unrelated flight never consumes the plan")
        try land(store)
        #expect(store.voyageDraft?.itinerary == planned.itinerary)
        let review = try #require(store.voyageReview())
        #expect(review.elsewhere && review.blocked)
    }

    /// Signing the planned job and flying its leg by hand moves the plan on
    /// past that leg only.
    @Test func signingTheDirectFlightConsumesOnlyThatLeg() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try coolant(store)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        try #require(store.editVoyage { try $0.extend(mars) }.wasAccepted)
        let burn = try #require(store.voyageDraft?.burn)
        let quote = try store.transferPlanner.quote(destination: vesta, burnProfile: burn, ship: ship,
                                                    state: store.state, catalog: store.catalog)
        if let fuel = store.state.player.boardedShip?.fuel, quote.fuelRequired > fuel {
            try #require(store.send(.refuel(units: quote.fuelRequired - fuel, station: ceres, ship: ship)).wasAccepted)
        }
        try #require(store.send(.signAndDepart(offer: job.offer.id, burnProfile: burn, ship: ship)).wasAccepted)
        try land(store)
        let next = try #require(store.voyageDraft)
        #expect(next.origin == vesta && next.ports == [mars] && next.jobs.isEmpty)
        #expect(store.voyageReview()?.blocked == false)
    }

    /// Rafi and the Vesta job share one Express crossing straight from
    /// Ceres. Planning spends nothing; the landing pays each once.
    @Test func directRafiAndTheVestaJobFlyOneCrossingAndPayEachOnce() throws {
        let store = try career()
        let job = try coolant(store)
        let cash = store.state.player.credits
        #expect(store.proposeVoyage(PlannerIntent(job.plan)) == nil)
        let rafi = try party(store, to: vesta, named: "Rafi Haddad")
        var request = PlannerIntent(destination: vesta)
        request.cabin = rafi
        #expect(store.proposeVoyage(request) == nil, "Job and traveler share the Vesta stop")
        try #require(store.editVoyage { try $0.updateFirst { $0.burn = .express } }.wasAccepted)
        #expect(store.state.player.credits == cash, "Planning spends nothing")
        let review = try #require(store.voyageReview())
        #expect(!review.blocked)
        let leg = try #require(review.quote.stops.first.map(PlanLeg.init))
        let fly = try authorize(store, .fly)
        #expect(fly.legs.count == 1 && fly.legs[0].burn == .express && fly.legs[0].jobs == [job.offer.id])
        #expect(fly.legs[0].parties == rafi.partyIDs && fly.legs[0].spend == leg.spend)
        try #require(store.flyPlan(fly).wasAccepted)
        let journey = try #require(store.state.activeJourney)
        #expect(journey.burnProfile == .express && journey.arrivesAt == leg.arrival)
        #expect(journey.manifest.contract?.id == job.offer.id && journey.manifest.passengers?.booking == rafi)
        try land(store)
        let receipt = try #require(store.state.ledger.latest)
        #expect(receipt.deliveredContract && receipt.passengerFare > 0 && receipt.deliveryPayment == leg.delivery)
        #expect(store.voyageDraft == nil, "The flown leg was the whole plan")
    }

    // MARK: Flight sections

    /// The Flight sections are their own views now. Their rows still sit
    /// in the controls column as they did inline: each row takes the
    /// column's spacing, so a wider spacing grows every section. Drawing
    /// them never changes the plan.
    @Test func flightSectionsKeepTheColumnSpacingOfTheirRows() throws {
        let store = try career()
        let job = try gatePlan(store)
        let draft = try #require(store.voyageDraft)
        let review = try #require(store.voyageReview())
        let leg = try #require(review.quote.stops.first.map(PlanLeg.init))
        let ship = try #require(store.state.player.activeShip)
        let quote = try store.transferPlanner.quote(destination: mars, burnProfile: draft.burn, ship: ship,
                                                    state: store.state, catalog: store.catalog)
        func height(_ spacing: CGFloat, _ content: some View) -> CGFloat {
            NSHostingView(rootView: VStack(alignment: .leading, spacing: spacing) { content }
                .frame(width: 400).environment(\.colorScheme, .dark)).fittingSize.height
        }
        func grows(_ content: some View) -> Bool { height(40, content) - height(0, content) >= 40 }
        #expect(grows(PlanLegDetails(leg: leg, title: "This leg as planned", offer: nil, catalog: store.catalog)))
        let boarded = store.state.player.boardedShip
        // The Vesta job picked for a Vesta leg, beside a planned purchase:
        // the job choices and the purchases are two sections.
        #expect(grows(FlightCargoChoices(store: store, draft: draft, ship: boarded, destination: vesta, offer: job,
                                         goods: [PurchaseLimit(item: water, quantity: 1, unitCeiling: 40)], planLeg: leg,
                                         pick: { _, _ in }, removePurchase: { _ in })))
        #expect(height(0, FlightReadout(store: store, plan: quote, quoted: leg, previewing: false, ship: boarded,
                                        fuelPrice: 10, offer: nil)) > 0)
        // The window comparison draws from the two quoted legs alone.
        #expect(height(0, NextWindowComparison(now: leg, waited: leg, leavesNow: true, offer: nil, catalog: store.catalog,
                                               offersWindow: true, planWindowDisabled: false, rehearse: {}, planWindow: {})) > 0)
        #expect(store.voyageDraft == draft, "Drawing a section never edits the plan")
    }

    /// Signed water owed at Vesta and an unsaved route elsewhere are two
    /// sections in the column, each taking its spacing as when inline.
    /// The pending release stays with Flight: the section only binds it.
    @Test func owedFreightAndASuggestionKeepTheColumnSpacing() throws {
        let store = try career()
        _ = try layover(store)
        let ship = try #require(store.state.player.activeShip)
        let owed = FlightDetour.owed(store.state, ship: ship)
        #expect(owed.map(\.port) == [vesta])
        func height(_ spacing: CGFloat) -> CGFloat {
            let section = FlightObligations(
                store: store, owed: owed, missing: [], hasPlan: false, here: false, unplanned: true,
                suggested: PlannerIntent(destination: ceres, burn: .economy), burn: .economy, releasing: .constant(nil),
                plan: { _ in }, addBack: {}, release: { _ in })
            return NSHostingView(rootView: VStack(alignment: .leading, spacing: spacing) { section }
                .frame(width: 400).environment(\.colorScheme, .dark)).fittingSize.height
        }
        #expect(height(40) - height(0) >= 40)
    }

    @Test func paymentsNameTheirBaseAndBonus() {
        #expect(PaymentText.paid(1_035, base: 920) == "\(1_035.credits) (\(920.credits) base + \(115.credits) bonus)")
        #expect(PaymentText.paid(920, base: 920) == 920.credits)
    }
}

// MARK: - Flight plan decisions on the in-game plate

/// Every gameplay question in Flight, Cabin and Orders asks on a plate:
/// the route now, each option's route and what it keeps and gives up. The
/// plate only reads; each answer is checked against the plan, captain,
/// hull, berth and signed freight it showed before anything is saved.
@MainActor @Suite(.serialized)
struct PlanDialogTests {
    private func career(seed: UInt64 = 31) throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = seed
        let store = GameStore(scenario: scenario, repository: nil, clock: StillClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        return store
    }

    private func party(_ store: GameStore, to port: StationID, named name: String) throws -> CabinReservation {
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { $0.id == port })
        let party = try #require(gate.parties.first { $0.lead.name == name })
        return try #require(gate.reserving([party.id]))
    }

    /// The acceptance case: Quiet Works' six-water job to Vesta planned at
    /// Ceres, two water held and four loaded, then Nell Ward for Mars from
    /// Cabin. Nothing is signed yet.
    private func nellAsks(_ store: GameStore) throws -> (job: FreightOffer, nell: CabinReservation, choice: VoyageChoice) {
        let ship = try #require(store.state.player.activeShip)
        let job = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(job.best))) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        var request = PlannerIntent(destination: mars)
        let nell = try party(store, to: mars, named: "Nell Ward")
        request.cabin = nell
        return (job.offer, nell, try #require(store.proposeVoyage(request)))
    }

    private func day(_ count: Int) -> GameTime { GameTime.zero.addingDays(count) }

    // MARK: Windows and keys

    private func window(_ view: some View, size: CGSize) -> (NSWindow, NSHostingView<AnyView>) {
        let host = NSHostingView(rootView: AnyView(view.environment(\.colorScheme, .dark)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        // No open or close animation: while the screen is locked each one stalls and strands a thread.
        window.animationBehavior = .none
        window.orderFrontRegardless()
        window.makeKey()
        settle(host)
        return (window, host)
    }

    private func settle(_ host: NSView) {
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
    }

    private enum Key { case escape, enter }

    private func press(_ key: Key, in window: NSWindow, settling: Bool = true) {
        let (characters, code): (String, UInt16) = key == .escape ? ("\u{1b}", 53) : ("\r", 36)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { continue }
            if type == .keyUp || !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
        if settling, let view = window.contentView { settle(view) }
    }

    /// A click at a point measured from the window's top left.
    private func click(_ x: CGFloat, _ y: CGFloat, in window: NSWindow) {
        let at = CGPoint(x: x, y: window.contentLayoutRect.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                           clickCount: 1, pressure: 1)
            if let event { window.sendEvent(event) }
        }
        if let view = window.contentView { settle(view) }
    }

    private func snapshot(_ host: NSView, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["PLAN_DIALOG_SNAPSHOTS"] else { return }
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
    }

    /// The plan question over the Ceres dock art at the game's interface
    /// scale, beside a key that must go inert while it asks. Unscaled, the
    /// key sits at (20...140, 20...60) from the top left.
    private func choiceScene(_ store: GameStore, _ binding: Binding<VoyageChoice?>, size: CGSize, scaled: Bool = true,
                             beneath: @escaping () -> Void = {}) -> some View {
        let factor = scaled ? InterfaceScale.automatic.factor(in: size) : 1
        return ZStack(alignment: .topLeading) {
            Image("port.ceres.mining.background").resizable().aspectRatio(contentMode: .fill)
                .frame(width: size.width / factor, height: size.height / factor).clipped()
            Button(action: beneath) { Color.gray.frame(width: 120, height: 40) }
                .buttonStyle(.plain).padding(20)
            Color.clear.voyageChoice(binding, store: store)
        }
        .frame(width: size.width / factor, height: size.height / factor)
        .gameDialogHost()
        .scaleEffect(factor)
        .frame(width: size.width, height: size.height)
    }

    /// Any plate over the dock, for a look at it.
    private func plateScene(_ dialog: @escaping () -> GameDialog, size: CGSize) -> (Binding<Int?>, some View) {
        final class Box { var value: Int? = 1 }
        let box = Box()
        let binding = Binding(get: { box.value }, set: { box.value = $0 })
        let factor = InterfaceScale.automatic.factor(in: size)
        let view = ZStack {
            Image("port.ceres.mining.background").resizable().aspectRatio(contentMode: .fill)
            Color.clear.gameDialog(item: binding) { _ in dialog() }
        }
        .frame(width: size.width / factor, height: size.height / factor)
        .clipped()
        .gameDialogHost()
        .scaleEffect(factor)
        .frame(width: size.width, height: size.height)
        return (binding, view)
    }

    private func fitting(_ view: some View, width: CGFloat) -> CGSize {
        let host = NSHostingView(rootView: AnyView(view.frame(width: width).environment(\.colorScheme, .dark)))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    /// The plate's height at `width` from its parts as the shared plate
    /// stacks them: header and rules, the title block, the details and one
    /// row of keys. Assumes the keys fit one row; see `keyRow`.
    private func plateHeight(_ dialog: GameDialog, width: CGFloat) -> CGFloat {
        let inner = width - 40
        let title = HStack(alignment: .top, spacing: 16) {
            dialog.emblem
            VStack(alignment: .leading, spacing: 8) {
                Text(dialog.title).font(.system(size: 21, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                if let message = dialog.message {
                    Text(message).font(.system(size: 14)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        let details = dialog.details.map { fitting($0, width: inner).height } ?? 0
        return 44 + 1 + 18 + fitting(title, width: inner).height + 14 + details + 20 + 1 + 68
    }

    /// The width one row of the plate's keys needs: cancel, a gap, the rest.
    private func keyRow(_ dialog: GameDialog) -> CGFloat {
        func natural(_ title: String, _ role: GameDialogAction.Role?, _ legend: String?) -> CGFloat {
            let host = NSHostingView(rootView: AnyView(GameKeyLabel(title: title, role: role, legend: legend).fixedSize()
                .environment(\.colorScheme, .dark)))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.width
        }
        let labels = [natural(dialog.cancel.title, nil, "esc")]
            + dialog.actions.map { natural($0.title, $0.role, $0.role == .primary ? "↩" : nil) }
        return labels.reduce(0) { $0 + $1 + 28 } + 18 + 10 * CGFloat(labels.count) + 32
    }

    /// Every line of the plate, in reading order.
    private func words(_ brief: VoyageChoiceBrief) -> String {
        var lines = [brief.title] + brief.lead + [brief.request ?? ""]
        for option in brief.options {
            lines += [option.label] + option.drops + option.changes + option.signed + option.keeps
        }
        return (lines + brief.unoffered + [brief.closing, brief.keep]).joined(separator: "\n")
    }

    /// Each fact the proposer attached to the choice is on the plate:
    /// its reason, every option's changes and drops, and why any option
    /// isn't offered.
    private func expectEveryFact(_ choice: VoyageChoice, _ catalog: GameCatalog, sourceLocation: SourceLocation = #_sourceLocation) {
        let brief = VoyageChoiceText.brief(choice, catalog)
        let text = words(brief)
        if let reason = choice.reason { #expect(text.contains(reason), "Reason on the plate", sourceLocation: sourceLocation) }
        for (option, outcome) in choice.outcomes where option != .keep {
            switch outcome {
            case .plan(_, let removes):
                for line in removes where VoyageChoiceText.saleOnly(choice) == nil {
                    #expect(text.contains(line), "\(option): \(line)", sourceLocation: sourceLocation)
                }
                #expect(brief.options.contains { $0.option == option }, "\(option) is a key", sourceLocation: sourceLocation)
            case .unavailable(let why):
                if VoyageChoiceText.saleOnly(choice) != .swap {
                    #expect(text.contains(why), "\(option) not offered: \(why)", sourceLocation: sourceLocation)
                }
                #expect(!brief.options.contains { $0.option == option }, sourceLocation: sourceLocation)
            }
        }
        #expect(!brief.options.contains { $0.role == .primary && $0.option == .replace }, "Return never replaces",
                sourceLocation: sourceLocation)
        #expect(brief.options.filter { $0.role == .primary }.count <= 1, sourceLocation: sourceLocation)
    }

    /// Nell's question with stopping first saying nothing else: the one
    /// key that keeps everything, so Return takes it.
    private func quietly(_ choice: VoyageChoice) throws -> VoyageChoice {
        guard case .plan(let next, _)? = choice.outcome(.stopFirst) else { throw CancellationError() }
        return VoyageChoice(id: UUID(), kind: choice.kind, ship: choice.ship, port: choice.port, request: choice.request,
                            target: choice.target, current: choice.current, held: choice.held,
                            outcomes: choice.outcomes.map { $0.0 == .stopFirst ? (.stopFirst, .plan(next, removes: [])) : $0 },
                            reason: choice.reason)
    }
    // MARK: The acceptance case, read

    @Test func nellsQuestionShowsTheMarsStopTheWaterRidingThroughAndWhatReplacingDrops() throws {
        let store = try career()
        let (job, nell, choice) = try nellAsks(store)
        let catalog = store.catalog
        let brief = VoyageChoiceText.brief(choice, catalog)
        #expect(brief.title == "Add Mars to the route?")
        #expect(brief.department == "Flight plan · Ceres")
        #expect(brief.request == "Nell Ward · 1 seat · Ceres → Mars · 595 cr fare · not signed until departure")
        #expect(nell.fare == 595)
        // The plan now: Ceres → Vesta with the water job, nothing signed.
        #expect(VoyageChoiceText.route(brief.now, catalog) == "Ceres → Vesta")
        #expect(brief.now.facts(at: 0) == [.delivers(job)])
        #expect(VoyageChoiceText.fact(.delivers(job), catalog) == "Deliver 6 × water · Gauge House · Cooling loop")
        #expect(choice.held[water] == 6 && store.state.consignments.isEmpty, "Two held and four loaded; none signed")

        #expect(brief.options.map(\.id) == ["plan.choice.stopFirst", "plan.choice.replace"])
        let first = brief.options[0], replace = brief.options[1]
        // Stopping first: Mars is new, Nell leaves there and the water
        // rides through to Vesta, still signed at Ceres.
        #expect(first.label == "Stop at Mars first, then Vesta · freight still signs here")
        #expect(VoyageChoiceText.route(first.route, catalog) == "Ceres → Mars → Vesta")
        #expect(first.route.stops.map(\.added) == [true, false] && first.route.dropped.isEmpty)
        #expect(first.route.facts(at: 0) == [.leaves(nell), .rides(job)])
        #expect(first.route.facts(at: 0).map { VoyageChoiceText.fact($0, catalog) }
                == ["Nell Ward leaves · 595 cr fare", "6 × water rides through to Vesta"])
        #expect(first.route.changedStops(from: brief.now) == [0], "Vesta is unchanged, so only Mars gets a line")
        #expect(first.drops.isEmpty && first.signed.isEmpty)
        #expect(first.changes == ["Gauge House · Cooling loop still signs at Ceres and rides through to Vesta."])
        #expect(first.keeps == ["Gauge House · Cooling loop to Vesta"])
        #expect(first.role == .standard, "A key that moves work never answers Return")
        // Replacing: Mars only; Vesta and the job go.
        #expect(replace.label == "Replace the plan · drop 1 item" && replace.role == .destructive)
        #expect(VoyageChoiceText.route(replace.route, catalog) == "Ceres → Mars" && replace.route.dropped == [vesta])
        #expect(replace.drops == ["Gauge House · Cooling loop (6 × water, signs at Ceres for Vesta)"])
        #expect(replace.keeps.isEmpty && replace.route.facts(at: 0) == [.leaves(nell)])
        // After isn't offered, and why.
        #expect(brief.unoffered == ["Continuing to Mars afterwards isn’t offered. Nell Ward must fly directly from Ceres to Mars."])
        #expect(brief.closing == "Cargo aboard and signed freight stay as they are. Only the plan changes. Your ship stays docked.")
        #expect(brief.keep == "Keep the plan as it is" && brief.keepID == "plan.choice.keep")
        expectEveryFact(choice, catalog)

        // The plate: the same keys, and building it changes nothing.
        let dialog = VoyageChoicePlate.dialog(choice, store: store, witness: PlanWitness(store)) { _ in
            Issue.record("Building never answers")
        }
        #expect(dialog.identifier == "plan.choice" && dialog.cancel.id == "plan.choice.keep" && dialog.width == 1_000)
        #expect(dialog.message == "Nell Ward · 1 seat · Ceres → Mars · 595 cr fare · not signed until departure")
        #expect(dialog.cancel.title == "Keep the plan as it is" && dialog.reading == "Plan edit · signs at departure")
        #expect(dialog.actions.map(\.id) == ["plan.choice.stopFirst", "plan.choice.replace"])
        #expect(dialog.actions.map(\.role) == [.standard, .destructive])
        #expect(dialog.actions[0].help == "Plans Ceres → Mars → Vesta. Nothing signs, boards or is bought until each leg departs.")
        #expect(dialog.actions[1].help == "Plans Ceres → Mars. Drops 1 item. Nothing signs, boards or is bought until each leg departs.")
        #expect(store.voyageDraft?.ports == [vesta])
    }

    /// Jo Ibarra's charter can't share the cabin: the plate names who it
    /// keeps and who replacing seats, with the water staying aboard.
    /// An inserting route that would give up planned work names the loss
    /// from the plans themselves, even when the proposer listed nothing:
    /// it warns, keeps no "all planned work" claim and never answers Return.
    @Test func aRouteThatGivesUpWorkSaysSoEvenUnworded() throws {
        let store = try career()
        let (_, _, choice) = try nellAsks(store)
        let marsOnly = try #require(choice.outcomes.first { $0.0 == .replace }.flatMap { pair -> VoyageItinerary? in
            if case .plan(let next, _) = pair.1 { return next } else { return nil }
        })
        let quiet = VoyageChoice(id: UUID(), kind: choice.kind, ship: choice.ship, port: choice.port, request: choice.request,
                                 target: choice.target, current: choice.current, held: choice.held,
                                 outcomes: [(.keep, .plan(choice.current.itinerary, removes: [])),
                                            (.stopFirst, .plan(marsOnly, removes: []))],
                                 reason: nil)
        let brief = VoyageChoiceText.brief(quiet, store.catalog)
        let option = try #require(brief.options.first)
        #expect(option.drops == ["Gauge House · Cooling loop (6 × water, signs at Ceres for Vesta)"], "\(option.drops)")
        #expect(option.role == .destructive && option.loses)
        #expect(!VoyageChoiceText.keepsEveryStop(choice.current.itinerary, in: marsOnly))
        #expect(VoyageChoiceText.help(option, store.catalog).contains("Drops 1 item"))
        let dialog = VoyageChoicePlate.dialog(quiet, store: store, witness: PlanWitness(store)) { _ in }
        #expect(!dialog.actions.contains { $0.role == .primary })
    }

    @Test func aConflictNamesBothSidesAndWhatStaysAboard() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let jo = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:cabin.relief-engineer") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(jo.best))) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        var request = PlannerIntent(destination: mars, burn: try #require(store.voyageDraft).burn)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        let choice = try #require(store.proposeVoyage(request))
        #expect(choice.kind == .conflict)
        let brief = VoyageChoiceText.brief(choice, store.catalog)
        #expect(brief.title == "This can’t share the leg to Mars")
        #expect(brief.keep == "Keep Jo’s charter" && brief.options.map(\.label) == ["Replace Jo’s charter with Nell Ward"])
        #expect(brief.options.map(\.role) == [.destructive])
        #expect(brief.lead.joined().contains("chartered") && brief.lead.joined().contains("stays aboard as your own cargo"))
        #expect(brief.options[0].drops.count == 1 && brief.options[0].drops[0].contains("Jo Ibarra’s charter"))
        expectEveryFact(choice, store.catalog)
    }

    /// Every kind of question keeps its title, keys, identifiers and facts,
    /// with long names, a swap of the plan's own sale, a busy plan and a
    /// refusal, built from typed choices.
    @Test func everyKindOfChoiceKeepsItsWordsKeysAndFacts() throws {
        let store = try career()
        let (job, nell, nellChoice) = try nellAsks(store)
        let catalog = store.catalog
        let plan = nellChoice.current
        func asked(_ kind: VoyageChoice.Kind, _ outcomes: [(VoyageChoice.Option, VoyageChoice.Outcome)],
                   request: PlannerIntent = PlannerIntent(destination: mars), reason: String? = nil) -> VoyageChoice {
            VoyageChoice(id: UUID(), kind: kind, ship: plan.ship, port: ceres, request: request, target: mars, current: plan,
                         held: nellChoice.held, outcomes: [(.keep, .plan(plan.itinerary, removes: []))] + outcomes, reason: reason)
        }
        let long = String(repeating: "A very long buyer name for the cooling loop at Quiet Works ", count: 2)
        let busy = (0..<6).map { "\(long)\($0) (6 × water, signs at Ceres for Vesta)" }
        let stopFirst = try #require(nellChoice.outcome(.stopFirst))
        let replaced = try #require(nellChoice.outcome(.replace))
        let cases: [(VoyageChoice, title: String, keys: [String], keep: String)] = [
            (asked(.destination, [(.stopFirst, stopFirst), (.stopAfter, .unavailable("No later stop: \(long)")),
                                  (.replace, .plan(nil, removes: busy))]),
             "Add Mars to the route?", ["plan.choice.stopFirst", "plan.choice.replace"], "Keep the plan as it is"),
            (asked(.sameStop, [(.replace, replaced)]), "Replace planned work?", ["plan.choice.replace"], "Keep the plan as it is"),
            (asked(.laterStop, [(.flyFirst, .plan(plan.itinerary, removes: [])), (.replace, replaced)]),
             "Mars is a later stop", ["plan.choice.flyFirst", "plan.choice.replace"], "Keep the plan as it is"),
            (asked(.stale, [(.continueHere, .unavailable("No later stops remain after this port.")), (.replace, replaced)]),
             "Start a new plan at Ceres?", ["plan.choice.replace"], "Keep the old plan"),
            (asked(.burn, [(.adoptBurn, .plan(plan.itinerary, removes: ["the leg to Vesta flies Express instead of Economy"])),
                           (.replace, replaced)], reason: "On Economy the job arrives late."),
             "Late on the planned burn", ["plan.choice.adoptBurn", "plan.choice.replace"], "Keep the plan as it is"),
            (asked(.suggestion, [(.adoptSuggestion, .plan(plan.itinerary, removes: []))]),
             "Fly to Mars instead of Vesta?", ["plan.choice.adoptSuggestion"], "Keep my plan"),
            (asked(.newTerms, [(.useNewTerms, .plan(plan.itinerary, removes: ["Reaches Vesta too late for signed \(long)."]))],
                   request: PlannerIntent(destination: vesta, job: job), reason: "Re-posted at 1,200 cr."),
             "Use the new terms for Gauge House · Cooling loop?", ["plan.choice.useNewTerms"], "Keep the planned terms"),
        ]
        for (choice, title, keys, keep) in cases {
            let brief = VoyageChoiceText.brief(choice, catalog)
            #expect(brief.title == title && brief.keep == keep && brief.keepID == "plan.choice.keep")
            #expect(brief.options.map(\.id) == keys, "\(choice.kind)")
            #expect(!brief.refusal)
            expectEveryFact(choice, catalog)
        }
        // A plan option that gives up nothing is the one Return takes.
        let flyFirst = VoyageChoiceText.brief(cases[2].0, catalog)
        #expect(flyFirst.options.map(\.role) == [.primary, .destructive])
        // A busy replacement counts what it drops on its key.
        #expect(VoyageChoiceText.brief(cases[0].0, catalog).options[1].label == "Replace the plan · drop 6 items")
        #expect(VoyageChoiceText.brief(cases[0].0, catalog).options[1].route.stops.isEmpty)
        // Signed freight made late is said apart and closes the plate.
        let terms = VoyageChoiceText.brief(cases[6].0, catalog)
        #expect(terms.options[0].signed.count == 1 && terms.options[0].role == .standard)
        #expect(terms.closing.hasPrefix("Signed freight stays signed and aboard with any choice"))
        // A refusal is a notice with one key.
        var party = PlannerIntent(destination: mars)
        party.cabin = nell
        let refused = VoyageChoice(id: UUID(), kind: .refused, ship: plan.ship, port: ceres, request: party, target: mars,
                                   current: plan, held: [:], outcomes: [(.keep, .plan(plan.itinerary, removes: []))],
                                   reason: "Orders are active for this ship.")
        let notice = VoyageChoiceText.brief(refused, catalog)
        #expect(notice.refusal && notice.title == "Plan unchanged" && notice.keep == "OK" && notice.keepID == "plan.choice.ok")
        #expect(notice.lead == ["Orders are active for this ship.", "Nothing changed. The plan is as it was."])
        let plate = VoyageChoicePlate.dialog(refused, store: store, witness: nil) { _ in }
        #expect(plate.tone == .refusal && plate.actions.isEmpty && plate.cancel.id == "plan.choice.ok")
    }

    // MARK: Answering

    @Test func escapeKeepsThePlanAndTheGameBeneathIsInert() throws {
        let store = try career()
        let (_, _, choice) = try nellAsks(store)
        let before = store.state
        var asking: VoyageChoice? = choice
        var beneath = 0
        let binding = Binding(get: { asking }, set: { asking = $0 })
        let size = CGSize(width: 1_140, height: 780)
        let (window, _) = window(choiceScene(store, binding, size: size, scaled: false) { beneath += 1 }, size: size)
        defer { window.close() }
        click(80, 40, in: window)
        #expect(beneath == 0, "The dock beneath is inert under the plate")
        press(.enter, in: window)
        #expect(asking != nil, "Return answers nothing: no option keeps everything")
        press(.escape, in: window)
        press(.escape, in: window)
        #expect(asking == nil)
        #expect(store.state.voyagePlans == before.voyagePlans && store.state.player.credits == before.player.credits)
        #expect(store.state.player.ownedShips == before.player.ownedShips, "Cargo untouched")
        click(80, 40, in: window)
        #expect(beneath == 1, "The game is live again")
    }

    @Test func returnTakesTheKeyThatKeepsEverythingOnceAndSignsNothing() throws {
        let store = try career()
        let (job, nell, asked) = try nellAsks(store)
        let choice = try quietly(asked)
        #expect(VoyageChoiceText.brief(choice, store.catalog).options.map(\.role) == [.primary, .destructive])
        var asking: VoyageChoice? = choice
        let binding = Binding(get: { asking }, set: { asking = $0 })
        let size = CGSize(width: 1_140, height: 780)
        let (window, _) = window(choiceScene(store, binding, size: size), size: size)
        defer { window.close() }
        let revision = try #require(store.voyageDraft?.revision)
        press(.enter, in: window, settling: false)
        press(.enter, in: window)
        #expect(asking == nil)
        let planned = try #require(store.voyageDraft)
        #expect(planned.ports == [mars, vesta] && planned.first?.cabin == nell && planned.first?.through == [job])
        #expect(planned.revision == revision + 1, "Saved once")
        #expect(store.state.consignments.isEmpty && store.state.activeJourney == nil, "Planning signs and flies nothing")
    }

    /// Another window edits the plan while the plate is open. The plate
    /// keeps showing what it asked and flags it; answering asks again with
    /// the newer plan and never writes the old answer over it.
    @Test func anEditFromAnotherWindowIsNeverOverwrittenAndTheQuestionIsAskedAgain() throws {
        let store = try career()
        let (_, _, asked) = try nellAsks(store)
        let choice = try quietly(asked)
        let witness = PlanWitness(store)
        var asking: VoyageChoice? = choice
        let binding = Binding(get: { asking }, set: { asking = $0 })
        let size = CGSize(width: 1_140, height: 780)
        let (window, host) = window(choiceScene(store, binding, size: size), size: size)
        defer { window.close() }
        #expect(!VoyageChoicePlate.moved(choice, store: store, witness: witness))
        try #require(store.editVoyage { try $0.updateFirst { $0.fuelReserve = 3 } }.wasAccepted)
        let theirs = try #require(store.voyageDraft)
        settle(host)
        #expect(VoyageChoicePlate.moved(choice, store: store, witness: witness), "The open plate says the plan moved on")
        try snapshot(host, "nell-moved-1140x780")
        press(.enter, in: window)
        let again = try #require(asking, "Asked again on a fresh plate")
        #expect(again.id != choice.id && again.current == theirs)
        #expect(store.voyageDraft == theirs, "The newer plan stands")
        press(.enter, in: window)
        #expect(asking?.id == again.id, "The fresh question has no key that keeps everything")
        press(.escape, in: window)
        #expect(asking == nil && store.voyageDraft == theirs)
    }

    /// Orders approved elsewhere while the plate is open: the save refuses
    /// and the refusal is its own plate, which holds the dock inert until
    /// Return acknowledges it.
    @Test func aRefusedAnswerIsAChainedNoticeAndChangesNothing() throws {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(job.best))) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        try #require(store.editVoyage { try $0.setTiming(.at(day(14))) }.wasAccepted)
        var request = PlannerIntent(destination: mars)
        request.cabin = try party(store, to: mars, named: "Nell Ward")
        let choice = try quietly(try #require(store.proposeVoyage(request)))
        var asking: VoyageChoice? = choice
        var beneath = 0
        let binding = Binding(get: { asking }, set: { asking = $0 })
        let size = CGSize(width: 1_140, height: 780)
        let (window, host) = window(choiceScene(store, binding, size: size, scaled: false) { beneath += 1 }, size: size)
        defer { window.close() }
        try #require(store.approvePlan(try store.planAuthorization(.approve(legs: 1)).get()).wasAccepted)
        #expect(store.state.orders.active != nil && !store.state.isTravelling)
        let approved = store.state.voyagePlans
        press(.enter, in: window)
        #expect(asking == nil)
        try snapshot(host, "plan-unchanged-1140x780")
        click(80, 40, in: window)
        #expect(beneath == 0, "The refusal plate holds the dock")
        #expect(store.state.voyagePlans == approved)
        press(.enter, in: window)
        click(80, 40, in: window)
        #expect(beneath == 1, "Acknowledged; the dock is live")
        #expect(store.state.voyagePlans == approved)
    }

    /// The answer path itself: the witness first, then the store's checks.
    @Test func answersAreCheckedAgainstWhatThePlateShowed() throws {
        let store = try career()
        let (_, _, choice) = try nellAsks(store)
        let witness = PlanWitness(store)
        #expect(witness.refusal(store) == nil)
        // Another career's captain never answers this one's question.
        let other = try career(seed: 32)
        #expect(witness.refusal(other)?.contains("captain changed") == true)
        if case .refused(let why) = PlanAnswer.apply(choice, .stopFirst, witness: PlanWitness(other), store: store) {
            #expect(why.contains("captain changed"))
        } else {
            Issue.record("A stranger's witness is refused")
        }
        #expect(store.voyageDraft?.ports == [vesta])
        // Selling free cargo changes nothing the witness guards, but the
        // store sees the hold changed and asks again.
        let ship = try #require(store.state.player.activeShip)
        try #require(store.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship)).wasAccepted)
        #expect(witness.refusal(store) == nil)
        guard case .ask(let next) = PlanAnswer.apply(choice, .stopFirst, witness: witness, store: store) else {
            Issue.record("A changed hold asks again"); return
        }
        #expect(next.id != choice.id && store.voyageDraft?.ports == [vesta])
        // Fresh, it applies.
        #expect(PlanAnswer.apply(next, .stopFirst, witness: PlanWitness(store), store: store) == .done)
        #expect(store.voyageDraft?.ports == [mars, vesta])
        // Keep is never applied: it is the cancel.
        #expect(PlanAnswer.apply(next, .keep, witness: nil, store: store) == .done && store.voyageDraft?.ports == [mars, vesta])
    }

    /// An answer to a question about a plan that has since been cleared or
    /// replaced in another window never saves anything, even where the
    /// request would now merge on its own: it refuses, and both plans stay
    /// as they were. The same revision with another plan is still another
    /// plan.
    @Test func aStaleAnswerNeverLandsOnAClearedOrNewerPlan() throws {
        let store = try career()
        let (_, _, choice) = try nellAsks(store)
        let ship = try #require(store.state.player.activeShip)
        let shown = try #require(store.voyageDraft)
        // Another window clears the plan.
        try #require(store.editVoyage(from: shown) { $0.itinerary = VoyageItinerary(origin: ceres) }.wasAccepted)
        #expect(store.voyageDraft == nil)
        for option in [VoyageChoice.Option.stopFirst, .replace] {
            guard case .refused(let why) = PlanAnswer.apply(choice, option, witness: PlanWitness(store), store: store) else {
                Issue.record("\(option) on a cleared plan refuses"); continue
            }
            #expect(why.contains("Nothing changed"), "\(why)")
            #expect(store.voyageDraft == nil && store.state.voyagePlan(for: ship) == nil, "Nell never lands on the cleared plan")
        }
        // Another window plans a plain course to Mars: Nell would merge onto
        // it on her own, but this answer was about the Vesta plan.
        var direct = VoyageDraft(ship: ship, itinerary: VoyageItinerary(origin: ceres), revision: store.state.voyagePlan(for: ship)?.revision ?? 0)
        try direct.extend(mars)
        try #require(store.saveVoyage(direct).wasAccepted)
        let theirs = try #require(store.state.voyagePlan(for: ship))
        for option in [VoyageChoice.Option.stopFirst, .replace] {
            guard case .refused(let why) = store.resolveVoyage(choice, option) else {
                Issue.record("\(option) never applies to a newer plan"); continue
            }
            #expect(why.contains("Nothing changed. Make the request again"), "\(why)")
            #expect(store.state.voyagePlan(for: ship) == theirs, "Their plan is untouched")
            #expect(store.voyageDraft?.first?.cabin == nil)
        }
        // The question's plan with the live revision is still not the live
        // plan: its answer refuses or asks again, and saves nothing.
        let forged = VoyageChoice(id: UUID(), kind: choice.kind, ship: choice.ship, port: choice.port, request: choice.request,
                                  target: choice.target,
                                  current: VoyageDraft(ship: ship, itinerary: shown.itinerary, revision: theirs.revision),
                                  held: choice.held, outcomes: choice.outcomes, reason: choice.reason)
        guard case .refused = store.resolveVoyage(forged, .stopFirst) else {
            Issue.record("A reused revision never authorizes another plan"); return
        }
        #expect(store.state.voyagePlan(for: ship) == theirs)
        #expect(VoyageChoicePlate.moved(forged, store: store, witness: PlanWitness(store)), "The plate says the plan moved")
        let stale = VoyageChoicePlate.dialog(forged, store: store, witness: PlanWitness(store)) { _ in }
        #expect(stale.actions.count == 2
                && stale.actions.allSatisfy { $0.help == "The plan, hold or berth changed since this was asked. This asks again, or changes nothing." })
        // Keep is still the cancel, and the request made again against the
        // live plan still merges on its own, as it always did.
        #expect(store.resolveVoyage(choice, .keep) == .done && store.state.voyagePlan(for: ship) == theirs)
        #expect(store.proposeVoyage(choice.request) == nil)
        #expect(store.voyageDraft?.ports == [mars] && store.voyageDraft?.first?.cabin == choice.request.cabin)
        // An old answer for what the live plan already carries says so.
        guard case .refused(let already) = store.resolveVoyage(choice, .replace) else {
            Issue.record("Still never applied"); return
        }
        #expect(already.hasSuffix("The plan as it is now already has this request."), "\(already)")
    }

    /// A cabin taking the stop Jo Ibarra's charter flies to displaces the
    /// charter, which the stop editor names; the stop plate's losses spare
    /// it, though it is a real loss for any other caller. A charter can
    /// never ride through a stop (through freight carries no passenger).
    @Test func aDisplacedCharterIsNotDroppedTwiceAndNeverRidesThrough() throws {
        let store = try career()
        let jo = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:cabin.relief-engineer") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(jo.best))) == nil)
        let plan = try #require(store.voyageDraft)
        try #require(plan.ports == [mars] && plan.stops[0].offer?.id == jo.offer.id)
        var through = plan
        _ = try through.insertStop(vesta, before: 0, store.state, store.catalog)
        try through.update(through.stops[1].key) { $0.offer = nil }
        try through.update(through.stops[0].key) { $0.through = [jo.offer] }
        #expect(jo.offer.lane.passenger != nil, "Through freight carries no passenger, and a charter has one")
        let refused = store.saveVoyage(through)
        #expect(refused.refusal == "A saved itinerary is malformed.", "A charter never rides through: \(String(describing: refused))")
        #expect(store.voyageDraft == plan)
        // The same two stops with the charter as Mars's own job are not
        // malformed: only riding through is.
        var plain = through
        try plain.update(plain.stops[0].key) { $0.through = [] }
        try plain.update(plain.stops[1].key) { $0.offer = jo.offer }
        #expect(store.saveVoyage(plain).refusal != "A saved itinerary is malformed.")

        // Nell's cabin takes the charter's stop, as the stop editor's
        // "Replaces … charters the whole cabin" change does.
        var next = plan
        let nell = try party(store, to: mars, named: "Nell Ward")
        try next.update(plan.stops[0].key) { $0.offer = nil; $0.cabin = nell }
        let charter = VoyageDraft.jobName(jo.offer, store.catalog)
        #expect(VoyageChoiceText.losses(plan, to: next.itinerary, store.catalog, sparing: plan.stops[0]).all.isEmpty,
                "Not named again as a drop")
        #expect(VoyageChoiceText.losses(plan, to: next.itinerary, store.catalog).all == [charter], "A real loss all the same")
    }

    // MARK: Plan edits, releases and Flight's own questions

    /// A confirmed route edit saves only onto the plan it was worked out
    /// from: another window's edit since is never overwritten.
    @Test func aConfirmedEditSavesOnlyOntoThePlanItWasWorkedOutFrom() throws {
        let store = try career()
        _ = try nellAsks(store)
        let draft = try #require(store.voyageDraft)
        var cleared = draft
        cleared.itinerary = VoyageItinerary(origin: draft.origin)
        let edit = PlanEditConfirmation(title: "Clear the whole plan?", action: "Clear plan", shown: draft, draft: cleared,
                                        removed: draft.stops.flatMap { draft.workNames(on: $0.key, store.catalog) }, notes: [],
                                        breaks: [], removes: true, witness: PlanWitness(store))
        #expect(edit.detail == "Removes Gauge House · Cooling loop (6 × water, signs at Ceres for Vesta). Cargo aboard stays aboard and signed freight stays signed.")
        let plate = edit.dialog(store.catalog) {}
        #expect(plate.actions.map(\.id) == ["plan.confirm"] && plate.actions.map(\.role) == [.destructive])
        #expect(plate.cancel.id == "plan.confirm.cancel" && plate.cancel.title == "Keep the plan as it is")
        #expect(plate.identifier == "plan.confirm.plate")
        let (_, scene) = plateScene({ plate }, size: CGSize(width: 1_140, height: 780))
        let (window, host) = window(scene, size: CGSize(width: 1_140, height: 780))
        try snapshot(host, "clear-plan-1140x780")
        press(.enter, in: window)
        #expect(store.voyageDraft == draft, "Return never clears")
        window.close()

        try #require(store.editVoyage { try $0.updateFirst { $0.fuelReserve = 4 } }.wasAccepted)
        let theirs = try #require(store.voyageDraft)
        #expect(edit.apply(store)?.contains("changed since") == true)
        #expect(store.voyageDraft == theirs, "The newer plan stands")
        let fresh = PlanEditConfirmation(title: edit.title, action: edit.action, shown: theirs,
                                         draft: VoyageDraft(ship: theirs.ship, itinerary: VoyageItinerary(origin: theirs.origin),
                                                            revision: theirs.revision),
                                         removed: [], notes: ["The route goes."], breaks: [], removes: true, witness: PlanWitness(store))
        #expect(fresh.apply(store) == nil && store.voyageDraft == nil)
        #expect(store.state.player.boardedShip?.freeCargo[water] == 6, "Cargo aboard stays aboard")
        let insert = PlanEditConfirmation(title: "Insert Mars?", action: "Insert Mars", shown: theirs, draft: theirs, removed: [],
                                          notes: ["A note."], breaks: [], removes: false, witness: PlanWitness(store))
        #expect(insert.role == .standard && insert.dialog(store.catalog) {}.actions.allSatisfy { $0.role != .primary })
    }

    /// At the Mars layover the six water are signed for Vesta. Releasing
    /// them acts now: its own plate, its own keys, and a stale plate never
    /// releases another state's freight.
    @Test func aReleaseActsNowOnlyOnTheLotShown() throws {
        let store = try career()
        let (_, _, choice) = try nellAsks(store)
        #expect(store.resolveVoyage(choice, .stopFirst) == .done)
        try #require(store.approvePlan(try store.planAuthorization(.approve(legs: 1)).get()).wasAccepted)
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        if store.state.isPaused { try #require(store.send(.setPaused(false)).wasAccepted) }
        let lot = try #require(store.state.consignments.first)
        #expect(store.state.player.currentStation == mars && lot.destination == vesta)
        let release = SignedRelease(lot, store: store)
        for prefix in ["plan", "flight"] {
            let plate = release.dialog(store.catalog, prefix: prefix, port: mars) {}
            #expect(plate.identifier == "\(prefix).release.plate" && plate.cancel.id == "\(prefix).release.keep")
            #expect(plate.actions.map(\.id) == ["\(prefix).release.confirm"] && plate.actions.map(\.role) == [.destructive])
            #expect(plate.title == "Release Gauge House · Cooling loop?" && plate.reading == "Acts now · at berth")
        }
        let (loses, keeps) = SignedRelease.lines(lot, store.catalog)
        #expect(loses == ["You give up Gauge House · Cooling loop here. It pays nothing and can’t be signed again."])
        #expect(keeps == ["The 6 × water stay aboard as your own cargo.", "Nothing is sold or transferred."])
        let (_, scene) = plateScene({ release.dialog(store.catalog, prefix: "plan", port: mars) {} }, size: CGSize(width: 1_140, height: 780))
        let (window, host) = window(scene, size: CGSize(width: 1_140, height: 780))
        try snapshot(host, "release-mars-1140x780")
        press(.enter, in: window)
        #expect(store.state.consignments == [lot], "Return never releases")
        window.close()
        // A stranger's witness is refused; the shown one releases once.
        let stale = SignedRelease(lot, store: try career(seed: 32))
        #expect(stale.apply(store)?.wasAccepted == false && store.state.consignments == [lot])
        #expect(release.apply(store)?.wasAccepted == true)
        #expect(store.state.consignments.isEmpty && store.state.player.boardedShip?.freeCargo[water] == 6)
        #expect(release.apply(store)?.wasAccepted == false, "A repeated confirm releases nothing")
    }

    /// The question at each size: inside the window, keys on screen, and at
    /// the laptop size the whole question and one row of keys fit.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 3_840, height: 2_160), CGSize(width: 820, height: 600)])
    func nellsPlateFitsAndReadsAtEachSize(_ size: CGSize) throws {
        let store = try career()
        let (_, _, choice) = try nellAsks(store)
        var asking: VoyageChoice? = choice
        let binding = Binding(get: { asking }, set: { asking = $0 })
        let (window, host) = window(choiceScene(store, binding, size: size), size: size)
        defer { window.close() }
        try snapshot(host, "nell-mars-\(Int(size.width))x\(Int(size.height))")
        let factor = InterfaceScale.automatic.factor(in: size)
        let room = CGSize(width: size.width / factor, height: size.height / factor)
        let margin: CGFloat = room.width < 900 || room.height < 640 ? 14 : 28
        let dialog = VoyageChoicePlate.dialog(choice, store: store, witness: PlanWitness(store)) { _ in }
        let width = min(dialog.width, room.width - margin * 2)
        if room.height >= 780 - 1 {
            #expect(keyRow(dialog) <= width, "One row of keys: \(keyRow(dialog)) in \(width)")
            #expect(plateHeight(dialog, width: width) <= room.height - margin * 2,
                    "No scrolling: \(plateHeight(dialog, width: width)) in \(room.height - margin * 2)")
        }
        press(.escape, in: window)
        #expect(asking == nil && store.voyageDraft?.ports == [vesta])
    }

    /// Long names and a busy plan still lay out: the keys stack and the
    /// question scrolls rather than clipping, and nothing overflows its width.
    @Test func longNamesStackAndScrollRatherThanClip() throws {
        let store = try career()
        let (_, _, choice) = try nellAsks(store)
        let long = "Arcadia Exchange Hydroponics Cooperative · Emergency Coolant Loop Replacement"
        let busy = (0..<6).map { "\(long) \($0) (6 × water, signs at Ceres for Vesta)" }
        let crowded = VoyageChoice(id: UUID(), kind: .destination, ship: choice.ship, port: ceres, request: choice.request,
                                   target: mars, current: choice.current, held: choice.held,
                                   outcomes: choice.outcomes.map { $0.0 == .replace ? (.replace, .plan(nil, removes: busy)) : $0 },
                                   reason: "\(long) asked for this route.")
        let dialog = VoyageChoicePlate.dialog(crowded, store: store, witness: PlanWitness(store)) { _ in }
        #expect(dialog.actions[1].title == "Replace the plan · drop 6 items")
        let details = try #require(dialog.details)
        #expect(fitting(details, width: 300).width <= 300 + 0.5, "Wraps at a narrow width")
        let size = CGSize(width: 1_140, height: 780)
        let (_, scene) = plateScene({ dialog }, size: size)
        let (window, host) = window(scene, size: size)
        defer { window.close() }
        try snapshot(host, "busy-1140x780")
        press(.escape, in: window)
    }

    /// Flight's chart pick that leaves Vesta's work behind, adding the owed
    /// port back and later-stop work, each on its own plate and keys.
    @Test func flightsOtherQuestionsKeepTheirKeysAndRender() throws {
        let store = try career()
        let (job, _, choice) = try nellAsks(store)
        let before = try #require(store.voyageDraft)
        #expect(store.resolveVoyage(choice, .stopFirst) == .done)
        let plan = try #require(store.voyageDraft)
        let earth = StationID(rawValue: "station.earth-luna-gateway")
        let found = try #require(FlightDetour(to: earth, from: plan, state: store.state, catalog: store.catalog))
        let detour = DetourQuestion(detour: found, witness: PlanWitness(store))
        var flown: [String] = []
        let plate = detour.dialog(via: { flown.append("via") }, only: { flown.append("only") })
        // Flying elsewhere first delays owed freight: no key answers Return.
        #expect(!plate.actions.contains { $0.role == .primary })
        #expect(plate.identifier == "flight.detour" && plate.cancel.id == "flight.detour.keep")
        #expect(keyRow(plate) <= plate.width, "The detour's keys fit one row on a laptop: \(keyRow(plate)) in \(plate.width)")
        #expect(plate.title == "Fly to Earth-Luna instead?")
        #expect(plate.actions.map(\.id).last == "flight.detour.only" && plate.actions.last?.role == .destructive)
        #expect(plate.actions.first?.title == found.keepLabel || found.detour == nil)
        var next = plan
        try next.extend(earth)
        let back = AddOwedBack(from: plan, next: next, catalog: store.catalog, witness: PlanWitness(store))
        #expect(back.dialog(store.catalog) {}.actions.map(\.id) == ["flight.addBack.confirm"])
        #expect(back.dialog(store.catalog) {}.cancel.id == "flight.addBack.keep")
        // Work for the Mars → Vesta leg, from the stop's own menu.
        let found2 = store.forecasts.suggestions(forLeg: 1, of: plan)
        let options = found2?.work(for: 1, of: plan, state: store.state, catalog: store.catalog) ?? []
        if let pick = options.first {
            var changed = plan
            var names = try changed.assign(pick, to: plan.stops[1].key, store.catalog, docked: nil, departs: nil,
                                           asOf: found2?.asOf, held: found2?.held, hull: found2?.hull)
            if names.isEmpty { names = ["The stop waits for its work."] }
            let work = StopWorkChange(index: 1, shown: plan, next: changed, names: names,
                                      drops: VoyageChoiceText.losses(plan, to: changed.itinerary, store.catalog).all,
                                      plan: pick, witness: PlanWitness(store))
            let workPlate = work.dialog(store.catalog) {}
            #expect(workPlate.actions.map(\.id) == ["plan.stop.2.work.replace"] && workPlate.cancel.id == "plan.stop.2.work.keep")
            let (_, scene) = plateScene({ workPlate }, size: CGSize(width: 1_140, height: 780))
            let (window, host) = window(scene, size: CGSize(width: 1_140, height: 780))
            try snapshot(host, "stop-work-1140x780")
            press(.enter, in: window)
            #expect(store.voyageDraft == plan, "Return never changes a stop")
            window.close()
        }
        for (name, dialog) in [("detour-earth", plate), ("add-back", back.dialog(store.catalog) {})] {
            let (_, scene) = plateScene({ dialog }, size: CGSize(width: 1_140, height: 780))
            let (window, host) = window(scene, size: CGSize(width: 1_140, height: 780))
            defer { window.close() }
            try snapshot(host, "\(name)-1140x780")
            press(.enter, in: window)
            press(.escape, in: window)
        }
        #expect(flown.isEmpty, "Return and Escape never fly a detour")
        #expect(store.voyageDraft == plan)

        // A stop change that gives up Nell's seat names it as a loss, never
        // answers Return, and saves only onto the plan it showed.
        let losing = StopWorkChange(index: 0, shown: plan, next: before, names: [], drops:
                                        VoyageChoiceText.losses(plan, to: before.itinerary, store.catalog).all,
                                    plan: try #require(store.forecasts.jobs.first { $0.offer.id == job.id }?.best),
                                    witness: PlanWitness(store))
        #expect(losing.drops == ["Nell Ward (1 seat, boards at Ceres for Mars)"], "\(losing.drops)")
        // The stop's own party is named by the stop editor, not twice.
        #expect(VoyageChoiceText.losses(plan, to: before.itinerary, store.catalog, sparing: plan.stops.first).all.isEmpty)
        // New terms swap a job for its re-posting: never counted as dropped.
        var cleared = plan
        cleared.itinerary = VoyageItinerary(origin: plan.origin)
        #expect(VoyageChoiceText.losses(plan, to: cleared.itinerary, store.catalog, work: false).all.isEmpty)
        let losingPlate = losing.dialog(store.catalog) {}
        #expect(losingPlate.actions.map(\.role) == [.destructive])
        let (_, losingScene) = plateScene({ losingPlate }, size: CGSize(width: 1_140, height: 780))
        let (losingWindow, losingHost) = window(losingScene, size: CGSize(width: 1_140, height: 780))
        defer { losingWindow.close() }
        try snapshot(losingHost, "stop-loses-1140x780")
        press(.enter, in: losingWindow)
        #expect(store.voyageDraft == plan, "Return never changes a stop")
        var other = plan
        try other.extend(earth)
        try #require(store.saveVoyage(other).wasAccepted)
        #expect(losing.apply(store) != nil && store.voyageDraft?.ports == other.ports, "Another window's edit is never overwritten")
    }
}

// MARK: - Cabin's boarding question while the window resizes

/// Another screen, such as Flight, over the dock in `CabinResizeTests`.
@MainActor @Observable
private final class CabinDeskCover {
    var on = false
}

/// The reported case: seed 31, a Pipit at Ceres under the captain's own
/// name. Jobs → cooling loop, six water to Vesta with four more loaded;
/// Cabin → Mars → Review flight asks about Nell Ward. Dragging the window
/// from 1,590 × 890 to the smallest 600 × 540 and on to a 1,920 × 1,080
/// desktop keeps that question, its booking, shift and terms. Escape
/// closes the plate onto the same booking; the next Escape or Back goes to
/// the routes. Nothing answers for the captain.
@MainActor @Suite(.serialized)
struct CabinResizeTests {
    private static let wide = CGSize(width: 1_590, height: 890)
    private static let smallest = CGSize(width: 600, height: 540)
    private static let desktop = CGSize(width: 1_920, height: 1_080)

    /// A window AppKit doesn't shrink to the test Mac's screen.
    private final class FreeWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// The dock as the game window lays it out: the automatic interface
    /// scale, the dialog host inside it, and one tree per captain. A cover
    /// hides the desk as ContentView's `coveredDesk` does.
    private struct Viewport: View {
        let store: GameStore
        let navigation: GameNavigation
        var cover = CabinDeskCover()
        let planned: (PlannerIntent) -> Void

        var body: some View {
            GeometryReader { window in
                let factor = InterfaceScale.automatic.factor(in: window.size)
                StationView(store: store, navigation: navigation, openPlanner: planned)
                    .opacity(cover.on ? 0 : 1)
                    .disabled(cover.on)
                    .allowsHitTesting(!cover.on)
                    .accessibilityHidden(cover.on)
                    .gameSurface(active: !cover.on)
                    .gameDialogHost()
                    .frame(width: window.size.width / factor, height: window.size.height / factor)
                    .scaleEffect(factor)
                    .frame(width: window.size.width, height: window.size.height)
            }
            .id(ObjectIdentifier(store))
        }
    }

    private func career() throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: nil, clock: StillClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        return store
    }

    /// Jobs → Gauge House's cooling loop, then four more water loaded.
    private func loaded() throws -> GameStore {
        let store = try career()
        let ship = try #require(store.state.player.activeShip)
        let job = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(job.best))) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        try #require(store.voyageDraft?.ports == [vesta])
        return store
    }

    // MARK: Window, keys and the accessibility tree

    private func open(_ store: GameStore, _ navigation: GameNavigation, size: CGSize, cover: CabinDeskCover = CabinDeskCover(),
                      planned: @escaping (PlannerIntent) -> Void) -> (NSWindow, NSHostingView<AnyView>) {
        let host = NSHostingView(rootView: root(store, navigation, cover: cover, planned: planned))
        let window = FreeWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                                backing: .buffered, defer: false)
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        resize(window, to: size)
        return (window, host)
    }

    private func root(_ store: GameStore, _ navigation: GameNavigation, cover: CabinDeskCover = CabinDeskCover(),
                      planned: @escaping (PlannerIntent) -> Void) -> AnyView {
        AnyView(Viewport(store: store, navigation: navigation, cover: cover, planned: planned)
            .environment(\.colorScheme, .dark))
    }

    private func settle(_ window: NSWindow) {
        for _ in 0..<6 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
    }

    private func resize(_ window: NSWindow, to size: CGSize) {
        window.setContentSize(size)
        settle(window)
        #expect(window.contentView?.bounds.size == size)
    }

    /// Builds SwiftUI's accessibility tree, as an assistive client does,
    /// for the length of `body`.
    private func assisted(_ body: () throws -> Void) rethrows {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        try body()
    }

    private func read(_ element: NSObject, _ getter: String) -> Any? {
        element.responds(to: NSSelectorFromString(getter)) ? element.value(forKey: getter) : nil
    }

    private func children(_ object: NSObject) -> [NSObject] {
        ((read(object, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }
    }

    /// Every element under `node` that matches, depth first.
    private func all(in node: NSObject, where match: (NSObject) -> Bool) -> [NSObject] {
        (match(node) ? [node] : []) + children(node).flatMap { all(in: $0, where: match) }
    }

    private func all(_ id: String, in host: NSView) -> [NSObject] {
        all(in: host) { read($0, "accessibilityIdentifier") as? String == id }
    }

    private func find(_ id: String, in host: NSView) -> NSObject? { all(id, in: host).first }

    /// Waits up to two seconds for SwiftUI to build the element.
    private func element(_ id: String, in host: NSView) -> NSObject? {
        var found = find(id, in: host)
        for _ in 0..<20 where found == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            found = find(id, in: host)
        }
        return found
    }

    /// What an element says: its label, or a static text's value.
    private func words(_ element: NSObject) -> String? {
        let said = [read(element, "accessibilityLabel"), read(element, "accessibilityValue")]
            .compactMap { $0 as? String }.first { !$0.isEmpty }
        return said
    }

    private func label(_ id: String, in host: NSView) -> String? {
        element(id, in: host).flatMap(words)
    }

    /// The Back key over a narrow booking.
    private func backKeys(in host: NSView) -> [NSObject] {
        all(in: host) { read($0, "accessibilityLabel") as? String == "Back to Routes" }
    }

    /// The routes list's rows, wherever they are.
    private func routeRows(in host: NSView) -> [NSObject] {
        all(in: host) { (read($0, "accessibilityIdentifier") as? String)?.hasPrefix("cabin.route.") == true }
    }

    /// Every word on the open plate, title first. Its keys may wrap to
    /// another row on a narrower plate, so the rest are sorted.
    private func plate(in host: NSView) -> [String] {
        guard let plate = element("cabin.prompt", in: host) else { return [] }
        let said = all(in: plate) { _ in true }.compactMap(words)
        return Array(said.prefix(1)) + said.dropFirst().sorted()
    }

    private func press(_ id: String, in window: NSWindow) throws {
        let host = try #require(window.contentView)
        let target = try #require(element(id, in: host), "No \(id) on screen")
        let selector = NSSelectorFromString("accessibilityPerformPress")
        try #require(target.responds(to: selector))
        typealias Action = @convention(c) (AnyObject, ObjectiveC.Selector) -> Bool
        _ = unsafeBitCast(target.method(for: selector), to: Action.self)(target, selector)
        settle(window)
    }

    private func current(_ event: NSEvent) -> NSEvent {
        NSApp.postEvent(event, atStart: true)
        return NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: event.type), until: Date(),
                               inMode: .default, dequeue: true) ?? event
    }

    /// A real click at the element's center, so whatever is on top there
    /// takes it.
    private func click(_ target: NSObject, in window: NSWindow) throws {
        let frame = try #require(read(target, "accessibilityFrame") as? CGRect)
        let location = window.convertPoint(fromScreen: CGPoint(x: frame.midX, y: frame.midY))
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                              clickCount: 1, pressure: 1) {
                window.sendEvent(current(event))
            }
        }
        settle(window)
    }

    private enum Key { case escape, enter }

    private func press(_ key: Key, in window: NSWindow) {
        let (characters, code): (String, UInt16) = key == .escape ? ("\u{1b}", 53) : ("\r", 36)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { continue }
            let now = current(event)
            if type == .keyUp || !window.performKeyEquivalent(with: now) { window.sendEvent(now) }
        }
        settle(window)
    }

    /// The narrow desk shows one booking and nothing of the list beneath it.
    private func expectBooking(in host: NSView, _ note: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(all("cabin.review", in: host).count == 1, note, sourceLocation: sourceLocation)
        #expect(backKeys(in: host).count == 1, note, sourceLocation: sourceLocation)
        let rows = routeRows(in: host)
        #expect(rows.isEmpty, note, sourceLocation: sourceLocation)
    }

    /// The narrow desk shows the routes and no booking.
    private func expectRoutes(in host: NSView, _ note: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(element("cabin.route." + mars.rawValue, in: host) != nil, note, sourceLocation: sourceLocation)
        #expect(find("cabin.review", in: host) == nil && backKeys(in: host).isEmpty, note, sourceLocation: sourceLocation)
    }

    // MARK: The reported case

    /// Mars chosen, on either shift: the plate, its parties, shift and
    /// terms survive 1,590 → 600 → 1,920 → 600. Escape closes it onto the
    /// same booking, which asks the same question again; Return then asks
    /// Flight for exactly that booking, once, and changes nothing itself.
    @Test(arguments: [false, true])
    func nellsQuestionKeepsItsBookingThroughEveryResize(nextShift: Bool) throws {
        let store = try loaded()
        let plan = store.voyageDraft
        let before = store.state
        let navigation = GameNavigation()
        navigation.tab = .cabin
        var planned: [PlannerIntent] = []
        try assisted {
            let (window, host) = open(store, navigation, size: Self.wide) { planned.append($0) }
            defer { window.close() }
            try #require(navigation.tab == .cabin, "The Pipit carries passengers")
            try press("cabin.route." + mars.rawValue, in: window)
            if nextShift { try press("cabin.next", in: window) }
            try press("cabin.review", in: window)
            try #require(element("cabin.prompt", in: host) != nil, "The gate's suggestion asks first")
            let asked = plate(in: host)
            let title = try #require(asked.first)
            if !nextShift { #expect(title == "Add Nell Ward for Mars?") }
            #expect(title.hasSuffix("for Mars?"))
            #expect(asked.contains { $0.contains(nextShift ? "Boards at the next shift" : "Boards when you depart") },
                    "The shift's terms: \(asked)")

            for size in [Self.smallest, Self.desktop, Self.smallest] {
                resize(window, to: size)
                #expect(all("cabin.prompt", in: host).count == 1, "One question at \(size)")
                #expect(plate(in: host) == asked, "The same parties, shift and terms at \(size)")
            }
            #expect(planned.isEmpty && store.state == before && store.voyageDraft == plan, "Resizing answers nothing")

            press(.escape, in: window)
            #expect(find("cabin.prompt", in: host) == nil, "Escape closed the plate")
            expectBooking(in: host, "Onto the same booking")
            #expect(label("cabin.planState", in: host) == "Suggested", "The gate's suggestion, still untouched")
            #expect(planned.isEmpty && store.state == before && store.voyageDraft == plan)

            // The booking beneath kept its parties and shift: it asks the same.
            try press("cabin.review", in: window)
            #expect(plate(in: host) == asked)
            press(.enter, in: window)
            #expect(find("cabin.prompt", in: host) == nil)
            try #require(planned.count == 1, "Return asked Flight once")
            #expect(planned[0].destination == mars, "To the route it asked about")
            #expect(planned[0].cabin.map { BoardingDecision.title($0, to: "Mars") } == title, "For the parties it showed")
            #expect((planned[0].boardingTime != nil) == nextShift, "For the shift it showed")
            #expect(store.state == before && store.voyageDraft == plan, "Answering only asked for a plan")

            press(.escape, in: window)
            expectRoutes(in: host, "The next Escape returns to the routes")
            #expect(planned.count == 1)
        }
    }

    /// Nothing chosen: a wide desk shows the top route, and a narrow one
    /// the list. A question asked from the top route keeps that booking on
    /// the narrow desk, with the plan's live terms. Closed there, the
    /// booking stays open as if chosen, through any resize, until Back.
    /// Closed on a wide desk, the narrow desk is the list again.
    @Test func theDefaultRouteKeepsItsQuestionOnTheNarrowDesk() throws {
        let store = try loaded()
        let navigation = GameNavigation()
        navigation.tab = .cabin
        var planned: [PlannerIntent] = []
        try assisted {
            let (window, host) = open(store, navigation, size: Self.wide) { planned.append($0) }
            defer { window.close() }
            try #require(element("cabin.review", in: host) != nil, "The wide desk shows the top route")
            #expect(all("cabin.review", in: host).count == 1 && backKeys(in: host).isEmpty, "One booking, no Back key")
            resize(window, to: Self.smallest)
            expectRoutes(in: host, "Nothing chosen or asked: the narrow desk shows the routes")
            resize(window, to: Self.wide)

            try press("cabin.review", in: window)
            try #require(element("cabin.prompt", in: host) != nil)
            let asked = plate(in: host)
            let impact = label("cabin.prompt.impact", in: host)
            for size in [Self.smallest, Self.desktop, Self.smallest] {
                resize(window, to: size)
                #expect(plate(in: host) == asked, "The same question at \(size)")
            }

            // Another window clears the plan: the open plate shows what Add does now.
            try #require(store.clearVoyage().wasAccepted)
            settle(window)
            let before = store.state
            #expect(find("cabin.prompt", in: host) != nil, "The question stays open")
            let live = label("cabin.prompt.impact", in: host)
            #expect(live != impact && live?.hasPrefix("Starts a plan") == true, "\(live ?? "nil")")
            for size in [Self.desktop, Self.smallest] {
                resize(window, to: size)
                #expect(label("cabin.prompt.impact", in: host) == live, "The live terms at \(size)")
            }

            try press("cabin.prompt.cancel", in: window)
            #expect(find("cabin.prompt", in: host) == nil && planned.isEmpty)
            expectBooking(in: host, "Cancel left the booking that asked on the narrow desk")
            resize(window, to: Self.desktop)
            resize(window, to: Self.smallest)
            expectBooking(in: host, "It stays through a wider window, until Back")
            // A real click: nothing hidden on the narrow desk takes it.
            try click(try #require(element("cabin.review", in: host)), in: window)
            #expect(plate(in: host).first == asked.first, "The same booking asks again")
            press(.escape, in: window)
            #expect(find("cabin.prompt", in: host) == nil)
            expectBooking(in: host, "Escape closed onto the booking, not past it")
            try click(try #require(backKeys(in: host).first), in: window)
            expectRoutes(in: host, "Back goes to the routes")
            #expect(planned.isEmpty && store.state == before && store.voyageDraft == nil, "Nothing was answered")

            // Asked and closed on a wide desk: narrow is the list again.
            resize(window, to: Self.wide)
            try press("cabin.review", in: window)
            try #require(element("cabin.prompt", in: host) != nil)
            press(.escape, in: window)
            #expect(find("cabin.prompt", in: host) == nil)
            resize(window, to: Self.smallest)
            expectRoutes(in: host, "Nothing under review")
        }
    }

    /// The station's Flight key asks the same question from outside the
    /// booking. The booking it covers, here on the next shift, stays put
    /// through every resize, and the narrow desk closes onto it.
    @Test func theFlightKeysQuestionKeepsTheBookingItCovers() throws {
        let store = try loaded()
        let plan = store.voyageDraft
        let before = store.state
        let navigation = GameNavigation()
        navigation.tab = .cabin
        var planned: [PlannerIntent] = []
        try assisted {
            let (window, host) = open(store, navigation, size: Self.wide) { planned.append($0) }
            defer { window.close() }
            try press("cabin.next", in: window)
            try press("dock.plan", in: window)
            try #require(element("cabin.prompt", in: host) != nil, "The Flight key asks about the suggestion")
            let asked = plate(in: host)
            #expect(asked.contains { $0.contains("Boards at the next shift") }, "\(asked)")
            for size in [Self.smallest, Self.desktop, Self.smallest] {
                resize(window, to: size)
                #expect(plate(in: host) == asked, "The same question at \(size)")
            }
            press(.escape, in: window)
            #expect(find("cabin.prompt", in: host) == nil)
            expectBooking(in: host, "Escape closed onto the booking it covered")
            #expect(label("cabin.planState", in: host) == "Suggested")
            // The booking kept its shift: Review flight asks the same question.
            try press("cabin.review", in: window)
            #expect(plate(in: host) == asked)
            press(.enter, in: window)
            try #require(planned.count == 1)
            #expect(planned[0].boardingTime != nil, "For the next shift it showed")
            #expect(planned[0].cabin.map { BoardingDecision.title($0, to: store.catalog.portName(planned[0].destination ?? ceres)) }
                        == asked.first)
            #expect(store.state == before && store.voyageDraft == plan, "Answering only asked for a plan")
        }
    }

    /// A screen such as Flight covering the desk is a trip away, not a
    /// question: the desk comes back as a resize would have left it. A
    /// question open when the cover arrives goes with it.
    @Test func aCoveredDeskReturnsAsItWas() throws {
        let store = try loaded()
        let navigation = GameNavigation()
        navigation.tab = .cabin
        let cover = CabinDeskCover()
        var planned: [PlannerIntent] = []
        try assisted {
            let (window, host) = open(store, navigation, size: Self.wide, cover: cover) { planned.append($0) }
            defer { window.close() }
            try #require(element("cabin.review", in: host) != nil)

            // Covered on a wide desk, resized, uncovered: nothing was chosen.
            cover.on = true
            settle(window)
            resize(window, to: Self.smallest)
            cover.on = false
            settle(window)
            expectRoutes(in: host, "Back from another screen, the narrow desk shows the routes")

            // Asked on a wide desk and narrowed, then covered: the question
            // is withdrawn and the desk is not left on the booking.
            resize(window, to: Self.wide)
            try press("cabin.review", in: window)
            try #require(element("cabin.prompt", in: host) != nil)
            resize(window, to: Self.smallest)
            #expect(find("cabin.prompt", in: host) != nil)
            cover.on = true
            settle(window)
            cover.on = false
            settle(window)
            expectRoutes(in: host, "The routes, as a resize leaves them")
            #expect(find("cabin.prompt", in: host) == nil, "The covered question went with the cover")
            #expect(planned.isEmpty)
        }
    }

    /// Choosing another route, or another tab, is the captain's own move:
    /// the next question is for that route, and a question never outlives
    /// its captain.
    @Test func aNewRouteTabOrCaptainStartsAfresh() throws {
        let store = try loaded()
        let navigation = GameNavigation()
        navigation.tab = .cabin
        var planned: [PlannerIntent] = []
        try assisted {
            let (window, host) = open(store, navigation, size: Self.wide) { planned.append($0) }
            defer { window.close() }
            try press("cabin.route." + mars.rawValue, in: window)
            try press("cabin.review", in: window)
            try #require(plate(in: host).first?.hasSuffix("for Mars?") == true)
            press(.escape, in: window)

            try press("cabin.route." + vesta.rawValue, in: window)
            try press("cabin.review", in: window)
            let vestaQuestion = plate(in: host)
            #expect(vestaQuestion.first?.hasSuffix("for Vesta?") == true, "\(vestaQuestion)")
            resize(window, to: Self.smallest)
            #expect(plate(in: host) == vestaQuestion)
            press(.escape, in: window)
            expectBooking(in: host, "Vesta's booking")

            navigation.tab = .market
            settle(window)
            navigation.tab = .cabin
            settle(window)
            expectRoutes(in: host, "Back on Cabin, the narrow desk shows the routes")

            // A question open when another captain takes the window goes with
            // its captain. The viewport is keyed by its store, as the app keys
            // each captain's window (SpaceTraderApp's ContentView `.id`).
            try press("cabin.route." + mars.rawValue, in: window)
            try press("cabin.review", in: window)
            try #require(element("cabin.prompt", in: host) != nil)
            let other = try career()
            let fresh = GameNavigation()
            fresh.tab = .cabin
            host.rootView = root(other, fresh) { planned.append($0) }
            settle(window)
            expectRoutes(in: host, "The new captain's narrow desk shows the routes")
            #expect(find("cabin.prompt", in: host) == nil, "No question carries over to the new captain")
            #expect(planned.isEmpty)
        }
    }

    // MARK: Escape on the next question

    private static let start = CGSize(width: 1_610, height: 996)
    private static let large = CGSize(width: 2_140, height: 1_230)

    /// Escape on a plate that has been up longer than a press takes to read.
    private func escapeCloses(_ host: NSView, in window: NSWindow, _ note: Comment,
                              sourceLocation: SourceLocation = #_sourceLocation) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        press(.escape, in: window)
        #expect(find("cabin.prompt", in: host) == nil, note, sourceLocation: sourceLocation)
    }

    /// The reported repeat: seed 31 at Ceres, nothing chosen, so a wide
    /// desk shows the top route. Asked there, resized and closed with
    /// Escape on the narrow desk, the booking stays with its Back key.
    /// Widened and asked again, Escape closes the new question; back on a
    /// narrow desk Escape goes on to the routes.
    @Test func escapeClosesTheQuestionAskedAfterANarrowEscape() throws {
        let store = try career()
        let before = store.state
        let navigation = GameNavigation()
        navigation.tab = .cabin
        var planned: [PlannerIntent] = []
        try assisted {
            let (window, host) = open(store, navigation, size: Self.start) { planned.append($0) }
            defer { window.close() }
            try #require(element("cabin.review", in: host) != nil, "The wide desk shows the top route")
            try press("cabin.review", in: window)
            try #require(element("cabin.prompt", in: host) != nil)
            let asked = plate(in: host)
            for size in [Self.smallest, Self.large, Self.smallest] { resize(window, to: size) }
            escapeCloses(host, in: window, "Escape closed the first question")
            expectBooking(in: host, "Onto the booking that asked")

            resize(window, to: Self.wide)
            #expect(backKeys(in: host).isEmpty, "No Back key on a wide desk")
            try press("cabin.review", in: window)
            try #require(element("cabin.prompt", in: host) != nil)
            #expect(plate(in: host) == asked, "The same booking asks the same")
            escapeCloses(host, in: window, "Escape closed the question asked after a narrow Escape")
            #expect(all("cabin.review", in: host).count == 1, "One booking under it")

            // Asked once more on the wide desk, and on the narrow one.
            try press("cabin.review", in: window)
            escapeCloses(host, in: window, "Escape closes every later question, wide")
            resize(window, to: Self.smallest)
            expectBooking(in: host, "Still the booking that asked")
            try press("cabin.review", in: window)
            escapeCloses(host, in: window, "Escape closes every later question, narrow")
            expectBooking(in: host, "Still the booking that asked")
            press(.escape, in: window)
            expectRoutes(in: host, "The next Escape is Back to Routes, once")
            #expect(planned.isEmpty && store.state == before, "Nothing was answered")
        }
    }

    /// Closed with Escape on a narrow desk, then Back to Routes by a click
    /// or by Escape: widened, the top route's next question still closes on
    /// Escape, and the narrow list beneath it is left as it was. After a
    /// click, the last key pressed was the narrow plate's Escape.
    @Test(arguments: [false, true])
    func escapeClosesTheQuestionAskedAfterNarrowBack(clickBack: Bool) throws {
        let store = try career()
        let before = store.state
        let navigation = GameNavigation()
        navigation.tab = .cabin
        var planned: [PlannerIntent] = []
        try assisted {
            let (window, host) = open(store, navigation, size: Self.start) { planned.append($0) }
            defer { window.close() }
            try press("cabin.review", in: window)
            try #require(element("cabin.prompt", in: host) != nil)
            resize(window, to: Self.smallest)
            escapeCloses(host, in: window, "Escape closed the first question")
            expectBooking(in: host, "Onto the booking that asked")
            if clickBack {
                try click(try #require(backKeys(in: host).first), in: window)
            } else {
                press(.escape, in: window)
            }
            expectRoutes(in: host, "Back to the routes")

            resize(window, to: Self.wide)
            try press("cabin.review", in: window)
            try #require(element("cabin.prompt", in: host) != nil)
            escapeCloses(host, in: window, "Escape closed the question asked after Back")
            #expect(all("cabin.review", in: host).count == 1)
            try press("cabin.review", in: window)
            escapeCloses(host, in: window, "And the one after it")
            resize(window, to: Self.smallest)
            expectRoutes(in: host, "Closed on a wide desk: the narrow desk is the list")
            #expect(planned.isEmpty && store.state == before, "Nothing was answered")
        }
    }
}

// MARK: - Flight's plan questions while the window resizes

/// The reported case: seed 31, a paused Pipit at Ceres with Nell Ward for
/// Mars and Quiet Works' water job for Vesta, signed only at departure.
/// Flight's Clear asks first. Dragging the window across the 820-point
/// threshold, from 1,470 × 940 to the smallest 600 × 540, a 1,950 × 1,100
/// desktop and back to 1,140 × 780, keeps that one question on the plate,
/// and the chart and controls beneath it, until the captain answers.
/// Nothing answers for the captain. A signed lot's release, asked at the
/// Mars layover, stays the same way.
@MainActor @Suite(.serialized)
struct FlightResizeTests {
    private static let opened = CGSize(width: 1_470, height: 940)
    private static let smallest = CGSize(width: 600, height: 540)
    private static let desktop = CGSize(width: 1_950, height: 1_100)
    private static let regular = CGSize(width: 1_140, height: 780)
    private static let sizes = [smallest, desktop, regular]

    /// A window AppKit doesn't shrink to the test Mac's screen.
    private final class FreeWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// Flight as the game window lays it out: the automatic interface
    /// scale with the dialog host inside it.
    private struct Viewport: View {
        let store: GameStore
        let navigation: GameNavigation

        var body: some View {
            GeometryReader { window in
                let factor = InterfaceScale.automatic.factor(in: window.size)
                TransferPlannerView(store: store, navigation: navigation, returnTo: "Jobs") {}
                    .gameDialogHost()
                    .frame(width: window.size.width / factor, height: window.size.height / factor)
                    .scaleEffect(factor)
                    .frame(width: window.size.width, height: window.size.height)
            }
            .environment(\.colorScheme, .dark)
        }
    }

    private func career(_ repository: SavedCareer) throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: repository, clock: StillClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        if store.needsLicense {
            var license = try #require(store.catalog.registry?.draft())
            license.origin = .ownName
            try #require(store.send(.signLicense(license)).wasAccepted)
        }
        return store
    }

    private func pause(_ store: GameStore) throws {
        if !store.state.isPaused { try #require(store.send(.setPaused(true)).wasAccepted) }
    }

    /// Jobs → Quiet Works' water for Vesta, four more water bought, then
    /// Nell Ward for Mars stopping there first. Nothing is signed yet.
    private func gatePlan(_ repository: SavedCareer) throws -> GameStore {
        let store = try career(repository)
        let ship = try #require(store.state.player.activeShip)
        let job = try #require(store.forecasts.jobs.first { $0.offer.id.hasPrefix("board:quiet.coolant") })
        #expect(store.proposeVoyage(PlannerIntent(try #require(job.best))) == nil)
        try #require(store.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship)).wasAccepted)
        let gate = try #require(store.state.passengerOffers(catalog: store.catalog).first { $0.id == mars })
        let nell = try #require(gate.parties.first { $0.lead.name == "Nell Ward" })
        var request = PlannerIntent(destination: mars)
        let cabin: CabinReservation = try #require(gate.reserving([nell.id]))
        request.cabin = cabin
        let choice = try #require(store.proposeVoyage(request))
        #expect(store.resolveVoyage(choice, .stopFirst) == .done)
        try #require(store.voyageDraft?.ports == [mars, vesta])
        try #require(store.state.consignments.isEmpty, "The water job signs at departure")
        try pause(store)
        return store
    }

    // MARK: Window, keys and the accessibility tree

    private func open(_ store: GameStore, size: CGSize) -> (NSWindow, NSView) {
        let navigation = GameNavigation()
        navigation.reconcile(NavigationContext(store))
        return openView(Viewport(store: store, navigation: navigation), size: size)
    }

    private func openView(_ view: some View, size: CGSize) -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: view)
        let window = FreeWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                                backing: .buffered, defer: false)
        // No open or close animation: while the screen is locked each one stalls and strands a thread.
        window.animationBehavior = .none
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        resize(window, to: size)
        return (window, host)
    }

    private func settle(_ window: NSWindow) {
        for _ in 0..<6 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        }
    }

    private func resize(_ window: NSWindow, to size: CGSize) {
        window.setContentSize(size)
        settle(window)
        #expect(window.contentView?.bounds.size == size)
    }

    /// Builds SwiftUI's accessibility tree, as an assistive client does,
    /// for the length of `body`.
    private func assisted(_ body: () throws -> Void) rethrows {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        try body()
    }

    private func read(_ element: NSObject, _ getter: String) -> Any? {
        element.responds(to: NSSelectorFromString(getter)) ? element.value(forKey: getter) : nil
    }

    private func all(in node: NSObject, where match: (NSObject) -> Bool) -> [NSObject] {
        let children = ((read(node, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }
        return (match(node) ? [node] : []) + children.flatMap { all(in: $0, where: match) }
    }

    private func all(_ id: String, in host: NSView) -> [NSObject] {
        all(in: host) { read($0, "accessibilityIdentifier") as? String == id }
    }

    private func find(_ id: String, in host: NSView) -> NSObject? { all(id, in: host).first }

    /// Waits up to two seconds for SwiftUI to build the element.
    private func element(_ id: String, in host: NSView) -> NSObject? {
        var found = find(id, in: host)
        for _ in 0..<20 where found == nil {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            found = find(id, in: host)
        }
        return found
    }

    /// Every word on the open plate, title first. Its keys may wrap to
    /// another row on a narrower plate, so the rest are sorted.
    private func plate(_ id: String, in host: NSView) -> [String] {
        guard let plate = element(id, in: host) else { return [] }
        let said = all(in: plate) { _ in true }.compactMap { node in
            [read(node, "accessibilityLabel"), read(node, "accessibilityValue")]
                .compactMap { $0 as? String }.first { !$0.isEmpty }
        }
        return Array(said.prefix(1)) + said.dropFirst().sorted()
    }

    private func press(_ id: String, in window: NSWindow) throws {
        let host = try #require(window.contentView)
        let target = try #require(element(id, in: host), "No \(id) on screen")
        let selector = NSSelectorFromString("accessibilityPerformPress")
        try #require(target.responds(to: selector))
        typealias Action = @convention(c) (AnyObject, ObjectiveC.Selector) -> Bool
        _ = unsafeBitCast(target.method(for: selector), to: Action.self)(target, selector)
        settle(window)
    }

    private func escape(in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                               charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
            else { continue }
            NSApp.postEvent(event, atStart: true)
            let now = NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: type), until: Date(),
                                      inMode: .default, dequeue: true) ?? event
            if type == .keyUp || !window.performKeyEquivalent(with: now) { window.sendEvent(now) }
        }
        settle(window)
    }

    /// One chart and one set of controls on screen, and no question open:
    /// the controls (`panel`) beside the chart's Back key on a wide deck,
    /// beneath it on a narrow one.
    private func expectDeck(in host: NSView, wide: Bool, panel: String = "plan.route", _ note: Comment,
                            sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(find("plan.confirm.plate", in: host) == nil && find("flight.release.plate", in: host) == nil,
                note, sourceLocation: sourceLocation)
        let backs = all("flight.back", in: host), panels = all(panel, in: host)
        #expect(backs.count == 1 && panels.count == 1, note, sourceLocation: sourceLocation)
        guard let back = backs.first.flatMap({ read($0, "accessibilityFrame") as? CGRect }),
              let controls = panels.first.flatMap({ read($0, "accessibilityFrame") as? CGRect }) else { return }
        // Screen coordinates: y grows upward.
        if wide {
            #expect(controls.minX >= back.maxX, "Beside the chart: \(note)", sourceLocation: sourceLocation)
        } else {
            #expect(controls.maxY <= back.minY, "Beneath the chart: \(note)", sourceLocation: sourceLocation)
        }
    }

    // MARK: Clear

    /// Clear asks at 1,470 × 940. The same one question, with the work it
    /// names, stays through 600 → 1,950 → 1,140. Escape keeps the plan and
    /// the save; asked again on the smallest window and widened, Clear plan
    /// clears exactly the plan it showed.
    @Test func clearsQuestionStaysThroughEveryResize() throws {
        let repository = SavedCareer()
        let store = try gatePlan(repository)
        let plan = store.voyageDraft
        let before = store.state
        let saved = repository.saved
        try assisted {
            let (window, host) = open(store, size: Self.opened)
            defer { window.close() }
            expectDeck(in: host, wide: true, "Flight at 1,470 × 940")
            try press("plan.clear", in: window)
            try #require(element("plan.confirm.plate", in: host) != nil, "Clear asks first")
            let asked = plate("plan.confirm.plate", in: host)
            #expect(asked.first == "Clear the whole plan?")

            for size in Self.sizes {
                resize(window, to: size)
                #expect(all("plan.confirm.plate", in: host).count == 1, "One question at \(size)")
                #expect(all("plan.confirm", in: host).count == 1, "One Clear plan key at \(size)")
                #expect(plate("plan.confirm.plate", in: host) == asked, "The same question at \(size)")
            }
            #expect(store.state == before && store.voyageDraft == plan && repository.saved == saved, "Resizing answers nothing")

            escape(in: window)
            #expect(find("plan.confirm.plate", in: host) == nil && find("plan.confirm", in: host) == nil, "Escape closed the plate")
            expectDeck(in: host, wide: true, "Onto the same Flight deck")
            #expect(store.state == before && store.voyageDraft == plan && repository.saved == saved, "Escape kept the plan and the save")

            // Asked on the smallest window, answered on a wide one.
            resize(window, to: Self.smallest)
            expectDeck(in: host, wide: false, "The narrow deck")
            try press("plan.clear", in: window)
            #expect(plate("plan.confirm.plate", in: host) == asked, "The same question on the narrow deck")
            resize(window, to: Self.regular)
            try press("plan.confirm.cancel", in: window)
            #expect(find("plan.confirm.plate", in: host) == nil)
            #expect(store.state == before && store.voyageDraft == plan && repository.saved == saved, "Keep the plan kept it")

            try press("plan.clear", in: window)
            resize(window, to: Self.smallest)
            resize(window, to: Self.desktop)
            #expect(plate("plan.confirm.plate", in: host) == asked)
            try press("plan.confirm", in: window)
            #expect(find("plan.confirm.plate", in: host) == nil && find("plan.confirm", in: host) == nil, "No key left to press again")
            #expect(store.voyageDraft == nil, "Clear plan cleared the plan it showed")
            #expect(store.state.consignments.isEmpty && store.state.player.boardedShip?.cargo == before.player.boardedShip?.cargo,
                    "Cargo aboard stays aboard; nothing was signed")
            #expect(repository.saved != saved, "The cleared plan was saved")
        }
    }

    // MARK: Signed freight

    /// At the Mars layover the six water are signed for Vesta. With the
    /// plan cleared, Release at berth asks first; the question stays
    /// through every resize, Keep it signed keeps it, and Release without
    /// payment, asked narrow and answered wide, releases only that lot.
    @Test func releasesQuestionStaysThroughEveryResize() throws {
        let repository = SavedCareer()
        let store = try gatePlan(repository)
        // Orders depart on a running clock; the layover is paused again.
        try #require(store.send(.setPaused(false)).wasAccepted)
        try #require(store.approvePlan(try store.planAuthorization(.approve(legs: 1)).get()).wasAccepted)
        let flight = try #require(store.state.activeJourney)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        try #require(store.state.player.currentStation == mars)
        try pause(store)
        try #require(store.clearVoyage().wasAccepted)
        try #require(store.state.consignments.count == 1, "The water signed at Ceres")
        let lot = store.state.consignments[0]
        let before = store.state
        let saved = repository.saved
        let release = "flight.release.\(lot.id.rawValue)"
        try assisted {
            let (window, host) = open(store, size: Self.opened)
            defer { window.close() }
            try press(release, in: window)
            try #require(element("flight.release.plate", in: host) != nil, "Release asks first")
            let asked = plate("flight.release.plate", in: host)
            #expect(asked.first == "Release \(lot.offer.lane.name)?")

            for size in Self.sizes {
                resize(window, to: size)
                #expect(all("flight.release.plate", in: host).count == 1, "One question at \(size)")
                #expect(all("flight.release.confirm", in: host).count == 1, "One Release key at \(size)")
                #expect(plate("flight.release.plate", in: host) == asked, "The same lot and terms at \(size)")
            }
            #expect(store.state == before && repository.saved == saved, "Resizing answers nothing")

            escape(in: window)
            #expect(find("flight.release.plate", in: host) == nil && find("flight.release.confirm", in: host) == nil)
            #expect(store.state == before && repository.saved == saved, "Escape kept it signed")
            expectDeck(in: host, wide: true, panel: "flight.owed", "Onto the same Flight deck")

            resize(window, to: Self.smallest)
            expectDeck(in: host, wide: false, panel: "flight.owed", "The narrow deck")
            try press(release, in: window)
            resize(window, to: Self.desktop)
            #expect(plate("flight.release.plate", in: host) == asked)
            try press("flight.release.keep", in: window)
            #expect(find("flight.release.plate", in: host) == nil)
            #expect(store.state == before && repository.saved == saved, "Keep it signed kept it")

            try press(release, in: window)
            resize(window, to: Self.smallest)
            resize(window, to: Self.regular)
            #expect(plate("flight.release.plate", in: host) == asked)
            try press("flight.release.confirm", in: window)
            #expect(find("flight.release.plate", in: host) == nil && find("flight.release.confirm", in: host) == nil)
            #expect(store.state.consignments.isEmpty, "Only the lot shown was released")
            #expect(store.state.player.boardedShip?.cargo == before.player.boardedShip?.cargo, "The water stays aboard")
            #expect(store.voyageDraft == nil, "No plan was made")
            #expect(repository.saved != saved, "The release was saved")
        }
    }
}

extension FlightResizeTests {
    @Test func twoBuyerPreview() async throws {
        var scenario = GameContent.newCareer
        scenario.initialState = try career(SavedCareer()).state
        let ship = try #require(scenario.initialState.player.activeShip)
        let model = try #require(scenario.catalog.hulls[ShipHullID(rawValue: "hull.mule")])
        scenario.initialState.player.ownedShips[ship] = model.stockShip(id: ship, serial: 1)
        scenario.initialState.board = .posted(for: scenario.initialState, catalog: scenario.catalog)
        let store = GameStore(scenario: scenario, repository: nil, clock: StillClock(), uptime: { 0 })
        let navigation = GameNavigation()
        let layout = StationLayout(size: Self.smallest, sizeClass: .compact, folded: false, largeText: false)
        let berth = Dock(store: store, station: try #require(store.catalog.stations[ceres]),
                         ship: try #require(store.state.player.boardedShip), layout: layout,
                         assistance: nil, show: { _ in }, service: { _ in }, reviewJob: { _ in }, trade: { _ in },
                         plan: { request in
                             #expect(request.isEmpty)
                             navigation.plan(choice: store.proposeVoyage(request))
                         }, feedback: { _ in })
        let before = store.state
        let job = try #require(store.forecasts.jobs.first { $0.offer.lane.id.rawValue == "quiet.coolant" })
        let plan = try #require(store.state.twoBuyerPlan(for: job.offer, catalog: store.catalog, planner: store.transferPlanner))
        let terms = NSHostingView(rootView: BuyerTerms(plan: plan, catalog: store.catalog).font(.callout).frame(width: 278))
        #expect(terms.fittingSize.width == 278 && terms.fittingSize.height > 100)
        #expect(Set(plan.drops.map(\.offer.commodity)).count == 2)
        let jobs = FreightJobsView(dock: berth, selected: .constant(job.id))
        let (window, host) = openView(jobs, size: Self.smallest)
        defer { window.close() }
        try assisted { try press("job.pair.find", in: window) }
        // Let the main actor publish the background search before reading the tree.
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(100))
            var ready = false
            assisted { ready = find("job.pair.adopt", in: host) != nil }
            if ready { break }
        }
        try assisted {
            let visible = all(in: host) { _ in true }.compactMap { read($0, "accessibilityLabel") as? String }
            try #require(find("job.pair.adopt", in: host) != nil, "Visible Jobs controls: \(visible)")
            #expect(store.state == before)
            try press("job.pair.adopt", in: window)
        }
        #expect(navigation.surface == .planner && navigation.choice == nil)
        let saved = try #require(store.voyageDraft)
        #expect(saved.itinerary == plan.itinerary && saved.firstLegJobs == plan.drops.map(\.offer))
        #expect(store.state.player == before.player && store.state.orders == before.orders)
        #expect(store.state.board == before.board && store.state.activeJourney == nil)
        #expect(store.voyageReview()?.quote.legs.count == 2)
        #expect(store.editVoyage(from: saved) { try $0.updateFirst { $0.fuelReserve = 1 } }.wasAccepted)
        let edited = store.state
        #expect(BuyerComparison.adopt(plan, dock: berth) != nil)
        #expect(store.state == edited)
    }
}
