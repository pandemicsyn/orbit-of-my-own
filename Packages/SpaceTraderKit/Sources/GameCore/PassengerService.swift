import Foundation

/// Starliners sell tickets to the captain. These routes sell passage on
/// the captain's own ship, independently of freight and warehouse stock.
public struct PassengerRoute: Codable, Equatable, Sendable {
    public enum Service: String, Codable, Sendable { case local, longRange }
    public let origin, destination: StationID
    public let service: Service
    public let fare, priorityDays, journeyDays: Int
    public let purpose: String
    public let shift: String

    public init(from: StationID, to: StationID, service: Service, fare: Int,
                priorityDays: Int, journeyDays: Int, purpose: String, shift: String) {
        origin = from
        destination = to
        self.service = service
        self.fare = fare
        self.priorityDays = priorityDays
        self.journeyDays = journeyDays
        self.purpose = purpose
        self.shift = shift
    }
}

public struct PassengerContact: Codable, Equatable, Sendable, Identifiable {
    public let id: Int
    public let name, role: String

    public init(id: Int, name: String, role: String) {
        self.id = id
        self.name = name
        self.role = role
    }
}

public struct PassengerNetwork: Codable, Equatable, Sendable {
    public let routes: [PassengerRoute]
    public let contacts: [PassengerContact]

    public init(routes: [PassengerRoute], contacts: [PassengerContact]) {
        self.routes = routes
        self.contacts = contacts
    }

    func validate(in catalog: GameCatalog) throws {
        let ports = Dictionary(grouping: routes, by: \.origin)
        guard Set(contacts.map(\.id)).count == contacts.count,
              contacts.allSatisfy({ $0.id >= 0 && !$0.name.isEmpty && !$0.role.isEmpty }),
              ports.values.allSatisfy({ lines in
                  lines.count <= contacts.count / 2 &&
                      Set(lines.map(\.destination)).count == lines.count
              }),
              routes.allSatisfy({ route in
                  route.origin != route.destination && catalog.stations[route.origin] != nil &&
                  catalog.stations[route.destination] != nil && (1...100_000).contains(route.fare) &&
                  (1...365).contains(route.priorityDays) && route.journeyDays > route.priorityDays &&
                  route.journeyDays <= 730 && !route.purpose.isEmpty && !route.shift.isEmpty
              }) else {
            throw CommandRejection(.invalidState, "Check passenger routes, fares and group contacts.")
        }
    }
}

/// The leader buys the whole party's passage. Splitting a crew is not an
/// option. Their cases take general hold space and have no resale value.
public struct PassengerParty: Codable, Equatable, Sendable, Identifiable {
    public let lead: PassengerContact
    public var id: Int { lead.id }
    public let purpose: String
    public let seats, baggage, fare, bonus: Int
    public let readyAt, boardBy: GameTime

    public func canBoard(at departure: GameTime) -> Bool { readyAt <= departure && departure <= boardBy }

    var valid: Bool {
        lead.id >= 0 && !lead.name.isEmpty && !purpose.isEmpty && (1...8).contains(seats)
            && (0...8).contains(baggage) && (1...2_000_000).contains(fare) && (0...fare).contains(bonus)
    }
}

/// All groups on one departure share a promised landing and priority cutoff.
/// Keeping the actual terms in the save protects an accepted flight from
/// a shift change, a new price or a different event at the other end.
public struct CabinReservation: Codable, Equatable, Sendable {
    public let origin, destination: StationID
    public let service: PassengerRoute.Service
    public let postedAt, closesAt, priorityBy, dueAt: GameTime
    public let parties: [PassengerParty]

    public var seats: Int { parties.reduce(0) { $0 + $1.seats } }
    public var baggage: Int { parties.reduce(0) { $0 + $1.baggage } }
    public var fare: Int { parties.reduce(0) { $0 + $1.fare } }
    public var bonus: Int { parties.reduce(0) { $0 + $1.bonus } }
    public var nextShift: GameTime { postedAt.addingDays(PassengerOffer.shiftDays) }
    public var readyAt: GameTime { parties.map(\.readyAt).max() ?? postedAt }
    public var partyIDs: Set<Int> { Set(parties.map(\.id)) }

    /// Nothing is debited or earned at check-in. Missing the connection
    /// returns the full fare to the group, with no charge to the captain.
    public func payout(at arrival: GameTime) -> Int {
        guard arrival <= dueAt else { return 0 }
        return fare + (arrival <= priorityBy ? bonus : 0)
    }

