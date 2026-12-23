import Foundation
import OrbitalMechanics

/// The quote used by the orders desk is also the actual departure candidate.
/// Rebuild at each stop from public information, never tomorrow's random seed.
public struct StandingQuote: Sendable {
    public let plan: LoadPlan
    public let spent, serviceCost: Int
    public var net: Int { plan.forecast.net - serviceCost }
    public let leg: ScheduledLeg
}

public extension GameTransferPlanner {
    func nextStandingLoad(_ line: StandingOrders, from state: GameState, catalog: GameCatalog) throws -> StandingQuote {
        try line.validate(in: catalog)
        guard let ship = state.player.boardedShip, let port = state.player.currentStation,
              !state.isTravelling, let station = catalog.stations[port] else {
            throw CommandRejection(.wrongStation, "Dock and board a ship to start a line.")
        }
        guard ship.lots.isEmpty else {
            throw CommandRejection(.cargoFull, "Clear your hold first. Existing cargo is never sold automatically.")
        }
        guard line.otherPort == nil || port == line.home || port == line.otherPort else {
            throw CommandRejection(.wrongStation, "Start at one of the two approved ports.")
        }
        guard line.fuelReserve < ship.fuelCapacity else {
            throw CommandRejection(.insufficientFuel, "Reduce the arrival reserve to leave room for a burn.")
        }
        if line.work == .passengers, (catalog.hulls[ship.hull]?.passengerSeats ?? 0) == 0 {
            throw CommandRejection(.incompatibleHull, "Choose a ship with a passenger berth.")
        }
        var sample = state
        sample.orders = CaptainOrders()
        let service = try sample.serviceForDeparture(line, ship: ship.id, catalog: catalog)
        guard service <= line.maximumSpend, sample.player.credits >= line.cashReserve else {
            throw CommandRejection(.insufficientCredits, "Service would exceed the cap or use protected cash.")
        }
        let budget = min(line.maximumSpend - service, sample.player.credits - line.cashReserve)
        sample.player.credits = budget
        let freight = line.work == .freight || line.work == .mixed
        let spot = line.work == .market || line.work == .mixed
        let cabins = line.work == .passengers || line.work == .mixed
        let desk = FreightDesk(state: sample, catalog: catalog, planner: self, windows: false,
                               destinations: line.destinations(from: port))
        let jobs = freight ? desk.jobs.filter {
            $0.offer.eventID == nil && $0.offer.commission == nil && $0.offer.lane.passenger == nil &&
                catalog.construction(for: $0.offer.lane) == nil
        } : []
        let loads = desk.singleLoads(using: jobs, spot: spot, cabins: cabins, includeSingleSeat: true, reserve: line.fuelReserve)
        func cost(_ plan: LoadPlan) -> Int? {
            let required = plan.forecast.quote.fuelRequired
            guard required <= ship.fuelCapacity - line.fuelReserve else { return nil }
            let units = max(0, required + line.fuelReserve - ship.fuel)
            let price = Int128(plan.cost) + Int128(units) * Int128(station.services.propellantUnitPrice)
            return price <= Int128(budget) ? Int(price) : nil
        }
        let funded = loads.filter { plan in
            plan.affordable && plan.waitSeconds == 0 && plan.forecast.unsold == 0 &&
                line.work.accepts(plan.forecast.manifest) && cost(plan) != nil
        }
        let eligible = funded.filter { Int128($0.forecast.net) >= Int128(line.minimumNet) + Int128(service) }
        let advice = TradeAdvice(eligible, ledger: state.ledger)
        guard let winner = advice.ranked(line.priority, immediate: true).first, let spend = cost(winner) else {
            if let best = funded.map(\.forecast.net).max() {
                throw CommandRejection(.staleQuote, "Best net \(best - service) cr, below your \(line.minimumNet) cr floor.")
            }
            let scope = line.destinations(from: port)?.first.flatMap { catalog.stations[$0]?.displayName }
            throw CommandRejection(.offerUnavailable, "No eligible load\(scope.map { " to " + $0 } ?? "") with \(budget) cr available and \(line.fuelReserve) fuel in reserve.")
        }
        var leg = ScheduledLeg(plan: winner)
        leg.maximumSpend = budget
        leg.fuelReserve = line.fuelReserve
        if winner.isSpot {
            // Protect the approved net, not the best bid we happened to see
            // today. Sell only the complete load at or above that floor.
            let payload = winner.forecast.manifest
            leg.minimumSpotProceeds = try checkedCredits(Int128(line.minimumNet) + Int128(service)
                + Int128(payload.fuelValue) + Int128(payload.fees) + Int128(payload.basis))
        }
        return StandingQuote(plan: winner, spent: spend + service, serviceCost: service, leg: leg)
    }
}

