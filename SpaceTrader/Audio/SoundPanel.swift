import SpaceAudio
import SwiftUI

struct ConsoleSound: Sendable {
    var window: UUID?
    var open: @MainActor @Sendable () -> Void = {}

    @MainActor func callAsFunction(_ cue: STCue = STSelect) {
        if let window { GameSound.shared.gesture(cue, window: window) }
    }
}

extension EnvironmentValues {
    @Entry var consoleSound = ConsoleSound()
}

private struct SelectionSound<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.consoleSound) private var console
    func body(content: Content) -> some View {
        content.onChange(of: value) { console() }
    }
}

extension View {
    func selectionSound(_ value: some Equatable) -> some View {
        modifier(SelectionSound(value: value))
    }
}

struct SoundKey: View {
    @Environment(\.consoleSound) private var console

    var body: some View {
        let mix = GameSound.shared.settings
        Button { console.open() } label: {
            Image(systemName: mix.muted ? "speaker.slash.fill" : mix.quiet ? "moon.fill" : "speaker.wave.2.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(mix.muted ? PortPalette.warning :
                                    mix.quiet ? PortPalette.instrumentBlue : PortPalette.secondaryInk)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .keyboardShortcut(",", modifiers: .command)
        .accessibilityLabel("Sound mix")
        .accessibilityValue(mix.muted ? "Muted" : mix.quiet ? "Ambience only" : "On")
        .accessibilityIdentifier("sound.open")
        .help("Sound mix")
    }
}

struct SoundPanel: View {
    @Bindable var sound: GameSound
    let window: UUID
    let close: () -> Void
    @Environment(\.consoleSound) private var console
    private var mix: SoundSettings { sound.settings }
    private var cuesOff: Bool { mix.muted || mix.quiet }

