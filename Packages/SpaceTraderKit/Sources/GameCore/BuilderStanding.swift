import Foundation

/// A career benefit a builder can extend to any captain. Each one matches
/// a benefit an earlier license already carries, so the two never stack.
public enum BuilderPrivilege: String, Codable, CaseIterable, Sendable {
    case mailRate, partsRate, hullRate

    /// The captain's log entry that records when the benefit was earned.
    /// Only the builder rung that grants it may use this ID.
    public var moment: CaptainMoment { CaptainMoment(rawValue: "privilege." + rawValue) }

    /// The license that has carried this benefit from the first day.
    public var origin: CaptainOrigin {
        switch self {
        case .mailRate: .courier
        case .partsRate: .dockworker
        case .hullRate: .corporate
        }
    }

    public var percent: Int {
        switch self {
        case .mailRate: FreightPremium.courierRate.percent
        case .partsRate: 20
        case .hullRate: 5
        }
    }

    public var summary: String {
        switch self {
        case .mailRate: "15% more base pay on regular mail contracts"
        case .partsRate: "20% off builder and utility parts"
        case .hullRate: "5% off new Meridian ships"
        }
    }
}

/// The person a captain deals with at one of the builders.
public struct BuilderContact: Codable, Equatable, Sendable {
    /// Stable portrait key: `kite`, `meridian`, `caldera` or `pelagic`.
    public let key: String
    public let name: String
    public let role: String
    /// Where the contact works. Their letters carry this port's authority.
    public let office: StationID

    package init(key: String, name: String, role: String, office: StationID) {
        self.key = key
        self.name = name
        self.role = role
        self.office = office
    }
}

/// One step of standing. The first rung's message is the introduction.
/// Every later rung is earned by finishing the previous rung's allocation.
public struct BuilderRung: Codable, Equatable, Sendable {
    public let title: String
    public let moment: CaptainMoment
    /// The private work offered from this rung on.
    public let commission: CaptainCommission
    /// Additional ports that sell this builder's parts to the captain.
    public let yards: [StationID]
    public let privilege: BuilderPrivilege?

    package init(_ title: String, moment: CaptainMoment, commission: CaptainCommission,
                 yards: [StationID] = [], privilege: BuilderPrivilege? = nil) {
        self.title = title
        self.moment = moment
        self.commission = commission
        self.yards = yards
        self.privilege = privilege
    }
}

/// Content only. Standing is derived from the captain's permanent log and
/// completed work, never from the board, the receipts or unread mail.
public struct BuilderRelationship: Codable, Equatable, Sendable, Identifiable {
    public let builder: Shipbuilder
    public let contact: BuilderContact
    /// How a captain earns the first letter.
    public let introduction: String
    public let edition: FactoryEdition?
    public let rungs: [BuilderRung]
    public var id: String { contact.key }

    package init(_ builder: Shipbuilder, contact: BuilderContact, introduction: String, edition: FactoryEdition? = nil,
                 rungs: [BuilderRung]) {
        self.edition = edition
        self.builder = builder
        self.contact = contact
        self.introduction = introduction
        self.rungs = rungs
    }

    func rung(of captain: CaptainRecord) -> Int? {
        rungs.lastIndex { captain.received($0.moment) }
    }
}

// MARK: - Read-only status

/// Deliveries of one private lane. The name is nil once a release
/// withdraws the lane. The record itself is permanent.
public struct BuilderLaneRecord: Equatable, Sendable, Identifiable {
    public let lane: FreightLaneID
    public let name: String?
    public let origin: StationID
    public let destination: StationID
    public let commodity: CommodityID
    public let deliveries: Int
    public var id: FreightLaneID { lane }
}

public struct BuilderWork: Equatable, Sendable, Identifiable {
    public let commission: CaptainCommission
    public let rung: Int
    public let title: String
    public let completed: Int
    public let limit: Int
    public let lanes: [BuilderLaneRecord]
    public var id: CaptainCommission { commission }
}

