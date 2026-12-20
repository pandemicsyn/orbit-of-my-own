import GameCore
import OrbitalMechanics

/// Editing is local to the desk. Only the exact, reviewed instruction reaches
/// GameCore. Drafts never reserve a job, move a ship or enter a checkpoint.
struct RouteDraft {
    enum Timing: String, CaseIterable {
        case now = "Now"
        case shift = "Next shift"
        case delay = "Delay"
        case window = "Window"
        case latest = "Latest"
    }

    let start: GameState
    let catalog: GameCatalog
    let planner: GameTransferPlanner
    let choices: [LoadPlan]
    let ship: ShipState
    private(set) var timing: Timing = .now
    /// A timing the captain set that this leg can't fly any more, such as
    /// the latest departure after its job left. The shared plan keeps it
    /// and approval waits until the captain picks a timing.
    private(set) var heldTiming: VoyageDraft.Timing?
    /// The timing came from the captain, in Orders or from the shared
    /// plan, not from a suggestion. Only a chosen timing is ever held.
    private var timingChosen = false
    private(set) var delay = 10
    private(set) var window: GameTime?
    private(set) var latest: GameTime?
    private(set) var leg: ScheduledLeg
    private(set) var projection: LegProjection?
    private(set) var issue: String?
    private(set) var alternateProjection: LegProjection?

    struct BackupQuote {
        let load: AlternateLoad
        let net: Int
    }
    private let spotLoads: [ScheduledLeg]
    private(set) var alternatives: [BackupQuote] = []
    // Quote-following defaults stop moving once the captain edits a limit.
    private enum Limit { case unit, spend, sale }
    private var pinned = Set<Limit>()
    /// Set only when the captain chose to sell or keep extras.
    private var saleChoice: Bool?
    /// The shared plan's limits. A limit this leg can't show, such as a
    /// unit ceiling with nothing to buy, is kept as the captain set it.
    private var carried = VoyageDraft.Limits()
    private var carriedItem: CommodityID?
    /// What the shared plan already paid at this port from Flight or Cabin.
    /// The leg's own cap is what is left of the captain's cap: moving the
    /// plan into Orders never restores money already spent.
    private(set) var alreadySpent = 0
    /// The captain's cap and what it left for this leg, while unedited.
    private var capLeft: (cap: Int, left: Int)?

    init?(state: GameState, catalog: GameCatalog, planner: GameTransferPlanner, intent: PlannerIntent? = nil) {
        guard let port = state.player.currentStation, !state.isTravelling, let ship = state.player.boardedShip,
              let hull = catalog.hulls[ship.hull], let burn = hull.burns.first else { return nil }
        start = state
        self.catalog = catalog
        self.planner = planner
        self.ship = ship
        // Calculate suggestions once per arrival, not on every keystroke.
        let desk = FreightDesk(state: state, catalog: catalog, planner: planner, windows: false)
        let ranked = desk.singleLoads().sorted { $0.forecast.ratePerDay > $1.forecast.ratePerDay }
        var jobs: Set<String> = [], ports: Set<StationID> = []
        let paid = ranked.filter { plan in
            guard let job = plan.offer else { return false }
            return jobs.insert(job.id).inserted
        }
        let spot = ranked.filter { $0.offer == nil && $0.cabin == nil && ports.insert($0.destination).inserted }
        let cabins = PassengerDesk(state: state, catalog: catalog, planner: planner).departures
            .flatMap { [$0.now, $0.nextShift].compactMap { $0 } }
        choices = paid + cabins + spot
        spotLoads = ranked.compactMap { plan in
            guard plan.offer == nil, plan.cabin == nil, plan.purchases.count == 1,
                  plan.forecast.unsold == 0, plan.affordable else { return nil }
            return ScheduledLeg(plan: plan)
        }
        let service = hull.passengerSeats > 1 ? cabins.filter { $0.affordable && $0.forecast.net > 0 }
            .max { $0.forecast.ratePerDay < $1.forecast.ratePerDay } : nil
        // Match the first lead at the dock when it can still earn a profit.
        // An explicit planner selection always takes precedence.
        let opening = state.firstDispatch(in: catalog).flatMap { lead in
            paid.first { $0.offer?.id == lead.id && $0.forecast.net > 0 }
        }
        if let intent, let destination = intent.destination {
            leg = ScheduledLeg(
                origin: port, destination: destination, burn: intent.burn, departure: state.currentTime,
                latestDeparture: intent.job?.acceptUntil ?? intent.cabin?.closesAt ?? state.currentTime,
                offer: intent.job, cabin: intent.cabin,
                purchases: intent.purchase.map { [.init(item: $0.commodity, quantity: $0.quantity, unitCeiling: $0.lastUnitPrice)] } ?? [],
                maximumSpend: state.player.credits, minimumSpotProceeds: intent.job == nil && intent.purchase != nil ? 0 : nil
            )
            timing = intent.cabin != nil ? (intent.boardingTime == nil ? .now : .shift) : (intent.preferWindow ? .window : .now)
            timingChosen = timing != .now
        } else if let best = service ?? opening ?? paid.first(where: { $0.forecast.net > 0 }) ?? ranked.first {
            leg = ScheduledLeg(plan: best)
            if best.cabin != nil && best.waitSeconds > 0 { timing = .shift }
        } else {
            let target = desk.flights.first.map { StationID(rawValue: $0.destination.rawValue) }
                ?? catalog.stations.keys.filter { $0 != port }.sorted { $0.rawValue < $1.rawValue }.first
            guard let target else { return nil }
            leg = ScheduledLeg(origin: port, destination: target, burn: burn, departure: state.currentTime,
                               latestDeparture: state.currentTime, maximumSpend: state.player.credits)
        }
        recalculate()
    }

