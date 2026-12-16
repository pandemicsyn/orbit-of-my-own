import Foundation

/// Standing instructions for one career. Only the captain can create a
/// grant. A guest can use a prepaid slot, never increase the allowance.
public struct WireMandate: Codable, Equatable, Sendable {
    public enum Pace: Int, Codable, CaseIterable, Sendable {
        case frequent = 5, regular = 15, rare = 35
    }
    public enum Intensity: String, Codable, CaseIterable, Sendable {
        case light, standard, strong
        public var fee: Int {
            switch self { case .light: 3; case .standard: 6; case .strong: 12 }
        }
        /// Sum of daily flows in milliunits, or the equivalent delivery
        /// over the first 45 days. Amplitude and duration are both capped.
        public var limit: Int { fee * 25 }
    }
    public enum Theme: String, Codable, CaseIterable, Sendable {
        case provisions, industry, energy
        public var commodities: [String] {
            switch self {
            case .provisions: ["commodity.food", "commodity.water"]
            case .industry: ["commodity.machinery", "commodity.ore", "commodity.bearings"]
            case .energy: ["commodity.fuel"]
            }
        }
    }
    public enum Editor: String, Codable, CaseIterable, Sendable {
        case local, shared, guests
        public var title: String {
            switch self { case .local: "Wire only"; case .shared: "Wire + agents"; case .guests: "Agents only" }
        }
    }
    public var pace: Pace = .regular
    public var intensity: Intensity = .standard
    public var themes: Set<Theme> = Set(Theme.allCases)
    public var editor: Editor = .local
    public var count: Int = 6
    public var budget: Int { min(50, max(0, count)) * intensity.fee }
    public init() {}
    var valid: Bool { !themes.isEmpty && (1...50).contains(count) }
}

public struct WireAgreement: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let approved: GameTime
    public let terms: WireMandate
    public internal(set) var accepted = 0
    public internal(set) var ended: GameTime?
    public var remaining: Int { ended == nil ? terms.count - accepted : 0 }
    public var unusedCredits: Int { remaining * terms.intensity.fee }
}

public struct WireEpisode: Codable, Equatable, Identifiable, Sendable {
    public enum Author: String, Codable, Sendable { case wire, guest }
    public let id: String
    public let agreement: Int
    public internal(set) var accepted: GameTime
    public let author: Author
    public internal(set) var published: GameTime?
    public internal(set) var headline: String?
    public internal(set) var cancelled = false
    public var pending: Bool { published == nil && !cancelled }
    var source: StoryReference { StoryReference(namespace: "orbit.series", revision: 1, story: id) }
    // The exact story stays pinned until its Wire edition leaves circulation.
    // Older entries retain the decision, date, text and idempotency key only.
    let theme: WireMandate.Theme
    let edition: Int
    let fingerprint: String
    let subject: String
    var script: OrbitDocument.Story?
    let seal: String
    static func digest(_ story: OrbitDocument.Story, id: String, edition: Int) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try ContentPin.digest(Data("\(id)/\(edition)/".utf8) + encoder.encode(story))
    }

    func definition(_ catalog: GameCatalog) throws -> WorldStory {
        guard let script else { throw ContentError("Wire", "This edition has left circulation.") }
        return try script.compile(in: catalog, field: "Issue", reference: source)
    }
}

public struct GuestIssuePlan: Sendable {
    let issue: WireEpisode
    let epoch: GameTime
    let seed: UInt64
}

struct MasterDesk: Codable, Equatable, Sendable {
    var agreements: [WireAgreement] = []
    var episodes: [WireEpisode] = []
    var active: WireAgreement? { agreements.last.flatMap { $0.ended == nil ? $0 : nil } }
    var queued: WireEpisode? { episodes.last.flatMap { $0.pending ? $0 : nil } }
    var automatic: Bool { active.map { $0.terms.editor != .guests } ?? false }

    func eligible(_ slot: WorldCalendar.CommercialSlot, after start: GameTime) -> Bool {
        guard let active else { return false }
        let previous = episodes.last(where: { !$0.cancelled })
        let anchor = max(active.approved, previous?.published ?? .zero)
        return slot.date >= anchor.addingDays(active.terms.pace.rawValue * 365) && slot.date >= start
    }

