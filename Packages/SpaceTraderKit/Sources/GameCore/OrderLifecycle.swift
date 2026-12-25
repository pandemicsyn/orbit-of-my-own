import Foundation

/// Where approved orders stand. Each phase carries only the facts that
/// matter there, and only the transitions below move between phases.
///
/// Which phases an instruction may reach:
/// - a limit buy is `ready` while it watches the market, `review` once held;
/// - standing orders are `ready`, `seekingLoad` or `flying`, never held;
/// - a route leg is `ready`, `holdingDeparture`, `flying` or `holdingSale`;
///   a stopped route is held in `review` with no authority at all.
public enum OrderPhase: Equatable, Sendable {
    /// Docked before this leg or run. A route leg leaves at its approved
    /// departure, a standing run looks for a load now, a limit buy waits on
    /// the market.
    case ready
    /// A route leg's approved flexible wait: the departure is retried at
    /// `next`. Nothing is bought, signed or boarded until it leaves.
    case holdingDeparture(next: GameTime)
    /// Standing orders found no eligible load at `since` and look again at
    /// `next`, within the approved wait.
    case seekingLoad(since: GameTime, next: GameTime)
    /// Underway on this leg's flight. The arrival settles exactly once.
    case flying(JourneyID, departure: OrderDeparture)
    /// A route leg landed and settled. Its approved sale is retried at
    /// `next`; `retried` is the departure retry the leg flew on, if any.
    case holdingSale(next: GameTime, retried: GameTime?)
    /// Stopped and held for the captain's review: a docked route or an
    /// expired or refused limit buy. A held route may be requoted and
    /// approved again or set aside; nothing held spends or moves.
    case review(OrderReview)
}

/// How a flying leg left its berth.
public enum OrderDeparture: Equatable, Sendable {
    /// On its approved departure.
    case scheduled
    /// On a retry within the leg's approved flexible wait.
    case retried(GameTime)
    /// With the leg's approved alternate load.
    case alternate
}

/// Why and when a route or limit buy stopped. Older saves may lack the reason, the time
/// and the landing; readers fall back to the order log.
public struct OrderReview: Equatable, Sendable {
    /// As the order log first said it, so it outlives the rolling history.
    public let reason: String?
    public let stoppedAt: GameTime?
    /// The flight that landed and settled before an authorized sale fell
    /// short. Only a held later leg records it.
    public let afterLanding: JourneyID?
    /// The departure retry the leg was waiting on when it stopped.
    public let retried: GameTime?

    public init(reason: String?, stoppedAt: GameTime?, afterLanding: JourneyID? = nil, retried: GameTime? = nil) {
        self.reason = reason
        self.stoppedAt = stoppedAt
        self.afterLanding = afterLanding
        self.retried = retried
    }
}

public struct OrderRun: Equatable, Sendable {
    public let ship: ShipID
    public let issued: GameTime
    public let instruction: TradeInstruction
    /// The route leg, or standing run, the phase belongs to.
    public private(set) var index: Int
    public private(set) var phase: OrderPhase
    /// Signed work that had already closed in the second these orders were
    /// approved. Its outcome is known to the captain and never stops them.
    public internal(set) var closedAtIssue: [ConsignmentID]?
    /// The legs are the approved start of the hull's reviewed itinerary.
    /// Its later stops are a continuation orders never fly; each launch
    /// rechecks that signed work still reaches its buyer on it.
    private let startsPlan: Bool

    init(ship: ShipID, issued: GameTime, instruction: TradeInstruction,
         followsPlan: Bool = false, closedAtIssue: [ConsignmentID]? = nil) {
        self.ship = ship
        self.issued = issued
        self.instruction = instruction
        index = 0
        phase = .ready
        self.closedAtIssue = closedAtIssue
        startsPlan = followsPlan
    }

    public var original: ScheduledLeg? {
        guard case .route(let legs) = instruction, legs.indices.contains(index) else { return nil }
        return legs[index]
    }

