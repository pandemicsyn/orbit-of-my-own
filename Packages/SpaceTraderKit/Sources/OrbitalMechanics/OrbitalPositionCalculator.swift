import Foundation

/// Analytic ephemerides in the orbital plane. No integration or wall time.
public enum OrbitalPositionCalculator {
    public static func position(
        for orbit: KeplerOrbit, atElapsedSeconds seconds: Int64
    ) -> OrbitalPosition? {
        guard seconds >= 0, let ephemeris = Ephemeris(orbit) else { return nil }
        return ephemeris.state(at: seconds).position
    }

    public static func position(
        for orbit: KeplerOrbit, atDisplaySeconds seconds: Double
    ) -> OrbitalPosition? {
        guard seconds.isFinite, seconds >= 0, let ephemeris = Ephemeris(orbit) else { return nil }
        return ephemeris.state(at: seconds).position
    }

    public static func angleRadians(
        for orbit: KeplerOrbit, atElapsedSeconds seconds: Int64
    ) -> Double? {
        position(for: orbit, atElapsedSeconds: seconds).map { normalizePositive($0.longitude) }
    }

    public static func angleRadians(
        for orbit: KeplerOrbit, atElapsedSeconds seconds: Double
    ) -> Double? {
        position(for: orbit, atDisplaySeconds: seconds).map { normalizePositive($0.longitude) }
    }

    static let twoPi = 2 * Double.pi

    static func normalizePositive(_ angle: Double) -> Double {
        let reduced = angle.truncatingRemainder(dividingBy: twoPi)
        return reduced < 0 ? reduced + twoPi : reduced
    }

    static func shortestSignedAngle(_ angle: Double) -> Double {
        angle.remainder(dividingBy: twoPi)
    }
}

/// The same focus-centred ellipse describes an orbiting body and a coasting ship.
struct KeplerEllipse: Sendable {
    let axis: Double
    let eccentricity: Double
    let axisRatio: Double
    private let cosine: Double
    private let sine: Double

    init(axis: Double, eccentricity e: Double, orientation: Double) {
        self.axis = axis
        eccentricity = e
        axisRatio = sqrt((1 - e) * (1 + e))
        cosine = cos(orientation)
        sine = sin(orientation)
    }

    func position(eccentricAnomaly angle: Double) -> OrbitalPosition {
        let x = axis * (cos(angle) - eccentricity)
        let y = axis * axisRatio * sin(angle)
        return OrbitalPosition(
            xAstronomicalUnits: x * cosine - y * sine,
            yAstronomicalUnits: x * sine + y * cosine
        )
    }

    /// Solve E - e sin(E) = M. Safeguard Newton steps with the monotone
    /// bracket for the highly eccentric coasts possible at poor alignments.
    func eccentricAnomaly(meanAnomaly: Double) -> Double {
        let mean = OrbitalPositionCalculator.shortestSignedAngle(meanAnomaly)
        let e = eccentricity
        if e == 0 || mean == 0 { return mean }
        var lower = -Double.pi
        var upper = Double.pi
        var angle = mean + e * sin(mean)
        for _ in 0..<48 {
            let residual = angle - e * sin(angle) - mean
            if abs(residual) < 1e-14 { break }
            if residual > 0 { upper = angle } else { lower = angle }
            let next = angle - residual / (1 - e * cos(angle))
            angle = (lower...upper).contains(next) ? next : (lower + upper) / 2
        }
        return angle
    }
}

/// Heliocentric velocity components along the local radial/prograde axes, in AU/s.
struct OrbitalState {
    let position: OrbitalPosition
    let radial: Double
    let prograde: Double
}

struct Ephemeris {
    let ellipse: KeplerEllipse
    let period: Int64
    let meanMotion: Double
    let epochMeanAnomaly: Double
    private let orientation: Double

    init?(_ orbit: KeplerOrbit) {
        guard orbit.isValid else { return nil }
        period = orbit.periodSeconds
        meanMotion = OrbitalPositionCalculator.twoPi / Double(period)
        let e = orbit.eccentricity
        orientation = OrbitalPositionCalculator.shortestSignedAngle(orbit.longitudeOfPerihelionRadians)
        ellipse = KeplerEllipse(axis: orbit.semiMajorAxisAU, eccentricity: e, orientation: orientation)
        let trueAnomaly = OrbitalPositionCalculator.shortestSignedAngle(orbit.phaseAtEpochRadians) - orientation
        epochMeanAnomaly = Self.meanAnomaly(of: trueAnomaly, on: ellipse)
    }

    func meanAnomaly(atLongitude longitude: Double) -> Double {
        Self.meanAnomaly(of: longitude - orientation, on: ellipse)
    }

    private static func meanAnomaly(of angle: Double, on ellipse: KeplerEllipse) -> Double {
        let e = ellipse.eccentricity
        let anomaly = atan2(ellipse.axisRatio * sin(angle), e + cos(angle))
        return anomaly - e * sin(anomaly)
    }

    func state(at seconds: Int64) -> OrbitalState {
        // Reduce before conversion even beyond Double's exact integer range.
        state(withinPeriod: Double(seconds % period))
    }

    func state(at seconds: Double) -> OrbitalState {
        state(withinPeriod: seconds.truncatingRemainder(dividingBy: Double(period)))
    }

    private func state(withinPeriod seconds: Double) -> OrbitalState {
        let angle = ellipse.eccentricAnomaly(meanAnomaly: epochMeanAnomaly + meanMotion * seconds)
        let e = ellipse.eccentricity
        let scale = ellipse.axis * meanMotion / (1 - e * cos(angle))
        return OrbitalState(
            position: ellipse.position(eccentricAnomaly: angle),
            radial: scale * e * sin(angle),
            prograde: scale * ellipse.axisRatio
        )
    }
}
