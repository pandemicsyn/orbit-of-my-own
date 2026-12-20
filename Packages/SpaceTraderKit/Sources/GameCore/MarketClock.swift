import Foundation

extension GameState {
    private mutating func advanceStock(to time: GameTime, catalog: GameCatalog) throws {
        if !catalog.stories.isEmpty { try beginCampaigns(catalog: catalog) }
        while let boundary = nextCampaignBoundary(catalog: catalog), boundary <= time {
            try advanceReadings(to: boundary, catalog: catalog)
            expireSupply()
            try updateCampaigns(catalog: catalog)
        }
        try advanceReadings(to: time, catalog: catalog)
    }

    /// Sample the actual exchange at each close and at five-day intervals
    /// during a breakthrough's first run. A large wait takes the same dated
    /// readings as single ticks. A full warehouse records a missing bid.
    private mutating func advanceReadings(to time: GameTime, catalog: GameCatalog) throws {
        while currentTime < time, let stamp = nextReading, stamp <= time {
            try integrateStock(to: stamp, catalog: catalog)
            guard var calendar = world else { break }
            for i in calendar.history.indices {
                let event = calendar.history[i]
                guard event.endsAt == stamp || (event.kind.isBreakthrough && event.endsAt > stamp) else { continue }
                for (j, item) in event.impacts.enumerated() where event.nextSample(item) == stamp {
                    let bid = try pricing(at: item.station, for: item.commodity, catalog: catalog).bid
                    if event.endsAt == stamp {
                        calendar.history[i].impacts[j].closingBid = bid
                    } else {
                        calendar.history[i].impacts[j].firstRunBids.append(bid)
                    }
                }
            }
            world = calendar
        }
        try integrateStock(to: time, catalog: catalog)
    }

    private var nextReading: GameTime? {
        liveEvents.compactMap { event in
            event.kind.isBreakthrough ? event.impacts.map(event.nextSample).min() : event.endsAt
        }.min()
    }

    private func checkMarketNetwork(catalog: GameCatalog) throws {
        guard currentTime >= .zero, Set(markets.keys) == Set(catalog.stations.keys),
              markets.allSatisfy({ $0.key == $0.value.station && $0.value.lastUpdatedAt <= currentTime }) else {
            throw CommandRejection(.invalidState, "A market or date is missing from the system.")
        }
    }

    /// Validate a zero-day step at each warehouse's own checkpoint. This
    /// checks inventory, pricing and reserved space without sampling a watch,
    /// applying an event or advancing a single listing.
    func checkWarehouses(catalog: GameCatalog) throws {
        try checkMarketNetwork(catalog: catalog)
        for market in markets.values {
            _ = try market.advanced(to: market.lastUpdatedAt, catalog: catalog,
                                    reservation: warehouseHolds(through: market.lastUpdatedAt))
        }
    }

    private mutating func integrateStock(to time: GameTime, catalog: GameCatalog) throws {
        guard time >= currentTime else { throw CommandRejection(.invalidState, "A market cannot run backward.") }
        try checkMarketNetwork(catalog: catalog)
        // Signed buyer space ends exactly at a deadline. Stop there so a
        // single offline step and many foreground ticks hold the same room.
        while let deadline = nextHoldExpiry(after: currentTime, before: time) {
            try advanceWarehouses(to: deadline, events: liveEvents, catalog: catalog)
            currentTime = deadline
        }
        try advanceWarehouses(to: time, events: liveEvents, catalog: catalog)
        currentTime = time
        releaseLapsedConsignments()
    }

    /// At each bulletin, the editor sees inventories as of that timestamp.
    /// An intercept at exactly the same instant is credited before issuance.
    mutating func advanceMarkets(to time: GameTime, catalog: GameCatalog) throws {
        if !catalog.stories.isEmpty {
            var checkpoints: [CalendarCheckpoint] = []
            while let stamp = world?.nextAnnouncement, stamp <= time {
                if stamp == activeJourney?.arrivesAt { break }
                try advanceStock(to: stamp, catalog: catalog)
                expireSupply()
                if !isTravelling, pendingCommission == nil, queuedEpisode == nil, master?.automatic != true,
                   nextCampaignBoundary(catalog: catalog) == nil,
                   let calendar = world, calendar.index.isMultiple(of: WorldCalendar.cycle),
                   time.elapsedSeconds - stamp.elapsedSeconds > 2 * WorldCalendar.cycleSeconds {
                    skipRepeatedCycles(through: time, calendar: calendar, checkpoints: &checkpoints)
                }
                try publish(catalog: catalog)
            }
        }
        try advanceStock(to: time, catalog: catalog)
        expireSupply()
    }

    mutating func publish(catalog: GameCatalog) throws {
        guard !catalog.stories.isEmpty, var calendar = world, calendar.nextAnnouncement == currentTime else { return }
        var reserved: WorldStory?
        if let item = pendingCommission, item.edition <= calendar.index {
            guard item.edition == calendar.index, item.date == currentTime else {
                throw CommandRejection(.invalidState, "The Wire missed a reserved edition.")
            }
            reserved = try item.definition(in: catalog)
        }
        if reserved == nil { reserved = try scheduledEpisode(in: calendar, catalog: catalog) }
        calendar.issue(in: self, catalog: catalog, reserved: reserved)
        if let reserved, calendar.history.first?.source != reserved.source {
            throw CommandRejection(.invalidState, "A reserved bulletin could not be published.")
        }
        world = calendar
        recordEpisode(in: calendar)
        if let event = calendar.history.first, event.announcedAt == currentTime {
            if let reserved, event.source == reserved.source,
               let index = commissions?.firstIndex(where: { $0.source == event.source }) {
                commissions?[index].receipt.status = .announced
            }
            registerSupplierCall(event, catalog: catalog)
        }
    }

    /// Unaccepted offers consume no stock. Jump straight to the last posting
    /// crossed by a long wait, using inventory at that instant, then finish
    /// the remaining days. This also keeps very large offline steps bounded.
    mutating func advanceDock(to time: GameTime, catalog: GameCatalog) throws {
        let posted = board.postedAt ?? currentTime
        guard posted >= .zero, posted <= currentTime, time >= currentTime else { throw CommandRejection.arithmetic }
        let elapsed = time.elapsedSeconds - posted.elapsedSeconds
        let stamp = GameTime(elapsedSeconds: time.elapsedSeconds - elapsed % FreightBoard.interval)
        if board.postedAt == nil || stamp > posted {
            try advanceMarkets(to: stamp, catalog: catalog)
            board = .posted(for: self, catalog: catalog)
        }
        if currentTime != time || markets.values.contains(where: { $0.lastUpdatedAt != time }) {
            try advanceMarkets(to: time, catalog: catalog)
        }
        // A new production shift can retire work between board postings.
        // Keep the posted time and terms of every unaffected quote.
        var latest = board
        if !catalog.settlements.isEmpty {
            latest.offers.removeAll { settlementWithdrawal($0.lane, catalog: catalog) != nil }
        }
        if world != nil { latest.refreshCalls(in: self) }
        board = latest
    }
}
