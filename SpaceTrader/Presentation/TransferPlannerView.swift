import GameCore
import OrbitalMechanics
import SwiftUI

@MainActor
struct TransferPlannerView: View {
    @AppStorage("showJupiterTrojans") private var trojans = true
    @Environment(\.openBelt) private var openBelt
    let store: GameStore
    @Bindable var navigation: GameNavigation
    let goBack: () -> Void
    let returnTo: String

    init(store: GameStore, navigation: GameNavigation, returnTo: String = "Market", goBack: @escaping () -> Void) {
        self.store = store
        self.navigation = navigation
        self.goBack = goBack
        self.returnTo = returnTo
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openOrders) private var openOrders
    @Environment(\.consoleSound) private var console
    @State private var preview: FlightPreview?
    @State private var feedback: GameFeedback?
    /// A route offered while the hull has no plan. Never saved until the
    /// captain plans it: a cleared plan stays cleared.
    @State private var suggested: PlannerIntent?
    /// A chart pick that would leave signed work or planned stops behind.
    @State private var detour: FlightDetour?
    /// Add back, held for confirmation when it would cost a backup load.
    @State private var addBack: (from: VoyageDraft, next: VoyageDraft, message: String)?
    /// Signed freight the captain asked to give up, awaiting confirmation.
    @State private var releasing: Consignment?

    // Everything the captain chose lives in the saved plan. Only the frozen
    // preview, the unsaved suggestion and the last result belong here.
    private var draft: VoyageDraft? { store.voyageDraft }
    /// The boarded hull and its plan as drawn now. A control keeps the
    /// value it was drawn with and acts only while it still holds.
    private var shownNow: PlanShown { PlanShown(ship: store.state.player.activeShip, draft: draft) }
    private var review: VoyageReview? { store.voyageReview() }
    private var here: Bool { draft?.origin == store.state.player.currentStation }
    /// Docked with no plan: the chart offers a route, unsaved.
    private var unplanned: Bool { draft == nil && store.state.player.currentStation != nil && !store.state.isTravelling }
    private var destination: StationID? {
        if here { return draft?.destination }
        return unplanned ? suggested?.destination : nil
    }
    private var burnProfile: BurnProfile { here ? draft?.burn ?? .economy : suggested?.burn ?? .economy }
    private var preferWindow: Bool { here ? draft?.timing == .window : suggested?.preferWindow == true }
    /// The first leg's direct contract on the terms the captain planned,
    /// only while those terms can still be signed. Closed or changed work
    /// never lends its deadlines or pay to the burn comparison.
    private var offer: FreightOffer? {
        guard here, let planned = draft?.first?.offer else { return nil }
        let status = review?.jobs.first { $0.id == planned.id }?.status
        return status?.blocksDeparture == true ? nil : planned
    }
    /// Public parties on the first leg. With a job too, both fly on one
    /// crossing and the cargo desk shows the passengers beside the job.
    private var cabin: CabinReservation? {
        guard here, let planned = draft?.firstLegCabin else { return nil }
        return review?.party?.status.blocksDeparture == true ? nil : planned
    }
    private var goods: [PurchaseLimit] { here ? draft?.goods ?? [] : [] }

    /// The plan's first leg exactly as the engine quotes it for approval.
    private var planLeg: PlanLeg? { here ? review?.quote.stops.first.map(PlanLeg.init) : nil }

    /// The plan's first leg on another burn: the same plan with only the
    /// burn changed. Frozen while a preview plays.
    private func leg(_ burn: BurnProfile) -> PlanLeg? {
        if let preview { return preview.comparison?.legs[burn] }
        guard here, let draft else { return nil }
        if burn == draft.burn { return planLeg }
        return store.forecasts.firstLeg(of: draft.itinerary) { $0.burn = burn }
    }

    /// The plan's first leg if it waited for the next efficient window.
    private var windowLeg: PlanLeg? {
        guard here, var draft, draft.timing != .window, draft.firstLegCabin == nil,
              (try? draft.setTiming(.window)) != nil else { return nil }
        return store.forecasts.firstLeg(of: draft.itinerary)
    }

    /// Change the first leg of the saved plan, as this view showed it at
    /// `shown`. A refusal is shown; returns whether the edit was saved.
    @discardableResult
    private func editFirst(_ shown: PlanShown, _ change: @escaping (inout ItineraryStop) -> Void) -> Bool {
        guard isShown(shown), let draft = shown.draft else { return false }
        let result = store.editVoyage(from: draft) { try $0.updateFirst(change) }
        report(result)
        return result.wasAccepted
    }

    static let stale = "The plan changed in another window or after a flight. Nothing was changed. Review it again."

    /// Whether the saved plan is still the one a button or confirmation was
    /// made from (`shown`: the boarded hull and its plan, or no plan). If
    /// either changed since, nothing
    /// is changed and the view says why.
    private func isShown(_ shown: PlanShown) -> Bool {
        guard shownNow == shown else {
            report(.rejected(CommandRejection(reason: .staleQuote, message: Self.stale)))
            return false
        }
        return true
    }

    /// Show why the engine refused an edit; nothing changed.
    private func report(_ result: CommandResult) {
        feedback = result.wasAccepted ? nil : GameFeedback(result: result, catalog: store.catalog)
    }

    /// The Orders lesson beside the plan, with the limit approving the
    /// whole route would carry. Never during the guided first dispatch.
    private func routeHint(_ review: VoyageReview) -> PortHint? {
        guard here, store.state.orders.active == nil, store.firstVoyage != .plan,
              case .success(let shown) = store.planAuthorization(.approve(legs: review.draft.stops.count)) else { return nil }
        return PortHint.route(shown, paused: store.state.isPaused)
    }

    /// The first leg is approved as orders or flying: it can't change here.
    private var locked: Bool { review.map { $0.locked > 0 } ?? false }

    private var ship: ShipState? { store.state.player.boardedShip }
    private var origin: StationDefinition? {
        store.state.player.currentStation.flatMap { store.catalog.stations[$0] }
    }
    private var destinations: [StationDefinition] {
        store.catalog.destinations(from: store.state.player.currentStation)
    }

    /// The map's physics at the time the plan's leg on this burn leaves.
    /// Fuel, ETA and pay shown beside it come from the plan's own quote.
    private func quote(_ id: StationID, _ profile: BurnProfile, at seconds: Int64? = nil) -> TransferQuote? {
        let time = seconds.map { GameTime(elapsedSeconds: $0) } ?? (id == draft?.destination ? leg(profile)?.departure : nil)
        return projection.quote(id, profile, at: time)
    }

    /// Signed freight aboard, by the port it is owed at.
    private var owed: [(port: StationID, lots: [Consignment])] {
        ship.map { FlightDetour.owed(store.state, ship: $0.id) } ?? []
    }

