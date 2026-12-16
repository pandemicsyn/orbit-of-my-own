import Foundation

/// The only representation sent to an agent or shown in the library.
/// Avoid disclosing even the internal program identifier until publication.
public struct CommissionReceipt: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case queued, announced, cancelled }
    public let id: String
    public let withinGameYears: Int
    public let acceptedAt: GameTime
    public internal(set) var status: Status
}

struct WireCommission: Codable, Equatable, Sendable {
    static let namespace = "orbit.director"
    let requestID: String
    var receipt: CommissionReceipt
    let edition: Int
    let date: GameTime
    let story: OrbitDocument.Story
    private let checksum: String

    init(requestID: String, receipt: CommissionReceipt, edition: Int, date: GameTime,
         story: OrbitDocument.Story) throws {
        self.requestID = requestID
        self.receipt = receipt
        self.edition = edition
        self.date = date
        self.story = story
        checksum = try Self.digest(story, edition: edition)
    }

    private static func digest(_ story: OrbitDocument.Story, edition: Int) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try ContentPin.digest(Data("\(edition)/".utf8) + encoder.encode(story))
    }

    static func key(for requestID: String, world: WorldCalendar) -> String {
        ContentPin.digest(Data("\(world.seed)/\(world.epoch.elapsedSeconds)/\(requestID)".utf8))
    }

    var source: StoryReference {
        StoryReference(namespace: Self.namespace, revision: 1, story: receipt.id)
    }

    func definition(in catalog: GameCatalog) throws -> WorldStory {
        try story.compile(in: catalog, field: "Commission", reference: source)
    }

    /// Each slot belongs to the commercial system desk, away from the
    /// introduction, storm forecasts and other system reports.
    func validate(in state: GameState, catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The private Wire schedule is inconsistent.")
        let accepted = receipt.acceptedAt
        guard let world = state.world, (1...100).contains(receipt.withinGameYears),
              !requestID.isEmpty, requestID.utf8.count <= 80,
              receipt.id == Self.key(for: requestID, world: world).prefix(16),
              checksum == (try Self.digest(story, edition: edition)),
              (6..<1_000_000_000_000).contains(edition), edition % 8 == 6,
              accepted >= world.epoch, accepted <= state.currentTime, date > accepted,
              world.commercialSlot(at: edition)?.date == date, world.commercialSlot(at: edition)?.kind == story.slot,
              let program = story.supplyProgram, story.scope == .system else { throw invalid }
        let definition = try definition(in: catalog)
        guard date.addingDays(definition.lead) <= accepted.addingDays(receipt.withinGameYears * 365),
              definition.impacts.contains(where: { $0.delay == 0 }) else { throw invalid }
        let record = state.supplyDecisions.first { $0.source == source }
        switch receipt.status {
        case .queued:
            guard edition >= world.index, date > state.currentTime,
                  !state.supplyDecisions.contains(where: { $0.id == program }), record == nil else { throw invalid }
        case .announced:
            guard edition < world.index, date <= state.currentTime, record?.announcedAt == date,
                  record?.id == program else { throw invalid }
        case .cancelled:
            guard record == nil else { throw invalid }
        }
    }
}

/// The preflight runs on a snapshot. Only the single validated reservation
/// crosses back to the live simulation, never a speculative state or payment.
public struct CommissionPlan: Sendable {
    let entry: WireCommission
    let epoch: GameTime
    let seed: UInt64
    public var receipt: CommissionReceipt { entry.receipt }
}

extension GameCatalog {
    package mutating func loadCommissionDesk(_ data: Data) throws {
        let document = try ContentPin(data).document
        let stories = try document.compile(in: self)
        guard document.namespace == WireCommission.namespace, document.revision == 1,
              stories.allSatisfy({ $0.scope == .system && $0.supplyProgram != nil &&
                  $0.impacts.contains(where: { $0.delay == 0 }) }) else {
            throw ContentError("Commission desk", "Every scenario needs a funded supply program and an initial impact.")
        }
        surpriseTemplates = document.stories
    }
}

