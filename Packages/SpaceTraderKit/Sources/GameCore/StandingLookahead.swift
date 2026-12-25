import Foundation

// Two-leg comparison for a standing line. The developer report reads it
// directly. A live line reads it only when the captain set
// `weighsNextLeg` (StandingNextLeg.swift); otherwise it still flies the
// first of `standingDepartures`. See LOOKAHEAD.md.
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
    /// in the worst carrier season its rules can draw there.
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
        try line.checkCircuitStart(at: state.player.currentStation)
        let search = try standingDepartures(line, from: state, catalog: catalog)
        return try standingLookahead(search, line: line, from: state, catalog: catalog, candidates: candidates, board: board)
    }

    /// The same comparison for a search already made at this dock, counted
    /// as its one search there. `line` supplies the endings: its `trips`
    /// counts this departure and those after it. Leg two always ranks with
    /// the line's own one-leg order, never with this comparison.
    internal func standingLookahead(_ search: StandingSearch, line: StandingOrders, from state: GameState,
                                    catalog: GameCatalog, candidates: Int,
                                    board: LookaheadBoard) throws -> StandingLookahead {
        var searches = 1, projections = 0
        let departures = search.departures
        guard !departures.isEmpty else {
            return StandingLookahead(line: line, board: board, start: state.currentTime, considered: 0, candidates: [],
                                     skipped: [], shortfall: search.shortfall, searches: searches, projections: projections)
        }
        let serviced = try Self.lookaheadStart(search, from: state, catalog: catalog)
        var results: [StandingLookahead.Candidate] = []
        var skipped: [(rank: Int, reason: String)] = []
        for rank in Self.lookaheadRanks(departures, candidates: candidates) {
            let quote = try search.quote(departures[rank - 1])
            guard quote.leg.departure == state.currentTime else {
                skipped.append((rank, "Waits to depart; a line leaves now."))
                continue
            }
            precondition(projections < LookaheadLimits.maximumProjections)
            projections += 1
            // Debug builds give every temporary its own stack slot, so each
            // deep call (the projection, the landing's search) is made from
            // a small frame, with the bookkeeping in helpers around it.
            let trip: LegProjection
            do {
                trip = try project(quote.leg, from: serviced, catalog: catalog)
            } catch let issue as CommandRejection {
                skipped.append((rank, issue.message))
                continue
            }
            guard case let (first, stop)? = Self.lookaheadFirstLeg(rank: rank, quote: quote, trip: trip, serviceCost: search.serviceCost,
                                                              line: line, from: state) else {
                skipped.append((rank, "The projection does not match the quoted spend."))
                continue
            }
            let (then, searched) = try lookaheadEnding(stop, after: trip, line: line, from: state, catalog: catalog,
                                                       board: board, searches: &searches)
            results.append(Self.lookaheadCandidate(first, then: then, searched: searched, after: trip, from: state))
        }
        return StandingLookahead(line: line, board: board, start: state.currentTime, considered: departures.count,
                                 candidates: results, skipped: skipped, shortfall: nil,
                                 searches: searches, projections: projections)
    }
}

extension GameTransferPlanner {
    /// The serviced hull the search checked, as the line pays before it leaves.
    static func lookaheadStart(_ search: StandingSearch, from state: GameState, catalog: GameCatalog) throws -> GameState {
        var serviced = state
        serviced.orders = CaptainOrders()
        if search.serviceCost > 0, let ship = serviced.player.boardedShip {
            let repair = try serviced.serviceQuote(for: ship.id, catalog: catalog)
            guard repair.cost == search.serviceCost else { throw CommandRejection.arithmetic }
            _ = try serviced.service(repair, catalog: catalog)
        }
        return serviced
    }

