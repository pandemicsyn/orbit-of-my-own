import Foundation
import GameCore
import GamePersistence
import Observation
import OrbitalMechanics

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

struct StoreArrivalSummary: Equatable, Sendable {
    let station: StationID
    let arrivedAt: GameTime
}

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

/// Main-actor bridge between presentation and the authoritative simulation.
/// The clock advances through the same commands as explicit waits. Only player
/// decisions and simulation milestones need a durable checkpoint.
@MainActor
@Observable
final class GameStore {
    #if os(macOS)
    let agentLink = AgentLink()
    #endif
    private(set) var state: GameState {
        didSet { cachedForecasts = nil }
    }
    @ObservationIgnored private var cachedForecasts: TradingForecasts?
    var forecasts: TradingForecasts {
        // Register the read even on a hit so views observe the next revision.
        let snapshot = state
        if let cachedForecasts { return cachedForecasts }
        let forecasts = TradingForecasts(state: snapshot, catalog: catalog, planner: transferPlanner)
        cachedForecasts = forecasts
        return forecasts
    }

    private(set) var catalog: GameCatalog {
        didSet { cachedForecasts = nil }
    }
    let transferPlanner: GameTransferPlanner
    let guide: PortGuide
    private(set) var lastResult: CommandResult?
    private(set) var lastEvents: [GameEvent] = []
    private(set) var arrivalSummary: StoreArrivalSummary?
    private(set) var persistenceNotice: StorePersistenceNotice?
    var needsLicense: Bool { state.needsLicense(in: catalog) }
    private var foreground = false
    private var orderReviews: Set<UUID> = []
    @ObservationIgnored private var gameWindows: Set<UUID> = []
    var isReviewingOrders: Bool { !orderReviews.isEmpty }
    var isClockRunning: Bool { foreground && !state.isPaused && !isReviewingOrders }
    var canCompress: Bool { state.schedule.accelerated }
    private(set) var clockSpeed: GameClockSpeed = .x1
    private(set) var mapClock = OrbitalClock(seconds: 0)

    /// Presentation-only rate used to interpolate the orbital map between
    /// deterministic integer simulation ticks.
    var mapSimulationSecondsPerRealSecond: Double {
        guard isClockRunning else { return 0 }
        return Double(gameSecondsPerRealSecond) * Double(clockSpeed.rawValue)
    }

    private let commandHandler: any GameCommandHandling
    private var repository: (any GameSaveRepository)?
    @ObservationIgnored var registerCaptain: ((SaveEnvelope) throws -> JSONSaveRepository)?
    private var retired = false
    private var needsRecoveryCopy = false
    private let clock: any UnixWallClock
    private let uptime: () -> TimeInterval
    private let rateOverride: Int64?
    private var gameSecondsPerRealSecond: Int64 { rateOverride ?? state.schedule.baseRate }
    var paceLabel: String {
        if state.isPaused { return "Paused" }
        if canCompress { return clockSpeed == .x1 ? "1 day/sec" : "\(clockSpeed.rawValue) days/sec" }
        return "Real time"
    }
    @ObservationIgnored weak var sound: GameSound?
    @ObservationIgnored var pendingSoundSummary = false
    @ObservationIgnored private var clockTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundedAt: Int64?

    /// Production mechanics with injectable persistence and time seams.
    convenience init(
        scenario: GameScenario,
        repository: (any GameSaveRepository)?,
        clock: any UnixWallClock,
        guide: PortGuide = PortGuide(),
        gameSecondsPerRealSecond: Int64? = nil,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        let calculator = DeterministicTransferCalculator()
        self.init(
            scenario: scenario,
            commandHandler: CoreLoopCommandHandler(transferQuoting: calculator),
            transferPlanner: GameTransferPlanner(transferQuoting: calculator),
            repository: repository,
            clock: clock,
            guide: guide,
            gameSecondsPerRealSecond: gameSecondsPerRealSecond,
            uptime: uptime
        )
    }

