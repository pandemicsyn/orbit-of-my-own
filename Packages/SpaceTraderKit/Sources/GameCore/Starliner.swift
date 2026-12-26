import Foundation
import OrbitalMechanics

public struct StarlinerService: Codable, Equatable, Sendable {
    public let a: StationID
    public let b: StationID
    public let intervalDays: Int
    public let fare: Int

    public init(_ a: StationID, _ b: StationID, every days: Int, fare: Int) {
        self.a = a
        self.b = b
        intervalDays = days
        self.fare = fare
    }

    public func otherEnd(from port: StationID) -> StationID? {
        if port == a { return b }
        if port == b { return a }
        return nil
    }
}

public struct PassengerLeg: Codable, Equatable, Sendable {
    public let flight: TransferQuote
    public let fare: Int
    public var origin: StationID { StationID(rawValue: flight.origin.rawValue) }
    public var destination: StationID { StationID(rawValue: flight.destination.rawValue) }
    public var departure: GameTime { GameTime(elapsedSeconds: flight.departureElapsedSeconds) }
    public var arrival: GameTime { GameTime(elapsedSeconds: flight.arrivalElapsedSeconds) }
}

/// The first leg is required, including in decoded saves. A ticket reserves
/// every connection at the quoted date and never uses a player's tank.
public struct TicketQuote: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let first: PassengerLeg
    public let connections: [PassengerLeg]
    public let parkedShip: ShipID?
    public let regularFare: Int
    public let charge: Int
    public let balance: Int
    public var standby: Bool { charge < regularFare }
    public var affordable: Bool { balance >= 0 }
    public var legs: [PassengerLeg] { [first] + connections }
    public var origin: StationID { first.origin }
    public var destination: StationID { connections.last?.destination ?? first.destination }
    public var departure: GameTime { first.departure }
    public var arrival: GameTime { connections.last?.arrival ?? first.arrival }
}

public struct PassengerOptions: Equatable, Sendable {
    public let earliest: TicketQuote
    public let cheapest: TicketQuote
    public var choices: [TicketQuote] { earliest == cheapest ? [earliest] : [earliest, cheapest] }
}

public struct Passage: Codable, Equatable, Sendable {
    public let ticket: TicketQuote
    public let bookedAt: GameTime
    public internal(set) var legIndex = 0
    public var leg: PassengerLeg { ticket.legs.indices.contains(legIndex) ? ticket.legs[legIndex] : ticket.first }
    public func refundable(at time: GameTime) -> Bool { time < ticket.departure }
}

public struct TicketReceipt: Codable, Equatable, Sendable, Identifiable {
    public let ticket: TicketQuote
    public let bookedAt: GameTime
    public let closedAt: GameTime
    public let refunded: Bool
    public var id: Int { ticket.id }
}

