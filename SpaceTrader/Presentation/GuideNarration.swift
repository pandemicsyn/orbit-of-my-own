import SwiftUI

/// One recording per durable concept. Prices, controls and the player's
/// objective are live text so changing them never invalidates a recording.
enum GuideLesson: String, CaseIterable {
    case dispatch, load, plan, time, arrival, margin, refit, route, wire
    var clipID: String { "guide." + rawValue }

    init?(clipID: String) {
        guard clipID.hasPrefix("guide.") else { return nil }
        self.init(rawValue: String(clipID.dropFirst("guide.".count)))
    }

    init?(hint: GuideTopic) {
        switch hint {
        case .reserve: self = .plan
        case .plan, .spare, .limit: return nil
        default: self.init(rawValue: hint.rawValue)
        }
    }
}

extension View {
    /// Only the view teaching a concept can request its introduction.
    /// Leaving that view cancels delayed playback as well as live playback.
    func guideVoice(_ lesson: GuideLesson?, requiring trigger: GuideTrigger? = nil) -> some View {
        modifier(GuideVoice(lesson: lesson, trigger: trigger))
    }
}

private struct GuideVoice: ViewModifier {
    let lesson: GuideLesson?
    let trigger: GuideTrigger?
    @Environment(\.consoleSound) private var console
    @Environment(\.portGuide) private var guide
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled
    @Environment(\.appearsActive) private var active
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private var sound: GameSound { .shared }

    private struct Request: Equatable {
        let window: UUID
        let lesson: GuideLesson
        let captain: ObjectIdentifier
        let restart: Int
        let trigger: GuideTrigger?
    }

    private var request: Request? {
        guard let window = console.window, let lesson, let guide, guide.enabled, guide.automaticVoice,
              enabled, active, phase == .active, !voiceOver, sound.settings.canNarrate,
              trigger == nil || guide.live == trigger else { return nil }
        return Request(window: window, lesson: lesson, captain: ObjectIdentifier(guide),
                       restart: guide.replay, trigger: trigger)
    }

    func body(content: Content) -> some View {
        let cue = request
        content
            .task(id: cue) { @MainActor in
                guard let cue, let guide, guide.canIntroduce(cue.lesson, requiring: cue.trigger) else { return }
                // Give the player a moment to settle. An in-progress radio
                // call can finish without an independent timer or queue.
                do {
                    try await Task.sleep(for: .milliseconds(850))
                    let busy = sound.radio.lessonDelay
                    if busy > 0 { try await Task.sleep(for: .seconds(busy + 0.3)) }
                } catch { return }
                guard !Task.isCancelled else { return }
                sound.introduce(cue.lesson, guide: guide, requiring: cue.trigger, window: cue.window)
            }
            .onChange(of: cue) { previous, _ in
                if let previous { sound.stopIntroduction(previous.lesson, window: previous.window) }
            }
            .onDisappear {
                if let cue { sound.stopIntroduction(cue.lesson, window: cue.window) }
            }
    }
}

/// The same strip fits over the berth, the chart or the flight deck.
/// Only its stop key intercepts input. In text-only desks it sits inline.
struct GuideSubtitle: View {
    @Environment(\.consoleSound) private var console
    @Environment(\.portGuide) private var guide
    @Environment(\.isEnabled) private var enabled
    var forLesson: GuideLesson?
    var compact = false
    private var sound: GameSound { .shared }

    var body: some View {
        if enabled, let window = console.window, let lesson = sound.lesson(window: window),
           forLesson == nil || lesson == forLesson, let clip = RadioLibrary.shared.clips[lesson.clipID] {
            HStack(spacing: 8) {
                if guide?.subtitles != false {
                    VStack(alignment: .leading, spacing: 3) {
                        if !compact { InstrumentLabel("Captain’s notes", tone: PortPalette.keyLight) }
                        Text(clip.text)
                            .font(.system(size: compact ? 13 : 14, weight: .medium))
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .allowsHitTesting(false)
                }
                Button { sound.stopIntroduction(lesson, window: window) } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(PortPalette.keyLight)
                        .frame(width: 32, height: 32)
                        .background(PortPalette.keyBase, in: ClippedPlate(cut: 5))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.console)
                .accessibilityLabel("Stop narration")
                .accessibilityIdentifier("guide.stop")
                .consoleHelp("Stop this lesson. Replay it any time in the flight guide.")
            }
            .foregroundStyle(PortPalette.ink)
            .padding(.leading, guide?.subtitles == false ? 4 : 14)
            .padding(.trailing, 4).padding(.vertical, compact ? 2 : 8)
            .background(PortPalette.deepSteel.opacity(0.96), in: ClippedPlate(cut: 9))
            .overlay { ClippedPlate(cut: 9).stroke(PortPalette.brass.opacity(0.65)).allowsHitTesting(false) }
            .shadow(color: .black.opacity(0.52), radius: 7, y: 3)
            .frame(maxWidth: compact ? .infinity : 514, alignment: compact ? .leading : .center)
            .padding(.horizontal, compact ? 0 : 8)
            .accessibilityIdentifier("guide.subtitle")
        }
    }
}

struct GuidePlaybackKey: View {
    let lesson: GuideLesson
    let title: String
    @Environment(\.consoleSound) private var console
    private var sound: GameSound { .shared }

    var body: some View {
        if let window = console.window, let clip = RadioLibrary.shared.clips[lesson.clipID] {
            let playing = sound.lesson(window: window) == lesson
            let muted = !sound.settings.canNarrate
            Button {
                if muted { console.open() }
                else { sound.listen(lesson.clipID, channel: "Captain’s notes", window: window) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: muted ? "speaker.slash.fill" : playing ? "stop.fill" : "play.fill")
                        .font(.system(size: 11, weight: .bold))
                    Text(muted ? "Muted" : playing ? "Stop" : "\(Int(clip.duration.rounded(.up)))s")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                }
                .foregroundStyle(playing ? PortPalette.keyLight : PortPalette.instrumentBlue)
                .frame(minWidth: 70, minHeight: 29)
                .background(PortPalette.selected, in: ClippedPlate(cut: 4))
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .accessibilityLabel(muted ? "Adjust narration volume" : playing ? "Stop \(title)" : "Play \(title)")
            .accessibilityIdentifier("guide.play.\(lesson.rawValue)")
            .consoleHelp(muted ? "Open Sound mix to enable narration." :
                            playing ? "Stop playing this lesson." : "Listen to the captain’s notes on \(title.lowercased()).")
        }
    }
}
