import Foundation

/// One portrait per license. Its appearance never gates a homeworld or career.
public enum CaptainPortrait: String, CaseIterable, Codable, Sendable {
    case m1, m2, m3, m4, m5
    case f1, f2, f3, f4, f5
}

public enum CaptainOrigin: String, CaseIterable, Codable, Sendable {
    case beltRat, courier, dockworker, corporate, offWatch, ownName

    public var workingCapital: Int {
        switch self {
        case .offWatch, .ownName: 400
        default: 0
        }
    }
}

/// A draft lives in the license office. The command handler validates it again
/// before writing the normalized identity and granting the starting allowance.
public struct CaptainLicense: Codable, Equatable, Sendable {
    public var name: String
    public var callsign: String
    public var portrait: CaptainPortrait
    public var home: StationID
    public var origin: CaptainOrigin

    public init(name: String, callsign: String, portrait: CaptainPortrait, home: StationID, origin: CaptainOrigin) {
        self.name = name
        self.callsign = callsign
        self.portrait = portrait
        self.home = home
        self.origin = origin
    }

    public func validated(in registry: MerchantRegistry) throws -> Self {
        var copy = self
        copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.callsign = callsign.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard (1...26).contains(copy.name.count), copy.name.utf8.count <= 140,
              copy.name.contains(where: \.isLetter),
              copy.name.unicodeScalars.allSatisfy({
                  CharacterSet.letters.contains($0) || CharacterSet.nonBaseCharacters.contains($0) ||
                  " '-’.".unicodeScalars.contains($0)
              }) else {
            throw CommandRejection(.invalidState, "Use 1–26 letters, spaces, apostrophes, periods or hyphens for your name.")
        }
        guard (1...12).contains(copy.callsign.count), copy.callsign.utf8.count <= 60,
              copy.callsign.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
              copy.callsign.contains(where: { $0.isLetter || $0.isNumber }) else {
            throw CommandRejection(.invalidState, "Use 1–12 letters, numbers or hyphens for your callsign.")
        }
        guard registry.homes.contains(home), origin != .offWatch || home == registry.earth else {
            throw CommandRejection(.invalidState, "Off Watch begins on Earth. Select a valid homeworld.")
        }
        return copy
    }
}

/// Each component is applied to the original base pay. The resulting
/// premium and its reasons stay on the contract through settlement.
public enum FreightPremium: String, Codable, Sendable, CaseIterable {
    case minersRate, courierRate, regular

    public var percent: Int {
        switch self {
        case .minersRate: 10
        case .courierRate: 15
        case .regular: 5
        }
    }
}

/// Compact lifetime totals are independent of the rotating voyage ledger.
/// At most one entry per authored lane, including repeated event editions.
struct CompletedWork: Codable, Equatable, Sendable {
    let route: FreightRoute
    var count = 0
    var repaired = false
}

public struct CaptainEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: CaptainMoment
    public let at: GameTime
    /// The authored alternative chosen on arrival. Absent for the original.
    public fileprivate(set) var variant: String?
    /// The Wire edition count on arrival. Absent before the first edition.
    public fileprivate(set) var season: Int?

    init(id: CaptainMoment, at: GameTime, variant: String? = nil, season: Int? = nil) {
        self.id = id
        self.at = at
        self.variant = variant
        self.season = season
    }
}

public struct CaptainRecord: Codable, Equatable, Sendable {
    var plates: [FactoryPlate]?
    var models: SnapshotValue<ModelBook>?
    public let license: CaptainLicense
    public let issued: GameTime
    public let openingBalance: Int
    public private(set) var visits: [StationID: GameTime] = [:]
    private(set) var work: [FreightLaneID: CompletedWork] = [:]
    public var deliveries: [StationID: Int] {
        work.values.reduce(into: [:]) { totals, job in
            totals[job.route.destination] = Int(clamping: Int128(totals[job.route.destination, default: 0]) + Int128(job.count))
        }
    }
    public private(set) var log: [CaptainEntry] = []
    public private(set) var readCount = 0
    /// Built-in personal letters live in the campaign history. See `PersonalMailReceipt`.
    var personalMail: PersonalMailReceipt?
    // Absent in careers from before personal letters until their restore.
    private var savedMemory: CareerMemory?
    public internal(set) var memory: CareerMemory {
        get { savedMemory ?? CareerMemory() }
        set { savedMemory = newValue }
    }
    var hasMemory: Bool { savedMemory != nil }
    public var lifetimeJobs: Int {
        Int(clamping: work.values.reduce(Int128(0)) { $0 + Int128($1.count) })
    }

    public var hasMail: Bool { log.count > readCount || unreadPersonalLetters > 0 }
    public func received(_ moment: CaptainMoment) -> Bool { log.contains { $0.id == moment } }
    public func jobs(at port: StationID) -> Int { deliveries[port, default: 0] }

