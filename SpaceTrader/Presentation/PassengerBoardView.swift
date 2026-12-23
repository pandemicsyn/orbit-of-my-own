import GameContent
import GameCore
import OrbitalMechanics
import SwiftUI

/// "1 seat", "3 seats".
func seatCount(_ count: Int) -> String { count == 1 ? "1 seat" : "\(count) seats" }

extension CabinReservation {
    var seatLabel: String { seats == 1 ? "1 passenger" : "\(seats) passengers" }
    /// The party by its lead's name where there is one party: "Rafi
    /// Haddad" or "Rafi Haddad, party of 3". Several parties by count.
    var partyLabel: String {
        guard parties.count == 1, let party = parties.first else {
            return parties.isEmpty ? seatLabel : "\(parties.count) parties, \(seatCount(seats))"
        }
        return party.seats == 1 ? party.lead.name : "\(party.lead.name), party of \(party.seats)"
    }
    var baggageLabel: String { baggage == 0 ? "Carry-on only" : "\(baggage) hold for bags" }
}

struct PartyPortrait: View {
    let party: PassengerParty
    var side: CGFloat = 42

    var body: some View {
        Group {
            if let person = PassengerProfile.all.first(where: { $0.id == party.lead.id }) {
                Image(person.art.rawValue).resizable().interpolation(.high).scaledToFill()
            } else {
                Image(systemName: "person.crop.square").resizable().scaledToFit()
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(PortPalette.ink.opacity(0.16)))
        .accessibilityHidden(true)
    }
}

/// One lamp per physical seat. A narrow aisle separates banks of four.
struct CabinLights: View {
    let filled: Int
    let seats: Int
    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<seats, id: \.self) { i in
                let lit = i < filled
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: lit ? [PortPalette.keyLight, PortPalette.brass] :
                            [PortPalette.keyBase, PortPalette.deepSteel], startPoint: .top, endPoint: .bottom))
                    .frame(width: 8, height: 13)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(lit ? PortPalette.keyLight : PortPalette.emptyMeter))
                    .shadow(color: lit ? PortPalette.brass.opacity(0.28) : .clear, radius: 3)
                    .padding(.leading, i > 0 && i.isMultiple(of: 4) ? 4 : 0)
            }
        }
        .accessibilityLabel("\(filled) of \(seatCount(seats)) booked")
    }
}

/// Port control reads the selected parties without owning the booking.
/// No clock, price, or second mutable list lives in the radio panel.
struct CabinSelectionKey: PreferenceKey {
    static let defaultValue: CabinIntent? = nil
    static func reduce(value: inout CabinIntent?, nextValue: () -> CabinIntent?) { value = nextValue() }
}

/// What Cabin shows right now: the route, the parties, the shift and the
/// burn, and whether the captain picked them or the gate suggested them.
/// Review flight, the Flight key and ⌘5 all act on this one value.
struct CabinIntent: Equatable {
    var route: StationID
    var cabin: CabinReservation?
    var boardingTime: GameTime?
    var burn: BurnProfile
    /// The captain toggled a party or cleared the cabin. Otherwise the
    /// parties are the gate's suggestion and join the plan only when the
    /// captain confirms them.
    var picked: Bool
    /// The engine can quote a flight for these parties. Review flight is
    /// disabled otherwise, and the Flight key opens the plan unchanged.
    var flyable = true
    /// The plans' revision when a pick was remembered.
    var planVersion: Int?

    /// What Cabin keeps of this value: the captain's own pick or clear,
    /// never the plan's parties or the gate's suggestion.
    func remembered(plan: VoyageDraft?) -> CabinIntent? {
        guard picked, cabin == nil || cabin != plan?.firstLegCabin else { return nil }
        var kept = self
        kept.planVersion = plan?.revision ?? 0
        return kept
    }

    /// A remembered pick returns only while no plan changed since, so
    /// parties never come back after the plan took or dropped them
    /// elsewhere. A clear always returns: it adds nothing.
    func restorable(plan: VoyageDraft?) -> Bool {
        cabin == nil || planVersion == (plan?.revision ?? 0)
    }

