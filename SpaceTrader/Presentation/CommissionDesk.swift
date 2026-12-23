import GameCore
import SwiftUI

struct CommissionDesk: View {
    let store: GameStore
    @State private var years = 100
    @State private var ongoing: Bool

    init(store: GameStore, showingSeries: Bool? = nil) {
        self.store = store
        _ongoing = State(initialValue: showingSeries ?? (store.state.ongoingMaster != nil || store.state.queuedEpisode != nil))
    }
    @State private var request: String?
    @State private var failure: String?
    /// The receipt the captain asked to cancel, by its fixed ID.
    @State private var asking: WireDeskQuestion?

    private var queued: CommissionReceipt? {
        store.state.commissionReceipts.first { $0.status == .queued }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.state.world != nil {
                Selector("Surprise type", choices: [false, true], selection: $ongoing,
                         key: { $0 ? "wire.surprise.series" : "wire.surprise.one" }) {
                    $0 ? "Ongoing Game Master" : "One event"
                }
                .disabled(request != nil)
                .accessibilityIdentifier("wire.surprise.type")
            }
            if ongoing {
                StandingDesk(store: store, blocked: queued != nil || request != nil)
            } else {
                oneEvent
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: request) {
            guard let id = request else { return }
            defer { request = nil }
            let snapshot = store.state, catalog = store.catalog, window = years
            let job = Task.detached(priority: .userInitiated) {
                try snapshot.prepareSurprise(requestID: id, withinGameYears: window, catalog: catalog)
            }
            do {
                let plan = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                try Task.checkCancellation()
                guard catalog == store.catalog else { throw ContentError("Library", "The catalog changed. Try again.") }
                _ = try store.commitCommission { try $0.acceptSurprise(plan, catalog: $1) }
            } catch is CancellationError { return }
            catch { failure = error.localizedDescription }
        }
        .gameDialog(item: $asking) { question in
            WireDeskDecision.dialog(question, store: store) { failure = $0 }
        }
    }

    @ViewBuilder private var oneEvent: some View {
        InstrumentLabel("One-time supplier decision", tone: PortPalette.brass)
        if store.state.ongoingMaster != nil || store.state.queuedEpisode != nil {
            Text("Finish the current series before reserving a supplier decision.")
                .font(.callout).foregroundStyle(PortPalette.secondaryInk)
        } else if let queued {
            Label("One event on the calendar", systemImage: "envelope.badge.shield.half.filled")
                .font(.headline).foregroundStyle(PortPalette.good)
            Text("The details stay sealed until publication. Check Awards when you return to port. Your response clock starts there.")
                .fixedSize(horizontal: false, vertical: true)
            entry(queued)
            Button("Cancel commission…") {
                failure = nil
                asking = .cancelCommission(queued.id)
            }
            .buttonStyle(StationKeyStyle())
            .disabled(!store.canSave)
            .accessibilityIdentifier("wire.commission.withdraw")
        } else if store.state.supplyDecisions.count >= store.catalog.supplyPrograms.count {
            Label("All current supplier licenses have been offered.", systemImage: "checkmark.seal")
            Text("Open Awards on the Wire to see which routes you helped establish.")
                .foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Ask the local editor for one surprise. A system event will disrupt trade. Your response will decide which freight route stays open for this career.")
                .fixedSize(horizontal: false, vertical: true)
            if store.state.world == nil {
                WireLockedNotice("Complete your first delivery to open the Wire.",
                                 detail: "Surprises and the ongoing Game Master open with the first live report. Nothing is booked or charged until then.",
                                 identifier: "wire.surprise.locked")
            } else {
                ConsoleMenu("Within", selection: $years, choices: [10, 25, 50, 100], showsTitle: true) { "\($0) game years" }
                    .frame(maxWidth: 260)
                    .disabled(request != nil)
                    .accessibilityIdentifier("wire.commission.window")
                Button {
                    failure = nil
                    request = UUID().uuidString
                } label: {
                    Label(request == nil ? "Commission one surprise" : "Checking both routes…",
                          systemImage: request == nil ? "envelope.badge" : "clock")
                }
                .buttonStyle(StationKeyStyle(primary: true))
                .disabled(!store.canSave || request != nil)
                .accessibilityIdentifier("wire.commission")
                Text("The game chooses the details and date. You can cancel before the news breaks. No agent connection needed.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
        }
        if let failure {
            Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(PortPalette.warning)
        }
        ForEach(store.state.commissionReceipts.reversed().filter { $0.status != .queued }) { item in
            DockRule()
            entry(item)
        }
    }

    private func entry(_ item: CommissionReceipt) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(item.status.rawValue.capitalized)   /   \(item.id)").font(.subheadline.monospaced().bold())
            Text("Requested \(GameTimeText.day(item.acceptedAt))  ·  Within \(item.withinGameYears) years")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
        }
    }
}

