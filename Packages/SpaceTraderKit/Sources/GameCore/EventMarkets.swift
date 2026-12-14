import Foundation

public extension WorldEvent {
    /// Net change to daily supply in thousandths. A positive value adds stock.
    /// Recovery tapers in two stages. Strategic cell reserves are released
    /// after a flare and the strike's blocked traffic resumes at once.
    func flow(_ impact: MarketImpact, at time: GameTime) -> Int {
        let start = begins(impact)
        guard time >= start, time < endsAt else { return 0 }
        let net = impact.supply - impact.demand
        if time < recoversAt {
            guard impact.batch != 0, time < start.addingDays(45) else { return net }
            // Put the rounding remainder into the last day, even for a
            // negative batch. The first run then totals exactly the order.
            let total = impact.batch * 1_000
            return net + total / 45 + (time >= start.addingDays(44) ? total % 45 : 0)
        }
        let firstHalf = (time.elapsedSeconds - recoversAt.elapsedSeconds) < (endsAt.elapsedSeconds - recoversAt.elapsedSeconds) / 2
        if kind == .storm { return -net / (firstHalf ? 2 : 4) }
        return net / (firstHalf ? 2 : 4)
    }
}

extension MarketImpact {
    /// Convert the net movement into the same production / consumption rule
    /// used by the exchange. Negative supply first shuts off existing output.
    func adjusted(_ rule: MarketRule, during event: WorldEvent, at time: GameTime) -> MarketRule {
        let change = event.flow(self, at: time)
        guard change != 0 else { return rule }
        var result = rule
        let lost = supply < 0 ? min(rule.productionMilliPerDay, max(0, -change)) : 0
        result.productionMilliPerDay += max(0, change) - lost
        result.consumptionMilliPerDay += max(0, -change) - lost
        return result
    }
}

extension MarketState {
    /// Split only the affected listing at changes in flow. Each piece counts
    /// absolute midnights over (start, end], so an extra tick at a forecast,
    /// reopening or phase boundary is a no-op.
    func advanceListing(
        _ listing: MarketListing, item: CommodityID, rule: MarketRule, reserved: Int,
        to time: GameTime, events: [WorldEvent],
        sample: ((GameTime, MarketListing) -> Void)? = nil
    ) throws -> MarketListing {
        var result = listing
        var cursor = lastUpdatedAt
        let day = CoreLoopCommandHandler.gameDaySeconds
        func integrate(to boundary: GameTime, rule: MarketRule, carriers: Bool = true) throws {
            let until = min(boundary, time)
            guard until > cursor else { return }
            let count = until.elapsedSeconds / day - cursor.elapsedSeconds / day
            if count > 0 {
                let book = try MarketPricing(rule: rule, listing: result)
                let startDay = cursor.elapsedSeconds / day
                let reading = sample.map { observe in
                    { (offset: Int64, value: MarketListing) in
                        observe(GameTime(elapsedSeconds: (startDay + offset) * day), value)
                    }
                }
                result = try book.advanced(days: count, reserved: reserved, carriers: carriers, sample: reading)
            }
            cursor = until
        }
        // A system-wide change can coincide with a single local one.
        // Merge their boundaries first, then apply both rates to the same
        // inventory. Advancing the two reports separately would lose one.
        var changes: [(WorldEvent, MarketImpact)] = []
        var boundaries: [GameTime] = []
        for event in events where event.endsAt > cursor && event.startsAt < time {
            guard let impact = event.impacts.first(where: { $0.station == station && $0.commodity == item }) else { continue }
            let start = event.begins(impact)
            guard start < time else { continue }
            changes.append((event, impact))
            let half = GameTime(elapsedSeconds: event.recoversAt.elapsedSeconds +
                                (event.endsAt.elapsedSeconds - event.recoversAt.elapsedSeconds) / 2)
            boundaries += [start, event.recoversAt, half, event.endsAt]
            if impact.batch != 0 { boundaries += [start.addingDays(44), start.addingDays(45)] }
        }
        for end in boundaries.sorted() where end > cursor && cursor < time {
            var effective = rule
            var carriers = true
            for (event, impact) in changes {
                effective = impact.adjusted(effective, during: event, at: cursor)
                if event.kind == .strike && event.phase(at: cursor) == .active { carriers = false }
            }
            try integrate(to: end, rule: effective, carriers: carriers)
        }
        try integrate(to: time, rule: rule)
        return result
    }
}

public extension GameState {
    /// A read-only projection for the wire and route screen. Unpublished
    /// editions are deliberately excluded from every player-facing quote.
    func projectedPricing(
        at station: StationID, for commodity: CommodityID, on date: GameTime, catalog: GameCatalog
    ) throws -> MarketPricing {
        guard date >= currentTime, let market = markets[station],
              let rule = catalog.stations[station]?.marketRules[commodity] else { throw CommandRejection.arithmetic }
        var forecast = market
        var events = liveEvents
        if let flight = activeJourney, flight.arrivesAt <= date, let order = flight.manifest.contract {
            // A delivery can reopen a regional route for other ports too.
            // Advance to the intercept before moving the recovery boundary.
            forecast = try market.advanced(to: flight.arrivesAt, catalog: catalog, reservation: order, events: events)
            if flight.destination == station {
                guard var ship = player.ownedShips[flight.ship] else { throw CommandRejection.arithmetic }
                _ = try forecast.deliver(order, from: &ship, catalog: catalog)
            }
            if let id = order.eventID,
               let index = events.firstIndex(where: { $0.id == id }), flight.arrivesAt <= order.dueAt {
                _ = try events[index].deliver(order, at: flight.arrivesAt)
            }
        }
        forecast = try forecast.advanced(
            to: date, catalog: catalog,
            reservation: activeJourney.flatMap { date < $0.arrivesAt ? $0.manifest.contract : nil },
            events: events
        )
        guard let listing = forecast.listings[commodity] else { throw CommandRejection.arithmetic }
        let effective = rule.adjusted(at: station, for: commodity, on: date, events: events)
        return try MarketPricing(rule: effective, listing: listing)
    }
}

extension MarketRule {
    func adjusted(at port: StationID, for item: CommodityID, on date: GameTime, events: [WorldEvent]) -> Self {
        var effective = self
        for event in events where event.startsAt <= date && date < event.endsAt {
            if let impact = event.impacts.first(where: { $0.station == port && $0.commodity == item }) {
                effective = impact.adjusted(effective, during: event, at: date)
            }
        }
        return effective
    }
}

public struct ResearchBid: Sendable, Equatable, Identifiable {
    public let day: Int
    public let date: GameTime
    public let bid: Int?
    public let recorded: Bool
    public var id: Int { day }
}

public extension GameState {
    /// Past samples are immutable. Future samples use only conditions the
    /// captain can see, including a signed shipment already in transit.
    func firstRun(of event: WorldEvent, at item: MarketImpact, catalog: GameCatalog) -> [ResearchBid] {
        guard event.kind.isBreakthrough, let edition = world?.history.first(where: { $0.id == event.id }),
              let impact = edition.impacts.first(where: { $0.station == item.station && $0.commodity == item.commodity })
        else { return [] }
        return WorldEvent.firstRunDays.enumerated().map { index, day in
            let date = edition.begins(impact).addingDays(day)
            let past = impact.firstRunBids.indices.contains(index)
            let price = past ? impact.firstRunBids[index] :
                try? projectedPricing(at: item.station, for: item.commodity, on: date, catalog: catalog).bid
            return ResearchBid(day: day, date: date, bid: price, recorded: past)
        }
    }
}
