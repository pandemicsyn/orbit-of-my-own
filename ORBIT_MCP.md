# Commission a surprise in Orbit

The System Wire can schedule one private event for this career. A rush changes prices for a while. Your response decides which of two suppliers gets a lasting freight route. You can play without an agent, or let a local agent request an event on your Mac.

## Try it in the game

1. Finish your first delivery. Open **System Wire** and select the books icon beside the date.
2. In **Surprises**, choose a window of 10, 25, 50 or 100 game years and select **Commission one surprise**. The receipt confirms the window. You can cancel here until publication.
3. Keep flying. The Wire announces the event on its usual calendar. The first market impact also falls inside the requested window. Pausing freezes the countdown. At an idle berth the clock runs in real time, so a long window can take many trips.
4. Open **Wire → Awards** after the news breaks. Look at both possible routes before responding. The special market conditions run on world time, even while you're away. The response deadline starts at the first attended berth after your approved trip or itinerary. Passing or missing the deadline awards the other supplier the contract.

The game chooses among six authored scenarios, varies the demand and timing, and saves the exact edition. Each of three supplier licenses can be awarded once. This first set therefore supports up to three such decisions per career, including any triggered by [story packs](ORBIT_CONTENT.md). A real shortage can temporarily keep the winning route off the board. Its award stays on file.

## Connect a Mac agent

1. Launch the build you intend to play and sign in as a captain. Open **System Wire → books → Agents**.
2. Select the least access you need. The switch starts at **Off** each launch. The grant applies to local clients running under your Mac account. It stays active in the menu bar until you switch it off or quit.
3. Select **Copy MCP configuration**. Add the `orbit` entry to your client's local server configuration. If it asks for individual fields, use the copied `command` as the executable and the single argument `--orbit-mcp`. Keep the path intact, including spaces. Copy again if you move the app.
4. Connect the client. Try *“Use Orbit to show me today's Machinery prices at Mars and Ceres.”* For a surprise, enable **Game Master** and try *“Ask Orbit for one system event in the next 100 game years. Tell me only whether it was accepted.”*

The game includes the helper. There is no separate server install, account, listening network port or model API key for Orbit. Your MCP client may share the public data it reads with its model provider. Only grant access to clients you trust. The iPad and iPhone game can load story packs and run local commissions. The external connection is Mac-only.

| Grant | Available tools | What can change |
| --- | --- | --- |
| Observer | `get_universe` | A read shows public market prices, routes, ships, installed pack revisions, live headlines and supported licenses. It excludes the wallet, personal details, seed and unpublished schedule. |
| Game Master | Observer plus `validate_content`, `simulate_scenario` and `commission_surprise` | Validation and simulation use copies. An accepted surprise writes one reservation with an approved supplier choice. |
| World Builder | Game Master plus `install_content_pack` | A valid submission waits for **Review pack → Install pack** in the game. Switching access or quitting discards pending submissions. |

Only the running game writes saves. Turning access off cancels checks in progress. A confirmed reservation survives disconnection, quit and reload. Open **Surprises** to cancel it, including when the original client is gone.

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
- Retry an interrupted request with the same ID and terms. The game returns the original receipt with its current status, including after cancellation. Reusing an ID with different terms fails. Only one surprise can wait at a time. The career keeps up to 64 receipts including cancellations.
- If the game is closed or access is off, open the game and check the grant. A failed check, no qualifying slot or failed save leaves the request unbooked. An interrupted connection can lose the reply to a successful save, so retry with the original ID.

## Author an open story

An agent can write an original [Wire pack](ORBIT_CONTENT.md#write-a-pack) in the conversation. This makes its contents visible to the client. To keep a surprise sealed, use the separate request above.

1. Call `get_universe` for the exact station, commodity and supplier IDs. Fetch the schemas with `tools/list`.
2. Pass `{"pack": …}` with the JSON object itself to `validate_content`. The [Ceres inspection](Examples/CeresInspection.json) is a complete example. The same size, checksum, dependency and economic limits apply to files and submissions.
3. Use `simulate_scenario` with the same arguments. Each story runs independently on a copy at the current berth or after the current trip. The control uses the same stock and published news. Compare `baseline` with `beforeRecovery` and `baselineClosing` with `closing`. Missing bids mean the warehouse has no room. A rush ending does not immediately restore inventory.
4. For a supplier decision, inspect `responses` for affordable stock hulls using a 1,600-credit working budget at pickup. Check net proceeds, credits per flight day and whether the ship can afford the return. The two standing examples use a 10,000-credit trading balance after the rush, sampling up to twelve departure windows 120 days apart. These benchmarks do not promise a profit for every captain or departure.
5. With **World Builder** access, call `install_content_pack`. The reply `awaiting_captain_review` means the offer is waiting in **Agents**. Only one proposal can wait. The player can review the news, images, market changes and lasting consequences before accepting or declining. Check `get_universe` for the installed revision.

The first version accepts story definitions and bounded stock changes. It has no tool for editing a save, assigning a price, transferring credits, installing executable code, adding a hull or creating a branching mission. See the [next stages](ORBIT_EVOLUTION_ROADMAP.md#4-let-people-remember).

## Verify the connection

The Mac app also runs as a [stdio MCP helper](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/stdio). It supports [server discovery](https://modelcontextprotocol.io/specification/2026-07-28/server/discover) and the older [initialize handshake](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle). It forwards [tool calls](https://modelcontextprotocol.io/specification/2026-07-28/server/tools) to the running app over a user-only socket inside the app container. Starting the helper alone opens no game window.

On a development Mac with Xcode and Python 3, run `python3 script/check_orbit_mcp.py` from the project root. The [test client](script/check_orbit_mcp.py) builds a silent, isolated Mac host, talks to the actual executable, exercises all five tools and repeats the booking. The [native test](SpaceTraderTests/AgentLinkTests.swift) disconnects, reloads its disposable career and advances a century. The [simulation tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/WireCommissionTests.swift) also compare independent clocks, both outcomes and future paying work.
