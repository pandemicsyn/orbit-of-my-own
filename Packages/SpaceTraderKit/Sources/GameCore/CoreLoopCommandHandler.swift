import Foundation
import OrbitalMechanics

/// The authority for trading, travel, port services and simulation time.
/// Every failure discards the full proposed transition, including any wait.
public struct CoreLoopCommandHandler: GameCommandHandling {
    public static let gameDaySeconds: Int64 = 86_400
    let planner: GameTransferPlanner

    public init(transferQuoting: any TransferQuoting) {
        planner = GameTransferPlanner(transferQuoting: transferQuoting)
    }

    public func transition(
        for command: GameCommand, from state: GameState, catalog: GameCatalog
    ) -> CommandTransition {
        var events: [GameEvent] = []
        var transition = transaction(from: state) { next in
            try next.checkLocations(catalog: catalog)
            if next.needsLicense(in: catalog) {
                guard case .signLicense = command else {
                    throw CommandRejection(.invalidState, "Sign your merchant license before starting the clock.")
                }
            }
            if next.orders.active != nil {
                try next.checkOrders(catalog: catalog)
                guard command.compatibleWithOrders else {
                    throw CommandRejection(.invalidState, "Cancel the active orders before changing ship or cargo.")
                }
            }
            switch command {
            case .setPaused(let paused):
                next.orders.paused = paused
                if !paused, next.orders.active != nil {
                    events = try advanceOrders(to: next.currentTime, in: &next, catalog: catalog)
                }
                return .clockPaused(next.isPaused)
            case .schedule(let instruction, let ship):
                try approve(instruction, ship: ship, in: &next, catalog: catalog)
                return .scheduled
            case .cancelOrders:
                guard next.orders.active != nil else {
                    throw CommandRejection(.invalidState, "There are no pending orders.")
                }
                next.orders.active = nil
                let message = next.isTravelling ? "Remaining orders cancelled. The signed flight continues." : "Pending orders cancelled."
                next.orders.record(.cancelled, at: next.currentTime, message)
                return .ordersCancelled
            case .watch(let watch):
                try next.setWatch(watch, catalog: catalog)
                return .watchUpdated
            case .removeWatch(let watch):
                next.orders.watches.removeAll { $0 == watch }
                return .watchUpdated
            case .readOrders:
                next.orders.readThrough = next.orders.latest?.id ?? 0
                return .ordersRead
            case .signLicense(let draft):
                return try next.sign(draft, in: catalog)
            case .readCaptainLog:
                guard next.captain != nil else { throw CommandRejection(.invalidState, "No license on file.") }
                next.captain?.markRead()
                return .logRead
            case .sendPostcard:
                guard next.captain != nil else { throw CommandRejection(.invalidState, "No license on file.") }
                guard let registry = catalog.registry else { throw CommandRejection(.invalidState, "No registry.") }
                try next.captain?.post(at: next.currentTime, registry: registry)
                return .postcardSent
            case .buy(let item, let quantity, let station, let ship):
                return try next.clear(.buy, item, quantity, at: station, ship: ship, catalog: catalog).receipt
            case .sell(let item, let quantity, let station, let ship):
                return try next.clear(.sell, item, quantity, at: station, ship: ship, catalog: catalog).receipt
            case .sellArrivalCargo(let id):
                return try next.sellRemainder(of: id, catalog: catalog)
            case .surrender(let item, let quantity, let station, let ship):
                return try next.surrender(item, quantity: quantity, at: station, ship: ship, catalog: catalog)
            case .refuel(let units, let station, let ship):
                return try next.refuel(units, at: station, ship: ship, catalog: catalog)
            case .customize(let ship, let name, let livery):
                return try next.customize(ship, name: name, livery: livery)
            case .service(let quote):
                return try next.service(quote, catalog: catalog)
            case .install(let quote):
                return try next.install(quote, catalog: catalog)
            case .refit(let fitting, let ship):
                return try next.refit(fitting, ship: ship, catalog: catalog)
            case .depart(let destination, let profile, let ship):
                return try depart(to: destination, burn: profile, ship: ship, in: &next, catalog: catalog)
            case .signAndDepart(let id, let profile, let ship):
                guard let offer = next.board.uniqueOffer(id) else {
                    throw CommandRejection(.offerUnavailable, "This job has closed. Check the current board.")
                }
                return try depart(to: offer.destination, burn: profile, ship: ship, offer: offer, in: &next, catalog: catalog)
            case .sponsoredDeparture(let destination, let waitUntil, let ship):
                guard let route = planner.sponsorship(for: next, catalog: catalog),
                      route.destination == destination, route.waitUntil == waitUntil else {
                    throw CommandRejection(.recoveryUnavailable, "This sponsored route is no longer available.")
                }
                guard !route.needsSpace else { throw CommandRejection(.cargoFull, "Free one hold unit for the sealed load.") }
                if let waitUntil {
                    guard !next.isPaused || waitUntil <= next.currentTime else {
                        throw CommandRejection(.invalidState, "Resume the clock before waiting for a departure.")
                    }
                    try next.advanceDock(to: waitUntil, catalog: catalog)
                }
                return try depart(to: destination, burn: .economy, ship: ship, sponsored: true, in: &next, catalog: catalog)
            case .park(let ship):
                return try next.park(ship)
            case .board(let ship):
                return try next.board(ship)
            case .purchase(let terms):
                return try next.purchase(terms, catalog: catalog)
            case .book(let quote):
                return try next.book(quote, planner: planner, catalog: catalog)
            case .cancelPassage(let id):
                return try next.cancelPassage(id)
            case .advanceTime(let time):
                events = try advanceOrders(to: time, in: &next, catalog: catalog)
                return .timeAdvanced(from: state.currentTime, to: next.currentTime)
            }
        }
        if transition.result.wasAccepted {
            if let revision = transition.state.orders.revision,
               !transition.state.isPaused || transition.state.isTravelling ||
                (try? revision.check(in: transition.state, catalog: catalog)) == nil {
                transition.state.orders.revision = nil
            }
            transition.state.checkWatches(catalog: catalog)
            transition.events = events
        }
        return transition
    }

