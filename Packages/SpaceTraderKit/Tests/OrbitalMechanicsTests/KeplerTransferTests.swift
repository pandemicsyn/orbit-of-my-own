import Foundation
import Testing
@testable import OrbitalMechanics

struct KeplerTransferTests {
    private let calculator = DeterministicTransferCalculator()

    @Test
    func legacyOrbitDecodesAsCircleAndMalformedElementsAreRejected() throws {
        let legacy = Data(#"{"radiusAstronomicalUnits":2,"periodSeconds":40,"phaseAtEpochRadians":1}"#.utf8)
        var orbit = try JSONDecoder().decode(KeplerOrbit.self, from: legacy)
        #expect(orbit.eccentricity == 0)
        #expect(orbit.longitudeOfPerihelionRadians == 0)
        for e in [-0.1, 1, .infinity, .nan] {
            orbit.eccentricity = e
            #expect(OrbitalPositionCalculator.position(for: orbit, atElapsedSeconds: 0) == nil)
        }
        orbit.eccentricity = 0.1
        orbit.longitudeOfPerihelionRadians = .nan
        #expect(OrbitalPositionCalculator.position(for: orbit, atDisplaySeconds: 2.5) == nil)
    }

    @Test
    func ellipsePreservesEpochDirectionAndSweepsFasterNearPerihelion() throws {
        let orbit = KeplerOrbit(
            radiusAstronomicalUnits: 2, periodSeconds: 100, phaseAtEpochRadians: .pi / 3,
            eccentricity: 0.4, longitudeOfPerihelionRadians: .pi / 3
        )
        func position(_ seconds: Double) throws -> OrbitalPosition {
            try #require(OrbitalPositionCalculator.position(for: orbit, atDisplaySeconds: seconds))
        }
        let perihelion = try position(0)
        let aphelion = try position(50)
        #expect(abs(perihelion.longitude - .pi / 3) < 1e-12)
        #expect(abs(perihelion.radiusAU - 1.2) < 1e-12)
        #expect(abs(aphelion.radiusAU - 2.8) < 1e-12)
        #expect(try position(100) == perihelion)
        #expect(try position(0.5).longitude - perihelion.longitude >
                position(50.5).longitude - aphelion.longitude)
        let distant = OrbitalPositionCalculator.position(for: orbit, atElapsedSeconds: Int64.max)
        #expect(try distant == position(Double(Int64.max % orbit.periodSeconds)))
    }

    @Test
    func rotatedOrbitStartsAtAuthoredPhaseAndConservesArealVelocity() throws {
        let orbit = KeplerOrbit(
            radiusAstronomicalUnits: 1.5, periodSeconds: 42_000, phaseAtEpochRadians: 4.3,
            eccentricity: 0.67, longitudeOfPerihelionRadians: 2.1
        )
        let phase = try #require(OrbitalPositionCalculator.angleRadians(for: orbit, atElapsedSeconds: Int64.zero))
        #expect(abs(phase - 4.3) < 1e-12)
        let orbitState = try #require(Ephemeris(orbit))
        let first = orbitState.state(at: Int64.zero)
        for time in stride(from: 0.0, to: 42_000, by: 1234.5) {
            let sample = orbitState.state(at: time)
            #expect(abs(first.position.radiusAU * first.prograde
                        - sample.position.radiusAU * sample.prograde) < 1e-14)
        }
    }

    @Test
    func opposingEndpointsRecoverTheHohmannEllipse() throws {
        let axis = (1.0 + 1.524) / 2
        let time = Double.pi * sqrt(pow(axis, 3) / TransferTrajectory.solarMuAU)
        let marsPeriod: Int64 = 59_355_072
        let earth = KeplerOrbit(radiusAstronomicalUnits: 1, periodSeconds: 31_558_149, phaseAtEpochRadians: 0)
        let mars = KeplerOrbit(
            radiusAstronomicalUnits: 1.524, periodSeconds: marsPeriod,
            phaseAtEpochRadians: .pi - 2 * .pi * time / Double(marsPeriod)
        )
        let flight = try #require(TransferTrajectory(
            from: earth, to: mars, departureElapsedSeconds: 0, arrivalElapsedSeconds: Int64(time.rounded())
        ))
        #expect(abs(flight.deltaVKilometresPerSecond - 5.60) < 0.02)
        #expect(abs(flight.minimumRadiusAU - 1) < 1e-8)
        #expect(abs(flight.maximumRadiusAU - 1.524) < 1e-8)
        let departure = flight.telemetry(atProgress: 0)
        let capture = flight.telemetry(atProgress: 1)
        #expect(abs(departure.speedKMPerSecond - 32.73) < 0.02)
        #expect(abs(capture.speedKMPerSecond - 21.48) < 0.02)
        #expect(abs(departure.radiusAU * departure.speedKMPerSecond
                    - capture.radiusAU * capture.speedKMPerSecond) < 1e-8)
        #expect(flight.position(atProgress: -0.5) == flight.start)
        #expect(flight.position(atProgress: 1.5) == flight.end)
        let half = flight.position(atProgress: 0.5)
        #expect(half.xAstronomicalUnits < -0.4)
        #expect(half.yAstronomicalUnits > 1)
        // True angular speed decreases as the ship heads outward.
        #expect(flight.position(atProgress: 0.1).longitude >
                Double.pi - flight.position(atProgress: 0.9).longitude)
        #expect(TransferTrajectory(from: earth, to: mars, departureElapsedSeconds: 1, arrivalElapsedSeconds: 1) == nil)
    }

    @Test
    func identicalRoundedCostsDoNotAdvertiseAWait() {
        let earth = KeplerOrbit(radiusAstronomicalUnits: 1, periodSeconds: 31_558_149, phaseAtEpochRadians: 0)
        let mars = KeplerOrbit(radiusAstronomicalUnits: 1.524, periodSeconds: 59_355_072, phaseAtEpochRadians: 0.78)
        let quote = calculator.quote(for: TransferRequest(
            origin: .init(id: .init(rawValue: "earth"), orbit: earth),
            destination: .init(id: .init(rawValue: "mars"), orbit: mars),
            departureElapsedSeconds: 0, currentFuel: 70, fuelCapacity: 80, burnProfile: .standard
        ))
        #expect(quote.feasibility == .feasible)
        #expect(quote.nextEfficientDepartureElapsedSeconds == nil)
    }
}