    var request: PlannerIntent {
        var request = PlannerIntent(destination: route, burn: burn)
        request.cabin = cabin
        request.boardingTime = boardingTime
        return request
    }
}

extension Dock {
    var cabinSelection: CabinReservation? { cabinIntent?.cabin }

    /// The parties on screen are the plan's own, at the same shift.
    func inPlan(_ intent: CabinIntent) -> Bool {
        guard let draft = store.voyageDraft, let cabin = intent.cabin, draft.firstLegCabin == cabin else { return false }
        if case .at(let time) = draft.timing { return intent.boardingTime == time }
        return intent.boardingTime == nil
    }

    /// Why these parties can't join the planned leg to their port: a
    /// charter, too many seats, too many bags, or a shift the planned
    /// departure misses. Nil when they can, or no leg goes there.
    func cabinConflict(_ cabin: CabinReservation, boarding: GameTime?) -> String? {
        guard let draft = store.voyageDraft, draft.origin == port, var stop = draft.first, stop.port == cabin.destination else { return nil }
        if !stop.jobs.isEmpty {
            stop.cabin = cabin
            if let proposer = VoyageProposer(state: state, catalog: catalog, planner: store.transferPlanner),
               let why = proposer.manifestConflict(stop, from: port) {
                return why
            }
        }
        return VoyageProposer.shiftConflict(cabin, plan: draft, departs: store.voyageReview()?.quote.stops.first?.leg?.departure,
                                            boarding: boarding)
    }

    /// Open the plan from Cabin. Parties the captain picked join it, the
    /// same as any desk's request. A suggestion asks first. With nothing
    /// selected, or the plan's own parties, the plan opens unchanged.
    func openPlan(from intent: CabinIntent?, ask: (CabinIntent) -> Void) {
        guard let intent, intent.cabin?.origin == port, intent.flyable, !inPlan(intent) else { return plan(PlannerIntent()) }
        if intent.picked { plan(intent.request) } else { ask(intent) }
    }
}

/// The one question for an untouched suggestion, asked the same way by
/// Review flight and the Flight key: a boarding decision over the dock.
struct CabinSuggestionPrompt: ViewModifier {
    let dock: Dock
    @Binding var asking: CabinIntent?
    /// What Add leads to, resolved once per change of plan, hull, request
    /// or game hour. The plan line and the primary key share it.
    @State private var outlook: (inputs: BoardingOutlook.Inputs, value: BoardingOutlook)?

    func body(content: Content) -> some View {
        let inputs = asking.map { BoardingOutlook.Inputs(dock: dock, intent: $0) }
        // The same request keeps its outlook while a change is resolved.
        let resolved = outlook.flatMap { $0.inputs.intent == inputs?.intent ? $0.value : nil }
        content.gameDialog(item: $asking) { intent in
            BoardingDecision.dialog(dock: dock, intent: intent, outlook: resolved)
        }
        .onChange(of: inputs, initial: true) {
            outlook = inputs.map { ($0, BoardingOutlook.resolve($0, dock: dock)) }
        }
    }
}

struct PassengerBoardView: View {
    let dock: Dock
    @Environment(\.consoleSound) private var console
    /// False while anything holds the desk: a plate or workspace over it,
    /// such as the boarding question from Review flight or the Flight key,
    /// or a screen covering it.
    @Environment(\.isEnabled) private var enabled
    /// False while a screen such as Flight covers the desk.
    @Environment(\.gameSurfaceActive) private var surface
    @State private var destination: StationID?
    /// The top route a wide desk showed, with nothing chosen, when a plate
    /// opened over it: kept on screen at any width until the plate closes.
    @State private var held: StationID?