    var spend: Int { projection?.spend ?? 0 }
    var availableBurns: [BurnProfile] {
        BurnProfile.allCases.filter { catalog.hulls[ship.hull]?.burns.contains($0) == true }
    }

    var availableTimings: [Timing] {
        if leg.cabin != nil { return [.now, .shift] }
        return Timing.allCases.filter { $0 != .shift && ($0 != .latest || leg.offer != nil) }
    }

    var hasExtras: Bool {
        ship.lots.reduce(0) { $0 + $1.quantity } + leg.purchases.reduce(0) { $0 + $1.quantity } > (leg.offer?.quantity ?? 0)
    }

    var limitWarning: String? {
        guard let projection else { return issue }
        if case .adaptive(let backup) = leg.response {
            guard let other = alternateProjection else { return "Review the alternate load for this burn and window." }
            if other.spend > leg.maximumSpend { return "The alternate exceeds your spending cap." }
            if other.net < backup.minimumNet || other.spotProceeds < backup.minimumProceeds ||
                (other.purchases.first?.lastUnitPrice ?? 0) > backup.purchase.unitCeiling {
                return "The alternate is outside its limits and would stop today."
            }
        }
        if let order = leg.purchases.first, let price = projection.purchases.first?.lastUnitPrice, price > order.unitCeiling {
            return "Last unit quoted at \(price.credits). The unit limit would stop this leg."
        }
        if projection.spend > leg.maximumSpend { return "The load and fuel exceed your spending cap." }
        if let floor = leg.minimumSpotProceeds, projection.spotProceeds < floor {
            return "Expected spot proceeds are below your sale floor."
        }
        return nil
    }

    var description: String {
        // A combined crossing names both commitments.
        if let cabin = leg.cabin, let offer = leg.offer { return "\(offer.quantity) × \(catalog.good(offer.commodity)) + \(cabin.partyLabel)" }
        if let cabin = leg.cabin { return cabin.seatLabel }
        if let offer = leg.offer { return offer.lane.name }
        if let load = leg.purchases.first { return "\(load.quantity) × \(catalog.good(load.item))" }
        return ship.lots.isEmpty ? "Empty transfer" : "Cargo aboard"
    }

    mutating func review(_ failed: ScheduledLeg) {
        leg = failed
        // Requote only while the captain is explicitly reviewing a stopped
        // leg. Never select a later posting or change the purchase limits.
        if let old = failed.offer,
           let current = start.board.offers.first(where: { $0.id == old.id }),
           current.origin == old.origin, current.destination == old.destination,
           current.commodity == old.commodity, current.quantity == old.quantity {
            leg.offer = current
        }
        timing = failed.cabin != nil && failed.departure > start.currentTime ? .shift : .now
        pinned = [.unit, .spend, .sale]
        recalculate()
    }

