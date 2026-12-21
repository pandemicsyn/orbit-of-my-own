#if DEBUG || DOCK_TOUR
import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// Preview milestones use ordinary commands on one temporary captain.
/// Never fabricate a receipt or write through the main window's repository.
private struct PreviewCareer {
    var sample = GameContent.newCareer
    let ship: ShipID
    let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
    let planner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())

    init?(shipyard: Bool = false) {
        if shipyard {
            // The economic fixture has no first-purchase wait. Only the
            // opening budget is supplied. Earn and fit both slots in play.
            sample = GameContent.coreLoop
            sample.initialState.player.credits = 310_000
        }
        sample.initialState.worldSeed = 31
        guard let port = sample.initialState.player.currentStation,
              let id = sample.initialState.player.activeShip else { return nil }
        ship = id
        if !shipyard {
            guard var draft = sample.catalog.registry?.draft() else { return nil }
            draft.origin = .dockworker
            guard send(.signLicense(draft)) else { return nil }
        }
        guard send(.sell(commodity: .init(rawValue: "commodity.machinery"), quantity: 1, station: port, ship: ship))
        else { return nil }
    }

    mutating func send(_ command: GameCommand) -> Bool {
        let result = handler.transition(for: command, from: sample.initialState, catalog: sample.catalog)
        sample.initialState = result.state
        return result.result.wasAccepted
    }

    mutating func fly(_ lane: FreightLaneID, stopOnLaunch: Bool = false) -> Bool {
        for _ in 0..<15 {
            let desk = FreightDesk(state: sample.initialState, catalog: sample.catalog, planner: planner, windows: false)
            if let load = desk.jobs.first(where: { $0.offer.lane.id == lane })?.best, load.affordable {
                guard send(.schedule(.route([ScheduledLeg(plan: load)]), ship: ship)),
                      let flight = sample.initialState.activeJourney else { return false }
                if stopOnLaunch { return true }
                return send(.advanceTime(to: flight.arrivesAt)) && send(.setPaused(false))
            }
            guard send(.advanceTime(to: sample.initialState.currentTime.addingDays(90))) else { return false }
        }
        return false
    }
}

enum ShipyardVisit: String, CaseIterable {
    case announcement = "Announcement"
    case launch = "Both on sale"
    case retirement = "Lease returns"
    case service = "Independent service"

    case withdrawal = "Mars exit"
    case lastRun = "On delivery"
    case closure = "Factory closed"
    case clipper = "Vesper"

    var phase: ShipProduction.Phase? {
        switch self {
        case .announcement: .announced
        case .launch: .launched
        case .retirement: .retired
        case .service: .independent
        case .withdrawal, .closure, .lastRun, .clipper: nil
        }
    }

    var bulletin: String {
        if self == .clipper { return "northlight.vesper" }
        return phase == nil ? "meridian.lastshift" : "meridian.caravel"
    }