    public func completed(_ id: CaptainCommission) -> Int {
        Int(clamping: work.values.filter { $0.route.commission == id }.reduce(Int128(0)) { $0 + Int128($1.count) })
    }

    public func available(_ id: CaptainCommission, in registry: MerchantRegistry) -> Bool {
        registry.commission(id)?.available(to: self) == true
    }

    init(license: CaptainLicense, at time: GameTime, balance: Int, port: StationID, registry: MerchantRegistry) {
        self.license = license
        issued = time
        openingBalance = balance
        visits[port] = time
        savedMemory = CareerMemory(calls: [port: 0])
        add(.licensed, at: time)
        awardMilestones(at: time, registry: registry)
    }

    private mutating func add(_ id: CaptainMoment, at time: GameTime, variant: String? = nil) {
        guard !received(id) else { return }
        let season = memory.seasons
        log.append(CaptainEntry(id: id, at: time, variant: variant, season: season > 0 ? season : nil))
    }

    mutating func awardMilestones(at time: GameTime, registry: MerchantRegistry) {
        for beat in registry.milestones where !received(beat.id) && beat.condition.met(by: self, in: registry) {
            add(beat.id, at: time, variant: beat.variants.first { $0.condition.met(by: self, in: registry) }?.id)
        }
    }

    /// Whether more Wire editions alone could still deliver a letter. An
    /// offline jump may skip repeated cycles only when none can.
    func awaitsEditions(in registry: MerchantRegistry) -> Bool {
        var later = self
        later.memory.seasons = Int.max / 2
        return registry.milestones.contains { !received($0.id) && $0.condition.met(by: later, in: registry) }
    }

    /// Careers from before letters start their memory at the upgrade. Older
    /// entries count from the current edition, so a reply waits as it would.
    mutating func adopt(_ facts: CareerMemory) {
        savedMemory = facts
        guard facts.seasons > 0 else { return }
        for index in log.indices where log[index].season == nil { log[index].season = facts.seasons }
    }

    mutating func noteEdition(_ edition: Int, story: WorldEvent?, at time: GameTime, registry: MerchantRegistry) {
        var facts = memory
        facts.seasons = max(facts.seasons, edition)
        if let story, story.announcedAt >= issued { facts.remember(story) }
        memory = facts
        awardMilestones(at: time, registry: registry)
    }

    mutating func noteShip(_ hull: ShipHullDefinition, at time: GameTime, registry: MerchantRegistry) {
        memory.remember(hull)
        awardMilestones(at: time, registry: registry)
    }

    mutating func visit(_ station: StationID, at time: GameTime, registry: MerchantRegistry) {
        if visits[station] == nil { visits[station] = time }
        memory.calls[station] = memory.seasons
        if station == license.home { add(.homecoming, at: time) }
        awardMilestones(at: time, registry: registry)
    }

    mutating func delivered(_ order: FreightOffer, at time: GameTime, repaired: Bool, registry: MerchantRegistry) throws {
        if let commission = order.commission, !available(commission, in: registry) {
            throw CommandRejection(.offerUnavailable, "This commission has already been settled.")
        }
        let route = FreightRoute(order)
        var job = work[order.lane.id] ?? CompletedWork(route: route)
        guard job.route == route else {
            throw CommandRejection(.invalidState, "The freight ID has been reused for another customer or port.")
        }
        job.count = try checkedCredits(Int128(job.count) + 1)
        job.repaired = job.repaired || repaired
        work[order.lane.id] = job
        awardMilestones(at: time, registry: registry)
    }

    mutating func markRead() {
        readCount = log.count
        markPersonalMailRead()
    }

    mutating func post(at time: GameTime, registry: MerchantRegistry) throws {
        guard received(registry.postcardPrompt), !received(.postcard) else {
            throw CommandRejection(.invalidState, "The postcard needs a first visit to Venus and can only be sent once.")
        }
        add(.postcard, at: time)
        awardMilestones(at: time, registry: registry)
    }
}

extension GameState {
    public func needsLicense(in catalog: GameCatalog) -> Bool { catalog.registry != nil && captain == nil }

    mutating func sign(_ draft: CaptainLicense, in catalog: GameCatalog) throws -> CommandReceipt {
        guard let registry = catalog.registry, captain == nil, !isTravelling,
              let port = player.currentStation, port == registry.ceres,
              ledger.voyages.isEmpty, ledger.tickets.isEmpty else {
            throw CommandRejection(.invalidState, "A license can only be issued at the start of a career.")
        }
        let license = try draft.validated(in: registry)
        guard let starter = startingShip(for: license.origin, in: catalog),
              starter.id == catalog.firstRegistration, player.ownedShips.count == 1 else {
            throw CommandRejection(.invalidState, "The starting ship is unavailable. Check the license desk.")
        }
        player.ownedShips[starter.id] = starter
        player.credits = try checkedCredits(Int128(player.credits) + Int128(license.origin.workingCapital))
        captain = CaptainRecord(license: license, at: currentTime, balance: player.credits, port: port, registry: registry)
        recordPurchase(starter.hull, catalog: catalog)
        board = .posted(for: self, catalog: catalog)
        return .licenseSigned
    }

