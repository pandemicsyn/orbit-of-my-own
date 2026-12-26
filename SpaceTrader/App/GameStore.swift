import Foundation
import GameContent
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
            revision &+= 1
            if !clockOnlyWrite { decisions &+= 1 }
        }
    }
    /// Counts every write to the state or library: one simulation revision.
    private(set) var revision: UInt64 = 0
    /// Counts every write except an uneventful clock tick: a command, an
    /// arrival or other report, a board, Wire or roster change, a restore, a
    /// library change. Advice priced for older decisions is never shown.
    private(set) var decisions: UInt64 = 0
    @ObservationIgnored private var clockOnlyWrite = false
    /// Next loads, priced off the main actor for this captain only.
    let advisor = OnwardAdvisor()
    /// One revision's inputs for the advisor, copied on the main actor.
    var adviceInputs: AdviceInputs {
        AdviceInputs(state: state, catalog: catalog, planner: transferPlanner, handler: commandHandler,
                     revision: revision, decisions: decisions)
    }
    /// Where the store stands now, for judging whether advice is fresh.
    var adviceClock: AdviceClock { AdviceClock(revision: revision, decisions: decisions, time: state.currentTime) }
    /// Which loaded jobs a desk couldn't add to the shared plan.
    let voyage = VoyageDrafts()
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
        didSet {
            cachedForecasts = nil
            revision &+= 1
            decisions &+= 1
        }
    }
    let transferPlanner: GameTransferPlanner
    let guide: PortGuide
    let captainSlot: CaptainSlot
    private(set) var lastResult: CommandResult?
    private(set) var lastReport = SimulationReport()
    var lastEvents: [GameEvent] { lastReport.arrivals }
    private(set) var arrivalSummary: StoreArrivalSummary?
    var persistenceNotice: StorePersistenceNotice? { checkpoints.notice }
    /// What a standing line did while away, kept apart from the save notice
    /// so a failed write or a later warning never replaces it. Cleared by
    /// the captain, or by a later absence once the line moved on in play.
    private(set) var standingWake: StandingWake?
    /// A report on return or a save notice is on screen: hints and guides
    /// that share its place wait.
    var showsReturnNotice: Bool { persistenceNotice != nil || standingWake != nil }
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
        gameSecondsPerRealSecond: Int64? = nil,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        state = scenario.initialState
        catalog = scenario.catalog
        self.commandHandler = commandHandler
        self.transferPlanner = transferPlanner
        self.guide = guide
        self.captainSlot = captainSlot
        timeline = GameTimeline(uptime: uptime, rateOverride: gameSecondsPerRealSecond)
        checkpoints = CareerCheckpoints(repository: repository, clock: clock, rate: timeline.rateOverride)
        checkpoints.restore(reconcile)
        resetClock(at: uptime())
    }

    @discardableResult
    func send(_ command: GameCommand) -> CommandResult { send(command, synchronizing: true) }

    /// The license office's Sign key. A new player chooses one of the three
    /// `CaptainOrigin.newCareers`. `.signLicense` itself still accepts every
    /// origin for restores, replays, debug previews and simulations.
    @discardableResult
    func signNewCareer(_ draft: CaptainLicense) -> CommandResult {
        guard let registry = catalog.registry else {
            return .rejected(CommandRejection(reason: .invalidState, message: "No license office at this port."))
        }
        do {
            return send(.signLicense(try registry.newCareer(draft)))
        } catch let rejection as CommandRejection {
            return .rejected(rejection)
        } catch {
            return .rejected(CommandRejection(reason: .invalidState, message: error.localizedDescription))
        }
    }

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
        guide.playerActed(result)
        if atRegistry, !needsLicense { startClock() }
        return result
    }

    private static func checksCutoff(_ command: GameCommand) -> Bool {
        switch command {
        case .schedule(.route(let legs), _): legs.contains { $0.cabin != nil }
        case .book, .carryPassengers, .cancelPassage, .purchase, .setPaused, .cancelOrders, .setAsideHeldRoute,
             .signAndDepart, .departVoyage, .flyVoyagePlan, .approveVoyagePlan, .reviewSupply, .declineSupply, .declineCampaign: true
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
            // A wait the captain asked for is a decision, however quiet.
            clockOnlyWrite = checkpoint != .decision && Self.onlyClockMoved(command, transition, from: state)
            state = transition.state
            clockOnlyWrite = false
            captureArrival(from: transition.events)
            if shouldSave && !signed { saveCurrentState() }
            if checkpoint == .decision && lastReport.resetsClock { resetClock(at: timeline.uptime()) }
        }

        return transition.result
    }

    /// A clock tick that changed nothing a captain decides on: no arrival,
    /// notice, settlement or signal beyond the clock, and the same wallet,
    /// ships, holds, board and open postings, orders, flights, plans, Wire,
    /// passenger shift and the phase of each live event at every port it
    /// touches. Prices still drift each second, and a posting's last
    /// feasible flight can lapse with time, so advice from the previous
    /// tick may stay up until the new one lands. Keep the event fixture in
    /// `OnwardAdvisorTests.aLocalEventStartAtAnotherPortIsADecision` in step
    /// with what this reads.
    static func onlyClockMoved(_ command: GameCommand, _ transition: CommandTransition, from old: GameState) -> Bool {
        guard case .advanceTime = command, transition.result.wasAccepted else { return false }
        let report = transition.report, new = transition.state
        guard report.arrivals.isEmpty, report.notices.isEmpty, report.settlements.isEmpty,
              report.qualifications.isEmpty, report.signals.isSubset(of: [.clockChanged]) else { return false }
        let shift = Int64(PassengerOffer.shiftDays) * CoreLoopCommandHandler.gameDaySeconds
        guard old.currentTime.elapsedSeconds / shift == new.currentTime.elapsedSeconds / shift,
              new.player == old.player, new.board == old.board, new.orders == old.orders,
              new.activeJourney == old.activeJourney, new.passage == old.passage, new.beltFlight == old.beltFlight,
              new.voyagePlans == old.voyagePlans, new.world == old.world,
              old.board.offers.filter({ $0.isOpen(at: old.currentTime) }).map(\.id)
                == new.board.offers.filter({ $0.isOpen(at: new.currentTime) }).map(\.id) else { return false }
        // Every port an event touches: local prices here, and passenger
        // rushes and quiet routes at each destination.
        func phases(_ state: GameState) -> [EventPhase] {
            state.liveEvents.flatMap { event in
                [event.phase(at: state.currentTime)] + event.impacts.map { event.phase(at: state.currentTime, port: $0.station) }
            }
        }
        return phases(old) == phases(new)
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

    /// The captain set aside the report on return, or opened Orders from
    /// it. Other news and any save or load warning keep their own plates.
    func dismissStandingWake() {
        standingWake = nil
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
        advisor.retire()
        agentLink.revoke()
        guide.retire()
        retired = true
        standingWake = nil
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
            // Each reconciliation counts only its own span, so silent returns
            // before a game window add up without counting a flight twice.
            let wake = StandingWake.after(envelope.state, to: state, totals: lastReport.orderTotals,
                                          seconds: summary.advancedGameSeconds, capped: summary.wasCapped,
                                          continuing: standingWake)
            standingWake = wake
            // The report speaks for the line once it is up to date with it.
            let reported = wake.map { $0.summary == state.orders.standing } ?? false
            let notice = recap.notice(since: envelope.state, seconds: summary.advancedGameSeconds, capped: summary.wasCapped,
                                      standingReported: reported)
            if notice != nil || reported {
                // Several silent reconciliations can precede a game window.
                pendingSoundSummary = pendingSoundSummary || lastReport.warrantsSummary
            }
            if let notice {
                checkpoints.notice = notice
            } else if reported, wake?.absences == 1, case .offlineProgress = checkpoints.notice {
                // A note from an earlier return the captain already had in
                // play: this report replaces it. Warnings stay.
                checkpoints.notice = nil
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