    /// Take a quoted job, party or load from the picker. The captain's
    /// reserve, burn, timing and limits stay. Work for the same port that
    /// the pick doesn't replace stays too: a job keeps the party and a party
    /// keeps the job. A new price never raises a limit the captain set.
    /// Callers confirm ``dropped(by:)`` first when it isn't empty.
    mutating func use(_ plan: LoadPlan) {
        let old = leg
        let was = draftTiming
        stashLimits()
        leg = merged(with: plan)
        if availableBurns.contains(old.burn) { leg.burn = old.burn }
        leg.fuelReserve = old.fuelReserve
        if let sell = saleChoice {
            leg.minimumSpotProceeds = sell ? (leg.minimumSpotProceeds ?? 0) : nil
        } else if leg.offer != nil || leg.cabin != nil {
            leg.minimumSpotProceeds = nil
        }
        dropCeiling(unlessFor: leg.purchases.first?.item)
        reapplyLimits()
        let boardsLater = leg.cabin != nil && plan.cabin != nil && plan.waitSeconds > 0
        restoreHeldIfFlyable()
        if boardsLater, timing == .now || !timingChosen { timing = .shift }
        else { holdTimingIfUnflyable(was: was, otherwise: boardsLater ? .shift : .now) }
        recalculate()
    }

    /// The leg a pick would produce before settings are applied.
    private func merged(with plan: LoadPlan) -> ScheduledLeg {
        var next = ScheduledLeg(plan: plan)
        guard next.destination == leg.destination else { return next }
        if plan.offer != nil, next.cabin == nil { next.cabin = leg.cabin }
        if plan.cabin != nil, next.offer == nil { next.offer = leg.offer }
        if next.purchases.isEmpty, plan.offer != nil || plan.cabin != nil { next.purchases = leg.purchases }
        return next
    }

    /// Work and limits this leg would lose to a pick, named for the
    /// confirmation. Empty when the pick only adds to or refreshes the leg.
    func dropped(by plan: LoadPlan) -> [String] {
        let next = merged(with: plan)
        var parts: [String] = []
        if let offer = leg.offer, next.offer?.id != offer.id {
            parts.append("\(offer.lane.name) (\(offer.quantity) × \(catalog.good(offer.commodity)))")
        }
        if let cabin = leg.cabin, next.cabin?.partyIDs != cabin.partyIDs { parts.append(cabin.seatLabel) }
        for buy in leg.purchases where !next.purchases.contains(where: { $0.item == buy.item }) {
            parts.append("\(buy.quantity) × \(catalog.good(buy.item)) to buy")
        }
        if let limit = ceilingDropped(by: next.purchases.first?.item) { parts.append(limit) }
        return parts
    }

    /// Choosing your own cargo drops the job, the party and any unit limit
    /// set for another item.
    func dropped(byItem item: CommodityID?) -> [String] {
        var parts: [String] = []
        if let offer = leg.offer { parts.append("\(offer.lane.name) (\(offer.quantity) × \(catalog.good(offer.commodity)))") }
        if let cabin = leg.cabin { parts.append(cabin.seatLabel) }
        if let limit = ceilingDropped(by: item) { parts.append(limit) }
        return parts
    }

    /// A unit limit is set for one item. Another item can't inherit it.
    private func ceilingDropped(by item: CommodityID?) -> String? {
        guard let item, let ceiling = captainLimits.unitCeiling, let owner = ceilingItem, owner != item else { return nil }
        return "your \(ceiling.credits) unit limit on \(catalog.good(owner).lowercased())"
    }

    /// The item the captain's unit limit was set for, when known.
    private var ceilingItem: CommodityID? {
        pinned.contains(.unit) ? leg.purchases.first?.item ?? carriedItem : carriedItem
    }

    private mutating func dropCeiling(unlessFor item: CommodityID?) {
        guard let item, let owner = carriedItem, owner != item else { return }
        carried.unitCeiling = nil
        carriedItem = nil
    }

    /// Keep the captain's limits through a change of leg.
    private mutating func stashLimits() {
        let limits = captainLimits
        if pinned.contains(.unit), let item = leg.purchases.first?.item { carriedItem = item }
        carried = VoyageDraft.Limits(maximumSpend: limits.maximumSpend, unitCeiling: limits.unitCeiling, unitItem: carriedItem,
                                     saleFloor: limits.saleFloor, sellExtras: carried.sellExtras)
    }

