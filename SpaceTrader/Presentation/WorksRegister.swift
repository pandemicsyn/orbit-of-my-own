import GameCore
import SwiftUI

extension SettlementReport {
    var color: Color {
        switch phase {
        case .prospect: PortPalette.secondaryInk
        case .funded, .fitting: PortPalette.keyLight
        case .operating: PortPalette.good
        case .watch, .reduced, .closed: PortPalette.warning
        }
    }

    var status: String {
        phase.collecting ? "\(qualifyingYears)/\(progress.yearsNeeded) years" : phase.label
    }

    func headline(in catalog: GameCatalog) -> String {
        let pickup = catalog.portName(plan.construction.origin)
        let review = progress.nextReview.map { GameTimeText.day($0) } ?? ""
        switch phase {
        case .prospect: return "Import \(catalog.good(plan.evidence).lowercased()) to secure funding"
        case .funded: return "\(pickup) has the installation order"
        case .fitting: return "Opening \(review) · Technicians needed"
        case .operating: return "Hiring technicians for \(catalog.portName(plan.station))"
        case .watch: return "Shift cuts possible \(review)"
        case .reduced: return "Closure possible \(review)"
        case .closed: return "Rebuild with fresh \(catalog.good(plan.evidence).lowercased()) imports"
        }
    }

    func summary(of entry: SettlementProgress.Notice, catalog: GameCatalog) -> String {
        let rival = catalog.settlements[plan.rival]?.name ?? catalog.portName(plan.rival)
        let market = catalog.portName(plan.export.destination)
        switch entry.cause {
        case .imports: return "Repeated deliveries into a shortage secured backing."
        case .installation: return "\(plan.construction.quantity) × \(catalog.good(plan.construction.commodity)) delivered to the site."
        case .opening: return "The first shift started. \(plan.residents) residents moved in."
        case .competition: return "\(rival) supplied \(entry.rivalSales) units to \(market). \(plan.name) supplied \(entry.localSales)."
        case .shortage: return "Too little \(catalog.good(plan.recipe.input).lowercased()) left for the line."
        case .surplus: return "\(catalog.good(plan.recipe.output)) filled at least 90% of storage."
        case .recovery: return "Orders and warehouse stocks recovered before the review."
        }
    }
}

extension GameStore {
    var works: [SettlementReport] { state.settlementReports(catalog: catalog) }

    var worksBulletin: SettlementReport? {
        works.filter { report in
            guard let event = report.progress.history.last else { return false }
            return state.currentTime < event.at.addingDays(180) || report.phase == .watch || report.phase == .reduced
        }.max { ($0.progress.history.last?.at ?? .zero) < ($1.progress.history.last?.at ?? .zero) }
    }

    func worksNews(since previous: GameState) -> String? {
        guard catalog.settlements.keys.contains(where: {
            previous.markets[$0]?.settlement?.history.last != state.markets[$0]?.settlement?.history.last
        }) else { return nil }
        let updates = works.compactMap { report -> String? in
            guard let event = report.progress.history.last,
                  previous.markets[report.plan.station]?.settlement?.history.last != event else { return nil }
            return "\(report.plan.name) · \(report.phase.label). \(report.headline(in: catalog))."
        }
        return updates.isEmpty ? nil : updates.joined(separator: " ") + " See Wire → Works."
    }
}

struct WorksLink: View {
    let report: SettlementReport
    let catalog: GameCatalog
    var detail: String?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                WorldBadge(port: report.plan.station, catalog: catalog, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(report.plan.name).font(.callout.bold())
                    Text(detail ?? report.headline(in: catalog))
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                }
                .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                InstrumentLabel(report.status, tone: report.color)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }
            .frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityHint("Open the works register")
        .accessibilityIdentifier("works.link." + report.id)
    }
}

private struct WorksEntry: Identifiable {
    let id, name: String
    let port: StationID
    let recipe: ProductionLine
    let report: SettlementReport?
    let flow: ProductionLine.Flow?

    init(_ report: SettlementReport) {
        self.report = report
        id = report.id
        name = report.plan.name
        port = report.plan.station
        recipe = report.plan.recipe
        flow = report.shift
    }

    @MainActor init(_ shop: Workshop, store: GameStore) {
        id = shop.id
        name = shop.name
        port = shop.station
        recipe = shop.recipe
        report = nil
        flow = store.state.production(for: shop, catalog: store.catalog)
    }

