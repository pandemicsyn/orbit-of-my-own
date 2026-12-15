# Rehearse a repair shutdown

The adjacent [foundry.json](foundry.json) is a complete **pack**, with no tool wrapper. Run this example on request. Never submit a training example by default.

1. Call `get_universe` with `{}`. Check that Helios still makes Machinery and that the namespace is unused. If the forge has already closed, choose a different premise. Confirm the current schema.
2. Read the JSON as an object. For `validate_content`, put that object under the sole key `pack`. Expect `status` equal to `valid`. A file path, quoted JSON and a JSON-RPC envelope are all wrong as the value of `pack`.
3. Call `simulate_scenario` with the same `pack`, `startInDays` set to 0 and `observeDays` set to 365. Keep the resulting `baselineId`. The example reduces supply by 0.1 unit per day during the outage. Price and actual lost sales come from the simulated exchange.
4. Try −50 in place of −100. Keep the same unpublished revision. Validate, then pass the updated object and the original `baselineId` with the same two timing options. Only the most recent successful starting snapshot is retained. If it expired, run both versions again. Comparing different clocks can mistake an ordinary stock cycle for an effect of the draft.
5. Read `stories[0].markets`. Compare `beforeRecovery` to `baseline` and `closing` to `baselineClosing` for the same item. Check `economy`, `warnings`, `viable` and any `orders.interrupted`. Report one measured trade-off and one limitation. Stop here for a rehearsal.

## Interpreting other requests

- `startInDays` (0–3,650) and `observeDays` (30–730, default 365) are test options. They do not schedule a live event. The main sample starts after the current crossing. Each scenario runs independently with published information. Combined pack effects and unpublished events remain uncertain.
- For supplier awards, check `responses`, `qualifiedExample` and `alternateExample`. Check both outlay and `canReturn`. A destination with no bid has no warehouse room.
- For campaigns, inspect `branches` including a missed deadline. Trials assume the introduction and a ship already at pickup. A player may still have to reposition.
- For a series, choose a hull with `supportsVariant`. Compare `shipLaunch.rangeChecks`, `crossings`, fitted originals, service terms and premium recovery. A missing payback estimate is no demonstrated saving. Public yard dates are elapsed game seconds.
- For new builders and original drawings, see [shipyard trials](shipyards.md). Check the schema before using features introduced after beta.12.
- If a report is too large, test smaller independent groups. Preserve dependencies and conditions. Revalidate the complete intended proposal. An expired grant or changed catalog needs a fresh baseline.
