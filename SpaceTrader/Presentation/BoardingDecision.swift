import GameContent
import GameCore
import SwiftUI

/// What Add leads to, resolved once from the engine's own pure proposal,
/// the same one Flight makes when the request arrives. The plate's plan
/// line and its primary key both read this one value.
enum BoardingOutlook: Equatable {
    /// Add starts a plan with them.
    case starts(route: [StationID])
    /// Add puts them in the plan, as it is or with a route that carried no
    /// work replaced (`replacing` names what goes).
    case adds(route: [StationID], replacing: Replaced?)
    /// Flight offers choices first; nothing changes until the captain picks.
    case options(VoyageChoice.Kind, plan: [StationID], origin: StationID)
    /// Flight shows why they can't join; nothing is added.
    case refused(String)
    /// They can't share the planned leg to their port as it stands.
    case conflict(String)
    /// Flight opens the plan as it is.
    case unchanged

    enum Replaced: Equatable {
        case planFrom(StationID)
        case stops([StationID])
    }

    /// What the outlook depends on. It is worked out again only when one of
    /// these changes, never on every tick of the clock.
    struct Inputs: Equatable {
        let plan: VoyageDraft?
        /// The boarded hull, with its free cargo and signed freight.
        let ship: ShipState
        let intent: CabinIntent
        let hour: Int64
        /// Why the planned leg to their port misses their shift. Its
        /// departure moves with the clock while the plan waits: nil until it
        /// crosses their shift, then a line that names it, which is cheap
        /// to resolve.
        let missedShift: String?

        @MainActor init(dock: Dock, intent: CabinIntent) {
            let plan = dock.store.voyageDraft
            self.plan = plan
            ship = dock.ship
            self.intent = intent
            hour = dock.state.currentTime.elapsedSeconds / 3_600
            missedShift = Self.missedShift(dock: dock, plan: plan, intent: intent)
        }

        /// The same check Cabin makes, reading the review Flight shares only
        /// when that leg leaves from here and can wait.
        @MainActor private static func missedShift(dock: Dock, plan: VoyageDraft?, intent: CabinIntent) -> String? {
            guard let plan, let cabin = intent.cabin, plan.origin == dock.port, let first = plan.first,
                  first.port == intent.route, plan.timing != .now || first.waitSeconds != 0 else { return nil }
            return VoyageProposer.shiftConflict(cabin, plan: plan, departs: dock.store.voyageReview()?.quote.stops.first?.leg?.departure,
                                               boarding: intent.boardingTime)
        }
    }

    @MainActor static func resolve(_ inputs: Inputs, dock: Dock) -> BoardingOutlook {
        let intent = inputs.intent
        // A missed shift: Flight can only keep the plan.
        if let why = inputs.missedShift { return .refused(why) }
        if let cabin = intent.cabin, let why = dock.cabinConflict(cabin, boarding: intent.boardingTime) { return .conflict(why) }
        guard let proposer = VoyageProposer(state: dock.state, catalog: dock.catalog, planner: dock.store.transferPlanner) else {
            return .unchanged
        }
        let draft = dock.store.voyageDraft
        switch proposer.propose(intent.request, onto: draft) {
        case .unchanged:
            return .unchanged
        case .applied(let itinerary):
            guard let draft, !draft.stops.isEmpty else { return .starts(route: itinerary.ports) }
            if draft.origin != itinerary.origin { return .adds(route: itinerary.ports, replacing: .planFrom(draft.origin)) }
            let dropped = draft.ports.filter { !itinerary.ports.contains($0) }
            return .adds(route: itinerary.ports, replacing: dropped.isEmpty ? nil : .stops(dropped))
        case .choose(let choice):
            // The proposer words a refusal as an answer; this is a preview.
            let why = choice.reason?.replacingOccurrences(of: " Nothing was added.", with: "")
            switch choice.kind {
            case .refused: return .refused(why ?? "This plan can’t take them.")
            case .conflict: return .conflict(why ?? "They can’t share the planned leg.")
            default: break
            }
            return .options(choice.kind, plan: choice.current.itinerary.ports, origin: choice.current.origin)
        }
    }

    /// The primary key: Add only when adding is what happens next. Before
    /// the outlook is known it promises nothing.
    static func key(_ outlook: BoardingOutlook?, cabin: CabinReservation) -> (title: String, help: String) {
        switch outlook {
        case .starts?, .adds?:
            ("Add \(cabin.seatLabel) and review", "Adds them to the plan and opens Flight. Nobody boards until you depart.")
        case .options?:
            ("Review route options", "Opens Flight to choose how they fit. The plan stays as it is until you choose.")
        case .conflict?:
            ("Review conflict", "Opens Flight to keep the plan or replace its work with them.")
        case .refused?:
            ("Review conflict", "Opens Flight. They aren’t added.")
        case .unchanged?:
            ("Review in Flight", "Opens Flight. The plan stays as it is.")
        case nil:
            ("Review in Flight", "Opens Flight.")
        }
    }

