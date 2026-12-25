# Developer replay

Record a disposable career and the commands a captain sent. Replay it with another build of the simulation and find the first step whose outcome differs. This tooling is for developers only. It lives in its own package, [`Packages/OrbitReplay`](Packages/OrbitReplay). The Mac app does not link it, and it adds no work at runtime. It never opens, reads or writes a player's saves.

## Quick start

```sh
# Compare every bundled scenario: recorded by the beta 23 engine (9fc3595),
# replayed by this working tree.
script/replay-compare.sh

# Compare against another commit or branch.
script/replay-compare.sh --candidate engine24/some-branch

# Explain each difference value by value.
script/replay-compare.sh --scenario opening-voyage --states
```

The script prints one report per trace and then a summary. It exits with 0 when every trace is identical, 1 when any trace diverges, 2 on a usage or build error and 3 when an engine cannot replay a trace. Builds, traces and reports go to `$TMPDIR/orbit-replay-compare`, or to the directory given with `--work`. The default is `--jobs 4`.

**Reading a beta 23 to beta 24 comparison.** Expect exit 1 on the complete suite. The three traces without trading orders should still match. In `scheduled-route` and `limit-buy`, look for a new `savedOrders.account` at approval and new payment, flight or reason fields on later entries and notices. These additions change the order and whole-state digests. Use `--states` to check that the wallet, cargo, journeys, receipts, time and every other simulation result still agree. Investigate any other change. For an exact repeatability check on a clean beta 24 checkout, run `script/replay-compare.sh --baseline HEAD --candidate HEAD`.

### Checking a beta 24 career in beta 25

