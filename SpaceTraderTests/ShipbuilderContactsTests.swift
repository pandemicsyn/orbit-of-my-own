import AppKit
import Foundation
import GameContent
import GameCore
import GamePersistence
import SwiftUI
import Testing
@testable import SpaceTrader

private let ceres = StationID(rawValue: "station.ceres-mining-one")
private let mars = StationID(rawValue: "station.mars-arcadia-exchange")
private let venus = StationID(rawValue: "station.venus-aerostat-exchange")

private struct YardClock: UnixWallClock {
    func nowUnixSeconds() -> Int64 { 0 }
}

@MainActor
fileprivate final class YardProbe {
    var closed = 0
    var plans: [StationID?] = []
    var reviews: [String] = []
    var shows: [DockTab] = []
}

/// The log's Shipbuilders desk reads standing from the core and hands off
/// to Jobs or Flight. Nothing on it signs, buys or departs.
@MainActor @Suite(.serialized)
struct ShipbuilderContactsTests {
    /// A dockworker after the opening delivery at Mars. In memory only.
    private func delivered() throws -> GameStore {
        try SpaceTraderTests().firstWire(in: GameContent.newCareer)
    }

    private func depart(_ store: GameStore, to port: StationID) throws {
        let ship = try #require(store.state.player.activeShip)
        let vessel = try #require(store.state.player.boardedShip)
        let here = try #require(store.state.player.currentStation)
        // Top up as far as the wallet allows.
        let price = max(1, store.catalog.stations[here]?.services.propellantUnitPrice ?? 1)
        let units = min(vessel.fuelCapacity - vessel.fuel, store.state.player.credits / price)
        if units > 0 { try #require(store.send(.refuel(units: units, station: here, ship: ship)).wasAccepted) }
        try #require(store.send(.depart(destination: port, burnProfile: .economy, ship: ship)).wasAccepted)
    }

    func flyForTest(_ store: GameStore, to port: StationID) throws { try fly(store, to: port) }
    fileprivate func dockForTest(_ store: GameStore, probe: YardProbe) throws -> Dock { try dock(store, probe: probe) }

    private func fly(_ store: GameStore, to port: StationID) throws {
        try depart(store, to: port)
        let arrival = try #require(store.state.activeJourney?.arrivesAt)
        try #require(store.send(.advanceTime(to: arrival)).wasAccepted)
    }

    /// Opening the log marks mail read; the career is compared after that.
    private func read(_ store: GameStore) throws {
        if store.state.captain?.hasMail == true { try #require(store.send(.readCaptainLog).wasAccepted) }
    }

    private func dock(_ store: GameStore, probe: YardProbe) throws -> Dock {
        let station = try #require(store.state.player.currentStation.flatMap { store.catalog.stations[$0] })
        let layout = StationLayout(size: CGSize(width: 1_140, height: 704), sizeClass: .regular, folded: false, largeText: false)
        return Dock(store: store, station: station, ship: try #require(store.state.player.boardedShip),
                    layout: layout, assistance: nil, show: { probe.shows.append($0) }, service: { _ in },
                    reviewJob: { probe.reviews.append($0.id) }, trade: { _ in },
                    plan: { probe.plans.append($0.destination) }, feedback: { _ in })
    }

    @Test
    func everyMakerHasAFaceAnOfficeAndAFirstStep() throws {
        let store = try delivered()
        let standings = store.state.builderStandings(in: store.catalog)
        #expect(standings.map(\.contact.key) == BuilderContact.portraitKeys)
        for standing in standings {
            #expect(ContactArt.available(standing.portrait) == "character.contact." + standing.contact.key,
                    "\(standing.contact.key) has shipped art")
            if standing.rung == nil {
                #expect(standing.headline == "Not yet met")
                #expect(standing.meter == nil)
                #expect(standing.next?.ports == [standing.contact.office])
            }
            #expect(standing.spoken.contains(standing.contact.name) && standing.spoken.contains(standing.builder.rawValue))
        }
    }

    @Test
    func anIntroductionCountsLoadsAndPlotsARemotePickupWithoutSigning() throws {
        let store = try delivered()
        try fly(store, to: venus)
        let state = store.state, catalog = store.catalog
        let pelagic = try #require(state.builderStanding(for: .pelagic, in: catalog))
        try #require(pelagic.rung == 0, "Visiting Venus introduces Sol Almeida")
        let next = try #require(pelagic.next)
        let left = try #require(next.remaining)
        #expect(pelagic.headline == "\(left) loads → \(next.title)")
        let meter = try #require(pelagic.meter)
        #expect(meter.of - meter.done == left)

        let probe = YardProbe()
        let berth = try dock(store, probe: probe)
        let open = try #require(pelagic.commission)
        let job = try #require(catalog.registry?.commission(open))
        for lane in job.lanes {
            let access = BuilderLaneAccess.of(lane, commission: job.id, state: state, catalog: catalog, dock: berth, quoted: [])
            if catalog.canHaul(lane, on: berth.ship) { #expect(access == .plot(lane.origin)) }
            else { guard case .unfit = access else { Issue.record("\(lane.id) should explain the hold"); continue } }
        }

        try read(store)
        let before = store.state
        let desk = YardDesk(store: store, dock: berth, probe: probe, size: CGSize(width: 1_140, height: 780))
        defer { desk.close() }
        let lane = try #require(job.lanes.first { catalog.canHaul($0, on: berth.ship) })
        try desk.press("builders.contact.pelagic")
        try desk.snapshot("yard-pelagic-introduced")
        try desk.press("builders.plot." + lane.id.rawValue)
        #expect(probe.plans == [lane.origin], "Plot opens Flight on the pickup")
        #expect(probe.closed == 1, "The log steps aside for Flight")
        #expect(store.state == before, "Plotting signs and buys nothing")
    }

    @Test
    func inFlightTheDeskIsReadOnlyAndSaysWhy() throws {
        let store = try delivered()
        try fly(store, to: venus)
        try depart(store, to: mars)
        let state = store.state, catalog = store.catalog
        let pelagic = try #require(state.builderStanding(for: .pelagic, in: catalog))
        let open = try #require(pelagic.commission)
        let job = try #require(catalog.registry?.commission(open))
        for lane in job.lanes {
            let access = BuilderLaneAccess.of(lane, commission: job.id, state: state, catalog: catalog, dock: nil, quoted: [])
            guard case .readOnly(let reason) = access else { Issue.record("\(access)"); continue }
            #expect(reason.hasPrefix("In flight to Mars"))
        }
        let probe = YardProbe()
        try read(store)
        let before = store.state
        let desk = YardDesk(store: store, dock: nil, probe: probe, size: CGSize(width: 1_140, height: 780))
        defer { desk.close() }
        try desk.press("builders.contact.pelagic")
        try desk.snapshot("yard-pelagic-in-flight")
        #expect(desk.has("builders.readonly"))
        #expect(!desk.identifiers().contains { $0.hasPrefix("builders.plot.") || $0.hasPrefix("builders.review.") })
        #expect(store.state == before)
    }

    /// A laptop, a large scaled desktop and a narrow window all draw every
    /// maker; the narrow one pushes a maker with a visible back key.
    @Test(arguments: [CGSize(width: 1_140, height: 780), CGSize(width: 2_560, height: 1_440), CGSize(width: 600, height: 540)])
    func everyMakerOpensAtEverySize(_ size: CGSize) throws {
        let store = try delivered()
        let probe = YardProbe()
        try read(store)
        let before = store.state
        let desk = YardDesk(store: store, dock: try dock(store, probe: probe), probe: probe, size: size)
        defer { desk.close() }
        for key in BuilderContact.portraitKeys {
            try desk.press("builders.contact." + key)
            #expect(desk.has("builders.detail." + key), "\(key) at \(size)")
            #expect(desk.has("builders.next"))
            try desk.snapshot("yard-\(key)-\(Int(size.width))x\(Int(size.height))")
            if size.width < 820 {
                #expect(desk.has("builders.back"))
                try desk.press("builders.back")
                #expect(desk.has("builders.contact.kite"))
            } else {
                #expect(BuilderContact.portraitKeys.allSatisfy { desk.has("builders.contact." + $0) })
            }
        }
        #expect(probe.closed == 0 && probe.plans.isEmpty && probe.reviews.isEmpty)
        #expect(store.state == before, "Browsing makers leaves the career alone")
    }

    @Test
    func refitAndDealerReadEarnedCountersAndRatesFromTheCore() throws {
        let store = try delivered()
        let state = store.state, catalog = store.catalog
        // A dockworker's license carries the parts rate from the first day.
        let record = try #require(state.captain)
        #expect(record.holds(.partsRate))
        let caldera = try #require(state.builderStanding(for: .caldera, in: catalog))
        #expect(caldera.next.map { $0.rung == 0 } == true)
        // Every in-game supplier list is a superset of the public one.
        for hull in catalog.hulls.values {
            for part in hull.systems {
                let sold = state.systemSuppliers(of: part, for: hull, catalog: catalog)
                #expect(sold.isSuperset(of: catalog.suppliers(of: part, for: hull, on: state.currentTime)))
                #expect(state.installation(part, on: try #require(state.player.boardedShip), at: mars, model: hull).parts
                        <= part.spec.price)
            }
        }
    }
}

@MainActor @Suite(.serialized)
struct ShipbuilderStandingDeskTests {
    private let base = ShipbuilderContactsTests()

