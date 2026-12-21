import Foundation

/// A construction job is an ordinary one-allocation commission. Its load goes
/// straight to the work site. Only the final receipt enables production.
public struct StationProject: Codable, Equatable, Sendable, Identifiable {
    public struct Stage: Codable, Equatable, Sendable, Identifiable {
        public let name: String
        public let job: CommissionDefinition
        public let report: StoryMilestone
        public var id: CaptainCommission { job.id }

        package init(_ name: String, job: CommissionDefinition, report: StoryMilestone) {
            self.name = name
            self.job = job
            self.report = report
        }
    }

    public let id: String
    public let name: String
    public let station: StationID
    public let invitation: StoryMilestone
    public let stages: [Stage]
    public let production: ProductionLine
    public let export: FreightLane
    public var milestones: [StoryMilestone] { [invitation] + stages.map(\.report) }

    package init(id: String, name: String, station: StationID, invitation: StoryMilestone,
                 stages: [Stage], production: ProductionLine, export: FreightLane) {
        self.id = id
        self.name = name
        self.station = station
        self.invitation = invitation
        self.stages = stages
        self.production = production
        self.export = export
    }

    public func stage(for commission: CaptainCommission?) -> Stage? {
        guard let commission else { return nil }
        return stages.first { $0.id == commission }
    }

    func validate(in catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "Check the construction stages and production line for \(name).")
        guard !id.isEmpty, !stages.isEmpty, let registry = catalog.registry,
              registry.milestone(invitation.id) == invitation,
              Set(stages.map(\.id)).count == stages.count,
              let rules = catalog.stations[station]?.marketRules,
              rules[production.input] != nil, rules[production.output] != nil,
              production.input != production.output, production.inputMilliPerDay > 0,
              production.outputPerInput > 0,
              production.inputMilliPerDay <= Int.max / production.outputPerInput,
              export.origin == station, export.commodity == production.output else { throw invalid }
        var prior = invitation.id
        for stage in stages {
            guard stage.job.unlockedBy == prior, stage.job.limit == 1,
                  stage.job.lanes.allSatisfy({ $0.destination == station }),
                  registry.commission(stage.id) == stage.job,
                  stage.report.condition == .completed(stage.id),
                  registry.milestone(stage.report.id) == stage.report else { throw invalid }
            prior = stage.report.id
        }
    }
}

/// Dates, quantities and the actual amount paid survive both rotating ledgers.
/// The prefix of completed stages is the plant's only construction cursor.
public struct ProjectProgress: Codable, Equatable, Sendable {
    public struct Delivery: Codable, Equatable, Sendable {
        public let lane: FreightLaneID
        public let quantity: Int
        public let credits: Int
        public let at: GameTime
    }

    public let projectID: String
    public fileprivate(set) var deliveries: [Delivery] = []

    public func isComplete(_ project: StationProject) -> Bool {
        projectID == project.id && deliveries.count == project.stages.count
    }
}

extension GameCatalog {
    var standingLanes: [FreightLane] {
        freightLanes + industries.map(\.replacement) + projects.values.sorted { $0.id < $1.id }.map(\.export) +
            supplyPrograms.flatMap { [$0.successful, $0.alternate] } + settlementLanes
    }

    public func project(for offer: FreightOffer) -> StationProject? {
        guard let site = projects[offer.destination], site.stage(for: offer.commission) != nil else { return nil }
        return site
    }
}

