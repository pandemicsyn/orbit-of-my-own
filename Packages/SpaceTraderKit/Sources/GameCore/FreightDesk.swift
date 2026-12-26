import Foundation
import OrbitalMechanics

/// A purchase at the current dock followed by a specific flight. The net is
/// for the whole hold, including the FIFO basis of goods already on board.
public struct LoadPlan: Equatable, Sendable {
    public let purchases: [OrderQuote]
    public let forecast: VoyageForecast
    public let affordable: Bool
    /// The disposition this forecast was priced with. It is the captain's
    /// choice, kept even when nothing spare is aboard right now.
    public let spareCargo: SpareCargoDisposition
    /// Cash after `purchases` and before any propellant.
    public let cashAfterPurchases: Int
    public var destination: StationID { StationID(rawValue: forecast.quote.destination.rawValue) }
    public var offer: FreightOffer? { forecast.manifest.contract }
    public var cabin: CabinReservation? { forecast.manifest.passengers?.booking }
    public var cost: Int { purchases.reduce(0) { $0 + $1.total } }
    public var waitSeconds: Int64 { forecast.elapsedSeconds - forecast.quote.flightDurationSeconds }
    /// The spot units this plan quotes. Everything else stays aboard.
    public var plannedSale: CargoDisposal { forecast.manifest.plannedSale }
}

public struct JobPreview: Equatable, Sendable, Identifiable {
    public let offer: FreightOffer
    public let missing: Int
    public let purchase: OrderQuote?
    public let loadingIssue: CommandRejection?
    public let options: [TransferQuote]
    public let best: LoadPlan?
    public var id: String { offer.id }
}

/// Range is useful even when a signed job cannot be flown from the board.
/// Waiting for cheaper geometry never renews the current buyer's offer.
public struct FreightWindow: Sendable {
    public let purchase: OrderQuote?
    public let now: TransferQuote
    public let efficient: TransferQuote?
    public let canSignLater: Bool
}

public extension GameTransferPlanner {
    func freightWindow(for offer: FreightOffer, state: GameState, catalog: GameCatalog) throws -> FreightWindow {
        guard let ship = state.player.boardedShip, state.player.currentStation == offer.origin else {
            throw CommandRejection(.wrongStation, "Board a ship at the pickup port.")
        }
        var loaded = state
        let missing = max(0, offer.quantity - ship.freeCargo[offer.commodity, default: 0])
        let purchase = missing > 0
            ? try loaded.clear(.buy, offer.commodity, missing, at: offer.origin, ship: ship.id, catalog: catalog)
            : nil
        try loaded.checkReservation(offer, at: state.currentTime, catalog: catalog)
        let now = try quote(destination: offer.destination, burnProfile: .economy, ship: ship.id,
                            state: loaded, catalog: catalog)
        let efficient = try now.nextEfficientDepartureElapsedSeconds.map { departure in
            try quote(destination: offer.destination, burnProfile: .economy, ship: ship.id,
                      state: loaded, catalog: catalog, departure: GameTime(elapsedSeconds: departure),
                      searchForWindow: false)
        }
        let later = efficient.flatMap { flight in
            try? loaded.forecast(flight, catalog: catalog, offer: offer)
        }
        return FreightWindow(purchase: purchase, now: now, efficient: efficient,
                             canSignLater: later?.manifest.contract == offer)
    }
}

