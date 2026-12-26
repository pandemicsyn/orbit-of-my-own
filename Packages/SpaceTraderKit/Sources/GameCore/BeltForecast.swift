import OrbitalMechanics

/// A comparison has one burn selection. In each column try the best
/// affordable current posting for that ship and a spot-only departure.
/// Neither column signs onward work or spends the player's money.
public struct BeltDeparture: Equatable, Sendable {
    public let plan: LoadPlan
    public let shiftNet: Int
    public var net: Int { plan.forecast.net + shiftNet }
    public var arrival: GameTime { .init(elapsedSeconds: plan.forecast.quote.arrivalElapsedSeconds) }
    public var bonus: Int {
        guard let offer = plan.offer else { return 0 }
        return max(0, offer.payout(at: arrival) - offer.lane.payment)
    }
}

public struct BeltForecast: Equatable, Sendable {
    public let direct: BeltDeparture?
    public let shift: BeltShift?
    public let afterShift: BeltDeparture?
    public let issue: CommandRejection?
    public let hubBid: Int?
}

public extension GameTransferPlanner {
    func beltForecast(from state: GameState, catalog: GameCatalog, sellAtClaim: Bool = false,
                      burn: BurnProfile = .economy) -> BeltForecast {
        let direct = beltDeparture(from: state, catalog: catalog, burn: burn, shiftNet: 0)
        do {
            let rehearsal = try CoreLoopCommandHandler(transferQuoting: transferQuoting)
                .rehearseBelt(sellAtClaim: sellAtClaim, from: state, catalog: catalog)
            let run = rehearsal.shift
            let after = beltDeparture(from: rehearsal.returned, catalog: catalog, burn: burn, shiftNet: run.net)
            let bid = try? rehearsal.returned.pricing(at: run.hub, for: run.ore, catalog: catalog)
                .order(.sell, commodity: run.ore, quantity: run.oreCount)
            return .init(direct: direct, shift: run, afterShift: after, issue: nil, hubBid: bid?.total)
        } catch {
            return .init(direct: direct, shift: nil, afterShift: nil,
                         issue: error as? CommandRejection ?? .arithmetic, hubBid: nil)
        }
    }

    private func beltDeparture(from state: GameState, catalog: GameCatalog, burn: BurnProfile, shiftNet: Int) -> BeltDeparture? {
        guard let region = catalog.belt, state.player.currentStation == region.hub,
              let ship = state.player.boardedShip,
              let route = try? quote(destination: region.buyer, burnProfile: burn, ship: ship.id,
                                     state: state, catalog: catalog, searchForWindow: false) else { return nil }
        var best: LoadPlan?
        // Personal correspondence is the captain's own decision. The
        // comparison never picks a campaign job as the follow-on load.
        let offers: [FreightOffer?] = state.board.offers.filter {
            $0.destination == region.buyer && $0.isOpen(at: state.currentTime) && $0.lane.accepts(catalog.hulls[ship.hull], on: ship) &&
                state.campaign(for: $0) == nil
        }.sorted { $0.id < $1.id } + [nil]
        for offer in offers {
            var buying: [CommodityID: Int] = [:]
            if let offer {
                let missing = offer.quantity - ship.freeCargo[offer.commodity, default: 0]
                if missing > 0 { buying[offer.commodity] = missing }
            }
            guard let plan = try? state.loadPlan(for: route, buying: buying, offer: offer, catalog: catalog, planner: self),
                  plan.affordable else { continue }
            if let best, best.forecast.net >= plan.forecast.net { continue }
            best = plan
        }
        return best.map { .init(plan: $0, shiftNet: shiftNet) }
    }
}
