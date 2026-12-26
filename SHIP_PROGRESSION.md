# Ship progression

**A courier makes more decisions. A freighter makes more credits per departure.** The class describes how a ship earns its keep. The tier describes its purchase price and the expense of outfitting it. A Swift and a Mule cost about the same, but suit different players.

## Buying the next ship

Browse the [eighteen ships and their dealers](SHIPS_AND_STARLINERS.md#where-to-buy) from the start. A licensed captain needs **25 paid trips** to make a first purchase, new or used. A signed delivery, a paid cabin flight, a paid return from a Belt claim, or the first sale of cargo carried into port can earn one trip. Splitting a sale, mixing signed and spot cargo, repositioning empty, taking a Starliner or accepting rescue work cannot add another trip.

The yard checks the quote, license and captain’s funds on both new and secondhand purchases. You can save past a tier, buy used, keep the old ship in port or trade it in locally. A fully equipped ship can carry larger orders, cut its fuel bill or both. That extra income generally makes the next ship affordable sooner. The yard never inspects the mounts to decide whether a captain qualifies.

The first epic ship is a goal for **roughly 20 hours of play** with a mix of normal flights and fast-forward. There is no timer on a purchase. A captain can earn the money faster by taking shorter jobs, shopping used or running at higher speed. The license requirements below still apply.

The beta 23 trials use [live freight rates](ECONOMY_PLAN.md#competing-for-public-freight). Both test careers start in an issued ship, trade up to a Mule and then a Caravel, and fit both mounts as funds and parts allow. At that point the freight captain buys a Gantry and then a Massif. The gas captain buys a Narwhal and then a Leviathan. Each step trades in the previous hull at its actual condition. The captains keep at least 3,500 cr after a small purchase, 8,000 after a medium, 12,000 after a large and 20,000 after an epic. A player chooses their own reserve.

| New ship | List price | Trips on previous ship | Lifetime paid trips | Travel at ×1 | Mixed play |
| --- | ---: | ---: | ---: | ---: | ---: |
| Mule | 21,500 cr | 26 | 26 | 29 min | 23 min |
| Caravel | 142,000 cr | 50 | 75.5 | 1 h 52 min | 1 h 24 min |
| Gantry | 1,000,000 cr | 210 | 289 | 8 h 29 min | 6 h 03 min |
| Massif | 4,000,000 cr | 511.5 | 801.5 | 28 h 17 min | 19 h 33 min |
| Narwhal | 1,250,000 cr | 269 | 345 | 10 h 17 min | 7 h 21 min |
| Leviathan | 5,250,000 cr | 514.5 | 859 | 30 h 22 min | 20 h 58 min |

Each column is a median over six backgrounds in three worlds. Both time columns start when the captain signs the license. **Mixed play** uses five legs at ×1, two at ×4, two at ×10 and one at ×100 in each group of ten. The sequence rotates to avoid always accelerating the same direction. The report adds 15 real seconds per stop for decisions. This estimate leaves out time spent away at a dock. Standing orders can handle multiple stops without a decision, and Overnight and Long run use slower clocks.

In the 18 fitted freight careers, buying a new Massif took 18.2–20.3 hours of mixed play, including a median 16.2 hours in flight. The 18 gas careers reached a new Leviathan in 20.4–21.8 hours, including a median 17.3 hours in flight. The same strategies with fixed catalog rates took a median 20 h 18 min and 22 h 33 min respectively. To repeat these comparisons with the current catalog, run `--progression --worlds 3` with `--track freight` and `--track gas`.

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
| Tank service | Three propellant cell contracts, including small orders such as Tug handover | Sounding, Narwhal, Leviathan and their derivatives |
| Passenger line | Three paid public cabin flights, even with just one seat | Manta and derivatives |

Training counts from the first paid trip, including earlier careers. Read a qualifying job's terms for progress. A cabin charter sold as part of a freight job counts as freight. Spot sales earn paid trips but carry no specialist contract credit. Gain each endorsement once. New series and licensed designs inherit their class requirements. The game never grounds a ship that was already yours.

### Keeping all eighteen ships

[One continuous playthrough](Packages/SpaceTraderKit/Sources/EconomyReport/CollectionSurvey.swift) starts with a legacy Dockworker license in world 31. During one flight, news turns a projected 119 cr profit into a 1,556 cr loss. The captain buys a Massif on paid trip 771 and saves 14,931,500 cr for the remaining ships, travel and an operating reserve. Three public cabin flights earn the passenger endorsement. After 12 Starliner tickets and 1,850 paid trips the captain owns all 18 models at once, with 111,100 cr left.

A save during a Leviathan run reloads and finishes four paid legs between Titan and Neptune. All seventeen parked ships retain their locations, cargo, condition and fittings. Cash reaches 222,443 cr. Collecting every model leaves the next trade up to you.

### Starting a gas service

The [carrier trial](Packages/SpaceTraderKit/Sources/EconomyReport/OuterSurvey.swift) starts a stock ship at either end of the line in six worlds, from the opening delivery through 30,000 days later. It allows 20 freight legs, 45 days to wait, 28,000 cr per departure, automatic service, a 1,000 cr profit floor, four units of arrival fuel and 4,000 cr in reserve from a 20,000 cr opening wallet. All 24 runs completed. Figures are medians of the 12 runs per ship.

| Carrier | List price | Net per 20 flights | Game days | Net per day |
| --- | ---: | ---: | ---: | ---: |
| Narwhal | 1,250,000 cr | 211,580 cr | 3,844 | 55.66 cr |
| Leviathan | 5,250,000 cr | 459,628 cr | 6,714 | 68.12 cr |

The Narwhal covers the line sooner and costs less to put into service. The Leviathan can take seasonal loads beyond its smaller sibling's tank capacity. In both cases, review [the buyer and the return supply](SHIPS_AND_STARLINERS.md#haul-gas-between-titan-and-neptune). The dates, stock and work restrictions can change the outcome.

## Choosing a path

These comparisons follow the same six backgrounds and three seeds as the purchase table. Each strategy starts a separate career.

### How much do upgrades help?

| Buying and fitting strategy | To Mule | To Caravel | To Gantry | To Massif | Total paid trips | Mixed play |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Both mounts, new | 26 | 50 | 210 | 511.5 | 801.5 | 19 h 33 min |
| Builder mount only, new | 26 | 59.5 | 255.5 | 650.5 | 991 | 27 h 10 min |
| Factory equipment, new | 26 | 56 | 281 | 724 | 1,086.5 | 30 h 11 min |
| Both mounts, used | 26 | 41 | 184.5 | 455 | 705.5 | 17 h 14 min |

The first four columns after the strategy count paid trips on each ship before moving up. Each column is a separate median. The first purchase takes about the same number of trips in all four groups. Larger jobs open up as a captain fits more cargo gear. Equipping both mounts cut the median time to a new Massif by about 10 h 37 min compared with flying each ship stock. These captains store removed parts in the local locker. Players can also sell a ship with its equipment attached. Rigging is a one-time expense per mount on that particular ship. See [workshop pricing](SHIPS_AND_STARLINERS.md#builder-systems).

### Why the factory takes bulk loads

Opening [Lantern Toolworks](ORBIT_SETTLEMENTS.md#when-to-bring-a-freighter) retires three machinery runs, including the 60-unit Tunnel pumps order. In an earlier 60-career test with only the smaller replacement jobs available, the median steps to Caravel, Gantry and Massif took 68, 110 and 233 paid trips. A captain could help fund the plant before buying a Mule and then miss out on the larger job. A full crew now puts the extra hold to work again with 60 units of food from Mars and 124-unit loads between Ceres and Callisto. The table above includes those contracts. Half shifts leave the smaller orders in place.

### Swift or Mule?

The Swift costs 23,500 cr. It sells speed to priority mail clients and can take a guest with luggage. The Mule makes room for larger mixed loads. Both captains traded in for the same new Caravel, equipped both mounts as they went and reserved at least 8,000 cr at the end.

| From the small ship to the Caravel | Swift | Mule |
| --- | ---: | ---: |
| Paid trips | 76 | 50 |
| Cash earned per trip after running costs, refits and service | 1,564 cr | 2,417 cr |
| Game days per paid trip | 22.0 | 103.4 |
| Game days to the Caravel | 1,630 | 4,867 |

The Swift reaches the same purchase in about 27 minutes of travel at ×1. The Mule takes about 81 minutes and asks for far fewer departures. This assumes the next load leaves promptly. A longer flight is an advantage for a captain who checks the game between other activities.

Across the full fitted freight career, the median time to a Massif spans roughly 279 game years. Browsing at a quiet dock passes at real time. Keep this difference in mind when writing recurring customers and stories that depend on a character’s age.

## When a model goes out of production

The baseline careers include both workshop bids and no optional shipyard bulletins. The [shipyard survey](ORBIT_SHIPYARDS.md#reproduce-the-checks) branches at the first Mule purchase and compares a new Reach, a retired Caravel and a fitted lease return against the old market. Lower secondhand prices can bring a medium ship within reach sooner. Lower trade credit and higher upkeep matter on the way to a Gantry.

## Can every hull earn a living?

This earlier fifteen-ship benchmark uses unlicensed captains and catalog freight rates to isolate the ships. For full careers, `--earnings --licensed` compares [rates with and without competition](ECONOMY_PLAN.md#competing-for-public-freight) on the same hulls.

Each setup flew 100 consecutive legs in each of nine worlds, starting at a local dealer with a full tank and 20,000 cr for operating expenses. Markets and wear carry over. Each figure is the median of nine run averages. The fitted setup uses a freight rack and the builder system with the most extra hold, then the best fuel saving.

| Hull | Stock net per trip | Fitted net per trip | Fitted days per trip | Fitted net per game day |
| --- | ---: | ---: | ---: | ---: |
| Cicada | 1,215 | 1,628 | 78.3 | 21.4 |
| Petrel | 1,220 | 1,642 | 138.7 | 12.6 |
| Pipit | 1,191 | 1,156 | 17.9 | 64.7 |
| Mule | 1,985 | 2,216 | 95.3 | 24.2 |
| Swift | 938 | 1,297 | 17.8 | 72.7 |
| Tern | 1,399 | 1,532 | 17.5 | 87.5 |
| Skiff | 1,524 | 2,056 | 25.7 | 80.0 |
| Yoke | 1,734 | 4,476 | 129.5 | 34.6 |
| Manta | 3,877 | 3,851 | 35.8 | 110.2 |
| Caravel | 2,817 | 3,741 | 107.4 | 34.7 |
| Sounding | 3,809 | 4,685 | 128.3 | 36.6 |
| Gantry | 3,798 | 6,124 | 141.7 | 42.2 |
| Narwhal | 8,510 | 7,976 | 145.4 | 55.1 |
| Massif | 9,642 | 12,976 | 242.1 | 53.2 |
| Leviathan | 15,702 | 15,858 | 269.5 | 58.8 |

All 270 runs finished with positive voyage net. Of 27,000 individual legs, 15 broke even or lost money. Net is in credits after cargo cost, fuel at replacement value and fees. This test isolates trading income with the equipment already aboard and no workshop visits. The purchase tests above include cash spent on fitting and service. A well-paid outgoing load still needs a viable return.

**Where the rack helps.** The extra space can change which buyer the desk recommends. In an early Leviathan trial, a 21-roll shipment to Vesta outbid the direct return to Neptune by 187 cr. The captain then spent several flights far from the main gas plants. With the Freeport methane relay in the catalog, the fitted ship made 58.8 cr per day across the sample, up from 37.8. The relay requires real stock at Callisto and demand at Neptune. [The test](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/OuterSystemTests.swift) starts when Callisto has no methane to sell and opens the job with a delivery from Titan.

Check the rate as well as the payout. The fitted Narwhal made slightly shorter trips at a similar daily rate. The stock Manta made more per departure in this particular mix. Cabin-only work, fixed trading lines and a captain who chooses a different buyer can yield different results.

## Passenger service

At the [Cabin desk](SHIPS_AND_STARLINERS.md#run-a-passenger-service), compare leaving now with waiting for the next shift. Fares depend on the parties aboard and their connection times. The quote accounts for passenger and luggage weight, fuel at replacement cost and the wait at the gate.

### Under My Own Name

Nine seeded captains sold the spare machine, flew Jo Ibarra’s first charter and worked a Pipit until they could trade it for a new Tern at Venus with 3,500 cr to spare. They reached the yard in **26–28 paid trips**, with a median of 27. They then flew only passenger services, added Rime and a rack as funds allowed, serviced the ship at 55% condition or below, and saved for a Manta with at least 8,000 cr left.

| Getting to Callisto | Median additional paid flights | Range | Median game days including repositioning | Travel at ×1 |
| --- | ---: | ---: | ---: | ---: |
| Fly the empty Tern to the dealer and trade it in | 105 | 93–115 | 1,613 | 26 min 53 s |
| Park the Tern and ride a Starliner | 118 | 108–130 | 1,944 | 32 min 24 s |

The trade-in was worth a median 16,934 cr after wear. Captains who kept the shuttle carried a median 388 passengers, spent a median 485 cr on the liner and had a median 9,058 cr after buying the Manta. Each captain then flew a profitable Manta service. The Tern needed more departures than the Swift to reach its next ship.

### Funding a Leviathan with passenger fares

The `passenger` career takes three propellant cell contracts as space and cash allow to earn the tank endorsement. After trading the starter for a Tern, the captain buys a Manta and then a Leviathan outright. The Tern and Manta stay in the hangar. When the dealer is elsewhere, the captain pays for a Starliner ticket.

| Route to a new Leviathan | Median paid trips | Mixed travel | Mixed play with stops |
| --- | ---: | ---: | ---: |
| Tern → Manta → Leviathan | 1,917 | 7 h 56 min | 15 h 50 min |
| Caravel → Narwhal → Leviathan | 859 | 17 h 20 min | 20 h 58 min |

Passenger runs work well for a captain who likes frequent departures. The Narwhal earns more per load and leaves longer stretches between decisions. The crossover depends on how long you spend at each stop. These 18 careers per route include all six backgrounds. The separate nine-career shuttle trial above starts with a Pipit and focuses on the trade-in decision.

### Living on fares

Each configuration flew 100 consecutive crossings in each of nine worlds, including thin returns, with service at 55% condition. Figures use totals across 900 legs, including waits in elapsed time. Voyage net excludes workshop bills. The table above uses the ordinary recommendations, including cargo, and the median of run averages.

| Ship | Occupancy | Waited for shift | Nonpositive legs | Net per trip | Days per trip | Net per day |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Tern | 81.1% | 566 | 4 | 1,287 | 15.0 | 86.1 |
| Tern with Rime and rack | 81.2% | 550 | 2 | 1,329 | 14.8 | 89.7 |
| Manta | 66.3% | 572 | 0 | 3,188 | 29.8 | 107.1 |
| Manta with Rime and rack | 70.2% | 649 | 0 | 3,018 | 27.8 | 108.4 |

Across 24 starting dates per eligible direction, 1,197 of 1,200 starts had a flight in range. Of 1,194 completed round trips, **1,181 made a profit**. With waiting allowed, all 192 returns involving Vesta and all 144 involving Titan or Neptune turned a profit. At 94 return gates across the network nobody could leave immediately. The relief shift can make the return worthwhile. Check Mercury’s fuel cost carefully.

On Venus–Earth-Luna, the Tern averaged 814 cr per leg over 18 days and the Swift made 556 over 16.9 days. On Callisto–Ceres the Manta averaged 1,729 cr over 30.7 days. A loaded stock Caravel made money on all 24 round trips, averaging 850 cr per leg over 172 days. The Manta's Titan–Neptune service earned 5,469 cr per outbound leg and 5,028 cr back. Both legs took about 40 days including boarding.

## Reproducing the measurements

Run the [economy report](BUILDING.md#economy-report) with `--progression --worlds 3` for purchases and `--earnings` for sustained trading. Add `--hull hull.narwhal` to `--earnings` to isolate one model. Use `--passengers` for the matched routes, live services and nine careers above. [CareerSurvey.swift](Packages/SpaceTraderKit/Sources/EconomyReport/CareerSurvey.swift) uses the live quotes, recommendations and game commands. Use the same seeds and strategy when comparing catalog versions.

- **126 careers.** Six origins, three world seeds and seven strategies. Four strategies end at the Massif. The gas and passenger careers reach the Leviathan. The courier comparison stops at the Caravel. All 126 completed their routes, making 450 purchases on 116,577 paid trips. With `--demand off`, the same careers made the purchases in 120,384 paid trips.
- **Starting out.** Sign the license, sell the spare, fly the dispatch and keep 1,150 cr on hand when fitting the starter. Buy parts incrementally. Service at or below 55% condition when the reserve allows.
- **Choosing work.** For a consistent comparison across hulls, the career survey picks the first profitable single load. The [Ledger survey](ECONOMY_PLAN.md#comparing-the-next-loads) also tries pairing a public passenger with freight. When a purchase is in reach, prefer a direct load to a dealer. Poor markets can force a weak repositioning trip or sponsored passage. Settle sales against actual bids, including intervening events. The passenger career prioritizes tank training, then takes the first affordable cabin service in the Tern and Manta. It budgets for a Starliner connection to the next dealer.
- **Interpreting changes.** Compare income per flight and per game day. Track purchases after trade credit, cash remaining, individual losses and failed returns. An exceptional spot price can move one career well ahead of the median. Run the seven original strategies and the two specialist tracks separately when comparing changes.

## Specialist careers

The [career survey](Packages/SpaceTraderKit/Sources/EconomyReport/CareerSurvey.swift) starts each route on an issued ship in world 31. Six licenses cover the three current origins and three earlier ones. Each captain pays for the next ship, trades in the previous hull and keeps operating cash. The clock rotates five ×1 legs, two ×4, two ×10 and one ×100 per ten departures, plus 15 seconds per stop.

| Career and purchases | Total paid trips | Median mixed play to first epic |
| --- | ---: | ---: |
| Express · Swift → Shrike → Albatross | 2,157–2,564 | 22 h 10 min |
| Heavy · Mule → Caravel → Bastion → Massif | 826–872 | 20 h 4 min |

All twelve careers finished with over 20,000 cr left. These are modeled hours. Manual route choices, scheduled orders and time spent at the dock can change them considerably. The express track makes many short flights with a tight hold. The freight track spends longer per departure and ties up much more cash in each load.

Run [the two extra tracks](BUILDING.md) with `--progression --track express` and `--progression --track heavy`. The unfiltered report keeps the seven earlier strategies for historical comparisons.

### What the extra stop earns

In one Mars departure, 22 pieces of machinery for Ceres and 24 microchips for Vesta filled a Bastion. The solo job quoted 7,410 cr net. Taking both added 104 days and 18 hours, but improved the rate from 40.55 to 54.23 cr per game day. The two receipts paid 7,157 and 8,436 cr net, exactly the 15,593 cr forecast. Orbits and the time left on each posting can reverse the best stop order.

### When the sail pays

On an Albatross taking seven cryopumps from Neptune to Callisto on Economy, Sunfoil reduced a 29-unit burn to 19. At 17 cr per unit that saved 170 cr. The sail and first rigging cost 210,000 cr, or **1,236 comparable crossings** to recover the cost on fuel alone. Each took an extra 41 days and 14 hours. Missing a deadline or displacing a better load can outweigh the saving. A prepared mount, a parts discount or a different route changes the calculation.

### What to watch next

Track occupancy, empty returns and missed bonuses as regional connections open. Keep the [current captain](ROADMAP.md#deferred--first-hired-captain) in charge of one ship at a time.
