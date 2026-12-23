import GameContent
import GameCore
import SwiftUI

/// The gate's suggested parties as a boarding decision: who they are,
/// where they go, what they pay, what it does to the plan and the terms.
/// Read-only: the keys call the same `dock.plan` requests as before.
@MainActor
enum BoardingDecision {
    static func dialog(dock: Dock, intent: CabinIntent) -> GameDialog {
        let catalog = dock.catalog
        let cabin = intent.cabin
        let conflict = cabin.flatMap { dock.cabinConflict($0, boarding: intent.boardingTime) }
        let destination = catalog.portName(intent.route)
        var actions: [GameDialogAction] = []
        if let cabin {
            actions.append(GameDialogAction(conflict == nil ? "Add \(cabin.seatLabel) and review" : "Review the conflict in Flight",
                                            id: "cabin.prompt.add", role: .primary,
                                            help: conflict == nil ? "Add them to the plan and open Flight. Nobody boards until you depart."
                                                : "Open Flight. Nothing is added until you choose there.") {
                dock.plan(intent.request)
            })
        }
        actions.append(GameDialogAction("Review plan without them", id: "cabin.prompt.skip",
                                        help: "Open Flight with the plan unchanged.") {
            dock.plan(PlannerIntent())
        })
        let reading = cabin.map { "Cabin \($0.seats)/\(dock.seats)" }
        return GameDialog(title(cabin, to: destination), department: "Passenger gate · \(catalog.portName(dock.port))",
                          reading: reading, message: cabin.map(parties), width: 660, identifier: "cabin.prompt",
                          actions: actions,
                          cancel: GameDialogCancel("Cancel", id: "cabin.prompt.cancel"))
            .hero { RouteHero(dock: dock, destination: intent.route) }
            .emblem { if let cabin { BoardingPortraits(parties: cabin.parties) } }
            .details { BoardingTerms(dock: dock, intent: intent, conflict: conflict) }
    }

    /// One line per party: name, trade, size and bags.
    static func parties(_ cabin: CabinReservation) -> String {
        cabin.parties.map { party in
            let role = PassengerProfile.all.first { $0.id == party.lead.id }?.role ?? party.lead.role
            let size = party.seats == 1 ? "travelling alone" : "party of \(party.seats)"
            let bags = party.baggage == 0 ? "carry-on only" : "bags take \(party.baggage) hold"
            return "\(party.lead.name) · \(role) · \(size) · \(bags)"
        }.joined(separator: "\n")
    }

    static func title(_ cabin: CabinReservation?, to port: String) -> String {
        guard let cabin else { return "Review the flight to \(port)?" }
        return cabin.parties.count == 1 ? "Add \(cabin.partyLabel) for \(port)?" : "Add \(cabin.parties.count) parties for \(port)?"
    }

    /// The fare as the plate shows it, and the early bonus when there is one.
    static func fare(_ cabin: CabinReservation) -> (base: String, bonus: String?) {
        (cabin.fare.credits,
         cabin.bonus > 0 ? "+\(cabin.bonus.credits) if you land by \(GameTimeText.stamp(cabin.priorityBy))" : nil)
    }

    /// What Add would do to the plan, from the same pure proposal Flight
    /// makes when the request arrives. Nothing is sent or saved here.
    static func impact(dock: Dock, intent: CabinIntent, conflict: String?) -> String {
        let catalog = dock.catalog
        let name = catalog.portName(intent.route)
        func route(_ ports: [StationID]) -> String { ports.map(catalog.portName).joined(separator: " → ") }
        if conflict != nil { return "Can’t join the planned leg to \(name) as it stands. Flight asks before changing any work." }
        guard let proposer = VoyageProposer(state: dock.state, catalog: catalog, planner: dock.store.transferPlanner) else {
            return "Flight shows the plan before anything changes."
        }
        let draft = dock.store.voyageDraft
        switch proposer.propose(intent.request, onto: draft) {
        case .unchanged:
            return "Flight opens your plan unchanged."
        case .applied(let itinerary):
            guard let draft, !draft.stops.isEmpty else { return "Starts a plan: " + route(itinerary.ports) + "." }
            // A route with no work is replaced, not extended.
            let dropped = draft.ports.filter { !itinerary.ports.contains($0) }
            if draft.origin != itinerary.origin {
                return "Replaces your route from \(catalog.portName(draft.origin)): " + route(itinerary.ports) + "."
            }
            if !dropped.isEmpty {
                return "Replaces your route to \(route(dropped.isEmpty ? draft.ports : dropped)): " + route(itinerary.ports) + "."
            }
            return "Joins your plan: " + route(itinerary.ports) + "."
        case .choose(let choice):
            let planned = route(choice.current.itinerary.ports)
            switch choice.kind {
            case .refused:
                // The proposer words its refusal as an answer; this is a preview.
                let why = (choice.reason ?? "this plan can’t take them.").replacingOccurrences(of: " Nothing was added.", with: "")
                return "Flight won’t add them: " + why
            case .stale:
                return "Your saved plan leaves from \(catalog.portName(choice.current.origin)). Flight asks before replacing it."
            case .sameStop:
                return "Your leg to \(name) already carries other work. Flight asks before replacing it."
            case .laterStop:
                return "\(name) is a later stop on \(planned). Flight asks where they fit."
            default:
                return "Your plan flies \(planned). Flight asks before moving or dropping any work."
            }
        }
    }
}

