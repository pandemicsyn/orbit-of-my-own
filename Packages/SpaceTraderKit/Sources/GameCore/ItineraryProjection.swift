import Foundation
import OrbitalMechanics

// Projection: price an itinerary on the same dispatch, arrival and sale code
// the ship runs. `walk` also prices approved legs and the plan's reviewed
// continuation for the checks in ItineraryExecution.swift and OrderExecution.
// Each step projects a copy of the game state; nothing here changes play.

public extension GameState {
    /// Price every stop from the current berth, downstream of each change.
    /// A stop that cannot be flown is flagged with its reason; the stops
    /// after it keep their work and are flagged as waiting on it.
    func itineraryQuote(
        _ itinerary: VoyageItinerary, catalog: GameCatalog,
        planner: GameTransferPlanner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    ) -> ItineraryQuote {
        CoreLoopCommandHandler(transferQuoting: planner.transferQuoting).quote(itinerary, from: self, catalog: catalog)
    }

    /// What flying the first stop by hand is checked against: the same
    /// quote with no automatic sale at that stop. A sale floor there is the
    /// captain's at the berth; caps, ceilings, reserves and signed work
    /// are checked as for orders.
    func handFlightQuote(
        _ itinerary: VoyageItinerary, catalog: GameCatalog,
        planner: GameTransferPlanner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    ) -> ItineraryQuote {
        CoreLoopCommandHandler(transferQuoting: planner.transferQuoting).handFlightQuote(itinerary, from: self, catalog: catalog)
    }
}

extension CoreLoopCommandHandler {
    /// One step of a plan: an approved leg with absolute dates, or an
    /// authored stop timed from the previous arrival.
    enum PlanStep {
        case leg(ScheduledLeg)
        case stop(ItineraryStop)

        var port: StationID {
            switch self { case .leg(let leg): leg.destination; case .stop(let stop): stop.port }
        }
    }

    /// The plan as a hand flight of its first stop sees it: nothing is sold
    /// on arrival there (the captain decides at the berth), so the next
    /// departure is quoted from the hold as it lands. Spend and buy limits,
    /// jobs, parties and later stops stay exactly as authored.
    func handFlightQuote(_ itinerary: VoyageItinerary, from state: GameState, catalog: GameCatalog) -> ItineraryQuote {
        var manual = itinerary
        if itinerary.stops.first?.disposition != .keep {
            try? manual.update(at: 0) { $0.keepCargo() }
        }
        return quote(manual, from: state, catalog: catalog)
    }

    func quote(_ itinerary: VoyageItinerary, from state: GameState, catalog: GameCatalog) -> ItineraryQuote {
        var opening: CommandRejection?
        if state.isTravelling || state.player.currentStation != itinerary.origin {
            opening = CommandRejection(.wrongStation, "Plan the itinerary from the ship's current berth.")
        } else {
            do { try itinerary.validate() } catch { opening = (error as? CommandRejection) ?? .arithmetic }
        }
        return walk(itinerary.stops.map(PlanStep.stop), from: state, readyAt: itinerary.readyAt,
                    blocked: opening, lenientLimits: false, catalog: catalog)
    }

    /// Project each step on the real dispatch, arrival and sale code. The
    /// walk stops previewing at the first step that is not flown as
    /// authored. Each commitment is read from the arrival where its work
    /// closed, never from a log that later arrivals may have rolled.
    ///
    /// Limits are the captain's, checked against today's projected prices.
    /// A quote flags a broken limit at its stop and previews nothing after
    /// it. With `lenientLimits` (approving explicit legs, which recheck
    /// limits at each departure) the walk continues, but no delivery at or
    /// after a broken limit counts toward signed work.
    func walk(_ steps: [PlanStep], from state: GameState, readyAt: GameTime?, blocked opening: CommandRejection?,
              lenientLimits: Bool, catalog: GameCatalog) -> ItineraryQuote {
        // Held on the heap: each step projects a whole game state, deep in
        // the market code, and the walk itself must stay small on the stack.
        let walker = PlanWalker(handler: self, start: state, readyAt: readyAt, blocked: opening,
                                lenientLimits: lenientLimits, catalog: catalog)
        for (index, step) in steps.enumerated() { walker.step(index, step) }
        return walker.quote()
    }