    /// Ports owed signed freight that the saved plan no longer reaches.
    private var unreached: [StationID] { FlightDetour.unreached(store.state, plan: draft) }

    /// A pick on the chart. A plan without work just changes its route;
    /// a pick that drops planned stops or leaves signed freight owed
    /// elsewhere asks first, names the obligation and offers the detour.
    private func select(_ station: StationID, shown: PlanShown) {
        feedback = nil
        guard isShown(shown) else { return }
        guard station != destination || draft == nil else { return }
        console()
        preview = nil
        if let draft, here, let found = FlightDetour(to: station, from: draft, state: store.state, catalog: store.catalog) {
            detour = found
            return
        }
        plan(PlannerIntent(destination: station, burn: burnProfile), shown: shown)
    }

    /// Ask the shared proposer, as every desk does; a change it applies
    /// is saved here so the engine's own refusal is shown, never lost.
    /// `shown` is the hull and plan the button was drawn from. A merge the
    /// save refuses comes back as a choice that names why.
    private func plan(_ intent: PlannerIntent, shown: PlanShown) {
        guard isShown(shown) else { return }
        suggested = nil
        if let choice = store.proposeVoyage(intent) { navigation.choice = choice }
    }

    /// Replace the plan the detour was shown for with the picked port
    /// alone, exactly as the confirmation named it. A newer plan, from
    /// another window or a landing, is never replaced.
    private func planOnly(_ detour: FlightDetour) {
        self.detour = nil
        guard isShown(PlanShown(ship: detour.plan.ship, draft: detour.plan)) else { return }
        guard let only = detour.only else {
            report(.rejected(CommandRejection(reason: .invalidState, message: "This plan can’t be replaced here.")))
            return
        }
        report(store.saveVoyage(only))
    }

    /// Fly to the picked port first, then on to every later stop and to
    /// each port still owed signed freight. Saved at the revision shown.
    private func takeDetour(_ detour: FlightDetour) {
        self.detour = nil
        guard isShown(PlanShown(ship: detour.plan.ship, draft: detour.plan)), let next = detour.detour else { return }
        report(store.saveVoyage(next))
    }

    /// Add each port owed signed freight back to the end of the plan.
    /// Anything that costs, a backup load, is named and confirmed first.
    private func addOwedBack(_ shown: PlanShown) {
        guard isShown(shown), let draft = shown.draft else { return }
        var next = draft
        do { try FlightDetour.addOwed(to: &next, state: store.state) } catch let error as CommandRejection {
            report(.rejected(error)); return
        } catch { return }
        let lost = FlightDetour.changes(from: draft, to: next, catalog: store.catalog)
        if lost.isEmpty { report(store.saveVoyage(next)) } else { addBack = (draft, next, lost.joined(separator: "\n")) }
    }

