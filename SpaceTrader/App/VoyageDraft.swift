import Foundation
import GameCore
import OrbitalMechanics

/// The captain's working plan for one ship, shared by Jobs, Market, Cabin,
/// Flight and Orders. A draft records intent only. It never buys cargo,
/// signs a job, books a party or authorizes a departure. Every command
/// still checks the live terms. Each later stop keeps its own work so an
/// itinerary can grow without losing what the captain already chose.
struct VoyageDraft: Codable, Equatable, Sendable {
    enum Timing: Codable, Equatable, Sendable {
        case now
        /// The next efficient window for the selected burn and load.
        case window
        /// A passenger shift or other absolute date the captain chose.
        case shift(GameTime)
        case delay(days: Int)
        /// The last departure that still meets the selected job.
        case latest
    }

    /// Goods the captain proposed to buy at the origin. A proposal is not a
    /// purchase. The quote is kept only to flag a later price change. Units
    /// bought anywhere after the proposal count toward it, so a load bought
    /// in Jobs or Market is never bought a second time from the plan.
    struct Goods: Codable, Equatable, Sendable {
        var item: CommodityID
        var quantity: Int
        var quotedTotal: Int
        var quotedUnit: Int
        /// Units of this item aboard when the captain proposed the load.
        var baseline: Int

        init(item: CommodityID, quantity: Int, quotedTotal: Int, quotedUnit: Int, baseline: Int) {
            self.item = item
            self.quantity = quantity
            self.quotedTotal = quotedTotal
            self.quotedUnit = quotedUnit
            self.baseline = baseline
        }

        init(_ quote: OrderQuote, held: [CommodityID: Int]) {
            self.init(item: quote.commodity, quantity: quote.quantity, quotedTotal: quote.total,
                      quotedUnit: quote.lastUnitPrice, baseline: held[quote.commodity, default: 0])
        }

        /// Units still to buy, given what is aboard now.
        func remaining(aboard: Int) -> Int {
            let (gained, overflow) = aboard.subtractingReportingOverflow(baseline)
            if overflow { return aboard < 0 ? quantity : 0 }
            return max(0, quantity - min(quantity, max(0, gained)))
        }
    }

    /// Nil follows the live quote. A value is a limit the captain set. It
    /// survives changes of work, destination, tab and relaunch.
    struct Limits: Codable, Equatable, Sendable {
        var maximumSpend: Int?
        var unitCeiling: Int?
        /// The item the unit limit was set for. It never applies to another.
        var unitItem: CommodityID?
        var saleFloor: Int?
        /// Nil uses the default: keep extras on contracts and passenger
        /// flights, sell a speculative load. False always keeps extras.
        var sellExtras: Bool?

        var isEmpty: Bool { self == Limits() }
    }

    var ship: ShipID
    var origin: StationID
    /// Ports in flying order. The first is the next destination.
    var stops: [StationID]
    var jobs: [FreightOffer]
    var cabin: CabinReservation?
    var goods: [Goods]
    var burn: BurnProfile
    /// Any change of timing settles a wait kept aside for a party.
    var timing: Timing { didSet { if timing != oldValue { replacedTiming = nil } } }
    var fuelReserve: Int
    var limits: Limits
    /// What the first leg does if the market changes while away. Nil stops
    /// and reports, the conservative default in Orders.
    var response: RouteResponse?
    /// Credits paid from the plan's desks for this leg's goods and fuel,
    /// counted against the spend cap. Reset when the leg flies.
    var spent: Int?
    /// Goods for this leg bought at Market or Jobs rather than from the
    /// plan. Disclosed, never counted against the cap. Reset when it flies.
    var outside: [Outside]?
    /// The port a speculative load was planned to sell at, set only when
    /// the captain proposed goods with no job or party, as from a Market
    /// bid. It keeps that sale choice after the goods are bought. Any other
    /// plan keeps spare cargo aboard unless the captain chose to sell.
    var saleAt: StationID?
    /// A wait the captain chose that a party's boarding time replaced. The
    /// plan holds until the captain confirms boarding or keeps the wait.
    var replacedTiming: Timing?

