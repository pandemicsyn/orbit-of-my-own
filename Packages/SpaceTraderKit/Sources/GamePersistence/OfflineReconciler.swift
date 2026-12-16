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
    public var report: SimulationReport
    public var events: [GameEvent] { report.arrivals }
    public var envelope: SaveEnvelope
    public var catalog: GameCatalog

    public var state: GameState { envelope.state }

    public init(
        elapsedRealSeconds: Int64,
        advancedGameSeconds: Int64,
        wasCapped: Bool,
        report: SimulationReport,
        envelope: SaveEnvelope,
        catalog: GameCatalog
    ) {
        self.elapsedRealSeconds = elapsedRealSeconds
        self.advancedGameSeconds = advancedGameSeconds
        self.wasCapped = wasCapped
        self.report = report
        self.envelope = envelope
        self.catalog = catalog
    }
}

/// Spend elapsed time at the authorized rate, then at dock speed if interrupted.
///
/// Arithmetic saturates before the authored cap is applied, and the GameState
/// is never edited directly. A rejected transition throws while leaving the
/// caller's original envelope available as the recovery point.
public struct OfflineReconciler: Sendable {
    /// An idle captain at a berth keeps wall time, including while away.
    /// Only an approved itinerary or flight authorizes the faster clock.
    public static let dockSecondsPerDay = CoreLoopCommandHandler.gameDaySeconds
    public static func rate(for state: GameState) -> Int64 {
        state.schedule.baseRate
    }
    public static let defaultMaxOfflineGameSeconds: Int64 = 365 * 86_400
    // More than a complete itinerary through the current network. Bound the
    // number of simulated midnights even if a checkpoint has a corrupt ETA.
    private static let travelSafetyLimit: Int64 = 50 * 365 * 86_400

    public let clock: any UnixWallClock
    private let rateOverride: Int64?
    public let maxOfflineGameSeconds: Int64?

    public init(
        clock: any UnixWallClock,
        gameSecondsPerRealSecond: Int64? = nil,
        maxOfflineGameSeconds: Int64? = nil
    ) {
        self.clock = clock
        self.rateOverride = gameSecondsPerRealSecond
        self.maxOfflineGameSeconds = maxOfflineGameSeconds
    }

    public func reconcile(
        _ loadedEnvelope: SaveEnvelope,
        catalog base: GameCatalog,
        commandHandler: any GameCommandHandling
    ) throws -> OfflineReconciliationSummary {
        guard (rateOverride ?? 0) >= 0, (maxOfflineGameSeconds ?? 0) >= 0 else {
            throw OfflineReconciliationError.invalidConfiguration
        }

        let saved: GameState
        let catalog: GameCatalog
        do {
            guard loadedEnvelope.schemaVersion == SaveEnvelope.currentSchemaVersion else {
                throw CommandRejection(reason: .invalidState, message: "This career uses a different save format.")
            }
            if let pins = loadedEnvelope.contentPacks {
                catalog = try base.resolving(pins)
            } else {
                catalog = base
            }
            saved = try loadedEnvelope.state.restored(in: catalog)
        } catch let error as ContentError {
            throw OfflineReconciliationError.commandRejected(
                CommandRejection(reason: .invalidState, message: error.localizedDescription)
            )
        } catch let error as CommandRejection {
            throw OfflineReconciliationError.commandRejected(error)
        }

        let wallNow = clock.nowUnixSeconds()
        let gameSecondsPerRealSecond = rateOverride ?? Self.rate(for: saved)
        let elapsedRealSeconds = Self.saturatingPositiveDifference(
            later: wallNow,
            earlier: loadedEnvelope.savedAtUnixSeconds
        )
        let checkpointUnixSeconds = max(wallNow, loadedEnvelope.savedAtUnixSeconds)

        let schedule = saved.schedule
        if let arrival = schedule.decision, arrival <= schedule.now {
            throw OfflineReconciliationError.commandRejected(
                CommandRejection(reason: .invalidState, message: "The booked arrival must still be in the future.")
            )
        }
        let limit = maxOfflineGameSeconds ?? (schedule.accelerated ? Self.travelSafetyLimit : Self.defaultMaxOfflineGameSeconds)
        let (target, wasCapped) = schedule.target(realSeconds: elapsedRealSeconds, rate: gameSecondsPerRealSecond, limit: limit)
        guard target > schedule.now else {
            return OfflineReconciliationSummary(
                elapsedRealSeconds: elapsedRealSeconds,
                advancedGameSeconds: 0,
                wasCapped: wasCapped,
                report: SimulationReport(),
                envelope: SaveEnvelope(
                    savedAtUnixSeconds: checkpointUnixSeconds,
                    state: saved, catalog: catalog
                ),
                catalog: catalog
            )
        }

        let transition = commandHandler.transition(
            for: .advanceTime(to: target),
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

        var final = transition.state
        var arrivals = transition.events
        var capped = wasCapped && !final.isPaused
        if let remainder = schedule.dockRemainder(after: final, elapsed: elapsedRealSeconds, rate: gameSecondsPerRealSecond,
                                                  limit: maxOfflineGameSeconds ?? .max) {
            capped = remainder.capped
            if remainder.target > final.currentTime {
                let idle = commandHandler.transition(for: .advanceTime(to: remainder.target), from: final, catalog: catalog)
                if case .rejected(let issue) = idle.result { throw OfflineReconciliationError.commandRejected(issue) }
                final = idle.state
                arrivals.append(contentsOf: idle.events)
            }
        }
        return OfflineReconciliationSummary(
            elapsedRealSeconds: elapsedRealSeconds,
            advancedGameSeconds: Self.saturatingPositiveDifference(
                later: final.currentTime.elapsedSeconds, earlier: schedule.now.elapsedSeconds
            ),
            wasCapped: capped,
            report: SimulationReport(from: saved, to: final, arrivals: arrivals, catalog: catalog),
            envelope: SaveEnvelope(
                savedAtUnixSeconds: checkpointUnixSeconds,
                state: final, catalog: catalog
            ),
            catalog: catalog
        )
    }

    private static func saturatingPositiveDifference(later: Int64, earlier: Int64) -> Int64 {
        guard later > earlier else { return 0 }
        let (difference, overflowed) = later.subtractingReportingOverflow(earlier)
        return overflowed ? Int64.max : difference
    }
}
