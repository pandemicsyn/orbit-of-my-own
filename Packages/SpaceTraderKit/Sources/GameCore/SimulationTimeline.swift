import Foundation

extension CoreLoopCommandHandler {
    /// Advance to an absolute date. Settle a landing and its approved sale
    /// before a departure at the same instant, even when the caller's time
    /// budget ends right there. An order stop discards the unused budget.
    func advanceSimulation(
        to target: GameTime, in state: inout GameState, catalog: GameCatalog
    ) throws -> [GameEvent] {
        guard target >= state.currentTime else { throw CommandRejection(.timeCannotMoveBackward, "Time cannot run backward.") }
        guard state.currentTime >= .zero else { throw CommandRejection(.invalidState, "Invalid game clock.") }
        guard !state.isPaused else { throw CommandRejection(.invalidState, "Resume the clock to advance time.") }

        if state.orders.active == nil { return try state.advanceTravel(to: target, catalog: catalog) }

        var events: [GameEvent] = []
        var landing: ActiveJourney?
        while let run = state.orders.active {
            if !state.isTravelling {
                try processOrder(run, after: landing, in: &state, catalog: catalog)
                landing = nil
                if state.orders.active == nil || state.isPaused { break }
                // Arrival advanced the cursor. Inspect the next leg even
                // when its departure is simultaneous with the last arrival.
                if run.journey != nil || state.orders.active?.index != run.index { continue }
            }
            guard state.currentTime < target else { break }
            guard let boundary = state.schedule.nextBoundary, boundary > state.currentTime,
                  state.orders.active?.journey == state.activeJourney?.id else {
                throw CommandRejection(.invalidState, "The orders and the flight schedule disagree.")
            }
            let end = min(target, boundary)
            if let flight = state.activeJourney, flight.arrivesAt == end { landing = flight }
            events += try state.advanceTravel(to: end, catalog: catalog)
        }
        return events
    }
}

extension GameState {
    /// Projections use the same movement and settlement rules on a copy,
    /// without operating the order book or changing the captain's pause.
    mutating func advanceTravel(to target: GameTime, catalog: GameCatalog) throws -> [GameEvent] {
        var events: [GameEvent] = []
        while isTravelling {
            guard let boundary = schedule.nextBoundary, boundary > currentTime else {
                throw CommandRejection(.invalidState, "The current leg needs a future intercept.")
            }
            let end = min(target, boundary)
            if let shift = beltFlight {
                if let receipt = try flyBelt(shift, through: end, catalog: catalog) {
                    events.append(.shiftReturned(receipt))
                }
            } else if let booking = passage {
                events += try advancePassage(booking, to: end, catalog: catalog)
            } else if let flight = activeJourney {
                try checkJourney(flight, catalog: catalog)
                try advanceMarkets(to: end, catalog: catalog)
                if end == flight.arrivesAt {
                    try settle(flight, catalog: catalog)
                    checkWatches(catalog: catalog)
                    events.append(.arrived(journey: flight.id, ship: flight.ship, origin: flight.origin,
                                           destination: flight.destination, arrivedAt: flight.arrivesAt))
                }
            }
            guard currentTime == end else { throw CommandRejection.arithmetic }
            if end == target { return events }
        }
        try advanceDock(to: target, catalog: catalog)
        return events
    }
}

extension GameState {
    /// This dock as it will be at `time` while the ship waits there:
    /// markets, the freight board and the passenger gate move on; nothing
    /// is bought, signed or flown and no orders run. Nil when the ship is
    /// in flight, orders are active or the time is in the past.
    public func waitingAtDock(until time: GameTime, catalog: GameCatalog) -> GameState? {
        guard !isTravelling, orders.active == nil, time >= currentTime else { return nil }
        guard time > currentTime else { return self }
        var later = self
        guard (try? later.advanceTravel(to: time, catalog: catalog)) != nil, later.currentTime == time,
              later.player.currentStation == player.currentStation else { return nil }
        return later
    }
}
