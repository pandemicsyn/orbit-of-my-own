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
    @State private var withdrawing: CommissionReceipt?

    private var queued: CommissionReceipt? {
        store.state.commissionReceipts.first { $0.status == .queued }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.state.world != nil {
                Picker("Surprise type", selection: $ongoing) {
                    Text("One event").tag(false)
                    Text("Ongoing Game Master").tag(true)
                }.pickerStyle(.segmented).labelsHidden().disabled(request != nil)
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
        .confirmationDialog("Withdraw this commission?", isPresented: Binding(
            get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }
        ), titleVisibility: .visible, presenting: withdrawing) { item in
            Button("Cancel commission", role: .destructive) {
                do { _ = try store.commitCommission { state, _ in try state.cancelSurprise(receipt: item.id) } }
                catch { failure = error.localizedDescription }
            }
            Button("Keep scheduled", role: .cancel) {}
        } message: { _ in
            Text("The Wire will return this slot to its regular calendar.")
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
            Button("Cancel commission…") { withdrawing = queued }.buttonStyle(StationKeyStyle())
                .disabled(!store.canSave)
        } else if store.state.supplyDecisions.count >= store.catalog.supplyPrograms.count {
            Label("All current supplier licenses have been offered.", systemImage: "checkmark.seal")
            Text("Open Awards on the Wire to see which routes you helped establish.")
                .foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Ask the local editor for one surprise. A system event will disrupt trade. Your response will decide which freight route stays open for this career.")
                .fixedSize(horizontal: false, vertical: true)
            if store.state.world == nil {
                Label("Complete your first delivery to open the Wire.", systemImage: "lock")
                    .foregroundStyle(PortPalette.secondaryInk)
            } else {
                Picker("Within", selection: $years) {
                    ForEach([10, 25, 50, 100], id: \.self) { Text("\($0) game years").tag($0) }
                }.pickerStyle(.menu).fixedSize().disabled(request != nil)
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

#if os(macOS)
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
            Picker("Allow access", selection: Binding(get: { link.access }, set: { level in
                failure = nil
                do { try link.change(to: level, store: store) }
                catch { failure = error.localizedDescription }
            })) {
                ForEach(AgentAccess.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().disabled(!store.canSave)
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
#endif

private struct StandingDesk: View {
    let store: GameStore
    let blocked: Bool
    @State private var terms = WireMandate()
    @State private var failure: String?
    @State private var signing = false
    @State private var stopping = false
    @State private var withdrawing: WireEpisode?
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
                Button("Withdraw guest story…") { withdrawing = issue }
                    .buttonStyle(StationKeyStyle()).disabled(!store.canSave)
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
        .confirmationDialog("Start a standing agreement?", isPresented: $signing, titleVisibility: .visible) {
            Button("Prepay \(terms.budget) cr") {
                change { state, catalog in try state.authorizeMaster(terms, catalog: catalog) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(terms.count) issues · \(terms.editor.title) · \(terms.intensity.fee) game credits each. Unassigned credits are refunded when you stop. No automatic renewal or real-money billing.")
        }
        .confirmationDialog("Stop the Game Master?", isPresented: $stopping, titleVisibility: .visible) {
            Button("Stop and refund unused credits", role: .destructive) {
                change { state, _ in try state.stopMaster() }
                #if os(macOS)
                if failure == nil { store.agentLink.revoke() }
                #endif
            }
            Button("Keep running", role: .cancel) {}
        } message: {
            Text("New issues stop and agent access closes. A sealed guest issue keeps its place unless you withdraw it separately. Published news and history stay in this career.")
        }
        .confirmationDialog("Withdraw the accepted issue?", isPresented: Binding(
            get: { withdrawing != nil }, set: { if !$0 { withdrawing = nil } }
        ), titleVisibility: .visible, presenting: withdrawing) { issue in
            Button("Withdraw and refund this issue", role: .destructive) {
                change { state, _ in try state.withdrawEpisode(id: issue.id) }
            }
            Button("Keep booked", role: .cancel) {}
        }
    }

    private func change(_ work: (inout GameState, GameCatalog) throws -> Void) {
        failure = nil
        do { try store.commitCommission(work) } catch { failure = error.localizedDescription }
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
            Button("End agreement…") { stopping = true }
                .buttonStyle(StationKeyStyle()).disabled(!store.canSave).accessibilityIdentifier("master.end")
        }
    }

    private func guestNote(_ editor: WireMandate.Editor) -> some View {
        note(editor == .shared
             ? "Agents with Game Master access can use a prepaid slot. The Wire fills quiet slots locally, even offline."
             : "Only connected Mac agents with Game Master access can book new issues. The Wire waits when nobody is connected.")
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 11) {
            note("Let the Wire disrupt supply and demand occasionally. Signed freight keeps its terms. An unbooked load may have to wait.")
            #if os(macOS)
            Picker("Editor", selection: $terms.editor) {
                ForEach(WireMandate.Editor.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if terms.editor != .local { guestNote(terms.editor) }
            #endif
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
            LabeledContent("Quiet period") {
                Picker("Minimum interval", selection: $terms.pace) {
                    ForEach(WireMandate.Pace.allCases, id: \.self) { Text("\($0.rawValue)+ game years").tag($0) }
                }.labelsHidden().pickerStyle(.menu)
            }
            LabeledContent("Market impact") {
                Picker("Intensity", selection: $terms.intensity) {
                    ForEach(WireMandate.Intensity.allCases, id: \.self) { item in
                        Text("\(item.rawValue.capitalized) · \(item.fee) cr").tag(item)
                    }
                }.labelsHidden().pickerStyle(.menu)
            }
            Stepper("\(terms.count) issues · \(terms.budget) cr total", value: $terms.count, in: 1...50)
                .font(.body.monospacedDigit())
            if terms.themes.isEmpty { note("Select at least one subject.") }
            else if busy { note("Complete active orders before setting a new budget.") }
            else if store.state.player.credits < terms.budget { note("Reduce the issue count to fit the ship’s account.") }
            else { note("The busiest schedule runs roughly once per decade. Prepay in game credits and reclaim unused issues at any time.") }
            Button("Start series · \(terms.budget) cr…") { signing = true }
                .buttonStyle(StationKeyStyle(primary: true))
                .disabled(!store.canSave || busy || terms.themes.isEmpty || store.state.player.credits < terms.budget)
                .accessibilityIdentifier("master.start")
        }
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
