import GameCore
import SwiftUI

struct MarketView: View {
    let dock: Dock
    @Binding var ticket: MarketTicket
    let dealer: (ShipHullID) -> Void
    @State private var surrender: SurrenderRequest?
    @State private var showSupply = false
    @Environment(\.openWire) private var openWire
    @Environment(\.openOrders) private var openOrders

    // A short window can scroll the quote and dispatch without hiding the order key.
    private var pinOrder: Bool {
        let height = dock.layout.workHeight
        return !dock.compact && (height < 310 || (height < 480 && dock.store.guide.current == .margin))
    }

    private var canCarry: Bool {
        dock.catalog.hasStorage(for: ticket.item, in: dock.ship.configuration.bay)
    }

    private var goods: [CommodityDefinition] {
        let featured = dock.featuredCargo
        return dock.catalog.commodities.values.sorted { a, b in
            if a.id == b.id { return false }
            if a.id == featured { return true }
            if b.id == featured { return false }
            return a.displayName < b.displayName
        }
    }

    var body: some View {
        let listings = goods
        let rowHeight = dock.layout.marketRowHeight(goods: listings.count)
        Workbench(compact: dock.compact, detailOpen: ticket.editing) {
            WorkPane {
                VStack(spacing: 0) {
                    if dock.compact { StationRadio(dock: dock) }
                    boardHeader
                    VoyagePlanStrip(dock: dock)
                    ForEach(listings, id: \.id) { good in
                        if let prices = try? dock.state.pricing(at: dock.port, for: good.id, catalog: dock.catalog) {
                            row(good, prices, height: rowHeight)
                        }
                    }
                    if dock.layout.extended && !dock.layout.tallDesk {
                        HoldList(dock: dock)
                    }
                }
            }
        } detail: {
            let quote = Result {
                try dock.state.orderQuote(ticket.side, commodity: ticket.item, quantity: ticket.count,
                                          station: dock.port, ship: dock.ship.id, catalog: dock.catalog)
            }
            VStack(spacing: 0) {
                if ticket.showBuyers && !dock.layout.extended && canCarry {
                    PanelBack(label: "order ticket") { ticket.showBuyers = false }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14)
                    DockRule()
                } else if dock.compact {
                    HStack {
                        PanelBack(label: "Market") { ticket.editing = false }
                        Spacer()
                        if canCarry { buyerLink }
                    }.padding(.horizontal, 14)
                    DockRule()
                }
                WorkPane {
                    VStack(alignment: .leading, spacing: 0) {
                        orderPanel(quote)
                        if dock.layout.tallDesk {
                            Spacer(minLength: 0)
                            DockRule()
                            HoldList(dock: dock).background(PortPalette.deepSteel)
                        }
                    }
                    .frame(minHeight: dock.layout.tallDesk ? dock.layout.workHeight : nil,
                           alignment: .topLeading)
                }
                .id(ticket.showBuyers ? "buyers" : ticket.item.rawValue)
                if pinOrder && !ticket.showBuyers && dock.state.orders.active == nil, case .success(let order) = quote,
                   let item = dock.catalog.commodities[ticket.item] {
                    confirm(order, item: item)
                        .padding(.horizontal, 20).padding(.vertical, 6)
                        .overlay(alignment: .top) { DockRule() }
                }
            }
        }
        .onChange(of: ticket.item) { ticket.showBuyers = false }
        .onChange(of: ticket.editing) { if !ticket.editing { ticket.showBuyers = false } }
        .gameWorkspace(isPresented: $showSupply) {
            // Drawn by the window's host: everything it needs is passed in.
            GameWorkspace("Supply chain", department: "Exchange · \(dock.catalog.portName(dock.port))",
                          identifier: "supply.workspace", maxSize: SupplyChainView.largest) {
                SupplyChainView(dock: dock, item: ticket.item) { item in
                    ticket = MarketTicket(item: item, side: dock.ship.freeCargo[item, default: 0] > 0 ? .sell : .buy, editing: true)
                }
            }
        }
        .gameDialog(item: $surrender) { request in
            SurrenderDecision.dialog(dock: dock, request: request) { ticket.count = 1 }
        }
    }

    private func orderPanel(_ quote: Result<OrderQuote, Error>) -> some View {
        VStack(alignment: .leading, spacing: pinOrder ? 6 : 10) {
            if let definition = dock.catalog.commodities[ticket.item],
               let book = try? dock.state.pricing(at: dock.port, for: ticket.item, catalog: dock.catalog) {
                if canCarry && ticket.showBuyers && !dock.layout.extended {
                    buyers
                } else {
                    order(definition, book, quote: quote)
                    if canCarry && dock.layout.extended {
                        DockRule().padding(.top, 9)
                        buyers
                    }
                }
            }
        }
        .padding(.horizontal, dock.compact ? 14 : 20)
        .padding(.top, dock.compact ? 0 : pinOrder ? 6 : 12)
        .padding(.bottom, 16)
    }

    private var boardHeader: some View {
        HStack(spacing: dock.compact ? 4 : 8) {
            Text("Exchange").font(.system(size: dock.compact ? 18 : 21, weight: .bold))
            Spacer(minLength: 0)
            column("Stock").help("How many items the station has for sale.")
            column("Buy").help("What you pay for the next item. Buying more can raise the price.")
            column("Sell").help("What the station pays for the next item. Selling more can lower the bid.")
            column("Held").help("Items aboard your active ship, including opening cargo. A lock counts units signed for delivery elsewhere. Only free units sell here.")
        }
        .padding(.leading, dock.compact ? 13 : 21)
        .padding(.trailing, dock.compact ? 13 : 22)
        .frame(minHeight: dock.compact ? (dock.layout.short ? 38 : 42) : 51)
        .background(PortPalette.instrument)
        .overlay(alignment: .bottom) { DockRule() }
    }

    private func column(_ label: String) -> some View {
        InstrumentLabel(label).lineLimit(1).minimumScaleFactor(0.78)
            .frame(width: dock.layout.columnWidth, alignment: .trailing)
    }

    private func number(_ value: Int?, tone: Color = PortPalette.ink) -> some View {
        Text(value?.formatted() ?? "—")
            .font(.system(size: dock.compact ? 15 : 17, weight: .semibold, design: .monospaced))
            .lineLimit(1).minimumScaleFactor(0.75)
            .frame(width: dock.layout.columnWidth, alignment: .trailing)
            .foregroundStyle(value == nil ? PortPalette.secondaryInk : tone)
            .monospacedDigit()
    }

    /// Everything aboard, level with the other prices, with a lock line for
    /// the signed part hung just below it when there is one. The shortest
    /// rows lift the pair a few points so the lock clears the row rule.
    private func heldCell(_ goods: HeldGoods, height: CGFloat) -> some View {
        number(goods.total, tone: goods.free > 0 ? PortPalette.good : PortPalette.secondaryInk)
            .overlay(alignment: .bottomTrailing) {
                if goods.signed > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "lock.fill")
                        Text(goods.signed.formatted())
                    }
                    .font(.system(size: dock.compact ? 10 : 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(PortPalette.instrumentBlue)
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .frame(width: dock.layout.columnWidth, alignment: .trailing)
                    .alignmentGuide(.bottom) { $0[.top] - 1 }
                }
            }
            .offset(y: goods.signed > 0 ? min(0, height / 2 - 26.5) : 0)
    }

    private func row(_ good: CommodityDefinition, _ book: MarketPricing, height: CGFloat) -> some View {
        let selected = !dock.compact && ticket.item == good.id
        // Held shows everything aboard. Signed freight is never for sale
        // here: only free units open a sell ticket.
        let goods = HeldGoods(good.id, on: dock.ship, catalog: dock.catalog)
        let held = goods.free
        let importing = book.pressureMilliPerDay < 0
        let signal = dock.state.news(at: dock.port, commodity: good.id).first
        return Button {
            ticket.showBuyers = false
            ticket = MarketTicket(item: good.id, side: ticket.side == .sell && held > 0 ? .sell : .buy, editing: true)
        } label: {
            HStack(spacing: dock.compact ? 4 : 8) {
                CommodityIcon(id: good.id, size: dock.compact || height < 56 ? 36 : 46)
                    .padding(.trailing, dock.compact ? 1 : 6)
                VStack(alignment: .leading, spacing: 3) {
                    Text(good.displayName)
                        .font(.system(size: dock.compact ? 15 : 17, weight: .semibold))
                        .foregroundStyle(selected ? PortPalette.brass : PortPalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        Image(systemName: importing ? "arrow.down.left" : "arrow.up.right")
                            .foregroundStyle(importing ? PortPalette.good : PortPalette.instrumentBlue)
                        if let signal {
                            Text(signal.marketLabel(at: dock.state.currentTime, port: dock.port, item: good.id))
                                .foregroundStyle(signal.tone(at: dock.state.currentTime, port: dock.port, commodity: good.id))
                                .help(signal.headline)
                        } else {
                            Text(importing ? "Import" : "Export")
                        }
                        Text("· \(good.cargoUnitsPerItem) u")
                        if good.storage != nil {
                            Image(systemName: "snowflake").accessibilityLabel("Cryogenic tanks required")
                        }
                    }
                    .font(.system(size: dock.compact ? 11 : 12, weight: .medium))
                    .foregroundStyle(PortPalette.secondaryInk).lineLimit(1).minimumScaleFactor(0.78)
                }
                Spacer(minLength: 0)
                number(book.listing.stock, tone: PortPalette.secondaryInk)
                number(book.ask)
                number(book.bid)
                heldCell(goods, height: height)
            }
            .padding(.leading, dock.compact ? 9 : 16)
            .padding(.trailing, dock.compact ? 13 : 22)
            .padding(.vertical, height <= 48 ? 3 : 5)
            .frame(minHeight: height)
            .modifier(SelectionRow(selected: selected))
        }
        .buttonStyle(.console)
        .accessibilityLabel("\(good.displayName), \(book.listing.stock) in stock, buy \(book.ask.map(String.init) ?? "unavailable"), sell \(book.bid.map(String.init) ?? "unavailable"), \(goods.spoken). \(signal?.headline ?? "")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("exchange.\(good.id.rawValue)")
        .consoleHelp("Review prices and quantities for \(good.displayName). "
                     + (goods.protectedNote.map { "\($0). Only free units sell here. " } ?? "")
                     + "Opening the ticket costs nothing.")
    }

    @ViewBuilder private func order(_ item: CommodityDefinition, _ book: MarketPricing,
                                      quote: Result<OrderQuote, Error>) -> some View {
        let held = dock.ship.freeCargo[item.id, default: 0]
        let signed = dock.ship.cargo[item.id, default: 0] - held
        let owedAt = HeldGoods(item.id, on: dock.ship, catalog: dock.catalog).owedAt
        let maxOrder = dock.state.maximumOrder(ticket.side, for: item.id, catalog: dock.catalog)
        let limit = ticket.side == .sell && book.warehouseRoom == 0 ? held : maxOrder
        HStack(spacing: 11) {
            CommodityIcon(id: item.id, size: 47)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.displayName).font(.system(size: 21, weight: .bold))
                ViewThatFits(in: .horizontal) {
                    Text("\(held) free\(signed > 0 ? " · \(signed) signed for \(owedAt)" : " aboard")  ·  \(item.cargoUnitsPerItem) hold per item")
                    Text("\(held) free\(signed > 0 ? " · \(signed) signed for \(owedAt)" : "") · \(item.cargoUnitsPerItem) u each")
                    Text("\(held) free\(signed > 0 ? " · \(signed) signed" : "") · \(item.cargoUnitsPerItem) u each")
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                .lineLimit(1).minimumScaleFactor(0.80)
            }
            Spacer(minLength: 0)
            if dock.compact {
                VStack(alignment: .trailing, spacing: 4) {
                    Text("Buy  \(book.ask?.credits ?? "—")")
                    Text("Sell  \(book.bid?.credits ?? "—")")
                        .foregroundStyle(PortPalette.good)
                }
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .fixedSize()
            } else if canCarry && !dock.layout.extended { buyerLink }
        }
        if let event = dock.state.news(at: dock.port, commodity: item.id).first {
            Button { openWire(event, dock: dock) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                    Text(event.title(at: dock.state.currentTime)).font(.callout.bold()).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    InstrumentLabel(event.phase(at: dock.state.currentTime, port: dock.port, commodity: item.id).rawValue, tone: event.tone(at: dock.state.currentTime, port: dock.port))
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
                .foregroundStyle(PortPalette.keyLight).frame(minHeight: 35).contentShape(Rectangle())
            }.buttonStyle(.console).accessibilityIdentifier("wire.exchange")
        }
        if let market = dock.state.markets[dock.port], let site = market.industrySite(in: dock.catalog),
           item.id == site.input || item.id == site.output, let notice = market.industry {
            IndustryLink(dock: dock, notice: notice, label: site.name + " · " + notice.change.description)
                .accessibilityIdentifier("exchange.industry")
        }
        if let report = dock.store.works.first(where: {
            let site = $0.plan
            return site.station == dock.port && (item.id == site.evidence ||
                (!$0.phase.collecting && [site.recipe.input, site.recipe.output, site.provisions, site.construction.commodity].contains(item.id)))
        }) {
            let detail = report.phase.collecting ? "\(report.shortfall) needed · \(report.unitsThisYear)/\(report.plan.annualUnits) credited this year" : nil
            WorksLink(report: report, catalog: dock.catalog, detail: detail) { openWire.works(report.id, dock: dock) }
        } else if let mill = dock.catalog.workshops.first(where: {
            $0.station == dock.port && [$0.recipe.input, $0.recipe.output].contains(item.id)
        }) {
            Button { openWire.works(mill.id, dock: dock) } label: {
                Label(mill.name + " · " + dock.catalog.good(mill.recipe.input) + " → " + dock.catalog.good(mill.recipe.output),
                      systemImage: "gearshape.2.fill")
                    .font(.callout.bold()).foregroundStyle(PortPalette.keyLight).frame(minHeight: 38)
            }.buttonStyle(.console).accessibilityIdentifier("works.mill")
        }
        let pressure = Double(abs(book.pressureMilliPerDay)) / 1_000
        let pressureValue = pressure.formatted(.number.precision(.fractionLength(2...3)))
        let marketFlow = Button { showSupply = true } label: {
            HStack(spacing: 7) {
                Image(systemName: "gearshape.2.fill")
                VStack(alignment: .leading, spacing: 2) {
                    Text("Supply chain").font(.callout.bold())
                    Text("\(book.pressureMilliPerDay < 0 ? "Demand" : "Supply") \(pressureValue)/day  ·  Room for \(book.warehouseRoom)")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .multilineTextAlignment(.leading).foregroundStyle(PortPalette.instrumentBlue)
            .frame(minHeight: 40).contentShape(Rectangle())
        }.buttonStyle(.console).accessibilityIdentifier("exchange.supply")
            .consoleHelp("Trace the ingredients, products and local demand behind this price.")
        // Leave the projected balance and hold in view above the pinned key.
        let flowBelow = pinOrder && dock.store.guide.current == .margin
        if !flowBelow { marketFlow }
        if let brief = dock.localProject, brief.site.station == dock.port,
           let rate = brief.contribution(to: item.id) {
            Button { openWire.project(brief.site, dock: dock) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape.2.fill")
                    Text(brief.site.name + " · " + rate).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(brief.flow?.status == .running ? PortPalette.instrumentBlue : PortPalette.warning)
                .frame(minHeight: 35).contentShape(Rectangle())
            }.buttonStyle(.console).accessibilityIdentifier("exchange.project")
        }
        if let bay = dock.ship.configuration.bay, let hold = try? dock.catalog.stowage(of: dock.ship) {
            Text("\(hold.generalFree) general free  ·  \(dock.catalog.bayLabel(bay)) · \(hold.reservedFree)/\(bay.capacity) free")
                .font(.caption.bold()).foregroundStyle(PortPalette.instrumentBlue)
        }
        if item.id.rawValue == "commodity.fuel" {
            Button { dock.service(.fuel) } label: {
                Label("Cells are cargo. Use the pump for tank fuel.", systemImage: "fuelpump.fill")
                    .font(.callout.weight(.medium)).foregroundStyle(PortPalette.brass)
            }.buttonStyle(.console)
        }
        DockRule()
        if dock.state.orders.active != nil {
            Label("The hold is reserved. Cancel pending orders before trading.", systemImage: "lock.fill")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            Button("Review active orders") { openOrders(.desk) }
                .buttonStyle(StationKeyStyle()).accessibilityIdentifier("exchange.orders")
                .consoleHelp("View the instructions reserving your hold.")
        } else if let required = item.storage, !canCarry {
            storageNotice(required)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack {
                    direction.frame(minWidth: 130, maxWidth: 200)
                    Spacer(minLength: 5)
                    QuantityControl(count: $ticket.count, limit: limit)
                }
                VStack { direction; QuantityControl(count: $ticket.count, limit: limit) }
            }
            switch quote {
            case .success(let order):
                proceeds(order, item: item, maximum: maxOrder)
            case .failure(let error):
                Label((error as? CommandRejection)?.message ?? "Order unavailable", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(PortPalette.warning)
                if maxOrder > 0 {
                    Button("Use maximum · \(maxOrder)") { ticket.count = maxOrder }
                        .buttonStyle(StationKeyStyle())
                } else if ticket.side == .buy, dock.catalog.availableVolume(on: dock.ship, for: item.id) < item.cargoUnitsPerItem {
                    Button("Manage hold") { dock.service(.cargo) }.buttonStyle(StationKeyStyle())
                }
            }
        }
        if flowBelow { marketFlow }
        HStack(spacing: 18) {
            Button { openOrders(.alert(ticket)) } label: {
                Label("Price alert", systemImage: "bell.badge").frame(minHeight: 40)
            }.accessibilityIdentifier("exchange.alert")
                .consoleHelp("Get a report when the market meets your price. Alerts spend nothing.")
            if canCarry, ticket.side == .buy, dock.state.orders.active == nil {
                Button { openOrders(.purchase(ticket)) } label: {
                    Label("Limit buy", systemImage: "clock.badge.checkmark").frame(minHeight: 40)
                }.accessibilityIdentifier("exchange.limit")
                    .consoleHelp("Set a maximum price and budget for an automatic purchase. Review before approving.")
            }
        }
        .buttonStyle(.console).font(.callout.bold()).foregroundStyle(PortPalette.keyLight)
        if dock.state.orders.active == nil, ticket.side == .sell, held >= ticket.count, book.warehouseRoom == 0 {
            Button("Surrender \(ticket.count) for 0 cr…") {
                surrender = SurrenderRequest(item: ticket.item, count: ticket.count, port: dock.port, ship: dock.ship.id,
                                             state: dock.store.state)
            }
            .buttonStyle(.console).font(.callout).foregroundStyle(PortPalette.warning).frame(minHeight: 44)
            .accessibilityIdentifier("exchange.surrender")
            .consoleHelp("Review what leaves the hold. Nothing is removed until you confirm.")
        }
    }

    @ViewBuilder
    private func storageNotice(_ requirement: CargoStorage) -> some View {
        let now = dock.state.currentTime
        let carriers = dock.catalog.hullsByPrice.filter { dock.catalog.storage(of: $0.bay) == requirement }
        let local = carriers.first { $0.factoryPorts(on: now).contains(dock.port) }
        Label("\(requirement.title) tanks required", systemImage: "snowflake")
            .font(.callout.bold()).foregroundStyle(PortPalette.warning)
        Text("\(dock.ship.displayName) can’t load this cargo. You can still compare prices and set an alert.")
            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
        if let model = local ?? carriers.first(where: { !$0.factoryPorts(on: now).isEmpty }) ?? carriers.first {
            Button(local == nil ? "Find " + model.displayName + " dealers" : "View " + model.displayName + " at the yard") {
                dealer(model.id)
            }
            .buttonStyle(StationKeyStyle()).accessibilityIdentifier("exchange.carrier")
        }
    }

    @ViewBuilder private func proceeds(_ order: OrderQuote, item: CommodityDefinition, maximum: Int) -> some View {
        let volume = dock.catalog.cargoUnitsUsed(by: dock.ship)
        let delta = order.side == .buy ? 1 : -1
        let space = volume + delta * order.quantity * item.cargoUnitsPerItem
        let after = dock.state.player.credits - delta * order.total
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            projection("Avg. price", "\(order.averagePrice.formatted(.number.precision(.fractionLength(2)))) cr")
            Spacer(minLength: 0)
            projection("Hold after", "\(space)/\(dock.ship.cargoCapacity)")
            Spacer(minLength: 0)
            projection("Cash after", after.credits)
        }.padding(.vertical, 3)
        .portHint(ticket.reviewing ? .margin(order, ship: dock.ship) : nil)
        if ticket.side == .sell, let basis = try? dock.ship.basis(of: item.id, quantity: order.quantity) {
            AccountLine("Lot cost \(basis.cost.credits)", (order.total - basis.cost).netText, color: (order.total - basis.cost).netColor)
        }
        if ticket.side == .sell, let short = PlannedLoadShortfall(giving: order.quantity, of: item.id, state: dock.store.state) {
            PlanShortNote(short: short, catalog: dock.catalog)
        }
        if !pinOrder { confirm(order, item: item) }
        Text("Maximum \(maximum.itemCount)  ·  Prices adjust with each unit")
            .font(.system(size: 12, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
    }

    private func confirm(_ order: OrderQuote, item: CommodityDefinition) -> some View {
        Button {
            if dock.commit(order) { ticket.count = 1 }
        } label: {
            HStack {
                Text("\(order.side == .buy ? "Buy" : "Sell") \(order.quantity) × \(item.displayName)")
                    .font(.system(size: 16, weight: .bold))
                Spacer(minLength: 6)
                Text(order.total.credits).font(.system(size: 17, weight: .bold, design: .monospaced))
            }
            .padding(.horizontal, 8)
        }
        .buttonStyle(StationKeyStyle(primary: !dock.guidingDispatch, height: 46))
        .accessibilityIdentifier("exchange.commit")
        .consoleHelp(order.side == .buy ? "Spend \(order.total.credits) now and load \(order.quantity) aboard. No flight is booked." : "Sell the oldest \(order.quantity) now for \(order.total.credits).")
    }

    private func projection(_ title: String, _ amount: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            InstrumentLabel(title)
            Text(amount).font(.system(size: 16, weight: .semibold, design: .monospaced))
        }.lineLimit(1).minimumScaleFactor(0.8)
    }

    private var direction: some View {
        Selector(choices: [OrderSide.buy, .sell], selection: Binding(
            get: { ticket.side },
            set: { side in
                ticket.side = side
                ticket.count = 1
            }
        )) { $0 == .buy ? "Buy" : "Sell" }
    }

    private var buyerLink: some View {
        Button { ticket.showBuyers = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                Text("Buyers")
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .foregroundStyle(PortPalette.instrumentBlue)
            .font(.system(size: 14, weight: .bold))
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityLabel("Preview reachable buyers")
        .accessibilityIdentifier("exchange.buyers")
        .consoleHelp("Compare reachable buyers and estimated profit after cargo and fuel. You won’t spend anything.")
    }

    @ViewBuilder private var buyers: some View {
        let count = ticket.side == .buy && dock.state.maximumOrder(.buy, for: ticket.item, catalog: dock.catalog) >= ticket.count
            ? ticket.count : 0
        // Only free units look for a buyer. Signed freight is protected
        // for the buyer it was signed to.
        let held = dock.ship.freeCargo[ticket.item, default: 0]
        let signed = dock.ship.cargo[ticket.item, default: 0] - held
        // Selling with nothing free, the ticket already says the units are
        // signed and for where: nothing more to add here.
        let onlySigned = ticket.side == .sell && held == 0 && signed > 0
        if signed > 0, !onlySigned {
            let ports = Set(dock.ship.consignments.filter { $0.offer.commodity == ticket.item }.map(\.destination))
                .map { dock.catalog.portName($0) }.sorted()
            Text("\(signed) × \(dock.catalog.good(ticket.item)) signed for \(ports.isEmpty ? "another port" : ports.joined(separator: " and ")) is protected and not offered here.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                .accessibilityIdentifier("exchange.signedNote")
        }
        if count + held > 0 {
            let buyers = dock.desk.buyers(for: ticket.item, buying: count)
            let good = dock.catalog.good(ticket.item)
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel("Reachable buyers", detail: "\(count + held) free \(good)")
                // With signed units of this good aboard, say which ones travel.
                let aboard = signed > 0 ? "the \(held) free aboard" : "the \(held) aboard"
                let units = count > 0 && held > 0 ? "\(aboard) plus the \(count) bought"
                    : count > 0 ? "the \(count) bought" : aboard
                Text("Each estimate sells only \(good): \(units), as far as the buyer has room. Other free cargo stays aboard. "
                     + "Leg net is the whole flight: that sale and any signed delivery due there, less cargo cost and fuel.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("buyers.terms")
                if buyers.isEmpty {
                    Text("No buyer in tank range. Check Ship for changes to range.").font(.callout)
                }
                ForEach(buyers.prefix(dock.layout.visibleBuyerCount), id: \.destination) { load in
                    DockRule()
                    buyerRow(BuyerLeg(load, item: ticket.item, offered: count + held, signed: dock.ship.consignments),
                             load: load)
                }
            }
        } else if !onlySigned {
            Text("Choose a quantity you can buy or select cargo already aboard to preview routes.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
        }
    }

    /// Signed freight this leg leaves unpaid, in the warning colour.
    private func unpaidLine(_ text: String, identifier: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .labelStyle(BuyerLineStyle())
            .font(.caption.bold()).foregroundStyle(PortPalette.warning)
            .accessibilityIdentifier(identifier)
    }

    /// One buyer: what this good sells for there, signed freight settled or
    /// kept on that leg, and the whole leg's net, each from the plan's own
    /// forecast. The live bid is shown as today's figure only.
    private func buyerRow(_ leg: BuyerLeg, load: LoadPlan) -> some View {
        let id = load.destination.rawValue
        let catalog = dock.catalog
        let book = try? dock.state.pricing(at: load.destination, for: leg.item, catalog: catalog)
        let bid = BuyerLeg.bidLine(book)
        let status = !load.affordable ? "Short on fuel funds" : load.waitSeconds > 0
            ? "Wait \(GameTimeText.interval(load.waitSeconds))" : load.forecast.quote.burnProfile.rawValue.capitalized
        return Button { dock.plan(PlannerIntent(load)) } label: {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(catalog.portName(load.destination)).font(.callout.bold())
                    Text(leg.saleLine(catalog))
                        .font(.caption.bold()).accessibilityIdentifier("buyers.units.\(id)")
                    if let delivery = leg.deliveryLine(catalog) {
                        Label { Text(delivery) } icon: { Image(systemName: "lock.fill") }
                            .labelStyle(BuyerLineStyle())
                            .font(.caption.bold()).foregroundStyle(PortPalette.instrumentBlue)
                            .accessibilityIdentifier("buyers.signed.\(id)")
                    }
                    if let late = leg.lateLine(catalog) { unpaidLine(late, identifier: "buyers.late.\(id)") }
                    if let refused = leg.refusedLine(catalog) { unpaidLine(refused, identifier: "buyers.refused.\(id)") }
                    if let kept = leg.onwardLine(catalog) {
                        Text(kept).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                            .accessibilityIdentifier("buyers.onward.\(id)")
                    }
                    // Costs and today's bid share a line to keep rows short.
                    Text("\(leg.costLine) · \(bid)").font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .accessibilityIdentifier("buyers.costs.\(id)")
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(leg.net.netText).foregroundStyle(leg.net.netColor)
                        .font(.system(.callout, design: .monospaced, weight: .bold))
                        .accessibilityIdentifier("buyers.net.\(id)")
                    Text("Est. leg net").font(.caption2.weight(.semibold)).foregroundStyle(PortPalette.secondaryInk)
                    Text(status).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                }
                .lineLimit(1).minimumScaleFactor(0.8)
                .layoutPriority(1)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                    .padding(.top, 2)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityLabel(leg.spoken(catalog, bid: bid, status: status))
        .accessibilityHint("Plans this flight. Nothing is bought or sold yet.")
        .accessibilityIdentifier("buyers.row.\(id)")
    }
}

/// The exact cargo the captain asked to give up, from the dock and ship
/// that showed it, with the terms they reviewed. Nothing else may be
/// surrendered on this approval, and changed terms need a fresh review.
struct SurrenderRequest: Equatable {
    let item: CommodityID
    let count: Int
    let port: StationID
    let ship: ShipID
    let reviewed: SurrenderTerms

    /// The request as the boarded hull stands now, or nil away from a
    /// berth or when it is no longer the dock and ship that asked.
    init?(item: CommodityID, count: Int, port asked: StationID? = nil, ship hull: ShipID? = nil, state: GameState) {
        guard let port = state.player.currentStation, let ship = state.player.boardedShip, !state.isTravelling,
              asked.map({ $0 == port }) ?? true, hull.map({ $0 == ship.id }) ?? true,
              let terms = SurrenderTerms(item: item, count: count, state: state) else { return nil }
        self.item = item
        self.count = count
        self.port = port
        self.ship = ship.id
        reviewed = terms
    }
}

/// What a surrender takes and leaves, as the plate shows it: the free and
/// signed units of the good, the cost of the units given up and the
/// planned work it leaves short. A quiet clock or an unrelated edit leaves
/// these alone; a change to any of them is a different decision.
struct SurrenderTerms: Equatable {
    let free: Int
    let signed: Int
    let basis: CargoBasis?
    let plan: PlannedLoadShortfall?

    init?(item: CommodityID, count: Int, state: GameState) {
        guard let ship = state.player.boardedShip else { return nil }
        free = ship.freeCargo[item, default: 0]
        signed = ship.cargo[item, default: 0] - free
        basis = try? ship.basis(of: item, quantity: count)
        plan = PlannedLoadShortfall(giving: count, of: item, state: state)
    }
}

/// The ticket's one line on planned work a sale leaves short.
private struct PlanShortNote: View {
    let short: PlannedLoadShortfall
    let catalog: GameCatalog
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(short.headline(catalog)).font(.callout.weight(.semibold))
                Text(short.detail(catalog)).font(.caption)
                    .foregroundStyle(contrast == .increased ? PortPalette.ink : PortPalette.secondaryInk)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(PortPalette.warning)
        }
        .foregroundStyle(PortPalette.warning)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Warning, " + short.headline(catalog) + ". " + short.detail(catalog))
        .accessibilityIdentifier("exchange.planShort")
    }
}

/// Giving cargo to the dock for nothing when its warehouse is full: what
/// leaves, what it cost, what stays protected and the hold afterwards.
@MainActor
enum SurrenderDecision {
    static func dialog(dock: Dock, request: SurrenderRequest, done: @escaping @MainActor () -> Void) -> GameDialog {
        let catalog = dock.catalog
        let good = catalog.good(request.item)
        let why = blocked(request, state: dock.store.state, catalog: catalog)
        let used = catalog.cargoUnitsUsed(by: dock.ship)
        let confirm = GameDialogAction("Surrender \(request.count)", id: "exchange.surrender.confirm", role: .destructive,
                                       isEnabled: why == nil,
                                       help: why ?? "Give \(request.count) × \(good) to the dock for 0 cr.") {
            // Exactly the reviewed cargo, at the reviewed dock, while nobody here pays for it.
            guard blocked(request, state: dock.store.state, catalog: catalog) == nil else { return }
            if dock.send(.surrender(commodity: request.item, quantity: request.count, station: request.port, ship: request.ship)) {
                done()
            }
        }
        return GameDialog("Surrender cargo?", department: "Cargo hold · \(catalog.portName(request.port))",
                          reading: "Hold \(used)/\(dock.ship.cargoCapacity)",
                          message: "Remove \(request.count) × \(good) from the hold for 0 cr. This cannot be undone.",
                          width: 600, identifier: "exchange.surrender.prompt", actions: [confirm],
                          cancel: GameDialogCancel("Cancel", id: "exchange.surrender.cancel"))
            .emblem { CommodityIcon(id: request.item, size: 64) }
            .details { PlateTerms(rows: terms(dock: dock, request: request), identifier: "exchange.surrender.terms") }
    }

    /// Why this surrender can't go ahead now, or nil.
    static func blocked(_ request: SurrenderRequest, state: GameState, catalog: GameCatalog) -> String? {
        guard state.player.currentStation == request.port, state.player.activeShip == request.ship, !state.isTravelling,
              let ship = state.player.boardedShip else {
            return "You’re no longer docked with this ship."
        }
        if state.orders.active != nil { return "The hold is reserved. Cancel pending orders first." }
        let free = ship.freeCargo[request.item, default: 0]
        if free < request.count { return free == 0 ? "None of it is free aboard now." : "Only \(free) free aboard now." }
        if let book = try? state.pricing(at: request.port, for: request.item, catalog: catalog), book.warehouseRoom > 0 {
            return "The warehouse has room again. Sell it instead."
        }
        if SurrenderTerms(item: request.item, count: request.count, state: state) != request.reviewed {
            return "The hold, the plan or its postings changed since you opened this. Close it and review again."
        }
        return nil
    }

    static func terms(dock: Dock, request: SurrenderRequest) -> [PlateTerms.Row] {
        let catalog = dock.catalog
        let ship = dock.ship
        let good = catalog.good(request.item)
        let units = (catalog.commodities[request.item]?.cargoUnitsPerItem ?? 1) * request.count
        let reviewed = request.reviewed
        let free = reviewed.free
        let signed = reviewed.signed
        var rows: [PlateTerms.Row] = [
            .init("Paid", "0 cr", key: "paid", detail: "The warehouse is full: no bid here", tone: .warning),
        ]
        if let short = reviewed.plan {
            let more = short.added < short.units ? "\(short.added) more than now · " : ""
            rows.append(.init("Planned work", "\(short.units) × \(good) short", key: "plan",
                              detail: more + "Leg to \(catalog.portName(short.leg)) · " + short.detail(catalog), tone: .warning))
        }
        if let basis = reviewed.basis, basis.cost > 0 {
            rows.append(.init("Lot cost", "−" + basis.cost.credits, key: "cost", detail: "Paid earlier, not recovered", tone: .warning))
        }
        let after = catalog.cargoUnitsUsed(by: ship) - units
        rows.append(.init("Hold after", "\(max(0, after))/\(ship.cargoCapacity)", key: "hold",
                          detail: units == 1 ? "Frees 1 hold unit" : "Frees \(units) hold units", tone: .amount))
        if free > request.count {
            rows.append(.init("Stays aboard", "\(free - request.count) × \(good) free", key: "kept",
                              detail: reviewed.plan == nil ? nil : "Not signed · still for the planned work"))
        }
        if signed > 0 {
            let ports = Set(ship.consignments.filter { $0.offer.commodity == request.item }.map(\.destination))
                .map { catalog.portName($0) }.sorted()
            rows.append(.init("Protected", "\(signed) × \(good) signed", key: "protected",
                              detail: "For \(ports.isEmpty ? "another port" : ports.joined(separator: " and ")) · never surrendered",
                              tone: .good))
        }
        return rows
    }
}

/// A wide, single-ticket exchange for watching a dock shift. It uses the
/// station's open ticket and the exact same quote and settlement as Market.
struct DockCounter: View {
    let dock: Dock
    @Binding var ticket: MarketTicket

    var body: some View {
        let limit = dock.state.maximumOrder(ticket.side, for: ticket.item, catalog: dock.catalog)
        let row = dock.layout.workHeight < 100 ? AnyLayout(HStackLayout(spacing: 22)) : AnyLayout(VStackLayout(spacing: 9))
        row {
            HStack(spacing: 16) {
                commodity
                Spacer(minLength: 0)
                Selector(choices: [OrderSide.buy, .sell], selection: Binding(
                    get: { ticket.side },
                    set: { ticket.side = $0; ticket.count = 1 }
                )) { $0 == .buy ? "Buy" : "Sell" }.frame(width: 146)
            }
            HStack(spacing: 18) {
                QuantityControl(count: $ticket.count, limit: limit)
                submit
                Rectangle().fill(PortPalette.seam).frame(width: 1, height: 36)
                fuel
            }
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .padding(.horizontal, 22)
        .frame(maxWidth: 1460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PortPalette.deepSteel)
    }

    private var commodity: some View {
        let name = dock.catalog.good(ticket.item)
        let stock = dock.state.markets[dock.port]?.listings[ticket.item]?.stock ?? 0
        let held = dock.ship.freeCargo[ticket.item, default: 0]
        return Menu {
            ForEach(dock.catalog.commodities.values.sorted { $0.displayName < $1.displayName }, id: \.id) { good in
                Button(good.displayName) {
                    ticket = MarketTicket(item: good.id, side: ticket.side)
                }
            }
        } label: {
            HStack(spacing: 11) {
                CommodityIcon(id: ticket.item, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline)
                    Text("\(held) free aboard  ·  \(stock) in stock")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                }
                Image(systemName: "chevron.up.chevron.down").font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }
            .frame(minWidth: 196, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.console)
        .menuIndicator(.hidden)
        .accessibilityLabel("Select cargo, \(name), \(held) aboard, \(stock) in stock")
        .accessibilityIdentifier("dock.cargo")
        .consoleHelp("Choose cargo for the dockside order ticket.")
    }

    @ViewBuilder private var submit: some View {
        let result = Result {
            try dock.state.orderQuote(ticket.side, commodity: ticket.item, quantity: ticket.count,
                                      station: dock.port, ship: dock.ship.id, catalog: dock.catalog)
        }
        let quote = try? result.get()
        Button {
            if let quote, dock.commit(quote) { ticket.count = 1 }
        } label: {
            if let quote {
                HStack(spacing: 6) {
                    Text("\(ticket.side == .buy ? "Buy" : "Sell") × \(quote.quantity)")
                    Spacer(minLength: 2)
                    Text(quote.total.credits).monospacedDigit()
                }
                .padding(.horizontal, 4)
            } else if case .failure(let error) = result {
                Text(reason(for: error))
                    .lineLimit(2).font(.callout.weight(.semibold))
            }
        }
        .buttonStyle(StationKeyStyle(primary: true, height: 48))
        .disabled(quote == nil)
        .frame(minWidth: 175, maxWidth: 300)
        .accessibilityIdentifier("dock.commit")
        .consoleHelp(quote == nil ? "Check available cargo, storage and credits." :
                        shortfall(quote).map { "Sell now. " + $0.headline(dock.catalog) + "." }
                        ?? "Trade the quoted quantity now at this station.")
    }

    /// Planned first-leg work a sale on the counter leaves short, if any.
    private func shortfall(_ quote: OrderQuote?) -> PlannedLoadShortfall? {
        guard let quote, quote.side == .sell else { return nil }
        return PlannedLoadShortfall(giving: quote.quantity, of: quote.commodity, state: dock.store.state)
    }

    private func reason(for error: Error) -> String {
        guard let rejection = error as? CommandRejection else { return "Order unavailable" }
        switch rejection.reason {
        case .cargoFull where dock.catalog.availableVolume(on: dock.ship, for: ticket.item) == 0:
            if let required = dock.catalog.commodities[ticket.item]?.storage {
                return dock.catalog.storage(of: dock.ship.configuration.bay) == required ? "Tanks full" : "Gas carrier required"
            }
            return "Hold full"
        case .insufficientCargo:
            let aboard = dock.ship.freeCargo[ticket.item, default: 0]
            return aboard == 0 ? "None free aboard" : "Only \(aboard) free aboard"
        case .warehouseFull:
            return "Warehouse full"
        default:
            return rejection.message
        }
    }

    private var fuel: some View {
        let units = dock.ship.fuelCapacity - dock.ship.fuel
        let bill = units * dock.station.services.propellantUnitPrice
        return Button {
            dock.send(.refuel(units: units, station: dock.port, ship: dock.ship.id))
        } label: {
            Label(units == 0 ? "Tank full" : "Fill tank · \(bill.credits)", systemImage: "fuelpump.fill")
        }
        .buttonStyle(StationKeyStyle(height: 48))
        .disabled(units <= 0 || bill > dock.state.player.credits)
        .frame(width: 173)
        .accessibilityIdentifier("dock.fill")
        .consoleHelp(units <= 0 ? "The tank is full." : bill > dock.state.player.credits ? "You need more credits for a full tank." : "Buy enough fuel to fill the tank now.")
    }
}

private extension Dock {
    func commit(_ order: OrderQuote) -> Bool {
        let action: GameCommand = order.side == .buy
            ? .buy(commodity: order.commodity, quantity: order.quantity, station: port, ship: ship.id)
            : .sell(commodity: order.commodity, quantity: order.quantity, station: port, ship: ship.id)
        return send(action)
    }
}

/// One reachable buyer, read from the plan's own forecast. The row's net is
/// the whole leg (`VoyageForecast.net`): the spot sale of this good, every
/// signed delivery due at that buyer and any other income, less the FIFO
/// cost of what leaves the hold, fuel and fees. The parts below always add
/// up to it. Presentation only: nothing here reprices or rechooses a buyer.
struct BuyerLeg: Equatable {
    let destination: StationID
    let item: CommodityID
    /// Free units of `item` the estimate offers: those aboard plus any bought.
    let offered: Int
    /// The free units this buyer is projected to take, and their projected proceeds.
    let sold: Int
    let saleProceeds: Int
    /// Signed freight due and paid at this buyer, by good, at its signed terms.
    let delivered: [CommodityID: Int]
    let deliveryPayment: Int
    /// Signed freight that stays aboard, on time, past this buyer. Never part of net.
    let onward: [CommodityID: Int]
    /// Signed freight whose deadline passes before this arrival: it lapses
    /// unpaid wherever it was due. Never part of net.
    let late: [CommodityID: Int]
    /// Signed freight due here on time that this buyer can't receive: it
    /// stays aboard unpaid. Never part of net.
    let refused: [CommodityID: Int]
    /// Fares, sponsorship or another good's sale on the same leg, if any.
    let otherIncome: Int
    /// Cargo cost (FIFO basis of every unit sold or delivered), fuel and fees.
    let costs: Int
    let net: Int
}

extension BuyerLeg {
    /// Read one buyer's plan. Every figure is the plan's own: the sale and
    /// deliveries from `forecastSales`, signed freight left aboard from the
    /// forecast, net from `forecast.net`, and costs as whatever separates
    /// them. `signed` is the hull's consignments, to tell freight that goes
    /// unpaid on this leg from freight carried on to a later port.
    init(_ plan: LoadPlan, item: CommodityID, offered: Int, signed consignments: [Consignment]) {
        let manifest = plan.forecast.manifest
        let spot = manifest.forecastSales.filter { $0.kind == .spot && $0.basis.commodity == item }
        let signed = manifest.forecastSales.filter { $0.kind == .contract || $0.kind == .through }
        destination = plan.destination
        self.item = item
        self.offered = offered
        sold = spot.reduce(0) { $0 + $1.basis.quantity }
        saleProceeds = Self.sum(spot.map(\.proceeds))
        delivered = signed.reduce(into: [:]) { $0[$1.basis.commodity, default: 0] += $1.basis.quantity }
        deliveryPayment = Int(clamping: Int128(manifest.forecastContractPayment) + Int128(manifest.forecastThroughPayment))
        // The forecast delivers only signed freight due here by arrival; the
        // rest stays aboard. Of that, freight past its deadline lapses
        // unpaid, and freight due here that the buyer refuses goes unpaid.
        let arrival = GameTime(elapsedSeconds: plan.forecast.quote.arrivalElapsedSeconds)
        let paid = Set(plan.forecast.throughJobs.map(\.id))
        let unpaid = consignments.filter { !paid.contains($0.id) }
        var left = plan.forecast.onward
        func take(_ jobs: [Consignment]) -> [CommodityID: Int] {
            jobs.reduce(into: [:]) { taken, job in
                let units = min(job.offer.quantity, left[job.offer.commodity, default: 0])
                guard units > 0 else { return }
                taken[job.offer.commodity, default: 0] += units
                left[job.offer.commodity, default: 0] -= units
            }
        }
        late = take(unpaid.filter { $0.dueAt < arrival })
        refused = take(unpaid.filter { $0.dueAt >= arrival && $0.destination == plan.destination })
        onward = left.filter { $0.value > 0 }
        net = plan.forecast.net
        let proceeds = Int128(manifest.forecastProceeds)
        otherIncome = Int(clamping: proceeds - Int128(saleProceeds) - Int128(deliveryPayment))
        costs = Int(clamping: proceeds - Int128(net))
    }

    private static func sum(_ values: [Int]) -> Int { Int(clamping: values.reduce(Int128(0)) { $0 + Int128($1) }) }

    /// "6 signed Water", or "2 signed Machinery, 6 signed Water" by name.
    private static func signed(_ units: [CommodityID: Int], _ catalog: GameCatalog) -> String {
        units.filter { $0.value > 0 }.map { (name: catalog.good($0.key), count: $0.value) }
            .sorted { $0.name < $1.name }.map { "\($0.count.formatted()) signed \($0.name)" }.joined(separator: ", ")
    }

    /// This good's free units at this buyer: all, some or none of those offered.
    func saleLine(_ catalog: GameCatalog) -> String {
        let good = catalog.good(item)
        guard sold > 0 else { return "Takes none of the \(offered.formatted()) free \(good)" }
        return "Sells \(sold.formatted()) of \(offered.formatted()) free \(good) · est. \(saleProceeds.credits)"
    }

    /// Signed freight settled at this buyer, which counts toward the leg net.
    func deliveryLine(_ catalog: GameCatalog) -> String? {
        guard !delivered.isEmpty else { return nil }
        return "Delivers \(Self.signed(delivered, catalog)) · pays \(deliveryPayment.credits)"
    }

    /// Signed freight past its deadline on arrival: lapses, never paid.
    func lateLine(_ catalog: GameCatalog) -> String? {
        guard !late.isEmpty else { return nil }
        return "Late for \(Self.signed(late, catalog)) · lapses unpaid"
    }

    /// Signed freight due here that the buyer can't take: unpaid this leg.
    func refusedLine(_ catalog: GameCatalog) -> String? {
        guard !refused.isEmpty else { return nil }
        return "No room for \(Self.signed(refused, catalog)) · unpaid"
    }

    /// Signed freight for a later port, which this leg neither sells nor counts.
    func onwardLine(_ catalog: GameCatalog) -> String? {
        guard !onward.isEmpty else { return nil }
        return "Keeps \(Self.signed(onward, catalog)) aboard"
    }

    /// What the net takes off, and any income beyond the sale and delivery.
    var costLine: String {
        let less = "Less cargo cost and fuel \(costs.credits)"
        return otherIncome == 0 ? less : "\(less) · other \(otherIncome.netText)"
    }

    /// The buyer's bid as it stands now, never a promised price.
    static func bidLine(_ book: MarketPricing?) -> String {
        guard let book, let bid = book.bid else { return "no bid now" }
        return "bid now \(bid.credits), room \(book.warehouseRoom.formatted())"
    }

    /// The whole row for VoiceOver, net first, then how it breaks down.
    func spoken(_ catalog: GameCatalog, bid: String, status: String) -> String {
        let sale = saleLine(catalog).replacingOccurrences(of: " · est. ", with: ", estimated ")
        let parts: [String?] = [catalog.portName(destination), "Estimated leg net \(net.netText)", sale,
                                deliveryLine(catalog), lateLine(catalog), refusedLine(catalog), onwardLine(catalog),
                                costLine, bid.prefix(1).uppercased() + String(bid.dropFirst()), status]
        return parts.compactMap { $0?.replacingOccurrences(of: " · ", with: ", ") }.joined(separator: ". ")
    }
}

/// A small leading icon on a buyer line that wraps under its own text.
private struct BuyerLineStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon.imageScale(.small).accessibilityHidden(true)
            configuration.title
        }
    }
}
