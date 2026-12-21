import Foundation
import OrbitalMechanics

/// When a stop's leg leaves, after its wait.
public enum StopDeparture: String, Codable, Equatable, Sendable, CaseIterable {
    /// The next efficient window for the loaded burn.
    case window
    /// The last departure that still meets the leg's direct job.
    case latest
}

/// One port on a planned voyage and the work authored for the leg that
/// reaches it. A new stop carries no work, purchase or sale until the
/// captain adds one.
public struct ItineraryStop: Codable, Equatable, Sendable, Identifiable {
    /// Stable identity on its itinerary, separate from the port, so a port
    /// can be visited more than once and an edit names the stop it means.
    public internal(set) var key: Int
    public var port: StationID
    public var burn: BurnProfile
    /// Time at the previous port before this leg departs: after arrival for
    /// a later stop, from the itinerary's ready time for the first.
    public var waitSeconds: Int64
    /// Nil leaves as soon as the wait ends.
    public var departure: StopDeparture?
    /// A direct job delivered here, signed when this leg departs.
    public var offer: FreightOffer?
    /// Public parties who board at the previous port and disembark here.
    public var cabin: CabinReservation?
    /// Ordinary jobs signed when this leg departs, on these reviewed terms,
    /// and delivered here or at a later stop.
    public var through: [FreightOffer]
    /// Goods bought at the previous port before this leg departs.
    public var purchases: [PurchaseLimit]
    /// The most this leg may spend on its purchases and propellant. Nil
    /// follows the quote: a flight by hand spends what it shows, and
    /// approved orders are capped at exactly the quoted spend.
    public var maximumSpend: Int?
    /// Tank units to keep after the burn. Propellant is topped up to it.
    public var fuelReserve: Int
    /// An authorized sale of every free unit at this stop for at least this
    /// total. Nil keeps the cargo aboard. Approved orders sell on arrival.
    /// Flown by hand, the sale is the captain's at the berth, and the next
    /// departure is quoted again from the hold as it is.
    public var minimumSpotProceeds: Int?
    /// Which spare goods that sale offers. With a floor, nil (a plan saved
    /// before per-stop selections) or `.sell` offers every free unit at the
    /// stop; `.sellUnits` offers exactly those units and keeps the rest.
    /// `.keep` sells nothing and has no floor. Read it through `disposition`.
    /// Signed freight is never offered. A quote records the units each stop
    /// sells on its leg, so approving never widens a sale.
    public var spareCargo: SpareCargoDisposition?
    /// What approved orders do when this leg's limits or posted terms fail:
    /// nil stops at the berth and reports; `.flexible(days)` retries daily
    /// within that window. An adaptive alternate is allowed only on the
    /// itinerary's final stop, and never with signed or passenger work.
    public var response: RouteResponse?

    public var id: Int { key }

    public init(
        port: StationID, burn: BurnProfile = .economy, waitSeconds: Int64 = 0, offer: FreightOffer? = nil,
        cabin: CabinReservation? = nil, through: [FreightOffer] = [], purchases: [PurchaseLimit] = [],
        maximumSpend: Int? = nil, fuelReserve: Int = 0, minimumSpotProceeds: Int? = nil, response: RouteResponse? = nil,
        departure: StopDeparture? = nil, spareCargo: SpareCargoDisposition? = nil
    ) {
        self.spareCargo = spareCargo
        key = 0
        self.response = response
        self.port = port
        self.burn = burn
        self.waitSeconds = waitSeconds
        self.departure = departure
        self.offer = offer
        self.cabin = cabin
        self.through = through
        self.purchases = purchases
        self.maximumSpend = maximumSpend
        self.fuelReserve = fuelReserve
        self.minimumSpotProceeds = minimumSpotProceeds
    }

    /// Jobs and parties authored on this stop's leg.
    public var hasWork: Bool { offer != nil || cabin != nil || !through.isEmpty }