/// An earned port. `parts` lists what it sells today. It is empty while the
/// builder's own network no longer supplies the parts or has left the port.
public struct BuilderYard: Equatable, Sendable, Identifiable {
    public let station: StationID
    public let rung: Int
    public let parts: [ShipSystem]
    public var suspended: Bool { parts.isEmpty }
    public var id: StationID { station }
}

/// What the next rung needs and what it adds.
public struct BuilderNextStep: Equatable, Sendable {
    public let rung: Int
    public let title: String
    /// Nil before the introduction, which depends on the contact's terms.
    public let commission: CaptainCommission?
    public let remaining: Int?
    /// Ports that post the qualifying work, or the contact's office.
    public let ports: [StationID]
    public let requirement: String
    public let yards: [StationID]
    public let privilege: BuilderPrivilege?
    /// False when the license already carries the privilege.
    public let addsPrivilege: Bool
    public let opens: CaptainCommission
}

public struct BuilderStanding: Equatable, Sendable, Identifiable {
    public let builder: Shipbuilder
    public let contact: BuilderContact
    /// Nil until the introduction arrives.
    public let rung: Int?
    public let rungs: Int
    public let title: String
    public let since: GameTime?
    public let introduction: String
    /// The private work open now and its remaining allocation.
    public let commission: CaptainCommission?
    public let remaining: Int
    public let ports: [StationID]
    public let completedWork: Int
    public let work: [BuilderWork]
    public let next: BuilderNextStep?
    public let yards: [BuilderYard]
    /// Benefits earned through this builder.
    public let privileges: [BuilderPrivilege]
    /// Of those, the ones the license already carried. They never pay twice.
    public let licensed: [BuilderPrivilege]
    public var id: String { contact.key }
}

public extension CaptainRecord {
    /// When this captain earned the benefit from a builder, if ever.
    func earned(_ privilege: BuilderPrivilege) -> GameTime? {
        log.first { $0.id == privilege.moment }?.at
    }

    /// A license benefit counts from the first day. An earned one counts
    /// from its log entry, so terms posted earlier keep their price.
    func holds(_ privilege: BuilderPrivilege, at time: GameTime? = nil) -> Bool {
        if license.origin == privilege.origin { return true }
        guard let since = earned(privilege) else { return false }
        return time.map { since <= $0 } ?? true
    }
}

public extension MerchantRegistry {
    func relationship(_ builder: Shipbuilder) -> BuilderRelationship? { builders.first { $0.builder == builder } }
}

extension GameCatalog {
    /// Earned yards rely on the builder's own network. A closed company or
    /// a withdrawn territory suspends them like any other counter.
    func builderNetwork(for part: ShipSystem, on date: GameTime) -> (open: Bool, lost: Set<StationID>) {
        let lines = hulls.values.filter { line in
            line.builder == part.spec.builder && !line.isSuccessor && line.systems.contains(part) &&
                (line.firstSale.map { $0 <= date } ?? true)
        }
        var lost = Set<StationID>()
        for change in lines.flatMap(\.builderChanges) {
            if let withdrawal = change.withdrawal, withdrawal <= date { lost.formUnion(change.lostPorts) }
            if let closure = change.closure, closure <= date { lost.formUnion(lines.flatMap(\.dealers)) }
        }
        return (lines.contains { !$0.remainingDealers(on: date).isEmpty }, lost)
    }
}

public extension GameState {
    /// Every rate the captain's license and relationships add to this lane
    /// if it were posted at `postedAt`. Private and Wire work never has one.
    func careerPremiums(for lane: FreightLane, postedAt: GameTime? = nil, in catalog: GameCatalog) -> [FreightPremium] {
        catalog.registry.map { premiums(for: lane, registry: $0, postedAt: postedAt) } ?? []
    }

    /// Additional ports where this captain can buy the part today.
    func privilegedYards(for part: ShipSystem, catalog: GameCatalog) -> [StationID] {
        guard let captain, let relation = catalog.registry?.relationship(part.spec.builder),
              let rung = relation.rung(of: captain) else { return [] }
        let network = catalog.builderNetwork(for: part, on: currentTime)
        guard network.open else { return [] }
        return relation.rungs[...rung].flatMap(\.yards).filter { !network.lost.contains($0) }
    }

