# Orbit Evolution Roadmap

**Stages 1–7 complete in source · December 2026.** [Mac beta.13](https://github.com/pandemicsyn/orbit-of-my-own/releases/tag/v0.1.0-beta.13) includes [The Family Business](ORBIT_CAMPAIGNS.md), [agent rehearsals](ORBIT_MCP.md#rehearse-a-draft), [new shipbuilders and closures](ORBIT_SHIPYARDS.md) and [settlements](ORBIT_SETTLEMENTS.md). [Stage 7](#7-offer-an-optional-ongoing-game-master) adds standing agreements to that foundation.

This is the companion to the [game roadmap](ROADMAP.md). It covers how the universe changes over a career and how a player, a designer or an outside agent can give it new material. The game runs the economy and keeps the history, even if the author never connects again.

## The first playable milestone

> “Don’t tell me what it is. Come up with a new solar system event for me to deal with sometime in the next 100 years.”

The captain gets a confirmation and goes back to work. One day the System Wire breaks the news. The flight planner shows an opportunity, its deadline and the arrival margin. A century later a trader can still make a living on a route that owes its existence to that day.

### One decision, two futures

Use this public example to test both branches. A real surprise gets its own brief and schedule.

**The inspection order.** A new airlock standard sends ports looking for Machinery. The inner yards start retrofitting first. The shortage reaches the Belt while captains who loaded at Mars are still in flight. Ceres has to pick a supplier for replacement seals.

- **Make the delivery.** Bring the qualification rig from Mars before the cutoff. The Martian shop wins certification. Its small, frequent parts loads suit a packet making the return trip to Ceres.
- **Pass it up or miss the date.** The lunar yard qualifies its own equipment. Earth-Luna wins a contract for less frequent, larger loads. A freighter captain might prefer that outcome.

The rush ends, bids settle and emergency bonuses disappear. **Exactly one new standing freight lane remains.** It still needs stock, a buyer with room and a ship that can make the trip. No automatic income. Under the new posting, a captain can open the dated award, see who qualified and find their own delivery receipt if they flew it.

**Proof of completion.** Copy the same career before the decision. Play both ways, advance until the bulletin has dropped out of recent news, then save and reopen each career. With the same stock and demand, the boards offer different routes. Each explains why. Both work with the agent disconnected.

## What permanent means

- **A history belongs to a universe.** Start with one universe per career. A fresh career starts from the chosen catalog and seed. A copied save carries its history and pending surprises with it. Sharing a content pack shares possibilities, never someone else’s decisions.
- **Change has a cause.** A strike can end in ten days. A labor agreement can change port capacity for decades. A later agreement can supersede it. Keep both dates and the link between them. Calculate today’s capacity from the current agreement so successive strikes cannot multiply it forever.
- **Other people act.** Yards bid, firms invest and ports adapt even if the captain stays elsewhere. A missed opportunity can create a different market. The player should learn the stakes before choosing.
- **Protect commitments.** Honor signed pay, booked cabins, reserved cargo space, paid tickets and flights underway. Keep owned ships usable. Requote unsigned plans and stop for review when approved limits no longer hold.
- **Show the evidence where it matters.** The Wire announces a change. The exchange explains the new buyer or shortage. The route, yard or station links to its history. On return, lead with what affects the captain’s hold, plans and home port.

## Build order

Stages 1–3 deliver the first playable surprise. Stage 4 adds branching work and consequences for industry. Stages 5–6 extend that history to builders and settlements. Stage 7 lets players invite an agent back regularly.

### 1. Load one event as data

**Playable.** [Salvage dividend](Packages/SpaceTraderKit/Sources/GameContent/Resources/SalvageDividend.json) ships as data. Open **System Wire → Wire Library** to [try a local story pack](ORBIT_CONTENT.md). The rest of the original catalog remains in Swift.

- Give each pack a namespace, revision, schema version, dependencies and asset checksums. Resolve stable IDs against the [game catalog](Packages/SpaceTraderKit/Sources/GameCore/ContentDefinitions.swift). Keep authored definitions separate from live inventory, receipts and ownership.
- Give stories their own IDs independent of the [16 built-in event kinds](Packages/SpaceTraderKit/Sources/GameCore/WorldEvent.swift). An author can combine supported effects into a new story without recompiling. A genuinely new mechanic still needs game code.
- Validate units, ranges, references, dependency cycles, duplicate IDs, asset sizes and supported effects before installation. Reject the whole change with a useful field error if anything fails. Content is data. It cannot run scripts.
- Extend the [save envelope](Packages/SpaceTraderKit/Sources/GamePersistence/SaveEnvelope.swift) to pin the exact definitions and assets each universe needs. Restore them before validation and offline catch-up. Keep the previous checkpoint until an upgrade succeeds. Disabling a pack stops new work while existing obligations and history retain their definitions.

**Verified.** [Content tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/OrbitContentTests.swift) compare the original and imported ore releases across four seeds, including staggered arrivals, bids and recovery. An upgraded or disabled pack preserves published stories when reopening offline. Rejected imports and failed writes leave the previous library active.

### 2. Give the simulation a memory

[North Cut](ECONOMY_PLAN.md#north-cut-refinery) already turns water into cells and opens an export route. Generalize that last step so more than one change can belong to the same station.

| What the game remembers | Example | Lifetime |
| --- | --- | --- |
| A scheduled occurrence | A commissioned inspection with a reserved date | Until canceled or announced |
| A temporary effect | Additional demand at three ports, each with its own start date | Through recovery |
| A lasting decision | Ceres certifies the Martian supplier | Until a later decision replaces it |
| A historical record | The award, its cause and the qualifying flight | For the life of the universe |

Give each occurrence and decision a stable ID. Apply each outcome once. Save the active decisions separately from the last 24 [Wire bulletins](Packages/SpaceTraderKit/Sources/GameCore/WorldCalendar.swift). Retain a compact dated record of significant changes and referenced receipts. Routine price ticks can expire.

Start with bounded stock changes, supply and demand rates, funded response orders and a choice between two authored lanes. Use the [existing scarcity and funding rules](WORLD_EVENTS.md#guarantees-and-timing). Check combined effects against reserves, warehouse capacity and feasible loaded flights. An author can create demand for cells. The exchange determines the bid.

**Playable.** Import [Ceres Inspection](Examples/CeresInspection.json) into a career. At its next eligible salvage slot, the Wire introduces the supplier decision. Follow it in **Wire → Awards**. [Integration tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/SupplyDecisionTests.swift) cover an on-time delivery at the exact cutoff, a one-second miss, a fallback pickup, offline settlement and both trade networks 40,000 days later.

### 3. Commission a surprise from an agent

**Playable.** The [Mac helper](ORBIT_MCP.md#connect-a-mac-agent) speaks Model Context Protocol (MCP) over standard input and output. The running game accepts commands for the selected career and remains the only writer of its save. Captains can use **Wire Library → Surprises** without an agent.

| Access | What the player permits |
| --- | --- |
| Observer | Read public markets, routes, catalogs and active news. |
| Game Master | Validate and simulate stories, then request one surprise with an approved lasting decision. |
| World Builder | Also submit an open pack for the captain to review and install. Later stages add manufacturers, industries, commodities and destinations to this review. |

**Open authoring.** Use `get_universe`, `validate_content`, `simulate_scenario` and `install_content_pack`. Local files and MCP submissions share a validator. No tool can edit raw saves, set wallet balances or bypass market pricing.

**Surprise mode.** A local generator varies six approved designs across three supplier licenses. A future private authoring session could create original scenarios. Keep the hidden draft out of the visible conversation, tool arguments, previews, logs, forecasts and menu bar. The public `commission_surprise` request carries only constraints.

```json
{
  "requestId": "commission-042",
  "scope": "system",
  "withinGameYears": 100,
  "count": 1,
  "lastingOutcomes": "approved-only"
}
```

1. **Prove it can run.** Simulate both outcomes on copies of the career against an unchanged baseline. Check affordable responses, viable return routes, earnings by ship class and recovery. Recheck the live state before committing.
2. **Reserve one announcement.** The window runs from acceptance to the same game date 100 years later. Both the bulletin and the first impact must fall inside it. Protect the opening stories and reserve space against conflicting emergencies. If no date fits, decline before accepting. Save the scenario and hidden date together. Return only a receipt. A retry with the same request ID returns that receipt.
3. **Let the clock do the work.** Pause freezes the countdown. Orders, the menu bar and offline play use the [same timeline](CORE_LOOP_SPEC.md#time-idle-progress-and-persistence). Give commissions a separate queue and random seed so choosing a date leaves the regular calendar’s random draws alone. Stop [calendar fast-forwarding](Packages/SpaceTraderKit/Sources/GameCore/CalendarCheckpoint.swift) at every pending change. Never reroll a date on load. The player can cancel an unrevealed commission by receipt.
4. **Give the captain a turn.** Let an approved trip finish. Markets keep moving, even if the whole rush passes while the player is away. Present the supplier decision at the first attended port call and start its deadline there. Recheck stock and travel times and offer an alternative if the original run has become impossible.

**Verified.** The [external client check](script/check_orbit_mcp.py) commissions twice with the same request ID and disconnects. The game reloads the career and announces one event. [Simulation tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/WireCommissionTests.swift) cover a paused clock, large and small steps, signed flights, offline catch-up, unrevealed forecasts and paying freight in both futures.

### 4. Let people remember and businesses fail

**Playable.** Choose **System Wire → books → Story packs → The Family Business**, or [write a campaign](ORBIT_CAMPAIGNS.md#write-a-campaign) and [test it through MCP](ORBIT_MCP.md#rehearse-a-draft). Each captain decides which packs may join their universe. Once a story starts, a trader who never opens a letter can still lose a buyer, carry displaced workers or find a new market.

#### Following a captain’s career

[Three lives at Ceres](CAPTAINS_AND_EVENTS.md#mail-from-home) ship with the game. They run locally and leave the entire story pack library available. A Game Master can [write a follow-up](ORBIT_CAMPAIGNS.md#follow-a-captains-own-history) for someone who bought a particular model, worked for a customer, reached a paid trip count or saw a particular ending. The game evaluates those conditions privately. The author can rehearse the possible outcomes without learning what the captain chose. Keep permanent changes to public industry in campaigns with public conditions.

#### The Family Business

A failed pump leaves a family boat stranded. The captain can bring spares, pass on the request or miss the repair window. Later the crew must decide who gets the haulage rights at a struggling Martian foundry. A competing firm offers work on its own terms. The people involved remember who came through. Years later the result should be visible both in their correspondence and in the prices on the exchange.

- Let a pack introduce contacts and a finite sequence of jobs. Open follow-ups from prior work, a supplier decision or the ending of an earlier story. Pin the exact edition when an introduction is issued. A new edition cannot restart a finished story.
- Use actual freight, loading, fuel, warehouse reservations and signed deadlines. A delivery, an explicit refusal and silence can lead to different futures. An on-time intercept at the cutoff counts. One contract settles a competition and closes its rivals. A message alone never pays out.
- Move an existing industry between full production, reduced shifts, closure and new ownership. Account for input stocks, output space and signed cargo. Reprice on the exchange, retire affected unsigned postings and reflect displaced workers at passenger gates. A later change can supersede the current agreement. Keep the dated causes.
- Put correspondence, next actions, expiry, intervening events and the business that now holds the contract in the Wire. Connect it to freight planning, arrival receipts and market explanations. Apply the same deadlines offline, in the menu bar and with the window open. An explicit pause freezes everything.

#### When an order breaks

A captain approves a plan and its limits. **Conservative** stops the order for review. **Flexible** checks again for up to 30 days within the agreed window. **Adaptive** can use an explicitly approved alternative load or destination subject to the captain's profitability and spending limits. Never substitute a signed contract or a passenger booking. Keep unsold cargo aboard. Show the cause and the action taken on return. A suspended route returns to ordinary dock time. Only a deliberate clock pause freezes an interrupted trip's surroundings.

#### Rehearse an economy change

Extend the local MCP simulation so an author can test, revise and retest a draft on the same starting conditions before proposing it. Compare with an unchanged career, including the do-nothing branch. Report affected industries, prices, shortages, replacement work, return fuel, starter opportunities, earnings by hull and interrupted orders. A disruption can be intentional. Distinguish that from an impossible job, double payment or an unrecoverable career. Keep private commissions and the player's personal data out of test results. Accepted stories run locally with the agent disconnected.

**Verified.** [The sample pack](Packages/SpaceTraderKit/Sources/GameContent/Resources/FamilyBusiness.json) uses the same importer as outside proposals. [Campaign tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/CampaignTests.swift) fly both bids, settle at the cutoff, restore through a 40,000-day jump and compare a real closure in one offline step and five live steps. [Order tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/RouteResponseTests.swift) cover approved substitutions, retries, cargo retention and single payment. The [external MCP check](script/check_orbit_mcp.py) repeats a comparison, cuts one payment and checks the change in net earnings. The test captain accepts that revision, disconnects and restores the career. A century later the unanswered request has closed the works and the original surprise has appeared once.

**Balance sample.** The [career survey](ORBIT_CAMPAIGNS.md#reproduce-the-checks) ran three seeds with an unchanged market, a closure, two buyouts and a cooperative. On the seven-port network all 15 captains bought a Mule after 25–26 paid trips with at least 7,839 cr left. At the repair deadline a closure cut Mars postings from 22 to 13, raised ore stock from 112 to 180 and reduced machinery stock from 125 to 102. Crew seats rose in all three worlds. This checks the first purchase for the dockworker freight strategy. Other careers and later tiers remain separate surveys.

### 5. Give shipbuilders a history

**Complete in source.** Three optional [shipyard stories](ORBIT_SHIPYARDS.md) use the same format available to agents. Try them from **Wire → books → Story packs**. Read the history and visit the dealers in **Wire → Yards**. The [temporary Mac captain](BUILDING.md#shipyard-playtest) can jump to eight moments with a funded ship and working refits.

- **Last of the Line** introduces a successor. Meridian takes final orders for the Caravel. The original trades at a discount and returns from lease with equipment. Its serial, refits, owners and log survive a buyback. The Callisto Rebuild Co-op eventually takes over service.
- **The last shift** takes Meridian out of Mars and closes all remaining lines. Local dealers can still trade used ships. Outer Rail Cooperative inherits the tooling at Ceres and Callisto. An existing service agreement starts early if necessary. Confirmed purchases, scheduled deliveries, signed contracts and owned ships survive the transition.
- **The copper fin** brings a new manufacturer, Northlight Works, to Ceres and Venus. Its Vesper clipper carries a guest and secure mail. A [portable drawing](ArtSource/Studies/Fleet/README.md#export-one-wire-design) supplies the exterior, four structural refits, six rooms and the full dock registration. The game applies a cabin sound preset and checks class, price, loaded range and funded work before the first approval.

**Verified.** The [shipyard tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ShipMarketTests.swift) compare active and offline flights, dealer deadlines, competing agreements, revision history and a chartered ship's purchase, refit, resale and restore. The [MCP check](script/check_orbit_mcp.py) replays the same ship trial in a second helper process. [Two career surveys](ORBIT_SHIPYARDS.md#reproduce-the-checks) cover 30 careers. With the closures enabled, the median captain could buy a used Caravel ten trips sooner and paid 15% more for service after the handover.

### 6. Let settlements grow and decline

**Playable.** Open **System Wire → Works** to follow [Lantern Toolworks and Needle Hall](ORBIT_SETTLEMENTS.md). Three good years of imports into shortages can fund a new workshop on Ceres or Mars. Ship matched bearings from [Vesta Quiet Works](ArtSource/VESTA.md) to build it. After 180 days it consumes feedstock, houses workers and changes the freight board and passenger rosters. Mars leases its tools from Arcadia. Ceres replaces three machinery imports at full output.

Both workshops sell to Callisto. Lost sales or warehouse trouble bring a public warning, then half shifts, then mothballing. A good review can restore shifts. New backing and a second installation can reopen a closed plant. Previously signed flights keep their terms.

**Agent support.** [The Cold Chain](ORBIT_SETTLEMENTS.md#the-cold-chain) demonstrates a permanent product, two competing recipes, their trade routes and a rehearsal of each outcome. A captain can adopt the charter from the library or review an agent proposal. New ports still ship with authored [navigation, dock art, sound and travel connections](ROADMAP.md#before-opening-a-permanent-port).

**Verified.** [Nine 500-year runs](ORBIT_SETTLEMENTS.md#the-500-year-check) compare three real trading histories in each of three worlds. Every one-step catch-up matched the annual simulation. The networks kept distinct inventories and jobs. The survey checks prices, reserves, starter income, rescue, passenger demand, first purchase, save size and restore. The [playable checkpoints](BUILDING.md#workshop-playtest) cover funding, a bid lost to a rival, closure, rebuilding and the optional laboratories.

### 7. Offer an optional ongoing Game Master

**Playable.** [Ongoing Game Master](ORBIT_MCP.md#start-an-ongoing-game-master) gives each captain an optional, prepaid editorial agreement. Choose subjects, intensity, quiet periods, authors and a spending ceiling. The local editor works through disconnection, a closed window and offline advancement. An invited MCP client can commission a sealed episode or contribute an original temporary market story. Only the captain can authorize the series or install permanent changes.

**History.** The Wire keeps agreements, receipts and published headlines. An issue affects trade through the ordinary warehouse simulation. Withdrawing an unpublished guest story returns its fee. Ending an agreement refunds open slots and revokes agent access. Accepted issues still run. The career and its prices, signed jobs, ships and earlier decisions remain playable without the editor.

**Checks.** [GameMasterTests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/GameMasterTests.swift) compares 1,100 years of continuous advancement with 22 checkpoint reloads and renews through 75 issues. It checks private receipts, authorization, interrupted writes in the [Mac tests](SpaceTraderTests/AgentLinkTests.swift), actual market movement and an intact economy after revocation.

## How to ship each stage

Add deterministic fixtures and regression tests alongside the [existing test and economy surveys](BUILDING.md). For any change to the economy, compare funded work, net credits per flight day, passenger demand and time to the next hull across the same seeds. Record intended differences and investigate outliers. Keep a small playable save that demonstrates the decision and its consequences before moving on.
