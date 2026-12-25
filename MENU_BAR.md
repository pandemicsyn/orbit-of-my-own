# An Orbit of My Own in the Mac menu bar

Click the orbit beside the clock. **Open game** brings a game window forward, restores a minimized one or opens a new one for the same captain. An unsigned captain sees **Open license office**. Time and saving begin with the signature.

- Check the berth or destination, ship, balance, hold and fuel. On a [cabin flight](SHIPS_AND_STARLINERS.md#run-a-passenger-service) the heading shows the number of passengers aboard. A booking or pending order adds its deadline, progress and speed controls.
- [**Standing orders**](ECONOMY_PLAN.md#standing-orders) show landings against the flight limit and net earnings after service. The line below names the next port, explains a wait or tells you why the run ended. A newer price alert can take the place of a finished line.
- **Orders** opens the game’s orders desk. An open desk holds the live quote. **Pause** also freezes time while away and through a relaunch.
- Closing the last window leaves the orbit available. **Quit** exits the app. **Launch at login** is optional and uses macOS Login Items. Silent preview builds disable registration.

The SwiftUI dashboard lives in a transient AppKit popover. It shares the main game’s store and never takes audio focus. When neither view is active, the store checkpoints once and stops ticking. The next visit accounts for elapsed time, including Mac sleep. At a berth with no orders, one real day is one game day. Travel and ordinary orders run at one game day per second while away. Standing orders retain their chosen pace. Overnight takes a minute per game day, Long run takes five. A 352-day crossing at Long run shows **29h 20m** on the running countdown. The [usual offline limits](Packages/SpaceTraderKit/Sources/GamePersistence/OfflineReconciler.swift) apply. Dock time is capped at 365 game days. A booked trip stops at arrival. Finished orders pause for a decision. An [interrupted route](ORBIT_CAMPAIGNS.md#orders-during-a-disruption) returns to dock pace, so deadlines and markets keep moving until the captain pauses.

Open [**Captains**](CAPTAIN_SAVES.md) in the game with **⌥⌘K**, even if the main window is closed. Switching changes the captain shown in the dashboard and every game window. Inactive captains catch up when reopened unless paused.

## Coming back to a line

**While away** counts the work done during your absence. Its clock shows the game time that actually passed. If the captain reached a savings target an hour after you closed the window and paused there, the report ends at that landing.

Read **Cash** for the change in your wallet. An outbound ship may already have bought fuel and cargo. **Net** counts settled flights and deducts service. A trip carrying both freight and passengers earns both payments and adds one landing.

Choose **Orders** to inspect the whole run, including what happened before you left. The log keeps the totals when older receipts scroll off. Closing the report leaves the orders alone. If a save warning appears, read it first. The standing report waits behind it.

## Mac updates

On a [downloaded Mac build](https://github.com/pandemicsyn/orbit-of-my-own/releases)
with Sparkle, a dot beside the orbit means a new build is available. Open the
dashboard and select **Review** to see the changes. The app menu also has
**Check for Updates…**. You can defer a release, skip it or install and
relaunch. Orbit saves the selected captain before restarting. If that save
fails, the game stays open so you can retry. Finish signing any new license
before installing if you want to keep the draft.

Open **An Orbit of My Own → Settings** (**⌘,**) to change the update channel.
**Beta** includes playtest builds and stable releases. **Stable** waits for
the next stable build with a higher build number. Choosing Stable keeps
your installed build and saves. A prerelease starts on Beta and a stable
release starts on Stable unless you previously chose a channel.

Automatic checks run about every six hours while the game is running,
including with only the menu bar open. Switching checks off leaves manual
checks available. No background updater runs after you quit. Orbit uses
GitHub Pages for the [signed feed](https://pandemicsyn.github.io/orbit-of-my-own/appcast.xml)
and GitHub Releases for downloads. Update checks send no captain or game data.

## Quick check

Use a [separate test bundle](BUILDING.md#isolated-native-tests) with SILENT_PREVIEW and DOCK_TOUR. Sign a temporary license, pause and close the main window. Reopen from the orbit and confirm the same balance and date. Resume, close both views and wait a few seconds. Check that the dock date has stayed the same and open Orders. Repeat with a queued flight and check that the log contains one arrival.
