import Foundation
import GameCore

/// The only wall-clock seam used by persistence. Platform code may bridge this
/// to `Date`; deterministic tests and previews inject a fixed implementation.
public protocol UnixWallClock: Sendable {
    func nowUnixSeconds() -> Int64
}

public enum OfflineReconciliationError: Error, Equatable, Sendable {
    case invalidConfiguration
    case commandRejected(CommandRejection)
}

extension OfflineReconciliationError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration:
            "Offline pacing and the offline advance limit must not be negative."
        case .commandRejected(let rejection):
            "Offline simulation advance was rejected: \(rejection.message)"
        }
    }
}

/// The reconciled state and enough accounting for an offline-progress summary.
/// Saving `envelope` checkpoints both the advanced state and wall-clock instant.
public struct OfflineReconciliationSummary: Equatable, Sendable {
    public var elapsedRealSeconds: Int64
    public var advancedGameSeconds: Int64
    public var wasCapped: Bool
    public var events: [GameEvent]
    public var envelope: SaveEnvelope

    public var state: GameState { envelope.state }

    public init(
        elapsedRealSeconds: Int64,
        advancedGameSeconds: Int64,
        wasCapped: Bool,
        events: [GameEvent],
        envelope: SaveEnvelope
    ) {
        self.elapsedRealSeconds = elapsedRealSeconds
        self.advancedGameSeconds = advancedGameSeconds
        self.wasCapped = wasCapped
        self.events = events
        self.envelope = envelope
    }
}

/// Converts elapsed wall time into one authoritative GameCore command.
///
/// Arithmetic saturates before the authored cap is applied, and the GameState
/// is never edited directly. A rejected transition throws while leaving the
/// caller's original envelope available as the recovery point.
public struct OfflineReconciler: Sendable {
    public static let prototypeGameSecondsPerRealSecond: Int64 = 86_400
    public static let defaultMaxOfflineGameSeconds: Int64 = 365 * 86_400
    // More than a complete itinerary through the current network. Bound the
    // number of simulated midnights even if a checkpoint has a corrupt ETA.
    private static let travelSafetyLimit: Int64 = 50 * 365 * 86_400

    public let clock: any UnixWallClock
    public let gameSecondsPerRealSecond: Int64
    public let maxOfflineGameSeconds: Int64?

    public init(
        clock: any UnixWallClock,
        gameSecondsPerRealSecond: Int64 = OfflineReconciler.prototypeGameSecondsPerRealSecond,
        maxOfflineGameSeconds: Int64? = nil
    ) {
        self.clock = clock
        self.gameSecondsPerRealSecond = gameSecondsPerRealSecond
        self.maxOfflineGameSeconds = maxOfflineGameSeconds
    }

