import Foundation

public extension GameCatalog {
    /// A single namespace covers standing, customer and Wire work. Validate
    /// the assembled catalog, including lanes that are not currently posted.
    func validateFreight() throws {
        try validateFreightDemand()
        try passengerNetwork?.validate(in: self)
        try validateIndustries()
        try validateWorkshops()
        try validateSettlements()
        var ids = Set<FreightLaneID>()
        func register(_ id: FreightLaneID, from: StationID, to: StationID, item: CommodityID) throws {
            guard id.isValid, ids.insert(id).inserted else {
                throw CommandRejection(.invalidState, "Invalid or duplicate freight ID \(id.rawValue).")
            }
            guard from != to, commodities[item] != nil,
                  stations[from]?.marketRules[item] != nil, stations[to]?.marketRules[item] != nil else {
                throw CommandRejection(.invalidState, "Check the ports and cargo for \(id.rawValue).")
            }
        }
        for lane in standingLanes + (registry?.commissions.flatMap(\.lanes) ?? []) {
            try register(lane.id, from: lane.origin, to: lane.destination, item: lane.commodity)
            if lane.isSpecialist && !hulls.values.contains(where: { model in
                if lane.accepts(model) { return true }
                let stock = model.stockShip(id: .init(rawValue: "ship.survey"), serial: 1)
                return model.systems.contains { part in
                    let ship = stock.configured(system: part)
                    return ship.validEquipment(in: self) && lane.accepts(model, on: ship)
                }
            }) {
                throw CommandRejection(.invalidState, "No model qualifies for \(lane.id.rawValue).")
            }
            guard lane.minimumRepostDays == nil || freightLanes.contains(where: { $0.id == lane.id }),
                  FreightOffer(lane: lane, time: .zero) != nil else {
                throw CommandRejection(.invalidState, "Check rates and deadlines for \(lane.id.rawValue).")
            }
        }
        guard Set(supplyPrograms.map(\.id)).count == supplyPrograms.count else {
            throw CommandRejection(.invalidState, "Duplicate supplier program.")
        }
        for program in supplyPrograms { try program.validate() }
        for order in stories.flatMap(\.orders) + supplyPrograms.flatMap(\.calls) {
            try register(order.id, from: order.origin, to: order.destination, item: order.commodity)
        }
        try registry?.validate(in: self, lanes: ids)
        guard Set(projects.values.map(\.id)).count == projects.count,
              projects.allSatisfy({ $0.key == $0.value.station }) else {
            throw CommandRejection(.invalidState, "Duplicate project ID or incorrect construction site.")
        }
        for site in projects.values { try site.validate(in: self) }
    }
}

/// The parts of a job that cannot be repurposed under a published ID.
/// Keep these facts after the last receipt rotates out of the ledger.
struct FreightRoute: Codable, Equatable, Sendable {
    let origin: StationID
    let destination: StationID
    let commodity: CommodityID
    let commission: CaptainCommission?
    let isResponse: Bool

    init(_ offer: FreightOffer) {
        origin = offer.origin
        destination = offer.destination
        commodity = offer.commodity
        commission = offer.commission
        isResponse = offer.eventID != nil
    }

    func isValid(_ id: FreightLaneID, in catalog: GameCatalog, repaired: Bool = false) -> Bool {
        guard id.isValid, origin != destination,
              catalog.stations[origin]?.marketRules[commodity] != nil,
              catalog.stations[destination]?.marketRules[commodity] != nil else { return false }
        if let lane = catalog.campaignLane(id) {
            return isResponse && !repaired && commission == nil && lane.origin == origin &&
                lane.destination == destination && lane.commodity == commodity
        }
        if isResponse {
            return commission == nil && (catalog.stories.flatMap(\.orders) + catalog.supplyPrograms.flatMap(\.calls))
                .contains {
                    $0.id == id && $0.origin == origin && $0.destination == destination &&
                    $0.commodity == commodity && (!repaired || $0.repairDays > 0)
                }
        }
        guard !repaired else { return false }
        if let commission {
            return catalog.registry?.commission(commission)?.lanes.contains {
                $0.id == id && $0.origin == origin && $0.destination == destination && $0.commodity == commodity
            } == true
        }
        if let lane = catalog.standingLanes.first(where: { $0.id == id }) {
            return lane.origin == origin && lane.destination == destination && lane.commodity == commodity
        }
        // A withdrawn standing request can still settle. It cannot claim
        // credit for an existing private commission or a disaster response.
        return catalog.registry?.commissions.contains { $0.lanes.contains { $0.id == id } } != true &&
            !catalog.stories.contains { $0.orders.contains { $0.id == id } } &&
            !catalog.supplyPrograms.contains { $0.calls.contains { $0.id == id } }
    }
}

extension FreightOffer {
    func definition(in catalog: GameCatalog) -> FreightLane? {
        if let commission { return catalog.registry?.commission(commission)?.lanes.first { $0.id == lane.id } }
        return catalog.standingLanes.first { $0.id == lane.id }
    }

