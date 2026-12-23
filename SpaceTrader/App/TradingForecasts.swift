import Foundation
import GameCore
import Observation
import OrbitalMechanics
import Synchronization

/// Read-only projections for exactly one simulation revision. Multiple panes
/// and windows can share these. Commands always revalidate against live state.
@MainActor
final class TradingForecasts {
    private let state: GameState
    private let catalog: GameCatalog
    private let planner: GameTransferPlanner

    /// Job-plus-party advice: the shared voyage editor carries both
    /// commitments, the purchase and the quoted sale to launch.
    nonisolated static let mixedAdvice = true

    init(state: GameState, catalog: GameCatalog, planner: GameTransferPlanner) {
        self.state = state
        self.catalog = catalog
        self.planner = planner
    }

    private(set) lazy var arrival = ArrivalReport(state: state, catalog: catalog)
    /// The held route read against the plan, quoted once per revision so
    /// Orders, the plan banner and every redraw share one quote.
    private(set) lazy var stoppedPlan = state.stoppedPlan(catalog: catalog, planner: planner)
    private(set) lazy var accounts = CaptainAccounts(state: state, catalog: catalog)
    private lazy var freight = FreightDesk(state: state, catalog: catalog, planner: planner)
    private(set) lazy var assistance = planner.departureAssistance(for: state, catalog: catalog)
    private(set) lazy var passengers = PassengerDesk(state: state, catalog: catalog, planner: planner)
    private(set) lazy var departures = passengers.departures
    private(set) lazy var jobs = freight.jobs
    /// Every ship class sees the same candidates, including a public party
    /// for a single private berth. Advice never books, buys or sells.
    private(set) lazy var advice = Self.holdAdvice(freight, jobs: jobs)
    private(set) lazy var recommendations = advice.shortlist().map(\.plan)

    // A dispatch card should only solve its own routes, even when the full
    // board hasn't been opened. Preserve authored offer order across ports.
    private var localJobs: [StationID: [JobPreview]] = [:]
    func jobs(to destination: StationID) -> [JobPreview] {
        if let cached = localJobs[destination] { return cached }
        let result = FreightDesk(state: state, catalog: catalog, planner: planner, destinations: [destination]).jobs
        localJobs[destination] = result
        return result
    }

    func jobs(to destinations: [StationID]) -> [JobPreview] {
        let options = Set(destinations).flatMap { jobs(to: $0) }
        return state.board.offers.compactMap { offer in options.first { $0.id == offer.id } }
    }

    private var lastBid: (item: CommodityID, quantity: Int, plans: [LoadPlan])?
    func buyers(for item: CommodityID, buying quantity: Int) -> [LoadPlan] {
        if let lastBid, lastBid.item == item, lastBid.quantity == quantity { return lastBid.plans }
        let plans = freight.buyers(for: item, buying: quantity)
        lastBid = (item, quantity, plans)
        return plans
    }

    /// Next loads after the selected arrival sale, from the hold and wallet
    /// that sale leaves, beside the hold as it is, on one basis. Nil
    /// `selection` is the whole quoted bid.
    private var sold: (journey: JourneyID, selection: CargoDisposal?, advice: OnwardAdvice)?
    func afterSelling(_ journey: JourneyID, selection: CargoDisposal? = nil,
                      preview: () -> CommandTransition) -> OnwardAdvice {
        if let sold, sold.journey == journey, sold.selection == selection { return sold.advice }
        // A refused preview keeps the kept-hold advice, remembered so
        // redraws don't preview the same sale again.
        let advice = Self.advice(after: preview(), desk: freight, jobs: jobs, keeping: self.advice.keeping.candidates,
                                 planner: planner)
        sold = (journey, selection, advice)
        return advice
    }

    /// The hold as it is: every departure from this dock, priced and
    /// ranked. Pure, so the Ledger can price it off the main actor.
    nonisolated static func holdAdvice(_ desk: FreightDesk, jobs: [JobPreview]) -> OnwardAdvice {
        desk.onward(using: jobs, mixed: mixedAdvice)
    }