    init(
        scenario: GameScenario,
        commandHandler: any GameCommandHandling,
        transferPlanner: GameTransferPlanner,
        repository: (any GameSaveRepository)?,
        clock: any UnixWallClock,
        guide: PortGuide = PortGuide(),
        gameSecondsPerRealSecond: Int64? = nil,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        state = scenario.initialState
        catalog = scenario.catalog
        self.commandHandler = commandHandler
        self.transferPlanner = transferPlanner
        self.repository = repository
        self.clock = clock
        self.guide = guide
        self.uptime = uptime
        self.rateOverride = gameSecondsPerRealSecond.map { max(0, $0) }
        restoreIfAvailable()
        resetClock(at: uptime())
    }

    deinit {
        clockTask?.cancel()
    }

    @discardableResult
    func send(_ command: GameCommand) -> CommandResult {
        guard !retired else {
            return .rejected(CommandRejection(reason: .invalidState, message: "This captain is no longer active."))
        }
        // Respect the actual gate cutoff even when a tap falls between ticks.
        switch command {
        case .schedule(.route(let legs), _) where legs.contains(where: { $0.cabin != nil }):
            fallthrough
        case .book, .carryPassengers, .cancelPassage, .purchase, .setPaused, .cancelOrders,
             .signAndDepart, .reviewSupply, .declineSupply, .declineCampaign:
            let now = uptime()
            let fraction = synchronize(at: now)
            resetClock(at: now, fraction: fraction)
        default: break
        }
        let atRegistry = needsLicense
        let previousTime = state.currentTime
        let paused = state.isPaused
        let scheduled = state.orders.active
        let previousPassage = state.passage?.ticket.id
        let previousJourney = state.activeJourney?.id
        let previousTender = state.beltFlight?.id
        let result = apply(command)
        guide.playerActed(result)
        if atRegistry, !needsLicense { startClock() }
        if state.currentTime != previousTime || state.activeJourney?.id != previousJourney ||
            state.beltFlight?.id != previousTender ||
            state.passage?.ticket.id != previousPassage || paused != state.isPaused || scheduled != state.orders.active {
            resetClock(at: uptime())
        }
        return result
    }

    func preview(_ command: GameCommand) -> CommandTransition {
        commandHandler.transition(for: command, from: state, catalog: catalog)
    }

    private enum Checkpoint { case decision, clock, deferred }

    private func apply(_ command: GameCommand, checkpoint: Checkpoint = .decision) -> CommandResult {
        let transition = preview(command)
        // Signing is the only point at which an unsigned draft can become
        // the startup selection. A failed write leaves the form editable.
        var signed = false
        if case .accepted(.licenseSigned) = transition.result, let registerCaptain {
            let save = SaveEnvelope(savedAtUnixSeconds: clock.nowUnixSeconds(), state: transition.state, catalog: catalog)
            do {
                repository = try registerCaptain(save)
                self.registerCaptain = nil
                persistenceNotice = nil
                signed = true
            } catch {
                return .rejected(CommandRejection(reason: .invalidState, message: "Couldn’t sign the license. " + error.localizedDescription))
            }
        }
        sound?.consume(from: state, to: transition, catalog: catalog)
        lastResult = transition.result
        lastEvents = transition.events

        if transition.result.wasAccepted {
            if case .offlineProgress = persistenceNotice, state.isTravelling != transition.state.isTravelling {
                persistenceNotice = nil
            }
            if state.player.activeShip != transition.state.player.activeShip { arrivalSummary = nil }
            if !transition.state.isTravelling && transition.state.orders.active == nil { clockSpeed = .x1 }
            if transition.state.isTravelling || transition.state.orders.active != nil { arrivalSummary = nil }
            let shouldSave = checkpoint == .decision ||
                (checkpoint == .clock && reachedMilestone(transition))
            state = transition.state
            captureArrival(from: transition.events)
            if shouldSave && !signed { saveCurrentState() }
        }

        return transition.result
    }

