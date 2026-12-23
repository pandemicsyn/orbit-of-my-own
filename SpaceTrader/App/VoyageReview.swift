import Foundation
import GameCore
import OrbitalMechanics

// MARK: - Live review

/// Compares one plan with the live dock and its engine quote. Nothing here
/// changes the plan. Each label says what is proposed, aboard, signed,
/// approved, changed or gone, at the stop where it applies.
struct VoyageReview {
    enum Status: Equatable {
        case proposed
        case partlyAboard(have: Int, need: Int)
        case aboard
        /// Signed when a later leg departs from another port.
        case later(StationID)
        case approved
        case changed(String)
        case expired(String)

        var label: String {
            switch self {
            case .proposed: "Planned"
            case .partlyAboard(let have, let need): "\(have)/\(need) aboard"
            case .aboard: "Goods aboard"
            case .later: "Signs later"
            case .approved: "On orders"
            case .changed: "Terms changed"
            case .expired: "No longer available"
            }
        }

        var blocksDeparture: Bool {
            switch self {
            case .changed, .expired: true
            default: false
            }
        }
    }

    struct Job: Identifiable {
        let key: Int
        let planned: FreightOffer
        let live: FreightOffer?
        let status: Status
        var id: String { planned.id }
    }

    struct Party: Identifiable {
        let key: Int
        let planned: CabinReservation
        let live: CabinReservation?
        let status: Status
        var id: Int { key }
    }

    let draft: VoyageDraft
    let quote: ItineraryQuote
    let jobs: [Job]
    let parties: [Party]
    let breaks: [PlanBreak]
    /// Stops approved as orders or in flight. They can't be edited here.
    let locked: Int
    /// Made at a port the hull is not at.
    let elsewhere: Bool
    /// What the first leg can't cover when the engine refuses to sign it
    /// for want of cargo, read from this berth's hold and the plan's buys.
    let shortfall: PlannedLoadShortfall?

    var party: Party? { parties.first { $0.key == draft.first?.key } }
    /// Anything the captain must decide before the first leg flies.
    var blocked: Bool {
        elsewhere || !breaks.isEmpty || quote.stops.first?.issue != nil || quote.authorizationIssue(forFirst: 1) != nil
            || jobs.contains { $0.key == draft.first?.key && $0.status.blocksDeparture }
            || parties.contains { $0.key == draft.first?.key && $0.status.blocksDeparture }
    }
    var attention: Bool { blocked || quote.issue != nil }

    init(draft: VoyageDraft, quote: ItineraryQuote, state: GameState, catalog: GameCatalog, gate: [PassengerOffer]) {
        self.draft = draft
        self.quote = quote
        let port = state.position(of: draft.ship)?.station
        elsewhere = port != draft.origin && !(state.activeJourney?.ship == draft.ship)
        let here = !elsewhere && !state.isTravelling
        locked = state.lockedStops(for: draft.ship)
        breaks = draft.breaks(state, catalog)
        let ship = state.player.ownedShips[draft.ship]
        let now = state.currentTime
        let away = "Planned at \(catalog.portName(draft.origin))."
        var jobs: [Job] = []
        var parties: [Party] = []
        // Free units aboard each first-leg job would take, in signing order.
        let shares = draft.first?.heldShares(from: ship?.freeCargo ?? [:]) ?? [:]
        for (index, stop) in draft.stops.enumerated() {
            let approved = index < locked
            let from = draft.itinerary.ports[index]
            for planned in stop.jobs {
                let status: Status
                var live: FreightOffer?
                if approved {
                    status = .approved
                } else if index > 0 || from != draft.origin {
                    status = .later(from)
                } else if !here {
                    status = .expired(away)
                } else {
                    live = state.board.offers.first { $0.id == planned.id }
                    if let live, !live.isOpen(at: now) {
                        status = .expired("Signing closed \(GameTimeText.deadline(live.acceptUntil)).")
                    } else if live == nil {
                        status = planned.acceptUntil < now
                            ? .expired("Signing closed \(GameTimeText.deadline(planned.acceptUntil)).")
                            : .expired("The posting left the board.")
                    } else if let live, live != planned {
                        status = .changed("Now \(live.lane.payment.credits), due \(GameTimeText.day(live.dueAt)).")
                    } else {
                        let have = shares[planned.id, default: 0]
                        status = have >= planned.quantity ? .aboard
                            : have > 0 ? .partlyAboard(have: have, need: planned.quantity) : .proposed
                    }
                }
                jobs.append(Job(key: stop.key, planned: planned, live: live, status: status))
            }
            if let planned = stop.cabin {
                let status: Status
                var live: CabinReservation?
                if approved {
                    status = .approved
                } else if index > 0 {
                    status = .later(from)
                } else if !here {
                    status = .expired(away)
                } else {
                    live = gate.first { $0.id == planned.destination }?.reserving(planned.partyIDs)
                    if live == nil { status = .expired("The group left the gate.") }
                    else if live != planned { status = .changed("The gate changed this group’s terms.") }
                    else { status = .proposed }
                }
                parties.append(Party(key: stop.key, planned: planned, live: live, status: status))
            }
        }
        self.jobs = jobs
        self.parties = parties
        // Only when the first leg's work stands as planned: a changed or
        // closed posting is named on its own row and blocks first.
        shortfall = here && quote.stops.first?.issue?.reason == .insufficientCargo
            && !jobs.contains { $0.key == draft.first?.key && $0.status.blocksDeparture }
            ? PlannedLoadShortfall(draft: draft, state: state) : nil
    }

