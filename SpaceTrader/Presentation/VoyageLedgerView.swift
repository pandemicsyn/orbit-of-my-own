import GameContent
import GameCore
import SwiftUI

struct VoyageLedgerView: View {
    let dock: Dock
    @Binding var showFirstReceipt: Bool
    /// Set by Orders' berth-sale action: open on the docked arrival.
    var showArrival: Binding<Bool> = .constant(false)
    private enum Page: String { case arrival = "Arrival", receipt = "Receipt", loads = "Loads", history = "History" }
    @State private var history: JourneyID?
    @Environment(\.openCaptain) private var openCaptain
    @Environment(\.openWire) private var openWire
    @State private var page: Page = .arrival

    private var ledger: VoyageLedger { dock.state.ledger }
    /// The captain's edit, tied to the arrival's progress when it was made.
    /// Once anything else leaves the hold (a sale here or in another window,
    /// Market, an order or a tender) the edit lapses and the default, which
    /// then keeps everything left, takes over. No render can re-arm units
    /// after a sale has landed.
    private struct Choice: Equatable {
        let units: CargoDisposal
        let settled: Int
    }
    @State private var selection: Choice?

    private func chosen(_ report: ArrivalReport) -> CargoDisposal {
        let own = selection.flatMap { $0.settled == report.settled ? $0.units : nil }
        return (own ?? report.defaultSelection).limited(to: report.offerable)
    }

    private func sale(_ report: ArrivalReport) -> ArrivalSale? {
        dock.desk.arrivalSale(chosen(report))
    }

    private var pages: [Page] {
        var choices: [Page] = [.arrival, .receipt]
        if dock.compact { choices.append(.loads) }
        if ledger.voyages.count > 1 || !dock.state.beltReceipts.isEmpty { choices.append(.history) }
        return choices
    }

    var body: some View {
        Workbench(compact: dock.compact) {
            if let report = dock.desk.arrival {
                VStack(spacing: 0) {
                    Selector(choices: pages, selection: $page) { $0.rawValue }
                        .padding(.horizontal, 12).padding(.top, 9)
                    WorkPane {
                        switch page {
                        case .arrival: arrival(report)
                        case .loads: nextLeg(report)
                        case .receipt: statement(report)
                        case .history: previous
                        }
                    }.id(page)
                    if dock.store.firstVoyage == .next {
                        DockRule()
                        Button {
                            dock.store.guide.finishVoyage()
                            dock.show(.jobs)
                        } label: {
                            Label("Find your next job", systemImage: "arrow.right.circle")
                        }
                        .buttonStyle(StationKeyStyle(primary: true, height: 46))
                        .accessibilityIdentifier("voyage.next")
                        .consoleHelp("Finish the first voyage and browse jobs here. The flight guide stays available.")
                        .padding(.horizontal, 16).padding(.vertical, 9)
                    }
                }
            } else {
                WorkPane {
                    VStack(alignment: .leading, spacing: 0) {
                        cashFlow
                        if !ledger.voyages.isEmpty || !dock.state.beltReceipts.isEmpty { previous }
                        if dock.compact { firstVoyage }
                    }
                }
            }
        } detail: {
            WorkPane {
                if let report = dock.desk.arrival {
                    VStack(spacing: 0) {
                        nextLeg(report)
                        if dock.layout.extended {
                            DockRule()
                            HoldList(dock: dock)
                        }
                    }
                } else {
                    firstVoyage
                }
            }
        }
        .onChange(of: showFirstReceipt, initial: true) { _, requested in
            guard requested else { return }
            if dock.store.firstVoyage == .receipt { page = .receipt }
            showFirstReceipt = false
        }
        .onChange(of: showArrival.wrappedValue, initial: true) { _, requested in
            guard requested else { return }
            page = .arrival
            history = nil
            showArrival.wrappedValue = false
        }
        .onChange(of: page) { _, next in
            if next == .receipt, dock.store.firstVoyage == .receipt { dock.store.guide.readReceipt() }
        }
        .onChange(of: dock.desk.arrival?.id) {
            page = .arrival
            history = nil
            selection = nil
        }
        // A completed sale starts the next choice from what is left.
        .onChange(of: dock.desk.arrival?.settled) { selection = nil }
        .onChange(of: dock.compact) { _, compact in
            if !compact && page == .loads { page = .arrival }
        }
    }