    var body: some View {
        GeometryReader { proxy in
            let split = proxy.size.width >= 740 || (proxy.size.width >= 650 && proxy.size.height < 505)
            let width = min(split ? 896 : 526, max(260, proxy.size.width - 24))
            let narrow = split || width < 440
            let height = min(split ? 518 : 931, max(180, proxy.size.height - 26))
            let trim = split ? CGFloat(4) : min(7, max(0, (556 - height) / 8))
            let arrangement = split ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let inset: CGFloat = narrow ? 14 : 22
            VStack(spacing: 0) {
                header(narrow: width < 440)
                DockRule()
                ScrollView {
                    arrangement {
                        VStack(spacing: 0) {
                            modes.padding(.horizontal, inset).padding(.vertical, 15 - trim)
                            DockRule()
                            cabin(narrow: narrow).padding(.horizontal, inset).padding(.vertical, 12 - trim)
                                .background(PortPalette.deepSteel)
                            DockRule()
                            receiver.padding(.horizontal, inset).padding(.vertical, 14 - trim)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if split { Rectangle().fill(PortPalette.seam).frame(width: 1) }
                        else { DockRule() }
                        VStack(spacing: 0) {
                            levels(narrow: narrow).padding(.horizontal, inset).padding(.vertical, 9 - trim)
                            DockRule()
                            VStack(spacing: 8) {
                                tests(narrow: narrow)
                                HStack(spacing: 8) {
                                    voiceSample("Control", "depart.shared.1")
                                    voiceSample("Traffic", "traffic.common.1")
                                    voiceSample("Liner", "liner.2")
                                }
                            }.padding(.horizontal, inset).padding(.vertical, 13 - trim)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            // Auditions should contain just the selected sound.
            .environment(\.consoleSound, ConsoleSound())
            .frame(width: width, height: height)
            .clipShape(ClippedPlate(cut: 14))
            .background(RegistryPlate())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .foregroundStyle(PortPalette.ink)
        .background {
            Color.black.opacity(0.68).ignoresSafeArea().onTapGesture(perform: close)
        }
        .accessibilityAction(.escape, close)
        .onDisappear {
            sound.endAudition(window: window)
            sound.preview(false, window: window)
        }
    }

    private func header(narrow: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 24, weight: .semibold)).foregroundStyle(PortPalette.keyLight)
            Text("Sound mix")
                .font(.system(size: 24, weight: .bold).width(.condensed))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button {
                sound.settings = SoundSettings()
                console(STConfirm)
            } label: {
                Label("Reset", systemImage: "arrow.counterclockwise")
                    .font(.system(size: 14, weight: .medium))
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .foregroundStyle(PortPalette.secondaryInk)
            .accessibilityLabel("Reset sound mix")
            .accessibilityIdentifier("sound.reset")
            CloseKey(panel: "sound mix", action: close)
                .accessibilityIdentifier("sound.close")
        }
        .padding(.leading, narrow ? 14 : 22).padding(.trailing, 7)
        .frame(height: 60)
        .background(LinearGradient(colors: [PortPalette.selected, PortPalette.instrument],
                                   startPoint: .leading, endPoint: .trailing))
    }

    private var modes: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    sound.settings.muted.toggle()
                    if !mix.muted { console(STResume) }
                } label: {
                    Label(mix.muted ? "Unmute" : "Mute all",
                          systemImage: mix.muted ? "speaker.wave.2.fill" : "speaker.slash.fill")
                }
                .buttonStyle(StationKeyStyle(primary: mix.muted))
                .accessibilityIdentifier("sound.mute")
                Button {
                    sound.settings.quiet.toggle()
                    if !mix.quiet { console(STSelect) }
                } label: {
                    Label("Quiet mode", systemImage: mix.quiet ? "moon.fill" : "moon")
                }
                .buttonStyle(StationKeyStyle(selected: mix.quiet))
                .accessibilityAddTraits(mix.quiet ? .isSelected : [])
                .accessibilityIdentifier("sound.quiet")
            }
            Text(mix.muted ? "All sound is muted. Your levels are saved." :
                    mix.quiet ? "Ambience only. Alerts still appear on screen." :
                    "Quiet mode keeps just the cabin or station ambience.")
                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func cabin(narrow: Bool) -> some View {
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel("Transit cabin", tone: PortPalette.instrumentBlue)
                    Text(sound.scene?.cabinName ?? "Cicada")
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.77)
                }
                Spacer(minLength: 4)
                Button {
                    sound.settings.cabinTones.toggle()
                } label: {
                    Label(narrow ? "Bleeps" : "Idle bleeps",
                          systemImage: mix.cabinTones ? "checkmark.circle.fill" : "circle")
                        .lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, narrow ? 1 : 7)
                }
                .buttonStyle(StationKeyStyle(selected: mix.cabinTones, expand: false))
                .disabled(cuesOff || mix.ambience == 0 || mix.effects == 0)
                .help("Play occasional background console sounds during cruise")
                .accessibilityLabel("Idle cabin bleeps")
                .accessibilityValue(mix.cabinTones ? "On" : "Off")
                .accessibilityIdentifier("sound.cabinTones")
                if let scene = sound.scene, scene.space == scene.cabin, !scene.paused {
                    let audible = !mix.muted && mix.ambience > 0
                    Label(audible ? "Cabin live" : "Cabin off", systemImage: audible ? "waveform" : "speaker.slash")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(audible ? PortPalette.good : PortPalette.secondaryInk)
                        .frame(height: 44)
                        .accessibilityIdentifier("sound.live")
                } else {
                    Button {
                        sound.preview(!sound.previewing, window: window)
                    } label: {
                        Label(sound.previewing ? (narrow ? "Stop" : "End preview") :
                                (narrow ? "Preview" : "Preview cabin"),
                              systemImage: sound.previewing ? "stop.fill" : "play.fill")
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .frame(width: narrow ? 82 : 142)
                            .contentTransition(.identity)
                    }
                    .buttonStyle(StationKeyStyle(selected: sound.previewing, expand: false))
                    .disabled(mix.muted || (mix.ambience == 0 && !sound.previewing))
                    .accessibilityLabel(sound.previewing ? "End preview" : "Preview cabin")
                    .accessibilityIdentifier("sound.preview")
                }
            }
            HStack(spacing: 12) {
                Text("Engine")
                SoundFader(label: "Cabin balance", value: $sound.settings.airflow,
                           color: PortPalette.instrumentBlue, balance: true)
                    .accessibilityIdentifier("sound.airflow")
                Text("Airflow")
            }
            .font(.system(size: 14, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
        }
    }

