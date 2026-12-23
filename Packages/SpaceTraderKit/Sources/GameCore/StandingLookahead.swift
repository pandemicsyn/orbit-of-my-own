import Foundation

// Developer-only two-leg comparison for a standing line. Nothing here is
// read by live orders, the app, saves or MCP: a line still flies the first
// of `standingDepartures`. See LOOKAHEAD.md.
//
// Leg one is the line's own search from the current dock, projected with
// the walk orders fly (`project`), which already suppresses unpublished
// Wire stories, campaign letters and reserved commissions. Leg two is the
// line's own search again, at the projected arrival, on a public estimate
// of that dock: the projected board would be drawn with the world seed's
// carrier season and the passenger gate with the seed's later rotation,
// so both are replaced before anything is ranked.

/// How leg two estimates the freight board posted when the ship lands.
public enum LookaheadBoard: String, CaseIterable, Sendable {
    /// Post the arrival port's public lanes from the projected markets and
    /// the captain's own delivery history, every market-rate buyer priced
    /// in the worst published carrier season.
    case conservative
    /// Assume no board work at all at the next port.
    case none
}

/// Hard bounds on one comparison. Each candidate costs one projection and
/// one search at its arrival; the current dock costs one more search.
public enum LookaheadLimits {
    public static let maximumCandidates = 4
    public static let maximumSearches = 1 + maximumCandidates
    public static let maximumProjections = maximumCandidates
}

public struct StandingLookahead: Sendable {
    /// The line's own departure from the current dock, projected.
    public struct FirstLeg: Sendable {
        /// 1 is the departure the line flies now.
        public let rank: Int
        public let plan: LoadPlan
        public let destination: StationID
        /// Goods, propellant and service paid here.
        public let spent: Int
        public let serviceCost: Int
        /// The line's forecast net after service.
        public let forecastNet: Int
        /// The projected receipt's net after service, without a spot sale
        /// the line would refuse below its floor.
        public let projectedNet: Int
        /// From now to the landing, including any wait to depart.
        public let elapsedSeconds: Int64
        public let creditsAtArrival: Int
    }

    /// The line's own pick at the projected arrival, from forecasts only.
    public struct SecondLeg: Sendable {
        public let plan: LoadPlan
        public let destination: StationID
        public let spent: Int
        public let serviceCost: Int
        /// Forecast net after service.
        public let net: Int
        /// From the landing to the second arrival, including any wait.
        public let elapsedSeconds: Int64
        /// How many departures the line could take there.
        public let eligible: Int
    }

    public enum Continuation: Sendable {
        case next(SecondLeg)
        /// The line has no trip left after this one.
        case tripLimit
        /// The landing reaches the line's cash target, so it ends.
        case cashGoal(credits: Int, goal: Int)
        /// Nothing eligible at the next port. The line would check again
        /// for up to `waitDays`, then stop; counted here as the whole wait.
        case missing(StandingShortfall, waitDays: Int)
        /// The line stops at the landing: a settlement or start check fails.
        case stops(String)
    }

    public struct Candidate: Sendable {
        public let first: FirstLeg
        public let then: Continuation
        /// Whether the line's search ran at the landing.
        public let searched: Bool
        /// False when the landing falls after the passenger shift published
        /// now: leg two then offers no public parties.
        public let passengersPublished: Bool
        /// Leg one's projected net plus leg two's forecast net.
        public let totalNet: Int
        /// Both legs and any counted wait.
        public let totalSeconds: Int64
        public var ratePerDay: Double {
            Double(totalNet) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(max(1, totalSeconds))
        }
    }

    public let line: StandingOrders
    public let board: LookaheadBoard
    public let start: GameTime
    /// Every departure the line may take now, before the cap.
    public let considered: Int
    /// The first `candidates` distinct ones, in the line's order, that
    /// projected. `rank` keeps each one's place among all departures.
    public let candidates: [Candidate]
    /// Departures not compared: one that would wait to depart, could not be
    /// projected, or whose projection disagreed with the quoted spend.
    public let skipped: [(rank: Int, reason: String)]
    /// Why the line has nothing to fly from the current dock.
    public let shortfall: StandingShortfall?
    public let searches: Int
    public let projections: Int

