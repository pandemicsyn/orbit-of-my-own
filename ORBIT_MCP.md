# Agent access, story packs and surprise events in Orbit

The System Wire accepts [branching jobs](ORBIT_CAMPAIGNS.md), changes to industrial sites, [ship launches](ORBIT_SHIPYARDS.md) and private event requests for this career. A rush changes prices for a while. Your response decides which of two suppliers gets a lasting freight route. You can play without an agent, or let a local agent request an event on your Mac.

## Try it in the game

1. Finish your first delivery. Open **System Wire** and select the books icon beside the date.
2. In **Surprises → One event**, choose a window of 10, 25, 50 or 100 game years and select **Commission one surprise**. The receipt confirms the window. You can cancel here until publication.
3. Keep flying. The Wire announces the event on its usual calendar. The first market impact also falls inside the requested window. Pausing freezes the countdown. At an idle berth the clock runs in real time, so a long window can take many trips.
4. Open **Wire → Awards** after the news breaks. Look at both possible routes before responding. The special market conditions run on world time, even while you're away. The response deadline starts at the first attended berth after your approved trip or itinerary. Passing or missing the deadline awards the other supplier the contract.

The game chooses among six authored scenarios, varies the demand and timing, and saves the exact edition. Each of three supplier licenses can be awarded once. This first set therefore supports up to three such decisions per career, including any triggered by [story packs](ORBIT_CONTENT.md). A real shortage can temporarily keep the winning route off the board. Its award stays on file.

## Start an ongoing Game Master

Open **System Wire → books → Surprises → Ongoing Game Master** after your first delivery. Try six issues, **Wire only**, standard impact and the shortest quiet period. Each issue costs six in-game credits at that setting, so the whole agreement costs 36 cr. Your spending cap is the number of issues times the fee. No automatic renewal. **Accounts** lists the net payment.

| Editor | How new work starts |
| --- | --- |
| Wire only | The local editor picks from twelve reusable market stories, remembers recent subjects and keeps running with no agent. |
| Wire + agents | An invited agent can reserve the next eligible issue. Otherwise the local editor supplies it. |
| Agents only | The Wire waits for an authorized client to submit an issue. No connected author means no new booking. |

Choose **Provisions**, **Industry** or **Energy** in any combination. Light, standard and strong issues cost 3, 6 and 12 cr each. Each changes actual production or demand at several ports. A signed job keeps its payment. An unsigned order can hit its spending limit, wait or stop. The one-time supplier awards remain separate.

**Pacing.** The quiet period is at least 5, 15 or 35 game years from approval or the previous publication, whichever is later. The Wire uses the first eligible commercial slot after that period. These slots fall about ten game years apart, so expect roughly 10, 20 or 40 years between issues. A pause freezes game time. The editor follows the ordinary simulation, including unattended trips. It does not accelerate a docked clock.

**Stopping.** Choose **End agreement** for a refund of all unassigned issues and to disconnect Mac agents. An already accepted guest story keeps its date. You can withdraw that story separately before publication for a refund. Published stories finish normally and the journal keeps their headlines. Open **Agreements and published issues** to review costs, topics, contributors and receipts. Changing the Mac access level to **Off** closes the connection. It leaves the local editor's agreement alone.

**External authors.** The Mac game handles local scheduling. It never wakes a remote model, buys tokens or pays an external service. To contribute original stories repeatedly, an external client has to call Orbit when it runs. The game enforces its own limits, and any model usage limits belong in the client.

### Contribute one issue

1. With Game Master or World Builder access, call `get_game_master` with `{}`. Check `guestOpen`, permitted themes and the remaining allowance. A guest cannot open or enlarge an agreement. If the client is invited only to test, use the rehearsal tools.
2. For a **sealed** issue, call `commission_episode` with a fresh identifier and an approved subject, for example `{"requestId":"watch-678b6c01","theme":"energy"}`. The local editor selects the text, impact and date. The receipt contains only `id`, `agreement` and `status`.
3. For an **original** issue, the client can see its own draft. Include `pack` with a single temporary System story. [Try a sample](.agents/skills/orbit-game-master/references/reserve.json) after validating and simulating it first. Use a new namespace outside `orbit.`, no assets, dependencies, filings, campaigns, supplier decisions or batches. Pick two to five distinct station and good pairs across at least two ports in one approved subject. Use the limits in `get_game_master`. At least one impact starts without delay. Combined absolute supply and demand per impact may not exceed `maxFlowMilliPerDay`.
4. Orbit checks the live economy, protects existing reservations and rechecks the agreement before saving. Retry a lost reply with exactly the original ID, theme and draft in the original career. The same ID never spends twice. No approval is required for each individual issue inside the grant. New permanent packs still require review.

