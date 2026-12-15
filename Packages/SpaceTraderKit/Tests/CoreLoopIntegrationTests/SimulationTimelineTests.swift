import GameContent
@testable import GameCore
import OrbitalMechanics
import Testing

private let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")

struct SimulationTimelineTests {
    @Test func automaticTimeStopsAtDecisionsAndSaturatesSafely() throws {
        var game = try OrderTestRun()
        let idle = game.state.schedule
        #expect(idle.baseRate == 1)
        #expect(idle.target(realSeconds: 60).time.elapsedSeconds == game.now.elapsedSeconds + 60)
        #expect(idle.target(realSeconds: Int64.max, rate: Int64.max).time.elapsedSeconds == Int64.max)
        let limited = idle.target(realSeconds: Int64.max, rate: Int64.max, limit: 3)
        #expect(limited.time.elapsedSeconds == game.now.elapsedSeconds + 3)
        #expect(limited.capped)
        try game.send(.setPaused(true))
        #expect(game.state.schedule.target(realSeconds: 60).time == game.now)
        try game.send(.setPaused(false))
        let leg = try game.first(wait: 2)
        try game.send(.schedule(.route([leg]), ship: game.ship))
        #expect(game.state.schedule.nextBoundary == leg.departure)
        try game.send(.advanceTime(to: leg.departure))
        let flight = try #require(game.state.activeJourney)
        #expect(game.state.schedule.decision == nil)
        #expect(game.state.position(of: game.ship) == .transfer(flight))
        try game.send(.cancelOrders)
        let free = game.state.schedule
        #expect(free.decision == flight.arrivesAt)
        #expect(free.target(realSeconds: Int64.max).time == flight.arrivesAt)
        #expect(!free.target(realSeconds: Int64.max).capped)
        try game.send(.advanceTime(to: flight.arrivesAt))
        #expect(game.state.position(of: game.ship) == .docked(flight.destination))
    }

    @Test func midnightCheckAndExpiryHaveSeparateClocks() throws {
        var game = try OrderTestRun()
        let expires = game.now.addingDays(3)
        try game.send(.schedule(game.buy(unit: 1, spend: 1, days: 3), ship: game.ship))
        #expect(game.state.schedule.displayLimit == expires)
        let overnight = try game.sleep()
        for _ in 0..<3 {
            let boundary = try #require(game.state.schedule.nextBoundary)
            #expect(boundary == game.now.addingDays(1))
            try game.send(.advanceTime(to: boundary))
        }
        #expect(game.state == overnight.state)
        #expect(game.state.isPaused && game.now == expires)
    }

    @Test func aConnectionDoesNotMoveTheParkedPacket() throws {
        var game = try OrderTestRun(sellSpare: false, origin: .offWatch)
        let packet = game.ship
        let ticket = try #require(planner.starlinerOptions(for: game.state, catalog: game.catalog)[venus]?.cheapest)
        #expect(ticket.legs.count > 1)
        try game.send(.book(ticket))
        let parked = game.state.player.ownedShips[packet]
        let resumed = try game.sleep()
        for leg in ticket.legs {
            #expect(game.state.schedule.nextBoundary == leg.departure)
            #expect(game.state.schedule.decision == ticket.arrival)
            try game.send(.advanceTime(to: leg.departure))
            #expect(game.state.schedule.nextBoundary == leg.arrival)
            #expect(game.state.position(of: packet) == .docked(ticket.origin))
            try game.send(.advanceTime(to: leg.arrival))
        }
        #expect(game.state == resumed.state)
        #expect(game.state.player.ownedShips[packet] == parked)
        #expect(game.state.player.currentStation == ticket.destination)
    }

    @Test func aBeltShiftWakesAtEachTransferButOnlyStopsAtHome() throws {
        var game = try OrderTestRun(sellSpare: false)
        let run = try #require(planner.beltForecast(from: game.state, catalog: game.catalog).shift)
        try game.send(.startBeltShift(run))
        let overnight = try game.sleep()
        for instant in [run.handoff, run.loaded, run.arrival] {
            #expect(game.state.schedule.nextBoundary == instant)
            #expect(game.state.position(of: game.ship) == .belt(run))
            #expect(game.state.schedule.decision == run.arrival)
            try game.send(.advanceTime(to: instant))
        }
        #expect(game.state == overnight.state)
        #expect(game.state.position(of: game.ship) == .docked(run.hub))
    }

    @Test func aVesselCanUnloadInIsolationAndRejectAnUnrelatedShip() throws {
        var game = try OrderTestRun()
        let first = try game.first()
        try game.send(.schedule(.route([first]), ship: game.ship))
        let signed = game.state
        let flight = try #require(signed.activeJourney)
        let ship = try #require(signed.player.ownedShips[flight.ship])
        var ports = signed
        try ports.advanceMarkets(to: flight.arrivesAt, catalog: game.catalog)
        let market = try #require(ports.markets[flight.destination])
        let arrival = try VesselArrival(flight, vessel: ship, market: market, catalog: game.catalog)
        #expect(game.state == signed)
        var other = ship
        other.id = ShipID(rawValue: "ship.other")
        #expect(throws: CommandRejection.self) {
            try VesselArrival(flight, vessel: other, market: market, catalog: game.catalog)
        }
        try game.send(.advanceTime(to: flight.arrivesAt))
        #expect(arrival.vessel == game.state.player.ownedShips[flight.ship])
        #expect(arrival.market == game.state.markets[flight.destination])
        #expect(arrival.receipt == game.state.ledger.latest)
        #expect(game.state.player.credits == signed.player.credits + arrival.receipt.deliveryPayment)
    }
}
