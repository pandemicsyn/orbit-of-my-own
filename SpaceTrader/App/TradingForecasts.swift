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

    /// The hold as it is and after the previewed sale, compared on one basis.
    private var sold: (journey: JourneyID, advice: OnwardAdvice)?
    func afterSelling(_ journey: JourneyID, preview: () -> CommandTransition) -> OnwardAdvice {
        if let sold, sold.journey == journey { return sold.advice }
        let result = preview()
        guard result.result.wasAccepted else {
            // No sale to compare. Keep the kept-hold advice and remember
            // the refusal so redraws don't preview the same sale again.
            let failed = OnwardAdvice(keeping: advice.keeping.candidates, state: state, catalog: catalog)
            sold = (journey, failed)
            return failed
        }
        let desk = FreightDesk(state: result.state, catalog: catalog, planner: planner)
        let advice = freight.onward(using: jobs, selling: desk, keeping: self.advice.keeping.candidates,
                                    mixed: TradingForecasts.mixedAdvice)
        sold = (journey, advice)
        return advice
    }

    private var draft: FlightProjections?
    func flight(purchase: GameCommand?, cabin: CabinReservation?,
                preview: (GameCommand) -> CommandTransition) -> FlightProjections {
        if let draft, draft.purchase == purchase, draft.cabin == cabin { return draft }
        let projection = FlightProjections(state: state, catalog: catalog, planner: planner,
                                           purchase: purchase, cabin: cabin, loading: purchase.map(preview))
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
                     purchase: GameCommand?, cabin: CabinReservation?, loading: CommandTransition?) {
        self.baseline = state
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
                                           cabin: cabin, keepCargo: cabin != nil)
        forecasts.append((flight, offer, result))
        return result
    }
}