    /// The first `candidates` places, counted from 1, that are a distinct
    /// destination and load: one per load, at its best-ranked burn, so a
    /// single job flown three ways does not fill the comparison.
    static func lookaheadRanks(_ departures: [LoadPlan], candidates: Int) -> [Int] {
        var seen: Set<String> = []
        return Array(departures.indices.filter { seen.insert(lookaheadKey(departures[$0])).inserted }.prefix(candidates).map { $0 + 1 })
    }

    /// Leg one as projected, with why the line would stop at its landing.
    /// Nil unless the departure costs what the line approved, once, within
    /// its cap and protected cash, and the landing reconciles.
    static func lookaheadFirstLeg(rank: Int, quote: StandingQuote, trip: LegProjection, serviceCost: Int,
                                  line: StandingOrders, from state: GameState) -> (StandingLookahead.FirstLeg, stop: String?)? {
        let arrival = trip.arrival
        let spent = trip.spend + serviceCost
        guard spent == quote.spent, spent <= line.maximumSpend,
              state.player.credits - spent >= line.cashReserve,
              Int128(arrival.player.credits) == Int128(trip.startCredits) - Int128(trip.spend) + Int128(trip.receipt.proceeds)
        else { return nil }
        let landing = LookaheadLanding(trip, line: line, serviceCost: serviceCost)
        let first = StandingLookahead.FirstLeg(
            rank: rank, plan: quote.plan, destination: quote.plan.destination, spent: spent, serviceCost: serviceCost,
            forecastNet: quote.net, projectedNet: landing.net,
            elapsedSeconds: trip.flight.arrivesAt.elapsedSeconds - state.currentTime.elapsedSeconds,
            creditsAtArrival: landing.credits)
        return (first, landing.stop)
    }

    /// What follows leg one's landing, and whether the line searched there.
    func lookaheadEnding(_ stop: String?, after trip: LegProjection, line: StandingOrders, from state: GameState,
                         catalog: GameCatalog, board: LookaheadBoard,
                         searches: inout Int) throws -> (StandingLookahead.Continuation, searched: Bool) {
        if let stop { return (.stops(stop), false) }
        let credits = trip.arrival.player.credits
        // The line checks its target before counting trips.
        if let goal = line.stopAtCash, credits >= goal { return (.cashGoal(credits: credits, goal: goal), false) }
        if line.trips <= 1 { return (.tripLimit, false) }
        precondition(searches < LookaheadLimits.maximumSearches)
        searches += 1
        do {
            let next = try lookaheadSearch(after: trip, line: line, from: state, catalog: catalog, board: board)
            return (Self.lookaheadNext(next, line: line), true)
        } catch let issue as CommandRejection {
            return (.stops(issue.message), true)
        }
    }

    /// The line's own search at the public estimate of the landing dock.
    private func lookaheadSearch(after trip: LegProjection, line: StandingOrders, from state: GameState,
                                 catalog: GameCatalog, board: LookaheadBoard) throws -> StandingSearch {
        let dock = LookaheadScenario(arrival: trip.arrival, now: state, catalog: catalog, board: board)
        return try standingDepartures(line, from: dock.state, catalog: dock.catalog)
    }

    static func lookaheadNext(_ next: StandingSearch, line: StandingOrders) -> StandingLookahead.Continuation {
        if let shortfall = next.shortfall { return .missing(shortfall, waitDays: line.waitDays) }
        guard let pick = next.departures.first, let cost = next.spend(pick) else {
            return .stops("The next departure is over the line's budget.")
        }
        return .next(.init(plan: pick, destination: pick.destination, spent: cost,
                           serviceCost: next.serviceCost, net: pick.forecast.net - next.serviceCost,
                           elapsedSeconds: pick.forecast.elapsedSeconds, eligible: next.departures.count))
    }