    struct Outside: Codable, Equatable, Sendable {
        var item: CommodityID
        var quantity: Int
    }
    /// The last time the captain changed this draft. A departure from the
    /// origin after this date flew the plan's first leg.
    var drafted: GameTime

    init(ship: ShipID, origin: StationID, stops: [StationID] = [], jobs: [FreightOffer] = [],
         cabin: CabinReservation? = nil, goods: [Goods] = [], burn: BurnProfile = .economy,
         timing: Timing = .now, fuelReserve: Int = 0, limits: Limits = Limits(), drafted: GameTime) {
        self.ship = ship
        self.origin = origin
        self.stops = stops
        self.jobs = jobs
        self.cabin = cabin
        self.goods = goods
        self.burn = burn
        self.timing = timing
        self.fuelReserve = fuelReserve
        self.limits = limits
        self.drafted = drafted
    }

    var destination: StationID? { stops.first }
    var hasWork: Bool { !jobs.isEmpty || cabin != nil || !goods.isEmpty }

    /// Work attached to the first leg. Later stops keep their work until
    /// the itinerary reaches them.
    var firstLegJobs: [FreightOffer] { jobs.filter { $0.destination == destination } }
    var firstLegCabin: CabinReservation? { cabin?.destination == destination ? cabin : nil }

    /// What the captain chose to do with cargo outside the job. Without
    /// an explicit choice only a load planned for sale at this destination
    /// sells, and only while no job or party flies the leg. Buying the load
    /// doesn't change the choice. Withdrawing a job never starts a sale.
    var spareCargo: SpareCargoDisposition {
        if let sell = limits.sellExtras { return sell ? .sell : .keep }
        return firstLegJobs.isEmpty && firstLegCabin == nil && saleAt != nil && saleAt == destination ? .sell : .keep
    }

    /// The first leg in the engine's terms. Fuel is never authorized here:
    /// the captain buys it or approves it explicitly at the desk.
    var selection: VoyageSelection? {
        guard let destination else { return nil }
        return VoyageSelection(destination: destination, burn: burn, offer: firstLegJobs.first,
                               cabin: firstLegCabin, spareCargo: spareCargo, maximumFuelCost: 0)
    }

    /// Whether a recorded flight carried this plan's first leg: the planned
    /// job, the planned parties and the proposed goods. Any other flight to
    /// the same port leaves the plan for the captain to review.
    func flewFirstLeg(_ journey: ActiveJourney) -> Bool {
        guard journey.ship == ship, journey.origin == origin, journey.destination == destination,
              journey.departedAt >= drafted else { return false }
        let manifest = journey.manifest
        let jobs = firstLegJobs
        guard jobs.count <= 1 else { return false }
        if let job = jobs.first, manifest.contract?.id != job.id { return false }
        if let cabin = firstLegCabin, manifest.passengers?.booking.partyIDs != cabin.partyIDs { return false }
        for load in goods {
            let carried = manifest.cargo.filter { $0.commodity == load.item }
                .reduce(0) { $0.addingReportingOverflow($1.quantity).overflow ? Int.max : $0 + $1.quantity }
            if load.remaining(aboard: carried) > 0 { return false }
        }
        return true
    }

