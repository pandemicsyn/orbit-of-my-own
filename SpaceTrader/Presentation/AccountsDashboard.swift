import GameCore
import SwiftUI

struct AccountsOpener: Sendable {
    var open: @MainActor @Sendable () -> Void
}

extension EnvironmentValues {
    @Entry var openAccounts = AccountsOpener {}
}

/// Available in port, at a Starliner gate and in flight. The HUD and the
/// account book use the same store, so authorized work can settle while open.
struct AccountsDashboard: View {
    let store: GameStore
    let close: () -> Void
    var dealer: ((ShipHullID) -> Void)?
    @State private var career = false
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var metric: RunMetric = .net
    @State private var selected: CaptainAccounts.Run.ID?
    private var book: CaptainAccounts { store.forecasts.accounts }
    private var current: CaptainAccounts.Run? {
        book.recent.first { $0.id == selected } ?? book.recent.last
    }

    var body: some View {
        GeometryReader { proxy in
            let width = min(1310, proxy.size.width)
            let columns = width >= 805 && !type.isAccessibilitySize
            let inset: CGFloat = width < 600 ? 15 : 24
            VStack(spacing: 0) {
                header(width: width).padding(.horizontal, inset)
                DockRule()
                if career {
                    CareerDesk(store: store, width: width, inset: inset, dealer: dealer)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            balances(width: width, inset: inset)
                            DockRule()
                            if book.orderLimit > 0 { commitments.padding(.horizontal, inset) }
                            if columns {
                                HStack(alignment: .top, spacing: 0) {
                                    VStack(alignment: .leading, spacing: 0) {
                                        work(inset: inset)
                                        DockRule()
                                        vessels(inset: inset)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                                    cash(inset: inset)
                                        .frame(width: max(325, width * 0.355))
                                        .background(PortPalette.instrument)
                                        .overlay(alignment: .leading) { Rectangle().fill(PortPalette.seam).frame(width: 1) }
                                }
                            } else {
                                work(inset: inset)
                                DockRule()
                                vessels(inset: inset)
                                DockRule()
                                cash(inset: inset)
                            }
                        }
                    }
                }
            }
            .frame(width: width)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(PortPalette.ink)
        .background(PortPalette.deepSteel.ignoresSafeArea())
        .accessibilityIdentifier("accounts.dashboard")
    }

    private func header(width: CGFloat) -> some View {
        HStack(spacing: 13) {
            Image(systemName: "chart.bar.xaxis").font(.title2.bold()).foregroundStyle(PortPalette.brass)
            if store.state.captain != nil {
                Selector(choices: [false, true], selection: $career) { $0 ? "Career" : "Accounts" }
                    .frame(maxWidth: 262).accessibilityIdentifier("accounts.section")
            } else {
                Text("Accounts").font(.system(size: 23, weight: .bold))
            }
            if width >= 905 {
                Rectangle().fill(PortPalette.seam).frame(width: 1, height: 25)
                InstrumentLabel("Captain’s ledger  /  \(GameTimeText.day(store.state.currentTime))")
            }
            Spacer(minLength: 0)
            if width >= 573 {
                InstrumentLabel("\(book.paidTrips) paid \(book.paidTrips == 1 ? "trip" : "trips")", tone: PortPalette.instrumentBlue)
            }
            Button(action: close) {
                Image(systemName: "xmark").font(.headline)
                    .frame(width: 44, height: 44)
                    .background(PortPalette.instrument, in: Circle())
            }
            .buttonStyle(.plain).keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close accounts").accessibilityIdentifier("accounts.close")
        }
        .padding(.vertical, 9)
    }

