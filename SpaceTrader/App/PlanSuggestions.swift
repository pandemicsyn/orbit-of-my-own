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

    /// What a later stop can take: work for its own port, including
    /// parties boarding at arrival or at the next shift, and jobs for a
    /// later stop that may ride through.
    func work(for stop: Int, of draft: VoyageDraft, state: GameState, catalog: GameCatalog) -> [LoadPlan] {
        guard let port = draft.stops[safe: stop]?.port else { return [] }
        let later = Set(draft.ports.dropFirst(stop + 1))
        let direct = (jobs + cabins + spot).filter { $0.destination == port }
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
    /// through with the goods its load needs. The stop keeps its limits,
    /// ceilings, sale and wait; a party for the next shift lengthens the
    /// wait. A charter never shares the cabin with a party. Returns every
    /// planned item the pick replaces and every setting it changes, named,
    /// for the captain's confirmation. `docked` is when the ship is at
    /// the stop's departure dock; a party who would miss its shift after
    /// the stop's planned wait is refused. `departs` is the stop's quoted
    /// departure, which counts its window or latest-departure rule.
    mutating func assign(_ plan: LoadPlan, to key: Int, _ catalog: GameCatalog, docked: GameTime? = nil,
                         departs: GameTime? = nil) throws -> [String] {
        guard let index = itinerary.index(of: key) else {
            throw CommandRejection(reason: .invalidState, message: "This stop is no longer on the plan.")
        }
        let stop = stops[index]
        let from = itinerary.ports[index]
        var leg = stop
        var changes: [String] = []
        let direct = plan.offer.map { $0.destination == stop.port } ?? true
        if let offer = plan.offer {
            if direct {
                if let old = stop.offer, old.id != offer.id { changes.append("Replaces " + Self.jobName(old, catalog) + ".") }
                leg.through.removeAll { $0.id == offer.id }
                leg.offer = offer
            } else if !leg.through.contains(where: { $0.id == offer.id }) {
                leg.through.append(offer)
            }
        }
        if let cabin = plan.cabin, let docked {
            let wait = max(stop.waitSeconds, plan.waitSeconds)
            let waited = GameTime(elapsedSeconds: docked.elapsedSeconds + wait)
            let leaves = max(waited, departs ?? waited)
            if leaves > cabin.closesAt {
                let names = cabin.parties.map(\.lead.name).joined(separator: ", ")
                throw CommandRejection(reason: .offerUnavailable, message: "\(names) must board by \(GameTimeText.stamp(cabin.closesAt)). After the planned \(GameTimeText.interval(wait)) wait the ship leaves \(catalog.portName(from)) at \(GameTimeText.stamp(leaves)): a missed shift. Shorten the wait first.")
            }
        }
        if let cabin = plan.cabin {
            if let old = stop.cabin, old != cabin { changes.append("Replaces " + Self.partyName(old, catalog) + ".") }
            leg.cabin = cabin
        }
        if let cabin = leg.cabin, let charter = leg.jobs.first(where: { $0.lane.exclusiveCabin }) {
            let guest = charter.lane.passenger?.name ?? "A charter guest"
            if plan.cabin != nil {
                changes.append("Replaces \(Self.jobName(charter, catalog)): \(guest) charters the whole cabin.")
                if leg.offer?.id == charter.id { leg.offer = nil }
                leg.through.removeAll { $0.id == charter.id }
            } else {
                changes.append("Replaces \(Self.partyName(cabin, catalog)): \(guest) charters the whole cabin.")
                leg.cabin = nil
            }
        }
        for buy in plan.purchases {
            let good = catalog.good(buy.commodity).lowercased()
            if let at = leg.purchases.firstIndex(where: { $0.item == buy.commodity }) {
                let was = leg.purchases[at].quantity
                // A replaced job's goods are this pick's to use, not extra.
                let replaced = direct && stop.offer.map { $0.id != plan.offer?.id && $0.commodity == buy.commodity } == true
                let now = replaced ? max(was, buy.quantity) : was + buy.quantity
                guard now != was else { continue }
                leg.purchases[at].quantity = now
                changes.append("Buys \(now) × \(good) at \(catalog.portName(from)) instead of \(was), within the same unit ceiling.")
            } else {
                leg.purchases.append(PurchaseLimit(item: buy.commodity, quantity: buy.quantity, unitCeiling: VoyageItinerary.maximumQuantity))
            }
        }
        if plan.offer == nil, plan.cabin == nil, !plan.purchases.isEmpty, leg.minimumSpotProceeds == nil {
            leg.minimumSpotProceeds = 0
            changes.append("Orders sell spare cargo at \(catalog.portName(stop.port)) on arrival, at any price. Set a floor on the stop to change it.")
        }
        let burn = plan.forecast.quote.burnProfile
        if direct, burn != stop.burn {
            leg.burn = burn
            changes.append("The leg to \(catalog.portName(stop.port)) flies \(burn.rawValue.capitalized), as quoted, instead of \(stop.burn.rawValue.capitalized).")
        }
        if plan.cabin != nil, plan.waitSeconds > stop.waitSeconds {
            leg.waitSeconds = plan.waitSeconds
            changes.append("The ship waits \(GameTimeText.interval(plan.waitSeconds)) at \(catalog.portName(from)) for the party’s shift.")
        }
        let placed = leg
        try keepingAllowedBackups { draft in try draft.update(key) { $0 = placed } }
        return changes
    }
}
