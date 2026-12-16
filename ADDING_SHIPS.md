# Adding a ship

For a new production series on an existing frame, start with a [ship launch pack](ORBIT_SHIPYARDS.md#propose-a-series-through-mcp). A small drive or tank revision can reuse the approved frame, dealer network, refits and sound. For an [original hull inside a Wire pack](ORBIT_SHIPYARDS.md#propose-an-original-ship), use a certified class, choose an existing builder or file a charter, and [export a portable design](ArtSource/Studies/Fleet/README.md#export-one-wire-design). A JSON filing works without rebuilding the game. Use the Swift workflow below to extend the factory catalog, add a new form of work or create a new kind of moving dock equipment.

A factory hull combines one Swift declaration with a registered set of drawings. The hull declares how it flies, who sells it and where hardware fits. Each physical ship keeps its own name, registration, equipment, condition, cargo and history. Never use its name or its model as the key for a captain’s property.

For a new design or a redraw, start with the [ship design skill](.agents/skills/design-space-trader-ship/SKILL.md). Choose a [builder and class](.agents/skills/design-space-trader-ship/references/design-language.md) and reserve solid panels for the two upgrades before generating the sprite.

## 1. Register the model

Add an entry to `ShippingNetwork.models` in [ShippingNetwork.swift](Packages/SpaceTraderKit/Sources/GameContent/ShippingNetwork.swift). Here is a test shuttle for Ceres. Complete the declaration with the measured `design` in step 2 before running the catalog tests.

```swift
ShipHullDefinition(
    id: .init(rawValue: "hull.sparrow"), displayName: "Sparrow", builder: .meridian,
    tier: .small, role: "Belt shuttle", description: "Eight machinery crates in a compact hull.",
    hold: 32, tank: 102, price: 21_000, dealers: [ceres],
    dryMass: 98, driveRating: 115
)
```

- Pick a stable, unique `hull.*` ID. Keep it when changing the display name. Use the existing station and commodity IDs in this file.
- Choose a [price tier and occupation](SHIP_PROGRESSION.md) separately. The tier sets the cost of preparing each mount and the value of serviceable parts. The hull sets the list price. Set `tier` explicitly for anything above `.starter`.
- Give the new role a viable way home. Check `catalog.canHaul(_:on:)` against stock, one mount and two mounts, including return freight in the general portion of a reserved hold. Measure cash after loading, fuel and service as well as estimated net per day.
- The hold includes the reserved bay. For a 60-unit tanker with 36 dedicated units, use `hold: 60` and `bay: .init(cells, capacity: 36)`. Other freight can fill 24 units. A frame or rack adds general space.
- Set `burns` if the ship cannot fly all three profiles. Keep Economy available for recovery work. Tune `dryMass`, `driveRating`, `coastBias` and `expressCost` against the [network tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/HullNetworkTests.swift). A negative `coastBias` gives a packet a shorter flight, zero sets the Cicada baseline and positive values slow a freighter as it fills. The mass and rating set fuel use. Test full holds across several departure dates, including the Ceres–Callisto crossing, and check a drive refit still improves the stock hull. Let the orbital solver calculate the intercept.
- The default builder mount accepts all systems for this manufacturer. Meridian ships inherit Stacker and Relay. Set `systems: [.relay]` to restrict the mount, or `systems: []` to omit it. Utility fittings are independent. Dealers sell parts that fit at least one model they stock.
- Use [stockShip(id:serial:livery:)](Packages/SpaceTraderKit/Sources/GameCore/Shipyard.swift) for a demonstrator or a fresh hull. A purchase generates its own ID. Preview changes on a copy. Confirm through the normal game commands so the wallet, lockers, orders and save agree.

New and used listings, route trials, paint selection, wear, ledger, parking, trade-ins, buybacks, cabin sound and Dock Tour all read the catalog. A special contract needs its own lane only if the existing board lacks suitable work.

### Qualify a new specialist

Declare the capabilities on the hull. For example, add `capabilities: [.secureMail]` after `dealers` or `bay` for a competing courier. Existing mail contracts accept it automatically. The dealer and workshop show the same certification.

| Capability | Equipment | Current example |
| --- | --- | --- |
| `.secureMail` | Sealed mail vault | Swift |
| `.refrigeration` | Refrigerated hold | Skiff |
| `.bulkCells` | Bulk cell handling | Sounding |
| `.cryogenic` | Insulated holds shared by liquid gases | Narwhal, Leviathan |
| `.passengerBerth` | One private berth or a public cabin | Pipit, Petrel, Swift, Tern, Manta |
| `.externalLift` | External machinery sling | Yoke |
| `.oreBins` | Returnable ore bins and mine spares | Massif |

A [freight lane](ADDING_FREIGHT_AND_STORIES.md) can require several capabilities. A ship needs all of them, a hold that fits the load and a feasible transfer. A bulk certification and a cargo bay are separate. A dedicated bay still reserves physical space for its cargo.

For liquid gases use an insulated bay (Narwhal has `bay: .init(.methane, capacity: 84)`) and include `.cryogenic`. [CargoLedger](Packages/SpaceTraderKit/Sources/GameCore/CargoLedger.swift) uses the reference product's storage class, so future [cryogenic products](ADDING_ECONOMY.md) can share the bay without listing each ship. A hold of 112 leaves 28 units for ordinary cargo. A rack adds dry volume. Test a mixed load, an excess unit and a reload. Equipment validation checks that the certification and the bay agree.

[ShipConfiguration](Packages/SpaceTraderKit/Sources/GameCore/ShipConfiguration.swift) derives hold, tank and flight effects from the model, builder system and utility fitting. Use `ship.configured(system:)` and `ship.configured(with:)` for previews. Applying them in either order produces the same ship. On restore, stock, parked, fitted and traded ships all take the current model dimensions. A capacity reduction that leaves too much cargo or fuel rejects the checkpoint and preserves the original file.

### Equip a passenger ship

Set `passengerSeats` on the hull. This also grants `.passengerBerth` for compatible freight charters. A berth without an explicit seat count provides one seat. Use `localServiceOnly: true` for a shuttle whose public bookings stay on local links. Leave at least one general hold unit with the auxiliary tank fitted so the authority can still supply a rescue crate.

Add paired routes in [PassengerRoutes.swift](Packages/SpaceTraderKit/Sources/GameContent/PassengerRoutes.swift). Pick a fare per seat, an early cutoff, a final connection and two reasons to travel in each direction. Allow enough contacts for three parties per destination. The [passenger tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/PassengerTests.swift) and `EconomyReport --passengers` cover booking, payload, both directions, settlement and two routes to the Manta dealer. Set `.shuttle` or `.jumper` in the design for the new Pelagic engine sounds.

### Offer a starter

Assign each license a hull, starting fuel and standing dispatch in [StartingShips.swift](Packages/SpaceTraderKit/Sources/GameContent/StartingShips.swift). The draft, signature, shipyard trial and opening lead use the same IDs. The ship inherits the original cargo lots, their costs, condition and registration. Check the opening job with a live transfer and the actual wallet in [StartingShipTests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/StartingShipTests.swift). Run the ship survey to check each signed background.

To reassign an existing hull, keep its ID and art, change its builder and review dealer coverage. Specify `retainedSystems` only for formerly supported parts that should keep working until removal. The active builder controls all new installations and locker refits.

## 2. Supply the art

Use the [fleet sources](ArtSource/Studies/Fleet/README.md#exporting-for-the-game) and [design guide](.agents/skills/design-space-trader-ship/references/design-language.md). Show a little roof with the bow facing right. Leave space for the largest fittings. The dock supplies the stands, shadows and work lighting.

1. Add the stock, conversion and cutaway drawings, room notes and measurements to the fleet study. Verify each builder part with both utilities. Include all of the intended supports, feeds and mounting hardware in the drawing. Keep loose inventory icons separate.
2. Register [attachment points](.agents/skills/design-space-trader-ship/references/hardpoints.md), support heads, hatch and fuel socket. Run `node ArtSource/Studies/Fleet/game.mjs` from the checkout with Playwright and Chromium available. This writes the two universal 1x image sets per hull, [the asset record](ArtSource/asset-manifest.json) and [the Swift index](Packages/SpaceTraderKit/Sources/GameContent/FleetArt.swift). Commit the results so game builds need only Xcode.
3. Set the model’s design. For example, the Mule uses `design: .init(plan: .mule, plating: .cobalt)`. A new `hull.sparrow` uses `.sparrow`, `ship.sparrow.docked` and `ship.sparrow.refits`. [AssetManifest](Packages/SpaceTraderKit/Sources/GameContent/AssetManifest.swift) discovers the images from the model. The economy and equipment specifications stay in Swift.

| Field | What to check |
| --- | --- |
| `plating` | The [material filter](SpaceTrader/Presentation/ShipFinish.swift) targets cool metal with `.alloy`, blue panels with `.cobalt`, pale and red ceramic with `.ceramic`, white and teal with `.enamel`, or rust and ochre with `.industrial`. Check lights and shadows on both dark and bright paint. |
| `plan.systems`, `plan.utilities` | Each fitted part has a named hardpoint, a note, one or more solid roots and a registered section of the ship’s atlas. Check both slots together and keep the airlock, glass, moving cargo and service connections clear. |
| `plan.deck`, `plan.rooms` | Mark room centers and detail widths in drawing pixels. Check the pressure section in factory paint, a custom color and a complete build. Verify the stock length against the visible span in **To scale**. |
| `plan.pads` | Each head engages the hull at a fixed point. The dock extends a ram to the floor. Verify both the stock hull and the deepest rack. |
| `berth` | Width and bottom in dock scene coordinates. The crane follows the normalized hatch point and the pump follows the normalized socket. |
| `rig`, `landed`, `mapIcon` | The standard rig handles most hulls. `.packetHatch` animates the Cicada roof, `.oreBins` fills the Massif bins, and `.liftFrame` shows loads in the Yoke’s open bay. A separate landed view or map sprite is optional. |
| `cabin` | Defaults to the maker’s sound. Choose an [existing cabin profile](ArtSource/Audio/CONTENT.md#how-the-game-sounds-today) for a different mix. `.twoSeat`, `.touring` and `.openFrame` are the Pipit, Petrel and Yoke. `.lightFreight` preserves the original Cicada mix. |

## 3. Fly it

```sh
swift test -c release --package-path Packages/SpaceTraderKit \
  --filter 'GameContentTests|ShipOwnershipTests|HullTests|HullNetworkTests'
```

The [ownership suite](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ShipOwnershipTests.swift) injects a new hull into a copy of the catalog. It buys one used, changes name and paint, services and refits it, fills the new capacity and flies the quoted route. It checks the actual fuel, arrival, registration and log after a save and reload. A second variant exercises a restricted mount.

- In the [Mac preview](BUILDING.md#optional-dock-tour-for-mac), open **Window → Dock Tour** with ⌘9. Select **Workshop → Compare hulls** to see the stock sprite alongside each compatible system with a utility fitted. Switch on **Mount guides**. Amber marks the system roots and blue marks the utility roots. In **Hangar → Refit** tap the named bay to check its position.
- Click any sample to load it into the temporary berth. Check the crane and pump during a cargo lift and refuel. Use **Workshop** to change paint, either part and condition independently. The preview runs in memory.
- At a listed dealer, compare **New** and **Used**, then fly a profitable load from each home port. Check the hold, fuel and arrival time against **Hangar → Refit → Route check** using the same departure, full tank and full load.
- Before shipping, run the [native tests and extended economy and orbit sweeps](BUILDING.md). These cover real asset loading, paint, docking geometry, all catalog hulls and recovery.

## Adding equipment

An additional part for an existing builder needs a stable case and one specification in [ShipSystems.swift](Packages/SpaceTraderKit/Sources/GameCore/ShipSystems.swift), plus its `system.<case>` inventory icon and an [installation on each compatible hull](ArtSource/SHIP_SYSTEMS.md#installed-equipment). Add the corresponding key to the source catalog, registration masks and attachment measurements. Re-export the fleet. The specification supplies price, general hold or tank changes, percentage fuel saving, flight time adjustment and wear protection. The same definition supplies both the workshop and the planner. Explicitly restricted hulls opt in separately.

A new manufacturer also needs a `Shipbuilder` case, its mark and colors, and a default cabin sound. The compiler locates the exhaustive switches. Existing models from an existing builder require none of these changes.
