import Foundation
import OrbitalMechanics

/// A route that stopped at this berth, read against the hull's one saved
/// plan. Nothing here has authority: the captain repairs the plan's stops
/// in the shared editor and approves them again, or walks away.
///
/// Stop numbers are the plan's. When the plan still carries the unflown
/// legs as authored, its stops (with their keys and any reviewed
/// continuation) are what is reviewed. Otherwise the unflown legs are
/// rebuilt as stops, in order, followed by the plan's continuation when its
/// ports follow on; the saved plan only changes when the captain saves it.
public struct StoppedPlan: Sendable {
    /// A job on a reviewed stop whose posting no longer matches, read from
    /// the board projected at that stop's departure: re-posted on other
    /// terms (`new`), or gone (`new == nil`). Signed freight is never here:
    /// it keeps the terms it was signed on. Only the captain's explicit
    /// choice puts new terms on the plan.
    public struct Requote: Sendable, Equatable, Identifiable {
        public let stop: Int
        public let key: Int
        public let old: FreightOffer
        public let new: FreightOffer?
        /// One per job: a stop may carry a direct job and through jobs.
        public var id: String { "\(key):\(old.id)" }

        public init(stop: Int, key: Int, old: FreightOffer, new: FreightOffer?) {
            self.stop = stop
            self.key = key
            self.old = old
            self.new = new
        }
    }

    /// The reviewed plan with one job's re-posted terms on its own stop:
    /// only that posting changes. The stop's other jobs, party, purchases,
    /// limits and sale, and every other stop, stay exactly as reviewed.
    public func takingNewTerms(_ requote: Requote) throws -> VoyageItinerary {
        try Self.taking(requote, in: itinerary)
    }

    /// `takingNewTerms` on any reviewed itinerary: refused, unchanged, when
    /// that stop no longer carries the old posting.
    public static func taking(_ requote: Requote, in itinerary: VoyageItinerary) throws -> VoyageItinerary {
        guard let new = requote.new else {
            throw CommandRejection(.offerUnavailable, "\(requote.old.lane.name) is no longer posted. Remove it from the stop instead.")
        }
        guard itinerary.stops.indices.contains(requote.stop), itinerary.stops[requote.stop].key == requote.key,
              ([itinerary.stops[requote.stop].offer].compactMap { $0 } + itinerary.stops[requote.stop].through)
                .contains(where: { $0 == requote.old }) else {
            throw CommandRejection(.staleQuote, "The held route changed since you reviewed it. Review it again.")
        }
        var plan = itinerary
        try plan.update(at: requote.stop) { stop in
            if stop.offer == requote.old { stop.offer = new }
            stop.through = stop.through.map { $0 == requote.old ? new : $0 }
        }
        return plan
    }

    public let ship: ShipID
    /// The held run exactly as reviewed. Setting it aside names it, so a
    /// route that changed in another window is never set aside unseen.
    public let run: OrderRun
    /// The saved plan's revision when this was read; nil with no plan.
    /// Restoring the held route names it, so a later edit is never lost.
    public let planRevision: Int?
    /// Why the route stopped, kept on the held run, else the order log.
    public let reason: String
    public let stoppedAt: GameTime
    /// Legs of the approved route that flew and settled before the stop.
    public let completed: Int
    public let total: Int
    /// The unflown legs exactly as last approved.
    public let approved: [ScheduledLeg]
    /// The saved plan's first stops are those legs, as authored, in order.
    public let planMatches: Bool
    /// A plan is saved from this berth but differs from the approved legs:
    /// the captain's own later edits, kept unless they choose otherwise.
    public let planEdited: Bool
    /// What is reviewed: the saved plan when it matches or was edited here,
    /// else the approved legs rebuilt as stops.
    public let itinerary: VoyageItinerary
    /// The approved legs rebuilt as stops, with any continuation. Saving it
    /// restores the stopped route in the editor; it authorizes nothing.
    public let rebuilt: VoyageItinerary
    /// Today's quote of `itinerary` from this berth.
    public let quote: ItineraryQuote
    /// How `itinerary` differs from the approved legs, by stop index.
    public let changes: [RouteChange]
    /// The leg that landed at this berth just before the stop. It settled
    /// once and is never flown or paid again.
    public let landed: VoyageReceipt?
    /// The stop came at landing, after this leg's own settlement: an
    /// authorized sale fell short. The spare cargo is at this berth.
    public let heldAtBerth: Bool
    /// Spare cargo aboard here: never signed freight.
    public let spare: [CommodityID: Int]
    /// Signed freight aboard and still owed, by consignment.
    public let owed: [Consignment]
    /// The first stop today's quote flags or holds for prices.
    public let blockedStop: Int?
    /// Why walking away is the right choice today, when it is.
    public let walkAway: String?
    /// Jobs on the reviewed stops whose postings changed or closed.
    public let requotes: [Requote]
    /// Continuation stops that could not be rebuilt as authored. They are
    /// left off the rebuilt route and named, never flown as bare stops.
    public let unrebuilt: Int