    /// Next loads after a previewed sale here, beside the kept hold. A
    /// refused preview has no sale to compare and keeps only the hold.
    nonisolated static func advice(after sale: CommandTransition, desk: FreightDesk, jobs: [JobPreview],
                                   keeping: [LoadPlan], planner: GameTransferPlanner) -> OnwardAdvice {
        guard sale.result.wasAccepted else {
            return OnwardAdvice(keeping: keeping, state: desk.state, catalog: desk.catalog)
        }
        let sold = FreightDesk(state: sale.state, catalog: desk.catalog, planner: planner)
        return desk.onward(using: jobs, selling: sold, keeping: keeping, mixed: mixedAdvice)
    }

    /// The live quote for a selected part of the arrival cargo.
    func arrivalSale(_ selection: CargoDisposal) -> ArrivalSale? {
        ArrivalSale(state: state, selecting: selection, catalog: catalog)
    }

    private var lastQuote: (itinerary: VoyageItinerary, quote: ItineraryQuote)?
    /// The engine's quote of a whole itinerary from this revision: every
    /// stop's leg, purchases, limits, landing and commitment, from the same
    /// dispatch and settlement code the ship runs. The only simulation.
    func itinerary(_ itinerary: VoyageItinerary) -> ItineraryQuote {
        if let lastQuote, lastQuote.itinerary == itinerary { return lastQuote.quote }
        let quote = state.itineraryQuote(itinerary, catalog: catalog, planner: planner)
        lastQuote = (itinerary, quote)
        return quote
    }

    private var variants: [(itinerary: VoyageItinerary, leg: PlanLeg?)] = []
    /// The saved plan's first leg with one choice changed (a burn, a
    /// timing, a job), quoted by the same engine walk as the plan itself.
    /// Comparisons on Flight use these, so a figure beside a burn or job
    /// is what approving the plan with that one change would fly.
    func firstLeg(of itinerary: VoyageItinerary, changing change: (inout ItineraryStop) -> Void) -> PlanLeg? {
        var next = itinerary
        guard !next.stops.isEmpty, (try? next.update(at: 0, change)) != nil else { return nil }
        return firstLeg(of: next)
    }

    /// The first leg of any variant of the plan, cached for this revision.
    func firstLeg(of itinerary: VoyageItinerary) -> PlanLeg? {
        if let lastQuote, lastQuote.itinerary == itinerary { return lastQuote.quote.stops.first.map(PlanLeg.init) }
        if let found = variants.first(where: { $0.itinerary == itinerary }) { return found.leg }
        let leg = state.itineraryQuote(itinerary, catalog: catalog, planner: planner).stops.first.map(PlanLeg.init)
        if variants.count > 16 { variants.removeFirst() }
        variants.append((itinerary, leg))
        return leg
    }

    /// Work to start a plan from this berth. Computed once per revision.
    private(set) lazy var suggestions = PlanSuggestions(
        loads: FreightDesk(state: state, catalog: catalog, planner: planner, windows: false).loads(.desk),
        departures: departures, lead: state.firstDispatch(in: catalog))

    private var lastBackups: (itinerary: VoyageItinerary, loads: [BackupLoad])?
    /// Backups the final stop may approve, quoted where the plan projects
    /// the ship to be before that leg.
    func backups(_ draft: VoyageDraft) -> [BackupLoad] {
        if let lastBackups, lastBackups.itinerary == draft.itinerary { return lastBackups.loads }
        let loads = BackupLoads.quotes(for: draft, quote: itinerary(draft.itinerary), state: state, catalog: catalog, planner: planner)
        lastBackups = (draft.itinerary, loads)
        return loads
    }

    private var legWork: (itinerary: VoyageItinerary, index: Int, suggestions: PlanSuggestions?)?
    /// Suggestions for a later leg, from the dock the plan projects there.
    func suggestions(forLeg index: Int, of draft: VoyageDraft) -> PlanSuggestions? {
        if let legWork, legWork.itinerary == draft.itinerary, legWork.index == index { return legWork.suggestions }
        let found = PlanSuggestions.forLeg(index, of: draft, quote: itinerary(draft.itinerary), catalog: catalog, planner: planner)
        legWork = (draft.itinerary, index, found)
        return found
    }

