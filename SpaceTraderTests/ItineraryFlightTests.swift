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
