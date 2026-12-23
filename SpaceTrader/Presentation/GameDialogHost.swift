import SwiftUI

// In-game decisions and workspaces. A control anywhere in the window asks
// with `.gameDialog(item:)` or `.gameWorkspace(isPresented:)`. The window's
// host draws the request centered over the whole game viewport, dims and
// disables everything beneath it, and hands the answer back to the asking
// view. Nothing here is global: each window's tree carries its own requests
// as SwiftUI preferences, so a closed window, a replaced screen or another
// captain's tree takes its requests with it.

// Plates and workspaces are drawn by the host, so their contents read the
// window's environment, not the asking view's. Capture what they need in
// the builder closure, or forward it with `.environment` on the content.
// Close from inside with `@Environment(\.gameDismiss)`, never `\.dismiss`,
// which would address the game window itself. Migrate a native sheet before
// the dialogs inside it: preferences don't cross a native sheet.

// MARK: Content

/// One choice on a decision plate.
struct GameDialogAction: Identifiable {
    enum Role {
        /// The recommended, reversible step. Return activates it.
        case primary
        case standard
        /// Spends, removes or replaces something. Never on Return and never
        /// focused first. Its help should say what it changes and, when it
        /// can't be restored, that it can't: the plate doesn't assume either.
        case destructive
    }

    /// Accessibility identifier. Unique within its dialog.
    let id: String
    var title: String
    var role: Role = .standard
    var isEnabled = true
    /// Hover help and the accessibility hint: the consequence, or why a
    /// disabled key is off.
    var help: String?
    var perform: @MainActor () -> Void

    init(_ title: String, id: String, role: Role = .standard, isEnabled: Bool = true, help: String? = nil,
         perform: @escaping @MainActor () -> Void) {
        self.title = title
        self.id = id
        self.role = role
        self.isEnabled = isEnabled
        self.help = help
        self.perform = perform
    }
}

/// The safe way back: Escape, the header's close key and, when shown, a
/// labelled key in the footer. It never runs the dialog's actions.
struct GameDialogCancel {
    var title: String
    var id: String?
    /// Show a labelled key in the footer as well as the header's close key.
    var showsKey: Bool
    var perform: @MainActor () -> Void

    init(_ title: String = "Cancel", id: String? = nil, showsKey: Bool = true,
         perform: @escaping @MainActor () -> Void = {}) {
        self.title = title
        self.id = id
        self.showsKey = showsKey
        self.perform = perform
    }
}

/// A decision plate. Build one in the asking view's body; its closures run
/// in that view, after the plate has closed.
struct GameDialog {
    enum Tone {
        /// A choice with consequences.
        case decision
        /// Information that needs acknowledging.
        case notice
        /// Nothing happened, and why. Marked in words as well as color.
        case refusal
    }

    /// The desk or department asking, in the header: "Passenger gate · Ceres".
    var department: String
    /// A short reading on the right of the header: "1 of 4 seats".
    var reading: String?
    var title: String
    var message: String?
    var tone: Tone
    var actions: [GameDialogAction]
    var cancel: GameDialogCancel
    /// Preferred width in game points. Narrow windows get less.
    var width: CGFloat
    /// Accessibility identifier of the plate.
    var identifier: String?
    /// Full-bleed art under the header, such as a port or a ship.
    var hero: AnyView?
    /// The subject beside the title: a portrait, a ship or a good.
    var emblem: AnyView?
    /// Details between the message and the keys.
    var details: AnyView?

    init(_ title: String, department: String, reading: String? = nil, message: String? = nil,
         tone: Tone = .decision, width: CGFloat = 560, identifier: String? = nil,
         actions: [GameDialogAction] = [], cancel: GameDialogCancel = GameDialogCancel()) {
        self.title = title
        self.department = department
        self.reading = reading
        self.message = message
        self.tone = tone
        self.width = width
        self.identifier = identifier
        self.actions = actions
        self.cancel = cancel
    }

