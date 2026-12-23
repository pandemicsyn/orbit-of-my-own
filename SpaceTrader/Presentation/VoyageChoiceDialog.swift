import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

extension View {
    /// Ask the captain before a request moves, replaces or drops planned
    /// work. Cancelling keeps the current plan.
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
                Button(VoyageChoiceText.label(option, choice, catalog), role: option == .replace ? .destructive : nil) {
                    let result = store.resolveVoyage(choice, option)
                    self.choice = nil
                    switch result {
                    case .done: break
                    case .ask(let next): DispatchQueue.main.async { self.choice = next }
                    case .refused(let reason): DispatchQueue.main.async { notice = reason }
                    }
                }
                .accessibilityIdentifier("plan.choice.\(option.rawValue)")
            }
            Button(VoyageChoiceText.label(.keep, choice, catalog), role: .cancel) { self.choice = nil }
                .accessibilityIdentifier(choice.kind == .refused ? "plan.choice.ok" : "plan.choice.keep")
        } message: { choice in
            Text(VoyageChoiceText.message(choice, catalog))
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
        case .destination:
            if VoyageChoiceText.saleOnly(choice) == .swap { return "Sell at \(catalog.portName(choice.target)) instead?" }
            return "Add \(catalog.portName(choice.target)) to the route?"
        case .sameStop: return "Replace planned work?"
        case .laterStop: return "\(catalog.portName(choice.target)) is a later stop"
        case .stale: return "Start a new plan at \(catalog.portName(choice.port))?"
        case .conflict: return "This can’t share the leg to \(catalog.portName(choice.target))"
        case .burn: return "Late on the planned burn"
        case .suggestion:
            if let planned = choice.current.destination, planned != choice.target {
                return "Fly to \(catalog.portName(choice.target)) instead of \(catalog.portName(planned))?"
            }
            return "Your plan already flies to \(catalog.portName(choice.target))"
        case .newTerms: return "Use the new terms for \(choice.request.job?.lane.name ?? "this job")?"
        case .refused: return "Plan unchanged"
        }
    }
}