    /// Records from disk are checked before use. Anything out of range is
    /// refused rather than repaired.
    var isPlausible: Bool {
        let bound = 1_000_000_000
        func ok(_ value: Int?) -> Bool { value.map { $0 >= 0 && $0 <= bound } ?? true }
        guard ok(fuelReserve), ok(spent), ok(limits.maximumSpend), ok(limits.unitCeiling), ok(limits.saleFloor),
              stops.count <= 16, jobs.count <= 16, goods.count <= 8, !stops.contains(origin),
              Set(stops).count == stops.count, drafted.elapsedSeconds >= 0 else { return false }
        if case .shift(let time) = timing, time.elapsedSeconds < 0 { return false }
        if case .delay(let days) = timing, !(0...3_650).contains(days) { return false }
        if case .shift(let time) = replacedTiming, time.elapsedSeconds < 0 { return false }
        if case .delay(let days) = replacedTiming, !(0...3_650).contains(days) { return false }
        guard (outside ?? []).count <= 16, (outside ?? []).allSatisfy({ (1...bound).contains($0.quantity) }) else { return false }
        return goods.allSatisfy { (1...bound).contains($0.quantity) && ok($0.baseline) && ok($0.quotedUnit) && ok($0.quotedTotal) }
    }

    /// Keep each job and party with a stop on the route. Never discard
    /// work to satisfy this: add its port to the end instead.
    fileprivate mutating func normalize() {
        var seen = Set<StationID>()
        stops = stops.filter { $0 != origin && seen.insert($0).inserted }
        for port in jobs.map(\.destination) + [cabin?.destination].compactMap({ $0 }) where !stops.contains(port) {
            stops.append(port)
        }
        var ids = Set<String>()
        jobs = jobs.filter { ids.insert($0.id).inserted }
        var items = Set<CommodityID>()
        goods = goods.filter { $0.quantity > 0 && items.insert($0.item).inserted }
        // A wait set aside for a party comes back when the party leaves.
        if firstLegCabin == nil, let kept = replacedTiming {
            timing = kept
            replacedTiming = nil
        }
    }
}

// MARK: - Requests

extension CabinReservation {
    /// A single-party toggle on the same posting edits the planned booking
    /// in place. Anything else, such as another group, another shift's
    /// posting or a party whose terms changed, replaces it and needs the
    /// captain's decision.
    func acceptsEdit(_ next: CabinReservation) -> Bool {
        guard next.origin == origin, next.destination == destination, next.service == service,
              next.postedAt == postedAt, next.closesAt == closesAt else { return false }
        let changed = partyIDs.symmetricDifference(next.partyIDs)
        guard changed.count <= 1 else { return false }
        return parties.allSatisfy { party in next.parties.first { $0.id == party.id }.map { $0 == party } ?? true }
    }
}

extension PlannerIntent {
    var isEmpty: Bool { destination == nil && job == nil && cabin == nil && purchase == nil }
    var target: StationID? { job?.destination ?? cabin?.destination ?? destination }
}

/// A request that would move, replace or drop work the captain planned.
/// The draft stays untouched until the captain picks one of these options.
struct VoyageChoice: Equatable, Identifiable {
    enum Kind: Equatable {
        /// The request is for a port that isn't on the route.
        case destination
        /// Another contract, party or load for a stop already on the route.
        case sameStop
        /// The plan was made at another port and its work can't fly from here.
        case stale
    }

    enum Option: String, CaseIterable, Identifiable {
        /// Leave the plan as it is and show it.
        case keep
        /// Remove the listed work and plan the new request instead.
        case replace
        /// Fly to the new port first. Existing work stays on later stops.
        case stopFirst
        /// Continue to the new port after the planned stops.
        case stopAfter
        var id: String { rawValue }
    }

    let id: UUID
    let kind: Kind
    let ship: ShipID
    /// Where the ship is docked now.
    let port: StationID
    let request: PlannerIntent
    let target: StationID
    let current: VoyageDraft
    /// Cargo aboard when the request was made, for proposed loads.
    var held: [CommodityID: Int] = [:]

    var options: [Option] {
        switch kind {
        case .destination where !exclusive: [.keep, .replace, .stopFirst, .stopAfter]
        case .destination, .sameStop, .stale: [.keep, .replace]
        }
    }

