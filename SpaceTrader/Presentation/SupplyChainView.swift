import GameCore
import SwiftUI

/// Read the physical recipe and market together. Browsing ingredients is
/// local to the sheet until the captain asks to open a particular ticket.
struct SupplyChainView: View {
    let dock: Dock
    @State private var item: CommodityID
    let trade: (CommodityID) -> Void
    @Environment(\.dismiss) private var dismiss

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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                CommodityIcon(id: item, size: 46)
                VStack(alignment: .leading, spacing: 2) {
                    InstrumentLabel("Supply chain", tone: PortPalette.instrumentBlue)
                    Menu {
                        ForEach(catalog.commodities.values.sorted { $0.displayName < $1.displayName }, id: \.id) { good in
                            Button(good.displayName) { item = good.id }
                        }
                    } label: {
                        Text(catalog.good(item)).font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.75)
                    }.menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button("Done") { dismiss() }.buttonStyle(StationKeyStyle(height: 36, expand: false))
                    .keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 17).padding(.vertical, 12).background(PortPalette.instrument)
            DockRule()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let detail = catalog.product(item)?.detail {
                        Text(detail).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }
                    ForEach(plants) { plant in factory(plant) }
                    marketTable
                    Text("Local flow includes production and use before independent cargo traffic. Prices are for the next unit. A shipment can move the price.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                }.padding(17).frame(maxWidth: .infinity, alignment: .leading)
            }.id(item)
            DockRule()
            Button {
                trade(item)
                dismiss()
            } label: {
                let canCarry = catalog.hasStorage(for: item, in: dock.ship.configuration.bay)
                let action = canCarry ? "Trade" : "View"
                Label("\(action) \(catalog.good(item)) at \(catalog.portName(dock.port))",
                      systemImage: canCarry ? "arrow.left.arrow.right" : "eye")
                    .lineLimit(2).minimumScaleFactor(0.82)
            }
            .buttonStyle(StationKeyStyle(primary: true)).padding(14)
            .accessibilityIdentifier("supply.ticket")
        }
        .foregroundStyle(PortPalette.ink).background(PortPalette.deepSteel.ignoresSafeArea())
        .preferredColorScheme(.dark)
        #if os(macOS)
        .frame(width: 514, height: 606)
        #endif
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
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(line.name).font(.headline)
                Spacer(minLength: 5)
                InstrumentLabel(catalog.portName(line.station), tone: PortPalette.secondaryInk)
            }
            ForEach(line.inputs, id: \.item) { part in
                ingredient(part, port: line.station, output: false, short: report.missing.contains(part.item))
            }
            if !line.inputs.isEmpty { DockRule() }
            ingredient(output, port: line.station, output: true, short: false)
            HStack {
                Image(systemName: report.runningAtCapacity ? "gearshape.2.fill" : "exclamationmark.triangle.fill")
                Text("\(rate(report.outputMilli)) of \(rate(output.units * line.batchesMilliPerDay))/day")
                    .monospacedDigit().font(.callout.bold())
                Spacer(minLength: 6)
                Text(report.runningAtCapacity ? "Full shift" : report.outputMilli == 0 ? "Stopped" : "Short shift")
                    .font(.caption.weight(.semibold))
            }.foregroundStyle(tone)
            if !missing.isEmpty {
                Text("Deliver \(missing) to \(catalog.portName(line.station)) to restore the line.").font(.callout)
            }
            if report.storageLimited {
                Text("Buy \(catalog.good(output.item)) at \(catalog.portName(line.station)) to clear space for tomorrow’s shift.")
                    .font(.callout)
            }
        }
        .padding(13).background(PortPalette.instrument, in: RoundedRectangle(cornerRadius: 9))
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
                .foregroundStyle(short ? PortPalette.warning : PortPalette.secondaryInk)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(PortPalette.instrumentBlue)
                .opacity(item == amount.item ? 0 : 1)
        }.contentShape(Rectangle())
        return Group {
            if item == amount.item {
                row.accessibilityElement(children: .combine).accessibilityAddTraits(.isSelected)
            } else {
                Button { item = amount.item } label: { row }.buttonStyle(.plain)
            }
        }.accessibilityIdentifier("supply." + amount.item.rawValue)
    }

    private var marketTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Text("PORT").frame(maxWidth: .infinity, alignment: .leading)
                Text("NET/DAY").frame(width: 65, alignment: .trailing)
                ForEach(["STOCK", "BUY", "SELL"], id: \.self) { heading in
                    Text(heading).frame(width: 45, alignment: .trailing)
                }
            }.font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(PortPalette.secondaryInk).padding(.vertical, 7)
            ForEach(rows) { row in
                DockRule()
                let book = row.book
                HStack(spacing: 5) {
                    Text(catalog.portName(row.id)).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.70)
                        .foregroundStyle(row.id == dock.port ? PortPalette.keyLight : PortPalette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(rate(book.pressureMilliPerDay, signed: true))
                        .foregroundStyle(book.pressureMilliPerDay < 0 ? PortPalette.warning : PortPalette.good)
                        .frame(width: 65, alignment: .trailing)
                    Text(book.listing.stock.formatted()).frame(width: 45, alignment: .trailing)
                    Text(book.ask?.formatted() ?? "—").frame(width: 45, alignment: .trailing)
                    Text(book.bid?.formatted() ?? "—").frame(width: 45, alignment: .trailing)
                }.font(.system(size: 13, weight: .medium, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.76).frame(minHeight: 29)
                    .accessibilityElement(children: .combine)
            }
        }
    }
}
