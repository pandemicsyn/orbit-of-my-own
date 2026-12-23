import GameCore
import SwiftUI

extension EnvironmentValues {
    @Entry var portGuide: PortGuide?
}

extension View {
    /// Keep the hint in the same scrolling surface as its control. The
    /// brackets cannot intercept a tap, and no hint ever takes focus.
    func portHint(_ hint: PortHint?, automatic: GuideTrigger? = nil) -> some View {
        GuideReceiver(hint: hint, automatic: automatic) { callout in
            VStack(alignment: .leading, spacing: 8) {
                callout
                guideTarget(callout != nil)
            }
        }
    }

    func guideTarget(_ visible: Bool) -> some View {
        overlay {
            if visible {
                GuideBrackets()
                    .stroke(PortPalette.instrumentBlue, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .padding(-3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct GuideReceiver<Content: View>: View {
    @Environment(\.portGuide) private var guide
    @Environment(\.isEnabled) private var enabled
    @Environment(\.appearsActive) private var active
    @Environment(\.scenePhase) private var phase
    @State private var id = UUID()
    let hint: PortHint?
    let automatic: GuideTrigger?
    @ViewBuilder let content: (GuideCallout?) -> Content

    private struct Signal: Equatable {
        let topic: GuideTopic?
        let replay: Int
        let ready: Bool
    }

    private var callout: GuideCallout? {
        guard let hint, let guide, guide.showing(hint.topic, from: id) else { return nil }
        return GuideCallout(hint: hint, guide: guide, source: id)
    }

    var body: some View {
        // A signature or sale can mount the next control before its window
        // is active. Retry that offer on focus without dismissing an existing
        // hint. PortGuide still rejects past deliveries and suspended trips.
        let signal = Signal(topic: hint?.topic, replay: guide?.replay ?? 0, ready: enabled && active && phase == .active && guide?.enabled == true)
        content(callout)
            .onChange(of: signal, initial: true) { previous, next in
                guard let guide else { return }
                if previous.topic != next.topic || previous.replay != next.replay { guide.dismiss(from: id) }
                guard next.ready, let topic = next.topic else { return }
                guide.offer(topic, from: id, automatic: automatic)
            }
            .onDisappear { guide?.dismiss(from: id) }
    }
}

private struct GuideBrackets: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let length = min(13, rect.height / 3)
        for x in [rect.minX, rect.maxX] {
            for y in [rect.minY, rect.maxY] {
                let dx: CGFloat = x == rect.minX ? 1 : -1
                let dy: CGFloat = y == rect.minY ? 1 : -1
                path.move(to: CGPoint(x: x + dx * length, y: y))
                path.addLine(to: CGPoint(x: x + dx * 5, y: y))
                path.addLine(to: CGPoint(x: x, y: y + dy * 5))
                path.addLine(to: CGPoint(x: x, y: y + dy * length))
            }
        }
        return path
    }
}

struct GuideCallout: View {
    @Environment(\.consoleSound) private var console
    @ScaledMetric(relativeTo: .body) private var messageSize = 14.0
    let hint: PortHint
    let guide: PortGuide
    let source: UUID

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "waveform").foregroundStyle(PortPalette.instrumentBlue)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    InstrumentLabel("Port control · \(hint.topic.title)", tone: PortPalette.instrumentBlue).fixedSize()
                    InstrumentLabel(hint.topic == .spare ? "Port control" : hint.topic.title,
                                    tone: PortPalette.instrumentBlue).fixedSize()
                    InstrumentLabel("Guide", tone: PortPalette.instrumentBlue).minimumScaleFactor(0.8)
                }
                .accessibilityLabel("Port control · \(hint.topic.title)")
                .accessibilityAddTraits(.isHeader)
                .accessibilitySortPriority(2)
                Spacer(minLength: 0)
                SkipGuideKey(guide: guide)
                Button {
                    console()
                    guide.dismiss(from: source)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Dismiss hint")
                .accessibilityIdentifier("guide.dismiss")
                .help("Dismiss this hint")
            }
            .buttonStyle(.console)
            .lineLimit(1)
            Text(hint.text)
                .font(.system(size: messageSize, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, 12).padding(.bottom, 11)
                .accessibilitySortPriority(1)
                .accessibilityIdentifier("guide.\(hint.topic.rawValue)")
            if hint.topic == .refit || hint.topic == .route {
                GuideSubtitle(forLesson: GuideLesson(hint: hint.topic)).padding(.trailing, 12)
            }
        }
        .padding(.leading, 12)
        .foregroundStyle(PortPalette.ink)
        .background(LinearGradient(colors: [PortPalette.selected, PortPalette.instrument],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: ClippedPlate())
        .overlay { ClippedPlate().stroke(PortPalette.instrumentBlue.opacity(0.55)).allowsHitTesting(false) }
        .transition(.identity)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { guide.dismiss(from: source) }
        .guideVoice(GuideLesson(hint: hint.topic))
    }
}

struct GuideKey: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(PortPalette.instrumentBlue)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityLabel("Flight guide")
        .accessibilityIdentifier("guide.open")
        .help("Flight guide · ⌘/")
        .keyboardShortcut("/", modifiers: .command)
    }
}