    /// The plan holds one passenger party and one proposed load. A request
    /// for another can't join as an extra stop without replacing it.
    var exclusive: Bool {
        if let cabin = request.cabin, let planned = current.cabin, planned != cabin { return true }
        if let buy = request.purchase, current.goods.contains(where: { $0.item != buy.commodity }) { return true }
        return false
    }

    /// The work the replace option would remove. Shown before it happens.
    var dropped: (jobs: [FreightOffer], cabin: CabinReservation?, goods: [VoyageDraft.Goods]) {
        let next = (try? current.resolving(self, .replace)) ?? current
        return (current.jobs.filter { job in !next.jobs.contains { $0.id == job.id } },
                next.cabin == current.cabin ? nil : current.cabin,
                current.goods.filter { !next.goods.contains($0) })
    }

    static func == (a: VoyageChoice, b: VoyageChoice) -> Bool { a.id == b.id }
}

enum VoyageProposal: Equatable {
    case applied(VoyageDraft)
    case choose(VoyageChoice)

    var draft: VoyageDraft? { if case .applied(let draft) = self { draft } else { nil } }
    var choice: VoyageChoice? { if case .choose(let choice) = self { choice } else { nil } }
}

extension VoyageDraft {
    /// Start a plan from a request. Captain limits and reserve carry over
    /// from any previous plan for this ship, even one for another port.
    init(ship: ShipID, origin: StationID, request: PlannerIntent, previous: VoyageDraft?,
         held: [CommodityID: Int] = [:], at time: GameTime) {
        self.init(ship: ship, origin: origin, drafted: time)
        if let previous {
            fuelReserve = previous.fuelReserve
            limits = previous.limits
            // Money already spent at this port still counts for this leg.
            if previous.origin == origin { spent = previous.spent }
            if request.target == nil, previous.origin == origin {
                stops = previous.stops
                burn = previous.burn
            }
            // A wait the captain chose at this dock stays with the next
            // plan. A party boarding at another time asks before it replaces
            // it. A shift belonged to the old plan's party and the latest
            // departure to its job, so neither carries.
            if previous.origin == origin {
                if !previous.timing.followsWork { timing = previous.timing }
                if previous.replacedTiming?.followsWork == false { replacedTiming = previous.replacedTiming }
            }
        }
        if let target = request.target { stops = [target] }
        if !request.isEmpty {
            burn = request.burn
            if timing == .now { timing = Self.timing(for: request) }
        }
        adopt(request, held: held)
        normalize()
    }

    static func timing(for request: PlannerIntent) -> Timing {
        if let shift = request.boardingTime { return .shift(shift) }
        return request.preferWindow && request.cabin == nil ? .window : .now
    }

    /// Add the request's work. Callers have already resolved any conflict.
    private mutating func adopt(_ request: PlannerIntent, held: [CommodityID: Int]) {
        if let job = request.job {
            jobs.removeAll { $0.id == job.id || $0.destination == job.destination }
            jobs.append(job)
        }
        // Once a job or party flies the sale's leg, its spare cargo stays
        // aboard unless the captain chooses to sell. Removing the work later
        // never turns that into a sale. Work for another stop changes nothing.
        if let port = saleAt, request.job?.destination == port || request.cabin?.destination == port { saleAt = nil }
        if let cabin = request.cabin {
            // Cabin's own boarding choice for the planned group replaces its
            // shift. Any other wait the captain set is kept aside until they
            // confirm. A party for a later stop leaves the first leg alone.
            let sameGroup = self.cabin.map { $0.acceptsEdit(cabin) } ?? false
            self.cabin = cabin
            let boarding: Timing = request.boardingTime.map { .shift($0) } ?? .now
            if cabin.destination == destination, timing != boarding {
                let groupShift = if case .shift = timing { sameGroup } else { false }
                let kept = replacedTiming ?? (timing == .now || groupShift ? nil : timing)
                timing = boarding
                replacedTiming = kept
            }
        }
        if let buy = request.purchase {
            goods.removeAll { $0.item == buy.commodity }
            var proposal = Goods(buy, held: held)
            // A quote made before cargo was loaded must not buy it twice.
            if let job = request.job, job.commodity == buy.commodity {
                proposal.quantity = min(buy.quantity, max(0, job.quantity - held[buy.commodity, default: 0]))
            }
            if proposal.quantity > 0 { goods.append(proposal) }
            if request.job == nil, request.cabin == nil, let port = request.target,
               !jobs.contains(where: { $0.destination == port }), cabin?.destination != port {
                saleAt = port
            }
        }
    }