    // Between milestones the wall-clock anchor can replay elapsed time on
    // recovery. Capture each crossing once, even when a tick clears several.
    private func reachedMilestone(_ transition: CommandTransition) -> Bool {
        let next = transition.state
        if next.wireEpisodes != state.wireEpisodes { return true }
        if next.campaigns != state.campaigns { return true }
        if catalog.settlements.keys.contains(where: { state.markets[$0]?.settlement != next.markets[$0]?.settlement }) {
            return true
        }
        if next.supplyDecisions != state.supplyDecisions || next.commissionReceipts != state.commissionReceipts { return true }
        if !transition.events.isEmpty || state.orders.latest?.id != next.orders.latest?.id ||
            state.orders.active != next.orders.active || state.isPaused != next.isPaused ||
            state.activeJourney?.id != next.activeJourney?.id { return true }
        if let booking = state.passage {
            return booking.legIndex != next.passage?.legIndex ||
                (state.currentTime < booking.leg.departure && next.currentTime >= booking.leg.departure)
        }
        if let shift = state.beltFlight {
            return shift.phase(at: state.currentTime) != shift.phase(at: next.currentTime)
        }
        return false
    }

    /// Explicit integer stepping for deterministic playthroughs.
    @discardableResult
    func tick(realSeconds: Int64 = 1) -> CommandResult? {
        guard !retired, !needsLicense, !state.isPaused, orderReviews.isEmpty,
              realSeconds > 0, gameSecondsPerRealSecond > 0 else { return nil }
        let rate = Int64(clamping: Int128(gameSecondsPerRealSecond) * Int128(clockSpeed.rawValue))
        let start = state.schedule
        let target = start.target(realSeconds: realSeconds, rate: rate).time
        guard target > state.currentTime else { return nil }
        let result = apply(.advanceTime(to: target), checkpoint: .clock)
        if result.wasAccepted {
            if let rest = start.dockRemainder(after: state, elapsed: realSeconds, rate: rate), rest.target > state.currentTime {
                _ = apply(.advanceTime(to: rest.target), checkpoint: .clock)
            }
            resetClock(at: uptime())
        }
        return result
    }

    /// Compression spans approved waits and connections, never idle dock time.
    func setClockSpeed(_ speed: GameClockSpeed) {
        guard canCompress, speed != clockSpeed else { return }
        let now = uptime()
        // Commit the old rate up to the tap before applying the new one.
        let fraction = synchronize(at: now, willSave: true)
        clockSpeed = canCompress ? speed : .x1
        resetClock(at: now, fraction: fraction)
        saveCurrentState()
    }

    /// Freeze a quote while the orders desk is open. This is a temporary
    /// foreground hold, independent of a captain's persistent pause.
    func beginOrderReview(_ window: UUID) {
        guard !retired, !orderReviews.contains(window) else { return }
        let now = uptime()
        let fraction = synchronize(at: now)
        orderReviews.insert(window)
        resetClock(at: now, fraction: fraction)
    }

    func endOrderReview(_ window: UUID) {
        guard orderReviews.remove(window) != nil else { return }
        resetClock(at: uptime())
    }

    // Main windows share a captain. Closing one must release its own
    // review hold without stopping a flight still visible in another.
    func showWindow(_ id: UUID) {
        gameWindows.insert(id)
        startClock()
    }

    func hideWindow(_ id: UUID) {
        endOrderReview(id)
        gameWindows.remove(id)
        if gameWindows.isEmpty { enterBackground() }
    }

    func startClock() {
        guard !retired, !foreground, !needsLicense else { return }
        if let saved = backgroundedAt {
            backgroundedAt = nil
            do {
                try reconcile(SaveEnvelope(savedAtUnixSeconds: saved, state: state, catalog: catalog))
            } catch {
                persistenceNotice = .resumeFailed(error.localizedDescription)
            }
        }
        foreground = true
        resetClock(at: uptime())
    }

    /// iOS may suspend this process and later reuse it without loading a save.
    /// Treat that interval like a relaunch, independent of foreground speed.
    func enterBackground() {
        guide.suspend()
        haltClock()
        guard !needsLicense, backgroundedAt == nil else { return }
        backgroundedAt = clock.nowUnixSeconds()
        clockSpeed = .x1
        saveCurrentState()
    }

    func stopClock() {
        guard foreground else { return }
        haltClock()
        saveCurrentState()
    }

    private func haltClock() {
        guard foreground else { return }
        let now = uptime()
        _ = synchronize(at: now, willSave: true)
        foreground = false
        resetClock(at: now)
    }

