import GameCore
import OrbitalMechanics
import SwiftUI

/// The reachable ports as keys beside the chart. A key only reports the
/// pick: the Flight view that owns the plan decides what it does.
struct FlightDestinationStrip: View {
    let catalog: GameCatalog
    let destinations: [StationDefinition]
    /// The port the chart shows now.
    let selected: StationID?
    /// The frozen preview, if one plays: the help names each body's motion.
    let preview: FlightPreview?
    let select: (StationID) -> Void

    var body: some View {
        let ports = destinations
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                ForEach(ports, id: \.id) { destinationKey($0, inline: false) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 5)], spacing: 5) {
                ForEach(ports, id: \.id) { destinationKey($0, inline: true) }
            }
        }
    }

    private func destinationKey(_ station: StationDefinition, inline: Bool) -> some View {
        let selected = station.id == self.selected
        let layout = inline ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(spacing: 4))
        let side: CGFloat = inline ? 22 : 31
        return Button { select(station.id) } label: {
            layout {
                if let icon = station.visualIdentity.mapIconAssetName {
                    Image(icon).resizable().interpolation(.none).scaledToFit()
                        .frame(width: side, height: side)
                }
                Text(catalog.chartName(station.id))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(selected ? PortPalette.brass : PortPalette.ink)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.vertical, 7)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .background(selected ? PortPalette.selected : PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(selected ? PortPalette.brass : PortPalette.seam) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityLabel(station.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(destinationHelp(station))
    }

    private func destinationHelp(_ station: StationDefinition) -> String {
        guard let body = catalog.bodies[station.body] else { return station.displayName }
        let period = body.orbit.periodSeconds
        let interval = period < 2 * 365 * 86_400
            ? "\(Int((Double(period) / 86_400).rounded())) days" : GameTimeText.duration(period)
        let text = "\(station.displayName)\n\(body.displayName) orbits the Sun every \(interval)."
        guard let degrees = preview?.degreesTravelled(by: body.orbit) else { return text }
        let movement = degrees < 0.01 ? "<0.01" : degrees.formatted(.number.precision(.fractionLength(2)))
        return text + "\nOrbital motion during this preview  ·  \(movement)°"
    }
}
