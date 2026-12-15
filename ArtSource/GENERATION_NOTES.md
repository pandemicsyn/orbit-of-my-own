# Milestone 1 Placeholder Art Generation Notes

## Scope and status

This pack supplies every semantic asset in `asset-manifest.json` for the first Ceres trading-room slice. The images are coherent prototype placeholders, not production-final art. Stable semantic identifiers should remain unchanged when the art is replaced.

Generation date: 2026-07-22

Generation path: built-in OpenAI image generation, one generation call per distinct asset. No CLI model fallback was used.

## Visual decisions

- Pixel density uses deliberate 16-bit-era clusters with more texture in large scenes and simpler silhouettes at 64 px and 32 px.
- The Cicada dock art uses a right-facing three-quarter side view. Its map icon uses a top-down three-quarter symbolic view.
- The Ceres authority portrait uses stylized realism rather than photorealism.
- The Ceres port is a dim work-shift interior: cool oxidized steel and nautical-instrument blue with sparse sodium/brass lamps.
- The background keeps the central dock bay open. The foreground is restricted to bottom and side machinery so UI and ship art remain legible.
- The port foreground, both ship assets, all body sprites, and all commodity icons use alpha. The port background and portrait are visually opaque.

## Processing and usage

Generated source images are retained in `ArtSource/GeneratedSources`. Transparent assets were generated on a flat green or magenta key, then processed with the image-generation skill's installed `remove_chroma_key.py` helper using border auto-key, soft matte, thresholds 12/220, and despill. Final assets were resized onto their manifest canvas with nearest-neighbor sampling and saved as lossless PNGs in semantic Xcode imagesets.

SwiftUI and SpriteKit consumers should use nearest-neighbor interpolation (`.interpolation(.none)` or the SpriteKit equivalent) when scaling these assets. The two port layers share a 1536 × 864 canvas and can be composited at the same origin. The ship dock image is designed to sit between them.

## Final prompt set

### `port.ceres.mining.background`

```text
Use case: stylized-concept
Asset type: layered 2D pixel-art game environment background for an iOS/macOS management game
Primary request: the empty background layer of a Ceres asteroid mining-port trading dock, a grounded inhabited working station carved into rock
Scene/backdrop: wide interior pressure dock with oxidized steel ribs, exposed utility conduits, distant cargo gantries, small pressure doors, dusty basalt walls and a few restrained sodium/brass work lights; cool nautical-instrument blue dominates; no close foreground objects and no ship or people
Style/medium: polished deliberate 16-bit-era pixel art, coherent pixel clusters, restrained texture, tactile industrial realism, original design
Composition/framing: 16:9 wide establishing view, straight-on slight elevated perspective; central dock bay remains visually calm and open for a ship and trading UI; top and side margins have environmental detail; compatible with a separate foreground rail/machinery layer
Lighting/mood: dim cool working light with selective warm lamps, believable utilitarian atmosphere, mineral dust haze kept subtle
Color palette: charcoal basalt, cool oxidized steel, deep blue-green instrumentation, sparse sodium amber and worn brass
Constraints: no text, no lettering, no signs with glyphs, no logos, no trademarks, no characters, no ship, no foreground railing, no watermark; hard-edged readable pixel art, no painterly blur, no photorealism, no large baked-in UI panels
```

### `port.ceres.mining.foreground`

