# An Orbit of My Own — Implementation Spec

Status: integrated core-loop milestone approved on 2026-07-22

This document turns the product, design, art, and architecture notes into work that can be delegated safely across multiple Codex tasks.

The recommended approach is contract-first:

1. Complete a small foundation task that establishes shared types, package boundaries, mock data, and asset identifiers.
2. Run simulation, UI, and art tasks in parallel against those contracts.
3. Bring the tracks together in a dedicated integration pass.

Starting all three tracks before the foundation exists would create avoidable disagreement about game state, commodity data, screen needs, and asset names.

## Project references

- [Game concept](IDEA.md)
- [Product scope](PRODUCT.md)
- [Visual and interaction design](DESIGN.md)
- [Station art direction](ArtSource/PORTS.md)
- [Technical architecture](IMPLEMENTATION.md)
- [Core loop implementation spec](CORE_LOOP_SPEC.md)

## Product target

Build a native, single-player idle space-trading game for iPhone and Mac. The player begins with a small ship, trades between distinct planetary and asteroid economies, upgrades ships, and plans fuel- and time-efficient transfers through a moving semi-realistic solar system.

The interface should feel like an authored indie management game, not a collection of standard app forms. SwiftUI provides the application shell and port interfaces; SpriteKit provides animated space scenes, maps, docks, and other layered presentation.

## First playable vertical slice

The first slice is deliberately smaller than the full game. It proves that the architecture, interaction style, and visual direction work together.

The player is docked at Ceres in a starter ship, the Cicada. They can:

- See an animated Ceres mining-port scene.
- Meet a trade-authority character.
- Review four local commodities and their prices.
- Buy and sell cargo with immediate, visible feedback.
- Inspect credits, cargo capacity, fuel, and ship condition.
- Open a system map showing Earth, Mars, and Ceres in motion.
- Preview a transfer to another destination, including time, fuel, and a simple efficiency rating.
- Save and reopen the game without losing state.

The first slice does not require contracts, combat, multiple owned ships, a complete economy, procedural characters, or final art for every location.

## Delivery strategy

```mermaid
flowchart LR
    F["Foundation and contracts"] --> S["Simulation track"]
    F --> U["UI and presentation track"]
    F --> A["Art track"]
    S --> I["Integration and QA"]
    U --> I
    A --> I
    I --> N["Next milestone"]
```

The Foundation task owns shared interfaces and project configuration. Once it lands, the three implementation tracks can work concurrently without editing the same files.

The person or task coordinating the work is the Integrator. The Integrator owns contract changes, Xcode project changes, merge order, and whole-app verification.

## Technical shape

### Application target

The existing `SpaceTrader` application target owns:

- SwiftUI application and navigation.
- Screen composition and platform adaptations.
- SpriteKit scenes and presentation-only animation.
- App assets and localization.
- Dependency injection of live or preview game services.

### Local Swift package

Create a local package at `Packages/SpaceTraderKit`. Keeping simulation code in a package gives it fast tests and prevents backend tasks from repeatedly editing the Xcode project file.

Initial package targets:

| Target | Responsibility | Dependencies |
| --- | --- | --- |
| `OrbitalMechanics` | Orbital positions and transfer estimates | None |
| `GameCore` | State, commands, trading, ships, markets, and time advancement | `OrbitalMechanics` |
| `GameContent` | Authored stations, commodities, ships, and preview scenarios | `GameCore` |
| `GamePersistence` | Versioned save envelopes and offline progression | `GameCore` |

`GameCore` must not import SwiftUI, SpriteKit, AppKit, or UIKit. Simulation tests should run with `swift test` without launching an app or simulator.

### State flow

The UI reads a published game snapshot and sends commands. It does not directly change credits, cargo, markets, fuel, or time.

```mermaid
flowchart LR
    UI["SwiftUI and SpriteKit"] -->|"GameCommand"| Store["GameStore"]
    Store --> Core["GameCore"]
    Core -->|"CommandResult and new snapshot"| Store
    Store -->|"observable state"| UI
    Store --> Save["GamePersistence"]
```

SpriteKit scenes render values supplied by the store. They do not become a second source of game truth.

## Shared contracts

The Foundation task may refine exact spelling once, but these concepts and ownership boundaries should remain stable after parallel work begins.

### Typed identifiers

Use small `Codable`, `Hashable`, `Sendable` identifier values rather than passing arbitrary strings throughout the simulation.

