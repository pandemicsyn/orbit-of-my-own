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
    /// Keep cargo outside the job aboard at arrival. False forecasts a sale
    /// of the whole spare hold at the projected bids. Nothing sells itself.
    public var keepSpareCargo: Bool
    /// The most the captain authorizes for propellant at departure. Zero
    /// means the tank must already hold the burn.
    public var maximumFuelCost: Int

    public init(destination: StationID, burn: BurnProfile, offer: FreightOffer? = nil,
                cabin: CabinReservation? = nil, keepSpareCargo: Bool = true, maximumFuelCost: Int = 0) {
        self.destination = destination
        self.burn = burn
        self.offer = offer
        self.cabin = cabin
        self.keepSpareCargo = keepSpareCargo
        self.maximumFuelCost = maximumFuelCost
    }

    /// Fly exactly the previewed plan, authorizing at most its top-up.
    public init(plan: LoadPlan, maximumFuelCost: Int? = nil) {
        self.init(destination: plan.destination, burn: plan.forecast.quote.burnProfile, offer: plan.offer,
                  // With nothing spare aboard, keeping and selling forecast alike.
                  cabin: plan.cabin,
                  keepSpareCargo: plan.forecast.manifest.keepExtras == true || plan.forecast.manifest.cargo.isEmpty,
                  maximumFuelCost: maximumFuelCost ?? plan.forecast.topUpCost)
    }

    /// A cheap structural check before quoting, for explaining a conflict
    /// before the captain changes a selection. It does not replace the
    /// authoritative checks in `voyagePlan` or at launch.
    public func conflict(on ship: ShipState, at origin: StationID, catalog: GameCatalog) -> CommandRejection? {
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
            guard let hull = catalog.hulls[ship.hull], cabin.seats <= hull.passengerSeats else {
                return CommandRejection(.incompatibleHull, "\(cabin.seats) seats needed. This ship has \(catalog.hulls[ship.hull]?.passengerSeats ?? 0).")
            }
            guard !hull.localServiceOnly || cabin.service == .local else {
                return CommandRejection(.incompatibleHull, "This ship flies local passenger service only.")
            }
            var loaded = ship
            if let offer {
                let missing = max(0, offer.quantity - ship.cargo[offer.commodity, default: 0])
                if missing > 0 {
                    try? loaded.load([CargoLot(commodity: offer.commodity, quantity: missing, unitCost: 0)])
                }
            }
            let free = (try? catalog.stowage(of: loaded))?.generalFree ?? 0
            guard cabin.baggage <= free else {
                return CommandRejection(.cargoFull, "Checked bags need \(cabin.baggage) hold units. \(free) remain after the job’s cargo.")
            }
        }
        return nil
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
    /// with the same routine the launch command uses. Throws the same
    /// rejection the launch would, including a closed job or changed cabin.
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
            offer: selection.offer, cabin: selection.cabin, keepCargo: selection.keepSpareCargo,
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
            keepCargo: selection.keepSpareCargo, in: &state, catalog: catalog
        )
    }
}