public extension GameState {
    /// Preview purchases without committing them. A route which the player
    /// cannot yet fuel is visible but cannot become a recommended load.
    /// `spareCargo` is the captain's disposition of goods outside any job.
    /// The default prices the whole spare hold, as this API always has;
    /// the desks below pass their own explicit choice.
    func loadPlan(
        for flight: TransferQuote, buying: [CommodityID: Int], offer: FreightOffer? = nil, catalog: GameCatalog,
        planner: GameTransferPlanner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator()),
        spareCargo: SpareCargoDisposition = .sell
    ) throws -> LoadPlan {
        var arrivals: [SpotArrival: MarketState]?
        return try loadPlan(for: flight, buying: buying, offer: offer, catalog: catalog, planner: planner,
                            spareCargo: spareCargo, spotArrivals: &arrivals)
    }

    fileprivate func loadPlan(
        for flight: TransferQuote, buying: [CommodityID: Int], offer: FreightOffer? = nil,
        catalog: GameCatalog, planner: GameTransferPlanner, spareCargo: SpareCargoDisposition = .sell,
        selling goods: Set<CommodityID>? = nil, book: MarketPricing? = nil,
        spotArrivals: inout [SpotArrival: MarketState]?
    ) throws -> LoadPlan {
        try loadPlan(departing: GameTime(elapsedSeconds: flight.departureElapsedSeconds),
                     to: StationID(rawValue: flight.destination.rawValue), burn: flight.burnProfile,
                     buying: buying, offer: offer, spareCargo: spareCargo, selling: goods, book: book, catalog: catalog,
                     planner: planner, spotArrivals: &spotArrivals)
    }

    /// Every load preview, single or combined, prices through here. Cabin
    /// parties add their seats and checked bags to the loaded drive.
    /// `selling` names goods whose every spare unit, counted after the
    /// purchases, is the explicit sale; it replaces `spareCargo`. `book`,
    /// when given, must be this state's own `pricing(at:for:)` at this dock
    /// of the one good `buying` names; it is read only for a single good,
    /// whose purchase is made on this state unchanged.
    internal func loadPlan(
        departing departure: GameTime, to destination: StationID, burn: BurnProfile, buying: [CommodityID: Int],
        offer: FreightOffer?, cabin: CabinReservation? = nil, spareCargo: SpareCargoDisposition,
        selling goods: Set<CommodityID>? = nil, book: MarketPricing? = nil,
        catalog: GameCatalog, planner: GameTransferPlanner, spotArrivals: inout [SpotArrival: MarketState]?
    ) throws -> LoadPlan {
        guard let port = player.currentStation, let active = player.activeShip else { throw CommandRejection(.wrongStation, "Dock before loading.") }
        var loaded = self
        var purchases: [OrderQuote] = []
        let known = buying.count == 1 ? book : nil
        for (id, count) in buying.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let order = try loaded.clear(.buy, id, count, at: port, ship: active, catalog: catalog, book: known)
            purchases.append(order)
        }
        var disposition = spareCargo
        if let goods, let ship = loaded.player.boardedShip {
            var spare = ship.freeCargo
            if let offer { spare[offer.commodity, default: 0] -= offer.quantity }
            disposition = .selling(.all(of: goods, in: spare.filter { $0.value > 0 }))
        }
        // The selected departure stays fixed. The loaded drive, intercept,
        // tank range and any on-time bonus must be priced together.
        let actual = try planner.quote(
            destination: destination, burnProfile: burn,
            ship: active, state: loaded, catalog: catalog,
            departure: departure, searchForWindow: false, cabin: cabin
        )
        let projection = try loaded.forecast(actual, catalog: catalog, offer: offer, cabin: cabin,
                                             spareCargo: disposition, spotArrivals: &spotArrivals)
        if let issue = projection.contractIssue { throw issue }
        // A desk suggestion is recorded as the units this warehouse takes, so
        // the plan launches, schedules and settles the sale it showed. Units
        // it cannot take stay aboard; nothing is ever added. A captain's own
        // selection (`goods == nil`) is kept exactly as chosen.
        if goods != nil { disposition = .selling(projection.manifest.plannedSale) }
        return LoadPlan(purchases: purchases, forecast: projection,
                        affordable: actual.withinTank && projection.topUpCost <= loaded.player.credits,
                        spareCargo: disposition, cashAfterPurchases: loaded.player.credits)
    }
}

