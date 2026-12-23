import Foundation

/// How public buyers price a posting beyond its catalog rate. Three
/// pressures act on an ordinary board lane:
///
/// - **Recent supply.** Each paid public delivery the captain makes covers
///   part of one buyer's backlog, a destination warehouse and the good it
///   requested. That buyer's next posting offers less. The discount wears
///   off as the buyer uses the cargo.
/// - **Route competition.** Independent haulers watch the traffic. A pair
///   of ports the captain keeps working draws rivals, who take the best
///   work in both directions. They drift away when the captain does.
/// - **The carrier season.** Rival lines sign seasonal contracts. A buyer
///   whose needs a rival convoy has taken pays less. A buyer whose regular
///   carrier is laid up pays more. Seasons follow the world seed from the
///   captain's license date, so each career sees a different, reproducible
///   rotation. The opening season is always calm.
///
/// Only real paid arrivals count, whoever chose the load. The posted terms
/// freeze the result and name the edition of these rules that priced them,
/// so a signed or planned job keeps its terms through any later rebalance.
/// Named guest charters, exclusive model work, commissions, Wire calls,
/// works and plant contracts keep their authored terms.
public struct FreightDemandRules: Codable, Equatable, Sendable {
    /// Names these values. Raise it with any change and move the previous
    /// rules to `GameCatalog.earlierFreightDemand`, so saved postings are
    /// still checked against the rules that priced them.
    public var edition: Int
    /// Lower base pay by this percent for each recent shipment to a buyer.
    public var supplyPercent: Int
    /// Count at most this many recent shipments per buyer. Further loads
    /// are not stored, so a flooded buyer recovers in a bounded time.
    public var supplyLimit: Int
    /// Days for a buyer to use up one shipment.
    public var supplyRecoveryDays: Int
    /// Lower base pay by this percent for each recent run on a pair of ports.
    public var routePercent: Int
    /// Count at most this many recent runs per pair of ports.
    public var routeLimit: Int
    /// Days for rivals to lose interest in one run.
    public var routeRecoveryDays: Int
    /// The share, in percent, of recent supply and route competition that
    /// applies to work needing special equipment. Few haulers can bid on
    /// it, and seasonal rivals never take it.
    public var specialistShare: Int
    /// Length of one carrier season.
    public var seasonDays: Int
    /// Chance in a thousand that rival carriers hold a buyer's contract.
    public var rivalPermille: Int
    /// Signed change in base pay while rivals cover the buyer.
    public var rivalPercent: Int
    /// Chance in a thousand that the buyer's regular carrier is laid up.
    public var shortagePermille: Int
    /// Signed change in base pay while the buyer is short of carriers.
    public var shortagePercent: Int
    /// The posted base pay never moves further than these bounds.
    public var lowestPercent: Int
    public var highestPercent: Int

    public init(edition: Int, supplyPercent: Int, supplyLimit: Int, supplyRecoveryDays: Int,
                routePercent: Int, routeLimit: Int, routeRecoveryDays: Int, specialistShare: Int,
                seasonDays: Int, rivalPermille: Int, rivalPercent: Int, shortagePermille: Int,
                shortagePercent: Int, lowestPercent: Int, highestPercent: Int) {
        self.edition = edition
        self.supplyPercent = supplyPercent
        self.supplyLimit = supplyLimit
        self.supplyRecoveryDays = supplyRecoveryDays
        self.routePercent = routePercent
        self.routeLimit = routeLimit
        self.routeRecoveryDays = routeRecoveryDays
        self.specialistShare = specialistShare
        self.seasonDays = seasonDays
        self.rivalPermille = rivalPermille
        self.rivalPercent = rivalPercent
        self.shortagePermille = shortagePermille
        self.shortagePercent = shortagePercent
        self.lowestPercent = lowestPercent
        self.highestPercent = highestPercent
    }

    /// Limits every edition must respect, so saved terms can be bounded
    /// before their edition is even looked up.
    public static let adjustmentBounds = -80...60
    static let pressureBounds = -200...0
    static let seasonBounds = -60...60
    /// The most recent work stored for one buyer or route, in thousandths.
    static let recordLimit = 10_000

