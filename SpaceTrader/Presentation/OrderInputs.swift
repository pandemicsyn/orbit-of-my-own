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
    @State private var entry = OrderNumberEntry()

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
            Button { change(by: -step) } label: { Image(systemName: "minus").frame(width: 30) }
                .accessibilityLabel("Decrease \(title)").accessibilityIdentifier("\(key).minus")
                .disabled(value <= bounds.lowerBound)
                .help(value <= bounds.lowerBound ? "Minimum \(bounds.lowerBound)" : "Decrease \(title) by \(step)")
            // The text never depends on focus: until the captain types, the
            // field shows the value, so taking or leaving focus can't read an
            // empty entry back into the order.
            TextField(title, text: Binding(
                get: { entry.display(value) },
                set: { input in apply(entry.edit(input, value: value, bounds: bounds)) }
            ), prompt: Text(String(value))) // An emptied field keeps the value it opened with.
            .focused($focused)
            .textFieldStyle(.plain)
            .font(.system(size: 16, weight: .bold, design: .monospaced))
            .multilineTextAlignment(.center)
            .frame(width: 75, height: 40)
            .instrumentWell(focused: focused)
            .accessibilityIdentifier(key)
            .onChange(of: focused) { _, editing in
                if !editing { apply(entry.commit(value: value, bounds: bounds)) }
            }
            .onChange(of: value) { _, new in
                // A quote button can update the model while the field still
                // has keyboard focus. Display the amount that will be signed.
                entry.follow(new, bounds: bounds)
            }
            .onChange(of: bounds) { _, new in apply(entry.rebound(value: value, bounds: new)) }
            .onSubmit {
                apply(entry.commit(value: value, bounds: bounds))
                focused = false
            }
            Button { change(by: step) } label: { Image(systemName: "plus").frame(width: 30) }
                .accessibilityLabel("Increase \(title)").accessibilityIdentifier("\(key).plus")
                .disabled(value >= bounds.upperBound)
                .help(value >= bounds.upperBound ? "Maximum \(bounds.upperBound)" : "Increase \(title) by \(step)")
        }
        .buttonStyle(StationKeyStyle(height: 40, expand: false))
        .fixedSize()
    }

    private func apply(_ new: Int?) {
        if let new { set(new) }
    }

    /// Focus stays where it was: the field then shows the stepped value,
    /// and no end of editing can report stale text after the step.
    private func change(by delta: Int) {
        entry.close()
        set(OrderNumberEntry.stepped(value, by: delta, bounds: bounds))
    }
}

/// The keyboard half of an `OrderNumber`: the text the field shows and the
/// value, if any, each change asks the draft to take. Focus alone never
/// changes the value; only typed text does, and the draft always holds what
/// committing the current text would sign.
struct OrderNumberEntry: Equatable {
    /// The captain's text while an edit is open; nil shows the value.
    private(set) var text: String?
    /// The value when the edit opened, kept while the text has no digits.
    private(set) var original: Int?
    /// The value this edit last asked the draft to take. Edits compare with
    /// it, not with a value captured at the last redraw, so two keystrokes
    /// before a redraw still each reach the draft.
    private(set) var asked: Int?

    var editing: Bool { text != nil }

    func display(_ value: Int) -> String { text ?? String(value) }

    /// What committing now would sign, nil when no edit is open. Text with
    /// no digits keeps the value the edit opened with, as it was, so
    /// clearing the field to type a replacement never authorizes the lower
    /// bound or moves a stored value.
    func target(value: Int, bounds: ClosedRange<Int>) -> Int? {
        guard let text else { return nil }
        return Self.number(text, bounds: bounds) ?? original ?? value
    }

    /// The target when the draft doesn't hold it yet, as when bounds move
    /// under typed digits.
    func pending(value: Int, bounds: ClosedRange<Int>) -> Int? {
        target(value: value, bounds: bounds).flatMap { $0 == (asked ?? value) && $0 == value ? nil : $0 }
    }

