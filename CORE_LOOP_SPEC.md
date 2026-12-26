# Core Loop Implementation Spec

The nine-port trading game combines a [captain’s career](CAPTAINS_AND_EVENTS.md#captain-registration), orbital transfers, a [freight economy](ECONOMY_PLAN.md), [ship ownership and passenger travel](SHIPS_AND_STARLINERS.md).

This milestone turns the Ceres trading-room prototype into a small, complete game loop:

```text
Sign a license at Ceres -> dock -> compare orders and spot buyers -> load cargo -> plan and refuel
     -> wait or sign and depart -> travel -> settle -> sell or carry -> refit
     -> buy, trade in or park -> take a Starliner -> board a local ship
```

Nine ports have distinct economic roles.

- Ceres Mining Station One: gritty belt logistics and water extraction.
- [Vesta Quiet Works](ORBIT_SETTLEMENTS.md) turns ore into bearings for construction and repairs.
- Mars Arcadia Exchange: corporate industrial port with military undertones.
- Earth-Luna Gateway: prosperous, retro-idyllic commercial gateway.
- Mercury Helios Forge: a solar foundry with strict industrial protocols.
- Venus Aerostat Exchange: a cloudborne mercantile habitat with civic gardens.
- Callisto Freeport buys Titan methane and makes polymer film beside the Jovian ice plant.
- Titan Stillwater ships methane in exchange for bearings and helium.
- Neptune Far Sound separates helium, builds pumps and needs film, metals and chips.

The milestone is complete only when the player can repeatedly trade among the network, orbital timing changes the quality of a route, the game survives a relaunch, and low fuel or low cash cannot permanently trap the save.

## Player-facing rules

### One authoritative state machine

The captain has exactly one location.

- **Docked aboard** a local ship, the captain can use all port services and plan a departure.
- **On foot** at a station, the captain can inspect reports, board a local ship, visit the yard or book a ticket.
- **Flying** a personal ship locks the cargo and fuel until arrival. The freight receipt opens at the destination.
- **Checked in** for a Starliner locks an itinerary from the gate to the last stop. The captain arrives on foot.

A boarded hull follows the captain and has no separate berth. Every other hull has one station ID. Parked ships retain their fuel, cargo lots, refits, unsold arrival rights and fuel purchases. They travel only under the captain’s command. A transition emits a single arrival event when the last intercept is reached.

The UI reads this state and sends commands. SwiftUI and SpriteKit never mutate credits, cargo, fuel, time, journeys, or markets directly.

### Core decisions

At each port the player decides:

1. Which goods are locally cheap or scarce elsewhere.
2. How much cargo space to commit while preserving cash for propellant.
3. Whether to depart now, wait for better alignment, or choose a more aggressive burn.
4. Whether the expected sale margin justifies fuel cost and elapsed market time.

The planner must show consequences in player language: departure, arrival, flight duration, tank fuel required, arrival reserve, alignment quality, and warnings. It may expose the simplified orbital values as optional detail, but must not require the player to calculate them.

## Authored content for the first network

The fourteen standard goods are Water, Food, Machinery, Propellant Cells, Iron Ore, Mail Pods, Bearing Sets, Silicon Wafers, Refined Metals, Microchips, Liquid Methane, Liquid Helium, Polymer Film and Cryopumps. A [permanent industrial charter](ORBIT_SETTLEMENTS.md#the-cold-chain) can add a local product to every exchange. **Propellant Cells** occupy cargo space. The separate tank service has its own price and supply.

| Port | Exports / surplus | Imports / shortage | Service identity |
| --- | --- | --- | --- |
| Ceres Mining Station One | Water, Refined Metals, Iron Ore | Food, Machinery, Mail Pods | Cheap water and practical belt logistics |
| Mars Arcadia Exchange | Propellant Cells, Machinery, Microchips | Water, Food, Silicon Wafers, Refined Metals | Competitive fuel and industrial supply |
| Earth-Luna Gateway | Food, Machinery, Mail Pods | Water, Propellant Cells, Iron Ore | Stable manufactured goods and expensive services |
| Mercury Helios Forge | Propellant Cells, Machinery | Water, Food, Iron Ore, Mail Pods | Foundry orders, costly tank propellant and solar industry |
| Venus Aerostat Exchange | Water, Food, Mail Pods | Propellant Cells, Machinery, Iron Ore | Balanced inner-system services and agricultural supply |
| Vesta Quiet Works | Bearing Sets, Silicon Wafers | Iron Ore, Water | Precision tools for Belt and Martian industry |
| Callisto Freeport | Water, Propellant Cells, Polymer Film | Food, Machinery, Liquid Methane | Jovian connection to the outer ports |
| Titan Stillwater | Liquid Methane | Bearing Sets, Liquid Helium, Cryopumps | Cooperative lake works and a Narwhal dealer |
| Neptune Far Sound | Liquid Helium, Cryopumps | Microchips, Polymer Film, Refined Metals | Seasonal gas contracts and the Leviathan dealer |

Each port supplies these parts of the catalog.

- A market rule for every listed commodity.
- A tank-propellant price.
- Freight requests linked to destination shortages.
- A visual theme and semantic asset identifiers.

Initial prices and orbital phases must be tuned so each starter can make at least one sensible trade from Ceres without prior waiting, while waiting or choosing a different burn can improve the result.

## Economy mechanics

### Market rules

Every station and commodity has authored parameters:

```text
base price
target stock
storage capacity
production per game day
consumption per game day
minimum and maximum price multipliers
scarcity sensitivity
```

Apply one fixed-point update at every absolute game midnight. Add local production, subtract consumption and add outside freight equal to the target shortfall divided by the local freight horizon (default 365 days), truncated toward zero. [Connected factories](ADDING_ECONOMY.md#settlement-and-forecasts) allocate stock once per day and share it with the market. Work in thousandths. Clamp stock to the available warehouse, excluding signed reservations. The integer recurrence can stop once it reaches a fixed point.

### Trading

Price each consecutive unit on the scarcity curve at the midpoint of the stock change. Charge 103% rounded up on purchase and pay 97% rounded down on sale. A split order matches a batch order. Checks include location, ship identity, time, stock, warehouse room, hold volume, cash, cost lots and overflow. The command applies the complete transaction to a copy and commits only on success.

Show the ask and bid, local stock, hold units, local pressure and available receiving space. Preview whole-order totals and effective prices. The market lists reachable buyers and estimates trip net with the proposed purchase.

### Delivery orders and accounting

Each [freight lane](ADDING_FREIGHT_AND_STORIES.md) has a permanent ID. A posting combines issuer, lane and time. Repricing updates unsigned work only. If approved terms change, the ship stops at the affected berth before spending. The signed manifest holds the original rate, premiums and deadlines through delivery.

The board posts on arrival and every 90 docked days. Signing and departure are atomic. An order needs an eligible hull, sufficient goods aboard, space in the receiving warehouse, an open offer and an achievable deadline. Ordinary dedicated cargo can overflow into general space. Storage-restricted items must fit together in a compatible bay. Methane and helium share a single cryogenic capacity. The same stowage check covers a manual buy, a scheduled load, a saved manifest and a refit. A wait advances the board before the player signs. The accepted manifest captures the full terms, cargo costs, expected proceeds, fuel and dates. An eligible job, public passengers and spot goods can share a crossing.

[Through freight](VOYAGE_MANIFESTS.md#how-the-game-enforces-the-plan) signs at the pickup port. Its lots and the buyer’s warehouse space stay reserved through intermediate stops. Preserve each lot’s original cost and check eligibility at the actual departure. Returning to a port creates a separate stop with its own instructions. Parking a ship leaves any signed cargo with that ship.

Settle at the exact intercept after production and before posting new demand. The best eligible bonus is inclusive. A missed deadline leaves the goods aboard for a spot sale. Sales use the oldest free lots first. The receipt charges the fuel burned at origin replacement cost once and keeps unsold basis with the cargo. Actual fuel purchases appear in the cash ledger.

### Arrival and accounts

[ArrivalReport](Packages/SpaceTraderKit/Sources/GameCore/ArrivalReport.swift) follows the last voyage of the ship aboard at this dock. A fresh arrival gets one hail from the authority. Reviewing a parked hull or returning to the tab only retrieves its receipt. A running order keeps the dispatch channel. On a Starliner the captain receives a ticket receipt and remains on foot. At a cutter the shift statement records ore kept or sold.

- **Keep all** compares new work with the current hold. Compare a sale of selected quantities or all available goods against that starting point. The [comparison](VOYAGE_MANIFESTS.md#deciding-what-to-sell) uses the remaining inventory and projected cash on a copy. Only a confirmed bid can change the hold. Signed lots continue to their buyer.
- **Sell** submits the journey and the quoted quantities, cost lots and proceeds together. A change to any bid rejects the sale before clearing the first item. When the dock has room for only part of the load, the rest keeps its cost. Later purchases cannot slip into this sale.
- **Receipt** records the original deadline, estimate and ship inspection. Later spot sales update the realized net on that voyage. An order's completion report retains the result at the time the order ended.

[Accounts](Packages/SpaceTraderKit/Sources/GameCore/CaptainAccounts.swift) derives these figures from the current save. It holds no independent transaction history.

| Display | Calculation |
| --- | --- |
| Wallet change | Sales, deliveries including fares and shifts, and trade-ins less all purchases, service, equipment and tickets. Pending order caps are a separate estimate. |
| Total assets | Current wallet plus condition-adjusted hull trade-in values and original cost of lots on all owned ships. Excludes equipment, tank contents and anticipated payments. |
| Trip net | Proceeds less cleared cargo cost, fuel burned and fees. A shift deducts its consumed supplies and round-trip fuel. Kept ore has zero purchase cost. |
| Per day | Trip net divided by elapsed flight days, including cutter work. The route planner also counts the wait before launch when comparing future opportunities. |

Merge the eight most recent voyage and shift receipts by arrival time, then show the last eight in chronological order. Omit commercial tickets, which are personal transport expenses. The register uses each ship’s career record. Trade-ins can leave a past voyage in the chart after its ship leaves the register.

### Simulation reports

Each successful [command](Packages/SpaceTraderKit/Sources/GameCore/CoreLoopCommandHandler.swift) produces a state, a receipt and a [report](Packages/SpaceTraderKit/Sources/GameCore/SimulationReport.swift) after reservations and watches have settled. A rejected transaction keeps the old state and an empty report. A preview returns the same values without sending notifications or writing a file.

- Keep every journey, ticket and tender arrival in chronological order. Read new order messages from the bounded captain’s log. Coalesce other changes to a set of signals, including departures, correspondence, local news and the individual settlements that changed.
- [Offline reconciliation](Packages/SpaceTraderKit/Sources/GamePersistence/OfflineReconciler.swift) uses the restored save as its baseline. It includes any dock time left after an interrupted route. Saving that result and reopening at the same wall time emits nothing.
- [GameTimeline](SpaceTrader/App/GameTimeline.swift) owns the foreground timer, interpolation and window holds. It asks the store to advance the simulation through commands and respects the actual stopping time. The store publishes accepted state and hands important crossings to [CareerCheckpoints](SpaceTrader/App/CareerCheckpoints.swift), which owns the writable slot, recovery copy and error notices.
- [ReturnReport](SpaceTrader/App/ReturnReport.swift) composes the recap from the saved and final snapshots. Audio chooses one cue independently. An order stop takes priority over a purchase, departure or price alert. Silencing the game cannot affect progress or the recap.
- [TradingForecasts](SpaceTrader/App/TradingForecasts.swift) prices a hold and the result of a proposed sale separately. The Ledger can compare the two and rank the same choices again without launching a ship. A change to sale quantities, captain or trade conditions invalidates the affected preview. The command handler checks the live terms again before spending credits.

### Choosing and executing a load

[LoadScope and LoadCriteria](Packages/SpaceTraderKit/Sources/GameCore/LoadDecision.swift) separate the work a desk can consider from the checks a departure has to pass. A standing line takes one kind of work per flight by default. A captain who allows all public work can also allow passengers to share an ordinary freight delivery to the same port. Recheck the combined manifest against the ship, both deadlines, the cap and the reserves. Settle two payments on one flight. Keep the order of tied options stable. Choosing a different first delivery changes which postings and bids the ship sees next.

[OrderRun](Packages/SpaceTraderKit/Sources/GameCore/OrderLifecycle.swift) carries the current phase of the instruction. While the ship waits for a better bid, the flight has already landed and the buyer owes no second payment for the signed job. A route held for review has no authority to launch, spend or sell. Restoring a save checks that its instruction, phase, ship and journey agree. A fixed route also has to match the berth and flight number.

An active run has exactly one instruction key. Keep `instruction` for every line beta 24 understands. Use `extendedInstruction` for a circuit or a line that permits combined loads, two-leg ranking or empty flights. The older reader needs the original key and will refuse a run it cannot honor. The new reader also rejects both keys together and terms stored under the wrong key.

When the captain [weighs the next leg](Packages/SpaceTraderKit/Sources/GameCore/StandingNextLeg.swift), rank at most four eligible departures using a projection of the public board at the next stop. Dispatch only the first flight. On landing, search again under the remaining time, flight count and funds.

With no eligible paid departure, a [budgeted empty flight](Packages/SpaceTraderKit/Sources/GameCore/StandingRepositioning.swift) can follow the fixed route. Require room for a paid flight afterwards and evidence that the two flights together could clear the profit floor. Never fly empty twice in a row. Deduct the larger of outlay and economic cost from the allowance once on departure. The allowance constrains the flight and creates no additional cash transaction. Cancelling during that flight leaves the charge in place.

A [saved strategy](Packages/SpaceTraderKit/Sources/GameCore/StandingPresets.swift) belongs to one career. Loading rotates a fixed route to the current berth without changing which port follows which. A berth outside that route cannot load it. Replacing or deleting a strategy requires the exact version the captain reviewed. Approval copies the terms into the running order. No later edit changes that copy.

The [standing activity record](Packages/SpaceTraderKit/Sources/GameCore/StandingActivity.swift) counts each landing once from the manifest. The last time a load failed to qualify, its cause, port and outcome stay available through log rotation. Repeated checks at one berth update that wait. A save from an older build can have an earlier count of flights or waits without this detail.

The [order account](Packages/SpaceTraderKit/Sources/GameCore/OrderRecords.swift) counts a run from approval through its final entry. Add freight, fares and spot sales, then subtract purchases and service to get the change in cash. For profit, subtract service once from the settled legs’ realized net. The account outlives the 48 recent messages. When an older save has a run in progress, counting starts with the first new entry. Only accounts that start at approval qualify for a full-run breakdown. The offline report uses the change since the last checkpoint.

### Public cabin service

[Passenger routes](Packages/SpaceTraderKit/Sources/GameContent/PassengerRoutes.swift) use the port, world seed, current shift and live events to post groups. Each has a contact, purpose, seat and luggage requirements, check-in window, fare and early bonus. A quiet gate can open with a relief crew due on the next shift. A port's only local connection always has an immediate posting. The ship and wallet affect feasibility, never the posted price.

Each leg has one destination. A public cabin reservation can contain whole parties from one posting. Parties board and leave on that leg even when freight is due later. A private charter carries its own guest directly to the agreed port and excludes public bookings. Add each public traveler and checked case to flight payload. Only cases consume general hold volume. Refits change usable space and range. A dock strike permits one hold unit of luggage.

Validate the current posting before accepting a flight or its itinerary. Keep the signed names, rates and cutoffs across shift changes, later quotations and saves. Recheck seat capacity, service range, luggage, connection, fuel and spending limits at boarding. A failed departure leaves the ship and wallet unchanged. Direct boarding retains the captain’s own cargo. Route orders can set an explicit sale floor for it.

Pay only on arrival. Through the early deadline, pay the base fare plus each party’s quarter-fare bonus rounded down. Through the final connection, pay the base fare. Reject departures already known to miss the connection. A late party owes nothing. Attribute fares within delivery income and count the crossing once toward purchase and fitting progress. Keep private charter income separate from its freight component.

### Ownership and outfitting

The [regional catalog](Packages/SpaceTraderKit/Sources/GameContent/ShippingNetwork.swift) provides eighteen models from four builders across five price tiers. New hulls arrive empty with full tanks. A seeded [used exchange](Packages/SpaceTraderKit/Sources/GameCore/ShipExchange.swift) offers one surveyed hull per local model every 900 game days. Only an unsold serial can be purchased. The last three unclaimed trade-ins per station survive dealer rotations. The buyer sees the actual fuel, condition, history, offer and cost to restore and fill the tank.

A signed captain's first new or used purchase requires 25 paid trips. Count a paid cabin crossing, a signed payment on arrival, a round trip to a Belt claim on return, or the first paid sale of carried cargo on an unsigned or missed delivery. Keep the count after receipt rotation. A signed load with extra goods still counts once. Surrender, sponsored recovery, passage and local stock sales earn no progress. Medium, large and epic licenses require 40, 100 and 200 lifetime paid trips. Specialist purchases also check [endorsements](SHIP_PROGRESSION.md#collecting-and-qualifying). Existing owners retain access.

Buying outright parks the previous ship. Trading requires an empty hold. Revalidate the exact serial, listing, outgoing ship, equipment, station, allowance and wallet before committing. Strip both mounts into the local locker. The hull retains the fuel that fits its stock tank. Boarding is free.

The [ship record](Packages/SpaceTraderKit/Sources/GameCore/ShipOwnership.swift) follows the serial through sale and repurchase. Count voyages, loaded volume and wear once at arrival, including scheduled flights. Later sales update that ship’s proceeds and realized net. Keep previous owners’ totals out of the player ledger. Record the latest twelve registry and service changes. Name and paint are free at a local berth.

Wear costs 1, 2 or 3 points by burn plus one for flights over 180 days. Cooling can save a point, down to one per flight. Wear stops at 36%. The base trade allowance is 70% of catalog price. Each point below 90% deducts 0.4% of the serviceable parts value. By tier that value is 3,000, 4,500, 6,500, 10,000 or 15,000 cr, capped at the hull price. Used asking price adds 10% of the starter list price or 20% for higher tiers to the trade allowance. Fuel rate rises 1% for each started three points below 90%, up to 18%. Service costs 25 cr plus the serviceable parts value times missing points divided by 200, rounded up. A full overhaul restores 100% condition. Service never generates a profitable trade-in loop.

Each model inherits [builder systems](Packages/SpaceTraderKit/Sources/GameCore/ShipSystems.swift) from its maker. A supported part occupies one builder mount. Dealers sell the parts for their local models. Apply fuel and coast changes in the transfer request. An additional utility slot unlocks after two signed deliveries. Each mount charges [rigging](SHIPS_AND_STARLINERS.md#builder-systems) the first time it is used. Track the prepared mount with the serial. Stored hardware covers the part even when rigging is still due. A new utility fitting costs 2,400 cr, or 1,920 cr with the earned or inherited 20% parts discount. The freight rack adds 8 general hold units and removes 12 tank units. The auxiliary tank removes 4 general units and adds 18 tank units. The outfitter previews full-tank range and refuses a change that would discard cargo or fuel. A removed part can be reused once from that port’s locker.

### Refueling

`refuel` purchases integer tank units from the current station's service:

- It cannot exceed tank capacity.
- The player must be docked with the selected ship.
- Total cost is validated before credits or fuel change.
- The result reports units purchased and total cost.

Tank fuel is committed and deducted when a journey departs. The ship therefore cannot unexpectedly run dry halfway through a correctly planned transfer. The strategic danger is committing too much fuel or cash, or arriving without enough reserve for the next leg.

### Anti-soft-lock recovery

The game warns, but does not forbid, a departure that leaves little cash or arrival reserve. It does forbid a departure whose quoted fuel exceeds the current tank.

Check all immediate departures and suggested windows against cash, tank size and fuel aboard. If only a later flight is affordable, show its date, fuel budget and route at the dock. When none is affordable, or a player has no credits and no saleable goods, offer a sponsored Economy flight. The authority seals a one-unit package, supplies the fuel shortfall at launch and pays 120 cr on arrival. Any sponsored wait is explicit. The flight gives no fitting credit. Players can sell cargo or confirm a specified surrender to free room.

### Starliners

The [passenger planner](Packages/SpaceTraderKit/Sources/GameCore/Starliner.swift) searches ten bidirectional services using Standard transfers and an independent 250-unit tank. Check-in closes at departure. A connection requires at least one day. On each path, consider later sailings that might overtake an earlier one. Choose earliest arrival with fare as the tie-breaker, and cheapest fare with arrival as the tie-breaker.

Recompute at booking, reserve every leg, park the active hull and debit the whole fare once. A cancellation before the first departure restores the previous boarding state and the paid amount. Arrive on foot after the last leg. Receipts, cargo and equipment stay with their owners. If a captain has no local ship and cannot afford passage to any owned ship, offer the cheapest such ticket at the remaining wallet balance. The subsidy cannot be withdrawn.

## Orbital and transfer mechanics

### Position model

Mercury, Venus, Earth, Mars, Ceres and Jupiter follow fixed coplanar ellipses with the Sun at one focus. Each body keeps its authored epoch direction, size and period. The approximate eccentricities and perihelion directions are rounded from [JPL's planetary elements, Table 1](https://ssd.jpl.nasa.gov/planets/approx_pos.html) and the [JPL example elements for Ceres](https://ssd.jpl.nasa.gov/sb/elem_tables.html). The game uses a fictional starting alignment. Callisto Freeport follows Jupiter around the Sun.

Convert the initial true longitude to mean anomaly once per ephemeris. Advance the mean anomaly by elapsed time modulo the period. Solve Kepler's equation with bounded Newton steps and a bisection fallback, then rotate the position and velocity by the longitude of perihelion. The same calculation accepts integer game seconds and fractional display time. Legacy circular definitions decode with zero eccentricity.

### Transfer quote

A read-only transfer query accepts origin station, destination station, departure time, ship, and burn profile. It returns a complete quote containing:

- Origin, destination, and departure time.
- Arrival time and flight duration.
- Fuel required and projected arrival reserve.
- Current phase error and a readable alignment grade.
- Burn profile.
- Warnings and feasibility.
- The next more-efficient departure time, when useful.

Keep the planets on their Kepler orbits. The [transfer calculator](Packages/SpaceTraderKit/Sources/OrbitalMechanics/DeterministicTransferCalculator.swift) uses the unassisted Hohmann and Lambert flight to price fuel and search for better departure windows. Alignment, injection and capture effort still matter. A full tank buys range and the choice of a faster burn.

Career ships and liners use fictional sustained ion thrust. Use separation at departure in AU through 8.6 AU. For longer legs use the effective span `8.6 + 0.65 × ln(distance / 8.6)` to model a long continuous burn. Multiply the square root of the effective span by the ship’s drive factor and the burn multiplier, then add two days for departure and capture. This keeps older schedules intact and places a full Ceres–Neptune ore flight near one game year. Economy uses 1.15, Standard 1 and Express 0.78. A loaded bulk freighter slows down. A packet holds its schedule and spends more fuel as cargo comes aboard. Tune the hull and parts in the [ship catalog](ADDING_SHIPS.md).

At the quoted arrival, sample the destination again. The [trajectory](Packages/SpaceTraderKit/Sources/OrbitalMechanics/TransferTrajectory.swift) takes the shorter arc of the minimum-energy Lambert ellipse between those two positions and scales flight along it to the promised time. The map and speed readout follow that same curve. The unassisted reference still solves the elliptic transfer using [Izzo’s formulation](https://arxiv.org/pdf/1403.2705). Keep the stations and timestamps of a signed journey through reloads and balance changes.

### Flight display

Use a common logarithmic radial scale for orbits, ship, departure point and intercept. Fit the view to the farthest planet or the highest point reached on the selected flight. Sample the path more densely where projection or velocity bends the line. Orient the current hull or Starliner along the projected tangent. The dashed plan becomes a solid track behind the ship. At rendezvous the ship, intercept and destination coincide. Display solar distance and flight speed in physical units independent of the map scale.

Tap a planet, label or destination button to select a route. Preview the current quote or the suggested departure, then pause, scrub in either direction or replay. Switching burns in a preview preserves the launch date, relative progress and playback state. A preview holds a read-only quote. The dock clock continues unless the captain pauses it. Return to Live to wait or commit. Reduce Motion starts previews paused.

SpriteKit and the countdown sample one monotonic clock. Only game commands advance simulation time, markets and saves. Commit whole seconds at each checkpoint, settle the previous rate when speed changes and shorten the final interval to meet the promised arrival. Backgrounding and relaunch both use base speed through approved waits and connections, stopping at the first unapproved decision. An explicit pause survives both.

### Burn profiles

| Profile | Fuel | Flight time | Purpose |
| --- | ---: | ---: | --- |
| Economy | lowest | longest | Preserve fuel and cash |
| Standard | balanced | baseline | Default comparison |
| Express | highest | shortest | Beat time pressure or a changing market |

Fuel is calibrated for the Cicada's 80-unit tank. Start with seven units per km/s of benchmark velocity change. Apply a profile factor of 0.75, 1 or 1.35 and multiply by one plus two penalties. The squared phase error contributes up to 75% and excess departure and capture effort contributes up to 15%. Scale by the dry mass plus occupied hold volume divided by drive rating. Apply the model’s Express surcharge if relevant. Include the sealed crate when quoting sponsored service. Round up once at the end. The planner distinguishes topping up at port from exceeding tank capacity.

Search up to 1.15 relative orbital periods, capped at 2,000 days. Sample on a fixed calendar grid and refine around the best candidate down to one game hour. Recommend waiting only for a better alignment and a strictly smaller whole-unit fuel charge. When the same price spans several dates, look for an earlier departure that also docks no later. The player can always depart off-window with enough fuel.

### Departure and arrival

`depart` contains a destination and burn profile, not a trusted UI quote. The command handler recomputes the quote from authoritative state and catalog data, validates it, deducts fuel, clears the current station, and creates an `ActiveJourney` snapshot with the promised timing and fuel values.

Advancing time updates every market. If the interval crosses `arrivesAt`, the active journey completes exactly once, the player docks at the destination, and the command transition emits an arrival event for presentation and offline summaries.

## Time, idle progress, and persistence

[SimulationSchedule](Packages/SpaceTraderKit/Sources/GameCore/SimulationSchedule.swift) derives the next wake-up, the displayed intercept and the stopping point for automatic travel from the signed itinerary. A gate, a Belt handoff or a limit check can wake the simulation before the final ETA. A price ceiling is checked at absolute midnight and expiry. A scheduled route may cross multiple intercepts before asking for instructions.

[SimulationTimeline](Packages/SpaceTraderKit/Sources/GameCore/SimulationTimeline.swift) advances markets to a boundary, resolves the arriving [vessel and warehouse](Packages/SpaceTraderKit/Sources/GameCore/VesselMovement.swift), then applies [payment and pilot consequences](Packages/SpaceTraderKit/Sources/GameCore/VoyageSettlement.swift). An approved spot sale runs before a simultaneous next departure. A failed sale keeps the paid delivery and unsold cargo. Forecasts use the same travel functions on a copy. The captain can still authorize only one itinerary at a time. Concurrent contracts will need per-vessel warehouse reservations and an ordering rule for two arrivals at one port.

Core simulation time is elapsed game seconds from the existing documented epoch. No package target reads `Date.now` directly.

While docked with no approved orders, one real day advances one game day. A 30-second look at Jobs costs 30 seconds. Travel, Starliners and approved orders run at one game day per second at ×1. The same pace applies while away. At the next decision the clock returns to dock pace or honors an order stop.

The player can wait at port until a more efficient departure. The comparison includes waiting time, required top-up, reserve, expected net and any lost bonus or expired order. A flight preview moves only the display clock and leaves the ship docked.

During transit or an approved wait, the player can select ×1, ×4, ×10 or ×100 foreground time compression. The simulation crosses each approved departure and arrival in sequence. Compression resets to ×1 at the next decision. Offline reconciliation remains independent of the last foreground speed.

**Captain’s orders.** One reserved ship can have a local limit buy or an itinerary of up to six legs. Approval can end at any stop. Keep later stops available for manual flight or fresh approval. Each departure binds a port, loaded burn, timestamp, deadline, purchase quantities and ceilings, cargo plus fuel spending cap, reserve and any specific posting. Forecasts use published news only. Reprice a departure against a copy of the live state. Discard the entire attempt on any failed check. Deliver signed freight due at the intercept before attempting a separate optional sale of free goods at or above the authorized floor. Failure keeps the goods on board. Cancelling drops later actions and preserves the current flight.

Evaluate limit buys on placement or resume, at each absolute midnight and at expiry. Watches use the same stock flow and check trades directly. Record the first matching price once. The last 48 reports, outstanding watches, route cursor, approved response and explicit pause survive checkpoints. Completing an itinerary or concluding a limit order pauses for a decision.

Each leg has a [response to changed terms](ORBIT_CAMPAIGNS.md#orders-during-a-disruption). Stop by default, retry for up to 30 days or try one approved alternate purchase. A route interruption leaves the ship at the berth, relinquishes acceleration and returns the remaining elapsed time to dock pace. Keep a failed launch available for review at its port. Fresh approval is required. A deliberate pause freezes both clocks until Resume.

**Campaigns and industry.** Split warehouse integration at each new letter and deadline. An intercept exactly on the cutoff settles first. For a missed response, record the outcome at the deadline even on a long offline step. Apply shifts once to a defined share of port throughput. A closure affects unsigned work. Signed cargo retains reserved space and payment. Archive outcomes and industry changes separately from the rotating news. See [the campaign rules](ORBIT_CAMPAIGNS.md).

Persistence uses a versioned JSON save in Application Support:

- Save each accepted player decision, including a deliberate wait, an order approval, a pause or a speed change. Save when an automatic action changes the itinerary, loads supplies, delivers a price alert or settles a trip, when the last active surface closes or backgrounds, and after offline reconciliation. Ordinary clock ticks leave the file alone.
- **Save now** (⌘S) samples elapsed time, writes once and confirms success only after the repository accepts the checkpoint. A failed write keeps the live game and shows a retryable error. Following an abrupt shutdown, replay the time since the last checkpoint at the base offline rate. A temporary speed boost can therefore lose some elapsed progress.
- Store the game state and the wall-clock instant at which it was saved.
- On load, the platform layer converts elapsed wall time into an explicit time-advance command.
- Cap an idle docked absence at 365 game days. Honor scheduled departure waits, approved trades and intermediate landings. Advance a licensed captain’s approved voyage through any paid connections to the final arrival, or as far as elapsed time allows. Checkpoint the current wall time to prevent duplicate settlement.
- Return an offline summary including elapsed time and any arrival. The destination receipt reflects the actual settlement and current bids.
- A [captain switch](CAPTAIN_SAVES.md) checkpoints the active career and applies offline time to the chosen one. Paused careers stay frozen. An unsigned draft leaves the previous signed career selected on disk.
- Corrupt or unsupported saves stay in place. A failed switch leaves the active game open. If the selected file cannot be restored on launch, the license office offers another save or a fresh start.

Version 5 stores the license, standing, personal log, private work, ship register, lockers, active itinerary, current leg, pause state, market alerts, orders log and ledger in a separate file for each captain. Older save files stay in place. Save coding and offline calculations can be exercised without waiting in real time.

## Shared contract additions

The contract task establishes these concepts before parallel mechanics work begins:

- `JourneyID`
- `BurnProfile`
- `TransferRequest`, `TransferQuote`, `TransferFeasibility`, and warning/alignment values
- `MarketRule` and `StationServiceDefinition`
- Nine complete station definitions and market states
- An expanded `ActiveJourney` that records the accepted quote essentials
- Fuel, departure, sign-and-depart, sponsored flight, sell-arrival, surrender, refit and time commands
- Order quotes, dated terms, immutable flight manifests, voyage receipts and cumulative cash flow
- Shipyard quotes, purchase, park, board, book and cancel commands
- `GameEvent.arrived` and `GameEvent.passengerArrived`
- `CommandTransition.events`, defaulting to an empty array
- Rejection reasons for unknown destination, same destination, insufficient fuel, tank full, and unavailable route

Contracts belong to the lowest package that can own them without a dependency cycle. Orbital inputs and pure quote values live in `OrbitalMechanics`; game identifiers, catalog content, commands, and state live in `GameCore`.

## Presentation flow

1. **Port** includes the working berth, authority contact, Market, Jobs, Ship, Ledger, Hangar and Plan flight.
2. **Hangar** contains the ship register, Shipyard, Starliners and Reports. It is the station surface for a captain on foot.
3. **Flight planner** displays moving bodies, transfer arcs, immediate and future departures and the ship’s available burns.
4. **Freight transit** shows the manifest, deadlines, projected proceeds, arrival, fuel and time compression.
5. **Passenger transit** shows the gate, next intercept, connections, paid fare and parked ship. Speed resets at the final stop.

Flying freight or paying passengers opens Ledger on arrival. Riding a Starliner opens Hangar. The player can sell the remaining load, compare onward options or change equipment after boarding. The compact and wide layouts share one store and query service.

Each station has a dedicated environment and authority portrait. Ceres retains its layered foreground. The workshop composites [builder systems](ArtSource/SHIP_SYSTEMS.md) and utility fittings onto the painted hull at [catalog-defined mounts](ADDING_SHIPS.md). The [station layout](DESIGN.md#docked-arrangement) keeps the gauges and flight key visible during trades. Accepted cargo receipts drive the [apron scene](ArtSource/BERTH.md) without changing simulation time.

## Acceptance playthrough

A reviewer must be able to complete this scenario from a fresh game without developer state editing:

1. Sign a license and start docked at Ceres with the [ship for that background](SHIPS_AND_STARLINERS.md#first-ships), cargo, credits and a partly filled tank.
2. Inspect all nine moving bodies and eight outbound destinations, then see transfer results change after waiting.
3. Trade and refuel at Ceres.
4. Choose a burn profile, depart for Mars, observe transit at multiple clock speeds, and arrive exactly once.
5. Sell at least one cargo for a useful margin in Mars's distinct market.
6. Buy a different export, refuel, and travel to Earth-Luna or back to Ceres.
7. See stocks and prices change after elapsed time and player transactions.
8. Spend down to low cash and fuel, then complete a sponsored delivery.
9. Close during transit, reopen, restore the journey, reconcile offline time, and either show progress or arrive once.
10. Complete two signed jobs, compare the next route in the outfitter and install an affordable fitting.
11. Verify that neither yard sells a hull at 24 paid trips. On the 25th, trade in an empty hull and recover the fitting at its port. Buy another ship outright, park it and save.
12. Book passage, cancel before departure and rebook. Return after a connection and see exactly one charge.
13. Reboard the parked ship and verify the same inventory and local fuel purchases. Test standby while stranded on foot.

The balance test records gross trade revenue, fuel cost, and net route result for the intended starter route. At least one initial route must be net-positive after fuel; no route is required to stay permanently profitable.

## Original implementation sequence

Work is contract-first and reviewed between waves.

### Wave 1 — Core-loop contract and content foundation

One task owns shared types and the deterministic three-port fixture. It adds no full orbital or economy algorithm. The Integrator reviews naming, dependency direction, Codable compatibility, and package tests before Wave 2 starts.

### Wave 2 — Parallel mechanics

After the contracts are frozen, three non-overlapping tasks may run:

- **Orbital mechanics:** positions, transfer estimates, efficient-window search, and fixed-time tests.
- **Simulation:** market advancement, refuel, sponsored flight, departure, arrival, atomic failure behavior and balance tests.
- **Persistence:** versioned disk-save service, injected wall clock, offline reconciliation, and corrupt-save tests.

Each task owns its package paths and must not change shared contracts without Integrator approval.

### Wave 3 — App integration and presentation

After mechanic review, one UI task integrates the store, live clock, autosave, system map, planner, transit, arrival, and three port presentations. The Integrator owns Xcode project changes and resolves contract/application seams.

### Wave 4 — Lead review and completion

The Integrator performs package tests, native tests, Apple silicon Mac builds, a fresh-game playthrough, low-resource recovery, and save/relaunch verification. Problems go back to the task that owns the failing layer and are reviewed again before the milestone is called complete.

## Explicitly deferred

- Manual flight, encounters, breakdowns, rescue, and mid-course burns.
- Independent lunar orbits, inclined or multi-revolution transfers and indefinitely repeating freight routes.
- Taxes, hired captains, additional modules and repairs.
- AI traders, production chains with multiple inputs, and mining depletion.

These are valuable, but none is required to determine whether orbital timing plus regional trade is fun.

## Implementation record

The nine ports support spot trading, posted deliveries, fractional stock flows, immediate and future transfer quotes, explicit refuelling, sponsored recovery and two stored utility fittings. [Scheduled solo trading](ECONOMY_PLAN.md#trading-while-away) and manual play share the market, event calendar and delivery ledger. One captain travels on a powered interplanetary arc or a [local Ceres round trip](MAIN_BELT.md). Transit offers ×1, ×4, ×10 and ×100. Uncommitted dock time runs at real time. At ×1, one real second advances one game day of travel.

The [captain and events plan](CAPTAINS_AND_EVENTS.md) records the ship and passenger designs and the next proposed simulation milestones. The [economy guide](ECONOMY_PLAN.md) records the first two trading decisions, assumptions and ten-year survey. The [build guide](BUILDING.md) covers isolated native tests and extended package checks. The [destination notes](DESTINATION_STORIES.md) describe Mercury, Venus and Callisto.