private extension GameState {
    mutating func serviceForDeparture(_ line: StandingOrders, ship: ShipID, catalog: GameCatalog) throws -> Int {
        guard line.service, let vessel = player.boardedShip, vessel.condition < ShipWear.reserve else { return 0 }
        let repair = try serviceQuote(for: ship, catalog: catalog)
        _ = try service(repair, catalog: catalog)
        return repair.cost
    }
}

extension CoreLoopCommandHandler {
    func processStanding(_ run: OrderRun, terms: StandingOrders, after flight: ActiveJourney?,
                         in state: inout GameState, catalog: GameCatalog) throws {
        switch run.phase {
        case .flying(let journey, _):
            // The landing settled in this very step; its receipt is the latest.
            guard let flight, flight.id == journey, flight.ship == run.ship, state.currentTime == flight.arrivesAt,
                  let receipt = state.ledger.latest, receipt.id == journey else {
                throw CommandRejection(.invalidState, "No receipt for the last standing departure.")
            }
            return try settleStanding(run, terms: terms, receipt: receipt, in: &state, catalog: catalog)
        case .seekingLoad(_, let next):
            if next > state.currentTime { return }
        case .ready:
            break
        case .holdingDeparture, .holdingSale, .review:
            throw CommandRejection(.invalidState, "Standing orders cannot run from this phase.")
        }
        let end = run.issued.addingDays(TradeInstruction.maximumRouteDays)
        var trial = state
        let flight: ActiveJourney, candidate: StandingQuote, service: Int, spent: Int
        // Only the quote, dispatch and the run's accounting are tried here,
        // each refusal waiting or stopping as beta 23 did; the lifecycle
        // transition is outside, so a broken invariant fails the command.
        do {
            let quote = try planner.nextStandingLoad(terms, from: state, catalog: catalog)
            let repair = try trial.serviceForDeparture(terms, ship: run.ship, catalog: catalog)
            try dispatch(quote.leg, ship: run.ship, in: &trial, catalog: catalog, enforceLimits: true)
            guard let flown = trial.activeJourney, flown.arrivesAt <= end else {
                throw CommandRejection(.deadlineMissed, "The next arrival falls outside the 50-year authorization.")
            }
            let cost = state.player.credits - trial.player.credits
            guard cost == quote.spent, cost <= terms.maximumSpend, trial.player.credits >= terms.cashReserve,
                  repair == quote.serviceCost, terms.work.accepts(flown.manifest),
                  flown.manifest.forecastNet == quote.plan.forecast.net, quote.net >= terms.minimumNet else {
                throw CommandRejection(.staleQuote, "The departure no longer meets your spending or profit limits.")
            }
            guard var summary = trial.orders.standing else { throw CommandRejection.arithmetic }
            summary.serviceCost = try checkedCredits(Int128(summary.serviceCost) + Int128(repair))
            summary.currentService = repair
            summary.net = Int(clamping: Int128(summary.net) - Int128(repair))
            trial.orders.standing = summary
            (flight, candidate, service, spent) = (flown, quote, repair, cost)
        } catch let issue as CommandRejection {
            let now = state.currentTime
            let start = run.waitingSince ?? now
            let cutoff = min(end, start.addingDays(terms.waitDays))
            if now < cutoff && [.offerUnavailable, .staleQuote, .insufficientStock].contains(issue.reason) {
                try state.orders.transitionActive { try $0.seekLoad(since: start, next: min(cutoff, now.addingDays(PassengerOffer.shiftDays))) }
                if run.waitingSince == nil {
                    state.orders.record(.waiting, at: now, "\(issue.message) Checking for up to \(terms.waitDays) days.")
                }
                return
            }
            state.orders.stop(at: now, "\(issue.message) No departure charge.")
            return
        }
        try trial.orders.transitionActive { try $0.depart(on: flight.id) }
        let destination = catalog.stations[flight.destination]?.displayName ?? flight.destination.rawValue
        let cargo = candidate.plan.purchases.map {
            "\($0.quantity) × " + (catalog.commodities[$0.commodity]?.displayName ?? "cargo")
        }.first ?? "\(flight.manifest.passengerCount) passengers"
        let repaired = service > 0 ? " Service \(service) cr." : ""
        trial.checkWatches(catalog: catalog)
        trial.orders.record(.departed, at: state.currentTime,
                            "Run \(run.index + 1)/\(terms.trips) · \(cargo) to \(destination).\(repaired) Forecast \(candidate.net) cr.",
                            credits: -spent)
        state = trial
    }