public extension GameTransferPlanner {
    /// Waiting is allowed and fares are constant on each service. An earlier
    /// arrival can catch every connection a later one can. Evaluate the best
    /// sailing per edge on each simple path, including services which overtake
    /// the first departure. Positive fares mean a cycle can never help.
    func starlinerOptions(for state: GameState, catalog: GameCatalog) -> [StationID: PassengerOptions] {
        guard !state.isTravelling, let origin = state.player.currentStation, state.player.credits >= 0,
              state.currentTime >= .zero, state.currentTime.elapsedSeconds < Int64.max,
              let serial = Int(exactly: Int128(state.ledger.tickets.first?.id ?? 0) + 1) else { return [:] }
        var routes: [StationID: [TicketQuote]] = [:]
        func visit(_ port: StationID, ready: Int64, path: [PassengerLeg], fare: Int, seen: Set<StationID>) {
            for line in catalog.starliners {
                guard let to = line.otherEnd(from: port), !seen.contains(to), line.fare > 0,
                      let total = Int(exactly: Int128(fare) + Int128(line.fare)),
                      let leg = bestSailing(on: line, from: port, ready: ready, catalog: catalog) else { continue }
                let legs = path + [leg]
                routes[to, default: []].append(TicketQuote(
                    id: serial, first: legs[0], connections: Array(legs.dropFirst()),
                    parkedShip: state.player.activeShip, regularFare: total, charge: total,
                    balance: state.player.credits - total
                ))
                let (next, overflow) = leg.arrival.elapsedSeconds.addingReportingOverflow(CoreLoopCommandHandler.gameDaySeconds)
                if !overflow { visit(to, ready: next, path: legs, fare: total, seen: seen.union([to])) }
            }
        }
        // Check-in closes at departure. A through passenger may connect at
        // exactly 24 hours, unlike the initial purchase at the gate.
        visit(origin, ready: state.currentTime.elapsedSeconds + 1, path: [], fare: 0, seen: [origin])

        func cheaper(_ a: TicketQuote, _ b: TicketQuote) -> Bool {
            (a.regularFare, a.arrival, a.destination.rawValue) < (b.regularFare, b.arrival, b.destination.rawValue)
        }
        var options = routes.compactMapValues { tickets -> PassengerOptions? in
            guard let first = tickets.min(by: { ($0.arrival, $0.regularFare) < ($1.arrival, $1.regularFare) }),
                  let lowest = tickets.min(by: cheaper) else { return nil }
            return PassengerOptions(earliest: first, cheapest: lowest)
        }

        let berths = Set(state.player.ownedShips.values.compactMap(\.berth))
        if state.player.activeShip == nil, !berths.contains(origin),
           let home = berths.compactMap({ options[$0]?.cheapest }).min(by: cheaper), !home.affordable,
           let original = options[home.destination] {
            let standby = TicketQuote(
                id: serial, first: home.first, connections: home.connections, parkedShip: nil,
                regularFare: home.regularFare, charge: state.player.credits, balance: 0
            )
            options[home.destination] = PassengerOptions(
                earliest: home == original.earliest ? standby : original.earliest, cheapest: standby
            )
        }
        return options
    }

    /// Project what the captain can afford to load after taking this seat
    /// and boarding a particular ship. A live posting at the current port
    /// cannot substitute for the destination's board at the arrival date.
    func workAtBerth(
        for ship: ShipID, after ticket: TicketQuote, state: GameState, catalog: GameCatalog
    ) -> LoadPlan? {
        guard ticket.affordable, state.player.ownedShips[ship]?.berth == ticket.destination else { return nil }
        var visit = state
        do {
            _ = try visit.book(ticket, planner: self, catalog: catalog)
            guard visit.passage != nil else { return nil }
            var announced = catalog
            announced.stories = []
            _ = try visit.advanceTravel(to: ticket.arrival, catalog: announced)
            try visit.board(ship)
        } catch { return nil }
        let desk = FreightDesk(state: visit, catalog: catalog, planner: self)
        // Include the ride in the comparison. A spot load can be a better
        // use of the remaining space when the ship is already carrying lots.
        let travel = ticket.arrival.elapsedSeconds - state.currentTime.elapsedSeconds
        func rate(_ plan: LoadPlan) -> Double {
            Double(plan.forecast.net - ticket.charge) / Double(travel + plan.forecast.elapsedSeconds)
        }
        var choices = desk.singleLoads()
        if visit.player.boardedShip?.lots.isEmpty == false {
            // A full ship or a wallet spent on the ticket can still support
            // a profitable spot run with no new purchases.
            for route in desk.flights {
                if let existing = try? visit.loadPlan(for: route, buying: [:], catalog: catalog, planner: self),
                   existing.affordable { choices.append(existing) }
            }
        }
        return choices.filter { $0.forecast.net > 0 }.max { rate($0) < rate($1) }
    }

