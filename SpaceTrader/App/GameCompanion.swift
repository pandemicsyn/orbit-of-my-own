import AppKit
import SwiftUI

/// A native status item keeps its transient panel separate from SwiftUI's
/// game windows. Only these windows belong to the saved captain. Dock Tour
/// and the license preview have their own clocks.
@MainActor
final class GameCompanion: NSObject, NSPopoverDelegate {
    static let gameID = "game"
    /// `report` opens Orders on the log, for the menu bar's standing row.
    enum Request { case orders, report, captains }
    private let currentStore: () -> GameStore
    var store: GameStore { currentStore() }
    let updates: MacUpdates
    private let links = NSHashTable<CompanionWindow.Link>.weakObjects()
    private var item: NSStatusItem?
    private let panel = NSPopover()
    private var openWindow: OpenWindowAction?
    private var active = false
    private var pending: (request: Request, store: ObjectIdentifier)?
    private var sleeping = false

    convenience init(store: GameStore) {
        self.init(currentStore: { store })
    }

    init(currentStore: @escaping () -> GameStore) {
        self.currentStore = currentStore
        updates = MacUpdates(currentStore: currentStore)
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refresh), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        center.addObserver(self, selector: #selector(closing), name: NSWindow.willCloseNotification, object: nil)
        center.addObserver(self, selector: #selector(suspend), name: NSApplication.willTerminateNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(suspend), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(wake), name: NSWorkspace.didWakeNotification, object: nil)
    }

    func update(phase: ScenePhase, openWindow: OpenWindowAction) {
        self.openWindow = openWindow
        active = phase == .active
        if item == nil {
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            updates.onReminder = { [weak self] version in
                self?.showUpdateIndicator(version)
            }
            status.button?.target = self
            status.button?.action = #selector(toggleDashboard)
            item = status
            showUpdateIndicator(nil)
            updates.start()
            panel.behavior = .transient
            panel.animates = false
            panel.delegate = self
            panel.appearance = NSAppearance(named: .darkAqua)
        }
        refresh()
    }

    private func showUpdateIndicator(_ version: String?) {
        let label = "An Orbit of My Own" + (version.map { " · Update to \($0) available" } ?? "")
        item?.button?.image = version == nil ? Self.insignia : Self.updateInsignia
        item?.button?.toolTip = label
        item?.button?.setAccessibilityLabel(label)
    }

    private func reviewUpdate() {
        panel.close()
        DispatchQueue.main.async { [weak self] in
            NSApp.activate(ignoringOtherApps: true)
            self?.updates.check()
        }
    }

    @objc private func toggleDashboard(_ button: NSStatusBarButton) {
        guard !sleeping else { return }
        guard !panel.isShown else { panel.close(); return }
        store.startClock()
        let dashboard = MenuBarDashboard(currentStore: currentStore, updates: updates, reviewUpdate: { [weak self] in
            self?.reviewUpdate()
        }, showReport: { [weak self] in
            self?.showGame(.report)
        }, showGame: { [weak self] orders in
            self?.showGame(orders ? .orders : nil)
        })
        let host = NSHostingController(rootView: dashboard)
        host.sizingOptions = [.preferredContentSize]
        panel.contentViewController = host
        panel.contentSize = host.view.fittingSize
        button.state = .on
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        panel.contentViewController?.view.window?.makeKey()
        refresh()
    }

    func popoverDidClose(_ notification: Notification) {
        item?.button?.state = .off
        panel.contentViewController = nil
        refresh()
    }

    fileprivate func attach(_ link: CompanionWindow.Link) {
        if link.window != nil { links.add(link) }
        else { links.remove(link) }
        // No observable changes during SwiftUI's view installation.
        Task { @MainActor [weak self, weak link] in
            guard let self else { return }
            refresh()
            if let pending, let link, link.window != nil {
                self.pending = nil
                if pending.store == ObjectIdentifier(store) { link.open(pending.request) }
            }
        }
    }

    @objc private func closing(_ notice: Notification) {
        guard let window = notice.object as? NSWindow,
              let link = links.allObjects.first(where: { $0.window === window }) else { return }
        links.remove(link)
        refresh()
    }

    @objc private func refresh() {
        let gameVisible = links.allObjects.contains { link in
            guard let window = link.window else { return false }
            return active && window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        }
        updateClock(gameVisible: gameVisible, dashboardVisible: panel.isShown)
    }

    func updateClock(gameVisible: Bool, dashboardVisible: Bool) {
        if sleeping || (!dashboardVisible && !gameVisible) {
            // Leave a single wall-clock checkpoint. No background polling,
            // accelerated time or second simulation to merge on wake.
            store.enterBackground()
        } else {
            store.startClock()
        }
    }

    @objc func suspend() {
        sleeping = true
        store.enterBackground()
        panel.close()
    }

    @objc func wake() {
        sleeping = false
        refresh()
    }

    func showGame(_ request: Request?) {
        panel.close()
        // A transient status popover restores the previous app when it
        // closes. Request activation after AppKit has completed that handoff.
        DispatchQueue.main.async { [weak self, weak store] in
            guard let self, self.store === store else { return }
            self.focusGame(request)
        }
    }

    private func focusGame(_ request: Request?) {
        let all = links.allObjects
        let desks = all.filter(\.reviewing)
        let games = (request == .orders || request == .report) && !desks.isEmpty ? desks : all
        let front = NSApp.orderedWindows.lazy.compactMap { window in
            games.first { $0.window === window }
        }.first ?? games.first
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate(ignoringOtherApps: true)
        if let front, let window = front.window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            refresh()
            if let request { front.open(request) }
        } else {
            pending = request.map { ($0, ObjectIdentifier(store)) }
            openWindow?(id: Self.gameID)
        }
    }

