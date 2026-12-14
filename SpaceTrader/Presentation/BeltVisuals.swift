import GameContent
import GameCore
import SwiftUI

/// Anchor the light and chips to the cutting tip in the source painting,
/// including when a wide cockpit trims the top and bottom of the scene.
struct CutterVista: View {
    let region: BeltRegion
    let working: Bool
    var fast = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.appearsActive) private var visible

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, proxy.size.height * 16 / 9)
            let height = width * 9 / 16
            ZStack {
                Image(region.background)
                    .resizable().interpolation(.high)
                if working && visible && !reduced {
                    TimelineView(.animation(minimumInterval: 1 / 20)) { context in
                        sparks(time: context.date.timeIntervalSinceReferenceDate)
                    }
                    .frame(width: 104, height: 88)
                    .position(x: width * 0.764, y: height * 0.591)
                    .blendMode(.plusLighter)
                }
            }
            .frame(width: width, height: height)
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private func sparks(time: Double) -> some View {
        Canvas { context, _ in
            let flare = 0.32 + 0.11 * sin(time * 13) + 0.14 * sin(time * 7)
            let source = CGPoint(x: 52, y: 44)
            let glow = Gradient(colors: [Color.orange.opacity(flare), .clear])
            context.fill(Path(ellipseIn: CGRect(x: 24, y: 16, width: 56, height: 56)),
                         with: .radialGradient(glow, center: source, startRadius: 0, endRadius: 28))
            for i in 0..<(fast ? 17 : 7) {
                let age = (time * (0.85 + Double(i % 5) * 0.24) + Double(i) * 0.23).truncatingRemainder(dividingBy: 1)
                let theta = -2.3 - Double(i % 6) * 0.28
                let speed = 22 + Double(i % 4) * 7
                let x = source.x + age * cos(theta) * speed
                let y = source.y + age * sin(theta) * speed
                let chip = CGRect(x: x, y: y, width: 2.2 - age, height: 1.2)
                context.fill(Path(chip), with: .color(Color.orange.opacity(1 - age)))
            }
        }
    }
}

struct BeltChart: View {
    let region: BeltRegion
    let name: String
    var run: BeltShift?
    var clock: OrbitalClock?
    var finish: ShipFinish?
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let padding = min(88, max(54, size.width * 0.15))
            let width = max(1, size.width - padding * 2)
            let center = size.height * 0.46
            let rise = min(42, size.height * 0.28)
            ZStack {
                Canvas { context, size in
                    var grid = Path()
                    for x in stride(from: 0.5, to: size.width, by: 32) {
                        grid.move(to: CGPoint(x: x, y: 0))
                        grid.addLine(to: CGPoint(x: x, y: size.height))
                    }
                    for y in stride(from: 0.5, to: size.height, by: 32) {
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    context.stroke(grid, with: .color(PortPalette.seam.opacity(0.32)), lineWidth: 0.65)
                    for side in [-1.0, 1.0] {
                        let ink = side < 0 ? PortPalette.brass : PortPalette.instrumentBlue
                        var arc = Path()
                        arc.move(to: CGPoint(x: padding, y: center))
                        arc.addQuadCurve(to: CGPoint(x: padding + width, y: center),
                                         control: CGPoint(x: size.width / 2, y: center + side * 2 * rise))
                        context.stroke(arc, with: .color(ink.opacity(0.78)),
                                       style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        let x = size.width / 2
                        let y = center + side * rise
                        var arrow = Path()
                        arrow.move(to: CGPoint(x: x - 6 * side, y: y))
                        arrow.addLine(to: CGPoint(x: x + 4 * side, y: y + 4))
                        arrow.addLine(to: CGPoint(x: x + 4 * side, y: y - 4))
                        arrow.closeSubpath()
                        context.fill(arrow, with: .color(ink))
                    }
                }
                marker(AssetManifest.ceresSurface.rawValue, "Ceres", accent: PortPalette.instrumentBlue)
                    .position(x: padding, y: center + 10)
                marker(region.marker, name, accent: PortPalette.brass)
                    .position(x: padding + width, y: center + 10)
                if let run {
                    VStack(spacing: 6) {
                        let outbound = GameTimeText.duration(run.handoff.elapsedSeconds - run.departure.elapsedSeconds)
                        let home = GameTimeText.duration(run.arrival.elapsedSeconds - run.loaded.elapsedSeconds)
                        Text("\(outbound) · \(run.outFuel) fuel").foregroundStyle(PortPalette.keyLight)
                        Text("\(home) · \(run.homeFuel) fuel").foregroundStyle(PortPalette.instrumentBlue)
                    }
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.72)
                    .frame(width: max(82, width - 86))
                    .position(x: size.width / 2, y: center)
                    if let finish, let clock {
                        TimelineView(.animation(minimumInterval: 1 / 30, paused: clock.rate == 0 || reduced)) { _ in
                            let now = reduced ? clock.seconds : clock.current
                            let inbound = now >= Double(run.loaded.elapsedSeconds)
                            let start = Double((inbound ? run.loaded : run.departure).elapsedSeconds)
                            let end = Double((inbound ? run.arrival : run.handoff).elapsedSeconds)
                            let phase = min(1, max(0, (now - start) / max(1, end - start)))
                            let t = inbound ? 1 - phase : phase
                            let sign = inbound ? 1.0 : -1.0
                            let angle = atan2(4 * rise * (2 * t - 1), inbound ? -width : width)
                            let offset = finish.asset == finish.design.mapIcon ? Double.pi / 4 : -0.14
                            ShipPortrait(finish: finish)
                                .frame(width: 36, height: 32)
                                .rotationEffect(.radians(angle + offset))
                                .shadow(color: .black, radius: 3)
                                .position(x: padding + t * width, y: center + sign * 4 * rise * t * (1 - t))
                        }
                    }
                } else {
                    Text("Local corridor").font(.caption.bold()).foregroundStyle(PortPalette.secondaryInk)
                        .position(x: size.width / 2, y: center)
                }
            }
        }
        .background(Color(red: 0.018, green: 0.046, blue: 0.071))
        .clipped()
        .accessibilityElement(children: .combine)
    }

    private func marker(_ asset: String, _ name: String, accent: Color) -> some View {
        VStack(spacing: 5) {
            Image(asset).resizable().interpolation(.none).scaledToFit().frame(width: 56, height: 56)
                .shadow(color: accent.opacity(0.22), radius: 9)
            Text(name).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PortPalette.ink).lineLimit(1).minimumScaleFactor(0.72)
        }
        .frame(width: 108)
    }
}
