import Foundation
import GameContent
import GameCore
import GamePersistence
import Observation

/// The first license keeps its original file and guide preferences. Only
/// filenames we can construct ourselves can become a live career.
struct CaptainSlot: Hashable, Sendable {
    static let original = CaptainSlot(id: nil)
    private static let prefix = "captain-v\(SaveEnvelope.currentSchemaVersion)"
    let id: UUID?

    init(id: UUID? = UUID()) { self.id = id }

    var filename: String {
        Self.prefix + (id.map { "-" + $0.uuidString } ?? "") + ".json"
    }

    init?(filename: String) {
        if filename == Self.original.filename {
            self = .original
        } else {
            let start = Self.prefix + "-", end = ".json"
            guard filename.hasPrefix(start), filename.hasSuffix(end),
                  let uuid = UUID(uuidString: String(filename.dropFirst(start.count).dropLast(end.count))) else {
                return nil
            }
            self.init(id: uuid)
            guard self.filename == filename else { return nil }
        }
    }
}

/// Listing a captain never starts a simulation, installs content, changes
/// the selected save or consumes an offline receipt.
struct CaptainSummary: Identifiable, Sendable {
    let id: CaptainSlot
    let license: CaptainLicense
    let time: GameTime
    let credits: Int
    let ship: String?
    let location: String
    let paused: Bool
    let hasOrders: Bool
    let savedAt: Int64?
    private let worldSeed: UInt64?

    var isCurrent: Bool { savedAt == nil }

    /// A name and callsign may be reused. A stale dialog must never delete
    /// a different career that has since taken this slot.
    func matches(_ state: GameState) -> Bool {
        state.worldSeed == worldSeed && state.captain?.license == license
    }

    init?(slot: CaptainSlot, state: GameState, savedAt: Int64? = nil) {
        guard let license = state.captain?.license else { return nil }
        id = slot
        self.license = license
        worldSeed = state.worldSeed
        time = state.currentTime
        credits = state.player.credits
        ship = state.player.boardedShip?.displayName
        paused = state.isPaused
        hasOrders = state.orders.active != nil
        self.savedAt = savedAt
        let catalog = GameContent.newCareer.catalog
        if let shift = state.beltFlight {
            location = shift.name
        } else if let destination = state.passage?.ticket.destination {
            location = "Starliner to " + catalog.portName(destination)
        } else if let flight = state.activeJourney {
            location = "En route to " + catalog.portName(flight.destination)
        } else {
            location = state.player.currentStation.map(catalog.portName) ?? "At port"
        }
    }
}

struct CaptainFiles: Sendable {
    let directory: URL
    private static let licenseOffice = "license-office"
    private var selection: URL { directory.appendingPathComponent("selected-captain") }

    func repository(for slot: CaptainSlot) -> JSONSaveRepository {
        JSONSaveRepository(fileURL: directory.appendingPathComponent(slot.filename))
    }

    /// A missing selector is normal before the first switch, including for
    /// players upgrading from a single save. A broken one is never a path.
    func selected() throws -> CaptainSlot? {
        guard try regularFileExists(selection) else { return nil }
        let invalid = ContentError("Captains", "The last selection could not be read.")
        guard let name = try? String(contentsOf: selection, encoding: .utf8) else { throw invalid }
        if name == Self.licenseOffice { return nil }
        guard let slot = CaptainSlot(filename: name) else { throw invalid }
        return slot
    }

    func startup() throws -> (CaptainSlot, SaveEnvelope?) {
        if let slot = try selected() {
            guard let save = try load(slot) else { throw SaveRepositoryError.readFailed }
            return (slot, save)
        }
        // An explicit return to the license office must not open or advance
        // another captain, even if the old single-save file still exists.
        if try regularFileExists(selection) { return (CaptainSlot(), nil) }
        return (.original, try load(.original))
    }

