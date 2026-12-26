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
            }.buttonStyle(.console)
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

/// One conversation in the dispatch list: who wrote, what it is, and the
/// date that matters now, either the deadline or the answer.
struct CampaignLink: View {
    let run: CampaignRun
    let catalog: GameCatalog
    var now: GameTime? = nil
    let visit: () -> Void

    var body: some View {
        if let arc = catalog.campaign(run.source), let letter = run.visits.last, let step = arc.step(letter.id) {
            let sender = LogCast.person(step.sender, in: arc, source: run.source, catalog: catalog)
            Button(action: visit) {
                HStack(spacing: 10) {
                    face(sender)
                    lines(arc.title, sender: sender, letter: letter)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                }.padding(.vertical, 9).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .accessibilityLabel(label(arc.title, sender: sender, letter: letter))
            .help(letter.decision == nil ? "Awaiting your reply · " + due(letter) : "Filed · " + arc.title)
            .accessibilityIdentifier("wire.letter." + run.id)
        }
    }

    private func face(_ sender: LogPerson) -> some View {
        LogFace(person: sender, side: 38)
            .overlay(alignment: .topTrailing) {
                if run.active != nil {
                    Circle().fill(PortPalette.keyLight).frame(width: 9, height: 9)
                        .overlay { Circle().stroke(PortPalette.deepSteel, lineWidth: 1) }
                        .offset(x: 3, y: -3)
                }
            }
    }

    private func lines(_ title: String, sender: LogPerson, letter: CampaignRun.Visit) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout.bold())
            Text(sender.signature).foregroundStyle(PortPalette.instrumentBlue)
            Text(status(letter)).foregroundStyle(tone(letter))
        }.font(.caption).multilineTextAlignment(.leading).lineLimit(2)
    }

    private func status(_ letter: CampaignRun.Visit) -> String {
        guard let decision = letter.decision else { return due(letter) }
        return decision.caption + "  ·  " + GameTimeText.day(decision.at)
    }

    private func tone(_ letter: CampaignRun.Visit) -> Color {
        guard let decision = letter.decision else { return PortPalette.brass }
        return decision.reason == .delivered ? PortPalette.good : PortPalette.secondaryInk
    }

    private func label(_ title: String, sender: LogPerson, letter: CampaignRun.Visit) -> String {
        let answer = letter.decision.map { ", " + $0.caption } ?? ", awaiting your reply"
        return title + ", from " + sender.name + answer
    }

    private func due(_ letter: CampaignRun.Visit) -> String {
        var text = "Due " + GameTimeText.day(letter.deadline)
        if let now {
            let left = letter.deadline.elapsedSeconds - now.elapsedSeconds
            text = left > 0 ? text + " · " + GameTimeText.interval(left) + " left" : "Deadline passed · filing"
        }
        if letter.offers.count > 1 { text += " · \(letter.offers.count) bids" }
        return text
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
        if let trips = arc.when?.paidTrips { terms.append(trips == 1 ? "your first paid trip" : "\(trips) paid trips") }
        if let hull = arc.when?.collected {
            terms.append((catalog.hulls[.init(rawValue: hull)]?.displayName ?? hull) + " in your collection")
        }
        if let work = arc.when?.commission {
            let sender = catalog.registry?.commission(.init(rawValue: work.id))?.sender ?? work.id
            if let count = work.deliveries {
                terms.append(count == 1 ? "a delivery for \(sender)" : "\(count) deliveries for \(sender)")
            } else {
                terms.append("\(sender) offering you work")
            }
        }
        if let life = arc.when?.personal {
            let title = catalog.personalCampaign(life.story)?.title ?? "your personal story"
            terms.append("a specific outcome of \(title)")
        }
        if catalog.isPrivatelyGated(arc) { terms.append("checked privately on this Mac") }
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
                            CampaignLink(run: run, catalog: store.catalog, now: store.state.currentTime) { selected = run.id }
                                .padding(.horizontal, 16)
                                .background(current?.id == run.id ? PortPalette.selected : .clear)
                                .accessibilityAddTraits(current?.id == run.id ? .isSelected : [])
                        }
                    }
                }.frame(width: 268).background(PortPalette.instrument)
                Rectangle().fill(PortPalette.seam).frame(width: 1)
            }
            if let current, let arc = store.catalog.campaign(current.source) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if !wide, records.count > 1 {
                            ConsoleMenu("All dispatches (\(records.count))", value: arc.title, icon: "tray.full", showsTitle: true) {
                                ForEach(records) { run in
                                    Button(store.catalog.campaign(run.source)?.title ?? run.id) { selected = run.id }
                                }
                            }
                            .frame(maxWidth: 360)
                            .accessibilityIdentifier("wire.inbox.dispatches")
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
            if arc.contact(step.sender) != nil {
                let from = LogCast.person(step.sender, in: arc, source: run.source, catalog: catalog)
                HStack(spacing: 12) {
                    LogFace(person: from, side: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(from.name).font(.headline)
                        Text(from.role).font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        if let pack = from.pack {
                            Text("Story pack · " + pack).font(.caption.bold()).foregroundStyle(PortPalette.instrumentBlue)
                        }
                    }
                    Spacer(minLength: 4)
                    Text(LogDate.text(visit.openedAt, now: store.state.currentTime))
                        .font(.caption.monospaced()).foregroundStyle(PortPalette.secondaryInk)
                }
                .accessibilityElement(children: .combine)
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
            Text(LogCast.person(sender, in: arc, source: run.source, catalog: catalog).name + "  /  " + outcome.message)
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
        let flow = state.production(for: site, catalog: catalog)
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
    @State private var declining: CampaignDeclineRequest?
    @State private var problem: String?

    private func bid(_ index: Int) -> some View {
        let job = step.jobs[index]
        let competing = visit.offers.count > 1
        return VStack(alignment: .leading, spacing: 8) {
            if competing || job.sender != step.sender {
                let sender = LogCast.person(job.sender, in: arc, source: run.source, catalog: store.catalog)
                HStack(spacing: 9) {
                    LogFace(person: sender, side: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        if competing {
                            InstrumentLabel("Bid \(index + 1) of \(visit.offers.count)", tone: PortPalette.brass)
                        }
                        Text(sender.name + "  /  " + sender.role).font(.callout.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            WireOrder(store: store, request: request, order: visit.offers[index], delivered: nil, close: close)
            if let change = job.delivered.industry {
                Text("On delivery  ·  " + change.summary(in: store.catalog))
                    .font(.callout).foregroundStyle(PortPalette.instrumentBlue)
            }
        }
        // Contain, so the order's own keys (review, plot pickup) stay reachable.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("wire.campaign.bid.\(index)")
    }

    var body: some View {
        let remaining = visit.deadline.elapsedSeconds - store.state.currentTime.elapsedSeconds
        let canPass = !store.state.isTravelling && store.state.orders.active == nil
        VStack(alignment: .leading, spacing: 12) {
            Label("Due \(GameTimeText.stamp(visit.deadline))  ·  \(GameTimeText.interval(remaining)) left",
                  systemImage: "clock").font(.callout.monospacedDigit().bold())
                .foregroundStyle(remaining < 7 * 86_400 ? PortPalette.keyLight : PortPalette.brass)
                .accessibilityIdentifier("wire.campaign.due")
            if visit.offers.count > 1 {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Competing bids · Deliver one to close both.").font(.callout.bold())
                    Text("The bid you don’t carry leaves the board once the other is delivered.")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PortPalette.brass.opacity(0.08), in: ClippedPlate(cut: 5))
                .overlay { ClippedPlate(cut: 5).stroke(PortPalette.brass.opacity(0.55)) }
                .accessibilityIdentifier("wire.campaign.stakes")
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
                Button(visit.offers.count > 1 ? "Decline both bids…" : "Decline job…") {
                    problem = nil
                    declining = CampaignDeclineRequest(run: run.id, step: visit.id)
                }
                .buttonStyle(StationKeyStyle()).accessibilityIdentifier("wire.campaign.decline")
                .consoleHelp("Review what declining closes before you answer")
            } else {
                Text("You can decline at a free berth.").font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
            if let problem { Text(problem).foregroundStyle(PortPalette.warning).font(.callout) }
        }
        .gameDialog(item: $declining) { ask in
            CampaignDecline.dialog(store: store, ask: ask) { problem = $0 }
        }
    }
}

/// The exact letter the captain asked to decline. Answering checks it is
/// still the open one, so a late key never closes a newer dispatch.
struct CampaignDeclineRequest: Equatable {
    let run: String
    let step: String
}

/// Declining a dispatch: the letter, every bid it closes and the change it
/// sets off. The outcome's own words stay sealed until the captain answers.
@MainActor
enum CampaignDecline {
    static let department = "Captain’s mail · Inbox"

    static func dialog(store: GameStore, ask: CampaignDeclineRequest,
                       report: @escaping @MainActor (String?) -> Void) -> GameDialog {
        let catalog = store.catalog
        guard let run = store.state.correspondence.first(where: { $0.id == ask.run }),
              let arc = catalog.campaign(run.source),
              let visit = run.visits.first(where: { $0.id == ask.step }), visit.decision == nil,
              let step = arc.step(visit.id) else {
            return .notice("This dispatch is no longer open", department: department,
                           message: "Nothing was declined.", refusal: true, id: "wire.campaign.decline.stale")
        }
        let both = visit.offers.count > 1
        let sender = arc.contact(step.sender)
        let left = visit.deadline.elapsedSeconds - store.state.currentTime.elapsedSeconds
        var terms = visit.offers.indices.map { index in
            let offer = visit.offers[index]
            let route = catalog.portName(offer.origin) + " → " + catalog.portName(offer.destination)
            return WireTerm(label: both ? "Bid \(index + 1)" : "Job",
                            value: "\(offer.lane.name) · \(offer.quantity) × \(catalog.good(offer.commodity)) · \(route)")
        }
        terms.append(WireTerm(label: "Due", value: "\(GameTimeText.stamp(visit.deadline)) · \(GameTimeText.interval(left)) left"))
        if let change = step.declined.industry {
            terms.append(WireTerm(label: "On decline", value: change.summary(in: catalog), tone: PortPalette.warning,
                                  identifier: "wire.campaign.decline.consequence"))
        }
        let art: WorldEventKind = arc.affectedSites.contains("arcadia.works") ? .foundry : .yard
        let dateline = [arc.title, sender.map { $0.name + " / " + $0.role }].compactMap { $0 }.joined(separator: "  ·  ")
        let face = sender != nil && LogCast.trusted(run.source, in: catalog)
            ? LogCast.person(step.sender, in: arc, source: run.source, catalog: catalog) : nil
        return GameDialog("Decline this dispatch?", department: department,
                          reading: "Due " + GameTimeText.day(visit.deadline),
                          message: both ? "This closes both bids in the dispatch immediately. Neither job stays on the board."
                              : "This closes the job in the dispatch immediately. It leaves the board.",
                          width: 620, identifier: "wire.campaign.decline.plate",
                          actions: [
                              GameDialogAction(both ? "Decline both bids" : "Decline job", id: "wire.campaign.decline.confirm",
                                               role: .destructive,
                                               help: "Answer \(sender?.name ?? "the sender") now. This can’t be taken back.") {
                                  report(answer(store: store, ask: ask))
                              },
                          ],
                          cancel: GameDialogCancel("Keep the dispatch", id: "wire.campaign.decline.keep"))
            .hero { WirePlateArt(image: catalog.wireImage(art, source: run.source), caption: dateline) }
            .emblem {
                // The game's own correspondents keep their portrait here, as in
                // the letter and its bids. Guests and missing art keep the seal.
                if let face, ContactArt.available(face.portrait) != nil {
                    LogFace(person: face, side: 64)
                } else {
                    WireSeal(mark: sender.map { .initials($0.name) } ?? .symbol("envelope.fill"))
                }
            }
            .details { WireTerms(terms: terms) }
    }

    /// Decline only the letter the captain saw, and only at a free berth.
    /// Returns why nothing changed, or nil once it is declined.
    static func answer(store: GameStore, ask: CampaignDeclineRequest) -> String? {
        let state = store.state
        guard let live = state.correspondence.first(where: { $0.id == ask.run }), live.active?.id == ask.step else {
            return "This dispatch is no longer open. Nothing was declined."
        }
        guard !state.isTravelling, state.orders.active == nil else {
            return "You can decline at a free berth. Nothing was declined."
        }
        if case .rejected(let reason) = store.send(.declineCampaign(ask.run, step: ask.step)) {
            return reason.message
        }
        return nil
    }
}
