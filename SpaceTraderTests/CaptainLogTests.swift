import AppKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private struct LogClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

/// Memory only: the test career never reaches the player's saves.
private final class LogLedger: GameSaveRepository, @unchecked Sendable {
    var checkpoint: SaveEnvelope?
    func load() throws -> SaveLoadResult { checkpoint.map { .loaded($0) } ?? .missing }
    func archiveRejectedSave() throws {}
    func save(_ envelope: SaveEnvelope) throws { checkpoint = envelope }
}

@MainActor
private final class LogProbe {
    var closed = 0
    var opened: [String] = []
    var built: [ObjectIdentifier] = []
    func build(_ store: GameStore) -> Bool { built.append(ObjectIdentifier(store)); return true }
}

/// The captain's log reads letters, people and standing from the save. It
/// never writes beyond marking mail read, and a guest pack can never speak
/// as one of the game's own people.
@MainActor @Suite(.serialized)
struct CaptainLogTests {
    private typealias Object = [String: Any]

    private func signed(_ origin: CaptainOrigin) throws -> GameStore {
        let store = GameStore(scenario: GameContent.newCareer, repository: nil, clock: LogClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        let registry = try #require(store.catalog.registry)
        var license = registry.draft()
        license.origin = origin
        if origin == .offWatch { license.home = registry.earth }
        try #require(store.send(.signLicense(license)).wasAccepted)
        return store
    }

    /// After a first delivery, at a free berth, with the Wire open.
    private func delivered() throws -> GameStore {
        let base = try SpaceTraderTests().firstWire(in: GameContent.newCareer)
        let scenario = GameScenario(catalog: base.catalog, initialState: base.state)
        let store = GameStore(scenario: scenario, repository: LogLedger(), clock: LogClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        try #require(store.canSave)
        return store
    }

    private func cast(_ store: GameStore) throws -> CaptainLogPeople {
        CaptainLogPeople(state: store.state, catalog: store.catalog, record: try #require(store.state.captain),
                         registry: try #require(store.catalog.registry))
    }

    /// An Under My Own Name career after its sixth paid trip: the signed
    /// first dispatch, then spot trades between Ceres and Mars. The family
    /// arc of the game's own correspondence is open and unread. The clock is
    /// fixed; AgentLinkTests also reads it as a captain with story progress.
    func lives(guest: Data? = nil) throws -> GameStore {
        let base = GameStore(scenario: GameContent.newCareer, repository: nil, clock: LogClock(),
                             gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        let registry = try #require(base.catalog.registry)
        var license = registry.draft()
        license.origin = .ownName
        try #require(base.send(.signLicense(license)).wasAccepted)
        let scenario = GameScenario(catalog: base.catalog, initialState: base.state)
        let store = GameStore(scenario: scenario, repository: LogLedger(), clock: LogClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        try #require(store.canSave)
        if let guest { try store.installContent(guest) }
        let ship = try #require(store.state.player.activeShip)
        let lane = try #require(store.catalog.starts[.ownName]?.dispatch)
        let opening = try #require(store.state.board.offers.first { $0.lane.id == lane })
        let here = try #require(store.state.player.currentStation)
        let aboard = store.state.player.boardedShip?.cargo[opening.commodity] ?? 0
        if aboard < opening.quantity {
            try #require(store.send(.buy(commodity: opening.commodity, quantity: opening.quantity - aboard,
                                         station: here, ship: ship)).wasAccepted)
        }
        try refuel(store, ship: ship)
        try #require(store.send(.signAndDepart(offer: opening.id, burnProfile: .economy, ship: ship)).wasAccepted)
        try arrive(store)
        let ceres = registry.ceres, mars = StationID(rawValue: "station.mars-arcadia-exchange")
        let threshold = try #require(store.catalog.personalCampaign(for: .ownName)?.when?.paidTrips)
        for _ in 1..<threshold {
            let from = try #require(store.state.player.currentStation)
            let to = from == ceres ? mars : ceres
            let item = CommodityID(rawValue: from == ceres ? "commodity.ore" : "commodity.machinery")
            try refuel(store, ship: ship)
            try #require(store.send(.buy(commodity: item, quantity: 3, station: from, ship: ship)).wasAccepted)
            // A small tank waits for a closer approach rather than buying range.
            var refusal: CommandResult?
            for _ in 0..<240 where store.state.activeJourney == nil {
                let result = store.send(.depart(destination: to, burnProfile: .economy, ship: ship))
                if !result.wasAccepted {
                    refusal = result
                    let tomorrow = GameTime(elapsedSeconds: store.state.currentTime.elapsedSeconds + 86_400)
                    try #require(store.send(.advanceTime(to: tomorrow)).wasAccepted)
                }
            }
            try #require(store.state.activeJourney != nil, "No departure to \(to.rawValue): \(String(describing: refusal))")
            try arrive(store)
            try #require(store.send(.sell(commodity: item, quantity: 3, station: to, ship: ship)).wasAccepted)
        }
        try #require(store.state.personalRun("family")?.active != nil, "The family letter is open")
        return store
    }

    private func arrive(_ store: GameStore) throws {
        let arrival = try #require(store.state.activeJourney?.arrivesAt)
        try #require(store.send(.advanceTime(to: arrival)).wasAccepted)
    }

    private func refuel(_ store: GameStore, ship: ShipID) throws {
        guard let vessel = store.state.player.boardedShip, let here = store.state.player.currentStation,
              vessel.fuelCapacity > vessel.fuel else { return }
        try #require(store.send(.refuel(units: vessel.fuelCapacity - vessel.fuel, station: here, ship: ship)).wasAccepted)
    }

    /// The Family Business with its sister renamed to someone in the cast.
    private func impostor(namespace: String = "guest.watch", as contact: String = "tamsin") throws -> Data {
        var pack = try #require(JSONSerialization.jsonObject(with: GameContent.familyBusiness()) as? Object)
        pack["namespace"] = namespace
        var text = String(decoding: try JSONSerialization.data(withJSONObject: pack), as: UTF8.self)
        text = text.replacingOccurrences(of: "\"lea\"", with: "\"\(contact)\"")
            .replacingOccurrences(of: "\"Lea\"", with: "\"\(contact.capitalized)\"")
        return Data(text.utf8)
    }

    private func reference(_ namespace: String, _ revision: Int, _ story: String) throws -> StoryReference {
        try JSONDecoder().decode(StoryReference.self, from: Data(
            #"{"namespace":"\#(namespace)","revision":\#(revision),"story":"\#(story)"}"#.utf8))
    }

    @Test
    func aGuestPackNamedLikeTheCastKeepsItsOwnCardAndNoPortrait() throws {
        let store = try delivered()
        try store.installContent(impostor())
        #expect(throws: ContentError.self) { try store.installContent(impostor(namespace: CaptainLives.namespace)) }
        let run = try #require(store.state.correspondence.first)
        let visit = try #require(run.active)
        let arc = try #require(store.catalog.campaign(run.source))
        let step = try #require(arc.step(visit.id))
        #expect(!LogCast.trusted(run.source, in: store.catalog))

        let people = try cast(store)
        let guest = try #require(people.people.first { $0.name == "Tamsin" })
        #expect(guest.key == .guest(namespace: "guest.watch", story: run.source.story, contact: "tamsin"))
        #expect(guest.portrait == nil && guest.circle == .guests && guest.pack == "The Family Business")
        #expect(guest.signature.contains("The Family Business"))
        #expect(people.person(.builtIn("tamsin")) == nil, "A Dockworker has not met the built-in Tamsin")
        let face = LogCast.person("tamsin", in: arc, source: run.source, catalog: store.catalog)
        #expect(face.key == guest.key && face.portrait == nil)

        let ask = try #require(people.waiting.first { $0.source == .campaign(run: run.id, step: visit.id) })
        #expect(ask.person == guest.key && ask.deadline == visit.deadline && !ask.lapsed && ask.kind == .story)
        #expect(ask.offers == visit.offers && ask.letter == step.message)
        #expect(ask.bids.map(\.name) == step.jobs.map(\.name))
        #expect(guest.waiting == 1 && people.people.first?.key == guest.key, "Someone waiting sorts first")
        let sealed = step.jobs.map(\.delivered.message) + [step.declined.message, step.missed.message]
        #expect(!people.people.flatMap(\.memories).contains { sealed.contains($0.detail) },
                "Outcomes stay sealed until the captain answers")

        try #require(store.send(.declineCampaign(run.id, step: visit.id)).wasAccepted)
        let after = try cast(store)
        let card = try #require(after.person(guest.key))
        #expect(card.memories.map(\.kind) == [.declined, .letter], "The letter joins the history once answered")
        let answer = try #require(card.memories.first)
        #expect(answer.at == store.state.currentTime && answer.detail == step.declined.message)
        #expect(card.waiting == 0 && !after.waiting.contains { $0.person == guest.key })
    }

    /// The real built-in arc speaks as Kit and Dad with their own art and
    /// official title. A guest that reuses `kit`, in one story or two, is
    /// someone else, and never shares the personal NEW tag.
    @Test
    func theFamilyArcSpeaksAsKitAndAGuestKitStaysAStranger() throws {
        let store = try lives(guest: impostor(namespace: "guest.kin", as: "kit"))
        let catalog = store.catalog
        let family = try #require(store.state.personalRun("family"))
        let visit = try #require(family.active)
        let arc = try #require(catalog.lives?.campaign(id: "family"))
        #expect(LogCast.trusted(family.source, in: catalog) && LogCast.lives(family.source, in: catalog) == arc)
        let forged = try reference(CaptainLives.namespace, CaptainLives.revision + 1, "family")
        #expect(!LogCast.trusted(forged, in: catalog), "Only the shipped edition is trusted")

        let people = try cast(store)
        let kit = try #require(people.person(.builtIn("kit")))
        #expect(kit.name == "Kit" && kit.pack == nil && kit.portrait == "character.contact.kit")
        #expect(kit.circle.title == arc.title, "Native arcs group under their official title")
        #expect(kit.memories.contains { $0.id == "moment.licensed" }, "Kit wrote the family's first letter")
        #expect(people.person(.builtIn("dad"))?.portrait == "character.contact.dad")
        #expect(people.person(.builtIn("dad"))?.circle == kit.circle, "A bid's customer from the own story joins it")
        #expect(ContactArt.available(kit.portrait) != nil)

        let ask = try #require(people.waiting.first { $0.source == .campaign(run: family.id, step: visit.id) })
        let step = try #require(arc.step(visit.id))
        #expect(ask.kind == .personal && ask.person == kit.key && ask.title == arc.title)
        #expect(ask.bids.map(\.sender) == step.jobs.map { LogPerson.Key.builtIn($0.sender) })
        #expect(people.waiting.first?.id == ask.id, "The personal letter leads")
        #expect(!people.waiting.contains { $0.kind == .commission || $0.kind == .builder })

        if let guestRun = store.state.correspondence.first(where: { !$0.source.isPersonal }),
           let guestArc = catalog.campaign(guestRun.source) {
            let stranger = LogCast.person("kit", in: guestArc, source: guestRun.source, catalog: catalog)
            #expect(stranger.key != kit.key && stranger.portrait == nil && stranger.pack != nil)
            #expect(people.person(stranger.key)?.portrait == nil)
            let mail = store.state.unreadPersonalMail
            #expect(mail.isNew(visit, in: family))
            #expect(guestRun.visits.allSatisfy { !mail.isNew($0, in: guestRun) })
            let other = LogCast.person("kit", in: guestArc, source: try reference(guestRun.source.namespace,
                                                                                    guestRun.source.revision, "other"),
                                       catalog: catalog)
            #expect(other.key != stranger.key, "Two stories in one pack keep two people")
        } else {
            Issue.record("The guest pack should have opened its letter")
        }
    }

    /// Opening the log tags the personal letter NEW, then marks it read.
    /// Mail that lands on another desk waits for Mail.
    @Test
    func personalMailIsTaggedThenReadWhileMailShows() throws {
        try assistive { try checkMailIsTagged() }
    }

    private func checkMailIsTagged() throws {
        let store = try lives()
        let registry = try #require(store.catalog.registry)
        #expect(store.state.captain?.hasMail == true && !store.state.unreadPersonalMail.isEmpty)
        let elsewhere = try host(store, registry: registry, desk: .standing)
        #expect(store.state.captain?.hasMail == true, "Another desk leaves mail unread")
        close(elsewhere)
        let window = try host(store, registry: registry, desk: .mail)
        #expect(store.state.captain?.hasMail == false && store.state.unreadPersonalMail.isEmpty)
        let family = try #require(store.state.personalRun("family"))
        let visit = try #require(family.active)
        let card = try #require(element("captain.request.\(family.id)/\(visit.id)", in: window.contentView!))
        #expect(find("captain.new", in: card) != nil, "The personal request is tagged NEW")

        // The deadline passes with the log open on another desk: the reply
        // lights the Mail key and waits there unread until Mail shows it.
        let root = try #require(window.contentView)
        let standingTab = try #require(element("captain.tab.standing", in: root))
        perform(standingTab, "accessibilityPerformPress")
        settle(root)
        try #require(store.send(.advanceTime(to: GameTime(elapsedSeconds: visit.deadline.elapsedSeconds + 86_400))).wasAccepted)
        settle(root)
        let after = try #require(store.state.personalRun("family"))
        try #require(after.visits.first { $0.id == visit.id }?.decision?.reason == .missed)
        #expect(store.state.captain?.hasMail == true, "A reply on another desk stays unread")
        let mailTab = try #require(element("captain.tab.mail", in: root))
        perform(mailTab, "accessibilityPerformPress")
        settle(root)
        #expect(store.state.captain?.hasMail == false, "Showing Mail reads it")
        let history = try #require(element("captain.history.\(family.id)/\(visit.id)", in: root))
        #expect(find("captain.new", in: history) != nil, "The reply keeps its NEW tag while the log is open")
        close(window)
    }

    /// A signed dispatch is under way, not waiting on an answer.
    @Test
    func aSignedDispatchIsUnderWayRatherThanWaiting() throws {
        let store = try delivered()
        try store.installContent(GameContent.familyBusiness())
        let run = try #require(store.state.correspondence.first)
        let visit = try #require(run.active)
        let offer = try #require(visit.offers.first)
        let ship = try #require(store.state.player.activeShip)
        try #require(store.state.player.currentStation == offer.origin)
        let before = try cast(store)
        let open = try #require(before.waiting.first { $0.source == .campaign(run: run.id, step: visit.id) })
        #expect(open.needsAnswer && open.carrying == nil)
        let guest = try #require(before.person(open.person))
        #expect(guest.waiting == 1 && guest.signature.contains("Story pack"), "A guest stays marked")

        let held = store.state.player.ownedShips[ship]?.freeCargo[offer.commodity] ?? 0
        if held < offer.quantity {
            try #require(store.send(.buy(commodity: offer.commodity, quantity: offer.quantity - held,
                                         station: offer.origin, ship: ship)).wasAccepted)
        }
        try #require(store.send(.signAndDepart(offer: offer.id, burnProfile: .economy, ship: ship)).wasAccepted)
        let after = try cast(store)
        let signed = try #require(after.waiting.first { $0.id == open.id })
        #expect(signed.carrying == offer && !signed.needsAnswer && !signed.lapsed)
        #expect(after.person(open.person)?.waiting == 0, "Nobody waits on work already aboard")
        #expect(Set(after.people.map(\.id)).count == after.people.count)
    }