Required identifiers include:

- `StationID`
- `CelestialBodyID`
- `CommodityID`
- `ShipID`
- `ShipHullID`
- `ModuleID`
- `CharacterID`

Content files and asset manifests may serialize these as readable strings such as `station.ceres-mining-one` or `ship.cicada`.

### Game time

Simulation time must be explicit and controllable. Core logic must not read `Date.now` directly.

`GameTime` should be a codable value representing elapsed game seconds from a documented epoch. The platform layer may translate wall-clock elapsed time into a command to advance the simulation.

This makes saves reproducible, previews stable, and tests deterministic.

### Numeric rules

- Credits are integer values.
- Commodity quantities are integer cargo units for the first slice.
- Fuel and condition use bounded integer units unless the Foundation task records a compelling reason otherwise.
- Orbital calculations may use `Double`, but values shown to the player are rounded and formatted by the presentation layer.
- Random behavior receives an injected seed or random source. Core logic must not call global random APIs directly.

### Core state

The initial state graph should contain, at minimum:

- `GameState`
  - current `GameTime`
  - player state
  - market state by station
  - active journey, if any
- `PlayerState`
  - credits
  - owned ships
  - active ship
  - current station, if docked
- `ShipState`
  - hull identifier and display name
  - cargo by commodity
  - cargo capacity
  - fuel and fuel capacity
  - condition
  - installed modules
- `MarketState`
  - station identifier
  - stock and price by commodity
  - last update time

These are value types and conform to `Codable` and `Sendable` where practical.

### Commands

All meaningful mutations happen through atomic commands. The first slice needs:

```swift
enum GameCommand: Sendable {
    case buy(
        commodity: CommodityID,
        quantity: Int,
        station: StationID,
        ship: ShipID
    )
    case sell(
        commodity: CommodityID,
        quantity: Int,
        station: StationID,
        ship: ShipID
    )
    case advanceTime(to: GameTime)
}
```

Transfer planning may initially be a read-only query. Departing on a journey becomes a command once Milestone 2 begins.

Every command returns a structured result. Rejections use stable reasons such as insufficient credits, cargo full, insufficient stock, wrong station, invalid quantity, or ship in transit. UI code must not reproduce these rules independently.

### Store boundary

The app owns a main-actor observable `GameStore` that exposes the latest state and accepts commands. Preview and UI tests receive the same interface backed by deterministic fixture data.

The exact observation implementation may use the Swift Observation framework. Views should receive the store through explicit dependency injection rather than reach for global mutable state.

### Milestone 0 contract record

The implemented foundation fixes the following names and flow for delegated work:

- `GameScenario` carries one immutable `GameCatalog` and one deterministic `initialState`.
- `GameContent.ceresTradingRoom` is the canonical preview and test scenario.
- `GameCommandHandling.transition(for:from:catalog:)` returns a complete `CommandTransition`.
- `GameStore` commits the returned state only when `CommandResult.wasAccepted` is true.
- `FoundationCommandHandler` advances explicit game time and rejects buy/sell without mutation; the Simulation task replaces that placeholder trading behavior behind the same protocol.
- `AssetManifest` contains typed semantic identifiers, mirrored by `ArtSource/asset-manifest.json` for art production metadata.

Any proposed change to these spellings or semantics should be routed through the Integrator before dependent task work is merged.

### Content fixtures

`GameContent` supplies a deterministic scenario named `ceresTradingRoom`. It includes:

- The player with a documented starting credit balance.
- The Cicada starter ship.
- Ceres Mining Station One.
- A trade-authority character.
- Four commodities with distinct price, stock, and cargo values.
- Earth, Mars, and Ceres orbital definitions.

UI previews, tests, and the prototype app must use this same fixture. Do not create separate hand-written copies in each screen.

### Asset identifiers

Code requests semantic asset identifiers and should not depend on generated filenames. The initial manifest should cover:

- `port.ceres.mining.background`
- `port.ceres.mining.foreground`
- `ship.cicada.docked`
- `ship.cicada.refits`
- `character.ceres.trade-authority`
- `body.earth.surface`
- `body.mars.surface`
- `body.ceres.surface`
- Four commodity icons

The Foundation task may define Swift constants or a typed asset catalog wrapper. The Art task owns the image resources assigned to those identifiers.

## Source ownership during parallel work

Clear file ownership matters more than job titles. A task should not edit another track's paths without coordinating with the Integrator.

