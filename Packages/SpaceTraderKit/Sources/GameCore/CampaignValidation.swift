import Foundation

extension OrbitDocument {
    func validateCampaigns(in catalog: GameCatalog) throws {
        let arcs = campaigns ?? []
        guard arcs.count <= 4, arcs.reduce(0, { $0 + $1.steps.count }) <= 16 else {
            throw ContentError("campaigns", "Use at most four campaigns and sixteen steps per pack.")
        }
        var earlier = [String: Set<String>]()
        // Campaigns that depend on the captain's private career, directly or
        // through an ending, in this draft or any installed revision of the
        // pack. Bundled stories are exempt.
        let personal = catalog.privateCampaigns(in: namespace, adding: arcs, before: revision)
        for (i, arc) in arcs.enumerated() {
            let root = "campaigns[\(i)]"
            try Self.identifier(arc.id, field: root + ".id")
            try Self.label(arc.title, field: root + ".title", limit: 78)
            guard earlier[arc.id] == nil else { throw ContentError(root + ".id", "Duplicate campaign.") }
            if let art = arc.artwork, assets?.contains(where: { $0.id == art }) != true {
                throw ContentError(root + ".artwork", "Unknown campaign illustration.")
            }
            if let gate = arc.when {
                guard (1...10_000).contains(gate.deliveries ?? 1) else {
                    throw ContentError(root + ".when.deliveries", "Choose 1–10000 deliveries.")
                }
                if let lane = gate.deliveredLane, !catalog.standingLanes.contains(where: { $0.id.rawValue == lane }) {
                    throw ContentError(root + ".when.deliveredLane", "Unknown standing lane.")
                }
                if let award = gate.award, !catalog.supplyPrograms.contains(where: { $0.id == award.program }) {
                    throw ContentError(root + ".when.award", "Unknown supplier program.")
                }
                if let previous = gate.ending, earlier[previous.campaign]?.contains(previous.result) != true {
                    throw ContentError(root + ".when.ending", "Use an ending of an earlier campaign in this pack.")
                }
                try gate.checkCareer(in: catalog, field: root + ".when")
            }
            if personal.contains(arc.id), !namespace.hasPrefix("orbit."), arc.changesIndustry {
                throw ContentError(root + ".when", "A campaign that depends on private career progress, here or in an earlier revision, cannot change an industrial site. Remove industry from its steps and outcomes.")
            }
            guard (1...8).contains(arc.contacts.count), Set(arc.contacts.map(\.id)).count == arc.contacts.count else {
                throw ContentError(root + ".contacts", "Supply 1–8 distinct contacts.")
            }
            for (index, person) in arc.contacts.enumerated() {
                let field = root + ".contacts[\(index)]"
                try Self.identifier(person.id, field: field + ".id")
                try Self.label(person.name, field: field + ".name", limit: 48)
                try Self.label(person.role, field: field + ".role", limit: 72)
            }
            guard (1...8).contains(arc.steps.count), Set(arc.steps.map(\.id)).count == arc.steps.count else {
                throw ContentError(root + ".steps", "Supply 1–8 distinct steps.")
            }
            let source = StoryReference(namespace: namespace, revision: revision, story: arc.id)
            var reachable = Set(arc.steps.prefix(1).map(\.id))
            var endings = Set<String>()
            for (index, step) in arc.steps.enumerated() {
                let field = root + ".steps[\(index)]"
                try Self.identifier(step.id, field: field + ".id")
                try Self.label(step.message, field: field + ".message", limit: 600)
                guard reachable.contains(step.id) else { throw ContentError(field, "No path leads to this step.") }
                guard arc.contact(step.sender) != nil else { throw ContentError(field + ".sender", "Unknown contact.") }
                guard (0...36_500).contains(step.delayDays ?? 0), (60...3_650).contains(step.days) else {
                    throw ContentError(field, "Allow 60–3650 days for a decision and at most 100 years of lead time.")
                }
                try step.industry?.check(in: catalog, field: field + ".industry")
                guard (1...2).contains(step.jobs.count), Set(step.jobs.map(\.id)).count == step.jobs.count else {
                    throw ContentError(field + ".jobs", "Supply one job or two competing jobs with distinct IDs.")
                }
                for (j, job) in step.jobs.enumerated() {
                    let path = field + ".jobs[\(j)]"
                    try Self.identifier(job.id, field: path + ".id")
                    try Self.label(job.name, field: path + ".name", limit: 64)
                    guard arc.contact(job.sender) != nil else { throw ContentError(path + ".sender", "Unknown contact.") }
                    try job.check(in: catalog, source: source, step: step, field: path)
                }
                let paths = step.jobs.indices.map { "jobs[\($0)].delivered" } + ["declined", "missed"]
                for (suffix, result) in zip(paths, step.outcomes) {
                    let path = field + "." + suffix
                    try Self.label(result.message, field: path + ".message", limit: 600)
                    try result.industry?.check(in: catalog, field: path + ".industry")
                    switch (result.next, result.ending) {
                    case (let next?, nil):
                        guard arc.steps.dropFirst(index + 1).contains(where: { $0.id == next }) else {
                            throw ContentError(path + ".next", "Use a later step. Loops and missing steps cannot settle.")
                        }
                        reachable.insert(next)
                    case (nil, let end?):
                        try Self.identifier(end, field: path + ".ending")
                        endings.insert(end)
                    default: throw ContentError(path, "Choose exactly one next step or named ending.")
                    }
                }
            }
            earlier[arc.id] = endings
        }
    }
}

