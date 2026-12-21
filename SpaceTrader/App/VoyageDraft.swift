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
    /// Spare cargo is sold on arrival only where the captain authorized it.
    var spareCargo: SpareCargoDisposition { first?.minimumSpotProceeds != nil ? .sell : .keep }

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

    /// Plan a purchase at this berth for the first leg. Units still to buy
    /// only: cargo already aboard for a job is never bought again.
    mutating func plan(_ purchase: OrderQuote, for job: FreightOffer?, held: [CommodityID: Int]) throws {
        var quantity = purchase.quantity
        if let job, job.commodity == purchase.commodity {
            quantity = min(quantity, max(0, job.quantity - held[purchase.commodity, default: 0]))
        }
        try updateFirst { stop in
            stop.purchases.removeAll { $0.item == purchase.commodity }
            if quantity > 0 {
                stop.purchases.append(PurchaseLimit(item: purchase.commodity, quantity: quantity,
                                                    unitCeiling: VoyageItinerary.maximumQuantity))
            }
        }
    }
}

extension ItineraryStop {
    /// The direct job, then pickups, as signed when this leg departs.
    var jobs: [FreightOffer] { [offer].compactMap { $0 } + through }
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
        var names = stop.jobs.map { "\($0.lane.name) (\($0.quantity) × \(catalog.good($0.commodity)))" }
        if let cabin = stop.cabin { names.append(cabin.partyLabel) }
        names += stop.purchases.map { "buying \($0.quantity) × \(catalog.good($0.item).lowercased())" }
        if stop.minimumSpotProceeds != nil { names.append("the sale of spare cargo at \(catalog.portName(stop.port))") }
        return names
    }
}

// MARK: - Route edits that keep work

extension VoyageDraft {
    /// After a reorder or insert, keep each job, party and purchase with
    /// the leg that leaves the port where it is signed, boarded or bought.
    /// A job whose own leg no longer reaches its buyer directly is carried
    /// through when it may be; a party needs a direct leg. Anything that
    /// can't be placed stays on its stop, where ``breaks(_:_:)`` names it.
    /// Returns what changed in words.
    mutating func rehome(from old: VoyageDraft, _ state: GameState, _ catalog: GameCatalog) throws -> [String] {
        var stops = itinerary.stops
        let ports = itinerary.ports
        var notes: [String] = []
        var jobs: [(job: FreightOffer, home: Int)] = []
        var parties: [(cabin: CabinReservation, home: Int)] = []
        var buys: [(port: StationID, purchases: [PurchaseLimit], cap: Int?, home: Int)] = []
        // The first leg's timing belongs to whichever stop leaves first.
        if let was = old.first?.key, was != stops.first?.key, let index = stops.firstIndex(where: { $0.key == was }) {
            stops[0].departure = stops[index].departure
            stops[0].waitSeconds = stops[index].waitSeconds
            stops[index].departure = nil
            stops[index].waitSeconds = 0
        }
        for index in stops.indices {
            let from = ports[index]
            if let offer = stops[index].offer, offer.origin != from || offer.destination != stops[index].port {
                jobs.append((offer, index))
                stops[index].offer = nil
            }
            // A pickup bound for this stop's own port becomes its direct job.
            for job in stops[index].through where job.origin != from || !ports[(index + 2)...].contains(job.destination) {
                jobs.append((job, index))
            }
            stops[index].through.removeAll { job in jobs.contains { $0.job.id == job.id } }
            if let cabin = stops[index].cabin, cabin.origin != from || cabin.destination != stops[index].port {
                parties.append((cabin, index))
                stops[index].cabin = nil
            }
            if let was = old.departurePort(of: stops[index].key), was != from,
               !stops[index].purchases.isEmpty || stops[index].maximumSpend != nil {
                buys.append((was, stops[index].purchases, stops[index].maximumSpend, index))
                stops[index].purchases = []
                stops[index].maximumSpend = nil
            }
        }
        // Clear first so no intermediate state holds a job twice.
        let stripped = stops
        for index in stripped.indices { try itinerary.update(at: index) { $0 = stripped[index] } }
        for (job, home) in jobs {
            let legs = stops.indices.filter { ports[$0] == job.origin && stops[$0...].contains { $0.port == job.destination } }
            let direct = state.throughFreightIssue(job, catalog: catalog)
            if let leg = legs.first, stops[leg].port == job.destination, stops[leg].offer == nil {
                stops[leg].offer = job
            } else if let leg = legs.first, direct == nil {
                stops[leg].through.append(job)
                if leg != home || old.stop(stops[leg].key)?.through.contains(where: { $0.id == job.id }) != true {
                    notes.append("\(job.lane.name) still signs at \(catalog.portName(job.origin)) and rides through to \(catalog.portName(job.destination)).")
                }
            } else {
                // Left where it was: the plan flags it for the captain.
                if stops[home].offer == nil, stops[home].port == job.destination { stops[home].offer = job }
                else { stops[home].through.append(job) }
            }
        }
        for (cabin, home) in parties {
            if let leg = stops.indices.first(where: { ports[$0] == cabin.origin && stops[$0].port == cabin.destination && stops[$0].cabin == nil }) {
                stops[leg].cabin = cabin
            } else {
                stops[home].cabin = cabin
            }
        }
        for buy in buys {
            if let leg = stops.indices.first(where: { ports[$0] == buy.port && stops[$0].purchases.isEmpty }) {
                stops[leg].purchases = buy.purchases
                stops[leg].maximumSpend = buy.cap
            } else {
                stops[buy.home].purchases = buy.purchases
                stops[buy.home].maximumSpend = buy.cap
                if !buy.purchases.isEmpty {
                    notes.append("Buying " + buy.purchases.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
                                 + " moves from \(catalog.portName(buy.port)) to \(catalog.portName(ports[buy.home])).")
                }
            }
        }
        let placed = stops
        for index in placed.indices { try itinerary.update(at: index) { $0 = placed[index] } }
        return notes
    }

