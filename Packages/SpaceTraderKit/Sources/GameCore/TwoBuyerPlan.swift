import OrbitalMechanics

/// A snapshot for Jobs. Only the itinerary goes into Flight. No projected
/// signature, purchase, sale or approval is copied into the live game.
public struct TwoBuyerPlan: Equatable, Sendable {
    public struct Drop: Equatable, Sendable {
        public let offer: FreightOffer
        public let margin: Int64
        public let payment: Int
    }

    public struct Cost: Equatable, Sendable {
        public let net, fuel, expense: Int
        public let seconds: Int64
        public var ratePerDay: Double {
            Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(max(1, seconds))
        }

        fileprivate init(_ receipts: [VoyageReceipt], from start: GameTime, to end: GameTime) {
            net = Int(clamping: receipts.reduce(Int128(0)) { $0 + Int128($1.realizedNet) })
            fuel = Int(clamping: receipts.reduce(Int128(0)) { $0 + Int128($1.manifest.fuelValue) })
            expense = Int(clamping: receipts.reduce(Int128(0)) {
                $0 + Int128($1.realizedBasis) + Int128($1.manifest.fuelValue) + Int128($1.manifest.fees)
            })
            seconds = end.elapsedSeconds - start.elapsedSeconds
        }
    }

    public let ship: ShipID
    public let selected: FreightOffer
    public let itinerary: VoyageItinerary
    public let drops: [Drop]
    public let load, capacity: Int
    public let single, combined: Cost
    public let directBurn: BurnProfile
}

public extension GameState {
    /// Compare immediate departures, keeping all spare goods. Try fuller
    /// holds first, then both stop orders. Bound even a custom board to six
    /// alternatives and three burn settings per order.
    func twoBuyerPlan(for selected: FreightOffer, catalog: GameCatalog, planner: GameTransferPlanner) -> TwoBuyerPlan? {
        guard let ship = player.boardedShip, canPair(selected, ship: ship, catalog: catalog) else { return nil }
        let search = BuyerSearch(state: self, catalog: catalog, planner: planner, ship: ship)
        guard let single = search.best(selected, nil) else { return nil }
        let others = board.offers.filter {
            $0.origin == selected.origin && $0.destination != selected.destination &&
            $0.isOpen(at: currentTime) && catalog.canHaul($0.lane, on: ship) &&
            throughFreightIssue($0, catalog: catalog) == nil
        }.compactMap { other -> (FreightOffer, Int)? in
            guard let load = search.load([selected, other]) else { return nil }
            return (other, load)
        }.sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 > $1.1 }

        var best: TwoBuyerPlan?
        for (other, load) in others.prefix(6) {
            guard !Task.isCancelled else { return nil }
            for (first, last) in [(selected, other), (other, selected)] {
                guard let pair = search.best(first, last),
                      best.map({ pair.cost.net > $0.combined.net }) ?? true else { continue }
                best = TwoBuyerPlan(ship: ship.id, selected: selected, itinerary: pair.route, drops: pair.drops,
                                    load: load, capacity: ship.cargoCapacity, single: single.cost,
                                    combined: pair.cost, directBurn: single.burn)
            }
        }
        return best
    }

    /// Reprice only the two routes shown. The port clock ticks while Jobs
    /// is open, so compare economics and recheck both deadlines live.
    func canAdopt(_ plan: TwoBuyerPlan, catalog: GameCatalog, planner: GameTransferPlanner) -> Bool {
        guard let ship = player.boardedShip, ship.id == plan.ship, ship.cargoCapacity == plan.capacity,
              canPair(plan.selected, ship: ship, catalog: catalog),
              plan.drops.allSatisfy({ board.offers.contains($0.offer) && throughFreightIssue($0.offer, catalog: catalog) == nil }) else { return false }
        let search = BuyerSearch(state: self, catalog: catalog, planner: planner, ship: ship)
        guard plan.drops.count == 2, let pickup = plan.itinerary.stops.first,
              search.load(plan.drops.map(\.offer)) == plan.load,
              let single = search.price(plan.selected, nil, plan.directBurn),
              let pair = search.price(plan.drops[0].offer, plan.drops[1].offer, pickup.burn)
        else { return false }
        return pair.route == plan.itinerary && pair.cost.net == plan.combined.net &&
            pair.cost.fuel == plan.combined.fuel && pair.cost.expense == plan.combined.expense &&
            single.cost.net == plan.single.net && single.cost.expense == plan.single.expense &&
            pair.drops.map(\.payment) == plan.drops.map(\.payment)
    }

    private func canPair(_ job: FreightOffer, ship: ShipState, catalog: GameCatalog) -> Bool {
        player.currentStation == job.origin && !isTravelling && orders.active == nil &&
            voyagePlan(for: ship.id) == nil && ship.consignments.isEmpty &&
            board.offers.contains(job) && throughFreightIssue(job, catalog: catalog) == nil
    }
}