| Track | Owns | Must not edit |
| --- | --- | --- |
| Foundation / Integrator | `SpaceTrader.xcodeproj`, package manifest, shared protocols, dependency wiring, build scripts | Track implementations while they are in progress |
| Simulation | `Packages/SpaceTraderKit/Sources/OrbitalMechanics`, `Sources/GameCore`, their tests | App UI, asset catalogs, Xcode project |
| UI / Presentation | `SpaceTrader/App`, `SpaceTrader/Presentation`, `SpaceTrader/Scenes`, UI tests | Core trading/orbital rules, package contracts, generated art |
| Art | `SpaceTrader/Assets.xcassets`, `ArtSource`, asset manifest values | Swift simulation and UI behavior, Xcode project |
| Persistence | `Sources/GamePersistence` and its tests | UI and unrelated core rules |

`SpaceTrader.xcodeproj/project.pbxproj` always has one owner: the Integrator. This is the most important merge-conflict rule.

If a track needs a shared contract changed, it should stop at the boundary, record the proposed change and reason, and ask the Integrator to make or approve it. It should not silently fork the model.

## Milestones

### Milestone 0 — Foundation and contracts

Goal: make independent work possible.

Status: Complete. Lead review confirmed the package boundaries, frozen contracts, deterministic fixture, app-store wiring, semantic asset manifest, package tests, native Mac build and launch, and iOS Simulator build on 2026-07-22.

Deliverables:

- Create `Packages/SpaceTraderKit` and attach it to the app target.
- Establish the four package targets and test targets.
- Add typed identifiers, explicit game time, initial state types, commands, command results, and store boundary.
- Add the deterministic `ceresTradingRoom` fixture.
- Establish the semantic asset manifest.
- Create app folders for presentation code and SpriteKit scenes.
- Document the commands used to test the package and both app platforms.
- Preserve the currently supported iOS and macOS deployment targets.

Exit criteria:

- `swift test --package-path Packages/SpaceTraderKit` passes.
- The Mac app builds.
- The iOS Simulator app builds.
- The app can display a textual summary of the fixture through the real store boundary.
- No business rules live in SwiftUI or SpriteKit.

### Milestone 1 — Ceres trading room

Goal: produce a polished, playable docked trading loop.

Status: Complete. Lead review accepted the Simulation, UI/Presentation, and Art tracks on 2026-07-22 after correction rounds for malformed identifier validation and real-device compact layout. The integrated app uses `TradingCommandHandler`, passes 32 deterministic package tests and 6 native app tests, builds for macOS and iOS Simulator, and passed live buy, sell, rejection, wide Mac, and portrait iPhone 16 Pro visual checks.

Implemented contract record:

- `TradingCommandHandler` owns deterministic atomic trading and preserves explicit-time behavior.
- `insufficientCargo` and `invalidState` are stable command rejection reasons.
- `GameStore` uses the production trading handler by default and commits only accepted transitions.
- The Ceres trade desk reads and mutates the canonical fixture exclusively through the store boundary.
- Compact layout is selected by horizontal size class first and container width second.
- All 12 semantic prototype assets resolve through the Xcode asset catalog; generated sources and prompts remain in `ArtSource`.

Simulation deliverables:

- Validate buy and sell commands.
- Update credits, cargo, stock, and price atomically.
- Cover rejection cases and conservation rules with unit tests.

UI deliverables:

- Build the port shell, trade screen, ship status, cargo transfer interaction, and authority-character treatment.
- Adapt composition for compact iPhone and resizable Mac windows.
- Add purposeful transitions and feedback for successful or rejected transactions.
- Work with placeholder assets through semantic identifiers.

Art deliverables:

- Produce a coherent placeholder Ceres port background.
- Produce a docked Cicada ship image.
- Produce one trade-authority portrait.
- Produce four commodity icons.
- Preserve editable source or generation notes in `ArtSource`.

Exit criteria:

- A player can repeatedly buy and sell without invalid state.
- The screen feels like a game scene with controls embedded into it.
- Core trading tests are deterministic.
- The complete loop works on iPhone and Mac.

### Milestone 2 — Orbital map and transfer planning

Implementation status: completed as part of the integrated core-loop milestone described in `CORE_LOOP_SPEC.md`.

Goal: make moving destinations and timing meaningful before implementing full travel.

Deliverables:

- Advance Earth, Mars, and Ceres positions from explicit game time.
- Calculate a Hohmann-style baseline transfer estimate.
- Offer a small set of burn choices expressed as time, fuel, and risk or efficiency tradeoffs.
- Render moving bodies and a proposed route in SpriteKit.
- Build a transfer-planning screen that reads estimates from the core.
- Add deterministic orbital and transfer tests using fixed timestamps.

Exit criteria:

- Changing departure time changes geometry and transfer estimates predictably.
- UI code does not calculate orbital mechanics.
- Results are plausible and fun to compare, even if the model is intentionally simplified.

### Milestone 3 — Journeys, saves, and offline progress

Implementation status: completed as part of the integrated core-loop milestone described in `CORE_LOOP_SPEC.md`.

Goal: complete a minimal idle travel loop.

Deliverables:

- Add depart, in-transit, and arrive state transitions.
- Add a versioned save envelope.
- Reconcile wall-clock absence into explicit simulation advancement.
- Cap or summarize long offline periods safely.
- Show a return summary explaining travel, market, and credit changes.

Exit criteria:

- Relaunching restores the same game state.
- Offline progression can be tested without waiting in real time.
- Save migration failures produce a recoverable error rather than a crash.

### Milestone 4 — Economy and ship progression

The [freight economy](ECONOMY_PLAN.md) is playable across nine ports. Timed jobs, order previews, voyage accounting, sponsored recovery and a utility slot with two fittings are implemented. Transit supports ×1, ×4, ×10 and ×100 with exact arrival clamping. [Ship ownership](SHIPS_AND_STARLINERS.md) covers fifteen models, local parking and Starliner connections.

Goal: expand the working loop into the actual management game.

Deliverables:

- Distinct Earth, Mars, and asteroid-belt production and demand.
- Market drift and stock recovery based on time.
- Additional ship hulls with meaningful roles.
- Ship modules and upgrades for cargo, fuel, drive, reliability, and information.
- Early contracts and progression gates.

The economy should expand only after trading and travel are fun with authored fixtures. A large procedural economy is not a substitute for a clear first loop.

## Delegation protocol

Each Codex task should receive:

- One milestone-level goal.
- Explicit owned paths.
- Explicit paths it must not modify.
- The contracts it consumes.
- Observable acceptance criteria.
- Required verification commands.

Each task should return:

- A concise summary of behavior implemented.
- A list of files added or changed.
- Tests and build commands run, with results.
- Contract assumptions or requested changes.
- Known limitations that belong in a later milestone.

Avoid two tasks editing the same file. Do not ask UI, simulation, or art tasks to “finish anything else needed”; that makes their scopes overlap. The Integrator owns cross-cutting cleanup.

Three concurrent builder tasks plus the Integrator is a sensible maximum for the first slice:

- Simulation
- UI / Presentation
- Art
- Integration coordination in the primary task

Persistence should remain with the simulation track until Milestone 3 unless it becomes large enough to warrant a separate task.

## Ready-to-delegate task briefs

These briefs are templates. Use them only after Milestone 0 is complete unless the brief itself is the Foundation task.

### Task 0 — Foundation / Integrator

Goal: establish stable contracts and project structure for the Ceres vertical slice.

Owned paths:

- `SpaceTrader.xcodeproj`
- `Packages/SpaceTraderKit/Package.swift`
- Shared contract files in `GameCore`
- App dependency wiring
- `script`

Deliverables:

- Implement Milestone 0.
- Keep the existing native SwiftUI/SpriteKit direction and both Apple platform targets.
- Provide fixture-driven app output proving the store boundary works.

Verification:

- Run package tests.
- Run the existing project verification script.
- Build for Mac and an iOS Simulator destination.

Do not build the complete trading UI, orbital model, or final art in this task.

### Task A — Simulation developer

Goal: implement deterministic trading behavior for the Ceres vertical slice.

Owned paths:

- `Packages/SpaceTraderKit/Sources/GameCore`
- `Packages/SpaceTraderKit/Tests/GameCoreTests`
- Relevant `GameContent` fixture files if coordinated with the Integrator

Constraints:

- Consume the shared state and command contracts.
- Do not import UI frameworks.
- Do not edit the Xcode project, app views, or asset catalogs.
- Do not read system time or global randomness from core logic.

Deliverables:

- Buy and sell command handling.
- All validation and atomic state changes.
- Unit tests for success, rejection, capacity, credits, market stock, and conservation behavior.

Verification:

- `swift test --package-path Packages/SpaceTraderKit`