    /// The workshop's supplier list plus any yard the captain has earned.
    /// Only parts that fit the model are offered at either.
    func systemSuppliers(of part: ShipSystem, for model: ShipHullDefinition, catalog: GameCatalog) -> Set<StationID> {
        var ports = catalog.suppliers(of: part, for: model, on: currentTime)
        if model.systems.contains(part) { ports.formUnion(privilegedYards(for: part, catalog: catalog)) }
        return ports
    }

    func builderStandings(in catalog: GameCatalog) -> [BuilderStanding] {
        (catalog.registry?.builders ?? []).compactMap { builderStanding(for: $0.builder, in: catalog) }
    }

    func builderStanding(for builder: Shipbuilder, in catalog: GameCatalog) -> BuilderStanding? {
        guard let registry = catalog.registry, let relation = registry.relationship(builder) else { return nil }
        let rung = captain.flatMap(relation.rung(of:))
        let lanes = Dictionary(grouping: captain?.work ?? [:], by: { $0.value.route.commission })
        let work: [BuilderWork] = relation.rungs.enumerated().compactMap { index, step in
            guard let job = registry.commission(step.commission) else { return nil }
            let records = (lanes[step.commission] ?? []).map { id, done in
                BuilderLaneRecord(lane: id, name: job.lanes.first { $0.id == id }?.name, origin: done.route.origin,
                                  destination: done.route.destination, commodity: done.route.commodity, deliveries: done.count)
            }.sorted { $0.lane.rawValue < $1.lane.rawValue }
            return BuilderWork(commission: step.commission, rung: index, title: step.title,
                               completed: captain?.completed(step.commission) ?? 0, limit: job.limit, lanes: records)
        }
        func ports(_ id: CaptainCommission) -> [StationID] {
            var seen = Set<StationID>()
            return (registry.commission(id)?.lanes ?? []).map(\.origin).filter { seen.insert($0).inserted }
        }
        func nextStep(_ index: Int) -> BuilderNextStep {
            let target = relation.rungs[index]
            let addsPrivilege = target.privilege.map { captain?.license.origin != $0.origin } ?? false
            guard index > 0, let previous = work.first(where: { $0.rung == index - 1 }) else {
                return BuilderNextStep(rung: index, title: target.title, commission: nil, remaining: nil,
                                       ports: [relation.contact.office], requirement: relation.introduction,
                                       yards: target.yards, privilege: target.privilege,
                                       addsPrivilege: addsPrivilege, opens: target.commission)
            }
            let remaining = max(0, previous.limit - previous.completed)
            let name = registry.commission(previous.commission)?.lanes.first?.name ?? previous.title
            return BuilderNextStep(rung: index, title: target.title, commission: previous.commission, remaining: remaining,
                                   ports: ports(previous.commission),
                                   requirement: "Complete \(remaining) more \(remaining == 1 ? "delivery" : "deliveries") for “\(name)”.",
                                   yards: target.yards, privilege: target.privilege,
                                   addsPrivilege: addsPrivilege, opens: target.commission)
        }
        let current = rung.map { relation.rungs[$0] }
        let open = current.flatMap { step in registry.commission(step.commission) }
        let remaining = open.map { max(0, $0.limit - (captain?.completed($0.id) ?? 0)) } ?? 0
        let earned = rung.map { Array(relation.rungs[...$0]) } ?? []
        let privileges = earned.compactMap(\.privilege)
        var yards: [BuilderYard] = []
        for (index, earnedRung) in earned.enumerated() {
            for port in earnedRung.yards {
                let parts = ShipSystem.allCases.filter { part in
                    guard part.spec.builder == builder else { return false }
                    let network = catalog.builderNetwork(for: part, on: currentTime)
                    return network.open && !network.lost.contains(port)
                }
                yards.append(BuilderYard(station: port, rung: index, parts: parts))
            }
        }
        let next = rung.map { $0 + 1 < relation.rungs.count ? nextStep($0 + 1) : nil } ?? nextStep(0)
        return BuilderStanding(
            builder: builder, contact: relation.contact, rung: rung, rungs: relation.rungs.count,
            title: current?.title ?? "Not yet introduced",
            since: current.flatMap { step in captain?.log.first { $0.id == step.moment }?.at },
            introduction: relation.introduction,
            commission: remaining > 0 ? open?.id : nil, remaining: remaining,
            ports: remaining > 0 ? open.map { ports($0.id) } ?? [] : [],
            completedWork: work.reduce(0) { $0 + $1.completed }, work: work, next: next, yards: yards,
            privileges: privileges, licensed: privileges.filter { $0.origin == captain?.license.origin }
        )
    }
}