    /// Absolute dates for one stop. The latest departure is the earliest
    /// signing or boarding cutoff of its work, and a flexible stop may
    /// wait up to its window within those cutoffs.
    /// `cash` stands in for an open cap while the leg is projected.
    func resolve(_ stop: ItineraryStop, from origin: StationID, at departure: GameTime, cash: Int = 0) -> ScheduledLeg {
        let cutoffs = [stop.offer?.acceptUntil, stop.cabin?.closesAt].compactMap { $0 } + stop.through.map(\.acceptUntil)
        var latest = cutoffs.min() ?? departure
        if case .flexible(let days) = stop.response {
            latest = cutoffs.isEmpty ? departure.addingDays(days) : min(latest, departure.addingDays(days))
        }
        var leg = ScheduledLeg(
            origin: origin, destination: stop.port, burn: stop.burn, departure: departure,
            latestDeparture: max(departure, latest), offer: stop.offer, cabin: stop.cabin,
            purchases: stop.purchases, maximumSpend: stop.maximumSpend ?? max(0, cash), fuelReserve: stop.fuelReserve,
            minimumSpotProceeds: stop.minimumSpotProceeds,
            // A whole-hold sale is priced on the free hold, then recorded as
            // the exact units the quote sells (see `PlanWalker.record`).
            spareCargo: stop.spareCargo == .sell ? nil : stop.spareCargo, through: stop.through
        )
        leg.response = stop.response
        return leg
    }
}

/// The state of one plan walk. See `CoreLoopCommandHandler.walk`.
private final class PlanWalker {
    struct Work {
        let offer: FreightOffer
        let signedAt: Int?
        var status: ItineraryQuote.Commitment.Status?
        var payment = 0
        var eta: GameTime?
        var lostAt: Int?
    }

    let handler: CoreLoopCommandHandler
    let start: StateBox
    let readyAt: GameTime
    let opening: CommandRejection?
    let lenientLimits: Bool
    let catalog: GameCatalog
    let horizon: GameTime
    let shipID: ShipID?
    var current: StateBox
    var clock: GameTime
    var blocked: CommandRejection?
    var stops: [ItineraryQuote.Stop] = []
    var work: [ConsignmentID: Work] = [:]
    var order: [ConsignmentID] = []
    var limitsBroken = false
    /// Stops whose cap follows the quote.
    var openCaps = Set<Int>()

    init(handler: CoreLoopCommandHandler, start state: GameState, readyAt: GameTime?, blocked: CommandRejection?,
         lenientLimits: Bool, catalog: GameCatalog) {
        self.handler = handler
        let box = StateBox(state)
        start = box
        current = box
        // Berth time already served counts toward the first wait.
        self.readyAt = readyAt ?? state.player.boardedShip.flatMap { ship in
            state.ledger.lastVoyage(of: ship.id).flatMap {
                $0.journey.destination == state.player.currentStation ? $0.journey.arrivesAt : nil
            }
        } ?? .zero
        opening = blocked
        self.blocked = blocked
        self.lenientLimits = lenientLimits
        self.catalog = catalog
        clock = state.currentTime
        horizon = state.currentTime.addingDays(TradeInstruction.maximumRouteDays)
        shipID = state.player.activeShip
        for item in state.player.boardedShip?.consignments ?? [] {
            work[item.id] = Work(offer: item.offer, signedAt: nil)
            order.append(item.id)
        }
    }

    private var now: GameTime { start.value.currentTime }

    private func flag(_ index: Int, _ port: StationID, _ leg: ScheduledLeg?, _ issue: CommandRejection,
                      limits: ItineraryQuote.Limits? = nil, projection: LegProjection? = nil, arrival: GameTime? = nil) {
        stops.append(.init(index: index, port: port, leg: leg, projection: projection, issue: issue, limits: limits,
                           waitsOnLimits: false, departsNow: leg?.departure == now,
                           // Flagged after its projection, the free hold it
                           // would land with is still known (a sale editor
                           // reads it); otherwise nothing is.
                           freeCargo: projection.flatMap { landed in shipID.flatMap { landed.arrival.player.ownedShips[$0]?.freeCargo } } ?? [:],
                           signedCargo: [:], cash: nil,
                           // A stop flagged after its projection still shows
                           // the board it would land at, so later work can be
                           // read against it (see `StoppedPlan.requotes`).
                           postedOnArrival: projection?.arrival.board.offers ?? [], plannedArrival: arrival))
        blocked = CommandRejection(.invalidState, "Fix stop \(index + 1) first.")
    }