    private var firstVoyage: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionLabel("First voyage", detail: dock.ship.displayName)
            Text("Your first receipt will appear when you dock. Each trip charges the fuel burned at the origin’s pump price. Only sold cargo counts toward profit.")
                .font(.system(size: 15)).foregroundStyle(PortPalette.secondaryInk)
            Button("Browse jobs") { dock.show(.jobs) }.buttonStyle(StationKeyStyle())
            Button("Inspect cargo") { dock.service(.cargo) }.buttonStyle(StationKeyStyle())
        }.padding(17)
    }

    private var previous: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !dock.state.beltReceipts.isEmpty {
                SectionLabel("Belt shifts", detail: "Ceres")
                ForEach(dock.state.beltReceipts) { receipt in
                    DockRule()
                    Text(receipt.shift.name).font(.callout.bold())
                    BeltStatement(receipt: receipt)
                }
            }
            if ledger.voyages.count > 1 { SectionLabel("Voyage history", detail: "All ships") }
            ForEach(ledger.voyages.filter { $0.id != dock.state.dockedReceipt?.id }) { voyage in
                DockRule()
                Button { history = history == voyage.id ? nil : voyage.id } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(routeName(voyage)).font(.callout.bold())
                            Text(voyage.inspection?.name ?? dock.state.player.ownedShips[voyage.journey.ship]?.displayName ?? "Traded ship")
                                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        }
                        Spacer()
                        Text(voyage.realizedNet.netText).foregroundStyle(voyage.realizedNet.netColor)
                            .font(.system(size: 15, weight: .bold, design: .monospaced))
                        Image(systemName: history == voyage.id ? "chevron.up" : "chevron.down").font(.caption)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.console)
                if history == voyage.id { breakdown(voyage) }
            }
        }.padding(16)
    }

    private func routeName(_ receipt: VoyageReceipt) -> String {
        "\(dock.catalog.portName(receipt.journey.origin)) → \(dock.catalog.portName(receipt.journey.destination))"
    }

    private func arrival(_ report: ArrivalReport) -> some View {
        let receipt = report.receipt
        return VStack(alignment: .leading, spacing: 12) {
            ArrivalBrief(dock: dock, report: report,
                         selection: Binding(get: { chosen(report) }, set: { selection = Choice(units: $0, settled: report.settled) }),
                         sale: sale(report),
                         compareLoads: { if dock.compact { page = .loads } }) {
                page = .receipt
            }
            if dock.compact {
                Button("Compare next loads") { page = .loads }.buttonStyle(StationKeyStyle())
            }
            DockRule()
            if let cabin = receipt.manifest.passengers?.booking {
                Label(cabin.seatLabel + " disembarked", systemImage: "person.2.fill")
                    .font(.callout.bold()).foregroundStyle(PortPalette.keyLight)
                CabinList(booking: cabin)
                if receipt.passengersLate {
                    Text("Missed connection. Fares refunded.").font(.callout).foregroundStyle(PortPalette.warning)
                } else {
                    let early = receipt.passengerFare > cabin.fare
                    Text(early ? "Early connection · \(cabin.bonus.credits) bonus included" : "Connection made · Base fare paid")
                        .font(.callout.bold()).foregroundStyle(PortPalette.good)
                }
            }
            if let job = receipt.manifest.contract {
                if receipt.contractLate {
                    Text("Deadline missed. Reserved space released. Cargo remains available for spot sale.")
                        .font(.callout).foregroundStyle(PortPalette.warning)
                } else {
                    if let guest = receipt.manifest.passenger {
                        CabinNote(guest: guest, arrived: true)
                    }
                    // What the job's customer paid, charter fare included as
                    // posted. Public fares and signed
                    // through freight on the same crossing are listed on their own.
                    let bonus = receipt.contractPayment - job.lane.payment
                    Text("\(job.lane.name) paid \(receipt.contractPayment.credits)\(bonus > 0 ? " including \(bonus.credits) bonus" : "").")
                        .font(.callout.bold()).foregroundStyle(PortPalette.good)
                }
            } else if receipt.manifest.sponsored {
                Text("Sealed crate delivered · \((receipt.deliveryPayment - receipt.throughPayment).credits) paid.")
                    .font(.callout.bold()).foregroundStyle(PortPalette.good)
            }
            if !receipt.contractLate, receipt.deliveryPayment > 0,
               let brief = dock.store.projects.first(where: {
                   $0.site.station == receipt.journey.destination &&
                   ($0.issued == receipt.journey.arrivesAt || $0.records.contains { $0.at == receipt.journey.arrivesAt })
               }) {
                ProjectLink(brief: brief) { openWire.project(brief.site, dock: dock) }
            }
            if let captain = dock.state.captain, let order = receipt.manifest.contract,
               !receipt.contractLate, receipt.deliveredContract {
                let note = captain.log.last(where: { $0.at == receipt.journey.arrivesAt })
                let count = captain.jobs(at: receipt.journey.destination)
                Button { openCaptain(dock) } label: {
                    HStack(spacing: 10) {
                        CaptainPhoto(portrait: captain.license.portrait, side: 39)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(captain.license.callsign) · \(count) delivered here")
                                .font(.callout.weight(.bold))
                            if let note {
                                Text(captain.message(note.id, catalog: dock.catalog).subject)
                                    .foregroundStyle(PortPalette.keyLight)
                            } else if count >= 2 {
                                Text("Regular customer · 5% extra on standard freight")
                                    .foregroundStyle(PortPalette.good)
                            } else {
                                Text("Known here · One more delivery earns 5%")
                                    .foregroundStyle(PortPalette.secondaryInk)
                            }
                        }.font(.caption)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(PortPalette.brass)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.console)
                if order.rateBonus > 0 {
                    Text("\(order.premiumDescription) · \(order.rateBonus.credits) included in base pay")
                        .font(.callout).foregroundStyle(PortPalette.good)
                }
                if order.demand != nil {
                    MarketRateNotes(offer: order, catalog: dock.catalog, settled: true)
                }
            }
            // Through freight settles on the market terms it was signed on.
            // Identical postings share one explanation.
            ForEach(Array(receipt.throughMarketTerms.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(group.offer.lane.name) · signed at \(dock.catalog.portName(group.offer.origin))"
                         + (group.count > 1 ? " · \(group.count) jobs" : ""))
                        .font(.caption.bold()).foregroundStyle(PortPalette.secondaryInk)
                    MarketRateNotes(offer: group.offer, catalog: dock.catalog, settled: true, each: group.count > 1)
                }
            }
            if let news = receipt.marketNews {
                Label(news.joined(separator: "  ·  "), systemImage: "waveform")
                    .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.keyLight)
                if let response = receipt.response, response.daysSaved > 0 {
                    Text("Your delivery brought recovery forward by \(response.daysSaved) days.")
                        .font(.callout).foregroundStyle(PortPalette.good)
                }
            }
            if let event = dock.state.world?.history.first(where: { $0.id == receipt.manifest.contract?.eventID })
                ?? dock.dispatch?.event ?? dock.state.news(at: dock.port).first {
                Button { openWire(event, dock: dock) } label: {
                    HStack(spacing: 10) {
                        dock.catalog.wireImage(event.kind, source: event.source).resizable().interpolation(.none).scaledToFill()
                            .frame(width: 62, height: 42).clipShape(ClippedPlate(cut: 4))
                        VStack(alignment: .leading, spacing: 3) {
                            InstrumentLabel("System Wire", tone: PortPalette.keyLight)
                            Text(event.title(at: dock.state.currentTime)).font(.callout.bold())
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.console).accessibilityIdentifier("wire.arrival")
            }
            if ledger.serviceTrips >= UtilityFitting.requiredJobs, ledger.fittings.isEmpty {
                Button("Utility slot unlocked · Visit outfitter") { dock.service(.outfit) }
                    .buttonStyle(StationKeyStyle())
            }
            if dock.state.captain != nil && ledger.cash.shipsBought == 0 {
                if dock.state.shipyardTripsRemaining == 0 {
                    Button("Shipyard unlocked · Visit hangar") { dock.show(.hangar) }
                        .buttonStyle(StationKeyStyle()).accessibilityIdentifier("arrival.shipyard")
                } else {
                    AccountLine("First ship purchase", "\(ledger.paidTrips) / \(GameState.firstPurchaseTrips) paid trips",
                                color: PortPalette.brass)
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 13)
    }

    private func statement(_ report: ArrivalReport) -> some View {
        let receipt = report.receipt
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(routeName(receipt)).font(.system(size: 20, weight: .bold))
                    Text(GameTimeText.stamp(receipt.journey.arrivesAt))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 3) {
                    InstrumentLabel("Realized net")
                    Text(receipt.realizedNet.netText).font(.system(size: 20, weight: .bold, design: .monospaced))
                        .foregroundStyle(receipt.realizedNet.netColor)
                }
            }
            if dock.store.firstVoyage == .next {
                Label("First voyage logged", systemImage: "checkmark.seal.fill")
                    .font(.headline).foregroundStyle(PortPalette.good)
                Text("Net counts the cost of goods sold, fuel and fees. Anything still in your hold carries its original cost into the next run.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let inspection = receipt.inspection {
                AccountLine(inspection.name + " · " + inspection.registration,
                            "\(inspection.condition)% hull  ·  \(inspection.wear) wear")
            }
            if let port = dock.catalog.stations[receipt.journey.destination]?.interior {
                Label(GameSound.shared.radio.arrivalCall(for: receipt, at: port, slot: dock.store.captainSlot),
                      systemImage: "waveform")
                    .font(.callout).foregroundStyle(PortPalette.instrumentBlue)
            }
            AccountLine("Flight time", GameTimeText.interval(report.duration))
            ForEach(Array(receipt.margins.enumerated()), id: \.offset) { _, item in
                AccountLine(item.label + " · " + GameTimeText.stamp(item.cutoff), item.margin.label, color: item.margin.color)
            }
            breakdown(receipt)
            if !receipt.remaining.isEmpty {
                DockRule()
                SectionLabel("Still aboard", detail: "\(receipt.carriedBasis.credits) carried cost")
                ForEach(receipt.remaining.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { good in
                    let sale = report.bids.first { $0.basis.commodity == good }
                    AccountLine("\(receipt.remaining[good, default: 0]) × \(dock.catalog.good(good))",
                                sale.map { "Bid \($0.proceeds.credits) for \($0.basis.quantity)" } ?? "Warehouse full")
                }
                Button("Review cargo") { page = .arrival }
                    .buttonStyle(StationKeyStyle())
            }
            DockRule()
            cashFlow
                .padding(.horizontal, -16)
        }.padding(16)
    }

    private func breakdown(_ receipt: VoyageReceipt) -> some View {
        let manifest = receipt.manifest
        let opening = manifest.cargo.reduce(0) { $0 + $1.openingCost }
        return VStack(alignment: .leading, spacing: 9) {
            DockRule()
            if manifest.sponsored {
                AccountLine("Sealed delivery", (receipt.deliveryPayment - receipt.throughPayment).credits)
            }
            if let cabin = manifest.passengers?.booking {
                AccountLine("Cabin fares · " + cabin.seatLabel, (receipt.passengersLate ? 0 : cabin.fare).credits)
                if receipt.passengerFare > cabin.fare { AccountLine("Early arrival bonus", cabin.bonus.credits) }
            } else if let passenger = manifest.passenger, receipt.passengerFare > 0 {
                AccountLine("Passenger · \(passenger.name)", receipt.passengerFare.credits)
            }
            if let sale = receipt.sales.first, receipt.sales.count == 1, !manifest.sponsored,
               receipt.passengerFare == 0, sale.kind != .surrender {
                AccountLine("\(sale.basis.quantity) × \(dock.catalog.good(sale.basis.commodity)) proceeds", receipt.proceeds.credits)
            } else {
                ForEach(Array(receipt.sales.enumerated()), id: \.offset) { _, sale in
                    let kind = switch sale.kind {
                    case .contract: "Job"
                    case .through: "Signed freight"
                    case .spot: "Spot"
                    case .surrender: "Surrender"
                    }
                    let amount = sale.kind == .contract ? receipt.freightPayment - receipt.throughPayment : sale.proceeds
                    AccountLine("\(kind) · \(sale.basis.quantity) × \(dock.catalog.good(sale.basis.commodity))", amount.credits)
                }
                AccountLine("Proceeds", receipt.proceeds.credits)
            }
            DockRule()
            AccountLines(StopAccount(receipt: receipt), catalog: dock.catalog)
            if let units = manifest.sponsoredFuel {
                AccountLine("Authority supplied", "\(units) units free")
            }
            let estimate = StopAccount(departureEstimateOf: receipt)
            AccountLine("Departure estimate", estimate.profit.netText)
            if receipt.realizedNet != manifest.forecastNet {
                Text(variance(receipt)).font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
            }
            if opening > 0 {
                Text("Opening cargo carried \(opening.credits) of the \(manifest.basis.credits) loaded cost.")
                    .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
            }
            Text("Profit charges the fuel burned at the origin’s pump price. Cash shows what the pump actually took.")
                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
        }
    }

    private func variance(_ receipt: VoyageReceipt) -> String {
        if receipt.late { return "The estimate included a guaranteed payment that expired before arrival." }
        if receipt.sales.contains(where: { $0.kind == .surrender }) { return "Surrendered cargo earned no proceeds." }
        if receipt.manifest.keepExtras == true { return "The original plan kept some cargo aboard. Later sales are included in realized net." }
        if !receipt.remaining.isEmpty { return "The estimate includes expected spot sales. Unsold cargo still holds its cost." }
        return "The spot bid changed between the projected arrival and sale as local stock changed."
    }

    /// Next loads start from the hold and wallet the selected sale leaves.
    /// The selected sale is priced beside the hold as it is, so either view
    /// can say how the other compares. With nothing selected, the whole bid
    /// is the comparison. Neither preview sells anything. Priced off the
    /// main actor; see `PricedAdvice.price`.
    private func nextLeg(_ report: ArrivalReport) -> some View {
        NextLoads(dock: dock, basis: .arrival(report.id, chosen(report)))
    }

    private var cashFlow: some View {
        CaptainCashFlow(store: dock.store)
    }
}

