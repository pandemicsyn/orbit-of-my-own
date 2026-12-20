import Foundation

/// One approved limit that today's projection would trip, at a named stop.
/// A review only reads state. It never buys, sells, signs or moves time.
public struct RouteConflict: Equatable, Sendable {
    public enum Limit: Equatable, Sendable {
        /// Cargo and pump together cost more than the leg's cap.
        case spendCap(required: Int, approved: Int)
        /// The last unit of a purchase is priced above its ceiling.
        case unitCeiling(CommodityID, quoted: Int, approved: Int)
        /// Expected arrival bids for the spare cargo fall short of the floor.
        case saleFloor(expected: Int, approved: Int)
        /// The approved backup would also miss its own limits.
        case backup(String)
        /// The leg cannot be quoted at all: fuel, hold, cash, job or timing.
        case unavailable(String)
    }

    /// What the approved response does when the limit trips.
    public enum Outcome: Equatable, Sendable {
        case stops
        case waits(days: Int)
        case usesBackup
    }

    /// Index within the reviewed legs.
    public let leg: Int
    /// The port where the order would stop or wait.
    public let port: StationID
    public let limit: Limit
    public let outcome: Outcome

    /// A conservative leg that would stop. Approving it would be misleading.
    public var blocking: Bool { outcome == .stops }

    /// The smallest edit that clears the conflict without touching the
    /// leg's load, destination, burn, timing or other limits. Nil when the
    /// captain has to choose something else.
    public func fix(_ step: inout ScheduledLeg) -> Bool {
        switch limit {
        case .spendCap(let required, _):
            step.maximumSpend = required
        case .unitCeiling(let item, let quoted, _):
            guard let index = step.purchases.firstIndex(where: { $0.item == item }) else { return false }
            step.purchases[index].unitCeiling = quoted
        case .saleFloor(let expected, _):
            guard step.minimumSpotProceeds != nil else { return false }
            step.minimumSpotProceeds = max(0, expected)
        case .backup, .unavailable:
            return false
        }
        return true
    }

    public var canFix: Bool {
        switch limit {
        case .spendCap, .unitCeiling, .saleFloor: true
        case .backup, .unavailable: false
        }
    }
}

/// Every leg projected in order from one state, with each conflict named
/// before approval. Later legs start from the projected arrival before.
public struct RouteReview: Sendable {
    public let legs: [ScheduledLeg]
    /// Nil from the first leg that could not be quoted.
    public let projections: [LegProjection?]
    public let conflicts: [RouteConflict]
    let start: ReviewStart?

    init(legs: [ScheduledLeg], projections: [LegProjection?], conflicts: [RouteConflict], start: ReviewStart? = nil) {
        self.legs = legs
        self.projections = projections
        self.conflicts = conflicts
        self.start = start
    }

    public var blocking: [RouteConflict] { conflicts.filter(\.blocking) }
    public var approvable: Bool { !legs.isEmpty && blocking.isEmpty && projections.allSatisfy { $0 != nil } }
    public var net: Int { Int(clamping: projections.reduce(Int128(0)) { $0 + Int128($1?.net ?? 0) }) }

    public func conflicts(on leg: Int) -> [RouteConflict] { conflicts.filter { $0.leg == leg } }

    /// Apply one fix to a copy of the legs. Caps, ceilings and floors do not
    /// change the projection, so the other legs keep their quotes.
    public func fixing(_ conflict: RouteConflict) -> [ScheduledLeg] {
        var result = legs
        guard result.indices.contains(conflict.leg) else { return result }
        _ = conflict.fix(&result[conflict.leg])
        return result
    }
}

public extension ScheduledLeg {
    /// How long a flexible leg may hold its departure for better terms:
    /// its approved days, cut short by its own latest departure. Zero
    /// means a tripped limit stops the leg at once.
    var departureWait: Int64 {
        guard case .flexible(let days) = response else { return 0 }
        let end = min(departure.addingDays(days), latestDeparture)
        return max(0, end.elapsedSeconds - departure.elapsedSeconds)
    }
}

