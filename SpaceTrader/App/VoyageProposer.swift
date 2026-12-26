import Foundation
import GameCore
import OrbitalMechanics

extension PlannerIntent {
    var isEmpty: Bool { destination == nil && job == nil && cabin == nil && purchase == nil }
    var target: StationID? { job?.destination ?? cabin?.destination ?? destination }
}

extension CabinReservation {
    /// A single-party toggle on the same posting edits the planned booking
    /// in place. Anything else, such as another group or a party whose
    /// terms changed, replaces it and needs the captain's decision.
    func acceptsEdit(_ next: CabinReservation) -> Bool {
        guard next.origin == origin, next.destination == destination, next.service == service,
              next.postedAt == postedAt, next.closesAt == closesAt else { return false }
        guard partyIDs.symmetricDifference(next.partyIDs).count <= 1 else { return false }
        return parties.allSatisfy { party in next.parties.first { $0.id == party.id }.map { $0 == party } ?? true }
    }
}

/// Builds edits from desk requests: Jobs, Market, Cabin, the chart and
/// Orders. Pure and engine-checked: every candidate passes the same
/// structural rules the save enforces before it is offered. Merges keep
/// every setting the captain made: burn, timing, waits, limits, ceilings,
/// sale and backup. A request that can't share a leg with the plan, or
/// that would change any of them, asks first.
struct VoyageProposer {
    let state: GameState
    let catalog: GameCatalog
    let planner: GameTransferPlanner
    let ship: ShipID
    let port: StationID
    /// Free cargo: signed freight aboard is never counted as stock.
    let held: [CommodityID: Int]

    init?(state: GameState, catalog: GameCatalog, planner: GameTransferPlanner) {
        guard let ship = state.player.activeShip, let port = state.player.currentStation, !state.isTravelling else { return nil }
        self.state = state
        self.catalog = catalog
        self.planner = planner
        self.ship = ship
        self.port = port
        held = state.player.ownedShips[ship]?.freeCargo ?? [:]
    }

    private var now: GameTime { state.currentTime }

    func quote(_ itinerary: VoyageItinerary) -> ItineraryQuote {
        state.itineraryQuote(itinerary, catalog: catalog, planner: planner)
    }

    func propose(_ request: PlannerIntent, onto current: VoyageDraft?) -> VoyageProposal {
        guard !request.isEmpty, let target = request.target, target != port else { return .unchanged }
        guard let plan = current.flatMap({ $0.ship == ship ? $0 : nil }) else {
            return fresh(request, settings: nil, keepTiming: false).map(VoyageProposal.applied) ?? .unchanged
        }
        // A sale the captain authorized (any floor, 0 included) is work: it
        // belongs to that port's buyer and never moves to another silently.
        let authored = plan.hasWork || plan.stops.count > 1 || protects(plan) || plan.stops.contains { $0.backup != nil }
            || plan.stops.contains { $0.minimumSpotProceeds != nil }
        if plan.origin != port {
            if authored { return .choose(choice(.stale, request, target, plan)) }
            return fresh(request, settings: nil, keepTiming: false).map(VoyageProposal.applied) ?? .unchanged
        }
        // The same job re-posted on other terms: compare and swap in place,
        // never replace the plan or drop its party or signed freight.
        if let job = request.job, request.cabin == nil, request.purchase == nil, let old = plan.reposted(job) {
            return .choose(choice(.newTerms, request, target, plan, reason: newTermsReason(old.offer, job, at: old.index, plan)))
        }
        if plan.destination == target { return mergeFirst(request, into: plan, target: target) }
        if !authored {
            // A route with no work is the captain's settings: they carry over.
            // A pure resale (no job, guest or purchase) is only its sale: one
            // that differs from the captain's own sale there asks first, never
            // replacing or dropping it silently. Work carries the captain's
            // sale over as set.
            if request.job == nil, request.cabin == nil, request.purchase == nil,
               let sale = request.sale, let first = plan.first, first.spareCargo != nil || first.minimumSpotProceeds != nil,
               first.disposition != sale {
                return .choose(choice(.suggestion, request, target, plan, reason: suggestionReason(request, plan, target: target)))
            }
            return fresh(request, settings: plan, keepTiming: true).map(VoyageProposal.applied) ?? .unchanged
        }
        if plan.ports.dropFirst().contains(target) { return mergeLater(request, into: plan, target: target) }
        return .choose(choice(.destination, request, target, plan, reason: plannedSales(plan, request, target: target)))
    }

