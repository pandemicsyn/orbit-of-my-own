import Foundation
import GameCore
import OrbitalMechanics

/// Representative disposable careers recorded through `ReplayRecorder`.
///
/// Scenarios choose commands with the same public desks the app uses, then
/// send them like a captain would. Replays never re-run this code: the trace
/// stores the commands, so a later engine sees exactly the same inputs.
public struct ReplayScenario: Sendable {
    public let name: String
    public let summary: String
    let play: @Sendable (ReplayRecorder) throws -> Void

    public func record(wallClock: Int64 = ReplayRecorder.defaultWallClock) throws -> ReplayRecorder {
        let recorder = try ReplayRecorder(title: name, scenario: "newCareer", wallClock: wallClock) {
            $0.worldSeed = ReplayScenarios.seed
        }
        try play(recorder)
        return recorder
    }
}

public enum ReplayScenarios {
    public static let seed: UInt64 = 31
    static let day = CoreLoopCommandHandler.gameDaySeconds
    static let ceres = StationID(rawValue: "station.ceres-mining-one")
    static let water = CommodityID(rawValue: "commodity.water")
    static let machinery = CommodityID(rawValue: "commodity.machinery")
    static let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    static let license = CaptainLicense(name: "Rey Okafor", callsign: "REPLAY-1", portrait: .f3, home: ceres, origin: .dockworker)

    public static let all: [ReplayScenario] = [
        ReplayScenario(
            name: "opening-voyage",
            summary: "Sign, sell the spare machinery, refuse an unaffordable buy, fly the first job and a spot return in the foreground.",
            play: openingVoyage
        ),
        ReplayScenario(
            name: "away-voyage",
            summary: "Launch the first job, quit, and let the offline reconciler land it two real days later; then relaunch.",
            play: awayVoyage
        ),
        ReplayScenario(
            name: "pause-and-long-sleep",
            summary: "Pause through a three-day absence, resume, then sleep past the 365-day offline cap.",
            play: pauseAndLongSleep
        ),
        ReplayScenario(
            name: "scheduled-route",
            summary: "Approve the first job as orders three days out, service and rename the ship, and let the route fly overnight.",
            play: scheduledRoute
        ),
        ReplayScenario(
            name: "limit-buy",
            summary: "Place a limit buy below the ask, reload after ten days, then cancel what remains.",
            play: limitBuy
        ),
    ]

    public static func named(_ name: String) throws -> ReplayScenario {
        guard let scenario = all.first(where: { $0.name == name }) else {
            throw ReplayError.missingContent("No scenario “\(name)”. Run `orbit-replay scenarios` for the list.")
        }
        return scenario
    }

    // MARK: Scenarios

    private static func openingVoyage(_ r: ReplayRecorder) throws {
        let ship = try signAndSellSpare(r)
        try r.send(.buy(commodity: water, quantity: 10_000, station: ceres, ship: ship), note: "Ask for more water than Ceres stocks: refused")
        try require(r.send(.departVoyage(VoyageSelection(plan: try loadFirstJob(r, ship: ship), maximumFuelCost: 400), ship: ship),
                           note: "Fly the first job"))
        try require(r.send(.advanceTime(to: try arrival(r)), note: "Land in the foreground"))
        guard let port = r.state.player.currentStation, let hull = r.state.player.boardedShip else {
            throw ReplayError.unrecordable("The first job did not land.")
        }
        if hull.fuel < hull.fuelCapacity {
            try r.send(.refuel(units: hull.fuelCapacity - hull.fuel, station: port, ship: ship), note: "Top up the tank")
        }
        try r.send(.buy(commodity: water, quantity: 2, station: port, ship: ship), note: "Spot water for the return")
        try require(r.send(.depart(destination: ceres, burnProfile: .economy, ship: ship), note: "Return to Ceres"))
        try require(r.send(.advanceTime(to: try arrival(r))))
        try r.send(.sell(commodity: water, quantity: 2, station: ceres, ship: ship), note: "Sell the spot water")
        try r.send(.readCaptainLog)
    }

    private static func awayVoyage(_ r: ReplayRecorder) throws {
        let ship = try signAndSellSpare(r)
        try require(r.send(.departVoyage(VoyageSelection(plan: try loadFirstJob(r, ship: ship), maximumFuelCost: 400), ship: ship),
                           note: "Launch, then quit"))
        try r.reload(away: 2 * day, note: "Two real days away: the flight lands offline")
        try r.reload(note: "Relaunch at once: nothing more happens")
        if let port = r.state.player.currentStation {
            try r.send(.buy(commodity: water, quantity: 1, station: port, ship: ship))
        }
        try r.reload(away: day, note: "One docked day at wall-clock speed")
    }