public extension GameTransferPlanner {
    /// Project every leg in order and name each limit it would trip.
    /// `reusing` skips the orbital and market work when only caps,
    /// ceilings, floors or the wait length changed since that review.
    func review(_ legs: [ScheduledLeg], from state: GameState, catalog: GameCatalog,
                reusing earlier: RouteReview? = nil) -> RouteReview {
        let cached = earlier.flatMap { old in
            old.start == ReviewStart(state) && old.legs.count == legs.count &&
                zip(old.legs, legs).allSatisfy { $0.quotesLike($1) } ? old.projections : nil
        }
        var conflicts: [RouteConflict] = []
        var projections: [LegProjection?] = []
        var start: GameState? = state
        for (index, leg) in legs.enumerated() {
            guard let from = start else {
                projections.append(nil)
                continue
            }
            do {
                let quote: LegProjection
                if let known = cached?[index], let ship = from.player.boardedShip {
                    try leg.check(for: ship, catalog: catalog)
                    quote = known
                } else {
                    quote = try project(leg, from: from, catalog: catalog)
                }
                projections.append(quote)
                conflicts += backupConflicts(leg, index: index, from: from, catalog: catalog)
                conflicts += limitConflicts(leg, index: index, quote: quote, from: from, catalog: catalog)
                start = quote.arrival
            } catch {
                let issue = (error as? CommandRejection) ?? .arithmetic
                projections.append(nil)
                conflicts.append(RouteConflict(leg: index, port: leg.origin, limit: .unavailable(issue.message), outcome: .stops))
                start = nil
            }
        }
        return RouteReview(legs: legs, projections: projections, conflicts: conflicts, start: ReviewStart(state))
    }

    /// Approval rejects an adaptive leg that cannot load or quote its
    /// backup. Say so before the captain presses Approve.
    private func backupConflicts(_ leg: ScheduledLeg, index: Int, from state: GameState,
                                 catalog: GameCatalog) -> [RouteConflict] {
        guard let other = leg.alternative else { return [] }
        let message: String
        if state.player.boardedShip?.cargo.isEmpty != true {
            message = "Adaptive departures need an empty hold before loading. Choose another response."
        } else {
            do {
                _ = try project(other, from: state, catalog: catalog)
                return []
            } catch {
                message = "Backup · " + ((error as? CommandRejection)?.message ?? "Cannot quote the backup load.")
            }
        }
        return [RouteConflict(leg: index, port: leg.origin, limit: .backup(message), outcome: .stops)]
    }

    private func limitConflicts(_ leg: ScheduledLeg, index: Int, quote: LegProjection, from state: GameState,
                                catalog: GameCatalog) -> [RouteConflict] {
        var limits: [RouteConflict.Limit] = []
        if quote.spend > leg.maximumSpend {
            limits.append(.spendCap(required: quote.spend, approved: leg.maximumSpend))
        }
        for buy in leg.purchases {
            if let order = quote.purchases.first(where: { $0.commodity == buy.item }), order.lastUnitPrice > buy.unitCeiling {
                limits.append(.unitCeiling(buy.item, quoted: order.lastUnitPrice, approved: buy.unitCeiling))
            }
        }
        // The launch checks the expected bids against the floor before it
        // spends anything, so a short floor holds the ship at its origin.
        if let floor = leg.minimumSpotProceeds, quote.spotProceeds < floor {
            limits.append(.saleFloor(expected: quote.spotProceeds, approved: floor))
        }
        guard !limits.isEmpty else { return [] }
        var result: [RouteConflict] = []
        let outcome: RouteConflict.Outcome
        switch leg.response {
        case nil: outcome = .stops
        case .flexible:
            let wait = leg.departureWait
            let day = CoreLoopCommandHandler.gameDaySeconds
            outcome = wait > 0 ? .waits(days: Int((wait + day - 1) / day)) : .stops
        case .adaptive:
            if let issue = backupIssue(leg, from: state, catalog: catalog) {
                result.append(RouteConflict(leg: index, port: leg.origin, limit: .backup(issue), outcome: .stops))
                outcome = .stops
            } else {
                outcome = .usesBackup
            }
        }
        return result + limits.map { RouteConflict(leg: index, port: leg.origin, limit: $0, outcome: outcome) }
    }

    private func backupIssue(_ leg: ScheduledLeg, from state: GameState, catalog: GameCatalog) -> String? {
        guard case .adaptive(let load) = leg.response, let other = leg.alternative else { return "No backup load." }
        guard let quote = try? project(other, from: state, catalog: catalog) else { return "The backup cannot be quoted." }
        if quote.spend > leg.maximumSpend { return "The backup exceeds the spending cap." }
        if (quote.purchases.first?.lastUnitPrice ?? 0) > load.purchase.unitCeiling { return "The backup is above its unit ceiling." }
        if quote.net < load.minimumNet || quote.spotProceeds < load.minimumProceeds {
            return "The backup is below its minimum net or sale."
        }
        return nil
    }
}

