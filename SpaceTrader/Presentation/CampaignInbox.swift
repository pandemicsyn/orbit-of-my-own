import GameContent
import GameCore
import SwiftUI

extension GameState {
    /// A delivery can settle one letter and open the next in the same
    /// thread. Keep one link per conversation, including older job receipts.
    func correspondence(for receipt: VoyageReceipt) -> [CampaignRun] {
        let connected = receipt.manifest.contract.flatMap { campaign(for: $0) }
        let arrival = receipt.journey.arrivesAt
        return correspondence.filter { run in
            run.id == connected?.id || run.visits.contains { $0.openedAt == arrival || $0.decision?.at == arrival }
        }
    }

    /// Show only published letters. Sort urgent work ahead of the archive.
    var correspondence: [CampaignRun] {
        campaigns.filter { !$0.visits.isEmpty }.sorted { lhs, rhs in
            if let first = lhs.active, let second = rhs.active, first.deadline != second.deadline {
                return first.deadline < second.deadline
            }
            if (lhs.active != nil) != (rhs.active != nil) { return lhs.active != nil }
            let left = lhs.visits.last?.decision?.at ?? lhs.eligibleAt
            let right = rhs.visits.last?.decision?.at ?? rhs.eligibleAt
            return left == right ? lhs.id < rhs.id : left > right
        }
    }
}

extension IndustryChange {
    var description: String {
        let owner = owner.map { " · " + $0 } ?? ""
        return status.label + " · \(status.percent)%" + owner
    }

    func summary(in catalog: GameCatalog) -> String {
        (catalog.industries.first { $0.id == site }?.name ?? site) + " · " + description
    }
}

/// Keep a direct trail to the dispatch even when the old work has gone
/// from the board and there is no current letter to answer.
struct IndustryLink: View {
    let dock: Dock
    let notice: IndustryNotice
    let label: String
    @Environment(\.openWire) private var openWire

    var body: some View {
        if let run = dock.state.campaigns.first(where: { $0.source == notice.source }) {
            Button { openWire.campaign(run, dock: dock) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "building.2.fill")
                    Text(label).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold())
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(notice.change.status == .closed ? PortPalette.warning : PortPalette.instrumentBlue)
                .frame(minHeight: 40).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}

/// A pilot can sign from the board or the planner without visiting the inbox.
struct CampaignTerms: View {
    let offer: FreightOffer
    let state: GameState
    let catalog: GameCatalog

