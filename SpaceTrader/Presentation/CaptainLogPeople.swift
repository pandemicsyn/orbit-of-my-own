import AppKit
import GameContent
import GameCore

/// The people a captain has heard from, built from the save each time the
/// log draws. Nothing here writes to the career: letters, decisions and
/// dates come from `CaptainRecord` and `CampaignRun` as they stand now.
///
/// Only the game's own story pack can speak as a built-in person. Any other
/// pack gets its own card, its own seal and its pack name, whatever it calls
/// its contacts.
enum LogCast {
    /// The built-in correspondence pack. External packs cannot use an
    /// `orbit.` namespace, so a guest can never arrive under this name.
    static let trustedNamespace = "orbit.lives"

    static let family = ["dad", "kit", "rue"]
    static let watch = ["tamsin", "del", "ada"]
    static let belt = ["ren", "luz", "imani"]
    static let builders = ["kite", "meridian", "caldera", "pelagic"]

    static func trusted(_ source: StoryReference, in catalog: GameCatalog) -> Bool {
        source.namespace == trustedNamespace && catalog.contentPacks.contains {
            $0.id == source.namespace && $0.revision == source.revision && $0.isBundled
        }
    }

    static func circle(builtIn id: String) -> LogPerson.Circle {
        if family.contains(id) { return .family }
        if watch.contains(id) { return .watch }
        if belt.contains(id) { return .belt }
        if builders.contains(id) { return .builder }
        return .port
    }

    /// Portrait asset for a built-in person. Imani keeps the Ceres trade
    /// authority's existing portrait. Art can arrive after the code: the
    /// view checks `ContactArt.available` and falls back to a seal.
    static func portrait(builtIn id: String, catalog: GameCatalog, registry: MerchantRegistry) -> String? {
        switch id {
        case "imani": return "character.ceres.trade-authority"
        case "finch", "rook":
            // The milestone's own desk, as the log has always shown it.
            let moment: CaptainMoment = id == "finch" ? .finch : .rook
            return registry.milestone(moment)?.authorityAt
                .flatMap { catalog.stations[$0]?.visualIdentity.authorityPortraitAssetName }
        default:
            let known = family + watch + belt + builders
            return known.contains(id) ? "character.contact." + id.lowercased() : nil
        }
    }

    /// Who wrote a license milestone. Nil means the captain's own entry or
    /// a port notice that belongs to no one in particular.
    static func author(of moment: CaptainMoment, origin: CaptainOrigin) -> String? {
        switch moment {
        case .licensed:
            switch origin {
            case .ownName: "dad"
            case .offWatch: "tamsin"
            case .beltRat: "imani"
            case .corporate: "meridian"
            case .courier: "dispatch"
            case .dockworker: "fitting"
            }
        case .postcard: "tamsin"
        case .firstInvoice, .family, .helpedFamily: "dad"
        case .repaired, .vale, .lastAllotment: "imani"
        case .finch: "finch"
        case .rook, .deliveredSpares: "rook"
        default: nil
        }
    }

    static func author(of commission: CaptainCommission) -> String? {
        switch commission {
        case .vale: "imani"
        case .finch: "finch"
        case .rook: "rook"
        case .family: "dad"
        default: nil
        }
    }

    /// The card for one campaign contact, for a face in the Inbox. A guest
    /// keeps its own name and pack, and never a built-in portrait.
    static func person(_ contact: String, in arc: Campaign, source: StoryReference,
                       catalog: GameCatalog) -> LogPerson {
        let named = arc.contact(contact)
        if trusted(source, in: catalog) {
            let names = fallback(contact)
            return LogPerson(key: .builtIn(contact), name: named?.name ?? names.name, role: named?.role ?? names.role,
                             circle: circle(builtIn: contact),
                             portrait: catalog.registry.flatMap { portrait(builtIn: contact, catalog: catalog, registry: $0) })
        }
        let pack = catalog.contentPacks.first { $0.id == source.namespace && $0.revision == source.revision }
        return LogPerson(key: .guest(namespace: source.namespace, contact: contact), name: named?.name ?? contact,
                         role: named?.role ?? "Correspondent", circle: .guest, portrait: nil,
                         pack: pack?.title ?? source.namespace)
    }

