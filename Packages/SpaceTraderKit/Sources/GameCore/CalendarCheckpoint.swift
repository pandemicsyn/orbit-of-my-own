/// The normal offline limit is a year. A simulation or an imported clock
/// can span billions of editions. Only skip whole, proven repetitions with
/// no journey in progress. Ordinary play never allocates a checkpoint.
struct CalendarCheckpoint {
    let date: GameTime
    let index: Int
    let listings: [StationID: [CommodityID: MarketListing]]
    let history: [WorldEvent]
    let projects: [StationID: ProjectProgress]
    let settlements: [StationID: SettlementProgress]
    let supply: [SupplyDecision]
    let campaigns: [CampaignRun]

    init(state: GameState, calendar: WorldCalendar) {
        date = state.currentTime
        index = calendar.index
        listings = state.markets.mapValues(\.listings)
        projects = state.markets.compactMapValues(\.project)
        settlements = state.markets.compactMapValues(\.settlement)
        supply = state.supplyDecisions
        campaigns = state.campaigns
        history = calendar.history.map { $0.marketCopy(offset: -state.currentTime.elapsedSeconds) }
    }
}

private extension WorldEvent {
    /// Only physical effects, past story choices and relative dates can
    /// affect another issuance. Unsigned orders move no money or inventory.
    func marketCopy(offset: Int64) -> Self {
        func moved(_ time: GameTime) -> GameTime {
            GameTime(elapsedSeconds: time.elapsedSeconds + offset)
        }
        let date = moved(announcedAt)
        return Self(
            id: "wire.\(kind.rawValue).\(date.elapsedSeconds)", source: source, supplyProgram: supplyProgram,
            kind: kind, scope: scope, headline: headline,
            report: report, update: update, resolution: resolution, intensity: intensity, announcedAt: date,
            startsAt: moved(startsAt), recoversAt: moved(recoversAt), endsAt: moved(endsAt), impacts: impacts
        )
    }
}

extension GameState {
    mutating func skipRepeatedCycles(
        through target: GameTime, calendar: WorldCalendar, checkpoints: inout [CalendarCheckpoint]
    ) {
        guard !markets.values.contains(where: { $0.settlement?.nextReview != nil }) else { return }
        let current = CalendarCheckpoint(state: self, calendar: calendar)
        guard let past = checkpoints.last(where: {
            $0.listings == current.listings && $0.history == current.history &&
            $0.settlements == current.settlements && $0.projects == current.projects && $0.supply == current.supply && $0.campaigns == current.campaigns
        }) else {
            checkpoints.append(current)
            return
        }
        let span = current.date.elapsedSeconds - past.date.elapsedSeconds
        guard span > 0, current.history.count == 24,
              current.history.allSatisfy({ $0.announcedAt.elapsedSeconds >= -span }) else { return }
        // Always play the last full repetition. That rebuilds every visible
        // offer from the actual orbital geometry, including its exact fuel bill.
        let repeats = (target.elapsedSeconds - current.date.elapsedSeconds) / span - 1
        guard repeats > 0 else { return }
        currentTime.elapsedSeconds += repeats * span
        world?.index += Int(repeats) * (current.index - past.index)
        world?.history = current.history.map { $0.marketCopy(offset: currentTime.elapsedSeconds) }
        for port in markets.keys { markets[port]?.lastUpdatedAt = currentTime }
    }
}
