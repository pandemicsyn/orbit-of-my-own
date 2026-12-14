import GameCore
import SwiftUI

/// Follow the actual exchange, including public events and any signed cargo.
/// Both sides of the production line use the same forecast date.
struct ProjectMarket: View {
    let brief: ProjectBrief
    let wide: Bool
    @State private var days = 90

    var body: some View {
        let date = brief.state.currentTime.addingDays(days)
        let line = brief.site.production
        let row = wide ? AnyLayout(HStackLayout(spacing: 32)) : AnyLayout(VStackLayout(spacing: 16))
        VStack(alignment: .leading, spacing: 17) {
            row {
                VStack(alignment: .leading, spacing: 5) {
                    InstrumentLabel("Exchange outlook", tone: PortPalette.keyLight)
                    SectionLabel(brief.catalog.portName(brief.site.station), detail: "Now → " + GameTimeText.day(date))
                }
                Selector(choices: [30, 90, 365], selection: $days) { "\($0) days" }
                    .frame(maxWidth: wide ? 352 : .infinity)
                    .accessibilityIdentifier("project.outlook")
            }
            row {
                forecast(line.input, on: date)
                forecast(line.output, on: date)
            }
            Text("Includes announced events and signed deliveries. New trades or dispatches can change these prices.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func forecast(_ id: CommodityID, on date: GameTime) -> some View {
        let port = brief.site.station
        if let now = try? brief.state.pricing(at: port, for: id, catalog: brief.catalog),
           let then = try? brief.state.projectedPricing(at: port, for: id, on: date, catalog: brief.catalog) {
            let before = now.listing.stock
            let after = then.listing.stock
            let color = after < before ? PortPalette.keyLight : PortPalette.instrumentBlue
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 9) {
                    CommodityIcon(id: id, size: 34)
                    Text(brief.catalog.good(id)).font(.headline)
                    Spacer(minLength: 6)
                    Text("\(before) → \(after) in stock")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(color).multilineTextAlignment(.trailing)
                }
                inventory(now, then, color: color)
                AccountLine("Buy", comparison(now.ask, then.ask))
                AccountLine("Sell", comparison(now.bid, then.bid))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    /// The white tick marks today's inventory. The colored band shows the
    /// amount gained or drawn down over the selected period.
    private func inventory(_ now: MarketPricing, _ then: MarketPricing, color: Color) -> some View {
        GeometryReader { space in
            let unit = space.size.width / CGFloat(now.rule.storageCapacity * 1_000)
            let start = CGFloat(now.listing.stockMilli) * unit
            let end = CGFloat(then.listing.stockMilli) * unit
            let base = min(start, end)
            ZStack(alignment: .leading) {
                Rectangle().fill(PortPalette.emptyMeter)
                Rectangle().fill(PortPalette.selected).frame(width: base)
                Rectangle().fill(color).frame(width: abs(end - start)).offset(x: base)
                Rectangle().fill(PortPalette.ink).frame(width: 2).offset(x: max(0, start - 1))
            }.clipShape(ClippedPlate(cut: 2))
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }

    private func comparison(_ a: Int?, _ b: Int?) -> String {
        (a?.credits ?? "—") + "  →  " + (b?.credits ?? "—")
    }
}