    /// The stop's sale as one disposition: `.keep` (no floor), `.sell`
    /// (every free unit; also a floor with no named goods, as older plans
    /// saved it) or `.sellUnits`. The one reading of the sale.
    public var disposition: SpareCargoDisposition {
        guard minimumSpotProceeds != nil else { return .keep }
        switch spareCargo {
        case nil, .sell?: return .sell
        case .keep?: return .keep // Refused by `validate`.
        case .sellUnits(let units)?: return .selling(units)
        }
    }

    /// The explicit units this stop sells, only when the captain named
    /// them. Nil for Keep all and for a sale of every free unit: read
    /// `disposition` to tell those apart.
    public var saleUnits: CargoDisposal? { disposition.units }

    /// Keep every spare unit aboard at this stop.
    public mutating func keepCargo() {
        spareCargo = .keep
        minimumSpotProceeds = nil
    }

    /// Authorize a sale of exactly `units` (or every free unit when nil)
    /// for at least `floor`. An empty selection keeps everything.
    public mutating func sell(_ units: CargoDisposal?, floor: Int) {
        if let units, units.keepsEverything { return keepCargo() }
        spareCargo = units.map(SpareCargoDisposition.sellUnits) ?? .sell
        minimumSpotProceeds = max(0, floor)
    }
}

/// The captain's route from the current port. Editing changes only the
/// shape the captain asked for; it never drops work on other stops. A quote
/// reprices every leg downstream and flags what no longer fits.
public struct VoyageItinerary: Codable, Equatable, Sendable {
    /// The same bound as an approved route, so a whole plan can be approved.
    public static let maximumStops = TradeInstruction.maximumLegs
    /// Bounds checked on every edit and on every saved plan.
    public static let maximumJobsPerStop = 8
    public static let maximumPurchasesPerStop = 4
    public static let maximumQuantity = 1_000_000_000
    public var origin: StationID
    public private(set) var stops: [ItineraryStop]
    /// The earliest moment the first leg may leave, chosen by the captain
    /// as a delay from now or a party's shift. Nil counts the first wait
    /// from the hull's last arrival at this berth (or the start of play),
    /// never from "now", so a wait that has been served can be flown by
    /// hand. Later waits count from each arrival.
    public var readyAt: GameTime?
    /// The key the next added stop receives.
    public private(set) var nextKey: Int

    public init(origin: StationID, stops: [ItineraryStop] = [], readyAt: GameTime? = nil) {
        self.origin = origin
        self.readyAt = readyAt
        self.stops = stops.enumerated().map { index, stop in
            var keyed = stop
            keyed.key = index + 1
            return keyed
        }
        nextKey = stops.count + 1
    }

    public var ports: [StationID] { [origin] + stops.map(\.port) }

    /// The index of the stop with this key, if it is still on the route.
    public func index(of key: Int) -> Int? { stops.firstIndex { $0.key == key } }

    /// Extend the route past its current destination.
    public mutating func append(_ port: StationID, burn: BurnProfile = .economy) throws {
        try insert(port, at: stops.count, burn: burn)
    }

