# Adding a supply chain

Start with [the Arcadia module](Packages/SpaceTraderKit/Sources/GameContent/Resources/Economy-010-Arcadia.json). Its four producers, three products and twelve customer lanes use the same inventory as the Exchange. You can add a recipe using only existing goods. For example, this workshop turns water and metal into one case of machinery.

~~~json
{
  "schemaVersion": 1,
  "id": "example.casting",
  "products": [],
  "recipes": [
    {
      "id": "example.casting.cell",
      "name": "North Cut castings",
      "station": "station.ceres-mining-one",
      "inputs": [
        { "item": "commodity.water", "units": 1 },
        { "item": "commodity.metals", "units": 2 }
      ],
      "output": { "item": "commodity.machinery", "units": 1 },
      "batchesMilliPerDay": 50
    }
  ],
  "customers": []
}
~~~

## Install and validate

1. Place a file named like **Economy-020-Castings.json** next to Arcadia. The package discovers prefixed JSON resources in lexical order. Give the module a new ID. Use lowercase letters, digits, dots and hyphens. References must resolve in this file or earlier content.
2. Add products, producers and buyers independently. All three arrays must be present. Omit unused optional fields. Empty modules, unknown keys, duplicate IDs, missing ports, circular single recipes, invalid storage and incompatible jobs fail validation. [GameCatalog.addingEconomy](Packages/SpaceTraderKit/Sources/GameCore/EconomyModule.swift) accepts data and returns a validated copy. A failed mount leaves the original catalog unchanged.
3. Ship additive releases in order. A module that adds goods records a warehouse expansion for new and existing careers. Keep previously published expansion order, IDs and meanings stable. Price and rate edits apply to live stock. Opening quantities seed only a new listing. Changing these quantities never refills an established warehouse. A rename, removal or changed expansion order needs a migration.
4. Run the checks below. Inspect **Exchange → Supply chain** and the relevant freight boards. New products can use the shared charter crate. A custom image belongs in the asset catalog and [icon map](Packages/SpaceTraderKit/Sources/GameContent/AssetManifest.swift).

These are bundled game definitions. To add a permanent business in one running career, use the bounded [industry charter](ORBIT_SETTLEMENTS.md#the-cold-chain) and the existing rehearsal and approval tools. A player save or an MCP connection cannot load arbitrary executable code through this interface.

## Units

- A product has a stable commodity ID, display name, short trading detail, hold space per item, a target stock, capacity and one listing for every port active at this point in the catalog. Each listing gives the port, reference price in credits, opening whole units, and ordinary supply and demand in thousandths of an item per day.
- Independent carriers move a fraction of the gap between stock and target each midnight. The denominator is **freightDays**, normally 365, or 1,095 for Arcadia’s two imported materials. The model represents background traffic in aggregate. Only captain deliveries and local production have individual manifests and physical inputs. Do not count an output both as ordinary supply and as a recipe.
- A recipe has up to eight distinct inputs and one output. Empty inputs model a primary producer. Quantities are whole units per batch. The example runs at 50 thousandths of a batch per day. At capacity it consumes one water and two metals in 20 days and produces one machine. The game carries fractional stocks. Only whole units can trade.
- A customer is an ordinary freight lane. Reserve is the destination inventory threshold and quantity is the whole shipment size. The board opens when a full shipment is missing. Payment and early bonus are credits. The two deadlines are in days. Optional equipment requirements must be satisfiable on at least one ship. Keep the supply program namespace reserved.

## Settlement and forecasts

[ProductionShift](Packages/SpaceTraderKit/Sources/GameCore/ProductionShift.swift) builds slots for connected bins. Independent listings keep their simpler clock. Each midnight accounts for baseline flows, reserves berth space for signed work and allocates at most the opening inputs. Established workshops and settlements run first. Modules run in file and array order. No two lines can spend the same inventory. Output can reach a second line the following day. An empty bin or full output warehouse throttles the entire batch.

Event boundaries, stock watches, settlement inspections, travel forecasts and offline returns use the same shifts. A factory report describes the next shift at current rates. Prices can change before arrival. An output shortage does not itself create a passenger, a contract or free cargo.

## Reproduce the checks

~~~sh
swift test --package-path Packages/SpaceTraderKit --filter 'EconomyModuleTests|StandingOrdersTests|MarketClearingTests'
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --supply
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --standing
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --network --events
swift run -c release --package-path Packages/SpaceTraderKit EconomyReport --progression --worlds 3
~~~

The supply survey prints all ports on five dates. Flow columns use thousandths per game day. The standing survey starts signed careers, completes the opening delivery, grants a 50-flight limit, then reconciles 14 real days from a local checkpoint. It reports interruptions alongside completions. Neither command reads a player’s save.
