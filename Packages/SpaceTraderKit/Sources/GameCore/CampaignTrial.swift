import Foundation

/// An independent rehearsal at a pickup port. The game samples one
/// reachable entry to each step, then every choice at that step. Histories
/// that converge do not multiply the amount of work an import can request.
public struct CampaignTrial: Encodable, Sendable {
    public let step: String
    public let action: CampaignRun.Decision.Reason
    public let job: String?
    public let next, ending: String?
    public let flights: [ScenarioReport.Run]
    public let industry: IndustryChange?
    public let economy: EconomyComparison?
    public let warnings: [String]
}

extension GameState {
    func testCampaign(_ arc: Campaign, source: StoryReference, days: Int, catalog: GameCatalog) throws -> ScenarioReport {
        var rehearsal = self
        var warnings = [String]()
        let personal = catalog.campaignIsPersonal(source)
        if personal {
            // Whether a private gate held must not show in a rehearsal, so
            // answer from the installed definitions alone and always start fresh.
            rehearsal = withoutCampaign(source.campaignKey)
            if catalog.installedEarlier(source) {
                warnings.append("An installed revision defines this campaign. If it has already begun, installing a revision will not restart it.")
            }
        } else if campaigns.contains(where: { $0.id == source.campaignKey }) {
            warnings.append("This campaign has already started. Installing a revision will not restart it.")
            rehearsal.campaignHistory?.removeAll { $0.id == source.campaignKey }
        }
        if arc.when != nil { warnings.append("The rehearsal assumes the stated prerequisites have been met.") }
        if personal {
            warnings.append("Private career conditions are never checked against this captain or awarded in the trial.")
        }
        // A sealed baseline also omits the run, so the comparison is the same
        // whether or not this captain ever qualified.
        let control = personal ? rehearsal : self
        try rehearsal.introduceCampaign(source, catalog: catalog)
        let markets = catalog.industries.filter { arc.affectedSites.contains($0.id) }.flatMap { site in
            [TestMarket(port: site.station, item: site.input), TestMarket(port: site.station, item: site.output)]
        }
        let work = arc.steps.flatMap(\.jobs).flatMap { job in
            [job.origin, job.destination].map { TestMarket(port: .init(rawValue: $0), item: .init(rawValue: job.commodity)) }
        }
        var queue = [rehearsal], visited = Set<String>()
        var branches = [CampaignTrial]()
        var viable = true
        let budget = 1_600, capital = 10_000
        while !queue.isEmpty {
            try Task.checkCancellation()
            var entry = queue.removeFirst()
            guard let index = entry.campaigns.firstIndex(where: { $0.source == source }) else {
                throw ContentError(arc.title, "The test did not retain its correspondence.")
            }
            if let pending = entry.campaigns[index].pending(in: arc) {
                _ = try entry.advanceTravel(to: pending.date, catalog: catalog)
            }
            guard let visit = entry.campaigns[index].active, let step = arc.step(visit.id),
                  visited.insert(step.id).inserted else { continue }
            for (choice, outcome) in step.outcomes.enumerated() {
                try Task.checkCancellation()
                var branch: GameState?
                var flights = [ScenarioReport.Run]()
                var notes = [String]()
                let job: String?
                let action: CampaignRun.Decision.Reason
                if choice < step.jobs.count {
                    action = .delivered
                    job = step.jobs[choice].id
                    let offer = visit.offers[choice]
                    for hull in catalog.hullsByPrice {
                        try Task.checkCancellation()
                        let allowance = hull.tier == .starter ? budget : capital
                        guard let (run, arrival) = entry.trial(hull, budget: allowance, lane: offer.lane, catalog: catalog),
                              arrival.campaigns[index].visits.first(where: { $0.id == step.id })?.decision?.job == job else { continue }
                        flights.append(run)
                        if branch == nil || (run.net > 0 && run.canReturn && !flights.dropLast().contains(where: { $0.net > 0 && $0.canReturn })) {
                            branch = arrival
                        }
                    }
                    if flights.isEmpty {
                        notes.append("No stock hull could deliver this job at the sampled date.")
                        viable = false
                    } else if !flights.contains(where: { $0.net > 0 && $0.canReturn }) {
                        notes.append("No profitable delivery with a funded return was found.")
                        viable = false
                    }
                    if flights.contains(where: { $0.net > 2_000 && $0.outlay < budget }) {
                        notes.append("High return for a small outlay. Review progression.")
                    }
                } else {
                    job = nil
                    var copy = entry
                    if choice == step.jobs.count {
                        action = .declined
                        try copy.declineCampaign(source.campaignKey, step: step.id, catalog: catalog)
                    } else {
                        action = .missed
                        _ = try copy.advanceTravel(to: visit.deadline, catalog: catalog)
                    }
                    branch = copy
                }
                var economy: EconomyComparison?
                if let branch {
                    guard let actual = branch.campaigns[index].visits.first(where: { $0.id == step.id })?.decision,
                          actual.reason == action, actual.outcome(in: step) == outcome else {
                        throw ContentError(step.id, "The settlement diverged from the expected branch.")
                    }
                    if outcome.next != nil { queue.append(branch) }
                    if outcome.ending != nil {
                        economy = try branch.measure(against: control, affected: markets + work, days: days, catalog: catalog)
                        if economy?.portsWithoutRescue.isEmpty == false {
                            notes.append("A starter captain could be stranded after this choice.")
                            viable = false
                        }
                    }
                }
                branches.append(.init(step: step.id, action: action, job: job, next: outcome.next,
                                      ending: outcome.ending, flights: flights, industry: outcome.industry ?? step.industry,
                                      economy: economy, warnings: notes))
            }
        }
        for step in arc.steps where !visited.contains(step.id) {
            warnings.append("No tested branch reached \(step.id).")
            viable = false
        }
        warnings += branches.flatMap(\.warnings)
        return ScenarioReport(headline: arc.title, markets: [], responseBudget: budget, responses: [],
                              qualifiedRoute: nil, alternateRoute: nil, standingBudget: capital,
                              qualifiedExample: nil, alternateExample: nil, viable: viable,
                              branches: branches, warnings: warnings)
    }
}

