import Foundation

// What a standing line flew and missed, kept on its summary for the report
// on return. Written only where the engine already landed a flight, waited
// or stopped, and read only to explain: nothing here prices, ranks,
// authorizes or chooses a departure, and it moves no money. Its figures are
// counts and typed causes, never amounts, so the summary's cash, net and
// service, the receipts and the order totals stay the only accounts.

/// The work a standing line flew and the last time it found none, for the
/// line in its `StandingReport`. Bounded: five counters, one landing and one
/// miss, whatever the length of the line or the log.
public struct StandingActivity: Codable, Equatable, Sendable {
    /// What a landed flight carried, read from its real manifest rather than
    /// what it paid: signed work and passengers count by being aboard.
    public enum Load: String, Codable, CaseIterable, Sendable {
        /// Signed freight, or a sponsored crate, and no passengers.
        case freight
        /// Passengers, by cabin booking or a passenger contract, and no
        /// signed freight.
        case passengers
        /// Signed freight and passengers on the same landing, counted once.
        case freightAndPassengers
        /// Only market cargo: no signed work and no passengers.
        case market
        /// Nothing aboard: no signed work, passengers or cargo.
        case empty

        public init(_ manifest: FlightManifest) {
            let signed = manifest.sponsored || (manifest.contract.map { $0.lane.passenger == nil } ?? false)
            let seated = manifest.passengerCount > 0
            switch (signed, seated) {
            case (true, true): self = .freightAndPassengers
            case (true, false): self = .freight
            case (false, true): self = .passengers
            case (false, false): self = manifest.quantity > 0 ? .market : .empty
            }
        }
    }

    /// Landings by what they carried. Each landing counts once, in one kind.
    public struct Landings: Codable, Equatable, Sendable {
        public internal(set) var freight = 0
        public internal(set) var passengers = 0
        public internal(set) var freightAndPassengers = 0
        public internal(set) var market = 0
        public internal(set) var empty = 0

        public init() {}

        public subscript(load: Load) -> Int {
            switch load {
            case .freight: freight
            case .passengers: passengers
            case .freightAndPassengers: freightAndPassengers
            case .market: market
            case .empty: empty
            }
        }

        /// Every landing counted here.
        public var total: Int { Int(clamping: exactTotal) }

        var exactTotal: Int128 { Load.allCases.reduce(Int128(0)) { $0 + Int128(self[$1]) } }

        mutating func add(_ load: Load) {
            func plus(_ value: inout Int) { value = Int(clamping: Int128(value) + 1) }
            switch load {
            case .freight: plus(&freight)
            case .passengers: plus(&passengers)
            case .freightAndPassengers: plus(&freightAndPassengers)
            case .market: plus(&market)
            case .empty: plus(&empty)
            }
        }
    }

    /// The line's latest landing.
    public struct Landing: Codable, Equatable, Sendable {
        public let journey: JourneyID
        /// The run number the log gives it: 1 for the first flight.
        public let flight: Int
        public let date: GameTime
        public let origin: StationID
        public let port: StationID
        public let load: Load
        public let passengers: Int
        /// Items of goods in the manifest, signed or not. A sponsored crate
        /// and passengers' baggage are not goods.
        public let cargo: Int
    }

    /// The last time the line found nothing it could fly, or stopped at a
    /// landing it could not settle. Repeated looks during one wait update
    /// this one record; they are not further waits.
    public struct Miss: Codable, Equatable, Sendable {
        public enum Outcome: Codable, Equatable, Sendable {
            /// Still looking for a load at `port`.
            case waiting
            /// A departure qualified at the given time and the line flew it.
            case departed(GameTime)
            /// The line ended here: stopped for this reason, or cancelled
            /// while it waited. The summary's `end` says which.
            case ended
        }

        /// The engine's typed cause as of the latest look: a shortfall with
        /// its best net and floor, a refused departure, or a landing that
        /// could not settle.
        public internal(set) var reason: OrderReason
        /// When this wait began, or the refusal happened.
        public let since: GameTime
        /// The latest look. Equal to `since` for a refusal without a wait.
        public internal(set) var checked: GameTime
        /// Looks made during this wait, the first included. A wait already
        /// underway when this record began counts from its first look here.
        public internal(set) var looks: Int
        /// The first look this record counted: `since`, unless the wait
        /// began before this record did.
        public let firstLook: GameTime
        /// Where the line was docked.
        public let port: StationID
        /// The run number the miss concerns: the flight that could not
        /// leave, or the landing that could not settle.
        public let flight: Int
        public internal(set) var outcome: Outcome

