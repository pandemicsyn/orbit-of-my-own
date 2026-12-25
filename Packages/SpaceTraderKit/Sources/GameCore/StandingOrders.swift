import Foundation

/// A bounded mandate for one captain aboard one ship. A two-port line must
/// alternate. Open routing may choose any port, but never a story decision.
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
    public let home: StationID
    public var otherPort: StationID?
    public var work: Work
    public var priority: TradePriority
    public var pace: Pace
    public var trips: Int
    public var maximumSpend: Int
    public var cashReserve: Int
    public var fuelReserve: Int
    public var minimumNet: Int
    public var waitDays: Int
    public var service: Bool
    /// A snapshot of the authorized credit threshold. Later changes to the
    /// captain's target or the price list cannot rewrite a running mandate.
    public var stopAtCash: Int?

    public init(home: StationID, otherPort: StationID? = nil, work: Work = .freight,
                priority: TradePriority = .balanced, pace: Pace = .overnight, trips: Int = 12,
                maximumSpend: Int, cashReserve: Int, fuelReserve: Int = 0, minimumNet: Int = 1,
                waitDays: Int = 30, service: Bool = false) {
        self.home = home
        self.otherPort = otherPort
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
    }

    func destinations(from port: StationID) -> [StationID]? {
        otherPort.map { [port == home ? $0 : home] }
    }

    func validate(in catalog: GameCatalog) throws {
        guard catalog.stations[home] != nil, otherPort != home,
              otherPort.map({ catalog.stations[$0] != nil }) ?? true else {
            throw CommandRejection(.unavailableRoute, "Choose two different ports or allow open routing.")
        }
        guard (1...Self.tripLimit).contains(trips), (0...Self.waitLimit).contains(waitDays),
              maximumSpend > 0, minimumNet > 0, cashReserve >= 0, fuelReserve >= 0,
              stopAtCash.map({ $0 > 0 }) ?? true, priority != .spot else {
            throw CommandRejection(.invalidQuantity, "Check trip count, wait, spending cap, minimum profit and reserves.")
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
              net != Int.min, cashChange != Int.min, checkActivity(in: state) else { throw issue }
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
              line.work != .passengers || (catalog.hulls[vessel.hull]?.passengerSeats ?? 0) > 0 else { throw issue }
        if approving, let goal = line.stopAtCash, state.player.credits >= goal {
            throw CommandRejection(.invalidQuantity, "Already at the cash target. Clear it to keep trading.")
        }
        if !approving {
            guard let progress = state.orders.standing, progress.end == nil, progress.terms == line else { throw issue }
        }
        let expected = index.isMultiple(of: 2) ? line.home : line.otherPort
        let origin = state.activeJourney?.origin ?? state.player.currentStation
        guard let origin, (index > 0 && line.otherPort == nil) || origin == expected else { throw issue }
        // `checkPhase` admits only ready, seeking a load, or flying as scheduled.
        switch phase {
        case .flying(let journey, _):
            guard !approving, let flight = state.activeJourney, flight.id == journey, flight.ship == ship,
                  flight.departedAt >= issued, flight.departedAt <= state.currentTime,
                  state.currentTime < flight.arrivesAt, flight.arrivesAt <= end,
                  line.destinations(from: origin)?.contains(flight.destination) ?? true,
                  flight.projectedArrivalFuel >= line.fuelReserve, line.work.accepts(flight.manifest),
                  Int128(flight.manifest.forecastNet) >= Int128(line.minimumNet) + Int128(state.orders.standing?.currentService ?? 0),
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
