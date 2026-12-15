# An Orbit of My Own in the Mac menu bar

Click the orbit beside the clock. **Open game** brings a game window forward, restores a minimized one or opens a new one for the same captain. An unsigned captain sees **Open license office**. Time and saving begin with the signature.

- Check the berth or destination, ship, balance, hold and fuel. On a [cabin flight](SHIPS_AND_STARLINERS.md#run-a-passenger-service) the heading shows the number of passengers aboard. A booking or pending order adds its deadline, progress and speed controls.
- **Orders** opens the game’s orders desk. An open desk holds the live quote. **Pause** also freezes time while away and through a relaunch.
- Closing the last window leaves the orbit available. **Quit** exits the app. **Launch at login** is optional and uses macOS Login Items. Silent preview builds disable registration.

The SwiftUI dashboard lives in a transient AppKit popover. It shares the main game’s store and never takes audio focus. When neither view is active, the store checkpoints once and stops ticking. The next visit accounts for elapsed time, including Mac sleep. At a berth with no orders, one real day is one game day. Travel and approved orders run at one game day per second while away. The [usual offline limits](Packages/SpaceTraderKit/Sources/GamePersistence/OfflineReconciler.swift) apply. Dock time is capped at 365 game days. A booked trip stops at arrival. Finished orders pause for a decision. An [interrupted route](ORBIT_CAMPAIGNS.md#orders-during-a-disruption) returns to dock pace, so deadlines and markets keep moving until the captain pauses.

Open [**Captains**](CAPTAIN_SAVES.md) in the game with **⌥⌘K**, even if the main window is closed. Switching changes the captain shown in the dashboard and every game window. Inactive captains catch up when reopened unless paused.

## Quick check

Use a [separate test bundle](BUILDING.md#isolated-native-tests) with SILENT_PREVIEW and DOCK_TOUR. Sign a temporary license, pause and close the main window. Reopen from the orbit and confirm the same balance and date. Resume, close both views and wait a few seconds. Check that the dock date has stayed the same and open Orders. Repeat with a queued flight and check that the log contains one arrival.
