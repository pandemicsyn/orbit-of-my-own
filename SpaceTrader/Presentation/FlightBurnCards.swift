import GameCore
import OrbitalMechanics
import SwiftUI

/// One card per burn: the saved plan quoted with only the first leg's burn
/// changed. A card only reports the pick: the Flight view that owns the
/// plan, the suggestion and the preview decides what it changes.
struct FlightBurnCards: View {
    let plans: [TransferQuote]
    let burn: BurnProfile
    /// The plan's first leg on each burn, from the same quote the fly and
    /// approve buttons check. Nil off the plan.
    let leg: (BurnProfile) -> PlanLeg?
    /// The first leg's direct job on the terms that can still be signed.
    let offer: FreightOffer?
    let ship: ShipState?
    /// The plan was made at this berth, so each card quotes it.
    let here: Bool
    let disabled: Bool
    let choose: (TransferQuote) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Burn profile").font(.headline)
                Spacer()
                if let ship {
                    Label("\(ship.fuel) / \(ship.fuelCapacity) fuel", systemImage: "fuelpump.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(PortPalette.secondaryInk)
                }
            }
            // Name what each card assumes.
            Text(here ? "Each burn quotes this plan with only the first leg’s burn changed: same work, purchases, timing and later stops."
                 : "Fuel and time only. Plan the route to see its earnings.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("flight.burnAssumption")
            HStack(spacing: 6) {
                ForEach(plans, id: \.burnProfile) { option in card(option) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(_ option: TransferQuote) -> some View {
        let selected = option.burnProfile == burn
        let quoted = leg(option.burnProfile)
        return Button {
            choose(option)
        } label: {
            VStack(spacing: 5) {
                Text(option.burnProfile.rawValue.capitalized)
                    .font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(selected ? PortPalette.brass : PortPalette.ink)
                Text("\(quoted?.fuelUsed ?? option.fuelRequired) fuel")
                    .font(.system(.body, design: .monospaced, weight: .bold))
                    .foregroundStyle(option.withinTank ? PortPalette.ink : PortPalette.warning)
                Text(GameTimeText.interval(quoted?.flightSeconds ?? option.flightDurationSeconds))
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                if let timing = MissionTiming(offer, leg: quoted) {
                    Text(timing.openAtDeparture ? timing.margin.label : "Job closed")
                        .font(.system(.caption, design: .monospaced, weight: .semibold))
                        .foregroundStyle(timing.openAtDeparture ? timing.margin.color : PortPalette.warning)
                        .lineLimit(1).minimumScaleFactor(0.72)
                        .accessibilityLabel("Delivery deadline")
                        .accessibilityValue(timing.openAtDeparture ? timing.margin.label : "Job closed")
                }
                // The same reading as the Cabin and job cards: a plain net
                // and rate only for scheduled pay, a sale only as an
                // estimate, and none under the floor.
                if let legNet = StopCopy.legNet(quoted) {
                    let reading = legNet.card
                    Text(reading.value)
                        .font(.system(.caption, design: .monospaced, weight: .bold))
                        .foregroundStyle(reading.tone.color)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Text(reading.label)
                        .font(.caption2).foregroundStyle(legNet == .belowFloor ? PortPalette.warning : PortPalette.secondaryInk)
                        .lineLimit(1).minimumScaleFactor(0.75)
                } else if quoted != nil {
                    Text("Can’t fly").font(.caption).foregroundStyle(PortPalette.warning)
                } else {
                    Text(option.withinTank ? "—" : "Out of range")
                        .font(.caption).foregroundStyle(option.withinTank ? PortPalette.secondaryInk : PortPalette.warning)
                }
            }
            // Every card takes the tallest card's height, so the row stays even.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.vertical, 10)
            .background(selected ? PortPalette.selected : PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(selected ? PortPalette.brass : PortPalette.seam) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .disabled(disabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("flight.\(option.burnProfile.rawValue)")
        .consoleHelp(quoted?.issue ?? StopCopy.legNet(quoted)?.note.map { $0 + " Compare this burn on the saved plan. You stay docked." }
            ?? (option.withinTank ? "Compare this burn on the saved plan. You stay docked." : "Even a full tank cannot cover this burn. Compare a slower burn or a later window."))
    }
}
