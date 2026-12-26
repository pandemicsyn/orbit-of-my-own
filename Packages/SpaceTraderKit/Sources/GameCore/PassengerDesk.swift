import Foundation
import OrbitalMechanics

/// Compare departures on a single set of published terms. Both choices
/// use the live tank, current cargo and the weight of the actual group.
public struct PassengerDeparture: Sendable, Identifiable {
    public let offer: PassengerOffer
    public let now: LoadPlan?
    public let nextShift: LoadPlan?
    public var id: StationID { offer.id }

    public var best: LoadPlan? {
        [now, nextShift].compactMap { $0 }.max(by: PassengerDesk.prefersSecond)
    }
}

public struct PassengerDesk: Sendable {
    public let state: GameState
    public let catalog: GameCatalog
    public let planner: GameTransferPlanner
    public let offers: [PassengerOffer]
    public let capacity: Int
    public let hold: Int

    public init(state: GameState, catalog: GameCatalog, planner: GameTransferPlanner) {
        self.state = state
        self.catalog = catalog
        self.planner = planner
        let ship = state.player.boardedShip
        let model = ship.flatMap { catalog.hulls[$0.hull] }
        capacity = ship.flatMap { model?.passengerSeats(on: $0) } ?? 0
        hold = ship.map { catalog.availableVolume(on: $0) } ?? 0
        offers = capacity == 0 ? [] : state.passengerOffers(catalog: catalog).filter {
            model?.localServiceOnly != true || $0.route.service == .local
        }
    }

    public var departures: [PassengerDeparture] {
        offers.map { offer in
            PassengerDeparture(offer: offer, now: best(for: offer, at: state.currentTime),
                               nextShift: best(for: offer, at: offer.nextShift))
        }.sorted { a, b in
            guard let x = a.best, let y = b.best else { return a.best != nil }
            return Self.prefersSecond(y, x)
        }
    }

    public func plan(_ booking: CabinReservation, departing at: GameTime, burn: BurnProfile) throws -> LoadPlan {
        guard let ship = state.player.boardedShip, at >= state.currentTime else {
            throw CommandRejection(.wrongStation, "Board a ship and choose a current departure.")
        }
        guard offers.first(where: { $0.id == booking.destination })?.reserving(booking.partyIDs) == booking else {
            throw CommandRejection(.offerUnavailable, "Bookings have changed. Open Cabin to review the new groups.")
        }
        try state.checkBoarding(booking, on: ship, to: booking.destination, at: at, catalog: catalog)
        let quote = try planner.quote(destination: booking.destination, burnProfile: burn, ship: ship.id, state: state,
                                      catalog: catalog, departure: at, searchForWindow: false, cabin: booking)
        guard quote.withinTank else {
            throw CommandRejection(.insufficientFuel, "Needs \(quote.fuelRequired) fuel · \(ship.fuelCapacity) tank. Try a slower burn or a smaller party.")
        }
        let forecast = try state.forecast(quote, catalog: catalog, cabin: booking, keepCargo: true)
        return LoadPlan(purchases: [], forecast: forecast, affordable: forecast.topUpCost <= state.player.credits,
                        spareCargo: .keep, cashAfterPurchases: state.player.credits)
    }

    /// Use the same ranking for a hand-picked party as for a suggested load.
    public func best(for booking: CabinReservation, at departure: GameTime, burns: [BurnProfile]? = nil) -> LoadPlan? {
        guard let ship = state.player.boardedShip, let hull = catalog.hulls[ship.hull] else { return nil }
        return (burns ?? hull.burns).compactMap {
            try? plan(booking, departing: departure, burn: $0)
        }.max(by: Self.prefersSecond)
    }

    /// At most three indivisible groups. A lighter load may reach an
    /// earlier connection, use less fuel, or unlock a faster burn.
    public func combinations(for offer: PassengerOffer, at departure: GameTime) -> [CabinReservation] {
        let groups = offer.parties.filter { $0.canBoard(at: departure) }
        let room = state.passengerBaggageLimit(at: departure, catalog: catalog)
        return (1..<(1 << groups.count)).compactMap { bits -> CabinReservation? in
            let ids = groups.indices.compactMap { bits & (1 << $0) == 0 ? nil : groups[$0].id }
            guard let booking = offer.reserving(Set(ids)), booking.seats <= capacity, booking.baggage <= room else { return nil }
            return booking
        }.sorted { $0.fare > $1.fare }
    }

    public func best(for offer: PassengerOffer, at departure: GameTime, burns: [BurnProfile]? = nil) -> LoadPlan? {
        combinations(for: offer, at: departure).compactMap {
            best(for: $0, at: departure, burns: burns)
        }.max(by: Self.prefersSecond)
    }

    fileprivate static func prefersSecond(_ a: LoadPlan, _ b: LoadPlan) -> Bool {
        if a.affordable != b.affordable { return b.affordable }
        if a.forecast.net < 0 && b.forecast.net < 0 { return a.forecast.net < b.forecast.net }
        return a.forecast.ratePerDay < b.forecast.ratePerDay
    }
}
