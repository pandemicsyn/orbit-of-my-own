import Foundation

extension CoreLoopCommandHandler {
    func approve(
        _ instruction: TradeInstruction, ship: ShipID, followsPlan: Bool = false,
        checked: ItineraryQuote? = nil, in state: inout GameState, catalog: GameCatalog
    ) throws {
        let known = state.consignmentOutcomes.filter { $0.at == state.currentTime && $0.ship == ship }.map(\.id)
        let run = OrderRun(ship: ship, issued: state.currentTime, instruction: instruction,
                           followsPlan: followsPlan, closedAtIssue: known.isEmpty ? nil : known)
        if case .standing(let terms) = instruction {
            try state.checkStandingApproval(run, terms: terms, catalog: catalog)
        } else {
            try run.check(in: state, catalog: catalog, approving: true)
        }
        let message: String
        switch instruction {
        case .standing(let terms):
            state.orders.standing = StandingReport(terms: terms, ship: ship, started: state.currentTime,
                                                   activity: StandingActivity(fromApproval: true))
            let stop = (terms.repositionBudget.map { " Fly empty for up to \($0) cr in all." } ?? "")
                + (terms.stopAtCash.map { " Pause at \($0) cr." } ?? "")
            let circuit = terms.circuitStops == nil ? "" : " Circuit " + ((terms.routePorts ?? []) + [terms.home]).map {
                catalog.stations[$0]?.displayName ?? $0.rawValue
            }.joined(separator: " → ") + "."
            message = "Standing orders · Up to \(terms.trips) flights. Spend ≤ \(terms.maximumSpend) cr per stop. Keep \(terms.cashReserve) cr." + circuit + stop
        case .purchase(let order):
            let vessel = try state.dockedShip(ship, at: order.station)
            guard let size = catalog.commodities[order.buy.item]?.cargoUnitsPerItem,
                  catalog.availableVolume(on: vessel, for: order.buy.item) / size >= order.buy.quantity else {
                throw CommandRejection(.cargoFull, "Make room for this order before placing it.")
            }
            let item = catalog.commodities[order.buy.item]?.displayName ?? order.buy.item.rawValue
            message = "Buy \(order.buy.quantity) × \(item) up to \(order.buy.unitCeiling) cr each. Total cap \(order.maximumSpend) cr."
        case .route(let legs):
            message = try approveRoute(legs, ship: ship, followsPlan: followsPlan, checked: checked, in: state, catalog: catalog)
        }
        state.orders.revision = nil
        state.orders.active = run
        state.orders.record(.approved, at: state.currentTime, message)
        if !state.isPaused { _ = try advanceSimulation(to: state.currentTime, in: &state, catalog: catalog) }
    }

    /// Checks a route before approval and returns its summary. Separate so
    /// the approval frame stays small: launching runs deep below it.
    @inline(never)
    private func approveRoute(_ legs: [ScheduledLeg], ship: ShipID, followsPlan: Bool, checked: ItineraryQuote?,
                              in state: GameState, catalog: GameCatalog) throws -> String {
        // Today's supplier and project lists, before anything is signed.
        for job in legs.flatMap(\.through) {
            if let issue = state.throughFreightIssue(job, catalog: catalog) { throw issue }
        }
        // One projection of every leg, plus any reviewed continuation:
        // signed work aboard stays on time, and every job these legs sign
        // reaches its buyer. Each stop must land within the horizon. An
        // itinerary approval passes the strict quote that authorized these
        // legs, from this state, so the walk is not run twice.
        let plan: ItineraryQuote
        if let checked, checked.quotedAt == state.currentTime, Array(checked.legs.prefix(legs.count)) == legs,
           checked.authorizationIssue(forFirst: legs.count) == nil {
            plan = checked
        } else {
            let tail = followsPlan ? state.continuation(after: legs, ship: ship) : []
            plan = try checkPlan(legs, continuation: tail, from: state, catalog: catalog)
        }
        // A leg due now with no room to wait would stop the moment it is
        // approved. Name the limit from the same quote instead. A captain
        // who authorized a real wait or a backup keeps that choice.
        if let first = legs.first, first.departure == state.currentTime,
           first.response == nil || (first.alternative == nil && first.departureWait == 0),
           let issue = plan.stops.first?.limits?.issue {
            throw CommandRejection(issue.reason, "Leg 1 would stop at departure. \(issue.message)")
        }
        for (index, leg) in legs.enumerated() {
            guard let alternate = leg.alternative else { continue }
            let forecast = index == 0 ? state : plan.stops[index - 1].projection?.arrival
            guard let forecast, forecast.player.boardedShip?.cargo.isEmpty == true else {
                throw CommandRejection(.invalidState, "Adaptive departures require an empty hold before loading.")
            }
            // The captain may set tighter limits than today's quote.
            // The alternative must still be physically possible.
            _ = try project(alternate, from: forecast, catalog: catalog)
        }
        let ports = ([legs[0].origin] + legs.map(\.destination)).map { id in
            catalog.stations[id]?.displayName ?? id.rawValue
        }
        return ports.joined(separator: " → ")
    }