    public func validate() throws {
        let invalid = CommandRejection(.invalidState, "Check the freight demand rules.")
        guard edition >= 1, (0...20).contains(supplyPercent), (0...10).contains(supplyLimit),
              (1...3_650).contains(supplyRecoveryDays), (0...20).contains(routePercent), (0...10).contains(routeLimit),
              (1...3_650).contains(routeRecoveryDays), (0...100).contains(specialistShare), (30...3_650).contains(seasonDays),
              (0...1_000).contains(rivalPermille), (0...1_000).contains(shortagePermille),
              rivalPermille + shortagePermille <= 1_000, (-60...0).contains(rivalPercent),
              (0...60).contains(shortagePercent),
              Self.adjustmentBounds.contains(lowestPercent), Self.adjustmentBounds.contains(highestPercent),
              lowestPercent <= 0, highestPercent >= 0 else { throw invalid }
    }

    /// The discount for recent work, in whole percent rounded away from
    /// zero, so specialist work still feels a light touch.
    func pressure(_ milli: Int, limit: Int, percent: Int, specialist: Bool) -> Int {
        let counted = Int128(min(max(0, milli), limit * 1_000))
        let share = Int128(specialist ? specialistShare : 100)
        return -Int((counted * Int128(percent) * share + 99_999) / 100_000)
    }

    func change(for season: FreightDemand.Season?) -> Int {
        switch season {
        case .rivalCarriers: rivalPercent
        case .carrierShortage: shortagePercent
        case nil: 0
        }
    }

    func clamped(_ total: Int) -> Int { min(highestPercent, max(lowestPercent, total)) }
}

/// The reasons and size of one posting's adjustment, frozen at posting.
public struct FreightDemand: Codable, Equatable, Sendable {
    public enum Season: String, Codable, Sendable {
        /// Rival haulers hold this buyer's seasonal contract.
        case rivalCarriers
        /// The buyer's regular carrier is laid up.
        case carrierShortage
    }

    /// The terms live behind one shared reference. A board copies offers
    /// often, and an absent adjustment then costs a single word per offer.
    private final class Terms: Sendable {
        let edition: Int, percent: Int, supplyMilli: Int, supplyPercent: Int, routeMilli: Int, routePercent: Int
        let season: Season?, seasonPercent: Int, seasonEnds: GameTime?

        init(edition: Int, percent: Int, supplyMilli: Int, supplyPercent: Int, routeMilli: Int, routePercent: Int,
             season: Season?, seasonPercent: Int, seasonEnds: GameTime?) {
            self.edition = edition
            self.percent = percent
            self.supplyMilli = supplyMilli
            self.supplyPercent = supplyPercent
            self.routeMilli = routeMilli
            self.routePercent = routePercent
            self.season = season
            self.seasonPercent = seasonPercent
            self.seasonEnds = seasonEnds
        }
    }

    private let terms: Terms

    /// The edition of the rules that priced this posting.
    public var edition: Int { terms.edition }
    /// Signed percent applied to the base freight pay, after the bounds.
    public var percent: Int { terms.percent }
    /// The captain's recent shipments to this buyer, in thousandths.
    public var supplyMilli: Int { terms.supplyMilli }
    /// The part of `percent` owed to recent supply. Zero or negative.
    public var supplyPercent: Int { terms.supplyPercent }
    /// The captain's recent runs between these two ports, in thousandths.
    public var routeMilli: Int { terms.routeMilli }
    /// The part of `percent` owed to rival haulers on this route.
    public var routePercent: Int { terms.routePercent }
    public var season: Season? { terms.season }
    public var seasonPercent: Int { terms.seasonPercent }
    /// When the season changes. Later postings can differ.
    public var seasonEnds: GameTime? { terms.seasonEnds }

    public var recentShipments: Int { Self.count(supplyMilli) }
    public var recentRuns: Int { Self.count(routeMilli) }

    /// Whole loads or runs, safe on any decoded value.
    private static func count(_ milli: Int) -> Int {
        (min(max(milli, 0), FreightDemandRules.recordLimit) + 999) / 1_000
    }

    init(edition: Int, percent: Int, supplyMilli: Int, supplyPercent: Int, routeMilli: Int, routePercent: Int,
         season: Season?, seasonPercent: Int, seasonEnds: GameTime?) {
        terms = Terms(edition: edition, percent: percent, supplyMilli: supplyMilli, supplyPercent: supplyPercent,
                      routeMilli: routeMilli, routePercent: routePercent, season: season,
                      seasonPercent: seasonPercent, seasonEnds: seasonEnds)
    }

