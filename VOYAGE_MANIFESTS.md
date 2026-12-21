# Plan one voyage

A full hold can still earn a fare. In a Pipit starting at Ceres, check **Jobs** for a delivery of six water to Vesta. Then look in **Cabin** for a traveler with a carry-on. You can share that flight or take a traveler to Mars on the way. The second option spends more time and propellant. Check the Vesta delivery bonus before committing.

## What did I just agree to?

| Action | What changes |
| --- | --- |
| Browse, preview or edit | Your plan follows this captain and ship. Looking around leaves cash, cargo and signatures alone. |
| Buy or load | You spend the displayed credits now. The goods are yours, even if you clear the draft. You still need to depart to sign a job. |
| Fly the next leg | You commit to the displayed departure. The ship takes the approved fuel and goods, signs the listed work and boards the chosen parties. |
| Approve orders | You authorize the specified stops and limits. Each departure checks the actual ship, cargo, fuel, price and terms again. |
| Cancel orders | Stops future automation. A flight underway continues and signed deliveries remain due. |
| Release signed freight | If you can no longer deliver, you can give up eligible work at the berth. The job pays nothing. The cargo becomes available again. |

You can plan up to six stops. Use **Insert a stop** to call somewhere on the way or **Continue after** to extend the route. Review any changes to work at the next port when you move or remove a stop.