/// A snapshot shared by the board, market, arrival recommendations and balance
/// probes. All load previews use the normal trading and forecast paths.
public struct FreightDesk: Sendable {
    public let state: GameState
    public let catalog: GameCatalog
    public let flights: [TransferQuote]
    let planner: GameTransferPlanner
    let ports: Set<StationID>
    let profiles: [BurnProfile]
    let windows: Bool

    public init(
        state: GameState, catalog: GameCatalog, planner: GameTransferPlanner, windows: Bool = true,
        profiles: [BurnProfile] = BurnProfile.allCases, destinations: [StationID]? = nil
    ) {
        self.state = state
        self.catalog = catalog
        self.planner = planner
        let ports = destinations ?? catalog.stations.keys.sorted { $0.rawValue < $1.rawValue }
        self.ports = Set(ports)
        self.profiles = profiles
        self.windows = windows
        flights = ports.filter { $0 != state.player.currentStation }.flatMap {
            planner.routes(from: state, to: $0, catalog: catalog, profiles: profiles, windows: windows)
        }
    }

    public var jobs: [JobPreview] {
        guard let port = state.player.currentStation, let ship = state.player.boardedShip else { return [] }
        return state.board.offers.compactMap { offer in
            let missing = max(0, offer.quantity - ship.freeCargo[offer.commodity, default: 0])
            guard offer.origin == port, offer.isOpen(at: state.currentTime),
                  catalog.canHaul(offer.lane, on: ship),
                  let market = try? state.pricing(at: port, for: offer.commodity, catalog: catalog),
                  market.listing.stock >= missing,
                  state.markets[offer.destination]?.accepts(offer.lane, commission: offer.commission, catalog: catalog) == true
            else { return nil }
            let flights = flights.filter {
                $0.destination.rawValue == offer.destination.rawValue &&
                $0.departureElapsedSeconds <= offer.acceptUntil.elapsedSeconds &&
                $0.arrivalElapsedSeconds <= offer.dueAt.elapsedSeconds
            }
            guard !flights.isEmpty else { return nil }
            let order = missing > 0 ? try? market.order(.buy, commodity: offer.commodity, quantity: missing) : nil
            var issue: CommandRejection?
            if missing > 0 {
                do {
                    _ = try state.orderQuote(.buy, commodity: offer.commodity, quantity: missing, station: port, ship: ship.id, catalog: catalog)
                } catch {
                    issue = (error as? CommandRejection) ?? .arithmetic
                }
            }
            let purchases = missing == 0 ? [:] : [offer.commodity: missing]
            // A signed job keeps spare goods aboard unless the captain sells them.
            let plans = flights.compactMap {
                try? state.loadPlan(for: $0, buying: purchases, offer: offer, catalog: catalog, planner: planner, spareCargo: .keep)
            }
            let best = plans.sorted(by: Self.preferred).first
            guard issue != nil || best != nil else { return nil }
            return JobPreview(offer: offer, missing: missing, purchase: order, loadingIssue: issue, options: issue == nil ? plans.map { $0.forecast.quote } : flights, best: best)
        }
    }

    /// At most one route per buyer, preferring funded, immediate departures.
    /// Each plan offers every unit of this good and keeps anything else
    /// aboard, so buying first or later gives the same sale.
    public func buyers(for item: CommodityID, buying quantity: Int) -> [LoadPlan] {
        let additions = quantity > 0 ? [item: quantity] : [:]
        let plans = flights.compactMap { flight -> LoadPlan? in
            var arrivals: [SpotArrival: MarketState]?
            guard let plan = try? state.loadPlan(for: flight, buying: additions, catalog: catalog, planner: planner,
                                                 selling: [item], spotArrivals: &arrivals),
                  plan.forecast.manifest.forecastSales.contains(where: { $0.basis.commodity == item }) else { return nil }
            return plan
        }
        return Self.distinctBuyers(plans)
    }

    /// The dock's own desk: see `LoadScope.desk`.
    public func singleLoads() -> [LoadPlan] { loads(.desk) }