    func sailing(on line: StarlinerService, from origin: StationID, at departure: GameTime, catalog: GameCatalog) -> PassengerLeg? {
        guard let destination = line.otherEnd(from: origin), let from = catalog.stations[origin],
              let to = catalog.stations[destination], let a = catalog.bodies[from.body], let b = catalog.bodies[to.body],
              let interval = Int64(exactly: Int128(line.intervalDays) * Int128(CoreLoopCommandHandler.gameDaySeconds)),
              interval > 0, departure.elapsedSeconds > 0, departure.elapsedSeconds % interval == 0, line.fare > 0 else { return nil }
        let request = TransferRequest(
            origin: .init(id: .init(rawValue: origin.rawValue), orbit: a.orbit),
            destination: .init(id: .init(rawValue: destination.rawValue), orbit: b.orbit),
            departureElapsedSeconds: departure.elapsedSeconds, currentFuel: 250, fuelCapacity: 250,
            burnProfile: .standard, coastBias: -0.25, propulsion: .ion, searchForWindow: false
        )
        let flight = transferQuoting.quote(for: request)
        guard flight.feasibility == .feasible, (1...250).contains(flight.fuelRequired),
              flight.origin == request.origin.id, flight.destination == request.destination.id,
              flight.burnProfile == .standard, flight.departureElapsedSeconds == departure.elapsedSeconds,
              flight.arrivalElapsedSeconds > departure.elapsedSeconds,
              flight.arrivalElapsedSeconds - departure.elapsedSeconds == flight.flightDurationSeconds,
              flight.projectedArrivalFuel == 250 - flight.fuelRequired, flight.phaseErrorRadians.isFinite else { return nil }
        return PassengerLeg(flight: flight, fare: line.fare)
    }

    private func bestSailing(
        on line: StarlinerService, from port: StationID, ready: Int64, catalog: GameCatalog
    ) -> PassengerLeg? {
        let interval = Int128(line.intervalDays) * Int128(CoreLoopCommandHandler.gameDaySeconds)
        guard interval > 0, interval <= Int64.max else { return nil }
        let earliest = ((Int128(ready) + interval - 1) / interval) * interval
        var best: PassengerLeg?
        // Bound the search for a broken or entirely infeasible service.
        // 128 departures cover over ten years on even the shortest interval.
        for n in 0..<128 {
            guard let seconds = Int64(exactly: earliest + Int128(n) * interval),
                  seconds < best?.arrival.elapsedSeconds ?? Int64.max else { break }
            if let leg = sailing(on: line, from: port, at: GameTime(elapsedSeconds: seconds), catalog: catalog),
               leg.arrival.elapsedSeconds < best?.arrival.elapsedSeconds ?? Int64.max {
                best = leg
            }
        }
        return best
    }
}

extension GameState {
    mutating func book(_ ticket: TicketQuote, planner: GameTransferPlanner, catalog: GameCatalog) throws -> CommandReceipt {
        guard !isTravelling, player.currentStation == ticket.origin else {
            throw CommandRejection(.ticketUnavailable, "Check in at the departure terminal.")
        }
        guard let options = planner.starlinerOptions(for: self, catalog: catalog)[ticket.destination],
              options.choices.contains(ticket) else {
            throw CommandRejection(.staleQuote, "The sailing or fare has changed. Review the new ticket.")
        }
        guard ticket.affordable else {
            throw CommandRejection(.insufficientCredits, "You need \(-ticket.balance) more credits for this fare.")
        }
        if let ship = player.activeShip { try park(ship) }
        player.credits = ticket.balance
        ledger.cash.fares = try checkedCredits(Int128(ledger.cash.fares) + Int128(ticket.charge))
        player.currentStation = nil
        passage = Passage(ticket: ticket, bookedAt: currentTime)
        return .booked(ticket: ticket.id, totalCredits: ticket.charge)
    }

    mutating func cancelPassage(_ id: Int) throws -> CommandReceipt {
        guard let booking = passage, id == booking.ticket.id else {
            throw CommandRejection(.ticketUnavailable, "There is no matching ticket to refund.")
        }
        guard booking.refundable(at: currentTime) else {
            throw CommandRejection(.alreadyDeparted, "Tickets are refundable until the first departure.")
        }
        let ticket = booking.ticket
        player.credits = try checkedCredits(Int128(player.credits) + Int128(ticket.charge))
        ledger.cash.fares = try checkedCredits(Int128(ledger.cash.fares) - Int128(ticket.charge))
        close(booking, at: ticket.origin, refunded: true)
        if let ship = ticket.parkedShip { try board(ship) }
        return .refunded(ticket: id, totalCredits: ticket.charge)
    }