        /// Every look of this wait is in `looks`.
        public var looksComplete: Bool { firstLook == since }

        /// The departure search's shortfall, when that was the cause.
        public var shortfall: StandingShortfall? {
            if case .noDeparture(let shortfall) = reason { return shortfall }
            return nil
        }

        /// True when the landing itself could not settle, rather than a
        /// departure failing to qualify.
        public var atLanding: Bool {
            switch reason {
            case .saleRefused, .settledBelowFloor, .holdNotCleared: true
            default: false
            }
        }
    }

    /// False for a line already running when this record was added: what
    /// it did before then is in `earlierLandings` and `earlierWaits` only.
    public let fromApproval: Bool
    /// Landings the summary had counted before this record began. Their
    /// kinds are unknown.
    public let earlierLandings: Int
    /// Waits the summary had counted before this record began. A miss
    /// among them is unknown.
    public let earlierWaits: Int
    public internal(set) var landings = Landings()
    public internal(set) var lastLanding: Landing?
    public internal(set) var lastMiss: Miss?
    /// A miss was saved that this build cannot read, such as one with a
    /// newer reason. Cleared by the next miss.
    fileprivate(set) var unreadableMiss: Bool?

    init(fromApproval: Bool, earlierLandings: Int = 0, earlierWaits: Int = 0) {
        self.fromApproval = fromApproval
        self.earlierLandings = earlierLandings
        self.earlierWaits = earlierWaits
    }

    /// Every landing of the line is counted by kind.
    public var landingsComplete: Bool { earlierLandings == 0 }

    /// `lastMiss` is the line's last miss, or there has been none. False
    /// only when the line waited before this record began and has not
    /// missed since.
    public var lastMissKnown: Bool { lastMiss != nil || (earlierWaits == 0 && unreadableMiss != true) }

    enum CodingKeys: String, CodingKey {
        case fromApproval, earlierLandings, earlierWaits, landings, lastLanding, lastMiss, unreadableMiss
    }

    /// A last landing or miss this build cannot read, such as one with a
    /// newer reason, reads as unknown rather than refusing the save. The
    /// counts must still read and add up to the summary's landings, so a
    /// newer kind of load needs its counter mapped onto these five.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fromApproval = try c.decode(Bool.self, forKey: .fromApproval)
        earlierLandings = try c.decode(Int.self, forKey: .earlierLandings)
        earlierWaits = try c.decode(Int.self, forKey: .earlierWaits)
        landings = try c.decode(Landings.self, forKey: .landings)
        lastLanding = (try? c.decodeIfPresent(Landing.self, forKey: .lastLanding)) ?? nil
        lastMiss = (try? c.decodeIfPresent(Miss.self, forKey: .lastMiss)) ?? nil
        let saved = try c.decodeIfPresent(Bool.self, forKey: .unreadableMiss) ?? false
        let unread = c.contains(.lastMiss) && lastMiss == nil
        unreadableMiss = unread || saved ? true : nil
    }
}

extension StandingReport {
    /// The record for this running line, begun from what the summary has
    /// counted so far when an older save had none. Nil once the line ended.
    private mutating func openActivity() -> StandingActivity? {
        guard end == nil else { return nil }
        return activity ?? StandingActivity(fromApproval: false, earlierLandings: arrived, earlierWaits: waits)
    }

    /// The first arrival of a standing flight, before the entry that
    /// settles it is written. Called once per landing, however it settles.
    mutating func noteLanding(_ flight: ActiveJourney, run: Int, at date: GameTime) {
        guard var record = openActivity() else { return }
        let load = StandingActivity.Load(flight.manifest)
        record.landings.add(load)
        record.lastLanding = .init(journey: flight.id, flight: run + 1, date: date, origin: flight.origin,
                                   port: flight.destination, load: load, passengers: flight.manifest.passengerCount,
                                   cargo: flight.manifest.quantity)
        activity = record
    }