    /// The leg as it flies now: the approved alternate once diverted, or the
    /// approved leg on its retried departure.
    public var leg: ScheduledLeg? {
        guard var leg = original else { return nil }
        if usedAlternate == true { return leg.alternative }
        if let retryDeparture { leg.departure = retryDeparture }
        return leg
    }

    /// The next instant the scheduler must look at these orders.
    public var nextCheck: GameTime? {
        switch (instruction, phase) {
        case (_, .flying): nil
        case (.purchase(let limit), _): limit.through
        case (.standing, .seekingLoad(_, let next)): next
        case (.standing, _): issued
        case (.route, .holdingSale(let next, _)): next
        case (.route, _): leg?.departure
        }
    }

    public var isHeldForReview: Bool {
        if case .review = phase { return true }
        return false
    }
}

// MARK: - Beta 23 readings

/// Each reads the phase as the flag of the same name used to: the order
/// desk, menu bar and reports read these, never write them.
public extension OrderRun {
    var followsPlan: Bool? { startsPlan ? true : nil }

    var journey: JourneyID? {
        if case .flying(let id, _) = phase { return id }
        return nil
    }

    /// A standing order's first fruitless look for a load.
    var waitingSince: GameTime? {
        if case .seekingLoad(let since, _) = phase { return since }
        return nil
    }

    /// The next standing look for a load, or the departure a route leg
    /// waits on, flew on, or was held at after an approved retry.
    var retryDeparture: GameTime? {
        switch phase {
        case .holdingDeparture(let next), .seekingLoad(_, let next): next
        case .flying(_, .retried(let date)): date
        case .holdingSale(_, let retried): retried
        case .review(let review): review.retried
        case .ready, .flying: nil
        }
    }

    var usedAlternate: Bool? {
        if case .flying(_, .alternate) = phase { return true }
        return nil
    }

    var retrySale: GameTime? {
        if case .holdingSale(let next, _) = phase { return next }
        return nil
    }

    var heldAfterLanding: JourneyID? { review?.afterLanding }
    var stopReason: String? { review?.reason }
    var stoppedAt: GameTime? { review?.stoppedAt }

    var review: OrderReview? {
        if case .review(let review) = phase { return review }
        return nil
    }
}

// MARK: - Transitions

extension OrderRun {
    private func illegal(_ action: String) -> CommandRejection {
        CommandRejection(.invalidState, "These orders cannot \(action) from where they stand.")
    }

    private var isRoute: Bool {
        if case .route = instruction { return true }
        return false
    }

    /// The leg or run left its berth on `journey`. Only a ready leg with an
    /// approved alternate may leave on it; a retried leg keeps its retry.
    mutating func depart(on journey: JourneyID, alternate: Bool = false) throws {
        switch (instruction, phase) {
        case (.route, .ready):
            guard !alternate || original?.alternative != nil else { throw illegal("divert") }
            phase = .flying(journey, departure: alternate ? .alternate : .scheduled)
        case (.route, .holdingDeparture(let next)) where !alternate:
            phase = .flying(journey, departure: .retried(next))
        case (.standing, .ready) where !alternate, (.standing, .seekingLoad) where !alternate:
            phase = .flying(journey, departure: .scheduled)
        default:
            throw illegal("depart")
        }
    }

    /// An approved flexible wait holds a route leg's departure until `next`.
    mutating func holdDeparture(until next: GameTime) throws {
        switch (instruction, phase) {
        case (.route, .ready), (.route, .holdingDeparture):
            guard case .flexible = original?.response else { throw illegal("wait") }
            phase = .holdingDeparture(next: next)
        default:
            throw illegal("wait for departure terms")
        }
    }

    /// Standing orders keep looking for a load, from the first miss.
    mutating func seekLoad(since: GameTime, next: GameTime) throws {
        switch (instruction, phase) {
        case (.standing, .ready):
            phase = .seekingLoad(since: since, next: next)
        case (.standing, .seekingLoad(let first, _)) where first == since:
            phase = .seekingLoad(since: first, next: next)
        default:
            throw illegal("wait for a load")
        }
    }

