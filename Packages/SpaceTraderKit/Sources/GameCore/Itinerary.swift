import Foundation
import OrbitalMechanics

/// One port on a planned voyage and the work authored for the leg that
/// reaches it. A new stop carries no work, purchase or sale until the
/// captain adds one.
public struct ItineraryStop: Codable, Equatable, Sendable {
    public var port: StationID
    public var burn: BurnProfile
    /// Time at the previous port before this leg departs: after arrival for
    /// a later stop, from now for the first.
    public var waitSeconds: Int64
    /// A direct job delivered here, signed when this leg departs.
    public var offer: FreightOffer?
    /// Public parties who disembark here.
    public var cabin: CabinReservation?
    /// Ordinary jobs signed when this leg departs, on these reviewed terms,
    /// and delivered here or at a later stop.
    public var through: [FreightOffer]
    /// Goods bought at the previous port before this leg departs.
    public var purchases: [PurchaseLimit]
    /// The most this leg may spend on its purchases and propellant.
    public var maximumSpend: Int
    /// Tank units to keep after the burn.
    public var fuelReserve: Int
    /// An authorized sale of every free unit at this stop for at least this
    /// total. Nil keeps the cargo aboard. Approved orders sell on arrival.
    /// Flown by hand, the sale is the captain's at the berth, and the next
    /// departure is quoted again from the hold as it is.
    public var minimumSpotProceeds: Int?
    /// What approved orders do when this leg's limits or posted terms fail:
    /// nil stops at the berth and reports; `.flexible(days)` retries daily
    /// within that window. An adaptive alternate is allowed only on the
    /// itinerary's final stop, and never with signed or passenger work.
    public var response: RouteResponse?

    public init(
        port: StationID, burn: BurnProfile = .economy, waitSeconds: Int64 = 0, offer: FreightOffer? = nil,
        cabin: CabinReservation? = nil, through: [FreightOffer] = [], purchases: [PurchaseLimit] = [],
        maximumSpend: Int = 0, fuelReserve: Int = 0, minimumSpotProceeds: Int? = nil, response: RouteResponse? = nil
    ) {
        self.response = response
        self.port = port
        self.burn = burn
        self.waitSeconds = waitSeconds
        self.offer = offer
        self.cabin = cabin
        self.through = through
        self.purchases = purchases
        self.maximumSpend = maximumSpend
        self.fuelReserve = fuelReserve
        self.minimumSpotProceeds = minimumSpotProceeds
    }
}

/// The captain's route from the current port. Editing changes only the
/// shape the captain asked for; it never drops work on other stops. A quote
/// reprices every leg downstream and flags what no longer fits.
public struct VoyageItinerary: Codable, Equatable, Sendable {
    /// The same bound as an approved route, so a whole plan can be approved.
    public static let maximumStops = TradeInstruction.maximumLegs
    public var origin: StationID
    public private(set) var stops: [ItineraryStop]
    /// The first stop's wait counts from here. When nil it counts from the
    /// hull's last arrival at this berth (or the start of play), never
    /// from "now", so a wait that has been served can be flown by hand. A
    /// continuation counts from the arrival that ended the approved legs.
    public var readyAt: GameTime?

    public init(origin: StationID, stops: [ItineraryStop] = [], readyAt: GameTime? = nil) {
        self.origin = origin
        self.stops = stops
        self.readyAt = readyAt
    }

    public var ports: [StationID] { [origin] + stops.map(\.port) }

    /// Extend the route past its current destination.
    public mutating func append(_ port: StationID, burn: BurnProfile = .economy) throws {
        try insert(port, at: stops.count, burn: burn)
    }

    /// Add a stop before the stop at `index`. Inserting before the
    /// destination (`stops.count - 1`) keeps the final port.
    public mutating func insert(_ port: StationID, at index: Int, burn: BurnProfile = .economy) throws {
        guard stops.count < Self.maximumStops, (0...stops.count).contains(index) else {
            throw CommandRejection(.invalidState, "An itinerary holds up to \(Self.maximumStops) stops.")
        }
        var copy = stops
        copy.insert(ItineraryStop(port: port, burn: burn), at: index)
        try check(copy)
        stops = copy
    }

    /// Move a stop and the work authored for its leg.
    public mutating func move(from source: Int, to target: Int) throws {
        guard stops.indices.contains(source), stops.indices.contains(target) else {
            throw CommandRejection(.invalidState, "Choose a stop on this itinerary.")
        }
        var copy = stops
        copy.insert(copy.remove(at: source), at: target)
        try check(copy)
        stops = copy
    }

