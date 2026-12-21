import Foundation
import GameCore
import GamePersistence
import Observation
import OrbitalMechanics

struct StoreArrivalSummary: Equatable, Sendable {
    let station: StationID
    let arrivedAt: GameTime
    var qualifications: [SimulationReport.Qualification] = []
}

/// Main-actor bridge between presentation and the authoritative simulation.
/// The clock advances through the same commands as explicit waits. Only player
/// decisions and simulation milestones need a durable checkpoint.
@MainActor
@Observable
final class GameStore {
    let agentLink = AgentLink()
    private(set) var state: GameState {
        didSet {
            cachedForecasts = nil
            voyage.observe(state)
        }
    }
    /// The captain's voyage drafts, shared by every window on this career.
    let voyage: VoyageDrafts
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
    let captainSlot: CaptainSlot
    private(set) var lastResult: CommandResult?
    private(set) var lastReport = SimulationReport()
    var lastEvents: [GameEvent] { lastReport.arrivals }
    private(set) var arrivalSummary: StoreArrivalSummary?
    var persistenceNotice: StorePersistenceNotice? { checkpoints.notice }
    var needsLicense: Bool { state.needsLicense(in: catalog) }
    var isReviewingOrders: Bool { !timeline.reviews.isEmpty }
    var isClockRunning: Bool { timeline.running(state.schedule) }
    var canCompress: Bool { state.schedule.accelerated }
    var clockSpeed: GameClockSpeed { timeline.speed }
    var mapClock: OrbitalClock { timeline.map }
    var mapSimulationSecondsPerRealSecond: Double {
        isClockRunning ? Double(timeline.rate(for: state.schedule)) : 0
    }

    private let commandHandler: any GameCommandHandling
    private let timeline: GameTimeline
    private let checkpoints: CareerCheckpoints
    var registerCaptain: ((SaveEnvelope) throws -> JSONSaveRepository)? {
        get { checkpoints.registerCaptain }
        set { checkpoints.registerCaptain = newValue }
    }
    private var retired = false
    var paceLabel: String {
        if state.isPaused { return "Paused" }
        if let pace = state.orders.active?.standing?.pace, pace != .flight {
            let base = pace == .overnight ? "1 day/min" : "1 day/5 min"
            return clockSpeed == .x1 ? base : base + " " + clockSpeed.label
        }
        if canCompress { return clockSpeed == .x1 ? "1 day/sec" : "\(clockSpeed.rawValue) days/sec" }
        return "Real time"
    }
    @ObservationIgnored weak var sound: GameSound?
    @ObservationIgnored var pendingSoundSummary = false

    // The departure transition reaches audio before the new state is installed.
    func audioFlightRate(for next: GameState) -> Double { Double(timeline.rate(for: next.schedule)) }

    /// Production mechanics with injectable persistence and time seams.
    convenience init(
        scenario: GameScenario,
        repository: (any GameSaveRepository)?,
        clock: any UnixWallClock,
        guide: PortGuide = PortGuide(),
        captainSlot: CaptainSlot = .original,
        drafts: VoyageDraftArchive? = nil,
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
            captainSlot: captainSlot,
            drafts: drafts,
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
        captainSlot: CaptainSlot = .original,
        drafts: VoyageDraftArchive? = nil,
        gameSecondsPerRealSecond: Int64? = nil,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        voyage = VoyageDrafts(archive: drafts)
        state = scenario.initialState
        catalog = scenario.catalog
        self.commandHandler = commandHandler
        self.transferPlanner = transferPlanner
        self.guide = guide
        self.captainSlot = captainSlot
        timeline = GameTimeline(uptime: uptime, rateOverride: gameSecondsPerRealSecond)
        checkpoints = CareerCheckpoints(repository: repository, clock: clock, rate: timeline.rateOverride)
        checkpoints.restore(reconcile)
        voyage.observe(state)
        resetClock(at: uptime())
    }

    @discardableResult
    func send(_ command: GameCommand) -> CommandResult { send(command, synchronizing: true) }

    /// `synchronizing: false` is only for a press that just synced and
    /// checked the dock, so no tick can fall between the check and the send.
    func send(_ command: GameCommand, synchronizing: Bool) -> CommandResult {
        guard !retired else {
            return .rejected(CommandRejection(reason: .invalidState, message: "This captain is no longer active."))
        }
        // Respect the actual gate cutoff even when a tap falls between ticks.
        if synchronizing, Self.checksCutoff(command) { synchronizeClock() }
        let atRegistry = needsLicense
        let result = apply(command)
        noteOutsidePurchase(result)
        guide.playerActed(result)
        if atRegistry, !needsLicense { startClock() }
        return result
    }

