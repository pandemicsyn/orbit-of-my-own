import Foundation

/// A bounded mandate for one captain aboard one ship. A two-port line must
/// alternate. A circuit flies its ports in the declared order and wraps back
/// home, never skipping one. Open routing may choose any port, but never a
/// story decision.
public struct StandingOrders: Codable, Equatable, Sendable {
    public enum Work: String, Codable, CaseIterable, Sendable {
        case freight, market, passengers, mixed

        func accepts(_ manifest: FlightManifest) -> Bool {
            guard !manifest.sponsored else { return false }
            if let offer = manifest.contract {
                guard offer.commission == nil, offer.eventID == nil, offer.lane.passenger == nil,
                      manifest.passengers == nil, manifest.quantity == offer.quantity else { return false }
                return self == .mixed || self == .freight
            }
            if manifest.passengers != nil {
                return manifest.quantity == 0 && (self == .passengers || self == .mixed)
            }
            return manifest.quantity > 0 && (self == .market || self == .mixed)
        }
    }

    public enum Pace: String, Codable, CaseIterable, Sendable {
        case flight, overnight, longRun
        public var secondsPerDay: Int64 {
            switch self { case .flight: 1; case .overnight: 60; case .longRun: 300 }
        }
    }

    public static let tripLimit = 365
    public static let waitLimit = 180
    public static let circuitStopLimits = 2...5
    /// The port of the first departure. Settable only by `starting(at:)`,
    /// which rotates a fixed route or rebases open routing as a whole.
    public internal(set) var home: StationID
    public var otherPort: StationID?
    /// A circuit's ordered stops after `home`, 2–5 distinct ports, flown in
    /// this order and then back home. Nil unless the line is a circuit;
    /// never set together with `otherPort`. Absent from saves of other lines.
    public var circuitStops: [StationID]?
    public var work: Work
    public var priority: TradePriority
    /// Rank each departure by the work it leaves at the next port as well
    /// (StandingNextLeg.swift). Off unless set, and saved only when on.
    @OrderPermission public var weighsNextLeg = false
    public var pace: Pace
    public var trips: Int
    public var maximumSpend: Int
    public var cashReserve: Int
    public var fuelReserve: Int
    public var minimumNet: Int
    public var waitDays: Int
    public var service: Bool
    /// With `.mixed` work only: also fly an ordinary job and public parties
    /// bound for the same port on one departure. Off by default.
    @OrderPermission public var combinesLoads = false
    /// A snapshot of the authorized credit threshold. Later changes to the
    /// captain's target or the price list cannot rewrite a running mandate.
    public var stopAtCash: Int?
    /// Credits the whole run may spend flying empty to the next port of a
    /// fixed line when no paying load qualifies: see `StandingRepositioning`.
    /// Nil, the default, never flies empty. Absent from saves while nil.
    public var repositionBudget: Int?

    public init(home: StationID, otherPort: StationID? = nil, circuitStops: [StationID]? = nil, work: Work = .freight,
                priority: TradePriority = .balanced, pace: Pace = .overnight, trips: Int = 12,
                maximumSpend: Int, cashReserve: Int, fuelReserve: Int = 0, minimumNet: Int = 1,
                waitDays: Int = 30, service: Bool = false, combinesLoads: Bool = false, repositionBudget: Int? = nil) {
        self.home = home
        self.otherPort = otherPort
        self.circuitStops = circuitStops
        self.work = work
        self.priority = priority
        self.pace = pace
        self.trips = trips
        self.maximumSpend = maximumSpend
        self.cashReserve = cashReserve
        self.fuelReserve = fuelReserve
        self.minimumNet = minimumNet
        self.waitDays = waitDays
        self.service = service
        self.combinesLoads = combinesLoads
        self.repositionBudget = repositionBudget
    }

    /// Whether a departure is work these terms approve: one kind of work,
    /// or, on a mixed line that combines loads, one ordinary job and public
    /// parties bound for the same port with nothing else aboard. Any job
    /// must be ordinary, as `LoadScope` offers them.
    func accepts(_ manifest: FlightManifest, in catalog: GameCatalog) -> Bool {
        if let job = manifest.contract, !LoadScope.ordinary(job, catalog: catalog) { return false }
        return work.accepts(manifest) || (combinesLoads && work == .mixed && Self.combined(manifest))
    }

    /// No commission, story event, charter guest, through freight, spot
    /// goods or sale: only the job's own cargo beside the parties.
    static func combined(_ manifest: FlightManifest) -> Bool {
        guard !manifest.sponsored, let offer = manifest.contract, let party = manifest.passengers else { return false }
        return offer.commission == nil && offer.eventID == nil && offer.lane.passenger == nil &&
            party.booking.origin == offer.origin && party.booking.destination == offer.destination &&
            manifest.quantity == offer.quantity && manifest.cargo.allSatisfy { $0.commodity == offer.commodity } &&
            manifest.forecastSales.allSatisfy { $0.kind == .contract }
    }

