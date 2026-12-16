import Foundation
import GameCore
import Observation

enum GameClockSpeed: Int64, CaseIterable, Sendable {
    case x1 = 1
    case x4 = 4
    case x10 = 10
    case x100 = 100

    var label: String { "×\(rawValue)" }
}

/// An immutable mapping from monotonic uptime to game time. SpriteKit and
/// SwiftUI can sample the same instant without advancing the simulation.
struct OrbitalClock: Equatable, Sendable {
    var seconds: Double
    var rate: Double = 0
    var limit: Double? = nil
    var anchor: TimeInterval = ProcessInfo.processInfo.systemUptime

    func value(at uptime: TimeInterval) -> Double {
        let projected = seconds + max(0, uptime - anchor) * rate
        return min(projected, limit ?? .infinity)
    }

    var current: Double { value(at: ProcessInfo.processInfo.systemUptime) }
}

/// Owns only presentation time, wake-ups and per-window holds. The caller
/// advances the authoritative game and returns its actual schedule, which can
/// stop early if a limit fails or a flight arrives.
@MainActor @Observable
final class GameTimeline {
    var foreground = false
    var speed: GameClockSpeed = .x1
    var reviews: Set<UUID> = []
    @ObservationIgnored var windows: Set<UUID> = []
    private(set) var map = OrbitalClock(seconds: 0)
    @ObservationIgnored private var wake: Task<Void, Never>?
    let uptime: () -> TimeInterval
    let rateOverride: Int64?

    init(uptime: @escaping () -> TimeInterval, rateOverride: Int64?) {
        self.uptime = uptime
        self.rateOverride = rateOverride.map { max(0, $0) }
    }

    deinit { wake?.cancel() }

    func running(_ schedule: SimulationSchedule) -> Bool {
        foreground && !schedule.paused && reviews.isEmpty
    }

    func rate(for schedule: SimulationSchedule) -> Int64 {
        Int64(clamping: Int128(rateOverride ?? schedule.baseRate) * Int128(speed.rawValue))
    }

    /// Commit whole seconds. Preserve sub-second time when the rate changes.
    /// The map stops drawing at the current intercept, even if the orders
    /// desk has already authorized later legs.
    func synchronize(at now: TimeInterval, schedule: SimulationSchedule,
                     advance: (GameTime) -> SimulationSchedule?) -> Double {
        guard running(schedule) else { return 0 }
        let sample = schedule.decision == nil
            ? map.seconds + max(0, now - map.anchor) * map.rate : map.value(at: now)
        let whole = sample >= Double(Int64.max) ? Int64.max : Int64(sample)
        guard whole > schedule.now.elapsedSeconds else { return sample - Double(whole) }
        guard let final = advance(GameTime(elapsedSeconds: whole)), !final.paused else { return 0 }
        if schedule.accelerated && !final.accelerated && map.rate > 0 {
            let seconds = max(0, (sample - Double(final.now.elapsedSeconds)) / map.rate)
            let idle = Int64(min(seconds, Double(365 * CoreLoopCommandHandler.gameDaySeconds)))
            if idle > 0 {
                let target = Int64(clamping: Int128(final.now.elapsedSeconds) + Int128(idle))
                _ = advance(GameTime(elapsedSeconds: target))
            }
            return seconds - floor(seconds)
        }
        return sample - Double(whole)
    }

    func reset(at now: TimeInterval, fraction: Double, schedule: SimulationSchedule,
               tick: @escaping @MainActor (TimeInterval) -> Void) {
        wake?.cancel()
        wake = nil
        let rate = running(schedule) ? Double(rate(for: schedule)) : 0
        let seconds = Double(schedule.now.elapsedSeconds) + fraction
        let limit = schedule.displayLimit.map { Double($0.elapsedSeconds) }
        map = OrbitalClock(seconds: seconds, rate: rate, limit: limit, anchor: now)
        guard rate > 0 else { return }
        let next = schedule.nextBoundary.map { Double($0.elapsedSeconds) }
        let delay = min(1, next.map { max(0.001, ($0 - seconds) / rate) } ?? 1)
        wake = Task { @MainActor [uptime] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            tick(uptime())
        }
    }
}