    private var lastReview: (draft: VoyageDraft, review: VoyageReview)?
    /// Live statuses for the saved plan against this revision's dock.
    func review(_ draft: VoyageDraft) -> VoyageReview {
        if let lastReview, lastReview.draft == draft { return lastReview.review }
        let review = VoyageReview(draft: draft, quote: itinerary(draft.itinerary), state: state, catalog: catalog,
                                  gate: state.passengerOffers(catalog: catalog))
        lastReview = (draft, review)
        return review
    }

    private var draft: FlightProjections?
    /// `spareCargo` carries the disposition a Market or Loads plan chose,
    /// so Flight shows, departs and schedules the same figures. Nil is a
    /// manual plan; see `FlightProjections.disposition(offer:)`.
    func flight(purchase: GameCommand?, cabin: CabinReservation?, spareCargo: SpareCargoDisposition? = nil,
                preview: (GameCommand) -> CommandTransition) -> FlightProjections {
        if let draft, draft.purchase == purchase, draft.cabin == cabin, draft.spareCargo == spareCargo { return draft }
        let projection = FlightProjections(state: state, catalog: catalog, planner: planner, purchase: purchase,
                                           cabin: cabin, spareCargo: spareCargo, loading: purchase.map(preview))
        draft = projection
        return projection
    }
}

/// What one Next loads card prices.
enum AdviceBasis: Equatable, Sendable {
    /// The hold as it is: Jobs, or a berth with no arrival to sell.
    case hold
    /// A docked arrival with the captain's chosen sale, as the Ledger shows
    /// it. The sale is quoted again from the revision being priced.
    case arrival(JourneyID, CargoDisposal)
}

/// Where the store stands: which revision, which decisions and the game
/// time. A price is judged fresh against this.
struct AdviceClock: Equatable, Sendable {
    let revision: UInt64
    let decisions: UInt64
    let time: GameTime
}

/// Everything one pricing reads, copied from one store revision.
struct AdviceInputs: Sendable {
    let state: GameState
    let catalog: GameCatalog
    let planner: GameTransferPlanner
    let handler: any GameCommandHandling
    let revision: UInt64
    let decisions: UInt64
    var clock: AdviceClock { AdviceClock(revision: revision, decisions: decisions, time: state.currentTime) }
}

/// A card's advice and its labels, priced for exactly one revision.
struct PricedAdvice: Sendable {
    let basis: AdviceBasis
    /// The revision and game time this was priced from. Its age is always
    /// counted from here, never from when the pricing finished.
    let revision: UInt64
    let decisions: UInt64
    let time: GameTime
    let advice: OnwardAdvice
    /// A selected sale was previewed: the card lists loads after it.
    let afterSale: Bool
    /// Nothing is selected and cargo is aboard: the card says it is kept.
    let keeping: Bool

    /// The same figures `TradingForecasts.advice` and `afterSelling` give
    /// for this revision, in the same order the Ledger has always chosen
    /// between them. Nil when the arrival is no longer docked. Pure, so it
    /// runs off the main actor; nothing is bought, sold or saved.
    /// `kept` is this revision's hold advice when already priced.
    nonisolated static func price(_ basis: AdviceBasis, _ inputs: AdviceInputs, keeping kept: OnwardAdvice?) -> PricedAdvice? {
        let state = inputs.state, catalog = inputs.catalog, planner = inputs.planner
        // An arrival that has left the berth is not priced at all.
        var report: ArrivalReport?
        if case .arrival(let journey, _) = basis {
            report = ArrivalReport(state: state, catalog: catalog)
            guard report?.id == journey else { return nil }
        }
        let desk = FreightDesk(state: state, catalog: catalog, planner: planner)
        let jobs = desk.jobs
        let hold = kept ?? TradingForecasts.holdAdvice(desk, jobs: jobs)
        func priced(_ advice: OnwardAdvice, afterSale: Bool = false, keeping: Bool = false) -> PricedAdvice {
            PricedAdvice(basis: basis, revision: inputs.revision, decisions: inputs.decisions, time: state.currentTime,
                         advice: advice, afterSale: afterSale, keeping: keeping)
        }
        guard case .arrival(_, let chosen) = basis, let report else { return priced(hold) }
        let command = ArrivalSale(state: state, selecting: chosen, catalog: catalog)?.command
        guard let sale = command ?? (report.bids.isEmpty ? nil : report.sale) else {
            return priced(hold, keeping: report.aboard > 0)
        }
        let preview = inputs.handler.transition(for: sale, from: state, catalog: catalog)
        let advice = TradingForecasts.advice(after: preview, desk: desk, jobs: jobs, keeping: hold.keeping.candidates,
                                             planner: planner)
        return priced(advice, afterSale: command != nil, keeping: command == nil && report.aboard > 0)
    }
}