    public func reconcile(
        _ loadedEnvelope: SaveEnvelope,
        catalog: GameCatalog,
        commandHandler: any GameCommandHandling
    ) throws -> OfflineReconciliationSummary {
        guard gameSecondsPerRealSecond >= 0, (maxOfflineGameSeconds ?? 0) >= 0 else {
            throw OfflineReconciliationError.invalidConfiguration
        }

        var saved = loadedEnvelope.state
        do {
            guard loadedEnvelope.schemaVersion == SaveEnvelope.currentSchemaVersion else {
                throw CommandRejection(reason: .invalidState, message: "This career uses a different save format.")
            }
            guard Set(saved.markets.keys) == Set(catalog.stations.keys) else {
                throw CommandRejection(reason: .invalidState, message: "This career uses a different station network.")
            }
            try saved.checkCaptain(catalog: catalog)
            try saved.checkWire(catalog: catalog)
            try saved.checkOrders(catalog: catalog)
            try saved.restoreFreight(catalog: catalog)
        }
        catch let error as CommandRejection { throw OfflineReconciliationError.commandRejected(error) }

        let wallNow = clock.nowUnixSeconds()
        let elapsedRealSeconds = Self.saturatingPositiveDifference(
            later: wallNow,
            earlier: loadedEnvelope.savedAtUnixSeconds
        )
        let checkpointUnixSeconds = max(wallNow, loadedEnvelope.savedAtUnixSeconds)

        let (scaledElapsed, multiplicationOverflowed) =
            elapsedRealSeconds.multipliedReportingOverflow(by: gameSecondsPerRealSecond)
        let uncappedGameSeconds = multiplicationOverflowed ? Int64.max : scaledElapsed
        // An approved run owns its intermediate stops. The command stops at
        // the last authorized action or first failure, even across a reload.
        let currentGameSeconds = saved.currentTime.elapsedSeconds
        let scheduled = saved.orders.active != nil
        let arrival = saved.captain == nil || scheduled ? nil : saved.bookedArrival
        let remaining = arrival.map {
            Self.saturatingPositiveDifference(later: $0.elapsedSeconds, earlier: currentGameSeconds)
        }
        if remaining == 0 {
            throw OfflineReconciliationError.commandRejected(
                CommandRejection(reason: .invalidState, message: "The booked arrival must still be in the future.")
            )
        }
        let limit = maxOfflineGameSeconds ?? (arrival == nil && !scheduled ? Self.defaultMaxOfflineGameSeconds : Self.travelSafetyLimit)
        let untilDecision = saved.isPaused ? 0 : min(uncappedGameSeconds, remaining ?? Int64.max)
        let requestedGameSeconds = min(untilDecision, limit)
        let wasCapped = untilDecision > limit

        let targetGameSeconds = Self.saturatingAdd(
            currentGameSeconds,
            requestedGameSeconds
        )
        let actualRequestedGameSeconds = Self.saturatingPositiveDifference(
            later: targetGameSeconds,
            earlier: currentGameSeconds
        )

        guard actualRequestedGameSeconds > 0 else {
            // Advancing time normally validates the captain and booked leg.
            // An immediate reload skips the command, but still needs that check.
            do { try saved.checkLocations(catalog: catalog) }
            catch let error as CommandRejection { throw OfflineReconciliationError.commandRejected(error) }
            return OfflineReconciliationSummary(
                elapsedRealSeconds: elapsedRealSeconds,
                advancedGameSeconds: 0,
                wasCapped: wasCapped,
                events: [],
                envelope: SaveEnvelope(
                    savedAtUnixSeconds: checkpointUnixSeconds,
                    state: saved
                )
            )
        }

        let transition = commandHandler.transition(
            for: .advanceTime(to: GameTime(elapsedSeconds: targetGameSeconds)),
            from: saved,
            catalog: catalog
        )

        guard case .accepted = transition.result else {
            if case .rejected(let rejection) = transition.result {
                throw OfflineReconciliationError.commandRejected(rejection)
            }

            // `CommandResult` is currently exhaustive, but retaining an
            // explicit fallback keeps this boundary recoverable if it grows.
            throw OfflineReconciliationError.invalidConfiguration
        }

        return OfflineReconciliationSummary(
            elapsedRealSeconds: elapsedRealSeconds,
            advancedGameSeconds: Self.saturatingPositiveDifference(
                later: transition.state.currentTime.elapsedSeconds, earlier: currentGameSeconds
            ),
            wasCapped: wasCapped && !transition.state.isPaused,
            events: transition.events,
            envelope: SaveEnvelope(
                savedAtUnixSeconds: checkpointUnixSeconds,
                state: transition.state
            )
        )
    }

    private static func saturatingPositiveDifference(later: Int64, earlier: Int64) -> Int64 {
        guard later > earlier else { return 0 }
        let (difference, overflowed) = later.subtractingReportingOverflow(earlier)
        return overflowed ? Int64.max : difference
    }

    private static func saturatingAdd(_ lhs: Int64, _ nonnegativeRHS: Int64) -> Int64 {
        let (sum, overflowed) = lhs.addingReportingOverflow(nonnegativeRHS)
        return overflowed ? Int64.max : sum
    }
}