    func check(on hull: ShipHullDefinition, ship: ShipState, from port: StationID, to target: StationID,
               at departure: GameTime) throws {
        guard origin == port, destination == target, port != target,
              postedAt >= .zero, postedAt <= departure, departure <= closesAt,
              closesAt < dueAt, priorityBy > postedAt, priorityBy < dueAt,
              (1...PassengerOffer.partiesPerFlight).contains(parties.count),
              partyIDs.count == parties.count,
              parties.allSatisfy({ $0.valid && $0.readyAt >= postedAt && $0.canBoard(at: departure) }) else {
            throw CommandRejection(.offerUnavailable, "The group is unavailable for this departure. Review Cabin.")
        }
        guard seats <= hull.passengerSeats(on: ship), !hull.localServiceOnly || service == .local else {
            throw CommandRejection(.incompatibleHull, "Check the seats and service range of this ship.")
        }
    }
}

public struct PassengerFlight: Codable, Equatable, Sendable {
    public let booking: CabinReservation
    public let arrival: GameTime
    public var payout: Int { booking.payout(at: arrival) }
}

public struct PassengerOffer: Equatable, Sendable, Identifiable {
    static let partiesPerFlight = 3
    public static let shiftDays = 6
    public let route: PassengerRoute
    public let postedAt, nextShift, closesAt, priorityBy, dueAt: GameTime
    public let parties: [PassengerParty]
    public let news: String?
    public var id: StationID { route.destination }

    public func reserving(_ ids: Set<Int>) -> CabinReservation? {
        let selected = parties.filter { ids.contains($0.id) }
        guard !selected.isEmpty, selected.count == ids.count else { return nil }
        return .init(origin: route.origin, destination: route.destination, service: route.service,
                     postedAt: postedAt, closesAt: selected.map(\.boardBy).min() ?? closesAt, priorityBy: priorityBy, dueAt: dueAt, parties: selected)
    }
}

public extension GameState {
    /// The timetable and local shift set the demand, never the player's
    /// hull or wallet. Each contact appears at most once on a port's board.
    func passengerOffers(catalog: GameCatalog) -> [PassengerOffer] {
        guard let network = catalog.passengerNetwork, let origin = player.currentStation, !isTravelling,
              currentTime >= .zero, network.contacts.count >= PassengerOffer.partiesPerFlight else { return [] }
        let span = Int64(PassengerOffer.shiftDays) * CoreLoopCommandHandler.gameDaySeconds
        let cycle = currentTime.elapsedSeconds / span
        let start = GameTime(elapsedSeconds: cycle * span)
        let shift = start.addingDays(PassengerOffer.shiftDays)
        let rotation = origin.rawValue.utf8.reduce((worldSeed ?? 0) &+ UInt64(cycle) &* 31) {
            ($0 &* 33) &+ UInt64($1)
        }
        let taken = ledger.voyages.compactMap(\.manifest.passengers).map(\.booking)
            .filter { $0.origin == origin && $0.postedAt == start }
        let served = Set(taken.flatMap(\.partyIDs))
        let departures = network.routes.filter { $0.origin == origin }
        let localCount = departures.filter { $0.service == .local }.count
        // Every destination gets a solo traveller and a later shift. Assign
        // remaining contacts to today's crews without double-booking a lead.
        let crews = network.contacts.count - departures.count * 2
        guard crews >= 0 else { return [] }
        return departures.enumerated().compactMap { index, route in
            guard (1...100_000).contains(route.fare) else { return nil }
            let event = liveEvents.first { event in
                switch event.kind {
                case .festival, .migration, .convoy, .yard, .lift, .ice:
                    return [origin, route.destination].contains { port in
                        event.affects(port) && event.phase(at: currentTime, port: port) == .active
                    }
                default: return false
                }
            }
            let transfer = transfers(from: origin, catalog: catalog) ?? displacedCrew(at: origin, catalog: catalog)
            let hiring = crewCall(to: route.destination, catalog: catalog)
            let news = transfer ?? hiring ?? event?.headline
            let rush = news != nil
            let long = route.service == .longRange
            let seed = rotation &+ (UInt64(index) &* 17)
            let offset = Int(rotation % UInt64(network.contacts.count)) + index * 2 + min(index, crews)
            let demand = Int(seed % 4)
            let extra = Int((seed / 7) % 4)
            let crew = long ? 2 + demand : 1 + demand / 2
            let relief = long ? 1 + extra : 1 + extra / 2
            let sizes = [1, crew + (rush ? 1 : 0), relief + (rush ? 1 : 0)]
            // A quiet gate can have nobody ready for the return trip.
            // Preserve a port's only local connection for short-range ships.
            let quiet = !rush && (long || localCount > 1) && seed % 13 == 12
            let parties = sizes.enumerated().compactMap { slot, size -> PassengerParty? in
                if quiet && slot < 2 || index >= crews && slot == 1 { return nil }
                let contact = index >= crews && slot == 2 ? 1 : slot
                let lead = network.contacts[(offset + contact) % network.contacts.count]
                guard !served.contains(lead.id) else { return nil }
                let label = slot < 2 ? (transfer ?? hiring ?? (slot == 0 ? lead.role : route.purpose)) : route.shift
                // Solo travelers only need a carry-on. Some crews share a
                // tool case. Others need the freight rack to fit everyone.
                let shared = size >= 3 && (seed / 5 + UInt64(slot)) % 3 != 0
                let baggage = slot == 0 ? 0 : size - (shared ? 1 : 0) + (slot == 1 && seed % 3 == 0 ? 1 : 0)
                let earlyOnly = slot < 2 && Int((seed / 13) % 4) == slot
                let last = earlyOnly ? GameTime(elapsedSeconds: shift.elapsedSeconds - 1) : shift.addingDays(1)
                let percent = 95 + Int((seed / 11) % 11) + (rush ? 12 : 0) + (slot == 0 ? 15 : 0) + (earlyOnly ? 18 : 0)
                let fare = route.fare * size * percent / 100
                return PassengerParty(lead: lead, purpose: label, seats: size, baggage: baggage,
                                      fare: fare, bonus: fare / 4, readyAt: slot == 2 ? shift : start, boardBy: last)
            }
            guard !parties.isEmpty else { return nil }
            return PassengerOffer(route: route, postedAt: start, nextShift: shift, closesAt: shift.addingDays(1),
                                  priorityBy: start.addingDays(route.priorityDays), dueAt: start.addingDays(route.journeyDays),
                                  parties: parties, news: news)
        }
    }