    private enum CodingKeys: String, CodingKey {
        case edition, percent, supplyMilli, supplyPercent, routeMilli, routePercent, season, seasonPercent, seasonEnds
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(edition: try c.decode(Int.self, forKey: .edition),
                  percent: try c.decode(Int.self, forKey: .percent),
                  supplyMilli: try c.decode(Int.self, forKey: .supplyMilli),
                  supplyPercent: try c.decode(Int.self, forKey: .supplyPercent),
                  routeMilli: try c.decode(Int.self, forKey: .routeMilli),
                  routePercent: try c.decode(Int.self, forKey: .routePercent),
                  season: try c.decodeIfPresent(Season.self, forKey: .season),
                  seasonPercent: try c.decode(Int.self, forKey: .seasonPercent),
                  seasonEnds: try c.decodeIfPresent(GameTime.self, forKey: .seasonEnds))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(edition, forKey: .edition)
        try c.encode(percent, forKey: .percent)
        try c.encode(supplyMilli, forKey: .supplyMilli)
        try c.encode(supplyPercent, forKey: .supplyPercent)
        try c.encode(routeMilli, forKey: .routeMilli)
        try c.encode(routePercent, forKey: .routePercent)
        try c.encodeIfPresent(season, forKey: .season)
        try c.encode(seasonPercent, forKey: .seasonPercent)
        try c.encodeIfPresent(seasonEnds, forKey: .seasonEnds)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.terms === rhs.terms || (
            lhs.edition == rhs.edition && lhs.percent == rhs.percent && lhs.supplyMilli == rhs.supplyMilli &&
            lhs.supplyPercent == rhs.supplyPercent && lhs.routeMilli == rhs.routeMilli &&
            lhs.routePercent == rhs.routePercent && lhs.season == rhs.season &&
            lhs.seasonPercent == rhs.seasonPercent && lhs.seasonEnds == rhs.seasonEnds)
    }

    /// Bounds every edition shares. Each part is limited before any sum,
    /// so neither payment math nor the explanation can overflow.
    public var isWellFormed: Bool {
        let pressures = FreightDemandRules.pressureBounds, records = 0...FreightDemandRules.recordLimit
        guard edition >= 1, FreightDemandRules.adjustmentBounds.contains(percent), percent != 0,
              pressures.contains(supplyPercent), pressures.contains(routePercent),
              FreightDemandRules.seasonBounds.contains(seasonPercent),
              records.contains(supplyMilli), (supplyPercent == 0) == (supplyMilli == 0),
              records.contains(routeMilli), (routePercent == 0) == (routeMilli == 0),
              (season == nil) == (seasonEnds == nil), (season == nil) == (seasonPercent == 0),
              season != .rivalCarriers || seasonPercent < 0, season != .carrierShortage || seasonPercent > 0 else { return false }
        let parts = supplyPercent + routePercent + seasonPercent
        return percent == parts || (parts < percent && percent < 0) || (parts > percent && percent > 0)
    }
}

