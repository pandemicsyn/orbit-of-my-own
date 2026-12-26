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
    /// The day the register entered it. Nil for an entry met before the
    /// register kept dates; such an entry stays undated for good.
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

/// The factory lineup the register opened with in beta 26. This edition
/// never changes: a later factory hull, pack design or production series
/// counts toward the full register, its builder's line, every band and
/// every yard, but not toward the founding register. An earned founding
/// entry therefore stays valid in every later catalog.
public enum FoundingEdition {
    public static let models: Set<ShipHullID> = Set([
        "hull.pipit", "hull.cicada", "hull.petrel", "hull.mule", "hull.swift", "hull.tern", "hull.manta",
        "hull.skiff", "hull.caravel", "hull.yoke", "hull.gantry", "hull.sounding", "hull.massif",
        "hull.narwhal", "hull.leviathan",
    ].map(ShipHullID.init(rawValue:)))
}

public extension ShipHullDefinition {
    /// One of the founding edition's models.
    var isFoundingModel: Bool { FoundingEdition.models.contains(id) }
}

/// File-scoped so it cannot collide with another tier ordering.
private extension ShipTier {
    var registerBandOrder: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

public extension GameState {
    func careerRegister(in catalog: GameCatalog) -> CareerRegister {
        let registered = collectedModels(in: catalog)
        let book = captain?.models?.wrappedValue
        let entries = distinctions(registered: registered, dated: book?.honors ?? [:],
                                   carried: earlierHonors(registered: registered, book: book, catalog: catalog),
                                   catalog: catalog)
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

    /// The price a captain would pay for this model today: the dealer price
    /// while it is built, otherwise the cheapest used listing. Nil when a
    /// retired model has no listing anywhere.
    func askingPrice(for model: ShipHullDefinition, in catalog: GameCatalog) -> (price: Int, usedAt: StationID?)? {
        askingPrices(for: [model], in: catalog)[model.id]
    }

    /// `askingPrice` for many models, reading the used lots only once and
    /// only when one of them is out of production. Unlisted models are absent.
    func askingPrices(for models: [ShipHullDefinition], in catalog: GameCatalog) -> [ShipHullID: (price: Int, usedAt: StationID?)] {
        var prices: [ShipHullID: (price: Int, usedAt: StationID?)] = [:]
        let now = currentTime
        let retired = Set(models.filter { !$0.availability(at: now).orderable }.map(\.id))
        if !retired.isEmpty {
            for port in catalog.stations.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
                for lot in usedShips(at: port, catalog: catalog) where retired.contains(lot.ship.hull) {
                    if let best = prices[lot.ship.hull], best.price <= lot.price { continue }
                    prices[lot.ship.hull] = (lot.price, lot.station)
                }
            }
        }
        for model in models where !retired.contains(model.id) { prices[model.id] = (purchasePrice(for: model), nil) }
        return prices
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

    /// Times the collection is known to have grown, each with the models
    /// known to be registered by then, oldest first. Owned ships and the
    /// captain's own trade-ins keep their title records; the starter is
    /// registered at the license. The last checkpoint is the newest
    /// acquisition, which is always still owned, so it uses the whole
    /// collection. Ships from before title records fall back to the license.
    func acquisitionCheckpoints(registered: Set<ShipHullID>, catalog: GameCatalog) -> [(time: GameTime, models: Set<ShipHullID>)] {
        guard let captain else { return [] }
        var base: Set<ShipHullID> = []
        if let start = catalog.starts[captain.license.origin]?.hull, registered.contains(start) { base.insert(start) }
        let lots = (shipExchange?.tradeIns.values).map { Array($0.joined()) } ?? []
        var events: [(time: GameTime, hull: ShipHullID)] = []
        for ship in Array(player.ownedShips.values) + lots where registered.contains(ship.hull) {
            for transfer in ship.record.transfers where transfer.kind != .traded {
                events.append((transfer.at, ship.hull))
            }
        }
        let newest = max(captain.issued, player.ownedShips.values.compactMap { $0.record.transfers.map(\.at).max() }.max() ?? captain.issued)
        let times = Set(events.map(\.time).filter { $0 < newest } + [captain.issued]).sorted()
        var checkpoints = times.map { time in
            (time: time, models: base.union(events.filter { $0.time <= time }.map(\.hull)))
        }
        checkpoints.append((newest, registered))
        return checkpoints
    }

    /// Entries without a date: those stored as carried, plus any the
    /// collection met at a checkpoint, judged by the models in service then.
    /// This keeps an entry from a career older than the register when a
    /// later model raises its goal, without inventing an entry date. An
    /// entry met only between two recorded checkpoints, by a ship whose
    /// title record has rolled off, cannot be recovered.
    func earlierHonors(registered: Set<ShipHullID>, book: ModelBook?, catalog: GameCatalog) -> Set<String> {
        var carried = Set(book?.carried ?? [])
        let checkpoints = acquisitionCheckpoints(registered: registered, catalog: catalog)
        for checkpoint in checkpoints where checkpoint.time < currentTime {
            for entry in distinctions(registered: checkpoint.models, dated: [:], carried: [], catalog: catalog, at: checkpoint.time)
            where entry.met && book?.honors?[entry.key.rawValue] == nil {
                carried.insert(entry.key.rawValue)
            }
        }
        // A trade-up always leaves an entry since beta 26. Without either
        // kind of entry, that purchase predates the register. Later factory
        // models have no launch date, so exclude them when reconstructing
        // those builder lines. Keep dated pack launches at each checkpoint.
        guard book?.honors == nil, book?.carried == nil else { return carried }
        let start = startingTier(in: catalog)
        let models = registered.compactMap { catalog.hulls[$0] }
        func laterFactoryModel(_ hull: ShipHullDefinition) -> Bool {
            !hull.isFoundingModel && hull.firstSale == nil
        }
        guard models.contains(where: { $0.tier.registerBandOrder > start.registerBandOrder }),
              !models.contains(where: laterFactoryModel),
              catalog.hulls.values.contains(where: laterFactoryModel) else { return carried }
        var earlier = catalog
        earlier.hulls = catalog.hulls.filter { !laterFactoryModel($0.value) }
        for checkpoint in checkpoints where checkpoint.time <= currentTime {
            for entry in distinctions(registered: checkpoint.models, dated: [:], carried: [],
                                      catalog: earlier, at: checkpoint.time)
            where entry.family == .builder && entry.met {
                carried.insert(entry.key.rawValue)
            }
        }
        return carried
    }

    func distinctions(registered: Set<ShipHullID>, dated: [String: GameTime], carried: Set<String>,
                      catalog: GameCatalog, at time: GameTime? = nil) -> [CareerDistinction] {
        let service = catalog.hullsByPrice.filter { $0.availability(at: time ?? currentTime) != .announced }
        let owned = service.filter { registered.contains($0.id) }
        let missing = service.filter { !registered.contains($0.id) }
        func kept(_ key: CareerDistinctionKey) -> Bool { dated[key.rawValue] != nil || carried.contains(key.rawValue) }
        func entry(_ key: CareerDistinctionKey, _ family: CareerDistinction.Family, _ title: String,
                   _ requirement: String, unit: String, count: Int, goal: Int,
                   advancing: [ShipHullDefinition]) -> CareerDistinction {
            CareerDistinction(
                key: key, family: family, title: title, requirement: requirement, unit: unit,
                count: count, goal: goal, earnedAt: dated[key.rawValue],
                isEarned: kept(key) || (goal > 0 && count >= goal), advancing: advancing.map(\.id)
            )
        }
        var entries: [CareerDistinction] = []

        let start = startingTier(in: catalog)
        let larger = service.filter { $0.tier.registerBandOrder > start.registerBandOrder }
        let stepped = owned.contains { $0.tier.registerBandOrder > start.registerBandOrder }
        if !larger.isEmpty || kept(.firstTradeUp) {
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
            guard line.count > 1 || kept(key) else { continue }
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

        let base = service.filter(\.isFoundingModel)
        if !base.isEmpty || kept(.baseRegister) {
            entries.append(entry(.baseRegister, .collection, "Founding register",
                                 "Register every model of the founding factory lineup.",
                                 unit: "model", count: base.filter { registered.contains($0.id) }.count, goal: base.count,
                                 advancing: base.filter { !registered.contains($0.id) }))
        }

        // Shown once new factory hulls, packs or new series join the founding lineup.
        if service.count > base.count || kept(.fullRegister) {
            entries.append(entry(.fullRegister, .collection, "Full register",
                                 "Register every model in service, including new series and chartered designs.",
                                 unit: "model", count: owned.count, goal: service.count, advancing: missing))
        }
        return entries
    }

    /// Update the book for a registration. Entries already earned before
    /// this purchase but never dated are kept as carried; entries the new
    /// collection meets for the first time are dated today. Call before
    /// inserting the new model into `book.collected`.
    func enteringHonors(_ book: inout ModelBook, adding id: ShipHullID, catalog: GameCatalog) {
        guard captain != nil else { return }
        let before = book.collected
        let earlier = earlierHonors(registered: before, book: book, catalog: catalog)
        var dated = book.honors ?? [:]
        var carried = earlier
        for entry in distinctions(registered: before, dated: dated, carried: earlier, catalog: catalog)
        where entry.met && dated[entry.key.rawValue] == nil {
            carried.insert(entry.key.rawValue)
        }
        book.collected.insert(id)
        for entry in distinctions(registered: book.collected, dated: dated, carried: carried, catalog: catalog)
        where entry.met && dated[entry.key.rawValue] == nil && !carried.contains(entry.key.rawValue) {
            dated[entry.key.rawValue] = currentTime
        }
        book.honors = dated.isEmpty ? nil : dated
        book.carried = carried.isEmpty ? nil : carried.sorted()
    }

    /// Entries need a known key, a date inside the license and a
    /// collection that could ever have met them. Goals only grow, so each
    /// check below holds for every catalog the entry was earned under.
    func validHonors(_ book: ModelBook, issued: GameTime, catalog: GameCatalog) -> Bool {
        let dated = book.honors ?? [:]
        let carried = book.carried ?? []
        if book.honors?.isEmpty == true || book.carried?.isEmpty == true { return false }
        guard Set(carried).count == carried.count, carried == carried.sorted(),
              dated.values.allSatisfy({ $0 >= issued && $0 <= currentTime }),
              carried.allSatisfy({ dated[$0] == nil }) else { return false }
        let models = book.collected.compactMap { catalog.hulls[$0] }
        let start = startingTier(in: catalog)
        // Founding models are never announced, so each one still in the
        // catalog is in service and both registers need it. A catalog
        // without any can still award the full register, not the founding one.
        let base = FoundingEdition.models.filter { catalog.hulls[$0] != nil }
        return (Array(dated.keys) + carried).allSatisfy { raw in
            let key = CareerDistinctionKey(rawValue: raw)
            if let builder = key.builder { return models.filter { $0.builder == builder }.count > 1 }
            switch key {
            case .firstTradeUp: return models.contains { $0.tier.registerBandOrder > start.registerBandOrder }
            case .everyBand: return Set(models.map(\.tier)).count > 1
            case .everyYard: return Set(models.map(\.builder)).count > 1
            case .baseRegister: return !base.isEmpty && base.isSubset(of: book.collected)
            case .fullRegister: return !models.isEmpty && base.isSubset(of: book.collected)
            default: return false
            }
        }
    }
}

private extension CareerDistinction {
    var met: Bool { goal > 0 && count >= goal }
}
