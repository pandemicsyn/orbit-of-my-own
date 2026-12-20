extension GameCatalog {
    var settlementLanes: [FreightLane] {
        settlements.values.sorted { $0.id < $1.id }.flatMap(\.lanes)
    }

    public func construction(for lane: FreightLane) -> SettlementPlan? {
        guard let plan = settlements[lane.destination], plan.construction.id == lane.id else { return nil }
        return plan
    }
}

extension MarketState {
    /// An independent tenant and the host share tooling, but each has its own
    /// workforce and order book. Advance the common stocks exactly once.
    func host(in catalog: GameCatalog) -> IndustrySite? {
        if let existing = industrySite(in: catalog) { return existing }
        guard let progress = settlement, progress.phase.shifts > 0,
              let host = catalog.settlements[station]?.parent else { return nil }
        return catalog.industries.first { $0.id == host }
    }

    func shift(in catalog: GameCatalog) -> ProductionLine? {
        guard let progress = settlement, progress.phase.shifts > 0,
              let plan = catalog.settlements[station] else { return nil }
        let line = plan.recipe
        let batches = (line.inputMilliPerDay / line.inputPerBatch) * progress.phase.shifts / 100
        return ProductionLine(input: line.input, output: line.output, inputMilliPerDay: batches * line.inputPerBatch,
                              outputPerInput: line.outputPerInput, inputPerBatch: line.inputPerBatch)
    }

    func residents(in catalog: GameCatalog) -> Int {
        guard let progress = settlement, let plan = catalog.settlements[station] else { return 0 }
        return plan.residents * progress.phase.shifts / 100
    }

    /// A long strike or a flood of imports can put an idle shop under
    /// pressure without a player trade. Find the first bad midnight in the
    /// very same physical production run as a watch or a market quote.
    /// No annual polling is needed once a warehouse reaches steady state.
    func firstStrain(through date: GameTime, catalog: GameCatalog, reservation: WarehouseHolds,
                     events: [WorldEvent]) throws -> GameTime? {
        guard settlement?.phase == .operating, settlement?.nextReview == nil,
              lastUpdatedAt.elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds < date.elapsedSeconds / CoreLoopCommandHandler.gameDaySeconds,
              let plan = catalog.settlements[station], let rules = catalog.stations[station]?.marketRules,
              let source = rules[plan.recipe.input], let storage = rules[plan.recipe.output],
              let line = productionLines(in: catalog).first(where: { $0.output == plan.recipe.output })
        else { return nil }
        var first: GameTime?
        var probe = self
        _ = try probe.advanceIndustry(through: date, catalog: catalog, reservation: reservation, events: events) { at, item, stock in
            guard first == nil else { return }
            if (item == line.input && stock.stock < source.targetStock / 12) ||
               (item == line.output && stock.stock >= storage.storageCapacity * 9 / 10) {
                first = at
            }
        }
        return first
    }

    mutating func review(_ plan: SettlementPlan, in catalog: GameCatalog) throws {
        guard let warehouse = catalog.stations[station]?.marketRules, var progress = settlement,
              let source = listings[plan.recipe.input], let product = listings[plan.recipe.output],
              let reserve = warehouse[plan.recipe.input], let space = warehouse[plan.recipe.output] else {
            throw CommandRejection.arithmetic
        }
        let pressure: SettlementProgress.Cause?
        if progress.rivalSales >= progress.localSales + SettlementPlan.exportMargin { pressure = .competition }
        else if source.stock < reserve.targetStock / 12 { pressure = .shortage }
        else if product.stock >= space.storageCapacity * 9 / 10 { pressure = .surplus }
        else { pressure = nil }
        progress.review(at: lastUpdatedAt, pressure: pressure)
        settlement = progress
    }
}

extension GameState {
    /// Evidence is limited to the paid, inbound portion of a load and the
    /// shortfall immediately BEFORE it arrived. Buying and reselling at one
    /// dock, surrendering goods or filling a construction site earns nothing.
    mutating func recordImport(_ item: CommodityID, units: Int, on journey: ActiveJourney,
                               before: MarketState, catalog: GameCatalog) {
        guard !journey.manifest.sponsored else { return }
        recordImport(item, units: units, from: journey.origin, at: journey.destination,
                     departedAt: journey.departedAt, arrivedAt: journey.arrivesAt, before: before, catalog: catalog)
    }

