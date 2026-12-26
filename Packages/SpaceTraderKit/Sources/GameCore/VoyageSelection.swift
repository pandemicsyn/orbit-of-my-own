import Foundation
import OrbitalMechanics

/// Everything the captain commits to at one departure: an optional posted
/// job, optional public parties and the disposal of any other cargo aboard.
/// Goods are bought separately with `.buy`. A selection never spends on
/// cargo, and launching it never substitutes work the captain did not pick.
///
/// Compatibility rules, checked identically by `voyagePlan`, the
/// `.departVoyage` command, scheduled legs and save restoration:
/// - The job, the parties and the flight share one destination.
/// - A private charter (`FreightLane.exclusiveCabin`) flies alone in the cabin.
/// - Parties need seats on the hull and free general hold for checked bags
///   after the job's cargo and any spare goods are aboard.
/// - The arrival meets both the job's and the parties' deadlines. Each
///   payment, bonus and reservation keeps its own terms.
public struct VoyageSelection: Codable, Equatable, Sendable {
    public var destination: StationID
    public var burn: BurnProfile
    /// The posted terms the captain reviewed. Launch rejects any change.
    public var offer: FreightOffer?
    /// Whole parties from today's published cabin board.
    public var cabin: CabinReservation?
    /// What happens to cargo outside the job at arrival. The captain's
    /// choice, kept as chosen even while nothing spare is aboard.
    public var spareCargo: SpareCargoDisposition
    /// The most the captain has explicitly authorized for propellant at
    /// departure. Zero means the tank must already hold the burn. A preview
    /// never raises it; see `LoadPlan.readiness(maximumFuelCost:)`.
    public var maximumFuelCost: Int

    /// Setting `false` on a selection that already names its units leaves
    /// those units alone; it never widens a named sale to the whole hold.
    public var keepSpareCargo: Bool {
        get { spareCargo.keepsAboard }
        set {
            if newValue { spareCargo = .keep } else if spareCargo.keepsAboard { spareCargo = .sell }
        }
    }

    public init(destination: StationID, burn: BurnProfile, offer: FreightOffer? = nil,
                cabin: CabinReservation? = nil, spareCargo: SpareCargoDisposition = .keep, maximumFuelCost: Int = 0) {
        self.destination = destination
        self.burn = burn
        self.offer = offer
        self.cabin = cabin
        self.spareCargo = spareCargo
        self.maximumFuelCost = maximumFuelCost
    }

    public init(destination: StationID, burn: BurnProfile, offer: FreightOffer? = nil,
                cabin: CabinReservation? = nil, keepSpareCargo: Bool, maximumFuelCost: Int = 0) {
        self.init(destination: destination, burn: burn, offer: offer, cabin: cabin,
                  spareCargo: keepSpareCargo ? .keep : .sell, maximumFuelCost: maximumFuelCost)
    }

    /// The previewed plan's job, parties, burn and disposition. Fuel is not
    /// authorized here: pass the amount the captain approved, if any.
    public init(plan: LoadPlan, maximumFuelCost: Int = 0) {
        self.init(destination: plan.destination, burn: plan.forecast.quote.burnProfile, offer: plan.offer,
                  cabin: plan.cabin, spareCargo: plan.spareCargo, maximumFuelCost: maximumFuelCost)
    }

    /// The least the hold carries at departure: every unsigned job's goods,
    /// taken from free cargo first (once per good, for all its jobs) and
    /// bought for the rest, or a larger planned buy. Signed cargo stays
    /// aboard and counts against the hold but never toward a new job. Nil
    /// when that load can't be stowed: over capacity, or a good with no
    /// storage aboard.
    public static func plannedLoad(on ship: ShipState, jobs: [FreightOffer], purchases: [CommodityID: Int],
                                   catalog: GameCatalog) -> (ship: ShipState, stowage: GameCatalog.Stowage)? {
        let free = ship.freeCargo
        var need: [CommodityID: Int] = [:]
        for job in jobs where ship.signedQuantity(ConsignmentID(rawValue: job.id)) == 0 {
            need[job.commodity] = Int(clamping: Int128(need[job.commodity, default: 0]) + Int128(job.quantity))
        }
        var loaded = ship
        for item in Set(need.keys).union(purchases.keys).sorted(by: { $0.rawValue < $1.rawValue }) {
            let added = max(purchases[item, default: 0], need[item, default: 0] - free[item, default: 0], 0)
            guard added > 0 else { continue }
            guard (try? loaded.load([CargoLot(commodity: item, quantity: added, unitCost: 0)])) != nil else { return nil }
        }
        guard let stowage = try? catalog.stowage(of: loaded) else { return nil }
        return (loaded, stowage)
    }