    /// Offer, never save, a first route for an empty berth: the open
    /// window if there is one, else the quickest reachable port.
    private func suggestRoute() {
        guard unplanned else { suggested = nil; return }
        if let suggested, destinations.contains(where: { $0.id == suggested.destination }) { return }
        if let port = owed.first?.port {
            suggested = PlannerIntent(destination: port, burn: .economy)
            return
        }
        if case .window(let route, _) = store.forecasts.assistance {
            suggested = PlannerIntent(destination: StationID(rawValue: route.destination.rawValue), burn: route.burnProfile,
                                      preferWindow: true)
            return
        }
        for profile in [BurnProfile.standard, .economy] {
            let options = destinations.compactMap { station -> (StationID, Int64)? in
                guard let plan = projection.quote(station.id, profile, at: nil), plan.feasibility == .feasible else { return nil }
                return (station.id, plan.flightDurationSeconds)
            }
            if let first = options.min(by: { $0.1 < $1.1 }) {
                suggested = PlannerIntent(destination: first.0, burn: profile)
                return
            }
        }
        let fallback = destinations.compactMap { station -> (StationID, Int)? in
            guard let plan = projection.quote(station.id, .economy, at: nil), plan.feasibility != .invalidRequest else { return nil }
            return (station.id, plan.fuelRequired)
        }.min { $0.1 < $1.1 }?.0 ?? destinations.first?.id
        suggested = fallback.map { PlannerIntent(destination: $0, burn: .economy) }
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = PortLayoutPolicy.layout(
                horizontalSizeClass: horizontalSizeClass, containerWidth: proxy.size.width
            ) == .wide || (proxy.size.height < 500 && proxy.size.width > 620)
            let station = destination.flatMap { store.catalog.stations[$0] }
            let quotes = preview?.comparison?.options ?? BurnProfile.allCases.compactMap { profile in
                station.flatMap { quote($0.id, profile) }
            }
            let plan = preview?.quote ?? quotes.first { $0.burnProfile == burnProfile }
            Group {
                if wide {
                    HStack(spacing: 0) {
                        chart(plan, origin: origin, station: station)
                        controls(station: station, plans: quotes, selected: plan, compact: proxy.size.height < 535)
                            .frame(width: min(455, max(334, proxy.size.width * 0.40)))
                    }
                } else {
                    VStack(spacing: 0) {
                        chart(plan, origin: origin, station: station)
                            .frame(height: min(proxy.size.height * 0.385, 365))
                        controls(station: station, plans: quotes, selected: plan, compact: true)
                    }
                }
            }
        }
        .confirmationDialog("Add the owed ports back?", isPresented: Binding(
            get: { addBack != nil }, set: { if !$0 { addBack = nil } }
        ), titleVisibility: .visible) {
            Button("Add them back") {
                if let held = addBack, isShown(PlanShown(ship: held.from.ship, draft: held.from)) { report(store.saveVoyage(held.next)) }
                addBack = nil
            }
            Button("Keep the plan", role: .cancel) { addBack = nil }
        } message: {
            Text(addBack?.message ?? "")
        }
        // Opening Flight or clearing the plan never writes a plan.
        .onAppear(perform: suggestRoute)
        .onChange(of: draft == nil) { suggestRoute() }
        .confirmationDialog(detour.map { "Fly to \(store.catalog.portName($0.port)) instead?" } ?? "",
                            isPresented: Binding(get: { detour != nil }, set: { if !$0 { detour = nil } }),
                            titleVisibility: .visible, presenting: detour) { detour in
            if detour.detour != nil { Button(detour.keepLabel) { takeDetour(detour) } }
            Button(detour.replaceLabel, role: .destructive) { planOnly(detour) }
            Button("Keep the plan", role: .cancel) { self.detour = nil }
        } message: { detour in
            Text(detour.message)
        }
        .voyageChoice($navigation.choice, store: store)
        .selectionSound(burnProfile)
        .background(Color(red: 0.008, green: 0.026, blue: 0.045))
    }

    private func chart(_ plan: TransferQuote?, origin: StationDefinition?, station: StationDefinition?) -> some View {
        var choose: ((StationID) -> Void)?
        let shown = shownNow
        if here || draft == nil { choose = { select($0, shown: shown) } }
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                BackKey(destination: preview == nil ? returnTo : "live plan") {
                    if preview != nil { preview = nil }
                    else { goBack() }
                }
                .accessibilityIdentifier("flight.back")
                Spacer()
                if preview == nil {
                    Menu {
                        if origin?.id == store.catalog.belt?.hub {
                            Button("Ceres supply run", systemImage: "shippingbox") { openBelt() }
                        }
                        Toggle("Jupiter Trojans", isOn: $trojans)
                    } label: {
                        Label("Belt", systemImage: "circle.hexagongrid")
                            .frame(minHeight: 40)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .accessibilityLabel("Belt and map options")
                }
                CaptainKey(record: store.state.captain)
                WireButton(state: store.state, small: true)
                if preview != nil {
                    Label("Flight preview", systemImage: "clock.arrow.circlepath")
                        .font(.callout.weight(.semibold))
                }
            }
            .padding(.horizontal, 16)
            .foregroundStyle(PortPalette.brass)
            .background(PortPalette.deepSteel)

            OrbitalMapView(
                catalog: store.catalog, origin: origin?.id, destination: station?.id,
                clock: preview?.clock ?? store.mapClock,
                quote: plan, preview: preview != nil, markerAsset: ship.flatMap { vessel in
                    store.catalog.hulls[vessel.hull].map { ShipFinish($0, ship: vessel, map: true) }
                },
                selectStation: choose, events: preview?.comparison?.events ?? store.state.liveEvents
            )
            .overlay(alignment: .bottom) { GuideSubtitle(forLesson: .plan).padding(.bottom, 12) }
            .help(draft?.hasWork == true ? "Choose a planet to change the route. You’ll choose what happens to planned work first." : "Choose a planet or its name to plan a flight there.")

            if let plan, plan.feasibility != .invalidRequest {
                FlightPreviewBar(quote: plan, preview: $preview, begin: rehearse)
            }
        }
    }

    @ViewBuilder private func controls(
        station: StationDefinition?, plans: [TransferQuote], selected: TransferQuote?, compact: Bool
    ) -> some View {
        let shown = shownNow
        if let cabin, offer == nil, goods.isEmpty {
            CabinFlightPanel(store: store, booking: cabin, departure: planLeg?.departure, quotes: plans, leg: { leg($0) },
                             burn: Binding(get: { burnProfile }, set: { value in editFirst(shown) { $0.burn = value } }),
                             preview: $preview, review: review, edit: goBack)
        } else {
            cargoControls(station: station, plans: plans, selected: selected, compact: compact)
        }
    }

    private func cargoControls(
        station: StationDefinition?, plans: [TransferQuote], selected: TransferQuote?, compact: Bool
    ) -> some View {
        let padding: CGFloat = compact ? 14 : 20
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 13 : 18) {
                    if let station, let origin {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(unplanned ? "SUGGESTED · NOT PLANNED" : "TRANSFER FROM \(store.catalog.portName(origin.id).uppercased())")
                                .font(.system(.caption, design: .monospaced, weight: .bold))
                                .foregroundStyle(PortPalette.brass)
                            Text(station.displayName)
                                .font(.system(size: compact ? 22 : 28, weight: .bold, design: .rounded))
                                .lineLimit(2).minimumScaleFactor(0.85)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let notice = store.persistenceNotice {
                        PersistenceNotice(notice: notice, dismiss: store.dismissPersistenceNotice)
                    }
                    destinationsStrip
                    if preview == nil, let review {
                        VoyagePlanPanel(store: store, review: review, compact: compact)
                            .portHint(routeHint(review))
                    }
                    if preview == nil { obligations }
                    if !compact { Divider().overlay(PortPalette.seam) }
                    profiles(plans)
                        .portHint(preview == nil && store.state.orders.active == nil
                                  ? planLeg.map(PortHint.reserve) ?? selected.flatMap { PortHint.reserve($0, fuel: ship?.fuel ?? 0) }
                                  : nil)
                    if let selected {
                        if let preview, let origin, let station {
                            FlightProgress(
                                departure: selected.departureElapsedSeconds, arrival: selected.arrivalElapsedSeconds,
                                clock: preview.clock, trajectory: store.catalog.trajectory(
                                    from: origin.id, to: station.id, departure: selected.departureElapsedSeconds,
                                    arrival: selected.arrivalElapsedSeconds
                                ), contract: offer, isPreview: true
                            )
                        }
                        if preview == nil, here {
                            if let station {
                                WireAdvisory(state: store.state, catalog: store.catalog, destination: station.id,
                                             arrival: planLeg?.arrival ?? GameTime(elapsedSeconds: selected.arrivalElapsedSeconds),
                                             offer: offer, withinTank: selected.withinTank)
                            }
                            cargoChoices(selected)
                            if let cabin { combinedParty(cabin) }
                        }
                        readout(selected)
                        if preview == nil, here, !preferWindow, let better = nextWindow(selected) {
                            window(current: selected, better: better)
                        }
                    }
                    if let feedback { FeedbackView(feedback: feedback) }
                }
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().overlay(PortPalette.seam)
            VStack(spacing: 9) {
                if let timing = MissionTiming(offer, leg: leg(burnProfile)) {
                    MissionETA(timing: timing)
                }
                if preview != nil {
                    if let offer, !store.state.board.offers.contains(offer) {
                        caution("This job closed on the live board. Preview prices are frozen.")
                    } else {
                        Text(store.state.isPaused ? "Preview prices are fixed. The dock clock is paused." : "Preview prices are fixed. The dock clock keeps running.")
                            .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    }
                    Button("Return to live plan") { preview = nil }
                        .buttonStyle(StationKeyStyle())
                } else {
                    action(selected)
                }
            }
            .padding(.horizontal, padding)
            .padding(.vertical, compact ? 10 : 14)
            .background(PortPalette.deepSteel)
        }
        .foregroundStyle(PortPalette.ink)
        .background(PortPalette.instrument)
    }

    /// Signed freight aboard is the captain's obligation whatever the
    /// plan says. It stays visible, and a plan that no longer reaches its
    /// buyer offers the repair.
    @ViewBuilder private var obligations: some View {
        let missing = unreached
        let shown = shownNow
        // With no plan, delivering what is owed is the one route offered:
        // the suggestion shows only when it is a different trip.
        let owedPort = draft == nil && (here || unplanned) ? owed.first?.port : nil
        let owedBurn = suggested?.destination == owedPort ? suggested?.burn ?? burnProfile : burnProfile
        if !owed.isEmpty && (draft == nil || !missing.isEmpty) {
            VStack(alignment: .leading, spacing: 7) {
                InstrumentLabel("Signed freight aboard", tone: PortPalette.keyLight)
                ForEach(owed, id: \.port) { port, lots in
                    ForEach(OwedText.groups(lots, catalog: store.catalog), id: \.text) { group in
                        AccountLine("\(group.units) × \(group.good) · owed at \(store.catalog.portName(port))",
                                    "by " + GameTimeText.day(group.due),
                                    color: missing.contains(port) || draft == nil ? PortPalette.warning : PortPalette.ink)
                    }
                    // A ship that can't reach the buyer may give the work up
                    // at its berth. Never sold, never paid.
                    if missing.contains(port) || draft == nil, store.state.orders.active == nil, !store.state.isTravelling {
                        ForEach(lots) { lot in
                            Button("Release \(lot.offer.lane.name) at berth…") { releasing = lot }
                                .buttonStyle(.console).font(.caption.bold()).foregroundStyle(PortPalette.warning)
                                .accessibilityIdentifier("flight.release.\(lot.id.rawValue)")
                        }
                    }
                }
                if let port = owedPort {
                    Button("Plan delivery to \(store.catalog.portName(port)) · \(owedBurn.rawValue.capitalized)") {
                        plan(PlannerIntent(destination: port, burn: owedBurn), shown: shown)
                    }
                    .consoleHelp("Saves a plan to \(store.catalog.portName(port)) on this burn. Compare other burns on the cards first.")
                    .buttonStyle(StationKeyStyle(primary: true))
                    .accessibilityIdentifier("flight.planOwed")
                } else if here, !missing.isEmpty {
                    Text("This plan doesn’t reach " + missing.map { store.catalog.portName($0) }.joined(separator: ", ")
                         + ". The freight stays signed and is still owed there.")
                        .font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
                    Button("Add " + missing.map { store.catalog.portName($0) }.joined(separator: ", ") + " back") { addOwedBack(shown) }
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
                Button("Release without payment", role: .destructive) {
                    let result = store.send(.releaseFreight(lot.id, ship: lot.ship))
                    if !result.wasAccepted { feedback = GameFeedback(result: result, catalog: store.catalog) }
                }
                Button("Keep it signed", role: .cancel) {}
            } message: { lot in
                Text("You give up \(lot.offer.lane.name). It pays nothing and can’t be signed again. The \(lot.basis.quantity) × \(store.catalog.good(lot.basis.commodity).lowercased()) stay aboard as your own cargo.")
            }
        }
        if unplanned, let suggested, let port = suggested.destination, port != owedPort {
            VStack(alignment: .leading, spacing: 7) {
                Text("No plan is saved. This route is a suggestion until you plan it.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                Button("Plan \(store.catalog.portName(port)) · \(suggested.burn.rawValue.capitalized)") { plan(suggested, shown: shown) }
                    .buttonStyle(StationKeyStyle(primary: owed.isEmpty))
                    .accessibilityIdentifier("flight.planSuggested")
            }
        }
    }

    private var destinationsStrip: some View {
        let ports = destinations
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                ForEach(ports, id: \.id) { destinationKey($0, inline: false) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 5)], spacing: 5) {
                ForEach(ports, id: \.id) { destinationKey($0, inline: true) }
            }
        }
    }

    private func destinationKey(_ station: StationDefinition, inline: Bool) -> some View {
        let selected = station.id == destination
        let layout = inline ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(spacing: 4))
        let side: CGFloat = inline ? 22 : 31
        let shown = shownNow
        return Button { select(station.id, shown: shown) } label: {
            layout {
                if let icon = station.visualIdentity.mapIconAssetName {
                    Image(icon).resizable().interpolation(.none).scaledToFit()
                        .frame(width: side, height: side)
                }
                Text(store.catalog.chartName(station.id))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(selected ? PortPalette.brass : PortPalette.ink)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.vertical, 7)
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .background(selected ? PortPalette.selected : PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(selected ? PortPalette.brass : PortPalette.seam) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityLabel(station.displayName)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(destinationHelp(station))
    }

    private func destinationHelp(_ station: StationDefinition) -> String {
        guard let body = store.catalog.bodies[station.body] else { return station.displayName }
        let period = body.orbit.periodSeconds
        let interval = period < 2 * 365 * 86_400
            ? "\(Int((Double(period) / 86_400).rounded())) days" : GameTimeText.duration(period)
        let text = "\(station.displayName)\n\(body.displayName) orbits the Sun every \(interval)."
        guard let degrees = preview?.degreesTravelled(by: body.orbit) else { return text }
        let movement = degrees < 0.01 ? "<0.01" : degrees.formatted(.number.precision(.fractionLength(2)))
        return text + "\nOrbital motion during this preview  ·  \(movement)°"
    }

    private func profiles(_ plans: [TransferQuote]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Burn profile").font(.headline)
                Spacer()
                if let ship {
                    Label("\(ship.fuel) / \(ship.fuelCapacity) fuel", systemImage: "fuelpump.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(PortPalette.secondaryInk)
                }
            }
            // Name what each card assumes.
            Text(here ? "Each burn quotes this plan with only the first leg’s burn changed: same work, purchases, timing and later stops."
                 : "Fuel and time only. Plan the route to see its earnings.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("flight.burnAssumption")
            HStack(spacing: 6) {
                ForEach(plans, id: \.burnProfile) { option in
                    let shown = shownNow
                    let selected = option.burnProfile == burnProfile
                    let quoted = leg(option.burnProfile)
                    Button {
                        // A window plan looks for the new burn's window. The
                        // captain's timing never changes with the burn.
                        // While a locked leg's preview plays, a card only
                        // changes the preview. A refused edit keeps its reason
                        // on screen and the preview where it was.
                        feedback = nil
                        if here, !locked {
                            guard editFirst(shown, { $0.burn = option.burnProfile }) else { return }
                        } else if unplanned {
                            suggested?.burn = option.burnProfile
                        }
                        preview = preview?.changingBurn(to: option)
                    } label: {
                        VStack(spacing: 5) {
                            Text(option.burnProfile.rawValue.capitalized)
                                .font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                .foregroundStyle(selected ? PortPalette.brass : PortPalette.ink)
                            Text("\(quoted?.fuelUsed ?? option.fuelRequired) fuel")
                                .font(.system(.body, design: .monospaced, weight: .bold))
                                .foregroundStyle(option.withinTank ? PortPalette.ink : PortPalette.warning)
                            Text(GameTimeText.interval(quoted?.flightSeconds ?? option.flightDurationSeconds))
                                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                            if let timing = MissionTiming(offer, leg: quoted) {
                                Text(timing.openAtDeparture ? timing.margin.label : "Job closed")
                                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                                    .foregroundStyle(timing.openAtDeparture ? timing.margin.color : PortPalette.warning)
                                    .lineLimit(1).minimumScaleFactor(0.72)
                                    .accessibilityLabel("Delivery deadline")
                                    .accessibilityValue(timing.openAtDeparture ? timing.margin.label : "Job closed")
                            }
                            if let quoted, let net = quoted.net, quoted.flies {
                                Text(net.netText)
                                    .font(.system(.caption, design: .monospaced, weight: .bold))
                                    .foregroundStyle(net.netColor)
                                // The net counts a sale below the captain's floor:
                                // say so instead of a rate.
                                Text(quoted.floorShort ? "Sale below floor" : quoted.ratePerDay?.rateText ?? "")
                                    .font(.caption2).foregroundStyle(quoted.floorShort ? PortPalette.warning : PortPalette.secondaryInk)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            } else if quoted != nil {
                                Text("Can’t fly").font(.caption).foregroundStyle(PortPalette.warning)
                            } else {
                                Text(option.withinTank ? "—" : "Out of range")
                                    .font(.caption).foregroundStyle(option.withinTank ? PortPalette.secondaryInk : PortPalette.warning)
                            }
                        }
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(selected ? PortPalette.selected : PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 7))
                        .overlay { RoundedRectangle(cornerRadius: 7).stroke(selected ? PortPalette.brass : PortPalette.seam) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.console)
                    .disabled(!here && !unplanned || locked && preview == nil)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("flight.\(option.burnProfile.rawValue)")
                    .consoleHelp(quoted?.issue ?? (option.withinTank ? "Compare this burn on the saved plan. You stay docked." : "Even a full tank cannot cover this burn. Compare a slower burn or a later window."))
                }
            }
        }
    }

    private func readout(_ plan: TransferQuote) -> some View {
        let quoted = leg(plan.burnProfile)
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(preview != nil ? "Preview only" : quoted.map { $0.departsNow ? "Leaves now" : "Leaves later" } ?? "Leaving now")
                    .font(.headline)
                Spacer()
                Text("\(plan.alignment.rawValue.capitalized) alignment")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(plan.alignment == .poor ? PortPalette.warning : PortPalette.good)
            }
            detail("Departure", GameTimeText.stamp(quoted?.departure ?? GameTime(elapsedSeconds: plan.departureElapsedSeconds)))
            detail("Arrival", GameTimeText.stamp(quoted?.arrival ?? GameTime(elapsedSeconds: plan.arrivalElapsedSeconds)))
            if let fuel = quoted?.arrivalFuel {
                detail("Arrival reserve", "\(fuel) units")
            } else {
                detail("Arrival reserve", plan.withinTank ? "\(plan.projectedArrivalFuel) units" : "—")
            }
            if quoted == nil, let value = fuelValue(plan.fuelRequired) {
                detail("Fuel at local price", "\(value.formatted()) cr")
            }
            if let ship, plan.withinTank {
                let wear = ship.wear(for: plan.burnProfile, duration: plan.arrivalElapsedSeconds - plan.departureElapsedSeconds)
                detail("Arrival condition", "\(ship.condition - wear)%  ·  \(wear) wear")
                if let system = ship.system { detail(system.spec.name, system.spec.effects) }
                if ship.fuelPenalty > 0 { caution(ship.efficiencyLabel + ". Service available in Hangar.") }
            }
            if let quoted {
                legDetails(quoted, title: "This leg as planned")
                if preview == nil { onward(plan) }
            }
            ForEach(plan.warnings, id: \.self) { warning in
                caution(warning.message)
            }
            if store.state.player.credits < 500 {
                caution("Low cash. A sponsored route may be available if you can’t afford fuel after docking.")
            }
        }
        .padding(13)
        .background(PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 9))
    }

    /// One leg of the saved plan as the engine quotes it: what it buys,
    /// what it is paid on arrival, what stays signed aboard, and its net.
    @ViewBuilder private func legDetails(_ leg: PlanLeg, title: String) -> some View {
        InstrumentLabel(title, tone: PortPalette.keyLight)
        if leg.floorShort {
            caution("Today’s bids miss this stop’s sale floor. Flown by hand nothing is sold and the cargo stays aboard. Orders with a retry wait for better bids, then stop for your repair; without one they can’t be approved.")
        } else if let issue = leg.issue {
            caution(issue)
        } else if leg.waitsOnLimits {
            caution("Today’s prices miss this leg’s limits. Approved orders would wait for better prices.")
        }
        if leg.fuelCost > 0 { detail("Fuel bought before leaving", leg.fuelCost.credits) }
        ForEach(leg.purchases, id: \.item) { price in
            detail("Buy \(price.quantity) × \(store.catalog.good(price.item))", price.total.credits)
        }
        if let cap = leg.maximumSpend, cap > 0 {
            detail("Spend before leaving", "\(leg.spend.credits) of \(cap.credits)")
        }
        let throughPaid = leg.through.reduce(0) { $0 + $1.payment }
        let direct = leg.delivery - leg.fares - throughPaid
        if direct > 0, let job = offer {
            detail("Job · \(job.quantity) × \(store.catalog.good(job.commodity))", PaymentText.paid(direct, base: job.lane.payment))
        }
        ForEach(leg.through, id: \.offer.id) { delivery in
            detail("Signed freight · \(delivery.offer.lane.name)", PaymentText.paid(delivery.payment, base: delivery.offer.lane.payment))
        }
        if leg.fares > 0 { detail("Fares on arrival", leg.fares.credits) }
        if leg.spot > 0 { detail("Spot sales on arrival", leg.spot.credits) }
        ForEach(leg.signedOnward.sorted { $0.key.rawValue < $1.key.rawValue }, id: \.key) { item, units in
            detail("Still signed aboard", "\(units) × \(store.catalog.good(item))")
        }
        if let cash = leg.cash { detail("Cash on arrival", cash.credits) }
        if let net = leg.net {
            HStack(alignment: .firstTextBaseline) {
                Text("Leg net").font(.callout.bold())
                    .help("The engine’s quote for this leg: the same one approval checks. Cargo kept aboard stays at its cost.")
                Spacer()
                Text(net.netText).foregroundStyle(net.netColor).font(.system(.headline, design: .monospaced, weight: .bold))
                if let rate = leg.ratePerDay {
                    Text(rate.rateText).font(.caption.weight(.semibold)).foregroundStyle(PortPalette.secondaryInk)
                }
            }
        }
    }

    /// The saved plan against the same plan leaving at the next efficient
    /// window: two engine quotes, compared figure by figure. Shown only
    /// when the engine can quote both.
    @ViewBuilder private func window(current: TransferQuote, better: TransferQuote) -> some View {
        if let now = planLeg, let waited = windowLeg, let leaves = now.departure, let later = waited.departure,
           let arrives = now.arrival, let then = waited.arrival {
            let waitTime = later.elapsedSeconds - leaves.elapsedSeconds
            let difference = then.elapsedSeconds - arrives.elapsedSeconds
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("Next efficient window").font(.headline)
                    Spacer()
                    Button {
                        rehearse(better, legs: [better.burnProfile: waited])
                    } label: {
                        Label("Preview", systemImage: "play.circle")
                    }
                    .buttonStyle(.console)
                    .foregroundStyle(PortPalette.brass)
                    .accessibilityLabel("Preview flight at the next window")
                }
                Text(draft?.timing == .now ? "This plan, leaving at the window instead of now."
                     : "This plan, leaving at the window instead of its chosen time.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("flight.windowAssumption")
                detail("Wait", waitTime > 0 ? GameTimeText.interval(waitTime) : "None")
                detail("Departure", GameTimeText.stamp(later))
                detail("Arrival", GameTimeText.stamp(then))
                if let timing = MissionTiming(offer, leg: waited) {
                    AccountLine("Delivery margin", timing.margin.label, color: timing.margin.color)
                }
                if difference != 0 {
                    detail("Compared with the plan", "\(GameTimeText.interval(abs(difference))) \(difference > 0 ? "later" : "earlier")")
                }
                if let fuel = waited.fuelUsed, let planned = now.fuelUsed, fuel != planned {
                    detail("Burn", "\(fuel) fuel · \(planned - fuel > 0 ? "\(planned - fuel) less" : "\(fuel - planned) more")")
                }
                if waited.fuelCost != now.fuelCost {
                    detail("Fuel bought", "\(waited.fuelCost.credits) instead of \(now.fuelCost.credits)")
                }
                if now.delivery > waited.delivery {
                    caution("Waiting is paid \((now.delivery - waited.delivery).credits) less on arrival.")
                }
                legDetails(waited, title: "If the plan waits for this window")
                Text("Markets and jobs advance while you wait. You’ll stay docked.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                if !preferWindow, draft?.firstLegCabin == nil {
                    let shown = shownNow
                    Button("Plan to leave at this window") {
                        guard isShown(shown), let draft = shown.draft else { return }
                        report(store.editVoyage(from: draft) { try $0.setTiming(.window) })
                    }
                        .buttonStyle(StationKeyStyle())
                        .disabled(store.state.orders.active != nil || locked)
                        .accessibilityIdentifier("flight.planWindow")
                        .consoleHelp("Set the first leg to leave at the next efficient window. Nothing is bought or signed until it flies or you approve it.")
                }
            }
            .padding(.horizontal, 2)
        }
    }

    /// Orbits and burns only. Every credit figure comes from the plan.
    private var projection: FlightProjections {
        store.forecasts.flight(purchase: nil, cabin: cabin, preview: store.preview)
    }

    private func rehearse(_ plan: TransferQuote) {
        var legs: [BurnProfile: PlanLeg] = [:]
        for burn in BurnProfile.allCases { legs[burn] = leg(burn) }
        rehearse(plan, legs: legs)
    }

    /// Freeze the burns and the plan's legs at one moment.
    private func rehearse(_ plan: TransferQuote, legs: [BurnProfile: PlanLeg]) {
        guard let destination else { return }
        let options = BurnProfile.allCases.compactMap { quote(destination, $0, at: plan.departureElapsedSeconds) }
        let comparison = FlightComparison(options: options, legs: legs, state: store.state)
        preview = FlightPreview(quote: plan, playing: !reduceMotion, comparison: comparison)
    }

    private func nextWindow(_ flight: TransferQuote) -> TransferQuote? {
        guard let destination, let seconds = flight.nextEfficientDepartureElapsedSeconds else { return nil }
        return quote(destination, flight.burnProfile, at: seconds)
    }

    /// Jobs this berth could add to the first leg with cargo aboard or
    /// planned to buy here, each priced as the plan with that job.
    @ViewBuilder private func cargoChoices(_ flight: TransferQuote) -> some View {
        if here, let ship, let draft {
            let planned = goods.reduce(into: ship.freeCargo) { $0[$1.item, default: 0] += $1.quantity }
            let jobs = store.state.board.offers.filter {
                $0.origin == store.state.player.currentStation && $0.destination == destination &&
                $0.lane.accepts(store.catalog.hulls[ship.hull]) &&
                $0.isOpen(at: store.state.currentTime) && planned[$0.commodity, default: 0] >= $0.quantity
            }
            if !jobs.isEmpty || offer != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Each choice quotes this plan with that job on the first leg.")
                        .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                    let layout = jobs.count > 1 ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 7))
                    layout {
                        saleChoice(nil, draft: draft)
                        ForEach(jobs) { job in saleChoice(job, draft: draft) }
                    }
                    if let offer {
                        if !jobs.contains(offer) {
                            caution("The selected job is no longer open. Choose current terms before departure.")
                        } else {
                            CampaignTerms(offer: offer, state: store.state, catalog: store.catalog)
                            FreightPostingLine(offer: offer)
                            AccountLine("Deliver by", GameTimeText.deadline(offer.dueAt))
                            let timing = MissionTiming(offer, leg: planLeg)
                            bonusLine("Priority", bonus: offer.lane.priorityBonus, by: offer.priorityBy, timing: timing)
                            bonusLine("Early", bonus: offer.lane.earlyBonus, by: offer.earlyBy, timing: timing)
                        }
                    }
                }
            }
        }
        if !goods.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(goods.count == 1 ? "Planned purchase" : "Planned purchases").font(.callout.bold())
                    VoyageStatusTag(status: .proposed)
                    Spacer()
                }
                ForEach(goods, id: \.item) { limit in
                    let shown = shownNow
                    HStack {
                        CargoName(item: limit.item, catalog: store.catalog, quantity: limit.quantity)
                        Spacer()
                        Button("Remove") { editFirst(shown) { $0.purchases.removeAll { $0.item == limit.item } } }
                            .buttonStyle(.console).foregroundStyle(PortPalette.brass)
                            .accessibilityIdentifier("flight.removeLoad." + limit.item.rawValue)
                            .consoleHelp("Remove this purchase. Other purchases and any job stay in your plan.")
                    }
                    if let held = ship?.freeCargo[limit.item], held > 0 {
                        AccountLine("Already aboard", "\(held) × \(store.catalog.good(limit.item))")
                    }
                    if let price = planLeg?.purchases.first(where: { $0.item == limit.item }) {
                        AccountLine("Quoted now", "\(price.quantity) for \(price.total.credits)")
                    }
                }
            }.padding(12).background(PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    @ViewBuilder private func bonusLine(_ name: String, bonus: Int, by cutoff: GameTime, timing: MissionTiming?) -> some View {
        if bonus > 0 {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(name) +\(bonus.credits)")
                Spacer(minLength: 1)
                Text(GameTimeText.deadline(cutoff))
                if let timing, timing.openAtDeparture {
                    let margin = DeliveryMargin(arriving: timing.arrival, by: cutoff)
                    Text(margin.interval).fontWeight(.bold)
                        .frame(minWidth: 65, alignment: .trailing)
                        .foregroundStyle(margin.seconds < 0 ? PortPalette.secondaryInk : margin.color)
                        .accessibilityLabel(margin.label)
                }
            }
            .font(.system(.caption, design: .monospaced)).foregroundStyle(PortPalette.secondaryInk)
            .lineLimit(1).minimumScaleFactor(0.7).accessibilityElement(children: .combine)
        }
    }

    private func saleChoice(_ job: FreightOffer?, draft: VoyageDraft) -> some View {
        let selected = job == offer
        // The job moves to the first leg's direct slot, as adopting it does.
        let quoted = selected ? planLeg : store.forecasts.firstLeg(of: draft.itinerary) { stop in
            stop.through.removeAll { $0.id == job?.id }
            stop.offer = job
        }
        return Button {
            feedback = nil
            guard job != offer else { return }
            if let job {
                plan(PlannerIntent(destination: job.destination, burn: burnProfile, job: job), shown: PlanShown(ship: draft.ship, draft: draft))
            } else if offer != nil {
                editFirst(PlanShown(ship: draft.ship, draft: draft)) { $0.offer = nil }
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? PortPalette.brass : PortPalette.secondaryInk)
                    // What is hauled never truncates. The lane name may.
                    Text(job.map { "\($0.quantity) × \(store.catalog.good($0.commodity))" } ?? "No job on this leg")
                        .font(.callout.bold()).fixedSize()
                }
                if let job {
                    Text(job.lane.name).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .lineLimit(1).truncationMode(.tail)
                }
                if let quoted, let net = quoted.net, quoted.flies {
                    Text("\(net.netText) leg net" + (quoted.floorShort ? " · sale below floor" : ""))
                        .font(.system(.caption, design: .monospaced, weight: .bold))
                        .foregroundStyle(quoted.floorShort ? PortPalette.warning : net.netColor)
                } else {
                    Text("Unavailable").font(.caption).foregroundStyle(PortPalette.warning)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? PortPalette.selected : PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(selected ? PortPalette.brass : PortPalette.seam) }
            .contentShape(Rectangle())
        }.buttonStyle(.console).accessibilityAddTraits(selected ? .isSelected : [])
            .consoleHelp(quoted?.issue ?? "Quoted as this plan with this job on the first leg.")
    }

    /// The Economy leg home from Mercury, from where the plan lands there.
    @ViewBuilder private func onward(_ flight: TransferQuote) -> some View {
        if flight.destination.rawValue == "station.mercury-helios-forge", draft?.stops.count == 1,
           let landed = review?.quote.stops.first?.projection?.arrival {
            let venus = StationID(rawValue: "station.venus-aerostat-exchange")
            let mercury = StationID(rawValue: flight.destination.rawValue)
            if let route = store.transferPlanner.routes(from: landed, to: venus, catalog: store.catalog, profiles: [.economy]).first {
                let arrived = landed.currentTime.elapsedSeconds
                let wait = max(0, route.departureElapsedSeconds - arrived)
                let fuel = landed.player.boardedShip?.fuel ?? 0
                let units = max(0, route.fuelRequired - fuel)
                let rate = store.catalog.stations[mercury]?.services.propellantUnitPrice ?? 0
                VStack(alignment: .leading, spacing: 6) {
                    Label("Mercury → Venus", systemImage: "arrow.uturn.backward")
                        .font(.callout.bold()).foregroundStyle(PortPalette.brass)
                    Text(wait == 0 ? "Economy can leave as soon as you dock." : "Wait \(GameTimeText.interval(wait)) for Economy. Depart \(GameTimeText.stamp(GameTime(elapsedSeconds: route.departureElapsedSeconds))).")
                    Text("With the hold as this plan lands it · \(route.fuelRequired) fuel for the return. Buy \(units) at Mercury for \((units * rate).credits).")
                }.font(.caption).foregroundStyle(PortPalette.secondaryInk)
            } else {
                caution("No Economy return to Venus fits this tank, even at the next window.")
            }
        }
    }

    /// Fly the plan's next leg by hand or approve it as orders. The
    /// buttons carry exactly the plan's terms as the engine quotes them.
    @ViewBuilder private func action(_ candidate: TransferQuote?) -> some View {
        if store.state.orders.active == nil, let reason = unavailableReason(candidate) {
            caution(reason)
        }
        if here || store.state.orders.active != nil {
            PlanAuthorizeBar(store: store, mode: .flight, openOrders: { openOrders(.desk) })
        } else if draft != nil {
            caution("This plan was made at another port. Review it above before flying.")
                .accessibilityIdentifier("flight.blocked")
        }
    }

    private func fuelValue(_ units: Int) -> Int? {
        guard let price = origin?.services.propellantUnitPrice else { return nil }
        let (credits, overflow) = units.multipliedReportingOverflow(by: price)
        return overflow ? nil : credits
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.caption).foregroundStyle(PortPalette.secondaryInk)
            Spacer(minLength: 0)
            Text(value)
                .font(.system(.callout, design: .monospaced, weight: .semibold))
                .multilineTextAlignment(.trailing)
        }
    }

    private func caution(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption).foregroundStyle(PortPalette.warning).fixedSize(horizontal: false, vertical: true)
    }

    /// Why the plan's leg cannot fly as shown. Fly and approve buy the
    /// fuel the leg needs at the pump, so a short tank is no reason; the
    /// plan's own quote names any real blocker.
    private func unavailableReason(_ plan: TransferQuote?) -> String? {
        Self.unavailableReason(plan, planned: draft != nil)
    }

    static func unavailableReason(_ plan: TransferQuote?, planned: Bool) -> String? {
        guard let plan else { return planned ? "No transfer available for this route." : nil }
        switch plan.feasibility {
        case .feasible, .insufficientCurrentFuel: return nil
        case .exceedsTankCapacity: return "This burn exceeds the tank. Check the next window or try a shorter leg."
        case .invalidRequest: return "The route data is incomplete."
        }
    }

    /// Public parties flying with the job on the same crossing. Each keeps
    /// its own fare, bonus and connection deadline.
    private func combinedParty(_ cabin: CabinReservation) -> some View {
        let arrival = planLeg?.arrival ?? store.state.currentTime
        let connect = DeliveryMargin(arriving: arrival, by: cabin.dueAt)
        let early = DeliveryMargin(arriving: arrival, by: cabin.priorityBy)
        return VStack(alignment: .leading, spacing: 6) {
            InstrumentLabel(offer == nil ? "Passengers" : "Passengers · same crossing", tone: PortPalette.keyLight)
            CabinList(booking: cabin)
            AccountLine("Fares at arrival", (planLeg?.fares ?? cabin.fare).credits, color: PortPalette.good)
            AccountLine("Bonus by " + GameTimeText.day(cabin.priorityBy), early.label, color: early.color)
            AccountLine("Connect by " + GameTimeText.deadline(cabin.dueAt), connect.label, color: connect.color)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("flight.passengers")
    }

}