    private func levels(narrow: Bool) -> some View {
        VStack(spacing: 0) {
            level("Ambience", "wind", $sound.settings.ambience, narrow, false)
            level("Voices", "mic", $sound.settings.radio.voices, narrow, mix.quiet)
                .help("Port calls, passengers and Starliner announcements.")
            level("Narrator", "book.closed", $sound.settings.narration, narrow, mix.quiet)
                .help("Voice lessons and handbook replay. Set to zero to silence the narrator.")
            level("Chatter", "waveform", $sound.settings.radio.chatter, narrow, mix.quiet || mix.radio.activity == .off)
            level("Interface", "switch.2", $sound.settings.effects, narrow, mix.quiet)
            level("Alerts", "antenna.radiowaves.left.and.right", $sound.settings.alerts, narrow, mix.quiet)
            level("Music", "music.note", $sound.settings.music, narrow, mix.quiet)
        }
    }

    private var receiver: some View {
        VStack(alignment: .leading, spacing: 8) {
            InstrumentLabel("Radio traffic", tone: PortPalette.instrumentBlue)
            Picker("Radio traffic", selection: $sound.settings.radio.activity) {
                ForEach(RadioActivity.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .accessibilityIdentifier("sound.activity")
            InstrumentLabel("Captions", tone: PortPalette.instrumentBlue).padding(.top, 3)
            Picker("Captions", selection: $sound.settings.radio.captions) {
                ForEach(RadioCaptions.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .accessibilityIdentifier("sound.captions")
            ZStack(alignment: .topLeading) {
                let line = sound.caption(window: window)
                Text("Use Voices for port control, crew and passengers. Use Chatter for nearby ships and Wire reports.")
                    .foregroundStyle(PortPalette.secondaryInk).opacity(line == nil ? 1 : 0)
                if let line {
                    (Text(line.channel + "  ").bold().foregroundColor(PortPalette.keyLight) + Text(line.text))
                        .accessibilityIdentifier("sound.caption")
                }
            }
            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .labelsHidden()
        .pickerStyle(.segmented)
    }

    private func voiceSample(_ label: String, _ id: String) -> some View {
        let active = sound.radio.playingID == id
        let muted = id.hasPrefix("traffic.") ? mix.radio.activity == .off || mix.radio.chatter == 0 : mix.radio.voices == 0
        return Button { sound.listen(id, channel: label, window: window) } label: {
            Label(label, systemImage: active ? "stop.fill" : "play.fill")
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .buttonStyle(StationKeyStyle(selected: active))
        .disabled(cuesOff || muted)
        .accessibilityLabel((active ? "Stop " : "Preview ") + label)
        .accessibilityIdentifier("sound.voice." + id)
    }

    private func level(_ label: String, _ symbol: String, _ value: Binding<Float>, _ narrow: Bool,
                       _ bypassed: Bool) -> some View {
        HStack(spacing: narrow ? 8 : 13) {
            if !narrow {
                Image(systemName: symbol).font(.system(size: 15)).frame(width: 22)
                    .foregroundStyle(PortPalette.secondaryInk)
                    .accessibilityHidden(true)
            }
            Text(label).font(.system(size: 15, weight: .medium))
                .frame(width: 77, alignment: .leading)
            SoundFader(label: label, value: value)
                .accessibilityIdentifier("sound." + label.lowercased())
            Text(bypassed ? "—" : "\(Int((value.wrappedValue * 100).rounded()))%")
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .frame(width: 42, alignment: .trailing)
                .foregroundStyle(PortPalette.keyLight)
                .accessibilityHidden(true)
        }
        .disabled(bypassed)
        .opacity(bypassed ? 0.44 : 1)
    }

    private func tests(narrow: Bool) -> some View {
        HStack(spacing: narrow ? 6 : 10) {
            if !narrow { InstrumentLabel("Listen").padding(.trailing, 6) }
            sample("Trade", STTrade, off: mix.effects == 0)
            sample("Price alert", STPrice, off: mix.alerts == 0)
            sample("Stopped", STStopped, off: mix.alerts == 0)
        }
    }

    private func sample(_ label: String, _ cue: STCue, off: Bool) -> some View {
        Button { sound.audition(cue, window: window) } label: {
            HStack(spacing: 6) {
                Image(systemName: "play.fill").font(.system(size: 10))
                Text(label).lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .buttonStyle(StationKeyStyle())
        .accessibilityLabel("Play " + label.lowercased())
        .accessibilityIdentifier("sound.sample.\(cue.rawValue)")
        .disabled(off || cuesOff)
    }
}

/// A marked hardware-style rail with a 44 pt touch area. VoiceOver and a
/// focused keyboard use five-percent detents. The thumb follows a drag.
private struct SoundFader: View {
    let label: String
    @Binding var value: Float
    var color = PortPalette.keyLight
    var balance = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 20)
            let travel = width * CGFloat(value)
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.64)).frame(height: 6)
                    .overlay(alignment: .bottom) { Rectangle().fill(PortPalette.seam).frame(height: 1) }
                Canvas { context, size in
                    for index in 0...20 {
                        let height: CGFloat = index.isMultiple(of: 5) ? 6 : 3
                        let mark = CGRect(x: 10 + width * CGFloat(index) / 20 - 0.5,
                                          y: size.height / 2 - 6 - height, width: 1, height: height)
                        context.fill(Path(mark), with: .color(PortPalette.secondaryInk.opacity(0.55)))
                    }
                }
                Capsule().fill(color.opacity(0.86)).frame(width: max(0, balance ? abs(travel - width / 2) : travel),
                                                         height: 3)
                    .offset(x: 10 + (balance ? min(travel, width / 2) : 0))
                ClippedPlate(cut: 3)
                    .fill(LinearGradient(colors: [PortPalette.keyTop, PortPalette.keyBase],
                                         startPoint: .top, endPoint: .bottom))
                    .overlay { ClippedPlate(cut: 3).stroke(PortPalette.secondaryInk, lineWidth: 1) }
                    .overlay { Capsule().fill(color).frame(width: 3, height: 15) }
                    .frame(width: 20, height: 26)
                    .shadow(color: .black.opacity(0.6), radius: 2, y: 2)
                    .offset(x: travel)
            }
            .contentShape(Rectangle())
            .onTapGesture { point in
                set(point.x, width: width)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 7).onChanged { drag in
                // Let a vertical swipe pass through to the surrounding
                // scroll view in short landscape windows.
                guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                set(drag.location.x, width: width)
            })
        }
        .frame(height: 44)
        .focusable()
        .modifier(ConsoleLight())
        .help("Adjust \(label.lowercased()) by dragging or using the arrow keys.")
        .onKeyPress(.leftArrow) { nudge(-1); return .handled }
        .onKeyPress(.rightArrow) { nudge(1); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(balance ? "\(Int((value * 100).rounded())) percent airflow" :
                                "\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in nudge(direction == .increment ? 1 : -1) }
    }

    private func set(_ x: CGFloat, width: CGFloat) {
        if enabled { value = min(1, max(0, Float((x - 10) / width))) }
    }

    private func nudge(_ direction: Float) {
        if enabled { value = min(1, max(0, value + direction * 0.05)) }
    }
}

/// Never steal a tap from the ship controls under a brief transmission.
struct RadioSubtitle: View {
    let window: UUID

    var body: some View {
        if let caption = GameSound.shared.caption(window: window) {
            HStack(spacing: 13) {
                Image(systemName: "waveform")
                    .font(.title3)
                    .foregroundStyle(caption.background ? PortPalette.instrumentBlue : PortPalette.keyLight)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    InstrumentLabel(caption.channel, tone: PortPalette.instrumentBlue)
                    Text(caption.text).font(.callout.weight(.medium)).foregroundStyle(PortPalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 10).padding(.horizontal, 16)
            .background(PortPalette.deepSteel.opacity(0.97), in: ClippedPlate(cut: 9))
            .overlay { ClippedPlate(cut: 9).stroke(PortPalette.instrumentBlue.opacity(0.5)) }
            .shadow(color: .black.opacity(0.65), radius: 8, y: 3)
            .frame(maxWidth: 540)
            .padding(.horizontal, 16).padding(.bottom, 14)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("radio.subtitle")
        }
    }
}