    /// Resolve an action that is due *now*. Only the simulation scheduler
    /// advances time. A landed ship may sell and launch again at this instant.
    func processOrder(
        _ run: OrderRun, after flight: ActiveJourney?, in state: inout GameState, catalog: GameCatalog
    ) throws {
        // Only the running orders, in a phase their instruction reaches,
        // may act. A held or mismatched run never buys, flies or records.
        guard state.orders.active == run else {
            throw CommandRejection(.invalidState, "Only the running orders can act.")
        }
        try run.checkPhase(held: false)
        switch run.instruction {
        case .standing(let terms):
            try processStanding(run, terms: terms, after: flight, in: &state, catalog: catalog)
        case .purchase(let order):
            try fill(order, ship: run.ship, in: &state, catalog: catalog)
        case .route(let legs):
            guard let leg = run.leg else { throw CommandRejection.arithmetic }
            let label = "Leg \(run.index + 1)/\(legs.count)"
            let port = catalog.stations[leg.destination]?.displayName ?? leg.destination.rawValue
            // Signed work that closed unpaid while these orders ran changes
            // the plan. Its freed cargo is never sold as an approved extra.
            if let lost = state.consignmentOutcomes.last(where: {
                $0.ship == run.ship && $0.at >= run.issued && ($0.kind == .lapsed || $0.kind == .refused)
                    && !(run.closedAtIssue ?? []).contains($0.id)
            }) {
                let name = lost.id.laneName(in: catalog)
                let what = lost.kind == .lapsed ? "passed its deadline" : "was refused by the buyer"
                // A leg that just landed still reports what it was paid.
                let landed = run.journey.flatMap { id in state.ledger.latest.flatMap { $0.id == id ? $0 : nil } }
                // A landed leg still waiting on its sale was paid when it
                // landed; stopping here settles its net, without paying again.
                let waited = run.retrySale == nil ? nil : state.ledger.latest
                state.orders.stop(at: state.currentTime,
                                  "\(label) · Signed freight \(what) (\(name)). Its cargo stays aboard. Review the route before continuing. No sale.",
                                  money: .arrival(landed), reason: .signedWorkClosed(lost.kind),
                                  flight: landed.map { .landed($0.id) }, realizedNet: landed?.realizedNet ?? waited?.realizedNet)
                return
            }
            switch run.phase {
            case .flying(let id, _):
                // The landing settled in this very step. Its receipt is the
                // latest; a reopened save never reaches here twice.
                guard let flight, flight.id == id, flight.ship == run.ship,
                      state.currentTime == flight.arrivesAt, state.ledger.latest?.id == id else {
                    throw CommandRejection(.invalidState, "The scheduled flight has no matching receipt.")
                }
                try finishLeg(run, leg: leg, label: label, port: port, firstArrival: true, in: &state, catalog: catalog)
            case .holdingSale(let next, _):
                guard state.currentTime >= next else { return }
                try finishLeg(run, leg: leg, label: label, port: port, firstArrival: false, in: &state, catalog: catalog)
            case .ready, .holdingDeparture:
                guard state.currentTime >= leg.departure else { return }
                try launch(run, leg: leg, label: label, in: &state, catalog: catalog)
            case .seekingLoad, .review:
                throw CommandRejection(.invalidState, "A route cannot run from a held or standing phase.")
            }
        }
    }

