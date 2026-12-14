#if DEBUG || DOCK_TOUR
import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// A preview is an ordinary signed career, flown with the standard wallet.
/// No public API for manufacturing project receipts or unlocking a station.
enum NorthCutVisit: String, CaseIterable {
    case invitation = "Invitation"
    case frame = "Frame raised"
    case tanks = "Tanks fitted"
    case underway = "Controls in transit"
    case online = "Plant online"

    func scenario() -> GameScenario? {
        var sample = GameContent.newCareer
        let catalog = sample.catalog
        var state = sample.initialState
        state.worldSeed = 31
        guard var draft = catalog.registry?.draft(), let port = state.player.currentStation,
              let ship = state.player.activeShip else { return nil }
        draft.origin = .ownName
        let calculator = DeterministicTransferCalculator()
        let handler = CoreLoopCommandHandler(transferQuoting: calculator)
        let planner = GameTransferPlanner(transferQuoting: calculator)
        func send(_ command: GameCommand) -> Bool {
            let result = handler.transition(for: command, from: state, catalog: catalog)
            state = result.state
            return result.result.wasAccepted
        }
        func run(_ lane: FreightLaneID) -> Bool {
            for _ in 0..<15 {
                let offers = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false).jobs
                if let load = offers.first(where: { $0.offer.lane.id == lane })?.best, load.affordable {
                    guard send(.schedule(.route([ScheduledLeg(plan: load)]), ship: ship)),
                          let flight = state.activeJourney else { return false }
                    if self == .underway && lane == .northCutControls { return true }
                    return send(.advanceTime(to: flight.arrivesAt)) && send(.setPaused(false))
                }
                let next = state.currentTime.elapsedSeconds + 90 * CoreLoopCommandHandler.gameDaySeconds
                guard send(.advanceTime(to: GameTime(elapsedSeconds: next))) else { return false }
            }
            return false
        }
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
        guard send(.signLicense(draft)),
              send(.sell(commodity: .init(rawValue: "commodity.machinery"), quantity: 1, station: port, ship: ship)),
              supply.prefix(count).joined().allSatisfy(run) else { return nil }
        sample.initialState = state
        return sample
    }
}
#endif

#if os(macOS) && DOCK_TOUR

/// Try another origin without replacing the signed license in the main window.
struct CaptainPreview: View {
    @State private var store = sample()
    @State private var failedVisit = false

    static func sample() -> GameStore {
        GameStore(scenario: GameContent.newCareer, repository: nil, clock: SystemUnixWallClock())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("Temporary captain", systemImage: "person.crop.circle")
                    .font(.callout.bold()).foregroundStyle(PortPalette.keyLight)
                Text("This window doesn’t save.").font(.callout).foregroundStyle(PortPalette.secondaryInk)
                Spacer(minLength: 0)
                Menu("North Cut") {
                    ForEach(NorthCutVisit.allCases, id: \.self) { visit in
                        Button(visit.rawValue) {
                            guard let career = visit.scenario() else { failedVisit = true; return }
                            store.stopClock()
                            store = GameStore(scenario: career, repository: nil, clock: SystemUnixWallClock())
                        }
                    }
                }
                .fixedSize()
                .alert("The preview captain couldn’t complete the supply run.", isPresented: $failedVisit) {
                    Button("Close", role: .cancel) {}
                }
                Button {
                    store.stopClock()
                    store = Self.sample()
                } label: {
                    Label("New draft", systemImage: "arrow.clockwise")
                }
                .accessibilityIdentifier("license.newDraft")
            }
            .padding(.horizontal, 16).frame(height: 44)
            .background(PortPalette.instrument)
            DockRule()
            ContentView(store: store).id(ObjectIdentifier(store))
        }
        .frame(minWidth: 600, minHeight: 584)
        .preferredColorScheme(.dark)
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
                    ForEach(catalog.hulls.values.sorted { $0.price < $1.price }) { hull in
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
        case .freeport: [.ice, .orchard, .strike]
        case .ceres: [.conveyor, .orchard, .strike]
        case nil: []
        }
        return local + [.storm, .relay, .scrap]
    }

    nonisolated func scenario() async -> GameScenario? {
        var scenario = GameContent.coreLoop
        guard let model = scenario.catalog.hulls[hull],
              let id = scenario.initialState.player.activeShip else { return nil }
        // Seed 8 schedules a Freeport walkout in its opening season.
        let freeportStrike = event == .strike && scenario.catalog.stations[port]?.interior == .freeport
        scenario.initialState.worldSeed = freeportStrike ? 8 : 31
        if let event {
            guard let shift = find(event, in: scenario) else { return nil }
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
              apply(.signAndDepart(offer: job.id, burnProfile: .economy, ship: ship)),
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
