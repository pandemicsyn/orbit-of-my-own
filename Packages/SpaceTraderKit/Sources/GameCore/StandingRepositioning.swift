import Foundation
import OrbitalMechanics

// Flying empty on a fixed standing line (beta 25, item 5).
//
// A captain may give a two-port line or a circuit of at least two flights a
// run-wide allowance, `StandingOrders.repositionBudget`. When, and only
// when, the line's own search finds no paying load to its next port, at
// least two flights remain, the previous flight was not itself empty and
// nothing is aboard, the line may take one unladen hop to exactly that
// next port. It does so only on positive evidence: the line's own pick at
// the projected landing, searched on the conservative public board of
// `LookaheadScenario`, must clear the line's minimum net after paying for
// the hop. The evidence is a forecast. Nothing is signed, booked, bought or
// sold for it, and the landing searches the real board again; finding
// nothing there, the line waits or stops as it always has.
//
// The hop costs its fuel burned (tank fuel included, at the origin's
// price), fees and any wear service before it. Its wallet outlay is the
// propellant pumped, fees and service. The allowance is charged at
// departure by the larger of the two and never refunded, even if the
// captain cancels in flight. The hop counts as a flight of the line and
// its landing as one `StandingActivity.Load.empty`.
//
// `StandingRepositioning` on the summary is the authority for what was
// flown empty and what the allowance has used. The activity record and
// log entries only explain it.

/// What one unladen hop costs and why it qualifies, from public
/// information at this berth. Read-only: the departure itself recomputes
/// nothing else and refuses if the real flight differs.
public struct EmptyLegQuote: Sendable {
    /// The hop as dispatched: no purchases, job, cabin or sale.
    public let leg: ScheduledLeg
    public var origin: StationID { leg.origin }
    public var destination: StationID { leg.destination }
    public var burn: BurnProfile { leg.burn }
    public let arrives: GameTime
    /// Wear service paid here before leaving, as the line authorizes it.
    public let serviceCost: Int
    /// The value of the propellant burned at this port's price, tank fuel
    /// included.
    public let fuelBurned: Int
    /// Propellant pumped here to fly the hop and keep the arrival reserve.
    public let fuelBought: Int
    public let fees: Int
    /// The hop's net cost: fuel burned, fees and service, each once.
    public let cost: Int
    /// Cash out here: propellant pumped, fees and service.
    public let outlay: Int
    /// What the allowance is charged at departure: the larger of `cost`
    /// and `outlay`.
    public let charge: Int
    /// The allowance left before this hop.
    public let allowance: Int
    public var allowanceLeft: Int { allowance - charge }
    /// The paying departure the evidence found at the projected landing.
    public let onward: RepositionOnward
    /// What the evidence cannot know.
    public var uncertainty: [RepositionUncertainty] {
        onward.passengersPublished ? [.forecastOnly] : [.forecastOnly, .passengersUnpublished]
    }
}

/// The line's own pick at the projected landing of an empty hop, on the
/// conservative public board. A forecast: never signed or booked.
public struct RepositionOnward: Sendable {
    public let plan: LoadPlan
    public var destination: StationID { plan.destination }
    /// What it would spend there, service included.
    public let spent: Int
    public let serviceCost: Int
    /// Forecast net after its own service.
    public let net: Int
    /// `net` less the empty hop's cost: at least the line's minimum net.
    public let netAfterEmpty: Int
    /// How many departures the line could take there.
    public let eligible: Int
    public let departs: GameTime
    public let arrives: GameTime
    /// False when the landing falls in a later passenger shift than the
    /// one published now, so no public parties were counted.
    public let passengersPublished: Bool
}

public enum RepositionUncertainty: String, CaseIterable, Sendable {
    /// The onward load is estimated on a conservative public board with
    /// markets moved only by published news. It is not signed, booked or
    /// bought; the line searches the real board again at landing and, with
    /// nothing there, waits or stops.
    case forecastOnly
    /// The landing falls after the published passenger shift, so the
    /// evidence counts no public parties there.
    case passengersUnpublished
}