    /// Every port of a fixed line in flying order, `home` first: both ports
    /// of a two-port line, or a circuit's home and stops. Nil for open routing.
    public var routePorts: [StationID]? {
        if let circuitStops { return [home] + circuitStops }
        return otherPort.map { [home, $0] }
    }

    /// The port a fixed line flies to from `port`, wrapping back to `home`.
    /// Nil for open routing or a port off the route.
    public func nextPort(from port: StationID) -> StationID? {
        guard let route = routePorts, let index = route.firstIndex(of: port) else { return nil }
        return route[(index + 1) % route.count]
    }

    /// The port the flight numbered `index` (from 0) leaves. Nil for open
    /// routing after its first departure from `home`.
    func origin(ofRun index: Int) -> StationID? {
        guard let route = routePorts else { return index == 0 ? home : nil }
        return route[index % route.count]
    }

    /// These exact terms, set to leave `port` first: a fixed route rotated
    /// to begin there, in the same order, or open routing rebased there.
    /// Nil when `port` is not on a fixed route.
    public func starting(at port: StationID) -> StandingOrders? {
        var copy = self
        guard let route = routePorts else {
            copy.home = port
            return copy
        }
        guard let index = route.firstIndex(of: port) else { return nil }
        let rotated = Array(route[index...] + route[..<index])
        copy.home = rotated[0]
        if circuitStops != nil {
            copy.circuitStops = Array(rotated.dropFirst())
        } else {
            copy.otherPort = rotated[1]
        }
        return copy
    }

    /// Where the line may fly from `port`. A fixed line names exactly one
    /// port; a circuit off its route names none, so it can never open up.
    func destinations(from port: StationID) -> [StationID]? {
        if circuitStops != nil { return nextPort(from: port).map { [$0] } ?? [] }
        return otherPort.map { [port == home ? $0 : home] }
    }

    /// A preview or comparison counts from the first flight, which leaves
    /// a circuit's `home`. Elsewhere on the route, rotate it with `starting(at:)`.
    func checkCircuitStart(at port: StationID?) throws {
        guard circuitStops == nil || port == home else {
            throw CommandRejection(.wrongStation, "A circuit starts at its first port. Rotate it to start here.")
        }
    }

    func validate(in catalog: GameCatalog) throws {
        if let circuitStops {
            let ports = [home] + circuitStops
            guard otherPort == nil, Self.circuitStopLimits.contains(circuitStops.count),
                  Set(ports).count == ports.count, ports.allSatisfy({ catalog.stations[$0] != nil }) else {
                throw CommandRejection(.unavailableRoute, "Choose a circuit of three to six different ports.")
            }
        }
        guard catalog.stations[home] != nil, otherPort != home,
              otherPort.map({ catalog.stations[$0] != nil }) ?? true else {
            throw CommandRejection(.unavailableRoute, "Choose two different ports or allow open routing.")
        }
        guard (1...Self.tripLimit).contains(trips), (0...Self.waitLimit).contains(waitDays),
              maximumSpend > 0, minimumNet > 0, cashReserve >= 0, fuelReserve >= 0,
              stopAtCash.map({ $0 > 0 }) ?? true, priority != .spot else {
            throw CommandRejection(.invalidQuantity, "Check trip count, wait, spending cap, minimum profit and reserves.")
        }
        guard !combinesLoads || work == .mixed else {
            throw CommandRejection(.invalidState, "Combined freight and passengers need mixed work.")
        }
        if let repositionBudget {
            guard repositionBudget > 0, routePorts != nil, trips >= 2 else {
                throw CommandRejection(.invalidState, "An empty-leg allowance needs a positive budget on a fixed line or circuit of at least two flights.")
            }
        }
    }
}

/// This summary survives rotation of both the order log and voyage receipts.
/// Cash includes open cargo and tank fuel. Net counts settled sales and wear
/// service once, excluding the value of cargo still in the hold.
public struct StandingReport: Codable, Equatable, Sendable {
    public let terms: StandingOrders
    public let ship: ShipID
    public let started: GameTime
    public internal(set) var arrived = 0
    public internal(set) var cashChange = 0
    public internal(set) var net = 0
    public internal(set) var serviceCost = 0
    var currentService = 0
    public internal(set) var waits = 0
    public internal(set) var end: OrderEntry?
    /// The work flown and the last miss, counted by kind. Nil for a line
    /// approved before this record and ended without a landing or miss since.
    public internal(set) var activity: StandingActivity?
    /// The line's empty hops and what they charged its allowance. Nil
    /// until the first one; absent from saves while nil.
    public internal(set) var repositioning: StandingRepositioning?

    mutating func account(_ entry: OrderEntry) {
        guard end == nil else { return }
        cashChange = Int(clamping: Int128(cashChange) + Int128(entry.credits))
        if let realized = entry.realizedNet {
            arrived += 1
            net = Int(clamping: Int128(net) + Int128(realized))
        }
        if entry.kind == .waiting { waits += 1 }
        if entry.kind == .cancelled || entry.kind == .stopped || arrived == terms.trips {
            end = entry
            noteEnd()
        }
    }

