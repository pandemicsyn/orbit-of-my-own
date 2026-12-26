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

/// Why a standing line found nothing to fly from this dock.
public enum StandingShortfall: Codable, Equatable, Sendable {
    /// Funded departures exist, but the best nets `bestNet` after service,
    /// below the line's `floor`.
    case belowFloor(bestNet: Int, floor: Int)
    /// Nothing the line approves leaves now within the budget and reserve.
    case noEligibleLoad(destination: StationID?, budget: Int, fuelReserve: Int)
}

/// Every departure a standing line could take from this dock, in the order
/// the line would choose them. Read-only: nothing is bought, serviced,
/// signed or sold, and only the first is what the line flies.
public struct StandingSearch: Sendable {
    public let line: StandingOrders
    /// The repair the line would pay before departing.
    public let serviceCost: Int
    /// What goods and propellant may cost after service and protected cash.
    public let budget: Int
    public let decision: LoadDecision
    private let propellantPrice: Int
    /// The boarded hull after any service, as the decision checked it.
    private let ship: ShipState
    /// A fixed line's next port; nil for open routing.
    private let destination: StationID?
    private let destinationName: String?

    fileprivate init(line: StandingOrders, serviceCost: Int, budget: Int, decision: LoadDecision,
                     propellantPrice: Int, ship: ShipState, destination: StationID?, destinationName: String?) {
        self.line = line
        self.serviceCost = serviceCost
        self.budget = budget
        self.decision = decision
        self.propellantPrice = propellantPrice
        self.ship = ship
        self.destination = destination
        self.destinationName = destinationName
    }

    /// Eligible departures, best first for the line's priority.
    public var departures: [LoadPlan] { decision.ranked }

    /// Nil when the line has a departure.
    public var shortfall: StandingShortfall? {
        departures.isEmpty ? missing : nil
    }

    private var missing: StandingShortfall {
        if let best = decision.bestFundedNet {
            return .belowFloor(bestNet: best - serviceCost, floor: line.minimumNet)
        }
        return .noEligibleLoad(destination: destination, budget: budget, fuelReserve: line.fuelReserve)
    }

    /// What one of `departures` would spend here: goods, propellant to keep
    /// the reserve, and service. Nil for any other plan.
    public func spend(_ plan: LoadPlan) -> Int? {
        guard departures.contains(plan),
              let goods = plan.departureSpend(ship: ship, reserve: line.fuelReserve, propellantPrice: propellantPrice),
              goods <= Int128(budget) else { return nil }
        return Int(goods) + serviceCost
    }

    /// The order's quote for one of `departures`: what it spends here,
    /// service included, and the leg it would schedule.
    public func quote(_ plan: LoadPlan) throws -> StandingQuote {
        guard let spent = spend(plan) else {
            throw CommandRejection(.invalidState, "That departure is not one this line may take.")
        }
        var leg = ScheduledLeg(plan: plan)
        leg.maximumSpend = budget
        leg.fuelReserve = line.fuelReserve
        if plan.isSpot {
            // Protect the approved net, not the best bid we happened to see
            // today. Sell only the complete load at or above that floor.
            let payload = plan.forecast.manifest
            leg.minimumSpotProceeds = try checkedCredits(Int128(line.minimumNet) + Int128(serviceCost)
                + Int128(payload.fuelValue) + Int128(payload.fees) + Int128(payload.basis))
        }
        return StandingQuote(plan: plan, spent: spent, serviceCost: serviceCost, leg: leg)
    }

    /// The departure the line flies, or why there is none.
    public func best() throws -> StandingQuote {
        if let winner = departures.first { return try quote(winner) }
        switch missing {
        case .belowFloor(let best, let floor):
            throw CommandRejection(.staleQuote, "Best net \(best) cr, below your \(floor) cr floor.")
        case .noEligibleLoad(_, let budget, let reserve):
            throw CommandRejection(.offerUnavailable, "No eligible load\(destinationName.map { " to " + $0 } ?? "") with \(budget) cr available and \(reserve) fuel in reserve.")
        }
    }
}

public extension GameTransferPlanner {
    func nextStandingLoad(_ line: StandingOrders, from state: GameState, catalog: GameCatalog) throws -> StandingQuote {
        try standingChoice(line, from: state, catalog: catalog).quote
    }

