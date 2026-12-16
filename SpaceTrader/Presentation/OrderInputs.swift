import SwiftUI

/// Buttons work with a thumb, the readout also takes an exact keyboard value.
/// Each valid edit updates the draft before the captain can sign it.
struct OrderNumber: View {
    let title: String
    let detail: String
    let value: Int
    var bounds: ClosedRange<Int> = 0...999_999
    var step = 1
    let key: String
    let set: (Int) -> Void
    @FocusState private var focused: Bool
    @State private var entry = ""

    var body: some View {
        HStack(spacing: 8) {
            caption.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            controls
        }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 15, weight: .semibold))
            if !detail.isEmpty {
                Text(detail).foregroundStyle(PortPalette.secondaryInk).font(.system(size: 13, weight: .medium))
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 3) {
            Button { change(value - step) } label: { Image(systemName: "minus").frame(width: 30) }
                .accessibilityLabel("Decrease \(title)").accessibilityIdentifier("\(key).minus")
                .disabled(value <= bounds.lowerBound)
                .help(value <= bounds.lowerBound ? "Minimum \(bounds.lowerBound)" : "Decrease \(title) by \(step)")
            TextField(title, text: Binding(
                get: { focused ? entry : String(value) },
                set: { input in
                    let digits = String(input.filter(\.isNumber).prefix(7))
                    let number = min(bounds.upperBound, max(bounds.lowerBound, Int(digits) ?? bounds.lowerBound))
                    entry = digits.isEmpty ? "" : String(number)
                    set(number)
                }
            ), prompt: Text(String(bounds.lowerBound)))
            .focused($focused)
            .textFieldStyle(.plain)
            .font(.system(size: 16, weight: .bold, design: .monospaced))
            .multilineTextAlignment(.center)
            .frame(width: 75, height: 40)
            .background(PortPalette.deepSteel)
            .overlay { Rectangle().stroke(focused ? PortPalette.keyLight : PortPalette.seam) }
            .accessibilityIdentifier(key)
            .onChange(of: focused) { _, editing in
                if editing { entry = String(value) }
            }
            .onChange(of: value) { _, new in
                // A quote button can update the model while the field still
                // has keyboard focus. Display the amount that will be signed.
                if focused && !(entry.isEmpty && new == bounds.lowerBound) {
                    entry = String(new)
                }
            }
            .onSubmit { focused = false }
            #if os(iOS)
            .keyboardType(.numberPad)
            #endif
            Button { change(value + step) } label: { Image(systemName: "plus").frame(width: 30) }
                .accessibilityLabel("Increase \(title)").accessibilityIdentifier("\(key).plus")
                .disabled(value >= bounds.upperBound)
                .help(value >= bounds.upperBound ? "Maximum \(bounds.upperBound)" : "Increase \(title) by \(step)")
        }
        .buttonStyle(StationKeyStyle(height: 40, expand: false))
        .fixedSize()
    }

    private func change(_ new: Int) {
        let amount = min(bounds.upperBound, max(bounds.lowerBound, new))
        entry = String(amount)
        focused = false
        set(amount)
    }
}

struct OrderMenu<Content: View>: View {
    let text: String
    var icon = "chevron.up.chevron.down"
    let key: String
    @ViewBuilder let contents: () -> Content

    var body: some View {
        Menu {
            contents()
        } label: {
            HStack(spacing: 6) {
                Text(text).font(.system(size: 15, weight: .semibold)).foregroundStyle(PortPalette.ink)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: icon).font(.caption.bold()).foregroundStyle(PortPalette.keyLight)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(PortPalette.selected.opacity(0.6), in: ClippedPlate())
            .overlay { ClippedPlate().stroke(PortPalette.seam) }.contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.console).menuIndicator(.hidden)
        .accessibilityIdentifier(key)
    }
}