    /// Merge a request from any desk. Compatible work joins the plan.
    /// Anything that would move, replace or drop work asks the captain.
    /// An empty request only opens the plan, even one from another port.
    static func propose(_ request: PlannerIntent, onto current: VoyageDraft?, ship: ShipID,
                        port: StationID, held: [CommodityID: Int] = [:], at time: GameTime) -> VoyageProposal {
        if request.isEmpty {
            if let current, current.ship == ship, current.origin == port || current.hasWork { return .applied(current) }
            return .applied(VoyageDraft(ship: ship, origin: port, request: request, previous: current, held: held, at: time))
        }
        let target = request.target
        let choice = { (kind: VoyageChoice.Kind, current: VoyageDraft) in
            VoyageProposal.choose(VoyageChoice(id: UUID(), kind: kind, ship: ship, port: port, request: request,
                                               target: target ?? current.destination ?? port, current: current, held: held))
        }
        // A route with several stops is the captain's work too.
        guard let current, current.ship == ship, current.hasWork || (current.origin == port && current.stops.count > 1) else {
            return .applied(VoyageDraft(ship: ship, origin: port, request: request, previous: current, held: held, at: time))
        }
        if current.origin != port { return choice(.stale, current) }
        guard let target, target != port else { return .applied(current) }
        guard current.stops.contains(target) else { return choice(.destination, current) }
        // Same route. Another contract, party or load would replace the
        // one already chosen, so that still needs a decision.
        if let job = request.job, current.jobs.contains(where: { $0.destination == job.destination && $0.id != job.id }) {
            return choice(.sameStop, current)
        }
        if let cabin = request.cabin, let planned = current.cabin, !planned.acceptsEdit(cabin) {
            return choice(.sameStop, current)
        }
        if let buy = request.purchase, current.goods.contains(where: { $0.item != buy.commodity }) {
            return choice(.sameStop, current)
        }
        var next = current
        next.adopt(request, held: held)
        next.drafted = time
        next.normalize()
        return .applied(next)
    }

    /// Apply the captain's answer to a choice.
    func resolving(_ choice: VoyageChoice, _ option: VoyageChoice.Option) throws -> VoyageDraft {
        guard choice.options.contains(option) else {
            throw CommandRejection(reason: .invalidState, message: "Choose one of the listed options.")
        }
        var next = self
        switch (option, choice.kind) {
        case (.keep, _):
            return self
        case (.replace, .destination), (.replace, .stale):
            next = VoyageDraft(ship: ship, origin: choice.port, request: choice.request, previous: self,
                               held: choice.held, at: drafted)
        case (.replace, .sameStop):
            let request = choice.request
            if let job = request.job { next.jobs.removeAll { $0.destination == job.destination && $0.id != job.id } }
            if request.cabin != nil { next.cabin = nil }
            if request.purchase != nil { next.goods.removeAll() }
            next.adopt(request, held: choice.held)
        case (.stopFirst, _):
            next.stops.removeAll { $0 == choice.target }
            next.stops.insert(choice.target, at: 0)
            next.adopt(choice.request, held: choice.held)
        case (.stopAfter, _):
            next.stops.removeAll { $0 == choice.target }
            next.stops.append(choice.target)
            next.adopt(choice.request, held: choice.held)
        }
        next.normalize()
        return next
    }

