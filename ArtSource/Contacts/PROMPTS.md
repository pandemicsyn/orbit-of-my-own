# People on the line

These three 2 × 2 portrait sheets were made with the built-in OpenAI image generator for the Mac game on December 25, 2026. The license portraits, passenger list and controller Imani Vale keep their original artwork. The top-left image comes first, then top-right, bottom-left and bottom-right.

| Sheet | Top left | Top right | Bottom left | Bottom right |
| --- | --- | --- | --- | --- |
| [Dispatches](dispatches.png) | Dad | Kit | Rue Park | Ren Dlamini |
| [Watch](watch.png) | Tamsin | Del Ibarra | Ada Suri | Luz Vega |
| [Yards](yards.png) | Nia Sato · Kite | Bram Okeke · Meridian | Darya Volkov · Caldera | Sol Almeida · Pelagic |

## Catalog export

Run `swift ArtSource/Contacts/export.swift` from the repository root on macOS. The [exporter](export.swift) cuts each 1254 × 1254 sheet at its midlines, trims 3 pixels from every cell edge to drop the blended seam and writes twelve 256 × 256 sRGB portraits in sheet order: `character.contact.` followed by `dad`, `kit`, `rue`, `ren`, `tamsin`, `del`, `ada`, `luz`, `kite`, `meridian`, `caldera` and `pelagic`. The same list appears in [AssetManifest](../../Packages/SpaceTraderKit/Sources/GameContent/AssetManifest.swift) and [the asset record](../asset-manifest.json). After a rerun, check that `git status` lists only these twelve image sets and run `swift test --filter contactPortraits` in `Packages/SpaceTraderKit`.

## Prompts

The exact prompt for each sheet was the following common direction followed by the sheet description.

```text
Use case: stylized-concept. Make a single square 2×2 conversation-portrait sprite sheet for the original Apple silicon game An Orbit of My Own, a grounded interplanetary trading sim. Full bleed, exactly four equal perfectly square tiles, seam at precisely 50 percent in both directions. No gaps, no gutters, no divider strokes or borders. No text or numbers, no glyphs, watermarks, logos, title or UI. One different adult in every tile. No other people. Never overlap tiles.
Art direction for all tiles: handcrafted high-end 1990s PC adventure game pixel-art portraits in a working near-future Solar System. Render each tile as if drawn by an exceptional pixel artist at a native 160 x 160 pixels with crisp, clearly visible square pixel clusters enlarged without interpolation. Economical hard-edged clusters and stair steps, selective coloured outlines, sparse dithering between colours, graphic contrast, nuanced skin planes, tactile convincing layers of lived-in flight fabric, metal and fittings. No smooth airbrush, no vector, no blur, no photoreal, no 3D toy, no exaggerated features, no cartoon, no anime. Sophisticated, believable adult proportions. Tight candid cinematic head and top of shoulders, close cropped. Each head fills 68-80% of a tile's height, keep eyes, chin and mouth clearly inside tile. Make bright facial accents and dramatic shadow shapes read as a 52-pixel radio call. Deliberately different camera angles, gaze, clothing, hairstyles, silhouette, lighting, environments and emotional range. Visible story-specific technology or a space view in every tile. No generic template poses. Every setting should feel like a location aboard a ship or working orbital port.
```

### Dispatches

```text
Sheet A, four portraits.
TOP LEFT. A weathered independent freighter pilot known as Dad, early 60s, warm copper complexion, olive undertones, receding steel-grey curls and short salt-and-pepper stubble, deep smile lines, corded wine-red pullover and old dark harness with tiny brass intercom socket. He leans slightly toward camera mid-call and one corner of his mouth lifts, eyes crinkled with quiet mischief, tired but wise. Overhead amber task lamp in a compact ship's galley, magnetic steel mug and a narrow window with asteroids behind him. Warm interior, deep petrol shadows.
TOP RIGHT. Kit, 25, his grown daughter, copper skin, curly dark hair scraped up in a messy topknot with flyaways, practical chipped turquoise safety goggles pushed up, smear on jaw. Women can be mechanics without makeup. Caught from a low angle, looking up hard to the right in focused puzzlement at a hydraulic clamp. Industrial mustard work coveralls open over a burgundy underlayer, meticulously worn, silver pressure couplings. Bay full of mint light and dark conduit, golden sparks out of focus rendered as pixel flecks to one side.
BOTTOM LEFT. Rue Park, Korean woman in her 40s with a blunt razored jaw-length black bob, small silver ear implant. Rival freighter dispatcher. Seen high over her charcoal padded jacket shoulder turning chin back toward viewer's left with an assessing, cool, arched eyebrow, closed mouth. Beautiful plum and rose sunlight from a panoramic orbital loading lock with a row of little couplers and ships, cobalt cool reflected light below.
BOTTOM RIGHT. Ren Dlamini, Black South African man aged 36, deep brown skin, tightly clipped hair with short sculpted twists at crown, shaved chin, strong nose, thick knit burnt sienna collar and thick blue-and-orange work vest with steel lock fittings. Belt union organizer, caught in a near profile facing left, standing firm, lips parted mid-argument into a small clipped communicator at his collar. Icy side light defines the edge of his cheek. Behind him Ceres has a cavernous blue ice dock and a hanging amber cargo crane.
```