    /// A landed leg's approved sale waits for a buyer until `next`. The
    /// landing has settled; the wait never settles it again.
    mutating func holdSale(until next: GameTime) throws {
        guard case .flexible = original?.response else { throw illegal("wait for a buyer") }
        switch (instruction, phase) {
        case (.route, .flying(_, .scheduled)):
            phase = .holdingSale(next: next, retried: nil)
        case (.route, .flying(_, .retried(let date))):
            phase = .holdingSale(next: next, retried: date)
        case (.route, .holdingSale(_, let retried)):
            phase = .holdingSale(next: next, retried: retried)
        default:
            throw illegal("wait for a buyer")
        }
    }

    /// The leg or run landed and settled: the next one is ready.
    mutating func advance() throws {
        switch (instruction, phase) {
        case (.route, .flying), (.route, .holdingSale), (.standing, .flying):
            index += 1
            phase = .ready
        default:
            throw illegal("move to the next leg")
        }
    }

    /// A copy held for review with no authority, or nil when these orders
    /// are never held from here: standing orders, or a leg in flight or
    /// landed with its sale pending.
    func heldForReview(_ reason: String, at date: GameTime, afterLanding: JourneyID? = nil) -> OrderRun? {
        let retried: GameTime?
        switch (instruction, phase) {
        case (.route, .ready): retried = nil
        case (.route, .holdingDeparture(let next)) where afterLanding == nil: retried = next
        case (.purchase, .ready) where afterLanding == nil: retried = nil
        default: return nil
        }
        guard afterLanding == nil || index > 0 else { return nil }
        var held = self
        held.phase = .review(OrderReview(reason: String(reason.prefix(Self.maximumReason)), stoppedAt: date,
                                         afterLanding: afterLanding, retried: retried))
        return held
    }

    static let maximumReason = 2_000

    /// Whether `phase` is one this instruction can reach, held or running.
    func checkPhase(held: Bool) throws {
        let fits: Bool
        switch (instruction, phase) {
        case (_, .review(let review)):
            fits = held && (review.reason.map { $0.count <= Self.maximumReason } ?? true)
                && (review.afterLanding == nil || (isRoute && index > 0 && review.retried == nil))
                && (isRoute || review.retried == nil)
                && standing == nil
        case (.purchase, .ready): fits = !held
        case (.standing, .ready), (.standing, .seekingLoad), (.standing, .flying(_, .scheduled)): fits = !held
        case (.route, .ready), (.route, .holdingDeparture), (.route, .flying), (.route, .holdingSale): fits = !held
        default: fits = false
        }
        guard fits, index >= 0, startsPlan == false || isRoute else {
            throw CommandRejection(.invalidState, held ? "Only a stopped route or buy is held for review."
                                                       : "The orders are in a state they cannot reach.")
        }
    }

    /// A held order from a save that predates `review`: it stopped docked,
    /// before or while waiting on a departure. Anything else is refused.
    func promotedToReview() throws -> OrderRun {
        switch (instruction, phase) {
        case (_, .review):
            return self
        case (.route, .ready), (.purchase, .ready):
            var held = self
            held.phase = .review(OrderReview(reason: nil, stoppedAt: nil))
            return held
        case (.route, .holdingDeparture(let next)):
            var held = self
            held.phase = .review(OrderReview(reason: nil, stoppedAt: nil, retried: next))
            return held
        default:
            throw CommandRejection(.invalidState, "The held order is still running.")
        }
    }
}

// MARK: - Saves

/// The beta 23 fields, one optional per fact, as saves have always stored
/// them. Each phase writes exactly one combination of them.
struct SavedOrderFields: Equatable {
    var journey: JourneyID?
    var waitingSince: GameTime?
    var retryDeparture: GameTime?
    var usedAlternate: Bool?
    var retrySale: GameTime?
    var heldAfterLanding: JourneyID?
    var stopReason: String?
    var stoppedAt: GameTime?
}

