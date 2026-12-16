# Ship progression

**A courier makes more decisions. A freighter makes more credits per departure.** The class describes how a ship earns its keep. The tier describes its purchase price and the expense of outfitting it. A Swift and a Mule cost about the same, but suit different players.

## Buying the next ship

Browse the [thirteen ships and their dealers](SHIPS_AND_STARLINERS.md#where-to-buy) from the start. A licensed captain needs **25 paid trips** to make a first purchase, new or used. A signed delivery, a paid cabin flight, a paid return from a Belt claim, or the first sale of cargo carried into port can earn one trip. Splitting a sale, mixing signed and spot cargo, repositioning empty, taking a Starliner or accepting rescue work cannot add another trip.

The yard checks the quote, license and captain’s funds on both new and secondhand purchases. You can save past a tier, buy used, keep the old ship in port or trade it in locally. A fully equipped ship can carry larger orders, cut its fuel bill or both. That extra income generally makes the next ship affordable sooner. The yard never inspects the mounts to decide whether a captain qualifies.

| Purchase | New list price | Target trips on previous ship | Measured median | Observed range | Median lifetime trips | Cash to keep |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Small · Mule | 21,500 cr | 25 or more | 25 | 25–26 | 25 | 3,500 cr |
| Medium · Caravel | 142,000 cr | 50 | 52.5 | 46–59 | 77.5 | 8,000 cr |
| Large · Gantry | 425,000 cr | 100 | 95 | 90–102 | 173.5 | 12,000 cr |
| Epic · Massif | 1,610,000 cr | 200 | 211 | 177–217 | 382 | 20,000 cr |

The beta 16 survey follows 18 careers across six backgrounds and three seeds, buying new, taking a local trade-in and fitting both mounts as funds and parts allow. The last column is the minimum cash the **test captain** keeps after buying. A player can choose how much to set aside. Price, condition, the captain’s background and the cost of the next load all matter.

Reproduce this table with `--progression --worlds 3 --track freight`. Each column has its own median. The revised prices account for higher revenue from the new supply routes. In separate checks every one of the 99 contracts had a profitable flight, and all 576 early recommendations earned positive voyage net.

## Collecting and qualifying

Click your balance or press **⌘L**, then open **Career**. Track every registered model separately from ships physically in the hangar. One model counts once regardless of how many serials you own, repaint or sell. **Missing from hangar** includes former ships. Visit the yard from a model while docked. Existing ships stay usable. Upgrading an old save recovers your starter, your hangar and any former model still on a dealer's trade-in lot. Older sales with no surviving record cannot be identified.

**Save for** sets one target per captain, also available in the dealer's description. It tracks the captain's new price, or the cheapest listed example for a retired model, plus working cash. Prices can move. No trade credit, stored equipment or future cargo revenue is assumed. A new or used purchase of that model clears the target. You can change it at any time. Net worth includes liquid credits, hull trade-in values at their actual condition and cargo at cost.

In **Orders → Standing**, optionally pause at the displayed cash amount. The stop applies after the actual sale or contract payment, before another departure. The approved threshold stays fixed even if the price or your target changes. You retain control of the purchase and may still need to train or reach a dealer.

| License | Lifetime paid trips |
| --- | ---: |
| First purchase, including small craft | 25 |
| Medium | 40 |
| Large | 100 |
| Epic | 200 |

These are cumulative **minimums**. The prices usually make a ship affordable later, as in the freight survey above. Qualify on any class of ship. The yard has no exam fee or compulsory intermediate purchase.

| Endorsement | How to qualify | Unlocks |
| --- | --- | --- |
| Bulk ore | Any combination of three paid Belt returns and completed ore contracts | Massif and derivatives |
| Tank service | Three propellant cell contracts, including small orders such as Tug handover | Sounding and derivatives |
| Passenger line | Three paid public cabin flights, even with just one seat | Manta and derivatives |

Training counts from the first paid trip, including earlier careers. Read a qualifying job's terms for progress. A cabin charter sold as part of a freight job counts as freight. Spot sales earn paid trips but carry no specialist contract credit. Gain each endorsement once. New series and licensed designs inherit their class requirements. The game never grounds a ship that was already yours.

## Earlier balance studies

The comparisons below use the seven-good economy before Arcadia Lithography and the beta 16 price changes. They record how fitting and different jobs affected a career under the previous rules. Use the table above for current purchase timing.

### How much do upgrades help?

| Buying and fitting strategy | To Mule | To Caravel | To Gantry | To Massif | Total to Massif |
| --- | ---: | ---: | ---: | ---: | ---: |
| Both mounts, new | 25.5 | 52.5 | 104 | 201 | 383 |
| Builder mount only, new | 26 | 89 | 134 | 311 | 559.5 |
| Factory equipment, new | 26 | 94 | 160 | 378 | 658 |
| Both mounts, used | 25.5 | 45 | 92 | 181 | 345 |

Each column is a separate median in paid trips. The first purchase takes about the same number of trips in all four groups. Larger jobs open up as a captain fits more cargo gear. Equipping both mounts saved 275 trips to a new Massif compared with flying each ship stock. These captains store removed parts in the local locker. Players can also sell a ship with its equipment attached. Rigging is a one-time expense per mount on that particular ship. See [workshop pricing](SHIPS_AND_STARLINERS.md#builder-systems).

### Why the factory takes bulk loads

Opening [Lantern Toolworks](ORBIT_SETTLEMENTS.md#when-to-bring-a-freighter) retires three machinery runs, including the 60-unit Tunnel pumps order. When only the smaller replacement jobs were available, the median steps to Caravel, Gantry and Massif took 68, 110 and 233 paid trips across the same 60 careers. A captain could help fund the plant before buying a Mule and then miss out on the larger job. A full crew now puts the extra hold to work again with 60 units of food from Mars and 124-unit loads between Ceres and Callisto. The table above includes those contracts. Half shifts leave the smaller orders in place.

### Swift or Mule?

The Swift costs 23,500 cr. It sells speed to priority mail clients and can take a guest with luggage. The Mule makes room for larger mixed loads. Both captains traded in for the same new Caravel, equipped both mounts as they went and reserved at least 8,000 cr at the end.

| From the small ship to the Caravel | Swift | Mule |
| --- | ---: | ---: |
| Paid trips | 97 | 52.5 |
| Cash earned per trip after running costs, refits and service | 1,163 cr | 2,200 cr |
| Game days per paid trip | 14.5 | 93.6 |
| Game days to the Caravel | 1,488 | 4,770 |

The Swift reaches the same purchase in about 25 minutes of travel at ×1. The Mule takes about 80 minutes and asks for far fewer departures. This assumes the next load leaves promptly. A longer flight is an advantage for a captain who checks the game between other activities.

Across the full fitted freight career the median was 38,850 game days, about 10 hours and 48 minutes of travel at ×1. Time browsing at a quiet dock passes at real time. The simulation spans roughly 106 game years, a consideration for future character ages and recurring customers. Keep story timing and elapsed flight time in view when extending the map.

## When a model goes out of production

The baseline careers include both workshop bids and no optional shipyard bulletins. The [shipyard survey](ORBIT_SHIPYARDS.md#reproduce-the-checks) branches at the first Mule purchase and compares a new Reach, a retired Caravel and a fitted lease return against the old market. Lower secondhand prices can bring a medium ship within reach sooner. Lower trade credit and higher upkeep matter on the way to a Gantry.

## Can every hull earn a living?

Each setup flew 100 consecutive legs in each of nine worlds, starting at a local dealer with a full tank and 20,000 cr for operating expenses. Markets and wear carry over. Each figure is the median of nine run averages. The fitted setup uses a freight rack and the builder system with the most extra hold, then the best fuel saving.

| Hull | Stock net per trip | Fitted net per trip | Fitted days per trip | Fitted net per game day |
| --- | ---: | ---: | ---: | ---: |
| Pipit | 788 | 999 | 14.6 | 68.4 |
| Cicada | 979 | 1,017 | 65.1 | 15.7 |
| Petrel | 785 | 994 | 71.0 | 13.9 |
| Swift | 826 | 1,139 | 13.3 | 85.6 |
| Mule | 1,004 | 1,789 | 80.6 | 21.8 |
| Tern | 1,316 | 1,368 | 14.6 | 95.1 |
| Skiff | 1,303 | 1,822 | 20.5 | 88.9 |
| Yoke | 2,695 | 4,148 | 99.3 | 42.1 |
| Caravel | 1,825 | 3,012 | 85.0 | 35.3 |
| Manta | 2,113 | 2,181 | 23.6 | 94.2 |
| Sounding | 3,891 | 4,517 | 117.2 | 38.6 |
| Gantry | 3,123 | 5,718 | 115.6 | 49.4 |
| Massif | 10,206 | 12,220 | 215.0 | 55.2 |

All 234 runs finished with positive voyage net. Of 23,400 individual legs, 16 broke even or lost money. Net is in credits after cargo cost, fuel at replacement value and fees. This test isolates trading income with the equipment already aboard and no workshop visits. The purchase tests above include cash spent on fitting and service. A well-paid outgoing load still needs a viable return.

## Passenger service

At the [Cabin desk](SHIPS_AND_STARLINERS.md#run-a-passenger-service), compare leaving now with waiting for the next shift. Fares depend on the parties aboard and their connection times. The quote accounts for passenger and luggage weight, fuel at replacement cost and the wait at the gate.

### Under My Own Name

Nine seeded captains sold the spare machine, flew Jo Ibarra’s first charter and worked a Pipit until they could trade it for a new Tern at Venus with 3,500 cr to spare. Each reached the yard in **28 paid trips**. They then flew only passenger services, added Rime and a rack as funds allowed, serviced the ship at 55% condition or below, and saved for a Manta with at least 8,000 cr left.

| Getting to Callisto | Median additional paid flights | Range | Median game days including repositioning | Travel at ×1 |
| --- | ---: | ---: | ---: | ---: |
| Fly the empty Tern to the dealer and trade it in | 105 | 99–113 | 1,598 | 26 min 38 s |
| Park the Tern and ride a Starliner | 118 | 115–128 | 2,014 | 33 min 34 s |

The trade-in was worth a median 16,898 cr after wear. For captains who kept the shuttle, the median passenger count was 382, the median liner fare was 485 cr and the median cash left after purchase was 9,052 cr. Each captain then flew a profitable Manta service. A Tern captain makes about as many departures as a Swift captain. The 50-trip target above describes the fitted freight path.

### Living on fares

Each configuration flew 100 consecutive crossings in each of nine worlds, including thin returns, with service at 55% condition. Figures use totals across 900 legs, including waits in elapsed time. Voyage net excludes workshop bills. The table above uses the ordinary recommendations, including cargo, and the median of run averages.

| Ship | Occupancy | Waited for shift | Nonpositive legs | Net per trip | Days per trip | Net per day |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Tern | 80.6% | 561 | 4 | 1,291 | 15.0 | 86.2 |
| Tern with Rime and rack | 80.4% | 534 | 2 | 1,330 | 14.8 | 89.7 |
| Manta | 64.7% | 517 | 1 | 2,106 | 24.3 | 86.6 |
| Manta with Rime and rack | 67.8% | 621 | 2 | 2,199 | 23.2 | 94.9 |

Across 24 starting dates per eligible direction, 1,053 of 1,056 starts had a flight in range. Of 1,049 completed round trips, **1,040 made a profit**. All 192 return trips involving Vesta were profitable with waiting allowed. At 86 return gates across the network nobody could leave immediately. The relief shift can make the return worthwhile. Check Mercury’s fuel cost carefully.

On Venus–Earth-Luna, the Tern averaged 814 cr per leg over 18 days and the Swift made 556 over 16.9 days. On Callisto–Ceres the Manta averaged 2,257 cr over 29.9 days. Filling a stock Caravel on that same route was a poor trade. Only 12 of 24 round trips made money, averaging 92 cr per leg across all 24. Waiting for an efficient loaded crossing raised average elapsed time to 403 days per leg. A Caravel captain does much better following demand across the system.

## Reproducing the measurements

Run the [economy report](BUILDING.md#economy-report) with `--progression --worlds 10` for purchases and `--earnings` for sustained trading. Use `--passengers` for the matched routes, live services and nine careers above. [CareerSurvey.swift](Packages/SpaceTraderKit/Sources/EconomyReport/CareerSurvey.swift) uses the live quotes, recommendations and game commands. Use the same seeds and strategy when comparing catalog versions.

- **300 careers.** Six origins, ten world seeds and five strategies. Four strategies follow the full freight path. The courier comparison stops at the Caravel. All 300 completed their routes, making 1,080 purchases on 124,329 paid trips.
- **Starting out.** Sign the license, sell the spare, fly the dispatch and keep 1,150 cr on hand when fitting the starter. Buy parts incrementally. Service at or below 55% condition when the reserve allows.
- **Choosing work.** Take the first profitable recommendation. When a purchase is in reach, prefer a direct load to a dealer. Poor markets can force a weak repositioning trip or sponsored passage. Settle sales against actual bids, including intervening events.
- **Interpreting changes.** Compare income per flight and per game day. Track purchases after trade credit, cash remaining, individual losses and failed returns. An exceptional spot price can move one career well ahead of the median. Retest all five strategies whenever a new ship, contract or source of repeatable income lands.

## Next hulls

The current catalog has thirteen ships. These are design proposals. Build a paying route for each new hull and measure both directions before commissioning its art.

| Role | Initial dealer | Hold | Paying guests | Flight and work |
| --- | --- | ---: | ---: | --- |
| **Express courier** · medium | Kite at Earth-Luna | 12–18 | 1–2 | Superfast priority post, urgent passengers and small consignments. Its second seat and full vault should compete for space. |
| **Heavy freighter** · large | Meridian at Mars | 140–180 | 0 | A larger enclosed hold for several buyers, slower than a Caravel. Take mixed industrial and perishable loads that a dedicated ore carrier cannot fit. |
| **Deep-range packet** · epic | Kite at a future outer port | 20–28 | 2 | Sparse high-value documents and private charters over very long distances. A different route to the top tier for captains who enjoy short, frequent decisions. |

Keep the builders recognizable. Kite uses swept, compact hulls. Pelagic uses ivory pressure hulls, sea-green collars and dark drive assemblies. Meridian has enclosed freight decks. Caldera keeps its exposed frames, cargo pods and ore bins. Assign a dealer where a captain can afford a first load and fly a working return. Leave room for unequal catalogs.

### Large upgrades

Keep the two existing mounts until there is a clear use for another. Price a future solar sail against the fuel it would save over a long working life. Show savings per route, break-even trips and any loss of cargo space before purchase. A sail should help a captain who keeps flying that ship. No permanent income multiplier or automatic sale profit.

### When to expand

Watch occupancy and thin returns on the two passenger ships before adding more seats. A new port in the Belt or beyond Callisto can justify the deep-range packet. Add the heavy freighter only after multi-buyer contracts let it make a living alongside the Gantry and Massif. Continue with one active captain, with additional ships parked until the [hired captain milestone](ROADMAP.md#6-first-hired-captain).
