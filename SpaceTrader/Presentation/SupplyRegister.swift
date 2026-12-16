import GameCore
import SwiftUI

struct SupplyLink: View {
    let entry: SupplyDecision
    let visit: () -> Void

    var body: some View {
        Button(action: visit) {
            HStack(spacing: 11) {
                Image(systemName: entry.award == nil ? "doc.badge.clock" : "checkmark.seal.fill")
                    .foregroundStyle(entry.award == nil ? PortPalette.brass : PortPalette.good)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.program.title).font(.callout.bold())
                    Text(status).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                }.lineLimit(2).multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }.padding(.vertical, 9).contentShape(Rectangle())
        }
        .buttonStyle(.console).accessibilityIdentifier("wire.supplier." + entry.id)
    }

    private var status: String {
        if let route = entry.route { return route.name + "  ·  Standing contract" }
        if let date = entry.deadline { return "Respond by " + GameTimeText.day(date) }
        return "Decision at your next port call"
    }
}

/// The register remains accessible after the triggering bulletin and receipt
/// have both fallen out of their shorter archives.
struct SupplyRegister: View {
    let store: GameStore
    let request: WireRequest
    @Binding var selected: String?
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                let records = store.state.supplyDecisions
                if records.count > 1 {
                    ForEach(records) { entry in
                        SupplyLink(entry: entry) { selected = entry.id }
                    }
                    DockRule()
                }
                if let entry = records.first(where: { $0.id == selected }) ?? records.first {
                    AwardFiling(store: store, request: request, entry: entry, close: close)
                        .id(entry.id)
                }
            }.frame(maxWidth: 740, alignment: .leading).padding(20)
                .frame(maxWidth: .infinity)
        }
    }
}

struct AwardFiling: View {
    let store: GameStore
    let request: WireRequest
    let entry: SupplyDecision
    let close: () -> Void
    @State private var confirming = false
    @State private var problem: String?

    private var program: SupplyProgram { entry.program }
    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                InstrumentLabel("Supply register  /  " + (entry.award == nil ? "Open" : "Awarded"), tone: PortPalette.brass)
                Spacer()
                Text(GameTimeText.day(entry.announcedAt)).font(.caption.monospaced()).foregroundStyle(PortPalette.secondaryInk)
            }
            Text(program.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Label(entry.headline, systemImage: "antenna.radiowaves.left.and.right")
                .font(.callout).foregroundStyle(PortPalette.instrumentBlue)
            DockRule()
            if let award = entry.award, let route = entry.route {
                decision(award, lane: route)
            } else {
                invitation
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.callout)
                    .foregroundStyle(PortPalette.warning)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .confirmationDialog("Award the contract to \(catalog.portName(program.alternate.origin))?",
                            isPresented: $confirming, titleVisibility: .visible) {
            Button("Award contract", role: .destructive) { submit(.declineSupply(entry.id)) }
        } message: {
            Text("This closes the qualification job. Only \(program.alternate.name) will become a standing route.")
        }
    }

    private var invitation: some View {
        Group {
            Text(program.invitation).font(.body).lineSpacing(3)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    options.frame(minWidth: 270)
                }
                VStack(spacing: 10) { options }
            }
            if let offer = entry.offer {
                WireOrder(store: store, request: request, order: offer, delivered: nil, close: close)
            } else if let deadline = entry.deadline {
                Text("No load can be funded right now. Check again before \(GameTimeText.day(deadline)).")
                    .font(.callout).foregroundStyle(PortPalette.warning)
                Button("Check stock and routes") { submit(.reviewSupply) }
                    .buttonStyle(StationKeyStyle())
                    .disabled(store.state.isTravelling || store.state.orders.active != nil)
            } else {
                Label("Port control will open the tender when your itinerary ends.", systemImage: "clock")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            if !store.state.isTravelling, store.state.orders.active == nil, entry.openedAt != nil {
                Button("Pass and award to \(catalog.portName(program.alternate.origin))") { confirming = true }
                    .buttonStyle(StationKeyStyle())
                    .accessibilityIdentifier("wire.supplier.pass")
            }
        }
    }

    @ViewBuilder private var options: some View {
        laneCard(program.successful, heading: "Deliver on time", tone: PortPalette.good)
        laneCard(program.alternate, heading: "Pass or miss cutoff", tone: PortPalette.keyLight)
    }

    private func laneCard(_ lane: FreightLane, heading: String, tone: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            InstrumentLabel(heading, tone: tone)
            Text(lane.name).font(.headline)
            Text("\(catalog.portName(lane.origin)) → \(catalog.portName(lane.destination))")
                .font(.callout.weight(.medium))
            HStack(spacing: 7) {
                CommodityIcon(id: lane.commodity, size: 24)
                Text("\(lane.quantity) × \(catalog.good(lane.commodity))")
                Spacer(minLength: 4)
                Text(lane.payment.credits).monospacedDigit().foregroundStyle(PortPalette.good)
            }.font(.callout)
            Text("Base pay per future shipment").font(.caption).foregroundStyle(PortPalette.secondaryInk)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(PortPalette.instrument, in: ClippedPlate())
            .overlay { ClippedPlate().stroke(PortPalette.seam) }
    }

    private func decision(_ award: SupplyAward, lane: FreightLane) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            let day = GameTimeText.day(award.at)
            switch award.reason {
            case .qualified:
                Label("Qualified by your delivery on \(day)", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(PortPalette.good).font(.headline)
            case .declined:
                Text("You passed on the delivery. \(catalog.portName(lane.origin)) received the license on \(day).")
            case .expired:
                Text("The deadline passed on \(day). \(catalog.portName(lane.origin)) secured the license.")
            }
            laneCard(lane, heading: "Standing contract", tone: PortPalette.good)
            Text("Look for this job at \(catalog.portName(lane.origin)) when \(catalog.portName(lane.destination)) needs the full load.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            if let offer = entry.offer, let delivery = award.delivery {
                DockRule()
                InstrumentLabel("Qualification receipt", tone: PortPalette.brass)
                WireOrder(store: store, request: request, order: offer, delivered: delivery, close: close)
            }
            if let dock = request.dock, !store.state.isTravelling {
                if dock.port == lane.origin,
                   let job = dock.desk.jobs(to: lane.destination).first(where: { $0.offer.lane.id == lane.id }) {
                    Button("Review current posting") { close(); dock.reviewJob(job.offer) }
                        .buttonStyle(StationKeyStyle(primary: true))
                } else if dock.port != lane.origin {
                    Button("Plot to " + catalog.portName(lane.origin)) {
                        close()
                        dock.plan(PlannerIntent(destination: lane.origin))
                    }.buttonStyle(StationKeyStyle())
                }
            }
        }
    }

    private func submit(_ command: GameCommand) {
        if case .rejected(let reason) = store.send(command) { problem = reason.message }
        else { problem = nil }
    }
}
