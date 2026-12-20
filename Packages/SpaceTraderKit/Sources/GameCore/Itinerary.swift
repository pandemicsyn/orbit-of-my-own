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

    public init(
        port: StationID, burn: BurnProfile = .economy, waitSeconds: Int64 = 0, offer: FreightOffer? = nil,
        cabin: CabinReservation? = nil, through: [FreightOffer] = [], purchases: [PurchaseLimit] = [],
        maximumSpend: Int = 0, fuelReserve: Int = 0, minimumSpotProceeds: Int? = nil
    ) {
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
    public static let maximumStops = 6
    public var origin: StationID
    public private(set) var stops: [ItineraryStop]

    public init(origin: StationID, stops: [ItineraryStop] = []) {
        self.origin = origin
        self.stops = stops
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
    }
}

/// A projection of a whole itinerary with the same dispatch, arrival and
/// settlement code the ship will run. Never serialized.
public struct ItineraryQuote: Sendable {
    public struct Stop: Sendable {
        public let index: Int
        public let port: StationID
        /// The leg as it would be approved, with absolute dates.
        public let leg: ScheduledLeg?
        public let projection: LegProjection?
        /// Why this stop cannot be flown as authored. Later stops wait on it.
        public let issue: CommandRejection?
        /// Free and signed cargo aboard after arrival and any authorized sale.
        public let freeCargo: [CommodityID: Int]
        public let signedCargo: [CommodityID: Int]
        public let cash: Int?
        /// The projected board at this port when the ship docks. Through
        /// work for the next leg is chosen from it and rechecked at launch.
        public let postedOnArrival: [FreightOffer]
        public var arrival: GameTime? { projection?.flight.arrivesAt }
        public var departure: GameTime? { leg?.departure }
    }

    public struct Commitment: Sendable {
        public enum Status: Sendable, Equatable {
            /// Paid at `stop` on its signed terms.
            case delivered(stop: Int)
            /// Still aboard and on time when the itinerary ends.
            case aboard
            /// The deadline passes before delivery.
            case missed
            /// Signed by this itinerary but not delivered by it.
            case undelivered
        }
        public let offer: FreightOffer
        /// Nil for work already signed before this itinerary.
        public let signedAtStop: Int?
        public let status: Status
        public let eta: GameTime?
        public let payment: Int
        /// Seconds to spare against each deadline at the delivery ETA.
        /// Negative means that tier is lost.
        public let dueMargin: Int64?
        public let earlyMargin: Int64?
        public let priorityMargin: Int64?
    }

    public let stops: [Stop]
    public let commitments: [Commitment]

    /// Legs ready to approve or fly, in order, up to the first flagged stop.
    public var legs: [ScheduledLeg] { Array(stops.prefix { $0.issue == nil }.compactMap(\.leg)) }

