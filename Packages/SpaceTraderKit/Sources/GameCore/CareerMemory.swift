import Foundation

/// A Wire story as the captain first heard it. The copy outlives the
/// bounded Wire archive, so a letter can still name the port and goods
/// years after the edition has rolled off.
public struct RememberedEvent: Codable, Equatable, Sendable {
    public let id: String
    public let kind: WorldEventKind
    public let headline: String
    public let ports: [StationID]
    public let goods: [CommodityID]
    public let announcedAt, startsAt, endsAt: GameTime
    /// When the active phase was due to end at the announcement. Missing
    /// from memories saved before it was recorded.
    public let recoversAt: GameTime?

    init(_ event: WorldEvent) {
        id = event.id
        kind = event.kind
        headline = event.headline
        var ports: [StationID] = []
        var goods: [CommodityID] = []
        for impact in event.impacts {
            if !ports.contains(impact.station) { ports.append(impact.station) }
            if !goods.contains(impact.commodity) { goods.append(impact.commodity) }
        }
        self.ports = ports
        self.goods = goods
        announcedAt = event.announcedAt
        startsAt = event.startsAt
        endsAt = event.endsAt
        recoversAt = event.recoversAt
    }
}

/// The first hull registered in each tier, including the starting ship.
public struct RememberedShip: Codable, Equatable, Sendable {
    public let tier: ShipTier
    public let hull: ShipHullID
}

/// Durable facts for personal letters. Every field only grows: the first
/// story of each kind, the first hull of each tier, the Wire edition count
/// and the latest edition in which the captain docked at each port. None of
/// it is read by pricing, orders or the board.
public struct CareerMemory: Codable, Equatable, Sendable {
    /// Wire editions published since the license.
    public internal(set) var seasons = 0
    /// In announcement order, at most one per kind.
    public internal(set) var events: [RememberedEvent] = []
    /// In registration order, at most one per tier.
    public internal(set) var ships: [RememberedShip] = []
    /// The latest edition in which the captain arrived at each port.
    public internal(set) var calls: [StationID: Int] = [:]

    public func recalled(_ kinds: [WorldEventKind], at port: StationID? = nil) -> RememberedEvent? {
        events.first { kinds.contains($0.kind) && (port.map($0.ports.contains) ?? true) }
    }

    public func acquired(_ tier: ShipTier) -> RememberedShip? {
        ships.first { $0.tier.rank >= tier.rank }
    }

    /// Only built-in stories have the facts a personal letter can vouch for.
    mutating func remember(_ event: WorldEvent) {
        guard event.source == nil, event.supplyProgram == nil,
              !events.contains(where: { $0.kind == event.kind }) else { return }
        events.append(RememberedEvent(event))
    }

    mutating func remember(_ hull: ShipHullDefinition) {
        guard !ships.contains(where: { $0.tier == hull.tier }) else { return }
        ships.append(RememberedShip(tier: hull.tier, hull: hull.id))
    }

    func valid(for captain: CaptainRecord, at time: GameTime) -> Bool {
        seasons >= 0 &&
            Set(events.map(\.kind)).count == events.count &&
            zip(events, events.dropFirst()).allSatisfy { $0.announcedAt <= $1.announcedAt } &&
            events.allSatisfy { $0.announcedAt >= captain.issued && $0.announcedAt <= time && !$0.ports.isEmpty } &&
            Set(ships.map(\.tier)).count == ships.count &&
            calls.allSatisfy { captain.visits[$0.key] != nil && (0...seasons).contains($0.value) } &&
            captain.log.allSatisfy { ($0.season ?? 0) <= seasons && $0.variant?.isEmpty != true }
    }
}

extension ShipTier {
    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// A delivered letter, with whatever it quotes from the captain's memory.
public struct Recollection: Equatable, Sendable {
    public let event: RememberedEvent?
    public let ship: RememberedShip?
}

public extension CaptainRecord {
    /// The story or hull a received letter is about. The first remembered
    /// item never changes, so neither does the letter.
    func recollection(of moment: CaptainMoment, in registry: MerchantRegistry) -> Recollection? {
        guard let beat = registry.milestone(moment), let entry = log.first(where: { $0.id == moment }) else { return nil }
        let clause = beat.recalling(variant: entry.variant)
        return Recollection(event: clause.news.flatMap { memory.recalled($0.kinds, at: $0.port) },
                            ship: clause.tier.flatMap { memory.acquired($0) })
    }

    /// The correspondent for a received letter, honoring its variant.
    func contact(of moment: CaptainMoment, in registry: MerchantRegistry) -> ContactID? {
        guard let beat = registry.milestone(moment) else { return nil }
        return beat.contact(variant: log.first { $0.id == moment }?.variant)
    }
}

extension GameState {
    /// Called once per Wire edition, after it is issued and archived.
    mutating func rememberEdition(_ calendar: WorldCalendar, catalog: GameCatalog) {
        guard let registry = catalog.registry, captain != nil else { return }
        let issued = calendar.history.first.flatMap { $0.announcedAt == currentTime ? $0 : nil }
        captain?.noteEdition(calendar.index, story: issued, at: currentTime, registry: registry)
    }

    mutating func rememberShip(_ id: ShipHullID, catalog: GameCatalog) {
        guard let registry = catalog.registry, let hull = catalog.hulls[id] else { return }
        captain?.noteShip(hull, at: currentTime, registry: registry)
    }

    /// Careers from before correspondence start with what is still on
    /// record: their collection, Wire stories that have yet to begin and the
    /// current edition. A story already under way is history, not news.
    /// Ports visited earlier count from edition zero, so a later visit is
    /// the only return a letter can recognize.
    mutating func rememberLegacyCareer(catalog: GameCatalog) {
        guard var record = captain, !record.hasMemory else { return }
        var memory = CareerMemory()
        memory.seasons = world?.index ?? 0
        let live = (world?.history ?? []).filter { $0.startsAt > currentTime && $0.announcedAt >= record.issued }
        for event in live.sorted(by: { ($0.announcedAt, $0.id) < ($1.announcedAt, $1.id) }) { memory.remember(event) }
        let held = collectedModels(in: catalog).compactMap { catalog.hulls[$0] }
        for hull in held.sorted(by: { ($0.tier.rank, $0.price, $0.id.rawValue) < ($1.tier.rank, $1.price, $1.id.rawValue) }) {
            memory.remember(hull)
        }
        for port in record.visits.keys { memory.calls[port] = 0 }
        record.adopt(memory)
        captain = record
    }
}