    /// Wire appropriations come from the live event, not a standing rate.
    /// The amount and deadline were calculated when it was funded.
    func hasCurrentTerms(in catalog: GameCatalog) -> Bool {
        if eventID != nil { return true }
        guard var current = definition(in: catalog) else { return false }
        current.adoptCopy(from: lane)
        return current == originalLane
    }
}

extension GameState {
    /// Validate the dated agreement using its original base rate. A balance
    /// patch can change future prices without rewriting an accepted manifest.
    private func checkSnapshot(_ offer: FreightOffer, catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The saved freight terms are inconsistent.")
        guard offer.hasConsistentTerms, offer.postedAt <= currentTime, isAvailable(offer.lane.id, catalog: catalog),
              FreightRoute(offer).isValid(offer.lane.id, in: catalog) else { throw invalid }
        if let job = offer.commission {
            guard offer.eventID == nil, let registry = catalog.registry, captain?.available(job, in: registry) == true else { throw invalid }
        }
        let rated = offer.commission == nil && offer.eventID == nil
        guard rated ? hasCareerPremiums(offer, catalog: catalog) : offer.premiums.isEmpty,
              checkMarketTerms(offer, catalog: catalog) else { throw invalid }
    }

    mutating func restoreFreight(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The freight board and the voyage disagree.")
        if let payments = ledger.lastCharterPayment {
            guard payments.count <= ledger.completedJobs, payments.count <= ledger.passengersCarried else { throw invalid }
            var active = [String: GameTime]()
            for (key, paid) in payments {
                let id = FreightLaneID(rawValue: key)
                guard id.isValid, paid >= (captain?.issued ?? .zero), paid <= currentTime else { throw invalid }
                if let captain {
                    guard let route = captain.work[id]?.route, route.commission == nil, !route.isResponse else { throw invalid }
                }
                // A later catalog may retire the charter or lift its posting limit.
                guard let lane = catalog.freightLanes.first(where: { $0.id == id }) else { continue }
                guard lane.passenger != nil else { throw invalid }
                if lane.minimumRepostDays != nil { active[key] = paid }
            }
            ledger.lastCharterPayment = active.isEmpty ? nil : active
        }
        guard Set(board.offers.map(\.id)).count == board.offers.count else { throw invalid }
        if let flight = activeJourney {
            try checkManifest(flight, catalog: catalog)
        }

        // Keep the original board clock. Only unsigned listings change.
        // A withdrawn lane disappears. New lanes enter on the next posting.
        board.offers = try board.offers.compactMap { saved in
            try checkSnapshot(saved, catalog: catalog)
            // A passenger awaiting gate closure retains the origin board
            // for a refund. Location is checked when a job is signed.
            if saved.eventID != nil { return saved }
            guard board.postedAt == saved.postedAt else { throw invalid }
            guard let lane = saved.definition(in: catalog), !withdrawn(lane, catalog: catalog) else { return nil }
            // `checkSnapshot` matched these to the captain's rates at posting.
            let rates = saved.commission == nil ? saved.premiums : []
            // The market terms were fixed at posting. Keep them until the
            // next board, even if the lane's catalog rate was rebalanced.
            // A release that changed the lane's buyer or equipment drops
            // them, so the board it saves always passes the next load.
            let market = catalog.takesMarketRate(lane) ? saved.demand : nil
            if let market, let kept = FreightOffer(lane: lane, time: saved.postedAt, commission: saved.commission,
                                                   premiums: rates, demand: market),
               checkMarketTerms(kept, catalog: catalog) { return kept }
            return FreightOffer(lane: lane, time: saved.postedAt, commission: saved.commission, premiums: rates)
        }
        stopForChangedTerms(catalog: catalog)
    }

    private func checkManifest(_ flight: ActiveJourney, catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The signed freight and the cargo manifest disagree.")
        let sales = flight.manifest.forecastSales.filter { $0.kind == .contract }
        guard let signed = flight.manifest.contract else {
            guard sales.isEmpty else { throw invalid }
            return
        }
        try checkSnapshot(signed, catalog: catalog)
        guard let ship = player.boardedShip, signed.lane.accepts(catalog.hulls[ship.hull], on: ship),
              signed.isOpen(at: flight.departedAt), flight.arrivesAt <= signed.dueAt,
              let basis = try player.boardedShip?.basis(of: signed.commodity, quantity: signed.quantity),
              sales == [CargoSale(basis: basis, proceeds: signed.payout(at: flight.arrivesAt), kind: .contract)]
        else { throw invalid }
    }

    /// Called on load and between scheduled legs. An in-flight leg always
    /// finishes on its signed terms before the next decision at a berth.
    mutating func stopForChangedTerms(catalog: GameCatalog) {
        guard let run = orders.active, run.journey == nil, run.retrySale == nil, run.leg?.alternative == nil,
              let leg = run.leg,
              let offer = ([leg.offer].compactMap { $0 } + leg.through).first(where: { !$0.hasCurrentTerms(in: catalog) })
        else { return }
        orders.stop(at: currentTime, "\(offer.lane.name) changed or closed. Review the new terms before departing. No charge.",
                    reason: .termsChanged)
    }
}
