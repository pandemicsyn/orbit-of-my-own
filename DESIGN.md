---
name: An Orbit of My Own
description: A grounded, tactile interface for orbital trade, ship management, and distinct solar-system ports.
---

# An Orbit of My Own — Design System

## Overview

**Creative North Star: "The Working Port"**

The interface should feel like equipment used inside a living transportation network. Trading, outfitting, and orbital planning happen through purposeful controls surrounded by evidence of labor, logistics, maintenance, and regional culture. The Expanse informs the grounded industrial character; Starfield informs the tactile equipment and strong sense of place.

The shared interface remains restrained and readable. Each port supplies most of the visual character through its environment, materials, signage, authority portraits, ambient activity, and sound. Mining stations are gritty and utilitarian; Earth ports are retro-idyllic and optimistic; Mars facilities are corporate, orderly, and subtly military.

The system rejects stock web application dashboards and generic productivity software menus. It also rejects the opposite failure: decoration that makes prices, cargo, fuel, time, risk, or ship state harder to read.

**Key Characteristics:**

- Grounded, tactile, and atmospheric
- Restrained shared controls inside expressive regional environments
- Dense enough for management decisions without becoming clinical
- Fast interaction feedback tied to visible world consequences
- One consistent interaction language across every port

## Colors

Use restrained shared neutrals and a small functional accent vocabulary. Let port environments carry stronger regional color.

The [station palette](SpaceTrader/Presentation/StationView.swift) uses deep blue steel for recessed data surfaces and lighter slate for keys. Brass marks the primary action, balance and selected edge. Mint accompanies positive proceeds and loaded cargo. Blue identifies fuel and route links. Orange identifies losses and warnings. Keep signs, unit labels and symbols alongside color.

Regional direction:

- **Mining ports:** worn metal, mineral dust, work lights, safety paint, and practical industrial markings
- **Earth ports:** painted aluminum, enamel accents, vegetation, sunlit public spaces, and optimistic transit signage
- **Mars ports:** clean composite panels, restrained red identifiers, corporate neutrals, security markings, and controlled operational lighting

**The Quiet Instrument Rule.** Shared controls stay visually restrained. Saturated color is reserved for current selection, primary action, warnings, and meaningful simulation state.

**The Port Owns the Atmosphere Rule.** Regional identity comes from the world surrounding the controls, not from recoloring every button and data row.

## Typography

Use the heavy condensed system face for port names. Use the system sans serif for prose, cargo names and controls. Use the monospaced system face for quantities, prices, the station clock and instrument labels.

**Character:** The primary face should feel engineered but humane, appropriate for both public transit signage and working spacecraft. The monospaced face distinguishes live quantities and operational data without making the entire game resemble a programming terminal.

### Hierarchy

- **Display:** Reserved for port names, ship names, major arrivals, and rare chapter-like moments
- **Headline:** Screen and service titles
- **Title:** Commodity groups, ship sections, contracts, and selected objects
- **Body:** Descriptions, authority dialogue, event summaries, and instructions
- **Label:** Prices, quantities, timestamps, capacities, status, and compact control text

**The Data Has a Voice Rule.** Monospaced type is used for changing operational values. Prose, navigation, and ordinary labels remain in the primary humanist face.

**The Sign Is Not the Interface Rule.** Environmental signs may use distinctive regional lettering. Core buttons and data controls retain the shared type system.

## Elevation

The interface is flat by default and gains depth through tonal layering, occlusion, mechanical framing, and the surrounding SpriteKit environment. Shadows are structural and restrained rather than soft decorative halos. The berth layers the painted environment, masked traffic, warehouse stacks, ship, service equipment and foreground. Thin separators and strong alignment group related readings. A light top edge and darker base distinguish keys from readouts.

Panels may mechanically reveal or slide into working positions, but repeated trading actions must not replay long entrance sequences.

**The Work Surface Rule.** A surface appears raised, recessed, or overlaid only when that depth explains interaction state or physical placement.

## Components

### Docked arrangement

