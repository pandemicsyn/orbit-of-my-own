# Flight deck

**Playable in beta 17.** Choose **Deck** or **Chart** in the upper left on a crossing. The selected view belongs to this window. The two views share a destination, passenger and cargo breakdown, arrival time, remaining real time at the current speed, solar distance, speed, fuel reserve and the controls for the clock, ship plans and System Wire. The board gives a deadline for delivery and can pay an earlier bonus. The bonus margin on the payment line describes the quoted tier. The delivery margin below it is the time before the contract expires.

## Take a flight

1. Start **Under My Own Name** and open **Relief engineer** at Ceres. Jo Ibarra needs six drums of coolant on Mars. Notice the extra water already aboard and the amount left for trade.
2. At release the berth tower slips past the cabin, the latch changes from amber to green and Ceres recedes. Check the signed payment. Switch to **Chart** for the course or open the stacked layers for the ship's cutaway.
3. In ion cruise, use the radio to read news for Arcadia. Check the bonus, bare deadline and arrival reserve. Selling the spare cargo depends on the actual bid at landing.
4. On approach the destination and control tower come into view. The ordinary landing sequence hands over to port control. An unattended crossing goes straight to the next decision or the next approved leg, including after a restart.

The [standing order clock](ECONOMY_PLAN.md#standing-orders) can run much slower than ordinary transit. Time compression still scales that clock. The map and deck never issue a piloting command, start a second engine sound or postpone a docking. A Starliner ticket keeps its gate and connection view. Claim work keeps the Belt handoff, loading and return sequence.

## Bridge assignments

| Bridge | Tier | Instruments |
| --- | --- | --- |
| Flight cabin | Starter, small | Close controls, charter lead, passenger seats, hold and reserve |
| Operations deck | Medium | Wider stations around a recessed chart table, group seats and checked baggage or specialized freight |
| Command bridge | Large, epic | High view over the foredeck, restricted cargo bins and general stowage counted separately |

Each variant follows its reference class. The dealer can change a ship's brand independently. The camera remains at eye level inside the ship. The view is a scenic representation of the crossing. Planet sizes and nearby objects are scaled for legibility. The chart provides orbital geometry.

## What drives the view

[FlightDisplay](SpaceTrader/Presentation/FlightDisplay.swift) reads the signed journey and the ship that flew it. Its sampled phase is departure up to 5%, cruise up to 93%, then approach and rendezvous at intercept. The same trajectory supplies the chart and telemetry. The live readouts stay in SwiftUI.

[BridgeScene](SpaceTrader/Scenes/BridgeScene.swift) draws the sky, endpoint disks, port tower, transparent cockpit and local illumination at different depths. See [source art and prompts](ArtSource/BRIDGES.md). The scene reads an immutable time mapping from the game. It can jump to any phase. The seed for sky orientation is derived from the ports and departure date. A separate, unaccelerated presentation clock varies the instrument lights. Reduce Motion holds a still cruise view and keeps the time and manifest live.

[TransitView](SpaceTrader/Presentation/TransitView.swift) mounts only the chosen scene. Missing bridge artwork falls back to the chart. The shared SpriteKit display suspends a covered Mac window, a paused game or an obscured deck. The moving view targets 15 frames per second in cruise and 30 in port. The chart retains its existing rate.

## Checks

[FlightDeckTests](SpaceTraderTests/FlightDeckTests.swift) covers the charter, a scheduled eight-seat Manta, a Massif loaded with 216 units of ore, restored settlement, resizing, occlusion and Reduce Motion. All three show the same payment that lands in the ledger. A local 768 × 556 Mac debug run sampled 60 changing cruise frames with a synchronous texture readback. Deck averaged 33.3 ms and chart 35.1 ms per sample. With Reduce Motion the deck layout drew once through the same 60 updates. Readback includes copying the scene into a CPU image. This test cannot predict live frame rate or energy usage. Physical iPad power and thermal behavior still need hardware testing.