private struct BuyerSearch {
    let state: GameState
    let catalog: GameCatalog
    let planner: GameTransferPlanner
    let ship: ShipState

    // Count each lot once, even if both buyers want the same good.
    func buys(_ jobs: [FreightOffer]) -> [PurchaseLimit] {
        var free = ship.freeCargo
        var buys: [PurchaseLimit] = []
        for job in jobs {
            let item = job.commodity
            let held = min(job.quantity, free[item, default: 0])
            free[item, default: 0] -= held
            if job.quantity > held {
                if let index = buys.firstIndex(where: { $0.item == item }) {
                    buys[index].quantity += job.quantity - held
                } else {
                    buys.append(PurchaseLimit(item: item, quantity: job.quantity - held, unitCeiling: VoyageItinerary.maximumQuantity))
                }
            }
        }
        return buys
    }

    func load(_ jobs: [FreightOffer]) -> Int? {
        // Use actual stock, cash and reserved-bay rules before shortlisting.
        var loaded = state
        do {
            for buy in buys(jobs) {
                _ = try loaded.clear(.buy, buy.item, buy.quantity, at: jobs[0].origin, ship: ship.id, catalog: catalog)
            }
            guard let aboard = loaded.player.boardedShip else { return nil }
            return try catalog.stowage(of: aboard).units
        } catch { return nil }
    }

    struct Trial {
        let route: VoyageItinerary
        let drops: [TwoBuyerPlan.Drop]
        let cost: TwoBuyerPlan.Cost
        let burn: BurnProfile
    }

    func best(_ first: FreightOffer, _ last: FreightOffer?) -> Trial? {
        BurnProfile.allCases.compactMap { price(first, last, $0) }.max { $0.cost.net < $1.cost.net }
    }

    func price(_ first: FreightOffer, _ last: FreightOffer?, _ burn: BurnProfile) -> Trial? {
        guard !Task.isCancelled else { return nil }
        let through = [last].compactMap { $0 }
        let jobs = [first] + through
        let pickup = ItineraryStop(port: first.destination, burn: burn, offer: first, through: through, purchases: buys(jobs))
        let route = VoyageItinerary(origin: first.origin, stops: [pickup] + through.map { ItineraryStop(port: $0.destination, burn: burn) })
        let quote = state.itineraryQuote(route, catalog: catalog, planner: planner)
        guard quote.authorizationIssue(forFirst: jobs.count) == nil, let end = quote.stops.last?.arrival else { return nil }
        var drops: [TwoBuyerPlan.Drop] = []
        var receipts: [VoyageReceipt] = []
        for (job, stop) in zip(jobs, quote.stops) {
            guard let receipt = stop.projection?.receipt, receipt.deliveredJobs == 1,
                  let arrival = stop.arrival, arrival <= job.dueAt else { return nil }
            drops.append(.init(offer: job, margin: job.dueAt.elapsedSeconds - arrival.elapsedSeconds,
                               payment: receipt.deliveryPayment))
            receipts.append(receipt)
        }
        return Trial(route: route, drops: drops, cost: .init(receipts, from: state.currentTime, to: end), burn: burn)
    }
}
