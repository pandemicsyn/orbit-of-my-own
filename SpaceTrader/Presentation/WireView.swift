import GameCore
import SwiftUI

/// The same receiver can be opened from a berth, a liner or a flight.
struct WireRequest {
    var id: String?
    var projectID: String?
    var worksID: String?
    var awardID: String?
    var campaignID: String?
    var productionID: String?
    var dock: Dock?
    var passage: (@MainActor (StationID) -> Void)?
}

struct WireOpener: Sendable {
    let present: @MainActor @Sendable (WireRequest) -> Void

    @MainActor func works(_ id: String, dock: Dock?) {
        present(WireRequest(worksID: id, dock: dock))
    }

    @MainActor func project(_ site: StationProject, dock: Dock?) {
        present(WireRequest(projectID: site.id, dock: dock))
    }

    @MainActor func campaign(_ run: CampaignRun, dock: Dock?) {
        present(WireRequest(campaignID: run.id, dock: dock))
    }

    @MainActor func award(_ entry: SupplyDecision, dock: Dock?) {
        present(WireRequest(awardID: entry.id, dock: dock))
    }

    @MainActor func callAsFunction(
        _ event: WorldEvent? = nil, dock: Dock? = nil, passage: (@MainActor (StationID) -> Void)? = nil
    ) {
        present(WireRequest(id: event?.id, dock: dock, passage: passage))
    }
}

extension EnvironmentValues {
    @Entry var openWire = WireOpener { _ in }
}

private enum WireChannel: String, CaseIterable {
    case live = "Live"
    case inbox = "Inbox"
    case projects = "Projects"
    case works = "Works"
    case awards = "Awards"
    case yards = "Yards"
    case log = "Archive"
    case guide = "Guide"
}

private struct Edition: Identifiable {
    let kind: WorldEventKind
    let title, subtitle: String
    var story: WorldStory?
    var event: WorldEvent?
    var source: StoryReference? { event?.source ?? story?.source }
    var id: String {
        if let event { return event.id }
        if let source, !source.isBundled { return "\(source.namespace)/\(source.story)" }
        return kind.rawValue
    }
}

struct WireView: View {
    let store: GameStore
    let request: WireRequest
    let navigation: GameNavigation
    let close: () -> Void
    @State private var channel: WireChannel
    @State private var selected: String?
    @State private var showingLibrary = false
    @Environment(\.dynamicTypeSize) private var textSize
    private var state: GameState { store.state }

    init(store: GameStore, request: WireRequest, navigation: GameNavigation, close: @escaping () -> Void) {
        self.store = store
        self.request = request
        self.navigation = navigation
        self.close = close
        let choice = store.state.world?.history.first(where: { $0.id == request.id })
        let closed = choice.map { $0.endsAt <= store.state.currentTime } ?? false
        let initial: WireChannel = closed ? .log : store.state.world == nil ? .guide : .live
        let focus: WireChannel = request.awardID != nil ? .awards : request.projectID == nil ? initial : .projects
        let story: WireChannel = request.campaignID == nil ? focus : .inbox
        let active: WireChannel = request.productionID == nil ? story : .yards
        _channel = State(initialValue: request.worksID == nil ? active : .works)
        let company = request.worksID ?? request.productionID ?? request.campaignID
        _selected = State(initialValue: company ?? request.awardID ?? request.projectID ?? request.id)
    }