    /// The stop the problem belongs to: the berth itself when the sale at a
    /// landed leg held it; otherwise the stop today's quote flags, which may
    /// be a later leg caught by the departure's recheck, else the first.
    public var stoppedStop: Int? { heldAtBerth ? nil : blockedStop ?? 0 }
}

public extension GameState {
    /// The held route at this berth, if any, as a review of the saved plan.
    func stoppedPlan(
        catalog: GameCatalog,
        planner: GameTransferPlanner = GameTransferPlanner(transferQuoting: DeterministicTransferCalculator())
    ) -> StoppedPlan? {
        guard let run = orders.revision, case .route(let legs) = run.instruction, legs.indices.contains(run.index),
              run.journey == nil, orders.active == nil, !isTravelling, let ship = player.boardedShip, ship.id == run.ship,
              let port = player.currentStation, legs[run.index].origin == port else { return nil }
        let approved = Array(legs[run.index...])
        let entry = orders.entries.first { $0.kind == .stopped }
        let saved = voyagePlan(for: run.ship)?.itinerary
        let matches = saved.map { plan in
            plan.origin == port && plan.stops.count >= approved.count
                && zip(plan.stops, approved).allSatisfy { $0.authored($1) }
        } ?? false
        let tail = continuation(after: approved, ship: run.ship)
        let rebuilt = Self.rebuild(approved, continuation: tail, now: currentTime)
        let edited = !matches && saved?.origin == port
        let itinerary = (matches || edited) ? saved ?? rebuilt : rebuilt
        let quote = itineraryQuote(itinerary, catalog: catalog, planner: planner)
        let shown = quote.stops.map { $0.leg }
        var compared: [ScheduledLeg] = []
        for leg in shown.prefix(approved.count) {
            guard let leg else { break }
            compared.append(leg)
        }
        // Stops the quote could not price are compared as authored.
        for index in compared.count..<min(approved.count, itinerary.stops.count) {
            let stop = itinerary.stops[index]
            let from = index == 0 ? port : itinerary.stops[index - 1].port
            compared.append(CoreLoopCommandHandler(transferQuoting: planner.transferQuoting)
                .resolve(stop, from: from, at: approved[index].departure))
        }
        // A cap that follows the quote is a term only where the quote
        // priced the stop. Unpriced, it stands in for the wallet: never
        // shown as a changed limit.
        for index in compared.indices where itinerary.stops[index].maximumSpend == nil {
            let priced = quote.stops.indices.contains(index) && quote.stops[index].projection != nil
                && quote.stops[index].issue == nil
            if !priced { compared[index].maximumSpend = approved[index].maximumSpend }
        }
        let holds: [[CommodityID: Int]?] = [ship.cargo] + quote.stops.dropLast().map {
            $0.projection?.arrival.player.ownedShips[run.ship]?.cargo
        }
        let requotes = requotes(itinerary, quote: quote)
        var changes = GameTransferPlanner.differences(approved, compared, projections: quote.stops.map(\.projection),
                                                      holds: holds)
        for item in requotes where !changes.contains(where: { $0.leg == item.stop && Self.names($0.kind, item.old) }) {
            changes.append(RouteChange(leg: item.stop, kind: item.new.map { .termsChanged(from: item.old, to: $0) }
                ?? .jobWithdrawn(item.old.lane.name)))
        }
        // Approved legs the rebuild cut are listed by `differences`; the
        // unapproved continuation stops it left off are named on their own.
        let kept = min(approved.count, rebuilt.stops.count)
        let tailDropped = tail.count - (rebuilt.stops.count - kept)
        let unrebuilt = (approved.count - kept) + tailDropped
        if itinerary == rebuilt, tailDropped > 0 {
            changes.append(RouteChange(leg: rebuilt.stops.count, kind: .continuationDropped(tailDropped)))
        }
        changes.sort { $0.leg < $1.leg }
        // The leg before the held one landed here, after these orders began.
        var landed: VoyageReceipt?
        if run.index > 0, legs[run.index - 1].destination == port, let last = ledger.lastVoyage(of: run.ship),
           last.journey.destination == port, last.journey.departedAt >= run.issued, last.journey.arrivesAt <= currentTime {
            landed = last
        }
        // Recorded when the sale after that landing held the route, so it
        // stays true after a later retry, a sale by hand or a long log.
        let atBerth = run.heldAfterLanding != nil && run.heldAfterLanding == landed?.journey.id
        let owed = consignments.filter { $0.ship == run.ship }
        let blocked = quote.stops.first { $0.issue != nil || $0.waitsOnLimits }?.index
        return StoppedPlan(
            ship: run.ship, run: run, planRevision: voyagePlan(for: run.ship)?.revision,
            reason: run.stopReason ?? entry?.message ?? "Orders stopped.", stoppedAt: run.stoppedAt ?? entry?.date ?? currentTime,
            completed: run.index, total: legs.count, approved: approved, planMatches: matches, planEdited: edited,
            itinerary: itinerary, rebuilt: rebuilt, quote: quote, changes: changes, landed: landed,
            heldAtBerth: atBerth, spare: ship.freeCargo, owed: owed, blockedStop: blocked,
            walkAway: Self.walkAway(itinerary, quote: quote, owed: owed, catalog: catalog),
            requotes: requotes, unrebuilt: max(0, unrebuilt))
    }