/// Why a line with nothing to fly does not take an empty hop. The line
/// then waits for a load or stops exactly as it would without an allowance.
public enum RepositionDecline: Error, Equatable, Sendable {
    /// The line has no repositioning allowance.
    case notAllowed
    /// A paying load qualifies: the line flies it instead.
    case loadQualifies
    /// Fewer than two flights remain: an empty hop could not be followed
    /// by the paying flight that justifies it.
    case lastFlight(remaining: Int)
    /// The previous flight was empty. Two empty hops never follow each
    /// other, across waits, reloads and time away.
    case afterEmptyLeg
    /// Signed work or cargo is aboard.
    case holdNotEmpty
    /// No burn can fly the hop now within the tank, the fuel reserve and
    /// the 50-year authorization.
    case noFlight(CommandRejection)
    /// The hop's outlay, service included, is over the per-departure cap.
    case overCap(outlay: Int, cap: Int)
    /// The hop would spend protected cash.
    case cashReserve(outlay: Int, available: Int)
    /// The allowance left cannot cover the hop's charge.
    case overAllowance(charge: Int, remaining: Int)
    /// Nothing the line approves leaves the next port on the conservative
    /// public board.
    case noOnward(StandingShortfall)
    /// The line could not start again at the next port.
    case onwardRefused(CommandRejection)
    /// The onward load would land after the 50-year authorization.
    case onwardBeyondHorizon
    /// The best onward load nets `onwardNet` after its service, short of
    /// the line's `floor` once the hop's `emptyCost` is paid.
    case onwardBelowFloor(onwardNet: Int, emptyCost: Int, floor: Int)
    /// The real departure did not match its quote: nothing was flown.
    case quoteChanged(CommandRejection)

    public var message: String {
        switch self {
        case .notAllowed: "No empty-leg allowance."
        case .loadQualifies: "A paying load qualifies."
        case .lastFlight: "No paying flight would remain after an empty hop."
        case .afterEmptyLeg: "The last flight was already empty."
        case .holdNotEmpty: "Cargo or signed work is aboard."
        case .noFlight(let issue): "No empty hop can fly now: \(issue.message)"
        case .overCap(let outlay, let cap): "An empty hop costs \(outlay) cr here, over the \(cap) cr cap."
        case .cashReserve(let outlay, let available): "An empty hop costs \(outlay) cr, with \(available) cr above the reserve."
        case .overAllowance(let charge, let remaining): "An empty hop would use \(charge) cr of the \(remaining) cr allowance left."
        case .noOnward: "No paying load is in sight at the next port."
        case .onwardRefused(let issue): "The line could not leave the next port: \(issue.message)"
        case .onwardBeyondHorizon: "The next paying flight would land past the 50-year authorization."
        case .onwardBelowFloor(let net, let cost, let floor):
            "The next paying load nets \(net) cr, short of the \(cost) cr empty hop plus the \(floor) cr floor."
        case .quoteChanged(let issue): "The empty hop changed before departure: \(issue.message)"
        }
    }

    /// How far the check got, to name the most telling refusal across burns.
    fileprivate var stage: Int {
        switch self {
        case .notAllowed, .loadQualifies, .lastFlight, .afterEmptyLeg, .holdNotEmpty: 0
        case .noFlight: 1
        case .overCap, .cashReserve: 2
        case .overAllowance: 3
        case .onwardRefused, .noOnward: 4
        case .onwardBeyondHorizon: 5
        case .onwardBelowFloor: 6
        case .quoteChanged: 7
        }
    }
}

/// Either an empty hop the line may take now, or why not.
public enum StandingRepositionCheck: Sendable {
    case empty(EmptyLegQuote)
    case declined(RepositionDecline)
}

/// What a standing line would fly first from this berth, as its dispatch
/// chooses it.
public enum StandingFirstFlight: Sendable {
    /// A paying load qualifies: the departure dispatch takes, chosen as
    /// `standingChoice` chooses it (weighed when the line weighs the next
    /// leg; otherwise the first of `standingDepartures`).
    case load(StandingChoice)
    /// No paying load qualifies and the line takes this empty hop.
    case empty(EmptyLegQuote)
    /// Nothing to fly. The line waits for up to its `waitDays`, then
    /// stops, as always. `declined` says why no empty hop qualifies; nil
    /// when the line has no allowance.
    case none(StandingShortfall, declined: RepositionDecline?)
}

/// The authority for a line's empty hops: what the allowance has been
/// charged and the latest hop. Kept on `StandingReport`; absent until the
/// first hop, so lines without one keep their exact save format.
public struct StandingRepositioning: Codable, Equatable, Sendable {
    public struct Leg: Codable, Equatable, Sendable {
        public let journey: JourneyID
        /// The run number the log gives it: 1 for the first flight.
        public let flight: Int
        public let origin: StationID
        public let destination: StationID
        public let departed: GameTime
        public let arrives: GameTime
        public let fuelBurned: Int
        public let fees: Int
        public let service: Int
        /// Cash out at departure, service included.
        public let outlay: Int
        /// The allowance this hop consumed.
        public let charged: Int
        /// The evidence it departed on: the onward load's destination and
        /// forecast net after its own service.
        public let onwardDestination: StationID
        public let onwardNet: Int
        /// Landed and settled by these orders. Stays false for a hop the
        /// captain cancelled in flight.
        public internal(set) var landed: Bool

