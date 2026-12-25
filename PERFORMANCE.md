# Performance and concurrency

Beta 24 item 5 asks us to measure planning and catch-up on an Apple silicon Mac and to keep expensive previews off the UI thread only where the measurements justify it. This page covers the measurements, what changed because of them and what deliberately stayed the same. Nothing here changes prices, routes, rankings, permissions or saves.

## Reproduce the measurements

The measurements are opt-in package tests. Each case plays a fixed, seeded, signed career (worlds seeded 31, Dockworker or Under My Own Name, starting at Ceres) and repeats the work 7 times by default. It prints the fastest and median wall time, and every repetition must return the same answer. No case fails on time, so a slower Mac can't break the build. If a repetition returns a different answer from the first, the case fails. It does not compare answers against a stored baseline.

```sh
SPACE_TRADER_PERFORMANCE=1 swift test -c release -j 3 \
  --package-path Packages/SpaceTraderKit --filter PerformanceMeasurements
```

Set `SPACE_TRADER_PERFORMANCE_RUNS=15` for more repetitions. Without `SPACE_TRADER_PERFORMANCE=1`, the suite is skipped. Lines start with `PERF`. Compare runs only on the same Mac, compiler and seed, with nothing else building. `swift test -c release` builds with testable imports, so the timings are close to the shipping Release app but not identical.

| Case | What it covers |
| --- | --- |
| `ledger.advice` | The Next loads card: every desk at this berth, ranked (`TradingForecasts.advice`) |
| `ledger.afterSelling` | An arrival's sale preview plus loads after it, beside the kept hold |
| `desk.*`, `passengers`, `assistance`, `suggestion loads` | The pieces behind Jobs, Cabin, the fuel desk and plan suggestions |
| `itineraryQuote`, `nextStandingLoad`, `stoppedPlan`, `routes` | Flight, voyage planner and Orders quotes |
| `dock 600 ticks`, `flight ticks to arrival` | Foreground simulation, one tick per real second |
| `tick classification x600` | The state comparisons in the per-tick check the app added (a copy, without its report and passenger-shift checks) |
| `offline …` | Catch-up at launch, wake or captain switch: a year idle, one leg, a 30-trip standing line |

## Beta 25 · Standing orders

The planner can [weigh the next leg](LOOKAHEAD.md). That can require another search at each of four projected arrivals. On an eight-core M3 with macOS 27.3 and Xcode 27.3, the release measurements above took a median **2.85 ms** to choose a departure and **12.72 ms** with lookahead. Reconciling thirty landings took **99 ms** and **350 ms** respectively. The choice tests run seven times and the thirty-flight tests run three times.

The dock’s prices stay fixed while the planner tries different quantities for one candidate. The search now reuses that price list within the calculation. To see whether a purchase fits, it runs the clearing checks without copying the full career and writing a ledger entry for each trial. The actual purchase goes through normal settlement. There is no price cache across ticks, docks or careers.

