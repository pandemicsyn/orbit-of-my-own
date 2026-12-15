import Foundation
import OrbitalMechanics

/// A maximum applies to *every* unit, including the last one up the price curve.
public struct PurchaseLimit: Codable, Equatable, Sendable {
    public var item: CommodityID
    public var quantity: Int
    public var unitCeiling: Int

    public init(item: CommodityID, quantity: Int, unitCeiling: Int) {
        self.item = item
        self.quantity = quantity
        self.unitCeiling = unitCeiling
    }
}

public struct LimitOrder: Codable, Equatable, Sendable {
    public var station: StationID
    public var buy: PurchaseLimit
    public var maximumSpend: Int
    public var through: GameTime

    public init(station: StationID, buy: PurchaseLimit, maximumSpend: Int, through: GameTime) {
        self.station = station
        self.buy = buy
        self.maximumSpend = maximumSpend
        self.through = through
    }
}

/// One specific departure. Never substitute a renewed posting, a new burn or
/// another hull. A nil sale floor means *keep* all non-contract cargo aboard.
public struct ScheduledLeg: Codable, Equatable, Sendable {
    public var origin: StationID
    public var destination: StationID
    public var burn: BurnProfile
    public var departure: GameTime
    public var latestDeparture: GameTime
    public var offer: FreightOffer?
    public var cabin: CabinReservation?
    public var purchases: [PurchaseLimit]
    public var maximumSpend: Int
    public var fuelReserve: Int
    public var minimumSpotProceeds: Int?

    public init(
        origin: StationID, destination: StationID, burn: BurnProfile, departure: GameTime,
        latestDeparture: GameTime, offer: FreightOffer? = nil, cabin: CabinReservation? = nil,
        purchases: [PurchaseLimit] = [],
        maximumSpend: Int, fuelReserve: Int = 0, minimumSpotProceeds: Int? = nil
    ) {
        self.origin = origin
        self.destination = destination
        self.burn = burn
        self.departure = departure
        self.latestDeparture = latestDeparture
        self.offer = offer
        self.cabin = cabin
        self.purchases = purchases
        self.maximumSpend = maximumSpend
        self.fuelReserve = fuelReserve
        self.minimumSpotProceeds = minimumSpotProceeds
    }

    /// Exact quote defaults. Keep spare cargo on signed jobs. A speculative
    /// load defaults to selling the full hold only at the displayed proceeds.
    public init(plan: LoadPlan) {
        let flight = plan.forecast.quote
        let date = GameTime(elapsedSeconds: flight.departureElapsedSeconds)
        let spot = plan.offer == nil && plan.cabin == nil && plan.forecast.unsold == 0 && plan.forecast.manifest.quantity > 0
        self.init(
            origin: StationID(rawValue: flight.origin.rawValue), destination: plan.destination,
            burn: flight.burnProfile, departure: date, latestDeparture: plan.offer?.acceptUntil ?? plan.cabin?.closesAt ?? date,
            offer: plan.offer, cabin: plan.cabin,
            purchases: plan.purchases.map { PurchaseLimit(item: $0.commodity, quantity: $0.quantity, unitCeiling: $0.lastUnitPrice) },
            maximumSpend: Int(clamping: Int128(plan.cost) + Int128(plan.forecast.topUpCost)),
            minimumSpotProceeds: spot ? plan.forecast.manifest.forecastProceeds : nil
        )
    }
}

public enum TradeInstruction: Codable, Equatable, Sendable {
    case purchase(LimitOrder)
    case route([ScheduledLeg])

    public static let maximumLegs = 3
    public static let maximumBuyDays = 365
    public static let maximumRouteDays = 50 * 365
}

public struct OrderRun: Codable, Equatable, Sendable {
    public let ship: ShipID
    public let issued: GameTime
    public let instruction: TradeInstruction
    public internal(set) var index = 0
    public internal(set) var journey: JourneyID?

    public var leg: ScheduledLeg? {
        guard case .route(let legs) = instruction, legs.indices.contains(index) else { return nil }
        return legs[index]
    }

    public var nextCheck: GameTime? {
        switch instruction {
        case .purchase(let limit): limit.through
        case .route: journey == nil ? leg?.departure : nil
        }
    }
}

public struct OrderEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case approved, departed, arrived, filled, stopped, cancelled, price
    }

    public let id: Int
    public let date: GameTime
    public let kind: Kind
    public let message: String
    /// Cash movement for just this entry. Inventory and burned fuel are
    /// valued separately on the voyage receipt.
    public let credits: Int
    public let signal: PriceWatch?
    /// Net at the intercept, before any subsequent manual sales.
    public let realizedNet: Int?
}