struct CaptainCashFlow: View {
    @Environment(\.openAccounts) private var accounts
    let store: GameStore

    var body: some View {
        let book = store.forecasts.accounts
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Career cash flow", detail: book.paidTrips == 1 ? "1 paid trip" : "\(book.paidTrips) paid trips")
            AccountLine("Received", book.inflow.credits)
            AccountLine("Paid", book.outflow.credits)
            AccountLine("Change in wallet", book.cash.change.netText, color: book.cash.change.netColor)
            AccountLine("Current balance", book.balance.credits)
            Button { accounts.open() } label: {
                Label("Compare trips and assets", systemImage: "chart.bar.xaxis")
            }
            .buttonStyle(StationKeyStyle()).accessibilityIdentifier("ledger.accounts")
            .consoleHelp("Check spending, earnings and progress toward your next ship.")
        }.padding(16)
    }
}

extension TradePriority {
    var label: String {
        switch self {
        case .balanced: "Mix"
        case .daily: "Per day"
        case .perTrip: "Per trip"
        case .spot: "Spot"
        }
    }

    var explanation: String {
        switch self {
        case .balanced: "Balances net per trip and per day. Close calls can favor a new market."
        case .daily: "Highest net per day, including the wait to depart."
        case .perTrip: "Largest payout after cargo costs and fuel."
        case .spot: "Open market only. Bids may change before you land."
        }
    }
}

