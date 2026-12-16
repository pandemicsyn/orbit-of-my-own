import GameCore
import OrbitalMechanics

/// Rebuild a playable checkpoint using only public player commands. The dock
/// tour, balance survey and regression tests all fly this same little career.
public enum SettlementVisit: String, CaseIterable, Sendable {
    case prospect = "Imports"
    case funded = "Vesta order"
    case fitting = "Installation"
    case operating = "Lantern"
    case needle = "Needle Hall"
    case competing = "Two bids"
    case warning = "Warning"
    case reduced = "Half shifts"
    case closed = "Closure"
    case reopened = "Reopening"
    case charter = "The Cold Chain"

    public func scenario(seed: UInt64 = 31) throws -> GameScenario {
        var trial = try WorkshopCareer(seed: seed)
        try trial.play(to: self)
        return trial.game
    }
}

private struct WorkshopCareer {
    var game = GameContent.newCareer
    let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
    let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    let lantern, needle: SettlementPlan
    let ship: ShipID
    var state: GameState { game.initialState }
    var now: GameTime { state.currentTime }
    static let missing = CommandRejection(reason: .invalidState, message: "The workshop tour lost a shipping connection.")

    init(seed: UInt64) throws {
        guard let lantern = game.catalog.settlements.values.first(where: { $0.id == "lantern.tools" }),
              let needle = game.catalog.settlements[lantern.rival],
              let ship = game.initialState.player.activeShip, var draft = game.catalog.registry?.draft()
        else { throw Self.missing }
        self.lantern = lantern
        self.needle = needle
        self.ship = ship
        game.initialState.worldSeed = seed
        draft.origin = .dockworker
        try send(.signLicense(draft))
        try send(.sell(commodity: lantern.evidence, quantity: 1, station: lantern.station, ship: ship))
    }

    mutating func send(_ command: GameCommand) throws {
        let result = handler.transition(for: command, from: state, catalog: game.catalog)
        if case .rejected(let error) = result.result { throw error }
        game.initialState = result.state
    }

    mutating func run(_ lane: FreightLaneID) throws {
        for _ in 0..<12 {
            let desk = FreightDesk(state: state, catalog: game.catalog, planner: planner, windows: false)
            if let plan = desk.jobs.first(where: { $0.offer.lane.id == lane })?.best, plan.affordable {
                try send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship))
                guard let journey = state.activeJourney else { throw Self.missing }
                try send(.advanceTime(to: journey.arrivesAt))
                try send(.setPaused(false))
                return
            }
            try send(.advanceTime(to: now.addingDays(90)))
        }
        throw CommandRejection(reason: .offerUnavailable, message: "Waiting for \(lane.rawValue) at \(now.elapsedSeconds).")
    }

    mutating func sail(to destination: StationID, buying item: CommodityID? = nil, units: Int = 0) throws {
        guard let origin = state.player.currentStation, let vessel = state.player.boardedShip else { throw Self.missing }
        if origin == destination { return }
        if let item { try send(.buy(commodity: item, quantity: units, station: origin, ship: ship)) }
        let profiles: [BurnProfile] = [origin, destination].contains(needle.export.destination) ? [.express, .standard, .economy] : [.economy]
        let flights = try profiles.map { burn in
            try planner.quote(destination: destination, burnProfile: burn, ship: ship,
                              state: state, catalog: game.catalog, searchForWindow: false)
        }
        guard let quote = flights.first(where: { $0.withinTank }) else {
            throw CommandRejection(reason: .insufficientFuel,
                                   message: "Tour to \(destination.rawValue) needs \(flights.map(\.fuelRequired)) with a \(vessel.fuelCapacity) tank.")
        }
        if quote.fuelRequired > vessel.fuel {
            try send(.refuel(units: quote.fuelRequired - vessel.fuel, station: origin, ship: ship))
        }
        try send(.depart(destination: destination, burnProfile: quote.burnProfile, ship: ship))
        guard let flight = state.activeJourney else { throw Self.missing }
        try send(.advanceTime(to: flight.arrivesAt))
        if let item { try send(.sell(commodity: item, quantity: units, station: destination, ship: ship)) }
    }

    mutating func build(_ plan: SettlementPlan, stoppingAt visit: SettlementVisit? = nil) throws {
        for _ in 0..<6 {
            if state.markets[plan.station]?.settlement?.phase == .funded { break }
            if plan == lantern {
                try sail(to: lantern.station)
                try run("quiet.coolant")
                try run("quiet.cutters")
            } else {
                try sail(to: lantern.station)
                try sail(to: needle.station, buying: needle.evidence, units: needle.annualUnits)
            }
            let progress = state.markets[plan.station]?.settlement
            if visit == .prospect || progress?.phase == .funded { break }
            try send(.advanceTime(to: now.addingDays(SettlementPlan.yearDays)))
        }
        if visit == .prospect { return }
        guard state.markets[plan.station]?.settlement?.phase == .funded else { throw Self.missing }
        if plan == lantern { try run("quiet.coolant") }
        else { try sail(to: plan.construction.origin) }
        if visit == .funded { return }
        try run(plan.construction.id)
        guard let opening = state.markets[plan.station]?.settlement?.nextReview else { throw Self.missing }
        if visit == .fitting { return }
        try send(.advanceTime(to: opening))
    }

    mutating func openLaboratory() throws {
        let original = game.catalog
        let updated = try original.installingContent(GameContent.coldChain(), at: now)
        try game.initialState.openCharters(from: original, in: updated)
        game.catalog = updated
        guard let plant = updated.settlements.values.first(where: { $0.id == "works.gauges.sterile-ice.1" })
        else { throw Self.missing }
        try sail(to: needle.station)
        try sail(to: plant.station)
        for _ in 0..<5 {
            try sail(to: plant.feed.origin)
            try sail(to: plant.station, buying: plant.evidence, units: plant.annualUnits)
            if state.markets[plant.station]?.settlement?.phase == .funded { break }
            try send(.advanceTime(to: now.addingDays(SettlementPlan.yearDays)))
        }
        try sail(to: needle.station)
        try sail(to: plant.construction.origin)
        try run(plant.construction.id)
        guard let opening = state.markets[plant.station]?.settlement?.nextReview else { throw Self.missing }
        try send(.advanceTime(to: opening))
        try run(plant.export.id)
    }

    mutating func play(to visit: SettlementVisit) throws {
        // Start each history with the same two signed jobs so the Wire
        // calendar, first two arrivals and starting capital agree exactly.
        try build(lantern, stoppingAt: visit == .needle ? .prospect : visit)
        if [.prospect, .funded, .fitting, .operating].contains(visit) { return }
        if visit == .charter { return try openLaboratory() }
        try build(needle)
        if visit == .needle || visit == .competing { return }
        try send(.refit(.auxiliaryTank, ship: ship))
        for point in [SettlementVisit.warning, .reduced, .closed] {
            try sail(to: needle.station)
            // A missing quarterly tender need not wait for another board.
            // Selling against the same shortfall on the spot market counts.
            if point == .warning { try run(needle.export.id) }
            else { try sail(to: needle.export.destination, buying: needle.recipe.output, units: 3) }
            guard let review = state.markets[lantern.station]?.settlement?.nextReview else { throw Self.missing }
            // Return before the next inspection so the annual contract can
            // leave on day one, even at the far end of Callisto’s orbit.
            try sail(to: needle.station)
            if now < review { try send(.advanceTime(to: review)) }
            if point == visit { return }
        }
        try send(.advanceTime(to: now.addingDays(365)))
        try build(lantern)
    }
}
