import GameCore
import OrbitalMechanics
import SwiftUI

/// The selected burn's figures: departure, arrival, reserve, condition and
/// the plan's own quote for the leg. Reads only; every action stays with
/// the Flight view that owns the plan.
struct FlightReadout: View {
    let store: GameStore
    let plan: TransferQuote
    /// The plan's first leg on this burn, frozen while a preview plays.
    let quoted: PlanLeg?
    let previewing: Bool
    let ship: ShipState?
    /// Local fuel price at the berth, if it sells fuel.
    let fuelPrice: Int?
    /// The first leg's direct job on the terms that can still be signed.
    let offer: FreightOffer?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(previewing ? "Preview only" : quoted.map { $0.departsNow ? "Leaves now" : "Leaves later" } ?? "Leaving now")
                    .font(.headline)
                Spacer()
                Text("\(plan.alignment.rawValue.capitalized) alignment")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(plan.alignment == .poor ? PortPalette.warning : PortPalette.good)
            }
            FlightDetailRow("Departure", GameTimeText.stamp(quoted?.departure ?? GameTime(elapsedSeconds: plan.departureElapsedSeconds)))
            FlightDetailRow("Arrival", GameTimeText.stamp(quoted?.arrival ?? GameTime(elapsedSeconds: plan.arrivalElapsedSeconds)))
            if let fuel = quoted?.arrivalFuel {
                FlightDetailRow("Arrival reserve", "\(fuel) units")
            } else {
                FlightDetailRow("Arrival reserve", plan.withinTank ? "\(plan.projectedArrivalFuel) units" : "—")
            }
            if quoted == nil, let value = fuelValue(plan.fuelRequired) {
                FlightDetailRow("Fuel at local price", "\(value.formatted()) cr")
            }
            if let ship, plan.withinTank {
                let wear = ship.wear(for: plan.burnProfile, duration: plan.arrivalElapsedSeconds - plan.departureElapsedSeconds)
                FlightDetailRow("Arrival condition", "\(ship.condition - wear)%  ·  \(wear) wear")
                if let system = ship.system { FlightDetailRow(system.spec.name, system.spec.effects) }
                if ship.fuelPenalty > 0 { FlightCaution(ship.efficiencyLabel + ". Service available in Hangar.") }
            }
            if let quoted {
                PlanLegDetails(leg: quoted, title: "This leg as planned", offer: offer, catalog: store.catalog)
                if !previewing { MercuryReturnNote(store: store, flight: plan) }
            }
            ForEach(plan.warnings, id: \.self) { warning in
                FlightCaution(warning.message)
            }
            if store.state.player.credits < 500 {
                FlightCaution("Low cash. A sponsored route may be available if you can’t afford fuel after docking.")
            }
        }
        .padding(13)
        .background(PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 9))
    }

    private func fuelValue(_ units: Int) -> Int? {
        guard let price = fuelPrice else { return nil }
        let (credits, overflow) = units.multipliedReportingOverflow(by: price)
        return overflow ? nil : credits
    }
}

/// One leg of the saved plan as the engine quotes it: what it buys, what
/// it is paid on arrival, what stays signed aboard, and its net. Arrival
/// money reads through StopCopy's ArrivalMoney, built on the same LegNet
/// the Cabin and job cards read: scheduled pay only on a leg that flies,
/// a sale only as an estimate, and nothing from a sale below the floor.
struct PlanLegDetails: View {
    let leg: PlanLeg
    let title: String
    /// The first leg's direct job, named beside its payment.
    let offer: FreightOffer?
    let catalog: GameCatalog