    func scenario() -> GameScenario? {
        guard var career = PreviewCareer(shipyard: true),
              career.fly(.arcadiaCoolant), career.fly(self == .clipper ? .beltThreeSpares : .lunarTugReserve),
              career.send(.readOrders),
              let port = career.sample.initialState.player.currentStation else { return nil }
        let catalog = career.sample.catalog
        if self == .clipper {
            guard let library = try? catalog.installingContent(GameContent.northlight(), at: career.sample.initialState.currentTime),
                  let debut = library.shipIntroductions.first else { return nil }
            career.sample.catalog = library
            let fit = ShipPlanFit(system: .longwing, utility: .freightRack)
            guard career.send(.advanceTime(to: debut.launch)),
                  let sale = try? career.sample.initialState.purchaseQuote(for: debut.hull, catalog: library),
                  career.send(.purchase(sale)),
                  let parts = try? career.sample.initialState.outfitQuote(fit, for: sale.ship.id, catalog: library),
                  career.send(.install(parts)) else { return nil }
            return career.sample
        }
        let fit = ShipPlanFit(system: .relay, utility: .auxiliaryTank)
        guard let hull = career.sample.initialState.usedShips(at: port, catalog: catalog)
                .first(where: { $0.ship.hull.rawValue == "hull.caravel" }),
              let sale = try? career.sample.initialState.purchaseQuote(listing: hull.id, catalog: catalog),
              career.send(.purchase(sale)),
              let parts = try? career.sample.initialState.outfitQuote(fit, for: hull.id, catalog: catalog),
              career.send(.install(parts)),
              career.send(.customize(ship: hull.id, name: "Second Shift", livery: .solar)) else { return nil }
        let now = career.sample.initialState.currentTime
        guard let library = try? catalog.installingContent(GameContent.lastCaravel(), at: now),
              let line = library.shipProductions.first else { return nil }
        career.sample.catalog = library
        if let phase {
            if phase != .announced, !career.send(.advanceTime(to: line.date(of: phase))) { return nil }
            return career.sample
        }
        guard let amended = try? library.installingContent(GameContent.meridianClosure(), at: now),
              let change = amended.builderTransitions.first,
              let date = self == .withdrawal ? change.withdrawal : change.closure else { return nil }
        career.sample.catalog = amended
        if self == .lastRun {
            let previous = GameTime(elapsedSeconds: date.elapsedSeconds - CoreLoopCommandHandler.gameDaySeconds)
            guard career.send(.advanceTime(to: previous)) else { return nil }
            let jobs = FreightDesk(state: career.sample.initialState, catalog: amended, planner: career.planner, windows: false)
            guard let plan = jobs.jobs.compactMap(\.best).first(where: \.affordable),
                  career.send(.schedule(.route([ScheduledLeg(plan: plan)]), ship: hull.id)) else { return nil }
        }
        guard career.send(.advanceTime(to: date)) else { return nil }
        if self == .lastRun, !career.send(.setPaused(true)) { return nil }
        return career.sample
    }
}

enum NorthCutVisit: String, CaseIterable {
    case invitation = "Invitation"
    case frame = "Frame raised"
    case tanks = "Tanks fitted"
    case underway = "Controls in transit"
    case online = "Plant online"

    func scenario() -> GameScenario? {
        guard var career = PreviewCareer() else { return nil }
        let supply: [[FreightLaneID]] = [
            [.arcadiaCoolant, .beltThreeSpares], [.arcadiaCoolant, .northCutFrame],
            [.arcadiaCoolant, .northCutTanks], ["gateway-cisterns", .northCutControls]
        ]
        let count = switch self {
        case .invitation: 1
        case .frame: 2
        case .tanks: 3
        case .underway, .online: 4
        }
        for lane in supply.prefix(count).joined() {
            guard career.fly(lane, stopOnLaunch: self == .underway && lane == .northCutControls) else { return nil }
        }
        return career.sample
    }
}

enum FamilyVisit: String, CaseIterable {
    case letter = "Lea’s request at Mars"
    case bids = "Competing bids at Ceres"
    case hearing = "Arbitration at Mars"
    case acquired = "Keel takes over"
    case cooperative = "Worker buyout"
    case closed = "Missed deadline and closure"

    func scenario() -> GameScenario? {
        guard var career = PreviewCareer(), career.fly(.arcadiaCoolant),
              let library = try? career.sample.catalog.installingContent(GameContent.familyBusiness()) else { return nil }
        career.sample.catalog = library
        do { try career.sample.initialState.beginCampaigns(catalog: library) } catch { return nil }
        guard let request = career.sample.initialState.campaigns.first?.active else { return nil }
        if self == .closed {
            guard career.send(.advanceTime(to: request.deadline)) else { return nil }
        } else {
            let jobs: [Int] = switch self {
            case .letter, .closed: []
            case .bids: [0]
            case .hearing: [0, 0]
            case .acquired: [0, 1]
            case .cooperative: [0, 0, 0]
            }
            for job in jobs {
                guard let offer = career.sample.initialState.campaignOffers.dropFirst(job).first,
                      career.fly(offer.lane.id), career.sample.initialState.ledger.latest?.response?.id == offer.id
                else { return nil }
            }
        }
        return career.sample
    }
}
#endif

#if DOCK_TOUR

/// Standalone previews have no main career, background companion or save repository.
struct ShipyardPreviewApp: App {
    var body: some Scene {
        Window("Last of the Line", id: "shipyard-preview") {
            CaptainPreview(startingAt: .retirement)
        }
        .defaultSize(width: 1_140, height: 872)
    }
}