    /// The plan line.
    func summary(to destination: StationID, catalog: GameCatalog) -> String {
        func route(_ ports: [StationID]) -> String { ports.map(catalog.portName).joined(separator: " → ") }
        let name = catalog.portName(destination)
        switch self {
        case .starts(let ports):
            return "Starts a plan: \(route(ports))."
        case .adds(let ports, nil):
            return "Joins: \(route(ports))."
        case .adds(let ports, .planFrom(let origin)?):
            return "Replaces the plan from \(catalog.portName(origin)): \(route(ports))."
        case .adds(let ports, .stops(let dropped)?):
            return "Replaces the route to \(route(dropped)): \(route(ports))."
        case .options(let kind, let plan, let origin):
            switch kind {
            case .stale: return "Saved plan starts at \(catalog.portName(origin)). Flight asks before replacing it."
            case .sameStop: return "The leg to \(name) has other work. Flight asks before replacing it."
            case .laterStop: return "\(name) is a later stop on \(route(plan)). Flight asks where they board."
            case .destination: return "Plan flies \(route(plan)). Flight offers ways to add \(name)."
            default: return "Plan flies \(route(plan)). Flight asks before changing it."
            }
        case .refused(let why):
            return why
        case .conflict:
            return "Can’t share the planned leg to \(name)."
        case .unchanged:
            return "Plan stays as it is."
        }
    }
}

/// The gate's suggested parties as a boarding decision: who they are,
/// where they go, what they pay, what it does to the plan and the terms.
/// Read-only: the keys call the same `dock.plan` requests as before.
@MainActor
enum BoardingDecision {
    /// `outlook` is nil only for the moment before it is first resolved;
    /// the key then promises nothing.
    static func dialog(dock: Dock, intent: CabinIntent, outlook: BoardingOutlook?) -> GameDialog {
        let catalog = dock.catalog
        let cabin = intent.cabin
        let destination = catalog.portName(intent.route)
        var actions: [GameDialogAction] = []
        if let cabin {
            let key = BoardingOutlook.key(outlook, cabin: cabin)
            actions.append(GameDialogAction(key.title, id: "cabin.prompt.add", role: .primary, help: key.help) {
                dock.plan(intent.request)
            })
        }
        actions.append(GameDialogAction("Review plan without them", id: "cabin.prompt.skip",
                                        help: "Opens Flight with the plan as it is.") {
            dock.plan(PlannerIntent())
        })
        let reading = cabin.map { "Cabin \($0.seats)/\(dock.seats)" }
        return GameDialog(title(cabin, to: destination), department: "Passenger gate · \(catalog.portName(dock.port))",
                          reading: reading, message: cabin.map(parties), width: 660, identifier: "cabin.prompt",
                          actions: actions,
                          cancel: GameDialogCancel("Cancel", id: "cabin.prompt.cancel"))
            .hero { RouteHero(dock: dock, destination: intent.route) }
            .emblem { if let cabin { BoardingPortraits(parties: cabin.parties) } }
            .details { BoardingTerms(intent: intent, outlook: outlook, catalog: catalog) }
    }

    /// One line per party: trade, seats and bags, and the name when the
    /// title doesn't already give it.
    static func parties(_ cabin: CabinReservation) -> String {
        cabin.parties.map { party in
            let role = PassengerProfile.all.first { $0.id == party.lead.id }?.role ?? party.lead.role
            let size = party.seats == 1 ? "alone" : "party of \(party.seats)"
            let bags = party.baggage == 0 ? "carry-on" : "\(party.baggage) hold for bags"
            let line = "\(role) · \(size) · \(bags)"
            return cabin.parties.count == 1 ? line : "\(party.lead.name) · \(line)"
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

    /// When they board, the last departure they'll wait for, and when the
    /// fare is paid. A late landing pays nothing and costs nothing.
    static func terms(_ cabin: CabinReservation, boarding: GameTime?) -> String {
        let boards = boarding.map { "Boards at the next shift, \(GameTimeText.stamp($0))." } ?? "Boards when you depart."
        return "\(boards) Leave by \(GameTimeText.stamp(cabin.closesAt)). Paid on landing by \(GameTimeText.stamp(cabin.dueAt)); later, they ride free."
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

/// What it pays, what it does to the plan and the boarding terms.
private struct BoardingTerms: View {
    let intent: CabinIntent
    let outlook: BoardingOutlook?
    let catalog: GameCatalog
    @Environment(\.colorSchemeContrast) private var contrast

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
                        Text(outlook?.summary(to: intent.route, catalog: catalog) ?? " ")
                            .foregroundStyle(PortPalette.ink)
                            .accessibilityIdentifier("cabin.prompt.impact")
                    }
                    row("Terms") {
                        Text(BoardingDecision.terms(cabin, boarding: intent.boardingTime)).foregroundStyle(PortPalette.ink)
                    }
                }
                .font(.system(size: 13))
            }
            if case .conflict(let why) = outlook {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                    Text("Conflict · \(why) Nothing is added: Flight asks whether to keep the plan or replace its work.")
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
