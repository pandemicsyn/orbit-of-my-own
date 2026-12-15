# Write to the current economy

Use the live `validate_content` schema as the field list. The installed game can be older than this guide. Keep the v1 pack small. Use a permanent, lowercase namespace outside `orbit.`, positive integer revision, title, `schemaVersion` of 1 and `stories` (possibly empty). Omit unused fields. Use exact IDs from the public catalog. The pack contains data. A news sentence alone cannot change prices, command a ship or invent a commodity.

## A passing shock

Write a headline, initial report, update and resolution. Give each a different job. Announce the constraint, show who is adapting, then describe what physically ends. A recovering buyer can still have an empty warehouse.

- For a one-port `Station` or `Planet` story use slot `heat`. `Regional` uses `heat` across several ports. `System` uses `scrap` or `relay` across at least two. Slot selection does not guarantee an exact live date.
- Use one impact per station and commodity. `demandMilliPerDay` of 80 adds eight units of demand over 100 days before limits. Negative `supplyMilliPerDay` cuts output. A negative `batchUnits` removes stock across the first 45 days. Use `delayDays` to let the shock propagate. Model a dock stoppage through available supply. Do not promise a closed flight corridor unless the game supports it.
- For a durable supplier choice, use an eligible system `supplyProgram` matching an impacted destination and item. Check `issued` and rehearse both outcomes. The game sets those routes. An unissued license may still be privately reserved.

## A hard choice

See [The blue hour](blue-hour.json). Check High Cloud Farms still has a full growing floor before adapting it. Ask who pays the mechanic if the captain declines. Keep any new name, ownership and effective shift consistent across the letter, the outcome and the future follow-up.

- An eligible campaign starts once. `when` can combine deliveries, a lane, origin, award or an earlier ending in this pack. A delayed introduction counts from eligibility. A step's `industry` applies as the letter opens, even if nobody responds. Put conditional effects on the outcomes.
- One or two competing `jobs` can resolve a step. Both ports must trade the cargo. Check quantity, outlay and travel time. `days` is the decision window. Arrival at the cutoff counts. The full early bonus lasts through the first half, then half through the third quarter. A stock ship at the pickup point is an optimistic test for a remote captain.
- Every delivery, `declined` and `missed` needs a message and exactly one later `next` or named `ending`. Use separate endings when a future letter needs to know how a decision was made.
- `operating` restores full shifts, `acquired` requires an owner and gives 75%, `reduced` gives 50% and `closed` stops the site. Actual production also needs inputs and space. A closure can withdraw unsigned work and produce relief imports. Signed cargo and passengers retain their terms.
- A sequel can key off an earlier ending in the same pack. Keep the old identifiers, increment revision and retain referenced definitions. An update does not replay an introduction. Disabling future stories does not undo an accepted agreement.

## A shipyard decision

In a game exposing `shipLaunch`, use a parent with `supportsVariant`. Balance a higher list price and modest range improvement against a refit, a used original and an independent service agreement. The launch carries the original role, berths, dealer region, art and mounts. An original design needs separate support in the live schema.

Ask why a captain who already owns the type would keep it. Look at full-load departures, net per flight day, return funding, upgrade cost, premium recovery trips and service costs. A positive saving on one crossing does not establish a viable replacement. Warn that approval starts a durable schedule.
