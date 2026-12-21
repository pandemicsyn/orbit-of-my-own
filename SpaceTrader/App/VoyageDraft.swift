import Foundation
import GameCore
import OrbitalMechanics

/// The boarded hull's saved itinerary, as every desk reads and edits it.
/// The plan itself lives in the save (``GameState/voyagePlans``), one per
/// captain and hull. This is a working copy: an edit becomes real only when
/// ``VoyageDrafts/save(_:)`` sends it with the revision it was read at, so
/// another window's change is never overwritten. A draft never buys,
/// signs, books or authorizes anything.
struct VoyageDraft: Equatable, Sendable {
    /// When the first leg may leave.
    enum Timing: Equatable, Sendable {
        /// As soon as the plan is flown or approved.
        case now
        /// The next efficient window for the loaded burn.
        case window
        /// The last departure that still meets the first leg's direct job.
        case latest
        /// Not before this moment: a delay the captain chose or a party's shift.
        case at(GameTime)
    }

    let ship: ShipID
    var itinerary: VoyageItinerary
    /// The saved plan's revision this copy was read at. Zero when none.
    let revision: Int

    init(ship: ShipID, itinerary: VoyageItinerary, revision: Int) {
        self.ship = ship
        self.itinerary = itinerary
        self.revision = revision
    }

    init?(_ plan: VoyagePlan?) {
        guard let plan else { return nil }
        self.init(ship: plan.ship, itinerary: plan.itinerary, revision: plan.revision)
    }

    var origin: StationID { itinerary.origin }
    var stops: [ItineraryStop] { itinerary.stops }
    var ports: [StationID] { stops.map(\.port) }
    var first: ItineraryStop? { stops.first }
    var destination: StationID? { first?.port }

    /// Every job the plan authors, in the order it signs them.
    var jobs: [FreightOffer] { stops.flatMap { $0.jobs } }
    /// Jobs signed when the first leg departs: its direct job and its pickups.
    var firstLegJobs: [FreightOffer] { first?.jobs ?? [] }
    var firstLegCabin: CabinReservation? { first?.cabin }
    var cabins: [CabinReservation] { stops.compactMap(\.cabin) }
    /// Goods the first leg buys at this berth before it departs.
    var goods: [PurchaseLimit] { first?.purchases ?? [] }
    var hasWork: Bool { stops.contains { $0.hasWork || !$0.purchases.isEmpty } }
    var burn: BurnProfile { first?.burn ?? .economy }
    var fuelReserve: Int { first?.fuelReserve ?? 0 }
    /// Spare cargo is sold on arrival only where the captain authorized it,
    /// and only the goods named there.
    var spareCargo: SpareCargoDisposition { first?.disposition ?? .keep }

    var timing: Timing {
        if let ready = itinerary.readyAt { return .at(ready) }
        switch first?.departure {
        case .window?: return .window
        case .latest?: return .latest
        case nil: return .now
        }
    }

    /// The stop with this key, if it is still on the route.
    func stop(_ key: Int) -> ItineraryStop? { itinerary.index(of: key).map { stops[$0] } }

    /// The port this stop's leg departs from.
    func departurePort(of key: Int) -> StationID? {
        guard let index = itinerary.index(of: key) else { return nil }
        return itinerary.ports[index]
    }

    // MARK: Edits. Each one throws the engine's own refusal.

    mutating func update(_ key: Int, _ change: (inout ItineraryStop) -> Void) throws {
        guard let index = itinerary.index(of: key) else {
            throw CommandRejection(reason: .invalidState, message: "This stop is no longer on the plan.")
        }
        try itinerary.update(at: index, change)
    }

    /// Apply to the first stop, the leg that leaves this berth.
    mutating func updateFirst(_ change: (inout ItineraryStop) -> Void) throws {
        guard let key = first?.key else { throw CommandRejection(reason: .invalidState, message: "Choose a destination first.") }
        try update(key, change)
    }

    mutating func setTiming(_ timing: Timing) throws {
        var next = itinerary
        switch timing {
        case .now, .window, .latest: next.readyAt = nil
        case .at(let time): next.readyAt = time
        }
        if !next.stops.isEmpty {
            try next.update(at: 0) { stop in
                stop.waitSeconds = 0
                switch timing {
                case .now, .at: stop.departure = nil
                case .window: stop.departure = .window
                case .latest: stop.departure = .latest
                }
            }
        }
        itinerary = next
    }

    /// Plan the first leg's goods at this berth. A job's goods are topped
    /// up by ``topUp(_:held:adding:)``, whether or not the request names a
    /// buy. A bid with no job sets the quantity it names, never below what
    /// the stop's jobs of that good still need. A unit ceiling the captain
    /// set for the item stays.
    mutating func plan(_ purchase: OrderQuote?, for job: FreightOffer?, held: [CommodityID: Int]) throws {
        if let job { try topUp(job.commodity, held: held, adding: job) }
        guard let purchase, purchase.commodity != job?.commodity else { return }
        let item = purchase.commodity
        try updateFirst { stop in
            Self.setBuy(item, max(Self.need(item, jobs: stop.jobs, held: held), purchase.quantity), on: &stop)
        }
    }

    /// The one rule for a job's goods: every job of that good on the first
    /// leg needs its load, and the free cargo aboard counts once for all of
    /// them. The buy only ever tops up: a larger buy the captain planned
    /// stays, whether the job is new or proposed again. `adding` counts a
    /// job not yet placed on the stop.
    mutating func topUp(_ item: CommodityID, held: [CommodityID: Int], adding job: FreightOffer? = nil) throws {
        try updateFirst { stop in
            let jobs = job.map { job in stop.jobs.contains { $0.id == job.id } ? stop.jobs : stop.jobs + [job] } ?? stop.jobs
            let existing = stop.purchases.first { $0.item == item }?.quantity ?? 0
            Self.setBuy(item, max(Self.need(item, jobs: jobs, held: held), existing), on: &stop)
        }
    }

    /// What `jobs` of `item` need beyond the free cargo aboard.
    static func need(_ item: CommodityID, jobs: [FreightOffer], held: [CommodityID: Int]) -> Int {
        let total = jobs.filter { $0.commodity == item }.reduce(0) { Int(clamping: Int128($0) + Int128($1.quantity)) }
        return max(0, total - held[item, default: 0])
    }