    /// Introduced at Venus, then Mars and Ceres post Sol Almeida's samples.
    /// The desk quotes a plannable one and Review only opens Jobs; one no
    /// launch window serves is shown as posted and opens Jobs instead.
    @Test
    func aPostedSampleReviewsInJobsOrOpensJobsWithoutSigning() throws {
        let store = try SpaceTraderTests().firstWire(in: GameContent.newCareer)
        try base.flyForTest(store, to: venus)
        let catalog = store.catalog
        let probe = YardProbe()
        let lane = { (offer: FreightOffer) in catalog.registry?.commission(.pelagicSamples)?.lanes.first { $0.id == offer.lane.id } }
        var reviewed = false, opened = false
        // Mars, then Ceres: each posts a sample. One the desk can plan is
        // reviewed; one no launch window serves opens Jobs instead.
        for port in [mars, ceres] where !reviewed {
            try base.flyForTest(store, to: port)
            let ship = try #require(store.state.player.activeShip)
            let vessel = try #require(store.state.player.boardedShip)
            if vessel.fuelCapacity > vessel.fuel {
                try #require(store.send(.refuel(units: vessel.fuelCapacity - vessel.fuel, station: port, ship: ship)).wasAccepted)
            }
            guard let offer = store.state.board.offers.first(where: { $0.commission == .pelagicSamples }),
                  let route = lane(offer) else { continue }
            let berth = try base.dockForTest(store, probe: probe)
            let quoted = berth.desk.jobs(to: [offer.destination]).filter { $0.offer.commission == .pelagicSamples }
            let access = BuilderLaneAccess.of(route, commission: .pelagicSamples, state: store.state, catalog: catalog,
                                              dock: berth, quoted: quoted)
            if store.state.captain?.hasMail == true { try #require(store.send(.readCaptainLog).wasAccepted) }
            let before = store.state
            let desk = YardDesk(store: store, dock: berth, probe: probe, size: CGSize(width: 1_140, height: 780))
            defer { desk.close() }
            try desk.press("builders.contact.pelagic")
            #expect(desk.has("builders.lane." + route.id.rawValue))
            let closed = probe.closed
            switch access {
            case .quoted(let ids):
                #expect(ids == [offer.id])
                try desk.snapshot("yard-pelagic-quoted")
                try desk.press("builders.review.\(offer.id)")
                #expect(probe.reviews == [offer.id], "Review opens these terms in Jobs")
                reviewed = true
            case .posted(let ids):
                #expect(ids == [offer.id], "A posted offer is never called unposted")
                try desk.snapshot("yard-pelagic-posted")
                try desk.press("builders.jobs.\(offer.id)")
                #expect(probe.shows.last == .jobs)
                opened = true
            default:
                Issue.record("Unexpected \(access) for a posted sample at \(port)")
            }
            #expect(probe.closed == closed + 1, "The log steps aside")
            #expect(store.state == before, "The desk signs and buys nothing")
        }
        #expect(reviewed || opened)
        #expect(store.state.builderStanding(for: .pelagic, in: catalog)?.headline == "2 loads → Known")
        // The rung cards say what each rung opens, not what it costs.
        let desk = YardDesk(store: store, dock: try base.dockForTest(store, probe: probe), probe: probe,
                            size: CGSize(width: 2_560, height: 1_440))
        defer { desk.close() }
        try desk.press("builders.contact.pelagic")
        try desk.snapshot("yard-pelagic-2560")
        let ladder = try #require(desk.label("builders.ladder"))
        #expect(ladder.contains("Opens Ceres parts counter · Pelagic loop cells (3 loads)"), "\(ladder)")
        #expect(ladder.contains("Opens Mars parts counter"))
    }

    /// Before any standing the refit lists exactly the public dealers.
    @Test
    func anUnmetCaptainHasNoEarnedOrSuspendedCounters() throws {
        let store = try SpaceTraderTests().firstWire(in: GameContent.newCareer)
        let state = store.state, catalog = store.catalog
        for hull in catalog.hulls.values {
            for part in hull.systems {
                let counters = PartCounters(part, for: hull, state: state, catalog: catalog)
                #expect(counters.sold == catalog.suppliers(of: part, for: hull, on: state.currentTime))
                #expect(counters.earned.isEmpty && counters.suspended.isEmpty)
            }
        }
    }

    @Test(arguments: [CaptainOrigin.dockworker, .corporate, .courier])
    func ratesNameTheirSourceAndShowInTheQuote(_ origin: CaptainOrigin) throws {
        let store = GameStore(scenario: GameContent.newCareer, repository: nil, clock: YardClock(),
                              gameSecondsPerRealSecond: 0, uptime: { 1_000 })
        var license = try #require(store.catalog.registry?.draft())
        license.origin = origin
        try #require(store.send(.signLicense(license)).wasAccepted)
        let state = store.state, catalog = store.catalog
        let record = try #require(state.captain)
        let meridian = try #require(catalog.hulls.values.first { $0.builder == .meridian && $0.availability(at: state.currentTime).orderable })
        let part = try #require(ShipSystem.allCases.first)
        #expect(record.holds(.partsRate) == (origin == .dockworker))
        #expect((state.systemPrice(part) < part.spec.price) == (origin == .dockworker))
        #expect((state.purchasePrice(for: meridian) < meridian.price) == (origin == .corporate))
        if origin == .dockworker {
            #expect(CareerRateSource.of(.partsRate, captain: record, state: state, catalog: catalog) == "your license")
        }
        if origin == .corporate {
            #expect(CareerRateSource.of(.hullRate, captain: record, state: state, catalog: catalog) == "your license")
        }
    }
}

/// The captain's log on its Shipbuilders desk, with this panel installed
/// exactly as the game installs it, read as an assistive client reads it.
@MainActor
private struct YardDesk {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init(store: GameStore, dock: Dock?, probe: YardProbe, size: CGSize) {
        let record = store.state.captain!
        let registry = store.catalog.registry!
        let log = CaptainLog(store: store, record: record, registry: registry, dock: dock, desk: .shipbuilders) {
            probe.closed += 1
        }
        .environment(\.shipbuildersDesk, ShipbuildersDesk { store, dock, close in
            ShipbuilderContacts(store: store, dock: dock, close: close)
        })
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .dark)
        host = NSHostingView(rootView: AnyView(log))
        window = NSWindow(contentRect: CGRect(x: -8_000, y: -8_000, width: size.width, height: size.height),
                          styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
        settle()
    }