struct AgentControls: View {
    let store: GameStore
    let review: (Data) -> Void
    @State private var failure: String?
    @State private var copied = false
    private var link: AgentLink { store.agentLink }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                InstrumentLabel("Local agents  /  MCP", tone: PortPalette.brass)
                Spacer()
                if link.checking { ProgressView().controlSize(.small) }
                Image(systemName: link.access == .off ? "lock" : "dot.radiowaves.left.and.right")
                    .foregroundStyle(link.access == .off ? PortPalette.secondaryInk : PortPalette.good)
            }
            Text("Access applies to local clients under your Mac account. It ends when you quit the game.")
                .fixedSize(horizontal: false, vertical: true)
            Selector("Allow access", choices: AgentAccess.allCases, selection: Binding(get: { link.access }, set: { level in
                // Choosing the lit level again changes nothing.
                guard level != link.access else { return }
                failure = nil
                do { try link.change(to: level, store: store) }
                catch { failure = error.localizedDescription }
            }), key: { "wire.agents.\($0.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))" }) { $0.rawValue }
                .disabled(!store.canSave)
                .accessibilityIdentifier("wire.agents.access")
            Text(link.access.explanation).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
            Button {
                if let config = AgentAccess.configuration {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(config, forType: .string)
                }
            } label: {
                Label(copied ? "Configuration copied" : "Copy MCP configuration", systemImage: copied ? "checkmark" : "doc.on.doc")
            }.buttonStyle(StationKeyStyle())
            if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(PortPalette.warning) }
            if let proposal = link.proposal {
                DockRule()
                Text(proposal.title).font(.headline).lineLimit(2)
                HStack {
                    Button("Review pack") { review(proposal.data) }.buttonStyle(StationKeyStyle(primary: true))
                    Button("Decline") { link.dismissProposal() }.buttonStyle(StationKeyStyle())
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StandingDesk: View {
    let store: GameStore
    let blocked: Bool
    @State private var terms = WireMandate()
    @State private var failure: String?
    /// What the captain asked, with the exact terms or ID they saw.
    @State private var asking: WireDeskQuestion?
    @State private var history = false

    private var agreement: WireAgreement? { store.state.ongoingMaster }
    private var busy: Bool { store.state.orders.active != nil }
    private var episode: WireEpisode? { store.state.queuedEpisode }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                InstrumentLabel("Ongoing Game Master", tone: PortPalette.brass)
                Spacer()
                Text(agreement == nil ? "OFF" : "ON AIR")
                    .foregroundStyle(agreement == nil ? PortPalette.secondaryInk : PortPalette.good)
                    .font(.caption.monospaced().bold())
            }
            if let grant = agreement {
                active(grant)
            } else if episode == nil && !blocked {
                setup
            } else if blocked {
                note("Finish the sealed commission before starting a series.")
            }
            if let issue = episode {
                Label("One accepted guest story · sealed", systemImage: "envelope.badge.shield.half.filled")
                    .font(.headline).foregroundStyle(PortPalette.good)
                note("This issue will run even if you end the agreement or disconnect agents.")
                Button("Withdraw guest story…") {
                    failure = nil
                    asking = .withdrawIssue(issue.id)
                }
                .buttonStyle(StationKeyStyle()).disabled(!store.canSave)
                .accessibilityIdentifier("master.withdraw")
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(PortPalette.warning)
            }
            if !store.state.wireAgreements.isEmpty {
                DisclosureGroup("Agreements and published issues", isExpanded: $history) {
                    if history { journal }
                }
                .font(.subheadline.bold())
            }
        }
        .gameDialog(item: $asking) { question in
            WireDeskDecision.dialog(question, store: store) { failure = $0 }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
    }

    private func summary(_ terms: WireMandate) -> String {
        let topics = WireMandate.Theme.allCases.filter(terms.themes.contains).map { $0.rawValue.capitalized }
        return "\(terms.editor.title) · \(terms.intensity.rawValue.capitalized) · \(terms.pace.rawValue)+ years\n" + topics.joined(separator: " / ")
    }

    private func active(_ grant: WireAgreement) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("\(grant.remaining) of \(grant.terms.count) issues left").font(.title3.bold().monospacedDigit())
            ProgressView(value: Double(grant.accepted), total: Double(grant.terms.count)).tint(PortPalette.good)
            note(summary(grant.terms))
            note("\(grant.unusedCredits) cr available for refund. There’s no automatic renewal.")
            if grant.terms.editor != .local { guestNote(grant.terms.editor) }
            Button("End agreement…") {
                failure = nil
                asking = .stopSeries(grant.id)
            }
            .buttonStyle(StationKeyStyle()).disabled(!store.canSave).accessibilityIdentifier("master.end")
        }
    }

    private func guestNote(_ editor: WireMandate.Editor) -> some View {
        note(WireDeskDecision.guestText(editor))
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 11) {
            note("Let the Wire disrupt supply and demand occasionally. Signed freight keeps its terms. An unbooked load may have to wait.")
            Selector("Editor", choices: WireMandate.Editor.allCases, selection: $terms.editor,
                     key: { "master.editor.\($0.rawValue)" }) { $0.title }
                .accessibilityIdentifier("master.editor")
            if terms.editor != .local { guestNote(terms.editor) }
            HStack(spacing: 6) {
                ForEach(WireMandate.Theme.allCases, id: \.self) { theme in
                    let selected = terms.themes.contains(theme)
                    Button {
                        if selected { terms.themes.remove(theme) } else { terms.themes.insert(theme) }
                    } label: {
                        Text(theme.rawValue.capitalized).lineLimit(1).minimumScaleFactor(0.76)
                    }
                    .buttonStyle(StationKeyStyle(selected: selected, height: 38))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 10) { pace; intensity }
                VStack(alignment: .leading, spacing: 10) { pace; intensity }
            }
            ConsoleStepper("Issues", detail: "\(terms.count) issues · \(terms.budget) cr total", value: $terms.count, in: 1...50)
                .accessibilityIdentifier("master.count")
            if terms.themes.isEmpty { note("Select at least one subject.") }
            else if busy { note("Complete active orders before setting a new budget.") }
            else if store.state.player.credits < terms.budget { note("Reduce the issue count to fit the ship’s account.") }
            else { note("The busiest schedule runs roughly once per decade. Prepay in game credits and reclaim unused issues at any time.") }
            Button("Start series · \(terms.budget) cr…") {
                failure = nil
                asking = .startSeries(terms)
            }
                .buttonStyle(StationKeyStyle(primary: true))
                .disabled(!store.canSave || busy || terms.themes.isEmpty || store.state.player.credits < terms.budget)
                .accessibilityIdentifier("master.start")
        }
    }

    private var pace: some View {
        ConsoleMenu("Quiet period", selection: $terms.pace, choices: WireMandate.Pace.allCases, showsTitle: true) {
            "\($0.rawValue)+ game years"
        }
        .frame(minWidth: 190, maxWidth: 260)
        .accessibilityIdentifier("master.pace")
    }

    private var intensity: some View {
        ConsoleMenu("Market impact", selection: $terms.intensity, choices: WireMandate.Intensity.allCases, showsTitle: true) {
            "\($0.rawValue.capitalized) · \($0.fee) cr"
        }
        .frame(minWidth: 190, maxWidth: 260)
        .accessibilityIdentifier("master.intensity")
    }

    private var journal: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(store.state.wireAgreements.reversed()) { grant in
                DockRule()
                Text("Agreement \(grant.id)   /   \(GameTimeText.day(grant.approved))").foregroundStyle(PortPalette.brass)
                note(summary(grant.terms))
                note("\(grant.accepted) booked of \(grant.terms.count) · \(grant.terms.budget) cr approved" +
                     (grant.ended.map { " · Closed \(GameTimeText.day($0))" } ?? ""))
                ForEach(store.state.wireEpisodes.reversed().filter { $0.agreement == grant.id }) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.headline ?? (item.cancelled ? "Withdrawn · refunded" : "Sealed guest story"))
                        Text("\(item.author == .wire ? "Wire" : "Guest") · \(GameTimeText.day(item.published ?? item.accepted)) · \(item.id.prefix(8))")
                            .font(.caption.monospaced()).foregroundStyle(PortPalette.secondaryInk)
                    }.fixedSize(horizontal: false, vertical: true)
                }
            }
        }.padding(.vertical, 10)
    }
}

