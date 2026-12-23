import Foundation
import OrbitalMechanics

// The projection of an itinerary as desks, approval and hand flight read
// it. Never serialized. `authorizationIssue(forFirst:)` is the shared check
// of flagged stops and signed work: for approving a prefix of stops as
// orders, flying the first stop by hand, and rechecking approved legs before
// a launch. Callers add their own: a hand flight also needs the first stop's
// limits to hold and its departure to be due.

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