/// Try another origin without replacing the signed license in the main window.
struct CaptainPreview: View {
    @State private var store: GameStore
    @State private var failedVisit = false
    @State private var shipyard: ShipyardVisit?

    init(startingAt visit: ShipyardVisit? = nil) {
        if let visit, let scene = visit.scenario() {
            _store = State(initialValue: GameStore(scenario: scene, repository: nil, clock: SystemUnixWallClock()))
            _shipyard = State(initialValue: visit)
        } else {
            _store = State(initialValue: Self.sample())
        }
    }

    static func sample() -> GameStore {
        GameStore(scenario: GameContent.newCareer, repository: nil, clock: SystemUnixWallClock())
    }

    private func load(_ scenario: GameScenario?, yard: ShipyardVisit? = nil) {
        guard let scenario else { failedVisit = true; return }
        store.stopClock()
        shipyard = yard
        store = GameStore(scenario: scenario, repository: nil, clock: SystemUnixWallClock())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Label("Temporary captain", systemImage: "person.crop.circle").fontWeight(.bold)
                        Text("This window doesn’t save.").foregroundStyle(PortPalette.secondaryInk)
                    }.fixedSize()
                    Label("No save", systemImage: "person.crop.circle").fontWeight(.bold).fixedSize()
                    Image(systemName: "person.crop.circle").accessibilityLabel("Temporary captain · No save")
                }
                .font(.callout).foregroundStyle(PortPalette.keyLight)
                Spacer(minLength: 0)
                Button("Last of the Line") {
                    load(ShipyardVisit.retirement.scenario(), yard: .retirement)
                }
                .fixedSize().accessibilityIdentifier("preview.shipyard")
                Menu("The Family Business") {
                    ForEach(FamilyVisit.allCases, id: \.self) { visit in
                        Button(visit.rawValue) { load(visit.scenario()) }
                    }
                }
                .fixedSize().accessibilityIdentifier("preview.family")
                Menu("Works") {
                    ForEach(SettlementVisit.allCases, id: \.self) { visit in
                        Button(visit.rawValue) { load(try? visit.scenario()) }
                    }
                }
                .fixedSize().accessibilityIdentifier("preview.works")
                Menu("North Cut") {
                    ForEach(NorthCutVisit.allCases, id: \.self) { visit in
                        Button(visit.rawValue) { load(visit.scenario()) }
                    }
                }
                .fixedSize()
                .alert("The temporary captain couldn’t reach that point in the story.", isPresented: $failedVisit) {
                    Button("Close", role: .cancel) {}
                }
                Button {
                    store.stopClock()
                    shipyard = nil
                    store = Self.sample()
                } label: {
                    Label("New draft", systemImage: "arrow.clockwise")
                }
                .fixedSize().accessibilityIdentifier("license.newDraft")
            }
            .padding(.horizontal, 16).frame(height: 44)
            .background(PortPalette.instrument)
            if let shipyard {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { yardVisits(selected: shipyard) }.fixedSize(horizontal: true, vertical: false)
                    Menu("Shipyards  /  " + shipyard.rawValue) {
                        ForEach(ShipyardVisit.allCases, id: \.self) { visit in
                            Button(visit.rawValue) { load(visit.scenario(), yard: visit) }
                        }
                    }.frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 14).padding(.bottom, 6)
                .background(PortPalette.instrument)
                .help("Restart the temporary captain at this stage and open the shipyard bulletin.")
            }
            DockRule()
            ContentView(store: store, previewShipyard: shipyard?.bulletin)
                .id(ObjectIdentifier(store))
        }
        .frame(minWidth: 600, minHeight: 584)
        .preferredColorScheme(.dark)
    }

    private func yardVisits(selected: ShipyardVisit) -> some View {
        ForEach(ShipyardVisit.allCases, id: \.self) { visit in
            Button(visit.rawValue) { load(visit.scenario(), yard: visit) }
                .buttonStyle(StationKeyStyle(selected: visit == selected))
                .accessibilityIdentifier("preview.yards." + (visit.phase?.rawValue ?? visit.rawValue))
        }
    }
}