extension OrderPhase {
    var savedFields: SavedOrderFields {
        var fields = SavedOrderFields()
        switch self {
        case .ready: break
        case .holdingDeparture(let next): fields.retryDeparture = next
        case .seekingLoad(let since, let next): fields.waitingSince = since; fields.retryDeparture = next
        case .flying(let id, let departure):
            fields.journey = id
            switch departure {
            case .scheduled: break
            case .retried(let date): fields.retryDeparture = date
            case .alternate: fields.usedAlternate = true
            }
        case .holdingSale(let next, let retried): fields.retrySale = next; fields.retryDeparture = retried
        case .review(let review):
            fields.heldAfterLanding = review.afterLanding
            fields.stopReason = review.reason
            fields.stoppedAt = review.stoppedAt
            fields.retryDeparture = review.retried
        }
        return fields
    }

    /// The one phase these fields describe for `instruction`, or nil when no
    /// transition could have saved them together. Never guesses which field
    /// to believe.
    init?(saved f: SavedOrderFields, for instruction: TradeInstruction) {
        let route: Bool, standing: Bool
        switch instruction {
        case .route: (route, standing) = (true, false)
        case .standing: (route, standing) = (false, true)
        case .purchase: (route, standing) = (false, false)
        }
        guard f.usedAlternate != false else { return nil }
        if f.heldAfterLanding != nil || f.stopReason != nil || f.stoppedAt != nil {
            guard !standing, f.journey == nil, f.waitingSince == nil, f.usedAlternate == nil, f.retrySale == nil,
                  route || (f.retryDeparture == nil && f.heldAfterLanding == nil),
                  f.heldAfterLanding == nil || f.retryDeparture == nil else { return nil }
            self = .review(OrderReview(reason: f.stopReason, stoppedAt: f.stoppedAt,
                                       afterLanding: f.heldAfterLanding, retried: f.retryDeparture))
        } else if let next = f.retrySale {
            guard route, f.journey == nil, f.waitingSince == nil, f.usedAlternate == nil else { return nil }
            self = .holdingSale(next: next, retried: f.retryDeparture)
        } else if let id = f.journey {
            guard f.waitingSince == nil, route || standing else { return nil }
            if f.usedAlternate == true {
                guard route, f.retryDeparture == nil else { return nil }
                self = .flying(id, departure: .alternate)
            } else if let date = f.retryDeparture {
                guard route else { return nil }
                self = .flying(id, departure: .retried(date))
            } else {
                self = .flying(id, departure: .scheduled)
            }
        } else if f.usedAlternate != nil {
            return nil
        } else if let since = f.waitingSince {
            guard standing, let next = f.retryDeparture else { return nil }
            self = .seekingLoad(since: since, next: next)
        } else if let next = f.retryDeparture {
            guard route else { return nil }
            self = .holdingDeparture(next: next)
        } else {
            self = .ready
        }
    }
}

/// Saved in the beta 23 shape, so either build reads the other's saves,
/// except a running standing line with beta 25 terms, which older builds
/// refuse (below).
/// Decoding maps the fields onto exactly one phase and refuses
/// combinations no transition produces, rather than repairing them.
///
/// A run held before saves recorded a reason carries no review fields, so
/// on its own it decodes as ready or holding its departure. Only its place
/// as `CaptainOrders.revision` marks it held; any other container that
/// stores held runs must promote them the same way.
///
/// A standing line with any beta 25 term (a circuit, combined loads,
/// weighing the next leg or a repositioning budget) is saved under
/// `extendedInstruction` instead of the required `instruction`. A build
/// that predates those terms then refuses the save rather than dropping
/// them and flying a broader or narrower line than the captain approved.
/// Every other order keeps its exact beta 24 shape. Exactly one of the two
/// keys is present, and each holds only its own kind of instruction.
extension OrderRun: Codable {
    private enum CodingKeys: String, CodingKey {
        case ship, issued, instruction, extendedInstruction, index, journey, waitingSince, retryDeparture, usedAlternate,
             retrySale, closedAtIssue, followsPlan, heldAfterLanding, stopReason, stoppedAt
    }

