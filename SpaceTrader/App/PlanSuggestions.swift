import GameCore
import OrbitalMechanics

/// Work the engine's own desks can quote from this berth now, ranked by
/// rate: posted jobs, passenger departures and spot loads. Picking one only
/// proposes it to the shared plan, which asks before it moves other work.
struct PlanSuggestions {
    /// The license's first dispatch while it still earns a profit.
    let lead: LoadPlan?
    let jobs: [LoadPlan]
    let cabins: [LoadPlan]
    let spot: [LoadPlan]

    var isEmpty: Bool { jobs.isEmpty && cabins.isEmpty && spot.isEmpty }

    init(loads: [LoadPlan], departures: [PassengerDeparture], lead: FreightOffer?) {
        let ranked = loads.sorted { $0.forecast.ratePerDay > $1.forecast.ratePerDay }
        var signed: Set<String> = [], ports: Set<StationID> = []
        jobs = ranked.filter { plan in plan.offer.map { signed.insert($0.id).inserted } ?? false }
        spot = ranked.filter { $0.offer == nil && $0.cabin == nil && !$0.purchases.isEmpty && ports.insert($0.destination).inserted }
        cabins = departures.flatMap { [$0.now, $0.nextShift].compactMap { $0 } }
        let posted = jobs
        self.lead = lead.flatMap { first in posted.first { $0.offer?.id == first.id && $0.forecast.net > 0 } }
    }
}

/// A spot load approved orders may fly instead if the final leg's own
/// departure fails, with its estimated net when approved.
struct BackupLoad: Equatable {
    let load: AlternateLoad
    let net: Int
}

extension AlternateLoad {
    /// The engine allows a backup only on the final stop, with no signed
    /// or passenger work on it.
    static func allowed(on index: Int, of draft: VoyageDraft) -> Bool {
        guard index == draft.stops.count - 1, let stop = draft.stops[safe: index] else { return false }
        return stop.through.isEmpty && stop.cabin == nil && stop.offer?.lane.passenger == nil
    }
}

enum BackupLoads {
    /// Profitable spot loads from the final stop's departure port, quoted
    /// from the hold, cash and clock the plan projects there, with the
    /// leg's own burn, timing and reserve. The hold must be empty then.
    static func quotes(for draft: VoyageDraft, quote: ItineraryQuote, state: GameState, catalog: GameCatalog,
                       planner: GameTransferPlanner) -> [BackupLoad] {
        let index = draft.stops.count - 1
        guard AlternateLoad.allowed(on: index, of: draft), let stop = quote.stops[safe: index], let leg = stop.leg else { return [] }
        let start: GameState
        if index == 0 {
            start = state
        } else if let before = quote.stops[safe: index - 1]?.projection?.arrival {
            start = before
        } else {
            return []
        }
        guard start.player.currentStation == leg.origin, start.player.boardedShip?.cargo.isEmpty == true else { return [] }
        let desk = FreightDesk(state: start, catalog: catalog, planner: planner, windows: false)
        let ranked = desk.singleLoads().sorted { $0.forecast.ratePerDay > $1.forecast.ratePerDay }
        var seen: Set<StationID> = []
        var quotes: [BackupLoad] = []
        for plan in ranked where plan.offer == nil && plan.cabin == nil && plan.purchases.count == 1
            && plan.forecast.unsold == 0 && plan.affordable {
            var candidate = ScheduledLeg(plan: plan)
            guard candidate.burn == leg.burn, let buy = candidate.purchases.first,
                  leg.offer != nil || leg.destination != candidate.destination || leg.purchases.first?.item != buy.item,
                  seen.insert(candidate.destination).inserted else { continue }
            candidate.departure = leg.departure
            candidate.latestDeparture = leg.departure
            candidate.fuelReserve = leg.fuelReserve
            guard let projection = try? planner.project(candidate, from: start, catalog: catalog),
                  projection.net > 0, projection.arrival.player.boardedShip?.cargo.isEmpty == true,
                  let purchase = projection.purchases.first else { continue }
            let load = AlternateLoad(destination: candidate.destination,
                                     purchase: PurchaseLimit(item: buy.item, quantity: buy.quantity, unitCeiling: purchase.lastUnitPrice),
                                     minimumProceeds: projection.spotProceeds, minimumNet: 1)
            quotes.append(BackupLoad(load: load, net: projection.net))
        }
        return quotes
    }
}

extension PlanSuggestions {
    /// Work posted where a later leg departs, as the plan projects that
    /// dock when the ship arrives there. Nil for the first leg, which the
    /// live dock answers, or when the plan can't project that far.
    static func forLeg(_ index: Int, of draft: VoyageDraft, quote: ItineraryQuote, catalog: GameCatalog,
                       planner: GameTransferPlanner) -> PlanSuggestions? {
        guard index > 0, let start = quote.stops[safe: index - 1]?.projection?.arrival,
              start.player.currentStation == draft.itinerary.ports[index] else { return nil }
        let loads = FreightDesk(state: start, catalog: catalog, planner: planner, windows: false).singleLoads()
        let departures = PassengerDesk(state: start, catalog: catalog, planner: planner).departures
        return PlanSuggestions(loads: loads, departures: departures, lead: nil)
    }

    /// What a later stop can take: work for its own port, and jobs for a
    /// later stop that may ride through.
    func work(for stop: Int, of draft: VoyageDraft, state: GameState, catalog: GameCatalog) -> [LoadPlan] {
        guard let port = draft.stops[safe: stop]?.port else { return [] }
        let later = Set(draft.ports.dropFirst(stop + 1))
        let direct = (jobs + cabins.filter { $0.waitSeconds == 0 } + spot).filter { $0.destination == port }
        let through = jobs.filter { plan in
            guard let offer = plan.offer else { return false }
            return later.contains(offer.destination) && state.throughFreightIssue(offer, catalog: catalog) == nil
        }
        return direct + through
    }
}

extension VoyageDraft {
    /// Give a stop the work of one suggestion. Work for this stop's port
    /// becomes its job, party or spot load; a job for a later stop rides
    /// through. Returns the planned work it replaces, named.
    mutating func assign(_ plan: LoadPlan, to key: Int, _ catalog: GameCatalog) throws -> [String] {
        guard let stop = stop(key) else { throw CommandRejection(reason: .invalidState, message: "This stop is no longer on the plan.") }
        var replaced: [String] = []
        if let offer = plan.offer, offer.destination != stop.port {
            try update(key) { leg in
                if !leg.through.contains(where: { $0.id == offer.id }) { leg.through.append(offer) }
            }
            return replaced
        }
        if plan.offer != nil, let old = stop.offer, old.id != plan.offer?.id { replaced.append(old.lane.name) }
        if plan.cabin != nil, let old = stop.cabin, old != plan.cabin { replaced.append(old.partyLabel) }
        _ = try keepingAllowedBackups { draft in
            try draft.update(key) { leg in
                leg.burn = plan.forecast.quote.burnProfile
                if let offer = plan.offer { leg.offer = offer }
                if let cabin = plan.cabin { leg.cabin = cabin }
                for buy in plan.purchases {
                    leg.purchases.removeAll { $0.item == buy.commodity }
                    leg.purchases.append(PurchaseLimit(item: buy.commodity, quantity: buy.quantity, unitCeiling: VoyageItinerary.maximumQuantity))
                }
                if plan.offer == nil, plan.cabin == nil, !plan.purchases.isEmpty {
                    leg.minimumSpotProceeds = leg.minimumSpotProceeds ?? 0
                }
            }
            return []
        }
        return replaced
    }
}