/// Recent public work that still moves posted rates. One entry per buyer
/// and per pair of ports, dropped once it has fully worn off.
public struct FreightHistory: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        /// `station|commodity` for a buyer, `port|port` in order for a route.
        let key: String
        /// Outstanding work at `asOf`, in thousandths of a delivery.
        let milli: Int
        let asOf: GameTime

        func outstanding(at time: GameTime, recoveryDays: Int) -> Int {
            guard time > asOf else { return milli }
            let used = Int128(time.elapsedSeconds - asOf.elapsedSeconds) * 1_000 /
                (Int128(max(1, recoveryDays)) * Int128(CoreLoopCommandHandler.gameDaySeconds))
            return Int(max(0, Int128(milli) - used))
        }
    }

    private(set) var buyers: [Entry] = []
    private(set) var routes: [Entry] = []

    static func buyer(_ station: StationID, _ commodity: CommodityID) -> String {
        station.rawValue + "|" + commodity.rawValue
    }

    static func route(_ a: StationID, _ b: StationID) -> String {
        min(a.rawValue, b.rawValue) + "|" + max(a.rawValue, b.rawValue)
    }

    func buyer(_ key: String, at time: GameTime, rules: FreightDemandRules) -> Int {
        buyers.first { $0.key == key }?.outstanding(at: time, recoveryDays: rules.supplyRecoveryDays) ?? 0
    }

    func route(_ key: String, at time: GameTime, rules: FreightDemandRules) -> Int {
        routes.first { $0.key == key }?.outstanding(at: time, recoveryDays: rules.routeRecoveryDays) ?? 0
    }

    /// Add one arrival's paid work: one load per buyer entry, repeated for
    /// several consignments to the same buyer, and one run per route,
    /// however many postings shared it. Entries that have worn off are
    /// dropped. Others keep their original record, so the decay never
    /// depends on when unrelated deliveries happened. Work beyond the
    /// counted limit is not stored: it would only postpone recovery
    /// without lowering the rate.
    mutating func record(buyers loads: [String], routes runs: Set<String>, at time: GameTime, rules: FreightDemandRules) {
        func add(_ keys: [String], to entries: [Entry], recovery: Int, limit: Int) -> [Entry] {
            var list = entries.filter { $0.outstanding(at: time, recoveryDays: recovery) > 0 }
            let cap = min(FreightDemandRules.recordLimit, limit * 1_000)
            guard cap > 0 else { return list }
            for key in keys {
                let index = list.firstIndex { $0.key == key }
                let before = index.map { list[$0].outstanding(at: time, recoveryDays: recovery) } ?? 0
                let entry = Entry(key: key, milli: min(cap, before + 1_000), asOf: time)
                if let index { list[index] = entry } else { list.append(entry) }
            }
            return list.sorted { $0.key < $1.key }
        }
        buyers = add(loads, to: buyers, recovery: rules.supplyRecoveryDays, limit: rules.supplyLimit)
        routes = add(runs.sorted(), to: routes, recovery: rules.routeRecoveryDays, limit: rules.routeLimit)
    }

    func check(at time: GameTime) throws {
        let invalid = CommandRejection(.invalidState, "The recent freight history is inconsistent.")
        for list in [buyers, routes] {
            guard Set(list.map(\.key)).count == list.count, list.map(\.key) == list.map(\.key).sorted(),
                  list.allSatisfy({
                      $0.milli > 0 && $0.milli <= FreightDemandRules.recordLimit && $0.asOf >= .zero && $0.asOf <= time &&
                          $0.key.split(separator: "|", omittingEmptySubsequences: false).count == 2
                  }) else { throw invalid }
        }
    }
}

extension FreightLane {
    /// An authored agreement with a named guest, or work reserved for one
    /// model. The story sets its terms, never the market.
    public var isCharter: Bool { passenger != nil || requiredHull != nil }
}

extension GameCatalog {
    /// Ordinary public customers. Charters, private, Wire, works,
    /// settlement and plant contracts keep their authored terms.
    func takesMarketRate(_ lane: FreightLane) -> Bool {
        freightDemand != nil && isPublicFreight(lane)
    }

    /// A lane the public board posts for an ordinary buyer, whether or not
    /// market rates are switched on.
    func isPublicFreight(_ lane: FreightLane) -> Bool {
        !lane.isCharter && freightLanes.contains { $0.id == lane.id } &&
            construction(for: lane) == nil && projects[lane.origin]?.export.id != lane.id
    }

    /// Saved public work, judged by the lane's own signed terms. A public
    /// buyer a later release withdrew can still hold a posting or cargo in
    /// flight. Only an id this catalog gives to authored work is refused.
    func couldBePublicFreight(_ lane: FreightLane) -> Bool {
        guard !lane.isCharter else { return false }
        if freightLanes.contains(where: { $0.id == lane.id }) { return isPublicFreight(lane) }
        let id = lane.id
        return campaignLane(id) == nil && !standingLanes.contains { $0.id == id } &&
            registry?.commissions.contains { $0.lanes.contains { $0.id == id } } != true &&
            !stories.contains { $0.orders.contains { $0.id == id } } &&
            !supplyPrograms.contains { $0.calls.contains { $0.id == id } }
    }

    /// The rules that priced a posting, current or earlier.
    public func freightDemandRules(edition: Int) -> FreightDemandRules? {
        if let freightDemand, freightDemand.edition == edition { return freightDemand }
        return earlierFreightDemand.first { $0.edition == edition }
    }

    func validateFreightDemand() throws {
        let editions = earlierFreightDemand + (freightDemand.map { [$0] } ?? [])
        for rules in editions { try rules.validate() }
        let numbers = editions.map(\.edition)
        guard zip(numbers, numbers.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw CommandRejection(.invalidState, "Freight demand editions must be unique and in order.")
        }
    }
}

/// Which carrier season prices a posting.
enum CarrierSeasonInput {
    /// The season the world seed draws: every posting and reload check.
    case drawn
    /// The season of lowest pay among those these rules can draw at that
    /// date, from the public calendar alone. Never reads the seed. For
    /// developer estimates only.
    case worstPossible
}