    /// The choice the desks show when the save refused an applied merge.
    func refusal(_ request: PlannerIntent, onto plan: VoyageDraft, reason: String) -> VoyageChoice {
        VoyageChoice(id: UUID(), kind: .refused, ship: ship, port: port, request: request,
                     target: request.target ?? plan.destination ?? port, current: plan, held: held,
                     outcomes: [(.keep, .plan(plan.itinerary, removes: []))], reason: reason)
    }

    /// The plan routes through the buyer of freight already signed aboard.
    /// Its destination is protected: a request never silently rewrites it.
    private func protects(_ plan: VoyageDraft) -> Bool {
        let signed = Set(state.player.ownedShips[ship]?.consignments.map(\.destination) ?? [])
        return plan.ports.contains { signed.contains($0) }
    }

    // MARK: Merges that change no other work

    private func mergeFirst(_ request: PlannerIntent, into plan: VoyageDraft, target: StationID) -> VoyageProposal {
        guard let first = plan.first else { return .unchanged }
        // A Next-loads suggestion (it names its sale) that adds no work but
        // flies or sells differently is compared with the plan, never
        // applied or dropped silently. A chart pick names no sale and
        // never rewrites the planned leg.
        if request.job == nil, request.cabin == nil, request.purchase == nil, let sale = request.sale,
           request.burn != first.burn || sale != first.disposition {
            return .choose(choice(.suggestion, request, target, plan, reason: suggestionReason(request, plan, target: target)))
        }
        if let job = request.job, plan.jobs.contains(where: { $0.id == job.id }), request.cabin == nil, request.purchase == nil {
            return .unchanged
        }
        if let job = request.job, let planned = first.offer, planned.id != job.id {
            return .choose(choice(.sameStop, request, target, plan))
        }
        if let cabin = request.cabin, let planned = first.cabin, !planned.acceptsEdit(cabin) {
            return .choose(choice(.sameStop, request, target, plan))
        }
        // The captain's departure time stays; a party it would strand is
        // not added. Changing the time is the captain's call, in Flight.
        if let cabin = request.cabin,
           let why = Self.shiftConflict(cabin, plan: plan, departs: state.itineraryQuote(plan.itinerary, catalog: catalog, planner: planner).stops.first?.leg?.departure) {
            return .choose(refusal(request, onto: plan, reason: why + " Nothing was added. Change when the plan leaves first."))
        }
        var next = plan
        do {
            try adopt(request, onFirstOf: &next, key: first.key)
        } catch {
            return .choose(choice(.sameStop, request, target, plan))
        }
        if let stop = next.first, let why = manifestConflict(stop, from: port) {
            // Only a party and the leg's cargo can trade places; goods that
            // don't fit together leave the plan as it was.
            if stop.cabin == nil { return .choose(refusal(request, onto: plan, reason: why + " Nothing was added.")) }
            return .choose(choice(.conflict, request, target, plan, reason: why))
        }
        if !plan.backupsLost(in: next, catalog).isEmpty { return .choose(choice(.sameStop, request, target, plan)) }
        if let why = lateOnPlannedBurn(request, next) { return .choose(choice(.burn, request, target, plan, reason: why)) }
        return .applied(next.itinerary)
    }

    private func mergeLater(_ request: PlannerIntent, into plan: VoyageDraft, target: StationID) -> VoyageProposal {
        // A party boards here for the next leg only. Direct-only work has
        // to be the next leg too. Both need the captain to move the stop.
        if request.cabin != nil || request.job.map({ state.throughFreightIssue($0, catalog: catalog) != nil }) == true {
            return .choose(choice(.laterStop, request, target, plan))
        }
        if let job = request.job, plan.jobs.contains(where: { $0.id == job.id }), request.purchase == nil { return .unchanged }
        var next = plan
        do {
            try next.keepingAllowedBackups { next in
                try next.updateFirst { stop in
                    if let job = request.job, !stop.through.contains(where: { $0.id == job.id }) { stop.through.append(job) }
                }
                try next.plan(request.purchase, for: request.job, held: held)
            }
            // The quoted sale goes to that later stop exactly, floored at
            // the plan's own quote there. A different sale the captain set
            // on that stop is never replaced or widened: they choose.
            // An earlier stop's sale may take those goods first: the quote
            // can't promise them there. Work still merges, with that stop's
            // own sale as set; a pure resale has nothing else, so it asks.
            if let sale = request.sale, sale != .keep, let index = next.stops.indices.dropFirst().first(where: { next.stops[$0].port == target }) {
                let stop = next.stops[index]
                let open = stop.spareCargo == nil && stop.minimumSpotProceeds == nil
                let earlier = next.stops[..<index].contains { Self.sellsFirst($0, of: sale) }
                if open, !earlier {
                    try next.authorizeSale(stop.key, units: sale.units, quote: quote)
                } else if (!open && stop.disposition != sale) || (open && earlier), request.job == nil, request.cabin == nil {
                    // A resale, bought here or already aboard: its sale is
                    // the point, so it asks rather than merge without it.
                    return .choose(choice(.laterStop, request, target, plan,
                                          reason: laterSaleReason(sale, at: stop, earlierSale: earlier && open)))
                }
            }
            if let stop = next.first, let why = manifestConflict(stop, from: port) {
                return .choose(refusal(request, onto: plan, reason: why + " Nothing was added."))
            }
            if !plan.backupsLost(in: next, catalog).isEmpty { return .choose(choice(.laterStop, request, target, plan)) }
            return .applied(next.itinerary)
        } catch {
            return .choose(choice(.laterStop, request, target, plan))
        }
    }

