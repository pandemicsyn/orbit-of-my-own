import Foundation
import Testing
@testable import OrbitalMechanics

struct OrbitalMechanicsTests {
    private let calculator = DeterministicTransferCalculator()

    @Test
    func circularOrbitPreservesAuthoredParameters() {
        let orbit = CircularOrbit(
            radiusAstronomicalUnits: 2.77,
            periodSeconds: 145_219_680,
            phaseAtEpochRadians: 4.1
        )

        #expect(orbit.radiusAstronomicalUnits == 2.77)
        #expect(orbit.periodSeconds == 145_219_680)
        #expect(orbit.phaseAtEpochRadians == 4.1)
    }

    @Test
    func positionReturnsToEpochAfterOnePeriod() throws {
        let orbit = CircularOrbit(
            radiusAstronomicalUnits: 2.77,
            periodSeconds: 145_219_680,
            phaseAtEpochRadians: 4.1
        )

        let epoch = try #require(OrbitalPositionCalculator.position(
            for: orbit,
            atElapsedSeconds: 0
        ))
        let onePeriod = try #require(OrbitalPositionCalculator.position(
            for: orbit,
            atElapsedSeconds: orbit.periodSeconds
        ))

        #expect(abs(epoch.xAstronomicalUnits - onePeriod.xAstronomicalUnits) < 1e-12)
        #expect(abs(epoch.yAstronomicalUnits - onePeriod.yAstronomicalUnits) < 1e-12)
    }

    @Test
    func positionUsesKnownRadiusAtQuarterPeriod() throws {
        let earth = CircularOrbit(
            radiusAstronomicalUnits: 1,
            periodSeconds: 40,
            phaseAtEpochRadians: 0
        )

        let epoch = try #require(OrbitalPositionCalculator.position(
            for: earth,
            atElapsedSeconds: 0
        ))
        let quarter = try #require(OrbitalPositionCalculator.position(
            for: earth,
            atElapsedSeconds: 10
        ))

        #expect(abs(epoch.xAstronomicalUnits - 1) < 1e-12)
        #expect(abs(epoch.yAstronomicalUnits) < 1e-12)
        #expect(abs(quarter.xAstronomicalUnits) < 1e-12)
        #expect(abs(quarter.yAstronomicalUnits - 1) < 1e-12)
    }

    @Test
    func continuousDisplayAngleInterpolatesFractionalSeconds() throws {
        let orbit = CircularOrbit(
            radiusAstronomicalUnits: 1,
            periodSeconds: 40,
            phaseAtEpochRadians: 0
        )

        let angle = try #require(OrbitalPositionCalculator.angleRadians(
            for: orbit,
            atElapsedSeconds: 5.0
        ))

        #expect(abs(angle - Double.pi / 4) < 1e-12)
        #expect(OrbitalPositionCalculator.angleRadians(
            for: orbit,
            atElapsedSeconds: .infinity
        ) == nil)
    }

    @Test
    func invalidPositionInputReturnsNil() {
        let invalidRadius = CircularOrbit(
            radiusAstronomicalUnits: .nan,
            periodSeconds: 100,
            phaseAtEpochRadians: 0
        )
        let invalidPeriod = CircularOrbit(
            radiusAstronomicalUnits: 1,
            periodSeconds: 0,
            phaseAtEpochRadians: 0
        )

        #expect(OrbitalPositionCalculator.position(
            for: invalidRadius,
            atElapsedSeconds: 0
        ) == nil)
        #expect(OrbitalPositionCalculator.position(
            for: invalidPeriod,
            atElapsedSeconds: 0
        ) == nil)
        #expect(OrbitalPositionCalculator.position(
            for: validEarthMars().origin.orbit,
            atElapsedSeconds: -1
        ) == nil)
    }

    @Test
    func idealEarthMarsHohmannDurationIsAbout259Days() {
        let request = validEarthMars(currentFuel: 100, capacity: 100)
        let quote = calculator.quote(for: request)
        let durationDays = Double(quote.flightDurationSeconds) / 86_400

        #expect(quote.feasibility == .feasible)
        #expect(quote.alignment == .ideal)
        #expect(durationDays > 258)
        #expect(durationDays < 260)
        #expect(quote.fuelRequired == 40)
    }

    @Test
    func authoredCeresMarsStartIsFeasibleForStarterTank() {
        let request = TransferRequest(
            origin: TransferEndpoint(
                id: TransferLocationID(rawValue: "station.ceres-mining-one"),
                orbit: CircularOrbit(
                    radiusAstronomicalUnits: 2.77,
                    periodSeconds: 145_219_680,
                    phaseAtEpochRadians: 4.1
                )
            ),
            destination: TransferEndpoint(
                id: TransferLocationID(rawValue: "station.mars-arcadia-exchange"),
                orbit: CircularOrbit(
                    radiusAstronomicalUnits: 1.524,
                    periodSeconds: 59_355_072,
                    phaseAtEpochRadians: 2.4
                )
            ),
            departureElapsedSeconds: 0,
            currentFuel: 68,
            fuelCapacity: 80,
            burnProfile: .standard
        )

        let quote = calculator.quote(for: request)

        #expect(quote.feasibility == .feasible)
        #expect(quote.alignment == .good)
        #expect(quote.fuelRequired == 44)
        #expect(quote.projectedArrivalFuel == 24)
        #expect(quote.flightDurationSeconds / 86_400 == 577)
    }

    @Test
    func phaseErrorPenalizesFuelAndDuration() {
        let idealRequest = validEarthMars(currentFuel: 200, capacity: 200)
        var poorRequest = idealRequest
        poorRequest.destination.orbit.phaseAtEpochRadians += Double.pi

        let ideal = calculator.quote(for: idealRequest)
        let poor = calculator.quote(for: poorRequest)

        #expect(ideal.alignment == .ideal)
        #expect(poor.alignment == .poor)
        #expect(poor.warnings.contains(.poorAlignment))
        #expect(poor.fuelRequired > ideal.fuelRequired)
        #expect(poor.flightDurationSeconds > ideal.flightDurationSeconds)
        #expect(abs(abs(poor.phaseErrorRadians) - Double.pi) < 1e-10)
    }

    @Test
    func burnProfilesOrderFuelAndFlightTime() {
        let base = validEarthMars(currentFuel: 200, capacity: 200)
        let economy = calculator.quote(for: replacingProfile(in: base, with: .economy))
        let standard = calculator.quote(for: replacingProfile(in: base, with: .standard))
        let express = calculator.quote(for: replacingProfile(in: base, with: .express))

        #expect(economy.fuelRequired < standard.fuelRequired)
        #expect(standard.fuelRequired < express.fuelRequired)
        #expect(economy.flightDurationSeconds > standard.flightDurationSeconds)
        #expect(standard.flightDurationSeconds > express.flightDurationSeconds)
    }

    @Test
    func feasibilityDistinguishesTankCurrentFuelAndFeasible() {
        let tankLimited = calculator.quote(for: validEarthMars(currentFuel: 20, capacity: 20))
        let currentLimited = calculator.quote(for: validEarthMars(currentFuel: 10, capacity: 100))
        let feasible = calculator.quote(for: validEarthMars(currentFuel: 100, capacity: 100))

        #expect(tankLimited.feasibility == .exceedsTankCapacity)
        #expect(currentLimited.feasibility == .insufficientCurrentFuel)
        #expect(feasible.feasibility == .feasible)
    }

    @Test
    func lowArrivalReserveProducesWarningOnlyForFeasibleQuote() {
        let lowReserve = calculator.quote(for: validEarthMars(currentFuel: 45, capacity: 100))
        let insufficient = calculator.quote(for: validEarthMars(currentFuel: 10, capacity: 100))

        #expect(lowReserve.feasibility == .feasible)
        #expect(lowReserve.projectedArrivalFuel == 5)
        #expect(lowReserve.warnings.contains(.lowArrivalFuel))
        #expect(!insufficient.warnings.contains(.lowArrivalFuel))
    }

    @Test
    func bestWindowSearchIsBoundedAndImprovesAlignment() throws {
        var request = validEarthMars(currentFuel: 200, capacity: 200)
        request.destination.orbit.phaseAtEpochRadians += 2.2
        let now = calculator.quote(for: request)
        let bestTime = try #require(now.nextEfficientDepartureElapsedSeconds)

        #expect(bestTime > request.departureElapsedSeconds)
        #expect(bestTime <= request.departureElapsedSeconds + 2_000 * 86_400)

        request.departureElapsedSeconds = bestTime
        let best = calculator.quote(for: request)
        #expect(abs(best.phaseErrorRadians) < abs(now.phaseErrorRadians))
        #expect(best.fuelRequired <= now.fuelRequired)
    }

    @Test
    func sameOrbitAndMalformedInputsAreInvalidWithoutTrapping() {
        var sameOrbit = validEarthMars()
        sameOrbit.destination.orbit = sameOrbit.origin.orbit
        var nonFinite = validEarthMars()
        nonFinite.destination.orbit.phaseAtEpochRadians = .infinity
        var negativeTime = validEarthMars()
        negativeTime.departureElapsedSeconds = -1
        var impossibleFuelState = validEarthMars()
        impossibleFuelState.currentFuel = 81
        impossibleFuelState.fuelCapacity = 80
        var extremeRadius = validEarthMars()
        extremeRadius.destination.orbit.radiusAstronomicalUnits = 1e100

        for request in [
            sameOrbit, nonFinite, negativeTime, impossibleFuelState, extremeRadius,
        ] {
            let quote = calculator.quote(for: request)
            #expect(quote.feasibility == .invalidRequest)
            #expect(quote.flightDurationSeconds == 0)
            #expect(quote.alignment == .unknown)
        }
    }

    @Test
    func nearInt64MaximumTimeReturnsInvalidInsteadOfOverflowing() {
        var request = validEarthMars()
        request.departureElapsedSeconds = Int64.max - 10

        let quote = calculator.quote(for: request)

        #expect(quote.feasibility == .invalidRequest)
        #expect(quote.arrivalElapsedSeconds == request.departureElapsedSeconds)
    }

    @Test
    func longFlightProducesWarning() {
        let origin = TransferEndpoint(
            id: TransferLocationID(rawValue: "station.inner"),
            orbit: CircularOrbit(
                radiusAstronomicalUnits: 1,
                periodSeconds: 31_558_149,
                phaseAtEpochRadians: 0
            )
        )
        let destinationOrbit = CircularOrbit(
            radiusAstronomicalUnits: 20,
            periodSeconds: 2_822_400_000,
            phaseAtEpochRadians: 0
        )
        let destination = TransferEndpoint(
            id: TransferLocationID(rawValue: "station.outer"),
            orbit: destinationOrbit
        )
        let request = TransferRequest(
            origin: origin,
            destination: destination,
            departureElapsedSeconds: 0,
            currentFuel: 1_000,
            fuelCapacity: 1_000,
            burnProfile: .standard
        )

        let quote = calculator.quote(for: request)
        #expect(quote.warnings.contains(.longFlight))
        #expect(quote.flightDurationSeconds > 2 * 365 * 86_400)
    }

    @Test
    func calculatedQuoteIsDeterministicAndCodable() throws {
        let request = validEarthMars(currentFuel: 68, capacity: 80)
        let first = calculator.quote(for: request)
        let second = calculator.quote(for: request)
        let data = try JSONEncoder().encode(first)
        let decoded = try JSONDecoder().decode(TransferQuote.self, from: data)

        #expect(first == second)
        #expect(decoded == first)
        #expect(request.origin.id.rawValue == "station.earth")
    }

    // MARK: - Fixtures

    private func validEarthMars(
        currentFuel: Int = 68,
        capacity: Int = 80
    ) -> TransferRequest {
        let earthPeriod: Int64 = 31_558_149
        let marsPeriod: Int64 = 59_355_072
        let baselineDuration = earthMarsHohmannDurationSeconds()
        let idealMarsPhase = Double.pi
            - 2 * Double.pi / Double(marsPeriod) * baselineDuration

        return TransferRequest(
            origin: TransferEndpoint(
                id: TransferLocationID(rawValue: "station.earth"),
                orbit: CircularOrbit(
                    radiusAstronomicalUnits: 1,
                    periodSeconds: earthPeriod,
                    phaseAtEpochRadians: 0
                )
            ),
            destination: TransferEndpoint(
                id: TransferLocationID(rawValue: "station.mars"),
                orbit: CircularOrbit(
                    radiusAstronomicalUnits: 1.524,
                    periodSeconds: marsPeriod,
                    phaseAtEpochRadians: idealMarsPhase
                )
            ),
            departureElapsedSeconds: 0,
            currentFuel: currentFuel,
            fuelCapacity: capacity,
            burnProfile: .standard
        )
    }

    private func earthMarsHohmannDurationSeconds() -> Double {
        let au = DeterministicTransferCalculator.astronomicalUnitMetres
        let semiMajorAxis = (au + 1.524 * au) / 2
        return Double.pi * sqrt(
            pow(semiMajorAxis, 3)
                / DeterministicTransferCalculator.solarGravitationalParameter
        )
    }

    private func replacingProfile(
        in request: TransferRequest,
        with profile: BurnProfile
    ) -> TransferRequest {
        var copy = request
        copy.burnProfile = profile
        return copy
    }
}
