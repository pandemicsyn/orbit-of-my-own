# Orbit story packs

The [Orbit Evolution Roadmap](ORBIT_EVOLUTION_ROADMAP.md) starts with portable events for the System Wire. The game includes [Salvage dividend](Packages/SpaceTraderKit/Sources/GameContent/Resources/SalvageDividend.json). It loads through the same decoder, catalog checks and market simulation as a player’s pack.

## Try a local story

1. Sign a license. Open the **System Wire** and choose the books icon beside the date.
2. Choose **Import story pack** and select [ArcadiaNightShift.json](Examples/ArcadiaNightShift.json). Check the report and the extra draw on Mars’s ore stock before choosing **Install pack**. Cancel to leave the career unchanged.
3. Open **Guide** to read the story. The Wire chooses from eligible stories on its [usual rotation](WORLD_EVENTS.md#guarantees-and-timing). Installing never advances time or interrupts the first three reports.
4. Disable the pack in **Wire Library** to stop new editions. Reports already published keep running. Enable it again to return it to rotation.

Imports belong to one career. The save contains a copy of the definitions and artwork. Move or delete the source file freely. To publish an update, keep the namespace and story IDs and increase the revision. The game checks the whole proposed library and saves it before switching. Previous editions retain their own artwork and terms.

## Write a pack

Use a UTF-8 JSON file up to 1 MiB. Start with the [example](Examples/ArcadiaNightShift.json). The v1 decoder accepts the fields below. Omit unused optional fields. Unknown keys, null values, scripts, filesystem paths and URLs for external resources have no role in the format.

| Pack field | Meaning |
| --- | --- |
| `schemaVersion` | Use `1`. |
| `namespace` | A permanent identifier, e.g. `arcadia.works`. The game reserves the `orbit.` prefix. |
| `revision` | An integer from 1 to 1,000,000. An update must be newer than the installed revision. |
| `title` | A single line up to 72 characters. |
| `stories` | One to twelve stories. Give each a unique `id` within the pack. |
| `requires` | Optional list of objects with `namespace` and `minimumRevision`. Install dependencies first. A pack cannot depend on itself, directly or through other packs. |
| `assets` | Up to twelve optional illustrations. Each has an `id`, lowercase hex `sha256` of the image bytes and base64 `png`. Use a still image up to 512 KiB and 2048 pixels per side. |

IDs start with a lowercase ASCII letter. Use up to 64 lowercase letters, digits, dots or hyphens. Avoid trailing and consecutive dots. A career can hold 32 pinned revisions totaling 4 MiB, including bundled, updated and disabled packs. These limits bound offline validation and checkpoint size.

### Stories

- Give each report an `id`, a `headline` of up to 78 characters and up to 600 characters each for `report`, `update` and `resolution`. All four lines are required.
- Choose an existing calendar `slot`. A `System` story can use `scrap` or `relay`. A `Station`, `Planet` or `Regional` story uses `heat`. These select a place in the rotation and a default illustration. Use `artwork` to select a PNG by ID in this pack. A new story has its own identity even when it shares a slot.
- Use `leadDays` from 1–730, `durationDays` from 50–1200 and `recoveryDays` from 1–365. Allow for up to 10% variation in duration. The maximum combined span is 1,600 days for system stories and 2,000 otherwise.
- List 1–18 `impacts`, once per station and commodity pair. Station and planet reports affect one port. Regional and system stories must reach at least two.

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