/// Enough of the starting state to know whether cached projections still
/// apply: the berth, clock, wallet, tank and hold.
struct ReviewStart: Equatable, Sendable {
    let time: GameTime
    let port: StationID?
    let credits: Int
    let ship: ShipState?

    init(_ state: GameState) {
        time = state.currentTime
        port = state.player.currentStation
        credits = state.player.credits
        ship = state.player.boardedShip
    }
}

private extension ScheduledLeg {
    /// Same flight, load and sale choice. Limits and wait length differ.
    func quotesLike(_ other: ScheduledLeg) -> Bool {
        func plain(_ leg: ScheduledLeg) -> ScheduledLeg {
            var leg = leg
            leg.maximumSpend = 0
            for index in leg.purchases.indices { leg.purchases[index].unitCeiling = 1 }
            leg.minimumSpotProceeds = leg.minimumSpotProceeds.map { _ in 0 }
            if case .flexible = leg.response { leg.response = .flexible(days: 1) }
            if case .adaptive(var load) = leg.response {
                load.purchase.unitCeiling = 1
                load.minimumNet = 0
                load.minimumProceeds = 0
                leg.response = .adaptive(load)
            }
            return leg
        }
        return plain(self) == plain(other)
    }
}

/// A difference between the stopped instruction and what the captain is
/// asked to approve again. Every one is shown before fresh authorization.
public struct RouteChange: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case departureMoved(from: GameTime, to: GameTime)
        /// The same posting was revised. Payout at its due date.
        case termsChanged(from: Int, to: Int)
        /// The job is gone or its customer closed. The leg cannot fly as approved.
        case jobWithdrawn(String)
        /// The job is still posted, but this departure is past its signing
        /// cutoff or the approved latest departure for the deadline.
        case jobLapsed(String)
        /// The passengers can no longer board this departure.
        case cabinUnavailable
        /// Goods already in the hold when the route resumes. Never sold
        /// unless a remaining leg has an approved sale floor.
        case cargoAboard([CommodityID: Int])
    }

    public let leg: Int
    public let kind: Kind

    /// A job the captain can release to keep the rest of the leg.
    public var releasesJob: Bool {
        switch kind {
        case .jobWithdrawn, .jobLapsed: true
        default: false
        }
    }

    /// Release a commitment that can no longer be honored, keeping the
    /// rest of the leg so the route still reaches its later ports. Goods
    /// bought only for a withdrawn job are no longer purchased.
    public func repair(_ step: inout ScheduledLeg) -> Bool {
        switch kind {
        case .jobWithdrawn, .jobLapsed:
            guard let offer = step.offer else { return false }
            step.offer = nil
            step.purchases.removeAll { $0.item == offer.commodity }
        case .cabinUnavailable:
            guard step.cabin != nil else { return false }
            step.cabin = nil
        case .departureMoved, .termsChanged, .cargoAboard:
            return false
        }
        step.latestDeparture = step.departure
        if case .flexible(let days) = step.response { step.latestDeparture = step.departure.addingDays(days) }
        return true
    }
}

/// The unflown remainder of a stopped route, requoted from this berth with
/// the captain's approved limits and responses unchanged. Completed legs
/// are never repeated. Nothing runs until the captain approves `legs`.
public struct RouteRecovery: Sendable {
    public let completed: Int
    public let total: Int
    public let legs: [ScheduledLeg]
    public let changes: [RouteChange]
    public let review: RouteReview
    public var instruction: TradeInstruction { .route(legs) }
}

public extension GameTransferPlanner {
    func recovery(from state: GameState, catalog: GameCatalog) -> RouteRecovery? {
        guard let run = state.orders.revision, case .route(let approved) = run.instruction, run.journey == nil,
              approved.indices.contains(run.index), !state.isTravelling,
              state.player.currentStation == approved[run.index].origin else { return nil }
        return recovery(of: Array(approved[run.index...]), completed: run.index, total: approved.count,
                        from: state, catalog: catalog)
    }