    /// Kept lean: the projection below it runs deep into market code.
    @inline(never)
    func step(_ index: Int, _ step: CoreLoopCommandHandler.PlanStep) {
        if let reason = blocked { return skip(index, step.port, reason) }
        guard let leg = prepare(index, step) else { return }
        switch attempt(leg) {
        case .failure(let issue): failed(index, leg, issue)
        case .success(let projection): record(index, leg, projection)
        }
    }

    @inline(never)
    private func skip(_ index: Int, _ port: StationID, _ reason: CommandRejection) {
        stops.append(.init(index: index, port: port, leg: nil, projection: nil, issue: reason, limits: nil,
                           waitsOnLimits: false, departsNow: false, freeCargo: [:], signedCargo: [:], cash: nil,
                           postedOnArrival: [], plannedArrival: nil))
        if index == 0, opening != nil { blocked = CommandRejection(.invalidState, "Fix stop 1 first.") }
    }

    @inline(never)
    private func prepare(_ index: Int, _ step: CoreLoopCommandHandler.PlanStep) -> ScheduledLeg? {
        guard let origin = current.value.player.currentStation, let ship = current.value.player.boardedShip,
              ship.id == shipID else {
            flag(index, step.port, nil, CommandRejection(.unknownShip, "Board the ship at its berth first."))
            return nil
        }
        switch step {
        case .leg(let approved):
            return approved
        case .stop(let stop):
            // The first wait counts from the anchor; later ones from each arrival.
            let anchor = index == 0 ? readyAt : clock
            let (sum, overflow) = anchor.elapsedSeconds.addingReportingOverflow(stop.waitSeconds)
            guard !overflow else {
                flag(index, stop.port, nil, CommandRejection(.invalidQuantity, "Choose a shorter wait."))
                return nil
            }
            var departure = max(clock, GameTime(elapsedSeconds: sum))
            guard departure <= horizon else {
                flag(index, stop.port, nil, CommandRejection(.invalidState, "This wait passes the planning horizon."))
                return nil
            }
            if stop.maximumSpend == nil { openCaps.insert(index) }
            let cash = current.value.player.credits
            let planned = handler.resolve(stop, from: origin, at: departure, cash: cash)
            switch stop.departure {
            case nil:
                return planned
            case .window:
                guard let window = (try? handler.planner.window(for: planned, from: current.value, catalog: catalog)) ?? nil else {
                    flag(index, stop.port, planned, CommandRejection(.unavailableRoute, "No better window is open. Choose another departure or burn."))
                    return nil
                }
                departure = max(departure, window)
            case .latest:
                guard planned.offer != nil else {
                    flag(index, stop.port, planned, CommandRejection(.invalidState, "The latest departure follows a direct job, and this leg has none. Choose another departure."))
                    return nil
                }
                guard let latest = (try? handler.planner.latestDeparture(for: planned, from: current.value, catalog: catalog)) ?? nil,
                      latest >= departure else {
                    flag(index, stop.port, planned, CommandRejection(.deadlineMissed, "No departure after this wait meets the job's deadline with this burn, load and reserve."))
                    return nil
                }
                departure = latest
            }
            guard departure <= horizon else {
                flag(index, stop.port, planned, CommandRejection(.invalidState, "This departure passes the planning horizon."))
                return nil
            }
            return handler.resolve(stop, from: origin, at: departure, cash: cash)
        }
    }

    @inline(never)
    private func attempt(_ leg: ScheduledLeg) -> Result<LegProjection, CommandRejection> {
        do {
            guard let ship = current.value.player.boardedShip else { throw CommandRejection(.unknownShip, "Board a ship first.") }
            try leg.check(for: ship, catalog: catalog)
            return .success(try handler.project(leg, from: current.value, catalog: catalog))
        } catch {
            return .failure((error as? CommandRejection) ?? .arithmetic)
        }
    }

