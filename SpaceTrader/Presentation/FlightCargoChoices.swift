import GameCore
import OrbitalMechanics
import SwiftUI

/// Jobs this berth could add to the first leg with cargo aboard or planned
/// to buy here, each priced as the plan with that job, then the purchases
/// the plan makes. A choice only reports the pick: the Flight view that
/// owns the plan decides what it changes.
struct FlightCargoChoices: View {
    let store: GameStore
    /// The saved plan, when it was made at this berth.
    let draft: VoyageDraft?
    let ship: ShipState?
    let destination: StationID?
    /// The first leg's direct job on the terms that can still be signed.
    let offer: FreightOffer?
    /// Goods the first leg buys here.
    let goods: [PurchaseLimit]
    /// The plan's first leg exactly as the engine quotes it for approval.
    let planLeg: PlanLeg?
    /// A job (or none) picked for the first leg of the plan it was drawn on.
    let pick: (FreightOffer?, VoyageDraft) -> Void
    let removePurchase: (CommodityID) -> Void

    var body: some View {
        if let ship, let draft {
            let planned = goods.reduce(into: ship.freeCargo) { $0[$1.item, default: 0] += $1.quantity }
            let jobs = store.state.board.offers.filter {
                $0.origin == store.state.player.currentStation && $0.destination == destination &&
                $0.lane.accepts(store.catalog.hulls[ship.hull]) &&
                $0.isOpen(at: store.state.currentTime) && planned[$0.commodity, default: 0] >= $0.quantity
            }
            if !jobs.isEmpty || offer != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Each choice quotes this plan with that job on the first leg.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    let layout = jobs.count > 1 ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 7))
                    layout {
                        saleChoice(nil, draft: draft)
                        ForEach(jobs) { job in saleChoice(job, draft: draft) }
                    }
                    if let offer {
                        if !jobs.contains(offer) {
                            FlightCaution("The selected job is no longer open. Choose current terms before departure.")
                        } else {
                            CampaignTerms(offer: offer, state: store.state, catalog: store.catalog)
                            FreightPostingLine(offer: offer)
                            AccountLine("Deliver by", GameTimeText.deadline(offer.dueAt))
                            // The engine's tiers at the quoted landing; a posting closed at
                            // launch, or a leg with no quoted landing, shows terms only.
                            let timing = MissionTiming(offer, leg: planLeg)
                            ForEach(StopCopy.bonusWindows(offer, eta: timing?.openAtDeparture == true ? timing?.arrival : nil),
                                    id: \.label) { bonusLine($0) }
                        }
                    }
                }
            }
        }
        if !goods.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(goods.count == 1 ? "Planned purchase" : "Planned purchases").font(.callout.bold())
                    VoyageStatusTag(status: .proposed)
                    Spacer()
                }
                ForEach(goods, id: \.item) { limit in
                    HStack {
                        CargoName(item: limit.item, catalog: store.catalog, quantity: limit.quantity)
                        Spacer()
                        Button("Remove") { removePurchase(limit.item) }
                            .buttonStyle(.console).foregroundStyle(PortPalette.brass)
                            .accessibilityIdentifier("flight.removeLoad." + limit.item.rawValue)
                            .consoleHelp("Remove this purchase. Other purchases and any job stay in your plan.")
                    }
                    if let held = ship?.freeCargo[limit.item], held > 0 {
                        AccountLine("Already aboard", "\(held) × \(store.catalog.good(limit.item))")
                    }
                    if let price = planLeg?.purchases.first(where: { $0.item == limit.item }) {
                        AccountLine("Quoted now", "\(price.quantity) for \(price.total.credits)")
                    }
                }
            }.padding(12).background(PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    /// One bonus tier: its amount and exact cutoff, and at a quoted landing
    /// whether it is earned, a fallback, or missed. Never "late".
    private func bonusLine(_ window: StopCopy.Window) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                // The terms wrap; the reading never truncates.
                Text(window.label).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let reading = StopCopy.reading(window.margin, window.kind) {
                    Text(reading.text).fontWeight(.bold).foregroundStyle(reading.tone.color).fixedSize()
                }
            }
            if let cutoff = window.cutoff { Text("by " + GameTimeText.deadline(cutoff)).lineLimit(1).minimumScaleFactor(0.8) }
        }
        .font(.system(.caption, design: .monospaced)).foregroundStyle(PortPalette.secondaryInk)
        .accessibilityElement(children: .combine)
    }

    private func saleChoice(_ job: FreightOffer?, draft: VoyageDraft) -> some View {
        let selected = job == offer
        // The job moves to the first leg's direct slot, as adopting it does.
        let quoted = selected ? planLeg : store.forecasts.firstLeg(of: draft.itinerary) { stop in
            stop.through.removeAll { $0.id == job?.id }
            stop.offer = job
        }
        return Button {
            pick(job, draft)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? PortPalette.brass : PortPalette.secondaryInk)
                    // What is hauled never truncates. The lane name may.
                    Text(job.map { "\($0.quantity) × \(store.catalog.good($0.commodity))" } ?? "No job on this leg")
                        .font(.callout.bold()).fixedSize()
                }
                if let job {
                    Text(job.lane.name).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .lineLimit(1).truncationMode(.tail)
                }
                if let quoted, let net = quoted.net, quoted.flies {
                    Text("\(net.netText) leg net" + (quoted.floorShort ? " · sale below floor" : ""))
                        .font(.system(.caption, design: .monospaced, weight: .bold))
                        .foregroundStyle(quoted.floorShort ? PortPalette.warning : net.netColor)
                } else {
                    Text("Unavailable").font(.caption).foregroundStyle(PortPalette.warning)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? PortPalette.selected : PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(selected ? PortPalette.brass : PortPalette.seam) }
            .contentShape(Rectangle())
        }.buttonStyle(.console).accessibilityAddTraits(selected ? .isSelected : [])
            .consoleHelp(quoted?.issue ?? "Quoted as this plan with this job on the first leg.")
    }
}

/// Public parties flying with the job on the same crossing. Each keeps its
/// own fare, bonus and connection deadline.
struct FlightPartySummary: View {
    let cabin: CabinReservation
    /// The plan's first leg as quoted, for the arrival and fares.
    let planLeg: PlanLeg?
    /// A job flies on the same crossing.
    let withJob: Bool
    /// The dock clock. Never stands in for an arrival the plan can't quote.
    let now: GameTime

    var body: some View {
        // Only a quoted landing at the party's own port prices or times them.
        let landing = StopCopy.landing(planLeg, preview: nil, for: cabin)
        let lines = StopCopy.passengerLines(cabin, landing: landing)
        VStack(alignment: .leading, spacing: 6) {
            InstrumentLabel(withJob ? "Passengers · same crossing" : "Passengers", tone: PortPalette.keyLight)
            CabinList(booking: cabin)
            // Fares only where the engine priced this landing; a flagged stop has none.
            if let fares = StopCopy.quotedFares(planLeg, landing: landing) {
                AccountLine("Fares at arrival", fares.credits, color: fares > 0 ? PortPalette.good : PortPalette.warning)
            } else {
                AccountLine("Base fares", cabin.fare.credits)
            }
            if let bonus = lines.bonus { AccountLine(bonus.label, bonus.value, color: bonus.tone.color) }
            AccountLine(lines.connection.label, lines.connection.value, color: lines.connection.tone.color)
            if landing != nil { AccountLine("Connect by", GameTimeText.deadline(cabin.dueAt)) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("flight.passengers")
    }
}