extension GameState {
    func definition(for source: StoryReference, catalog: GameCatalog) throws -> WorldStory {
        if source.namespace == "orbit.series" {
            guard let issue = master?.episodes.last(where: { $0.source == source && $0.published != nil }) else {
                throw ContentError("Wire", "Missing issue.")
            }
            return try issue.definition(catalog)
        }
        if source.namespace == WireCommission.namespace {
            guard let item = commissions?.first(where: { $0.source == source && $0.receipt.status == .announced }) else {
                throw ContentError("Wire", "Missing commissioned edition.")
            }
            return try item.definition(in: catalog)
        }
        return try catalog.definition(for: source)
    }

    var pendingCommission: WireCommission? { commissions?.first { $0.receipt.status == .queued } }

    func checkCommissions(catalog: GameCatalog) throws {
        guard let orders = commissions else { return }
        guard orders.count <= 64, orders.filter({ $0.receipt.status == .queued }).count <= 1,
              Set(orders.map(\.requestID)).count == orders.count,
              Set(orders.map(\.receipt.id)).count == orders.count else {
            throw CommandRejection(.invalidState, "Duplicate Wire commissions.")
        }
        for order in orders { try order.validate(in: self, catalog: catalog) }
    }
}

public extension GameState {
    var commissionReceipts: [CommissionReceipt] { commissions?.map(\.receipt) ?? [] }

    func commissionReceipt(requestID: String, years: Int) throws -> CommissionReceipt? {
        guard let existing = commissions?.first(where: { $0.requestID == requestID }) else { return nil }
        guard existing.receipt.withinGameYears == years else {
            throw ContentError("requestId", "This request has different terms. Use a new ID.")
        }
        return existing.receipt
    }