    var body: some View {
        if let run = state.campaign(for: offer), let visit = run.active,
           let arc = catalog.campaign(run.source), let step = arc.step(visit.id),
           let index = visit.offers.firstIndex(of: offer) {
            let job = step.jobs[index]
            VStack(alignment: .leading, spacing: 4) {
                Label(arc.title + "  /  " + (arc.contact(job.sender)?.name ?? job.sender),
                      systemImage: "envelope.fill").font(.callout.bold()).foregroundStyle(PortPalette.brass)
                if let rival = visit.offers.first(where: { $0.id != offer.id }) {
                    Text("Delivery closes the competing bid for “" + rival.lane.name + "”.")
                }
                if let change = job.delivered.industry {
                    Text("On delivery  ·  " + change.summary(in: catalog))
                }
            }.font(.callout).foregroundStyle(PortPalette.instrumentBlue).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct CampaignLink: View {
    let run: CampaignRun
    let catalog: GameCatalog
    let visit: () -> Void

    var body: some View {
        if let arc = catalog.campaign(run.source), let letter = run.visits.last, let step = arc.step(letter.id) {
            Button(action: visit) {
                HStack(spacing: 11) {
                    Image(systemName: run.active == nil ? "envelope.open.fill" : "envelope.badge.fill")
                        .font(.headline).foregroundStyle(run.active == nil ? PortPalette.secondaryInk : PortPalette.brass)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(arc.title).font(.callout.bold())
                        if let decision = letter.decision {
                            Text(decision.caption + "  ·  " + GameTimeText.day(decision.at))
                        } else {
                            Text((arc.contact(step.sender)?.name ?? step.sender) + "  ·  Due " + GameTimeText.day(letter.deadline))
                        }
                    }.font(.caption).multilineTextAlignment(.leading).lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                }.padding(.vertical, 9).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("wire.letter." + run.id)
        }
    }
}

private extension CampaignRun.Decision {
    var caption: String {
        switch reason {
        case .delivered: "Delivered"
        case .declined: "Declined"
        case .missed: "Deadline passed"
        }
    }
}

/// Reviewing a pack discloses the extent of its permissions without requiring
/// the captain to read future correspondence or endings.
struct CampaignReview: View {
    let arc: Campaign
    let catalog: GameCatalog
    let showTitle: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showTitle {
                Label(arc.title, systemImage: "envelope.fill").font(.headline).foregroundStyle(PortPalette.brass)
            }
            Text("Opens after " + introduction + ". Find letters in System Wire → Inbox.")
                .font(.callout)
            if let first = arc.steps.first, let sender = arc.contact(first.sender) {
                Text("\(sender.name)  /  \(sender.role)").font(.callout.bold())
                Text(first.message).font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            if !arc.affectedSites.isEmpty {
                Label("Permanent changes to industry", systemImage: "building.2.fill")
                    .font(.callout.bold()).foregroundStyle(PortPalette.warning)
                Text("A sale or closure can interrupt routes while you’re away. Disabling the pack keeps past changes and active deadlines.")
                    .font(.callout)
                ForEach(catalog.industries.filter { arc.affectedSites.contains($0.id) }) { site in
                    Text(catalog.portName(site.station) + "  ·  " + site.name)
                        .font(.callout.bold()).foregroundStyle(PortPalette.instrumentBlue)
                }
            }
            DisclosureGroup("Read all jobs and outcomes (spoilers)") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(arc.steps) { step in
                        DockRule()
                        Text("\(arc.contact(step.sender)?.name ?? step.sender)  ·  \(step.days)d window").bold()
                        Text(step.message)
                        if let change = step.industry { Text(change.summary(in: catalog)).foregroundStyle(PortPalette.brass) }
                        ForEach(step.jobs) { job in
                            let route = catalog.portName(.init(rawValue: job.origin)) + " → " + catalog.portName(.init(rawValue: job.destination))
                            Text("\(job.name)  ·  \(route)").bold()
                            Text("\(job.quantity) × \(catalog.good(.init(rawValue: job.commodity)))  ·  \(job.payment.credits) + up to \((job.bonus ?? 0).credits)")
                            result("Delivered", job.delivered)
                        }
                        result("Declined", step.declined)
                        result("Expired", step.missed)
                    }
                }.font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }.tint(PortPalette.brass)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var introduction: String {
        var terms = ["the Wire opens"]
        if let count = arc.when?.deliveries {
            terms = [count == 1 ? "your first freight delivery" : "\(count) deliveries"]
        }
        if let origin = arc.when?.origin { terms.append(origin.title + " captains") }
        if let lane = arc.when?.deliveredLane {
            terms.append(catalog.freightLanes.first { $0.id.rawValue == lane }?.name ?? lane)
        }
        if let award = arc.when?.award {
            let name = catalog.supplyPrograms.first { $0.id == award.program }?.title ?? award.program
            terms.append(name + " " + award.reason.rawValue)
        }
        if arc.when?.ending != nil { terms.append("a specific ending in a previous story") }
        if let days = arc.steps.first?.delayDays, days > 0 { terms.append("\(days)d later") }
        return terms.joined(separator: " · ")
    }

    @ViewBuilder private func result(_ title: String, _ outcome: Campaign.Outcome) -> some View {
        Text(title + "  /  " + outcome.message).foregroundStyle(PortPalette.secondaryInk)
        if let change = outcome.industry { Text(change.summary(in: catalog)).foregroundStyle(PortPalette.brass) }
    }
}

struct CampaignInbox: View {
    let store: GameStore
    let request: WireRequest
    @Binding var selected: String?
    let wide: Bool
    let close: () -> Void

    var body: some View {
        let records = store.state.correspondence
        let current = records.first(where: { $0.id == selected }) ?? records.first
        HStack(spacing: 0) {
            if wide, records.count > 1 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        InstrumentLabel("Dispatches", tone: PortPalette.brass).padding(16)
                        ForEach(records) { run in
                            DockRule()
                            CampaignLink(run: run, catalog: store.catalog) { selected = run.id }
                                .padding(.horizontal, 16)
                                .background(current?.id == run.id ? PortPalette.selected : .clear)
                                .accessibilityAddTraits(current?.id == run.id ? .isSelected : [])
                        }
                    }
                }.frame(width: 235).background(PortPalette.instrument)
                Rectangle().fill(PortPalette.seam).frame(width: 1)
            }
            if let current, let arc = store.catalog.campaign(current.source) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if !wide, records.count > 1 {
                            Menu {
                                ForEach(records) { run in
                                    Button(store.catalog.campaign(run.source)?.title ?? run.id) { selected = run.id }
                                }
                            } label: {
                                Label("All dispatches (\(records.count))", systemImage: "tray.full")
                            }.buttonStyle(StationKeyStyle())
                        }
                        CampaignThread(store: store, request: request, run: current, arc: arc, close: close)
                    }.padding(wide ? 22 : 14).frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity)
                }.id(current.id)
            }
        }
    }
}

