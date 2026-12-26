import Foundation

public struct CampaignRun: Codable, Equatable, Identifiable, Sendable {
    public let source: StoryReference
    public let eligibleAt: GameTime
    public internal(set) var visits: [Visit] = []
    public var id: String { source.campaignKey }
    public var active: Visit? { visits.last.flatMap { $0.decision == nil ? $0 : nil } }

    public struct Visit: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public let openedAt, deadline: GameTime
        public let offers: [FreightOffer]
        public internal(set) var decision: Decision?
    }

    public struct Decision: Codable, Equatable, Sendable {
        public enum Reason: String, Codable, Sendable { case delivered, declined, missed }
        public let at: GameTime
        public let reason: Reason
        public let job: String?
        public let journey: JourneyID?
        public let receipt: EventDelivery?
    }

    public func ending(in catalog: GameCatalog) -> String? {
        guard let last = visits.last, let step = catalog.campaign(source)?.step(last.id) else { return nil }
        return last.decision?.outcome(in: step)?.ending
    }

    func pending(in arc: Campaign) -> (step: Campaign.Step, date: GameTime)? {
        let step: Campaign.Step?
        let base: GameTime
        if let last = visits.last {
            guard let decision = last.decision, let previous = arc.step(last.id),
                  let next = decision.outcome(in: previous)?.next else { return nil }
            step = arc.step(next)
            base = decision.at
        } else {
            step = arc.steps.first
            base = eligibleAt
        }
        guard let step else { return nil }
        return (step, base.addingDays(step.delayDays ?? 0))
    }
}

public extension CampaignRun.Decision {
    func outcome(in step: Campaign.Step) -> Campaign.Outcome? {
        switch reason {
        case .delivered: step.jobs.first { $0.id == job }?.delivered
        case .declined: step.declined
        case .missed: step.missed
        }
    }
}

public extension GameState {
    var campaigns: [CampaignRun] { campaignHistory ?? [] }
    var campaignOffers: [FreightOffer] { campaigns.flatMap { $0.active?.offers ?? [] } }

    func campaign(for offer: FreightOffer) -> CampaignRun? {
        guard offer.lane.id.rawValue.hasPrefix("campaign.") else { return nil }
        return campaigns.first { run in run.visits.contains { $0.offers.contains(offer) } }
    }

    /// Installation and recovery use the same entry point. Opening an
    /// invitation never spends money or advances time.
    mutating func beginCampaigns(catalog: GameCatalog) throws {
        guard world != nil else { return }
        for pin in catalog.contentPacks where pin.enabled && !pin.campaigns.isEmpty {
            for arc in pin.campaigns {
                let source = pin.reference(for: arc)
                guard !campaigns.contains(where: { $0.id == source.campaignKey }),
                      qualifies(for: arc, namespace: pin.id, catalog: catalog) else { continue }
                try introduceCampaign(source, catalog: catalog)
            }
        }
        try beginPersonalCampaigns(catalog: catalog)
    }
}

extension GameState {
    /// Recheck introductions after a career fact changed outside a voyage
    /// settlement or clock advance. Rehearsal catalogs carry no stories.
    mutating func beginPersonalCampaigns(catalog: GameCatalog) throws {
        guard !catalog.stories.isEmpty else { return }
        try beginCampaigns(catalog: catalog)
    }