    /// A cheap structural check before quoting, for explaining a conflict
    /// before the captain changes a selection. It does not replace the
    /// authoritative checks in `voyagePlan` or at launch. A plan's leg
    /// passes the jobs riding through and its planned buys, so the whole
    /// load is counted once: whether it fits, and whether bags fit beside it.
    public func conflict(on ship: ShipState, at origin: StationID, catalog: GameCatalog,
                         through: [FreightOffer] = [], purchases: [CommodityID: Int] = [:]) -> CommandRejection? {
        if let offer, offer.origin != origin {
            return CommandRejection(.wrongStation, "\(offer.lane.name) loads at another port.")
        }
        if let cabin, cabin.origin != origin {
            return CommandRejection(.wrongStation, "These passengers board at another port.")
        }
        if let offer, offer.destination != destination {
            return CommandRejection(.offerUnavailable, "\(offer.lane.name) is bound for another port.")
        }
        if let cabin, cabin.destination != destination {
            return CommandRejection(.offerUnavailable, "These passengers are bound for another port.")
        }
        if let offer, cabin != nil, offer.lane.exclusiveCabin {
            let guest = offer.lane.passenger?.name ?? "The charter guest"
            return CommandRejection(.capacityConflict, "\(guest) has chartered the cabin. Fly public passengers on another trip.")
        }
        guard maximumFuelCost >= 0 else {
            return CommandRejection(.invalidQuantity, "Set a fuel limit of zero or more.")
        }
        if let cabin {
            let model = catalog.hulls[ship.hull]
            let seats = model?.passengerSeats(on: ship) ?? 0
            guard let hull = model, cabin.seats <= seats else {
                return CommandRejection(.incompatibleHull, "\(cabin.seats) seats needed. This ship has \(seats).")
            }
            guard !hull.localServiceOnly || cabin.service == .local else {
                return CommandRejection(.incompatibleHull, "This ship flies local passenger service only.")
            }
        }
        let jobs = (offer.map { [$0] } ?? []) + through
        if let job = jobs.first(where: { !$0.lane.accepts(catalog.hulls[ship.hull], on: ship) }) {
            return CommandRejection(.incompatibleHull, "Required for this job · \(job.lane.requirements(in: catalog))")
        }
        guard cabin != nil || !through.isEmpty || !purchases.isEmpty else { return nil }
        // A good with no storage aboard is named as such, not as a full hold.
        let goods = Set(jobs.map(\.commodity)).union(purchases.filter { $0.value > 0 }.keys)
        if let item = goods.sorted(by: { $0.rawValue < $1.rawValue }).first(where: { !catalog.hasStorage(for: $0, in: ship.configuration.bay) }) {
            let name = catalog.commodities[item]?.displayName ?? item.rawValue
            let kind = catalog.commodities[item]?.storage.map { "\($0.title.lowercased()) tanks" } ?? "its storage"
            return CommandRejection(.cargoFull, "\(name) requires \(kind). This ship can’t store it.")
        }
        guard let load = Self.plannedLoad(on: ship, jobs: jobs, purchases: purchases, catalog: catalog) else {
            return CommandRejection(.cargoFull, jobs.count + purchases.count > 1
                ? "The jobs’ goods and planned buys don’t fit the hold together."
                : "This load doesn’t fit the hold.")
        }
        if let cabin {
            let free = load.stowage.generalFree
            guard cabin.baggage <= free else {
                let after = jobs.count + purchases.count > 1 ? "the planned cargo" : "the job’s cargo"
                return CommandRejection(.cargoFull, "Checked bags need \(holdUnits(cabin.baggage)). \(free == 1 ? "1 is" : "\(max(0, free)) are") free after \(after).")
            }
        }
        return nil
    }
}

