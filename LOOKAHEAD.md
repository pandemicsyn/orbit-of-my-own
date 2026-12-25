# Look one stop ahead

In [beta 25](ROADMAP.md#beta-25--smarter-idle-trading), a captain can ask a standing line to consider what comes after its next delivery. Leave this option off to keep comparing today's departures alone. Existing orders continue that way.

Imagine that the best job out of Ceres pays more than the second choice. The second one leaves the ship near a good buyer. Would the extra trade justify taking less now? The planner compares up to four distinct choices. Multiple burns of the same load take one place. A job alone and the same job with passengers can take two places if the captain allows both.

Only the first flight is booked. At each landing the captain checks the real market and the remaining instructions again. An attractive return can disappear. The line still observes the spending cap, both reserves and the minimum profit for each paid departure. A fixed route still visits the next named port.

## How the game chooses

1. Rank today's eligible departures. If one flight remains or there is only one distinct choice, use the ordinary pick.
2. Project the first landing for each candidate. On the [conservative board](#what-it-compares), estimate one possible onward load. Count service once at each stop that needs it. No further search follows that load.
3. Apply the captain's priority to the combined profit and time. If the ordinary pick has onward work, a rival with no continuation cannot displace it. A projected second arrival beyond the authorization earns no credit in the comparison. Keep the ordinary pick on a tie, when its first landing reaches the cash target, or if its projection fails.

The game uses `GameTransferPlanner.standingChoice` for the departure. The preview's `weighing` explains what it compared, the alternative and any fallback. The [developer survey](#run-it) uses the same projections but flies the ordinary line, so its samples stay comparable with beta 24.

## Is the detour worth it?

On a twelve-flight run out of Ceres, the Pipit earned 18,874 cr in 518 game days. Weighing the next leg earned 19,280 cr in 553 days. The extra 406 cr cost about 35 days. For a captain trying to afford a hull by a particular date, the shorter run may be the better deal.

Across 72 pairs of runs, looking ahead raised total profit in 50, tied in 10 and lowered it in 12. Profit per game day fell in 41. The daily priority did better on that measure, beating its own baseline in 10 of 24 runs, tying in 10 and losing in four. That trade-off is why the option starts off.

These were open routes from Ceres, with six captain backgrounds, seeds 1, 17, 31 and 104, and all three priorities. Both runs in each pair used the same starting career, reserves and limits. Each made twelve landings. Neither carried passengers alongside freight. This measures the outcome of following the plan through many ports. The survey below measures the choices at a single stop.

To repeat the Pipit example, use the [one-lap replay](REPLAY.md#one-lap-with-the-pipit) with seed 31. Remove `circuitStops` and `combinesLoads`. Set `trips` to 12, `pace` to `"flight"`, `waitDays` to 30 and the last nonzero `awaySeconds` to 60000. Record twice, adding `"weighsNextLeg": true` on the second run. Compare `net` and the time from `started` to `end.date` in `savedOrders.standing`.

## Run it

```sh
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --lookahead
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --lookahead --line ceres,vesta --stops 6
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --lookahead --seeds 1,17,31,104 \
    --priorities balanced,daily,perTrip --stops 6 --candidates 4 --board none
# Custom demand: with both seasons off, the rival cut cannot matter. Both give 1221 + 1012 = 2233 cr at stop 1.
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --lookahead --seeds 31 --origins dockworker \
    --stops 6 --candidates 4 --demand seasonDays=30,rivalPermille=0,shortagePermille=0,rivalPercent=-60
# A line that really stops: later stops are not sampled.
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --lookahead --line ceres,mars \
    --seeds 1,17,31,104 --priorities balanced,daily --stops 12 --candidates 1
```

Each run signs the same opening as `--routes` and approves the same standard line for 12 trips. The defaults are open routing, worlds 1 and 104, all six backgrounds and the balanced priority. At each of the first `--stops` docks (1–12, default 3), the report compares the line's first `--candidates` departures (1–4, default 3). The measured line keeps flying its own pick. Each later stop is that line's own landing after its own settlement, with no orders. If the line is waiting there, it is the real dock. If the line left again in the same second, a copy lands without orders and sells exactly the units the line's settlement sold. That copy must match the line's recorded departure spend, or the stop prints `n/a`. When a landing or a wait actually stops or completes the line, the report prints `line ended` with the order log's reason. A landing that stops the line is not sampled. A dock where the line waited was already sampled once, when it landed. Nothing after the stop is sampled. `--line`, `--seeds`, `--origins`, `--priorities` and `--demand` work as they do for `--routes`. `--priorities` accepts only standing-line priorities (balanced, daily, perTrip); `spot` exits with an error. `--recommendations --priority spot` is a separate report and still accepts it.

The header gives the standard terms exactly: spend `min(999999, max(500, cash − ⌊cash/4⌋))`, reserve `min(5000, ⌊cash/5⌋)`.

```
beltRat seed 1 balanced stop 1 · ceres day 12 · cash 2015 · 13 eligible · 3 compared · 4 searches · 3 projections · 0.01 s
  line pick → vesta job Iron Ore 1356 cr (forecast 1356) 47 d, spend 220  then → ceres job Machinery 1012 cr 45 d (15 eligible)  = 2368 cr 92 d 25.7 cr/d
  #4        → vesta job Water 919 cr (forecast 919) 47 d, spend 93      then → ceres job Machinery 1012 cr 45 d (15 eligible)  = 1931 cr 92 d 21.0 cr/d
  verdict: line pick is best by two-leg net; line pick is best by cr/day
```

`#n` is the departure's place in the line's own ranking. Leg one shows the projected net after service, the line's forecast and the time from now to landing, including any wait. Its spend includes goods, propellant and service. Leg two is the line's own pick at that landing. The total adds both nets and both durations. A summary at the end counts how often the line's pick was also best by two-leg net and by credits per day, missing second legs, searches, projections and time.

In code, call `GameTransferPlanner.standingLookahead(_:from:catalog:candidates:board:)`. `line.trips` counts this departure and later ones.

## What it compares

- **Leg one.** The departures come from `standingDepartures`, with the same budget, service, cap, cash reserve, fuel reserve, floor, approved work and tie breaks as the live line. The report keeps one per destination and load, using its best-ranked burn. Each candidate is projected with `project`, the walk orders fly. The projected spend, including service, must equal the quoted spend. It must also be within the cap and keep the cash reserve, and the landing wallet must equal the starting cash minus spend plus receipt proceeds. A candidate that would wait to depart, cannot be projected or fails these checks is listed as skipped. The projection always sells a spot load. If its bids fall below the line's sale floor, the comparison does what the line would do: it keeps the cargo aboard, credits no sale and stops. As on the live receipt, the kept cargo counts at cost: no proceeds, and its purchase is not charged against the net.
- **Leg two.** At the projected landing, `standingDepartures` runs again on a public version of the dock, with the remaining wallet, the worn hull, any service and both reserves. Only forecasts are used; leg two is never projected. A two-port line must return to its other port. Open routing can choose any port, but only from where the ship landed. There is no free repositioning.
- **Endings.** Leg two can be **next** (a departure), **trip limit**, **cash target** (checked before trip count, as the line does), **missing** or **stops**. A missing leg means nothing eligible was found or everything fell below the floor. The line would check again for up to its `waitDays`, then stop. The comparison counts that whole wait at no earnings. **Stops** means the landing would stop the line: bids fell below the sale floor, the settlement fell below the net floor, cargo stayed aboard or a start check failed.

## Public information only

The first projection already uses `known.stories = []`: no unpublished Wire edition, campaign letter, reserved MCP commission or Game Master issue is published on the way. Markets move only by recovery and news published now. The landing would still post two things drawn from the world seed. Leg two replaces both:

| Seed-drawn at the landing | Used instead |
| --- | --- |
| Freight board, priced in that date's carrier season | `--board conservative` (default): post the arrival port's lanes from the projected markets with demand pricing off. Reprice each market-rate buyer from the captain's own recent deliveries and runs, in the lowest-paying season the catalog's rules can draw on that date. The season comes from the public calendar alone, never the seed. The opening season (`seasonDays` from the license) is always calm. Later, the candidates are the seasons with a non-zero chance, plus calm when some chance is left unassigned. For specialist work, rivals are replaced by calm, because they can never take it. A season whose modifier is 0% posts as calm. With the default rules this is rival carriers (−12%) for ordinary work and calm for specialists. With both chances at 0‰ it is calm whatever `rivalPercent` says. With a certain shortage it is the shortage. The price comes from the game's one pricing rule in `FreightDemand.swift`, with this season as its only input. Live posting and the reload check still use the drawn season, and their results are unchanged. `--board none`: no board work at all. |
| Passenger parties for a later shift | None. Parties count only if the landing falls within the shift published now. The summary column "No published parties" counts landings outside that shift. |

The only seed-drawn data the comparison reads is what the game has already published: the board at the current dock and, within the current shift, the passenger parties on every gate. Tests keep the same public snapshot and change the world seed, which drives later carrier seasons, or the Wire calendar's seed, which drives later editions. Each test first shows the hidden future really differs: the raw landing ranks different work, or the next edition's headline changes. It then requires identical results for both boards. Under custom demand rules, tests check several hidden seeds against what each one actually posts: the estimate never pays more, it equals the draw when only one season is possible (both off, a certain shortage, certain rivals), and an unreachable or 0% rival cut never moves it.

## Bounds and cost

Each candidate makes one projection and at most one search at its landing. With the cap of 4 candidates (`LookaheadLimits`), a comparison makes at most 5 searches and 4 projections. Measured on an Apple silicon Mac with `-c release`:

| Run | Samples | Searches / projections | Mean / max per comparison | Whole report |
| --- | --- | --- | --- | --- |
| `--lookahead` | 36 | 144 / 108 | 0.03 / 0.04 s | 1.2 s |
| `--line ceres,vesta --stops 6` | 72 | 288 / 216 | 0.01 / 0.01 s | 0.6 s |
| `--board none --stops 6` | 72 | 288 / 216 | 0.02 / 0.04 s | 2.3 s |
| 4 seeds × 3 priorities, `--stops 6 --candidates 4` | 432 | 2160 / 1728 | 0.04 / 0.11 s | 19.8 s |
| `--line ceres,mars`, 4 seeds × 2 priorities, `--stops 12 --candidates 1` | 476 | 900 / 444 | 0.00 / 0.06 s | 3.6 s |

The whole report includes flying the measured lines. Times roughly triple when other work loads the machine.

In that last run, the line's own pick was best by two-leg net in 225 of 432 samples and best by credits per day in 366. Every sample had a second leg, because mixed lines always found a spot load. No candidate was skipped or stopped. On the Ceres–Mars line, 28 of 48 runs ended while waiting for a departure that never cleared the floor (24 after stop 8, 4 after stop 11). Each such dock was sampled once, with leg 2 missing or nothing compared, and nothing after it.

## Limits

- It is an estimate. Leg two is a forecast. It is never flown, signed or checked against a later board refresh. A later carrier season, a new Wire story, a new passenger shift or a competing captain can change the actual next leg.
- The conservative board is a lower bound on season pay under the catalog's current rules, not on everything else. Projected markets can still differ from the real dock.
- Two legs only, with no waits before leg one (a line leaves now) or permitted waits searched at leg two. Leg two is the line's own pick, not the best combination.
- The report flies the standard mixed line from Ceres, either open or fixed with `--line`. It cannot choose `freight` or `passengers` work. `StandingLookaheadTests` covers missing second legs, service on both legs and fixed lines. A test shocks the buyer after the line buys. It shows that the refused spot sale keeps the cargo aboard and stops the line, with the same net and cash as the live order on a line without service. The test calls the landing rule directly, not through a whole comparison. The other two stops (cargo left aboard, settlement below the net floor) have no forcing test.
- The survey measures opportunities at each stop along a fixed baseline. To see whether they paid off over a whole run, [replay the same opening](REPLAY.md#one-lap-with-the-pipit) twice, adding `"weighsNextLeg": true` to one set of standing terms. Compare the time flown, landings, net and reason for stopping.

Tests: `swift test --package-path Packages/SpaceTraderKit --filter "StandingLookaheadTests|LookaheadSurveyTests"`. The report tests cover the `spot` refusal, the exact header terms and the measured line. They check that each sampled stop is the line's own reconciled landing, and that a landing which keeps its cargo ends the measurement.