/// Reading a chapter doesn't acknowledge any live transmissions.
struct GuidePanel: View {
    private enum Chapter: String, CaseIterable {
        case cargo = "Cargo"
        case flight = "Flight"
        case port = "At port"
        case orders = "Orders"

        var topics: [GuideTopic] {
            switch self {
            case .cargo: [.dispatch, .load, .spare, .margin]
            case .flight: [.plan, .reserve, .time]
            case .port: [.arrival, .refit, .wire]
            case .orders: [.route, .limit]
            }
        }
    }

    let store: GameStore
    let close: () -> Void
    @State private var chapter: Chapter
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var bodySize = 16.0
    private var guide: PortGuide { store.guide }
    @Environment(\.consoleSound) private var console
    @Environment(\.isEnabled) private var enabled
    private var playing: GuideLesson? { console.window.flatMap { GameSound.shared.lesson(window: $0) } }
    private var station: StationDefinition? {
        let port = store.state.player.currentStation ?? store.state.activeJourney?.origin
        return port.flatMap { store.catalog.stations[$0] }
    }

    init(store: GameStore, close: @escaping () -> Void) {
        self.store = store
        self.close = close
        let topic = store.guide.current ?? store.firstVoyage?.topic ?? .dispatch
        _chapter = State(initialValue: Chapter.allCases.first { $0.topics.contains(topic) } ?? .cargo)
    }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 620 || proxy.size.height < 460
            let inset: CGFloat = compact ? 12 : 22
            let margin: CGFloat = compact ? 16 : 48
            let maxHeight: CGFloat = typeSize.isAccessibilitySize ? .infinity : compact ? 725 : 644
            let height = max(0, min(maxHeight, proxy.size.height - margin))
            VStack(spacing: 0) {
                masthead(short: height < 400, inset: inset)
                DockRule()
                Selector("Guide chapter", choices: Chapter.allCases, selection: $chapter,
                         key: { "guide.chapter.\($0.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))" }) { $0.rawValue }
                    .padding(.horizontal, inset).padding(.top, height < 400 ? 4 : 12)
                WorkPane {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(chapter.topics, id: \.self) { topic in
                            if chapter.topics.first != topic { DockRule() }
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Image(systemName: topic.symbol)
                                    .font(.system(size: 18, weight: .medium))
                                    .frame(width: 26).foregroundStyle(PortPalette.instrumentBlue)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 6) {
                                    let lesson = GuideLesson(rawValue: topic.rawValue)
                                    HStack(spacing: 6) {
                                        Text(topic.title)
                                            .font(.system(size: bodySize + 2, weight: .bold))
                                            .foregroundStyle(PortPalette.keyLight)
                                            .accessibilityAddTraits(.isHeader)
                                        Spacer(minLength: 0)
                                        if let lesson { GuidePlaybackKey(lesson: lesson, title: topic.title) }
                                    }
                                    if let lesson, playing == lesson, guide.subtitles,
                                       let clip = RadioLibrary.shared.clips[lesson.clipID] {
                                        Text(clip.text).italic().foregroundStyle(PortPalette.instrumentBlue)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .accessibilityIdentifier("guide.transcript")
                                    }
                                    Text(topic.briefing)
                                        .font(.system(size: bodySize))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .padding(inset)
                }
                .id(chapter)
                DockRule()
                let actions = proxy.size.width < 580 ? AnyLayout(VStackLayout(spacing: 2)) :
                    AnyLayout(HStackLayout(spacing: 12))
                actions {
                    HStack(spacing: compact ? 10 : 18) {
                        preferences(compact: compact)
                    }
                    if proxy.size.width >= 580 { Spacer(minLength: 0) }
                    Button("Restart guide") {
                        let journey = store.state.activeJourney?.id ?? store.state.dockedReceipt?.id
                        guide.restart(at: journey.map(GuideTrigger.flight) ?? .dispatch)
                        close()
                    }
                    .buttonStyle(StationKeyStyle())
                    .frame(maxWidth: 159)
                    .help("Show hints and first listens again without resetting your career.")
                    .accessibilityHint("Restart guidance at your current step without changing this career or spending credits.")
                    .accessibilityIdentifier("guide.restart")
                }
                .padding(.horizontal, inset).padding(.vertical, height < 400 ? 4 : 12)
                .background(PortPalette.deepSteel)
            }
            .frame(width: max(0, min(736, proxy.size.width - margin)), height: height)
            .clipShape(ClippedPlate(cut: 14))
            .background(RegistryPlate())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(PortPalette.ink)
        .background { Color.black.opacity(0.72).ignoresSafeArea().onTapGesture(perform: close) }
        .accessibilityAction(.escape, close)
        .onChange(of: chapter) { endLesson() }
        .onChange(of: enabled) { if !enabled { endLesson() } }
        .onDisappear { endLesson() }
    }

