import Foundation

/// One physical ship at one port. A nil expiry means a captain's trade-in,
/// held locally until repurchased or displaced by three later trade-ins.
public struct UsedShip: Equatable, Identifiable, Sendable {
    public let station: StationID
    public let ship: ShipState
    public let price: Int
    public let expires: GameTime?
    public var id: ShipID { ship.id }
    public var isTradeIn: Bool { expires == nil }
}

/// The market is derived, not ticked. Only exceptions to the current
/// catalogue and actual traded ships have to live in a checkpoint.
struct ShipExchange: Codable, Equatable, Sendable {
    static let rotation: Int64 = 900 * CoreLoopCommandHandler.gameDaySeconds
    static let localLimit = 3
    var edition: Int64 = 0
    var sold: Set<ShipID> = []
    var tradeIns: [StationID: [ShipState]] = [:]

    mutating func claim(_ listing: UsedShip, at time: GameTime) {
        if listing.isTradeIn {
            tradeIns[listing.station]?.removeAll { $0.id == listing.id }
            if tradeIns[listing.station]?.isEmpty == true { tradeIns[listing.station] = nil }
        } else {
            let current = time.elapsedSeconds / Self.rotation
            if edition != current { edition = current; sold.removeAll() }
            sold.insert(listing.id)
        }
    }

    mutating func accept(_ ship: ShipState, at port: StationID, time: GameTime, owner: String) {
        var bare = ship.configured(system: nil).configured(with: nil)
        if ship.fitting != nil { bare.record.prepare(.utility) }
        if ship.system != nil { bare.record.prepare(.system) }
        bare.fuel = min(bare.fuel, bare.fuelCapacity)
        bare.fuelPurchasesAtPort = 0
        if !bare.record.formerOwners.contains(owner) { bare.record.formerOwners.append(owner) }
        bare.record.log("Traded in by \(owner)", at: time, station: port)
        tradeIns[port] = [bare] + (tradeIns[port] ?? []).prefix(Self.localLimit - 1)
    }

    func valid(in state: GameState, catalog: GameCatalog) -> Bool {
        var ids = Set(state.player.ownedShips.keys)
        guard edition >= 0, edition <= state.currentTime.elapsedSeconds / Self.rotation else { return false }
        for (port, ships) in tradeIns {
            guard catalog.stations[port] != nil, ships.count <= Self.localLimit else { return false }
            for ship in ships {
                guard let model = catalog.hulls[ship.hull], ids.insert(ship.id).inserted,
                      ship.fuel >= 0, ship.fuel <= model.tank, ship.fuelCapacity == model.tank,
                      ship.cargoCapacity == model.hold, ship.lots.isEmpty, ship.berth == nil,
                      ship.installedModules.isEmpty, ship.fuelPurchasesAtPort == 0,
                      ship.validEquipment(in: catalog), ship.record.valid(at: state.currentTime, catalog: catalog)
                else { return false }
            }
        }
        return true
    }
}

public extension GameState {
    var nextUsedRotation: GameTime {
        let cycle = ShipExchange.rotation
        return GameTime(elapsedSeconds: Int64(clamping: (Int128(currentTime.elapsedSeconds / cycle) + 1) * Int128(cycle)))
    }

    func usedShips(at port: StationID, catalog: GameCatalog) -> [UsedShip] {
        guard catalog.stations[port] != nil, currentTime >= .zero else { return [] }
        let edition = currentTime.elapsedSeconds / ShipExchange.rotation
        let exchange = shipExchange ?? ShipExchange()
        let local = exchange.tradeIns[port] ?? []
        var inventory = local.compactMap { ship -> UsedShip? in
            guard let model = catalog.hulls[ship.hull], player.ownedShips[ship.id] == nil else { return nil }
            return UsedShip(station: port, ship: ship, price: model.askingPrice(for: ship), expires: nil)
        }
        let models = catalog.hullsByPrice.filter { $0.dealers.contains(port) && $0.price > 0 && $0.hold > 0 && $0.tank > 0 }
        for model in models {
            let ship = model.preowned(at: port, seed: worldSeed ?? 0, edition: edition)
            guard player.ownedShips[ship.id] == nil, !local.contains(where: { $0.id == ship.id }),
                  exchange.edition != edition || !exchange.sold.contains(ship.id) else { continue }
            inventory.append(UsedShip(station: port, ship: ship, price: model.askingPrice(for: ship), expires: nextUsedRotation))
        }
        return inventory
    }
}

private extension ShipHullDefinition {
    /// A dealer's spread covers inspection and registration. A service
    /// costs more than the appraisal gain, ruling out repair-and-flip loops.
    func askingPrice(for ship: ShipState) -> Int {
        // Late ships have a larger spread. Even a brand-new corporate
        // order is more expensive than the equivalent secondhand hull.
        let spread = tier == .starter ? price / 10 : price / 5
        return tradeValue(at: ship.condition) + max(1, spread)
    }

    func preowned(at station: StationID, seed: UInt64, edition: Int64) -> ShipState {
        let key = "\(seed)/\(edition)/\(station.rawValue)/\(id.rawValue)"
        let serial = ShipID(rawValue: "ship.exchange." + String(shipFingerprint(key), radix: 16))
        func draw(_ field: String, _ range: Int) -> Int {
            Int(shipFingerprint(key + "/" + field) % UInt64(range))
        }
        let names = ["Bellflower", "Tender Light", "Breakwater", "Lucent", "Blackbird", "Low Moon",
                     "Rain Check", "Sundial", "Lucky Penny", "Argo", "Night Ferry", "Parallax",
                     "Last Orders", "Quiet Hours", "Rookery", "Milagro", "Crosswind", "Daybreak", "Silver Fir"]
        let operators = ["K. Navarro", "A. Okoye", "L. Park", "M. Hale", "Winter Sun Freight", "H. Seo",
                         "D. Kaur", "E. Adebayo", "Y. Liang", "West Basin Co-op", "C. Silva", "S. Matsuda", "F. Anders"]
        let work = ["Coolant seals renewed", "Main pump rebuilt", "Feed lines flushed", "Mooring shoes replaced",
                    "Drive bearings replaced", "Pressure test passed", "Heat exchanger serviced"]
        let paint = Array(ShipLivery.allCases.dropFirst())
        var ship = stockShip(id: serial, serial: 0)
        ship.displayName = names[draw("name", names.count)]
        ship.condition = 48 + draw("condition", 39)
        ship.fuel = Int(Int128(tank) * Int128(30 + draw("tank", 46)) / 100)
        ship.record.livery = paint[draw("paint", paint.count)]
        let first = draw("operator", operators.count)
        ship.record.formerOwners = [operators[first]]
        if ship.condition < 65 { ship.record.formerOwners.insert(operators[(first + 1) % operators.count], at: 0) }
        let voyages = 100 - ship.condition + draw("voyages", 83)
        let hauled = Int(clamping: Int128(hold) * Int128(voyages) * Int128(40 + draw("load", 52)) / 100)
        let revenue = Int(clamping: Int128(hauled) * Int128(62 + draw("rate", 58)))
        ship.record.previous = ShipTotals(
            voyages: voyages, hauled: hauled, revenue: revenue,
            net: Int(Int128(revenue) * Int128(9 + draw("margin", 23)) / 100)
        )
        let since = max(1, (100 - ship.condition) / 2)
        ship.record.survey = "\(work[draw("survey", work.count)]) · \(since) flights before first listing"
        return ship
    }
}