    @inline(never)
    private func failed(_ index: Int, _ leg: ScheduledLeg, _ issue: CommandRejection) {
        register(index, leg)
        let landing = handler.planner.landing(for: leg, from: current.value, catalog: catalog)
        for id in order where work[id]?.status == nil {
            guard let item = work[id] else { continue }
            if item.offer.destination == leg.destination {
                work[id]?.eta = item.eta ?? landing
            } else if let landing, landing > item.offer.dueAt {
                // Late before it can reach its buyer: lost on the way.
                work[id]?.status = .missed
                work[id]?.lostAt = index
            }
        }
        flag(index, leg.destination, leg, issue, arrival: landing)
    }

    @inline(never)
    private func record(_ index: Int, _ authored: ScheduledLeg, _ projection: LegProjection) {
        guard let ship = current.value.player.boardedShip else { return }
        // An open cap authorizes exactly the quoted spend.
        var leg = authored
        let open = openCaps.contains(index)
        if open { leg.maximumSpend = projection.spend }
        var nothingToSell = false
        // A whole-hold sale authorizes exactly the units quoted here, so a
        // later purchase, import or shortage never widens it.
        if leg.spareCargo == nil, leg.minimumSpotProceeds != nil {
            let sold = projection.receipt.manifest.plannedSale
            if !sold.keepsEverything {
                leg.spareCargo = .sellUnits(sold)
            } else if leg.minimumSpotProceeds == 0 {
                leg.spareCargo = .keep
                leg.minimumSpotProceeds = nil
            } else if !lenientLimits {
                // Nothing to sell against a floor: never approved as an open
                // whole-hold sale that a later load could fill. Flagged
                // below, after any work lost on this stop.
                nothingToSell = true
            }
        }
        let arrival = projection.flight.arrivesAt
        let landed = projection.arrival
        register(index, leg)
        // Work that closed on this step: paid on its terms here, or lost.
        let before = Set(ship.consignments.map(\.id))
        let after = Set(landed.player.ownedShips[ship.id]?.consignments.map(\.id) ?? [])
        let paid = Dictionary(projection.receipt.throughDeliveries.map { ($0.id, $0.payment) }) { first, _ in first }
        var lost: [ConsignmentID] = []
        for id in order where work[id]?.status == nil && (before.contains(id) || work[id]?.signedAt == index) && !after.contains(id) {
            if let payment = paid[id] {
                work[id]?.status = .delivered(stop: index)
                work[id]?.payment = payment
                work[id]?.eta = arrival
            } else {
                work[id]?.status = .missed
                if work[id]?.offer.destination == leg.destination { work[id]?.eta = arrival } else { work[id]?.lostAt = index }
                lost.append(id)
            }
        }
        let prices = zip(leg.purchases, projection.purchases).map { limit, order in
            ItineraryQuote.Price(item: limit.item, quantity: order.quantity, total: order.total,
                                 lastUnitPrice: order.lastUnitPrice, unitCeiling: limit.unitCeiling)
        }
        let limits = ItineraryQuote.Limits(
            spend: projection.spend, maximumSpend: leg.maximumSpend, followsQuote: open, fuelCost: projection.fuelCost,
            purchases: prices, spotProceeds: projection.receipt.sales.filter { $0.kind == .spot }.reduce(0) { $0 + $1.proceeds },
            floor: leg.minimumSpotProceeds)
        if let id = lost.first, let item = work[id] {
            // Freed cargo is never previewed as a spare sale, nor counted
            // toward the floor: no projection and no limits on this stop.
            demote(at: index)
            let what = landed.outcome(of: id)?.kind == .refused ? "be refused by its buyer" : "pass its deadline"
            flag(index, leg.destination, leg,
                 CommandRejection(.deadlineMissed, "\(item.offer.lane.name) would \(what) on this stop. Release it or change the plan."),
                 arrival: arrival)
            return
        }
        if nothingToSell {
            demote(at: index)
            flag(index, leg.destination, leg,
                 CommandRejection(.staleQuote, "Nothing aboard is projected to sell at this stop. Choose Keep all, or the goods to sell."),
                 limits: limits, projection: projection, arrival: arrival)
            return
        }
        // A chosen sale the buyer can't fully take would fail at launch:
        // say so here, before anything is spent, with the figures shown.
        if let units = leg.saleUnits, projection.receipt.manifest.plannedSale != units {
            let sold = projection.receipt.manifest.plannedSale
            let short = units.lines.filter { sold[$0.item] < $0.quantity }.map { line in
                "\(sold[line.item]) of \(line.quantity) × \(catalog.commodities[line.item]?.displayName.lowercased() ?? line.item.rawValue)"
            }.joined(separator: ", ")
            demote(at: index)
            flag(index, leg.destination, leg,
                 CommandRejection(.staleQuote, "The buyer here takes only \(short). Sell fewer, or keep the rest aboard."),
                 limits: limits, projection: projection, arrival: arrival)
            return
        }
        if arrival > horizon {
            demote(at: index)
            flag(index, leg.destination, leg, CommandRejection(.invalidState, "This stop lands beyond the planning horizon."),
                 limits: limits, arrival: arrival)
            return
        }
        var flexible = false
        if case .flexible = leg.response { flexible = true }
        if limits.issue != nil { limitsBroken = true }
        // Deliveries that depend on broken limits are not counted.
        if limitsBroken { demote(at: index) }
        if let issue = limits.issue, !flexible, !lenientLimits {
            flag(index, leg.destination, leg, issue, limits: limits, projection: projection, arrival: arrival)
            return
        }
        let vessel = landed.player.ownedShips[ship.id]
        stops.append(.init(
            index: index, port: leg.destination, leg: leg, projection: projection, issue: nil, limits: limits,
            waitsOnLimits: limits.issue != nil, departsNow: leg.departure == now,
            freeCargo: vessel?.freeCargo ?? [:],
            signedCargo: vessel.map { $0.cargo.merging($0.freeCargo) { $0 - $1 }.filter { $0.value > 0 } } ?? [:],
            cash: landed.player.credits, postedOnArrival: landed.board.offers, plannedArrival: arrival))
        if limits.issue != nil, !lenientLimits {
            blocked = CommandRejection(.staleQuote, "Stop \(index + 1) waits for prices within your limits.")
            return
        }
        current = StateBox(landed)
        clock = arrival
    }