/// A question from the Wire desk, carrying exactly what the captain saw:
/// the terms to prepay, or the fixed ID of what to end or withdraw.
enum WireDeskQuestion: Equatable {
    case cancelCommission(String)
    case startSeries(WireMandate)
    case stopSeries(Int)
    case withdrawIssue(String)

    var department: String {
        if case .cancelCommission = self { return WireDeskDecision.surprises }
        return WireDeskDecision.series
    }
}

/// The desk's four decisions. Each plate shows the terms and the account,
/// never a sealed story. Each answer checks the desk still holds what the
/// captain saw, so a late or repeated key never acts on something else.
@MainActor
enum WireDeskDecision {
    nonisolated static let surprises = "Wire library · Surprises"
    nonisolated static let series = "Wire library · Ongoing Game Master"

    static func guestText(_ editor: WireMandate.Editor) -> String {
        editor == .shared
            ? "Agents with Game Master access can use a prepaid slot. The Wire fills quiet slots locally, even offline."
            : "Only connected Mac agents with Game Master access can book new issues. The Wire waits when nobody is connected."
    }

    static func dialog(_ question: WireDeskQuestion, store: GameStore,
                       report: @escaping @MainActor (String?) -> Void) -> GameDialog {
        let act: @MainActor () -> Void = { report(answer(question, store: store)) }
        // Once what was asked about has gone, the plate says so and offers
        // only the way back.
        if let gone = stale(question, in: store.state) {
            return .notice(gone, department: question.department, message: "Nothing changed.", refusal: true,
                           id: "wire.desk.stale")
        }
        switch question {
        case .cancelCommission(let id): return cancelCommission(id, store: store, act: act)
        case .startSeries(let terms): return start(terms, store: store, act: act)
        case .stopSeries(let id): return stop(id, store: store, act: act)
        case .withdrawIssue(let id): return withdraw(id, store: store, act: act)
        }
    }

