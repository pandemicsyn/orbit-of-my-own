import SwiftUI

/// The pointer lights the face of a control without moving it, taking
/// keyboard focus, or sounding a key. Keep this state local to each key.
struct ConsoleLight: ViewModifier {
    var brass = false
    var pressed = false
    @State private var pointed = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let lit = enabled && (pointed || focused)
        let tint = brass ? Color.white : PortPalette.instrumentBlue
        let plate = ClippedPlate(cut: 5)
        content
            .overlay {
                if lit {
                    plate.fill(tint.opacity(pressed ? 0.04 : brass ? 0.22 : 0.13))
                        .overlay {
                            plate.stroke(focused ? PortPalette.keyLight : tint.opacity(0.85),
                                         lineWidth: focused || contrast == .increased ? 2 : 1)
                                .padding(1)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .animation(reduced ? nil : .easeOut(duration: 0.09), value: lit)
            .onHover { pointed = $0 }
            .onDisappear { pointed = false }
    }
}

/// Flat keys share the same response as raised keys. Labels continue to
/// supply their own icon, tint, selection stripe and hit area.
struct ConsoleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .modifier(ConsoleLight(pressed: configuration.isPressed))
            .opacity(enabled ? (configuration.isPressed ? 0.67 : 1) : 0.48)
    }
}

extension ButtonStyle where Self == ConsoleButtonStyle {
    static var console: Self { Self() }
}

extension View {
    /// Use the Mac's hover delay and expose the same help to assistive technology.
    func consoleHelp(_ explanation: String) -> some View {
        help(Text(explanation)).accessibilityHint(Text(explanation))
    }
}

/// A visible exit for a pushed screen. Keep the shortcut and label on
/// the same action, even when previewing a proposed flight.
struct BackKey: View {
    let destination: String
    var handlesEscape = true
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").fontWeight(.bold)
                ViewThatFits(in: .horizontal) {
                    Text("Back to \(destination)").fixedSize()
                    Text(destination).fixedSize()
                    Text("Back")
                }
            }
            .lineLimit(1)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(PortPalette.keyLight)
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .background(PortPalette.keyBase, in: ClippedPlate(cut: 5))
            .overlay { ClippedPlate(cut: 5).stroke(PortPalette.emptyMeter) }
            .frame(minHeight: 44)
        }
        .buttonStyle(.console)
        .keyboardShortcut(enabled && handlesEscape ? .cancelAction : nil)
        .accessibilityLabel("Back to \(destination)")
        .help("Back to \(destination)" + (handlesEscape ? " · Esc" : ""))
    }
}

/// Header key for overlays. A close never approves the contents of a draft.
struct CloseKey: View {
    @Environment(\.isEnabled) private var enabled
    var handlesEscape = true
    let panel: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(PortPalette.ink)
                .frame(width: 32, height: 32)
                .background(PortPalette.keyBase, in: ClippedPlate(cut: 5))
                .overlay { ClippedPlate(cut: 5).stroke(PortPalette.emptyMeter) }
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.console)
        .keyboardShortcut(enabled && handlesEscape ? .cancelAction : nil)
        .accessibilityLabel("Close \(panel)")
        .help("Close \(panel)" + (handlesEscape ? " · Esc" : ""))
    }
}

// MARK: - Flight instrument controls
//
// Four role-specific controls replace the stock Mac switch, segmented
// control, stepper and pop-up face. Each sits in a dark steel well, lights
// with `ConsoleLight` and keeps the native accessibility and keyboard
// behaviour of the control it replaces.
//
//     Toggle("Service below 40%", isOn: $line.service)
//         .toggleStyle(.console)
//         .accessibilityIdentifier("standing.service")
//
//     Selector("Burn", choices: BurnProfile.allCases, selection: binding(\.burn),
//              key: { "\(id).burn.\($0.rawValue)" }) { $0.rawValue.capitalized }
//         .accessibilityIdentifier("\(id).burn")
//
//     ConsoleStepper("Fuel reserve", value: binding(\.fuelReserve), in: 0...10_000)
//         .accessibilityIdentifier("\(id).reserve")
//     ConsoleStepper("Cap goods + fuel", value: cap, in: 0...10_000_000, step: 25) { $0.credits }
//
//     ConsoleMenu("Within", selection: $years, choices: [10, 25, 50, 100]) { "\($0) game years" }
//         .fixedSize()
//     ConsoleMenu("Insert a stop", value: "Before \(name)", icon: "plus") {
//         ForEach(ports) { Button($0.name) { add($0.id) } }
//     }