    /// Payments the quote promises at this stop. Work whose posting closed
    /// or changed promises nothing until the captain repairs it.
    func deliveries(at index: Int) -> [ItineraryQuote.Commitment] {
        quote.commitments.filter { item in
            guard case .delivered(let at) = item.status, at == index else { return false }
            return !jobs.contains { $0.id == item.offer.id && $0.status.blocksDeparture }
        }
    }

    /// A stop's problem in words, naming the stop and its port: its own
    /// reason, or the earlier stop it waits on.
    func stopIssue(_ index: Int, _ catalog: GameCatalog) -> String? {
        guard let stop = quote.stops[safe: index], let issue = stop.issue ?? stop.limits?.issue else { return nil }
        if let earlier = quote.stops.prefix(index).first(where: { $0.issue != nil }) {
            return "Stop \(index + 1), \(catalog.portName(stop.port)), waits on stop \(earlier.index + 1), \(catalog.portName(earlier.port))."
        }
        // The quote signs the first leg's work in order, so a later job
        // finds the earlier ones' units "already signed". Nothing is signed
        // yet: name the units short for the work, as loaded here and bought.
        if index == 0, stop.issue?.reason == .insufficientCargo, let short = shortfall {
            return "Stop 1, \(catalog.portName(stop.port)): \(short.issue(catalog))"
        }
        return "Stop \(index + 1), \(catalog.portName(stop.port)): \(issue.message)"
    }

    /// The party leaving the ship at this stop, unless its booking lapsed.
    func disembarking(at index: Int) -> CabinReservation? {
        guard let stop = draft.stops[safe: index], let cabin = stop.cabin else { return nil }
        return parties.contains { $0.key == stop.key && $0.status.blocksDeparture } ? nil : cabin
    }

    /// One line for the dock strip: route, then work in order.
    func summary(_ catalog: GameCatalog) -> String {
        var parts: [String] = []
        if !draft.ports.isEmpty { parts.append(draft.ports.map { catalog.portName($0) }.joined(separator: " → ")) }
        if !jobs.isEmpty { parts.append(jobs.count == 1 ? "1 job" : "\(jobs.count) jobs") }
        for party in parties { parts.append(party.planned.partyLabel) }
        for goods in draft.goods { parts.append("buy \(goods.quantity) \(catalog.good(goods.item).lowercased())") }
        return parts.isEmpty ? "No destination yet" : parts.joined(separator: " · ")
    }
}

// MARK: - Cargo for the first leg

/// Free cargo aboard and the plan's unpaid buys at this berth, against the
/// work its first leg signs when it leaves here. Units cover the jobs in
/// the engine's signing order (``ItineraryStop/heldShares(from:)``), so two
/// jobs never count one unit twice and each buy counts once. Cargo actually
/// signed aboard is never counted or offered; it is reported apart. Read
/// only for the boarded hull's plan from this berth with no leg of it on
/// orders or in flight: later legs and approved stops are never inferred.
struct PlannedLoadShortfall: Equatable {
    struct Job: Equatable {
        let id: String
        let lane: String
        let destination: StationID
        let dueAt: GameTime
        let quantity: Int
        /// Units that still cover it.
        let covered: Int
        var short: Int { quantity - covered }
    }

    let item: CommodityID
    /// Where the first leg flies.
    let leg: StationID
    /// Free units counted, after any sale.
    let free: Int
    /// The plan's unpaid buy of this good here.
    let buying: Int
    /// All posted first-leg work of this good.
    let needed: Int
    /// Units aboard already signed to other work, never counted.
    let signed: Int
    /// Every job of this good left short.
    let jobs: [Job]
    /// Units a sale adds to the shortage; zero when nothing is given up.
    let added: Int
    /// Units the leg is short of this good in all.
    var units: Int { jobs.reduce(0) { $0 + $1.short } }

    /// What selling or surrendering `count` free units leaves short, for
    /// the saved plan: the leg's whole shortage of the good and the part
    /// the sale adds. Nil when the sale uncovers no work.
    init?(giving count: Int, of item: CommodityID, state: GameState) {
        let draft = state.player.activeShip.flatMap { VoyageDraft(state.voyagePlan(for: $0)) }
        guard count > 0, let (ship, stop) = Self.signing(draft, state: state) else { return nil }
        self.init(item: item, stop: stop, ship: ship, giving: count)
    }

