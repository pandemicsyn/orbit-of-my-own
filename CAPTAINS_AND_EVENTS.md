# One captain, several ships, a living Solar System

**Status, December 2026.** The [ships and Starliners guide](SHIPS_AND_STARLINERS.md) describes the playable features in sections 1–3. All eight hulls, the four builders, local hangars and the passenger timetable are live. The [economy report](ECONOMY_PLAN.md#verification-and-balance) covers their trading results. The [System Wire](WORLD_EVENTS.md) now covers 16 playable disruptions and opportunities, including three breakthroughs and four grades of solar flare. [Solo orders](ROADMAP.md#2-make-a-plan-worth-coming-back-to) can carry the player through three approved legs. Hired captains and repeating routes remain proposals.

[Captain registration](#captain-registration) and [regular customers](#regular-customers) are playable. The [development roadmap](ROADMAP.md) puts scheduled solo voyages and regional trade ahead of the first hire.

## The decision we want

Your heavy freighter is at Ceres. Your packet is parked at Mars. A Venus lift failure has opened a lucrative parts run from Mercury. You can finish a bulk delivery, pay for a seat to Mars and fly the packet inward, or buy a local ship on arrival. Compare the time you will actually have left to earn the bonus. The dealer cannot promise that the damaged lift will still need parts when you get there.

Build toward that story with a single captain. The player owns several hulls, pilots one at a time and can be a passenger. Parked ships stay put. Fleet orders come after geography, time and switching ships are interesting on their own.

## Captain registration

**Sign at Ceres.** Start with the completed Interplanetary Merchant License or choose **Randomize** for a new draft. Edit the captain’s name and callsign, pick one of [ten portraits](ArtSource/Captains/PROMPTS.md), and choose a homeworld and background. There are five men and five women, from new pilots to veterans. Any portrait works with any origin.

The clock waits for **Sign license**. The benefit and opening balance update as you try different backgrounds. Signing saves the identity and applies the benefit once. Everyone starts on day 12 at Ceres Mining Station One with a Cicada, 68 units of fuel, two water and a spare machine.

| Background | Advantage | Opening balance |
| --- | --- | ---: |
| Belt Rat | 10% extra base pay on regular freight leaving Ceres | 1,600 cr |
| Former Courier | 15% extra base pay on regular Mail Pod contracts | 1,600 cr |
| Dockworker | 20% off new utility fittings, bringing the price to 1,920 cr | 1,600 cr |
| Corporate Expat | 5% off Meridian hulls, including a Mule for 4,750 cr | 1,600 cr |
| Independent Trader | 400 cr of savings from one of two origins | 2,000 cr |

Select your portrait or press **⌘K** to open the **Captain’s log**. The gold indicator means new mail. The log holds your signed license, port standing, illustrated introduction, correspondence and private work. Your name and callsign also travel on freight contracts and Starliner tickets. The first arrival at your home port brings a welcome, including a return to Ceres if you chose it as home.

### Two ways to become an Independent Trader

Choose **Off Watch** or **Under My Own Name** under **Independent Trader**. Both have the same starting funds. The source of the savings and the people who write to you depend on the choice.

#### Off Watch

*Earther · Former Terran Navy · Service savings*

> You grew up on Earth dreaming of cruising the Solar System. In the Terran Navy you passed over the cloud gardens of Venus six times. You never got a day ashore. When your term was up, you left the Navy, bought a Cicada and pinned the old garden postcard above the throttle. This time you get to decide how long you stay.

Earth is home for this origin. An old watchmate sends a message when the license clears.

> “Four in the morning. I’m on watch. Bet you’re wide awake anyway. Send me a postcard from those gardens.”

Reach Venus by ship or Starliner, then open the log to send Tamsin a postcard. The message stays in the personal channel.

> “The coffee was terrible. I stayed for a second cup.”

#### Under My Own Name

*Young captain · Player’s choice of homeworld · Saved dock wages*

> Your family runs two little freighters. You grew up doing sums on the backs of manifests and sleeping through cargo transfers. The day you qualified, they offered you a berth. You turned it down, bought a Cicada with the money you’d saved working the docks and applied for a trading license of your own.

The family stays close. They send a message from the galley on departure day.

> “Send us a copy of your first paid invoice. Your dad’s already bought a frame. Says it was on sale.”

Your family frames the first paid invoice. Once you earn a repeat customer, both family ships are booked and a regular needs a hand. **Family overflow** offers one optional paid load. The departure and cargo depend on where you take the job. The two family ships stay under family command.

> “We’ve got a buyer asking for you by name. What’s your rate, Captain?”

**Playtest.** Check the Earth constraint when switching origins and randomizing. Previewing a background never grants funds. Signing and reloading preserve one bonus, one identity and the right correspondence. Either origin can play the [opening deliveries](ECONOMY_PLAN.md#play-the-first-two-deliveries) without following its personal story.

### Regular customers

A paid contract earns one delivery at the receiving port. The first makes you **Known**. The second makes you a **Regular** and earns 5% more base pay on future standard freight bound there. This adds to the Belt Rat or Former Courier rate before rounding down to whole credits. The job and receipt show the amounts. Private and Wire deliveries count toward standing and pay their own posted rates. Spot sales, passenger visits and missed deadlines earn no delivery credit.

After [Arcadia coolant](ECONOMY_PLAN.md#play-the-first-two-deliveries), Mars offers two ways to meet a regular customer.

| Customer | Introduction | Private work |
| --- | --- | --- |
| Imani Vale | Shorten the Ceres conveyor outage with [Belt Three spares](WORLD_EVENTS.md#fly-a-repair-run) or complete two deliveries to Ceres | Three shipments of water from Ceres to Mars. Take 10 in the Cicada or 20 in a freighter. Each paid shipment uses one allocation. |
| Elara Finch | Deliver **Lunar tug reserve** or complete two deliveries to Earth-Luna | Carry six Mail Pods to Mars on **Finch’s express**. |
| Cassian Rook | Finish **Finch’s express** | Take four crates of priority spares from Mars to Ceres. |

Select a private job in the log to review the board. The **Sign by** date belongs to the current posting. If you let it lapse, the customer can offer fresh terms later. Stock, hold size, buyer capacity, disruptions and reachable deadlines affect which jobs appear. You still buy the cargo, refuel and sign on departure. The relationship travels with the captain through ship exchanges, parking and passenger trips.

See [Adding freight and recurring customers](ADDING_FREIGHT_AND_STORIES.md) for a worked example of a follow-up contract. The introduction, conditions, cargo, payment, allocation and thank-you letter live in the content package.

A booked flight, approved route or Starliner trip can finish while the game is closed. Pause holds the game at the same instant through relaunch. The simulation uses elapsed time at ×1 through the final arrival and leaves the next decision to you. A fresh docked absence advances up to 365 game days. The [career tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/MerchantCareerTests.swift) compare foreground trips with overnight arrivals and repeat loads of the same checkpoint.

## 1. Start small and keep a reason to fly the starter

Keep the Cicada as the fast, inexpensive puddle jumper. Its 24-unit hold is tiny beside a bulk carrier and still fits ten water plus two for spot sale. The standard 1,600 cr opening remains a useful teaching run. A smaller starting hold would require retuning both that load and the first signed lane. Two deliveries unlock a choice between extra hold and extra range at a standard price of 2,400 cr.

Give each hull a job where it earns its keep. Every yard shows usable volume, tank, full-load fuel, first available intercept, net per trip and net per day on a route the player selects. Compare empty and loaded departures. A slower ship can miss a bonus even when its per-unit costs look better.

### Four regional builders

| Builder | Visual identity and design priorities | New hull dealers |
| --- | --- | --- |
| Kite Packet Works | Short ivory fuselages, amber canopies, exposed radiators. Quick turnarounds and low empty mass. | Ceres, Mars, Earth-Luna |
| Meridian Freight | Blue steel box frames, detachable box pods, easy access to common components. | Mars, Earth-Luna, Venus |
| Caldera Heavy Industries | Dark trusses, high-visibility lift points, open ore bins. High throughput and long braking arcs. | Mercury, Ceres, Callisto |
| Pelagic Orbital | White insulated cylinders, turquoise piping and deep tanks. Cold storage and long coasts. | Venus, Callisto |

Stock is a list of models per yard. The dealer table below is authoritative for each model. A captain can compare any model at a distance, choose a dealer and set a destination. Buying, trading in and boarding happen locally. Every port still pumps fuel and provides recovery. Listed dealers have reliable stock. Limited production is a future experiment.

| Builder and model | Role | Hold | Tank | New price | Sold at | What it gives up |
| --- | --- | ---: | ---: | ---: | --- | --- |
| Kite Cicada | Starter packet | 24 | 80 | 3,000 | Ceres, Mars | Small lots, one utility slot |
| Meridian Mule | Small freighter | 40 | 88 | 5,000 | Mars, Earth-Luna | Slower loaded departure, expensive Express burn |
| Kite Swift | Priority courier | 14 | 94 | 7,800 | Earth-Luna | Tight hold, runs on punctuality premiums |
| Pelagic Skiff | Cold-chain packet | 28 | 104 | 9,600 | Venus | Insulation eats hold, cooling adds running cost |
| Meridian Caravel | Medium freighter | 76 | 116 | 14,000 | Venus, Earth-Luna | Higher fixed burn cost, scarce full-size orders |
| Caldera Gantry | Industrial carrier | 96 | 134 | 19,500 | Mercury, Ceres | Economy and Standard only, dear to reposition empty |
| Pelagic Sounding | Outer-system tanker | 60 | 175 | 24,000 | Callisto | Dedicated cell bays, high purchase cost, tank fuel stays separate |
| Caldera Massif | Deep-space ore hauler | 240 | 220 | 42,000 | Ceres, Callisto | 216 bulk-only units, 24 general units, Economy only |

**First purchase.** The trade allowance is 70% of the stock hull price at 90% condition or better. See the [ship guide](SHIPS_AND_STARLINERS.md#wear-and-service) for wear, used stock and service terms. At 3,374 cr after a sample pair of deliveries, trading a 2,100 cr Cicada toward a 5,000 cr Mule leaves 474 cr. The dealer shows the included fuel and a sample load that fits the remaining wallet, or a warning when it cannot find a profitable one. Save another 1,626 cr to buy the Mule outright and retain the packet, plus money to operate. A third option spends 2,400 cr on the existing freight rack, giving 32 hold but reducing the tank to 68. Playtest for a real choice among all three.

**Balance with the freight network.** The Cicada and Mule share general work. The Swift carries priority mail and the Skiff takes timed refrigerated orders. The Sounding has cell contracts of 56 and 60 units at Callisto. Industrial orders, ore production and refinery demand support the larger holds. Big hulls need deep buyers, long contracts and smaller loads for the return trip. Use the existing per-unit scarcity curve, so unloading a hundred units into a thin market moves the bid.

**Flight model.** Give each hull an empty mass, rated payload, drive efficiency, allowed burns and transfer-time range. Model the extra fuel consumed by loaded mass. Search the allowed departure and arrival times with the orbital solver. Calculate the intercept and fuel together. Scaling a completed quote's ETA would put the ship and moving destination at different positions. Keep an affordable path out of every dealer port for its stock hulls.

## 2. Own ships in places

- The captain has exactly one location. They can be at a port, flying one hull, or travelling on a booked passenger itinerary. Being docked with no active hull is valid. Store a separate berth or voyage for each ship. The existing `ownedShips` dictionary already supplies stable ship IDs.
- A port's **Hangar** lists local hulls first. Each remote hull shows its actual station, hold, installed equipment, fuel and the next passenger connection. **Board** switches to an uncrewed local ship. **Book passage** opens the ticket for a remote one. Disable cargo, pump and ship-departure controls while on foot. Keep quotes, local dealers, reports and the passenger desk available.
- Fuel, lots, FIFO cost, fittings and unsold arrival cargo belong to a hull. Scope arrival sales and fuel purchases to that hull and its voyage. Cash, the receipt archive and reputation belong to the captain. An inactive ship earns nothing and pays no surprise storage fee during the initial release.
- Buying creates a uniquely identified, locally berthed ship. Quote the starting fuel and include it in the sale price. Trading in requires the old ship at the same yard, no active contract, no cargo, and an explicit disposition for its fittings. Transfer reusable equipment to local storage. Show the trade credit, payment, included fuel and final balance in one confirmation. Commit the exchange atomically. Do not allow repeated buybacks to create fuel or credits.
- Keep at least one usable owned ship, except during an atomic replacement. Free local boarding, a guaranteed route back to an owned ship, and the existing sponsored flight once aboard cover three different ways to get stuck. Pay the existing 120 cr only for a completed sponsored delivery.

## 3. Buy a Starliner ticket

A Starliner sells seats, including to the player. A ticket moves one named person and their personal effects. Their ship, freight, stored fittings and ship fuel stay at the departure berth. Passenger passage creates a fare entry in cash flow. It grants no freight revenue, fitting credit or remote sale.

### First timetable

Operate both directions on absolute multiples of the listed interval at 00:00, using the game's epoch. Show the earliest and the cheapest itinerary, including intermediate waits. Begin with flat fares and dependable public service. One missed connection should never cost another ticket.

| Route, both directions | Interval | Fare per seat | Sample flight time in days, excluding waits |
| --- | ---: | ---: | ---: |
| Mercury ↔ Venus | 30 days | 85 cr | 65–187 |
| Venus ↔ Earth-Luna | 30 days | 90 cr | 133–334 |
| Earth-Luna ↔ Mars | 45 days | 120 cr | 229–621 |
| Mars ↔ Ceres | 60 days | 150 cr | 508–1,408 |
| Earth-Luna ↔ Ceres | 90 days | 165 cr | 409–1,313 |
| Ceres ↔ Callisto | 90 days | 230 cr | 1,252–3,527 |

**Example ticket.** On day 12, park at Ceres and pay 150 cr to board the day 60 sailing to Mars. The wait is 48 days. Standard burn gives arrival on day 643 at 22:01:25. That is nearly 632 days away from your ship, about 6.3 seconds at ×100. The day 101 cutoff for signing the opening job will have passed. The player sees this consequence before paying. The packet is still at Ceres when the captain steps off at Arcadia.

**Timetable check.** I sampled each direction on every scheduled day from the first positive multiple through day 3,650, inclusive. Using the current [transfer planner](Packages/SpaceTraderKit/Sources/GameCore/GameTransferPlanner.swift) with Standard burn and a separate full 250-unit tank, all 926 quotes were in range. The largest requirement was 167 units on Mercury–Venus. Flight ranges are rounded to the nearest day. The [timetable test](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/CaptainTests.swift) repeats this check. It assumes independent liner departures and says nothing about available seats, fleet size, or profitability. Repeat the survey when drive parameters change.

### Booking and travel rules

1. **Quote.** Build a graph from published sailings. For each leg, evaluate the actual departure with the liner's performance. Skip infeasible sailings. A connection needs one game day to transfer. Find the earliest arrival across several subsequent departures because a later launch can arrive first. Also show the lowest total fare with arrival time as the tie-breaker. Show each leg, the total fare, wallet after purchase, locked dates, local ships at the destination and open offers that will close en route.
2. **Confirm.** Require a docked, available captain and an affordable itinerary. Recompute at confirmation. If terms change, return the new quote for review with no charge. Reserve every leg and debit the total once. Unboard the local hull and record its berth. Waiting is part of the ticket. Allow a full refund before the first departure. Once airborne, finish the reserved itinerary. A future disruption should reroute at carrier expense.
3. **Ride.** Show the same moving intercept and time controls as a freight flight. Show the next connection, the arrival time and the location of the parked ship. The simulation keeps advancing all markets and jobs. Waiting through connections can use ×1, ×4, ×10 or ×100. A relaunch advances at base speed through booked connections, stopping at the destination. Save the itinerary, current leg and fare receipt. Replaying arrival or a connection must never debit the account twice.
4. **Arrive.** Open the destination hangar on foot. Choose a local ship, inspect the local dealership or take another liner. A passenger arrival leaves the freight ledger and unsold manifests intact. After boarding, show exactly which ship is under command.
5. **Get home.** If the captain has no usable local ship and cannot afford the cheapest trip to any available owned hull, offer a nontransferable standby ride to that hull. It uses a real scheduled itinerary, costs the remaining wallet up to the normal fare, carries no cargo and cannot be resold. The authority covers the shortfall directly. Future network events should keep a fallback sailing to a home berth. A stranded player can always get back aboard and use ordinary sponsored recovery.

A hired captain later buys a seat from the same timetable and needs the same travel time. The employer pays the fare and wages. Show that captain as unavailable until arrival. A scheduled pickup reserves its hull so two captains cannot claim it. Start with a single instructed trip that stops for review at the destination. Add standing orders, fuel budgets and unattended routes only after this works.

## 4. Give the system a pulse

The [live event guide](WORLD_EVENTS.md) explains how to use the Wire, compare affected goods and delivery times, and read archived outcomes. The four examples below were the initial design targets. The shipped catalog also includes labor disputes, food relief, new settlements, the Grand Relay, industrial discoveries and salvage.

| Scale | Situation and first signal | Economic effect to test | Visible consequence and resolution |
| --- | --- | --- | --- |
| Station | An ice conveyor fails at Ceres. Imani Vale reports a parts shortage. | Reduce water output for 180 days. Issue one machinery repair order with a reachable cutoff. | Idle loaders and amber service lights. Delivering parts shortens downtime and triggers a reopening message. |
| Planet | A dust season disrupts the Martian surface farms. Arcadia posts a forecast two transfer windows ahead. | Temporarily increase food demand at every Mars port. Fund a priority supply order from Earth-Luna. | Haze over the planet, extra food containers at the dock, and a receipt explaining the bonus. The effect tapers as reserves recover. |
| Regional | A Venus lift outage cuts exports to Mercury. Sera Kade requests extra deliveries. | Reduce Venus food supply. Mercury's dwindling reserve brings forward a provisions order, while Venus bids for machinery. | A visible repair meter at the aerostat. Deliveries restore service and reduce the shortage downstream. |
| Solar system | A forecast solar storm prompts a coordinated reserve build. | Stagger demand for propellant cells across all six ports. Offer a small number of pre-funded rush orders. Leave regular pump fuel and essential passenger service available. | An overlay on the flight map, local preparedness messages and a staggered drawdown. No sudden mid-flight fuel bill. |

**Make response times playable.** A short incident rewards a player already nearby. Long-haul relief needs advance notice. At posting, solve for eligible origins, stock, tank capacity and an achievable arrival. Set the delivery deadline after at least one feasible intercept plus loading time. If the shortage would end sooner, use a local sale, a later replenishment order or a news-only item. Show the ETA against expiry before asking a player to pay for passage.

**Example bulletin.** “Arcadia's food reserve has fallen below target. Earth-Luna is loading six pallets. Your earliest arrival beats the relief cutoff by 31 days.” Build those numbers from the live offer and forecast. A captain at Callisto who cannot get there in time should see the downstream opportunity instead of the same call to hurry.

### Keep events accountable

- Store a stable event ID, cause, affected stations and goods, announcement, start, recovery and end times, finite relief budget, progress and cooldown. Use a seeded calendar for weather and thresholds for shortages. Start with at most one active local shock per commodity at a port and one system event at once. Suppress the opening tutorial disruption until the first delivery.
- Change physical production, consumption or outside freight in the existing fixed-point stock update. Derive the price from stock. Avoid an extra arbitrary price multiplier. Cap relief funding and use one shared remaining target for all ports involved. Contributions reduce the shortfall exactly once. Apply a cooldown before a similar shortage can recur.
- At equal timestamps, settle the preceding interval's stock flow, then contractual arrivals and reservation releases. Resolve passenger transitions and event contributions in stable ID order. Apply phase changes for the next interval and refresh the board and news last. Quotes, fast-forward, offline reconciliation and live ticks must use the same ordered transitions.
- Preserve signed freight terms, reserved warehouse space, paid itineraries and accepted trajectories. Uncommitted quotes can change. Forecast announced effects and flag unknown future stock. Attribute changed bids and payouts to their causes in the receipt and away summary.
- Put the most consequential local update in port control, a small cause beside the affected market row, and a dated item on the selected route. Let a captain open a chronological history. Ambient departures and dock work can echo real trades and scheduled flights. They never create another stock movement themselves.

## 5. Delivery sequence and tests

Slices A through D are playable. The [event survey](Packages/SpaceTraderKit/Sources/EconomyReport/EventSurvey.swift) checks each stock hull in the changing markets. Slice E remains a future experiment.

| Slice | Playable result | Proof before expanding |
| --- | --- | --- |
| A. A place for every ship | Keep the existing starter. Separate captain location, active boarding, per-hull berth, inventory, fittings and receipts. Add local boarding and a hangar view. | Switch between two local ships and relaunch. Fuel, FIFO lots, sale rights, installed parts and ledger totals stay correct. Reject remote actions and simultaneous ownership of a berth and a voyage by one hull. |
| B. Two hulls and a ticket | Sell the Mule on Mars and Earth-Luna. Support trade-in, outright purchase, free local boarding and paid Starliners. | Park on Mars, travel on foot to a ship at Ceres, return and find the same cargo. Test no local ship, zero cash, an interrupted connection, midnight, cancellation, missed quotes and a 365-day resume. A double tap charges once. |
| C. One living trade lane | Ship a Ceres outage, a relief offer, its visible repair and the recap. Use the existing portrait channel and flight preview. | Compare a single time jump with small ticks across onset, repair, delivery and recovery. The same input produces identical stock, news, cash and open offers. |
| D. Regional specializations | Test the eight playable hulls and their freight against planetary, regional and system events. | Extend the [network survey](Packages/SpaceTraderKit/Sources/EconomyReport/NetworkSurvey.swift) with loaded hulls, waits and event phases. Check median net per day, worst cash reserve, rescue availability and whether any hull dominates every lane. Remove unreachable offers. |
| E. First employee | Send one hired captain by Starliner to one parked ship and authorize one load and destination. | Test cancellation before departure, reserved hulls, insufficient fare or wages, unavailable relief cargo and offline arrival. Stop for instructions on any failure. |

Keep the game state and time transitions in `GameCore`, yard catalogs and event definitions in `GameContent`, physical trajectories in `OrbitalMechanics` and durable itinerary and event snapshots in `GamePersistence`. SwiftUI presents quotes and submits commands. SpriteKit reflects the resulting state. The signed license, ship ownership, passage and personal log use schema version 5.

**First playtest question.** After buying a Mule, does someone voluntarily pay to get back to the Cicada for a time-sensitive job? If no one does, improve packet economics and passenger access before adding another tier of freighters.