/// A dark recess for a control. Increased contrast draws a firmer edge.
struct InstrumentWell: ViewModifier {
    var cut: CGFloat = 4
    var focused = false
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let plate = ClippedPlate(cut: cut)
        let firm = contrast == .increased
        content
            .background {
                plate.fill(LinearGradient(colors: [.black.opacity(0.62), PortPalette.deepSteel],
                                          startPoint: .top, endPoint: .bottom))
            }
            .overlay(alignment: .top) {
                // The upper lip shades the recess.
                Rectangle().fill(.black.opacity(0.7)).frame(height: 1).padding(.horizontal, cut)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .overlay {
                plate.stroke(focused ? PortPalette.keyLight : firm ? PortPalette.secondaryInk : PortPalette.seam,
                             lineWidth: focused || firm ? 2 : 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

extension View {
    func instrumentWell(cut: CGFloat = 4, focused: Bool = false) -> some View {
        modifier(InstrumentWell(cut: cut, focused: focused))
    }
}

// MARK: Switch

/// A two-position rocker in a recess. The whole row is the hit target and
/// the label may wrap. Toggling is silent, as with the system switch.
struct ConsoleToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 9) {
                configuration.label
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                ConsoleRocker(on: configuration.isOn)
            }
            .padding(.horizontal, 5)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

extension ToggleStyle where Self == ConsoleToggleStyle {
    static var console: Self { Self() }
}

/// Off leaves a hollow lamp; on slides the key across and lights it. Shape
/// and position carry the state as well as colour.
struct ConsoleRocker: View {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let firm = contrast == .increased
        ZStack(alignment: on ? .trailing : .leading) {
            Color.clear
            // Lamp on the exposed side.
            HStack(spacing: 0) {
                if !on { Spacer(minLength: 0) }
                lamp(firm: firm)
                if on { Spacer(minLength: 0) }
            }
            .padding(.horizontal, 6)
            key(firm: firm)
                .padding(2)
        }
        .frame(width: 46, height: 24)
        .instrumentWell(cut: 3)
        .animation(reduced ? nil : .easeOut(duration: 0.11), value: on)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func lamp(firm: Bool) -> some View {
        let shape = Rectangle()
        if on {
            shape.fill(PortPalette.brass).frame(width: 12, height: 4)
                .shadow(color: firm ? .clear : PortPalette.brass.opacity(0.8), radius: 3)
        } else {
            shape.stroke(firm ? PortPalette.secondaryInk : PortPalette.emptyMeter, lineWidth: 1)
                .frame(width: 12, height: 4)
        }
    }

    private func key(firm: Bool) -> some View {
        ClippedPlate(cut: 2)
            .fill(LinearGradient(colors: on ? [PortPalette.keyLight, PortPalette.brass] :
                                    [PortPalette.keyTop, PortPalette.keyBase],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                ClippedPlate(cut: 2).stroke(firm ? PortPalette.ink : .white.opacity(on ? 0.55 : 0.24), lineWidth: 1)
            }
            .overlay {
                // Grip ridges.
                HStack(spacing: 2) {
                    ForEach(0..<3, id: \.self) { _ in
                        Rectangle().fill((on ? PortPalette.actionInk : Color.black).opacity(0.45)).frame(width: 1, height: 9)
                    }
                }
            }
            .frame(width: 20, height: 20)
            .shadow(color: .black.opacity(0.6), radius: 0.5, y: 1)
    }
}

// MARK: Stepper

/// A numeric readout with step keys. Holding a key repeats. Focus the
/// readout to step with the arrow keys; VoiceOver adjusts the whole control.
/// Values clamp to `bounds` exactly as `Stepper` does. Stepping is silent,
/// like the system stepper it replaces.
struct ConsoleStepper: View {
    let title: String
    var detail: String
    @Binding var value: Int
    let bounds: ClosedRange<Int>
    var step: Int
    var format: (Int) -> String
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(_ title: String, detail: String = "", value: Binding<Int>, in bounds: ClosedRange<Int>, step: Int = 1,
         format: @escaping (Int) -> String = { $0.formatted() }) {
        self.title = title
        self.detail = detail
        _value = value
        self.bounds = bounds
        self.step = max(1, step)
        self.format = format
    }

    static func stepped(_ value: Int, by delta: Int, in bounds: ClosedRange<Int>) -> Int {
        let (sum, overflow) = value.addingReportingOverflow(delta)
        let next = overflow ? (delta > 0 ? Int.max : Int.min) : sum
        return min(bounds.upperBound, max(bounds.lowerBound, next))
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                caption.fixedSize()
                Spacer(minLength: 0)
                dial
            }
            VStack(alignment: .leading, spacing: 5) {
                caption.fixedSize(horizontal: false, vertical: true)
                dial
            }
        }
        // Expose a native incrementor: role, formatted value and the
        // increment and decrement actions, clamped by `change`.
        .accessibilityRepresentation {
            Stepper {
                Text(title)
            } onIncrement: {
                if enabled { change(step) }
            } onDecrement: {
                if enabled { change(-step) }
            }
            .accessibilityLabel(title)
            .accessibilityValue(format(value))
            .accessibilityHint(detail)
        }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .semibold))
            if !detail.isEmpty {
                Text(detail).font(.system(size: 12, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .opacity(enabled ? 1 : 0.48)
    }

    private var dial: some View {
        HStack(spacing: 0) {
            key("minus", delta: -step, limit: value <= bounds.lowerBound,
                help: value <= bounds.lowerBound ? "Minimum \(format(bounds.lowerBound))" : "Decrease \(title) by \(step.formatted())")
            Text(format(value))
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundStyle(PortPalette.keyLight.opacity(enabled ? 1 : 0.48))
                .lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(reduced ? .identity : .numericText())
                .padding(.horizontal, 6)
                .frame(minWidth: 58, minHeight: 32)
                .contentShape(Rectangle())
                .focusable(enabled)
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(keys: [.upArrow, .rightArrow, .downArrow, .leftArrow]) { press in
                    guard enabled else { return .ignored }
                    change(press.key == .upArrow || press.key == .rightArrow ? step : -step)
                    return .handled
                }
            key("plus", delta: step, limit: value >= bounds.upperBound,
                help: value >= bounds.upperBound ? "Maximum \(format(bounds.upperBound))" : "Increase \(title) by \(step.formatted())")
        }
        .padding(2)
        .instrumentWell(cut: 4, focused: focused)
        .fixedSize()
        // The keys dim themselves when disabled.
    }

    private func key(_ symbol: String, delta: Int, limit: Bool, help: String) -> some View {
        Button { change(delta) } label: {
            Image(systemName: symbol).font(.system(size: 12, weight: .bold)).frame(width: 18)
        }
        .buttonStyle(StationKeyStyle(height: 32, expand: false))
        .environment(\.consoleSound, ConsoleSound())
        .buttonRepeatBehavior(.enabled)
        .focusable(false)
        .disabled(limit)
        .help(help)
    }

    private func change(_ delta: Int) {
        let next = Self.stepped(value, by: delta, in: bounds)
        if next != value { value = next }
    }
}

// MARK: Menu trigger

/// A steel face for a native pop-up menu. Choosing and the menu's own
/// keyboard handling stay native; only the closed control is restyled.
struct ConsoleMenu<Content: View>: View {
    let title: String
    let value: String
    var icon: String
    var showsTitle: Bool
    @ViewBuilder let content: () -> Content

    init(_ title: String, value: String, icon: String = "chevron.up.chevron.down", showsTitle: Bool = false,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.value = value
        self.icon = icon
        self.showsTitle = showsTitle
        self.content = content
    }

    var body: some View {
        Menu(content: content) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 1) {
                    if showsTitle { InstrumentLabel(title).lineLimit(1).minimumScaleFactor(0.8) }
                    Text(value).font(.system(size: 15, weight: .semibold)).foregroundStyle(PortPalette.ink)
                        .lineLimit(2).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10).padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(PortPalette.keyLight)
                    .frame(width: 31, alignment: .trailing).padding(.trailing, 1)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 40)
            .overlay(alignment: .trailing) {
                Rectangle().fill(PortPalette.seam).frame(width: 1).padding(.vertical, 7).padding(.trailing, 31)
                    .accessibilityHidden(true)
            }
            .background {
                ClippedPlate(cut: 5).fill(LinearGradient(colors: [PortPalette.keyTop.opacity(0.7), PortPalette.keyBase],
                                                         startPoint: .top, endPoint: .bottom))
            }
            .overlay { ClippedPlate(cut: 5).stroke(PortPalette.emptyMeter) }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.console).menuIndicator(.hidden)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

/// The choices of a `ConsoleMenu` picker, checked in the native menu.
struct ConsoleMenuChoices<Key: Hashable>: View {
    let title: String
    let choices: [Key]
    @Binding var selection: Key
    let label: (Key) -> String

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(choices, id: \.self) { Text(label($0)).tag($0) }
        }
        .pickerStyle(.inline).labelsHidden()
    }
}

extension ConsoleMenu {
    init<Key: Hashable>(_ title: String, selection: Binding<Key>, choices: [Key], showsTitle: Bool = false,
                        label: @escaping (Key) -> String) where Content == ConsoleMenuChoices<Key> {
        self.init(title, value: label(selection.wrappedValue), showsTitle: showsTitle) {
            ConsoleMenuChoices(title: title, choices: choices, selection: selection, label: label)
        }
    }
}