/// The captain's instruction for goods outside the job. A forecast prices
/// it; a manual flight never sells by itself. It is the one disposition
/// shared by plans, launches, scheduled legs and arrival defaults. A price
/// may suggest a choice in the UI but is never itself permission to sell.
public enum SpareCargoDisposition: Codable, Hashable, Sendable {
    /// Keep every spare unit aboard at arrival.
    case keep
    /// Forecast a sale of the whole spare hold at the projected bids. A
    /// scheduled leg records the explicit units instead.
    case sell
    /// Sell exactly these units and keep everything else. Never enlarged
    /// by later loading, a re-quote or a different departure.
    case sellUnits(CargoDisposal)

    /// The canonical form of an explicit sale: no units means keep.
    public static func selling(_ units: CargoDisposal) -> Self {
        units.keepsEverything ? .keep : .sellUnits(units)
    }

    /// True only for an explicit keep. `keepSpareCargo` reads this.
    var keepsAboard: Bool { self == .keep }

    /// The explicit units, if the captain named them.
    public var units: CargoDisposal? {
        if case .sellUnits(let units) = self { return units }
        return nil
    }

    private enum CodingKeys: String, CodingKey { case keep, sell, sellUnits }
    private struct Empty: Codable {}

    // `keep` and `sell` encode exactly as before; `sellUnits` must name at
    // least one valid line, so a decoded sale is never an implicit keep.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Name exactly one spare-cargo disposition."))
        }
        switch key {
        case .keep: _ = try container.decode(Empty.self, forKey: .keep); self = .keep
        case .sell: _ = try container.decode(Empty.self, forKey: .sell); self = .sell
        case .sellUnits:
            let units = try container.decode(CargoDisposal.self, forKey: .sellUnits)
            guard !units.keepsEverything else {
                throw DecodingError.dataCorruptedError(forKey: .sellUnits, in: container,
                                                       debugDescription: "An explicit sale needs at least one unit.")
            }
            self = .sellUnits(units)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .keep: try container.encode(Empty(), forKey: .keep)
        case .sell: try container.encode(Empty(), forKey: .sell)
        case .sellUnits(let units): try container.encode(units, forKey: .sellUnits)
        }
    }
}

/// Whether a priced plan can launch as authorized. The first unmet
/// condition is reported; `.ready` is the only state the launch accepts.
public enum VoyageReadiness: Equatable, Sendable {
    case ready
    /// The loaded burn needs more propellant than the tank holds. A
    /// `voyagePlan` throws `.unavailableRoute` before reaching this state;
    /// it guards plans built elsewhere.
    case beyondTankRange(fuelRequired: Int)
    /// Cash after the plan's purchases does not cover the top-up.
    case needsCredits(shortfall: Int)
    /// The top-up exceeds the captain's authorized fuel spend, or the
    /// authorization is negative and therefore invalid.
    case needsFuelAuthorization(topUpCost: Int)
}

public extension LoadPlan {
    /// Compare the priced top-up with an explicit authorization. A zero
    /// authorization is ready only when no propellant must be bought; a
    /// negative one is never ready, matching the launch's refusal. The
    /// answer holds for this plan's state and departure time only.
    func readiness(maximumFuelCost: Int) -> VoyageReadiness {
        let quote = forecast.quote
        guard quote.withinTank else { return .beyondTankRange(fuelRequired: quote.fuelRequired) }
        let topUp = forecast.topUpCost
        if topUp > cashAfterPurchases { return .needsCredits(shortfall: topUp - cashAfterPurchases) }
        if maximumFuelCost < 0 || topUp > maximumFuelCost { return .needsFuelAuthorization(topUpCost: topUp) }
        return .ready
    }
}

public extension FreightLane {
    /// A private charter guest books the whole cabin. Their agreed fare
    /// and request never share a flight with public parties.
    var exclusiveCabin: Bool { passenger != nil }
}

