import GameContent
import GameCore
import SwiftUI

struct CaptainOpener: Sendable {
    let show: @MainActor @Sendable (Dock?) -> Void
    @MainActor func callAsFunction(_ dock: Dock?) { show(dock) }
}

extension EnvironmentValues {
    @Entry var openCaptain = CaptainOpener { _ in }
    /// Set by the shipbuilders feature to fill the log's Shipbuilders desk.
    /// Without it the desk lists builder contacts and their commissions.
    @Entry var shipbuildersDesk: ShipbuildersDesk? = nil
}

/// A child view for the log's reserved Shipbuilders destination. It gets
/// the store, the dock when the captain is aboard at a berth, and the log's
/// close action, so it can hand off to the yard or the freight desk.
/// The log's close key owns Esc while this desk is showing; a child that
/// pushes its own detail should offer a visible back key without Esc.
struct ShipbuildersDesk: Sendable {
    let content: @MainActor @Sendable (GameStore, Dock?, @escaping () -> Void) -> AnyView

    init<Content: View>(
        @ViewBuilder _ content: @escaping @MainActor @Sendable (GameStore, Dock?, @escaping () -> Void) -> Content
    ) {
        self.content = { AnyView(content($0, $1, $2)) }
    }
}

/// The same license is available on the ship, on foot and in transit.
struct CaptainKey: View {
    let record: CaptainRecord?
    var dock: Dock?
    var compact = true
    @Environment(\.openCaptain) private var open

    var body: some View {
        if let record {
            Button { open(dock) } label: {
                HStack(spacing: 8) {
                    CaptainPhoto(portrait: record.license.portrait, side: compact ? 31 : 38)
                    if !compact {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.license.callsign)
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .lineLimit(1)
                                .foregroundStyle(PortPalette.ink)
                            Text(record.hasMail ? "NEW MAIL" : "CAPTAIN’S LOG")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundStyle(record.hasMail ? PortPalette.keyLight : PortPalette.secondaryInk)
                        }.padding(.trailing, 8)
                    }
                }
                .padding(2)
                .background(PortPalette.deepSteel.opacity(0.94))
                .overlay { Rectangle().stroke(record.hasMail ? PortPalette.brass : PortPalette.seam) }
                .overlay(alignment: .topTrailing) {
                    if compact && record.hasMail {
                        Circle().fill(PortPalette.keyLight).frame(width: 9, height: 9)
                            .overlay { Circle().stroke(PortPalette.deepSteel, lineWidth: 1) }
                            .offset(x: 2, y: -2)
                    }
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .keyboardShortcut("k", modifiers: .command)
            .accessibilityLabel(record.hasMail ? "Captain’s log, new mail" : "Captain’s log")
            .accessibilityIdentifier("captain.log")
            .help(record.hasMail ? "New personal mail. Read letters, people and standing. · ⌘K"
                                 : "Read letters, people and career history. · ⌘K")
        }
    }
}

struct LicenseLine: View {
    let record: CaptainRecord?
    let role: String

    var body: some View {
        if let record {
            HStack(spacing: 8) {
                CaptainPhoto(portrait: record.license.portrait, side: 27)
                Text(role).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                Text(record.license.name).font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                InstrumentLabel(record.license.callsign, tone: PortPalette.keyLight)
            }
            .lineLimit(1).minimumScaleFactor(0.76)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The log's destinations. Each keeps its own key and shortcut.
enum CaptainLogDesk: String, CaseIterable, Identifiable {
    case mail, people, standing, shipbuilders, license

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mail: "Mail"
        case .people: "People"
        case .standing: "Standing"
        case .shipbuilders: "Shipbuilders"
        case .license: "License"
        }
    }

    var icon: String {
        switch self {
        case .mail: "envelope.fill"
        case .people: "person.2.fill"
        case .standing: "flag.fill"
        case .shipbuilders: "wrench.and.screwdriver.fill"
        case .license: "person.text.rectangle.fill"
        }
    }

    var shortcut: KeyEquivalent {
        KeyEquivalent(Character(String((Self.allCases.firstIndex(of: self) ?? 0) + 1)))
    }

    var hint: String {
        switch self {
        case .mail: "Requests waiting on you and every letter, newest first"
        case .people: "Everyone who has written and what they remember"
        case .standing: "Ports you have reached and your regular-customer rates"
        case .shipbuilders: "Builder contacts and their private work"
        case .license: "Your license, origin and benefit"
        }
    }
}

/// Frozen identifiers and dates come from the log. Live jobs are resolved
/// again using the active hull, cargo, prices and current departure options.
struct CaptainLog: View {
    @Environment(\.shipbuildersDesk) private var shipbuilders
    let store: GameStore
    let record: CaptainRecord
    let registry: MerchantRegistry
    var dock: Dock?
    let close: () -> Void
    @State private var desk: CaptainLogDesk
    @State private var person: LogPerson.Key?
    /// License entries that were unread when they reached the open log.
    /// They keep their tag until it closes, even once they are marked read.
    @State private var unread: Set<CaptainMoment>
    /// Personal campaign letters, taken before reading clears them, so the
    /// right request or reply stays tagged NEW while the log is open.
    @State private var fresh: Set<PersonalMailItem>
    /// The license these tags belong to. Another career starts afresh.
    @State private var career: CaptainLicense

    init(store: GameStore, record: CaptainRecord, registry: MerchantRegistry, dock: Dock? = nil,
         desk: CaptainLogDesk = .mail, close: @escaping () -> Void) {
        self.store = store
        self.record = record
        self.registry = registry
        self.dock = dock
        self.close = close
        _desk = State(initialValue: desk)
        _unread = State(initialValue: Self.unseen(record))
        _fresh = State(initialValue: Set(store.state.unreadPersonalMail))
        _career = State(initialValue: record.license)
    }

    /// The captain's own postcard is never news to them.
    private static func unseen(_ record: CaptainRecord) -> Set<CaptainMoment> {
        Set(record.log.dropFirst(record.readCount).map(\.id)).subtracting([.postcard])
    }

    private var catalog: GameCatalog { store.catalog }
    private var state: GameState { store.state }
    private var license: CaptainLicense { record.license }
    /// Changes whenever a letter arrives or the career changes, wherever
    /// the log is showing. One key, so a new career is reset before its
    /// mail is tagged and read.
    private var arrivals: Arrivals {
        Arrivals(license: license, log: record.log.count, mail: state.unreadPersonalMail)
    }

