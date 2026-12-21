import Foundation
import GameContent
import GameCore
import OrbitalMechanics

// Balance probes use the playable fixture and production commands. Nothing
// reads a player's save, consults a wall clock, or duplicates pricing rules.
let ceres = StationID(rawValue: "station.ceres-mining-one")
let mars = StationID(rawValue: "station.mars-arcadia-exchange")
let earth = StationID(rawValue: "station.earth-luna-gateway")
let water = CommodityID(rawValue: "commodity.water")
let machinery = CommodityID(rawValue: "commodity.machinery")
let cells = CommodityID(rawValue: "commodity.fuel")
let day = CoreLoopCommandHandler.gameDaySeconds

enum ProbeError: Error {
    case rejected(GameCommand, CommandRejection)
    case missingContent
    case unknownHull(String)
    case inconsistentForecast
    case networkThreshold(StationID)
    case unservedOrders([String])
}

struct Playthrough {
    var catalog: GameCatalog
    let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
    var state: GameState
    var ship: ShipID { state.player.activeShip! }

    /// `demand` replaces the market rules wherever a career uses them:
    /// nil keeps the catalog's, `.some(nil)` posts catalog rates.
    init(_ scenario: GameScenario = GameContent.coreLoop, demand: FreightDemandRules?? = SurveyDemand.override) {
        catalog = scenario.catalog
        state = scenario.initialState
        if catalog.freightDemand != nil, let demand { catalog.freightDemand = demand }
    }

    @discardableResult
    mutating func send(_ command: GameCommand) throws -> Int {
        let before = state.player.credits
        let result = handler.transition(for: command, from: state, catalog: catalog)
        if case .rejected(let error) = result.result { throw ProbeError.rejected(command, error) }
        state = result.state
        return state.player.credits - before
    }

    mutating func fly(
        _ quantity: Int, _ commodity: CommodityID, to destination: StationID,
        burn: BurnProfile
    ) throws {
        guard let origin = state.player.currentStation,
              let port = catalog.stations[origin], let target = catalog.stations[destination],
              let name = catalog.commodities[commodity]?.displayName else { throw ProbeError.missingContent }
        let cost = try -send(.buy(commodity: commodity, quantity: quantity, station: origin, ship: ship))
        try send(.depart(destination: destination, burnProfile: burn, ship: ship))
        guard let flight = state.activeJourney else { throw ProbeError.missingContent }
        try send(.advanceTime(to: flight.arrivesAt))
        let revenue = try send(.sell(commodity: commodity, quantity: quantity, station: destination, ship: ship))
        guard let receipt = state.ledger.latest, receipt.proceeds == revenue else {
            throw ProbeError.inconsistentForecast
        }
        let days = Double(flight.arrivesAt.elapsedSeconds - flight.departedAt.elapsedSeconds) / Double(day)
        print([
            port.displayName, target.displayName, "\(quantity) \(name)", burn.rawValue,
            String(format: "%.1f", days), "\(flight.fuelCommitted)", "\(cost)", "\(receipt.realizedBasis)",
            "\(receipt.proceeds)", "\(receipt.manifest.fuelValue)", "\(receipt.realizedNet)",
        ].joined(separator: "\t"))
    }

    func countPinnedListings() throws -> Int {
        var count = 0
        for (id, market) in state.markets {
            for (item, listing) in market.listings {
                guard let rule = catalog.stations[id]?.marketRules[item] else { throw ProbeError.missingContent }
                if listing.stock == 0 || listing.stock == rule.storageCapacity { count += 1 }
            }
        }
        return count
    }
}