    /// Add a blank stop before the stop at `index`: an insertion before
    /// that stop's deliveries, which still reach it afterwards.
    mutating func insertStop(_ port: StationID, before index: Int, _ state: GameState, _ catalog: GameCatalog) throws -> [String] {
        let old = self
        return try keepingAllowedBackups {
            try $0.itinerary.insert(port, at: index, burn: $0.stops[safe: index]?.burn ?? $0.burn)
            return try $0.rehome(from: old, state, catalog)
        }
    }

    /// Add a blank stop after the last one.
    mutating func extend(_ port: StationID) throws {
        _ = try keepingAllowedBackups {
            try $0.itinerary.append(port, burn: $0.stops.last?.burn ?? $0.burn)
            return []
        }
    }

    /// Move a stop. Work stays with the port where it signs or boards.
    mutating func moveStop(_ key: Int, to target: Int, _ state: GameState, _ catalog: GameCatalog) throws -> [String] {
        guard let index = itinerary.index(of: key) else { throw CommandRejection(reason: .invalidState, message: "This stop is no longer on the plan.") }
        let old = self
        return try keepingAllowedBackups {
            try $0.itinerary.move(from: index, to: target)
            return try $0.rehome(from: old, state, catalog)
        }
    }

    /// Remove a stop with only the work bound for its port: its direct
    /// job and its party. Pickups for later ports and purchases move to the
    /// next leg from the same port. Returns the work removed.
    mutating func removeStop(_ key: Int, _ state: GameState, _ catalog: GameCatalog) throws -> (removed: [String], notes: [String]) {
        guard let index = itinerary.index(of: key) else { throw CommandRejection(reason: .invalidState, message: "This stop is no longer on the plan.") }
        let old = self
        let stop = stops[index]
        var removed: [String] = []
        if let offer = stop.offer { removed.append("\(offer.lane.name) (\(offer.quantity) × \(catalog.good(offer.commodity)) to \(catalog.portName(offer.destination)))") }
        if let cabin = stop.cabin { removed.append("\(cabin.partyLabel) to \(catalog.portName(cabin.destination))") }
        if stop.minimumSpotProceeds != nil { removed.append("the sale of spare cargo at \(catalog.portName(stop.port))") }
        let carried = stop.through.filter { $0.destination != stop.port }
        removed += stop.through.filter { $0.destination == stop.port }.map { "\($0.lane.name) to \(catalog.portName($0.destination))" }
        if index + 1 >= stops.count {
            removed += carried.map { "\($0.lane.name) to \(catalog.portName($0.destination))" }
            removed += stop.purchases.map { "buying \($0.quantity) × \(catalog.good($0.item).lowercased())" }
        }
        let notes = try keepingAllowedBackups { draft in
            if index + 1 < draft.stops.count {
                let next = draft.stops[index + 1].key
                try draft.itinerary.update(at: index) { $0.through = []; $0.purchases = []; $0.maximumSpend = nil }
                try draft.update(next) { leg in
                    leg.through += carried.filter { job in !leg.through.contains { $0.id == job.id } }
                    if leg.purchases.isEmpty { leg.purchases = stop.purchases; leg.maximumSpend = leg.maximumSpend ?? stop.maximumSpend }
                }
            }
            try draft.itinerary.remove(at: index)
            return draft.itinerary.stops.isEmpty ? [] : try draft.rehome(from: old, state, catalog)
        }
        return (removed, notes)
    }
}