    /// Try the primary and any explicit substitute from the same untouched
    /// berth. Only a successful flight takes ownership of the proposed spend.
    private func launch(_ run: OrderRun, leg: ScheduledLeg, label: String,
                        in state: inout GameState, catalog: GameCatalog) throws {
        var reason = ""
        var refusal = CommandRejectionReason.invalidState
        for choice in [leg, leg.alternative].compactMap({ $0 }) {
            let alternate = choice != leg
            var trial = state
            let flight: ActiveJourney
            var note = ""
            // Only the quote and dispatch are tried here. Their refusals
            // wait, divert or stop as approved; the lifecycle transition
            // below is outside, so a broken invariant fails the command.
            do {
                if alternate, trial.player.boardedShip?.cargo.isEmpty != true {
                    throw CommandRejection(.invalidState, "The alternate load needs an empty hold.")
                }
                // Recheck signed work against the legs still approved, from
                // this berth and this departure, before anything is spent.
                // Routes with no signed work have nothing to recheck here.
                if !alternate, case .route(let legs) = run.instruction,
                   trial.player.ownedShips[run.ship]?.consignments.isEmpty == false
                    || legs[run.index...].contains(where: { !$0.through.isEmpty }) {
                    let ahead = [choice] + legs.dropFirst(run.index + 1)
                    let tail = run.followsPlan == true ? trial.continuation(after: ahead, ship: run.ship) : []
                    try recheck(ahead, continuation: tail, from: trial, after: run.index, of: legs.count, catalog: catalog)
                }
                try dispatch(choice, ship: run.ship, in: &trial, catalog: catalog, enforceLimits: true)
                guard let flown = trial.activeJourney,
                      flown.arrivesAt <= run.issued.addingDays(TradeInstruction.maximumRouteDays) else {
                    throw CommandRejection(.deadlineMissed, "The flight is beyond the approved horizon.")
                }
                if alternate, case .adaptive(let load) = leg.response {
                    guard flown.manifest.forecastNet >= load.minimumNet else {
                        throw CommandRejection(.staleQuote, "Alternate net below \(load.minimumNet) cr.")
                    }
                    let cargo = catalog.commodities[load.purchase.item]?.displayName ?? load.purchase.item.rawValue
                    note = "\(reason) Using approved alternate · \(load.purchase.quantity) × \(cargo). "
                }
                flight = flown
            } catch {
                let issue = (error as? CommandRejection) ?? .arithmetic
                reason += (alternate ? " Alternate · " : "") + issue.message
                refusal = issue.reason
                if issue.reason == .invalidState && !alternate { break }
                if issue.reason != .offerUnavailable && issue.reason != .deadlineMissed &&
                    issue.reason != .invalidState,
                   try waitForTerms(run, leg: leg, sale: false, reason: reason, refusal: issue.reason, in: &state) {
                    return
                }
                continue
            }
            try trial.orders.transitionActive { try $0.depart(on: flight.id, alternate: alternate) }
            // The approved start of the plan flies its first stop, with
            // the primary load or the approved backup.
            if run.followsPlan == true, let plan = trial.voyagePlan(for: run.ship)?.itinerary,
               plan.origin == leg.origin, plan.stops.first?.authored(leg) == true {
                trial.markLaunched(flight, ship: run.ship)
            }
            let cost = trial.player.credits - state.player.credits
            trial.checkWatches(catalog: catalog)
            let guests = choice.cabin.map { " \($0.seats) aboard." } ?? ""
            let signing = choice.through.map { job in
                " Signed \(job.lane.name) for \(catalog.stations[job.destination]?.displayName ?? job.destination.rawValue)."
            }.joined()
            let destination = catalog.stations[choice.destination]?.displayName ?? choice.destination.rawValue
            trial.orders.record(.departed, at: state.currentTime,
                                "\(label) · \(note)Underway to \(destination).\(signing)\(guests) \(flight.fuelCommitted) fuel committed.",
                                money: .departure(cash: cost),
                                flight: .departed(flight.id, destination: flight.destination, forecastNet: flight.manifest.forecastNet))
            state = trial
            return
        }
        let origin = catalog.stations[leg.origin]?.displayName ?? leg.origin.rawValue
        state.orders.stop(at: state.currentTime, "\(label) held at \(origin) before departure.\(reason.hasPrefix(" ") ? "" : " ")\(reason) No departure charge.",
                          reason: .departureRefused(refusal))
    }

