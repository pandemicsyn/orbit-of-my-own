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

    /// Every job the plan authors, stop by stop, each stop's direct job
    /// before its through work. A display order: each leg signs in
    /// ``ItineraryStop/jobsInSigningOrder``.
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
}

extension ItineraryStop {
    /// The direct job, then through work: the order the plan shows them.
    /// Signing runs the other way: ``jobsInSigningOrder``.
    var jobs: [FreightOffer] { [offer].compactMap { $0 } + through }

    /// The order the engine signs this leg's work when it departs: through
    /// work first, then the direct job.
    var jobsInSigningOrder: [FreightOffer] { through + [offer].compactMap { $0 } }
}

extension ItineraryStop {
    /// The free units aboard each job on this leg takes, in the engine's
    /// signing order: work riding through signs first, then the direct
    /// job takes what is left. A unit is never counted for two jobs.
    func heldShares(from free: [CommodityID: Int]) -> [String: Int] {
        var left = free
        var shares: [String: Int] = [:]
        for job in jobsInSigningOrder {
            let take = min(job.quantity, left[job.commodity, default: 0])
            shares[job.id] = take
            left[job.commodity, default: 0] -= take
        }
        return shares
    }
}

extension ItineraryStop {
    /// The backup load approved for this stop, if any.
    var backup: AlternateLoad? { if case .adaptive(let load)? = response { load } else { nil } }
}

extension VoyageDraft {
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

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
