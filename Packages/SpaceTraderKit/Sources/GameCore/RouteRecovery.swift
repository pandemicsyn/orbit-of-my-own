import Foundation

/// A difference between the stopped instruction and what the captain is
/// asked to approve again. Every one is shown before fresh authorization.
public struct RouteChange: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The approved departure has passed. The proposal leaves as soon as
        /// the ship can, inside the old window only if one is left.
        case departureMoved(from: GameTime, to: GameTime)
        /// The proposed departure is after the approved latest departure.
        /// Old consent never stretches. Only `repair` sets a new window,
        /// ending at `reopen`: the leg's own wait, the job's last on-time
        /// departure and the cabin's boarding cutoff, whichever is first.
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
        /// The captain released this job and the purchase made only for it.
        case jobReleased(String)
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
        case rerouted(from: StationID, to: StationID)
        /// The captain dropped this leg and every one after it.
        case legsDropped(Int)
        /// Goods in the hold when the route resumes. Sold only where a
        /// remaining leg has an approved sale floor, never bought again.
        case cargoAboard([CommodityID: Int])
    }

    public let leg: Int
    public let kind: Kind

    public init(leg: Int, kind: Kind) {
        self.leg = leg
        self.kind = kind
    }

    /// The leg cannot fly as proposed until the captain repairs this.
    public var needsAction: Bool {
        switch kind {
        case .windowPassed, .jobWithdrawn, .jobLapsed, .jobBlocked, .cabinUnavailable: true
        default: false
        }
    }

    /// A job the captain can release to keep the rest of the leg. Revised
    /// terms may be declined the same way.
    public var releasesJob: Bool {
        switch kind {
        case .jobWithdrawn, .jobLapsed, .jobBlocked, .termsChanged: true
        default: false
        }
    }

    /// The smallest edit that settles this change on its own leg. Never
    /// raises a limit and never widens a window except on `.windowPassed`,
    /// which is the captain's explicit choice of a new one. Pass the leg as
    /// approved so goods aboard are only counted once.
    public func repair(_ step: inout ScheduledLeg, approved: ScheduledLeg? = nil) -> Bool {
        switch kind {
        case .jobWithdrawn, .jobLapsed, .jobBlocked, .termsChanged:
            guard let offer = step.offer else { return false }
            step.offer = nil
            step.purchases.removeAll { $0.item == offer.commodity }
        case .cabinUnavailable:
            guard step.cabin != nil else { return false }
            step.cabin = nil
        case .windowPassed(_, let reopen):
            var end = reopen
            if let offer = step.offer { end = min(end, offer.acceptUntil) }
            if let cabin = step.cabin { end = min(end, cabin.closesAt) }
            guard end >= step.departure, end != step.latestDeparture else { return false }
            step.latestDeparture = end
        case .cargoAboard(let goods):
            // Carry what is aboard instead of buying the same goods again.
            // A job still gets its full quantity: buy only what the hold
            // lacks. Spot goods aboard count toward the approved volume, so
            // repeating the repair changes nothing.
            var changed = false
            for index in step.purchases.indices.reversed() {
                let item = step.purchases[index].item, wanted = step.purchases[index].quantity
                let held = goods[item, default: 0]
                guard held > 0 else { continue }
                let volume = approved?.purchases.first { $0.item == item }?.quantity ?? wanted
                let needed = step.offer?.commodity == item ? step.offer?.quantity ?? volume : volume
                let buy = min(wanted, max(0, needed - held))
                guard buy < wanted else { continue }
                changed = true
                if buy == 0 { step.purchases.remove(at: index) } else { step.purchases[index].quantity = buy }
            }
            return changed
        default:
            return false
        }
        return true
    }

    public var canRepair: Bool {
        switch kind {
        case .jobWithdrawn, .jobLapsed, .jobBlocked, .termsChanged, .cabinUnavailable, .windowPassed, .cargoAboard: true
        default: false
        }
    }
}

/// The unflown remainder of a stopped route, requoted from this berth.
/// `approved` is what the captain last authorized. `legs` is the proposal,
/// with any edits the captain has made since, and `changes` lists every
/// difference and every live problem. Completed legs are never repeated.
/// Nothing runs until the captain approves `legs` as a new instruction.
public struct RouteRecovery: Sendable {
    public let completed: Int
    public let total: Int
    public let approved: [ScheduledLeg]
    public let legs: [ScheduledLeg]
    public let changes: [RouteChange]
    public let review: RouteReview
    public var instruction: TradeInstruction { .route(legs) }

    /// Problems that block a fresh approval until repaired.
    public var unresolved: [RouteChange] { changes.filter(\.needsAction) }
    public var approvable: Bool { !legs.isEmpty && unresolved.isEmpty && review.approvable }
    public func changes(on leg: Int) -> [RouteChange] { changes.filter { $0.leg == leg } }
}