    /// Whether `instruction` holds a term an older build would drop.
    static func isExtended(_ instruction: TradeInstruction) -> Bool {
        guard case .standing(let terms) = instruction else { return false }
        return terms.circuitStops != nil || terms.combinesLoads || terms.weighsNextLeg || terms.repositionBudget != nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ship = try c.decode(ShipID.self, forKey: .ship)
        issued = try c.decode(GameTime.self, forKey: .issued)
        let key: CodingKeys = c.contains(.extendedInstruction) ? .extendedInstruction : .instruction
        guard !(c.contains(.instruction) && c.contains(.extendedInstruction)) else {
            throw DecodingError.dataCorruptedError(forKey: .extendedInstruction, in: c,
                                                   debugDescription: "Orders saved with both an instruction and an extended instruction.")
        }
        instruction = try c.decode(TradeInstruction.self, forKey: key)
        guard Self.isExtended(instruction) == (key == .extendedInstruction) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: c,
                                                   debugDescription: "Beta 25 standing terms must be saved as an extended instruction, and only they.")
        }
        index = try c.decode(Int.self, forKey: .index)
        closedAtIssue = try c.decodeIfPresent([ConsignmentID].self, forKey: .closedAtIssue)
        let plan = try c.decodeIfPresent(Bool.self, forKey: .followsPlan)
        guard plan != false else {
            throw DecodingError.dataCorruptedError(forKey: .followsPlan, in: c, debugDescription: "Unexpected itinerary flag.")
        }
        startsPlan = plan == true
        let fields = SavedOrderFields(
            journey: try c.decodeIfPresent(JourneyID.self, forKey: .journey),
            waitingSince: try c.decodeIfPresent(GameTime.self, forKey: .waitingSince),
            retryDeparture: try c.decodeIfPresent(GameTime.self, forKey: .retryDeparture),
            usedAlternate: try c.decodeIfPresent(Bool.self, forKey: .usedAlternate),
            retrySale: try c.decodeIfPresent(GameTime.self, forKey: .retrySale),
            heldAfterLanding: try c.decodeIfPresent(JourneyID.self, forKey: .heldAfterLanding),
            stopReason: try c.decodeIfPresent(String.self, forKey: .stopReason),
            stoppedAt: try c.decodeIfPresent(GameTime.self, forKey: .stoppedAt))
        guard let phase = OrderPhase(saved: fields, for: instruction) else {
            let present = [
                ("journey", fields.journey != nil), ("waitingSince", fields.waitingSince != nil),
                ("retryDeparture", fields.retryDeparture != nil), ("usedAlternate", fields.usedAlternate != nil),
                ("retrySale", fields.retrySale != nil), ("heldAfterLanding", fields.heldAfterLanding != nil),
                ("stopReason", fields.stopReason != nil), ("stoppedAt", fields.stoppedAt != nil),
            ].filter(\.1).map(\.0)
            throw DecodingError.dataCorrupted(.init(
                codingPath: c.codingPath,
                debugDescription: "No order state for this instruction is saved with fields \(present.joined(separator: ", "))."))
        }
        self.phase = phase
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ship, forKey: .ship)
        try c.encode(issued, forKey: .issued)
        try c.encode(instruction, forKey: Self.isExtended(instruction) ? .extendedInstruction : .instruction)
        try c.encode(index, forKey: .index)
        let fields = phase.savedFields
        try c.encodeIfPresent(fields.journey, forKey: .journey)
        try c.encodeIfPresent(fields.waitingSince, forKey: .waitingSince)
        try c.encodeIfPresent(fields.retryDeparture, forKey: .retryDeparture)
        try c.encodeIfPresent(fields.usedAlternate, forKey: .usedAlternate)
        try c.encodeIfPresent(fields.retrySale, forKey: .retrySale)
        try c.encodeIfPresent(closedAtIssue, forKey: .closedAtIssue)
        try c.encodeIfPresent(followsPlan, forKey: .followsPlan)
        try c.encodeIfPresent(fields.heldAfterLanding, forKey: .heldAfterLanding)
        try c.encodeIfPresent(fields.stopReason, forKey: .stopReason)
        try c.encodeIfPresent(fields.stoppedAt, forKey: .stoppedAt)
    }
}
