import Foundation

// Named standing orders kept with the career. A preset is a complete,
// immutable copy of `StandingOrders` as the captain saved it: it is never
// the running mandate, and saving, overwriting, renaming or deleting one
// approves, buys, signs, flies or rewrites nothing. A running line and its
// summary hold their own copy of the terms they were approved with.
//
// Loading a preset is reading `orders` into a draft. Approval stays the
// ordinary `.schedule(.standing(orders), ship:)` command, which runs every
// check again for the berth, hull, wallet and time it is sent in.

/// One named set of standing orders, saved with the career. It authorizes
/// nothing. Load `orders` into a draft and approve it like any other.
public struct StandingPreset: Codable, Equatable, Sendable, Identifiable {
    /// At most this many presets per career.
    public static let limit = 8
    /// The longest name, in characters, after normalizing.
    public static let nameLength = 32
    /// The newest Unicode version a name may use. Unicode properties come
    /// from the Swift runtime and Foundation of the Mac reading the save,
    /// not from the build: a character assigned in a later version is
    /// unassigned on an older supported macOS, which would then refuse the
    /// whole career. Swift's own tables reached Unicode 14.0 in Swift 5.7,
    /// older than macOS 15's runtime, and that release's Foundation, which
    /// composes, splits and folds names, already supports Emoji 15.1. So a
    /// name within this version reads the same on every supported Mac.
    /// Raise it only with the minimum macOS.
    public static let unicodeVersion: Unicode.Version = (major: 14, minor: 0)

    /// The exact version of one preset a command was made from. A command
    /// naming any other version, or one that has been deleted, is refused
    /// as stale and changes nothing.
    public struct Version: Codable, Equatable, Hashable, Sendable {
        public let id: Int
        public let revision: Int

        public init(id: Int, revision: Int) {
            self.id = id
            self.revision = revision
        }
    }

    /// Stable across overwrites and renames. Never reused in a career.
    public let id: Int
    /// Changes with every save of this preset. Never reused in a career.
    public let revision: Int
    /// Normalized: see `normalizedName(_:)`. Unique in the career, ignoring
    /// case and character width.
    public let name: String
    /// The complete terms as saved, including the savings stop. Loading
    /// them on another hull or at another berth never rewrites them; the
    /// approval check decides whether they can run there.
    public let orders: StandingOrders
    /// When this version was saved.
    public let saved: GameTime

    public var version: Version { Version(id: id, revision: revision) }

    /// The name a preset is stored under: surrounding space trimmed, inner
    /// runs of spaces and line breaks collapsed to one space, in canonical
    /// composed form. Throws `.invalidName` unless it has 1–32 Unicode
    /// scalars including a letter or digit. Control and format characters
    /// are refused, not collapsed, except the zero-width joiners emoji and
    /// some scripts need. So are unassigned, private-use and noncharacter
    /// code points: only assigned characters keep a stable composed form
    /// and case folding across OS releases, which a restore relies on.
    /// Characters newer than `unicodeVersion`, or unknown to this Mac, are
    /// refused with their own explanation. A restore applies the same
    /// rules, so every name saved under them loads on every supported Mac.
    public static func normalizedName(_ text: String) throws -> String {
        // Checked first, so neither normalizing nor splitting on spaces
        // reads a character this Mac or an older one may not know.
        // Private-use characters, such as the Apple logo, are blank or
        // different on other Macs too.
        guard text.unicodeScalars.allSatisfy({ scalar in
            scalar.properties.generalCategory != .privateUse
                && scalar.properties.age.map { $0 <= unicodeVersion } ?? false
        }) else {
            throw CommandRejection(.invalidName, "This name uses a character some supported Macs can’t read, such as a newer emoji. Choose another.")
        }
        let text = text.precomposedStringWithCanonicalMapping
        let words = text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let name = words.joined(separator: " ")
        let scalars = name.unicodeScalars
        guard (1...nameLength).contains(scalars.count),
              !text.unicodeScalars.contains(where: { scalar in
                  switch scalar.properties.generalCategory {
                  // Tabs and line breaks collapse with other spacing.
                  case .control: !CharacterSet.whitespacesAndNewlines.contains(scalar)
                  case .unassigned, .privateUse, .surrogate: true
                  case .format: !joiners.contains(scalar)
                  default: scalar.properties.isNoncharacterCodePoint
                  }
              }),
              scalars.contains(where: { scalar in
                  switch scalar.properties.generalCategory {
                  case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                       .decimalNumber, .letterNumber, .otherNumber: true
                  default: false
                  }
              }) else {
            throw CommandRejection(.invalidName, "Name the strategy with 1–\(nameLength) characters, including a letter or number.")
        }
        return name
    }

    /// Zero-width joiner and non-joiner: kept in names, ignored when
    /// comparing them.
    private static let joiners: Set<Unicode.Scalar> = ["\u{200C}", "\u{200D}"]