For a longer test, I recorded the same [Pipit opening](REPLAY.md#one-lap-with-the-pipit) on `27d98c7` and `e1c298b`. Both builds combined loads and weighed the next leg. The only engine changes between those commits are the two pricing changes. All recorded outcomes matched. Each time below is the median user CPU time for three separate runs of the release replay tool, including startup and writing the trace. I alternated which build ran first. Other tests ran on the machine at the same time.

| Route | Landings | Before | After | Net on either build |
| --- | ---: | ---: | ---: | ---: |
| Open | 12 | 0.55 s | 0.45 s | 18,577 cr |
| Open | 50 | 2.06 s | 1.49 s | 114,841 cr |
| Open | 365 | 13.62 s | 10.26 s | 894,686 cr |
| Ceres ↔ Vesta | 365 | 5.32 s | 3.95 s | 358,008 cr |

To repeat, remove `circuitStops`. Use `otherPort` set to `"station.vesta-quiet-works"` for the fixed route only. Keep the same license, seed, opening sales, home, mixed work, balanced priority, combining and fuel reserve. Enable `service` and `weighsNextLeg`. Set `pace` to `"longRun"`, `trips` as above, `maximumSpend` to 5900, `cashReserve` to 200, `minimumNet` to 20 and `waitDays` to 45. After unpausing, reload with absences of 1, 58, 5500000 and 0 seconds in order.

An absence that settles hundreds of flights can still delay the return to play. The 365-flight open case took 10.51 seconds of wall time on the newer build. This measures a whole replay process. Use the smaller in-process test for ordinary reconciliation and profile a long return before increasing the flight limit.

## Reference results

Measured on an Apple M4 Pro (12 cores) with macOS 27.2.1, Xcode 27.3 and Swift 6.4.4 in Release on December 23, 2026. Times are medians in milliseconds. The base is `9fc3595`. Engine code didn't change, so its timings match within noise before and after. What changed is the thread that runs them.

| Case | Median | Main actor, before | Main actor, after |
| --- | ---: | --- | --- |
| `ledger.advice` dockworker at Ceres | 13.3 | every redraw after a tick | none |
| `ledger.advice` Pipit at Ceres | 12.2 | every redraw after a tick | none |
| `ledger.advice` arrival | 14.2 | every redraw after a tick | none |
| `ledger.afterSelling` arrival | 17.3 | every redraw after a tick | none |
| `suggestion loads` (Plan suggestions) | 4.0–6.5 | on use | unchanged, see below |
| `desk.jobs` | 0.3–1.1 | on use | unchanged |
| `itineraryQuote` 3 stops | 0.8 | on use | unchanged |
| `nextStandingLoad` open routing | 2.0 | on use | unchanged |
| `dock 600 ticks` | 28.3 (0.05 per tick) | every tick | unchanged |
| `tick classification x600` | 4.0 (0.007 per tick) | — | every tick |
| `flight ticks to arrival` (107 ticks) | 6.2 | every tick | unchanged |
| `offline idle dock 365 d` | 1.3 | once | unchanged |
| `offline single leg` | 0.7 | once | unchanged |
| `offline standing 30 trips` | 58–68 across runs | once | unchanged |

### What the numbers showed

The docked clock writes a new state every real second, and market stock drifts on every tick (checked across 3,600 consecutive dock ticks). Before beta 24, each write cleared `GameStore.forecasts`, so a visible Next loads card priced its advice again inside the next SwiftUI redraw on the main thread. An arrival card computes both the kept hold (about 14 ms) and the after-sale view (about 17 ms), so the main thread spent about 30 ms of every second there in Release on this Mac. That is two frames at 60 Hz or four at 120 Hz, once a second, while the captain reads the card. Debug builds and older Macs take several times as long.

Everything else that was measured is either cheap enough to stay where it is or a one-time cost:

- A foreground tick takes about 0.05 ms in the engine, plus about 0.007 ms for the new classification.
- Quotes behind Flight and the voyage planner take under 1 ms each and are already cached per revision.
- Offline catch-up runs once per launch, wake or switch. Settling a 30-trip standing mandate takes 58–68 ms, and a year at the dock takes about 1 ms. It stays synchronous because it is the authoritative mutation behind the return report and checkpoint. Moving it would create the save and notice races this release has to avoid.

## What changed

**Next loads is priced off the main actor.** The Ledger's arrival card and the Jobs desk's Next loads card now read from `GameStore.advisor` (`OnwardAdvisor` in `SpaceTrader/App/TradingForecasts.swift`). The figures come from the same functions `TradingForecasts.advice` and `afterSelling` use (`holdAdvice` and `advice(after:…)`), on one copied revision. The arrival sale is quoted again from that revision with the store's own command handler. `PricedAdvice.price` is pure and never buys, sells or saves.

**Each card names its question, not its answer.** The basis is either `.hold` or `.arrival(journey, chosen sale)`. The card's `.task(id:)` key is its store, basis and the store's revision, so it asks for a price once per revision and never because of what the cache holds. Each card keeps its own last result (`CardAdvice`: the pricing advisor's identity and the `PricedAdvice`). It shows the newer of that and the shared cache's price, each only if it comes from this store's advisor, matches the card's basis and is fresh for the live state. An eviction from the shared cache therefore neither blanks a card nor starts a pricing. A lapse can only come from a new revision, which already asks again. Closing the card withdraws its request.

**One pricing at a time per captain, always from the newest revision.** Each store's advisor chains its pricings. When one reaches the front, it takes the live inputs at that moment. If that revision is already priced, it returns that result and does nothing else. A pricing that has started always finishes, because the engine can't be interrupted partway. Each basis has at most one pricing waiting to start, shared by every request for that basis. A card's request on a new revision joins its waiting pricing and keeps that pricing's place in the queue. Before a pricing reads its waiter count, it yields once, so a replacement request SwiftUI has already scheduled can join first. If a replacement still arrives after its turn has come, that card loses its place for one round; it is never shown wrong or stale advice. A pricing that nobody waits for any more (its cards closed or changed selection) is skipped when its turn comes. The queue therefore holds at most one waiting pricing per basis asked for since that basis's last turn, plus the one running. Cards are served in turn rather than the first ones being priced again every second. Each card records what its newest request asks for (its store's advisor and basis). A result is taken only if it is for exactly that, from whichever of the card's requests it arrives, so a late result for an old selection or store never displaces the current one. The shared cache holds at most eight results; each visible card also holds its own one. An arrival that has left the berth is rejected before any pricing.

**Decisions versus clock drift.** The store counts two things:

- `revision` advances on every state or library write.
- `decisions` advances on every write except an uneventful clock tick.

A write counts as an uneventful tick only if it comes from the clock rather than a captain's command, and it is an accepted `advanceTime` with no arrival, notice, settlement, qualification or signal other than `clockChanged`. It must also leave these unchanged: the player (wallet, ships, holds and signed freight), the board and which postings are open, orders, flight, passage, belt shift, voyage plans, Wire calendar, passenger shift cycle, and the phase of each live event, both overall and at every port it touches. Purchases, sales, departures, pauses, explicit waits, arrivals, board refreshes, restores, library changes and captain switches all advance `decisions`.

**What a card may show:**

- A result is installed only if the store's `decisions` still match when it finishes, and never in place of a newer revision of the same card.
- A card shows only advice for the live `decisions`. After any decision, it shows **Pricing next loads…** until the new result arrives. The label uses the console's own status mark (a brass lamp in monospaced ink, with no system spinner). It keeps a fixed minimum height of 120 pt and appears after 150 ms, so a quick price doesn't flash the text. The list itself still disappears and returns.
- Between decisions, advice stays up across uneventful ticks until its replacement lands. Its age always counts from the revision and game time it was priced from, never from when the pricing finished. It is shown only while that source is within both bounds:
  - `carryLimit`: 8 revisions, about 8 s of docked ticks.
  - `carrySeconds`: one game hour, so a single large jump, such as a compressed wait or a catch-up, never carries old advice.
- A price that is already outside either bound when it finishes is dropped. It is not installed or handed to the card, so it can't come back on screen or push out a newer card's price. The visible card's newer request prices again from the newest state. When the shared cache is full, the oldest source revision goes first. The card keeps its own copy, so this costs sharing only.
- A synchronous redraw already showed old advice while it priced, but with the main thread blocked. During the carry window, prices can drift and a posting's last feasible flight can lapse. Advice never commits anything. The planner and every command check the live state again.
- `GameStore.retire()` retires the advisor. A pricing that finishes after a captain switch is discarded, and no new pricing starts.

## Correctness tests

`OnwardAdvisorTests` in `SpaceTraderTests/SpaceTraderTests.swift` is deterministic. Its tests stop the foreground clock and step it explicitly, and they use a gated pricer instead of timing. The only wall-clock bounds are two-minute hang guards on the gate, never timing checks. Waiting for a pricing that never starts fails. A pricing nobody releases is let through and flagged, and every gated test asserts that nothing was, so a broken advisor fails a test instead of hanging it.

- Hold advice and each arrival sale choice (default, Keep all, everything) match the synchronous Ledger path for every priority, Leave now, sell or keep, keep advantage and retained variant. Pricing never changes state.
- A purchase made while a pricing is paused discards that result. The next price matches the new hold.
- Each arrival choice is priced both fresh and by reusing the kept hold already priced for that revision, and the pricer confirms which it was given. A departed arrival is not priced.
- An uneventful tick keeps the card, and the carry limit hides old advice. A purchase, an explicit wait or a pause clears the card.
- 240 ticks of 12 game hours each cross a board refresh and several passenger shifts. Every tick classified as clock-only leaves the same open postings and the same passenger offers (parties, seats, fares, rushes and quiet routes), and both kinds of tick occur.
- A pricing stalled across more than `carryLimit` uneventful ticks is dropped when it finishes and never shown. The card's later request then prices the newest state, and only that result is shown. It matches the synchronous advice.
- A single tick longer than `carrySeconds` never carries advice. A 10-minute tick does.
- A real seeded Wire story whose impact at another port starts at least a day after the story makes that port's start a decision. The second before it, with the story already active, is a clock-only tick. Wire boundaries share a time of day, so the fixture takes candidates in the Wire's own order and port order. It uses the first crossing second in which nothing else `onlyClockMoved` reads changes (other event phases and live stories, passenger shift, open postings, the whole player, board, Wire state, orders, flights, plans and report entries), after a quiet second the classifier accepts.
- After the whole bid is sold, the arrival card falls back to the hold, as the Ledger did.
- Five redraws of one revision price once. A newer revision asked during a pricing waits its turn, so two never run at once. A card cancelled before its turn never prices. An older revision never replaces a newer one.
- A price that lands two uneventful ticks late is shown, aged from its own source revision. It is still shown `carryLimit` revisions after that source and lapses one revision later.
- Retiring during a pricing keeps nothing and starts nothing. `GameStore.retire()` clears its advisor.
- Ten distinct cards, more than the shared cache holds, are requested the way the view requests them (once per store, basis and revision). Each pass prices every card once and every card shows advice for the live revision, though the cache has evicted some. A second pass asks for nothing, so the requests settle. After an uneventful tick every card still shows advice and then follows the new revision; after a pause each shows nothing until its own new price lands. A card's own result is never shown from another store's advisor, for another basis, or past the carry limit.
- With one pricing held, three other cards wait. On a new revision a fifth card asks for the first time, then two of the waiting cards ask again and join their waiting pricing, and the third closes. The two are priced in their original order, ahead of the new card, all from the newest revision; the closed card's pricing is skipped. That is four pricings in all, one at a time.
- A card takes only results for what its newest request asks for. A late result for an old selection or another store never displaces the current one. A result for the current selection replaces an older selection's or store's, even when it arrives on a request the card has since replaced.

Run them with the isolated build from [BUILDING.md](BUILDING.md#isolated-native-tests):

```sh
xcodebuild -project SpaceTrader.xcodeproj -scheme SpaceTrader \
  -configuration Debug -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "${TMPDIR%/}/SpaceTraderTestsMac" -jobs 3 \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) SILENT_PREVIEW' \
  'PRODUCT_BUNDLE_IDENTIFIER=dev.orb.qa.$(PRODUCT_NAME:rfc1034identifier)' \
  -only-testing:SpaceTraderTests/OnwardAdvisorTests test
```

## Limits and follow-ups

- **Plan suggestions** (`TradingForecasts.suggestions`, 4–6.5 ms) still price on the main actor when the planner opens. They are left out of this change.
- **Other synchronous readers.** Accounts, the arrival report, Jobs rows, the fuel desk and Flight quotes each cost under about 1 ms per revision and stay synchronous.
- **Offline catch-up** is not offloaded, for the reasons above. If a future mandate grows by orders of magnitude, measure `offline standing` first.
- **The pricing itself isn't faster.** The engine's cost is unchanged, about 60% of it in `singleLoads`' spot search across flights and goods. A shared quote cache would mean changing the engine, which is out of scope here.
- **Carry-over is presentation only.** Market drift, a posting's last feasible flight lapsing, the 180-day expiry of passenger transfers and displaced crews, through-freight warehouse holds reaching their due time for a hull elsewhere, supplier deadlines, and per-commodity local event starts are treated as clock drift. The next pricing shows them within one computation.
- **Many windows.** Any number of windows and cards works without a repricing loop. Cost grows with the number of distinct visible bases: each needs one pricing per revision, run one at a time per captain. Paused, or with nothing changing, nothing is priced. A hold pricing takes about 15 ms in Release and about 0.45 s in Debug. An arrival pricing, as in Ledgers with different sale selections, prices the hold and then the sale. That is about 30 ms in Release (14 + 17 ms measured) and, by the same ratio, roughly 0.9 s in Debug. A captain has only one hold basis, and an arrival reuses the hold only when that revision's hold is already cached, so many-window thresholds follow the arrival cost.
  - Once one round over all distinct cards takes longer than a tick, one pricing at a time is always running off the main actor while the clock runs. That happens from about 33 distinct cards in Release and 2 in Debug. Cards then update in turn rather than every second.
  - A card whose own source falls more than `carryLimit` revisions behind shows **Pricing next loads…** until its turn comes. That needs a round longer than about 8 s: about 250 distinct cards in Release, or about 9 in Debug.
  - After a decision every card is cleared, and they refill one pricing at a time in queue order. The last of k cards waits k pricings.
  - Every installed result is observed by every visible card, so each pricing also re-renders the visible cards on the main actor. That is negligible at real window counts.
- **Starvation tradeoff.** Freshness wins over showing something. A source is aged from when its own pricing starts, not from when it was queued. If every pricing took longer than its carry window, no result would ever be fresh enough to show, and the card would stay on **Pricing next loads…**. The old code instead blocked the main thread for that whole time. The window is about 8 docked ticks at the normal pace. It shrinks to one tick (at most 1 s) when ticks are longer than a game hour, as under compressed waits, or when every tick is a decision. Measured pricing steps take 13–18 ms in Release on the reference Mac (about 30 ms for a whole arrival card), a wide margin. Debug builds are much slower: one hold pricing plus its synchronous twin takes about 0.9 s in the app tests. An arrival pricing queued behind another card could therefore miss a one-tick window in Debug and wait for the next quiet stretch.
- **Compressed waits.** When the dock clock runs faster than one game hour per tick, as with approved waits under orders, advice isn't carried between ticks. The list blanks for one pricing (about 15 ms) on each tick, and the placeholder text doesn't appear unless that pricing takes longer than 150 ms.
- **Arrival selection drift.** An arrival card's basis is the clamped sale (`chosen(report)`), which follows warehouse room and the default selection's margins. If drift changes it on an otherwise quiet tick, that card reprices instead of carrying its advice. Keying it on the captain's raw choice would touch the arrival selection code, which this change leaves alone.
- **The view itself is not unit-tested.** The `.task(id:)` key (store, basis, live revision) and the card's own `@State` copy live in `NextLoads`. The many-cards test drives the advisor through the same rule (`load`, `CardAdvice.replaces`, `shown`).
- **Untested branches.** The `tick classification` measurement has no live Wire events. Only market and Wire labels read per-commodity local phases, so they are left out of the check. The tests don't reach a refused sale preview. It runs the same shared function as the synchronous Ledger.
- **Shared hold.** An arrival pricing doesn't publish the hold advice it computed. A Jobs card open at the same time prices the hold again, off the main actor.