    func check(in state: GameState, catalog: GameCatalog) throws {
        try terms.validate(in: catalog)
        let issue = CommandRejection(.invalidState, "The standing order summary is inconsistent.")
        guard started >= .zero, started <= state.currentTime, (0...terms.trips).contains(arrived),
              (0...terms.trips).contains(waits), serviceCost >= 0, terms.service || serviceCost == 0,
              (0...max(0, serviceCost)).contains(currentService), currentService <= terms.maximumSpend,
              net != Int.min, cashChange != Int.min, checkActivity(in: state),
              checkRepositioning(in: state) else { throw issue }
        if let end {
            guard end.date >= started, end.date <= state.currentTime, end.id > 0,
                  end.id <= (state.orders.latest?.id ?? 0), end.kind == .stopped || end.kind == .cancelled ||
                    (end.kind == .arrived && (arrived == terms.trips || (arrived > 0 && terms.stopAtCash != nil))) else { throw issue }
        } else {
            guard let run = state.orders.active, run.standing == terms, run.issued == started,
                  run.ship == ship, run.index == arrived else { throw issue }
        }
    }
}

public extension OrderRun {
    var standing: StandingOrders? {
        if case .standing(let terms) = instruction { return terms }
        return nil
    }
}

extension OrderRun {
    func checkStanding(_ line: StandingOrders, in state: GameState, catalog: GameCatalog,
                       vessel: ShipState, approving: Bool) throws {
        try line.validate(in: catalog)
        let end = issued.addingDays(TradeInstruction.maximumRouteDays)
        let issue = CommandRejection(.invalidState, "The captain’s standing orders do not match this ship or port.")
        guard (0..<line.trips).contains(index), state.currentTime <= end,
              line.fuelReserve < vessel.fuelCapacity,
              line.work != .passengers || (catalog.hulls[vessel.hull]?.passengerSeats(on: vessel) ?? 0) > 0 else { throw issue }
        if approving, let goal = line.stopAtCash, state.player.credits >= goal {
            throw CommandRejection(.invalidQuantity, "Already at the cash target. Clear it to keep trading.")
        }
        if !approving {
            guard let progress = state.orders.standing, progress.end == nil, progress.terms == line else { throw issue }
        }
        // A fixed line's run index names the port it leaves; open routing
        // names only its first.
        let expected = line.origin(ofRun: index)
        let origin = state.activeJourney?.origin ?? state.player.currentStation
        guard let origin, expected == nil || origin == expected else { throw issue }
        // `checkPhase` admits only ready, seeking a load, or flying as scheduled.
        switch phase {
        case .flying(let journey, _):
            guard !approving, let flight = state.activeJourney, flight.id == journey, flight.ship == ship,
                  flight.departedAt >= issued, flight.departedAt <= state.currentTime,
                  state.currentTime < flight.arrivesAt, flight.arrivesAt <= end,
                  line.destinations(from: origin)?.contains(flight.destination) ?? true,
                  flight.projectedArrivalFuel >= line.fuelReserve,
                  // The recorded empty hop, or an approved paying load.
                  state.orders.standing?.fliesEmpty(flight, run: index) == true || (line.accepts(flight.manifest, in: catalog) &&
                    Int128(flight.manifest.forecastNet) >= Int128(line.minimumNet) + Int128(state.orders.standing?.currentService ?? 0)),
                  flight.manifest.forecastQuantity == flight.manifest.quantity else { throw issue }
        case .ready, .seekingLoad:
            guard !state.isTravelling else { throw issue }
            guard vessel.lots.isEmpty else {
                throw CommandRejection(.cargoFull, "Clear the hold first. Standing orders never sell cargo you loaded yourself.")
            }
            if case .seekingLoad(let waitingSince, let retryDeparture) = phase {
                guard issued <= waitingSince, waitingSince <= state.currentTime,
                      state.currentTime < retryDeparture, retryDeparture <= min(end, waitingSince.addingDays(line.waitDays))
                else { throw issue }
            } else if state.currentTime != issued && index == 0 { throw issue }
        case .holdingDeparture, .holdingSale, .review:
            throw issue
        }
    }
}

/// An opt-in permission on approved terms. It reads as off when its key is
/// absent or false and is saved only while on, so terms written before it
/// existed, or with it off, keep their exact save format. Any other value
/// fails to decode.
@propertyWrapper
struct OrderPermission: Codable, Equatable, Sendable {
    var wrappedValue: Bool

    init(wrappedValue: Bool) { self.wrappedValue = wrappedValue }

    init(from decoder: Decoder) throws {
        wrappedValue = try decoder.singleValueContainer().decode(Bool.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

// Synthesized coding picks these over the generic members wherever the
// wrapper is used, as for `OptionalSnapshot`.
extension KeyedDecodingContainer {
    func decode(_: OrderPermission.Type, forKey key: Key) throws -> OrderPermission {
        OrderPermission(wrappedValue: try decodeIfPresent(Bool.self, forKey: key) ?? false)
    }
}

extension KeyedEncodingContainer {
    mutating func encode(_ permission: OrderPermission, forKey key: Key) throws {
        if permission.wrappedValue { try encode(true, forKey: key) }
    }
}