    mutating func reserve(_ episode: WireEpisode) {
        let index = agreements.count - 1
        agreements[index].accepted += 1
        if agreements[index].accepted == agreements[index].terms.count { agreements[index].ended = episode.accepted }
        episodes.append(episode)
    }

    func recent(_ candidates: [OrbitDocument.Story]) -> [OrbitDocument.Story] {
        let past = episodes.reversed().lazy.filter { !$0.cancelled }.prefix(4)
        var options = candidates
        for issue in past {
            let filtered = options.filter { $0.id != issue.subject }
            if !filtered.isEmpty { options = filtered }
        }
        if let latest = past.first {
            let different = options.filter { $0.topic != latest.theme }
            if !different.isEmpty { return different }
        }
        return options
    }
}

extension GameCatalog {
    package mutating func loadSeries(_ data: Data) throws {
        let document = try ContentPin(data).document
        _ = try document.compile(in: self)
        guard document.namespace == "orbit.series",
              WireMandate.Theme.allCases.allSatisfy({ theme in document.stories.filter { $0.topic == theme }.count >= 3 })
        else { throw ContentError("Series", "Each subject needs at least three distinct stories.") }
        for story in document.stories {
            guard let theme = story.topic else { throw ContentError("Series", "Mixed topic.") }
            try story.checkEpisode(theme: theme, strength: .standard)
        }
        episodeTemplates = document.stories
    }
}

extension OrbitDocument.Story {
    var topic: WireMandate.Theme? {
        WireMandate.Theme.allCases.first { theme in impacts.allSatisfy { theme.commodities.contains($0.commodity) } }
    }

    func checkEpisode(theme: WireMandate.Theme, strength: WireMandate.Intensity) throws {
        guard scope == .system, supplyProgram == nil, artwork == nil, topic == theme,
              (45...180).contains(leadDays), (160...540).contains(durationDays),
              (30...180).contains(recoveryDays), (2...5).contains(impacts.count),
              impacts.contains(where: { ($0.delayDays ?? 0) == 0 }),
              impacts.allSatisfy({ impact in
                  let supply = impact.supplyMilliPerDay ?? 0, demand = impact.demandMilliPerDay ?? 0
                  return (impact.batchUnits ?? 0) == 0 && abs(supply) + demand <= strength.limit
              }) else { throw ContentError("Issue", "Use a temporary system story within the approved topic, rates and timing.") }
    }

    func scaled(_ strength: WireMandate.Intensity) -> Self {
        let effects = impacts.map { impact -> OrbitDocument.Impact in
            func rate(_ n: Int?) -> Int? {
                guard let n, n != 0 else { return nil }
                return n.signum() * max(1, abs(n) * strength.fee / 6)
            }
            return .init(station: impact.station, commodity: impact.commodity,
                         supplyMilliPerDay: rate(impact.supplyMilliPerDay), demandMilliPerDay: rate(impact.demandMilliPerDay),
                         batchUnits: nil, delayDays: impact.delayDays)
        }
        return .init(id: id, slot: slot, scope: scope, headline: headline, report: report,
                     update: update, resolution: resolution, leadDays: leadDays, durationDays: durationDays,
                     recoveryDays: recoveryDays, impacts: effects, artwork: nil)
    }
}

public extension GameState {
    var wireAgreements: [WireAgreement] { master?.agreements ?? [] }
    var wireEpisodes: [WireEpisode] { master?.episodes ?? [] }
    var ongoingMaster: WireAgreement? { master?.active }
    var queuedEpisode: WireEpisode? { master?.queued }