## Connect a Mac agent

1. Launch the build you intend to play and sign in as a captain. Open **System Wire → books → Agents**.
2. Select the least access you need. The switch starts at **Off** each launch. The grant applies to local clients running under your Mac account. Closing the window keeps the connection open in the menu bar. Choosing **Off**, quitting or switching captains ends it.
3. Select **Copy MCP configuration**. Add the `orbit` entry to your client's local server configuration. If it asks for individual fields, use the copied `command` as the executable and the single argument `--orbit-mcp`. Keep the path intact, including spaces. Copy again if you move the app.
4. Connect the client. Try *“Use Orbit to show me today's Machinery prices at Mars and Ceres.”* For a surprise, enable **Game Master** and try *“Ask Orbit for one system event in the next 100 game years. Tell me only whether it was accepted.”*

The game includes the helper. There is no separate server install, account, listening network port or model API key for Orbit. Your MCP client may share the public data it reads with its model provider. Only grant access to clients you trust. The game can also load story packs and run local commissions with agent access off.

| Grant | Available tools | What can change |
| --- | --- | --- |
| Observer | `get_universe` | A read shows public market prices, routes, withdrawn work, ships, industrial sites, installed pack revisions, live headlines and supported licenses. It excludes the wallet, personal details, seed and unpublished schedule. |
| Game Master | Observer plus `validate_content`, `simulate_scenario`, `commission_surprise`, `get_game_master` and `commission_episode` | Validation and simulation use copies. A one-off surprise reserves an approved supplier choice. A guest issue needs an active prepaid invitation. |
| World Builder | Game Master plus `install_content_pack` | A valid submission waits for **Review pack → Install pack** in the game. Changing access, quitting or switching captains discards pending submissions. |

Only the running game writes saves. Turning access off cancels checks in progress. A confirmed reservation survives disconnection, quit and reload. Open **Surprises** to cancel it, including when the original client is gone.

In builds with [multiple saves](CAPTAIN_SAVES.md), each captain has a separate universe. Starting or resuming another career leaves access **Off**. Rehearsals and pending proposals expire. Accepted bookings and installed packs stay in their original universe. Request IDs prevent duplicate bookings within one career only.

## Install the agent skills

