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
/// freeze the result, so a signed or planned job keeps them. Commissions,
/// Wire calls, works and plant contracts keep their authored terms.
public struct FreightDemandRules: Codable, Equatable, Sendable {
    /// Lower base pay by this percent for each recent shipment to a buyer.
    public var supplyPercent: Int
    /// Count at most this many recent shipments per buyer.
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

    public init(supplyPercent: Int, supplyLimit: Int, supplyRecoveryDays: Int,
                routePercent: Int, routeLimit: Int, routeRecoveryDays: Int, specialistShare: Int,
                seasonDays: Int, rivalPermille: Int, rivalPercent: Int, shortagePermille: Int,
                shortagePercent: Int, lowestPercent: Int, highestPercent: Int) {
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

    /// Any posted adjustment must stay inside these limits, whatever the
    /// tuning, so a balance change never invalidates a saved agreement.
    public static let adjustmentBounds = -80...100
    /// Recent work above the counted limit is kept, up to this many
    /// thousandths, so a flooded buyer or route takes longer to recover.
    static let recordLimit = 12_000

    public func validate() throws {
        let invalid = CommandRejection(.invalidState, "Check the freight demand rules.")
        guard (0...20).contains(supplyPercent), (0...10).contains(supplyLimit), (1...3_650).contains(supplyRecoveryDays),
              (0...20).contains(routePercent), (0...10).contains(routeLimit), (1...3_650).contains(routeRecoveryDays),
              (0...100).contains(specialistShare), (30...3_650).contains(seasonDays),
              (0...1_000).contains(rivalPermille), (0...1_000).contains(shortagePermille),
              rivalPermille + shortagePermille <= 1_000, (-60...0).contains(rivalPercent),
              (0...60).contains(shortagePercent),
              Self.adjustmentBounds.contains(lowestPercent), Self.adjustmentBounds.contains(highestPercent),
              lowestPercent <= 0, highestPercent >= 0 else { throw invalid }
    }

    func share(_ percent: Int, specialist: Bool) -> Int {
        specialist ? percent * specialistShare / 100 : percent
    }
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
        let percent: Int, supplyMilli: Int, supplyPercent: Int, routeMilli: Int, routePercent: Int
        let season: Season?, seasonPercent: Int, seasonEnds: GameTime?, recoveredBy: GameTime?

        init(percent: Int, supplyMilli: Int, supplyPercent: Int, routeMilli: Int, routePercent: Int,
             season: Season?, seasonPercent: Int, seasonEnds: GameTime?, recoveredBy: GameTime?) {
            self.percent = percent
            self.supplyMilli = supplyMilli
            self.supplyPercent = supplyPercent
            self.routeMilli = routeMilli
            self.routePercent = routePercent
            self.season = season
            self.seasonPercent = seasonPercent
            self.seasonEnds = seasonEnds
            self.recoveredBy = recoveredBy
        }
    }

    private let terms: Terms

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
    /// When this buyer and route would post at full rate again, absent
    /// further deliveries and before any seasonal change.
    public var recoveredBy: GameTime? { terms.recoveredBy }

    init(percent: Int, supplyMilli: Int, supplyPercent: Int, routeMilli: Int, routePercent: Int,
         season: Season?, seasonPercent: Int, seasonEnds: GameTime?, recoveredBy: GameTime?) {
        terms = Terms(percent: percent, supplyMilli: supplyMilli, supplyPercent: supplyPercent,
                      routeMilli: routeMilli, routePercent: routePercent, season: season,
                      seasonPercent: seasonPercent, seasonEnds: seasonEnds, recoveredBy: recoveredBy)
    }

    private enum CodingKeys: String, CodingKey {
        case percent, supplyMilli, supplyPercent, routeMilli, routePercent, season, seasonPercent, seasonEnds, recoveredBy
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(percent: try c.decode(Int.self, forKey: .percent),
                  supplyMilli: try c.decode(Int.self, forKey: .supplyMilli),
                  supplyPercent: try c.decode(Int.self, forKey: .supplyPercent),
                  routeMilli: try c.decode(Int.self, forKey: .routeMilli),
                  routePercent: try c.decode(Int.self, forKey: .routePercent),
                  season: try c.decodeIfPresent(Season.self, forKey: .season),
                  seasonPercent: try c.decode(Int.self, forKey: .seasonPercent),
                  seasonEnds: try c.decodeIfPresent(GameTime.self, forKey: .seasonEnds),
                  recoveredBy: try c.decodeIfPresent(GameTime.self, forKey: .recoveredBy))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(percent, forKey: .percent)
        try c.encode(supplyMilli, forKey: .supplyMilli)
        try c.encode(supplyPercent, forKey: .supplyPercent)
        try c.encode(routeMilli, forKey: .routeMilli)
        try c.encode(routePercent, forKey: .routePercent)
        try c.encodeIfPresent(season, forKey: .season)
        try c.encode(seasonPercent, forKey: .seasonPercent)
        try c.encodeIfPresent(seasonEnds, forKey: .seasonEnds)
        try c.encodeIfPresent(recoveredBy, forKey: .recoveredBy)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.terms === rhs.terms || (
            lhs.percent == rhs.percent && lhs.supplyMilli == rhs.supplyMilli &&
            lhs.supplyPercent == rhs.supplyPercent && lhs.routeMilli == rhs.routeMilli &&
            lhs.routePercent == rhs.routePercent && lhs.season == rhs.season &&
            lhs.seasonPercent == rhs.seasonPercent && lhs.seasonEnds == rhs.seasonEnds &&
            lhs.recoveredBy == rhs.recoveredBy)
    }