- Give the [working berth](ArtSource/BERTH.md) room above the trading surface. Keep the ship, deck and local controller visible at the start of a session. The controller highlights the opening delivery, a local good, an affordable window or sponsored assistance using live data.
- Keep the [instrument strip and service keys](SpaceTrader/Presentation/StationControls.swift) fixed. Balance opens Accounts (Command–L), Hold opens the manifest, Fuel opens the pump and the wide ship readout opens the outfitter. Use Command–1 through Command–5 for Market, Jobs, Ship, Ledger and flight planning. Select the Docked badge or press Command–6 for Hangar.
- On landing, keep the ship in its berth while the controller reports the outcome. Show proceeds, costs, trip net and the cargo decision together. Give the next-load panel a clear basis for its comparison. Use **Receipt** for the inspection, deadline and line items. The [account chart](CORE_LOOP_SPEC.md#arrival-and-accounts) has a common zero line and signed values, and each run opens its own breakdown.
- Let the price board be dense. A trader can compare stock, buy and sell prices and held quantities across the seven standard goods and any [chartered products](ORBIT_SETTLEMENTS.md#the-cold-chain). Highlight the entire selection with a brass edge. The ticket quotes the average, hold and cash after the order using live game values. Show the cost basis and gain on sales.
- At 820 points and above with regular horizontal space, put the list beside its detail. Scroll the two surfaces independently. Taller work areas can show the manifest and buyer forecasts inline. Compact screens open one ticket at a time. In portrait, the clock chevron folds the berth. A short landscape screen puts the berth beside the work area.
- Keep prices and text native. Use nearest-neighbor sampling on inventory icons. The moving parts in the [working docks](ArtSource/PORTS.md) use linear filtering for subpixel travel and rotation. Commit each transaction through the store and show its receipt without moving the controls. Reduce Motion pauses ambient traffic and cargo handoffs while retaining transactions, warnings and the clock.

### Mac windows and live docks

- Give the station the full width of its window. Tall windows can put dispatch and a two-column exchange beneath a wide scene. Wide windows put the live berth on the left. Keep the collapsible berth for narrow windows.
- Size the game in window points. Automatic scaling starts beyond 1,920 × 1,080 usable points and preserves the proportions of the scene, labels and hit areas together. Mac Settings offers fixed percentages from 100% to 200%. A smaller window limits the scale before switching to a compact desk.
- Use space beside the Exchange for the selected ticket, reachable buyers and cargo. Let the number of goods determine row height. Keep longer catalogs scrollable. Ship services can show the fitted cutaway alongside direct flight fuel estimates.
- Keep cargo and service equipment in the same perspective and light as the ship. A change in warehouse stock, a real trade or a local event should explain what the player sees. Use the timetable for the liner in the upper gallery. Use the actual load for the Massif's three bins.
- **Dock view** (Command–8) enlarges the local scene. Retain the gauges, trading and radio access. In landscape, replace the full desk with a short trading strip and fuel control. In portrait, leave the trading columns and service keys beneath the picture. Display the active local report on the Wire key while the dispatch panel is hidden.

### Workshop reports

Keep the cause and the decision date together in [Wire → Works](ORBIT_SETTLEMENTS.md). A captain looking at a shift cut needs to see why it happened, when it can change and which orders are still available. Compare the previous review with the current contest for sales. Distinguish past sales from the live tally. Show the volume of each freight call beside the consignment, even if the active ship cannot take it. Link to the relevant exchange ticket or job before asking for a departure.

### Flight deck study

The [Pipit pilot](FLIGHT_DECK.md) keeps the instruments in place as the player swaps between the windscreen and the system chart. Use the actual wheelhouse and cutaway to locate the glass, pilot and fittings. Start with a single passenger crossing. The current game uses the chart.

### Hangar and passenger service

- Use the [ship silhouettes](ArtSource/SHIPS.md) and builder insignia consistently on the dock, register and showroom. List local ships first, with each distant ship’s real berth, cargo and fare to reach it. Show the captain’s location and balance on foot.
- Keep the [ship’s finish](SpaceTrader/Presentation/ShipFinish.swift) and visible [equipment](ArtSource/SHIP_SYSTEMS.md) consistent from the workshop to the live dock. A preview can change the picture and quote without spending money. The registration number identifies the ship through name changes and sales.
- Keep the price, trade allowance and resulting balance next to the purchase action. The route check uses local offers and a loaded intercept. Use the real player wallet for the sample shipment in the purchase confirmation.
- Keep the ticket’s departure, arrival, connection waits and total cost visible on the same itinerary. Show which ship stays behind and what the captain can board on arrival. The passenger map follows each leg in sequence.
- Use a list and detail at 758 points and above when space allows. In narrow windows show one at a time. On short landscape screens put the confirmation action beside the scrolled contents.

All ports use the same component behavior while supplying regional frames, environmental assets, sound, and terminology. Every interactive component must eventually define default, selected, pressed, focused, disabled, loading, warning, and unavailable states where relevant.

Motion is responsive: most direct state transitions should complete in roughly 150–250 milliseconds. Continuous ambience belongs in SpriteKit. SwiftUI motion communicates selection, loading, transfer, confirmation, and changed values.

## Do's and Don'ts

### Do:

- **Do** make every port feel like a specific inhabited place.
- **Do** keep fuel, time, cargo, price, risk, and ship condition readable above decoration.
- **Do** connect transactions to visible cargo, machinery, ship, inventory, sound, or haptic feedback.
- **Do** keep the same controls and terminology in windowed and full-screen play.
- **Do** use native text rendering for important information and pixel art for the world around it.
- **Do** make pointer hover, keyboard focus, menus and shortcuts consistent across the Mac app.
- **Do** use color, shape, label, or icon together for important status differences.

### Don't:

- **Don't** build stock web application dashboards.
- **Don't** use generic productivity software menus as the primary game experience.
- **Don't** present every location through the same visual skin.
- **Don't** let decoration obscure trading and planning decisions.
- **Don't** turn the interface into a wall of generic blue holograms or glowing panels.
- **Don't** make every number monospaced, every label uppercase, or every state a colored badge.
- **Don't** replay elaborate choreography during routine buying, selling, or outfitting.
- **Don't** use location flavor to change the meaning or position of fundamental controls without a gameplay reason.
