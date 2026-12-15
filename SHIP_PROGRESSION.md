# Ship progression

**A courier makes more decisions. A freighter makes more credits per departure.** The class describes how a ship earns its keep. The tier describes its purchase price and the expense of outfitting it. A Swift and a Mule cost about the same, but suit different players.

## Buying the next ship

Browse the [eleven ships and their dealers](SHIPS_AND_STARLINERS.md#where-to-buy) from the start. A licensed captain needs **25 paid trips** to make a first purchase, new or used. A signed delivery, a paid return from a Belt claim, or the first sale of cargo carried into port can earn one trip. Splitting a sale, mixing signed and spot cargo, repositioning empty, taking a Starliner or accepting rescue work cannot add another trip.

After that, the yard checks the quote and the captain’s funds. You can save past a tier, buy used, keep the old ship in port or trade it in locally. A fully equipped ship can carry larger orders, cut its fuel bill or both. That extra income generally makes the next ship affordable sooner. The yard never inspects the mounts to decide whether a captain qualifies.

| Purchase | New list price | Target trips on previous ship | Measured median | Observed range | Median lifetime trips | Cash to keep |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Small · Mule | 21,500 cr | 25 or more | 26 | 25–34 | 26 | 3,500 cr |
| Medium · Caravel | 128,000 cr | 50 | 50 | 45–57 | 76 | 8,000 cr |
| Large · Gantry | 385,000 cr | 100 | 100 | 91–116 | 176 | 12,000 cr |
| Epic · Massif | 1,480,000 cr | 200 | 199.5 | 188–214 | 375 | 20,000 cr |

These are 60 careers buying new, taking a local trade-in and fitting both mounts as funds and parts allow. The last column is the minimum cash the **test captain** keeps after buying. A player can choose how much to set aside. Price, condition, the captain’s background and the cost of the next load all matter.

### How much do upgrades help?

| Buying and fitting strategy | To Mule | To Caravel | To Gantry | To Massif | Total to Massif |
| --- | ---: | ---: | ---: | ---: | ---: |
| Both mounts, new | 26 | 50 | 100 | 199.5 | 375 |
| Builder mount only, new | 25 | 76 | 125.5 | 310 | 538.5 |
| Factory equipment, new | 27 | 93 | 155 | 369 | 642.5 |
| Both mounts, used | 25 | 43 | 89 | 178 | 337.5 |

Each column is a separate median in paid trips. Buying hardware can delay the first purchase by a trip or two. Its payoff grows as larger orders come into reach. Trading in sends the parts to the local locker. Rigging is a one-time expense per mount on that particular ship. See [workshop pricing](SHIPS_AND_STARLINERS.md#builder-systems).

### Swift or Mule?

The Swift costs 23,500 cr. It sells speed to priority mail clients and can take a guest with luggage. The Mule makes room for larger mixed loads. Both captains traded in for the same new Caravel, equipped both mounts as they went and reserved at least 8,000 cr at the end.

| From the small ship to the Caravel | Swift | Mule |
| --- | ---: | ---: |
| Paid trips | 95 | 50 |
| Cash earned per trip after running costs, refits and service | 1,177 cr | 2,261 cr |
| Game days per paid trip | 13.6 | 96 |
| Game days to the Caravel | 1,276 | 4,751.5 |

The Swift reaches the same purchase in about 21 minutes of travel at ×1. The Mule takes about 79 minutes and asks for far fewer departures. This assumes the next load leaves promptly. A longer flight is an advantage for a captain who checks the game between other activities.

Across the full fitted freight career the median was 38,296.5 game days, about 10 hours and 38 minutes of travel at ×1. Time browsing at a quiet dock passes at real time. The simulation spans roughly 105 game years, a consideration for future character ages and recurring customers. Keep story timing and elapsed flight time in view when extending the map.

## Can every hull earn a living?

Each setup flew 100 consecutive legs in each of nine worlds, starting at a local dealer with a full tank and 20,000 cr for operating expenses. Markets and wear carry over. Each figure is the median of nine run averages. The fitted setup uses a freight rack and the builder system with the most extra hold, then the best fuel saving.

| Hull | Stock net per trip | Fitted net per trip | Fitted days per trip | Fitted net per game day |
| --- | ---: | ---: | ---: | ---: |
| Pipit | 579 | 914 | 19.6 | 46.3 |
| Cicada | 717 | 1,123 | 107.4 | 10.5 |
| Petrel | 755 | 811 | 83.5 | 10.0 |
| Swift | 790 | 1,280 | 13.1 | 97.4 |
| Mule | 1,106 | 2,066 | 103.8 | 20.0 |
| Skiff | 1,490 | 1,822 | 20.5 | 88.9 |
| Yoke | 2,724 | 4,267 | 99.4 | 42.9 |
| Caravel | 1,919 | 3,014 | 86.0 | 35.0 |
| Sounding | 4,036 | 4,517 | 117.2 | 38.6 |
| Gantry | 3,119 | 5,718 | 115.7 | 49.3 |
| Massif | 10,228 | 12,099 | 215.1 | 56.9 |

All 198 runs finished with positive voyage net. Of 19,800 individual legs, 24 broke even or lost money. Net is in credits after cargo cost, fuel at replacement value and fees. This test isolates trading income with the equipment already aboard and no workshop visits. The purchase tests above include cash spent on fitting and service. A well-paid outgoing load still needs a viable return.

## Reproducing the measurements

Run the [economy report](BUILDING.md#economy-report) with `--progression --worlds 10` for purchases and `--earnings` for sustained trading. [CareerSurvey.swift](Packages/SpaceTraderKit/Sources/EconomyReport/CareerSurvey.swift) uses the live quotes, recommendations and game commands. Results reflect this trading strategy and this catalog.

- **300 careers.** Six origins, ten world seeds and five strategies. Four strategies follow the full freight path. The courier comparison stops at the Caravel. All 300 completed their routes, making 1,080 purchases on 121,092 paid trips.
- **Starting out.** Sign the license, sell the spare, fly the dispatch and keep 1,150 cr on hand when fitting the starter. Buy parts incrementally. Service at or below 55% condition when the reserve allows.
- **Choosing work.** Take the first profitable recommendation. When a purchase is in reach, prefer a direct load to a dealer. Poor markets can force a weak repositioning trip or sponsored passage. Settle sales against actual bids, including intervening events.
- **Interpreting changes.** Compare income per flight and per game day. Track purchases after trade credit, cash remaining, individual losses and failed returns. An exceptional spot price can move one career well ahead of the median. Retest all five strategies whenever a new ship, contract or source of repeatable income lands.

## Next hulls

These are design proposals. The current catalog still has eleven ships. Build a paying route for each new hull and measure both directions before commissioning its art.

| Role | Initial dealer | Hold | Paying guests | Flight and work |
| --- | --- | ---: | ---: | --- |
| **Starline Shuttle** · small | Pelagic at Venus | 2–4 | 2–4 | Very fast inner-system connections. Several short trips between Earth-Luna and Venus. Limited range makes the outer ports impractical. |
| **Starline Jumper** · medium or large | Pelagic at Callisto | 4–6 | 4–8 | Fast long-range transfers. Sell berths for an expedition or a change of shift, then find a different group for the return. |
| **Express courier** · medium | Kite at Earth-Luna | 12–18 | 1–2 | Superfast priority post, urgent passengers and small consignments. Its second seat and full vault should compete for space. |
| **Heavy freighter** · large | Meridian at Mars | 140–180 | 0 | A larger enclosed hold for several buyers, slower than a Caravel. Take mixed industrial and perishable loads that a dedicated ore carrier cannot fit. |
| **Deep-range packet** · epic | Kite at a future outer port | 20–28 | 2 | Sparse high-value documents and private charters over very long distances. A different route to the top tier for captains who enjoy short, frequent decisions. |

Keep the builders recognizable. Kite uses swept, compact hulls. Pelagic carries rounded pressure cabins and visible life support. Meridian has enclosed freight decks. Caldera keeps its exposed frames, cargo pods and ore bins. Assign a dealer where a captain can afford a first load and fly a working return. Leave room for unequal catalogs.

### Passenger service first

1. **Sell a journey.** Start with one route and one destination per departure. A booking reserves a seat, compatible luggage and a fare. Passenger hulls need a seat count and a cabin manifest. The current single berth and one signed consignment cannot simply be multiplied by eight.
2. **Find the passengers.** Use shift changes, station events and ordinary demand to vary how many people want to leave and when. Show confirmed seats, remaining luggage space, base fares and the consequence of waiting for one more booking. Give a group a reason to travel together.
3. **Keep the promise.** Record the guests, fares, destination, promised arrival, expiry and any refund terms when accepting. Revalidate boarding, baggage and payment on a scheduled departure. Resolve each fare once after an offline arrival. One loaded flight still earns one paid trip.
4. **Show the decision.** Preview an early departure with empty seats beside a later flight with more fares. Include fuel and lost bonuses in both figures. A captain riding the scheduled **Starliner** to collect a parked ship remains a ticket buyer. Flying a **Starline** passenger hull earns fares.
5. **Test both directions.** Compare the shuttle with the Swift over short hops, and the jumper with a full Caravel over a long circuit. Try half occupancy, a full cabin, a missed connection, a return with no waiting passengers and a station disruption. Compare income per departure, income per elapsed game day and how often the player must act.

### Large upgrades

Keep the two existing mounts until there is a clear use for another. Price a future solar sail against the fuel it would save over a long working life. Show savings per route, break-even trips and any loss of cargo space before purchase. A sail should help a captain who keeps flying that ship. No permanent income multiplier or automatic sale profit.

### When to expand

First playtest the Shuttle with the ordinary six ports. Add the Jumper once there are enough long-distance bookings for a return leg. A new port in the Belt or beyond Callisto can justify the deep-range packet. Add the heavy freighter only after multi-buyer contracts let it make a living alongside the Gantry and Massif. Continue with one active captain, with additional ships parked until the [hired captain milestone](ROADMAP.md#6-first-hired-captain).