private extension Campaign.Trigger {
    /// Check only the catalog. A captain's record is never consulted here,
    /// so validation cannot reveal whether this career qualifies.
    func checkCareer(in catalog: GameCatalog, field: String) throws {
        if let count = paidTrips, !(1...10_000).contains(count) {
            throw ContentError(field + ".paidTrips", "Choose 1–10000 paid trips.")
        }
        if let hull = collected, catalog.hulls[ShipHullID(rawValue: hull)] == nil {
            throw ContentError(field + ".collected", "Unknown or pack-supplied ship model. Use a hull the game supplies from get_universe.")
        }
        var customer: CommissionDefinition?
        if let terms = commission {
            guard let job = catalog.registry?.commission(CaptainCommission(rawValue: terms.id)) else {
                throw ContentError(field + ".commission.id", "Unknown private commission.")
            }
            if let count = terms.deliveries, !(1...job.limit).contains(count) {
                throw ContentError(field + ".commission.deliveries", "Choose 1–\(job.limit) deliveries for this customer.")
            }
            customer = job
        }
        // The one origin this gate allows, stated or implied by a verified story.
        var effective = origin
        if let life = personal {
            // Local arc IDs only. The bundled edition is the single source.
            guard let owner = CaptainLives.origins[life.story], let story = catalog.personalCampaign(life.story) else {
                throw ContentError(field + ".personal.story", "Use family, watch or belt in a build that includes them.")
            }
            guard story.endings.contains(life.result) else {
                throw ContentError(field + ".personal.result", "Use a named ending of that personal story.")
            }
            if let origin, origin != owner {
                throw ContentError(field + ".origin", "Only \(owner.rawValue) captains receive the \(life.story) story.")
            }
            effective = owner
        }
        if let job = customer, let registry = catalog.registry,
           let allowed = registry.origins(for: .received(job.unlockedBy)) {
            let names = allowed.map(\.rawValue).sorted().joined(separator: " or ")
            if allowed.isEmpty {
                throw ContentError(field + ".commission.id", "No captain can earn this customer's work.")
            }
            if let only = effective, !allowed.contains(only) {
                if origin != nil {
                    throw ContentError(field + ".origin", "Only \(names) captains can work for this customer.")
                }
                throw ContentError(field + ".commission.id",
                                   "Only \(names) captains can work for this customer, and the \(personal?.story ?? "") story reaches only \(only.rawValue) captains.")
            }
        }
    }
}

private extension IndustryChange {
    func check(in catalog: GameCatalog, field: String) throws {
        guard catalog.industries.contains(where: { $0.id == site }) else { throw ContentError(field + ".site", "Unknown facility.") }
        if let owner { try OrbitDocument.label(owner, field: field + ".owner", limit: 64) }
        guard status != .acquired || owner != nil else {
            throw ContentError(field + ".owner", "Name the new owner of the facility.")
        }
    }
}

private extension Campaign.Job {
    func check(in catalog: GameCatalog, source: StoryReference, step: Campaign.Step, field: String) throws {
        let from = StationID(rawValue: origin), to = StationID(rawValue: destination), item = CommodityID(rawValue: commodity)
        guard from != to, let seller = catalog.stations[from]?.marketRules[item],
              let buyer = catalog.stations[to]?.marketRules[item],
              let size = catalog.commodities[item]?.cargoUnitsPerItem, size > 0 else {
            throw ContentError(field, "Choose different ports trading the same cargo.")
        }
        guard (1...80).contains(quantity), quantity <= min(seller.storageCapacity, buyer.storageCapacity),
              catalog.hulls.values.contains(where: {
                  let vessel = $0.stockShip(id: ShipID(rawValue: "campaign.validation"), serial: 1)
                  return catalog.availableVolume(on: vessel, for: item) / size >= quantity
              }) else { throw ContentError(field + ".quantity", "No stock ship or warehouse can handle this load.") }
        let ceiling = min(25_000, Int128(seller.basePrice) * Int128(quantity) * 2 + 900)
        guard payment > 0, payment <= ceiling, (0...payment / 2).contains(bonus ?? 0) else {
            throw ContentError(field + ".payment", "Allow 1–\(ceiling) cr and a bonus up to half the payment.")
        }
        let lane = lane(source: source, step: step)
        guard FreightOffer(lane: lane, time: .zero) != nil,
              !catalog.standingLanes.contains(where: { $0.id == lane.id }) else {
            throw ContentError(field, "Check the freight terms and identifier.")
        }
    }
}

private extension MerchantRegistry {
    /// The only origins that could ever meet a condition, or nil when any
    /// origin might. Catalog facts alone, so it reveals nothing of a career.
    func origins(for condition: StoryCondition, seen: Set<CaptainMoment> = []) -> Set<CaptainOrigin>? {
        switch condition {
        case .origin(let origin): return [origin]
        case .received(let moment):
            guard !seen.contains(moment), let milestone = milestone(moment) else { return nil }
            return origins(for: milestone.condition, seen: seen.union([moment]))
        case .completed(let id):
            guard let job = commission(id) else { return nil }
            return origins(for: .received(job.unlockedBy), seen: seen)
        case .all(let terms):
            let limits = terms.compactMap { origins(for: $0, seen: seen) }
            guard let first = limits.first else { return nil }
            return limits.dropFirst().reduce(first) { $0.intersection($1) }
        case .any(let terms):
            let options = terms.map { origins(for: $0, seen: seen) }
            return options.contains { $0 == nil } ? nil : options.compactMap { $0 }.reduce(into: []) { $0.formUnion($1) }
        case .after(let moment, _): return origins(for: .received(moment), seen: seen)
        case .visited, .deliveries, .delivered, .repaired, .witnessed, .jobs, .acquired, .seasons, .called: return nil
        }
    }
}
