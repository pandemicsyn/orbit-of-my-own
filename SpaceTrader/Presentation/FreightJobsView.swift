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

    var body: some View {
        let desk = dock.desk
        let featured = dock.featuredOrder?.id
        let jobs = desk.jobs.sorted { a, b in
            if (a.offer.commission != nil) != (b.offer.commission != nil) { return a.offer.commission != nil }
            if (a.offer.eventID != nil) != (b.offer.eventID != nil) { return a.offer.eventID != nil }
            return a.id == featured && b.id != featured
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
                        NextLoads(dock: dock, advice: desk.advice, afterSale: false)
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
                WorkPane {
                    if let job = current {
                        VStack(alignment: .leading, spacing: 0) {
                            terms(job)
                            if dock.layout.extended && dock.guidedJob != job.id {
                                DockRule()
                                FuelPump(dock: dock)
                            }
                        }
                    } else {
                        NextLoads(dock: dock, advice: desk.advice, afterSale: false)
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

    private func terms(_ job: JobPreview) -> some View {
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
    @State private var confirming = false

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
                Button(route.waitUntil == nil ? "Sponsored flight to \(port)" : "Wait and fly to \(port)") { confirming = true }
                    .buttonStyle(StationKeyStyle(primary: true, height: 46))
            }
        }

        .confirmationDialog("Accept sponsored delivery?", isPresented: $confirming, titleVisibility: .visible) {
            Button(route.waitUntil == nil ? "Depart for \(port)" : "Wait and depart for \(port)") {
                dock.send(.sponsoredDeparture(destination: route.destination, waitUntil: route.waitUntil, ship: dock.ship.id))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("We’ll use your tank fuel first. The sealed crate leaves the hold at \(port) on \(GameTimeText.stamp(route.arrival)).")
        }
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