Run `script/replay-compare.sh --baseline 1928c94 --states` to compare the bundled scenarios with the published beta 24 engine. These five scenarios leave standing orders untouched. All five should still agree. For a standing line, also record a [custom run](#hand-written-steps) in beta 24 and replay the same trace in the new build. Include a checkpoint taken in flight and one taken while waiting for a load.

Inspect `savedOrders.standing.activity` separately. A new approval records the breakdown from flight one. An older line starts recording at the next event. A restored summary may count landings that predate its first classified flight. The extra record changes the order and whole-state digests. A single-passenger departure also reads “1 passenger” in the log and notices. Compare the original terms, flight records and the other sections of the state at **every** step. The stop, ship, dates, cargo, fares, fuel, markets and cash should agree exactly.

### Against the beta 23 engine

The default baseline is `9fc3595dcc4c9a9debecadaa5df54223d76de2c8`. That is the Beta 24 roadmap commit, made before any beta 24 engine change. The script copies `Packages/SpaceTraderKit` at that commit out of git with `git archive`. It touches no branch, worktree or checkout. A ref that has its own `Packages/OrbitReplay` is built with that replay package, which keeps the replay sources in step with that engine's commands. A ref without one, such as 9fc3595, is built with the replay package from the commit that added it. That commit's engine is the beta 23 engine, so the baseline keeps compiling after later commits update the command mirror for beta 24. Before that commit exists, this checkout's replay package is used through `ORBIT_REPLAY_ENGINE`. Choose another source with `--replay-source <ref>`. The script warns when the replay sources it builds for a ref come from a different engine than that ref's, and when the baseline and candidate build different replay-tool sources, since a difference could then come from the tool rather than the engine.

- `--baseline <ref>` and `--candidate <ref>` choose the engines by git ref. Without `--candidate`, the candidate is this working tree, including uncommitted changes.
- `--baseline-engine <dir>` and `--candidate-engine <dir>` use an existing `SpaceTraderKit` directory instead, for example a locally patched copy.
- `--trace <file>`, which can be repeated, compares existing traces instead of recording the scenarios.

For each trace, the baseline engine records the scenario. A fresh baseline process replays the trace, which checks that the recording reproduces. A candidate process then replays it, and the candidate's tool compares the two run reports. If the baseline does not reproduce its own recording, the script warns: that engine is not deterministic for the trace. Every run of the script therefore checks determinism across processes.

## The `orbit-replay` tool

```sh
swift build --package-path Packages/OrbitReplay --scratch-path /tmp/orbit-replay --jobs 4
BIN=$(swift build --package-path Packages/OrbitReplay --scratch-path /tmp/orbit-replay --show-bin-path)/orbit-replay

$BIN scenarios                                    # list the bundled scenarios
$BIN record opening-voyage -o trace.json --label beta23
$BIN record --steps steps.json -o trace.json      # a hand-written career, see below
$BIN replay trace.json -o run.json --label candidate [--states] [--strict-content]
$BIN compare trace.json run.json                  # trace = its recording; or two run reports
$BIN inspect trace.json
```

`replay` replays the trace, prints one line per step and compares the result with the trace's own recording. `compare` accepts a trace or a run report on each side. Pass `--trace` to show the inputs when both sides are run reports. The trace must be the one both runs replayed, and it may be unrecorded. `--label` defaults to `$ORBIT_REPLAY_LABEL`. The exit codes match the script's.

To build the tool against another engine by hand, set `ORBIT_REPLAY_ENGINE` to the path of a `SpaceTraderKit` package. Use a separate `--scratch-path` for each engine.

Run the tests with:

```sh
swift test --package-path Packages/OrbitReplay --scratch-path /tmp/orbit-replay --jobs 4
```

### Bundled scenarios

Each scenario starts a new career from `GameContent.newCareer` with world seed 31, signs the same license and plays it:

| Scenario | Covers |
| --- | --- |
| `opening-voyage` | Selling the spare machinery, a refused purchase, loading and flying the first job, refueling, and a spot return in the foreground |
| `away-voyage` | Launching the first job, then a reload two real days later that lands the flight offline, an immediate relaunch and a docked day |
| `pause-and-long-sleep` | A pause held through a three-day absence, resuming, and a 400-day absence capped at 365 days |
| `scheduled-route` | Renaming and servicing from a live quote, approving the first job as orders, a sale refused while orders hold the ship, and the route flying overnight, including the review pause |
| `limit-buy` | A limit buy below the ask that runs to its expiry, and a cancellation that is refused |

Two scenarios exercise the same flight. The foreground landing in `opening-voyage` and the offline landing in `away-voyage` reach the same state digest, and the tests check this.

### Recording from Swift

`ReplayRecorder` wraps real commands:

```swift
import OrbitReplay

let recorder = try ReplayRecorder(title: "Ceres water run", scenario: "newCareer") { $0.worldSeed = 31 }
try recorder.send(.signLicense(license))
try recorder.send(.buy(commodity: water, quantity: 4, station: ceres, ship: ship), note: "Fill up")
try recorder.reload(away: 8 * 3_600)       // save, quit, return after eight real hours
try recorder.trace(label: "beta 23").encoded().write(to: url)
```

Each command goes through `CoreLoopCommandHandler` exactly once. A rejected command is recorded with its rejection. A new career opens as `GameStore` opens one: the pinned scenario state with the bundled catalog of the build that replays it. To start from a saved career instead of a new one, pass a `ReplayStart` with `launch: .restore` and a disposable `SaveEnvelope`. The replay opens it through `OfflineReconciler`, as the app does at launch.

### Hand-written steps

```json
{
  "format": "orbit-replay-steps", "version": 1,
  "title": "Paused overnight", "scenario": "newCareer", "worldSeed": 31,
  "steps": [
    {"command": {"signLicense": {"license": {"name": "Rey Okafor", "callsign": "REPLAY-1", "portrait": "f3",
                                              "home": "station.ceres-mining-one", "origin": "dockworker"}}}},
    {"command": {"buy": {"commodity": "commodity.water", "quantity": 2,
                         "station": "station.ceres-mining-one", "ship": "ship.player.1"}}, "note": "two water"},
    {"command": {"setPaused": {"paused": true}}},
    {"reload": {"awaySeconds": 86400}},
    {"command": {"setPaused": {"paused": false}}},
    {"reload": {"awaySeconds": 7200, "maxOfflineGameSeconds": 3600}}
  ]
}
```

`scenario` is `newCareer` or `coreLoop`. `worldSeed` and `wallClock` are optional. The default wall clock is 2026-12-23 00:00 UTC. The file and every step are read exactly. A field this build does not read, such as a misspelled option, is refused rather than ignored.

### One lap with the Pipit

Save the following as `pipit.json` and pass it to `record --steps pipit.json`. Use `replay --states` on the resulting trace to inspect the order summary after each return.

```json
{
  "format": "orbit-replay-steps", "version": 1,
  "title": "One lap with the Pipit", "scenario": "newCareer", "worldSeed": 31,
  "steps": [
    {"command": {"signLicense": {"license": {"name": "Rey Okafor", "callsign": "REPLAY-1",
      "portrait": "f3", "home": "station.ceres-mining-one", "origin": "ownName"}}}},
    {"command": {"sell": {"commodity": "commodity.machinery", "quantity": 1,
      "station": "station.ceres-mining-one", "ship": "ship.player.1"}}},
    {"command": {"sell": {"commodity": "commodity.water", "quantity": 2,
      "station": "station.ceres-mining-one", "ship": "ship.player.1"}}},
    {"command": {"setPaused": {"paused": true}}},
    {"command": {"schedule": {"ship": "ship.player.1", "instruction": {"standing": {"_0": {
      "home": "station.ceres-mining-one",
      "circuitStops": ["station.vesta-quiet-works", "station.mars-arcadia-exchange"],
      "work": "mixed", "combinesLoads": true, "priority": "balanced",
      "pace": "overnight", "trips": 3, "maximumSpend": 1812, "cashReserve": 483,
      "fuelReserve": 2, "minimumNet": 50, "waitDays": 0, "service": false
    }}}}}},
    {"reload": {"awaySeconds": 1800}},
    {"command": {"setPaused": {"paused": false}}},
    {"reload": {"awaySeconds": 1800}},
    {"reload": {"awaySeconds": 7200}},
    {"reload": {"awaySeconds": 0}}
  ]
}
```

The first half hour passes on pause. The wallet still holds 2,415 cr. After resuming, the next half hour takes the Pipit to Vesta and partway to Mars. The following absence takes it back to Ceres. The last reload must leave the balance, receipts and completed orders unchanged.

The beta 25 reference run earned 2,515 cr in freight, 1,196 cr in fares and 1,472 cr in market sales. The two passengers rode with freight on separate flights. The return carried machinery. Check for three landings, 3,210 cr net and 6,514 cr in the wallet. The 4,099 cr increase in cash exceeds profit because the captain burned fuel already in the tank.

To try the same run without passengers riding with freight, remove `"combinesLoads": true,`. Leave a disabled optional permission out of hand-written steps. The replay reader checks that each key survives encoding and the engine omits disabled permissions. Keep fields like `"service": false` that are always written.

### Pay for an empty flight

Keep the same captain and clock steps from [One lap with the Pipit](#one-lap-with-the-pipit). Replace the object under `standing._0` with these terms.

```json
{
  "home": "station.ceres-mining-one",
  "circuitStops": ["station.vesta-quiet-works", "station.mars-arcadia-exchange"],
  "work": "freight", "priority": "balanced", "pace": "overnight",
  "trips": 6, "maximumSpend": 3000, "cashReserve": 100,
  "fuelReserve": 0, "minimumNet": 1, "waitDays": 10,
  "service": true, "repositionBudget": 286
}
```

After delivering water and silicon wafers, the Pipit has 4,603 cr and no qualifying job from Mars to Ceres. The empty return consumes 286 cr of fuel from the tank. At departure the allowance falls to zero and the wallet stays at 4,603 cr. Both log entries for flight three show zero cash movement. Its landing records a loss of 286 cr.

The moment the ship reaches Ceres it can leave again. If you see **4,176 cr** after that landing, open **Orders → Log**. Flight four has already spent 427 cr, including 190 cr for service. It earns 624 cr net after service. The pilot lands on Mars again on flight five, waits ten days and stops. There is no room for a paying flight after a sixth empty leg.

Expect **five landings**, including one empty flight, **2,992 cr net** and a **6,333 cr balance**. Run again with 285 cr of allowance, then with the `repositionBudget` field removed. Both runs should stop at Mars after two landings with 1,618 cr net and a 4,603 cr balance. Only the first should report that the allowance fell short.

## What a trace contains

A trace is canonical JSON with `"format": "orbit-replay-trace", "version": 1`.

- **`start`** holds the disposable `SaveEnvelope`, including every content pack pin it uses. It also names the bundled base scenario, sets `launch` to `newCareer` or `restore`, and stamps the digest of the base catalog. A trace never carries the base catalog itself: the replaying build supplies its own.
- **`steps`** lists the inputs. A `command` step holds one `GameCommand` with labeled fields. A `reload` step saves through `JSONSaveRepository`, loads the file back and runs `OfflineReconciler`. The wall clock is set to `awaySeconds` after the save. The optional `gameSecondsPerRealSecond` and `maxOfflineGameSeconds` default to the production values.
- **`recording`** is the recording engine's run report.

A run report (`"format": "orbit-replay-run"`) contains the following for each step:

- The result: `accepted` with the receipt, `rejected`, `unquotable`, `reloaded` with the game time advanced and whether it was capped, `reloadRejected` or `reloadFailed`. After `reloadRejected` or `reloadFailed`, the run ends. At launch, the app offers a new career rather than continuing one it could not reopen.
- Arrivals, new order-log entries and settlements from the `SimulationReport`.
- A state fingerprint: a SHA-256 digest of the whole `GameState`, one digest per top-level section (`player`, `markets`, `ledger`, `board`, `savedOrders`…) and a readable summary. The summary holds the clock, credits, location, every owned ship with its cargo lots, fuel and consignments, the active flight or passage, the orders, `ledger.cash` and completed jobs.

`--states` adds the full readable start state and the state after each step, so `compare` can list differences anywhere. Without it, `compare` lists the summary and the sections that differ.

## How the comparison works

Comparison is exact: two steps match only if every recorded value matches. That includes results, receipts, events, notices, settlements, every section digest and the whole-state digest. Nothing is rounded or skipped. The report names the first step whose outcome differs. It also gives the first step at which each part differs: `result`, `events`, `notices`, `settlements`, `summary` or `state`. A changed state layout differs from step 0, but it does not hide the step where a receipt first changed. A difference in the restored start is reported separately, with the parts and sections that differ. For the first differing step, the report shows the step's input and note and the parts that differ, such as `result`, `summary`, `state` and the section names. Each difference then lists up to 40 leaf differences with their paths, for example `summary["player.credits"]: 2444 → 2439`. It also counts the later steps that differ and shows the summary differences after the last step. A run that stops early diverges at the step where it stopped. A step that throws inside the engine, for example a state that cannot be encoded, stops the run at that step and keeps the earlier outcomes. Two runs that both stopped are never reported as identical: the report says INCOMPLETE. Text is compared byte for byte, so even a Unicode normalization change counts.

If the two base catalogs differ, the report says so, because a difference can come from content data as well as engine code. Pass `--strict-content` to `replay` to refuse such a replay instead.

Runs of different traces are never compared. Each run carries the digest of the trace's start and steps as they are written in the file.

## Determinism

- The engine runs with no wall clock. The wall clock is an explicit input: it starts at the start save's `savedAtUnixSeconds` and moves only on reload steps.
- `JSONEncoder` writes dictionaries with non-string keys, and sets, in hash order, which changes from process to process. The canonical encoder sorts set elements and dictionary pairs and keeps `JSONEncoder`'s shapes, so `JSONDecoder` reads a trace's start save back exactly. Writing a trace checks this. The readable form used for digests keys those dictionaries by id. Integers keep their exact text. Other numbers are read as `Double` and written in its shortest form, which reproduces every value the engine writes. In a hand-written file, `2.0000000000000001` therefore reads as `2`.
- Recording the same scenario twice gives byte-identical traces. This was checked with `cmp` on recordings made in separate processes. Every bundled trace replays identically in fresh processes, and the script checks the baseline this way each time.

## Safety and errors

A replay file is data only. It is decoded into typed values and never executed. Files over 64 MiB are refused. No credentials, network access or player saves are involved. Checkpoints go to a private temporary directory that is removed after the replay.

These problems are refused with a clear message:

- Invalid or truncated JSON, a wrong `format` or an unsupported `version`.
- A start save from another save schema.
- An unknown base scenario, reported as missing content.
- A start save the engine cannot restore.
- Negative reload times.
- A step or start that was edited after recording, detected by a digest mismatch.

With `replay`, a step this build cannot read ends the run at that step, and `compare` reports it as the divergence. That includes an unknown command and an unknown field. A field the replaying build adds with a default, which an older trace lacks, is not an error: the step reads as that build reads an older file. Write an optional field absent rather than `null`: a `null` the build does not write back is refused, since it may be a misspelled field. Other commands require every step to be readable and report its path, for example `steps[4]` or `steps[3].command.buy.limitPrice`.

## Limitations

- **Quote commands.** `.service`, `.install` and `.purchase` carry engine quotes that are not `Codable`. They are stored as the request that made the quote (ship, fit, hull or listing, trade-in) and quoted again on replay, as the app does before a press. The recorder refuses, and does not apply, a quote that no longer matches a live quote. A stale-quote rejection therefore cannot be recorded. If the candidate cannot quote at all, the step's result is `unquotable`.
- **Commands.** Every `GameCommand` case is supported. `ReplayCommand` mirrors the enum with an exhaustive switch, so adding or changing a command fails to compile until the mirror is updated. The mirror lives in the replay package, so the engine needs no changes and the tool builds against beta 23 as it is. The recorder checks each command: its stored form must decode to the identical `GameCommand` against the same state.
- **Saves across engine versions.** The start save must use the save schema of the engine that replays it. The engine has no save migration path to exercise. A trace from another schema is refused rather than converted.
- **Foreground time.** Foreground time passes only through explicit `advanceTime` commands. A real session also syncs the clock just before a press. A trace records the resulting `advanceTime` only if the recorder sent it.
- **Content.** A base catalog that changed between builds is replayed and reported, not refused, unless `--strict-content` is passed. That includes a changed bundled pack. A new-career start uses the replaying build's bundled packs, as a new career in that build would. A `restore` start resolves the pins that travel in its save, as the app does.
- **Unsigned careers.** The app saves a career only after the license is signed. A reload before signing fails to reopen the career, as an unsigned save would, and ends the run.
- **Negative zero.** Digests treat `-0.0` like `0.0`, as `==` does.
- **JSON parsing.** Files are parsed by Foundation's `JSONDecoder`. If an object repeats a key, or holds two keys that differ only in Unicode normalization, Foundation keeps one of them before the replay sees the file. The engine and the recorder never write such objects. Once parsed, keys and text are compared byte for byte.
- **Scope.** Replays cover the engine, persistence and offline catch-up. They do not cover the app's `GameStore` and timeline, sounds, the menu bar or MCP. Performance measurement is separate.