    // MARK: Explicit edits

    /// Fly straight to a stop that is already on the route.
    mutating func flyFirst(to port: StationID) {
        guard stops.contains(port) else { return }
        stops.removeAll { $0 == port }
        stops.insert(port, at: 0)
    }

    /// Remove a stop and the work bound for it. The caller confirms first.
    mutating func removeStop(_ port: StationID) {
        stops.removeAll { $0 == port }
        jobs.removeAll { $0.destination == port }
        if cabin?.destination == port { cabin = nil }
        if stops.isEmpty { goods.removeAll() }
    }

    mutating func removeJob(_ id: String) { jobs.removeAll { $0.id == id } }

    /// Accept a posting's current terms after the captain reviewed them.
    mutating func acceptTerms(_ live: FreightOffer) {
        guard let index = jobs.firstIndex(where: { $0.id == live.id }) else { return }
        jobs[index] = live
    }

    /// An empty plan at a port that keeps only the captain's settings. The
    /// market response belongs to one leg's route and load, so it goes.
    func settingsOnly(at port: StationID, time: GameTime) -> VoyageDraft {
        var next = VoyageDraft(ship: ship, origin: port, burn: burn, fuelReserve: fuelReserve, limits: limits, drafted: time)
        if port == origin { next.spent = spent }
        return next
    }

    /// A purchase made outside the plan, kept for disclosure only.
    mutating func noteOutside(_ item: CommodityID, _ quantity: Int) {
        guard quantity > 0 else { return }
        var list = outside ?? []
        if let index = list.firstIndex(where: { $0.item == item }) {
            list[index].quantity = min(1_000_000_000, Int(clamping: Int128(list[index].quantity) + Int128(quantity)))
        } else if list.count < 16 {
            list.append(Outside(item: item, quantity: min(1_000_000_000, quantity)))
        }
        outside = list
    }

    /// Record a purchase made for this leg from the plan.
    mutating func record(_ result: CommandResult) {
        guard case .accepted(let receipt) = result else { return }
        let paid: Int
        switch receipt {
        case .bought(_, _, let total): paid = total
        case .refueled(_, _, let total): paid = total
        default: return
        }
        let (sum, overflow) = (spent ?? 0).addingReportingOverflow(max(0, paid))
        spent = overflow ? Int.max : sum
    }

    /// The first leg's timing exactly as the captain set it. A timing the
    /// leg can't fly is never changed here: ``timingConflict`` names it
    /// and blocks departure until the captain chooses.
    var legTiming: Timing { timing }

    /// The plan leaves from the dock now. A shift, a delay or the latest
    /// departure is approved in Orders. Flight waits for a window at the
    /// dock and then departs now.
    var departsNow: Bool { timing == .now && timingConflict == nil }

    /// Why the first leg can't fly its timing as set, if it can't. A shift
    /// boards a party, a window or a delay waits with cargo, the latest
    /// departure follows a job.
    enum TimingConflict: Equatable, Sendable {
        /// A party's boarding replaced this wait. Confirm or keep the wait.
        case replaced(Timing)
        /// Passengers board at their own time. They can't hold for this.
        case partyCantWait(Timing)
        /// The shift was the passengers' boarding time. None are left.
        case shiftWithoutParty(GameTime)
        /// The latest departure follows a job. None is left on this leg.
        case latestWithoutJob
    }

    var timingConflict: TimingConflict? {
        let party = firstLegCabin != nil
        switch timing {
        case .window, .delay, .latest:
            if party { return .partyCantWait(timing) }
            if timing == .latest, firstLegJobs.isEmpty { return .latestWithoutJob }
        case .shift(let time):
            if !party { return .shiftWithoutParty(time) }
        case .now:
            break
        }
        if party, let replaced = replacedTiming { return .replaced(replaced) }
        return nil
    }

