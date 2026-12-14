# An Orbit of My Own roadmap

**December 2026.** Captain registration, regular customers, scheduled solo trading, a persistent pause, the [first sound pass](#sound-and-arrival-calls) and [ship ownership and customization](#3-ships-with-a-history) are playable on iPad and Mac. The first map experiments are a short shift out of Ceres, a second independent Belt port at Vesta and a first expedition beyond Jupiter to Titan.

**Playable today.** [A signed captain and personal work](CAPTAINS_AND_EVENTS.md#captain-registration), [six working ports](ArtSource/PORTS.md), [six commodities, 49 standing contracts and a project export](ECONOMY_PLAN.md), [eleven hulls from four builders and scheduled Starliners](SHIPS_AND_STARLINERS.md), and [16 kinds of events](WORLD_EVENTS.md). One captain flies one ship at a time. A parked hull keeps its cargo, fuel and equipment.

The first five passes are playable. The [Ceres refinery](#4-permanent-projects) gives the new ships a nearby reason to trade. Two directions remain open for the next pass. Try a [short shift in the Belt](#start-at-ceres) for the solo captain, or put a second ship to work with [one hired captain](#6-first-hired-captain).

**Finishing a milestone.** After each major roadmap item passes the [relevant checks](BUILDING.md), merge the work into `main` and push to `origin`.

## 1. Create a captain and earn regular customers

**Playable.** Open at Ceres with an [Interplanetary Merchant License](CAPTAINS_AND_EVENTS.md#captain-registration). Pick a name, callsign, one of ten portraits, a homeworld and a background, or randomize a draft and sign. The license appears on contracts, passenger tickets and the captain’s log. Tap the portrait or press **⌘K** to check messages and standing.

**Independent Trader** has [two origins](CAPTAINS_AND_EVENTS.md#two-ways-to-become-an-independent-trader). An Earther leaves the Terran Navy to cruise the system on their own timetable. A young captain turns down a berth in the family’s two-ship trading fleet to start a business of their own. Both get the same extra starting capital. Each brings a different voice on the radio and a personal reason to make a trip.

### The first regular customers

After **Arcadia coolant**, the captain at Mars can take [Belt Three spares](WORLD_EVENTS.md#fly-a-repair-run) back to Ceres or carry **Lunar tug reserve** to Earth-Luna. Both jobs lead to [private contracts](CAPTAINS_AND_EVENTS.md#regular-customers).

> “Belt Three’s running again. First three loads are yours if you want them. How much room have you got these days?”
>
> — Controller Imani Vale, Ceres

- **Help Vale.** Deliver the machinery in time to shorten the conveyor outage. Vale gives you first refusal on three water shipments as the line recovers. Take six drums in the Pipit, ten in the Cicada or twenty in a Mule. Each posting shows the destination and a signing deadline.
- **Help Finch.** Deliver the cells to Earth-Luna. Harbormaster Elara Finch calls you next time a rush mail run to Mars opens. Completing it puts you on Director Cassian Rook’s short list for priority machinery work back to Ceres.
- **Keep the door open.** Ordinary deliveries earn another introduction if a captain misses the crisis or declines the job. The board checks stock, buyer capacity and deadlines before offering work. Signing still requires the captain, ship and cargo at the departure port.

Two paid deliveries to the same port earn 5% more base pay on regular jobs bound there. The board and receipts list the premiums. The log keeps the introductions even after an individual offer expires. Manufacturer commissions and regional fitting privileges remain future work.

**Verified in [career tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/MerchantCareerTests.swift).** Earn a Mule, leave the Pipit at Earth-Luna, take the Mule to Mars and pay for a Starliner back to the packet to work for Finch. The forecast accounts for fare and travel time. Other runs cover all three Vale load sizes, missed introductions, repeat buyers and single settlement across reloads.

## 2. Make a plan worth coming back to

**Playable.** The [offline clock](Packages/SpaceTraderKit/Sources/GamePersistence/OfflineReconciler.swift) follows real time while docked. Flights and approved orders run at one game day per real second. A signed captain can finish a flight or a booked Starliner itinerary while away. The simulation stops at the destination, including any prepaid connections along the way. The receipt shows payment, unsold cargo and the next loads. A docked absence still advances up to 365 game days.

**Mac menu bar.** Click the [orbit beside the clock](MENU_BAR.md) to see your ship, fuel, hold, balance and current flight. Close the window to keep the dashboard available. You can reopen the game, check Orders, pause, change flight speed or quit there. Launch at login is optional.

**Verified.** A simulated overnight absence on the opening Economy flight produces the same receipt, ledger, board, correspondence and market state as arriving in the foreground. A connecting ticket reaches Venus with the original ship parked and one fare charged. Reloading the new checkpoint leaves both results unchanged.

**Scheduled trading is playable.** Open **Orders** (⌘O) or carry a proposed load from the flight planner into **Schedule route**. Review up to three legs on the ship you’re aboard. Choose **Now**, **Delay** or **Window** for the next efficient departure. For a posted job, **Latest** finds the last departure that can still make the delivery with this load, burn and reserve. Each leg shows the projected arrival, net and earnings per day including the wait. Set a cargo and fuel budget, a unit price ceiling and a minimum arrival reserve. You can also authorize a sale of all spare cargo for a minimum total. A job becomes binding at launch.

- **Limit buy** checks an entire purchase at the local port through an expiry of up to 365 game days. The last unit must fit the unit ceiling and the total must fit the cash cap.
- **Alerts** lets you watch up to twelve asks and bids across all ports. Each watch fires once. In-game reports keep the first crossing even if the price recovers while away.
- **Pause** (⌘P) freezes simulation time through backgrounding and relaunch. Reviewing orders holds the foreground clock. A completed plan or a failed check pauses at the decision and explains the outcome in **Log**. Cancelling outstanding instructions leaves any signed flight intact. Parked ships stay put.
- **Log** separates cash movement from net earnings. A stopped departure or expired buy can be edited while paused. Review the price and approve the revised terms before resuming. Further legs need fresh approval.

[Try a round trip and a refused purchase](BUILDING.md#scheduled-trading-checks) or read about [budgets and risk](ECONOMY_PLAN.md#trading-while-away).

The [scheduled trading tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ScheduledTradingTests.swift) compare a three-leg overnight run with foreground ticks, cross a solar flare while away and exercise missed windows, price changes, unaffordable fuel, failed arrival sales and cancellation after signing.

### Sound and arrival calls

**Playable.** Open [Sound mix](ArtSource/Audio/README.md) from the speaker on the license or clock strip, or press **⌘,**. Move the cabin balance toward Engine for more drive hum and low brown noise, or toward Airflow for more fan and ventilation. The eleven ships and the Starliner each have their own cabin. The sound moves in real time, even at ×100.

- The six stations have distinct ambience and short radio signatures. Crane pickups, ore pours, pumps, trains and workshop sounds follow the visible work. A passenger hears the terminal while waiting and the liner after boarding.
- Keys give a short digital tick. Trades, refusals, departures, docking, price alerts, mail and stopped orders have distinct cues. Arrival text appears in the voyage statement or the Starliner concourse. An offline return plays at most one summary.
- Adjust ambience, interface, alerts and music independently. Music starts off. **Idle bleeps** controls the occasional soft console sounds during cruise. **Quiet mode** leaves the continuous ambience. **Mute all** preserves the mix and silences every channel. Pause fades the room while leaving the controls available.

**Next listening check.** Compare a long cruise on physical iPad speakers and headphones, with another music app playing and after a call. Check that the pressure sound survives at low volume and that repeated alerts stay comfortable. The current radio signatures use sound and text. A voiced arrival remains an optional later pass.

## 3. Ships with a history

**Playable.** Each hull has a permanent registration and a record of its owners, work, service and modifications. Use [Hangar](SHIPS_AND_STARLINERS.md#make-a-ship-your-own) to name a ship, paint it, inspect lifetime earnings or try a builder system alongside a utility fitting. Compare loaded flights and wear before spending. **Shipyard → Used** shows an inspected local hull beside the cost of a new one. A captain can buy back a recent trade-in with its identity intact.

**Verified.** In the [ownership tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ShipOwnershipTests.swift), a Relay-equipped Cicada earns more per day than a Mule on an Economy machinery run from Mars to Ceres. The Mule wins on Standard. A trial ship added through [one catalog entry](ADDING_SHIPS.md) inherits the same equipment, ownership, pricing and flight rules. Foreground and scheduled arrivals update the same record.

**Architecture pass complete.** [Freight and customer stories](ADDING_FREIGHT_AND_STORIES.md) use permanent IDs. A signed job keeps its price and deadlines through a balance change. A planned job stops for review if its terms change. [New specialists](ADDING_SHIPS.md#qualify-a-new-specialist) qualify by equipment. On load, the game recalculates each ship’s capacity and [protects a rejected save](BUILDING.md#save-recovery) before writing a new career.

## 4. Permanent projects

**Playable.** Finish a paid delivery into Ceres. Imani Vale invites the captain to build [North Cut Refinery](ECONOMY_PLAN.md#north-cut-refinery). Open **Wire → Projects** to find the next pickup, inspect the site and check the actual payments. Supply the frame, choose a tank supplier, then carry the controls. Watch the ledge above the ore railway change after each delivery.

**After commissioning.** The plant buys no cargo for the captain and pays no automatic dividend. It uses the same Water traders can export, produces Propellant Cells and unlocks a recurring lunar shuttle contract. Compare the exchange outlook with the cost of an outbound load. The plant and its receipts remain after the last dispatch leaves Live.

**Verified.** The [career tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/RefineryTests.swift) cover both tank suppliers, all six backgrounds, a full warehouse, a stopped line, a price alert and a 40,000-day wait. Future sites could include a lunar yard, Venus farms, Mars fabrication or Callisto housing.

## 5. First ships and specialist work

**Playable.** The two Independent Traders now take different ships out of Ceres. The young captain buys a two-seat Kite Pipit and starts with a working passenger bound for Mars. The ex-Navy captain takes a Pelagic Petrel to Venus with an orchard keeper. The original Cicada is a Meridian light freighter with room for twelve water. [All six backgrounds](SHIPS_AND_STARLINERS.md#first-ships) have a funded first dispatch.

**Shipyard.** Browse **All models** by builder or price. All eight original ships remain available. The three additions have distinct shapes and cabin sounds. Fourteen travelers have [individual portraits](ArtSource/Passengers/PROMPTS.md) and a charter for one berth and a small consignment. The Caldera Yoke carries up to eighteen machinery crates, with two jobs that require its external lift frame. The crew loads its visible sling at the dock.

**Verified.** The [first ship tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/StartingShipTests.swift) fly every charter on both passenger ships, check fare settlement through an offline arrival and exercise both kinds of cargo space on the Yoke. The [balance survey](ECONOMY_PLAN.md#verification-and-balance) checks all 49 standing contracts. Add a survey tender or a deep-range carrier once a route supports it.

## 6. First hired captain

**Proposed.** Pay one person to reach a parked ship by Starliner, load once and fly one approved route. Account for wages, fare, location and reserved cargo. A missed connection or unavailable load should leave a clear request for instructions. Try repeat assignments after [this trial](CAPTAINS_AND_EVENTS.md#5-delivery-sequence-and-tests).

**Throughout.** On iPad and Mac, compare time, cash at risk and net per day alongside the live berth. Let the authority deliver a short transmission at arrival. Put the history in the log. Give each port a recognizable sound and let the machinery reveal which industry is running. Keep essential choices readable on a phone and with audio off.

## Growing the map

### Start at Ceres

[Ceres is already in the Main Belt](https://science.nasa.gov/dwarf-planets/ceres/facts/). Give the region two scales of work.

**First experiment, after scheduled travel.** A crew working close to Ceres offers a paid supply run. Take them food and machinery in a Cicada, collect a share of the Iron Ore and make it back for the Mars departure. Ceres already has cheap ore. The real prize is carrying your share onward to the Arcadia foundries. Show the net and arrival time for both plans, including the option to skip the shift and leave now.

Give the claim finite output, a supply requirement and a closing date. A missed resupply slows extraction. A rich seam attracts buyers. Reserve fuel for the trip home and honor signed jobs through closure. Keep storage, parking and passenger service at the hub.

**Playtest.** Does a captain waiting for a cheap burn take the shift, then turn it down when a priority departure opens? If the answer is always the same, tune the shift before adding more claims.

**Next independent Belt port.** Try **Vesta** as a machine shop that buys ore and water and ships replacement machinery back to the mines. Give it its own solar orbit, parts backlog, authority and dock. When a strike stalls the Mars workshops, do captains reroute to Vesta or wait for Mars to reopen? Consider Pallas once a different shortage justifies it.

### Then go farther out

| Candidate | Reason to make the trip | What has to work first |
| --- | --- | --- |
| **Jupiter · Ganymede** | Build a repair yard supplied with cells from Callisto. Bring machinery back to the ice works. Leave a freighter in the region and return by liner. | A local map, separate markets and passenger connections between ports around one planet. |
| **Saturn · Titan** | Deliver pumps to a [hydrocarbon processing port](https://science.nasa.gov/saturn/moons/titan/facts/) under amber skies. Before leaving, line up a buyer at the Jovian yard for the return shipment of industrial polymers. | Test polymers as contract cargo first. Start the return loading window on arrival. Guarantee access to fuel and a passenger route home. |
| **Uranus · Titania** and **Neptune · Triton** | Test one remote depot first. A construction campaign can open the next route. A missed convoy makes local reserves valuable. | Captains choose between staging supplies and committing to a direct haul. A depot must earn its place even when the next one opens. |
| **Kuiper Belt · Pluto–Charon** | Fund a seasonal survey, keep an outpost supplied and carry its records home in a packet. | The [icy region beyond Neptune](https://science.nasa.gov/solar-system/kuiper-belt/facts/) needs an expedition economy and a way home before it needs more ports. |

### Model the belts at three levels

- **System view.** Draw the Main Belt as a sparse band between Mars and Jupiter. Generate varied orbits from a fixed seed and derive positions from game time. Keep labels and intercepts clear. Decorative rocks need no markets, collision rolls or individual save records. Show [Jupiter’s Trojans](https://science.nasa.gov/solar-system/asteroids/facts/) as two optional groups ahead of and behind Jupiter.
- **Regional view.** Expand a hub into nearby services and active claims. Show supply, remaining output, expiry and the cost of getting back. Give local hops explicit time and fuel costs on the same clock as interplanetary travel.
- **Flight planner.** Independent bodies need their own orbital positions, intercepts and departure windows. Sharing a belt tells you little about travel time. The [map](SpaceTrader/Scenes/SystemMapScene.swift) currently selects the first station on a body and the [solar transfer calculator](Packages/SpaceTraderKit/Sources/OrbitalMechanics/DeterministicTransferCalculator.swift) rejects orbits with equal semi-major axes. Add station selection and local quotes for cargo and passengers before opening a second Jovian port.

### A check on distance

In an Economy flight test, the opening Ceres → Mars run took **648 game days**. Ceres → a [Vesta-scale orbit](https://science.nasa.gov/asset/hubble/compass-and-scale-image-for-vesta/) took **880–1,608 days**. Callisto → a [Saturn-scale orbit](https://science.nasa.gov/saturn/facts/) took **4,442–9,794 days**. Every sampled leg fit the Cicada’s tank, including immediate returns after refueling. Even the shortest of those Saturn runs spans more than a decade of game time. Before opening Titan, test whether a player still cares about the customers and projects they left behind.

The test used the current calculator, departure on day 12, Economy, 20 occupied hold units and a full tank per leg. The two hypothetical destinations used circular orbits of 2.36 and 9.5 AU, periods scaled from Earth by radius to the power 1.5, and 24 equally spaced starting phases each. These are sample ranges for design work. Actual stations still need authored orbits, prices, deadlines and balance tests.

### Before opening a permanent port

Give it a [reason to exist](DESTINATION_STORIES.md), a named contact, an original [working dock](ArtSource/PORTS.md), portrait and map art. Model every commodity, local services and regional reactions to strikes, flares and discoveries. Prove a profitable trade after costs, an affordable route home, recovery from zero credits and a useful reason to come back. Run the [economy and save checks](BUILDING.md) across dates and event phases. Check long absences, map readability and arrival scenes on iPad and Mac.