    /// Remove a stop and the work authored for its leg. Work on other stops
    /// stays where it is; a quote flags any that now has no buyer.
    @discardableResult
    public mutating func remove(at index: Int) throws -> ItineraryStop {
        guard stops.indices.contains(index) else { throw CommandRejection(.invalidState, "Choose a stop on this itinerary.") }
        var copy = stops
        let removed = copy.remove(at: index)
        try check(copy)
        stops = copy
        return removed
    }

    /// Change one stop in place, the first one included.
    public mutating func update(at index: Int, _ change: (inout ItineraryStop) -> Void) throws {
        guard stops.indices.contains(index) else { throw CommandRejection(.invalidState, "Choose a stop on this itinerary.") }
        var copy = stops
        change(&copy[index])
        try check(copy)
        stops = copy
    }

    /// The same rules every edit enforces, for a plan that arrived decoded
    /// rather than edited.
    public func validate() throws { try check(stops) }

    private func check(_ list: [ItineraryStop]) throws {
        let ports = [origin] + list.map(\.port)
        guard list.count <= Self.maximumStops, zip(ports, ports.dropFirst()).allSatisfy({ $0 != $1 }) else {
            throw CommandRejection(.sameDestination, "Consecutive stops must be different ports.")
        }
        guard list.allSatisfy({ $0.waitSeconds >= 0 && $0.maximumSpend >= 0 && $0.fuelReserve >= 0 &&
            ($0.minimumSpotProceeds ?? 0) >= 0 }) else {
            throw CommandRejection(.invalidQuantity, "Waits, limits and reserves must be zero or more.")
        }
        for (index, stop) in list.enumerated() {
            switch stop.response {
            case nil: break
            case .flexible(let days):
                guard (1...30).contains(days) else {
                    throw CommandRejection(.invalidState, "Allow between one and thirty days for a retry.")
                }
            case .adaptive:
                guard index == list.count - 1, stop.through.isEmpty, stop.cabin == nil, stop.offer?.lane.passenger == nil else {
                    throw CommandRejection(.invalidState, "Only the final stop can divert, without signed or passenger work.")
                }
            }
        }
    }
}

/// A projection of a whole itinerary with the same dispatch, arrival and
/// settlement code the ship will run. Never serialized.
public struct ItineraryQuote: Sendable {
    /// One authored purchase priced at the projected departure.
    public struct Price: Sendable, Equatable {
        public let item: CommodityID
        public let quantity: Int
        public let total: Int
        public let lastUnitPrice: Int
        public let unitCeiling: Int
    }

    /// The captain's authorization for one leg against its projected
    /// prices. Physical feasibility is reported separately, as `issue`.
    public struct Limits: Sendable, Equatable {
        /// Cargo and propellant bought at the previous port for this leg.
        public let spend: Int
        public let maximumSpend: Int
        public let fuelCost: Int
        public let purchases: [Price]
        /// Spot proceeds of the authorized sale here, if any.
        public let spotProceeds: Int
        public let floor: Int?

        public var overspend: Int { max(0, spend - maximumSpend) }
        public var overCeiling: [Price] { purchases.filter { $0.lastUnitPrice > $0.unitCeiling } }
        public var floorShortfall: Int { floor.map { max(0, $0 - spotProceeds) } ?? 0 }
        /// The first limit today's prices break, if any.
        public var issue: CommandRejection? {
            if let price = overCeiling.first {
                return CommandRejection(.staleQuote, "The last unit of \(price.item.rawValue) costs \(price.lastUnitPrice) cr, above your \(price.unitCeiling) cr limit.")
            }
            if overspend > 0 {
                return CommandRejection(.insufficientCredits, "Cargo and fuel cost \(spend) cr, over your \(maximumSpend) cr cap.")
            }
            if let floor, floorShortfall > 0 {
                return CommandRejection(.staleQuote, "Spare cargo sells for \(spotProceeds) cr here, below your \(floor) cr floor. Signed freight never counts toward it.")
            }
            return nil
        }
    }

