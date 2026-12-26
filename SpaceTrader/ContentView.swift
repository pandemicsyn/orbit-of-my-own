import GameContent
import GameCore
import SpaceAudio
import SwiftUI

private enum GamePanel {
    case wire(WireRequest)
    case captain(Dock?)
    case accounts
    case guide
}

/// Limits are in window points. A Retina window and an external display with
/// the same usable area should show the same amount of the game.
enum InterfaceScale: Int, CaseIterable {
    case automatic = 0, native = 100, percent125 = 125, percent150 = 150, percent175 = 175, double = 200

    static let key = "game.interfaceScale"

    var label: String { self == .automatic ? "Automatic" : "\(rawValue)%" }

    func factor(in window: CGSize) -> CGFloat {
        if self == .automatic {
            return max(1, min(window.width / 1_920, window.height / 1_080))
        }
        // Shrink a requested zoom as the window approaches the regular desk.
        // The compact layout still works at the app's minimum window size.
        return max(1, min(CGFloat(rawValue) / 100, window.width / 1_140, window.height / 780))
    }
}

private struct GameViewport: ViewModifier {
    @AppStorage(InterfaceScale.key) private var scale = InterfaceScale.automatic

    func body(content: Content) -> some View {
        GeometryReader { window in
            let factor = scale.factor(in: window.size)
            // Lay out at the visible scale before drawing. Keep a single
            // content tree so resizing preserves the ticket, map and focus.
            content
                .frame(width: window.size.width / factor, height: window.size.height / factor)
                .scaleEffect(factor)
                .frame(width: window.size.width, height: window.size.height)
        }
    }
}