    /// Open on the route of the parties in the voyage plan, or the last
    /// group this window picked, so a trip to another tab loses nothing.
    init(dock: Dock) {
        self.dock = dock
        if let planned = dock.store.voyageDraft?.firstLegCabin, planned.origin == dock.port {
            _destination = State(initialValue: planned.destination)
        } else if let shown = dock.cabinIntent, shown.picked {
            _destination = State(initialValue: shown.route)
        }
    }

    var body: some View {
        let desk = dock.desk.passengers
        let routes = dock.desk.departures
        let chosen = routes.first { $0.id == destination }
        let kept = chosen == nil ? routes.first { $0.id == held } : nil
        let selected = chosen ?? kept ?? routes.first
        let compact = dock.compact
        let showsDetail = !compact || chosen != nil || kept != nil
        GeometryReader { bounds in
            if let selected {
                // Both widths share one tree, so a resize moves the panes
                // instead of rebuilding the booking: its parties, shift and
                // any question it asked stay put.
                let layout = compact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                layout {
                    if !compact || !showsDetail {
                        routesList(routes, active: compact ? nil : selected.id)
                            .frame(width: compact ? nil : max(238, min(390, bounds.size.width * 0.319)))
                    }
                    if !compact {
                        Rectangle().fill(PortPalette.seam).frame(width: 1)
                    }
                    if showsDetail {
                        detail(selected, desk: desk)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                VStack(spacing: 14) {
                    Label("No departures", systemImage: "person.2.slash").font(.headline)
                    Text("This ship has no scheduled passenger service here. Check Jobs for other work.")
                        .foregroundStyle(PortPalette.secondaryInk)
                    Button("Browse jobs") { dock.show(.jobs) }.buttonStyle(StationKeyStyle(expand: false))
                }
                .multilineTextAlignment(.center).padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: enabled) { _, enabled in
            guard enabled else {
                if chosen == nil, !compact, surface { held = selected?.id }
                return
            }
            // The plate closes onto the booking it covered. A narrow desk now
            // shows it as the open route, with its Back key; a wide desk goes
            // on following the top route unless the ranking moved meanwhile.
            if let kept, compact || kept.id != routes.first?.id { destination = kept.id }
            held = nil
        }
        // A covered desk is left, not answered: it returns as it was before.
        .onChange(of: surface) { if !surface { held = nil } }
    }

    private func routesList(_ routes: [PassengerDeparture], active: StationID?) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("DEPARTURES").font(.system(size: 12, weight: .bold, design: .monospaced))
                Spacer(minLength: 6)
                Text(dock.catalog.portName(dock.port)).font(.caption.bold()).foregroundStyle(PortPalette.brass)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 15).frame(height: 34)
            .foregroundStyle(PortPalette.secondaryInk)
            DockRule()
            WorkPane {
                VStack(spacing: 0) {
                    VoyagePlanStrip(dock: dock)
                    ForEach(routes) { route in
                        let best = route.best
                        Button {
                            console()
                            destination = route.id
                        } label: {
                            HStack(spacing: 10) {
                                if let icon = dock.catalog.stations[route.id]?.visualIdentity.mapIconAssetName {
                                    Image(icon).resizable().interpolation(.none).scaledToFit()
                                        .frame(width: 36, height: 36)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(dock.catalog.portName(route.id)).font(.headline)
                                        Spacer(minLength: 2)
                                        if let best {
                                            Text(best.forecast.net.netText)
                                                .foregroundStyle(best.forecast.net.netColor)
                                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                        }
                                    }
                                    HStack(spacing: 4) {
                                        Text(route.offer.route.service == .local ? "Local" : "Long range")
                                        if let best, let cabin = best.cabin {
                                            Text("· \(cabin.seats)/\(dock.seats) · \(best.waitSeconds > 0 ? "Next shift" : "Now")")
                                        } else {
                                            Text(route.offer.parties.allSatisfy { $0.seats > dock.seats } ? "· Larger cabin needed" : "· Check range")
                                        }
                                    }.font(.caption).foregroundStyle(PortPalette.secondaryInk)
                                }
                                if dock.compact { Image(systemName: "chevron.right").font(.caption) }
                            }
                            .lineLimit(1).minimumScaleFactor(0.78)
                            .padding(.horizontal, 13)
                            .frame(minHeight: dock.layout.extended ? 80 : 63)
                            .modifier(SelectionRow(selected: active == route.id))
                        }
                        .buttonStyle(.console)
                        .accessibilityAddTraits(active == route.id ? .isSelected : [])
                        .accessibilityIdentifier("cabin.route." + route.id.rawValue)
                    }
                    Text("Ranked by net per day after fuel and bonuses.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 7)
                }
            }
        }
    }

