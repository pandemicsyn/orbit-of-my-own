import Foundation
import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics
import SwiftUI
import Testing
@testable import SpaceTrader

@MainActor
struct PortGuideTests {
    private let scenario = GameContent.newCareer
    private let machinery = CommodityID(rawValue: "commodity.machinery")
    private let source = UUID()

    private func game(_ guide: PortGuide = PortGuide(), repository: JSONSaveRepository? = nil) -> GameStore {
        GameStore(scenario: scenario, repository: repository, clock: SystemUnixWallClock(),
                  guide: guide, gameSecondsPerRealSecond: 0)
    }

    private func sign(_ store: GameStore, as origin: CaptainOrigin = .ownName) throws {
        let registry = try #require(store.catalog.registry)
        var license = registry.draft()
        license.origin = origin
        if origin == .offWatch { license.home = registry.earth }
        try #require(store.send(.signLicense(license)).wasAccepted)
    }

    private func opening(_ store: GameStore) throws -> PortHint {
        let vessel = try #require(store.state.player.boardedShip)
        let port = try #require(store.state.player.currentStation.flatMap { store.catalog.stations[$0] })
        let layout = StationLayout(size: CGSize(width: 1140, height: 704), sizeClass: .regular,
                                   folded: false, largeText: false)
        let dock = Dock(store: store, station: port, ship: vessel, layout: layout,
                        assistance: nil, show: { _ in }, service: { _ in }, reviewJob: { _ in },
                        trade: { _ in }, plan: { _ in }, feedback: { _ in })
        return try #require(OpeningDispatch(dock: dock).hint)
    }

    @Test func onlyANewSignatureStartsTheGuideAndExistingCaptainsCanOptIn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = JSONSaveRepository(fileURL: folder.appendingPathComponent("captain.json"))
        let fresh = game(repository: repository)
        var draft = try #require(fresh.catalog.registry?.draft())
        #expect(fresh.guide.offerOnSigning && !fresh.guide.enabled)
        #expect(fresh.preview(.signLicense(draft)).result.wasAccepted)
        draft.name = ""
        #expect(!fresh.send(.signLicense(draft)).wasAccepted)
        #expect(!fresh.guide.enabled)
        try sign(fresh)
        #expect(fresh.guide.enabled)
        let saved = try Data(contentsOf: repository.fileURL)
        fresh.guide.offer(.spare, from: source, automatic: .dispatch)
        #expect(fresh.guide.showing(.spare, from: source))
        fresh.guide.setEnabled(false)
        #expect(try Data(contentsOf: repository.fileURL) == saved)