    private func balances(width: CGFloat, inset: CGFloat) -> some View {
        let count = type.isAccessibilitySize ? 1 : width < 714 ? 2 : 4
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 15), count: count),
                         alignment: .leading, spacing: 14) {
            figure("Wallet", book.balance, tone: PortPalette.keyLight, symbol: "creditcard.fill")
            figure("Cargo at cost", book.cargoCost, tone: PortPalette.ink, symbol: "shippingbox.fill")
            figure("Hull trade-in", book.hullValue, tone: PortPalette.ink, symbol: "arrow.left.arrow.right")
            figure("Total assets", book.assets, tone: PortPalette.instrumentBlue, symbol: "sum")
        }
        .padding(.vertical, 18).padding(.horizontal, inset)
        .background(LinearGradient(colors: [PortPalette.keyTop, PortPalette.instrument],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private func figure(_ label: String, _ amount: Int, tone: Color, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.caption).foregroundStyle(tone)
                InstrumentLabel(label)
            }
            Text(amount.credits).font(.system(size: 23, weight: .bold, design: .monospaced))
                .foregroundStyle(tone).contentTransition(reduceMotion ? .identity : .numericText())
        }
        .lineLimit(1).minimumScaleFactor(0.66)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var commitments: some View {
        let left = book.balance - book.orderLimit
        let detail = left < 0 ? "Later legs need up to \((-left).credits) from incoming payments." :
            "That leaves \(left.credits) before any incoming payments."
        return Label("Approved up to \(book.orderLimit.credits) on pending orders. \(detail)",
                     systemImage: "list.bullet.clipboard")
        .font(.callout).foregroundStyle(left < 0 ? PortPalette.warning : PortPalette.keyLight)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
    }

    private func work(inset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            if let current {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        Text("Recent runs").font(.title3.bold()).fixedSize()
                        Spacer(minLength: 0)
                        mode.frame(width: 244)
                    }
                    VStack(alignment: .leading) {
                        Text("Recent runs").font(.title3.bold())
                        mode
                    }
                }
                RunChart(runs: book.recent, catalog: store.catalog, metric: metric, selection: current.id) { id in
                    selected = id
                }
                detail(current)
                Text("Trip net deducts the cost of cleared cargo, fuel burned and fees. Daily earnings use flight time and work at the cutter.")
                    .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
            } else {
                SectionLabel("Recent runs")
                HStack(spacing: 16) {
                    if let ship = store.state.player.boardedShip, let hull = store.catalog.hulls[ship.hull] {
                        ShipPortrait(finish: ShipFinish(hull, ship: ship)).frame(width: 122, height: 80)
                            .accessibilityHidden(true)
                    }
                    Text("Your first arrival starts the chart. Compare up to eight runs here, including Belt shifts.")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(inset)
    }

    private var mode: some View {
        Selector(choices: RunMetric.allCases, selection: $metric) { $0.rawValue }
    }

    private func detail(_ run: CaptainAccounts.Run) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(run.route(in: store.catalog)).font(.headline)
                Spacer(minLength: 4)
                Text(run.net.netText).font(.system(size: 18, weight: .bold, design: .monospaced))
                    .foregroundStyle(run.net.netColor)
            }
            Text("\(run.name)  ·  \(run.assignment)  ·  \(GameTimeText.duration(run.duration))  ·  \(run.netPerDay.rateText)")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            DockRule()
            HStack(spacing: 14) {
                subtotal("Proceeds", run.proceeds)
                subtotal("Cargo cost", run.cargoCost)
                subtotal(run.fees > 0 ? "Fuel + fees" : "Fuel", run.fuelCost + run.fees)
            }
            if run.unsold > 0 {
                Label("\(run.unsold.itemCount) unsold on arrival record", systemImage: "shippingbox")
                    .font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 13)
        .background(PortPalette.instrument, in: ClippedPlate(cut: 7))
        .overlay { ClippedPlate(cut: 7).stroke(PortPalette.seam) }
    }

    private func subtotal(_ label: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(label)
            Text(value.credits).font(.system(size: 14, weight: .bold, design: .monospaced))
        }
        .lineLimit(1).minimumScaleFactor(0.68).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func vessels(inset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            SectionLabel("Ship register", detail: "\(book.holdings.count) owned")
            ForEach(book.holdings) { holding in
                let ship = holding.ship
                let totals = ship.record.captain
                HStack(spacing: 14) {
                    if let model = store.catalog.hulls[ship.hull] {
                        ShipPortrait(finish: ShipFinish(model, ship: ship)).frame(width: 88, height: 60)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ship.displayName).font(.headline)
                        Text(holding.station.map(store.catalog.portName) ?? "In transit")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(totals.net.netText).font(.system(.headline, design: .monospaced))
                            .foregroundStyle(totals.net.netColor)
                        Text("\(totals.voyages) \(totals.voyages == 1 ? "run" : "runs")")
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityElement(children: .combine)
                HStack(spacing: 13) {
                    subtotal("Trade-in", holding.tradeValue)
                    subtotal("Cargo", holding.cargoCost)
                    subtotal("Service paid", ship.record.serviceSpend)
                }
                DockRule()
            }
            Text("Ship net covers your runs on each hull. Assets include hull trade-in values and cargo at cost. Stored parts, fuel and future payments are excluded.")
                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
        }
        .padding(inset)
    }

    private func cash(inset: CGFloat) -> some View {
        let flow = book.cash
        return VStack(alignment: .leading, spacing: 12) {
            SectionLabel("Cash flow", detail: "Career")
            movement("Money in", book.inflow, PortPalette.good)
            AccountLine("Spot sales", flow.spotSales.credits)
            AccountLine("Deliveries & shifts", (flow.deliveries - book.passengerIncome).credits)
            AccountLine("Passenger fares (\(store.state.ledger.passengersCarried))", book.passengerIncome.credits)
            AccountLine("Trade-in credit", flow.tradeIns.credits)
            DockRule().padding(.vertical, 3)
            movement("Money out", book.outflow, PortPalette.warning)
            AccountLine("Cargo purchases", flow.stockBought.credits)
            AccountLine("Fuel purchases", flow.propellant.credits)
            AccountLine("Equipment & rigging", flow.fittings.credits)
            AccountLine("Service", flow.service.credits)
            AccountLine("Ship purchases", flow.shipsBought.credits)
            AccountLine("Starliner tickets", flow.fares.credits)
            if flow.wire > 0 { AccountLine("Wire agreements", flow.wire.credits) }
            DockRule().padding(.vertical, 3)
            HStack {
                Text("Wallet change").font(.headline)
                Spacer()
                Text(flow.change.netText).font(.system(.headline, design: .monospaced).bold())
                    .foregroundStyle(flow.change.netColor)
            }
            .lineLimit(1).minimumScaleFactor(0.73)
            Text("This tracks credits paid and received. Cargo lowers your balance when you buy it. Its cost reaches trip net when it leaves your hold.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(inset)
    }

    private func movement(_ title: String, _ amount: Int, _ tone: Color) -> some View {
        VStack(spacing: 7) {
            AccountLine(title, amount.credits, color: tone)
            ResourceGauge(value: amount, capacity: max(1, book.inflow, book.outflow), color: tone)
                .accessibilityHidden(true)
        }
    }
}

private extension CaptainAccounts.Run {
    func route(in catalog: GameCatalog) -> String {
        if case .belt = id { return "\(catalog.portName(origin)) · Belt shift" }
        return "\(catalog.portName(origin)) → \(catalog.portName(destination))"
    }
}

private enum RunMetric: String, CaseIterable {
    case net = "Trip net", daily = "Per day"

    func value(_ run: CaptainAccounts.Run) -> Double {
        self == .net ? Double(run.net) : run.netPerDay
    }
}

/// A shared zero line makes a loss legible even with one profitable run.
/// Each column is a keyboard and VoiceOver target, including zero-value runs.
private struct RunChart: View {
    let runs: [CaptainAccounts.Run]
    let catalog: GameCatalog
    let metric: RunMetric
    let selection: CaptainAccounts.Run.ID
    let select: (CaptainAccounts.Run.ID) -> Void
    @Environment(\.consoleSound) private var console

    var body: some View {
        let values = runs.map(metric.value)
        let high = max(0, values.max() ?? 0)
        let low = min(0, values.min() ?? 0)
        let range = max(high - low, 0.001)
        let extent: CGFloat = 90
        let zero = 22 + (high == low ? 1 : CGFloat(high / range)) * extent
        return HStack(spacing: 0) {
            ForEach(runs) { run in
                let chosen = run.id == selection
                let value = metric.value(run)
                let tone = run.net == 0 ? PortPalette.secondaryInk : run.net.netColor
                let height = max(2, CGFloat(abs(value) / range) * extent)
                let top = value >= 0 ? zero - height : zero
                let precision = metric == .net ? 0 : abs(value) < 10 ? 2 : 1
                let label = abs(value) < 100_000
                    ? value.formatted(.number.grouping(.never).precision(.fractionLength(0...precision)))
                    : value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
                Button {
                    if !chosen { console(); select(run.id) }
                } label: {
                    GeometryReader { proxy in
                        let width = proxy.size.width
                        let bar = min(44, width * 0.62)
                        ZStack(alignment: .topLeading) {
                            if chosen {
                                Rectangle().fill(PortPalette.instrumentBlue.opacity(0.085))
                                    .overlay(alignment: .bottom) { Rectangle().fill(PortPalette.instrumentBlue).frame(height: 2) }
                            }
                            Rectangle().fill(PortPalette.seam).frame(height: 1).offset(y: zero)
                            Rectangle().fill(LinearGradient(colors: [tone.opacity(chosen ? 1 : 0.77), tone.opacity(0.34)],
                                                             startPoint: value >= 0 ? .top : .bottom,
                                                             endPoint: value >= 0 ? .bottom : .top))
                                .overlay(alignment: value >= 0 ? .top : .bottom) { Rectangle().fill(tone).frame(height: 2) }
                                .frame(width: bar, height: height).offset(x: (width - bar) / 2, y: top)
                            Text(label).font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundStyle(chosen ? PortPalette.ink : tone)
                                .frame(width: width - 2, height: 18)
                                .offset(x: 1, y: value >= 0 ? top - 20 : top + height + 2)
                            Text("D\(run.arrived.elapsedSeconds / 86_400)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(chosen ? PortPalette.instrumentBlue : PortPalette.secondaryInk)
                                .frame(width: width - 2).offset(x: 1, y: 136)
                        }
                        .lineLimit(1).minimumScaleFactor(0.68)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(run.route(in: catalog)), \(GameTimeText.day(run.arrived))")
                .accessibilityValue("\(run.net.netText), \(run.netPerDay.rateText)")
                .accessibilityHint("Show this run’s costs")
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .frame(height: 158)
        .background {
            VStack(spacing: 0) {
                ForEach(0..<4) { _ in
                    DockRule().opacity(0.45)
                    Spacer(minLength: 0)
                }
            }.padding(.bottom, 24)
        }
    }
}