    private func settleStanding(_ run: OrderRun, terms: StandingOrders, receipt: VoyageReceipt,
                                in state: inout GameState, catalog: GameCatalog) throws {
        let flight = receipt.journey
        let port = catalog.stations[flight.destination]?.displayName ?? flight.destination.rawValue
        let label = "Run \(run.index + 1)/\(terms.trips) · \(port)."
        let service = state.orders.standing?.currentService ?? 0
        state.orders.standing?.currentService = 0
        var settled = state
        if flight.manifest.contract == nil && flight.manifest.passengers == nil {
            // The captain can sell later if a new shock puts the landing bid
            // below the floor. Never roll back an actual intercept.
            let load = flight.manifest
            let floor = try checkedCredits(Int128(terms.minimumNet) + Int128(service)
                + Int128(load.fuelValue) + Int128(load.fees) + Int128(load.basis))
            let leg = ScheduledLeg(origin: flight.origin, destination: flight.destination, burn: flight.burnProfile,
                                   departure: flight.departedAt, latestDeparture: flight.departedAt,
                                   maximumSpend: terms.maximumSpend, minimumSpotProceeds: floor,
                                   spareCargo: .selling(load.plannedSale))
            do {
                try sellExtras(leg, ship: run.ship, in: &settled, catalog: catalog, enforceLimits: true)
            } catch let issue as CommandRejection {
                state.orders.stop(at: state.currentTime, "\(label) \(issue.message) Cargo kept aboard.",
                                  realizedNet: receipt.realizedNet)
                return
            }
        }
        guard let actual = settled.ledger.latest else { throw CommandRejection.arithmetic }
        let revenue = try checkedCredits(Int128(receipt.deliveryPayment) + Int128(settled.player.credits - state.player.credits))
        state = settled
        state.checkWatches(catalog: catalog)
        guard state.player.boardedShip?.lots.isEmpty == true, Int128(actual.realizedNet) >= Int128(terms.minimumNet) + Int128(service) else {
            state.orders.stop(at: state.currentTime, "\(label) Settlement below the authorized floor. Review your hold.",
                              credits: revenue, realizedNet: actual.realizedNet)
            return
        }
        let funded = terms.stopAtCash.map { state.player.credits >= $0 } ?? false
        let finished = funded || run.index + 1 == terms.trips
        let result = funded ? "Cash target reached · \(state.player.credits) cr." : (finished ? "Standing orders complete." : "Docked.")
        state.orders.record(.arrived, at: state.currentTime, "\(label) \(result) Net \(actual.realizedNet - service) cr.",
                            credits: revenue, realizedNet: actual.realizedNet)
        if finished {
            if funded {
                let receipt = state.orders.latest
                state.orders.standing?.end = receipt
            }
            state.orders.active = nil
            state.orders.paused = true
        } else {
            try state.orders.transitionActive { try $0.advance() }
        }
    }
}

/// Scope the preview to the next run and a possible return. No choices,
/// unpublished editions or forecasts of years of guaranteed profit.
public extension GameTransferPlanner {
    func standingPreview(_ line: StandingOrders, from state: GameState, catalog: GameCatalog) throws
        -> (first: StandingQuote, returning: StandingQuote?) {
        if let goal = line.stopAtCash, state.player.credits >= goal {
            throw CommandRejection(.invalidQuantity, "Already at the cash target. Clear it to keep trading.")
        }
        let first = try nextStandingLoad(line, from: state, catalog: catalog)
        guard line.otherPort != nil, line.trips > 1, let ship = state.player.activeShip else { return (first, nil) }
        var start = state
        _ = try start.serviceForDeparture(line, ship: ship, catalog: catalog)
        let arrival = try project(first.leg, from: start, catalog: catalog).arrival
        if let goal = line.stopAtCash, arrival.player.credits >= goal { return (first, nil) }
        return (first, try? nextStandingLoad(line, from: arrival, catalog: catalog))
    }
}