    /// Take one job off the plan, the same way from Jobs and Flight. The
    /// stop's buy of its goods drops by only the units this job alone
    /// needed: other jobs' share and any extra the captain planned stay.
    /// Cargo already aboard stays aboard, and a whole-hold sale on the stop
    /// is held to the goods it sold before, so freed cargo is never sold.
    /// `quote` is the plan as shown; `free` is the free cargo aboard now.
    /// Returns a plain account of the buy and the cargo for the captain.
    mutating func removeJob(_ offer: FreightOffer, quote: ItineraryQuote, free: [CommodityID: Int],
                            catalog: GameCatalog) throws -> String {
        guard let index = stops.firstIndex(where: { $0.jobs.contains { $0.id == offer.id } }) else {
            throw CommandRejection(reason: .invalidState, message: "\(offer.lane.name) is no longer on the plan. Nothing changed.")
        }
        let key = stops[index].key
        // Free goods projected at this leg's dock: aboard now for the
        // first leg, else as the plan lands at the previous stop.
        let held = index == 0 ? free : (quote.stops[safe: index - 1]?.freeCargo ?? [:])
        let item = offer.commodity
        let good = catalog.good(item).lowercased()
        let port = catalog.portName(itinerary.ports[index])
        var account = "\(offer.lane.name) is off the plan."
        // Goods the job freed join the free hold here and further on. A
        // whole-hold sale on any stop from here keeps to what it sold as
        // quoted, so the freed goods stay aboard, as the account says.
        // A stop the plan couldn't quote is left as the captain set it and
        // named: once quoted, its sale would include the freed goods.
        var frozen: [String] = [], kept: [String] = [], unquoted: [String] = []
        for later in stops.indices where later >= index && stops[later].disposition == .sell {
            let name = catalog.portName(stops[later].port)
            guard let sold = quote.stops[safe: later]?.projection?.receipt.manifest.plannedSale else {
                unquoted.append(name)
                continue
            }
            try itinerary.update(at: later) { stop in
                if sold.keepsEverything { stop.keepCargo() } else { stop.spareCargo = .sellUnits(sold) }
            }
            if sold.keepsEverything { kept.append(name) } else { frozen.append(name) }
        }
        var claimed = 0
        try update(key) { stop in
            let before = Self.need(item, jobs: stop.jobs, held: held)
            if stop.offer?.id == offer.id { stop.offer = nil }
            stop.through.removeAll { $0.id == offer.id }
            let after = Self.need(item, jobs: stop.jobs, held: held)
            let planned = stop.purchases.first { $0.item == item }?.quantity ?? 0
            let remaining = max(0, planned - max(0, before - after))
            Self.setBuy(item, remaining, on: &stop)
            if remaining > 0 {
                let why = after > 0 ? "for the other work on this leg" : "as you planned beyond the job"
                account += " The plan still buys \(remaining) × \(good) at \(port) \(why)."
            } else if planned > 0 {
                account += " The plan no longer buys \(good) at \(port)."
            }
            claimed = stop.heldShares(from: held).filter { id, _ in stop.jobs.contains { $0.id == id && $0.commodity == item } }
                .values.reduce(0, +)
        }
        if !frozen.isEmpty {
            account += " The sale of all free cargo at \(frozen.joined(separator: ", ")) keeps to the goods it was quoted to sell."
        }
        if !kept.isEmpty {
            account += " \(kept.joined(separator: ", ")) now keeps all cargo aboard: nothing was quoted to sell there."
        }
        if !unquoted.isEmpty {
            account += " The sale of all free cargo at \(unquoted.joined(separator: ", ")) can’t be quoted yet; once it is, it would include the freed goods. Choose Keep all or the goods to sell there."
        }
        if index == 0, let aboard = free[item], aboard > 0 {
            let own = max(0, aboard - claimed)
            if own > 0 {
                account += unquoted.isEmpty ? " \(own) × \(good) already aboard stays aboard as your cargo."
                    : " \(own) × \(good) already aboard is free cargo again."
            }
            if claimed > 0 { account += " \(claimed) × \(good) aboard now goes to the other work on this leg." }
        }
        return account
    }

    private static func setBuy(_ item: CommodityID, _ quantity: Int, on stop: inout ItineraryStop) {
        if let at = stop.purchases.firstIndex(where: { $0.item == item }) {
            if quantity > 0 { stop.purchases[at].quantity = quantity } else { stop.purchases.remove(at: at) }
        } else if quantity > 0 {
            stop.purchases.append(PurchaseLimit(item: item, quantity: quantity, unitCeiling: VoyageItinerary.maximumQuantity))
        }
    }

    /// The captain's own instructions on a stop, named for a confirmation:
    /// its leg's limits, departure rule and retry, then the wait before it.
    func instructionNames(on key: Int, _ catalog: GameCatalog) -> [String] {
        guard let index = itinerary.index(of: key) else { return [] }
        let wait = stops[index].waitSeconds
        return legInstructionNames(on: key, catalog)
            + (wait > 0 ? ["the \(GameTimeText.interval(wait)) wait at \(catalog.portName(itinerary.ports[index]))"] : [])
    }
}

/// What a route edit removes and changes, in words, for the confirmation
/// the captain answers before anything is saved.
struct RouteEdit: Equatable {
    var removed: [String] = []
    var notes: [String] = []
    var isEmpty: Bool { removed.isEmpty && notes.isEmpty }
}

extension ItineraryStop {
    /// The direct job, then pickups, as signed when this leg departs.
    var jobs: [FreightOffer] { [offer].compactMap { $0 } + through }
}

extension ItineraryStop {
    /// The free units aboard each job on this leg takes, in the engine's
    /// signing order: work riding through signs first, then the direct
    /// job takes what is left. A unit is never counted for two jobs.
    func heldShares(from free: [CommodityID: Int]) -> [String: Int] {
        var left = free
        var shares: [String: Int] = [:]
        for job in through + [offer].compactMap({ $0 }) {
            let take = min(job.quantity, left[job.commodity, default: 0])
            shares[job.id] = take
            left[job.commodity, default: 0] -= take
        }
        return shares
    }
}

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

// MARK: - Structure

/// Work an itinerary can no longer carry as routed: a party left behind at
/// another port, a job signed where it isn't posted, freight with no stop
/// at its buyer, or direct-only work routed through another port. Nothing
/// is removed for it. The captain repairs or removes it.
struct PlanBreak: Hashable, Sendable {
    enum Work: Hashable, Sendable {
        case job(String)
        case party(Set<Int>)
    }
    /// The stop whose leg carries the work.
    let key: Int
    let work: Work
    let message: String
    var isParty: Bool { if case .party = work { true } else { false } }
}

extension VoyageDraft {
    /// Every structural break in this itinerary, by stop.
    func breaks(_ state: GameState, _ catalog: GameCatalog) -> [PlanBreak] {
        var found: [PlanBreak] = []
        let ports = itinerary.ports
        for (index, stop) in stops.enumerated() {
            let from = ports[index]
            let later = Set(ports.dropFirst(index + 1))
            if let cabin = stop.cabin {
                if cabin.origin != from {
                    found.append(PlanBreak(key: stop.key, work: .party(cabin.partyIDs), message:
                        "\(cabin.partyLabel) boards at \(catalog.portName(cabin.origin)), but this leg leaves \(catalog.portName(from))."))
                } else if cabin.destination != stop.port {
                    found.append(PlanBreak(key: stop.key, work: .party(cabin.partyIDs), message:
                        "\(cabin.partyLabel) travels to \(catalog.portName(cabin.destination)), not \(catalog.portName(stop.port))."))
                }
            }
            if let offer = stop.offer {
                if offer.origin != from {
                    found.append(PlanBreak(key: stop.key, work: .job(offer.id), message:
                        "\(offer.lane.name) signs at \(catalog.portName(offer.origin)), but this leg leaves \(catalog.portName(from))."))
                } else if offer.destination != stop.port {
                    found.append(PlanBreak(key: stop.key, work: .job(offer.id), message:
                        "\(offer.lane.name) delivers to \(catalog.portName(offer.destination)), not \(catalog.portName(stop.port))."))
                }
            }
            for job in stop.through {
                if job.origin != from {
                    found.append(PlanBreak(key: stop.key, work: .job(job.id), message:
                        "\(job.lane.name) signs at \(catalog.portName(job.origin)), but this leg leaves \(catalog.portName(from))."))
                } else if let issue = state.throughFreightIssue(job, catalog: catalog) {
                    found.append(PlanBreak(key: stop.key, work: .job(job.id), message: issue.message))
                } else if !later.contains(job.destination) && job.destination != stop.port {
                    found.append(PlanBreak(key: stop.key, work: .job(job.id), message:
                        "\(job.lane.name) has no stop at \(catalog.portName(job.destination)) after \(catalog.portName(from))."))
                }
            }
        }
        return found
    }