    private var editions: [Edition] {
        if [.projects, .works, .awards, .inbox, .yards].contains(channel) { return [] }
        if channel == .guide {
            let kinds: [WorldEventKind] = [.storm, .strike, .printer, .dust, .conveyor, .lift, .relay, .foundry,
                                           .festival, .ice, .orchard, .yard, .convoy, .migration, .scrap, .heat]
            let stories = store.catalog.stories
            let guides: [Edition] = kinds.compactMap { kind in
                guard let story = stories.first(where: { $0.kind == kind && $0.source?.isBundled != false }) else { return nil }
                return Edition(kind: kind, title: kind.guideTitle,
                               subtitle: kind.isBreakthrough ? "Breakthrough" : story.scope.rawValue, story: story)
            }
            return guides + stories.filter { $0.source?.isBundled == false }.map {
                Edition(kind: $0.kind, title: $0.title, subtitle: "Pack  ·  " + $0.scope.rawValue, story: $0)
            }
        }
        let news = (state.world?.history ?? []).filter { (channel == .live) == ($0.endsAt > state.currentTime) }
        return news.map { event in
            let phase = event.phase(at: state.currentTime)
            let summary = phase == .closed ? GameTimeText.day(event.announcedAt) : phase.rawValue
            return Edition(kind: event.kind, title: event.title(at: state.currentTime),
                           subtitle: "\(summary) · \(event.scope.rawValue)", event: event)
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let short = proxy.size.height < 500 && proxy.size.width >= 595
            let wide = (proxy.size.width >= 730 || short) && !textSize.isAccessibilitySize
            let rail = short ? max(190, min(235, proxy.size.width * 0.31)) : min(334, max(249, proxy.size.width * 0.29))
            let rows = editions
            let current = rows.first(where: { $0.id == selected }) ?? rows.first
            VStack(spacing: 0) {
                masthead(wide: wide, short: short)
                    .guideVoice(channel == .live || channel == .guide ? .wire : nil)
                GuideSubtitle(forLesson: .wire)
                if channel == .live, let run = state.correspondence.first, run.active != nil {
                    CampaignLink(run: run, catalog: store.catalog) {
                        selected = run.id
                        channel = .inbox
                    }
                    .padding(.horizontal, wide ? 22 : 14)
                    .background(PortPalette.instrument)
                    DockRule()
                } else if channel == .live, let entry = state.supplyDecisions.first(where: { $0.award == nil }) {
                    SupplyLink(entry: entry) {
                        selected = entry.id
                        channel = .awards
                    }
                    .padding(.horizontal, wide ? 22 : 14)
                    .background(PortPalette.instrument)
                    DockRule()
                } else if channel == .live, let report = store.worksBulletin {
                    WorksLink(report: report, catalog: store.catalog) {
                        selected = report.id
                        channel = .works
                    }
                    .padding(.horizontal, wide ? 22 : 14)
                    .background(PortPalette.instrument)
                    DockRule()
                } else if channel == .live, let news = store.projectNews {
                    ProjectLink(brief: news, headline: news.latest?.message.subject) {
                        selected = news.site.id
                        channel = .projects
                    }
                    .padding(.horizontal, wide ? 22 : 14)
                    .background(PortPalette.instrument)
                    DockRule()
                } else if channel == .live, let line = store.latestShipyard,
                          state.currentTime < line.date.addingDays(90) {
                    ShipyardLink(line: line) {
                        selected = line.id
                        channel = .yards
                    }
                    .padding(.horizontal, wide ? 22 : 14)
                    .background(PortPalette.instrument)
                    DockRule()
                }
                if channel == .works {
                    WorksRegister(store: store, request: request, selected: $selected, wide: wide && !short, close: close)
                } else if channel == .yards {
                    ShipBulletins(store: store, selected: $selected, wide: wide && !short) { model, listing in
                        navigation.showDealer(model, listing: listing)
                        close()
                    }
                } else if channel == .inbox {
                    CampaignInbox(store: store, request: request, selected: $selected, wide: wide, close: close)
                } else if channel == .awards {
                    SupplyRegister(store: store, request: request, selected: $selected, close: close)
                } else if channel == .projects {
                    StationProjects(store: store, request: request, selected: $selected,
                                    wide: wide && !short, low: proxy.size.height < 865, close: close)
                } else if let current {
                    if wide {
                        HStack(spacing: 0) {
                            index(rows, current: current, wide: true, tight: short).frame(width: rail)
                            Rectangle().fill(PortPalette.seam).frame(width: 1)
                            article(current, wide: proxy.size.width - rail >= 480, short: short)
                        }
                    } else {
                        index(rows, current: current, wide: false)
                        article(current, wide: false, short: short)
                    }
                } else {
                    quiet
                }
            }
            .frame(maxWidth: 1_280, maxHeight: .infinity, alignment: .top)
            .background(PortPalette.deepSteel)
            .frame(maxWidth: .infinity)
            .onChange(of: current?.id, initial: true) {
                if let current { selected = current.id }
            }
        }
        .background(PortPalette.deepSteel.ignoresSafeArea())
        .onChange(of: state.world != nil) { if state.world != nil && channel == .guide { channel = .live; selected = nil } }
        .foregroundStyle(PortPalette.ink)
        .tint(PortPalette.brass)
        .accessibilityAction(.escape, close)
        // The library opens over the dimmed game, not in a Mac sheet, so
        // its own decisions stack above it and Escape steps back one level.
        .gameWorkspace(isPresented: $showingLibrary) {
            GameWorkspace("Wire library", department: "System Wire", showsHeader: false,
                          identifier: "wire.library.workspace") {
                WireLibrary(store: store, readCampaign: { read($0, in: .inbox) },
                            readProduction: { read($0, in: .yards) }, readWorks: { read($0, in: .works) })
            }
        }
        .selectionSound(selected)
        .sensoryFeedback(.selection, trigger: selected)
    }

