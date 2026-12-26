# Building and verifying An Orbit of My Own

The app is a native Mac project with a local Swift package. Keep Xcode
Derived Data in a temporary local directory because the workspace is backed by
a File Provider.

The app, tests and release build target Apple silicon (arm64) on macOS 15 or later. Use **My Mac** in Xcode.

The Xcode project, scheme, app module and save directory keep the internal name
`SpaceTrader`. The product is `An Orbit of My Own.app`. Xcode 26 or newer compiles
the [Independent Wings icon](ArtSource/APP_ICON.md) for the Mac.

## Package tests

```sh
swift test --package-path Packages/SpaceTraderKit
```

For flight or drive tuning, sample all 72 directed routes at 309 dates. The baseline covers 66,744 quotes for the reference Cicada, including window searches, fuel order and continuous approaches. The hull suite adds empty and fully loaded flights across the base catalog and approved designs, with each builder mount empty and with each compatible part fitted. Regular tests use shorter samples.

```sh
SPACE_TRADER_ORBIT_SWEEP=1 swift test -c release --package-path Packages/SpaceTraderKit --filter 'TransferNetworkTests|HullNetworkTests'
```

## Campaign and order checks

Run [The Family Business survey](ORBIT_CAMPAIGNS.md#reproduce-the-checks) for matched careers, passenger demand, net per flight day and the first upgrade. To verify the actual agent connection, run `python3 script/check_orbit_mcp.py` on a Mac. The isolated host tests identical retries, a revised payment, review-only proposals and sealed commissions.

### Ongoing Game Master

Run `swift test --package-path Packages/SpaceTraderKit --filter 'GameMasterTests|WireCommissionTests'` and the external client above. The helper checks both denied and invited contributions. It uses separate disposable careers. It never attaches to a player's active game.

1. After a first delivery, open **System Wire → books → Surprises → Ongoing Game Master**. Choose Wire only, Industry, Light, five or more game years and two issues. Prepayment deducts six credits once. Verify it under Accounts, then stop for a full refund.
2. Start the agreement again. Leave the clock paused through a restore. Advance on a paid trip or approved orders. The commercial desk has an opening roughly once a decade. Review the journal after publication and compare the listed market with a control save.
3. On Mac, enable guest contributions and the appropriate session access. Submit the [sample](.agents/skills/orbit-game-master/references/reserve.json) twice with the same ID under an energy agreement. Verify one reservation. Disconnect and reload. Ending the agreement returns the unused balance while the accepted story keeps its slot. In a second copy, withdraw the sealed issue and verify the fee is returned once.
4. Compare one long advance with advances interrupted by saves. No new guest work may start after closing access. The editor in local and shared modes can continue operating without the external client.

## Replay and order checks

Use disposable careers. A trace contains the starting save, its content and the captain’s exact commands. Keep these files out of public bug reports. The [replay guide](REPLAY.md) also explains how to record a short reproduction.

```sh
swift test --package-path Packages/OrbitReplay --jobs 4
script/replay-compare.sh --baseline HEAD --candidate HEAD
script/replay-compare.sh --baseline v0.1.0-beta.23 --states
```

The same revision must reproduce all five traces. A beta 23 comparison reports two differences because newer orders carry an account and structured entries. Check the [expected fields](REPLAY.md#quick-start) at the first difference and through the final step. A change to the destination, receipt, wallet, cargo, time or permissions requires investigation.

For a focused check, run `swift test --package-path Packages/SpaceTraderKit --filter 'LoadDecisionTests|OrderLifecycleTests|OrderRecordsTests'`. The suites exercise the [choices a captain approved](CORE_LOOP_SPEC.md#choosing-and-executing-a-load), interrupted sales, restoration and the running totals. For a manual check, start a standing line that will reach its savings target at the first landing. Note the expected balance, leave the game, reopen it after the landing and check Orders. Confirm that the ship paused there, no return load was purchased and a second launch added no further receipt.

To compare the current choice with its return options, run the [two-leg report](LOOKAHEAD.md). Start with one candidate to verify the live choice, then allow up to four. Use the same origin, seed, priorities and number of stops in both runs. The first candidate should stay the same even when another earns more over both legs. This report cannot change a captain’s orders.

Run [planning and catch-up measurements](PERFORMANCE.md#reproduce-the-measurements) separately, on an idle Mac. Compare medians from the same hardware and build settings. The timing check repeats each decision to verify the result. Use the replay checks above to compare results across builds.

## Economy report

Run the read-only [economy scenarios](ECONOMY_PLAN.md) from the repository root. The short report checks starter trades, timed bonuses, return options, immediate resale, idle markets and twelve sequential legs. The network run adds 1,098 visits, including waits, mixed loads and a replay of selected plans. Add `--ships` to fly all six signed starts, exercise the dealer catalog, replay every freight contract and run the [single-captain career](SHIPS_AND_STARLINERS.md) from the initial wallet. Add `--events` to sample 384 [System Wire](WORLD_EVENTS.md) announcements, replay funded work 15 days after issue, measure breakthrough bids, and check 6,480 ship, market and event combinations. The independent dealer survey starts with 10,000 cr after buying. The career uses ordinary trade proceeds and paid tickets.

```sh
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --network --ships --events
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --recommendations
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --supply
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --standing
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --routes
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --progression
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --progression --track freight --worlds 3
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --progression --track gas --worlds 3
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --progression --track passenger --worlds 3
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --progression --track express --worlds 1 --first-seed 31
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --progression --track heavy --worlds 1 --first-seed 31
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --outer
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --collection
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --earnings
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --earnings --licensed
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --passengers
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --shipyards
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --builders
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --settlements
```

Use [`--recommendations`](ECONOMY_PLAN.md#comparing-the-next-loads) to test the first Ledger card across all six backgrounds. Keep the departing hold as it is and use only the sales the card names. A job and its public passenger travel together. If the party boards on a later shift, Orders handles the departure and the report checks the price paid for cargo when it leaves. The optional `--priority` takes `balanced`, `daily`, `perTrip` or `spot`. Add `--immediate` to exclude waits. If every load needs a future departure, the immediate run ends there. The report counts completed and stopped careers and identifies each stop and its reason. A missing ship, an empty desk, a refused command, a missed arrival or a missing receipt fails the report. Check the mode column for combinations such as `freight+cabin`. Compare forecast and realized net and count the trips that broke even or lost money. The survey takes the first card even in a shortage.

The [career report](SHIP_PROGRESSION.md) starts with an issued license and plays through real dealer visits. Add `--worlds 10` to `--progression` for all six backgrounds, seven strategies and seeds 1–10. To replay one world, use `--worlds 1 --first-seed 7`. To run one strategy, pass `--track` with `freight`, `gas`, `passenger`, `used`, `single`, `stock` or `courier`. The courier comparison stops at the Caravel. The gas career trades up through the Narwhal to the Leviathan. The passenger career keeps the Tern and Manta and buys a Leviathan outright. Expect a longer run for the full set.

Each row includes trips and game days since the previous purchase, lifetime paid trips and cash after trade-in. The last three columns measure cumulative hours since license signing. Compare travel at ×1, travel with a mix of speeds, and mixed travel with 15 seconds per stop for decisions. These are estimates based on the simulated legs. The report never reads captain saves or changes the game clock. A Wire bulletin between launch and arrival can change what a spot buyer pays.

Use `--routes` to repeat the beta 22 [route survey](ECONOMY_PLAN.md#competing-for-public-freight). Each of six backgrounds flies 12 open-routing legs from Ceres in worlds 1, 17, 31 and 104 under three standing-order priorities. Check the rules and spending limits at the top of the report. Each early stop names the port and reason. For a longer run add `--trips 40`. To test a fixed line add `--line ceres,vesta`. `--menu` shows the best load to each port at every stop. `Alt (est.)` counts other ports with a load scoring at least 80% as well as the chosen one, using a copy of the game at each landing. Cases the copy cannot compare appear as `n/a`.

On the reference build, `--routes` completes all 864 legs, with 8 of 72 runs staying on Ceres–Vesta (56 at `--demand off`), 3.82 ports per run and 1,133,359 cr net. `--routes --line ceres,vesta` nets 799,703 cr, against 969,888 at catalog rates. Over `--trips 40`, all 2,880 legs complete. With `--no-alternatives`, the world sets 2,6,11,19,44,79,140,211,298,650 and 41,99,113,237,351,819,1087,2026,17922,76329 leave 28 and 32 of 180 runs on Ceres–Vesta.

`--demand off` posts catalog freight rates for a before-and-after comparison, and `--demand routePercent=6,...` replaces named values. Use one comma between `field=value` pairs. Empty entries stop the report. Both apply only to surveys that sign a licensed career, except `--settlements`, whose visits start from a shipped warm-up career. The default report takes `--demand`, `--track` and `--worlds` only with `--ships`. Every option must be known, given once and read by the chosen survey, and its value is checked before any run. A malformed list, an unknown port, track, hull, field or out-of-range value, or an option the survey ignores stops the report.

Use `--outer` to compare full holds to Neptune and paired carrier services from Titan and Neptune. `--collection` plays through a single signed career, qualifies for all three endorsements, purchases every model, reloads an approved crossing and checks the other seventeen ships stayed parked. Both reports use throwaway careers.

The `--earnings` laboratory flies 100 consecutive legs on every hull, stock and fitted, in nine worlds. It uses the unlicensed starter catalog, so freight always pays catalog rates. Use `--earnings --hull hull.leviathan` to check one model. It reports net per trip and per game day, counts break-even and losing trips, and fails if any run cannot continue or ends without a profit.

Use `--earnings --licensed` to compare each stock and fitted hull at live and catalog rates. Both runs start with a licensed captain, a dealer and 20,000 cr. The default is 30 legs in worlds 1–5. Change the sample with `--legs` and `--worlds`. Compare median net per leg and per day, losses, stops with no eligible load and the number of public contracts priced by the market. An even sample uses the mean of the two middle results. On the reference build, all legs finished profitably. The Leviathan earned 17% more per day at live rates and the Pipit earned 18–22% less. The survey accepts `--demand` overrides for live rates. It rejects `--demand off` because it already includes a catalog comparison. The check fails if any catalog run signs market terms or every live run misses market-priced work.

The `--passengers` survey flies 24 dates per licensed direction with returns, compares both passenger hulls with stock cargo and courier ships, and runs 3,600 continuous passenger flights. Nine more careers start on the Pipit and buy both passenger hulls with earned credits. Test the [return and progression figures](SHIP_PROGRESSION.md#passenger-service) after fare or drive changes.

Exercise empty-wallet recovery at every port with all three utility configurations on every available hull at 122 dates. Test factory ships and worn ships at 36% with each builder option, including the empty mount. These cases check fuel, the promised landing, one payment and one entry in the ship’s operating totals. The command also runs the full orbital checks, scheduled passenger departures through day 3,650 and the ordinary tests.

```sh
SPACE_TRADER_ECONOMY_SWEEP=1 SPACE_TRADER_ORBIT_SWEEP=1 swift test -c release --package-path Packages/SpaceTraderKit
```

## Start a new captain on Mac

In beta.13 and later, use [**Captains → New Captain**](CAPTAIN_SAVES.md) from the gear in the game or the license office. On Mac, **⌥⌘K** opens Captains. Sign a license to save the new universe. Use **Switch** to go back. The trash can opens a [permanent deletion confirmation](CAPTAIN_SAVES.md#delete-a-captain) for that career.

### Only for the beta.12 download

Beta.12 loads one save. If you’re still playing that version, you can keep an old career by giving its file a different name while the game is closed. Skip this workaround if the gear already opens **Captains**.

1. Choose **Pause**, press **⌘S** and confirm the game shows **Saved**. Quit with **⌘Q**. Closing the window leaves Orbit running in the menu bar.
2. In Finder, press **⇧⌘G** and enter `~/Library/Containers/com.pandemicsyn.SpaceTrader/Data/Library/Application Support/SpaceTrader/`.
3. Rename `captain-v5.json` to a unique name such as `captain-v5-original.json`. Keep that file. If you cannot find the active save or a backup already uses that name, stop before replacing anything.
4. Reopen Orbit. Sign a new license to start a fresh universe. Use **? → Restart guide** to repeat the tutorial. Hints are stored separately.
5. To return, pause, save and quit again. Give the new save a different name before restoring the first file to `captain-v5.json`. The first universe stays paused until you resume it.

## Save recovery

The first signature creates `SpaceTrader/captain-v5.json` in Application Support. The game recognizes that name automatically. Additional captains use separate [local save files](CAPTAIN_SAVES.md#local-saves). Back up the whole `SpaceTrader` folder with the game closed to keep the selection and all careers together. An unsigned draft has no saved balance or running clock.

The optional `contentPacks` field pins each career’s [Wire library](ORBIT_CONTENT.md). An existing v5 save acquires the bundled definitions on its next successful checkpoint. Restore validates all pinned revisions before advancing offline time.

Optional `commissions` and `supplierHistory` records preserve [private bookings and lasting decisions](ORBIT_MCP.md). Keep the contents of saves out of public logs and bug reports. Switching captains, changing access or quitting ends the current Mac agent session and clears its pending proposals.

If the selected career cannot be restored, the license office shows a warning. Open **Captains** to choose a different one. Signing creates a separate save and leaves the rejected file untouched. The list ignores earlier schemas, beta.12 recovery copies and renamed backups. Use a disposable folder when checking recovery.

## Isolated native tests

A separate bundle identifier keeps the test host's save and automatic clock away from the player's sandbox. Keep it short so the test socket fits the macOS Unix socket path limit.

```sh
xcodebuild -project SpaceTrader.xcodeproj -scheme SpaceTrader \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "${TMPDIR%/}/SpaceTraderTestsMac" \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SILENT_PREVIEW' \
  'PRODUCT_BUNDLE_IDENTIFIER=dev.orb.qa.$(PRODUCT_NAME:rfc1034identifier)' test
```

## Native QA tools

Two opt-in tools live in [`QA/`](QA), outside every build target. Each works on a fresh temporary copy and never changes your checkout.

- The [voyage playtest harness](QA/VoyagePlaytest/README.md) drives the real game UI from a plaintext script. Its test host is silent, sandboxed, off-screen and inactive, with its own bundle ID and container. It returns screenshots, controls and state, and needs no permissions. Start with `baseline.play` on a fresh archive of main.
- The [active-window click check](QA/ActiveClick/README.md) is the only check that asks for activation. Run it by hand, in a throwaway copy, on an unlocked session.

### Check the numbers a captain signs

Use a disposable **Under My Own Name** career at Ceres with seed 31. Pause on day 12. Sell the machine and the two water in the starter hold. The Pipit should have 2,415 cr and no cargo. The following checks use the real Mac controls.

1. Open **Orders → Standing**. Note all six limits. Click into each number and press Return without typing. Tab between them and switch focus to the other column. The forecast and every value should stay put. Queue the line, save and reload while paused. Check the approved terms in the save against the original six numbers.
2. Repeat from that berth. Replace the spending cap with 952 cr, the cash reserve with 600 cr, the minimum net with 115 cr and the flight count with 7. Click out of a field, use a stepper, then undo that step. The readouts and the signed values should still agree. Check the price alert and limit buy fields the same way.
3. In a fresh draft increase the flight count to 13. Open a second window and buy one water. Back in the first window, keep the 13 and refuse approval while the hold is occupied. Sell the water in the second window. The first should reprice the departure against 2,413 cr without losing the draft.
4. Leave the captain paused with queued orders overnight. Resume once. Compare a single long absence, several short ones and foreground travel. At a refusal the fast clock ends, so spend the remaining wall time at the dock rate. Compare the ship, markets, passengers, cash, receipts, order journal and current game time.
5. In another fresh draft type `125.50` into the spending cap, `-12` into minimum net and `1O0` with a letter O into the cash reserve. Press Return after each. Check the warning and the actual saved terms. They should keep 1,812 cr, 50 cr and 483 cr respectively.
6. Choose **Accounts → Career → Cicada** and save for the ship. The target is 4,150 cr including working cash. On the same starting save, queue the default standing line with only the savings stop enabled. Resume and save after one game day, during the first flight. Reopen eight hours later. The ship should be paused at Ceres with 4,704 cr, two completed flights and 1,839 cr net. The captain should still own only the Pipit.

### Fly the same line three ways

Use a fresh copy of that paused Pipit at Ceres for each check. Set **3 flights**, **0 days to wait**, **All public work**, **Mix**, and **Overnight**. Keep the default cap and reserves, leave servicing off and add Vesta, then Mars, to a fixed route. Leave the other options off except where specified.

1. Run one lap. Deliver water to Vesta and silicon wafers to Mars, then bring machinery back to Ceres. The wallet should end at 5,318 cr with 2,014 cr net.
2. Allow freight and passengers to travel together. Vesta should show 1,130 cr in freight and 656 cr in fares. Watch the ship depart, reload partway through and let it finish. The [reference lap](REPLAY.md#one-lap-with-the-pipit) earns 3,210 cr net and finishes with 6,514 cr. Check that there are three landings, two with passengers, and 1,196 cr in fares.
3. Save the combined instructions as **Ice Patrol**, change the flight count and switch sharing off. Cancel a replacement and load the saved version. It should restore the three flights and sharing without spending a credit. Approve, resume and return six real hours later. Compare the journal, ship, cargo, markets and clock with the previous run.

Try the same combined route with six flights and the Cicada savings target. The Pipit should stop after two landings at Mars with 5,799 cr. The captain should still own only the Pipit. Separately, open the strategy in two windows. Replace it in one while a deletion prompt is open in the other. The old deletion must be refused and the revised terms must remain available for review.

### Check the empty-flight allowance

Use a fresh copy of the same paused Pipit. Choose **Freight** and **Overnight**. Allow 6 flights, 3,000 cr per departure, 100 cr cash in reserve, 0 fuel in reserve, a minimum net of 1 cr and 10 days to wait. Enable service. Leave lookahead off.

1. Add Mars, then Vesta. Switch on **Fly empty to reposition**. Set the allowance to 378 cr and check that the first flight is empty to Mars. The 378 cr comes from fuel in the tank. The estimate for the pair is +362 cr. Queue, reload and resume. Check that the allowance falls to zero at departure while the wallet holds at 2,415 cr. Reload during flight and verify the same charge appears just once.
2. Try 377 cr instead. The desk should explain the one-credit shortfall. With time to wait, the line waits at Ceres without spending. With no days to wait, starting should be disabled.
3. Reverse those stops to Vesta, then Mars. Compare [286 cr, 285 cr and no allowance](REPLAY.md#pay-for-an-empty-flight). Check the log at the third landing. It separates an empty flight from service and cargo for the next job even when the captain departs immediately.
4. Save a strategy with an allowance. Change only the amount and check the replacement review. Loading should restore that amount without approving a run. Type 12 into **Flights** and press Return. The allowance should survive. Settle on 1 or apply open routing and check that the desk explains why it switched the allowance off. Changing back should leave it off.

## Captain checks

Use a temporary saves directory for [captain library tests](SpaceTraderTests/CaptainLibraryTests.swift). Sign two captains with similar names and pause the first. Cancel a deletion, delete the active captain and relaunch. Check that the license office waits for a choice, the original is still paused and you can delete the last save without it returning at next launch.

The [merchant career tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/MerchantCareerTests.swift) exercise every portrait with every origin, benefits, private contracts, overnight arrival, ship exchange and the passenger ride back to a parked ship.

```sh
swift test --package-path Packages/SpaceTraderKit --filter MerchantCareerTests
```

1. Open an isolated build. Check all ten portraits and three origin choices. Pick Mars, then **Off Watch**. Confirm Earth is locked and the Petrel is visible. Return to **Under My Own Name** and check Mars and the Pipit. Try **Belt Rat** for the Cicada. Check the first dispatch against the posted job and repeat after Randomize.
2. Sign and open the portrait. Quit and reopen. Check the same name, callsign, portrait and balance, with the clock running and the license office closed. Open the log while the return notice is visible.
3. Deliver **Relief engineer** in the Pipit or **Arcadia coolant** in the Cicada, then finish **Belt Three spares** in time. Open the portrait, select Vale’s offer and check the buyer, tonnage, pay and both deadlines. Vale offers six, ten or twenty water when the ship can carry them.
4. The [captain art exporter](ArtSource/Captains/PROMPTS.md) uses the Swift toolchain. All exported images are checked into the asset catalog. Normal builds need no asset generation.

### Beta 26 · Careers and relationships

1. Open the license office at laptop size and on a large desktop. Switch among the three starts. Check callsign, homeworld and hull, the deadline and base pay against the freight board, all ten portrait choices and keyboard access to Sign. Cancel a new draft and return to the original captain.
2. End a standing line on the sixth paid flight. Open the log from each origin after a return. Check the portrait and pickup port, read the job, return without committing and verify that the wallet, cargo and clock are unchanged. No private offer should replace a public job.
3. Use separate copies to deliver one bid, choose its rival, decline both and miss the deadline. Save in flight and at the decision boundary. Verify a single payment and the right later letter after an absence. Let the ledger roll over. Check a strike from all three backgrounds, including a letter read after the event ended.
4. Earn a remote parts counter. Check the deal from a compatible hull and the expiry of local supply. Compare the cost of reusing a part from a locker with the cost of buying one. Check both quotes on an older license after earning the same rate. Trade and buy back the same hull. The serial returns and the collection grows only for a new model.
5. Compare a save made before the personal story trigger with one on or past it. Keep existing freight, terms and independent story packs intact. Confirm a Game Master can rehearse a conditional follow-up without learning an ending or changing the live career.

## Port control guide checks

Use the isolated, silent build above. The guide keeps a separate preference and history for each captain. The first captain keeps the original preference key. An existing signed captain without those preferences starts with hints off. Temporary captains have independent, in-memory progress.

1. Leave **Guided first voyage** on and sign an **Under My Own Name** license. Review the job at Ceres. The Pipit already carries two Water. Load the four missing units and check that the machinery still fits. Compare the sign-by time, arrival margin and fuel reserve for each burn. No money should move when opening the chart or changing a burn.
2. Preview the flight. Try **Back to live plan**, then **Back to Jobs**. Repeat using **Esc**. Check that the selection, cargo, buyer comparison and any unfinished refit survive a round trip through the chart. Review scheduled work without approving it.
3. Sign and depart, change speed and compare the receipt with the forecast. Check the bid for the spare machinery. Reading the receipt and choosing the next job should leave the machinery aboard. Repeat with another origin and a partial load.
4. Open a market ticket, try **Limit buy**, visit **Hangar → Refit**, and open the Wire. Dismiss a hint, revisit the control and confirm that it stays quiet. Test hover, blocked actions, the visible exit and Escape at each level. Try Reduce Motion, increased contrast, VoiceOver and a compact window. Verify that highlights never intercept input.
5. Use **?** or **⌘/** to replay and stop a lesson. Check **Hints**, **Narrator**, **Subtitles** and the separate narrator fader in **Sound mix**. In a silent test build, check captions and playback IDs. Direct radio calls have priority. Close the panel or change captains during a line. No audio or subtitles should follow you to the new screen.
6. **Skip guide**, relaunch and confirm the choice persists for this captain. **Restart guide** should bring back help without changing the simulation or spending credits. With guidance enabled, suspend during flight and return after docking. Check that the offline report takes priority and no missed narration plays on resume.

## Campaign playtest

1. Sign a Belt Rat license in an isolated career. Under **System Wire → Wire library → Story packs**, review **The Family Business**. Check that the permanent changes warning is visible and the outcomes stay folded. Cancel once, then install. A temporary captain can preview the pack but cannot install it.
2. Deliver **Arcadia coolant** to Mars. Open Lea’s letter from the arrival ledger and select **Review job**. Check the two Machinery for Ceres against the load, signing deadline and expected landing reserve.
3. Sign the pump job and quit during the flight. Reopen after its expected arrival. Look for one payment, one link in the arrival receipt, the new bid deadline and no repeated hint. Quit and reopen again. The balance and the bid deadline should be unchanged.
4. Compare the competing offers. Choose the second and verify the job board selected the two Mail Pods. Buy any required fuel, pause mid-flight and confirm the deadline margin stays fixed. Resume and check that the receipt, Wire and Mars market agree on the winning owner. Both bids should leave the board.

## Shipyard playtest

In a Mac build with `DOCK_TOUR`, press **⇧⌘K** and choose **Last of the Line**. Add `SHIPYARD_PREVIEW` and `SILENT_PREVIEW` for a standalone build that opens directly at **Lease returns**. This window uses in-memory captains. Changing dates restarts the trial.

1. In **Announcement**, preview the Reach and test a route. Only the original is available new. In **Both on sale**, compare the two local factory quotes.
2. In **Lease returns**, open the green used price, then the **Lease** button for the fitted return. Check each price against the selected registration. Compare against the successor under **Route check**.
3. Buy a Reach by trading *Second Shift*. Compare **Store parts here** and **Sell fitted**. Confirm one choice. Buy the original back and check the serial, price, paint, fittings, locker and **History**.
4. In **Independent service**, check the provider and overhaul cost. Fly to Callisto to inspect its stock of used Caravels and builder systems.
5. Choose **Mars exit**. Confirm the Mule is only sold new at Earth–Luna and Mars can resell trade-ins. Choose **Factory closed** to see four lines in independent service. The original Caravel has its own service contract.
6. Select **On delivery**. The closure occurred with *Second Shift* on a signed job. Check the deadlines and cargo, resume and count exactly one payment. Each visit uses a disposable career.
7. In **Vesper**, inspect **Ship plans → Builds** and **Cutaway**. Close the Wire to check the clipper on the stands at Ceres with Longwing and the freight rack. Visit the workshop and change the refit.
8. In a separate signed test career, install the bulletin, close the app before a production change and advance the test clock across it. Check the offline recap and restore again. The report should appear once. The [shipyard survey](ORBIT_SHIPYARDS.md#reproduce-the-checks) covers earnings and progression.

## Workshop playtest

Run the [settlement survey](ORBIT_SETTLEMENTS.md#the-500-year-check) with `--settlements`. It plays the same three openings across three seeds, compares a direct 500-year catch-up with yearly advances and tests reserves, work, passenger traffic, hull purchases, interrupted departures and restore. Each row reports the clock time for a single leap in milliseconds. Check **Dry years** alongside **Plant-fed years**. The latter counts missing sell offers while a working factory is taking imports and another port can supply them.

In the [Mac Dock Tour](#optional-dock-tour-for-mac), choose **Window → Try Another Captain → Works**. The eleven stops replay [a short career](Packages/SpaceTraderKit/Sources/GameContent/SettlementVisit.swift) in a temporary window. Pick a new stop to replace the sample.

1. At **Imports**, check Ceres in **Wire → Works**. It should show one year of machinery deliveries. **Vesta order** starts at Vesta with funding earned.
2. Find **Lantern · Kiln bearings** in Jobs. Preview the flight, schedule a single leg and check the arrival receipt. The installation should draw technicians for 180 days. **Installation** starts after delivery.
3. Compare **Lantern**, **Needle Hall** and **Two bids**. At Ceres check machinery imports, ore consumption and food orders. Compare the 60-unit and 124-unit bulk orders with the hold on your ship. At Mars compare the original factory with the new shift.
4. Inspect **Warning**. Wait for the next review with no more competing exports to see recovery. Compare **Half shifts**, **Closure** and **Reopening**. At half shifts the bulk loads should have disappeared and the smaller orders should still be there. Verify that the archive retains the original opening and the rebuild.
5. At **The Cold Chain**, inspect the Earth-Luna lab and its export receipt. To test approval, use a fresh captain and review the industrial charter in **Wire → books → Story packs**.

## North Cut checks

1. From a new Belt Rat career, fly **Arcadia coolant** to Mars and bring **Belt Three spares** back. Look for Vale’s invitation in the log and **Wire → Projects**. Choose a paying job to the next pickup or plan a direct flight.
2. Fly the [three construction loads](ECONOMY_PLAN.md#north-cut-refinery). Verify the frame, two vessels and illuminated plant behind the ore railway. Either tank supplier completes the second stage. The job quantity goes straight to the site.
3. Leave the final run under Orders and relaunch after arrival. Check one payment, an offline report, a paused clock and the new lunar export. Resume, wait past the live dispatch and compare Water and Propellant Cells in the market and the 90-day outlook. Verify that waiting for a loaded window keeps the wallet and hold intact.
4. The Mac [temporary captain](#optional-dock-tour-for-mac) has a **North Cut** menu for the invitation, each construction stage and the controls in flight. It replays a signed starter career in memory. Standard releases omit the menu.

For silent native checks, append `SILENT_PREVIEW` to `SWIFT_ACTIVE_COMPILATION_CONDITIONS` alongside `$(inherited)` and any preview flags. This build skips the hardware output. Normal game preferences remain untouched. The sound tests still exercise their injected outputs.

## Ceres and flight timing

1. Start **Belt Rat** or **Under My Own Name**. Browse the market for a minute. The clock should advance one minute at the dock. Pause, close and reopen to check that the same time holds.
2. At Ceres, open **Belt** (⌘B) or use the Jobs posting. In the [opening comparison](MAIN_BELT.md#should-i-take-the-shift), try switching between Economy and Express after selling the Belt Rat’s spare machine. Check the bonus and arrival date in both columns.
3. Sign the supply run. The hold should lose one Food and one Machinery at handoff. Close the window en route and check the countdown in the [Mac dashboard](MENU_BAR.md). Reopen after the return. Inspect the single payment, ore share, fuel and next call. Repeat across Mac sleep and wake.
4. In the live planner toggle **Belt → Jupiter Trojans**. Change burn, scrub forward and back and check that the chart, heading and arrival follow the selected trip. The [loaded hull tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/HullNetworkTests.swift) check the stock Swift, Pipit and Massif against their respective targets.

## Delivery timing

1. Select Arcadia coolant, sell the spare machine and load ten water. On day 12 compare all three burns. Check the margin against the final deadline and the separate values for each bonus. Express should show the priority payment.
2. Preview a flight, change the burn and scrub. Only the burn should change its arrival margin. Remove the job from the plan. Its deadlines should disappear. Check that any water you already bought stays on board.
3. With the same order still open on day 80, check that Economy shows a negative margin and Express still has time to spare. Compare a later launch. A window after the signing cutoff must show that the job has closed.

## Arrival and accounts checks

1. Sign the default Ceres license. Sell the spare machinery, buy the posted Relief engineer quantity of water and depart on Economy. At Mars check the control transmission, the actual deadline margin and the passenger fare. Two spare water should remain. Record the wallet balance and the trip net.
2. Choose **Keep all** and compare the loads. The wallet and cargo must stay put. Check the itemized **Receipt**, return to **Arrival** and accept the bid. The wallet increases by the full bid. The existing trip gains the bid less the cost of the two units. Open the balance or press ⌘L and verify one chart column.
3. Compare **Trip net** and **Per day** after a short Belt shift and a long flight. Inspect the costs by selecting a column. Park a ship with cargo and take a Starliner. Expect the fare under expenses, the ship in the register and no new work receipt for the ticket.
4. Save with ⌘S or **Save now**, pause, quit and resume from the same test repository. Check the paid trip counter, inventory, order caps, recent results and wallet against the previous session. Reopening a receipt should leave payments unchanged.

## Voyage checks

Use a disposable **Under My Own Name** career. World 31 starts at Ceres on day 12 in a Pipit with 2,000 cr, 70 fuel, two water and one machinery. The examples use that world and the original board. In a new random career, use the actual posted quantities and cutoffs.

1. In **Jobs**, load four more water for **Gauge House · Cooling loop**. The wallet should fall by 63 cr and the hold should be full. Check the draft in Market, Jobs, Cabin, Flight and Orders. Open a second window, change the burn in the first and return to the second. Quit and resume before departure. Verify one proposed job, six water aboard, no payment, no signature and no second purchase.
2. Try adding Rafi Haddad for Vesta. Start with the Cabin control, then repeat with **Flight** first and with **⌘5**. A suggested passenger needs an explicit choice. Clearing the passenger should leave the delivery alone. A public passenger with checked luggage cannot join this full hold. Repeat with **Relief engineer** and a public party bound for Mars. Jo Ibarra has the cabin to herself. Leave the offer intact when backing out.
3. Take Rafi and the Vesta job together on Express. Compare the fare, freight, bonus cutoffs, fuel and net across the planner, approved route, receipt and accounts. Test manual departure and one approved leg from identical starts. On the original board both arrive on day 30 with 54 fuel, 3,723 cr and the machinery aboard. Expect 1,130 cr from freight and 656 cr in fares. The 321 cr cost of the water and burned fuel leaves 1,465 cr net. The passenger and delivery together count as one paid crossing.
4. Return to the full Ceres hold. Insert Mars **before** Vesta, take Nell Ward to Mars and keep the contract for Vesta. Fly both legs by hand, then as two approved orders and again with approval ending at Mars. With Economy to Mars and Express to Vesta, expect 595 cr from Nell at Mars, 154 cr spent on fuel at Mars and 1,035 cr from the Vesta buyer on day 72. Keeping the machinery leaves 3,413 cr. Selling it at Mars for 162 cr brings the top-up down to 132 cr and leaves 3,597 cr. Check the free machinery can be sold while the six water stay locked. Cancel the remaining automation before reaching Mars and relaunch at the berth. The cargo should still be signed. Resume manually and verify a single freight payment at Vesta. Reopen the receipt and make sure the total stays put.
5. Try reversing and deleting stops, returning to the departure port and moving a departure past a deadline. Newly inserted stops should authorize no work or sale. A broken connection should identify the stop, preserve later instructions and leave cash alone. Return to the feasible route and try a fuel reserve that would overflow the tank. Test the exact signing cutoff and the next second. No failed launch should spend credits.
6. Pause, save and relaunch an older career mid-flight and one with approved work pending. Check the installation’s content, clock, hull, inventory and orders before unpausing. Cross an intermediate arrival while offline. Verify the delivery and fare against the same run advanced one leg at a time. Repeat on a second hull and in another career. Their drafts should stay separate.
7. For a six-stop check, plan the Vesta job with Rafi on Express. Continue after Vesta to Ceres, Vesta, Ceres, Vesta and Ceres with no extra work or sale. Open the flight and order details at 1140 × 780. Check that every stop count is legible, then approve all six legs. In the original reference run, two fuel purchases cost 238 cr in total. Compare the captain’s work history, receipts, fuel and balance with a manual run saved and reloaded after each landing. Both should reach Ceres on day 115 with 3,485 cr and one machinery, with just one paid crossing.

8. Test the rate on **Gauge House · Cooling loop**. Follow step 4 through Mars, save and relaunch before landing at Vesta, then fly back to Ceres directly with no new work. The payment at Vesta should match the signed quote. The receipt at Mars should show no market adjustment for the delivery. The next posting for that buyer counts one load at Quiet Works and one Ceres–Vesta run. Mars should have no such entry.

The [through freight market tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ThroughFreightMarketTests.swift) check one load per paid job, one run per crossing, nothing at a stop or for unpaid work, and signed terms across a rebalance or withdrawn lane.

```sh
swift test --package-path Packages/SpaceTraderKit --filter 'ThroughFreightMarketTests|ThroughFreightTests|FreightDemandTests'
```

## Return loads and interrupted orders

Use disposable careers. The examples refer to the original board on world 31.

1. Start **Under My Own Name**. Buy one more water at Ceres. Carry three water and one machinery to Vesta. Compare selling two water with selling all three. In the reference trip, the bids are 138 cr and 206 cr. Confirm two. The first sale must leave one water and one machinery. An extra click on the original button must never sell the remaining water. Make a fresh selection to sell the last one. Confirm the ledger charges the lot cost once.
2. In another career buy four water at Ceres. Leave the jobs unsigned and take Rafi to Vesta on Express. At Vesta with the hold full, look for Mira’s carry-on fare back to Ceres in the return suggestions. On the original board she pays 609 cr plus 152 cr for making her connection early. The 240 cr fuel cost leaves 521 cr net, with the same cargo at both ends. Compare the onward jobs and cabin fares with the hold intact. Sell only the water and compare the return trip with a second run that sells everything. Choose **Replacement heads** on Express in both cases. Keeping the machine leaves 3,002 cr after the water sale, costs 583 cr to load three more and finishes at 4,599 cr. Clearing the hold leaves 3,180 cr, costs 773 cr to load four and finishes at 4,587 cr. Both captains should arrive at Ceres at the same time with 38 fuel and an empty hold.
3. Add an order whose planned outlay exceeds the cap. For example, on the two-job run below, cap the first departure at its quote, then lower the limit by 25 cr. Check the leg number, port, required amount and limit. Repair just that stop. Leave a later stop with a custom reserve, wait and sale instruction. Interrupt the orders, quit, resume and verify the remaining instructions. Review again before allowing another launch.
4. Repeat the Mars layover in [Voyage checks](#voyage-checks). Check offered sales during the trip and at both ports. No quantity control should sell the six water owed to Vesta. When a scheduled sale fails, compare what was actually sold to the receipt. Confirm changing the route cannot repeat an earlier payment.
5. At the Mars layover with 2,532 cr and the six water still signed to Vesta, open **Ledger → Mix**. Check the two suggestions. Choosing Vesta on Economy and selling just the machine should ask before changing the Express leg. Cancel and confirm the saved plan stays the same. Accept on a second attempt, reopen the plan and check the 178 cr sale minimum. Authorizing that trip should pay 1,035 cr for the water and 178 cr for the machine, leaving 3,745 cr.
6. From the same Mars layover, choose the passenger for Ceres. Use **Stop at Ceres first, then Vesta**. Check that the passenger boards at Mars and leaves at Ceres. The water should stay reserved for Vesta. In the reference run the extra fare is 606 cr and topping up at Ceres costs 182 cr. Authorize both legs and check the one delivery at Vesta. The captain should have 3,991 cr and still own the machine.
7. With the spare machine sold and the six water delivered at Vesta, check **Ledger → Mix** before doing anything else. Try a freight job with a public passenger going to the same port. Compare the card to the terms in Flight. You should see the same burn, purchase, fare and job. Save, reopen the plan, approve and leave the simulation paused. Reopening an hour later must leave the ship at the berth with the same wallet. Resume and check the receipt. Both the job and the fare must pay once. Subtract the goods, fees and value of the fuel burned to check the card’s net.
8. Return to the Mars layover in step 5. Wait until three days before the signed water delivery is due. Both burns now miss the deadline. Compare a suggestion to the saved plan. Neither the card nor the confirmation should promise an on-time delivery. Cancel and check the water, wallet and plan.
9. At Vesta with the hold full, choose a spot sale for Ceres in **Ledger**. In the reference run, the offer for six water and a machine is 464 cr. Save and reopen it. Add Inés Batra for Mars. Keep the original plan once, then try stopping at Mars first. The Ceres sale should stay at Ceres. In the reference run, the detour drops the expected bid to 453 cr. Check that the 464 cr minimum survives. Approving only the Mars leg must leave all the goods aboard. Try the Mars spot quote from the original save instead. Replacing the Ceres sale should set the new minimum to 663 cr at Mars.
10. Test a missed sale and a revised job on the same trip. Use an isolated pre-update test career with water signed for Vesta via Mars, a 178 cr minimum on the machine and a planned return with Lantern winch sets and Lale. In the test copy, raise the Vesta warehouse’s machinery stock by 20 before arrival to force a lower bid. Verify that Vesta pays for the water once, the machine stays aboard and the ship waits. In the reference run the bid fell to 139 cr. Sell manually through the arrival in Ledger. The wallet should now hold 2,744 cr. In Orders, compare the winch posting at 1,430 cr with the new 1,316 cr base. Decline once, then accept and reload. The wallet and booking must stay intact. Verify a fresh approval is required. The reference return spends 741 cr, pays 1,626 cr including the bonus and adds Lale’s 662 cr fare for 4,291 cr at Ceres.

### Two jobs need the same good

For a reproducible board on world 31, take the six water from Ceres to Vesta via Mars. Choose Express, sell the spare machinery at Vesta, then carry the Lantern winch sets and Lale with her bag back to Ceres. The captain should have 4,330 cr on day 77. Install a **Freight rack** for 2,400 cr. Start at Ceres with a clear hold. Find **Gauge House · Cooling loop** to Vesta and **Relief engineer** to Mars, each for six water. The upgraded ship has 24 hold units, enough for twelve water.

1. Load six water for Vesta. Plan the Mars charter and choose to stop at Mars first. The private passenger goes directly to Mars. The second six water travel on to Vesta.
2. Compare the Jobs, Flight and Orders screens. Count the six water aboard once. Buy three more from the Market. The plan should still need three. Buy the last three. No unpaid purchase should remain. Try removing each job separately and check the fate of both paid cargo and proposed purchases.
3. Repeat with six water aboard. Approve both legs and relaunch before departure. Check the charge for six more water, any required fuel, the charter at Mars and the freight at Vesta. Only one additional water purchase should appear. On day 77, the captain had 1,832 cr after buying the first six water. The tank was empty. The route cost 1,192 cr and paid 2,093 cr. Relief engineer paid 1,165 cr. Vesta paid 718 cr plus a 210 cr bonus on the new order, with the repeat delivery reflected in its rate. Buying three more ahead of time reduced the departure and refueling charges to 1,141 cr in total. Buying all twelve before departure brought them to 1,088 cr. All three runs ended on day 135 with 2,733 cr and an empty hold.

## Scheduled trading checks

Use a separate save. **Pause** (⌘P) persists through a quit. Opening **Orders** (⌘O) holds a live quote only while the app is in the foreground. Close the desk and resume before testing an overnight run.

1. Sign a license at Ceres and keep the spare machine. Pause the game. Plan **Relief engineer** in **Jobs** and review the proposed load in **Orders → Route**. Set the first leg to leave in ten days. Extend the trip after Mars with a return to Ceres. Review the terms for both legs, then approve the full route. Close Orders. Check that the captain is still at Ceres with the original balance.
2. Resume and quit before the ten-day delay ends. Launch again after 12 real seconds. Check the ship is on the way to Mars, then pause, quit and relaunch. The arrival countdown should be unchanged. Resume at ×100 and inspect **Orders → Log** after docking at Ceres. Both receipts should be present once, the clock paused, and the cash change equal to the closing balance less the opening balance.
3. In a fresh session, choose the same job and set the unit ceiling one credit below the last unit quoted. Check that the price problem is visible before approving and the ship stays put with no change to cargo, fuel or cash. Raise the ceiling to cover the quote, check the limits, approve and resume.
4. From the exchange, choose **Price alert** for water. Set the target to the current ask. Check the alert fires once. Set a **Limit buy** using the current quote while paused. Resume to buy the full quantity once. Check that time stops again and the log records the charge.
5. Check that a cancelled flight plan preserves an already signed delivery. A cancelled wait should leave the captain at the departure port. Verify a parked ship and its hold stay untouched.

The [scheduled trading suite](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ScheduledTradingTests.swift) also checks a three-leg overnight replay, including the same trades and news as manual clock steps, reserve failures, expiry and a transient market alert. The native tests cover the app clock, separate review windows, changing a quote, pause and warm resume.

```sh
swift test --package-path Packages/SpaceTraderKit --filter 'ScheduledTradingTests|RouteResponseTests|CampaignTests'
```

## Sound checks

See [Sound design and listening copies](ArtSource/Audio/README.md) for the controls, the scripted Ceres to Mars mix and how to render the review WAVs. The app uses Xcode, AVFoundation and the local SpaceAudio package. It has no audio asset download step.

```sh
swift test -c release --package-path Packages/SpaceTraderKit --filter SpaceAudioTests
SPACE_TRADER_SOUND_SWEEP=1 swift test -c release --package-path Packages/SpaceTraderKit --filter SpaceAudioTests
```

The standard tests check for excessive treble, long console tails, changes in bleep timing with buffer size and background sounds competing with alerts. The opt-in run renders 30 minutes per station and cabin in memory. It checks peak level, one-second power variation, mono compatibility and DC offset. The [native tests](SpaceTraderTests/SoundTests.swift) also exercise the Apple audio graph offline at 44.1 kHz, cargo handling, a connecting Starliner, a two-leg trade with a price alert, pause, window focus and overnight return.

The [radio tests](SpaceTraderTests/RadioTests.swift) decode the entire bundled AAC file and verify the ranges, levels, cast, text, port rotation, passenger eligibility, local news, PA handoff, pause and focus behavior. Run them in the isolated app host even when the sound device is disabled. Use `ArtSource/Audio/render-flights.sh` to write the [radio and narrator listening copies](ArtSource/Audio/README.md#listening-copies) without opening the game.

1. Open **Sound mix** on the license. Choose **Preview cabin** and drag **Engine ↔ Airflow**. Let the cabin run for 15 seconds, then switch off **Idle bleeps**. Try all six sample keys. Lower **Chatter** and verify that **Control** still plays at the original level. Try **Captions → All** and confirm the Traffic caption follows the words. Switch on **Quiet mode**. Check that only continuous air and drive remain. Mute, relaunch, confirm the saved levels, then reset.
2. At Ceres buy and sell water. Listen for the spreader at the deck and hatch. A quote, the dealer view and a static Reduced Motion dock should never trigger a lift. Check a strike and a refinery shift in Dock Tour.
3. Depart for Mars. Check for a single clearance and a long gap before the next exchange. Change from ×1 to ×100. Check the pitch and character of the room stay steady. Pause, resume, switch windows and background the app. Return after arrival and check for at most one summary and a single receipt. Buy a Starliner ticket and listen for the captain at departure. On a later visit to the captain’s log, use the waveform beside a recorded message to replay it.
4. On the Mac, switch between speakers and headphones during a flight, including while another app plays audio. Repeat a flight muted and confirm that the arrival statement, prices and stopped-order details are all visible.

## Station checks

Use an isolated bundle as above for playtesting. Start from the Ceres fixture and take the [opening delivery](ECONOMY_PLAN.md#play-the-first-two-deliveries). The following checks complement the native layout, asset, cargo handoff and receipt tests.

1. Check a 1,140 × 780 Mac window and resize it to 600 × 540. Keep the gauge strip and service keys visible while scrolling. Fold the berth in the narrow window and return from a buyer preview without losing the quantity.
2. Sell the spare machine. In the default Pipit buy six water to bring the total to eight. Compare burns with Jo booked and two drums for spot sale. In the Cicada buy ten for twelve aboard. The crew should move cargo while prices and the balance update immediately. With Reduce Motion enabled, the same commands and receipts remain available.
3. Sign for Mars, advance at ×100, clear the spot cargo and compare the next loads. Check that the realized net and cash flow account for the original lots and fuel separately. Actual prices and timing depend on time at the dock.
4. Open the hold, fuel pump and outfitter. Check a range-limited burn before and after selecting the rack. Use the current ship's tank and cargo to validate installation. At a port with no affordable flight, check that sponsored help or a later window is reachable from the market.

## Live dock checks

The [nine working docks](ArtSource/PORTS.md) and [ship fittings](ArtSource/CERES.md) ship in the Xcode project. Xcode and its platform SDKs are sufficient.

1. Open any station with a ship. Choose **Dock view** or press **⌘8** in a wide window. Select a good from the lower left, set a quantity and buy or sell. Compare the amount and balance to Market. Try **Fill tank** and look for the blue coupling light. Leave with the same shortcut, **Return** or Escape from the Mac trading strip.
2. Resize to a tall window. Check the radio strip and two columns. At 1,460 × 615 on a Mac, the berth and dispatch sit to the left of the two exchange columns. Resize while a pod is in the air. The crane should keep the same load and find the same roof opening.
3. From a funded career, buy a Massif. Each 80 Iron Ore fills one bin at the standard 240-unit capacity. Sell 80 during the first load. At rest, check two full bins. Visit the hangar and return. Keep a partial load through relaunch. A new dealer hull should be empty.
4. At an active Ceres strike check the banners, stopped mine train and parked hoist. Buy a spot lot and pump fuel. During a flare compare the shutter position with the class in the Wire. Activate Reduce Motion during a transfer and check that the stock, ship and price all reflect its settled result.
5. At Mars compare the view through the window in ordinary weather and a dust season. Check the second ring during the Earth-Luna yard project and the passenger line in front of it. On Venus check a festival and a stalled lift separately. Look for cooling steam at Mercury and a second grapple during the Callisto ice rush.
6. Use the dealer’s **All models** option to move between stations. A parked ship keeps its load, while a dealer sample arrives empty. Verify the distant dealer’s station and the Starliner destination agree. Open the Wire while a pod is in the air and resume the same handoff on closing it.

### Optional Dock Tour for Mac

The Mac preview includes **Window → Try Another Captain** (⇧⌘K). Use **New draft** to try a different portrait, origin or first trip. The temporary window has no save repository. The main game keeps running independently.

In that window, **The Family Business** offers six temporary visits. Pick **Competing bids at Ceres**, then open **System Wire → Inbox** and compare the two offers. Deliver one and confirm the other disappears. Repeat from the menu to try the other path. Pick **Missed deadline and closure** to inspect the withdrawal notice on the Mars freight board and the ore and machinery listings. The samples use the real importer, loading, orders, flights, deadlines and settlement.

The preview also adds **Window → Dock Tour** (⌘9). Choose a station, ship and shift. Use **Workshop** to start a temporary visit with any paint, compatible builder system, utility fitting and condition preset. **Factory setup** clears these choices. **Workshop → Compare hulls** opens a [gallery](SpaceTrader/Presentation/HullGallery.swift) with optional mount guides. Click a sample to load that configuration at the current dock. The gallery and workshop follow the [catalog](ADDING_SHIPS.md). The [native art tests](SpaceTraderTests/ShipArtTests.swift) verify every attachment on the stock and fitted drawings, check every combination against the compiled atlas and confirm that exterior paint leaves the pressure section intact. Use **Refit** to locate the named bay and check it by eye against windows, doors and the moving rig. Restart restores the sample captain, including a fresh 25,000 cr balance, an empty hold and space for 12 units of fuel. Each visit runs the game in memory. Event samples use a seeded calendar and first fly the opening contract to unlock the Wire. The preview's main window keeps its own save under a separate bundle identifier.

```sh
xcodebuild -project SpaceTrader.xcodeproj -scheme SpaceTrader \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath "${TMPDIR%/}/SpaceTraderShipworks" \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DOCK_TOUR' \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  PRODUCT_BUNDLE_IDENTIFIER=com.pandemicsyn.SpaceTrader.ShipyardPreview \
  CODE_SIGN_IDENTITY=- build
open "${TMPDIR%/}/SpaceTraderShipworks/Build/Products/Release/An Orbit of My Own.app"
```

For the [visit tests](SpaceTraderTests/PortTests.swift), add the same `SWIFT_ACTIVE_COMPILATION_CONDITIONS` argument to the isolated Mac test command. Standard builds omit both preview windows.

## Ship and passenger checks

In **Hangar → Ship plans**, preview both types of fitting. Compare **Stock** and **At dock**. Open **Cutaway**, select a room and return to the full deck. Pick another configuration in **Builds** and another hull in **To scale**. Close the inspector and confirm the original ship, paint, cargo and credits are unchanged. Check the same views from a dealer listing and in flight. A tall window shows both drawings together. Check stand contact, the Yoke with machinery, the Massif with a partial load and the Cicada’s roof during a lift.

1. Start as a Belt Rat and follow the [first exchange](SHIPS_AND_STARLINERS.md#the-first-upgrade). Check the utility slot after two signed jobs and both yards at 24 and 25 paid trips. An occupied hold should block trade-in. Check the allowance, full tank, stored equipment and available cash before paying. Restore the save and check the register.
2. Trade a fitted starter for a Mule. Check that local parts cover the hardware and that the one-time rigging charge survives removal, relaunch and buyback. Buy a second ship outright and swap commands. Leave cargo on one, buy fuel on the other and confirm both ships keep their own receipts. Check a distant model via **All models** and the dealer’s passenger shortcut.
3. Book Mars from Ceres. Cancel at the gate and rebook, then use ×100. Arrive on foot, inspect **Reports** and return to the parked ship. Repeat with exactly 150 cr to exercise standby.
4. Take the through service from Mercury to Callisto. Relaunch during a connection and verify one 570 cr payment and one completed ticket. In a shallow window the action keys should remain accessible while the itinerary scrolls.
5. At Earth-Luna try a Swift mail order. At Ceres compare the Massif’s capacity for machinery and Iron Ore and fly **Lunar drydocks** with 240 ore. The Massif offers Economy only.
6. In **Hangar → Livery**, change the active ship’s name and finish. Inspect its plate at the dock, then park, switch ships and return to confirm the paint, serial and inventory stayed together.
7. On a Pipit or Swift, open **Refit** and compare the Dart and Longwing on the same loaded route. Fit one and check the actual station view, reserve and arrival quote. Check that removing an extra tank with excess fuel is blocked. After two deliveries, try both mounts together.
8. Inspect a worn ship under **Shipyard → Used**. Compare the asking price plus service and a full tank against a new ship. Trade it, buy it back at the same station and recover the original equipment from local storage. Check **Log** after a reload.

9. Select **Shipyard → All models**. Compare the four builder groups with **By price**. Confirm all eighteen hulls appear, including the Meridian Cicada. The Pipit’s Ceres trial should quote the Mars charter. In the dock tour load machinery into a Yoke, then unload it in stages. Only machinery fills the visible frame.
10. Fly **Under My Own Name** to Mars and **Off Watch** to Venus. Match the passenger portrait at booking, in flight and on arrival. From Mars, try **Signal lamps** back to Ceres with Kofi Mensah. Check for the yellow chalk behind his ear. Compare the freight and fare lines with the combined payout. Repeat under **Orders** and check that the guest disembarks once.
11. On a Pipit, check that a solo traveler with only a carry-on can fly with a full cargo hold. In a Tern, compare **Leave now** and **Next shift**. Clear the suggestion and select another group. Check baggage, bonus and final margin in **Review flight**.
12. In a Manta, add a crew to **Orders**, add a return and approve the route. Close the window, relaunch after docking and check group names, fare income and one paid trip per leg. A cancelled second leg must leave any signed flight intact.

The [ownership tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ShipOwnershipTests.swift) cover an additional model, restricted mounts, local and remote berths, appraisals, stale offers, locker inventory, capacity conflicts, fuel, profit, wear and save round trips.

## World and system event checks

1. Open **Wire** or press **⌘7** before your first delivery. Check all 16 illustrated guide entries. As a Belt Rat, deliver **Arcadia coolant** on Economy from the opening market with ten Water.
2. At Mars open **Belt Three spares** from the Wire. Review the four parts, compare net after fuel, load and sign. Use ×100. Check the incoming radio reports, the one-time payment, the revised reopening date and the archive.
3. Compare the first flare’s reserve calls from Mercury through Callisto. Try a burn beyond the fitted tank range and a passenger arrival on foot. Verify that fares and pump prices stay fixed. Check the map with Reduce Motion both on and off.
4. Open **Jobs** during a strike and verify that new heavy orders pause. Check a breakthrough’s price chart before and after relaunch, including delayed markets and full warehouses.
5. Run the [integration tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/WorldEventsTests.swift) for seeded rotations, cargo-driven convoys, regional repairs, large jumps, offline payment and restored state.

## In-game decisions

Use the [disposable Mac build](#isolated-native-tests) and the [Ceres departure](#voyage-checks). Try a 600 × 540 window, a 1,140 × 780 window and a large desktop. Check the sizes in points. Repeat a decision with Increase Contrast and Reduce Motion.

1. At Cabin, review a passenger for a port before your delivery. Check the portrait, party size, bags, base fare and bonus. Try Tab, Shift-Tab, a click outside the panel and a shortcut for a covered desk. The dock should stay put. Press Esc and check the saved plan, wallet and hold. Reopen the request and compare each proposed itinerary with its actual stops.
2. Open a second window for the same captain. Leave a price or quantity under review in the first window and change its terms in the second. Return to the first and try the old action. Check that it cannot spend money, remove cargo or change the route on different terms. Test a second press immediately after the first.
3. In a disposable paid career, open the Wire library and review an ongoing agreement. Esc should return to the same page. Try Return on the spending and cancellation prompts. Confirm each explicitly, then check the prepayment and the refund for unused issues. Close one panel at a time. Reopen the game to check the balance.
4. In the hangar, inspect a room, back out to the cutaway, then open Refit. Check that declining a change leaves the fitted ship and wallet alone. In Market, open a supply chain, change the selected good and return to its ticket. Opening a ticket should never trade.
5. At arrival, switch quickly between **Keep all** and **Select all**. [Next loads](PERFORMANCE.md#what-changed) must settle on the latest choice. Sell once, return through Jobs and reload. Check that the offered sale is gone, signed work remains aboard and no preview has bought a load.
6. With Supply chain open, resize from 1,920 × 1,080 to 1,140 × 780 and back. Repeat with a passenger under review. The desk moves from beside the berth to below it. Keep the same commodity or passenger visible and check Esc once at each size.
7. Use the [two-job example](#two-jobs-need-the-same-good). Sell one unit with six, nine and twelve water aboard on separate runs. Include the unpaid buy in each calculation. All three should leave a one-unit shortage. On a signed trip, stop at Mars with six water for Vesta. Sell the spare machinery, buy one water, then sell only that water. Check that the other six still belong to the Vesta delivery.
8. Ask about the first suggested Cabin booking without selecting its route. Shrink to 600 × 540 and press Esc. Widen the window, ask about the booking again and press Esc once. The booking should be visible and the question gone. Repeat after using **Back to Routes** in the small window.
9. With Mars before Vesta, try **Clear** in Flight and **Remove Mars** in Orders. In separate runs try releasing signed freight and reviewing a changed job offer. While each question is open, move between 1,470 × 940, 600 × 540 and a large desktop. Check the same terms are still visible, close with Esc and compare the plan and hold with the original save.
10. Pause after a completed standing line and note the flight count, cash change and net after service. In **Orders → Alerts**, set an alert at the current ask so it reports immediately. Repeat until 48 alerts fill the log. After a reload, check the last run’s figures against the ones you wrote down. The alerts should change neither the wallet nor the stored totals.

## Large Mac windows

1. Start at Ceres with a Pipit. Resize the window from 1,140 × 780 to 1,920 × 1,080, 2,560 × 1,440 and 3,840 × 2,160. Use the window size in points for layout checks. Retina backing pixels can be double those values.
2. With **Settings → Display → Interface scale → Automatic**, check that the scene, Exchange and ticket meet edge to edge. All 14 goods should fit at these large sizes. The cargo hold sits under the buyers. Change the quantity, resize and verify the order has the same side, item and total.
3. Open **Ship**. Inspect a cutaway room, return to the full deck and compare direct flight fuel with the Economy quote in Flight. A draft pump quantity should leave the range unchanged. Check that a purchase updates it.
4. Select Neptune by clicking the planet or its label. Start a preview and hover over the destination buttons to compare orbital motion for the same trip. Scrub the flight forward and back, then use **Back**. Try a fixed scale, shrink the window and return to full screen. Check that each open window fits its own available space.

## Authoritative app check

The verification script builds the native Apple silicon app, launches it and checks that it starts. It closes any running copy first. Use the isolated test command above to keep a playing captain undisturbed.

```sh
./script/build_and_run.sh --verify
```

## Apple silicon build

```sh
xcodebuild \
  -project SpaceTrader.xcodeproj \
  -scheme SpaceTrader \
  -configuration Debug \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "${TMPDIR%/}/SpaceTraderDerivedData" \
  build
```