    /// Every departure `line` may take from this dock now, ranked, with the
    /// reason each other candidate was refused. Throws only when the line
    /// cannot start here at all.
    func standingDepartures(_ line: StandingOrders, from state: GameState, catalog: GameCatalog) throws -> StandingSearch {
        try line.validate(in: catalog)
        guard let ship = state.player.boardedShip, let port = state.player.currentStation,
              !state.isTravelling, let station = catalog.stations[port] else {
            throw CommandRejection(.wrongStation, "Dock and board a ship to start a line.")
        }
        guard ship.lots.isEmpty else {
            throw CommandRejection(.cargoFull, "Clear your hold first. Existing cargo is never sold automatically.")
        }
        guard line.routePorts?.contains(port) ?? true else {
            throw CommandRejection(.wrongStation, line.circuitStops == nil
                ? "Start at one of the two approved ports." : "This port is not on the circuit.")
        }
        guard line.fuelReserve < ship.fuelCapacity else {
            throw CommandRejection(.insufficientFuel, "Reduce the arrival reserve to leave room for a burn.")
        }
        if line.work == .passengers, (catalog.hulls[ship.hull]?.passengerSeats(on: ship) ?? 0) == 0 {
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
        let destinations = line.destinations(from: port)
        let desk = FreightDesk(state: sample, catalog: catalog, planner: self, windows: false, destinations: destinations)
        let decision = desk.decide(.standing(line), criteria: .standing(line, budget: budget, service: service),
                                   priority: line.priority, ledger: state.ledger)
        // A circuit never skips or reorders a stop: every departure it may
        // take goes to the next port in its declared order. A running line
        // that met any other stops at once with this reason, flying nowhere.
        if line.circuitStops != nil, let next = line.nextPort(from: port),
           decision.ranked.contains(where: { $0.destination != next }) {
            throw CommandRejection(.invalidState, "A circuit departure must fly to its next stop.")
        }
        return StandingSearch(line: line, serviceCost: service, budget: budget, decision: decision,
                              propellantPrice: station.services.propellantUnitPrice,
                              ship: sample.player.boardedShip ?? ship,
                              destination: destinations?.first, destinationName: destinations?.first.flatMap { catalog.stations[$0]?.displayName })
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
        // A circuit leaves the port its run index names, or the state is
        // inconsistent: fail the command rather than wait, stop or skip.
        let origin = terms.circuitStops == nil ? nil : terms.origin(ofRun: run.index)
        if let origin, state.isTravelling || state.player.currentStation != origin {
            throw CommandRejection(.invalidState, "The circuit is not docked at its next stop.")
        }
        let end = run.issued.addingDays(TradeInstruction.maximumRouteDays)
        var trial = state
        let flight: ActiveJourney, candidate: StandingQuote, service: Int, spent: Int
        // Set when the search itself found nothing to fly: the typed cause
        // of a wait or stop, rather than its wording.
        var shortfall: StandingShortfall?
        var found: StandingSearch?
        // Only the quote, dispatch and the run's accounting are tried here,
        // each refusal waiting or stopping as beta 23 did; the lifecycle
        // transition is outside, so a broken invariant fails the command.
        do {
            let search = try planner.standingDepartures(terms, from: state, catalog: catalog)
            shortfall = search.shortfall
            found = search
            let quote = try planner.standingQuote(search, from: state, catalog: catalog,
                                                  flightsLeft: terms.trips - run.index, until: end)
            let repair = try trial.serviceForDeparture(terms, ship: run.ship, catalog: catalog)
            try dispatch(quote.leg, ship: run.ship, in: &trial, catalog: catalog, enforceLimits: true)
            guard let flown = trial.activeJourney, flown.arrivesAt <= end else {
                throw CommandRejection(.deadlineMissed, "The next arrival falls outside the 50-year authorization.")
            }
            let cost = state.player.credits - trial.player.credits
            guard cost == quote.spent, cost <= terms.maximumSpend, trial.player.credits >= terms.cashReserve,
                  repair == quote.serviceCost, terms.accepts(flown.manifest, in: catalog),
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
            // Only when the search itself found no paying load may a line
            // with an allowance fly empty instead; see StandingRepositioning.
            var declined = ""
            if shortfall != nil, let search = found, terms.repositionBudget != nil {
                guard let why = try repositionStanding(run, terms: terms, search: search, in: &state, catalog: catalog) else { return }
                declined = " No empty hop: \(why.message)"
            }
            let now = state.currentTime
            let start = run.waitingSince ?? now
            let cutoff = min(end, start.addingDays(terms.waitDays))
            let why: OrderReason = shortfall.map { .noDeparture($0) } ?? .departureRefused(issue.reason)
            let waits = now < cutoff && [.offerUnavailable, .staleQuote, .insufficientStock].contains(issue.reason)
            if let port = state.player.currentStation {
                state.orders.standing?.noteMiss(why, since: start, at: now, port: port, run: run.index, waiting: waits)
            }
            if waits {
                try state.orders.transitionActive { try $0.seekLoad(since: start, next: min(cutoff, now.addingDays(PassengerOffer.shiftDays))) }
                if run.waitingSince == nil {
                    state.orders.record(.waiting, at: now, "\(issue.message)\(declined) Checking for up to \(terms.waitDays) days.", reason: why)
                }
                return
            }
            state.orders.stop(at: now, "\(issue.message)\(declined) No departure charge.", reason: why)
            return
        }
        if let origin, flight.origin != origin || flight.destination != terms.nextPort(from: origin) {
            throw CommandRejection(.invalidState, "A circuit departure must fly to its next stop.")
        }
        try trial.orders.transitionActive { try $0.depart(on: flight.id) }
        let destination = catalog.stations[flight.destination]?.displayName ?? flight.destination.rawValue
        var cargo = candidate.plan.purchases.map {
            "\($0.quantity) × " + (catalog.commodities[$0.commodity]?.displayName ?? "cargo")
        }.first ?? Self.travelers(flight.manifest.passengerCount)
        if let job = flight.manifest.contract, let party = flight.manifest.passengers {
            // A combined departure names the job's goods and the parties.
            let goods = catalog.commodities[job.commodity]?.displayName ?? "cargo"
            cargo = "\(job.quantity) × \(goods) and \(Self.travelers(party.booking.seats))"
        }
        let repaired = service > 0 ? " Service \(service) cr." : ""
        trial.checkWatches(catalog: catalog)
        trial.orders.record(.departed, at: state.currentTime,
                            "Run \(run.index + 1)/\(terms.trips) · \(cargo) to \(destination).\(repaired) Forecast \(candidate.net) cr.",
                            money: .departure(cash: -spent, service: service),
                            flight: .departed(flight.id, destination: flight.destination, forecastNet: candidate.net))
        trial.orders.standing?.noteDeparture(at: state.currentTime)
        state = trial
    }

    private static func travelers(_ count: Int) -> String {
        count == 1 ? "1 passenger" : "\(count) passengers"
    }

    private func settleStanding(_ run: OrderRun, terms: StandingOrders, receipt: VoyageReceipt,
                                in state: inout GameState, catalog: GameCatalog) throws {
        let flight = receipt.journey
        let port = catalog.stations[flight.destination]?.displayName ?? flight.destination.rawValue
        let label = "Run \(run.index + 1)/\(terms.trips) · \(port)."
        let service = state.orders.standing?.currentService ?? 0
        state.orders.standing?.currentService = 0
        let landed = state.currentTime
        state.orders.standing?.noteLanding(flight, run: run.index, at: landed)
        if let hop = state.orders.standing?.repositioning?.last, hop.journey == flight.id, !hop.landed {
            return try settleEmptyLeg(run, terms: terms, receipt: receipt, service: service, in: &state, catalog: catalog)
        }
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
                state.orders.standing?.noteMiss(.saleRefused(issue.reason), since: landed, at: landed,
                                                port: flight.destination, run: run.index, waiting: false)
                state.orders.stop(at: state.currentTime, "\(label) \(issue.message) Cargo kept aboard.",
                                  money: .arrival(receipt), reason: .saleRefused(issue.reason),
                                  flight: .landed(flight.id), realizedNet: receipt.realizedNet)
                return
            }
        }
        guard let actual = settled.ledger.latest else { throw CommandRejection.arithmetic }
        let spot = settled.player.credits - state.player.credits
        _ = try checkedCredits(Int128(receipt.deliveryPayment) + Int128(spot))
        let money = OrderMoney.arrival(receipt, spot: spot)
        state = settled
        state.checkWatches(catalog: catalog)
        let cleared = state.player.boardedShip?.lots.isEmpty == true
        guard cleared, Int128(actual.realizedNet) >= Int128(terms.minimumNet) + Int128(service) else {
            let net = Int(clamping: Int128(actual.realizedNet) - Int128(service))
            let why: OrderReason = cleared ? .settledBelowFloor(net: net, floor: terms.minimumNet) : .holdNotCleared
            state.orders.standing?.noteMiss(why, since: landed, at: landed,
                                            port: flight.destination, run: run.index, waiting: false)
            state.orders.stop(at: state.currentTime, "\(label) Settlement below the authorized floor. Review your hold.",
                              money: money, reason: why,
                              flight: .landed(flight.id), realizedNet: actual.realizedNet)
            return
        }
        let funded = terms.stopAtCash.map { state.player.credits >= $0 } ?? false
        let finished = funded || run.index + 1 == terms.trips
        let result = funded ? "Cash target reached · \(state.player.credits) cr." : (finished ? "Standing orders complete." : "Docked.")
        let ended: OrderReason? = funded ? terms.stopAtCash.map { .cashTarget(cash: state.player.credits, goal: $0) }
            : (finished ? .flightsComplete(terms.trips) : nil)
        state.orders.record(.arrived, at: state.currentTime, "\(label) \(result) Net \(actual.realizedNet - service) cr.",
                            money: money, reason: ended, flight: .landed(flight.id), realizedNet: actual.realizedNet)
        if finished {
            if funded {
                let receipt = state.orders.latest
                state.orders.standing?.end = receipt
                state.orders.standing?.noteEnd()
            }
            state.orders.finish()
        } else {
            try state.orders.transitionActive { try $0.advance() }
        }
    }
}