    /// Put the request's work on the leg that reaches its port from here.
    func adopt(_ request: PlannerIntent, onFirstOf draft: inout VoyageDraft, key: Int) throws {
        try draft.keepingAllowedBackups { draft in
            try adoptWork(request, onFirstOf: &draft, key: key)
        }
    }

    /// The leg keeps its burn, timing, limits and sale: only work joins.
    private func adoptWork(_ request: PlannerIntent, onFirstOf draft: inout VoyageDraft, key: Int) throws {
        try draft.update(key) { stop in
            if let job = request.job {
                stop.through.removeAll { $0.id == job.id }
                stop.offer = job
            }
            if let cabin = request.cabin { stop.cabin = cabin }
        }
        let earlier = draft.itinerary
        let before = draft.stop(key)
        try draft.plan(request.purchase, for: request.job, held: held)
        // A repeated Market buy of one good keeps a sale of only that good
        // in step with the new buy: the units its buyer takes, or the buy.
        // A floor that was the old quote follows the new quote; a floor the
        // captain set stays. A sale naming other goods is left alone.
        // Only a sale no larger than the earlier buy follows it: a sale
        // that also names goods already aboard is the captain's own.
        if let purchase = request.purchase, request.job == nil, request.cabin == nil, request.sale != .keep, let before,
           let floor = before.minimumSpotProceeds, let sale = before.saleUnits, !sale.keepsEverything,
           sale.lines.allSatisfy({ $0.item == purchase.commodity }),
           let old = before.purchases.first(where: { $0.item == purchase.commodity })?.quantity,
           sale[purchase.commodity] <= old,
           let new = draft.stop(key)?.purchases.first(where: { $0.item == purchase.commodity })?.quantity, new != old {
            let units = request.sale?.units ?? CargoDisposal(selling: [purchase.commodity: new])
            let quoted = earlier.index(of: key).flatMap { quote(earlier).stops[safe: $0]?.limits?.spotProceeds }
            if floor > 0, floor == quoted {
                try draft.authorizeSale(key, units: units, quote: quote)
            } else {
                try draft.update(key) { $0.sell(units, floor: floor) }
            }
        }
        // Goods proposed with no job or party are for sale at that port:
        // exactly the goods bought, floored at their quote. Anything else
        // aboard stays. A sale the captain already chose is kept as is.
        // A Market plan names the units its buyer takes; they carry over.
        if let purchase = request.purchase, request.job == nil, request.cabin == nil, request.sale != .keep,
           let stop = draft.stop(key), !stop.hasWork, stop.spareCargo == nil, stop.minimumSpotProceeds == nil {
            let bought = stop.purchases.first { $0.item == purchase.commodity }?.quantity ?? purchase.quantity
            let units = request.sale?.units ?? CargoDisposal(selling: [purchase.commodity: bought])
            try draft.authorizeSale(key, units: units, quote: quote)
        }
        // A recommendation names its sale: Keep all, every free unit, or the
        // exact units it quoted. A stop with no sale of the captain's takes
        // exactly that, floored at today's quote for those units, never
        // widened or cleared. A sale the captain set on the stop stays;
        // a suggestion that would change it asks first (see `propose`).
        if let sale = request.sale, let stop = draft.stop(key), stop.spareCargo == nil, stop.minimumSpotProceeds == nil {
            switch sale {
            case .keep: break // A stop with no sale and no floor keeps all already.
            case .sell: try draft.authorizeSale(key, units: nil, quote: quote)
            case .sellUnits(let units): try draft.authorizeSale(key, units: units, quote: quote)
            }
        }
        if let boarding = request.boardingTime, request.cabin != nil, draft.timing == .now {
            try draft.setTiming(.at(boarding))
        } else if request.preferWindow, request.cabin == nil, draft.timing == .now, !draft.hasWorkBeyond(request) {
            try draft.setTiming(.window)
        }
    }