    /// The launch's recheck of the legs still approved, as `checkPlan`. A
    /// problem on a later leg is named with that leg and its port, so the
    /// stop points at the leg that needs repair, not only the one waiting.
    private func recheck(_ ahead: [ScheduledLeg], continuation tail: [ItineraryStop], from state: GameState,
                         after index: Int, of total: Int, catalog: GameCatalog) throws {
        let plan = walk(ahead.map(PlanStep.leg) + tail.map(PlanStep.stop), from: state, readyAt: nil, blocked: nil,
                        lenientLimits: true, catalog: catalog)
        guard let issue = plan.authorizationIssue(forFirst: ahead.count) else { return }
        if let flagged = plan.stops.first(where: { $0.issue != nil }), flagged.issue == issue,
           flagged.index > 0, flagged.index < ahead.count {
            // Named by its ports, as the plan editor shows the stop.
            let from = ahead[flagged.index].origin
            let name = { (id: StationID) in catalog.stations[id]?.displayName ?? id.rawValue }
            throw CommandRejection(issue.reason, "Later stop \(name(from)) → \(name(flagged.port)): \(issue.message)")
        }
        throw issue
    }

    /// The signed job is already paid on arrival. Waiting for a spot buyer
    /// never settles the flight again or authorizes a partial liquidation.
    private func finishLeg(_ run: OrderRun, leg: ScheduledLeg, label: String, port: String,
                           firstArrival: Bool, in state: inout GameState, catalog: GameCatalog) throws {
        guard let receipt = state.ledger.latest, case .route(let legs) = run.instruction else {
            throw CommandRejection.arithmetic
        }
        let settled = OrderMoney.arrival(receipt, firstArrival: firstArrival)
        let landing: OrderFlight? = firstArrival ? .landed(receipt.id) : nil
        // Name every commitment this landing settled, each with its own pay.
        let guest = firstArrival ? Self.settled(receipt) : ""
        var arrival = state
        do {
            try sellExtras(leg, ship: run.ship, in: &arrival, catalog: catalog, enforceLimits: true)
            if run.usedAlternate == true, case .adaptive(let load) = run.original?.response,
               (arrival.ledger.latest?.realizedNet ?? Int.min) < load.minimumNet {
                throw CommandRejection(.staleQuote, "The alternate would net less than \(load.minimumNet) cr.")
            }
        } catch {
            let issue = (error as? CommandRejection) ?? .arithmetic
            // Signed work is already settled above. The spare goods wait only
            // when the captain authorised a flexible response; otherwise they
            // stay aboard and the route stops for review.
            if issue.reason != .invalidState,
               try waitForTerms(run, leg: leg, sale: true, reason: issue.message, refusal: issue.reason,
                                money: settled, flight: landing, in: &state) { return }
            let later = run.index + 1 < legs.count
            let message = "\(label) · \(port).\(guest) \(issue.message) Spare cargo kept aboard."
                + (later ? " Later legs held for review." : " Sell it at the berth, or keep it.")
            // This leg has landed and settled. Keep only the unflown legs,
            // without authority, so the captain can requote and approve them.
            // Built before anything is written, so a refusal changes nothing.
            var held: OrderRun?
            if later {
                var remaining = run
                try remaining.advance()
                held = remaining.heldForReview(message, at: state.currentTime, afterLanding: receipt.journey.id)
                if held == nil { throw CommandRejection(.invalidState, "The later legs cannot be held for review.") }
            }
            state.orders.stop(at: state.currentTime, message, money: settled, reason: .saleRefused(issue.reason),
                              flight: landing, realizedNet: receipt.realizedNet)
            if !later, let entry = state.orders.latest?.id {
                state.orders.unsoldArrival = UnsoldArrival(journey: receipt.journey.id, entry: entry)
            }
            if let held { state.orders.revision = held }
            return
        }
        let money = OrderMoney.arrival(receipt, firstArrival: firstArrival,
                                       spot: arrival.player.credits - state.player.credits)
        state = arrival
        state.checkWatches(catalog: catalog)
        let finished = run.index + 1 == legs.count
        var summary = finished ? "Route complete." : "Docked. Leg \(run.index + 2)/\(legs.count) next."
        var ended: OrderReason?
        if finished {
            // Approved legs may end before the plan or its signed work does.
            // Later stops and signed freight stay for the captain.
            let here = state.player.currentStation
            let rest = state.voyagePlan(for: run.ship).flatMap { $0.itinerary.origin == here ? $0.itinerary.stops : nil } ?? []
            let signed = state.player.ownedShips[run.ship]?.consignments ?? []
            var parts: [String] = []
            if !rest.isEmpty {
                let names = rest.map { catalog.stations[$0.port]?.displayName ?? $0.port.rawValue }
                parts.append("\(rest.count) planned \(rest.count == 1 ? "stop remains" : "stops remain"): \(names.joined(separator: " → ")).")
            }
            if !signed.isEmpty {
                let due = signed.map { job in
                    "\(job.offer.lane.name) for \(catalog.stations[job.destination]?.displayName ?? job.destination.rawValue) by \(job.dueAt.dayStamp)"
                }
                parts.append("Still signed aboard: \(due.joined(separator: "; ")).")
            }
            ended = .routeComplete(legs: legs.count, remainingStops: rest.count, signedAboard: signed.count)
            if !parts.isEmpty {
                summary = "Approved legs complete. " + parts.joined(separator: " ") + " Continue by hand or approve them."
            } else if !legs.isEmpty {
                summary = "Route complete. All \(legs.count) approved \(legs.count == 1 ? "leg" : "legs") flown."
            }
        }
        state.orders.record(.arrived, at: state.currentTime, "\(label) · \(port).\(guest) \(summary)",
                            money: money, reason: ended, flight: landing, realizedNet: state.ledger.latest?.realizedNet)
        if finished {
            state.orders.finish()
        } else {
            try state.orders.transitionActive { try $0.advance() }
            if legs[run.index + 1].departure < state.currentTime {
                state.orders.stop(at: state.currentTime, "Leg \(run.index + 2)/\(legs.count) · Departure passed while waiting. No charge.",
                                  reason: .departurePassed)
            } else {
                state.stopForChangedTerms(catalog: catalog)
            }
        }
    }