The proposed route can change. A signed delivery stays with its hull, with its original rate, including any [market adjustment](ECONOMY_PLAN.md#competing-for-public-freight), and deadline. Only the buyer's payment counts toward later market rates; a stop on the way counts for nothing. The receiving warehouse holds space for it. Nothing about opening a chart or selecting a different port turns protected goods into stock for sale.

## Ceres to Vesta with a stop at Mars

1. Use **Jobs** to plan the Vesta delivery. Check how much water is aboard and what you still need to buy. The two water and one machinery in the opening Pipit fill eight of sixteen hold units. Four more water fill the hold.
2. Open **Cabin**. Choose a traveler to Mars who needs no checked baggage. One party stays together. A named charter guest needs the cabin and flies direct.
3. Choose to stop at Mars **before** Vesta. Adding Mars **after** Vesta would leave the Mars passenger behind at Ceres. Check that the water is picked up at Ceres and due at Vesta. Check each leg’s departure time, burn, reserve and price.
4. Compare the expected Mars arrival to the traveler’s connection. Compare the Vesta arrival to the job’s own payment deadlines. A positive margin means time to spare. Arriving exactly at a cutoff qualifies. Losing an early bonus can still leave a valid delivery.
5. Fly the first leg, or approve orders to Mars or all the way to Vesta. At Mars the passenger pays and leaves. The six water remain spoken for. Under orders, the ship follows your sale instructions. If you flew there by hand, choose whether to sell the spare machinery on arrival. Keeping it can save a purchase if you find a return load that needs it.
6. Deliver at Vesta. **Ledger** shows the actual buyer payment there. If you missed the deadline, inspect the cargo left aboard before making another plan.

### When baggage changes the plan

Suppose you want to carry six bearing sets back from Vesta in the same Pipit. With the spare machinery still aboard, the hold is full again. A traveler with a checked bag needs one more unit of space. You can sell the machine at Vesta, wait for a traveler with a carry-on or skip the fare. Compare the sale price, the extra time and the fuel before choosing.

Choosing **Next shift** adds a proposed boarding time. If you want the quoted fare, approve that departure before the booking closes. Just waiting at the dock can let the party leave.

## Reading the receipt

The wallet tracks cash paid and received. Trip profit charges the original cost of goods that changed hands, the value of fuel burned and any fees. A tank top-up can pay for several burns. Cargo still aboard carries its cost forward. A paid passenger and a successful delivery on the same crossing add to income separately and count once toward ship progression.

**Direct flight.** On world 31 with the original board, a direct Express flight with Rafi and the six water earns 920 cr for the job and 210 cr for priority delivery. Rafi pays 525 cr plus a 131 cr connection bonus. The wallet goes from 2,000 to 1,937 cr on loading, then to 3,723 cr on arrival. The costs of the six water and fuel used total 321 cr, leaving **1,465 cr profit**. The machinery is still yours. Different boards, ships and delivery dates can change the numbers.

**Stopping at Mars.** On the same board, take Nell instead. Fly Economy to Mars and Express to Vesta. Nell pays 595 cr at Mars. Keeping the machinery means buying 14 more fuel for 154 cr there. Vesta pays 1,035 cr on day 72, including the early bonus. That leaves 3,413 cr in the wallet and the machinery aboard. The larger balance on the direct route comes from a faster delivery, a different fare and fewer fuel purchases.

For a repeatable playtest see [Voyage checks](BUILDING.md#voyage-checks).

## How the game enforces the plan

The captain's save includes one [voyage plan per ship](Packages/SpaceTraderKit/Sources/GameCore/Itinerary.swift). The plan stores instructions. An active order records which instructions the captain approved. A [consignment](Packages/SpaceTraderKit/Sources/GameCore/Consignment.swift) records what the ship has already signed for. These have different lifetimes. Canceling an order can stop an automatic departure without canceling a signed delivery.

- **Editing.** Every stop has a key distinct from the station ID. Two visits to Ceres can have different assignments. The [app](SpaceTrader/App/VoyageDrafts.swift) sends the version of the plan it edited. An obsolete version cannot overwrite a newer one. The clock advances before a departure or approval is checked against the live terms.
- **Booking.** A public party travels together on one leg. Check seats, service range, free hold, gate restrictions and boarding times. Checked bags need space after loading freight. A private charter reserves the cabin. A proposal guarantees no fare. An approved departure can keep a particular shift's fare while waiting for boarding.
- **Routing.** The projection starts each leg from the previous landing. A prefix can run on its own when the later stops can still deliver any freight the prefix signs. Later instructions remain subject to a separate decision. A route with signed cargo needs explicit orders. Standing orders cannot take over the load.
- **Cargo.** The ship carries the weight and original cost of each signed lot. The buyer holds room. A sale, another job or a supply run can use only free lots. Parking the ship leaves custody with it. Expiry, an explicit release or a refusal frees the lots without a payment. If time runs out in flight, they become free at the next dock.
- **Income.** The [receipt](Packages/SpaceTraderKit/Sources/GameCore/VoyageReceipt.swift) separates direct freight, each delivery from a previous port and public fares. A private guest’s agreed fare is part of the charter. One crossing can earn recognition for both cabin and freight. It counts once toward ship progression.

Charters, commissions, project deliveries, specialist trials and Wire work keep their direct-flight rules.

### Using GameCore

| Operation | API |
| --- | --- |
| Quote a crossing | Construct a `VoyageSelection` with a direct offer, public parties or both. Use `selection.conflict` to explain simple incompatibilities. Use `state.voyagePlan` to price the purchases, loaded burn and fare on a copy of the state. |
| Fly a crossing | Check `LoadPlan.readiness(maximumFuelCost:)`. Use `.departVoyage` to board, sign and launch together. A zero fuel allowance requires enough fuel already in the tank. |
| Edit a route | Build a `VoyageItinerary` with up to six `ItineraryStop` values. Attach through jobs to the leg departing the pickup port. Call `state.itineraryQuote` for arrivals, commitments and limits. Submit `.editVoyagePlan` with the current revision. |
| Commit a route | `.flyVoyagePlan` flies one leg. `.approveVoyagePlan` authorizes a specified number of legs. Both use the revision the captain reviewed. |
| Give up a delivery | `.releaseFreight` requires the captain at the ship's berth and no active orders. It closes the job and leaves the goods aboard. |

See the [mixed manifest](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/MixedManifestTests.swift), [through freight](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ThroughFreightTests.swift), [itinerary](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/VoyageItineraryTests.swift), [approval](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/ItineraryApprovalTests.swift) and [saved plan](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/VoyagePlanStateTests.swift) tests.
