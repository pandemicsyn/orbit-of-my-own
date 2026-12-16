import Foundation

/// Hohmann benchmark, timed Lambert intercept and integer tank pricing.
/// The search and the departure command use exactly the same flight model.
public struct DeterministicTransferCalculator: TransferQuoting, Sendable {
    public static let astronomicalUnitMetres = 149_597_870_700.0
    public static let solarGravitationalParameter = 1.327_124_400_18e20
    public static let fuelUnitsPerKilometrePerSecond = 7.0
    public static let efficientWindowSearchDays = 2_000
    public static let ionLongHaulDays = 180

    public init() {}

    public func quote(for request: TransferRequest) -> TransferQuote {
        guard !request.origin.id.rawValue.isEmpty, !request.destination.id.rawValue.isEmpty,
              request.origin.id != request.destination.id, request.departureElapsedSeconds >= 0,
              request.fuelCapacity > 0, (0...request.fuelCapacity).contains(request.currentFuel),
              let route = Route(request),
              let flight = route.flight(at: request.departureElapsedSeconds) else {
            return TransferQuote(
                origin: request.origin.id, destination: request.destination.id,
                departureElapsedSeconds: request.departureElapsedSeconds,
                arrivalElapsedSeconds: request.departureElapsedSeconds,
                flightDurationSeconds: 0, fuelRequired: 0, projectedArrivalFuel: max(0, request.currentFuel),
                phaseErrorRadians: 0, alignment: .unknown, burnProfile: request.burnProfile,
                feasibility: .invalidRequest
            )
        }

        let feasibility: TransferFeasibility
        if flight.fuel > request.fuelCapacity {
            feasibility = .exceedsTankCapacity
        } else if flight.fuel > request.currentFuel {
            feasibility = .insufficientCurrentFuel
        } else {
            feasibility = .feasible
        }
        let reserve = max(0, request.currentFuel - flight.fuel)
        let alignment: TransferAlignment = switch abs(flight.error) * 180 / .pi {
        case ...10: .ideal
        case ...35: .good
        case ...60: .fair
        default: .poor
        }
        var warnings: [TransferWarning] = []
        if feasibility == .feasible, Double(reserve) < Double(request.fuelCapacity) * 0.2 {
            warnings.append(.lowArrivalFuel)
        }
        if alignment == .poor { warnings.append(.poorAlignment) }
        let longHaul: Int64 = request.propulsion == .ion ? Int64(Self.ionLongHaulDays) * 86_400 : 63_115_200
        if flight.duration > longHaul { warnings.append(.longFlight) }

        return TransferQuote(
            origin: request.origin.id, destination: request.destination.id,
            departureElapsedSeconds: flight.departure,
            arrivalElapsedSeconds: flight.arrival,
            flightDurationSeconds: flight.duration,
            fuelRequired: flight.fuel,
            projectedArrivalFuel: reserve,
            phaseErrorRadians: flight.error,
            alignment: alignment,
            burnProfile: request.burnProfile,
            warnings: warnings,
            feasibility: feasibility,
            nextEfficientDepartureElapsedSeconds: request.searchForWindow ? route.nextWindow(after: flight)?.departure : nil
        )
    }

    private struct Flight {
        let departure: Int64
        let duration: Int64
        let error: Double
        let unroundedFuel: Double
        var fuel: Int { Int(ceil(unroundedFuel)) }
        var arrival: Int64 { departure + duration }
    }

    /// Precompute the parts shared by every sample in a departure search.
    private struct Route {
        let origin: Ephemeris
        let destination: Ephemeris
        let profile: BurnProfile
        let fuelScale: Double
        let coastBias: Double
        let propulsion: Propulsion
        let hohmannTime: Double
        let hohmannDeltaV: Double

        init?(_ request: TransferRequest) {
            guard let origin = Ephemeris(request.origin.orbit),
                  let destination = Ephemeris(request.destination.orbit) else { return nil }
            self.origin = origin
            self.destination = destination
            guard request.fuelScale.isFinite, request.fuelScale > 0,
                  (-1...1).contains(request.coastBias) else { return nil }
            profile = request.burnProfile
            fuelScale = request.fuelScale
            coastBias = request.coastBias
            propulsion = request.propulsion
            let r1 = origin.ellipse.axis
            let r2 = destination.ellipse.axis
            let axis = (r1 + r2) / 2
            let mu = TransferTrajectory.solarMuAU
            hohmannTime = .pi * sqrt(axis * axis * axis / mu)
            let departure = abs(sqrt(mu * (2 / r1 - 1 / axis)) - sqrt(mu / r1))
            let capture = abs(sqrt(mu / r2) - sqrt(mu * (2 / r2 - 1 / axis)))
            hohmannDeltaV = (departure + capture) * (astronomicalUnitMetres / 1_000)
            guard r1 != r2, hohmannTime.isFinite, hohmannTime > 0,
                  hohmannDeltaV.isFinite, hohmannDeltaV > 0 else { return nil }
        }