struct ContentView: View {
    let store: GameStore
    var captains: CaptainLibrary?
    var startInDock = false
    var companion: GameCompanion?
    #if DOCK_TOUR
    var previewShipyard: String?
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.appearsActive) private var appearsActive
    @State private var showingSound = false
    @State private var showingCaptains = false
    @State private var navigation = GameNavigation()
    @State private var panel: GamePanel?
    @State private var orders: (id: UUID, request: OrdersRequest)?
    @State private var windowID = UUID()

    private var console: ConsoleSound {
        ConsoleSound(window: windowID) {
            GameSound.shared.gesture(STOpen, window: windowID)
            showingSound = true
        }
    }

    private var consoleDeck: some View {
        VStack(spacing: 0) {
            if !store.needsLicense {
                OrderControls(store: store, openCaptains: captainsAction, followGuide: followGuide) {
                    if case .guide = panel { closePanel() }
                    else { console(STOpen); panel = .guide }
                }
            }
            game
        }
        .environment(\.openAccounts, AccountsOpener {
            if case .accounts = panel { closePanel() }
            else { console(STOpen); panel = .accounts }
        })
        .environment(\.openOrders, OrdersOpener { request in
            console(STOpen)
            presentOrders(request)
        })
        .disabled(orders != nil)
        .accessibilityHidden(orders != nil)
        .gameSurface(active: orders == nil)
        .overlay {
            if let orders {
                OrderDesk(store: store, request: orders.request, close: closeOrders, openArrival: {
                    closeOrders()
                    navigation.openArrival()
                })
                    .id(orders.id)
                    .transition(surfaceTransition)
            }
        }
        .disabled(showingSound)
        .accessibilityHidden(showingSound)
        .gameSurface(active: !showingSound)
        .overlay {
            if showingSound {
                SoundPanel(sound: .shared, window: windowID) {
                    console(STClose)
                    showingSound = false
                }
            }
        }
    }

    private var captainsAction: (() -> Void)? {
        guard captains != nil else { return nil }
        return openCaptains
    }

    var body: some View {
        consoleDeck
            .disabled(showingCaptains)
            .accessibilityHidden(showingCaptains)
            .gameSurface(active: !showingCaptains)
            .overlay {
                if showingCaptains, let captains {
                    CaptainsPanel(library: captains) {
                        console(STClose)
                        showingCaptains = false
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if !showingCaptains && !showingSound { RadioSubtitle(window: windowID) }
            }
            // In-game decisions and workspaces for this window: centered on
            // the scaled viewport, under the same sound and guide.
            .gameDialogHost()
            .environment(\.consoleSound, console)
            .environment(\.portGuide, store.guide)
            .modifier(GameViewport())
            .preferredColorScheme(.dark)
            .background {
                if let companion {
                    CompanionWindow(companion: companion, reviewing: orders != nil) { request in
                        showingSound = false
                        if request == .captains { openCaptains(); return }
                        showingCaptains = false
                        // An open desk keeps its page and anything being edited.
                        guard orders == nil, !store.needsLicense else { return }
                        presentOrders(request == .report ? .report : .desk)
                    }
                }
            }
            .onChange(of: phase == .active && appearsActive, initial: true) { _, active in
                if active { GameSound.shared.focus(store, window: windowID) }
                else { GameSound.shared.release(window: windowID) }
            }
            .onChange(of: phase == .active && appearsActive && store.state.needsSupplyReview, initial: true) { _, ready in
                // A menu-bar refresh or an unattended itinerary is not a port call.
                if ready && store.state.needsSupplyReview { store.send(.reviewSupply) }
            }
            .onDisappear {
                GameSound.shared.release(window: windowID)
                orders = nil
                if companion != nil { store.endOrderReview(windowID); return }
                store.hideWindow(windowID)
            }
    }

    private func followGuide() {
        guard let step = store.firstVoyage else { return }
        console(STOpen)
        if step == .travel || (step == .plan && navigation.surface == .planner) {
            panel = .guide
            return
        }
        panel = nil
        if step == .next {
            store.guide.finishVoyage()
            store.dismissArrivalSummary()
        }
        navigate { navigation.follow(step, in: store) }
    }

    private func openCaptains() {
        guard captains?.store === store else { return }
        console(STOpen)
        showingCaptains = true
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

    // Keep a covered desk mounted so scroll positions, filters and
    // uncommitted choices survive a trip to the chart or the hangar.
    @ViewBuilder private var docked: some View {
        let harbor = navigation.tab == .hangar || store.state.player.activeShip == nil
        if store.state.player.activeShip != nil {
            StationView(store: store, navigation: navigation, openPlanner: openPlanner, expanded: startInDock)
                .coveredDesk(harbor || navigation.surface != .port)
        }
        if harbor, let port = store.state.player.currentStation, let station = store.catalog.stations[port] {
            HarborView(store: store, station: station, navigation: navigation, plan: openPlanner)
                .coveredDesk(navigation.surface != .port)
                .transition(surfaceTransition)
        }
        if navigation.path.contains(.belt) {
            BeltDesk(store: store, returnTo: navigation.backDestination, close: returnToDesk, plan: openPlanner)
                .coveredDesk(navigation.surface != .belt)
                .transition(surfaceTransition)
        }
        if navigation.path.contains(.planner) {
            TransferPlannerView(store: store, navigation: navigation, returnTo: navigation.backDestination,
                                goBack: returnToDesk)
                .id(navigation.planID)
                .coveredDesk(navigation.surface != .planner)
                .transition(surfaceTransition)
        }
    }

    private func returnToDesk() {
        console(STClose)
        navigate { navigation.back() }
    }

    private var game: some View {
        ZStack {
            if store.needsLicense, let registry = store.catalog.registry {
                CaptainRegistry(store: store, registry: registry, captains: captains, openCaptains: openCaptains)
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
                docked
            }
        }
        .background(Color(red: 0.012, green: 0.028, blue: 0.038))
        .environment(\.openBelt, BeltOpener {
            console(STOpen)
            navigate { navigation.openBelt() }
        })
        .environment(\.openCaptain, CaptainOpener { dock in
            console(STOpen)
            panel = .captain(dock)
        })
        .environment(\.openRefit, RefitOpener { id, fit in
            navigate { navigation.outfit(id, fit: fit, in: store.state) }
        })
        .environment(\.berthObscured, navigation.surface != .port || navigation.tab == .hangar ||
                     panel != nil || orders != nil || showingSound || showingCaptains || store.state.isPaused)
        .disabled(panel != nil)
        .accessibilityHidden(panel != nil)
        .gameSurface(active: panel == nil)
        .overlay {
            switch panel {
            case .captain(let dock):
                if let record = store.state.captain, let registry = store.catalog.registry {
                    CaptainLog(store: store, record: record, registry: registry, dock: dock, close: closePanel)
                        .environment(\.shipbuildersDesk, ShipbuildersDesk { store, dock, close in
                            ShipbuilderContacts(store: store, dock: dock, close: close)
                        })
                        .transition(surfaceTransition)
                }
            case .accounts:
                AccountsDashboard(store: store, close: closePanel, dealer: { model in
                    closePanel()
                    navigation.showDealer(model)
                })
                    .transition(surfaceTransition)
            case .guide:
                GuidePanel(store: store, close: closePanel)
                    .transition(surfaceTransition)
            case .wire(let wire):
                WireView(store: store, request: wire, navigation: navigation, close: closePanel).transition(surfaceTransition)
            case nil: EmptyView()
            }
        }
        .environment(\.openWire, WireOpener { console(STOpen); panel = .wire($0) })
        .preferredColorScheme(.dark)
        .onAppear {
            if companion == nil { store.showWindow(windowID) }
            #if DOCK_TOUR
            if let previewShipyard { panel = .wire(WireRequest(productionID: previewShipyard)) }
            #endif
        }
        .onChange(of: NavigationContext(store), initial: true) { _, next in
            let returned = store.lastEvents.contains { if case .shiftReturned = $0 { true } else { false } }
            if navigation.reconcile(next, returnedFromBelt: returned) { panel = nil }
        }
    }

    private var surfaceTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .trailing))
    }

    private func closePanel() {
        console(STClose)
        panel = nil
    }

    /// Every desk plans through the shared voyage draft. A request that
    /// would move or drop planned work waits for the captain in Flight.
    private func openPlanner(_ request: PlannerIntent) {
        console(STOpen)
        let choice = store.proposeVoyage(request)
        navigate { navigation.plan(choice: choice) }
    }

    private func navigate(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2), change)
    }
}

private extension View {
    func coveredDesk(_ covered: Bool) -> some View {
        opacity(covered ? 0 : 1)
            .disabled(covered)
            .allowsHitTesting(!covered)
            .accessibilityHidden(covered)
            .gameSurface(active: !covered)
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
