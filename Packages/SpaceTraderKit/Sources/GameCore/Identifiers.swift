import Foundation

public protocol GameIdentifier: Codable, Hashable, RawRepresentable, Sendable
where RawValue == String {}

public struct StationID: GameIdentifier {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public struct CelestialBodyID: GameIdentifier {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public struct CommodityID: GameIdentifier {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public struct ShipID: GameIdentifier {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public struct JourneyID: GameIdentifier {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// The posted offer ID of through freight signed at its origin. It tags
/// exactly the lots that belong to the buyer until delivery or release.
public struct ConsignmentID: GameIdentifier {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public struct ShipHullID: GameIdentifier {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public struct ModuleID: GameIdentifier {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

public struct CharacterID: GameIdentifier {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
}

/// Authored once per kind of work. Titles, rates and quantities may change.
public struct FreightLaneID: GameIdentifier, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.init(rawValue: value) }

    var isValid: Bool {
        !rawValue.isEmpty && rawValue.allSatisfy { $0.isLetter || $0.isNumber || ".-_".contains($0) }
    }
}
