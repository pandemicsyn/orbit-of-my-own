import CryptoKit
import Foundation
import ImageIO

/// A source is distinct from both the recurring calendar slot and an issued
/// bulletin. Keep the revision so old receipts can still resolve their art.
public struct StoryReference: Codable, Equatable, Hashable, Sendable {
    public let namespace: String
    public let revision: Int
    public let story: String
    public var isBundled: Bool { namespace == "orbit.salvage" }
}

public struct ContentError: Error, LocalizedError, Equatable, Sendable {
    public let field: String
    public let detail: String
    public var errorDescription: String? { "\(field) · \(detail)" }

    public init(_ field: String, _ detail: String) {
        self.field = field
        self.detail = detail
    }
}

/// Import has its own vocabulary. A document cannot supply runtime fields
/// such as a sampled price, a captain's delivery, or a reserved hold.
struct OrbitDocument: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let namespace: String
    let revision: Int
    let title: String
    let requires: [Dependency]?
    let assets: [Artwork]?
    let stories: [Story]
    var campaigns: [Campaign]?
    var shipLaunch: ShipLaunch?
    var shipDesign: NewShipDesign?
    var builderChange: BuilderChange?
    var industryCharter: IndustrialCharter?

    var filingCount: Int {
        [shipLaunch != nil, shipDesign != nil, builderChange != nil].filter { $0 }.count
    }

    struct Dependency: Codable, Equatable, Sendable {
        let namespace: String
        let minimumRevision: Int
    }

    struct Artwork: Codable, Equatable, Sendable {
        let id: String
        let sha256: String
        let png: Data
    }

    struct Story: Codable, Equatable, Sendable {
        let id: String
        let slot: WorldEventKind
        let scope: EventScope
        let headline, report, update, resolution: String
        let leadDays, durationDays, recoveryDays: Int
        let impacts: [Impact]
        let artwork: String?
        var supplyProgram: String?
    }

    struct Impact: Codable, Equatable, Sendable {
        let station, commodity: String
        let supplyMilliPerDay, demandMilliPerDay, batchUnits, delayDays: Int?
    }
}

/// Pin the payload itself. A path or a hash alone cannot restore a career
/// offline. No filesystem access is needed after installation.
public struct ContentPin: Codable, Equatable, Sendable, Identifiable {
    public static let maximumBytes = 1_048_576
    let document: OrbitDocument
    public let checksum: String
    public internal(set) var enabled: Bool
    public var id: String { document.namespace }
    public var revision: Int { document.revision }
    public var title: String { document.title }
    /// Set by the game when the captain accepts a launch. An author can
    /// specify relative lead times, never backdate a factory announcement.
    public internal(set) var announcedAt: GameTime?
    /// Set by the game alongside the announcement, outside the author's JSON.
    /// A pre-price-book save used the class's original list.
    var filedListPrice: Int?

    func listPrice(for model: ShipHullDefinition) throws -> Int {
        let price = filedListPrice ?? model.earlierLists?.first ?? model.price
        guard price > 0, price == model.price || model.earlierLists?.contains(price) == true else {
            throw ContentError(id, "The filed reference price does not belong to this model.")
        }
        return price
    }

    public var shipLaunch: ShipLaunch? { document.shipLaunch }
    public var shipDesign: NewShipDesign? { document.shipDesign }
    public var builderChange: BuilderChange? { document.builderChange }
    public var hasFiling: Bool { document.filingCount > 0 }
    public var headlines: [String] {
        document.stories.map(\.headline) + campaigns.map(\.title) + (hasFiling || industryCharter != nil ? [title] : [])
    }
    public var campaigns: [Campaign] { document.campaigns ?? [] }
    public var isBundled: Bool { id.hasPrefix("orbit.") }

    public func reference(for campaign: Campaign) -> StoryReference {
        StoryReference(namespace: id, revision: revision, story: campaign.id)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }

    /// The shelf can show the bundled exterior without installing the ship
    /// or running a flight qualification just to draw the library.
    package static func bundledPortrait(in data: Data) throws -> Data? {
        let pack = try JSONDecoder().decode(OrbitDocument.self, from: data)
        return pack.assets?.first { $0.id == pack.shipDesign?.drawing.stock }?.png
    }

