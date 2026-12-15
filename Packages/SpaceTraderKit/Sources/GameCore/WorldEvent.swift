import Foundation

public enum WorldEventKind: String, CaseIterable, Codable, Sendable {
    case conveyor, dust, lift, ice, yard, strike, convoy, heat, festival, migration
    case storm, relay, scrap
    case printer, foundry, orchard

    public var art: String { "wire." + rawValue }
    public var isBreakthrough: Bool { self == .printer || self == .foundry || self == .orchard }
}

public enum EventScope: String, Codable, Sendable {
    case station = "Station"
    case planet = "Planet"
    case region = "Regional"
    case system = "System"
}

public enum EventPhase: String, Codable, Sendable {
    case forecast = "Forecast"
    case active = "Active"
    case recovery = "Recovery"
    case closed = "Closed"
}

/// Authored changes to the physical warehouse. Daily flows are in milliunits.
/// A bulk order or a discovery moves a finite number of whole units over its
/// first 45 days. Everything still goes through normal capacity and pricing.
public struct MarketImpact: Codable, Equatable, Sendable {
    public let station: StationID
    public let commodity: CommodityID
    public internal(set) var supply: Int
    public internal(set) var demand: Int
    public internal(set) var batch: Int
    public internal(set) var delay: Int
    public internal(set) var openingBid: Int?
    public internal(set) var closingBid: Int?
    /// A nil sample means a full warehouse, distinct from an unpublished bid.
    public internal(set) var firstRunBids: [Int?] = []

    public init(
        _ station: StationID, _ commodity: CommodityID,
        supply: Int = 0, demand: Int = 0, batch: Int = 0, delay: Int = 0
    ) {
        self.station = station
        self.commodity = commodity
        self.supply = supply
        self.demand = demand
        self.batch = batch
        self.delay = delay
    }
}

/// One finite consignment. Some controllers only fund it if their reserve
/// actually falls below a threshold when the story breaks.
public struct ResponseOrder: Codable, Equatable, Sendable {
    public let id: FreightLaneID
    public let name: String
    public let origin, destination: StationID
    public let commodity: CommodityID
    public let quantity, payment, bonus: Int
    public let below: Int?
    public let repairDays: Int

    public init(
        _ name: String, id: FreightLaneID, _ origin: StationID, _ destination: StationID,
        _ commodity: CommodityID, _ quantity: Int, pay: Int, bonus: Int,
        below: Int? = nil, repairDays: Int = 0
    ) {
        self.id = id
        self.name = name
        self.origin = origin
        self.destination = destination
        self.commodity = commodity
        self.quantity = quantity
        payment = pay
        self.bonus = bonus
        self.below = below
        self.repairDays = repairDays
    }
}

/// A story can have several locations. The calendar picks one eligible edition.
public struct WorldStory: Codable, Equatable, Sendable {
    public internal(set) var source: StoryReference?
    public internal(set) var supplyProgram: String?
    public let kind: WorldEventKind
    public let scope: EventScope
    public let title, report, update, resolution: String
    public let lead, duration, recovery: Int
    public let impacts: [MarketImpact]
    public let orders: [ResponseOrder]

    public init(
        _ kind: WorldEventKind, _ scope: EventScope, _ title: String,
        _ report: String, update: String, resolution: String, lead: Int, duration: Int, recovery: Int,
        impacts: [MarketImpact], orders: [ResponseOrder] = []
    ) {
        self.kind = kind
        self.scope = scope
        self.title = title
        self.report = report
        self.update = update
        self.resolution = resolution
        self.lead = lead
        self.duration = duration
        self.recovery = recovery
        self.impacts = impacts
        self.orders = orders
    }
}

public struct EventDelivery: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let deliveredAt: GameTime
    public let amount: Int
    public let daysSaved: Int
}

