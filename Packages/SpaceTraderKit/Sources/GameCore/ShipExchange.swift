import Foundation

/// One physical ship at one port. A nil expiry means a captain's trade-in,
/// held locally until repurchased or displaced by three later trade-ins.
public struct UsedShip: Equatable, Identifiable, Sendable {
    public let station: StationID
    public let ship: ShipState
    public let price: Int
    public let expires: GameTime?
    public let isLeaseReturn: Bool
    public var id: ShipID { ship.id }
    public var isTradeIn: Bool { expires == nil }
}

public extension ShipState {
    /// Below even a Dockworker's cost. Selling a part in place and buying
    /// it back through the exchange never yields free cash or spare parts.
    var fittedCredit: Int { installedValue / 2 }
    internal var installedValue: Int {
        (system?.spec.price ?? 0) + (fitting == nil ? 0 : UtilityFitting.price)
    }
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

    mutating func accept(_ ship: ShipState, at port: StationID, time: GameTime, owner: String,
                         allowance: Int, fitted: Bool) {
        var listed = ship
        if !fitted {
            listed = ship.configured(system: nil).configured(with: nil)
            if ship.fitting != nil { listed.record.prepare(.utility) }
            if ship.system != nil { listed.record.prepare(.system) }
            listed.fuel = min(listed.fuel, listed.fuelCapacity)
        }
        listed.fuelPurchasesAtPort = 0
        if !listed.record.formerOwners.contains(owner) { listed.record.formerOwners.append(owner) }
        let equipment = ShipPlanFit(listed)
        listed.record.transfer(.traded, at: time, station: port, price: allowance, equipment: equipment)
        listed.record.log("Traded in by \(owner) · \(allowance) cr", at: time, station: port)
        tradeIns[port] = [listed] + (tradeIns[port] ?? []).prefix(Self.localLimit - 1)
    }

    func valid(in state: GameState, catalog: GameCatalog) -> Bool {
        var ids = Set(state.player.ownedShips.keys)
        guard edition >= 0, edition <= state.currentTime.elapsedSeconds / Self.rotation else { return false }
        for (port, ships) in tradeIns {
            guard catalog.stations[port] != nil, ships.count <= Self.localLimit else { return false }
            for ship in ships {
                guard let model = catalog.hulls[ship.hull], ids.insert(ship.id).inserted,
                      model.availability(at: state.currentTime) != .announced,
                      ship.fuel >= 0, ship.fuel <= ship.fuelCapacity, ship.lots.isEmpty, ship.berth == nil,
                      ship.fuelPurchasesAtPort == 0,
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
            return UsedShip(station: port, ship: ship, price: model.askingPrice(for: ship, on: currentTime),
                            expires: nil, isLeaseReturn: false)
        }
        for model in catalog.hullsByPrice where model.price > 0 && model.hold > 0 && model.tank > 0 {
            let availability = model.availability(at: currentTime)
            let depot = availability == .independent && model.production?.servicePort == port
            guard model.dealers.contains(port) || depot else { continue }
            // A successor's first factory demonstrator returns after a full
            // rotation. Actual trade-ins can arrive at any time, anywhere.
            if model.isSuccessor, let launch = model.production?.launch,
               currentTime.elapsedSeconds - launch.elapsedSeconds < ShipExchange.rotation { continue }
            let retired = availability == .retired || availability == .independent
            for index in 0..<(retired ? 2 : 1) {
                let ship = model.preowned(at: port, seed: worldSeed ?? 0, edition: edition, returned: index > 0)
                guard player.ownedShips[ship.id] == nil, !local.contains(where: { $0.id == ship.id }),
                      exchange.edition != edition || !exchange.sold.contains(ship.id) else { continue }
                inventory.append(UsedShip(station: port, ship: ship, price: model.askingPrice(for: ship, on: currentTime),
                                          expires: nextUsedRotation, isLeaseReturn: index > 0))
            }
        }
        return inventory
    }
}

extension ShipHullDefinition {
    /// A dealer's spread covers inspection and registration. A service
    /// costs more than the appraisal gain, ruling out repair-and-flip loops.
    func askingPrice(for ship: ShipState, on date: GameTime) -> Int {
        // Late ships have a larger spread. Even a brand-new corporate
        // order is more expensive than the equivalent secondhand hull.
        let spread = tier == .starter ? price / 10 : price / 5
        let equipment = ship.installedValue * 3 / 4
        return Int(clamping: Int128(tradeValue(at: ship.condition, on: date)) + Int128(max(1, spread)) + Int128(equipment))
    }

    func preowned(at station: StationID, seed: UInt64, edition: Int64, returned: Bool) -> ShipState {
        let key = "\(seed)/\(edition)/\(station.rawValue)/\(id.rawValue)" + (returned ? "/lease" : "")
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
        if returned, !systems.isEmpty {
            ship = ship.configured(system: systems[draw("part", systems.count)])
            ship.record.prepare(.system)
        }
        ship.displayName = names[draw("name", names.count)]
        ship.condition = 48 + draw("condition", 39)
        ship.fuel = Int(Int128(tank) * Int128(30 + draw("tank", 46)) / 100)
        ship.record.livery = paint[draw("paint", paint.count)]
        let first = draw("operator", operators.count)
        ship.record.formerOwners = [operators[first]]
        if ship.condition < 65 { ship.record.formerOwners.insert(operators[(first + 1) % operators.count], at: 0) }
        var voyages = 100 - ship.condition + draw("voyages", 83)
        if isSuccessor, let launch = production?.launch {
            // The same serial keeps the same figures throughout its listing.
            let elapsed = max(0, edition * ShipExchange.rotation - launch.elapsedSeconds)
            let ceiling = 8 + Int(elapsed / (90 * CoreLoopCommandHandler.gameDaySeconds))
            voyages = min(voyages, ceiling)
            ship.condition = max(ship.condition, 100 - voyages * 2)
            if voyages < 20 { ship.record.formerOwners = [operators[first]] }
        }
        let hauled = Int(clamping: Int128(hold) * Int128(voyages) * Int128(40 + draw("load", 52)) / 100)
        let revenue = Int(clamping: Int128(hauled) * Int128(62 + draw("rate", 58)))
        ship.record.previous = ShipTotals(
            voyages: voyages, hauled: hauled, revenue: revenue,
            net: Int(Int128(revenue) * Int128(9 + draw("margin", 23)) / 100)
        )
        let since = max(1, (100 - ship.condition) / 2)
        ship.record.survey = (returned ? "Lease return · " : "") +
            "\(work[draw("survey", work.count)]) · \(since) flights before first listing"
        return ship
    }
}