    init(_ data: Data) throws {
        guard data.count <= Self.maximumBytes else { throw ContentError("Pack", "Use at most 1 MiB of JSON.") }
        do {
            document = try JSONDecoder().decode(OrbitDocument.self, from: data)
        } catch let error as DecodingError {
            let context: DecodingError.Context
            switch error {
            case .keyNotFound(let key, let info):
                throw ContentError(Self.path(info.codingPath + [key]), "Required field is missing.")
            case .typeMismatch(_, let info), .valueNotFound(_, let info), .dataCorrupted(let info): context = info
            @unknown default: throw ContentError("Pack", "Invalid JSON.")
            }
            throw ContentError(Self.path(context.codingPath), "Check the JSON value and type.")
        }
        enabled = true
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let canonical = try encoder.encode(document)
        // Codable normally ignores typos, which can silently turn a shortage
        // into a windfall. Refuse any key that the schema didn't consume.
        try Self.checkKeys(try JSONSerialization.jsonObject(with: data),
                           against: try JSONSerialization.jsonObject(with: canonical), at: "pack")
        checksum = Self.digest(canonical)
    }

    private static func path(_ keys: [any CodingKey]) -> String {
        (["pack"] + keys.map { $0.intValue.map(String.init) ?? $0.stringValue }).joined(separator: ".")
    }

    private static func checkKeys(_ input: Any, against expected: Any, at path: String) throws {
        if let input = input as? [String: Any], let expected = expected as? [String: Any] {
            for key in input.keys.sorted() {
                let field = "\(path).\(key)"
                guard let value = expected[key] else { throw ContentError(field, "Unknown or null field.") }
                if let child = input[key] { try checkKeys(child, against: value, at: field) }
            }
        } else if let input = input as? [Any], let expected = expected as? [Any] {
            for (i, pair) in zip(input, expected).enumerated() {
                try checkKeys(pair.0, against: pair.1, at: "\(path)[\(i)]")
            }
        }
    }
}

extension OrbitDocument {
    static func identifier(_ id: String, field: String) throws {
        guard (1...64).contains(id.utf8.count), id.utf8.first.map({ (97...122).contains($0) }) == true,
              !id.hasSuffix("."), !id.contains(".."),
              id.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 })
        else { throw ContentError(field, "Use a short lowercase ID with letters, digits, dots or hyphens.") }
    }

    static func label(_ text: String, field: String, limit: Int) throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= limit, text.utf8.count <= limit * 4,
              text.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ContentError(field, "Use 1–\(limit) characters on one line.")
        }
    }

    func compile(in catalog: GameCatalog) throws -> [WorldStory] {
        guard schemaVersion == 1 else { throw ContentError("schemaVersion", "Expected version 1.") }
        try Self.identifier(namespace, field: "namespace")
        try Self.label(title, field: "title", limit: 72)
        guard (1...1_000_000).contains(revision) else { throw ContentError("revision", "Use 1–1000000.") }
        guard filingCount <= 1 else {
            throw ContentError("Shipyard", "File each design, series or builder change in its own pack.")
        }
        let items = stories.count + (campaigns?.count ?? 0) + filingCount + (industryCharter == nil ? 0 : 1)
        guard (1...12).contains(items) else {
            throw ContentError("stories", "Supply a charter or 1–12 stories, campaigns and shipyard filings.")
        }
        try validateCampaigns(in: catalog)
        guard (assets?.count ?? 0) <= 12 else { throw ContentError("assets", "Use at most 12 illustrations.") }
        var artwork = Set<String>()
        for (index, asset) in (assets ?? []).enumerated() {
            let field = "assets[\(index)]"
            try Self.identifier(asset.id, field: field + ".id")
            guard artwork.insert(asset.id).inserted else { throw ContentError(field + ".id", "Duplicate artwork.") }
            guard asset.png.count <= 512 * 1024, asset.png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
                  let source = CGImageSourceCreateWithData(asset.png as CFData, nil), CGImageSourceGetCount(source) == 1,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int, (1...2048).contains(width),
                  let height = properties[kCGImagePropertyPixelHeight] as? Int, (1...2048).contains(height),
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil,
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
                throw ContentError(field + ".png", "Use a single PNG up to 512 KiB and 2048 pixels per side.")
            }
            guard ContentPin.digest(asset.png) == asset.sha256 else {
                throw ContentError(field + ".sha256", "The illustration checksum does not match.")
            }
        }
        var ids = Set((campaigns ?? []).map(\.id))
        return try stories.enumerated().map { index, story in
            let field = "stories[\(index)]"
            try Self.identifier(story.id, field: field + ".id")
            guard ids.insert(story.id).inserted else { throw ContentError(field + ".id", "Duplicate story ID.") }
            if let asset = story.artwork, !artwork.contains(asset) {
                throw ContentError(field + ".artwork", "Unknown illustration.")
            }
            let reference = StoryReference(namespace: namespace, revision: revision, story: story.id)
            return try story.compile(in: catalog, field: field, reference: reference)
        }
    }
}