    /// What the line flies now, if it projected.
    public var linePick: Candidate? { candidates.first { $0.first.rank == 1 } }

    /// Best two-leg total, ties by rate, then by the line's own order.
    public var bestByNet: Candidate? {
        candidates.min { a, b in
            if a.totalNet != b.totalNet { return a.totalNet > b.totalNet }
            if a.ratePerDay != b.ratePerDay { return a.ratePerDay > b.ratePerDay }
            return a.first.rank < b.first.rank
        }
    }

    /// Best two-leg rate, ties by total, then by the line's own order.
    public var bestByRate: Candidate? {
        candidates.min { a, b in
            if a.ratePerDay != b.ratePerDay { return a.ratePerDay > b.ratePerDay }
            if a.totalNet != b.totalNet { return a.totalNet > b.totalNet }
            return a.first.rank < b.first.rank
        }
    }
}

public extension GameTransferPlanner {
    /// Compare the line's first `candidates` distinct departures (at most
    /// `LookaheadLimits.maximumCandidates`; one per destination and load,
    /// at its best-ranked burn) by what each leaves at the next port.
    /// `line.trips` counts this departure and those after it. Reads `state`
    /// only; nothing is bought, signed, saved or scheduled.
    func standingLookahead(_ line: StandingOrders, from state: GameState, catalog: GameCatalog,
                           candidates: Int = 3, board: LookaheadBoard = .conservative) throws -> StandingLookahead {
        guard (1...LookaheadLimits.maximumCandidates).contains(candidates) else {
            throw CommandRejection(.invalidQuantity, "Compare 1–\(LookaheadLimits.maximumCandidates) departures.")
        }
        if let goal = line.stopAtCash, state.player.credits >= goal {
            throw CommandRejection(.invalidQuantity, "Already at the cash target. Clear it to keep trading.")
        }
        let search = try standingDepartures(line, from: state, catalog: catalog)
        var searches = 1, projections = 0
        let departures = search.departures
        guard !departures.isEmpty else {
            return StandingLookahead(line: line, board: board, start: state.currentTime, considered: 0, candidates: [],
                                     skipped: [], shortfall: search.shortfall, searches: searches, projections: projections)
        }
        // The serviced hull the search checked, as the line pays before it leaves.
        var serviced = state
        serviced.orders = CaptainOrders()
        if search.serviceCost > 0, let ship = serviced.player.boardedShip {
            let repair = try serviced.serviceQuote(for: ship.id, catalog: catalog)
            guard repair.cost == search.serviceCost else { throw CommandRejection.arithmetic }
            _ = try serviced.service(repair, catalog: catalog)
        }
        var results: [StandingLookahead.Candidate] = []
        var skipped: [(rank: Int, reason: String)] = []
        // One candidate per destination and load, at its best-ranked burn,
        // so a single job flown three ways does not fill the comparison.
        var seen: Set<String> = []
        let distinct = departures.enumerated().filter { _, plan in
            let load = plan.offer?.id ?? (plan.cabin != nil ? "cabin" : plan.purchases.map(\.commodity.rawValue).sorted().joined(separator: "+"))
            return seen.insert(plan.destination.rawValue + "|" + load).inserted
        }.prefix(candidates)
        for (index, plan) in distinct {
            let rank = index + 1
            let quote = try search.quote(plan)
            guard quote.leg.departure == state.currentTime else {
                skipped.append((rank, "Waits to depart; a line leaves now."))
                continue
            }
            precondition(projections < LookaheadLimits.maximumProjections)
            projections += 1
            let trip: LegProjection
            do {
                trip = try project(quote.leg, from: serviced, catalog: catalog)
            } catch let issue as CommandRejection {
                skipped.append((rank, issue.message))
                continue
            }
            let arrival = trip.arrival
            // The departure must cost what the line approved, once, within
            // its cap and protected cash; the landing must reconcile.
            let spent = trip.spend + search.serviceCost
            guard spent == quote.spent, spent <= line.maximumSpend,
                  state.player.credits - spent >= line.cashReserve,
                  Int128(arrival.player.credits) == Int128(trip.startCredits) - Int128(trip.spend) + Int128(trip.receipt.proceeds)
            else {
                skipped.append((rank, "The projection does not match the quoted spend."))
                continue
            }
            // The projection always sells. The line sells a spot load only
            // at or above its floor; below it, the cargo stays aboard, no
            // sale is credited and the line stops.
            // The live line builds that floor from the flown manifest.
            let load = trip.flight.manifest
            let floor = load.contract == nil && load.passengers == nil
                ? Int128(line.minimumNet) + Int128(search.serviceCost) + Int128(load.fuelValue) + Int128(load.fees) + Int128(load.basis)
                : nil
            let spot = trip.receipt.sales.filter { $0.kind == .spot }
            let refused = floor.map { Int128(trip.spotProceeds) < $0 } ?? false
            let unsold = refused ? spot.reduce(Int128(0)) { $0 + Int128($1.proceeds) - Int128($1.basis.cost) } : 0
            let projectedNet = Int(clamping: Int128(trip.net) - unsold - Int128(search.serviceCost))
            let landed = refused ? arrival.player.credits - trip.spotProceeds : arrival.player.credits
            let first = StandingLookahead.FirstLeg(
                rank: rank, plan: plan, destination: plan.destination, spent: spent, serviceCost: search.serviceCost,
                forecastNet: quote.net, projectedNet: projectedNet,
                elapsedSeconds: trip.flight.arrivesAt.elapsedSeconds - state.currentTime.elapsedSeconds,
                creditsAtArrival: landed)
            var then: StandingLookahead.Continuation
            var searched = false
            if refused {
                then = .stops("Bids below the line's floor; cargo kept aboard.")
            } else if arrival.player.boardedShip?.lots.isEmpty != true {
                then = .stops("Cargo would remain aboard at the landing.")
            } else if Int128(trip.net) < Int128(line.minimumNet) + Int128(search.serviceCost) {
                then = .stops("Settlement below the authorized floor.")
            } else if let goal = line.stopAtCash, arrival.player.credits >= goal {
                // The line checks its target before counting trips.
                then = .cashGoal(credits: arrival.player.credits, goal: goal)
            } else if line.trips <= 1 {
                then = .tripLimit
            } else {
                precondition(searches < LookaheadLimits.maximumSearches)
                searches += 1
                searched = true
                do {
                    let dock = LookaheadScenario(arrival: arrival, now: state, catalog: catalog, board: board)
                    let next = try standingDepartures(line, from: dock.state, catalog: dock.catalog)
                    if let shortfall = next.shortfall {
                        then = .missing(shortfall, waitDays: line.waitDays)
                    } else if let pick = next.departures.first, let cost = next.spend(pick) {
                        then = .next(.init(plan: pick, destination: pick.destination, spent: cost,
                                           serviceCost: next.serviceCost, net: pick.forecast.net - next.serviceCost,
                                           elapsedSeconds: pick.forecast.elapsedSeconds, eligible: next.departures.count))
                    } else {
                        then = .stops("The next departure is over the line's budget.")
                    }
                } catch let issue as CommandRejection {
                    then = .stops(issue.message)
                }
            }
            var net = Int128(projectedNet), seconds = Int128(first.elapsedSeconds)
            switch then {
            case .next(let leg):
                net += Int128(leg.net)
                seconds += Int128(leg.elapsedSeconds)
            case .missing(_, let days):
                seconds += Int128(days) * Int128(CoreLoopCommandHandler.gameDaySeconds)
            case .tripLimit, .cashGoal, .stops:
                break
            }
            results.append(.init(first: first, then: then, searched: searched,
                                 passengersPublished: LookaheadScenario.publishes(arrival.currentTime, now: state.currentTime),
                                 totalNet: Int(clamping: net), totalSeconds: Int64(clamping: seconds)))
        }
        return StandingLookahead(line: line, board: board, start: state.currentTime, considered: departures.count,
                                 candidates: results, skipped: skipped, shortfall: nil,
                                 searches: searches, projections: projections)
    }
}