    /// What `candidate` breaks that this plan doesn't, in words, for the
    /// confirmation before the edit. Parties are listed first.
    func newBreaks(_ candidate: VoyageDraft, _ state: GameState, _ catalog: GameCatalog) -> [PlanBreak] {
        let before = Set(breaks(state, catalog).map(\.work))
        return candidate.breaks(state, catalog).filter { !before.contains($0.work) }
            .sorted { $0.isParty && !$1.isParty }
    }

    /// The work authored on a stop, named for a removal confirmation.
    func workNames(on key: Int, _ catalog: GameCatalog) -> [String] {
        guard let stop = stop(key) else { return [] }
        var names = stop.jobs.map { Self.jobName($0, catalog) }
        if let cabin = stop.cabin { names.append(Self.partyName(cabin, catalog)) }
        names += stop.purchases.map { purchaseName($0, at: itinerary.ports[itinerary.index(of: key) ?? 0], catalog) }
        if let floor = stop.minimumSpotProceeds { names.append(saleName(floor, of: stop, catalog)) }
        return names + instructionNames(on: key, catalog)
    }

    /// A job in full: its name, load, signing port and buyer.
    static func jobName(_ job: FreightOffer, _ catalog: GameCatalog) -> String {
        let charter = job.lane.exclusiveCabin ? ", \(job.lane.passenger?.name ?? "a guest")’s charter" : ""
        return "\(job.lane.name) (\(job.quantity) × \(catalog.good(job.commodity).lowercased()), signs at \(catalog.portName(job.origin)) for \(catalog.portName(job.destination))\(charter))"
    }

    /// Parties in full: every lead's name, where they board and leave.
    static func partyName(_ cabin: CabinReservation, _ catalog: GameCatalog) -> String {
        "\(cabin.parties.map(\.lead.name).joined(separator: ", ")) (\(seatCount(cabin.seats)), boards at \(catalog.portName(cabin.origin)) for \(catalog.portName(cabin.destination)))"
    }

    func purchaseName(_ buy: PurchaseLimit, at port: StationID, _ catalog: GameCatalog) -> String {
        let ceiling = buy.unitCeiling < VoyageItinerary.maximumQuantity ? " (at most \(buy.unitCeiling.credits) a unit)" : ""
        return "buying \(buy.quantity) × \(catalog.good(buy.item).lowercased()) at \(catalog.portName(port))\(ceiling)"
    }

    func saleName(_ floor: Int, of stop: ItineraryStop, _ catalog: GameCatalog) -> String {
        "the sale of \(stop.saleGoods(catalog)) at \(catalog.portName(stop.port))" + (floor > 0 ? " for at least \(floor.credits)" : "")
    }

    /// Authorize the sale at a stop of exactly `units`, or of every free
    /// unit when nil, floored at what the plan quotes for those units now.
    /// An empty selection keeps everything. Nothing else on the plan moves.
    mutating func authorizeSale(_ key: Int, units: CargoDisposal?, quote: (VoyageItinerary) -> ItineraryQuote) throws {
        // With no price to floor at (the stop can't be quoted yet), the
        // floor the captain had stays; a new sale starts at zero, shown.
        let previous = stop(key)?.minimumSpotProceeds ?? 0
        try update(key) { $0.sell(units, floor: 0) }
        guard let index = itinerary.index(of: key), stops[index].minimumSpotProceeds != nil else { return }
        let floor = quote(itinerary).stops[safe: index]?.limits?.spotProceeds ?? previous
        try update(key) { $0.sell(units, floor: floor) }
    }
}

// MARK: - Route edits that keep work

extension VoyageDraft {
    /// The dock call the leg at `index` departs from: nil for this berth,
    /// otherwise the key of the stop that arrived there. Goods and waits are
    /// instructions for a dock call, so they stay with it when stops move.
    func departureVisit(_ index: Int) -> Int? { index == 0 ? nil : stops[safe: index - 1]?.key }

    static func departureRule(_ departure: StopDeparture?) -> String {
        switch departure {
        case .window?: "at the next window"
        case .latest?: "at the latest departure for its job"
        case nil: "as soon as it may"
        }
    }

    /// Limits that belong to a stop's own leg, named: cap, reserve,
    /// departure rule and retry. Its wait belongs to the dock call.
    func legInstructionNames(on key: Int, _ catalog: GameCatalog) -> [String] {
        guard let index = itinerary.index(of: key) else { return [] }
        let stop = stops[index]
        let from = catalog.portName(itinerary.ports[index])
        let leg = "the leg to \(catalog.portName(stop.port))"
        var names: [String] = []
        if let cap = stop.maximumSpend { names.append("the \(cap.credits) spending cap on \(leg)") }
        if stop.fuelReserve > 0 { names.append("the fuel reserve of \(stop.fuelReserve) on \(leg)") }
        if stop.departure != nil { names.append("leaving \(from) \(Self.departureRule(stop.departure))") }
        if case .flexible(let days)? = stop.response { names.append("retrying \(leg) for \(days) \(days == 1 ? "day" : "days")") }
        return names
    }

