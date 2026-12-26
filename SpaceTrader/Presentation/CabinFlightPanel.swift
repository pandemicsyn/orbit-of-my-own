import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// Reuse the live transfer chart and its frozen replay. The boarding list
/// stays fixed while comparing burns. Only the final command spends fuel.
struct CabinFlightPanel: View {
    let store: GameStore
    let booking: CabinReservation
    /// When the plan's leg leaves, as the engine quotes it.
    let departure: GameTime?
    let quotes: [TransferQuote]
    /// The saved plan's first leg on each burn, from the same quote the
    /// fly and approve buttons check. Nil off the plan.
    let leg: (BurnProfile) -> PlanLeg?
    @Binding var burn: BurnProfile
    @Binding var preview: FlightPreview?
    /// The shared plan this booking belongs to. Its notes block boarding.
    var review: VoyageReview?
    let edit: () -> Void
    @Environment(\.openOrders) private var openOrders

    private var capacity: Int {
        store.state.player.boardedShip.flatMap { store.catalog.hulls[$0.hull]?.passengerSeats(on: $0) } ?? booking.seats
    }
    private var leaves: GameTime { departure ?? store.state.currentTime }
    /// A named shift, not the next moment the cabin can leave.
    private var scheduled: Bool { departure.map { $0 > store.state.currentTime } ?? false }
    private var active: TransferQuote? { preview?.quote ?? quotes.first { $0.burnProfile == burn } }
    private var planned: PlanLeg? { leg(preview?.quote.burnProfile ?? burn) }
    /// The quoted landing at the party's port, else the burn's fuel-and-time
    /// preview of the same route; never the dock clock.
    private func landing(_ leg: PlanLeg?, _ quote: TransferQuote?) -> StopCopy.Landing? {
        StopCopy.landing(leg, preview: quote, for: booking)
    }

