import Foundation

public extension GameCatalog {
    /// Superseded revisions stay in the save for previously published news.
    /// Only the most recent revision can appear in the active calendar.
    var currentPacks: [ContentPin] {
        contentPacks.filter { pin in !contentPacks.contains { $0.id == pin.id && $0.revision > pin.revision } }
    }

    func illustration(for reference: StoryReference?) -> Data? {
        if let reference, reference.isPersonal {
            return lives?.campaign(reference)?.artwork.flatMap { lives?.artwork($0) }
        }
        guard let reference,
              let pack = contentPacks.first(where: { $0.id == reference.namespace && $0.revision == reference.revision }),
              let id = pack.document.stories.first(where: { $0.id == reference.story })?.artwork ??
                pack.campaigns.first(where: { $0.id == reference.story })?.artwork else { return nil }
        return pack.document.assets?.first(where: { $0.id == id })?.png
    }

    func installingContent(_ data: Data, at now: GameTime = .zero) throws -> Self {
        var pin = try ContentPin(data)
        if pin.hasFiling || pin.industryCharter != nil { pin.announcedAt = now }
        if let base = pin.shipDesign?.classHull ?? pin.shipLaunch?.baseHull {
            pin.filedListPrice = hulls[ShipHullID(rawValue: base)]?.price
        }
        guard !pin.isBundled else { throw ContentError("namespace", "The orbit namespace belongs to the game.") }
        let candidate = try adding(pin)
        if let charter = pin.industryCharter { try candidate.certifyCharter(charter) }
        if pin.shipDesign != nil, !shipIntroductions.contains(where: { $0.id == pin.id }),
           let introduction = candidate.shipIntroductions.first(where: { $0.id == pin.id }) {
            try candidate.certifyDesign(introduction)
        }
        return candidate
    }

    func settingContent(_ namespace: String, enabled: Bool) throws -> Self {
        var pins = contentPacks
        guard let current = currentPacks.first(where: { $0.id == namespace }), !current.isBundled,
              let index = pins.firstIndex(of: current) else { throw ContentError("namespace", "Unknown or built-in pack.") }
        guard current.industryCharter == nil else {
            throw ContentError("industryCharter", "The charter is permanent. Its products and workshops belong to this career.")
        }
        pins[index].enabled = enabled
        return try resolving(pins)
    }
}

extension GameCatalog {
    package func installingBundledPack(_ data: Data) throws -> Self {
        let pin = try ContentPin(data)
        guard pin.isBundled else { throw ContentError("namespace", "Missing built-in namespace.") }
        return try adding(pin)
    }

    private func adding(_ pin: ContentPin) throws -> Self {
        var pins = contentPacks
        // A new filing must have a distinct name in today's catalog. Once
        // filed, the namespace owns the design even if a future factory
        // adopts its name. The immutable filing check still covers revisions.
        if let design = pin.shipDesign, !shipIntroductions.contains(where: { $0.id == pin.id }),
           hulls.values.contains(where: { $0.displayName.caseInsensitiveCompare(design.name) == .orderedSame }) {
            throw ContentError("shipDesign.name", "Use a distinct model name.")
        }
        if let previous = currentPacks.first(where: { $0.id == pin.id }) {
            guard pin.revision > previous.revision else {
                throw ContentError("revision", "\(pin.id) already has revision \(previous.revision). Increase the revision to update it.")
            }
            for index in pins.indices where pins[index].id == pin.id { pins[index].enabled = false }
        }
        pins.append(pin)
        return try resolving(pins)
    }