struct NextLoads: View {
    let dock: Dock
    /// The hold as it is, or a docked arrival with the chosen sale.
    let basis: AdviceBasis
    @AppStorage("orbit.trade.priority") private var priority = TradePriority.balanced
    @AppStorage("orbit.trade.immediate") private var immediate = false

    /// This card's own last price, so a shared-cache eviction never blanks
    /// it or starts another pricing.
    @State private var own: CardAdvice?
    /// What the card's newest request asks for, so a late result from an
    /// earlier request is judged against the current selection and store.
    @State private var asking: AdviceRequest?

    private struct Request: Equatable {
        let store: ObjectIdentifier
        let basis: AdviceBasis
        let revision: UInt64
    }

    var body: some View {
        let store = dock.store
        // Only fresh advice for this store, basis and the live decisions is
        // shown. Each revision (and only that, a new basis or a new store)
        // asks for a price from the newest state; closing the card cancels
        // a pending request.
        let live = store.adviceClock
        let priced = store.advisor.shown(basis, at: live, own: own)
        card(priced)
            .task(id: Request(store: ObjectIdentifier(store), basis: basis, revision: live.revision)) {
                let request = AdviceRequest(advisor: store.advisor.identity, basis: basis)
                if asking != request { asking = request }
                guard let result = await store.advisor.load(basis, from: store), let asking,
                      result.replaces(own, asking: asking) else { return }
                own = result
            }
    }