    /// Charge once, up front, in game credits. Future editions cannot take
    /// money from a flight budget. Stopping refunds every unassigned slot.
    mutating func authorizeMaster(_ terms: WireMandate, catalog: GameCatalog) throws {
        guard world != nil, captain != nil, !catalog.episodeTemplates.isEmpty else {
            throw ContentError("Wire", "Finish your first delivery before opening a series.")
        }
        guard terms.valid, ongoingMaster == nil, queuedEpisode == nil, pendingCommission == nil else {
            throw ContentError("Wire", "Choose a topic and 1–50 issues. Finish or cancel an outstanding booking first.")
        }
        guard orders.active == nil, player.credits >= terms.budget else {
            throw ContentError("Wire", "Finish active orders and keep enough credits for the agreement.")
        }
        var desk = master ?? MasterDesk()
        desk.agreements.append(.init(id: desk.agreements.count + 1, approved: currentTime, terms: terms))
        ledger.cash.wire = try checkedCredits(Int128(ledger.cash.wire) + Int128(terms.budget))
        player.credits -= terms.budget
        master = desk
    }

    mutating func stopMaster() throws {
        guard var desk = master, let grant = desk.active else { throw ContentError("Wire", "No standing agreement.") }
        let refund = grant.unusedCredits
        let balance = try checkedCredits(Int128(player.credits) + Int128(refund))
        ledger.cash.wire = try checkedCredits(Int128(ledger.cash.wire) - Int128(refund))
        player.credits = balance
        desk.agreements[desk.agreements.count - 1].ended = currentTime
        master = desk
    }

    mutating func withdrawEpisode(id: String) throws {
        guard var desk = master, let item = desk.queued, item.id == id else {
            throw ContentError("Wire", "Only a sealed issue may be withdrawn.")
        }
        let refund = desk.agreements[item.agreement - 1].terms.intensity.fee
        let balance = try checkedCredits(Int128(player.credits) + Int128(refund))
        ledger.cash.wire = try checkedCredits(Int128(ledger.cash.wire) - Int128(refund))
        player.credits = balance
        desk.episodes[desk.episodes.count - 1].cancelled = true
        desk.episodes[desk.episodes.count - 1].script = nil
        master = desk
    }
}

