# Flight deck

**Planned.** A quiet place to spend the crossing, with a clear answer to three questions. Where am I going? Will I make the delivery? What can I do when I get there?

## The first crossing

Start with the **Pipit**, flying the Relief engineer charter from Ceres to Mars. Use the existing captain, customer, mission and settlement. A small packet makes a good first test because the pilot, the passenger and a few crates already account for much of the ship.

1. **Release.** The last berth lights pass the side window. An amber cargo latch goes green as the ship clears the apron. The destination, signed delivery margin and time at the selected speed are already readable. No wait or required input.
2. **Cruise.** The foreground stays still. A distant sun rims the instrument coaming. The passenger station shows Jo Ibarra’s seat occupied and the hold display distinguishes the job from spare water. A nearby console calls up the current System Wire, including any change affecting Mars. Let quiet stretches stay quiet.
3. **Approach.** Arcadia’s beacon resolves out of the dark. Shift the exterior light and change the range display. Surface the committed payment, the next decision and any relevant cargo notice. Leave the actual warehouse bid until docking.
4. **Arrival.** Hand off to the [working berth and arrival ledger](CORE_LOOP_SPEC.md#arrival-and-accounts). The existing controller greets the captain. One settlement, one docking sound sequence. A jump straight to arrival skips all missed scenery.

An always-visible **Deck / Chart** control swaps only the view outside the instruments. Keep the system map one tap away. Remember the choice in the window. A hull without approved deck artwork opens the chart. Keep the captain’s controls working even when an illustration is unavailable.

## At a glance

| Area | Always available | On request |
| --- | --- | --- |
| Top strip | Pause, speed, Save now, Accounts, sound and Orders | Existing reports and settings |
| Window | Destination and current phase, with room to watch the flight | Full system map with the live route and events |
| Navigation | ETA, remaining game time, time in real life at this speed, deadline margin when applicable | Distance from the Sun, speed, signed burn and cutoff details |
| Manifest | Job or passenger name, cabins occupied, freight committed and spare cargo | Fare breakdown, wear estimate and the ship’s fitted cutaway |
| Radio | One relevant message or a quiet receiver | Captain’s log and Wire, with a return to the same view |

On Mac and wide iPad, reserve about two thirds of the content width for the windscreen and place the instruments beside it. In portrait, keep the window above a scrollable manifest, with the time controls and deadline visible. Narrow windows, Split View and larger text can collapse secondary instruments into a single list. Tab order follows the visible controls. Provide a text description of the flight and announce meaningful state changes only.

No new piloting meter, fuel input or mandatory prompt. An approved three-leg run should still finish unattended. The captain can inspect the next leg or remaining budget in Orders. A stopped plan keeps its current review action. Passenger and freight estimates must use the signed manifest. Do not promise a future spot bid.

## A deck that belongs to the hull

Start from the eye line, window frames, deck height and passageways of the [approved cutaway](ArtSource/Studies/Fleet/README.md). Commission one fixed interior per distinct bridge arrangement. Share gauges and console art where the maker actually shares equipment. Keep text, buttons and hit targets in SwiftUI so they stay sharp and accessible.

| Pilot or follow-up | Physical cues | Live instrument |
| --- | --- | --- |
| Kite Pipit | Close amber glazing, twin controls, narrow passage back to the berth | One guest seat and the small hold |
| Meridian Cicada | Deep working console, scuffed rails and a cargo interlock panel | Locker use and the active utility |
| Caldera Massif | Raised bridge with the long industrial spine visible below | The three ore bins and general hold shown separately |
| Pelagic Manta | Recessed glass, quieter cabin door and a wide passenger repeater | Checked groups, baggage and connection cutoff |

Use the existing worn, pixel-detailed materials. Keep the focus on the long sight line through the glass. Separate the opaque shell, window mask, reflected instrument light, service indicators and exterior layers. Reserve clear rectangles for native controls. An installed system changes its own annunciator or an actual visible structure. Do not float equipment icons over the scene.

Keep the exterior subtle. A ship crossing interplanetary space sees slowly changing light and a stable star field. Use local parallax near the dock, occasional nearby objects where the route warrants them and a readable arrival beacon. Avoid speed streaks, constant screen shake and permanent traffic in empty space. Align the approach art with the destination environment. A transfer chart is an overview of a route and should never be treated as a camera view through the glass.

## Implementation sequence

1. **Extract one read-only flight display model.** Share the current [transit instruments](SpaceTrader/Presentation/TransitView.swift) between Deck and Chart. Read the ship from the signed journey, including its actual fit. Capture the committed quote, deadline and payment. Sample fractional progress from the store’s orbital clock and derive position and speed from the same trajectory the [map](SpaceTrader/Scenes/SystemMapScene.swift) uses. Keep the present departure, cruise, approach and rendezvous phase boundaries in one place. Clamp progress at intercept.
2. **Prove the Pipit at two sizes.** Build a single SpriteKit scene with named layers, an explicit viewing aperture and a small layout definition beside its art. Use a persistent scene for the visible view. Reuse the existing chart on selection. Avoid running two render loops. Drive phase changes from game time and small light movements from presentation time. Seed any visual variation from the journey so that resizing or opening Accounts does not change the scene.
3. **Connect the instruments.** Reuse the same order review, cabin and delivery terms, cutaway, Wire, accounts and sound mix as today. Use the [current cabin profile](ArtSource/Audio/README.md) and location-based cues. A view change never starts a second engine or emits a docking event. The renderer has no command handler, market forecast loop, save file or private simulation clock.
4. **Measure before expanding.** Compare an idle cruise against the existing chart on Mac and iPad. Start with slow ambient motion at 15 frames per second, rising to 30 during brief departures and approaches. Stop drawing while paused, obscured, minimized or in the menu bar. Reduce Motion keeps a static exterior and live text. Profile on hardware for energy, memory, legibility and audio dropouts before committing to the remaining artwork.
5. **Prove the extremes.** Use the Massif and Manta to test freight and passenger information density, then add the remaining bridges as their artwork is approved. A paid [Starliner passage](SpaceTrader/Presentation/PassengerTransitView.swift) keeps gate, connection and ticket controls. Try a passenger window there. [Belt work](SpaceTrader/Presentation/BeltFlightView.swift) keeps its actual supply handoff, loading and return phases.

## Ready for review when

- The same signed journey shows identical times, delivery margin, burn and payment on both views. Switching views leaves state, audio and the clock unchanged.
- Pause, Orders review, ×100, a menu-bar close, sleep and a cold restore can each cross a phase boundary. The final wallet, receipt, wear and next postings match the chart-only run. Resuming after an overnight arrival goes directly to the right desk.
- Test a profitable charter, an empty leg, a full passenger group, a missed deadline fixture, a Wire alert and a scheduled connection that departs immediately. Show measured results for the two displays and the same run with animation disabled.
- On a small Mac window and both iPad orientations, the captain can read arrival time, deadline and remaining work without scrolling. All controls work with the keyboard and VoiceOver. The game remains understandable with sound muted.

Build the single-route pilot first. Review the feel of a whole crossing at normal speed before commissioning additional bridge art.