extension GameState {
    /// The posted adjustment for one public lane at this instant, or nil
    /// when the buyer pays the catalog rate.
    public func freightDemand(for lane: FreightLane, catalog: GameCatalog) -> FreightDemand? {
        freightDemand(for: lane, catalog: catalog, season: .drawn)
    }

    /// The same posting rule with the season chosen by `input`.
    func freightDemand(for lane: FreightLane, catalog: GameCatalog, season input: CarrierSeasonInput) -> FreightDemand? {
        guard let rules = catalog.freightDemand, let captain, catalog.takesMarketRate(lane) else { return nil }
        let history = freightHistory ?? FreightHistory()
        let supply = history.buyer(FreightHistory.buyer(lane.destination, lane.commodity), at: currentTime, rules: rules)
        let route = history.route(FreightHistory.route(lane.origin, lane.destination), at: currentTime, rules: rules)
        return demand(supplyMilli: supply, routeMilli: route, lane: lane, issued: captain.issued, at: currentTime,
                      rules: rules, season: input)
    }

    /// The one pricing rule, shared by posting, the reload check and the
    /// developer lookahead. Only `input` chooses how the season is found.
    private func demand(supplyMilli supply: Int, routeMilli route: Int, lane: FreightLane, issued: GameTime,
                        at time: GameTime, rules: FreightDemandRules,
                        season input: CarrierSeasonInput = .drawn) -> FreightDemand? {
        let specialist = lane.isSpecialist
        let supplyPercent = rules.pressure(supply, limit: rules.supplyLimit, percent: rules.supplyPercent, specialist: specialist)
        let routePercent = rules.pressure(route, limit: rules.routeLimit, percent: rules.routePercent, specialist: specialist)
        var season: (kind: FreightDemand.Season, ends: GameTime)?
        switch input {
        case .drawn:
            season = carrierSeason(station: lane.destination, commodity: lane.commodity, since: issued,
                                   at: time, rules: rules, specialist: specialist)
        case .worstPossible:
            season = Self.worstSeason(since: issued, at: time, rules: rules, specialist: specialist)
        }
        let seasonPercent = rules.change(for: season?.kind)
        if seasonPercent == 0 { season = nil }
        let percent = rules.clamped(supplyPercent + routePercent + seasonPercent)
        guard percent != 0 else { return nil }
        // Only work up to the limit is priced, so only that much is kept.
        // A later edition with a lower limit then still checks it.
        let supplyMilli = min(supply, rules.supplyLimit * 1_000)
        let routeMilli = min(route, rules.routeLimit * 1_000)
        return FreightDemand(edition: rules.edition, percent: percent,
                             supplyMilli: supplyPercent == 0 ? 0 : supplyMilli, supplyPercent: supplyPercent,
                             routeMilli: routePercent == 0 ? 0 : routeMilli, routePercent: routePercent,
                             season: season?.kind, seasonPercent: seasonPercent, seasonEnds: season?.ends)
    }

    /// Recent public shipments the captain made to this warehouse, in
    /// thousandths of a delivery.
    public func recentSupply(to station: StationID, of commodity: CommodityID, catalog: GameCatalog) -> Int {
        guard let rules = catalog.freightDemand else { return 0 }
        return freightHistory?.buyer(FreightHistory.buyer(station, commodity), at: currentTime, rules: rules) ?? 0
    }

    /// Credit one paid arrival. Each paid public consignment is one load
    /// for its own buyer, the warehouse and good it was posted for. Each
    /// posted pair of ports is one run for this crossing, so a stack of
    /// identical postings flown together counts once. Through freight that
    /// stopped elsewhere counts on its posted lane, at its buyer, never at
    /// a layover. A public lane a later release withdrew still counts: its
    /// buyer took the cargo. Callers pass only work the buyer actually paid.
    mutating func recordPublicDeliveries(_ offers: [FreightOffer], catalog: GameCatalog) {
        guard let rules = catalog.freightDemand, captain != nil else { return }
        let paid = offers.filter { $0.commission == nil && $0.eventID == nil && catalog.couldBePublicFreight($0.originalLane) }
        guard !paid.isEmpty else { return }
        var history = freightHistory ?? FreightHistory()
        history.record(buyers: paid.map { FreightHistory.buyer($0.destination, $0.commodity) },
                       routes: Set(paid.map { FreightHistory.route($0.origin, $0.destination) }), at: currentTime, rules: rules)
        freightHistory = history
    }