/// The last price a card was given, tied to the advisor that priced it. A
/// card keeps this itself, so its advice never depends on the shared cache
/// still holding it, and shows it only while `OnwardAdvisor.shown` finds
/// it fresh.
struct CardAdvice: Sendable {
    let advisor: UUID
    let priced: PricedAdvice

    /// Whether this should replace the card's `other` result while the card
    /// is asking `asking`'s advisor for `asking`'s basis. Only a result for
    /// what the card asks now is taken, whichever request it answers, so a
    /// late result for an old selection or store never displaces it; it
    /// replaces a result for anything else, or an older one for the same.
    func replaces(_ other: CardAdvice?, asking: AdviceRequest) -> Bool {
        guard advisor == asking.advisor, priced.basis == asking.basis else { return false }
        guard let other, other.advisor == asking.advisor, other.priced.basis == asking.basis else { return true }
        return priced.revision >= other.priced.revision
    }
}

/// What a card is asking for now: a basis, from one store's advisor.
struct AdviceRequest: Equatable, Sendable {
    let advisor: UUID
    let basis: AdviceBasis
}

/// Prices Next loads off the main actor. A docked clock changes the game
/// every second and each full pricing takes several frames, so the card
/// must not price inside a redraw. See PERFORMANCE.md.
///
/// One pricing runs at a time, always from the newest revision when it
/// starts. Each basis has at most one pricing waiting to start, shared by
/// every request for it, which keeps its place in the queue across new
/// revisions; it is skipped if nobody waits for it any more. A result
/// is kept only while the store's decision count is unchanged: a purchase,
/// sale, order, arrival, board refresh, restore, library change or captain
/// switch discards every earlier result at once, so the card shows that it
/// is pricing rather than old advice. Between those, uneventful clock ticks
/// may keep advice up until its replacement lands, as a synchronous redraw
/// already did while it priced, but only while its source is at most
/// `carryLimit` revisions and `carrySeconds` of game time behind. A price
/// older than that when it finishes is dropped, never shown. Advice never
/// commits: every action from a card is checked again against live state.
@MainActor @Observable
final class OnwardAdvisor {
    typealias Pricer = @Sendable (AdviceBasis, AdviceInputs, OnwardAdvice?) async -> PricedAdvice?
    /// Results shared between cards, newest last. Cards also keep their
    /// own last result, so more cards than this only lose sharing, never
    /// their advice, and an eviction starts no pricing.
    static let capacity = 8
    /// Advice is shown at most this many revisions after the one it was
    /// priced from (about eight seconds of docked ticks)...
    static let carryLimit: UInt64 = 8
    /// ...and at most this much game time after it, so a single large
    /// jump (a compressed wait, a catch-up) never carries old advice.
    static let carrySeconds: Int64 = 3_600

    /// Tells this advisor's results apart from any other's, even at a
    /// reused address.
    let identity = UUID()
    private(set) var results: [PricedAdvice] = []
    @ObservationIgnored private var tail: Task<PricedAdvice?, Never>?
    /// The pricing waiting to start for each basis, and how many requests
    /// still wait for it. Counted under a lock because a request that is
    /// cancelled withdraws synchronously, off the main actor.
    @ObservationIgnored private var queued: [Queued] = []

