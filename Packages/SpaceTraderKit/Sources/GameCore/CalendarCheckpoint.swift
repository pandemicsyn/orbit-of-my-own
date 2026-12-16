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

private extension CalendarCheckpoint {
    /// A strike can recur every cycle. Compare its inspections by distance
    /// from this edition, while leaving the captain's actual construction
    /// and first-opening dates anchored to their original year.
    func matchesSettlementClocks(_ past: Self) -> Bool {
        let span = date.elapsedSeconds - past.date.elapsedSeconds
        guard past.settlements.count == settlements.count else { return false }
        return settlements.allSatisfy { port, current in
            guard let previous = past.settlements[port] else { return false }
            return current == previous.shiftedInspections(by: span, movingLog: previous.history != current.history)
        }
    }
}

private extension SettlementProgress {
    func shiftedInspections(by delta: Int64, movingLog: Bool) -> Self {
        func shifted(_ time: GameTime) -> GameTime {
            .init(elapsedSeconds: Int64(clamping: Int128(time.elapsedSeconds) + Int128(delta)))
        }
        var progress = self
        progress.nextReview = nextReview.map(shifted)
        if movingLog {
            progress.history = history.map {
                Notice(at: shifted($0.at), phase: $0.phase, cause: $0.cause,
                       localSales: $0.localSales, rivalSales: $0.rivalSales)
            }
        }
        return progress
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
        let current = CalendarCheckpoint(state: self, calendar: calendar)
        guard let past = checkpoints.last(where: {
            $0.listings == current.listings && $0.history == current.history &&
            $0.projects == current.projects && $0.supply == current.supply && $0.campaigns == current.campaigns &&
            current.matchesSettlementClocks($0)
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
        let skipped = repeats * span
        for (port, status) in current.settlements {
            let repeatsLog = past.settlements[port]?.history != status.history
            markets[port]?.settlement = status.shiftedInspections(by: skipped, movingLog: repeatsLog)
        }
        currentTime.elapsedSeconds += skipped
        world?.index += Int(repeats) * (current.index - past.index)
        world?.history = current.history.map { $0.marketCopy(offset: currentTime.elapsedSeconds) }
        for port in markets.keys { markets[port]?.lastUpdatedAt = currentTime }
    }
}