    private struct Arrivals: Equatable {
        let license: CaptainLicense
        let log: Int
        let mail: [PersonalMailItem]
    }

    var body: some View {
        let cast = CaptainLogPeople(state: state, catalog: catalog, record: record, registry: registry)
        GeometryReader { proxy in
            let narrow = proxy.size.width < 820
            let width = min(1_260, max(270, proxy.size.width - (narrow ? 16 : 48)))
            let height = min(920, max(210, proxy.size.height - (narrow ? 12 : 44)))
            VStack(spacing: 0) {
                header(narrow: narrow, cast: cast)
                DockRule()
                if narrow {
                    tabs(cast, vertical: false).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(PortPalette.deepSteel.opacity(0.6))
                    DockRule()
                    content(cast, narrow: true)
                } else {
                    HStack(spacing: 0) {
                        rail(cast).frame(width: min(300, width * 0.27))
                        Rectangle().fill(PortPalette.seam).frame(width: 1)
                        content(cast, narrow: false)
                            .background(PortPalette.deepSteel.opacity(0.75))
                    }
                }
            }
            .frame(width: width, height: height)
            .clipShape(ClippedPlate(cut: 14))
            .background(RegistryPlate())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.opacity(0.7).ignoresSafeArea())
        .foregroundStyle(PortPalette.ink)
        .tint(PortPalette.brass)
        .background {
            // ⌘K toggles the log closed again from anywhere inside it.
            Button("Close captain’s log", action: close)
                .keyboardShortcut("k", modifiers: .command)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .onAppear(perform: absorb)
        .onChange(of: arrivals) {
            if license != career {
                // Another career in the same window: its own unread letters,
                // tagged by absorb before anything marks them read.
                career = license
                person = nil
                unread = []
                fresh = []
                desk = .mail
            }
            absorb()
        }
        .onChange(of: desk) { absorb() }
        // Contain, so the close key, tabs and actions keep their own IDs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("captain.panel")
    }

    /// Tag whatever has arrived, then mark it read while Mail is showing.
    /// Mail that lands on another desk stays unread until Mail opens.
    private func absorb() {
        guard let now = store.state.captain else { return }
        unread.formUnion(Self.unseen(now))
        fresh.formUnion(store.state.unreadPersonalMail)
        if desk == .mail && now.hasMail { store.send(.readCaptainLog) }
    }

    // MARK: Frame

    private func header(narrow: Bool, cast: CaptainLogPeople) -> some View {
        HStack(spacing: 12) {
            RegistrySeal().frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text("Captain’s log").font(.system(size: 26, weight: .heavy).width(.condensed))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("captain.title")
                if !narrow {
                    Text("Personal channel  ·  " + whereabouts)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk).lineLimit(1)
                        .accessibilityIdentifier("captain.whereabouts")
                }
            }
            Spacer()
            if narrow {
                CaptainPhoto(portrait: license.portrait, side: 34)
                    .overlay { Rectangle().stroke(PortPalette.brass.opacity(0.6)) }
                    .help(license.name + " · " + license.callsign)
            }
            // Esc goes back from a person first. A child Shipbuilders desk
            // leaves Esc to this key.
            CloseKey(handlesEscape: cast.person(person) == nil, panel: "captain’s log", action: close)
                .accessibilityIdentifier("captain.close")
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
        .background(PortPalette.selected.opacity(0.45))
    }

    private var whereabouts: String {
        if let flight = state.activeJourney {
            return "In flight to \(catalog.portName(flight.destination)) · arrives \(GameTimeText.day(flight.arrivesAt))"
        }
        if let passage = state.passage {
            return "Aboard a Starliner to \(catalog.portName(passage.ticket.destination))"
        }
        if state.beltFlight != nil { return "On a belt shift" }
        guard let port = state.player.currentStation else { return GameTimeText.day(state.currentTime) }
        if dock != nil { return "Docked at " + catalog.portName(port) }
        return (state.player.boardedShip == nil ? "On foot at " : "At ") + catalog.portName(port)
    }