    private struct Queued {
        let basis: AdviceBasis
        let job: Task<PricedAdvice?, Never>
        let waiters: Waiters
    }

    private final class Waiters: Sendable {
        private let count = Mutex(0)
        func join() { count.withLock { $0 += 1 } }
        func leave() { count.withLock { $0 -= 1 } }
        var any: Bool { count.withLock { $0 > 0 } }
        var waiting: Int { count.withLock { $0 } }
    }
    @ObservationIgnored private var retired = false
    @ObservationIgnored private let pricer: Pricer
    /// Pricings started, for tests and measurements.
    @ObservationIgnored private(set) var pricings = 0

    nonisolated static let standard: Pricer = { basis, inputs, kept in
        await Task.detached(priority: .userInitiated) {
            PricedAdvice.price(basis, inputs, keeping: kept)
        }.value
    }

    init(pricer: @escaping Pricer = OnwardAdvisor.standard) {
        self.pricer = pricer
    }

    /// The card's advice for the live decisions, if one is priced. It may
    /// trail the live state by a few uneventful clock ticks only.
    func advice(_ basis: AdviceBasis, at live: AdviceClock) -> PricedAdvice? {
        results.last { $0.basis == basis && Self.fresh($0, at: live) }
    }

    /// What a card shows: the newer of the shared price and the card's own
    /// last result, each only if fresh for this advisor and basis.
    func shown(_ basis: AdviceBasis, at live: AdviceClock, own: CardAdvice?) -> PricedAdvice? {
        let shared = advice(basis, at: live)
        guard !retired, let own, own.advisor == identity, own.priced.basis == basis,
              Self.fresh(own.priced, at: live) else { return shared }
        guard let shared, shared.revision > own.priced.revision else { return own.priced }
        return shared
    }

    /// Priced for the live decisions, from a source no newer than the live
    /// state and within both carry bounds of it.
    static func fresh(_ priced: PricedAdvice, at live: AdviceClock) -> Bool {
        priced.decisions == live.decisions && priced.revision <= live.revision &&
            live.revision - priced.revision <= carryLimit && priced.time <= live.time &&
            live.time.elapsedSeconds - priced.time.elapsedSeconds <= carrySeconds
    }

    /// Price `basis` from the store's newest revision unless that is
    /// already priced, and return the fresh result for the card to keep.
    /// A request joins the pricing already waiting for its basis, if any.
    /// Cancelling (a closed card, a newer revision) withdraws the request;
    /// a pricing nobody waits for when its turn comes is skipped. One that
    /// has started finishes and is kept only if the store's decisions are
    /// still the same.
    @discardableResult
    func load(_ basis: AdviceBasis, from store: GameStore) async -> CardAdvice? {
        let entry: Queued
        if let waiting = queued.first(where: { $0.basis == basis }) {
            entry = waiting
        } else {
            let waiters = Waiters(), previous = tail
            let job = Task { [weak self, weak store] () -> PricedAdvice? in
                _ = await previous?.value
                guard let self else { return nil }
                // A card replaces its request on a new revision by cancelling
                // the old one and then asking again. Yield once so a request
                // already scheduled can join before the count is read.
                await Task.yield()
                self.queued.removeAll { $0.waiters === waiters }
                guard let store, !Task.isCancelled, !self.retired, waiters.any else { return nil }
                return await self.price(basis, from: store)
            }
            entry = Queued(basis: basis, job: job, waiters: waiters)
            queued.append(entry)
            tail = job
        }
        // Joined before any suspension, so the job can't start unseen. The
        // count matters only until the job starts; a request that finishes
        // waiting has nothing left to withdraw.
        let waiters = entry.waiters
        waiters.join()
        let priced = await withTaskCancellationHandler { await entry.job.value } onCancel: { waiters.leave() }
        return priced.map { CardAdvice(advisor: identity, priced: $0) }
    }