        func flight(at departure: Int64) -> Flight? {
            let start = origin.state(at: departure)
            let destinationTime = Double(departure % destination.period)
            let nominalEnd = destination.state(at: destinationTime + hohmannTime)
            let error = OrbitalPositionCalculator.shortestSignedAngle(
                nominalEnd.position.longitude - start.position.longitude - .pi
            )
            let mismatch = (error / .pi) * (error / .pi)
            let seconds = flightTime(
                from: start.position.longitude, at: destinationTime, mismatch: mismatch
            ).rounded()
            guard seconds.isFinite, seconds > 0, seconds < Double(Int64.max) else { return nil }
            // Keep the unassisted transfer as the fuel and window benchmark.
            // A better drive shortens the trip without making the tank larger.
            let (arrival, overflow) = departure.addingReportingOverflow(Int64(seconds))
            guard !overflow, let trajectory = TransferTrajectory(
                start: start, end: destination.state(at: arrival), duration: seconds
            ) else { return nil }

            // Engine calibration keeps off-window burns playable on an 80-unit
            // tank. Charge for the phase miss and compress the additional
            // injection/capture effort to at most 15% of the benchmark.
            let excess = max(0, trajectory.deltaVKilometresPerSecond - hohmannDeltaV)
            let effort = excess / hypot(excess, hohmannDeltaV)
            let engine: Double = switch profile {
            case .economy: 0.75
            case .standard: 1
            case .express: 1.35
            }
            let fuel = hohmannDeltaV * fuelUnitsPerKilometrePerSecond * engine
                * (1 + 0.75 * mismatch + 0.15 * effort * effort) * fuelScale
            guard fuel.isFinite, fuel > 0, ceil(fuel) < Double(Int.max) else { return nil }
            var duration = Int64(seconds)
            if propulsion == .ion {
                let target = destination.state(at: departure).position
                let span = hypot(start.position.xAstronomicalUnits - target.xAstronomicalUnits,
                                 start.position.yAstronomicalUnits - target.yAstronomicalUnits)
                let boosted = ionDays(spanAU: span) * 86_400
                guard boosted.isFinite, boosted < Double(Int64.max) else { return nil }
                duration = Int64(boosted.rounded())
                guard duration <= Int64.max - departure else { return nil }
            }
            return Flight(departure: departure, duration: duration, error: error, unroundedFuel: fuel)
        }

        /// Fictional sustained thrust. Two days for terminal operations, then
        /// time scales with the square root of separation. The existing hull
        /// bias already accounts for load and fitted drive systems. Across
        /// eight AU a packet takes ~6 weeks and a full bulk carrier ~1 year.
        private func ionDays(spanAU: Double) -> Double {
            // The first half point of packet boost has the largest effect.
            // Keep headroom for a sprint drive even on a factory Swift.
            let boost = max(0, -coastBias)
            let daysPerRootAU = (50 + 58 * max(0, coastBias)) / (1 + 3 * boost + 0.8 * min(0.5, boost))
            let throttle: Double = switch profile {
            case .economy: 1.15
            case .standard: 1
            case .express: 0.78
            }
            // Beyond the original network a long continuous ion burn has
            // time to spool up. Keep every existing timetable through the
            // farthest Belt–Jupiter alignment. Longer legs still take longer,
            // with a full ore run to Neptune close to a year on Economy.
            let cruise = spanAU <= 8.6 ? spanAU : 8.6 + 0.65 * log(spanAU / 8.6)
            return 2 + daysPerRootAU * sqrt(cruise) * throttle
        }

