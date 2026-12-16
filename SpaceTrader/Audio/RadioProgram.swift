import Foundation
import GameContent
import GameCore

extension RadioLibrary {
    func message(_ moment: CaptainMoment, origin: CaptainOrigin) -> RadioClip? {
        clips["story." + (moment == .licensed ? origin.rawValue : moment.rawValue)]
    }
}

enum RadioActivity: String, CaseIterable, Codable {
    case off = "Off", sparse = "Sparse", normal = "Normal", busy = "Busy"

    func interval(first: Bool, distant: Bool) -> TimeInterval {
        let range: ClosedRange<Double>
        switch self {
        case .off: return .infinity
        case .sparse: range = first ? 32...55 : 90...145
        case .normal: range = first ? 14...24 : 38...65
        case .busy: range = first ? 7...13 : 16...32
        }
        return Double.random(in: range) * (distant && !first ? 1.75 : 1)
    }
}

enum RadioCaptions: String, CaseIterable, Codable {
    case off = "Off", calls = "Calls", all = "All"
}

struct RadioSettings: Codable, Equatable {
    var voices: Float = 0.52
    var chatter: Float = 0.20
    var activity: RadioActivity = .normal
    var captions: RadioCaptions = .calls
}

extension PortInterior {
    var radioKey: String {
        switch self {
        case .ceres: "ceres"
        case .arcadia: "arcadia"
        case .gateway: "gateway"
        case .aerostat: "aerostat"
        case .helios: "helios"
        case .quiet: "quiet"
        case .freeport: "freeport"
        case .stillwater: "stillwater"
        case .farSound: "farSound"
        }
    }
}

/// Draw without replacement. The common decks belong to the whole career,
/// so the next port cannot echo the clearance just heard at the previous one.
struct RadioHistory: Codable {
    static func storageKey(for slot: CaptainSlot) -> String {
        "spaceTrader.radio.v1." + (slot.id?.uuidString ?? "original")
    }

    private var decks: [String: [Int]] = [:]
    private var recent: [String] = []
    private var news: [String] = []
    private(set) var heardPassengers: Set<Int> = []
    private var lastCabinDeparture: GameTime?
    private(set) var arrivals: [JourneyID: String] = [:]
    var heardClaim = false

    mutating func recordArrival(_ id: String, for journey: JourneyID, ledger: VoyageLedger) {
        // The ledger also retains receipts for loaded ships parked at other ports.
        let retained = Set(ledger.voyages.map(\.id))
        arrivals = arrivals.filter { retained.contains($0.key) }
        if retained.contains(journey) { arrivals[journey] = id }
    }

    mutating func portCall(_ port: PortInterior?, outbound: Bool) -> String {
        let phase = outbound ? "depart." : "arrive."
        let local = phase + (port?.radioKey ?? "shared")
        var pick = 0
        if port != nil {
            var deck = decks[local] ?? []
            if deck.isEmpty {
                // Zero means a relief controller. Five local calls and six
                // relief calls per visit cycle, with no long runs of either.
                var locals = Array(1...5)
                if decks[local] != nil {
                    // Avoid a repeat across the seam between two bags.
                    locals.sort { age(local + "." + String($0)) > age(local + "." + String($1)) }
                    locals.swapAt(0, Int.random(in: 0...1))
                }
                locals[1...].shuffle()
                deck = locals.enumerated().flatMap { index, number in
                    index == 0 || Bool.random() ? [number, 0] : [0, number]
                }
                deck.insert(0, at: Int.random(in: 1...deck.count))
            }
            pick = deck.removeFirst()
            decks[local] = deck
        }
        let key = phase + "shared"
        if pick != 0 { return remember(local + "." + String(pick)) }
        var shared = decks[key] ?? []
        if shared.isEmpty {
            shared = Array(1...12).shuffled()
            shared.sort { age(key + "." + String($0)) > age(key + "." + String($1)) }
        }
        let index = shared.removeFirst()
        decks[key] = shared
        return remember(key + "." + String(index))
    }

    private func age(_ key: String) -> Int {
        recent.firstIndex(of: key) ?? Int.max
    }

    @discardableResult
    mutating func remember(_ id: String) -> String {
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        recent = Array(recent.prefix(64))
        return id
    }

    mutating func choose(_ candidates: [String]) -> String? {
        guard let id = candidates.shuffled().max(by: { age($0) < age($1) }) else { return nil }
        return remember(id)
    }