    /// Rebuild on a copy. Validate even disabled definitions so a damaged save
    /// cannot hide an invalid dependency or illustration until it is used.
    package func resolving(_ pins: [ContentPin]) throws -> Self {
        guard pins.count <= 32 else { throw ContentError("Pack library", "A career can pin up to 32 revisions.") }
        var latest = [String: ContentPin]()
        var editions = Set<String>()
        var size = 0
        var compiled: [WorldStory] = []
        var copy = self
        // Restore the unmodified factory catalog before replaying permanent
        // filings. A previously resolved catalog is also a valid input.
        copy.removeCharters()
        copy.hulls = hulls.filter { !$0.value.isSuccessor && $0.value.introduction == nil }
        for id in copy.hulls.keys {
            copy.hulls[id]?.production = nil
            copy.hulls[id]?.builderChanges = []
        }
        let ordered = pins.sorted { ($0.id, $0.revision) < ($1.id, $1.revision) }
        copy.contentPacks = ordered
        for required in contentPacks where required.isBundled && !ordered.contains(where: { $0.id == required.id }) {
            throw ContentError(required.id, "Missing built-in pack.")
        }
        for pin in ordered {
            let bytes = try pin.encoded()
            size += bytes.count
            guard bytes.count <= ContentPin.maximumBytes, size <= 4 * ContentPin.maximumBytes else {
                throw ContentError(pin.id, "The pack library exceeds its storage allowance.")
            }
            guard pin.checksum == ContentPin.digest(bytes) else { throw ContentError(pin.id, "Damaged pack checksum.") }
            guard editions.insert("\(pin.id)@\(pin.revision)").inserted else {
                throw ContentError(pin.id, "Duplicate revision.")
            }
            guard latest[pin.id]?.enabled != true else { throw ContentError(pin.id, "An older revision is still enabled.") }
            guard !pin.isBundled || (pin.id == "orbit.salvage" && pin.enabled) else {
                throw ContentError(pin.id, "Invalid built-in pack.")
            }
            latest[pin.id] = pin
            guard (pin.hasFiling || pin.industryCharter != nil) == (pin.announcedAt != nil), (pin.announcedAt ?? .zero) >= .zero else {
                throw ContentError(pin.id, "Missing or unexpected filing date.")
            }
        }

        // Verify every payload before allocating a new listing. A story can
        // refer to a charter regardless of its namespace's sort position.
        let charters = ordered.filter { $0.industryCharter != nil }
        for pin in charters { try copy.registerCharter(pin) }
        if !charters.isEmpty { try copy.validateFreight() }
        for pin in ordered {
            let stories = try pin.document.compile(in: copy)
            if pin.enabled { compiled.append(contentsOf: stories) }
        }

        var visiting = Set<String>(), done = Set<String>()
        func visit(_ pin: ContentPin) throws {
            if done.contains(pin.id) { return }
            guard visiting.insert(pin.id).inserted else { throw ContentError(pin.id + ".requires", "Circular dependency.") }
            var dependencies = Set<String>()
            for dep in pin.document.requires ?? [] {
                let path = pin.id + ".requires"
                guard dependencies.insert(dep.namespace).inserted else { throw ContentError(path, "Duplicate dependency.") }
                guard let required = latest[dep.namespace], dep.minimumRevision > 0,
                      required.revision >= dep.minimumRevision else {
                    throw ContentError(path, "Requires \(dep.namespace) revision \(dep.minimumRevision) or later.")
                }
                guard !pin.enabled || required.enabled else { throw ContentError(path, "Enable \(dep.namespace) first.") }
                try visit(required)
            }
            visiting.remove(pin.id)
            done.insert(pin.id)
        }
        for key in latest.keys.sorted() {
            if let pin = latest[key] { try visit(pin) }
        }
        try copy.restoreShipyards(from: ordered)
        copy.stories.removeAll { $0.source != nil }
        copy.stories += compiled
        return copy
    }

    func definition(for reference: StoryReference) throws -> WorldStory {
        guard let pin = contentPacks.first(where: { $0.id == reference.namespace && $0.revision == reference.revision }),
              let story = pin.document.stories.first(where: { $0.id == reference.story }) else {
            throw ContentError("Wire", "A published story is missing from its pack.")
        }
        return try story.compile(in: self, field: reference.story, reference: reference)
    }
}