    func prepareSurprise(requestID: String, withinGameYears years: Int, catalog: GameCatalog) throws -> CommissionPlan {
        guard let world, !catalog.stories.isEmpty else {
            throw ContentError("Wire", "Complete the first delivery to open the System Wire.")
        }
        guard (1...100).contains(years) else { throw ContentError("withinGameYears", "Use 1–100 game years.") }
        guard (1...80).contains(requestID.utf8.count),
              requestID.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || [45, 46, 95].contains($0) }) else {
            throw ContentError("requestId", "Use a short stable ID with letters, digits, periods, underscores or hyphens.")
        }
        if let existing = commissions?.first(where: { $0.requestID == requestID }) {
            _ = try commissionReceipt(requestID: requestID, years: years)
            return CommissionPlan(entry: existing, epoch: world.epoch, seed: world.seed)
        }
        guard ongoingMaster == nil, queuedEpisode == nil else {
            throw ContentError("Wire", "Finish the standing agreement before booking a supplier decision.")
        }
        guard pendingCommission == nil, (commissions?.count ?? 0) < 64 else {
            throw ContentError("Wire", "The commission desk is full. Check your receipts in Wire Library.")
        }
        let deadline = currentTime.addingDays(years * 365)
        let options = catalog.surpriseTemplates.filter { template in
            !supplyDecisions.contains { $0.id == template.supplyProgram } &&
                !catalog.stories.contains { $0.supplyProgram == template.supplyProgram }
        }
        let hash = WireCommission.key(for: requestID, world: world)
        let receipt = CommissionReceipt(id: String(hash.prefix(16)), withinGameYears: years,
                                        acceptedAt: currentTime, status: .queued)
        var random = CommissionRandom(value: UInt64(hash.suffix(16), radix: 16) ?? world.seed)
        let choices = options.shuffled(using: &random)
        let slots = world.availableSlots(through: deadline).shuffled(using: &random)
        for template in choices {
            let design = template.variation(using: &random)
            for slot in slots where slot.date.addingDays(design.leadDays) <= deadline &&
                slot.date.addingDays(1_600).elapsedSeconds < Int64.max {
                try Task.checkCancellation()
                let story = design.usingSlot(slot.kind)
                let item = try WireCommission(requestID: requestID, receipt: receipt, edition: slot.index,
                                          date: slot.date, story: story)
                try item.validate(in: self, catalog: catalog)
                if try canFulfill(item, catalog: catalog) {
                    return CommissionPlan(entry: item, epoch: world.epoch, seed: world.seed)
                }
            }
        }
        throw ContentError("Wire", "No eligible system assignment fits this window. Nothing was scheduled.")
    }

    /// Check the current clock and all reservations again. Never write back a
    /// stale snapshot if the captain acted during a long simulation.
    @discardableResult
    mutating func acceptSurprise(_ plan: CommissionPlan, catalog: GameCatalog) throws -> CommissionReceipt {
        var item = plan.entry
        guard plan.seed == world?.seed, plan.epoch == world?.epoch else {
            throw ContentError("Career", "The active universe has changed.")
        }
        if let existing = try commissionReceipt(requestID: item.requestID, years: item.receipt.withinGameYears) {
            return existing
        }
        guard item.receipt.status == .queued, item.receipt.acceptedAt <= currentTime,
              ongoingMaster == nil, queuedEpisode == nil, pendingCommission == nil, (commissions?.count ?? 0) < 64,
              !catalog.stories.contains(where: { $0.supplyProgram == item.story.supplyProgram }) else {
            throw ContentError("Wire", "The schedule has changed. Try again.")
        }
        item.receipt = CommissionReceipt(id: item.receipt.id, withinGameYears: item.receipt.withinGameYears,
                                         acceptedAt: currentTime, status: .queued)
        try item.validate(in: self, catalog: catalog)
        commissions = (commissions ?? []) + [item]
        return item.receipt
    }

    @discardableResult
    mutating func cancelSurprise(receipt id: String) throws -> CommissionReceipt {
        guard var records = commissions, let index = records.firstIndex(where: { $0.receipt.id == id }),
              records[index].receipt.status != .announced else {
            throw ContentError("Receipt", "No unrevealed commission matches that receipt.")
        }
        records[index].receipt.status = .cancelled
        commissions = records
        return records[index].receipt
    }
}

private struct CommissionRandom: RandomNumberGenerator {
    var value: UInt64
    mutating func next() -> UInt64 {
        value &+= 0x9E3779B97F4A7C15
        var z = value
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

extension OrbitDocument.Story {
    fileprivate func variation(using random: inout CommissionRandom) -> Self {
        let scale = Int.random(in: 80...125, using: &random)
        let lead = Int.random(in: 70...170, using: &random)
        let duration = Int.random(in: 380...560, using: &random)
        let recovery = Int.random(in: 90...170, using: &random)
        let freight = impacts.map {
            OrbitDocument.Impact(station: $0.station, commodity: $0.commodity,
                                 supplyMilliPerDay: $0.supplyMilliPerDay,
                                 demandMilliPerDay: ($0.demandMilliPerDay ?? 0) * scale / 100,
                                 batchUnits: $0.batchUnits, delayDays: ($0.delayDays ?? 0) * scale / 100)
        }
        return .init(id: id, slot: slot, scope: scope, headline: headline, report: report, update: update,
                     resolution: resolution, leadDays: lead, durationDays: duration, recoveryDays: recovery,
                     impacts: freight, artwork: nil, supplyProgram: supplyProgram)
    }

    func usingSlot(_ kind: WorldEventKind) -> Self {
        .init(id: id, slot: kind, scope: scope, headline: headline, report: report, update: update,
              resolution: resolution, leadDays: leadDays, durationDays: durationDays, recoveryDays: recoveryDays,
              impacts: impacts, artwork: nil, supplyProgram: supplyProgram)
    }
}