    var body: some View {
        let planned = planned
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    header
                    if preview == nil, let review {
                        VoyagePlanPanel(store: store, review: review, compact: true)
                    }
                    Text(planned == nil ? "Fuel and time only: this leg can’t be quoted on the plan."
                         : "Each burn quotes this plan with only the burn changed.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    profiles
                        .portHint(preview == nil ? active.flatMap {
                            PortHint.reserve($0, fuel: store.state.player.boardedShip?.fuel ?? 0)
                        } : nil)
                    figures(planned)
                    CabinList(booking: booking)
                    if let ship = store.state.player.boardedShip, !ship.lots.isEmpty {
                        Text("Your own cargo stays aboard for sale at the destination.").font(.caption)
                    }
                    Text("The party pays on arrival. Miss the final connection and the fare is refunded in full.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    if planned?.flies == true, !scheduled, store.state.orders.active == nil {
                        Button {
                            // Orders opens the same shared plan.
                            openOrders(.route(PlannerIntent()))
                        } label: {
                            Label("Add to route orders", systemImage: "calendar.badge.plus")
                                .frame(maxWidth: .infinity, minHeight: 38)
                        }.buttonStyle(.console).foregroundStyle(PortPalette.brass)
                    }
                }
                .padding(16)
            }
            DockRule()
            VStack(spacing: 8) {
                // The exact connection always; its margin only at a landing.
                VStack(spacing: 3) {
                    if let landing = landing(planned, active) {
                        let connection = StopCopy.passengerLines(booking, landing: landing).connection
                        AccountLine(connection.label, connection.value, color: connection.tone.color)
                    }
                    AccountLine("Passengers connect by", GameTimeText.deadline(booking.dueAt))
                }.accessibilityIdentifier("cabin.margin")
                if preview != nil {
                    Button("Return to live plan") { preview = nil }.buttonStyle(StationKeyStyle())
                } else {
                    if let issue = planned?.issue {
                        Text(issue).font(.callout).foregroundStyle(PortPalette.warning)
                        Button("Review passengers", action: edit).buttonStyle(StationKeyStyle())
                    }
                    // The same fly and approve buttons as Flight, on the
                    // shared plan's exact terms.
                    PlanAuthorizeBar(store: store, mode: .flight, openOrders: { openOrders(.desk) })
                }
            }
            .padding(.horizontal, 15).padding(.vertical, 11).background(PortPalette.deepSteel)
        }
        .background(PortPalette.instrument)
        .foregroundStyle(PortPalette.ink)
    }

    /// What the party pays and the bonus window, at the quoted landing or
    /// a labelled preview; with neither, the terms alone. The bonus is
    /// optional: missed reads missed, never late.
    private func figures(_ planned: PlanLeg?) -> some View {
        let at = landing(planned, active)
        return VStack(spacing: 7) {
            if let fares = StopCopy.quotedFares(planned, landing: at) {
                AccountLine("Fares on arrival", fares.credits, color: fares > 0 ? PortPalette.good : PortPalette.warning)
            }
            AccountLine("Base fares", booking.fare.credits)
            if let bonus = StopCopy.passengerLines(booking, landing: at).bonus {
                AccountLine(bonus.label, bonus.value, color: bonus.tone.color)
            }
            // The leg's own money only when it flies as quoted; a flagged or
            // held leg's projection includes pay its terms void. Its net
            // claims a sale only as an estimate, and none under the floor.
            if let planned, let legNet = StopCopy.legNet(planned) {
                if let fuel = planned.fuelUsed { AccountLine("Fuel burned", "\(fuel) units") }
                if planned.fuelCost > 0 { AccountLine("Fuel bought before boarding", (-planned.fuelCost).credits) }
                ForEach(planned.through, id: \.offer.id) { delivery in
                    AccountLine("Signed freight · " + delivery.offer.lane.name, delivery.payment.credits, color: PortPalette.good)
                }
                DockRule()
                let line = legNet.line
                AccountLine(line.label, line.value, color: line.tone.color)
                if let note = legNet.note {
                    Text(note).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cabin.net.note")
                }
            }
        }
        .accessibilityIdentifier("cabin.figures")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(scheduled ? "NEXT SHIFT" : "BOARD NOW").foregroundStyle(PortPalette.keyLight)
                Spacer()
                Text(GameTimeText.deadline(leaves)).foregroundStyle(PortPalette.secondaryInk)
            }
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            HStack(alignment: .center, spacing: 10) {
                if let icon = store.catalog.stations[booking.destination]?.visualIdentity.mapIconAssetName {
                    Image(icon).resizable().interpolation(.none).scaledToFit().frame(width: 45, height: 45)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.catalog.portName(booking.destination)).font(.title2.bold())
                    Text(booking.seatLabel + " · " + booking.baggageLabel)
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                }
                Spacer(minLength: 0)
                CabinLights(filled: booking.seats, seats: capacity)
            }.lineLimit(1).minimumScaleFactor(0.75)
        }
    }

    /// The card reads a connection from a fuel-and-time preview, not the
    /// plan's quote: only where it shows one at all.
    private func previewed(_ quote: TransferQuote, _ quoted: PlanLeg?) -> Bool {
        quoted?.flies != false && quote.withinTank && landing(quoted, quote)?.quoted == false
    }

    private var profiles: some View {
        // Every card keeps the preview row when any reads one, so they stay one height.
        let anyPreview = quotes.contains { previewed($0, leg($0.burnProfile)) }
        return HStack(spacing: 6) {
            ForEach(quotes, id: \.burnProfile) { quote in
                let selected = quote.burnProfile == burn
                // The plan with only this burn changed, as the engine quotes it.
                let quoted = leg(quote.burnProfile)
                let at = landing(quoted, quote)
                let connection = StopCopy.passengerLines(booking, landing: at).connection
                let isPreview = previewed(quote, quoted)
                Button {
                    burn = quote.burnProfile
                } label: {
                    VStack(spacing: 5) {
                        Text(quote.burnProfile.rawValue.capitalized)
                            .font(.subheadline.bold()).foregroundStyle(selected ? PortPalette.keyLight : PortPalette.ink)
                        Text("\(quoted?.fuelUsed ?? quote.fuelRequired) fuel")
                        Text(GameTimeText.interval(quoted?.flightSeconds ?? quote.flightDurationSeconds))
                        if let quoted, !quoted.flies {
                            Text("Can’t fly").foregroundStyle(PortPalette.warning)
                        } else if quote.withinTank {
                            Text(isPreview ? "≈ " + connection.value : connection.value).foregroundStyle(connection.tone.color)
                        } else {
                            Text("Out of range").foregroundStyle(PortPalette.warning)
                        }
                        if anyPreview {
                            Text("preview").foregroundStyle(PortPalette.secondaryInk)
                                .opacity(isPreview ? 1 : 0).accessibilityHidden(!isPreview)
                        }
                    }
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.73)
                    .frame(maxWidth: .infinity).padding(.vertical, 9)
                    .background(selected ? PortPalette.selected : PortPalette.deepSteel, in: ClippedPlate())
                    .overlay(ClippedPlate().stroke(selected ? PortPalette.brass : PortPalette.seam))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.console).disabled(preview != nil)
                .consoleHelp(isPreview ? "Preview: this burn’s fuel and time estimate the connection. The plan can’t quote this burn, so nothing here is priced."
                             : quoted == nil ? "Fuel and time only: the plan can’t quote this burn."
                             : "The plan with only this burn changed, as the engine quotes it.")
                .accessibilityIdentifier("cabin.burn." + quote.burnProfile.rawValue)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

}

/// The gate, ship and receipt all refer to the parties actually signed.
struct CabinList: View {
    let booking: CabinReservation

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(booking.parties) { party in
                HStack(spacing: 9) {
                    PartyPortrait(party: party, side: 37)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(party.lead.name + (party.seats == 1 ? "" : " +\(party.seats - 1)"))
                            .font(.subheadline.bold())
                        Text(party.purpose).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Spacer(minLength: 0)
                    Text(party.fare.credits).font(.caption.monospacedDigit().bold())
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

extension CommandResult {
    /// Why a press was refused, or nil once it went through.
    var refusal: String? { if case .rejected(let problem) = self { problem.message } else { nil } }
}