    /// Leave the library for the filing an install just added.
    private func read(_ id: String, in next: WireChannel) {
        selected = id
        channel = next
        showingLibrary = false
    }

    private func masthead(wide: Bool, short: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: short ? 6 : 12) {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: wide && !short ? 25 : 20, weight: .bold))
                    .foregroundStyle(PortPalette.brass)
                Text("SYSTEM WIRE").tracking(1)
                    .font(.system(size: wide && !short ? 23 : 19, weight: .heavy).width(.condensed))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if wide {
                    channels.frame(maxWidth: short ? 392 : 625)
                    Spacer(minLength: 0)
                }
                if !short {
                    Text(GameTimeText.day(state.currentTime).uppercased())
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                Button { showingLibrary = true } label: {
                    Image(systemName: "books.vertical").font(.system(size: 17, weight: .semibold))
                        .frame(width: 32, height: 44).contentShape(Rectangle())
                        .overlay(alignment: .topTrailing) {
                            if store.agentLink.proposal != nil {
                                Circle().fill(PortPalette.good).frame(width: 8, height: 8).padding(.top, 6)
                            }
                        }
                }
                .buttonStyle(.console).foregroundStyle(PortPalette.keyLight)
                .accessibilityLabel("Wire library").accessibilityIdentifier("wire.library")
                .accessibilityValue(store.agentLink.proposal == nil ? "" : "New pack awaiting review")
                .help("Wire library · Story packs, surprises and agent access")
                CloseKey(panel: "System Wire", action: close)
                    .accessibilityIdentifier("wire.close")
            }
            .lineLimit(1).minimumScaleFactor(0.72)
            .frame(minHeight: wide && !short ? 63 : 47)
            .padding(.leading, wide ? 22 : 15).padding(.trailing, wide ? 16 : 7)
            if !wide {
                ScrollView(.horizontal, showsIndicators: false) {
                    channels.fixedSize(horizontal: true, vertical: false).padding(.horizontal, 12)
                }.frame(height: 46)
            }
            DockRule()
        }
        .background(LinearGradient(colors: [PortPalette.keyBase, PortPalette.instrument], startPoint: .top, endPoint: .bottom))
    }

    private var channels: some View {
        HStack(spacing: 4) {
            let available = WireChannel.allCases.filter {
                ($0 != .works || !store.catalog.settlements.isEmpty || !store.catalog.workshops.isEmpty) &&
                ($0 != .inbox || !state.correspondence.isEmpty) &&
                ($0 != .yards || store.catalog.contentPacks.contains(where: \.hasFiling)) &&
                ($0 != .projects || !store.catalog.projects.isEmpty) && ($0 != .awards || !state.supplyDecisions.isEmpty)
            }
            ForEach(available, id: \.self) { item in
                let active = channel == item
                Button {
                    if !active { selected = nil; channel = item }
                } label: {
                    HStack(spacing: 6) {
                        Text(item.rawValue)
                        if item == .works && store.worksBulletin != nil ||
                            item == .inbox && state.campaigns.contains(where: { $0.active != nil }) {
                            Circle().fill(PortPalette.brass).frame(width: 6, height: 6)
                        } else if item == .live {
                            Text("\(state.liveEvents.count)")
                                .foregroundStyle(active ? PortPalette.brass : PortPalette.secondaryInk)
                                .monospacedDigit()
                        }
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(active ? PortPalette.brass : PortPalette.secondaryInk)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(active ? PortPalette.selected.opacity(0.55) : .clear, in: ClippedPlate(cut: 4))
                    .overlay(alignment: .bottom) {
                        if active { Rectangle().fill(PortPalette.brass).frame(height: 2) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.console)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("wire.\(item.rawValue.lowercased())")
            }
        }
    }

    private func index(_ rows: [Edition], current: Edition, wide: Bool, tight: Bool = false) -> some View {
        ScrollViewReader { reader in
            ScrollView(wide ? .vertical : .horizontal) {
                if wide {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            indexEntry(row, active: row.id == current.id, wide: true, tight: tight)
                        }
                        if channel == .live { WireTicker(state: state, catalog: store.catalog) { selected = $0 } }
                    }
                } else {
                    LazyHStack(spacing: 0) {
                        ForEach(rows) { row in
                            indexEntry(row, active: row.id == current.id, wide: false)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: wide ? .infinity : 74)
            .background(PortPalette.instrument.opacity(0.65))
            .overlay(alignment: .bottom) { DockRule() }
            .onChange(of: current.id, initial: true) { reader.scrollTo(current.id, anchor: wide ? nil : .center) }
        }
    }

    private func indexEntry(_ row: Edition, active: Bool, wide: Bool, tight: Bool = false) -> some View {
        let roomy = wide && !tight
        return Button {
            selected = row.id
        } label: {
            HStack(spacing: roomy ? 12 : 8) {
                store.catalog.wireImage(row.kind, source: row.source).resizable().interpolation(.none).scaledToFill()
                    .frame(width: roomy ? 81 : 49, height: roomy ? 58 : 46)
                    .clipShape(ClippedPlate(cut: 4))
                    .overlay { ClippedPlate(cut: 4).stroke(active ? PortPalette.brass : PortPalette.seam) }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.subtitle.uppercased())
                        .font(.system(size: roomy ? 11 : 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(active ? PortPalette.brass : PortPalette.secondaryInk)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Text(row.title).font(.system(size: roomy ? 16 : 14, weight: .semibold))
                        .lineLimit(2).minimumScaleFactor(0.85).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, roomy ? 14 : 10)
            .frame(maxWidth: .infinity, minHeight: roomy ? 91 : 74, alignment: .leading)
            .frame(width: wide ? nil : 214)
            .background(active ? PortPalette.selected : .clear)
            .overlay(alignment: .leading) {
                Rectangle().fill(active ? PortPalette.brass : PortPalette.seam).frame(width: active ? 3 : 1)
            }
            .overlay(alignment: .bottom) { if wide { DockRule() } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("wire.story.\(row.kind.rawValue)")
        .id(row.id)
    }

    private func article(_ row: Edition, wide: Bool, short: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if channel == .guide && state.world == nil {
                    Text("Field guide  ·  Live reports begin after your first cargo delivery.")
                        .font(.callout.weight(.medium)).foregroundStyle(PortPalette.keyLight)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(PortPalette.instrument)
                }
                WireCover(image: store.catalog.wireImage(row.kind, source: row.source),
                          caption: coverCaption(row), title: row.title, wide: wide, short: short)
                if let event = row.event {
                    if let entry = state.supplyDecisions.first(where: { $0.announcement == event.id }) {
                        SupplyLink(entry: entry) {
                            selected = entry.id
                            channel = .awards
                        }.padding(.horizontal, 18).background(PortPalette.instrument)
                    }
                    WireReport(store: store, event: event, request: request, wide: wide, close: close)
                } else if let story = row.story {
                    WireGuide(story: story, catalog: store.catalog, wide: wide)
                }
            }
        }
        .id(row.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func coverCaption(_ row: Edition) -> String {
        if let event = row.event {
            return [event.scope.rawValue, event.intensity, event.kind.isBreakthrough ? "Breakthrough" : nil,
                    event.phase(at: state.currentTime).rawValue].compactMap { $0 }.joined(separator: "  /  ")
        }
        return "Field guide  /  " + row.subtitle
    }

    private var quiet: some View {
        VStack(spacing: 15) {
            Image(systemName: "waveform.path").font(.system(size: 38)).foregroundStyle(PortPalette.brass)
            Text(channel == .log ? "No closed reports" : "Clear channels").font(.title2.bold())
            Text(state.world == nil ? "Live reports begin after your first cargo delivery."
                 : channel == .log ? "Resolved stories and your deliveries will appear here."
                 : "No active alerts. Markets are trading on their usual schedules.")
                .foregroundStyle(PortPalette.secondaryInk).multilineTextAlignment(.center)
            Button("Explore the field guide") { selected = nil; channel = .guide }
                .buttonStyle(StationKeyStyle()).frame(maxWidth: 240)
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WireCover: View {
    let image: Image
    let caption, title: String
    let wide: Bool
    let short: Bool

    var body: some View {
        Color.clear.aspectRatio(short ? 3.5 : wide ? 3.15 : 2.20, contentMode: .fit)
            .frame(maxHeight: short ? 136 : wide ? 273 : 238)
            .frame(maxWidth: .infinity)
            .background {
                GeometryReader { proxy in
                    image.resizable().interpolation(.none).scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                }
            }
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.28), .init(color: .black.opacity(0.38), location: 0.64),
                                       .init(color: .black.opacity(0.95), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentLabel(caption, tone: PortPalette.keyLight).lineLimit(1).minimumScaleFactor(0.76)
                    Text(title).font(.system(size: wide ? 34 : 26, weight: .heavy).width(.condensed))
                        .lineLimit(2).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
                }
                .shadow(color: .black, radius: 4)
                .padding(.horizontal, wide ? 23 : 16).padding(.bottom, wide ? 17 : 13)
            }
    }
}

struct WireMove: Identifiable {
    let event: WorldEvent
    let impact: MarketImpact
    let opening: Int
    let current: Int

    var id: String { impact.station.rawValue + "/" + impact.commodity.rawValue }
    var size: Double { abs(Double(current - opening)) / Double(opening) }

    static func percentage(from start: Int, to end: Int) -> String {
        guard start > 0, end != start else { return "0%" }
        let value = (Double(end) - Double(start)) * 100 / Double(start)
        let digits = abs(value) < 1 ? 1 : 0
        return (value > 0 ? "+" : "") + value.formatted(.number.precision(.fractionLength(digits))) + "%"
    }

    /// Use only observed transactions and inventory. A forecasted spike
    /// should never rank as a move the captain has already seen.
    static func leaders(state: GameState, catalog: GameCatalog) -> [WireMove] {
        var moves: [WireMove] = []
        for event in state.liveEvents {
            for impact in event.impacts where state.currentTime >= event.begins(impact) {
                guard let start = impact.openingBid, start > 0,
                      let bid = try? state.pricing(at: impact.station, for: impact.commodity, catalog: catalog).bid,
                      bid != start, !moves.contains(where: {
                          $0.impact.station == impact.station && $0.impact.commodity == impact.commodity
                      }) else { continue }
                moves.append(WireMove(event: event, impact: impact, opening: start, current: bid))
            }
        }
        return Array(moves.sorted { $0.size > $1.size }.prefix(4))
    }
}

private struct WireTicker: View {
    let state: GameState
    let catalog: GameCatalog
    let read: (String) -> Void

    var body: some View {
        let movers = WireMove.leaders(state: state, catalog: catalog)
        let history = state.world?.history ?? []
        let delivered = history.flatMap(\.deliveries)
        VStack(alignment: .leading, spacing: 12) {
            if !movers.isEmpty {
                InstrumentLabel("Bids since filing", tone: PortPalette.brass)
                ForEach(movers) { move in
                    Button { read(move.event.id) } label: {
                        HStack(spacing: 10) {
                            CommodityIcon(id: move.impact.commodity, size: 32)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(catalog.portName(move.impact.station)).font(.callout.bold())
                                Text(catalog.good(move.impact.commodity))
                                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                            }
                            Spacer(minLength: 1)
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(WireMove.percentage(from: move.opening, to: move.current))
                                    .font(.callout.bold()).foregroundStyle((move.current - move.opening).netColor)
                                Text(move.current.credits)
                                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                            }.monospacedDigit()
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.console)
                    .accessibilityHint("Read dispatch")
                    .accessibilityIdentifier("wire.move.\(move.id)")
                }
                DockRule()
            }
            if !delivered.isEmpty {
                InstrumentLabel("Your deliveries", tone: PortPalette.brass)
                AccountLine("Jobs paid", "\(delivered.count)")
                AccountLine("Gross pay", delivered.reduce(0) { $0 + $1.amount }.credits, color: PortPalette.good)
                AccountLine("Days saved", "\(delivered.reduce(0) { $0 + $1.daysSaved })")
                Text("Across the latest \(history.count) reports.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 19)
    }
}

// MARK: Wire decisions

/// One line of terms on a Wire decision plate: a label and its value.
struct WireTerm {
    let label: String
    let value: String
    var tone: Color = PortPalette.ink
    /// Accessibility identifier of the value.
    var identifier: String?
}

/// The terms of a Wire decision, its fine print and any warning, in the
/// order the captain needs them. Read-only: the plate's keys act.
struct WireTerms: View {
    let terms: [WireTerm]
    var note: String?
    var warning: String?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !terms.isEmpty {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 9) {
                    ForEach(terms.indices, id: \.self) { index in
                        let term = terms[index]
                        GridRow {
                            // Read once, with its value.
                            InstrumentLabel(term.label).gridColumnAlignment(.leading).accessibilityHidden(true)
                            Text(term.value)
                                .foregroundStyle(term.tone)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityLabel("\(term.label): \(term.value)")
                                .modifier(TermIdentifier(identifier: term.identifier))
                        }
                    }
                }
                .font(.system(size: 13))
            }
            if let note {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(contrast == .increased ? PortPalette.ink : PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let warning {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                    Text(warning).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(PortPalette.warning)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay {
                    ClippedPlate(cut: 5).stroke(PortPalette.warning.opacity(contrast == .increased ? 1 : 0.6), lineWidth: 1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Warning: \(warning)")
            }
        }
    }
}

private struct TermIdentifier: ViewModifier {
    let identifier: String?
    func body(content: Content) -> some View {
        if let identifier { content.accessibilityIdentifier(identifier) } else { content }
    }
}

/// A band of Wire art across the top of a plate, with the dateline over
/// its foot. Only art the captain has already seen on the Wire.
struct WirePlateArt: View {
    let image: Image
    let caption: String
    var height: CGFloat = 112
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Color.clear
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .background {
                image.resizable().interpolation(.none).scaledToFill()
                    .frame(height: height).clipped()
            }
            .overlay {
                LinearGradient(colors: [.clear, PortPalette.deepSteel.opacity(contrast == .increased ? 0.97 : 0.88)],
                               startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                Text(caption.uppercased())
                    .font(.system(size: 12, weight: .bold, design: .monospaced)).tracking(1)
                    .foregroundStyle(PortPalette.keyLight)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }
            .clipped()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(caption)
    }
}

/// The subject of a Wire decision when it has no face: a correspondent's
/// initials stamped like a letterhead, or the desk's own mark.
struct WireSeal: View {
    enum Mark {
        case initials(String)
        case symbol(String)
    }

    let mark: Mark
    var tone: Color = PortPalette.brass
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            switch mark {
            case .initials(let name):
                Text(Self.initials(name))
                    .font(.system(size: 24, weight: .heavy).width(.condensed))
            case .symbol(let name):
                Image(systemName: name).font(.system(size: 25, weight: .semibold))
            }
        }
        .foregroundStyle(tone)
        .frame(width: 66, height: 66)
        .background {
            ClippedPlate(cut: 7).fill(LinearGradient(colors: [PortPalette.keyTop, PortPalette.keyBase],
                                                     startPoint: .top, endPoint: .bottom))
        }
        .overlay { ClippedPlate(cut: 7).stroke(tone.opacity(contrast == .increased ? 1 : 0.55), lineWidth: 1) }
        .overlay { ClippedPlate(cut: 5).stroke(tone.opacity(0.22), lineWidth: 1).padding(4) }
        .accessibilityHidden(true)
    }

    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "-" }).filter { $0.first?.isLetter == true }
        return String(words.prefix(2).compactMap(\.first)).uppercased()
    }
}