```text
Use case: stylized-concept
Asset type: transparent foreground layer for a 2D pixel-art Ceres mining-port scene
Primary request: a separate sparse foreground layer compatible with a wide Ceres asteroid dock: low waist-height safety rail segments at the far left and right edges, a worn cargo bollard, a compact hose reel, and one cropped industrial machinery silhouette along the bottom corners; keep the center and most of the lower middle open so a docked ship remains visible
Scene/backdrop: perfectly flat solid #00ff00 chroma-key background for removal; no environment behind the props
Style/medium: deliberate polished 16-bit-era pixel art with coherent hard pixel clusters and tactile industrial detail, same grounded utilitarian visual language as a cool oxidized-steel Ceres dock
Composition/framing: 16:9 wide layer, straight-on slight elevated perspective; props are anchored only to bottom 22 percent and side edges; central 65 percent is transparent/empty after key removal
Lighting/mood: cool blue-gray steel with restrained sodium amber edge lights, viewed under dim working lights
Color palette: oxidized charcoal steel, nautical-instrument blue, worn brass, sodium amber; absolutely no green on props
Constraints: the background must be one perfectly uniform #00ff00 with no gradient, shadow, texture, reflection, floor, haze, or lighting variation; no full background scene, no ship, no people, no text, no glyphs, no logos, no watermark; crisp isolated silhouettes with generous separation from the key color; no cast shadow
```