        /// Fuel burned, fees and service.
        public var cost: Int { Int(clamping: Int128(fuelBurned) + Int128(fees) + Int128(service)) }
    }

    /// Empty hops flown; each also counts as one of the line's flights.
    public internal(set) var departures = 0
    /// Empty hops landed under these orders.
    public internal(set) var landings = 0
    /// Allowance consumed: per hop, the larger of its cost and its outlay.
    public internal(set) var charged = 0
    /// Net cost of every hop: fuel burned, fees and service.
    public internal(set) var cost = 0
    /// Cash out for every hop, service included.
    public internal(set) var outlay = 0
    /// Service paid before hops: part of both `cost` and `outlay`, and of
    /// the summary's `serviceCost`, counted once.
    public internal(set) var service = 0
    public internal(set) var last: Leg?

    /// The allowance `terms` leaves after what was charged.
    public func remaining(of terms: StandingOrders) -> Int? {
        terms.repositionBudget.map { $0 - charged }
    }

    static func unladen(_ manifest: FlightManifest) -> Bool {
        manifest.cargo.isEmpty && manifest.contract == nil && manifest.passengers == nil && !manifest.sponsored
            && manifest.forecastSales.isEmpty
    }
}

/// The figures of one empty hop, on the log entries of its departure and
/// of its first arrival.
public struct EmptyLegEntry: Codable, Equatable, Sendable {
    public let journey: JourneyID
    /// Fuel burned, fees and service.
    public let cost: Int
    /// Cash out at departure, service included.
    public let outlay: Int
    /// The allowance consumed at departure.
    public let charged: Int
    /// The allowance left after this hop.
    public let allowanceLeft: Int

    var isValid: Bool {
        cost >= 0 && outlay >= 0 && charged == max(cost, outlay) && allowanceLeft >= 0
    }
}

extension StandingReport {
    /// The allowance the running line has left, nil without one.
    public var repositionAllowanceLeft: Int? {
        terms.repositionBudget.map { $0 - (repositioning?.charged ?? 0) }
    }

    /// Whether `flight`, flown as run `index`, is the line's recorded empty
    /// hop in flight, unladen and exactly as recorded.
    func fliesEmpty(_ flight: ActiveJourney, run index: Int) -> Bool {
        guard let leg = repositioning?.last, !leg.landed, leg.journey == flight.id, leg.flight == index + 1 else { return false }
        return StandingRepositioning.unladen(flight.manifest) && leg.origin == flight.origin
            && leg.destination == flight.destination && leg.departed == flight.departedAt
            && leg.arrives == flight.arrivesAt && leg.fuelBurned == flight.manifest.fuelValue
            && leg.fees == flight.manifest.fees
    }

    /// What the engine guarantees by construction for the empty hops and
    /// their allowance. A save that breaks it is refused.
    func checkRepositioning(in state: GameState) -> Bool {
        let empties = activity?.landings.empty ?? 0
        guard let record = repositioning else {
            // Only an empty hop lands with nothing aboard.
            return empties == 0
        }
        guard let budget = terms.repositionBudget, let routes = terms.routePorts, routes.count >= 2 else { return false }
        let r = record
        let last = r.last
        guard r.departures >= 1, last != nil, r.landings >= 0, r.landings <= r.departures, r.departures - r.landings <= 1,
              r.landings <= arrived, Int128(r.departures) * 2 <= Int128(arrived) + 2,
              r.charged >= 0, r.cost >= 0, r.outlay >= 0, r.service >= 0, r.charged <= budget,
              r.charged >= r.cost, r.charged >= r.outlay, Int128(r.charged) <= Int128(r.cost) + Int128(r.outlay),
              r.service <= serviceCost, r.service <= r.outlay, r.service <= r.cost,
              empties <= r.landings, activity?.fromApproval != true || empties == r.landings,
              let leg = last else { return false }
        let horizon = started.addingDays(TradeInstruction.maximumRouteDays)
        guard (1...terms.trips).contains(leg.flight), leg.flight <= arrived + 1,
              leg.departed >= started, leg.departed <= state.currentTime, leg.departed < leg.arrives, leg.arrives <= horizon,
              terms.origin(ofRun: leg.flight - 1) == leg.origin, terms.nextPort(from: leg.origin) == leg.destination,
              terms.nextPort(from: leg.destination) == leg.onwardDestination,
              leg.fuelBurned >= 0, leg.fees >= 0, leg.service >= 0, leg.outlay >= leg.service,
              leg.outlay <= terms.maximumSpend,
              leg.charged == max(leg.cost, leg.outlay), leg.charged <= r.charged, leg.cost <= r.cost,
              leg.outlay <= r.outlay, leg.service <= r.service,
              Int128(leg.onwardNet) - Int128(leg.cost) >= Int128(terms.minimumNet),
              // The last hop's landing is the latest the line counted.
              leg.landed == (r.landings == r.departures) else { return false }
        // Cross-checks against what the log and the activity still hold of
        // the hop; neither is the authority, but neither may disagree.
        let marks = state.orders.entries.filter { $0.emptyLeg?.journey == leg.journey }
        for entry in marks {
            guard let mark = entry.emptyLeg, mark.cost == leg.cost, mark.outlay == leg.outlay, mark.charged == leg.charged,
                  Int128(mark.allowanceLeft) == Int128(budget) - Int128(r.charged),
                  entry.kind == .departed || leg.landed else { return false }
        }
        if let landing = activity?.lastLanding {
            if landing.journey == leg.journey {
                guard leg.landed, landing.flight == leg.flight, landing.load == .empty else { return false }
            } else if leg.landed, landing.flight <= leg.flight {
                return false
            }
        }
        if leg.landed {
            return leg.flight <= arrived && leg.arrives <= (end?.date ?? state.currentTime)
        }
        guard leg.flight == arrived + 1 else { return false }
        if let end {
            // Cancelled while the hop flew; it lands outside these orders.
            return end.kind == .cancelled && end.date >= leg.departed && end.date <= leg.arrives
        }
        guard let run = state.orders.active, run.journey == leg.journey, run.index == leg.flight - 1,
              currentService == leg.service, let flight = state.activeJourney else { return false }
        // The fuel pumped for the hop is among this port's purchases.
        return fliesEmpty(flight, run: run.index)
            && Int128(leg.outlay) - Int128(leg.service) <= Int128(flight.manifest.fuelPurchases)
    }
}

