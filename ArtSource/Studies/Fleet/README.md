# The civilian fleet

Open [the configurator](index.html) in a browser with this checkout intact. It starts on the Pelagic Petrel. The offline viewer covers the 18 factory hulls. The [Vesper](#export-one-wire-design) is a separate optional design in the game. Open **Ship plans** from the Hangar or Shipyard for the native inspector. The offline viewer also works without the game.

[![Eighteen civilian ship profiles grouped by builder](Fleet.png)](index.html)

## Reviewing a ship

- **Fleet** groups stock ships by builder. **To scale** compares their estimated lengths, measured from the stern to the bow without transparent margins. Pick any ship or use the left and right arrow keys.
- **Exterior** shows stock, one installation, then both together. Try changing only the utility. The hardware on the other mount stays put. Each hull remembers its last choices until the page closes.
- **Cutaway** removes the near pressure wall. Select a room in the drawing or by name to magnify it. Tap the detail, use **Full deck** or press Escape to step back.
- **At Ceres** places the selected build on maintenance stands at Mining One. The backdrop, crane, dock equipment and foreground come from the game. This still uses the berth camera for that class. Its framing differs from the fleet scale comparison.
- **All 9** shows every current combination at the same scale for this hull. Choose one to return to the exterior. Use the expand button to compare it with stock, open the pressure section or see it at Ceres without changing the build.
- **Refit** opens the hardware and rigging breakdown. A local file remembers the displayed hull, view and fittings in its URL, for example [a Petrel with a range kit and a freight rack](index.html#petrel/deck/hadal/freight).

## Construction

Every ship has room for one captain in addition to the listed passenger capacity. The sections show the near side of the occupied volume. Aisles, plumbing, stores, life support and some berths continue behind it. Lengths and the 1.75 m figure are visual estimates. Comparing the doorways and sleepers with that figure led to longer estimates for the Pipit and Skiff than in their initial briefs.

### Kite Packet Works

The Pipit keeps open space between its two swept forks. The captain and passenger use stacked bunks and share the folding table. Dart changes both bells and Longwing wraps cells around the roots. The utility sits on the short keel under the cabin. Swift has a longer mail vault and separate sleeping alcoves. Its system occupies the near nacelle or the shelf above it, leaving the dispatch rail free.

The 30 m Shrike keeps the clinic cases behind the bunk. Horizon and the Salon share the shoulder rails. Dispatch drawers fit beneath either. The 52 m Albatross carries two guest cabins above its vault. The observation terrace supports either the folding sail or a private gallery.

### Meridian Freight

The Cicada carries two projecting lockers and keeps its crane hatch clear. Its drawer or bottle hangs from a braced sling. The Mule runs one long occupied deck over two cargo bays. The Caravel moves the entire watch station, cabin and mess forward of a two-level freight grid. Both carry additions below their load beams, with Stacker on the aft structure or Relay at the drive.

On the 64 m Bastion, a protected walkway connects the bridge to both cargo banks. The aft rails carry the refrigeration compressors or the extra pallet deck. The lower trunnions take the utility equipment.

### Pelagic Orbital

The **Petrel** is a touring cutter. Its raised wheelhouse looks over the lounge. A guest sleeps aft and the captain sleeps beside the galley. The service deck behind the wheelhouse takes the cryo loop or the range cells. Two permanent sockets under the lounge take the utility. The whole pressure hull stays connected, with no rotating ring.

The [Tern](../Tern/README.md) carries four local passengers. The Manta has eight passenger bunks in two facing banks, a lounge and a clear space between its booms. Its system rides on the upper boom and the utility follows the gallery sill. The Skiff puts its sample bench above the sealed cold store. The Sounding keeps both crew decks forward of the four carriers and suspends the utility below the bow.

[Narwhal and Leviathan](OUTER.md) carry two grades of cryogenic cargo. Narwhal keeps the long vacuum jackets low over the keel. Leviathan suspends five vertical cassettes under a transfer deck. Each has its own pressure section, power hardware, attachment points and utilities.

### Caldera Heavy Industries

The Yoke leaves the entire sling open between its jaws. The Gantry keeps both traveling skips under the beam. Their fixed equipment rides to either side of the moving load. The Massif carries the system below the aft bin and the utility below the forward bin. All three bin mouths stay clear. The Massif uses the loaded stock painting for this study.

## Files and assumptions

- [The catalog](catalog.js) freezes the values in [ShippingNetwork](../../../Packages/SpaceTraderKit/Sources/GameContent/ShippingNetwork.swift), [ShipSystems](../../../Packages/SpaceTraderKit/Sources/GameCore/ShipSystems.swift), [PortServices](../../../Packages/SpaceTraderKit/Sources/GameCore/PortServices.swift) and [Shipyard](../../../Packages/SpaceTraderKit/Sources/GameCore/Shipyard.swift). The quote covers a first installation with new parts at list price. The hull, discounts and owned equipment are excluded. Hold includes reserved space. Fuel rate is relative to the stock hull. Availability, career gates, cargo and tank fill are outside the study. The Cicada shows current Meridian equipment. Its retained legacy parts are excluded.
- [Art](Art) contains 66 factory PNGs, four Vesper drawings and a [specialist equipment sheet](Art/specialists.json) generated with OpenAI ImageGen. See the production prompts for [Shrike](Art/shrike/prompts.json), [Bastion](Art/bastion/prompts.json) and [Albatross](Art/albatross/prompts.json). [The prompt log](prompts.json) records each selected prompt and the ordered references relative to the project root. The `drawing` field gives the path under `Art` without `.png`. The Manta and Massif use their [archived stock drawings](../../Archive/Hulls) directly. The approved Tern uses its original [drawings and prompts](../Tern/PROMPTS.md) and renderer.
- Each new `stock.png` is the fixed reference. `a.png` supplies the first builder system and freight hardware. `b.png` supplies the second system and auxiliary tank. Each includes the surrounding ship so the artist can follow the perspective and light. `deck.png` shows the inhabited section. The full donor images are working drawings. View the assembled results in the configurator.
- [Registration and room coordinates](plates.js) use untrimmed stock pixels. Each layer has a source, scale in X and Y, translation in X and Y, and one or more outlines on the stock drawing. [The renderer](renderer.js) replaces only these regions. The fixed frame allows projecting parts while the pressure section stays within the silhouette. [Ceres](ceres.js) uses the framed coordinates for the support heads at Mining One.

## Exporting for the game

With Playwright and its Chromium installed for Node, run `node ArtSource/Studies/Fleet/game.mjs` from the project root. This offline tool uses the study’s renderer to register the source drawings. The checked-in outputs build and run with Xcode alone.

- [plates.js](plates.js) uses **original drawing pixels** for the viewing box, stock span, seams, room centers and room widths. The span measures the visible stock hull for the common metre scale. The viewing box can extend outside the source image to leave clearance.
- [fixtures.mjs](fixtures.mjs) uses **final frame pixels** for each fitting’s roots and the two service points. [ceres.js](ceres.js) records camera width and baseline in scene units, followed by each stand’s fractional frame x and pixel y. Check the deepest legal combination at both wide and narrow dock widths.
- [game.mjs](game.mjs) exports the stock frame and packs the four individual installations plus the inhabited deck into a single transparent sheet per hull. Fully covered pixels are made opaque to prevent paint bleed. The Massif also exports an empty-bin frame for the moving ore rig. Its bin mouths and hoist targets use the same registration.
- [FleetArt.swift](../../../Packages/SpaceTraderKit/Sources/GameContent/FleetArt.swift) stores the derived locations and room notes. [ShipPainter](../../../SpaceTrader/Presentation/ShipFinish.swift) reads the requested tiles at 1×, paints the assembled exterior and applies the cutaway inside the resulting silhouette. [Ship plans](../../../SpaceTrader/Presentation/ShipPlans.swift) uses the active game catalog for equipment, capacity and costs.
- Add a new model in [ShippingNetwork](../../../Packages/SpaceTraderKit/Sources/GameContent/ShippingNetwork.swift), then add the matching art entry to the offline snapshot. The current four builders each offer two systems. Add a mask and roots for every offered part. For a new source format, extend the source loader and the key mapping. Run the [native checks](../../../BUILDING.md#isolated-native-tests) after exporting.

Full-size working drawings stay here. [Original sprites](../../Archive/Hulls) remain available as references, including the two factory drawings shared with the study. The public Starliner is a separate service.

## Export one Wire design

The [Vesper](Art/vesper) is an optional 42 m clipper by Northlight Works. Use its [filing](Art/vesper/filing.json), [length and system list](Art/vesper/registration.json), [source prompts](Art/vesper/prompts.json), four transparent drawings and matching entries in [plates.js](plates.js), [fixtures.mjs](fixtures.mjs) and [ceres.js](ceres.js) as the example. Its aft bay holds either Dart or Longwing. Its keel carries two removable panniers or an auxiliary tank. The guest cabin, flight deck and airlock remain accessible with both mounts occupied.

Run from the repository root with Node, Playwright with Chromium, and `sharp` available to Node. This tool was checked with Playwright 1.61.1 and sharp 0.35.6. Players and Xcode builds need none of these art tools.

```sh
node ArtSource/Studies/Fleet/game.mjs --wire vesper /tmp/Northlight.json
```

This mode writes a single [loadable pack](../../../Packages/SpaceTraderKit/Sources/GameContent/Resources/Northlight.json). It leaves the offline gallery, Swift index and factory catalog untouched. The renderer samples the fixed master and its tiles at half size, registers coordinates on the same pixel grid, compresses the two PNGs and calculates their checksums. Set `FLEET_DIAGNOSTICS` to an existing folder to inspect the exported frame and assembly sheet. Use the [file rehearsal](../../../ORBIT_MCP.md#rehearse-a-pack-from-disk) and [trial guide](../../../ORBIT_SHIPYARDS.md#propose-an-original-ship) before submitting an original design.

## Offline copies and checks

The viewer needs no install or local server. From the repository root, run `node ArtSource/Studies/Fleet/bundle.mjs` to make a single HTML file with the original PNGs. The output is `build/verification/Fleet/Fleet.html`.

For optional packaging and tests, make Playwright and its Chromium build available to Node. These commands use the original drawings in the checkout and write generated files under `build/verification/Fleet` except for the index image here.

```sh
cd ArtSource/Studies/Fleet
node bundle.mjs --webp
node verify.mjs
node sheets.mjs
```

The WebP build keeps the original dimensions. `--inline` makes a smaller, theme-aware copy for an embedded reader. Pass a specific bundled HTML path to `verify.mjs` to check that edition. It checks each of the 162 combinations, pressure sections, independent mount masks, room selection, dock contacts, price displays, navigation and six viewport widths. The [sheet exporter](sheets.mjs) writes `Fleet.png` and a linked 19-page `Fleet-sheets.pdf`.
