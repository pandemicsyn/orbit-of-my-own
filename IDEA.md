# An Orbit of My Own

## Project documents

- [Development roadmap and Solar System expansion](ROADMAP.md)
- [Implementation architecture](IMPLEMENTATION.md)
- [Product direction](PRODUCT.md)
- [Visual design system](DESIGN.md)
- [Delegation-ready implementation spec](IMPLEMENTATION_SPEC.md)
- [Core loop implementation spec](CORE_LOOP_SPEC.md)
- [Economy and progression plan](ECONOMY_PLAN.md)
- [One captain, regional shipyards, Starliners and world events](CAPTAINS_AND_EVENTS.md)
- [Live station art and production notes](ArtSource/PORTS.md)
- [Building and verification](BUILDING.md)

## High concept

A small, menu-driven Mac trading game set in a semi-realistic 2D solar system. The player buys cargo, plans orbital transfers, travels between stations, and gradually builds a specialized trading fleet.

There is no first-person flying. The central decisions are **where to trade, when to depart, how quickly to travel, and how much fuel or cargo capacity to sacrifice**.

Planetary motion matters. Efficient routes require favorable orbital alignment, while urgent departures and faster transfers consume more fuel. The orbital mechanics should create understandable economic choices rather than ask the player to perform calculations.

## Design pillars

1. **Orbital timing creates opportunity**  
   A route that is cheap next month may be expensive today. Players can wait, take a different route, use a depot, or spend more fuel.

2. **Economies are physical systems**  
   Stations produce, consume, store, and run short of commodities. Prices emerge from those conditions rather than changing randomly.

3. **Ships are strategic tools**  
   A courier, tanker, bulk freighter, and mining ship solve different problems. No ship is simply the universal next tier.

4. **Upgrades involve tradeoffs**  
   More cargo, fuel, thrust, power, cooling, and crew facilities all compete for mass and internal space.

5. **Realism serves readability**  
   The solar system should behave believably, but every important result is presented as travel time, fuel use, cost, risk, and expected profit.

## Core gameplay loop

1. Arrive at a station.
2. Inspect local prices, shortages, contracts, and news.
3. Buy cargo, refuel, repair, and adjust the ship's modules.
4. Select a destination or multi-leg route.
5. Compare departure windows and transfer profiles.
6. Commit to a journey.
7. Advance time while markets, industries, and other ships continue operating.
8. Arrive, sell or deliver cargo, and invest the proceeds into the ship or fleet.

## The solar system

The game uses a top-down 2D map with the Sun at its center. Planets and important stations move continuously along simplified orbits.

Each orbit has:

- Semi-major axis or orbital radius
- Orbital period
- Eccentricity
- Starting position at the simulation epoch
- Orientation of the ellipse

Bodies follow elliptical Kepler orbits. They move faster near the Sun and slow down on the outer part of each orbit.

Distances and periods should retain believable proportions, but the map and game clock can compress them for playability. Planet positions are derived directly from the current game time, so the game does not need to simulate every elapsed second.

### Stations and route nodes

Trade locations are route nodes associated with a planet, moon, asteroid, or independent solar orbit. Examples include:

- Planetary orbital stations
- Lunar settlements
- Fuel and transfer depots
- Refineries
- Shipyards
- Mining claims
- Independent belt settlements
- Temporary prospecting sites

Local travel between stations around the same world may use a fixed time and fuel cost. Interplanetary and belt journeys use the orbital transfer system.

Independent depots can enable useful multi-leg routes, such as:

```text
Earth -> transfer depot -> Ceres
```

## Transfer planning

The transfer planner is one of the game's main screens. The player selects:

- Destination
- Departure now or after a chosen wait
- Economy, Standard or Express transfer
- Fuel reserve
- Cargo load
- Optional intermediate stops

The planner presents understandable outcomes:

| Plan | Wait | Flight time | Fuel | Risk |
|---|---:|---:|---:|---|
| Economy | Long | Long | Low | Low |
| Standard | Moderate | Moderate | Moderate | Low |
| Express | None or short | Short | High | Moderate |

The player should normally be allowed to depart outside the ideal window if the ship has enough capability. Good alignment is an economic advantage, not an arbitrary lock.

### Orbital-mechanics model

