import GameCore
import SwiftUI

enum OrdersRequest: Sendable {
    /// The desk on its usual page: the log while orders run or news is
    /// unread, otherwise a new route or an alert.
    case desk
    /// The log, always: a standing report's own Orders key, which promises
    /// the line's record even once its news is read.
    case report
    case route(PlannerIntent)
    case alert(MarketTicket)
    case purchase(MarketTicket)
}

struct OrdersOpener: Sendable {
    var show: @MainActor @Sendable (OrdersRequest) -> Void
    @MainActor func callAsFunction(_ request: OrdersRequest) { show(request) }
}

extension EnvironmentValues {
    @Entry var openOrders = OrdersOpener { _ in }
}

/// Kept above the station, chart and both kinds of transit. Status is also a
/// key, so a report never covers the captain's active trading controls.
struct OrderControls: View {
    let store: GameStore
    var openCaptains: (() -> Void)?
    var followGuide: (() -> Void)?
    let openGuide: () -> Void
    @Environment(\.openOrders) private var open
    @Environment(\.openAccounts) private var accounts
    @Environment(\.consoleSound) private var console
    private var state: GameState { store.state }
    private var orders: CaptainOrders { state.orders }
    private var stopped: Bool { orders.latest?.kind == .stopped && orders.unread > 0 }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < (openCaptains == nil ? 700 : store.canCompress ? 945 : 875)
            HStack(spacing: compact ? 2 : 10) {
                Button { store.send(.setPaused(!state.isPaused)) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: state.isPaused ? "play.fill" : "pause.fill")
                        if !compact { Text(state.isPaused ? "Resume" : "Pause") }
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(state.isPaused ? PortPalette.actionInk : PortPalette.ink)
                    .padding(.horizontal, 10)
                    .frame(minWidth: 40, minHeight: 32)
                    .background(state.isPaused ? PortPalette.keyLight : PortPalette.keyTop, in: ClippedPlate(cut: 4))
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.console)
                .keyboardShortcut("p", modifiers: .command)
                .accessibilityLabel(state.isPaused ? "Resume simulation" : "Pause simulation")
                .accessibilityIdentifier("clock.toggle")
                .accessibilityValue(store.paceLabel)
                .help(state.isPaused ? "Resume time, including offline progress" : "Freeze time, including offline progress")
                TimelineView(.animation(minimumInterval: 1.0 / 15,
                                        paused: !store.isClockRunning || !store.canCompress)) { _ in
                    let date = store.canCompress
                        ? GameTime(elapsedSeconds: Int64(exactly: store.mapClock.current.rounded(.down)) ?? Int64.max)
                        : state.currentTime
                    HStack(spacing: 13) {
                        if !compact {
                            Text(store.clockSpeed == .x100 ? GameTimeText.day(date) : GameTimeText.stamp(date))
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(state.isPaused ? PortPalette.keyLight : PortPalette.ink)
                            Rectangle().fill(PortPalette.seam).frame(width: 1, height: 20)
                        }
                        if let followGuide, let step = store.firstVoyage, orders.unread == 0,
                           !state.isPaused, !store.showsReturnNotice, !store.isReviewingOrders {
                            VoyageKey(step: step, compact: compact, action: followGuide)
                        } else {
                            Button { open(.desk) } label: {
                                HStack(spacing: 8) {
                                    if !compact {
                                        Image(systemName: statusIcon).font(.system(size: 14, weight: .medium))
                                    }
                                    Text(status(compact: compact, at: date))
                                        .font(.system(size: compact ? 12 : 14, weight: .medium))
                                        .lineLimit(1).truncationMode(.tail)
                                }
                                .foregroundStyle(stopped ? PortPalette.warning :
                                                    orders.unread > 0 ? PortPalette.keyLight : PortPalette.secondaryInk)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.console)
                            .accessibilityIdentifier("orders.status")
                            .consoleHelp("Review the current orders, reports and interruptions.")
                        }
                    }
                }
                if proxy.size.width >= 490 {
                    Button { accounts.open() } label: {
                        Image(systemName: "chart.bar.xaxis")
                            .foregroundStyle(PortPalette.instrumentBlue)
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.console)
                    .accessibilityLabel("Accounts")
                    .accessibilityIdentifier("accounts.open")
                    .keyboardShortcut("l", modifiers: .command)
                    .help("Inspect cash flow, cargo value and savings goals. · ⌘L")
                }
                if store.canSave && (openCaptains == nil || proxy.size.width >= 470) {
                    SaveKey(store: store, compact: proxy.size.width < 700)
                }
                if let openCaptains {
                    CaptainsKey(compact: proxy.size.width < 600, open: openCaptains)
                }
                SoundKey()
                GuideKey(open: openGuide)
                if store.canCompress {
                    Menu {
                        ForEach(GameClockSpeed.allCases, id: \.self) { speed in
                            Button {
                                if speed != store.clockSpeed { console() }
                                store.setClockSpeed(speed)
                            } label: {
                                if speed == store.clockSpeed { Label(speed.label, systemImage: "checkmark") }
                                else { Text(speed.label) }
                            }
                            .accessibilityIdentifier("clock.speed.\(speed.rawValue)")
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "forward.fill").font(.caption)
                            Text(store.clockSpeed.label).font(.system(size: 14, weight: .bold, design: .monospaced))
                        }.foregroundStyle(PortPalette.instrumentBlue).frame(minWidth: 52, minHeight: 40)
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel("Travel speed \(store.clockSpeed.label)")
                    .accessibilityIdentifier("clock.speed")
                    .consoleHelp("Change the travel rate while playing. Away from the game, travel runs at ×1.")
                }
                Button { open(.desk) } label: {
                    HStack(spacing: 7) {
                        if !compact { Image(systemName: "list.bullet.clipboard.fill") }
                        Text("Orders")
                        if orders.unread > 0 {
                            Text("\(orders.unread)").font(.system(size: 12, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5).frame(minWidth: 19, minHeight: 19)
                                .foregroundStyle(PortPalette.actionInk)
                                .background(stopped ? PortPalette.warning : PortPalette.keyLight, in: ClippedPlate(cut: 3))
                        }
                        if !compact { Image(systemName: "chevron.right").font(.caption) }
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(PortPalette.keyLight).frame(minHeight: 44)
                    .padding(.horizontal, 5).contentShape(Rectangle())
                }
                .buttonStyle(.console)
                .fixedSize(horizontal: true, vertical: false)
                .keyboardShortcut("o", modifiers: .command)
                .accessibilityIdentifier("orders.open")
                .consoleHelp("Plan a route, trade while away or set a price alert. · ⌘O")
            }
            .lineLimit(1)
            .padding(.horizontal, compact ? 7 : 15)
            .background(LinearGradient(colors: [PortPalette.instrument, PortPalette.deepSteel],
                                       startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottom) { DockRule() }
        }
        .frame(height: 44)
        .sensoryFeedback(trigger: orders.latest?.id) { _, _ in
            switch orders.latest?.kind {
            case .stopped: .warning
            case .price, .filled, .arrived: .success
            default: nil
            }
        }
    }

