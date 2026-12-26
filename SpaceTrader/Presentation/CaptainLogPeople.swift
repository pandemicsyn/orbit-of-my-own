import AppKit
import GameContent
import GameCore

/// The people a captain has heard from, built from the save each time the
/// log draws. Nothing here writes to the career: letters, decisions and
/// dates come from `CaptainRecord` and `CampaignRun` as they stand now.
///
/// Only the game's own personal arcs, resolved through `catalog.lives`,
/// speak as built-in people. Every other campaign is a guest: it gets its
/// own card keyed by pack, story and contact, a seal instead of a portrait
/// and its pack name, whatever it calls its contacts.
enum LogCast {
    /// The built-in arc for exactly this reference, or nil. A guest pack
    /// cannot install under the `orbit.` namespace, and a stale or forged
    /// revision under it never resolves here.
    static func lives(_ source: StoryReference, in catalog: GameCatalog) -> Campaign? {
        CaptainLives.owns(source) ? catalog.lives?.campaign(source) : nil
    }

    static func trusted(_ source: StoryReference, in catalog: GameCatalog) -> Bool {
        lives(source, in: catalog) != nil
    }

    /// The group a built-in correspondent belongs to: the official title of
    /// the license's own personal arc when that arc names them. Anyone else,
    /// and everyone for a license with no personal arc, writes from a port
    /// or desk, never under the title of a story this captain cannot play.
    static func circle(of contact: ContactID, catalog: GameCatalog, origin: CaptainOrigin?) -> LogPerson.Circle {
        guard let origin, let lives = catalog.lives, let arc = lives.campaign(for: origin),
              arc.contact(contact.rawValue) != nil,
              let index = lives.campaigns.firstIndex(where: { $0.id == arc.id }) else {
            return .desks
        }
        return .init(rank: index, title: arc.title)
    }

    static func person(_ correspondent: Correspondent, catalog: GameCatalog, origin: CaptainOrigin?) -> LogPerson {
        LogPerson(key: .builtIn(correspondent.id.rawValue), name: correspondent.name, role: correspondent.role,
                  circle: circle(of: correspondent.id, catalog: catalog, origin: origin),
                  portrait: correspondent.portrait.rawValue)
    }

    static func person(_ relationship: BuilderRelationship, catalog: GameCatalog) -> LogPerson {
        let contact = relationship.contact
        return LogPerson(key: .builtIn("builder." + contact.key), name: contact.name,
                         role: contact.role + " · " + relationship.builder.rawValue,
                         circle: .builders, portrait: "character.contact." + contact.key.lowercased())
    }

    /// A port desk that signs its own letters, drawn with that port's
    /// authority portrait, as the log has always shown it.
    static func desk(_ name: String, at port: StationID, catalog: GameCatalog) -> LogPerson {
        LogPerson(key: .builtIn("desk." + name), name: name, role: "Port desk · " + catalog.portName(port),
                  circle: .desks, portrait: catalog.stations[port]?.visualIdentity.authorityPortraitAssetName)
    }

    /// Who wrote a license-record entry. Nil for the captain's own entries
    /// and for notices no particular person signs.
    static func author(of moment: CaptainMoment, record: CaptainRecord, registry: MerchantRegistry,
                       catalog: GameCatalog) -> LogPerson? {
        if let yard = registry.builders.first(where: { $0.edition?.invitation == moment || $0.rungs.contains { $0.moment == moment } }) {
            return person(yard, catalog: catalog)
        }
        let origin = record.license.origin
        if let who = record.correspondent(for: moment, catalog: catalog) {
            return person(who, catalog: catalog, origin: origin)
        }
        guard let beat = registry.milestone(moment) else { return nil }
        if let who = Correspondent.cast.first(where: { $0.name == beat.message.from }) {
            return person(who, catalog: catalog, origin: origin)
        }
        return beat.authorityAt.map { desk(beat.message.from, at: $0, catalog: catalog) }
    }

    /// Who offers a private commission: its builder, or whoever wrote the
    /// letter that opened it.
    static func author(of job: CommissionDefinition, record: CaptainRecord, registry: MerchantRegistry,
                       catalog: GameCatalog) -> LogPerson? {
        if let yard = builder(of: job.id, registry: registry) { return person(yard, catalog: catalog) }
        if let who = author(of: job.unlockedBy, record: record, registry: registry, catalog: catalog) { return who }
        return Correspondent.cast.first { $0.name == job.sender }
            .map { person($0, catalog: catalog, origin: record.license.origin) }
    }

    static func builder(of commission: CaptainCommission, registry: MerchantRegistry) -> BuilderRelationship? {
        registry.builders.first { $0.edition?.commission == commission || $0.rungs.contains { $0.commission == commission } }
    }