    /// The change already names this job's posting.
    private static func names(_ kind: RouteChange.Kind, _ job: FreightOffer) -> Bool {
        switch kind {
        case .termsChanged(let from, _): from.id == job.id
        case .jobWithdrawn(let name), .jobReleased(let name): name == job.lane.name
        default: false
        }
    }

    /// Each unsigned job on the plan's stops, read against the board
    /// projected where and when that stop departs: the live board for the
    /// first stop, the landing board before each later one. A posting that
    /// changed is matched by its lane (same route, goods and quantity),
    /// never by a guess at future rates. Stops the quote can't reach are
    /// not judged.
    func requotes(_ itinerary: VoyageItinerary, quote: ItineraryQuote) -> [StoppedPlan.Requote] {
        var result: [StoppedPlan.Requote] = []
        // Signed work keeps the terms it was signed on: never requoted, and
        // never reported withdrawn because its posting left the board.
        let signed = Set(consignments.map(\.offer.id) + ledger.voyages.compactMap { $0.manifest.contract?.id })
        for (index, stop) in itinerary.stops.enumerated() {
            let posted: [FreightOffer]
            if index == 0 {
                posted = board.offers
            } else if quote.stops.indices.contains(index - 1), quote.stops[index - 1].projection != nil {
                posted = quote.stops[index - 1].postedOnArrival
            } else {
                break
            }
            let own = quote.stops.indices.contains(index) ? quote.stops[index].leg?.departure : nil
            let landed = index > 0 && quote.stops.indices.contains(index - 1) ? quote.stops[index - 1].arrival : nil
            let leaves = own ?? landed ?? currentTime
            for job in [stop.offer].compactMap({ $0 }) + stop.through where !signed.contains(job.id) {
                if posted.contains(where: { $0.id == job.id && $0.matches(job) }) { continue }
                // The same work: lane, route, goods and quantity. A posting
                // that changes the cargo is a different job, so the old one
                // is gone. The same posting is preferred, else the nearest
                // re-posting still open when the stop leaves.
                let work = posted.filter { $0.lane.id == job.lane.id && $0.origin == job.origin
                    && $0.destination == job.destination && $0.commodity == job.commodity && $0.quantity == job.quantity }
                let same = work.first { $0.id == job.id && $0.isOpen(at: leaves) }
                    ?? work.filter { $0.isOpen(at: leaves) }
                        .min { abs($0.postedAt.elapsedSeconds - job.postedAt.elapsedSeconds)
                            < abs($1.postedAt.elapsedSeconds - job.postedAt.elapsedSeconds) }
                result.append(StoppedPlan.Requote(stop: index, key: stop.key, old: job, new: same))
            }
        }
        return result
    }