        /// Choose a family of three prograde coasts on the same pass. A fixed
        /// time multiplier can make a fast inner planet lap the ship and turn
        /// a nominal intercept into a near-radial plunge. Instead invert the
        /// destination ephemeris for the usable arc and keep all three inside.
        private func flightTime(from longitude: Double, at epoch: Double, mismatch: Double) -> Double {
            let period = Double(destination.period)
            let slower = min(0.22 * hohmannTime, 0.10 * period)
            let faster = min(0.25 * hohmannTime, 0.13 * period)
            let preferred = hohmannTime + mismatch * min(hohmannTime, period) / 4
            let open = destination.meanAnomaly(atLongitude: longitude + .pi / 4)
            let close = destination.meanAnomaly(atLongitude: longitude + 275 * .pi / 180)
            let span = OrbitalPositionCalculator.normalizePositive(close - open) / destination.meanMotion
            let mean = destination.epochMeanAnomaly + (epoch + preferred) * destination.meanMotion
            let sinceOpen = OrbitalPositionCalculator.normalizePositive(mean - open) / destination.meanMotion
            let start = preferred - sinceOpen
            let earliest = max(start, 0.7 * hohmannTime) + faster
            let latest = start + span - slower
            let next = start + period + faster
            let standard: Double
            if latest < earliest || next - preferred < preferred - latest {
                standard = next
            } else {
                standard = min(max(preferred, earliest), latest)
            }
            let nominal: Double = switch profile {
            case .economy: standard + slower
            case .standard: standard
            case .express: standard - faster
            }
            // Pick the coast *before* solving for the moving endpoint. Keep
            // the selected prograde pass and bound the extra arc by longitude.
            guard coastBias != 0 else { return nominal }
            let pass = standard == next ? start + period : start
            if coastBias < 0 {
                let margin = (open - destination.meanAnomaly(atLongitude: longitude + .pi / 6))
                let low = pass - OrbitalPositionCalculator.normalizePositive(margin) / destination.meanMotion
                return max(low, 0.55 * hohmannTime, nominal + coastBias * faster)
            }
            // A long approach to Mercury can dip inside 0.1 AU if the
            // rendezvous sweeps too far past opposition. Shift the whole
            // family together so the three burns cannot collapse to one ETA.
            let margin = destination.meanAnomaly(atLongitude: longitude + 288 * .pi / 180) - close
            let high = pass + span + OrbitalPositionCalculator.normalizePositive(margin) / destination.meanMotion
            let headroom = max(0, high - (standard + slower))
            return nominal + coastBias * min(2 * slower, headroom)
        }

        /// Search one relative cycle plus a little room for eccentricity,
        /// capped at 2,000 days. Refine the best sample to within an hour.
        /// Never recommend waiting for an identical rounded tank charge.
        func nextWindow(after now: Flight) -> Flight? {
            let relativeRate = abs(origin.meanMotion - destination.meanMotion)
            let horizon = min(
                Double(efficientWindowSearchDays * 86_400),
                1.15 * OrbitalPositionCalculator.twoPi / relativeRate
            )
            let limit = min(Int64(horizon), Int64.max - now.departure)
            let hour: Int64 = 3_600
            guard limit > 0, abs(now.error) > 1e-12 else { return nil }
            var best = now
            var earliest = now
            func consider(_ offset: Int64) {
                guard offset > 0, offset <= limit,
                      let candidate = flight(at: now.departure + offset),
                      abs(candidate.error) < abs(now.error) else { return }
                if candidate.unroundedFuel < best.unroundedFuel { best = candidate }
                if candidate.fuel < earliest.fuel || (candidate.fuel == earliest.fuel
                    && candidate.departure < earliest.departure && candidate.arrival <= earliest.arrival) {
                    earliest = candidate
                }
            }
            // Anchor samples to the game's calendar. A moving sample grid
            // makes the very same window wobble as the dock clock ticks.
            var step = max(1, limit / hour / 96) * hour
            let first = step - now.departure % step
            for offset in stride(from: first, through: limit, by: Int(step)) { consider(offset) }
            let nextHour = hour - now.departure % hour
            consider(nextHour)
            consider(limit - (now.departure + limit) % hour)
            while step > hour {
                step = max(1, step / hour / 2) * hour
                let center = max(nextHour, best.departure - now.departure)
                consider(center - step)
                consider(center + step)
            }
            guard best.fuel < now.fuel else { return nil }

            // The rounded price can hold for weeks. Find the leading edge
            // of that window, retaining the earlier option only when it
            // also docks no later. At most 16 steps over 2,000 days.
            if earliest.departure < best.departure, earliest.arrival <= best.arrival {
                best = earliest
            }
            var lowerHour = now.departure / hour
            while best.departure / hour - lowerHour > 1 {
                let middle = lowerHour + (best.departure / hour - lowerHour) / 2
                if let earlier = flight(at: middle * hour), earlier.fuel <= best.fuel,
                   earlier.arrival <= best.arrival, abs(earlier.error) < abs(now.error) {
                    best = earlier
                } else {
                    lowerHour = middle
                }
            }
            return best
        }
    }
}