    public struct Stop: Sendable {
        public let index: Int
        public let port: StationID
        /// The leg as it would be approved, with absolute dates.
        public let leg: ScheduledLeg?
        /// The projected flight, purchases and arrival. Nil when the stop
        /// cannot be flown, or when signed work would close unpaid before
        /// it: freed cargo is never previewed as a sale.
        public let projection: LegProjection?
        /// Why this stop cannot be flown as authored. Later stops wait on it.
        public let issue: CommandRejection?
        /// Prices against the captain's caps, ceilings and floor.
        public let limits: Limits?
        /// A flexible leg whose limits fail today. Orders would wait for
        /// better prices; nothing after it is previewed.
        public let waitsOnLimits: Bool
        /// The leg leaves at the moment of the quote. Otherwise it is
        /// scheduled: approve it as orders, or fly it by hand when due.
        public let departsNow: Bool
        /// Free and signed cargo aboard after arrival and any authorized sale.
        public let freeCargo: [CommodityID: Int]
        public let signedCargo: [CommodityID: Int]
        public let cash: Int?
        /// The projected board at this port when the ship docks. Through
        /// work for the next leg is chosen from it and rechecked at launch.
        public let postedOnArrival: [FreightOffer]
        /// The landing time even where the projection is withheld.
        public let plannedArrival: GameTime?
        public var arrival: GameTime? { projection?.flight.arrivesAt ?? plannedArrival }
        public var departure: GameTime? { leg?.departure }
    }

    public struct Commitment: Sendable {
        public enum Status: Sendable, Equatable {
            /// Paid at `stop` on its signed terms.
            case delivered(stop: Int)
            /// Still aboard and on time when the itinerary ends.
            case aboard
            /// The deadline passes, or the buyer refuses, before delivery.
            case missed
            /// Signed by this itinerary but not delivered by it.
            case undelivered
        }
        public let offer: FreightOffer
        /// Nil for work already signed before this itinerary.
        public let signedAtStop: Int?
        public let status: Status
        /// Landing at the buyer: the first later stop at its port that has
        /// a computable arrival, early or late.
        public let eta: GameTime?
        public let payment: Int
        /// The stop where missed work closes or stops the plan before its
        /// buyer, when that comes first. `eta` stays nil then: no landing at
        /// the buyer is computable on this plan.
        public let lostAtStop: Int?
        /// Seconds to spare against each deadline at the delivery ETA.
        /// Negative means that tier is lost.
        public let dueMargin: Int64?
        public let earlyMargin: Int64?
        public let priorityMargin: Int64?
    }

    public let quotedAt: GameTime
    public let stops: [Stop]
    public let commitments: [Commitment]

    /// Legs ready to approve or fly, in order, up to the first flagged stop.
    public var legs: [ScheduledLeg] { Array(stops.prefix { $0.issue == nil }.compactMap(\.leg)) }

    /// The first reason this itinerary cannot be flown as authored.
    public var issue: CommandRejection? {
        stops.first { $0.issue != nil }?.issue ?? commitments.lazy.compactMap(\.issue).first
    }

    /// Why approving the first `count` stops as orders, or flying the first
    /// by hand, is refused: a stop in that prefix is flagged, signed work
    /// would be lost, or work the prefix signs is not delivered on this plan.
    public func authorizationIssue(forFirst count: Int) -> CommandRejection? {
        guard count >= 1, count <= stops.count, count <= legs.count else {
            return stops.prefix(max(1, count)).first { $0.issue != nil }?.issue
                ?? CommandRejection(.invalidState, "Approve between one and \(stops.count) stops.")
        }
        // Work already aboard or signed by these stops; a later stop's own
        // job is never signed by this approval, so it cannot block it.
        if let lost = commitments.first(where: { $0.status == .missed && ($0.signedAtStop ?? -1) < count }) {
            return lost.issue
        }
        if let open = commitments.first(where: { ($0.signedAtStop ?? Int.max) < count && !$0.isDelivered }) {
            return open.issue ?? CommandRejection(.offerUnavailable, "\(open.offer.lane.name) is not delivered on this itinerary.")
        }
        return nil
    }
}

public extension ItineraryQuote.Commitment {
    var isDelivered: Bool {
        if case .delivered = status { return true }
        return false
    }