    func qualifies(for arc: Campaign, namespace: String, catalog: GameCatalog) -> Bool {
        if let rule = arc.when {
            if let count = rule.deliveries, ledger.completedJobs < count { return false }
            if let origin = rule.origin, captain?.license.origin != origin { return false }
            if let lane = rule.deliveredLane, captain?.work[.init(rawValue: lane)] == nil { return false }
            if let award = rule.award, !supplyDecisions.contains(where: {
                $0.id == award.program && $0.award?.reason == award.reason
            }) { return false }
            if let prior = rule.ending, !campaigns.contains(where: {
                $0.source.namespace == namespace && $0.source.story == prior.campaign && $0.ending(in: catalog) == prior.result
            }) { return false }
            // Every fact below only grows: lifetime counters, the model book,
            // the captain's log, completed work and settled endings.
            if let count = rule.paidTrips, ledger.paidTrips < count { return false }
            if let hull = rule.collected {
                guard captain != nil, collectedModels(in: catalog).contains(.init(rawValue: hull)) else { return false }
            }
            if let terms = rule.commission {
                guard let captain, let job = catalog.registry?.commission(.init(rawValue: terms.id)) else { return false }
                if let count = terms.deliveries {
                    guard captain.completed(job.id) >= count else { return false }
                } else if !captain.received(job.unlockedBy) {
                    return false
                }
            }
            if let life = rule.personal, !campaigns.contains(where: {
                $0.source.namespace == Campaign.Trigger.personalNamespace && $0.source.story == life.story &&
                    $0.ending(in: catalog) == life.result
            }) { return false }
        }
        return true
    }

    mutating func introduceCampaign(_ source: StoryReference, catalog: GameCatalog) throws {
        guard let arc = catalog.campaign(source), !campaigns.contains(where: { $0.id == source.campaignKey }) else {
            throw ContentError(source.campaignKey, "This campaign has already been introduced or is missing.")
        }
        let run = CampaignRun(source: source, eligibleAt: currentTime)
        let index = campaigns.count
        campaignHistory = campaigns + [run]
        try openNext(index, arc: arc, catalog: catalog)
    }

    private mutating func openNext(_ index: Int, arc: Campaign, catalog: GameCatalog) throws {
        let run = campaigns[index]
        guard !catalog.stories.isEmpty || catalog.rehearsingCampaign == run.source else { return }
        guard let (step, date) = run.pending(in: arc), date <= currentTime else { return }
        let offers = step.offers(source: run.source, at: date)
        guard date == currentTime, offers.count == step.jobs.count, let due = offers.first?.dueAt else {
            throw ContentError(arc.title, "The date or funding of this step is invalid.")
        }
        campaignHistory?[index].visits.append(.init(id: step.id, openedAt: date, deadline: due, offers: offers))
        recordIndustry(step.industry, source: run.source, step: step.id, opening: true, catalog: catalog)
        refreshCampaignBoard(catalog: catalog)
    }

    private mutating func recordIndustry(_ change: IndustryChange?, source: StoryReference, step: String,
                                         opening: Bool, catalog: GameCatalog) {
        guard let change, let site = catalog.industries.first(where: { $0.id == change.site }) else { return }
        let notice = IndustryNotice(at: currentTime, source: source, step: step, onOpening: opening, change: change)
        let previous = markets[site.station]?.industryNotices ?? []
        markets[site.station]?.industrialHistory = previous + [notice]
    }

    private mutating func refreshCampaignBoard(catalog: GameCatalog) {
        guard freightBoardPort != nil else { return }
        var copy = board
        copy.offers.removeAll { withdrawn($0.lane, catalog: catalog) }
        copy.refreshCalls(in: self)
        board = copy
    }

    mutating func declineCampaign(_ id: String, step: String, catalog: GameCatalog) throws {
        guard !isTravelling, orders.active == nil, player.currentStation != nil,
              let index = campaigns.firstIndex(where: { $0.id == id }), let visit = campaigns[index].active,
              visit.id == step, currentTime < visit.deadline else {
            throw CommandRejection(.offerUnavailable, "Review the current invitation at a free berth.")
        }
        try resolve(index, decision: .init(at: currentTime, reason: .declined, job: nil, journey: nil, receipt: nil),
                    catalog: catalog)
        if !catalog.stories.isEmpty { try beginCampaigns(catalog: catalog) }
    }