    private func price(_ basis: AdviceBasis, from store: GameStore) async -> PricedAdvice? {
        let inputs = store.adviceInputs
        if let current = advice(basis, at: inputs.clock), current.revision == inputs.revision { return current }
        // An arrival compares against the kept hold already priced here.
        let kept = basis == .hold ? nil : results.last {
            $0.basis == .hold && $0.revision == inputs.revision && $0.decisions == inputs.decisions
        }?.advice
        pricings += 1
        guard let priced = await pricer(basis, inputs, kept) else { return nil }
        // Judged against the store as it is now. A price that has gone
        // stale is dropped; the card's newer request prices again.
        let live = store.adviceClock
        install(priced, at: live)
        guard !retired, Self.fresh(priced, at: live) else { return nil }
        if let shared = advice(basis, at: live), shared.revision > priced.revision { return shared }
        return priced
    }

    /// Keep `priced` only if it is fresh for the live state, and never in
    /// place of a newer revision of the same card. A stale result is not
    /// kept at all, so it can't push out a newer card's price either. When
    /// full, the oldest source revision goes first.
    func install(_ priced: PricedAdvice, at live: AdviceClock) {
        guard !retired, Self.fresh(priced, at: live) else { return }
        if let existing = results.last(where: { $0.basis == priced.basis && $0.decisions == live.decisions }),
           existing.revision >= priced.revision { return }
        results.removeAll { !Self.fresh($0, at: live) || $0.basis == priced.basis }
        results.append(priced)
        results.sort { $0.revision < $1.revision }
        if results.count > Self.capacity { results.removeFirst(results.count - Self.capacity) }
    }

    /// A retired captain's store keeps no advice and starts no pricing.
    func retire() {
        retired = true
        tail?.cancel()
        queued.removeAll()
        results.removeAll()
    }
}

#if DEBUG
extension OnwardAdvisor {
    /// Requests still waiting for the queued pricing of `basis`, for tests.
    func waiting(for basis: AdviceBasis) -> Int { queued.first { $0.basis == basis }?.waiters.waiting ?? 0 }
}
#endif

/// A cargo or cabin change creates a fresh set of burns. Changing the
/// contract only changes its payout, so the underlying routes remain valid.
@MainActor
final class FlightProjections {
    fileprivate let purchase: GameCommand?
    fileprivate let cabin: CabinReservation?
    /// The disposition a Market or Loads plan chose. Nil is a manual plan.
    fileprivate let spareCargo: SpareCargoDisposition?
    let loading: CommandTransition?
    let loaded: GameState?
    private let baseline: GameState
    private let catalog: GameCatalog
    private let planner: GameTransferPlanner
    private struct Departure: Hashable {
        let destination: StationID
        let profile: BurnProfile
        let time: GameTime?
    }

    private var quotes: [Departure: TransferQuote?] = [:]
    private var forecasts: [(flight: TransferQuote, offer: FreightOffer?, forecast: VoyageForecast?)] = []

    fileprivate init(state: GameState, catalog: GameCatalog, planner: GameTransferPlanner,
                     purchase: GameCommand?, cabin: CabinReservation?, spareCargo: SpareCargoDisposition?,
                     loading: CommandTransition?) {
        self.baseline = state
        self.spareCargo = spareCargo
        self.catalog = catalog
        self.planner = planner
        self.purchase = purchase
        self.cabin = cabin
        self.loading = loading
        if let loading {
            loaded = loading.result.wasAccepted ? loading.state : nil
        } else {
            loaded = state
        }
    }

    func quote(_ destination: StationID, _ burn: BurnProfile, at time: GameTime?) -> TransferQuote? {
        let departure = Departure(destination: destination, profile: burn, time: time)
        if let cached = quotes[departure] { return cached }
        guard let ship = baseline.player.activeShip else { return nil }
        let quote = try? planner.quote(destination: destination, burnProfile: burn, ship: ship,
                                       state: loaded ?? baseline, catalog: catalog, departure: time,
                                       searchForWindow: cabin == nil, cabin: cabin)
        quotes[departure] = .some(quote)
        return quote
    }

