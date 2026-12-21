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

    // Everything the captain chose lives in the shared voyage draft. Only
    // the frozen preview and the last command result belong to this view.
    private var draft: VoyageDraft? { store.voyageDraft }
    private var review: VoyageReview? { store.voyageReview() }
    private var here: Bool { draft?.origin == store.state.player.currentStation }
    private var destination: StationID? { here ? draft?.destination : nil }
    private var burnProfile: BurnProfile { draft?.burn ?? .economy }
    private var preferWindow: Bool { draft?.timing == .window }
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
    private var boardingTime: GameTime? {
        if draft?.firstLegCabin != nil, case .at(let time) = draft?.timing { return time }
        return nil
    }
    private var goods: PurchaseLimit? { here ? draft?.goods.first : nil }

    /// Change the first leg of the saved plan.
    private func editFirst(_ change: @escaping (inout ItineraryStop) -> Void) {
        store.editVoyage { try $0.updateFirst(change) }
    }

    private var ship: ShipState? { store.state.player.boardedShip }
    private var origin: StationDefinition? {
        store.state.player.currentStation.flatMap { store.catalog.stations[$0] }
    }
    private var destinations: [StationDefinition] {
        store.catalog.destinations(from: store.state.player.currentStation)
    }

    private func quote(_ id: StationID, _ profile: BurnProfile, at seconds: Int64? = nil) -> TransferQuote? {
        projection.quote(id, profile, at: seconds.map { GameTime(elapsedSeconds: $0) } ?? boardingTime)
    }

    /// A port without planned work just changes the route. Otherwise the
    /// captain chooses whether to keep, replace or extend the itinerary.
    private func select(_ station: StationID) {
        guard station != destination else { return }
        console()
        preview = nil
        feedback = nil
        if let choice = store.proposeVoyage(PlannerIntent(destination: station, burn: burnProfile)) {
            navigation.choice = choice
        }
    }

    /// Open on a route the active ship can fly. Keep the selection stable as
    /// the live market and transfer windows change under the player's hands.
    private func chooseFirstRoute() {
        // Only an empty berth gets a suggested first leg. A plan from
        // another port stays as it is for the captain to review.
        guard draft == nil, store.state.player.currentStation != nil, !store.state.isTravelling else { return }
        func plan(_ port: StationID, _ burn: BurnProfile, window: Bool = false) {
            store.proposeVoyage(PlannerIntent(destination: port, burn: burn, preferWindow: window))
        }
        if case .window(let route, _) = store.forecasts.assistance {
            plan(StationID(rawValue: route.destination.rawValue), route.burnProfile, window: true)
            return
        }
        for profile in [BurnProfile.standard, .economy] {
            let options = destinations.compactMap { station -> (StationID, Int64)? in
                guard let plan = quote(station.id, profile), plan.feasibility == .feasible else { return nil }
                return (station.id, plan.flightDurationSeconds)
            }
            if let first = options.min(by: { $0.1 < $1.1 }) {
                plan(first.0, profile)
                return
            }
        }
        let fallback = destinations.compactMap { station -> (StationID, Int)? in
            guard let plan = quote(station.id, .economy), plan.feasibility != .invalidRequest else { return nil }
            return (station.id, plan.fuelRequired)
        }.min { $0.1 < $1.1 }?.0 ?? destinations.first?.id
        if let fallback { plan(fallback, .economy) }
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
        .onAppear(perform: chooseFirstRoute)
        .onChange(of: draft?.destination == nil) { if draft?.destination == nil { chooseFirstRoute() } }
        .voyageChoice($navigation.choice, store: store)
        .selectionSound(burnProfile)
        .background(Color(red: 0.008, green: 0.026, blue: 0.045))
    }

    private func chart(_ plan: TransferQuote?, origin: StationDefinition?, station: StationDefinition?) -> some View {
        var choose: ((StationID) -> Void)?
        if here || draft == nil { choose = { select($0) } }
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
        if let cabin, offer == nil, goods == nil {
            CabinFlightPanel(store: store, booking: cabin, scheduled: boardingTime, quotes: plans,
                             burn: Binding(get: { burnProfile }, set: { value in editFirst { $0.burn = value } }),
                             preview: $preview, review: review, edit: goBack)
        } else {
            cargoControls(station: station, plans: plans, selected: selected, compact: compact)
        }
    }

    private func cargoControls(
        station: StationDefinition?, plans: [TransferQuote], selected: TransferQuote?, compact: Bool
    ) -> some View {
        let padding: CGFloat = compact ? 14 : 20
        let later = preview == nil && preferWindow ? selected.flatMap(nextWindow) : nil
        let active = later ?? selected
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 13 : 18) {
                    if let station, let origin {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("TRANSFER FROM \(store.catalog.portName(origin.id).uppercased())")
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
                    }
                    if !compact { Divider().overlay(PortPalette.seam) }
                    profiles(plans)
                        .portHint(preview == nil && store.state.orders.active == nil ? active.flatMap {
                            PortHint.reserve($0, fuel: ship?.fuel ?? 0)
                        } : nil)
                    if let selected {
                        if let preview, let origin, let station {
                            FlightProgress(
                                departure: selected.departureElapsedSeconds, arrival: selected.arrivalElapsedSeconds,
                                clock: preview.clock, trajectory: store.catalog.trajectory(
                                    from: origin.id, to: station.id, departure: selected.departureElapsedSeconds,
                                    arrival: selected.arrivalElapsedSeconds
                                ), contract: estimate(selected)?.manifest.contract, isPreview: true
                            )
                        }
                        if preview == nil {
                            if let station {
                                let trip = later ?? selected
                                WireAdvisory(state: store.state, catalog: store.catalog, destination: station.id,
                                             arrival: GameTime(elapsedSeconds: trip.arrivalElapsedSeconds),
                                             offer: offer, withinTank: trip.withinTank)
                            }
                            cargoChoices(later ?? selected)
                            if let cabin { combinedParty(cabin, flight: later ?? selected) }
                            if let later { window(current: selected, better: later) }
                        }
                        readout(selected)
                        if preview == nil, !preferWindow, let better = nextWindow(selected) {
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
                if let active, draft.map({ $0.timing == .now || $0.timing == .window }) ?? true,
                   let timing = MissionTiming(offer, flight: active) {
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
                    action(selected, atWindow: later)
                }
            }
            .padding(.horizontal, padding)
            .padding(.vertical, compact ? 10 : 14)
            .background(PortPalette.deepSteel)
        }
        .foregroundStyle(PortPalette.ink)
        .background(PortPalette.instrument)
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
        return Button { select(station.id) } label: {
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
                Text(preferWindow && preview == nil ? "Burn if leaving now" : "Burn profile").font(.headline)
                Spacer()
                if let ship {
                    Label("\(ship.fuel) / \(ship.fuelCapacity) fuel", systemImage: "fuelpump.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(PortPalette.secondaryInk)
                }
            }
            HStack(spacing: 6) {
                ForEach(plans, id: \.burnProfile) { option in
                    let selected = option.burnProfile == burnProfile
                    Button {
                        // A window plan looks for the new burn's window. The
                        // captain's timing never changes with the burn.
                        editFirst { $0.burn = option.burnProfile }
                        preview = preview?.changingBurn(to: option)
                        feedback = nil
                    } label: {
                        VStack(spacing: 5) {
                            Text(option.burnProfile.rawValue.capitalized)
                                .font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                                .foregroundStyle(selected ? PortPalette.brass : PortPalette.ink)
                            Text("\(option.fuelRequired) fuel")
                                .font(.system(.body, design: .monospaced, weight: .bold))
                                .foregroundStyle(option.feasibility == .feasible ? PortPalette.ink : PortPalette.warning)
                            Text(GameTimeText.interval(option.flightDurationSeconds))
                                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                            if let timing = MissionTiming(offer, flight: option) {
                                Text(timing.openAtDeparture ? timing.margin.label : "Job closed")
                                    .font(.system(.caption, design: .monospaced, weight: .semibold))
                                    .foregroundStyle(timing.openAtDeparture ? timing.margin.color : PortPalette.warning)
                                    .lineLimit(1).minimumScaleFactor(0.72)
                                    .accessibilityLabel("Delivery deadline")
                                    .accessibilityValue(timing.openAtDeparture ? timing.margin.label : "Job closed")
                            }
                            if let result = estimate(option) {
                                let missed = result.contractIssue != nil
                                Text(missed ? "No job" : result.net.netText)
                                    .font(.system(.caption, design: .monospaced, weight: .bold))
                                    .foregroundStyle(missed ? PortPalette.warning : result.net.netColor)
                                Text(missed ? "Try spot" : result.ratePerDay.rateText)
                                    .font(.caption2).foregroundStyle(PortPalette.secondaryInk)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            } else {
                                Text(option.withinTank ? "—" : "Out of range")
                                    .font(.caption).foregroundStyle(PortPalette.warning)
                            }
                        }
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(selected ? PortPalette.selected : PortPalette.deepSteel, in: RoundedRectangle(cornerRadius: 7))
                        .overlay { RoundedRectangle(cornerRadius: 7).stroke(selected ? PortPalette.brass : PortPalette.seam) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.console)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("flight.\(option.burnProfile.rawValue)")
                    .consoleHelp(option.withinTank ? "Compare this burn’s time, fuel and estimated earnings. You stay docked." : "Even a full tank cannot cover this burn. Compare a slower burn or a later window.")
                }
            }
        }
    }

    private func readout(_ plan: TransferQuote) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(preview == nil ? "Depart now" : "Preview only").font(.headline)
                Spacer()
                Text("\(plan.alignment.rawValue.capitalized) alignment")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(plan.alignment == .poor ? PortPalette.warning : PortPalette.good)
            }
            detail("Departure", GameTimeText.stamp(GameTime(elapsedSeconds: plan.departureElapsedSeconds)))
            detail("Arrival", GameTimeText.stamp(GameTime(elapsedSeconds: plan.arrivalElapsedSeconds)))
            detail("Arrival reserve", plan.withinTank ? "\(plan.projectedArrivalFuel) units" : "—")
            if let value = fuelValue(plan.fuelRequired) {
                detail("Fuel at local price", "\(value.formatted()) cr")
            }
            if let ship, plan.withinTank {
                let wear = ship.wear(for: plan.burnProfile, duration: plan.arrivalElapsedSeconds - plan.departureElapsedSeconds)
                detail("Arrival condition", "\(ship.condition - wear)%  ·  \(wear) wear")
                if let system = ship.system { detail(system.spec.name, system.spec.effects) }
                if ship.fuelPenalty > 0 { caution(ship.efficiencyLabel + ". Service available in Hangar.") }
            }
            if let forecast = estimate(plan) {
                cargoForecast(forecast)
                onward(forecast)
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

    private func window(current: TransferQuote, better: TransferQuote) -> some View {
        let waitTime = better.departureElapsedSeconds - current.departureElapsedSeconds
        let difference = better.arrivalElapsedSeconds - current.arrivalElapsedSeconds
        let saved = current.fuelRequired - better.fuelRequired
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Next efficient window").font(.headline)
                Spacer()
                Button {
                    rehearse(better)
                } label: {
                    Label("Preview", systemImage: "play.circle")
                }
                .buttonStyle(.console)
                .foregroundStyle(PortPalette.brass)
                .accessibilityLabel("Preview flight at the next window")
            }
            detail("Wait", GameTimeText.interval(waitTime))
            detail("Departure", GameTimeText.stamp(GameTime(elapsedSeconds: better.departureElapsedSeconds)))
            detail("Arrival", GameTimeText.stamp(GameTime(elapsedSeconds: better.arrivalElapsedSeconds)))
            if let timing = MissionTiming(offer, flight: better) {
                AccountLine("Delivery margin", timing.margin.label, color: timing.margin.color)
            }
            if difference != 0 {
                detail("Compared with now", "\(GameTimeText.interval(abs(difference))) \(difference > 0 ? "later" : "earlier")")
            }
            detail("Burn", "\(better.fuelRequired) fuel")
            if let value = fuelValue(saved) {
                detail("Save at local price", "\(saved) fuel · \(value.formatted()) cr")
            } else {
                detail("Save", "\(saved) fuel")
            }
            if better.feasibility == .exceedsTankCapacity {
                caution("Even this window exceeds the tank. Try a different burn or an intermediate port.")
            } else {
                if better.feasibility == .insufficientCurrentFuel, let ship {
                    caution("You’ll still need \(better.fuelRequired - ship.fuel) more fuel at port to fly this window.")
                }
                detail("Arrival reserve", "\(better.projectedArrivalFuel) units")
                if let forecast = estimate(better) {
                    if let job = offer, forecast.manifest.contract != nil {
                        let before = job.payout(at: GameTime(elapsedSeconds: current.arrivalElapsedSeconds))
                        let after = job.payout(at: GameTime(elapsedSeconds: better.arrivalElapsedSeconds))
                        if before > after { caution("Waiting costs you \((before - after).credits) in bonuses.") }
                    }
                    cargoForecast(forecast)
                    onward(forecast)
                }
                Text("Markets and jobs advance while you wait. You’ll stay docked.")
                    .font(.caption).foregroundStyle(PortPalette.secondaryInk)
                if !preferWindow, draft?.firstLegCabin == nil {
                    Button("Plan to leave at this window") { store.editVoyage { try $0.setTiming(.window) } }
                        .buttonStyle(StationKeyStyle())
                        .disabled(store.state.orders.active != nil)
                        .accessibilityIdentifier("flight.planWindow")
                        .consoleHelp("Set the first leg to leave at the next efficient window. Nothing is bought or signed until it flies or you approve it.")
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private var purchaseCommand: GameCommand? {
        guard here, let draft, let goods = draft.goods.first else { return nil }
        return .buy(commodity: goods.item, quantity: goods.quantity, station: draft.origin, ship: draft.ship)
    }

    private var projection: FlightProjections {
        store.forecasts.flight(purchase: purchaseCommand, cabin: cabin, spareCargo: here ? draft?.spareCargo : nil,
                               preview: store.preview)
    }

    private var loading: CommandTransition? { projection.loading }
    private var loaded: GameState? { projection.loaded }

    private func rehearse(_ plan: TransferQuote) {
        guard let destination else { return }
        let options = BurnProfile.allCases.compactMap { quote(destination, $0, at: plan.departureElapsedSeconds) }
        let comparison = FlightComparison(options: options, loaded: loaded, offer: offer, catalog: store.catalog, cabin: cabin,
                                          spareCargo: here ? draft?.spareCargo : nil)
        preview = FlightPreview(quote: plan, playing: !reduceMotion, comparison: comparison)
    }

    private func estimate(_ flight: TransferQuote) -> VoyageForecast? {
        guard flight.withinTank else { return nil }
        if let preview { return preview.comparison?.forecasts[flight.burnProfile] }
        return projection.forecast(flight, offer: offer)
    }

    private func nextWindow(_ flight: TransferQuote) -> TransferQuote? {
        guard let destination, let seconds = flight.nextEfficientDepartureElapsedSeconds else { return nil }
        return quote(destination, flight.burnProfile, at: seconds)
    }

    @ViewBuilder private func cargoChoices(_ flight: TransferQuote) -> some View {
        if let state = loaded, let ship = state.player.boardedShip {
            let jobs = state.board.offers.filter {
                $0.origin == state.player.currentStation && $0.destination == destination &&
                $0.lane.accepts(store.catalog.hulls[ship.hull]) &&
                $0.isOpen(at: state.currentTime) && ship.cargo[$0.commodity, default: 0] >= $0.quantity
            }
            if !jobs.isEmpty || offer != nil {
                VStack(alignment: .leading, spacing: 8) {
                    let layout = jobs.count > 1 ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 7))
                    layout {
                        saleChoice(nil, flight: flight)
                        ForEach(jobs) { job in saleChoice(job, flight: flight) }
                    }
                    if let selected = offer, jobs.contains(selected),
                       selected.isOpen(at: GameTime(elapsedSeconds: flight.departureElapsedSeconds)) {
                        let arrival = GameTime(elapsedSeconds: flight.arrivalElapsedSeconds)
                        let pay = selected.freightPayout(at: arrival)
                        if let guest = selected.lane.passenger, pay > 0 {
                            AccountLine("Passenger · \(guest.name)", guest.fare.credits, color: PortPalette.good)
                        }
                        AccountLine("Lock \(selected.quantity) × \(store.catalog.good(selected.commodity))", pay > 0 ? pay.credits : "Too late",
                                    color: pay > 0 ? PortPalette.good : PortPalette.warning)
                    }
                    if let offer {
                        if !jobs.contains(offer) {
                            caution("The selected job is no longer open. Choose current terms before departure.")
                        } else {
                            CampaignTerms(offer: offer, state: store.state, catalog: store.catalog)
                            FreightPostingLine(offer: offer)
                            AccountLine("Deliver by", GameTimeText.deadline(offer.dueAt))
                            let timing = MissionTiming(offer, flight: flight)
                            bonusLine("Priority", bonus: offer.lane.priorityBonus, by: offer.priorityBy, timing: timing)
                            bonusLine("Early", bonus: offer.lane.earlyBonus, by: offer.earlyBy, timing: timing)
                        }
                    }
                }
            }
        }
        if let goods {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Planned purchase").font(.callout.bold())
                    VoyageStatusTag(status: .proposed)
                    Spacer()
                    Button("Remove") { editFirst { $0.purchases.removeAll() } }
                        .buttonStyle(.console).foregroundStyle(PortPalette.brass)
                        .accessibilityIdentifier("flight.removeLoad")
                        .consoleHelp("Remove the proposed purchase. Any job stays in your plan.")
                }
                CargoName(item: goods.item, catalog: store.catalog, quantity: goods.quantity)
                if let held = ship?.cargo[goods.item], held > 0 {
                    AccountLine("Already aboard", "\(held) × \(store.catalog.good(goods.item))")
                }
                if let loading {
                    switch loading.result {
                    case .accepted(.bought(_, _, let total)):
                        AccountLine("New order", total.credits)
                        AccountLine("Cash after loading", loading.state.player.credits.credits)
                    case .rejected(let error): caution(error.message)
                    default: EmptyView()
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

    private func saleChoice(_ job: FreightOffer?, flight: TransferQuote) -> some View {
        let selected = job == offer
        let forecast = projection.forecast(flight, offer: job)
        return Button {
            feedback = nil
            guard job != offer else { return }
            if let job {
                if let choice = store.proposeVoyage(PlannerIntent(destination: job.destination, burn: burnProfile, job: job)) {
                    navigation.choice = choice
                }
            } else if let offer {
                editFirst { $0.offer = nil }
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? PortPalette.brass : PortPalette.secondaryInk)
                    // What is hauled never truncates. The lane name may.
                    Text(job.map { "\($0.quantity) × \(store.catalog.good($0.commodity))" } ?? "Spot market")
                        .font(.callout.bold()).fixedSize()
                }
                if let job {
                    Text(job.lane.name).font(.caption).foregroundStyle(PortPalette.secondaryInk)
                        .lineLimit(1).truncationMode(.tail)
                }
                if let forecast, flight.withinTank, forecast.contractIssue == nil {
                    Text("\(forecast.net.netText) est. net").font(.system(.caption, design: .monospaced, weight: .bold))
                        .foregroundStyle(forecast.net.netColor)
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
    }

    @ViewBuilder private func cargoForecast(_ plan: VoyageForecast) -> some View {
        let manifest = plan.manifest
        if let error = plan.contractIssue {
            if let offer, offer.isOpen(at: preview?.comparison?.pricedAt ?? store.state.currentTime),
               plan.quote.departureElapsedSeconds > offer.acceptUntil.elapsedSeconds {
                caution("The order closes during the wait. These estimates use spot prices.")
            } else {
                caution(error.message + " Showing spot terms.")
            }
        }
        if let job = manifest.contract {
            LicenseLine(record: store.state.captain, role: "Signatory")
            if let site = store.catalog.construction(for: job.lane) {
                let date = GameTime(elapsedSeconds: plan.quote.arrivalElapsedSeconds).addingDays(SettlementPlan.installationDays)
                detail(site.name, "Opens " + GameTimeText.day(date))
            }
            if let guest = manifest.passenger {
                detail("Passenger · \(guest.name)", guest.fare.credits)
            }
            let freight = job.freightPayout(at: GameTime(elapsedSeconds: plan.quote.arrivalElapsedSeconds))
            detail("Order · \(job.quantity) × \(store.catalog.good(job.commodity))", freight.credits)
        }
        ForEach(manifest.forecastSales.filter { $0.kind == .spot }, id: \.basis.commodity) { sale in
            detail("Spot · \(sale.basis.quantity) × \(store.catalog.good(sale.basis.commodity))", sale.proceeds.credits)
        }
        if manifest.cargo.isEmpty {
            Text("Empty hold. This flight earns no cargo revenue.")
                .font(.caption).foregroundStyle(PortPalette.secondaryInk)
        } else {
            detail("Estimated sales", "\(manifest.forecastQuantity) / \(manifest.quantity) items")
            detail("Cost of those lots", manifest.forecastSales.reduce(0) { $0 + $1.basis.cost }.credits)
        }
        if plan.unsold > 0 { caution("\(plan.unsold.itemCount) may remain aboard. Unsold costs carry forward.") }
        detail("Elapsed incl. wait", GameTimeText.interval(plan.elapsedSeconds))
        detail("Fuel to buy", "\(plan.fuelToBuy) units · \(plan.topUpCost.credits)")
        if let budget = preview?.comparison?.availableCredits ?? loaded?.player.credits, plan.topUpCost > budget {
            caution("Short \((plan.topUpCost - budget).credits) for tank fuel.")
        }
        HStack(alignment: .firstTextBaseline) {
            Text(manifest.forecastSales.contains { $0.kind == .spot } ? "Est. with spot sales" : "Est. net")
                .font(.callout.bold())
                .help("Spot sales are optional. Cargo you keep stays aboard at its original cost.")
            Spacer()
            Text(plan.net.netText).foregroundStyle(plan.net.netColor).font(.system(.headline, design: .monospaced, weight: .bold))
            Text(plan.ratePerDay.rateText).font(.caption.weight(.semibold)).foregroundStyle(PortPalette.secondaryInk)
        }
    }

    @ViewBuilder private func onward(_ forecast: VoyageForecast) -> some View {
        let flight = forecast.quote
        if flight.destination.rawValue == "station.mercury-helios-forge", flight.withinTank, let loaded {
            let venus = StationID(rawValue: "station.venus-aerostat-exchange")
            let mercury = StationID(rawValue: flight.destination.rawValue)
            if let route = store.transferPlanner.onwardEconomy(
                after: flight, to: venus, state: loaded, catalog: store.catalog, unloading: forecast.manifest.forecastSales
            ) {
                let wait = route.departureElapsedSeconds - flight.arrivalElapsedSeconds
                let units = max(0, route.fuelRequired - flight.projectedArrivalFuel)
                let rate = store.catalog.stations[mercury]?.services.propellantUnitPrice ?? 0
                VStack(alignment: .leading, spacing: 6) {
                    Label("Mercury → Venus", systemImage: "arrow.uturn.backward")
                        .font(.callout.bold()).foregroundStyle(PortPalette.brass)
                    Text(wait == 0 ? "Economy can leave as soon as you dock." : "Wait \(GameTimeText.interval(wait)) for Economy. Depart \(GameTimeText.stamp(GameTime(elapsedSeconds: route.departureElapsedSeconds))).")
                    Text("After forecast sales · \(route.fuelRequired) fuel for the return. Buy \(units) at Mercury for \((units * rate).credits).")
                }.font(.caption).foregroundStyle(PortPalette.secondaryInk)
            } else {
                caution("No Economy return to Venus fits this tank, even at the next window.")
            }
        }
    }

    /// Fly the plan's next leg by hand or approve it as orders. The
    /// buttons carry exactly the plan's terms as the engine quotes them.
    @ViewBuilder private func action(_ candidate: TransferQuote?, atWindow: TransferQuote?) -> some View {
        if let candidate, let reason = unavailableReason(candidate), store.state.orders.active == nil {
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

    private func unavailableReason(_ plan: TransferQuote?) -> String? {
        guard let plan else { return "No transfer available for this route." }
        switch plan.feasibility {
        case .feasible: return nil
        case .insufficientCurrentFuel: return "Load \(plan.fuelRequired - (ship?.fuel ?? 0)) more fuel units at port or choose a cheaper burn."
        case .exceedsTankCapacity: return "This burn exceeds the tank. Check the next window or try a shorter leg."
        case .invalidRequest: return "The route data is incomplete."
        }
    }

    /// Public parties flying with the job on the same crossing. Each keeps
    /// its own fare, bonus and connection deadline.
    private func combinedParty(_ cabin: CabinReservation, flight: TransferQuote) -> some View {
        let arrival = GameTime(elapsedSeconds: flight.arrivalElapsedSeconds)
        let connect = DeliveryMargin(arriving: arrival, by: cabin.dueAt)
        let early = DeliveryMargin(arriving: arrival, by: cabin.priorityBy)
        let fares = estimate(flight)?.manifest.forecastFares
        return VStack(alignment: .leading, spacing: 6) {
            InstrumentLabel(offer == nil ? "Passengers" : "Passengers · same crossing", tone: PortPalette.keyLight)
            CabinList(booking: cabin)
            AccountLine("Fares at arrival", (fares ?? cabin.fare).credits, color: PortPalette.good)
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