    /// Two names that differ only in case, character width or invisible
    /// joiners are the same: equal keys name the same preset. Compare keys
    /// of normalized names, as `normalizedName(_:)` returns them.
    public static func nameKey(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.filter { !joiners.contains($0) }))
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }
}

extension GameState {
    /// The preset with this id, at whatever revision is saved now.
    public func standingPreset(id: Int) -> StandingPreset? { standingPresets.first { $0.id == id } }

    /// Whether `orders` could be approved for `ship` right now: the same
    /// admission and approval checks `.schedule(.standing(orders), ship:)`
    /// runs before it flies, buys or signs anything, without running it.
    /// Nil when they pass. Advisory: prices, berths and work can change
    /// before approval, which checks again, and the first look for a load
    /// runs only on approval. It never changes `orders` to fit.
    public func standingApprovalIssue(_ orders: StandingOrders, ship: ShipID, catalog: GameCatalog) -> CommandRejection? {
        let run = OrderRun(ship: ship, issued: currentTime, instruction: .standing(orders))
        do {
            try admit(.schedule(.standing(orders), ship: ship), catalog: catalog)
            try checkStandingApproval(run, terms: orders, catalog: catalog)
            return nil
        } catch {
            return (error as? CommandRejection) ?? .arithmetic
        }
    }

    /// Save `orders` under `name`: a new preset when `replacing` is nil,
    /// otherwise a new revision of exactly that version, which may rename
    /// it. Checks the terms with `StandingOrders.validate` only. Never
    /// approves, buys, signs or moves anything, and never touches running
    /// orders or their summary.
    mutating func saveStandingPreset(_ orders: StandingOrders, name text: String,
                                     replacing version: StandingPreset.Version?,
                                     catalog: GameCatalog) throws -> CommandReceipt {
        let name = try StandingPreset.normalizedName(text)
        try orders.validate(in: catalog)
        var presets = standingPresets
        let index: Int?
        if let version {
            guard let found = presets.firstIndex(where: { $0.id == version.id }),
                  presets[found].revision == version.revision else {
                throw CommandRejection(.staleQuote, "This strategy changed in another window or was deleted. Nothing was saved. Review it again.")
            }
            index = found
        } else {
            guard presets.count < StandingPreset.limit else {
                throw CommandRejection(.invalidQuantity, "Keep at most \(StandingPreset.limit) strategies. Delete or replace one first.")
            }
            index = nil
        }
        let key = StandingPreset.nameKey(name)
        guard !presets.contains(where: { $0.id != version?.id && StandingPreset.nameKey($0.name) == key }) else {
            throw CommandRejection(.invalidName, "Another strategy is already called “\(name)”. Choose another name or replace it.")
        }
        let revision = try nextPresetRevision()
        let preset = StandingPreset(id: version?.id ?? revision, revision: revision, name: name, orders: orders, saved: currentTime)
        if let index { presets[index] = preset } else { presets.append(preset) }
        presetCounter = revision
        standingPresets = presets
        return .standingPresetSaved(version: preset.version)
    }

    /// Delete exactly the version the captain saw. Running orders keep
    /// their own terms.
    mutating func deleteStandingPreset(_ version: StandingPreset.Version) throws -> CommandReceipt {
        guard let index = standingPresets.firstIndex(where: { $0.id == version.id }),
              standingPresets[index].revision == version.revision else {
            throw CommandRejection(.staleQuote, "This strategy changed in another window or was already deleted. Nothing was deleted. Review it again.")
        }
        standingPresets.remove(at: index)
        return .standingPresetDeleted(id: version.id)
    }

    /// The next preset id or revision, kept inside the bound a restore accepts.
    func nextPresetRevision() throws -> Int {
        guard presetCounter >= 0, presetCounter < Int.max - 2 else { throw CommandRejection.arithmetic }
        return presetCounter + 1
    }

    /// Validate every saved preset before any of it is used: the bound,
    /// identity, ordering, normalized unique names, dates and the terms
    /// themselves, by today's `StandingOrders.validate`.
    func checkStandingPresets(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "A saved strategy is malformed.")
        let presets = standingPresets
        guard presets.count <= StandingPreset.limit, presetCounter >= 0, presetCounter < Int.max - 1,
              presets.isEmpty || presetCounter > 0 else { throw invalid }
        var lastID = 0
        var revisions = Set<Int>(), names = Set<String>()
        for preset in presets {
            // Ids rise in the order presets were created; an overwrite keeps
            // its place.
            guard preset.id > lastID, preset.id <= preset.revision, preset.revision <= presetCounter,
                  revisions.insert(preset.revision).inserted,
                  preset.saved >= .zero, preset.saved <= currentTime,
                  // Swift compares strings by canonical equivalence; a
                  // stored name must be the normalized scalars exactly.
                  (try? StandingPreset.normalizedName(preset.name)).map({ Array($0.unicodeScalars) })
                    == Array(preset.name.unicodeScalars),
                  names.insert(StandingPreset.nameKey(preset.name)).inserted else { throw invalid }
            lastID = preset.id
            try preset.orders.validate(in: catalog)
        }
    }
}