/// A development window for the standalone Mac preview. Each selection
/// owns a separate captain in memory. No save repository is ever opened.
struct DockTour: View {
    private let catalog = GameContent.coreLoop.catalog
    @State private var visit = DockVisit()
    @State private var store: GameStore?
    @State private var unavailable = false
    @State private var gallery = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Label("Temporary captain", systemImage: "person.crop.circle")
                    .font(.callout.bold()).foregroundStyle(PortPalette.keyLight)
                Spacer(minLength: 4)
                Picker("Station", selection: $visit.port) {
                    ForEach(catalog.stations.values.sorted { $0.displayName < $1.displayName }, id: \.id) { port in
                        Text(catalog.portName(port.id)).tag(port.id)
                    }
                }
                Picker("Ship", selection: $visit.hull) {
                    ForEach(catalog.hullsByPrice) { hull in
                        Text(hull.displayName).tag(hull.id)
                    }
                }
                Picker("Shift", selection: $visit.event) {
                    Text("Regular shift").tag(nil as WorldEventKind?)
                    ForEach(visit.highlights, id: \.self) { event in
                        Text(event.guideTitle).tag(Optional(event))
                    }
                }
                Menu("Workshop") {
                    Picker("Paint", selection: $visit.paint) {
                        ForEach(ShipLivery.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Picker("Builder mount", selection: $visit.system) {
                        Text("Factory").tag(nil as ShipSystem?)
                        ForEach(catalog.hulls[visit.hull]?.systems ?? [], id: \.self) { part in
                            Text(part.spec.name + " · " + part.spec.category).tag(Optional(part))
                        }
                    }
                    Picker("Utility slot", selection: $visit.utility) {
                        Text("Empty").tag(nil as UtilityFitting?)
                        ForEach(UtilityFitting.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
                    }
                    Picker("Condition", selection: $visit.condition) {
                        ForEach([100, 94, 75, 50, 36], id: \.self) { Text("\($0)%").tag($0) }
                    }
                    Divider()
                    Button("Compare hulls…") { gallery = true }
                    Button("Factory setup") { visit.resetWorkshop() }
                }
                .fixedSize()
                .help("Restart the temporary visit with a different paint, loadout or condition")
                Button { visit.restart() } label: {
                    Label("Restart", systemImage: "arrow.clockwise")
                }
                .help("Restart this visit with a fresh captain")
            }
            .padding(.horizontal, 16).frame(height: 48)
            .background(PortPalette.instrument)
            DockRule()
            if let store {
                ContentView(store: store, startInDock: true)
                    .id(ObjectIdentifier(store))
            } else if unavailable {
                ContentUnavailableView("This shift is unavailable", systemImage: "clock",
                                       description: Text("Choose another shift or station."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Opening berth…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(isPresented: $gallery) {
            HullGallery(catalog: catalog) { sample in
                visit.apply(sample)
                gallery = false
            }
        }
        .task(id: visit) {
            store = nil
            unavailable = false
            let sample = visit
            let result = await sample.scenario()
            guard !Task.isCancelled else { return }
            if let result {
                store = GameStore(scenario: result, repository: nil, clock: SystemUnixWallClock())
            } else {
                unavailable = true
            }
        }
        .frame(minWidth: 1_000, minHeight: 650)
        .background(PortPalette.deepSteel)
        .preferredColorScheme(.dark)
    }
}

struct DockVisit: Equatable, Sendable {
    var port = StationID(rawValue: "station.mars-arcadia-exchange") {
        didSet { if let event, !highlights.contains(event) { self.event = nil } }
    }
    var hull = ShipHullID(rawValue: "hull.cicada") {
        didSet {
            if let system, GameContent.coreLoop.catalog.hulls[hull]?.systems.contains(system) != true {
                self.system = nil
            }
        }
    }
    var event: WorldEventKind?
    var paint: ShipLivery = .factory
    var system: ShipSystem?
    var utility: UtilityFitting?
    var condition: Int = 100
    private(set) var revision = UUID()

    mutating func restart() { revision = UUID() }

    mutating func apply(_ sample: HullSample) {
        hull = sample.model.id
        paint = sample.paint
        system = sample.part
        utility = sample.utility
        restart()
    }

    mutating func resetWorkshop() {
        paint = .factory
        system = nil
        utility = nil
        condition = 100
        restart()
    }

    var highlights: [WorldEventKind] {
        let local: [WorldEventKind] = switch GameContent.coreLoop.catalog.stations[port]?.interior {
        case .arcadia: [.dust, .strike]
        case .gateway: [.yard, .foundry, .strike]
        case .aerostat: [.festival, .lift, .printer]
        case .helios: [.heat, .foundry, .strike]
        case .quiet: [.foundry, .strike]
        case .freeport: [.ice, .orchard, .strike]
        case .stillwater, .farSound: [.strike, .storm]
        case .ceres: [.conveyor, .orchard, .strike]
        case nil: []
        }
        return local + [.storm, .relay, .scrap]
    }

    nonisolated func scenario() async -> GameScenario? {
        var scenario = GameContent.coreLoop
        guard let model = scenario.catalog.hulls[hull],
              let id = scenario.initialState.player.activeShip else { return nil }
        scenario.initialState.worldSeed = 31
        if let event {
            // Preview this port's walkout in the normal labor slot. A fixed
            // seed can miss a given dock for the entire repeating calendar.
            var preview = scenario
            if event == .strike {
                preview.catalog.stories.removeAll { story in
                    story.kind == .strike && !story.impacts.contains { $0.station == port }
                }
            }
            guard let shift = find(event, in: preview) else { return nil }
            scenario.initialState = shift
        }
        let part = system.flatMap { model.systems.contains($0) ? $0 : nil }
        var sample = model.stockShip(id: id, serial: 1, livery: paint)
            .configured(system: part).configured(with: utility)
        sample.displayName = model.displayName
        sample.condition = condition
        sample.fuel = max(0, sample.fuelCapacity - 12)
        scenario.initialState.player = PlayerState(credits: 25_000, ownedShips: [id: sample],
                                                  activeShip: id, currentStation: port)
        scenario.initialState.ledger = VoyageLedger()
        scenario.initialState.board = FreightBoard.posted(for: scenario.initialState, catalog: scenario.catalog)
        return scenario
    }

    /// Open the Wire by flying the starting contract. Sample a real shift
    /// with its local market, neighboring reports and delays intact.
    private func find(_ kind: WorldEventKind, in scenario: GameScenario) -> GameState? {
        var state = scenario.initialState
        let handler = CoreLoopCommandHandler(transferQuoting: DeterministicTransferCalculator())
        func apply(_ command: GameCommand) -> Bool {
            let next = handler.transition(for: command, from: state, catalog: scenario.catalog)
            state = next.state
            return next.result.wasAccepted
        }
        let water = CommodityID(rawValue: "commodity.water")
        guard let start = state.player.currentStation, let ship = state.player.activeShip,
              let job = state.board.offers.first(where: { $0.lane.id == .arcadiaCoolant }),
              apply(.sell(commodity: .init(rawValue: "commodity.machinery"), quantity: 1, station: start, ship: ship)),
              apply(.buy(commodity: water, quantity: 8, station: start, ship: ship)),
              apply(.departVoyage(VoyageSelection(destination: job.destination, burn: .economy, offer: job), ship: ship)),
              let arrival = state.activeJourney?.arrivesAt, apply(.advanceTime(to: arrival)) else { return nil }

        for _ in 0..<192 {
            guard !Task.isCancelled else { return nil }
            if let story = state.liveEvents.first(where: { $0.kind == kind && $0.affects(port) && $0.startsAt >= state.currentTime }),
               let impact = story.impacts.first(where: { $0.station == port }) {
                let onset = story.begins(impact).elapsedSeconds
                let target = GameTime(elapsedSeconds: onset + (story.recoversAt.elapsedSeconds - onset) / 3)
                guard apply(.advanceTime(to: target)) else { return nil }
                // A walkout takes priority over a simultaneous flare on
                // the Wire. For other stories, prefer an unobstructed vista.
                if kind == .storm || kind == .strike || !state.weather(at: port).contains(where: { $0.kind == .storm }) {
                    return state
                }
            }
            guard let next = state.world?.nextAnnouncement, apply(.advanceTime(to: next)) else { break }
        }
        return nil
    }
}
#endif