public extension GameTransferPlanner {
    /// The held legs of the stopped route at this berth. Pass `editing` to
    /// keep the captain's unapproved edits while the state changes.
    func recovery(from state: GameState, catalog: GameCatalog, editing: [ScheduledLeg]? = nil) -> RouteRecovery? {
        guard let run = state.orders.revision, case .route(let approved) = run.instruction, run.journey == nil,
              state.orders.active == nil, approved.indices.contains(run.index), !state.isTravelling,
              state.player.currentStation == approved[run.index].origin else { return nil }
        return recovery(of: Array(approved[run.index...]), editing: editing, completed: run.index,
                        total: approved.count, from: state, catalog: catalog)
    }

    /// Requote the proposal in order from this state. A departure that has
    /// passed moves to the earliest time the ship can leave. Caps, ceilings,
    /// floors, reserves, responses and windows stay as approved or edited.
    func recovery(of approved: [ScheduledLeg], editing: [ScheduledLeg]? = nil, completed: Int, total: Int,
                  from state: GameState, catalog: GameCatalog) -> RouteRecovery {
        var legs = editing.map { Array($0.prefix(approved.count)) } ?? approved
        if legs.isEmpty, let first = approved.first { legs = [first] }
        var live: [RouteChange] = []
        if let ship = state.player.boardedShip, !ship.cargo.isEmpty {
            live.append(RouteChange(leg: 0, kind: .cargoAboard(ship.cargo)))
        }
        var projections: [LegProjection?] = []
        var start: GameState? = state
        for index in legs.indices {
            var leg = legs[index]
            var issues: [RouteChange.Kind] = []
            if let from = start {
                if leg.departure < from.currentTime { leg.departure = from.currentTime }
                leg = refreshTerms(leg, live: index == 0, in: from, issues: &issues, catalog: catalog)
                if leg.departure > leg.latestDeparture, !issues.contains(where: Self.endsLeg) {
                    issues.append(reopening(leg, from: from, catalog: catalog))
                }
            }
            legs[index] = leg
            if let from = start {
                do {
                    let quote = try project(leg, from: from, catalog: catalog)
                    projections.append(quote)
                    start = quote.arrival
                } catch {
                    projections.append(nil)
                    start = nil
                    // A later port's board is only known from published
                    // news. Offer a release whenever the booking is the block.
                    let passed = issues.contains { if case .windowPassed = $0 { true } else { false } }
                    if !passed, !issues.contains(where: Self.endsLeg),
                       let issue = blocker(leg, error: error, from: from, catalog: catalog) {
                        issues.append(issue)
                    }
                }
            } else {
                projections.append(nil)
            }
            live += issues.map { RouteChange(leg: index, kind: $0) }
        }
        let differences = Self.differences(approved, legs, projections: projections)
        let changes = (live + differences).enumerated().sorted {
            ($0.element.leg, $0.offset) < ($1.element.leg, $1.offset)
        }.map(\.element)
        let seeded = RouteReview(legs: legs, projections: projections, conflicts: [], start: state, catalog: catalog)
        return RouteRecovery(completed: completed, total: total, approved: approved, legs: legs, changes: changes,
                             review: review(legs, from: state, catalog: catalog, reusing: seeded))
    }

    /// Apply one repair, then rerun the whole recovery so later departures,
    /// windows, quotes and bookings follow from the edited leg.
    func repairing(_ change: RouteChange, in recovery: RouteRecovery, from state: GameState,
                   catalog: GameCatalog) -> RouteRecovery? {
        var legs = recovery.legs
        let approved = recovery.approved.indices.contains(change.leg) ? recovery.approved[change.leg] : nil
        guard legs.indices.contains(change.leg), change.repair(&legs[change.leg], approved: approved) else { return nil }
        return revising(recovery, legs: legs, from: state, catalog: catalog)
    }

    /// Requote the captain's edited proposal, or the same proposal after
    /// the state changed. A shorter list drops the trailing legs.
    func revising(_ recovery: RouteRecovery, legs: [ScheduledLeg], from state: GameState,
                  catalog: GameCatalog) -> RouteRecovery {
        self.recovery(of: recovery.approved, editing: legs, completed: recovery.completed,
                      total: recovery.total, from: state, catalog: catalog)
    }

    private static func endsLeg(_ kind: RouteChange.Kind) -> Bool {
        switch kind {
        case .jobWithdrawn, .jobLapsed, .jobBlocked, .cabinUnavailable: true
        default: false
        }
    }

