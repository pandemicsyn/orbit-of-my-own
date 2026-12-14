# Implementation Architecture

## Recommendation

Build the first version as a native Apple multiplatform application using Swift, SwiftUI, and SpriteKit.

- **SwiftUI** owns navigation, trading, contracts, ship management, outfitting, transfer planning, settings, and reports.
- **SpriteKit** owns the animated solar-system map and ambient port scenes.
- **GameCore** is a standalone pure Swift simulation that does not import SwiftUI or SpriteKit.
- **OrbitalMechanics** is a standalone pure Swift module for positions, transfer windows, and transfer costs.
- **Persistence** initially stores a versioned `Codable` snapshot.

The project should have native iOS/iPadOS and macOS targets with shared simulation and presentation code. Platform-specific shells can adapt navigation, menus, keyboard input, hover states, and window layout without changing game behavior.

## Why native frameworks fit

This is primarily a management and simulation game. Most player actions happen through information-rich screens, while the system map and ports provide animated context. Native frameworks give the project strong adaptive layout, text rendering, input handling, persistence, sound, and platform integration without introducing a large general-purpose game engine.

SpriteKit already provides hardware-accelerated 2D rendering. Direct Metal development is not needed. GameplayKit may be used selectively for seeded randomization or state machines, but the simulation should not depend on its entity-component architecture.

Godot remains the preferred alternative if Windows, Linux, or Android becomes a likely release requirement. Unity is not recommended unless the project grows into a substantially more animation- or action-heavy game.

## Project structure

```text
SpaceTrader/
├── Apps/
│   ├── SpaceTraderApp/
│   └── PlatformAdaptations/
├── Packages/
│   ├── GameCore/
│   ├── OrbitalMechanics/
│   ├── GameContent/
│   └── Persistence/
├── Presentation/
│   ├── Screens/
│   ├── Components/
│   ├── SolarMap/
│   ├── PortScenes/
│   └── Theme/
├── Resources/
│   ├── Content/
│   ├── Art/
│   ├── Audio/
│   └── Localization/
└── Tests/
    ├── GameCoreTests/
    ├── OrbitalMechanicsTests/
    └── PersistenceTests/
```

## Application boundaries

### GameCore

Owns the authoritative game state and rules:

- Simulation clock
- Player, credits, reputation, and fleet
- Ships, hulls, modules, fuel, cargo, and condition
- Stations, inventories, industries, and prices
- Contracts and deadlines
- Journeys and scheduled events
- Commands, validation, and results
- Deterministic random-event streams

GameCore must not know whether a result is shown in a SwiftUI panel, SpriteKit scene, or test.

### OrbitalMechanics

Owns:

- Keplerian positions and velocities at integer or fractional game time
- Relative phase and bounded departure-window searches
- Hohmann benchmarks and timed Lambert intercepts
- Coast propagation, departure and capture effort, speed and fuel requirements