extension MarketState {
    /// `holding` is room already promised to other signed freight here.
    func accepts(_ lane: FreightLane, commission: CaptainCommission?, catalog: GameCatalog, holding: Int = 0) -> Bool {
        guard lane.destination == station else { return false }
        if let plan = catalog.settlements[station], plan.construction.id == lane.id {
            return lane.origin == plan.construction.origin && lane.commodity == plan.construction.commodity &&
                lane.quantity == plan.construction.quantity && settlement?.phase == .funded
        }
        if let site = catalog.projects[station], let stage = site.stage(for: commission) {
            let index = project?.deliveries.count ?? 0
            return site.stages.indices.contains(index) && site.stages[index].id == stage.id &&
                stage.job.lanes.contains { $0.id == lane.id }
        }
        guard let rule = catalog.stations[station]?.marketRules[lane.commodity],
              let listing = listings[lane.commodity],
              let book = try? MarketPricing(rule: rule, listing: listing) else { return false }
        return Int128(book.warehouseRoom) >= Int128(lane.quantity) + Int128(max(0, holding))
    }

    mutating func build(_ site: StationProject, with offer: FreightOffer, credits: Int) {
        var progress = project ?? ProjectProgress(projectID: site.id)
        progress.deliveries.append(.init(lane: offer.lane.id, quantity: offer.quantity, credits: credits, at: lastUpdatedAt))
        project = progress
    }

    func operatingLine(in catalog: GameCatalog) -> ProductionLine? {
        if let plant = host(in: catalog) {
            let status = industry?.change.status ?? .operating
            let rate = plant.batchesMilliPerDay * status.percent / 100
            guard rate > 0 else { return nil }
            return ProductionLine(input: plant.input, output: plant.output, inputMilliPerDay: rate * plant.unitsIn,
                                  outputPerInput: plant.unitsOut, inputPerBatch: plant.unitsIn)
        }
        guard let site = catalog.projects[station], project?.isComplete(site) == true else { return nil }
        return site.production
    }
}

extension GameState {
    /// Match a construction receipt to the captain's permanent work and the
    /// dated handover letter, even after the voyage and news have rotated out.
    func checkProjects(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The station project and its delivery records disagree.")
        for (port, market) in markets {
            guard let site = catalog.projects[port] else {
                if market.project != nil { throw invalid }
                continue
            }
            guard let captain else { throw invalid }
            let records = market.project?.deliveries ?? []
            guard records.isEmpty || captain.received(site.invitation.id), records.count <= site.stages.count,
                  market.project.map({ $0.projectID == site.id && !$0.deliveries.isEmpty }) ?? true else { throw invalid }
            guard records.reduce(Int128(0), { $0 + Int128($1.credits) }) <= Int128(ledger.cash.deliveries) else {
                throw invalid
            }
            var previous = captain.log.first(where: { $0.id == site.invitation.id })?.at ?? captain.issued
            for (index, stage) in site.stages.enumerated() {
                let built = records.indices.contains(index)
                guard captain.completed(stage.id) == (built ? 1 : 0) else { throw invalid }
                if built {
                    let receipt = records[index]
                    guard receipt.at > previous, receipt.at <= currentTime, receipt.quantity > 0, receipt.credits > 0,
                          captain.work[receipt.lane]?.route.commission == stage.id,
                          captain.log.contains(where: { $0.id == stage.report.id && $0.at == receipt.at }) else { throw invalid }
                    if let voyage = ledger.voyages.first(where: {
                        $0.manifest.contract?.commission == stage.id && !$0.contractLate
                    }) {
                        guard voyage.journey.arrivesAt == receipt.at, voyage.manifest.contract?.lane.id == receipt.lane,
                              voyage.manifest.contract?.quantity == receipt.quantity,
                              voyage.contractPayment == receipt.credits else { throw invalid }
                    }
                    previous = receipt.at
                }
            }
            if market.operatingLine(in: catalog) == nil {
                guard captain.work[site.export.id] == nil, activeJourney?.manifest.contract?.lane.id != site.export.id,
                      !board.offers.contains(where: { $0.lane.id == site.export.id }) else { throw invalid }
            }
        }
        if let offer = activeJourney?.manifest.contract, catalog.project(for: offer) != nil {
            guard markets[offer.destination]?.accepts(offer.lane, commission: offer.commission, catalog: catalog) == true
            else { throw invalid }
        }
    }
}
