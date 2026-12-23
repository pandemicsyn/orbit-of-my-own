import GameCore
import SwiftUI

/// The same top-left pixel transform drives the picture, its callouts,
/// the room camera and the ruler. Projecting hardware never alters the fit.
struct ShipPlanFrame {
    let scale: CGFloat
    let bounds: CGRect

    init(plan: ShipDesign.Plan, size: CGSize, room: ShipDesign.Room?, cutaway: Bool) {
        let top: CGFloat = 43
        let bottom: CGFloat = cutaway && room == nil ? 51 : 24
        let visible = CGSize(width: max(1, size.width - 36), height: max(1, size.height - top - bottom))
        let center = CGPoint(x: size.width / 2, y: top + visible.height / 2)
        let fit = min(visible.width / plan.width, visible.height / plan.height)
        let focus = CGPoint(x: room?.x ?? plan.width / 2, y: room?.y ?? plan.height / 2)
        if let room {
            // A taller viewport shows more surrounding structure. Keep the
            // same field across wide displays without cutting off the floor.
            scale = max(fit, min(visible.width, visible.height * 2.46) / room.width)
        } else {
            scale = fit
        }
        bounds = CGRect(x: center.x - focus.x * scale, y: center.y - focus.y * scale,
                        width: plan.width * scale, height: plan.height * scale)
    }

    func point(_ room: ShipDesign.Room) -> CGPoint {
        CGPoint(x: bounds.minX + scale * room.x, y: bounds.minY + scale * room.y)
    }
}

