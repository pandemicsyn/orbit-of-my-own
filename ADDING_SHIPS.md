# Adding a ship

An ordinary hull needs one Swift declaration and one transparent sprite. The hull declares how it flies, who sells it and where hardware fits. Each physical ship keeps its own name, registration, equipment, condition, cargo and history. Never use its name or its model as the key for a captain’s property.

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
| `.passengerBerth` | One private berth or a public cabin | Pipit, Petrel, Swift, Tern, Manta |
| `.externalLift` | External machinery sling | Yoke |
| `.oreBins` | Returnable ore bins and mine spares | Massif |

A [freight lane](ADDING_FREIGHT_AND_STORIES.md) can require several capabilities. A ship needs all of them, a hold that fits the load and a feasible transfer. A bulk certification and a cargo bay are separate. A dedicated bay still reserves physical space for its cargo.

[ShipConfiguration](Packages/SpaceTraderKit/Sources/GameCore/ShipConfiguration.swift) derives hold, tank and flight effects from the model, builder system and utility fitting. Use `ship.configured(system:)` and `ship.configured(with:)` for previews. Applying them in either order produces the same ship. On restore, stock, parked, fitted and traded ships all take the current model dimensions. A capacity reduction that leaves too much cargo or fuel rejects the checkpoint and preserves the original file.

### Equip a passenger ship

Set `passengerSeats` on the hull. This also grants `.passengerBerth` for compatible freight charters. A berth without an explicit seat count provides one seat. Use `localServiceOnly: true` for a shuttle whose public bookings stay on local links. Leave at least one general hold unit with the auxiliary tank fitted so the authority can still supply a rescue crate.

Add paired routes in [PassengerRoutes.swift](Packages/SpaceTraderKit/Sources/GameContent/PassengerRoutes.swift). Pick a fare per seat, an early cutoff, a final connection and two reasons to travel in each direction. Allow enough contacts for three parties per destination. The [passenger tests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/PassengerTests.swift) and `EconomyReport --passengers` cover booking, payload, both directions, settlement and two routes to the Manta dealer. Set `.shuttle` or `.jumper` in the design for the new Pelagic engine sounds.

### Offer a starter

Assign each license a hull, starting fuel and standing dispatch in [StartingShips.swift](Packages/SpaceTraderKit/Sources/GameContent/StartingShips.swift). The draft, signature, shipyard trial and opening lead use the same IDs. The ship inherits the original cargo lots, their costs, condition and registration. Check the opening job with a live transfer and the actual wallet in [StartingShipTests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/StartingShipTests.swift). Run the ship survey to check each signed background.

To reassign an existing hull, keep its ID and art, change its builder and review dealer coverage. Specify `retainedSystems` only for formerly supported parts that should keep working until removal. The active builder controls all new installations and locker refits.

## 2. Supply the art

Follow the [ship reference](ArtSource/SHIPS.md). Keep the bow facing right, show a little roof and leave transparent margins. The standard dock supplies landing feet, shadows and lighting.

1. Add `SpaceTrader/Assets.xcassets/ship.sparrow.docked.imageset` with a universal 1x transparent PNG and a Contents.json matching [the Mule](SpaceTrader/Assets.xcassets/ship.mule.docked.imageset/Contents.json).
2. Record the artwork and source in [asset-manifest.json](ArtSource/asset-manifest.json). The app’s [AssetManifest](Packages/SpaceTraderKit/Sources/GameContent/AssetManifest.swift) discovers the ship, dock and map assets from the catalog. No parallel list of ship IDs is needed.
3. The ID `hull.sparrow` automatically resolves to `ship.sparrow.docked`. Supply `asset` for a different name. Add a [ShipDesign](Packages/SpaceTraderKit/Sources/GameCore/ShipDesign.swift) with the [measured hardpoints](.agents/skills/design-space-trader-ship/references/hardpoints.md) for every compatible part. All sprite positions include transparent margins. Measure from the upper left and divide x by image width and y by image height.

