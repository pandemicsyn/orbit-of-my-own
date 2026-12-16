import CoreGraphics
import Foundation
import OrbitalMechanics

/// One radial projection for every body, orbit, transfer and marker. The Sun
/// remains at the focus and angles are preserved even on a narrow window.
struct OrbitMapProjection: Equatable {
    let bounds: CGRect
    let scale: CGFloat
    let outerRadius: CGFloat
    private let radialScale: Double

    init(size: CGSize, outerAU: Double) {
        let side = max(1, min(size.width, size.height))
        bounds = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
        scale = min(1.18, max(0.63, side / 510))
        outerRadius = max(1, side / 2 - 34 * scale)
        radialScale = outerRadius / log1p(3 * max(0.1, outerAU))
    }

    func project(_ position: OrbitalPosition) -> CGPoint {
        let radius = position.radiusAU
        guard radius > 0, radius.isFinite else { return .zero }
        let factor = log1p(3 * radius) * radialScale / radius
        return CGPoint(x: position.xAstronomicalUnits * factor, y: position.yAstronomicalUnits * factor)
    }

    func orbitPath(_ orbit: KeplerOrbit) -> CGPath {
        let path = CGMutablePath()
        for index in 0..<240 {
            let time = Double(orbit.periodSeconds) * Double(index) / 240
            guard let position = OrbitalPositionCalculator.position(for: orbit, atDisplaySeconds: time) else { continue }
            let point = project(position)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// Sample more densely at high curvature and high orbital speed. The exact
/// time parameter is retained so completed track and ship cannot diverge.
struct ProjectedFlight {
    struct Sample {
        let time: Double
        let point: CGPoint
    }

    let samples: [Sample]
    let path: CGPath
    private let projection: OrbitMapProjection
    private let trajectory: TransferTrajectory

    init(trajectory: TransferTrajectory, projection: OrbitMapProjection) {
        self.projection = projection
        self.trajectory = trajectory
        let first = Sample(time: 0, point: projection.project(trajectory.start))
        let last = Sample(time: 1, point: projection.project(trajectory.end))
        let path = CGMutablePath()
        path.move(to: first.point)
        var samples = [first]
        func append(_ start: Sample, _ end: Sample, depth: Int) {
            let time = (start.time + end.time) / 2
            let mid = projection.project(trajectory.position(atProgress: time))
            let deviation = hypot(
                mid.x - (start.point.x + end.point.x) / 2, mid.y - (start.point.y + end.point.y) / 2
            )
            let length = hypot(end.point.x - start.point.x, end.point.y - start.point.y)
            if depth < 14, deviation > 0.18 || length > 5 {
                let sample = Sample(time: time, point: mid)
                append(start, sample, depth: depth + 1)
                append(sample, end, depth: depth + 1)
            } else {
                samples.append(end)
                path.addLine(to: end.point)
            }
        }
        append(first, last, depth: 0)
        self.samples = samples
        self.path = path
    }

    func position(_ time: Double) -> CGPoint {
        projection.project(trajectory.position(atProgress: time))
    }

    func heading(_ time: Double) -> CGFloat {
        // Take the tangent after compression, including at either endpoint.
        let a = position(time - 0.00001)
        let b = position(time + 0.00001)
        return atan2(b.y - a.y, b.x - a.x)
    }
}

/// Try a label's previous location first to avoid side-to-side flicker as
/// bodies move. Keep the names clear of the Sun, ship and other markers.
struct OrbitLabelLayout {
    let bounds: CGRect
    var occupied: [CGRect]

    mutating func place(
        size: CGSize, near center: CGPoint, gap: CGFloat, preferred: inout Int
    ) -> CGPoint? {
        let x = gap + size.width / 2
        let y = gap + size.height / 2
        let offsets = [
            CGPoint(x: x, y: 0), CGPoint(x: -x, y: 0),
            CGPoint(x: 0, y: y), CGPoint(x: 0, y: -y),
            CGPoint(x: x, y: y), CGPoint(x: -x, y: y),
            CGPoint(x: x, y: -y), CGPoint(x: -x, y: -y),
        ]
        for attempt in offsets.indices {
            let index = attempt == 0 ? preferred : (attempt <= preferred ? attempt - 1 : attempt)
            let offset = offsets[index]
            let anchor = CGPoint(x: center.x + offset.x, y: center.y + offset.y)
            let rect = CGRect(
                x: anchor.x - size.width / 2, y: anchor.y - size.height / 2,
                width: size.width, height: size.height
            )
            if bounds.contains(rect), !occupied.contains(where: { $0.intersects(rect) }) {
                occupied.append(rect.insetBy(dx: -2, dy: -1))
                preferred = index
                return anchor
            }
        }
        return nil
    }
}
