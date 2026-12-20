# Combined voyage manifests

One crossing can carry an ordinary freight job, public passenger parties and spare trade goods together. This is roadmap fix 2 under **Plan one voyage**. A single-seat Pipit at Ceres can sign six water for Vesta and take a carry-on traveler to Vesta on the same full ship. It can also keep or sell spare goods.

## Rules

GameCore applies these rules in the forecast, the launch command, scheduled legs and save restoration:

- **One destination.** The job, the parties and the flight must all go to the same port. A mismatch is refused. The game never drops the job or turns it into spot trading.
- **Private charters fly alone.** A lane with a named guest (`FreightLane.passenger`, exposed as `exclusiveCabin`) can't share the cabin with public parties. The guest keeps their agreed fare and request.
- **Seats, bags and mass.** Each party needs a seat on the hull, with local-only service where the hull requires it. Checked bags need free general hold after the job's cargo and any spare goods are loaded. A dock strike still limits check-in to one unit. Seats and bags add mass to the loaded burn.
- **Deadlines.** The arrival must meet both the job's deadline and the parties' deadline. Each keeps its own payment tiers and on-time bonus.
- **Spare cargo.** Goods outside the job stay in the hold, and only the job's units are delivered. `spareCargo` (`SpareCargoDisposition`: `.keep` or `.sell`) chooses whether the forecast assumes a sale at the projected bids. No sale happens automatically on a manual flight. The choice belongs to the captain and survives a round trip through `LoadPlan` even when nothing spare is aboard. Goods bought after reopening the draft follow it. Runtime manifests stay canonical: `keepExtras` is set only while goods beyond the job are aboard.
- **Fuel authorization.** A preview prices the top-up whatever has been authorized. Only `LoadPlan.readiness(maximumFuelCost:)` says whether the captain must approve fuel or find credits. Launch is fail-closed. It accepts exactly the plans that report `.ready` and never raises an authorization by itself.
- **Staleness.** Launch rechecks the posted job against the board (`FreightOffer.matches`) and the parties against today's cabin board. If either changed, the whole departure is refused and no cash, cargo or signature moves.

## Public API (GameCore)

| API | Purpose |
| --- | --- |
| `VoyageSelection` (Codable) | `destination`, `burn`, `offer: FreightOffer?`, `cabin: CabinReservation?`, `spareCargo: SpareCargoDisposition`, `maximumFuelCost`. Suitable for a saved draft. `keepSpareCargo` is a Bool view of `spareCargo`. |
| `VoyageSelection(plan:maximumFuelCost: = 0)` | The plan's job, parties, burn and disposition. Fuel stays unauthorized unless the captain's approved amount is passed. |
| `SpareCargoDisposition` | `.keep` or `.sell`. This is the seam for future partial disposals: add a case and extend `keepsAboard`, its only mapping into the forecast. |
| `LoadPlan.spareCargo / cashAfterPurchases` | The disposition the plan was priced with, and the cash left after its purchases, before fuel. |
| `LoadPlan.readiness(maximumFuelCost:) -> VoyageReadiness` | The single launch gate. It returns `.ready`, `.beyondTankRange`, `.needsCredits(shortfall:)` or `.needsFuelAuthorization(topUpCost:)`, the first unmet condition in that order. A negative authorization is never `.ready`: it reports `.needsFuelAuthorization`, even with a `topUpCost` of 0, so a UI should validate its own input as zero or more before showing an approval prompt. `voyagePlan` throws `.unavailableRoute` for a burn beyond the tank, so `.beyondTankRange` only guards plans built elsewhere. The answer applies to the plan's own state and departure time. |
| `selection.conflict(on:at:catalog) -> CommandRejection?` | A quick structural check for explaining a conflict before a selection changes. It covers the port, destination, charter exclusivity, seats, service range and bag room after the job's cargo. It is advisory only. |
| `state.voyagePlan(_:departing:buying:catalog:planner) -> LoadPlan` | The authoritative preview. It buys `buying` on a copy, quotes the loaded hull with seats and bags, and runs the same forecast the launch uses. It throws the launch's rejections for the job, parties, ports, hold and deadlines. It does not check fuel authorization: read `readiness` on the result. A negative `maximumFuelCost` is refused as invalid input (`.invalidQuantity`), as at launch. `departing` allows a next-shift or delayed departure. |
| `GameCommand.departVoyage(VoyageSelection, ship:)` | An atomic sign, board and launch. `maximumFuelCost > 0` authorizes a top-up up to that amount. `0` requires a full enough tank. For a plan priced now on the same state, it is accepted exactly when that plan's `readiness` is `.ready`. |
| `FlightManifest.forecastContractPayment / forecastFares / forecastSpotProceeds / forecastCostOfGoods / isCombined` | An itemized quote. All are portions of `forecastNet`. |
| `VoyageReceipt.deliveryPayment` | Job payment, including any charter fare, plus public fares, each settled once. `freightPayment` is the job part and `passengerFare` the fare part. |
| `VoyageReceipt.contractPayment` | What the job's customer paid, including any charter fare and bonus. Restore validators for construction, project and campaign jobs compare this value, not the crossing total. |
| `VoyageReceipt.contractLate / passengersLate / deliveredContract` | Per-commitment results. `late` is true if either commitment missed its deadline. |
| `VoyageLedger.combinedFlights` | Crossings that paid both a job and public fares. `serviceTrips` and `paidTrips` count each crossing once. |
| `ScheduledLeg(offer:cabin:)` | Accepts both. `ScheduledLeg(plan:)` sets `latestDeparture` to the earlier of the job's signing cutoff and the parties' boarding cutoff. |