    private static func stale(_ question: WireDeskQuestion, in state: GameState) -> String? {
        switch question {
        case .cancelCommission(let id):
            state.commissionReceipts.contains(where: { $0.id == id && $0.status == .queued }) ? nil
                : "This commission was already published or cancelled"
        case .startSeries:
            nil
        case .stopSeries(let id):
            state.ongoingMaster?.id == id ? nil : "This agreement has already ended"
        case .withdrawIssue(let id):
            state.queuedEpisode?.id == id ? nil : "This issue was already published or withdrawn"
        }
    }

    /// Returns why nothing changed, or nil once the change is saved.
    static func answer(_ question: WireDeskQuestion, store: GameStore) -> String? {
        let state = store.state
        switch question {
        case .cancelCommission(let id):
            guard state.commissionReceipts.contains(where: { $0.id == id && $0.status == .queued }) else {
                return "This commission was already published or cancelled. Nothing changed."
            }
            return commit(store) { state, _ in _ = try state.cancelSurprise(receipt: id) }
        case .startSeries(let terms):
            guard state.ongoingMaster == nil, state.queuedEpisode == nil,
                  !state.commissionReceipts.contains(where: { $0.status == .queued }) else {
                return "The Wire already has a booking. Nothing was charged."
            }
            return commit(store) { state, catalog in try state.authorizeMaster(terms, catalog: catalog) }
        case .stopSeries(let id):
            guard state.ongoingMaster?.id == id else { return "This agreement has already ended. Nothing changed." }
            let problem = commit(store) { state, _ in try state.stopMaster() }
            if problem == nil { store.agentLink.revoke() }
            return problem
        case .withdrawIssue(let id):
            guard state.queuedEpisode?.id == id else {
                return "This issue was already published or withdrawn. Nothing changed."
            }
            return commit(store) { state, _ in try state.withdrawEpisode(id: id) }
        }
    }

