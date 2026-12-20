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

    /// Next loads after the selected arrival sale, from the hold and wallet
    /// that sale leaves. Nil `selection` is the whole quoted bid.
    private var sold: (journey: JourneyID, selection: CargoDisposal?, advice: TradeAdvice)?
    func afterSelling(_ journey: JourneyID, selection: CargoDisposal? = nil,
                      preview: () -> CommandTransition) -> TradeAdvice {
        if let sold, sold.journey == journey, sold.selection == selection { return sold.advice }
        let result = preview()
        guard result.result.wasAccepted else { return TradeAdvice([], ledger: state.ledger) }
        let desk = FreightDesk(state: result.state, catalog: catalog, planner: planner)
        let advice = desk.advice(using: desk.jobs)
        sold = (journey, selection, advice)
        return advice
    }

    /// The live quote for a selected part of the arrival cargo.
    func arrivalSale(_ selection: CargoDisposal) -> ArrivalSale? {
        ArrivalSale(state: state, selecting: selection, catalog: catalog)
    }

    private var draft: FlightProjections?
    /// `sale` carries the arrival sale a Market or Loads quote chose, so
    /// Flight shows and schedules the same figures. Nil uses the standard
    /// estimate a manual departure records.
    func flight(purchase: GameCommand?, cabin: CabinReservation?, sale: CargoDisposal? = nil,
                preview: (GameCommand) -> CommandTransition) -> FlightProjections {
        if let draft, draft.purchase == purchase, draft.cabin == cabin, draft.sale == sale { return draft }
        let projection = FlightProjections(state: state, catalog: catalog, planner: planner,
                                           purchase: purchase, cabin: cabin, sale: sale, loading: purchase.map(preview))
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
    fileprivate let sale: CargoDisposal?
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
                     purchase: GameCommand?, cabin: CabinReservation?, sale: CargoDisposal?, loading: CommandTransition?) {
        self.baseline = state
        self.catalog = catalog
        self.planner = planner
        self.purchase = purchase
        self.cabin = cabin
        self.sale = sale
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
        let policy: CargoSalePolicy = sale.map { .exactly($0) } ?? (cabin != nil ? .keep : .standard)
        let result = try? loaded?.forecast(flight, catalog: catalog, offer: offer, cabin: cabin, sale: policy)
        forecasts.append((flight, offer, result))
        return result
    }
}
