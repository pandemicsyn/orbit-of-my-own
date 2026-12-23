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
    @State private var detour: DetourQuestion?
    /// Add back, held for confirmation when it would cost a backup load.
    @State private var addBack: AddOwedBack?
    /// Signed freight the captain asked to give up, awaiting confirmation.
    @State private var releasing: SignedRelease?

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
            detour = DetourQuestion(detour: found, witness: PlanWitness(store))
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
    private func planOnly(_ question: DetourQuestion) {
        let detour = question.detour
        self.detour = nil
        guard holds(question.witness), isShown(PlanShown(ship: detour.plan.ship, draft: detour.plan)) else { return }
        guard let only = detour.only else {
            report(.rejected(CommandRejection(reason: .invalidState, message: "This plan can’t be replaced here.")))
            return
        }
        report(store.saveVoyage(only))
    }

    /// Fly to the picked port first, then on to every later stop and to
    /// each port still owed signed freight. Saved at the revision shown.
    private func takeDetour(_ question: DetourQuestion) {
        let detour = question.detour
        self.detour = nil
        guard holds(question.witness), isShown(PlanShown(ship: detour.plan.ship, draft: detour.plan)),
              let next = detour.detour else { return }
        report(store.saveVoyage(next))
    }

    /// Whether the captain, hull, berth and signed freight a confirmation
    /// was shown against still hold. If not, nothing changes and the view
    /// says why.
    private func holds(_ witness: PlanWitness) -> Bool {
        guard let why = witness.refusal(store) else { return true }
        report(.rejected(CommandRejection(reason: .staleQuote, message: why)))
        return false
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
        if lost.isEmpty { report(store.saveVoyage(next)) } else {
            addBack = AddOwedBack(from: draft, next: next, catalog: store.catalog, witness: PlanWitness(store))
        }
    }

    /// Save the confirmed add-back only onto the plan it was worked out
    /// from, for the same captain, hull, berth and signed freight.
    private func confirmAddBack(_ held: AddOwedBack) {
        guard holds(held.witness), isShown(PlanShown(ship: held.from.ship, draft: held.from)) else { return }
        report(store.saveVoyage(held.next))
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
        .gameDialog(item: $addBack) { held in
            held.dialog(store.catalog) { confirmAddBack(held) }
        }
        // Opening Flight or clearing the plan never writes a plan.
        .onAppear(perform: suggestRoute)
        .onChange(of: draft == nil) { suggestRoute() }
        .gameDialog(item: $detour) { question in
            question.dialog(via: { takeDetour(question) }, only: { planOnly(question) })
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
                            cargoChoices
                            if let cabin {
                                FlightPartySummary(cabin: cabin, planLeg: planLeg, withJob: offer != nil, now: store.state.currentTime)
                            }
                        }
                        readout(selected)
                        if preview == nil, here, !preferWindow, let better = nextWindow(selected) {
                            window(better)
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
                        FlightCaution("This job closed on the live board. Preview prices are frozen.")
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

    /// Signed freight aboard and, with no plan, the unsaved route. The
    /// pending release, the suggestion and every edit stay with this view.
    private var obligations: some View {
        let shown = shownNow
        return FlightObligations(
            store: store, owed: owed, missing: unreached, hasPlan: draft != nil, here: here, unplanned: unplanned,
            suggested: suggested, burn: burnProfile, releasing: $releasing,
            plan: { plan($0, shown: shown) },
            addBack: { addOwedBack(shown) },
            release: { lot in
                if let result = lot.apply(store), !result.wasAccepted { feedback = GameFeedback(result: result, catalog: store.catalog) }
            })
    }

    private var destinationsStrip: some View {
        let shown = shownNow
        return FlightDestinationStrip(catalog: store.catalog, destinations: destinations, selected: destination,
                                      preview: preview, select: { select($0, shown: shown) })
    }

    private func profiles(_ plans: [TransferQuote]) -> some View {
        let shown = shownNow
        return FlightBurnCards(
            plans: plans, burn: burnProfile, leg: { leg($0) }, offer: offer, ship: ship, here: here,
            disabled: !here && !unplanned || locked && preview == nil,
            choose: { option in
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
            })
    }

    private func readout(_ plan: TransferQuote) -> some View {
        FlightReadout(store: store, plan: plan, quoted: leg(plan.burnProfile), previewing: preview != nil, ship: ship,
                      fuelPrice: origin?.services.propellantUnitPrice, offer: offer)
    }

    /// The saved plan against the same plan leaving at the next efficient
    /// window. Shown only when the engine can quote both.
    @ViewBuilder private func window(_ better: TransferQuote) -> some View {
        if let now = planLeg, let waited = windowLeg {
            let shown = shownNow
            NextWindowComparison(
                now: now, waited: waited, leavesNow: draft?.timing == .now, offer: offer, catalog: store.catalog,
                offersWindow: !preferWindow && draft?.firstLegCabin == nil,
                planWindowDisabled: store.state.orders.active != nil || locked,
                rehearse: { rehearse(better, legs: [better.burnProfile: waited]) },
                planWindow: {
                    guard isShown(shown), let draft = shown.draft else { return }
                    report(store.editVoyage(from: draft) { try $0.setTiming(.window) })
                })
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

    /// Jobs this berth could add to the first leg, each priced as the plan
    /// with that job, and the plan's purchases here.
    private var cargoChoices: some View {
        let shown = shownNow
        return FlightCargoChoices(
            store: store, draft: here ? draft : nil, ship: ship, destination: destination, offer: offer, goods: goods,
            planLeg: planLeg,
            pick: { job, draft in
                feedback = nil
                guard job != offer else { return }
                if let job {
                    plan(PlannerIntent(destination: job.destination, burn: burnProfile, job: job), shown: PlanShown(ship: draft.ship, draft: draft))
                } else if offer != nil {
                    editFirst(PlanShown(ship: draft.ship, draft: draft)) { $0.offer = nil }
                }
            },
            removePurchase: { item in editFirst(shown) { $0.purchases.removeAll { $0.item == item } } })
    }

    /// Fly the plan's next leg by hand or approve it as orders. The
    /// buttons carry exactly the plan's terms as the engine quotes them.
    @ViewBuilder private func action(_ candidate: TransferQuote?) -> some View {
        if store.state.orders.active == nil, let reason = unavailableReason(candidate) {
            FlightCaution(reason)
        }
        if here || store.state.orders.active != nil {
            PlanAuthorizeBar(store: store, mode: .flight, openOrders: { openOrders(.desk) })
        } else if draft != nil {
            FlightCaution("This plan was made at another port. Review it above before flying.")
                .accessibilityIdentifier("flight.blocked")
        }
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
}

// MARK: - Flight decisions

/// Adding owed ports back to the end of the plan, held while the captain
/// reads what it costs: a backup load or another leg's timing.
struct AddOwedBack: Equatable {
    let id = UUID()
    /// The plan on screen when the captain asked.
    let from: VoyageDraft
    /// The plan confirming saves.
    let next: VoyageDraft
    /// Backup loads the new last stop can't keep, named.
    let drops: [String]
    /// Legs whose departure timing changes, in a line each.
    let retimed: [String]
    let witness: PlanWitness

    @MainActor init(from: VoyageDraft, next: VoyageDraft, catalog: GameCatalog, witness: PlanWitness) {
        self.from = from
        self.next = next
        drops = from.backupsLost(in: next, catalog)
        // The same check as `FlightDetour.changes`, kept typed here.
        retimed = from.stops.compactMap { stop in
            guard let moved = next.stop(stop.key), moved.departure != stop.departure || moved.waitSeconds != stop.waitSeconds else {
                return nil
            }
            return "The leg to \(catalog.portName(stop.port)) changes its departure timing."
        }
        self.witness = witness
    }

    @MainActor
    func dialog(_ catalog: GameCatalog, confirm: @escaping @MainActor () -> Void) -> GameDialog {
        let now = RouteSketch(from.itinerary, from: from.origin)
        let after = RouteSketch(next.itinerary, from: next.origin, against: from.itinerary)
        let owed = next.ports.filter { !from.ports.contains($0) }
        return GameDialog("Add the owed ports back?", department: "Flight · \(catalog.portName(from.origin))",
                          reading: "Plan edit · signs at departure", width: 620, identifier: "flight.addBack.plate",
                          actions: [GameDialogAction("Add them back", id: "flight.addBack.confirm",
                                                     role: drops.isEmpty ? .standard : .destructive,
                                                     help: "Plans \(VoyageChoiceText.route(after, catalog)). Nothing signs until each leg departs.") {
                              confirm()
                          }],
                          cancel: GameDialogCancel("Keep the plan", id: "flight.addBack.keep"))
            .emblem { WorldBadge(port: owed.first ?? from.origin, catalog: catalog, size: 56).frame(width: 64, height: 64) }
            .details {
                VStack(alignment: .leading, spacing: 10) {
                    RouteCard(title: "Now · keep the plan", subtitle: "Planned, not signed or bought", route: now, against: nil,
                              role: nil, catalog: catalog)
                    RouteCard(title: "Add them back", subtitle: nil, route: after, against: now,
                              role: drops.isEmpty ? .standard : .destructive, catalog: catalog, drops: drops, changes: retimed,
                              keeps: VoyageChoiceText.keptWork(from, in: next.itinerary, catalog))
                    PlateLine(.stays, "Signed freight stays signed and is still owed at its port either way.")
                }
            }
    }
}

/// A chart pick that leaves planned stops or signed freight behind,
/// frozen as asked: the plan it was worked out from and what it costs.
struct DetourQuestion: Equatable {
    let id = UUID()
    let detour: FlightDetour
    let witness: PlanWitness

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }

    @MainActor
    func dialog(via: @escaping @MainActor () -> Void, only: @escaping @MainActor () -> Void) -> GameDialog {
        let catalog = detour.catalog
        let plan = detour.plan
        let name = catalog.portName(detour.port)
        let now = RouteSketch(plan.itinerary, from: plan.origin)
        // Flying elsewhere first delays freight owed down the route, so the
        // detour never answers Return; it warns when it gives work up.
        let lost = detour.detour.map { VoyageChoiceText.losses(plan, to: $0.itinerary, catalog) } ?? (all: [], notes: [])
        let viaRole: GameDialogAction.Role = lost.all.isEmpty ? .standard : .destructive
        var actions: [GameDialogAction] = []
        if let next = detour.detour {
            let route = RouteSketch(next.itinerary, from: next.origin, against: plan.itinerary)
            let drops = lost.all.isEmpty ? "" : " Drops \(lost.all.count == 1 ? "1 item" : "\(lost.all.count) items")."
            actions.append(GameDialogAction(detour.keepLabel, id: "flight.detour.via", role: viaRole,
                                            help: "Plans \(VoyageChoiceText.route(route, catalog)).\(drops) Nothing signs until each leg departs.") { via() })
        }
        actions.append(GameDialogAction(detour.replaceLabel, id: "flight.detour.only", role: .destructive, isEnabled: detour.only != nil,
                                        help: detour.only == nil ? "This plan can’t be replaced here."
                                            : "Replace the plan with one stop at \(name). Signed freight stays aboard and owed.") { only() })
        return GameDialog("Fly to \(name) instead?", department: "Flight · \(catalog.portName(plan.origin))",
                          reading: "Plan · signs at departure", width: 820, identifier: "flight.detour",
                          actions: actions, cancel: GameDialogCancel("Keep the plan", id: "flight.detour.keep"))
            .emblem { WorldBadge(port: detour.port, catalog: catalog, size: 56).frame(width: 64, height: 64) }
            .details {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(detour.signed.enumerated()), id: \.offset) { _, owed in
                        PlateLine(.signed, "Signed for \(catalog.portName(owed.port)) and still owed there: \(OwedText.lots(owed.lots, catalog: catalog)).")
                    }
                    RouteCard(title: "Now · keep the plan", subtitle: "Planned, not signed or bought", route: now, against: nil,
                              role: nil, catalog: catalog)
                    if let next = detour.detour {
                        RouteCard(title: detour.keepLabel, subtitle: nil,
                                  route: RouteSketch(next.itinerary, from: next.origin, against: plan.itinerary), against: now,
                                  role: viaRole, catalog: catalog, drops: lost.all,
                                  changes: detour.notes.filter { !lost.notes.contains($0) },
                                  keeps: VoyageChoiceText.keptWork(plan, in: next.itinerary, catalog))
                    }
                    if let single = detour.only {
                        RouteCard(title: detour.replaceLabel, subtitle: nil,
                                  route: RouteSketch(single.itinerary, from: single.origin, against: plan.itinerary), against: now,
                                  role: .destructive, catalog: catalog, drops: detour.droppedWork,
                                  signed: detour.dropped.isEmpty && !detour.signed.isEmpty
                                    ? ["Planning only \(name) leaves that freight with no stop to deliver it."] : [])
                    }
                    if detour.detour == nil {
                        PlateLine(.unoffered, "Flying to \(name) first, then on, isn’t offered. " + detour.notes.joined(separator: " "))
                    }
                    if detour.only == nil {
                        PlateLine(.unoffered, "Planning only \(name) isn’t offered. This plan can’t be replaced here.")
                    }
                    PlateLine(.stays, "Cargo aboard stays aboard, and signed freight stays signed and owed at its port, either way.")
                }
            }
    }
}
