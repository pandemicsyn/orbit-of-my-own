import Foundation

/// A finite graph. A pack can choose the next letter and an approved
/// industrial transition. It has no command for crediting or moving a ship.
public struct Campaign: Codable, Equatable, Identifiable, Sendable {
    public let id, title: String
    public let artwork: String?
    public let when: Trigger?
    public let contacts: [Contact]
    public let steps: [Step]

    public struct Trigger: Codable, Equatable, Sendable {
        public let deliveries: Int?
        public let origin: CaptainOrigin?
        public let deliveredLane: String?
        public let award: Award?
        public let ending: Ending?
        /// Lifetime paid trips: jobs, public cabins, spot sales and Belt shifts.
        public let paidTrips: Int?
        /// A model the captain has registered, including after a trade-in.
        public let collected: String?
        public let commission: Commission?
        public let personal: Personal?

        /// Built-in personal stories that a third-party pack may follow up.
        public static let personalNamespace = "orbit.lives"
        public static let personalRevision = 1
        public static let personalStories: Set<String> = ["family", "watch", "belt"]

        /// Conditions about this captain's private career. They never decide
        /// a public industrial change, so the economy can't reveal them.
        public var isPrivate: Bool { paidTrips != nil || collected != nil || commission != nil || personal != nil }

        public struct Award: Codable, Equatable, Sendable {
            public let program: String
            public let reason: SupplyAward.Reason
        }

        public struct Ending: Codable, Equatable, Sendable {
            public let campaign, result: String
        }

        /// A registered private commission. Without `deliveries`, the
        /// customer has offered the work. Otherwise count completed runs.
        public struct Commission: Codable, Equatable, Sendable {
            public let id: String
            public let deliveries: Int?
        }

        /// A named ending of one of the built-in personal stories.
        public struct Personal: Codable, Equatable, Sendable {
            public let story, result: String
        }
    }

    public struct Contact: Codable, Equatable, Identifiable, Sendable {
        public let id, name, role: String
    }

    public struct Step: Codable, Equatable, Identifiable, Sendable {
        public let id, sender, message: String
        public let delayDays: Int?
        public let days: Int
        public let industry: IndustryChange?
        public let jobs: [Job]
        public let declined, missed: Outcome
        var outcomes: [Outcome] { jobs.map(\.delivered) + [declined, missed] }
    }

    public struct Job: Codable, Equatable, Identifiable, Sendable {
        public let id, name, sender, origin, destination, commodity: String
        public let quantity, payment: Int
        public let bonus: Int?
        public let delivered: Outcome
    }

    public struct Outcome: Codable, Equatable, Sendable {
        public let message: String
        public let next, ending: String?
        public let industry: IndustryChange?
    }

    public func contact(_ id: String) -> Contact? { contacts.first { $0.id == id } }
    public func step(_ id: String) -> Step? { steps.first { $0.id == id } }

    public var endings: Set<String> { Set(steps.flatMap(\.outcomes).compactMap(\.ending)) }

    var changesIndustry: Bool { !affectedSites.isEmpty }

    public var affectedSites: [String] {
        Set(steps.flatMap { [$0.industry] + $0.outcomes.map(\.industry) }.compactMap { $0?.site }).sorted()
    }
}

extension StoryReference {
    // Pack IDs cannot contain "/" or "_". Identity survives a new edition,
    // while signed work and history resolve only against the pinned revision.
    var campaignKey: String { "\(namespace)/\(story)" }
    func laneID(step: String, job: String) -> FreightLaneID {
        FreightLaneID(rawValue: "campaign.\(namespace)_\(story)_\(revision)_\(step)_\(job)")
    }
}

extension Campaign.Job {
    func lane(source: StoryReference, step: Campaign.Step) -> FreightLane {
        let bonus = bonus ?? 0
        return FreightLane(name, id: source.laneID(step: step.id, job: id), from: .init(rawValue: origin),
                           to: .init(rawValue: destination), cargo: .init(rawValue: commodity),
                           quantity: quantity, payment: payment, days: step.days,
                           earlyDays: step.days * 3 / 4, earlyBonus: bonus / 2,
                           priorityDays: step.days / 2, priorityBonus: bonus)
    }
}

extension Campaign.Step {
    func offers(source: StoryReference, at date: GameTime) -> [FreightOffer] {
        jobs.compactMap {
            FreightOffer(lane: $0.lane(source: source, step: self), time: date,
                         eventID: "campaign.\(source.campaignKey)/\(id)")
        }
    }
}

public extension GameCatalog {
    func campaign(_ reference: StoryReference) -> Campaign? {
        // Only the bundled edition answers for its namespace, whatever a pin claims.
        if reference.isPersonal { return lives?.campaign(reference) }
        return contentPacks.first {
            $0.id == reference.namespace && $0.revision == reference.revision
        }?.campaigns.first { $0.id == reference.story }
    }

    /// The built-in personal story a third-party pack may follow up. It is
    /// resolved only through its stable reference, never a pack lookup.
    func personalStory(_ story: String) -> Campaign? {
        guard Campaign.Trigger.personalStories.contains(story) else { return nil }
        return campaign(StoryReference(namespace: Campaign.Trigger.personalNamespace,
                                       revision: Campaign.Trigger.personalRevision, story: story))
    }
}

extension GameCatalog {
    func campaignLane(_ id: FreightLaneID) -> FreightLane? {
        guard id.rawValue.hasPrefix("campaign.") else { return nil }
        let parts = id.rawValue.dropFirst("campaign.".count).split(separator: "_")
        guard parts.count == 5, let edition = Int(parts[2]) else { return nil }
        let ref = StoryReference(namespace: String(parts[0]), revision: edition, story: String(parts[1]))
        guard let step = campaign(ref)?.step(String(parts[3])),
              let job = step.jobs.first(where: { $0.id == parts[4] }) else { return nil }
        let lane = job.lane(source: ref, step: step)
        return lane.id == id ? lane : nil
    }
}