    /// The field's text changed. Returns the value the draft should take,
    /// or nil when it stays as it is.
    mutating func edit(_ input: String, value: Int, bounds: ClosedRange<Int>) -> Int? {
        // The field reporting the text it already shows is not an edit.
        if text == nil, input == String(value) { return nil }
        if text == nil {
            original = value
            asked = value
        }
        var digits = Self.digits(input, bounds: bounds)
        // Past the maximum, more digits only make it bigger: show the
        // maximum the draft takes. Short of the minimum, keep the digits, so
        // 100 can be typed past 1 and 10.
        if Self.exceeds(digits, bounds) { digits = String(bounds.upperBound) }
        text = digits
        guard let signed = target(value: value, bounds: bounds), signed != asked else { return nil }
        asked = signed
        return signed
    }

    /// The bounds moved under the edit: the value the draft must now take.
    mutating func rebound(value: Int, bounds: ClosedRange<Int>) -> Int? {
        guard let signed = pending(value: value, bounds: bounds) else { return nil }
        asked = signed
        return signed
    }

    /// Focus left or Return was pressed: close the edit, returning a value
    /// the draft must still take, which is nil unless bounds moved under it.
    mutating func commit(value: Int, bounds: ClosedRange<Int>) -> Int? {
        let signed = pending(value: value, bounds: bounds)
        close()
        return signed
    }

    /// The value changed. Our own edits keep the text; anything else, a
    /// stepper or a quote, replaces it with the new value.
    mutating func follow(_ value: Int, bounds: ClosedRange<Int>) {
        if editing, value != asked { close() }
    }

    mutating func close() {
        text = nil
        original = nil
        asked = nil
    }

    /// `value` moved by `delta` into `bounds`, without overflowing at Int's
    /// extremes.
    static func stepped(_ value: Int, by delta: Int, bounds: ClosedRange<Int>) -> Int {
        let (sum, overflow) = value.addingReportingOverflow(delta)
        return clamp(overflow ? (delta < 0 ? Int.min : Int.max) : sum, bounds)
    }

    /// The ASCII digits of `input`; grouping, spaces, units and other
    /// characters drop out. One digit more than the upper bound has is kept,
    /// so an over-long entry reads as over the maximum, never as a new
    /// number from its first digits.
    static func digits(_ input: String, bounds: ClosedRange<Int>) -> String {
        let all = input.filter { $0.isASCII && $0.isWholeNumber }
        let significant = all.drop { $0 == "0" }
        let limit = String(max(0, bounds.upperBound)).count + 1
        return significant.count > limit ? String(significant.prefix(limit)) : all
    }

    /// Whether `digits` spell a number past the upper bound.
    private static func exceeds(_ digits: String, _ bounds: ClosedRange<Int>) -> Bool {
        let significant = digits.drop { $0 == "0" }
        return !significant.isEmpty && (Int(significant).map { $0 > bounds.upperBound } ?? true)
    }

    /// The number `text`'s digits spell, in `bounds`; nil when there are none.
    static func number(_ text: String, bounds: ClosedRange<Int>) -> Int? {
        let digits = digits(text, bounds: bounds)
        guard !digits.isEmpty else { return nil }
        let significant = digits.drop { $0 == "0" }
        return clamp(significant.isEmpty ? 0 : Int(significant) ?? Int.max, bounds)
    }

    private static func clamp(_ value: Int, _ bounds: ClosedRange<Int>) -> Int {
        min(bounds.upperBound, max(bounds.lowerBound, value))
    }
}

/// A native pop-up menu behind the console's steel face. Opening, choosing
/// and the menu's keyboard handling stay native.
struct OrderMenu<Content: View>: View {
    /// What the menu chooses, for VoiceOver: "Cargo", "Route".
    let title: String
    let text: String
    var icon = "chevron.up.chevron.down"
    let key: String
    @ViewBuilder let contents: () -> Content

    init(_ title: String, text: String, icon: String = "chevron.up.chevron.down", key: String,
         @ViewBuilder contents: @escaping () -> Content) {
        self.title = title
        self.text = text
        self.icon = icon
        self.key = key
        self.contents = contents
    }

    var body: some View {
        ConsoleMenu(title, value: text, icon: icon) { contents() }
            .accessibilityIdentifier(key)
    }
}