    private func detail(_ route: PassengerDeparture, desk: PassengerDesk) -> some View {
        BookingPanel(dock: dock, desk: desk, route: route) {
            console()
            held = nil
            destination = nil
        }
        .id(SelectionKey(destination: route.id, postedAt: route.offer.postedAt))
        .background(PortPalette.instrument)
    }

    private struct SelectionKey: Hashable {
        let destination: StationID
        let postedAt: GameTime
    }
}

private struct BookingPanel: View {
    let dock: Dock
    let desk: PassengerDesk
    let route: PassengerDeparture
    let back: () -> Void
    @Environment(\.consoleSound) private var console
    @State private var later: Bool
    @State private var selection: Set<Int>
    /// The captain chose these parties, or cleared them. False while the
    /// gate's suggestion is untouched.
    @State private var picked: Bool
    @State private var asking: CabinIntent?
    /// Why the last tap changed nothing in the plan.
    @State private var refused: String?

    init(dock: Dock, desk: PassengerDesk, route: PassengerDeparture, back: @escaping () -> Void) {
        self.dock = dock
        self.desk = desk
        self.route = route
        self.back = back
        // The plan wins over this window's own pick, which wins over the
        // gate's suggestion. A group whose terms changed isn't restored. A
        // cabin the captain cleared stays clear.
        let draft = dock.store.voyageDraft
        let pick = dock.cabinPicks[route.id].flatMap { $0.restorable(plan: draft) ? $0 : nil }
        let candidates = [draft?.firstLegCabin, pick?.cabin].compactMap { $0 }
        let previous = candidates.first { $0.origin == dock.port && $0.destination == route.id && $0 == route.offer.reserving($0.partyIDs) }
        if let previous {
            var shift = false
            if previous == draft?.firstLegCabin, case .at = draft?.timing { shift = true }
            if previous == pick?.cabin, pick?.boardingTime != nil { shift = true }
            _later = State(initialValue: shift || previous.readyAt > dock.state.currentTime)
            _selection = State(initialValue: previous.partyIDs)
            _picked = State(initialValue: true)
        } else if let pick, pick.cabin == nil {
            _later = State(initialValue: pick.boardingTime != nil)
            _selection = State(initialValue: [])
            _picked = State(initialValue: true)
        } else {
            _later = State(initialValue: (route.best?.waitSeconds ?? 0) > 0)
            _selection = State(initialValue: route.best?.cabin?.partyIDs ?? [])
            _picked = State(initialValue: false)
        }
    }

    private var intent: CabinIntent {
        CabinIntent(route: route.id, cabin: selected, boardingTime: later ? offer.nextShift : nil,
                    burn: plan?.forecast.quote.burnProfile ?? .economy, picked: picked, flyable: plan != nil)
    }

    private var request: PlannerIntent { intent.request }