    func load(_ slot: CaptainSlot) throws -> SaveEnvelope? {
        let repository = repository(for: slot)
        guard try regularFileExists(repository.fileURL) else { return nil }
        guard case .loaded(let envelope) = try repository.load() else { throw SaveRepositoryError.readFailed }
        return envelope
    }

    private func regularFileExists(_ url: URL) throws -> Bool {
        do {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw SaveRepositoryError.readFailed }
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return false
        } catch {
            throw SaveRepositoryError.readFailed
        }
    }

    struct Listing: Sendable {
        var captains: [CaptainSummary] = []
        var unavailable = 0
    }

    func list(excluding current: CaptainSlot?) throws -> Listing {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Listing()
        } catch {
            throw SaveRepositoryError.readFailed
        }
        var listing = Listing()
        for name in names {
            guard let slot = CaptainSlot(filename: name), slot != current else { continue }
            guard let envelope = try? load(slot),
                  let summary = CaptainSummary(slot: slot, state: envelope.state, savedAt: envelope.savedAtUnixSeconds) else {
                listing.unavailable += 1
                continue
            }
            listing.captains.append(summary)
        }
        listing.captains.sort {
            if $0.savedAt != $1.savedAt { return ($0.savedAt ?? 0) > ($1.savedAt ?? 0) }
            return $0.id.filename < $1.id.filename
        }
        return listing
    }

    private func select(_ slot: CaptainSlot?) throws {
        do {
            // The marker can be replaced if it is missing or has bad text,
            // but never follow a link or displace a directory.
            _ = try regularFileExists(selection)
            let name = slot?.filename ?? Self.licenseOffice
            try Data(name.utf8).write(to: selection, options: .atomic)
        } catch {
            throw ContentError("Captains", "Couldn’t save the selection. Check available storage and try again.")
        }
    }

    /// No autosave, reconciliation or backup of the career being discarded.
    /// Prepare the launch choice first, then remove exactly one regular file.
    func delete(_ target: CaptainSummary) throws {
        let slot = target.id
        guard let saved = try load(slot), target.matches(saved.state) else {
            throw ContentError("Captains", "This save has changed or is missing. Refresh the list before deleting.")
        }
        // Retire the legacy filename too. A new signature must not
        // reuse it while another window may still refer to that career.
        let implicitOriginal = try !regularFileExists(selection) && slot == .original
        let leave = try selected() == slot || implicitOriginal
        if leave { try select(nil) }
        let url = repository(for: slot).fileURL
        guard unlink(url.path) == 0 else {
            if implicitOriginal {
                _ = unlink(selection.path)
            } else if leave {
                try select(slot)
            }
            throw ContentError("Captains", "Couldn’t delete this save. Check file permissions and try again.")
        }
    }

    /// Sign into a private staging file and publish without replacement.
    /// Even a save that appeared while the draft was open takes precedence.
    func create(_ envelope: SaveEnvelope, in slot: CaptainSlot) throws -> JSONSaveRepository {
        let repository = repository(for: slot)
        let staged = JSONSaveRepository(fileURL: directory.appendingPathComponent(UUID().uuidString))
        try staged.save(envelope)
        do {
            try FileManager.default.moveItem(at: staged.fileURL, to: repository.fileURL)
        } catch {
            try? FileManager.default.removeItem(at: staged.fileURL)
            throw SaveRepositoryError.writeFailed
        }
        do {
            try select(slot)
        } catch {
            // Only the just-created file is ours to roll back.
            try? FileManager.default.removeItem(at: repository.fileURL)
            throw error
        }
        return repository
    }

    func activate(_ slot: CaptainSlot, from saved: SaveEnvelope, checkpoint: SaveEnvelope) throws {
        let repository = repository(for: slot)
        guard try regularFileExists(repository.fileURL) else { throw SaveRepositoryError.readFailed }
        if saved != checkpoint { try repository.save(checkpoint) }
        do {
            try select(slot)
        } catch {
            // Retain the original wall-time anchor and its pending recap
            // when the selection cannot be committed. Both saves are atomic.
            if saved != checkpoint { try repository.save(saved) }
            throw error
        }
    }
}