private extension TransferWarning {
    var message: String {
        switch self {
        case .lowArrivalFuel: "Arrival reserve is below 20% of tank capacity."
        case .poorAlignment: "Poor alignment increases fuel use."
        case .longFlight: "Over \(ShipWear.longHaulDays) days in flight. Allow for extra hull wear."
        }
    }
}

/// What a Flight control was drawn from: the boarded hull and its plan.
struct PlanShown: Equatable {
    let ship: ShipID?
    let draft: VoyageDraft?
}

/// A chart pick that leaves planned stops or signed freight behind.
struct FlightDetour {
    let port: StationID
    let plan: VoyageDraft
    /// The plan with the picked port flown first, every later stop and
    /// each owed port kept. Nil when the plan cannot take the detour.
    let detour: VoyageDraft?
    /// The plan replaced by one blank stop at the picked port, at the
    /// revision shown: same burn, reserve and spending cap, no work.
    let only: VoyageDraft?
    let notes: [String]
    let dropped: [StationID]
    /// Every job, party and purchase planning only the pick gives up.
    let droppedWork: [String]
    let signed: [(port: StationID, lots: [Consignment])]
    let catalog: GameCatalog

    /// Nil when the pick leaves nothing behind: no later stop and no
    /// signed freight owed anywhere else. Works on a copy; saves nothing.
    init?(to station: StationID, from plan: VoyageDraft, state: GameState, catalog: GameCatalog) {
        guard plan.destination != station else { return nil }
        let later = plan.ports.dropFirst().filter { $0 != station }
        let signed = Self.owed(state, ship: plan.ship).filter { $0.port != station }
        guard !signed.isEmpty || !later.isEmpty else { return nil }
        var next = plan
        var edit = RouteEdit()
        var refusal: String?
        do {
            // A port already later on the route moves up; any other is
            // inserted. Then every port still owed goes back on the end.
            if let key = plan.stops.dropFirst().first(where: { $0.port == station })?.key {
                edit = try next.moveStop(key, to: 0, state, catalog)
            } else {
                edit = try next.insertStop(station, before: 0, state, catalog)
            }
            for owed in signed where !next.ports.contains(owed.port) { try next.extend(owed.port) }
        } catch {
            refusal = (error as? CommandRejection)?.message ?? "The plan can’t take this detour."
        }
        port = station
        self.plan = plan
        detour = refusal == nil && next.ports.first == station ? next : nil
        // Work the reroute can't keep is named first, then what moved.
        let lost = edit.removed.isEmpty ? [] : ["Drops " + edit.removed.joined(separator: ", ") + "."]
        self.notes = refusal.map { [$0] } ?? lost + edit.notes + Self.changes(from: plan, to: next, catalog: catalog)
        dropped = plan.ports.filter { $0 != station }
        var single = VoyageItinerary(origin: plan.origin)
        var replacement: VoyageDraft?
        if (try? single.append(station, burn: plan.burn)) != nil, let first = plan.first,
           (try? single.update(at: 0, { stop in
               stop.fuelReserve = first.fuelReserve
               stop.maximumSpend = first.maximumSpend
               // A flexible departure is timing, not work: it stays.
               if case .flexible = first.response { stop.response = first.response }
           })) != nil {
            replacement = VoyageDraft(ship: plan.ship, itinerary: single, revision: plan.revision)
        }
        only = replacement
        // Work by name, then what else a blank stop gives up: any backup
        // load and the first leg's planned departure timing.
        var given = plan.stops.flatMap { plan.workNames(on: $0.key, catalog) }
        if let replacement { given += plan.backupsLost(in: replacement, catalog) }
        if let first = plan.first, first.departure != nil || first.waitSeconds != 0 || plan.itinerary.readyAt != nil {
            given.append("the first leg’s planned departure timing (it would leave now)")
        }
        droppedWork = given
        self.signed = signed
        self.catalog = catalog
    }

