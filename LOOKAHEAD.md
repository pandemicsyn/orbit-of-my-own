# Test the next leg

A developer-only comparison for [beta 24 #4](ROADMAP.md#beta-24--trading-and-simulation-architecture). It shows the departure a standing line would take now. It then compares a few other departures by the work each would leave at the next port. Live orders, the app, saves and MCP never call it. A line still flies the first result of `standingDepartures`.

## Run it

```sh
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --lookahead
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --lookahead --line ceres,vesta --stops 6
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --lookahead --seeds 1,17,31,104 \
    --priorities balanced,daily,perTrip --stops 6 --candidates 4 --board none
```

Each run signs the same opening as `--routes` and approves the same standard line for 12 trips. The defaults are open routing, worlds 1 and 104, all six backgrounds and the balanced priority. At each of the first `--stops` docks (1–12, default 3), the report compares the line's first `--candidates` departures (1–4, default 3). The measured line keeps flying its own pick. Each later stop uses a copy of that landing with no orders and the hold sold. `--line`, `--seeds`, `--origins`, `--priorities` and `--demand` work as they do for `--routes`.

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
| Freight board, priced in that date's carrier season | `--board conservative` (default): post the arrival port's lanes from the projected markets with demand pricing off. Reprice each market-rate buyer from the captain's own recent deliveries and runs, with the worst published season (rival carriers, −12%) after the always-calm opening season. Specialist work is never taken by rivals. `--board none`: no board work at all. |
| Passenger parties for a later shift | None. Parties count only if the landing falls within the shift published now. The summary column "No published parties" counts landings outside that shift. |

The only seed-drawn data the comparison reads is what the game has already published: the board at the current dock and, within the current shift, the passenger parties on every gate. Tests keep the same public snapshot and change the world seed, which drives later carrier seasons, or the Wire calendar's seed, which drives later editions. Each test first shows the hidden future really differs: the raw landing ranks different work, or the next edition's headline changes. It then requires identical results for both boards.

## Bounds and cost

Each candidate makes one projection and at most one search at its landing. With the cap of 4 candidates (`LookaheadLimits`), a comparison makes at most 5 searches and 4 projections. Measured on an Apple silicon Mac with `-c release`:

| Run | Samples | Searches / projections | Mean / max per comparison | Whole report |
| --- | --- | --- | --- | --- |
| `--lookahead` | 36 | 144 / 108 | 0.03 / 0.04 s | 1.3 s |
| `--line ceres,vesta --stops 6` | 72 | 288 / 216 | 0.01 / 0.01 s | 0.6 s |
| `--board none --stops 6` | 72 | 288 / 216 | 0.03 / 0.10 s | 2.5 s |
| 4 seeds × 3 priorities, `--stops 6 --candidates 4` | 432 | 2160 / 1728 | 0.04 / 0.15 s | 20.1 s |

The whole report includes flying the measured lines. Times roughly triple when other work loads the machine.

In that last run, the line's own pick was best by two-leg net in 225 of 432 samples and best by credits per day in 366. Every sample had a second leg, because mixed lines always found a spot load. No candidate was skipped or stopped.

## Limits

- It is an estimate. Leg two is a forecast. It is never flown, signed or checked against a later board refresh. A later carrier season, a new Wire story, a new passenger shift or a competing captain can change the actual next leg.
- The conservative board is a lower bound on season pay, not on everything else. Projected markets can still differ from the real dock.
- Two legs only, with no waits before leg one (a line leaves now) or permitted waits searched at leg two. Leg two is the line's own pick, not the best combination.
- The report flies the standard mixed line from Ceres, either open or fixed with `--line`. It cannot choose `freight` or `passengers` work. `StandingLookaheadTests` covers missing second legs, service on both legs and fixed lines. A spot sale refused below the floor is handled but has no test that forces it.
- Nothing here changes live ranking, strategy, authority or saves. Using it for routing is part of the beta 25 strategy pass.

Tests: `swift test --package-path Packages/SpaceTraderKit --filter StandingLookaheadTests`.
