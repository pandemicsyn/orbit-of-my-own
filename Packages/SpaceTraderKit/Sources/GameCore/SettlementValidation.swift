extension GameCatalog {
    /// Independent freight corrects 1/365 of a deficit per day. Preserve
    /// at least 20% of each target in steady conditions, including the
    /// original exchange's own consumption. Storms can still empty a store.
    static func checkSupplies(_ input: MarketRule, provisions: MarketRule, spares: MarketRule,
                              consumption: Int, residents: Int, field: String) throws {
        for (rule, added) in [(input, consumption), (provisions, residents), (spares, residents / 2)] {
            let draw = Int128(rule.consumptionMilliPerDay) + Int128(added) - Int128(rule.productionMilliPerDay)
            guard draw * 365 <= Int128(rule.targetStock) * 800 else {
                throw ContentError(field, "This shift would draw down more than 80% of local reserves. Reduce the workforce or input rate.")
            }
        }
    }

    func validateSettlements() throws {
        var ids = Set(industries.map(\.id) + workshops.map(\.id) + projects.values.map(\.id))
        for (port, plan) in settlements {
            let line = plan.recipe
            let materials: Set = [line.input, line.output]
            let build = plan.construction
            let invalid = ContentError(plan.id, "Check the competing works, stocks, trade routes and production rates.")
            guard plan.station == port, !plan.name.isEmpty, !plan.trade.isEmpty, !plan.id.isEmpty,
                  ids.insert(plan.id).inserted, let market = stations[port]?.marketRules,
                  let rival = settlements[plan.rival], rival.rival == port, port != plan.rival,
                  rival.recipe.output == line.output, rival.export.destination == plan.export.destination,
                  port != plan.export.destination, plan.rival != plan.export.destination,
                  (2...1_000).contains(plan.residents), line.isValid,
                  line.inputMilliPerDay / line.inputPerBatch >= 2, materials.count == 2,
                  materials.isSubset(of: market.keys), materials.contains(plan.evidence),
                  let stock = market[plan.evidence], (1...10_000).contains(plan.annualUnits),
                  plan.annualUnits <= stock.targetStock, let pantry = market[plan.provisions],
                  let supplies = market[line.input], let spares = market[build.commodity],
                  !materials.contains(plan.provisions), !materials.contains(build.commodity),
                  plan.provisions != build.commodity, build.destination == port,
                  plan.feed.destination == port, plan.feed.commodity == line.input,
                  plan.export.origin == port, plan.export.commodity == line.output,
                  Set(plan.substitutes).count == plan.substitutes.count,
                  plan.substitutes.allSatisfy({ id in freightLanes.contains {
                      $0.id == id && $0.destination == port && $0.commodity == line.output
                  } }),
                  !workshops.contains(where: { $0.station == port && !materials.isDisjoint(with: [$0.recipe.input, $0.recipe.output]) })
            else { throw invalid }
            try Self.checkSupplies(supplies, provisions: pantry, spares: spares, consumption: line.inputMilliPerDay,
                                   residents: plan.residents, field: plan.id)
            if let lane = plan.canteen, lane.destination != port || lane.commodity != plan.provisions { throw invalid }
            for lane in plan.bulkLanes {
                let source = lane.commodity == plan.provisions ? plan.canteen : plan.feed
                let inbound = lane.destination == port && source?.commodity == lane.commodity &&
                    lane.quantity > (source?.quantity ?? 0)
                let outbound = lane.origin == port && lane.destination == plan.export.destination &&
                    lane.commodity == line.output && lane.quantity > plan.export.quantity
                guard inbound || outbound else { throw invalid }
            }
            if let project = projects[port], !materials.isDisjoint(with: [project.production.input, project.production.output]) {
                throw invalid
            }
            if let host = industries.first(where: { $0.station == port }), !materials.isDisjoint(with: [host.input, host.output]) {
                guard plan.parent == host.id, host.input == line.input, host.output == line.output,
                      host.unitsIn == line.inputPerBatch, host.unitsOut == line.outputPerInput else { throw invalid }
            } else if plan.parent != nil { throw invalid }
        }
    }
}

extension GameState {
    func checkSettlements(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The settlement register and shipping receipts disagree.")
        for (port, market) in markets {
            guard let plan = catalog.settlements[port] else {
                guard market.settlement == nil else { throw invalid }
                continue
            }
            let builds = captain?.work[plan.construction.id]?.count ?? 0
            if let progress = market.settlement {
                guard let captain, progress.valid(plan, builds: builds, issued: captain.issued, at: market.lastUpdatedAt),
                      (progress.built?.credits ?? 0) <= ledger.cash.deliveries else { throw invalid }
                if let receipt = ledger.voyages.first(where: { $0.manifest.contract?.lane.id == plan.construction.id && !$0.contractLate }) {
                    guard receipt.journey.arrivesAt == progress.built?.at, receipt.contractPayment == progress.built?.credits
                    else { throw invalid }
                }
            } else if builds != 0 { throw invalid }
        }
        if let offer = activeJourney?.manifest.contract, let plan = catalog.construction(for: offer.lane) {
            guard markets[plan.station]?.accepts(offer.lane, commission: nil, catalog: catalog) == true else { throw invalid }
        }
    }
}

