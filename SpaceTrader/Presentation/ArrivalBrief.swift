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
    /// The units the captain has chosen to offer. Empty keeps everything.
    @Binding var selection: CargoDisposal
    let sale: ArrivalSale?
    var compareLoads: (() -> Void)?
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

    private var keeping: Bool { sale?.isEmpty ?? true }

    /// One row per free good: what is aboard, how many to offer and the
    /// live bid for exactly that quantity. Selling is never a default for
    /// kept goods. Signed units are listed above and never offered.
    @ViewBuilder private var cargo: some View {
        let remaining = report.free
        let limits = report.offerable
        ForEach(remaining.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { id in
            let bid = sale?.bids.first { $0.basis.commodity == id }
            let limit = limits[id, default: 0]
            HStack(spacing: 8) {
                CommodityIcon(id: id, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(remaining[id, default: 0]) × \(dock.catalog.good(id)) free aboard")
                        .font(.system(size: 14, weight: .semibold))
                    Group {
                        if let bid {
                            Text("Sell \(bid.basis.quantity) · \(bid.proceeds.credits) · \((bid.proceeds - bid.basis.cost).netText) vs cost")
                                .foregroundStyle(bid.proceeds < bid.basis.cost ? PortPalette.warning : PortPalette.secondaryInk)
                        } else {
                            Text(limit == 0 ? "No room at this warehouse" : "Keeping aboard · up to \(limit) can sell here")
                                .foregroundStyle(PortPalette.secondaryInk)
                        }
                    }.font(.system(size: 12, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                if limit > 0 {
                    HStack(spacing: 3) {
                        Button { selection = selection.setting(id, to: selection[id] - 1) } label: {
                            Image(systemName: "minus").frame(width: 26)
                        }.disabled(selection[id] == 0).accessibilityLabel("Sell one fewer \(dock.catalog.good(id))")
                        Text("\(min(selection[id], limit))").font(.system(size: 15, weight: .bold, design: .monospaced))
                            .frame(minWidth: 26)
                        Button { selection = selection.setting(id, to: min(limit, selection[id] + 1)) } label: {
                            Image(systemName: "plus").frame(width: 26)
                        }.disabled(selection[id] >= limit).accessibilityLabel("Sell one more \(dock.catalog.good(id))")
                    }
                    .buttonStyle(StationKeyStyle(height: 30, expand: false))
                    .accessibilityIdentifier("arrival.quantity.\(id.rawValue)")
                }
            }
            .accessibilityElement(children: .contain)
        }
        if report.offered == 0 {
            Text("No space at this warehouse. Your cargo keeps its original cost.")
                .font(.callout).foregroundStyle(PortPalette.warning)
        } else {
            if let sale, !sale.isEmpty {
                HStack(spacing: 6) {
                    if sale.margin < 0 {
                        Label("\(abs(sale.margin).credits) below cost", systemImage: "exclamationmark.triangle")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(PortPalette.warning)
                            .accessibilityIdentifier("arrival.loss")
                    }
                    Spacer(minLength: 0)
                    netAfterSale(sale)
                }
                AccountLine("Cash after sale", sale.cashAfter.credits)
                if !sale.kept.isEmpty {
                    Text("Keeping " + sale.kept.sorted { $0.key.rawValue < $1.key.rawValue }
                        .map { "\($0.value) × \(dock.catalog.good($0.key))" }.joined(separator: ", ") + " at cost.")
                        .font(.system(size: 13)).foregroundStyle(PortPalette.brass)
                }
            } else {
                Text("Keeping everything aboard. Nothing is sold unless you choose it.")
                    .font(.system(size: 13)).foregroundStyle(PortPalette.brass)
            }
            ForEach(report.heldBelowCost, id: \.item) { held in
                Text("Your plan was to sell \(held.quantity) × \(dock.catalog.good(held.item).lowercased()) here, but today’s bid of \(held.proceeds.credits) is below its \(held.cost.credits) cost, so it isn’t selected. Select it, or Select all, to sell anyway.")
                    .font(.system(size: 13)).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("arrival.belowCost.\(held.item.rawValue)")
            }
            if report.offered < report.aboard {
                Text("The dock can take \(report.offered) of \(report.aboard). The rest stays aboard.")
                    .font(.callout).foregroundStyle(PortPalette.warning)
            }
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 9)) : AnyLayout(HStackLayout(spacing: 9))
            layout {
                Button {
                    selection = .keepAll
                    compareLoads?()
                } label: {
                    if keeping { Label("Keep all", systemImage: "checkmark") } else { Text("Keep all") }
                }
                .buttonStyle(StationKeyStyle(selected: keeping))
                .accessibilityAddTraits(keeping ? .isSelected : [])
                .consoleHelp("Keep every unit aboard at its original cost.")
                .accessibilityIdentifier("arrival.keep")
                if sale?.selection != CargoDisposal(selling: report.offerable) {
                    Button("Select all \(report.offered)") { selection = CargoDisposal(selling: report.offerable) }
                        .buttonStyle(StationKeyStyle())
                        .accessibilityIdentifier("arrival.selectAll")
                        .consoleHelp("Offer every unit this warehouse can take.")
                }
                Button(sale.map { $0.isEmpty ? "Sell selected" : "Sell \($0.selection.quantity) · \($0.proceeds.credits)" } ?? "Sell selected") {
                    if let command = sale?.command { dock.send(command) }
                }
                .buttonStyle(StationKeyStyle(primary: !keeping && (sale?.margin ?? 0) >= 0))
                .disabled(keeping)
                .accessibilityIdentifier("arrival.sell")
                .consoleHelp(Self.sellHelp(report, dock.catalog))
            }
        }
    }

    /// Signed freight is never offered here. Units still owed at a later
    /// port are named as protected, never as cleared.
    static func sellHelp(_ report: ArrivalReport, _ catalog: GameCatalog) -> String {
        let base = "Sell exactly the selected units at the live bid. Only free cargo is offered."
        guard !report.owed.isEmpty else { return base + " Signed freight is never sold." }
        let owed = report.owed.map { "\($0.offer.lane.name) for \(catalog.portName($0.destination))" }.joined(separator: ", ")
        return base + " Signed freight still owed (\(owed)) stays protected aboard."
    }

    private func netAfterSale(_ sale: ArrivalSale) -> some View {
        HStack(spacing: 6) {
            Text("Trip net if sold").font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
            Text(sale.netAfter.netText).font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundStyle(sale.netAfter.netColor)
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

/// The shared breakdown for one stop or a whole itinerary. Quotes, order
/// previews and receipts use the same lines so they can be compared.
/// Kept cargo and its hypothetical bid stay outside profit and cash.
struct AccountLines: View {
    let catalog: GameCatalog
    let contracted, bonuses, spot, costOfGoods, fuelBurned, fees, profit: Int
    let cargoBought: Int?
    let fuelBought: Int
    let cashAfter: Int?
    let kept: [CommodityID: Int]
    let carriedCost: Int
    var keptBid: (proceeds: Int, profit: Int)?
    var forecast = true
    var profitLabel = "Trip profit"

    init(_ stop: StopAccount, catalog: GameCatalog) {
        self.catalog = catalog
        contracted = stop.contracted
        bonuses = stop.bonuses
        spot = stop.spotProceeds
        costOfGoods = stop.costOfGoods
        fuelBurned = stop.fuelBurned
        fees = stop.fees
        profit = stop.profit
        cargoBought = stop.cargoBought
        fuelBought = stop.fuelBought
        cashAfter = stop.cashAfter
        kept = stop.kept
        carriedCost = stop.carriedCost
        if let proceeds = stop.keptBidProceeds, let total = stop.profitIfKeptSold { keptBid = (proceeds, total) }
        forecast = stop.source == .forecast
    }

    init(_ voyage: VoyageAccounts, catalog: GameCatalog) {
        self.catalog = catalog
        contracted = voyage.contracted
        bonuses = voyage.bonuses
        spot = voyage.spotProceeds
        costOfGoods = voyage.costOfGoods
        fuelBurned = voyage.fuelBurned
        fees = voyage.fees
        profit = voyage.profit
        cargoBought = voyage.cargoBought
        fuelBought = voyage.fuelBought
        cashAfter = voyage.cashAfter
        kept = voyage.kept
        carriedCost = voyage.carriedCost
        profitLabel = "Voyage profit"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if contracted > 0 { AccountLine("Signed pay", contracted.credits) }
            if bonuses > 0 {
                AccountLine(forecast ? "Bonus if on time" : "Speed bonus", bonuses.credits, color: PortPalette.good)
            }
            if spot > 0 { AccountLine(forecast ? "Spot sales · estimate" : "Spot sales", spot.credits) }
            AccountLine("Cost of goods sold", (-costOfGoods).credits)
            AccountLine("Fuel burned · value", (-fuelBurned).credits)
            if fees > 0 { AccountLine("Fees", (-fees).credits) }
            HStack(alignment: .firstTextBaseline) {
                Text(profitLabel).font(.system(size: 14, weight: .bold))
                Spacer()
                Text(profit.netText).font(.system(size: 15, weight: .bold, design: .monospaced))
                    .foregroundStyle(profit.netColor)
            }
            .accessibilityElement(children: .combine)
            if let cargoBought, cargoBought > 0 { AccountLine("Cash · cargo bought", (-cargoBought).credits) }
            if fuelBought > 0 { AccountLine("Cash · pump top-ups", (-fuelBought).credits) }
            if let cashAfter { AccountLine(forecast ? "Cash after" : "Balance after", cashAfter.credits) }
            if !kept.isEmpty {
                let goods = kept.sorted { $0.key.rawValue < $1.key.rawValue }
                    .map { "\($0.value) × \(catalog.good($0.key))" }.joined(separator: ", ")
                AccountLine("Kept aboard · " + goods, "\(carriedCost.credits) cost", color: PortPalette.brass)
                if let keptBid {
                    Text("If also sold here: \(keptBid.proceeds.credits) bid, profit \(keptBid.profit.netText). Not included.")
                        .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityIdentifier("account.lines")
    }
}
