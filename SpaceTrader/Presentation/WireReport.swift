import Charts
import GameCore
import OrbitalMechanics
import SwiftUI

struct WireGuide: View {
    let story: WorldStory
    let catalog: GameCatalog
    let wide: Bool

    var body: some View {
        let imported = story.source?.isBundled == false
        let editions = imported ? [story] : catalog.stories.filter { $0.kind == story.kind && $0.source?.isBundled != false }
        let ports = editions.flatMap(\.impacts).map(\.station)
        let items = editions.flatMap(\.impacts).map(\.commodity)
        let goods = Set(items).sorted { catalog.good($0) < catalog.good($1) }
        VStack(alignment: .leading, spacing: 16) {
            Text(imported ? story.report : story.kind.tip)
                .font(.system(size: wide ? 17 : 16, weight: .medium))
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            DockRule()
            SectionLabel("Markets to watch", detail: "\(Set(ports).count) \(Set(ports).count == 1 ? "port" : "ports")")
            ForEach(goods, id: \.self) { item in
                let affected = editions.flatMap(\.impacts).filter { $0.commodity == item }
                HStack(spacing: 12) {
                    CommodityIcon(id: item, size: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(catalog.good(item)).font(.headline)
                        Text(affected.map { catalog.portName($0.station) }.joined(separator: "  ·  "))
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            DockRule()
            InstrumentLabel("Captain’s notes", tone: PortPalette.brass)
            Text(story.orders.isEmpty
                 ? "Compare spot bids against your arrival date. The exchange reprices each unit as stocks move."
                 : "When the route is in range and stock is available, look for funded jobs on the live report. Sign at departure to lock the payout.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(wide ? 24 : 16)
    }
}

struct WireReport: View {
    let store: GameStore
    let event: WorldEvent
    let request: WireRequest
    let wide: Bool
    let close: () -> Void

    private var state: GameState { store.state }
    private var catalog: GameCatalog { store.catalog }
    private var now: GameTime { state.currentTime }
    private var closed: Bool { now >= event.endsAt }
    private var local: StationID? { state.player.currentStation }
    private var outlook: GameTime {
        now < event.recoversAt ? event.recoversAt : event.endsAt
    }

    var body: some View {
        VStack(alignment: .leading, spacing: wide ? 16 : 12) {
            milestones
            if now >= event.recoversAt {
                Label(event.resolution, systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.good)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(now < event.startsAt ? event.report : event.update)
                    .font(.system(size: wide ? 16 : 15, weight: .medium))
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            if event.daysSaved > 0 {
                Label("Your delivery moved recovery forward by \(event.daysSaved) days.", systemImage: "clock.badge.checkmark")
                    .font(.callout.bold()).foregroundStyle(PortPalette.good)
            }
            if event.kind.isBreakthrough {
                WireResearch(state: state, catalog: catalog, event: event)
            }
            if !event.orders.isEmpty && event.scope != .system { response }
            if !closed { market }
            if !event.orders.isEmpty && event.scope == .system { response }
            if now >= event.startsAt {
                DisclosureGroup("Original dispatch · " + GameTimeText.day(event.announcedAt)) {
                    Text(event.report).foregroundStyle(PortPalette.secondaryInk)
                        .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                }
                .font(.callout).tint(PortPalette.brass)
            }
            if closed {
                DockRule()
                SectionLabel("Spot bids", detail: "Filed → Clear")
                ForEach(Array(event.impacts.enumerated()), id: \.offset) { _, item in
                    HStack(spacing: 10) {
                        CommodityIcon(id: item.commodity, size: 34)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(catalog.portName(item.station)).font(.callout.bold())
                            Text(catalog.good(item.commodity)).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        }
                        Spacer(minLength: 2)
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("\(item.openingBid?.formatted() ?? "—") → \(item.closingBid?.credits ?? "—")")
                                .font(.callout.monospacedDigit().bold())
                            if let start = item.openingBid, let end = item.closingBid, start > 0 {
                                Text(WireMove.percentage(from: start, to: end))
                                    .font(.caption.bold()).foregroundStyle((end - start).netColor)
                            } else {
                                Text("No bid").font(.caption).foregroundStyle(PortPalette.secondaryInk)
                            }
                        }
                    }.accessibilityElement(children: .combine)
                }
            }
        }
        .padding(.horizontal, wide ? 23 : 16)
        .padding(.top, wide ? 17 : 13).padding(.bottom, 28)
    }

    private var milestones: some View {
        let dates = [event.announcedAt, event.startsAt, event.recoversAt, event.endsAt]
        let labels = ["Filed", "Onset", "Easing", "Clear"]
        return HStack(spacing: 0) {
            ForEach(dates.indices, id: \.self) { index in
                let reached = dates[index] <= now
                let current = reached && (index == dates.count - 1 || dates[index + 1] > now)
                let tint = current ? PortPalette.brass : reached ? PortPalette.good : PortPalette.secondaryInk
                VStack(spacing: 5) {
                    InstrumentLabel(labels[index], tone: tint)
                    HStack(spacing: 0) {
                        Rectangle().fill(index == 0 ? .clear : reached ? PortPalette.good : PortPalette.seam).frame(height: 2)
                        Rectangle().fill(reached ? tint : PortPalette.seam)
                            .frame(width: 8, height: 8).rotationEffect(.degrees(45)).padding(.horizontal, 4)
                        Rectangle().fill(index == 3 ? .clear : dates[index + 1] <= now ? PortPalette.good : PortPalette.seam).frame(height: 2)
                    }
                    Text(GameTimeText.day(dates[index])).font(.system(size: wide ? 14 : 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(current ? tint : PortPalette.ink).lineLimit(1).minimumScaleFactor(0.69)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var market: some View {
        VStack(alignment: .leading, spacing: 0) {
            DockRule().padding(.bottom, 11)
            SectionLabel("Spot bids", detail: "Now → \(GameTimeText.day(outlook))")
                .padding(.bottom, 6)
            let peak = event.impacts.map(\.demand).max() ?? 1
            ForEach(Array(event.impacts.enumerated()), id: \.offset) { _, item in
                let nowBid = try? state.pricing(at: item.station, for: item.commodity, catalog: catalog).bid
                let later = try? state.projectedPricing(at: item.station, for: item.commodity, on: outlook, catalog: catalog).bid
                let canVisit = request.dock != nil || (request.passage != nil && item.station != local)
                let row = HStack(spacing: wide ? 12 : 8) {
                    CommodityIcon(id: item.commodity, size: wide ? 38 : 32)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(catalog.portName(item.station) + " · " + catalog.good(item.commodity))
                            .font(.system(size: wide ? 15 : 14, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(effect(item)).font(.system(size: wide ? 13 : 12, weight: .medium))
                            .foregroundStyle(PortPalette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                        if (!wide || event.kind.isBreakthrough), let opening = item.openingBid, let nowBid,
                           opening > 0, opening != nowBid, now >= event.begins(item) {
                            let move = WireMove.percentage(from: opening, to: nowBid)
                            Text("\(move) since filing at \(opening.credits)")
                                .font(.caption.weight(.semibold)).foregroundStyle((nowBid - opening).netColor)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if event.kind == .storm {
                            GeometryReader { proxy in
                                Rectangle().fill(PortPalette.seam)
                                Rectangle().fill(PortPalette.brass)
                                    .frame(width: proxy.size.width * CGFloat(item.demand) / CGFloat(max(peak, 1)))
                            }
                            .frame(maxWidth: 210, minHeight: 4, maxHeight: 4).padding(.top, 1)
                            .accessibilityHidden(true)
                        }
                    }
                    Spacer(minLength: 1)
                    VStack(alignment: .trailing, spacing: 4) {
                        HStack(spacing: 5) {
                            Text(nowBid?.formatted() ?? "—")
                            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(PortPalette.secondaryInk)
                            Text(later?.credits ?? "Full").foregroundStyle(PortPalette.keyLight)
                        }
                        if let nowBid, nowBid > 0, let later {
                            Text(WireMove.percentage(from: nowBid, to: later))
                                .foregroundStyle((later - nowBid).netColor).font(.caption.bold())
                        } else {
                            Text("No bid").foregroundStyle(PortPalette.secondaryInk).font(.caption)
                        }
                    }
                    .font(.system(size: wide ? 15 : 13, weight: .bold, design: .monospaced)).fixedSize()
                    if canVisit {
                        Image(systemName: item.station == local ? "chevron.right" : "arrow.up.right")
                            .font(.caption.bold()).foregroundStyle(PortPalette.brass)
                    }
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 10).frame(minHeight: 56).contentShape(Rectangle())
                if canVisit {
                    Button { visit(item) } label: { row }
                        .buttonStyle(.console)
                        .accessibilityHint(item.station == local ? "Open exchange" : request.dock != nil ? "Plot a flight" : "Check Starliners")
                        .accessibilityIdentifier("wire.market.\(item.station.rawValue).\(item.commodity.rawValue)")
                } else {
                    row.accessibilityElement(children: .combine)
                }
                DockRule()
            }
            Text("Per unit, based on announced conditions. New reports and trades can change spot bids.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).padding(.top, 9)
        }
    }

    private func effect(_ item: MarketImpact) -> String {
        let start = event.begins(item)
        if item.batch != 0, now.elapsedSeconds - start.elapsedSeconds < 45 * CoreLoopCommandHandler.gameDaySeconds {
            let batch = item.batch > 0 ? "added" : "drawn"
            return "\(abs(item.batch)) \(batch) over 45d · \(GameTimeText.day(start))"
        }
        let amount = Double(event.flow(item, at: max(now, start))) / 10
        let magnitude = abs(amount).formatted(.number.precision(.fractionLength(0...1)))
        let direction = amount < 0 ? "drawn" : "added"
        let date = start > now ? " · \(GameTimeText.day(start))" : ""
        return "\(magnitude) \(direction) per 100d" + date
    }

    private func visit(_ item: MarketImpact) {
        close()
        if let dock = request.dock {
            if item.station == local {
                let held = dock.ship.cargo[item.commodity, default: 0]
                dock.trade(MarketTicket(item: item.commodity, side: held > 0 ? .sell : .buy))
            } else {
                dock.plan(PlannerIntent(destination: item.station))
            }
        } else {
            request.passage?(item.station)
        }
    }

    private var response: some View {
        VStack(alignment: .leading, spacing: 9) {
            DockRule().padding(.bottom, 3)
            SectionLabel("Funded jobs", detail: "\(event.deliveries.count) / \(event.orders.count) delivered")
            HStack(spacing: 4) {
                ForEach(event.orders.indices, id: \.self) { index in
                    Rectangle().fill(index < event.deliveries.count ? PortPalette.good : PortPalette.seam).frame(height: 4)
                }
            }.accessibilityHidden(true)
            ForEach(event.orders) { order in
                WireOrder(store: store, request: request, order: order,
                          delivered: event.deliveries.first(where: { $0.id == order.id }), close: close)
            }
            AccountLine("Paid / funded", "\(event.paid.credits) / \(event.budget.credits)")
        }
    }
}

struct WireOrder: View {
    let store: GameStore
    let request: WireRequest
    let order: FreightOffer
    let delivered: EventDelivery?
    let close: () -> Void

    private var state: GameState { store.state }
    private var catalog: GameCatalog { store.catalog }
    private var local: Bool { state.player.currentStation == order.origin }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                CommodityIcon(id: order.commodity, size: 35)
                VStack(alignment: .leading, spacing: 3) {
                    Text(order.lane.name).font(.headline)
                    Text("\(catalog.portName(order.origin)) → \(catalog.portName(order.destination))")
                        .font(.callout.weight(.medium)).foregroundStyle(PortPalette.secondaryInk)
                }
                Spacer(minLength: 4)
                Text((delivered?.amount ?? order.lane.payment).credits)
                    .font(.system(.callout, design: .monospaced, weight: .bold))
                    .foregroundStyle(PortPalette.good).fixedSize()
            }
            Text("\(order.quantity) × \(catalog.good(order.commodity)) by \(GameTimeText.day(order.dueAt))")
                .font(.callout.weight(.semibold))
            if let delivered {
                Label("Delivered \(GameTimeText.day(delivered.deliveredAt))", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(PortPalette.good)
            } else if state.activeJourney?.manifest.contract?.id == order.id {
                Label("Signed · Delivery in progress", systemImage: "checkmark.seal.fill")
                    .font(.callout).foregroundStyle(PortPalette.good)
            } else if !order.isOpen(at: state.currentTime) {
                Text("Closed").font(.callout.bold()).foregroundStyle(PortPalette.secondaryInk)
            } else {
                options
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 12)
        .background(PortPalette.instrument, in: ClippedPlate())
        .overlay { ClippedPlate().stroke(PortPalette.seam) }
    }

    @ViewBuilder private var options: some View {
        if local, let dock = request.dock {
            if let job = dock.desk.jobs(to: order.destination).first(where: { $0.id == order.id }) {
                if let plan = job.best {
                    if !plan.affordable {
                        Text("Keep \(plan.forecast.topUpCost.credits) for fuel after loading.")
                            .font(.caption).foregroundStyle(PortPalette.warning)
                    }
                    let eta = GameTime(elapsedSeconds: plan.forecast.quote.arrivalElapsedSeconds)
                    let bonus = order.freightPayout(at: eta) - order.lane.payment
                    Text("ETA \(GameTimeText.day(eta)) · \(GameTimeText.interval(order.dueAt.elapsedSeconds - eta.elapsedSeconds)) to spare" +
                         (bonus > 0 ? " · +\(bonus.credits) bonus" : ""))
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                }
                if let problem = job.loadingIssue {
                    Text(problem.message).font(.caption).foregroundStyle(PortPalette.warning)
                }
                Button {
                    close()
                    dock.reviewJob(order)
                } label: {
                    HStack {
                        Text("Review job")
                        Spacer(minLength: 4)
                        if let plan = job.best { Text("\(plan.forecast.net.netText) est. net").monospacedDigit() }
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }.padding(.horizontal, 4)
                }
                .buttonStyle(StationKeyStyle(primary: true))
                .accessibilityIdentifier("wire.job")
            } else {
                Text("No loaded flight fits this ship, stock and cutoff.")
                    .font(.callout).foregroundStyle(PortPalette.warning)
            }
        } else if local && state.player.activeShip == nil {
            Text("Board a ship here to check the loaded flight.").font(.caption).foregroundStyle(PortPalette.keyLight)
        } else if local {
            Text("Open Jobs at this port to review the loaded flight and sign.")
                .font(.callout).foregroundStyle(PortPalette.keyLight)
        } else if !local, let dock = request.dock {
            if let route = store.transferPlanner.responseRoute(for: order, in: state, catalog: catalog) {
                let entry = GameTime(elapsedSeconds: route.pickup.arrivalElapsedSeconds)
                let done = GameTime(elapsedSeconds: route.delivery.forecast.quote.arrivalElapsedSeconds)
                Text("Load \(GameTimeText.day(entry)) · Deliver \(GameTimeText.day(done))")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                Text("Both flights · \(route.combinedNet.netText) est. net")
                    .font(.callout.weight(.semibold)).foregroundStyle(route.combinedNet.netColor)
                Button("Plot to \(catalog.portName(order.origin)) to load") {
                    close()
                    dock.plan(PlannerIntent(destination: order.origin, burn: route.pickup.burnProfile,
                                            preferWindow: route.pickup.departureElapsedSeconds > state.currentTime.elapsedSeconds))
                }.buttonStyle(StationKeyStyle()).accessibilityIdentifier("wire.pickup")
            } else {
                Text("No direct pickup and delivery fits this ship, hold, budget and cutoff.")
                    .font(.caption).foregroundStyle(PortPalette.warning)
            }
        } else if !local, let passage = request.passage {
            let options = store.transferPlanner.starlinerOptions(for: state, catalog: catalog)[order.origin]
            let berth = state.player.ownedShips.values.contains { $0.berth == order.origin }
            if let seat = options?.choices.first(where: { $0.affordable && $0.arrival < order.dueAt }) {
                Text(berth ? "Arrive \(GameTimeText.day(seat.arrival)). Check your ship’s range before booking."
                           : "No ship berthed at \(catalog.portName(order.origin)). You would need to buy one there.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                Button("Check passage to \(catalog.portName(order.origin))") {
                    close()
                    passage(order.origin)
                }.buttonStyle(StationKeyStyle())
            } else {
                Text("No affordable Starliner arrives before the cutoff.")
                    .font(.caption).foregroundStyle(PortPalette.warning)
            }
        }
    }
}

/// A five-day price tape for each first production run. Keep a gap where
/// the warehouse refused new sales. A zero-price point would imply a crash.
private struct WireResearch: View {
    let state: GameState
    let catalog: GameCatalog
    let event: WorldEvent
    @State private var index = 0
    @State private var selected: Int?

    var body: some View {
        let impact = event.impacts[index]
        let bids = state.firstRun(of: event, at: impact, catalog: catalog)
        let focused = selected.flatMap { day in bids.min { abs($0.day - day) < abs($1.day - day) } } ?? bids.last
        VStack(alignment: .leading, spacing: 10) {
            DockRule()
            HStack(alignment: .center) {
                CommodityIcon(id: impact.commodity, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    InstrumentLabel("First 45 days")
                    Text(catalog.good(impact.commodity)).font(.headline)
                }
                Spacer(minLength: 3)
                if let first = bids.first?.bid, first > 0, let focused, let end = focused.bid {
                    VStack(alignment: .trailing, spacing: 2) {
                        InstrumentLabel(focused.recorded ? "Recorded" : "Forecast")
                        Text(WireMove.percentage(from: first, to: end))
                            .font(.system(size: 22, weight: .bold, design: .monospaced))
                            .foregroundStyle((end - first).netColor)
                    }.accessibilityElement(children: .combine)
                }
            }
            if event.impacts.count > 1 {
                Selector(choices: Array(event.impacts.indices), selection: $index) { i in
                    catalog.portName(event.impacts[i].station)
                }
            }
            if bids.contains(where: { $0.bid != nil }) {
                graph(bids)
            } else {
                Text("Warehouse full throughout this run.").foregroundStyle(PortPalette.secondaryInk)
            }
            if let focused, let opening = bids.first {
                HStack(alignment: .top) {
                    quote(opening, caption: "Onset")
                    Spacer()
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    Spacer()
                    quote(focused, caption: focused.recorded ? "Recorded" : "Forecast", trailing: true)
                }
            }
            if bids.contains(where: { !$0.recorded }) {
                Text("Dashed prices are forecasts. New reports and trades can change them.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .accessibilityIdentifier("wire.research")
    }

    private func quote(_ sample: ResearchBid, caption: String, trailing: Bool = false) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 3) {
            Text(caption + " · " + GameTimeText.day(sample.date))
                .foregroundStyle(PortPalette.secondaryInk).font(.caption)
            Text(sample.bid?.credits ?? "No bid")
                .font(.system(.callout, design: .monospaced, weight: .semibold))
                .foregroundStyle(sample.recorded ? PortPalette.ink : PortPalette.brass)
        }
        .accessibilityElement(children: .combine)
    }

    private func graph(_ bids: [ResearchBid]) -> some View {
        Chart {
            ForEach(bids.indices.dropFirst(), id: \.self) { i in
                let a = bids[i - 1], b = bids[i]
                if let start = a.bid, let end = b.bid {
                    let tint = b.recorded ? PortPalette.instrumentBlue : PortPalette.brass
                    let style = StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: b.recorded ? [] : [5, 5])
                    LineMark(x: .value("Day", a.day), y: .value("Bid", start), series: .value("Span", i))
                        .foregroundStyle(tint).lineStyle(style)
                    LineMark(x: .value("Day", b.day), y: .value("Bid", end), series: .value("Span", i))
                        .foregroundStyle(tint).lineStyle(style)
                }
            }
            ForEach(bids) { sample in
                if let price = sample.bid {
                    PointMark(x: .value("Day", sample.day), y: .value("Bid", price))
                        .symbolSize(26).foregroundStyle(sample.recorded ? PortPalette.instrumentBlue : PortPalette.brass)
                        .accessibilityLabel(GameTimeText.day(sample.date) + (sample.recorded ? " recorded" : " forecast"))
                        .accessibilityValue(price.credits)
                }
            }
            if let selected {
                RuleMark(x: .value("Selection", min(45, max(0, (selected + 2) / 5 * 5))))
                    .foregroundStyle(PortPalette.ink.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartXSelection(value: $selected)
        .chartXScale(domain: 0...45, range: .plotDimension(padding: 7))
        .chartYScale(domain: .automatic(includesZero: false), range: .plotDimension(padding: 8))
        .chartXAxis {
            AxisMarks(values: [0, 15, 30, 45]) { tick in
                AxisGridLine().foregroundStyle(PortPalette.seam)
                if let value = tick.as(Int.self) {
                    AxisValueLabel(anchor: value == 45 ? .topTrailing : value == 0 ? .topLeading : .top) {
                        Text("\(value)d").foregroundStyle(PortPalette.secondaryInk)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(PortPalette.seam)
                AxisValueLabel().foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .frame(height: 128)
    }
}
