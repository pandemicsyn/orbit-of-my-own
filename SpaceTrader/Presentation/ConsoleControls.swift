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
    /// Native help uses the Mac's dwell preference and works with an iPad
    /// pointer. Provide the explanation to assistive technology as well.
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