    /// Requote `remaining` in order. A departure that has passed moves to
    /// the earliest possible time and is flagged. Caps, ceilings, floors,
    /// reserves and responses are carried over as approved.
    func recovery(of remaining: [ScheduledLeg], completed: Int, total: Int,
                  from state: GameState, catalog: GameCatalog) -> RouteRecovery {
        var legs = remaining
        var changes: [RouteChange] = []
        if let ship = state.player.boardedShip, !ship.cargo.isEmpty {
            changes.append(RouteChange(leg: 0, kind: .cargoAboard(ship.cargo)))
        }
        var start: GameState? = state
        for index in legs.indices {
            var leg = legs[index]
            if let from = start {
                let earliest = from.currentTime
                if leg.departure < earliest {
                    let shift = earliest.elapsedSeconds - leg.departure.elapsedSeconds
                    let moved = earliest
                    changes.append(RouteChange(leg: index, kind: .departureMoved(from: leg.departure, to: moved)))
                    leg.departure = moved
                    if leg.offer == nil && leg.cabin == nil {
                        // Keep any approved flexible window the same length.
                        leg.latestDeparture = GameTime(elapsedSeconds: leg.latestDeparture.elapsedSeconds + shift)
                    }
                }
                if index == 0 { leg = refreshTerms(leg, index: index, in: from, changes: &changes, catalog: catalog) }
            }
            if leg.latestDeparture < leg.departure, leg.offer == nil, leg.cabin == nil { leg.latestDeparture = leg.departure }
            legs[index] = leg
            guard let from = start else { continue }
            do {
                start = try project(leg, from: from, catalog: catalog).arrival
            } catch {
                start = nil
                // A later port's board is only known from published news.
                // Offer the same release when its posting is not there.
                let issue = (error as? CommandRejection)?.reason
                if let offer = leg.offer, !changes.contains(where: { $0.leg == index && $0.releasesJob }) {
                    if issue == .offerUnavailable {
                        changes.append(RouteChange(leg: index, kind: .jobWithdrawn(offer.lane.name)))
                    } else if issue == .deadlineMissed {
                        changes.append(RouteChange(leg: index, kind: .jobLapsed(offer.lane.name)))
                    }
                }
            }
        }
        return RouteRecovery(completed: completed, total: total, legs: legs, changes: changes,
                             review: review(legs, from: state, catalog: catalog))
    }

    /// Only the leg departing from this berth can see the live board and
    /// cabin roster. Later postings are checked again before each departure.
    private func refreshTerms(_ leg: ScheduledLeg, index: Int, in state: GameState,
                              changes: inout [RouteChange], catalog: GameCatalog) -> ScheduledLeg {
        var leg = leg
        if let old = leg.offer {
            let current = state.board.uniqueOffer(old.id)
            if state.closedCustomer(for: old.lane, catalog: catalog) != nil ||
                state.settlementWithdrawal(old.lane, catalog: catalog) != nil {
                changes.append(RouteChange(leg: index, kind: .jobWithdrawn(old.lane.name)))
            } else if let current, current.matches(old) {
                if !current.isOpen(at: leg.departure) || leg.departure > leg.latestDeparture {
                    changes.append(RouteChange(leg: index, kind: .jobLapsed(old.lane.name)))
                }
            } else if let current, current.origin == old.origin, current.destination == old.destination,
                      current.commodity == old.commodity, current.quantity == old.quantity,
                      current.isOpen(at: leg.departure) {
                changes.append(RouteChange(leg: index, kind: .termsChanged(from: old.payout(at: old.dueAt),
                                                                             to: current.payout(at: current.dueAt))))
                leg.offer = current
                // Never extend the approved cutoff. A later posting cutoff
                // is a new term for the captain to choose in the planner.
                leg.latestDeparture = min(leg.latestDeparture, current.acceptUntil)
            } else {
                changes.append(RouteChange(leg: index, kind: .jobWithdrawn(old.lane.name)))
            }
        }
        if let cabin = leg.cabin {
            let roster = (try? state.checkPassengerOffer(cabin, catalog: catalog)) != nil
            if !roster || leg.departure > cabin.closesAt || !cabin.parties.allSatisfy({ $0.canBoard(at: leg.departure) }) {
                changes.append(RouteChange(leg: index, kind: .cabinUnavailable))
            }
        }
        return leg
    }
}