    var body: some View {
        let money = StopCopy.arrivalMoney(leg)
        InstrumentLabel(title, tone: PortPalette.keyLight)
        if leg.floorShort {
            FlightCaution("The sale forecast at arrival, after any delivery, misses this stop’s floor. Flown by hand, nothing is sold and the cargo stays aboard. Orders with a retry wait for better bids, then stop for your review. Without a retry, they can’t be approved.")
        } else if let issue = leg.issue {
            FlightCaution(issue)
        } else if leg.waitsOnLimits {
            FlightCaution("This leg’s quoted prices miss its limits. Approved orders would wait for better prices.")
        }
        if leg.fuelCost > 0 { FlightDetailRow("Fuel bought before leaving", leg.fuelCost.credits) }
        ForEach(leg.purchases, id: \.item) { price in
            FlightDetailRow("Buy \(price.quantity) × \(catalog.good(price.item))", price.total.credits)
        }
        if let cap = leg.maximumSpend, cap > 0 {
            FlightDetailRow("Spend before leaving", "\(leg.spend.credits) of \(cap.credits)")
        }
        if money.paysScheduled {
            let throughPaid = leg.through.reduce(0) { $0 + $1.payment }
            let direct = leg.delivery - leg.fares - throughPaid
            if direct > 0, let job = offer {
                FlightDetailRow("Job · \(job.quantity) × \(catalog.good(job.commodity))", PaymentText.paid(direct, base: job.lane.payment))
            }
            ForEach(leg.through, id: \.offer.id) { delivery in
                FlightDetailRow("Signed freight · \(delivery.offer.lane.name)", PaymentText.paid(delivery.payment, base: delivery.offer.lane.payment))
            }
            if leg.fares > 0 { FlightDetailRow("Fares on arrival", leg.fares.credits) }
        }
        if let sale = money.sale {
            FlightDetailRow(sale.label, sale.value, tone: sale.tone)
                .accessibilityIdentifier("flight.leg.sale")
        }
        ForEach(leg.signedOnward.sorted { $0.key.rawValue < $1.key.rawValue }, id: \.key) { item, units in
            FlightDetailRow("Still signed aboard", "\(units) × \(catalog.good(item))")
        }
        ForEach(money.wallet, id: \.label) { line in
            FlightDetailRow(line.label, line.value, tone: line.tone)
        }
        if let net = money.net {
            let line = net.line
            HStack(alignment: .firstTextBaseline) {
                // The title carries the estimate's qualifier: never truncated.
                Text(net.title).font(.callout.bold()).fixedSize()
                    .help(net.note ?? "The engine’s quote for this leg: the same one approval checks. Cargo kept aboard stays at its cost.")
                Spacer(minLength: 6)
                let value = Text(line.value).foregroundStyle(line.tone.color)
                    .font(.system(.headline, design: .monospaced, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                let rate = net.rate.map {
                    Text($0.rateText).font(.caption.weight(.semibold)).foregroundStyle(PortPalette.secondaryInk).lineLimit(1)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) { value; rate }
                    VStack(alignment: .trailing, spacing: 1) { value; rate }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("flight.leg.net")
            // The floor's own caution above already says what a hand flight
            // and orders do; a sale's estimate says it here.
            if case .ifSold = net, let note = net.note {
                Text(note).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("flight.leg.note")
            }
        } else if money.unquoted {
            Text(StopCopy.ArrivalMoney.unquotedNote).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("flight.leg.note")
        }
    }
}

/// The saved plan against the same plan leaving at the next efficient
/// window: two engine quotes, compared figure by figure. Shown only when
/// the engine can quote both. Its buttons report to the Flight view.
struct NextWindowComparison: View {
    /// The plan's first leg as saved.
    let now: PlanLeg
    /// The same leg waiting for the window.
    let waited: PlanLeg
    /// The plan leaves now, rather than at a chosen time.
    let leavesNow: Bool
    let offer: FreightOffer?
    let catalog: GameCatalog
    /// Offer to plan the window: it isn't planned and no party is booked.
    let offersWindow: Bool
    let planWindowDisabled: Bool
    let rehearse: () -> Void
    let planWindow: () -> Void

    var body: some View {
        if let leaves = now.departure, let later = waited.departure, let arrives = now.arrival, let then = waited.arrival {
            let waitTime = later.elapsedSeconds - leaves.elapsedSeconds
            let difference = then.elapsedSeconds - arrives.elapsedSeconds
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Next efficient window").font(.headline)
                    Spacer()
                    Button {
                        rehearse()
                    } label: {
                        Label("Preview", systemImage: "play.circle")
                    }
                    .buttonStyle(.console)
                    .foregroundStyle(PortPalette.brass)
                    .accessibilityLabel("Preview flight at the next window")
                }
                Text(leavesNow ? "This plan, leaving at the window instead of now."
                     : "This plan, leaving at the window instead of its chosen time.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("flight.windowAssumption")
                FlightDetailRow("Wait", waitTime > 0 ? GameTimeText.interval(waitTime) : "None")
                FlightDetailRow("Departure", GameTimeText.stamp(later))
                FlightDetailRow("Arrival", GameTimeText.stamp(then))
                if let timing = MissionTiming(offer, leg: waited) {
                    AccountLine("Delivery margin", timing.margin.label, color: timing.margin.color)
                }
                if difference != 0 {
                    FlightDetailRow("Compared with the plan", "\(GameTimeText.interval(abs(difference))) \(difference > 0 ? "later" : "earlier")")
                }
                if let fuel = waited.fuelUsed, let planned = now.fuelUsed, fuel != planned {
                    FlightDetailRow("Burn", "\(fuel) fuel · \(planned - fuel > 0 ? "\(planned - fuel) less" : "\(fuel - planned) more")")
                }
                if waited.fuelCost != now.fuelCost {
                    FlightDetailRow("Fuel bought", "\(waited.fuelCost.credits) instead of \(now.fuelCost.credits)")
                }
                // Only between two legs that fly: a held leg's pay isn't counted.
                if now.flies, waited.flies, now.delivery > waited.delivery {
                    FlightCaution("Waiting is paid \((now.delivery - waited.delivery).credits) less on arrival.")
                }
                PlanLegDetails(leg: waited, title: "If the plan waits for this window", offer: offer, catalog: catalog)
                Text("Markets and jobs advance while you wait. You’ll stay docked.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                if offersWindow {
                    Button("Plan to leave at this window") { planWindow() }
                        .buttonStyle(StationKeyStyle())
                        .disabled(planWindowDisabled)
                        .accessibilityIdentifier("flight.planWindow")
                        .consoleHelp("Set the first leg to leave at the next efficient window. Nothing is bought or signed until it flies or you approve it.")
                }
            }
            .padding(.horizontal, 2)
        }
    }
}

/// The Economy leg home from Mercury, from where the plan lands there.
private struct MercuryReturnNote: View {
    let store: GameStore
    let flight: TransferQuote

    var body: some View {
        if flight.destination.rawValue == "station.mercury-helios-forge", store.voyageDraft?.stops.count == 1,
           let landed = store.voyageReview()?.quote.stops.first?.projection?.arrival {
            let venus = StationID(rawValue: "station.venus-aerostat-exchange")
            let mercury = StationID(rawValue: flight.destination.rawValue)
            if let route = store.transferPlanner.routes(from: landed, to: venus, catalog: store.catalog, profiles: [.economy]).first {
                let arrived = landed.currentTime.elapsedSeconds
                let wait = max(0, route.departureElapsedSeconds - arrived)
                let fuel = landed.player.boardedShip?.fuel ?? 0
                let units = max(0, route.fuelRequired - fuel)
                let rate = store.catalog.stations[mercury]?.services.propellantUnitPrice ?? 0
                VStack(alignment: .leading, spacing: 6) {
                    Label("Mercury → Venus", systemImage: "arrow.uturn.backward")
                        .font(.callout.bold()).foregroundStyle(PortPalette.brass)
                    Text(wait == 0 ? "Economy can leave as soon as you dock." : "Wait \(GameTimeText.interval(wait)) for Economy. Depart \(GameTimeText.stamp(GameTime(elapsedSeconds: route.departureElapsedSeconds))).")
                    Text("With the hold as this plan lands it · \(route.fuelRequired) fuel for the return. Buy \(units) at Mercury for \((units * rate).credits).")
                }.font(.caption).foregroundStyle(PortPalette.secondaryInk)
            } else {
                FlightCaution("No Economy return to Venus fits this tank, even at the next window.")
            }
        }
    }
}

/// A label and its figure, as the Flight readouts list them.
private struct FlightDetailRow: View {
    let label: String
    let value: String
    /// The figure's tone: plain unless the figure is an estimate or short.
    let tone: StopCopy.Tone

    init(_ label: String, _ value: String, tone: StopCopy.Tone = .plain) {
        self.label = label
        self.value = value
        self.tone = tone
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.caption).foregroundStyle(PortPalette.secondaryInk)
            Spacer(minLength: 0)
            Text(value)
                .font(.system(.callout, design: .monospaced, weight: .semibold))
                .foregroundStyle(tone.color)
                .multilineTextAlignment(.trailing)
        }
    }
}

/// A warning line in Flight.
struct FlightCaution: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
    }
}

private extension TransferWarning {
    var message: String {
        switch self {
        case .lowArrivalFuel: "Arrival reserve is below 20% of tank capacity."
        case .poorAlignment: "Poor alignment increases fuel use."
        case .longFlight: "Over \(ShipWear.longHaulDays) days in flight. Allow for extra hull wear."
        }
    }
}
