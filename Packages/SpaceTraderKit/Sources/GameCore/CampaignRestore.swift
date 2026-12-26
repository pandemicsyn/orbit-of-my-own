import Foundation

extension GameState {
    /// Reconstruct each path from pinned definitions. A damaged save must
    /// never reopen a rival bid, invent a closure or reissue a paid job.
    func checkCampaigns(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The correspondence, industry records and signed freight disagree.")
        let records = markets.values.flatMap(\.industryNotices)
        var changes: [String: IndustryNotice] = [:]
        var paid = Set<FreightLaneID>(), journeys = Set<JourneyID>()
        // A full library (32 pins of four campaigns) fits the public cap. The
        // built-in arcs sit outside it, one per origin at most.
        let personal = campaigns.filter { $0.source.isPersonal }.count
        guard campaigns.count - personal <= 128, personal <= CaptainLives.origins.count,
              Set(campaigns.map(\.id)).count == campaigns.count else { throw invalid }
        if world != nil {
            for pin in catalog.contentPacks where pin.enabled {
                for arc in pin.campaigns where qualifies(for: arc, namespace: pin.id, catalog: catalog) {
                    guard campaigns.contains(where: { $0.source.namespace == pin.id && $0.source.story == arc.id }) else {
                        throw invalid
                    }
                }
            }
            // Restore opens a qualifying letter only for a career that predates
            // personal mail, so a stamped career missing one has lost history.
            if let lives = catalog.lives, !catalog.stories.isEmpty {
                for arc in lives.campaigns where qualifiesForPersonalMail(arc, catalog: catalog) {
                    guard campaigns.contains(where: { $0.source == lives.reference(for: arc) }) else { throw invalid }
                }
            }
        }
        // A personal run or stamp needs an open wire; a run needs the stamp.
        guard personalMailEdition == nil || (personalMailEdition == CaptainLives.revision && world != nil),
              personalMailEdition != nil || !campaigns.contains(where: { $0.source.isPersonal }) else { throw invalid }
        for run in campaigns {
            guard let epoch = world?.epoch, run.eligibleAt >= epoch, run.eligibleAt <= currentTime,
                  let arc = catalog.campaign(run.source), run.visits.count <= arc.steps.count,
                  run.source.isPersonal ? qualifiesForPersonalMail(arc, catalog: catalog)
                      : qualifies(for: arc, namespace: run.source.namespace, catalog: catalog) else { throw invalid }
            var path = CampaignRun(source: run.source, eligibleAt: run.eligibleAt)
            for visit in run.visits {
                guard let (step, date) = path.pending(in: arc), step.id == visit.id,
                      date == visit.openedAt, date <= currentTime, visit.deadline == date.addingDays(step.days),
                      visit.offers == step.offers(source: run.source, at: date), visit.offers.count == step.jobs.count else {
                    throw invalid
                }
                path.visits.append(visit)
                if let change = step.industry {
                    let notice = IndustryNotice(at: date, source: run.source, step: step.id, onOpening: true, change: change)
                    changes[notice.id] = notice
                }
                guard let decision = visit.decision else {
                    guard visit.deadline > currentTime else { throw invalid }
                    continue
                }
                guard decision.at >= date, decision.at <= min(visit.deadline, currentTime),
                      let result = decision.outcome(in: step) else { throw invalid }
                if let change = result.industry {
                    let notice = IndustryNotice(at: decision.at, source: run.source, step: step.id, onOpening: false, change: change)
                    changes[notice.id] = notice
                }
                switch decision.reason {
                case .declined, .missed:
                    guard decision.job == nil, decision.journey == nil, decision.receipt == nil,
                          (decision.reason == .missed) == (decision.at == visit.deadline) else { throw invalid }
                case .delivered:
                    guard let index = step.jobs.firstIndex(where: { $0.id == decision.job }),
                          let journey = decision.journey, journeys.insert(journey).inserted, decision.at > date else { throw invalid }
                    let offer = visit.offers[index]
                    let receipt = EventDelivery(id: offer.id, deliveredAt: decision.at, amount: offer.payout(at: decision.at), daysSaved: 0)
                    guard decision.receipt == receipt, paid.insert(offer.lane.id).inserted,
                          captain == nil || captain?.work[offer.lane.id]?.count == 1 else { throw invalid }
                    if let log = ledger.voyages.first(where: { $0.id == journey }) {
                        guard log.manifest.contract == offer, log.response == receipt,
                              log.contractPayment == receipt.amount, log.journey.arrivesAt == decision.at else { throw invalid }
                    }
                }
            }
            if let pending = path.pending(in: arc), pending.date <= currentTime { throw invalid }
        }
        if let captain {
            guard Set(captain.work.keys.filter { $0.rawValue.hasPrefix("campaign.") }) == paid else { throw invalid }
        }
        guard records.count == changes.count, Set(records.map(\.id)).count == records.count else { throw invalid }
        for market in markets.values {
            let notices = market.industryNotices
            guard zip(notices, notices.dropFirst()).allSatisfy({ $0.at <= $1.at }),
                  notices.allSatisfy({ notice in
                      changes[notice.id] == notice &&
                      catalog.industries.contains { $0.station == market.station && $0.id == notice.change.site }
                  }) else { throw invalid }
        }
    }
}