    private func rail(_ cast: CaptainLogPeople) -> some View {
        WorkPane {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    CaptainPhoto(portrait: license.portrait, side: 76)
                        .overlay { Rectangle().stroke(PortPalette.brass.opacity(0.65)) }
                    VStack(alignment: .leading, spacing: 4) {
                        InstrumentLabel(license.callsign, tone: PortPalette.keyLight)
                        Text(license.name).font(.system(size: 19, weight: .bold).width(.condensed))
                            .lineLimit(2).minimumScaleFactor(0.76)
                        Text(license.origin.title).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                            .lineLimit(2)
                    }
                }
                .accessibilityElement(children: .combine)
                tabs(cast, vertical: true)
            }.padding(16)
        }
    }

    private func badge(_ item: CaptainLogDesk, _ cast: CaptainLogPeople) -> Int {
        switch item {
        // Standing commissions don't light the key; only answers and news do.
        case .mail: cast.waiting.filter(\.needsAnswer).count + unread.count + fresh.filter { $0.part == .reply }.count
        case .people: cast.people.filter { $0.waiting > 0 }.count
        default: 0
        }
    }

    private func tabs(_ cast: CaptainLogPeople, vertical: Bool) -> some View {
        let keys = ForEach(CaptainLogDesk.allCases) { item in
            let active = desk == item
            let count = badge(item, cast)
            Button {
                desk = item
                person = nil
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: item.icon).frame(width: 20)
                    if vertical {
                        Text(item.title)
                        Spacer(minLength: 4)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            Text(item.title).fixedSize()
                            EmptyView()
                        }
                    }
                    if count > 0 {
                        Text("\(count)").font(.caption.monospacedDigit().bold())
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .foregroundStyle(PortPalette.actionInk)
                            .background(PortPalette.brass, in: Capsule())
                    }
                }
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(active ? PortPalette.brass : PortPalette.secondaryInk)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: vertical ? .leading : .center)
                .background(active ? PortPalette.selected.opacity(0.65) : .clear, in: ClippedPlate(cut: 4))
                .overlay(alignment: vertical ? .leading : .bottom) {
                    if active {
                        if vertical { Rectangle().fill(PortPalette.brass).frame(width: 3) }
                        else { Rectangle().fill(PortPalette.brass).frame(height: 2) }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .keyboardShortcut(item.shortcut, modifiers: .command)
            .accessibilityLabel(item.title + (count > 0 ? ", \(count) new or waiting" : ""))
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityIdentifier("captain.tab." + item.rawValue)
            .help(item.hint + " · ⌘" + String(item.shortcut.character))
        }
        return Group {
            if vertical {
                VStack(spacing: 3) { keys }
            } else {
                HStack(spacing: 3) { keys }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Captain’s log destinations")
    }

    @ViewBuilder private func content(_ cast: CaptainLogPeople, narrow: Bool) -> some View {
        let pad: CGFloat = narrow ? 14 : 24
        switch desk {
        case .mail:
            WorkPane { column(mail(cast).padding(pad)) }
        case .people:
            if let person, let card = cast.person(person) {
                WorkPane { column(detail(card, cast).padding(pad)) }
            } else {
                WorkPane { column(people(cast).padding(pad), maxWidth: 1_000) }
            }
        case .standing:
            WorkPane { column(standing(cast, narrow: narrow).padding(pad), maxWidth: 940) }
        case .shipbuilders:
            if let shipbuilders {
                shipbuilders.content(store, dock, close)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("captain.shipbuilders")
            } else {
                WorkPane {
                    column(builders(cast).padding(pad))
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("captain.shipbuilders")
                }
            }
        case .license:
            WorkPane { column(licenseDesk.padding(pad)) }
        }
    }

    /// Long lines stay readable on a large desktop.
    private func column(_ view: some View, maxWidth: CGFloat = 820) -> some View {
        view.frame(maxWidth: maxWidth, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func meet(_ key: LogPerson.Key) {
        desk = .people
        person = key
    }

    // MARK: Mail

    private func mail(_ cast: CaptainLogPeople) -> some View {
        let open = cast.waiting.filter(\.needsAnswer).count
        let standing = cast.commissions.filter { $0.kind == .commission }
        let yardWork = cast.commissions.filter { $0.kind == .builder }.count
        let history = channel
        return VStack(alignment: .leading, spacing: 16) {
            if !cast.waiting.isEmpty {
                InstrumentLabel(open > 0 ? "Waiting on you  ·  \(open)" : "Under way", tone: PortPalette.brass)
                ForEach(cast.waiting) { ask in
                    LogRequestCard(store: store, ask: ask, person: cast.person(ask.person), cast: cast,
                                   fresh: isNew(ask), dock: dock, close: close, meet: meet)
                }
            }
            if !standing.isEmpty || yardWork > 0 {
                InstrumentLabel("Standing work", tone: PortPalette.keyLight)
                ForEach(standing) { ask in
                    LogCommissionLine(store: store, ask: ask, person: cast.person(ask.person), record: record,
                                      registry: registry, dock: dock, close: close)
                }
                if yardWork > 0 {
                    Button { desk = .shipbuilders } label: {
                        Label(yardWork == 1 ? "1 shipbuilder commission  ·  Shipbuilders"
                                            : "\(yardWork) shipbuilder commissions  ·  Shipbuilders",
                              systemImage: "wrench.and.screwdriver")
                    }
                    .buttonStyle(StationKeyStyle(expand: false))
                    .help("Builder work is listed on the Shipbuilders desk · ⌘4")
                    .accessibilityIdentifier("captain.mail.shipbuilders")
                }
            }
            if !cast.waiting.isEmpty || !standing.isEmpty || yardWork > 0 { DockRule() }
            InstrumentLabel("Letters", tone: PortPalette.keyLight)
            if history.isEmpty {
                Text("No letters yet. People write as your career builds a name.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            ForEach(history) { item in
                switch item {
                case .moment(let entry):
                    LogLetter(store: store, record: record, registry: registry, entry: entry,
                              // The captain's own postcard stays signed by the captain.
                              person: entry.id == .postcard ? nil
                                  : LogCast.author(of: entry.id, record: record, registry: registry, catalog: catalog)
                                      .flatMap { cast.person($0.key) },
                              fresh: unread.contains(entry.id), dock: dock, close: close, meet: meet)
                case .dispatch(let run, let visit):
                    LogDispatch(store: store, run: run, visit: visit, cast: cast,
                                fresh: fresh.isNew(visit, in: run), reply: fresh.isNew(.reply, of: visit, in: run),
                                dock: dock, close: close, meet: meet)
                }
                DockRule()
            }
            InstrumentLabel(license.origin.title)
            Text(license.origin.story).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func isNew(_ ask: LogRequest) -> Bool {
        guard case .campaign(let id, let step) = ask.source,
              let run = state.campaigns.first(where: { $0.id == id }),
              let visit = run.visits.last(where: { $0.id == step }) else { return false }
        return fresh.isNew(.request, of: visit, in: run)
    }

    enum ChannelItem: Identifiable {
        case moment(CaptainEntry)
        case dispatch(CampaignRun, CampaignRun.Visit)

        var id: String {
            switch self {
            case .moment(let entry): "moment." + entry.id.rawValue
            case .dispatch(let run, let visit): "dispatch.\(run.id)/\(visit.id)"
            }
        }

        var at: GameTime {
            switch self {
            case .moment(let entry): entry.at
            case .dispatch(_, let visit): visit.decision?.at ?? visit.openedAt
            }
        }
    }

    /// Newest first: license letters and every settled dispatch. An open
    /// dispatch is shown once, as its request above.
    private var channel: [ChannelItem] {
        let letters = record.log.map(ChannelItem.moment)
        let dispatches = state.correspondence.flatMap { run in
            run.visits.filter { $0.decision != nil && catalog.campaign(run.source)?.step($0.id) != nil }
                .map { ChannelItem.dispatch(run, $0) }
        }
        return (letters + dispatches).enumerated().sorted { lhs, rhs in
            lhs.element.at == rhs.element.at ? lhs.offset > rhs.offset : lhs.element.at > rhs.element.at
        }.map(\.element)
    }

    // MARK: People

    private func people(_ cast: CaptainLogPeople) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if cast.people.isEmpty {
                Text("No one has written yet. Letters arrive as your career builds a name.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            let circles = Array(Set(cast.people.map(\.circle))).sorted()
            ForEach(circles, id: \.self) { circle in
                InstrumentLabel(circle.title, tone: PortPalette.keyLight)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12, alignment: .top)],
                          alignment: .leading, spacing: 12) {
                    ForEach(cast.people.filter { $0.circle == circle }) { card in
                        LogPersonKey(person: card, now: state.currentTime) { person = card.key }
                    }
                }
            }
        }
    }

    private func detail(_ card: LogPerson, _ cast: CaptainLogPeople) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            BackKey(destination: "People") { person = nil }
                .accessibilityIdentifier("captain.people.back")
            HStack(alignment: .top, spacing: 16) {
                LogFace(person: card, side: 112)
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentLabel(card.circle.title, tone: PortPalette.keyLight)
                    Text(card.name).font(.system(size: 26, weight: .bold).width(.condensed))
                        .accessibilityAddTraits(.isHeader)
                    Text(card.role).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    if let pack = card.pack {
                        Label("Written by the story pack “\(pack)”", systemImage: "shippingbox")
                            .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.instrumentBlue)
                            .help("A pack you installed. It isn’t one of the game’s own correspondents.")
                            .accessibilityIdentifier("captain.person.pack")
                    }
                }
            }
            let asks = cast.requests(for: card.key)
            if !asks.isEmpty {
                InstrumentLabel("Waiting on you", tone: PortPalette.brass)
                ForEach(asks) { ask in
                    if ask.isCampaign {
                        LogRequestCard(store: store, ask: ask, person: card, cast: cast, fresh: isNew(ask),
                                       dock: dock, close: close)
                    } else {
                        LogCommissionLine(store: store, ask: ask, person: card, record: record, registry: registry,
                                          dock: dock, close: close)
                    }
                }
            }
            InstrumentLabel("What \(card.name) remembers", tone: PortPalette.keyLight)
            if card.memories.isEmpty {
                Text("Nothing on file yet.").font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            ForEach(card.memories) { memory in
                LogMemoryRow(memory: memory, now: state.currentTime)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("captain.person." + card.id)
    }

    // MARK: Standing

    private func standing(_ cast: CaptainLogPeople, narrow: Bool) -> some View {
        let ports = cast.standing
        return VStack(alignment: .leading, spacing: 10) {
            InstrumentLabel("Port standing  ·  \(ports.filter { $0.firstVisit != nil }.count) of \(catalog.stations.count) ports reached",
                            tone: PortPalette.keyLight)
            Text("Two signed deliveries to a port earn 5% more base pay on regular jobs bound there.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: narrow ? 240 : 360), spacing: 18, alignment: .top)],
                      alignment: .leading, spacing: 0) {
                ForEach(ports) { port in
                    VStack(spacing: 0) {
                        DockRule()
                        standingRow(port)
                    }
                }
            }
        }
    }

    private func standingRow(_ port: LogPort) -> some View {
        let count = port.deliveries
        let status = count >= 2 ? "Regular +5%" : count == 1 ? "Known" : port.firstVisit == nil ? "Unvisited" : "Visited"
        return HStack(spacing: 9) {
            WorldBadge(port: port.id, catalog: catalog, size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(catalog.portName(port.id)).font(.system(size: 15, weight: .semibold))
                if let first = port.firstVisit {
                    Text("First call " + GameTimeText.day(first) + (port.home ? "" : "  ·  Far port"))
                        .font(.caption.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
                }
            }
            Spacer(minLength: 0)
            Text(status).foregroundStyle(count >= 2 ? PortPalette.good : PortPalette.secondaryInk)
            Text("\(count)").font(.body.monospacedDigit().bold()).frame(minWidth: 17)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("captain.port." + port.id.rawValue)
        .help(count >= 2 ? "Regular customer: regular jobs bound here pay 5% more."
                         : "\(max(0, 2 - count)) more signed deliveries here for the regular rate.")
    }

    // MARK: Shipbuilders

    private func builders(_ cast: CaptainLogPeople) -> some View {
        let yards = cast.people.filter(\.isBuilder)
        let work = cast.commissions.filter { $0.kind == .builder }
        return VStack(alignment: .leading, spacing: 16) {
            InstrumentLabel("Shipbuilders", tone: PortPalette.keyLight)
            Text("The yards that write to you and the private work they offer.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
            if yards.isEmpty {
                Text("No builder has written yet. Deliveries to their home ports get you noticed.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12, alignment: .top)],
                          alignment: .leading, spacing: 12) {
                    ForEach(yards) { card in
                        LogPersonKey(person: card, now: state.currentTime) { meet(card.key) }
                    }
                }
            }
            if !work.isEmpty {
                DockRule()
                InstrumentLabel("Builder commissions", tone: PortPalette.keyLight)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(work) { ask in
                        LogCommissionLine(store: store, ask: ask, person: cast.person(ask.person), record: record,
                                          registry: registry, dock: dock, close: close)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("captain.commissions")
            }
        }
    }

    // MARK: License

    private var licenseDesk: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                CaptainPhoto(portrait: license.portrait, side: 128)
                    .overlay { Rectangle().stroke(PortPalette.brass.opacity(0.65)) }
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentLabel(license.callsign, tone: PortPalette.keyLight)
                    Text(license.name).font(.system(size: 24, weight: .bold).width(.condensed))
                        .lineLimit(2).minimumScaleFactor(0.76)
                    Text(license.origin.trade).font(.callout.weight(.medium))
                    if license.origin.trade != license.origin.title {
                        Text(license.origin.title).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
            }
            HStack {
                Label(license.home == registry.earth ? "Earth" : catalog.portName(license.home), systemImage: "house")
                Spacer()
                Text("Issued \(GameTimeText.day(record.issued))")
            }
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .foregroundStyle(PortPalette.secondaryInk)
            Label(license.origin.benefit, systemImage: "plus.diamond.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.good)
            DockRule()
            HStack {
                stat("Orders", "\(state.ledger.completedJobs)")
                Spacer()
                stat("Ports", "\(record.visits.count)/\(catalog.stations.count)")
                Spacer()
                stat("Ships", "\(state.player.ownedShips.count)")
            }
            DockRule()
            Text(license.origin.story).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            Image(license.origin.keepsake.rawValue)
                .resizable().interpolation(.high).scaledToFit().frame(maxWidth: 560)
                .clipShape(ClippedPlate(cut: 9))
                .overlay { ClippedPlate(cut: 9).stroke(PortPalette.brass.opacity(0.42)) }
                .accessibilityHidden(true)
        }
    }

    private func stat(_ name: String, _ amount: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            InstrumentLabel(name)
            Text(amount).font(.system(size: 20, weight: .semibold, design: .monospaced))
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Pieces

/// A portrait from the game's own cast, or a stamped seal for anyone else
/// and for art that hasn't shipped yet.
struct LogFace: View {
    let person: LogPerson?
    var fallback: String = "?"
    var side: CGFloat = 54

    var body: some View {
        if let art = ContactArt.available(person?.portrait) {
            Image(art).resizable().interpolation(.high).scaledToFill()
                .frame(width: side, height: side).clipped()
                .overlay { Rectangle().stroke(PortPalette.brass.opacity(0.55)) }
                .accessibilityHidden(true)
        } else {
            WireSeal(mark: .initials(person?.name ?? fallback),
                     tone: person?.isGuest == true ? PortPalette.instrumentBlue : PortPalette.brass)
                .scaleEffect(side / 66).frame(width: side, height: side)
        }
    }
}

/// "Day 4,210 · 3.1 years ago" so an old incident reads like history.
enum LogDate {
    static func text(_ at: GameTime, now: GameTime) -> String {
        let age = now.elapsedSeconds - at.elapsedSeconds
        return GameTimeText.day(at) + (age >= 365 * 86_400 ? "  ·  " + GameTimeText.duration(age) + " ago" : "")
    }
}

/// A lane's terms, without guessing at fuel or flight costs: the gross pay
/// and the most a fast delivery adds. Pass the posted offer's lane where
/// there is one, so personal rates are included.
enum LogPay {
    static func gross(_ lane: FreightLane) -> String { lane.payment.credits }

    static func bonus(_ lane: FreightLane) -> String? {
        let most = max(lane.earlyBonus, lane.priorityBonus)
        return most > 0 ? "+ up to \(most.credits) early" : nil
    }

    static func cargo(_ lane: FreightLane, catalog: GameCatalog) -> String {
        "\(lane.quantity) × \(catalog.good(lane.commodity))"
    }

    static func route(_ lane: FreightLane, catalog: GameCatalog) -> String {
        catalog.portName(lane.origin) + " → " + catalog.portName(lane.destination)
    }
}

private struct NewTag: View {
    var label = "New letter"

    var body: some View {
        Text("NEW").font(.system(size: 10, weight: .heavy, design: .monospaced))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .foregroundStyle(PortPalette.actionInk).background(PortPalette.keyLight, in: Capsule())
            .accessibilityLabel(label)
            .accessibilityIdentifier("captain.new")
    }
}

private struct LogPersonKey: View {
    let person: LogPerson
    let now: GameTime
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 11) {
                LogFace(person: person, side: 58)
                VStack(alignment: .leading, spacing: 3) {
                    Text(person.name).font(.headline).lineLimit(1)
                    Text(person.role).font(.caption).foregroundStyle(PortPalette.secondaryInk).lineLimit(2)
                    if let pack = person.pack {
                        Text("Story pack · " + pack).font(.caption.bold()).foregroundStyle(PortPalette.instrumentBlue)
                            .lineLimit(1)
                    }
                    if person.waiting > 0 {
                        Text("Waiting on you").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                    } else if let last = person.lastHeard {
                        let heard = "Last " + GameTimeText.day(last)
                        Text(heard).font(.caption.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PortPalette.instrument, in: ClippedPlate())
            .overlay { ClippedPlate().stroke(person.waiting > 0 ? PortPalette.brass.opacity(0.7) : PortPalette.seam) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityLabel(person.name + ", " + person.role + (person.waiting > 0 ? ", waiting on you" : ""))
        .accessibilityIdentifier("captain.people." + person.id)
        .help(tip)
    }

    private var tip: String {
        guard let last = person.lastHeard else { return "Read what \(person.name) remembers" }
        return "Read what \(person.name) remembers · last heard " + LogDate.text(last, now: now)
    }
}

private struct LogMemoryRow: View {
    let memory: LogMemory
    let now: GameTime

    var body: some View {
        let (icon, tone): (String, Color) = switch memory.kind {
        case .letter: ("envelope.open.fill", PortPalette.instrumentBlue)
        case .sent: ("paperplane.fill", PortPalette.instrumentBlue)
        case .delivered: ("checkmark.seal.fill", PortPalette.good)
        case .declined: ("hand.raised.fill", PortPalette.brass)
        case .missed: ("clock.badge.xmark", PortPalette.warning)
        }
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: icon).foregroundStyle(tone).frame(width: 22).padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(memory.title).font(.callout.bold()).foregroundStyle(memory.kind == .letter ? PortPalette.ink : tone)
                    Spacer(minLength: 6)
                    Text(LogDate.text(memory.at, now: now)).font(.caption.monospacedDigit())
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                Text(memory.detail).font(.callout).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// A personal letter from the license record, with its voice clip,
/// keepsake, project link and postcard exactly as before.
private struct LogLetter: View {
    @Environment(\.openWire) private var openWire
    @Environment(\.consoleSound) private var console
    let store: GameStore
    let record: CaptainRecord
    let registry: MerchantRegistry
    let entry: CaptainEntry
    let person: LogPerson?
    let fresh: Bool
    let dock: Dock?
    let close: () -> Void
    let meet: (LogPerson.Key) -> Void

    private var catalog: GameCatalog { store.catalog }
    private var license: CaptainLicense { record.license }

    var body: some View {
        let note = record.message(entry.id, catalog: catalog)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                face(note.from)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(note.subject).font(.system(size: 17, weight: .bold))
                        if fresh { NewTag() }
                    }
                    Text(person?.name ?? note.from).font(.callout.weight(.semibold))
                        .foregroundStyle(PortPalette.instrumentBlue)
                }
                Spacer(minLength: 0)
                if let window = console.window,
                   let clip = RadioLibrary.shared.message(entry.id, origin: license.origin) {
                    let playing = GameSound.shared.radio.playingID == clip.id
                    Button {
                        GameSound.shared.listen(clip.id, channel: note.from, window: window)
                    } label: {
                        Image(systemName: playing ? "stop.fill" : "waveform")
                            .frame(width: 36, height: 36).contentShape(Rectangle())
                    }
                    .buttonStyle(.console)
                    .foregroundStyle(PortPalette.instrumentBlue)
                    .disabled(GameSound.shared.settings.quiet || GameSound.shared.settings.muted ||
                              GameSound.shared.settings.radio.voices == 0)
                    .help(playing ? "Stop transmission" : "Play voice message")
                    .accessibilityLabel((playing ? "Stop message from " : "Play message from ") + note.from)
                    .accessibilityIdentifier("captain.audio." + entry.id.rawValue)
                }
                Text(LogDate.text(entry.at, now: store.state.currentTime)).font(.caption.monospacedDigit())
                    .foregroundStyle(PortPalette.secondaryInk)
            }
            Text(note.text).font(.system(size: 15)).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let brief = store.projects.first(where: { $0.latest?.id == entry.id }) {
                Button {
                    close()
                    openWire.project(brief.site, dock: dock)
                } label: {
                    Label("View " + brief.site.name, systemImage: "building.2.crop.circle")
                }
                .buttonStyle(StationKeyStyle(expand: false))
                .accessibilityIdentifier("captain.project")
            }
            if entry.id == .licensed {
                Image(license.origin.keepsake.rawValue)
                    .resizable().interpolation(.high).scaledToFit().frame(maxWidth: 560)
                    .clipShape(ClippedPlate(cut: 9))
                    .overlay { ClippedPlate(cut: 9).stroke(PortPalette.brass.opacity(0.42)) }
                    .padding(.top, 5)
                    .accessibilityHidden(true)
            }
            if entry.id == registry.postcardPrompt && !record.received(.postcard) {
                // Posting files the card in the log; the open log marks it
                // read with whatever else it is already showing, and no more.
                Button { store.send(.sendPostcard) } label: {
                    Label("Send postcard to Tamsin", systemImage: "paperplane.fill")
                }
                .buttonStyle(StationKeyStyle(primary: true, expand: false))
                .accessibilityIdentifier("captain.postcard")
            }
        }
        .padding(fresh ? 10 : 0)
        .background(fresh ? PortPalette.brass.opacity(0.07) : .clear, in: ClippedPlate())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("captain.letter." + entry.id.rawValue)
    }

    @ViewBuilder private func face(_ from: String) -> some View {
        if let person {
            Button { meet(person.key) } label: { LogFace(person: person, side: 46) }
                .buttonStyle(.console)
                .help("Read what \(person.name) remembers")
                .accessibilityLabel("Open " + person.name)
        } else if entry.id == .gardens || entry.id == .postcard {
            CaptainPhoto(portrait: license.portrait, side: 46)
        } else if let art = authority {
            Image(art).resizable().interpolation(.high).frame(width: 46, height: 46).accessibilityHidden(true)
        } else {
            LogFace(person: nil, fallback: from, side: 46)
        }
    }

    private var authority: String? {
        let port = entry.id == .homecoming ? license.home : registry.milestone(entry.id)?.authorityAt
        return port.flatMap { catalog.stations[$0]?.visualIdentity.authorityPortraitAssetName }
    }
}

/// A settled campaign letter in the history, with the reply it earned.
/// The whole thread, and anything it set off, stays in the Inbox.
private struct LogDispatch: View {
    @Environment(\.openWire) private var openWire
    let store: GameStore
    let run: CampaignRun
    let visit: CampaignRun.Visit
    let cast: CaptainLogPeople
    let fresh: Bool
    let reply: Bool
    let dock: Dock?
    let close: () -> Void
    let meet: (LogPerson.Key) -> Void

    var body: some View {
        let catalog = store.catalog
        if let arc = catalog.campaign(run.source), let step = arc.step(visit.id), let decision = visit.decision {
            let key = LogCast.person(step.sender, in: arc, source: run.source, catalog: catalog).key
            let card = cast.person(key)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Button { meet(key) } label: { LogFace(person: card, fallback: step.sender, side: 46) }
                        .buttonStyle(.console)
                        .help("Read what \(card?.name ?? step.sender) remembers")
                        .accessibilityLabel("Open " + (card?.name ?? step.sender))
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text(arc.title).font(.system(size: 17, weight: .bold))
                            if fresh { NewTag(label: reply ? "New reply" : "New letter") }
                        }
                        Text(card?.signature ?? step.sender)
                            .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.instrumentBlue)
                    }
                    Spacer(minLength: 0)
                    Text(LogDate.text(visit.openedAt, now: store.state.currentTime)).font(.caption.monospacedDigit())
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                Text(step.message).font(.system(size: 15)).lineSpacing(3).lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                status(decision, job: step.jobs.first { $0.id == decision.job }?.name)
                if let reply = decision.outcome(in: step)?.message, !reply.isEmpty {
                    Text(reply).font(.callout).lineSpacing(2).foregroundStyle(PortPalette.ink).lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) { Rectangle().fill(PortPalette.seam).frame(width: 2) }
                }
                Button {
                    close()
                    openWire.campaign(run, dock: dock)
                } label: {
                    Label("Open in Inbox", systemImage: "tray.full")
                }
                .buttonStyle(StationKeyStyle(expand: false))
                .help("Read the whole thread in System Wire → Inbox")
                .accessibilityIdentifier("captain.dispatch.\(run.id)/\(visit.id)")
            }
            .padding(fresh ? 10 : 0)
            .background(fresh ? PortPalette.brass.opacity(0.07) : .clear, in: ClippedPlate())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("captain.history.\(run.id)/\(visit.id)")
        }
    }

    private func status(_ decision: CampaignRun.Decision, job: String?) -> some View {
        let (text, tone): (String, Color) = switch decision.reason {
        case .delivered: ("Delivered" + (job.map { " · " + $0 } ?? ""), PortPalette.good)
        case .declined: ("Declined", PortPalette.brass)
        case .missed: ("Deadline passed", PortPalette.warning)
        }
        return Label(text + "  ·  " + GameTimeText.day(decision.at), systemImage: "checkmark.seal")
            .font(.callout.bold()).foregroundStyle(tone)
    }
}

/// Something a person is waiting on: the letter, each bid's route, cargo
/// and posted pay, the date, and the existing ways to act on it. Nothing
/// here signs, books, spends or moves the clock.
struct LogRequestCard: View {
    @Environment(\.openWire) private var openWire
    let store: GameStore
    let ask: LogRequest
    let person: LogPerson?
    let cast: CaptainLogPeople
    var fresh = false
    let dock: Dock?
    let close: () -> Void
    var meet: ((LogPerson.Key) -> Void)? = nil

    private var state: GameState { store.state }
    private var catalog: GameCatalog { store.catalog }
    private var here: StationID? { state.activeJourney == nil ? state.player.currentStation : nil }
    private var prominent: Bool { ask.kind == .personal && ask.needsAnswer }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let letter = ask.letter {
                Text(letter).font(.system(size: 15)).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            due
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(ask.bids.enumerated()), id: \.element.id) { index, bid in
                    row(bid, index: index)
                }
            }
            if ask.bids.count > 1 && ask.needsAnswer {
                Label("Deliver one bid and the other closes.", systemImage: "arrow.triangle.branch")
                    .font(.callout.bold()).foregroundStyle(PortPalette.brass)
                    .accessibilityIdentifier("captain.request.closes." + ask.id)
            }
            if let warning = ask.warning, ask.needsAnswer {
                Text(warning).font(.callout).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
            }
            if ask.needsAnswer { actions }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(prominent ? PortPalette.selected.opacity(0.4) : PortPalette.instrument, in: ClippedPlate())
        .overlay {
            ClippedPlate().stroke(ask.needsAnswer ? PortPalette.brass.opacity(prominent ? 0.85 : 0.55) : PortPalette.seam,
                                  lineWidth: prominent ? 1.5 : 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("captain.request." + ask.id)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            if let meet, let person {
                Button { meet(person.key) } label: { LogFace(person: person, fallback: ask.sender, side: 54) }
                    .buttonStyle(.console)
                    .help("Read what \(person.name) remembers")
                    .accessibilityLabel("Open " + person.name)
            } else {
                LogFace(person: person, fallback: ask.sender, side: 54)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(ask.title).font(.system(size: 18, weight: .bold))
                    if fresh { NewTag() }
                }
                Text(person?.signature ?? ask.sender)
                    .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.instrumentBlue)
            }
            Spacer(minLength: 0)
            if let opened = ask.opened {
                Text(LogDate.text(opened, now: state.currentTime)).font(.caption.monospacedDigit())
                    .foregroundStyle(PortPalette.secondaryInk)
            }
        }
    }

    @ViewBuilder private var due: some View {
        if let signed = ask.carrying {
            Label("Signed · \(signed.lane.name) aboard for \(catalog.portName(signed.destination)), due \(GameTimeText.day(signed.dueAt))",
                  systemImage: "shippingbox.fill")
                .font(.callout.bold()).foregroundStyle(PortPalette.good)
        } else if let deadline = ask.deadline {
            let left = deadline.elapsedSeconds - state.currentTime.elapsedSeconds
            let text = ask.lapsed ? "Deadline passed " + GameTimeText.day(deadline) + "  ·  filing on the next clock tick"
                                  : "Deliver by " + GameTimeText.day(deadline) + "  ·  " + Self.left(left)
            Label(text, systemImage: ask.lapsed ? "clock.badge.xmark" : "clock")
                .font(.callout.monospacedDigit().bold())
                .foregroundStyle(ask.lapsed ? PortPalette.warning : left < 7 * 86_400 ? PortPalette.keyLight : PortPalette.ink)
                .accessibilityIdentifier("captain.request.due." + ask.id)
        }
    }

    private func local(_ offer: FreightOffer) -> Bool { here == offer.origin }

    /// Whole days once the deadline is a few days off; hours near the end.
    static func left(_ seconds: Int64) -> String {
        let days = seconds / 86_400
        return days >= 3 ? "\(days.formatted()) days left" : GameTimeText.interval(seconds) + " left"
    }

    private func row(_ bid: LogBid, index: Int) -> some View {
        let lane = bid.offer.lane
        let aboard = ask.carrying == bid.offer
        let customer = cast.person(bid.sender)
        return HStack(alignment: .center, spacing: 10) {
            LogFace(person: customer, fallback: bid.senderName, side: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(bid.name).font(.callout.bold())
                    if !bid.senderName.isEmpty {
                        Text("for " + bid.senderName).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
                .lineLimit(1)
                Text(LogPay.route(lane, catalog: catalog) + "  ·  " + LogPay.cargo(lane, catalog: catalog))
                    .font(.callout).foregroundStyle(PortPalette.ink).lineLimit(2)
                pickup(bid.offer, aboard: aboard)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text(LogPay.gross(lane)).font(.callout.monospacedDigit().bold())
                if let bonus = LogPay.bonus(lane) {
                    Text(bonus).font(.caption.monospacedDigit().bold()).foregroundStyle(PortPalette.good)
                }
            }
            if ask.needsAnswer, let dock, local(bid.offer),
               dock.desk.jobs(to: bid.offer.destination).contains(where: { $0.id == bid.offer.id }) {
                Button {
                    close()
                    dock.reviewJob(bid.offer)
                } label: {
                    Label("Review", systemImage: "doc.text.magnifyingglass")
                }
                .buttonStyle(StationKeyStyle(primary: true, expand: false))
                .help("Open the terms in Jobs. Nothing is signed until you sign there.")
                .accessibilityIdentifier("captain.review.\(bid.offer.id)")
            }
        }
        .padding(8)
        .background(PortPalette.deepSteel.opacity(0.55), in: ClippedPlate(cut: 4))
        .overlay { ClippedPlate(cut: 4).stroke(aboard ? PortPalette.good.opacity(0.7) : PortPalette.seam.opacity(0.7)) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bid \(index + 1) of \(ask.bids.count): \(bid.name)")
        .accessibilityIdentifier("captain.bid.\(bid.offer.id)")
    }

    @ViewBuilder private func pickup(_ offer: FreightOffer, aboard: Bool) -> some View {
        if aboard {
            Label("Aboard", systemImage: "shippingbox.fill").font(.caption.bold()).foregroundStyle(PortPalette.good)
        } else if !ask.needsAnswer {
            // Signed or lapsed: the other bid is no longer the captain's to load.
            EmptyView()
        } else if local(offer) {
            Label("Loads here", systemImage: "mappin.and.ellipse").font(.caption.bold()).foregroundStyle(PortPalette.good)
        } else {
            Label("Pickup at " + catalog.portName(offer.origin), systemImage: "arrow.turn.up.right")
                .font(.caption.bold()).foregroundStyle(PortPalette.keyLight)
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 6) {
            if ask.offers.contains(where: { !local($0) }) {
                Label("Pickup flight costs extra. Look for a paying load on the way.", systemImage: "lightbulb")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("captain.request.tip." + ask.id)
            }
            if case .campaign(let id, _) = ask.source, let run = state.correspondence.first(where: { $0.id == id }) {
                HStack(spacing: 10) {
                    Button {
                        close()
                        openWire.campaign(run, dock: dock)
                    } label: {
                        Label(ask.offers.count > 1 ? "Compare bids in Inbox" : "Open in Inbox", systemImage: "tray.full")
                    }
                    .buttonStyle(StationKeyStyle(primary: !ask.offers.contains(where: local), expand: false))
                    .help(dock == nil ? "Read and compare the bids in System Wire → Inbox. Nothing is signed or booked."
                                      : "System Wire → Inbox estimates both flights’ net and can plot a course to the pickup. Nothing is signed or booked.")
                    .accessibilityIdentifier("captain.open.\(run.id)")
                    Text(hint).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var hint: String {
        let remote = ask.offers.contains { !local($0) }
        // Flight estimates and the pickup plot need a ship at a berth.
        let inbox = dock == nil ? "The Inbox estimates flights once you’re docked with a ship."
            : remote ? "The Inbox estimates both flights and can plot the pickup." : "Decline from the Inbox."
        if let flight = state.activeJourney {
            return "In flight to \(catalog.portName(flight.destination)). " + inbox
        }
        if state.passage != nil { return "Aboard a Starliner. " + inbox }
        if state.beltFlight != nil { return "On a belt shift. " + inbox }
        if state.player.currentStation != nil, state.player.boardedShip == nil { return "On foot. Board a ship to sign. " + inbox }
        return inbox
    }
}

/// One private commission, compact: who offers it, each lane's route,
/// cargo and posted pay, and how many loads remain.
struct LogCommissionLine: View {
    let store: GameStore
    let ask: LogRequest
    let person: LogPerson?
    let record: CaptainRecord
    let registry: MerchantRegistry
    let dock: Dock?
    let close: () -> Void

    var body: some View {
        if case .commission(let id) = ask.source, let job = registry.commission(id) {
            let catalog = store.catalog
            HStack(alignment: .top, spacing: 11) {
                LogFace(person: person, fallback: ask.sender, side: 40)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(ask.title).font(.callout.bold())
                        Text(person?.name ?? ask.sender).font(.callout).foregroundStyle(PortPalette.instrumentBlue)
                        Spacer(minLength: 4)
                        if job.limit > 1 {
                            Text("\(max(0, job.limit - record.completed(job.id))) of \(job.limit) loads left")
                                .font(.caption.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
                        }
                    }
                    .lineLimit(1)
                    ForEach(job.lanes, id: \.id) { base in
                        // The posted offer carries any personal rate; until
                        // one is posted, the catalog's base pay is shown as such.
                        let posted = store.state.board.offers.first { $0.commission == job.id && $0.lane.id == base.id }?.lane
                        let lane = posted ?? base
                        HStack(spacing: 8) {
                            Text(LogPay.route(lane, catalog: catalog) + "  ·  " + LogPay.cargo(lane, catalog: catalog))
                                .font(.callout).lineLimit(1).minimumScaleFactor(0.85)
                            Spacer(minLength: 4)
                            Text(LogPay.gross(lane) + (posted == nil ? " base" : ""))
                                .font(.callout.monospacedDigit().bold())
                            if let bonus = LogPay.bonus(lane) {
                                Text(bonus).font(.caption.monospacedDigit().bold()).foregroundStyle(PortPalette.good)
                            }
                        }
                    }
                    CommissionRow(store: store, record: record, job: job, dock: dock, close: close)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PortPalette.instrument, in: ClippedPlate())
            .overlay { ClippedPlate().stroke(PortPalette.seam) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("captain.commission." + id.rawValue)
        }
    }
}

/// The live part of a commission: the signed load, review links to Jobs
/// when an offer is on this desk, or where to look for one.
struct CommissionRow: View {
    let store: GameStore
    let record: CaptainRecord
    let job: CommissionDefinition
    let dock: Dock?
    let close: () -> Void

    var body: some View {
        let state = store.state
        let catalog = store.catalog
        let jobs = state.board.offers.contains { $0.commission != nil }
            ? dock?.desk.jobs.filter { $0.offer.commission == job.id } ?? [] : []
        VStack(alignment: .leading, spacing: 6) {
            if let signed = state.activeJourney?.manifest.contract, signed.commission == job.id {
                Label("\(signed.lane.name) · En route to \(catalog.portName(signed.destination))",
                      systemImage: "shippingbox.fill")
                    .font(.callout.bold()).foregroundStyle(PortPalette.good)
            } else {
                if let dock {
                    ForEach(jobs) { candidate in
                        Button {
                            close()
                            dock.reviewJob(candidate.offer)
                        } label: {
                            HStack(spacing: 8) {
                                Text("Review " + candidate.offer.lane.name).font(.callout.bold())
                                Spacer(minLength: 6)
                                Text("Sign by \(GameTimeText.stamp(candidate.offer.acceptUntil))")
                                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                                Image(systemName: "chevron.right")
                            }.padding(5)
                        }
                        .buttonStyle(StationKeyStyle())
                        .help("Open the terms in Jobs. Nothing is signed until you sign there.")
                        .accessibilityIdentifier("captain.review.\(candidate.offer.id)")
                    }
                }
                Text(instructions(offered: !jobs.isEmpty))
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func instructions(offered: Bool) -> String {
        if offered { return "On this desk now. Select a load to review its terms." }
        let catalog = store.catalog
        let ports = Set(job.lanes.map(\.origin))
        let whereTo = ports.count == 1 ? "Jobs at \(catalog.portName(job.lanes[0].origin))" : "the local Jobs board"
        return "Check \(whereTo) with a ship. Offers depend on stock and a reachable deadline."
    }
}