    /// A pick joins the shared plan when it adds to it or edits the same
    /// group. If it would move or drop other work, it waits in this window
    /// until the captain reviews the choice in Flight.
    /// `shown` is the booking this window showed before the tap.
    private func commit(was shown: CabinReservation?) {
        guard dock.state.player.activeShip != nil else { return }
        refused = nil
        if selected == nil {
            guard let shown, shown.destination == route.id, let draft = dock.store.voyageDraft,
                  draft.origin == dock.port, draft.first?.port == route.id, draft.firstLegCabin != nil else { return }
            // Only a booking this window showed is taken off: the plan's
            // own, or the plan's within a larger pick still waiting in Flight.
            guard let booked = draft.firstLegCabin, booked.partyIDs.isSubset(of: shown.partyIDs) else {
                refused = "The plan’s booking changed in another window. Nothing was removed. Check it again."
                return
            }
            refused = dock.store.editVoyage(from: draft) { try $0.updateFirst { $0.cabin = nil } }.refusal
            return
        }
        // A pick that would move or drop work waits for the captain in
        // Flight; one the plan can't take at all says why here.
        if let choice = dock.store.proposeVoyage(request), choice.kind == .refused { refused = choice.reason }
    }

    /// Why these parties can't share the planned job's crossing, from the
    /// engine's structural check: a charter, seats, service or bag room.
    private var jobConflict: String? {
        guard let selected else { return nil }
        return dock.cabinConflict(selected, boarding: later ? offer.nextShift : nil)
    }

    private var offer: PassengerOffer { route.offer }
    private var departure: GameTime { later ? offer.nextShift : dock.state.currentTime }
    private var room: Int { dock.state.passengerBaggageLimit(at: departure, catalog: dock.catalog) }
    private var selected: CabinReservation? { offer.reserving(selection) }
    private var slim: Bool { dock.layout.workHeight < 355 && !dock.compact }
    private var plan: LoadPlan? {
        guard let selected else { return nil }
        let suggestion = later ? route.nextShift : route.now
        if suggestion?.cabin == selected { return suggestion }
        return desk.best(for: selected, at: departure)
    }