private extension SettlementProgress {
    func valid(_ plan: SettlementPlan, builds: Int, issued: GameTime, at date: GameTime) -> Bool {
        guard id == plan.id, (0..<Int.max).contains(openings),
              builds == openings + (phase == .fitting ? 1 : 0), (built == nil) == (builds == 0),
              (firstOpening == nil) == (openings == 0), history.count <= Self.historyLimit,
              (history.last?.phase ?? .prospect) == phase, phase != .prospect || history.isEmpty,
              (0...Self.salesLimit).contains(localSales), (0...Self.salesLimit).contains(rivalSales),
              phase.shifts > 0 || (localSales == 0 && rivalSales == 0),
              phase.shifts == 0 || openings > 0, phase != .closed || openings > 0,
              date >= .zero, issued >= .zero,
              periods.count <= SettlementPlan.windowYears, (since == nil) == periods.isEmpty else { return false }
        if let start = since {
            guard start >= issued, start <= date else { return false }
            if let closure = history.last(where: { $0.phase == .closed }), closure.at > start { return false }
            let evidenceDate = phase.collecting ? date : history.last(where: { $0.phase == .funded })?.at ?? date
            guard evidenceDate >= start else { return false }
            var previous = -1
            for period in periods {
                guard period.year > previous, period.year <= year(at: evidenceDate), (1...plan.annualUnits).contains(period.units)
                else { return false }
                previous = period.year
            }
            guard let first = periods.first, let last = periods.last, last.year - first.year < SettlementPlan.windowYears,
                  (periods.filter { $0.units == plan.annualUnits }.count >= yearsNeeded) != phase.collecting else { return false }
        } else if phase != .closed { return false }
        if let receipt = built {
            // Voyage receipts eventually rotate out. Bound the surviving bill
            // by the same contract, including every possible personal premium.
            guard receipt.at >= issued, receipt.at <= date, receipt.quantity == plan.construction.quantity,
                  let highest = FreightOffer(lane: plan.construction, time: .zero, premiums: FreightPremium.allCases),
                  (plan.construction.payment...highest.payout(at: .zero)).contains(receipt.credits)
            else { return false }
            if let install = history.last(where: { $0.phase == .fitting }), install.at != receipt.at { return false }
            if phase == .fitting {
                guard history.last?.at == receipt.at, nextReview == receipt.at.addingDays(SettlementPlan.installationDays)
                else { return false }
            } else if receipt.at.addingDays(SettlementPlan.installationDays) > date { return false }
        }
        if let opening = firstOpening {
            guard opening >= issued, opening <= date, opening <= (history.last?.at ?? .zero),
                  let receipt = built else { return false }
            let newest = receipt.at.addingDays(SettlementPlan.installationDays)
            if phase == .fitting {
                guard opening < receipt.at else { return false }
            } else {
                guard openings == 1 ? opening == newest : opening < newest else { return false }
                if let last = history.last(where: { $0.cause == .opening }), last.at != newest { return false }
            }
        }
        if let review = nextReview {
            guard review > date, review <= date.addingDays(SettlementPlan.yearDays),
                  phase == .fitting || phase.shifts > 0 else { return false }
            if phase == .watch || phase == .reduced {
                guard history.last?.at.addingDays(SettlementPlan.yearDays) == review else { return false }
            }
        } else if phase == .fitting || ((phase == .watch || phase == .reduced) && date.elapsedSeconds != .max)
                    || localSales > 0 || rivalSales > 0 { return false }
        if history.count < Self.historyLimit, !history.isEmpty, history.first?.phase != .funded { return false }
        var prior: Notice?
        for event in history {
            guard event.at >= issued, event.at <= date, event.at >= (prior?.at ?? .zero),
                  (0...Self.salesLimit).contains(event.localSales), (0...Self.salesLimit).contains(event.rivalSales)
            else { return false }
            let from = prior?.phase
            if from == .watch || from == .reduced {
                guard prior?.at.addingDays(SettlementPlan.yearDays) == event.at else { return false }
            }
            if event.cause == .competition {
                guard event.rivalSales >= event.localSales + SettlementPlan.exportMargin else { return false }
            } else if event.cause == .shortage || event.cause == .surplus || event.cause == .recovery {
                guard event.rivalSales < event.localSales + SettlementPlan.exportMargin else { return false }
            } else if event.localSales != 0 || event.rivalSales != 0 { return false }
            switch (event.phase, event.cause) {
            case (.funded, .imports):
                if let from, from != .closed { return false }
            case (.fitting, .installation):
                if let from, from != .funded { return false }
            case (.operating, .opening):
                if let prior, from != .fitting || prior.at.addingDays(SettlementPlan.installationDays) != event.at { return false }
            case (.operating, .recovery):
                if let from, from != .watch && from != .reduced { return false }
            case (.watch, _), (.reduced, _), (.closed, _):
                guard [.competition, .shortage, .surplus].contains(event.cause) else { return false }
                if let prior {
                    let expected: Phase = event.phase == .watch ? .operating : event.phase == .reduced ? .watch : .reduced
                    guard from == expected, prior.at.addingDays(SettlementPlan.yearDays) <= event.at else { return false }
                }
            default: return false
            }
            prior = event
        }
        return true
    }
}