    private static func pauseAndLongSleep(_ r: ReplayRecorder) throws {
        let ship = try signAndSellSpare(r)
        try r.send(.setPaused(true), note: "Pause")
        try r.reload(away: 3 * day, note: "Paused through three real days")
        try r.send(.setPaused(false), note: "Resume")
        try r.send(.advanceTime(to: GameTime(elapsedSeconds: r.state.currentTime.elapsedSeconds + day)), note: "One foreground day")
        try r.reload(away: 400 * day, note: "400 days away: capped at 365")
        try r.send(.buy(commodity: water, quantity: 2, station: ceres, ship: ship), note: "Trade at the long-idle market")
    }

    private static func scheduledRoute(_ r: ReplayRecorder) throws {
        let ship = try signAndSellSpare(r)
        try r.send(.customize(ship: ship, name: "Replay Wren", livery: .solar))
        if let service = try? r.state.serviceQuote(for: ship, catalog: r.catalog) {
            try r.send(.service(service), note: "Hangar service from a live quote")
        }
        guard let plan = try firstJob(r).best else { throw ReplayError.unrecordable("The first job has no plan.") }
        var leg = ScheduledLeg(plan: plan)
        leg.departure = r.state.currentTime.addingDays(3)
        leg.latestDeparture = max(leg.latestDeparture, leg.departure)
        try require(r.send(.schedule(.route([leg]), ship: ship), note: "Approve the first job as orders"))
        try r.send(.sell(commodity: water, quantity: 1, station: ceres, ship: ship), note: "Refused while orders hold the ship")
        try r.reload(away: 8 * 3_600, note: "Overnight: the route flies offline")
        try r.send(.readOrders)
        try r.send(.advanceTime(to: GameTime(elapsedSeconds: r.state.currentTime.elapsedSeconds + day)),
                   note: "Refused: a finished route pauses the clock for review")
        try r.send(.setPaused(false), note: "Resume after review")
        try r.send(.advanceTime(to: GameTime(elapsedSeconds: r.state.currentTime.elapsedSeconds + day)))
    }

    private static func limitBuy(_ r: ReplayRecorder) throws {
        let ship = try signAndSellSpare(r)
        let order = LimitOrder(station: ceres, buy: PurchaseLimit(item: water, quantity: 4, unitCeiling: 12),
                               maximumSpend: 60, through: r.state.currentTime.addingDays(30))
        try r.send(.schedule(.purchase(order), ship: ship), note: "Limit buy below the ask")
        try r.reload(away: 10 * day, note: "Ten real days: the order runs to its expiry")
        try r.send(.cancelOrders, note: "Nothing is left to cancel: refused")
        try r.send(.buy(commodity: water, quantity: 1, station: ceres, ship: ship))
    }

    // MARK: Helpers

    private static func signAndSellSpare(_ r: ReplayRecorder) throws -> ShipID {
        try require(r.send(.signLicense(license), note: "Sign the merchant license"))
        guard let ship = r.state.player.activeShip else { throw ReplayError.unrecordable("No ship after signing.") }
        try r.send(.sell(commodity: machinery, quantity: 1, station: ceres, ship: ship), note: "Sell the spare machinery")
        return ship
    }

    /// The first job the freight desk can fly now on an economy burn.
    private static func firstJob(_ r: ReplayRecorder) throws -> JobPreview {
        let desk = FreightDesk(state: r.state, catalog: r.catalog, planner: planner, windows: false, profiles: [.economy])
        guard let job = desk.jobs.sorted(by: { $0.offer.id < $1.offer.id }).first(where: { $0.best != nil }) else {
            throw ReplayError.unrecordable("The freight desk offered no job to fly.")
        }
        return job
    }

    /// Buy what the first job still needs, as the Jobs desk does, and
    /// return its plan from the loaded hold.
    private static func loadFirstJob(_ r: ReplayRecorder, ship: ShipID) throws -> LoadPlan {
        let job = try firstJob(r)
        if job.missing > 0 {
            try require(r.send(.buy(commodity: job.offer.commodity, quantity: job.missing, station: job.offer.origin, ship: ship),
                               note: "Load the job's cargo"))
        }
        guard let plan = try firstJob(r).best else { throw ReplayError.unrecordable("The loaded job has no plan.") }
        return plan
    }

    private static func arrival(_ r: ReplayRecorder) throws -> GameTime {
        guard let flight = r.state.activeJourney else { throw ReplayError.unrecordable("No flight in progress.") }
        return flight.arrivesAt
    }

    /// Scenarios build on earlier steps; stop recording if one is refused.
    private static func require(_ outcome: StepOutcome) throws {
        if case .rejected(let rejection) = outcome.result {
            throw ReplayError.unrecordable("A scenario step was refused: \(rejection.message)")
        }
    }
}
