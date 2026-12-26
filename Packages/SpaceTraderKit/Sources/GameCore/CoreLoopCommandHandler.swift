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
            try next.admit(command, catalog: catalog)
            switch command {
            case .reviewSupply:
                try next.reviewSupply(catalog: catalog)
                return .supplyUpdated
            case .declineSupply(let id):
                try next.declineSupply(id)
                try next.beginCampaigns(catalog: catalog)
                return .supplyUpdated
            case .declineCampaign(let id, let step):
                try next.declineCampaign(id, step: step, catalog: catalog)
                return .supplyUpdated
            case .setPaused(let paused):
                next.orders.paused = paused
                if !paused, next.orders.active != nil {
                    events = try advanceSimulation(to: next.currentTime, in: &next, catalog: catalog)
                }
                return .clockPaused(next.isPaused)
            case .schedule(let instruction, let ship):
                try approve(instruction, ship: ship, in: &next, catalog: catalog)
                return .scheduled
            case .setAsideHeldRoute(let shown):
                // A route held for review after a stop has no authority.
                // Setting it aside walks away from exactly the route the
                // captain reviewed: nothing is flown, bought, signed or
                // sold, and the saved plan stays as it is.
                guard next.orders.active == nil, let held = next.orders.revision else {
                    throw CommandRejection(.invalidState, "There is no held route to set aside.")
                }
                guard held == shown else {
                    throw CommandRejection(.staleQuote, "The held route changed since you reviewed it. Review it again.")
                }
                next.orders.revision = nil
                next.orders.record(.cancelled, at: next.currentTime,
                                   "Held route set aside. Nothing was flown, bought, signed or sold. The saved plan is unchanged.",
                                   reason: .setAside)
                return .ordersCancelled
            case .cancelOrders:
                // A held route is set aside only as reviewed; see above.
                guard next.orders.active != nil else {
                    throw CommandRejection(.invalidState, "There are no pending orders.")
                }
                next.orders.cancel(at: next.currentTime, inFlight: next.isTravelling)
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
            case .saveFor(let model):
                return try next.saveFor(model, catalog: catalog)
            case .readCaptainLog:
                guard next.captain != nil else { throw CommandRejection(.invalidState, "No license on file.") }
                next.captain?.markRead()
                return .logRead
            case .sendPostcard:
                guard next.captain != nil else { throw CommandRejection(.invalidState, "No license on file.") }
                guard let registry = catalog.registry else { throw CommandRejection(.invalidState, "No registry.") }
                try next.captain?.post(at: next.currentTime, registry: registry)
                // The postcard can open a private commission a pack waits for.
                if !catalog.stories.isEmpty { try next.beginCampaigns(catalog: catalog) }
                return .postcardSent
            case .buy(let item, let quantity, let station, let ship):
                let receipt = try next.clear(.buy, item, quantity, at: station, ship: ship, catalog: catalog).receipt
                if case .bought(_, let bought, _) = receipt { next.absorbPurchase(item, bought, at: station, ship: ship) }
                return receipt
            case .sell(let item, let quantity, let station, let ship):
                return try next.clear(.sell, item, quantity, at: station, ship: ship, catalog: catalog).receipt
            case .sellArrivalCargo(let id, let bids, let settled):
                return try next.sellRemainder(of: id, accepting: bids, after: settled, catalog: catalog)
            case .surrender(let item, let quantity, let station, let ship):
                return try next.surrender(item, quantity: quantity, at: station, ship: ship, catalog: catalog)
            case .refuel(let units, let station, let ship):
                return try next.refuel(units, at: station, ship: ship, catalog: catalog)
            case .convertEdition(let edition, let ship):
                return try next.issue(edition, to: ship, catalog: catalog)
            case .customize(let ship, let name, let livery):
                return try next.customize(ship, name: name, livery: livery)
            case .service(let quote):
                return try next.service(quote, catalog: catalog)
            case .install(let quote):
                return try next.install(quote, catalog: catalog)
            case .refit(let fitting, let ship):
                return try next.refit(fitting, ship: ship, catalog: catalog)
            case .carryPassengers(let cabin, let burn, let cap, let ship):
                try next.checkPassengerOffer(cabin, catalog: catalog)
                return try depart(to: cabin.destination, burn: burn, ship: ship, cabin: cabin, fuelLimit: cap,
                                  in: &next, catalog: catalog)
            case .departVoyage(let selection, let ship):
                return try departVoyage(selection, ship: ship, in: &next, catalog: catalog)
            case .departItinerary(let itinerary, let ship):
                return try departItinerary(itinerary, ship: ship, in: &next, catalog: catalog)
            case .releaseFreight(let id, let ship):
                return try next.releaseFreight(id, ship: ship)
            case .scheduleItinerary(let itinerary, let legs, let ship):
                // Approve the first stops as orders; the rest stay with the plan.
                // The strict quote that authorized them is the approval check.
                let plan = try itineraryLegs(itinerary, count: legs, ship: ship, in: &next, catalog: catalog)
                try approve(.route(Array(plan.legs.prefix(legs))), ship: ship, followsPlan: true, checked: plan,
                            in: &next, catalog: catalog)
                return .scheduled
            case .editVoyagePlan(let itinerary, let ship, let revision):
                return try next.editVoyagePlan(itinerary, ship: ship, revision: revision, catalog: catalog)
            case .saveStandingPreset(let orders, let name, let replacing):
                return try next.saveStandingPreset(orders, name: name, replacing: replacing, catalog: catalog)
            case .deleteStandingPreset(let version):
                return try next.deleteStandingPreset(version)
            case .flyVoyagePlan(let ship, let revision):
                return try flyVoyagePlan(ship: ship, revision: revision, in: &next, catalog: catalog)
            case .approveVoyagePlan(let ship, let legs, let revision):
                let plan = try approvePlanLegs(legs, ship: ship, revision: revision, in: next, catalog: catalog)
                try approve(.route(Array(plan.legs.prefix(legs))), ship: ship, followsPlan: true, checked: plan,
                            in: &next, catalog: catalog)
                return .scheduled
            case .depart(let destination, let profile, let ship):
                return try depart(to: destination, burn: profile, ship: ship, in: &next, catalog: catalog)
            case .startBeltShift(let terms):
                return try signBelt(terms, in: &next, catalog: catalog)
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
                let receipt = try next.purchase(terms, catalog: catalog)
                // A newly registered model can satisfy `when.collected`.
                if !catalog.stories.isEmpty { try next.beginCampaigns(catalog: catalog) }
                return receipt
            case .book(let quote):
                return try next.book(quote, planner: planner, catalog: catalog)
            case .cancelPassage(let id):
                return try next.cancelPassage(id)
            case .advanceTime(let time):
                events = try advanceSimulation(to: time, in: &next, catalog: catalog)
                return .timeAdvanced(from: state.currentTime, to: next.currentTime)
            }
        }
        if transition.result.wasAccepted {
            if let revision = transition.state.orders.revision,
               transition.state.isTravelling ||
                (try? revision.check(in: transition.state, catalog: catalog, revision: true)) == nil {
                transition.state.orders.revision = nil
            }
            transition.state.checkWatches(catalog: catalog)
            transition.report = SimulationReport(from: state, to: transition.state, arrivals: events, catalog: catalog)
        }
        return transition
    }

    func depart(
        to destination: StationID, burn: BurnProfile, ship id: ShipID,
        offer: FreightOffer? = nil, sponsored: Bool = false, cabin: CabinReservation? = nil,
        fuelLimit: Int? = nil, spareCargo: SpareCargoDisposition? = nil, exactSale: Bool = true,
        in state: inout GameState, catalog: GameCatalog
    ) throws -> CommandReceipt {
        var ship = try state.dockedShip(id, at: state.player.currentStation)
        guard let origin = state.player.currentStation, state.currentTime >= .zero else { throw CommandRejection.arithmetic }
        let quote: TransferQuote
        do {
            quote = try planner.quote(
                destination: destination, burnProfile: burn, ship: id, state: state,
                catalog: catalog, sealedCrate: sponsored, cabin: cabin
            )
        } catch let error as TransferPlanningError {
            throw CommandRejection(rejectionReason(for: error), "Unable to chart this transfer.")
        }
        guard valid(quote: quote, origin: origin, destination: destination, burnProfile: burn, ship: ship, departure: state.currentTime) else {
            throw CommandRejection(.invalidState, "The calculated flight is inconsistent.")
        }
        guard quote.withinTank else { throw CommandRejection(.unavailableRoute, "This flight exceeds tank range.") }
        // Every launch path keeps signed through freight deliverable: a
        // flight that lands after a job's deadline would drop it in transit.
        let landing = GameTime(elapsedSeconds: quote.arrivalElapsedSeconds)
        if let late = ship.consignments.filter({ $0.dueAt < landing }).min(by: { $0.dueAt < $1.dueAt }) {
            throw CommandRejection(.deadlineMissed, "\(late.offer.lane.name) is due before this flight lands. Release it at this berth or choose a faster flight.")
        }
        guard sponsored || fuelLimit != nil || quote.feasibility == .feasible else {
            throw CommandRejection(.insufficientFuel, "Buy \(quote.fuelRequired - ship.fuel) more tank units to depart.")
        }

        // Older commands keep their recorded estimates: a cabin bought with
        // a fuel limit keeps its hold, every other flight prices the whole
        // spare hold. `.departVoyage` and orders pass the captain's choice.
        let disposition = spareCargo ?? (cabin != nil && fuelLimit != nil ? .keep : .sell)
        let plan = try state.forecast(quote, catalog: catalog, offer: offer, cabin: cabin, spareCargo: disposition)
        // An explicit sale launches only if every named unit can clear. A
        // projection prices what the buyer takes; the plan flags the rest.
        if exactSale, let units = disposition.units, plan.manifest.plannedSale != units {
            throw CommandRejection(.staleQuote, "The destination can no longer take every unit you chose to sell. Review the sale.")
        }
        if let issue = plan.contractIssue { throw issue }
        if let fuelLimit {
            guard plan.topUpCost <= fuelLimit else {
                throw CommandRejection(.staleQuote, "Fuel now costs \(plan.topUpCost) cr. Review the new fare and fuel quote.")
            }
            if plan.fuelToBuy > 0 {
                _ = try state.refuel(plan.fuelToBuy, at: origin, ship: id, catalog: catalog)
                ship = try state.dockedShip(id, at: origin)
            }
        }
        var manifest = plan.manifest
        if sponsored {
            manifest = FlightManifest(
                cargo: manifest.cargo, sponsoredFuel: plan.fuelToBuy,
                fuelValue: manifest.fuelValue - plan.topUpCost, fuelPurchases: ship.fuelPurchasesAtPort,
                forecastSales: manifest.forecastSales, keepExtras: manifest.keepExtras
            )
        }
        // A combined flight settles the job and every party, each once.
        let delivery = try checkedCredits(
            Int128(offer?.payout(at: GameTime(elapsedSeconds: quote.arrivalElapsedSeconds)) ?? 0)
                + Int128(manifest.passengers?.payout ?? 0) + Int128(sponsored ? FlightManifest.sponsorshipPay : 0)
                + Int128(manifest.forecastThroughPayment)
        )
        _ = try checkedCredits(Int128(state.player.credits) + Int128(delivery))
        _ = try checkedCredits(Int128(state.ledger.cash.deliveries) + Int128(delivery))
        if offer != nil { _ = try checkedCredits(Int128(state.ledger.completedJobs) + 1) }

        let journey = ship.launch(quote, manifest: manifest)
        state.activeJourney = journey
        state.player.currentStation = nil
        state.player.ownedShips[id] = ship
        state.board = FreightBoard()
        return .departed(journey: journey.id, ship: id, destination: destination,
                         fuelCommitted: journey.fuelCommitted, arrivesAt: journey.arrivesAt)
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

extension GameState {
    /// The checks every command passes before it runs: a consistent berth
    /// and flight, a signed license, and running orders that are intact
    /// and allow this command.
    func admit(_ command: GameCommand, catalog: GameCatalog) throws {
        try checkLocations(catalog: catalog)
        if needsLicense(in: catalog) {
            guard case .signLicense = command else {
                throw CommandRejection(.invalidState, "Sign your merchant license before starting the clock.")
            }
        }
        if orders.active != nil {
            try checkOrders(catalog: catalog)
            guard command.compatibleWithOrders else {
                throw CommandRejection(.invalidState, "Cancel the active orders before changing ship or cargo.")
            }
        }
    }
}
