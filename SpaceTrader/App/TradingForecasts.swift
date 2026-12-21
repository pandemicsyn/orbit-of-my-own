import GameCore
import OrbitalMechanics

/// Read-only projections for exactly one simulation revision. Multiple panes
/// and windows can share these. Commands always revalidate against live state.
@MainActor
final class TradingForecasts {
    private let state: GameState
    private let catalog: GameCatalog
    private let planner: GameTransferPlanner

    /// Job-plus-party advice waits for the shared voyage editor, which can
    /// carry both commitments to launch. Until then the Ledger offers each
    /// commitment on its own.
    static let mixedAdvice = false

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
    private(set) lazy var advice = freight.onward(using: jobs, mixed: TradingForecasts.mixedAdvice)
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
        let result = preview()
        guard result.result.wasAccepted else {
            // No sale to compare. Keep the kept-hold advice and remember
            // the refusal so redraws don't preview the same sale again.
            let failed = OnwardAdvice(keeping: advice.keeping.candidates, state: state, catalog: catalog)
            sold = (journey, selection, failed)
            return failed
        }
        let desk = FreightDesk(state: result.state, catalog: catalog, planner: planner)
        let advice = freight.onward(using: jobs, selling: desk, keeping: self.advice.keeping.candidates,
                                    mixed: TradingForecasts.mixedAdvice)
        sold = (journey, selection, advice)
        return advice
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
        loads: FreightDesk(state: state, catalog: catalog, planner: planner, windows: false).singleLoads(),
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
        cash = stop.cash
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
