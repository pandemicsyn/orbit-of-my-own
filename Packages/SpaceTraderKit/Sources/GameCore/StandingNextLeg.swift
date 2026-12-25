import Foundation

// Look one stop ahead (beta 25 #4). A line with `weighsNextLeg` set ranks
// its first distinct departures, at most `LookaheadLimits.maximumCandidates`,
// by the developer comparison's two-leg totals (StandingLookahead.swift):
// leg one projected from public information, leg two the line's own one-leg
// pick on a conservative public estimate of the next dock. It books only the
// departure chosen here. The second load is never signed, bought or
// authorized: the line searches again, with its ordinary ranking, when it
// docks. The approval preview, `nextStandingLoad` and the departure itself
// all choose through `standingChoice`, so they agree.

/// Why a line that weighs the next leg flew its own one-leg pick without
/// a two-leg comparison deciding it.
public enum NextLegFallback: Equatable, Sendable {
    /// This is the line's last flight: nothing follows it to weigh.
    case lastFlight
    /// Every eligible departure is the same destination and load.
    case onlyChoice
    /// The line's own pick could not be projected or reconciled with its
    /// quote, or the comparison could not be made: nothing is weighed.
    case unprojected
    /// The pick's landing is forecast to reach the cash target, ending the line.
    case reachesTarget
    /// No other departure projected, or each one would leave the line
    /// stopped or without work at its landing, or land after the
    /// authorization ends, while the pick would not.
    case noComparableAlternative
}

public enum NextLegDecision: Equatable, Sendable {
    /// Compared: the line's own one-leg pick is also best over two legs.
    case kept
    /// Compared: the line flies a different departure, `rank` in its
    /// one-leg order (always 2 or more).
    case changed(rank: Int)
    /// The line flies its one-leg pick without a two-leg ranking deciding it.
    case fallback(NextLegFallback)
}

/// What a forecast in `StandingWeighing` rests on. None of it is promised.
public enum NextLegUncertainty: Equatable, Sendable {
    /// The first landing's sale and wallet are projected with today's
    /// published news only.
    case projectedLanding
    /// The possible second load is a forecast on a public estimate of that
    /// port's board, at the lowest season pay the rules allow. It is never
    /// booked or authorized now; the line searches again when it docks.
    case forecastSecondLoad
    /// The landing falls after the published passenger shift, so no party
    /// is counted there.
    case unpublishedParties
}

/// Why the line chose its departure when it weighs the next leg.
public struct StandingWeighing: Sendable {
    public let decision: NextLegDecision
    /// Departures projected for the comparison, the flown one included.
    public let compared: Int
    /// Flights the line has left, this one included.
    public let flightsLeft: Int
    /// Two candidates are over 2 KB: held on the heap, so a preview or a
    /// departure deep in an offline catch-up stays small on a worker stack.
    private let rows: Rows

    private final class Rows: Sendable {
        let flown: StandingLookahead.Candidate?
        let alternative: StandingLookahead.Candidate?
        init(_ flown: StandingLookahead.Candidate?, _ alternative: StandingLookahead.Candidate?) {
            self.flown = flown
            self.alternative = alternative
        }
    }

    init(decision: NextLegDecision, flown: StandingLookahead.Candidate?, alternative: StandingLookahead.Candidate?,
         compared: Int, flightsLeft: Int) {
        self.decision = decision
        self.compared = compared
        self.flightsLeft = flightsLeft
        rows = Rows(flown, alternative)
    }

    /// The departure flown, with what may follow it. Nil unless it was
    /// projected: never for `.lastFlight`, `.onlyChoice` or `.unprojected`.
    public var flown: StandingLookahead.Candidate? { rows.flown }
    /// The best-ranked departure compared and not flown: the runner-up when
    /// kept, the line's own one-leg pick when changed, the first one set
    /// aside for `.noComparableAlternative`.
    public var alternative: StandingLookahead.Candidate? { rows.alternative }