    /// The card for one campaign contact. A built-in arc uses the game's
    /// own correspondent; a guest keeps its own name and pack, and never a
    /// built-in portrait or badge. Pass the captain's origin where the group
    /// is shown; without one a built-in contact files under Ports and desks.
    static func person(_ contact: String, in arc: Campaign, source: StoryReference,
                       catalog: GameCatalog, origin: CaptainOrigin? = nil) -> LogPerson {
        let named = arc.contact(contact)
        if lives(source, in: catalog) != nil {
            if let who = ContactID(rawValue: contact).correspondent {
                return person(who, catalog: catalog, origin: origin)
            }
            return LogPerson(key: .builtIn(contact), name: named?.name ?? contact, role: named?.role ?? arc.title,
                             circle: circle(of: ContactID(rawValue: contact), catalog: catalog, origin: origin),
                             portrait: nil)
        }
        let pack = catalog.contentPacks.first { $0.id == source.namespace && $0.revision == source.revision }
        return LogPerson(key: .guest(namespace: source.namespace, story: source.story, contact: contact),
                         name: named?.name ?? contact, role: named?.role ?? "Correspondent", circle: .guests,
                         portrait: nil, pack: pack?.title ?? source.namespace)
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
        /// Two stories in one pack may both name a contact `kit`; they are
        /// different people.
        case guest(namespace: String, story: String, contact: String)
    }

    /// A group of correspondents, in display order.
    struct Circle: Hashable, Comparable {
        let rank: Int
        let title: String

        static let builders = Circle(rank: 10, title: "Shipbuilders")
        static let desks = Circle(rank: 11, title: "Ports and desks")
        static let guests = Circle(rank: 20, title: "Story packs")