extension OrbitDocument.Story {
    func compile(in catalog: GameCatalog, field: String, reference: StoryReference) throws -> WorldStory {
        // Restrict imports to slots that use ordinary physical market effects.
        // A named solar flare, strike or research slot has additional rules.
        switch (slot, scope) {
        case (.scrap, .system), (.relay, .system), (.heat, .planet), (.heat, .station), (.heat, .region): break
        default: throw ContentError(field + ".slot", "Use scrap or relay for system news, heat for local or regional news.")
        }
        try OrbitDocument.label(headline, field: field + ".headline", limit: 78)
        for (name, text) in [("report", report), ("update", update), ("resolution", resolution)] {
            try OrbitDocument.label(text, field: field + "." + name, limit: 600)
        }
        guard (1...730).contains(leadDays), (50...1200).contains(durationDays), (1...365).contains(recoveryDays),
              leadDays + durationDays * 110 / 100 + recoveryDays <= (scope == .system ? 1_600 : 2_000) else {
            throw ContentError(field + ".durationDays", "Check lead, duration and recovery against the calendar limits.")
        }
        guard (1...18).contains(impacts.count) else { throw ContentError(field + ".impacts", "Use 1–18 changes.") }
        var pairs = Set<String>()
        let effects: [MarketImpact] = try impacts.enumerated().map { index, impact in
            let path = field + ".impacts[\(index)]"
            let port = StationID(rawValue: impact.station)
            let good = CommodityID(rawValue: impact.commodity)
            guard let station = catalog.stations[port] else { throw ContentError(path + ".station", "Unknown station.") }
            guard let rule = station.marketRules[good], catalog.commodities[good] != nil else {
                throw ContentError(path + ".commodity", "This port does not trade that commodity.")
            }
            guard pairs.insert(impact.station + "/" + impact.commodity).inserted else {
                throw ContentError(path, "Use one change per station and commodity.")
            }
            let supply = impact.supplyMilliPerDay ?? 0, demand = impact.demandMilliPerDay ?? 0
            let batch = impact.batchUnits ?? 0, delay = impact.delayDays ?? 0
            let cap = max(0, min(300, rule.storageCapacity))
            guard (-750...750).contains(supply), (0...750).contains(demand), (-cap...cap).contains(batch),
                  (-750...750).contains(supply - demand), supply != demand || batch != 0 else {
                throw ContentError(path, "Check supply, demand and batch units. A change must move stock.")
            }
            guard delay >= 0, delay <= durationDays * 90 / 100 - 45 else {
                throw ContentError(path + ".delayDays", "Leave 45 days before the earliest recovery.")
            }
            return MarketImpact(port, good, supply: supply, demand: demand, batch: batch, delay: delay)
        }
        let ports = Set(effects.map(\.station))
        guard (scope == .station || scope == .planet) ? ports.count == 1 : ports.count >= 2 else {
            throw ContentError(field + ".scope", "The coverage and affected stations disagree.")
        }
        var story = WorldStory(slot, scope, headline, report, update: update, resolution: resolution,
                               lead: leadDays, duration: durationDays, recovery: recoveryDays, impacts: effects)
        story.source = reference
        if let id = supplyProgram {
            guard scope == .system, let program = catalog.supplyPrograms.first(where: { $0.id == id }),
                  effects.contains(where: { $0.station == program.successful.destination &&
                      $0.commodity == program.successful.commodity }) else {
                throw ContentError(field + ".supplyProgram", "Choose a supported program affecting its receiving market.")
            }
            story.supplyProgram = id
        }
        return story
    }
}