extension GameState {
    private func issueID(_ requestID: String) throws -> String {
        guard let world, (1...80).contains(requestID.utf8.count),
              requestID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || [45, 46, 95].contains($0) }) else {
            throw ContentError("Request", "Open the Wire and use an opaque ID of up to 80 letters, digits, dots, dashes or underscores.")
        }
        return String(WireCommission.key(for: "guest/" + requestID, world: world).prefix(24))
    }

    private func selection(from candidates: [OrbitDocument.Story], key: String,
                           strength: WireMandate.Intensity) throws -> OrbitDocument.Story {
        let options = master?.recent(candidates) ?? []
        guard !options.isEmpty, let digest = UInt64(key.prefix(16), radix: 16) else {
            throw ContentError("Issue", "No eligible subject.")
        }
        return options[Int(digest % UInt64(options.count))].scaled(strength)
    }

    private func episode(_ template: OrbitDocument.Story, id: String, fingerprint: String, author: WireEpisode.Author,
                         slot: WorldCalendar.CommercialSlot, grant: WireAgreement) throws -> WireEpisode {
        let script = template.usingSlot(slot.kind)
        guard let theme = script.topic, grant.terms.themes.contains(theme) else {
            throw ContentError("Issue", "The topic is outside the grant.")
        }
        return try WireEpisode(id: id, agreement: grant.id, accepted: currentTime, author: author, theme: theme,
                               edition: slot.index, fingerprint: fingerprint, subject: script.id, script: script,
                               seal: WireEpisode.digest(script, id: id, edition: slot.index))
    }

    /// A guest reservation takes precedence. Local editions are written
    /// only when the slot opens, so revocation stops all future work.
    mutating func scheduledEpisode(in calendar: WorldCalendar, catalog: GameCatalog) throws -> WorldStory? {
        guard let desk = master else { return nil }
        if let item = desk.queued {
            guard item.edition <= calendar.index else { return nil }
            guard item.edition == calendar.index else { throw ContentError("Wire", "Missed an issue.") }
            return try item.definition(catalog)
        }
        guard desk.automatic, let grant = desk.active,
              let slot = calendar.commercialSlot(at: calendar.index),
              desk.eligible(slot, after: currentTime), !liveEvents.contains(where: { $0.scope == .system }) else { return nil }
        let templates = catalog.episodeTemplates.filter { $0.topic.map(grant.terms.themes.contains) == true }
        let key = String(WireCommission.key(for: "series/\(grant.id)/\(slot.index)", world: calendar).prefix(24))
        let story = try selection(from: templates, key: key, strength: grant.terms.intensity)
        let item = try episode(story, id: key, fingerprint: key, author: .wire, slot: slot, grant: grant)
        let definition = try item.definition(catalog)
        master?.reserve(item)
        return definition
    }

    mutating func recordEpisode(in calendar: WorldCalendar) {
        guard let last = master?.episodes.indices.last else { return }
        if let event = calendar.history.first, event.announcedAt == currentTime,
           let next = master?.queued, event.source == next.source {
            master?.episodes[last].published = currentTime
            master?.episodes[last].headline = event.headline
        }
        // History is newest first and contains at most 24 issues. Retire a
        // script only once its last public reference has fallen out.
        let sources = Set(calendar.history.compactMap(\.source))
        for index in (0...last).reversed() {
            guard let entry = master?.episodes[index] else { break }
            if entry.cancelled || entry.pending { continue }
            if entry.script == nil { break }
            if !sources.contains(entry.source) { master?.episodes[index].script = nil }
        }
    }

    public func prepareGuestIssue(requestID: String, theme: WireMandate.Theme, pack: Data?,
                                  catalog: GameCatalog) throws -> GuestIssuePlan {
        let id = try issueID(requestID)
        let fingerprint = ContentPin.digest(Data((theme.rawValue + "/").utf8) + (pack ?? Data()))
        guard let world, let desk = master else { throw ContentError("Wire", "No guest agreement.") }
        if let old = desk.episodes.first(where: { $0.id == id }) {
            guard old.fingerprint == fingerprint else { throw ContentError("Request", "Different terms for this ID.") }
            return .init(issue: old, epoch: world.epoch, seed: world.seed)
        }
        guard let grant = desk.active, grant.terms.editor != .local, grant.terms.themes.contains(theme),
              desk.queued == nil, pendingCommission == nil else {
            throw ContentError("Wire", "Guest work is closed, outside the agreement or already booked.")
        }
        let story: OrbitDocument.Story
        if let pack {
            let document = try ContentPin(pack).document
            guard document.stories.count == 1, let draft = document.stories.first,
                  document.requires == nil, document.assets == nil, document.filingCount == 0,
                  document.campaigns == nil, document.industryCharter == nil, !document.namespace.hasPrefix("orbit.")
            else { throw ContentError("Issue", "Supply one temporary story without attachments, dependencies or filings.") }
            _ = try document.compile(in: catalog)
            try draft.checkEpisode(theme: theme, strength: grant.terms.intensity)
            guard !desk.episodes.lazy.filter({ !$0.cancelled }).suffix(3).contains(where: {
                $0.subject == draft.id || $0.headline?.lowercased() == draft.headline.lowercased()
            }) else { throw ContentError("Issue", "This story ran recently. Pick a fresh subject.") }
            story = draft
        } else {
            story = try selection(from: catalog.episodeTemplates.filter { $0.topic == theme },
                                  key: id, strength: grant.terms.intensity)
        }
        let limit = currentTime.addingDays(100 * 365)
        for slot in world.availableSlots(through: limit) where desk.eligible(slot, after: currentTime) &&
            slot.date.addingDays(story.leadDays) <= limit {
            try Task.checkCancellation()
            let entry = try episode(story, id: id, fingerprint: fingerprint, author: .guest, slot: slot, grant: grant)
            if try canPublishEpisode(entry, on: slot.date, catalog: catalog) {
                return .init(issue: entry, epoch: world.epoch, seed: world.seed)
            }
        }
        throw ContentError("Issue", "No eligible edition passed the market rehearsal.")
    }

    @discardableResult
    public mutating func acceptGuestIssue(_ plan: GuestIssuePlan, catalog: GameCatalog) throws -> WireEpisode {
        var entry = plan.issue
        guard let world, plan.seed == world.seed, plan.epoch == world.epoch else {
            throw ContentError("Wire", "The active universe changed.")
        }
        if let old = master?.episodes.first(where: { $0.id == entry.id }) {
            guard entry.fingerprint == old.fingerprint else { throw ContentError("Request", "Different terms for this ID.") }
            return old
        }
        guard let desk = master, let grant = desk.active, grant.terms.editor != .local,
              grant.id == entry.agreement, grant.terms.themes.contains(entry.theme), entry.accepted <= currentTime,
              pendingCommission == nil, desk.queued == nil, let slot = world.commercialSlot(at: entry.edition),
              slot.index >= world.index, slot.date > currentTime, desk.eligible(slot, after: currentTime),
              let story = entry.script else { throw ContentError("Wire", "The approval or calendar changed.") }
        _ = try entry.definition(catalog)
        try story.checkEpisode(theme: entry.theme, strength: grant.terms.intensity)
        entry.accepted = currentTime
        master?.reserve(entry)
        return entry
    }
}