/// All game windows and the Mac companion follow this one selection. Each
/// career gets a new store, including its own clock, forecasts, prompts and
/// agent session. The old store is retired only after the switch succeeds.
@MainActor @Observable
final class CaptainLibrary {
    let files: CaptainFiles
    private let makeStore: (CaptainSlot) -> GameStore
    private let defaults: UserDefaults?
    private(set) var rosterRevision = 0
    private(set) var store: GameStore
    private(set) var slot: CaptainSlot
    private var previous: (slot: CaptainSlot, callsign: String)?
    var current: CaptainSlot? { store.needsLicense ? nil : slot }
    var returnTo: (slot: CaptainSlot, callsign: String)? { store.needsLicense ? previous : nil }

    init(directory: URL = GameStore.defaultSaveURL().deletingLastPathComponent(),
         defaults: UserDefaults? = .standard, clock: any UnixWallClock = SystemUnixWallClock(),
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        let files = CaptainFiles(directory: directory)
        self.files = files
        self.defaults = defaults
        let makeStore = { (slot: CaptainSlot) in
            var scenario = GameContent.newCareer
            scenario.initialState.worldSeed = UInt64.random(in: .min ... .max)
            let game = GameStore(scenario: scenario, repository: nil, clock: clock,
                                 guide: PortGuide(defaults: defaults, captain: slot.id), captainSlot: slot,
                                 drafts: defaults.map { VoyageDraftArchive(defaults: $0, captain: slot.id) }, uptime: uptime)
            game.registerCaptain = { try files.create($0, in: slot) }
            return game
        }
        self.makeStore = makeStore
        do {
            let (slot, saved) = try files.startup()
            let game = makeStore(slot)
            if let saved {
                try game.restoreCaptain(saved, repository: files.repository(for: slot), atLaunch: true)
            }
            self.slot = slot
            store = game
        } catch {
            // Never treat an unreadable, missing or unsupported selection as
            // permission to sign over that file. Other slots remain available.
            let slot = CaptainSlot()
            self.slot = slot
            store = makeStore(slot)
            store.reportUnavailableCaptain(error)
        }
    }

    func newCaptain() throws {
        guard let license = store.state.captain?.license else { return }
        try checkpoint()
        previous = (slot, license.callsign)
        let next = CaptainSlot()
        replace(with: makeStore(next), in: next)
    }

    func resume(_ next: CaptainSlot) throws {
        guard next != current else { return }
        guard let saved = try files.load(next) else { throw SaveRepositoryError.readFailed }
        let game = makeStore(next)
        let restored = try game.restoreCaptain(saved, repository: files.repository(for: next), atLaunch: false)
        try checkpoint()
        try files.activate(next, from: saved, checkpoint: restored)
        previous = nil
        replace(with: game, in: next)
    }

    func delete(_ target: CaptainSummary) throws {
        let active = current == target.id
        guard active == target.isCurrent, !active || target.matches(store.state) else {
            throw ContentError("Captains", "The active captain changed. Reopen Captains and choose the save again.")
        }
        try files.delete(target)
        if active {
            previous = nil
            let fresh = CaptainSlot()
            replace(with: makeStore(fresh), in: fresh)
        } else if previous?.slot == target.id {
            previous = nil
        }
        PortGuide.forget(captain: target.id.id, in: defaults)
        VoyageDraftArchive.forget(captain: target.id.id, in: defaults)
        defaults?.removeObject(forKey: RadioHistory.storageKey(for: target.id))
        rosterRevision += 1
    }

    private func checkpoint() throws {
        guard store.needsLicense || store.saveNow() else {
            throw ContentError("Captains", "Couldn’t save the current captain. Check available storage and try again.")
        }
    }

    private func replace(with next: GameStore, in slot: CaptainSlot) {
        store.retire()
        self.slot = slot
        store = next
        next.startClock()
    }
}
