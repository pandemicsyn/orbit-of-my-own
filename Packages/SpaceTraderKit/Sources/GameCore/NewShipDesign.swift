import Foundation

/// A new design buys a licence to an existing class of work. This bounds
/// handling, power, cargo and price while allowing new geometry and refits.
public struct NewShipDesign: Codable, Equatable, Sendable {
    public struct Charter: Codable, Equatable, Sendable {
        public let signature, licensedFrom: String
    }
    public let name, builder, classHull, role, summary: String
    public let charter: Charter?
    public let hold, tank, seats, dryMass, driveRating, price, launchInDays: Int
    public let dealers: [String]
    public let plating: ShipDesign.Plating
    public let cabin: ShipDesign.Cabin?
    public let drawing: ShipDrawing
}

public struct ShipIntroduction: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let hull, classHull: ShipHullID
    public let announcedAt, launch: GameTime
    public let charter: NewShipDesign.Charter?
    /// A class with the house preset keeps its actual sound even under
    /// a different maker. Explicit "builder" follows the parts licence.
    public let cabinBuilder: Shipbuilder
}

public extension GameCatalog {
    func charter(for builder: Shipbuilder) -> NewShipDesign.Charter? {
        hulls.values.first { $0.builder == builder && $0.introduction?.charter != nil }?.introduction?.charter
    }

    /// Only the original, bounded factory classes are benchmarks. A chain
    /// of imports cannot compound a ten percent improvement indefinitely.
    var designClasses: [ShipHullDefinition] {
        hullsByPrice.filter { $0.tier != .starter && !$0.isSuccessor && $0.introduction == nil &&
            $0.design.plan != nil && $0.dryMass > 0 && $0.driveRating > 0 && $0.tank > 0 &&
            $0.price > 0 && $0.hold > 0 && $0.burns.contains(.economy) }
    }
}

extension GameCatalog {
    mutating func registerDesign(_ pin: ContentPin) throws {
        guard let draft = pin.shipDesign, let date = pin.announcedAt else { return }
        let key = ShipHullID(rawValue: "hull.design." + pin.id)
        guard hulls[key] == nil, let reference = designClasses.first(where: { $0.id.rawValue == draft.classHull }) else {
            throw ContentError("shipDesign.classHull", "Choose a registered non-starter factory class and a unique filing.")
        }
        try OrbitDocument.label(draft.name, field: "shipDesign.name", limit: 18)
        try OrbitDocument.label(draft.builder, field: "shipDesign.builder", limit: 36)
        try OrbitDocument.label(draft.role, field: "shipDesign.role", limit: 32)
        try OrbitDocument.label(draft.summary, field: "shipDesign.summary", limit: 220)
        // Replaying a save checks filings against one another. Factory names
        // are checked at first submission, before resolving the pinned set.
        guard (try? ShipState.registeredName(draft.name)) == draft.name,
              !hulls.values.contains(where: {
                  $0.introduction != nil && $0.displayName.caseInsensitiveCompare(draft.name) == .orderedSame
              }) else {
            throw ContentError("shipDesign.name", "Use a distinct model name.")
        }
        let builder = Shipbuilder(rawValue: draft.builder)
        let technology: Shipbuilder
        if let charter = draft.charter {
            try OrbitDocument.label(charter.signature, field: "shipDesign.charter.signature", limit: 240)
            technology = Shipbuilder(rawValue: charter.licensedFrom)
            guard Shipbuilder.factoryBuilders.contains(technology),
                  !builders.contains(where: { $0.rawValue.caseInsensitiveCompare(draft.builder) == .orderedSame }),
                  draft.builder.trimmingCharacters(in: .whitespaces) == draft.builder else {
                throw ContentError("shipDesign.charter", "Use a new builder name and license an existing factory's systems.")
            }
        } else if Shipbuilder.factoryBuilders.contains(builder) {
            technology = builder
        } else {
            guard let founder = hulls.values.first(where: { $0.builder == builder && $0.introduction?.charter != nil }),
                  let first = founder.introduction, first.announcedAt <= date, let charter = first.charter else {
                throw ContentError("shipDesign.builder", "Declare a charter on the builder’s first design.")
            }
            technology = Shipbuilder(rawValue: charter.licensedFrom)
        }
        let dealers = draft.dealers.map(StationID.init(rawValue:))
        guard (1...3).contains(dealers.count), Set(dealers).count == dealers.count,
              dealers.allSatisfy({ stations[$0] != nil }) else {
            throw ContentError("shipDesign.dealers", "Choose one to three distinct stations in the current catalog.")
        }
        guard (1...3_650).contains(draft.launchInDays),
              Int128(date.elapsedSeconds) + Int128(draft.launchInDays) * Int128(CoreLoopCommandHandler.gameDaySeconds) <= Int128(Int64.max) else {
            throw ContentError("shipDesign.launchInDays", "Allow 1–3650 days before the opening.")
        }
        try draft.checkPerformance(against: reference, list: pin.listPrice(for: reference), systems: technology.systems)
        let appearance = try draft.drawing.makeDesign(in: pin, systems: technology.systems,
                                                      plating: draft.plating, cabin: draft.cabin ?? reference.design.cabin)
        var model = ShipHullDefinition(
            id: key, displayName: draft.name, builder: builder, tier: reference.tier,
            role: draft.role, description: draft.summary, hold: draft.hold, tank: draft.tank,
            price: draft.price, dealers: dealers, bay: reference.bay, capabilities: reference.capabilities,
            passengerSeats: draft.seats, localServiceOnly: reference.localServiceOnly, burns: reference.burns,
            dryMass: draft.dryMass, driveRating: draft.driveRating, coastBias: reference.coastBias,
            expressCost: reference.expressCost, asset: "wire." + pin.checksum, design: appearance, systems: technology.systems
        )
        model.introduction = ShipIntroduction(id: pin.id, hull: key, classHull: reference.id, announcedAt: date,
                                              launch: date.addingDays(draft.launchInDays), charter: draft.charter,
                                              cabinBuilder: draft.cabin == nil ? reference.builder : technology)
        hulls[key] = model
    }
}