        let existing = game(repository: repository)
        #expect(!existing.needsLicense && !existing.guide.enabled)
        existing.guide.offer(.route, from: source)
        #expect(existing.guide.current == nil)
        existing.guide.restart()
        existing.guide.offer(.route, from: source)
        #expect(existing.guide.current == .route)
        #expect(existing.state == fresh.state)
    }

    @Test func dismissalSkipAndRestartSurviveRelaunchAndWindowsShareOneChannel() throws {
        let suite = "PortGuideTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = PortGuide(defaults: defaults)
        let window = UUID()
        first.setEnabled(false)
        let optedOut = game(PortGuide(defaults: defaults))
        try sign(optedOut)
        #expect(!optedOut.guide.enabled && !optedOut.guide.offerOnSigning)
        first.restart()
        first.offer(.load, from: source, automatic: .dispatch)
        first.offer(.load, from: window, automatic: .dispatch)
        #expect(first.showing(.load, from: source))
        first.offer(.reserve, from: window)
        first.dismiss(from: source)
        #expect(first.showing(.reserve, from: window))
        first.dismiss(from: window)
        #expect(first.current == nil)

        let restored = PortGuide(defaults: defaults)
        #expect(restored.enabled)
        // Both the ignored and explicitly dismissed hint have been delivered.
        for topic in [GuideTopic.load, .reserve] {
            restored.offer(topic, from: source)
            #expect(restored.current == nil)
        }
        restored.offer(.refit, from: source)
        #expect(restored.current == .refit)
        restored.setEnabled(false)
        #expect(restored.current == nil)
        let skipped = PortGuide(defaults: defaults)
        skipped.offer(.limit, from: source)
        #expect(!skipped.enabled && skipped.current == nil)
        skipped.setEnabled(true)
        skipped.offer(.load, from: source)
        #expect(skipped.current == nil)
        skipped.offer(.limit, from: source)
        #expect(skipped.current == .limit)
        skipped.restart()
        let restarted = PortGuide(defaults: defaults)
        restarted.offer(.load, from: source)
        #expect(restarted.current == .load)
    }

    @Test func delayedFirstOfferCanReachTheActiveWindowOnlyOnce() throws {
        let store = game()
        try sign(store)
        let guide = store.guide
        #expect(guide.current == nil)
        guide.offer(.spare, from: source, automatic: .dispatch)
        #expect(guide.showing(.spare, from: source))
        guide.offer(.spare, from: UUID(), automatic: .dispatch)
        #expect(guide.showing(.spare, from: source))
        guide.dismiss(from: source)
        guide.offer(.spare, from: source, automatic: .dispatch)
        #expect(guide.current == nil)
        let sleeping = game()
        try sign(sleeping)
        sleeping.enterBackground()
        sleeping.startClock()
        sleeping.guide.offer(.spare, from: source, automatic: .dispatch)
        #expect(sleeping.guide.current == nil)
    }

    @Test func resumeNeverStartsOrReplaysAutomaticMessages() throws {
        let suite = "PortGuideTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = game(PortGuide(defaults: defaults))
        try sign(store)
        store.guide.offer(.spare, from: source, automatic: .dispatch)
        #expect(store.guide.current == .spare)
        store.enterBackground()
        store.startClock()
        #expect(store.guide.current == nil)
        for guide in [store.guide, PortGuide(defaults: defaults)] {
            #expect(guide.enabled)
            guide.playerActed(.accepted(.clockPaused(false)))
            for topic in [GuideTopic.spare, .load, .plan] {
                guide.offer(topic, from: source, automatic: .dispatch)
                #expect(guide.current == nil)
            }
            guide.offer(.load, from: source)
            #expect(guide.current == .load)
            guide.dismiss(from: source)
        }
    }

    @Test(arguments: [false, true])
    func onlyTheManualFlightGetsLiveAdviceAndNoArrivalCargoIsSold(_ withExtras: Bool) throws {
        let store = game()
        try sign(store)
        let offer = try #require(store.state.firstDispatch(in: store.catalog))
        let ship = try #require(store.state.player.boardedShip)
        let missing = offer.quantity - ship.cargo[offer.commodity, default: 0]
        try #require(store.send(.sell(commodity: machinery, quantity: 1, station: offer.origin, ship: ship.id)).wasAccepted)
        try #require(store.send(.buy(commodity: offer.commodity, quantity: withExtras ? offer.quantity : missing,
                                     station: offer.origin, ship: ship.id)).wasAccepted)
        try #require(store.send(.signAndDepart(offer: offer.id, burnProfile: .economy, ship: ship.id)).wasAccepted)
        let flight = try #require(store.state.activeJourney)
        let trigger = GuideTrigger.flight(flight.id)
        let guide = store.guide
        guide.offer(.time, from: source, automatic: .flight(JourneyID(rawValue: "other")))
        #expect(guide.current == nil)
        guide.offer(.time, from: source, automatic: trigger)
        #expect(guide.current == .time)
        guide.dismiss(from: source)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        let docked = store.state
        let report = try #require(ArrivalReport(state: docked, catalog: store.catalog))
        let hint = PortHint.arrival(report)
        guide.offer(hint.topic, from: source, automatic: trigger)
        #expect(guide.current == .arrival)
        #expect((report.offered > 0) == withExtras)
        #expect(hint.text.contains(withExtras ? report.netAfterSale.netText : report.receipt.realizedNet.netText))
        #expect(store.state == docked && store.state.orders.active == nil)

        guide.restart(at: trigger)
        store.enterBackground()
        store.startClock()
        guide.offer(.arrival, from: source, automatic: trigger)
        #expect(guide.current == nil)
        guide.playerActed(.accepted(.scheduled))
        guide.offer(.time, from: source, automatic: trigger)
        #expect(guide.current == nil)
    }

    @Test func reserveDistinguishesAnEmptyTankFromAnImpossibleFlight() throws {
        let store = game()
        try sign(store)
        let offer = try #require(store.state.firstDispatch(in: store.catalog))
        let job = try #require(store.forecasts.jobs(to: offer.destination).first { $0.id == offer.id })
        var quote = try #require(job.best?.forecast.quote)
        quote.feasibility = .feasible
        quote.projectedArrivalFuel = 0
        #expect(PortHint.reserve(quote, fuel: quote.fuelRequired)?.text.contains("0 in reserve") == true)
        quote.feasibility = .insufficientCurrentFuel
        #expect(PortHint.reserve(quote, fuel: quote.fuelRequired - 3)?.text.contains("3 more fuel") == true)
        quote.feasibility = .exceedsTankCapacity
        #expect(PortHint.reserve(quote, fuel: 10)?.text.contains("more than a full tank") == true)
        quote.feasibility = .invalidRequest
        #expect(PortHint.reserve(quote, fuel: 10) == nil)
    }

    @Test func refitAndOrderHintsUseTheCurrentUnlocksAndDraftLimits() throws {
        let store = game()
        try sign(store)
        let offer = try #require(store.state.firstDispatch(in: store.catalog))
        let job = try #require(store.forecasts.jobs(to: offer.destination).first { $0.id == offer.id })
        let before = store.state
        var leg = ScheduledLeg(plan: try #require(job.best))
        leg.maximumSpend = 321
        #expect(PortHint.route(leg, paused: false).text.contains(321.credits))
        #expect(PortHint.route(leg, paused: true).text.contains("Resume"))
        leg.maximumSpend = 0
        #expect(PortHint.route(leg, paused: false).text.contains("can’t buy"))
        let limit = PortHint.limit(ceiling: 17, cap: 128, paused: false, fillNow: false)
        #expect(limit.text.contains(17.credits) && limit.text.contains(128.credits))
        #expect(limit.text.contains("while you’re away"))
        #expect(PortHint.limit(ceiling: 21, cap: 128, paused: false, fillNow: true).text.contains("immediately"))
        #expect(PortHint.limit(ceiling: 21, cap: 128, paused: true, fillNow: true).text.contains("Resume"))
        let remaining = PortHint.refit(serviceTrips: UtilityFitting.requiredJobs - 1)
        #expect(remaining.text.contains("1 more delivery"))
        #expect(PortHint.refit(serviceTrips: UtilityFitting.requiredJobs).text.contains("rack"))
        #expect(store.state == before && store.state.orders.active == nil)
    }

    @Test func shortRadioDesksPinTheKeyAndPortraitStripsKeepTheOfferBesideIt() {
        func desk(_ width: CGFloat, _ height: CGFloat) -> StationLayout {
            StationLayout(size: CGSize(width: width, height: height), sizeClass: nil, folded: false, largeText: false)
        }
        #expect(desk(1_440, 650).pinDispatchKeys)
        #expect(desk(940, 574).pinDispatchKeys)
        #expect(!desk(1_140, 704).pinDispatchKeys)
        #expect(!desk(834, 1_112).pinDispatchKeys)
        #expect(!desk(390, 745).pinDispatchKeys)
    }

    @Test func keepingTheSpareStillLeadsToFlightPlanningWhenTheJobFits() throws {
        let store = game()
        try sign(store)
        let offer = try #require(store.state.firstDispatch(in: store.catalog))
        let ship = try #require(store.state.player.boardedShip)
        let missing = offer.quantity - ship.cargo[offer.commodity, default: 0]
        try #require(store.send(.buy(commodity: offer.commodity, quantity: missing,
                                     station: offer.origin, ship: ship.id)).wasAccepted)
        let loaded = store.state
        #expect(try opening(store).topic == .plan)
        #expect(store.state.player.boardedShip?.cargo[machinery] == 1)
        #expect(store.state == loaded)
    }

    @Test(arguments: CaptainOrigin.allCases)
    func openingHintsFollowTheActualHoldAndQuotesWithoutMakingDecisions(_ origin: CaptainOrigin) throws {
        let store = game()
        try sign(store, as: origin)
        let offer = try #require(store.state.firstDispatch(in: store.catalog))
        let ship = try #require(store.state.player.boardedShip)
        let port = try #require(store.catalog.stations[offer.origin])

        let initial = store.state
        let required = try #require(store.catalog.commodities[offer.commodity]?.cargoUnitsPerItem)
        let missing = offer.quantity - ship.cargo[offer.commodity, default: 0]
        let needsSpace = missing * required > store.catalog.availableVolume(on: ship, for: offer.commodity)
        #expect(try opening(store).topic == (needsSpace ? .spare : .load))
        let spare = try initial.orderQuote(.sell, commodity: machinery, quantity: 1, station: port.id,
                                           ship: ship.id, catalog: store.catalog)
        let cost = try ship.basis(of: machinery, quantity: 1).cost
        #expect(PortHint.margin(spare, ship: ship).text.contains((spare.total - cost).netText))
        #expect(store.state == initial)
        try #require(store.send(.sell(commodity: machinery, quantity: 1, station: port.id, ship: ship.id)).wasAccepted)

        let before = store.state
        let job = try #require(store.forecasts.jobs(to: offer.destination).first { $0.id == offer.id })
        let order = try #require(job.purchase)
        let hint = try opening(store)
        #expect(hint.topic == .load && hint.text.contains(order.total.credits))
        #expect(PortHint.margin(order, ship: ship).text.contains(order.total.credits))
        #expect(store.state == before)
        try #require(store.send(.buy(commodity: order.commodity, quantity: order.quantity,
                                     station: port.id, ship: ship.id)).wasAccepted)

        let loaded = store.state
        let plan = try opening(store)
        #expect(plan.topic == .plan && plan.text.contains(store.catalog.portName(offer.destination)))
        let flight = try #require(job.best?.forecast.quote)
        let fuel = try #require(PortHint.reserve(flight, fuel: ship.fuel))
        #expect(fuel.topic == .reserve && fuel.text.contains(flight.burnProfile.rawValue.capitalized))
        #expect(store.state == loaded && store.state.activeJourney == nil && store.state.orders.active == nil)
    }

    @Test(arguments: CaptainOrigin.allCases)
    func firstVoyageFollowsTheRealContractFromReviewThroughPayment(_ origin: CaptainOrigin) throws {
        let store = game()
        try sign(store, as: origin)
        let nav = GameNavigation()
        nav.reconcile(NavigationContext(store))
        let initial = store.state
        let offer = try #require(initial.firstDispatch(in: store.catalog))
        let ship = try #require(initial.player.boardedShip)
        #expect(store.firstVoyage == .find)
        nav.follow(.find, in: store)
        #expect(nav.tab == .jobs && nav.selectedJob == offer.id)
        #expect(store.firstVoyage == .load)
        #expect(store.state == initial)

        if try opening(store).topic == .spare {
            try #require(store.send(.sell(commodity: machinery, quantity: 1, station: offer.origin, ship: ship.id)).wasAccepted)
        }
        let job = try #require(store.forecasts.jobs(to: offer.destination).first { $0.id == offer.id })
        let order = try #require(job.purchase)
        let balance = store.state.player.credits
        try #require(store.send(.buy(commodity: order.commodity, quantity: order.quantity,
                                     station: offer.origin, ship: ship.id)).wasAccepted)
        #expect(store.state.player.credits == balance - order.total)
        #expect(store.firstVoyage == .plan && store.state.activeJourney == nil)
        let loaded = try #require(store.forecasts.jobs(to: offer.destination).first { $0.id == offer.id })
        let flight = try #require(loaded.options.first { $0.departureElapsedSeconds == store.state.currentTime.elapsedSeconds })
        if flight.fuelRequired > ship.fuel {
            try #require(store.send(.refuel(units: flight.fuelRequired - ship.fuel, station: offer.origin, ship: ship.id)).wasAccepted)
        }
        try #require(store.send(.signAndDepart(offer: offer.id, burnProfile: flight.burnProfile, ship: ship.id)).wasAccepted)
        let trip = try #require(store.state.activeJourney)
        #expect(store.firstVoyage == .travel)
        nav.reconcile(NavigationContext(store))
        try #require(store.send(.advanceTime(to: trip.arrivesAt)).wasAccepted)
        nav.reconcile(NavigationContext(store))
        #expect(store.firstVoyage == .receipt && nav.tab == .ledger)
        let delivered = store.state
        let receipt = try #require(delivered.dockedReceipt)
        #expect(receipt.deliveryPayment > 0 && receipt.realizedNet > 0)
        nav.follow(.receipt, in: store)
        #expect(nav.showFirstReceipt)
        store.guide.readReceipt()
        #expect(store.firstVoyage == .next)
        store.guide.finishVoyage()
        #expect(store.firstVoyage == nil && store.guide.enabled)
        #expect(store.state == delivered)
    }

    @Test func firstVoyagePersistsIndependentlyOfPopupDismissalAndResumesByCaptain() throws {
        let suite = "VoyageTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let guide = PortGuide(defaults: defaults, captain: id)
        let store = game(guide)
        try sign(store)
        let before = store.state
        guide.reviewedDispatch()
        guide.offer(.load, from: source)
        guide.dismiss(from: source)
        #expect(guide.current == nil && store.firstVoyage == .load)
        guide.setEnabled(false)
        #expect(store.firstVoyage == nil)
        let restored = PortGuide(defaults: defaults, captain: id)
        #expect(!restored.enabled && restored.voyage == .reviewed)
        #expect(PortGuide(defaults: defaults, captain: UUID()).voyage == nil)
        guide.setEnabled(true)
        #expect(store.firstVoyage == .load)
        guide.restart()
        #expect(store.firstVoyage == .find)
        #expect(store.state == before)
        PortGuide.forget(captain: id, in: defaults)
        #expect(PortGuide(defaults: defaults, captain: id).voyage == nil)
    }
}

extension PortGuideTests {
    @Test func aLessonIsHeardOncePerCaptainAndReplayPreferencesSurviveRestart() throws {
        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let captain = UUID()
        let guide = PortGuide(defaults: prefs, captain: captain)
        guide.restart()
        guide.heard(.dispatch)
        guide.subtitles = false
        guide.automaticVoice = false
        let saved = PortGuide(defaults: prefs, captain: captain)
        #expect(saved.enabled && !saved.subtitles && !saved.automaticVoice)
        #expect(!saved.canIntroduce(.load))
        saved.automaticVoice = true
        #expect(!saved.canIntroduce(.dispatch))
        #expect(saved.canIntroduce(.load) && !saved.canIntroduce(.load, requiring: .dispatch))
        saved.restart()
        #expect(!saved.subtitles && saved.canIntroduce(.dispatch, requiring: .dispatch))
        let other = PortGuide(defaults: prefs, captain: UUID())
        #expect(!other.enabled && other.subtitles)
        saved.suspend()
        #expect(!saved.canIntroduce(.dispatch, requiring: .dispatch))
    }
}