    private var statusIcon: String {
        if stopped { return "exclamationmark.triangle.fill" }
        if orders.latest?.kind == .price && orders.unread > 0 { return "bell.fill" }
        if state.isPaused { return "pause.circle" }
        if orders.active != nil { return "point.topleft.down.to.point.bottomright.curvepath" }
        return "waveform.path"
    }

    /// The landing that ended a standing line speaks for the whole line:
    /// its count, how it ended and the line's total net, as the menu bar
    /// does. The entry keeps its own leg's net for the log and receipt.
    private func lineEnding(_ latest: OrderEntry, compact: Bool) -> String? {
        guard orders.active == nil, latest.kind == .arrived,
              let summary = orders.standing, let end = summary.end, end.id == latest.id else { return nil }
        let head = "\(summary.arrived)/\(summary.terms.trips) · \(StandingWakeText.ending(end))"
        if compact { return head }
        var parts = [head, "Total net \(summary.net.netText)"]
        if case .ended(_, let port?)? = StandingWake.stance(of: summary, in: state) {
            parts.append(store.catalog.portName(port))
        }
        return parts.joined(separator: " · ")
    }

    private func status(compact: Bool, at date: GameTime) -> String {
        if store.isReviewingOrders && !state.isPaused { return compact ? "Clock held" : "Clock held · Reviewing orders" }
        if let latest = orders.latest, orders.unread > 0,
           (latest.kind == .price || (orders.active == nil && [.stopped, .filled, .arrived].contains(latest.kind))) {
            if compact && stopped { return "Orders stopped" }
            if compact && latest.kind == .price { return "Price alert" }
            if let line = lineEnding(latest, compact: compact) { return line }
            return latest.message
        }
        if let flight = state.beltFlight {
            let prefix = state.isPaused ? "Paused · " : ""
            return prefix + flight.name + " · " + flight.phase(at: date).rawValue
        }
        if let run = orders.active {
            let prefix = state.isPaused && !compact ? "Paused · " : ""
            switch run.instruction {
            case .standing(let terms):
                let destination = state.activeJourney.map { store.catalog.portName($0.destination) }
                let action = destination ?? (run.retryDeparture != nil ? "Waiting for work" : "Ready")
                let total = orders.standing?.net.netText ?? ""
                if compact { return "\(run.index)/\(terms.trips) · \(action)" }
                return "\(prefix)Standing · \(run.index)/\(terms.trips) landed · \(total) · \(action)"
            case .purchase(let order):
                let left = GameTimeText.interval(order.through.elapsedSeconds - date.elapsedSeconds)
                if compact { return "Buy \(store.catalog.good(order.buy.item)) · \(left)" }
                return "\(prefix)Buy \(order.buy.quantity) × \(store.catalog.good(order.buy.item)) · \(left) left"
            case .route(let legs):
                guard let leg = run.leg else { return "Check orders" }
                let port = store.catalog.portName(leg.destination)
                // FlightProgress owns the live countdown. A second timer
                // could refresh a frame later, several game days at ×100.
                let label = "\(prefix)Leg \(run.index + 1)/\(legs.count) · \(port)"
                if let arrival = state.activeJourney?.arrivesAt {
                    if compact { return "\(port) · \(GameTimeText.day(arrival))" }
                    return "\(label) · ETA \(GameTimeText.stamp(arrival))"
                }
                if let retry = run.retrySale {
                    let wait = GameTimeText.interval(max(0, retry.elapsedSeconds - date.elapsedSeconds))
                    return "\(prefix)Holding cargo · Recheck in \(wait)"
                }
                let left = GameTimeText.interval(leg.departure.elapsedSeconds - date.elapsedSeconds)
                if compact { return "\(port) · \(left)" }
                return "\(label) · Depart in \(left)"
            }
        }
        if state.isPaused { return compact ? "Paused" : "Paused · Time stays frozen while away" }
        if compact { return GameTimeText.stamp(date) }
        let watches = orders.watches.count
        if watches > 0 { return "\(watches) price \(watches == 1 ? "alert" : "alerts") armed" }
        if state.isTravelling { return (state.passage != nil ? "Starliner" : "In transit") + " · " + store.paceLabel }
        return "Docked · " + store.paceLabel
    }
}

struct SaveKey: View {
    let store: GameStore
    let compact: Bool
    @Environment(\.consoleSound) private var console
    @State private var confirmation: UUID?

    var body: some View {
        let saved = confirmation != nil
        Button {
            confirmation = store.saveNow() ? UUID() : nil
            if confirmation != nil { console() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: saved ? "checkmark.circle.fill" : "square.and.arrow.down")
                    .font(.system(size: 15, weight: .semibold))
                if !compact {
                    Text(saved ? "Saved" : "Save now")
                        .font(.system(size: 13, weight: .semibold))
                }
            }
            .foregroundStyle(saved ? PortPalette.keyLight : PortPalette.secondaryInk)
            .frame(width: compact ? 44 : 98, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.console)
        .accessibilityIdentifier("game.save")
        .accessibilityLabel("Save now")
        .accessibilityValue(saved ? "Saved" : "")
        .keyboardShortcut("s", modifiers: .command)
        .help("Save now · ⌘S")
        .task(id: confirmation) {
            guard confirmation != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            confirmation = nil
        }
    }
}