struct ShipPlanDrawing: View {
    let hull: ShipHullDefinition
    let plan: ShipDesign.Plan
    let ship: ShipState
    let paint: ShipLivery
    let cutaway: Bool
    @Binding var room: ShipDesign.Room?
    @State private var hoveredRoom: ShipDesign.Room?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.consoleSound) private var console

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let frame = ShipPlanFrame(plan: plan, size: size, room: room, cutaway: cutaway)
            ZStack(alignment: .topLeading) {
                DrawingField(tint: hull.builder.livery)
                ShipPortrait(finish: ShipFinish(hull, ship: ship, paint: paint, cutaway: cutaway),
                             interpolation: room == nil ? .high : .none)
                    .frame(width: frame.bounds.width, height: frame.bounds.height)
                    .shadow(color: room == nil ? .black.opacity(0.48) : .clear, radius: room == nil ? 10 : 0, y: 12)
                    .position(x: frame.bounds.midX, y: frame.bounds.midY)
                    .animation(reduced ? nil : .easeInOut(duration: 0.26), value: room)
                if cutaway, room == nil {
                    callouts(frame: frame, size: size)
                } else if room != nil {
                    Button { console(); room = nil } label: {
                        Color.clear.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Return to full deck")
                    .accessibilityIdentifier("plans.deck.return")
                    .help("Return to the full deck. · Esc")
                    .keyboardShortcut(.cancelAction)
                } else {
                    ruler(pixelsPerMetre: frame.scale * plan.span / CGFloat(plan.metres))
                        .position(x: 72, y: size.height - 19)
                }
            }.frame(width: size.width, height: size.height).clipped()
        }
    }

    private func ruler(pixelsPerMetre: CGFloat) -> some View {
        let metres = [10, 5, 2, 1].first { CGFloat($0) * pixelsPerMetre <= 104 } ?? 1
        let width = CGFloat(metres) * pixelsPerMetre
        return HStack(spacing: 7) {
            Canvas { context, size in
                var ticks = Path()
                ticks.move(to: CGPoint(x: 0, y: 5))
                ticks.addLine(to: CGPoint(x: size.width, y: 5))
                for i in 0...metres {
                    let x = size.width * CGFloat(i) / CGFloat(metres)
                    ticks.move(to: CGPoint(x: x, y: 5))
                    ticks.addLine(to: CGPoint(x: x, y: i == 0 || i == metres ? 0 : 2))
                }
                context.stroke(ticks, with: .color(PortPalette.secondaryInk), lineWidth: 1.5)
            }.frame(width: width, height: 6)
            Text("\(metres) m").font(.system(size: 10, weight: .semibold, design: .monospaced))
        }.fixedSize().foregroundStyle(PortPalette.secondaryInk)
    }

    /// Keep the targets separate even on a multi-storey bridge, where
    /// several rooms occupy almost the same horizontal pixel coordinate.
    @ViewBuilder private func callouts(frame: ShipPlanFrame, size: CGSize) -> some View {
        let rooms = plan.rooms
        let interval = min(125, size.width / CGFloat(max(1, rooms.count)))
        let positions = rooms.map { frame.point($0) }
        let hit: (CGPoint) -> ShipDesign.Room? = { point in
            let distance = { (p: CGPoint) in hypot(point.x - p.x, point.y - p.y) }
            guard let index = positions.indices.min(by: { distance(positions[$0]) < distance(positions[$1]) }),
                  distance(positions[index]) < max(24, frame.bounds.width * 0.065) else { return nil }
            return rooms[index]
        }
        let center = positions.map(\.x).reduce(0, +) / CGFloat(max(1, rooms.count))
        let radius = interval * CGFloat(rooms.count) / 2
        let left = min(size.width - radius, max(radius, center)) - radius
        let y = size.height - 26
        ForEach(rooms.indices, id: \.self) { index in
            let start = positions[index]
            let lit = hoveredRoom == rooms[index]
            let x = left + interval * (CGFloat(index) + 0.5)
            Canvas { context, _ in
                var leader = Path()
                leader.move(to: start)
                leader.addLine(to: CGPoint(x: start.x, y: min(start.y + 18, y - 27)))
                leader.addLine(to: CGPoint(x: x, y: y - 21))
                leader.addLine(to: CGPoint(x: x, y: y))
                context.stroke(leader, with: .color(.black.opacity(0.86)), lineWidth: 3)
                context.stroke(leader, with: .color(lit ? PortPalette.instrumentBlue : PortPalette.keyLight.opacity(0.84)),
                               lineWidth: lit ? 2 : 1)
                let dot = Path(ellipseIn: CGRect(x: start.x - 3.5, y: start.y - 3.5, width: 7, height: 7))
                context.stroke(dot, with: .color(.black), lineWidth: 2)
                context.fill(dot, with: .color(PortPalette.keyLight))
            }.allowsHitTesting(false)
            Button { console(); room = rooms[index] } label: {
                Text("\(index + 1)").font(.system(.callout, design: .monospaced, weight: .bold))
                    .frame(width: 27, height: 27)
                    .foregroundStyle(lit ? PortPalette.actionInk : PortPalette.keyLight)
                    .background(lit ? PortPalette.instrumentBlue : PortPalette.deepSteel, in: Circle())
                    .overlay { Circle().stroke(PortPalette.brass.opacity(0.82)) }
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .position(x: x, y: y)
            .accessibilityLabel("Inspect \(rooms[index].title)")
            .consoleHelp("Zoom in on \(rooms[index].title).")
        }
        // Small or vertically stacked rooms still have independent 44 pt
        // callouts. A tap on the drawing itself chooses the nearest center.
        Color.clear.frame(height: max(1, y - 23)).contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let point) = phase { hoveredRoom = hit(point) }
                else { hoveredRoom = nil }
            }
            .onDisappear { hoveredRoom = nil }
            .help(hoveredRoom.map { "Zoom in on \($0.title)." } ?? "Choose a numbered room to inspect it.")
            .onTapGesture { point in
                if let target = hit(point) {
                    console()
                    room = target
                }
            }.accessibilityHidden(true)
    }
}

private struct DrawingField: View {
    let tint: Color

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let sky = Gradient(colors: [tint.opacity(0.16), PortPalette.deepSteel.opacity(0)])
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .radialGradient(sky, center: center, startRadius: 0, endRadius: size.width * 0.6))
            var grid = Path()
            for x in stride(from: center.x.truncatingRemainder(dividingBy: 32), through: size.width, by: 32) {
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: center.y.truncatingRemainder(dividingBy: 32), through: size.height, by: 32) {
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(PortPalette.instrumentBlue.opacity(0.086)), lineWidth: 0.75)
        }.background(PortPalette.deepSteel).accessibilityHidden(true)
    }
}

struct ShipBuildGrid: View {
    let hull: ShipHullDefinition
    let ship: ShipState
    let paint: ShipLivery
    let selected: ShipPlanFit
    let choose: (ShipPlanFit) -> Void

