import Foundation

/// These keys are independent of the text, artwork and quantity on a posting.
/// Registration, returning home and the player-sent postcard are explicit
/// actions. Other messages are defined by the scenario's milestone rules.
public struct CaptainMoment: GameIdentifier, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }

    public static let licensed: Self = "licensed"
    public static let homecoming: Self = "homecoming"
    public static let postcard: Self = "postcard"
}

public struct CaptainCommission: GameIdentifier, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }
}

/// A recurring correspondent. Content supplies the name, role and portrait.
/// The same ID always names the same person, across origins and saves.
public struct ContactID: GameIdentifier, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }
}

/// Eligibility only depends on persistent facts, never the current board,
/// the last few voyage receipts or whether a message has been read.
public indirect enum StoryCondition: Codable, Equatable, Sendable {
    case origin(CaptainOrigin)
    case visited(StationID)
    case deliveries(Int, at: StationID?)
    case delivered(FreightLaneID)
    case repaired(FreightLaneID)
    case received(CaptainMoment)
    case completed(CaptainCommission)
    /// Built-in Wire stories since the license: the first story of each of
    /// these kinds, optionally only those that affected the port. Pack and
    /// commissioned editions never count. See `CareerMemory`.
    case witnessed([WorldEventKind], at: StationID?)
    /// Lifetime signed deliveries across every port and customer.
    case jobs(Int)
    /// Registered a hull of at least this tier, new or used.
    case acquired(ShipTier)
    /// Wire editions published. The Wire opens after the license.
    case seasons(Int)
    /// At least this many Wire editions after a message arrived.
    case after(CaptainMoment, seasons: Int)
    /// Docked at a port, or the license home when nil, during or after a
    /// Wire edition.
    case called(StationID?, season: Int)
    case all([StoryCondition])
    case any([StoryCondition])

    func met(by captain: CaptainRecord, in registry: MerchantRegistry) -> Bool {
        switch self {
        case .origin(let origin): captain.license.origin == origin
        case .visited(let port): captain.visits[port] != nil
        case .deliveries(let count, let port):
            port.map { captain.jobs(at: $0) >= count } ?? captain.deliveries.values.contains { $0 >= count }
        case .delivered(let lane): captain.work[lane] != nil
        case .repaired(let lane): captain.work[lane]?.repaired == true
        case .received(let id): captain.received(id)
        case .completed(let id): registry.commission(id).map { captain.completed(id) == $0.limit } ?? false
        case .witnessed(let kinds, let port): captain.memory.recalled(kinds, at: port) != nil
        case .jobs(let count): captain.lifetimeJobs >= count
        case .acquired(let tier): captain.memory.acquired(tier) != nil
        case .seasons(let count): captain.memory.seasons >= count
        case .after(let id, let count):
            captain.log.first { $0.id == id }.map { captain.memory.seasons - ($0.season ?? 0) >= count } ?? false
        case .called(let port, let season): (captain.memory.calls[port ?? captain.license.home] ?? -1) >= season
        case .all(let tests): tests.allSatisfy { $0.met(by: captain, in: registry) }
        case .any(let tests): tests.contains { $0.met(by: captain, in: registry) }
        }
    }

    /// The first news or ship clause, depth first. A letter quotes the
    /// remembered story or hull that this clause refers to.
    var recalledNews: (kinds: [WorldEventKind], port: StationID?)? {
        switch self {
        case .witnessed(let kinds, let port): (kinds, port)
        case .all(let tests), .any(let tests): tests.lazy.compactMap(\.recalledNews).first
        default: nil
        }
    }

    var recalledTier: ShipTier? {
        switch self {
        case .acquired(let tier): tier
        case .all(let tests), .any(let tests): tests.lazy.compactMap(\.recalledTier).first
        default: nil
        }
    }
}

/// An alternative message, chosen once when the letter arrives. The first
/// alternative whose condition holds at that moment is kept for good, by
/// its ID, so reordering or adding variants never rewrites a letter.
public struct StoryVariant: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let condition: StoryCondition
    public let contact: ContactID?
    public let message: CaptainMessage

    package init(_ id: String, when condition: StoryCondition, contact: ContactID? = nil, message: CaptainMessage) {
        self.id = id
        self.condition = condition
        self.contact = contact
        self.message = message
    }
}

public struct CaptainMessage: Codable, Equatable, Sendable {
    public let from: String
    public let subject: String
    public let text: String

    package init(_ from: String, _ subject: String, _ text: String) {
        self.from = from
        self.subject = subject
        self.text = text
    }
}

public struct StoryMilestone: Codable, Equatable, Sendable, Identifiable {
    public let id: CaptainMoment
    public let condition: StoryCondition
    public let message: CaptainMessage
    public let authorityAt: StationID?
    /// Absent for port authorities and other unnamed senders.
    public let contact: ContactID?
    private let alternatives: [StoryVariant]?
    public var variants: [StoryVariant] { alternatives ?? [] }

    package init(_ id: CaptainMoment, when condition: StoryCondition, authorityAt: StationID? = nil,
                 contact: ContactID? = nil, variants: [StoryVariant] = [], message: CaptainMessage) {
        self.id = id
        self.condition = condition
        self.authorityAt = authorityAt
        self.contact = contact
        alternatives = variants.isEmpty ? nil : variants
        self.message = message
    }

    /// An ID the current content no longer has falls back to the original
    /// message rather than inventing a different letter.
    public func variant(_ id: String?) -> StoryVariant? {
        id.flatMap { id in variants.first { $0.id == id } }
    }