    static func lookaheadCandidate(_ first: StandingLookahead.FirstLeg, then: StandingLookahead.Continuation, searched: Bool,
                                   after trip: LegProjection, from state: GameState) -> StandingLookahead.Candidate {
        var net = Int128(first.projectedNet), seconds = Int128(first.elapsedSeconds)
        switch then {
        case .next(let leg):
            net += Int128(leg.net)
            seconds += Int128(leg.elapsedSeconds)
        case .missing(_, let days):
            seconds += Int128(days) * Int128(CoreLoopCommandHandler.gameDaySeconds)
        case .tripLimit, .cashGoal, .stops:
            break
        }
        return .init(first: first, then: then, searched: searched,
                     passengersPublished: LookaheadScenario.publishes(trip.arrival.currentTime, now: state.currentTime),
                     totalNet: Int(clamping: net), totalSeconds: Int64(clamping: seconds))
    }

    /// One comparison slot per destination and load. A job flown with a
    /// party is a different load from the same job flown alone.
    static func lookaheadKey(_ plan: LoadPlan) -> String {
        lookaheadKey(to: plan.destination, job: plan.offer?.id, cabin: plan.cabin != nil, goods: plan.purchases.map(\.commodity))
    }

    static func lookaheadKey(to destination: StationID, job: String?, cabin: Bool, goods: [CommodityID]) -> String {
        let load = job.map { $0 + (cabin ? "+cabin" : "") }
            ?? (cabin ? "cabin" : goods.map(\.rawValue).sorted().joined(separator: "+"))
        return destination.rawValue + "|" + load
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
            let priced = dock
            posted.offers = posted.offers.compactMap { offer in
                guard offer.eventID == nil, offer.commission == nil, catalog.takesMarketRate(offer.originalLane) else { return offer }
                return priced.conservativeOffer(offer, catalog: catalog)
            }
            dock.board = posted
        }
        state = dock
        self.catalog = known
    }
}

extension GameState {
    /// `offer` as the posting rule prices it here with the worst season
    /// the catalog's rules can draw on the public calendar, never the
    /// seed's draw. Nil when those terms cannot be posted.
    func conservativeOffer(_ offer: FreightOffer, catalog: GameCatalog) -> FreightOffer? {
        guard offer.postedAt == currentTime else { return nil }
        let lane = offer.originalLane
        return FreightOffer(lane: lane, time: offer.postedAt, premiums: offer.premiums,
                            demand: freightDemand(for: lane, catalog: catalog, season: .worstPossible))
    }
}

/// What a standing line books at a projected landing, as `settleStanding`
/// settles it. The projection always sells; the line sells a spot load
/// only at or above its floor, built from the flown manifest. Below it the
/// cargo stays aboard, no sale is credited and the line stops.
struct LookaheadLanding: Equatable {
    /// The receipt's net after service, without a refused sale.
    let net: Int
    let credits: Int
    /// Why the line stops at this landing, if it does.
    let stop: String?

    init(_ trip: LegProjection, line: StandingOrders, serviceCost: Int) {
        let load = trip.flight.manifest
        let floor = load.contract == nil && load.passengers == nil
            ? Int128(line.minimumNet) + Int128(serviceCost) + Int128(load.fuelValue) + Int128(load.fees) + Int128(load.basis)
            : nil
        let refused = floor.map { Int128(trip.spotProceeds) < $0 } ?? false
        let unsold = refused
            ? trip.receipt.sales.filter { $0.kind == .spot }.reduce(Int128(0)) { $0 + Int128($1.proceeds) - Int128($1.basis.cost) }
            : 0
        net = Int(clamping: Int128(trip.net) - unsold - Int128(serviceCost))
        credits = refused ? trip.arrival.player.credits - trip.spotProceeds : trip.arrival.player.credits
        if refused {
            stop = "Bids below the line's floor; cargo kept aboard."
        } else if trip.arrival.player.boardedShip?.lots.isEmpty != true {
            stop = "Cargo would remain aboard at the landing."
        } else if Int128(trip.net) < Int128(line.minimumNet) + Int128(serviceCost) {
            stop = "Settlement below the authorized floor."
        } else {
            stop = nil
        }
    }
}
