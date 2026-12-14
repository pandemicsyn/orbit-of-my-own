import Foundation

/// Fixed coplanar elements. Phase is the body's true longitude at the game
/// epoch, so adding eccentricity preserves the authored starting direction.
public struct KeplerOrbit: Codable, Equatable, Sendable {
    public var semiMajorAxisAU: Double
    public var periodSeconds: Int64
    public var phaseAtEpochRadians: Double
    public var eccentricity: Double
    public var longitudeOfPerihelionRadians: Double

    public var isValid: Bool {
        semiMajorAxisAU.isFinite && semiMajorAxisAU > 0
            && periodSeconds > 0 && phaseAtEpochRadians.isFinite
            && (0..<1).contains(eccentricity) && longitudeOfPerihelionRadians.isFinite
            && (semiMajorAxisAU * (1 + eccentricity)).isFinite
    }

    public init(
        radiusAstronomicalUnits: Double,
        periodSeconds: Int64,
        phaseAtEpochRadians: Double,
        eccentricity: Double = 0,
        longitudeOfPerihelionRadians: Double = 0
    ) {
        self.semiMajorAxisAU = radiusAstronomicalUnits
        self.periodSeconds = periodSeconds
        self.phaseAtEpochRadians = phaseAtEpochRadians
        self.eccentricity = eccentricity
        self.longitudeOfPerihelionRadians = longitudeOfPerihelionRadians
    }

    // The original catalog used a circular radius and no ellipse fields.
    public var radiusAstronomicalUnits: Double {
        get { semiMajorAxisAU }
        set { semiMajorAxisAU = newValue }
    }

    private enum CodingKeys: String, CodingKey {
        case semiMajorAxisAU = "radiusAstronomicalUnits"
        case periodSeconds, phaseAtEpochRadians, eccentricity, longitudeOfPerihelionRadians
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        semiMajorAxisAU = try values.decode(Double.self, forKey: .semiMajorAxisAU)
        periodSeconds = try values.decode(Int64.self, forKey: .periodSeconds)
        phaseAtEpochRadians = try values.decode(Double.self, forKey: .phaseAtEpochRadians)
        eccentricity = try values.decodeIfPresent(Double.self, forKey: .eccentricity) ?? 0
        longitudeOfPerihelionRadians = try values.decodeIfPresent(
            Double.self, forKey: .longitudeOfPerihelionRadians
        ) ?? 0
    }
}

public typealias CircularOrbit = KeplerOrbit

public struct OrbitalPosition: Codable, Equatable, Sendable {
    public var xAstronomicalUnits: Double
    public var yAstronomicalUnits: Double

    public var radiusAU: Double { hypot(xAstronomicalUnits, yAstronomicalUnits) }
    public var longitude: Double { atan2(yAstronomicalUnits, xAstronomicalUnits) }

    public init(xAstronomicalUnits: Double, yAstronomicalUnits: Double) {
        self.xAstronomicalUnits = xAstronomicalUnits
        self.yAstronomicalUnits = yAstronomicalUnits
    }
}

/// A stable, dependency-free reference to an authored transfer endpoint.
///
/// `OrbitalMechanics` cannot import game-specific station identifiers without
/// creating a package cycle, so GameCore bridges a `StationID` through its raw
/// value when constructing a request.
public struct TransferLocationID: Codable, Hashable, RawRepresentable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public struct TransferEndpoint: Codable, Equatable, Sendable {
    public var id: TransferLocationID
    public var orbit: KeplerOrbit

    public init(id: TransferLocationID, orbit: KeplerOrbit) {
        self.id = id
        self.orbit = orbit
    }
}

public enum BurnProfile: String, Codable, CaseIterable, Hashable, Sendable {
    case economy
    case standard
    case express
}

/// Ballistic is the unassisted reference. Career ships use boosted ion drives.
public enum Propulsion: String, Codable, Sendable {
    case ballistic
    case ion
}