    /// The reason this commitment blocks a launch or an approval, if any.
    var issue: CommandRejection? {
        switch status {
        case .missed:
            CommandRejection(.deadlineMissed, "\(offer.lane.name) would miss its deadline on this itinerary.")
        case .undelivered:
            CommandRejection(.offerUnavailable, "\(offer.lane.name) is not delivered on this itinerary. Add a stop at its buyer before the deadline.")
        case .delivered, .aboard:
            nil
        }
    }
}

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
    func resolve(_ stop: ItineraryStop, from origin: StationID, at departure: GameTime) -> ScheduledLeg {
        let cutoffs = [stop.offer?.acceptUntil, stop.cabin?.closesAt].compactMap { $0 } + stop.through.map(\.acceptUntil)
        var latest = cutoffs.min() ?? departure
        if case .flexible(let days) = stop.response {
            latest = cutoffs.isEmpty ? departure.addingDays(days) : min(latest, departure.addingDays(days))
        }
        var leg = ScheduledLeg(
            origin: origin, destination: stop.port, burn: stop.burn, departure: departure,
            latestDeparture: max(departure, latest), offer: stop.offer, cabin: stop.cabin,
            purchases: stop.purchases, maximumSpend: stop.maximumSpend, fuelReserve: stop.fuelReserve,
            minimumSpotProceeds: stop.minimumSpotProceeds, through: stop.through
        )
        leg.response = stop.response
        return leg
    }

    /// Recheck before approval and before each launch: the approved legs,
    /// then the reviewed continuation that only the captain may fly. Work
    /// aboard must not be lost; work these legs sign must be delivered.
    func checkPlan(_ legs: [ScheduledLeg], continuation tail: [ItineraryStop], from state: GameState,
                   catalog: GameCatalog) throws -> ItineraryQuote {
        let plan = walk(legs.map(PlanStep.leg) + tail.map(PlanStep.stop), from: state, readyAt: nil, blocked: nil,
                        lenientLimits: true, catalog: catalog)
        if let issue = plan.authorizationIssue(forFirst: legs.count) { throw issue }
        return plan
    }

    /// Fly the first stop now on the same path approved orders use. A stop
    /// that is not due yet is scheduled: the berth clock or approved orders
    /// reach it; flying by hand never skips time. The plan is kept with
    /// the hull so the rest can be flown by hand.
    func departItinerary(
        _ itinerary: VoyageItinerary, ship id: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws -> CommandReceipt {
        guard let port = state.player.currentStation, port == itinerary.origin, state.player.activeShip == id,
              !itinerary.stops.isEmpty else {
            throw CommandRejection(.wrongStation, "Board the ship at the itinerary's first port.")
        }
        _ = try state.dockedShip(id, at: port)
        let plan = quote(itinerary, from: state, catalog: catalog)
        if let issue = plan.authorizationIssue(forFirst: 1) { throw issue }
        guard let first = plan.stops.first, let leg = first.leg, first.limits?.issue == nil else {
            throw plan.stops.first?.limits?.issue ?? CommandRejection(.invalidState, "Add a stop to fly.")
        }
        guard first.departsNow else {
            throw CommandRejection(.invalidState, "This stop is scheduled for \(leg.departure.dayStamp). Approve it as orders, or fly it when it is due.")
        }
        state.setVoyagePlan(VoyagePlan(ship: id, itinerary: itinerary))
        try dispatch(leg, ship: id, in: &state, catalog: catalog, enforceLimits: true)
        guard let flight = state.activeJourney else { throw CommandRejection.arithmetic }
        return .departed(journey: flight.id, ship: id, destination: flight.destination,
                         fuelCommitted: flight.fuelCommitted, arrivesAt: flight.arrivesAt)
    }

    /// Approve the first `count` stops as orders, checked against the whole
    /// reviewed itinerary. Later stops are a continuation that orders never
    /// fly: they only show that signed work still reaches its buyer.
    /// Returns the legs to approve with `followsPlan`, after saving the plan.
    func itineraryLegs(
        _ itinerary: VoyageItinerary, count: Int, ship id: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws -> ItineraryQuote {
        guard state.player.currentStation == itinerary.origin, state.player.activeShip == id, !state.isTravelling else {
            throw CommandRejection(.wrongStation, "Board the ship at the itinerary's first port.")
        }
        let plan = quote(itinerary, from: state, catalog: catalog)
        if let issue = plan.authorizationIssue(forFirst: count) { throw issue }
        state.setVoyagePlan(VoyagePlan(ship: id, itinerary: itinerary))
        return plan
    }
}

/// The captain's reviewed itinerary for one hull. It authorizes nothing:
/// orders fly only their approved legs. It records how far the hull has
/// come so the rest can be quoted and flown by hand after any stop,
/// cancellation or reload.
public struct VoyagePlan: Codable, Equatable, Sendable {
    public let ship: ShipID
    /// The itinerary as reviewed, from its first port.
    public let itinerary: VoyageItinerary
    /// Stops reached on this plan so far.
    public internal(set) var reached = 0
    /// When the hull docked at the last stop reached.
    public internal(set) var dockedAt: GameTime?

    init(ship: ShipID, itinerary: VoyageItinerary) {
        self.ship = ship
        self.itinerary = itinerary
    }

    /// The stops still ahead, from the port the hull has reached. Waits
    /// count from that arrival.
    public var remaining: VoyageItinerary {
        guard reached > 0 else { return itinerary }
        return VoyageItinerary(origin: itinerary.stops[reached - 1].port, stops: Array(itinerary.stops.dropFirst(reached)),
                               readyAt: dockedAt)
    }
}

extension GameTime {
    /// "day N" counted from the start of the calendar.
    var dayStamp: String { "day \(elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds)" }
}

extension GameState {
    public func voyagePlan(for ship: ShipID) -> VoyagePlan? { voyagePlans.first { $0.ship == ship } }

    /// The reviewed stops after a route's remaining legs, when the hull's
    /// plan still matches those legs. Orders never fly them.
    func continuation(after legs: [ScheduledLeg], ship: ShipID) -> [ItineraryStop] {
        guard let plan = voyagePlan(for: ship), let first = legs.first else { return [] }
        let rest = plan.remaining
        guard rest.origin == first.origin, rest.stops.count >= legs.count,
              zip(rest.stops, legs).allSatisfy({ $0.port == $1.destination }) else { return [] }
        return Array(rest.stops.dropFirst(legs.count))
    }

    mutating func setVoyagePlan(_ plan: VoyagePlan) {
        voyagePlans = voyagePlans.filter { $0.ship != plan.ship } + [plan]
    }

    /// An arrival on the plan's next stop moves it forward; any other
    /// arrival of that hull ends it. A finished plan is removed.
    mutating func advanceVoyagePlan(after journey: ActiveJourney) {
        guard var plan = voyagePlan(for: journey.ship) else { return }
        let rest = plan.remaining
        voyagePlans.removeAll { $0.ship == journey.ship }
        guard rest.origin == journey.origin, rest.stops.first?.port == journey.destination else { return }
        plan.reached += 1
        plan.dockedAt = journey.arrivesAt
        if plan.reached < plan.itinerary.stops.count { voyagePlans.append(plan) }
    }

    func checkVoyagePlans() throws {
        let invalid = CommandRejection(.invalidState, "A saved itinerary does not match its ship.")
        guard Set(voyagePlans.map(\.ship)).count == voyagePlans.count else { throw invalid }
        for plan in voyagePlans {
            let rest = plan.remaining
            guard player.ownedShips[plan.ship] != nil, (0..<plan.itinerary.stops.count).contains(plan.reached),
                  (plan.reached == 0) == (plan.dockedAt == nil), (plan.dockedAt ?? .zero) <= currentTime,
                  (try? plan.itinerary.validate()) != nil else { throw invalid }
            if let flight = activeJourney, flight.ship == plan.ship {
                guard flight.origin == rest.origin else { throw invalid }
            } else if let station = position(of: plan.ship)?.station, station != rest.origin {
                throw invalid
            }
        }
    }
}

extension GameState {
    /// Give up signed freight aboard the named hull, at its berth, with the
    /// licensed captain present. No payment, no sale: the lots become free
    /// cargo and the buyer's space is released. The posting cannot be
    /// signed again. Active orders must be cancelled first.
    mutating func releaseFreight(_ id: ConsignmentID, ship: ShipID) throws -> CommandReceipt {
        guard let held = consignments.first(where: { $0.id == id }), held.ship == ship else {
            throw CommandRejection(.offerUnavailable, "This freight is not signed aboard that ship.")
        }
        guard !isTravelling, passage == nil, let port = player.currentStation, position(of: ship)?.station == port else {
            throw CommandRejection(.wrongStation, "Release signed freight at the ship's berth.")
        }
        guard orders.active == nil else {
            throw CommandRejection(.invalidState, "Cancel the active orders before releasing signed freight.")
        }
        return .freightReleased(try releaseConsignment(id))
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
                           freeCargo: [:], signedCargo: [:], cash: nil, postedOnArrival: [], plannedArrival: arrival))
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
            let departure = max(clock, GameTime(elapsedSeconds: sum))
            guard departure <= horizon else {
                flag(index, stop.port, nil, CommandRejection(.invalidState, "This wait passes the planning horizon."))
                return nil
            }
            return handler.resolve(stop, from: origin, at: departure)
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
    private func record(_ index: Int, _ leg: ScheduledLeg, _ projection: LegProjection) {
        guard let ship = current.value.player.boardedShip else { return }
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
            spend: projection.spend, maximumSpend: leg.maximumSpend, fuelCost: projection.fuelCost,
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