extension NewShipDesign {
    /// Compare the two standard licences. Model-only conversions cannot
    /// be imported, so they cannot offset an increase in the draft's hold.
    static func capacityRatio(hold: Int, systems: [ShipSystem], against base: ShipHullDefinition) -> Double {
        let rack = systems.map(\.spec.hold).max() ?? 0
        let reference = base.builder.systems.map(\.spec.hold).max() ?? 0
        return (Double(hold) + Double(rack)) / (Double(base.hold) + Double(reference))
    }
}

private extension NewShipDesign {
    func checkPerformance(against base: ShipHullDefinition, list: Int, systems: [ShipSystem]) throws {
        func within(_ value: Int, _ reference: Int, _ delta: Int) -> Bool {
            abs(Int128(value) - Int128(reference)) * 100 <= Int128(reference) * Int128(delta)
        }
        guard price >= list, within(price, list, 25) else {
            throw ContentError("shipDesign.price", "Stay between class list price and 125% of list.")
        }
        guard hold > 4, hold - 4 >= (base.bay?.capacity ?? 0), within(hold, base.hold, 20),
              seats == base.passengerSeats, within(tank, base.tank, 10), tank > 12,
              within(dryMass, base.dryMass, 10), within(driveRating, base.driveRating, 10) else {
            throw ContentError("shipDesign", "Keep the class berths and reserved bay. Allow ±20% hold and ±10% tank, mass and drive. Leave room for both utilities.")
        }
        // A premium buys extra freight capacity, range or efficiency.
        // Include the biggest licensed rack so a passenger shuttle cannot
        // become a hauler by importing an industrial mount.
        let capacity = Self.capacityRatio(hold: hold, systems: systems, against: base)
        let efficiency = Double(driveRating) / Double(dryMass) * Double(base.dryMass) / Double(base.driveRating)
        let endurance = Double(tank) / Double(base.tank)
        let premium = Double(price) / Double(list) - 1
        let gain = max(0, capacity - 1) * 0.35 + max(0, endurance - 1) * 0.25 + max(0, efficiency - 1) * 0.60
        guard gain <= premium + 0.005 else {
            throw ContentError("shipDesign.price", "Raise the premium or reduce the fitted hold, range or drive advantage.")
        }
    }
}
