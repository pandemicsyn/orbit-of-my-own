import GameContent
import SwiftUI

@main
@MainActor
struct SpaceTraderApp: App {
    @State private var store: GameStore
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS) && DOCK_TOUR
    @Environment(\.openWindow) private var openWindow
    #endif

    init() {
        var scenario = GameContent.newCareer
        scenario.initialState.worldSeed = UInt64.random(in: .min ... .max)
        _store = State(initialValue: GameStore(scenario: scenario))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                #if os(macOS)
                .frame(minWidth: 600, minHeight: 540)
                #endif
        }
        #if os(macOS)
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
        #endif
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                store.startClock()
            case .inactive:
                store.stopClock()
                store.saveCurrentState()
            case .background:
                store.enterBackground()
            @unknown default:
                store.saveCurrentState()
            }
        }
        #if os(macOS) && DOCK_TOUR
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
    }
}