/// Where a line stands for an empty hop: the flight about to leave, the
/// allowance left, whether the previous flight was empty and its horizon.
struct RepositionContext {
    let run: Int
    let remaining: Int
    let previousEmpty: Bool
    let end: GameTime

    /// A line about to be approved here.
    static func fresh(_ line: StandingOrders, at now: GameTime) -> RepositionContext? {
        line.repositionBudget.map {
            RepositionContext(run: 0, remaining: $0, previousEmpty: false,
                              end: now.addingDays(TradeInstruction.maximumRouteDays))
        }
    }

    /// The running line at its berth, from its own summary.
    static func running(_ run: OrderRun, report: StandingReport) -> RepositionContext? {
        guard let left = report.repositionAllowanceLeft else { return nil }
        return RepositionContext(run: run.index, remaining: left,
                                 previousEmpty: report.repositioning?.last?.flight == run.index,
                                 end: run.issued.addingDays(TradeInstruction.maximumRouteDays))
    }
}

private extension GameState {
    /// The authorized wear service a standing departure pays first, as
    /// `standingDepartures` priced it.
    mutating func serviceBeforeHop(_ line: StandingOrders, catalog: GameCatalog) throws -> Int {
        guard line.service, let vessel = player.boardedShip, vessel.condition < ShipWear.reserve else { return 0 }
        let repair = try serviceQuote(for: vessel.id, catalog: catalog)
        _ = try service(repair, catalog: catalog)
        return repair.cost
    }
}

extension GameTransferPlanner {
    /// The empty hop `line` may take now, given `search`, its own search
    /// at this berth. Every burn the hull flies is tried once: one
    /// projection, then one search of the conservative public board at its
    /// landing. The best hop clears the floor by the most, then lands
    /// first. Nothing recurses: the onward search never considers a hop.
    ///
    /// Each step runs in its own small frame and returns before the next,
    /// so the deepest search sits only a few frames above the scheduler.
    @inline(never)
    func emptyLeg(_ line: StandingOrders, context: RepositionContext, search: StandingSearch,
                  from state: GameState, catalog: GameCatalog) -> StandingRepositionCheck {
        let terms: HopTerms
        switch hopTerms(line, context: context, search: search, from: state, catalog: catalog) {
        case .success(let found): terms = found
        case .failure(let why): return .declined(why)
        }
        var outcomes: [Result<EmptyLegQuote, RepositionDecline>] = []
        for burn in terms.burns { outcomes.append(consider(burn, terms, from: state, catalog: catalog)) }
        return Self.pick(outcomes)
    }