    mutating func traffic(in regions: [String]) -> (id: String, reply: String?)? {
        let choices = regions.flatMap { region in
            [1, 3, 5, 6, 7, 8].map { "traffic.\(region).\($0)" }
        }
        guard let id = choose(choices) else { return nil }
        switch id.last {
        case "1": return (id, id.dropLast() + "2")
        case "3": return (id, id.dropLast() + "4")
        default: return (id, nil)
        }
    }

    mutating func passenger(on journey: ActiveJourney) -> PassengerProfile? {
        guard lastCabinDeparture != journey.departedAt else { return nil }
        let manifest = journey.manifest
        let leads = manifest.passengers?.booking.parties.map(\.lead) ?? []
        let privateFare = manifest.passenger
        guard let guest = PassengerProfile.all.filter({ profile in
            // A custom contract may borrow a portrait for another character.
            let aboard = leads.contains { $0.id == profile.id && $0.name == profile.name }
                || (privateFare?.portrait == profile.id && privateFare?.name == profile.name)
            return aboard && !heardPassengers.contains(profile.id)
        }).randomElement() else { return nil }
        heardPassengers.insert(guest.id)
        lastCabinDeparture = journey.departedAt
        return guest
    }

    mutating func dispatch(in state: GameState, near station: StationID) -> String? {
        guard let reports = state.world?.history else { return nil }
        for event in reports.reversed() {
            guard !news.contains(event.id), let clip = event.radioCall(at: state.currentTime, near: station)
            else { continue }
            news = Array(news.suffix(31)) + [event.id]
            return clip
        }
        return nil
    }
}

extension WorldEvent {
    func radioCall(at time: GameTime, near port: StationID) -> String? {
        // An imported plot can reuse the economic slot of a strike without
        // involving dock workers. Only identify stories we actually recorded.
        guard source?.isBundled != false, supplyProgram == nil, time >= announcedAt,
              affects(port), phase(at: time, port: port) == .active else { return nil }
        if kind == .storm {
            switch intensity?.split(separator: " ").first {
            case "C": return "wire.stormC"
            case "M": return "wire.stormM"
            case "X": return "wire.stormX"
            case "X+": return "wire.stormPlus"
            default: return nil
            }
        }
        return "wire." + kind.rawValue
    }
}

/// Derived from a single signed leg, including automatic connections. Waiting
/// at a gate is still a visit to a terminal, even when the ticket is paid.
struct RadioFlight {
    struct ID: Equatable {
        let from: StationID
        let to: StationID
        let departure: GameTime
    }

    let id: ID
    let remaining: Double
    let progress: Double
    let regions: [String]
    let liner: Bool
    let connection: Bool
    var near: StationID { progress < 0.5 ? id.from : id.to }
    var deep: Bool { (0.28...0.72).contains(progress) && id.from != id.to }

    init?(_ state: GameState, catalog: GameCatalog, rate: Double) {
        let end: GameTime
        if let p = state.passage, p.leg.departure <= state.currentTime {
            id = ID(from: p.leg.origin, to: p.leg.destination, departure: p.leg.departure)
            end = p.leg.arrival
        } else if let f = state.activeJourney {
            id = ID(from: f.origin, to: f.destination, departure: f.departedAt)
            end = f.arrivesAt
        } else if let b = state.beltFlight {
            id = ID(from: b.hub, to: b.hub, departure: b.departure)
            end = b.arrival
        } else { return nil }
        liner = state.passage != nil
        connection = state.passage.map { $0.legIndex < $0.ticket.connections.count } ?? false
        let left = max(0, Double(end.elapsedSeconds) - Double(state.currentTime.elapsedSeconds))
        remaining = left / max(1, rate)
        progress = max(0, 1 - left / max(1, Double(end.elapsedSeconds) - Double(id.departure.elapsedSeconds)))
        let endpoint = progress < 0.5 ? id.from : id.to
        let local: String
        switch catalog.stations[endpoint]?.interior {
        case .helios, .aerostat: local = "inner"
        case .gateway: local = catalog.stations[progress < 0.5 ? id.to : id.from]?.interior == .arcadia ? "express" : "inner"
        case .arcadia: local = "express"
        case .ceres, .quiet: local = "belt"
        case .freeport, .stillwater, .farSound: local = "outer"
        case nil: local = "common"
        }
        regions = (0.28...0.72).contains(progress) && id.from != id.to
            ? ["common", "deep"] : ["common", local]
    }
}