/// Itemized expectations for one manifest. All figures are portions of
/// `forecastNet`; none is additional income.
public extension FlightManifest {
    /// The signed job's forecast payment, including any charter fare and
    /// the speed bonus earned at the projected arrival.
    var forecastContractPayment: Int {
        Int(clamping: forecastSales.filter { $0.kind == .contract }.reduce(Int128(0)) { $0 + Int128($1.proceeds) })
    }
    /// Signed through freight due at this destination, at its frozen terms
    /// for the projected arrival.
    var forecastThroughPayment: Int {
        Int(clamping: forecastSales.filter { $0.kind == .through }.reduce(Int128(0)) { $0 + Int128($1.proceeds) })
    }
    /// Public party fares plus any on-time bonus at the projected arrival.
    var forecastFares: Int { passengers?.payout ?? 0 }
    /// Optional spot proceeds the captain may still decline at arrival.
    var forecastSpotProceeds: Int {
        Int(clamping: forecastSales.filter { $0.kind == .spot }.reduce(Int128(0)) { $0 + Int128($1.proceeds) })
    }
    /// FIFO cost of the goods the forecast clears, job cargo included.
    var forecastCostOfGoods: Int {
        Int(clamping: forecastSales.reduce(Int128(0)) { $0 + Int128($1.basis.cost) })
    }
    /// True when one crossing carries both a signed job and public parties.
    var isCombined: Bool { contract != nil && passengers != nil }
}

public extension GameState {
    /// The authoritative preview for a selection. It buys `buying` on a copy
    /// first, quotes the loaded hull with every seat and bag, and forecasts
    /// with the same routine the launch command uses. It throws the launch's
    /// rejections for the job, parties, ports, hold and deadlines.
    ///
    /// Fuel is priced, not authorized: any `maximumFuelCost` of zero or
    /// more never gates the preview (a negative one is refused as invalid
    /// input, as at launch). Call `readiness(maximumFuelCost:)` on the result to learn
    /// whether the captain must authorize the top-up or find more credits.
    func voyagePlan(
        _ selection: VoyageSelection, departing: GameTime? = nil, buying: [CommodityID: Int] = [:],
        catalog: GameCatalog,
        planner: GameTransferPlanner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    ) throws -> LoadPlan {
        guard !isTravelling, let origin = player.currentStation, let ship = player.boardedShip else {
            throw CommandRejection(.wrongStation, "Dock and board a ship to plan a voyage.")
        }
        if let issue = selection.conflict(on: ship, at: origin, catalog: catalog) { throw issue }
        if let cabin = selection.cabin { try checkPassengerOffer(cabin, catalog: catalog) }
        let departure = departing ?? currentTime
        guard departure >= currentTime else {
            throw CommandRejection(.staleQuote, "Choose a departure from now on.")
        }
        var arrivals: [SpotArrival: MarketState]?
        return try loadPlan(
            departing: departure, to: selection.destination, burn: selection.burn, buying: buying,
            offer: selection.offer, cabin: selection.cabin, spareCargo: selection.spareCargo,
            catalog: catalog, planner: planner, spotArrivals: &arrivals
        )
    }
}

extension CoreLoopCommandHandler {
    /// Validate the posted terms the captain reviewed, then take the same
    /// launch path as single jobs, cabins and scheduled legs.
    func departVoyage(
        _ selection: VoyageSelection, ship id: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws -> CommandReceipt {
        guard let origin = state.player.currentStation else {
            throw CommandRejection(.wrongStation, "Dock before departing.")
        }
        let ship = try state.dockedShip(id, at: origin)
        if let issue = selection.conflict(on: ship, at: origin, catalog: catalog) { throw issue }
        var offer: FreightOffer?
        if let reviewed = selection.offer {
            guard let posted = state.board.uniqueOffer(reviewed.id), posted.matches(reviewed) else {
                throw CommandRejection(.offerUnavailable, "\(reviewed.lane.name) has changed or closed. Review the board.")
            }
            offer = posted
        }
        if let cabin = selection.cabin { try state.checkPassengerOffer(cabin, catalog: catalog) }
        return try depart(
            to: selection.destination, burn: selection.burn, ship: id, offer: offer, cabin: selection.cabin,
            fuelLimit: selection.maximumFuelCost > 0 ? selection.maximumFuelCost : nil,
            spareCargo: selection.spareCargo, in: &state, catalog: catalog
        )
    }
}
