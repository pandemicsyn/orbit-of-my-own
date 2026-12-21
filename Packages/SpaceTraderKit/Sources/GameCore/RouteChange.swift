import Foundation
import OrbitalMechanics

/// A difference between the stopped instruction and what the captain is
/// asked to approve again. Every one is shown before fresh authorization.
/// `StoppedPlan` reads them; the captain repairs the plan's stops in the
/// shared editor, never through these values.
public struct RouteChange: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The approved departure has passed. The proposal leaves as soon as
        /// the ship can, inside the old window only if one is left.
        case departureMoved(from: GameTime, to: GameTime)
        /// The proposed departure is after the approved latest departure.
        /// Old consent never stretches: only a fresh approval sets a new
        /// window, at most to `reopen`.
        case windowPassed(latest: GameTime, reopen: GameTime)
        /// The latest departure differs from the approved one.
        case windowChanged(from: GameTime, to: GameTime)
        /// The same posting was revised: payout, cutoff or deadline.
        case termsChanged(from: FreightOffer, to: FreightOffer)
        /// The job is gone or its customer closed. The leg cannot fly as approved.
        case jobWithdrawn(String)
        /// The job is still known, but it can no longer be signed and
        /// delivered on time from the proposed departure.
        case jobLapsed(String)
        /// The job is posted, but this ship cannot carry it now: hull, hold,
        /// buyer storage or another term the quote rejects.
        case jobBlocked(String, reason: String)
        /// The captain released this job. Its purchases stay as approved
        /// until the captain changes them; see `purchaseKept`.
        case jobReleased(String)
        /// After a job was released, this leg still buys `quantity` of the
        /// job's goods. The hold at approval is not recorded, so `jobUnits`
        /// is an estimate: the job's shortfall from the goods aboard at the
        /// leg's start, and only while the purchase is unchanged and no
        /// larger than the job. Otherwise it is zero: part of the purchase
        /// may be extra trade, and only the captain's own edit changes it.
        case purchaseKept(CommodityID, quantity: Int, jobUnits: Int)
        /// A job the approved leg did not carry.
        case jobAdded(String)
        /// The passengers can no longer board this departure.
        case cabinUnavailable
        /// The captain cleared the approved passengers, or chose others.
        case cabinChanged
        /// A requoted last unit differs from the approved ceiling.
        case buyQuoteMoved(CommodityID, quoted: Int, approved: Int)
        /// The leg buys a different quantity than approved.
        case purchaseChanged(CommodityID, from: Int, to: Int)
        /// A limit or setting the captain authorized differs from approval.
        case capChanged(from: Int, to: Int)
        case ceilingChanged(CommodityID, from: Int?, to: Int?)
        /// Nil keeps spare cargo aboard; a value sells it at that floor.
        case floorChanged(from: Int?, to: Int?)
        case reserveChanged(from: Int, to: Int)
        case burnChanged(from: BurnProfile, to: BurnProfile)
        case responseChanged(from: RouteResponse?, to: RouteResponse?)
        case originChanged(from: StationID, to: StationID)
        case rerouted(from: StationID, to: StationID)
        /// The captain dropped this leg and every one after it.
        case legsDropped(Int)
        /// Stops of the plan's unapproved continuation that could not be
        /// rebuilt after the held legs. Never approved; left off, named.
        case continuationDropped(Int)
        /// Goods in the hold when the route resumes. Sold only where a
        /// remaining leg has an approved sale floor. Approved purchases are
        /// never reduced for them except by an explicit repair of the job's
        /// own goods, because they may have been aboard at approval too.
        case cargoAboard([CommodityID: Int])
    }

    public let leg: Int
    public let kind: Kind

    public init(leg: Int, kind: Kind) {
        self.leg = leg
        self.kind = kind
    }
}

