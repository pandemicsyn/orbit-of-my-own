import Foundation
import GameCore
import GamePersistence
import Observation

protocol GameSaveRepository: Sendable {
    func load() throws -> SaveLoadResult
    func archiveRejectedSave() throws
    func save(_ envelope: SaveEnvelope) throws
}

extension JSONSaveRepository: GameSaveRepository {}

struct SystemUnixWallClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 {
        Int64(Date().timeIntervalSince1970.rounded(.down))
    }
}

enum StorePersistenceNotice: Equatable, Sendable {
    case offlineProgress(gameSeconds: Int64, wasCapped: Bool, recap: String? = nil)
    case resumeFailed(String)
    case recoveredFromLoadFailure(String)
    case unavailableCaptain(String)
    case saveFailed(String)

    var message: String {
        switch self {
        case .offlineProgress(let seconds, let wasCapped, let recap):
            let days = seconds / CoreLoopCommandHandler.gameDaySeconds
            let elapsed = days > 0 ? "\(days) game day\(days == 1 ? "" : "s")" : "less than one game day"
            let limit = wasCapped ? " (offline limit)" : ""
            return "While away · \(elapsed)\(limit)." + (recap.map { " " + $0 } ?? "")
        case .recoveredFromLoadFailure(let detail):
            return "The saved voyage could not be loaded. Your original file will be backed up before a new career is saved. \(detail)"
        case .unavailableCaptain(let detail):
            return "Couldn’t open the last captain. Choose another in Captains or sign a new license. Existing saves are untouched. \(detail)"
        case .resumeFailed(let detail):
            return "Could not advance the voyage while away. Resuming from the last checkpoint. \(detail)"
        case .saveFailed(let detail):
            return "Progress is still live in memory, but the save file could not be updated. \(detail)"
        }
    }
}

/// The only owner of the selected writable slot and its recovery policy.
/// Nothing is written to the library while a captain is an unsigned draft.
@MainActor @Observable
final class CareerCheckpoints {
    private var repository: (any GameSaveRepository)?
    private(set) var needsRecoveryCopy = false
    var notice: StorePersistenceNotice?
    let clock: any UnixWallClock
    let reconciler: OfflineReconciler
    @ObservationIgnored var suspendedAt: Int64?
    @ObservationIgnored var registerCaptain: ((SaveEnvelope) throws -> JSONSaveRepository)?

    init(repository: (any GameSaveRepository)?, clock: any UnixWallClock, rate: Int64?) {
        self.clock = clock
        self.repository = repository
        reconciler = OfflineReconciler(clock: clock, gameSecondsPerRealSecond: rate)
    }

    var hasFile: Bool { repository != nil }

    func envelope(_ state: GameState, _ catalog: GameCatalog) -> SaveEnvelope {
        SaveEnvelope(savedAtUnixSeconds: suspendedAt ?? clock.nowUnixSeconds(), state: state, catalog: catalog)
    }

    func attach(_ slot: JSONSaveRepository?) {
        registerCaptain = nil
        repository = slot
        needsRecoveryCopy = false
    }

    func sign(_ state: GameState, _ catalog: GameCatalog) throws -> Bool {
        guard let registerCaptain else { return false }
        attach(try registerCaptain(envelope(state, catalog)))
        notice = nil
        return true
    }

    func restore(_ reconcile: (SaveEnvelope) throws -> Void) {
        guard let repository else { return }
        do {
            if case .loaded(let envelope) = try repository.load() { try reconcile(envelope) }
        } catch {
            needsRecoveryCopy = true
            notice = .recoveredFromLoadFailure(error.localizedDescription)
        }
    }

    @discardableResult
    func persist(_ envelope: SaveEnvelope) -> Bool {
        guard let repository else { return false }
        do {
            if needsRecoveryCopy {
                try repository.archiveRejectedSave()
                needsRecoveryCopy = false
            }
            try repository.save(envelope)
            switch notice {
            case .recoveredFromLoadFailure, .saveFailed: notice = nil
            default: break
            }
            return true
        } catch {
            notice = .saveFailed(error.localizedDescription)
            return false
        }
    }
}