    mutating func completeCampaignJob(_ offer: FreightOffer, journey: JourneyID, catalog: GameCatalog) throws -> EventDelivery {
        guard let i = campaigns.firstIndex(where: { $0.active?.offers.contains(offer) == true }),
              let visit = campaigns[i].active, let position = visit.offers.firstIndex(of: offer),
              let step = catalog.campaign(campaigns[i].source)?.step(visit.id), step.jobs.indices.contains(position),
              currentTime > visit.openedAt, currentTime <= visit.deadline else {
            throw CommandRejection(.offerUnavailable, "Another bid won or the contract has closed.")
        }
        let receipt = EventDelivery(id: offer.id, deliveredAt: currentTime, amount: offer.payout(at: currentTime), daysSaved: 0)
        try resolve(i, decision: .init(at: currentTime, reason: .delivered, job: step.jobs[position].id,
                                       journey: journey, receipt: receipt), catalog: catalog)
        return receipt
    }

    private mutating func resolve(_ index: Int, decision: CampaignRun.Decision, catalog: GameCatalog) throws {
        let run = campaigns[index]
        guard let arc = catalog.campaign(run.source), let visit = run.active, let step = arc.step(visit.id),
              let outcome = decision.outcome(in: step) else {
            throw CommandRejection(.invalidState, "Missing correspondence for a commission.")
        }
        campaignHistory?[index].visits[run.visits.count - 1].decision = decision
        recordIndustry(outcome.industry, source: run.source, step: step.id, opening: false, catalog: catalog)
        try openNext(index, arc: arc, catalog: catalog)
        refreshCampaignBoard(catalog: catalog)
    }

    /// Split the warehouse clock at every letter, closure and deadline,
    /// including a supplier decision that can unlock a new introduction.
    func nextCampaignBoundary(catalog: GameCatalog) -> GameTime? {
        guard campaignHistory != nil || catalog.contentPacks.contains(where: { !$0.campaigns.isEmpty }) ||
              catalog.personalCampaigns.contains(where: { $0.when?.award != nil }) else { return nil }
        let dates = campaigns.compactMap { run -> GameTime? in
            if let visit = run.active { return visit.deadline }
            guard !catalog.stories.isEmpty || catalog.rehearsingCampaign == run.source,
                  let arc = catalog.campaign(run.source) else { return nil }
            return run.pending(in: arc)?.date
        }
        let awards = supplyDecisions.compactMap { $0.award == nil ? $0.deadline : nil }
        return (dates + awards).filter { $0 > currentTime }.min()
    }

    mutating func updateCampaigns(catalog: GameCatalog) throws {
        for i in campaigns.indices {
            let run = campaigns[i]
            guard let arc = catalog.campaign(run.source) else { throw ContentError(run.id, "Missing pinned campaign.") }
            if let visit = run.active {
                guard currentTime >= visit.deadline else { continue }
                if let flight = activeJourney, flight.arrivesAt == visit.deadline,
                   let signed = flight.manifest.contract, visit.offers.contains(signed) { continue }
                try resolve(i, decision: .init(at: visit.deadline, reason: .missed, job: nil, journey: nil, receipt: nil),
                            catalog: catalog)
            } else {
                try openNext(i, arc: arc, catalog: catalog)
            }
        }
        if !catalog.stories.isEmpty { try beginCampaigns(catalog: catalog) }
    }
}

public extension GameState {
    /// Show only published letters. Sort urgent work ahead of the archive.
    var correspondence: [CampaignRun] {
        campaigns.filter { !$0.visits.isEmpty }.sorted { lhs, rhs in
            if let first = lhs.active, let second = rhs.active, first.deadline != second.deadline {
                return first.deadline < second.deadline
            }
            if (lhs.active != nil) != (rhs.active != nil) { return lhs.active != nil }
            let left = lhs.visits.last?.decision?.at ?? lhs.eligibleAt
            let right = rhs.visits.last?.decision?.at ?? rhs.eligibleAt
            return left == right ? lhs.id < rhs.id : left > right
        }
    }
}
