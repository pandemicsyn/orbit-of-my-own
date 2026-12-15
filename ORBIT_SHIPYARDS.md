# Last of the Line

Meridian Freight is taking final orders for the Caravel. Its replacement, the **Caravel Reach**, carries the same 76 units of cargo. A revised fuel feed and drive raise tank capacity from 116 to 124 and drive rating from 168 to 180. A captain can pay 136,000 cr for a new Reach, keep working the original, or buy a retired hull that already has a builder system installed.

## Try the change

In a career, choose **System Wire → books → Story packs → Last of the Line**. Review the terms before choosing **Install pack**. The dates become permanent for that career on approval. Without this pack or another approved launch, the factory catalog stays as it was.

For a quick trial, open the [temporary Mac captain](BUILDING.md#shipyard-playtest) and select **Last of the Line**. Each control restarts a separate copy at Earth–Luna. You command *Second Shift*, a used Caravel with a Relay and an auxiliary tank. The captain has already completed two deliveries. The preview opens **Wire → Yards**. Choose a green price to inspect that exact used ship, the **Lease** button for a fitted original, or **View new Caravel Reach** to order the replacement. Check **History** and **Route check** before buying.

| Days since approval | Change | What a captain can do |
| --- | --- | --- |
| 0 | Meridian announces the Reach. | Test routes on the prototype. The original stays in production at 128,000 cr. |
| 180 | Both models sell at Venus and Earth–Luna. | Order either one. Original hull valuations drop by 6,400 cr. |
| 1,080 | Factory sales of the original end. | Look for a second listing with a fitted builder system. The original's total markdown is now 15,360 cr. Meridian still supplies service. |
| 2,880 | Callisto Rebuild Co-op takes over support. | Buy parts and secondhand originals at Callisto too. An overhaul of the original costs 15% more, rounded up, at any port. |

The dates use the game clock. Pausing freezes the schedule. An offline return uses the same time limits as other business. A change of phase appears in the return report. The Wire keeps the dated record and points to the dealer. A quote that no longer matches the inventory or appraisal needs a fresh confirmation.

## What stays with the ship

A factory closure leaves the original's flight model, accepted work, cargo, paint, equipment, registration and log intact. The Reach uses the Caravel's pressure hull, cutaway, cabin sound and existing mounting points. Glacier paint distinguishes the new production run. It still qualifies for work approved for the Caravel.

A used ship's price starts with the current trade allowance and inspection spread. Its condition, included fuel, service quote and installed hardware are visible before purchase. Generated stock rotates every 900 game days. A successor enters the general secondhand pool after 900 days on sale. A captain can trade one in earlier.

- **Store parts here** keeps the removable parts in the local locker. The ship retains its prepared mounts.
- **Sell fitted** adds half the standard parts price to the trade allowance. The parts stay installed. The dealer includes three quarters of their standard price on resale.
- A port keeps the three most recent unsold trade-ins. Buying one back restores the same serial and history. **Title history** keeps the last eight transfers, including price and fit, independently of recent workshop entries.

## Propose a series through MCP

Use the [complete JSON example](Packages/SpaceTraderKit/Sources/GameContent/Resources/LastCaravel.json) with the existing [Wire tools](ORBIT_MCP.md#author-an-open-story). A pack can contain one optional `shipLaunch` alongside stories or campaigns. Use `"stories": []` if the launch stands alone.

1. Find a hull with `supportsVariant` in `get_universe.hulls`. Its builder, dealer region, tier, role, hold, reserved bays, seats, approved jobs, burns, drawings, refits and cabin sounds carry over.
2. Call `validate_content`, then `simulate_scenario`. Reuse the same `baselineId` for a revised draft. Game Master access is enough for these checks.
3. With World Builder access, send the pack to `install_content_pack`. The captain must approve the exact proposal in the game. The announcement date comes from that approval, even after a long review or a failed save.
4. Read `get_universe.shipyards` for the public dates in elapsed game seconds and the service agreement. The game runs the schedule locally. An agent can disconnect immediately.

| Field in `shipLaunch` | Accepted value |
| --- | --- |
| `baseHull` | Approved non-starter hull without a successor. One filing per original and per namespace. |
| `series`, `summary` | A suffix of up to 10 characters, a unique full name of up to 18 characters and a description of up to 220 characters. |
| `price` | Above the original list price, at most 15% higher. |
| `tank`, `driveRating` | Tank at least as large as the original. Drive rating strictly higher. Both increases capped at 10%. Use whole units. |
| `paint` | One of the game's liveries in the tool schema. |
| `launchInDays`, `overlapDays`, `serviceDays` | 1–3,650 days before launch, 90–7,300 days of overlapping production and 365–36,500 days of builder support after retirement. |
| `serviceName`, `servicePort` | Independent provider of up to 42 characters and a known station ID. |

The new hull ID is `hull.series.<namespace>`. A later revision may repeat the same filing or omit it when adding other stories. It cannot change a filed model or restart its schedule. Disabling future stories retains the launch. External ships with new artwork, builders or mount layouts are future work.

## Read the trial

The result in `stories[].shipLaunch` compares departures from each dealer at launch, midway through the observation period and at its end. Each pair starts with a full tank and 20,000 cr for operations. Both ships fly the original's recommended profitable loads. The simulator uses real prices, fuel, handling costs, timetables and return funding.

- `crossings` reports the payload, passenger count, burn, duration, fuel, net and whether a return can be funded. `originalWithDrive` and `withDrive` repeat the load with a compatible fuel-saving system when possible. `upgradeCost` includes first installation.
- `rangeChecks` tests a full hold on Economy to every other port, including runs the original cannot make. Each check uses the sampled departure without waiting for a better alignment. It tests physical range independently of local stock.
- `premiumRecoveryTrips` rounds up the list premium divided by mean additional voyage net. It is omitted if the sample has no positive saving. It excludes depreciation, maintenance, equipment purchases and opportunities the older ship cannot reach.
- The used and service examples hold condition at 75% so the impact of the schedule is visible.

In the standard six-port fixture the Reach made **19 of 30** full-load departures immediately, up from **15**. All 12 matched jobs paid a profit and funded a return. The average saving was about **99 cr** per trip, giving **81 trips** to earn back the 8,000 cr premium. The same original's used price fell from 114,810 to 99,450 cr. A different career or launch date can give different results.

## Reproduce the checks

```sh
swift test --package-path Packages/SpaceTraderKit --filter ShipProductionTests
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --shipyards
python3 script/check_orbit_mcp.py
```

The career survey starts three Dockworkers on seeds 1, 31 and 999. Each earns a Mule, then the game branches from that same moment. Two branches retain the original market. Three approve the launch. Each captain keeps 8,000 cr on buying a medium and 12,000 cr on trading up to a new Gantry. The survey checks jobs and passenger demand at Earth–Luna on the retirement date. It measures net per flight day aboard the medium, reports workshop service separately and checks the cash ledger after purchase.

### Observed progression

Medians across the three seeds follow. All captains bought their first Mule on paid trip 25. Compare each column independently. The final column uses each captain's actual total.

| Medium purchased | Trips in Mule | Trips in medium | Medium net per flight day | Total trips to Gantry |
| --- | ---: | ---: | ---: | ---: |
| Original market, new Caravel | 48 | 100 | 40.28 cr | 173 |
| Original market, used Caravel | 43 | 103 | 39.34 cr | 170 |
| New Reach | 52 | 101 | 41.51 cr | 178 |
| Retired Caravel | 36 | 108 | 39.93 cr | 169 |
| Fitted lease return | 37 | 122 | 33.95 cr | 184 |

The used original bought after retirement saved 12 trips to the medium compared with buying new in the original market. The gap narrowed to four trips at the Gantry. The lease captains kept the supplied builder system. Their medium stage took 99–144 paid trips. Compare the system, condition and repair estimate against the work you plan to fly. All 15 careers purchased the Gantry with the required reserve. Posted work and seat demand matched across all five branches for each seed. This is a small sample of one trading strategy.