public extension GameTransferPlanner {
    /// Every way the proposal differs from what was approved, leg by leg:
    /// route, timing, bookings, quantities and every authorized limit.
    /// `holds` is each leg's starting cargo where it is known.
    static func differences(_ approved: [ScheduledLeg], _ legs: [ScheduledLeg],
                                    projections: [LegProjection?], holds: [[CommodityID: Int]?]) -> [RouteChange] {
        var result: [RouteChange] = []
        for (index, pair) in zip(approved, legs).enumerated() {
            let (was, now) = pair
            var kinds: [RouteChange.Kind] = []
            if was.origin != now.origin { kinds.append(.originChanged(from: was.origin, to: now.origin)) }
            if was.destination != now.destination { kinds.append(.rerouted(from: was.destination, to: now.destination)) }
            if was.burn != now.burn { kinds.append(.burnChanged(from: was.burn, to: now.burn)) }
            if was.departure != now.departure { kinds.append(.departureMoved(from: was.departure, to: now.departure)) }
            // A window that only follows its departure is named once, as
            // the departure.
            let follows = was.latestDeparture == was.departure && now.latestDeparture == now.departure
            if was.latestDeparture != now.latestDeparture, !follows {
                kinds.append(.windowChanged(from: was.latestDeparture, to: now.latestDeparture))
            }
            switch (was.offer, now.offer) {
            case (let old?, nil): kinds.append(.jobReleased(old.lane.name))
            case (nil, let new?): kinds.append(.jobAdded(new.lane.name))
            case (let old?, let new?) where old.id != new.id:
                kinds += [.jobReleased(old.lane.name), .jobAdded(new.lane.name)]
            case (let old?, let new?) where !new.matches(old): kinds.append(.termsChanged(from: old, to: new))
            default: break
            }
            if was.cabin != now.cabin { kinds.append(.cabinChanged) }
            let items = Set(was.purchases.map(\.item) + now.purchases.map(\.item)).sorted { $0.rawValue < $1.rawValue }
            for item in items {
                let before = was.purchases.first { $0.item == item }, after = now.purchases.first { $0.item == item }
                if before?.quantity != after?.quantity {
                    kinds.append(.purchaseChanged(item, from: before?.quantity ?? 0, to: after?.quantity ?? 0))
                }
                if before?.unitCeiling != after?.unitCeiling, after != nil {
                    kinds.append(.ceilingChanged(item, from: before?.unitCeiling, to: after?.unitCeiling))
                }
            }
            // A released job's goods are still bought. Say so for as long as
            // they are. A cut is only offered while the purchase is exactly
            // as approved and no larger than the job, so extra trade of the
            // same item is never cut and a repaired purchase is not cut
            // again. When the hold is not known yet, none is offered.
            if let old = was.offer, now.offer?.commodity != old.commodity,
               let kept = now.purchases.first(where: { $0.item == old.commodity }) {
                let approved = was.purchases.first { $0.item == old.commodity }?.quantity
                let held = holds.indices.contains(index) ? holds[index]?[old.commodity] : nil
                var share = 0
                if let held, kept.quantity == approved, kept.quantity <= old.quantity {
                    share = min(kept.quantity, max(0, old.quantity - held))
                }
                kinds.append(.purchaseKept(old.commodity, quantity: kept.quantity, jobUnits: share))
            }
            if was.maximumSpend != now.maximumSpend { kinds.append(.capChanged(from: was.maximumSpend, to: now.maximumSpend)) }
            if was.minimumSpotProceeds != now.minimumSpotProceeds {
                kinds.append(.floorChanged(from: was.minimumSpotProceeds, to: now.minimumSpotProceeds))
            }
            if was.fuelReserve != now.fuelReserve { kinds.append(.reserveChanged(from: was.fuelReserve, to: now.fuelReserve)) }
            if was.response != now.response { kinds.append(.responseChanged(from: was.response, to: now.response)) }
            if projections.indices.contains(index), let quote = projections[index] {
                for order in quote.purchases {
                    if let limit = was.purchases.first(where: { $0.item == order.commodity }),
                       order.lastUnitPrice != limit.unitCeiling {
                        kinds.append(.buyQuoteMoved(order.commodity, quoted: order.lastUnitPrice, approved: limit.unitCeiling))
                    }
                }
            }
            result += kinds.map { RouteChange(leg: index, kind: $0) }
        }
        if legs.count < approved.count {
            result.append(RouteChange(leg: legs.count, kind: .legsDropped(approved.count - legs.count)))
        }
        return result
    }
}