    /// Names to use before the built-in pack introduces someone itself.
    static func fallback(_ id: String) -> (name: String, role: String) {
        switch id {
        case "dad": ("Family channel", "Your family’s two freighters")
        case "tamsin": ("Tamsin", "The old watch · Terran Navy")
        case "imani": ("Imani Vale", "Water allocation · Ceres")
        case "finch": ("Elara Finch", "Express mail · Earth-Luna")
        case "rook": ("Cassian Rook", "Director · Arcadia, Mars")
        case "meridian": ("Meridian Freight", "Your old dealer desk")
        case "dispatch": ("Dispatch desk", "Relay mail · inner worlds")
        case "fitting": ("Fitting crew", "Utility racks · shop rate")
        default: (id.capitalized, "Correspondent")
        }
    }
}

/// Asset catalogs are checked once per name, so a portrait that has not
/// shipped yet draws a seal instead of an empty frame.
@MainActor
enum ContactArt {
    private static var known: [String: Bool] = [:]

    static func available(_ name: String?) -> String? {
        guard let name else { return nil }
        if let hit = known[name] { return hit ? name : nil }
        let found = NSImage(named: name) != nil
        known[name] = found
        return found ? name : nil
    }
}

struct LogPerson: Identifiable, Equatable {
    enum Key: Hashable {
        case builtIn(String)
        case guest(namespace: String, contact: String)
    }

    enum Circle: Int, Comparable {
        case family, watch, belt, builder, port, guest

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

        var title: String {
            switch self {
            case .family: "Family"
            case .watch: "The old watch"
            case .belt: "Belt dispatch"
            case .builder: "Shipbuilders"
            case .port: "Ports and desks"
            case .guest: "Story packs"
            }
        }
    }

    let key: Key
    var name: String
    var role: String
    var circle: Circle
    /// A portrait name to try. Guests never receive one.
    var portrait: String?
    /// The installed pack a guest wrote from.
    var pack: String?
    var memories: [LogMemory] = []
    var waiting: Int = 0

    var id: String {
        switch key {
        case .builtIn(let id): "person." + id
        // Pack namespaces cannot contain "/", so the pair stays unique.
        case .guest(let namespace, let contact): "guest." + namespace + "/" + contact
        }
    }

    var lastHeard: GameTime? { memories.map(\.at).max() }

    /// The name, with the pack for anyone outside the game's own cast.
    var signature: String {
        guard let pack else { return name }
        return name + "  ·  " + pack
    }

    /// The same, without repeating a title shown beside it. A guest is
    /// always marked as a story pack.
    func signature(beside title: String) -> String {
        guard let pack else { return name }
        return name + "  ·  " + (pack == title ? "Story pack" : pack)
    }
}

/// One thing a person remembers: a letter, or what the captain did about it.
struct LogMemory: Identifiable, Equatable {
    enum Kind: Equatable { case letter, delivered, declined, missed, sent }

    let id: String
    let at: GameTime
    let kind: Kind
    let title: String
    let detail: String
}

/// Work someone is waiting on. Built from live state only.
struct LogRequest: Identifiable, Equatable {
    enum Source: Equatable {
        case campaign(run: String, step: String)
        case commission(CaptainCommission)
    }

    let id: String
    let source: Source
    let person: LogPerson.Key?
    let sender: String
    let title: String
    let offers: [FreightOffer]
    /// Absent for a commission, which waits until its loads are used.
    let deadline: GameTime?
    /// Set when the deadline has passed but the clock has not filed it yet.
    let lapsed: Bool
    /// The bid already signed and aboard, which the captain is carrying.
    var carrying: FreightOffer? = nil
    let stakes: [String]
    let warning: String?

    /// Still needs the captain: open, not lapsed and not already aboard.
    var needsAnswer: Bool { !lapsed && carrying == nil }
}