    var color: Color { report?.color ?? (flow?.status == .running ? PortPalette.good : PortPalette.warning) }
    var label: String {
        if let report { return report.phase.label }
        switch flow?.status {
        case .running: return "Grinding"
        case .storageLimited: return "Storage full"
        case .needsInput: return "Needs ore"
        case nil: return "Idle"
        }
    }
}

/// The same register serves the dock and the flight receiver. Only a
/// captain currently at the loading port can review a posted contract.
struct WorksRegister: View {
    let store: GameStore
    let request: WireRequest
    @Binding var selected: String?
    let wide: Bool
    let close: () -> Void

    var body: some View {
        let sites = store.works.map(WorksEntry.init) + store.catalog.workshops.map { WorksEntry($0, store: store) }
        let local = sites.first { $0.port == store.state.player.currentStation }
        let latest = store.worksBulletin?.id
        if let current = sites.first(where: { $0.id == (selected ?? latest) }) ?? local ?? sites.first {
            let columns = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            columns {
                if wide {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            InstrumentLabel("Port register").padding(18)
                            ForEach(sites) { row in
                                index(row, active: row.id == current.id)
                                DockRule()
                            }
                        }
                    }
                    .frame(width: 229)
                    .background(PortPalette.instrument.opacity(0.7))
                    Rectangle().fill(PortPalette.seam).frame(width: 1)
                } else {
                    Menu {
                        ForEach(sites) { row in
                            Button(store.catalog.portName(row.port) + " · " + row.name) { selected = row.id }
                        }
                    } label: {
                        HStack {
                            Text("Port register").font(.headline)
                            Spacer()
                            Text(store.catalog.portName(current.port))
                            Image(systemName: "chevron.up.chevron.down")
                        }.padding(.horizontal, 16).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.console)
                    DockRule()
                }
                ScrollView {
                    WorksDetail(site: current, store: store, dock: request.dock, close: close)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(current.id)
            }
            .accessibilityIdentifier("wire.works.register")
        }
    }

    private func index(_ site: WorksEntry, active: Bool) -> some View {
        Button { selected = site.id } label: {
            HStack(spacing: 12) {
                WorldBadge(port: site.port, catalog: store.catalog, size: 39)
                VStack(alignment: .leading, spacing: 4) {
                    InstrumentLabel(store.catalog.portName(site.port), tone: active ? PortPalette.keyLight : PortPalette.secondaryInk)
                    Text(site.name).font(.system(size: 16, weight: .bold))
                    Text(site.report?.status ?? site.label).font(.caption.monospacedDigit()).foregroundStyle(site.color)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(15).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            .background(active ? PortPalette.selected.opacity(0.72) : .clear)
            .overlay(alignment: .leading) { if active { Rectangle().fill(PortPalette.brass).frame(width: 3) } }
        }
        .buttonStyle(.console)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("works.site." + site.id)
    }
}

private struct WorksDetail: View {
    let site: WorksEntry
    let store: GameStore
    let dock: Dock?
    let close: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    private var catalog: GameCatalog { store.catalog }
    private var state: GameState { store.state }
    private var port: String { catalog.portName(site.port) }
    private var openDock: Dock? {
        guard let dock, dock.port == state.player.currentStation, state.orders.active == nil, !state.isTravelling
        else { return nil }
        return dock
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            banner
            DockRule()
            VStack(alignment: .leading, spacing: 17) {
                if let report = site.report {
                    dispatch(report)
                    if report.phase.collecting { subscriptions(report) }
                    if report.phase.shifts > 0 { competition(report) }
                } else {
                    mill
                }
                DockRule()
                if let report = site.report, report.phase == .funded {
                    orders([report.plan.construction])
                    DockRule()
                }
                conveyor
                if let report = site.report {
                    if report.phase.shifts > 0 {
                        DockRule()
                        orders(report.currentRequests)
                        DockRule()
                        supplies(report)
                    }
                    if !report.progress.history.isEmpty {
                        DockRule()
                        archive(report)
                    }
                } else {
                    DockRule()
                    orders(catalog.freightLanes.filter { $0.destination == site.port && $0.commodity == site.recipe.input })
                }
            }
            .font(.callout)
            .padding(20)
        }
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 6) {
            InstrumentLabel(port + "   /   " + (site.report?.plan.trade ?? "Precision bearings"), tone: PortPalette.keyLight)
            Text(site.name).font(.system(size: 31, weight: .heavy).width(.condensed))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 9) {
                Text(site.label).font(.system(size: 15, weight: .bold)).foregroundStyle(site.color)
                if let report = site.report, report.residents > 0 {
                    Text("·  \(report.residents) residents").font(.callout.monospacedDigit())
                }
            }
        }
        .padding(20).frame(maxWidth: .infinity, minHeight: 140, alignment: .leading)
        .background {
            if let image = catalog.stations[site.port]?.visualIdentity.backgroundAssetName {
                GeometryReader { box in
                    Image(image).resizable().interpolation(.none).scaledToFill()
                        .frame(width: box.size.width, height: box.size.height).clipped()
                        .overlay(LinearGradient(stops: [
                            .init(color: PortPalette.deepSteel, location: 0.03),
                            .init(color: PortPalette.deepSteel.opacity(0.86), location: 0.41),
                            .init(color: PortPalette.deepSteel.opacity(0.18), location: 0.98)
                        ], startPoint: .leading, endPoint: .trailing))
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func dispatch(_ report: SettlementReport) -> some View {
        let plan = report.plan
        let supply = catalog.portName(plan.construction.origin)
        let input = catalog.good(plan.recipe.input).lowercased()
        let destination = catalog.portName(plan.export.destination)
        let competing = (state.markets[plan.rival]?.settlement?.phase.shifts ?? 0) > 0
        let rival = catalog.settlements[plan.rival]?.name ?? catalog.portName(plan.rival)
        let sales = competing ? "competes with \(rival) for orders at \(destination)" : "supplies \(destination)"
        let time = report.progress.nextReview.map { GameTimeText.deadline($0) }
        let message: String = switch report.phase {
        case .prospect:
            "The shop would hire \(plan.residents) residents and use local \(input) to make \(catalog.good(plan.recipe.output).lowercased()). \(supply) can supply the bearings once the port backs the project."
        case .funded:
            "The order goes straight to the worksite. Take the marked job at \(supply). Ordinary sales at the exchange won’t install the equipment."
        case .fitting:
            "Installation ends on \(time ?? "the opening date"). Look for technicians at passenger gates serving \(port). Signed orders keep their terms."
        case .operating:
            "The shop buys \(input) and \(sales). Its workers need \(catalog.good(plan.provisions).lowercased()), replacement bearings and passage to \(port)."
        case .watch, .reduced:
            (report.progress.history.last.map { report.summary(of: $0, catalog: catalog) } ?? "") +
            " Another weak year would " + (report.phase == .watch ? "halve the shifts." : "close the shop.")
        case .closed:
            "Both shifts have ended. Build a fresh import record to secure a refit. The original works can reopen with another installation from \(supply)."
        }
        return VStack(alignment: .leading, spacing: 7) {
            Text(report.headline(in: catalog)).font(.headline)
            Text(message).foregroundStyle(PortPalette.secondaryInk)
            if !plan.bulkLanes.isEmpty && (report.phase == .watch || report.phase == .reduced) {
                Text(report.phase == .watch
                     ? "Half shifts would suspend new bulk orders. Signed loads keep their terms."
                     : "Bulk orders are on hold. Smaller shipments can still trade.")
                    .font(.callout).foregroundStyle(PortPalette.warning)
            }
            if !plan.substitutes.isEmpty && report.phase != .closed {
                let lanes = catalog.freightLanes.filter { plan.substitutes.contains($0.id) }.map(\.name)
                let status = report.phase.shifts == 100 ? "Made locally" : "Full shifts would replace"
                Text(status + " · " + lanes.joined(separator: ", "))
                    .font(.callout).foregroundStyle(PortPalette.keyLight)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func subscriptions(_ report: SettlementReport) -> some View {
        let plan = report.plan
        let needed = report.progress.yearsNeeded
        let cargo = catalog.good(plan.evidence)
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel("Import record", detail: report.status)
            HStack(spacing: 5) {
                ForEach(0..<needed, id: \.self) { i in
                    Rectangle().fill(i < report.qualifyingYears ? PortPalette.good : PortPalette.keyTop).frame(height: 6)
                }
            }.accessibilityHidden(true)
            Text("Deliver \(plan.annualUnits) × \(cargo) into a shortage in \(needed) of four trading years. Each year lasts 365 days from the first qualifying arrival. Contracts and spot sales count.")
            HStack(spacing: 12) {
                CommodityIcon(id: plan.evidence, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(report.shortfall) needed today · \(report.unitsThisYear)/\(plan.annualUnits) credited this year")
                        .font(.callout.bold().monospacedDigit())
                    Text(report.nextPeriod.map { "Next year begins " + GameTimeText.day($0) } ?? "No qualifying arrival yet")
                        .foregroundStyle(PortPalette.secondaryInk).font(.caption.monospacedDigit())
                }
            }
            if let dock = openDock {
                if dock.port == site.port {
                    trade(plan.evidence, in: dock)
                } else if let job = dock.desk.jobs(to: site.port).first(where: { $0.offer.commodity == plan.evidence && catalog.project(for: $0.offer) == nil }) {
                    review(job.offer, in: dock)
                } else {
                    route(to: site.port, in: dock)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func competition(_ report: SettlementReport) -> some View {
        let plan = report.plan
        let rival = catalog.settlements[plan.rival]?.name ?? catalog.portName(plan.rival)
        let progress = report.progress
        let review = progress.nextReview.map { "Review " + GameTimeText.day($0) }
        return VStack(alignment: .leading, spacing: 8) {
            let pending = (state.markets[plan.rival]?.settlement?.phase.shifts ?? 0) == 0
            SectionLabel(catalog.portName(plan.export.destination) + " · Current sales", detail: review)
            HStack {
                Text("\(site.name)  \(progress.localSales)").foregroundStyle(PortPalette.good)
                Spacer(minLength: 10)
                Text(pending ? rival + " · Idle" : "\(rival)  \(progress.rivalSales)").foregroundStyle(PortPalette.brass)
            }.font(.headline.monospacedDigit())
            let minimum = (catalog.stations[site.port]?.marketRules[plan.recipe.input]?.targetStock ?? 0) / 12
            let material = catalog.good(plan.recipe.input).lowercased()
            let contest = pending ? "Uncontested orders. " : "Keep the rival’s lead below \(SettlementPlan.exportMargin) units by selling into a shortage. "
            Text(contest + "Fewer than \(minimum) units of \(material) or 90% full output stores also trigger a warning. One healthy review restores both shifts.")
                .foregroundStyle(PortPalette.secondaryInk)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var mill: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Bearings for the new workshops").font(.headline)
            Text("The grinders need four units of iron ore for each bearing set. Look for installation orders here as workshops secure funding. Extra stock can still be sold at the destination exchange.")
                .foregroundStyle(PortPalette.secondaryInk)
            ForEach(store.works.filter { $0.commission?.origin == site.port }) { report in
                orders([report.plan.construction])
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var conveyor: some View {
        let line = site.recipe
        let made = line.inputMilliPerDay / line.inputPerBatch * line.outputPerInput
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                                  : AnyLayout(HStackLayout(spacing: 10))
        return VStack(alignment: .leading, spacing: 11) {
            SectionLabel(site.flow == nil ? "Planned output" : "Next shift", detail: "Per game day")
            layout {
                rate(line.input, amount: site.flow?.inputMilli ?? line.inputMilliPerDay, input: true)
                Image(systemName: textSize.isAccessibilitySize ? "arrow.down" : "arrow.right")
                    .font(.headline).foregroundStyle(PortPalette.brass).accessibilityHidden(true)
                rate(line.output, amount: site.flow?.outputMilli ?? made, input: false)
            }
            if site.flow?.status == .needsInput {
                Text("Low feedstock. Bring \(catalog.good(line.input)) to \(port).").foregroundStyle(PortPalette.warning)
            } else if site.flow?.status == .storageLimited {
                Text("Storage limit. Buy \(catalog.good(line.output)) to clear room for a shift.").foregroundStyle(PortPalette.warning)
            }
        }
    }

    private func rate(_ item: CommodityID, amount: Int, input: Bool) -> some View {
        let book = try? state.pricing(at: site.port, for: item, catalog: catalog)
        let number = (Double(amount) / 1000).formatted(.number.precision(.fractionLength(2...3)))
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                CommodityIcon(id: item, size: 28)
                Text(catalog.good(item)).font(.callout.bold()).fixedSize(horizontal: false, vertical: true)
            }
            Text((input ? "−" : "+") + number)
                .font(.system(size: 23, weight: .bold, design: .monospaced))
                .foregroundStyle(input ? PortPalette.keyLight : PortPalette.good)
            if let book {
                Text("\(book.listing.stock) in stock · \(book.ask?.credits ?? "No ask")")
                    .font(.caption.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
            }
            if let dock = openDock, dock.port == site.port { trade(item, in: dock) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func supplies(_ report: SettlementReport) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("Crew supplies", detail: "Spot bids")
            ForEach([report.plan.provisions, report.plan.construction.commodity], id: \.self) { item in
                if let book = try? state.pricing(at: site.port, for: item, catalog: catalog) {
                    let short = book.listing.stock < book.rule.targetStock / 4
                    HStack(spacing: 10) {
                        CommodityIcon(id: item, size: 32)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(catalog.good(item)).font(.callout.bold())
                            Text("\(book.listing.stock) of \(book.rule.targetStock) target" + (short ? " · Low" : ""))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(short ? PortPalette.warning : PortPalette.secondaryInk)
                        }
                        Spacer(minLength: 0)
                        Text(book.bid?.credits ?? "Full")
                            .font(.callout.bold().monospacedDigit())
                            .foregroundStyle(PortPalette.good)
                    }
                    if let dock = openDock, dock.port == site.port { trade(item, in: dock) }
                }
            }
            if let dock = openDock, dock.port != site.port { route(to: site.port, in: dock) }
        }
    }

    private func orders(_ lanes: [FreightLane]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel("Freight calls", detail: "Base pay")
            ForEach(lanes) { lane in
                let origin = catalog.portName(lane.origin)
                let destination = catalog.portName(lane.destination)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        CommodityIcon(id: lane.commodity, size: 36)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(lane.name).font(.headline)
                            let units = lane.quantity * (catalog.commodities[lane.commodity]?.cargoUnitsPerItem ?? 1)
                            Text("\(origin) → \(destination)  ·  \(lane.quantity) × \(catalog.good(lane.commodity))  ·  \(units) u")
                                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Text(lane.payment.credits).font(.callout.bold().monospacedDigit()).foregroundStyle(PortPalette.good)
                    }
                    if let signed = state.activeJourney, signed.manifest.contract?.lane.id == lane.id {
                        Label("In transit · Arrives " + GameTimeText.day(signed.arrivesAt), systemImage: "checkmark.seal.fill")
                            .foregroundStyle(PortPalette.good)
                    } else if let dock = openDock {
                        if !catalog.canHaul(lane, on: dock.ship) {
                            Label("This load needs a larger hold.", systemImage: "shippingbox")
                                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        } else if dock.port != lane.origin {
                            route(to: lane.origin, in: dock)
                        } else if let job = dock.desk.jobs(to: lane.destination).first(where: { $0.offer.lane.id == lane.id }) {
                            review(job.offer, in: dock)
                        } else if state.board.offers.contains(where: { $0.lane.id == lane.id }) {
                            Text("Posted. Check your hold, range and cargo supply.").foregroundStyle(PortPalette.keyLight)
                        } else {
                            Text("Waiting for a new posting at \(origin).").foregroundStyle(PortPalette.secondaryInk)
                        }
                    }
                }
            }
            Text("Check the pickup board for live terms. Regular loads depend on available stock and demand.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func archive(_ report: SettlementReport) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            SectionLabel("Register", detail: report.progress.firstOpening.map { "First shift " + GameTimeText.day($0) })
            ForEach(Array(report.progress.history.reversed().enumerated()), id: \.offset) { _, entry in
                HStack(alignment: .top, spacing: 12) {
                    InstrumentLabel(GameTimeText.day(entry.at), tone: PortPalette.brass).padding(.top, 3)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.phase.label).fontWeight(.bold)
                        Text(report.summary(of: entry, catalog: catalog)).foregroundStyle(PortPalette.secondaryInk)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private func route(to port: StationID, in dock: Dock) -> some View {
        Button {
            close()
            dock.plan(PlannerIntent(destination: port))
        } label: {
            Label("Plot to " + catalog.portName(port), systemImage: "point.topleft.down.to.point.bottomright.curvepath")
        }
        .buttonStyle(StationKeyStyle()).accessibilityIdentifier("works.route." + port.rawValue)
    }

    private func review(_ offer: FreightOffer, in dock: Dock) -> some View {
        Button {
            close()
            dock.reviewJob(offer)
        } label: {
            Label("Review " + offer.lane.name, systemImage: "doc.text")
        }
        .buttonStyle(StationKeyStyle(primary: true)).accessibilityIdentifier("works.job." + offer.lane.id.rawValue)
    }

    private func trade(_ item: CommodityID, in dock: Dock) -> some View {
        Button {
            close()
            dock.trade(MarketTicket(item: item, side: dock.ship.freeCargo[item, default: 0] > 0 ? .sell : .buy))
        } label: {
            Text("Trade " + catalog.good(item))
        }
        .buttonStyle(StationKeyStyle()).accessibilityIdentifier("works.market." + item.rawValue)
    }
}
