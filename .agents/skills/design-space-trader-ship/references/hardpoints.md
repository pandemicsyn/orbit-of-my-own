# Fitting a hull

A hardpoint is a named patch of **fixed load-bearing structure** with room behind it. Establish that space in the brief. A cooler needs a thermal path, a drive needs a thrust path, tanks need protected feeds and a rack needs access. A shop illustration shows the whole loose unit. Show only the working face of a recessed fitting. A projecting assembly also needs its supports and its own silhouette.

## Reserve space by function

Identify the panel and its support in words before measuring. Plan two simultaneously occupied sites on any side-view sprite that supports both fittings. A drive can use a third, alternative site because it occupies the builder slot.

| Slot | Choose | Keep clear |
| --- | --- | --- |
| Builder system | A removable engineering cassette, radiator face, cargo frame between fixed posts, or side of a service trunk. Verify every non-drive builder option can use this panel. | Exhausts, hinge lines, rotating structure, glazing, intake openings that still need to function |
| Builder drive | A drive casing or nacelle that transfers thrust into the hull. Align it with the same bank as the other drives. | Cargo doors, the pilot cabin, a fin tip and any free space between pods |
| Utility | A separate protected locker in the keel, spine, near boom, fixed hoist housing or a second cargo frame. A rack needs loading access and a tank needs a clamped cradle with a feed path. | The builder site in every configuration, crane hatch, side door, plug for dock fuel, landing gear, passenger spaces and moving cargo |

Use the crew door, a maintenance sill or an existing panel seam for scale. The fitted face follows one plane and has a physical edge, frame or fastener at its perimeter. Route a service trunk to it. If it straddles a seam between the foreground ship and a structure behind it, the entire image may be opaque and the installation can still be impossible. Inspect negative space and depth by eye.

## Structural refits

Classify the change by its physical effect before asking for art.

- An **internal** change can leave the hull intact. Expose a vent, sensor or service hatch only when it has a purpose.
- A **recessed** change can replace one face in a panel. Measure the panel opening and locate its fixed roots.
- A **structural** change replaces or extends a section of this particular ship. Name the roots on solid structure and the space the addition will occupy. For instance a Tern pannier hangs from two locks on the keel. Its brackets take the load, its shadow meets the beam and its volume lies outside the original silhouette. The Manta has a different installation that suits its split booms.

Register every change to one untrimmed master with room for the largest combination. Keep the bow, pilot, airlock, drive bells and lights fixed. Ask for an edit of the stock art, changing one area only. Keep separate artwork for the new working volume, its joint and any structure in front. In a study, a registered section containing all three can replace that region. Check the join on a bright and dark field. Never paste an inventory icon over paint or stretch a generic rectangle to make a tank. Never clip a projecting cargo pod to the old hull alpha.

## Measure on the final frame

Start with the [fleet sources](../../../../ArtSource/Studies/Fleet/README.md#exporting-for-the-game). `plates.js` records an untrimmed drawing, a viewing box and replacement outlines. Preserve space around the entire silhouette at the largest combined fit. The final frame begins at the viewing box’s upper left. Subtract its left and top from each drawing point before measuring the roots, hatch or socket.

Each named hardpoint in `ShipDesign.Plan` has a note, a layer and one or more load-bearing roots. Each root must land on opaque pixels on **both** the stock ship and its registered fitting. Mark a root on every independent branch. A fork needs two. A rack with two suspension locks needs both locks.

- On **Tern**, Rime and Hadal use the pad above the aft drives. Separate keel yokes carry two freight cases or the auxiliary bottle. The airlock and lower window sill remain clear.
- On **Manta**, the system follows the upper boom. A rack or tank hangs from the gallery sill. Leave the open fork, cabin windows and docking collar visible.
- On **Petrel**, the aft service deck sits behind the raised wheelhouse. Both utility sockets are below the lounge. Keep one continuous pressure hull.

Check points on the framed PNG with the repository helper. It prints entries for `fixtures.mjs` after checking the nine-pixel square around each point. The examples refer to the current Manta and Tern.

```sh
measure=.agents/skills/design-space-trader-ship/scripts/measure.swift
assets=SpaceTrader/Assets.xcassets
swift "$measure" "$assets/ship.manta.docked.imageset/ship_manta_docked.png" rime 381 183 749 241
swift "$measure" "$assets/ship.tern.docked.imageset/ship_tern_docked.png" freight 672 577 1437 577
```

## Wire and check

1. Follow [Adding a ship](../../../../ADDING_SHIPS.md#2-supply-the-art). Register new drawing sources, conversion masks, rooms, measured contacts and support heads. The export writes the native index and the per-hull sheets. Keep the full working drawings out of the app bundle.
2. [ShipPainter](../../../../SpaceTrader/Presentation/ShipFinish.swift) draws the builder assembly and utility at their registered coordinates, grades the exterior, then opens the inhabited volume. Only the cutaway is constrained by the exterior alpha. Card details and the workshop guide use the same layer and roots.
3. Run the Swift catalog checks and [isolated native tests](../../../../BUILDING.md#isolated-native-tests). Check empty and loaded hulls, both slots alone and together, paint and cutaways. The Yoke’s moving load, Massif’s bin edges and Cicada’s sliding hatch need explicit clearance.
4. In **Hangar → Refit** select a part and tap its location. Compare the markers with visible brackets. In the Mac Dock Tour use **Workshop → Compare hulls → Mount guides**. Inspect the ship in **Ship plans** with the markers hidden and tap every room on the cutaway.
5. If a root misses its support, remeasure the structural connection or redraw it. If a part covers a window, moves the nose, fills a gap or interferes with a second installation, revise the donor or seam mask and repeat the checks.