    /// The jobs paid and passengers landed by one arrival, each with the
    /// amount the engine settled for it.
    static func settled(_ receipt: VoyageReceipt) -> String {
        var parts: [String] = []
        // A bonus is named apart from the base it was paid on.
        func split(_ payment: Int, _ job: FreightOffer) -> String {
            let base = job.lane.payment, bonus = payment - base
            return bonus > 0 && base > 0 && job.lane.passenger == nil ? " (\(base) base + \(bonus) bonus)" : ""
        }
        if receipt.deliveredContract, let job = receipt.manifest.contract {
            parts.append("Job delivered · \(job.lane.name) · \(receipt.contractPayment) cr\(split(receipt.contractPayment, job)).")
        }
        for delivery in receipt.throughDeliveries {
            parts.append("Signed freight delivered · \(delivery.offer.lane.name) · \(delivery.payment) cr\(split(delivery.payment, delivery.offer)).")
        }
        if let party = receipt.manifest.passengers {
            parts.append("\(party.booking.seats) disembarked · \(party.payout) cr in fares.")
        } else if let guest = receipt.manifest.passenger {
            parts.append("\(guest.name) disembarked.")
        }
        return parts.isEmpty ? "" : " " + parts.joined(separator: " ")
    }

    private func legCount(_ run: OrderRun) -> Int {
        if case .route(let legs) = run.instruction { return legs.count }
        return 1
    }

