import GameCore
import SwiftUI

struct CommissionDesk: View {
    let store: GameStore
    @State private var years = 100
    @State private var request: String?
    @State private var failure: String?
    @State private var withdrawing: CommissionReceipt?

    private var queued: CommissionReceipt? {
        store.state.commissionReceipts.first { $0.status == .queued }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            InstrumentLabel("Private commission  /  System Wire", tone: PortPalette.brass)
            if let queued {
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
