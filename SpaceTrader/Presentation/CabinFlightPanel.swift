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
        store.state.player.boardedShip.flatMap { store.catalog.hulls[$0.hull]?.passengerSeats } ?? booking.seats
    }
    private var leaves: GameTime { departure ?? store.state.currentTime }
    /// A named shift, not the next moment the cabin can leave.
    private var scheduled: Bool { departure.map { $0 > store.state.currentTime } ?? false }
    private var active: TransferQuote? { preview?.quote ?? quotes.first { $0.burnProfile == burn } }
    private var planned: PlanLeg? { leg(preview?.quote.burnProfile ?? burn) }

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
                    if let arrival = planned?.arrival ?? active.map({ GameTime(elapsedSeconds: $0.arrivalElapsedSeconds) }) {
                        let early = DeliveryMargin(arriving: arrival, by: booking.priorityBy)
                        let timely = arrival <= booking.priorityBy
                        VStack(spacing: 7) {
                            if let planned, planned.net != nil {
                                AccountLine("Fares on arrival", planned.fares.credits,
                                            color: planned.fares > 0 ? PortPalette.good : PortPalette.warning)
                            }
                            AccountLine("Base fares", booking.fare.credits)
                            AccountLine(timely ? "Connection bonus" : "Missed bonus",
                                        timely ? booking.bonus.netText : "0 of " + booking.bonus.credits,
                                        color: timely ? PortPalette.good : PortPalette.warning)
                            AccountLine("Passenger bonus · " + GameTimeText.day(booking.priorityBy), early.label, color: early.color)
                            if let planned, let net = planned.net {
                                if let fuel = planned.fuelUsed { AccountLine("Fuel burned", "\(fuel) units") }
                                if planned.fuelCost > 0 { AccountLine("Fuel bought before boarding", (-planned.fuelCost).credits) }
                                ForEach(planned.through, id: \.offer.id) { delivery in
                                    AccountLine("Signed freight · " + delivery.offer.lane.name, delivery.payment.credits, color: PortPalette.good)
                                }
                                DockRule()
                                AccountLine("Leg net · \(planned.ratePerDay?.rateText ?? "")", net.netText, color: net.netColor)
                            }
                        }
                        .accessibilityIdentifier("cabin.figures")
                    }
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
                if let active, active.withinTank {
                    let landing = planned?.arrival ?? GameTime(elapsedSeconds: active.arrivalElapsedSeconds)
                    let margin = DeliveryMargin(arriving: landing, by: booking.dueAt)
                    VStack(spacing: 3) {
                        AccountLine("Passenger connection · ETA " + GameTimeText.day(landing), margin.label, color: margin.color)
                        AccountLine("Passengers connect by", GameTimeText.deadline(booking.dueAt))
                    }.accessibilityIdentifier("cabin.margin")
                }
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

    private var profiles: some View {
        HStack(spacing: 6) {
            ForEach(quotes, id: \.burnProfile) { quote in
                let selected = quote.burnProfile == burn
                // The plan with only this burn changed, as the engine quotes it.
                let quoted = leg(quote.burnProfile)
                let eta = quoted?.arrival ?? GameTime(elapsedSeconds: quote.arrivalElapsedSeconds)
                let margin = DeliveryMargin(arriving: eta, by: booking.dueAt)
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
                            Text(margin.label).foregroundStyle(margin.color)
                        } else {
                            Text("Out of range").foregroundStyle(PortPalette.warning)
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