If your client reads Agent Skills, run the following in the project where you use it.
You need Node.js with `npx` for this [Skills CLI](https://github.com/vercel-labs/skills) command.
The game includes the MCP server. You can use either skill on its own or install both.

```sh
npx skills add pandemicsyn/orbit-of-my-own --skill orbit-mcp orbit-game-master
```

Select your agent when prompted. Add `-a codex -p` to select Codex in the current project,
or `-a codex -g` to make the skills available across that agent's projects. Start a fresh
agent session if needed. The installer copies guidance and examples. It grants no access
to the game. Follow [the connection steps](#connect-a-mac-agent) for that.

| Skill | Try this prompt | Expected result |
| --- | --- | --- |
| [Orbit MCP](.agents/skills/orbit-mcp/SKILL.md) | “Use $orbit-mcp to compare Machinery at Mars and Ceres. Read only.” | Observer can read the available quotes and explain the limits of the spread. |
| [Orbit MCP](.agents/skills/orbit-mcp/references/rehearsal.md) | “Run the foundry example at both strengths on the same economy. Leave it unsubmitted.” | Game Master can test inventory and stockouts without filing a pack. |
| [Orbit Game Master](.agents/skills/orbit-game-master/SKILL.md) | “Use $orbit-game-master to rehearse The blue hour. Can a new captain get home? What changes if I decline or miss the deadline? No submission.” | The agent checks all three [outcomes](.agents/skills/orbit-game-master/references/blue-hour.json) and reports the trade-offs. |
| [Orbit Game Master](.agents/skills/orbit-game-master/references/workshops.md) | “Rehearse The Cold Chain. Slow Earth-Luna from 62 to 40, leave Mercury alone and show me the stock difference. Don’t submit it.” | An agent with Game Master access can compare two bids with independent starter flights and return fuel. |
| Orbit Game Master | “Book one surprise within 100 game years. Only tell me if it worked.” | **This books a real event.** The game chooses it privately. |

The foundry and Blue Hour examples work with Mac beta.12. In a version with `builderChange`, try “Test The last shift once with only the Mars exit and once with the full closure. Show me what happens to a Mule owner. No submission.” The agent should follow the schema offered by the
running game. A bespoke plot goes through open review and may appear in the client transcript.

## Send a spoiler-free request

Pass this object as the arguments to `commission_surprise`. Choose a fresh `requestId` for each new request and keep it for retries.

```json
{
  "requestId": "commission-042",
  "scope": "system",
  "withinGameYears": 100,
  "count": 1,
  "lastingOutcomes": "approved-only"
}
```

- Use 1–100 whole game years. The editor budgets 365 days per year and reserves a commercial system report after the opening sequence. Storms keep their slots. A short window can have no eligible edition.
- The local editor does the private authoring. The tool accepts constraints only. The receipt contains `id`, `acceptedAt`, `withinGameYears` and `status`. It never returns the subject, supplier, unpublished text or release date. Local saves contain the story, so inspecting the save can spoil it.
- Retry an interrupted request in the same career with the same ID and terms. The game returns the original receipt with its current status, including after cancellation. Reusing an ID with different terms fails. Only one surprise can wait at a time. The career keeps up to 64 receipts including cancellations.
- If the game is closed or access is off, open the game and check the grant. A failed check, no qualifying slot or failed save leaves the request unbooked. If the reply was lost during a captain switch, return to the original career before retrying.

## Author an open story

An agent can write an original [Wire pack](ORBIT_CONTENT.md#write-a-pack) in the conversation. This makes its contents visible to the client. To keep a surprise sealed, use the separate request above.

1. Call `get_universe` for the exact station, commodity and supplier IDs. Fetch the schemas with `tools/list`.
2. Pass `{"pack": …}` with the JSON object itself to `validate_content`. The [Ceres inspection](Examples/CeresInspection.json) is a complete example. The same size, checksum, dependency and economic limits apply to files and submissions.
3. Use `simulate_scenario` with the same arguments. Each story runs independently on a copy at the current berth or after the current trip. The control uses the same stock and published news. Compare `baseline` with `beforeRecovery` and `baselineClosing` with `closing`. Missing bids mean the warehouse has no room. A rush ending does not immediately restore inventory.
4. For a supplier decision, inspect `responses` for affordable stock hulls using a 1,600-credit working budget at pickup. Check net proceeds, credits per flight day and whether the ship can afford the return. The two standing examples use a 10,000-credit trading balance after the rush, sampling up to twelve departure windows 120 days apart. These benchmarks do not promise a profit for every captain or departure.
5. With **World Builder** access, call `install_content_pack`. The reply `awaiting_captain_review` means the offer is waiting in **Agents**. Only one proposal can wait. The player can review the news, images, market changes and lasting consequences before accepting or declining. Check `get_universe` for the installed revision.

Open submissions can include [campaigns](ORBIT_CAMPAIGNS.md#write-a-campaign) alongside news. Use `get_universe` `commissions` and `personalStories` to follow up [a captain's own history](ORBIT_CAMPAIGNS.md#follow-a-captains-own-history). These lists only describe the catalog. Whether this captain qualifies stays private, including in a rehearsal. The game resolves typed conditions, jobs and industrial changes. The agent has no command to edit a save, assign a price, move money, install code or bypass the captain’s review of a new model.

## Propose a new model

Ask a Game Master to compare an updated ship with an upgraded original. A World Builder can also submit the result for a captain to review.

> Design a successor to a medium freighter that can reach more destinations under load. Test a drive refit on the original first. Show the extra trips needed to recover the premium and what happens to current owners. Send the better design for review.

Use [Last of the Line](Packages/SpaceTraderKit/Sources/GameContent/Resources/LastCaravel.json) as the starting point. Check `supportsVariant` on the parent hull. Inspect `stories[].shipLaunch` in the trial and `shipyards` in the public universe after approval. The [shipyard guide](ORBIT_SHIPYARDS.md#propose-a-series-through-mcp) lists the limits, trial fields and durable effects.

### Submit a charter or wind-down

Check `tools/list` for `shipDesign` or `builderChange`. Both ship in Mac beta.13. In beta.12 you can still [test a series](#propose-a-new-model). All three options use the same tools and permissions.

- For an [original ship](ORBIT_SHIPYARDS.md#propose-an-original-ship), read `builders` and pick a hull with `designClass`. Compare `stories[].shipDesign.reference` with the nine builds. `shipDesigns` reports approved designs, class IDs and dates.
- For a [regional withdrawal or closure](ORBIT_SHIPYARDS.md#propose-a-builder-change), inspect `builderChanges`, `hulls[].territories`, current `dealers`, `parts` and `serviceProvider`. Compare the dates and coverage under `stories[].builderChange.comparisons`. Read the order impact before recommending a shutdown.

### Rehearse a pack from disk

The [Orbit MCP skill](.agents/skills/orbit-mcp/references/shipyards.md) includes an optional Python 3 helper for large local files. It runs the game's stdio executable in the current Mac session. It only validates and simulates. The same **Game Master** permission applies. Use the exact `command` value from **Copy MCP configuration** for `ORBIT_GAME` and your local JSON path for `DRAFT`.

```sh
python3 .agents/skills/orbit-mcp/scripts/rehearse.py "$DRAFT" --game "$ORBIT_GAME" --observe-days 180
```

Add `--validate-only` to check just the filing. To compare a revision, keep the same time settings and add `--baseline-id` with the previous `simulation.baselineId`. Open the result locally to inspect routes without putting encoded images into a prompt.

## Inspect a supply chain

Use **get_universe** to read the public `factories` array. Each record includes a station, inputs with quantities per batch and consumption in thousandths per day, an output, capacity and actual output in thousandths per day, limiting inputs in `missing` and a `storageLimited` flag. Planetary `market` rows already include those flows. Avoid counting them twice. `freightDays` gives the stock correction horizon for background carriers.

Before proposing freight, multiply the quantity by `ports[].market[].unitsPerItem`. A listing with `storage: "cryogenic"` requires a compatible `hulls[].reservedBay`. Read its `accepts` array for eligible commodity IDs. Capacity is shared by those goods and is already part of `hold`. The older `commodity` field gives one example. Fifty methane and 34 helium use the Narwhal's full 84-unit bay, leaving the 28 general units free. A dry ship can deliver polymer film to the same separators. Public models describe stock equipment. The link keeps the captain's actual load private.

For example, inspect `arcadia.fab` before changing wafer demand. A low chip output can reflect a shortage of metals instead. Rehearse both the input and the finished product. The [economy guide](ADDING_ECONOMY.md) covers the game definitions.

An order impact comparison for standing instructions includes `windowDays`. It observes up to 365 game days from the snapshot to bound the work. A later event can have no order comparison at all. A clean year does not guarantee a clean career. Only aggregate waits, stops, diversions and completed legs are disclosed.

## Propose a permanent market

From beta 27, check the hull’s `parts` in `get_universe` before designing a specialist delivery. Each part lists the resulting hold, tank, seats and capabilities with that system alone, plus its list price, first rigging fee and public suppliers. A negative `fuelSavingPercent` means the ship burns more fuel. A Shrike with a Salon can book two guests but gives up six units of hold. Check that the freight still fits. These figures reveal no captain’s equipment, discounts or stored parts.

From beta 17, each public hull in `get_universe` includes `requiredPaidTrips`, `bridge` and, where needed, `endorsement` and `training`. Respect [the route to that license](SHIP_PROGRESSION.md#collecting-and-qualifying) when authoring new designs. A rehearsal can fly a stock ship for comparison even when the player has yet to qualify. The captain's savings target, title record and personal training counts stay private.

Mac beta.13 adds [industrial charters](ORBIT_SETTLEMENTS.md#the-cold-chain). Check `tools/list` for `industryCharter` and read `get_universe`. The `workshops` array lists fixed mills, `settlements` lists rival bids, `passengerRoutes` gives public demand including next-shift parties, and `starliners` gives scheduled travel without a ship. Each settlement lists its `fullShiftLanes`. Match these IDs against `routes` and check `withdrawn` before suggesting a bulk run. Each market shows cargo size, warehouse target and capacity. Compare `baseSupplyMilliPerDay` and `baseDemandMilliPerDay` with the current rates to distinguish a structural shortage from a temporary event.

Use [the example](.agents/skills/orbit-game-master/references/cold-chain.json) as the `pack` in `validate_content` and `simulate_scenario`. Read `stories[0].industryCharter.bids`. The trial assumes the deliveries for backing have been earned. Each lab starts on its own copy, pays a real installation order and waits 180 days before comparison. Check the buyer, supplied input, food and bearings. Compare the economics of construction, supply and export, including `net`, `perFlightDay` and `canReturn`. Each flight is an independent test at its loading port. A market or orbital change can alter the next quote.

Only a World Builder can queue an installation for review. The captain decides whether to adopt it. Acceptance adds a permanent good and two unfunded bids. The register persists with the save. A charter can’t be switched off or replaced. New planets and docks still ship with the game.

## Rehearse a draft

Try asking an agent with Game Master access to run the following exercise.

> Draft a competing buyer for a Martian factory. Test an acquisition, an emergency delivery and a shutdown. Tell me which freight disappears and whether the starter ship can still make a living. Revise the payment and repeat the comparison on the same economy. Leave the draft uninstalled.

1. Look up `industries` in `get_universe`. The input and output rates give full-shift capacity in thousandths per day. Compare them with `currentInputMilliPerDay` and `currentOutputMilliPerDay` to see the current shift. An unchanged business uses the usual port rates. Status, owner and `capacityPercent` describe the current agreement. After the first change, `changedAt` gives the time of the last notice in game seconds. Use the returned site ID and existing commodities. Inspect the [working example](Packages/SpaceTraderKit/Sources/GameContent/Resources/FamilyBusiness.json).
2. Call `simulate_scenario` with the pack object in `pack`. Optional `startInDays` ranges from 0 to 3,650. Optional `observeDays` ranges from 30 to 730 and defaults to 365. Each story runs independently after the current crossing, if any. Market observations cover the event plus the requested period after closing, or that period after a campaign ending.
3. Keep the returned `baselineId`. Include it with the revised pack and matching time options to reuse the same starting conditions. Omitting it begins a new comparison. Only the most recent successful sample is retained in memory. A changed catalog, permission change or relaunch invalidates it. The ID cannot apply an old result to the captain’s save.
4. Read `stories[].branches` for every reachable job, refusal and missed deadline. A trial assumes introduction conditions have been met and uses one reachable entry to each step. Each delivery uses a fresh stock ship at the pickup port with 1,600 cr for a starter or 10,000 cr for later hulls. The first viable delivery advances the simulated world. These trials measure access to each job, without assuming the captain owns that ship or can reposition in time.
5. Inspect `economy` on an event or terminal branch. It reports baseline and changed stock, bid range, extra stockout days, and recovery to within 5% of the warehouse target relative to the control. Recovery is measured after a temporary report ends. Missing recovery means that threshold was never met in the observation window or does not apply to a permanent outcome. Compare `lostPostings`, `newPostings` and `starterWork` at the end. The latter is one example per affected port. A missing opportunity is a warning. `portsWithoutRescue` flags stranded starter hulls.
6. Inspect `spotCheck` for the largest inventory difference relative to the target. The test pairs an affected port with the cheapest control supplier and sends each stock hull on the same economy burn in both worlds, up to 24 units. The test uses the same quantity, date and budget per hull. Missing runs indicate an infeasible purchase, crossing or full sale. Compare net, outlay, net per flight day and whether a return flight is affordable. This tests one load at a point of stress. A captain can often find a better trade elsewhere.
7. If a route is active, `orders` replays it with and without the proposed change from the current clock plus the start offset. It reports stops, waits, substitutions and legs completed. The `interrupted` flag identifies a stop that only happened with the draft in place. The simulation assumes the captain ignores new requests. It excludes the approved destinations, amounts, passenger details and private calendar. A campaign can intentionally interrupt a route while still being viable.

A campaign gated by private career progress always rehearses from a history without it. The report is the same whether or not it has already begun here. If an installed revision defines that campaign, a warning says that an existing run keeps its pinned revision. Approved routes are not replayed for such a campaign. It changes no industry, so a route only changes if the captain takes its work. A public gate keeps the direct **already started** notice.

A rehearsal advances copies using published information and the submitted draft. It omits unpublished bulletins and tests one campaign at a time. Review warnings even when `viable` is true. For a large report, split the submission into smaller groups. After editing, revalidate against the current career and use **World Builder** to request review. An installed campaign continues locally after the client disconnects.

## Verify the connection

The Mac app also runs as a [stdio MCP helper](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/stdio). It supports [server discovery](https://modelcontextprotocol.io/specification/2026-07-28/server/discover) and the older [initialize handshake](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle). It forwards [tool calls](https://modelcontextprotocol.io/specification/2026-07-28/server/tools) to the running app over a user-only socket inside the app container. Starting the helper alone opens no game window.

On a development Mac with Xcode and Python 3, run `python3 script/check_orbit_mcp.py` from the project root. The [test client](script/check_orbit_mcp.py) builds a silent, isolated Mac host, talks to the actual executable, exercises all seven tools and repeats the booking. It also replays the same Vesper trial through the optional file helper and checks all three skill examples. The [native test](SpaceTraderTests/AgentLinkTests.swift) disconnects, reloads its disposable career and advances a century. The [simulation tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/WireCommissionTests.swift) also compare independent clocks, both outcomes and future paying work.
