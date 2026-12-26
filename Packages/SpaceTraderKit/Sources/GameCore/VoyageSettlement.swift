import Foundation

extension GameState {
    /// Local supply has already moved for this midnight. Credit the locked
    /// terms exactly once at the intercept, then publish the next board.
    mutating func settle(_ journey: ActiveJourney, catalog: GameCatalog) throws {
        guard activeJourney?.id == journey.id, let ship = player.ownedShips[journey.ship],
              let market = markets[journey.destination], currentTime == journey.arrivesAt else {
            throw CommandRejection(.invalidState, "Missing ship or destination at arrival.")
        }
        let arrival = try VesselArrival(journey, vessel: ship, market: market, catalog: catalog)
        markets[journey.destination] = arrival.market
        var receipt = arrival.receipt
        // Each delivery on this crossing is evidence against the stock the
        // earlier ones already filled, never the same pre-arrival shortfall.
        var evidence = market
        func credited(_ item: CommodityID, _ units: Int) {
            evidence.listings[item]?.stockMilli += units * 1_000
            evidence.settlement = markets[journey.destination]?.settlement
        }
        if let order = arrival.delivered {
            if catalog.project(for: order) == nil, catalog.construction(for: order.lane) == nil {
                recordImport(order.commodity, units: order.quantity, on: journey, before: evidence, catalog: catalog)
                if !journey.manifest.sponsored { credited(order.commodity, order.quantity) }
            }
            if let result = try qualifySupplier(order, journey: journey.id) {
                receipt.response = result
            } else if order.eventID?.hasPrefix("campaign.") == true {
                receipt.response = try completeCampaignJob(order, journey: journey.id, catalog: catalog)
            } else if let id = order.eventID {
                guard let index = world?.history.firstIndex(where: { $0.id == id }) else {
                    throw CommandRejection(.invalidState, "The response fund is missing from the wire.")
                }
                receipt.response = try world?.history[index].deliver(order, at: currentTime)
            }
            if let registry = catalog.registry {
                try captain?.delivered(order, at: currentTime, repaired: (receipt.response?.daysSaved ?? 0) > 0, registry: registry)
            }
        }
        for (item, _) in arrival.deliveredThrough {
            recordImport(item.offer.commodity, units: item.offer.quantity, from: item.offer.origin, at: journey.destination,
                         departedAt: item.signedAt, arrivedAt: currentTime, before: evidence, catalog: catalog)
            credited(item.offer.commodity, item.offer.quantity)
            if let registry = catalog.registry {
                try captain?.delivered(item.offer, at: currentTime, repaired: false, registry: registry)
            }
        }
        // Each paid public consignment is one load for its own buyer. The
        // crossing is one run per posted pair of ports, however many
        // postings it carried. Through freight counts only here, at its
        // buyer: a layover, refusal, lapse or release records nothing.
        let paid = (arrival.delivered.map { [$0] } ?? []).filter { $0.payout(at: journey.arrivesAt) > 0 } +
            arrival.deliveredThrough.filter { $0.sale.proceeds > 0 }.map(\.job.offer)
        ledger.recordCharters(paid, at: journey.arrivesAt, catalog: catalog)
        recordPublicDeliveries(paid, catalog: catalog)
        try ledger.recordJobs(receipt)
        try ledger.recordPassengers(receipt)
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
        ledger.add(receipt, owned: Set(player.ownedShips.keys))
        player.ownedShips[ship.id] = arrival.vessel
        for (item, sale) in arrival.deliveredThrough {
            appendOutcome(.init(id: item.id, ship: ship.id, kind: .delivered, at: currentTime, payment: sale.proceeds))
        }
        for item in arrival.refusedThrough { closeConsignment(item, .refused) }
        advanceVoyagePlan(after: journey)
        player.currentStation = journey.destination
        if let registry = catalog.registry { captain?.visit(journey.destination, at: currentTime, registry: registry) }
        activeJourney = nil
        // Through freight is never delivered by an intermediate leg. A job
        // that lapsed in flight releases its lots now that the hold is open.
        releaseLapsedConsignments()
        if world == nil, !catalog.stories.isEmpty, !cargo.isEmpty || journey.manifest.sponsored || journey.manifest.passengers != nil {
            world = WorldCalendar(epoch: currentTime, seed: worldSeed ?? UInt64(currentTime.elapsedSeconds))
        }
        try publish(catalog: catalog)
        if !catalog.stories.isEmpty { try beginCampaigns(catalog: catalog) }
        board = .posted(for: self, catalog: catalog)
    }
}