    static let updateInsignia: NSImage = {
        let base = insignia
        let image = NSImage(size: NSSize(width: 23, height: 18), flipped: false) { _ in
            base.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            NSColor.black.set()
            NSBezierPath(ovalIn: NSRect(x: 17, y: 1, width: 5, height: 5)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()

    /// The orbit and outbound Swift from the Independent Wings pin, reduced
    /// to a single ink for both light and dark menu bars.
    static let insignia: NSImage = {
        let image = NSImage(size: NSSize(width: 19, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let orbit = NSBezierPath()
            orbit.appendArc(withCenter: NSPoint(x: 8, y: 8), radius: 6.5, startAngle: 77, endAngle: 372)
            orbit.lineWidth = 1.8
            orbit.lineCapStyle = .round
            orbit.stroke()
            NSBezierPath(ovalIn: NSRect(x: 4.7, y: 4.5, width: 5.6, height: 5.6)).fill()
            let ship = NSBezierPath()
            ship.move(to: NSPoint(x: 18.2, y: 17.5))
            ship.line(to: NSPoint(x: 9, y: 13))
            ship.line(to: NSPoint(x: 13, y: 12))
            ship.line(to: NSPoint(x: 14, y: 8.5))
            ship.close()
            ship.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

/// Observe only the windows we install this view in. Never infer identity
/// from a title, a SwiftUI implementation class or the app's key window.
struct CompanionWindow: NSViewRepresentable {
    let companion: GameCompanion
    let reviewing: Bool
    let open: (GameCompanion.Request) -> Void

    final class Link: NSView {
        weak var companion: GameCompanion?
        var reviewing = false
        var open: (GameCompanion.Request) -> Void = { _ in }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            companion?.attach(self)
        }
    }

    func makeNSView(context: Context) -> Link {
        let link = Link()
        link.companion = companion
        link.reviewing = reviewing
        link.open = open
        return link
    }

    func updateNSView(_ view: Link, context: Context) {
        view.reviewing = reviewing
        view.open = open
    }
}
