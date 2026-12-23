import GameCore
import OrbitalMechanics
import SwiftUI

/// Signed freight aboard is the captain's obligation whatever the plan
/// says. It stays visible, and a plan that no longer reaches its buyer
/// offers the repair. With no plan, an unsaved suggestion is offered too.
/// Buttons only report: the Flight view owns the plan, the suggestion and
/// the pending release.
struct FlightObligations: View {
    let store: GameStore
    /// Signed freight aboard, by the port it is owed at.
    let owed: [(port: StationID, lots: [Consignment])]
    /// Ports owed signed freight that the saved plan no longer reaches.
    let missing: [StationID]
    let hasPlan: Bool
    let here: Bool
    /// Docked with no plan: the chart offers a route, unsaved.
    let unplanned: Bool
    let suggested: PlannerIntent?
    let burn: BurnProfile
    /// The signed lot awaiting the captain's confirmation to give it up.
    @Binding var releasing: Consignment?
    let plan: (PlannerIntent) -> Void
    let addBack: () -> Void
    let release: (Consignment) -> Void

    var body: some View {
        // With no plan, delivering what is owed is the one route offered:
        // the suggestion shows only when it is a different trip.
        let owedPort = !hasPlan && (here || unplanned) ? owed.first?.port : nil
        let owedBurn = suggested?.destination == owedPort ? suggested?.burn ?? burn : burn
        if !owed.isEmpty && (!hasPlan || !missing.isEmpty) {
            VStack(alignment: .leading, spacing: 7) {
                InstrumentLabel("Signed freight aboard", tone: PortPalette.keyLight)
                ForEach(owed, id: \.port) { port, lots in
                    ForEach(OwedText.groups(lots, catalog: store.catalog), id: \.text) { group in
                        AccountLine("\(group.units) × \(group.good) · owed at \(store.catalog.portName(port))",
                                    "by " + GameTimeText.day(group.due),
                                    color: missing.contains(port) || !hasPlan ? PortPalette.warning : PortPalette.ink)
                    }
                    // A ship that can't reach the buyer may give the work up
                    // at its berth. Never sold, never paid.
                    if missing.contains(port) || !hasPlan, store.state.orders.active == nil, !store.state.isTravelling {
                        ForEach(lots) { lot in
                            Button("Release \(lot.offer.lane.name) at berth…") { releasing = lot }
                                .buttonStyle(.console).font(.caption.bold()).foregroundStyle(PortPalette.warning)
                                .accessibilityIdentifier("flight.release.\(lot.id.rawValue)")
                        }
                    }
                }
                if let port = owedPort {
                    Button("Plan delivery to \(store.catalog.portName(port)) · \(owedBurn.rawValue.capitalized)") {
                        plan(PlannerIntent(destination: port, burn: owedBurn))
                    }
                    .consoleHelp("Saves a plan to \(store.catalog.portName(port)) on this burn. Compare other burns on the cards first.")
                    .buttonStyle(StationKeyStyle(primary: true))
                    .accessibilityIdentifier("flight.planOwed")
                } else if here, !missing.isEmpty {
                    Text("This plan doesn’t reach " + missing.map { store.catalog.portName($0) }.joined(separator: ", ")
                         + ". The freight stays signed and is still owed there.")
                        .font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                    Button("Add " + missing.map { store.catalog.portName($0) }.joined(separator: ", ") + " back") { addBack() }
                        .buttonStyle(StationKeyStyle(primary: true))
                        .disabled(store.state.orders.active != nil)
                        .accessibilityIdentifier("flight.addOwedBack")
                }
            }
            .padding(12)
            .background(PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("flight.owed")
            .confirmationDialog("Release \(releasing?.offer.lane.name ?? "")?", isPresented: Binding(
                get: { releasing != nil }, set: { if !$0 { releasing = nil } }
            ), titleVisibility: .visible, presenting: releasing) { lot in
                Button("Release without payment", role: .destructive) { release(lot) }
                Button("Keep it signed", role: .cancel) {}
            } message: { lot in
                Text("You give up \(lot.offer.lane.name). It pays nothing and can’t be signed again. The \(lot.basis.quantity) × \(store.catalog.good(lot.basis.commodity).lowercased()) stay aboard as your own cargo.")
            }
        }
        if unplanned, let suggested, let port = suggested.destination, port != owedPort {
            VStack(alignment: .leading, spacing: 7) {
                Text("No plan is saved. This route is a suggestion until you plan it.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                Button("Plan \(store.catalog.portName(port)) · \(suggested.burn.rawValue.capitalized)") { plan(suggested) }
                    .buttonStyle(StationKeyStyle(primary: owed.isEmpty))
                    .accessibilityIdentifier("flight.planSuggested")
            }
        }
    }
}