The existing `.signAndDepart` and `.carryPassengers` commands take the same internal path. With no cargo beyond the job, a job-only `.departVoyage` gives exactly the same state as `.signAndDepart`, whichever keep choice is set. With spare goods, `spareCargo: .sell` matches it. A cabin-only `VoyageSelection(plan:maximumFuelCost:)` built from a Cabin desk plan gives exactly the same state as `.carryPassengers` with the same fuel limit. `keepExtras` is set only when goods beyond the job stay aboard.

### UI integration notes

- Add `.departVoyage` to the list in `GameStore.send` that synchronizes the clock before a command, next to `.signAndDepart` and `.carryPassengers`. Otherwise a tap between ticks can miss the real boarding cutoff. This is an app-side change and isn't part of this engine work.
- Use `voyagePlan` for every quote shown in Jobs, Market, Cabin, Flight and Orders. Show `readiness(maximumFuelCost:)` and ask the captain to approve the top-up before raising `maximumFuelCost`. Never copy a fresh `topUpCost` into the draft automatically.
- Store the draft's `VoyageSelection`, including its `spareCargo`, and launch that. `VoyageSelection(plan:)` keeps the disposition but authorizes no fuel.
- `ScheduledLeg(plan:)` is unchanged. Signed jobs and cabins keep spare cargo aboard. Scheduled sales still use `minimumSpotProceeds`.
- `PassengerDesk.combinations(for:at:)` still lists whole parties. Before offering a party for a draft that already has a job, filter it with `selection.conflict`.

## Accounting

At arrival, `VesselArrival` delivers the job first. Settlement then credits `deliveryPayment` once. `completedJobs` counts the job and `passengerFlights` counts the public flight. `combinedFlights` records the overlap, so tier qualification and refit unlocks see one paid trip per crossing. A successful combined crossing counts once toward each endorsement it earned: the passenger endorsement because it carried passengers, and the delivered job's freight specialty. No single qualification counts it twice. If a party misses its connection, the job still pays. If the job is late, the parties still pay. Neither payment replaces the other.

## Saves

The beta 22 schema is unchanged. A combined manifest uses the optional `contract` and `passengers` fields that already exist, and `sharedFlights` is a new optional ledger field that decodes as zero. Restore validation accepts a combined manifest only when the job isn't a private charter, the ports match and the cabin is on time. Construction, project and campaign jobs can share a flight. Their register checks use `contractPayment` and `contractLate`, so public fares and a late party never disturb them.

## Extension points

- **Exclusivity.** `FreightLane.exclusiveCabin` is computed from the charter guest. A future content flag, such as a charter that shares the cabin or a direct-only job, belongs here.
- **Multiple stops.** `VoyageSelection` has one destination. An itinerary can hold one selection per leg. Deliveries at intermediate stops would need `VesselArrival` to settle only the commitments due at that port.
- **Standing orders.** `StandingOrders.Work.accepts` still refuses combined manifests. Automatic mixed dispatch would need to change it.

Tests: [MixedManifestTests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/MixedManifestTests.swift), plus a combined station-project restore in [RefineryTests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/RefineryTests.swift) and a combined campaign restore in [CampaignTests](Packages/SpaceTraderKit/Tests/CoreLoopIntegrationTests/CampaignTests.swift).