### Task B — UI / presentation developer

Goal: build the Ceres port and trading experience as a polished indie-management game interface.

Owned paths:

- `SpaceTrader/App`
- `SpaceTrader/Presentation`
- `SpaceTrader/Scenes`
- UI-specific tests

Constraints:

- Use the shared `GameStore`, commands, fixture, and asset identifiers.
- Keep business rules out of views.
- Do not edit package contracts, the Xcode project, or asset catalog contents.
- Use placeholder shapes or already-declared assets when art is unavailable.

Deliverables:

- Port scene shell.
- Trade screen and cargo-transfer interaction.
- Ship, credits, cargo, and fuel status.
- Authority-character panel.
- Responsive iPhone and Mac layouts.
- Transaction feedback and accessible controls.

Verification:

- Build the app for Mac and iOS Simulator.
- Exercise previews or UI tests with `ceresTradingRoom`.
- Confirm a complete buy/sell flow through the real store interface.

### Task C — Art designer

Goal: create coherent prototype art for the Ceres trading-room slice using the approved visual direction.

Owned paths:

- `SpaceTrader/Assets.xcassets`
- `ArtSource`
- Art-manifest values assigned by the Foundation task

Constraints:

- Follow `ART_DIRECTION.md` and the three agreed visual families: gritty mining facilities, retro-idyllic Earth, and corporate-military Mars.
- This slice focuses only on Ceres assets plus small map assets for Earth and Mars.
- Do not change Swift behavior or the Xcode project.
- Match the dimensions, transparency, and layer separation requested by the UI contract.

Deliverables:

- Layered Ceres port background and foreground.
- Docked Cicada ship.
- Ceres trade-authority portrait.
- Four commodity icons.
- Earth, Mars, and Ceres map textures or icons.
- Generation prompts, source references, and usage notes in `ArtSource`.

Verification:

- Confirm every required semantic asset identifier resolves.
- Inspect assets at native iPhone scale and in a resizable Mac window.
- Confirm transparent assets have clean edges and pixel treatment remains consistent.

### Task D — Integration and QA

Goal: combine the three tracks into the Milestone 1 build without moving business logic across boundaries.

Owned paths:

- Xcode project and dependency wiring
- Small compatibility edits across tracks
- Whole-app tests and documentation

Deliverables:

- Resolve contract mismatches centrally.
- Replace UI placeholders with delivered semantic assets.
- Verify complete transactions and failure states.
- Check iPhone portrait, iPhone landscape where applicable, and resizable Mac layouts.
- Record deferred issues rather than expanding the milestone silently.

Verification:

- Run all package tests.
- Run the project verification script.
- Build and exercise Mac and iOS Simulator versions.

## Verification commands

The project lives in a File Provider-backed folder, so Derived Data should stay in a temporary local directory to avoid signing failures.

Primary checks:

```sh
swift test --package-path Packages/SpaceTraderKit
./script/build_and_run.sh --verify
```

The verification script should remain the authoritative app build check for both supported platforms. If a task changes build commands, the Integrator updates the script and this document together.

## Definition of done for a milestone

A milestone is complete when:

- Required behavior is available in the app, not only in isolated code.
- Mac and iOS Simulator builds pass.
- Package unit tests pass and are deterministic.
- UI presentation uses the shared state and command boundaries.
- Core modules have no UI-framework dependencies.
- No task has introduced a competing fixture, clock, asset naming system, or source of truth.
- New user-facing state has loading, empty, success, and rejection treatment where relevant.
- Documentation reflects any material decision that changed the plan.
- Known limitations are recorded against a future milestone.

## Change-control rules

This spec is a coordination tool, not immutable architecture. Changes are expected, but shared changes must be deliberate.

- The Integrator approves changes to shared contracts and package boundaries.
- A task proposing a contract change supplies the use case and the smallest required change.
- Contract changes are made before dependent implementations are merged.
- New dependencies require a documented reason; Apple frameworks and small local code are preferred for this game.
- Do not optimize the orbital or economic model before tests demonstrate a player-visible need.
- Do not commission a full art set before prototype composition and asset dimensions are proven in the running app.

## Recommended immediate next step

The integrated trade and travel loop spans nine ports, with live Kepler orbits and a scrubbable transfer preview. The [trading loop](ECONOMY_PLAN.md) includes a voyage ledger, timed jobs, standing orders and the supply chain behind each commodity. Each stage has a playtest and regression gate.