    /// Signed freight aboard a hull, by the port it is owed at.
    static func owed(_ state: GameState, ship: ShipID) -> [(port: StationID, lots: [Consignment])] {
        let held = state.consignments.filter { $0.ship == ship }
        return Dictionary(grouping: held, by: \.destination).sorted { $0.key.rawValue < $1.key.rawValue }
            .map { ($0.key, $0.value) }
    }

    /// Ports owed signed freight that the plan does not reach.
    static func unreached(_ state: GameState, plan: VoyageDraft?) -> [StationID] {
        guard let ship = plan?.ship ?? state.player.activeShip else { return [] }
        let route = Set(plan?.ports ?? [])
        return owed(state, ship: ship).map(\.port).filter { !route.contains($0) && $0 != state.player.currentStation }
    }

    /// What an edit costs that the captain didn't ask for: a backup load
    /// the new last stop can't divert to, or another leg's timing.
    static func changes(from plan: VoyageDraft, to next: VoyageDraft, catalog: GameCatalog) -> [String] {
        var lines = plan.backupsLost(in: next, catalog).map { "Drops " + $0 + "." }
        for stop in plan.stops {
            guard let moved = next.stop(stop.key) else { continue }
            if moved.departure != stop.departure || moved.waitSeconds != stop.waitSeconds {
                lines.append("The leg to \(catalog.portName(stop.port)) changes its departure timing.")
            }
        }
        return lines
    }