    /// Put kept limits back on the leg wherever it can show them.
    private mutating func reapplyLimits() {
        if let spend = carried.maximumSpend {
            leg.maximumSpend = max(0, spend - min(spend, alreadySpent))
            capLeft = (spend, leg.maximumSpend)
            pinned.insert(.spend)
        }
        pinned.remove(.unit)
        if let ceiling = carried.unitCeiling, let item = leg.purchases.first?.item, carriedItem == nil || carriedItem == item {
            leg.purchases[0].unitCeiling = ceiling
            carriedItem = item
            pinned.insert(.unit)
        }
        pinned.remove(.sale)
        if let floor = carried.saleFloor, leg.minimumSpotProceeds != nil {
            leg.minimumSpotProceeds = floor
            pinned.insert(.sale)
        }
    }

    mutating func chooseDestination(_ destination: StationID) {
        let was = draftTiming
        stashLimits()
        leg.response = nil
        leg.destination = destination
        leg.offer = nil
        leg.cabin = nil
        holdTimingIfUnflyable(was: was)
        leg.minimumSpotProceeds = saleChoice == true && !leg.purchases.isEmpty ? 0 : nil
        reapplyLimits()
        recalculate()
    }

    /// Callers confirm ``dropped(byItem:)`` first when it isn't empty.
    mutating func chooseItem(_ item: CommodityID?) {
        let was = draftTiming
        stashLimits()
        leg.response = nil
        leg.offer = nil
        leg.cabin = nil
        holdTimingIfUnflyable(was: was)
        leg.purchases = item.map { [PurchaseLimit(item: $0, quantity: 1, unitCeiling: 1)] } ?? []
        leg.minimumSpotProceeds = item == nil || saleChoice == false ? nil : 0
        dropCeiling(unlessFor: item)
        reapplyLimits()
        recalculate()
    }

    mutating func setTiming(_ value: Timing) {
        timing = value
        heldTiming = nil
        timingChosen = true
        recalculate()
    }

    /// Keep a timing the captain chose when the leg can't fly it any more.
    /// The desk asks for a new one. It never reschedules by itself. A
    /// suggested timing just returns to its default, as before.
    private mutating func holdTimingIfUnflyable(was previous: VoyageDraft.Timing, otherwise fallback: Timing = .now) {
        guard !availableTimings.contains(timing) else { return }
        if timingChosen, heldTiming == nil, previous != .now { heldTiming = previous }
        timing = availableTimings.contains(fallback) ? fallback : .now
    }

    /// A held timing the leg can fly again, such as the latest departure
    /// once a job is back, is the captain's timing again.
    private mutating func restoreHeldIfFlyable() {
        guard let held = heldTiming else { return }
        let desk: Timing
        switch held {
        case .now: desk = .now
        case .window: desk = .window
        case .shift: desk = .shift
        case .delay(let days): desk = .delay; delay = max(1, days)
        case .latest: desk = .latest
        }
        guard availableTimings.contains(desk) else { return }
        timing = desk
        heldTiming = nil
    }

    var timingNote: String? {
        heldTiming.map { "Your \($0.phrase) no longer fits this leg. Choose a departure before approving." }
    }
    mutating func setDelay(_ value: Int) { delay = value; recalculate() }
    mutating func setBurn(_ value: BurnProfile) { leg.burn = value; recalculate() }
    mutating func setQuantity(_ value: Int) {
        guard !leg.purchases.isEmpty else { return }
        leg.purchases[0].quantity = value
        recalculate()
    }

    mutating func setReserve(_ value: Int) {
        leg.fuelReserve = value
        recalculate()
    }

    mutating func setSpotSale(_ sell: Bool) {
        stashLimits()
        leg.minimumSpotProceeds = sell ? 0 : nil
        saleChoice = sell
        reapplyLimits()
        recalculate()
    }

    /// Remove one commitment without touching the other or the load.
    mutating func removeOffer() {
        let was = draftTiming
        leg.offer = nil
        leg.response = nil
        holdTimingIfUnflyable(was: was)
        recalculate()
    }

    mutating func removeCabin() {
        let was = draftTiming
        leg.cabin = nil
        leg.response = nil
        holdTimingIfUnflyable(was: was)
        recalculate()
    }