    /// A passed window can only reopen as far as the leg's own wait, the
    /// job's last departure that still delivers on time and the cabin's
    /// boarding cutoff. When none is left, the booking itself has lapsed.
    private func reopening(_ leg: ScheduledLeg, from state: GameState, catalog: GameCatalog) -> RouteChange.Kind {
        var end = leg.departure
        if case .flexible(let days) = leg.response { end = end.addingDays(days) }
        if let offer = leg.offer {
            guard let last = (try? latestDeparture(for: leg, from: state, catalog: catalog)) ?? nil,
                  last >= leg.departure else { return .jobLapsed(offer.lane.name) }
            end = min(end, last, offer.acceptUntil)
        }
        if let cabin = leg.cabin {
            guard cabin.closesAt >= leg.departure else { return .cabinUnavailable }
            end = min(end, cabin.closesAt)
        }
        return .windowPassed(latest: leg.latestDeparture, reopen: end)
    }

    /// When a leg with a booking cannot be quoted, find out whether the
    /// booking is what blocks it, so it can be released explicitly.
    private func blocker(_ leg: ScheduledLeg, error: Error, from state: GameState,
                         catalog: GameCatalog) -> RouteChange.Kind? {
        let issue = (error as? CommandRejection) ?? .arithmetic
        if let offer = leg.offer {
            switch issue.reason {
            case .offerUnavailable: return .jobWithdrawn(offer.lane.name)
            case .deadlineMissed: return .jobLapsed(offer.lane.name)
            default:
                var bare = leg
                guard RouteChange(leg: 0, kind: .jobWithdrawn(offer.lane.name)).repair(&bare),
                      (try? project(bare, from: state, catalog: catalog)) != nil else { return nil }
                return .jobBlocked(offer.lane.name, reason: issue.message)
            }
        }
        if leg.cabin != nil {
            var bare = leg
            bare.cabin = nil
            if (try? project(bare, from: state, catalog: catalog)) != nil { return .cabinUnavailable }
        }
        return nil
    }

    /// Only the leg departing from this berth can see the live board and
    /// cabin roster. Later postings are checked against the catalog now and
    /// against the board again before each departure.
    private func refreshTerms(_ leg: ScheduledLeg, live: Bool, in state: GameState,
                              issues: inout [RouteChange.Kind], catalog: GameCatalog) -> ScheduledLeg {
        var leg = leg
        if let old = leg.offer {
            var current: FreightOffer?
            if state.closedCustomer(for: old.lane, catalog: catalog) != nil ||
                state.settlementWithdrawal(old.lane, catalog: catalog) != nil {
                current = nil
            } else if live {
                current = state.board.uniqueOffer(old.id)
                if let posted = current, !posted.hasCurrentTerms(in: catalog) { current = nil }
            } else {
                current = old.hasCurrentTerms(in: catalog) ? old : state.revisedOffer(old, catalog: catalog)
            }
            if let current, current.origin == old.origin, current.destination == old.destination,
               current.commodity == old.commodity, current.quantity == old.quantity {
                if !current.matches(old) {
                    leg.offer = current
                    // Never extend the approved cutoff with a revised posting.
                    leg.latestDeparture = min(leg.latestDeparture, current.acceptUntil)
                }
                if !current.isOpen(at: leg.departure) { issues.append(.jobLapsed(old.lane.name)) }
            } else {
                issues.append(.jobWithdrawn(old.lane.name))
            }
        }
        if live, let cabin = leg.cabin {
            let roster = (try? state.checkPassengerOffer(cabin, catalog: catalog)) != nil
            if !roster || leg.departure > cabin.closesAt || !cabin.parties.allSatisfy({ $0.canBoard(at: leg.departure) }) {
                issues.append(.cabinUnavailable)
            }
        }
        return leg
    }

    /// Every way the proposal differs from what was approved, leg by leg.
    private static func differences(_ approved: [ScheduledLeg], _ legs: [ScheduledLeg],
                                    projections: [LegProjection?]) -> [RouteChange] {
        var result: [RouteChange] = []
        for (index, pair) in zip(approved, legs).enumerated() {
            let (was, now) = pair
            var kinds: [RouteChange.Kind] = []
            if was.destination != now.destination { kinds.append(.rerouted(from: was.destination, to: now.destination)) }
            if was.departure != now.departure { kinds.append(.departureMoved(from: was.departure, to: now.departure)) }
            if was.latestDeparture != now.latestDeparture {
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
                let before = was.purchases.first { $0.item == item }?.quantity ?? 0
                let after = now.purchases.first { $0.item == item }?.quantity ?? 0
                if before != after { kinds.append(.purchaseChanged(item, from: before, to: after)) }
            }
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

extension GameState {
    /// The same posting under the catalog's current terms, as a reload
    /// rebuilds an unsigned board listing. Nil when the lane is gone.
    func revisedOffer(_ old: FreightOffer, catalog: GameCatalog) -> FreightOffer? {
        guard old.eventID == nil, let lane = old.definition(in: catalog), !withdrawn(lane, catalog: catalog) else { return nil }
        let rates = old.commission == nil ? catalog.registry.map { premiums(for: lane, registry: $0) } ?? [] : []
        return FreightOffer(lane: lane, time: old.postedAt, commission: old.commission, premiums: rates)
    }
}
