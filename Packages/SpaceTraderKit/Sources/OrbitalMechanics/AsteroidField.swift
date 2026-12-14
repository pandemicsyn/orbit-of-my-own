import Foundation

/// Chart-only populations. Rebuild from the catalog on demand, with no
/// simulation ticks, saved particles, markets or collision state.
public struct AsteroidField: Sendable {
    public enum Group: Sendable { case main, leading, trailing }

    public struct Rock: Sendable {
        public let group: Group
        public let orbit: KeplerOrbit
        public let magnitude: Double
        private let path: Ephemeris

        fileprivate init?(_ orbit: KeplerOrbit, group: Group, magnitude: Double) {
            guard let path = Ephemeris(orbit) else { return nil }
            self.orbit = orbit
            self.group = group
            self.magnitude = magnitude
            self.path = path
        }

        public func position(at seconds: Double) -> OrbitalPosition? {
            guard seconds.isFinite, seconds >= 0 else { return nil }
            return path.state(at: seconds).position
        }
    }

    public let rocks: [Rock]

    /// The game uses a stylized sample centered on Ceres. Scale periods
    /// with axis^(3/2) to shear the band rather than rotating one texture.
    /// Optional Trojan groups follow rotated copies of Jupiter's ellipse.
    public init(ceres: KeplerOrbit, jupiter: KeplerOrbit? = nil, seed: UInt64 = 0xCE2E5) {
        guard ceres.isValid else { rocks = []; return }
        var random = seed
        func unit() -> Double {
            random = random &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(random >> 32) / 4_294_967_296
        }
        var sample: [Rock] = []
        for _ in 0..<420 {
            let scale = 0.78 + 0.39 * (unit() * 0.8 + unit() * 0.2)
            guard let period = Int64(exactly: (Double(ceres.periodSeconds) * pow(scale, 1.5)).rounded()) else { continue }
            let orbit = KeplerOrbit(
                radiusAstronomicalUnits: ceres.semiMajorAxisAU * scale, periodSeconds: period,
                phaseAtEpochRadians: 2 * .pi * unit(), eccentricity: 0.012 + 0.075 * unit(),
                longitudeOfPerihelionRadians: 2 * .pi * unit()
            )
            if let rock = Rock(orbit, group: .main, magnitude: pow(unit(), 2)) { sample.append(rock) }
        }
        if let jupiter, jupiter.isValid {
            for side in [-1.0, 1.0] {
                for _ in 0..<42 {
                    let shift = side * .pi / 3 + (unit() + unit() - 1) * 0.33
                    var orbit = jupiter
                    orbit.phaseAtEpochRadians += shift
                    orbit.longitudeOfPerihelionRadians += shift
                    orbit.semiMajorAxisAU *= 0.945 + 0.11 * unit()
                    if let rock = Rock(orbit, group: side < 0 ? .trailing : .leading, magnitude: pow(unit(), 2)) {
                        sample.append(rock)
                    }
                }
            }
        }
        rocks = sample
    }
}
