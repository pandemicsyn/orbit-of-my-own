extension GameState {
    /// Validate a restored calendar once, before offline advancement. A
    /// damaged date or rate must not be used to update the warehouses, and a
    /// previously settled order must never be payable from a second copy.
    package func checkWire(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The System Wire and its funded orders disagree.")
        let signed = activeJourney?.manifest.contract
        let offers = board.offers.filter { $0.eventID != nil }
        guard let world else {
            guard signed?.eventID == nil, offers.isEmpty else { throw invalid }
            return
        }
        guard world.epoch >= .zero, world.epoch <= currentTime,
              (1..<1_000_000_000_000).contains(world.index),
              world.nextAnnouncement.map({ $0 > currentTime }) ?? true,
              world.history.count <= min(24, world.index),
              zip(world.history, world.history.dropFirst()).allSatisfy({ $0.announcedAt > $1.announcedAt })
        else { throw invalid }

        var totalBudget: Int128 = 0
        var totalDays: Int128 = 0
        for event in world.history {
            if let source = event.source {
                let definition = try definition(for: source, catalog: catalog)
                let impacts = event.impacts.map { item in
                    MarketImpact(item.station, item.commodity, supply: item.supply, demand: item.demand,
                                 batch: item.batch, delay: item.delay)
                }
                guard definition.kind == event.kind, definition.scope == event.scope,
                      definition.supplyProgram == event.supplyProgram,
                      definition.title == event.headline, definition.report == event.report,
                      definition.update == event.update, definition.resolution == event.resolution,
                      definition.impacts == impacts, event.orders.isEmpty, event.repairDays.isEmpty,
                      event.startsAt == event.announcedAt.addingDays(definition.lead),
                      (90...110).contains(where: { event.startsAt.addingDays(definition.duration * $0 / 100) == event.recoversAt }),
                      event.endsAt == event.recoversAt.addingDays(definition.recovery) else { throw invalid }
            }
            guard event.announcedAt >= world.epoch, event.announcedAt <= currentTime,
                  event.id == "wire.\(event.kind.rawValue).\(event.announcedAt.elapsedSeconds)",
                  event.announcedAt < event.startsAt, event.startsAt <= event.recoversAt, event.recoversAt < event.endsAt,
                  !event.impacts.isEmpty, event.impacts.allSatisfy({ item in
                      catalog.stations[item.station]?.marketRules[item.commodity] != nil &&
                      item.delay >= 0 && event.begins(item) <= event.recoversAt &&
                      (-Int(Int32.max)...Int(Int32.max)).contains(item.supply) &&
                      (0...Int(Int32.max)).contains(item.demand) &&
                      (-Int(Int32.max)...Int(Int32.max)).contains(item.batch) &&
                      (item.openingBid ?? 0) >= 0 && (item.closingBid ?? 0) >= 0 &&
                      item.firstRunBids.allSatisfy { ($0 ?? 0) >= 0 } &&
                      item.firstRunBids.count == (event.kind.isBreakthrough ? WorldEvent.firstRunDays.filter {
                          event.begins(item).addingDays($0) <= currentTime
                      }.count : 0)
                  }),
                  Set(event.orders.map(\.id)).count == event.orders.count,
                  Set(event.deliveries.map(\.id)).count == event.deliveries.count
            else { throw invalid }
            for order in event.orders {
                guard order == FreightOffer(lane: order.lane, time: event.announcedAt, eventID: event.id),
                      catalog.stations[order.origin]?.marketRules[order.commodity] != nil,
                      event.affects(order.destination, order.commodity),
                      let days = event.repairDays[order.id], days >= 0, days <= order.lane.days
                else { throw invalid }
                totalBudget += Int128(order.lane.payment) + Int128(order.lane.priorityBonus)
            }
            for delivery in event.deliveries {
                guard let order = event.orders.first(where: { $0.id == delivery.id }),
                      delivery.deliveredAt > order.postedAt, delivery.deliveredAt <= min(currentTime, order.dueAt),
                      delivery.amount == order.payout(at: delivery.deliveredAt),
                      delivery.daysSaved >= 0, delivery.daysSaved <= event.repairDays[order.id, default: 0]
                else { throw invalid }
                totalDays += Int128(delivery.daysSaved)
            }
        }
        let pending = openResponses
        guard totalBudget <= Int.max, totalDays <= Int.max,
              offers.allSatisfy({ $0.isOpen(at: currentTime) && pending.contains($0) })
        else { throw invalid }
        if let signed, signed.eventID != nil, !pending.contains(signed) { throw invalid }
    }
}