    /// The hop that clears the floor by the most, then lands first, in burn
    /// order; else the refusal that got furthest.
    @inline(never)
    private static func pick(_ outcomes: [Result<EmptyLegQuote, RepositionDecline>]) -> StandingRepositionCheck {
        var best: EmptyLegQuote?
        var refusal: RepositionDecline?
        for outcome in outcomes {
            switch outcome {
            case .failure(let why):
                if refusal.map({ why.stage > $0.stage }) ?? true { refusal = why }
            case .success(let candidate):
                if let current = best {
                    let gain = candidate.onward.netAfterEmpty, held = current.onward.netAfterEmpty
                    if gain > held || (gain == held && candidate.arrives < current.arrives) { best = candidate }
                } else {
                    best = candidate
                }
            }
        }
        if let best { return .empty(best) }
        return .declined(refusal ?? .noFlight(CommandRejection(.unavailableRoute, "This ship has no burn for the hop.")))
    }
}

/// What every burn of one hop shares: the berth, the next port, the
/// serviced hull and the cash the cap and reserve leave after service.
private struct HopTerms {
    let line: StandingOrders
    let context: RepositionContext
    let port: StationID
    let next: StationID
    let burns: [BurnProfile]
    /// The berth after the line's authorized service, on the heap.
    let serviced: StateBox
    let service: Int
    /// What propellant may cost: the cap after service, or the cash above
    /// the reserve, whichever is less.
    let cash: Int
    /// Cash above the reserve after service.
    let available: Int
}

/// A large value held by reference, so frames under the scheduler stay small.
private final class HeapBox<Value> {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// One burn's projected hop and what it costs, before any evidence.
private struct HopCost {
    let leg: ScheduledLeg
    let trip: LegProjection
    let cost: Int
    let outlay: Int
    let charge: Int
}

private extension GameTransferPlanner {
    /// The checks every burn shares, and the serviced berth.
    @inline(never)
    func hopTerms(_ line: StandingOrders, context: RepositionContext, search: StandingSearch,
                  from state: GameState, catalog: GameCatalog) -> Result<HopTerms, RepositionDecline> {
        guard line.repositionBudget != nil, line.routePorts != nil else { return .failure(.notAllowed) }
        guard search.departures.isEmpty else { return .failure(.loadQualifies) }
        let remaining = line.trips - context.run
        guard remaining >= 2 else { return .failure(.lastFlight(remaining: max(0, remaining))) }
        guard !context.previousEmpty else { return .failure(.afterEmptyLeg) }
        guard let ship = state.player.boardedShip, let port = state.player.currentStation, !state.isTravelling,
              ship.lots.isEmpty, ship.consignments.isEmpty, state.passage == nil else { return .failure(.holdNotEmpty) }
        guard let next = line.nextPort(from: port), let hull = catalog.hulls[ship.hull] else {
            return .failure(.noFlight(CommandRejection(.wrongStation, "This port is not on the line.")))
        }
        var serviced = state
        serviced.orders = CaptainOrders()
        let service: Int
        do {
            service = try serviced.serviceBeforeHop(line, catalog: catalog)
        } catch {
            return .failure(.noFlight((error as? CommandRejection) ?? .arithmetic))
        }
        guard service == search.serviceCost else {
            return .failure(.noFlight(CommandRejection(.staleQuote, "The service quote changed.")))
        }
        guard service <= line.maximumSpend else {
            return .failure(.overCap(outlay: service, cap: line.maximumSpend))
        }
        let available = serviced.player.credits - line.cashReserve
        let cash = min(line.maximumSpend - service, available)
        guard cash >= 0 else { return .failure(.cashReserve(outlay: service, available: available + service)) }
        return .success(HopTerms(line: line, context: context, port: port, next: next,
                                 burns: BurnProfile.allCases.filter(hull.burns.contains), serviced: StateBox(serviced),
                                 service: service, cash: cash, available: available))
    }

    /// One burn: its costs, then the evidence, each returning before the next.
    @inline(never)
    func consider(_ burn: BurnProfile, _ terms: HopTerms, from state: GameState,
                  catalog: GameCatalog) -> Result<EmptyLegQuote, RepositionDecline> {
        switch hopCost(burn, terms, from: state, catalog: catalog) {
        case .success(let priced): evidence(for: priced, terms, from: state, catalog: catalog)
        case .failure(let why): .failure(why)
        }
    }