/// Scope the preview to the next run and what follows it. No choices,
/// unpublished editions or forecasts of years of guaranteed profit.
public extension GameTransferPlanner {
    func standingPreview(_ line: StandingOrders, from state: GameState, catalog: GameCatalog) throws -> StandingPreview {
        if let goal = line.stopAtCash, state.player.credits >= goal {
            throw CommandRejection(.invalidQuantity, "Already at the cash target. Clear it to keep trading.")
        }
        try line.checkCircuitStart(at: state.player.currentStation)
        let choice = try standingChoice(line, from: state, catalog: catalog)
        var preview = try standingPreview(line, first: choice.quote, from: state, catalog: catalog)
        preview.weighing = choice.weighing
        return preview
    }

    private func standingPreview(_ line: StandingOrders, first: StandingQuote, from state: GameState,
                                 catalog: GameCatalog) throws -> StandingPreview {
        // A fixed line flies on after its first landing: back for a
        // two-port line, to the next stop for a circuit. One flight, or
        // open routing, ends or chooses its next port there instead.
        let returns = line.routePorts != nil && line.trips > 1
        let ends: StandingNext = line.trips > 1 ? .openRouting : .singleFlight
        guard returns || line.stopAtCash != nil else { return StandingPreview(first: first, next: ends) }
        let arrival: GameState
        if returns {
            guard let ship = state.player.activeShip else {
                throw CommandRejection(.wrongStation, "Dock and board a ship to start a line.")
            }
            var start = state
            _ = try start.serviceForDeparture(line, ship: ship, catalog: catalog)
            arrival = try project(first.leg, from: start, catalog: catalog).arrival
        } else {
            // Only to show whether the first landing reaches the target, as
            // settlement checks it before the trip count: a projection it
            // cannot make never blocks a line beta 23 previewed without one.
            var start = state
            guard let ship = state.player.activeShip,
                  (try? start.serviceForDeparture(line, ship: ship, catalog: catalog)) != nil,
                  let projected = try? project(first.leg, from: start, catalog: catalog).arrival else {
                return StandingPreview(first: first, next: ends)
            }
            arrival = projected
        }
        // The landing that reaches the target pauses the line there, so a
        // return is neither searched for nor missing.
        if let goal = line.stopAtCash, arrival.player.credits >= goal {
            return StandingPreview(first: first, next: .cashTarget(cash: arrival.player.credits, goal: goal))
        }
        guard returns else { return StandingPreview(first: first, next: ends) }
        do {
            let search = try standingReturnSearch(line, at: arrival, from: state, catalog: catalog)
            if let shortfall = search.shortfall { return StandingPreview(first: first, next: .noReturn(shortfall)) }
            return StandingPreview(first: first, next: .returning(try search.best()))
        } catch {
            return StandingPreview(first: first, next: .returnRefused((error as? CommandRejection) ?? .arithmetic))
        }
    }
}