The two Cicada prompts below document the prototype. The current [ship artwork](Studies/Fleet/README.md#exporting-for-the-game) supplies the docked ship and its miniature on the map.

### `ship.cicada.docked`

```text
Use case: stylized-concept
Asset type: transparent dock/shipyard ship art for a 2D pixel-art management game
Primary request: the Cicada starter ship, an original compact interplanetary utility freighter with modest cargo capacity and visible modularity
Subject: short sturdy hull in three-quarter side view, blunt pressure cabin, compact engine cluster, two small detachable cargo pods, external service hatches, docking hardpoints and a folded sensor mast; practical rather than heroic; no weapons
Scene/backdrop: perfectly flat solid #ff00ff chroma-key background for removal; no floor or environment
Style/medium: polished deliberate 16-bit-era pixel art, crisp hard pixel clusters, readable silhouette, tactile grounded industrial design
Composition/framing: landscape canvas, ship centered and fully visible with generous padding, facing right, broadside/three-quarter view suitable for a 256x160 dock inspection card
Lighting/mood: cool shipyard light with restrained amber work lamps
Color palette: dark oxidized steel, desaturated blue-gray hull plates, muted ivory identification panels without lettering, tiny amber and cyan status lamps; absolutely no magenta
Constraints: one ship only; no text, no letters, no numbers, no logos, no insignia, no characters, no weapons, no exhaust, no cast shadow, no watermark; background must be perfectly uniform #ff00ff with no gradients, texture, reflections, lighting variation, or ground plane; crisp isolated silhouette
```

### `ship.cicada.map-icon`

```text
Use case: stylized-concept
Asset type: transparent 64x64 map sprite for a 2D space-trading game
Primary request: a small symbolic top-down map icon of the Cicada starter utility freighter, matching a compact blunt modular cargo ship
Subject: one ship viewed directly top-down, short sturdy hull, broad pressure cabin, twin compact engine blocks, two symmetric cargo pods, tiny folded sensor mast, no weapons
Scene/backdrop: perfectly flat solid #ff00ff chroma-key background for removal
Style/medium: deliberate low-resolution 16-bit pixel art designed to remain readable at 64x64, chunky 1-3 pixel-scale clusters after reduction, strong silhouette, minimal internal noise
Composition/framing: ship centered, nose points upward-right at roughly 30 degrees, fully visible with generous padding, occupies about 70 percent of canvas
Lighting/mood: simple cool rim light with two tiny amber status pixels
Color palette: dark oxidized steel, desaturated blue-gray, muted ivory cockpit, amber and cyan pinlights; absolutely no magenta
Constraints: one ship only; no text, letters, numbers, logo, insignia, weapons, exhaust, stars, orbit line, cast shadow, or watermark; key background must be perfectly uniform #ff00ff with no gradient, texture, reflection, or variation; crisp isolated silhouette
```

### `character.ceres.trade-authority`

```text
Use case: stylized-concept
Asset type: square pixel-art authority portrait for a 2D space-trading game
Primary request: an original Ceres trade authority dockmaster, a seasoned middle-aged Belt station logistics official who feels competent, tired, and fair
Subject: head-and-shoulders portrait, androgynous person with close-cropped dark hair touched with gray, angular weathered face, practical dark pressure-work jacket with worn brass clips and a restrained blue-gray authority tab without logos; neutral attentive expression looking toward the player
Scene/backdrop: shallow pixel-art office nook inside a mining station, simplified pipes, slate panels, and one warm work lamp; no readable signs
Style/medium: polished deliberate 16-bit-era pixel portrait, stylized realism, strong readable facial planes, coherent pixel clusters, not photorealistic
Composition/framing: square 256x256 portrait framing, consistent eye line in upper-middle, shoulders visible, uncluttered silhouette
Lighting/mood: cool monitor light from one side and muted sodium work light from the other, grounded lived-in atmosphere
Color palette: charcoal, cool blue-gray, oxidized steel, muted brown skin tones, restrained brass and amber
Constraints: original character only; no resemblance to a known actor or existing franchise character; no text, no letters, no logos, no insignia, no watermark; no helmet, no weapon, no military medals, no exaggerated cybernetics
```

### Body surface prompts

All three body prompts specified one centered sprite occupying roughly three quarters of a square canvas, upper-left sunlight, lower-right shadow, crisp low-resolution 16-bit pixel clusters, no text, logo, stars, rings, orbit line, lens flare, cast shadow, or watermark, and a perfectly flat chroma-key background.

- `body.earth.surface`: deep blue oceans, simplified green-brown land, white polar cap, restrained cloud bands, and a pale cyan atmosphere rim on `#ff00ff`.
- `body.mars.surface`: rusty red-orange highlands, darker basalt regions, a subtle canyon, a small pale polar cap, and a thin dusty amber rim on `#00ff00`.
- `body.ceres.surface`: a slightly irregular gray-brown cratered body, broad dark basin, and two bright mineral/salt deposits on `#00ff00`.

### Commodity icon prompt template

```text
Use case: stylized-concept
Asset type: transparent 32x32 commodity icon for a space-trading game
Style/medium: deliberate low-resolution 16-bit pixel-art game UI icon, crisp hard clusters, chunky detail designed for clean reduction to 32x32, grounded tactile industrial design
Composition/framing: one centered object, near-front three-quarter view, strong silhouette, occupies about 72 percent of square canvas with generous padding
Lighting/mood: cool steel edge light with one restrained warm highlight
Constraints: one object only; no text, letters, numbers, logos, border, badge, inventory slot, cast shadow, background scene, or watermark; crisp isolated silhouette; perfectly uniform chroma-key background with no gradient, texture, reflection, floor, haze, or variation
```

- `commodity.water.icon`: rugged blue-gray sealed water canister, droplet-shaped recess, short capped hose, steel and worn brass details, on `#00ff00`.
- `commodity.fuel.icon`: squat armored propellant flask, protected valve, amber fill indicator, dark steel bands, on `#00ff00`.
- `commodity.food.icon`: sealed hydroponic ration crate, two leafy shoots beneath a blue cover, beige grain pouch, on `#ff00ff`.
- `commodity.machinery.icon`: large and small interlocking gears on a blue-gray actuator/motor block with brass bolts, on `#00ff00`.

## Review notes

- Layered Ceres scene: visually checked as background + enlarged docked Cicada + foreground. The open center and foreground occlusion work as intended.
- Small assets: visually checked on a dark checkerboard at 2× or 3× nearest-neighbor scale. All maintain distinct silhouettes and color identities.
- Transparency: all keyed assets have transparent corners and nonzero subject coverage. No key-color fields remain at the canvas corners.
- Dimensions: every final PNG exactly matches its manifest canvas.
- Limitations: generated pixel clusters still contain more micro-detail than hand-authored production sprites. Commodity icons are intentionally prototype-readable and should receive manual cleanup before final balancing/UI lock. Planet animation frames and portrait expression variants are outside this milestone.
