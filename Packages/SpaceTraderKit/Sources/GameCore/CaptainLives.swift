import Foundation

/// The game's own personal correspondence for the three Ceres origins. The
/// definitions ship inside the app and use the ordinary campaign graph,
/// offers, Inbox, jobs and history. They never occupy a pack slot, never
/// appear in a save's pins and cannot be installed, disabled or replaced
/// by an imported pack. A save resolves its runs only against this edition.
public struct CaptainLives: Codable, Equatable, Sendable {
    public static let namespace = "orbit.lives"
    public static let revision = 1
    /// Paid crossings before the first letter: signed freight, public
    /// passenger flights, spot-trade arrivals and belt shifts all count.
    /// Mail never interrupts the first few runs of a new career.
    public static let paidTripsBeforeMail = 6
    /// Each arc belongs to exactly one origin. Its own `when.origin` must agree.
    public static let origins: [String: CaptainOrigin] = ["family": .ownName, "watch": .offWatch, "belt": .beltRat]
    /// Saves resolve their runs against this exact edition, so a published
    /// revision is frozen. Record its canonical checksum here at release;
    /// an edited file then fails assembly instead of stranding careers.
    static let publishedChecksums: Set<String> = []

    let pin: ContentPin

    public var title: String { pin.title }
    public var checksum: String { pin.checksum }
    public var campaigns: [Campaign] { pin.campaigns }

    public func campaign(id: String) -> Campaign? { campaigns.first { $0.id == id } }
    public func campaign(for origin: CaptainOrigin) -> Campaign? {
        campaigns.first { Self.origins[$0.id] == origin }
    }
    public func reference(for campaign: Campaign) -> StoryReference {
        StoryReference(namespace: Self.namespace, revision: Self.revision, story: campaign.id)
    }
    public func campaign(_ reference: StoryReference) -> Campaign? {
        guard Self.owns(reference) else { return nil }
        return campaign(id: reference.story)
    }
    public static func owns(_ reference: StoryReference) -> Bool {
        reference.namespace == namespace && reference.revision == revision
    }
    func artwork(_ id: String) -> Data? { pin.document.assets?.first { $0.id == id }?.png }
}

extension StoryReference {
    /// The namespace alone identifies the built-in arcs; any other revision
    /// under it is an impersonation and never resolves.
    public var isPersonal: Bool { namespace == CaptainLives.namespace }
}

public extension GameCatalog {
    /// Every built-in personal arc, in their published order. Empty when the
    /// build carries no personal correspondence.
    var personalCampaigns: [Campaign] { lives?.campaigns ?? [] }

    /// Look up a built-in arc by its local ID (`family`, `watch`, `belt`)
    /// or its full key (`orbit.lives/family`).
    func personalCampaign(_ id: String) -> Campaign? {
        let local = id.hasPrefix(CaptainLives.namespace + "/") ? String(id.dropFirst(CaptainLives.namespace.count + 1)) : id
        return lives?.campaign(id: local)
    }

    func personalCampaign(for origin: CaptainOrigin) -> Campaign? { lives?.campaign(for: origin) }
}

extension GameCatalog {
    /// Load the trusted edition once while assembling the bundled catalog.
    /// The same validator as an import runs against the finished catalog.
    package func installingLives(_ data: Data) throws -> Self {
        guard lives == nil else { throw ContentError("lives", "The personal correspondence is already installed.") }
        let pin = try ContentPin(data)
        let document = pin.document
        guard pin.id == CaptainLives.namespace, pin.revision == CaptainLives.revision else {
            throw ContentError("namespace", "Use \(CaptainLives.namespace) revision \(CaptainLives.revision).")
        }
        guard document.stories.isEmpty, document.requires == nil, document.filingCount == 0,
              document.industryCharter == nil, !pin.campaigns.isEmpty else {
            throw ContentError("campaigns", "Supply only personal campaigns, without stories, dependencies or filings.")
        }
        guard CaptainLives.publishedChecksums.isEmpty || CaptainLives.publishedChecksums.contains(pin.checksum) else {
            throw ContentError("checksum", "A published personal edition cannot change. Keep revision \(CaptainLives.revision) exactly.")
        }
        guard try document.compile(in: self).isEmpty else { throw ContentError("stories", "Unexpected story.") }
        for (index, arc) in pin.campaigns.enumerated() {
            guard let origin = CaptainLives.origins[arc.id], arc.when?.origin == origin else {
                throw ContentError("campaigns[\(index)]", "Use family, watch or belt with its own origin.")
            }
        }
        var copy = self
        copy.lives = CaptainLives(pin: pin)
        return copy
    }
}

public extension GameState {
    /// Every personal run this captain has received, in introduction order.
    var personalRuns: [CampaignRun] { campaigns.filter { $0.source.isPersonal } }

    /// A run by local arc ID or full key, for the Inbox and agent tools.
    func personalRun(_ id: String) -> CampaignRun? {
        let key = id.hasPrefix(CaptainLives.namespace + "/") ? id : CaptainLives.namespace + "/" + id
        return personalRuns.first { $0.id == key }
    }

    /// Paid crossings still needed before this captain's own arc can open,
    /// or nil when no arc applies, it has already been introduced, or the
    /// trips are done but the wire has not opened yet.
    func paidTripsBeforePersonalMail(catalog: GameCatalog) -> Int? {
        guard let origin = captain?.license.origin, let lives = catalog.lives,
              let arc = lives.campaign(for: origin),
              !campaigns.contains(where: { $0.source == lives.reference(for: arc) }) else { return nil }
        let remaining = max(0, CaptainLives.paidTripsBeforeMail - ledger.paidTrips)
        return remaining > 0 || world != nil ? remaining : nil
    }
}

extension GameState {
    func qualifiesForPersonalMail(_ arc: Campaign, catalog: GameCatalog) -> Bool {
        captain != nil && ledger.paidTrips >= CaptainLives.paidTripsBeforeMail &&
            qualifies(for: arc, namespace: CaptainLives.namespace, catalog: catalog)
    }

    /// Call wherever the paid-trip count can rise and wherever packs are
    /// introduced, so play, saves and offline advancement open the letter
    /// at the same second. Never spends money or advances time.
    mutating func beginPersonalCampaigns(catalog: GameCatalog) throws {
        guard world != nil, let lives = catalog.lives else { return }
        if personalMailEdition == nil { personalMailEdition = CaptainLives.revision }
        for arc in lives.campaigns {
            let source = lives.reference(for: arc)
            guard !campaigns.contains(where: { $0.id == source.campaignKey }),
                  qualifiesForPersonalMail(arc, catalog: catalog) else { continue }
            try introduceCampaign(source, catalog: catalog)
        }
    }
}