    /// After a reorder, insert or removal, keep every instruction where the
    /// captain set it. Goods and waits stay with their dock call and go to
    /// whichever leg now leaves it; caps, reserves, burns, sales, departure
    /// rules and retries stay on their own leg. A job or party whose leg no
    /// longer suits it moves to a leg that leaves its port, the same dock
    /// call first; anything that can't be placed stays, and
    /// ``breaks(_:_:)`` names it. Every move and drop is listed for the
    /// captain's confirmation. Nothing is silently merged or overwritten.
    mutating func rehome(from old: VoyageDraft, _ state: GameState, _ catalog: GameCatalog) throws -> RouteEdit {
        var stops = itinerary.stops
        let ports = itinerary.ports
        var edit = RouteEdit()
        let alive = Set(stops.map(\.key))
        var departing: [Int?: Int] = [:]
        for index in stops.indices { departing[departureVisit(index)] = index }

        // Goods and waits: the dock call's own.
        for index in stops.indices {
            stops[index].purchases = []
            stops[index].waitSeconds = 0
        }
        for (oldIndex, was) in old.stops.enumerated() where !was.purchases.isEmpty || was.waitSeconds > 0 {
            let visit = old.departureVisit(oldIndex)
            let port = old.itinerary.ports[oldIndex]
            let at = catalog.portName(port)
            let wait = GameTimeText.interval(was.waitSeconds)
            if visit.map(alive.contains) ?? true, let index = departing[visit] {
                stops[index].purchases = was.purchases
                stops[index].waitSeconds = was.waitSeconds
                guard stops[index].key != was.key else { continue }
                let to = catalog.portName(stops[index].port), from = catalog.portName(was.port)
                if !was.purchases.isEmpty {
                    let goods = was.purchases.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
                    var note = "Buying \(goods) at \(at) now loads for the leg to \(to) instead of \(from)."
                    if alive.contains(was.key), let cap = was.maximumSpend {
                        note += " The \(cap.credits) cap stays on the leg to \(from)."
                    }
                    if let cap = stops[index].maximumSpend { note += " The leg to \(to) keeps its own \(cap.credits) cap." }
                    edit.notes.append(note)
                }
                if was.waitSeconds > 0 {
                    edit.notes.append("The \(wait) wait at \(at) now comes before the leg to \(to) instead of \(from).")
                }
            } else {
                edit.removed += was.purchases.map { old.purchaseName($0, at: port, catalog) }
                if was.waitSeconds > 0 { edit.removed.append("the \(wait) wait at \(at)") }
            }
        }
        if let was = old.first, let now = stops.first, was.key != now.key, was.departure != now.departure {
            edit.notes.append("The first leg, now to \(catalog.portName(now.port)), leaves \(Self.departureRule(now.departure)) by its own setting, not \(Self.departureRule(was.departure)).")
        }

        // Work: each job and party on a leg that leaves where it signs or boards.
        var jobs: [(job: FreightOffer, home: Int, visit: Int?)] = []
        var parties: [(cabin: CabinReservation, home: Int, visit: Int?)] = []
        for index in stops.indices {
            let from = ports[index]
            let visit = old.itinerary.index(of: stops[index].key).map { old.departureVisit($0) } ?? departureVisit(index)
            if let offer = stops[index].offer, offer.origin != from || offer.destination != stops[index].port {
                jobs.append((offer, index, visit))
                stops[index].offer = nil
            }
            // A pickup bound for this stop's own port becomes its direct job.
            for job in stops[index].through where job.origin != from || !ports[(index + 2)...].contains(job.destination) {
                jobs.append((job, index, visit))
            }
            stops[index].through.removeAll { job in jobs.contains { $0.job.id == job.id } }
            if let cabin = stops[index].cabin, cabin.origin != from || cabin.destination != stops[index].port {
                parties.append((cabin, index, visit))
                stops[index].cabin = nil
            }
        }
        // Clear first so no intermediate state holds a job twice.
        let stripped = stops
        for index in stripped.indices { try itinerary.update(at: index) { $0 = stripped[index] } }
        for (job, home, visit) in jobs {
            let legs = stops.indices.filter { ports[$0] == job.origin && stops[$0...].contains { $0.port == job.destination } }
            let leg = legs.first { departureVisit($0) == visit } ?? legs.first
            let direct = state.throughFreightIssue(job, catalog: catalog)
            if let leg, stops[leg].port == job.destination, stops[leg].offer == nil {
                stops[leg].offer = job
            } else if let leg, direct == nil {
                stops[leg].through.append(job)
                if leg != home || old.stop(stops[leg].key)?.through.contains(where: { $0.id == job.id }) != true {
                    edit.notes.append("\(job.lane.name) still signs at \(catalog.portName(job.origin)) and rides through to \(catalog.portName(job.destination)).")
                }
            } else {
                // Left where it was: the plan flags it for the captain.
                if stops[home].offer == nil, stops[home].port == job.destination { stops[home].offer = job }
                else { stops[home].through.append(job) }
            }
        }
        for (cabin, home, visit) in parties {
            let legs = stops.indices.filter { ports[$0] == cabin.origin && stops[$0].port == cabin.destination && stops[$0].cabin == nil }
            stops[(legs.first { departureVisit($0) == visit } ?? legs.first) ?? home].cabin = cabin
        }
        // "The latest departure for its job" needs that job on the leg.
        // A leg whose direct job moved away leaves as soon as it may, named.
        for index in stops.indices where stops[index].departure == .latest && stops[index].offer == nil {
            stops[index].departure = nil
            let from = catalog.portName(ports[index])
            edit.removed.append("leaving \(from) at the latest departure for its job: no job is signed for that leg now")
        }
        let placed = stops
        for index in placed.indices { try itinerary.update(at: index) { $0 = placed[index] } }
        return edit
    }

    /// Add a blank stop before the stop at `index`: an insertion before
    /// that stop's deliveries, which still reach it afterwards.
    mutating func insertStop(_ port: StationID, before index: Int, _ state: GameState, _ catalog: GameCatalog) throws -> RouteEdit {
        let old = self
        return try keepingAllowedBackups {
            try $0.itinerary.insert(port, at: index, burn: $0.stops[safe: index]?.burn ?? $0.burn)
            return try $0.rehome(from: old, state, catalog)
        }
    }

    /// Add a blank stop after the last one.
    mutating func extend(_ port: StationID) throws {
        try keepingAllowedBackups {
            try $0.itinerary.append(port, burn: $0.stops.last?.burn ?? $0.burn)
        }
    }

    /// Move a stop. Work stays with the port where it signs or boards;
    /// goods and waits with their dock call; limits with their leg.
    mutating func moveStop(_ key: Int, to target: Int, _ state: GameState, _ catalog: GameCatalog) throws -> RouteEdit {
        guard let index = itinerary.index(of: key) else { throw CommandRejection(reason: .invalidState, message: "This stop is no longer on the plan.") }
        let old = self
        return try keepingAllowedBackups {
            try $0.itinerary.move(from: index, to: target)
            return try $0.rehome(from: old, state, catalog)
        }
    }

    /// Remove a stop with the work bound for its port, its sale and its
    /// leg's own limits. Pickups for later ports, and the goods and wait of
    /// the dock call it left from, pass to the next leg, which now leaves
    /// that dock call. Goods and a wait set for the removed port's own dock
    /// call go, named. Returns everything removed and moved.
    mutating func removeStop(_ key: Int, _ state: GameState, _ catalog: GameCatalog) throws -> RouteEdit {
        guard let index = itinerary.index(of: key) else { throw CommandRejection(reason: .invalidState, message: "This stop is no longer on the plan.") }
        let old = self
        let stop = stops[index]
        let from = itinerary.ports[index]
        var removed: [String] = []
        if let offer = stop.offer { removed.append(Self.jobName(offer, catalog)) }
        if let cabin = stop.cabin { removed.append(Self.partyName(cabin, catalog)) }
        let carried = stop.through.filter { $0.destination != stop.port }
        removed += stop.through.filter { $0.destination == stop.port }.map { Self.jobName($0, catalog) }
        if index + 1 >= stops.count { removed += carried.map { Self.jobName($0, catalog) } }
        if let floor = stop.minimumSpotProceeds { removed.append(saleName(floor, of: stop, catalog)) }
        removed += legInstructionNames(on: key, catalog)
        var edit = try keepingAllowedBackups { draft -> RouteEdit in
            if index + 1 < draft.stops.count {
                let next = draft.stops[index + 1].key
                try draft.itinerary.update(at: index) { $0.through = [] }
                try draft.update(next) { leg in
                    leg.through += carried.filter { job in !leg.through.contains { $0.id == job.id } }
                }
            }
            try draft.itinerary.remove(at: index)
            guard !draft.itinerary.stops.isEmpty else {
                var gone = stop.purchases.map { old.purchaseName($0, at: from, catalog) }
                if stop.waitSeconds > 0 { gone.append("the \(GameTimeText.interval(stop.waitSeconds)) wait at \(catalog.portName(from))") }
                return RouteEdit(removed: gone)
            }
            return try draft.rehome(from: old, state, catalog)
        }
        edit.removed = removed + edit.removed
        return edit
    }
}