extension VoyageDraft {
    /// Run a route change with backup loads set aside, then put each back
    /// where the engine still allows one: the final stop, with no signed or
    /// passenger work. ``backupsLost(in:_:)`` names any that can't return.
    mutating func keepingAllowedBackups(_ change: (inout VoyageDraft) throws -> [String]) throws -> [String] {
        var backups: [Int: AlternateLoad] = [:]
        for index in stops.indices {
            guard case .adaptive(let load) = stops[index].response else { continue }
            backups[stops[index].key] = load
            try itinerary.update(at: index) { $0.response = nil }
        }
        let notes = try change(&self)
        for (key, load) in backups {
            if let index = itinerary.index(of: key), AlternateLoad.allowed(on: index, of: self) {
                try itinerary.update(at: index) { $0.response = .adaptive(load) }
            }
        }
        return notes
    }

    /// Backup loads this plan approves that `next` no longer does, named.
    func backupsLost(in next: VoyageDraft, _ catalog: GameCatalog) -> [String] {
        stops.compactMap { stop in
            guard case .adaptive(let load) = stop.response else { return nil }
            if case .adaptive(let kept)? = next.stop(stop.key)?.response, kept == load { return nil }
            return "the backup load to \(catalog.portName(load.destination)) (only the final stop can divert)"
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - Requests from the desks

/// A request that would move, replace or drop planned work. The plan is
/// untouched until the captain picks one of the offered options.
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
        var id: String { rawValue }
    }

    /// One option's result, or why it can't be offered.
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
    /// Cargo aboard when the request was made.
    let held: [CommodityID: Int]
    /// Every option the dialog lists or explains, in order.
    let outcomes: [(Option, Outcome)]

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
/// structural rules the save enforces before it is offered.
struct VoyageProposer {
    let state: GameState
    let catalog: GameCatalog
    let ship: ShipID
    let port: StationID
    let held: [CommodityID: Int]

    init?(state: GameState, catalog: GameCatalog) {
        guard let ship = state.player.activeShip, let port = state.player.currentStation, !state.isTravelling else { return nil }
        self.state = state
        self.catalog = catalog
        self.ship = ship
        self.port = port
        held = state.player.ownedShips[ship]?.cargo ?? [:]
    }

    private var now: GameTime { state.currentTime }

    func propose(_ request: PlannerIntent, onto current: VoyageDraft?) -> VoyageProposal {
        guard !request.isEmpty, let target = request.target, target != port else { return .unchanged }
        let plan = current.flatMap { $0.ship == ship ? $0 : nil }
        guard let plan, plan.hasWork || (plan.origin == port && plan.stops.count > 1) else {
            // A plan with no work is only a route and the captain's settings.
            return fresh(request, settings: plan).map(VoyageProposal.applied) ?? .unchanged
        }
        if plan.origin != port { return .choose(choice(.stale, request, target, plan)) }
        if plan.destination == target { return mergeFirst(request, into: plan, target: target) }
        if plan.ports.dropFirst().contains(target) { return mergeLater(request, into: plan, target: target) }
        return .choose(choice(.destination, request, target, plan))
    }

    // MARK: Merges that change no other work

    private func mergeFirst(_ request: PlannerIntent, into plan: VoyageDraft, target: StationID) -> VoyageProposal {
        guard let first = plan.first else { return .unchanged }
        if let job = request.job, plan.jobs.contains(where: { $0.id == job.id }), request.cabin == nil, request.purchase == nil {
            return .unchanged
        }
        if let job = request.job, let planned = first.offer, planned.id != job.id {
            return .choose(choice(.sameStop, request, target, plan))
        }
        if let cabin = request.cabin, let planned = first.cabin, !planned.acceptsEdit(cabin) {
            return .choose(choice(.sameStop, request, target, plan))
        }
        var next = plan
        do {
            try adopt(request, onFirstOf: &next, key: first.key)
            if !plan.backupsLost(in: next, catalog).isEmpty { return .choose(choice(.sameStop, request, target, plan)) }
            return .applied(next.itinerary)
        } catch {
            return .choose(choice(.sameStop, request, target, plan))
        }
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
            _ = try next.keepingAllowedBackups { next in
                try next.updateFirst { stop in
                    if let job = request.job, !stop.through.contains(where: { $0.id == job.id }) { stop.through.append(job) }
                }
                if let buy = request.purchase { try next.plan(buy, for: request.job, held: held) }
                return []
            }
            if !plan.backupsLost(in: next, catalog).isEmpty { return .choose(choice(.laterStop, request, target, plan)) }
            return .applied(next.itinerary)
        } catch {
            return .choose(choice(.laterStop, request, target, plan))
        }
    }

    /// Put the request's work on the leg that reaches its port from here.
    private func adopt(_ request: PlannerIntent, onFirstOf draft: inout VoyageDraft, key: Int) throws {
        _ = try draft.keepingAllowedBackups { draft in
            try adoptWork(request, onFirstOf: &draft, key: key)
            return []
        }
    }

    private func adoptWork(_ request: PlannerIntent, onFirstOf draft: inout VoyageDraft, key: Int) throws {
        try draft.update(key) { stop in
            if request.job != nil || request.cabin != nil || request.purchase != nil { stop.burn = request.burn }
            if let job = request.job {
                stop.through.removeAll { $0.id == job.id }
                stop.offer = job
            }
            if let cabin = request.cabin { stop.cabin = cabin }
        }
        if let buy = request.purchase {
            try draft.plan(buy, for: request.job, held: held)
            // Goods proposed with no job or party are for sale at that port.
            if request.job == nil, request.cabin == nil, draft.first?.hasWork == false {
                try draft.update(key) { $0.minimumSpotProceeds = $0.minimumSpotProceeds ?? 0 }
            }
        }
        if let boarding = request.boardingTime, request.cabin != nil, draft.timing == .now {
            try draft.setTiming(.at(boarding))
        } else if request.preferWindow, request.cabin == nil, draft.timing == .now, !draft.hasWorkBeyond(request) {
            try draft.setTiming(.window)
        }
    }

    /// A new plan from this berth for the request, keeping only the
    /// captain's reserve and spending cap from an empty earlier plan.
    private func fresh(_ request: PlannerIntent, settings: VoyageDraft?) -> VoyageItinerary? {
        guard let target = request.target else { return nil }
        let carried = settings.flatMap { $0.origin == port ? $0.first : nil }
        var draft = VoyageDraft(ship: ship, itinerary: VoyageItinerary(origin: port), revision: settings?.revision ?? 0)
        do {
            try draft.itinerary.append(target, burn: request.burn)
            if let carried {
                try draft.updateFirst { stop in
                    stop.fuelReserve = carried.fuelReserve
                    stop.maximumSpend = carried.maximumSpend
                }
            }
            if let key = draft.first?.key { try adopt(request, onFirstOf: &draft, key: key) }
            return draft.itinerary
        } catch {
            return nil
        }
    }

    // MARK: Choices

    private func choice(_ kind: VoyageChoice.Kind, _ request: PlannerIntent, _ target: StationID,
                        _ plan: VoyageDraft) -> VoyageChoice {
        var outcomes: [(VoyageChoice.Option, VoyageChoice.Outcome)] = [(.keep, .plan(plan.itinerary, removes: []))]
        switch kind {
        case .destination:
            outcomes.append((.stopFirst, stopFirst(request, target, plan)))
            outcomes.append((.stopAfter, stopAfter(request, target, plan)))
        case .laterStop:
            outcomes.append((.flyFirst, flyFirst(request, target, plan)))
        case .stale:
            outcomes.append((.continueHere, continueHere(plan)))
        case .sameStop:
            break
        }
        outcomes.append((.replace, replace(request, kind, plan)))
        return VoyageChoice(id: UUID(), kind: kind, ship: ship, port: port, request: request, target: target,
                            current: plan, held: held, outcomes: outcomes)
    }

    /// The new port becomes the first stop. Work signed here for the old
    /// first stop still signs here and rides through to its own port. A
    /// party boarding here for the old first stop can't, so the option is
    /// explained instead.
    private func stopFirst(_ request: PlannerIntent, _ target: StationID, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        var next = plan
        do {
            _ = try next.insertStop(target, before: 0, state, catalog)
            guard let key = next.first?.key else { return .unavailable("This plan can’t take another stop.") }
            try next.update(key) { $0.burn = request.burn }
            try adopt(request, onFirstOf: &next, key: key)
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This plan can’t take another stop.")
        }
        return checked(next, against: plan)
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
        var next = plan
        do {
            _ = try next.keepingAllowedBackups { next in
                try next.itinerary.append(target, burn: request.burn)
                if let job = request.job {
                    try next.updateFirst { stop in
                        if !stop.through.contains(where: { $0.id == job.id }) { stop.through.append(job) }
                    }
                }
                if let buy = request.purchase { try next.plan(buy, for: request.job, held: held) }
                return []
            }
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This plan can’t take another stop.")
        }
        return checked(next, against: plan)
    }

    /// Move a later stop to the front for a party or direct-only job.
    private func flyFirst(_ request: PlannerIntent, _ target: StationID, _ plan: VoyageDraft) -> VoyageChoice.Outcome {
        guard let index = plan.ports.firstIndex(of: target), index > 0 else {
            return .unavailable("\(catalog.portName(target)) isn’t a later stop.")
        }
        var next = plan
        let key = plan.stops[index].key
        do {
            _ = try next.moveStop(key, to: 0, state, catalog)
            try adopt(request, onFirstOf: &next, key: key)
        } catch let rejection as CommandRejection {
            return .unavailable(rejection.message)
        } catch {
            return .unavailable("This plan can’t be reordered.")
        }
        return checked(next, against: plan)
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
            var removed: [String] = []
            if request.job != nil, let job = first.offer { removed.append(job.lane.name) }
            if request.cabin != nil, let cabin = first.cabin { removed.append(cabin.partyLabel) }
            removed += plan.backupsLost(in: next, catalog)
            return .plan(next.itinerary, removes: removed)
        }
        guard let fresh = fresh(request, settings: plan.origin == port ? plan : nil) else {
            return .unavailable("This request can’t start a plan here.")
        }
        return .plan(fresh, removes: plan.stops.flatMap { plan.workNames(on: $0.key, catalog) })
    }

    /// A candidate is offered only when it adds no break to a party.
    /// Other new breaks are named in the option.
    private func checked(_ next: VoyageDraft, against plan: VoyageDraft) -> VoyageChoice.Outcome {
        let added = plan.newBreaks(next, state, catalog)
        if let party = added.first(where: \.isParty) { return .unavailable(party.message) }
        return .plan(next.itinerary, removes: added.map(\.message) + plan.backupsLost(in: next, catalog).map { "Drops \($0)." })
    }
}

private extension VoyageDraft {
    /// Work other than the request already on the first leg.
    func hasWorkBeyond(_ request: PlannerIntent) -> Bool {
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
            case .aboard: "Loaded"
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
                        let have = min(planned.quantity, ship?.freeCargo[planned.commodity, default: 0] ?? 0)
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