    func hero(@ViewBuilder _ art: () -> some View) -> Self { var copy = self; copy.hero = AnyView(art()); return copy }
    func emblem(@ViewBuilder _ art: () -> some View) -> Self { var copy = self; copy.emblem = AnyView(art()); return copy }
    func details(@ViewBuilder _ content: () -> some View) -> Self { var copy = self; copy.details = AnyView(content()); return copy }

    /// Acknowledge a result or a refusal. The only key closes the plate.
    static func notice(_ title: String, department: String, message: String, refusal: Bool = false,
                       acknowledge: String = "OK", id: String? = nil) -> Self {
        GameDialog(title, department: department, message: message, tone: refusal ? .refusal : .notice,
                   width: 480, identifier: id, cancel: GameDialogCancel(acknowledge, id: id.map { $0 + ".ok" }))
    }
}

/// A full-size panel over the dimmed game, such as ship plans or a library.
/// Its contents may ask their own `.gameDialog`, which appears above it.
struct GameWorkspace {
    var department: String
    var title: String
    var reading: String?
    /// False when the contents bring their own header and close key, and
    /// close through ``GameDismissAction``.
    var showsHeader: Bool
    /// False when Escape never closes this workspace. Contents that use
    /// Escape only some of the time claim it with
    /// `gameWorkspaceClaimsEscape(_:)`. The close key
    /// stays visible either way.
    var closesOnEscape: Bool
    var identifier: String?
    /// The largest plate in game points. Smaller windows get less. A panel
    /// with little to show caps itself lower so its keys stay near it.
    var maxSize: CGSize
    var content: AnyView

    /// The cap for ship plans, libraries and other full-size panels.
    static let standardMaxSize = CGSize(width: 1_680, height: 1_120)

    init(_ title: String, department: String, reading: String? = nil, showsHeader: Bool = true,
         closesOnEscape: Bool = true, identifier: String? = nil, maxSize: CGSize = standardMaxSize,
         @ViewBuilder content: () -> some View) {
        self.title = title
        self.department = department
        self.reading = reading
        self.showsHeader = showsHeader
        self.closesOnEscape = closesOnEscape
        self.identifier = identifier
        self.maxSize = maxSize
        self.content = AnyView(content())
    }
}

/// Closes the plate or workspace that contains the caller, the same as its
/// close key. Outside one it does nothing.
struct GameDismissAction {
    private let run: @MainActor () -> Void
    init(_ run: @escaping @MainActor () -> Void = {}) { self.run = run }
    @MainActor func callAsFunction() { run() }
}

extension EnvironmentValues {
    @Entry var gameDismiss = GameDismissAction()
    /// False under a covering panel or a hidden desk. A request from there
    /// is withdrawn: the captain can no longer see what asked.
    @Entry var gameSurfaceActive = true
    @Entry fileprivate var gamePresentationHosted = false
}

// MARK: Presenting

extension View {
    /// Present a decision while `item` is set. Every action, the cancel
    /// and Escape clear `item` before running, and act only on the item the
    /// plate was built for. An action may set `item` again to ask a follow-up,
    /// and `onDismiss` may ask again. A request from a covered surface is
    /// withdrawn at once and dismissed, so don't ask again from `onDismiss`
    /// while the asking view is covered.
    func gameDialog<Item: Equatable>(item: Binding<Item?>, onDismiss: (@MainActor () -> Void)? = nil,
                                     _ dialog: @escaping @MainActor (Item) -> GameDialog) -> some View {
        modifier(GamePresenter(item: item, onDismiss: onDismiss) { .dialog(dialog($0)) })
    }

    func gameDialog(isPresented: Binding<Bool>, onDismiss: (@MainActor () -> Void)? = nil,
                    _ dialog: @escaping @MainActor () -> GameDialog) -> some View {
        modifier(GamePresenter(item: isPresented.presentedItem, onDismiss: onDismiss) { _ in .dialog(dialog()) })
    }

