import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// A short state label shared by every desk: proposed, aboard, approved,
/// changed or gone. Signing happens only at departure or under orders.
struct VoyageStatusTag: View {
    let status: VoyageReview.Status

    var body: some View {
        Text(status.label.uppercased())
            .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(0.6)
            .lineLimit(1).minimumScaleFactor(0.75)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(tone)
            .overlay(Capsule().stroke(tone.opacity(0.55)))
            .accessibilityLabel(status.label)
    }

    private var tone: Color {
        switch status {
        case .proposed: PortPalette.instrumentBlue
        case .partlyAboard: PortPalette.brass
        case .aboard: PortPalette.good
        case .approved: PortPalette.keyLight
        case .changed, .expired: PortPalette.warning
        }
    }
}

extension VoyageReview {
    /// One line for the dock strip: route, then work in order of commitment.
    func summary(_ catalog: GameCatalog) -> String {
        var parts: [String] = []
        if !draft.stops.isEmpty {
            parts.append(draft.stops.map { catalog.portName($0) }.joined(separator: " → "))
        }
        if !jobs.isEmpty { parts.append(jobs.count == 1 ? "1 job" : "\(jobs.count) jobs") }
        if let party { parts.append(party.planned.partyLabel) }
        for load in loads { parts.append("\(load.goods.quantity) \(catalog.good(load.goods.item).lowercased()) proposed") }
        return parts.isEmpty ? "No destination yet" : parts.joined(separator: " · ")
    }

    var attention: Bool { blocked }
}

/// The plan as Flight and Cabin show it. Every change here is an explicit
/// edit of the shared draft. Each removal names what it removes.
struct VoyagePlanPanel: View {
    let store: GameStore
    let review: VoyageReview
    var compact = false
    /// A stop whose removal would drop planned work, awaiting confirmation.
    @State private var removing: StationID?

    private var draft: VoyageDraft { review.draft }
    private var catalog: GameCatalog { store.catalog }

    private func edit(_ change: (inout VoyageDraft) -> Void) {
        store.voyage.update(draft.ship, at: store.state.currentTime, change)
    }

