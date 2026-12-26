import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// The first order teaches the two separate decisions, loading and signing.
/// It always quotes the actual contents of the ship and the live order book.
struct OpeningDispatch: View {
    let dock: Dock

    var condensed = false
    private var short: Bool { condensed || dock.compact }

    var hint: PortHint? {
        guard let job = dock.openingJob else { return nil }
        if let spare = dock.spareSale(for: job), let units = dock.catalog.commodities[spare.commodity]?.cargoUnitsPerItem,
           let call = dock.state.captain?.license.callsign {
            return PortHint(.spare, "Welcome, \(call). Sell the spare to free \(units == 1 ? "1 hold unit" : "\(units) hold units"), or keep it and check Jobs.")
        }
        return PortHint.cargo(job, catalog: dock.catalog)
    }

    var body: some View {
        if let job = dock.openingJob {
            dispatch(job)
        } else if let order = dock.featuredOrder,
                  let job = dock.desk.jobs(to: order.destination).first(where: { $0.id == order.id }), let plan = job.best, plan.forecast.net > 0 {
            featured(job, plan)
        } else {
            localReport
        }
    }

    private func featured(_ job: JobPreview, _ plan: LoadPlan) -> some View {
        let offer = job.offer
        let destination = dock.catalog.portName(offer.destination)
        let name = dock.catalog.good(offer.commodity)
        return VStack(alignment: .leading, spacing: short ? 6 : 11) {
            HStack(spacing: 6) {
                Text(offer.lane.name).font(.system(size: short ? 16 : 18, weight: .bold))
                Spacer(minLength: 0)
                Text(offer.lane.payment.credits).font(.system(size: 15, weight: .bold, design: .monospaced))
                    .foregroundStyle(PortPalette.good)
            }.lineLimit(1).minimumScaleFactor(0.76)
            Text("\(offer.quantity) × \(name) to \(destination) by \(GameTimeText.day(offer.dueAt)).")
                .font(.system(size: short ? 14 : 15, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            if !short {
                Text("\(plan.forecast.net.netText) estimated net · \(plan.forecast.quote.burnProfile.rawValue.capitalized)")
                    .font(.system(size: 14)).foregroundStyle(PortPalette.secondaryInk)
            }
            Button { dock.reviewJob(offer) } label: {
                HStack {
                    Text("Review contract")
                    Spacer()
                    if let order = job.purchase {
                        Text("Load \(order.total.credits)").foregroundStyle(PortPalette.brass)
                    } else {
                        Text("Loaded").foregroundStyle(PortPalette.good)
                    }
                    Image(systemName: "chevron.right").font(.caption.bold())
                }.font(.system(size: 14, weight: .semibold)).padding(.horizontal, 4)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }.buttonStyle(StationKeyStyle()).accessibilityIdentifier("dispatch.contract")
                .consoleHelp("Read the contract, cargo cost and arrival deadline before you buy.")
        }
    }

    private func dispatch(_ job: JobPreview) -> some View {
        let first = job.offer
        let destination = dock.catalog.portName(first.destination)
        let cargo = dock.catalog.good(first.commodity).lowercased()
        let bestPayout = job.options.map { first.payout(at: GameTime(elapsedSeconds: $0.arrivalElapsedSeconds)) }.max()
        let bonus = (bestPayout ?? first.lane.payment) - first.lane.payment
        let terms = VStack(alignment: .leading, spacing: short ? 6 : 12) {
            Button { dock.reviewJob(first) } label: {
                HStack(spacing: 7) {
                    Text(first.lane.name).font(.system(size: short ? 16 : 19, weight: .bold))
                    Spacer(minLength: 0)
                    Text(first.lane.payment.credits).font(.system(size: short ? 15 : 17, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.good)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                }
                .lineLimit(1).minimumScaleFactor(0.78)
                .contentShape(Rectangle())
            }.buttonStyle(.console).consoleHelp("View freight jobs")
            VStack(alignment: .leading, spacing: 3) {
                if let guest = first.lane.passenger {
                    Label("\(guest.name)  ·  \(destination)", systemImage: "person.fill")
                        .foregroundStyle(PortPalette.keyLight)
                    Text("\(first.quantity) \(cargo) by \(GameTimeText.day(first.dueAt)) · \(guest.fare.credits) fare included")
                } else {
                    Text("\(destination) needs \(first.quantity) \(cargo) by \(GameTimeText.day(first.dueAt)).")
                }
                if bonus > 0 && first.lane.passenger == nil {
                    Text("Up to \(bonus.credits) extra for speed.").foregroundStyle(PortPalette.secondaryInk)
                }
            }
            .font(.system(size: short ? 14 : 15, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
        }
        return VStack(alignment: .leading, spacing: short ? 6 : 12) {
            terms
            if let sale = dock.spareSale(for: job) {
                if !short {
                    Text("Sell spare machinery to free space for this job.")
                        .font(.system(size: 14)).foregroundStyle(PortPalette.secondaryInk)
                }
                Button {
                    dock.send(.sell(commodity: sale.commodity, quantity: sale.quantity, station: dock.port, ship: dock.ship.id))
                } label: {
                    HStack {
                        Text("Sell spare machinery")
                        Spacer(minLength: 6)
                        Text("+\(sale.total.credits)").foregroundStyle(PortPalette.good)
                    }
                    .padding(.horizontal, 4)
                    .font(.system(size: 14, weight: .bold))
                }
                .buttonStyle(StationKeyStyle())
                .accessibilityIdentifier("dispatch.spare")
                .consoleHelp("Sell one unit of opening machinery now to free space for this delivery.")
            } else if let issue = job.loadingIssue {
                Button { dock.service(.cargo) } label: {
                    Text(issue.message + " Check hold.").font(.callout).foregroundStyle(PortPalette.warning)
                }.buttonStyle(.console)
            } else if let order = job.purchase {
                let maximum = dock.state.maximumOrder(.buy, for: order.commodity, catalog: dock.catalog)
                if !short {
                    Text("\(first.quantity - order.quantity) aboard  ·  \(order.quantity) needed for delivery")
                        .font(.system(size: 14)).foregroundStyle(PortPalette.secondaryInk)
                }
                HStack(spacing: 7) {
                    purchase(order, spot: false)
                    if maximum > order.quantity, let full = try? dock.state.orderQuote(
                        .buy, commodity: order.commodity, quantity: maximum,
                        station: dock.port, ship: dock.ship.id, catalog: dock.catalog
                    ) {
                        purchase(full, spot: true)
                    }
                }
            } else {
                Button("Compare burns to \(destination)") {
                    let direct = job.options.first { $0.departureElapsedSeconds == dock.state.currentTime.elapsedSeconds }
                    let burn = direct?.burnProfile ?? job.best?.forecast.quote.burnProfile ?? .economy
                    dock.plan(PlannerIntent(destination: first.destination, burn: burn, job: first, preferWindow: direct == nil))
                }.buttonStyle(StationKeyStyle(primary: true, height: 46))
                    .accessibilityIdentifier("dispatch.compare")
                    .consoleHelp("Compare fuel, arrival time and earnings before signing.")
            }
        }
    }

    private func purchase(_ order: OrderQuote, spot: Bool) -> some View {
        Button {
            if dock.send(.buy(commodity: order.commodity, quantity: order.quantity, station: dock.port, ship: dock.ship.id)),
               let job = dock.openingJob {
                dock.addToPlan(job.offer, burn: job.best?.forecast.quote.burnProfile)
            }
        } label: {
            VStack(spacing: 1) {
                Text("Load \(order.quantity) \(spot ? "incl. spot" : "for job")")
                    .font(.system(size: 14, weight: .semibold))
                Text(order.total.credits).font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(PortPalette.brass)
            }
            .padding(.vertical, 4)
            .lineLimit(1).minimumScaleFactor(0.72)
        }
        .buttonStyle(StationKeyStyle())
        .accessibilityLabel("Load \(order.quantity) \(dock.catalog.good(order.commodity)) \(spot ? "including spot cargo" : "for job") for \(order.total.credits)")
        .accessibilityIdentifier(spot ? "dispatch.spot" : "dispatch.job")
    }

    /// Each controller points to a local product. Read the current book rather
    /// than making a standing promise about price or availability.
    private var localReport: some View {
        let product: (id: String, report: String) = switch dock.port.rawValue {
        case "station.ceres-mining-one":
            ("water", "The ice crews send their first cut straight to the loading deck.")
        case "station.mars-arcadia-exchange":
            ("machinery", "Arcadia clears signed freight first. The foundry has heavy cargo for the return trip.")
        case "station.earth-luna-gateway":
            ("food", "The greenhouse train unloads right under the concourse. Three hold units per pallet.")
        case "station.mercury-helios-forge":
            ("machinery", "The forge ships four hold units to a crate. Check the weight before you load.")
        case "station.venus-aerostat-exchange":
            ("food", "Cloud-farm pallets go down on the same lifts that bring up our spare parts.")
        case "station.titan-stillwater":
            ("methane", "Our cold plant runs on Far Sound helium and Vesta bearings. Callisto buys the methane.")
        case "station.neptune-far-sound":
            ("pumps", "Triton crews use our helium to test the pumps. They ship dry, even on a packet.")
        case "station.vesta-quiet-works":
            ("bearings", "The spindle turns out close-tolerance bearings for the cold plants and shipyards.")
        case "station.callisto-freeport":
            ("fuel", "Out here the ice crews pack propellant for the long haul back to the Belt.")
        default:
            ("water", "Check today's asking price before loading.")
        }
        let item = CommodityID(rawValue: "commodity." + product.id)
        let book = try? dock.state.pricing(at: dock.port, for: item, catalog: dock.catalog)
        return VStack(alignment: .leading, spacing: short ? 8 : 13) {
            if !short {
                HStack {
                    InstrumentLabel("Local freight")
                    Spacer()
                    InstrumentLabel("Pump  \(dock.station.services.propellantUnitPrice.credits)/u",
                                    tone: PortPalette.instrumentBlue)
                }
            }
            Text(product.report).font(.system(size: short ? 14 : 15, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            if let book, let ask = book.ask {
                Button {
                    dock.trade(MarketTicket(item: item))
                } label: {
                    HStack(spacing: 9) {
                        CommodityIcon(id: item, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dock.catalog.good(item)).font(.system(size: 15, weight: .bold))
                            Text("\(book.listing.stock) in stock")
                                .font(.system(size: 12)).foregroundStyle(PortPalette.secondaryInk)
                        }
                        Spacer(minLength: 0)
                        Text(ask.credits).font(.system(size: 15, weight: .bold, design: .monospaced))
                            .foregroundStyle(PortPalette.brass)
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 4)
                }
                .buttonStyle(StationKeyStyle(height: 50))
                .consoleHelp("Open order ticket")
            } else {
                Button("Check local jobs") { dock.show(.jobs) }.buttonStyle(StationKeyStyle())
            }
        }
    }
}

struct FreightJobsView: View {
    let dock: Dock
    @Binding var selected: String?
    @Environment(\.openWire) private var openWire
    /// What the last Remove did to this job's buy and cargo, or why the
    /// plan refused it. Shown under the job until another is chosen.
    @State private var removal: (job: String, result: JobRemoval)?

    /// A courier's clinic run should be visible ahead of ordinary mail
    /// and berth work. Preserve the dispatcher's order within each group.
    private func specialtyRank(_ lane: FreightLane) -> Int {
        guard lane.isSpecialist else { return 0 }
        if lane.requiredHull != nil || lane.requiredCapabilities.contains(.luxuryCabin) { return 3 }
        return lane.requiredCapabilities.isSubset(of: [.secureMail, .passengerBerth]) ? 1 : 2
    }

    var body: some View {
        let desk = dock.desk
        let featured = dock.featuredOrder?.id
        let jobs = desk.jobs.sorted { a, b in
            if (a.offer.commission != nil) != (b.offer.commission != nil) { return a.offer.commission != nil }
            if (a.offer.eventID != nil) != (b.offer.eventID != nil) { return a.offer.eventID != nil }
            if (a.id == featured) != (b.id == featured) { return a.id == featured }
            return specialtyRank(a.offer.lane) > specialtyRank(b.offer.lane)
        }
        let chosen = jobs.first { $0.id == selected }
        let current = chosen ?? jobs.first
        Workbench(compact: dock.compact, detailOpen: chosen != nil) {
            WorkPane {
                VStack(alignment: .leading, spacing: 0) {
                    SectionLabel("Freight board", detail: "\(dock.state.ledger.completedJobs) delivered")
                        .padding(.horizontal, 18).frame(minHeight: 51)
                        .background(PortPalette.instrument)
                    DockRule()
                    VoyagePlanStrip(dock: dock)
                    if let guest = dock.state.nextReturningCharter(in: dock.catalog) {
                        Text("\(guest.name) eligible from \(GameTimeText.stamp(guest.eligible)) · Posts on board refresh if the destination warehouse needs the load.")
                            .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 16).padding(.vertical, 8)
                        DockRule()
                    }
                    if let region = dock.catalog.belt, region.hub == dock.port,
                       let claim = dock.state.beltClaim(in: dock.catalog) {
                        BeltPosting(region: region, claim: claim, now: dock.state.currentTime)
                        DockRule()
                    }
                    if let strike = dock.state.weather(at: dock.port).first(where: { $0.kind == .strike }) {
                        Button { openWire(strike, dock: dock) } label: {
                            Label("Dock strike · New heavy jobs paused", systemImage: "pause.circle.fill")
                                .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.warning)
                                .padding(.horizontal, 16).frame(minHeight: 44)
                        }.buttonStyle(.console)
                        DockRule()
                    }
                    if let report = localWorks {
                        let missing = report.plan.substitutes.contains { id in
                            dock.catalog.freightLanes.contains { $0.origin == dock.port && $0.id == id }
                        }
                        let detail = missing && report.phase.shifts == 100 ? "Local production replaced regular imports" : nil
                        WorksLink(report: report, catalog: dock.catalog, detail: detail) { openWire.works(report.id, dock: dock) }
                            .padding(.horizontal, 16)
                        DockRule()
                    }
                    ForEach(withdrawals) { site in
                        if let notice = dock.state.markets[site.station]?.industry {
                            IndustryLink(dock: dock, notice: notice,
                                         label: "\(site.name) closed · Regular freight withdrawn")
                                .padding(.horizontal, 16).accessibilityIdentifier("freight.withdrawn")
                            DockRule()
                        }
                    }
                    // Local jobs already link to their own dispatch in the
                    // detail pane. Keep a lead here for off-board work.
                    if let run = dock.state.correspondence.first(where: { run in
                        guard let offers = run.active?.offers else { return false }
                        return !jobs.contains { offers.contains($0.offer) }
                    }) {
                        CampaignLink(run: run, catalog: dock.catalog) { openWire.campaign(run, dock: dock) }
                            .padding(.horizontal, 16)
                        DockRule()
                    }
                    if let entry = dock.state.supplyDecisions.first(where: { $0.award == nil }) {
                        SupplyLink(entry: entry) { openWire.award(entry, dock: dock) }
                            .padding(.horizontal, 16)
                        DockRule()
                    }
                    if let brief = dock.localProject {
                        ProjectLink(brief: brief) { openWire.project(brief.site, dock: dock) }
                            .padding(.horizontal, 16)
                        DockRule()
                    }
                    ForEach(jobs) { job in
                        lane(job, active: !dock.compact && current?.id == job.id)
                    }
                    Text(jobs.isEmpty
                         ? "No open contract fits this ship and its current windows. You can still trade on the spot market."
                         : "Load the goods, then sign at departure. Only the highest bonus pays out. The buyer reserves space until you dock.")
                        .font(.system(size: 14)).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(16)
                    if dock.layout.extended && !jobs.isEmpty {
                        DockRule()
                        HoldList(dock: dock)
                    }
                    if dock.compact && jobs.isEmpty {
                        NextLoads(dock: dock, basis: .hold)
                    }
                }
            }
        } detail: {
            VStack(spacing: 0) {
                if dock.compact {
                    PanelBack(label: "Jobs") { selected = nil }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
                    DockRule()
                }
                ScrollViewReader { reader in
                    WorkPane {
                        if let job = current {
                            VStack(alignment: .leading, spacing: 0) {
                                terms(job, reader: reader)
                                if dock.layout.extended && dock.guidedJob != job.id {
                                    DockRule()
                                    FuelPump(dock: dock)
                                }
                            }
                        } else {
                            NextLoads(dock: dock, basis: .hold)
                        }
                    }
                }.id(current?.id)
                if let current, dock.guidedJob == current.id {
                    DockRule()
                    VStack(spacing: 7) {
                        if dock.compact, let hint = OpeningDispatch(dock: dock).hint {
                            Text(hint.text).font(.callout).foregroundStyle(PortPalette.ink)
                                .fixedSize(horizontal: false, vertical: true)
                                .guideVoice(hint.topic == .load ? .load : nil, requiring: .dispatch)
                        }
                        jobAction(current, guided: true)
                            .guideTarget(true)
                    }
                    .padding(.horizontal, 17).padding(.vertical, 10)
                    .background(PortPalette.instrument)
                }
            }
        }
        .onChange(of: jobs.map(\.id)) { _, ids in
            if let selected, !ids.contains(selected) { self.selected = nil }
        }
    }

    private func lane(_ job: JobPreview, active: Bool) -> some View {
        let offer = job.offer
        return Button {
            if offer.id == dock.state.firstDispatch(in: dock.catalog)?.id { dock.store.guide.reviewedDispatch() }
            selected = offer.id
        } label: {
            HStack(spacing: 12) {
                if let icon = dock.catalog.stations[offer.destination]?.visualIdentity.mapIconAssetName {
                    Image(icon).resizable().interpolation(.none).scaledToFit().frame(width: 44, height: 44)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let guest = offer.lane.passenger {
                        Label(guest.name, systemImage: "person.fill")
                            .font(.caption.bold()).foregroundStyle(PortPalette.keyLight)
                    } else if let id = offer.commission, let commission = dock.catalog.registry?.commission(id) {
                        InstrumentLabel(commission.sender, tone: PortPalette.keyLight)
                    } else if offer.rateBonus > 0 {
                        InstrumentLabel("Preferred rate", tone: PortPalette.good)
                    }
                    if let market = offer.demandTitle {
                        InstrumentLabel(market, tone: offer.demandTone)
                    }
                    if offer.eventID != nil { InstrumentLabel("Wire job", tone: PortPalette.keyLight) }
                    Text(dock.catalog.portName(offer.destination))
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(active ? PortPalette.brass : PortPalette.ink)
                    if offer.lane.isSpecialist {
                        Text(offer.lane.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(PortPalette.instrumentBlue)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("\(offer.quantity) × \(dock.catalog.good(offer.commodity))")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(PortPalette.secondaryInk)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(offer.lane.payment.credits)
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.good)
                    Text("Due \(GameTimeText.day(offer.dueAt))")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.secondaryInk)
                }
                if dock.compact {
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: dock.compact ? 76 : 73)
            .modifier(SelectionRow(selected: active))
        }
        .buttonStyle(.console)
        .accessibilityIdentifier("job.\(offer.id)")
        .consoleHelp([offer.demandSummary(in: dock.catalog), "Check the required load, signing cutoff and possible bonuses."]
            .filter { !$0.isEmpty }.joined(separator: ". "))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var localWorks: SettlementReport? {
        dock.store.works.first { report in
            if report.commission?.origin == dock.port { return true }
            guard let latest = report.progress.history.last,
                  dock.state.currentTime < latest.at.addingDays(365) else { return false }
            return report.plan.station == dock.port || dock.catalog.freightLanes.contains {
                $0.origin == dock.port && report.plan.substitutes.contains($0.id)
            }
        }
    }

    private var withdrawals: [IndustrySite] {
        dock.catalog.industries.filter { site in
            guard dock.state.markets[site.station]?.industry?.change.status == .closed else { return false }
            return site.station == dock.port || dock.catalog.freightLanes.contains {
                $0.origin == dock.port && site.buysOrSells($0)
            }
        }
    }

    private func terms(_ job: JobPreview, reader: ScrollViewProxy) -> some View {
        let offer = job.offer
        let lane = offer.lane
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(lane.name).font(.system(size: 20, weight: .bold))
                Spacer(minLength: 4)
                Text(lane.payment.credits).font(.system(size: 17, weight: .bold, design: .monospaced))
                    .foregroundStyle(PortPalette.good)
            }
            HStack {
                CargoName(item: offer.commodity, catalog: dock.catalog, quantity: offer.quantity)
                Spacer()
                if let stock = stock(for: offer) {
                    Text(stock.text)
                        .font(.callout.bold()).foregroundStyle(stock.ready ? PortPalette.good : PortPalette.secondaryInk)
                        .consoleHelp(stock.help)
                        .accessibilityIdentifier("job.stock")
                }
            }
            planState(offer)
            if let removal, removal.job == offer.id {
                let text = removal.result.refusal ?? removal.result.account ?? ""
                Label(text, systemImage: removal.result.refusal == nil ? "info.circle" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(removal.result.refusal == nil ? PortPalette.secondaryInk : PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("job.removal")
            }
            if dock.state.captain != nil, let specialty = MerchantEndorsement.allCases.first(where: {
                $0.credits(offer.commodity, in: dock.catalog)
            }), dock.state.qualifyingRuns(specialty, in: dock.catalog) < 3 {
                let count = dock.state.qualifyingRuns(specialty, in: dock.catalog)
                Label("\(specialty.rawValue) qualification · run \(count + 1) of 3",
                      systemImage: "person.text.rectangle")
                    .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.instrumentBlue)
            }
            if let id = offer.commission, let commission = dock.catalog.registry?.commission(id) {
                Label("Reserved for \(dock.state.captain?.license.callsign ?? "you") by \(commission.sender)",
                      systemImage: "envelope.badge.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.keyLight)
                if dock.catalog.project(for: offer) != nil {
                    Text("The site takes the entire contract load. Only extra cargo goes to the exchange.")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                }
            } else if offer.rateBonus > 0 {
                Text("\(offer.premiumDescription) · \(offer.rateBonus.credits) included in base pay")
                    .font(.callout).foregroundStyle(PortPalette.good)
            }
            if offer.demand != nil {
                MarketRateNotes(offer: offer, catalog: dock.catalog)
            }
            if let project = dock.store.works.first(where: { report in
                report.plan.lanes.contains { $0.id == lane.id }
            }) {
                let message = project.plan.construction.id == lane.id
                    ? "The worksite takes this load. Installation takes \(SettlementPlan.installationDays) days." : nil
                WorksLink(report: project, catalog: dock.catalog, detail: message) { openWire.works(project.id, dock: dock) }
            } else if let run = dock.state.campaign(for: offer) {
                CampaignLink(run: run, catalog: dock.catalog) { openWire.campaign(run, dock: dock) }
                if let offers = run.active?.offers, offers.count > 1 {
                    Text("Delivering this job closes the competing bid.").font(.callout).foregroundStyle(PortPalette.brass)
                }
            } else if let site = dock.catalog.industries.first(where: { $0.replacement.id == lane.id }),
                      let notice = dock.state.markets[site.station]?.industry {
                IndustryLink(dock: dock, notice: notice, label: "Relief shipment · \(site.name) closed")
                    .accessibilityIdentifier("freight.relief")
            } else if let entry = dock.state.supplyDecision(for: offer) {
                SupplyLink(entry: entry) { openWire.award(entry, dock: dock) }
            } else if let id = offer.eventID, let event = dock.state.liveEvents.first(where: { $0.id == id }) {
                Button { openWire(event, dock: dock) } label: {
                    Label(event.title(at: dock.state.currentTime), systemImage: "antenna.radiowaves.left.and.right")
                        .font(.callout.bold()).foregroundStyle(PortPalette.keyLight).frame(minHeight: 34)
                }.buttonStyle(.console)
            }
            if let guest = lane.passenger {
                CabinNote(guest: guest)
            } else if lane.isSpecialist {
                InstrumentLabel(lane.requirements(in: dock.catalog), tone: PortPalette.instrumentBlue)
            }
            if let plan = job.best {
                forecast(plan)
            }
            if dock.guidedJob != job.id { jobAction(job) }
            if dock.guidedJob != job.id, job.best?.affordable == true, job.loadingIssue == nil,
               dock.state.orders.active == nil, dock.ship.consignments.isEmpty,
               dock.state.throughFreightIssue(offer, catalog: dock.catalog) == nil {
                if dock.store.voyageDraft == nil {
                    BuyerComparison(dock: dock, offer: offer) {
                        reader.scrollTo(dock.ship.id, anchor: .top)
                    }.id(dock.ship.id)
                } else {
                    Text("Two-buyer comparisons start with an empty Flight plan.")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            DockRule()
            VStack(spacing: 5) {
                FreightPostingLine(offer: offer)
                AccountLine("Priority +\(lane.priorityBonus.credits)", GameTimeText.deadline(offer.priorityBy))
                AccountLine("Early +\(lane.earlyBonus.credits)", GameTimeText.deadline(offer.earlyBy))
                AccountLine("Deliver by", GameTimeText.deadline(offer.dueAt))
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, dock.compact ? 0 : 14)
        .padding(.bottom, 14)
    }

    @ViewBuilder private func jobAction(_ job: JobPreview, guided: Bool = false) -> some View {
        let offer = job.offer
        if let sale = dock.spareSale(for: job) {
            Button("Sell spare machinery · +\(sale.total.credits)") {
                dock.send(.sell(commodity: sale.commodity, quantity: sale.quantity,
                                station: dock.port, ship: dock.ship.id))
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 46))
            .consoleHelp("This load won’t fit. Sell one spare to free enough cargo space.")
        } else if let issue = job.loadingIssue {
            Text(issue.message).foregroundStyle(PortPalette.warning).font(.callout)
            Button("Manage hold") { dock.service(.cargo) }.buttonStyle(StationKeyStyle())
        } else if let purchase = job.purchase {
            HStack(spacing: 8) {
                if !guided, let plan = job.best {
                    Button("Preview flight") { dock.plan(PlannerIntent(plan)) }
                        .buttonStyle(StationKeyStyle(height: 46))
                        .accessibilityIdentifier("job.preview")
                        .consoleHelp("See how this flight would pay before buying cargo.")
                }
                Button("Buy \(purchase.quantity) \(dock.catalog.good(purchase.commodity)) · \(purchase.total.credits)") {
                    if dock.send(.buy(commodity: purchase.commodity, quantity: purchase.quantity,
                                      station: dock.port, ship: dock.ship.id)) {
                        dock.addToPlan(offer, burn: job.best?.forecast.quote.burnProfile)
                    }
                }.buttonStyle(StationKeyStyle(primary: true, height: 46)).accessibilityIdentifier("job.load")
                    .consoleHelp("Buy the missing cargo now. You sign for the delivery at departure.")
            }
            .portHint(guided ? nil : PortHint.cargo(job, catalog: dock.catalog))
        } else if let plan = job.best {
            Button("Plan delivery to \(dock.catalog.portName(offer.destination))") {
                // Don't turn the first lesson into a wait for a better
                // window when the ship can deliver now.
                if guided, let now = job.options.first(where: {
                    $0.departureElapsedSeconds == dock.state.currentTime.elapsedSeconds
                }) {
                    dock.plan(PlannerIntent(destination: offer.destination, burn: now.burnProfile, job: offer))
                } else {
                    dock.plan(PlannerIntent(plan))
                }
            }.buttonStyle(StationKeyStyle(primary: true, height: 46)).accessibilityIdentifier("job.plan")
                .consoleHelp("Check the deadline and choose a burn before signing.")
                .portHint(guided ? nil : PortHint.cargo(job, catalog: dock.catalog))
        }
    }

    /// Goods aboard for a job not yet in the plan, after the plan's own
    /// first-leg jobs take their share: free units are one pool, so the
    /// same water is never shown as ready for two jobs. A planned job's
    /// status is on its plan row instead.
    private func stock(for offer: FreightOffer) -> (text: String, ready: Bool, help: String)? {
        let review = dock.store.voyageReview()
        if review?.jobs.contains(where: { $0.id == offer.id }) == true { return nil }
        let free = dock.state.player.boardedShip?.freeCargo[offer.commodity, default: 0] ?? 0
        let first = review.flatMap { $0.elsewhere ? nil : $0.draft.first }
        let claimed = first.map { stop in
            stop.heldShares(from: dock.state.player.boardedShip?.freeCargo ?? [:])
                .filter { id, _ in stop.jobs.contains { $0.id == id && $0.commodity == offer.commodity } }
                .values.reduce(0, +)
        } ?? 0
        let open = max(0, free - claimed)
        let have = min(open, offer.quantity)
        let good = dock.catalog.good(offer.commodity).lowercased()
        let help = "\(free) × \(good) free aboard" + (claimed > 0 ? ", \(claimed) of it for jobs already in your plan" : "")
            + ". This job needs \(offer.quantity)."
        if have >= offer.quantity { return ("Goods aboard", true, help) }
        return (claimed > 0 ? "\(have)/\(offer.quantity) free · \(claimed) planned" : "\(have)/\(offer.quantity) aboard", false, help)
    }

    /// Where this job stands in the shared voyage plan. Loading cargo or
    /// planning a delivery adds it. Only departure or orders sign it.
    @ViewBuilder private func planState(_ offer: FreightOffer) -> some View {
        if let review = dock.store.voyageReview(), let entry = review.jobs.first(where: { $0.id == offer.id }) {
            HStack(spacing: 8) {
                InstrumentLabel("In your plan", tone: PortPalette.keyLight)
                VoyageStatusTag(status: entry.status)
                Spacer(minLength: 2)
                Button("Remove") {
                    // Only from the plan this row was drawn from, by the
                    // same rule as Flight. A refusal is shown, not dropped.
                    removal = (offer.id, dock.store.removeJob(offer, from: review))
                }
                .buttonStyle(.console).font(.callout.bold()).foregroundStyle(PortPalette.brass)
                .accessibilityIdentifier("job.removeFromPlan")
                .consoleHelp("Remove this job from your voyage plan. Cargo already aboard stays aboard. The buy drops by only what this job needed; other work and extra goods you planned stay.")
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .accessibilityIdentifier("job.planState")
        } else if dock.store.voyage.leftOut.contains(offer.id),
                  let ship = dock.state.player.boardedShip, ship.freeCargo[offer.commodity, default: 0] >= offer.quantity {
            // Loaded for this job, but the plan holds other work. Adding
            // it asks the captain first, never replaces the plan here.
            HStack(spacing: 8) {
                InstrumentLabel("Loaded · not in your plan", tone: PortPalette.brass)
                Spacer(minLength: 2)
                Button("Review flight") { dock.plan(PlannerIntent(destination: offer.destination, job: offer)) }
                    .buttonStyle(.console).font(.callout.bold()).foregroundStyle(PortPalette.brass)
                    .accessibilityIdentifier("job.reviewPlan")
                    .consoleHelp("Open Flight to keep your plan, replace it or add \(dock.catalog.portName(offer.destination)) as a stop.")
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .accessibilityIdentifier("job.planState")
        }
    }

    private func forecast(_ plan: LoadPlan) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(plan.forecast.quote.burnProfile.rawValue.capitalized).font(.callout.bold())
                if plan.waitSeconds > 0 { Text("Wait \(GameTimeText.interval(plan.waitSeconds))").font(.caption) }
                Spacer()
                Text("\(plan.forecast.net.netText) est. net")
                    .font(.system(.callout, design: .monospaced, weight: .bold)).foregroundStyle(plan.forecast.net.netColor)
            }
            let spot = plan.forecast.manifest.forecastSales.contains { $0.kind == .spot }
            Text("\(spot ? "With spot sales" : "Whole trip") · \(plan.forecast.ratePerDay.rateText) · \(plan.forecast.fuelToBuy) fuel to buy")
                .font(.system(size: 13)).foregroundStyle(PortPalette.secondaryInk)
                .help(spot ? "Includes selling spare cargo at estimated destination prices. You decide what to sell after docking." : "Estimated net after cargo costs, fuel and fees, including any wait.")
            if !plan.affordable {
                Text("Keep \(plan.forecast.topUpCost.credits) for tank fuel. Sell cargo to cover the shortfall.")
                    .font(.callout).foregroundStyle(PortPalette.warning)
            }
        }
    }
}

struct FreightPostingLine: View {
    let offer: FreightOffer

    var body: some View {
        if offer.eventID == nil {
            AccountLine("Sign by", GameTimeText.deadline(offer.acceptUntil), color: PortPalette.brass)
        } else {
            AccountLine("Wire posted", GameTimeText.deadline(offer.postedAt), color: PortPalette.brass)
        }
    }
}

struct DepartureWindow: View {
    let dock: Dock
    let flight: TransferQuote
    let topUpCost: Int

    var body: some View {
        let destination = StationID(rawValue: flight.destination.rawValue)
        let port = dock.catalog.portName(destination)
        let wait = flight.departureElapsedSeconds - dock.state.currentTime.elapsedSeconds
        let units = max(0, flight.fuelRequired - dock.ship.fuel)
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel("Flight window", detail: GameTimeText.interval(wait) + " wait")
            Text("\(flight.burnProfile.rawValue.capitalized) to \(port) · \(GameTimeText.stamp(GameTime(elapsedSeconds: flight.departureElapsedSeconds)))")
                .font(.callout.bold())
            Text(units == 0 ? "Your tank covers this burn." : "Keep \(topUpCost.credits) to buy \(units) fuel before departure.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            Button("Review window to \(port)") {
                dock.plan(PlannerIntent(destination: destination, burn: flight.burnProfile, preferWindow: true))
            }.buttonStyle(StationKeyStyle())
        }

    }
}

struct SponsoredDispatch: View {
    let dock: Dock
    let route: SponsoredRoute
    @State private var asking: SponsoredAsk?

    var body: some View {
        let port = dock.catalog.portName(route.destination)
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel("Sponsored delivery", detail: "+\(FlightManifest.sponsorshipPay.credits)")
            Text("Carry one sealed crate to \(port). The authority supplies \(route.fuelProvided) missing fuel at launch and pays at arrival. This run does not unlock fittings.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            if let wait = route.waitUntil {
                AccountLine("Economy window", GameTimeText.stamp(wait))
            }
            if route.needsSpace {
                Text("Free one hold unit. Sell cargo or surrender it if the warehouse is full.")
                    .font(.callout).foregroundStyle(PortPalette.warning)
                Button("Manage cargo") { dock.service(.cargo) }.buttonStyle(StationKeyStyle())
            } else {
                Button(route.waitUntil == nil ? "Sponsored flight to \(port)" : "Wait and fly to \(port)") {
                    asking = SponsoredAsk(route: route, port: dock.port, ship: dock.ship.id)
                }
                .buttonStyle(StationKeyStyle(primary: true, height: 46))
                .accessibilityIdentifier("sponsored.review")
                .consoleHelp("Review the sponsored terms. Nothing departs until you confirm.")
            }
        }
        .gameDialog(item: $asking) { ask in
            SponsoredDecision.dialog(dock: dock, current: route, ask: ask)
        }
    }
}

/// The sponsored terms the captain reviewed, from the dock that showed them.
/// The flight sends exactly this destination and wait; the authority
/// refuses them if its offer has moved on.
struct SponsoredAsk: Equatable {
    let route: SponsoredRoute
    let port: StationID
    let ship: ShipID
}

/// The authority's offer as a decision: the crate, the dates, the fuel it
/// adds, what it pays and what a wait would cost.
@MainActor
enum SponsoredDecision {
    /// `current` is the offer the dock shows now. A flight that leaves now
    /// lands a little later with every tick of the dock clock, so the plate
    /// reads its dates from `current` and checks only what the authority
    /// checks: the destination and the wait.
    static func dialog(dock: Dock, current: SponsoredRoute?, ask: SponsoredAsk) -> GameDialog {
        let catalog = dock.catalog
        let route = live(ask, current: current)
        let port = catalog.portName(route.destination)
        let state = dock.store.state
        let why = blocked(ask, current: current, state: state)
        let risk = !lapsing(route, state: state).isEmpty
        let depart = GameDialogAction(route.waitUntil == nil ? "Depart for \(port)" : "Wait and depart for \(port)",
                                      id: "sponsored.depart", role: risk ? .destructive : .primary,
                                      isEnabled: why == nil,
                                      help: why ?? "Fly Economy to \(port) with the sealed crate.") {
            // Sends the reviewed destination and wait only. A changed offer
            // is refused, not swapped in.
            guard blocked(ask, current: current, state: dock.store.state) == nil else { return }
            dock.send(.sponsoredDeparture(destination: ask.route.destination, waitUntil: ask.route.waitUntil, ship: ask.ship))
        }
        return GameDialog("Accept sponsored delivery?", department: "Port authority · \(catalog.portName(ask.port))",
                          reading: "+\(FlightManifest.sponsorshipPay.credits) on arrival",
                          message: "We’ll use your tank fuel first. The sealed crate leaves the hold at \(port) on \(GameTimeText.stamp(route.arrival)).",
                          width: 620, identifier: "sponsored.prompt", actions: [depart],
                          cancel: GameDialogCancel("Cancel", id: "sponsored.cancel"))
            .hero { DockRouteBanner(catalog: catalog, from: ask.port, to: route.destination) }
            .details { PlateTerms(rows: terms(dock: dock, ask: ask, current: current), identifier: "sponsored.terms") }
    }

    /// The offer as shown now when it is still the reviewed one, else the reviewed terms.
    static func live(_ ask: SponsoredAsk, current: SponsoredRoute?) -> SponsoredRoute {
        guard let current, current.destination == ask.route.destination, current.waitUntil == ask.route.waitUntil else {
            return ask.route
        }
        return current
    }

    /// Why the reviewed terms can no longer fly, in the authority's words.
    static func blocked(_ ask: SponsoredAsk, current: SponsoredRoute?, state: GameState) -> String? {
        guard state.player.currentStation == ask.port, state.player.activeShip == ask.ship, !state.isTravelling,
              let ship = state.player.boardedShip else {
            return "You’re no longer docked with this ship."
        }
        if state.orders.active != nil { return "Your current orders have the ship reserved." }
        guard let current, current.destination == ask.route.destination, current.waitUntil == ask.route.waitUntil else {
            return "The sponsored terms changed. Close this and review the new offer."
        }
        if current.needsSpace { return "Free one hold unit for the sealed load." }
        if let wait = current.waitUntil, state.isPaused, wait > state.currentTime {
            return "Resume the clock before waiting for a departure."
        }
        // The launch keeps this ship's signed work deliverable, as every launch does.
        if let late = refused(ship, route: current).first {
            return "\(late.offer.lane.name) is due before this flight lands. Release it at this berth or choose a faster flight."
        }
        return nil
    }

    /// This ship's signed work still aboard at launch that falls due before
    /// landing: the authority won't launch with it.
    static func refused(_ ship: ShipState, route: SponsoredRoute) -> [Consignment] {
        ship.consignments.filter { $0.dueAt >= (route.waitUntil ?? .zero) && $0.dueAt < route.arrival }
            .sorted { $0.dueAt < $1.dueAt }
    }

    /// Signed work, on any hull, that falls due unpaid before landing,
    /// except what stops the launch instead.
    static func lapsing(_ route: SponsoredRoute, state: GameState) -> [Consignment] {
        let stopping = state.player.boardedShip.map { Set(refused($0, route: route).map(\.id)) } ?? []
        return DockWaitTerms.lapsing(state, before: route.arrival).filter { !stopping.contains($0.id) }
    }

    static func terms(dock: Dock, ask: SponsoredAsk, current: SponsoredRoute?) -> [PlateTerms.Row] {
        let state = dock.store.state
        let catalog = dock.catalog
        let route = live(ask, current: current)
        let port = catalog.portName(route.destination)
        var rows: [PlateTerms.Row] = []
        if let wait = route.waitUntil {
            rows.append(.init("Departs", GameTimeText.stamp(wait), key: "departs",
                              detail: "Economy window · wait \(GameTimeText.interval(wait.elapsedSeconds - state.currentTime.elapsedSeconds)) in port",
                              tone: .amount))
        } else {
            rows.append(.init("Departs", "Now", key: "departs", detail: "Economy burn", tone: .amount))
        }
        rows.append(.init("Arrives", GameTimeText.stamp(route.arrival), key: "arrives", detail: port, tone: .amount))
        rows.append(.init("Pay", "+\(FlightManifest.sponsorshipPay.credits)", key: "pay",
                          detail: "On arrival · no fitting credit", tone: .good))
        rows.append(.init("Fuel", route.fuelProvided > 0 ? "Authority adds \(route.fuelProvided)" : "Your tank covers it",
                          key: "fuel", detail: "\(dock.ship.fuel) aboard now"))
        if let wait = route.waitUntil {
            rows += DockWaitTerms.board(state, until: wait, catalog: catalog)
        }
        if let ship = state.player.boardedShip, ship.id == ask.ship, let late = refused(ship, route: route).first {
            rows.append(.init("Blocks launch", "\(late.offer.lane.name) due first", key: "refused",
                              detail: "Due \(GameTimeText.stamp(late.dueAt)), before this flight lands. Release it at this berth or choose a faster flight.",
                              tone: .warning))
        }
        rows += DockWaitTerms.signed(lapsing(route, state: state), catalog: catalog, landing: true)
        return rows
    }
}

// MARK: Decision plates for trade and projects

/// The terms on a decision plate: one labelled line per amount, date or
/// consequence. A warning carries a mark and the word as well as colour.
struct PlateTerms: View {
    struct Row: Identifiable, Equatable {
        enum Tone { case plain, amount, good, warning }
        let label: String
        let value: String
        /// Accessibility identifier suffix, stable across wording changes.
        let key: String
        var detail: String?
        var tone: Tone = .plain
        var id: String { key }

        init(_ label: String, _ value: String, key: String, detail: String? = nil, tone: Tone = .plain) {
            self.label = label
            self.value = value
            self.key = key
            self.detail = detail
            self.tone = tone
        }
    }

    let rows: [Row]
    var identifier: String?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let soft = contrast == .increased ? PortPalette.ink : PortPalette.secondaryInk
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 10) {
            ForEach(rows) { row in
                GridRow {
                    InstrumentLabel(row.label, tone: row.tone == .warning ? PortPalette.warning : PortPalette.secondaryInk)
                        .gridColumnAlignment(.leading)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if row.tone == .warning {
                                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12, weight: .bold))
                                    .accessibilityHidden(true)
                            }
                            Text(row.value)
                                .font(row.tone == .amount || row.tone == .good
                                      ? .system(size: 15, weight: .bold, design: .monospaced)
                                      : .system(size: 14, weight: .semibold))
                        }
                        .foregroundStyle(color(row.tone))
                        if let detail = row.detail {
                            Text(detail).font(.system(size: 12, weight: .medium)).foregroundStyle(soft)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text((row.tone == .warning ? "Warning, " : "") + row.label + ", " + row.value
                                             + (row.detail.map { ". " + $0 } ?? "")))
                    .accessibilityIdentifier((identifier ?? "plate.terms") + "." + row.key)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .instrumentWell(cut: 6)
    }

    private func color(_ tone: Row.Tone) -> Color {
        switch tone {
        case .plain: PortPalette.ink
        case .amount: PortPalette.keyLight
        case .good: PortPalette.good
        case .warning: PortPalette.warning
        }
    }
}

/// A port through its window, with the route across it: the hero of a
/// departure or wait plate.
struct DockRouteBanner: View {
    let catalog: GameCatalog
    let from: StationID
    let to: StationID
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let art = catalog.stations[to]?.visualIdentity.backgroundAssetName {
                // Port backdrops frame the body in the upper middle.
                Image(art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(height: 280, alignment: .top)
                    .offset(y: -34)
                    .frame(height: 112, alignment: .top)
                    .clipped()
            } else {
                PortPalette.deepSteel.frame(height: 112)
            }
            LinearGradient(colors: [.clear, PortPalette.deepSteel.opacity(contrast == .increased ? 0.96 : 0.86)],
                           startPoint: .center, endPoint: .bottom)
            HStack(spacing: 8) {
                port(from)
                if from != to {
                    Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(PortPalette.keyLight)
                    port(to)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 10)
        }
        .frame(height: 112)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(from == to ? catalog.portName(to) : "Route \(catalog.portName(from)) to \(catalog.portName(to))")
    }

    private func port(_ id: StationID) -> some View {
        HStack(spacing: 6) {
            if let icon = catalog.stations[id]?.visualIdentity.mapIconAssetName {
                Image(icon).resizable().interpolation(.none).scaledToFit().frame(width: 20, height: 20)
            }
            Text(catalog.portName(id).uppercased())
                .font(.system(size: 13, weight: .bold, design: .monospaced)).tracking(1)
                .foregroundStyle(PortPalette.ink)
                .lineLimit(1)
        }
        .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
    }
}

/// A wait in port as the captain approved it: the exact time, at the
/// port and on the ship that asked. Nothing else may run on this approval.
struct ApprovedWait: Equatable {
    let until: GameTime
    let port: StationID
    let ship: ShipID?
}

/// What a wait in port changes, read from the live state without acting.
@MainActor
enum DockWaitTerms {
    /// Why the approved wait can't run now, or nil. `current` is the time
    /// the desk would offer now; a moved date needs a fresh review.
    static func blocked(_ wait: ApprovedWait, current: GameTime?, state: GameState) -> String? {
        if state.player.currentStation != wait.port || state.player.activeShip != wait.ship || state.isTravelling {
            return "You’re no longer docked with this ship."
        }
        if state.orders.active != nil { return "Your current orders have the ship reserved." }
        if state.isPaused { return "Resume the clock before waiting." }
        if wait.until <= state.currentTime { return "That time has already passed." }
        if current != wait.until { return "The date changed. Close this and review the new one." }
        return nil
    }

    /// Signed work, on any hull, still payable now that falls due before `time`.
    /// A docked hull keeps work due this very second until the clock passes it.
    static func lapsing(_ state: GameState, before time: GameTime) -> [Consignment] {
        state.consignments.filter { $0.dueAt >= state.currentTime && $0.dueAt < time }
            .sorted { $0.dueAt < $1.dueAt }
    }

    static func rows(_ wait: ApprovedWait, state: GameState, catalog: GameCatalog) -> [PlateTerms.Row] {
        let seconds = wait.until.elapsedSeconds - state.currentTime.elapsedSeconds
        var rows = [PlateTerms.Row("Wait", GameTimeText.interval(seconds), key: "wait",
                                   detail: "Until " + GameTimeText.stamp(wait.until), tone: .amount)]
        rows += board(state, until: wait.until, catalog: catalog)
        rows += signed(state, before: wait.until, catalog: catalog, landing: false)
        rows.append(.init("Unchanged", "You stay docked at \(catalog.portName(wait.port))", key: "unchanged",
                          detail: "No cargo or fuel is bought, sold or signed."))
        return rows
    }

    /// Posted jobs at this dock that close before `time`.
    static func board(_ state: GameState, until time: GameTime, catalog: GameCatalog) -> [PlateTerms.Row] {
        let closing = state.board.offers.filter { $0.isOpen(at: state.currentTime) && $0.acceptUntil < time }
            .sorted { $0.acceptUntil < $1.acceptUntil }
        guard let first = closing.first else { return [] }
        return [.init("Board", closing.count == 1 ? "1 posted job closes first" : "\(closing.count) posted jobs close first",
                      key: "board", detail: "\(first.lane.name) · sign by \(GameTimeText.stamp(first.acceptUntil))")]
    }

    /// Signed work that falls due before `time`, unpaid if it isn't there.
    static func signed(_ state: GameState, before time: GameTime, catalog: GameCatalog, landing: Bool) -> [PlateTerms.Row] {
        signed(lapsing(state, before: time), catalog: catalog, landing: landing)
    }

    static func signed(_ due: [Consignment], catalog: GameCatalog, landing: Bool) -> [PlateTerms.Row] {
        guard let first = due.first else { return [] }
        let jobs = due.count == 1 ? "1 signed job" : "\(due.count) signed jobs"
        return [.init("Signed", jobs + (landing ? " due before you land" : " fall due while you wait"), key: "signed",
                      detail: "\(first.offer.lane.name) for \(catalog.portName(first.destination)) · due \(GameTimeText.stamp(first.dueAt)). Late work isn’t paid.",
                      tone: .warning)]
    }
}

/// A booking is signed with the accompanying freight. The preview and
/// receipt both show the same person and the fare included in that price.
struct CabinNote: View {
    let guest: CabinBooking
    var arrived = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CabinPortrait(guest: guest, side: 62)
            VStack(alignment: .leading, spacing: 4) {
                Text(guest.name).font(.headline).foregroundStyle(PortPalette.keyLight)
                Text(guest.role + "  ·  " + guest.fare.credits + " fare included")
                    .font(.caption.weight(.semibold)).foregroundStyle(PortPalette.secondaryInk)
                Text(arrived ? guest.arrival : guest.request)
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

struct CabinPortrait: View {
    let guest: CabinBooking
    let side: CGFloat

    var body: some View {
        Group {
            if let profile = guest.profile {
                Image(profile.art.rawValue)
                    .resizable().interpolation(.high).frame(width: side, height: side)
            } else {
                Image(systemName: "person.crop.square")
                    .resizable().scaledToFit().frame(width: side, height: side)
            }
        }
        .clipShape(ClippedPlate(cut: 5))
        .overlay(ClippedPlate(cut: 5).stroke(PortPalette.seam))
        .accessibilityHidden(true)
    }
}

/// A local, opt-in snapshot. Only the explicit Flight button edits the plan.
struct BuyerComparison: View {
    let dock: Dock
    let offer: FreightOffer
    let reveal: () -> Void
    @State private var searching = false
    @State private var proposal: TwoBuyerPlan?
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let proposal {
                BuyerTerms(plan: proposal, catalog: dock.catalog)
                Button("Plan both in Flight") {
                    if let issue = Self.adopt(proposal, dock: dock) {
                        self.proposal = nil
                        notice = issue
                    }
                }
                .buttonStyle(StationKeyStyle(primary: true))
                .accessibilityIdentifier("job.pair.adopt")
                .consoleHelp("Save both drops and their planned purchases for editing in Flight. Nothing is bought or signed.")
                Button("Keep browsing") { self.proposal = nil }
                    .buttonStyle(.console).frame(minHeight: 30)
                    .consoleHelp("Close the comparison without changing your plan.")
            } else {
                Button {
                    notice = nil
                    searching = true
                } label: {
                    Label(searching ? "Checking routes…" : "Find a second buyer", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
                .buttonStyle(StationKeyStyle(height: 38)).disabled(searching)
                .accessibilityIdentifier("job.pair.find")
                .consoleHelp("Compare this job alone with two deliveries from this port. Check both stop orders before buying.")
                if let notice { Text(notice).foregroundStyle(PortPalette.secondaryInk) }
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .onChange(of: proposal != nil) { _, ready in
            if ready { reveal() }
        }
        .onChange(of: dock.ship) {
            searching = false
            proposal = nil
            notice = nil
        }
        .task(id: searching) {
            guard searching else { return }
            let state = dock.state, catalog = dock.catalog, planner = dock.store.transferPlanner
            let search = Task.detached(priority: .userInitiated) { [offer] in
                state.twoBuyerPlan(for: offer, catalog: catalog, planner: planner)
            }
            let result = await withTaskCancellationHandler {
                await search.value
            } onCancel: {
                search.cancel()
            }
            guard !Task.isCancelled else { return }
            searching = false
            proposal = result
            if result == nil { notice = "No match in the routes checked with one burn setting. Try another job or mix burns in Flight." }
        }
    }

    static func adopt(_ plan: TwoBuyerPlan, dock: Dock) -> String? {
        dock.store.synchronizeClock()
        guard dock.state.canAdopt(plan, catalog: dock.catalog, planner: dock.store.transferPlanner) else {
            return "The ship, plan or quote changed. Check the buyers again."
        }
        let draft = VoyageDraft(ship: plan.ship, itinerary: plan.itinerary, revision: 0)
        if case .rejected(let issue) = dock.store.saveVoyage(draft) { return issue.message }
        dock.plan(PlannerIntent())
        return nil
    }
}

struct BuyerTerms: View {
    let plan: TwoBuyerPlan
    let catalog: GameCatalog

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionLabel("Two buyers", detail: "Hold \(plan.load)/\(plan.capacity)")
            ResourceGauge(value: plan.load, capacity: plan.capacity, color: PortPalette.instrumentBlue)
            ForEach(Array(plan.drops.enumerated()), id: \.offset) { index, drop in
                HStack(spacing: 9) {
                    CommodityIcon(id: drop.offer.commodity, size: 30)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(index + 1) · \(catalog.portName(drop.offer.destination))").bold()
                            Spacer(minLength: 0)
                            Text(drop.payment.credits)
                                .font(.system(.callout, design: .monospaced, weight: .bold))
                                .foregroundStyle(PortPalette.good)
                                .multilineTextAlignment(.trailing)
                        }
                        Text("\(drop.offer.quantity) × \(catalog.good(drop.offer.commodity)) · \(GameTimeText.interval(drop.margin)) to spare")
                            .foregroundStyle(PortPalette.secondaryInk)
                    }
                }.accessibilityElement(children: .combine)
            }
            if let pickup = plan.itinerary.stops.first {
                let goods = pickup.purchases.map { "\($0.quantity) × \(catalog.good($0.item))" }
                Text(goods.isEmpty ? "All cargo aboard" : "To buy · " + goods.joined(separator: ", "))
                    .foregroundStyle(PortPalette.brass)
            }
            DockRule()
            let pair = plan.combined, alone = plan.single
            if let first = plan.itinerary.stops.first {
                comparison("Both stops", cost: pair, burn: first.burn)
            }
            comparison("\(catalog.portName(plan.selected.destination)) alone", cost: alone, burn: plan.directBurn)
            DockRule()
            let delta = pair.seconds - alone.seconds
            let gain = Int(clamping: Int128(pair.net) - Int128(alone.net))
            AccountLine("Change in net", gain.netText, color: gain > 0 && pair.net > 0 ? PortPalette.good : PortPalette.warning)
            AccountLine("Change in costs", (pair.expense - alone.expense).netText)
                .consoleHelp("Costs include delivered cargo at its purchase price, fuel burned and fees. Both plans leave now and keep spare cargo.")
            AccountLine("Travel time", delta == 0 ? "Unchanged" : "\(GameTimeText.interval(abs(delta))) \(delta < 0 ? "faster" : "longer")")
            Text("Both leave now. Planning buys and signs nothing. Once you depart, the second load stays reserved until its stop.")
                .foregroundStyle(PortPalette.secondaryInk)
        }
        .padding(12)
        .background(PortPalette.instrument)
        .overlay(alignment: .leading) { Rectangle().fill(PortPalette.instrumentBlue).frame(width: 2) }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("job.pair.terms")
    }

    private func comparison(_ title: String, cost: TwoBuyerPlan.Cost, burn: BurnProfile) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            AccountLine("\(title) · \(burn.rawValue.capitalized)", "\(cost.net.netText) net", color: cost.net.netColor)
            Text("\(cost.ratePerDay.rateText) · \(cost.fuel.credits) fuel")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(PortPalette.secondaryInk)
        }
    }
}
