import Foundation

/// A filing can surrender a region, close the remaining factories, or
/// announce both in sequence. All dates are offsets from captain approval.
public struct BuilderChange: Codable, Equatable, Sendable {
    public struct Withdrawal: Codable, Equatable, Sendable {
        public let inDays: Int
        public let ports: [String]
    }

    public let builder, summary, serviceName: String
    public let withdrawal: Withdrawal?
    public let closeInDays: Int?
    public let servicePorts: [String]
}

public struct BuilderTransition: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let builder: Shipbuilder
    public let summary, serviceName: String
    public let announcedAt: GameTime
    public let withdrawal, closure: GameTime?
    public let lostPorts, servicePorts: [StationID]

    public func latest(at date: GameTime) -> GameTime {
        if let closure, closure <= date { return closure }
        if let withdrawal, withdrawal <= date { return withdrawal }
        return announcedAt
    }

    func endsSales(at port: StationID) -> GameTime? {
        if lostPorts.contains(port) { return withdrawal }
        return closure
    }
}

public extension ShipHullDefinition {
    /// A series inherits the approved drawing and assembly licence. Each
    /// generation has its own date for first sales and lease returns.
    var firstSale: GameTime? { isSuccessor ? production?.launch : introduction?.launch }

    func remainingDealers(on date: GameTime) -> [StationID] {
        guard !builderChanges.isEmpty else { return dealers }
        return dealers.filter { port in
            !builderChanges.contains { change in
                if let cutoff = change.endsSales(at: port) { return cutoff <= date }
                return false
            }
        }
    }

    func factoryPorts(on date: GameTime) -> [StationID] {
        availability(at: date).orderable ? remainingDealers(on: date) : []
    }

    func independentPorts(on date: GameTime) -> [StationID] {
        var ports: [StationID] = []
        if let production, !isSuccessor, availability(at: date) == .independent {
            ports.append(production.servicePort)
        }
        for change in builderChanges {
            let affected = dealers.contains { port in
                guard let end = change.endsSales(at: port) else { return false }
                return end <= date
            }
            if affected {
                for port in change.servicePorts where !ports.contains(port) { ports.append(port) }
            }
        }
        return ports
    }

    /// Former franchisees can keep selling trade-ins. The incoming shops
    /// acquire parts and returned hulls but never new factory inventory.
    func usedPorts(on date: GameTime) -> [StationID] {
        if let firstSale, firstSale > date { return [] }
        return dealers + independentPorts(on: date).filter { !dealers.contains($0) }
    }

    func canFileSeries(on date: GameTime) -> Bool {
        supportsVariant && !factoryPorts(on: date).isEmpty
    }

    internal func lastFactoryExit(on date: GameTime) -> BuilderTransition? {
        // The shop that inherited the last active territory keeps service
        // even if a later filing winds down other parts of the company.
        let exits = dealers.compactMap { port in
            builderChanges.compactMap { change -> (GameTime, BuilderTransition)? in
                guard let end = change.endsSales(at: port), end <= date else { return nil }
                return (end, change)
            }.min { ($0.0, $0.1.id) < ($1.0, $1.1.id) }
        }
        return exits.max { ($0.0, $0.1.id) < ($1.0, $1.1.id) }?.1
    }
}

public extension GameCatalog {
    var builders: [Shipbuilder] {
        let registered = Set(hulls.values.map(\.builder))
        let existing = Shipbuilder.factoryBuilders.filter(registered.contains)
        return existing + registered.subtracting(existing).sorted { $0.rawValue < $1.rawValue }
    }

    var builderTransitions: [BuilderTransition] {
        var seen = Set<String>()
        return hulls.values.flatMap(\.builderChanges).filter { seen.insert($0.id).inserted }.sorted { $0.id < $1.id }
    }

    var shipIntroductions: [ShipIntroduction] {
        hulls.values.filter { !$0.isSuccessor }.compactMap(\.introduction).sorted { $0.id < $1.id }
    }
}

private extension ContentPin {
    // Artwork for other stories can change in a new edition. The plates
    // for a vessel already in service must remain identical and present.
    var registeredPlates: [OrbitDocument.Artwork] {
        guard let drawing = shipDesign?.drawing else { return [] }
        return [drawing.stock, drawing.sheet].compactMap { key in
            document.assets?.first { $0.id == key }
        }
    }
}