    /// Cargo the captain buys at Market or Jobs while a plan is open here is
    /// theirs, not the plan's: it is listed in the plan and never counted
    /// against the plan's spend cap.
    private func noteOutsidePurchase(_ result: CommandResult) {
        guard !voyage.buyingForPlan, case .accepted(.bought(let item, let quantity, _)) = result,
              let ship = state.player.activeShip, let draft = voyage.draft(for: ship),
              draft.origin == state.player.currentStation, draft.destination != nil else { return }
        voyage.update(ship, at: state.currentTime) { $0.noteOutside(item, quantity) }
    }

    private static func checksCutoff(_ command: GameCommand) -> Bool {
        switch command {
        case .schedule(.route(let legs), _): legs.contains { $0.cabin != nil }
        case .book, .carryPassengers, .cancelPassage, .purchase, .setPaused, .cancelOrders,
             .signAndDepart, .departVoyage, .reviewSupply, .declineSupply, .declineCampaign: true
        default: false
        }
    }

    /// Bring the simulation to the wall clock before a decision is checked,
    /// so a press between ticks sees the real prices and cutoffs.
    func synchronizeClock() {
        guard !retired else { return }
        let now = timeline.uptime()
        let fraction = synchronize(at: now)
        resetClock(at: now, fraction: fraction)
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
        if case .accepted(.licenseSigned) = transition.result {
            do {
                signed = try checkpoints.sign(transition.state, catalog)
            } catch {
                return .rejected(CommandRejection(reason: .invalidState, message: "Couldn’t sign the license. " + error.localizedDescription))
            }
        }
        sound?.consume(transition, catalog: catalog)
        lastResult = transition.result
        lastReport = transition.report

        if transition.result.wasAccepted {
            if case .offlineProgress = persistenceNotice, state.isTravelling != transition.state.isTravelling {
                checkpoints.notice = nil
            }
            if lastReport.contains(.shipChanged) { arrivalSummary = nil }
            if !transition.state.isTravelling && transition.state.orders.active == nil { timeline.speed = .x1 }
            if transition.state.isTravelling || transition.state.orders.active != nil { arrivalSummary = nil }
            let shouldSave = checkpoint == .decision ||
                (checkpoint == .clock && lastReport.needsCheckpoint)
            state = transition.state
            captureArrival(from: transition.events)
            if shouldSave && !signed { saveCurrentState() }
            if checkpoint == .decision && lastReport.resetsClock { resetClock(at: timeline.uptime()) }
        }

        return transition.result
    }

    /// Explicit integer stepping for deterministic playthroughs.
    @discardableResult
    func tick(realSeconds: Int64 = 1) -> CommandResult? {
        guard !retired, !needsLicense, !state.isPaused, timeline.reviews.isEmpty,
              realSeconds > 0, timeline.rate(for: state.schedule) > 0 else { return nil }
        let rate = timeline.rate(for: state.schedule)
        let start = state.schedule
        let target = start.target(realSeconds: realSeconds, rate: rate).time
        guard target > state.currentTime else { return nil }
        let result = apply(.advanceTime(to: target), checkpoint: .clock)
        if result.wasAccepted {
            if let rest = start.dockRemainder(after: state, elapsed: realSeconds, rate: rate), rest.target > state.currentTime {
                _ = apply(.advanceTime(to: rest.target), checkpoint: .clock)
            }
            resetClock(at: timeline.uptime())
        }
        return result
    }

    /// Compression spans approved waits and connections, never idle dock time.
    func setClockSpeed(_ speed: GameClockSpeed) {
        guard canCompress, speed != clockSpeed else { return }
        let now = timeline.uptime()
        // Commit the old rate up to the tap before applying the new one.
        let fraction = synchronize(at: now, willSave: true)
        timeline.speed = canCompress ? speed : .x1
        resetClock(at: now, fraction: fraction)
        saveCurrentState()
    }