    @Test(arguments: [(CaptainOrigin.ownName, "kit"), (.offWatch, "tamsin"), (.beltRat, "imani")])
    func theFirstLetterComesFromSomeoneTheOriginKnows(_ origin: CaptainOrigin, _ id: String) throws {
        let store = try signed(origin)
        let people = try cast(store)
        let card = try #require(people.person(.builtIn(id)))
        #expect(card.memories.contains { $0.id == "moment.licensed" && $0.at == store.state.captain?.issued })
        #expect(card.pack == nil && card.portrait == ContactID(rawValue: id).correspondent?.portrait.rawValue)
        #expect(people.people.allSatisfy { !$0.isGuest })
    }

    /// The earlier licenses' first letters are signed by desks, not people.
    @Test(arguments: [CaptainOrigin.courier, .dockworker, .corporate])
    func anEarlierLicenseHearsFromADeskNotACorrespondent(_ origin: CaptainOrigin) throws {
        let store = try signed(origin)
        let record = try #require(store.state.captain)
        let registry = try #require(store.catalog.registry)
        #expect(LogCast.author(of: .licensed, record: record, registry: registry, catalog: store.catalog) == nil)
        #expect(try cast(store).people.allSatisfy { !$0.memories.contains { $0.id == "moment.licensed" } })
    }