/// The next dock as the captain can know it before leaving: the projected
/// landing (hold, wallet, hull, ledger, delivery history and markets moved
/// only by published news) with the seed-drawn parts replaced.
struct LookaheadScenario {
    let state: GameState
    let catalog: GameCatalog
    let passengersPublished: Bool

    /// A gate publishes one shift of parties, drawn from the seed. A
    /// landing in a later shift has no public parties to rank.
    static func publishes(_ landing: GameTime, now: GameTime) -> Bool {
        let span = Int64(PassengerOffer.shiftDays) * CoreLoopCommandHandler.gameDaySeconds
        return landing.elapsedSeconds / span == now.elapsedSeconds / span
    }

    init(arrival: GameState, now: GameState, catalog: GameCatalog, board: LookaheadBoard) {
        var known = catalog
        known.stories = []
        passengersPublished = Self.publishes(arrival.currentTime, now: now.currentTime)
        if !passengersPublished { known.passengerNetwork = nil }
        var dock = arrival
        dock.orders = CaptainOrders()
        switch board {
        case .none:
            dock.board = FreightBoard()
        case .conservative:
            // Post with demand off, so nothing reads the seed's season, then
            // price each market-rate buyer as the captain can know it.
            var neutral = known
            neutral.freightDemand = nil
            var posted = FreightBoard.posted(for: dock, catalog: neutral)
            if let rules = catalog.freightDemand, dock.captain != nil {
                posted.offers = posted.offers.compactMap { offer in
                    guard offer.eventID == nil, offer.commission == nil, catalog.takesMarketRate(offer.originalLane) else { return offer }
                    return dock.conservativeOffer(offer, rules: rules)
                }
            }
            dock.board = posted
        }
        state = dock
        self.catalog = known
    }
}

