# Voyage playtest harness (opt-in, native Mac)

A QA tool for native Mac playtests, first built for [Plan one voyage](../../ROADMAP.md#beta-23--plan-one-voyage)
and kept for later betas. It drives the
real game UI (`ContentView` in an `NSHostingView`) from a plaintext action list, and records
screenshots, visible controls and voyage state at each `snap`. It can also save and reload the
career through the game's own save path, export that save as a small synthetic fixture, and
start a later run, on another revision, from such a fixture.

Nothing here is in a build target. `run.sh` copies a source tree to a temporary folder, adds
`VoyagePlaytest.swift` to the `SpaceTraderTests` target **in that copy only**, and runs just
that suite with `xcodebuild test`. The source tree you point it at is never modified. The
test host runs silent, sandboxed, off-screen and inactive; it needs no permission and never
touches the player's saves ([Opt-in and isolation](#opt-in-and-isolation)).

## Run

Apple silicon Mac, Xcode 26 or newer. Work from fresh copies in a new temporary folder, not
from the checkout you develop in: each session gets its own folder from `mktemp`, so nothing
collides with another run or another checkout, and your tree is only read.

```sh
repo=~/src/orbit-of-my-own                 # your checkout: its working tree is never changed
git -C "$repo" fetch origin                # (fetch only updates remote-tracking refs)
qa="$(mktemp -d -t orbit-qa)"              # e.g. $TMPDIR/orbit-qa.Ab12Cd34, new each time
export PLAYTEST_INSTANCE=qa25 PLAYTEST_JOBS=3   # own work folder and app container; 3 build jobs

# Baseline: main as published (from beta 25 on it carries QA/), extracted without .git:
mkdir "$qa/main" && git -C "$repo" archive origin/main | tar -x -C "$qa/main"
"$qa/main/QA/VoyagePlaytest/run.sh" --repo "$qa/main" --out "$qa/pt/baseline" \
  "$qa/main/QA/VoyagePlaytest/baseline.play"

# A candidate branch, or your working tree with uncommitted changes (rsync-copied, .git and
# QA/ left out; the tree itself is not touched), with your own action list:
mkdir "$qa/cand" && git -C "$repo" archive origin/SOME-BRANCH | tar -x -C "$qa/cand"
"$qa/main/QA/VoyagePlaytest/run.sh" --repo "$qa/cand" --out "$qa/pt/cand" "$qa/my-journey.play"
"$qa/main/QA/VoyagePlaytest/run.sh" --repo "$repo" --out "$qa/pt/wip" "$qa/my-journey.play"

# Reload, fixture export and offline reopen, then carry the in-flight fixture into the
# candidate (any other revision works the same way):
"$qa/main/QA/VoyagePlaytest/run.sh" --repo "$qa/main" --out "$qa/pt/reload" \
  "$qa/main/QA/VoyagePlaytest/reload.play"
printf 'state\nreload\nreopen 1\nsnap landed\n' > "$qa/landed.play"
"$qa/main/QA/VoyagePlaytest/run.sh" --repo "$qa/cand" --fixture "$qa/pt/reload/fixture-in-flight" \
  --out "$qa/pt/cand-landed" "$qa/landed.play"

# The other bundled scripts run the same way against "$qa/main" or "$qa/cand":
#   menu.play, viewport4k.play, controls.play, windows.play, captains.play, scroll.play,
#   dashboard.play (menu bar dashboard and `wake`),
#   standing-escape.play (Standing desk pages and `appescape`)
```

Use the harness from the newest copy (here `$qa/main`) for every run, also against an older
`--repo`: the harness adapts to the source it builds ([conditions](#build-conditions) below)
and leaves out `QA/` of the tree it copies. Archives of tags work too
(`git -C "$repo" archive v0.1.0-beta.24`). Pick a `PLAYTEST_INSTANCE` per checkout or
parallel session; two sessions with the same name share one lock, so the second refuses to
start rather than share a build or save. Evidence stays in `$qa`; remove that folder when you
are done with it.

The observed tables in this file record the revision each one names (922346c, f63d55d,
c817466, 1a5f53f, 1928c94); scripts updated since show other strings (for example
`windows.play` now expects "Joins: …" where 1a5f53f read "Joins your plan: …"). Rerun the
script on the build under test before comparing figures.

`$WORK` below is `$(getconf DARWIN_USER_TEMP_DIR)OrbitVoyagePlaytest`, one per user (normally
the same folder as `$TMPDIR`). With `PLAYTEST_INSTANCE=NAME` (1–8 lowercase letters or digits,
starting with a letter) it is `…OrbitVoyagePlaytest-NAME` and the test host's bundle id is
`dev.orb.vq.NAME.An-Orbit-of-My-Own`, so the run has its own lock, copy, DerivedData and app
container: runs with different instance names (or none) never share them. `--out` may not
point into any other instance's work folder. Each instance builds from scratch once. `PLAYTEST_JOBS=N` (1–64) adds `-jobs N` to xcodebuild. `--repo` defaults to the checkout containing the harness folder. `--out` must be new or empty
and outside `--repo`, `~/Library` and `$WORK` (except `$WORK/out`), written without `.` or `..`
parts (default `$WORK/out/<run id>`). These checks compare folders by device and inode, so
another spelling of the same path (letter case, `/System/Volumes/Data/...`) is caught too. `run.sh` prints
the `[playtest]` log and the evidence folder. It exits 0 only when the suite ran and every
step passed. The first build takes about a minute; later runs reuse
`$WORK/DerivedData` and take 30–60 s. One run at a time (a lock in
`$WORK/lock`). `PLAYTEST_TIMEOUT` is in seconds (default 900, 60–86400);
see [Timeouts](#timeouts-and-processes). Problems found before anything is created (bad
arguments, a bad fixture, `--out` in the wrong place, another run active) exit 2 and create
nothing. After that, every failure exits non-zero and writes the reason to `ERROR.txt` in
`--out`. Scripts are limited to 64 KiB. Swift packages (Sparkle) come only from the source tree's
`Package.resolved` pins (`-onlyUsePackageVersionsFromResolvedFile`). The very first build
fetches them from GitHub into `$WORK/DerivedData`; later runs reuse them.

`run.sh` runs three steps from `$WORK/src`, with `env -i` and a minimal
environment (`HOME`, `USER`, `LOGNAME`, `TMPDIR`, `LANG`, a system `PATH`, `DEVELOPER_DIR` if
set), so nothing exported in your shell changes the build:

```sh
xcodebuild -project SpaceTrader.xcodeproj -scheme SpaceTrader -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$WORK/DerivedData" \
  -resultBundlePath "$WORK/last.xcresult" \
  -parallel-testing-enabled NO -only-testing:SpaceTraderTests/VoyagePlaytest [-jobs N] \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SILENT_PREVIEW [ORBIT_QA_VOYAGE_DRAFTS]
     [ORBIT_QA_INTERFACE_SCALE] [ORBIT_QA_CONSOLE_CONTROLS]' \
  'PRODUCT_BUNDLE_IDENTIFIER=dev.orb.vq[.NAME].$(PRODUCT_NAME:rfc1034identifier)' \
  ENABLE_APP_SANDBOX=YES ORBIT_RELEASE_VERSION= build-for-testing
# then: the built app must have a dev.orb.vq.* bundle id and the app-sandbox entitlement
#       (codesign -d --entitlements), or nothing is run ("host check failed")
# then: the same xcodebuild line with test-without-building, plus
#   TEST_RUNNER_ORBIT_PLAYTEST_SCRIPT=<base64 script> _RUN=<id> _DEADLINE=<epoch s> _SOURCE=<short sha>
#   [_FIXTURE, _FIXTURE_MANIFEST, _FIXTURE_DRAFTS: base64, from --fixture]
```

### Build conditions

`ORBIT_QA_VOYAGE_DRAFTS` is added when the copied `SpaceTrader/App/GameStore.swift` takes
`drafts: VoyageDraftArchive?` (the separate shared-plan record, from f63d55d until c817466 removed it). With
it, the harness gives the store a `VoyageDraftArchive` like `CaptainLibrary` does, checks drafts
across `reload`, and exports and imports the draft record. Without it, as on 922346c and again
from c817466 on (the plan is part of the save itself; beta 24 and main), that code is not
compiled and the plan travels in `save.json`. The condition comes from the source being built, never from the harness side.
In the same way, `ORBIT_QA_INTERFACE_SCALE` is added when `ContentView.swift` has
`enum InterfaceScale` with `factor(in window: CGSize)` (`viewport` then reports the game's
interface scale), and `ORBIT_QA_CONSOLE_CONTROLS` when the game has `ConsoleStepper` and
`ConsoleToggleStyle` (needed by `probe console`; from 79bcdfa, with the stepper's native
incrementor from bef8c08, so use bef8c08 or later such as 1a5f53f). Without them those parts
are not compiled; `probe` then fails with a message.

## Opt-in and isolation

- The suite compiles only with `SILENT_PREVIEW`, runs only when `ORBIT_PLAYTEST_SCRIPT` is set,
  and refuses to run unless the bundle id starts with `dev.orb.vq.` and the process is sandboxed
  (`APP_SANDBOX_CONTAINER_ID`). The test host app launches before any harness code, so `run.sh`
  checks the built app's bundle id and entitlements before testing. Allowed entitlements are
  the sandbox, the game's own Sparkle mach lookups, `network.client`, hardened-runtime
  `cs.*` flags, and what Xcode adds to a Debug test host: `get-task-allow`, testmanagerd
  lookups, user-selected read-only and a read-only file exception for `/` (so the injected
  test bundle can load). Anything else, such as read-write
  exceptions or app groups, stops the run ("host check failed"). The host can therefore write
  only inside its own `dev.orb.vq.An-Orbit-of-My-Own` container. Neither the app nor the
  harness opens any path outside that container (`dev.orb.vq.NAME.An-Orbit-of-My-Own` with
  `PLAYTEST_INSTANCE`). The game resolves Application Support
  inside it, so the player's `com.pandemicsyn.SpaceTrader` saves are never read or written.
- `SILENT_PREVIEW` replaces the audio output with a silent one. No sound device is opened.
  `ORBIT_RELEASE_VERSION=` keeps the Sparkle updater off even if that variable is exported.
- `start library` (opt-in, [Captain library](#captain-library)) uses the game's real
  `CaptainLibrary` instead, over the same temporary folder and defaults suite, with two
  disposable captains of its own.
- Each run signs a fresh career through the game's `.signLicense` command and the same
  `CaptainFiles` save as `CaptainLibrary` (or imports a fixture, below): `GameContent.newCareer`,
  world seed 31, the registry's default license draft (Mika Reyes, KESTREL) with the **ownName**
  origin (a Pipit at Ceres, day 12, 2,000 cr), a fixed wall clock (2027-01-15) and
  `gameSecondsPerRealSecond: 0` so the game clock never runs on its own. A first action
  `start origin ownName|offWatch|beltRat` signs the same fixed license with that origin instead
  ([Three origins](#three-origins-beta-26)). The `CaptainFiles`
  folder (in the isolated container's tmp) and a `dev.orb.vq.playtest.<run id>` defaults suite
  for guide hints and voyage drafts are removed at the end, or at the start of the next run
  if the host was stopped. The run checks that the folder holds exactly one captain file, its
  own. Outside `start library` the harness never uses `CaptainLibrary`, and it never writes `UserDefaults.standard` keys;
  `viewport` reads the game's interface scale setting from them. The app's own launch does
  create an empty `CaptainLibrary` inside the isolated container. Game controls a script
  changes through the UI (for example the sound mix's idle bleeps) save where the game saves
  them, which is that isolated container. `controls.play` puts the bleeps back when it passes;
  if it stops between those steps, the next run reads them off (remove that instance's
  container, below, to start clean).
- The test host runs as an accessory app (no Dock icon). Its own game window is ordered out,
  and the harness window sits off-screen to the right of every display, ordered back, and the
  app deactivates. Clicks, keys and
  scrolls are AppKit events sent to that window in-process; presses use the in-process
  accessibility tree (enabled by setting `AXEnhancedUserInterface` on the test host's own
  `NSApp`). No Accessibility, Screen Recording or Automation permission is needed.
- Screenshots come from `cacheDisplay`, not screen capture.

Evidence lands in `--out`: `log.txt`, `NN-name.png` (at the display's backing scale, 2x on
Retina), `NN-name.sheet.png` when a sheet or alert is up, `NN-name.controls.txt`,
`NN-name.state.json`, `fixture-NAME/`, `script.play`, `xcodebuild.log`, and `ERROR.txt` on any
failure. A
failing step stops the run and adds a `failure-stepN` snapshot.

## Reload, reopen and fixtures

- `reload` saves through `GameStore.saveNow()` and checks that the file on disk decodes to the
  live state. It then retires the store (no further writes) and launches a new one from the
  same `CaptainFiles` folder: `startup()`, then `restoreCaptain(…, atLaunch: true)`, with the
  same defaults suite. It fails unless the loaded state equals the checkpoint, the captain's
  license and issue date and the world seed match, there is no notice at all (not even an
  offline-progress recap), the store can save, and guide setting and voyage drafts (when compiled) are unchanged. A failed load
  is never replaced by a new signing. The wall clock does not move and the clock never runs.
- `reopen HOURS` (1–8760) is `reload` with the wall clock moved forward by HOURS. A hidden store
  launches with the game's own speed, so the game's offline catch-up (`OfflineReconciler`)
  runs over the gap. Its result and notice are logged. A second store then loads that save
  with the clock held and must match. This is the real offline-progress path, compressed: no
  real time passes.
- `wake HOURS` (1–8760) is `reopen HOURS` that keeps what you would see on return. The catch-up
  store is launched as in `reopen` (the game's own speed, `OfflineReconciler` over the gap), but
  with its uptime frozen, as in library mode, so its own-speed clock never moves game time. A
  second store then loads that save with the clock held and must match it, as in `reopen`; that
  second store is retired and the catch-up store, with its own `persistenceNotice` (for example
  "While away · 60 game days. Run 4/12 · …"), is shown in every window. The notice is the
  game's own, from that restore: nothing is copied, set or faked. `wake` is refused in library
  mode. The shown store keeps the game's own rate (not 0), so countdowns read in wall time ("53m
  24s left"), and its presentation clock (the top bar's time, transit countdowns, the orbit map)
  runs ahead in real time while a flight or line is accelerated: the game reads that from the
  system uptime, which cannot be injected. So game-window images after `wake` are not
  reproducible run to run; dashboard images, game state, the save and `state.json` are.
  `reload` or `reopen` after `wake` goes back to a held store.
- `fixture NAME` saves, then copies the save file **byte for byte** to `--out/fixture-NAME/`:
  `save.json`, `drafts.json` (the run's voyage draft record, when the build has one) and a
  `FIXTURE` manifest (marker, sha256 and byte counts, schema, seed, name, callsign, game day,
  step, build conditions and the source's short sha). Only the harness's own career can be
  exported: seed 31 and a license equal to the registry's default draft with the ownName origin
  (Mika Reyes, KESTREL); a `start origin offWatch` or `beltRat` career is refused ("fixture
  export is ownName only"), and `start origin ownName` exports as before. That license is the game's quick-start default, so a real player may
  have it too. Seed 31 is what marks a save as synthetic: real careers get a random 64-bit
  seed. A save is about 11–22 KB.
- `--fixture DIR` starts a run from such a folder instead of signing. `run.sh` resolves the
  folder and refuses: anything under `~/Library` (any letter case); a symlinked folder or file
  inside it; any file other than the three; a manifest over 4 KiB or without the marker; a save over 256 KiB
  or drafts over 64 KiB; byte counts or sha256 that do not match. The files travel to the
  sandboxed test host as base64 environment values (they are not logged). A build without
  `ORBIT_QA_VOYAGE_DRAFTS` ignores `drafts.json`, so its re-exports have no drafts. The harness checks
  everything again, writes the save into its own temporary `CaptainFiles` slot, and requires
  that it decodes with the game's own loader to seed 31 and exactly that license (name, callsign,
  portrait, home, origin), matching the manifest.
  A drafts record is imported only on builds with `ORBIT_QA_VOYAGE_DRAFTS` (otherwise it is
  noted and ignored). The game's loader rejects a newer or older schema, and the run fails.
  The wall clock starts at the save time, so opening the fixture adds no offline time until
  you `reopen`. The fixture folder is only read.
- Fixtures are game saves the harness produced. The checksum catches accidental damage, not
  deliberate edits: someone could edit a save and recompute it. The license check means no
  other captain gets through, but the rest of the state is trusted. Only use fixtures made by
  this harness. A fixture re-exported from another run is equal in content but not byte for
  byte (Swift's dictionary order varies).

`reload.play` is the demonstration: load a job, `reload`, export `docked-loaded`, sign and
depart, `reload` in flight, export `in-flight`, then `reopen 1`. Results, the same on 922346c
and on f63d55d:

| Step | Observed |
| --- | --- |
| `reload` docked | state, guide unchanged; f63d55d: 1 voyage draft kept |
| `fixture docked-loaded` | 21,392 bytes, day 12 (f63d55d also writes `drafts.json`) |
| `reload` in flight | Ceres → Mars, arrives day 51.06, Relief engineer, 1 passenger, unchanged |
| `fixture in-flight` | 11,036 bytes (922346c), 10,917 bytes (f63d55d) |
| `reopen 1` | +39.06 game days, "While away · 39 game days. Docked at Mars Arcadia Exchange. Received 1,165 cr. Jo Ibarra disembarked." Mars, 3,102 cr, as with `advance arrival` |
| 922346c `fixture-in-flight` on f63d55d, `reload` + `reopen 1` | same landing, 3,102 cr, 0 drafts |
| f63d55d `fixture-docked-loaded` on f63d55d / on 922346c | 1 draft restored, kept across `reload` / drafts noted and ignored |
| Edited name (checksum fixed), schema 4, extra file, symlink, wrong sha, 300 KB save, missing drafts, container path | each refused, non-zero exit |

## Timeouts and processes

- `run.sh` runs build, host check and test as one background job (stdin from `/dev/null`) in
  its own process group. On timeout, or when `run.sh` gets INT, TERM or HUP, it sends TERM to
  **that group only** (`kill -- -PGID`), waits up to 10 s while `pgrep -g` still finds members,
  then sends KILL to the same group. A second signal during clean-up is ignored. It never
  looks processes up by name and never signals anything else. (A script calling `run.sh` in the background
  should stop it with TERM: non-interactive shells start background jobs with INT ignored.)
- The test host app is started by Xcode's test runner, not by `run.sh`, so `run.sh` never
  signals it. Instead the harness inside the host arms a watchdog thread with run.sh's deadline
  (20 s before the timeout). At the deadline the host writes a `[playtest] watchdog` line and
  exits itself (`_exit`). The run reports the timeout (exit 124). Xcode treats that exit as a
  crash and relaunches the host once to finish the (already finished) suite. That second
  launch runs no harness code, so its empty license-office window can show briefly, it is
  not covered by the watchdog, and it quits on its own when it finds no tests left to run.
  The watchdog is armed when the test starts, so it does not cover a hang during the app's own
  launch. Swift Testing also cancels the test after 10 minutes; the run then stops at the next
  step. Observed: the host runs in its own process group (pgid = its pid, parent launchd),
  outside run.sh's group. TERM to `run.sh` mid-test ended xcodebuild's group within the grace
  period, and xcodebuild's own shutdown ended the host.
- The lock (`$WORK/lock/run`) names run.sh's pid and start time, the job's process group, and
  a test host that outlived `run.sh`, with its start time. A new run looks at these with `ps`
  and `pgrep` only (start times read as `LC_ALL=C TZ=UTC0`). While any of them is alive it
  refuses to start (exit 2); once all are gone it takes the lock over, under a second
  `lock.takeover` folder (only ever removed by the run that made it; one left by a killed run
  is reported for you to remove) and only if the record has not changed. A lock with a missing or
  unreadable record is never taken over; `run.sh` says so and leaves it to you. The record is
  replaced atomically. Nothing is signalled. Quit a lingering host by hand if you need to.
- Run folders and defaults suites left by a stopped host are removed at the start of the next
  run (only names shaped like run ids).

## Script vocabulary

One action per line. Blank lines and lines starting with `#` are ignored.

| Action | Meaning |
| --- | --- |
| `press QUERY` | Accessibility press on the first matching control (falls back to a click at its centre); fails on a disabled or covered match, and on a menu control (use `menu`). A toggle (role `CheckBox`, value 0/1) whose press reports false but whose value changes is not clicked again; one that is clicked must change, or the step fails. A segment of a segmented picker (role `RadioButton`, value 0) whose press reports false but that then reads 1 is not clicked either, and neither is any other control whose press reports false but that then disappears (its alert, sheet or panel closed). A destructive key, or a key in a sheet, is never clicked ([Switches](#switches-steppers-and-destructive-keys)) |
| `axpress QUERY [== VALUE]` | Exactly one accessibility press, never a click. Passes when the press reports success or the value changes; with `== VALUE`, only when the control then reads VALUE (within `timeout`). Refuses disabled or covered matches, menu controls and a control that already reads VALUE |
| `value QUERY [== VALUE]` | Log the match's accessibility value, or wait (`timeout`) until it reads exactly VALUE and fail otherwise. Switches read `0`/`1`, steppers their formatted value (`4 units`) |
| `tap QUERY` | Synthesized mouse click at the centre of the match; fails on a disabled or covered match, on a menu control and on an element in a sheet (use `press`); `click … in QUERY` refuses sheet elements too |
| `click X Y [in QUERY]` | Click at fractions (0–1) or points (>1) of the window, or of a matched element; fails on a menu control or pop-up picker |
| `menu QUERY` | List the items of a menu control (SwiftUI `Menu`): title, `#identifier`, `disabled`, `(submenu)`. [Menus](#menus) |
| `menu QUERY -> ITEM` | Choose the one item whose identifier is `#ITEM-ID` or whose title is exactly `ITEM`, running its own action; fails, listing the items, on none or several matches, and on a disabled item or submenu |
| `waitfor QUERY` | Wait until a match is visible (`timeout`, default 10 s) |
| `expect QUERY` / `absent QUERY` | Record a failure (and continue) if the match is missing / present |
| `scroll DY [at X Y \| in QUERY] [frontmost]` | Scroll the panel on top at the point (default: the window's centre): positive DY reveals lower content; fails if it cannot move. The point is hit-tested in the frontmost layer there (an attached sheet that contains it, else the window), and the innermost scrollable view on that chain moves; only when there is none does the smallest scrollable view there by area move (logged). `frontmost` refuses that fallback. [Scrolling](#scrolling-the-frontmost-panel) |
| `increment [N] QUERY [== VALUE]` / `decrement …` | N (1–200) accessibility increments/decrements (steppers, sliders), one action per step on the control as found again before each step; a step that reports false fails, and so does a disabled match. `== VALUE` then waits for the final value |
| `key SPEC` | e.g. `key cmd+2`, `key cmd+shift+c`, `key escape`, `key return`, `key tab`, arrows, `space`, `delete`. Shortcuts handled by views only; app menu items (⌥⌘K Captains…) are not reachable. Space, return and arrows (without ⌘ or ⌃) are refused while an AppKit menu control has keyboard focus; a focused SwiftUI picker without one is not detected |
| `escape` | Same as `key escape` (closes panels via their cancel shortcut) |
| `appescape` | Escape down and up through `NSApp.sendEvent` with the harness window's (or its sheet's) window number, so local event monitors see it before key equivalents, as with a keyboard. Refused with two driver windows, or when AppKit's key window is another window. [Application Escape](#application-escape) |
| `back` | Press the visible `Back to …` key, or a `Close …` key |
| `type TEXT` | Type characters into the focused field (text with a space is refused while an AppKit menu control has focus) |
| `snap NAME` | Screenshot + visible controls (role, id, label, value, frame, enabled, selected, range) + state |
| `controls [FILTER]` | Write the visible control list to the log |
| `state` | Write a one-line state summary to the log |
| `size WxH` | Resize the window content, e.g. `size 1140x780`, `size 1600x1000`. AppKit may fit the window to the Mac's display (logged when it does); ends a `viewport` |
| `viewport WxH` | Exact content size in whole points, 400–5120 by 400–2880, e.g. `viewport 2560x1440`, `viewport 3840x2160`; fails unless the content is exactly that size. [Viewports](#exact-viewports) |
| `variant contrast increased\|standard\|system`, `variant motion reduced\|full\|system` | Override Increase Contrast or Reduce Motion in the game's SwiftUI environment; `system` removes the override. No system setting changes |
| `window N` / `window 2 close` | Act on and snapshot window 1 or 2 from now on; the first `window 2` opens a second game window on the same store. [Two windows](#two-windows) |
| `start library` | Only as the first action: run the game's real CaptainLibrary with two disposable captains. [Captain library](#captain-library) |
| `start origin NAME` | Only as the first action: sign the fixed test license with origin `ownName`, `offWatch` (home Earth) or `beltRat` (any letter case). [Three origins](#three-origins-beta-26) |
| `startline N` | Only as the second action, after `start origin`: sell the starter stock and approve N (1–36) mixed standing flights at Flight pace with the Orders desk's default limits, through the game's public commands. [Three origins](#three-origins-beta-26) |
| `captains [== N]` / `captain == NAME` | Library mode: list the active and saved captains (with their `#captains.switch.…` ids), optionally requiring N in all; `captain` checks the active captain's name (`none` at the license office, in any mode) |
| `probe console` / `probe counts FLIPS STEPS` / `probe game` | Show the game's ConsoleStepper and console switch on a harness panel, check how often their bindings changed, then show the game again |
| `wait S`, `settle S`, `timeout S` | Sleep; pause after each action (0.4 s); `waitfor` limit |
| `guide off` / `guide on` | Turn the first-voyage port guide off or on |
| `advance DAYS` / `advance arrival` | **Not a UI action.** Advances game time through `GameStore`, by whole days or exactly to the booked arrival (stands in for waiting out a flight) |
| `reload` | Save, retire the store, load a new one from the save file; must be unchanged (above) |
| `reopen HOURS` | `reload` after HOURS of wall time away (offline catch-up), 1–8760 |
| `wake HOURS` | `reopen`, but the catch-up store itself stays on screen with the game's real return notice ([below](#reload-reopen-and-fixtures)), 1–8760 |
| `fixture NAME` | Export the save (and drafts) to `--out/fixture-NAME` for `--fixture` (letters, digits, `-`) |
| `dashboard NAME [orders]` | Snapshot the game's real `MenuBarDashboard` on the run's store at its own fitting size (`NN-dashboard-NAME.png`, `.controls.txt`, `.state.json`); with `orders`, press its Orders key once and open the current window's Orders desk. [Menu bar dashboard](#menu-bar-dashboard) |

`QUERY` forms: `#identifier`, `#identifier-prefix*`, `label=Exact`, `label^=Prefix`,
`role=Button text`, or plain text (identifier, then exact label, then case-insensitive
"contains" over label and value). Add ` @N` for the Nth match in reading order. Enabled
matches win over disabled ones. Screens underneath an overlay stay in the tree as disabled
elements, so `waitfor`/`expect` can still match covered text; `press` and `tap` prefer
buttons and refuse disabled matches. "Visible" means inside the window: rows scrolled out
of an inner list but still inside the window frame are listed too. Use `controls` or a snapshot's `.controls.txt` to find ids,
for example `#dock.jobs`, `#dock.cabin`, `#dock.plan`, `#orders.open`, `#job.load`,
`#job.plan`, `#plan.fly`, `#plan.authorize`, `#cabin.review`, `#cabin.prompt`, `#cabin.party.ID`.
Identifiers change with the game: c817466 (beta 23) replaced `#flight.depart` with `#plan.fly`
and removed the Cabin's `#cabin.confirm` panel, and beta 24 asks through the `#cabin.prompt` plate.

## Exact viewports

`size` asks AppKit for a content size, and AppKit fits a titled window to a display: on a
laptop `size 3840x2160` gives 3840x891 (3840x1858 on a 3360x1890 display), so 4K layouts could
not be checked. `viewport WxH` sets that one frame without the display fit (the harness window
overrides `constrainFrameRect(_:to:)` only while a viewport is set). The game still runs in the
same `NSHostingView` in the same off-screen window, so layout, hit testing, clicks, keys,
scrolling, accessibility, sheets and snapshots all work at that size, and nothing about the
Mac's displays or settings changes. It is a real window of that size, not a scaled picture.

After `viewport`, at every `snap` and when the script ends, the harness checks and logs:
the hosting view's bounds and the window's content rect (both must equal the request), the
pixel size at the window's backing scale (each snapshot PNG must be exactly that), the game's
`InterfaceScale` setting with its factor and the layout size that factor gives the game
(computed with the game's own `factor(in:)`, not measured), and how far the visible controls
reach. A size or pixel difference is a failure, as is a snapshot that cannot be encoded or
written while a viewport is set. Observed on 1a5f53f (`viewport4k.play`):

| Request | Logged |
| --- | --- |
| `size 3840x2160` | content 3840x1858 (fitted to a 3360x1890 display), logged, step passes as before |
| `viewport 3840x2160` | content 3840x2160 pt, 7680x4320 px PNG, Automatic x2.00, so the game lays out at 1920x1080; controls reach 3840x2146 |
| `viewport 2560x1440` | content 2560x1440 pt, 5120x2880 px, Automatic x1.33, again 1920x1080 |
| Cabin `#cabin.review` at 4K | `#cabin.prompt` "Add Rafi Haddad for Vesta?" centred, 525 cr fare, Cancel / Review plan without them / Add 1 passenger and review; after Cancel and after Escape the logged `state` (day, credits, cargo) is unchanged (compare the lines; the script does not assert it) |
| `variant contrast increased` at 4K | the plate's keys draw firmer borders and legends |

A 4K snapshot is 3–6 MB. `size` ends a viewport (and its checks) and behaves as before.

## Switches, steppers and destructive keys

AppKit's switch flips on an accessibility press and still reports false (the game's
`ConsoleControlTests` notes the same), so `press` used to click as a fallback and flip it
back. Now, for a toggle (role `CheckBox` reading 0 or 1), `press` reads the value before, makes
one accessibility press and, when it reports false, waits up to 1.5 s for the value to change.
If it changed there is no click. If not, the old click fallback runs and the value must then
differ from before, or the step fails: a press that lands later than 1.5 s and the click
would flip it back, and that is reported as a failure, never passed.

Other controls: alert and sheet buttons also act and report false ("Delete Captain",
"Insert Vesta"). When the press reports false, `press` now waits up to 1 s. If the control has
gone (no visible element with its role, identifier and label is left), it acted, and there is no click. A twin with the same role, identifier and label elsewhere keeps it "present".
Otherwise a destructive key or a key in a sheet fails the step: clicks only reach the main
window, so one would land on whatever lies under the sheet. Any other control gets the old
click fallback.

`axpress QUERY` never clicks: one press, and the step fails unless the press reports success
or the value changes. `axpress QUERY == VALUE` also requires the control to read VALUE
afterwards and refuses when it already does (a no-op press would pass). `value QUERY == VALUE`
asserts a value without acting. Values are read again by query after each action, because
SwiftUI can replace the node; a re-found match with a different role or identifier counts as
gone.

`increment`/`decrement` act once per step on the control found again before that step. The
game's `ConsoleStepper` presents a native incrementor (role `Incrementor`, value `4 units`):
each action reports success and moves one step, clamps at the bounds and holds there, and a
disabled one is refused before any action. A false report fails the step, as before; steps are
never repeated. Without `== VALUE` a step that reports success but does not move (at a bound)
passes, so assert the value when it matters.

A key is destructive when its accessibility label says "can’t be undone" (in-game dialog keys
with the destructive role) or it is an AppKit button with `hasDestructiveAction` (alerts and
confirmation dialogs in sheets). `press` never clicks one as a fallback; a false report fails.
`menu` controls stay refused by `press`, `axpress`, `tap`, `click` and `key` as before.

`variant` sets `colorSchemeContrast` and `accessibilityReduceMotion` for the game's SwiftUI
views through their writable environment keys (`_colorSchemeContrast`,
`_accessibilityReduceMotion`, as previews do). The game's own contrast and motion variants
(firmer strokes, no animations) then draw in snapshots. The system setting stays as it is, and
AppKit-drawn parts (native menus, sheets' own chrome) keep following it.

`probe console` replaces the game in the harness window with a small panel holding the game's
`ConsoleStepper` (0–7, step 2, `4 units`), a disabled one, the console switch and a line showing
the environment the variants set. `probe counts FLIPS STEPS` checks the bindings themselves
(and that the disabled stepper never changed). `probe game` (or `reload`) shows the game
again with a fresh view tree, so its navigation starts over. Observed on 1a5f53f (`controls.play`):

| Step | Observed |
| --- | --- |
| `press #guide.enabled` | press reported false, value 1 → 0, no click |
| `axpress #guide.enabled == 1` | one press, reported false, value 0 → 1 |
| `axpress #sound.cabinTones == 0`, `press #sound.cabinTones` | 1 → 0 → 1, no clicks |
| `press #probe.switch`, `axpress #probe.switch == 0` | 0 → 1 → 0; binding changed twice |
| `increment`, `increment 2`, `decrement 2` on `#probe.stepper` | 4 → 6 → 7 (held) → 5 → 3 units; binding changed 4 times |
| `variant contrast increased`, `variant motion reduced` | `#probe.environment` reads "contrast increased · motion reduced"; `system` restores "standard · full" |
| One-line scripts after `probe console`: | |
| `increment #probe.locked` | refused: disabled |
| `axpress #probe.switch == 0` while 0 | refused before pressing |
| `axpress #probe.stepper` | one press, reported false, no change: fails, no click |
| `increment #probe.stepper == 9 units` | fails: reads 6 units |

## Menu bar dashboard

`dashboard NAME` shows the game's own `MenuBarDashboard` (the Mac menu bar panel), built with
its usual initializer on the run's current store (in library mode, the library's), in a
borderless off-screen window of its own at the view's fitting size, as `GameCompanion` sizes
its popover. The run checks that the content and the image are exactly that size (356 points
wide; the height follows the content) and writes `NN-dashboard-NAME.png` (2x on Retina),
`.controls.txt` and `.state.json` like `snap`, then orders the window out and drops its view.
The panel reports itself key while it is up, as the companion makes its popover key, so its
controls draw active; the driver windows' key state does not change. `variant` applies to it
too. The harness creates no status item, popover or `GameCompanion` (the test host app's own
launch still puts its status item in the menu bar; see [Known limitations](#known-limitations)). Its `MacUpdates` gets no version and
the run's own defaults suite and is never started, so there is no updater and no update row. The
driver's windows, the selected window and their key state are not touched.

`dashboard NAME orders` then makes exactly one accessibility press on the dashboard's
`#menu.orders` key, never a click. Its action asks the harness to show the game with Orders,
which the harness delivers as `GameCompanion` would to a game window: it closes the dashboard,
then runs `press #orders.open` and `waitfor #orders.close` in the current driver window (or
notes that its desk is already open). Unlike the companion, it does not first close a Sound or
Captains panel in that window, so with one open the press fails as covered. The step fails if the dashboard asks for anything else
(Open game, an update review), or for nothing. No other dashboard control (Pause, Open game,
Launch at login, Quit) is ever pressed; in the `SILENT_PREVIEW` build the login switch is
disabled, and only `SMAppService.mainApp.status` is read for the test host.

`dashboard.play` (55 steps) sells the starting cargo, starts a standing line through the desk's
Standing page (default terms: 12 flights, Overnight), and shows the dashboard docked, running,
after `wake 1` and `wake 24`, and after `reopen 1`. One command, from a fresh archive of the
branch that carries this harness. The `dashboard` and `wake` steps compile against any `--repo`
from 922346c on (the initializers they use are unchanged since); `dashboard.play` itself expects
this revision's Market and Standing page identifiers:

```sh
qa="$(mktemp -d -t orbit-qa)"
mkdir "$qa/cand" && git -C "$repo" archive origin/orbit25/companion-check | tar -x -C "$qa/cand"
PLAYTEST_INSTANCE=qa25bar PLAYTEST_JOBS=2 "$qa/cand/QA/VoyagePlaytest/run.sh" --repo "$qa/cand" \
  --out "$qa/pt/dashboard" "$qa/cand/QA/VoyagePlaytest/dashboard.play"
# $qa/pt/dashboard/NN-dashboard-*.png and .controls.txt are the dashboard; NN-woken-*.png
# the game window with the return notice. A warm build takes about a minute.
```

Observed on 42ee72c with this harness:

| Step | Observed |
| --- | --- |
| `dashboard docked` | 356x419 pt, 712x838 px: Docked, Real time, Day 12, Ceres; Mika Reyes; 2,000 cr; Orders "Plan a route or set a price alert"; `#menu.pause`, `#menu.open`, `#menu.quit`, `#menu.login` (disabled) |
| `dashboard docked-orders orders` | press returned true; `#orders.open` pressed in window 1, desk open, reviewing orders |
| `press #standing.start` | in flight Ceres → Vesta, job Gauge House, orders active |
| `dashboard standing-running` (day 14) | 356x503 pt: In flight, Ceres → Vesta, ETA day 30, 11%, speed picker; Orders · 2 unread, "Standing · 0/12 landed · 0 cr" |
| `wake 1` | +60 game days: "While away · 60 game days. Run 4/12 · 6 × Bearing Sets to Titan Stillwater. … 3 landings while away · Freight 4,092 cr · Spent 1,742 cr · +2,458 cr net after service. Cash +2,350 cr. …" on the transit screen |
| `dashboard woken-running` | Vesta → Titan, "53m 24s left", 14%; "Standing · 3/12 landed · +2,458 cr"; its Orders key opens the desk |
| `wake 24` | +456.15 game days: "Run 12/12 · Titan Stillwater. Standing orders complete. Net 1600 cr. 9 landings while away · … +16,416 cr net after service. Cash +17,607 cr." on the dock; paused |
| `dashboard woken-finished` | 356x435 pt: Docked, Paused, Day 530, Titan Stillwater; 22,279 cr; Orders · 17 unread with the completion line; Resume |
| `reopen 1` | +0.00 game days, no notice (the finished line pauses the clock); parity holds |

A single `wake 12` instead of `wake 1` + `wake 24` lands on the same day 530.15 and 22,279 cr.
`baseline.play`, `reload.play`, `windows.play` and `captains.play` pass unchanged with this
harness. In library mode with two windows, `dashboard … orders` from window 2 opens window 2's
desk and leaves window 1's closed.

## Application Escape

`key` and `escape` send a key to the harness window itself: on key down the window's
`performKeyEquivalent(with:)` runs first and, if nothing takes it, `sendEvent(_:)`. That skips
`NSApplication.sendEvent(_:)`, where AppKit runs local event monitors
(`NSEvent.addLocalMonitorForEvents`) before any key equivalent. A view that claims Escape
through such a monitor, as the Standing desk's `StandingEscapeClaim` does on its route editor
and strategy library, therefore never sees `escape`: the Orders desk's close key takes it and
Orders closes. With a keyboard the monitor answers first.

`appescape` sends the same Escape down and up through `NSApp.sendEvent(_:)` instead, with the
harness window's (or its attached sheet's) window number. It stays in the test host: no event
is posted to the system, no other app is reached, and the app is not activated (the log shows
the app's key window, normally "none"). The window number scopes the monitors (the desk's
claim checks it) and the final delivery; an Escape no monitor takes also passes through
AppKit's app-wide key-equivalent pass, where the main menu has no plain-Escape item. So
`appescape` is refused while a second driver window is open, and when AppKit's key window is
another window, which would get the key. `key`, `escape` and every other action are unchanged.

`standing-escape.play` (57 steps) sells the starting cargo, opens Orders → Standing and checks
on orbit25/cockpit (d040a74):

| Step | Observed (d040a74) |
| --- | --- |
| `#standing.route` → `appescape` | back on the draft (`#standing.start`), route editor gone, Orders open |
| Strategies: save "Ceres loop", `#strategies.delete` → `appescape` | only the delete plate closes; library and its row stay, Orders open |
| `appescape` again | back on the draft, library gone, Orders open, still "Strategies · 1" |
| Strategies → `#strategies.back` | back on the draft, Orders open |
| `appescape` on the draft | Orders closes; the logged `state` is day 12, 2,415 cr, empty hold (not asserted) |
| `escape` instead of the first `appescape` (variant noted in the script) | "key equivalent handled": Orders closes and the editor with it, as reported from the synthetic playtest |

So Orders closing on `escape` is a harness artefact, not a game bug: the game's own
`StandingDraftCockpitTests` send Escape through `NSApp.sendEvent` and pass, as `appescape` does.

## Two windows

The game can show several windows, each with its own `ContentView` (navigation, panels,
in-game dialogs, sheets) observing one `GameStore`. `window 2` opens a second off-screen
`PlaytestWindow` with its own `NSHostingView` and `ContentView` on the run's store (in library
mode, the library's), 1140x780, further right than window 1. From then on every action,
query, `snap`, `size`/`viewport` and key goes to the selected window, and `window 1` switches
back. Each window keeps its own viewport. Events are sent to that window only, in-process, as
before. No real window is focused, and the app stays inactive. With two windows, only the
selected one reports itself key (`isKeyWindow`), and AppKit's did-become/resign-key
notifications are posted in this process when switching. Whether SwiftUI's `appearsActive`
(sound focus, guide narration, supply review) then follows the selected window is not checked:
the app itself stays inactive. With one window nothing changes. `window 2 close` closes the
second window as a window close would: its views disappear (`onDisappear` runs). `reload` puts the reloaded store in every open window.

Observed on 1a5f53f (`windows.play`, 48 steps):

| Step | Observed |
| --- | --- |
| Window 1: Cabin → `#cabin.review` | boarding decision up: "Starts a plan: Ceres → Vesta." |
| Window 2 | own dock, no dialog; Jobs → Jo Ibarra → `#job.load` buys 4 water (1,937 cr, 6 water) |
| Window 2: `#job.plan`, `menu #plan.insert.1 -> Vesta` | the game's "Insert Vesta?" confirmation (a sheet on window 2); window 1's decision is still up |
| Window 2: `press #plan.confirm` | press reported false and the sheet closed: no click; plan Ceres → Vesta (ETA day 37.65) → Mars |
| Window 1 | the still-open decision now reads "Joins your plan: Ceres → Vesta → Mars."; Cancel closes it, window 2's plan keeps both stops |
| `viewport 900x640` in window 2, `viewport 1140x780` in window 1, back to 2 | each snapshot has its own window's exact size (1800x1280 and 2280x1560 px) |
| `window 2 close` | window 1 acts again: dock shown, no decision |
| `window 2 close` while "Insert Vesta?" is up (variant of `windows.play`) | refused: "window 2 has a sheet up (an alert or dialog); answer it in window 2 before closing" |

`window 2 close` is refused while window 2 has a sheet up (ending a SwiftUI alert from outside
could run one of its actions); answer it first. `window N` and
`window 2 close` are refused while `probe console` shows (it replaces the active window's
content).

## Three origins (beta 26)

`start origin NAME`, as the first action, signs the run's career with one of the three beta 26
origins instead of the default. It is the same fixed test license (the registry's default
draft: Mika Reyes, KESTREL, portrait f1), sent through the same `.signLicense` command into the
same isolated `CaptainFiles` slot, with world seed 31, the fixed wall clock and the held game
clock. Only the origin and, where the game requires it, the homeworld change. Every origin
signs and starts docked at Ceres on day 12 (the game issues licenses only there):

| `NAME` | Origin | Homeworld | Expected start (game data at 2c5d608) |
| --- | --- | --- | --- |
| `ownName` | Under My Own Name | Ceres | Kite Pipit, Relief engineer dispatch, +400 cr. Identical to a run without `start` |
| `offWatch` | Off Watch | Earth (the license office refuses any other) | Pelagic Petrel, Garden passage dispatch, +400 cr |
| `beltRat` | Belt Rat | Ceres | Meridian Cicada, Arcadia coolant dispatch, Miner's rate out of Ceres |

The log names the origin, home, hull and the `state` line. The run fails before the first step
if the license is refused, comes back different, or anything other than the run's one save is
in the folder. NAME is matched without regard to case; the earlier careers (courier,
dockworker, corporate) are refused, and so is `start origin` with `--fixture` or after the
first action. `reload`, `reopen` and `wake` work for all three: they check that the reloaded
captain has the same license, issue date and seed. Fixture export stays ownName only, because
`--fixture` imports exactly that license; `start origin ownName` can export.

`startline N` (1–36), only as the second action, gets a realistic career moving without the
Market and Standing desk steps of `dashboard.play`. It refuses unless the run's own
`start origin` career is untouched: same license and seed, no game time passed, docked with no
flight, passage, standing report or active orders. Then, only through `GameStore.send` with the
game's public commands, as the Market and the Orders desk send them:

1. sells everything in the hold at this berth at the posted price (one `.sell` per good);
2. drafts the Orders desk's fresh defaults for the new balance: open routing from this berth,
   spend up to 75% of cash per flight (500–999,999), keep 20% (at most 5,000) and 2 fuel,
   minimum net 50, 30-day wait, balanced priority, every permission off (no pairing,
   look-ahead, empty hops or savings stop), then sets mixed public work, Flight pace, N flights
   and service below the wear reserve on;
3. approves them once with `.schedule(.standing(terms))` for the boarded ship, as the desk's
   start key does. The engine validates the terms and dispatches the first flight from
   today's board (it does not re-run the desk's forecast). An accepted line that stops at that
   first dispatch fails the step with the game's latest order message.

It writes no state, save or clock directly and grants no new permission; a refused sale or line
fails the step with the game's own message. Everything after it is ordinary script: `snap`,
`press`, `dashboard`, `advance`, `reload`, `reopen`, `wake`. At Flight pace a line flies one game
day per second of its own clock, so `reopen 1` or `wake 1` (3,600 game days of catch-up) should
see most lines of up to about 24 flights through; open-routing legs of 60–200 days plus waits
can take 36 flights past that, so use `reopen 2` there. `advance DAYS` steps through a line in
the held clock. `startline` must directly follow `start origin`: put `size`, `viewport` and
everything else after it. The desk's own
start key, forecast and terms are not exercised by `startline`; use `dashboard.play` or
`standing-escape.play` for those.

These were the seed-31 checkpoints in the beta 26 integration runs. Start with
`start origin NAME`, then `startline N` and `reopen HOURS` using the values below.
Each run reached the end of its line and a further `reload` preserved the state.
Check the decisions and signed terms first. Prices and travel times can change
as the economy evolves.

| Origin | N | Hours | Docked on day | Balance | Review |
| --- | ---: | ---: | --- | ---: | --- |
| ownName | 6 | 1 | 236.66 at Titan | 11,150 cr | Compare both bids and preview the Vesta pickup. The clock, cargo and credits stay put. |
| offWatch | 12 | 2 | 1,634.90 at Titan | 20,275 cr | Try ⌥1 through ⌥4 in Shipbuilders. Caldera and Pelagic have made introductions. |
| beltRat | 25 | 2 | 1,566.43 at Ceres | 33,574 cr | Check the small ship license, the bulk ore endorsement and the distinction cards in Accounts. |

The following example also exercises the wake report and the menu bar dashboard.

```sh
# One run per origin, from a fresh archive of the build under test (see Run above):
for origin in ownName offWatch beltRat; do
  cat > "$qa/$origin.play" <<PLAY
start origin $origin
startline 12
state
snap line-approved
press #orders.open
waitfor #orders.close
snap orders-running
escape
absent #orders.close
dashboard running
wake 1
state
snap woken
dashboard woken
reopen 1
state
snap reopened
PLAY
  PLAYTEST_INSTANCE=qa26 "$qa/cand/QA/VoyagePlaytest/run.sh" --repo "$qa/cand" \
    --out "$qa/pt/$origin" "$qa/$origin.play"
done
```

## Specialist careers (beta 27)

Use disposable, licensed fixtures at the local dealers with enough working capital and no active orders. The Job identifiers below use the lane prefix because the board refresh changes the posting ID. Wait for a new preview before pressing Fly. Prices, deadlines and even the better first stop depend on the date.

- **Shrike at Earth-Luna.** Press `#dock.jobs`, then `#job.board:express.dialysis*` and `#job.preview`. Record the net, press `#plan.fly`, reload in transit and advance to arrival. The four machines paid 1,021 cr net on the reference flight.
- **Bastion on Mars.** A stock deck can take both buyers. Compare the displayed net to the two receipts together. In the reference run, Ceres paid 7,157 cr net and Vesta paid 8,436 cr net. After the reload, 24 microchips should still be signed for Vesta if Ceres was first.

```text
size 1900x1100
press #dock.jobs
press #job.board:line.hoists*
press #job.pair.find
timeout 30
waitfor #job.pair.adopt
snap pair
press #job.pair.adopt
waitfor #plan.fly
press #plan.fly
advance arrival
snap first-receipt
reload
state
press #dock.plan
waitfor #plan.fly
press #plan.fly
advance arrival
snap second-receipt
```

- **Albatross at Neptune.** In `#ship.outfitter`, preview `#refit.system.sunfoil` and open `#refit.trial` to inspect the route cost. In a separate run fit `#refit.system.salon`, reload and fly `#job.board:packet.envoy*` to Titan and `#job.board:packet.accord*` back. Verify separate fares, both receipts and the first client's next eligible day. The original job should still be absent on an immediate return.

## Captain library

`start library`, as the first action, replaces the run's own seed-31 captain with the game's
real `CaptainLibrary`, built as `SpaceTraderApp` builds it, except for:
- the folder: the run's temporary `CaptainFiles` folder in the isolated container;
- the defaults: the run's `dev.orb.vq.playtest.<run id>` suite, which the library uses for guide records and clears on delete (the game's radio history and `@AppStorage` view settings use the test host's standard defaults, which are the isolated `dev.orb.vq.*` container's, so the library's radio-history cleanup has nothing to remove there);
- the clock: the run's fixed wall clock;
- uptime: frozen, so no game time passes on its own. The game's own speed then has nothing to run on.

Each window shows `SpaceTraderApp`'s window content:
`ContentView(store: library.store, captains: library).id(ObjectIdentifier(library.store))`
at its minimum frame. A captain change therefore gives every window a new identity, as in the
game.

The run signs two disposable captains through the game: "Library Test One" (QA-ONE) with
`.signLicense`, then `newCaptain()` and "Library Test Two" (QA-TWO), and resumes the first.
Their world seeds are random, as in the game. After that, everything happens through the
UI: the gear (`#captains.open`), `#captains.switch.…`, `#captains.delete.…` and the game's
own "Delete Captain" alert. The folder may only ever hold the run's two licenses. This is
checked after setup, at every `captains` step and at the end, and the folder must be empty
before the library is built. Library runs never use the player's `CaptainLibrary` folder or
defaults, nor `GameCompanion` (menu bar and updates); the menu bar's "Captains…" item is not
reachable. Without a companion, `ContentView` uses its `store.showWindow`/`hideWindow` path
for window lifecycle, not the app's companion path. The ids in `#captains.delete.…` are save
file names (`captain-v5.json` at 1a5f53f); `captains` lists them, so read them from there when
the save schema changes. `reload`, `reopen` and `fixture`
are refused in library mode, and `--fixture` cannot be combined with it. Runs without
`start library` are unchanged.

Observed on 1a5f53f (`captains.play`):

| Step | Observed |
| --- | --- |
| Start | Library Test One active; Library Test Two saved (`captains == 2`) |
| Window 2: Cabin decision up; window 1: gear → `#captains.switch.…` | Library Test Two active; window 2's decision is gone (new identity), its dock shows |
| `#captains.delete.captain-v5.json` → "Delete Captain" | the alert's press reported false and the alert closed: no click; 1 captain left, still Library Test Two |
| Delete the active captain | `captain == none`, 0 captains; both windows show the license office |

## Scrolling the frontmost panel

`scroll` used to move the smallest scrollable view whose frame contained the point, and looked
only in the main window. A short panel on top (an in-viewport dialog, or a sheet, which the
main window's view tree does not contain) then lost to a covered list underneath. Now the
point is hit-tested like a real pointer: in the innermost attached sheet whose frame contains
it, otherwise in the window. From the view hit, the first enclosing `NSScrollView` with more
content than fits moves. If that chain has none (the panel on top is short, or not a platform
scroll view), the smallest scrollable view by area *in that same layer* moves, and the log
says "smallest by area; nothing scrollable on the hit chain". A sheet's layer never falls
through to the window under it. Add `frontmost` to fail instead of falling back. Each step
logs the view, its layer, its size and the method, e.g.
`scrolled HostingScrollView in the sheet 546x576 to y=137 of 137 (hit-tested)`.

Hit-testing sees AppKit views only, so a SwiftUI panel drawn without a view of its own could
still let the hit land in the list it covers. As a cross-check, the smallest enabled
listed element at the point (one with a label, value or identifier) (leaving out containers of the whole scroll view; the
game disables or hides covered content) must have the view that would move among its
accessibility parents. If it does not, `frontmost` fails ("… is not inside the
HostingScrollView that would move …; it may be covered") and plain `scroll` logs that as a
warning and scrolls. With no enabled element at the point there is nothing to check. The
check covers the window and its first sheet only.

Observed on 1a5f53f at 600x540 (`scroll.play`, 31 steps, all `frontmost`):

| Step | Result |
| --- | --- |
| Cabin, `scroll 2000 at 0.5 0.6` | departures list 600x240, y=102 of 102, hit-tested |
| Boarding decision up, `scroll 200 at 0.5 0.5` | the dialog's own 572x348 scroll view, y=21 of 21. The covered departures list (600x240) also contains the point and is smaller, so the old rule would have moved it |
| Wire library sheet, Story packs, `scroll 300 at 0.5 0.61` | "in the sheet 546x576", y=137 of 137; the sheet image shows the packs moved |
| Surprises (short at day 12), `scroll 670 at 0.5 0.61` (one-line script) | fails: "no scrollable view at that point in the sheet (1 scroll views there)". The 9566413 driver instead reported "scrolled HostingScrollView to y=670 of 699": the Wire page under the sheet |
| the same with `frontmost` (one-line script) | fails: "nothing scrollable on the hit-tested chain in the sheet …" |
| boarding decision up, `scroll 200 at 0.5 0.84` on its footer keys (one-line script) | fails: "no scrollable view at that point (2 scroll views there)"; the covered list stays put |
| `scroll 200 at 0.5 0.5 frontmst` | refused: "scroll at needs exactly X Y (then optionally 'frontmost')"; `Frontmost` is accepted |
| sheet closed, Wire page, `scroll 300 at 0.5 0.61` | article column 409x448, hit-tested |
| `baseline.play` (922346c version) `scroll 300 at 0.8 0.6` | now the quote column under the point (455x574, y=300 of 947, hit-tested; the snapshot shows the departure summary). Before, the smallest containing view moved (y=81 of 81) and the quote stayed put. The script passes as before (54 steps) |

`press Surprises` there reported false and the segment read 1 afterwards; it was not clicked.

## Menus

Pressing or clicking a SwiftUI `Menu` starts AppKit's modal menu-tracking loop, which never
returns without a real mouse, so the run would block until the watchdog. `press`, `tap`,
`click` and `key` therefore refuse menu controls, and `menu` reaches their items instead,
without ever showing the menu:

1. The element must sit on an AppKit `NSPopUpButton` in the harness window's own view tree:
   hit-testing the element's centre must find the button whose cell (or itself) is that
   accessibility element. A covered or scrolled-out control fails ("no menu control at the
   centre"); scroll or resize first.
2. The harness calls the menu delegate's public `menuWillOpen(_:)`, as AppKit does before it
   shows a menu. SwiftUI then builds the real items on its next view update; the harness runs
   layout passes on its own hosting view until visible items appear, up to `timeout`.
3. It lists the items, or picks exactly one by `#identifier` (the view's
   `accessibilityIdentifier`) or exact title, calls `menuDidClose(_:)`, and runs the item's
   own action with `NSMenu.performActionForItem(at:)`. A pull-down's title item is skipped. The game state changes only through
   that action, as when a player chooses the item.

`menu` reaches controls in the main window only, not inside sheets (it fails with "no menu
control at the centre" or "has no AppKit menu control at its centre"). If closing the menu rebuilds it, the chosen item must still be there,
or nothing is chosen.

Everything happens inside the test host process: no menu window, no global or synthetic
system events, no Accessibility permission, no other application. Failures are steps like any
other: no match or several matches (with the item list), a disabled item or submenu, a
disabled control, no items within `timeout`, an empty `-> ITEM`.

`menu.play` exercises this on itinerary builds (c817466): load the Vesta coolant job (a new
captain has no plan; loading it drafts one), `#dock.plan`, insert Mars before Vesta by title,
extend to Titan by identifier, then at 1140×1100 add the Mars → Vesta passenger from
`#plan.stop.2.work` and see `#plan.stop.2.disembark` appear:

| Step | Observed (c817466) |
| --- | --- |
| `menu #plan.insert.1` | 7 items, `"Mercury" #plan.insert.1.station.mercury-helios-forge` … Neptune |
| `menu #plan.insert.1 -> Mars` | Mars becomes stop 1, Vesta stop 2 |
| `menu #plan.extend -> #plan.extend.station.titan-stillwater` | Titan becomes stop 3 |
| `menu #plan.stop.2.work` | `"1 passenger → Vesta · 989 cr net" #plan.stop.2.work.cabin` |
| `menu #plan.stop.2.work -> #plan.stop.2.work.cabin` | Tess Lin, Signs later, boards at Mars, leaves at Vesta |
| `press #plan.insert.1` | refused at once: "opens a menu; use `menu #plan.insert.1`" |
| `menu #plan.insert.1 -> Pluto` | fails, listing the 7 items |

At 1140×780 the plan's work menus sit under the fixed footer (the plan's scroll view has only
a few points of travel), so `menu.play` resizes first. On beta 24 (1928c94) inserting a stop asks
"Insert Mars?" (`#plan.confirm`) before it changes the plan, the Titan extension still applies at
once, and the opened Mars → Vesta leg puts its work menu under the footer even at 1140×1100, so
the script scrolls the plan first (`scroll 400 at 0.8 0.5`). The work menu then also lists
"boards next shift" variants (`#plan.stop.2.work.cabin.shift`). The script passes, 27 steps.

## Baseline evidence (beta 24, 1928c94)

The bundled scripts follow the game's current identifiers. With this harness, all eight pass
against a fresh archive of v0.1.0-beta.24 (1928c94, which predates `QA/`), with
`PLAYTEST_INSTANCE=qa25 PLAYTEST_JOBS=3`.
`baseline.play` takes 58 steps (`** TEST EXECUTE SUCCEEDED **`, about 25 s with a warm build):

| Step | Observed (1928c94) |
| --- | --- |
| Start | Ceres, day 12, 2,000 cr, Pipit, fuel 70/82, 2 water, 1 machinery |
| Jobs → Jo Ibarra → `#job.load` "Buy 4 Water · 63 cr" | 1,937 cr, 6 water; button becomes "Plan delivery to Mars" |
| `#job.plan` | Flight with the voyage plan Ceres → Mars, `#plan.fly` "Fly to Mars now, Nothing to buy first" |
| `scroll 300 at 0.8 0.6` | the plan column, 455x515, y=300 of 992, hit-tested |
| Cabin `#cabin.review` | boarding decision `#cabin.prompt` "Add Rafi Haddad for Vesta?"; Cancel closes it |
| Cabin `#dock.plan` | the same decision first (a suggested passenger needs an explicit choice); `#cabin.prompt.skip` opens Flight without him |
| Orders → Escape, `tap`, `key cmd+2`, `click … in #dock.cabin`, 1600x1000 | as on 922346c |
| Jobs → `#plan.fly` | Ceres → Mars, arrives day 51.06, job Relief engineer, 1 passenger, fuel 36 |
| `advance arrival` | Mars, day 51.06, 3,102 cr, 1 machinery kept aboard |

The script before c817466 (beta 23; 922346c, 54 steps) used `#flight.depart` and the Cabin
`#cabin.confirm` panel, and showed the two gold Cabin buttons giving different flights
(+432 cr Express with the passenger, -261 cr Standard without). To rerun it there, take it
from `git log -p -- QA/VoyagePlaytest/baseline.play` (the version before 81405d3).

## Known limitations

- `dashboard` is the dashboard's SwiftUI view in a plain window: the popover's arrow, chrome and
  transient behaviour, the status item, `GameCompanion`'s clock hand-off (`startClock` on show,
  `enterBackground` on close and on sleep, `wake` on wake) and its routing (preferring a window
  that already reviews orders, `NSApp.activate`, `openWindow` when none is open) are not
  exercised. The Orders request goes to the current driver window's own Orders key. The dashboard
  is built per step, so it never stays open while other steps run. Its Hold and Fuel meters
  ignore their children and have no role, so they are in the PNG but not in `.controls.txt`. If
  `MenuBarDashboard(currentStore:updates:reviewUpdate:showGame:)` or
  `MacUpdates(currentStore:version:defaults:)` changes, the harness stops compiling.
- `wake` is not a Mac sleep: no `NSWorkspace` sleep or wake notification is posted and
  `GameCompanion.suspend`/`wake` do not run. It is the relaunch-after-time-away path with the
  first store kept, as described above.

- SpriteKit/Metal views (dock scenery, orbit map, flight deck) render black in `cacheDisplay`
  snapshots. Their accessibility element (`Group "SKView"`) is still listed.
- The tree depends on SwiftUI's private-but-stable behaviour of answering NSAccessibility
  selectors once `AXEnhancedUserInterface` is set; a future SDK could change that. If a
  snapshot lists no controls, that is the first thing to check.
- The app stays inactive, so the harness window reports itself key to AppKit in-process
  (`PlaytestWindow.isKeyWindow`); otherwise synthesized clicks are swallowed as activation
  clicks. System keyboard focus is unaffected. Hover and drag are not supported: off screen,
  neither synthesized mouse-moved events nor enter/exit events sent to the window's own
  tracking areas made the game's keys draw their hover light, so there is no `hover` step. `type` is
  basic (no IME, no key repeat).
- Sheets, alerts and confirmation dialogs (for example "Accept sponsored delivery?",
  "Cancel pending orders?") are walked and snapshotted from the attached sheet window, and
  keys go to it, but `tap`/`click` only reach the main window. Use `press` inside sheets.
  `scroll` hit-tests sheets too ([Scrolling](#scrolling-the-frontmost-panel)).
- `menu` needs an AppKit pop-up button behind the control, as SwiftUI `Menu` with
  `.menuStyle(.borderlessButton)` has. SwiftUI pickers shown as pop-ups (role `PopUpButton`, for
  example `#plan.stop.N.wait`) and button-style menus (`.menuStyle(.button)`, role `MenuButton`,
  for example `#dock.cargo` in the expanded dock) are drawn without one and build their menu
  only when shown, so `menu` cannot choose from them ("has no AppKit menu control at its
  centre"). `press`, `tap` and `click` refuse them by role, because they open a blocking menu
  (for pickers, a moment after the press returns). Submenus are listed but cannot be chosen. Menu items are never highlighted,
  so `menu(_:willHighlightItem:)` hover effects are not exercised.
- Two windows at most. Window 2 starts at 1140x780 and is not a window the game opened itself
  (no `openWindow`, no scene restoration). Window focus is simulated in-process, as above.
- Library mode leaves out `GameCompanion`, so its status item, popover and "Captains…"
  command are not exercised (`dashboard` shows the dashboard view itself, in every mode). Its uptime is frozen: a real library advances game time with real
  time. Its careers have random seeds, so they cannot be exported as fixtures.
- `press` treats a control that disappears within 1 s of a false press as pressed: no visible
  element with its role, identifier and label is left in the window or its sheet. A control
  that is rebuilt with a different label at that moment counts as gone too. A segment that
  reads 1 after a false press counts as selected. Follow such presses with a check.
- `tap` and `click … in QUERY` refuse elements in a sheet (their click would reach the main window under the sheet).
- `viewport` is limited to 5120x2880 points: at the 2x backing scale a snapshot is then
  10240x5760 pixels. The window's backing scale follows the display AppKit associates with the
  off-screen frame; the log states it. The SpriteKit/Metal limitation above applies at every size.
- `variant` covers SwiftUI's environment only. The underscored keys are SwiftUI API that
  previews rely on; a future SDK could rename them, and the harness would then not compile.
  Views that read `NSWorkspace` accessibility settings directly are not affected.
- A toggle is recognised by role `CheckBox` and a 0/1 value. A custom control that flips but
  reports another role still gets the old press-then-click behaviour; use `axpress` for it.
  Destructive keys are recognised only by the "can’t be undone" label or `hasDestructiveAction`.
- `scroll` moves the `NSScrollView` under the point directly and fails when there is none, so
  wheel-specific handlers and momentum are not exercised. Horizontal scrolling is not
  supported. Hit-testing sees AppKit views only: SwiftUI content that covers a scroll view
  without being a view of its own can still lose to the covered scroll view, through the
  hit chain or the by-area fallback. The accessibility cross-check above catches this when
  an enabled element of the covering panel is at the point; on a blank spot, where covered
  content stays enabled, or where the covering panel is one element larger than the covered
  scroll view (it is then left out as a container), it cannot tell. Plain `scroll` only warns.
  `at`/`in` are lower case, X and Y are separated by spaces, and a QUERY cannot end in
  " frontmost". Plain `click X Y` inside a sheet's frame still clicks the main window. A point outside every
  sheet goes to the window even while a sheet is up, as a real scroll wheel would.
- Navigation state (selected tab, drafts) lives in SwiftUI `@State` and is not in
  `state.json`; it shows in the controls list (`selected`) and screenshots.
- `xcodebuild test` launches the whole test host app. Its own game window (an empty license
  office in the isolated container) can flash before the harness orders it out, and the app's
  menu bar item stays while the run lasts. The launch itself may take focus for a moment, as
  with any native test run.
- An Objective-C exception inside the app can wedge the test host's main thread; the watchdog
  above still ends it at the deadline.
- `reload` compares the whole `GameState`. A revision that rewrites state on load
  (migrations, normalisation) will fail `reload`; that is a finding, but check the logged
  before/after summary. `reopen` only requires that two loads of the caught-up save agree.
- Fixtures carry the save and the voyage draft record only. Guide settings, window layout and
  other `UserDefaults` are not exported, so a fixture run starts with defaults for those.
- The fixture's `source` is the short git sha of `--repo`, `unknown` for an archive without
  `.git`, plus `+changes` for uncommitted edits.
- `run.sh` patches `project.pbxproj` in the copy by anchoring on the
  `SpaceTraderTests.swift` entries; if those move, it stops with "pbxproj anchor not unique".
- A revision with a `VoyageDraftArchive` type but no `drafts: VoyageDraftArchive?` parameter
  on `GameStore`, or the reverse, stops the run ("does not recognise"), so drafts are never
  silently skipped.
- Once, a clean build of f63d55d failed in `actool` (asset catalog) with no message, and the
  same build passed on the next run. A build failure reads "no harness output: the build
  failed"; check `xcodebuild.log` and run again.
- Evidence returns as Swift Testing attachments in `$WORK/last.xcresult`, exported with
  `xcresulttool export attachments`. Names are checked before anything is written to `--out`.
  `run.sh` never reads the app container, so macOS has no reason to ask about access to
  another app's data. A host that stops early (watchdog, crash) attaches nothing. Its streamed
  lines are kept as `log-streamed.txt`, and `ERROR.txt` says which case it was. Snapshot names
  keep ASCII letters, digits, `-` and `_` only.

Clean up an instance when you no longer need its warm build (both folders hold only harness
data; check that no run of that instance is active first, and remove only the names you used).
Deleting a container may make macOS ask whether Terminal may change another app's data:

```sh
rm -rf "$(getconf DARWIN_USER_TEMP_DIR)OrbitVoyagePlaytest" ~/Library/Containers/dev.orb.vq.An-Orbit-of-My-Own
# and for an instance NAME:
rm -rf "$(getconf DARWIN_USER_TEMP_DIR)OrbitVoyagePlaytest-NAME" ~/Library/Containers/dev.orb.vq.NAME.An-Orbit-of-My-Own
```