    /// Published demand at all gates, including next-shift parties. Exclude
    /// the captain's personal bookings so remote clients cannot follow a
    /// particular ship from a missing party or the order of these rows.
    func publicPassengerDemand(catalog: GameCatalog) -> [PassengerOffer] {
        var gate = self
        gate.ledger = VoyageLedger()
        gate.activeJourney = nil
        gate.beltFlight = nil
        gate.passage = nil
        return catalog.stations.keys.sorted { $0.rawValue < $1.rawValue }.flatMap { port in
            gate.player.currentStation = port
            return gate.passengerOffers(catalog: catalog)
        }
    }

    /// A booking is signed against today's published terms. A scheduled
    /// departure on the next shift keeps those terms, even after a refresh.
    func checkPassengerOffer(_ booking: CabinReservation, catalog: GameCatalog) throws {
        guard let offer = passengerOffers(catalog: catalog).first(where: { $0.id == booking.destination }),
              offer.reserving(booking.partyIDs) == booking else {
            throw CommandRejection(.offerUnavailable, "Bookings have changed. Open Cabin to review the new groups.")
        }
    }

    /// Crane crews handle the checked bags. The gate crew can still load
    /// one unit by hand, and travelers with only carry-ons can still fly.
    func passengerBaggageLimit(at departure: GameTime, catalog: GameCatalog) -> Int {
        guard let port = player.currentStation, let ship = player.boardedShip else { return 0 }
        let free = catalog.availableVolume(on: ship)
        let strike = liveEvents.contains {
            $0.kind == .strike && $0.affects(port) && $0.phase(at: departure, port: port) == .active
        }
        return strike ? min(free, 1) : free
    }

    func checkBoarding(_ booking: CabinReservation, on ship: ShipState, to destination: StationID,
                       at departure: GameTime, catalog: GameCatalog) throws {
        guard let port = player.currentStation, let hull = catalog.hulls[ship.hull] else {
            throw CommandRejection(.wrongStation, "Dock and board a ship before taking passengers.")
        }
        try booking.check(on: hull, ship: ship, from: port, to: destination, at: departure)
        guard catalog.availableVolume(on: ship) >= booking.baggage else {
            throw CommandRejection(.cargoFull, "Leave \(holdUnits(booking.baggage)) free here for the group’s luggage.")
        }
        guard booking.baggage <= passengerBaggageLimit(at: departure, catalog: catalog) else {
            throw CommandRejection(.offerUnavailable, "Dock strike · the gate can check only one hold unit. Try a smaller party.")
        }
    }
}