/// All inputs needed by a pure transfer query. Times use simulation seconds at
/// this boundary so the orbital package remains independent from GameCore.
public struct TransferRequest: Codable, Equatable, Sendable {
    public var origin: TransferEndpoint
    public var destination: TransferEndpoint
    public var departureElapsedSeconds: Int64
    public var currentFuel: Int
    public var fuelCapacity: Int
    public var burnProfile: BurnProfile
    public var fuelScale: Double
    public var coastBias: Double
    public var propulsion: Propulsion
    public var searchForWindow: Bool

    public init(
        origin: TransferEndpoint,
        destination: TransferEndpoint,
        departureElapsedSeconds: Int64,
        currentFuel: Int,
        fuelCapacity: Int,
        burnProfile: BurnProfile,
        fuelScale: Double = 1,
        coastBias: Double = 0,
        propulsion: Propulsion = .ballistic,
        searchForWindow: Bool = true
    ) {
        self.origin = origin
        self.destination = destination
        self.departureElapsedSeconds = departureElapsedSeconds
        self.currentFuel = currentFuel
        self.fuelCapacity = fuelCapacity
        self.fuelScale = fuelScale
        self.coastBias = coastBias
        self.propulsion = propulsion
        self.searchForWindow = searchForWindow
        self.burnProfile = burnProfile
    }
}

public enum TransferFeasibility: String, Codable, Hashable, Sendable {
    case feasible
    case insufficientCurrentFuel
    case exceedsTankCapacity
    case invalidRequest
}

public enum TransferAlignment: String, Codable, CaseIterable, Hashable, Sendable {
    case ideal
    case good
    case fair
    case poor
    case unknown
}

public enum TransferWarning: String, Codable, Hashable, Sendable {
    case lowArrivalFuel
    case poorAlignment
    case longFlight
}

/// An immutable promise produced by the transfer calculator. GameCore snapshots
/// its player-relevant values into `ActiveJourney` when departure is accepted.
public struct TransferQuote: Codable, Equatable, Sendable {
    public var origin: TransferLocationID
    public var destination: TransferLocationID
    public var departureElapsedSeconds: Int64
    public var arrivalElapsedSeconds: Int64
    public var flightDurationSeconds: Int64
    public var fuelRequired: Int
    public var projectedArrivalFuel: Int
    public var phaseErrorRadians: Double
    public var alignment: TransferAlignment
    public var burnProfile: BurnProfile
    public var warnings: [TransferWarning]
    public var feasibility: TransferFeasibility
    public var nextEfficientDepartureElapsedSeconds: Int64?

    public init(
        origin: TransferLocationID,
        destination: TransferLocationID,
        departureElapsedSeconds: Int64,
        arrivalElapsedSeconds: Int64,
        flightDurationSeconds: Int64,
        fuelRequired: Int,
        projectedArrivalFuel: Int,
        phaseErrorRadians: Double,
        alignment: TransferAlignment,
        burnProfile: BurnProfile,
        warnings: [TransferWarning] = [],
        feasibility: TransferFeasibility,
        nextEfficientDepartureElapsedSeconds: Int64? = nil
    ) {
        self.origin = origin
        self.destination = destination
        self.departureElapsedSeconds = departureElapsedSeconds
        self.arrivalElapsedSeconds = arrivalElapsedSeconds
        self.flightDurationSeconds = flightDurationSeconds
        self.fuelRequired = fuelRequired
        self.projectedArrivalFuel = projectedArrivalFuel
        self.phaseErrorRadians = phaseErrorRadians
        self.alignment = alignment
        self.burnProfile = burnProfile
        self.warnings = warnings
        self.feasibility = feasibility
        self.nextEfficientDepartureElapsedSeconds = nextEfficientDepartureElapsedSeconds
    }
}

/// Injection seam shared by the simulation and orbital implementations. An
/// infeasible or malformed request is represented by the returned quote rather
/// than by throwing, keeping departure validation deterministic.
public protocol TransferQuoting: Sendable {
    func quote(for request: TransferRequest) -> TransferQuote
}
