import GameCore
import OrbitalMechanics

/// Read-only projections for exactly one simulation revision. Multiple panes
/// and windows can share these. Commands always revalidate against live state.
@MainActor
final class TradingForecasts {
    private let state: GameState
    private let catalog: GameCatalog
    private let planner: GameTransferPlanner

    init(state: GameState, catalog: GameCatalog, planner: GameTransferPlanner) {
        self.state = state
        self.catalog = catalog
        self.planner = planner
    }

    private(set) lazy var arrival = ArrivalReport(state: state, catalog: catalog)
    private(set) lazy var accounts = CaptainAccounts(state: state, catalog: catalog)
    private lazy var freight = FreightDesk(state: state, catalog: catalog, planner: planner)
    private(set) lazy var assistance = planner.departureAssistance(for: state, catalog: catalog)
    private(set) lazy var passengers = PassengerDesk(state: state, catalog: catalog, planner: planner)
    private(set) lazy var departures = passengers.departures
    private(set) lazy var jobs = freight.jobs
    private(set) lazy var advice = freight.advice(using: jobs)
    private(set) lazy var recommendations = advice.shortlist()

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

    private var sold: (journey: JourneyID, advice: TradeAdvice)?
    func afterSelling(_ journey: JourneyID, preview: () -> CommandTransition) -> TradeAdvice {
        if let sold, sold.journey == journey { return sold.advice }
        let result = preview()
        guard result.result.wasAccepted else { return TradeAdvice([], ledger: state.ledger) }
        let desk = FreightDesk(state: result.state, catalog: catalog, planner: planner)
        let advice = desk.advice(using: desk.jobs)
        sold = (journey, advice)
        return advice
    }

    private var lastReview: (draft: VoyageDraft, loaded: GameState?, review: VoyageReview)?
    /// Live statuses for a voyage draft. Mixed work is checked by the same
    /// forecast the departure command uses, after any proposed purchase.
    func review(_ voyage: VoyageDraft, loaded: GameState?) -> VoyageReview {
        if let lastReview, lastReview.draft == voyage, lastReview.loaded == loaded { return lastReview.review }
        let probe = loaded ?? state
        let review = VoyageReview(draft: voyage, state: state, catalog: catalog,
                                  gate: state.passengerOffers(catalog: catalog)) { [catalog, planner] job, cabin in
            Self.combination(job, cabin, burn: voyage.burn, timing: voyage.timing, spareCargo: voyage.spareCargo,
                             state: probe, catalog: catalog, planner: planner)
        }
        lastReview = (voyage, loaded, review)
        return review
    }

    /// The reason the engine refuses this job and party on one crossing,
    /// if any: a private charter, seats, bags or a deadline. The engine's
    /// own preview decides. Range and fuel belong to the flight readout.
    nonisolated static func combination(
        _ job: FreightOffer, _ cabin: CabinReservation, burn: BurnProfile, timing: VoyageDraft.Timing,
        spareCargo: SpareCargoDisposition, state: GameState, catalog: GameCatalog, planner: GameTransferPlanner
    ) -> String? {
        var departure: GameTime?
        if case .shift(let time) = timing { departure = time }
        let selection = VoyageSelection(destination: job.destination, burn: burn, offer: job, cabin: cabin, spareCargo: spareCargo)
        do {
            _ = try state.voyagePlan(selection, departing: departure, catalog: catalog, planner: planner)
            return nil
        } catch let rejection as CommandRejection {
            switch rejection.reason {
            case .unavailableRoute, .insufficientFuel, .staleQuote: return nil
            default: return rejection.message
            }
        } catch {
            return nil
        }
    }

    private var draft: FlightProjections?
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
    /// The captain's choice for cargo outside the job. Nil keeps it on a
    /// passenger flight and prices a sale otherwise, as before.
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
        let result = try? loaded?.forecast(flight, catalog: catalog, offer: offer,
                                           cabin: cabin, keepCargo: spareCargo.map { $0 == .keep } ?? (cabin != nil))
        forecasts.append((flight, offer, result))
        return result
    }
}