/// The destination through its port window, with the route across it.
private struct RouteHero: View {
    let dock: Dock
    let destination: StationID
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let catalog = dock.catalog
        let art = catalog.stations[destination]?.visualIdentity.backgroundAssetName
        ZStack(alignment: .bottomLeading) {
            if let art {
                // The port backdrops frame their view of the body in the
                // upper middle. Show that band, not the hangar floor.
                Image(art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(height: 300, alignment: .top)
                    .offset(y: -38)
                    .frame(height: 124, alignment: .top)
                    .clipped()
            } else {
                PortPalette.deepSteel.frame(height: 124)
            }
            LinearGradient(colors: [.clear, PortPalette.deepSteel.opacity(contrast == .increased ? 0.96 : 0.86)],
                           startPoint: .center, endPoint: .bottom)
            HStack(spacing: 8) {
                port(dock.port)
                Image(systemName: "arrow.right").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(PortPalette.keyLight)
                port(destination)
            }
            .padding(.horizontal, 20).padding(.bottom, 10)
        }
        .frame(height: 124)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Route \(catalog.portName(dock.port)) to \(catalog.portName(destination))")
    }

    private func port(_ id: StationID) -> some View {
        HStack(spacing: 6) {
            if let icon = dock.catalog.stations[id]?.visualIdentity.mapIconAssetName {
                Image(icon).resizable().interpolation(.none).scaledToFit().frame(width: 20, height: 20)
            }
            Text(dock.catalog.portName(id).uppercased())
                .font(.system(size: 13, weight: .bold, design: .monospaced)).tracking(1)
                .foregroundStyle(PortPalette.ink)
                .lineLimit(1)
        }
        .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
    }
}

/// The lead of each party, as the gate shows them.
private struct BoardingPortraits: View {
    let parties: [PassengerParty]

    var body: some View {
        let side: CGFloat = parties.count == 1 ? 88 : 56
        HStack(spacing: 6) {
            ForEach(parties.prefix(3)) { party in
                Group {
                    if let person = PassengerProfile.all.first(where: { $0.id == party.lead.id }) {
                        Image(person.art.rawValue).resizable().interpolation(.high).scaledToFill()
                    } else {
                        PortPalette.keyBase
                    }
                }
                .frame(width: side, height: side)
                .clipShape(ClippedPlate(cut: 6))
                .overlay { ClippedPlate(cut: 6).stroke(.white.opacity(0.28), lineWidth: 1) }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Who, what it pays, what it does to the plan and the boarding terms.
private struct BoardingTerms: View {
    let dock: Dock
    let intent: CabinIntent
    let conflict: String?
    /// The plan line, worked out again only when its inputs change, not on
    /// every tick of the clock.
    @State private var impact: String?
    @Environment(\.colorSchemeContrast) private var contrast

    private struct ImpactInputs: Equatable {
        let plan: VoyageDraft?
        /// The boarded hull, with its free cargo and signed freight.
        let ship: ShipState
        let intent: CabinIntent
        let conflict: String?
        let hour: Int64
    }

    var body: some View {
        let soft = contrast == .increased ? PortPalette.ink : PortPalette.secondaryInk
        VStack(alignment: .leading, spacing: 12) {
            if let cabin = intent.cabin {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 9) {
                    row("Fare") {
                        let fare = BoardingDecision.fare(cabin)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(fare.base)
                                .font(.system(size: 17, weight: .bold, design: .monospaced))
                                .foregroundStyle(PortPalette.keyLight)
                                .accessibilityIdentifier("cabin.prompt.fare")
                            Text(cabin.parties.count == 1 ? "base fare" : "base fares").foregroundStyle(soft)
                        }
                        if let bonus = fare.bonus { Text(bonus).foregroundStyle(soft) }
                    }
                    row("Plan") {
                        Text(impact ?? " ")
                            .foregroundStyle(PortPalette.ink)
                            .accessibilityIdentifier("cabin.prompt.impact")
                    }
                    row("Terms") {
                        Text(terms(cabin)).foregroundStyle(PortPalette.ink)
                    }
                }
                .font(.system(size: 13))
            }
            if let conflict {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                    Text("Conflict · \(conflict) Nothing is added: Flight asks whether to keep the plan or replace its work.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(PortPalette.warning)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay { ClippedPlate(cut: 5).stroke(PortPalette.warning.opacity(0.6), lineWidth: 1) }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("cabin.prompt.conflict")
            }
        }
        .onChange(of: inputs, initial: true) {
            impact = intent.cabin == nil ? nil : BoardingDecision.impact(dock: dock, intent: intent, conflict: conflict)
        }
    }

    private var inputs: ImpactInputs {
        ImpactInputs(plan: dock.store.voyageDraft, ship: dock.ship, intent: intent,
                     conflict: conflict, hour: dock.state.currentTime.elapsedSeconds / 3_600)
    }

    private func terms(_ cabin: CabinReservation) -> String {
        let boards = intent.boardingTime.map { "Boards at the next shift, \(GameTimeText.stamp($0))." } ?? "Boards when you depart."
        return "Not in your plan yet. \(boards) Paid on landing by \(GameTimeText.stamp(cabin.dueAt)); later, the fare goes back to them at no cost to you."
    }

    private func row(_ label: String, @ViewBuilder _ value: () -> some View) -> some View {
        GridRow {
            InstrumentLabel(label).gridColumnAlignment(.leading)
            VStack(alignment: .leading, spacing: 3) { value() }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
