# Voyage playtest harness (opt-in, native Mac)

A small QA tool for the [Plan one voyage](../../ROADMAP.md#next-up--plan-one-voyage) work. It drives the
real game UI (`ContentView` in an `NSHostingView`) from a plaintext action list, and records
screenshots, visible controls and voyage state at each `snap`. It can also save and reload the
career through the game's own save path, export that save as a small synthetic fixture, and
start a later run, on another revision, from such a fixture.

Nothing here is in a build target. `run.sh` copies a source tree to a temporary folder, adds
`VoyagePlaytest.swift` to the `SpaceTraderTests` target **in that copy only**, and runs just
that suite with `xcodebuild test`. The source tree you point it at is never modified.

## Run

Apple silicon Mac, Xcode 26 or newer.

```sh
# Get the harness into a scratch folder (any location outside the build you test):
git -C ~/src/orbit-of-my-own fetch origin voyage/qa-922346c
git -C ~/src/orbit-of-my-own archive FETCH_HEAD QA/VoyagePlaytest | tar -x -C ~/scratch

# Baseline: the harness's own commit (922346c + this folder), extracted the same way:
mkdir -p ~/scratch/base && git -C ~/src/orbit-of-my-own archive FETCH_HEAD | tar -x -C ~/scratch/base
~/scratch/QA/VoyagePlaytest/run.sh --repo ~/scratch/base --out ~/scratch/pt/base \
  ~/scratch/QA/VoyagePlaytest/baseline.play

# A changed build (uncommitted changes included) with your own action list:
~/scratch/QA/VoyagePlaytest/run.sh --repo ~/src/orbit-of-my-own --out ~/scratch/pt/fix1 \
  ~/scratch/my-journey.play

# Reload, fixture export and offline reopen (reload.play), then carry the in-flight
# fixture into another revision, here the shared-plan branch f63d55d:
~/scratch/QA/VoyagePlaytest/run.sh --repo ~/scratch/base --out ~/scratch/pt/reload \
  ~/scratch/QA/VoyagePlaytest/reload.play
mkdir -p ~/scratch/f63 && git -C ~/src/orbit-of-my-own archive f63d55d1b1258993633f6c0b26b4e478fd6b175c | tar -x -C ~/scratch/f63
printf 'state\nreload\nreopen 1\nsnap landed\n' > ~/scratch/landed.play
~/scratch/QA/VoyagePlaytest/run.sh --repo ~/scratch/f63 --fixture ~/scratch/pt/reload/fixture-in-flight \
  --out ~/scratch/pt/f63-landed ~/scratch/landed.play

# Menus (menu.play) on the itinerary branch c817466:
mkdir -p ~/scratch/c81 && git -C ~/src/orbit-of-my-own fetch origin voyage/itinerary-922346c
git -C ~/src/orbit-of-my-own archive c8174669e82ea3bf371a899e22cc8dccfcddad60 | tar -x -C ~/scratch/c81
~/scratch/QA/VoyagePlaytest/run.sh --repo ~/scratch/c81 --out ~/scratch/pt/menu \
  ~/scratch/QA/VoyagePlaytest/menu.play

# Exact 4K Cabin decision (viewport4k.play) and console switches/steppers (controls.play) on
# beta 24 (1a5f53f), in a work folder and app container of their own, with 3 build jobs:
mkdir -p ~/scratch/b24 && git -C ~/src/orbit-of-my-own archive 1a5f53f209d8b2ee87af7873940a5ba1522d389a | tar -x -C ~/scratch/b24
PLAYTEST_INSTANCE=b24 PLAYTEST_JOBS=3 ~/scratch/QA/VoyagePlaytest/run.sh --repo ~/scratch/b24 \
  --out ~/scratch/pt/4k ~/scratch/QA/VoyagePlaytest/viewport4k.play
PLAYTEST_INSTANCE=b24 PLAYTEST_JOBS=3 ~/scratch/QA/VoyagePlaytest/run.sh --repo ~/scratch/b24 \
  --out ~/scratch/pt/controls ~/scratch/QA/VoyagePlaytest/controls.play
```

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

`ORBIT_QA_VOYAGE_DRAFTS` is added when the copied `SpaceTrader/App/GameStore.swift` takes
`drafts: VoyageDraftArchive?` (the shared voyage plan, f63d55d and later). With it, the harness
gives the store a `VoyageDraftArchive` like `CaptainLibrary` does, checks drafts across
`reload`, and exports and imports the draft record. Without it, as on 922346c, that code is
not compiled. The condition comes from the source being built, never from the harness side.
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
- Each run signs a fresh career through the game's `.signLicense` command and the same
  `CaptainFiles` save as `CaptainLibrary` (or imports a fixture, below): `GameContent.newCareer`,
  world seed 31, the registry's default license draft (Mika Reyes, KESTREL) with the **ownName**
  origin (a Pipit at Ceres, day 12, 2,000 cr), a fixed wall clock (2027-01-15) and
  `gameSecondsPerRealSecond: 0` so the game clock never runs on its own. The `CaptainFiles`
  folder (in the isolated container's tmp) and a `dev.orb.vq.playtest.<run id>` defaults suite
  for guide hints and voyage drafts are removed at the end, or at the start of the next run
  if the host was stopped. The run checks that the folder holds exactly one captain file, its
  own. The harness never uses `CaptainLibrary` and never writes `UserDefaults.standard` keys;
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
- `fixture NAME` saves, then copies the save file **byte for byte** to `--out/fixture-NAME/`:
  `save.json`, `drafts.json` (the run's voyage draft record, when the build has one) and a
  `FIXTURE` manifest (marker, sha256 and byte counts, schema, seed, name, callsign, game day,
  step, build conditions and the source's short sha). Only the harness's own career can be
  exported: seed 31 and a license equal to the registry's default draft with the ownName origin
  (Mika Reyes, KESTREL). That license is the game's quick-start default, so a real player may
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
| `press QUERY` | Accessibility press on the first matching control (falls back to a click at its centre); fails on a disabled or covered match, and on a menu control (use `menu`). A toggle (role `CheckBox`, value 0/1) whose press reports false but whose value changes is not clicked again; one that is clicked must change, or the step fails. A destructive key is never clicked ([Switches](#switches-steppers-and-destructive-keys)) |
| `axpress QUERY [== VALUE]` | Exactly one accessibility press, never a click. Passes when the press reports success or the value changes; with `== VALUE`, only when the control then reads VALUE (within `timeout`). Refuses disabled or covered matches, menu controls and a control that already reads VALUE |
| `value QUERY [== VALUE]` | Log the match's accessibility value, or wait (`timeout`) until it reads exactly VALUE and fail otherwise. Switches read `0`/`1`, steppers their formatted value (`4 units`) |
| `tap QUERY` | Synthesized mouse click at the centre of the match; fails on a disabled or covered match, and on a menu control |
| `click X Y [in QUERY]` | Click at fractions (0–1) or points (>1) of the window, or of a matched element; fails on a menu control or pop-up picker |
| `menu QUERY` | List the items of a menu control (SwiftUI `Menu`): title, `#identifier`, `disabled`, `(submenu)`. [Menus](#menus) |
| `menu QUERY -> ITEM` | Choose the one item whose identifier is `#ITEM-ID` or whose title is exactly `ITEM`, running its own action; fails, listing the items, on none or several matches, and on a disabled item or submenu |
| `waitfor QUERY` | Wait until a match is visible (`timeout`, default 10 s) |
| `expect QUERY` / `absent QUERY` | Record a failure (and continue) if the match is missing / present |
| `scroll DY [at X Y \| in QUERY]` | Scroll the innermost vertically scrollable view under the point; positive DY reveals lower content; fails if it cannot move |
| `increment [N] QUERY [== VALUE]` / `decrement …` | N (1–200) accessibility increments/decrements (steppers, sliders), one action per step on the control as found again before each step; a step that reports false fails, and so does a disabled match. `== VALUE` then waits for the final value |
| `key SPEC` | e.g. `key cmd+2`, `key cmd+shift+c`, `key escape`, `key return`, `key tab`, arrows, `space`, `delete`. Shortcuts handled by views only; app menu items (⌥⌘K Captains…) are not reachable. Space, return and arrows (without ⌘ or ⌃) are refused while an AppKit menu control has keyboard focus; a focused SwiftUI picker without one is not detected |
| `escape` | Same as `key escape` (closes panels via their cancel shortcut) |
| `back` | Press the visible `Back to …` key, or a `Close …` key |
| `type TEXT` | Type characters into the focused field (text with a space is refused while an AppKit menu control has focus) |
| `snap NAME` | Screenshot + visible controls (role, id, label, value, frame, enabled, selected, range) + state |
| `controls [FILTER]` | Write the visible control list to the log |
| `state` | Write a one-line state summary to the log |
| `size WxH` | Resize the window content, e.g. `size 1140x780`, `size 1600x1000`. AppKit may fit the window to the Mac's display (logged when it does); ends a `viewport` |
| `viewport WxH` | Exact content size in whole points, 400–5120 by 400–2880, e.g. `viewport 2560x1440`, `viewport 3840x2160`; fails unless the content is exactly that size. [Viewports](#exact-viewports) |
| `variant contrast increased\|standard\|system`, `variant motion reduced\|full\|system` | Override Increase Contrast or Reduce Motion in the game's SwiftUI environment; `system` removes the override. No system setting changes |
| `probe console` / `probe counts FLIPS STEPS` / `probe game` | Show the game's ConsoleStepper and console switch on a harness panel, check how often their bindings changed, then show the game again |
| `wait S`, `settle S`, `timeout S` | Sleep; pause after each action (0.4 s); `waitfor` limit |
| `guide off` / `guide on` | Turn the first-voyage port guide off or on |
| `advance DAYS` / `advance arrival` | **Not a UI action.** Advances game time through `GameStore`, by whole days or exactly to the booked arrival (stands in for waiting out a flight) |
| `reload` | Save, retire the store, load a new one from the save file; must be unchanged (above) |
| `reopen HOURS` | `reload` after HOURS of wall time away (offline catch-up), 1–8760 |
| `fixture NAME` | Export the save (and drafts) to `--out/fixture-NAME` for `--fixture` (letters, digits, `-`) |

`QUERY` forms: `#identifier`, `#identifier-prefix*`, `label=Exact`, `label^=Prefix`,
`role=Button text`, or plain text (identifier, then exact label, then case-insensitive
"contains" over label and value). Add ` @N` for the Nth match in reading order. Enabled
matches win over disabled ones. Screens underneath an overlay stay in the tree as disabled
elements, so `waitfor`/`expect` can still match covered text; `press` and `tap` prefer
buttons and refuse disabled matches. "Visible" means inside the window: rows scrolled out
of an inner list but still inside the window frame are listed too. Use `controls` or a snapshot's `.controls.txt` to find ids,
for example `#dock.jobs`, `#dock.cabin`, `#dock.plan`, `#orders.open`, `#job.load`,
`#job.plan`, `#flight.depart`, `#cabin.review`, `#cabin.confirm`, `#cabin.party.N`.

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
would flip it back, and that is reported as a failure, never passed. Other controls keep the
old behaviour.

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
a few points of travel), so `menu.play` resizes first.

## Baseline evidence (922346c)

`baseline.play` passes on 922346c (54 steps, `** TEST SUCCEEDED **`, about 35 s with a warm build):

| Step | Observed |
| --- | --- |
| Start | Ceres, day 12, 2,000 cr, Pipit, fuel 70/82, hold 8/16 (2 water, 1 machinery) |
| Jobs → Jo Ibarra → `#job.load` "Buy 4 Water · 63 cr" | 1,937 cr, 6 water, hold 16/16; button becomes "Plan delivery to Mars" |
| `#job.plan` | Flight planner, Economy, "Sign & depart, +365 cr est. · 36 fuel left" |
| Cabin | Default party Rafi Haddad → Vesta, "+446 cr" |
| Cabin `#cabin.review` | Board & depart panel, Express, **+432 cr**, passenger included |
| Cabin `#dock.plan` | Generic planner to Vesta, Standard, **-261 cr est.**, no passenger fare — the two gold Cabin buttons give different flights (ROADMAP P0 item 1) |
| Orders → Escape | Orders opens over the dock (clock held), Escape closes it |
| `tap`, `key cmd+2`, `click … in #dock.cabin` | Synthesized click, shortcut and relative click switch tabs |
| 1600x1000 | Jobs layout at the wide size |
| Jobs → `#flight.depart` | Signed: Ceres → Mars, arrives day 51.06, job Relief engineer, 1 passenger, fuel 36 |
| `advance arrival` | Mars, day 51, Arrival: 1,040 cr job paid, proceeds 1,165, costs 573, trip net +592; 1 machinery kept aboard |

## Known limitations

- SpriteKit/Metal views (dock scenery, orbit map, flight deck) render black in `cacheDisplay`
  snapshots. Their accessibility element (`Group "SKView"`) is still listed.
- The tree depends on SwiftUI's private-but-stable behaviour of answering NSAccessibility
  selectors once `AXEnhancedUserInterface` is set; a future SDK could change that. If a
  snapshot lists no controls, that is the first thing to check.
- The app stays inactive, so the harness window reports itself key to AppKit in-process
  (`PlaytestWindow.isKeyWindow`); otherwise synthesized clicks are swallowed as activation
  clicks. System keyboard focus is unaffected. Hover and drag are not supported. `type` is
  basic (no IME, no key repeat).
- Sheets, alerts and confirmation dialogs (for example "Accept sponsored delivery?",
  "Cancel pending orders?") are walked and snapshotted from the attached sheet window, and
  keys go to it, but `tap`/`click` only reach the main window. Use `press` inside sheets.
  This path is not exercised by `baseline.play`.
- `menu` needs an AppKit pop-up button behind the control, as SwiftUI `Menu` with
  `.menuStyle(.borderlessButton)` has. SwiftUI pickers shown as pop-ups (role `PopUpButton`, for
  example `#plan.stop.N.wait`) and button-style menus (`.menuStyle(.button)`, role `MenuButton`,
  for example `#dock.cargo` in the expanded dock) are drawn without one and build their menu
  only when shown, so `menu` cannot choose from them ("has no AppKit menu control at its
  centre"). `press`, `tap` and `click` refuse them by role, because they open a blocking menu
  (for pickers, a moment after the press returns). Submenus are listed but cannot be chosen. Menu items are never highlighted,
  so `menu(_:willHighlightItem:)` hover effects are not exercised.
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
  wheel-specific handlers and momentum are not exercised.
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

Clean up everything (both folders hold only harness data) with:

```sh
rm -rf "$(getconf DARWIN_USER_TEMP_DIR)OrbitVoyagePlaytest" ~/Library/Containers/dev.orb.vq.An-Orbit-of-My-Own
# and for an instance NAME:
rm -rf "$(getconf DARWIN_USER_TEMP_DIR)OrbitVoyagePlaytest-NAME" ~/Library/Containers/dev.orb.vq.NAME.An-Orbit-of-My-Own
```