    /// Freeze a quote while the orders desk is open. This is a temporary
    /// foreground hold, independent of a captain's persistent pause.
    func beginOrderReview(_ window: UUID) {
        guard !retired, !timeline.reviews.contains(window) else { return }
        let now = timeline.uptime()
        let fraction = synchronize(at: now)
        timeline.reviews.insert(window)
        resetClock(at: now, fraction: fraction)
    }

    func endOrderReview(_ window: UUID) {
        guard timeline.reviews.remove(window) != nil else { return }
        resetClock(at: timeline.uptime())
    }

    // Main windows share a captain. Closing one must release its own
    // review hold without stopping a flight still visible in another.
    func showWindow(_ id: UUID) {
        timeline.windows.insert(id)
        startClock()
    }

    func hideWindow(_ id: UUID) {
        endOrderReview(id)
        timeline.windows.remove(id)
        if timeline.windows.isEmpty { enterBackground() }
    }

    func startClock() {
        guard !retired, !timeline.foreground, !needsLicense else { return }
        if let saved = checkpoints.suspendedAt {
            checkpoints.suspendedAt = nil
            do {
                try reconcile(SaveEnvelope(savedAtUnixSeconds: saved, state: state, catalog: catalog))
            } catch {
                checkpoints.notice = .resumeFailed(error.localizedDescription)
            }
        }
        timeline.foreground = true
        resetClock(at: timeline.uptime())
    }

    /// A sleeping Mac can resume the current session without loading a save.
    /// Treat that interval like a relaunch, independent of foreground speed.
    func enterBackground() {
        guide.suspend()
        haltClock()
        guard !needsLicense, checkpoints.suspendedAt == nil else { return }
        checkpoints.suspendedAt = checkpoints.clock.nowUnixSeconds()
        timeline.speed = .x1
        saveCurrentState()
    }

    func stopClock() {
        guard timeline.foreground else { return }
        haltClock()
        saveCurrentState()
    }

    private func haltClock() {
        guard timeline.foreground else { return }
        let now = timeline.uptime()
        _ = synchronize(at: now, willSave: true)
        timeline.foreground = false
        resetClock(at: now)
    }

    private func synchronize(at now: TimeInterval, willSave: Bool = false) -> Double {
        timeline.synchronize(at: now, schedule: state.schedule) { target in
            let result = apply(.advanceTime(to: target), checkpoint: willSave ? .deferred : .clock)
            return result.wasAccepted ? state.schedule : nil
        }
    }

    private func resetClock(at now: TimeInterval, fraction: Double = 0) {
        timeline.reset(at: now, fraction: fraction, schedule: state.schedule) { [weak self] time in
            guard let self else { return }
            let fraction = self.synchronize(at: time)
            self.resetClock(at: time, fraction: fraction)
        }
    }

    var canSave: Bool { checkpoints.hasFile && !needsLicense }

    @discardableResult
    func saveNow() -> Bool {
        guard canSave else { return false }
        if isClockRunning {
            let now = timeline.uptime()
            let fraction = synchronize(at: now, willSave: true)
            resetClock(at: now, fraction: fraction)
        }
        return saveCurrentState()
    }

    @discardableResult
    func saveCurrentState() -> Bool {
        guard canSave else { return false }
        return checkpoints.persist(checkpoints.envelope(state, catalog))
    }

    /// A failed checkpoint must leave the active library and career alone.
    /// Rebuild from the latest catalog at commit time, even after a preview.
    func installContent(_ data: Data) throws {
        try commitLibrary { try catalog.installingContent(data, at: state.currentTime) }
    }

    func setContent(_ namespace: String, enabled: Bool) throws {
        try commitLibrary { try catalog.settingContent(namespace, enabled: enabled) }
    }

    /// A read while the game is in the menu bar sees current prices without
    /// consuming the catch-up receipt, starting a clock or writing a file.
    func agentSnapshot() throws -> GameState {
        guard canSave, !checkpoints.needsRecoveryCopy else { throw ContentError("Career", "Open a saved career first.") }
        guard let saved = checkpoints.suspendedAt else { return state }
        let envelope = SaveEnvelope(savedAtUnixSeconds: saved, state: state, catalog: catalog)
        return try checkpoints.reconciler
            .reconcile(envelope, catalog: catalog, commandHandler: commandHandler).state
    }

