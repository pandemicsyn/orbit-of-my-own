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
- A **recessed** change can replace one face in a panel. Use the existing measured aperture and the helper below.
- A **structural** change replaces or extends a section of this particular ship. Name the roots on solid structure and the space the addition will occupy. For instance a Tern pannier hangs from two locks on the keel. Its brackets take the load, its shadow meets the beam and its volume lies outside the original silhouette. A Manta would need a separately drawn installation that suits its split booms.

Register every change to one untrimmed master with room for the largest combination. Keep the bow, pilot, airlock, drive bells and lights fixed. Ask for an edit of the stock art, changing one area only. Keep separate artwork for the new working volume, its joint and any structure in front. In a study, a registered section containing all three can replace that region. Check the join on a bright and dark field. Never paste an inventory icon over paint or stretch a generic rectangle to make a tank. Never clip a projecting cargo pod to the old hull alpha.

The current game renderer supports **recessed faces only**. A structural study belongs outside the game asset catalog. For production, define clearances, attachment roots, allowed silhouette changes and occlusion per hull. Add rendering and regression coverage for the new outlines, paint and feet before replacing playable art. Check both slots together, with the crew spaces preserved. Keep the solid-support test on the attachment roots. Its old perimeter test applies to recessed parts only.

## Two recessed examples in the live game

- **Manta.** Rime or Hadal occupies the lower, near-side drive's existing radiator aperture. The utility replaces a narrow service plate on that same boom further forward. The open fork, observation windows and upper docking collar remain clear. A fan across the gap or cylinders hanging from the passenger gallery fail.
- **Tern.** The lower engine grille accepts the system. The utility sits behind a keel access face below the windows, forward of the airlock. The side door and fuel port remain usable.

For other ships, read the named sites in `ShippingNetwork.models`. Compare builder signatures and physical exceptions in [the design guide](design-language.md). The Yoke's lift frame, Massif's moving bin edges and Cicada's sliding roof hatch all need explicit clearance. The original in-game Petrel still needs its center clear. For the [new Petrel study](../../../../ArtSource/Studies/Fleet/README.md#pelagic-orbital), check the aft service deck and the two fixed keel sockets instead.

## Measure from the final sprite

In `Packages/SpaceTraderKit/Sources/GameCore/ShipDesign.swift`, `Hardpoint` records a name, center x and y, width, height, drop and lean. Coordinates start at the upper left of the **untrimmed** PNG. Horizontal distances divide by its width. Vertical distances divide by its height. Drop is the y change from left to right. Lean is the x change from top to bottom. Both offsets are fractions of the source dimensions. A landing `Pad` is independent.

Mark the top left, top right and bottom left **in that order**. The fourth corner completes the parallelogram. The helper accepts source pixels including the margin. Run from the checkout root on a Mac.

```sh
measure=.agents/skills/design-space-trader-ship/scripts/measure.swift
hull=SpaceTrader/Assets.xcassets/ship.manta.docked.imageset/ship_manta_docked_v2.png
swift "$measure" "$hull" system "Aft radiator bay" 128 411 254 415 128 503
swift "$measure" "$hull" utility "Near drive boom" 464 468 648 477 464 509
```

The output is a Swift initializer for `systemMount`, `driveMount` or `utilityMount`. The helper samples the whole proposed face on the original alpha channel. Check the rounded values again in the native tests. A large hole, partial alpha or a flipped face should fail. A painted window may pass, so also inspect the sprite. Remeasure after a change in silhouette, aspect, margin or framing.

## Wire and check

1. Set the sites on the model's `design` in `Packages/SpaceTraderKit/Sources/GameContent/ShippingNetwork.swift`. Name each panel as a mechanic would. The name appears on the Refit locator. Drives resolve through `driveMount`, other builder systems through `systemMount`, and either utility through `utilityMount`. Empty slots leave the factory art visible. A new internal-only or external silhouette-changing part needs an explicit presentation decision.
2. The installed faces live in `ship.installed-equipment`. `SpaceTrader/Presentation/ShipFinish.swift` projects each onto its own plane after livery painting, with the original hull alpha. A new part needs an installed face and a separate inventory icon. For a genuinely projecting part, author a hull-specific silhouette, brackets and occlusion, then extend the renderer and its tests. Never enlarge an inventory icon to serve as the mounted art.
3. Check catalog support, angle, corners, rig clearance and simultaneous occupancy with `swift test --package-path Packages/SpaceTraderKit --filter GameContentTests`. Follow `BUILDING.md` for isolated Mac and iPad tests. The native `CeresTests.fittedHardwareHasSolidSupportOnEveryHull` checks the supporting pixels, the visible change inside the guide and a perimeter just outside it, with each fitting alone and in every available pair. Check test counts before reporting success.
4. Use **Hangar → Refit** and tap the named location to show the footprint. On the Mac development build, **Dock Tour → Workshop → Compare hulls → Mount guides** draws both projected faces. Compare factory, each fitting alone and all legal pairs in neutral and bright liveries. Also check a small ship list, the live dock with the fuel rig, the landing feet, animation extremes and the map. A separate plan-view icon has its own camera.
5. Diagnose failures at the source. If occupied panels share space, move a site. If artwork floats, crosses a hinge or obscures a window, remeasure or redraw the support. Clipping a misplaced icon to opaque pixels cannot establish structural support.