    /// The hop on `burn` projected from the serviced berth, and its costs.
    @inline(never)
    func hopCost(_ burn: BurnProfile, _ terms: HopTerms, from state: GameState,
                 catalog: GameCatalog) -> Result<HopCost, RepositionDecline> {
        let line = terms.line, service = terms.service
        let leg = ScheduledLeg(origin: terms.port, destination: terms.next, burn: burn, departure: state.currentTime,
                               latestDeparture: state.currentTime, maximumSpend: line.maximumSpend,
                               fuelReserve: line.fuelReserve)
        let trip: LegProjection
        do {
            trip = try project(leg, from: terms.serviced.value, catalog: catalog)
        } catch {
            return .failure(.noFlight((error as? CommandRejection) ?? .arithmetic))
        }
        let flight = trip.flight
        guard StandingRepositioning.unladen(flight.manifest), trip.purchases.isEmpty, flight.arrivesAt <= terms.context.end,
              flight.projectedArrivalFuel >= line.fuelReserve, trip.spend >= 0 else {
            return .failure(.noFlight(CommandRejection(.deadlineMissed, "The hop would land past the authorization or into the reserve.")))
        }
        guard let cost = try? checkedCredits(Int128(flight.manifest.fuelValue) + Int128(flight.manifest.fees) + Int128(service)),
              let outlay = try? checkedCredits(Int128(trip.spend) + Int128(service)) else {
            return .failure(.noFlight(.arithmetic))
        }
        let charge = max(cost, outlay)
        guard outlay <= line.maximumSpend else { return .failure(.overCap(outlay: outlay, cap: line.maximumSpend)) }
        guard trip.spend <= terms.cash else {
            return .failure(.cashReserve(outlay: outlay, available: terms.available + service))
        }
        guard charge <= terms.context.remaining else {
            return .failure(.overAllowance(charge: charge, remaining: terms.context.remaining))
        }
        var dispatched = leg
        // The departure pumps within what the cap and reserve leave.
        dispatched.maximumSpend = terms.cash
        return .success(HopCost(leg: dispatched, trip: trip, cost: cost, outlay: outlay, charge: charge))
    }

    /// The line's own pick at the hop's projected landing, on the
    /// conservative public board, if it clears the floor after the hop.
    @inline(never)
    func evidence(for priced: HopCost, _ terms: HopTerms, from state: GameState,
                  catalog: GameCatalog) -> Result<EmptyLegQuote, RepositionDecline> {
        let dock = HeapBox(LookaheadScenario(arrival: priced.trip.arrival, now: state, catalog: catalog, board: .conservative))
        let onward: StandingSearch
        do {
            onward = try standingDepartures(terms.line, from: dock.value.state, catalog: dock.value.catalog)
        } catch {
            return .failure(.onwardRefused((error as? CommandRejection) ?? .arithmetic))
        }
        return judge(onward, for: priced, at: dock, terms)
    }

    /// Whether the onward search's own pick justifies the hop.
    @inline(never)
    func judge(_ onward: StandingSearch, for priced: HopCost, at dock: HeapBox<LookaheadScenario>,
               _ terms: HopTerms) -> Result<EmptyLegQuote, RepositionDecline> {
        let line = terms.line, landed = dock.value.state.currentTime
        if let shortfall = onward.shortfall { return .failure(.noOnward(shortfall)) }
        guard let pick = onward.departures.first, let spent = onward.spend(pick),
              let quote = try? onward.quote(pick), quote.leg.departure == landed else {
            return .failure(.onwardRefused(CommandRejection(.staleQuote, "The next load would not leave on landing.")))
        }
        let lands = landed.elapsedSeconds + pick.forecast.elapsedSeconds
        guard lands <= terms.context.end.elapsedSeconds else { return .failure(.onwardBeyondHorizon) }
        let net = quote.net
        let after = Int128(net) - Int128(priced.cost)
        guard after >= Int128(line.minimumNet) else {
            return .failure(.onwardBelowFloor(onwardNet: net, emptyCost: priced.cost, floor: line.minimumNet))
        }
        let flight = priced.trip.flight
        return .success(EmptyLegQuote(
            leg: priced.leg, arrives: flight.arrivesAt, serviceCost: terms.service, fuelBurned: flight.manifest.fuelValue,
            fuelBought: priced.trip.fuelCost, fees: flight.manifest.fees, cost: priced.cost, outlay: priced.outlay,
            charge: priced.charge, allowance: terms.context.remaining,
            onward: RepositionOnward(plan: pick, spent: spent, serviceCost: onward.serviceCost, net: net,
                                     netAfterEmpty: Int(clamping: after), eligible: onward.departures.count,
                                     departs: landed, arrives: GameTime(elapsedSeconds: lands),
                                     passengersPublished: dock.value.passengersPublished)))
    }
}

public extension GameTransferPlanner {
    /// What `line` would fly first from this berth, chosen exactly as its
    /// dispatch chooses: the first paying load, else an empty hop that
    /// qualifies, else nothing, with the reason no hop qualifies. For the
    /// running line, docked, this reads its own run, allowance and last
    /// flight; any other terms are previewed as approved here and now.
    /// Read-only. Throws when the line cannot start here at all.
    func standingFirstFlight(_ line: StandingOrders, from state: GameState, catalog: GameCatalog) throws -> StandingFirstFlight {
        let context: RepositionContext?
        var flightsLeft = line.trips, until = state.currentTime.addingDays(TradeInstruction.maximumRouteDays)
        if let run = state.orders.active, run.standing == line, run.journey == nil, !state.isTravelling,
           let report = state.orders.standing, report.end == nil, report.terms == line {
            context = RepositionContext.running(run, report: report)
            (flightsLeft, until) = (line.trips - run.index, run.issued.addingDays(TradeInstruction.maximumRouteDays))
        } else {
            if let goal = line.stopAtCash, state.player.credits >= goal {
                throw CommandRejection(.invalidQuantity, "Already at the cash target. Clear it to keep trading.")
            }
            try line.checkCircuitStart(at: state.player.currentStation)
            context = RepositionContext.fresh(line, at: state.currentTime)
        }
        let search = try standingDepartures(line, from: state, catalog: catalog)
        if !search.departures.isEmpty {
            return .load(try standingChoice(search, from: state, catalog: catalog, flightsLeft: flightsLeft, until: until))
        }
        guard let shortfall = search.shortfall else { throw CommandRejection.arithmetic }
        guard let context else { return .none(shortfall, declined: nil) }
        switch emptyLeg(line, context: context, search: search, from: state, catalog: catalog) {
        case .empty(let quote): return .empty(quote)
        case .declined(let why): return .none(shortfall, declined: why)
        }
    }