    private func waitForTerms(_ run: OrderRun, leg: ScheduledLeg, sale: Bool, reason: String,
                              refusal: CommandRejectionReason, money: OrderMoney = OrderMoney(),
                              flight: OrderFlight? = nil, in state: inout GameState) throws -> Bool {
        guard case .flexible(let days) = leg.response,
              let cutoff = state.retryEnds(run, leg: leg, sale: sale), state.currentTime < cutoff else { return false }
        let retry = min(cutoff, state.currentTime.addingDays(1))
        try state.orders.transitionActive { sale ? try $0.holdSale(until: retry) : try $0.holdDeparture(until: retry) }
        if (sale ? run.retrySale : run.retryDeparture) == nil {
            let span = days == 1 ? "1 day" : "\(days) days"
            let action = sale
                ? "Spare cargo stays aboard; the sale is retried daily for up to \(span)."
                : "The ship waits here and retries daily for up to \(span). Nothing is bought, signed or boarded until it leaves."
            state.orders.record(.waiting, at: state.currentTime, "Leg \(run.index + 1)/\(legCount(run)) · \(reason) \(action)",
                                money: money, reason: sale ? .saleRefused(refusal) : .departureRefused(refusal), flight: flight)
        }
        return true
    }

    /// Keep waiting on the market, but never split a purchase or silently
    /// ignore an invalid hold, ship or insufficient wallet.
    private func fill(
        _ order: LimitOrder, ship: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws {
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
                    state.orders.stop(at: state.currentTime, "\(item) · \(issue.message) No purchase.", reason: .buyRefused(issue.reason))
                    return
                }
                result.orders.endFilled()
                result.checkWatches(catalog: catalog)
                result.orders.record(.filled, at: state.currentTime, "Bought \(buy.quantity) × \(item). Order filled.",
                                     money: OrderMoney(spent: quote.total))
                state = result
                return
            }
        }
        if state.currentTime >= order.through {
            state.orders.stop(at: state.currentTime, "\(item) buy expired. \(reason) No purchase.", reason: .buyExpired)
            return
        }
    }
}

extension GameState {
    /// What approving standing `terms` as `run` checks before it flies,
    /// buys or signs anything. `standingApprovalIssue` runs the same.
    func checkStandingApproval(_ run: OrderRun, terms: StandingOrders, catalog: GameCatalog) throws {
        try run.check(in: self, catalog: catalog, approving: true)
        // Signed through freight flies on an explicit route or by hand.
        // Standing automation never takes a hull with signed cargo.
        if player.ownedShips[run.ship]?.consignments.isEmpty == false {
            throw CommandRejection(.invalidState, "Signed through freight is aboard. Approve an explicit route or fly it by hand before standing orders.")
        }
        guard player.credits >= terms.cashReserve else {
            throw CommandRejection(.insufficientCredits, "The cash reserve exceeds your balance.")
        }
    }
}

extension GameCommand {
    var compatibleWithOrders: Bool {
        switch self {
        case .startBeltShift, .setPaused, .advanceTime, .cancelOrders, .setAsideHeldRoute, .watch, .removeWatch, .readOrders, .saveFor, .readCaptainLog, .sendPostcard,
             .editVoyagePlan, .saveStandingPreset, .deleteStandingPreset:
            true
        default:
            false
        }
    }
}

extension GameState {
    /// When an approved wait gives up: a held departure by the leg's own
    /// response window (never past its latest departure), a held sale by
    /// that many days after landing. Nil for a leg with no wait.
    public func retryEnds(_ run: OrderRun, leg: ScheduledLeg? = nil, sale: Bool? = nil) -> GameTime? {
        guard let original = run.original, case .flexible(let days) = (leg ?? original).response else { return nil }
        let selling = sale ?? (run.retrySale != nil)
        let end: GameTime
        if selling {
            guard let landing = ledger.latest?.journey.arrivesAt else { return nil }
            end = landing.addingDays(days)
        } else {
            end = min(original.departure.addingDays(days), original.latestDeparture)
        }
        return min(end, run.issued.addingDays(TradeInstruction.maximumRouteDays))
    }
}
