import Foundation
import Testing
@testable import GameCore

struct GameCoreTests {
    @Test
    func identifierRawValueSurvivesCodableRoundTrip() throws {
        let station = StationID(rawValue: "station.ceres-mining-one")

        let data = try JSONEncoder().encode(station)
        let decoded = try JSONDecoder().decode(StationID.self, from: data)

        #expect(decoded == station)
        #expect(decoded.rawValue == "station.ceres-mining-one")
    }

    @Test
    func journeyIdentifierAndExpandedJourneyRoundTrip() throws {
        let journey = ActiveJourney(
            ship: ShipID(rawValue: "ship.cicada"),
            origin: StationID(rawValue: "station.ceres"),
            destination: StationID(rawValue: "station.mars"),
            departedAt: GameTime(elapsedSeconds: 10),
            arrivesAt: GameTime(elapsedSeconds: 20),
            id: JourneyID(rawValue: "journey.10.ceres.mars"),
            burnProfile: .economy,
            fuelCommitted: 16,
            projectedArrivalFuel: 52,
            phaseErrorRadians: 0.2,
            alignment: .good
        )

        let data = try JSONEncoder().encode(journey)
        let decoded = try JSONDecoder().decode(ActiveJourney.self, from: data)

        #expect(decoded == journey)
    }

    @Test
    func preciseStockSurvivesCoding() throws {
        var listing = MarketListing(stock: 12)
        listing.stockMilli += 987
        let data = try JSONEncoder().encode(listing)
        let restored = try JSONDecoder().decode(MarketListing.self, from: data)
        #expect(restored.stock == 12)
        #expect(restored.stockMilli == 12_987)
    }

    @Test
    func commandTransitionDefaultsToNoPresentationEvents() {
        let state = emptyState(at: .zero)
        let transition = CommandTransition(
            state: state,
            result: .accepted(.timeAdvanced(from: .zero, to: .zero))
        )

        #expect(transition.events.isEmpty)
    }

    @Test
    func foundationRejectsCoreLoopCommandsWithoutMutation() {
        let state = emptyState(at: .zero)
        let transition = FoundationCommandHandler().transition(
            for: .depart(
                destination: StationID(rawValue: "station.mars"),
                burnProfile: .standard,
                ship: ShipID(rawValue: "ship.cicada")
            ),
            from: state,
            catalog: emptyCatalog
        )

        #expect(transition.state == state)
        #expect(transition.events.isEmpty)
        guard case .rejected(let rejection) = transition.result else {
            Issue.record("Expected unsupported foundation command")
            return
        }
        #expect(rejection.reason == .unsupportedCommand)
    }

    @Test
    func rejectedFoundationCommandDoesNotMutateState() {
        let state = emptyState(at: .zero)
        let command = GameCommand.buy(
            commodity: CommodityID(rawValue: "commodity.water"),
            quantity: 1,
            station: StationID(rawValue: "station.ceres"),
            ship: ShipID(rawValue: "ship.cicada")
        )

        let transition = FoundationCommandHandler().transition(
            for: command,
            from: state,
            catalog: emptyCatalog
        )

        #expect(transition.state == state)
        #expect(transition.result == .rejected(CommandRejection(
            reason: .unsupportedCommand,
            message: "Trading is introduced in Milestone 1."
        )))
    }

    @Test
    func explicitTimeCanAdvanceButNotMoveBackward() {
        let original = emptyState(at: GameTime(elapsedSeconds: 100))
        let handler = FoundationCommandHandler()

        let forward = handler.transition(
            for: .advanceTime(to: GameTime(elapsedSeconds: 200)),
            from: original,
            catalog: emptyCatalog
        )
        #expect(forward.state.currentTime.elapsedSeconds == 200)
        #expect(forward.result.wasAccepted)

        let backward = handler.transition(
            for: .advanceTime(to: GameTime(elapsedSeconds: 50)),
            from: original,
            catalog: emptyCatalog
        )
        #expect(backward.state == original)
        #expect(!backward.result.wasAccepted)
    }

    private var emptyCatalog: GameCatalog {
        GameCatalog(commodities: [:], hulls: [:], bodies: [:], stations: [:], characters: [:])
    }

    private func emptyState(at time: GameTime) -> GameState {
        let ship = ShipID(rawValue: "ship.cicada")
        return GameState(
            currentTime: time,
            player: PlayerState(
                credits: 0,
                ownedShips: [:],
                activeShip: ship,
                currentStation: nil
            ),
            markets: [:],
            activeJourney: nil
        )
    }
}
