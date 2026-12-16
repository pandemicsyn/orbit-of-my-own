# Orbit story packs

The [Orbit Evolution Roadmap](ORBIT_EVOLUTION_ROADMAP.md) starts with portable events for the System Wire. The game includes [Salvage dividend](Packages/SpaceTraderKit/Sources/GameContent/Resources/SalvageDividend.json). It loads through the same decoder, catalog checks and market simulation as a player’s pack.

For contacts, competing jobs, delayed letters and permanent changes at an industrial site, read [Captain’s mail](ORBIT_CAMPAIGNS.md). To schedule a hidden event or test a draft through a Mac agent, see [the MCP guide](ORBIT_MCP.md).

## Try a local story

1. Sign a license. Open the **System Wire** and choose the books icon beside the date.
2. Choose **Import story pack** and select [ArcadiaNightShift.json](Examples/ArcadiaNightShift.json). Check the report and the extra draw on Mars’s ore stock before choosing **Install pack**. Cancel to leave the career unchanged.
3. Open **Guide** to read the story. The Wire chooses from eligible stories on its [usual rotation](WORLD_EVENTS.md#guarantees-and-timing). Installing never advances time or interrupts the first three reports.
4. Disable the pack in **Wire Library** to stop new editions. Reports already published keep running. Enable it again to return it to rotation.

Imports belong to one career. The save contains a copy of the definitions and artwork. Move or delete the source file freely. To publish an update, keep the namespace and story IDs and increase the revision. The game checks the whole proposed library and saves it before switching. Previous editions retain their own artwork and terms.

## Change a trade route

Import [Ceres Inspection](Examples/CeresInspection.json). The story has priority at the next eligible salvage slot after the opening reports. It can take several game years. The temporary machinery rush runs on the market clock. **Wire → Awards** opens a separate 730-day qualification window at the first attended berth after the bulletin and any approved itinerary.

Carry two Machinery crates from Mars to Ceres to open **Arcadia seal kits**, a standing order for three crates at a time. If the rig cannot be dispatched, the office checks for four Mail Pods of test records from Venus. Both jobs require real stock, room and a loaded flight within range. Passing or missing the deadline gives the license to **Gateway lock assemblies**, a ten-crate run from Earth-Luna.

One delivery at the cutoff still counts. A late load stays aboard. The winning route can post at the next board refresh or arrival when the receiving warehouse needs a shipment. Open the register from a posting to see the original reason, award date and any qualifying receipt, even after the bulletin drops out of Archive.

## Write a pack

Use a UTF-8 JSON file up to 1 MiB. Start with the [example](Examples/ArcadiaNightShift.json). The v1 decoder accepts the fields below. Omit unused optional fields. Unknown keys, null values, scripts, filesystem paths and URLs for external resources have no role in the format.

| Pack field | Meaning |
| --- | --- |
| `schemaVersion` | Use `1`. |
| `namespace` | A permanent identifier, e.g. `arcadia.works`. The game reserves the `orbit.` prefix. |
| `revision` | An integer from 1 to 1,000,000. An update must be newer than the installed revision. |
| `title` | A single line up to 72 characters. |
| `stories` | Rotating stories. Use an empty array when there are none. Stories, campaigns and a shipyard filing share 1–12 slots. |
| `campaigns` | Up to four [branching campaigns](ORBIT_CAMPAIGNS.md#write-a-campaign) and 16 steps in total. |
| `shipLaunch` | One optional [model launch](ORBIT_SHIPYARDS.md#propose-a-series-through-mcp). The captain's approval starts a permanent production schedule. |
| `shipDesign` | An [original ship](ORBIT_SHIPYARDS.md#propose-an-original-ship) with a class, regional sales, optional manufacturer charter, refits, cutaway and two PNGs. |
| `builderChange` | A [dealer withdrawal or factory closure](ORBIT_SHIPYARDS.md#propose-a-builder-change) with a replacement parts network. |
| `industryCharter` | A standalone [product and two rival bids](ORBIT_SETTLEMENTS.md#the-cold-chain). Use `stories: []` and omit other filings, campaigns and illustrations. The charter stays with that career. |
| `requires` | Optional list of objects with `namespace` and `minimumRevision`. Install dependencies first. A pack cannot depend on itself, directly or through other packs. |
| `assets` | Up to twelve optional illustrations. Each has an `id`, lowercase hex `sha256` of the image bytes and base64 `png`. Use a still image up to 512 KiB and 2048 pixels per side. |

Use at most one of `shipLaunch`, `shipDesign` and `builderChange` per pack. Mac beta.12 accepts `shipLaunch`. Mac beta.13 adds original designs, builder changes and industrial charters. Check the running schema before drafting. A confirmed schedule, design and service agreement are permanent. Subsequent editions can add stories but cannot replace the signed terms. The game pins the original filing when future stories are disabled.

IDs start with a lowercase ASCII letter. Use up to 64 lowercase letters, digits, dots or hyphens. Avoid trailing and consecutive dots. A career can hold 32 pinned revisions totaling 4 MiB, including bundled, updated and disabled packs. These limits bound offline validation and checkpoint size.

### Stories

- Give each report an `id`, a `headline` of up to 78 characters and up to 600 characters each for `report`, `update` and `resolution`. All four lines are required.
- Choose an existing calendar `slot`. A `System` story can use `scrap` or `relay`. A `Station`, `Planet` or `Regional` story uses `heat`. These select a place in the rotation and a default illustration. Use `artwork` to select a PNG by ID in this pack. A new story has its own identity even when it shares a slot.
- Use `leadDays` from 1–730, `durationDays` from 50–1200 and `recoveryDays` from 1–365. Allow for up to 10% variation in duration. The maximum combined span is 1,600 days for system stories and 2,000 otherwise.
- List 1–18 `impacts`, once per station and commodity pair. Station and planet reports affect one port. Regional and system stories must reach at least two.
- A system story may nominate an approved `supplyProgram` that affects its destination and commodity. Use `ceres.airlocks` for Machinery at Ceres, `mars.galley` for Food at Mars or `venus.trim` for Machinery at Venus. The [shipping network](Packages/SpaceTraderKit/Sources/GameContent/SupplyPrograms.swift) sets the routes and funding. Each license is offered once per career. An existing sealed commission retains its reservation even if a later pack requests the same license.

### Market effects

Use the stable `station` and `commodity` IDs from the [shipping catalog](Packages/SpaceTraderKit/Sources/GameContent/CeresTradingRoom.swift). Each change must move stock. The exchange sets the price and honors reservations.

| Optional field | Units | Allowed values |
| --- | --- | --- |
| `supplyMilliPerDay` | Thousandths of one item per day | −750 to 750 |
| `demandMilliPerDay` | Thousandths of one item per day | 0–750 |
| `batchUnits` | Whole items spread across the first 45 days | Up to 300 in either direction, limited by warehouse capacity |
| `delayDays` | Days after the first impact starts | Nonnegative, with at least 45 days left before the earliest possible recovery |

The net daily rate must also stay within ±750 thousandths. Missing quantities default to zero. A negative batch removes stock. In the example, an extra 140 thousandths of ore per day means a demand increase of 14 units over 100 days, subject to available stock.

## Verify a change

Run `swift test --package-path Packages/SpaceTraderKit --filter OrbitContentTests`. The [tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/OrbitContentTests.swift) replay the original Swift version of Salvage dividend alongside the JSON version, compare markets and bids, exercise a cold restore with old artwork and reject broken packs. The [native tests](BUILDING.md#isolated-native-tests) cover failed writes and forecast invalidation.