    @ViewBuilder private func preferences(compact: Bool) -> some View {
        @Bindable var guide = guide
        Group {
            Toggle("Hints", isOn: Binding(get: { guide.enabled }, set: guide.setEnabled))
                .accessibilityLabel("Port control hints")
                .accessibilityIdentifier("guide.enabled")
                .consoleHelp("Show first voyage objectives and contextual hints. Switching off keeps your place.")
            Toggle("Narrator", isOn: $guide.automaticVoice)
                .disabled(!guide.enabled)
                .accessibilityIdentifier("guide.voice")
                .consoleHelp("Play short voice lessons once as you learn. You can always replay them here.")
            Toggle("Subtitles", isOn: $guide.subtitles)
                .accessibilityIdentifier("guide.subtitles")
                .consoleHelp("Show captions for the narrator. Radio captions have their own setting in Sound mix.")
        }
        .toggleStyle(.console)
        .font(.system(size: compact ? 13 : 15, weight: .semibold))
        .lineLimit(1).minimumScaleFactor(0.76)
    }

    private func endLesson() {
        if let window = console.window, playing != nil { GameSound.shared.endAudition(window: window) }
    }

    private func masthead(short: Bool, inset: CGFloat) -> some View {
        HStack(spacing: 12) {
            if !short {
                if let image = station?.visualIdentity.authorityPortraitAssetName {
                    Image(image).resizable().interpolation(.none).scaledToFill()
                        .frame(width: 56, height: 56).clipShape(ClippedPlate())
                        .overlay { ClippedPlate().stroke(PortPalette.emptyMeter) }
                        .accessibilityHidden(true)
                } else {
                    RegistrySeal().frame(width: 48, height: 48).accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                if !short {
                    let port = station.map { store.catalog.portName($0.id) }
                    InstrumentLabel(port.map { "\($0) · Port control" } ?? "Port control", tone: PortPalette.instrumentBlue)
                        .lineLimit(1).minimumScaleFactor(0.78)
                }
                Text("Flight guide")
                    .font(.system(size: 26, weight: .heavy).width(.condensed))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            CloseKey(panel: "flight guide", action: close)
                .accessibilityIdentifier("guide.close")
        }
        .padding(.horizontal, inset).padding(.vertical, short ? 0 : 14)
        .background {
            if let image = station?.visualIdentity.backgroundAssetName {
                GeometryReader { proxy in
                    Image(image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                        .overlay(LinearGradient(colors: [PortPalette.deepSteel, PortPalette.deepSteel.opacity(0.85),
                                                          PortPalette.deepSteel.opacity(0.35), PortPalette.deepSteel],
                                                startPoint: .leading, endPoint: .trailing))
                }
            }
        }
    }
}
