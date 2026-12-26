import Foundation

/// A stable name for one entry in the merchant register. The raw value is
/// stored in the captain's model book, so keep existing keys unchanged.
/// Builder lines embed the builder's wire name, which is already stable.
public struct CareerDistinctionKey: RawRepresentable, Codable, Hashable, Comparable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let firstTradeUp = Self(rawValue: "tradeUp")
    public static let everyBand = Self(rawValue: "bands")
    public static let everyYard = Self(rawValue: "yards")
    public static let baseRegister = Self(rawValue: "register.base")
    public static let fullRegister = Self(rawValue: "register.all")
    private static let linePrefix = "line."

    public static func builderLine(_ builder: Shipbuilder) -> Self { Self(rawValue: linePrefix + builder.rawValue) }

    /// The builder of a line distinction, or nil for every other entry.
    public var builder: Shipbuilder? {
        guard rawValue.hasPrefix(Self.linePrefix), rawValue.count > Self.linePrefix.count else { return nil }
        return Shipbuilder(rawValue: String(rawValue.dropFirst(Self.linePrefix.count)))
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One earned or open entry in the register. Counts are distinct models,
/// so a trade, a buyback or a second hull of the same model adds nothing.
/// The goal follows the current catalog. A recorded entry stays earned
/// when a later model raises the goal.
public struct CareerDistinction: Identifiable, Equatable, Sendable {
    public enum Family: String, Sendable { case progression, builder, collection }

    public let key: CareerDistinctionKey
    public let family: Family
    public let title: String
    /// How to earn it, in one sentence. Suitable for a tooltip.
    public let requirement: String
    /// Units of `count` and `goal`: "model", "band" or "builder".
    public let unit: String
    public let count: Int
    public let goal: Int
    /// The day the register entered it. Nil if it is met but was satisfied
    /// before this register existed and no purchase has recorded it since.
    public let earnedAt: GameTime?
    public let isEarned: Bool
    /// Models in service that would add to `count`, cheapest list first.
    public let advancing: [ShipHullID]

    public var id: CareerDistinctionKey { key }
    public var builder: Shipbuilder? { key.builder }
    public var remaining: Int { max(0, goal - count) }
    public var progress: Double { goal > 0 ? min(1, Double(count) / Double(goal)) : 0 }
    /// Earned, then outgrown by models added later. The entry is kept.
    public var outgrown: Bool { isEarned && count < goal }
    public var progressText: String {
        "\(count.formatted()) / \(goal.formatted()) \(goal == 1 ? unit : unit + "s")"
    }

    /// The compact form other screens (for example the captain's log) can
    /// list or link without rebuilding the register.
    public var summary: Summary {
        Summary(key: key, title: title, requirement: requirement, count: count, goal: goal,
                isEarned: isEarned, earnedAt: earnedAt, progressText: progressText)
    }

    public struct Summary: Equatable, Hashable, Sendable, Identifiable {
        public let key: CareerDistinctionKey
        public let title: String
        public let requirement: String
        public let count: Int
        public let goal: Int
        public let isEarned: Bool
        public let earnedAt: GameTime?
        public let progressText: String
        public var id: CareerDistinctionKey { key }
    }
}

/// Lifetime figures with precise scope. None of them is a profit figure:
/// ship purchases are spending and hulls keep a trade-in value.
public struct CareerLifetime: Equatable, Sendable {
    public let licensed: GameTime
    public let openingBalance: Int
    public let wallet: Int
    /// Wallet now minus the balance written on the license.
    public var cashSinceLicense: Int { Int(clamping: Int128(wallet) - Int128(openingBalance)) }
    public let paidTrips: Int
    public let jobsDelivered: Int
    public let passengerFlights: Int
    public let passengersCarried: Int
    public let portsVisited: Int
    /// Freight pay, passenger fares and market sales before any cost.
    public let grossTakings: Int
    public let spentOnShips: Int
    public let tradeInCredit: Int
}

/// The captain's collection, distinctions and lifetime record, rebuilt
/// from the save on demand. Reading it never changes the game.
public struct CareerRegister: Equatable, Sendable {
    public let distinctions: [CareerDistinction]
    public let registered: Set<ShipHullID>
    /// Models released for sale, used or new, in catalog price order.
    public let inService: [ShipHullID]
    public let lifetime: CareerLifetime?

    public var earned: [CareerDistinction] { distinctions.filter(\.isEarned) }
    public var open: [CareerDistinction] { distinctions.filter { !$0.isEarned } }
    public var registeredInService: Int { inService.filter(registered.contains).count }
    public var summaries: [CareerDistinction.Summary] { distinctions.map(\.summary) }

    public func distinction(_ key: CareerDistinctionKey) -> CareerDistinction? {
        distinctions.first { $0.key == key }
    }

    /// Open entries a purchase of this model would advance.
    public func advanced(by model: ShipHullID) -> [CareerDistinction] {
        open.filter { $0.advancing.contains(model) }
    }

    /// Open entries ranked by the price of their cheapest next model. Equal
    /// prices keep the register's order, so a trade up leads a tie.
    public func upcoming(limit: Int = .max, price: (ShipHullID) -> Int) -> [NextEntry] {
        let ranked = open.enumerated().compactMap { index, entry -> (NextEntry, Int, Int)? in
            guard let model = entry.advancing.min(by: { (price($0), $0.rawValue) < (price($1), $1.rawValue) }) else { return nil }
            return (NextEntry(distinction: entry, model: model), price(model), index)
        }
        return ranked.sorted { ($0.1, $0.2) < ($1.1, $1.2) }.prefix(max(0, limit)).map(\.0)
    }

    /// The cheapest distinct models that would advance an open entry, each
    /// with every open entry it advances, in register order.
    public func nextModels(limit: Int = .max, price: (ShipHullID) -> Int) -> [NextModel] {
        var models: [ShipHullID] = []
        for entry in upcoming(price: price) where models.count < max(0, limit) && !models.contains(entry.model) {
            models.append(entry.model)
        }
        return models.map { NextModel(model: $0, advances: advanced(by: $0)) }
    }

    public struct NextModel: Equatable, Sendable {
        public let model: ShipHullID
        public let advances: [CareerDistinction]
    }

    public struct NextEntry: Equatable, Sendable {
        public let distinction: CareerDistinction
        /// The cheapest model, by the price function given, that advances it.
        public let model: ShipHullID
    }
}

public extension ShipHullDefinition {
    /// A model from the original factory lists, not a pack design or a
    /// later production series.
    var isBaseModel: Bool { introduction == nil && !isSuccessor }
}

private extension ShipTier {
    var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

public extension GameState {
    func careerRegister(in catalog: GameCatalog) -> CareerRegister {
        let registered = collectedModels(in: catalog)
        let book = captain?.models?.wrappedValue
        let entries = distinctions(registered: registered, recorded: book?.honors ?? [:], catalog: catalog)
        let service = catalog.hullsByPrice.filter { $0.availability(at: currentTime) != .announced }.map(\.id)
        let lifetime = captain.map { captain in
            let cash = ledger.cash
            return CareerLifetime(
                licensed: captain.issued, openingBalance: captain.openingBalance, wallet: player.credits,
                paidTrips: ledger.paidTrips, jobsDelivered: ledger.completedJobs,
                passengerFlights: ledger.passengerFlights, passengersCarried: ledger.passengersCarried,
                portsVisited: captain.visits.count,
                grossTakings: Int(clamping: Int128(cash.deliveries) + Int128(cash.spotSales)),
                spentOnShips: cash.shipsBought, tradeInCredit: cash.tradeIns
            )
        }
        return CareerRegister(distinctions: entries, registered: registered, inService: service, lifetime: lifetime)
    }
}

extension GameState {
    /// The starting band comes from the license, so a Cicada captain and a
    /// Pipit captain both need a larger class to trade up.
    func startingTier(in catalog: GameCatalog) -> ShipTier {
        guard let origin = captain?.license.origin, let hull = catalog.starts[origin]?.hull,
              let model = catalog.hulls[hull] else { return .starter }
        return model.tier
    }

    func distinctions(registered: Set<ShipHullID>, recorded: [String: GameTime],
                      catalog: GameCatalog) -> [CareerDistinction] {
        let service = catalog.hullsByPrice.filter { $0.availability(at: currentTime) != .announced }
        let owned = service.filter { registered.contains($0.id) }
        let missing = service.filter { !registered.contains($0.id) }
        func entry(_ key: CareerDistinctionKey, _ family: CareerDistinction.Family, _ title: String,
                   _ requirement: String, unit: String, count: Int, goal: Int,
                   advancing: [ShipHullDefinition]) -> CareerDistinction {
            let earnedAt = recorded[key.rawValue]
            return CareerDistinction(
                key: key, family: family, title: title, requirement: requirement, unit: unit,
                count: count, goal: goal, earnedAt: earnedAt,
                isEarned: earnedAt != nil || (goal > 0 && count >= goal), advancing: advancing.map(\.id)
            )
        }
        var entries: [CareerDistinction] = []

        let start = startingTier(in: catalog)
        let larger = service.filter { $0.tier.rank > start.rank }
        let stepped = owned.contains { $0.tier.rank > start.rank }
        if !larger.isEmpty || recorded[CareerDistinctionKey.firstTradeUp.rawValue] != nil {
            entries.append(entry(.firstTradeUp, .progression, "First trade up",
                                 "Register a model above the \(start.rawValue) band you started in.",
                                 unit: "model", count: stepped ? 1 : 0, goal: 1,
                                 advancing: stepped ? [] : larger.filter { !registered.contains($0.id) }))
        }

        let bands = ShipTier.allCases.filter { tier in service.contains { $0.tier == tier } }
        let covered = Set(owned.map(\.tier))
        entries.append(entry(.everyBand, .progression, "Every purchase band",
                             "Register one model in each band: " + bands.map(\.rawValue).joined(separator: ", ") + ".",
                             unit: "band", count: bands.filter(covered.contains).count, goal: bands.count,
                             advancing: missing.filter { !covered.contains($0.tier) }))

        let factories = Shipbuilder.factoryBuilders.filter { builder in service.contains { $0.builder == builder } }
        let charters = Set(service.map(\.builder)).subtracting(factories).sorted { $0.rawValue < $1.rawValue }
        let builders = factories + charters
        for builder in builders {
            let line = service.filter { $0.builder == builder }
            let key = CareerDistinctionKey.builderLine(builder)
            // A one-model line is already counted by Every yard.
            guard line.count > 1 || recorded[key.rawValue] != nil else { continue }
            let have = line.filter { registered.contains($0.id) }
            entries.append(entry(key, .builder, "\(builder.rawValue) line",
                                 "Register every \(builder.rawValue) model in service.",
                                 unit: "model", count: have.count, goal: line.count,
                                 advancing: line.filter { !registered.contains($0.id) }))
        }

        let yards = Set(owned.map(\.builder))
        entries.append(entry(.everyYard, .collection, "Every yard",
                             "Register at least one model from each of the \(builders.count.formatted()) shipbuilders.",
                             unit: "builder", count: builders.filter(yards.contains).count, goal: builders.count,
                             advancing: missing.filter { !yards.contains($0.builder) }))

        let base = service.filter(\.isBaseModel)
        entries.append(entry(.baseRegister, .collection, "Founding register",
                             "Register every model from the original factory lists.",
                             unit: "model", count: base.filter { registered.contains($0.id) }.count, goal: base.count,
                             advancing: base.filter { !registered.contains($0.id) }))

        // Shown once packs or new series add models beyond the founding lists.
        if service.count > base.count || recorded[CareerDistinctionKey.fullRegister.rawValue] != nil {
            entries.append(entry(.fullRegister, .collection, "Full register",
                                 "Register every model in service, including new series and chartered designs.",
                                 unit: "model", count: owned.count, goal: service.count, advancing: missing))
        }
        return entries
    }

    /// Enter every distinction the current collection meets. Called with
    /// each registration, so a later model can raise a goal without taking
    /// an entry away. Returns nil when nothing is recorded yet.
    func recordedHonors(for registered: Set<ShipHullID>, previous: [String: GameTime]?,
                        catalog: GameCatalog) -> [String: GameTime]? {
        guard captain != nil else { return previous }
        var honors = previous ?? [:]
        for entry in distinctions(registered: registered, recorded: honors, catalog: catalog)
        where entry.goal > 0 && entry.count >= entry.goal && honors[entry.key.rawValue] == nil {
            honors[entry.key.rawValue] = currentTime
        }
        return honors.isEmpty ? nil : honors
    }
}

extension ModelBook {
    /// Entries need a known key, a builder present in the catalog and a
    /// date inside the license. Never empty when present.
    func validHonors(issued: GameTime, now: GameTime, catalog: GameCatalog) -> Bool {
        guard let honors else { return true }
        let fixed: Set<CareerDistinctionKey> = [.firstTradeUp, .everyBand, .everyYard, .baseRegister, .fullRegister]
        let builders = Set(catalog.hulls.values.map(\.builder))
        return !honors.isEmpty && honors.allSatisfy { raw, time in
            let key = CareerDistinctionKey(rawValue: raw)
            let known = fixed.contains(key) || key.builder.map(builders.contains) == true
            return known && time >= issued && time <= now
        }
    }
}
