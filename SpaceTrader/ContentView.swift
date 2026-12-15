import GameContent
import GameCore
import SpaceAudio
import SwiftUI

private enum GameSurface {
    case port
    case planner
    case belt
}

struct ContentView: View {
    let store: GameStore
    var startInDock = false
    #if os(macOS)
    var companion: GameCompanion?
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.appearsActive) private var appearsActive
    @State private var showingSound = false
    @State private var surface: GameSurface = .port
    @State private var intent = PlannerIntent()
    @State private var tab: DockTab = .market
    @State private var wire: WireRequest?
    @State private var showingCaptain = false
    @State private var captainDock: Dock?
    @State private var orders: (id: UUID, request: OrdersRequest)?
    @State private var windowID = UUID()

    private var console: ConsoleSound {
        ConsoleSound(window: windowID) {
            GameSound.shared.gesture(STOpen, window: windowID)
            showingSound = true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !store.needsLicense {
                // A paused clock cannot invalidate stale iPad accessibility
                // targets after the mixer closes. Refresh just this strip.
                OrderControls(store: store).id(showingSound)
            }
            game
        }
        .environment(\.openOrders, OrdersOpener { request in
            console(STOpen)
            presentOrders(request)
        })
        .disabled(orders != nil)
        .accessibilityHidden(orders != nil)
        .overlay {
            if let orders {
                OrderDesk(store: store, request: orders.request, close: closeOrders)
                    .id(orders.id)
                    .transition(surfaceTransition)
            }
        }
        .disabled(showingSound)
        .accessibilityHidden(showingSound)
        .overlay {
            if showingSound {
                SoundPanel(sound: .shared, window: windowID) {
                    console(STClose)
                    showingSound = false
                }
            }
        }
        .environment(\.consoleSound, console)
        .preferredColorScheme(.dark)
        #if os(macOS)
        .background {
            if let companion {
                CompanionWindow(companion: companion, reviewing: orders != nil) {
                    showingSound = false
                    guard orders == nil, !store.needsLicense else { return }
                    presentOrders(.desk)
                }
            }
        }
        #endif
        .onChange(of: phase == .active && appearsActive, initial: true) { _, active in
            if active { GameSound.shared.focus(store, window: windowID) }
            else { GameSound.shared.release(window: windowID) }
        }
        .onDisappear {
            GameSound.shared.release(window: windowID)
            orders = nil
            #if os(macOS)
            if companion != nil { store.endOrderReview(windowID); return }
            #endif
            store.hideWindow(windowID)
        }
    }

    private func presentOrders(_ request: OrdersRequest) {
        store.beginOrderReview(windowID)
        // A shortcut can reopen the desk before the old tab finishes dismissing.
        orders = (UUID(), request)
    }

    private func closeOrders() {
        console(STClose)
        orders = nil
        store.endOrderReview(windowID)
    }

    private var game: some View {
        ZStack {
            if store.needsLicense, let registry = store.catalog.registry {
                CaptainRegistry(store: store, registry: registry)
                    .transition(surfaceTransition)
            } else if let shift = store.state.beltFlight, let region = store.catalog.belt {
                BeltFlightView(store: store, region: region, run: shift)
                    .transition(surfaceTransition)
            } else if let passage = store.state.passage {
                PassengerTransitView(store: store, passage: passage)
                    .transition(surfaceTransition)
            } else if let journey = store.state.activeJourney {
                TransitView(store: store, journey: journey)
                    .transition(surfaceTransition)
            } else {
                switch surface {
                case .port:
                    if let port = store.state.player.currentStation,
                       let station = store.catalog.stations[port],
                       tab == .hangar || store.state.player.activeShip == nil {
                        HarborView(store: store, station: station, leave: { tab = $0 }, plan: openPlanner)
                            .transition(surfaceTransition)
                    } else {
                        StationView(store: store, tab: $tab, openPlanner: openPlanner, expanded: startInDock, lastPlan: intent)
                            .transition(surfaceTransition)
                    }
                case .belt:
                    BeltDesk(store: store, close: {
                        console(STClose)
                        setSurface(.port)
                    }, plan: openPlanner)
                    .transition(surfaceTransition)
                case .planner:
                    TransferPlannerView(store: store, intent: intent) {
                        console(STClose)
                        setSurface(.port)
                    }
                    .transition(surfaceTransition)
                }
            }
        }
        .background(Color(red: 0.012, green: 0.028, blue: 0.038))
        .environment(\.openBelt, BeltOpener {
            console(STOpen)
            setSurface(.belt)
        })
        .environment(\.openCaptain, CaptainOpener { dock in
            console(STOpen)
            captainDock = dock
            showingCaptain = true
        })
        .environment(\.berthObscured, wire != nil || showingCaptain || orders != nil || showingSound || store.state.isPaused)
        .disabled(wire != nil || showingCaptain)
        .accessibilityHidden(wire != nil || showingCaptain)
        .overlay {
            if showingCaptain, let record = store.state.captain, let registry = store.catalog.registry {
                CaptainLog(store: store, record: record, registry: registry, dock: captainDock) {
                    console(STClose)
                    closeCaptain()
                }
                    .transition(surfaceTransition)
            } else if let wire {
                WireView(store: store, request: wire) { console(STClose); self.wire = nil }
                    .transition(surfaceTransition)
            }
        }
        .environment(\.openWire, WireOpener { console(STOpen); wire = $0 })
        .preferredColorScheme(.dark)
        .onAppear {
            #if os(macOS)
            if companion == nil { store.showWindow(windowID) }
            #else
            store.showWindow(windowID)
            #endif
            if store.arrivalSummary != nil { tab = .ledger }
            if store.lastEvents.contains(where: { if case .shiftReturned = $0 { true } else { false } }) {
                showBeltReturn()
            }
        }
        .onChange(of: store.state.beltReceipts.first?.id) { _, _ in showBeltReturn() }
        .onChange(of: store.state.beltFlight?.id) { _, id in
            if id != nil {
                wire = nil
                closeCaptain()
                surface = .belt
            }
        }
        .onChange(of: store.state.orders.active != nil) { _, active in
            if active {
                wire = nil
                closeCaptain()
                setSurface(.port)
            }
        }
        .onChange(of: store.arrivalSummary) { _, summary in
            if summary != nil, store.state.orders.active == nil, !store.state.isTravelling {
                wire = nil
                closeCaptain()
                tab = .ledger
                setSurface(.port)
            }
        }
        .onChange(of: store.state.passage?.ticket.id) { old, new in
            if old != nil && new == nil {
                wire = nil
                closeCaptain()
                tab = .hangar
                setSurface(.port)
            }
        }
        .onChange(of: store.state.activeJourney?.id) { oldJourney, newJourney in
            if newJourney != nil {
                wire = nil
                closeCaptain()
                surface = .port
            } else if oldJourney != nil {
                wire = nil
                closeCaptain()
                tab = .ledger
                setSurface(.port)
            }
        }
    }

    private var surfaceTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing))
    }

    private func showBeltReturn() {
        guard !store.state.isTravelling, store.state.player.currentStation == store.catalog.belt?.hub,
              store.state.player.boardedShip != nil, store.state.orders.active == nil else { return }
        wire = nil
        closeCaptain()
        setSurface(.belt)
    }

    private func closeCaptain() {
        showingCaptain = false
        captainDock = nil
    }

    private func openPlanner(_ requested: PlannerIntent) {
        console(STOpen)
        if requested.cabin != nil { tab = .cabin }
        intent = requested
        setSurface(.planner)
    }

    private func setSurface(_ next: GameSurface) {
        if reduceMotion {
            surface = next
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                surface = next
            }
        }
    }
}

#Preview("Core loop") {
    ContentView(store: GameStore(
        scenario: GameContent.coreLoop,
        repository: nil,
        clock: SystemUnixWallClock(),
        gameSecondsPerRealSecond: 0
    ))
    .frame(minWidth: 390, minHeight: 720)
}