    /// A new plan from this berth for the request. A route with no work
    /// passes on all its first leg's settings; replacing a plan keeps only
    /// the captain's reserve and spending cap.
    func fresh(_ request: PlannerIntent, settings: VoyageDraft?, keepTiming: Bool) -> VoyageItinerary? {
        guard let target = request.target else { return nil }
        let carried = settings.flatMap { $0.origin == port ? $0.first : nil }
        let ready = keepTiming && settings?.origin == port ? settings?.itinerary.readyAt : nil
        var draft = VoyageDraft(ship: ship, itinerary: VoyageItinerary(origin: port, readyAt: ready), revision: settings?.revision ?? 0)
        do {
            try draft.itinerary.append(target, burn: request.burn)
            if let carried {
                try draft.updateFirst { stop in
                    stop.fuelReserve = carried.fuelReserve
                    stop.maximumSpend = carried.maximumSpend
                    if keepTiming {
                        stop.waitSeconds = carried.waitSeconds
                        stop.departure = carried.departure
                        stop.minimumSpotProceeds = carried.minimumSpotProceeds
                        stop.spareCargo = carried.spareCargo
                        if case .flexible = carried.response { stop.response = carried.response }
                    }
                }
            }
            if let key = draft.first?.key { try adopt(request, onFirstOf: &draft, key: key) }
            return draft.itinerary
        } catch {
            return nil
        }
    }

    // MARK: Checks

    /// Why these parties can't board the plan's first leg at the moment it
    /// is set to leave: a shift they would miss, or one they aren't ready
    /// for. `departs` is the quoted first departure, which counts a delay,
    /// a wait at the berth and a window or latest-departure rule.
    /// `boarding` is the shift the captain picked for them, if any. A plan
    /// set to leave now with no wait adopts the party's own boarding time.
    static func shiftConflict(_ cabin: CabinReservation, plan: VoyageDraft, departs: GameTime?,
                              boarding: GameTime? = nil) -> String? {
        guard plan.firstLegCabin != cabin, let first = plan.first else { return nil }
        if plan.timing == .now, first.waitSeconds == 0 { return nil }
        let set: GameTime? = if case .at(let time) = plan.timing { time } else { nil }
        guard let leaves = departs ?? set, leaves != boarding ?? cabin.readyAt else { return nil }
        let names = cabin.parties.map(\.lead.name).joined(separator: ", ")
        if leaves > cabin.closesAt {
            return "\(names) must board by \(GameTimeText.stamp(cabin.closesAt)). The plan leaves \(GameTimeText.stamp(leaves)): a missed shift."
        }
        if leaves < cabin.readyAt {
            return "\(names) aren’t ready until \(GameTimeText.stamp(cabin.readyAt)). The plan leaves \(GameTimeText.stamp(leaves))."
        }
        return nil
    }

    /// Why these parties can't share this leg with its jobs: a charter,
    /// too many seats, the wrong service or too many bags.
    func manifestConflict(_ stop: ItineraryStop, from origin: StationID) -> String? {
        guard let hull = state.player.ownedShips[ship] else { return nil }
        let names = stop.cabin.map { $0.parties.map(\.lead.name).joined(separator: ", ") }
        if let cabin = stop.cabin, let names {
            if let charter = stop.jobs.first(where: { $0.lane.exclusiveCabin }) {
                let guest = charter.lane.passenger?.name ?? "A charter guest"
                return "\(guest) has chartered the whole cabin for \(charter.lane.name). \(names) can’t board that leg with them."
            }
            let seats = catalog.hulls[hull.hull]?.passengerSeats(on: hull) ?? 0
            if cabin.seats > seats {
                return "\(names) need \(seatCount(cabin.seats)). This ship has \(seatCount(seats))."
            }
        }
        // The whole leg's load, counted once: the direct job, every job
        // riding through and every planned buy, against free cargo and the
        // hold's own stowage.
        let selection = VoyageSelection(destination: stop.port, burn: stop.burn, offer: stop.offer, cabin: stop.cabin, spareCargo: .keep)
        let buys = Dictionary(stop.purchases.map { ($0.item, $0.quantity) }, uniquingKeysWith: max)
        if let rejection = selection.conflict(on: hull, at: origin, catalog: catalog, through: stop.through, purchases: buys),
           rejection.reason != .wrongStation {
            return names.map { "\($0): \(rejection.message)" } ?? rejection.message
        }
        return nil
    }

