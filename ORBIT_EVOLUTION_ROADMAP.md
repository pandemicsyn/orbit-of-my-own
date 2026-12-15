# Orbit Evolution Roadmap

**First playable milestone · December 2026.** [Commission a surprise](ORBIT_MCP.md) in Wire Library or through a local Mac agent. A captain returning to Ceres after fifty years can find a new trade and see exactly which delivery made it possible.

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

Stages 1–3 deliver the first playable surprise. Stages 4–6 give the universe more ways to change on its own. Stage 7 lets players invite an agent back regularly.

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

**Playable.** The [Mac helper](ORBIT_MCP.md#connect-a-mac-agent) speaks Model Context Protocol (MCP) over standard input and output. The running game accepts commands for the selected career and remains the only writer of its save. The shared simulation also runs on iPad and iPhone. All three platforms offer **Wire Library → Surprises** without an agent.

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

### 4. Let people remember

Open [customers and commissions](ADDING_FREIGHT_AND_STORIES.md) to packs. Add recurring characters, introductions, deadlines, competing offers and follow-ups that can read past decisions. A dispatcher can remember who secured the Ceres contract or offer work for the losing yard years later.

**Ready when** an agent can add a branching three-job story without rebuilding the app. Completing, declining and missing a job all lead somewhere credible. Mutually exclusive offers cannot both pay.

### 5. Give shipbuilders a history

Begin with variants of approved hulls. Then admit new builders and original [ship designs](ADDING_SHIPS.md) with dealer regions, roles, prices, fittings, cutaways and hull-specific refit artwork. Use [cabin sound presets](ArtSource/Audio/CONTENT.md) by default. Test range, earnings and upgrade progression before putting a design on sale.

Model launches, retirement, secondhand supply and service agreements. A bankrupt builder can leave behind a valuable fleet and an independent parts trade. Preserve registration, modifications and resale history.

**Ready when** yesterday’s flagship can become an affordable used ship, change hands and keep flying after its builder stops taking orders.

### 6. Let settlements grow and decline

Give stations measured reasons to change. Sustained deliveries and unmet demand can fund a workshop. A workshop hires residents, draws passenger traffic and changes imports. A competing technology can shrink that market. Require evidence over time, construction inputs and a recovery path before a major transition.

Start with two competing industries at existing ports. For example, if Ceres imports enough machinery for several years, a local firm could finance a parts plant. Its new orders favor ore haulers while the old machinery run loses volume. A packet captain can still make money flying technicians to the site. Track actual inputs and output, give traders advance notice and require a sustained downturn before a closure.

Then support new commodities, production recipes and [destinations](ROADMAP.md#before-opening-a-permanent-port). Test transport links, orbital reachability, starter income and fuel access before opening any port.

**Ready when** two 500-year simulations with different trading histories develop distinct, explainable networks. Check for stranded ships, permanent shortages, runaway prices, dead career paths, save growth and slow catch-up. Keep ordinary careers playable without an agent.

### 7. Offer an optional ongoing Game Master

Let the player set the frequency, intensity, themes, permissions and spending limits for future commissions. Use quiet periods and the universe’s history to avoid repeating the same crisis. Show what was authorized and let the player revoke access at any time.

**Ready when** switching the Game Master off leaves a complete working universe. Accepted events finish under the game’s rules, the player keeps their history and no new agent work starts.

## How to ship each stage

Add deterministic fixtures and regression tests alongside the [existing test and economy surveys](BUILDING.md). For any change to the economy, compare funded work, net credits per flight day, passenger demand and time to the next hull across the same seeds. Record intended differences and investigate outliers. Keep a small playable save that demonstrates the decision and its consequences before moving on.