    var body: some View {
        GeometryReader { proxy in
            let builds = ShipPlanFit.builds(hull)
            let columns = proxy.size.width < 580 ? 2 : 3
            let rows = (builds.count + columns - 1) / columns
            let expanded = columns == 3 && proxy.size.height > proxy.size.width
            let overview = expanded ? min(proxy.size.height * 0.32, proxy.size.width * 0.39) : 0
            let height = max(122, (proxy.size.height - overview - 30 - CGFloat(rows - 1) * 9) / CGFloat(rows))
            ScrollView {
                if expanded {
                    ShipPortrait(finish: ShipFinish(hull, ship: selected.applying(to: ship), paint: paint))
                        .padding(.horizontal, 15).padding(.top, 29).padding(.bottom, 7)
                        .frame(maxWidth: .infinity).frame(height: overview)
                        .background(DrawingField(tint: hull.builder.livery))
                        .overlay(alignment: .topLeading) { InstrumentLabel(selected.name).padding(12) }
                        .overlay(alignment: .bottom) { DockRule() }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: columns), spacing: 9) {
                    ForEach(builds, id: \.self) { fit in
                        let draft = fit.applying(to: ship)
                        let active = selected == fit
                        Button { choose(fit) } label: {
                            VStack(spacing: 3) {
                                Text(fit.name).font(.headline).lineLimit(1).minimumScaleFactor(0.68)
                                    .foregroundStyle(active ? PortPalette.keyLight : PortPalette.ink)
                                ShipPortrait(finish: ShipFinish(hull, ship: draft, paint: paint), maxWidth: 700)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                InstrumentLabel("\(draft.cargoCapacity) hold  /  \(draft.fuelCapacity) tank")
                                    .lineLimit(1).minimumScaleFactor(0.74)
                            }
                            .padding(10).frame(maxWidth: .infinity).frame(height: height)
                            .background(active ? PortPalette.selected : PortPalette.deepSteel, in: ClippedPlate(cut: 8))
                            .overlay { ClippedPlate(cut: 8).stroke(active ? PortPalette.brass : PortPalette.seam) }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.console)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityHint("View exterior")
                    }
                }.padding(15)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }
}

struct FleetScale: View {
    let fleet: [ShipHullDefinition]
    let selected: ShipHullID
    let choose: (ShipHullID) -> Void

    var body: some View {
        let sorted = fleet.sorted { ($0.design.plan?.metres ?? 0) < ($1.design.plan?.metres ?? 0) }
        let longest = sorted.compactMap { $0.design.plan }.map { $0.frameMetres }.max() ?? 1
        return GeometryReader { proxy in
            let label: CGFloat = proxy.size.width < 570 ? 90 : 157
            let available = max(1, proxy.size.width - label - 78)
            let scale = min(9.5, available / longest)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(sorted) { hull in
                            if let plan = hull.design.plan {
                                let width = plan.frameMetres * scale
                                let active = hull.id == selected
                                Button { choose(hull.id) } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(hull.displayName).font(.headline)
                                                .foregroundStyle(active ? PortPalette.keyLight : PortPalette.ink)
                                            InstrumentLabel("≈ \(plan.metres) m", tone: hull.builder.livery)
                                            if label > 100 {
                                                Text(hull.role).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                                            }
                                        }.frame(width: label, alignment: .leading)
                                        ShipPortrait(finish: ShipFinish(hull, ship: nil), maxWidth: 1400)
                                            .frame(width: width, height: width * plan.height / plan.width)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right").font(.caption)
                                            .foregroundStyle(PortPalette.secondaryInk)
                                    }
                                    .padding(.horizontal, 13).padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, minHeight: 68)
                                    .background(active ? PortPalette.selected.opacity(0.74) : .clear)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.console).id(hull.id)
                                .accessibilityAddTraits(active ? .isSelected : [])
                                DockRule()
                            }
                        }
                    }
                }
                .background(DrawingField(tint: PortPalette.instrumentBlue))
                .onAppear { scroll.scrollTo(selected, anchor: .center) }
            }
        }
    }
}

private extension ShipDesign.Plan {
    /// Art has a variable amount of space beyond the bow and the engines.
    /// Calibrate using visible steel so two equal lengths really match.
    var frameMetres: CGFloat { CGFloat(metres) * width / span }
}
