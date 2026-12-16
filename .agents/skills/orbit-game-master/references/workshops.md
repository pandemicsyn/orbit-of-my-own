# Give two ports a reason to compete

Check `tools/list` for `industryCharter` and get the public world first. [The Cold Chain](cold-chain.json) is a complete rehearsal. Two laboratories want to supply the floating settlements at Venus. Earth-Luna can freeze more ampoules, but needs twice the water per batch. The Mercury lab uses a cold trap, a smaller crew and a higher-cost transfer through the inner system.

## Decide what should change

Prefer an event for a temporary shortage or an existing industry campaign for a takeover. A **charter** permanently lists a new commodity at every port in one career. People can trade that product immediately. Each of two workshops can open, lose shifts, recover or close separately. Approval does not hire anyone or guarantee a winner. Never assume the captain will fund either bid.

Pick a real constraint for each process and one buyer who cares. Explain the commercial reason to bring the raw material, carry a technician or export the output. Show a plausible opportunity for the smaller ship. An excess of goods with identical uses makes the board harder to read.

## Read the public register

- Use `ports[].market` for stock, fit and prices. Compare `baseSupplyMilliPerDay` with `baseDemandMilliPerDay`. Look for a source with surplus and two ports with deficits in the same input. Current flows can include a temporary event.
- Inspect `settlements` for occupied sites. Inspect `industries` and `workshops` for conflicts with existing lines. Check `passengerRoutes` for incoming service and `starliners` for the unaccompanied captain. Passenger counts are public demand including the next shift.
- The input must be a stock commodity other than food and bearings. Give each site a distinct name and method. Keep the supplier, buyer and installer outside the site they serve. A buyer may also supply the raw material.
- Use an empty `stories` array, one `industryCharter` and a unique namespace of up to 54 characters. The commodity ID is `commodity.` followed by that namespace. Choose a base price of 55–180 credits and 1–3 units of cargo space. Use the live schema for the bid fields.
- Each recipe must deliver 30–125 thousandths of a product per day. Multiply `batchesMilliPerDay` by `unitsOut` for output and by `unitsIn` for input. Each year’s delivery should fit 16 cargo spaces. The game checks reserves and starter connections. Vesta normally supplies the bearing order. A distant lab may need another surplus installer.

## Rehearse one change

1. Validate the example and simulate it with `observeDays` of 365. Save `baselineId`. Look under `stories[0].industryCharter.bids`.
2. Each bid is tested independently **assuming the funding threshold has been met**. Inspect `openingDay`, `delivery`, `feed`, `export`, `baselineSeats` and `operatingSeats`. Require positive net and return funding on all three routes. Trips are independent stock starters at the loading port. Include positioning costs when advising a specific captain.
3. Inspect `economy.markets` for food, bearing and water shortages. Check the new product’s supply, the highest bid, `starterWork`, `portsWithoutRescue` and warnings. Steady output may still be a poor trade after fuel. A simulation does not predict which workshop the captain backs.
4. Change only the first bid’s `batchesMilliPerDay` from 62 to 40. Simulate with the same baseline and observation window. Compare water left and ice made at Earth-Luna. The Mercury result should stay the same.
5. Report the trade-off and permanence. Only queue an exact tested pack if asked. Once approved, a charter cannot be revised, disabled or moved to another captain. An agent cannot set the winner, create an arbitrary destination or skip construction.

A shortfall must be met in three of four trading years. Each site needs three Bearing Sets delivered under its signed installation job and 180 game days of fitting. Look at the two sales counts, the latest review cause and the next review date before recommending another run. Check `fullShiftLanes` against `routes`. Half shifts withdraw new bulk orders while ordinary jobs can continue. A warning buys time. After a closure the crew needs two new qualifying years and another installation.