```swift
design: .init(
    plating: .cobalt,
    systemMount: .init("Aft container frame", 0.356, 0.652, 0.151, 0.175, drop: 0.018),
    driveMount: .init("Lower drive casing", 0.147, 0.571, 0.092, 0.102, drop: 0.012),
    utilityMount: .init("Forward container frame", 0.605, 0.678, 0.148, 0.171, drop: 0.017),
    pads: ShipDesign.stance(0.71, 0.80, 0.83, 0.80),
    berth: .init(774, 673, hatch: (0.43, 0.245), socket: (0.75, 0.58))
)
```

These example measurements fit the Mule. Adjust them for the new silhouette.

| Field | What to check |
| --- | --- |
| `plating` | The [material filter](SpaceTrader/Presentation/ShipFinish.swift) targets cool metal with `.alloy`, blue panels with `.cobalt`, pale and red ceramic with `.ceramic`, white and teal with `.enamel`, or rust and ochre with `.industrial`. Check lights and shadows on both dark and bright paint. |
| `systemMount`, `driveMount`, `utilityMount` | Give each a name, center x, center y, width, height and optional drop and lean. The drive and non-drive systems are alternatives. Either must fit alongside the utility. Keep the hardware entirely on one structural face, clear of glass, running gear, the hatch and the fuel socket. |
| `pads` | Use `ShipDesign.stance` for a conventional four-point cargo deck. Otherwise supply an array of normalized `(x, y, width)` mounts for the actual contact points, as on the two-foot Petrel. |
| `berth` | Width and bottom in dock scene coordinates. The crane follows the normalized hatch point and the pump follows the normalized socket. |
| `rig`, `landed`, `mapIcon` | The standard rig handles most hulls. `.packetHatch` animates the Cicada roof, `.oreBins` fills the Massif bins, and `.liftFrame` shows loads in the Yoke’s open bay. A separate landed view or map sprite is optional. |
| `cabin` | Defaults to the maker’s sound. `.twoSeat`, `.touring` and `.openFrame` are the Pipit, Petrel and Yoke. `.lightFreight` preserves the original Cicada mix. |

## 3. Fly it

```sh
swift test -c release --package-path Packages/SpaceTraderKit \
  --filter 'GameContentTests|ShipOwnershipTests|HullTests|HullNetworkTests'
```

The [ownership suite](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ShipOwnershipTests.swift) injects a new hull into a copy of the catalog. It buys one used, changes name and paint, services and refits it, fills the new capacity and flies the quoted route. It checks the actual fuel, arrival, registration and log after a save and reload. A second variant exercises a restricted mount.

- In the [Mac preview](BUILDING.md#optional-dock-tour-for-mac), open **Window → Dock Tour** with ⌘9. Select **Workshop → Compare hulls** to see the stock sprite alongside each compatible system with a utility fitted. Switch on **Mount guides**. Amber outlines the builder bay and blue outlines the utility. The outlines follow the same four corners as the equipment. In **Hangar → Refit** tap the named bay to check its position.
- Click any sample to load it into the temporary berth. Check the crane and pump during a cargo lift and refuel. Use **Workshop** to change paint, either part and condition independently. The preview runs in memory.
- At a listed dealer, compare **New** and **Used**, then fly a profitable load from each home port. Check the hold, fuel and arrival time against **Hangar → Refit → Route check** using the same departure, full tank and full load.
- Before shipping, run the [native tests and extended economy and orbit sweeps](BUILDING.md). These cover real asset loading, paint, docking geometry, all catalog hulls and recovery.

## Adding equipment

An additional part for an existing builder needs a stable case and one specification in [ShipSystems.swift](Packages/SpaceTraderKit/Sources/GameCore/ShipSystems.swift), plus its `system.<case>` inventory icon, [installed face and art record](ArtSource/SHIP_SYSTEMS.md#installed-equipment). Map the face in [ShipPainter](SpaceTrader/Presentation/ShipFinish.swift). The specification supplies price, general hold or tank changes, percentage fuel saving, flight time adjustment, wear protection and optional drive placement. The same definition supplies both the workshop and the planner. Explicitly restricted hulls opt in separately.

A new manufacturer also needs a `Shipbuilder` case, its mark and colors, and a default cabin sound. The compiler locates the exhaustive switches. Existing models from an existing builder require none of these changes.