    func depart(
        to destination: StationID, burn: BurnProfile, ship id: ShipID,
        offer: FreightOffer? = nil, sponsored: Bool = false, in state: inout GameState, catalog: GameCatalog
    ) throws -> CommandReceipt {
        var ship = try state.dockedShip(id, at: state.player.currentStation)
        guard let origin = state.player.currentStation, state.currentTime >= .zero else { throw CommandRejection.arithmetic }
        let quote: TransferQuote
        do {
            quote = try planner.quote(
                destination: destination, burnProfile: burn, ship: id, state: state,
                catalog: catalog, sealedCrate: sponsored
            )
        } catch let error as TransferPlanningError {
            throw CommandRejection(rejectionReason(for: error), "Unable to chart this transfer.")
        }
        guard valid(quote: quote, origin: origin, destination: destination, burnProfile: burn, ship: ship, departure: state.currentTime) else {
            throw CommandRejection(.invalidState, "The calculated flight is inconsistent.")
        }
        guard quote.withinTank else { throw CommandRejection(.unavailableRoute, "This flight exceeds tank range.") }
        guard sponsored || quote.feasibility == .feasible else {
            throw CommandRejection(.insufficientFuel, "Buy \(quote.fuelRequired - ship.fuel) more tank units to depart.")
        }

        let plan = try state.forecast(quote, catalog: catalog, offer: offer)
        if let issue = plan.contractIssue { throw issue }
        var manifest = plan.manifest
        if sponsored {
            manifest = FlightManifest(
                cargo: manifest.cargo, sponsoredFuel: plan.fuelToBuy,
                fuelValue: manifest.fuelValue - plan.topUpCost, fuelPurchases: ship.fuelPurchasesAtPort,
                forecastSales: manifest.forecastSales
            )
        }
        let delivery = offer?.payout(at: GameTime(elapsedSeconds: quote.arrivalElapsedSeconds))
            ?? (sponsored ? FlightManifest.sponsorshipPay : 0)
        _ = try checkedCredits(Int128(state.player.credits) + Int128(delivery))
        _ = try checkedCredits(Int128(state.ledger.cash.deliveries) + Int128(delivery))
        if offer != nil { _ = try checkedCredits(Int128(state.ledger.completedJobs) + 1) }

        ship.fuel = quote.projectedArrivalFuel
        let journeyID = JourneyID(rawValue: [
            "journey", String(state.currentTime.elapsedSeconds), id.rawValue,
            origin.rawValue, destination.rawValue, burn.rawValue,
        ].joined(separator: ":"))
        let arrival = GameTime(elapsedSeconds: quote.arrivalElapsedSeconds)
        state.activeJourney = ActiveJourney(
            ship: id, origin: origin, destination: destination, departedAt: state.currentTime, arrivesAt: arrival,
            id: journeyID, burnProfile: burn, fuelCommitted: quote.fuelRequired, projectedArrivalFuel: ship.fuel,
            phaseErrorRadians: quote.phaseErrorRadians, alignment: quote.alignment, manifest: manifest
        )
        state.player.currentStation = nil
        ship.fuelPurchasesAtPort = 0
        state.player.ownedShips[id] = ship
        state.board = FreightBoard()
        return .departed(journey: journeyID, ship: id, destination: destination, fuelCommitted: quote.fuelRequired, arrivesAt: arrival)
    }