    /// Commit whole seconds through the same authoritative command used by
    /// waiting and offline reconciliation. Carry sub-second debt across ticks.
    private func synchronize(at now: TimeInterval, willSave: Bool = false) -> Double {
        guard isClockRunning else { return 0 }
        // The chart stops drawing at the current intercept. A delayed
        // callback may still owe time to later, already approved legs.
        let sample = state.orders.active == nil ? mapClock.value(at: now)
            : mapClock.seconds + max(0, now - mapClock.anchor) * mapClock.rate
        let whole = sample >= Double(Int64.max) ? Int64.max : Int64(sample)
        if whole > state.currentTime.elapsedSeconds {
            let start = state.schedule
            let command = GameCommand.advanceTime(to: GameTime(elapsedSeconds: whole))
            guard apply(command, checkpoint: willSave ? .deferred : .clock).wasAccepted else { return 0 }
            if start.accelerated && !state.schedule.accelerated && !state.isPaused && mapClock.rate > 0 {
                let seconds = max(0, (sample - Double(state.currentTime.elapsedSeconds)) / mapClock.rate)
                let whole = Int64(min(seconds, Double(365 * 86_400)))
                if whole > 0 {
                    let to = GameTime(elapsedSeconds: Int64(clamping: Int128(state.currentTime.elapsedSeconds) + Int128(whole)))
                    _ = apply(.advanceTime(to: to), checkpoint: willSave ? .deferred : .clock)
                }
                return seconds - floor(seconds)
            }
        }
        return state.isPaused ? 0 : sample - Double(whole)
    }

