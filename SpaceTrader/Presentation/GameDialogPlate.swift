import AppKit
import SpaceAudio
import SwiftUI

// The look of in-game decisions: a dark instrument plate with a machined
// cut, a 1 pt steel rim and one amber accent, floating over the dimmed dock.

/// One plate or workspace, centered in the room the host gives it.
struct GamePresentationCard: View {
    let request: GamePresentationRequest
    let room: CGSize

    var body: some View {
        let margin: CGFloat = room.width < 900 || room.height < 640 ? 14 : 28
        switch request.surface {
        case .dialog(let dialog):
            GameDialogPlate(dialog: dialog, answer: answer)
                .frame(width: max(0, min(dialog.width, room.width - margin * 2)))
                .frame(maxHeight: max(0, room.height - margin * 2))
        case .workspace(let workspace):
            GameWorkspacePlate(workspace: workspace, close: { answer({}) })
                .frame(width: max(0, min(workspace.maxSize.width, room.width - margin * 2)),
                       height: max(0, min(workspace.maxSize.height, room.height - margin * 2)))
        }
    }

    private func answer(_ run: @escaping @MainActor () -> Void) {
        request.settle(request.id, run)
    }
}

// MARK: Plate

/// The machined plate shared by decisions and workspaces.
private struct InstrumentPlate: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let plate = ClippedPlate(cut: 12)
        let raised = contrast == .increased
        content
            .background {
                plate.fill(LinearGradient(colors: [PortPalette.instrument, PortPalette.deepSteel],
                                          startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.62), radius: 28, y: 14)
            }
            .clipShape(plate)
            .overlay {
                plate.stroke(LinearGradient(colors: [.white.opacity(raised ? 0.62 : 0.3),
                                                     PortPalette.seam.opacity(raised ? 1 : 0.9),
                                                     PortPalette.seam.opacity(raised ? 1 : 0.6)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

/// Department, a reading and the close key. Monospaced, one line, no filler.
private struct PlateHeader: View {
    let department: String
    let reading: String?
    let tone: GameDialog.Tone
    let close: String
    let handlesEscape: Bool
    let marksEscape: Bool
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                if tone == .refusal {
                    Text("REFUSED").foregroundStyle(PortPalette.warning)
                    Text("·").foregroundStyle(PortPalette.secondaryInk)
                }
                Text(department.uppercased())
                    .foregroundStyle(tone == .refusal ? PortPalette.ink : PortPalette.keyLight)
                Spacer(minLength: 12)
                if let reading {
                    Text(reading.uppercased())
                        .foregroundStyle(contrast == .increased ? PortPalette.ink : PortPalette.secondaryInk)
                        .layoutPriority(-1)
                }
            }
            .font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(1.1)
            .lineLimit(1).truncationMode(.middle).minimumScaleFactor(0.85)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            PlateCloseKey(label: close, handlesEscape: handlesEscape, marksEscape: marksEscape, action: action)
        }
        .padding(.leading, 18).padding(.trailing, 6)
        .frame(minHeight: 44)
    }
}

/// The right-hand key in every header. A decision's Escape always lives
/// here, even when the footer's labelled cancel key shows it, so every plate
/// binds Escape before Return, whatever its footer's arrangement. Between
/// two key presses, SwiftUI's shortcut table loses a shortcut that moved
/// ahead of one that stayed, as a footer Cancel did ahead of Return going
/// from a narrow plate's stacked keys to a wide plate's row.
private struct PlateCloseKey: View {
    let label: String
    let handlesEscape: Bool
    /// Show "esc" and "· Esc" here: false when the footer's cancel key
    /// shows them.
    let marksEscape: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if marksEscape {
                    Text("esc").font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(PortPalette.ink)
            .padding(.horizontal, 9)
            .frame(minWidth: 30, minHeight: 28)
            .background(PortPalette.keyBase, in: ClippedPlate(cut: 5))
            .overlay { ClippedPlate(cut: 5).stroke(PortPalette.emptyMeter) }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .keyboardShortcut(enabled && handlesEscape ? .cancelAction : nil)
        .accessibilityLabel(label)
        .accessibilityIdentifier("game.dialog.close")
        .help(label + (marksEscape ? " · Esc" : ""))
    }
}

// MARK: Decision

struct GameDialogPlate: View {
    let dialog: GameDialog
    let answer: (@escaping @MainActor () -> Void) -> Void
    @FocusState private var focus: String?
    @State private var contentHeight: CGFloat?
    /// When the plate last came up or was uncovered, on the clock events
    /// are stamped with, and the app's event at that moment.
    @State private var upSince = ProcessInfo.processInfo.systemUptime
    @State private var eventWhenUp: GameKeyTiming.Moment?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled

    private static let cancelFocus = "game.dialog.cancel"

    /// Return goes to the first enabled primary key, never a destructive one.
    private var defaultID: String? {
        dialog.actions.first { $0.role == .primary && $0.isEnabled }?.id
    }

    private var initialFocus: String {
        defaultID ?? (dialog.cancel.showsKey ? Self.cancelFocus : dialog.actions.first {
            $0.role == .standard && $0.isEnabled
        }?.id ?? Self.cancelFocus)
    }

    var body: some View {
        let footerEscape = dialog.cancel.showsKey
        VStack(spacing: 0) {
            PlateHeader(department: dialog.department, reading: dialog.reading, tone: dialog.tone,
                        close: dialog.cancel.title == "Cancel" ? "Close" : dialog.cancel.title,
                        handlesEscape: true, marksEscape: !footerEscape, action: cancel)
            DockRule()
            // Built once: as tall as its contents, scrolling only when the
            // window is shorter.
            ScrollView {
                content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: contentHeight ?? .infinity)
            if !dialog.actions.isEmpty || footerEscape {
                DockRule()
                keys(escape: footerEscape)
                    .padding(.horizontal, 16).padding(.vertical, 14)
            }
        }
        .modifier(InstrumentPlate())
        .overlay {
            // An acknowledgment answers Return as well as Escape. Over the
            // plate, so its Return follows the header's Escape as every
            // plate's does.
            if dialog.actions.isEmpty && enabled {
                Button("") { if !hasty { cancel() } }.keyboardShortcut(.defaultAction)
                    .focusable(false)
                    .opacity(0).frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .focusSection()
        .defaultFocus($focus, initialFocus)
        .onAppear {
            focus = initialFocus
            AccessibilityNotification.Announcement(dialog.title).post()
        }
        .onChange(of: enabled, initial: true) {
            guard enabled else { return }
            upSince = ProcessInfo.processInfo.systemUptime
            eventWhenUp = NSApp.currentEvent.map(GameKeyTiming.Moment.init)
        }
        .environment(\.gameDismiss, GameDismissAction(cancel))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(Text(dialog.title))
        // A covered plate is hidden as well; this keeps it inert even so.
        .accessibilityAction(.escape) { if enabled { cancel() } }
        .accessibilityIdentifier(dialog.identifier ?? "game.dialog")
    }

    private func cancel() { answer(dialog.cancel.perform) }

    /// A held key or a press meant for the plate before.
    private var hasty: Bool {
        GameKeyTiming.hasty(NSApp.currentEvent, upSince: upSince, whenUp: eventWhenUp)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let hero = dialog.hero {
                hero.frame(maxWidth: .infinity).clipped()
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    if let emblem = dialog.emblem { emblem }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(dialog.title)
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(PortPalette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        if let message = dialog.message {
                            Text(message)
                                .font(.system(size: 14))
                                .foregroundStyle(contrast == .increased ? PortPalette.ink : PortPalette.secondaryInk)
                                .lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let details = dialog.details { details }
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Cancel at the leading edge, the primary key at the trailing edge.
    /// Without room, the primary key takes its own row above the rest;
    /// long labels or large type stack every key, primary first.
    private func keys(escape: Bool) -> some View {
        let primary = dialog.actions.filter { $0.role == .primary }
        let others = dialog.actions.filter { $0.role != .primary }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                if escape { cancelKey.fixedSize() }
                Spacer(minLength: 18)
                ForEach(others + primary) { key($0).fixedSize() }
            }
            VStack(spacing: 10) {
                ForEach(primary) { key($0) }
                HStack(spacing: 10) {
                    if escape { cancelKey.fixedSize() }
                    Spacer(minLength: 18)
                    ForEach(others) { key($0).fixedSize() }
                }
            }
            // Without a recommended step, the safe key leads the stack.
            VStack(spacing: 8) {
                if escape && primary.isEmpty { cancelKey }
                ForEach(primary + others) { key($0) }
                if escape && !primary.isEmpty { cancelKey }
            }
        }
    }

    private func key(_ action: GameDialogAction) -> some View {
        Button(role: action.role == .destructive ? .destructive : nil) {
            // A held key or a second press meant for the plate before can't
            // answer this one. Escape and the safe way back are never held off.
            guard !hasty else { return }
            answer(action.perform)
        } label: {
            GameKeyLabel(title: action.title, role: action.role, legend: action.id == defaultID ? "↩" : nil)
        }
        .buttonStyle(GameKeyStyle(role: action.role))
        .disabled(!action.isEnabled)
        .keyboardShortcut(enabled && action.id == defaultID ? .defaultAction : nil)
        .focused($focus, equals: action.id)
        .accessibilityIdentifier(action.id)
        .accessibilityLabel(action.title)
        .help(action.help ?? action.title)
        .accessibilityHint(action.help.map { Text($0) } ?? Text(""))
    }

    /// Escape cancels through the header's close key.
    private var cancelKey: some View {
        Button(action: cancel) {
            GameKeyLabel(title: dialog.cancel.title, role: nil,
                         legend: dialog.actions.isEmpty ? "esc ↩" : "esc")
        }
        .buttonStyle(GameKeyStyle(role: nil))
        .focused($focus, equals: Self.cancelFocus)
        .accessibilityIdentifier(dialog.cancel.id ?? Self.cancelFocus)
        .help(dialog.cancel.title + " · Esc")
    }
}

/// Tells a considered press from one that was already on its way: an
/// auto-repeat of a held key, or a key or click that was pressed before the
/// plate had been up long enough to read, such as the second of two quick
/// Returns that lands on a follow-up question, or the second click of a
/// double-click. Only a plate's keys and its Return are held off this way,
/// never Escape or the close key, and only for that moment: the press after
/// it works.
enum GameKeyTiming {
    /// Shorter than anyone reads a question and decides, longer than the
    /// gap between two quick presses of one key.
    static let reading: TimeInterval = 0.25
    /// How long a click may be held down.
    static let press: TimeInterval = 0.2

    /// The app's event when a plate came up: usually the key or click that
    /// brought it.
    struct Moment {
        let time: TimeInterval
        /// The key that was down, whose release belongs to that press.
        let key: UInt16?
        /// The click count of the click that brought it, which a run of
        /// clicks may go on from.
        let clicks: Int?

        init(_ event: NSEvent) {
            time = event.timestamp
            key = event.type == .keyDown ? event.keyCode : nil
            clicks = event.type == .leftMouseDown || event.type == .leftMouseUp ? event.clickCount : nil
        }
    }

    /// The event when the plate came up, an older one, or the release of the
    /// key that brought the plate is still current only when nothing was
    /// typed or clicked since: the press comes from accessibility or a
    /// script, and acts at once. Anything newer is judged however late it
    /// is handled.
    static func hasty(_ event: NSEvent?, upSince: TimeInterval, whenUp: Moment?) -> Bool {
        guard let event, [.keyDown, .keyUp, .leftMouseDown, .leftMouseUp].contains(event.type),
              event.timestamp > whenUp?.time ?? -.infinity,
              !(event.type == .keyUp && event.keyCode == whenUp?.key) else { return false }
        if event.type == .keyDown && event.isARepeat { return true }
        // The next click of a double-click begun on the plate before. Later
        // clicks of the run, and runs begun on this plate, are meant for it.
        if event.type == .leftMouseDown || event.type == .leftMouseUp, event.clickCount > 1 {
            let window = NSEvent.doubleClickInterval + press
            if let opening = whenUp?.clicks {
                if event.clickCount == opening + 1, event.timestamp - (whenUp?.time ?? 0) <= window { return true }
            } else if whenUp?.key == nil, event.clickCount == 2, event.timestamp - window < upSince {
                // Brought by neither a click nor a key: no way to tell, so
                // hold off a second click that could have begun before.
                return true
            }
        }
        return event.timestamp < upSince + reading
    }
}

// MARK: Workspace

private struct GameWorkspacePlate: View {
    let workspace: GameWorkspace
    let close: @MainActor () -> Void
    @State private var contentClaimsEscape = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let escape = workspace.closesOnEscape && !contentClaimsEscape
        VStack(spacing: 0) {
            if workspace.showsHeader {
                PlateHeader(department: workspace.department, reading: workspace.reading, tone: .decision,
                            close: "Close \(workspace.title)",
                            handlesEscape: escape, marksEscape: escape, action: close)
                Text(workspace.title)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(PortPalette.ink)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.bottom, 10)
                    .accessibilityAddTraits(.isHeader)
                DockRule()
            }
            workspace.content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onPreferenceChange(GameWorkspaceEscapeKey.self) { [binding = $contentClaimsEscape] in
                    binding.wrappedValue = $0
                }
        }
        .modifier(InstrumentPlate())
        .focusSection()
        .environment(\.gameDismiss, GameDismissAction(close))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(Text(workspace.title))
        .accessibilityAction(.escape) { if enabled && workspace.closesOnEscape && !contentClaimsEscape { close() } }
        .accessibilityIdentifier(workspace.identifier ?? "game.workspace")
    }
}

// MARK: Keys

/// Station keys for plates. The primary key is filled amber; a dangerous
/// key is red-orange with a warning mark; the cancel key is flat steel.
/// Shape, weight and marks carry the meaning as well as color.
struct GameKeyStyle: ButtonStyle {
    /// Nil for the cancel key.
    let role: GameDialogAction.Role?
    @Environment(\.consoleSound) private var console
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && enabled
        let plate = ClippedPlate(cut: 5)
        let primary = role == .primary && enabled
        let danger = role == .destructive
        let face: [Color] = switch role {
        case .primary? where enabled: [PortPalette.keyLight, PortPalette.brass]
        case .destructive?: [Color(red: 0.24, green: 0.105, blue: 0.075), Color(red: 0.15, green: 0.065, blue: 0.05)]
        case nil: [PortPalette.keyBase, PortPalette.deepSteel]
        default: [PortPalette.keyTop, PortPalette.keyBase]
        }
        let rim: Color = danger ? PortPalette.warning.opacity(contrast == .increased ? 1 : 0.8)
            : .white.opacity(primary ? 0.62 : contrast == .increased ? 0.5 : 0.22)
        configuration.label
            .foregroundStyle(primary ? PortPalette.actionInk : danger ? PortPalette.warning : PortPalette.ink)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background {
                plate.fill(LinearGradient(colors: face, startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(pressed ? 0 : 0.7), radius: 0.5, y: 1.5)
            }
            .overlay { plate.stroke(rim, lineWidth: danger || contrast == .increased ? 1.5 : 1) }
            .contentShape(Rectangle())
            .modifier(ConsoleLight(brass: primary, pressed: pressed))
            .offset(y: pressed && !reduceMotion ? 1 : 0)
            .brightness(pressed ? -0.08 : 0)
            .opacity(enabled ? 1 : 0.42)
            .onChange(of: pressed) { if pressed { console(STKey) } }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
    }
}

/// A key's label with its keyboard legend at the trailing edge.
struct GameKeyLabel: View {
    let title: String
    let role: GameDialogAction.Role?
    let legend: String?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 8) {
            if role == .destructive {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .bold))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.system(size: 14, weight: role == .primary ? .bold : .semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let legend {
                Text(legend)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .opacity(contrast == .increased ? 0.9 : 0.62)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .overlay { Rectangle().stroke(.primary.opacity(0.35), lineWidth: 1) }
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 8)
    }
}