    public var recentShipments: Int { (supplyMilli + 999) / 1_000 }
    public var recentRuns: Int { (routeMilli + 999) / 1_000 }

    var isWellFormed: Bool {
        let parts = Int128(supplyPercent) + Int128(routePercent) + Int128(seasonPercent)
        let pressure = supplyPercent != 0 || routePercent != 0
        return FreightDemandRules.adjustmentBounds.contains(percent) && percent != 0 &&
            supplyPercent <= 0 && routePercent <= 0 &&
            (0...FreightDemandRules.recordLimit).contains(supplyMilli) && (supplyPercent == 0 || supplyMilli > 0) &&
            (0...FreightDemandRules.recordLimit).contains(routeMilli) && (routePercent == 0 || routeMilli > 0) &&
            (season == nil) == (seasonEnds == nil) && (season == nil) == (seasonPercent == 0) &&
            pressure == (recoveredBy != nil) &&
            (season != .rivalCarriers || seasonPercent < 0) && (season != .carrierShortage || seasonPercent > 0) &&
            (Int128(percent) == parts || (parts < Int128(percent) && percent < 0) || (parts > Int128(percent) && percent > 0))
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
                (Int128(recoveryDays) * Int128(CoreLoopCommandHandler.gameDaySeconds))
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

    /// Add one delivery. Entries that have worn off are dropped. Others
    /// keep their original record, so the decay never depends on when
    /// unrelated deliveries happened.
    mutating func record(buyer: String, route: String, at time: GameTime, rules: FreightDemandRules) {
        func add(_ key: String, to entries: [Entry], recovery: Int) -> [Entry] {
            var list = entries.filter { $0.outstanding(at: time, recoveryDays: recovery) > 0 }
            let index = list.firstIndex { $0.key == key }
            let before = index.map { list[$0].outstanding(at: time, recoveryDays: recovery) } ?? 0
            let entry = Entry(key: key, milli: min(FreightDemandRules.recordLimit, before + 1_000), asOf: time)
            if let index { list[index] = entry } else { list.append(entry) }
            return list.sorted { $0.key < $1.key }
        }
        buyers = add(buyer, to: buyers, recovery: rules.supplyRecoveryDays)
        routes = add(route, to: routes, recovery: rules.routeRecoveryDays)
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

extension GameCatalog {
    /// Ordinary public customers. Private, Wire, works, settlement and
    /// plant contracts keep their authored terms.
    func takesMarketRate(_ lane: FreightLane) -> Bool {
        freightDemand != nil && isPublicFreight(lane)
    }

    /// A lane the public board posts for an ordinary buyer, whether or not
    /// market rates are switched on.
    func isPublicFreight(_ lane: FreightLane) -> Bool {
        freightLanes.contains { $0.id == lane.id } &&
            construction(for: lane) == nil && projects[lane.origin]?.export.id != lane.id
    }
}

extension GameState {
    /// The posted adjustment for one public lane at this instant, or nil
    /// when the buyer pays the catalog rate.
    public func freightDemand(for lane: FreightLane, catalog: GameCatalog) -> FreightDemand? {
        guard let rules = catalog.freightDemand, let captain, catalog.takesMarketRate(lane) else { return nil }
        let specialist = lane.isSpecialist
        let history = freightHistory ?? FreightHistory()
        let supply = history.buyer(FreightHistory.buyer(lane.destination, lane.commodity), at: currentTime, rules: rules)
        let route = history.route(FreightHistory.route(lane.origin, lane.destination), at: currentTime, rules: rules)
        func pressure(_ milli: Int, limit: Int, percent: Int) -> Int {
            let counted = Int128(min(milli, limit * 1_000))
            return counted == 0 ? 0 : -Int((counted * Int128(rules.share(percent, specialist: specialist)) + 999) / 1_000)
        }
        let supplyPercent = pressure(supply, limit: rules.supplyLimit, percent: rules.supplyPercent)
        let routePercent = pressure(route, limit: rules.routeLimit, percent: rules.routePercent)
        var season = carrierSeason(station: lane.destination, commodity: lane.commodity, since: captain.issued,
                                   at: currentTime, rules: rules, specialist: specialist)
        let seasonPercent = switch season?.kind {
        case .rivalCarriers: rules.rivalPercent
        case .carrierShortage: rules.shortagePercent
        case nil: 0
        }
        if seasonPercent == 0 { season = nil }
        let percent = min(rules.highestPercent, max(rules.lowestPercent, supplyPercent + routePercent + seasonPercent))
        guard percent != 0 else { return nil }
        func clear(_ milli: Int, _ days: Int, counts: Bool) -> Int128 {
            counts ? (Int128(milli) * Int128(days) * Int128(CoreLoopCommandHandler.gameDaySeconds) + 999) / 1_000 : 0
        }
        let wait = max(clear(supply, rules.supplyRecoveryDays, counts: supplyPercent != 0),
                       clear(route, rules.routeRecoveryDays, counts: routePercent != 0))
        let recovered = wait == 0 ? nil : GameTime(elapsedSeconds: Int64(clamping: Int128(currentTime.elapsedSeconds) + wait))
        return FreightDemand(percent: percent, supplyMilli: supplyPercent == 0 ? 0 : supply, supplyPercent: supplyPercent,
                             routeMilli: routePercent == 0 ? 0 : route, routePercent: routePercent,
                             season: season?.kind, seasonPercent: seasonPercent, seasonEnds: season?.ends,
                             recoveredBy: recovered)
    }

    /// Recent public shipments the captain made to this warehouse, in
    /// thousandths of a delivery.
    public func recentSupply(to station: StationID, of commodity: CommodityID, catalog: GameCatalog) -> Int {
        guard let rules = catalog.freightDemand else { return 0 }
        return freightHistory?.buyer(FreightHistory.buyer(station, commodity), at: currentTime, rules: rules) ?? 0
    }

    /// Credit the buyer and the route once, at the paid intercept.
    mutating func recordPublicDelivery(_ offer: FreightOffer, catalog: GameCatalog) {
        guard let rules = catalog.freightDemand, captain != nil, offer.commission == nil, offer.eventID == nil,
              catalog.takesMarketRate(offer.lane) else { return }
        var history = freightHistory ?? FreightHistory()
        history.record(buyer: FreightHistory.buyer(offer.destination, offer.commodity),
                       route: FreightHistory.route(offer.origin, offer.destination), at: currentTime, rules: rules)
        freightHistory = history
    }

    func checkFreightHistory() throws {
        try freightHistory?.check(at: currentTime)
    }

    /// Saved market terms must belong to public work, and any increase
    /// must come from the carrier shortage this world drew for that buyer
    /// at posting. Supply and route pressure only ever lower pay, so they
    /// are bounded by the consistency check alone.
    func checkMarketTerms(_ offer: FreightOffer, catalog: GameCatalog) -> Bool {
        guard let demand = offer.demand else { return true }
        guard offer.commission == nil, offer.eventID == nil, catalog.isPublicFreight(offer.originalLane) else { return false }
        guard let rules = catalog.freightDemand, demand.percent > 0 || demand.season == .carrierShortage else { return true }
        guard demand.percent <= rules.highestPercent, demand.seasonPercent <= rules.highestPercent, let captain,
              let season = carrierSeason(station: offer.destination, commodity: offer.commodity, since: captain.issued,
                                         at: offer.postedAt, rules: rules, specialist: offer.lane.isSpecialist) else { return false }
        return season.kind == .carrierShortage && season.ends == demand.seasonEnds
    }

    private func carrierSeason(station: StationID, commodity: CommodityID, since issued: GameTime, at time: GameTime,
                               rules: FreightDemandRules, specialist: Bool)
        -> (kind: FreightDemand.Season, ends: GameTime)? {
        let length = Int64(rules.seasonDays) * CoreLoopCommandHandler.gameDaySeconds
        guard time > issued else { return nil }
        let index = (time.elapsedSeconds - issued.elapsedSeconds) / length
        // The first season is calm so the opening work keeps its terms.
        guard index > 0 else { return nil }
        let roll = Int(Self.seasonRoll(seed: worldSeed ?? 0, key: FreightHistory.buyer(station, commodity),
                                       season: UInt64(index)) % 1_000)
        let kind: FreightDemand.Season
        if roll < rules.rivalPermille {
            // Rival convoys need the same equipment as the posting.
            guard !specialist else { return nil }
            kind = .rivalCarriers
        } else if roll < rules.rivalPermille + rules.shortagePermille {
            kind = .carrierShortage
        } else { return nil }
        guard let end = Int64(exactly: Int128(issued.elapsedSeconds) + Int128(length) * Int128(index + 1)) else { return nil }
        return (kind, GameTime(elapsedSeconds: end))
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