public struct CaptainOrders: Codable, Equatable, Sendable {
    public static let maximumWatches = 12
    static let historyLimit = 48
    public internal(set) var paused = false
    public internal(set) var active: OrderRun?
    /// A failed, uncommitted instruction may be edited while stopped at
    /// this berth. It has no authority to move cargo or advance time.
    public internal(set) var revision: OrderRun?
    public internal(set) var watches: [PriceWatch] = []
    public private(set) var entries: [OrderEntry] = []
    public internal(set) var readThrough = 0
    public var unread: Int { entries.prefix { $0.id > readThrough }.count }
    public var latest: OrderEntry? { entries.first }

    /// Distinguish changes to the wallet from profit on goods actually
    /// delivered. The summary is immutable even if the hold is sold later.
    public var lastReport: OrderReport? {
        guard active == nil, let end = entries.firstIndex(where: { $0.kind != .price }),
              let start = entries.firstIndex(where: { $0.kind == .approved }), start > end else { return nil }
        let actions = entries[end...start]
        let settled = actions.compactMap(\.realizedNet)
        return OrderReport(
            last: entries[end], duration: entries[end].date.elapsedSeconds - entries[start].date.elapsedSeconds,
            cashChange: Int(clamping: actions.reduce(Int128(0)) { $0 + Int128($1.credits) }),
            legs: settled.count,
            net: settled.isEmpty ? nil : Int(clamping: settled.reduce(Int128(0)) { $0 + Int128($1) })
        )
    }

    mutating func record(
        _ kind: OrderEntry.Kind, at date: GameTime, _ message: String,
        credits: Int = 0, signal: PriceWatch? = nil, realizedNet: Int? = nil
    ) {
        let id = (latest?.id ?? 0) + 1
        entries.insert(OrderEntry(id: id, date: date, kind: kind, message: message,
                                  credits: credits, signal: signal, realizedNet: realizedNet), at: 0)
        if entries.count > Self.historyLimit { entries.removeLast() }
    }

    mutating func stop(at date: GameTime, _ message: String, credits: Int = 0, realizedNet: Int? = nil) {
        if let active, active.journey == nil, (active.nextCheck ?? date) >= date {
            revision = active
        }
        active = nil
        paused = true
        record(.stopped, at: date, message, credits: credits, realizedNet: realizedNet)
    }
}

public struct OrderReport: Equatable, Sendable {
    public let last: OrderEntry
    public let duration: Int64
    public let cashChange: Int
    public let legs: Int
    public let net: Int?
}

extension PurchaseLimit {
    func check(at station: StationID, for ship: ShipState, catalog: GameCatalog) throws {
        guard let definition = catalog.commodities[item], definition.cargoUnitsPerItem > 0,
              catalog.stations[station]?.marketRules[item] != nil else {
            throw CommandRejection(.unknownCommodity, "Select cargo traded at this station.")
        }
        guard quantity > 0, quantity <= ship.cargoCapacity / definition.cargoUnitsPerItem, unitCeiling > 0 else {
            throw CommandRejection(.invalidQuantity, "Choose a load that fits this ship and a positive unit limit.")
        }
    }
}

extension ScheduledLeg {
    func check(for ship: ShipState, catalog: GameCatalog) throws {
        guard origin != destination, catalog.stations[origin] != nil, catalog.stations[destination] != nil,
              catalog.hulls[ship.hull]?.burns.contains(burn) == true else {
            throw CommandRejection(.unavailableRoute, "Choose a reachable destination and a supported burn.")
        }
        guard departure >= .zero, departure <= latestDeparture else {
            throw CommandRejection(.deadlineMissed, "The selected window is past your latest departure.")
        }
        if let cabin {
            guard offer == nil, latestDeparture <= cabin.closesAt, let hull = catalog.hulls[ship.hull] else {
                throw CommandRejection(.offerUnavailable, "Check the cabin terms and boarding cutoff.")
            }
            try cabin.check(on: hull, from: origin, to: destination, at: departure)
        }
        if let offer {
            guard offer.hasConsistentTerms, offer.origin == origin, offer.destination == destination, offer.isOpen(at: departure),
                  latestDeparture <= offer.acceptUntil else {
                throw CommandRejection(.offerUnavailable, "The freight posting closes before this departure window.")
            }
        }
        guard maximumSpend >= 0, (0...ship.fuelCapacity).contains(fuelReserve),
              (minimumSpotProceeds ?? 0) >= 0, purchases.count <= catalog.commodities.count,
              Set(purchases.map(\.item)).count == purchases.count else {
            throw CommandRejection(.invalidQuantity, "Check the spending cap, reserve and cargo limits.")
        }
        for buy in purchases { try buy.check(at: origin, for: ship, catalog: catalog) }
    }
}

