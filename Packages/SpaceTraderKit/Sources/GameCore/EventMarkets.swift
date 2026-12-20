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

/// A local event and a system event can overlap. Split a run only when
/// either changes rate, including the last-day remainder of a breakthrough.
struct MarketTimeline {
    private let rule: MarketRule
    private var changes: [(WorldEvent, MarketImpact)] = []
    private(set) var boundaries: [GameTime] = []

    init(at station: StationID, item: CommodityID, rule: MarketRule, events: [WorldEvent]) {
        self.rule = rule
        for event in events {
            guard let impact = event.impacts.first(where: { $0.station == station && $0.commodity == item }) else { continue }
            changes.append((event, impact))
            let start = event.begins(impact)
            let half = GameTime(elapsedSeconds: event.recoversAt.elapsedSeconds +
                                (event.endsAt.elapsedSeconds - event.recoversAt.elapsedSeconds) / 2)
            boundaries += [start, event.recoversAt, half, event.endsAt]
            if impact.batch != 0 { boundaries += [start.addingDays(44), start.addingDays(45)] }
        }
    }

    func conditions(at time: GameTime) -> (rule: MarketRule, carriers: Bool) {
        var effective = rule
        var carriers = true
        for (event, impact) in changes {
            effective = impact.adjusted(effective, during: event, at: time)
            if event.kind == .strike && event.phase(at: time) == .active { carriers = false }
        }
        return (effective, carriers)
    }
}

extension MarketState {
    func advanceListing(
        _ listing: MarketListing, item: CommodityID, rule: MarketRule, reserved: Int,
        to time: GameTime, events: [WorldEvent], sample: StockSample? = nil
    ) throws -> MarketListing {
        let timeline = MarketTimeline(at: station, item: item, rule: rule, events: events)
        var result = listing
        var cursor = lastUpdatedAt
        let day = CoreLoopCommandHandler.gameDaySeconds
        for end in (timeline.boundaries + [time]).sorted() where end > cursor && end <= time {
            let startDay = cursor.elapsedSeconds / day
            let count = end.elapsedSeconds / day - startDay
            let rates = timeline.conditions(at: cursor)
            let book = try MarketPricing(rule: rates.rule, listing: result)
            let reading = sample.map { observe in
                { (offset: Int64, value: MarketListing) in
                    observe(GameTime(elapsedSeconds: (startDay + offset) * day), item, value)
                }
            }
            result = try book.advanced(days: count, reserved: reserved, carriers: rates.carriers, sample: reading)
            cursor = end
        }
        return result
    }
}

public extension GameState {
    /// A read-only projection for the wire and route screen. Unpublished
    /// editions are deliberately excluded from every player-facing quote.
    func projectedPricing(
        at station: StationID, for commodity: CommodityID, on date: GameTime, catalog: GameCatalog
    ) throws -> MarketPricing {
        guard date >= currentTime, let market = markets[station] else { throw CommandRejection.arithmetic }
        // A signed job may change ownership or competitive sales at a
        // different station. Include those effects on a public copy.
        if let flight = activeJourney, flight.arrivesAt <= date, let order = flight.manifest.contract,
           campaign(for: order) != nil || catalog.settlements[flight.origin]?.recipe.output == order.commodity ||
            catalog.settlements[flight.destination]?.recipe.output == order.commodity {
            var known = catalog, copy = self
            known.stories = []
            known.rehearsingCampaign = nil
            copy.orders = CaptainOrders()
            _ = try copy.advanceTravel(to: date, catalog: known)
            return try copy.pricing(at: station, for: commodity, catalog: known)
        }
        let changes = announcedChanges(through: date, excluding: activeJourney?.manifest.contract, catalog: catalog)
        var forecast = market
        var events = liveEvents
        if let flight = activeJourney, flight.arrivesAt <= date, let order = flight.manifest.contract {
            // A delivery can reopen a regional route for other ports too.
            // Advance to the intercept before moving the recovery boundary.
            forecast = try market.projected(to: flight.arrivesAt, changes: changes, catalog: catalog,
                                            reservation: warehouseHolds, events: events)
            if flight.destination == station {
                guard var ship = player.ownedShips[flight.ship] else { throw CommandRejection.arithmetic }
                _ = try forecast.deliver(order, from: &ship, catalog: catalog)
            }
            if let id = order.eventID,
               let index = events.firstIndex(where: { $0.id == id }), flight.arrivesAt <= order.dueAt {
                _ = try events[index].deliver(order, at: flight.arrivesAt)
            }
        }
        // The projected intercept above already delivered the signed contract.
        var holds = warehouseHolds
        if let flight = activeJourney, flight.arrivesAt <= date, let order = flight.manifest.contract {
            holds = holds.removing(order)
        }
        forecast = try forecast.projected(to: date, changes: changes, catalog: catalog, reservation: holds, events: events)
        let through = throughFreightHolds.active(through: date).reserved(for: commodity, at: station, catalog: catalog)
        return try forecast.pricing(for: commodity, at: date, catalog: catalog, events: events,
                                    reservation: holds.active(through: date)).holding(through)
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