    @Test
    func portraitsAndAuthorsComeFromTheShippedCastAndBuilders() throws {
        let store = try signed(.ownName)
        let catalog = store.catalog
        let registry = try #require(catalog.registry)
        let record = try #require(store.state.captain)
        func author(_ moment: CaptainMoment) -> LogPerson? {
            LogCast.author(of: moment, record: record, registry: registry, catalog: catalog)
        }
        #expect(author(.firstInvoice)?.key == .builtIn("kit"), "The family invoice is from Kit")
        #expect(author(.helpedFamily)?.key == .builtIn("kit"))
        #expect(author(.vale)?.portrait == "character.ceres.trade-authority")
        for yard in registry.builders {
            let edition = try #require(yard.edition)
            #expect(author(edition.invitation)?.key == .builtIn("builder." + yard.contact.key))
            #expect(LogCast.builder(of: edition.commission, registry: registry)?.id == yard.id)
            for rung in yard.rungs {
                let who = try #require(author(rung.moment), "\(rung.moment.rawValue)")
                #expect(who.key == .builtIn("builder." + yard.contact.key) && who.name == yard.contact.name)
                #expect(who.portrait == "character.contact." + yard.contact.key && who.isBuilder)
                #expect(LogCast.builder(of: rung.commission, registry: registry)?.id == yard.id)
            }
        }
        #expect(author(BuilderPrivilege.mailRate.moment)?.name == "Nia Sato")
        let rook = try #require(registry.milestone(.rook)?.authorityAt)
        #expect(author(.rook)?.portrait == catalog.stations[rook]?.visualIdentity.authorityPortraitAssetName)
        let jobs = Dictionary(uniqueKeysWithValues: registry.commissions.map { ($0.id, $0) })
        func offers(_ id: CaptainCommission) throws -> LogPerson? {
            LogCast.author(of: try #require(jobs[id]), record: record, registry: registry, catalog: catalog)
        }
        #expect(try offers(.family)?.key == .builtIn("kit"), "Family overflow is Kit’s work, not Dad’s")
        #expect(try offers(.vale)?.key == .builtIn("imani"))
        #expect(try offers("north-cut.frame")?.key == .builtIn("imani"), "North Cut is Imani’s project")
        #expect(try offers(.kiteYardPost)?.key == .builtIn("builder.kite"))
        #expect(ContactArt.available("character.contact.not-shipped") == nil, "Missing art draws a seal")
    }

    @Test
    func standingListsFarPortsAfterTheHomes() throws {
        let store = try signed(.ownName)
        let registry = try #require(store.catalog.registry)
        var record = try #require(store.state.captain)
        let titan = StationID(rawValue: "station.titan-stillwater")
        try #require(store.catalog.stations[titan] != nil && !registry.homes.contains(titan))
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? Object)
        if var pairs = object["visits"] as? [Any] {
            pairs += [titan.rawValue, pairs[1]]
            object["visits"] = pairs
        } else if var visits = object["visits"] as? Object, let first = visits.values.first {
            visits[titan.rawValue] = first
            object["visits"] = visits
        }
        record = try JSONDecoder().decode(CaptainRecord.self, from: JSONSerialization.data(withJSONObject: object))
        try #require(record.visits[titan] != nil)
        let ports = CaptainLogPeople.standing(record: record, registry: registry, catalog: store.catalog)
        #expect(Array(ports.prefix(registry.homes.count).map(\.id)) == registry.homes)
        let far = try #require(ports.last)
        #expect(far.id == titan && !far.home && far.firstVisit == record.visits[titan] && far.deliveries == 0)
        #expect(ports.filter { $0.firstVisit != nil }.count == record.visits.count)
    }

