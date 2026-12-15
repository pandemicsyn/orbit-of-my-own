import Foundation

/// A game-approved change to trade. Authors choose a program by ID. They
/// cannot set the award price, credit a wallet, or open both branches.
public struct SupplyProgram: Codable, Equatable, Identifiable, Sendable {
    public let id, title, invitation: String
    public let calls: [ResponseOrder]
    public let responseDays: Int
    public let successful, alternate: FreightLane

    package init(id: String, title: String, invitation: String, calls: [ResponseOrder],
                 responseDays: Int, successful: FreightLane, alternate: FreightLane) {
        self.id = id
        self.title = title
        self.invitation = invitation
        self.calls = calls
        self.responseDays = responseDays
        self.successful = successful
        self.alternate = alternate
    }

    func validate() throws {
        guard !id.isEmpty, (1...3).contains(calls.count), (90...1_000).contains(responseDays),
              successful.destination == alternate.destination, successful.origin != alternate.origin,
              calls.allSatisfy({ $0.destination == successful.destination && $0.quantity > 0 &&
                  $0.payment > 0 && $0.bonus >= 0 && $0.repairDays == 0 }) else {
            throw CommandRejection(.invalidState, "Check the supplier terms for \(id).")
        }
    }
}

public struct SupplyAward: Codable, Equatable, Sendable {
    public enum Reason: String, Codable, Sendable { case qualified, declined, expired }
    public let reason: Reason
    public let at: GameTime
    public let journey: JourneyID?
    public let delivery: EventDelivery?
}

/// Keep only the decision and its evidence. The associated report, cargo
/// ledger and active job board may all rotate out independently.
public struct SupplyDecision: Codable, Equatable, Identifiable, Sendable {
    public let program: SupplyProgram
    public let announcement: String
    public let headline: String
    public let announcedAt: GameTime
    public let source: StoryReference?
    public internal(set) var openedAt: GameTime?
    public internal(set) var offer: FreightOffer?
    public internal(set) var award: SupplyAward?

    public var id: String { program.id }
    var fundID: String { "supply." + id }
    public var deadline: GameTime? { openedAt?.addingDays(program.responseDays) }
    public var route: FreightLane? {
        guard let award else { return nil }
        return award.reason == .qualified ? program.successful : program.alternate
    }

    func validate(in state: GameState, catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "A supplier award disagrees with its filing.")
        guard let world = state.world, catalog.supplyPrograms.first(where: { $0.id == id }) == program,
              source != nil,
              announcedAt >= world.epoch, announcedAt <= state.currentTime,
              !announcement.isEmpty, !headline.isEmpty else { throw invalid }
        if let source {
            let story = try state.definition(for: source, catalog: catalog)
            guard story.supplyProgram == id, story.title == headline,
                  announcement == "wire.\(story.kind.rawValue).\(announcedAt.elapsedSeconds)" else { throw invalid }
        }
        if let filing = world.history.first(where: { $0.id == announcement }) {
            guard filing.announcedAt == announcedAt, filing.headline == headline,
                  filing.supplyProgram == id, filing.source == source else { throw invalid }
        }
        guard let openedAt, let deadline else {
            guard offer == nil, award == nil else { throw invalid }
            return
        }
        guard openedAt >= announcedAt, openedAt <= state.currentTime, deadline > openedAt else { throw invalid }
        if let offer {
            guard offer.hasConsistentTerms, offer.postedAt >= openedAt, offer.postedAt <= state.currentTime,
                  offer.eventID == fundID, offer.dueAt <= deadline, offer.premiums.isEmpty,
                  let terms = program.calls.first(where: { $0.id == offer.lane.id }),
                  terms.origin == offer.origin, terms.destination == offer.destination,
                  terms.commodity == offer.commodity, terms.quantity == offer.quantity,
                  offer.lane.priorityBonus == terms.bonus, offer.lane.earlyBonus == terms.bonus / 2,
                  offer.lane.payment >= terms.payment, Int128(offer.lane.payment) * 2 <= Int128(terms.payment) * 3
            else { throw invalid }
        }
        guard let award else {
            guard state.currentTime < deadline else { throw invalid }
            return
        }
        guard award.at >= openedAt, award.at <= min(state.currentTime, deadline) else { throw invalid }
        switch award.reason {
        case .qualified:
            guard let offer, let result = award.delivery, let journey = award.journey,
                  result.id == offer.id, result.deliveredAt == award.at,
                  result.deliveredAt > offer.postedAt, result.deliveredAt <= offer.dueAt,
                  result.amount == offer.payout(at: award.at), result.daysSaved == 0 else { throw invalid }
            if let receipt = state.ledger.voyages.first(where: { $0.id == journey }) {
                guard receipt.manifest.contract == offer, receipt.response == result else { throw invalid }
            }
        case .expired, .declined:
            guard award.journey == nil, award.delivery == nil,
                  (award.reason == .expired ? award.at == deadline : award.at < deadline) else { throw invalid }
        }
    }
}

