// QA only, never shipped. Append this file to the END of a temporary copy of
// SpaceTraderTests/GameDialogTests.swift. It reuses that file's private
// helpers (window, settle, click, glance, singleKeyDesk, clickTrailingKey,
// Log) and compiles only with both SILENT_PREVIEW and ORBIT_ACTIVE_CHECK.
// See QA/ActiveClick/README.md.

#if ORBIT_ACTIVE_CHECK && SILENT_PREVIEW
extension GameDialogTests {
    /// One deliberate click on a destructive plate key while the test host
    /// is the active app and its window is key. Acts only in a
    /// `dev.orb.activecheck.*` host on an unlocked console session; anything
    /// else is reported as unavailable without touching activation.
    @Test func activeCheckDestructiveClickActsOnceInAnActiveKeyWindow() throws {
        var notes: [String] = ["STARTED"]
        activeCheckWrite(notes)   // no stale result survives a failed run
        func finish(_ outcome: String) {
            notes.append(outcome)
            activeCheckWrite(notes)
        }
        guard let host = Bundle.main.bundleIdentifier, host.hasPrefix("dev.orb.activecheck.") else {
            finish("UNAVAILABLE host bundle \(Bundle.main.bundleIdentifier ?? "none") is outside dev.orb.activecheck.*")
            withKnownIssue("Active check not run: host is outside dev.orb.activecheck.*") { Issue.record("skipped") }
            return
        }
        let session = CGSessionCopyCurrentDictionary() as NSDictionary? as? [String: Any] ?? [:]
        let onConsole = session["kCGSSessionOnConsoleKey"] as? Bool == true
        let loggedIn = session["kCGSessionLoginDoneKey"] as? Bool == true
        // Present only while the screen is locked.
        let locked = session["CGSSessionScreenIsLocked"] as? Bool == true
        notes.append("session onConsole=\(onConsole) loginDone=\(loggedIn) locked=\(locked)")
        activeCheckWrite(notes)
        guard onConsole && loggedIn && !locked else {
            finish("UNAVAILABLE no unlocked console GUI session; nothing was shown or activated")
            withKnownIssue("Active check not run: no unlocked console session") { Issue.record("unavailable") }
            return
        }
        let size = CGSize(width: 900, height: 640)

        // Find the footer key's point with a standard key; that click acts
        // whether or not the app is active.
        let finder = Log()
        finder.item = 1
        let (probe, _) = window(singleKeyDesk(.standard, log: finder), size: size)
        let found = clickTrailingKey(in: probe, log: finder)
        probe.close()
        let y = try #require(found, "The column crosses the footer key")
        notes.append("key point x=700 y=\(y)")

        // Baseline while inactive, only if the host isn't already active.
        if !NSApp.isActive {
            let before = Log()
            before.item = 1
            let (inactive, _) = window(singleKeyDesk(.destructive, log: before), size: size)
            click(700, y, in: inactive)
            notes.append("inactive baseline isActive=\(NSApp.isActive) key=\(inactive.isKeyWindow) events=\(before.events)")
            inactive.close()
        } else {
            notes.append("inactive baseline skipped: host already active")
        }

        // The decision under test.
        let log = Log()
        log.item = 1
        let wasActive = NSApp.isActive
        let (window, _) = window(singleKeyDesk(.destructive, log: log), size: size)
        defer {
            window.close()
            // Let a late answer to the request land, then hand back the
            // activation this test asked for.
            activeCheckSpin(0.2)
            if !wasActive && NSApp.isActive { NSApp.hide(nil) }
            activeCheckSpin(0.2)
            notes.append("after cleanup isActive=\(NSApp.isActive)")
            activeCheckWrite(notes)
        }
        // App-level activation of this test host alone, cooperatively; the
        // system may refuse. Bounded wait.
        NSApp.activate()
        let deadline = Date().addingTimeInterval(2)
        while !(NSApp.isActive && window.isKeyWindow) && Date() < deadline {
            if NSApp.isActive && !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
            activeCheckSpin(0.05)
        }
        let active = NSApp.isActive, key = window.isKeyWindow
        notes.append("before click isActive=\(active) key=\(key)")
        guard active && key else {
            notes.append("UNAVAILABLE the test host did not become active with a key window within 2 s")
            withKnownIssue("Active check not run: the host could not become active") { Issue.record("unavailable") }
            return
        }
        // The plate has been up past GameKeyTiming.reading: window() settles
        // for about 0.48 s, and activation took longer still.
        click(700, y, in: window)
        let acted = log.events == ["pressed"] && log.item == nil
        notes.append("after click events=\(log.events) item=\(String(describing: log.item))")
        #expect(acted, "A deliberate destructive click acts in an active key window")
        if log.item == nil {
            // The plate is gone: the same point is now the bare window.
            click(700, y, in: window)
            notes.append("after second click events=\(log.events)")
            #expect(log.events == ["pressed"], "It acted exactly once")
        } else {
            notes.append("second click skipped: the plate is still up")
        }
        notes.append(acted && log.events == ["pressed"] ? "RESULT acted once" : "RESULT did not act once")
        notes.append("hover: not checked; plate keys change no visual on hover, they show a help tooltip")
    }
}

/// Runs the main loop briefly, dispatching only the app's own AppKit-defined
/// events (activation and window changes, never user input), so `isActive`
/// and key state update.
@MainActor private func activeCheckSpin(_ seconds: TimeInterval) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        while let event = NSApp.nextEvent(matching: [.appKitDefined], until: Date(),
                                          inMode: .default, dequeue: true) {
            NSApp.sendEvent(event)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
}

/// Writes the notes to the host's sandboxed temporary folder.
@MainActor private func activeCheckWrite(_ notes: [String]) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ActiveClickCheck", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? (notes.joined(separator: "\n") + "\n").write(to: folder.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
}
#endif