    /// Put each port still owed signed freight back at the end.
    static func addOwed(to plan: inout VoyageDraft, state: GameState) throws {
        for port in unreached(state, plan: plan) where !plan.ports.contains(port) { try plan.extend(port) }
    }

    private var name: String { catalog.portName(port) }

    var keepLabel: String {
        let rest = (detour?.ports.dropFirst()).map { $0.map { catalog.portName($0) }.joined(separator: " → ") } ?? ""
        return detour == nil ? "Detour unavailable" : "\(name), then \(rest)"
    }

    var replaceLabel: String { "Plan only \(name)" }

    var message: String {
        var lines: [String] = []
        for (port, lots) in signed {
            lines.append("Signed for \(catalog.portName(port)) and still owed there: \(OwedText.lots(lots, catalog: catalog)).")
        }
        if !dropped.isEmpty {
            lines.append("Planning only \(name) drops " + dropped.map { catalog.portName($0) }.joined(separator: ", ") + " from the plan"
                         + (droppedWork.isEmpty ? "." : ", with " + droppedWork.joined(separator: ", ") + "."))
        } else if !signed.isEmpty {
            lines.append("Planning only \(name) leaves that freight with no stop to deliver it.")
        }
        lines.append(contentsOf: notes)
        return lines.joined(separator: "\n")
    }
}