    var body: some View {
        if draft.hasWork || draft.stops.count > 1 || !review.conflicts.isEmpty || !draft.limits.isEmpty || draft.fuelReserve > 0
            || draft.spareCargo == .sell || (draft.spent ?? 0) > 0 || !(draft.outside ?? []).isEmpty {
            VStack(alignment: .leading, spacing: compact ? 6 : 8) {
                HStack {
                    InstrumentLabel("Voyage plan", tone: PortPalette.keyLight)
                    Spacer(minLength: 4)
                    if let standing {
                        Text(standing)
                            .font(.caption2).foregroundStyle(PortPalette.secondaryInk)
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .accessibilityIdentifier("voyage.standing")
                    }
                }
                if review.conflicts.contains(where: { if case .elsewhere = $0 { true } else { false } }) {
                    stale
                } else {
                    ForEach(Array(draft.stops.enumerated()), id: \.element) { index, port in
                        stop(port, first: index == 0)
                    }
                    ForEach(review.loads, id: \.goods.item) { load in
                        HStack(spacing: 6) {
                            Text("Buy \(load.goods.quantity) × \(catalog.good(load.goods.item))")
                                .font(.callout).fixedSize()
                            VoyageStatusTag(status: load.status).fixedSize()
                            Spacer(minLength: 2)
                            Text("≈" + (load.live?.total ?? load.goods.quotedTotal).credits)
                                .font(.system(.caption, design: .monospaced, weight: .semibold)).fixedSize()
                        }
                    }
                    outsideBuys
                    limits
                    ForEach(Array(review.conflicts.enumerated()), id: \.offset) { _, conflict in
                        resolution(conflict)
                    }
                }
            }
            .padding(compact ? 9 : 11)
            .background(PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(review.blocked ? PortPalette.warning.opacity(0.6) : PortPalette.seam)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("voyage.plan")
            .confirmationDialog(removing.map { "Remove \(catalog.portName($0))?" } ?? "", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible, presenting: removing) { port in
                Button(removalLabel(port), role: .destructive) { edit { $0.removeStop(port) } }
                Button("Keep \(catalog.portName(port))", role: .cancel) {}
            } message: { _ in
                Text("Jobs and passengers sign only at departure. Cargo aboard stays aboard.")
            }
        }
    }

    /// What the plan has actually done so far. Jobs sign and parties board
    /// only at departure, so the header never claims a purchase it didn't
    /// make or denies one it did.
    private var standing: String? {
        let paid = draft.spent ?? 0
        let signs = !draft.firstLegJobs.isEmpty || draft.firstLegCabin != nil
        if paid > 0 { return "\(paid.credits) paid · " + (signs ? "signs at departure" : "not departed") }
        if signs { return "Signs at departure" }
        if !draft.goods.isEmpty { return "Not bought yet" }
        return nil
    }

    /// Cargo the captain bought at Market or Jobs since planning here.
    @ViewBuilder private var outsideBuys: some View {
        if let outside = draft.outside, !outside.isEmpty {
            Label("You bought " + outside.map { "\($0.quantity) × \(catalog.good($0.item).lowercased())" }.joined(separator: ", ")
                  + " outside the plan. Not counted against its cap.", systemImage: "cart")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("voyage.outside")
        }
    }

    private var stale: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(VoyageReview.Conflict.elsewhere(draft.origin).message(catalog))
                .font(.callout).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
            Button("Clear the \(catalog.portName(draft.origin)) plan") { store.voyage.discard(draft.ship, in: store.state) }
                .buttonStyle(StationKeyStyle(height: 36))
                .accessibilityIdentifier("voyage.clearStale")
                .consoleHelp("Remove the old route and its work. Your burn, fuel reserve and limits carry into the next plan here.")
            let later = draft.stops.dropFirst().filter { $0 != store.state.player.currentStation }
            if !later.isEmpty {
                Button("Keep \(later.map { catalog.portName($0) }.joined(separator: " → ")) from here") {
                    store.voyage.dropMissedLeg(draft.ship, in: store.state)
                }
                .buttonStyle(.console).font(.callout.bold()).foregroundStyle(PortPalette.brass)
                .accessibilityIdentifier("voyage.dropMissedLeg")
                .consoleHelp("Give up the missed leg. Jobs and passengers from \(catalog.portName(draft.origin)) can’t sign here, so they leave the plan. Later stops stay.")
            }
        }
    }

    private func stop(_ port: StationID, first: Bool) -> some View {
        let jobs = review.jobs.filter { $0.planned.destination == port }
        let party = review.party?.planned.destination == port ? review.party : nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: first ? "arrow.right.circle.fill" : "circle.dashed")
                    .foregroundStyle(first ? PortPalette.brass : PortPalette.secondaryInk)
                Text(catalog.portName(port)).font(.callout.bold())
                if !first { Text("later stop").font(.caption).foregroundStyle(PortPalette.secondaryInk) }
                Spacer(minLength: 2)
                if !first {
                    Button("Fly here first") { edit { $0.flyFirst(to: port) } }
                        .buttonStyle(.console).font(.caption.bold()).foregroundStyle(PortPalette.brass)
                        .consoleHelp("Make \(catalog.portName(port)) the next destination. Other stops stay on the route.")
                }
                if draft.stops.count > 1 || (jobs.isEmpty && party == nil) {
                    Button {
                        if jobs.isEmpty && party == nil { edit { $0.removeStop(port) } } else { removing = port }
                    } label: {
                        Image(systemName: "xmark.circle").frame(width: 26, height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.console).foregroundStyle(PortPalette.secondaryInk)
                    .accessibilityLabel(removalLabel(port))
                    .consoleHelp(removalLabel(port))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            ForEach(jobs) { job in work(job) }
            if let party { passengers(party) }
        }
    }

    private func removalLabel(_ port: StationID) -> String {
        let jobs = draft.jobs.filter { $0.destination == port }.count
        let party = draft.cabin?.destination == port
        var dropped: [String] = []
        if jobs > 0 { dropped.append(jobs == 1 ? "its job" : "\(jobs) jobs") }
        if party { dropped.append("its passengers") }
        return "Remove \(catalog.portName(port)) from the route" + (dropped.isEmpty ? "" : " and drop " + dropped.joined(separator: " and "))
    }

    private func work(_ job: VoyageReview.Job) -> some View {
        let offer = job.planned
        return VStack(alignment: .leading, spacing: 3) {
            // What is hauled never truncates. The lane name may.
            HStack(spacing: 6) {
                Text("\(offer.quantity) × \(catalog.good(offer.commodity))")
                    .font(.callout.bold()).fixedSize()
                VoyageStatusTag(status: job.status).fixedSize()
                Spacer(minLength: 2)
                Text(offer.lane.payment.credits).font(.system(.caption, design: .monospaced, weight: .semibold))
                    .foregroundStyle(PortPalette.good).fixedSize()
            }
            Text(offer.lane.name)
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                .lineLimit(1).truncationMode(.tail)
            switch job.status {
            case .changed(let detail):
                note(detail)
                HStack(spacing: 8) {
                    if let live = job.live {
                        Button("Use current terms") { edit { $0.acceptTerms(live) } }
                            .buttonStyle(StationKeyStyle(height: 32))
                            .accessibilityIdentifier("voyage.acceptTerms")
                    }
                    Button("Remove job") { edit { $0.removeJob(offer.id) } }
                        .buttonStyle(StationKeyStyle(height: 32))
                }
            case .expired(let detail):
                note(detail)
                Button("Remove \(offer.lane.name)") { edit { $0.removeJob(offer.id) } }
                    .buttonStyle(StationKeyStyle(height: 32))
            default:
                EmptyView()
            }
        }
        .accessibilityIdentifier("voyage.job.\(offer.id)")
    }

    private func passengers(_ party: VoyageReview.Party) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: "person.2.fill").foregroundStyle(PortPalette.keyLight).font(.caption)
                Text(party.planned.seatLabel).font(.callout.bold()).fixedSize()
                VoyageStatusTag(status: party.status).fixedSize()
                Spacer(minLength: 2)
                Text(party.planned.fare.credits).font(.system(.caption, design: .monospaced, weight: .semibold))
                    .foregroundStyle(PortPalette.good).fixedSize()
            }
            Text(party.planned.baggageLabel)
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                .lineLimit(1).truncationMode(.tail)
            if case .expired(let detail) = party.status { note(detail) }
            if case .changed(let detail) = party.status { note(detail) }
            if party.status.blocksDeparture {
                Button("Remove passengers") { edit { $0.cabin = nil } }
                    .buttonStyle(StationKeyStyle(height: 32))
            }
        }
        .accessibilityIdentifier("voyage.passengers")
    }

    @ViewBuilder private var limits: some View {
        // The cap covers goods and fuel bought for this leg. Show what the
        // proposed load leaves of it, so the figure is never a quote.
        let load = review.loads.reduce(draft.spent ?? 0) { total, item in
            let (sum, overflow) = total.addingReportingOverflow(item.live?.total ?? item.goods.quotedTotal)
            return overflow ? Int.max : sum
        }
        let parts = [
            draft.fuelReserve > 0 ? "Reserve \(draft.fuelReserve) fuel" : nil,
            draft.limits.maximumSpend.map { cap in
                load > 0 ? "Goods + fuel cap \(cap.credits) · \(max(0, cap - min(cap, load)).credits) left"
                    : "Goods + fuel cap \(cap.credits)"
            },
            draft.limits.unitCeiling.map { ceiling in
                (draft.limits.unitItem.map { catalog.good($0) } ?? "Unit") + " ≤ \(ceiling.credits) each"
            },
            draft.limits.saleFloor.map { "Sell ≥ \($0.credits)" },
            draft.spareCargo == .sell ? "Sells spare cargo on arrival" : draft.limits.sellExtras == false ? "Keeps spare cargo" : nil,
        ].compactMap { $0 }
        if !parts.isEmpty {
            Label(parts.joined(separator: " · "), systemImage: "slider.horizontal.3")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                .lineLimit(2).minimumScaleFactor(0.8)
.help("Limits you set in Orders. The cap covers goods and fuel the plan buys for this leg in Flight, Cabin or Orders. What it already paid stays counted when the plan moves between them. Cargo you buy yourself at Market or Jobs, fares and payments aren't counted. A unit limit applies only to its item. Limits stay with this plan when the work changes.")
                .accessibilityIdentifier("voyage.limits")
        }
    }

    @ViewBuilder private func resolution(_ conflict: VoyageReview.Conflict) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(conflict.message(catalog), systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(PortPalette.warning)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { options(conflict) }
                VStack(spacing: 6) { options(conflict) }
            }
        }
        .accessibilityIdentifier("voyage.conflict")
    }

    @ViewBuilder private func options(_ conflict: VoyageReview.Conflict) -> some View {
        switch conflict {
        case .through(let job, _):
            Button("Fly direct to \(catalog.portName(job.destination))") { edit { $0.flyFirst(to: job.destination) } }
                .buttonStyle(StationKeyStyle(height: 34))
                .accessibilityIdentifier("voyage.direct")
            Button("Drop \(job.lane.name)") { edit { $0.removeJob(job.id) } }
                .buttonStyle(StationKeyStyle(height: 34))
        case .passengersLater(let cabin, _):
            Button("Fly direct to \(catalog.portName(cabin.destination))") { edit { $0.flyFirst(to: cabin.destination) } }
                .buttonStyle(StationKeyStyle(height: 34))
            Button("Drop passengers") { edit { $0.cabin = nil } }
                .buttonStyle(StationKeyStyle(height: 34))
        case .combined:
            if let job = draft.firstLegJobs.first {
                Button("Fly the job · drop passengers") { edit { $0.cabin = nil } }
                    .buttonStyle(StationKeyStyle(height: 34))
                    .accessibilityIdentifier("voyage.keepJob")
                    .consoleHelp("Keep \(job.lane.name). The selected parties stay at the gate.")
                Button("Fly passengers · drop job") { edit { $0.removeJob(job.id) } }
                    .buttonStyle(StationKeyStyle(height: 34))
                    .accessibilityIdentifier("voyage.keepPassengers")
                    .consoleHelp("Keep the passengers. \(job.lane.name) stays on the board and its cargo stays aboard.")
            }
        case .contracts:
            ForEach(draft.firstLegJobs.dropFirst(), id: \.id) { job in
                Button("Drop \(job.lane.name)") { edit { $0.removeJob(job.id) } }
                    .buttonStyle(StationKeyStyle(height: 34))
            }
        case .timing(let problem):
            timingOptions(problem)
        case .elsewhere:
            EmptyView()
        }
    }

    /// A clear change or a clear decline. Nothing reschedules by itself and
    /// a dropped party never comes back.
    @ViewBuilder private func timingOptions(_ problem: VoyageDraft.TimingConflict) -> some View {
        switch problem {
        case .replaced(let wait):
            Button(boardingLabel) { edit { $0.chooseTiming($0.timing) } }
                .buttonStyle(StationKeyStyle(height: 34))
                .accessibilityIdentifier("voyage.confirmBoarding")
            if case .shift(let time) = wait {
                // An earlier party's shift, offered only while this party can still make it.
                if let cabin = draft.firstLegCabin, canBoard(cabin, at: time) {
                    Button("Board at \(GameTimeText.stamp(time)) instead") { edit { $0.chooseTiming(wait) } }
                        .buttonStyle(StationKeyStyle(height: 34))
                }
            } else {
                Button("Keep the wait · drop passengers") { edit { $0.cabin = nil; $0.chooseTiming(wait) } }
                    .buttonStyle(StationKeyStyle(height: 34))
                    .accessibilityIdentifier("voyage.keepWait")
                    .consoleHelp("Keep your \(wait.phrase). The parties stay at the gate.")
            }
        case .partyCantWait(let wait):
            Button("Board now") { edit { $0.chooseTiming(.now) } }
                .buttonStyle(StationKeyStyle(height: 34))
                .accessibilityIdentifier("voyage.boardNow")
            if let cabin = draft.firstLegCabin, canBoard(cabin, at: cabin.nextShift) {
                Button("Board at next shift") { edit { $0.chooseTiming(.shift(cabin.nextShift)) } }
                    .buttonStyle(StationKeyStyle(height: 34))
            }
            Button("Keep the wait · drop passengers") { edit { $0.cabin = nil } }
                .buttonStyle(StationKeyStyle(height: 34))
                .accessibilityIdentifier("voyage.keepWait")
                .consoleHelp("Keep your \(wait.phrase). The parties stay at the gate.")
        case .shiftWithoutParty, .latestWithoutJob:
            Button("Leave now") { edit { $0.chooseTiming(.now) } }
                .buttonStyle(StationKeyStyle(height: 34))
                .accessibilityIdentifier("voyage.leaveNow")
            Button("Wait for the next window") { edit { $0.chooseTiming(.window) } }
                .buttonStyle(StationKeyStyle(height: 34))
        }
    }

    /// Every party can still board at this time.
    private func canBoard(_ cabin: CabinReservation, at time: GameTime) -> Bool {
        time > store.state.currentTime && time <= cabin.closesAt && cabin.parties.allSatisfy { $0.canBoard(at: time) }
    }

    private var boardingLabel: String {
        if case .shift(let time) = draft.timing { return "Board at \(GameTimeText.stamp(time))" }
        return "Board now"
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
    }
}

