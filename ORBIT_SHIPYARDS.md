# Shipyards, new designs and factory closures

In **System Wire → books → Story packs**, you can change the fleet for this career. Each pack is optional. **Install pack** commits its schedule and drawings to the save. In **Wire → Yards**, pick a bulletin to see the dates, prices, parts and service provider. An agent can rehearse the same changes without installing them.

| Pack | What to try | Availability |
| --- | --- | --- |
| [Last of the Line](#try-the-change) | Compare a new Caravel Reach against a lease return. | Mac beta.12 onward |
| [The copper fin](#the-copper-fin) | Fly a new builder’s first clipper with a licensed drive and a rack that hangs from the keel. | Mac beta.13 onward |
| [The last shift](#the-last-shift) | Watch Meridian give up Mars, close its factories and transfer parts. | Mac beta.13 onward |

## The copper fin

[Northlight Works](Packages/SpaceTraderKit/Sources/GameContent/Resources/Northlight.json) opens at Ceres and Venus 120 game days after approval. Its **Vesper** costs 25,750 cr. This 42 m clipper carries one guest and 16 units, qualifies for the Swift's certified work and has a 102-unit tank. The same first-purchase requirement applies. It takes 25 paid trips to unlock the dealer. The launch itself gives the captain no cash or ship.

Open **Ship plans → Builds** for nine configurations. Longwing replaces the aft service bay with range bottles. The freight rack sits between the landing stands and adds two panniers. Together they provide 24 hold and 106 tank. Open **Cutaway** to follow the passage from the watch bunks to the flight deck. Both systems are licensed from Kite. The clipper uses the courier cabin sound preset.

## The last shift

[The last shift](Packages/SpaceTraderKit/Sources/GameContent/Resources/MeridianClosure.json) announces a regional withdrawal and full closure. Try it alone or after **Last of the Line**. If you want both on the same dates, approve the series first. Approval dates use the current clock.

- **Day 180 after approval.** The Mars counter stops selling new Meridian ships. A Mule is still available at Earth–Luna. Mars keeps used stock. Outer Rail Cooperative takes on affected parts at Ceres and Callisto.
- **Day 1,460.** Every remaining Meridian counter closes. The Cicada, Mule, Caravel and any Reach in production stop taking new orders. Hull appraisals fall to the retired rate. Ordinary and fitted used listings remain, subject to stock rotation. A new design or successor needs 900 days in service before its first generated used listing. A traded ship can appear immediately.
- **After the last sale.** The service provider sends parts to every dock for overhauls at a 15% premium. New fittings come from the listed suppliers or your local locker. A prior agreement for a specific model still wins. For example, the Callisto Rebuild Co-op takes over the original Caravel early if Meridian closes before the normal handover. Outer Rail handles the Reach.

Purchases settle immediately. An unconfirmed quote can expire at a withdrawal, closure or price change. No paid ship is repossessed. Approved orders and signed jobs keep their cargo, terms and equipment through the transition. An independent market shock can still interrupt a scheduled trade on its usual rules.

## Last of the Line

Meridian Freight is taking final orders for the Caravel. Its replacement, the **Caravel Reach**, carries the same 76 units of cargo. A revised fuel feed and drive raise tank capacity from 116 to 124 and drive rating from 168 to 180. A captain can pay 150,000 cr for a new Reach, keep working the original, or buy a retired hull that already has a builder system installed.

## Try the change

In a career, choose **System Wire → books → Story packs → Last of the Line**. Review the terms before choosing **Install pack**. The dates become permanent for that career on approval. Without this pack or another approved launch, the factory catalog stays as it was.

For a quick trial, open the [temporary Mac captain](BUILDING.md#shipyard-playtest) and select **Last of the Line**. Each Caravel phase restarts a separate copy at Earth–Luna. You command *Second Shift*, a used Caravel with a Relay and an auxiliary tank. The captain has already completed two deliveries. The preview opens **Wire → Yards**. Choose a green price to inspect that exact used ship, the **Lease** button for a fitted original, or **View new Caravel Reach** to order the replacement. Check **History** and **Route check** before buying.

| Days since approval | Change | What a captain can do |
| --- | --- | --- |
| 0 | Meridian announces the Reach. | Test routes on the prototype. The original stays in production at 142,000 cr. |
| 180 | Both models sell at Venus and Earth–Luna. | Order either one. Original hull valuations drop by 7,100 cr. |
| 1,080 | Factory sales of the original end. | Look for a second listing with a fitted builder system. The original's total markdown is now 17,040 cr. Meridian still supplies service. |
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

The new hull ID is `hull.series.<namespace>`. A later revision may repeat the same filing or omit it when adding other stories. It cannot change a filed model or restart its schedule. Disabling future stories retains the launch.

## Read the trial

The result in `stories[].shipLaunch` compares departures from each dealer at launch, midway through the observation period and at its end. Each pair starts with a full tank and 20,000 cr for operations. Both ships fly the original's recommended profitable loads. The simulator uses real prices, fuel, handling costs, timetables and return funding.

- `crossings` reports the payload, passenger count, burn, duration, fuel, net and whether a return can be funded. `originalWithDrive` and `withDrive` repeat the load with a compatible fuel-saving system when possible. `upgradeCost` includes first installation.
- `rangeChecks` tests a full hold on Economy to every other port, including runs the original cannot make. Each check uses the sampled departure without waiting for a better alignment. It tests physical range independently of local stock.
- `premiumRecoveryTrips` rounds up the list premium divided by mean additional voyage net. It is omitted if the sample has no positive saving. It excludes depreciation, maintenance, equipment purchases and opportunities the older ship cannot reach.
- The used and service examples hold condition at 75% so the impact of the schedule is visible.

In the original six-port test before Vesta the Reach made **19 of 30** full-load departures immediately, up from **15**. All 12 matched jobs paid a profit and funded a return. The average saving was about **99 cr** per trip, giving **81 trips** to earn back the 8,000 cr premium. The same original's used price fell from 114,810 to 99,450 cr. A different career or launch date can give different results.

## Propose a builder change

First check `tools/list` for `builderChange`. Use one shipyard filing per pack. Start with the [complete example](Packages/SpaceTraderKit/Sources/GameContent/Resources/MeridianClosure.json). Read `get_universe.builders`, `builderChanges` and `hulls`. A model’s `territories` are its original network. `dealers` lists current factory sales, `usedPorts` describes the used network, and `parts` lists suppliers by system. Actual listed ships depend on the port and current rotation.

- Set `builder` to an exact name. Give a one-line `summary` of up to 280 characters, a different `serviceName` of up to 42 characters and one to four distinct `servicePorts`.
- Set `withdrawal.inDays` and `withdrawal.ports` for a subset of unsurrendered territories. Leave at least one remaining territory for the builder. A single model that loses its last counter can enter independent service earlier.
- Set `closeInDays` for complete closure. Include either change or both. Each offset is 1–36,500 whole days from approval. A closure must follow every withdrawal. The game rejects a second closure, duplicate territory or a change that leaves an approved launch with no dealer.
- Check `stories[].builderChange.comparisons` in `simulate_scenario`. Compare factory, used and parts coverage on each transition date, with and without the filing. Prices and service use the same stock example at 75% condition. An existing production agreement is present in both cases. Check `orders` if a route was active.

## Propose an original ship

Check for `shipDesign` in `tools/list`. Start with the [editable filing](ArtSource/Studies/Fleet/Art/vesper/filing.json) and the [exported pack](Packages/SpaceTraderKit/Sources/GameContent/Resources/Northlight.json). Only the exported pack has all the data needed for validation. Each public hull includes `metres`, `plating`, `cabin`, `capabilities`, `burns`, `localServiceOnly` and any `reservedBay`. Use these facts when choosing a comparable hull. Use the [art workflow](ArtSource/Studies/Fleet/README.md#export-one-wire-design) to keep the frame, equipment, room camera and dock contacts aligned.

| Field in `shipDesign` | Meaning and limits |
| --- | --- |
| `name`, `role`, `summary` | Distinct registered model name up to 18 characters. Role up to 32 and summary up to 220. |
| `builder`, `charter` | Exact registered builder or a new name of up to 36 characters. Only the first design for a new builder includes `charter`. Write its construction language in `signature`, up to 240 characters, and use a factory name for `licensedFrom`. Future designs from that yard inherit the licence. |
| `classHull` | Use a factory hull marked `designClass`. Tier, burn profiles, specialized bay, job qualifications, passenger service area and handling family carry over. Imported ships cannot become benchmarks for compounding improvements. |
| `hold`, `tank`, `seats` | Keep hold within 20% and tank within 10% of the class. Keep the same seats and enough space for any dedicated bay after fitting a utility. |
| `dryMass`, `driveRating`, `price` | Stay within 10% for mass and drive. Charge 100–125% of class list. Higher fitted capacity, tank or drive per unit of mass require a premium. Check the [price calculation](Packages/SpaceTraderKit/Sources/GameCore/NewShipDesign.swift) and validate each edit. |
| `dealers`, `launchInDays` | Choose one to three different stations. Open 1–3,650 days after approval. All opening ports must still have a franchise on that date. |
| `plating`, `cabin` | Pick a plating material. Choose an optional [sound preset](ArtSource/Audio/CONTENT.md) or inherit the class cabin. No generated audio file is required. |
| `drawing` | Reference exterior and assembly PNGs in `assets`. Supply a scale, four fitting tiles, a deck tile, 3–12 room views, loading and fuel contacts, 2–4 supports and dock framing. Coordinates start at the top left of the final image. |

The hull ID is `hull.design.<namespace>`. A future series can inherit the approved drawing and licence after sales open. Its own ID is separate. Approved art and specifications stay pinned through updates, even when another story in the pack changes. Keep all art in the JSON. The game reads no external filenames or URLs.

The game checks both PNGs, registration, geometry, solid contact on both sides of every mounting point, hatch and fuel clearance, and collisions between simultaneously fitted parts. It also tests the stock ship and all eight refits against ordinary warehouse targets. A new design needs a stock flight with a funded profitable return, a loaded departure from each opening port and at least one loaded route per fitting combination. Restore reuses the approved schedule. A later shortage cannot make a registered ship disappear.

In `stories[].shipDesign`, compare `reference` against `builds`. Stock is first. The trial samples each active dealer at opening, halfway through `observeDays` and at the end. It uses the same dates and a 20,000 cr operating budget. Unlike the series trial, each configuration can select its best available work. Inspect `departures` for `fullLoadPorts`, chosen destination, time, fuel, net per flight day and `canReturn`. `meanNet` averages profitable departures with a funded return. `tripsToFundFit` divides fitting cost by stock mean net, rounded up. It estimates how long it takes to buy a fitting. Payback depends on the incremental earnings once fitted.

## Reproduce the checks

```sh
swift test --package-path Packages/SpaceTraderKit --filter 'ShipProductionTests|ShipMarketTests|NewShipDesignTests'
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --builders
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --shipyards
python3 script/check_orbit_mcp.py
```

The career survey starts three Dockworkers on seeds 1, 31 and 999. Each earns a Mule, then the game branches from that same moment. Two branches retain the original market. Three approve the launch. Each captain keeps 8,000 cr on buying a medium and 12,000 cr on trading up to a new Gantry. The survey checks jobs and passenger demand at Earth–Luna on the retirement date. It measures net per flight day aboard the medium, reports workshop service separately and checks the cash ledger after purchase.

### Trading up to a Gantry

These are beta 23 medians for the nine-port network with a 1,000,000 cr Gantry and [live freight rates](ECONOMY_PLAN.md#competing-for-public-freight). Captains bought the Mule on paid trip 25 or 26. Each column is a separate median. The final column uses each captain’s actual total.

| Medium purchased | Trips in Mule | Trips in medium | Medium net per flight day | Total trips to Gantry |
| --- | ---: | ---: | ---: | ---: |
| Original market, new Caravel | 53 | 202 | 39.02 cr | 281 |
| Original market, used Caravel | 46 | 208 | 37.81 cr | 279 |
| New Reach | 55 | 197 | 41.39 cr | 277 |
| Retired Caravel | 37 | 216 | 39.17 cr | 279 |
| Fitted lease return | 37 | 256 | 26.58 cr | 322 |

In these three worlds, the median buyer of a retired Caravel left the Mule 16 flights sooner than a new Caravel buyer. By the time they bought the Gantry, the difference was down to two flights. Lease captains kept the supplied builder system. Their medium stage took 196–259 paid trips, with a median of 41 more trips overall than buying a new Caravel. Compare the equipment, condition and repair estimate with the work you plan to fly. All 15 captains purchased the Gantry with the required reserve. Posted work and seat demand matched across the five branches for each seed.

The extended [network tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/HullNetworkTests.swift) cover all 15 factory ships, the Reach and Vesper. [Emergency recovery](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/RecoveryNetworkTests.swift) checks a captain with an empty tank and wallet at every station across dealer exits, closures and launches. The [design tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ShipMarketTests.swift) exercise all factory class definitions with a synthetic drawing fixture. Each real release still needs its own visual review.

### A new maker and a failing one

The `--builders` survey starts **Under My Own Name** on seeds 1, 31 and 999. The same strategy buys a small ship and then trades toward a Caravel, keeping at least 8,000 cr to operate. It installs both parts as soon as the budget, fittings and route permit. Captains bought their first ship on paid trip 25 or 26. Each column gives the median of three careers.

| First ship → Caravel | More paid trips | Trips with both parts | Net per flight day | Service spent | Caravel price | Cash left |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Swift → new | 79 | 78 | 81.06 cr | 3,114 | 142,000 | 9,788 |
| Vesper → new | 77 | 75 | 70.25 cr | 3,181 | 142,000 | 8,986 |
| Mule → new | 56 | 55 | 24.88 cr | 1,038 | 142,000 | 12,681 |
| Mule → used | 50 | 49 | 25.72 cr | 1,038 | 127,176 | 13,807 |
| Mule → used after closure | 45 | 44 | 25.04 cr | 1,194 | 110,084 | 9,850 |

The faster packets earned more per flight day and took more trips. All three closure careers bought after Meridian’s final sale. Their median service bill rose by 156 cr, while a used medium became affordable five trips earlier. The withdrawal did not change published work or passenger demand at the same Earth–Luna snapshot. These are small matched samples. Real results depend on which jobs the captain takes, how long they wait and which used listings they find.