    func forecast(_ flight: TransferQuote, offer: FreightOffer?) -> VoyageForecast? {
        if let cached = forecasts.first(where: { $0.flight == flight && $0.offer == offer }) {
            return cached.forecast
        }
        let result = try? loaded?.forecast(flight, catalog: catalog, offer: offer, cabin: cabin,
                                           spareCargo: disposition(offer: offer))
        forecasts.append((flight, offer, result))
        return result
    }

    /// The disposition Flight forecasts with, matching Orders. A plan's own
    /// choice wins. A job or cabin keeps its extras, as on the Jobs desk. A
    /// bare purchase offers exactly the goods it buys. Anything else aboard
    /// stays unless the captain names it: a bid is never permission to sell.
    func disposition(offer: FreightOffer?) -> SpareCargoDisposition {
        if let spareCargo { return spareCargo }
        guard offer == nil, cabin == nil, case .buy(let item, let quantity, _, _)? = purchase else { return .keep }
        return .selling(CargoDisposal(selling: [item: quantity]))
    }
}

/// One stop's leg as the engine quotes it for the saved plan, frozen as
/// plain figures so a preview can hold them while the dock clock runs.
struct PlanLeg: Equatable {
    let port: StationID
    let burn: BurnProfile?
    let departure: GameTime?
    let arrival: GameTime?
    let departsNow: Bool
    /// Fuel the leg buys at the berth before it leaves, in credits.
    let fuelCost: Int
    let purchases: [ItineraryQuote.Price]
    /// Fuel and goods together, against the plan's cap.
    let spend: Int
    let maximumSpend: Int?
    /// Paid on arrival: direct job, signed through freight and fares.
    let delivery: Int
    let through: [ThroughDelivery]
    let fares: Int
    let spot: Int
    let net: Int?
    let ratePerDay: Double?
    let cash: Int?
    let fuelUsed: Int?
    let arrivalFuel: Int?
    /// Signed units still aboard after this arrival, owed further on.
    let signedOnward: [CommodityID: Int]
    let issue: String?
    let waitsOnLimits: Bool
    /// Only the authorized sale on arrival misses its floor. A hand flight
    /// sells nothing, so the leg itself still flies.
    let floorShort: Bool

    init(_ stop: ItineraryQuote.Stop) {
        let projection = stop.projection
        let receipt = projection?.receipt
        port = stop.port
        burn = stop.leg?.burn
        departure = stop.departure
        arrival = stop.arrival
        departsNow = stop.departsNow
        fuelCost = stop.limits?.fuelCost ?? projection?.fuelCost ?? 0
        purchases = stop.limits?.purchases ?? []
        spend = stop.limits?.spend ?? projection?.spend ?? 0
        maximumSpend = stop.limits?.maximumSpend
        delivery = receipt?.deliveryPayment ?? 0
        through = receipt?.throughDeliveries ?? []
        fares = receipt?.passengerFare ?? 0
        spot = projection?.spotProceeds ?? 0
        net = projection?.net
        ratePerDay = projection.map(\.ratePerDay)
        // A strict stop flagged only on its sale floor still flies by hand,
        // but the quote leaves its cash out: read the projection's own
        // landed wallet, as for a stop that isn't flagged.
        cash = stop.cash ?? (stop.onlySaleFloorFails ? projection?.arrival.player.credits : nil)
        fuelUsed = receipt?.journey.fuelCommitted
        arrivalFuel = receipt?.journey.projectedArrivalFuel
        signedOnward = stop.signedCargo
        issue = stop.issue?.message
        waitsOnLimits = stop.waitsOnLimits
        floorShort = stop.onlySaleFloorFails
    }

    var flightSeconds: Int64? {
        guard let departure, let arrival else { return nil }
        return arrival.elapsedSeconds - departure.elapsedSeconds
    }

    /// Nothing stops the leg from flying as quoted.
    /// A sale floor alone never grounds the leg: by hand nothing is sold,
    /// and orders hold or stop on it as the stop's retry says.
    var flies: Bool { net != nil && (floorShort || (issue == nil && !waitsOnLimits)) }
}