    /// The empty hop `line` could take from this berth now, or why not,
    /// as `standingFirstFlight` decides it.
    func standingReposition(_ line: StandingOrders, from state: GameState, catalog: GameCatalog) throws -> StandingRepositionCheck {
        switch try standingFirstFlight(line, from: state, catalog: catalog) {
        case .load: return .declined(.loadQualifies)
        case .empty(let quote): return .empty(quote)
        case .none(_, let why): return .declined(why ?? .notAllowed)
        }
    }
}

extension CoreLoopCommandHandler {
    /// The running line found no paying load in `search`. Take the empty
    /// hop that qualifies, or return why none does and change nothing.
    /// Only the quote and dispatch are tried; the lifecycle transition is
    /// outside, so a broken invariant fails the command.
    @inline(never)
    func repositionStanding(_ run: OrderRun, terms: StandingOrders, search: StandingSearch,
                            in state: inout GameState, catalog: GameCatalog) throws -> RepositionDecline? {
        guard let report = state.orders.standing, let context = RepositionContext.running(run, report: report) else {
            return .notAllowed
        }
        let quote: EmptyLegQuote
        switch planner.emptyLeg(terms, context: context, search: search, from: state, catalog: catalog) {
        case .declined(let why): return why
        case .empty(let found): quote = found
        }
        return try flyHop(quote, run: run, terms: terms, context: context, in: &state, catalog: catalog)
    }

