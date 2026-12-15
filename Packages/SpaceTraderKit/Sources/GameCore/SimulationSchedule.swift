import Foundation

/// Derived from the signed itinerary. A renderer needs the end of this leg,
/// a sleeping clock needs its next wake-up, and catch-up may have permission
/// to run through several legs. These instants can all differ.
public struct SimulationSchedule: Equatable, Sendable {
    public let now: GameTime
    public let paused: Bool
    public let accelerated: Bool
    public let displayLimit: GameTime?
    public let nextBoundary: GameTime?
    public let decision: GameTime?
    public var baseRate: Int64 { accelerated ? CoreLoopCommandHandler.gameDaySeconds : 1 }

    fileprivate init(_ state: GameState) {
        now = state.currentTime
        paused = state.isPaused
        let orders = state.orders.active
        accelerated = state.isTravelling || orders != nil
        decision = orders == nil ? state.bookedArrival : nil
        displayLimit = state.bookedArrival ?? orders?.nextCheck
        if let shift = state.beltFlight {
            switch shift.phase(at: now) {
            case .outbound: nextBoundary = shift.handoff
            case .loading: nextBoundary = shift.loaded
            case .returning: nextBoundary = shift.arrival
            }
        } else if let leg = state.passage?.leg {
            nextBoundary = now < leg.departure ? leg.departure : leg.arrival
        } else if let flight = state.activeJourney {
            nextBoundary = flight.arrivesAt
        } else if case .purchase(let order) = orders?.instruction {
            let day = CoreLoopCommandHandler.gameDaySeconds
            let midnight = GameTime(elapsedSeconds: now.elapsedSeconds - now.elapsedSeconds % day).addingDays(1)
            nextBoundary = min(midnight, order.through)
        } else {
            nextBoundary = orders?.nextCheck
        }
    }

    /// Apply a wall-time budget in integer seconds without overflowing or
    /// spending the remainder beyond an unapproved landing. Explicit game
    /// commands can still request a later absolute date.
    public func target(realSeconds: Int64, rate: Int64? = nil, limit: Int64 = .max)
        -> (time: GameTime, capped: Bool) {
        guard !paused, realSeconds > 0 else { return (now, false) }
        let budget = Int128(realSeconds) * Int128(max(0, rate ?? baseRate))
        let remaining = decision.map { max(0, Int128($0.elapsedSeconds) - Int128(now.elapsedSeconds)) }
        let authorized = min(budget, remaining ?? budget, Int128(Int64.max))
        let seconds = min(authorized, Int128(max(0, limit)))
        return (GameTime(elapsedSeconds: Int64(clamping: Int128(now.elapsedSeconds) + seconds)), seconds < authorized)
    }
}

public extension GameState {
    var schedule: SimulationSchedule { SimulationSchedule(self) }
}