### Watch

```text
Sheet B, four different portraits.
TOP LEFT. Tamsin, Terran Navy watchkeeper, woman about 36, pale freckled face with eyes the colour of sea glass, short wavy auburn hair with shaved sides and a short curved headset wire. Navy blue knitted undercollar and soft angular working uniform. Bone tired on a four-in-the-morning watch, chin resting against the heel of one hand, a wry fond half-smile and one eyebrow raised, glancing directly at the viewer. Dark bridge with green oscilloscopes and distant Earth crescent through a port. Warm golden instrument light at one side.
TOP RIGHT. Del Ibarra, a 66-year-old retired Latino shipboard surgeon with tawny skin, clean shaven, high silver hair combed straight back, round titanium rim glasses, simple chalk and sage coloured high-necked quarantine suit with an open neck seal. Seen from the side looking down and to the right with quiet satisfaction as he reads a handheld scan with cyan light reflecting on his chin. In a Venus sky clinic with visible orange clouds, a buoyant cloud station and tiny folding medical arm.
BOTTOM LEFT. Commander Ada Suri, South Asian woman in her early fifties, long narrow face, elegant warm brown skin, salt and pepper hair tied tightly back into a low bun, crisp midnight naval tunic buttoned up to the jaw with thin brass piping on the high collar. No headwear. Low frontal camera, rigid posture, appraising eyes aimed a little to the right, stern, dignified. Red emergency light in a metal pressure corridor, sharp strip of daylight from the left. No grin.
BOTTOM RIGHT. Luz Vega, female Belt pilot about 31, wiry, dark olive skin, wide cheekbones, cropped platinum curls, frost crystals on one brow. Loose cream-grey flight suit with violet and safety orange fittings. Face seen from near profile thrown back slightly looking up to her left, laughing out loud in genuine relief, copper light on her cheek. A huge open ice-hauler helmet collar, ice rubble and a distant sun flare beyond ice-starred glass.
```

### Yards

```text
Sheet C, four shipbuilders, each working in a wildly different yard.
TOP LEFT. Nia Sato, a 33-year-old Japanese woman, senior fast-packet traffic controller, sleek midnight asymmetrical sidecut with a loose lock brushed across her forehead; cobalt and pearly white high tech fitted flight jacket and sculptural ultralight on-ear headset with a bright orange accent. Incoming comms. Glancing sharply down left, intent, lips pursed, full three-quarter view from slightly above. Her gaze electric. Blue-white daylight halo, stars and a small slim spaceplane departing on approach lights outside a panoramic orbital tower.
TOP RIGHT. Bram Okeke, weathered Black West African ship broker aged 56, dark skin, bald with close-cropped silver beard, heavy laugh lines and square cheekbones. Seated in a leather chair. Rust-coloured traditional collarless tailored jacket with a debossed gold circuit motif on the lapel over a petrol shirt. Openly amused eyes, warm smile, direct gaze, face slightly tilted. Warm workshop lamps reveal orderly shelves of retired ship parts and bronze grey mechanical components in an orbital parts showroom.
BOTTOM LEFT. Darya Volkov, tall, solidly built Eastern European woman about 47 with pale face, visible lines, muscular neck and streak of steel in dark blonde braid over her shoulder. A battered raised amber welding visor above her forehead, battered charcoal padded heavy-lift pressure rig with construction-yellow shoulder tabs. She squints as she turns to her right in near profile, wary and unsmiling, speaking to her crew. Seen from slightly below in the hellish glow of a spaceborne heavy foundry, spark trails and pistons.
BOTTOM RIGHT. Sol Almeida, a Brazilian man of mixed heritage with light brown skin and angular features, early 40s, thick black wavy hair swept back into a short bun, clean cheeks with a fine dark moustache. Thin shaved notch in eyebrow. Cold teal and muted seafoam cryogenic engineering suit, thick quilted neck seal and slim fibre-optic temple sensor. Shoulders turned toward us, eyes looking out left over the distant curve of Neptune, contemplative expression. Beautiful indigo ring light and bands of blue ocean light from the cryo plant, wisps from a chiller pipe, scientific industrial calm.
```