extension GameState {
    func checkMaster(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The standing Wire agreement does not match its receipts.")
        guard let desk = master else {
            guard ledger.cash.wire == 0 else { throw invalid }
            return
        }
        guard let world, captain != nil, !desk.agreements.isEmpty,
              Set(desk.episodes.map(\.id)).count == desk.episodes.count,
              desk.queued == nil || pendingCommission == nil else { throw invalid }
        var charged = 0
        var index = 0
        var previous = world.epoch
        var lastPublication = GameTime.zero
        for (i, grant) in desk.agreements.enumerated() {
            let end = grant.ended ?? currentTime
            guard grant.id == i + 1, grant.terms.valid, (0...grant.terms.count).contains(grant.accepted),
                  grant.approved >= previous, end >= grant.approved, end <= currentTime,
                  grant.ended != nil || (grant.accepted < grant.terms.count && grant.id == desk.agreements.count)
            else { throw invalid }
            charged += grant.unusedCredits
            previous = grant.approved
            for _ in 0..<grant.accepted {
                guard index < desk.episodes.count else { throw invalid }
                let issue = desk.episodes[index]
                index += 1
                guard issue.agreement == grant.id, grant.terms.themes.contains(issue.theme),
                      issue.accepted >= previous, issue.accepted <= end, issue.id.count == 24,
                      !issue.pending || index == desk.episodes.count,
                      let slot = world.commercialSlot(at: issue.edition), slot.date >= issue.accepted,
                      slot.date >= max(grant.approved, lastPublication).addingDays(365 * grant.terms.pace.rawValue),
                      issue.author == .guest
                        ? (grant.terms.editor != .local && slot.date > issue.accepted && slot.date <= issue.accepted.addingDays(36_500))
                        : (grant.terms.editor != .guests && slot.date == issue.accepted && issue.published != nil)
                else { throw invalid }
                previous = issue.accepted
                let tracked = world.history.first { $0.source == issue.source }
                guard (issue.script != nil) == (issue.pending || tracked != nil) else { throw invalid }
                if let script = issue.script {
                    _ = try issue.definition(catalog)
                    try script.checkEpisode(theme: issue.theme, strength: grant.terms.intensity)
                    guard script.slot == slot.kind, script.id == issue.subject,
                          issue.seal == (try WireEpisode.digest(script, id: issue.id, edition: slot.index))
                    else { throw invalid }
                }
                if let publication = issue.published {
                    guard !issue.cancelled, publication == slot.date, issue.edition < world.index,
                          publication <= currentTime, issue.headline != nil,
                          tracked.map({ $0.announcedAt == publication && $0.headline == issue.headline }) ?? true
                    else { throw invalid }
                    lastPublication = publication
                } else {
                    guard issue.headline == nil, tracked == nil,
                          issue.cancelled || (issue.edition >= world.index && slot.date > currentTime) else { throw invalid }
                }
                if !issue.cancelled { charged += grant.terms.intensity.fee }
            }
            previous = end
        }
        guard index == desk.episodes.count, charged == ledger.cash.wire else { throw invalid }
    }
}