    private func resetClock(at now: TimeInterval, fraction: Double = 0) {
        clockTask?.cancel()
        clockTask = nil
        let rate = mapSimulationSecondsPerRealSecond
        let seconds = Double(state.currentTime.elapsedSeconds) + fraction
        let schedule = state.schedule
        let limit = schedule.displayLimit.map { Double($0.elapsedSeconds) }
        mapClock = OrbitalClock(seconds: seconds, rate: rate, limit: limit, anchor: now)
        guard rate > 0 else { return }
        let next = schedule.nextBoundary.map { Double($0.elapsedSeconds) }
        let delay = min(1, next.map { max(0.001, ($0 - seconds) / rate) } ?? 1)
        clockTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            let time = self.uptime()
            let fraction = self.synchronize(at: time)
            self.resetClock(at: time, fraction: fraction)
        }
    }

    var canSave: Bool { repository != nil && !needsLicense }

    @discardableResult
    func saveNow() -> Bool {
        guard canSave else { return false }
        if isClockRunning {
            let now = uptime()
            let fraction = synchronize(at: now, willSave: true)
            resetClock(at: now, fraction: fraction)
        }
        return saveCurrentState()
    }

    @discardableResult
    func saveCurrentState() -> Bool {
        guard canSave else { return false }
        return persist(SaveEnvelope(savedAtUnixSeconds: backgroundedAt ?? clock.nowUnixSeconds(), state: state, catalog: catalog))
    }

    /// A failed checkpoint must leave the active library and career alone.
    /// Rebuild from the latest catalog at commit time, even after a preview.
    func installContent(_ data: Data) throws {
        try commitLibrary { try catalog.installingContent(data, at: state.currentTime) }
    }

    func setContent(_ namespace: String, enabled: Bool) throws {
        try commitLibrary { try catalog.settingContent(namespace, enabled: enabled) }
    }

    #if os(macOS)
    /// A read while the game is in the menu bar sees current prices without
    /// consuming the catch-up receipt, starting a clock or writing a file.
    func agentSnapshot() throws -> GameState {
        guard canSave, !needsRecoveryCopy else { throw ContentError("Career", "Open a saved career first.") }
        guard let saved = backgroundedAt else { return state }
        let envelope = SaveEnvelope(savedAtUnixSeconds: saved, state: state, catalog: catalog)
        return try OfflineReconciler(clock: clock, gameSecondsPerRealSecond: rateOverride)
            .reconcile(envelope, catalog: catalog, commandHandler: commandHandler).state
    }
    #endif

    /// A commission counts as booked only once the exact edition and its
    /// receipt are on disk. Cancellation follows the same durability rule.
    func commitCommission<T>(_ change: (inout GameState, GameCatalog) throws -> T) throws -> T {
        guard canSave, !needsRecoveryCopy else { throw ContentError("Career", "Open a saved career first.") }
        if let saved = backgroundedAt {
            try reconcile(SaveEnvelope(savedAtUnixSeconds: saved, state: state, catalog: catalog))
        } else if isClockRunning {
            let now = uptime()
            let fraction = synchronize(at: now)
            resetClock(at: now, fraction: fraction)
        }
        var candidate = state
        let receipt = try change(&candidate, catalog)
        let envelope = SaveEnvelope(savedAtUnixSeconds: backgroundedAt ?? clock.nowUnixSeconds(),
                                    state: candidate, catalog: catalog)
        guard persist(envelope) else { throw ContentError("Career", "Could not save this request. Try again.") }
        state = candidate
        return receipt
    }

    private func commitLibrary(_ build: () throws -> GameCatalog) throws {
        guard canSave else { throw ContentError("Career", "Sign a license before installing a pack.") }
        if let saved = backgroundedAt {
            try reconcile(SaveEnvelope(savedAtUnixSeconds: saved, state: state, catalog: catalog))
        } else if isClockRunning {
            let now = uptime()
            let fraction = synchronize(at: now)
            resetClock(at: now, fraction: fraction)
        }
        let candidate = try build()
        var proposed = state
        try proposed.openCharters(from: catalog, in: candidate)
        try proposed.beginCampaigns(catalog: candidate)
        let updated = SaveEnvelope(savedAtUnixSeconds: backgroundedAt ?? clock.nowUnixSeconds(),
                                   state: proposed, catalog: candidate)
        guard persist(updated) else {
            throw ContentError("Career", "Could not save this change. The previous library is still active.")
        }
        catalog = candidate
        state = proposed
    }

    @discardableResult
    private func persist(_ envelope: SaveEnvelope) -> Bool {
        guard let repository else { return false }
        do {
            if needsRecoveryCopy {
                try repository.archiveRejectedSave()
                needsRecoveryCopy = false
            }
            try repository.save(envelope)
            switch persistenceNotice {
            case .recoveredFromLoadFailure, .saveFailed: persistenceNotice = nil
            default: break
            }
            return true
        } catch {
            persistenceNotice = .saveFailed(error.localizedDescription)
            return false
        }
    }

    func dismissPersistenceNotice() {
        persistenceNotice = nil
    }

    func dismissArrivalSummary() {
        arrivalSummary = nil
    }

    static func defaultSaveURL(fileManager: FileManager = .default) -> URL {
        let root = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return root
            .appendingPathComponent("SpaceTrader", isDirectory: true)
            .appendingPathComponent(CaptainSlot.original.filename, isDirectory: false)
    }

    private func restoreIfAvailable() {
        guard let repository else { return }
        do {
            if case .loaded(let envelope) = try repository.load() {
                try reconcile(envelope)
            }
        } catch {
            needsRecoveryCopy = true
            persistenceNotice = .recoveredFromLoadFailure(error.localizedDescription)
        }
    }

    /// Prepare the new store before publishing it. On launch, the selected
    /// captain is already authoritative, even if writing the recap fails.
    @discardableResult
    func restoreCaptain(_ envelope: SaveEnvelope, repository: JSONSaveRepository, atLaunch: Bool) throws -> SaveEnvelope {
        let checkpoint = try restoredCheckpoint(envelope)
        registerCaptain = nil
        self.repository = repository
        if atLaunch { persist(checkpoint) }
        resetClock(at: uptime())
        return checkpoint
    }

    func reportUnavailableCaptain(_ error: Error) {
        persistenceNotice = .unavailableCaptain(error.localizedDescription)
    }

    /// Old windows can disappear after a new window has already mounted.
    /// Their final callbacks must never write another checkpoint.
    func retire() {
        #if os(macOS)
        agentLink.revoke()
        #endif
        guide.retire()
        retired = true
        foreground = false
        orderReviews.removeAll()
        resetClock(at: uptime())
        repository = nil
        registerCaptain = nil
    }

    private func reconcile(_ envelope: SaveEnvelope) throws {
        persist(try restoredCheckpoint(envelope))
    }

    private func restoredCheckpoint(_ envelope: SaveEnvelope) throws -> SaveEnvelope {
        let reconciler = OfflineReconciler(
            clock: clock,
            gameSecondsPerRealSecond: rateOverride
        )
        let summary = try reconciler.reconcile(
            envelope,
            catalog: catalog,
            commandHandler: commandHandler
        )

        catalog = summary.catalog
        state = summary.state
        if backgroundedAt != nil { backgroundedAt = summary.envelope.savedAtUnixSeconds }
        lastEvents = summary.events
        captureArrival(from: summary.events)
        let important = SoundScene.needsSummary(from: envelope.state, to: state, events: summary.events)
        // A quick switch between windows should not cover the market in a
        // recap. Still report any alert, new board or finished trip.
        if summary.advancedGameSeconds > 0,
           important || envelope.state.isTravelling || envelope.state.orders.active != nil ||
            envelope.state.board.postedAt != state.board.postedAt || shipyardNews(since: envelope.state.currentTime) != nil ||
            worksNews(since: envelope.state) != nil || summary.advancedGameSeconds >= CoreLoopCommandHandler.gameDaySeconds {
            // Opening the silent menu can reconcile multiple times before
            // a game window gets audio focus and consumes this summary.
            pendingSoundSummary = pendingSoundSummary || important
            persistenceNotice = .offlineProgress(
                gameSeconds: summary.advancedGameSeconds,
                wasCapped: summary.wasCapped,
                recap: offlineRecap(since: envelope.state)
            )
        }

        sound?.restore(self)

        return summary.envelope
    }

    /// Describe changes at reconciliation, before the next dock tick or sale.
    private func offlineRecap(since saved: GameState) -> String? {
        let award = state.supplyDecisions.first { !saved.supplyDecisions.contains($0) }.map { entry in
            (entry.route.map { $0.name + " won the contract." } ?? "A supplier decision is waiting.") + " See Wire → Awards."
        }
        let correspondence = state.correspondence.filter { !saved.campaigns.contains($0) }
        let update = correspondence.first.flatMap { run -> String? in
            guard let arc = catalog.campaign(run.source) else { return nil }
            let site = catalog.industries.first { site in
                guard let notice = state.markets[site.station]?.industry else { return false }
                return notice.source == run.source && notice != saved.markets[site.station]?.industry
            }
            let headline: String
            if let site, let change = state.markets[site.station]?.industry?.change {
                headline = site.name + " · " + change.description
            } else if let visit = run.active {
                headline = arc.title + " · Due " + GameTimeText.day(visit.deadline)
            } else {
                headline = arc.title + " · Decision filed"
            }
            return headline + ". See Wire → Inbox."
        }
        let newItems = state.orders.entries.prefix { $0.id > (saved.orders.latest?.id ?? 0) }
        let signals = newItems.filter { $0.kind == .price }
        let notice = signals.count > 1 ? "\(signals.count) price alerts in Orders." : signals.first?.message
        let expansion = worksNews(since: saved)
        let yards = shipyardNews(since: saved.currentTime)
        let construction = projects.first { brief in
            brief.hasNewReport(since: saved)
        }?.announcement
        if saved.orders.active != nil {
            let cash = state.player.credits - saved.player.credits
            let change = cash == 0 ? nil : "Cash \(cash > 0 ? "+" : "")\(cash.formatted()) cr."
            let action = newItems.first(where: { $0.kind != .price })?.message ?? "Orders still active."
            return [action, change, update, award, expansion, construction, yards, notice].compactMap { $0 }.joined(separator: " ")
        }
        let parts = [tradeRecap(since: saved), update, award, expansion, construction, yards, notice].compactMap { $0 }
        if update != nil || award != nil || expansion != nil { return parts.joined(separator: " ") }
        let base = parts.isEmpty ? nil : parts.joined(separator: " ")
        let history = state.world?.history ?? []
        let changed = history.filter { event in
            event.announcedAt > saved.currentTime ||
            event.phase(at: saved.currentTime) != event.phase(at: state.currentTime) ||
            event.deliveries.contains { $0.deliveredAt > saved.currentTime }
        }
        let port = state.player.currentStation ?? state.activeJourney?.destination ?? state.passage?.ticket.destination
        let local = changed.first { story in
            guard let port else { return false }
            return story.affects(port) || story.openOrders.contains { $0.origin == port }
        }
        let contribution = changed.first { $0.deliveries.contains { $0.deliveredAt > saved.currentTime } }
        guard let event = contribution ?? local ?? changed.first else { return base }
        let response = event.deliveries.first { $0.deliveredAt > saved.currentTime }
        let status = response.map { $0.daysSaved > 0 ? "Recovery advanced by \($0.daysSaved) days" : "Order filled" }
            ?? event.phase(at: state.currentTime).rawValue
        let title = response == nil ? event.title(at: state.currentTime) : event.headline
        return [base, "\(title) · \(status)."].compactMap { $0 }.joined(separator: " ")
    }

    private func tradeRecap(since saved: GameState) -> String? {
        if let run = saved.beltFlight {
            if state.beltFlight != nil { return "\(run.name) · Returns to Ceres \(GameTimeText.stamp(run.arrival))." }
            return "\(run.name) paid \(run.proceeds.credits). " + (run.keptOre > 0
                ? "\(run.keptOre) Iron Ore aboard at Ceres." : "Your ore share went to the local buyer.")
        }
        if let trip = saved.passage {
            if state.passage == nil {
                let name = catalog.stations[trip.ticket.destination]?.displayName ?? "the destination"
                return "Starliner arrived at \(name). Your ships are in their original berths."
            }
            if let now = state.passage, now.legIndex > trip.legIndex {
                return "Connection secured. Leg \(now.legIndex + 1) of \(now.ticket.legs.count)."
            }
        }
        if let flight = saved.activeJourney, let receipt = state.ledger.latest, receipt.id == flight.id {
            let port = catalog.stations[flight.destination]?.displayName ?? "the destination"
            var recap = "Docked at \(port)."
            if receipt.deliveryPayment > 0 {
                recap += " Received \(receipt.deliveryPayment.formatted()) cr."
                if let cabin = receipt.manifest.passengers?.booking {
                    recap += " \(cabin.seatLabel) disembarked."
                } else if let guest = receipt.manifest.passenger {
                    recap += " \(guest.name) disembarked. Fare included."
                }
            } else if receipt.late {
                recap += receipt.manifest.passengers == nil ? " Delivery deadline missed." : " Connection missed. Fares refunded."
            }
            let left = receipt.remaining.values.reduce(0, +)
            if left > 0 { recap += " \(left) unsold item\(left == 1 ? "" : "s") aboard." }
            return recap
        }
        guard let port = state.player.currentStation, saved.player.currentStation == port else { return nil }
        var changes: [String] = []
        if saved.board.postedAt != state.board.postedAt { changes.append("The freight board refreshed.") }
        let bids = catalog.commodities.keys.sorted { $0.rawValue < $1.rawValue }.compactMap { item -> (String, Int)? in
            guard let name = catalog.commodities[item]?.displayName,
                  let old = try? saved.pricing(at: port, for: item, catalog: catalog).bid,
                  let new = try? state.pricing(at: port, for: item, catalog: catalog).bid, old != new else { return nil }
            let source = state.world?.history.first {
                event in event.endsAt > saved.currentTime && event.impacts.contains {
                    $0.station == port && $0.commodity == item && event.begins($0) < state.currentTime
                }
            }
            let credit = source.map { " (\($0.recapName))" } ?? ""
            return ("The \(name.lowercased()) bid moved from \(old.formatted()) to \(new.formatted()) cr\(credit).", abs(new - old))
        }
        if let largest = bids.max(by: { $0.1 < $1.1 }) { changes.append(largest.0) }
        return changes.isEmpty ? nil : changes.joined(separator: " ")
    }

    private func captureArrival(from events: [GameEvent]) {
        guard state.orders.active == nil, state.activeJourney == nil else { return }
        for event in events.reversed() {
            if case .passengerArrived = event {
                arrivalSummary = nil
                clockSpeed = .x1
                return
            }
            if case .arrived(_, _, _, let destination, let arrivedAt) = event {
                arrivalSummary = StoreArrivalSummary(station: destination, arrivedAt: arrivedAt)
                clockSpeed = .x1
                return
            }
        }
    }
}