        static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.rank == rhs.rank ? lhs.title < rhs.title : lhs.rank < rhs.rank
        }
    }

    let key: Key
    var name: String
    var role: String
    var circle: Circle
    /// A portrait name to try. Guests never receive one.
    var portrait: String?
    /// The installed pack a guest wrote from. Nil for the game's own cast.
    var pack: String?
    var memories: [LogMemory] = []
    var waiting: Int = 0

    var id: String {
        switch key {
        case .builtIn(let id): "person." + id
        // Pack namespaces cannot contain "/", so the triple stays unique.
        case .guest(let namespace, let story, let contact): "guest." + namespace + "/" + story + "/" + contact
        }
    }

    var isGuest: Bool { pack != nil }
    var isBuilder: Bool { circle == .builders }

    var lastHeard: GameTime? { memories.map(\.at).max() }

    /// The name, with the pack for anyone outside the game's own cast.
    var signature: String {
        guard let pack else { return name }
        return name + "  ·  Story pack “" + pack + "”"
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

/// One bid in a request: its own customer and its posted terms.
struct LogBid: Identifiable, Equatable {
    let offer: FreightOffer
    let name: String
    let sender: LogPerson.Key?
    let senderName: String
    var id: String { offer.id }
}

/// Work someone is waiting on. Built from live state only.
struct LogRequest: Identifiable, Equatable {
    enum Source: Equatable {
        case campaign(run: String, step: String)
        case commission(CaptainCommission)
    }

    enum Kind: Equatable {
        /// One of the game's own personal arcs.
        case personal
        /// A campaign from an installed pack.
        case story
        /// Standing private work from a port contact or a family desk.
        case commission
        /// A shipbuilder's private work, listed on the Shipbuilders desk.
        case builder
    }

    let id: String
    let source: Source
    let kind: Kind
    let person: LogPerson.Key?
    let sender: String
    let title: String
    /// The letter that asked, for a campaign.
    let letter: String?
    let opened: GameTime?
    let bids: [LogBid]
    /// Absent for a commission, which waits until its loads are used.
    let deadline: GameTime?
    /// Set when the deadline has passed but the clock has not filed it yet.
    let lapsed: Bool
    /// The bid already signed and aboard, which the captain is carrying.
    var carrying: FreightOffer? = nil
    let warning: String?

    var offers: [FreightOffer] { bids.map(\.offer) }

    /// Still needs the captain: open, not lapsed and not already aboard.
    var needsAnswer: Bool { !lapsed && carrying == nil }
    var isCampaign: Bool { kind == .personal || kind == .story }
}

struct LogPort: Identifiable, Equatable {
    let id: StationID
    let deliveries: Int
    let firstVisit: GameTime?
    let home: Bool
}

struct CaptainLogPeople {
    let people: [LogPerson]
    /// Campaign letters still open, soonest deadline first, personal arcs
    /// ahead of installed packs.
    let waiting: [LogRequest]
    /// Private commissions open to this license, builders included.
    let commissions: [LogRequest]
    let standing: [LogPort]

    init(state: GameState, catalog: GameCatalog, record: CaptainRecord, registry: MerchantRegistry) {
        var cards: [LogPerson.Key: LogPerson] = [:]

        func enroll(_ person: LogPerson) -> LogPerson.Key {
            if cards[person.key] == nil { cards[person.key] = person }
            return person.key
        }

        for entry in record.log {
            guard let author = LogCast.author(of: entry.id, record: record, registry: registry, catalog: catalog)
            else { continue }
            let key = enroll(author)
            let note = record.message(entry.id, catalog: catalog)
            let sent = entry.id == .postcard
            cards[key]?.memories.append(LogMemory(id: "moment." + entry.id.rawValue, at: entry.at,
                                                  kind: sent ? .sent : .letter,
                                                  title: sent ? "You sent: " + note.subject : note.subject,
                                                  detail: note.text))
        }

        var requests: [LogRequest] = []
        for run in state.correspondence {
            guard let arc = catalog.campaign(run.source) else { continue }
            let personal = LogCast.trusted(run.source, in: catalog)

            func person(_ contact: String) -> LogPerson.Key {
                enroll(LogCast.person(contact, in: arc, source: run.source, catalog: catalog,
                                      origin: record.license.origin))
            }

            for visit in run.visits {
                guard let step = arc.step(visit.id) else { continue }
                let writer = person(step.sender)
                if let decision = visit.decision {
                    cards[writer]?.memories.append(LogMemory(id: "\(run.id)/\(visit.id)/letter", at: visit.openedAt,
                                                             kind: .letter, title: arc.title, detail: step.message))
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
                    // An open letter is shown once, as the request itself.
                    let bids = visit.offers.enumerated().map { index, offer in
                        let job = step.jobs.indices.contains(index) ? step.jobs[index] : nil
                        let key = job.map { person($0.sender) }
                        return LogBid(offer: offer, name: job?.name ?? offer.lane.name, sender: key,
                                      senderName: key.flatMap { cards[$0]?.name } ?? job?.sender ?? "")
                    }
                    let signed = state.activeJourney?.manifest.contract.flatMap { visit.offers.contains($0) ? $0 : nil }
                    let ask = LogRequest(
                        id: "\(run.id)/\(visit.id)", source: .campaign(run: run.id, step: visit.id),
                        kind: personal ? .personal : .story, person: writer,
                        sender: cards[writer]?.name ?? step.sender, title: arc.title, letter: step.message,
                        opened: visit.openedAt, bids: bids, deadline: visit.deadline,
                        lapsed: signed == nil && state.currentTime >= visit.deadline, carrying: signed,
                        warning: step.missed.industry.map { "If the deadline passes · " + $0.summary(in: catalog) })
                    if ask.needsAnswer { cards[writer]?.waiting += 1 }
                    requests.append(ask)
                }
            }
        }

        var standingWork: [LogRequest] = []
        for job in registry.commissions where job.available(to: record) {
            let author = LogCast.author(of: job, record: record, registry: registry, catalog: catalog)
            let key = author.map(enroll)
            let signed = state.activeJourney?.manifest.contract.flatMap { $0.commission == job.id ? $0 : nil }
            if signed == nil && catalog.evaluationClosed(job.id, on: state.currentTime) { continue }
            standingWork.append(LogRequest(
                id: "commission." + job.id.rawValue, source: .commission(job.id),
                kind: LogCast.builder(of: job.id, registry: registry) == nil ? .commission : .builder,
                person: key, sender: author?.name ?? job.sender,
                title: job.lanes.first?.name ?? "Private commission", letter: nil, opened: nil, bids: [],
                deadline: nil, lapsed: false, carrying: signed, warning: nil))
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
            if lhs.needsAnswer != rhs.needsAnswer { return lhs.needsAnswer }
            if lhs.kind != rhs.kind { return lhs.kind == .personal }
            switch (lhs.deadline, rhs.deadline) {
            case let (left?, right?): return left == right ? lhs.id < rhs.id : left < right
            default: return lhs.id < rhs.id
            }
        }
        commissions = standingWork
        standing = Self.standing(record: record, registry: registry, catalog: catalog)
    }

    func person(_ key: LogPerson.Key?) -> LogPerson? {
        key.flatMap { key in people.first { $0.key == key } }
    }

    /// Everything a person is waiting on: their letters and their own work.
    func requests(for key: LogPerson.Key) -> [LogRequest] {
        waiting.filter { $0.person == key } + commissions.filter { $0.person == key }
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