    private func card(_ priced: PricedAdvice?) -> some View {
        let advice = priced?.advice
        let afterSale = priced?.afterSale ?? false
        let keeping = priced?.keeping ?? false
        let options = advice?.shortlist(priority, immediate: immediate, sell: afterSale) ?? []
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel("Next loads")
                Toggle("Leave now", isOn: $immediate)
                    .font(.callout).fixedSize().tint(PortPalette.brass)
                    .accessibilityHint("Only show departures without a wait")
                    .accessibilityIdentifier("trading.immediate")
                    .consoleHelp("Show only departures you can make now.")
            }
            Picker("Rank loads by", selection: $priority) {
                ForEach(TradePriority.allCases, id: \.self) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented).labelsHidden().selectionSound(priority)
            .accessibilityIdentifier("trading.priority")
            .consoleHelp("Rank suggested loads by earnings, time or spot trade.")
            Text(priority.explanation)
                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if afterSale {
                Text("Preview only. Sell the selected cargo or choose Keep all to plan your next flight.")
                    .font(.system(size: 13)).foregroundStyle(PortPalette.brass)
            } else if keeping {
                Text("Keeping cargo aboard").font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }
            if let advice, let note = holdComparison(advice) {
                Text(note).font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trading.holdComparison")
            }
            if advice == nil {
                PricingNextLoads()
            } else if let advice, options.isEmpty {
                if immediate && !advice.shortlist(priority, sell: afterSale).isEmpty {
                    // Waiting could open a choice: say how long, from the
                    // departures already quoted. Nothing is scheduled here.
                    Text(Self.waitNote(advice.ranked(priority, sell: afterSale).map(\.plan), leavingNow: true))
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("trading.wait")
                    Button("Include later departures") { immediate = false }.buttonStyle(StationKeyStyle())
                } else if priority == .spot && !advice.shortlist(.balanced, immediate: immediate, sell: afterSale).isEmpty {
                    Text("No spot load fits. Check contracts or cabin fares.").font(.callout)
                    Button("See all work") { priority = .balanced }.buttonStyle(StationKeyStyle())
                } else {
                    Text("No load fits the hold and fuel budget. Check the cargo aboard or visit the pump.")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    Button("Visit ship") { dock.service(.cargo) }.buttonStyle(StationKeyStyle())
                }
            } else if let advice, options.allSatisfy({ $0.plan.waitSeconds > 0 }) {
                Text(Self.waitNote(advice.ranked(priority, sell: afterSale).map(\.plan), leavingNow: false))
                    .font(.system(size: 13)).foregroundStyle(PortPalette.brass)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trading.wait")
            }
            if !options.isEmpty, options.allSatisfy({ $0.net <= 0 }) {
                Text("Every departure here loses money. Compare keeping the hold, a later shift or another priority before flying.")
                    .font(.system(size: 13)).foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                DockRule()
                if afterSale {
                    summary(option, afterSale: true)
                } else {
                    Button { dock.plan(PlannerIntent(option.plan)) } label: {
                        summary(option, afterSale: false)
                    }
                    .buttonStyle(.console)
                    .accessibilityIdentifier("trading.load.\(index)")
                    .consoleHelp(option.reviewOnly
                                 ? "Review this party in the flight planner. Nothing is booked until you confirm."
                                 : "Preview the recommended load and route without committing credits.")
                    .accessibilityHint("Review the quote in Flight Plan")
                }
            }
        }.padding(16)
    }

    /// Nothing leaves sooner than the nearest launch window among the
    /// departures already quoted here. Waiting may open them; scheduling
    /// a wait stays the captain's call.
    static func waitNote(_ plans: [LoadPlan], leavingNow: Bool) -> String {
        guard let nearest = plans.map(\.waitSeconds).filter({ $0 > 0 }).min() else {
            return "The next feasible load requires a wait."
        }
        let wait = GameTimeText.interval(nearest)
        let count = plans.filter { $0.waitSeconds > 0 }.count
        let choices = count == 1 ? "1 choice" : "\(count) choices"
        return leavingNow
            ? "Nothing here can leave now. Waiting \(wait) for the nearest launch window opens \(choices). Nothing is scheduled unless you choose one."
            : "Nothing here leaves sooner: every choice waits at least \(wait) for a launch window. Nothing is scheduled unless you choose one."
    }

    /// Selling now and keeping the hold, each with its own sale counted.
    private func holdComparison(_ advice: OnwardAdvice) -> String? {
        guard advice.selling != nil, let difference = advice.keepAdvantage(priority, immediate: immediate),
              difference != 0 else { return nil }
        // Goods kept aboard count at what they cost. They are still unsold.
        if difference > 0 {
            return "Keeping the hold nets \(difference.credits) more per trip on the best departure. Kept cargo is counted at cost until sold."
        }
        return "Selling here first nets \((-difference).credits) more per trip on the best departure, including this port’s sale."
    }

    private func goods(_ items: [CommodityID: Int]) -> String {
        items.sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.value) × \(dock.catalog.good($0.key))" }.joined(separator: ", ")
    }

    private func summary(_ option: OnwardOption, afterSale: Bool) -> some View {
        let plan = option.plan
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let icon = dock.catalog.stations[plan.destination]?.visualIdentity.mapIconAssetName {
                    Image(icon).resizable().interpolation(.none).scaledToFit().frame(width: 34, height: 34)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(dock.catalog.portName(plan.destination)).font(.system(size: 16, weight: .bold))
                    Text(GameTimeText.interval(plan.forecast.elapsedSeconds))
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(PortPalette.secondaryInk)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    // Ranked, filtered and labeled on this total: the
                    // flight plus any sale it assumes at this port.
                    Text(option.net.netText)
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .foregroundStyle(option.net.netColor)
                    Text(option.ratePerDay.rateText)
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(PortPalette.secondaryInk)
                }.fixedSize(horizontal: true, vertical: false)
                if !afterSale { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass) }
            }
            let work = NextLoadWork(plan, state: dock.state, ship: dock.ship.id, catalog: dock.catalog)
            if let purchase = plan.purchases.first {
                Text("Load \(purchase.quantity) × \(dock.catalog.good(purchase.commodity)) · \(plan.outlay.credits) up front")
                    .font(.callout)
            } else if let cabin = plan.cabin {
                Text("\(cabin.seatLabel) · \(cabin.baggageLabel)").font(.callout)
            } else if plan.offer == nil, work.delivers == nil {
                Text("Find a buyer for cargo aboard").font(.callout)
            }
            if let delivers = work.delivers {
                Text(delivers).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let sells = work.sells {
                Text(sells).font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
            Text("\(work.kind) · \(plan.forecast.quote.burnProfile.rawValue.capitalized)")
                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
            if let skips = work.skips {
                Text(skips).font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("trading.load.skips")
            }
            if let sale = option.sale, option.partialSale {
                Text((sale.sold.isEmpty ? "Sell nothing here and keep \(goods(option.retained))"
                      : "Sell only \(goods(sale.sold)) here and keep \(goods(option.retained))")
                     + " for this job · flight \(plan.forecast.net.netText), sale \(sale.gain.netText)")
                    .font(.caption).foregroundStyle(PortPalette.brass).fixedSize(horizontal: false, vertical: true)
                if let first = sale.sold.sorted(by: { $0.key.rawValue < $1.key.rawValue }).first {
                    Button("Sell \(first.value) × \(dock.catalog.good(first.key)) in Market") {
                        var ticket = MarketTicket(item: first.key)
                        ticket.side = .sell
                        ticket.count = first.value
                        dock.trade(ticket)
                    }
                    .buttonStyle(StationKeyStyle())
                    .consoleHelp("Open a sell ticket for just this cargo. Nothing is sold until you confirm.")
                }
            } else if let sale = option.sale, sale.gain != 0 {
                Text("Flight \(plan.forecast.net.netText) · this port’s sale \(sale.gain.netText) over cost")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
            }
            if !option.rebuys.isEmpty {
                Text("Buys back \(goods(option.rebuys)) sold here").font(.caption).foregroundStyle(PortPalette.warning)
            }
            if option.reviewOnly {
                Text("Public passenger in your berth · review before booking").font(.caption).foregroundStyle(PortPalette.brass)
            }
            if plan.waitSeconds > 0 {
                Text("Wait \(GameTimeText.interval(plan.waitSeconds)) before departure")
                    .font(.caption).foregroundStyle(PortPalette.brass)
            }
            if option.net <= 0 {
                Text(option.net < 0 ? "Projected loss" : "Break-even only").font(.caption.bold()).foregroundStyle(PortPalette.warning)
            } else if !plan.forecast.keptUnits.isEmpty {
                // Signed freight owed at a later port is committed, not kept.
                Text("Keeps " + plan.forecast.keptUnits.sorted { $0.key.rawValue < $1.key.rawValue }
                    .map { "\($0.value) × \(dock.catalog.good($0.key))" }.joined(separator: ", ") + " aboard at cost.")
                    .font(.caption).foregroundStyle(PortPalette.brass)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

/// Shown while the card prices for new decisions. It appears only if
/// pricing takes longer than a few frames, so a quick price never flashes.
private struct PricingNextLoads: View {
    @State private var visible = false

    var body: some View {
        // The console's own status mark: a brass lamp and monospaced ink.
        HStack(spacing: 8) {
            Circle().fill(PortPalette.brass).frame(width: 6, height: 6)
            Text("Pricing next loads…")
        }
        .font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundStyle(PortPalette.secondaryInk)
        .opacity(visible ? 1 : 0)
        // Hold roughly a short list's height so the card doesn't collapse
        // and regrow around a quick price.
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .accessibilityHidden(!visible)
        .accessibilityIdentifier("trading.pricing")
        .task {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            visible = true
        }
    }
}

extension VoyageReceipt {
    /// Market-priced through deliveries, one entry per lane and terms, in
    /// delivery order.
    var throughMarketTerms: [(offer: FreightOffer, count: Int)] {
        throughDeliveries.reduce(into: []) { groups, delivery in
            guard delivery.offer.demand != nil else { return }
            if let index = groups.firstIndex(where: {
                $0.offer.lane.id == delivery.offer.lane.id && $0.offer.origin == delivery.offer.origin &&
                    $0.offer.demand == delivery.offer.demand && $0.offer.demandAdjustment == delivery.offer.demandAdjustment
            }) {
                groups[index].count += 1
            } else {
                groups.append((delivery.offer, 1))
            }
        }
    }
}

/// What a Next loads option does with work already aboard: the signed
/// freight it delivers (named, never called a spot estimate), the spare
/// goods it sells, and signed freight it leaves for a port it skips.
struct NextLoadWork {
    let delivers: String?
    let sells: String?
    let skips: String?
    let kind: String

    init(_ plan: LoadPlan, state: GameState, ship: ShipID, catalog: GameCatalog) {
        let held = state.consignments.filter { $0.ship == ship }
        let here = held.filter { $0.destination == plan.destination }
        let sales = plan.forecast.manifest.forecastSales
        let paid = sales.filter { $0.kind == .through }.reduce(0) { $0 + $1.proceeds }
        let spot = sales.filter { $0.kind == .spot }
            .reduce(into: [CommodityID: Int]()) { $0[$1.basis.commodity, default: 0] += $1.basis.quantity }
        func goods(_ items: [CommodityID: Int]) -> String {
            items.sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.value) × \(catalog.good($0.key).lowercased())" }.joined(separator: ", ")
        }
        // Signed freight is named as delivered only when this load lands
        // by its due date; otherwise it is named late, earning nothing.
        let lands = GameTime(elapsedSeconds: plan.forecast.quote.arrivalElapsedSeconds)
        let onTime = here.filter { lands <= $0.dueAt }, late = here.filter { lands > $0.dueAt }
        func names(_ lots: [Consignment]) -> String {
            lots.map { "\($0.offer.lane.name) (\($0.offer.quantity) × \(catalog.good($0.offer.commodity).lowercased()))" }.joined(separator: ", ")
        }
        var said: [String] = []
        if !onTime.isEmpty { said.append("Delivers signed " + names(onTime) + (paid > 0 ? " · \(paid.credits)" : "")) }
        if !late.isEmpty {
            said.append("Lands after signed \(names(late)) \(late.count == 1 ? "is" : "are") due: "
                + (late.count == 1 ? "it stays aboard and earns nothing" : "they stay aboard and earn nothing"))
        }
        delivers = said.isEmpty ? nil : said.joined(separator: ". ")
        if spot.isEmpty {
            sells = here.isEmpty || plan.offer != nil || plan.cabin != nil ? nil : "Sells no spare cargo there."
        } else {
            sells = "Sells spare \(goods(spot)) there" + (here.isEmpty ? "." : "; signed freight is never sold.")
        }
        let elsewhere = held.filter { $0.destination != plan.destination }
        skips = elsewhere.isEmpty ? nil : elsewhere.map { lot in
            "Signed \(lot.offer.lane.name) stays aboard, still due at \(catalog.portName(lot.destination)) by \(GameTimeText.stamp(lot.dueAt))."
        }.joined(separator: " ")
        kind = plan.offer?.lane.name ?? (plan.cabin != nil ? "Cabin"
            : !onTime.isEmpty ? (spot.isEmpty ? "Signed freight" : "Signed freight + spot sale")
            : !here.isEmpty ? (spot.isEmpty ? "Signed freight, late" : "Spot sale · signed freight late")
            : "Spot estimate")
    }
}