/// One line at the top of Jobs, Market and Cabin. It opens the same plan
/// as the gold Flight key. Hidden until the plan holds work or a route.
struct VoyagePlanStrip: View {
    let dock: Dock

    var body: some View {
        if let review = dock.store.voyageReview(), review.draft.hasWork || review.draft.stops.count > 1 {
            Button { dock.plan(PlannerIntent()) } label: {
                HStack(spacing: 8) {
                    Image(systemName: review.attention ? "exclamationmark.triangle.fill" : "point.topleft.down.to.point.bottomright.curvepath")
                        .foregroundStyle(review.attention ? PortPalette.warning : PortPalette.brass)
                    InstrumentLabel("Plan", tone: PortPalette.keyLight)
                    Text(review.summary(dock.catalog))
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(PortPalette.ink)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: 4)
                    Text(review.attention ? "Review" : "Open")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(review.attention ? PortPalette.warning : PortPalette.brass)
                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(PortPalette.brass)
                }
                .padding(.horizontal, 14).frame(minHeight: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.console)
            .background(PortPalette.deepSteel)
            .accessibilityIdentifier("voyage.strip")
            .consoleHelp(review.attention
                         ? "Your plan needs a decision before departure. Open Flight to review it. · ⌘5"
                         : "Open your voyage plan in Flight. Nothing is bought or signed until you confirm. · ⌘5")
            DockRule()
        }
    }
}

