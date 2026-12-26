# An Orbit of My Own roadmap

**December 2026.** The [Main Belt](MAIN_BELT.md) is open. A captain can fit a paid supply run between interplanetary departures, follow an ore seam through its lease and compare arrival bonuses before leaving Ceres. The [Mac menu bar](MENU_BAR.md) follows the same captain when the window is closed. An idle day in port lasts one real day.

**Playable today.** [A signed captain and personal work](CAPTAINS_AND_EVENTS.md#captain-registration), [nine working ports](ArtSource/PORTS.md), [fourteen standard commodities, 130 standing contracts and a project export](ECONOMY_PLAN.md), [fifteen hulls from four builders and scheduled Starliners](SHIPS_AND_STARLINERS.md), and [16 kinds of events](WORLD_EVENTS.md). One captain flies one ship at a time. A parked hull keeps its cargo, fuel and equipment.

The first five passes are playable, including [ship ownership and customization](#3-ships-with-a-history) and [sound](#sound-and-arrival-calls). The [Ceres refinery](#4-permanent-projects) gives the new ships a nearby reason to trade. The [class plan](SHIP_PROGRESSION.md#next-hulls) keeps courier, passenger and freight careers open as ships get more expensive. [Vesta Quiet Works](#start-at-ceres) supplies bearings to two competing workshops. The five solo milestones below all follow **one captain**. Hired pilots are deferred.

The separate [Orbit Evolution Roadmap](ORBIT_EVOLUTION_ROADMAP.md) covers permanent changes to trade routes, industries and shipbuilders, starting with a surprise event a captain can commission from an agent.

**Finishing a milestone.** After each major roadmap item passes the [relevant checks](BUILDING.md), merge into `main`, push to `origin` and publish a [signed Mac prerelease](RELEASING.md) on GitHub and the beta channel.

## What the captain is working toward

Build a fortune, acquire every ship and keep a reason to take the next trip. Track liquid credits separately from the value of ships and cargo. Recognize every model the captain has owned and show which are still in the hangar. Selling a hard-won hull to finance another one should leave a trace. No compulsory ending, reset or management of employees.

### Release order

1. **Beta 14 · [Ongoing Game Master](ORBIT_EVOLUTION_ROADMAP.md#7-offer-an-optional-ongoing-game-master).** One optional agreement per career. Give the captain control of pace, themes, intensity, agent access and cost. Preserve signed work and permanent decisions.
2. **Beta 15 · [Simulation and recommendations](CORE_LOOP_SPEC.md#simulation-reports).** A command and an offline catch-up report the same milestones. Compare jobs, passenger fares and spot trades by net per trip or per game day. [Replay the first 25 trips](ECONOMY_PLAN.md#comparing-the-next-loads) across all backgrounds.
3. **Beta 16 · [A solo trading business](ECONOMY_PLAN.md#standing-orders).** Approve bounded trading, including a regular line with a return forecast. Follow Earth food and Belt inputs to Mars in the Exchange. [Add goods, recipes and freight customers](ADDING_ECONOMY.md) in validated data.
4. **Beta 17 · Career and [flight deck](FLIGHT_DECK.md).** Collect models, save for a target hull and build net worth. Teach specialist work with paid qualifying runs. Keep previously earned ships useful. Use three bridges sized for the vessel with instruments that reflect the actual job.
5. **Beta 18 · [Outer ports and gas carriers](SHIPS_AND_STARLINERS.md#haul-gas-between-titan-and-neptune).** Trade with Titan Stillwater and Neptune Far Sound from Callisto. Run a Narwhal or Leviathan on methane and helium, or carry film, bearings, chips and pumps for the same factories.
6. **Beta 19 · [Radio and cabin voices](ArtSource/Audio/README.md#radio-and-cabin-voices).** Local departure and docking calls, en route traffic, announcements and passenger messages play offline.
7. **Beta 20 · [First voyage and navigation](README.md#first-run).** Teach the first trade on a real contract, from checking the hold to reading the receipt. Keep navigation visible, explain controls on hover and let captains replay nine short lessons.
8. **Beta 21 · [Saving for an epic ship](SHIP_PROGRESSION.md#buying-the-next-ship).** Keep small ships in reach and make the Massif and Leviathan long-term goals.
9. **Beta 22 · Apple silicon Mac.** Adapt the station and flight displays to large windows and full screen.
10. **Beta 23 · [Plan one voyage](#beta-23--plan-one-voyage).** Carry freight through a passenger stop, compare the return, repair an interrupted trip and follow changing demand.
11. **Beta 24 · [Trading systems and the ship’s console](#beta-24--trading-systems-and-the-ships-console).** Review commitments at each stop, see why a line paused and follow its earnings across a long absence. Keep decisions in the game window.
12. **Beta 25 · [Smarter idle trading](#beta-25--smarter-idle-trading).** Give one ship a circuit, decide which loads it can carry together and keep a set of instructions for the next run.
13. **Beta 26 · [Careers, relationships & living stories](#beta-26--careers-relationships--living-stories).** Three origins, a recurring cast, earned privileges, four shipbuilders and a history of the ships you collected.
14. **Beta 27 · [Ship diversity and specialization](#beta-27--ship-diversity-and-specialization).** Choose between tight deadlines, a hold shared by several buyers and an express service to the outer ports. Decide when a conversion can earn its price back.

Use a signed Mac prerelease for each milestone. Verify existing careers across the upgrade, including pauses, scheduled trips and installed packs. Leave one captain in charge of every voyage.

## Beta 24 · Trading systems and the ship’s console

**December 23, 2026.** Keep the prices, routes, ship progression and permissions of beta 23. A captain who approved a line before the update should wake up to the same decisions. Fix misleading explanations where we can show the cause. Use this release to make future changes to those decisions measurable.

1. **One way to evaluate a departure.** Give the Ledger, flight planner and Standing Orders a common way to find, price and rank work. Each asks for the options it can offer. Preserve the current priorities and tie breaks. A recommendation can include both a fare and freight. An existing standing order can still choose only the kinds and combinations of work the captain approved.
2. **Explicit order states.** Separate waiting to depart, flying, waiting for a bid and stopping for review. Validate the transitions on approval, arrival, cancellation and restore. A stopped order cannot spend money. Reopening a save must never settle the same arrival twice.
3. **Decisions the game can explain.** Keep structured reasons for waits, stops, forecasts and financial outcomes alongside the bounded log. Distinguish reaching a savings target from failing to find a return load. Show actual spend, payments, service and profit consistently through long absences.
4. **[Test the next leg](LOOKAHEAD.md).** Compare up to four departures with the work they would leave at the next port. Use public information and expose the comparison to developers. Keep the live captain on the existing ranking until the strategy pass.
5. **[Replay](REPLAY.md) and [performance checks](PERFORMANCE.md).** Capture a disposable starting career, its content and a sequence of commands. Replay it offline, compare outcomes and report the first divergence. Measure planning and catch-up on an Apple silicon Mac. Keep expensive previews off the UI thread where measurements justify it. An obsolete result cannot commit a trade or replace a newer quote.
6. **Voyage planning.** Separate editing, validation, projection and display in the largest files. A manual flight and an approved route continue to use the same launch and settlement rules.
7. **In-game dialogs and panels.** A passenger request should look like a boarding decision. A change of itinerary should show the affected ports and the work at risk. Bring the same visual language to Orders, trade, refits and the Wire. Use the game's portraits, ships and goods where they identify the subject. Make the consequence, the primary action and a safe way back legible at a glance. Keep Mac system services in their native windows.

**Cargo checks.** Make Market, Hold and Flight agree about what is aboard, what is signed and what a departure still needs. If selling or surrendering goods would leave a job short, name the quantity and destination before the captain commits. Test two buyers of the same good with part of the purchase still unpaid. A simulated signing in a preview can never count as a real signature.

**[Design checks](BUILDING.md#in-game-decisions).** Resize the game from a laptop to a large desktop and back during a decision. Keep the same decision open with the instruments behind it visible and inactive. Verify hover, focus, keyboard navigation, Escape, reduced motion, long labels and increased contrast. Cancel must leave the underlying draft, cargo and wallet untouched. A stale or repeated click must never authorize a different transaction. Exercise nested panels, separate windows and captain changes.

**Release checks.** Compare the [beta 23 economy trials](ECONOMY_PLAN.md#competing-for-public-freight), signed freight, mixed voyages and interrupted orders on identical starting saves. Check foreground play against one long absence, a pause and a reload. Verify cash, inventory, reservations, timing, order authority, receipts and progress. Exercise the Mac app, the menu bar and MCP. Explain any difference before shipping.

**Beta 24 playtest.** On [Nell’s trip through Mars](VOYAGE_MANIFESTS.md#why-a-profitable-flight-can-include-a-bad-sale), six units of water earned the freight payment. Selling a seventh unit for 67 cr lost 25 cr. Flight quoted +627 cr for the leg including that sale. A manual sale after landing and an approved sale while away both closed at 3,704 cr, with the same receipt, inventory and arrival time. A 36-flight standing line kept its full totals after older entries left the log. A line already underway at the upgrade showed which part of the breakdown was available.

**Balance check.** All 42 economy reports agreed with beta 23 on gameplay outcomes, including 126 simulated careers and 116,577 paid flights. The new order records add detail to saves. The [replay guide](REPLAY.md) explains how to distinguish those additions from a change in play. The two-leg comparison remains a developer tool.

**Replay and window checks.** Across 355 comparisons with beta 23, all 2,786 replay steps agreed on gameplay. The only changes were the additional order records. In the Mac game, 50 alerts displaced every entry from a 36-flight run without losing its totals. When Vesta’s bid fell below the minimum, Orders still linked to the spare cargo after a reload. Selling the last unit in Ledger removed that link and paid only for that unit. The [window checks](BUILDING.md#in-game-decisions) cover repeated Escape, resizing during a decision and a second window editing the same route.

## Beta 25 · Smarter idle trading

**“If I leave the Pipit at Ceres tonight, what will she earn, where will she be and why might she stop?”** Open **Orders → Standing** with an empty hold. Set the captain’s limits, check the first flight and approve the run. The [standing orders guide](ECONOMY_PLAN.md#standing-orders) explains how the captain decides what to do at each port.

1. **Share the hold and the cabin.** Choose **All work** and allow a public freight contract and passengers on the same departure. They must share a destination, fit with their bags and meet every deadline. They earn separate payments and count as one landing. Private jobs and story decisions stay with you.
2. **Run a circuit.** Link three to six different ports. The ship visits them in order, even if an easier job opens up elsewhere. Set a flight count and an optional savings target. The captain can pause partway around the circuit. You can still choose open routing or a two-port line.
3. **Save a strategy.** Each captain can keep eight named sets of instructions. Load one to review the route, work, pace, service and limits against this ship and berth. You get a fresh quote before approval. Editing or deleting a strategy leaves an approved run alone.
4. **[Look one stop ahead](LOOKAHEAD.md).** Compare up to four departures with a possible second load. The desk explains when the detour offers more profit but takes longer. The next load is an estimate. The captain checks the board again on arrival.
5. **[Budget for flying empty](REPLAY.md#pay-for-an-empty-flight).** On a fixed route with no qualifying load, the captain needs evidence that the next job can cover both flights and clear your profit floor. The allowance covers the whole run. One empty flight consumes one landing and cannot lead straight into another. Spending limits and reserves still apply.
6. **[Read the return report](MENU_BAR.md#coming-back-to-a-line).** Separate the work done while away from the whole run. Compare net profit with the change in cash. Open **Orders → Log** to see the last landing, missed work and any reason the ship stopped. Totals survive even when the receipts leave the log.

**[One lap on the Mac](BUILDING.md#check-the-numbers-a-captain-signs).** A Pipit left Ceres with 2,415 cr, called at Vesta and Mars and returned home with 6,514 cr. Two shared flights and one market sale earned 3,210 cr net. Cash rose by 4,099 cr because the ship also burned fuel paid for earlier. With the Cicada savings target set, the same captain stopped at Mars with 5,799 cr after two landings.

**Existing careers.** Opening and leaving a number field keeps its value. New permissions start off. All 3,564 steps across 137 earlier scenarios and 516 saves agreed with beta 24 on gameplay. In 96 comparisons the captain reached the same state in continuous play, across saves and after a long absence. A newer run may know details that an older log cannot supply. Keep upgraded careers on beta 25 or later.

## Beta 26 · Careers, relationships & living stories

**What happened to the people I left behind?** Open the captain’s log with **⌘K**. After six paid trips, once System Wire is live, check [Mail](CAPTAINS_AND_EVENTS.md#mail-from-home) for a request from someone you know. You choose the route and the work. A letter can simply be good news.

### Three lives at Ceres

Choose a [background](CAPTAINS_AND_EVENTS.md#captain-registration), any of the ten captain portraits, a name and a callsign. Each new captain has a first dispatch, a ship and people who remember them. **Randomize** draws from the same three backgrounds.

| Origin | Starting ship | A relationship that changes |
| --- | --- | --- |
| Under My Own Name | Kite Pipit | Your family operates two small freighters. They frame your first invoice. Later, a bad season puts a boat at risk. Decide how far to go for the people who gave you your start. They may one day ask for space aboard your largest ship. |
| Off Watch | Pelagic Petrel | An Earth-born former Terran Navy sailor has time to visit the gardens of Venus at last. Tamsin and the old watch have plans for civilian life of their own. Help a friend leave the service or keep a promise to someone still on duty. |
| Belt Rat | Meridian Cicada | The dispatchers know your voice. When the miners, dock crews and buyers disagree, choosing who gets the next shipment can change who has a job at the end of the season. |

The [three stories](Packages/SpaceTraderKit/Sources/GameContent/Resources/CaptainLives.json) contain 15 requests and 30 possible deliveries. Each time, two people have a claim on your hold. Your decisions determine which requests you see next. Even a dock strike means something different to a family skipper, a watchmate and a union organizer. The [people who write to you](ArtSource/Contacts/PROMPTS.md) can get back in touch years later.

### Work that builds a name

- Check **People** for returning customers and **Shipbuilders** for [Kite, Meridian, Caldera and Pelagic](CAPTAINS_AND_EVENTS.md#getting-to-know-a-shipyard). Two deliveries for a builder open one new parts counter. Three more open another and a standing account. Dealers still have their territories.
- Earn 15% more base pay on regular mail, 20% off eligible new parts or 5% off new Meridian hulls. You can earn all three in one career. Earlier licenses keep their terms and each benefit applies once.
- Compare the cargo, route, deadline and payment in **Mail**. The Wire Inbox estimates the cost of reaching the pickup as well as delivering the load. Plotting a flight leaves the decision open.
- Check [Accounts → Career](SHIPS_AND_STARLINERS.md#your-merchant-register) for lifetime results, builder milestones and the next hull within reach. A trade-in stays in the register. Buying it back counts as one model.

### A universe that keeps running

Standing orders leave personal choices to the captain. A deadline can pass while you are away. The people involved make their own plans and can write to tell you what they did. Your ship keeps looking for the public work you authorized.

Game Masters can [write and rehearse follow-ups](ORBIT_CAMPAIGNS.md#follow-a-captains-own-history) based on paid trips, models collected, jobs for a customer and earlier story endings. The game checks these conditions privately and can run the story with the agent disconnected.

### Release checks

**Playing a career.** [Each of the 30 deliveries](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/CaptainLifeStoryTests.swift) was reachable in the starter ship in two different worlds. In the [Mac playtest](QA/VoyagePlaytest/README.md#three-origins-beta-26), the sailor turned down both jobs and came back to a letter about the choice. The Belt captain’s clock stayed paused through two years away. The family skipper left the request open, resumed the clock and returned on day 966. The family had made its own decision. Kit had also written about a dock strike at Titan. The captain still had 11,150 cr.

**Earning the rates.** One captain opened a Kite counter on Mars and bought a Dart for 1,850 cr. Fitting the same part from the locker was free. With the Caldera rate, a new one cost 1,480 cr. The Meridian rate left the license threshold intact. At 22 paid trips the dealer refused the sale. At 25 the same captain bought a Cicada for 2,850 cr and reloaded with both ships and 23,914 cr.

**Checking continuity.** Across 52 older saves and 240 further steps, each old offer survived alongside any new personal work. Another 19 runs covering 282 steps kept their financial results. All 32 clock comparisons agreed at the same game time, including the idle time left after an order stopped. The [release checklist](BUILDING.md#beta-26--careers-and-relationships) covers the in-game controls, access permissions and external Game Master rehearsal.

## Beta 27 · Ship diversity and specialization

**Which ship do I want to earn my living on?** A courier should be able to reach an epic packet while flying express jobs. A freight captain should have a reason to fill an enclosed deck for several different buyers. Keep one captain at the controls and the other ships where you parked them.

### Start with the work

- **Kite Shrike · medium express courier, Earth-Luna.** A clinic needs its shipment in time for the next shift. A traveler wants the same flight. Weigh the deadline bonus against the room needed for a second paying guest. Offer urgent medical work, priority documents and executive charters.
- **Meridian Bastion · large heavy freighter, Mars.** Combine industrial orders for different destinations. Show what unloads at each stop, who owns the remaining cargo and what each deadline means for the rest of the trip. Offer chilled agricultural loads to a properly equipped hold. Keep the Gantry and Massif useful on their own routes.
- **Kite Albatross · epic deep-range packet, Neptune.** Carry diplomatic passengers, dispatches and scarce high-value consignments over long distances. Give the captain a paying return and a reason to try a different burn, fit or route on the way home.

### Make the fit a business decision

- Keep one builder mount and one utility mount. Compare long-range propulsion, a luxury cabin, refrigerated freight, high-density stowage and a solar sail. Tell the captain what fits, what the conversion displaces, what it costs today and how many comparable flights would recover that cost. Identify routes where it will never pay for itself through fuel savings alone.
- Give regular shipyard customers prototype evaluation work and an earned special edition. Explain how to qualify and where to collect it. Preserve ordinary purchases, existing discounts and access to previously fitted hardware.
- Use the [fleet drawings](ArtSource/Studies/Fleet/README.md) for stock hulls, structural conversions and lived-in cutaways. Keep the crew passage, stores, bunks, airlock, dock supports and handling gear clear on every build. Review at the berth, in Ship plans and in the small flight view.

### Release checks

1. Fly paid loads both ways before committing to the art. Compare stock and fitted profit per departure and per game day with existing ships, across several starting dates. Include loading cash, service, missed bonuses and thin returns. Keep the [roughly 20-hour mixed-play goal](SHIP_PROGRESSION.md#buying-the-next-ship) for a first epic ship.
2. Play the courier, the multi-stop freight run and the outer route in the Mac app. Check the break-even estimate against the actual receipts. Compare a standing run with the same time spent away. A private prototype invitation remains the captain’s choice.
3. Open older careers with signed freight, installed packs, parked ships and active or paused orders. Check the register, save and reload after a conversion, then fly a paying job. Ship one signed Apple silicon prerelease through GitHub and Sparkle.

## After beta 27

- **Beta 28 · Regional navigation.** Try local connections around Jupiter and a remote supply depot. Evaluate [Ganymede, Titania and Triton](#possible-next-ports) against the trade and recovery checks below.
- **Beta 29 · Proposed economic expansion.** Let rival industries compete for inputs, bring more construction projects online and let settlements grow or lose traffic as supply routes change.

[Hiring a captain](#deferred--first-hired-captain) stays deferred while the solo career develops.

## Beta 23 · Plan one voyage

**December 20, 2026 · Beta 22 playtest.** A Pipit at Ceres bought four more units of water for 63 cr to cover a six-unit delivery to Vesta. Looking at Mars and returning to Vesta switched the flight to spot trading. The captain could take a passenger to Mars on day 12, drop them off on day 51 and reach Vesta on day 81, well ahead of day 190. The ship arrived with all six units and no freight payment. Only a direct departure from Ceres could sign the job.

The captain should be able to build that trip a piece at a time. A draft records intent. Buying goods spends cash and adds inventory. Signing commits the captain to delivery. Approving orders authorizes specific actions while away. Make those distinctions visible wherever the player can act. Keep the [current loop](#2-make-a-plan-worth-coming-back-to) playable at each release.

### P0 · Plan and fly the voyage

**Shared plan.** [Plan one voyage](VOYAGE_MANIFESTS.md) across Jobs, Cabin, Market, Flight and Orders. In the [Mac playtest](BUILDING.md#voyage-checks), all three versions of the Ceres → Mars → Vesta trip finished on day 72 with the same cargo, career credit and 3,413 cr. That includes flying by hand, approving only to Mars and approving both legs while away.

1. **One saved plan per captain and ship.** Jobs, Market, Cabin, Flight and Orders should open the same draft. In beta 22, the two gold buttons in Cabin gave different flights. Preserve the selected job, quantities, passenger parties, destination, timing, burn, fuel reserve and spending limits when looking around. Show what is proposed, aboard, signed or expired. Offer explicit removal or replacement with a clear consequence. Browsing, backing out and reopening the app must never spend, sign or silently drop work. Revalidate stale proposals on return. Separate drafts by hull and captain. Keep windows on the same ship in sync.
2. **Compatible freight, passengers and trade goods.** A regular delivery reserves its goods. Public parties need seats, luggage space and a feasible connection. A charter can require exclusive use or direct travel. Explain conflicts before changing a selection. Let the Pipit take a Vesta freight job and a Vesta traveler with no checked bags in the same full ship, or carry spare goods for sale. Quote the combined mass, burn, time, deadlines, fares, bonuses and delivery terms. Settle each payment and expense once and count one paid flight per crossing. Preserve private guests and their agreed fares.
3. **An editable itinerary.** Distinguish inserting a stop from extending the route. New stops start with no unrequested work or sale. Let the captain revisit, reorder and remove stops, assign pickups and deliveries, and choose refueling, waits and sales at each port. Reprice downstream legs and flag infeasible terms without throwing away the remaining plan. Keep eligible freight signed and protected through intermediate docks. Settle at the promised port. Show every deadline and bonus margin against that stop's ETA. Manual flight and approved orders should follow the same itinerary, with the captain deciding how far to automate.

**Playtest gate.** Fly the Ceres → Mars → Vesta case manually and on orders. Add a passenger and speculative cargo where capacity permits. Verify the correct person disembarks at Mars, only free goods can be sold, the Vesta buyer pays once, and an interruption or reload cannot lose or duplicate cargo, credit, reputation or a signature. Check a late connection, a direct-only charter and a detour beyond fuel range.

### P1 · Trust the numbers and recover a trip

**Money and recovery.** [Compare what to sell](VOYAGE_MANIFESTS.md#deciding-what-to-sell) before choosing a return trip. The [return load checks](BUILDING.md#return-loads-and-interrupted-orders) cover a full hold with an empty seat, a partial sale, two jobs needing the same commodity and a stopped route.

4. **Consistent quotes and arrival choices.** The same job showed 598 cr net in Flight and 809 in Orders because selling the spare machinery lost 211 cr. Scheduling a spot purchase before buying sold everything by default. Scheduling after buying kept it all. Use the same explicit disposal choices throughout. Separate committed earnings, contingent bonuses, optional spot proceeds, cost of goods cleared, fuel burned, fees, outlay, cash after each stop and whole-voyage profit. Let the captain sell selected quantities and keep useful stock. Check that selling just the water avoids a machinery buyback that cost 12 cr on the test round trip.
5. **Better onward advice and interruption recovery.** With the hold full at Vesta, Next loads offered losses of 157 and 198 cr. A carry-on passenger to Ceres earned 521 cr net. Compare viable cabin, freight, mixed and spot options on consistent assumptions, including cargo worth keeping for the return. Distinguish selling now from keeping the hold. Identify the exact blocked stop and repair it in place. A 773 cr load with a 763 cr cap should flag the shortfall before approval. Preserve later instructions for review after a stop, refresh quotes and require fresh authorization before restarting. Keep spending, sale and reserve protections intact.

**Playtest gate.** Reconcile previews, actual receipts and the final balance for the same decisions made in different screens. Try a partial sale, a missed bid, changed work, a cap violation on an earlier leg and a disruption while away. Confirm the captain can repair the trip without rebuilding it or approving an unexpected transaction.

### P2 · Give the captain reasons to explore

**Competing for freight.** The [public freight market](ECONOMY_PLAN.md#competing-for-public-freight) tracks deliveries to each buyer and traffic between ports. The new rates sent 64 of 72 open-routing captains beyond Ceres and Vesta within 12 flights, up from 16. All 864 flights completed. The longer journeys earned more per trip and less per day on average. A fixed line still serves only the ports the captain selected.

6. **Economic diversity and route competition.** Keep a reliable starter circuit. Make changing local demand, competing freight, repeat supply, shortages and temporary opportunities create credible alternatives. Show the captain why a different market is worth visiting. Use data-driven rules that work for new goods and ports. Protect agreed payments and explicit two-port lines. Keep trade profitable across ship roles and respect the [long-term progression curve](SHIP_PROGRESSION.md).

**Baseline and playtest gate.** In beta 22, 56 of 72 unrestricted 12-trip runs stayed entirely between Ceres and Vesta. That included 24 of 24 optimizing per day, 20 of 24 on Mix and 12 of 24 optimizing per trip. Repeat all six backgrounds with seeds 1, 17, 31 and 104 at each priority. Start at Ceres, sell the opening cargo and use mixed work on the starter hull with the standard limits. Compare unique destinations, routes, completion, profit, time and progression. Check longer careers and specialists separately. A new corridor that dominates every run would reproduce the problem.

These six changes ship together in one Apple silicon Mac beta. Each has a separate implementation and static review. Playtest the combined game in the foreground, across a save and reload, and after time away.

## Playable foundations

## 1. Create a captain and earn regular customers

**Playable.** Open at Ceres with an [Interplanetary Merchant License](CAPTAINS_AND_EVENTS.md#captain-registration). Pick a name, callsign, one of ten portraits, a homeworld and a background, or randomize a draft and sign. The license appears on contracts, passenger tickets and the captain’s log. Tap the portrait or press **⌘K** to check messages and standing.

**Saved captains.** In a source build, open [Captains](CAPTAIN_SAVES.md) to start another universe, keep a second career paused or resume an earlier flight.

**Independent Trader** has [two origins](CAPTAINS_AND_EVENTS.md#two-ways-to-become-an-independent-trader). An Earther leaves the Terran Navy to cruise the system on their own timetable. A young captain turns down a berth in the family’s two-ship trading fleet to start a business of their own. Both get the same extra starting capital. Each brings a different voice on the radio and a personal reason to make a trip.

### The first regular customers

After **Arcadia coolant**, the captain at Mars can take [Belt Three spares](WORLD_EVENTS.md#fly-a-repair-run) back to Ceres or carry **Lunar tug reserve** to Earth-Luna. Both jobs lead to [private contracts](CAPTAINS_AND_EVENTS.md#regular-customers).

> “Belt Three’s running again. First three loads are yours if you want them. How much room have you got these days?”
>
> — Controller Imani Vale, Ceres

- **Help Vale.** Deliver the machinery in time to shorten the conveyor outage. Vale gives you first refusal on three water shipments as the line recovers. Take six drums in the Pipit, ten in the Cicada or twenty in a Mule. Each posting shows the destination and a signing deadline.
- **Help Finch.** Deliver the cells to Earth-Luna. Harbormaster Elara Finch calls you next time a rush mail run to Mars opens. Completing it puts you on Director Cassian Rook’s short list for priority machinery work back to Ceres.
- **Keep the door open.** Ordinary deliveries earn another introduction if a captain misses the crisis or declines the job. The board checks stock, buyer capacity and deadlines before offering work. Signing still requires the captain, ship and cargo at the departure port.

Two paid deliveries to the same port earn 5% more base pay on regular jobs bound there. The board and receipts list the premiums. The log keeps the introductions even after an individual offer expires. [Builder commissions and regional fitting privileges](#work-that-builds-a-name) extend these relationships in beta 26.

**Verified in [career tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/MerchantCareerTests.swift).** Earn a Mule, leave the Pipit at Earth-Luna, take the Mule to Mars and pay for a Starliner back to the packet to work for Finch. The forecast accounts for fare and travel time. Other runs cover all three Vale load sizes, missed introductions, repeat buyers and single settlement across reloads.

## 2. Make a plan worth coming back to

**Checkpoints and quotes.** Save now (⌘S) is available from the game clock. Decisions, automatic milestones, pause and close [save automatically](CORE_LOOP_SPEC.md#time-idle-progress-and-persistence). Market, freight, cabin and flight displays share a read-only set of forecasts for the current game state. Changing a load or advancing the clock replaces the affected estimates. Launch and trade commands recheck the terms.

**Playable.** The [offline clock](Packages/SpaceTraderKit/Sources/GamePersistence/OfflineReconciler.swift) follows real time while docked. Flights and approved orders run at one game day per real second. A signed captain can finish a flight or a booked Starliner itinerary while away. The simulation stops at the destination, including any prepaid connections along the way. The receipt shows payment, unsold cargo and the next loads. A docked absence still advances up to 365 game days.

**Arrival and accounts.** Port control hails the captain at landing. **Ledger → Arrival** shows the delivery margin, payment, costs and trip net. Compare the next loads with spare cargo aboard or preview a sale at the actual warehouse bid. **Receipt** keeps the itemized bill. Click the balance or press ⌘L to [compare the last eight runs](CORE_LOOP_SPEC.md#arrival-and-accounts) by profit or by flight day. The register shows the value of parked ships and the cost of the cargo on each one.

**Mac menu bar.** Click the [orbit beside the clock](MENU_BAR.md) to see your ship, fuel, hold, balance and current flight. Close the window to keep the dashboard available. You can reopen the game, check Orders, pause, change flight speed or quit there. Launch at login is optional.

**Verified.** A simulated overnight absence on the opening Economy flight produces the same receipt, ledger, board, correspondence and market state as arriving in the foreground. A connecting ticket reaches Venus with the original ship parked and one fare charged. Reloading the new checkpoint leaves both results unchanged.

**Scheduled trading is playable.** Open **Orders** (⌘O) or approve a [voyage](VOYAGE_MANIFESTS.md) in Flight. Review up to six stops on the ship you’re aboard. Choose how many legs to approve. Plan a delay, take the next efficient window or find the last departure that still meets a job's deadline. Check the projected arrival at each stop. Set a cargo and fuel budget, a unit price ceiling and a minimum arrival reserve. You can also choose the quantities to sell at each port and set a minimum total for that sale. A job becomes binding at launch.

- **Standing** checks fresh public work at each landing. Pick an open route, a two-port line or a circuit of up to six ports. Choose the work, priority, service, limits and pace. Save the instructions for another day. The order log keeps totals after old receipts rotate out.
- **Limit buy** checks an entire purchase at the local port through an expiry of up to 365 game days. The last unit must fit the unit ceiling and the total must fit the cash cap.
- **Alerts** lets you watch up to fourteen asks and bids across all ports. Each watch fires once. In-game reports keep the first crossing even if the price recovers while away.
- **Pause** (⌘P) freezes simulation time through backgrounding and relaunch. Reviewing orders holds the foreground clock. Completed routes and limit buys pause for a decision. An interrupted route returns to dock time. The **Log** explains the outcome. Cancelling outstanding instructions leaves any signed flight intact. Parked ships stay put.
- **Log** separates cash movement from net earnings. A stopped departure or expired buy can be reviewed at its port. Review the price and approve the revised terms before resuming. Further legs need fresh approval.

- **Changes to trade.** [The Family Business](ORBIT_CAMPAIGNS.md) introduces corporate takeovers, industrial closures and replacement work. Choose a [response](ORBIT_CAMPAIGNS.md#orders-during-a-disruption) for each scheduled leg. The captain can authorize a limited wait or a specific backup load.

[Try a round trip and a refused purchase](BUILDING.md#scheduled-trading-checks) or read about [budgets and risk](ECONOMY_PLAN.md#trading-while-away).

The [scheduled trading tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ScheduledTradingTests.swift) compare a three-leg overnight run with foreground ticks, cross a solar flare while away and exercise missed windows, price changes, unaffordable fuel, failed arrival sales and cancellation after signing.

### Flight deck

**Playable.** Fly the [Pipit from Ceres to Mars](FLIGHT_DECK.md), then compare its close cockpit with a Manta operations deck or Massif command bridge. Switch **Deck / Chart** without changing time, payment or the manifest. Open **Accounts → Career** to [collect ships, train and set a savings target](SHIP_PROGRESSION.md#collecting-and-qualifying).

### Sound and arrival calls

**Playable.** Open [Sound mix](ArtSource/Audio/README.md) from the speaker on the license or clock strip, or press **⌘,**. Move the cabin balance toward Engine for more drive hum and low brown noise, or toward Airflow for more fan and ventilation. The fifteen ships and the Starliner each have their own cabin sound. The sound moves in real time, even at ×100.

- The nine stations have distinct ambience and short radio signatures. Crane pickups, ore pours, pumps, trains and workshop sounds follow the visible work. A passenger hears the terminal while waiting and the liner after boarding.
- Keys give a short digital tick. Trades, refusals, departures, docking, price alerts, mail and stopped orders have distinct cues. Arrival text appears in the voyage statement or the Starliner concourse. An offline return plays at most one summary.
- Port controllers and relief crews rotate through 114 departure and docking messages. The radio remembers previous calls for each captain. Passing crews sound further away in deep space. Starliner announcements use one captain per leg. Named travelers, live local events and completed story milestones unlock additional lines.
- Adjust ambience, voices, narration, chatter, interface, alerts and music independently. Music starts off. **Radio traffic** controls how often you hear passing crews and the Wire. **Captions** can show direct calls or all speech. **Idle bleeps** controls the occasional soft console sounds during cruise. **Quiet mode** leaves the continuous ambience. **Mute all** preserves the mix and silences every channel. Pause fades the room while leaving the controls available.

**Future authored audio.** A new hull can already reuse its maker’s cabin or choose a different preset. [Audio for ships and missions](ArtSource/Audio/CONTENT.md) proposes optional fields for a future content importer and explains when a sound needs new synthesis or a recording.

**Next listening check.** Compare a long cruise on Mac speakers and headphones, with another music app playing and after changing the output device. Check that the pressure sound survives at low volume, the captain stays intelligible and distant crews sit behind the drive.

## 3. Ships with a history

**One outfitter.** Pick a build in [Ship plans](SHIPS_AND_STARLINERS.md#inspect-a-ship) and open it in Refit. Builder and utility choices share one preview, loaded route comparison, price and confirmation. Each window keeps its own selection, job and trade ticket when returning from a flight plan.

**Ship plans are playable.** All 15 hulls have their own exterior assemblies and pressure sections. The [inspector](SHIPS_AND_STARLINERS.md#inspect-a-ship) covers 135 builds, 71 room details and a common length scale. [Registered drawings](ArtSource/Studies/Fleet/README.md#exporting-for-the-game) drive the shop, the working dock and the flight marker.

**Playable.** Each hull has a permanent registration and a record of its owners, work, service and modifications. Use [Hangar](SHIPS_AND_STARLINERS.md#make-a-ship-your-own) to name a ship, paint it, inspect lifetime earnings or try a builder system alongside a utility fitting. Compare loaded flights and wear before spending. **Shipyard → Used** shows an inspected local hull beside the cost of a new one. A captain can buy back a recent trade-in with its identity intact.

**Verified.** In the [ownership tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ShipOwnershipTests.swift), a Mule earns more per day on an Economy machinery run from Mars to Ceres. A Relay-equipped Cicada wins on Standard. A trial ship added through [one catalog entry](ADDING_SHIPS.md) inherits the same equipment, ownership, pricing and flight rules. Foreground and scheduled arrivals update the same record.

**Architecture pass complete.** [Freight and customer stories](ADDING_FREIGHT_AND_STORIES.md) use permanent IDs. A signed job keeps its price and deadlines through a balance change. A planned job stops for review if its terms change. [New specialists](ADDING_SHIPS.md#qualify-a-new-specialist) qualify by equipment. On load, the game recalculates each ship’s capacity and [protects a rejected save](BUILDING.md#save-recovery) before writing a new career.

## 4. Permanent projects

**Playable.** Finish a paid delivery into Ceres. Imani Vale invites the captain to build [North Cut Refinery](ECONOMY_PLAN.md#north-cut-refinery). Open **Wire → Projects** to find the next pickup, inspect the site and check the actual payments. Supply the frame, choose a tank supplier, then carry the controls. Watch the ledge above the ore railway change after each delivery.

**After commissioning.** The plant buys no cargo for the captain and pays no automatic dividend. It uses the same Water traders can export, produces Propellant Cells and unlocks a recurring lunar shuttle contract. Compare the exchange outlook with the cost of an outbound load. The plant and its receipts remain after the last dispatch leaves Live.

**Verified.** The [career tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/RefineryTests.swift) cover both tank suppliers, all six backgrounds, a full warehouse, a stopped line, a price alert and a 40,000-day wait. Future sites could include a lunar yard, Venus farms, Mars fabrication or Callisto housing.

## 5. First ships and specialist work

**Playable.** The two Independent Traders now take different ships out of Ceres. The young captain buys a two-seat Kite Pipit and starts with a working passenger bound for Mars. The ex-Navy captain takes a Pelagic Petrel to Venus with an orchard keeper. The original Cicada is a Meridian light freighter with room for twelve water. [All six backgrounds](SHIPS_AND_STARLINERS.md#first-ships) have a funded first dispatch.

**Shipyard.** Browse **All models** by builder or price. All eight original ships remain available. The seven additions have distinct shapes and cabin sounds. Fourteen travelers have [individual portraits](ArtSource/Passengers/PROMPTS.md) and seventeen charters for one berth and a small consignment. The Caldera Yoke carries up to eighteen machinery crates, with four jobs that require its external lift frame. The crew loads its visible sling at the dock.

**Verified.** The [first ship tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/StartingShipTests.swift) fly every charter on the Pipit, Petrel and Swift, check fare settlement through an offline arrival and exercise both kinds of cargo space on the Yoke. The [balance survey](ECONOMY_PLAN.md#verification-and-balance) checks all 130 standing contracts.

### Trading up

**Playable.** [Five price tiers](SHIPS_AND_STARLINERS.md#where-to-buy) span an issued packet to the Massif and Leviathan. The first purchase opens after 25 paid trips. New and used yards share that counter. [Late-game prices](SHIP_PROGRESSION.md#buying-the-next-ship) aim for roughly 20 hours of play to a first epic ship with a mix of normal and accelerated flights. A captain can skip tiers, choose a used ship or keep the old one. The flight plan shows how much time is left on a contract and its bonuses.

### Passenger transport

**Playable.** A Pipit, Petrel or Swift can sell a single berth at the [Cabin desk](SHIPS_AND_STARLINERS.md#run-a-passenger-service). Pelagic offers the four-seat Tern at Venus and the eight-seat Manta at Callisto. Book whole groups on seventeen two-way routes. Compare immediate boarding with the next shift, including checked bags, bonuses, flight time and fuel. A strike can slow check-in and busy ports bring larger parties. Bookings run through Orders, offline travel and the arrival ledger. Captains can still pay for a Starliner ticket when traveling without a ship.

**Verified.** The [passenger survey](SHIP_PROGRESSION.md#passenger-service) follows a Pipit captain into both new hulls and compares the trade-in with keeping the shuttle. The [tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/PassengerTests.swift) cover a quiet return, a missed connection, a strike after signing, cargo sales and a two-leg trip through a cold start.

**Next hulls.** The [class plan](SHIP_PROGRESSION.md#next-hulls) leaves room for a higher-tier courier, a larger freighter and a deep-range packet. Check occupancy and thin returns before increasing cabin capacity.

## Deferred · First hired captain

**After the solo game is established.** Pay one person to reach a parked ship by Starliner, load once and fly one approved route. Account for wages, fare, location and reserved cargo. A missed connection or unavailable load should leave a clear request for instructions. Try repeat assignments after [this trial](CAPTAINS_AND_EVENTS.md#5-delivery-sequence-and-tests).

**Throughout.** Compare time, cash at risk and net per day alongside the live berth. Let the authority deliver a short transmission at arrival. Put the history in the log. Give each port a recognizable sound and let the machinery reveal which industry is running. Keep essential choices readable in a small Mac window and with audio off.

## Growing the map

### Start at Ceres

**Playable.** [Ceres is in the Main Belt](https://science.nasa.gov/dwarf-planets/ceres/facts/). The [Lantern Cooperative](MAIN_BELT.md) moves between three short leases. Run food and machinery from the station, reserve fuel to get back and bring an ore share to the Arcadia foundries. A rich seam attracts a buyer. A missed supply slows extraction. Signed terms survive a lease change. Storage, parking and passenger service stay at Ceres.

**Playtest.** On day 12, sell the Belt Rat’s spare machine and compare departures to Mars. Serving the crew first raises Economy net by 196 cr. With Express, leaving now protects a priority bonus and pays 12 cr more. The [regression test](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/BeltTests.swift) checks both choices on the same posting.

**Second Belt port, playable.** [Vesta Quiet Works](ORBIT_SETTLEMENTS.md) buys ore and water, grinds bearing sets and ships replacement machinery to the mines. Examiner Tova Bell runs Gauge House. Supply Ceres or Mars for several years to fund a workshop, then take its installation job from Vesta. See [Orbit Evolution Stage 6](ORBIT_EVOLUTION_ROADMAP.md#6-let-settlements-grow-and-decline) for the effects on the old import runs. Consider Pallas once a different shortage justifies it.

### Beyond Jupiter

**Playable.** [Callisto, Titan and Neptune](DESTINATION_STORIES.md) form a trading region. The three ports supply each other with liquid methane, helium and polymer film. A dry hold can serve both ends of the route. A Starliner can carry the captain home. Titan uses Saturn’s solar orbit, just as Callisto uses Jupiter’s. Far Sound is in orbit around Neptune. Triton supplies crews, with no separate landing site yet.

### Possible next ports

| Candidate | Reason to make the trip | What has to work first |
| --- | --- | --- |
| **Jupiter · Ganymede** | Build a repair yard supplied with cells from Callisto. Bring machinery back to the ice works. Leave a freighter in the region and return by liner. | A local map, separate markets and passenger connections between ports around one planet. |
| **Uranus · Titania** and **Neptune · Triton** | Test one remote depot first. A construction campaign can open the next route. A missed convoy makes local reserves valuable. | Captains choose between staging supplies and committing to a direct haul. A depot must earn its place even when the next one opens. |
| **Kuiper Belt · Pluto–Charon** | Fund a seasonal survey, keep an outpost supplied and carry its records home in a packet. | The [icy region beyond Neptune](https://science.nasa.gov/solar-system/kuiper-belt/facts/) needs an expedition economy and a way home before it needs more ports. |

### Model the belts at three levels

- **System view, playable.** A sparse band of 420 rocks moves between Mars and Jupiter. The [chart](SpaceTrader/Scenes/BeltLayer.swift) derives positions from the seed and game time. Switch [Jupiter’s Trojans](https://science.nasa.gov/solar-system/asteroids/facts/) on or off. Two groups of 42 lead and trail Jupiter. Decorative rocks need no save records.
- **Regional view, playable.** Ceres shows the working site, remaining ore, resupply date, buyer and both legs of a local flight. The [claim](Packages/SpaceTraderKit/Sources/GameCore/BeltRegion.swift) follows the same clock as the market.

- **Flight planner.** Independent bodies need their own orbital positions, intercepts and departure windows. Sharing a belt tells you little about travel time. The [map](SpaceTrader/Scenes/SystemMapScene.swift) currently selects the first station on a body and the [solar transfer calculator](Packages/SpaceTraderKit/Sources/OrbitalMechanics/DeterministicTransferCalculator.swift) rejects orbits with equal semi-major axes. Add station selection and local quotes for cargo and passengers before opening a second Jovian port.

### A check on distance

The [ion drives](CORE_LOOP_SPEC.md#transfer-quote) keep the original travel times inside 8.6 AU of separation. Farther out they shorten the cruise while keeping orbital geometry and the fuel cost of a poor departure. On day 12 the Cicada reaches Mars from Ceres in 107 days on Economy or 73 on Express.

| Ceres to Neptune on Economy | Feasible dates | Days at full load | Slowest flight at ×1 |
| --- | ---: | ---: | ---: |
| Tern | 142/142 | 44–45 | 45 s |
| Swift | 142/142 | 47 | 47 s |
| Manta | 142/142 | 55–56 | 56 s |
| Pipit | 124/142 | 65 | 1 min 05 s |
| Cicada | 114/142 | 178–179 | 2 min 59 s |
| Mule | 107/142 | 227–229 | 3 min 49 s |
| Narwhal | 142/142 | 227–229 | 3 min 49 s |
| Leviathan | 142/142 | 350–352 | 5 min 52 s |
| Massif | 142/142 | 382–385 | 6 min 25 s |

[EconomyReport --outer](Packages/SpaceTraderKit/Sources/EconomyReport/OuterSurvey.swift) fills every stock ship’s tank, general hold and specialist bay. It checks immediate departures every 37 days from day 12 through day 5,250. The figures above round feasible durations up to whole days. A smaller ship can need a different window, lighter cargo or a stop for fuel. [Network tests](BUILDING.md) also cover all 72 directed routes, available burns and fitted hulls.

### Before opening a permanent port

Give it a [reason to exist](DESTINATION_STORIES.md), a named contact, an original [working dock](ArtSource/PORTS.md), portrait and map art. Model every commodity, local services and regional reactions to strikes, flares and discoveries. Prove a profitable trade after costs, an affordable route home, recovery from zero credits and a useful reason to come back. Run the [economy and save checks](BUILDING.md) across dates and event phases. Check long absences, map readability and arrival scenes in small Mac windows and full screen.