    /// The approved legs as plan stops, in order, with their own work,
    /// limits and responses. A departure still ahead is kept as the ready
    /// time; a passed one leaves when the captain approves again.
    internal static func rebuild(_ legs: [ScheduledLeg], continuation: [ItineraryStop], now: GameTime) -> VoyageItinerary {
        guard let first = legs.first else { return VoyageItinerary(origin: .init(rawValue: "")) }
        var plan = VoyageItinerary(origin: first.origin, readyAt: first.departure > now ? first.departure : nil)
        for leg in legs {
            // An approved leg that can't be appended ends the rebuild: the
            // continuation never follows a different port than authored.
            guard (try? plan.append(leg.destination, burn: leg.burn)) != nil else { return plan }
            let index = plan.stops.count - 1
            func author(_ stop: inout ItineraryStop, response: RouteResponse?) {
                stop.offer = leg.offer
                stop.cabin = leg.cabin
                stop.through = leg.through
                stop.purchases = leg.purchases
                stop.maximumSpend = leg.maximumSpend
                stop.fuelReserve = leg.fuelReserve
                stop.minimumSpotProceeds = leg.minimumSpotProceeds
                // The exact sale approved: Keep, the named units, or (an
                // older leg with a floor and no units) every free unit.
                stop.spareCargo = leg.minimumSpotProceeds == nil ? (leg.spareCargo == .keep ? .keep : nil) : leg.spareCargo
                stop.response = response
            }
            // A backup only stands on the final stop; elsewhere the leg is
            // rebuilt without it and the change is listed. A leg that can't
            // be authored as a stop at all ends the rebuild there, so it and
            // the legs after it are listed as dropped, never emptied.
            if (try? plan.update(at: index, { author(&$0, response: leg.response) })) == nil,
               (try? plan.update(at: index, { author(&$0, response: nil) })) == nil {
                _ = try? plan.remove(at: index)
                return plan
            }
        }
        // The reviewed continuation follows exactly as authored. A stop
        // that can't be copied whole ends the rebuild there: it is never
        // left behind as a bare flight. `StoppedPlan.unrebuilt` names it.
        for stop in continuation {
            guard (try? plan.append(stop.port, burn: stop.burn)) != nil else { break }
            let index = plan.stops.count - 1
            if (try? plan.update(at: index, { copy in
                let key = copy.key
                copy = stop
                copy.key = key
            })) == nil {
                _ = try? plan.remove(at: index)
                break
            }
        }
        return plan
    }