    /// Through freight is evidence from the port where it was signed, not
    /// from the last intermediate dock.
    mutating func recordImport(_ item: CommodityID, units: Int, from origin: StationID, at port: StationID,
                               departedAt: GameTime, arrivedAt: GameTime,
                               before: MarketState, catalog: GameCatalog) {
        guard captain != nil, origin != port, units > 0,
              let target = catalog.stations[port]?.marketRules[item]?.targetStock,
              let listing = before.listings[item] else { return }
        let shortfall = min(units, listing.shortfall(to: target))
        if catalog.settlements[port]?.recipe.output == item {
            markets[port]?.settlement?.scheduleReview(at: currentTime)
        }
        if let plan = catalog.settlements[port], item == plan.evidence, shortfall > 0 {
            var progress = before.settlement ?? SettlementProgress(id: plan.id)
            progress.credit(shortfall, arrived: arrivedAt, at: currentTime, plan: plan)
            if progress.since != nil && progress.phase.shifts == 0 { markets[port]?.settlement = progress }
        }
        guard shortfall > 0, let plan = catalog.settlements[origin], item == plan.recipe.output,
              port == plan.export.destination, var home = markets[origin]?.settlement, home.phase.shifts > 0,
              let installation = home.built, departedAt >= installation.at.addingDays(SettlementPlan.installationDays),
              arrivedAt.addingDays(SettlementPlan.yearDays) > currentTime else { return }
        home.localSales = min(SettlementProgress.salesLimit, home.localSales + shortfall)
        home.scheduleReview(at: currentTime)
        markets[origin]?.settlement = home
        if var rival = markets[plan.rival]?.settlement, rival.phase.shifts > 0 {
            rival.rivalSales = min(SettlementProgress.salesLimit, rival.rivalSales + shortfall)
            rival.scheduleReview(at: currentTime)
            markets[plan.rival]?.settlement = rival
        }
    }

    /// The signed manifest bypasses this check at arrival. Substituted
    /// imports come back when the local shop can no longer cover both shifts.
    func settlementWithdrawal(_ lane: FreightLane, catalog: GameCatalog) -> String? {
        if let plan = catalog.settlements[lane.destination] {
            let phase = markets[lane.destination]?.settlement?.phase ?? .prospect
            if lane.id == plan.construction.id && phase != .funded {
                return "\(plan.name) has no open installation order."
            }
            if lane.id == plan.canteen?.id && phase.shifts == 0 {
                return "\(plan.name) has closed its canteen."
            }
            if lane.id == plan.feed.id && phase.shifts == 0 {
                return "\(plan.name) is off shift. Its feed order has closed."
            }
            if phase.shifts == 100 && plan.substitutes.contains(lane.id) {
                return "\(plan.name) now supplies this order locally."
            }
        }
        for port in [lane.origin, lane.destination] {
            if let plan = catalog.settlements[port], plan.bulkLanes.contains(where: { $0.id == lane.id }),
               markets[port]?.settlement?.phase.shifts != 100 {
                return "\(plan.name) needs both shifts to handle a bulk order."
            }
        }
        if let plan = catalog.settlements[lane.origin], lane.id == plan.export.id,
           (markets[lane.origin]?.settlement?.phase.shifts ?? 0) == 0 {
            return "\(plan.name) is off shift. Its export order has closed."
        }
        return nil
    }

    func crewCall(to port: StationID, catalog: GameCatalog) -> String? {
        guard let plan = catalog.settlements[port], let phase = markets[port]?.settlement?.phase else { return nil }
        switch phase {
        case .fitting: return "\(plan.name) · installation crew"
        case .operating, .watch: return "\(plan.name) · shift technicians"
        case .prospect, .funded, .reduced, .closed: return nil
        }
    }

    func transfers(from port: StationID, catalog: GameCatalog) -> String? {
        guard let plan = catalog.settlements[port], let progress = markets[port]?.settlement,
              progress.phase == .reduced || progress.phase == .closed, let last = progress.history.last,
              currentTime < last.at.addingDays(180) else { return nil }
        return "\(plan.name) · crew transfers"
    }
}
