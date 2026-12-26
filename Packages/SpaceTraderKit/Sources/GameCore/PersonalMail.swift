import Foundation

/// One letter of the built-in personal correspondence, named by its place in
/// the canonical campaign history. It carries no text, choice or outcome of
/// its own: the run and visit it names already hold everything shown.
public struct PersonalMailItem: Hashable, Sendable {
    public enum Part: Hashable, Sendable {
        /// The letter that opened the visit and asks for an answer.
        case request
        /// The reply that settled it: a delivery or a missed deadline.
        case reply
    }

    /// The run's campaign key, as in `CampaignRun.id`.
    public let run: String
    /// The visit's position in `CampaignRun.visits`.
    public let visit: Int
    /// The visit's step, as in `CampaignRun.Visit.id`.
    public let step: String
    public let part: Part
}

extension CampaignRun {
    /// Letters in arrival order: each visit's request, then the reply that
    /// settled it. A visit opens only once the one before it is settled, so
    /// new letters only ever append. A decline is the captain's own answer,
    /// given while reading, and never arrives as new mail.
    var letters: [PersonalMailItem] {
        visits.enumerated().flatMap { index, visit -> [PersonalMailItem] in
            let request = PersonalMailItem(run: id, visit: index, step: visit.id, part: .request)
            guard let decision = visit.decision, decision.reason != .declined else { return [request] }
            return [request, PersonalMailItem(run: id, visit: index, step: visit.id, part: .reply)]
        }
    }
}

/// A read receipt for the built-in personal correspondence, kept beside the
/// ordinary letter count. `received` mirrors the campaign history and is
/// derived again at every change and restore; `read` is the only fact the
/// captain adds. Neither moves money or enters the economic checks.
struct PersonalMailReceipt: Codable, Equatable, Sendable {
    /// Letters delivered per personal run, keyed by campaign key.
    var received: [String: Int] = [:]
    /// Letters already seen per run, never above `received`.
    var read: [String: Int] = [:]

    var unread: Int {
        received.reduce(0) { total, run in total + max(0, run.value - read[run.key, default: 0]) }
    }
}

extension CaptainRecord {
    /// Personal letters, requests and replies, still unread.
    public var unreadPersonalLetters: Int { personalMail?.unread ?? 0 }

    /// Absent until the first personal letter, like any earlier save.
    mutating func notePersonalMail(_ received: [String: Int]) {
        var mail = personalMail ?? PersonalMailReceipt()
        mail.received = received
        mail.read = mail.read.reduce(into: [:]) { read, run in
            if let count = received[run.key], min(run.value, count) > 0 { read[run.key] = min(run.value, count) }
        }
        personalMail = mail.received.isEmpty && mail.read.isEmpty ? nil : mail
    }

    mutating func markPersonalMailRead() {
        guard var mail = personalMail else { return }
        mail.read = mail.received
        personalMail = mail
    }
}

extension GameState {
    /// Bring the captain's receipt up to date with the personal history.
    /// Called whenever that history changes and once at every restore, so
    /// play, offline advancement and a reload agree. Never marks a letter
    /// read and never marks a letter already read as new again.
    mutating func notePersonalMail() {
        guard captain != nil else { return }
        var received: [String: Int] = [:]
        for run in personalRuns {
            let count = run.letters.count
            if count > 0 { received[run.id] = count }
        }
        captain?.notePersonalMail(received)
    }
}

public extension GameState {
    /// Personal letters that arrived or settled since the captain last read
    /// the log, oldest first within each run. Take it before sending
    /// `.readCaptainLog` to tag those visits NEW for as long as the log
    /// stays open; reading clears it with the ordinary letters.
    var unreadPersonalMail: [PersonalMailItem] {
        guard let mail = captain?.personalMail else { return [] }
        return personalRuns.flatMap { run in run.letters.dropFirst(mail.read[run.id, default: 0]) }
    }
}

public extension Sequence where Element == PersonalMailItem {
    /// Whether this visit's request or its reply is among these letters.
    func isNew(_ visit: CampaignRun.Visit, in run: CampaignRun) -> Bool {
        contains { $0.run == run.id && $0.step == visit.id }
    }

    /// Whether this exact part of the visit is among these letters.
    func isNew(_ part: PersonalMailItem.Part, of visit: CampaignRun.Visit, in run: CampaignRun) -> Bool {
        contains { $0.run == run.id && $0.step == visit.id && $0.part == part }
    }
}