extension VoyageDraft {
    /// Run a route change with backup loads set aside, then put each back
    /// where the engine still allows one: the final stop, with no signed or
    /// passenger work. ``backupsLost(in:_:)`` names any that can't return.
    @discardableResult
    mutating func keepingAllowedBackups<Result>(_ change: (inout VoyageDraft) throws -> Result) throws -> Result {
        var backups: [Int: AlternateLoad] = [:]
        for index in stops.indices {
            guard case .adaptive(let load) = stops[index].response else { continue }
            backups[stops[index].key] = load
            try itinerary.update(at: index) { $0.response = nil }
        }
        let result = try change(&self)
        for (key, load) in backups {
            if let index = itinerary.index(of: key), AlternateLoad.allowed(on: index, of: self) {
                try itinerary.update(at: index) { $0.response = .adaptive(load) }
            }
        }
        return result
    }

    /// Backup loads this plan approves that `next` no longer does, named.
    func backupsLost(in next: VoyageDraft, _ catalog: GameCatalog) -> [String] {
        stops.compactMap { stop in
            guard case .adaptive(let load) = stop.response else { return nil }
            if case .adaptive(let kept)? = next.stop(stop.key)?.response, kept == load { return nil }
            // Name the rule this edit broke: a stop that is no longer last,
            // or one that now carries signed or passenger work.
            let why: String
            if let index = next.itinerary.index(of: stop.key) {
                why = index == next.stops.count - 1 ? "a stop with signed or passenger work can’t divert" : "only the final stop can divert"
            } else {
                why = "its stop is removed"
            }
            return "the backup load to \(catalog.portName(load.destination)) (\(why))"
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - Requests from the desks

/// A request that would move, replace or drop planned work, or that can't
/// share a leg with it. The plan is untouched until the captain picks one
/// of the offered options.
struct VoyageChoice: Equatable, Identifiable {
    enum Kind: Equatable {
        /// The request is for a port that isn't on the route.
        case destination
        /// Another contract or party for a stop already on the route.
        case sameStop
        /// Work that can only fly direct, or a party, for a later stop.
        case laterStop
        /// The plan was made at another port.
        case stale
        /// The request can't share its leg with the planned work: a
        /// charter, too many seats or too many bags. ``reason`` says which.
        case conflict
        /// On the leg's planned burn the request's work arrives late.
        case burn
        /// A suggestion with no new work for the plan's next stop, flown on
        /// another burn or with another sale. The plan stays unless the
        /// captain takes the suggestion's terms.
        case suggestion
        /// A job the plan carries was re-posted on other terms. Only the
        /// posting changes, on its own stop; ``reason`` names the terms.
        case newTerms
        /// The save refused the change. Nothing changed; ``reason`` says why.
        case refused
    }

    enum Option: String, CaseIterable, Identifiable {
        /// Leave the plan as it is.
        case keep
        /// Remove the listed work and plan the request instead.
        case replace
        /// Fly to the requested port first. Freight signed here still goes
        /// to its own port.
        case stopFirst
        /// Continue to the requested port after the last stop.
        case stopAfter
        /// Make the requested later stop the next one.
        case flyFirst
        /// Keep the old plan's later stops, flown from this port.
        case continueHere
        /// Add the work and fly the leg on the request's burn instead.
        case adoptBurn
        /// Fly the next stop on the suggestion's burn and sale.
        case adoptSuggestion
        /// Put the re-posted job's terms on the stop that carries it.
        case useNewTerms
        var id: String { rawValue }
    }

    /// One option's result, or why it can't be offered. `removes` lists, in
    /// words, everything the option drops or moves.
    enum Outcome: Equatable {
        case plan(VoyageItinerary?, removes: [String])
        case unavailable(String)
    }

    let id: UUID
    let kind: Kind
    let ship: ShipID
    /// Where the ship is docked now.
    let port: StationID
    let request: PlannerIntent
    let target: StationID
    let current: VoyageDraft
    /// Free cargo aboard when the request was made.
    let held: [CommodityID: Int]
    /// Every option the dialog lists or explains, in order.
    let outcomes: [(Option, Outcome)]
    /// Why the request can't simply join, for a conflict, a late burn or a
    /// refusal.
    var reason: String?

    var options: [Option] {
        outcomes.compactMap { option, outcome in if case .plan = outcome { option } else { nil } }
    }

    var unavailable: [(Option, String)] {
        outcomes.compactMap { option, outcome in if case .unavailable(let why) = outcome { (option, why) } else { nil } }
    }

    func outcome(_ option: Option) -> Outcome? { outcomes.first { $0.0 == option }?.1 }

    static func == (a: VoyageChoice, b: VoyageChoice) -> Bool { a.id == b.id }
}

enum VoyageProposal: Equatable {
    /// The request merged without changing other work. Nil clears the plan.
    case applied(VoyageItinerary)
    case choose(VoyageChoice)
    /// The request only opens the plan.
    case unchanged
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

    private func quote(_ itinerary: VoyageItinerary) -> ItineraryQuote {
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
    private func adopt(_ request: PlannerIntent, onFirstOf draft: inout VoyageDraft, key: Int) throws {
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
    private func fresh(_ request: PlannerIntent, settings: VoyageDraft?, keepTiming: Bool) -> VoyageItinerary? {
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
            let seats = catalog.hulls[hull.hull]?.passengerSeats ?? 0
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

    /// Signed freight aboard that `next` no longer delivers on time, though
    /// `plan` does, named with what it costs.
    private func signedLosses(_ next: VoyageDraft, against plan: VoyageDraft) -> [String] {
        guard let signed = state.player.ownedShips[ship]?.consignments, !signed.isEmpty else { return [] }
        let before = deliveredOnTime(plan), after = deliveredOnTime(next)
        return signed.filter { before.contains($0.offer.id) && !after.contains($0.offer.id) }.map { item in
            let port = catalog.portName(item.destination)
            let job = "\(item.offer.lane.name) (\(item.offer.quantity) × \(catalog.good(item.offer.commodity).lowercased()))"
            return next.ports.contains(item.destination)
                ? "Reaches \(port) too late for signed \(job), due by \(GameTimeText.stamp(item.dueAt)). It stays signed aboard and earns nothing on this plan."
                : "Skips \(port). Signed \(job) remains due there by \(GameTimeText.stamp(item.dueAt)) and stays aboard."
        }
    }

    /// Signed postings this plan's own quote delivers on time, by id.
    private func deliveredOnTime(_ draft: VoyageDraft) -> Set<String> {
        Set(quote(draft.itinerary).commitments.filter { $0.isDelivered && $0.issue == nil }.map(\.offer.id))
    }

    // MARK: Choices

    private func choice(_ kind: VoyageChoice.Kind, _ request: PlannerIntent, _ target: StationID,
                        _ plan: VoyageDraft, reason: String? = nil) -> VoyageChoice {
        var outcomes: [(VoyageChoice.Option, VoyageChoice.Outcome)] = [(.keep, .plan(plan.itinerary, removes: []))]
        switch kind {
        case .destination:
            outcomes.append((.stopFirst, stopFirst(request, target, plan)))
            outcomes.append((.stopAfter, stopAfter(request, target, plan)))
            outcomes.append((.replace, replace(request, kind, plan)))
        case .laterStop:
            outcomes.append((.flyFirst, flyFirst(request, target, plan)))
            outcomes.append((.replace, replace(request, kind, plan)))
        case .stale:
            outcomes.append((.continueHere, continueHere(plan)))
            outcomes.append((.replace, replace(request, kind, plan)))
        case .sameStop:
            outcomes.append((.replace, replace(request, kind, plan)))
        case .conflict:
            outcomes.append((.replace, replaceConflict(request, plan)))
        case .burn:
            outcomes.append((.adoptBurn, adoptBurn(request, plan)))
            outcomes.append((.replace, replace(request, kind, plan)))
        case .suggestion:
            outcomes.append((.adoptSuggestion, plan.destination == target ? adoptSuggestion(request, plan) : freshSuggestion(request, plan)))
        case .newTerms:
            outcomes.append((.useNewTerms, useNewTerms(request, plan)))
        case .refused:
            break
        }
        var reason = reason
        // Replacing for a party drops the planned job; its goods already
        // bought stay aboard. Keeping it, they ride with the job.
        let replaces = outcomes.contains { if $0.0 == .replace, case .plan = $0.1 { true } else { false } }
        if kind == .conflict, replaces, request.cabin != nil, request.job?.id != plan.first?.offer?.id,
           let paid = paidGoods(for: plan), !paid.isEmpty {
            let sale = plan.first?.minimumSpotProceeds.map { floor in
                " Orders offer it for sale at \(catalog.portName(plan.first?.port ?? port))" + (floor > 0 ? ", never below \(floor.credits)." : ".")
            } ?? ""
            reason = (reason ?? "") + "\nIf you replace the job, \(paid) stays aboard as your own cargo; if you keep it, it rides with the job." + sale
        }
        return VoyageChoice(id: UUID(), kind: kind, ship: ship, port: port, request: request, target: target,
                            current: plan, held: held, outcomes: outcomes, reason: reason)
    }

    /// Goods already aboard and paid for that the first leg's job carries.
    private func paidGoods(for plan: VoyageDraft) -> String? {
        guard let first = plan.first, let job = first.offer, let have = held[job.commodity], have > 0 else { return nil }
        // Jobs riding through take their share of the held goods first:
        // only what the direct job alone used is freed by replacing it.
        let others = first.through.filter { $0.commodity == job.commodity }.reduce(0) { $0 + $1.quantity }
        let freed = min(max(0, have - others), job.quantity)
        guard freed > 0 else { return nil }
        return "the \(freed) × \(catalog.good(job.commodity).lowercased()) already bought"
    }

    /// The new port becomes the first stop. Work signed here for the old
    /// first stop still signs here and rides through to its own port. A
    /// party boarding here for the old first stop can't, so the option is
    /// explained instead.
    private func stopFirst(_ request: PlannerIntent, _ target: StationID, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        // A resale sold here first would take goods a later stop's sale names.
        if let sale = request.sale, sale != .keep, request.job == nil, request.cabin == nil,
           let later = plan.stops.first(where: { Self.sellsFirst($0, of: sale) }), let floor = later.minimumSpotProceeds {
            return .unavailable("Selling those goods at \(catalog.portName(target)) first would take them from \(plan.saleName(floor, of: later, catalog)). Replace the plan, or set each stop’s sale in the plan.")
        }
        // Work with a quoted sale joins; the sale stays off the new stop
        // when a later stop's sale names those goods, and that is said.
        var request = request
        var withheld: String?
        if let sale = request.sale, sale != .keep, let later = plan.stops.first(where: { Self.sellsFirst($0, of: sale) }),
           let floor = later.minimumSpotProceeds {
            request.sale = nil
            withheld = "\(catalog.portName(target)) doesn’t take this quote’s sale: those goods stay for \(plan.saleName(floor, of: later, catalog))."
        }
        var next = plan
        var edit: RouteEdit
        do {
            edit = try next.insertStop(target, before: 0, state, catalog)
            guard let key = next.first?.key else { return .unavailable("This plan can’t take another stop.") }
            try next.update(key) { $0.burn = request.burn }
            try adopt(request, onFirstOf: &next, key: key)
            if let withheld { edit.notes.append(withheld) }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This plan can’t take another stop.")
        }
        if let stop = next.first, let why = manifestConflict(stop, from: port) { return .unavailable(why) }
        return checked(next, against: plan, edit)
    }

    /// The new port is added after the last stop. A party or direct-only
    /// job for it can't board or sign here for a later leg.
    private func stopAfter(_ request: PlannerIntent, _ target: StationID, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        let last = plan.ports.last.map { catalog.portName($0) } ?? catalog.portName(port)
        if let cabin = request.cabin {
            return .unavailable("\(cabin.partyLabel) boards at \(catalog.portName(cabin.origin)). After \(last) the ship leaves from \(last), so the party couldn’t board.")
        }
        if let job = request.job, let issue = state.throughFreightIssue(job, catalog: catalog) {
            return .unavailable("\(job.lane.name) can’t wait for a later leg. \(issue.message)")
        }
        if plan.ports.last == target {
            return .unavailable("\(catalog.portName(target)) is already the last stop.")
        }
        // A resale can't promise goods an earlier stop's sale may take.
        if let sale = request.sale, sale != .keep, request.job == nil, request.cabin == nil,
           plan.stops.contains(where: { Self.sellsFirst($0, of: sale) }) {
            return .unavailable("An earlier stop sells cargo first, so this quote’s sale at \(catalog.portName(target)) can’t be promised after it. Set that stop’s sale in the plan instead.")
        }
        var next = plan
        do {
            try next.keepingAllowedBackups { next in
                try next.itinerary.append(target, burn: request.burn)
                if let job = request.job {
                    try next.updateFirst { stop in
                        if !stop.through.contains(where: { $0.id == job.id }) { stop.through.append(job) }
                    }
                }
                try next.plan(request.purchase, for: request.job, held: held)
            }
            // The new last stop takes the quoted sale exactly, floored at
            // the plan's own quote there.
            // Unless an earlier stop's sale may take those goods first.
            if let sale = request.sale, sale != .keep, let key = next.stops.last?.key,
               !next.stops.dropLast().contains(where: { Self.sellsFirst($0, of: sale) }) {
                try next.authorizeSale(key, units: sale.units, quote: quote)
            }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This plan can’t take another stop.")
        }
        if let stop = next.first, let why = manifestConflict(stop, from: port) { return .unavailable(why) }
        return checked(next, against: plan, RouteEdit())
    }

    /// Move a later stop to the front for a party or direct-only job.
    private func flyFirst(_ request: PlannerIntent, _ target: StationID, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let index = plan.ports.firstIndex(of: target), index > 0 else {
            return .unavailable("\(catalog.portName(target)) isn’t a later stop.")
        }
        var next = plan
        let key = plan.stops[index].key
        let edit: RouteEdit
        do {
            edit = try next.moveStop(key, to: 0, state, catalog)
            try adopt(request, onFirstOf: &next, key: key)
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This plan can’t be reordered.")
        }
        if let stop = next.first, let why = manifestConflict(stop, from: port) { return .unavailable(why) }
        return checked(next, against: plan, edit)
    }

    /// The old plan's stops from here on, after the stop at this port or
    /// after the missed first leg. Work posted at the old port stays,
    /// flagged for review: it can't sign here.
    private func continueHere(_ plan: VoyageDraft) -> VoyageChoice.Outcome {
        let drop = (plan.ports.firstIndex(of: port).map { $0 + 1 }) ?? 1
        guard drop < plan.stops.count else { return .unavailable("No later stops remain after this port.") }
        var next = plan
        do {
            try next.itinerary.reorigin(port, dropping: drop)
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("These stops can’t be flown from here.")
        }
        let removed = plan.stops.prefix(drop).flatMap { plan.workNames(on: $0.key, catalog) }
        return .plan(next.itinerary, removes: removed)
    }

    private func replace(_ request: PlannerIntent, _ kind: VoyageChoice.Kind, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        if kind == .sameStop, let first = plan.first {
            var next = plan
            do {
                try next.update(first.key) { stop in
                    if request.job != nil { stop.offer = nil }
                    if request.cabin != nil { stop.cabin = nil }
                }
                try adopt(request, onFirstOf: &next, key: first.key)
            } catch let rejection as CommandRejection {
                return .unavailable(rejection.message)
            } catch {
                return .unavailable("This work can’t replace the plan’s.")
            }
            if let stop = next.first, let why = manifestConflict(stop, from: port) { return .unavailable(why) }
            var removed: [String] = []
            if request.job != nil, let job = first.offer { removed.append(VoyageDraft.jobName(job, catalog)) }
            if request.cabin != nil, let cabin = first.cabin { removed.append(VoyageDraft.partyName(cabin, catalog)) }
            removed += plan.backupsLost(in: next, catalog)
            return .plan(next.itinerary, removes: removed)
        }
        guard let fresh = fresh(request, settings: plan.origin == port ? plan : nil, keepTiming: false) else {
            return .unavailable("This request can’t start a plan here.")
        }
        var removed = plan.stops.flatMap { stop in
            plan.workNames(on: stop.key, catalog).filter { name in
                // The reserve and cap carry over to a new plan from this port.
                !(plan.origin == port && stop.key == plan.first?.key
                  && (name.contains("spending cap") || name.contains("fuel reserve")))
            }
        }
        if let ready = plan.itinerary.readyAt { removed.append("leaving no earlier than \(GameTimeText.stamp(ready))") }
        let next = VoyageDraft(ship: ship, itinerary: fresh, revision: plan.revision)
        removed += plan.backupsLost(in: next, catalog)
        if plan.origin == port { removed += signedLosses(next, against: plan) }
        return .plan(fresh, removes: removed)
    }

    /// The request takes the leg from the planned work it can't share the
    /// cabin with. Everything else on the plan stays.
    private func replaceConflict(_ request: PlannerIntent, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let first = plan.first else { return .unavailable("Choose a destination first.") }
        var next = plan
        var removed: [String] = []
        do {
            try next.update(first.key) { stop in
                if request.cabin != nil, let job = stop.offer, request.job?.id != job.id {
                    removed.append(VoyageDraft.jobName(job, catalog))
                    stop.offer = nil
                    // Only the job's share of the buy goes: jobs riding
                    // through keep what they still need beyond free cargo.
                    if let at = stop.purchases.firstIndex(where: { $0.item == job.commodity }) {
                        var buy = stop.purchases[at]
                        let kept = min(buy.quantity, VoyageDraft.need(job.commodity, jobs: stop.jobs, held: held))
                        buy.quantity -= kept
                        if buy.quantity > 0 { removed.append(plan.purchaseName(buy, at: port, catalog)) }
                        if kept > 0 { stop.purchases[at].quantity = kept } else { stop.purchases.remove(at: at) }
                    }
                }
                if request.job != nil, request.cabin == nil, let cabin = stop.cabin {
                    removed.append(VoyageDraft.partyName(cabin, catalog))
                    stop.cabin = nil
                }
            }
            try adopt(request, onFirstOf: &next, key: first.key)
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This work can’t replace the plan’s.")
        }
        if let stop = next.first, let why = manifestConflict(stop, from: port) { return .unavailable(why) }
        return .plan(next.itinerary, removes: removed + plan.backupsLost(in: next, catalog))
    }

    /// Add the work and fly the first leg on the request's burn.
    private func adoptBurn(_ request: PlannerIntent, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let first = plan.first else { return .unavailable("Choose a destination first.") }
        var next = plan
        do {
            try adopt(request, onFirstOf: &next, key: first.key)
            try next.update(first.key) { $0.burn = request.burn }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This burn can’t be planned.")
        }
        let change = "the leg to \(catalog.portName(first.port)) flies \(request.burn.rawValue.capitalized) instead of \(first.burn.rawValue.capitalized)"
        return .plan(next.itinerary, removes: [change] + plan.backupsLost(in: next, catalog))
    }

    /// The next stop flown on the suggestion's burn, with its sale: the
    /// goods it names floored at today's quote, or Keep all. Work, limits
    /// and every later stop stay as planned.
    private func adoptSuggestion(_ request: PlannerIntent, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let first = plan.first else { return .unavailable("Choose a destination first.") }
        var next = plan
        do {
            try next.update(first.key) { $0.burn = request.burn }
            switch request.sale {
            case nil: break
            case .keep?: try next.update(first.key) { $0.keepCargo() }
            case .sell?:
                try next.authorizeSale(first.key, units: nil) { state.itineraryQuote($0, catalog: catalog, planner: planner) }
            case .sellUnits(let units)?:
                try next.authorizeSale(first.key, units: units) { state.itineraryQuote($0, catalog: catalog, planner: planner) }
            }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This suggestion can’t be planned.")
        }
        // A slower burn may break a party's connection or make signed
        // freight late at this stop or a later one: named, or refused.
        return checked(next, against: plan, RouteEdit())
    }

    /// An earlier stop whose sale may take goods this sale names: every
    /// free unit, or units of the same goods.
    static func sellsFirst(_ stop: ItineraryStop, of sale: SpareCargoDisposition) -> Bool {
        guard stop.minimumSpotProceeds != nil else { return false }
        guard let earlier = stop.saleUnits, let quoted = sale.units else { return true }
        return !Set(earlier.units.filter { $0.value > 0 }.keys).isDisjoint(with: quoted.units.filter { $0.value > 0 }.keys)
    }

    /// The plan's own sales, where they stay and what replacing does: a new
    /// stop never inherits another buyer's sale or floor.
    private func plannedSales(_ plan: VoyageDraft, _ request: PlannerIntent, target: StationID) -> String? {
        let sales = plan.stops.compactMap { stop in stop.minimumSpotProceeds.map { plan.saleName($0, of: stop, catalog) } }
        guard !sales.isEmpty else { return nil }
        let there = catalog.portName(target)
        let sells: String = switch request.sale {
        case .sellUnits(let units)? where !units.keepsEverything:
            "only this quote’s sale of " + units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
        case .sell?: "only this quote’s sale"
        case nil where request.purchase != nil && request.job == nil && request.cabin == nil:
            "only the sale of the goods it buys"
        default: "no sale"
        }
        let names = sales.joined(separator: "; ")
        let (it, stays) = sales.count == 1 ? ("it", "it is") : ("them", "they are")
        // A resale of the same goods can't also sell them beside that sale.
        let sameGoods = request.job == nil && request.cabin == nil
            && request.sale.map { sale in sale != .keep && plan.stops.contains { Self.sellsFirst($0, of: sale) } } == true
        let adding = sameGoods
            ? "This quote sells the same goods, so they can’t also be sold at \(there) on this plan: only replacing it sells them there. "
            : "Adding \(there) as another stop keeps \(it) where \(stays). "
        return "Your plan has \(names). " + adding
            + "If you replace the plan, \(there) starts with \(sells), never the old buyer’s. Keep leaves everything as it is."
    }

    /// Why a quoted sale isn't added to a later stop that has its own.
    private func laterSaleReason(_ sale: SpareCargoDisposition, at stop: ItineraryStop, earlierSale: Bool) -> String {
        let at = catalog.portName(stop.port)
        let quoted = sale.units.map { units in
            units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
        } ?? "every free unit"
        let own = earlierSale
            ? "an earlier stop sells cargo first, so these goods may be gone by then."
            : "your own sale there: " + (stop.saleSummary(catalog).components(separatedBy: ". ").first ?? "") + "."
        let options = earlierSale
            ? "Keep leaves your plan as it is. Flying \(at) first or replacing the plan takes this quote’s sale."
            : "Keep leaves your plan as it is. Flying \(at) first keeps that stop’s sale as set; replacing the plan takes this quote’s sale."
        return "This quote sells \(quoted) at \(at), flying straight there. Your plan reaches \(at) later, with \(own) " + options
    }

    /// A route with no work whose own sale differs: the suggestion's port,
    /// burn and exact sale, with the captain's reserve, cap and timing.
    private func freshSuggestion(_ request: PlannerIntent, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        var bare = plan
        do {
            try bare.updateFirst { $0.keepCargo(); $0.spareCargo = nil }
        } catch {
            return .unavailable("This suggestion can’t be planned.")
        }
        guard let next = fresh(request, settings: bare, keepTiming: true) else { return .unavailable("This suggestion can’t be planned.") }
        // Signed freight it skips or makes late, and party breaks, are named.
        return checked(VoyageDraft(ship: ship, itinerary: next, revision: plan.revision), against: plan, RouteEdit())
    }

    /// The re-posted job on the stop that carries the old posting. Its
    /// party, purchases, limits, sale and every other stop stay.
    private func useNewTerms(_ request: PlannerIntent, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let job = request.job, let old = plan.reposted(job) else { return .unavailable("The plan no longer carries this job.") }
        guard old.offer.quantity == job.quantity else {
            return .unavailable("The new posting carries \(job.quantity) units, not \(old.offer.quantity). Remove the job from stop \(old.index + 1) and add it again to plan its goods.")
        }
        var next = plan
        do {
            try next.update(old.key) { stop in
                if stop.offer?.id == old.offer.id { stop.offer = job }
                stop.through = stop.through.map { $0.id == old.offer.id ? job : $0 }
            }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This stop can’t take the new terms.")
        }
        let late = signedLosses(next, against: plan)
        return .plan(next.itinerary, removes: late)
    }

    /// What changed on the re-posting, old → new, and what stays.
    private func newTermsReason(_ old: FreightOffer, _ new: FreightOffer, at index: Int, _ plan: VoyageDraft) -> String {
        var lines = ["\(new.lane.name) on stop \(index + 1) was re-posted:"]
        lines += VoyageDraft.termChanges(old, new)
        var kept = ["The stop’s purchases, limits and sale"]
        if !plan.cabins.isEmpty { kept.append(ListFormatter.localizedString(byJoining: plan.cabins.flatMap { $0.parties.map(\.lead.name) })) }
        if !(state.player.ownedShips[ship]?.consignments.isEmpty ?? true) { kept.append("signed freight aboard") }
        lines.append(ListFormatter.localizedString(byJoining: kept) + " stay as planned. Nothing is signed until the stop leaves.")
        return lines.joined(separator: "\n")
    }

    /// The plan's next leg beside the suggestion, in the captain's terms,
    /// with the signed freight both deliver.
    private func suggestionReason(_ request: PlannerIntent, _ plan: VoyageDraft, target: StationID) -> String {
        guard let first = plan.first else { return "" }
        let port = catalog.portName(first.port)
        func sale(_ disposition: SpareCargoDisposition?) -> String {
            switch disposition {
            case nil, .keep?: return "keeps the spare cargo"
            case .sell?: return "sells all free cargo"
            case .sellUnits(let units)?:
                return "sells " + units.lines.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
            }
        }
        guard first.port == target else {
            return "Your plan flies to \(port) and \(sale(first.disposition)) there, as you set it. "
                + "This suggestion flies to \(catalog.portName(target)) on \(request.burn.rawValue.capitalized) and \(sale(request.sale)) there."
        }
        var lines = ["Your plan already flies to \(port) on \(first.burn.rawValue.capitalized) and \(sale(first.disposition))."]
        lines.append("This suggestion flies \(request.burn.rawValue.capitalized) and \(sale(request.sale ?? first.disposition)) there.")
        let owed = (state.player.ownedShips[ship]?.consignments ?? []).filter { $0.destination == first.port }
        if !owed.isEmpty {
            // Each signed posting by its own quoted outcome on both plans,
            // never inferred from a difference: on time, late or both.
            var next = plan
            try? next.update(first.key) { $0.burn = request.burn }
            let mine = deliveredOnTime(plan), theirs = deliveredOnTime(next)
            let burn = request.burn.rawValue.capitalized
            for item in owed {
                let job = "\(item.offer.lane.name) (\(item.offer.quantity) × \(catalog.good(item.offer.commodity).lowercased())), due by \(GameTimeText.stamp(item.dueAt))"
                switch (mine.contains(item.offer.id), theirs.contains(item.offer.id)) {
                case (true, true): lines.append("Signed \(job) is delivered on time either way.")
                // Newly late is named once, by the option's own check.
                case (true, false): break
                case (false, true): lines.append("On \(burn), signed \(job) is delivered on time. Your plan arrives too late for it.")
                case (false, false): lines.append("Signed \(job) arrives late either way: it stays aboard and earns nothing.")
                }
            }
        }
        if plan.stops.count > 1 { lines.append("Later stops stay as planned.") }
        return lines.joined(separator: " ")
    }

    /// A candidate is offered only when it adds no break to a party. Other
    /// new breaks, every moved or dropped instruction and any signed
    /// freight it would make late are named in the option.
    private func checked(_ next: VoyageDraft, against plan: VoyageDraft, _ edit: RouteEdit) -> VoyageChoice.Outcome {
        let added = plan.newBreaks(next, state, catalog)
        if let party = added.first(where: \.isParty) { return .unavailable(party.message) }
        let lost = plan.backupsLost(in: next, catalog).map { "Drops \($0)." }
        let signed = signedLosses(next, against: plan)
        let dropped = edit.removed.isEmpty ? [] : ["Drops " + edit.removed.joined(separator: "; ") + "."]
        return .plan(next.itinerary, removes: added.map(\.message) + dropped + edit.notes + lost + signed)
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

extension ItineraryStop {
    /// The backup load approved for this stop, if any.
    var backup: AlternateLoad? { if case .adaptive(let load)? = response { load } else { nil } }
}

extension VoyageDraft {
    /// Work other than the request already on the first leg.
    fileprivate func hasWorkBeyond(_ request: PlannerIntent) -> Bool {
        guard let first else { return false }
        return first.jobs.contains { $0.id != request.job?.id } || (first.cabin != nil && first.cabin != request.cabin)
    }
}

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
