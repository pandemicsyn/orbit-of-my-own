import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// A read-only snapshot for the receiver, exchange and dock. The warehouse
/// owns the receipts even when the captain is on a different ship.
struct ProjectBrief: Identifiable {
    let site: StationProject
    let state: GameState
    let catalog: GameCatalog
    var id: String { site.id }
    var records: [ProjectProgress.Delivery] { state.markets[site.station]?.project?.deliveries ?? [] }
    var invited: Bool { state.captain?.received(site.invitation.id) == true }
    var online: Bool { records.count == site.stages.count }
    var progress: String { "\(records.count)/\(site.stages.count)" }
    var next: StationProject.Stage? {
        guard invited, site.stages.indices.contains(records.count) else { return nil }
        return site.stages[records.count]
    }
    var latest: StoryMilestone? {
        guard invited else { return nil }
        return site.stages.prefix(records.count).last?.report ?? site.invitation
    }
    var issued: GameTime? {
        guard let latest else { return nil }
        return state.captain?.log.first(where: { $0.id == latest.id })?.at
    }
    var onAir: Bool {
        guard let issued else { return false }
        return state.currentTime.elapsedSeconds - issued.elapsedSeconds < 365 * CoreLoopCommandHandler.gameDaySeconds
    }
    var flow: ProductionLine.Flow? { state.production(for: site, catalog: catalog) }
    var status: String {
        switch flow?.status {
        case .needsInput: return "Low " + catalog.good(site.production.input).lowercased()
        case .storageLimited: return "Storage limited"
        case .running: return "Online"
        case nil: return invited ? "\(progress) built" : "Proposed"
        }
    }
    var announcement: String {
        if online { return "\(site.name) is online." }
        if records.isEmpty { return "Invited to build \(site.name). See Wire → Projects." }
        return "\(site.name) · \(progress) built. \(latest?.message.subject ?? "")."
    }
    var cargo: [FreightLane] { online ? [site.export] : next?.job.lanes ?? [] }
    var signed: ActiveJourney? {
        guard let trip = state.activeJourney, let offer = trip.manifest.contract,
              cargo.contains(where: { $0.id == offer.lane.id }) else { return nil }
        return trip
    }
    var pickup: String {
        if !invited { return "Deliver a paid job to \(catalog.portName(site.station))" }
        if let signed { return "Due in \(catalog.portName(signed.destination)) · \(GameTimeText.day(signed.arrivesAt))" }
        if online { return site.export.name + " → " + catalog.portName(site.export.destination) }
        return cargo.map { catalog.portName($0.origin) }.joined(separator: " or ")
    }
    var summary: String {
        if let next, signed == nil { return next.name + " · " + pickup }
        return pickup
    }

    func hasNewReport(since saved: GameState) -> Bool {
        guard let latest else { return false }
        return saved.captain?.received(latest.id) != true
    }

    func rate(_ milli: Int) -> String {
        (Double(milli) / 1_000).formatted(.number.precision(.fractionLength(2...3)))
    }

    func contribution(to item: CommodityID) -> String? {
        guard let flow else { return nil }
        if item == site.production.input { return "Uses \(rate(flow.inputMilli))/day" }
        if item == site.production.output { return "Makes \(rate(flow.outputMilli))/day" }
        return nil
    }
}

extension GameStore {
    var projects: [ProjectBrief] {
        catalog.projects.values.sorted { $0.id < $1.id }.map { ProjectBrief(site: $0, state: state, catalog: catalog) }
    }
    var projectNews: ProjectBrief? {
        projects.filter(\.onAir).max { ($0.issued ?? .zero) < ($1.issued ?? .zero) }
    }
}

extension Dock {
    var localProject: ProjectBrief? {
        store.projects.first { brief in
            if brief.site.station == port { return brief.invited }
            if !brief.invited {
                return state.board.offers.contains { $0.destination == brief.site.station }
            }
            return brief.next?.job.lanes.contains { $0.origin == port } == true
        }
    }
}

struct ProjectLink: View {
    let brief: ProjectBrief
    var headline: String?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: brief.online ? "gearshape.2.fill" : "hammer.fill")
                    .font(.system(size: 17)).foregroundStyle(PortPalette.brass).frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(brief.site.name).font(.callout.bold())
                    Text(headline ?? brief.summary).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                InstrumentLabel(brief.status, tone: brief.flow?.status == .running ? PortPalette.good : PortPalette.keyLight)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }
            .padding(.vertical, 8).frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.console).accessibilityHint("Open project on System Wire")
        .accessibilityIdentifier("project." + brief.id)
    }
}

