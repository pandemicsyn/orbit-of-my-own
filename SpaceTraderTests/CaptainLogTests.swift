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

    /// The Family Business with its sister renamed to the off-watch friend.
    private func impostor(namespace: String = "guest.watch") throws -> Data {
        var pack = try #require(JSONSerialization.jsonObject(with: GameContent.familyBusiness()) as? Object)
        pack["namespace"] = namespace
        var text = String(decoding: try JSONSerialization.data(withJSONObject: pack), as: UTF8.self)
        text = text.replacingOccurrences(of: "\"lea\"", with: "\"tamsin\"")
            .replacingOccurrences(of: "\"Lea\"", with: "\"Tamsin\"")
        return Data(text.utf8)
    }

    @Test
    func aGuestPackNamedLikeTheCastKeepsItsOwnCardAndNoPortrait() throws {
        let store = try delivered()
        try store.installContent(impostor())
        #expect(throws: ContentError.self) { try store.installContent(impostor(namespace: LogCast.trustedNamespace)) }
        let run = try #require(store.state.correspondence.first)
        let visit = try #require(run.active)
        let arc = try #require(store.catalog.campaign(run.source))
        let step = try #require(arc.step(visit.id))
        #expect(!LogCast.trusted(run.source, in: store.catalog))

        let people = try cast(store)
        let guest = try #require(people.people.first { $0.name == "Tamsin" })
        #expect(guest.key == .guest(namespace: "guest.watch", contact: "tamsin"))
        #expect(guest.portrait == nil && guest.circle == .guest && guest.pack == "The Family Business")
        #expect(guest.signature.contains("The Family Business"))
        #expect(people.person(.builtIn("tamsin")) == nil, "A Dockworker has not met the built-in Tamsin")
        let face = LogCast.person("tamsin", in: arc, source: run.source, catalog: store.catalog)
        #expect(face.key == guest.key && face.portrait == nil)

        let ask = try #require(people.waiting.first { $0.source == .campaign(run: run.id, step: visit.id) })
        #expect(ask.person == guest.key && ask.deadline == visit.deadline && !ask.lapsed)
        #expect(ask.offers == visit.offers && ask.stakes.count == visit.offers.count)
        #expect(guest.waiting == 1 && people.people.first?.key == guest.key, "Someone waiting sorts first")
        let sealed = step.jobs.map(\.delivered.message) + [step.declined.message, step.missed.message]
        #expect(!people.people.flatMap(\.memories).contains { sealed.contains($0.detail) },
                "Outcomes stay sealed until the captain answers")
        #expect(guest.memories.map(\.kind) == [.letter] && guest.memories.first?.at == visit.openedAt)

        try #require(store.send(.declineCampaign(run.id, step: visit.id)).wasAccepted)
        let after = try cast(store)
        let card = try #require(after.person(guest.key))
        let answer = try #require(card.memories.first)
        #expect(answer.kind == .declined && answer.at == store.state.currentTime && answer.detail == step.declined.message)
        #expect(card.waiting == 0 && !after.waiting.contains { $0.person == guest.key })
    }

    /// A bid already signed and aboard is under way, not waiting on an
    /// answer, and a guest stays marked as a story pack beside its title.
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
        #expect(guest.waiting == 1)
        #expect(guest.signature(beside: run.id) != guest.name)
        #expect(guest.signature(beside: "The Family Business").hasSuffix("Story pack"), "A guest stays marked")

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

    @Test(arguments: [(CaptainOrigin.ownName, "dad"), (.offWatch, "tamsin"), (.beltRat, "imani"), (.corporate, "meridian")])
    func theFirstLetterComesFromSomeoneTheOriginKnows(_ origin: CaptainOrigin, _ id: String) throws {
        let store = try signed(origin)
        let people = try cast(store)
        let card = try #require(people.person(.builtIn(id)))
        #expect(card.memories.contains { $0.id == "moment.licensed" && $0.at == store.state.captain?.issued })
        #expect(card.pack == nil)
        #expect(people.people.allSatisfy { $0.circle != .guest })
    }

    @Test
    func builtInPortraitsFollowTheContactIDs() throws {
        let catalog = GameContent.newCareer.catalog
        let registry = try #require(catalog.registry)
        #expect(LogCast.portrait(builtIn: "imani", catalog: catalog, registry: registry) == "character.ceres.trade-authority")
        for id in LogCast.family + LogCast.watch + ["ren", "luz"] + LogCast.builders {
            #expect(LogCast.portrait(builtIn: id, catalog: catalog, registry: registry) == "character.contact." + id)
        }
        #expect(LogCast.portrait(builtIn: "lea", catalog: catalog, registry: registry) == nil)
        let rook = try #require(registry.milestone(.rook)?.authorityAt)
        #expect(LogCast.portrait(builtIn: "rook", catalog: catalog, registry: registry) ==
                catalog.stations[rook]?.visualIdentity.authorityPortraitAssetName)
        #expect(LogCast.circle(builtIn: "kite") == .builder && LogCast.circle(builtIn: "rue") == .family &&
                LogCast.circle(builtIn: "del") == .watch && LogCast.circle(builtIn: "luz") == .belt)
        #expect(ContactArt.available("character.ceres.trade-authority") != nil)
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