struct LogPort: Identifiable, Equatable {
    let id: StationID
    let deliveries: Int
    let firstVisit: GameTime?
    let home: Bool
}

struct CaptainLogPeople {
    let people: [LogPerson]
    let waiting: [LogRequest]
    let standing: [LogPort]

    init(state: GameState, catalog: GameCatalog, record: CaptainRecord, registry: MerchantRegistry) {
        var cards: [LogPerson.Key: LogPerson] = [:]
        let origin = record.license.origin

        func builtIn(_ id: String) -> LogPerson.Key {
            let key = LogPerson.Key.builtIn(id)
            if cards[key] == nil {
                let names = LogCast.fallback(id)
                cards[key] = LogPerson(key: key, name: names.name, role: names.role,
                                       circle: LogCast.circle(builtIn: id),
                                       portrait: LogCast.portrait(builtIn: id, catalog: catalog, registry: registry))
            }
            return key
        }

        for entry in record.log {
            guard let author = LogCast.author(of: entry.id, origin: origin) else { continue }
            let key = builtIn(author)
            let note = record.message(entry.id, catalog: catalog)
            let kind: LogMemory.Kind = entry.id == .postcard ? .sent : .letter
            cards[key]?.memories.append(LogMemory(id: "moment." + entry.id.rawValue, at: entry.at, kind: kind,
                                                  title: note.subject, detail: note.text))
        }

        var requests: [LogRequest] = []
        for run in state.correspondence {
            guard let arc = catalog.campaign(run.source) else { continue }
            let trusted = LogCast.trusted(run.source, in: catalog)
            let packTitle = catalog.contentPacks.first {
                $0.id == run.source.namespace && $0.revision == run.source.revision
            }?.title ?? run.source.namespace

            func person(_ contact: String) -> LogPerson.Key {
                if trusted {
                    let key = builtIn(contact)
                    if let named = arc.contact(contact) {
                        cards[key]?.name = named.name
                        cards[key]?.role = named.role
                    }
                    return key
                }
                let key = LogPerson.Key.guest(namespace: run.source.namespace, contact: contact)
                if cards[key] == nil {
                    let named = arc.contact(contact)
                    cards[key] = LogPerson(key: key, name: named?.name ?? contact, role: named?.role ?? "Correspondent",
                                           circle: .guest, portrait: nil, pack: packTitle)
                }
                return key
            }

            for visit in run.visits {
                guard let step = arc.step(visit.id) else { continue }
                let writer = person(step.sender)
                cards[writer]?.memories.append(LogMemory(id: "\(run.id)/\(visit.id)/letter", at: visit.openedAt,
                                                         kind: .letter, title: arc.title, detail: step.message))
                if let decision = visit.decision {
                    guard let outcome = decision.outcome(in: step) else { continue }
                    let job = step.jobs.first { $0.id == decision.job }
                    let kind: LogMemory.Kind = switch decision.reason {
                    case .delivered: .delivered
                    case .declined: .declined
                    case .missed: .missed
                    }
                    let title = switch decision.reason {
                    case .delivered: "Delivered " + (job?.name ?? "the job")
                    case .declined: visit.offers.count > 1 ? "Declined both bids" : "Declined"
                    case .missed: "Deadline passed"
                    }
                    let memory = LogMemory(id: "\(run.id)/\(visit.id)/answer", at: decision.at, kind: kind,
                                           title: title, detail: outcome.message)
                    let answerer = job.map { person($0.sender) } ?? writer
                    cards[answerer]?.memories.append(memory)
                    if answerer != writer { cards[writer]?.memories.append(memory) }
                } else {
                    let ask = Self.request(run: run, visit: visit, step: step, arc: arc, writer: writer,
                                           name: cards[writer]?.name ?? step.sender, state: state, catalog: catalog)
                    if ask.needsAnswer { cards[writer]?.waiting += 1 }
                    requests.append(ask)
                }
            }
        }

        for job in registry.commissions where job.available(to: record) {
            let key = LogCast.author(of: job.id).map(builtIn)
            let signed = state.activeJourney?.manifest.contract.flatMap { $0.commission == job.id ? $0 : nil }
            if let key, signed == nil { cards[key]?.waiting += 1 }
            requests.append(LogRequest(
                id: "commission." + job.id.rawValue, source: .commission(job.id), person: key,
                sender: key.flatMap { cards[$0]?.name } ?? job.sender,
                title: job.lanes.first?.name ?? "Private commission", offers: [], deadline: nil, lapsed: false,
                carrying: signed, stakes: [], warning: nil))
        }

        people = cards.values.map { card in
            var card = card
            // Newest first. On the same date an answer follows its letter.
            card.memories = card.memories.enumerated().sorted { lhs, rhs in
                lhs.element.at == rhs.element.at ? lhs.offset > rhs.offset : lhs.element.at > rhs.element.at
            }.map(\.element)
            return card
        }.sorted { lhs, rhs in
            if lhs.waiting > 0 && rhs.waiting == 0 { return true }
            if rhs.waiting > 0 && lhs.waiting == 0 { return false }
            if lhs.circle != rhs.circle { return lhs.circle < rhs.circle }
            let left = lhs.lastHeard ?? .zero, right = rhs.lastHeard ?? .zero
            return left == right ? lhs.id < rhs.id : left > right
        }
        waiting = requests.sorted { lhs, rhs in
            switch (lhs.deadline, rhs.deadline) {
            case let (left?, right?): left == right ? lhs.id < rhs.id : left < right
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): lhs.id < rhs.id
            }
        }
        standing = Self.standing(record: record, registry: registry, catalog: catalog)
    }

    func person(_ key: LogPerson.Key?) -> LogPerson? {
        key.flatMap { key in people.first { $0.key == key } }
    }

    /// Each open bid with its pay, the bid it would close and the change it
    /// sets off. The words of an outcome stay sealed until it happens.
    private static func request(run: CampaignRun, visit: CampaignRun.Visit, step: Campaign.Step, arc: Campaign,
                                writer: LogPerson.Key, name: String, state: GameState,
                                catalog: GameCatalog) -> LogRequest {
        var stakes: [String] = []
        for (index, offer) in visit.offers.enumerated() {
            var line = "\(offer.lane.name) · \(offer.lane.payment.credits)"
            if step.jobs.indices.contains(index), let change = step.jobs[index].delivered.industry {
                line += " · " + change.summary(in: catalog)
            }
            if let rival = visit.offers.first(where: { $0.id != offer.id }) {
                line += " · closes “\(rival.lane.name)”"
            }
            stakes.append(line)
        }
        let signed = state.activeJourney?.manifest.contract.flatMap { visit.offers.contains($0) ? $0 : nil }
        return LogRequest(
            id: "\(run.id)/\(visit.id)", source: .campaign(run: run.id, step: visit.id), person: writer,
            sender: name, title: arc.title, offers: visit.offers, deadline: visit.deadline,
            lapsed: signed == nil && state.currentTime >= visit.deadline, carrying: signed, stakes: stakes,
            warning: step.missed.industry.map { "If the deadline passes · " + $0.summary(in: catalog) })
    }

    /// Home ports first, in registry order, then every other port the
    /// captain has reached or delivered to, however far out.
    static func standing(record: CaptainRecord, registry: MerchantRegistry, catalog: GameCatalog) -> [LogPort] {
        let deliveries = record.deliveries
        let homes = registry.homes.filter { catalog.stations[$0] != nil }
        let further = Set(record.visits.keys).union(deliveries.keys)
            .subtracting(homes).filter { catalog.stations[$0] != nil }
            .sorted { (catalog.portName($0), $0.rawValue) < (catalog.portName($1), $1.rawValue) }
        return (homes + further).map { port in
            LogPort(id: port, deliveries: deliveries[port, default: 0], firstVisit: record.visits[port],
                    home: homes.contains(port))
        }
    }
}