struct StationProjects: View {
    let store: GameStore
    let request: WireRequest
    @Binding var selected: String?
    let wide: Bool
    let low: Bool
    let close: () -> Void

    var body: some View {
        let sites = store.projects
        if let brief = sites.first(where: { $0.id == selected }) ?? sites.first {
            ScrollView {
                VStack(spacing: 0) {
                    if sites.count > 1 {
                        ConsoleMenu("Project", selection: Binding(get: { brief.id }, set: { selected = $0 }),
                                    choices: sites.map(\.id), showsTitle: true) { id in
                            sites.first { $0.id == id }?.site.name ?? id
                        }
                        .frame(maxWidth: 420, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .accessibilityIdentifier("project.picker")
                    }
                    SiteHeader(brief: brief, wide: wide, low: low)
                    DockRule()
                    let columns = wide
                        ? AnyLayout(HStackLayout(alignment: .top, spacing: 0))
                        : AnyLayout(VStackLayout(spacing: 0))
                    columns {
                        ProjectOperations(brief: brief, request: request, low: low, close: close)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.horizontal, wide ? 24 : 16).padding(.vertical, low ? 14 : 24)
                        ProjectLog(brief: brief, low: low)
                            .frame(maxWidth: wide ? 436 : .infinity, alignment: .topLeading)
                            .padding(.horizontal, wide ? 24 : 16).padding(.vertical, low ? 14 : 24)
                            .background(PortPalette.instrument.opacity(0.68))
                            .overlay(alignment: wide ? .leading : .top) {
                                if wide { Rectangle().fill(PortPalette.seam).frame(width: 1) }
                                else { DockRule() }
                            }
                    }
                    if brief.online {
                        DockRule()
                        ProjectMarket(brief: brief, wide: wide)
                            .padding(wide ? 24 : 16)
                    }
                }
            }
            .id(brief.id)
        }
    }
}

private struct SiteHeader: View {
    let brief: ProjectBrief
    let wide: Bool
    let low: Bool
    private var port: String { brief.catalog.portName(brief.site.station) }

    var body: some View {
        VStack(alignment: .leading, spacing: low ? 7 : 12) {
            HStack(spacing: 8) {
                WorldBadge(port: brief.site.station, catalog: brief.catalog, size: wide ? 30 : 23)
                InstrumentLabel(port + (brief.online ? "   /   Industry" : "   /   Construction"), tone: PortPalette.keyLight)
            }
            Text(brief.site.name)
                .font(.system(size: wide ? 43 : 28, weight: .heavy).width(.condensed))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                ForEach(brief.site.stages.indices, id: \.self) { i in
                    Rectangle().fill(i < brief.records.count ? PortPalette.good : PortPalette.keyTop)
                        .frame(width: wide ? 26 : 17, height: 6)
                }
                Text(brief.status.uppercased())
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(brief.flow?.status == .running ? PortPalette.good : PortPalette.keyLight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, wide ? 330 : 120)
        .padding(.leading, wide ? 30 : 16)
        .padding(.vertical, low ? 10 : 20)
        .frame(minHeight: wide ? (low ? 154 : 216) : 155)
        .background {
            GeometryReader { proxy in
                let size = proxy.size
                let scale = size.height / 332
                let width = BerthFraming.width
                let aim = CGPoint(x: NorthCutArt.base.x, y: 330)
                let x = max(size.width * 0.78, size.width - (width - aim.x - 2) * scale)
                let origin = CGPoint(x: x, y: size.height / 2)
                if brief.catalog.stations[brief.site.station]?.interior == .ceres {
                    Image(AssetManifest.ceresVault.rawValue).resizable()
                        .frame(width: width * scale, height: BerthFraming.height * scale)
                        .position(x: origin.x + (width / 2 - aim.x) * scale,
                                  y: origin.y + (BerthFraming.height / 2 - aim.y) * scale)
                    if (1...NorthCutArt.frames).contains(brief.records.count) {
                        let side = NorthCutArt.side * NorthCutArt.scale * scale
                        Image(AssetManifest.ceresRefinery.rawValue).resizable()
                            .frame(width: side * CGFloat(NorthCutArt.frames), height: side)
                            .offset(x: -CGFloat(brief.records.count - 1) * side)
                            .frame(width: side, height: side, alignment: .leading).clipped()
                            .colorMultiply(Color(red: 0.87, green: 0.925, blue: 0.97))
                            .position(x: origin.x + (NorthCutArt.center.x - aim.x) * scale,
                                      y: origin.y + (NorthCutArt.center.y - aim.y) * scale)
                    }
                }
                LinearGradient(stops: [
                    .init(color: PortPalette.deepSteel, location: 0.3),
                    .init(color: PortPalette.deepSteel.opacity(0.88), location: 0.40),
                    .init(color: PortPalette.deepSteel.opacity(0.03), location: 0.77),
                ], startPoint: .leading, endPoint: .trailing)
            }
            .clipped().accessibilityHidden(true)
        }
    }
}

private struct ProjectOperations: View {
    let brief: ProjectBrief
    let request: WireRequest
    let low: Bool
    let close: () -> Void
    private var site: StationProject { brief.site }
    private var catalog: GameCatalog { brief.catalog }
    private var state: GameState { brief.state }