    /// Quote the benefit once, at posting. The locked lane price flows through
    /// the planner, manifest, receipt and accounting like any other contract.
    /// An earned mail rate counts only on boards posted after it was earned,
    /// and one contract never carries both the miners' and courier rates.
    func premiums(for lane: FreightLane, registry: MerchantRegistry, postedAt: GameTime? = nil) -> [FreightPremium] {
        guard let captain else { return [] }
        var premiums: [FreightPremium] = []
        if lane.commodity == registry.mail, captain.holds(.mailRate, at: postedAt ?? currentTime) {
            premiums.append(.courierRate)
        } else if captain.license.origin == .beltRat, lane.origin == registry.ceres {
            premiums.append(.minersRate)
        }
        if captain.jobs(at: lane.destination) >= 2 { premiums.append(.regular) }
        return premiums
    }

    public var fittingPrice: Int {
        let base = UtilityFitting.price
        return captain?.holds(.partsRate) == true ? base * 4 / 5 : base
    }

    public func purchasePrice(for model: ShipHullDefinition) -> Int {
        guard model.builder == .meridian, captain?.holds(.hullRate) == true else { return model.price }
        return model.price - model.price / 20
    }
}

extension GameState {
    /// Only signed careers are checkpointed by the app. Keep anonymous
    /// simulation fixtures separate, even on an immediate relaunch.
    package func checkCaptain(catalog: GameCatalog) throws {
        let invalid = CommandRejection(.invalidState, "The merchant license and its account history disagree.")
        guard validPlates(in: catalog) else { throw invalid }
        guard let registry = catalog.registry else {
            if captain != nil { throw invalid }
            return
        }
        guard let captain, try captain.license.validated(in: registry) == captain.license,
              captain.validCollection(in: self, catalog: catalog),
              captain.memory.valid(for: captain, at: currentTime),
              captain.issued >= .zero, captain.issued <= currentTime,
              captain.log.first.map({ $0.id == .licensed && $0.at == captain.issued && $0.variant == nil }) == true,
              Set(captain.log.map(\.id)).count == captain.log.count,
              zip(captain.log, captain.log.dropFirst()).allSatisfy({ $0.at <= $1.at && ($0.season ?? 0) <= ($1.season ?? 0) }),
              captain.log.allSatisfy({ $0.at >= captain.issued && $0.at <= currentTime }),
              (0...captain.log.count).contains(captain.readCount),
              !captain.received(.postcard) || captain.received(registry.postcardPrompt),
              !captain.received(.homecoming) || captain.visits[captain.license.home] != nil,
              captain.log.allSatisfy({ [.licensed, .homecoming, .postcard].contains($0.id) || registry.milestone($0.id) != nil }),
              registry.milestones.allSatisfy({ captain.received($0.id) == $0.condition.met(by: captain, in: registry) }),
              registry.commissions.allSatisfy({ job in
                  let count = captain.completed(job.id)
                  return count <= job.limit && (count == 0 || captain.received(job.unlockedBy))
              }),
              captain.visits[registry.ceres] == captain.issued,
              captain.visits.allSatisfy({ port, time in
                  catalog.stations[port] != nil && time >= captain.issued && time <= currentTime
              }),
              captain.work.allSatisfy({ lane, job in
                  job.count > 0 && captain.visits[job.route.destination] != nil &&
                      job.route.isValid(lane, in: catalog, repaired: job.repaired)
              }),
              captain.work.values.reduce(Int128(0), { $0 + Int128($1.count) }) == Int128(ledger.completedJobs),
              ledger.additionalJobs >= 0, ledger.additionalJobs <= ledger.completedJobs,
              ledger.paidTrips >= ledger.serviceTrips, ledger.serviceTrips >= ledger.jobFlights,
              ledger.passengerFlights >= 0, ledger.passengersCarried >= ledger.passengerFlights,
              ledger.combinedFlights >= 0, ledger.combinedFlights <= min(ledger.jobFlights, ledger.passengerFlights),
              ledger.passengerIncome >= 0, ledger.passengerIncome <= ledger.cash.deliveries,
              Int128(captain.openingBalance) + Int128(ledger.cash.change) == Int128(player.credits)
        else { throw invalid }
    }
}
