# Captains and saved games

Open **Captains** with the gear in the top bar or on the merchant license. On Mac, choose **An Orbit of My Own → Captains…** or press **⌥⌘K**. If you’re on [beta.12](BUILDING.md#only-for-the-beta12-download), upgrade to [beta.13 or later](https://github.com/pandemicsyn/orbit-of-my-own/releases) for the picker.

- **New Captain** saves your current run and opens a fresh merchant license at Ceres. Pick a portrait, name, callsign, homeworld and background, then **Sign license**. Each captain gets a separate universe, even if you reuse a name. Different callsigns help you spot similar runs.
- **Back to [callsign]** cancels an unsigned license. Quitting before you sign also leaves the last signed captain selected.
- **Switch** opens a saved captain across all game windows and the Mac menu bar. Check the portrait, background, ship, location, game day and balance from each captain’s last save. Opening one catches it up. **Save now** checkpoints the current captain without switching.

Flights and approved orders continue while you play another captain, using the same rules as time away from the game. **Pause** before switching to freeze that career. Reviewing an order only holds the clock while the desk is open in the foreground.

Each captain keeps their ships, accounts, orders, Wire library, commitments and guide progress. Switching closes open desks, disconnects local agents and discards unapproved proposals. Enable access again in the Wire library if needed.

## Delete a captain

Open **Captains** and choose the trash can beside the career. Check the name, callsign, origin, location and day before choosing **Delete Captain**. **Cancel** leaves the save alone. Deletion permanently removes that captain’s local universe, ships, orders and guide progress. There’s no undo. Make a [backup](#local-saves) first if you might want it back.

Deleting the captain you’re playing disconnects agents and returns all windows to the license office. You can sign a new license or switch to another save. The game waits for that choice, even after a restart. Deleting another captain leaves your current run or unsigned draft open. The picker leaves unreadable saves and separate backups alone.

## Local saves

Saves stay on this device. The first captain keeps `SpaceTrader/captain-v5.json` in Application Support. Additional saves use `captain-v5-<UUID>.json` beside it. The small `selected-captain` file remembers which one to open. Keep these files private. For a backup, quit the game and copy the entire folder. Renamed backups stay outside the picker.

If saving fails, keep the game open, check available storage and try **Save now** again. A failed switch leaves the current captain open. If the last save cannot be restored at launch, use **Captains** on the license to choose another one. Signing from that screen creates a separate save and leaves the unreadable file intact.
