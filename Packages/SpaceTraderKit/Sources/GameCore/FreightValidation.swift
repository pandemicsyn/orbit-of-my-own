import Foundation

public extension GameCatalog {
    /// A single namespace covers standing, customer and Wire work. Validate
    /// the assembled catalog, including lanes that are not currently posted.
    func validateFreight() throws {
        var ids = Set<FreightLaneID>()
        func register(_ id: FreightLaneID, from: StationID, to: StationID, item: CommodityID) throws {
            guard !id.rawValue.isEmpty, id.rawValue.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) }),
                  ids.insert(id).inserted else {
                throw CommandRejection(.invalidState, "Invalid or duplicate freight ID \(id.rawValue).")
            }
            guard from != to, commodities[item] != nil,
                  stations[from]?.marketRules[item] != nil, stations[to]?.marketRules[item] != nil else {
                throw CommandRejection(.invalidState, "Check the ports and cargo for \(id.rawValue).")
            }
        }
        for lane in freightLanes + (registry?.commissions.flatMap(\.lanes) ?? []) {
            try register(lane.id, from: lane.origin, to: lane.destination, item: lane.commodity)
            guard FreightOffer(lane: lane, time: .zero) != nil else {
                throw CommandRejection(.invalidState, "Check rates and deadlines for \(lane.id.rawValue).")
            }
        }
        for order in stories.flatMap(\.orders) {
            try register(order.id, from: order.origin, to: order.destination, item: order.commodity)
        }
        try registry?.validate(in: self, lanes: ids)
    }
}

extension FreightOffer {
    func definition(in catalog: GameCatalog) -> FreightLane? {
        if let commission { return catalog.registry?.commission(commission)?.lanes.first { $0.id == lane.id } }
        return catalog.freightLanes.first { $0.id == lane.id }
    }

    /// Wire appropriations come from the live event, not a standing rate.
    /// The amount and deadline were calculated when it was funded.
    func hasCurrentTerms(in catalog: GameCatalog) -> Bool {
        if eventID != nil { return true }
        guard var current = definition(in: catalog) else { return false }
        current.name = lane.name
        return current == originalLane
    }
}

extension GameState {
    /// Validate the dated agreement using its original base rate. A balance
    /// patch can change future prices without rewriting an accepted manifest.
    private func checkSnapshot(_ offer: FreightOffer, catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The saved freight terms are inconsistent.")
        guard offer.postedAt >= .zero, offer.postedAt <= currentTime,
              catalog.stations[offer.origin]?.marketRules[offer.commodity] != nil,
              catalog.stations[offer.destination]?.marketRules[offer.commodity] != nil else { throw invalid }
        if let job = offer.commission {
            guard offer.eventID == nil, let registry = catalog.registry, captain?.available(job, in: registry) == true else { throw invalid }
        }
        let rates = offer.commission == nil && offer.eventID == nil
            ? catalog.registry.map { premiums(for: offer.originalLane, registry: $0) } ?? [] : []
        guard offer == FreightOffer(lane: offer.originalLane, time: offer.postedAt, eventID: offer.eventID,
                                    commission: offer.commission, premiums: rates) else { throw invalid }
    }

    package mutating func restoreFreight(catalog: GameCatalog) throws {
        try catalog.validateFreight()
        let invalid = CommandRejection(.invalidState, "The freight board and the voyage disagree.")
        guard Set(board.offers.map(\.id)).count == board.offers.count else { throw invalid }
        if let flight = activeJourney, let signed = flight.manifest.contract {
            try checkSnapshot(signed, catalog: catalog)
            guard signed.origin == flight.origin, signed.destination == flight.destination,
                  signed.isOpen(at: flight.departedAt), flight.arrivesAt <= signed.dueAt,
                  let basis = try player.boardedShip?.basis(of: signed.commodity, quantity: signed.quantity),
                  flight.manifest.forecastSales.filter({ $0.kind == .contract }) == [
                      CargoSale(basis: basis, proceeds: signed.payout(at: flight.arrivesAt), kind: .contract)
                  ] else { throw invalid }
        }

        // Keep the original board clock. Only unsigned listings change.
        // A withdrawn lane disappears. New lanes enter on the next posting.
        board.offers = try board.offers.compactMap { saved in
            try checkSnapshot(saved, catalog: catalog)
            // A passenger awaiting gate closure retains the origin board
            // for a refund. Location is checked when a job is signed.
            if saved.eventID != nil { return saved }
            guard board.postedAt == saved.postedAt else { throw invalid }
            guard let lane = saved.definition(in: catalog), lane.origin == saved.origin else { return nil }
            let rates = saved.commission == nil ? catalog.registry.map { premiums(for: lane, registry: $0) } ?? [] : []
            return FreightOffer(lane: lane, time: saved.postedAt, commission: saved.commission, premiums: rates)
        }
        stopForChangedTerms(catalog: catalog)
    }

    /// Called on load and between scheduled legs. An in-flight leg always
    /// finishes on its signed terms before the next decision at a berth.
    mutating func stopForChangedTerms(catalog: GameCatalog) {
        guard let run = orders.active, run.journey == nil, let offer = run.leg?.offer,
              !offer.hasCurrentTerms(in: catalog) else { return }
        orders.stop(at: currentTime, "\(offer.lane.name) changed or closed. Review the new terms before departing. No charge.")
    }
}