    /// Present a full-size workspace. `onDismiss` runs once it has closed,
    /// for whatever closed it, so it can hand off to another screen.
    func gameWorkspace<Item: Equatable>(item: Binding<Item?>, onDismiss: (@MainActor () -> Void)? = nil,
                                        _ workspace: @escaping @MainActor (Item) -> GameWorkspace) -> some View {
        modifier(GamePresenter(item: item, onDismiss: onDismiss) { .workspace(workspace($0)) })
    }

    func gameWorkspace(isPresented: Binding<Bool>, onDismiss: (@MainActor () -> Void)? = nil,
                       _ workspace: @escaping @MainActor () -> GameWorkspace) -> some View {
        modifier(GamePresenter(item: isPresented.presentedItem, onDismiss: onDismiss) { _ in .workspace(workspace()) })
    }

    /// The window's host. Install once, inside the viewport's scale and
    /// inside the environment its plates should see.
    func gameDialogHost() -> some View {
        modifier(GamePresentationLayer())
    }

    /// Inside a workspace: take Escape from its close key while `claimed`,
    /// for example to leave a room in a cutaway first.
    func gameWorkspaceClaimsEscape(_ claimed: Bool) -> some View {
        transformPreference(GameWorkspaceEscapeKey.self) { $0 = $0 || claimed }
    }

    /// Mark a covered or hidden part of the window. Requests from inside
    /// are withdrawn while it is inactive.
    func gameSurface(active: Bool) -> some View {
        transformEnvironment(\.gameSurfaceActive) { $0 = $0 && active }
    }
}

private extension Binding where Value == Bool {
    var presentedItem: Binding<Bool?> {
        Binding<Bool?>(get: { wrappedValue ? true : nil }, set: { wrappedValue = $0 != nil })
    }
}

/// What the host draws, and how it answers the asking view.
struct GamePresentationRequest {
    struct ID: Hashable {
        let owner: UUID
        let serial: Int
    }

    enum Surface {
        case dialog(GameDialog)
        case workspace(GameWorkspace)
    }

    let id: ID
    /// When it was asked, so the newest of several waiting requests shows.
    let since: UInt64
    let surface: Surface
    /// Close this presentation, then run `then`. Ignored unless `id` is
    /// still the one presented, so a repeated or stale key does nothing.
    let settle: @MainActor (ID, @MainActor () -> Void) -> Void
}

struct GamePresentationKey: PreferenceKey {
    static var defaultValue: [GamePresentationRequest] { [] }
    static func reduce(value: inout [GamePresentationRequest], nextValue: () -> [GamePresentationRequest]) {
        value += nextValue()
    }
}

struct GameWorkspaceEscapeKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// Whether anything under a layer is asking. Kept separate so the host can
/// disable the game without comparing closures.
private struct GamePresentingKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct GamePresenter<Item: Equatable>: ViewModifier {
    @Binding var item: Item?
    let onDismiss: (@MainActor () -> Void)?
    let build: @MainActor (Item) -> GamePresentationRequest.Surface

    @Environment(\.gameSurfaceActive) private var active
    @Environment(\.gamePresentationHosted) private var hosted
    @State private var owner = UUID()
    @State private var shown: Shown?
    @State private var serial = 0

    private struct Shown {
        let item: Item
        let serial: Int
        let since: UInt64
    }

    /// What `sync` answers. An item asked again before the next render, from
    /// `onDismiss` or by any code that sets the binding back at once, reads
    /// the same as before; that it is no longer shown is the change.
    private struct Asked: Equatable {
        let item: Item?
        let shown: Bool
    }

    init(item: Binding<Item?>, onDismiss: (@MainActor () -> Void)?,
         build: @escaping @MainActor (Item) -> GamePresentationRequest.Surface) {
        _item = item
        self.onDismiss = onDismiss
        self.build = build
    }

