import Foundation

/// A single elliptic coast between two moving endpoints, with a departure
/// and a rendezvous impulse. Saved times are sufficient to reconstruct it.
public struct TransferTrajectory: Sendable {
    public let start: OrbitalPosition
    public let end: OrbitalPosition
    public let deltaVKilometresPerSecond: Double
    public let minimumRadiusAU: Double
    public let maximumRadiusAU: Double

    private let ellipse: KeplerEllipse
    private let initialMeanAnomaly: Double
    private let meanSweep: Double

    public init?(
        from origin: KeplerOrbit, to destination: KeplerOrbit,
        departureElapsedSeconds: Int64, arrivalElapsedSeconds: Int64
    ) {
        guard departureElapsedSeconds >= 0, arrivalElapsedSeconds > departureElapsedSeconds,
              let origin = Ephemeris(origin), let destination = Ephemeris(destination) else { return nil }
        self.init(
            start: origin.state(at: departureElapsedSeconds),
            end: destination.state(at: arrivalElapsedSeconds),
            duration: Double(arrivalElapsedSeconds - departureElapsedSeconds)
        )
    }

    /// Progress is elapsed time divided by the promised flight duration.
    /// Kepler's equation supplies the nonuniform speed along the ellipse.
    public func position(atProgress progress: Double) -> OrbitalPosition {
        guard progress > 0 else { return start }
        guard progress < 1 else { return end }
        let angle = ellipse.eccentricAnomaly(meanAnomaly: initialMeanAnomaly + progress * meanSweep)
        return ellipse.position(eccentricAnomaly: angle)
    }

    /// Vis-viva speed during the coast, before the rendezvous impulse.
    /// Compute this in physical space, independent of map zoom and clock rate.
    public func telemetry(atProgress progress: Double) -> (radiusAU: Double, speedKMPerSecond: Double) {
        let radius = position(atProgress: progress).radiusAU
        let speed = sqrt(max(0, Self.solarMuAU * (2 / radius - 1 / ellipse.axis)))
        return (radius, speed * (DeterministicTransferCalculator.astronomicalUnitMetres / 1_000))
    }

    static let solarMuAU = DeterministicTransferCalculator.solarGravitationalParameter
        / pow(DeterministicTransferCalculator.astronomicalUnitMetres, 3)

    /// Zero-revolution, elliptic Lambert solution. Lancaster–Blanchard's x
    /// stays well conditioned at 180 degrees (including a Hohmann transfer).
    /// See Izzo, "Revisiting Lambert's Problem", eqs. 17–22 and Algorithm 1.
    init?(start origin: OrbitalState, end destination: OrbitalState, duration: Double) {
        let start = origin.position
        let end = destination.position
        let r1 = start.radiusAU
        let r2 = end.radiusAU
        let chord = hypot(
            end.xAstronomicalUnits - start.xAstronomicalUnits,
            end.yAstronomicalUnits - start.yAstronomicalUnits
        )
        let s = (r1 + r2 + chord) / 2
        guard r1 > 0, r2 > 0, s.isFinite, chord > 0, duration > 0 else { return nil }
        let mu = Self.solarMuAU
        let prograde = OrbitalPositionCalculator.normalizePositive(end.longitude - start.longitude)
        // Game quotes use 30°...288° prograde. Other schedules can
        // place the target just behind the launch longitude, sending a
        // nearly 360° solution through the Sun. Use the opposite short arc
        // for that geometry without changing a saved arrival or tank charge.
        let direction = prograde > 2 * .pi - .pi / 4 ? -1.0 : 1.0
        let sweep = direction < 0 ? 2 * .pi - prograde : prograde
        let lambda = sqrt(r1 * r2) * cos(sweep / 2) / s
        let target = duration * sqrt(2 * mu / (s * s * s))
        guard let x = Self.solve(lambda: lambda, target: target) else { return nil }

        let y = sqrt(1 - lambda * lambda * (1 - x * x))
        let scale = sqrt(mu * s / 2)
        let rho = (r1 - r2) / chord
        let sigma = sqrt(max(0, 1 - rho * rho))
        let difference = lambda * y - x
        let sum = lambda * y + x
        let vr1 = scale * (difference - rho * sum) / r1
        let vr2 = -scale * (difference + rho * sum) / r2
        let momentum = direction * scale * sigma * (y + lambda * x)
        let departureBurn = hypot(vr1 - origin.radial, momentum / r1 - origin.prograde)
        let captureBurn = hypot(vr2 - destination.radial, momentum / r2 - destination.prograde)
        let deltaV = (departureBurn + captureBurn)
            * (DeterministicTransferCalculator.astronomicalUnitMetres / 1_000)

        // Reconstruct the coast's elements from its initial radial velocity.
        let axis = s / (2 * (1 - x * x))
        let eCosE = 1 - r1 / axis
        let eSinE = vr1 * r1 / sqrt(mu * axis)
        let e = hypot(eCosE, eSinE)
        guard e < 1, axis.isFinite, deltaV.isFinite else { return nil }
        let initialE = atan2(eSinE, eCosE)
        let trueAnomaly = atan2(sqrt(1 - e * e) * sin(initialE), cos(initialE) - e)
        let initialMean = initialE - eSinE
        let meanSweep = duration * sqrt(mu / (axis * axis * axis))
        let lastMean = initialMean + meanSweep
        guard meanSweep.isFinite, meanSweep > 0 else { return nil }

        self.start = start
        self.end = end
        deltaVKilometresPerSecond = deltaV
        ellipse = KeplerEllipse(axis: axis, eccentricity: e, orientation: start.longitude - direction * trueAnomaly)
        initialMeanAnomaly = direction * initialMean
        self.meanSweep = direction * meanSweep
        // An apsis on the unused portion of the ellipse does not affect this flight.
        let crossesPerihelion = (initialMean <= 0 && lastMean >= 0) || lastMean >= 2 * .pi
        minimumRadiusAU = crossesPerihelion ? axis * (1 - e) : min(r1, r2)
        maximumRadiusAU = lastMean >= .pi ? axis * (1 + e) : max(r1, r2)
    }

    /// The time of flight decreases monotonically on this branch. Bound
    /// Newton's method to the bracket, falling back to bisection if needed.
    private static func solve(lambda: Double, target: Double) -> Double? {
        let lambdaCubed = lambda * lambda * lambda
        guard target.isFinite, abs(lambda) < 1,
              target > 2.0 / 3 * (1 - lambdaCubed) else { return nil }
        var lower = -1.0
        var upper = 1.0
        var x = 0.0
        for _ in 0..<48 {
            let oneMinusX2 = 1 - x * x
            let y = sqrt(1 - lambda * lambda * oneMinusX2)
            let root = sqrt(oneMinusX2)
            let psi = atan2((y - x * lambda) * root, x * y + lambda * oneMinusX2)
            let time = (psi / root - x + lambda * y) / oneMinusX2
            let error = time - target
            if abs(error) < 1e-12 * target { return x }
            if error > 0 { lower = x } else { upper = x }
            let slope = (3 * time * x - 2 + 2 * lambdaCubed * x / y) / oneMinusX2
            let next = x - error / slope
            x = next > lower && next < upper ? next : (lower + upper) / 2
        }
        return nil
    }
}
