import GameContent
import GameCore
import GamePersistence
import OrbitalMechanics
import SpriteKit
import Testing
@testable import SpaceTrader

private struct BridgeClock: UnixWallClock {
    let now: Int64
    func nowUnixSeconds() -> Int64 { now }
}

@MainActor
extension SpaceTraderTests {
    @Test func realTimeReadoutsKeepLongHaulsDistinctFromGameDays() {
        #expect(GameTimeText.wallCountdown(-1) == "0s")
        #expect(GameTimeText.wallCountdown(59) == "59s")
        #expect(GameTimeText.wallCountdown(60) == "1m 00s")
        #expect(GameTimeText.wallCountdown(3_599) == "59m 59s")
        #expect(GameTimeText.wallCountdown(3_600) == "1h 00m")
        let crossing = Int64(352) * StandingOrders.Pace.longRun.secondsPerDay
        #expect(GameTimeText.wallCountdown(crossing) == "29h 20m")
        #expect(GameTimeText.interval(352 * 86_400) == "352d 0h")
    }

    private func firstCharter() throws -> GameStore {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = 31
        let store = GameStore(scenario: scenario, repository: nil, clock: BridgeClock(now: 0))
        var draft = try #require(store.catalog.registry?.draft())
        draft.origin = .ownName
        try #require(store.send(.signLicense(draft)).wasAccepted)
        let ship = try #require(store.state.player.activeShip)
        let port = try #require(store.state.player.currentStation)
        let job = try #require(store.state.firstDispatch(in: store.catalog))
        let spare = CommodityID(rawValue: "commodity.machinery")
        try #require(store.send(.sell(commodity: spare, quantity: 1, station: port, ship: ship)).wasAccepted)
        try #require(store.send(.buy(commodity: job.commodity, quantity: job.quantity, station: port, ship: ship)).wasAccepted)
        try #require(store.send(.signAndDepart(offer: job.id, burnProfile: .economy, ship: ship)).wasAccepted)
        return store
    }

    @Test func signedDeckAndChartShareOneCharterClockAndOneArrival() throws {
        let store = try firstCharter()
        let checkpoint = store.state
        let flight = try #require(checkpoint.activeJourney)
        let display = FlightDisplay(flight, state: checkpoint, catalog: store.catalog)
        let job = try #require(flight.manifest.contract)
        #expect(display.cabin == .small)
        #expect(display.assignment == job.lane.passenger?.name)
        #expect(display.payment == job.payout(at: flight.arrivesAt))
        #expect(display.margin?.seconds == job.dueAt.elapsedSeconds - flight.arrivesAt.elapsedSeconds)
        #expect(display.aboard == 16 && display.dedicated == 0)
        let route = try #require(display.scenery)
        let trajectory = try #require(display.trajectory)
        let size = CGSize(width: 748, height: 533)
        let deck = BridgeScene(size: size)
        let map = SystemMapScene(size: size)
        let duration = Double(route.arrival - route.departure)
        for (progress, phase) in [(0.0, FlightSample.Phase.departure), (0.7, .cruise), (0.956, .approach), (1.2, .rendezvous)] {
            let at = Double(route.departure) + progress * duration
            let clock = OrbitalClock(seconds: at)
            deck.configure(route, path: trajectory, clock: clock, reduced: false)
            map.configure(catalog: store.catalog, elapsedSeconds: route.departure,
                          origin: flight.origin, destination: flight.destination, journey: flight, clock: clock)
            let sample = FlightSample(departure: route.departure, arrival: route.arrival, elapsed: at)
            #expect(sample.phase == phase)
            #expect(deck.phase == sample.phase)
            #expect(abs(sample.fraction - min(progress, 1)) < 0.00001)
            #expect(sample.remaining >= 0)
            #expect(deck.childNode(withName: "cockpit")?.parent === deck)
            #expect(deck.childNode(withName: "control")?.isHidden == (phase == .cruise))
            #expect(store.state == checkpoint)
        }
        let paid = try OfflineReconciler(clock: BridgeClock(now: 30_000)).reconcile(
            .init(savedAtUnixSeconds: 0, state: checkpoint), catalog: store.catalog,
            commandHandler: CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator()))
        try #require(store.send(.setPaused(true)).wasAccepted)
        #expect(store.tick(realSeconds: 500) == nil)
        try #require(store.send(.setPaused(false)).wasAccepted)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        #expect(store.state == paid.state)
        #expect(store.state.ledger.paidTrips == 1)
        #expect(store.state.ledger.latest?.deliveryPayment == display.payment)
    }

    @Test func deckDoesNotRunBehindAReviewAndReducedMotionKeepsTheSkyStill() throws {
        let store = try firstCharter()
        let flight = try #require(store.state.activeJourney)
        let display = FlightDisplay(flight, state: store.state, catalog: store.catalog)
        let route = try #require(display.scenery)
        let size = CGSize(width: 763, height: 470)
        let bridge = BridgeSurface(route: route, path: display.trajectory, clock: store.mapClock,
                                   size: size, reduced: false, suspended: true)
        let view = bridge.make()
        let deck = try #require(view.scene as? BridgeScene)
        #expect(view.isPaused && deck.phase == .departure)
        let nodes = deck.children
        let first = deck.drawCount
        deck.configure(route, path: display.trajectory, clock: OrbitalClock(seconds: Double(route.arrival)), reduced: true)
        let still = deck.childNode(withName: "sky")?.position
        deck.draw(at: Double(route.departure))
        #expect(deck.drawCount == first + 1)
        #expect(deck.childNode(withName: "sky")?.position == still)
        deck.size = CGSize(width: 500, height: 342)
        #expect(deck.children == nodes)
        #expect(deck.drawCount == first + 2)
        #expect(deck.childNode(withName: "cockpit")?.frame.contains(CGPoint(x: 250, y: 171)) == true)
        #expect(view.isPaused)
        view.presentScene(nil)
    }

    @Test func bodyAndFrameAssetsCoverEveryFlight() throws {
        let catalog = GameContent.newCareer.catalog
        for port in catalog.stations.values {
            let box = try #require(BridgeScene.frame(for: port.body))
            #expect(CGRect(x: 0, y: 0, width: 1, height: 1).contains(box))
        }
        for size in BridgeSize.allCases {
            let image = try #require(ShipPainter.source(size.frame))
            #expect(image.width >= 1100 && image.height >= 720)
            #expect(catalog.hulls.values.contains { BridgeSize($0.tier) == size })
        }
    }
}

