import GameCore
import SwiftUI

/// Read the physical recipe and market together. Browsing ingredients is
/// local to the workspace until the captain asks to open a particular ticket.
/// Shown by the window's host as a `GameWorkspace`: close with `gameDismiss`.
struct SupplyChainView: View {
    /// Room for a good's production lines beside the nine ports, with the
    /// ticket key close beneath them. A longer recipe list scrolls.
    static let largest = CGSize(width: 1_360, height: 800)

    let dock: Dock
    @State private var item: CommodityID
    /// Set once the ticket is handed off, so a repeated click can't open
    /// a second one while the workspace closes.
    @State private var handedOff = false
    /// Keyboard focus starts on the ticket key, so Return and Escape answer
    /// here even when another plate held focus before this one opened.
    @FocusState private var ticketFocused: Bool
    let trade: (CommodityID) -> Void
    @Environment(\.gameDismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast

    init(dock: Dock, item: CommodityID, trade: @escaping (CommodityID) -> Void) {
        self.dock = dock
        _item = State(initialValue: item)
        self.trade = trade
    }

    private var catalog: GameCatalog { dock.catalog }
    private var plants: [FactoryReport] {
        catalog.economyRecipes.keys.compactMap { try? dock.state.factories(at: $0, catalog: catalog) }
            .flatMap { $0 }.filter { $0.recipe.uses(item) }
            .sorted {
                if ($0.recipe.output.item == item) != ($1.recipe.output.item == item) {
                    return $0.recipe.output.item == item
                }
                return $0.id < $1.id
            }
    }

    private struct Row: Identifiable {
        let id: StationID
        let book: MarketPricing
    }
    private var rows: [Row] {
        catalog.stations.keys.compactMap { id in
            (try? dock.state.pricing(at: id, for: item, catalog: catalog)).map { Row(id: id, book: $0) }
        }.sorted {
            let a = $0.book.pressureMilliPerDay, b = $1.book.pressureMilliPerDay
            return a == b ? $0.id.rawValue < $1.id.rawValue : a > b
        }
    }

    private var soft: Color { contrast == .increased ? PortPalette.ink : PortPalette.secondaryInk }

    var body: some View {
        let lines = plants
        let ports = rows
        GeometryReader { proxy in
            let wide = proxy.size.width >= 900
            VStack(spacing: 0) {
                subject(ports.first { $0.id == dock.port }, wide: wide)
                DockRule()
                Group {
                    if wide {
                        HStack(alignment: .top, spacing: 0) {
                            ScrollView { production(lines, columns: proxy.size.width >= 1_300 ? 2 : 1).padding(20) }
                                .frame(maxWidth: .infinity)
                            Rectangle().fill(PortPalette.seam).frame(width: 1)
                            ScrollView { marketTable(ports).padding(20) }
                                .frame(width: min(560, proxy.size.width * 0.46))
                                .background(PortPalette.deepSteel.opacity(0.55))
                        }
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                production(lines, columns: 1)
                                DockRule()
                                marketTable(ports)
                            }.padding(17)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(item)
                DockRule()
                footer(wide: wide)
            }
        }
        .foregroundStyle(PortPalette.ink)
        .defaultFocus($ticketFocused, true)
        .onAppear { ticketFocused = true }
    }

    // MARK: Subject

    /// The good being followed, the menu to follow another and its price here.
    private func subject(_ here: Row?, wide: Bool) -> some View {
        let name = catalog.good(item)
        return HStack(alignment: .center, spacing: 16) {
            CommodityIcon(id: item, size: wide ? 64 : 48)
                .padding(6)
                .instrumentWell(cut: 6)
            VStack(alignment: .leading, spacing: 6) {
                ConsoleMenu("Commodity", value: name, showsTitle: true) {
                    ForEach(catalog.commodities.values.sorted { $0.displayName < $1.displayName }, id: \.id) { good in
                        Button(good.displayName) { item = good.id }
                    }
                }
                .frame(maxWidth: 340, alignment: .leading)
                .accessibilityIdentifier("supply.commodity")
                .consoleHelp("Follow another good through the network. Nothing is traded.")
                if let detail = catalog.product(item)?.detail {
                    Text(detail).font(.callout).foregroundStyle(soft)
                        .lineLimit(wide ? 2 : 3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let here, wide {
                HStack(spacing: 18) {
                    reading("Buy here", here.book.ask?.credits ?? "—", PortPalette.ink)
                    reading("Sell here", here.book.bid?.credits ?? "—", PortPalette.good)
                    reading("Net/day", rate(here.book.pressureMilliPerDay, signed: true),
                            here.book.pressureMilliPerDay < 0 ? PortPalette.warning : PortPalette.good)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .instrumentWell(cut: 6)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .background(PortPalette.instrument)
    }

    private func reading(_ label: String, _ value: String, _ tone: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            InstrumentLabel(label)
            Text(value).font(.system(size: 17, weight: .bold, design: .monospaced)).foregroundStyle(tone)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    // MARK: Production

    @ViewBuilder
    private func production(_ lines: [FactoryReport], columns: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionLabel("Production", detail: lines.isEmpty ? "No plant uses it" : "\(lines.count) line\(lines.count == 1 ? "" : "s") · per game day")
            if lines.isEmpty {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "shippingbox.and.arrow.backward").font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(PortPalette.instrumentBlue).accessibilityHidden(true)
                    Text("No plant makes or uses \(catalog.good(item)). Its price follows station stock, local demand and the ships that carry it.")
                        .font(.callout).foregroundStyle(PortPalette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .instrumentWell(cut: 6)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("supply.noPlant")
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: columns),
                          alignment: .leading, spacing: 14) {
                    ForEach(lines) { factory($0) }
                }
            }
            Text("Local flow includes production and use before independent cargo traffic. Prices are for the next unit. A shipment can move the price.")
                .font(.caption).foregroundStyle(soft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rate(_ milli: Int, signed: Bool = false) -> String {
        let amount = (Double(milli) / 1_000).formatted(.number.precision(.fractionLength(2...3)))
        return signed && milli > 0 ? "+" + amount : amount
    }

    private func factory(_ report: FactoryReport) -> some View {
        let line = report.recipe
        let output = line.output
        let missing = report.missing.map(catalog.good).joined(separator: ", ")
        let tone = report.runningAtCapacity ? PortPalette.good : PortPalette.warning
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                WorldBadge(port: line.station, catalog: catalog, size: 22)
                Text(line.name).font(.headline)
                Spacer(minLength: 5)
                InstrumentLabel(catalog.portName(line.station), tone: soft)
            }
            ForEach(line.inputs, id: \.item) { part in
                ingredient(part, port: line.station, output: false, short: report.missing.contains(part.item))
            }
            if !line.inputs.isEmpty { DockRule() }
            ingredient(output, port: line.station, output: true, short: false)
            HStack {
                Image(systemName: report.runningAtCapacity ? "gearshape.2.fill" : "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
                Text("\(rate(report.outputMilli)) of \(rate(output.units * line.batchesMilliPerDay))/day")
                    .monospacedDigit().font(.callout.bold())
                Spacer(minLength: 6)
                Text(report.runningAtCapacity ? "Full shift" : report.outputMilli == 0 ? "Stopped" : "Short shift")
                    .font(.caption.weight(.semibold))
            }.foregroundStyle(tone)
            if !missing.isEmpty {
                Text("Deliver \(missing) to \(catalog.portName(line.station)) to restore the line.").font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if report.storageLimited {
                Text("Buy \(catalog.good(output.item)) at \(catalog.portName(line.station)) to clear space for tomorrow’s shift.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(13)
        .background(PortPalette.instrument, in: ClippedPlate(cut: 7))
        .overlay { ClippedPlate(cut: 7).stroke(PortPalette.seam) }
        .overlay(alignment: .leading) { Rectangle().fill(tone).frame(width: 3).padding(.vertical, 9) }
        .accessibilityElement(children: .contain)
    }

    private func ingredient(_ amount: EconomyModule.Recipe.Amount, port: StationID, output: Bool, short: Bool) -> some View {
        let stock = dock.state.markets[port]?.listings[amount.item]?.stock ?? 0
        let row = HStack(spacing: 7) {
            CommodityIcon(id: amount.item, size: 30)
            Text("\(output ? "Makes" : "Uses") \(amount.units) × \(catalog.good(amount.item))")
                .font(.callout.weight(.medium)).multilineTextAlignment(.leading)
                .foregroundStyle(amount.item == item ? PortPalette.keyLight : PortPalette.ink)
            Spacer(minLength: 2)
            Text("\(stock) stock").font(.caption.monospacedDigit())
                .foregroundStyle(short ? PortPalette.warning : soft)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(PortPalette.instrumentBlue)
                .opacity(item == amount.item ? 0 : 1)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 34)
        .contentShape(Rectangle())
        return Group {
            if item == amount.item {
                row.accessibilityElement(children: .combine).accessibilityAddTraits(.isSelected)
            } else {
                Button { item = amount.item } label: { row }.buttonStyle(.console)
                    .consoleHelp("Follow \(catalog.good(amount.item)) through the network.")
            }
        }.accessibilityIdentifier("supply." + amount.item.rawValue)
    }

    // MARK: Ports

    private func marketTable(_ ports: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Across the network", detail: "\(ports.count) ports")
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Text("PORT").frame(maxWidth: .infinity, alignment: .leading)
                    Text("NET/DAY").frame(width: 70, alignment: .trailing)
                    ForEach(["STOCK", "BUY", "SELL"], id: \.self) { heading in
                        Text(heading).frame(width: 50, alignment: .trailing)
                    }
                }.font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(soft).padding(.vertical, 7).padding(.horizontal, 8)
                    .accessibilityHidden(true)
                ForEach(ports) { row in
                    DockRule()
                    let book = row.book
                    let here = row.id == dock.port
                    HStack(spacing: 5) {
                        HStack(spacing: 7) {
                            WorldBadge(port: row.id, catalog: catalog, size: 18)
                            Text(catalog.portName(row.id)).font(.callout.weight(here ? .bold : .medium))
                                .lineLimit(1).minimumScaleFactor(0.70)
                                .foregroundStyle(here ? PortPalette.keyLight : PortPalette.ink)
                            if here { InstrumentLabel("Here", tone: PortPalette.keyLight) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(rate(book.pressureMilliPerDay, signed: true))
                            .foregroundStyle(book.pressureMilliPerDay < 0 ? PortPalette.warning : PortPalette.good)
                            .frame(width: 70, alignment: .trailing)
                        Text(book.listing.stock.formatted()).frame(width: 50, alignment: .trailing)
                        Text(book.ask?.formatted() ?? "—").frame(width: 50, alignment: .trailing)
                        Text(book.bid?.formatted() ?? "—").frame(width: 50, alignment: .trailing)
                    }.font(.system(size: 13, weight: .medium, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.76).frame(minHeight: 32)
                        .padding(.horizontal, 8)
                        .background(here ? PortPalette.selected.opacity(0.45) : .clear)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(catalog.portName(row.id))\(here ? ", here" : ""), net \(rate(book.pressureMilliPerDay, signed: true)) a day, \(book.listing.stock) in stock, buy \(book.ask.map(String.init) ?? "unavailable"), sell \(book.bid.map(String.init) ?? "unavailable")")
                }
            }
            .instrumentWell(cut: 6)
        }
    }

    // MARK: Handoff

    /// The one action: open the ticket for the good being followed, here.
    private func footer(wide: Bool) -> some View {
        let canCarry = catalog.hasStorage(for: item, in: dock.ship.configuration.bay)
        let action = canCarry ? "Trade" : "View"
        let key = Button {
            guard !handedOff else { return }
            handedOff = true
            trade(item)
            dismiss()
        } label: {
            Label("\(action) \(catalog.good(item)) at \(catalog.portName(dock.port))",
                  systemImage: canCarry ? "arrow.left.arrow.right" : "eye")
                .lineLimit(2).minimumScaleFactor(0.82)
        }
        .buttonStyle(StationKeyStyle(primary: true))
        .keyboardShortcut(.defaultAction)
        .focused($ticketFocused)
        .accessibilityIdentifier("supply.ticket")
        .consoleHelp(canCarry ? "Open the order ticket here. Nothing is bought or sold until you confirm it."
                     : "Open the listing here. \(dock.ship.displayName) lacks the tanks for this cargo.")
        return HStack(spacing: 16) {
            if wide {
                Text("Opens the ticket without submitting it.")
                    .font(.callout).foregroundStyle(soft)
                Spacer(minLength: 12)
                key.frame(maxWidth: 420)
            } else {
                key
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(PortPalette.instrument)
    }
}