extension GameCatalog {
    /// Resolve immutable filings once, in dependency order. File order,
    /// alphabetical namespace order and toggling future stories have no
    /// effect on the dates already agreed to by an owner.
    mutating func restoreShipyards(from pins: [ContentPin]) throws {
        var filed: [String: ContentPin] = [:]
        for pin in pins where pin.hasFiling {
            guard let first = filed[pin.id] else { filed[pin.id] = pin; continue }
            guard first.shipLaunch == pin.shipLaunch, first.builderChange == pin.builderChange,
                  first.shipDesign == pin.shipDesign,
                  first.registeredPlates == pin.registeredPlates,
                  let original = first.announcedAt, let repeated = pin.announcedAt, repeated >= original else {
                throw ContentError(pin.id, "A filed shipyard agreement cannot be replaced or backdated.")
            }
        }
        let filings = filed.values.sorted { $0.id < $1.id }
        for pin in filings where pin.shipDesign?.charter != nil { try registerDesign(pin) }
        for pin in filings where pin.shipDesign != nil && pin.shipDesign?.charter == nil { try registerDesign(pin) }
        for pin in filings where pin.shipLaunch != nil { try registerLaunch(pin) }
        for pin in filings where pin.builderChange != nil { try registerTransition(pin) }
        // Wind-down accelerates an existing guarantee. Keep the signed
        // provider, and make the announced dates agree with the shop.
        for var line in shipProductions {
            guard let original = hulls[line.original] else { continue }
            let exits = original.dealers.compactMap { port in
                original.builderChanges.compactMap { $0.endsSales(at: port) }.min()
            }
            if exits.count == original.dealers.count, let end = exits.max(), end < line.handover {
                line.retirement = min(line.retirement, end)
                line.handover = end
                hulls[line.original]?.production = line
                hulls[line.successor]?.production = line
            }
        }
        for model in hulls.values {
            if let launch = model.firstSale {
                guard !model.remainingDealers(on: launch).isEmpty else {
                    throw ContentError("Shipyard", "Keep an open dealer on the launch date of \(model.displayName).")
                }
                if !model.isSuccessor && model.remainingDealers(on: launch) != model.dealers {
                    throw ContentError("shipDesign.dealers", "A listed dealer leaves before the model goes on sale.")
                }
            }
        }
    }

    private mutating func registerTransition(_ pin: ContentPin) throws {
        guard let draft = pin.builderChange, let announcement = pin.announcedAt else { return }
        let builder = Shipbuilder(rawValue: draft.builder)
        let models = hulls.values.filter { $0.builder == builder }
        let ports = Set(models.flatMap(\.dealers))
        let existing = builderTransitions.filter { $0.builder == builder }
        guard !models.isEmpty, models.contains(where: { ($0.introduction?.announcedAt ?? .zero) <= announcement }) else {
            throw ContentError("builderChange.builder", "Choose a registered shipbuilder.")
        }
        try OrbitDocument.label(draft.summary, field: "builderChange.summary", limit: 280)
        try OrbitDocument.label(draft.serviceName, field: "builderChange.serviceName", limit: 42)
        guard draft.serviceName.trimmingCharacters(in: .whitespaces) == draft.serviceName,
              draft.serviceName.caseInsensitiveCompare(draft.builder) != .orderedSame else {
            throw ContentError("builderChange.serviceName", "Name a different operator to take over service.")
        }
        let yards = draft.servicePorts.map(StationID.init(rawValue:))
        guard (1...4).contains(yards.count), Set(yards).count == yards.count,
              yards.allSatisfy({ stations[$0] != nil }) else {
            throw ContentError("builderChange.servicePorts", "Name one to four distinct independent yards at known ports.")
        }
        let lost = (draft.withdrawal?.ports ?? []).map(StationID.init(rawValue:))
        let prior = Set(existing.flatMap(\.lostPorts))
        if let withdrawal = draft.withdrawal {
            guard !lost.isEmpty, Set(lost).count == lost.count, Set(lost).isSubset(of: ports),
                  Set(lost).isDisjoint(with: prior), prior.union(lost) != ports,
                  (1...36_500).contains(withdrawal.inDays) else {
                throw ContentError("builderChange.withdrawal", "Choose distinct active territories and leave a dealer. Use closeInDays for a complete shutdown.")
            }
        }
        guard draft.closeInDays != nil || draft.withdrawal != nil,
              draft.closeInDays.map({ (1...36_500).contains($0) && $0 > (draft.withdrawal?.inDays ?? 0) }) ?? true,
              Int128(announcement.elapsedSeconds) + Int128(draft.closeInDays ?? draft.withdrawal?.inDays ?? 0)
                * Int128(CoreLoopCommandHandler.gameDaySeconds) <= Int128(Int64.max) else {
            throw ContentError("builderChange", "Set a withdrawal or closure within 1–36500 days. A closure must follow any withdrawal.")
        }
        let record = BuilderTransition(id: pin.id, builder: builder, summary: draft.summary,
                                       serviceName: draft.serviceName, announcedAt: announcement,
                                       withdrawal: draft.withdrawal.map { announcement.addingDays($0.inDays) },
                                       closure: draft.closeInDays.map(announcement.addingDays),
                                       lostPorts: lost, servicePorts: yards)
        let schedule = existing + [record]
        let closures = schedule.compactMap(\.closure)
        if let close = closures.first {
            guard closures.count == 1, schedule.compactMap(\.withdrawal).allSatisfy({ $0 < close }) else {
                throw ContentError("builderChange.closeInDays", "A builder can close once, after all territory changes.")
            }
        }
        for model in models { hulls[model.id]?.builderChanges.append(record) }
    }
}