@MainActor
extension SpaceTraderTests {
    /// Launch through the actual command handler. A fixed stock hull and
    /// working balance avoid replaying hundreds of purchases for a UI test.
    func loadedBridge(_ name: String) throws -> GameStore {
        var scenario = GameContent.coreLoop
        let ship = try #require(scenario.initialState.player.activeShip)
        let model = try #require(scenario.catalog.hulls[ShipHullID(rawValue: "hull." + name)])
        scenario.initialState.player.ownedShips[ship] = model.stockShip(id: ship, serial: 1)
        scenario.initialState.player.credits = 200_000
        let catalog = scenario.catalog
        if name == "manta" {
            scenario.initialState.player.currentStation = StationID(rawValue: "station.callisto-freeport")
            let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
            for seed: UInt64 in 1...50 {
                scenario.initialState.worldSeed = seed
                let desk = PassengerDesk(state: scenario.initialState, catalog: catalog, planner: planner)
                for offer in desk.offers {
                    let ready = offer.nextShift
                    guard let group = desk.combinations(for: offer, at: ready).first(where: { $0.seats == 8 }),
                          let plan = desk.best(for: group, at: ready), plan.affordable else { continue }
                    let store = GameStore(scenario: scenario, repository: nil, clock: BridgeClock(now: 0))
                    try #require(store.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: ship)).wasAccepted)
                    try #require(store.send(.advanceTime(to: ready)).wasAccepted)
                    try #require(store.state.activeJourney?.manifest.passengers?.booking == group)
                    return store
                }
            }
            throw CommandRejection(reason: .offerUnavailable, message: "No eight-seat service.")
        }
        scenario.initialState.worldSeed = 31
        let port = try #require(scenario.initialState.player.currentStation)
        scenario.initialState.board = .posted(for: scenario.initialState, catalog: catalog)
        let store = GameStore(scenario: scenario, repository: nil, clock: BridgeClock(now: 0))
        let ore = try #require(store.catalog.belt?.ore)
        let load = try #require(store.state.board.offers.first { $0.commodity == ore && $0.quantity == 216 })
        try #require(store.send(.buy(commodity: ore, quantity: load.quantity, station: port, ship: ship)).wasAccepted)
        try #require(store.send(.signAndDepart(offer: load.id, burnProfile: .economy, ship: ship)).wasAccepted)
        return store
    }

    @Test(arguments: ["narwhal", "leviathan"])
    func bothGasesShareTheBridgeGaugeWhilePalletsUseDrySpace(_ name: String) throws {
        var scenario = GameContent.coreLoop
        let port = StationID(rawValue: "station.titan-stillwater")
        let destination = StationID(rawValue: "station.neptune-far-sound")
        let id = try #require(scenario.initialState.player.activeShip)
        let model = try #require(scenario.catalog.hulls[ShipHullID(rawValue: "hull." + name)])
        scenario.initialState.player.ownedShips[id] = model.stockShip(id: id, serial: 1)
        scenario.initialState.player.currentStation = port
        scenario.initialState.player.credits = 40_000
        scenario.initialState.board = .posted(for: scenario.initialState, catalog: scenario.catalog)
        let store = GameStore(scenario: scenario, repository: nil, clock: BridgeClock(now: 0))
        let purchases: [(CommodityID, Int)] = [(.methane, 47), (.helium, 33), (.film, 6)]
        for (item, units) in purchases {
            try #require(store.send(.buy(commodity: item, quantity: units, station: port, ship: id)).wasAccepted)
        }
        try #require(store.send(.depart(destination: destination, burnProfile: .economy, ship: id)).wasAccepted)
        let flight = try #require(store.state.activeJourney)
        let bridge = FlightDisplay(flight, state: store.state, catalog: store.catalog)
        #expect(bridge.cabin == .large)
        #expect(bridge.aboard == 92)
        #expect(bridge.dedicated == 80)
        #expect(bridge.scenery != nil)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        let ship = try #require(store.state.player.boardedShip)
        #expect(try store.catalog.stowage(of: ship).reserved == 80)
    }

    @Test(arguments: ["massif", "manta"])
    func theLiveBridgeReadsDedicatedBaysAndFullCabins(_ name: String) throws {
        let store = try loadedBridge(name)
        let flight = try #require(store.state.activeJourney)
        let panel = FlightDisplay(flight, state: store.state, catalog: store.catalog)
        if name == "manta" {
            #expect(panel.cabin == .medium)
            #expect(flight.manifest.passengerCount == 8)
            #expect(panel.aboard == flight.manifest.passengers?.booking.baggage)
            #expect(panel.dedicated == 0)
        } else {
            #expect(panel.cabin == .large)
            #expect(panel.dedicated == 216 && panel.aboard == 216)
        }
        #expect(panel.payment > 0)
        try #require(store.send(.advanceTime(to: flight.arrivesAt)).wasAccepted)
        #expect(store.state.ledger.latest?.deliveryPayment == panel.payment)
    }
}