    /// Limits the captain set, in the shared draft's terms. Quote-following
    /// values are left out so they keep following the live quote.
    var captainLimits: VoyageDraft.Limits {
        // A limit stays until the captain changes it, matches the quote or
        // confirms a change that drops it. A leg that can't show a limit
        // keeps it for the next leg that can.
        VoyageDraft.Limits(
            maximumSpend: pinned.contains(.spend) ? capLeft.flatMap { $0.left == leg.maximumSpend ? $0.cap : nil }
                ?? Int(clamping: Int128(leg.maximumSpend) + Int128(alreadySpent)) : carried.maximumSpend,
            unitCeiling: pinned.contains(.unit) ? leg.purchases.first?.unitCeiling : carried.unitCeiling,
            unitItem: pinned.contains(.unit) ? leg.purchases.first?.item ?? carriedItem : carriedItem,
            saleFloor: pinned.contains(.sale) ? leg.minimumSpotProceeds : carried.saleFloor,
            sellExtras: saleChoice
        )
    }

    var draftTiming: VoyageDraft.Timing {
        if let heldTiming { return heldTiming }
        return switch timing {
        case .now: .now
        case .shift: .shift(leg.departure)
        case .delay: .delay(days: delay)
        case .window: .window
        case .latest: .latest
        }
    }

    /// Open Orders on the shared voyage draft's first leg with the captain's
    /// reserve, limits and timing. Only work for that leg's port goes on
    /// the leg. Work for later stops stays in the draft.
    init?(state: GameState, catalog: GameCatalog, planner: GameTransferPlanner, draft: VoyageDraft) {
        guard draft.origin == state.player.currentStation, let destination = draft.destination else { return nil }
        var intent = PlannerIntent(destination: destination, burn: draft.burn, job: draft.firstLegJobs.first,
                                   preferWindow: draft.timing == .window)
        intent.cabin = draft.firstLegCabin
        if case .shift(let time) = draft.timing { intent.boardingTime = time }
        self.init(state: state, catalog: catalog, planner: planner, intent: intent)
        let ship = state.player.ownedShips[draft.ship]
        leg.purchases = draft.goods.compactMap { goods in
            let remaining = goods.remaining(aboard: ship?.cargo[goods.item, default: 0] ?? 0)
            guard remaining > 0 else { return nil }
            return PurchaseLimit(item: goods.item, quantity: remaining,
                                 unitCeiling: draft.limits.unitItem.map { $0 == goods.item } ?? true
                                    ? draft.limits.unitCeiling ?? goods.quotedUnit : goods.quotedUnit)
        }
        adoptSettings(of: draft)
        if draft.limits.sellExtras == nil, leg.offer == nil, leg.cabin == nil, draft.spareCargo == .sell {
            leg.minimumSpotProceeds = draft.limits.saleFloor ?? 0
            if draft.limits.saleFloor != nil { pinned.insert(.sale) }
        }
        // A timing this leg can't fly is held for the captain, not changed.
        switch draft.timing {
        case .now: timing = .now
        case .window: timing = .window
        case .shift: timing = .shift
        case .delay(let days): timing = .delay; delay = max(1, days)
        case .latest: timing = .latest
        }
        timingChosen = draft.timing != .now
        if !availableTimings.contains(timing) {
            heldTiming = draft.timing
            timing = .now
        }
        leg.response = draft.response
        recalculate()
    }

    /// Apply the captain's reserve and limits from the shared plan to this
    /// leg, including a suggested route opened from a plan with no stops.
    mutating func adoptSettings(of draft: VoyageDraft) {
        leg.fuelReserve = draft.fuelReserve
        alreadySpent = draft.origin == start.player.currentStation ? max(0, draft.spent ?? 0) : 0
        carried = draft.limits
        carriedItem = draft.limits.unitCeiling == nil ? nil : draft.limits.unitItem ?? draft.goods.first?.item
        if let sell = draft.limits.sellExtras {
            saleChoice = sell
            leg.minimumSpotProceeds = sell ? (leg.minimumSpotProceeds ?? 0) : nil
        }
        reapplyLimits()
        recalculate()
    }

    mutating func setSpend(_ value: Int) {
        pinned.insert(.spend)
        leg.maximumSpend = value
    }
    mutating func setFloor(_ value: Int) {
        pinned.insert(.sale)
        leg.minimumSpotProceeds = value
    }
    mutating func setCeiling(_ value: Int) {
        pinned.insert(.unit)
        carriedItem = leg.purchases.first?.item
        if !leg.purchases.isEmpty { leg.purchases[0].unitCeiling = value }
    }

