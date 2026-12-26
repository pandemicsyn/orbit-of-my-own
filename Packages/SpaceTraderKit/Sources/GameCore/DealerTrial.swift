import Foundation
import OrbitalMechanics

/// A dry run at one dealer. Its full tank, inventory, wallet and freight
/// board are isolated from the captain. The quoted rates use real local bids.
public struct DealerTrial: Equatable, Sendable {
    public let empty: TransferQuote
    public let full: TransferQuote
    public let quantity: Int
    public let cost: Int?
    public let forecast: VoyageForecast?
}

extension GameCatalog {
    /// Prefer the hull's own draw-off point. A general freighter needs
    /// unrestricted cargo even if a new specialty good sorts first.
    public func trialCargo(for model: ShipHullDefinition) -> CommodityID? {
        model.bay?.commodity ?? commodities.values.lazy
            .filter { $0.storage == nil && $0.cargoUnitsPerItem == 1 }
            .map(\.id).min { $0.rawValue < $1.rawValue }
    }
}

public extension GameState {
    /// Use the same people, posted rates, connection times and dock news
    /// the buyer would see after boarding a new, fully fueled ship.
    func cabinTrial(
        _ model: ShipHullDefinition, at dealer: StationID, catalog: GameCatalog, planner: GameTransferPlanner
    ) -> [PassengerDeparture] {
        guard model.passengerSeats > 0, (model.dealers.contains(dealer) || model.usedPorts(on: currentTime).contains(dealer)) else { return [] }
        let id = ShipID(rawValue: "yard.demonstrator")
        var ship = model.stockShip(id: id, serial: 0)
        ship.fuel = ship.fuelCapacity
        var demo = GameState(
            currentTime: currentTime,
            player: PlayerState(credits: 0, ownedShips: [id: ship], activeShip: id, currentStation: dealer),
            markets: markets, activeJourney: nil
        )
        demo.world = world
        demo.worldSeed = worldSeed
        demo.ledger = ledger
        return PassengerDesk(state: demo, catalog: catalog, planner: planner).departures
    }

    func dealerTrial(
        _ model: ShipHullDefinition, at dealer: StationID, to destination: StationID,
        loading commodity: CommodityID, burn: BurnProfile, catalog: GameCatalog, planner: GameTransferPlanner
    ) -> DealerTrial? {
        guard (model.dealers.contains(dealer) || model.usedPorts(on: currentTime).contains(dealer)) else { return nil }
        return loadTrial(
            model.stockShip(id: ShipID(rawValue: "yard.demonstrator"), serial: 0), at: dealer, to: destination,
            loading: commodity, burn: burn, catalog: catalog, planner: planner
        )
    }

    /// Compare configurations at the same port and time with the same
    /// commodity. Use each hold's actual limit, even with a reserved bay.
    /// A workshop can test its local hull far from a factory dealer.
    func loadTrial(
        _ configuration: ShipState, at dealer: StationID, to destination: StationID,
        loading commodity: CommodityID, burn: BurnProfile, catalog: GameCatalog, planner: GameTransferPlanner,
        searchForWindow: Bool = true, quantity: Int? = nil, contract: FreightOffer? = nil
    ) -> DealerTrial? {
        guard configuration.validEquipment(in: catalog), let item = catalog.commodities[commodity],
              item.cargoUnitsPerItem > 0, let book = try? pricing(at: dealer, for: commodity, catalog: catalog) else { return nil }
        var ship = configuration
        let id = ship.id
        ship.berth = nil
        ship.lots = []
        ship.consignments = []
        ship.fuel = ship.fuelCapacity
        ship.fuelPurchasesAtPort = 0
        // Keep the captain's actual access, calendar and posting history.
        // Only the simulated hull, load and wallet change.
        var demo = self
        demo.activeJourney = nil
        demo.passage = nil
        demo.beltFlight = nil
        demo.player = PlayerState(credits: 0, ownedShips: [id: ship], activeShip: id, currentStation: dealer)
        demo.board = dealer == player.currentStation ? board : .posted(for: demo, catalog: catalog)
        func route(_ source: GameState) -> TransferQuote? {
            guard let now = try? planner.quote(
                destination: destination, burnProfile: burn, ship: id, state: source, catalog: catalog,
                searchForWindow: searchForWindow
            ), now.feasibility != .invalidRequest else { return nil }
            if searchForWindow, !now.withinTank, let next = now.nextEfficientDepartureElapsedSeconds,
               let later = try? planner.quote(
                   destination: destination, burnProfile: burn, ship: id, state: source, catalog: catalog,
                   departure: GameTime(elapsedSeconds: next), searchForWindow: false
               ), later.withinTank { return later }
            return now
        }
        guard let empty = route(demo) else { return nil }
        let capacity = catalog.availableVolume(on: ship, for: commodity) / item.cargoUnitsPerItem
        let count = quantity ?? capacity
        guard count > 0, count <= capacity else { return nil }
        let purchase = try? book.order(.buy, commodity: commodity, quantity: count)
        // Even when stock is too thin to quote a sale, show full-load range.
        ship.lots = purchase?.lots ?? [CargoLot(commodity: commodity, quantity: count, unitCost: 0)]
        demo.player.ownedShips[id] = ship
        guard let full = route(demo) else { return nil }
        var estimate: VoyageForecast?
        if let contract {
            guard purchase != nil, full.withinTank,
                  let job = try? demo.forecast(full, catalog: catalog, offer: contract),
                  job.contractIssue == nil, job.manifest.contract?.id == contract.id else { return nil }
            estimate = job
        } else if purchase != nil, full.withinTank {
            estimate = try? demo.forecast(full, catalog: catalog)
            for offer in demo.board.offers where offer.destination == destination && offer.commodity == commodity &&
                offer.quantity <= count {
                if let job = try? demo.forecast(full, catalog: catalog, offer: offer), job.contractIssue == nil,
                   job.net > (estimate?.net ?? Int.min) { estimate = job }
            }
        }
        return DealerTrial(empty: empty, full: full, quantity: count, cost: purchase?.total, forecast: estimate)
    }
}
