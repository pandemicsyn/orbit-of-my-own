import Foundation
import OrbitalMechanics
import Testing

struct AsteroidFieldTests {
    private let ceres = KeplerOrbit(radiusAstronomicalUnits: 2.768, periodSeconds: 145_000_000, phaseAtEpochRadians: 1)
    private let jupiter = KeplerOrbit(radiusAstronomicalUnits: 5.204, periodSeconds: 374_335_776, phaseAtEpochRadians: 5,
                                      eccentricity: 0.04839, longitudeOfPerihelionRadians: 0.26)

    @Test func fixedSeedSurvivesPauseScrubAndRecreation() throws {
        let sample = AsteroidField(ceres: ceres)
        let second = AsteroidField(ceres: ceres, jupiter: jupiter)
        #expect(sample.rocks.count == 420)
        #expect(sample.rocks.map(\.orbit) == second.rocks.filter { $0.group == .main }.map(\.orbit))
        #expect(Set(sample.rocks.map(\.orbit.periodSeconds)).count > 400)
        #expect(AsteroidField(ceres: ceres, seed: 42).rocks.first?.orbit != sample.rocks.first?.orbit)
        for rock in sample.rocks {
            let stamp = 9_841_337.25
            let first = try #require(rock.position(at: stamp))
            #expect((1.7...3.7).contains(first.radiusAU))
            #expect(rock.position(at: stamp + 86_400) != first)
            #expect(rock.position(at: stamp) == first)
            #expect(rock.position(at: -1) == nil && rock.position(at: .infinity) == nil)
        }
    }

    @Test func bothTrojanGroupsKeepTheirPlaceThroughManyOrbits() throws {
        let field = AsteroidField(ceres: ceres, jupiter: jupiter)
        for seconds in [0.0, 58_392_000, 43_356_748_800] {
            let giant = try #require(OrbitalPositionCalculator.position(for: jupiter, atDisplaySeconds: seconds))
            for side in [AsteroidField.Group.leading, .trailing] {
                let group = field.rocks.filter { $0.group == side }
                #expect(group.count == 42)
                for rock in group {
                    let point = try #require(rock.position(at: seconds))
                    let angle = (point.longitude - giant.longitude).remainder(dividingBy: 2 * .pi)
                    #expect(abs(angle - (side == .leading ? 1 : -1) * .pi / 3) <= 0.33)
                    #expect(abs(point.radiusAU / giant.radiusAU - 1) < 0.06)
                }
            }
        }
    }
}
