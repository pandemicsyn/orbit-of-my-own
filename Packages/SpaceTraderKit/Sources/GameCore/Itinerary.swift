import Foundation
import OrbitalMechanics

// Editing and validation of the captain's route. Each edit is made on a copy
// and checked by the stop rules `validate()` also applies to a decoded plan;
// a refused edit changes nothing. `validate()` adds the key, `nextKey` and
// `readyAt` checks, and saving a plan runs it. Stop keys come from `nextKey`
// on insert, and `update` keeps a stop's key, so an edit never reuses one.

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