    /// The good of the first job, in signing order, that `draft`'s first
    /// leg can't cover from this berth now. Nil when every job is covered.
    init?(draft: VoyageDraft, state: GameState) {
        guard let (ship, stop) = Self.signing(draft, state: state) else { return nil }
        var pool = ship.freeCargo
        for buy in stop.purchases { pool[buy.item, default: 0] += buy.quantity }
        let shares = stop.heldShares(from: pool)
        guard let first = (stop.through + [stop.offer].compactMap { $0 })
            .first(where: { shares[$0.id, default: 0] < $0.quantity }) else { return nil }
        self.init(item: first.commodity, stop: stop, ship: ship, giving: 0)
    }

    private init?(item: CommodityID, stop: ItineraryStop, ship: ShipState, giving count: Int) {
        let aboard = ship.freeCargo[item, default: 0]
        let free = max(0, aboard - count)
        let buying = stop.purchases.first { $0.item == item }?.quantity ?? 0
        let before = stop.heldShares(from: [item: aboard + buying])
        let after = stop.heldShares(from: [item: free + buying])
        // In signing order: through work, then the direct job.
        let work = (stop.through + [stop.offer].compactMap { $0 }).filter { $0.commodity == item }
        let jobs = work.compactMap { job -> Job? in
            let covered = after[job.id, default: 0]
            guard covered < job.quantity else { return nil }
            return Job(id: job.id, lane: job.lane.name, destination: job.destination, dueAt: job.dueAt,
                       quantity: job.quantity, covered: covered)
        }
        let shortBefore = work.reduce(0) { $0 + max(0, $1.quantity - before[$1.id, default: 0]) }
        let shortAfter = jobs.reduce(0) { $0 + $1.short }
        guard !jobs.isEmpty, count == 0 || shortAfter > shortBefore else { return nil }
        added = count == 0 ? 0 : shortAfter - shortBefore
        self.item = item
        leg = stop.port
        self.free = free
        self.buying = buying
        needed = work.reduce(0) { Int(clamping: Int128($0) + Int128($1.quantity)) }
        signed = ship.cargo[item, default: 0] - aboard
        self.jobs = jobs
    }

    /// The first leg as it signs at this berth now: only work still posted
    /// here on the planned terms, as the review reads them, for the boarded
    /// hull with no leg of the plan on orders or in flight.
    private static func signing(_ draft: VoyageDraft?, state: GameState) -> (ShipState, ItineraryStop)? {
        guard let draft, let port = state.player.currentStation, let ship = state.player.boardedShip, !state.isTravelling,
              draft.ship == ship.id, draft.origin == port, state.lockedStops(for: ship.id) == 0,
              var stop = draft.first else { return nil }
        let now = state.currentTime
        let open = { (job: FreightOffer) in
            job.origin == port && state.board.offers.first { $0.id == job.id }.map { $0 == job && $0.isOpen(at: now) } == true
        }
        stop.through = stop.through.filter(open)
        if let offer = stop.offer, !open(offer) { stop.offer = nil }
        return (ship, stop)
    }

    /// "7 × Water short for the planned leg to Mars, 1 more than now".
    func headline(_ catalog: GameCatalog) -> String {
        let more = added > 0 && added < units ? ", \(added) more than now" : ""
        return "\(units) × \(catalog.good(item)) short for the planned leg to \(catalog.portName(leg))\(more)"
    }

    /// A job by lane and destination. Named jobs on the same lane to the
    /// same port are numbered among themselves, in signing order.
    private func name(_ job: Job, _ catalog: GameCatalog) -> String {
        let twins = jobs.filter { $0.lane == job.lane && $0.destination == job.destination }
        let place = twins.count > 1 ? (twins.firstIndex(of: job).map { " (posting \($0 + 1))" } ?? "") : ""
        return "\(job.lane) for \(catalog.portName(job.destination))\(place)"
    }

    /// What covers the work: free units and the plan's buy, as counted.
    private var cover: String? {
        let parts = [free > 0 ? "\(free) free aboard" : nil, buying > 0 ? "\(buying) to buy here" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " and ")
    }

    /// Each job left short, where it goes and what covers the leg.
    func detail(_ catalog: GameCatalog) -> String {
        let work = jobs.map { "\(name($0, catalog)): \($0.covered) of \($0.quantity)" }.joined(separator: "; ")
        let counted = cover.map { "Counts \($0)." } ?? "Nothing aboard or bought covers it."
        return "\(work). \(counted) Flight can’t sign short work until the hold has enough."
    }

    /// The first leg's cargo problem: what is short, for which work and
    /// where it goes, what covers the rest, and what to do.
    func issue(_ catalog: GameCatalog) -> String {
        let good = catalog.good(item)
        let names = jobs.map { name($0, catalog) }
        let work = names.count < 3 ? names.joined(separator: " and ")
            : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        var text = "\(units) × \(good) short for \(work). "
            + (cover.map { "Covered \(needed - units) of \(needed): \($0). " } ?? "Nothing aboard or bought covers it. ")
            + "Load \(units) more or raise this stop’s buy."
        if signed > 0 {
            text += " \(signed) aboard \(signed == 1 ? "is" : "are") signed to other work and \(signed == 1 ? "isn’t" : "aren’t") counted."
        }
        return text
    }
}
