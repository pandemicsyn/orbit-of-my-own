import GameContent
import GameCore
import SwiftUI

/// Leave port control on the arrival frequency only for the actual landing.
/// A parked hull's old receipt can be reviewed without replaying a hail.
struct ArrivalHail: View {
    let dock: Dock
    let report: ArrivalReport
    let condensed: Bool
    @Environment(\.openOrders) private var orders
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var stopped: Bool {
        guard let last = dock.state.orders.lastReport?.last else { return false }
        return last.kind == .stopped && last.date == report.receipt.journey.arrivesAt
    }

    private var status: String {
        let receipt = report.receipt
        if stopped { return "Orders on hold. Check the dispatch log before departure." }
        let signed = receipt.throughDeliveries.map {
            " Signed freight paid · \($0.offer.lane.name) · " + PaymentText.paid($0.payment, base: $0.offer.lane.payment) + "."
        }.joined()
        if receipt.manifest.isCombined, let job = receipt.manifest.contract, let cabin = receipt.manifest.passengers?.booking {
            // Each commitment settles on its own terms.
            let delivery = receipt.contractLate ? "\(job.lane.name) missed its deadline; cargo still aboard."
                : "\(job.lane.name) delivered · \(receipt.freightPayment.credits)."
            let party = receipt.passengersLate ? "Passengers missed the connection; fares refunded."
                : "\(cabin.seatLabel) disembarked · \(receipt.passengerFare.credits) in fares."
            return delivery + " " + party + signed
        }
        if receipt.late {
            return (receipt.manifest.passengers == nil
                ? "The contract expired. Your cargo is still aboard."
                : "Your passengers missed the connection. Fares refunded.") + signed
        }
        if let response = receipt.response, response.daysSaved > 0 {
            return "Your delivery brought recovery forward by \(response.daysSaved) days."
        }
        if let booking = receipt.manifest.passengers?.booking {
            let bonus = receipt.passengerFare > booking.fare ? " Early arrival bonus paid." : ""
            return "\(booking.seatLabel) disembarked.\(bonus)\(signed)"
        }
        if let passenger = receipt.manifest.passenger {
            return "\(passenger.name) has checked in. We’ve transferred the \(receipt.passengerFare.credits) fare.\(signed)"
        }
        if receipt.manifest.sponsored {
            return "We have the sealed crate. \((receipt.deliveryPayment - receipt.throughPayment).credits) transferred.\(signed)"
        }
        if let job = receipt.manifest.contract {
            return "\(job.lane.name) delivered. \((receipt.deliveryPayment - receipt.throughPayment).credits) transferred.\(signed)"
        }
        if !receipt.throughDeliveries.isEmpty {
            return String(signed.dropFirst())
        }
        if report.offered > 0 { return "The warehouse has a bid for \(report.offered.itemCount)." }
        if report.aboard > 0 { return "Warehouse full. Keep your cargo aboard for now." }
        return "\(receipt.inspection?.name ?? dock.ship.displayName) is clear for service."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: condensed ? 5 : 9) {
            if let interior = dock.station.interior {
                Text(GameSound.shared.radio.arrivalCall(for: report.receipt, at: interior, slot: dock.store.captainSlot))
                    .font(.system(size: condensed ? 14 : 16, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(status)
                .font(.system(size: 14)).foregroundStyle(stopped || report.receipt.late ? PortPalette.warning : PortPalette.instrumentBlue)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                if stopped { orders(.desk) } else { dock.store.dismissArrivalSummary() }
            } label: {
                HStack {
                    Image(systemName: stopped ? "list.bullet.clipboard" : "waveform")
                        .symbolEffect(.pulse, options: .nonRepeating, isActive: !reduceMotion)
                    Text(stopped ? "Review orders" : "Next dispatch")
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                }
                .padding(.horizontal, 6)
            }
            .buttonStyle(StationKeyStyle()).accessibilityIdentifier("arrival.dispatch")
        }
        .accessibilityIdentifier("arrival.hail")
    }
}

/// Keep the decision and the estimate together. The detailed receipt, crew
/// messages and market news stay available after the player leaves this tab.
struct ArrivalBrief: View {
    let dock: Dock
    let report: ArrivalReport
    let keeping: Bool
    let toggleHold: () -> Void
    let showReceipt: () -> Void
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.openWire) private var openWire
    private var receipt: VoyageReceipt { report.receipt }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(dock.catalog.portName(receipt.journey.origin)) → \(dock.catalog.portName(receipt.journey.destination))")
                    .font(.system(size: 19, weight: .bold))
                Spacer(minLength: 0)
                if !receipt.margins.isEmpty {
                    // Each commitment against its own cutoff, never one
                    // figure for freight and passengers together.
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(Array(receipt.margins.enumerated()), id: \.offset) { _, item in
                            Label(item.label + " " + item.margin.label,
                                  systemImage: item.margin.seconds < 0 ? "clock.badge.exclamationmark" : "clock.badge.checkmark")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(item.margin.color)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("arrival.deadline")
                } else {
                    InstrumentLabel(GameTimeText.interval(report.duration))
                }
            }
            .lineLimit(2).minimumScaleFactor(0.76)
            if let landing = dock.store.arrivalSummary, landing.arrivedAt == receipt.journey.arrivesAt,
               !landing.qualifications.isEmpty {
                Label(landing.qualifications.map(\.label).joined(separator: "  ·  "), systemImage: "checkmark.seal.fill")
                    .font(.callout.bold()).foregroundStyle(PortPalette.good)
            }
            Button(action: showReceipt) {
                VStack(spacing: 6) {
                    TripTotals(proceeds: receipt.proceeds, net: receipt.realizedNet, linked: true)
                    if dock.store.firstVoyage == .receipt {
                        Label("Read your first receipt", systemImage: "receipt")
                            .font(.callout.bold()).foregroundStyle(PortPalette.keyLight)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(PortPalette.keyBase, in: ClippedPlate(cut: 5))
                    }
                }
            }
            .buttonStyle(.console)
            .consoleHelp("Open itemized receipt")
            .accessibilityIdentifier("arrival.receipt")
            .portHint(dock.store.arrivalSummary?.arrivedAt == receipt.journey.arrivesAt &&
                      dock.store.persistenceNotice == nil ? PortHint.arrival(report) : nil, automatic: .flight(receipt.id))
            ForEach(dock.state.correspondence(for: receipt)) { run in
                CampaignLink(run: run, catalog: dock.catalog) { openWire.campaign(run, dock: dock) }
            }
            if let site = dock.store.works.first(where: { work in
                if work.progress.history.last?.at == receipt.journey.arrivesAt { return true }
                return work.phase.collecting && work.plan.station == receipt.journey.destination &&
                    receipt.sales.contains { $0.basis.commodity == work.plan.evidence && $0.proceeds > 0 }
            }) {
                WorksLink(report: site, catalog: dock.catalog) { openWire.works(site.id, dock: dock) }
            }
            if !report.owed.isEmpty {
                owed
            }
            if report.aboard > 0 {
                cargo
            }
        }
    }

    /// Signed freight stays aboard, protected, until its own buyer. It is
    /// never offered here and never counts as room or as free cargo.
    @ViewBuilder private var owed: some View {
        VStack(alignment: .leading, spacing: 5) {
            InstrumentLabel("Signed · still owed", tone: PortPalette.keyLight)
            ForEach(report.owed) { lot in
                HStack(spacing: 8) {
                    CommodityIcon(id: lot.basis.commodity, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(lot.basis.quantity) × \(dock.catalog.good(lot.basis.commodity)) for \(dock.catalog.portName(lot.destination))")
                            .font(.system(size: 14, weight: .semibold))
                        Text(lot.offer.lane.name + " · due " + GameTimeText.day(lot.dueAt))
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Spacer(minLength: 0)
                    Text(PaymentText.owed(lot.offer, now: dock.state.currentTime))
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                .accessibilityElement(children: .combine)
            }
            Text(nextStops)
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("arrival.owed")
    }

    /// Where the signed freight goes next, and whether the plan goes there.
    private var nextStops: String {
        let ports = Array(Set(report.owed.map(\.destination))).sorted { $0.rawValue < $1.rawValue }
        let names = ports.map { dock.catalog.portName($0) }.joined(separator: ", ")
        let planned = Set(dock.store.voyageDraft?.ports ?? [])
        let missing = ports.filter { !planned.contains($0) }
        if missing.isEmpty { return "Protected aboard. Your plan carries it on to \(names)." }
        return "Protected aboard. Your plan doesn’t reach " + missing.map { dock.catalog.portName($0) }.joined(separator: ", ")
            + " yet: add it in Flight to deliver."
    }

    @ViewBuilder private var cargo: some View {
        // Only free cargo from this arrival. Signed units are listed above.
        let remaining = report.free
        ForEach(remaining.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { id in
            let bid = report.bids.first { $0.basis.commodity == id }
            HStack(spacing: 8) {
                CommodityIcon(id: id, size: 30)
                Text("\(remaining[id, default: 0]) × \(dock.catalog.good(id)) free aboard")
                    .font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 0)
                if remaining.count == 1 && bid != nil {
                    netAfterSale
                } else {
                    Text(bid.map { "\($0.proceeds.credits) for \($0.basis.quantity)" } ?? "No bid here")
                        .font(.system(size: 14, weight: .medium, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk)
                }
            }
            .accessibilityElement(children: .combine)
        }
        if report.offered == 0 {
            Text("No space at this warehouse. Your cargo keeps its original cost.")
                .font(.callout).foregroundStyle(PortPalette.warning)
        } else {
            if remaining.count > 1 || report.bidMargin < 0 {
                HStack(spacing: 5) {
                    if report.bidMargin < 0 {
                        Label("\(abs(report.bidMargin).credits) below cost", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.warning)
                            .accessibilityIdentifier("arrival.loss")
                    }
                    if remaining.count > 1 {
                        Spacer(minLength: 0)
                        netAfterSale
                    }
                }
            }
            if report.offered < report.aboard {
                Text("The dock can take \(report.offered) of \(report.aboard). The rest stays aboard.")
                    .font(.callout).foregroundStyle(PortPalette.warning)
            }
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 9)) : AnyLayout(HStackLayout(spacing: 9))
            layout {
                Button(action: toggleHold) {
                    if keeping { Label("Keep aboard", systemImage: "checkmark") }
                    else { Text("Keep aboard") }
                }
                    .buttonStyle(StationKeyStyle(selected: keeping))
                    .accessibilityAddTraits(keeping ? .isSelected : [])
                    .consoleHelp(keeping ? "Preview next loads after the sale" : "Find loads that fit without selling anything")
                    .accessibilityIdentifier("arrival.keep")
                Button("Sell \(report.offered) · \(report.bidTotal.credits)") { dock.send(report.sale) }
                    .buttonStyle(StationKeyStyle(primary: !keeping && report.bidMargin >= 0))
                    .accessibilityIdentifier("arrival.sell")
                    .consoleHelp("Sell the quoted cargo at the current bid. Signed freight has already cleared.")
            }
        }
    }

    private var netAfterSale: some View {
        HStack(spacing: 6) {
            Text("Net if sold").font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
            Text(report.netAfterSale.netText).font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundStyle(report.netAfterSale.netColor)
        }
    }
}

struct TripTotals: View {
    let proceeds: Int
    let net: Int
    var linked = false

    var body: some View {
        HStack(spacing: 10) {
            amount("Proceeds", proceeds.credits)
            amount("Costs", Int(clamping: Int128(proceeds) - Int128(net)).credits)
            amount("Trip net", net.netText, tone: net.netColor)
            if linked { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass) }
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .background(PortPalette.instrument, in: ClippedPlate(cut: 6))
        .overlay { ClippedPlate(cut: 6).stroke(PortPalette.seam) }
        .contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func amount(_ label: String, _ value: String, tone: Color = PortPalette.ink) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(label)
            Text(value).font(.system(size: 17, weight: .bold, design: .monospaced)).foregroundStyle(tone)
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
