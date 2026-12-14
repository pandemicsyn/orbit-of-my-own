#if os(macOS) && DOCK_TOUR
import GameCore
import SwiftUI

/// A visual check for new hulls and parts. Each builder system gets a
/// sample alongside a second fitting so overlapping mounts are easy to see.
struct HullSample: Identifiable {
    let model: ShipHullDefinition
    let part: ShipSystem?
    let utility: UtilityFitting?
    let paint: ShipLivery

    var id: String { model.id.rawValue + "/" + (part?.rawValue ?? "factory") }
    var ship: ShipState {
        model.stockShip(id: ShipID(rawValue: "preview." + id), serial: 0, livery: paint)
            .configured(system: part).configured(with: utility)
    }

    static func samples(for model: ShipHullDefinition) -> [HullSample] {
        let stock = HullSample(model: model, part: nil, utility: nil, paint: .factory)
        return [stock] + model.systems.enumerated().map { index, part in
            let even = index.isMultiple(of: 2)
            return HullSample(model: model, part: part, utility: even ? .freightRack : .auxiliaryTank,
                              paint: even ? .ember : .lagoon)
        }
    }
}

struct HullGallery: View {
    let catalog: GameCatalog
    let select: (HullSample) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var guides = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Compare hulls").font(.title2.bold())
                    Text("Choose a ship to try this setup at the current dock.")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                }
                Spacer()
                if guides {
                    Label("Builder", systemImage: "scope").foregroundStyle(PortPalette.brass)
                    Label("Utility", systemImage: "scope").foregroundStyle(PortPalette.instrumentBlue)
                }
                Toggle("Mount guides", isOn: $guides).toggleStyle(.switch)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(18).background(PortPalette.instrument)
            DockRule()
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(catalog.hulls.values.sorted { ($0.price, $0.id.rawValue) < ($1.price, $1.id.rawValue) }) { hull in
                        HullGalleryRow(model: hull, guides: guides, select: select)
                    }
                }
            }
        }
        .frame(width: 954, height: 590)
        .foregroundStyle(PortPalette.ink)
        .background(PortPalette.deepSteel)
        .preferredColorScheme(.dark)
    }
}

struct HullGalleryRow: View {
    let model: ShipHullDefinition
    let guides: Bool
    let select: (HullSample) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    BuilderMark(builder: model.builder).frame(width: 29, height: 20)
                    InstrumentLabel(model.builder.rawValue, tone: model.builder.livery)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(model.displayName).font(.title2.bold())
                    Text(model.role).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                }
                .frame(width: 162, alignment: .leading).padding(.horizontal, 16)
                ForEach(HullSample.samples(for: model)) { sample in
                    let finish = ShipFinish(model, ship: sample.ship)
                    Button { select(sample) } label: {
                        VStack(spacing: 5) {
                            ShipPortrait(finish: finish)
                                .overlay {
                                    if guides {
                                        guide(sample.part.map { model.design.placement(for: $0) } ?? model.design.mount,
                                              color: PortPalette.brass)
                                        guide(model.design.utilityMount, color: PortPalette.instrumentBlue)
                                    }
                                }
                                .frame(width: 232, height: 108)
                            HStack(spacing: 6) {
                                Circle().fill(sample.paint.swatch).frame(width: 8, height: 8)
                                Text(sample.part?.spec.name ?? "Factory").font(.callout.bold())
                                if let fitting = sample.utility {
                                    Text("·  " + fitting.title).foregroundStyle(PortPalette.secondaryInk)
                                }
                            }
                        }
                        .frame(width: 246, height: 150)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel("\(model.displayName), \(sample.paint.title), \(sample.part?.spec.name ?? "Factory"), \(sample.utility?.title ?? "No utility")")
                        .help("Load \(model.displayName) · \(sample.paint.title) at the dock")
                }
            }
            DockRule()
        }
        .background(LinearGradient(colors: [model.builder.livery.opacity(0.07), .clear],
                                   startPoint: .leading, endPoint: .center))
    }

    /// Applied before the frame, so coordinates follow the scaled sprite
    /// including its transparent margin, even for unusually tall hulls.
    private func guide(_ mount: ShipDesign.Mount, color: Color) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width * mount.x, y: size.height * mount.y)
            let half = size.width * mount.width / 2
            var path = Path()
            path.move(to: CGPoint(x: center.x - half, y: center.y))
            path.addLine(to: CGPoint(x: center.x + half, y: center.y))
            for x in [center.x - half, center.x, center.x + half] {
                path.move(to: CGPoint(x: x, y: center.y - 5))
                path.addLine(to: CGPoint(x: x, y: center.y + 5))
            }
            context.stroke(path, with: .color(.black), lineWidth: 3)
            context.stroke(path, with: .color(color), lineWidth: 1.5)
        }.allowsHitTesting(false)
    }
}
#endif