extension OrderRun {
    func check(in state: GameState, catalog: GameCatalog) throws {
        guard let vessel = state.player.boardedShip, vessel.id == ship, state.passage == nil,
              issued >= .zero, issued <= state.currentTime else {
            throw CommandRejection(.unknownShip, "The captain must be aboard the assigned ship.")
        }
        switch instruction {
        case .purchase(let order):
            try order.buy.check(at: order.station, for: vessel, catalog: catalog)
            guard index == 0, journey == nil, !state.isTravelling, order.station == state.player.currentStation,
                  order.maximumSpend > 0, order.through > issued, order.through >= state.currentTime,
                  order.through <= issued.addingDays(TradeInstruction.maximumBuyDays) else {
                throw CommandRejection(.invalidState, "Set a local spending limit and an expiry within one year.")
            }
        case .route(let legs):
            let end = issued.addingDays(TradeInstruction.maximumRouteDays)
            guard (1...TradeInstruction.maximumLegs).contains(legs.count), let leg, state.currentTime <= end else {
                throw CommandRejection(.invalidState, "Approve one to three flights at a time.")
            }
            for (i, step) in legs.enumerated() {
                try step.check(for: vessel, catalog: catalog)
                guard step.departure >= issued, step.latestDeparture <= end,
                      i == 0 || (legs[i - 1].destination == step.origin && legs[i - 1].departure < step.departure) else {
                    throw CommandRejection(.deadlineMissed, "Check the order of your ports and departure dates.")
                }
            }
            if let journey {
                guard let flight = state.activeJourney, flight.id == journey, flight.ship == ship,
                      flight.origin == leg.origin, flight.destination == leg.destination,
                      flight.burnProfile == leg.burn, flight.departedAt == leg.departure,
                      flight.manifest.contract == leg.offer, flight.manifest.passengers?.booking == leg.cabin,
                      flight.projectedArrivalFuel >= leg.fuelReserve,
                      flight.departedAt <= state.currentTime, state.currentTime < flight.arrivesAt,
                      flight.arrivesAt <= end else {
                    throw CommandRejection(.invalidState, "The approved leg does not match the flight in progress.")
                }
            } else {
                let atOrigin = !state.isTravelling && state.player.currentStation == leg.origin
                let backInTime = state.beltFlight.map { $0.hub == leg.origin && $0.arrival <= leg.departure } ?? false
                guard atOrigin || backInTime, state.currentTime <= leg.departure else {
                    throw CommandRejection(.staleQuote, "That departure has passed. Review the route from your current port.")
                }
            }
        }
    }
}

public extension GameState {
    /// Validate even on a same-second reload or a paused save, when no
    /// simulation command would otherwise run.
    func checkOrders(catalog: GameCatalog) throws {
        try orders.active?.check(in: self, catalog: catalog)
        if let revision = orders.revision {
            guard isPaused, orders.active == nil, !isTravelling, revision.journey == nil else {
                throw CommandRejection(.invalidState, "The stopped order does not belong to this berth.")
            }
            try revision.check(in: self, catalog: catalog)
        }
        guard orders.watches.count <= CaptainOrders.maximumWatches,
              Set(orders.watches.map(\.id)).count == orders.watches.count,
              orders.watches.allSatisfy({ $0.isValid(in: catalog) }),
              orders.entries.count <= CaptainOrders.historyLimit,
              orders.readThrough <= (orders.latest?.id ?? 0),
              orders.readThrough >= 0,
              orders.entries.allSatisfy({ $0.date >= .zero && $0.date <= currentTime &&
                  $0.id > 0 && $0.id < Int.max - 1_000 && $0.credits != Int.min }),
              zip(orders.entries, orders.entries.dropFirst()).allSatisfy({ $0.id > $1.id && $0.date >= $1.date }) else {
            throw CommandRejection(.invalidState, "The captain’s orders or market watches are inconsistent.")
        }
    }
}
