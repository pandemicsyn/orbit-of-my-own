import Foundation
import OrbitalMechanics

/// Physical location of an owned vessel, independent of a passenger ticket.
/// The active captain can be aboard, at the gate or at another port entirely.
public enum VesselPosition: Equatable, Sendable {
    case docked(StationID)
    case transfer(ActiveJourney)
    case belt(BeltShift)

    public var station: StationID? {
        if case .docked(let port) = self { return port }
        return nil
    }
}

public extension GameState {
    func position(of id: ShipID) -> VesselPosition? {
        guard player.ownedShips[id]?.id == id else { return nil }
        if let flight = activeJourney, flight.ship == id { return .transfer(flight) }
        if let shift = beltFlight, shift.ship == id { return .belt(shift) }
        return player.location(of: id).map(VesselPosition.docked)
    }
}

extension ShipState {
    /// The caller has authorized any fuel purchase or sponsorship. A flight
    /// locks its own cargo, intercept and remaining fuel once at dispatch.
    mutating func launch(_ quote: TransferQuote, manifest: FlightManifest) -> ActiveJourney {
        let origin = StationID(rawValue: quote.origin.rawValue)
        let destination = StationID(rawValue: quote.destination.rawValue)
        let departure = GameTime(elapsedSeconds: quote.departureElapsedSeconds)
        let journeyID = JourneyID(rawValue: [
            "journey", String(departure.elapsedSeconds), id.rawValue,
            origin.rawValue, destination.rawValue, quote.burnProfile.rawValue,
        ].joined(separator: ":"))
        fuel = quote.projectedArrivalFuel
        fuelPurchasesAtPort = 0
        berth = nil
        return ActiveJourney(
            ship: id, origin: origin, destination: destination, departedAt: departure,
            arrivesAt: GameTime(elapsedSeconds: quote.arrivalElapsedSeconds),
            id: journeyID, burnProfile: quote.burnProfile, fuelCommitted: quote.fuelRequired,
            projectedArrivalFuel: fuel, phaseErrorRadians: quote.phaseErrorRadians,
            alignment: quote.alignment, manifest: manifest
        )
    }
}

/// The physical effects of an intercept are local to one vessel and one
/// warehouse. Neither a wallet nor the player's position is needed here.
struct VesselArrival {
    let vessel: ShipState
    let market: MarketState
    let receipt: VoyageReceipt
    let delivered: FreightOffer?
    /// Through freight due here and paid on its signed terms.
    let deliveredThrough: [(job: Consignment, sale: CargoSale)]
    /// Through freight due here that this warehouse cannot take.
    let refusedThrough: [Consignment]

    init(_ journey: ActiveJourney, vessel: ShipState, market: MarketState, catalog: GameCatalog) throws {
        guard vessel.id == journey.ship, market.station == journey.destination,
              market.lastUpdatedAt == journey.arrivesAt else {
            throw CommandRejection(.invalidState, "The ship and receiving warehouse do not match the flight.")
        }
        var ship = vessel
        var stock = market
        var receipt = VoyageReceipt(journey: journey)
        let volume = try checkedCredits(Int128(catalog.checkedVolume(of: ship)) + Int128(journey.manifest.sealedUnits))
        if let sale = try stock.deliver(journey.manifest.contract, from: &ship, catalog: catalog) {
            try receipt.record(sale)
            delivered = journey.manifest.contract
        } else {
            delivered = nil
        }
        // Signed through freight for this buyer settles after the direct job,
        // each on its own frozen terms. Lots for other ports stay aboard.
        var through: [(job: Consignment, sale: CargoSale)] = [], refused: [Consignment] = []
        for item in ship.consignments where item.destination == journey.destination && journey.arrivesAt <= item.dueAt {
            if let sale = try stock.receive(item, from: &ship, catalog: catalog) {
                try receipt.recordThrough(sale, for: item)
                ship.consignments.removeAll { $0.id == item.id }
                through.append((item, sale))
            } else {
                refused.append(item)
            }
        }
        deliveredThrough = through
        refusedThrough = refused
        // Signed lots for later buyers pass through this port untouched.
        let onward = Set(ship.consignments.filter { $0.destination != journey.destination }.map(\.id))
        var onwardCost: [CommodityID: Int] = [:]
        receipt.recordOnward(ship.lots.reduce(into: [:]) { units, lot in
            if let id = lot.consignment, onward.contains(id) {
                units[lot.commodity, default: 0] += lot.quantity
                onwardCost[lot.commodity] = Int(clamping: Int128(onwardCost[lot.commodity, default: 0])
                                                + Int128(lot.quantity) * Int128(lot.unitCost))
            }
        }, cost: onwardCost)
        try ship.logArrival(receipt, volume: volume)
        receipt.inspection = .init(name: ship.displayName, registration: ship.registration,
                                   condition: ship.condition, wear: vessel.condition - ship.condition)
        self.vessel = ship
        self.market = stock
        self.receipt = receipt
    }
}

extension ActiveJourney {
    /// Save restoration and live advancement validate the signed manifest
    /// against this vessel without recomputing a booked intercept.
    func validate(vessel ship: ShipState, at currentTime: GameTime, catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The ship and its voyage disagree.")
        if let flight = manifest.passengers {
            let booking = flight.booking
            guard let hull = catalog.hulls[ship.hull],
                  !manifest.sponsored, manifest.contract?.lane.exclusiveCabin != true,
                  flight.arrival == arrivesAt, arrivesAt <= booking.dueAt else { throw invalid }
            try booking.check(on: hull, ship: ship, from: origin, to: destination, at: departedAt)
        }
        guard ship.id == self.ship, ship.berth == nil, !id.rawValue.isEmpty,
              departedAt >= .zero, departedAt <= currentTime, currentTime < arrivesAt,
              origin != destination, phaseErrorRadians.isFinite,
              catalog.stations[origin]?.id == origin,
              catalog.stations[destination]?.id == destination,
              fuelCommitted > 0, ship.fuel >= 0, projectedArrivalFuel == ship.fuel,
              Int128(ship.fuel) + Int128(fuelCommitted) <= Int128(ship.fuelCapacity),
              (try? catalog.checkedVolume(of: ship)) != nil,
              catalog.availableVolume(on: ship) >= manifest.sealedUnits,
              (try? ship.manifest()) == manifest.cargo,
              !manifest.sponsored || manifest.contract == nil,
              manifest.contract.map({ $0.origin == origin && $0.destination == destination }) ?? true
        else { throw invalid }
    }
}
