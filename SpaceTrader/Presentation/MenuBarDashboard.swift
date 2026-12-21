import GameContent
import GameCore
import ServiceManagement
import SwiftUI

/// All dates come from the booking or approved orders. The panel never
/// projects a new quote or advances a separate copy of the captain.
struct MenuBarReadout {
    struct Countdown {
        let label: String
        let start: GameTime?
        let end: GameTime

        func fraction(at time: GameTime) -> Double? {
            guard let start, end > start else { return nil }
            let span = end.elapsedSeconds - start.elapsedSeconds
            return min(1, max(0, Double(time.elapsedSeconds - start.elapsedSeconds) / Double(span)))
        }
    }

    let heading: String
    let location: String
    let inSpace: Bool
    let port: StationDefinition?
    let countdown: Countdown?

    init(state: GameState, catalog: GameCatalog) {
        if let run = state.beltFlight {
            inSpace = true
            port = catalog.stations[run.hub]
            let phase = run.phase(at: state.currentTime)
            heading = "Belt · \(phase.rawValue)"
            let home = catalog.portName(run.hub)
            location = switch phase {
            case .outbound: "\(home) → \(run.name)"
            case .loading: run.name
            case .returning: "\(run.name) → \(home)"
            }
            countdown = Countdown(label: "Back", start: run.departure, end: run.arrival)
        } else if state.isTravelling, let arrival = state.bookedArrival {
            let passage = state.passage
            let trip = state.activeJourney
            let destination = trip?.destination ?? passage?.ticket.destination
            let origin = trip?.origin ?? passage?.leg.origin
            inSpace = passage.map { state.currentTime >= $0.leg.departure } ?? true
            port = (inSpace ? destination : origin).flatMap { catalog.stations[$0] }
            if let origin, let destination {
                location = "\(catalog.portName(origin)) → \(catalog.portName(destination))"
            } else {
                location = "In transit"
            }
            if let passage {
                let phase = inSpace ? "Starliner" : passage.legIndex == 0 ? "At gate" : "Connecting"
                heading = "\(phase) · \(passage.legIndex + 1)/\(passage.ticket.legs.count)"
            } else if let cabin = trip?.manifest.passengers?.booking {
                heading = trip?.manifest.contract == nil ? cabin.seatLabel : "Job · " + cabin.seatLabel
            } else {
                heading = "In flight"
            }
            countdown = Countdown(label: "ETA", start: trip?.departedAt ?? passage?.bookedAt, end: arrival)
        } else {
            inSpace = false
            port = state.player.currentStation.flatMap { catalog.stations[$0] }
            location = port?.displayName ?? "At port"
            heading = state.player.boardedShip == nil ? "On foot" : "Docked"
            if let run = state.orders.active, let end = run.nextCheck {
                let title = run.retrySale != nil ? "Recheck bid" : run.retryDeparture != nil ? "Recheck load" : "Departs"
                countdown = Countdown(label: run.leg == nil ? "Expires" : title, start: run.issued, end: end)
            } else {
                countdown = nil
            }
        }
    }
}

struct MenuBarDashboard: View {
    let currentStore: () -> GameStore
    private var store: GameStore { currentStore() }
    let updates: MacUpdates
    let reviewUpdate: () -> Void
    let showGame: (_ orders: Bool) -> Void
    private var state: GameState { store.state }