    func advanceSegment(to time: GameTime, in state: inout GameState, catalog: GameCatalog) throws -> [GameEvent] {
        guard time >= state.currentTime else { throw CommandRejection(.timeCannotMoveBackward, "Time cannot run backward.") }
        guard state.currentTime >= .zero else { throw CommandRejection(.invalidState, "Invalid game clock.") }
        var events: [GameEvent] = []
        if let passage = state.passage {
            return try state.advancePassage(passage, to: time, catalog: catalog)
        }
        if let journey = state.activeJourney {
            guard valid(journey: journey, in: state, catalog: catalog) else {
                throw CommandRejection(.invalidState, "The ship and its voyage disagree.")
            }
            try state.advanceMarkets(to: min(time, journey.arrivesAt), catalog: catalog)
            guard time >= journey.arrivesAt else { return [] }
            try state.settle(journey, catalog: catalog)
            state.checkWatches(catalog: catalog)
            events.append(.arrived(
                journey: journey.id, ship: journey.ship, origin: journey.origin,
                destination: journey.destination, arrivedAt: journey.arrivesAt
            ))
        }
        try state.advanceDock(to: time, catalog: catalog)
        return events
    }

    private func valid(
        quote: TransferQuote,
        origin: StationID,
        destination: StationID,
        burnProfile: BurnProfile,
        ship: ShipState,
        departure: GameTime
    ) -> Bool {
        let (expectedArrival, arrivalOverflow) = departure.elapsedSeconds.addingReportingOverflow(
            quote.flightDurationSeconds
        )
        let efficientDepartureIsValid = quote.nextEfficientDepartureElapsedSeconds.map {
            $0 >= departure.elapsedSeconds
        } ?? true
        return quote.origin.rawValue == origin.rawValue
            && quote.destination.rawValue == destination.rawValue
            && quote.departureElapsedSeconds == departure.elapsedSeconds
            && quote.burnProfile == burnProfile
            && quote.flightDurationSeconds > 0
            && !arrivalOverflow
            && quote.arrivalElapsedSeconds == expectedArrival
            && quote.fuelRequired > 0
            && quote.projectedArrivalFuel == max(0, ship.fuel - quote.fuelRequired)
            && quote.projectedArrivalFuel >= 0
            && quote.projectedArrivalFuel <= ship.fuelCapacity
            && quote.phaseErrorRadians.isFinite
            && efficientDepartureIsValid
            && feasibilityIsConsistent(quote, ship: ship)
    }

    private func feasibilityIsConsistent(_ quote: TransferQuote, ship: ShipState) -> Bool {
        switch quote.feasibility {
        case .feasible:
            return quote.fuelRequired <= ship.fuel
                && quote.fuelRequired <= ship.fuelCapacity
        case .insufficientCurrentFuel:
            return quote.fuelRequired > ship.fuel
                && quote.fuelRequired <= ship.fuelCapacity
        case .exceedsTankCapacity:
            return quote.fuelRequired > ship.fuelCapacity
        case .invalidRequest:
            return true
        }
    }

    private func valid(journey: ActiveJourney, in state: GameState, catalog: GameCatalog) -> Bool {
        guard let ship = state.player.ownedShips[journey.ship] else { return false }
        let (fuelBeforeDeparture, fuelOverflow) = ship.fuel.addingReportingOverflow(
            journey.fuelCommitted
        )
        guard journey.id.rawValue.isEmpty == false,
              journey.departedAt.elapsedSeconds >= 0,
              journey.departedAt <= state.currentTime,
              state.currentTime < journey.arrivesAt,
              journey.origin != journey.destination,
              state.player.currentStation == nil,
              state.player.activeShip == journey.ship,
              ship.id == journey.ship,
              ship.fuel >= 0,
              ship.fuelCapacity >= 0,
              ship.fuel <= ship.fuelCapacity,
              catalog.stations[journey.origin]?.id == journey.origin,
              catalog.stations[journey.destination]?.id == journey.destination,
              journey.fuelCommitted > 0,
              let volume = try? catalog.checkedVolume(of: ship),
              volume <= ship.cargoCapacity, catalog.availableVolume(on: ship) >= journey.manifest.sealedUnits,
              (try? ship.manifest()) == journey.manifest.cargo,
              !journey.manifest.sponsored || journey.manifest.contract == nil,
              journey.manifest.contract.map({ $0.origin == journey.origin && $0.destination == journey.destination }) ?? true,
              journey.projectedArrivalFuel >= 0,
              journey.projectedArrivalFuel == ship.fuel,
              !fuelOverflow,
              fuelBeforeDeparture <= ship.fuelCapacity,
              journey.phaseErrorRadians.isFinite else {
            return false
        }
        return true
    }

    private func rejectionReason(for error: TransferPlanningError) -> CommandRejectionReason {
        switch error {
        case .notDocked, .unknownOrigin:
            return .wrongStation
        case .shipInTransit:
            return .shipInTransit
        case .unknownShip:
            return .unknownShip
        case .unknownDestination:
            return .unknownDestination
        case .sameDestination:
            return .sameDestination
        case .unavailableBurn:
            return .unavailableRoute
        case .inconsistentShip, .invalidCatalog, .invalidState:
            return .invalidState
        }
    }
}