/// An issued story freezes its coverage, contracts and schedule. New editions
/// never reprice a signed load, including after a save and relaunch.
public struct WorldEvent: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public internal(set) var source: StoryReference?
    public internal(set) var supplyProgram: String?
    public let kind: WorldEventKind
    public let scope: EventScope
    public let headline, report, update, resolution: String
    public let intensity: String?
    public let announcedAt, startsAt: GameTime
    public internal(set) var recoversAt, endsAt: GameTime
    public internal(set) var impacts: [MarketImpact]
    public internal(set) var orders: [FreightOffer] = []
    var repairDays: [String: Int] = [:]
    public internal(set) var deliveries: [EventDelivery] = []

    public var budget: Int { orders.reduce(0) { $0 + $1.lane.payment + $1.lane.priorityBonus } }
    public var paid: Int { deliveries.reduce(0) { $0 + $1.amount } }
    public var daysSaved: Int { deliveries.reduce(0) { $0 + $1.daysSaved } }
    public var openOrders: [FreightOffer] {
        orders.filter { order in !deliveries.contains { $0.id == order.id } }
    }
    public func phase(at time: GameTime) -> EventPhase {
        if time < startsAt { return .forecast }
        if time < recoversAt { return .active }
        if time < endsAt { return .recovery }
        return .closed
    }
    /// Local clocks follow each station's logistics delay, even after the
    /// first region has entered the active phase.
    public func phase(at time: GameTime, port: StationID, commodity: CommodityID? = nil) -> EventPhase {
        if phase(at: time) == .active && affects(port, commodity) && !impacts.contains(where: {
            $0.station == port && (commodity == nil || $0.commodity == commodity) && begins($0) <= time
        }) { return .forecast }
        return phase(at: time)
    }

    public static let firstRunDays = Array(stride(from: 0, through: 45, by: 5))

    func nextSample(_ impact: MarketImpact) -> GameTime {
        guard kind.isBreakthrough, impact.firstRunBids.count < Self.firstRunDays.count else { return endsAt }
        return begins(impact).addingDays(Self.firstRunDays[impact.firstRunBids.count])
    }

    public func deadline(at time: GameTime) -> GameTime {
        switch phase(at: time) {
        case .forecast: startsAt
        case .active: recoversAt
        case .recovery, .closed: endsAt
        }
    }
    public func affects(_ port: StationID, _ item: CommodityID? = nil) -> Bool {
        impacts.contains { $0.station == port && (item == nil || $0.commodity == item) }
    }
    public func begins(_ impact: MarketImpact) -> GameTime {
        startsAt.addingDays(impact.delay)
    }

    public func suspends(_ lane: FreightLane, at time: GameTime) -> Bool {
        kind == .strike && phase(at: time) == .active && affects(lane.origin, lane.commodity)
    }

    mutating func deliver(_ order: FreightOffer, at time: GameTime) throws -> EventDelivery {
        guard id == order.eventID, openOrders.contains(order), time <= order.dueAt else {
            throw CommandRejection(.invalidState, "This response order has already settled or is invalid.")
        }
        // A repair can remove future downtime only. A second signed call on
        // the same story retains its original cutoff and its full funding.
        let remaining = max(0, recoversAt.elapsedSeconds - max(startsAt, time).elapsedSeconds)
        let saved = min(repairDays[order.id, default: 0], Int(remaining / CoreLoopCommandHandler.gameDaySeconds))
        recoversAt = recoversAt.addingDays(-saved)
        endsAt = endsAt.addingDays(-saved)
        let delivery = EventDelivery(id: order.id, deliveredAt: time, amount: order.payout(at: time), daysSaved: saved)
        deliveries.append(delivery)
        return delivery
    }
}

extension GameTime {
    public func addingDays(_ days: Int) -> Self {
        Self(elapsedSeconds: Int64(clamping: Int128(elapsedSeconds) + Int128(days) * Int128(CoreLoopCommandHandler.gameDaySeconds)))
    }
}

public extension GameState {
    /// Most recent first, with a bounded archive of ended stories.
    var liveEvents: [WorldEvent] {
        world?.history.filter { $0.endsAt > currentTime } ?? []
    }

    /// Prioritize a local call the captain can take, then a current disruption.
    func news(at port: StationID, commodity: CommodityID? = nil) -> [WorldEvent] {
        func rank(_ event: WorldEvent) -> Int {
            if commodity == nil && event.openOrders.contains(where: { $0.origin == port && $0.isOpen(at: currentTime) }) { return 0 }
            switch event.phase(at: currentTime, port: port, commodity: commodity) {
            case .active: return 1
            case .forecast: return 2
            default: return 3
            }
        }
        return liveEvents.filter { event in
            event.affects(port, commodity) || (commodity == nil && rank(event) == 0)
        }.sorted { rank($0) < rank($1) }
    }
}