    func checkFreightHistory() throws {
        try freightHistory?.check(at: currentTime)
    }

    /// Saved market terms must belong to public work and be exactly what
    /// their own edition posts for that lane, season and recorded work.
    /// The season is redrawn from the world seed. Supply and route parts
    /// are recomputed from the recorded work, which can only lower pay.
    /// A later rebalance keeps the old edition, so frozen terms survive it.
    func checkMarketTerms(_ offer: FreightOffer, catalog: GameCatalog) -> Bool {
        guard let demand = offer.demand else { return true }
        let lane = offer.originalLane
        guard demand.isWellFormed, offer.commission == nil, offer.eventID == nil, catalog.couldBePublicFreight(lane),
              let rules = catalog.freightDemandRules(edition: demand.edition), let captain,
              demand.supplyMilli <= rules.supplyLimit * 1_000, demand.routeMilli <= rules.routeLimit * 1_000 else { return false }
        return self.demand(supplyMilli: demand.supplyMilli, routeMilli: demand.routeMilli, lane: lane,
                           issued: captain.issued, at: offer.postedAt, rules: rules) == demand
    }

    private func carrierSeason(station: StationID, commodity: CommodityID, since issued: GameTime, at time: GameTime,
                               rules: FreightDemandRules, specialist: Bool)
        -> (kind: FreightDemand.Season, ends: GameTime)? {
        guard let slot = Self.seasonSlot(since: issued, at: time, rules: rules) else { return nil }
        let roll = Int(Self.seasonRoll(seed: worldSeed ?? 0, key: FreightHistory.buyer(station, commodity),
                                       season: UInt64(slot.index)) % 1_000)
        guard let kind = Self.season(roll: roll, rules: rules, specialist: specialist) else { return nil }
        return (kind, slot.ends)
    }

    /// The public season calendar: the season under way at `time` and
    /// when it ends. Nil before the license and in the opening season.
    private static func seasonSlot(since issued: GameTime, at time: GameTime, rules: FreightDemandRules)
        -> (index: Int64, ends: GameTime)? {
        let length = Int64(rules.seasonDays) * CoreLoopCommandHandler.gameDaySeconds
        guard time > issued else { return nil }
        let index = (time.elapsedSeconds - issued.elapsedSeconds) / length
        // The first season is calm so the opening work keeps its terms.
        guard index > 0 else { return nil }
        guard let end = Int64(exactly: Int128(issued.elapsedSeconds) + Int128(length) * Int128(index + 1)) else { return nil }
        return (index, GameTime(elapsedSeconds: end))
    }

    /// The draw: the season a roll in 0..<1000 gives a buyer.
    private static func season(roll: Int, rules: FreightDemandRules, specialist: Bool) -> FreightDemand.Season? {
        if roll < rules.rivalPermille {
            // Rival convoys need the same equipment as the posting.
            return specialist ? nil : .rivalCarriers
        }
        return roll < rules.rivalPermille + rules.shortagePermille ? .carrierShortage : nil
    }

    /// The lowest-paying season the draw can give under these rules, on
    /// the public calendar. The draw is constant on each of its three roll
    /// ranges, and each non-empty range starts at one of these rolls, so
    /// they reach every possible season and no other. Ties keep the first.
    private static func worstSeason(since issued: GameTime, at time: GameTime, rules: FreightDemandRules,
                                    specialist: Bool) -> (kind: FreightDemand.Season, ends: GameTime)? {
        guard let slot = seasonSlot(since: issued, at: time, rules: rules) else { return nil }
        let starts = [0, rules.rivalPermille, rules.rivalPermille + rules.shortagePermille].filter { $0 < 1_000 }
        let possible = starts.map { season(roll: $0, rules: rules, specialist: specialist) }
        guard let worst = possible.min(by: { rules.change(for: $0) < rules.change(for: $1) }), let kind = worst else { return nil }
        return (kind, slot.ends)
    }

    /// SplitMix64 over a stable FNV-1a key. No Swift hash seeds, wall time
    /// or dictionary order, so every checkpoint draws the same season.
    static func seasonRoll(seed: UInt64, key: String, season: UInt64) -> UInt64 {
        var name: UInt64 = 0xCBF29CE484222325
        for byte in key.utf8 { name = (name ^ UInt64(byte)) &* 0x100000001B3 }
        var z = seed &+ name &* 0x9E3779B97F4A7C15 &+ season &* 0xD1B54A32D192ED03
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
