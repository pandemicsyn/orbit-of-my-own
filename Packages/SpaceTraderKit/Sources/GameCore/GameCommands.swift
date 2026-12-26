import Foundation
import OrbitalMechanics

public enum GameCommand: Equatable, Sendable {
    case signLicense(CaptainLicense)
    case readCaptainLog
    case saveFor(ShipHullID?)
    case sendPostcard
    case buy(
        commodity: CommodityID,
        quantity: Int,
        station: StationID,
        ship: ShipID
    )
    case sell(
        commodity: CommodityID,
        quantity: Int,
        station: StationID,
        ship: ShipID
    )
    case refuel(
        units: Int,
        station: StationID,
        ship: ShipID
    )
    case depart(
        destination: StationID,
        burnProfile: BurnProfile,
        ship: ShipID
    )
    indirect case startBeltShift(BeltShift)
    indirect case carryPassengers(CabinReservation, burn: BurnProfile, maximumFuelCost: Int, ship: ShipID)
    case signAndDepart(offer: String, burnProfile: BurnProfile, ship: ShipID)
    /// Sign any posted job, board any public parties and launch in one
    /// atomic step. See `VoyageSelection` for the compatibility rules.
    indirect case departVoyage(VoyageSelection, ship: ShipID)
    /// Fly the first stop of an itinerary on the approved-orders path,
    /// signing its through jobs at the real departure.
    indirect case departItinerary(VoyageItinerary, ship: ShipID)
    /// Give up signed freight at the ship's berth. Unpaid; the posting
    /// cannot be signed again.
    case releaseFreight(ConsignmentID, ship: ShipID)
    /// Approve the first `legs` stops of a reviewed itinerary as orders.
    /// The later stops stay with the hull's plan and are flown by hand.
    indirect case scheduleItinerary(VoyageItinerary, legs: Int, ship: ShipID)
    /// Replace the hull's plan, made from `revision` (zero for none). Nil
    /// clears it. Never buys, signs, books or moves anything.
    indirect case editVoyagePlan(VoyageItinerary?, ship: ShipID, revision: Int)
    /// Fly the first stop of the hull's saved plan now, by hand.
    case flyVoyagePlan(ship: ShipID, revision: Int)
    /// Approve the first `legs` stops of the hull's saved plan as orders.
    case approveVoyagePlan(ship: ShipID, legs: Int, revision: Int)
    /// Keep a named copy of standing orders with the career: a new preset
    /// when `replacing` is nil, otherwise an overwrite, possibly renamed, of
    /// exactly that version. Never approves, buys, signs or moves anything.
    indirect case saveStandingPreset(StandingOrders, name: String, replacing: StandingPreset.Version?)
    /// Delete exactly this version of a preset. Running orders keep their terms.
    case deleteStandingPreset(StandingPreset.Version)
    case sponsoredDeparture(destination: StationID, waitUntil: GameTime?, ship: ShipID)
    /// Sell the docked arrival's spare cargo. Nil bids sell everything at
    /// live prices. Quoted bids must name the arrival's progress (`after`,
    /// see `ArrivalReport.settled`) and match the live quote exactly.
    case sellArrivalCargo(journey: JourneyID, bids: [CargoSale]? = nil, after: Int? = nil)
    case surrender(commodity: CommodityID, quantity: Int, station: StationID, ship: ShipID)
    case convertEdition(FactoryEdition, ship: ShipID)
    case customize(ship: ShipID, name: String, livery: ShipLivery)
    indirect case service(ShipServiceQuote)
    indirect case install(OutfitQuote)
    case refit(UtilityFitting?, ship: ShipID)
    case park(ship: ShipID)
    case board(ship: ShipID)
    indirect case purchase(ShipPurchase)
    indirect case book(TicketQuote)
    case cancelPassage(ticket: Int)
    case setPaused(Bool)
    case schedule(TradeInstruction, ship: ShipID)
    case cancelOrders
    /// Walk away from the held route the captain reviewed: refused when it
    /// changed since (another window, a retry or a new stop).
    indirect case setAsideHeldRoute(OrderRun)
    case watch(PriceWatch)
    case removeWatch(PriceWatch)
    case readOrders
    case reviewSupply
    case declineSupply(String)
    case declineCampaign(String, step: String)
    case advanceTime(to: GameTime)
}

