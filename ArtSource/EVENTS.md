# System Wire artwork

The 16 illustrations were created with OpenAI’s built-in ImageGen on 2026-12-13. The original opaque PNGs are the source and runtime art. The [asset register](asset-manifest.json) records their individual pixel sizes. The game uses one image per story for the main article, its thumbnail and the travel advisory.

## Art direction

Original 16-bit pixel art for a working Solar System. Compose a panoramic scene around a single recognizable silhouette, with deep navy shadows, strong local color and small lights. Keep the important subject near the middle so the scene can crop to a narrow thumbnail. The app adds the lower gradient, captions, date, intensity and live prices. Leave words, numbers, logos and UI out of the art.

## Scene briefs

These are production notes for the artwork. Individual ports, grades and outcomes come from the running game.

| Original | Subject |
| --- | --- |
| [Belt Three](../SpaceTrader/Assets.xcassets/wire.conveyor.imageset/wire_conveyor.png) | A heavy ice conveyor crosses a deep blue mining cut at Ceres. Give the exposed drive assembly and yellow service machinery pride of place. |
| [Dust season](../SpaceTrader/Assets.xcassets/wire.dust.imageset/wire_dust.png) | A towering rust-colored wall rolls toward green-domed Martian farms and a windsock. |
| [Cloud lift](../SpaceTrader/Assets.xcassets/wire.lift.imageset/wire_lift.png) | A loaded orange gondola hangs askew high above gold clouds beside the Venusian greenhouses. |
| [Blue ice](../SpaceTrader/Assets.xcassets/wire.ice.imageset/wire_ice.png) | A cutter and tiny yellow crawler work a brilliant aquamarine seam beneath the stripes of Jupiter. |
| [Lunar ring](../SpaceTrader/Assets.xcassets/wire.yard.imageset/wire_yard.png) | Tugs maneuver a final curved drydock segment over Earth’s cloud cover. |
| [Dock strike](../SpaceTrader/Assets.xcassets/wire.strike.imageset/wire_strike.png) | Idle cranes and an empty loading apron, framed by a gathering of suited dock workers with red flags. |
| [Diversion](../SpaceTrader/Assets.xcassets/wire.convoy.imageset/wire_convoy.png) | A full container freighter approaches a lit landing strip, followed by more supply ships. |
| [Coolant](../SpaceTrader/Assets.xcassets/wire.heat.imageset/wire_heat.png) | White steam billows above a sun-baked industrial site as a silver tanker races in. |
| [Venus in bloom](../SpaceTrader/Assets.xcassets/wire.festival.imageset/wire_festival.png) | Visitors follow a glowing garden promenade through lanterns and hanging flowers. |
| [Settlement charter](../SpaceTrader/Assets.xcassets/wire.migration.imageset/wire_migration.png) | Families and luggage in a warm arrivals hall, with a white passenger liner beyond the observation glass. |
| [Solar flare](../SpaceTrader/Assets.xcassets/wire.storm.imageset/wire_storm.png) | A sweeping prominence over the solar limb towers above an observatory and its tracking dishes. |
| [The Grand Relay](../SpaceTrader/Assets.xcassets/wire.relay.imageset/wire_relay.png) | An ivory mail packet crosses a ceremonial ring above a cheering crowd under a violet sky. |
| [Salvage dividend](../SpaceTrader/Assets.xcassets/wire.scrap.imageset/wire_scrap.png) | Hot cutting arcs, work lights and clouds of scrap around the exposed ribs of a retired freighter. |
| [Turbine printing](../SpaceTrader/Assets.xcassets/wire.printer.imageset/wire_printer.png) | Robot arms build a turbine layer by glowing cyan layer in a working machine shop. |
| [Lattice casting](../SpaceTrader/Assets.xcassets/wire.foundry.imageset/wire_foundry.png) | Hot metal pours into a huge orange drive ring suspended in a dark foundry. |
| [First harvest](../SpaceTrader/Assets.xcassets/wire.orchard.imageset/wire_orchard.png) | A horticulturist examines ripe citrus in a glass orbital greenhouse. |

The [Wire](../SpaceTrader/Presentation/WireView.swift) crops each illustration to fit the article. The [berth lighting and activity](../SpaceTrader/Presentation/PortScenery.swift) and [orbital signals](../SpaceTrader/Scenes/SystemMapScene.swift) are drawn separately from the simulation state.