    private static func commit(_ store: GameStore, _ work: (inout GameState, GameCatalog) throws -> Void) -> String? {
        do {
            try store.commitCommission(work)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Plates

    private static func cancelCommission(_ id: String, store: GameStore, act: @escaping @MainActor () -> Void) -> GameDialog {
        let receipt = store.state.commissionReceipts.first { $0.id == id }
        var terms = [WireTerm(label: "Receipt", value: id, identifier: "wire.commission.withdraw.receipt")]
        if let receipt {
            terms.append(WireTerm(label: "Requested", value: GameTimeText.day(receipt.acceptedAt)))
            terms.append(WireTerm(label: "Window", value: "Within \(receipt.withinGameYears) game years"))
        }
        return GameDialog("Withdraw this commission?", department: surprises, reading: "Sealed",
                          message: "The Wire will return this slot to its regular calendar.",
                          width: 560, identifier: "wire.commission.withdraw.plate",
                          actions: [
                              GameDialogAction("Cancel commission", id: "wire.commission.withdraw.confirm", role: .destructive,
                                               help: "Cancel receipt \(id) before the news breaks.", perform: act),
                          ],
                          cancel: GameDialogCancel("Keep scheduled", id: "wire.commission.withdraw.keep"))
            .emblem { WireSeal(mark: .symbol("envelope.badge.shield.half.filled")) }
            .details { WireTerms(terms: terms, note: "Its details stay sealed.") }
    }

    /// Every term the prepayment buys, and the account before and after.
    /// Prepaying spends credits, so Return never answers this plate.
    private static func start(_ terms: WireMandate, store: GameStore, act: @escaping @MainActor () -> Void) -> GameDialog {
        let credits = store.state.player.credits
        let topics = WireMandate.Theme.allCases.filter(terms.themes.contains).map { $0.rawValue.capitalized }
        let rows = [
            WireTerm(label: "Editor", value: terms.editor.title),
            WireTerm(label: "Subjects", value: topics.joined(separator: " / ")),
            WireTerm(label: "Impact", value: "\(terms.intensity.rawValue.capitalized) · \(terms.intensity.fee) cr per issue"),
            WireTerm(label: "Quiet period", value: "At least \(terms.pace.rawValue) game years after approval and between issues"),
            WireTerm(label: "Issues", value: "\(terms.count)"),
            WireTerm(label: "Prepay", value: "\(terms.budget.credits) once · account \(credits.credits) → \((credits - terms.budget).credits)",
                     tone: PortPalette.keyLight, identifier: "master.start.prepay"),
        ]
        return GameDialog("Start a standing agreement?", department: series, reading: "Account \(credits.credits)",
                          message: "\(terms.count) issues · \(terms.editor.title) · \(terms.intensity.fee) game credits each. Unassigned credits are refunded when you stop. No automatic renewal or real-money billing.",
                          width: 620, identifier: "master.start.plate",
                          actions: [
                              GameDialogAction("Prepay \(terms.budget) cr", id: "master.start.confirm",
                                               help: "Deduct \(terms.budget) cr from the ship’s account once.", perform: act),
                          ],
                          cancel: GameDialogCancel("Cancel", id: "master.start.cancel"))
            .emblem { WireSeal(mark: .symbol("antenna.radiowaves.left.and.right")) }
            .details { WireTerms(terms: rows, note: terms.editor == .local ? nil : guestText(terms.editor)) }
    }

    private static func stop(_ id: Int, store: GameStore, act: @escaping @MainActor () -> Void) -> GameDialog {
        let grant = store.state.ongoingMaster.flatMap { $0.id == id ? $0 : nil }
        var rows: [WireTerm] = []
        if let grant {
            rows.append(WireTerm(label: "Agreement", value: "\(grant.id) · approved \(GameTimeText.day(grant.approved))"))
            rows.append(WireTerm(label: "Issues left", value: "\(grant.remaining) of \(grant.terms.count)"))
            rows.append(WireTerm(label: "Refund", value: "\(grant.unusedCredits.credits) to the ship’s account",
                                 tone: PortPalette.good, identifier: "master.end.refund"))
        }
        let access = store.agentLink.access
        rows.append(WireTerm(label: "Agents", value: access == .off ? "Already off" : "\(access.rawValue) → Off"))
        if let proposal = store.agentLink.proposal {
            rows.append(WireTerm(label: "Pack review", value: "Discards “\(proposal.title)”, awaiting your review",
                                 tone: PortPalette.warning, identifier: "master.end.proposal"))
        }
        return GameDialog("Stop the Game Master?", department: series,
                          reading: grant.map { "\($0.remaining) of \($0.terms.count) issues left" },
                          message: "New issues stop and agent access closes. A sealed guest issue keeps its place unless you withdraw it separately. Published news and history stay in this career.",
                          width: 600, identifier: "master.end.plate",
                          actions: [
                              GameDialogAction("Stop and refund unused credits", id: "master.end.confirm", role: .destructive,
                                               help: "End agreement \(id) and disconnect Mac agents.", perform: act),
                          ],
                          cancel: GameDialogCancel("Keep running", id: "master.end.keep"))
            .emblem { WireSeal(mark: .symbol("antenna.radiowaves.left.and.right.slash"), tone: PortPalette.warning) }
            .details {
                WireTerms(terms: rows, warning: store.state.queuedEpisode == nil ? nil
                          : "A sealed guest issue stays booked. Withdraw it separately for its refund.")
            }
    }

    private static func withdraw(_ id: String, store: GameStore, act: @escaping @MainActor () -> Void) -> GameDialog {
        let issue = store.state.wireEpisodes.first { $0.id == id }
        let fee = issue.flatMap { item in store.state.wireAgreements.first { $0.id == item.agreement } }?.terms.intensity.fee
        var rows = [WireTerm(label: "Issue", value: String(id.prefix(8)), identifier: "master.withdraw.issue")]
        if let issue {
            rows.append(WireTerm(label: "Accepted", value: GameTimeText.day(issue.accepted)))
            rows.append(WireTerm(label: "From", value: issue.author == .wire ? "Wire editor" : "Guest author"))
        }
        if let fee {
            rows.append(WireTerm(label: "Refund", value: "\(fee.credits) to the ship’s account", tone: PortPalette.good))
        }
        return GameDialog("Withdraw the accepted issue?", department: series, reading: "Sealed",
                          message: "The issue is withdrawn before publication. Its contents stay sealed.",
                          width: 560, identifier: "master.withdraw.plate",
                          actions: [
                              GameDialogAction("Withdraw and refund this issue", id: "master.withdraw.confirm", role: .destructive,
                                               help: "Withdraw issue \(id.prefix(8)) before publication.", perform: act),
                          ],
                          cancel: GameDialogCancel("Keep booked", id: "master.withdraw.keep"))
            .emblem { WireSeal(mark: .symbol("envelope.badge.shield.half.filled")) }
            .details { WireTerms(terms: rows) }
    }
}
