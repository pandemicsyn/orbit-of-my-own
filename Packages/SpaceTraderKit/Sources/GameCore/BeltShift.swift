import Foundation

/// Locked at dispatch. The tug can move or a buyer can leave before this ship
/// returns. Neither event changes wages or the crates already set aside.
public struct BeltShift: Codable, Equatable, Sendable, Identifiable {
    public let cycle: Int64
    public let name: String
    public let hub: StationID
    public let ship: ShipID
    public let departure, handoff, loaded, arrival: GameTime
    public let outFuel, homeFuel, fuelRemaining, fuelPrice: Int
    public let fuelBought, foodBought, machineryBought: Int
    public let food, machinery: CargoBasis
    public let fee, oreCount: Int
    public let ore: CommodityID
    public let buyerPrice: Int?
    public var id: GameTime { departure }
    public var fuel: Int { outFuel + homeFuel }
    public var fuelValue: Int { fuel * fuelPrice }
    public var spend: Int { foodBought + machineryBought + fuelBought * fuelPrice }
    public var proceeds: Int { fee + (buyerPrice ?? 0) * oreCount }
    public var net: Int { proceeds - food.cost - machinery.cost - fuelValue }
    public var keptOre: Int { buyerPrice == nil ? oreCount : 0 }

    public enum Phase: String, Sendable {
        case outbound = "Outbound"
        case loading = "At the cutter"
        case returning = "Homebound"
    }

    public func phase(at time: GameTime) -> Phase {
        if time < handoff { return .outbound }
        return time < loaded ? .loading : .returning
    }

    /// Check dates and bounded quantities before using any arithmetic on
    /// values decoded from disk. Flight performance is fixed at signing.
    func validate(region: BeltRegion) throws {
        let invalid = CommandRejection(.invalidState, "Check the signed Belt manifest.")
        guard hub == region.hub, ore == region.ore, food.commodity == region.food,
              machinery.commodity == region.machinery, food.quantity == 1, machinery.quantity == 1,
              departure >= .zero, cycle == departure.elapsedSeconds / BeltRegion.interval,
              departure < handoff, handoff < loaded, loaded < arrival, arrival <= departure.addingDays(90),
              !name.isEmpty, (1...100).contains(oreCount), (1...1_000_000).contains(fee),
              buyerPrice.map({ (1...1_000).contains($0) }) ?? true,
              (1...10_000).contains(fuelPrice), (1...10_000).contains(outFuel), (1...10_000).contains(homeFuel),
              (0...fuel).contains(fuelBought), (0...100_000).contains(fuelRemaining),
              (0...1_000_000).contains(food.cost), (0...1_000_000).contains(machinery.cost),
              foodBought == 0 || foodBought == food.cost,
              machineryBought == 0 || machineryBought == machinery.cost else { throw invalid }
    }
}

public struct BeltReceipt: Codable, Equatable, Sendable, Identifiable {
    public let shift: BeltShift
    public let vessel: String
    public var id: GameTime { shift.departure }
}

extension GameState {
    func checkBelt(catalog: GameCatalog) throws {
        guard beltFlight != nil || !beltReceipts.isEmpty else { return }
        let invalid = CommandRejection(.invalidState, "The Belt log and this ship disagree.")
        guard let region = catalog.belt, beltReceipts.count <= 8 else { throw invalid }
        var end = currentTime
        if let run = beltFlight {
            try run.validate(region: region)
            guard let ship = player.boardedShip, ship.id == run.ship, activeJourney == nil, passage == nil,
                  player.currentStation == nil, run.departure <= currentTime, currentTime < run.arrival,
                  ship.fuel == run.fuelRemaining, ship.fuel + run.fuel <= ship.fuelCapacity,
                  (try? catalog.checkedVolume(of: ship)) != nil else { throw invalid }
            var check = ship
            if currentTime < run.handoff {
                guard try check.consume(region.food, quantity: 1) == run.food,
                      try check.consume(region.machinery, quantity: 1) == run.machinery else { throw invalid }
            }
            if currentTime < run.loaded {
                guard catalog.availableVolume(on: check, for: region.ore) >= run.keptOre else { throw invalid }
            } else if check.cargo[region.ore, default: 0] < run.keptOre { throw invalid }
            end = run.departure
        }
        for receipt in beltReceipts {
            try receipt.shift.validate(region: region)
            guard receipt.shift.arrival <= end else { throw invalid }
            end = receipt.shift.departure
        }
    }
}