extension GameState {
    /// `offer` repriced from the captain's own recent deliveries and runs,
    /// with every non-specialist buyer after the opening season in the
    /// worst published season. Nil when those terms cannot be posted.
    func conservativeOffer(_ offer: FreightOffer, rules: FreightDemandRules) -> FreightOffer? {
        let lane = offer.originalLane
        let history = freightHistory ?? FreightHistory()
        let supply = history.buyer(FreightHistory.buyer(lane.destination, lane.commodity), at: currentTime, rules: rules)
        let route = history.route(FreightHistory.route(lane.origin, lane.destination), at: currentTime, rules: rules)
        let specialist = lane.isSpecialist
        let supplyPercent = rules.pressure(supply, limit: rules.supplyLimit, percent: rules.supplyPercent, specialist: specialist)
        let routePercent = rules.pressure(route, limit: rules.routeLimit, percent: rules.routePercent, specialist: specialist)
        // The season calendar is public: it runs from the license date and
        // the opening season is calm. Only each later draw is the seed's, so
        // assume the worst one. Rival convoys never take specialist work and
        // a shortage only raises pay.
        guard let issued = captain?.issued else { return nil }
        let length = Int64(rules.seasonDays) * CoreLoopCommandHandler.gameDaySeconds
        let index = offer.postedAt > issued ? (offer.postedAt.elapsedSeconds - issued.elapsedSeconds) / length : 0
        let season = specialist || index == 0 ? 0 : min(0, rules.change(for: .rivalCarriers))
        let ends = Int64(exactly: Int128(issued.elapsedSeconds) + Int128(length) * Int128(index + 1)).map(GameTime.init(elapsedSeconds:))
        guard season == 0 || ends != nil else { return nil }
        let percent = rules.clamped(supplyPercent + routePercent + season)
        let demand = percent == 0 ? nil : FreightDemand(
            edition: rules.edition, percent: percent,
            supplyMilli: supplyPercent == 0 ? 0 : min(supply, rules.supplyLimit * 1_000), supplyPercent: supplyPercent,
            routeMilli: routePercent == 0 ? 0 : min(route, rules.routeLimit * 1_000), routePercent: routePercent,
            season: season == 0 ? nil : .rivalCarriers, seasonPercent: season, seasonEnds: season == 0 ? nil : ends)
        return FreightOffer(lane: lane, time: offer.postedAt, premiums: offer.premiums, demand: demand)
    }
}
