import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// Reuse the live transfer chart and its frozen replay. The boarding list
/// stays fixed while comparing burns. Only the final command spends fuel.
struct CabinFlightPanel: View {
    let store: GameStore
    let booking: CabinReservation
    let scheduled: GameTime?
    let quotes: [TransferQuote]
    @Binding var burn: BurnProfile
    @Binding var preview: FlightPreview?
    /// The shared plan this booking belongs to. Its notes block boarding.
    var review: VoyageReview?
    let edit: () -> Void
    @Environment(\.openOrders) private var openOrders
    @State private var failure: String?

    private var capacity: Int {
        store.state.player.boardedShip.flatMap { store.catalog.hulls[$0.hull]?.passengerSeats } ?? booking.seats
    }
    private var departure: GameTime { scheduled ?? store.state.currentTime }
    private var active: TransferQuote? { preview?.quote ?? quotes.first { $0.burnProfile == burn } }

    var body: some View {
        let decision = quoteDecision()
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    header
                    if preview == nil, let review {
                        VoyagePlanPanel(store: store, review: review, compact: true)
                    }
                    profiles
                        .portHint(preview == nil ? active.flatMap {
                            PortHint.reserve($0, fuel: store.state.player.boardedShip?.fuel ?? 0)
                        } : nil)
                    if let arrival = active.map({ GameTime(elapsedSeconds: $0.arrivalElapsedSeconds) }) {
                        let early = DeliveryMargin(arriving: arrival, by: booking.priorityBy)
                        let timely = arrival <= booking.priorityBy
                        let value = decision.forecast?.manifest.fuelValue
                        VStack(spacing: 7) {
                            AccountLine("Base fares", booking.fare.credits)
                            AccountLine(timely ? "Connection bonus" : "Missed bonus",
                                        timely ? booking.bonus.netText : "0 of " + booking.bonus.credits,
                                        color: timely ? PortPalette.good : PortPalette.warning)
                            AccountLine(GameTimeText.day(booking.priorityBy) + " bonus", early.label, color: early.color)
                            if let value, let forecast = decision.forecast {
                                AccountLine("Fuel used · \(forecast.quote.fuelRequired)", (-value).credits)
                                DockRule()
                                AccountLine("Net · \(forecast.ratePerDay.rateText)", forecast.net.netText, color: forecast.net.netColor)
                            }
                        }
                    }
                    CabinList(booking: booking)
                    if let ship = store.state.player.boardedShip, !ship.lots.isEmpty {
                        Text("Your own cargo stays aboard for sale at the destination.").font(.caption)
                    }
                    Text("The party pays on arrival. Miss the final connection and the fare is refunded in full.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    if decision.plan != nil, scheduled == nil, store.state.orders.active == nil {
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
                    let landing = GameTime(elapsedSeconds: active.arrivalElapsedSeconds)
                    let margin = DeliveryMargin(arriving: landing, by: booking.dueAt)
                    VStack(spacing: 3) {
                        AccountLine("ETA · " + GameTimeText.day(landing), margin.label, color: margin.color)
                        AccountLine("Connect by", GameTimeText.deadline(booking.dueAt))
                    }.accessibilityIdentifier("cabin.margin")
                }
                if preview != nil {
                    Button("Return to live plan") { preview = nil }.buttonStyle(StationKeyStyle())
                } else if review?.blocked == true {
                    Text("Resolve the plan notes above before boarding. Nothing has been signed.")
                        .font(.callout).foregroundStyle(PortPalette.warning)
                        .accessibilityIdentifier("cabin.blocked")
                } else if let issue = decision.issue {
                    Text(issue).font(.callout).foregroundStyle(PortPalette.warning)
                    Button("Review passengers", action: edit).buttonStyle(StationKeyStyle())
                } else if let plan = decision.plan {
                    // A refused press explains itself beside the current terms.
                    if let failure {
                        Text(failure).font(.caption).foregroundStyle(PortPalette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("cabin.refused")
                    }
                    action(plan)
                }
            }
            .padding(.horizontal, 15).padding(.vertical, 11).background(PortPalette.deepSteel)
        }
        .background(PortPalette.instrument)
        .foregroundStyle(PortPalette.ink)
        .onChange(of: store.voyageDraft) { failure = nil }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(scheduled == nil ? "BOARD NOW" : "NEXT SHIFT").foregroundStyle(PortPalette.keyLight)
                Spacer()
                Text(GameTimeText.deadline(departure)).foregroundStyle(PortPalette.secondaryInk)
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
                let eta = GameTime(elapsedSeconds: quote.arrivalElapsedSeconds)
                let margin = DeliveryMargin(arriving: eta, by: booking.dueAt)
                Button {
                    burn = quote.burnProfile
                    failure = nil
                } label: {
                    VStack(spacing: 5) {
                        Text(quote.burnProfile.rawValue.capitalized)
                            .font(.subheadline.bold()).foregroundStyle(selected ? PortPalette.keyLight : PortPalette.ink)
                        Text("\(quote.fuelRequired) fuel")
                        Text(GameTimeText.interval(quote.flightDurationSeconds))
                        if quote.withinTank {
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

    /// The captain's choice for other cargo aboard, from the shared plan.
    private var spareCargo: SpareCargoDisposition { store.voyageDraft?.spareCargo ?? .keep }

    /// The engine's own preview, the same one the launch command checks.
    private func quoteDecision() -> (plan: LoadPlan?, forecast: VoyageForecast?, issue: String?) {
        if let preview { return (nil, preview.comparison?.forecasts[preview.quote.burnProfile], nil) }
        do {
            let selection = VoyageSelection(destination: booking.destination, burn: burn, cabin: booking, spareCargo: spareCargo)
            let plan = try store.state.voyagePlan(selection, departing: scheduled, catalog: store.catalog,
                                                  planner: store.transferPlanner)
            var issue: String?
            switch plan.readiness(maximumFuelCost: Int.max) {
            case .needsCredits(let shortfall): issue = "Short \(shortfall.credits) for fuel at the pump before boarding."
            case .beyondTankRange(let fuel): issue = "This burn needs \(fuel) fuel, more than the tank holds."
            case .ready, .needsFuelAuthorization: break
            }
            return (plan, plan.forecast, issue)
        } catch let error as CommandRejection {
            return (nil, nil, error.message)
        } catch {
            return (nil, nil, "Review the current cabin list at the gate.")
        }
    }

    /// The terms the button shows, only while the shared plan is this
    /// booking on this burn, or nil to keep it disabled.
    private func authorize(_ step: GameStore.PlanStep, _ charge: PlanCharge) -> PlanAuthorization? {
        guard preview == nil, let draft = store.voyageDraft, draft.firstLegCabin == booking, draft.burn == burn,
              let shown = store.planAuthorization(step, for: draft, charge: charge),
              shown.selection.cabin == booking, shown.selection.offer == nil else { return nil }
        return shown
    }

    /// Boarding now pays only what the shared plan shows. Boarding later is
    /// approved in Orders with the plan's reserve, limits and cargo choice.
    @ViewBuilder private func action(_ plan: LoadPlan) -> some View {
        let forecast = plan.forecast
        let charge = store.voyageDraft.flatMap { store.planCharge($0) }
        let reserve = max(0, store.voyageDraft?.fuelReserve ?? 0)
        if let scheduled {
            Text("Boards at \(GameTimeText.stamp(scheduled)). Approve it in Orders and it runs then with your reserve and limits. No one boards and nothing is bought before.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("cabin.later")
            Button {
                openOrders(.route(PlannerIntent()))
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "calendar.badge.clock")
                    Text("Review & approve in Orders")
                    Spacer(minLength: 2)
                    Text(forecast.net.netText).monospacedDigit()
                }.lineLimit(1).minimumScaleFactor(0.78)
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 47))
            .disabled(store.state.orders.active != nil)
            .accessibilityIdentifier("cabin.approveLater")
        } else if let charge, !charge.reserveFits {
            Text("A full tank lands with \(charge.bestReserve) fuel on this burn, under your \(reserve)-fuel reserve.")
                .font(.callout).foregroundStyle(PortPalette.warning)
                .accessibilityIdentifier("cabin.underReserve")
            Button("Lower reserve to \(charge.bestReserve) fuel") {
                if let ship = store.voyageDraft?.ship {
                    store.voyage.update(ship, at: store.state.currentTime) { $0.fuelReserve = charge.bestReserve }
                }
            }
            .buttonStyle(StationKeyStyle(primary: true))
            .accessibilityIdentifier("cabin.lowerReserve")
        } else if let charge, charge.fuelUnits > 0 {
            // Fuel is its own explicit purchase. Boarding never buys it.
            let shown = authorize(.fuel, charge)
            Button("Buy \(charge.fuelUnits) fuel · \(charge.fuelCost.credits)") {
                if let shown { failure = store.payForPlan(shown).refusal }
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 44))
            .disabled(shown == nil)
            .accessibilityIdentifier("cabin.buyFuel")
            Text(charge.issue ?? (reserve > 0 ? "Lands with your \(reserve)-fuel reserve. Board after fueling." : "Board after fueling."))
                .font(.caption).foregroundStyle(charge.issue == nil ? PortPalette.secondaryInk : PortPalette.warning)
        } else {
            // Boarding carries exactly these parties, burn and terms.
            let shown = charge.flatMap { authorize(.depart, $0) }
            if let issue = charge?.issue ?? (shown == nil && store.state.orders.active == nil ? "Review the plan above to board." : nil) {
                Text(issue).font(.caption).foregroundStyle(PortPalette.warning)
            }
            Button {
                if let shown { failure = store.departPlan(shown).refusal }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.2.fill")
                    Text("Board & depart now")
                    Spacer(minLength: 2)
                    Text(forecast.net.netText).monospacedDigit()
                }.lineLimit(1).minimumScaleFactor(0.78)
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 47))
            .disabled(store.state.orders.active != nil || shown == nil)
            .accessibilityIdentifier("cabin.confirm")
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

private extension CommandResult {
    /// Why a press was refused, or nil once it went through.
    var refusal: String? { if case .rejected(let problem) = self { problem.message } else { nil } }
}