extension GameState {
    /// Saved and signed terms keep the rates they were posted with. A rate
    /// earned in the posting's own second may or may not be on that board,
    /// for example when a release recognizes past work on load. Either
    /// reading is genuine. Any other set of premiums is refused.
    func hasCareerPremiums(_ offer: FreightOffer, catalog: GameCatalog) -> Bool {
        guard let registry = catalog.registry else { return offer.premiums.isEmpty }
        let lane = offer.originalLane
        if offer.premiums == premiums(for: lane, registry: registry, postedAt: offer.postedAt) { return true }
        guard captain?.earned(.mailRate) == offer.postedAt, offer.postedAt.elapsedSeconds > Int64.min else { return false }
        let before = GameTime(elapsedSeconds: offer.postedAt.elapsedSeconds - 1)
        return offer.premiums == premiums(for: lane, registry: registry, postedAt: before)
    }
}

extension MerchantRegistry {
    /// A ladder spends one allocation per rung, unlocks the next rung when
    /// it is complete and never grants a career benefit twice.
    func validateBuilders(in catalog: GameCatalog) throws {
        func invalid(_ name: String) -> CommandRejection {
            CommandRejection(.invalidState, "Check the builder relationship for \(name).")
        }
        var keys = Set<String>(), makers = Set<Shipbuilder>(), moments = Set<CaptainMoment>()
        var jobs = Set<CaptainCommission>(), granted = Set<BuilderPrivilege>()
        for relation in builders {
            let contact = relation.contact
            guard !contact.key.isEmpty, contact.key.unicodeScalars.allSatisfy({ (97...122).contains($0.value) }),
                  keys.insert(contact.key).inserted, makers.insert(relation.builder).inserted,
                  catalog.hulls.values.contains(where: { $0.builder == relation.builder }),
                  !contact.name.isEmpty, !contact.role.isEmpty, !relation.introduction.isEmpty,
                  catalog.stations[contact.office] != nil, !relation.rungs.isEmpty else { throw invalid(contact.key) }
            if let edition = relation.edition {
                guard edition.builder == relation.builder, let trusted = relation.rungs.last,
                      milestone(edition.invitation)?.condition == .received(trusted.moment),
                      let job = commission(edition.commission), job.unlockedBy == edition.invitation,
                      job.limit == 1, job.lanes.count == 1 else { throw invalid(contact.key) }
            }
            var yards = Set<StationID>()
            for (index, rung) in relation.rungs.enumerated() {
                guard !rung.title.isEmpty, let job = commission(rung.commission), job.unlockedBy == rung.moment,
                      let beat = milestone(rung.moment), moments.insert(rung.moment).inserted,
                      jobs.insert(rung.commission).inserted,
                      rung.yards.allSatisfy({ catalog.stations[$0] != nil && yards.insert($0).inserted }),
                      index == 0 || beat.condition == .completed(relation.rungs[index - 1].commission) else {
                    throw invalid(contact.key)
                }
                if let privilege = rung.privilege {
                    guard rung.moment == privilege.moment, granted.insert(privilege).inserted else { throw invalid(contact.key) }
                }
            }
        }
        let reserved = Set(BuilderPrivilege.allCases.map(\.moment))
        guard milestones.allSatisfy({ beat in
            !reserved.contains(beat.id) || builders.contains { $0.rungs.contains { $0.moment == beat.id && $0.privilege != nil } }
        }) else { throw invalid("a reserved privilege") }
    }
}
