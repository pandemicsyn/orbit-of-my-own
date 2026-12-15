---
name: design-space-trader-ship
description: Design, redraw or review civilian ships for An Orbit of My Own (Space Trader). Use for hull classes, human scale, habitable interiors, manufacturer identity, pixel art, structural refits, hardpoints and in-game integration. Skip unrelated economy tuning and ordinary flight planning.
---

# Space Trader ship designer

Start with the requested deliverable. For a concept, give a short design brief with a buildable hardpoint plan. For an art request, also make and inspect the requested art. For a playable hull or an in-game revision, carry the design through the catalog, fittings, berth and tests. Keep existing serials, performance, prices and saves intact when the request is visual.

## Establish the design

1. Read [the builder and class guide](references/design-language.md). Pick the work, the operator and the length of a typical trip. Distinguish the ship's job, physical size and purchase tier. Verify current models in `Packages/SpaceTraderKit/Sources/GameContent/ShippingNetwork.swift` from the project root.
2. Inspect the actual factory art next to a ship from its builder and a ship with a comparable job. Follow each `Contents.json` inside `SpaceTrader/Assets.xcassets`. The example paths in [the guide](references/design-language.md) identify assets by name. Use the Manta for inhabited proportions, the Massif for load paths, the Cicada for stepped surface detail, the builder for construction and the job for silhouette.
3. Block out [the inhabited volume](references/design-language.md#design-from-the-inside-out) before sketching the exterior. Walk from the airlock to the flight deck, mess, berths and washroom. Count crew separately from paying passengers. Keep this space even on a fast packet and protect it through every refit.
4. Describe the hull in a sentence that still works in silhouette. Name one feature a human uses, two structural cues that survive a repaint and the physical difference from the nearest existing model. If two designs are too alike, consider a related model or reassignment before discarding art.
5. Plan the [hardpoints](references/hardpoints.md) **before drawing**. Name the solid support, access route and visible face for each builder part and the utility, plus the drive when separate. Locate the crane hatch, fuel coupling, landing feet and moving clearances. Sketch the most crowded legal loadout. In a concept, describe locations relative to structure. Measure final coordinates only from the chosen sprite.
6. For a configurator or evolution study, lock a stock master, then draw [hull-specific changes](references/hardpoints.md#structural-refits). Keep the same visible features in the same pixels as equipment changes. Show stock, each fitting and a combined build at equal scale. Keep the study separate from the playable game until requested.

## Produce and review

For raster art use the available imagegen workflow with the actual references. Apply the camera, materials and scale cues in the guide. Record the exact prompt and references for selected art. Compare factory and repainted thumbnails at 120 px, then inspect a populated berth. The ship should read as working equipment in the same light as the port. A beautiful isolated render can still fail here.

For a game change, follow `ADDING_SHIPS.md` and `BUILDING.md` in the checkout. The live Swift catalog and asset catalog are authoritative. Measure the roots on a framed stock export with [the measurement helper](scripts/measure.swift). Register each assembly and deck section using the [fleet source guide](../../../ArtSource/Studies/Fleet/README.md#exporting-for-the-game). Re-export the textures and Swift index with `game.mjs`. Check the crew scale and every room in Ship plans. Inspect fitted ships with guides hidden, then turn on the guides to verify support. Compare empty, builder-only, utility-only and both together. Check each legal pairing, especially a split tail, open sling or animated hold. Where there is no supporting surface, change the hull or design an internal installation.

For gameplay changes also check dealer access, cargo and passenger work, empty-wallet recovery, travel time and operating income against the current progression guide. Keep proposals visibly separate from ships already in the game. Report the chosen visual references, any intentional exceptions, verification performed and unresolved fit issues.
