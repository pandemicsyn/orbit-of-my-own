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
    /// Called once the captain settles on a value: a stepper key, Return or
    /// leaving the field, never each keystroke, so "12" passes "1" quietly.
    var settle: ((Int) -> Void)? = nil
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
            // A malformed entry says what it kept in the detail's place.
            if let cue = entry.cue {
                Text(cue).foregroundStyle(PortPalette.warning).font(.system(size: 13, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.85).accessibilityIdentifier("\(key).cue")
            } else if !detail.isEmpty {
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
            .accessibilityHint(Text(entry.cue ?? ""))
            .onChange(of: focused) { _, editing in
                // A cue lasts until the captain comes back to the field.
                if editing { entry.dismissCue() } else { commit() }
            }
            .onChange(of: value) { _, new in
                // A quote button can update the model while the field still
                // has keyboard focus. Display the amount that will be signed.
                entry.follow(new, bounds: bounds)
            }
            .onChange(of: bounds) { _, new in apply(entry.rebound(value: value, bounds: new)) }
            .onSubmit {
                commit()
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

    private func commit() {
        let open = entry.editing
        let signed = entry.commit(value: value, bounds: bounds)
        apply(signed)
        if open { settle?(signed ?? value) }
        guard open, let cue = entry.cue else { return }
        // High priority, so VoiceOver reading the next field doesn't cut it off.
        var message = AttributedString(cue)
        message.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(message).post()
    }

    /// Focus stays where it was: the field then shows the stepped value,
    /// and no end of editing can report stale text after the step.
    private func change(by delta: Int) {
        entry.close()
        let stepped = OrderNumberEntry.stepped(value, by: delta, bounds: bounds)
        set(stepped)
        settle?(stepped)
    }
}

/// The keyboard half of an `OrderNumber`: the text the field shows and the
/// value, if any, each change asks the draft to take. Focus alone never
/// changes the value; only typed text does, and the draft always holds what
/// committing the current text would sign. Only a whole, nonnegative number
/// is read: anything else keeps the value the edit opened with and says so.
struct OrderNumberEntry: Equatable {
    /// What a field's text says.
    enum Reading: Equatable {
        /// Nothing yet: a replacement is still to be typed.
        case empty
        /// A whole number, saturating at Int.max, before clamping to bounds.
        case number(Int)
        /// Not a whole, nonnegative number: a sign, a decimal, a letter.
        case malformed
    }

    /// The captain's text while an edit is open, as typed; nil shows the value.
    private(set) var text: String?
    /// The value when the edit opened, kept while the text isn't a number.
    private(set) var original: Int?
    /// The value this edit last asked the draft to take. Edits compare with
    /// it, not with a value captured at the last redraw, so two keystrokes
    /// before a redraw still each reach the draft.
    private(set) var asked: Int?
    /// The value a malformed edit kept when it closed, until the next change.
    private(set) var kept: Int?

    var editing: Bool { text != nil }

    func display(_ value: Int) -> String { text ?? String(value) }

    /// A short note while the text is malformed, or after a malformed edit
    /// closed: the field still holds the value it opened with.
    var cue: String? {
        if let text, Self.read(text) == .malformed, let original { return Self.cue(original) }
        return kept.map(Self.cue)
    }

    static func cue(_ kept: Int) -> String { "Whole numbers · kept \(kept)" }

    /// What committing now would sign, nil when no edit is open. Empty or
    /// malformed text keeps the value the edit opened with, as it was, so
    /// clearing the field or a stray character never authorizes the lower
    /// bound, a different number or moves a stored value.
    func target(value: Int, bounds: ClosedRange<Int>) -> Int? {
        guard let text else { return nil }
        if case .number(let number) = Self.read(text) { return Self.clamp(number, bounds) }
        return original ?? value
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
        kept = nil
        // Past the maximum, more digits only make it bigger: show the
        // maximum the draft takes. Short of the minimum, keep the digits, so
        // 100 can be typed past 1 and 10.
        if case .number(let number) = Self.read(input), number > bounds.upperBound {
            text = String(bounds.upperBound)
        } else {
            text = input
        }
        guard let signed = target(value: value, bounds: bounds), signed != asked else { return nil }
        asked = signed
        return signed
    }

    /// The bounds moved under the edit: the value the draft must now take.
    /// An outside change arriving with them wins, as in `follow`; a typed
    /// number now past the maximum shows the maximum, as in `edit`.
    mutating func rebound(value: Int, bounds: ClosedRange<Int>) -> Int? {
        guard let text else { return nil }
        guard value == asked else {
            close()
            return nil
        }
        guard let signed = pending(value: value, bounds: bounds) else { return nil }
        if case .number(let typed) = Self.read(text), typed > bounds.upperBound { self.text = String(signed) }
        asked = signed
        return signed
    }

    /// Focus left or Return was pressed: close the edit, returning a value
    /// the draft must still take, which is nil unless bounds moved under it.
    /// Malformed text gives way to the value it kept, with the cue.
    mutating func commit(value: Int, bounds: ClosedRange<Int>) -> Int? {
        // Return, then focus leaving, commits twice; the cue outlives both.
        guard let text else { return nil }
        let signed = pending(value: value, bounds: bounds)
        let malformed = Self.read(text) == .malformed
        let opened = original
        close()
        if malformed { kept = opened }
        return signed
    }

    /// The value changed. Our own edits keep the text; anything else, a
    /// stepper or a quote, replaces it with the new value and its cue.
    mutating func follow(_ value: Int, bounds: ClosedRange<Int>) {
        if editing {
            if value != asked { close() }
        } else if kept != nil, kept != value {
            kept = nil
        }
    }

    mutating func dismissCue() { kept = nil }

    mutating func close() {
        text = nil
        original = nil
        asked = nil
        kept = nil
    }

    /// `value` moved by `delta` into `bounds`, without overflowing at Int's
    /// extremes.
    static func stepped(_ value: Int, by delta: Int, bounds: ClosedRange<Int>) -> Int {
        let (sum, overflow) = value.addingReportingOverflow(delta)
        return clamp(overflow ? (delta < 0 ? Int.min : Int.max) : sum, bounds)
    }

    /// Reads `text` as a whole, nonnegative number: ASCII digits, grouped in
    /// threes if at all, with an optional "cr", and space around. Groups are
    /// marked by spaces, the locale's grouping separator, or a comma where
    /// the comma isn't the decimal mark. Signs, decimals, letters, other
    /// digits and loose grouping are malformed, never mashed into some
    /// other number.
    static func read(_ text: String, locale: Locale = .current) -> Reading {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return .empty }
        if body.lowercased().hasSuffix("cr") {
            body = String(body.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }
        let digit = { (character: Character) in character.isASCII && character.isWholeNumber }
        let marks = Set(body.filter { !digit($0) })
        var digits = body
        if let mark = marks.first {
            let decimal = locale.decimalSeparator ?? "."
            let grouping = ([",", " ", "\u{00A0}", "\u{202F}"] + [locale.groupingSeparator].compactMap { $0 })
                .filter { $0 != decimal }
            guard marks.count == 1, grouping.contains(String(mark)) else { return .malformed }
            let groups = body.split(separator: mark, omittingEmptySubsequences: false)
            // No grouped number starts with 0: "0,500" is a decimal somewhere.
            guard (1...3).contains(groups[0].count), groups[0].first != "0",
                  groups.dropFirst().allSatisfy({ $0.count == 3 })
            else { return .malformed }
            digits = groups.joined()
        }
        guard !digits.isEmpty, digits.allSatisfy(digit) else { return .malformed }
        let significant = digits.drop { $0 == "0" }
        return .number(significant.isEmpty ? 0 : Int(significant) ?? Int.max)
    }

    /// The number `text` spells, in `bounds`; nil when it's empty or malformed.
    static func number(_ text: String, bounds: ClosedRange<Int>) -> Int? {
        guard case .number(let number) = read(text) else { return nil }
        return clamp(number, bounds)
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