    /// The request's job or party misses its deadline on the leg's planned
    /// burn, while the request's own burn was quoted to make it.
    private func lateOnPlannedBurn(_ request: PlannerIntent, _ next: VoyageDraft) -> String? {
        guard let stop = next.first, stop.burn != request.burn, request.job != nil || request.cabin != nil else { return nil }
        let quote = state.itineraryQuote(next.itinerary, catalog: catalog, planner: planner)
        let planned = stop.burn.rawValue.capitalized
        if let job = request.job, let promise = quote.commitments.first(where: { $0.offer.id == job.id }),
           promise.status == .missed || (promise.eta.map { $0 > job.dueAt } ?? false) {
            return "On the planned \(planned) burn, \(job.lane.name) misses its deadline. It was quoted on \(request.burn.rawValue.capitalized)."
        }
        if let cabin = request.cabin, let arrival = quote.stops.first?.arrival, arrival > cabin.dueAt {
            return "On the planned \(planned) burn, \(cabin.partyLabel) misses the connection. They were quoted on \(request.burn.rawValue.capitalized)."
        }
        return nil
    }

    /// An earlier stop whose sale may take goods this sale names: every
    /// free unit, or units of the same goods.
    static func sellsFirst(_ stop: ItineraryStop, of sale: SpareCargoDisposition) -> Bool {
        guard stop.minimumSpotProceeds != nil else { return false }
        guard let earlier = stop.saleUnits, let quoted = sale.units else { return true }
        return !Set(earlier.units.filter { $0.value > 0 }.keys).isDisjoint(with: quoted.units.filter { $0.value > 0 }.keys)
    }
}

extension VoyageDraft {
    /// The stop carrying another posting of `job`'s lane: same route, good
    /// and issuer, a different posting. Signed freight is never matched.
    func reposted(_ job: FreightOffer) -> (index: Int, key: Int, offer: FreightOffer)? {
        for (index, stop) in stops.enumerated() {
            for old in [stop.offer].compactMap({ $0 }) + stop.through where old.id != job.id
                && old.lane.id == job.lane.id && old.origin == job.origin && old.destination == job.destination
                && old.commodity == job.commodity && old.eventID == job.eventID && old.commission == job.commission {
                return (index, stop.key, old)
            }
        }
        return nil
    }

    /// The terms that differ between two postings of one job, old → new.
    static func termChanges(_ old: FreightOffer, _ new: FreightOffer) -> [String] {
        var lines: [String] = []
        if old.lane.payment != new.lane.payment { lines.append("Pays \(old.lane.payment.credits) → \(new.lane.payment.credits) on time") }
        if old.lane.earlyBonus != new.lane.earlyBonus { lines.append("Early bonus \(old.lane.earlyBonus.credits) → \(new.lane.earlyBonus.credits)") }
        if old.lane.priorityBonus != new.lane.priorityBonus {
            lines.append("Priority bonus \(old.lane.priorityBonus.credits) → \(new.lane.priorityBonus.credits)")
        }
        if old.quantity != new.quantity { lines.append("Carries \(old.quantity) → \(new.quantity) units") }
        if old.acceptUntil != new.acceptUntil { lines.append("Sign by \(GameTimeText.stamp(old.acceptUntil)) → \(GameTimeText.stamp(new.acceptUntil))") }
        if old.dueAt != new.dueAt { lines.append("Due \(GameTimeText.stamp(old.dueAt)) → \(GameTimeText.stamp(new.dueAt))") }
        if lines.isEmpty { lines.append("Same terms, posted \(GameTimeText.stamp(new.postedAt))") }
        return lines
    }
}

extension VoyageDraft {
    /// Work other than the request already on the first leg.
    fileprivate func hasWorkBeyond(_ request: PlannerIntent) -> Bool {
        guard let first else { return false }
        return first.jobs.contains { $0.id != request.job?.id } || (first.cabin != nil && first.cabin != request.cabin)
    }
}
