# Pelagic Orbital Tern

An interactive study of one Starline Shuttle, four bespoke fittings and the inhabited volume that stays put when a ship changes jobs. The [fleet exporter](../Fleet/README.md#exporting-for-the-game) registers these drawings for the playable Tern and its four conversions.

Open [index.html](index.html) in a browser with this folder intact. It runs locally without a web server. To make a single file for another device, run `node ArtSource/Studies/Tern/bundle.mjs` from the repository root. The result is `build/verification/Tern/Tern.html`. There are no dependencies beyond Node for that optional packaging step.

- **Exterior** opens on a Tern with a freight rack and Rime. Tap any of the three thumbnails to follow the change from an empty hull through a single fitting to both. Choosing another part updates the sequence.
- **Cutaway** keeps the current hardware. Select a compartment to look inside. Full deck restores the side view.
- **All 9** shows every combination at a common scale. Pick one to return to its exterior. The refit price opens a breakdown.

![Tern crew deck and nine exterior configurations](Tern-sheet.png)

## Space for five

The study assumes 19 m overall and a 1.75 m figure for scale. These are art direction estimates. The four seats and local-service role come from the game. The occupied deck stretches from a machinery bulkhead just ahead of the drive roots to a recessed forward cockpit. The short crew transfer can still involve days aboard.

The aft bay holds two pairs of curtained guest bunks. A folding berth on the far wall gives the captain somewhere to sleep. A longitudinal aisle passes behind the wet room and entry lock to the mess, whose facing benches double as passenger seats. The section omits the far wall and aisle. Reserve service space below the deck for air, water, waste and the original baggage hold. The four guests keep all four seats on every build.

## What changes

| Location | Part | Visible construction | Effect |
| --- | --- | --- | --- |
| Aft pad | Rime | Raked radiator bank, manifold and twin returns | 16% lower fuel rate and one less wear, minimum one |
| Aft pad | Hadal | Twin insulated cells banded to the engine frame | +32 fuel |
| Keel | Freight rack | Paired removable cassettes in a common sling | +8 hold, −12 fuel |
| Keel | Auxiliary tank | Strapped conformal tank with a protected feed | +18 fuel, −4 hold |

The [catalog](../../../Packages/SpaceTraderKit/Sources/GameContent/ShippingNetwork.swift), [systems](../../../Packages/SpaceTraderKit/Sources/GameCore/ShipSystems.swift), [utility fittings](../../../Packages/SpaceTraderKit/Sources/GameCore/PortServices.swift) and [rigging](../../../Packages/SpaceTraderKit/Sources/GameCore/Shipyard.swift) supply the study’s baseline. The sheet snapshots these values for offline use. The quote assumes new hardware at full list price on an unprepared Tern, excluding the hull and any discounts. The displayed fuel rate is relative to the same ship without Rime. More fuel leaves the shuttle's local passenger license unchanged.

## How the layers work

[The six source drawings and prompts](PROMPTS.md) include the complete hull as a registration reference. [The renderer](tern.js) fixes the stock ship on a 2,140 × 820 stage and selects just the aft deck, occupied section and keel regions from their respective drawings. The measurement frame comes from the bow, both locks, the hatch sill and the aft window band. The layer order allows the cutaway to reveal the inner pressure wall underneath the equipment. A new mount needs artwork made for its ship.

To take this design into the game, check retracted and landed versions separately. The existing central landing pad occupies the proposed freight bay. Provide outboard gear that clears both loads, relocate the crane path around the roof kit, test the fuel coupling and preserve space below the rail in the dock framing. Paint the kit with the hull, then check the small map and hangar views. See the [structural refit guide](../../../.agents/skills/design-space-trader-ship/references/hardpoints.md#structural-refits).