    /// The general load list can use a different burn for each destination.
    /// A fallback must work with the primary leg's actual timing and reserve.
    private func backupQuotes() -> [BackupQuote] {
        guard ship.cargo.isEmpty, leg.cabin == nil, leg.offer?.lane.passenger == nil else { return [] }
        var seen: Set<StationID> = []
        var quotes: [BackupQuote] = []
        for var candidate in spotLoads where candidate.burn == leg.burn {
            guard let buy = candidate.purchases.first,
                  leg.offer != nil || leg.destination != candidate.destination || leg.purchases.first?.item != buy.item,
                  seen.insert(candidate.destination).inserted else { continue }
            candidate.departure = leg.departure
            candidate.latestDeparture = leg.departure
            candidate.fuelReserve = leg.fuelReserve
            guard let quote = try? planner.project(candidate, from: start, catalog: catalog),
                  quote.net > 0, quote.arrival.player.boardedShip?.cargo.isEmpty == true,
                  let purchase = quote.purchases.first else { continue }
            let load = AlternateLoad(destination: candidate.destination,
                                     purchase: .init(item: buy.item, quantity: buy.quantity, unitCeiling: purchase.lastUnitPrice),
                                     minimumProceeds: quote.spotProceeds, minimumNet: 1)
            quotes.append(BackupQuote(load: load, net: quote.net))
        }
        return quotes
    }

    mutating func setResponse(_ response: RouteResponse?) {
        leg.response = response
        recalculate()
    }

    mutating func editBackup(_ edit: (inout AlternateLoad) -> Void) {
        if case .adaptive(var load) = leg.response {
            edit(&load)
            leg.response = .adaptive(load)
        }
    }

    mutating func matchQuote() {
        pinned.removeAll()
        carried = VoyageDraft.Limits()
        carriedItem = nil
        refreshDefaults()
    }

    private mutating func refreshDefaults() {
        guard let projection else { return }
        if !pinned.contains(.spend) { leg.maximumSpend = max(projection.spend, alternateProjection?.spend ?? 0) }
        if !pinned.contains(.unit), let price = projection.purchases.first?.lastUnitPrice, !leg.purchases.isEmpty {
            leg.purchases[0].unitCeiling = price
        }
        if !pinned.contains(.sale), leg.minimumSpotProceeds != nil { leg.minimumSpotProceeds = projection.spotProceeds }
    }

    private mutating func recalculate() {
        projection = nil
        alternateProjection = nil
        alternatives = []
        issue = nil
        window = leg.cabin == nil ? try? planner.window(for: leg, from: start, catalog: catalog) : nil
        latest = leg.offer == nil ? nil : try? planner.latestDeparture(for: leg, from: start, catalog: catalog)
        switch timing {
        case .now: leg.departure = start.currentTime
        case .shift:
            guard let cabin = leg.cabin, cabin.nextShift >= start.currentTime, cabin.nextShift <= cabin.closesAt else {
                issue = "This party cannot wait for the next shift. Choose Now or change passengers."
                return
            }
            leg.departure = cabin.nextShift
        case .delay: leg.departure = start.currentTime.addingDays(delay)
        case .latest:
            guard let latest else {
                issue = "No departure can meet this deadline with the selected burn, load and reserve."
                return
            }
            leg.departure = latest
        case .window:
            guard let window else {
                issue = "No better window is available. Choose Now, Delay or another burn."
                return
            }
            leg.departure = window
        }
        leg.latestDeparture = latest ?? leg.offer?.acceptUntil ?? leg.cabin?.closesAt ?? leg.departure
        if case .flexible(let days) = leg.response, leg.offer == nil, leg.cabin == nil {
            leg.latestDeparture = leg.departure.addingDays(days)
        }
        if let cabin = leg.cabin, leg.departure < cabin.readyAt {
            issue = "This group arrives on the next shift. Wait for them or choose a group ready now."
            return
        }
        if let offer = leg.offer, leg.departure > leg.latestDeparture {
            issue = leg.departure > offer.acceptUntil
                ? "This window opens after the posting closes. Choose an earlier time or remove the contract."
                : "This burn would miss the deadline or cut into your reserve. Choose an earlier departure."
            return
        }
        do {
            projection = try planner.project(leg, from: start, catalog: catalog)
            alternatives = backupQuotes()
            if let other = leg.alternative {
                alternateProjection = try planner.project(other, from: start, catalog: catalog)
            }
            refreshDefaults()
        } catch {
            let message = (error as? CommandRejection)?.message ?? "Cannot quote this load and burn together."
            issue = projection == nil ? message : "Backup · " + message
        }
    }
}