    /// Walking away is right when nothing signed is owed, no work is left
    /// to fly on the reviewed stops, and today's quote can't fly them or
    /// loses money doing so. Signed freight aboard is never walked away from
    /// silently: it is owed at its buyer.
    private static func walkAway(_ itinerary: VoyageItinerary, quote: ItineraryQuote, owed: [Consignment],
                                 catalog: GameCatalog) -> String? {
        guard owed.isEmpty else { return nil }
        let live = itinerary.stops.indices.contains { index in
            itinerary.stops[index].hasWork && quote.stops.indices.contains(index) && quote.stops[index].issue == nil
        }
        guard !live else { return nil }
        let nets = quote.stops.compactMap { $0.projection?.net }
        let net = Int(clamping: nets.reduce(Int128(0)) { $0 + Int128($1) })
        let work = itinerary.stops.contains(where: \.hasWork)
        if work {
            return "The work this route was for can’t be flown today, and nothing signed is owed. Walking away costs nothing: set the held route aside."
        }
        if quote.stops.first?.issue != nil || nets.isEmpty {
            return "Nothing signed is owed and these stops can’t fly as authored today. Walking away costs nothing."
        }
        if net < 0 {
            return "Nothing signed is owed and today’s quote loses \(-net) cr over these stops. Walking away costs nothing."
        }
        return nil
    }
}

/// Signed freight on an approved route, at the leg where it is picked up
/// and the leg where it is due. Queued work is not signed yet; nothing
/// here is income until the buyer pays it.
public struct RouteWork: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// Signs when its leg departs, on these terms. Not signed yet.
        case queued
        /// Signed and aboard, owed at its buyer.
        case signed
        /// Paid by the buyer, once.
        case delivered(payment: Int)
        case released
        /// The deadline passed before delivery; unpaid.
        case lapsed
        case refused
        /// Signed on a leg already flown and closed since; its record is
        /// no longer kept. Never shown as queued.
        case closed
    }

    public let leg: Int
    public let offer: FreightOffer
    /// Signed at this leg's departure; otherwise due at its destination.
    public let pickup: Bool
    public let state: State
}

public extension GameState {
    /// Every pickup and delivery of signed freight on a route's legs:
    /// through freight the legs sign, and freight already signed aboard
    /// that one of its legs delivers. Each job is listed where it is
    /// picked up and where it is due, with its current state.
    func routeWork(_ run: OrderRun) -> [RouteWork] {
        guard case .route(let legs) = run.instruction else { return [] }
        func state(of offer: FreightOffer) -> RouteWork.State {
            let id = Consignment.id(for: offer)
            if consignments.contains(where: { $0.id == id }) { return .signed }
            switch consignmentOutcomes.last(where: { $0.id == id }) {
            case nil: return .queued
            case let outcome?:
                switch outcome.kind {
                case .delivered: return .delivered(payment: outcome.payment)
                case .released: return .released
                case .lapsed: return .lapsed
                case .refused: return .refused
                }
            }
        }
        var work: [RouteWork] = []
        let signedOnRoute = Set(legs.flatMap(\.through).map(\.id))
        // Freight signed before these orders, delivered by one of the legs.
        for held in consignments where held.ship == run.ship && !signedOnRoute.contains(held.offer.id) {
            if let due = legs.indices.first(where: { $0 >= run.index && legs[$0].destination == held.destination }) {
                work.append(RouteWork(leg: due, offer: held.offer, pickup: false, state: .signed))
            }
        }
        for (index, leg) in legs.enumerated() {
            // A leg that has departed signed its work; it is never queued.
            let departed = index < run.index || (index == run.index && run.journey != nil)
            for job in leg.through {
                var now = state(of: job)
                if departed, now == .queued { now = .closed }
                work.append(RouteWork(leg: index, offer: job, pickup: true, state: now))
                if let due = legs.indices.first(where: { $0 >= index && legs[$0].destination == job.destination }) {
                    work.append(RouteWork(leg: due, offer: job, pickup: false, state: now))
                }
            }
        }
        return work.sorted { ($0.leg, $0.pickup ? 0 : 1) < ($1.leg, $1.pickup ? 0 : 1) }
    }
}