    public var changed: Bool {
        if case .changed = decision { return true }
        return false
    }

    /// The flown departure's possible second load: a forecast, never booked.
    public var possibleNext: StandingLookahead.SecondLeg? {
        if case .next(let leg)? = flown?.then { return leg }
        return nil
    }

    public var uncertainties: [NextLegUncertainty] {
        guard let flown else { return [] }
        var list: [NextLegUncertainty] = [.projectedLanding]
        if flown.searched { list.append(.forecastSecondLoad) }
        if flown.searched && !flown.passengersPublished { list.append(.unpublishedParties) }
        return list
    }
}

/// The departure a standing line takes from this dock now.
public struct StandingChoice: Sendable {
    public let quote: StandingQuote
    /// Nil unless the line weighs the next leg.
    public let weighing: StandingWeighing?
}

extension StandingLookahead.Continuation {
    /// The line stops, or finds nothing to fly, at this landing.
    var strands: Bool {
        switch self {
        case .missing, .stops: return true
        case .next, .tripLimit, .cashGoal: return false
        }
    }
}

public extension GameTransferPlanner {
    /// What `line` flies from this dock now, as a fresh approval would:
    /// `line.trips` flights left. Without `weighsNextLeg` this is the first
    /// of `standingDepartures`, exactly.
    func standingChoice(_ line: StandingOrders, from state: GameState, catalog: GameCatalog) throws -> StandingChoice {
        let search = try standingDepartures(line, from: state, catalog: catalog)
        return try standingChoice(search, from: state, catalog: catalog, flightsLeft: line.trips,
                                  until: state.currentTime.addingDays(TradeInstruction.maximumRouteDays))
    }
}

extension GameTransferPlanner {
    /// Choose among `search`'s departures, made at `state`'s dock. Throws
    /// exactly as `search.best()` does when there is nothing to fly. Only
    /// `search` is ranked here: each landing's own search keeps the line's
    /// one-leg order, so the comparison never nests. `until` is the last
    /// landing the run's authorization allows.
    func standingChoice(_ search: StandingSearch, from state: GameState, catalog: GameCatalog,
                        flightsLeft: Int, until: GameTime) throws -> StandingChoice {
        // Kept small: in Debug every temporary has its own slot, and the
        // comparison's projections and searches run on top of this frame,
        // deep inside an offline catch-up.
        let pick = try search.best()
        guard search.line.weighsNextLeg else { return StandingChoice(quote: pick, weighing: nil) }
        if let unweighed = StandingWeighing.unweighed(search, flightsLeft: flightsLeft) {
            return StandingChoice(quote: pick, weighing: unweighed)
        }
        // A comparison that cannot be made leaves the line on its own pick.
        let comparison = try? standingLookahead(search, line: search.line.flying(flightsLeft), from: state, catalog: catalog,
                                                candidates: LookaheadLimits.maximumCandidates, board: .conservative)
        return try StandingChoice.weighed(pick, from: search, comparison: comparison, ledger: state.ledger,
                                          now: state.currentTime, until: until, flightsLeft: flightsLeft)
    }
}

private extension StandingOrders {
    /// The endings follow the run, not a fresh approval.
    func flying(_ flightsLeft: Int) -> StandingOrders {
        var remaining = self
        remaining.trips = flightsLeft
        return remaining
    }
}

extension StandingChoice {
    static func weighed(_ pick: StandingQuote, from search: StandingSearch, comparison: StandingLookahead?,
                        ledger: VoyageLedger, now: GameTime, until: GameTime, flightsLeft: Int) throws -> StandingChoice {
        guard let comparison, let mine = comparison.linePick else {
            return StandingChoice(quote: pick, weighing: StandingWeighing(
                decision: .fallback(.unprojected), flown: nil, alternative: nil,
                compared: comparison?.candidates.count ?? 0, flightsLeft: flightsLeft))
        }
        let weighing = StandingWeighing.weigh(
            mine, against: comparison.candidates.filter { $0.first.rank != 1 }, priority: search.line.priority,
            ledger: ledger, now: now, until: until, flightsLeft: flightsLeft)
        guard weighing.changed, let flown = weighing.flown else { return StandingChoice(quote: pick, weighing: weighing) }
        return StandingChoice(quote: try search.quote(flown.first.plan), weighing: weighing)
    }
}

