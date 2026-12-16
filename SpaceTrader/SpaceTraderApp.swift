import SwiftUI

@main
enum OrbitLaunch {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--orbit-mcp" {
            OrbitMCP.run()
            return
        }
        #if DOCK_TOUR && SHIPYARD_PREVIEW
        ShipyardPreviewApp.main()
        #else
        SpaceTraderApp.main()
        #endif
    }
}

@MainActor
struct SpaceTraderApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var captains: CaptainLibrary
    @State private var companion: GameCompanion
    @Environment(\.openWindow) private var openWindow

    init() {
        let captains = CaptainLibrary()
        _captains = State(initialValue: captains)
        _companion = State(initialValue: GameCompanion(currentStore: { captains.store }))
    }

    var body: some Scene {
        WindowGroup(id: GameCompanion.gameID) {
            ContentView(store: captains.store, captains: captains, companion: companion)
                .id(ObjectIdentifier(captains.store))
                .frame(minWidth: 600, minHeight: 540)
        }
        .defaultSize(width: 1_140, height: 780)
        .commands {
            CommandGroup(after: .appInfo) {
                if companion.updates.version != nil {
                    Button(companion.updates.availableVersion.map { "Update to \($0)…" } ?? "Check for Updates…") {
                        companion.updates.check()
                    }
                    .disabled(!companion.updates.canCheck)
                }
            }
            CommandGroup(after: .appSettings) {
                Button("Captains…") { companion.showGame(.captains) }
                    .keyboardShortcut("k", modifiers: [.command, .option])
            }
            #if DOCK_TOUR
            CommandGroup(after: .windowArrangement) {
                Button("Try Another Captain") { openWindow(id: "captain-preview") }
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                Button("Dock Tour") { openWindow(id: "dock-tour") }
                    .keyboardShortcut("9", modifiers: .command)
            }
            #endif
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            companion.update(phase: phase, openWindow: openWindow)
        }

        Settings {
            UpdateSettings(updates: companion.updates)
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
    }
}
