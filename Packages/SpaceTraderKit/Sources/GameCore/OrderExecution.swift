import Foundation

extension CoreLoopCommandHandler {
    func approve(
        _ instruction: TradeInstruction, ship: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws {
        let run = OrderRun(ship: ship, issued: state.currentTime, instruction: instruction)
        try run.check(in: state, catalog: catalog)
        let message: String
        switch instruction {
        case .purchase(let order):
            let vessel = try state.dockedShip(ship, at: order.station)
            guard let size = catalog.commodities[order.buy.item]?.cargoUnitsPerItem,
                  catalog.availableVolume(on: vessel, for: order.buy.item) / size >= order.buy.quantity else {
                throw CommandRejection(.cargoFull, "Make room for this order before placing it.")
            }
            let item = catalog.commodities[order.buy.item]?.displayName ?? order.buy.item.rawValue
            message = "Buy \(order.buy.quantity) × \(item) up to \(order.buy.unitCeiling) cr each. Total cap \(order.maximumSpend) cr."
        case .route(let legs):
            var forecast = state
            for leg in legs {
                forecast = try project(leg, from: forecast, catalog: catalog).arrival
            }
            guard forecast.currentTime <= state.currentTime.addingDays(TradeInstruction.maximumRouteDays) else {
                throw CommandRejection(.invalidState, "The itinerary is beyond the planning horizon.")
            }
            let ports = ([legs[0].origin] + legs.map(\.destination)).map { id in
                catalog.stations[id]?.displayName ?? id.rawValue
            }
            message = ports.joined(separator: " → ")
        }
        state.orders.revision = nil
        state.orders.active = run
        state.orders.record(.approved, at: state.currentTime, message)
        if !state.isPaused { _ = try advanceOrders(to: state.currentTime, in: &state, catalog: catalog) }
    }

    /// Walk the same boundaries for a clock tick, a fast-forward and a cold
    /// start. Stop consumes no remaining wall time. No recursive commands.
    func advanceOrders(
        to target: GameTime, in state: inout GameState, catalog: GameCatalog
    ) throws -> [GameEvent] {
        guard target >= state.currentTime else { throw CommandRejection(.timeCannotMoveBackward, "Time cannot run backward.") }
        guard !state.isPaused else { throw CommandRejection(.invalidState, "Resume the clock to advance time.") }
        var events: [GameEvent] = []
        if let run = state.beltFlight {
            guard let receipt = try state.flyBelt(run, through: min(target, run.arrival), catalog: catalog) else { return [] }
            events.append(.shiftReturned(receipt))
        }
        guard state.orders.active != nil else {
            events += try advanceSegment(to: target, in: &state, catalog: catalog)
            return events
        }
        while let run = state.orders.active {
            switch run.instruction {
            case .purchase(let order):
                // Only an absolute midnight can change stock while we wait.
                if try fill(order, ship: run.ship, in: &state, catalog: catalog) { return events }
                guard state.currentTime < target else { return events }
                let now = state.currentTime.elapsedSeconds
                let midnight = GameTime(elapsedSeconds: now - now % Self.gameDaySeconds).addingDays(1)
                try state.advanceDock(to: min(midnight, order.through, target), catalog: catalog)
            case .route(let legs):
                guard let leg = run.leg else { throw CommandRejection.arithmetic }
                let label = "Leg \(run.index + 1)/\(legs.count)"
                let port = catalog.stations[leg.destination]?.displayName ?? leg.destination.rawValue
                if let id = run.journey {
                    guard let flight = state.activeJourney, id == flight.id else { throw CommandRejection.arithmetic }
                    let until = min(target, flight.arrivesAt)
                    if until > state.currentTime {
                        events += try advanceSegment(to: until, in: &state, catalog: catalog)
                    }
                    guard state.currentTime == flight.arrivesAt else { return events }
                    let paid = state.ledger.latest?.deliveryPayment ?? 0
                    let guest = flight.manifest.passengers.map {
                        " \($0.booking.seats) disembarked · \($0.payout) cr in fares."
                    } ?? flight.manifest.passenger.map { " \($0.name) disembarked." } ?? ""
                    var arrival = state
                    do {
                        try sellExtras(leg, ship: run.ship, in: &arrival, catalog: catalog, enforceLimits: true)
                    } catch {
                        let issue = (error as? CommandRejection) ?? .arithmetic
                        state.orders.stop(at: state.currentTime, "\(label) · \(port).\(guest) \(issue.message) Spot cargo kept aboard.",
                                          credits: paid, realizedNet: state.ledger.latest?.realizedNet)
                        return events
                    }
                    let revenue = paid + (arrival.player.credits - state.player.credits)
                    state = arrival
                    state.checkWatches(catalog: catalog)
                    let finished = run.index + 1 == legs.count
                    let summary = finished ? "Route complete." : "Docked."
                    state.orders.record(.arrived, at: state.currentTime, "\(label) · \(port).\(guest) \(summary)",
                                        credits: revenue, realizedNet: state.ledger.latest?.realizedNet)
                    if finished {
                        state.orders.active = nil
                        state.orders.paused = true
                    } else {
                        state.orders.active?.index += 1
                        state.orders.active?.journey = nil
                        state.stopForChangedTerms(catalog: catalog)
                    }
                } else {
                    if leg.departure > state.currentTime {
                        try state.advanceDock(to: min(target, leg.departure), catalog: catalog)
                    }
                    guard state.currentTime >= leg.departure else { return events }
                    var departure = state
                    do {
                        try dispatch(leg, ship: run.ship, in: &departure, catalog: catalog, enforceLimits: true)
                        guard let flight = departure.activeJourney,
                              flight.arrivesAt <= run.issued.addingDays(TradeInstruction.maximumRouteDays) else {
                            throw CommandRejection(.deadlineMissed, "The flight is beyond the approved horizon.")
                        }
                        departure.orders.active?.journey = flight.id
                        let cost = departure.player.credits - state.player.credits
                        departure.checkWatches(catalog: catalog)
                        let guests = leg.cabin.map { " \($0.seats) aboard." } ?? ""
                        departure.orders.record(.departed, at: state.currentTime,
                                                "\(label) · Underway to \(port).\(guests) \(flight.fuelCommitted) fuel committed.", credits: cost)
                        state = departure
                    } catch {
                        let issue = (error as? CommandRejection) ?? .arithmetic
                        state.orders.stop(at: state.currentTime, "\(label) · \(issue.message) No departure charge.")
                        return events
                    }
                }
            }
        }
        return events
    }

    /// Keep waiting on the market, but never split a purchase or silently
    /// ignore an invalid hold, ship or insufficient wallet.
    private func fill(
        _ order: LimitOrder, ship: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws -> Bool {
        let buy = order.buy
        let book = try state.pricing(at: order.station, for: buy.item, catalog: catalog)
        let item = catalog.commodities[buy.item]?.displayName ?? buy.item.rawValue
        let reason: String
        if book.listing.stock < buy.quantity {
            reason = "Only \(book.listing.stock) of \(buy.quantity) units available."
        } else {
            let quote = try book.order(.buy, commodity: buy.item, quantity: buy.quantity)
            if quote.lastUnitPrice > buy.unitCeiling {
                reason = "Last unit at \(quote.lastUnitPrice) cr exceeded \(buy.unitCeiling) cr."
            } else if quote.total > order.maximumSpend {
                reason = "The full order cost \(quote.total) cr, above \(order.maximumSpend) cr."
            } else {
                var result = state
                do {
                    _ = try result.clear(.buy, buy.item, buy.quantity, at: order.station, ship: ship, catalog: catalog)
                } catch {
                    let issue = (error as? CommandRejection) ?? .arithmetic
                    state.orders.stop(at: state.currentTime, "\(item) · \(issue.message) No purchase.")
                    return true
                }
                result.orders.active = nil
                result.orders.paused = true
                result.checkWatches(catalog: catalog)
                result.orders.record(.filled, at: state.currentTime, "Bought \(buy.quantity) × \(item). Order filled.", credits: -quote.total)
                state = result
                return true
            }
        }
        if state.currentTime >= order.through {
            state.orders.stop(at: state.currentTime, "\(item) buy expired. \(reason) No purchase.")
            return true
        }
        return false
    }
}

extension GameCommand {
    var compatibleWithOrders: Bool {
        switch self {
        case .startBeltShift, .setPaused, .advanceTime, .cancelOrders, .watch, .removeWatch, .readOrders, .readCaptainLog, .sendPostcard:
            true
        default:
            false
        }
    }
}
