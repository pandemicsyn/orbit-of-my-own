import GameContent
import SwiftUI

@main
enum OrbitLaunch {
    @MainActor static func main() {
        #if os(macOS)
        if CommandLine.arguments.dropFirst().first == "--orbit-mcp" {
            OrbitMCP.run()
            return
        }
        #endif
        #if os(macOS) && DOCK_TOUR && SHIPYARD_PREVIEW
        ShipyardPreviewApp.main()
        #else
        SpaceTraderApp.main()
        #endif
    }
}

@MainActor
struct SpaceTraderApp: App {
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @State private var companion: GameCompanion
    @Environment(\.openWindow) private var openWindow
    #else
    @State private var store: GameStore
    #endif

    init() {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = UInt64.random(in: .min ... .max)
        let store = GameStore(scenario: scenario)
        #if os(macOS)
        _companion = State(initialValue: GameCompanion(store: store))
        #else
        _store = State(initialValue: store)
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        WindowGroup(id: GameCompanion.gameID) {
            ContentView(store: companion.store, companion: companion)
                .frame(minWidth: 600, minHeight: 540)
        }
        .defaultSize(width: 1_140, height: 780)
        #if DOCK_TOUR
        .commands {
            CommandGroup(after: .windowArrangement) {
                Button("Try Another Captain") { openWindow(id: "captain-preview") }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                Button("Dock Tour") { openWindow(id: "dock-tour") }
                    .keyboardShortcut("9", modifiers: .command)
            }
        }
        #endif
        .onChange(of: scenePhase, initial: true) { _, phase in
            companion.update(phase: phase, openWindow: openWindow)
        }

        #if DOCK_TOUR
        Window("Try Another Captain", id: "captain-preview") {
            CaptainPreview()
        }
        .commandsRemoved()
        .defaultSize(width: 1_140, height: 812)
        Window("Dock Tour", id: "dock-tour") {
            DockTour()
        }
        .commandsRemoved()
        .defaultSize(width: 1_200, height: 818)
        #endif
        #else
        WindowGroup {
            ContentView(store: store)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                store.startClock()
            case .inactive:
                store.stopClock()
            case .background:
                store.enterBackground()
            @unknown default:
                store.saveCurrentState()
            }
        }
        #endif
    }
}