    private func synchronizeForEdit() throws {
        if let saved = checkpoints.suspendedAt {
            try reconcile(SaveEnvelope(savedAtUnixSeconds: saved, state: state, catalog: catalog))
        } else if isClockRunning {
            let now = timeline.uptime()
            let fraction = synchronize(at: now)
            resetClock(at: now, fraction: fraction)
        }
    }

    /// A commission counts as booked only once the exact edition and its
    /// receipt are on disk. Cancellation follows the same durability rule.
    func commitCommission<T>(_ change: (inout GameState, GameCatalog) throws -> T) throws -> T {
        guard canSave, !checkpoints.needsRecoveryCopy else { throw ContentError("Career", "Open a saved career first.") }
        try synchronizeForEdit()
        var candidate = state
        let receipt = try change(&candidate, catalog)
        guard checkpoints.persist(checkpoints.envelope(candidate, catalog)) else {
            throw ContentError("Career", "Could not save this request. Try again.")
        }
        state = candidate
        return receipt
    }

    private func commitLibrary(_ build: () throws -> GameCatalog) throws {
        guard canSave else { throw ContentError("Career", "Sign a license before installing a pack.") }
        try synchronizeForEdit()
        let candidate = try build()
        var proposed = state
        try proposed.openCharters(from: catalog, in: candidate)
        try proposed.beginCampaigns(catalog: candidate)
        guard checkpoints.persist(checkpoints.envelope(proposed, candidate)) else {
            throw ContentError("Career", "Could not save this change. The previous library is still active.")
        }
        catalog = candidate
        state = proposed
    }

    func dismissPersistenceNotice() {
        checkpoints.notice = nil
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

    /// Prepare the new store before publishing it. On launch, the selected
    /// captain is already authoritative, even if writing the recap fails.
    @discardableResult
    func restoreCaptain(_ envelope: SaveEnvelope, repository: JSONSaveRepository, atLaunch: Bool) throws -> SaveEnvelope {
        let checkpoint = try restoredCheckpoint(envelope)
        checkpoints.attach(repository)
        if atLaunch { checkpoints.persist(checkpoint) }
        resetClock(at: timeline.uptime())
        return checkpoint
    }

    func reportUnavailableCaptain(_ error: Error) {
        checkpoints.notice = .unavailableCaptain(error.localizedDescription)
    }

    /// Old windows can disappear after a new window has already mounted.
    /// Their final callbacks must never write another checkpoint.
    func retire() {
        voyage.retire()
        agentLink.revoke()
        guide.retire()
        retired = true
        timeline.foreground = false
        timeline.reviews.removeAll()
        resetClock(at: timeline.uptime())
        checkpoints.attach(nil)
    }

    private func reconcile(_ envelope: SaveEnvelope) throws {
        checkpoints.persist(try restoredCheckpoint(envelope))
    }

    private func restoredCheckpoint(_ envelope: SaveEnvelope) throws -> SaveEnvelope {
        let summary = try checkpoints.reconciler.reconcile(
            envelope,
            catalog: catalog,
            commandHandler: commandHandler
        )

        catalog = summary.catalog
        state = summary.state
        if checkpoints.suspendedAt != nil { checkpoints.suspendedAt = summary.envelope.savedAtUnixSeconds }
        lastReport = summary.report
        captureArrival(from: summary.events)
        if summary.advancedGameSeconds > 0 {
            let recap = ReturnReport(state: state, catalog: catalog, report: lastReport, projects: projects,
                                     expansion: worksNews(since: envelope.state),
                                     yards: shipyardNews(since: envelope.state.currentTime))
            if let notice = recap.notice(since: envelope.state, seconds: summary.advancedGameSeconds, capped: summary.wasCapped) {
                // Several silent reconciliations can precede a game window.
                pendingSoundSummary = pendingSoundSummary || lastReport.warrantsSummary
                checkpoints.notice = notice
            }
        }
        sound?.restore(self)

        return summary.envelope
    }

    private func captureArrival(from events: [GameEvent]) {
        guard state.orders.active == nil, state.activeJourney == nil else { return }
        for event in events.reversed() {
            if case .passengerArrived = event {
                arrivalSummary = nil
                timeline.speed = .x1
                return
            }
            if case .arrived(_, _, _, let destination, let arrivedAt) = event {
                arrivalSummary = StoreArrivalSummary(station: destination, arrivedAt: arrivedAt,
                                                     qualifications: lastReport.qualifications)
                timeline.speed = .x1
                return
            }
        }
    }
}
