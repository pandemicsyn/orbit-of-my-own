# Voyage playtest harness (opt-in, native Mac)

A small QA tool for the [Plan one voyage](../../ROADMAP.md#next-up--plan-one-voyage) work. It drives the
real game UI (`ContentView` in an `NSHostingView`) from a plaintext action list, and records
screenshots, visible controls and voyage state at each `snap`.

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
```

`--repo` defaults to the checkout containing the harness folder. `--out` must be new or empty
and outside `--repo` (default `${TMPDIR}OrbitVoyagePlaytest/out/<run id>`). `run.sh` prints
the `[playtest]` log and the evidence folder. It exits 0 only when the suite ran and every
step passed. The first build takes about a minute; later runs reuse
`${TMPDIR}OrbitVoyagePlaytest/DerivedData` and take 30–60 s. One run at a time (a lock in
`${TMPDIR}OrbitVoyagePlaytest/lock`). `PLAYTEST_TIMEOUT` (seconds, default 900) kills a hung
build or test host.

The underlying command (run by `run.sh` from `${TMPDIR}OrbitVoyagePlaytest/src`):

```sh
TEST_RUNNER_ORBIT_PLAYTEST_SCRIPT="$(base64 < script.play)" TEST_RUNNER_ORBIT_PLAYTEST_RUN=<id> \
xcodebuild -project SpaceTrader.xcodeproj -scheme SpaceTrader -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "${TMPDIR%/}/OrbitVoyagePlaytest/DerivedData" \
  -resultBundlePath "${TMPDIR%/}/OrbitVoyagePlaytest/last.xcresult" \
  -parallel-testing-enabled NO -only-testing:SpaceTraderTests/VoyagePlaytest \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SILENT_PREVIEW' \
  'PRODUCT_BUNDLE_IDENTIFIER=dev.orb.vq.$(PRODUCT_NAME:rfc1034identifier)' \
  ORBIT_RELEASE_VERSION= test
```

## Opt-in and isolation

- The suite compiles only with `SILENT_PREVIEW`, runs only when `ORBIT_PLAYTEST_SCRIPT` is set,
  and refuses to run unless the bundle id starts with `dev.orb.` (it never uses the player's
  `com.pandemicsyn.SpaceTrader` container).
- `SILENT_PREVIEW` replaces the audio output with a silent one. No sound device is opened.
  `ORBIT_RELEASE_VERSION=` keeps the Sparkle updater off even if that variable is exported.
- Each run creates a fresh `GameStore`: `GameContent.newCareer`, world seed 31, the registry's
  default license draft with the **ownName** origin (a Pipit at Ceres, day 12, 2,000 cr), a fixed
  wall clock and `gameSecondsPerRealSecond: 0` so the game clock never runs on its own. Its
  save file and hint defaults live in temporary locations removed at the end. It does not
  touch `CaptainLibrary` or any real captain.
- The window is ordered behind other windows and the app does not activate. Clicks, keys and
  scrolls are AppKit events sent to that window in-process; presses use the in-process
  accessibility tree (enabled by setting `AXEnhancedUserInterface` on the test host's own
  `NSApp`). No Accessibility, Screen Recording or Automation permission is needed.
- Screenshots come from `cacheDisplay`, not screen capture.

Evidence lands in `--out`: `log.txt`, `NN-name.png` (at the display's backing scale, 2x on
Retina), `NN-name.sheet.png` when a sheet or alert is up, `NN-name.controls.txt`,
`NN-name.state.json`, `script.play`, `xcodebuild.log`. A failing step stops the run and adds a `failure-stepN` snapshot.

## Script vocabulary

One action per line. Blank lines and lines starting with `#` are ignored.

| Action | Meaning |
| --- | --- |
| `press QUERY` | Accessibility press on the first matching control (falls back to a click at its centre); fails on a disabled or covered match |
| `tap QUERY` | Synthesized mouse click at the centre of the match; fails on a disabled or covered match |
| `click X Y [in QUERY]` | Click at fractions (0–1) or points (>1) of the window, or of a matched element |
| `waitfor QUERY` | Wait until a match is visible (`timeout`, default 10 s) |
| `expect QUERY` / `absent QUERY` | Record a failure (and continue) if the match is missing / present |
| `scroll DY [at X Y \| in QUERY]` | Scroll the innermost vertically scrollable view under the point; positive DY reveals lower content; fails if it cannot move |
| `increment [N] QUERY` / `decrement [N] QUERY` | Accessibility increment/decrement (steppers, sliders) |
| `key SPEC` | e.g. `key cmd+2`, `key cmd+shift+c`, `key escape`, `key return`, `key tab`, arrows, `space`, `delete`. Shortcuts handled by views only; app menu items (⌥⌘K Captains…) are not reachable |
| `escape` | Same as `key escape` (closes panels via their cancel shortcut) |
| `back` | Press the visible `Back to …` key, or a `Close …` key |
| `type TEXT` | Type characters into the focused field |
| `snap NAME` | Screenshot + visible controls (role, id, label, value, frame, enabled, selected, range) + state |
| `controls [FILTER]` | Write the visible control list to the log |
| `state` | Write a one-line state summary to the log |
| `size WxH` | Resize the window content, e.g. `size 1140x780`, `size 1600x1000` |
| `wait S`, `settle S`, `timeout S` | Sleep; pause after each action (0.4 s); `waitfor` limit |
| `guide off` / `guide on` | Turn the first-voyage port guide off or on |
| `advance DAYS` / `advance arrival` | **Not a UI action.** Advances game time through `GameStore`, by whole days or exactly to the booked arrival (stands in for waiting out a flight) |

`QUERY` forms: `#identifier`, `#identifier-prefix*`, `label=Exact`, `label^=Prefix`,
`role=Button text`, or plain text (identifier, then exact label, then case-insensitive
"contains" over label and value). Add ` @N` for the Nth match in reading order. Enabled
matches win over disabled ones. Screens underneath an overlay stay in the tree as disabled
elements, so `waitfor`/`expect` can still match covered text; `press` and `tap` prefer
buttons and refuse disabled matches. "Visible" means inside the window: rows scrolled out
of an inner list but still inside the window frame are listed too. Use `controls` or a snapshot's `.controls.txt` to find ids,
for example `#dock.jobs`, `#dock.cabin`, `#dock.plan`, `#orders.open`, `#job.load`,
`#job.plan`, `#flight.depart`, `#cabin.review`, `#cabin.confirm`, `#cabin.party.N`.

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
- `scroll` moves the `NSScrollView` under the point directly (falling back to a wheel event
  only when there is none), so wheel-specific handlers and momentum are not exercised.
- Navigation state (selected tab, drafts) lives in SwiftUI `@State` and is not in
  `state.json`; it shows in the controls list (`selected`) and screenshots.
- `xcodebuild test` launches the whole test host app: its own game window (an empty license office in the
  isolated container), which the harness sends to the back, and its menu bar item appear briefly.
  The launch itself may take focus for a moment, as with any native test run.
- An Objective-C exception inside the app can wedge the test host; the `PLAYTEST_TIMEOUT`
  watchdog then kills it (or run `pkill -f OrbitVoyagePlaytest/DerivedData`).
- `run.sh` patches `project.pbxproj` in the copy by anchoring on the
  `SpaceTraderTests.swift` entries; if those move, it stops with "pbxproj anchor not unique".

Clean up everything with:

```sh
rm -rf "${TMPDIR%/}/OrbitVoyagePlaytest" ~/Library/Containers/dev.orb.vq.An-Orbit-of-My-Own
```
