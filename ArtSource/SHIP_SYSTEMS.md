# Builder equipment

Eight original transparent cutouts created with the built-in imagegen tool on 14 December 2026. The single-resolution PNGs in the asset catalog are the originals. The icons illustrate loose units. The refit buttons show each [installed assembly](#installed-equipment) on the selected ship.

The [five specialist icons](Studies/Fleet/Art/specialists.png) come from one [equipment study](Studies/Fleet/Art/specialists.json). The Shrike, Bastion and Albatross each use their own [registered builds](Studies/Fleet/README.md) to show the installation on the ship.

## Common prompt

Create one original transparent inventory sprite for a ship upgrade in a commercial space-trading game. Stylized industrial pixel art with the feel of a carefully hand-placed 128 x 88 pixel illustration scaled up, crisp stair-stepped edges, chunky panels, deep blue-black outline, top-left ivory highlights, worn metal, convincing joints and a few tiny cyan status pixels. In three-quarter side perspective from slightly above, long axis horizontal from rear left toward forward right. Center a SINGLE complete compact piece of bolt-on industrial hardware in full view, about 85 percent of the wide landscape canvas, surrounded by a little true alpha padding on all sides. Strong and instantly distinct silhouette readable as a tiny icon. Isolate on a genuinely transparent background. No ship, cabin, environment, floor, shadow on ground, characters, exhaust, lettering, text, numbers, logo, badge, frame, watermarks or UI.

## Individual prompts

Append one paragraph to the common prompt and request a transparent background. Run each separately.

### [system.dart](../SpaceTrader/Assets.xcassets/system.dart.imageset/system_dart.png) · 1699x926

Kite Packet Works Dart drive. A light and very fast civilian propulsion cassette, single short barrel-shaped jet unit with a clearly visible large black open flared bell at the left, recessed copper petals and an icy cyan core ring, tightly wrapped by brushed warm ivory racing fairings with vermilion stripes and a small swept triangular black radiator fin on the top right. Dark graphite attachment sockets.

### [system.longwing](../SpaceTrader/Assets.xcassets/system.longwing.imageset/system_longwing.png) · 1697x927

Kite Packet Works Longwing fuel system. Lightweight twin streamlined ivory foil-wrapped teardrop fuel bladders with vivid red racing stripes, joined by a low black wing-shaped titanium cradle. Exposed copper valve cluster and looped red fuel line at the rightmost end. No nozzle, closed ends.

### [system.stacker](../SpaceTrader/Assets.xcassets/system.stacker.imageset/system_stacker.png) · 1672x941

Meridian Freight Stacker cargo frame. A chunky long cobalt-blue, double-height skeletal container lift with steel-blue corner posts, three large yellow diagonal crossbraces, two nested silver sliding pallet rails, two compact navy corrugated cargo bins and gold corner locks. An open structural gap through the center.

### [system.relay](../SpaceTrader/Assets.xcassets/system.relay.imageset/system_relay.png) · 1672x941

Meridian Freight Relay hybrid drive. A heavy rectangular cobalt-blue armored power unit with two big recessed square exhaust nozzles at the left set side by side, bright cyan grille slits, a big pale gold belt wrapped around its ribbed case and chunky white socket caps at right.

### [system.forge](../SpaceTrader/Assets.xcassets/system.forge.imageset/system_forge.png) · 1536x1024

Caldera Heavy Industries Forge heat recovery assembly for a mining freighter. Big chunky block of exposed copper loop pipes that pass through a tall bank of charcoal industrial heat sink fins, iron supports and burnt ochre cast-iron end plates. Yellow and black hazard edge, pressure valve.

### [system.saddle](../SpaceTrader/Assets.xcassets/system.saddle.imageset/system_saddle.png) · 1536x1024

Caldera Heavy Industries Saddle cargo pods. Paired massive rust-red angular steel industrial skip hoppers, open at their wide tops and empty, with bright mustard yellow lifting trunnions, dented reinforced graphite vertical ribs and black and yellow hazard striping across the front lip.

### [system.rime](../SpaceTrader/Assets.xcassets/system.rime.imageset/system_rime.png) · 1536x1024

Pelagic Orbital Rime cryogenic circulation chiller. An elegant arctic teal and white sealed metal rectangular compressor block, with a very prominent round turquoise radial fan in a dark grille on its visible broad side. Emerald coolant coils, frost on the fins, thick sea-green hoses below.

### [system.hadal](../SpaceTrader/Assets.xcassets/system.hadal.imageset/system_hadal.png) · 1672x941

Pelagic Orbital Hadal long range fuel module. A low aquamarine structural sled with a trio of connected large ceramic white spherical fuel cells with teal equator bands. Little brass valve taps, a turquoise plumbing manifold above and icy blue running lights. Finely machined and clean.

## Installed equipment

Each ship has its own registered conversions in the [fleet source drawings](Studies/Fleet/README.md#exporting-for-the-game). [ShipPainter](../SpaceTrader/Presentation/ShipFinish.swift) assembles the ship at full scale. [Refit](../SpaceTrader/Presentation/ShipRefit.swift) frames a close-up around the same section. See [hardpoints](../.agents/skills/design-space-trader-ship/references/hardpoints.md) for measuring physical roots and checking clearance.

### Earlier aperture sheet

The [archived sheet](Archive/Hulls/ship_installed_equipment.png) illustrated ten recessed faces for the two slots. Built-in ImageGen, 2026-12-15. The [earlier Tern](Archive/Hulls/ship_tern_docked_v2.png) was the material and wear reference.

| Row | Left | Right |
| --- | --- | --- |
| 1 | Dart drive | Longwing range tanks |
| 2 | Stacker braces | Relay drive |
| 3 | Forge heat exchanger | Saddle cargo pods |
| 4 | Rime chiller | Hadal cells |
| 5 | Freight rack | Auxiliary tank |


### Installed face prompt

```text
Use case: style-transfer. Make an original 2D game texture atlas of TEN different flush mechanical recesses built into commercial spacecraft plating. The reference is ONLY to match the restrained, beautifully pixel-painted worn construction and small scale of the metal work in the ship's engine bay. DO NOT DRAW A SHIP. This is a precise texture sheet for a video game artist, two columns by five rows, each mechanical window two times wider than tall. Uniform isolated near-black flat backdrop, no writing anywhere, NO TEXT, NO SYMBOLS, no labels, no dividers, no UI. Each detail is seen exactly square-on, dead level from the SIDE, orthographic FLAT frontal projection, perfect rectangles all identical 2:1 proportions aligned with the canvas. Zero perspective, no tilt, no keystone, no top view. Each object is a recessed part inside a dark metal rectangular aperture with fine steel rails top and bottom, locking lugs and industrial fasteners. Nothing projects outside its edges. Tiny bevel catching a light, shadows within the cavity. No decorative frames, chunky borders or icons. Ten razor-sharp complete even-sized apertures with a little plain BLACK space between them in a rigid 2 by 5 grid. All parts fill their aperture. Muted twilight charcoal, oxidized steel, scratched ivory edges, pinprick amber maintenance lamps, restrained small colored accents as specified. Carefully placed fine pixel clusters as in serious trading sim background detail. Light from upper left.
Precisely THESE FIVE ROWS IN ORDER, each with a LEFT aperture and a RIGHT aperture:
Row 1 left: small ship ion drive, a bank of four tall graphite cooling blades with thin ice-blue slits in between, a single red safety latch on the right. Row 1 right: two long horizontal bone-white pressure bottles tucked in their cradle, strapped with vermilion bands and little copper lines.
Row 2 left: cargo frame with strong yellow diagonal crossed braces over indigo ribbed container walls. Row 2 right: a hybrid reactor with strong navy uprights and TWO dark square grilles with thin glowing blue horizontal slits, pale yellow warning stripe.
Row 3 left: bank of copper U-shaped heat exchanger pipes recessed over iron heatsinks. Row 3 right: two rust-orange ribbed ore loaders with heavy dark vertical industrial braces and two yellow latches.
Row 4 left: cryogenic chiller with a double horizontal run of dimly luminous ice-teal coils behind GRAPHITE VERTICAL radiator slats, sea green couplers at ends. Row 4 right: three pale ivory small pressurized cells held by sea-green clips, inside dark understructure.
Row 5 left: recessed freight rack, warm orange low rectangular cargo cases behind dark bolted parallel retaining rails and little ivory locks. Row 5 right: a recessed propellant pod, two long horizontal metal cylinders with dark teal straps and copper fittings recessed into a charcoal trough.
Make all five rows, NO additional objects, captions, outlines, title or numbers. Clear functional scale, visible dark gutters between all ten. Portrait canvas aspect ratio 4:5.
```
