# Making a living with freight

Nine working ports trade fourteen standard commodities. The 150 standing contracts include twenty-one passenger charters and four external lift jobs. [Cabin](SHIPS_AND_STARLINERS.md#run-a-passenger-service) adds independent group bookings on seventeen two-way routes. [Vesta Quiet Works](ORBIT_SETTLEMENTS.md) supplies bearings to new factories. Each workshop can open or retire specific orders, and a permanent [industrial charter](ORBIT_SETTLEMENTS.md#the-cold-chain) can add a new commodity. [North Cut](#north-cut-refinery) adds an export after construction. [System Wire](WORLD_EVENTS.md) adds temporary orders when stock and transfer windows permit. One captain can own and park [eighteen types of ship](SHIPS_AND_STARLINERS.md) and travel between them by Starliner.

## Starting wallets

Each [license](CAPTAINS_AND_EVENTS.md#captain-registration) starts on day 12 at Ceres. Two water and a spare machine occupy eight hold units. The ship, fuel, working capital and lead depend on the background. New pilots choose from Under My Own Name, Off Watch and Belt Rat. The survey also checks the three older licenses. These [survey results](Packages/SpaceTraderKit/Sources/EconomyReport/NetworkSurvey.swift) use the signed career, seed 31, a sale of the spare, the missing cargo and an immediate Economy departure. Net includes the book cost of opening cargo and replacement value of fuel. The wallet includes the spare sale and deducts only fuel actually purchased.

| Background | Ship | Job | Fare included | Fuel burned | Voyage net | Arrival wallet |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| Under My Own Name | Pipit | Relief engineer | 360 | 32 | +620 | 3,491 |
| Former Courier | Pipit | Relief engineer | 360 | 32 | +620 | 3,091 |
| Off Watch | Petrel | Garden passage | 610 | 98 | +159 | 3,926 |
| Belt Rat | Cicada | Arcadia coolant | — | 35 | +558 | 3,071 |
| Dockworker | Cicada | Arcadia coolant | — | 35 | +448 | 2,961 |
| Corporate Expat | Cicada | Arcadia coolant | — | 35 | +448 | 2,961 |

A [charter](SHIPS_AND_STARLINERS.md#carry-a-passenger) reserves one berth and an agreed cargo quantity. The cabin takes no cargo space. Jo’s Economy delivery pays 805 cr for the freight including the early bonus and 360 cr for the passenger. The flight earns 1,165 cr exactly once. The buyer leaves any extra drums aboard for the captain to sell or keep.

## Play the first two deliveries

Choose **Belt Rat** for this Cicada example. You earn an extra 110 cr on **Arcadia coolant**. The base figures below let you compare the trip with a captain flying the same ship at standard rates.

1. In **Market**, sell the spare machinery at Ceres. The opening bid is 389 cr. The two water already aboard have a combined cost of 34 cr.
2. Take **Arcadia coolant**. Buy eight water for 128 cr to cover the order, or buy ten for 162 cr to fill the hold. The extra two can sell at the Mars spot bid. Each water occupies two hold units.
3. Open the plan for Mars. Compare burns, arrival times, payment cutoffs and fuel left at the next dock. Flying a leg with the job listed signs the order and reserves space at the buyer. Removing the job first leaves your own goods available for spot trading.
4. Set a travel speed. On docking, **Ledger** opens with the payment and any unsold cargo. Selling the remaining items uses current bids and stops at each warehouse’s limit.
5. Compare the next loads on the receipt. Previewing a load costs nothing. Check the goods and fuel the departure will buy before confirming it. After two paid flights, **Ship** offers the utility slot.

Time at the dock passes one second per real second until you choose to wait, approve an order or leave. Flights and approved orders run at one game day per second at ×1. The figures below use the exact opening timestamp, 1,600 cr and standard rates. [Backgrounds and standing](CAPTAINS_AND_EVENTS.md#regular-customers) can improve base pay, ship prices or fitting costs. Taking time to decide can change a bid, a bonus or a burn.

### The opening decision

Arcadia pays 1,100 cr for ten water by the start of day 157. It pays one bonus of 130 cr by day 112 or 310 cr by day 92. The deadlines include the exact timestamp. The board initially accepts signatures through day 101 at 23:59:59.

| Burn | Arrival day | Order pay | Fuel value | Signed net | Net/day | Fuel left | Spot net for ten |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Economy | 118.7 | 1,100 | 490 | +448 | 4.20 | 33 | +163 |
| Standard | 105.0 | 1,230 | 630 | +438 | 4.71 | 23 | +23 |
| Express | 85.0 | 1,410 | 840 | +408 | 5.59 | 8 | −182 |

On the Belt Rat license, the three signed nets are **+558**, **+548** and **+518 cr**. Spot sales pay the same for everyone.

Economy protects cash and reserve. Express trades 40 cr for about 34 days and the highest earnings per day. Every row charges the same 162 cr cost for ten units, including opening cargo. Filling the hold adds two units costing 34 cr and raises the Economy burn from 35 to 36 fuel. Selling the spare water on arrival brings total net to 557 cr.

For another choice at the same berth, compare a [supply run in the Belt](MAIN_BELT.md) with leaving for Mars now. The local job keeps the original deadline on an open posting.

### The second decision

After an Economy delivery with no remaining cargo, **Belt Three spares** offers a one-time repair run from Mars. Four Machinery and an Express burn earn 1,234 cr net in the reference run. Delivering in time cuts 120 days from the scheduled Ceres shutdown. **Mine overhaul** remains a separate six-machine order worth 1,231 cr net on Express. **Lunar tug reserve** sends twenty Propellant Cells to Earth-Luna, earning 644 cr net in about 62 days on Standard. The [first ship exchange](SHIPS_AND_STARLINERS.md#the-first-upgrade) uses Economy to Earth-Luna and trades the empty Cicada for a Mule.

### Comparing the next loads

Open **Jobs** or **Ledger → Loads**. Each card shows the destination, elapsed time including waits, estimated net after fuel and cargo costs, credits per day and immediate outlay. A signed buyer locks in the contract price at departure. The price of a spare lot on the spot market may move during the flight. **Leave now** removes future departures. Use it with any ranking.

| Setting | How the desk chooses |
| --- | --- |
| Mix | Prefer bookable work. Score 60% by share of the best net and 40% by share of the best rate. After a round trip a new market within 10% may lead if it wins on one of those measures. |
| Per day | Maximize net divided by elapsed time. Include time before boarding or departure. |
| Per trip | Maximize total net. A much longer wait can buy a small increase in payout. |
| Spot | Rank only open-market loads and resale of goods aboard. Balance profit against time. |

[TradeAdvice](Packages/SpaceTraderKit/Sources/GameCore/TradeAdvice.swift) compares feasible loads the captain can fund. If a profitable option exists, the shortlist shows profitable options only. It favors a second destination when one qualifies. With no profitable offer, compare the projected losses before deciding whether to leave. No card automatically moves money. With a full hold, compare a carry-on fare and any jobs that use cargo already aboard. Preview a partial sale to see what would fit in the space it frees. [Compare the choices at Vesta](VOYAGE_MANIFESTS.md#deciding-what-to-sell).

Within one spot comparison the [freight desk](Packages/SpaceTraderKit/Sources/GameCore/FreightDesk.swift) checks the affordable quantity of each good once per fuel purchase. Loads with the same destination and exact departure and arrival times can share the projected warehouse. Each load gets its own fuel, price and sales calculation. Signed reservations run separately. Opening a fresh comparison discards the earlier projections. The [regression test](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/OuterSystemTests.swift) compares grouped and independent quotes at different ports, with identical arrival dates and with mass-dependent crossings.

**Beta 15 calibration.** Fly the authored dispatch for each of six origins with seeds 1, 31, 812 and 998. Fit the starter when affordable, keep the same workshop reserve and execute the first card on trips 2 through 25. The [survey](Packages/SpaceTraderKit/Sources/EconomyReport/CareerSurvey.swift) counts both directions of a corridor together. The older contract-first ranking chose Ceres–Vesta on 508 of 576 trips. Mix chose it 289 times, used nine corridors, accepted 61 spot loads, and realized 786,182 cr with no losing trips. Per day made 28.94 cr per game day against 25.27 for Mix. These results describe that build and sample. They are not guaranteed returns.

**Beta 16 calibration.** In the same 576 flights the revised Mix chose 238 Ceres–Vesta trips across nine corridors, including 75 open-market departures across the network. All 576 realized a positive net for a combined 808,521 cr. The desk checks the marginal spread on an empty hold and requotes a smaller load if the last unit ceases to earn money. The final decision still includes fuel, duration, storage and published news.

**Beta 18 calibration.** With the outer ports open, Mix chose Ceres–Vesta 236 times and ten corridors in all. The same test settled 510 freight contracts and 66 market loads. All 576 voyages earned positive net, totaling 832,221 cr or 26.92 cr per game day.

**Beta 23 calibration.** Following the first **Mix** card on trips 2–25 across the same 24 careers gave 254 freight trips, 273 with both freight and a passenger party, and 49 spot trades. All 576 cleared a profit and matched their net forecasts. Together they earned 1,160,157 cr, or 2,014 cr per trip and 31.69 cr per game day. Ceres–Vesta accounted for 127 of those trips across 16 corridors. At catalog rates (`--demand off`), the same ranking used eight corridors, took Ceres–Vesta 246 times and earned 1,018,854 cr, or 34.08 cr per day.

**What can move after a quote?** Across all 16 combinations of ranking, departure filter and freight rates there were 9,024 trips. On 20 of them a new Wire story changed spot proceeds. On two more, Orders waited for a passenger shift and bought the freight 1 cr or 5 cr cheaper at departure. All other trips settled at the quoted net.

**What to optimize.** In these worlds, **Per trip** earned 2,153 cr per crossing and 16.02 cr per day. **Per day** earned 1,523 cr per crossing and 36.18 cr per day. With **Spot** alone the best available trip sometimes lost money. Following the first card every time meant 110 losses in 576 flights, rising to 200 with **Leave now**. Check the net before using a trade to reposition. The desk shows the cost of that option and leaves the decision to you.

**When nothing leaves now.** All 24 careers finished at live rates on each setting, with and without **Leave now**. At catalog rates, 12 of 24 stopped early on **Mix** with `--immediate --demand off`. All three Cicada starts in all four worlds landed at Mercury with an empty tank after a 298 cr job from Venus on trip 9. The first flight back was 109 days away. Turning off **Leave now** makes that option visible. The survey earned 652,770 cr across the 384 completed trips with no losses. A recommendation checks the trip it offers. It doesn’t guarantee an immediate flight back.

## Reading the supply chain

Pick a commodity in **Market**, then **Supply chain**. The table shows stock, the price of the next unit and net local flow across the network. Positive flow means local production exceeds local use. The price depends on what is still on the shelf. Select an ingredient or output to follow it to another port. **Trade** opens the ticket at the current dock without submitting it. When your ship lacks the required tanks, **View** opens the local listing, price alerts and a link to a compatible ship.

| Source | Output | Inputs per batch | Full output per 100 days | Buyers to try |
| --- | --- | --- | ---: | --- |
| Earth-Luna growers | Food | Primary producer | 18 extra | Ceres, Vesta and Callisto |
| Vesta wafer saws | Silicon Wafers | Primary producer | 22 | Mars |
| Ceres rolling mill | Refined Metals | 2 Iron Ore | 17 | Mars |
| Arcadia Lithography, Mars | Microchips | 2 Silicon Wafers and 1 Refined Metals | 10 | Earth-Luna, Mercury, Callisto and Neptune |
| Kraken Mare cold plant, Titan | Liquid Methane | 2 Liquid Helium and 1 Bearing Set | 54 | Neptune and Callisto |
| Freeport polymer works, Callisto | Polymer Film | 4 Liquid Methane | 17 | Neptune |
| Far Sound separators, Neptune | Liquid Helium | 1 Polymer Film and 1 Microchip | 62.4 | Titan and Callisto |
| Triton pump bench, Neptune | Cryopumps | 3 Liquid Helium and 2 Refined Metals | 10 | Titan, Callisto, Earth-Luna and Ceres |

Earth-Luna opens with a food surplus of 34 per 100 days across all producers. Ceres and Callisto supply ore. Venus still produces food and water. Mars and Mercury build machinery. Bearings, mail and fuel cells give smaller ships other ways to earn a return.

A chip line with no wafers must wait for a delivery. Background carriers eventually keep Arcadia running at about 31% of capacity in the quiet scenario. [A test flight](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/EconomyModuleTests.swift) brings eight cases to the short line. Over the next 50 days the fab uses more metal, produces more than three extra cases of chips and lowers the chip asking price. If the output warehouse fills instead, try buying chips for export. A shortage is a lead, never a guaranteed margin.

**Read both ends of the line.** On day 5,000 of the idle survey, four of the 126 listings had no whole item for sale. Mars needed wafers, Callisto needed methane, Neptune needed film and Titan needed helium. The plants still used the fractions arriving by background freight. At Neptune this supported 20.4 units of helium per 100 days against a potential 62.4. A dry ship can deliver film to raise throughput. A [gas carrier](SHIPS_AND_STARLINERS.md#haul-gas-between-titan-and-neptune) can take the output back to Titan. If Callisto receives a big methane shipment, the same stock can supply its polymer works or a 78-unit relay to Neptune. A captain who picks up the relay removes those units from the local factory’s supply.

[Add another supply chain](ADDING_ECONOMY.md) or run the stock and flow survey with **EconomyReport --supply**.

## Standing orders

Empty your hold, finish any signed deliveries and open **Orders → Standing**. Give the captain a route, a list of allowed jobs and limits for the ship you’re flying. Other ships stay where you left them.

**Choose the route.** Open routing compares destinations at every dock. A two-port line alternates between its endpoints. A circuit visits three to six distinct ports in the order you choose, then heads back to the first port. The captain checks each stop for fresh work and never skips a leg. Future buyers, seats and prices can change before the ship gets there.

For example, set Ceres → Vesta → Mars and choose five flights. The first three landings take you once around the circuit. Flight four lands at Vesta and flight five at Mars. If the run ends there, you stay on Mars. Reviewing the circuit from Mars puts Ceres next, then Vesta. To finish at Ceres after two laps, choose six flights.

- Choose freight contracts, public cabins, the open market or all three. Private jobs, named story decisions, event responses, construction commitments, Belt shifts, sponsor flights, fitting and buying ships remain manual.
- With all public work allowed, you can also let a freight job and public passengers share a flight. Both bookings must go to the same port. The combined load must fit the ship, including baggage, and meet both deadlines. The freight payment and fare count separately. You pay for one trip and use one landing.
- Rank by a mix of profit and time, profit per game day or net per flight. By default the best departure wins on its own merits. [Look one stop ahead](LOOKAHEAD.md) to compare up to four departures with the work each might leave at the next port. A good second job can justify a smaller first payment. The captain only books the first flight and checks again on arrival.
- Limit each departure’s total cash outlay, protect a cash balance and set minimum fuel on arrival. Optional service below 90% counts against both the cap and the profit floor. A failed departure spends nothing. The selected wait checks terms again every six game days and once at the exact deadline. Set it to zero to stop immediately.
- A contract or passenger settles under the signed terms. For market cargo the ship checks a sale of the entire hold at landing. A shock that breaks the profit floor leaves the cargo aboard. Cancel in flight to finish only that flight and its signed obligations.
- Approve 1–365 landings within 50 game years. At ×1, **Normal** advances one game day per second, **Overnight** one per minute and **Long run** one every five minutes. The chosen base pace continues while away. Higher speed multipliers apply while playing. At completion the clock pauses. An interruption returns the captain to real-time dock speed. No other ship moves.

**Flying empty is optional.** By default the ship waits or stops if no paying load qualifies. On a fixed line or circuit with at least two flights, you can set one empty-flight allowance for the whole run. The ship may then fly to the next scheduled port empty if all of these hold.

- No eligible paid load clears your limits and nothing is aboard.
- At least two flights remain and the previous flight carried paying work, or this is the first departure.
- A possible paid job from the next port would clear your minimum net even after covering the empty flight. The captain uses the conservative [public forecast](LOOKAHEAD.md#what-it-compares) and checks the board again on landing. The job can disappear.
- The flight leaves your cash and fuel reserves intact, fits your per-flight spending cap and stays within the remaining allowance.

The allowance counts the greater of the cash spent and the cost of the flight, including service. The captain charges it once at departure. Fuel already in the tank has value even when the pump costs nothing. Each landing uses one flight. Waiting, reloading and topping up the tank never replenish the allowance.

For example, on a [Pipit freight circuit](REPLAY.md#pay-for-an-empty-flight) an empty flight from Mars costs 286 cr in tank fuel. The forecast water contract out of Ceres would net 624 cr after service. That leaves 338 cr across both flights. With 286 cr of allowance, the ship goes. With 285 cr, it waits at Mars. The empty flight makes no extra withdrawal from the captain’s wallet.

**Save a strategy.** Each captain can keep up to eight named sets of instructions. These include the route, work, ranking, pace, permissions, limits and any cash target. A strategy carries the amount you saved even if a ship price or savings goal changes later. Loading puts the instructions into a draft and checks the current ship, berth, cash and prices. Editing, replacing or deleting a strategy leaves any approved run alone.

**Read the log.** Cash change tells you what happened to your wallet. Net counts the fuel you used, including fuel already in the tank, and deducts service once. Loading cargo can take cash out of your wallet before the corresponding sale arrives. Check the work flown and the last missed load if a run comes up short. The summary survives even after individual flights leave the log.

**Existing saves.** Orders from beta 24 keep their instructions. If a line is partway through, the new breakdown starts with the next recorded landing. Earlier flights still count toward the total.

Keep playing that career on beta 25 or later. Beta 24 refuses to open a career with an active circuit, combined loads, two-leg ranking or an empty-flight allowance. This protects the terms you approved. Even when an older build can open the career, saving there can erase your strategies and the new breakdown of completed work.

**Beta 18 sample.** Six captain backgrounds with seed 31 used a 50-flight maximum, 20 cr minimum net, 6,000 cr spending limit, 200 cr cash reserve, two units of fuel in reserve, 30 days of waiting and optional service. Over 14 real days at Long run, five captains using mixed work and balanced ranking completed 50 flights. The sixth was still trading after 40. Market-only runs across the three rankings reached a median of five flights. A restrictive mandate can leave a ship waiting for instructions.

**Resuming a beta 22 line.** In a 12-leg Mac test, loading the same standing order at the dock or in flight preserved its opening 1,130 cr payment. Both copies finished with 22,279 cr and identical receipts. The earlier build finished with 15,183 cr. The next two postings paid less under the new rates and open routing led to a longer, more profitable itinerary. A standing order fixes the rules for picking work. It leaves the choice of future loads to each arrival.


## Competing for public freight

Public buyers don't pay the same rate forever. Each board posting starts from the lane's catalog rate and can move for three reasons. The [rules](Packages/SpaceTraderKit/Sources/GameCore/FreightDemand.swift) read only the captain's paid arrivals, the world seed and the clock. A foreground arrival, a standing order, a paused line and an offline return therefore post the same terms.

- **Recent supply.** A paid public delivery covers part of that buyer's backlog, meaning one destination warehouse and the good it asked for. Its next posting pays 10% less base pay per recent shipment, counting up to four. The buyer uses one shipment every 75 days, so even a flooded buyer is back to full rate within 300 days.
- **Route competition.** Independent haulers follow the traffic. Each recent run between the same two ports, in either direction, takes another 8% off public work on that pair, up to five runs. Rivals drift away at one run per 60 days.
- **The carrier season.** Every 90 days from the license date, each buyer draws its season from the world seed. A quarter of buyers lose their contract to a rival convoy and pay 12% less. A quarter have a regular carrier laid up and pay 25% more. The first season is always calm, so the opening jobs keep their published terms.

Work that needs special equipment feels a quarter of the supply and route pressure, and rival convoys never take it. A discount never exceeds 32% of base pay and a premium never exceeds 40%. Early and priority bonuses, guest fares and personal premiums are unchanged. Charters with a named guest or a required hull, such as the first rehearsal or the Tug handover, keep their authored pay. Private commissions, Wire calls, works deliveries, settlement construction and plant contracts do too. The values are authored in [FreightMarket.swift](Packages/SpaceTraderKit/Sources/GameContent/FreightMarket.swift).

**What the captain sees.** A Jobs row names the cause when a single factor changes the rate, as in **Carrier shortage +25%**. With several factors, the row shows their combined effect, as in **Market −22%**. The color follows the change in credits. The job detail gives one short line per cause, such as "Vesta still has your water (−8%)", "More haulers on Ceres–Vesta (−14%)" or "Carrier shortage at Vesta when posted (+25%)". A capped total reads "Maximum discount 32% · 1,360 of 2,000 cr catalog base". Trade premiums and bonuses are added separately. Exact counts and recovery timing are in each line's help and in the detail's VoiceOver hint. No posting promises a date of full pay. A signed job keeps the posted terms, and its receipt reads "Market rate fixed when signed", with each cause "when posted". A beta 22 save, the last published format, keeps its board and any job in flight on catalog terms until the next posting. A career without a world seed shares one season rotation.

**Saves and rebalancing.** Each set of rules carries an edition, and every adjusted posting records the edition that priced it. On reload, market terms are accepted only on public work and must match what their edition computes for that buyer, route and season at the posting date. A rebalance raises the edition and keeps the old rules in `earlierFreightDemand`, so signed jobs, cargo in flight and the open board stay valid. Old editions must never be removed. A public buyer that a release withdraws still settles a load in flight. If a release changes a posted lane's buyer or equipment, the open posting drops its market terms until the next board. Editing a save's market terms can at most lower or remove a penalty.

**Through freight.** A [signed delivery](VOYAGE_MANIFESTS.md) counts when its buyer pays. Carrying water from Ceres to Vesta by way of Mars records one shipment to Vesta and one run on Ceres–Vesta. The stop at Mars adds no discount. Deliver two jobs for the same buyer together and the warehouse receives two loads, but the route records one crossing. Lapsed, released and refused jobs, passenger bookings and charters add no pressure.

The game checks the original price on reload, even if an update has changed the market rules or removed the lane. Completing a withdrawn public job still counts toward supply. The Ledger groups identical postings and shows the rate for each delivery.

**What changes in play.** A series of deliveries can depress the next offer on Ceres–Vesta. A shortage can raise it again. Check what the other ports are paying before committing to another round trip. The freight adjustment leaves spot prices alone. Signed jobs keep their pay. A future stop in a saved plan can need a new quote and approval. A standing two-port line keeps its endpoints and searches for a fresh load inside your limits on every visit.

**Measured.** `EconomyReport --routes` repeats the beta 22 survey. Each run signs one of the six backgrounds in worlds 1, 17, 31 and 104, sells the opening cargo at Ceres and approves the desk's mixed standing order for 12 open-routing legs. The limits are a spending cap of max(500, ¾ of cash), a reserve of min(5,000, ⅕ of cash), two units of fuel and a 50 cr floor. `--demand off` gives the catalog-rate baseline.

| Priority | Ceres–Vesta only, before → after | Ports per run | Net per day | Wallet growth |
| --- | ---: | ---: | ---: | ---: |
| Mix | 20 → 0 of 24 | 2.50 → 4.25 | 28.7 → 21.9 cr | 7.80× → 9.59× |
| Per flight | 12 → 0 of 24 | 3.17 → 4.38 | 20.2 → 18.2 cr | 9.92× → 10.41× |
| Per day | 24 → 8 of 24 | 2.00 → 2.83 | 32.5 → 24.0 cr | 7.65× → 6.58× |
| All 72 | 56 → 8 of 72 | 2.56 → 3.82 | 25.2 → 20.6 cr | 8.46× → 8.86× |

All 864 legs complete, and total net rises from 1.07 to 1.13 million cr. In worlds 2, 6, 11, 19, 44, 79, 140, 211, 298 and 650, 28 of 180 runs stay on Ceres–Vesta, against 140 before. In worlds 41, 99, 113, 237, 351, 819, 1087, 2026, 17922 and 76329 the figure is 32 of 180. Both sets complete all 2,160 legs. With the market adjustment off, the two sets had the same 12-flight totals. Their paths diverged on longer runs.

Over 40 legs, 0 of 72 runs stay on Ceres–Vesta, against 16 before. All 2,880 legs complete, against 2,874. Net rises from 3.39 to 4.20 million cr, while net per day falls from 18.0 to 16.3 cr. Titan–Neptune becomes the busiest pair at 32% of legs. The two further world sets complete 7,165 and 7,175 of 7,200 legs. Fourteen of their 360 runs end early, between legs 21 and 39, holding 28,000–72,000 cr under the spending cap they were approved with, 1,512–1,812 cr. Thirteen stop at Venus or Earth because the best load would lose 26–266 cr, short of the 50 cr floor. One stops at Mercury after 21 legs with no load that fits its cap and fuel reserve. No run flies a losing leg, and the report names each port and reason.

An explicit Ceres–Vesta line completes every leg and keeps 82% of its catalog-rate net over 12 legs (800,000 against 970,000 cr) and 78% over 40 (2.29 against 2.93 million cr). The courier keeps 67% on its per-day line and 72% across all priorities. The Earth–Mars rehearsal shuttle in `MerchantCareerTests` still funds its ship within 80 legs at the agreed charter rate.

`--earnings --licensed` flew each hull, stock and fitted, for 30 legs in five worlds at catalog and live rates. Every leg earned a profit. The desk found enough shortages to raise average public freight pay above catalog. Net per day rose 17% for the Leviathan, 6–11% for the Narwhal and 38–39% for the Yoke. The Pipit earned 18–22% less, the Swift 6–24% less and the Skiff 17–23% less. Passenger hulls carried little public freight. The Manta and stock Tern held steady. The fitted Tern earned 2% more per day.

Ship purchase times (`--progression --worlds 3`, median hours of mixed play with stops, before → after) stay near the 20-hour plan:

| Track | Ship | Before | After |
| --- | --- | ---: | ---: |
| Freight | Gantry | 6.2 h | 6.1 h |
| Freight | Massif | 20.3 h | 19.6 h |
| Gas | Narwhal | 7.4 h | 7.4 h |
| Gas | Leviathan | 22.6 h | 21.0 h |
| Passenger | Manta | 1.1 h | 1.1 h |
| Passenger | Leviathan | 15.7 h | 15.8 h |
| Courier | Caravel | 1.0 h | 0.9 h |
| Used | Massif | 18.0 h | 17.2 h |
| Single route | Massif | 29.3 h | 27.2 h |
| Stock | Massif | 31.4 h | 30.2 h |

The collection still completes, with the Massif at 19.6 hours. The beta 18 standing sample earns 16.8 instead of 17.3 cr per day. Of its 63 lines, 24 stop early instead of 26. Twelve are market-only lines whose best trade clears just 4–8 cr against their 20 cr floor, the same twelve as at catalog rates. Ten stop because the best load would lose money, against eight before, and two freight lines find no load, against six. Three of the losing stops are the Cicada sample's mixed per-day lines, which stop at Venus after 8 legs because the best load would lose 185 cr. At catalog rates only the off-watch mixed per-day line stopped that way, after 47 legs. These lines allow up to 6,000 cr in spending, keep 200 cr in reserve and wait up to 30 days for a qualifying departure.

**Long runs.** With a 200-flight target, open routing completed 11,355 of 14,400 legs. Of the 72 captains, 32 reached the target, 33 reached the limit of their 50-year authorization and seven stopped when their best load fell below the 50 cr minimum. None of those stops spent departure money. A fixed Ceres–Vesta line flew 14,295 of 14,400 legs. All four early stops on that circuit were time limits. At catalog rates, the respective counts were 10,979 and 14,296 legs.

Check any change across both world sets, `--trips 40`, `--earnings --licensed` and `--progression`. Use `--rows` for each leg, `--menu` for the best load to every port at each stop, and `--demand routePercent=6,...` to compare tuning.

## Trading while away

[Plan a voyage](VOYAGE_MANIFESTS.md) of up to six stops on the ship you’re aboard. Open **Orders** (⌘O) to [schedule one or more legs](BUILDING.md#scheduled-trading-checks). You can mix a passenger fare with a freight delivery and stop at an intermediate port. Choose the wait, purchases and spending limits for each departure. The buyer reserves space when you actually sign at launch. Forecasts include published news only.

- **Cash at risk.** Set a total spending cap per leg covering cargo plus fuel top-up. Each new unit must fit the price ceiling. If eight water cost 128 cr in total and the last one costs 17 cr, a 16 cr ceiling refuses the entire load. A failed launch leaves the cargo, tank and balance untouched.
- **At arrival.** Passengers and freight due at this port settle first. Goods signed for later stops stay aboard. Keep the extra cargo or choose which units to sell. The minimum applies to the combined bid for the lots you selected. If a buyer runs out of space or bids fall below the floor, the captain keeps every extra item and the signed payment. The default response stops the route. A flexible leg can wait for a better bid.
- **Cash and earnings.** The log totals actual payments less purchases for the change in cash. Net earnings deduct the cost of goods delivered and the value of fuel burned, including stock you already owned. The rate includes any wait at the dock. Cargo kept aboard has no projected sale income.
- **At one port.** A limit buy reserves the ship until the full purchase clears, expires or is cancelled. Set alerts for ask prices at or below a target and bids at or above one. Alerts work on remote listings too. They report a crossing in game without authorizing a trade.

A persistent **Pause** (⌘P) stops the simulation, including offline time. Closing the app while running continues at ×1 until the next decision. Completing the itinerary or concluding a limit buy pauses for a decision. A failed departure or sale leaves the ship at the berth and returns the remaining time to dock pace. Open **Orders → Log** for the reason and any [authorized retry or substitution](ORBIT_CAMPAIGNS.md#orders-during-a-disruption). A failed purchase or launch can be reviewed there. Later legs require a new plan.

## How the market clears

[MarketPricing](Packages/SpaceTraderKit/Sources/GameCore/MarketPricing.swift) calculates every bid, ask, trade and forecast in integer credits. A listing keeps thousandths of an item. Only full units can be traded and a fractional storage slot cannot take a whole item. For each item use the current whole stock `n` and evaluate the scarcity curve at the midpoint of the movement.

```text
mid(s) = base × clamp(1 + sensitivity × (target − s) / target, minimum, maximum)
ask    = ceil(1.03 × mid(n − 0.5))
bid    = floor(0.97 × mid(n + 0.5))
```

Move stock by one and repeat. Splitting an order gives the same total. A reverse trade crosses the same midpoints with the spread in the opposite direction. Eight water at Ceres cost 128 cr and return 113 cr immediately. The earlier prototype made 16 cr on that reversal.

At each absolute game midnight ordinary outside freight offsets part of the local surplus or deficit. The default carrier horizon is 365 days. Mars uses 1,095 days for silicon and metals. Production, consumption and storage all use fixed-point integers.

```text
freight = truncateTowardZero((1,000 × target − stockMilli) / freightDays)
stockMilli = clamp(stockMilli + producedMilli − consumedMilli + freight,
                   0, 1,000 × (capacity − reserved))
```

A port’s pressure label describes the local rate before freight. [Event flows](Packages/SpaceTraderKit/Sources/GameCore/EventMarkets.swift) change production and consumption before the stock update. A local dock strike also sets outside freight to zero for Iron Ore and Machinery during the walkout. A delivery changes the immediate bid, then its effect decays. After 5,000 quiet days, 122 of 126 listings have whole stock and room. The other four need [factory inputs](#reading-the-supply-chain).

The tuned base prices are 60 for Mars water, 328 for Venus machinery and 123 for Mercury food. Mercury charges 20 cr per tank unit. This keeps a full Cicada of machinery viable on the cheaper Venus window after a signed job has closed. The [scenario](Packages/SpaceTraderKit/Sources/GameContent/CeresTradingRoom.swift) defines the original six goods and fourteen general requests. The [shipping network](Packages/SpaceTraderKit/Sources/GameContent/ShippingNetwork.swift) adds nineteen requests, the original fifteen ship models and ten scheduled Starliner services. [Specialist lines](Packages/SpaceTraderKit/Sources/GameContent/SpecialistLines.swift) add three ships, six express jobs, eight industrial orders and six deep-range jobs. Four of the new jobs are private-cabin charters. [StartingShips.swift](Packages/SpaceTraderKit/Sources/GameContent/StartingShips.swift) adds sixteen charters and two lift orders. [Vesta](Packages/SpaceTraderKit/Sources/GameContent/Vesta.swift) adds Bearing Sets at two hold units per set and nine standing jobs including a passenger charter. The [Arcadia](Packages/SpaceTraderKit/Sources/GameContent/Resources/Economy-010-Arcadia.json) and [outer](Packages/SpaceTraderKit/Sources/GameContent/Resources/Economy-020-Outer.json) modules add 12 and 29 freight orders respectively.

Iron Ore and Mail Pods each occupy one unit. Ore production at Ceres and Callisto supports refinery and drydock orders of up to 240 units. The Swift, Skiff and Sounding have designated mail, cold-chain and tanker work. Ordinary spot markets stay open to any ship with suitable space. The ship’s loaded mass affects the actual fuel bill. A loaded freighter can also need a longer flight, so check the arrival bonus after choosing the load.

## North Cut Refinery

A signed captain who completes a paid freight delivery **to Ceres** receives an invitation from Imani Vale. The [opening repair run](WORLD_EVENTS.md#fly-a-repair-run) qualifies. Open **Wire → Projects** or use the link in the log, arrival ledger or Jobs. The invitation survives a board refresh and a change of ship.

| Delivery to Ceres | Pickup | Cargo | Hold units | Base pay |
| --- | --- | --- | ---: | ---: |
| Raise the frame | Mars | 4 Machinery | 16 | 2,260 cr |
| Fit the tanks, lighter kit | Earth-Luna | 4 Machinery | 16 | 2,760 cr |
| Fit the tanks, heavier kit | Mars | 6 Machinery | 24 | 2,690 cr |
| Start the line | Earth-Luna | 8 Mail Pods | 8 | 2,440 cr |

Fly one tank shipment. The other supplier stands down when the load arrives. Each stage uses one private allocation and the usual purchase, deadline, fuel, wear and bonus rules. The work site accepts the signed quantities in a dedicated bay even if the local warehouse is full. A late load stays on the ship. Spot sales and unsigned deliveries leave the site unchanged.

**At midnight.** From the first midnight after commissioning, North Cut consumes up to **0.10 Water** and produces **0.20 Propellant Cells** per game day. One milliunit of water yields two milliunits of cells. Ordinary suppliers, consumers, carriers and public events all share those inventories. The [conversion](Packages/SpaceTraderKit/Sources/GameCore/StationProduction.swift) checks available water and free space before and after normal market flows, honors inbound reservations, and scales both sides down together. At zero usable water or zero room the line stalls. Supply water or buy cells to restart it. Pump fuel is a separate service.

At the ordinary Ceres rates the water surplus falls from 0.18 to 0.08 per day and the cell surplus rises from 0.04 to 0.24. Starting at target stock with no new trades or events, the [steady-state test](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/RefineryTests.swift) measures 149.2 Water and 167.6 cells after 5,000 days, versus 185.7 and 94.6 without the plant. The 30, 90 and 365-day outlook uses public news and the current signed flight. Prices change again as fresh trades and events arrive.

**Lunar cell shuttle.** The new Ceres → Earth-Luna contract pays a base 2,150 cr for 18 cells when the buyer is at least one shipment below its 145-cell reserve. Check range with all 18 cells aboard. If a better window falls beyond the signing deadline, the Wire lets you wait in port and recheck Jobs without committing cash. The old rate expires. Construction pays once and ongoing income comes from trade.

## Orders, forecasts and receipts

- The [board](Packages/SpaceTraderKit/Sources/GameCore/FreightBoard.swift) posts on arrival and refreshes every 90 docked days. A standing order requires a shortage of at least the full requested quantity. Wire orders have separate funding and delivery dates and can open between postings. Industrial and specialist orders can specify a reserve above the ordinary market target. The job board filters by supply, ship eligibility, available bays, tank, reachable dates and receiving space.
- Each offer carries the posting timestamp, closing time, delivery deadlines and payments. Opening a menu or restoring a save keeps the dates. Waiting advances the board. Signing rechecks the ID, cargo, tank, timing and warehouse together. A stale or inconsistent proposal leaves state unchanged.
- A [forecast](Packages/SpaceTraderKit/Sources/GameCore/VoyageForecast.swift) applies proposed purchases to a copy, advances the destination through the wait and flight, and clears contracts before spot cargo. Only signed terms guarantee payment. Net per day includes waiting. Flight preview freezes the manifest and prices across all allowed burns while the dock clock keeps running. The animation shows the payout tier and the time margin to its cutoff. Returning to the live plan rechecks the current terms. The planner displays a Venus return from the predicted Mercury intercept.
- At a shared timestamp, [market time](Packages/SpaceTraderKit/Sources/GameCore/MarketClock.swift) advances supply first, settles the arrival and reservation once, then posts the next board. Late deliveries release the space and leave the cargo aboard. A signed captain progresses at base speed while away, up to the next decision or the end of an approved itinerary. Idle time at a dock is capped at 365 game days per absence. Returning pilots see the payment and unsold cargo from any arrival. While docked they see board updates and the biggest change to a local bid.
- Cargo clears oldest lots first. Realized net equals proceeds less the cost of cleared lots, fuel burned at the origin’s replacement price and fees. Fees are zero in this scenario. Unsold costs travel with the cargo. Tank purchases appear in cash flow. The ledger keeps twelve recent flights plus the last unresolved arrival for each parked ship. It also records twelve tickets, net fares, ship purchases and trade allowances.

## Recovery and progression

When only a later departure fits the wallet and tank, the dock shows the earliest affordable window and how much to keep for fuel. The planner opens on that route. At every port, the authority offers a sealed one-unit delivery if no immediate or suggested departure can be funded, or if the player has zero credits and no saleable goods. It uses existing fuel first and supplies only the missing amount at launch. The player confirms any required wait. Docking releases the crate and pays **120 cr**. Sponsored work does not advance the fitting unlock. Selling or confirming a zero-credit surrender can free a crowded hold. The earlier cash shifts have been retired.

Each ship has a [builder mount](SHIPS_AND_STARLINERS.md#builder-systems). Two paid deliveries unlock a separate utility slot per hull. Each new utility fitting costs **2,400 cr** at standard rates. Ship previews the selected route at each full-tank capacity. A refit must preserve the existing cargo, dedicated bays and fuel. Removed fittings stay in local storage, ready to fit to another ship at that port. The Cicada has these configurations.

| Configuration | Hold | Tank | Machinery capacity |
| --- | ---: | ---: | ---: |
| Stock | 24 | 80 | 6 |
| Freight rack | 32 | 68 | 8 |
| Auxiliary tank | 20 | 98 | 5 |

### Owning a working ship

A captain can buy a first ship after **25 paid trips**. A spot run counts on the first paid sale of inbound cargo. A signed delivery or Belt shift counts on arrival. An extra sale on that same trip cannot earn another. The counter persists after old receipts rotate out. The [full career plan](SHIP_PROGRESSION.md) compares factory, partly fitted, fully fitted and used purchases.

A locally purchased used hull can put a captain in a larger hold sooner. Compare the delivered fuel and condition to the cost of filling and servicing it. [Wear](SHIPS_AND_STARLINERS.md#wear-and-service) affects trade value and fuel rate. Hardware goes to local storage on trade. Service and parts are cash expenses separate from voyage net.

A [seeded route test](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ShipOwnershipTests.swift) compares full loads of machinery from Mars to Ceres on day 12. On Economy the Mule earns 12.38 cr per day against 11.23 for a Relay-equipped Cicada. On Standard the Cicada earns 13.52 against the Mule’s 13.11. The Mule moves ten crates to the Cicada’s six and earns more per trip in both cases. Different dates, freight and local conditions can change that choice.

The Yoke has a 48-unit machinery sling, a 24-unit general hold and an external lift certificate. **Aerostat truss** fills both compartments with eighteen crates. A day 12 Economy departure from Mercury to Venus yields 3,964 cr net. The Gantry carries a larger 24-crate load, with the higher purchase price and fuel bill to match.

## Verification and balance

Use a fresh scenario in the [report](Packages/SpaceTraderKit/Sources/EconomyReport/main.swift). Neither command reads a player save.

```sh
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --network --ships --events
```

The [network survey](Packages/SpaceTraderKit/Sources/EconomyReport/NetworkSurvey.swift) makes 122 independent visits per port at 30-day intervals over ten years. Each starts with an empty stock Cicada, full tank and the opening wallet. It prices the largest affordable single load for each buyer, burn and commodity, plus available signed orders. A profitable buyer has positive net after fuel. The survey requires a profitable single load on at least 80% of dates when immediate departure is possible, and an affordable flight or window at every visit.

| Origin | Can depart now | Profitable spot now | Profitable with jobs now | Two profitable buyers now | Profitable with waits and mixes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Ceres | 122 | 122 | 122 | 122 | 122 |
| Mars | 122 | 122 | 122 | 122 | 122 |
| Vesta | 122 | 122 | 122 | 122 | 122 |
| Earth-Luna | 122 | 122 | 122 | 117 | 122 |
| Venus | 122 | 57 | 102 | 36 | 122 |
| Mercury | 88 | 30 | 71 | 0 | 122 |
| Callisto | 122 | 122 | 122 | 122 | 122 |
| Titan | 122 | 122 | 122 | 122 | 122 |
| Neptune | 122 | 122 | 122 | 122 | 122 |

The second pass considers suggested windows, pairs of goods sharing a hold and spare space on signed jobs. It executes the highest positive net/day plan through production commands and checks the receipt. All 1,098 visits have a profitable option now or at a window. Mercury is the tightest departure. The Cicada can leave immediately on 88 dates and earn an immediate profit on 71. On other dates check the Venus window and machinery, cell and manifest orders.

A separate twelve-leg run carries the wallet, inventory and fuel forward. It starts with Arcadia coolant and buys a rack after the second delivery. The next ten legs worked the Ceres–Vesta and Vesta–Mars corridors. The captain earned 26.84 cr/day and 43.64 cr per occupied hold unit with no waits, empty legs or sponsorship. Supplying Ceres for [several years](ORBIT_SETTLEMENTS.md) can eventually retire the replacement machinery job used on legs ten and twelve.

### Buying and returning to ships

The original fifteen-ship dealer survey uses a full tank and 10,000 cr after purchase at 41 dates per model and yard. Every one of the 984 visits found a profitable load. A second check at the pickup ports allows 12,000 cr and equips cargo gear where the full shipment needs it. It posts, flies and settles the original 130 standing contracts profitably at least once. The [cabin tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/StartingShipTests.swift) also exercise all seventeen general charters on each starter model, including an outfitted Swift.

The [specialist tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/SpecialistLineTests.swift) fly each of the twenty new jobs. Six stock and six fitted round trips at four departure dates give 96 paid legs. Each receipt must match the preview. The [career trials](SHIP_PROGRESSION.md#specialist-careers) include trading up, operating cash, service and the cost of fitting each ship.

The [career report](Packages/SpaceTraderKit/Sources/EconomyReport/CareerSurvey.swift) starts a Dockworker in world 31. It buys parts, refuels, pays for service, visits local dealers, trades in the empty hull and keeps cash for the next load. These are lifetime paid trips at each purchase. The figures in the final column are credits immediately after purchase on the two-mount path.

| Purchase | Stock | Builder only | Both mounts | Cash left |
| --- | ---: | ---: | ---: | ---: |
| Mule | 26 | 26 | 26 | 30,587 cr |
| Caravel | 87 | 77 | 69 | 9,966 cr |
| Gantry | 373 | 331 | 263 | 16,213 cr |
| Massif | 1,098 | 993 | 771 | 28,554 cr |

Compare this example with the [multi-world medians and class plan](SHIP_PROGRESSION.md). The Swift can reach a new Caravel in less elapsed time even when it takes many more paid trips. Standby, liner travel and buying a hull do not create paid trips. A separate [career test](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/MerchantCareerTests.swift) keeps a packet, pays to return to it by Starliner and completes a private charter.

The [verification instructions](BUILDING.md) cover orbital sweeps and empty-wallet recovery at all nine ports across stock and chartered hulls, including worn ships with both mounts in use. Tests also exercise order sizes across the full market, inclusive deadlines, mixed old and new lots, overflow, partial sales, gate refunds, through tickets, stored parts, save restoration and speed changes.

### System Wire sample

The [event survey](Packages/SpaceTraderKit/Sources/EconomyReport/EventSurvey.swift) starts four new careers with fixed seeds and runs 96 announcements in each after the Mars delivery. It leaves the underlying markets alone and tests each funded order separately in a copy. All 381 posted orders in this sample had a profitable direct flight on at least one stock hull 15 days after filing. The test assumes the captain is at the origin with an empty hold, a full tank and 10,000 cr. It excludes the trip to the origin. A particular captain can still be out of range, short of cash or too late.

Each breakthrough uses the first listed port’s actual bids at local onset and 45 days later. Median changes were −54% for turbine printing, +136% for lattice casting and −57% for orbital orchards. The flare sample includes 11 minor, 7 strong, 16 severe and 14 extreme alerts.

For the first occurrence of each story the survey compares every stock hull at all nine ports during forecast, disruption and recovery. These 6,480 visits use ordinary flight and freight estimates, including upcoming windows. A profitable single load was available in 6,420 visits. All 6,480 separate empty-tank and zero-credit visits retained a sponsored departure. The Tern and Manta led on net per day in 143 and 239 of the 432 comparisons, respectively. The Swift, Skiff, Caravel, Gantry, Narwhal and Massif also led in at least one market. [Repeated trading and passenger careers](SHIP_PROGRESSION.md#passenger-service) include return flights, wear and thin demand.

## Art

The [Mars and Earth-Luna terminals](ArtSource/FREIGHT_TERMINALS.md) appear behind the market and the [docked ships and passenger liner](ArtSource/SHIPS.md). The [rack and auxiliary tank](ArtSource/FITTINGS.md) and [eight builder systems](ArtSource/SHIP_SYSTEMS.md) mount on the painted hull. The [Wire illustrations](ArtSource/EVENTS.md) cover every story. Art notes link to the original PNGs in the app catalog.

## Later work

The [development roadmap](ROADMAP.md) builds on repeat business and scheduled departures. A future Mars fabrication project could consume water and food and change the local supply of Machinery. Add one visible bottleneck at a time. The [captain plan](CAPTAINS_AND_EVENTS.md#5-delivery-sequence-and-tests) describes a possible first employee.