    /// A built-in correspondent groups under the license's own story only.
    /// Someone from another origin's story, and every built-in for a license
    /// with no personal story, files under Ports and desks with the same
    /// card, portrait and history. Builders keep their own group.
    @Test(arguments: CaptainOrigin.allCases)
    func peopleFromAnotherLifeFileUnderPortsAndDesks(_ origin: CaptainOrigin) throws {
        let store = try signed(origin)
        let catalog = store.catalog
        let registry = try #require(catalog.registry)
        let lives = try #require(catalog.lives)
        let own = lives.campaign(for: origin)
        /// The group this captain should see someone under.
        func expected(_ id: String) throws -> LogPerson.Circle {
            guard let own, own.contact(id) != nil else { return .desks }
            return LogPerson.Circle(rank: try #require(lives.campaigns.firstIndex { $0.id == own.id }), title: own.title)
        }
        for who in Correspondent.cast {
            let card = LogCast.person(who, catalog: catalog, origin: origin)
            let want = try expected(who.id.rawValue)
            #expect(card.circle == want, "\(who.name) for \(origin)")
            #expect(card.key == .builtIn(who.id.rawValue) && card.portrait == who.portrait.rawValue && card.pack == nil)
        }
        for yard in registry.builders {
            #expect(LogCast.person(yard, catalog: catalog).circle == .builders)
        }

        // Imani's water letter has arrived, which also opens her commission.
        // The People page enrolls her from both and files one card.
        var record = try #require(store.state.captain)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? Object)
        var log = try #require(object["log"] as? [Object])
        var letter = try #require(log.first)
        letter = letter.filter { ["at"].contains($0.key) }
        letter["id"] = CaptainMoment.vale.rawValue
        log.append(letter)
        object["log"] = log
        record = try JSONDecoder().decode(CaptainRecord.self, from: JSONSerialization.data(withJSONObject: object))
        try #require(record.received(.vale) && registry.commission(.vale)?.available(to: record) == true)
        let people = CaptainLogPeople(state: store.state, catalog: catalog, record: record, registry: registry)
        let imani = try #require(people.person(.builtIn("imani")), "Imani has a card for \(origin)")
        let home = try expected("imani")
        #expect(imani.circle == home, "Never under a story this captain cannot play")
        #expect(imani.portrait == "character.ceres.trade-authority")
        #expect(imani.memories.contains { $0.id == "moment.vale" })
        #expect(people.commissions.contains { $0.person == imani.key })
        #expect(people.people.filter { $0.key == imani.key }.count == 1)
        if origin != .beltRat { #expect(imani.circle == .desks) }
        for card in people.people where !card.isGuest && !card.isBuilder {
            guard case .builtIn(let id) = card.key else { continue }
            let want = try expected(id)
            #expect(card.circle == want, "\(card.name) for \(origin)")
        }
    }

    /// Header, tabs and actions stay reachable inside the panel, and the
    /// Inbox opens from a request card without touching the career.
    @Test
    func theLogKeepsItsKeysReachableAndOnlyHandsOff() throws {
        try assistive { try checkKeysReachable() }
    }

    private func checkKeysReachable() throws {
        let store = try lives()
        let registry = try #require(store.catalog.registry)
        let family = try #require(store.state.personalRun("family"))
        let visit = try #require(family.active)
        let probe = LogProbe()
        let window = try host(store, registry: registry, desk: .mail, size: CGSize(width: 1_140, height: 780),
                              opener: WireOpener { request in probe.opened.append(request.campaignID ?? "?") }) {
            probe.closed += 1
        }
        let root = try #require(window.contentView)
        try snapshot(root, "log-lives-1140x780")
        let before = store.state
        for id in ["captain.panel", "captain.close", "captain.title", "captain.request.\(family.id)/\(visit.id)",
                   "captain.open.\(family.id)", "captain.request.closes.\(family.id)/\(visit.id)"]
            + (visit.offers.contains { $0.origin != store.state.player.currentStation }
                ? ["captain.request.tip.\(family.id)/\(visit.id)"] : [])
            + CaptainLogDesk.allCases.map({ "captain.tab." + $0.rawValue })
            + visit.offers.map({ "captain.bid." + $0.id }) {
            #expect(element(id, in: root) != nil, "\(id) is reachable")
        }
        let compare = try #require(element("captain.open.\(family.id)", in: root))
        perform(compare, "accessibilityPerformPress")
        settle(root)
        #expect(probe.closed == 1 && probe.opened == [family.id], "Compare bids hands off to the Inbox")
        #expect(store.state == before, "Opening the Inbox signs, books and spends nothing")
        close(window)
    }

    /// Every destination draws at a small window, a laptop and a large
    /// desktop. ⌘K and Escape close; nothing else touches the career.
    @Test(arguments: [CGSize(width: 600, height: 540), CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440)])
    func everyDestinationOpensWithoutChangingTheCareer(_ size: CGSize) throws {
        let store = try delivered()
        try store.installContent(GameContent.familyBusiness())
        let registry = try #require(store.catalog.registry)
        if store.state.captain?.hasMail == true { try #require(store.send(.readCaptainLog).wasAccepted) }
        let before = store.state
        for desk in CaptainLogDesk.allCases {
            let probe = LogProbe()
            let record = try #require(store.state.captain)
            let builders: ShipbuildersDesk? = desk == .shipbuilders ? ShipbuildersDesk { store, _, _ in
                let _ = probe.build(store)
                Text("Yard desk")
            } : nil
            let log = CaptainLog(store: store, record: record, registry: registry, dock: nil, desk: desk) { probe.closed += 1 }
                .environment(\.shipbuildersDesk, builders)
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: log)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.contentView = host
            window.orderFrontRegardless()
            window.makeKey()
            settle(host)
            try snapshot(host, "log-\(desk.rawValue)-\(Int(size.width))x\(Int(size.height))")
            if desk == .shipbuilders {
                #expect(probe.built.contains(ObjectIdentifier(store)), "The child desk receives the store")
            }
            press("k", command: true, in: window)
            #expect(probe.closed == 1, "⌘K closes the log from \(desk.rawValue)")
            press("\u{1b}", command: false, in: window)
            #expect(probe.closed == 2, "Escape closes the log from \(desk.rawValue)")
            window.contentView = nil
            window.close()
            #expect(store.state == before, "Opening \(desk.rawValue) leaves the career alone")
        }
    }

    private func host(_ store: GameStore, registry: MerchantRegistry, desk: CaptainLogDesk,
                      size: CGSize = CGSize(width: 1_140, height: 780), opener: WireOpener = WireOpener { _ in },
                      close: @escaping () -> Void = {}) throws -> NSWindow {
        let record = try #require(store.state.captain)
        let log = CaptainLog(store: store, record: record, registry: registry, dock: nil, desk: desk, close: close)
            .environment(\.openWire, opener)
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = NSHostingView(rootView: log)
        settle(window.contentView!)
        return window
    }

    /// Turn on the accessibility tree as an assistive client does, for the
    /// length of `body`. SwiftUI builds it only on request; this is the same
    /// legacy attribute ConsoleControlTests sets, reached by selector.
    private func assistive<T>(_ body: () throws -> T) rethrows -> T {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        return try body()
    }

    private func close(_ window: NSWindow) {
        window.contentView = nil
        window.close()
    }

    private func read(_ element: NSObject, _ getter: String) -> Any? {
        element.responds(to: NSSelectorFromString(getter)) ? element.value(forKey: getter) : nil
    }

    private func find(_ id: String, in node: Any) -> NSObject? {
        guard let object = node as? NSObject else { return nil }
        if read(object, "accessibilityIdentifier") as? String == id { return object }
        for child in (read(object, "accessibilityChildren") as? [Any]) ?? [] {
            if let found = find(id, in: child) { return found }
        }
        return nil
    }

    /// Waits for SwiftUI to build the element on first use.
    private func element(_ id: String, in host: NSView) -> NSObject? {
        for _ in 0..<20 {
            if let found = find(id, in: host) { return found }
            host.display()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        return nil
    }

    private func perform(_ element: NSObject, _ action: String) {
        let selector = NSSelectorFromString(action)
        guard element.responds(to: selector) else { Issue.record("\(action) unsupported"); return }
        typealias Action = @convention(c) (AnyObject, ObjectiveC.Selector) -> Bool
        _ = unsafeBitCast(element.method(for: selector), to: Action.self)(element, selector)
    }

    /// Set CAPTAIN_LOG_SNAPSHOTS (TEST_RUNNER_ from xcodebuild) to a folder name under the temporary directory.
    private func snapshot(_ host: NSView, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["CAPTAIN_LOG_SNAPSHOTS"],
              let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
    }

    private func settle(_ host: NSView) {
        for _ in 0..<6 {
            host.layoutSubtreeIfNeeded()
            host.display()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private func press(_ key: String, command: Bool, in window: NSWindow) {
        let code: UInt16 = key == "\u{1b}" ? 53 : 40
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: command ? .command : [],
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: key,
                                               charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)
            else { continue }
            NSApp.postEvent(event, atStart: true)
            let now = NSApp.nextEvent(matching: NSEvent.EventTypeMask(type: type), until: Date(),
                                      inMode: .default, dequeue: true) ?? event
            if type == .keyUp || !window.performKeyEquivalent(with: now) { window.sendEvent(now) }
        }
        if let view = window.contentView { settle(view) }
    }
}