    var body: some View {
        let estimate = plan
        VStack(spacing: 0) {
            if dock.compact {
                HStack {
                    PanelBack(label: "Routes", action: back)
                    Spacer()
                    Text(dock.catalog.portName(route.id)).bold()
                }.padding(.horizontal, 14)
            }
            HStack(spacing: 7) {
                comparison(wait: false, plan: route.now)
                comparison(wait: true, plan: route.nextShift)
            }
            .padding(.horizontal, 12).padding(.vertical, slim ? 6 : 10)
            DockRule()
            WorkPane {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(offer.parties) { party in
                        partyButton(party)
                        DockRule()
                    }
                    if let estimate, dock.layout.extended || dock.compact {
                        let quote = estimate.forecast.quote
                        let arrival = GameTime(elapsedSeconds: quote.arrivalElapsedSeconds)
                        HStack(spacing: 7) {
                            Label(GameTimeText.interval(quote.flightDurationSeconds), systemImage: "clock")
                            Spacer()
                            Label("\(quote.fuelRequired) fuel", systemImage: "fuelpump")
                            Spacer()
                            Text(arrival <= offer.priorityBy ? "Early bonus" : "Base fare")
                                .foregroundStyle(arrival <= offer.priorityBy ? PortPalette.good : PortPalette.secondaryInk)
                        }
                        .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(PortPalette.secondaryInk)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        DockRule()
                    }
                    if let refused {
                        note(refused, color: PortPalette.warning).accessibilityIdentifier("cabin.refused")
                    } else if let issue = jobConflict {
                        note(issue, color: PortPalette.warning)
                    } else if !offer.parties.contains(where: { $0.canBoard(at: departure) }) {
                        note("Nobody is ready to leave. Check the other shift or fly without passengers.", color: PortPalette.keyLight)
                    } else if room < desk.hold {
                        note("Dock strike · only one unit of checked luggage can board.", color: PortPalette.warning)
                    } else if let news = offer.news {
                        note("Extra demand · " + news, color: PortPalette.keyLight)
                    } else if dock.layout.extended || dock.compact {
                        note("Tap a party to add or remove the whole group. Choose a departure to restore suggested bookings. Bags share the cargo hold.")
                    }
                }
            }
            footer(estimate)
        }
        .preference(key: CabinSelectionKey.self, value: intent)
        .modifier(CabinSuggestionPrompt(dock: dock, asking: $asking))
    }

    private func comparison(wait: Bool, plan: LoadPlan?) -> some View {
        let active = later == wait
        let edited = active && (plan?.cabin?.partyIDs ?? []) != selection
        return Button {
            console()
            // Comparing shifts never changes the plan. Toggle a party or
            // review the flight to put this group in the plan.
            later = wait
            selection = plan?.cabin?.partyIDs ?? []
            picked = false
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(wait ? "Next shift" : "Leave now").font(.subheadline.weight(.semibold))
                    if wait {
                        Text("+" + GameTimeText.interval(offer.nextShift.elapsedSeconds - dock.state.currentTime.elapsedSeconds))
                            .font(.caption.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Spacer(minLength: 1)
                    if active { Image(systemName: edited ? "arrow.counterclockwise" : "checkmark").font(.caption.bold()) }
                }
                if let plan, let booking = plan.cabin {
                    HStack(spacing: 5) {
                        Text(edited ? "Restore" : "\(booking.seats)/\(seatCount(desk.capacity))")
                        Text(plan.forecast.net.netText).bold().foregroundStyle(plan.forecast.net.netColor)
                    }.font(.system(size: 13, design: .monospaced))
                } else {
                    let time = wait ? offer.nextShift : dock.state.currentTime
                    let ready = offer.parties.filter { $0.canBoard(at: time) }
                    let available = dock.state.passengerBaggageLimit(at: time, catalog: dock.catalog)
                    let noSpace = ready.allSatisfy { $0.seats > desk.capacity || $0.baggage > available }
                    Text(ready.isEmpty ? "No passengers" : noSpace ? "No group fits" : "No flight in range")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.74)
            .padding(.horizontal, 10).padding(.vertical, slim ? 5 : 8)
            .foregroundStyle(active ? PortPalette.keyLight : PortPalette.ink)
            .background(active ? PortPalette.selected : PortPalette.deepSteel, in: ClippedPlate())
            .overlay(ClippedPlate().stroke(active ? PortPalette.brass : PortPalette.seam, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityAddTraits(active ? .isSelected : [])
        .consoleHelp(edited ? "Restore the suggested groups for this departure" : "Select the suggested groups for this departure")
        .accessibilityIdentifier(wait ? "cabin.next" : "cabin.now")
    }

    private func partyButton(_ party: PassengerParty) -> some View {
        let included = selection.contains(party.id)
        let ready = party.canBoard(at: departure)
        let seats = (selected?.seats ?? 0) + party.seats
        let bags = (selected?.baggage ?? 0) + party.baggage
        let fits = seats <= desk.capacity && bags <= room
        let available = ready && (included || fits)
        let size = party.seats > 1 ? " +\(party.seats - 1)" : ""
        let status: String
        if !ready { status = party.readyAt > departure ? "Next shift" : "Left at shift change" }
        else if !included && !fits { status = seats > desk.capacity ? "Needs \(seatCount(party.seats))" : "Needs \(party.baggage) hold" }
        else if party.boardBy < offer.nextShift { status = "Now only" }
        else { status = party.purpose }
        return Button {
            console()
            let shown = selected
            if included { selection.remove(party.id) } else { selection.insert(party.id) }
            picked = true
            commit(was: shown)
        } label: {
            HStack(spacing: slim ? 8 : 11) {
                Image(systemName: included ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(included ? PortPalette.good : PortPalette.secondaryInk)
                PartyPortrait(party: party, side: slim ? 35 : dock.layout.extended ? 54 : 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(party.lead.name + size).font(.system(size: 15, weight: .semibold))
                    Text(status).font(.caption)
                        .foregroundStyle(status == party.purpose ? PortPalette.secondaryInk : PortPalette.keyLight)
                }
                Spacer(minLength: 2)
                if !dock.compact {
                    Label("\(party.seats)", systemImage: "person.fill").frame(width: 40)
                    Label("\(party.baggage)", systemImage: "suitcase.fill").frame(width: 40)
                }
                VStack(alignment: .trailing, spacing: 3) {
                    Text(party.fare.credits).font(.system(size: 14, weight: .semibold, design: .monospaced))
                    if dock.compact {
                        Label("\(party.baggage) hold", systemImage: "suitcase.fill")
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    } else {
                        Text("+\(party.bonus) early").font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                }
            }
            .lineLimit(1).minimumScaleFactor(0.78).font(.callout)
            .padding(.horizontal, 14).padding(.vertical, slim ? 6 : 8)
            .background(included ? PortPalette.selected.opacity(0.32) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.console).disabled(!available)
        .accessibilityLabel("\(party.lead.name), \(status), \(seatCount(party.seats)), \(party.baggage) hold, \(party.fare.credits) base fare")
        .accessibilityAddTraits(included ? .isSelected : [])
        .accessibilityIdentifier("cabin.party.\(party.id)")
        .consoleHelp("Change who travels together on this flight. Bookings are confirmed at departure.")
    }

    private func note(_ text: String, color: Color = PortPalette.secondaryInk) -> some View {
        Text(text).font(.caption).foregroundStyle(color)
            .padding(.horizontal, 14).padding(.vertical, 10).fixedSize(horizontal: false, vertical: true)
    }

    private func footer(_ plan: LoadPlan?) -> some View {
        let filled = selected?.seats ?? 0
        let active = dock.state.orders.active != nil
        return VStack(spacing: 7) {
            HStack {
                CabinLights(filled: filled, seats: desk.capacity)
                Text("\(filled)/\(seatCount(desk.capacity))")
                Spacer(minLength: 5)
                Text("\(selected?.baggage ?? 0)/\(room) hold for bags")
                if !selection.isEmpty {
                    Button {
                        console()
                        let shown = selected
                        selection.removeAll()
                        picked = true
                        commit(was: shown)
                    } label: {
                        Text("Clear").font(.caption.bold()).padding(.horizontal, 4)
                            .foregroundStyle(PortPalette.keyLight).contentShape(Rectangle().inset(by: -6))
                    }
                    .buttonStyle(.console).accessibilityLabel("Clear all passengers")
                    .accessibilityIdentifier("cabin.clear")
                    .consoleHelp("Remove the selected parties from your voyage plan.")
                }
            }.font(.caption.monospacedDigit()).foregroundStyle(PortPalette.secondaryInk)
            HStack(spacing: 10) {
                let estimate = selected.flatMap { dock.store.combinedEstimate(with: $0, departing: later ? offer.nextShift : nil) }
                if plan != nil, case .planLeg? = estimate {
                    // The plan's leg carries more than this crossing prices:
                    // no stand-alone figure stands in for it.
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Joins your plan’s leg").font(.callout.bold()).foregroundStyle(PortPalette.keyLight)
                        Text("Review flight for the leg’s net").font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    .help("Your plan’s first leg here carries other work or leaves after a wait or at a set time. Only the plan’s own quote prices the party with it.")
                    .accessibilityIdentifier("cabin.planLegNet")
                } else if plan != nil, case .conflict(let why)? = estimate {
                    Label(why, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(PortPalette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cabin.planLegConflict")
                } else if let plan, case .together(let job, let together)? = estimate {
                    // One crossing pays the job and the fares together.
                    VStack(alignment: .leading, spacing: 1) {
                        Text(together.forecast.net.netText + " with job")
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(together.forecast.net.netColor)
                        Text("Passengers alone \(plan.forecast.net.netText)").font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    .help("\(job.lane.name) and these passengers on one crossing, against the passengers flying alone.")
                    .accessibilityIdentifier("cabin.combinedNet")
                } else if let plan {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(plan.forecast.net.netText + " net")
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundStyle(plan.forecast.net.netColor)
                        Text(plan.forecast.ratePerDay.rateText).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                } else {
                    Text(selection.isEmpty ? "Select a party" : "Try a smaller group or a different route")
                        .font(.callout).foregroundStyle(PortPalette.keyLight)
                }
                if selected != nil {
                    let inPlan = dock.inPlan(intent)
                    Text(inPlan ? "In plan" : picked ? "Not in plan" : "Suggested")
                        .font(.caption.bold())
                        .foregroundStyle(inPlan ? PortPalette.good : PortPalette.keyLight)
                        .help(inPlan ? "These parties are in your voyage plan. They board only when you depart."
                              : picked ? "Your plan has other work. Review flight to choose how to combine or replace it."
                              : "The gate’s suggestion. Tap a party to pick it, or review the flight and confirm adding them.")
                        .accessibilityIdentifier("cabin.planState")
                }
                Spacer(minLength: 0)
                if selection.isEmpty {
                    Button("Fly without passengers") { dock.plan(PlannerIntent(destination: route.id)) }
                        .buttonStyle(StationKeyStyle(expand: false)).disabled(active)
                        .accessibilityIdentifier("cabin.reposition")
                        .consoleHelp("Compare the route with no passengers booked.")
                } else {
                    Button {
                        // The same step as the station's Flight key and ⌘5.
                        dock.openPlan(from: intent) { asking = $0 }
                    } label: {
                        Label(active ? "On orders" : "Review flight", systemImage: "arrow.up.right")
                    }
                    .buttonStyle(StationKeyStyle(primary: true, expand: false)).disabled(plan == nil || active)
                    .accessibilityIdentifier("cabin.review")
                    .consoleHelp("Review fares, baggage and fuel before departure.")
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(0.78)
        .padding(.horizontal, 14).padding(.vertical, slim ? 7 : 10)
        .background(PortPalette.deepSteel)
        .overlay(alignment: .top) { DockRule() }
    }
}

/// Passenger ships get an earning lead at port. In Cabin this becomes a
/// readout of the groups the captain actually selected, before fuel.
struct CabinDispatch: View {
    let dock: Dock
    let booking: CabinReservation?
    let condensed: Bool
    var suggestion: LoadPlan?

    var body: some View {
        let short = dock.compact || condensed
        VStack(alignment: .leading, spacing: short ? 6 : 10) {
            if let booking, booking.origin == dock.port {
                HStack(spacing: 6) {
                    Text("\(booking.seatLabel) → \(dock.catalog.portName(booking.destination))")
                        .font(.system(size: short ? 15 : 18, weight: .bold))
                    Spacer(minLength: 0)
                    Text(booking.fare.credits).font(.system(size: short ? 14 : 16, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.keyLight)
                }
                .lineLimit(1).minimumScaleFactor(0.74)
                if let suggestion {
                    Text("\(suggestion.waitSeconds == 0 ? "Ready now" : "Next shift") · \(booking.baggageLabel)")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                    Button { dock.show(.cabin) } label: {
                        HStack {
                            Text("Review groups")
                            Spacer(minLength: 4)
                            Text(suggestion.forecast.net.netText + " net").foregroundStyle(PortPalette.good)
                            Image(systemName: "chevron.right").font(.caption.bold())
                        }.padding(.horizontal, 7).lineLimit(1).minimumScaleFactor(0.78)
                    }
                    .buttonStyle(StationKeyStyle(height: short ? 36 : 44))
                    .accessibilityIdentifier("dock.passengers")
                } else {
                    AccountLine("Board by", GameTimeText.stamp(booking.closesAt))
                    AccountLine("Bonus by " + GameTimeText.day(booking.priorityBy), booking.bonus.netText, color: PortPalette.good)
                    AccountLine("Connect by", GameTimeText.stamp(booking.dueAt))
                }
            } else {
                Label("Passenger service", systemImage: "person.2.fill").font(.headline)
                Text("Select a group to see its boarding deadline and early arrival bonus.")
                    .font(.callout).foregroundStyle(PortPalette.secondaryInk)
            }
        }
    }
}