    /// A look that found nothing to fly, or a landing that could not
    /// settle, before any entry for it is written. A look during the same
    /// wait updates that miss; `waiting` false means the line stops here.
    mutating func noteMiss(_ reason: OrderReason, since: GameTime, at date: GameTime, port: StationID,
                           run: Int, waiting: Bool) {
        guard var record = openActivity() else { return }
        let outcome: StandingActivity.Miss.Outcome = waiting ? .waiting : .ended
        if var miss = record.lastMiss, miss.outcome == .waiting, miss.since == since, miss.flight == run + 1 {
            miss.reason = reason
            miss.checked = date
            miss.looks = Int(clamping: Int128(miss.looks) + 1)
            miss.outcome = outcome
            record.lastMiss = miss
        } else {
            record.lastMiss = .init(reason: reason, since: since, checked: date, looks: 1, firstLook: date,
                                    port: port, flight: run + 1, outcome: outcome)
        }
        record.unreadableMiss = nil
        activity = record
    }

    /// A departure qualified: a wait in progress ends with it.
    mutating func noteDeparture(at date: GameTime) {
        guard end == nil, var record = activity, record.lastMiss?.outcome == .waiting else { return }
        record.lastMiss?.outcome = .departed(date)
        activity = record
    }

    /// The summary's `end` was just set, by an entry or at the cash target:
    /// a wait in progress ended with the line, as a cancellation does.
    mutating func noteEnd() {
        guard end != nil, activity?.lastMiss?.outcome == .waiting else { return }
        activity?.lastMiss?.outcome = .ended
    }

    /// What the engine guarantees by construction. The record explains and
    /// decides nothing, so a save that breaks it was not written by these
    /// orders and is refused like any other inconsistent summary.
    func checkActivity(in state: GameState) -> Bool {
        guard let record = activity else { return true }
        let counts = StandingActivity.Load.allCases.map { record.landings[$0] }
        guard (0...arrived).contains(record.earlierLandings), (0...waits).contains(record.earlierWaits),
              !record.fromApproval || (record.earlierLandings == 0 && record.earlierWaits == 0),
              counts.allSatisfy({ $0 >= 0 }),
              record.landings.exactTotal + Int128(record.earlierLandings) == Int128(arrived),
              // A landing this build could not read decodes as none.
              record.lastLanding == nil || record.landings.exactTotal > 0 else { return false }
        let latest = end?.date ?? state.currentTime
        if let landing = record.lastLanding {
            let aboard: Bool
            switch landing.load {
            case .freight: aboard = landing.passengers == 0
            case .passengers, .freightAndPassengers: aboard = landing.passengers > 0
            case .market: aboard = landing.passengers == 0 && landing.cargo > 0
            case .empty: aboard = landing.passengers == 0 && landing.cargo == 0
            }
            guard aboard, landing.cargo >= 0, landing.origin != landing.port,
                  (1...arrived).contains(landing.flight), landing.flight > record.earlierLandings,
                  landing.date >= started, landing.date <= latest else { return false }
        }
        guard let miss = record.lastMiss else { return true }
        guard miss.since >= started, miss.since <= miss.firstLook, miss.firstLook <= miss.checked, miss.checked <= latest,
              (1...StandingOrders.waitLimit + 1).contains(miss.looks),
              (1...terms.trips).contains(miss.flight) else { return false }
        if let landing = record.lastLanding, landing.flight == miss.flight {
            // A landing that could not settle is that run's landing.
            guard !miss.atLanding || landing.date == miss.since else { return false }
        }
        let settledBefore = miss.atLanding ? miss.flight : miss.flight - 1
        guard settledBefore <= arrived else { return false }
        switch miss.reason {
        case .noDeparture(.belowFloor(_, let floor)):
            // The best funded net may clear the floor and still miss the
            // priority, so only the floor itself is fixed.
            guard floor == terms.minimumNet else { return false }
        case .noDeparture(.noEligibleLoad(_, let budget, let reserve)):
            guard (0...terms.maximumSpend).contains(budget), reserve == terms.fuelReserve else { return false }
        case .settledBelowFloor(let net, let floor):
            guard floor == terms.minimumNet, net < floor else { return false }
        case .departureRefused, .saleRefused, .holdNotCleared:
            break
        default:
            return false
        }
        switch miss.outcome {
        case .waiting:
            guard !miss.atLanding, end == nil, let run = state.orders.active,
                  case .seekingLoad(let since, _) = run.phase, since == miss.since,
                  miss.flight == arrived + 1 else { return false }
        case .departed(let date):
            guard !miss.atLanding, date >= miss.checked, date <= state.currentTime else { return false }
        case .ended:
            guard end != nil else { return false }
        }
        return true
    }
}