    // Ask the same desk as Jobs. A remote pickup is a route suggestion,
    // never an advance reservation of an order at another port.
    private var jobs: [JobPreview] {
        guard let dock = request.dock, dock.port == state.player.currentStation,
              state.orders.active == nil else { return [] }
        let destinations = brief.invited ? brief.cargo.map {
            $0.origin == dock.port ? $0.destination : $0.origin
        } : [site.station]
        return dock.desk.jobs(to: destinations)
    }

    var body: some View {
        let available = jobs
        VStack(alignment: .leading, spacing: low ? 9 : 14) {
            if !brief.invited {
                SectionLabel("Earn an invitation")
                Text("Complete a paid freight contract into \(catalog.portName(site.station)) for \(site.invitation.message.from). The first construction order will appear at its pickup port.")
                    .fixedSize(horizontal: false, vertical: true)
                if let dock = request.dock,
                   let inbound = available.first(where: { $0.offer.destination == site.station }) {
                    review(inbound, in: dock)
                }
                DockRule()
                SectionLabel("Planned output")
                conversion(flow: nil)
            } else {
                if let flow = brief.flow {
                    SectionLabel("Production", detail: "Per game day")
                    conversion(flow: flow)
                    DockRule()
                }
                if let signed = brief.signed, let order = signed.manifest.contract {
                    SectionLabel("In transit", detail: order.lane.payment.credits)
                    Label(order.lane.name, systemImage: "shippingbox.fill").font(.headline)
                    AccountLine(brief.pickup, order.payout(at: signed.arrivesAt).credits, color: PortPalette.good)
                } else {
                    if let next = brief.next {
                        SectionLabel(next.name, detail: "Stage \(brief.records.count + 1) of \(site.stages.count)")
                        Text(brief.cargo.count > 1
                             ? "Choose one supplier. Delivering either load completes this stage."
                             : "Sign at the pickup port. The crew collects the load at the site when you dock.")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        SectionLabel("Export contract", detail: "Recurring")
                    }
                    ForEach(brief.cargo) { lane in
                        if lane.id != brief.cargo.first?.id { DockRule() }
                        freight(lane, jobs: available)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func conversion(flow: ProductionLine.Flow?) -> some View {
        let line = site.production
        let uses = flow?.inputMilli ?? line.inputMilliPerDay
        let makes = flow?.outputMilli ?? (line.inputMilliPerDay * line.outputPerInput)
        HStack(alignment: .top, spacing: 10) {
            listing(line.input, milli: uses, input: true)
            Image(systemName: "arrow.right").font(.title2.bold())
                .foregroundStyle(PortPalette.brass).padding(.top, 30).accessibilityHidden(true)
            listing(line.output, milli: makes, input: false)
        }
        .padding(.vertical, 6)
        Group {
            switch flow?.status {
            case .needsInput:
                Text("The plant is short of \(catalog.good(line.input)). Sell a load here to restore the line.")
            case .storageLimited:
                Text("Little room remains for \(catalog.good(line.output)). Buy cells here to free up storage.")
            case .running:
                Text("The plant uses station stock at midnight. Water sold to outbound ships leaves less for the next shift.")
            case nil:
                Text("The finished plant will draw from the station’s own water tanks. Its cells will be available on the exchange.")
            }
        }
        .font(.callout).foregroundStyle(flow?.status == .running || flow == nil ? PortPalette.secondaryInk : PortPalette.warning)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func listing(_ id: CommodityID, milli: Int, input: Bool) -> some View {
        let book = try? state.pricing(at: site.station, for: id, catalog: catalog)
        let market = request.dock != nil && state.player.currentStation == site.station && brief.online && state.orders.active == nil
        let label = VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                CommodityIcon(id: id, size: 33)
                Text(catalog.good(id)).font(.callout.bold())
                if market {
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                }
            }
            Text((input ? "−" : "+") + brief.rate(milli))
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .foregroundStyle(input ? PortPalette.keyLight : PortPalette.good)
            if let book {
                Text("\(book.listing.stock) in stock · Ask \(book.ask?.credits ?? "—")")
                    .font(.caption.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        if market, let dock = request.dock {
            Button {
                close()
                let side: OrderSide = input && dock.ship.freeCargo[id, default: 0] > 0 ? .sell : .buy
                dock.trade(MarketTicket(item: id, side: side))
            } label: { label }
            .buttonStyle(.console).accessibilityHint("Trade " + catalog.good(id))
            .accessibilityIdentifier("project.market." + id.rawValue)
        } else {
            label.accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func freight(_ lane: FreightLane, jobs: [JobPreview]) -> some View {
        let local = lane.origin == state.player.currentStation
        let pickup = catalog.portName(lane.origin)
        let to = catalog.portName(lane.destination)
        let posted = state.board.offers.first { $0.lane.id == lane.id && $0.isOpen(at: state.currentTime) }
        let terms = posted?.lane ?? lane
        let job = jobs.first { $0.offer.lane.id == lane.id }
        let cargo = catalog.good(lane.commodity)
        HStack(spacing: 12) {
            WorldBadge(port: brief.online ? lane.destination : lane.origin, catalog: catalog, size: 46)
            VStack(alignment: .leading, spacing: 5) {
                Text("\(pickup) → \(to)").font(.headline)
                Text("\(lane.quantity) × \(cargo)").font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 4) {
                Text(terms.payment.credits).font(.system(size: 16, weight: .bold, design: .monospaced))
                    .foregroundStyle(PortPalette.good)
                Text(posted == nil ? "Base pay" : "Posted pay").font(.caption).foregroundStyle(PortPalette.secondaryInk)
            }
        }
        if let posted {
            AccountLine("Sign by \(GameTimeText.stamp(posted.acceptUntil))", "Up to +\(terms.priorityBonus.credits)")
        } else {
            let units = (catalog.commodities[lane.commodity]?.cargoUnitsPerItem ?? 0) * lane.quantity
            AccountLine(lane.name, units == 1 ? "1 hold unit" : "\(units) hold units")
        }
        if state.isTravelling {
            Text("Check Jobs at \(pickup) after docking.").orderHint()
        } else if state.orders.active != nil {
            Text("Your current orders have the ship reserved.").orderHint()
        } else if let dock = request.dock {
            if let job {
                if let plan = job.best {
                    AccountLine("Estimated net · \(plan.forecast.quote.burnProfile.rawValue.capitalized)",
                                plan.forecast.net.netText, color: plan.forecast.net.netColor)
                }
                review(job, in: dock)
            } else if local, let posted {
                LoadedDeparture(offer: posted, dock: dock, close: close)
            } else if local {
                Text(unavailable(lane)).orderHint()
            } else {
                let connecting = jobs.filter {
                    $0.offer.destination == lane.origin && $0.best?.affordable == true && ($0.best?.forecast.net ?? 0) > 0
                }.max { ($0.best?.forecast.net ?? 0) < ($1.best?.forecast.net ?? 0) }
                let actions = low ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 10))
                actions {
                    if let connecting {
                        Button {
                            close()
                            dock.reviewJob(connecting.offer)
                        } label: {
                            Label("Paid run to \(pickup)", systemImage: "shippingbox.fill")
                        }.buttonStyle(StationKeyStyle()).accessibilityIdentifier("project.position." + lane.id.rawValue)
                    }
                    Button("Plan flight to \(pickup)") {
                        close()
                        dock.plan(PlannerIntent(destination: lane.origin))
                    }.buttonStyle(StationKeyStyle()).accessibilityIdentifier("project.route." + lane.id.rawValue)
                }
            }
        } else if !local, let passage = request.passage {
            Button("Check passage to \(pickup)") { close(); passage(lane.origin) }.buttonStyle(StationKeyStyle())
        } else {
            Text("Board a ship at \(pickup) to review this job.").orderHint()
        }
    }

    private func review(_ job: JobPreview, in dock: Dock) -> some View {
        Button {
            close()
            dock.reviewJob(job.offer)
        } label: {
            Label("Review " + job.offer.lane.name, systemImage: "doc.text")
        }.buttonStyle(StationKeyStyle(primary: true))
            .accessibilityIdentifier("project.job." + job.offer.lane.id.rawValue)
    }

    private func unavailable(_ lane: FreightLane) -> String {
        if state.liveEvents.contains(where: { $0.suspends(lane, at: state.currentTime) }) {
            return "The dock strike has suspended this load. Check Jobs when the walkout ends."
        }
        if brief.online {
            return "The shuttle posts when \(catalog.portName(lane.destination)) needs a full load of \(lane.quantity) cells."
        }
        return "Waiting for stock at \(catalog.portName(lane.origin)). Check the next freight board."
    }
}

private struct LoadedDeparture: View {
    let offer: FreightOffer
    let dock: Dock
    let close: () -> Void
    @State private var waiting: ApprovedWait?

    private var range: Result<FreightWindow, Error> {
        Result { try dock.store.transferPlanner.freightWindow(for: offer, state: dock.state, catalog: dock.catalog) }
    }

    var body: some View {
        switch range {
        case .failure(let error):
            Text((error as? CommandRejection)?.message ?? "The selected ship cannot fly this route.").orderHint()
        case .success(let range):
            let need = range.now.fuelRequired
            let tank = dock.ship.fuelCapacity
            AccountLine("Loaded · Economy", "\(need) / \(tank) fuel", color: need > tank ? PortPalette.warning : PortPalette.ink)
            if let next = range.efficient, next.withinTank {
                let departure = GameTime(elapsedSeconds: next.departureElapsedSeconds)
                AccountLine("Window · " + GameTimeText.stamp(departure), "\(next.fuelRequired) fuel", color: PortPalette.good)
                if range.canSignLater {
                    Button("Review loaded flight") {
                        var intent = PlannerIntent(destination: offer.destination, job: offer, preferWindow: true)
                        intent.purchase = range.purchase
                        close()
                        dock.plan(intent)
                    }.buttonStyle(StationKeyStyle(primary: true))
                } else {
                    Text(departure > offer.acceptUntil
                         ? "The next window opens after signing closes. Check the new board after waiting."
                         : "This window misses the delivery terms. Check the new board after waiting.").orderHint()
                    Button(dock.state.isPaused ? "Resume time to wait" : "Wait in port for this window") {
                        waiting = ApprovedWait(until: departure, port: dock.port, ship: dock.ship.id)
                    }
                    .buttonStyle(StationKeyStyle())
                    .disabled(dock.state.isPaused || dock.state.orders.active != nil)
                    .accessibilityIdentifier("project.wait")
                    .consoleHelp("Review the wait first. Nothing changes until you confirm.")
                    .gameDialog(item: $waiting) { wait in
                        ProjectWaitDecision.dialog(dock: dock, offer: offer, window: next, current: departure, wait: wait)
                    }
                }
            } else if need > tank {
                Text("Even the efficient window exceeds the tank. Free up the hold or try a longer-range ship.").orderHint()
            } else {
                Text("Check the deadline and reserve space on the next posting.").orderHint()
            }
        }
    }
}

/// Waiting docked for a project load's efficient window: the load, the
/// window, what the wait costs this posting and the rest of the board.
@MainActor
enum ProjectWaitDecision {
    static func dialog(dock: Dock, offer: FreightOffer, window: TransferQuote, current: GameTime?, wait: ApprovedWait) -> GameDialog {
        let catalog = dock.catalog
        let why = DockWaitTerms.blocked(wait, current: current, state: dock.store.state)
        let risk = !DockWaitTerms.lapsing(dock.store.state, before: wait.until).isEmpty
        let confirm = GameDialogAction("Wait until " + GameTimeText.stamp(wait.until), id: "project.wait.confirm",
                                       role: risk ? .destructive : .primary, isEnabled: why == nil,
                                       help: why ?? "Advance the clock in port to this window. Nothing is bought or signed.") {
            // Only the reviewed time, and only while it is still the window offered.
            guard DockWaitTerms.blocked(wait, current: current, state: dock.store.state) == nil else { return }
            dock.send(.advanceTime(to: wait.until))
        }
        let seconds = wait.until.elapsedSeconds - dock.store.state.currentTime.elapsedSeconds
        return GameDialog("Wait for the loaded window?", department: "Projects · \(catalog.portName(wait.port))",
                          reading: "Wait " + GameTimeText.interval(seconds),
                          message: "Prices and jobs can change. You’ll stay docked. No cargo or fuel will be bought.",
                          width: 620, identifier: "project.wait.prompt", actions: [confirm],
                          cancel: GameDialogCancel("Cancel", id: "project.wait.cancel"))
            .hero { DockRouteBanner(catalog: catalog, from: offer.origin, to: offer.destination) }
            .emblem { CommodityIcon(id: offer.commodity, size: 58) }
            .details {
                PlateTerms(rows: terms(dock: dock, offer: offer, window: window, wait: wait), identifier: "project.wait.terms")
            }
    }

    static func terms(dock: Dock, offer: FreightOffer, window: TransferQuote, wait: ApprovedWait) -> [PlateTerms.Row] {
        let catalog = dock.catalog
        let state = dock.store.state
        var rows: [PlateTerms.Row] = [
            .init("Load", "\(offer.quantity) × \(catalog.good(offer.commodity))", key: "load",
                  detail: offer.lane.name + " · " + catalog.portName(offer.origin) + " → " + catalog.portName(offer.destination)),
            .init("Window", GameTimeText.stamp(wait.until), key: "window",
                  detail: "\(window.burnProfile.rawValue.capitalized) · \(window.fuelRequired) / \(dock.ship.fuelCapacity) fuel",
                  tone: .amount),
        ]
        rows.append(.init("This posting", "Closes " + GameTimeText.stamp(offer.acceptUntil), key: "posting",
                          detail: wait.until > offer.acceptUntil ? "Before the window opens. Check the new board after waiting."
                              : "The window misses its delivery terms. Check the new board after waiting.",
                          tone: .warning))
        rows += DockWaitTerms.rows(wait, state: state, catalog: catalog)
        return rows
    }
}

private struct ProjectLog: View {
    let brief: ProjectBrief
    let low: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: low ? 9 : 14) {
            InstrumentLabel("Site record", tone: PortPalette.keyLight)
            ForEach(brief.site.stages.indices, id: \.self) { index in
                let stage = brief.site.stages[index]
                let done = brief.records.indices.contains(index)
                let current = brief.next?.id == stage.id
                let tone = done ? PortPalette.good : current ? PortPalette.brass : PortPalette.secondaryInk
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: done ? "checkmark.circle.fill" : current ? "circle.inset.filled" : "circle")
                        .font(.system(size: 18, weight: .semibold)).foregroundStyle(tone)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(stage.name).font(.headline).foregroundStyle(done || current ? PortPalette.ink : tone)
                        if done {
                            let receipt = brief.records[index]
                            if let lane = stage.job.lanes.first(where: { $0.id == receipt.lane }) {
                                Text("\(receipt.quantity) × \(brief.catalog.good(lane.commodity)) · \(brief.catalog.portName(lane.origin))")
                                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                            }
                            AccountLine(GameTimeText.day(receipt.at), receipt.credits.credits, color: tone)
                        } else {
                            Text(current ? (brief.signed == nil ? "Pickup · " + brief.pickup : "In transit") : "Awaiting clearance")
                                .font(.callout).foregroundStyle(tone)
                        }
                    }
                }.accessibilityElement(children: .combine)
                DockRule()
            }
            if !brief.records.isEmpty {
                AccountLine("Construction pay", brief.records.reduce(0) { $0 + $1.credits }.credits, color: PortPalette.good)
            }
            if let latest = brief.latest, let captain = brief.state.captain {
                let note = captain.message(latest.id, catalog: brief.catalog)
                HStack(spacing: 12) {
                    if let asset = brief.catalog.stations[brief.site.station]?.visualIdentity.authorityPortraitAssetName {
                        Image(asset).resizable().interpolation(.none).scaledToFill()
                            .frame(width: 55, height: 55).clipShape(ClippedPlate(cut: 5)).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(note.subject).font(.headline)
                        Text(note.from).font(.callout.weight(.semibold)).foregroundStyle(PortPalette.instrumentBlue)
                    }
                }.padding(.top, 6)
                Text(note.text).font(.callout).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