    func body(content: Content) -> some View {
        // Built here from this render's values, so the plate always shows
        // and acts on the current item. Nothing is mutated while building.
        let request: GamePresentationRequest? = if active, let shown, let item, item == shown.item {
            GamePresentationRequest(id: .init(owner: owner, serial: shown.serial), since: shown.since,
                                    surface: build(item), settle: settle)
        } else {
            nil
        }
        let asking = content
            .transformPreference(GamePresentationKey.self) { if let request { $0.append(request) } }
            .transformPreference(GamePresentingKey.self) { if request != nil { $0 = true } }
            .onChange(of: Asked(item: item, shown: shown != nil), initial: true) { sync() }
            .onChange(of: active) { if !active { withdraw() } }
            // A screen, captain or window that goes away takes its question
            // with it, so it can't return when the view comes back.
            .onDisappear { withdraw() }
        // Outside a host (a preview or a test), the plate covers only this
        // view. Every game window installs a host in ContentView.
        if hosted { asking } else { asking.modifier(GamePresentationLayer()) }
    }

    private func sync() {
        guard item != shown?.item else { return }
        guard let item else {
            shown = nil
            onDismiss?()
            return
        }
        guard active else { return withdraw() }
        present(item)
    }

    private func present(_ next: Item) {
        serial += 1
        shown = Shown(item: next, serial: serial, since: DispatchTime.now().uptimeNanoseconds)
    }

    private func settle(_ id: GamePresentationRequest.ID, then run: @MainActor () -> Void) {
        guard id.owner == owner, let current = shown, current.serial == id.serial, item == current.item else { return }
        shown = nil
        item = nil
        run()
        // A follow-up question, even one equal to the last, is a new plate.
        if let next = item, active { present(next) } else if item == nil { onDismiss?() } else { withdraw() }
    }

    private func withdraw() {
        let open = shown != nil || item != nil
        shown = nil
        if item != nil { item = nil }
        if open { onDismiss?() }
    }
}

// MARK: Host

private struct GamePresentationLayer: ViewModifier {
    @State private var presenting = false

    func body(content: Content) -> some View {
        content
            .environment(\.gamePresentationHosted, true)
            .disabled(presenting)
            .allowsHitTesting(!presenting)
            .accessibilityHidden(presenting)
            .onPreferenceChange(GamePresentingKey.self) { [binding = $presenting] in binding.wrappedValue = $0 }
            .overlayPreferenceValue(GamePresentationKey.self) { requests in
                GamePresentationStage(requests: requests)
                    .environment(\.gamePresentationHosted, true)
            }
            // Requests answered here never reach an outer host.
            .transformPreference(GamePresentationKey.self) { $0 = [] }
            .transformPreference(GamePresentingKey.self) { $0 = false }
    }
}

private struct GamePresentationStage: View {
    let requests: [GamePresentationRequest]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // Oldest first. Every open request stays mounted, so a workspace
        // keeps its pages and drafts while a newer request sits above it.
        let ordered = requests.sorted { $0.since < $1.since }
        let top = ordered.last?.id
        ZStack {
            if top != nil {
                // Dim the dock and absorb every click and scroll on it.
                Rectangle().fill(.black.opacity(contrast == .increased ? 0.74 : 0.58))
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
            ForEach(ordered, id: \.id) { request in
                let covered = request.id != top
                GeometryReader { room in
                    GamePresentationCard(request: request, room: room.size)
                        .frame(width: room.size.width, height: room.size.height)
                }
                // A follow-up from inside this plate gets its own layer, over
                // the whole viewport, with this plate inactive beneath it.
                .modifier(GamePresentationLayer())
                .disabled(covered)
                .allowsHitTesting(!covered)
                .accessibilityHidden(covered)
                .overlay {
                    if covered { Rectangle().fill(.black.opacity(0.5)).allowsHitTesting(false).accessibilityHidden(true) }
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: ordered.map(\.id))
    }
}