The [current planner](CORE_LOOP_SPEC.md#orbital-and-transfer-mechanics) uses a Hohmann benchmark and a Lambert transfer to price each burn. A fictional ion drive shortens the trip based on distance and the ship’s performance. The player can preview the actual flight, compare its price with the next efficient departure, and see the tank reserve at arrival. An efficient window saves fuel. Waiting for it can delay a sale or cost a delivery bonus.

## Planetary economies

Every station has an inventory-based local economy rather than a random price table.

An economy node contains:

- Population and wealth
- Industries
- Commodity inventories and storage limits
- Production and consumption rates
- Import dependencies and export strengths
- Docking fees and taxes
- Faction or reputation modifiers
- Temporary events

Industries turn inputs into outputs. For example:

```text
Ice refinery:
10 Water -> 6 Fuel + 3 Oxygen

Orbital shipyard:
8 Metals + 3 Electronics -> Ship Components

Habitat:
Consumes Food, Water, Oxygen, and Medicine
Produces passengers, waste, and service income
```

Prices respond to inventory:

- A shortage produces sharply rising prices.
- Normal inventory keeps prices near the regional baseline.
- A surplus lowers prices.

Player deliveries affect the market. A small delivery may be highly profitable, while repeatedly dumping the same cargo eventually saturates demand.

### Regional economic identities

| Region | Typical exports | Typical imports | Character |
|---|---|---|---|
| Earth | Electronics, medicine, machinery, luxury goods | Raw materials and specialty resources | Wealthy, stable, competitive |
| Moon | Metals, ceramics, construction material | Food and complex machinery | Industrial and dependent |
| Mercury | Metals and solar-energy products | Water, food, cooling equipment | Resource-rich, expensive to support |
| Venus habitats | Chemicals and atmospheric products | Metals, water, electronics | Specialized industry |
| Mars | Fuel, water, construction materials | Electronics, medicine, luxuries | Growing frontier economy |
| Main Belt | Ores, ice, rare materials | Food, parts, medicine, equipment | Fragmented and volatile |
| Ceres | Water, fuel, logistics services | Machinery and consumer goods | Belt transportation hub |
| Outer-system moons | Volatiles and specialty resources | Manufactured goods | Remote, slow, high-margin trade |

These are tendencies rather than fixed rules. Events and industrial changes may temporarily reverse normal trade patterns.

### Asteroid-belt economies

The [Belt proposal](ROADMAP.md#start-at-ceres) starts with one local mining contract near Ceres, then tests Vesta as an independent port. A mature region might support 12–20 settlements, refineries, depots and temporary claims if each changes a trading decision. Most objects on the map only need an orbit and a visual identity.

Each mining site can have:

- Resource composition and richness
- Extraction capacity
- Local storage
- Equipment condition
- Workforce or automation requirements
- Essential imports
- An orbital position

Some deposits may gradually deplete. Prospecting contracts and discoveries can introduce new sites, causing trade routes and regional activity to migrate over time.

## Commodities

An initial commodity set might include:

- Water
- Fuel
- Oxygen
- Food
- Metals
- Rare-material concentrate
- Electronics
- Machinery
- Medicine
- Luxury goods

Cargo has both mass and volume. Ore is inexpensive and heavy, while electronics are valuable and compact. Other properties can include refrigeration, hazardous-material containment, spoilage, or security requirements.

## Contracts

Contracts provide clearer objectives and partially protect the player from market uncertainty. A contract can specify:

- Origin and destination
- Commodity and quantity
- Deadline
- Guaranteed payment
- Late penalty
- Cargo-handling requirement
- Reputation reward

A delivery should force meaningful planning. A fast transfer may meet the deadline but consume most of the profit in fuel; an efficient window may arrive too late; an intermediate depot may reduce fuel use but add risk and time.

## Ships

Every hull has a distinct economic role.

| Ship type | Strength | Weakness |
|---|---|---|
| Courier | Fast and efficient with small loads | Low cargo capacity |
| General freighter | Flexible and affordable | Not exceptional at any one role |
| Bulk hauler | Excellent cargo-to-cost ratio | Slow and fuel-hungry |
| Tanker | Transports fuel and can support other ships | Specialized cargo space |
| Tug | High thrust and towing capability | Poor independent profitability |
| Fast packet | Passengers and urgent contracts | High operating and fuel costs |
| Belt miner | Extracts and processes resources | Weak general trader |
| Long-range trader | Large reserves and crew endurance | Expensive to purchase and operate |

A hull defines:

- Dry mass
- Cargo mass and volume
- Fuel capacity
- Engine capability
- Power generation
- Cooling capacity
- Crew requirement
- Maintenance cost
- Module slots
- Maximum safe transfer intensity
- Docking restrictions

### Starter ship

The player begins with a small general-purpose courier-freighter. As a working concept, the **Cicada-class utility ship** has:

- A small general cargo hold
- A modest fuel tank
- An efficient low-power engine
- One engine slot
- One cargo slot
- Two utility slots
- Basic crew accommodations
- Comfortable range within the Earth–Moon region
- The ability to reach Mars with a modest load during favorable windows

The starter ship should be forgiving enough to experiment with but constrained enough to make upgrades exciting. It should remain useful as a courier after the player acquires larger freighters.

## Ship upgrades

Upgrades compete for mass, space, power, cooling, crew attention, and money. They should usually introduce a tradeoff rather than provide a universal numerical improvement.

### Propulsion

- Efficient engine: low fuel consumption but lower thrust
- High-thrust engine: supports fast transfers at higher fuel cost
- Long-range drive: excellent efficiency but expensive or slow
- Improved maneuvering system: reduces station approach costs

### Fuel systems

- Larger tanks: more range and more dry mass
- Lightweight tanks: less mass but higher price or damage risk
- Fuel processor: accepts lower-grade fuel
- Emergency reserve: protected fuel that is unavailable for routine planning

### Cargo systems

- Expanded general hold
- Dense-cargo reinforcement
- Refrigerated storage
- Hazardous-material containment
- Passenger cabins
- Secure high-value storage
- External cargo racks

### Utility and support systems

- Improved navigation computer
- Market communications suite
- Automation systems
- Reactor or solar-array upgrades
- Improved radiators
- Damage control
- Long-duration habitation
- Mining or refining equipment

### Progression layers

1. **Per-ship modules** can be installed, removed, and transferred.
2. **Permanent hull improvements** expand or reinforce a particular ship.
3. **Fleet-wide unlocks** provide new designs, hull licenses, navigation software, and manufacturer discounts through reputation or research.

## Fleet progression

The player begins as the owner-operator of one small ship. Progression can expand through:

- Improving the starter ship
- Buying specialized hulls
- Hiring or automating crews
- Operating multiple simultaneous routes
- Establishing warehouses and fuel reserves
- Gaining faction and manufacturer reputation
- Purchasing stations or industrial capacity

The transition from one ship to a fleet should preserve meaningful planning. Automation can execute standing orders, but exceptional routes, contracts, and shortages should still reward direct player attention.

## Idle and offline progression

The simulation uses one authoritative game timestamp. When the app reopens, it calculates elapsed time and resolves:

- Planet and station positions
- Ship travel progress and arrivals
- Industrial production and consumption
- Market inventory changes
- Construction and repairs
- Contract deadlines
- Scheduled events

It should calculate results from elapsed intervals or scheduled events rather than simulating every minute.

An offline report might show:

```text
While you were away: 3h 42m

- Cicada arrived at Mars Trade Station
- Phobos Refinery produced 18 units of fuel
- Ceres entered a machinery shortage
- The next efficient Earth-Mars window opens in 11 game days
```

## Presentation

The visual direction is readable 2D pixel art:

- Top-down solar-system and regional maps
- Animated planets, stations, ships, and transfer arcs
- Clear orbit paths and upcoming-window indicators
- Compact station illustrations and ship portraits
- Menu-driven trading, contracts, outfitting, and planning

The map communicates the state of the system. It is not a manual flight screen.

## Initial playable scope

The implemented core-loop test network currently contains Mercury Helios Forge, Venus Aerostat Exchange, Earth-Luna Gateway, Mars Arcadia Exchange, Ceres Mining Station One, and Callisto Freeport. Each has its own economy, services, authority contact, orbital endpoint, and port atmosphere. Foreground travel can run at ×1, ×4, ×10, or ×100 and always resolves at the exact quoted arrival time. The [freight economy](ECONOMY_PLAN.md) adds signed deliveries, speculative trading, sponsored recovery and a utility slot unlocked after two jobs.

The original prototype targets are preserved below for context. See the [roadmap](ROADMAP.md) for current priorities.

- The Sun, Earth, Moon, Mars, and Ceres
- Three smaller belt mining locations
- Elliptical Kepler orbits and timed intercepts
- One starter ship
- Three purchasable ship hulls
- Approximately ten commodities
- Approximately twelve ship modules
- Inventory-driven station markets
- Basic industries and shortages
- Buy, sell, refuel, repair, and upgrade actions
- Fuel-saving transfer windows
- Economy, Standard and Express transfer choices
- Contracts with deadlines
- Time acceleration and offline travel progression
- A 2D map showing current positions and planned transfer arcs

The initial version should not attempt:

- First-person or manual flight
- N-body gravitational simulation
- Collision physics
- Detailed planetary approach mechanics
- Thousands of individually simulated asteroids
- Multiplayer markets
- Procedural star systems

## Longer-term possibilities

- Multi-leg transfers and independent lunar orbits
- Moving independent depots
- Ship-to-ship refueling and towing
- Depleting and newly discovered asteroid claims
- Passengers and crew management
- Factions, laws, tariffs, and smuggling
- Player-owned stations and industries
- Outer-system expansion
- Economic news and imperfect market information

## Guiding principle

Orbital mechanics, economies, and ships should continually create decisions together:

> Wait for an efficient window, leave now with less cargo, burn more fuel to meet a contract, or route through a depot?

If the player can understand that choice at a glance and still debate the answer, the game is working.