    var body: some View {
        VStack(spacing: 0) {
            if store.needsLicense {
                registration
            } else {
                let reading = MenuBarReadout(state: state, catalog: store.catalog)
                panorama(reading)
                instruments
                if let countdown = reading.countdown { timing(countdown) }
                DockRule()
                orders
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.bottom, 10)
            }
            controls
            if let version = updates.availableVersion {
                DockRule()
                Button(action: reviewUpdate) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("Update to \(version)").fontWeight(.semibold)
                        Spacer()
                        Text("Review").foregroundStyle(PortPalette.secondaryInk)
                        Image(systemName: "chevron.right")
                    }
                    .padding(.horizontal, 15).padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .font(.system(size: 13))
                .buttonStyle(.console)
                .foregroundStyle(PortPalette.keyLight)
                .disabled(!updates.canCheck)
                .accessibilityIdentifier("menu.update")
            }
            DockRule()
            HStack(spacing: 12) {
                LoginItemControl()
                Spacer(minLength: 0)
                Button { NSApp.terminate(nil) } label: {
                    Label("Quit", systemImage: "power").frame(minHeight: 26)
                }
                .buttonStyle(.console)
                .help("Quit An Orbit of My Own")
                .accessibilityIdentifier("menu.quit")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(PortPalette.secondaryInk)
            .padding(.horizontal, 15).padding(.vertical, 7)
            .background(PortPalette.deepSteel)
        }
        .frame(width: 356)
        .fixedSize(horizontal: true, vertical: true)
        .background(PortPalette.instrument)
        .foregroundStyle(PortPalette.ink)
        .tint(PortPalette.keyLight)
        .preferredColorScheme(.dark)
    }

    private var registration: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(CaptainOrigin.ownName.keepsake.rawValue)
                .resizable().scaledToFill().frame(width: 356, height: 132).clipped()
                .accessibilityHidden(true)
            HStack(spacing: 12) {
                Image(AssetManifest.independentWings.rawValue)
                    .resizable().frame(width: 49, height: 49).clipShape(ClippedPlate())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("An Orbit of My Own").font(.system(size: 24, weight: .heavy).width(.condensed))
                    Text("Sign your license to start the clock.")
                        .font(.callout).foregroundStyle(PortPalette.secondaryInk)
                }
            }.padding(.horizontal, 14)
        }.padding(.bottom, 14)
    }

    private func panorama(_ reading: MenuBarReadout) -> some View {
        ZStack(alignment: .topLeading) {
            if state.beltFlight != nil, let region = store.catalog.belt {
                Image(region.background).resizable().interpolation(.none)
                    .scaledToFill().accessibilityHidden(true)
            } else if reading.inSpace {
                space(reading.port)
            } else if let apron = reading.port?.interior?.apron {
                Image(apron.rawValue).resizable().scaledToFill().accessibilityHidden(true)
            }
            LinearGradient(colors: [.black.opacity(0.88), .black.opacity(0.50), .clear],
                           startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.56))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    InstrumentLabel(reading.heading, tone: PortPalette.good)
                    Spacer(minLength: 0)
                    if state.isPaused || store.isReviewingOrders {
                        InstrumentLabel(state.isPaused ? "Paused" : "Clock held", tone: PortPalette.keyLight)
                    } else if !store.canCompress {
                        InstrumentLabel(store.paceLabel, tone: PortPalette.keyLight)
                    }
                    Text(GameTimeText.day(state.currentTime))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                }
                Text(reading.location)
                    .font(.system(size: 26, weight: .heavy).width(.condensed))
            }
            .lineLimit(1).minimumScaleFactor(0.78)
            .shadow(color: .black, radius: 2)
            .padding(.horizontal, 14).padding(.top, 11)
            .accessibilityElement(children: .combine)
            Group {
                if state.passage != nil {
                    Image(AssetManifest.starlinerDocked.rawValue).resizable().scaledToFit()
                } else if let ship = state.player.boardedShip, let hull = store.catalog.hulls[ship.hull] {
                    ShipPortrait(finish: ShipFinish(hull, ship: ship))
                }
            }
            .frame(width: 198, height: 83, alignment: reading.inSpace ? .center : .bottom)
            .shadow(color: .black.opacity(0.88), radius: 4, y: 4)
            .position(x: reading.inSpace ? 140 : 178, y: 97)
            .accessibilityHidden(true)
        }
        .frame(width: 356, height: 147)
        .clipped()
        .overlay(alignment: .bottom) { DockRule() }
    }

    private func space(_ destination: StationDefinition?) -> some View {
        ZStack(alignment: .bottomTrailing) {
            LinearGradient(colors: [PortPalette.deepSteel, .black, PortPalette.selected],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Canvas { context, size in
                for i in 0..<60 {
                    let x = CGFloat((i * 53) % 101) / 101 * size.width
                    let y = CGFloat((i * i * 7) % 103) / 103 * size.height
                    let radius = CGFloat(i % 3 + 1) * 0.55
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: radius, height: radius)),
                                 with: .color(.white.opacity(0.63)))
                }
            }
            if let art = destination?.visualIdentity.homeIconAssetName ?? destination?.visualIdentity.mapIconAssetName {
                Image(art).resizable().interpolation(.none).scaledToFit()
                    .frame(width: 182, height: 182)
                    .offset(x: 58, y: 65)
            }
        }
        .frame(width: 356, height: 147)
        .accessibilityHidden(true)
    }

    private var instruments: some View {
        let ship = state.player.boardedShip
        return VStack(spacing: 11) {
            if let record = state.captain {
                LicenseLine(record: record, role: "Captain")
                    .accessibilityIdentifier("menu.captain")
            }
            HStack(spacing: 12) {
                Text(state.passage != nil ? "Starliner passenger" : ship?.displayName ?? "Passenger concourse")
                    .font(.system(size: 17, weight: .bold)).lineLimit(1)
                Spacer(minLength: 0)
                Text(state.player.credits.credits)
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .foregroundStyle(PortPalette.brass)
                    .lineLimit(1).minimumScaleFactor(0.72).layoutPriority(1)
                    .accessibilityLabel("Balance, \(state.player.credits.credits)")
            }
            if let ship {
                HStack(spacing: 22) {
                    let hold = store.catalog.cargoUnitsUsed(by: ship) + (state.activeJourney?.manifest.sealedUnits ?? 0)
                    meter("Hold", hold, ship.cargoCapacity, PortPalette.good)
                    meter("Fuel", ship.fuel, ship.fuelCapacity,
                          ship.fuel * 5 < ship.fuelCapacity ? PortPalette.warning : PortPalette.instrumentBlue)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private func meter(_ label: String, _ value: Int, _ capacity: Int, _ color: Color) -> some View {
        VStack(spacing: 6) {
            HStack {
                InstrumentLabel(label)
                Spacer()
                Text("\(value)/\(capacity)").font(.system(size: 13, weight: .semibold, design: .monospaced))
            }
            ResourceGauge(value: value, capacity: capacity, color: color)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(value) of \(capacity)")
    }

    private func timing(_ countdown: MenuBarReadout.Countdown) -> some View {
        let rate = store.mapClock.rate
        let remaining = max(0, countdown.end.elapsedSeconds - state.currentTime.elapsedSeconds)
        let fraction = countdown.fraction(at: state.currentTime)
        return VStack(spacing: 9) {
            HStack(spacing: 8) {
                Text("\(countdown.label) \(GameTimeText.stamp(countdown.end))")
                Spacer(minLength: 0)
                if rate > 0 {
                    let seconds = Int64(ceil(Double(remaining) / rate))
                    Text("\(GameTimeText.wallCountdown(seconds)) left")
                } else {
                    Text("\(GameTimeText.interval(remaining)) left")
                }
            }
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .lineLimit(1).minimumScaleFactor(0.8)
            if let fraction {
                ResourceGauge(value: Int(fraction * 10_000), capacity: 10_000, color: PortPalette.brass)
            }
            HStack(spacing: 8) {
                InstrumentLabel("Speed")
                Spacer(minLength: 0)
                Picker("Clock speed", selection: Binding(get: { store.clockSpeed }, set: store.setClockSpeed)) {
                    ForEach(GameClockSpeed.allCases, id: \.self) { speed in Text(speed.label).tag(speed) }
                }
                .labelsHidden().pickerStyle(.segmented)
                .disabled(store.isReviewingOrders)
                .help("Time returns to ×1 while away")
                if let fraction {
                    Spacer(minLength: 0)
                    Text("\(GameTimeText.percentComplete(fraction))%")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundStyle(PortPalette.keyLight)
                        .frame(width: 40, alignment: .trailing)
                        .accessibilityLabel("\(GameTimeText.percentComplete(fraction)) percent complete")
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(PortPalette.deepSteel)
    }

    private var orders: some View {
        let unread = state.orders.unread
        let stopped = unread > 0 && state.orders.latest?.kind == .stopped
        return Button { showGame(true) } label: {
            HStack(spacing: 10) {
                Image(systemName: stopped ? "exclamationmark.triangle.fill" : "list.bullet.clipboard")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(stopped ? PortPalette.warning : PortPalette.keyLight)
                VStack(alignment: .leading, spacing: 3) {
                    Text(unread == 0 ? "Orders" : "Orders · \(unread) unread")
                        .font(.system(size: 14, weight: .semibold))
                    Text(orderSummary)
                        .font(.system(size: 13))
                        .foregroundStyle(stopped ? PortPalette.warning : PortPalette.secondaryInk)
                        .lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(PortPalette.secondaryInk)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .help("Review orders in the game")
        .accessibilityIdentifier("menu.orders")
    }

    private var orderSummary: String {
        let orders = state.orders
        if store.isReviewingOrders { return "Return to the open orders desk" }
        if let run = orders.active {
            switch run.instruction {
            case .standing(let terms):
                let outcome = orders.standing?.net.netText ?? ""
                let activity = run.retryDeparture == nil ? "Standing" : "Waiting"
                return "\(activity) · \(run.index)/\(terms.trips) landed · \(outcome)"
            case .purchase(let order):
                return "Buy \(order.buy.quantity) × \(store.catalog.good(order.buy.item)) up to \(order.buy.unitCeiling.credits) each"
            case .route(let legs):
                if run.retrySale != nil { return "Waiting for a buyer" }
                if run.retryDeparture != nil { return "Waiting for departure terms" }
                if run.usedAlternate == true, let other = run.leg {
                    return "Approved backup to " + store.catalog.portName(other.destination)
                }
                if let leg = run.leg { return "Leg \(run.index + 1) of \(legs.count) to \(store.catalog.portName(leg.destination))" }
            }
        }
        if let latest = orders.latest, orders.unread > 0 { return latest.message }
        let alerts = orders.watches.count
        if alerts > 0 { return "\(alerts) price \(alerts == 1 ? "alert" : "alerts") armed" }
        return state.isTravelling || state.player.boardedShip == nil ? "Set a price alert" : "Plan a route or set a price alert"
    }

    private var warning: String? {
        switch store.persistenceNotice {
        case .saveFailed: "Couldn’t save progress. Check the game before quitting."
        case .recoveredFromLoadFailure, .unavailableCaptain: "Couldn’t load this career. Check the license office."
        case .resumeFailed: "Couldn’t advance time. Check the game for details."
        default: nil
        }
    }

    private var controls: some View {
        HStack(spacing: 9) {
            if !store.needsLicense {
                Button { store.send(.setPaused(!state.isPaused)) } label: {
                    Label(state.isPaused ? "Resume" : "Pause", systemImage: state.isPaused ? "play.fill" : "pause.fill")
                }
                .buttonStyle(StationKeyStyle(height: 36))
                .disabled(store.isReviewingOrders)
                .help(store.isReviewingOrders ? "Close Orders to release the clock" :
                      state.isPaused ? "Resume time, including offline progress" : "Freeze time, including offline progress")
                .accessibilityIdentifier("menu.pause")
            }
            Button { showGame(false) } label: {
                Label(store.needsLicense ? "Open license office" : "Open game", systemImage: "macwindow")
            }
            .buttonStyle(StationKeyStyle(primary: true, height: 36))
            .accessibilityIdentifier("menu.open")
        }
        .padding(.horizontal, 14).padding(.bottom, 13)
    }
}

private struct LoginItemControl: View {
    @Environment(\.appearsActive) private var active
    @State private var status = SMAppService.Status.notRegistered
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Launch at login", isOn: Binding(
                get: { status == .enabled || status == .requiresApproval },
                set: setEnabled
            ))
            .toggleStyle(.checkbox)
            .accessibilityIdentifier("menu.login")
            #if SILENT_PREVIEW
            .disabled(true)
            .help("Login items are disabled in silent previews")
            #endif
            if status == .requiresApproval {
                Button("Approve in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    .buttonStyle(.link)
            } else if let error {
                Text(error).font(.caption).foregroundStyle(PortPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: active, initial: true) { _, _ in status = SMAppService.mainApp.status }
    }

    private func setEnabled(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        status = service.status
    }
}