    public func message(variant id: String?) -> CaptainMessage { variant(id)?.message ?? message }
    public func contact(variant id: String?) -> ContactID? { variant(id).map { $0.contact ?? contact } ?? contact }

    /// The clause whose story or hull a delivered letter quotes.
    func recalling(variant id: String?) -> (news: (kinds: [WorldEventKind], port: StationID?)?, tier: ShipTier?) {
        let chosen = variant(id)?.condition
        return (chosen?.recalledNews ?? condition.recalledNews, chosen?.recalledTier ?? condition.recalledTier)
    }
}

/// All variants of the same private job spend one shared allocation.
public struct CommissionDefinition: Codable, Equatable, Sendable, Identifiable {
    public let id: CaptainCommission
    public let sender: String
    public let unlockedBy: CaptainMoment
    public let limit: Int
    public let lanes: [FreightLane]

    package init(_ id: CaptainCommission, sender: String, unlockedBy: CaptainMoment, limit: Int = 1,
                 lanes: [FreightLane]) {
        self.id = id
        self.sender = sender
        self.unlockedBy = unlockedBy
        self.limit = limit
        self.lanes = lanes
    }

    public func available(to captain: CaptainRecord) -> Bool {
        captain.received(unlockedBy) && captain.completed(id) < limit
    }
}

public struct MerchantRegistry: Codable, Equatable, Sendable {
    public let homes: [StationID]
    public let earth: StationID
    public let ceres: StationID
    public let venus: StationID
    public let mail: CommodityID
    public let postcardPrompt: CaptainMoment
    public let milestones: [StoryMilestone]
    public let commissions: [CommissionDefinition]
    /// Kite, Meridian, Caldera and Pelagic standing. See `BuilderStanding`.
    public let builders: [BuilderRelationship]

    package init(homes: [StationID], earth: StationID, ceres: StationID, venus: StationID,
                 mail: CommodityID, postcardPrompt: CaptainMoment, milestones: [StoryMilestone],
                 commissions: [CommissionDefinition], builders: [BuilderRelationship] = []) {
        self.homes = homes
        self.earth = earth
        self.ceres = ceres
        self.venus = venus
        self.mail = mail
        self.postcardPrompt = postcardPrompt
        self.milestones = milestones
        self.commissions = commissions
        self.builders = builders
    }

    public func milestone(_ id: CaptainMoment) -> StoryMilestone? { milestones.first { $0.id == id } }
    public func commission(_ id: CaptainCommission) -> CommissionDefinition? { commissions.first { $0.id == id } }

    /// Requiring prerequisites earlier in the list also rules out cycles and
    /// gives simultaneous messages a stable, authored order.
    func validate(in catalog: GameCatalog, lanes: Set<FreightLaneID>) throws {
        let invalid = CommandRejection(.invalidState, "Check customer IDs, prerequisites and commission limits.")
        guard Set(commissions.map(\.id)).count == commissions.count,
              commissions.allSatisfy({ !$0.id.rawValue.isEmpty && !$0.id.rawValue.contains(":") &&
                  $0.limit > 0 && !$0.lanes.isEmpty && !$0.sender.isEmpty }) else { throw invalid }
        var known: Set<CaptainMoment> = [.licensed, .homecoming, .postcard]
        func valid(_ condition: StoryCondition) -> Bool {
            switch condition {
            case .origin: true
            case .visited(let port): catalog.stations[port] != nil
            case .deliveries(let count, let port): count > 0 && (port.map { catalog.stations[$0] != nil } ?? true)
            case .delivered(let lane):
                if let job = commissions.first(where: { $0.lanes.contains { $0.id == lane } }) {
                    known.contains(job.unlockedBy)
                } else {
                    lanes.contains(lane)
                }
            case .repaired(let lane):
                catalog.stories.contains { $0.orders.contains { $0.id == lane && $0.repairDays > 0 } }
            case .received(let id), .after(let id, _): known.contains(id)
            case .completed(let id): commission(id).map { known.contains($0.unlockedBy) } ?? false
            case .witnessed(let kinds, let port): !kinds.isEmpty && (port.map { catalog.stations[$0] != nil } ?? true)
            case .jobs(let count), .seasons(let count): count > 0
            case .acquired: true
            case .called(let port, let season): season >= 0 && (port.map { catalog.stations[$0] != nil } ?? true)
            case .all(let tests), .any(let tests): !tests.isEmpty && tests.allSatisfy(valid)
            }
        }
        for beat in milestones {
            guard !beat.id.rawValue.isEmpty, valid(beat.condition),
                  beat.variants.allSatisfy({ valid($0.condition) && $0.contact?.rawValue.isEmpty != true &&
                      !$0.id.isEmpty && !$0.message.from.isEmpty }),
                  Set(beat.variants.map(\.id)).count == beat.variants.count,
                  beat.contact?.rawValue.isEmpty != true,
                  beat.authorityAt.map({ catalog.stations[$0] != nil }) ?? true,
                  known.insert(beat.id).inserted else {
                throw CommandRejection(.invalidState, "Invalid or duplicate story milestone \(beat.id.rawValue).")
            }
        }
        guard milestone(postcardPrompt) != nil, commissions.allSatisfy({ known.contains($0.unlockedBy) }) else {
            throw invalid
        }
        try validateBuilders(in: catalog)
    }
}