struct OrderRoute {
    private(set) var previous: [RouteDraft] = []
    var current: RouteDraft

    /// Planned stops Orders can't show as legs yet. They stay in the
    /// shared draft whatever happens to the legs here.
    private(set) var uncovered: [StationID] = []

    init(current: RouteDraft) {
        self.current = current
    }

    /// Rebuild the itinerary from the shared draft: its first leg, then
    /// one leg with the current hold for each later stop that still fits.
    init?(state: GameState, catalog: GameCatalog, planner: GameTransferPlanner, draft: VoyageDraft) {
        guard let first = RouteDraft(state: state, catalog: catalog, planner: planner, draft: draft) else { return nil }
        current = first
        var rest = Array(draft.stops.dropFirst())
        while let stop = rest.first, canAdd {
            add()
            current.chooseItem(nil)
            current.chooseDestination(stop)
            rest.removeFirst()
        }
        uncovered = rest
    }

    var rows: [RouteDraft] { previous + [current] }
    var instruction: TradeInstruction { .route(rows.map(\.leg)) }
    var net: Int { rows.reduce(0) { $0 + ($1.projection?.net ?? 0) } }
    var budget: Int { rows.reduce(0) { $0 + $1.leg.maximumSpend } }
    var duration: Int64 { rows.reduce(0) { $0 + ($1.projection?.duration ?? 0) } }
    var rate: Double { duration > 0 ? Double(net) * Double(CoreLoopCommandHandler.gameDaySeconds) / Double(duration) : 0 }
    var canAdd: Bool {
        let alternate = current.leg.alternative?.destination
        // A held timing is settled on its own leg before another is added.
        return current.projection != nil && current.issue == nil && current.heldTiming == nil &&
            rows.count < TradeInstruction.maximumLegs &&
            (alternate == nil || alternate == current.leg.destination)
    }

    mutating func add() {
        guard canAdd, let projected = current.projection,
              let next = RouteDraft(state: projected.arrival, catalog: current.catalog, planner: current.planner) else { return }
        previous.append(current)
        current = next
    }

    mutating func remove() {
        if let step = previous.popLast() { current = step }
    }
}

extension VoyageDraft {
    /// Take the captain's edits in Orders back into the shared plan. Leg 1
    /// owns the work for its port. Work for other stops is never dropped
    /// here: any removal was confirmed in Orders first.
    mutating func absorb(_ route: OrderRoute, held: [CommodityID: Int], at time: GameTime) {
        let first = route.rows[0]
        let leg = first.leg
        guard leg.origin == origin else { return }
        let previous = destination
        stops = route.rows.map(\.leg.destination) + route.uncovered
        let abandoned = previous.flatMap { $0 == leg.destination || stops.contains($0) ? nil : $0 }
        jobs.removeAll { $0.destination == leg.destination || $0.destination == abandoned }
        if let offer = leg.offer { jobs.append(offer) }
        if let booking = leg.cabin {
            cabin = booking
        } else if let planned = cabin, planned.destination == leg.destination || planned.destination == abandoned {
            cabin = nil
        }
        goods = leg.purchases.map { buy in
            if let same = goods.first(where: { $0.item == buy.item }),
               same.remaining(aboard: held[buy.item, default: 0]) == buy.quantity { return same }
            let quote = first.projection?.purchases.first { $0.commodity == buy.item }
            return Goods(item: buy.item, quantity: buy.quantity, quotedTotal: quote?.total ?? 0,
                         quotedUnit: quote?.lastUnitPrice ?? buy.unitCeiling, baseline: held[buy.item, default: 0])
        }
        burn = leg.burn
        // A new timing from Orders settles a wait kept aside for a party.
        timing = first.draftTiming
        fuelReserve = leg.fuelReserve
        limits = first.captainLimits
        // The sale Orders shows is the sale the plan keeps.
        saleAt = leg.offer == nil && leg.cabin == nil && leg.minimumSpotProceeds != nil ? leg.destination : nil
        response = leg.response
        touch(time)
    }
}