    /// The captain's answer to a timing conflict.
    mutating func chooseTiming(_ value: Timing) {
        timing = value
        replacedTiming = nil
    }

    /// What the spend cap still allows for this leg, if the captain set one.
    var capLeft: Int? { limits.maximumSpend.map { max(0, $0 - min($0, spent ?? 0)) } }

    mutating func touch(_ time: GameTime) {
        drafted = time
        normalize()
    }
}

// MARK: - Live review

/// Compares one draft with the live dock. Nothing here changes the draft.
/// Status labels show what is proposed, aboard, approved, changed or gone.
struct VoyageReview {
    enum Status: Equatable {
        case proposed
        case partlyAboard(have: Int, need: Int)
        case aboard
        case approved
        case changed(String)
        case expired(String)

        var label: String {
            switch self {
            case .proposed: "Draft"
            case .partlyAboard(let have, let need): "\(have)/\(need) aboard"
            case .aboard: "Loaded"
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
        let planned: FreightOffer
        let live: FreightOffer?
        let status: Status
        var id: String { planned.id }
    }

    struct Party {
        let planned: CabinReservation
        let live: CabinReservation?
        let status: Status
    }

    struct Load {
        let goods: VoyageDraft.Goods
        let live: OrderQuote?
        let status: Status
    }

    enum Conflict: Equatable {
        /// The plan belongs to another port.
        case elsewhere(StationID)
        /// A job bound for a later stop cannot be signed on the first leg yet.
        case through(FreightOffer, first: StationID)
        /// Public passengers bound for a later stop.
        case passengersLater(CabinReservation, first: StationID)
        /// The current flight rules reject this combination.
        case combined(String)
        /// Only one contract can be signed per departure.
        case contracts(Int)
        /// The first leg can't fly its timing as set. Departure waits for
        /// the captain's choice, never a silent change.
        case timing(VoyageDraft.TimingConflict)
    }

    let draft: VoyageDraft
    let jobs: [Job]
    let party: Party?
    let loads: [Load]
    let conflicts: [Conflict]

    var blocked: Bool {
        !conflicts.isEmpty || jobs.contains { $0.status.blocksDeparture } || party?.status.blocksDeparture == true
    }

    init(draft: VoyageDraft, state: GameState, catalog: GameCatalog, gate: [PassengerOffer],
         combined: (FreightOffer, CabinReservation) -> String? = { _, _ in nil }) {
        self.draft = draft
        let here = state.player.currentStation == draft.origin && !state.isTravelling
        let ship = state.player.ownedShips[draft.ship]
        let approved: [ScheduledLeg] = {
            guard let run = state.orders.active, run.ship == draft.ship, case .route(let legs) = run.instruction else { return [] }
            return Array(legs.dropFirst(run.index))
        }()
        let away = "Planned at \(catalog.portName(draft.origin))."
        jobs = draft.jobs.map { planned in
            let live = here ? state.board.offers.first { $0.id == planned.id } : nil
            let status: Status
            if !here { status = .expired(away) }
            else if let live, !live.isOpen(at: state.currentTime) { status = .expired("Signing closed \(GameTimeText.deadline(live.acceptUntil)).") }
            else if live == nil { status = .expired("The posting left the board.") }
            else if let live, live != planned {
                status = .changed("Now \(live.lane.payment.credits), due \(GameTimeText.day(live.dueAt)).")
            } else if approved.contains(where: { $0.offer?.id == planned.id }) { status = .approved }
            else {
                let have = min(planned.quantity, ship?.cargo[planned.commodity, default: 0] ?? 0)
                status = have >= planned.quantity ? .aboard : have > 0 ? .partlyAboard(have: have, need: planned.quantity) : .proposed
            }
            return Job(planned: planned, live: live, status: status)
        }
        party = draft.cabin.map { planned in
            let offer = here ? gate.first { $0.id == planned.destination } : nil
            let live = offer?.reserving(planned.partyIDs)
            let status: Status
            if !here { status = .expired(away) }
            else if live == nil { status = .expired("The group left the gate.") }
            else if live != planned { status = .changed("The gate changed this group’s terms.") }
            else if approved.contains(where: { $0.cabin == planned }) { status = .approved }
            else { status = .proposed }
            return Party(planned: planned, live: live, status: status)
        }
        loads = draft.goods.map { goods in
            let aboard = ship?.cargo[goods.item, default: 0] ?? 0
            let remaining = goods.remaining(aboard: aboard)
            let quote = here && remaining > 0 ? try? state.orderQuote(.buy, commodity: goods.item, quantity: remaining,
                                                                       station: draft.origin, ship: draft.ship, catalog: catalog) : nil
            let status: Status
            if !here { status = .expired(away) }
            else if remaining == 0 { status = .aboard }
            else if quote == nil { status = .expired("The market can’t fill this load.") }
            else if remaining < goods.quantity { status = .partlyAboard(have: goods.quantity - remaining, need: goods.quantity) }
            else { status = .proposed }
            return Load(goods: goods, live: quote, status: status)
        }
        var conflicts: [Conflict] = []
        if !here {
            conflicts.append(.elsewhere(draft.origin))
        } else if let first = draft.destination {
            for job in draft.jobs where job.destination != first {
                conflicts.append(.through(job, first: first))
            }
            if let cabin = draft.cabin, cabin.destination != first {
                conflicts.append(.passengersLater(cabin, first: first))
            }
            let direct = draft.firstLegJobs
            if direct.count > 1 { conflicts.append(.contracts(direct.count)) }
            if let job = direct.first, let cabin = draft.firstLegCabin, let reason = combined(job, cabin) {
                conflicts.append(.combined(reason))
            }
            if let timing = draft.timingConflict { conflicts.append(.timing(timing)) }
        }
        self.conflicts = conflicts
    }
}

extension VoyageReview.Conflict {
    func message(_ catalog: GameCatalog) -> String {
        switch self {
        case .elsewhere(let port):
            "This plan was made at \(catalog.portName(port)). Its work can’t be loaded or signed here."
        case .through(let job, let first):
            "\(job.lane.name) delivers to \(catalog.portName(job.destination)). Through delivery isn’t available yet, so it can’t be signed on a flight to \(catalog.portName(first))."
        case .passengersLater(let cabin, let first):
            "\(cabin.seatLabel) for \(catalog.portName(cabin.destination)) can’t board a flight to \(catalog.portName(first))."
        case .combined(let reason):
            reason
        case .contracts(let count):
            "\(count) contracts share this flight. Today one contract is signed per departure."
        case .timing(.replaced(let wait)):
            "The passengers’ boarding replaced your \(wait.phrase). Nothing departs until you choose."
        case .timing(.partyCantWait(let wait)):
            "Passengers board at their own time and can’t hold for your \(wait.phrase). Nothing departs until you choose."
        case .timing(.shiftWithoutParty(let time)):
            "Departure at \(GameTimeText.stamp(time)) was the passengers’ boarding time, and no party is on this leg now. Choose when to leave."
        case .timing(.latestWithoutJob):
            "The latest departure followed a job that is no longer on this leg. Choose when to leave."
        }
    }
}

extension VoyageDraft.Timing {
    /// A shift boards a party and the latest departure follows a job.
    var followsWork: Bool {
        switch self {
        case .shift, .latest: true
        case .now, .window, .delay: false
        }
    }

    /// The captain's timing in a sentence: "3-day delay".
    var phrase: String {
        switch self {
        case .now: "departure now"
        case .window: "wait for the next window"
        case .shift(let time): "boarding at \(GameTimeText.stamp(time))"
        case .delay(let days): days == 1 ? "1-day delay" : "\(days)-day delay"
        case .latest: "latest departure for the job"
        }
    }
}