    private mutating func close(_ booking: Passage, at station: StationID, refunded: Bool) {
        ledger.tickets.insert(TicketReceipt(
            ticket: booking.ticket, bookedAt: booking.bookedAt, closedAt: currentTime, refunded: refunded
        ), at: 0)
        if ledger.tickets.count > 12 { ledger.tickets.removeLast() }
        player.currentStation = station
        passage = nil
    }

    /// Check the paid snapshot without repricing the voyage. This also runs
    /// before a refund and on a same-second relaunch with no elapsed time.
    func checkPassage(_ booking: Passage, catalog: GameCatalog) throws {
        let ticket = booking.ticket
        let legs = ticket.legs
        guard ticket.id > (ledger.tickets.first?.id ?? 0),
              booking.bookedAt >= .zero, booking.bookedAt <= currentTime,
              booking.bookedAt < ticket.departure, currentTime < ticket.arrival,
              ticket.balance >= 0, ticket.balance == player.credits,
              ticket.charge >= 0, ticket.charge <= ticket.regularFare, ticket.charge <= ledger.cash.fares,
              legs.reduce(Int128(0), { $0 + Int128($1.fare) }) == ticket.regularFare,
              ticket.parkedShip.map({ player.ownedShips[$0]?.berth == ticket.origin }) ?? true,
              legs.firstIndex(where: { $0.arrival > currentTime }) == booking.legIndex,
              legs.allSatisfy({ leg in
                  catalog.stations[leg.origin] != nil && catalog.stations[leg.destination] != nil &&
                  leg.origin != leg.destination && leg.fare > 0 && leg.arrival > leg.departure &&
                  leg.flight.feasibility == .feasible && leg.flight.burnProfile == .standard &&
                  Int128(leg.arrival.elapsedSeconds) - Int128(leg.departure.elapsedSeconds) == leg.flight.flightDurationSeconds
              }),
              zip(legs, legs.dropFirst()).allSatisfy({ a, b in
                  a.destination == b.origin && Int128(b.departure.elapsedSeconds) - Int128(a.arrival.elapsedSeconds) >= CoreLoopCommandHandler.gameDaySeconds
              }) else { throw CommandRejection(.invalidState, "Invalid Starliner itinerary.") }
    }

    mutating func advancePassage(_ booking: Passage, to time: GameTime, catalog: GameCatalog) throws -> [GameEvent] {
        let ticket = booking.ticket
        let legs = ticket.legs

        if currentTime < ticket.departure {
            // Until gate close a refund must return exactly the board and
            // markets the captain would see after waiting at the dock.
            passage = nil
            player.currentStation = ticket.origin
            try advanceDock(to: min(time, ticket.departure), catalog: catalog)
            player.currentStation = nil
            passage = booking
            guard time >= ticket.departure else { return [] }
            board = FreightBoard()
        }
        // Transfers are pre-paid and take no inventory. Market evolution is
        // independent of these boundaries, even across several legs offline.
        try advanceMarkets(to: min(time, ticket.arrival), catalog: catalog)
        if let index = legs.firstIndex(where: { $0.arrival > time }) {
            passage?.legIndex = index
            return []
        }
        close(booking, at: ticket.destination, refunded: false)
        if let registry = catalog.registry { captain?.visit(ticket.destination, at: ticket.arrival, registry: registry) }
        try advanceDock(to: time, catalog: catalog)
        // A first visit can open a private commission. A later dock advance
        // already rechecked at the arrival instant.
        if !catalog.stories.isEmpty { try beginCampaigns(catalog: catalog) }
        return [.passengerArrived(ticket: ticket.id, destination: ticket.destination, arrivedAt: ticket.arrival)]
    }
}