extension StandingWeighing {
    /// Why nothing is weighed before projecting anything: no flight after
    /// this one, or a single destination and load to choose from.
    static func unweighed(_ search: StandingSearch, flightsLeft: Int) -> StandingWeighing? {
        func fallback(_ why: NextLegFallback) -> StandingWeighing {
            StandingWeighing(decision: .fallback(why), flown: nil, alternative: nil, compared: 0, flightsLeft: flightsLeft)
        }
        guard flightsLeft > 1 else { return fallback(.lastFlight) }
        guard let first = search.departures.first.map(GameTransferPlanner.lookaheadKey),
              search.departures.contains(where: { GameTransferPlanner.lookaheadKey($0) != first }) else { return fallback(.onlyChoice) }
        return nil
    }

    /// The verdict on the line's own projected pick, `mine`, against the
    /// other projected departures, in the line's order.
    static func weigh(_ mine: StandingLookahead.Candidate, against others: [StandingLookahead.Candidate],
                      priority: TradePriority, ledger: VoyageLedger, now: GameTime, until: GameTime,
                      flightsLeft: Int) -> StandingWeighing {
        let compared = 1 + others.count
        func verdict(_ decision: NextLegDecision, _ flown: StandingLookahead.Candidate,
                     _ alternative: StandingLookahead.Candidate?) -> StandingWeighing {
            StandingWeighing(decision: decision, flown: flown, alternative: alternative,
                             compared: compared, flightsLeft: flightsLeft)
        }
        if case .cashGoal = mine.then { return verdict(.fallback(.reachesTarget), mine, nil) }
        // A departure that would strand the line, or land after its
        // authorization, never replaces a pick that would not.
        let rivals = others.filter { other in
            (mine.then.strands || !other.then.strands)
                && Int128(now.elapsedSeconds) + Int128(other.first.elapsedSeconds) <= Int128(until.elapsedSeconds)
        }
        guard !rivals.isEmpty else { return verdict(.fallback(.noComparableAlternative), mine, others.first) }
        // The same stable ranking as one leg, on each departure's two-leg
        // net and rate; equal outcomes keep the line's order.
        let ranked = TradeAdvice([], ledger: ledger).ranked(
            [mine] + rivals, priority, immediate: true,
            plan: { $0.first.plan }, net: { $0.totalNet }, rate: { $0.ratePerDay })
        guard let best = ranked.first, best.first.rank != 1 else {
            return verdict(.kept, mine, ranked.first { $0.first.rank != 1 })
        }
        return verdict(.changed(rank: best.first.rank), best, mine)
    }
}

/// A permission that starts off. It is saved only while on: an absent key
/// or `false` reads as off, and off writes nothing, so terms approved
/// before the permission existed encode exactly as they did.
@propertyWrapper
public struct OptInFlag: Codable, Equatable, Sendable {
    public var wrappedValue: Bool

    public init(wrappedValue: Bool) { self.wrappedValue = wrappedValue }

    public init(from decoder: Decoder) throws {
        wrappedValue = try decoder.singleValueContainer().decode(Bool.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

// Synthesized coding picks these over the generic members wherever the
// wrapper is used, as for `OptionalSnapshot`.
public extension KeyedDecodingContainer {
    func decode(_: OptInFlag.Type, forKey key: Key) throws -> OptInFlag {
        OptInFlag(wrappedValue: try decodeIfPresent(Bool.self, forKey: key) ?? false)
    }
}

public extension KeyedEncodingContainer {
    mutating func encode(_ flag: OptInFlag, forKey key: Key) throws {
        if flag.wrappedValue { try encode(true, forKey: key) }
    }
}