    /// Service, dispatch and record the quoted hop, or change nothing.
    @inline(never)
    private func flyHop(_ quote: EmptyLegQuote, run: OrderRun, terms: StandingOrders, context: RepositionContext,
                        in state: inout GameState, catalog: GameCatalog) throws -> RepositionDecline? {
        var trial = state
        let flight: ActiveJourney, outlay: Int
        do {
            let repair = try trial.serviceBeforeHop(terms, catalog: catalog)
            try dispatch(quote.leg, ship: run.ship, in: &trial, catalog: catalog, enforceLimits: true)
            guard let flown = trial.activeJourney else { throw CommandRejection.arithmetic }
            let cost = state.player.credits - trial.player.credits
            guard repair == quote.serviceCost, cost == quote.outlay, cost <= terms.maximumSpend,
                  trial.player.credits >= terms.cashReserve, StandingRepositioning.unladen(flown.manifest),
                  flown.origin == quote.origin, flown.destination == quote.destination,
                  flown.arrivesAt == quote.arrives, flown.arrivesAt <= context.end,
                  flown.manifest.fuelValue == quote.fuelBurned, flown.manifest.fees == quote.fees,
                  flown.projectedArrivalFuel >= terms.fuelReserve, quote.charge <= context.remaining else {
                throw CommandRejection(.staleQuote, "The hop no longer matches its quote.")
            }
            (flight, outlay) = (flown, cost)
        } catch let issue as CommandRejection {
            return .quoteChanged(issue)
        }
        guard var summary = trial.orders.standing else { throw CommandRejection.arithmetic }
        var record = summary.repositioning ?? StandingRepositioning()
        let service = quote.serviceCost
        record.departures = try checkedCredits(Int128(record.departures) + 1)
        record.charged = try checkedCredits(Int128(record.charged) + Int128(quote.charge))
        record.cost = try checkedCredits(Int128(record.cost) + Int128(quote.cost))
        record.outlay = try checkedCredits(Int128(record.outlay) + Int128(outlay))
        record.service = try checkedCredits(Int128(record.service) + Int128(service))
        record.last = .init(journey: flight.id, flight: run.index + 1, origin: flight.origin, destination: flight.destination,
                            departed: flight.departedAt, arrives: flight.arrivesAt, fuelBurned: quote.fuelBurned,
                            fees: quote.fees, service: service, outlay: outlay, charged: quote.charge,
                            onwardDestination: quote.onward.destination, onwardNet: quote.onward.net, landed: false)
        summary.repositioning = record
        // Service is the line's, counted once, as for any departure.
        summary.serviceCost = try checkedCredits(Int128(summary.serviceCost) + Int128(service))
        summary.currentService = service
        summary.net = Int(clamping: Int128(summary.net) - Int128(service))
        trial.orders.standing = summary
        try trial.orders.transitionActive { try $0.depart(on: flight.id) }
        let name = { (id: StationID) in catalog.stations[id]?.displayName ?? id.rawValue }
        let left = quote.allowance - quote.charge
        let repaired = service > 0 ? " Service \(service) cr." : ""
        trial.checkWatches(catalog: catalog)
        trial.orders.record(.departed, at: state.currentTime,
                            "Run \(run.index + 1)/\(terms.trips) · Empty to \(name(flight.destination)), no paying load.\(repaired) Cost \(quote.cost) cr; \(quote.charge) cr of the empty-leg allowance, \(left) cr left. Expects \(quote.onward.net) cr onward to \(name(quote.onward.destination)).",
                            money: .departure(cash: -outlay, service: service),
                            flight: .departed(flight.id, destination: flight.destination, forecastNet: -quote.cost),
                            emptyLeg: EmptyLegEntry(journey: flight.id, cost: quote.cost, outlay: outlay,
                                                    charged: quote.charge, allowanceLeft: left))
        trial.orders.standing?.noteDeparture(at: state.currentTime)
        state = trial
        return nil
    }

    /// The landing of the line's empty hop: nothing to deliver or sell. Its
    /// realized net is minus its fuel and fees; service was deducted at
    /// departure. The line then looks for a paying load at once.
    @inline(never)
    func settleEmptyLeg(_ run: OrderRun, terms: StandingOrders, receipt: VoyageReceipt, service: Int,
                        in state: inout GameState, catalog: GameCatalog) throws {
        guard var record = state.orders.standing?.repositioning, var leg = record.last, !leg.landed,
              leg.journey == receipt.id, StandingRepositioning.unladen(receipt.manifest) else {
            throw CommandRejection(.invalidState, "No empty hop matches this landing.")
        }
        leg.landed = true
        record.last = leg
        record.landings = try checkedCredits(Int128(record.landings) + 1)
        state.orders.standing?.repositioning = record
        state.checkWatches(catalog: catalog)
        let flight = receipt.journey
        let port = catalog.stations[flight.destination]?.displayName ?? flight.destination.rawValue
        let label = "Run \(run.index + 1)/\(terms.trips) · \(port)."
        let net = Int(clamping: Int128(receipt.realizedNet) - Int128(service))
        let entry = EmptyLegEntry(journey: leg.journey, cost: leg.cost, outlay: leg.outlay, charged: leg.charged,
                                  allowanceLeft: (terms.repositionBudget ?? 0) - record.charged)
        guard state.player.boardedShip?.lots.isEmpty == true else {
            state.orders.standing?.noteMiss(.holdNotCleared, since: flight.arrivesAt, at: flight.arrivesAt,
                                            port: flight.destination, run: run.index, waiting: false)
            state.orders.stop(at: state.currentTime, "\(label) Cargo aboard after an empty hop. Review your hold.",
                              money: .arrival(receipt), reason: .holdNotCleared, flight: .landed(flight.id),
                              realizedNet: receipt.realizedNet)
            return
        }
        let funded = terms.stopAtCash.map { state.player.credits >= $0 } ?? false
        let finished = funded || run.index + 1 == terms.trips
        let result = funded ? "Cash target reached · \(state.player.credits) cr." : (finished ? "Standing orders complete." : "Docked.")
        let ended: OrderReason? = funded ? terms.stopAtCash.map { .cashTarget(cash: state.player.credits, goal: $0) }
            : (finished ? .flightsComplete(terms.trips) : nil)
        state.orders.record(.arrived, at: state.currentTime, "\(label) Empty hop landed. \(result) Net \(net) cr.",
                            money: .arrival(receipt), reason: ended, flight: .landed(flight.id),
                            realizedNet: receipt.realizedNet, emptyLeg: entry)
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