    /// Work this stop would sign, so a failed stop still shows it.
    private func register(_ index: Int, _ leg: ScheduledLeg) {
        for job in leg.through where work[Consignment.id(for: job)] == nil {
            work[Consignment.id(for: job)] = Work(offer: job, signedAt: index)
            order.append(Consignment.id(for: job))
        }
    }

    /// Deliveries on a stop that is flagged, or flown on broken limits,
    /// are not counted: the work stays open, unpaid.
    private func demote(at index: Int) {
        for id in order where work[id]?.status == .delivered(stop: index) {
            let signedAt = work[id]?.signedAt
            work[id]?.status = signedAt == nil ? .aboard : .undelivered
            work[id]?.payment = 0
        }
    }

    func quote() -> ItineraryQuote {
        let commitments = order.compactMap { id -> ItineraryQuote.Commitment? in
            guard let item = work[id] else { return nil }
            var status = item.status ?? (item.signedAt == nil ? .aboard : .undelivered)
            var eta = item.eta
            if item.status == nil, eta == nil {
                // A later call at the buyer, after signing, with a known landing.
                eta = stops.first { $0.index > (item.signedAt ?? -1) && $0.port == item.offer.destination && $0.arrival != nil }?.arrival
            }
            if let eta, eta > item.offer.dueAt { status = .missed }
            func margin(_ limit: GameTime) -> Int64? { eta.map { limit.elapsedSeconds - $0.elapsedSeconds } }
            return .init(offer: item.offer, signedAtStop: item.signedAt, status: status, eta: eta, payment: item.payment,
                         lostAtStop: item.lostAt,
                         dueMargin: margin(item.offer.dueAt), earlyMargin: margin(item.offer.earlyBy),
                         priorityMargin: margin(item.offer.priorityBy))
        }
        return ItineraryQuote(quotedAt: now, stops: stops, commitments: commitments)
    }
}