    /// Leave room in the wallet for the pump first. Smaller holds, more
    /// expensive fuel, and newly acquired lots change the recommendation.
    /// The generator behind every `LoadScope`: the Ledger, the planner and
    /// standing orders ask through `loads(_:using:)`, which names their
    /// permissions.
    func singleLoads(using jobs: [JobPreview], spot: Bool = true, cabins: Bool = true,
                     includeSingleSeat: Bool = false, reserve: Int = 0) -> [LoadPlan] {
        // A negative reserve is no line's terms; refuse it before any sum.
        guard reserve >= 0, let origin = state.player.currentStation, let ship = state.player.boardedShip else { return [] }
        let goods = catalog.commodities.keys.sorted { $0.rawValue < $1.rawValue }
        var plans: [LoadPlan] = []
        var arrivals: [SpotArrival: MarketState]? = [:]
        var limitsByFuel: [Int: [Int]] = [:]
        var books: [CommodityID: MarketPricing] = [:]
        let propellant = catalog.stations[origin]?.services.propellantUnitPrice ?? 0
        // Spot loads buy propellant. Defensively, only for a reserve and fuel
        // aboard inside the tank and a burn that needs no less than none, so
        // the sums below cannot overflow; real quotes always pass the sign
        // check.
        let tank = reserve <= ship.fuelCapacity && ship.fuel >= 0 && ship.fuel <= ship.fuelCapacity
        for flight in flights where spot && tank {
            guard flight.fuelRequired >= 0, flight.fuelRequired <= ship.fuelCapacity - reserve else { continue }
            let units = max(0, flight.fuelRequired + reserve - ship.fuel)
            // At the same fuel purchase, the wallet and free hold are identical
            // across routes. Each actual load still gets its own flight quote.
            let limits: [Int]
            if let known = limitsByFuel[units] {
                limits = known
            } else {
                var budget = state
                if units > 0, (try? budget.refuel(units, at: origin, ship: ship.id, catalog: catalog)) == nil { continue }
                limits = goods.map { budget.maximumOrder(.buy, for: $0, catalog: catalog) }
                limitsByFuel[units] = limits
            }
            for (good, limit) in zip(goods, limits) {
                var count = limit
                guard count > 0 else { continue }
                // Every spot load buys its one good from `state` itself, so
                // each prices that good here with the same book.
                if books[good] == nil { books[good] = try? state.pricing(at: origin, for: good, catalog: catalog) }
                let dockBook = books[good]
                // The burn keeps the reserve. With a reserve, the wallet must
                // also cover the goods and the propellant that keeps it.
                func priced(_ quantity: Int) -> LoadPlan? {
                    guard let plan = try? state.loadPlan(for: flight, buying: [good: quantity], catalog: catalog,
                                                         planner: planner, selling: [good], book: dockBook,
                                                         spotArrivals: &arrivals),
                          let spend = plan.departureSpend(ship: ship, reserve: reserve, propellantPrice: propellant),
                          reserve == 0 || spend <= Int128(state.player.credits) else { return nil }
                    return plan
                }
                var plan = priced(count)
                // A full load can need more fuel than the empty quote. Search
                // back to the largest order which leaves enough for the pump.
                if plan?.affordable != true {
                    var lower = 0, upper = count - 1
                    plan = nil
                    while lower < upper {
                        let mid = lower + (upper - lower + 1) / 2
                        if let option = priced(mid), option.affordable {
                            lower = mid
                            plan = option
                        } else { upper = mid - 1 }
                    }
                }
                // Spare goods of other kinds stay aboard by design. Resize
                // only when the buyer cannot absorb this good's free units.
                let free = ship.freeCargo[good, default: 0]
                if let forecast = plan?.forecast, forecast.manifest.plannedSale[good] < free + count {
                    let accepted = forecast.manifest.plannedSale[good]
                    count = accepted - free
                    guard count > 0 else { continue }
                    plan = priced(count)
                }
                guard let full = plan, full.affordable else { continue }
                // A smaller load can earn more than filling the ship. Re-fly
                // the candidate at its actual mass. Different geometry, fuel
                // or arrival news can still favor the original quantity.
                if ship.lots.isEmpty, let buy = full.purchases.first,
                   let listing = full.forecast.singleSpotListing,
                   let rule = catalog.stations[full.destination]?.marketRules[good],
                   let book = try? MarketPricing(rule: rule, listing: listing),
                   let units = try? book.profitableUnits(of: buy), units > 0, units < buy.quantity,
                   let smaller = priced(units), smaller.affordable, smaller.forecast.unsold == 0,
                   smaller.forecast.net >= full.forecast.net {
                    plans.append(smaller)
                } else {
                    plans.append(full)
                }
            }
        }
        for job in jobs where job.loadingIssue == nil {
            for flight in job.options {
                let order = job.missing > 0 ? [job.offer.commodity: job.missing] : [:]
                if let plan = try? state.loadPlan(for: flight, buying: order, offer: job.offer, catalog: catalog,
                                                  planner: planner, spareCargo: .keep),
                   plan.affordable { plans.append(plan) }
            }
        }
        // Public cabins compete with freight on passenger ships. Private
        // berths still lead with charter work and can take singles in Cabin.
        if cabins, let hull = catalog.hulls[ship.hull], hull.passengerSeats(on: ship) > (includeSingleSeat ? 0 : 1) {
            let cabin = PassengerDesk(state: state, catalog: catalog, planner: planner)
            let burns = profiles.filter(hull.burns.contains)
            for offer in cabin.offers where ports.contains(offer.id) {
                // A roster change is its own departure opportunity. It
                // need not coincide with an efficient orbital window.
                let times = windows ? [state.currentTime, offer.nextShift] : [state.currentTime]
                for time in times {
                    if let plan = cabin.best(for: offer, at: time, burns: burns), plan.affordable {
                        plans.append(plan)
                    }
                }
            }
        }

        // A buyer can close while a load is in transit. A full hold
        // rules out buying more, but we can still find another bidder
        // for the existing lots. The plan names every unit aboard; the
        // captain can keep some in Orders or at arrival.
        if !ship.freeCargo.isEmpty {
            // Free goods only; signed freight is never offered for sale.
            let aboard = Set(ship.freeCargo.keys)
            var arrivals: [SpotArrival: MarketState]?
            for flight in flights {
                guard let plan = try? state.loadPlan(for: flight, buying: [:], catalog: catalog, planner: planner,
                                                     selling: aboard, spotArrivals: &arrivals),
                      plan.affordable, !plan.forecast.manifest.forecastSales.isEmpty else { continue }
                plans.append(plan)
            }
        }
        return plans
    }

    public var recommendations: [LoadPlan] { advice(using: jobs).shortlist() }

    public func advice(using jobs: [JobPreview]) -> TradeAdvice {
        TradeAdvice(loads(.desk, using: jobs), ledger: state.ledger)
    }

    private static func distinctBuyers(_ plans: [LoadPlan]) -> [LoadPlan] {
        var seen: Set<StationID> = []
        return plans.sorted(by: preferred).filter { seen.insert($0.destination).inserted }
    }

    private static func preferred(_ a: LoadPlan, _ b: LoadPlan) -> Bool {
        if a.affordable != b.affordable { return a.affordable }
        if (a.forecast.net > 0) != (b.forecast.net > 0) { return a.forecast.net > 0 }
        // Next-shift seats can be reserved immediately. Their quoted rate
        // already includes time spent waiting for check-in.
        if a.readyToBook != b.readyToBook { return a.readyToBook }
        if a.forecast.net <= 0 && a.forecast.net != b.forecast.net { return a.forecast.net > b.forecast.net }
        return a.forecast.ratePerDay > b.forecast.ratePerDay
    }
}