    /// Set YARD_SNAPSHOTS (TEST_RUNNER_ from xcodebuild) to a folder name under the temporary directory.
    func snapshot(_ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["YARD_SNAPSHOTS"],
              let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name + ".png"))
    }

    func close() {
        window.contentView = nil
        window.close()
    }

    func settle(_ rounds: Int = 6) {
        for _ in 0..<rounds { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    private func withAccessibility<T>(_ body: () -> T) -> T {
        let enhanced = "AXEnhancedUserInterface" as NSString
        let previous = NSApp.perform(NSSelectorFromString("accessibilityAttributeValue:"), with: enhanced)?
            .takeUnretainedValue() ?? NSNumber(false)
        let assign = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(assign, with: NSNumber(true), with: enhanced)
        defer { NSApp.perform(assign, with: previous, with: enhanced) }
        return body()
    }

    private static func read(_ object: NSObject, _ getter: String) -> Any? {
        object.responds(to: NSSelectorFromString(getter)) ? object.value(forKey: getter) : nil
    }

    private func nodes() -> [NSObject] {
        func walk(_ node: Any) -> [NSObject] {
            guard let object = node as? NSObject else { return [] }
            return [object] + ((Self.read(object, "accessibilityChildren") as? [Any]) ?? []).flatMap(walk)
        }
        return walk(host)
    }

    func identifiers() -> [String] {
        withAccessibility { nodes().compactMap { Self.read($0, "accessibilityIdentifier") as? String } }
    }

    func has(_ id: String) -> Bool { identifiers().contains(id) }

    /// Everything an assistive client reads for the element and inside it.
    func label(_ id: String) -> String? {
        func words(_ node: NSObject) -> [String] {
            let own = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].map { Self.read(node, $0) }
                .compactMap { ($0 as? String) ?? ($0 as? NSAttributedString)?.string }.filter { !$0.isEmpty }
            let inner = ((Self.read(node, "accessibilityChildren") as? [Any]) ?? []).compactMap { $0 as? NSObject }.flatMap(words)
            return own + inner
        }
        return withAccessibility {
            nodes().first { Self.read($0, "accessibilityIdentifier") as? String == id }.map { words($0).joined(separator: " ") }
        }
    }

    func press(_ id: String) throws {
        let target = try #require(withAccessibility {
            nodes().first { Self.read($0, "accessibilityIdentifier") as? String == id }
        }, "No \(id) in \(identifiers())")
        let action = NSSelectorFromString("accessibilityPerformPress")
        try #require(target.responds(to: action), "\(id) cannot be pressed")
        withAccessibility { _ = target.perform(action) }
        settle()
    }
}