extension GameCatalog {
    /// Campaigns in a namespace that depend on private career progress,
    /// directly or through an ending, across every installed revision and
    /// an optional draft. A revision can never make such a campaign public.
    /// Pass `before` to consider only revisions older than the one being
    /// checked, so re-validating an installed revision never inherits a
    /// restriction that a newer one introduced.
    func personalCampaigns(in namespace: String, adding draft: [Campaign] = [], before revision: Int? = nil) -> Set<String> {
        let arcs = contentPacks.filter { pin in pin.id == namespace && (revision.map { pin.revision < $0 } ?? true) }
            .flatMap(\.campaigns) + draft
        var found = Set(arcs.filter { $0.when?.isPrivate == true }.map(\.id))
        while true {
            let next = found.union(arcs.filter { arc in arc.when?.ending.map { found.contains($0.campaign) } == true }.map(\.id))
            if next == found { return found }
            found = next
        }
    }

    func campaignIsPersonal(_ source: StoryReference) -> Bool {
        personalCampaigns(in: source.namespace).contains(source.story)
    }

    /// Whether the review should say a campaign is checked privately.
    public func isPrivatelyGated(_ arc: Campaign) -> Bool {
        contentPacks.contains { pin in
            pin.campaigns.contains(arc) && personalCampaigns(in: pin.id).contains(arc.id)
        }
    }

    func installedEarlier(_ source: StoryReference) -> Bool {
        contentPacks.contains { pin in
            pin.id == source.namespace && pin.revision != source.revision && pin.campaigns.contains { $0.id == source.story }
        }
    }
}

extension GameState {
    /// Drop a run and the postings it left on the board, so a sealed
    /// rehearsal starts from the same history whether or not it began.
    func withoutCampaign(_ key: String) -> GameState {
        var copy = self
        let offers = Set(campaigns.filter { $0.id == key }.flatMap { $0.visits.flatMap(\.offers) }.map(\.id))
        copy.campaignHistory?.removeAll { $0.id == key }
        copy.board.offers.removeAll { offers.contains($0.id) }
        return copy
    }
}