struct CampaignThread: View {
    let store: GameStore
    let request: WireRequest
    let run: CampaignRun
    let arc: Campaign
    let close: () -> Void
    private var catalog: GameCatalog { store.catalog }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            heading
            if let visit = run.visits.last, let step = arc.step(visit.id) {
                letter(visit, step: step)
            }
            // Only mention sites that have already entered this correspondence.
            ForEach(catalog.industries) { site in
                if let market = store.state.markets[site.station], let current = market.industry,
                   market.industryNotices.contains(where: { $0.source == run.source }) {
                    DockRule()
                    industry(site, current: current)
                }
            }
            if run.visits.count > 1 {
                DockRule()
                InstrumentLabel("Previous dispatches", tone: PortPalette.brass)
                ForEach(run.visits.dropLast().reversed()) { visit in
                    if let step = arc.step(visit.id) {
                        DisclosureGroup {
                            letter(visit, step: step).padding(.vertical, 12)
                        } label: {
                            Text("\(arc.contact(step.sender)?.name ?? step.sender)  ·  \(GameTimeText.day(visit.openedAt))  ·  \(visit.decision?.caption ?? "")")
                                .font(.callout.bold()).foregroundStyle(PortPalette.ink)
                        }
                    }
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var heading: some View {
        let open = run.ending(in: catalog) == nil
        let art: WorldEventKind = arc.affectedSites.contains("arcadia.works") ? .foundry : .yard
        return VStack(alignment: .leading, spacing: 7) {
            InstrumentLabel("Captain’s mail  /  " + (open ? "\(run.visits.count) received" : "Filed"),
                            tone: PortPalette.brass)
            Text(arc.title).font(.title.bold().width(.condensed)).accessibilityAddTraits(.isHeader)
        }
        .padding(16).frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
        .background {
            GeometryReader { geometry in
                catalog.wireImage(art, source: run.source).resizable().interpolation(.none).scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    .overlay(LinearGradient(stops: [
                        .init(color: PortPalette.instrument, location: 0),
                        .init(color: PortPalette.instrument.opacity(0.92), location: 0.32),
                        .init(color: PortPalette.deepSteel.opacity(geometry.size.width < 510 ? 0.62 : 0.05), location: 0.92)
                    ], startPoint: .leading, endPoint: .trailing))
                    .accessibilityHidden(true)
            }
        }.clipShape(ClippedPlate()).overlay { ClippedPlate().stroke(PortPalette.seam) }
    }

    @ViewBuilder private func letter(_ visit: CampaignRun.Visit, step: Campaign.Step) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let from = arc.contact(step.sender) {
                HStack(spacing: 10) {
                    Image(systemName: "envelope.open.fill").foregroundStyle(PortPalette.brass)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(from.name).font(.headline)
                        Text(from.role).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Spacer(minLength: 4)
                    Text(GameTimeText.day(visit.openedAt)).font(.caption.monospaced()).foregroundStyle(PortPalette.secondaryInk)
                }
            }
            Text(step.message).font(.body).lineSpacing(3).textSelection(.enabled)
            if let change = step.industry {
                Label(change.summary(in: catalog), systemImage: "building.2.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(PortPalette.instrumentBlue)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(PortPalette.instrument, in: ClippedPlate())
            .overlay { ClippedPlate().stroke(PortPalette.seam) }
        if let decision = visit.decision, let outcome = decision.outcome(in: step) {
            let sender = step.jobs.first { $0.id == decision.job }?.sender ?? step.sender
            if let receipt = decision.receipt, let offer = visit.offers.first(where: { $0.id == receipt.id }) {
                WireOrder(store: store, request: request, order: offer, delivered: receipt, close: close)
            }
            Label(decision.caption + "  ·  " + GameTimeText.stamp(decision.at),
                  systemImage: decision.reason == .delivered ? "checkmark.seal.fill" : "clock")
                .font(.callout.bold()).foregroundStyle(decision.reason == .delivered ? PortPalette.good : PortPalette.brass)
            Text((arc.contact(sender)?.name ?? sender) + "  /  " + outcome.message)
                .font(.body).lineSpacing(3).textSelection(.enabled)
            if let change = outcome.industry {
                Text(change.summary(in: catalog)).font(.callout.bold()).foregroundStyle(PortPalette.instrumentBlue)
            }
        } else {
            CampaignChoices(store: store, request: request, run: run, arc: arc, visit: visit, step: step, close: close)
                .id(visit.id)
        }
    }

    private func industry(_ site: IndustrySite, current: IndustryNotice) -> some View {
        let change = current.change
        let state = store.state
        let flow = state.production(at: site.station, catalog: catalog)
        return VStack(alignment: .leading, spacing: 10) {
            InstrumentLabel("Industry now  /  " + GameTimeText.day(current.at), tone: PortPalette.brass)
            HStack(spacing: 12) {
                WorldBadge(port: site.station, catalog: catalog, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(site.name + "  ·  " + catalog.portName(site.station)).font(.headline)
                    Text(change.description).font(.callout.bold())
                        .foregroundStyle(change.status == .closed ? PortPalette.warning : PortPalette.instrumentBlue)
                }
            }
            if change.status == .closed {
                let lane = site.replacement
                Text("Regular orders for \(catalog.good(site.input)) and exports of \(catalog.good(site.output)) have stopped. Look for relief loads of \(catalog.good(lane.commodity)) from \(catalog.portName(lane.origin)).")
                    .font(.callout)
            } else if let flow {
                HStack(spacing: 9) {
                    rate(site.input, flow.inputMilli)
                    Image(systemName: "arrow.right").foregroundStyle(PortPalette.brass)
                    rate(site.output, flow.outputMilli)
                }
                if flow.status != .running {
                    Text(flow.status == .needsInput ? "Waiting for \(catalog.good(site.input))" : "Output warehouse full")
                        .font(.callout).foregroundStyle(PortPalette.warning)
                }
            }
            if current.source != run.source, let later = catalog.campaign(current.source) {
                Text("Latest change from " + later.title).font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
        }
    }

    private func rate(_ item: CommodityID, _ milli: Int) -> some View {
        let value = (Double(milli) / 1_000).formatted(.number.precision(.fractionLength(0...3)))
        return HStack(spacing: 5) {
            CommodityIcon(id: item, size: 29)
            Text(catalog.good(item) + " · " + value + "/day").font(.callout.monospacedDigit())
        }
    }
}

private struct CampaignChoices: View {
    let store: GameStore
    let request: WireRequest
    let run: CampaignRun
    let arc: Campaign
    let visit: CampaignRun.Visit
    let step: Campaign.Step
    let close: () -> Void
    @State private var confirming = false
    @State private var problem: String?

    private func bid(_ index: Int) -> some View {
        let job = step.jobs[index]
        return VStack(alignment: .leading, spacing: 8) {
            if let sender = arc.contact(job.sender), job.sender != step.sender || visit.offers.count > 1 {
                Text(sender.name + "  /  " + sender.role).font(.callout.weight(.semibold))
            }
            WireOrder(store: store, request: request, order: visit.offers[index], delivered: nil, close: close)
            if let change = job.delivered.industry {
                Text("On delivery  ·  " + change.summary(in: store.catalog))
                    .font(.callout).foregroundStyle(PortPalette.instrumentBlue)
            }
        }
    }

    var body: some View {
        let remaining = visit.deadline.elapsedSeconds - store.state.currentTime.elapsedSeconds
        let canPass = !store.state.isTravelling && store.state.orders.active == nil
        VStack(alignment: .leading, spacing: 12) {
            Label("Due \(GameTimeText.stamp(visit.deadline))  ·  \(GameTimeText.interval(remaining)) left",
                  systemImage: "clock").font(.callout.monospacedDigit().bold()).foregroundStyle(PortPalette.brass)
            if visit.offers.count > 1 {
                Text("Competing bids · Deliver one to close both.").font(.callout.bold())
            }
            if visit.offers.count == 2 {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        bid(0).frame(minWidth: 320, idealWidth: 320, maxWidth: .infinity)
                        bid(1).frame(minWidth: 320, idealWidth: 320, maxWidth: .infinity)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        bid(0)
                        bid(1)
                    }
                }
            } else {
                bid(0)
            }
            if let change = step.missed.industry {
                Text("If the deadline passes  ·  " + change.summary(in: store.catalog))
                    .font(.callout).foregroundStyle(PortPalette.warning)
            }
            if canPass {
                Button(visit.offers.count > 1 ? "Decline both bids…" : "Decline job…") { confirming = true }
                    .buttonStyle(StationKeyStyle()).accessibilityIdentifier("wire.campaign.decline")
            } else {
                Text("You can decline at a free berth.").font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            if let problem { Text(problem).foregroundStyle(PortPalette.warning).font(.callout) }
        }
        .confirmationDialog("Decline this dispatch?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Decline", role: .destructive) {
                if case .rejected(let reason) = store.send(.declineCampaign(run.id, step: visit.id)) {
                    problem = reason.message
                }
            }
        } message: {
            Text("This closes all bids in the dispatch immediately." +
                 (step.declined.industry.map { " " + $0.summary(in: store.catalog) } ?? ""))
        }
    }
}
