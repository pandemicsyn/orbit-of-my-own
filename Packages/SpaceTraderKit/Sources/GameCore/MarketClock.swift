import Foundation

extension GameState {
    /// Sample the actual exchange at each close and at five-day intervals
    /// during a breakthrough's first run. A large wait takes the same dated
    /// readings as single ticks. A full warehouse records a missing bid.
    private mutating func advanceStock(to time: GameTime, catalog: GameCatalog) throws {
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
            _ = try market.advanced(to: market.lastUpdatedAt, catalog: catalog, reservation: activeJourney?.manifest.contract)
        }
    }

    private mutating func integrateStock(to time: GameTime, catalog: GameCatalog) throws {
        guard time >= currentTime else { throw CommandRejection(.invalidState, "A market cannot run backward.") }
        try checkMarketNetwork(catalog: catalog)
        let events = liveEvents
        if !orders.watches.isEmpty { try sampleWatches(to: time, events: events, catalog: catalog) }
        for (id, market) in markets {
            markets[id] = try market.advanced(
                to: time, catalog: catalog, reservation: activeJourney?.manifest.contract, events: events
            )
        }
        currentTime = time
    }

    /// At each bulletin, the editor sees inventories as of that timestamp.
    /// An intercept at exactly the same instant is credited before issuance.
    mutating func advanceMarkets(to time: GameTime, catalog: GameCatalog) throws {
        if !catalog.stories.isEmpty {
            var checkpoints: [CalendarCheckpoint] = []
            while let stamp = world?.nextAnnouncement, stamp <= time {
                if stamp == activeJourney?.arrivesAt { break }
                try advanceStock(to: stamp, catalog: catalog)
                if !isTravelling, let calendar = world, calendar.index.isMultiple(of: WorldCalendar.cycle),
                   time.elapsedSeconds - stamp.elapsedSeconds > 2 * WorldCalendar.cycleSeconds {
                    skipRepeatedCycles(through: time, calendar: calendar, checkpoints: &checkpoints)
                }
                publish(catalog: catalog)
            }
        }
        try advanceStock(to: time, catalog: catalog)
    }

    private mutating func publish(catalog: GameCatalog) {
        guard !catalog.stories.isEmpty, var calendar = world, calendar.nextAnnouncement == currentTime else { return }
        calendar.issue(in: self, catalog: catalog)
        world = calendar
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
        // Response orders carry their own clock and can open mid-board.
        if world != nil {
            var latest = board
            latest.refreshCalls(in: self)
            board = latest
        }
    }

    /// Local supply has already moved for this midnight. Credit the locked
    /// terms exactly once at the intercept, then publish the next board.
    mutating func settle(_ journey: ActiveJourney, catalog: GameCatalog) throws {
        guard var ship = player.ownedShips[journey.ship], var market = markets[journey.destination],
              currentTime == journey.arrivesAt, market.lastUpdatedAt == currentTime else {
            throw CommandRejection(.invalidState, "Missing ship or destination at arrival.")
        }
        let flown = try checkedCredits(Int128(catalog.checkedVolume(of: ship)) + Int128(journey.manifest.sealedUnits))
        var receipt = VoyageReceipt(journey: journey)
        if let sale = try market.deliver(journey.manifest.contract, from: &ship, catalog: catalog) {
            try receipt.record(sale)
            if let order = journey.manifest.contract, let id = order.eventID {
                guard let index = world?.history.firstIndex(where: { $0.id == id }) else {
                    throw CommandRejection(.invalidState, "The response fund is missing from the wire.")
                }
                receipt.response = try world?.history[index].deliver(order, at: currentTime)
            }
            if let registry = catalog.registry, let order = journey.manifest.contract {
                try captain?.delivered(order, at: currentTime, repaired: (receipt.response?.daysSaved ?? 0) > 0, registry: registry)
            }
            ledger.completedJobs = try checkedCredits(Int128(ledger.completedJobs) + 1)
        }
        player.credits = try checkedCredits(Int128(player.credits) + Int128(receipt.deliveryPayment))
        ledger.cash.deliveries = try checkedCredits(Int128(ledger.cash.deliveries) + Int128(receipt.deliveryPayment))
        let cargo = journey.manifest.cargo.map(\.commodity)
        let relevant = world?.history.filter { event in
            event.id == journey.manifest.contract?.eventID ||
                (event.endsAt > journey.departedAt && event.impacts.contains {
                    $0.station == journey.destination && cargo.contains($0.commodity) && event.begins($0) < currentTime
                })
        }.map(\.headline) ?? []
        if !relevant.isEmpty { receipt.marketNews = relevant }
        let previousCondition = ship.condition
        try ship.logArrival(receipt, volume: flown)
        receipt.inspection = .init(name: ship.displayName, registration: ship.registration,
                                   condition: ship.condition, wear: previousCondition - ship.condition)
        ledger.add(receipt, owned: Set(player.ownedShips.keys))
        markets[journey.destination] = market
        player.ownedShips[ship.id] = ship
        player.currentStation = journey.destination
        if let registry = catalog.registry { captain?.visit(journey.destination, at: currentTime, registry: registry) }
        activeJourney = nil
        if world == nil, !catalog.stories.isEmpty, !cargo.isEmpty || journey.manifest.sponsored {
            world = WorldCalendar(epoch: currentTime, seed: worldSeed ?? UInt64(currentTime.elapsedSeconds))
        }
        publish(catalog: catalog)
        board = .posted(for: self, catalog: catalog)
    }
}