public extension GameState {
    var supplyDecisions: [SupplyDecision] { supplierHistory ?? [] }
    var needsSupplyReview: Bool {
        !isTravelling && player.currentStation != nil && orders.active == nil &&
            supplyDecisions.contains { $0.openedAt == nil }
    }
    func supplyDecision(for offer: FreightOffer) -> SupplyDecision? {
        supplyDecisions.first { $0.offer?.id == offer.id || $0.route?.id == offer.lane.id }
    }
}

extension GameState {
    var openResponses: [FreightOffer] {
        campaignOffers + liveEvents.flatMap(\.openOrders) + supplyDecisions.compactMap { $0.award == nil ? $0.offer : nil }
    }

    mutating func registerSupplierCall(_ event: WorldEvent, catalog: GameCatalog) {
        guard let id = event.supplyProgram, let program = catalog.supplyPrograms.first(where: { $0.id == id }),
              !supplyDecisions.contains(where: { $0.id == id }) else { return }
        let entry = SupplyDecision(program: program, announcement: event.id, headline: event.headline,
                                   announcedAt: event.announcedAt, source: event.source)
        supplierHistory = [entry] + supplyDecisions
    }

    /// Only an attended berth starts the personal clock. A route order, menu
    /// bar refresh, silent projection or offline jump never acknowledges it.
    mutating func reviewSupply(catalog: GameCatalog) throws {
        guard !isTravelling, player.currentStation != nil, orders.active == nil else {
            throw CommandRejection(.invalidState, "Finish your itinerary before checking the tender.")
        }
        var entries = supplyDecisions
        var changed = false
        for i in entries.indices where entries[i].award == nil && entries[i].offer == nil {
            var entry = entries[i]
            if entry.openedAt == nil { entry.openedAt = currentTime; changed = true }
            guard let deadline = entry.deadline, deadline > currentTime else { throw CommandRejection.arithmetic }
            let days = Int((deadline.elapsedSeconds - currentTime.elapsedSeconds) / CoreLoopCommandHandler.gameDaySeconds)
            for call in entry.program.calls {
                if let offer = call.fund(in: self, catalog: catalog, eventID: entry.fundID, days: days) {
                    entry.offer = offer
                    changed = true
                    break
                }
            }
            entries[i] = entry
        }
        guard changed else { throw CommandRejection(.offerUnavailable, "Neither supplier can dispatch a load yet.") }
        supplierHistory = entries
        refreshSupplyBoard()
    }

    mutating func declineSupply(_ id: String) throws {
        var entries = supplyDecisions
        guard !isTravelling, orders.active == nil, player.currentStation != nil,
              let i = entries.firstIndex(where: { $0.id == id }), entries[i].award == nil,
              let deadline = entries[i].deadline, currentTime < deadline else {
            throw CommandRejection(.offerUnavailable, "This tender cannot be declined.")
        }
        entries[i].award = SupplyAward(reason: .declined, at: currentTime, journey: nil, delivery: nil)
        supplierHistory = entries
        refreshSupplyBoard()
    }

    private mutating func refreshSupplyBoard() {
        var latest = board
        latest.refreshCalls(in: self)
        board = latest
    }

    /// Skip directly to the deadline on a long wait. An intercept at that
    /// same second must settle before the alternative supplier can win.
    mutating func expireSupply() {
        guard var entries = supplierHistory else { return }
        for i in entries.indices where entries[i].award == nil {
            guard let cutoff = entries[i].deadline, cutoff <= currentTime else { continue }
            if let signed = activeJourney?.manifest.contract, entries[i].offer == signed,
               activeJourney?.arrivesAt == cutoff, currentTime == cutoff { continue }
            entries[i].award = SupplyAward(reason: .expired, at: cutoff, journey: nil, delivery: nil)
        }
        supplierHistory = entries
    }

    mutating func qualifySupplier(_ offer: FreightOffer, journey: JourneyID) throws -> EventDelivery? {
        guard var entries = supplierHistory, let i = entries.firstIndex(where: { $0.offer == offer }) else { return nil }
        guard entries[i].award == nil, currentTime <= offer.dueAt else {
            throw CommandRejection(.offerUnavailable, "That supplier has already been selected.")
        }
        let result = EventDelivery(id: offer.id, deliveredAt: currentTime, amount: offer.payout(at: currentTime), daysSaved: 0)
        entries[i].award = SupplyAward(reason: .qualified, at: currentTime, journey: journey, delivery: result)
        supplierHistory = entries
        return result
    }

    func checkSupply(catalog: GameCatalog) throws {
        let entries = supplyDecisions
        guard entries.count <= catalog.supplyPrograms.count, Set(entries.map(\.id)).count == entries.count,
              Set(entries.map(\.announcement)).count == entries.count else {
            throw CommandRejection(.invalidState, "Duplicate supplier awards.")
        }
        for item in entries { try item.validate(in: self, catalog: catalog) }
        for event in world?.history ?? [] where event.supplyProgram != nil {
            guard entries.contains(where: { $0.id == event.supplyProgram && $0.announcement == event.id }) else {
                throw CommandRejection(.invalidState, "A supplier filing is missing.")
            }
        }
    }

    func isAvailable(_ lane: FreightLaneID, catalog: GameCatalog) -> Bool {
        !catalog.supplyPrograms.contains { $0.successful.id == lane || $0.alternate.id == lane } ||
            supplyDecisions.contains { $0.route?.id == lane }
    }
}