extension View {
    /// Ask the captain before a request moves, replaces or drops planned
    /// work. Cancelling keeps the current plan on screen.
    func voyageChoice(_ choice: Binding<VoyageChoice?>, store: GameStore) -> some View {
        modifier(VoyageChoiceDialog(choice: choice, store: store))
    }
}

private struct VoyageChoiceDialog: ViewModifier {
    @Binding var choice: VoyageChoice?
    let store: GameStore
    @State private var notice: String?

    func body(content: Content) -> some View {
        let current = choice
        content.confirmationDialog(title(current), isPresented: Binding(
            get: { choice != nil }, set: { if !$0 { choice = nil } }
        ), titleVisibility: .visible, presenting: current) { choice in
            ForEach(choice.options.filter { $0 != .keep }) { option in
                Button(label(option, choice), role: option == .replace ? .destructive : nil) {
                    // The answer is checked against the live dock. If the plan
                    // changed meanwhile, ask again; if the dock did, explain.
                    let result = store.voyage.resolve(choice, option, in: store.state)
                    self.choice = nil
                    switch result {
                    case .done: break
                    case .ask(let next): DispatchQueue.main.async { self.choice = next }
                    case .refused(let reason): DispatchQueue.main.async { notice = reason }
                    }
                }
            }
            Button(label(.keep, choice), role: .cancel) { self.choice = nil }
        } message: { choice in
            Text(message(choice))
        }
        .alert("Plan unchanged", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    private var catalog: GameCatalog { store.catalog }

    private func title(_ choice: VoyageChoice?) -> String {
        guard let choice else { return "" }
        switch choice.kind {
        case .destination: return "Change the route to \(catalog.portName(choice.target))?"
        case .sameStop: return "Replace planned work?"
        case .stale: return "Start a new plan at \(catalog.portName(choice.port))?"
        }
    }

    private func label(_ option: VoyageChoice.Option, _ choice: VoyageChoice) -> String {
        let target = catalog.portName(choice.target)
        let next = choice.current.destination.map { catalog.portName($0) } ?? "the plan"
        switch option {
        case .keep: return choice.kind == .stale ? "Keep the old plan" : "Keep plan to \(next)"
        case .replace:
            let dropped = choice.dropped
            var parts: [String] = []
            if !dropped.jobs.isEmpty { parts.append(dropped.jobs.count == 1 ? "drop job" : "drop \(dropped.jobs.count) jobs") }
            if dropped.cabin != nil { parts.append("drop passengers") }
            if !dropped.goods.isEmpty { parts.append("drop proposed load") }
            return "Replace plan" + (parts.isEmpty ? "" : " · " + parts.joined(separator: ", "))
        case .stopFirst: return "Stop at \(target) first, then \(next)"
        case .stopAfter: return "Continue to \(target) after \(choice.current.stops.last.map { catalog.portName($0) } ?? next)"
        }
    }

    private func message(_ choice: VoyageChoice) -> String {
        let plan = choice.current
        var work: [String] = plan.jobs.map { "\($0.lane.name) (\($0.quantity) × \(catalog.good($0.commodity)) to \(catalog.portName($0.destination)))" }
        if let cabin = plan.cabin { work.append("\(cabin.seatLabel) to \(catalog.portName(cabin.destination))") }
        work += plan.goods.map { "\($0.quantity) × \(catalog.good($0.item)) proposed, not bought" }
        let route = plan.stops.map { catalog.portName($0) }.joined(separator: " → ")
        let listed = work.isEmpty ? "Planned route: \(route)." : "Planned: " + work.joined(separator: "; ") + "."
        switch choice.kind {
        case .destination where choice.exclusive:
            return listed + " A plan holds one passenger party and one proposed load, so this one can only replace it. Nothing has been bought or signed."
        case .destination:
            return listed + " Nothing has been bought or signed. Through delivery on a multi-stop route isn’t available yet, so a job only signs on a direct leg to its port."
        case .sameStop:
            return listed + " Replacing removes only the conflicting work. Cargo already aboard stays aboard."
        case .stale:
            return "The plan from \(catalog.portName(plan.origin)) can’t be loaded or signed here. " + listed
        }
    }
}