The module takes explicit game times. SpriteKit owns the radial display scale, projected heading, labels and route rendering. The map and SwiftUI flight instruments sample the same clock. See the [flight display](CORE_LOOP_SPEC.md#flight-display).

### GameContent

Loads immutable definitions for:

- Celestial bodies and stations
- Commodities and industries
- Ship hulls and modules
- Factions and authorities
- Contracts and events
- Port themes and art references

Authored definitions live in GameContent. Saves use stable identifiers and freeze dated job terms so a board or flight can resume with the same conditions.

### Persistence

The first save format is a single versioned `Codable` snapshot containing:

- Format version
- Last saved real-world timestamp
- Simulation time
- Authoritative mutable game state
- Random seeds or generator states

The [single-captain game](SHIPS_AND_STARLINERS.md) uses schema version 4 in `SpaceTrader/captain-v4.json`. It stores the [license and correspondence](CAPTAINS_AND_EVENTS.md#captain-registration), paid deliveries by port, private commissions, each ship and berth, local equipment lockers, the captain’s current passage or freight flight, receipts and the [System Wire](WORLD_EVENTS.md) calendar. The Wire stores a seed, the next slot, up to 24 issued stories, funded orders, completed deliveries and observed bid samples. Offline reconciliation validates this snapshot before advancing the clock. Older saves stay in place. SwiftData or SQLite can be evaluated when market history, event logs, and fleet size make a snapshot inconvenient. CloudKit sync can be added after local saves are reliable.

## State and command flow

The UI reads published game state and sends explicit commands:

```text
Player input
    ↓
Game command
    ↓
GameCore validates and applies it
    ↓
Command result + new state
    ↓
SwiftUI and SpriteKit update presentation
```

Examples include:

- `BuyCommodity`
- `SellCommodity`
- `InstallModule`
- `AcceptContract`
- `CreateTransferPlan`
- `DepartShip`
- `AdvanceSimulation`

Views must not directly edit credits, inventory, ship mass, or journey state.

## Port-screen presentation

[StationBerth](SpaceTrader/Presentation/StationBerth.swift) keeps a single [SpriteKit scene](SpaceTrader/Presentation/BerthScene.swift) behind the native controls. Its [snapshot](SpaceTrader/Presentation/BerthState.swift) carries the active ship and load, two local inventory levels, reports in force and feasible passenger sailings. Each [interior](Packages/SpaceTraderKit/Sources/GameContent/AssetManifest.swift) selects its own art and machinery. The [scenery](SpaceTrader/Presentation/PortScenery.swift) runs the local shift, with separate clocks for the work line and railway. The same rendering path serves the hangar and distant shipyards with the appropriate destination and hull.

The scene keeps its elapsed time through layout changes. It consumes each receipt once, finishes a running lift and combines queued changes into the latest load. Opening the Wire or deactivating the app pauses drawing. Reduce Motion shows the settled state. The simulation owns the transaction and the save contains no presentation state. See the [art, motion and measurements](ArtSource/PORTS.md).

Native presentation does not mean stock application styling. The main game screens should use custom SwiftUI components over or beside animated SpriteKit environments.

A port screen is composed of:

```text
PortScreen
├── Ambient SpriteKit scene
│   ├── Environment layers
│   ├── Docked player ship
│   ├── Workers and machinery
│   ├── Cargo-transfer animation
│   └── Lighting and effects
├── Custom SwiftUI interface
│   ├── Port identity and status
│   ├── Trading or service content
│   ├── Cargo and ship state
│   └── Contextual actions
└── Feedback
    ├── Sound
    ├── iPhone haptics
    └── Mac hover and keyboard states
```

Avoid stock `Form`, default grouped `List`, and unstyled buttons in the primary experience. Build a reusable game-interface component set:

- `PortScreen`
- `StationHeader`
- `CommodityRow`
- `CargoManifest`
- `GameButton`
- `QuantityControl`
- `ResourceMeter`
- `ShipCard`
- `ModuleSlot`
- `StatComparison`
- `ContractTicket`
- `StatusMessage`

Each component needs default, selected, pressed, focused, disabled, loading, warning, and unavailable states where applicable.

### Shared behavior, regional expression

Every port uses the same interaction language. Region-specific themes change:

- Palette and materials
- Panel framing and signage
- Ambient SpriteKit scene
- Icon and decal set
- Interaction and ambient sounds
- Local terminology and authority portraits
- Animation character

This allows Earth, Mars, and mining stations to feel culturally distinct without forcing players to relearn trading.

## Game-like interaction principles

- Tie interface actions to visible world consequences.
- Keep routine state transitions fast, normally 150–250 milliseconds.
- Use continuous animation in SpriteKit rather than driving many independent SwiftUI animations.
- Use sound and haptics to reinforce deliberate actions.
- Animate changed values and resources, not every element on screen.
- Keep fuel, time, cargo, price, and risk legible above decoration.
- Avoid long presentation sequences during repeated trading actions.

Examples:

- Buying cargo moves containers toward the player's ship.
- Added mass visibly updates transfer range.
- Station inventory changes as cargo moves.
- Insufficient funds produces one concise visual and audio response.
- Departing closes the port environment and reveals the system map.

## Pixel-art rendering

- Keep simulation coordinates independent from display coordinates.
- Use nearest-neighbor texture filtering for pixel assets.
- Use consistent logical pixels and integer scale factors when practical.
- Keep UI text rendered natively for clarity; reserve bitmap type for short signs and environmental labels.
- Use sprite atlases for animated planets, ships, characters, and effects.
- Separate ambient backgrounds into layers so SpriteKit can add parallax and local motion.

## Idle and offline simulation

Do not depend on continuous iOS background execution.

When the application leaves the foreground, save the current state and timestamp. When it returns:

1. Calculate real elapsed time.
2. Convert it to elapsed game time.
3. Advance orbital positions analytically.
4. Resolve scheduled events in chronological order.
5. Calculate bounded industrial production and consumption over intervals.
6. Resolve arrivals, deadlines, repairs, and construction.
7. Produce an offline report.

The same advancement function must be callable in tests with an explicit interval.

## Testing priorities

- Orbit positions are deterministic at a given simulation time.
- Transfer results remain stable for the same inputs.
- Cargo and fuel mass are conserved.
- Markets cannot create inputs from nothing unless an industry explicitly models extraction.
- Offline advancement matches equivalent foreground advancement.
- Saving and loading preserves authoritative state.
- Unsupported versions are rejected cleanly. The previous prototype file stays untouched.
- Commands fail without partially mutating state.

## First vertical slice

Build one polished path before expanding the simulation:

1. Earth, Mars, and Ceres moving on Kepler orbits
2. A controllable game clock
3. A Cicada-class starter ship docked at Ceres
4. A gritty mining-station port scene
5. Four commodities with inventory-based prices
6. Buy and sell actions with visible cargo transfer
7. Ship mass, credits, hold capacity, and range updates
8. An Earth–Mars transfer quote and animated intercept
9. Departure, save, close, reopen, and correct offline arrival resolution
10. Responsive iPad and macOS layouts with compact iPhone support

This slice validates the simulation boundary, native presentation, animated art pipeline, persistence, and cross-platform structure.