public enum CommandReceipt: Codable, Equatable, Sendable {
    case licenseSigned
    case logRead
    case targetChanged(ShipHullID?)
    case postcardSent
    case bought(commodity: CommodityID, quantity: Int, totalCredits: Int)
    case sold(commodity: CommodityID, quantity: Int, totalCredits: Int)
    case refueled(ship: ShipID, units: Int, totalCredits: Int)
    case departed(
        journey: JourneyID,
        ship: ShipID,
        destination: StationID,
        fuelCommitted: Int,
        arrivesAt: GameTime
    )
    indirect case shiftStarted(BeltShift)
    case soldManifest(journey: JourneyID, quantity: Int, totalCredits: Int)
    case surrendered(commodity: CommodityID, quantity: Int)
    case freightReleased(ConsignmentOutcome)
    case customized(ship: ShipID)
    case serviced(ship: ShipID, totalCredits: Int)
    case outfitted(ship: ShipID, fit: ShipPlanFit, totalCredits: Int)
    case parked(ship: ShipID)
    case boarded(ship: ShipID)
    case purchased(ship: ShipID, totalCredits: Int)
    case booked(ticket: Int, totalCredits: Int)
    case refunded(ticket: Int, totalCredits: Int)
    case clockPaused(Bool)
    case scheduled
    case voyagePlanSaved(ship: ShipID, revision: Int)
    case standingPresetSaved(version: StandingPreset.Version)
    case standingPresetDeleted(id: Int)
    case ordersCancelled
    case watchUpdated
    case ordersRead
    case supplyUpdated
    case timeAdvanced(from: GameTime, to: GameTime)
}

public enum GameEvent: Codable, Equatable, Sendable {
    indirect case shiftReturned(BeltReceipt)
    case passengerArrived(ticket: Int, destination: StationID, arrivedAt: GameTime)
    case arrived(
        journey: JourneyID,
        ship: ShipID,
        origin: StationID,
        destination: StationID,
        arrivedAt: GameTime
    )
}

public enum CommandRejectionReason: String, Codable, Equatable, Sendable {
    case invalidName
    case serviceUnavailable
    case invalidQuantity
    case insufficientCredits
    case cargoFull
    case insufficientStock
    case insufficientCargo
    case wrongStation
    case unknownShip
    case unknownCommodity
    case shipInTransit
    case invalidState
    case timeCannotMoveBackward
    case unknownDestination
    case sameDestination
    case insufficientFuel
    case tankFull
    case unavailableRoute
    case unsupportedCommand
    case warehouseFull
    case offerUnavailable
    case deadlineMissed
    case recoveryUnavailable
    case fittingLocked
    case capacityConflict
    case dealerUnavailable
    case tradeInUnavailable
    case staleQuote
    case ticketUnavailable
    case alreadyDeparted
    case incompatibleHull
}

public struct CommandRejection: Codable, Equatable, Sendable {
    public var reason: CommandRejectionReason
    public var message: String

    public init(reason: CommandRejectionReason, message: String) {
        self.reason = reason
        self.message = message
    }
}

public enum CommandResult: Codable, Equatable, Sendable {
    case accepted(CommandReceipt)
    case rejected(CommandRejection)

    public var wasAccepted: Bool {
        if case .accepted = self { return true }
        return false
    }
}

/// A proposed atomic transition. Stores commit `state` only for an accepted
/// result, so a rejected command cannot partially mutate authoritative state.
public struct CommandTransition: Equatable, Sendable {
    public var state: GameState
    public var result: CommandResult
    public internal(set) var report: SimulationReport
    public var events: [GameEvent] { report.arrivals }

    public init(state: GameState, result: CommandResult, events: [GameEvent] = []) {
        self.state = state
        self.result = result
        self.report = SimulationReport(arrivals: events)
    }
}

public protocol GameCommandHandling: Sendable {
    func transition(
        for command: GameCommand,
        from state: GameState,
        catalog: GameCatalog
    ) -> CommandTransition
}

/// Minimal clock for foundation tests. The game runs all commands through
/// CoreLoopCommandHandler so time, trading and arrivals stay in sync.
public struct FoundationCommandHandler: GameCommandHandling {
    public init() {}

    public func transition(
        for command: GameCommand,
        from state: GameState,
        catalog: GameCatalog
    ) -> CommandTransition {
        switch command {
        case .advanceTime(let requestedTime):
            guard requestedTime >= state.currentTime else {
                return CommandTransition(
                    state: state,
                    result: .rejected(CommandRejection(
                        reason: .timeCannotMoveBackward,
                        message: "Simulation time cannot move backward."
                    ))
                )
            }

            var next = state
            next.currentTime = requestedTime
            return CommandTransition(
                state: next,
                result: .accepted(.timeAdvanced(from: state.currentTime, to: requestedTime))
            )

        case .buy, .sell:
            return CommandTransition(
                state: state,
                result: .rejected(CommandRejection(
                    reason: .unsupportedCommand,
                    message: "Trading is introduced in Milestone 1."
                ))
            )

        default:
            return CommandTransition(
                state: state,
                result: .rejected(CommandRejection(
                    reason: .unsupportedCommand,
                    message: "Core-loop simulation is not implemented by the foundation handler."
                ))
            )
        }
    }
}