    /// Add a blank stop before the stop at `index`. Inserting before the
    /// destination (`stops.count - 1`) keeps the final port.
    public mutating func insert(_ port: StationID, at index: Int, burn: BurnProfile = .economy) throws {
        guard stops.count < Self.maximumStops, (0...stops.count).contains(index) else {
            throw CommandRejection(.invalidState, "An itinerary holds up to \(Self.maximumStops) stops.")
        }
        var stop = ItineraryStop(port: port, burn: burn)
        stop.key = nextKey
        var copy = stops
        copy.insert(stop, at: index)
        try check(copy)
        stops = copy
        nextKey += 1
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

    /// Change one stop in place, the first one included. The key stays.
    public mutating func update(at index: Int, _ change: (inout ItineraryStop) -> Void) throws {
        guard stops.indices.contains(index) else { throw CommandRejection(.invalidState, "Choose a stop on this itinerary.") }
        var copy = stops
        let key = copy[index].key
        change(&copy[index])
        copy[index].key = key
        try check(copy)
        stops = copy
    }

    /// Start the same stops from another port, as after a missed leg.
    public mutating func reorigin(_ port: StationID, dropping count: Int) throws {
        guard (0...stops.count).contains(count) else { throw CommandRejection(.invalidState, "Choose a stop on this itinerary.") }
        var copy = self
        copy.origin = port
        copy.stops = Array(stops.dropFirst(count))
        copy.readyAt = nil
        try copy.check(copy.stops)
        self = copy
    }

    /// The same rules every edit enforces, for a plan that arrived decoded
    /// rather than edited. Every count, quantity and date is bounded before
    /// any of it is used.
    public func validate() throws {
        let invalid = CommandRejection(.invalidState, "This itinerary is malformed.")
        let keys = stops.map(\.key)
        guard stops.count <= Self.maximumStops, nextKey > 0, nextKey < Int.max - Self.maximumStops,
              keys.allSatisfy({ $0 > 0 && $0 < nextKey }), Set(keys).count == keys.count,
              (readyAt?.elapsedSeconds ?? 0) >= 0 else { throw invalid }
        try check(stops)
    }

    private func check(_ list: [ItineraryStop]) throws {
        let ports = [origin] + list.map(\.port)
        guard list.count <= Self.maximumStops, zip(ports, ports.dropFirst()).allSatisfy({ $0 != $1 }) else {
            throw CommandRejection(.sameDestination, "Consecutive stops must be different ports.")
        }
        let bound = Self.maximumQuantity
        func inRange(_ value: Int?) -> Bool { value.map { (0...bound).contains($0) } ?? true }
        guard list.allSatisfy({ stop in
            (0...Int64(TradeInstruction.maximumRouteDays) * CoreLoopCommandHandler.gameDaySeconds).contains(stop.waitSeconds)
                && inRange(stop.maximumSpend) && inRange(stop.fuelReserve) && inRange(stop.minimumSpotProceeds)
                && stop.through.count <= Self.maximumJobsPerStop && stop.purchases.count <= Self.maximumPurchasesPerStop
                && stop.purchases.allSatisfy { (1...bound).contains($0.quantity) && (0...bound).contains($0.unitCeiling) }
                && Set(stop.purchases.map(\.item)).count == stop.purchases.count
        }) else {
            throw CommandRejection(.invalidQuantity, "Waits, limits, reserves and quantities must be in range.")
        }
        for stop in list {
            switch stop.spareCargo {
            case nil: break
            case .sell?:
                guard stop.minimumSpotProceeds != nil else {
                    throw CommandRejection(.invalidQuantity, "A stop that sells its free cargo needs a sale floor, or keep it all aboard.")
                }
            case .keep?:
                guard stop.minimumSpotProceeds == nil else {
                    throw CommandRejection(.invalidQuantity, "A stop that keeps its cargo has no sale floor.")
                }
            case .sellUnits(let units)?:
                guard stop.minimumSpotProceeds != nil, !units.keepsEverything,
                      units.lines.allSatisfy({ (1...bound).contains($0.quantity) }) else {
                    throw CommandRejection(.invalidQuantity, "Choose the goods to sell at each stop, with a floor, or keep them all aboard.")
                }
            }
        }
        // A job is authored once on the whole route.
        let jobs = list.flatMap { [$0.offer].compactMap { $0 } + $0.through }.map(\.id)
        guard Set(jobs).count == jobs.count else {
            throw CommandRejection(.invalidState, "Each job appears once on the itinerary.")
        }
        for (index, stop) in list.enumerated() {
            switch stop.response {
            case nil: break
            case .flexible(let days):
                guard (1...30).contains(days) else {
                    throw CommandRejection(.invalidState, "Allow between one and thirty days for a retry.")
                }
            case .adaptive(let load):
                guard index == list.count - 1, stop.through.isEmpty, stop.cabin == nil, stop.offer?.lane.passenger == nil else {
                    throw CommandRejection(.invalidState, "Only the final stop can divert, without signed or passenger work.")
                }
                guard (1...bound).contains(load.purchase.quantity), (0...bound).contains(load.purchase.unitCeiling),
                      (0...bound).contains(load.minimumProceeds), (-bound...bound).contains(load.minimumNet),
                      load.destination != ports[index] else {
                    throw CommandRejection(.invalidQuantity, "The backup load's destination, quantity and limits must be in range.")
                }
            }
        }
        // A party boards once: never twice on one booking or on two stops.
        let parties = list.compactMap(\.cabin).flatMap { $0.parties.map(\.id) }
        guard Set(parties).count == parties.count, list.allSatisfy({ $0.cabin.map { !$0.parties.isEmpty } ?? true }) else {
            throw CommandRejection(.invalidState, "Each passenger party boards once on the itinerary.")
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
        /// The captain's cap, or the quoted spend when the stop follows it.
        public let maximumSpend: Int
        /// No cap was set: the leg is authorized at exactly this quote.
        public let followsQuote: Bool
        public let fuelCost: Int
        public let purchases: [Price]
        /// Spot proceeds of the authorized sale here, if any.
        public let spotProceeds: Int
        public let floor: Int?

        public var overspend: Int { max(0, spend - maximumSpend) }
        public var overCeiling: [Price] { purchases.filter { $0.lastUnitPrice > $0.unitCeiling } }
        public var floorShortfall: Int { floor.map { max(0, $0 - spotProceeds) } ?? 0 }
        /// Only the authorized sale at the arrival falls short: every spend
        /// and buy limit holds. A hand flight sells nothing automatically,
        /// so this never stops the captain flying the leg.
        public var onlyFloorFails: Bool { floorShortfall > 0 && overspend == 0 && overCeiling.isEmpty }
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
        /// The only thing wrong with this stop is its sale floor: flagged on
        /// a strict stop, or held on a flexible one. Flown by hand, nothing
        /// is sold, so the leg itself can fly.
        public var onlySaleFloorFails: Bool {
            guard let limits, limits.onlyFloorFails else { return false }
            return issue == nil || issue == limits.issue
        }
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
    /// reach it; flying by hand never skips time. The plan stays with the
    /// hull so the rest can be flown by hand.
    func departItinerary(
        _ itinerary: VoyageItinerary, ship id: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws -> CommandReceipt {
        try state.storeVoyagePlan(itinerary, ship: id, catalog: catalog)
        return try flyVoyagePlan(ship: id, revision: state.voyagePlan(for: id)?.revision ?? 0, in: &state, catalog: catalog)
    }

    /// Fly the hull's saved plan as the captain last saw it.
    func flyVoyagePlan(ship id: ShipID, revision: Int, in state: inout GameState, catalog: GameCatalog) throws -> CommandReceipt {
        let itinerary = try state.currentPlan(for: id, revision: revision)
        guard let port = state.player.currentStation, port == itinerary.origin, state.player.activeShip == id,
              !itinerary.stops.isEmpty else {
            throw CommandRejection(.wrongStation, "Board the ship at the itinerary's first port.")
        }
        guard state.orders.active == nil else {
            throw CommandRejection(.invalidState, "Orders are running for this ship. Cancel them to fly by hand.")
        }
        _ = try state.dockedShip(id, at: port)
        // Flown by hand, nothing is sold on arrival: a sale floor there is
        // the captain's at the berth, never a reason to stay. Spend and buy
        // limits hold exactly as for orders.
        let plan = handFlightQuote(itinerary, from: state, catalog: catalog)
        if let issue = plan.authorizationIssue(forFirst: 1) { throw issue }
        guard let first = plan.stops.first, var leg = first.leg, first.limits?.issue == nil else {
            throw plan.stops.first?.limits?.issue ?? CommandRejection(.invalidState, "Add a stop to fly.")
        }
        guard first.departsNow else {
            throw CommandRejection(.invalidState, "This stop is scheduled for \(leg.departure.dayStamp). Approve it as orders, or fly it when it is due.")
        }
        // The flight records the stop's own sale as its plan, so the berth
        // preselects the same goods (never more, never below cost). Nothing
        // sells until the captain confirms there; the floor and the buyer's
        // limit never hold a hand departure.
        if let authored = itinerary.stops.first, authored.disposition != .keep {
            leg.minimumSpotProceeds = authored.minimumSpotProceeds
            leg.spareCargo = authored.disposition == .sell ? nil : authored.disposition
        }
        try dispatch(leg, ship: id, in: &state, catalog: catalog, enforceLimits: true, enforceFloor: false)
        guard let flight = state.activeJourney else { throw CommandRejection.arithmetic }
        state.markLaunched(flight, ship: id)
        return .departed(journey: flight.id, ship: id, destination: flight.destination,
                         fuelCommitted: flight.fuelCommitted, arrivesAt: flight.arrivesAt)
    }

    /// Save the itinerary as the hull's plan, then authorize its first
    /// `count` stops. See `approvePlanLegs`.
    func itineraryLegs(
        _ itinerary: VoyageItinerary, count: Int, ship id: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws -> ItineraryQuote {
        try state.storeVoyagePlan(itinerary, ship: id, catalog: catalog)
        return try approvePlanLegs(count, ship: id, revision: state.voyagePlan(for: id)?.revision ?? 0, in: state, catalog: catalog)
    }

    /// Check the first `count` stops of the saved plan for approval,
    /// against the whole plan. Later stops are a continuation that orders
    /// never fly: they only show that signed work still reaches its buyer.
    /// One authorization per hull: running orders are never replaced here.
    func approvePlanLegs(_ count: Int, ship id: ShipID, revision: Int, in state: GameState,
                         catalog: GameCatalog) throws -> ItineraryQuote {
        let itinerary = try state.currentPlan(for: id, revision: revision)
        guard state.player.currentStation == itinerary.origin, state.player.activeShip == id, !state.isTravelling else {
            throw CommandRejection(.wrongStation, "Board the ship at the itinerary's first port.")
        }
        guard state.orders.active == nil else {
            throw CommandRejection(.invalidState, "Orders are already running for this ship. Cancel them before approving another route.")
        }
        let plan = quote(itinerary, from: state, catalog: catalog)
        if let issue = plan.authorizationIssue(forFirst: count) { throw issue }
        return plan
    }
}

/// The captain's working itinerary for one hull: the single plan every
/// desk shows and edits. It authorizes nothing. A hand flight or approved
/// orders act on it only by an explicit command naming its revision.
/// After each leg it flew, the plan starts from the new port.
public struct VoyagePlan: Codable, Equatable, Sendable {
    public let ship: ShipID
    /// The stops ahead, from the port the hull is at or departed from.
    public internal(set) var itinerary: VoyageItinerary
    /// Changes with every edit and every flown leg. A command carries the
    /// revision it was made from; any other is refused as stale.
    public internal(set) var revision: Int
    /// When the plan last changed.
    public internal(set) var drafted: GameTime
    /// The flight this plan's first stop launched as, by hand from the
    /// plan or as its approved orders. Only that flight, or one carrying
    /// the stop's own direct job or parties, flies the stop; any other
    /// launch to the same port leaves the plan as it was.
    public internal(set) var launched: JourneyID?

    /// Whether `journey` flies this plan's first stop. A standing run or
    /// another hand flight to the same port, on the same burn, does not.
    /// The ports a launch of the first stop may reach: its own, or the
    /// approved backup's when it is the final stop.
    func launches(to port: StationID) -> Bool {
        guard let first = itinerary.stops.first else { return false }
        if first.port == port { return true }
        if case .adaptive(let load)? = first.response, itinerary.stops.count == 1 { return load.destination == port }
        return false
    }

    func fliesFirstStop(_ journey: ActiveJourney) -> Bool {
        guard journey.ship == ship, let first = itinerary.stops.first, itinerary.origin == journey.origin else { return false }
        // The plan's own launch: its leg as authored, or the backup the
        // captain approved on the final stop, which may divert elsewhere.
        if launched == journey.id { return launches(to: journey.destination) }
        guard first.port == journey.destination else { return false }
        // Named work is unique to one launch: the flight that carried it
        // carried this stop. A stop with only goods or through freight
        // ahead of it is never matched by its port and burn alone.
        guard first.offer != nil || first.cabin != nil else { return false }
        return journey.burnProfile == first.burn && journey.manifest.contract?.id == first.offer?.id
            && journey.manifest.passengers?.booking.partyIDs == first.cabin?.partyIDs
    }
}

extension GameTime {
    /// "day N" counted from the start of the calendar.
    var dayStamp: String { "day \(elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds)" }
}

extension ItineraryStop {
    /// Whether an approved leg is this stop as authored: its port, burn
    /// and work. A route that only shares a destination is not.
    public func authored(_ leg: ScheduledLeg) -> Bool {
        port == leg.destination && burn == leg.burn && offer?.id == leg.offer?.id
            && cabin?.partyIDs == leg.cabin?.partyIDs && through.map(\.id) == leg.through.map(\.id)
    }
}

extension GameState {
    public func voyagePlan(for ship: ShipID) -> VoyagePlan? { voyagePlans.first { $0.ship == ship } }

    /// Stops at the front of the plan that cannot be edited: the leg in
    /// flight and legs approved as orders. Cancel orders to change them.
    public func lockedStops(for ship: ShipID) -> Int {
        guard let plan = voyagePlan(for: ship) else { return 0 }
        let stops = plan.itinerary.stops
        var count = 0
        if let flight = activeJourney, plan.fliesFirstStop(flight) { count = 1 }
        if let run = orders.active, run.ship == ship, run.followsPlan == true, case .route(let legs) = run.instruction,
           legs.indices.contains(run.index) {
            let ahead = Array(legs[run.index...])
            if ahead.first?.origin == plan.itinerary.origin, stops.count >= ahead.count,
               zip(stops, ahead).allSatisfy({ $0.authored($1) }) { count = max(count, ahead.count) }
        }
        return count
    }

    /// The saved plan's stops after a route's remaining legs, when the plan
    /// still matches those legs. Orders never fly them.
    func continuation(after legs: [ScheduledLeg], ship: ShipID) -> [ItineraryStop] {
        guard let plan = voyagePlan(for: ship), let first = legs.first else { return [] }
        let rest = plan.itinerary
        guard rest.origin == first.origin, rest.stops.count >= legs.count,
              zip(rest.stops, legs).allSatisfy({ $0.port == $1.destination }) else { return [] }
        return Array(rest.stops.dropFirst(legs.count))
    }

    /// The saved itinerary at exactly the revision a command was made from.
    func currentPlan(for ship: ShipID, revision: Int) throws -> VoyageItinerary {
        guard let plan = voyagePlan(for: ship) else {
            throw CommandRejection(.invalidState, "This ship has no saved plan. Plan a stop first.")
        }
        guard plan.revision == revision else {
            throw CommandRejection(.staleQuote, "This plan changed in another window or after a flight. Nothing happened. Review it again.")
        }
        return plan.itinerary
    }

    /// The captain's edit of a hull's plan, made from `revision` (zero when
    /// there was none). Nil clears it. Never buys, signs, books or moves
    /// anything. Legs in flight or approved as orders stay as they are.
    mutating func editVoyagePlan(_ itinerary: VoyageItinerary?, ship: ShipID, revision: Int,
                                 catalog: GameCatalog) throws -> CommandReceipt {
        guard player.ownedShips[ship] != nil else { throw CommandRejection(.unknownShip, "This ship is unavailable.") }
        let current = voyagePlan(for: ship)
        guard (current?.revision ?? 0) == revision else {
            throw CommandRejection(.staleQuote, "This plan changed in another window or after a flight. Nothing was saved. Review it again.")
        }
        let locked = lockedStops(for: ship)
        let itinerary = itinerary.flatMap { $0.stops.isEmpty ? nil : $0 }
        if let itinerary {
            if locked > 0 {
                guard let current, current.itinerary.origin == itinerary.origin, itinerary.stops.count >= locked,
                      Array(itinerary.stops.prefix(locked)) == Array(current.itinerary.stops.prefix(locked)) else {
                    throw CommandRejection(.invalidState, "Legs in flight or approved as orders can’t change here. Cancel the orders first, or edit the stops after them.")
                }
            } else {
                let here = position(of: ship)?.station
                guard itinerary.origin == here || (here == nil && itinerary.origin == current?.itinerary.origin) else {
                    throw CommandRejection(.wrongStation, "Plan from the port where this ship is docked.")
                }
            }
            try storeVoyagePlan(itinerary, ship: ship, catalog: catalog)
        } else {
            guard locked == 0 else {
                throw CommandRejection(.invalidState, "A leg of this plan is approved or in flight. Cancel the orders, or wait until it lands, before clearing it.")
            }
            if current != nil {
                planCounter = try nextPlanRevision()
                voyagePlans.removeAll { $0.ship == ship }
            }
        }
        return .voyagePlanSaved(ship: ship, revision: voyagePlan(for: ship)?.revision ?? 0)
    }

    /// Store a plan with a new revision after the same checks a restore runs.
    mutating func storeVoyagePlan(_ itinerary: VoyageItinerary, ship: ShipID, catalog: GameCatalog) throws {
        try checkPlan(itinerary, catalog: catalog)
        let locked = lockedStops(for: ship)
        try checkWork(itinerary, ship: ship, locked: locked)
        planCounter = try nextPlanRevision()
        var plan = VoyagePlan(ship: ship, itinerary: itinerary, revision: planCounter, drafted: currentTime)
        // An edit after a stop in flight keeps that stop, and the flight
        // that flies it.
        if locked > 0, let old = voyagePlan(for: ship), old.itinerary.origin == itinerary.origin,
           Array(old.itinerary.stops.prefix(locked)) == Array(itinerary.stops.prefix(locked)) {
            plan.launched = old.launched
        }
        voyagePlans = voyagePlans.filter { $0.ship != ship } + [plan]
    }

    /// Remember that `flight` launched the plan's first stop: to its port,
    /// or, for an approved backup on the final stop, to the backup's port.
    mutating func markLaunched(_ flight: ActiveJourney, ship: ShipID) {
        guard let index = voyagePlans.firstIndex(where: { $0.ship == ship }),
              voyagePlans[index].itinerary.origin == flight.origin,
              voyagePlans[index].launches(to: flight.destination) else { return }
        voyagePlans[index].launched = flight.id
    }

    /// The flight carried the plan's first leg as authored: its direct job,
    /// its parties and every job it signs. Then the plan moves on from the
    /// new port. Any other arrival leaves the plan for the captain, who
    /// sees that it was made at another port.
    mutating func advanceVoyagePlan(after journey: ActiveJourney) {
        guard let index = voyagePlans.firstIndex(where: { $0.ship == journey.ship }) else { return }
        let plan = voyagePlans[index]
        if plan.launched == journey.id { voyagePlans[index].launched = nil }
        // Only the plan's own launch, or a flight carrying the stop's named
        // work. Another flight to the same port leaves the plan as it was.
        guard plan.fliesFirstStop(journey), let first = plan.itinerary.stops.first,
              let revision = try? nextPlanRevision() else { return }
        let signed = Set((player.ownedShips[journey.ship]?.consignments ?? []).map(\.id))
            .union(consignmentOutcomes.filter { $0.ship == journey.ship && $0.at >= journey.departedAt }.map(\.id))
            .union((ledger.lastVoyage(of: journey.ship).map { $0.journey.id == journey.id ? $0.throughDeliveries : [] } ?? []).map(\.id))
        guard first.through.allSatisfy({ signed.contains(Consignment.id(for: $0)) }) else { return }
        var next = plan.itinerary
        guard (try? next.reorigin(journey.destination, dropping: 1)) != nil else { return }
        planCounter = revision
        if next.stops.isEmpty {
            voyagePlans.remove(at: index)
        } else {
            voyagePlans[index] = VoyagePlan(ship: plan.ship, itinerary: next, revision: revision, drafted: currentTime)
        }
    }

    /// Goods bought at the berth fill the plan's first purchase of that
    /// item, so a departure never buys them a second time. The plan's other
    /// work, limits and stops stay as the captain set them.
    mutating func absorbPurchase(_ item: CommodityID, _ quantity: Int, at station: StationID, ship: ShipID) {
        guard quantity > 0, let index = voyagePlans.firstIndex(where: { $0.ship == ship }), lockedStops(for: ship) == 0,
              let revision = try? nextPlanRevision() else { return }
        var itinerary = voyagePlans[index].itinerary
        guard itinerary.origin == station, let first = itinerary.stops.first,
              let slot = first.purchases.firstIndex(where: { $0.item == item }) else { return }
        guard (try? itinerary.update(at: 0, { stop in
            let left = stop.purchases[slot].quantity - min(quantity, stop.purchases[slot].quantity)
            if left > 0 { stop.purchases[slot].quantity = left } else { stop.purchases.remove(at: slot) }
        })) != nil else { return }
        planCounter = revision
        voyagePlans[index] = VoyagePlan(ship: ship, itinerary: itinerary, revision: revision, drafted: currentTime)
    }

    /// The next plan revision, kept inside the bound a restore accepts.
    func nextPlanRevision() throws -> Int {
        guard planCounter >= 0, planCounter < Int.max - 2 else { throw CommandRejection.arithmetic }
        return planCounter + 1
    }

    /// Editable stops never author work already signed, delivered or
    /// closed: a plan can't authorize a second signature. Stops in flight
    /// or approved as orders carry their own, signed at departure.
    func checkWork(_ itinerary: VoyageItinerary, ship: ShipID, locked: Int) throws {
        let taken = Set(consignments.map(\.id)).union(consignmentOutcomes.map(\.id))
        for stop in itinerary.stops.dropFirst(locked) {
            for job in [stop.offer].compactMap({ $0 }) + stop.through where taken.contains(Consignment.id(for: job)) {
                throw CommandRejection(.offerUnavailable, "\(job.lane.name) is already signed or closed. Remove it from the plan.")
            }
            // A backup must clear its own costs, as the leg that flies it
            // checks. Older saves with a negative floor still load.
            if case .adaptive(let load)? = stop.response, load.minimumNet < 0 {
                throw CommandRejection(.invalidQuantity, "A backup load’s minimum net can’t be below zero.")
            }
        }
    }

    /// Bounds and structure only: today's catalog lists are checked when
    /// work is signed, so retired content never strands a saved plan.
    func checkPlan(_ itinerary: VoyageItinerary, catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "A saved itinerary is malformed.")
        try itinerary.validate()
        // An empty plan is no plan: it is cleared, never stored, so every
        // accepted edit is one a restore accepts too.
        guard !itinerary.stops.isEmpty else { throw CommandRejection(.invalidState, "Add a stop, or clear the plan.") }
        guard itinerary.ports.allSatisfy({ catalog.stations[$0] != nil }),
              (itinerary.readyAt ?? .zero) <= currentTime.addingDays(TradeInstruction.maximumRouteDays) else { throw invalid }
        for stop in itinerary.stops {
            if let offer = stop.offer, !offer.hasConsistentTerms { throw invalid }
            if let cabin = stop.cabin, !(cabin.parties.count <= 64 && cabin.parties.allSatisfy(\.valid)) { throw invalid }
            // Direct-only work can never be authored as through freight.
            guard stop.through.allSatisfy({ job in
                job.hasConsistentTerms && job.eventID == nil && job.commission == nil && job.lane.passenger == nil
                    && job.lane.requiredHull == nil && catalog.construction(for: job.lane) == nil
            }) else { throw invalid }
        }
    }

    /// Validate every saved plan before any of it is used. A plan may be
    /// stale, made at a port the hull has left; the captain repairs it.
    func checkVoyagePlans(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "A saved itinerary does not match its ship.")
        let plans = voyagePlans
        guard plans.count <= max(1, player.ownedShips.count), Set(plans.map(\.ship)).count == plans.count,
              planCounter >= 0, planCounter < Int.max - 1 else { throw invalid }
        for plan in plans {
            guard player.ownedShips[plan.ship] != nil, plan.revision > 0, plan.revision <= planCounter,
                  plan.drafted >= .zero, plan.drafted <= currentTime, !plan.itinerary.stops.isEmpty else { throw invalid }
            // A launch mark names the flight in the air that flies the stop.
            if let launched = plan.launched {
                guard let flight = activeJourney, flight.id == launched, flight.ship == plan.ship,
                      flight.origin == plan.itinerary.origin, plan.launches(to: flight.destination) else { throw invalid }
            }
            // Work signed elsewhere since the plan was saved stays on it for
            // the captain to remove: the next edit or departure refuses it.
            try checkPlan(plan.itinerary, catalog: catalog)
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