    /// The first reason this itinerary cannot be flown as authored.
    public var issue: CommandRejection? {
        stops.first { $0.issue != nil }?.issue ?? commitments.lazy.compactMap(\.issue).first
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
    func quote(_ itinerary: VoyageItinerary, from state: GameState, catalog: GameCatalog) -> ItineraryQuote {
        var stops: [ItineraryQuote.Stop] = []
        var current = state
        var origin = itinerary.origin
        var clock = state.currentTime
        var blocked: CommandRejection?
        if state.isTravelling || state.player.currentStation != itinerary.origin {
            blocked = CommandRejection(.wrongStation, "Plan the itinerary from the ship's current berth.")
        } else {
            do { try itinerary.validate() } catch { blocked = (error as? CommandRejection) ?? .arithmetic }
        }
        for (index, stop) in itinerary.stops.enumerated() {
            if let reason = blocked {
                stops.append(.init(index: index, port: stop.port, leg: nil, projection: nil, issue: reason,
                                   freeCargo: [:], signedCargo: [:], cash: nil, postedOnArrival: []))
                if index == 0 { blocked = CommandRejection(.invalidState, "Fix stop 1 first.") }
                continue
            }
            let (departure, overflow) = clock.elapsedSeconds.addingReportingOverflow(stop.waitSeconds)
            let leg = overflow ? nil : resolve(stop, from: origin, at: GameTime(elapsedSeconds: departure))
            do {
                guard let leg else { throw CommandRejection(.invalidQuantity, "Choose a shorter wait.") }
                guard let ship = current.player.boardedShip else { throw CommandRejection(.unknownShip, "Board a ship first.") }
                try leg.check(for: ship, catalog: catalog)
                let projection = try project(leg, from: current, catalog: catalog)
                // A floor is met by spare cargo alone. Signed freight is never sold
                // or counted, so a floor only it could reach is flagged here
                // instead of at the berth.
                if let floor = leg.minimumSpotProceeds {
                    let sold = projection.receipt.sales.filter { $0.kind == .spot }.reduce(0) { $0 + $1.proceeds }
                    guard sold >= floor else {
                        throw CommandRejection(.staleQuote, "Spare cargo sells for \(sold) cr here, below your \(floor) cr floor. Signed freight never counts toward it.")
                    }
                }
                current = projection.arrival
                let vessel = current.player.ownedShips[ship.id]
                stops.append(.init(
                    index: index, port: stop.port, leg: leg, projection: projection, issue: nil,
                    freeCargo: vessel?.freeCargo ?? [:],
                    signedCargo: vessel.map { $0.cargo.merging($0.freeCargo) { $0 - $1 }.filter { $0.value > 0 } } ?? [:],
                    cash: current.player.credits, postedOnArrival: current.board.offers))
                clock = projection.flight.arrivesAt
                origin = stop.port
            } catch {
                let issue = (error as? CommandRejection) ?? .arithmetic
                stops.append(.init(index: index, port: stop.port, leg: leg, projection: nil, issue: issue,
                                   freeCargo: [:], signedCargo: [:], cash: nil, postedOnArrival: []))
                blocked = CommandRejection(.invalidState, "Fix stop \(index + 1) first.")
            }
        }
        return ItineraryQuote(stops: stops, commitments: commitments(in: stops, start: state, end: current))
    }

    /// Absolute dates for one stop. The latest departure is the earliest
    /// signing or boarding cutoff of its work.
    private func resolve(_ stop: ItineraryStop, from origin: StationID, at departure: GameTime) -> ScheduledLeg {
        let cutoffs = [stop.offer?.acceptUntil, stop.cabin?.closesAt].compactMap { $0 } + stop.through.map(\.acceptUntil)
        return ScheduledLeg(
            origin: origin, destination: stop.port, burn: stop.burn, departure: departure,
            latestDeparture: cutoffs.min() ?? departure, offer: stop.offer, cabin: stop.cabin,
            purchases: stop.purchases, maximumSpend: stop.maximumSpend, fuelReserve: stop.fuelReserve,
            minimumSpotProceeds: stop.minimumSpotProceeds, through: stop.through
        )
    }

    private func commitments(in stops: [ItineraryQuote.Stop], start: GameState, end: GameState) -> [ItineraryQuote.Commitment] {
        guard let ship = start.player.activeShip else { return [] }
        var work: [(FreightOffer, Int?)] = (start.player.ownedShips[ship]?.consignments ?? []).map { ($0.offer, nil) }
        for stop in stops where stop.projection != nil {
            work += (stop.leg?.through ?? []).map { ($0, stop.index) }
        }
        return work.map { offer, signedAt in
            let id = Consignment.id(for: offer)
            let outcome = end.outcome(of: id)
            var status: ItineraryQuote.Commitment.Status
            var eta: GameTime?
            switch outcome?.kind {
            case .delivered?:
                let stop = stops.first { $0.port == offer.destination && $0.arrival == outcome?.at }?.index
                status = stop.map { .delivered(stop: $0) } ?? .aboard
                eta = outcome?.at
            case .lapsed?, .refused?, .released?:
                status = .missed
            case nil:
                status = signedAt == nil ? .aboard : .undelivered
                // Where the plan would still reach the buyer, show how late.
                eta = stops.first { $0.port == offer.destination && $0.projection != nil }?.arrival
                if let eta, eta > offer.dueAt { status = .missed }
            }
            func margin(_ limit: GameTime) -> Int64? { eta.map { limit.elapsedSeconds - $0.elapsedSeconds } }
            return .init(offer: offer, signedAtStop: signedAt, status: status, eta: eta, payment: outcome?.payment ?? 0,
                         dueMargin: margin(offer.dueAt), earlyMargin: margin(offer.earlyBy),
                         priorityMargin: margin(offer.priorityBy))
        }
    }

    /// Signed work on this hull, and work these legs would sign, must reach
    /// its buyer on time. Work already aboard may stay aboard past the last
    /// leg; work signed by these legs must be delivered by them.
    func checkCommitments(_ legs: [ScheduledLeg], from state: GameState, catalog: GameCatalog) throws {
        guard let ship = state.player.boardedShip,
              !ship.consignments.isEmpty || legs.contains(where: { !$0.through.isEmpty }) else { return }
        var end = state
        var stops: [ItineraryQuote.Stop] = []
        for (index, leg) in legs.enumerated() {
            let projection = try project(leg, from: end, catalog: catalog)
            end = projection.arrival
            stops.append(.init(index: index, port: leg.destination, leg: leg, projection: projection, issue: nil,
                               freeCargo: [:], signedCargo: [:], cash: nil, postedOnArrival: []))
        }
        if let issue = commitments(in: stops, start: state, end: end).lazy.compactMap(\.issue).first { throw issue }
    }

    /// Fly the first stop now, or after its wait at this berth, on the same
    /// path approved orders use. Later stops stay with the captain's plan.
    func departItinerary(
        _ itinerary: VoyageItinerary, ship id: ShipID, in state: inout GameState, catalog: GameCatalog
    ) throws -> CommandReceipt {
        guard let port = state.player.currentStation, port == itinerary.origin, state.player.activeShip == id,
              !itinerary.stops.isEmpty else {
            throw CommandRejection(.wrongStation, "Board the ship at the itinerary's first port.")
        }
        _ = try state.dockedShip(id, at: port)
        let plan = quote(itinerary, from: state, catalog: catalog)
        guard let first = plan.stops.first, let leg = first.leg, first.issue == nil else {
            throw plan.stops.first?.issue ?? CommandRejection(.invalidState, "Add a stop to fly.")
        }
        // Work signed at this departure must reach its buyer on this plan.
        // Work already aboard must not be lost on it.
        if let late = plan.commitments.first(where: { $0.status == .missed || ($0.signedAtStop == 0 && !$0.isDelivered) }) {
            throw late.issue ?? CommandRejection(.offerUnavailable, "\(late.offer.lane.name) is not delivered on this itinerary.")
        }
        if leg.departure > state.currentTime {
            guard !state.isPaused else {
                throw CommandRejection(.invalidState, "Resume the clock before waiting for a departure.")
            }
            try state.advanceDock(to: leg.departure, catalog: catalog)
        }
        try dispatch(leg, ship: id, in: &state, catalog: catalog, enforceLimits: true)
        guard let flight = state.activeJourney else { throw CommandRejection.arithmetic }
        return .departed(journey: flight.id, ship: id, destination: flight.destination,
                         fuelCommitted: flight.fuelCommitted, arrivesAt: flight.arrivesAt)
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
